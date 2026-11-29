import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Privacy and size controls for capturing an `AIStagingSnapshot`.
public struct AIStagingPrivacyOptions: Codable, Sendable, Equatable {
    public var redactWindowTitles: Bool
    public var maxWindows: Int
    public var maxTitleLength: Int
    public var includeMinimizedWindows: Bool
    public var excludeHiddenWindows: Bool
    public var onlyActiveStage: Bool

    private enum CodingKeys: String, CodingKey {
        case redactWindowTitles
        case maxWindows
        case maxTitleLength
        case includeMinimizedWindows
        case excludeHiddenWindows
        case onlyActiveStage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.redactWindowTitles = try container.decodeIfPresent(Bool.self, forKey: .redactWindowTitles) ?? false
        self.maxWindows = max(1, try container.decodeIfPresent(Int.self, forKey: .maxWindows) ?? 80)
        self.maxTitleLength = max(8, try container.decodeIfPresent(Int.self, forKey: .maxTitleLength) ?? 120)
        self.includeMinimizedWindows = try container.decodeIfPresent(Bool.self, forKey: .includeMinimizedWindows) ?? true
        self.excludeHiddenWindows = try container.decodeIfPresent(Bool.self, forKey: .excludeHiddenWindows) ?? false
        self.onlyActiveStage = try container.decodeIfPresent(Bool.self, forKey: .onlyActiveStage) ?? false
    }

    public init(
        redactWindowTitles: Bool = false,
        maxWindows: Int = 80,
        maxTitleLength: Int = 120,
        includeMinimizedWindows: Bool = true,
        excludeHiddenWindows: Bool = false,
        onlyActiveStage: Bool = false
    ) {
        self.redactWindowTitles = redactWindowTitles
        self.maxWindows = max(1, maxWindows)
        self.maxTitleLength = max(8, maxTitleLength)
        self.includeMinimizedWindows = includeMinimizedWindows
        self.excludeHiddenWindows = excludeHiddenWindows
        self.onlyActiveStage = onlyActiveStage
    }
}

/// Deterministic display descriptor included in `AIStagingSnapshot`.
public struct AIStagingDisplaySnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: String { stableKey }
    public let stableKey: String
    public let displayID: UInt32
    public let index: Int
    public let name: String
    public let isMain: Bool
    public let frame: PersistedRect
    public let safeArea: PersistedRect

    public init(
        stableKey: String,
        displayID: UInt32,
        index: Int,
        name: String,
        isMain: Bool,
        frame: PersistedRect,
        safeArea: PersistedRect
    ) {
        self.stableKey = stableKey
        self.displayID = displayID
        self.index = index
        self.name = name
        self.isMain = isMain
        self.frame = frame
        self.safeArea = safeArea
    }
}

/// Deterministic window descriptor included in `AIStagingSnapshot`.
public struct AIStagingWindowSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let pid: Int32
    public let bundleIdentifier: String
    public let appName: String
    public let title: String
    public let stageID: StageID?
    public let displayKey: String?
    public let frame: PersistedRect
    public let isFocused: Bool
    public let isMinimized: Bool
    public let isFullscreen: Bool
    public let isFloating: Bool
    public let isTileIgnored: Bool
    /// Optional document file URL or browser content URL enriching AI Staging context (P3-1).
    public let documentURL: String?
    public let contentURL: String?

    public init(
        windowID: WindowID,
        pid: Int32,
        bundleIdentifier: String,
        appName: String,
        title: String,
        stageID: StageID?,
        displayKey: String?,
        frame: PersistedRect,
        isFocused: Bool,
        isMinimized: Bool,
        isFullscreen: Bool,
        isFloating: Bool,
        isTileIgnored: Bool,
        documentURL: String? = nil,
        contentURL: String? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.stageID = stageID
        self.displayKey = displayKey
        self.frame = frame
        self.isFocused = isFocused
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
        self.isFloating = isFloating
        self.isTileIgnored = isTileIgnored
        self.documentURL = documentURL
        self.contentURL = contentURL
    }
}

/// Deterministic stage descriptor included in `AIStagingSnapshot`.
public struct AIStagingStageSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: StageID { stageID }
    public let stageID: StageID
    public let name: String
    public let mode: DefaultWindowMode
    public let orderIndex: Int
    public let isActive: Bool
    public let isPinned: Bool
    public let primaryDisplayKey: String?
    public let focusedWindowID: WindowID?
    public let assignedPresetID: UUID?
    public let windowIDs: [WindowID]

    public init(
        stageID: StageID,
        name: String,
        mode: DefaultWindowMode,
        orderIndex: Int,
        isActive: Bool,
        isPinned: Bool,
        primaryDisplayKey: String?,
        focusedWindowID: WindowID?,
        assignedPresetID: UUID?,
        windowIDs: [WindowID]
    ) {
        self.stageID = stageID
        self.name = name
        self.mode = mode
        self.orderIndex = orderIndex
        self.isActive = isActive
        self.isPinned = isPinned
        self.primaryDisplayKey = primaryDisplayKey
        self.focusedWindowID = focusedWindowID
        self.assignedPresetID = assignedPresetID
        self.windowIDs = windowIDs
    }
}

/// Summary of an available Bento/Tabbed layout preset for LLM selection.
public struct AIStagingPresetSnapshot: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { presetID }
    public let presetID: UUID
    public let name: String
    public let paneCount: Int
    public let isLockedStructure: Bool

    public init(
        presetID: UUID,
        name: String,
        paneCount: Int,
        isLockedStructure: Bool
    ) {
        self.presetID = presetID
        self.name = name
        self.paneCount = paneCount
        self.isLockedStructure = isLockedStructure
    }
}

/// Complete, deterministic snapshot of displays, stages, windows, presets, and running apps.
public struct AIStagingSnapshot: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let activeStageID: StageID?
    public let focusedWindowID: WindowID?
    public let displays: [AIStagingDisplaySnapshot]
    public let stages: [AIStagingStageSnapshot]
    public let windows: [AIStagingWindowSnapshot]
    public let availablePresets: [AIStagingPresetSnapshot]
    public let runningAppBundleIDs: [String]

    public init(
        capturedAt: Date = Date(),
        activeStageID: StageID?,
        focusedWindowID: WindowID?,
        displays: [AIStagingDisplaySnapshot],
        stages: [AIStagingStageSnapshot],
        windows: [AIStagingWindowSnapshot],
        availablePresets: [AIStagingPresetSnapshot],
        runningAppBundleIDs: [String]
    ) {
        self.capturedAt = capturedAt
        self.activeStageID = activeStageID
        self.focusedWindowID = focusedWindowID
        self.displays = displays
        self.stages = stages
        self.windows = windows
        self.availablePresets = availablePresets
        self.runningAppBundleIDs = runningAppBundleIDs
    }

    public func encodedJSONString(prettyPrinted: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    public func stage(for id: StageID) -> AIStagingStageSnapshot? {
        stages.first { $0.stageID == id }
    }

    public func stage(named name: String) -> AIStagingStageSnapshot? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = stages.first(where: { $0.name == trimmed }) {
            return exact
        }
        return stages.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public func window(for id: WindowID) -> AIStagingWindowSnapshot? {
        windows.first { $0.windowID == id }
    }

    public func display(forKey key: String) -> AIStagingDisplaySnapshot? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = displays.first(where: { $0.stableKey == trimmed }) {
            return exact
        }
        return displays.first {
            $0.stableKey.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }
}

/// Reason a window title/URL was redacted before AI Staging serialization.
public enum AIStagingRedactionReason: String, Codable, Sendable, Equatable {
    case excludedApp
    case popupApp
    case globalTitleRedaction
}

/// Audit record describing a window whose title/URL was redacted before prompt serialization.
public struct AIStagingRedactedWindowEntry: Identifiable, Codable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let appName: String
    public let bundleIdentifier: String
    public let reason: AIStagingRedactionReason

    public init(
        windowID: WindowID,
        appName: String,
        bundleIdentifier: String,
        reason: AIStagingRedactionReason
    ) {
        self.windowID = windowID
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.reason = reason
    }
}

/// Combined snapshot + redaction audit result returned by `AIStagingSnapshotCollector.captureWithAudit`.
public struct AIStagingSnapshotAuditResult: Sendable, Equatable {
    public let snapshot: AIStagingSnapshot
    public let redactedWindows: [AIStagingRedactedWindowEntry]

    public init(snapshot: AIStagingSnapshot, redactedWindows: [AIStagingRedactedWindowEntry]) {
        self.snapshot = snapshot
        self.redactedWindows = redactedWindows
    }
}

/// Captures deterministic `AIStagingSnapshot` instances from `StageManager`, `WindowTracker`,
/// `DisplayTopologyProviding`, `TabbedLayoutPresetStore`, and `WindowBehaviorRules`.
public enum AIStagingSnapshotCollector {
    @MainActor
    public static func capture(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        topologyProvider: any DisplayTopologyProviding,
        presetStore: TabbedLayoutPresetStore,
        behaviorRules: WindowBehaviorRules,
        options: AIStagingPrivacyOptions = AIStagingPrivacyOptions(),
        excludedBundleIDs: Set<String> = [],
        popupBundleIDs: Set<String> = [],
        urlContextProvider: (@MainActor (TrackedWindow) -> (documentURL: String?, contentURL: String?))? = nil,
        now: Date = Date()
    ) -> AIStagingSnapshot {
        captureWithAudit(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            options: options,
            excludedBundleIDs: excludedBundleIDs,
            popupBundleIDs: popupBundleIDs,
            urlContextProvider: urlContextProvider,
            now: now
        ).snapshot
    }

    @MainActor
    public static func captureWithAudit(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        topologyProvider: any DisplayTopologyProviding,
        presetStore: TabbedLayoutPresetStore,
        behaviorRules: WindowBehaviorRules,
        options: AIStagingPrivacyOptions = AIStagingPrivacyOptions(),
        excludedBundleIDs: Set<String> = [],
        popupBundleIDs: Set<String> = [],
        urlContextProvider: (@MainActor (TrackedWindow) -> (documentURL: String?, contentURL: String?))? = nil,
        now: Date = Date()
    ) -> AIStagingSnapshotAuditResult {
        let normalizedExcluded = Set(
            excludedBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let normalizedPopup = Set(
            popupBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let displays = topologyProvider.connectedMonitors()
            .sorted {
                if $0.index != $1.index { return $0.index < $1.index }
                return $0.stableKey < $1.stableKey
            }
            .map { monitor in
                AIStagingDisplaySnapshot(
                    stableKey: monitor.stableKey,
                    displayID: UInt32(monitor.displayID),
                    index: monitor.index,
                    name: monitor.displayName,
                    isMain: monitor.isMain,
                    frame: PersistedRect(monitor.frame),
                    safeArea: PersistedRect(monitor.safeAreaFrame)
                )
            }

        let sortedStages = stageManager.stages.sorted {
            if $0.orderIndex != $1.orderIndex { return $0.orderIndex < $1.orderIndex }
            return $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
        }

        var stageOrderByWindow: [WindowID: (orderIndex: Int, stageID: StageID, mode: DefaultWindowMode)] = [:]
        var stageIDsByWindow: [WindowID: Set<StageID>] = [:]
        for stage in sortedStages {
            for wid in stage.windows {
                stageIDsByWindow[wid, default: []].insert(stage.id)
                if stageOrderByWindow[wid] == nil || stage.id == stageManager.activeStageID {
                    stageOrderByWindow[wid] = (stage.orderIndex, stage.id, stage.mode)
                }
            }
        }

        let includedStages = options.onlyActiveStage
            ? sortedStages.filter { $0.id == stageManager.activeStageID }
            : sortedStages

        let stageSnapshots = includedStages.map { stage -> AIStagingStageSnapshot in
            AIStagingStageSnapshot(
                stageID: stage.id,
                name: stage.name,
                mode: stage.mode,
                orderIndex: stage.orderIndex,
                isActive: stage.id == stageManager.activeStageID,
                isPinned: stage.isPinned,
                primaryDisplayKey: stage.primaryDisplayKey,
                focusedWindowID: stage.focusedWindowID,
                assignedPresetID: presetStore.assignedPresetID(for: stage.id),
                windowIDs: stage.windows
            )
        }

        let trackedWindows = windowTracker.windows.filter { tracked in
            if !options.includeMinimizedWindows && tracked.isMinimized {
                return false
            }
            if options.excludeHiddenWindows && tracked.isHiddenByApp {
                return false
            }
            if options.onlyActiveStage {
                guard let activeID = stageManager.activeStageID,
                      stageIDsByWindow[tracked.windowID]?.contains(activeID) == true else {
                    return false
                }
            }
            return true
        }

        let sortedWindows = trackedWindows.sorted { lhs, rhs in
            let lhsOrder = stageOrderByWindow[lhs.windowID]?.orderIndex ?? Int.max
            let rhsOrder = stageOrderByWindow[rhs.windowID]?.orderIndex ?? Int.max
            if lhsOrder != rhsOrder {
                return lhsOrder < rhsOrder
            }
            return lhs.windowID.rawValue < rhs.windowID.rawValue
        }

        let limitedWindows = Array(sortedWindows.prefix(options.maxWindows))
        var bundleSet = Set<String>()
        var redactedWindows: [AIStagingRedactedWindowEntry] = []

        let windowSnapshots = limitedWindows.map { tracked -> AIStagingWindowSnapshot in
            let stageInfo = stageOrderByWindow[tracked.windowID]
            let bundle = (tracked.bundleIdentifier ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !bundle.isEmpty {
                bundleSet.insert(bundle)
            }
            let normalizedBundle = bundle.lowercased()
            let appName = (tracked.appName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? (bundle.isEmpty ? "Unknown App" : bundle)

            let isPopupApp = !normalizedBundle.isEmpty && normalizedPopup.contains(normalizedBundle)
            let isExcludedApp = !normalizedBundle.isEmpty && (
                normalizedExcluded.contains(normalizedBundle)
                    || stageManager.policy.isStageExcluded(bundleIdentifier: bundle)
            )
            let shouldRedactThisWindow = options.redactWindowTitles || isPopupApp || isExcludedApp

            let sanitizedTitle: String
            if shouldRedactThisWindow {
                sanitizedTitle = "[Redacted]"
                let reason: AIStagingRedactionReason = isPopupApp
                    ? .popupApp
                    : (isExcludedApp ? .excludedApp : .globalTitleRedaction)
                redactedWindows.append(
                    AIStagingRedactedWindowEntry(
                        windowID: tracked.windowID,
                        appName: appName,
                        bundleIdentifier: bundle,
                        reason: reason
                    )
                )
            } else {
                sanitizedTitle = sanitizeTitle(tracked.title, options: options)
            }

            let layoutCandidate = WindowLayoutCandidate(trackedWindow: tracked)
            let decision = behaviorRules.evaluate(
                layoutCandidate,
                stageMode: stageInfo?.mode ?? .native,
                displayStableKey: tracked.displayStableKey
            )

            let trackedDocumentURL: String? = shouldRedactThisWindow ? nil : tracked.documentURL.flatMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let rawExplicitContext = shouldRedactThisWindow ? (nil, nil) : (urlContextProvider?(tracked) ?? (nil, nil))
            let explicitDocumentURL = rawExplicitContext.0.flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let explicitContentURL = rawExplicitContext.1.flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            let inferredURL = shouldRedactThisWindow ? nil : extractEmbeddedURL(from: tracked.title)
            let resolvedDocumentURL = explicitDocumentURL
                ?? trackedDocumentURL
                ?? (inferredURL?.hasPrefix("file://") == true ? inferredURL : nil)
            let resolvedContentURL = explicitContentURL
                ?? (inferredURL?.hasPrefix("http") == true ? inferredURL : nil)

            return AIStagingWindowSnapshot(
                windowID: tracked.windowID,
                pid: Int32(tracked.pid),
                bundleIdentifier: bundle,
                appName: appName,
                title: sanitizedTitle,
                stageID: stageInfo?.stageID,
                displayKey: tracked.displayStableKey,
                frame: PersistedRect(tracked.frame),
                isFocused: tracked.isFocused || windowTracker.focusedWindowID == tracked.windowID,
                isMinimized: tracked.isMinimized,
                isFullscreen: tracked.isFullscreen,
                isFloating: decision.disposition == .float,
                isTileIgnored: decision.disposition == .ignoreTile,
                documentURL: resolvedDocumentURL,
                contentURL: resolvedContentURL
            )
        }

        let presetSnapshots = presetStore.allPresets()
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { preset in
                AIStagingPresetSnapshot(
                    presetID: preset.id,
                    name: preset.name,
                    paneCount: preset.rootNode.paneCount,
                    isLockedStructure: preset.isLockedStructure
                )
            }

        let snapshot = AIStagingSnapshot(
            capturedAt: now,
            activeStageID: stageManager.activeStageID,
            focusedWindowID: windowTracker.focusedWindowID,
            displays: displays,
            stages: stageSnapshots,
            windows: windowSnapshots,
            availablePresets: presetSnapshots,
            runningAppBundleIDs: bundleSet.sorted()
        )
        return AIStagingSnapshotAuditResult(snapshot: snapshot, redactedWindows: redactedWindows)
    }

    private static func sanitizeTitle(_ raw: String, options: AIStagingPrivacyOptions) -> String {
        if options.redactWindowTitles {
            return "[Redacted]"
        }
        let collapsed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > options.maxTitleLength else {
            return collapsed
        }
        let endIdx = collapsed.index(collapsed.startIndex, offsetBy: max(1, options.maxTitleLength - 1))
        return String(collapsed[..<endIdx]) + "…"
    }

    internal static func extractEmbeddedURL(from title: String) -> String? {
        for token in title.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" || $0 == "[" || $0 == "]" }) {
            let candidate = String(token)
            if candidate.hasPrefix("https://") || candidate.hasPrefix("http://") || candidate.hasPrefix("file://") {
                return candidate
            }
        }
        return nil
    }
}
