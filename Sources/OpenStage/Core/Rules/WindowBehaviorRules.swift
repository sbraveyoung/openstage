import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

public extension WindowLayoutCandidate {
    /// Creates a layout candidate from a `TrackedWindow`, extracting `role` and `subrole`
    /// from `trackedWindow.fingerprint`.
    init(
        trackedWindow: TrackedWindow,
        isHiddenByAppOverride: Bool? = nil,
        isMinimizedOverride: Bool? = nil,
        isResizable: Bool = true,
        isMovable: Bool = true
    ) {
        self.init(
            windowID: trackedWindow.windowID,
            pid: trackedWindow.pid,
            bundleIdentifier: trackedWindow.bundleIdentifier,
            appName: trackedWindow.appName,
            title: trackedWindow.title,
            role: trackedWindow.fingerprint.role,
            subrole: trackedWindow.fingerprint.subrole,
            frame: trackedWindow.frame,
            displayStableKey: trackedWindow.displayStableKey,
            isMinimized: isMinimizedOverride ?? trackedWindow.isMinimized,
            isFullscreen: trackedWindow.isFullscreen,
            isHiddenByApp: isHiddenByAppOverride ?? trackedWindow.isHiddenByApp,
            isResizable: isResizable,
            isMovable: isMovable
        )
    }
}

/// Per-window session override mode (#18).
public enum WindowBehaviorOverrideMode: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case manageInLayout
    case keepFloating
}

/// Source explaining why `WindowBehaviorRules` produced a given layout disposition (#18).
public enum WindowBehaviorResolutionSource: Sendable, Equatable {
    case automaticDefault
    case runtimeWindowOverride(WindowBehaviorOverrideMode)
    case persistentRule(WindowBehaviorRuleRecord)
    case appFloatingList
    case appCenteredList
    case appTileIgnoredList
    case nonResizableWindow
    case systemExclusion(String)
}

/// Rich inspection snapshot used by `WindowBehaviorPopover` and `Apps > Window Rules` (#18).
public struct WindowBehaviorInspection: Sendable, Equatable {
    public let effectiveMode: WindowBehaviorModeRecord
    public let disposition: WindowLayoutDisposition
    public let source: WindowBehaviorResolutionSource
    public let matchedRule: WindowBehaviorRuleRecord?
    public let runtimeOverride: WindowBehaviorOverrideMode?
    public let reason: String

    public init(
        effectiveMode: WindowBehaviorModeRecord,
        disposition: WindowLayoutDisposition,
        source: WindowBehaviorResolutionSource,
        matchedRule: WindowBehaviorRuleRecord?,
        runtimeOverride: WindowBehaviorOverrideMode?,
        reason: String
    ) {
        self.effectiveMode = effectiveMode
        self.disposition = disposition
        self.source = source
        self.matchedRule = matchedRule
        self.runtimeOverride = runtimeOverride
        self.reason = reason
    }
}

/// Evaluates Float, Tile-Ignore, Center, Exclude, and Mixed Cross-Display mode rules
/// for tracked and AX windows, implementing `WindowLayoutEligibility`.
public final class WindowBehaviorRules: WindowLayoutEligibility, @unchecked Sendable {
    private struct State: Sendable {
        var popupBundleIDs: Set<String>
        var stageExcludedBundleIDs: Set<String>
        var tileIgnoredBundleIDs: Set<String>
        var floatingBundleIDs: Set<String>
        var centeredBundleIDs: Set<String>
        var floatingWindowIDs: Set<WindowID>
        var tileIgnoredWindowIDs: Set<WindowID>
        var runtimeWindowOverrides: [WindowID: WindowBehaviorOverrideMode]
        var windowBehaviorRules: [WindowBehaviorRuleRecord]
        var displayModeOverrides: [String: DefaultWindowMode]
        var defaultMode: DefaultWindowMode
    }

    private static let excludedSubroles: Set<String> = [
        "AXUnknown",
        "AXSystemDialog",
        "AXFloatingWindow",
        "AXSystemFloatingWindow",
        "AXPopover",
        "AXSheet",
        "AXDrawer",
        "AXHelpTag"
    ]

    private static let helperBundleSuffixes: [String] = [
        ".helper",
        ".helper.renderer",
        ".helper.gpu",
        ".helper.plugin",
        ".helper.eh",
        ".renderer",
        ".gpu-process",
        ".xpc",
        ".webview"
    ]

    private static let builtInHelperAndBackgroundBundleIDs: Set<String> = [
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.dock.extra",
        "com.apple.spotlight",
        "com.apple.usernotificationcenter"
    ]

    public static func isExcludedSubrole(_ subrole: String?) -> Bool {
        guard let subrole else { return false }
        return excludedSubroles.contains(subrole)
    }

    public static func isHelperOrBackgroundBundleID(_ bundleIdentifier: String?) -> Bool {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        if builtInHelperAndBackgroundBundleIDs.contains(raw) {
            return true
        }
        return helperBundleSuffixes.contains(where: { raw.hasSuffix($0) })
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(
        rulesRecord: AppRoutingRulesRecord = AppRoutingRulesRecord(),
        floatingWindowIDs: Set<WindowID> = [],
        tileIgnoredWindowIDs: Set<WindowID> = [],
        displayModeOverrides: [String: DefaultWindowMode] = [:],
        defaultMode: DefaultWindowMode = .native
    ) {
        var normalizedOverrides: [String: DefaultWindowMode] = [:]
        for (rawKey, mode) in displayModeOverrides {
            let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                normalizedOverrides[trimmed] = mode
            }
        }
        var initialRuntimeOverrides: [WindowID: WindowBehaviorOverrideMode] = [:]
        for wid in floatingWindowIDs {
            initialRuntimeOverrides[wid] = .keepFloating
        }
        let state = State(
            popupBundleIDs: Self.normalizeBundleIDs(rulesRecord.popupBundleIDs),
            stageExcludedBundleIDs: Self.normalizeBundleIDs(rulesRecord.stageExcludedBundleIDs),
            tileIgnoredBundleIDs: Self.normalizeBundleIDs(rulesRecord.tileIgnoredBundleIDs),
            floatingBundleIDs: Self.normalizeBundleIDs(rulesRecord.floatingBundleIDs),
            centeredBundleIDs: Self.normalizeBundleIDs(rulesRecord.centeredBundleIDs),
            floatingWindowIDs: floatingWindowIDs,
            tileIgnoredWindowIDs: tileIgnoredWindowIDs,
            runtimeWindowOverrides: initialRuntimeOverrides,
            windowBehaviorRules: rulesRecord.windowBehaviorRules,
            displayModeOverrides: normalizedOverrides,
            defaultMode: defaultMode
        )
        self.lock = OSAllocatedUnfairLock(initialState: state)
    }

    // MARK: - Rule Configuration & Runtime Toggles

    public func apply(rulesRecord: AppRoutingRulesRecord) {
        lock.withLock { state in
            state.popupBundleIDs = Self.normalizeBundleIDs(rulesRecord.popupBundleIDs)
            state.stageExcludedBundleIDs = Self.normalizeBundleIDs(rulesRecord.stageExcludedBundleIDs)
            state.tileIgnoredBundleIDs = Self.normalizeBundleIDs(rulesRecord.tileIgnoredBundleIDs)
            state.floatingBundleIDs = Self.normalizeBundleIDs(rulesRecord.floatingBundleIDs)
            state.centeredBundleIDs = Self.normalizeBundleIDs(rulesRecord.centeredBundleIDs)
            state.windowBehaviorRules = rulesRecord.windowBehaviorRules
        }
    }

    public func setDefaultMode(_ mode: DefaultWindowMode) {
        lock.withLock { $0.defaultMode = mode }
    }

    public func setDisplayModeOverride(_ mode: DefaultWindowMode?, forDisplayStableKey key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock { state in
            if let mode {
                state.displayModeOverrides[trimmed] = mode
            } else {
                state.displayModeOverrides.removeValue(forKey: trimmed)
            }
        }
    }

    public func allDisplayModeOverrides() -> [String: DefaultWindowMode] {
        lock.withLock { $0.displayModeOverrides }
    }

    /// Toggles per-window Float state (corresponding to `ShortcutAction.toggleWindowFloat`).
    @discardableResult
    public func toggleWindowFloat(_ windowID: WindowID) -> Bool {
        lock.withLock { state in
            if state.floatingWindowIDs.contains(windowID) || state.runtimeWindowOverrides[windowID] == .keepFloating {
                state.floatingWindowIDs.remove(windowID)
                state.runtimeWindowOverrides.removeValue(forKey: windowID)
                return false
            }
            state.floatingWindowIDs.insert(windowID)
            state.runtimeWindowOverrides[windowID] = .keepFloating
            return true
        }
    }

    public func setWindowFloating(_ isFloating: Bool, windowID: WindowID) {
        lock.withLock { state in
            if isFloating {
                state.floatingWindowIDs.insert(windowID)
                state.runtimeWindowOverrides[windowID] = .keepFloating
            } else {
                state.floatingWindowIDs.remove(windowID)
                if state.runtimeWindowOverrides[windowID] == .keepFloating {
                    state.runtimeWindowOverrides.removeValue(forKey: windowID)
                }
            }
        }
    }

    /// Sets per-window session behavior override (`automatic`, `manageInLayout`, `keepFloating`) (#18).
    public func setWindowBehaviorOverride(_ mode: WindowBehaviorModeRecord, for windowID: WindowID) {
        lock.withLock { state in
            switch mode {
            case .automatic:
                state.runtimeWindowOverrides.removeValue(forKey: windowID)
                state.floatingWindowIDs.remove(windowID)
                state.tileIgnoredWindowIDs.remove(windowID)
            case .keepFloating:
                state.runtimeWindowOverrides[windowID] = .keepFloating
                state.floatingWindowIDs.insert(windowID)
            case .manageInLayout:
                state.runtimeWindowOverrides[windowID] = .manageInLayout
                state.floatingWindowIDs.remove(windowID)
                state.tileIgnoredWindowIDs.remove(windowID)
            }
        }
    }

    public func runtimeWindowBehaviorOverride(for windowID: WindowID) -> WindowBehaviorOverrideMode? {
        lock.withLock { state in
            if let override = state.runtimeWindowOverrides[windowID] {
                return override
            }
            if state.floatingWindowIDs.contains(windowID) {
                return .keepFloating
            }
            return nil
        }
    }

    public func allRuntimeWindowOverrides() -> [WindowID: WindowBehaviorOverrideMode] {
        lock.withLock { state in
            var merged = state.runtimeWindowOverrides
            for wid in state.floatingWindowIDs where merged[wid] == nil {
                merged[wid] = .keepFloating
            }
            return merged
        }
    }

    public func clearAllRuntimeWindowOverrides() {
        lock.withLock { state in
            state.runtimeWindowOverrides.removeAll()
            state.floatingWindowIDs.removeAll()
            state.tileIgnoredWindowIDs.removeAll()
        }
    }

    /// Toggles per-window Tile-Ignore state (corresponding to `ShortcutAction.toggleWindowTileIgnore`).
    @discardableResult
    public func toggleWindowTileIgnore(_ windowID: WindowID) -> Bool {
        lock.withLock { state in
            if state.tileIgnoredWindowIDs.contains(windowID) {
                state.tileIgnoredWindowIDs.remove(windowID)
                return false
            }
            state.tileIgnoredWindowIDs.insert(windowID)
            return true
        }
    }

    public func setWindowTileIgnored(_ isIgnored: Bool, windowID: WindowID) {
        lock.withLock { state in
            if isIgnored {
                state.tileIgnoredWindowIDs.insert(windowID)
            } else {
                state.tileIgnoredWindowIDs.remove(windowID)
            }
        }
    }

    public func clearRuntimeWindowOverrides(for windowID: WindowID) {
        lock.withLock { state in
            state.floatingWindowIDs.remove(windowID)
            state.tileIgnoredWindowIDs.remove(windowID)
            state.runtimeWindowOverrides.removeValue(forKey: windowID)
        }
    }

    public func setFloatingBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.floatingBundleIDs = Self.normalizeBundleIDs(bundleIDs) }
    }

    public func setTileIgnoredBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.tileIgnoredBundleIDs = Self.normalizeBundleIDs(bundleIDs) }
    }

    public func setCenteredBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.centeredBundleIDs = Self.normalizeBundleIDs(bundleIDs) }
    }

    public func setPopupBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.popupBundleIDs = Self.normalizeBundleIDs(bundleIDs) }
    }

    public func setStageExcludedBundleIDs(_ bundleIDs: [String]) {
        lock.withLock { $0.stageExcludedBundleIDs = Self.normalizeBundleIDs(bundleIDs) }
    }

    // MARK: - WindowLayoutEligibility

    public func resolvedDisplayMode(
        for displayStableKey: String?,
        stageMode: DefaultWindowMode? = nil
    ) -> DefaultWindowMode {
        lock.withLock { state in
            if let key = displayStableKey?.trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty,
               let override = state.displayModeOverrides[key] {
                return override
            }
            return stageMode ?? state.defaultMode
        }
    }

    public func evaluate(
        _ candidate: WindowLayoutCandidate,
        stageMode: DefaultWindowMode,
        displayStableKey: String? = nil
    ) -> WindowLayoutDecision {
        evaluateDetailed(candidate, stageMode: stageMode, displayStableKey: displayStableKey).decision
    }

    public func inspectBehavior(
        for candidate: WindowLayoutCandidate,
        stageMode: DefaultWindowMode = .native,
        displayStableKey: String? = nil
    ) -> WindowBehaviorInspection {
        evaluateDetailed(candidate, stageMode: stageMode, displayStableKey: displayStableKey).inspection
    }

    private func evaluateDetailed(
        _ candidate: WindowLayoutCandidate,
        stageMode: DefaultWindowMode,
        displayStableKey: String?
    ) -> (decision: WindowLayoutDecision, inspection: WindowBehaviorInspection) {
        let targetDisplayKey = displayStableKey ?? candidate.displayStableKey
        let bundle = candidate.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return lock.withLock { state in
            let effectiveMode: DefaultWindowMode
            if let trimmedKey = targetDisplayKey?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmedKey.isEmpty,
               let override = state.displayModeOverrides[trimmedKey] {
                effectiveMode = override
            } else {
                effectiveMode = stageMode
            }

            let runtimeOverride: WindowBehaviorOverrideMode? = state.runtimeWindowOverrides[candidate.windowID]
                ?? (state.floatingWindowIDs.contains(candidate.windowID) ? .keepFloating : nil)
            let matchedRule = Self.bestMatchingRule(for: candidate, normalizedBundle: bundle, rules: state.windowBehaviorRules)

            func makeResult(
                disposition: WindowLayoutDisposition,
                reason: String,
                effectiveBehaviorMode: WindowBehaviorModeRecord,
                source: WindowBehaviorResolutionSource
            ) -> (WindowLayoutDecision, WindowBehaviorInspection) {
                let decision = WindowLayoutDecision(
                    disposition: disposition,
                    reason: reason,
                    effectiveMode: effectiveMode,
                    targetDisplayStableKey: targetDisplayKey
                )
                let inspection = WindowBehaviorInspection(
                    effectiveMode: effectiveBehaviorMode,
                    disposition: disposition,
                    source: source,
                    matchedRule: matchedRule,
                    runtimeOverride: runtimeOverride,
                    reason: reason
                )
                return (decision, inspection)
            }

            if candidate.isMinimized {
                return makeResult(
                    disposition: .exclude,
                    reason: "window is minimized",
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion("window is minimized")
                )
            }
            if candidate.isFullscreen {
                return makeResult(
                    disposition: .exclude,
                    reason: "window is in native fullscreen",
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion("window is in native fullscreen")
                )
            }
            if candidate.isHiddenByApp {
                return makeResult(
                    disposition: .exclude,
                    reason: "owning application is hidden",
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion("owning application is hidden")
                )
            }

            if let role = candidate.role, role != "AXWindow" {
                let msg = "non-window AX role '\(role)'"
                return makeResult(
                    disposition: .exclude,
                    reason: msg,
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion(msg)
                )
            }
            if let subrole = candidate.subrole, Self.excludedSubroles.contains(subrole) {
                let msg = "excluded AX subrole '\(subrole)'"
                return makeResult(
                    disposition: .exclude,
                    reason: msg,
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion(msg)
                )
            }

            if let bundle, !bundle.isEmpty {
                if Self.isHelperOrBackgroundBundleID(bundle) {
                    let msg = "bundle '\(bundle)' is a helper/background agent"
                    return makeResult(
                        disposition: .exclude,
                        reason: msg,
                        effectiveBehaviorMode: .automatic,
                        source: .systemExclusion(msg)
                    )
                }
            }

            if !candidate.isMovable {
                return makeResult(
                    disposition: .exclude,
                    reason: "window is not movable",
                    effectiveBehaviorMode: .automatic,
                    source: .systemExclusion("window is not movable")
                )
            }

            // Explicit per-window `.manageInLayout` session override (e.g. user dragged a floating
            // window into a TabStack pane) wins over bundle-level exclusion/popup lists while
            // still respecting hard system exclusions above.
            if runtimeOverride == .manageInLayout {
                return makeResult(
                    disposition: .tile,
                    reason: "window has runtime manage-in-layout override",
                    effectiveBehaviorMode: .manageInLayout,
                    source: .runtimeWindowOverride(.manageInLayout)
                )
            }

            if let bundle, !bundle.isEmpty {
                if state.stageExcludedBundleIDs.contains(bundle) {
                    let msg = "bundle '\(bundle)' is stage-excluded"
                    return makeResult(
                        disposition: .exclude,
                        reason: msg,
                        effectiveBehaviorMode: .automatic,
                        source: .systemExclusion(msg)
                    )
                }
                if state.popupBundleIDs.contains(bundle) {
                    let msg = "bundle '\(bundle)' is classified as popup app"
                    return makeResult(
                        disposition: .exclude,
                        reason: msg,
                        effectiveBehaviorMode: .automatic,
                        source: .systemExclusion(msg)
                    )
                }
            }

            // 2. Runtime per-window float override (highest non-exclusion priority)
            if runtimeOverride == .keepFloating {
                return makeResult(
                    disposition: .float,
                    reason: "window has runtime float override",
                    effectiveBehaviorMode: .keepFloating,
                    source: .runtimeWindowOverride(.keepFloating)
                )
            }

            if state.tileIgnoredWindowIDs.contains(candidate.windowID) {
                return makeResult(
                    disposition: .ignoreTile,
                    reason: "window has runtime tile-ignore override",
                    effectiveBehaviorMode: .keepFloating,
                    source: .appTileIgnoredList
                )
            }

            // 3. Persistent WindowBehaviorRuleRecord (specificity: exact > regex > contains > any)
            if let matchedRule {
                switch matchedRule.behavior {
                case .keepFloating:
                    return makeResult(
                        disposition: .float,
                        reason: "matched window behavior rule '\(matchedRule.id.uuidString)' (keepFloating)",
                        effectiveBehaviorMode: .keepFloating,
                        source: .persistentRule(matchedRule)
                    )
                case .manageInLayout:
                    return makeResult(
                        disposition: .tile,
                        reason: "matched window behavior rule '\(matchedRule.id.uuidString)' (manageInLayout)",
                        effectiveBehaviorMode: .manageInLayout,
                        source: .persistentRule(matchedRule)
                    )
                case .automatic:
                    break
                }
            }

            // 4. Bundle-level lists & resizability
            if let bundle, !bundle.isEmpty, state.floatingBundleIDs.contains(bundle) {
                return makeResult(
                    disposition: .float,
                    reason: "bundle '\(bundle)' is configured to float",
                    effectiveBehaviorMode: .keepFloating,
                    source: .appFloatingList
                )
            }

            if let bundle, !bundle.isEmpty, state.centeredBundleIDs.contains(bundle) {
                return makeResult(
                    disposition: .center,
                    reason: "bundle '\(bundle)' is configured to center",
                    effectiveBehaviorMode: .keepFloating,
                    source: .appCenteredList
                )
            }

            if let bundle, !bundle.isEmpty, state.tileIgnoredBundleIDs.contains(bundle) {
                return makeResult(
                    disposition: .ignoreTile,
                    reason: "bundle '\(bundle)' is tile-ignored",
                    effectiveBehaviorMode: .keepFloating,
                    source: .appTileIgnoredList
                )
            }
            if !candidate.isResizable {
                return makeResult(
                    disposition: .ignoreTile,
                    reason: "window is not resizable",
                    effectiveBehaviorMode: .automatic,
                    source: .nonResizableWindow
                )
            }

            return makeResult(
                disposition: .tile,
                reason: "eligible for \(effectiveMode.rawValue) layout",
                effectiveBehaviorMode: .automatic,
                source: .automaticDefault
            )
        }
    }

    public static func bestMatchingRule(
        for candidate: WindowLayoutCandidate,
        normalizedBundle: String?,
        rules: [WindowBehaviorRuleRecord]
    ) -> WindowBehaviorRuleRecord? {
        var matching: [WindowBehaviorRuleRecord] = []
        for rule in rules where rule.isEnabled {
            let ruleBundle = rule.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !ruleBundle.isEmpty else { continue }
            if ruleBundle != "*" {
                guard let normalizedBundle, !normalizedBundle.isEmpty, ruleBundle == normalizedBundle else {
                    continue
                }
            }
            let matchesTitle: Bool
            switch rule.titleMatchKind {
            case .any:
                matchesTitle = true
            case .exact:
                matchesTitle = candidate.title == rule.titlePattern
            case .contains:
                matchesTitle = !rule.titlePattern.isEmpty
                    && candidate.title.localizedCaseInsensitiveContains(rule.titlePattern)
            case .regex:
                if rule.titlePattern.isEmpty {
                    matchesTitle = false
                } else if let regex = Self.compiledRegex(for: rule.titlePattern) {
                    let range = NSRange(candidate.title.startIndex..<candidate.title.endIndex, in: candidate.title)
                    matchesTitle = regex.firstMatch(in: candidate.title, options: [], range: range) != nil
                } else {
                    matchesTitle = false
                }
            }
            if matchesTitle {
                matching.append(rule)
            }
        }

        return matching.min { lhs, rhs in
            let lhsRank = matchKindRank(lhs.titleMatchKind)
            let rhsRank = matchKindRank(rhs.titleMatchKind)
            if lhsRank != rhsRank { return lhsRank > rhsRank }

            let lhsWildcard = lhs.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines) == "*" ? 0 : 1
            let rhsWildcard = rhs.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines) == "*" ? 0 : 1
            if lhsWildcard != rhsWildcard { return lhsWildcard > rhsWildcard }

            if lhs.titlePattern.count != rhs.titlePattern.count {
                return lhs.titlePattern.count > rhs.titlePattern.count
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static let compiledRegexCache = OSAllocatedUnfairLock<[String: NSRegularExpression?]>(initialState: [:])

    private static func compiledRegex(for pattern: String) -> NSRegularExpression? {
        if let cached = compiledRegexCache.withLock({ $0[pattern] }) {
            return cached
        }
        let compiled = try? NSRegularExpression(pattern: pattern, options: [])
        compiledRegexCache.withLock { cache in
            if cache.count >= 128 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[pattern] = compiled
        }
        return compiled
    }

    private static func matchKindRank(_ kind: WindowTitleMatchKindRecord) -> Int {
        switch kind {
        case .exact: return 4
        case .regex: return 3
        case .contains: return 2
        case .any: return 1
        }
    }

    /// Evaluates a cross-display window move against the destination display's mode override.
    public func handleCrossDisplayTransition(
        candidate: WindowLayoutCandidate,
        toDisplay monitor: MonitorSnapshot,
        stageMode: DefaultWindowMode
    ) -> WindowLayoutDecision {
        evaluate(candidate, stageMode: stageMode, displayStableKey: monitor.stableKey)
    }

    /// Computes centered CG/AX frame inside `monitor.safeAreaFrame` for `.center`-disposition windows.
    public func centeredFrame(
        for windowSize: CGSize,
        in monitor: MonitorSnapshot,
        fallbackScale: CGSize = CGSize(width: 0.65, height: 0.75)
    ) -> CGRect {
        let safe = monitor.safeAreaFrame
        let targetSize: CGSize
        if windowSize.width > 10 && windowSize.height > 10 {
            targetSize = windowSize
        } else {
            targetSize = CGSize(
                width: safe.width * min(max(fallbackScale.width, 0.2), 0.99),
                height: safe.height * min(max(fallbackScale.height, 0.2), 0.99)
            )
        }
        return LayoutGeometry.centeredRect(size: targetSize, within: safe)
    }

    private static func normalizeBundleIDs(_ list: [String]) -> Set<String> {
        Set(
            list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }
}
