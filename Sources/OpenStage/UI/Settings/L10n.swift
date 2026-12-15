import Foundation
import OpenStageLayout
import OpenStageSystem
import os

/// Supported UI language overrides for OpenStage (`en` and `zh-Hans`).
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }

    public var lprojDirectoryName: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .simplifiedChinese: return "zh-Hans"
        }
    }

    public var localizationKey: String {
        switch self {
        case .system: return "language.system"
        case .english: return "language.en"
        case .simplifiedChinese: return "language.zh_hans"
        }
    }
}

/// Deterministic bilingual localization helper supporting explicit language override
/// as well as bundle `.lproj` table inspection for UI and automated tests.
public enum L10n: Sendable {
    public static let languageDidChangeNotification = Notification.Name("com.openstage.l10n.languageDidChange")

    private static let overrideLanguageLock = OSAllocatedUnfairLock<AppLanguage>(initialState: .system)

    private struct DefaultLookupCache: @unchecked Sendable {
        var bundlesByCode: [String: [Bundle]] = [:]
        var resolvedStringsByCode: [String: [String: String?]] = [:]
        var loadedTablesByCode: [String: [String: String]?] = [:]
    }

    private static let defaultCacheLock = OSAllocatedUnfairLock<DefaultLookupCache>(initialState: DefaultLookupCache())

    private static func resolvedPreferredCode(for language: AppLanguage) -> String {
        if let explicit = language.lprojDirectoryName {
            return explicit
        }
        let systemPreferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return systemPreferred.hasPrefix("zh") ? "zh-Hans" : "en"
    }

    public static var activeLanguageOverride: AppLanguage {
        get { overrideLanguageLock.withLock { $0 } }
        set {
            let changed = overrideLanguageLock.withLock { state -> Bool in
                guard state != newValue else { return false }
                state = newValue
                return true
            }
            if changed {
                if Thread.isMainThread {
                    NotificationCenter.default.post(name: languageDidChangeNotification, object: nil)
                } else {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: languageDidChangeNotification, object: nil)
                    }
                }
            }
        }
    }

    public static func string(
        _ key: String,
        language: AppLanguage? = nil,
        bundle: Bundle = .main,
        searchDirectories: [URL] = [],
        fallback: String? = nil
    ) -> String {
        let resolvedLanguage = language ?? activeLanguageOverride
        let useDefaultCache = (bundle === Bundle.main && searchDirectories.isEmpty)
        let preferredCode = resolvedPreferredCode(for: resolvedLanguage)

        if useDefaultCache {
            if let cached = defaultCacheLock.withLock({ $0.resolvedStringsByCode[preferredCode]?[key] }) {
                if let resolved = cached {
                    return resolved
                }
                if let fallback, !fallback.isEmpty {
                    return fallback
                }
                return key
            }
        }

        let sentinel = "__OPENSTAGE_MISSING_L10N_KEY__"
        let bundles: [Bundle]
        if useDefaultCache {
            if let cachedBundles = defaultCacheLock.withLock({ $0.bundlesByCode[preferredCode] }) {
                bundles = cachedBundles
            } else {
                let computed = candidateLocalizationBundles(
                    for: resolvedLanguage,
                    baseBundle: bundle,
                    searchDirectories: searchDirectories
                )
                defaultCacheLock.withLock { $0.bundlesByCode[preferredCode] = computed }
                bundles = computed
            }
        } else {
            bundles = candidateLocalizationBundles(
                for: resolvedLanguage,
                baseBundle: bundle,
                searchDirectories: searchDirectories
            )
        }

        var resolvedValue: String?
        for localizedBundle in bundles {
            let value = localizedBundle.localizedString(forKey: key, value: sentinel, table: "Localizable")
            if value != sentinel, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedValue = value
                break
            }
        }

        if resolvedValue == nil {
            let mainValue = bundle.localizedString(forKey: key, value: sentinel, table: "Localizable")
            if mainValue != sentinel, !mainValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedValue = mainValue
            }
        }

        if useDefaultCache {
            let finalValue = resolvedValue
            defaultCacheLock.withLock { cache in
                cache.resolvedStringsByCode[preferredCode, default: [:]][key] = finalValue
            }
        }

        if let resolvedValue {
            return resolvedValue
        }
        if let fallback, !fallback.isEmpty {
            return fallback
        }
        return key
    }

    public static func localizationBundle(
        for language: AppLanguage,
        baseBundle: Bundle = .main,
        searchDirectories: [URL] = []
    ) -> Bundle? {
        candidateLocalizationBundles(
            for: language,
            baseBundle: baseBundle,
            searchDirectories: searchDirectories
        ).first
    }

    private static func candidateLocalizationBundles(
        for language: AppLanguage,
        baseBundle: Bundle,
        searchDirectories: [URL]
    ) -> [Bundle] {
        let preferredCode: String
        if let explicit = language.lprojDirectoryName {
            preferredCode = explicit
        } else {
            let systemPreferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            preferredCode = systemPreferred.hasPrefix("zh") ? "zh-Hans" : "en"
        }

        var candidateBundles: [Bundle] = []
        var seenPaths = Set<String>()

        func appendIfValid(_ lprojURL: URL) {
            let normalized = lprojURL.standardizedFileURL.path
            guard seenPaths.insert(normalized).inserted else { return }
            let stringsURL = lprojURL.appendingPathComponent("Localizable.strings", isDirectory: false)
            guard FileManager.default.fileExists(atPath: stringsURL.path),
                  let b = Bundle(url: lprojURL) else {
                return
            }
            candidateBundles.append(b)
        }

        for directory in searchDirectories {
            appendIfValid(directory.appendingPathComponent("\(preferredCode).lproj", isDirectory: true))
            appendIfValid(
                directory
                    .appendingPathComponent("Localizations", isDirectory: true)
                    .appendingPathComponent("\(preferredCode).lproj", isDirectory: true)
            )
        }

        if let resourcePath = baseBundle.path(forResource: preferredCode, ofType: "lproj") {
            appendIfValid(URL(fileURLWithPath: resourcePath, isDirectory: true))
        }

        if let resourceURL = baseBundle.resourceURL {
            appendIfValid(resourceURL.appendingPathComponent("\(preferredCode).lproj", isDirectory: true))
        }

        for directory in fallbackSearchDirectories() {
            appendIfValid(directory.appendingPathComponent("\(preferredCode).lproj", isDirectory: true))
            appendIfValid(
                directory
                    .appendingPathComponent("Localizations", isDirectory: true)
                    .appendingPathComponent("\(preferredCode).lproj", isDirectory: true)
            )
        }

        return candidateBundles
    }

    public static func loadStringsTable(
        for language: AppLanguage,
        baseBundle: Bundle = .main,
        searchDirectories: [URL] = []
    ) -> [String: String]? {
        let code = language.lprojDirectoryName ?? "en"
        let useDefaultCache = (baseBundle === Bundle.main && searchDirectories.isEmpty)
        if useDefaultCache,
           let cached = defaultCacheLock.withLock({ $0.loadedTablesByCode[code] }) {
            return cached
        }
        var candidates: [URL] = []
        for directory in searchDirectories {
            candidates.append(
                directory
                    .appendingPathComponent("\(code).lproj", isDirectory: true)
                    .appendingPathComponent("Localizable.strings", isDirectory: false)
            )
            candidates.append(
                directory
                    .appendingPathComponent("Localizations", isDirectory: true)
                    .appendingPathComponent("\(code).lproj", isDirectory: true)
                    .appendingPathComponent("Localizable.strings", isDirectory: false)
            )
        }
        if let resourceURL = baseBundle.resourceURL {
            candidates.append(
                resourceURL
                    .appendingPathComponent("\(code).lproj", isDirectory: true)
                    .appendingPathComponent("Localizable.strings", isDirectory: false)
            )
        }
        for directory in fallbackSearchDirectories() {
            candidates.append(
                directory
                    .appendingPathComponent("\(code).lproj", isDirectory: true)
                    .appendingPathComponent("Localizable.strings", isDirectory: false)
            )
            candidates.append(
                directory
                    .appendingPathComponent("Localizations", isDirectory: true)
                    .appendingPathComponent("\(code).lproj", isDirectory: true)
                    .appendingPathComponent("Localizable.strings", isDirectory: false)
            )
        }

        var loaded: [String: String]?
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let dict = NSDictionary(contentsOf: url) as? [String: String] {
                loaded = dict
                break
            }
        }
        if useDefaultCache {
            let finalTable = loaded
            defaultCacheLock.withLock { $0.loadedTablesByCode[code] = finalTable }
        }
        return loaded
    }

    private static func fallbackSearchDirectories(filePath: StaticString = #filePath) -> [URL] {
        var directories: [URL] = []
        var seen = Set<String>()

        func appendIfExists(_ url: URL) {
            let standardized = url.standardizedFileURL
            if seen.insert(standardized.path).inserted,
               FileManager.default.fileExists(atPath: standardized.path) {
                directories.append(standardized)
            }
        }

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        appendIfExists(cwd.appendingPathComponent("Resources/Localizations", isDirectory: true))

        var bundleAncestor = Bundle.main.bundleURL.standardizedFileURL
        for _ in 0..<6 {
            appendIfExists(bundleAncestor.appendingPathComponent("Resources/Localizations", isDirectory: true))
            let parent = bundleAncestor.deletingLastPathComponent()
            if parent.path == bundleAncestor.path { break }
            bundleAncestor = parent
        }

        // Source-tree relative fallback: .../Sources/OpenStage/UI/Settings/L10n.swift -> repo root
        let sourceRoot = URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        appendIfExists(sourceRoot.appendingPathComponent("Resources/Localizations", isDirectory: true))

        return directories
    }

    // MARK: - Domain Display Title Helpers

    public static func localizedTitle(for action: ShortcutAction, language: AppLanguage? = nil) -> String {
        string("shortcut.action.\(action.rawValue)", language: language, fallback: action.displayTitle)
    }

    public static func localizedTitle(for gesture: TrackpadGesture, language: AppLanguage? = nil) -> String {
        string("trackpad.gesture.\(gesture.rawValue)", language: language, fallback: gesture.displayTitle)
    }

    public static func localizedTitle(for zone: SnapZone, language: AppLanguage? = nil) -> String {
        string("snap_zone.\(zone.rawValue)", language: language, fallback: zone.displayTitle)
    }

    private static let builtInPresetLocalizationSpecs: [UUID: (key: String, defaultName: String)] = [
        TabbedLayoutPresetStore.dualSplitPresetID: ("preset.builtin.dual_split", "Dual Split (50/50)"),
        TabbedLayoutPresetStore.focusSidebarPresetID: ("preset.builtin.focus_sidebar", "Focus + Sidebar (65/35)"),
        TabbedLayoutPresetStore.bentoTrioPresetID: ("preset.builtin.bento_trio", "Grid Trio (1+2)"),
        TabbedLayoutPresetStore.threeColumnsPresetID: ("preset.builtin.three_columns", "Three Columns"),
        TabbedLayoutPresetStore.centeredFocusPresetID: ("preset.builtin.centered_focus", "Centered Focus"),
        TabbedLayoutPresetStore.centeredDualPresetID: ("preset.builtin.centered_dual", "Centered Dual"),
        TabbedLayoutPresetStore.topBottomSplitPresetID: ("preset.builtin.top_bottom_split", "Top + Bottom (50/50)"),
        TabbedLayoutPresetStore.quadGridPresetID: ("preset.builtin.quad_grid", "2×2 Quad Grid"),
        TabbedLayoutPresetStore.singleFullTabbedPresetID: ("preset.builtin.single_full_tabbed", "Single Tabbed Stack")
    ]

    public static func localizedPresetName(
        id: UUID,
        fallbackName: String,
        language: AppLanguage? = nil
    ) -> String {
        let isLegacyBentoTrio = (id == TabbedLayoutPresetStore.bentoTrioPresetID && fallbackName == "Bento Trio (1+2)")
        let isLegacyFocusSidebar = (id == TabbedLayoutPresetStore.focusSidebarPresetID && fallbackName == "Main + Sidebar (65/35)")
        if let spec = builtInPresetLocalizationSpecs[id],
           fallbackName.isEmpty || fallbackName == spec.defaultName || isLegacyBentoTrio || isLegacyFocusSidebar {
            return string(spec.key, language: language, fallback: spec.defaultName)
        }
        return fallbackName
    }

    public static func localizedTitle(for target: SnapWheelActionTarget, language: AppLanguage? = nil) -> String {
        switch target {
        case let .snapZone(zone):
            return localizedTitle(for: zone, language: language)
        case let .shortcut(action):
            return localizedTitle(for: action, language: language)
        case let .bentoPreset(presetID, label):
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return localizedPresetName(id: presetID, fallbackName: trimmed, language: language)
            }
            if builtInPresetLocalizationSpecs[presetID] != nil {
                return localizedPresetName(id: presetID, fallbackName: "", language: language)
            }
            return string("snapwheel.target.bento_preset", language: language)
        case let .moveToStage(_, label):
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return string("snapwheel.target.move_to_stage", language: language)
        case let .switchStage(_, label):
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return string("snapwheel.target.switch_stage", language: language)
        case let .userAction(_, label):
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return string("snapwheel.target.user_action", language: language)
        case let .moveToPane(direction):
            let key: String = switch direction {
            case .north: "snapwheel.direction.north"
            case .northEast: "snapwheel.direction.north_east"
            case .east: "snapwheel.direction.east"
            case .southEast: "snapwheel.direction.south_east"
            case .south: "snapwheel.direction.south"
            case .southWest: "snapwheel.direction.south_west"
            case .west: "snapwheel.direction.west"
            case .northWest: "snapwheel.direction.north_west"
            }
            return string(key, language: language, fallback: target.displayTitle)
        case .togglePaneZoom:
            return string("snapwheel.action.zoom_pane", language: language, fallback: "Zoom Pane")
        case .toggleNativeFullscreen:
            return string("snapwheel.action.native_fullscreen", language: language, fallback: "macOS Full Screen")
        case let .moveToDisplay(_, label):
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return string("snapwheel.target.move_to_display", language: language, fallback: "Move to Display")
        case .openWindowBehaviorPopover:
            return string("window_behavior.menu_item", language: language, fallback: "Window Behavior…")
        case .openWindowStagesPicker:
            return string("window_stages.menu_item", language: language)
        case .submenuOnly:
            return string("snapwheel.target.submenu", language: language)
        }
    }
}
