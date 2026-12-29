import AppKit
import CoreGraphics
import Darwin
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

public struct PersistedPaneTabSlot: Codable, Sendable, Equatable {
    public var windowID: WindowID
    public var bundleIdentifier: String
    public var appName: String
    public var title: String?
    public var windowIndexHint: Int?
    public var lastKnownFrame: PersistedRect?
    public var isActiveTab: Bool

    public init(
        windowID: WindowID,
        bundleIdentifier: String,
        appName: String,
        title: String? = nil,
        windowIndexHint: Int? = nil,
        lastKnownFrame: PersistedRect? = nil,
        isActiveTab: Bool = false
    ) {
        self.windowID = windowID
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.windowIndexHint = windowIndexHint
        self.lastKnownFrame = lastKnownFrame
        self.isActiveTab = isActiveTab
    }
}

public struct PersistedPaneTabBlueprint: Codable, Sendable, Equatable {
    public var paneID: UUID
    public var slots: [PersistedPaneTabSlot]
    public var activeTabIndex: Int

    public init(paneID: UUID, slots: [PersistedPaneTabSlot], activeTabIndex: Int = 0) {
        self.paneID = paneID
        self.slots = slots
        self.activeTabIndex = activeTabIndex
    }
}

public struct PersistedBentoPaneEntry: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var displayKey: String
    public var paneStates: [BentoPaneRuntimeState]
    public var tabBlueprints: [PersistedPaneTabBlueprint]?

    public init(
        stageID: StageID,
        displayKey: String,
        paneStates: [BentoPaneRuntimeState],
        tabBlueprints: [PersistedPaneTabBlueprint]? = nil
    ) {
        self.stageID = stageID
        self.displayKey = displayKey
        self.paneStates = paneStates
        self.tabBlueprints = tabBlueprints
    }
}

public struct PersistedTileTreeEntry: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var displayKey: String
    public var tree: TileTreeRoot

    public init(stageID: StageID, displayKey: String, tree: TileTreeRoot) {
        self.stageID = stageID
        self.displayKey = displayKey
        self.tree = tree
    }
}

public struct PersistedWindowFrameEntry: Codable, Sendable, Equatable {
    public var windowID: WindowID
    public var rect: PersistedRect

    public init(windowID: WindowID, rect: PersistedRect) {
        self.windowID = windowID
        self.rect = rect
    }
}

public struct PersistedSavedNativeFramesEntry: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var frames: [PersistedWindowFrameEntry]

    public init(stageID: StageID, frames: [PersistedWindowFrameEntry]) {
        self.stageID = stageID
        self.frames = frames
    }
}

public struct PersistedStageLayoutSnapshot: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var assignedPresetID: UUID?
    public var windowRecords: [WindowIdentityRecord]
    public var canvasBoundsOverride: PersistedRect?
    public var canvasBoundsOverridesByDisplay: [String: PersistedRect]?

    public init(
        stageID: StageID,
        assignedPresetID: UUID? = nil,
        windowRecords: [WindowIdentityRecord] = [],
        canvasBoundsOverride: PersistedRect? = nil,
        canvasBoundsOverridesByDisplay: [String: PersistedRect]? = nil
    ) {
        self.stageID = stageID
        self.assignedPresetID = assignedPresetID
        self.windowRecords = windowRecords
        self.canvasBoundsOverride = canvasBoundsOverride
        self.canvasBoundsOverridesByDisplay = canvasBoundsOverridesByDisplay
    }
}

public struct PersistedRecentClosedTabSlot: Codable, Sendable, Equatable {
    public var closedWindowID: WindowID
    public var closedPID: pid_t
    public var stageID: StageID
    public var displayKey: String
    public var paneID: UUID
    public var tabIndex: Int
    public var wasActiveTab: Bool
    public var bundleIdentifier: String
    public var normalizedTitle: String
    public var closedAt: Date

    public init(
        closedWindowID: WindowID,
        closedPID: pid_t,
        stageID: StageID,
        displayKey: String,
        paneID: UUID,
        tabIndex: Int,
        wasActiveTab: Bool,
        bundleIdentifier: String,
        normalizedTitle: String,
        closedAt: Date
    ) {
        self.closedWindowID = closedWindowID
        self.closedPID = closedPID
        self.stageID = stageID
        self.displayKey = displayKey
        self.paneID = paneID
        self.tabIndex = tabIndex
        self.wasActiveTab = wasActiveTab
        self.bundleIdentifier = bundleIdentifier
        self.normalizedTitle = normalizedTitle
        self.closedAt = closedAt
    }
}

public struct RuntimeWorkspaceLayoutRecord: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var savedAt: Date
    public var activeStageID: StageID?
    public var activeStageIDByDisplay: [String: StageID]
    public var stageSnapshots: [PersistedStageLayoutSnapshot]
    public var bentoPaneEntries: [PersistedBentoPaneEntry]
    public var tileTreeEntries: [PersistedTileTreeEntry]
    public var savedNativeFrameEntries: [PersistedSavedNativeFramesEntry]
    public var showInAllStagesWindowIDs: [WindowID]
    public var recentClosedStageOrigins: [PersistedRecentClosedStageOrigin]?
    public var recentClosedTabSlots: [PersistedRecentClosedTabSlot]?
    public var historicalStageOrigins: [PersistedHistoricalStageOrigin]?
    public var historicalTabSlots: [PersistedRecentClosedTabSlot]?
    public var bootSessionUUID: String?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        savedAt: Date = Date(),
        activeStageID: StageID? = nil,
        activeStageIDByDisplay: [String: StageID] = [:],
        stageSnapshots: [PersistedStageLayoutSnapshot] = [],
        bentoPaneEntries: [PersistedBentoPaneEntry] = [],
        tileTreeEntries: [PersistedTileTreeEntry] = [],
        savedNativeFrameEntries: [PersistedSavedNativeFramesEntry] = [],
        showInAllStagesWindowIDs: [WindowID] = [],
        recentClosedStageOrigins: [PersistedRecentClosedStageOrigin]? = nil,
        recentClosedTabSlots: [PersistedRecentClosedTabSlot]? = nil,
        historicalStageOrigins: [PersistedHistoricalStageOrigin]? = nil,
        historicalTabSlots: [PersistedRecentClosedTabSlot]? = nil,
        bootSessionUUID: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.activeStageID = activeStageID
        self.activeStageIDByDisplay = activeStageIDByDisplay
        self.stageSnapshots = stageSnapshots
        self.bentoPaneEntries = bentoPaneEntries
        self.tileTreeEntries = tileTreeEntries
        self.savedNativeFrameEntries = savedNativeFrameEntries
        self.showInAllStagesWindowIDs = showInAllStagesWindowIDs
        self.recentClosedStageOrigins = recentClosedStageOrigins
        self.recentClosedTabSlots = recentClosedTabSlots
        self.historicalStageOrigins = historicalStageOrigins
        self.historicalTabSlots = historicalTabSlots
        self.bootSessionUUID = bootSessionUUID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case savedAt
        case activeStageID
        case activeStageIDByDisplay
        case stageSnapshots
        case bentoPaneEntries
        case tileTreeEntries
        case savedNativeFrameEntries
        case showInAllStagesWindowIDs
        case recentClosedStageOrigins
        case recentClosedTabSlots
        case historicalStageOrigins
        case historicalTabSlots
        case bootSessionUUID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        activeStageID = try container.decodeIfPresent(StageID.self, forKey: .activeStageID)
        activeStageIDByDisplay = try container.decodeIfPresent([String: StageID].self, forKey: .activeStageIDByDisplay) ?? [:]
        stageSnapshots = try container.decodeIfPresent([PersistedStageLayoutSnapshot].self, forKey: .stageSnapshots) ?? []
        bentoPaneEntries = try container.decodeIfPresent([PersistedBentoPaneEntry].self, forKey: .bentoPaneEntries) ?? []
        tileTreeEntries = try container.decodeIfPresent([PersistedTileTreeEntry].self, forKey: .tileTreeEntries) ?? []
        savedNativeFrameEntries = try container.decodeIfPresent([PersistedSavedNativeFramesEntry].self, forKey: .savedNativeFrameEntries) ?? []
        showInAllStagesWindowIDs = try container.decodeIfPresent([WindowID].self, forKey: .showInAllStagesWindowIDs) ?? []
        recentClosedStageOrigins = try container.decodeIfPresent([PersistedRecentClosedStageOrigin].self, forKey: .recentClosedStageOrigins)
        recentClosedTabSlots = try container.decodeIfPresent([PersistedRecentClosedTabSlot].self, forKey: .recentClosedTabSlots)
        historicalStageOrigins = try container.decodeIfPresent([PersistedHistoricalStageOrigin].self, forKey: .historicalStageOrigins)
        historicalTabSlots = try container.decodeIfPresent([PersistedRecentClosedTabSlot].self, forKey: .historicalTabSlots)
        bootSessionUUID = try container.decodeIfPresent(String.self, forKey: .bootSessionUUID)
    }
}

extension AppContainer {
    private static let preShutdownBaselineRetentionSeconds: TimeInterval = 180.0

    public nonisolated static func currentSystemBootSessionUUID() -> String? {
        var size: Int = 0
        guard Darwin.sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0,
              size > 1 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard Darwin.sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let trimmed = buffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    internal static func didSystemReboot(
        savedBootSessionUUID: String?,
        currentBootSessionUUID: String?
    ) -> Bool {
        guard let saved = savedBootSessionUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty,
              let current = currentBootSessionUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty else {
            return false
        }
        return saved.caseInsensitiveCompare(current) != .orderedSame
    }

    internal static func isExactLiveWindowMatch(
        record: WindowIdentityRecord,
        liveWindow: TrackedWindow,
        didSystemReboot: Bool
    ) -> Bool {
        guard !didSystemReboot, record.windowID == liveWindow.windowID else {
            return false
        }
        let savedBundle = record.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let liveBundle = (liveWindow.bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !savedBundle.isEmpty && !liveBundle.isEmpty && savedBundle != liveBundle {
            return false
        }
        if record.pid > 0 && liveWindow.pid > 0 && record.pid != liveWindow.pid {
            return false
        }
        return true
    }

    internal static func layoutRecordWindowCounts(
        _ record: RuntimeWorkspaceLayoutRecord
    ) -> (stageWindows: Int, tabbedWindows: Int) {
        let stageWindows = Set(record.stageSnapshots.flatMap { $0.windowRecords.map(\.windowID) }).count
        let tabbedWindows = record.bentoPaneEntries.reduce(0) { acc, entry in
            if let blueprints = entry.tabBlueprints {
                return acc + blueprints.reduce(0) { $0 + $1.slots.count }
            }
            return acc + entry.paneStates.reduce(0) { $0 + $1.windowIDs.count }
        }
        return (stageWindows, tabbedWindows)
    }

    func updatePreShutdownLayoutBaselineIfHealthy(
        from record: RuntimeWorkspaceLayoutRecord? = nil,
        force: Bool = false
    ) {
        guard !isSystemPoweringOff && !isShutDown else { return }
        let snapshot = record ?? captureWorkspaceLayoutRecord(updateBaseline: false)
        let counts = Self.layoutRecordWindowCounts(snapshot)
        let nowDate = stageManager.currentTime()
        if force || preShutdownLayoutBaseline == nil {
            preShutdownLayoutBaseline = HealthyWorkspaceLayoutBaseline(
                capturedAt: nowDate,
                totalStageWindows: counts.stageWindows,
                totalTabbedWindows: counts.tabbedWindows,
                record: snapshot
            )
            return
        }
        guard let existing = preShutdownLayoutBaseline else { return }
        let elapsed = max(0, nowDate.timeIntervalSince(existing.capturedAt))
        let isSteadyOrGrowing = counts.stageWindows >= existing.totalStageWindows
            && counts.tabbedWindows >= existing.totalTabbedWindows
        if isSteadyOrGrowing || elapsed >= Self.preShutdownBaselineRetentionSeconds {
            preShutdownLayoutBaseline = HealthyWorkspaceLayoutBaseline(
                capturedAt: nowDate,
                totalStageWindows: counts.stageWindows,
                totalTabbedWindows: counts.tabbedWindows,
                record: snapshot
            )
        }
    }

    func resolveWorkspaceLayoutRecordForShutdown() -> RuntimeWorkspaceLayoutRecord {
        let current = captureWorkspaceLayoutRecord(updateBaseline: false)
        let currentCounts = Self.layoutRecordWindowCounts(current)
        if let baseline = preShutdownLayoutBaseline {
            let elapsed = max(0, stageManager.currentTime().timeIntervalSince(baseline.capturedAt))
            if elapsed <= Self.preShutdownBaselineRetentionSeconds,
               (baseline.totalStageWindows > currentCounts.stageWindows
                || baseline.totalTabbedWindows > currentCounts.tabbedWindows) {
                var preserved = baseline.record
                preserved.savedAt = Date()
                preserved.bootSessionUUID = bootSessionUUIDProvider()
                let mergedOrigins = current.recentClosedStageOrigins ?? baseline.record.recentClosedStageOrigins
                let mergedSlots = current.recentClosedTabSlots ?? baseline.record.recentClosedTabSlots
                let mergedHistoricalOrigins = current.historicalStageOrigins ?? baseline.record.historicalStageOrigins
                let mergedHistoricalSlots = current.historicalTabSlots ?? baseline.record.historicalTabSlots
                preserved.recentClosedStageOrigins = mergedOrigins
                preserved.recentClosedTabSlots = mergedSlots
                preserved.historicalStageOrigins = mergedHistoricalOrigins
                preserved.historicalTabSlots = mergedHistoricalSlots
                return preserved
            }
        }
        return current
    }

    public func handleSystemWillPowerOff(reason: String = "systemPowerOff") {
        guard !isSystemPoweringOff else { return }
        isSystemPoweringOff = true
        stageManager.isSystemPoweringOff = true
        dailyRhythmManager.flushRuntimeState()
        workspaceLayoutSaveDebounceTask?.cancel()
        workspaceLayoutSaveDebounceTask = nil
        autoRetileTask?.cancel()
        autoRetileTask = nil
        guard isStarted && !isShutDown else { return }
        let resolved = resolveWorkspaceLayoutRecordForShutdown()
        let counts = Self.layoutRecordWindowCounts(resolved)
        _ = persistWorkspaceLayoutRecordSynchronously(resolved, reason: .manual)
        OpenStageLog.persistence.info(
            "Froze workspace layout for system power-off (reason=\(reason), stageWindows=\(counts.stageWindows), tabbedWindows=\(counts.tabbedWindows))."
        )
    }

    private static func isUnmanageableCompactBubble(
        subrole: String?,
        bundleIdentifier: String?,
        frame: CGRect?,
        isMinimized: Bool,
        isFullscreen: Bool,
        liveWindow: TrackedWindow? = nil
    ) -> Bool {
        guard let effectiveFrame = liveWindow?.frame ?? frame else {
            return false
        }
        let isMain = liveWindow.map { $0.isMain || $0.isFocused } ?? false
        return LiveAXClient.isSmallTransientDialogOrBubble(
            subrole: liveWindow?.fingerprint.subrole ?? subrole,
            bundleIdentifier: liveWindow?.bundleIdentifier ?? bundleIdentifier,
            frame: effectiveFrame,
            isMain: isMain,
            isMinimized: liveWindow?.isMinimized ?? isMinimized,
            isFullscreen: liveWindow?.isFullscreen ?? isFullscreen
        )
    }

    private static func isUnmanageablePersistedBubble(
        _ rec: WindowIdentityRecord,
        liveWindow: TrackedWindow? = nil
    ) -> Bool {
        isUnmanageableCompactBubble(
            subrole: rec.subrole,
            bundleIdentifier: rec.bundleIdentifier,
            frame: rec.lastKnownFrame?.cgRect,
            isMinimized: rec.isMinimized,
            isFullscreen: rec.isNativeFullScreen,
            liveWindow: liveWindow
        )
    }

    private static func isUnmanageableBlueprintSlot(
        _ slot: PersistedPaneTabSlot,
        liveWindow: TrackedWindow? = nil
    ) -> Bool {
        isUnmanageableCompactBubble(
            subrole: nil,
            bundleIdentifier: slot.bundleIdentifier,
            frame: slot.lastKnownFrame?.cgRect,
            isMinimized: false,
            isFullscreen: false,
            liveWindow: liveWindow
        )
    }

    private static func remapTileNode(_ node: TileNode, windowMap: [WindowID: WindowID]) -> TileNode {
        switch node {
        case let .leaf(leaf):
            let mappedID = windowMap[leaf.windowID] ?? leaf.windowID
            return .leaf(WindowLeaf(id: leaf.id, windowID: mappedID))
        case let .split(split):
            return .split(
                SplitNode(
                    id: split.id,
                    axis: split.axis,
                    ratio: split.ratio,
                    first: remapTileNode(split.first, windowMap: windowMap),
                    second: remapTileNode(split.second, windowMap: windowMap)
                )
            )
        }
    }

    private func pruneExpiredPendingRebootBlueprintsIfNeeded() {
        if let expiresAt = pendingRebootBlueprintExpiresAt, Date() > expiresAt {
            var retainedPaneBlueprints: [StageDisplayKey: [UUID: [PersistedPaneTabSlot]]] = [:]
            for (sdKey, byPane) in pendingPaneTabBlueprintsBySDKey {
                guard let stage = stageManager.stage(for: sdKey.stageID) else { continue }
                let stageWindows = Set(stage.windows)
                var retainedByPane: [UUID: [PersistedPaneTabSlot]] = [:]
                for (paneID, slots) in byPane {
                    let kept = slots.filter { stageWindows.contains($0.windowID) }
                    if !kept.isEmpty {
                        retainedByPane[paneID] = kept
                    }
                }
                if !retainedByPane.isEmpty {
                    retainedPaneBlueprints[sdKey] = retainedByPane
                }
            }
            var retainedStageBlueprints: [StageID: [WindowIdentityRecord]] = [:]
            for (stageID, records) in pendingStageWindowBlueprintsByStageID {
                guard let stage = stageManager.stage(for: stageID) else { continue }
                let stageWindows = Set(stage.windows)
                let kept = records.filter { stageWindows.contains($0.windowID) }
                if !kept.isEmpty {
                    retainedStageBlueprints[stageID] = kept
                }
            }
            pendingPaneTabBlueprintsBySDKey = retainedPaneBlueprints
            pendingStageWindowBlueprintsByStageID = retainedStageBlueprints
            claimedRebootLiveWindowIDs.removeAll()
            pendingRebootBlueprintExpiresAt = (retainedPaneBlueprints.isEmpty && retainedStageBlueprints.isEmpty)
                ? nil
                : Date().addingTimeInterval(30 * 60)
        }
    }

    public func captureWorkspaceLayoutRecord(updateBaseline: Bool = true) -> RuntimeWorkspaceLayoutRecord {
        pruneExpiredPendingRebootBlueprintsIfNeeded()
        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        let stageSnapshots: [PersistedStageLayoutSnapshot] = stageManager.stages.map { stage in
            var seenRecordIDs = Set<WindowID>()
            var orderedRecords: [WindowIdentityRecord] = stage.windows.compactMap { wid in
                seenRecordIDs.insert(wid)
                if var rec = stage.windowRecords[wid] {
                    if let tracked = windowTracker.window(for: wid),
                       !stashedIDs.contains(wid) {
                        let resolvedDisplayKey = tracked.displayStableKey ?? rec.displayKey ?? stage.primaryDisplayKey ?? ""
                        let displayActiveStageID = resolvedDisplayKey.isEmpty
                            ? nil
                            : stageManager.activeStageID(forDisplayKey: resolvedDisplayKey)
                        let isStageActiveForWindow = displayActiveStageID.map { stage.id == $0 }
                            ?? (stage.id == stageManager.activeStageID)
                        if isStageActiveForWindow {
                            rec.lastKnownFrame = PersistedRect(tracked.frame)
                            rec.displayKey = tracked.displayStableKey ?? rec.displayKey
                        }
                        if !tracked.title.isEmpty {
                            rec.title = tracked.title
                        }
                    }
                    return rec
                }
                if let tracked = windowTracker.window(for: wid) {
                    return Stage.identityRecord(from: tracked)
                }
                return nil
            }
            if let pendingRecords = pendingStageWindowBlueprintsByStageID[stage.id] {
                for pendingRec in pendingRecords where seenRecordIDs.insert(pendingRec.windowID).inserted {
                    orderedRecords.append(pendingRec)
                }
            }
            var perDisplayBounds: [String: PersistedRect] = [:]
            for (sdKey, rect) in canvasBoundsOverrideByStageDisplay where sdKey.stageID == stage.id {
                perDisplayBounds[sdKey.displayKey] = rect
            }
            return PersistedStageLayoutSnapshot(
                stageID: stage.id,
                assignedPresetID: tabbedPresetStore.assignedPresetID(for: stage.id)
                    ?? lastKnownBentoPresetIDByStage[stage.id],
                windowRecords: orderedRecords,
                canvasBoundsOverride: canvasBoundsOverrideByStage[stage.id],
                canvasBoundsOverridesByDisplay: perDisplayBounds.isEmpty ? nil : perDisplayBounds
            )
        }

        let allSDKeys = Set(bentoPaneStatesByStageDisplay.keys).union(pendingPaneTabBlueprintsBySDKey.keys)
        let bentoPaneEntries: [PersistedBentoPaneEntry] = allSDKeys
            .map { key in
                let paneMap = bentoPaneStatesByStageDisplay[key] ?? [:]
                let pendingByPane = pendingPaneTabBlueprintsBySDKey[key] ?? [:]
                let ownerStage = stageManager.stage(for: key.stageID)
                let isStageActiveOnDisplay = stageManager.activeStageID(forDisplayKey: key.displayKey) == key.stageID
                    || (stageManager.activeStageID == key.stageID)
                let allPaneIDs = Set(paneMap.keys).union(pendingByPane.keys).sorted { $0.uuidString < $1.uuidString }
                var blueprints: [PersistedPaneTabBlueprint] = []
                for paneID in allPaneIDs {
                    let paneState = paneMap[paneID]
                    let activeWID = paneState?.activeWindowID
                    var slots: [PersistedPaneTabSlot] = []
                    var seenSlotIDs = Set<WindowID>()
                    if let paneState {
                        for (tabIndex, wid) in paneState.windowIDs.enumerated() {
                            seenSlotIDs.insert(wid)
                            let rec = ownerStage?.windowRecords[wid]
                            let tracked = windowTracker.window(for: wid)
                            let frame: PersistedRect? = {
                                if let tracked, !stashedIDs.contains(wid), isStageActiveOnDisplay {
                                    return PersistedRect(tracked.frame)
                                }
                                return rec?.lastKnownFrame ?? tracked.map { PersistedRect($0.frame) }
                            }()
                            slots.append(
                                PersistedPaneTabSlot(
                                    windowID: wid,
                                    bundleIdentifier: tracked?.bundleIdentifier ?? rec?.bundleIdentifier ?? "",
                                    appName: tracked?.appName ?? rec?.appName ?? "",
                                    title: (tracked?.title.isEmpty == false ? tracked?.title : nil) ?? rec?.title,
                                    windowIndexHint: tabIndex,
                                    lastKnownFrame: frame,
                                    isActiveTab: activeWID == wid
                                )
                            )
                        }
                    }
                    if let pendingSlots = pendingByPane[paneID] {
                        for pendingSlot in pendingSlots where seenSlotIDs.insert(pendingSlot.windowID).inserted {
                            var copy = pendingSlot
                            copy.windowIndexHint = slots.count
                            if slots.contains(where: \.isActiveTab) {
                                copy.isActiveTab = false
                            }
                            slots.append(copy)
                        }
                    }
                    if !slots.isEmpty {
                        let activeIdx = slots.firstIndex(where: \.isActiveTab) ?? paneState?.activeTabIndex ?? 0
                        blueprints.append(
                            PersistedPaneTabBlueprint(
                                paneID: paneID,
                                slots: slots,
                                activeTabIndex: min(max(0, activeIdx), slots.count - 1)
                            )
                        )
                    }
                }
                return PersistedBentoPaneEntry(
                    stageID: key.stageID,
                    displayKey: key.displayKey,
                    paneStates: paneMap.values.sorted { $0.id.uuidString < $1.id.uuidString },
                    tabBlueprints: blueprints.isEmpty ? nil : blueprints
                )
            }
            .sorted { ($0.stageID.rawValue.uuidString, $0.displayKey) < ($1.stageID.rawValue.uuidString, $1.displayKey) }

        let tileTreeEntries: [PersistedTileTreeEntry] = tileTreesByStageDisplay
            .map { key, tree in
                PersistedTileTreeEntry(
                    stageID: key.stageID,
                    displayKey: key.displayKey,
                    tree: tree
                )
            }
            .sorted { ($0.stageID.rawValue.uuidString, $0.displayKey) < ($1.stageID.rawValue.uuidString, $1.displayKey) }

        let savedNativeEntries: [PersistedSavedNativeFramesEntry] = savedNativeFramesByStage
            .map { stageID, frames in
                let list = frames
                    .map { PersistedWindowFrameEntry(windowID: $0.key, rect: PersistedRect($0.value)) }
                    .sorted { $0.windowID.rawValue < $1.windowID.rawValue }
                return PersistedSavedNativeFramesEntry(stageID: stageID, frames: list)
            }
            .sorted { $0.stageID.rawValue.uuidString < $1.stageID.rawValue.uuidString }

        refreshHistoricalTabSlotsFromLivePanes()
        let persistedOrigins = stageManager.snapshotRecentClosedOrigins()
        let persistedTabSlots = snapshotRecentClosedTabSlots()
        let persistedHistoricalOrigins = stageManager.snapshotHistoricalStageOrigins()
        let persistedHistoricalSlots = snapshotHistoricalTabSlots()

        let record = RuntimeWorkspaceLayoutRecord(
            savedAt: Date(),
            activeStageID: stageManager.activeStageID,
            activeStageIDByDisplay: stageManager.activeStageIDByDisplay,
            stageSnapshots: stageSnapshots,
            bentoPaneEntries: bentoPaneEntries,
            tileTreeEntries: tileTreeEntries,
            savedNativeFrameEntries: savedNativeEntries,
            showInAllStagesWindowIDs: Array(stageManager.showInAllStagesWindowIDs).sorted { $0.rawValue < $1.rawValue },
            recentClosedStageOrigins: persistedOrigins.isEmpty ? nil : persistedOrigins,
            recentClosedTabSlots: persistedTabSlots.isEmpty ? nil : persistedTabSlots,
            historicalStageOrigins: persistedHistoricalOrigins.isEmpty ? nil : persistedHistoricalOrigins,
            historicalTabSlots: persistedHistoricalSlots.isEmpty ? nil : persistedHistoricalSlots,
            bootSessionUUID: bootSessionUUIDProvider()
        )
        if updateBaseline && !isSystemPoweringOff && !isShutDown {
            updatePreShutdownLayoutBaselineIfHealthy(from: record)
        }
        return record
    }

    private static func workspaceLayoutSemanticDigest(for record: RuntimeWorkspaceLayoutRecord) -> Data? {
        var normalized = record
        normalized.savedAt = Date(timeIntervalSince1970: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(normalized)
    }

    private var compactWorkspaceLayoutFile: DurableFile {
        DurableFile(useFullFsync: durableFile.useFullFsync, prettyPrinted: false)
    }

    @discardableResult
    func persistWorkspaceLayoutRecordSynchronously(
        _ record: RuntimeWorkspaceLayoutRecord,
        reason: CheckpointReason
    ) -> Bool {
        let digest = Self.workspaceLayoutSemanticDigest(for: record)
        let fileURL = paths.workspaceLayoutURL
        let file = compactWorkspaceLayoutFile
        var writeSucceeded = false
        workspaceSaveWriteQueue.sync {
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try file.writeAtomically(record, to: fileURL)
                writeSucceeded = true
            } catch {
                OpenStageLog.persistence.warning("Failed to persist workspace layout snapshot: \(error.localizedDescription)")
            }
        }
        guard writeSucceeded else { return false }
        lastPersistedWorkspaceLayoutDigest = digest
        workspaceLayoutDiskWriteCount &+= 1
        _ = try? continuityCoordinator.captureCheckpoint(reason: reason)
        return true
    }

    @discardableResult
    public func saveWorkspaceLayoutNow(reason: CheckpointReason = .periodic) -> Bool {
        if isSystemPoweringOff {
            let preserved = resolveWorkspaceLayoutRecordForShutdown()
            return persistWorkspaceLayoutRecordSynchronously(preserved, reason: .manual)
        }
        let record = captureWorkspaceLayoutRecord()
        let digest = Self.workspaceLayoutSemanticDigest(for: record)
        let fileURL = paths.workspaceLayoutURL
        let fileExists = FileManager.default.fileExists(atPath: fileURL.path)
        if reason == .periodic,
           fileExists,
           let digest,
           digest == lastPersistedWorkspaceLayoutDigest {
            return true
        }
        return persistWorkspaceLayoutRecordSynchronously(record, reason: reason)
    }

    public func saveWorkspaceLayoutIfDirtyAsync(reason: CheckpointReason = .periodic) {
        guard !isShutDown, !isSystemPoweringOff else { return }
        let record = captureWorkspaceLayoutRecord()
        let digest = Self.workspaceLayoutSemanticDigest(for: record)
        let fileURL = paths.workspaceLayoutURL
        let fileExists = FileManager.default.fileExists(atPath: fileURL.path)
        if reason == .periodic,
           fileExists,
           let digest,
           digest == lastPersistedWorkspaceLayoutDigest {
            return
        }
        let file = compactWorkspaceLayoutFile
        let writeQueue = workspaceSaveWriteQueue
        writeQueue.async { [weak self] in
            var writeSucceeded = false
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try file.writeAtomically(record, to: fileURL)
                writeSucceeded = true
            } catch {
                OpenStageLog.persistence.warning("Failed to async-persist periodic workspace layout snapshot: \(error.localizedDescription)")
            }
            guard writeSucceeded else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown, !self.isSystemPoweringOff else { return }
                self.lastPersistedWorkspaceLayoutDigest = digest
                self.workspaceLayoutDiskWriteCount &+= 1
                _ = try? self.continuityCoordinator.captureCheckpoint(reason: reason)
            }
        }
    }

    public func scheduleWorkspaceLayoutSave(
        reason: CheckpointReason = .periodic,
        delayMilliseconds: Int = 180
    ) {
        workspaceLayoutSaveDebounceTask?.cancel()
        workspaceLayoutSaveDebounceTask = nil
        guard !isShutDown, !isSystemPoweringOff else { return }
        if !runtimeConfiguration.orderPanelsOnScreen {
            _ = saveWorkspaceLayoutNow(reason: reason)
            return
        }
        workspaceLayoutSaveDebounceTask = Task { @MainActor [weak self] in
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard let self, !Task.isCancelled, !self.isShutDown, !self.isSystemPoweringOff else { return }
            self.workspaceLayoutSaveDebounceTask = nil
            let record = self.captureWorkspaceLayoutRecord()
            let digest = Self.workspaceLayoutSemanticDigest(for: record)
            let fileURL = self.paths.workspaceLayoutURL
            let fileExists = FileManager.default.fileExists(atPath: fileURL.path)
            if reason == .periodic,
               fileExists,
               let digest,
               digest == self.lastPersistedWorkspaceLayoutDigest {
                return
            }
            let file = self.compactWorkspaceLayoutFile
            let writeQueue = self.workspaceSaveWriteQueue
            writeQueue.async { [weak self] in
                var writeSucceeded = false
                do {
                    try FileManager.default.createDirectory(
                        at: fileURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try file.writeAtomically(record, to: fileURL)
                    writeSucceeded = true
                } catch {
                    OpenStageLog.persistence.warning("Failed to async-persist workspace layout snapshot: \(error.localizedDescription)")
                }
                if writeSucceeded {
                    Task { @MainActor [weak self] in
                        guard let self, !self.isShutDown, !self.isSystemPoweringOff else { return }
                        self.lastPersistedWorkspaceLayoutDigest = digest
                        self.workspaceLayoutDiskWriteCount &+= 1
                    }
                }
            }
            if reason == .manual {
                _ = try? self.continuityCoordinator.captureCheckpoint(reason: reason)
            }
        }
    }

    public func flushPendingWorkspaceLayoutSave() {
        workspaceLayoutSaveDebounceTask?.cancel()
        workspaceLayoutSaveDebounceTask = nil
        if isSystemPoweringOff {
            _ = persistWorkspaceLayoutRecordSynchronously(resolveWorkspaceLayoutRecordForShutdown(), reason: .manual)
        } else {
            _ = saveWorkspaceLayoutNow(reason: .manual)
        }
    }

    public func loadWorkspaceLayoutRecord() -> RuntimeWorkspaceLayoutRecord? {
        do {
            return try durableFile.readOrQuarantineCorrupt(
                RuntimeWorkspaceLayoutRecord.self,
                from: paths.workspaceLayoutURL
            )
        } catch {
            OpenStageLog.persistence.warning("Failed to decode persisted workspace layout snapshot: \(error.localizedDescription)")
            return nil
        }
    }

    func startPeriodicWorkspaceAutoSave() {
        workspaceAutoSaveTask?.cancel()
        workspaceAutoSaveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25), tolerance: .seconds(5))
                guard let self, !Task.isCancelled, self.isStarted else { break }
                self.saveWorkspaceLayoutIfDirtyAsync(reason: .periodic)
            }
        }
    }

    func restoreWorkspaceLayoutAndIsolateStagesOnLaunch(savedLayout: RuntimeWorkspaceLayoutRecord?) async {
        isSuppressingAssignmentLayoutSync = true
        defer { isSuppressingAssignmentLayoutSync = false }
        pendingPaneTabBlueprintsBySDKey.removeAll()
        pendingStageWindowBlueprintsByStageID.removeAll()
        claimedRebootLiveWindowIDs.removeAll()
        pendingRebootBlueprintExpiresAt = nil
        let liveWindows = windowTracker.windows
        let liveByID = Dictionary(uniqueKeysWithValues: liveWindows.map { ($0.windowID, $0) })
        var remappedWindowIDs: [WindowID: WindowID] = [:]

        if let savedLayout {
            let didSystemReboot = Self.didSystemReboot(
                savedBootSessionUUID: savedLayout.bootSessionUUID,
                currentBootSessionUUID: bootSessionUUIDProvider()
            )
            // Re-apply saved global / per-display active Stage first when still valid.
            let validStageIDs = Set(stageManager.stages.map(\.id))
            let filteredDisplayMap = savedLayout.activeStageIDByDisplay.filter { validStageIDs.contains($0.value) }
            let targetGlobalActive = savedLayout.activeStageID.flatMap { validStageIDs.contains($0) ? $0 : nil }
            if targetGlobalActive != nil || !filteredDisplayMap.isEmpty {
                stageManager.restoreActiveStagesByDisplay(
                    filteredDisplayMap,
                    fallbackGlobalActiveID: targetGlobalActive
                )
            }

            // Remap any reopened/reassigned app windows whose previous CGWindowID vanished while quit,
            // preserving multi-stage memberships and per-stage frames (#22).
            var persistedStagesByOldID: [WindowID: [StageID]] = [:]
            var perStageSavedRecordByOldID: [StageID: [WindowID: WindowIdentityRecord]] = [:]
            let savedAllStagesOldIDs = Set(savedLayout.showInAllStagesWindowIDs)
            for snapshot in savedLayout.stageSnapshots where stageManager.stage(for: snapshot.stageID) != nil {
                if let presetID = snapshot.assignedPresetID,
                   tabbedPresetStore.preset(id: presetID) != nil {
                    try? tabbedPresetStore.assignPreset(presetID, to: snapshot.stageID, persist: true)
                    lastKnownBentoPresetIDByStage[snapshot.stageID] = presetID
                    if let preset = tabbedPresetStore.preset(id: presetID) {
                        lastKnownBentoPresetByStage[snapshot.stageID] = preset
                    }
                }
                if let overridesByDisplay = snapshot.canvasBoundsOverridesByDisplay, !overridesByDisplay.isEmpty {
                    for (displayKey, rect) in overridesByDisplay {
                        canvasBoundsOverrideByStageDisplay[
                            StageDisplayKey(stageID: snapshot.stageID, displayKey: displayKey)
                        ] = BentoPreset.clampCanvasBounds(rect)
                    }
                } else if let overrideBounds = snapshot.canvasBoundsOverride {
                    canvasBoundsOverrideByStage[snapshot.stageID] = BentoPreset.clampCanvasBounds(overrideBounds)
                }
                for rec in snapshot.windowRecords {
                    let matchingLive = liveByID[rec.windowID].flatMap { liveWin in
                        Self.isExactLiveWindowMatch(record: rec, liveWindow: liveWin, didSystemReboot: didSystemReboot)
                            ? liveWin
                            : nil
                    }
                    if Self.isUnmanageablePersistedBubble(rec, liveWindow: matchingLive) {
                        continue
                    }
                    var list = persistedStagesByOldID[rec.windowID] ?? []
                    if !list.contains(snapshot.stageID) {
                        list.append(snapshot.stageID)
                        persistedStagesByOldID[rec.windowID] = list
                    }
                    perStageSavedRecordByOldID[snapshot.stageID, default: [:]][rec.windowID] = rec
                }
            }

            // Ensure any live window whose exact WindowID was recorded in `savedLayout` (same boot session,
            // matching bundle/PID) retains all persisted Stages & per-stage frames.
            var exactMatchedOldIDs = Set<WindowID>()
            for liveWin in liveWindows {
                guard let stageList = persistedStagesByOldID[liveWin.windowID] else { continue }
                let validList = stageList.filter { sid in
                    guard stageManager.stage(for: sid) != nil,
                          let savedRec = perStageSavedRecordByOldID[sid]?[liveWin.windowID] else {
                        return false
                    }
                    return Self.isExactLiveWindowMatch(
                        record: savedRec,
                        liveWindow: liveWin,
                        didSystemReboot: didSystemReboot
                    )
                }
                guard !validList.isEmpty else { continue }
                exactMatchedOldIDs.insert(liveWin.windowID)
                claimedRebootLiveWindowIDs.insert(liveWin.windowID)
                let showInAll = savedAllStagesOldIDs.contains(liveWin.windowID)
                if showInAll || validList.count > 1 {
                    try? await stageManager.setWindowStages(
                        liveWin.windowID,
                        stageIDs: validList,
                        showInAllStages: showInAll
                    )
                } else if let targetStageID = validList.first {
                    let currentStageIDs = stageManager.stagesContaining(windowID: liveWin.windowID).map(\.id)
                    if currentStageIDs != [targetStageID] || stageManager.isWindowShownInAllStages(liveWin.windowID) {
                        try? await stageManager.setWindowStages(
                            liveWin.windowID,
                            stageIDs: [targetStageID],
                            showInAllStages: false
                        )
                    }
                }
                for sid in validList {
                    if let savedRec = perStageSavedRecordByOldID[sid]?[liveWin.windowID],
                       let savedFrame = savedRec.lastKnownFrame {
                        stageManager.updateWindowFrameRecord(
                            liveWin.windowID,
                            inStageID: sid,
                            frame: savedFrame,
                            displayKey: savedRec.displayKey
                        )
                    }
                }
            }

            // Match unmatched dead old WindowIDs against live windows lacking an exact historical home,
            // reusing the matched live window across all Stages the dead WindowID belonged to.
            var remainingLive = liveWindows.filter { !exactMatchedOldIDs.contains($0.windowID) }
            var matchedLiveByOldID: [WindowID: TrackedWindow] = [:]
            for snapshot in savedLayout.stageSnapshots {
                guard stageManager.stage(for: snapshot.stageID) != nil else { continue }
                for rec in snapshot.windowRecords where !exactMatchedOldIDs.contains(rec.windowID) {
                    guard !Self.isUnmanageablePersistedBubble(rec) else { continue }
                    guard matchedLiveByOldID[rec.windowID] == nil else { continue }
                    let targetBundle = rec.bundleIdentifier.lowercased()
                    let stageStillTracksOldID = !didSystemReboot
                        && exactMatchedOldIDs.contains(rec.windowID)
                        && stageManager.stage(for: snapshot.stageID)?.windows.contains(rec.windowID) == true
                    let candidateIndices = remainingLive.indices.filter { idx in
                        let liveCandidate = remainingLive[idx]
                        guard (liveCandidate.bundleIdentifier?.lowercased() ?? "") == targetBundle else {
                            return false
                        }
                        // Never remap a missing window to a sibling window belonging to the SAME running PID
                        // while the original WindowID is still registered in the stage (e.g., WeChat call window).
                        if stageStillTracksOldID, rec.pid > 0, liveCandidate.pid == rec.pid {
                            return false
                        }
                        return true
                    }
                    guard !candidateIndices.isEmpty else { continue }
                    let bestIdx: Int?
                    if candidateIndices.count == 1 {
                        bestIdx = candidateIndices[0]
                    } else {
                        bestIdx = candidateIndices.max { lhsIdx, rhsIdx in
                            scoreLaunchWindowMatch(rec, against: remainingLive[lhsIdx])
                                < scoreLaunchWindowMatch(rec, against: remainingLive[rhsIdx])
                        }
                    }
                    if let bestIdx {
                        let matched = remainingLive.remove(at: bestIdx)
                        matchedLiveByOldID[rec.windowID] = matched
                        remappedWindowIDs[rec.windowID] = matched.windowID
                        claimedRebootLiveWindowIDs.insert(matched.windowID)
                    }
                }
            }

            for (oldID, matched) in matchedLiveByOldID {
                let stageList = (persistedStagesByOldID[oldID] ?? []).filter { stageManager.stage(for: $0) != nil }
                guard !stageList.isEmpty else { continue }
                let showInAll = savedAllStagesOldIDs.contains(oldID)
                if showInAll || stageList.count > 1 {
                    try? await stageManager.setWindowStages(
                        matched.windowID,
                        stageIDs: stageList,
                        showInAllStages: showInAll
                    )
                } else if let targetStageID = stageList.first {
                    try? stageManager.reassignWindow(matched, toStageID: targetStageID)
                }
                for sid in stageList {
                    if let savedRec = perStageSavedRecordByOldID[sid]?[oldID],
                       let savedFrame = savedRec.lastKnownFrame {
                        stageManager.updateWindowFrameRecord(
                            matched.windowID,
                            inStageID: sid,
                            frame: savedFrame,
                            displayKey: savedRec.displayKey
                        )
                    }
                }
            }

            // Preserve unmatched dead window records as pending post-reboot blueprints so apps that finish
            // reopening seconds after OpenStage starts are routed back to their exact Stage and pane (#1).
            for snapshot in savedLayout.stageSnapshots where stageManager.stage(for: snapshot.stageID) != nil {
                let unmatchedRecords = snapshot.windowRecords.filter {
                    !exactMatchedOldIDs.contains($0.windowID)
                        && matchedLiveByOldID[$0.windowID] == nil
                        && !Self.isUnmanageablePersistedBubble($0)
                }
                if !unmatchedRecords.isEmpty {
                    pendingStageWindowBlueprintsByStageID[snapshot.stageID] = unmatchedRecords
                }
            }

            let runningApps = runningAppProvider.runningApplications()
            let runningPIDs = Set(runningApps.map(\.pid))
            let runningBundleIDs = Set(
                runningApps.compactMap {
                    $0.bundleIdentifier?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                }
                .filter { !$0.isEmpty }
            )

            var cachedRestoreWindowServerList: [[String: Any]]?
            let stashedForRestore = stashJournal.cachedStashedWindowIDs()

            // Restore Bento / Tabbed pane states and AutoBSP tile trees (applying any remapped WindowIDs).
            for entry in savedLayout.bentoPaneEntries {
                guard let stage = stageManager.stage(for: entry.stageID) else { continue }
                let stageWindows = Set(stage.windows)
                let isStageVisible = stageManager.isStageVisibleOnAnyDisplay(entry.stageID)
                func resolveRestoredWindowID(for oldWID: WindowID) -> (mappedID: WindowID, isLiveInStage: Bool) {
                    if let remapped = remappedWindowIDs[oldWID] {
                        return (remapped, liveByID[remapped] != nil && stageWindows.contains(remapped))
                    }
                    if exactMatchedOldIDs.contains(oldWID) {
                        return (oldWID, liveByID[oldWID] != nil && stageWindows.contains(oldWID))
                    }
                    return (oldWID, false)
                }
                func shouldPreserveInactiveHiddenWindow(
                    mappedID: WindowID,
                    originalID: WindowID,
                    bundleID: String?
                ) -> Bool {
                    guard !didSystemReboot || remappedWindowIDs[originalID] != nil else {
                        return false
                    }
                    guard stageWindows.contains(mappedID) else {
                        return false
                    }
                    let rec = stage.windowRecords[mappedID]
                        ?? perStageSavedRecordByOldID[entry.stageID]?[originalID]
                    if isStageVisible {
                        guard let rec, rec.pid > 0, runningPIDs.contains(rec.pid) else {
                            return false
                        }
                        if runtimeConfiguration.orderPanelsOnScreen {
                            let list = cachedRestoreWindowServerList ?? {
                                let fetched = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
                                cachedRestoreWindowServerList = fetched
                                return fetched
                            }()
                            return LiveWindowCloseVerifier.isWindowPresent(
                                windowID: mappedID,
                                pid: rec.pid,
                                in: list,
                                stashedWindowIDs: stashedForRestore
                            )
                        }
                        return liveWindows.contains { $0.pid == rec.pid && $0.windowID != mappedID }
                    }
                    if stageManager.isWindowStashedOrHidden(mappedID) {
                        return true
                    }
                    if let rec, rec.pid > 0, runningPIDs.contains(rec.pid) {
                        return true
                    }
                    let normalizedBundle = (bundleID ?? rec?.bundleIdentifier ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    return !normalizedBundle.isEmpty && runningBundleIDs.contains(normalizedBundle)
                }

                let sdKey = StageDisplayKey(stageID: entry.stageID, displayKey: entry.displayKey)
                let blueprintByPaneID = Dictionary(
                    uniqueKeysWithValues: (entry.tabBlueprints ?? []).map { ($0.paneID, $0) }
                )
                var paneMap: [UUID: BentoPaneRuntimeState] = [:]
                var pendingSlotsByPaneID: [UUID: [PersistedPaneTabSlot]] = [:]

                for var pane in entry.paneStates {
                    let originalIDs = pane.windowIDs
                    let originalActiveWID = pane.activeWindowID
                    if let blueprint = blueprintByPaneID[pane.id] {
                        var restoredIDs: [WindowID] = []
                        var restoredActiveWID: WindowID?
                        var unmatchedSlots: [PersistedPaneTabSlot] = []
                        for slot in blueprint.slots {
                            let resolved = resolveRestoredWindowID(for: slot.windowID)
                            let mapped = resolved.mappedID
                            let slotLiveWindow = remappedWindowIDs[slot.windowID].flatMap { liveByID[$0] }
                                ?? (exactMatchedOldIDs.contains(slot.windowID) ? liveByID[slot.windowID] : nil)
                            if Self.isUnmanageableBlueprintSlot(slot, liveWindow: slotLiveWindow) {
                                continue
                            }
                            let isLiveInStage = resolved.isLiveInStage
                            let preserveHidden = !isLiveInStage && shouldPreserveInactiveHiddenWindow(
                                mappedID: mapped,
                                originalID: slot.windowID,
                                bundleID: slot.bundleIdentifier
                            )
                            if isLiveInStage || preserveHidden {
                                if !restoredIDs.contains(mapped) {
                                    restoredIDs.append(mapped)
                                }
                                if slot.isActiveTab {
                                    restoredActiveWID = mapped
                                }
                                if preserveHidden {
                                    unmatchedSlots.append(slot)
                                }
                            } else {
                                unmatchedSlots.append(slot)
                            }
                        }
                        for wid in originalIDs {
                            let resolved = resolveRestoredWindowID(for: wid)
                            let mapped = resolved.mappedID
                            let isLiveInStage = resolved.isLiveInStage
                            let preserveHidden = !isLiveInStage && shouldPreserveInactiveHiddenWindow(
                                mappedID: mapped,
                                originalID: wid,
                                bundleID: nil
                            )
                            if (isLiveInStage || preserveHidden) && !restoredIDs.contains(mapped) {
                                restoredIDs.append(mapped)
                            }
                        }
                        pane.windowIDs = restoredIDs
                        if let restoredActiveWID, let idx = restoredIDs.firstIndex(of: restoredActiveWID) {
                            pane.activeTabIndex = idx
                        } else if !restoredIDs.isEmpty {
                            pane.activeTabIndex = min(max(0, blueprint.activeTabIndex), restoredIDs.count - 1)
                        } else {
                            pane.activeTabIndex = 0
                        }
                        if !unmatchedSlots.isEmpty {
                            pendingSlotsByPaneID[pane.id] = unmatchedSlots
                        }
                    } else {
                        var unmatchedSlots: [PersistedPaneTabSlot] = []
                        var restoredIDs: [WindowID] = []
                        for (oldIdx, wid) in originalIDs.enumerated() {
                            let resolved = resolveRestoredWindowID(for: wid)
                            let mapped = resolved.mappedID
                            let isLiveInStage = resolved.isLiveInStage
                            let preserveHidden = !isLiveInStage && shouldPreserveInactiveHiddenWindow(
                                mappedID: mapped,
                                originalID: wid,
                                bundleID: nil
                            )
                            if isLiveInStage || preserveHidden {
                                if !restoredIDs.contains(mapped) {
                                    restoredIDs.append(mapped)
                                }
                            }
                            if !isLiveInStage, let rec = perStageSavedRecordByOldID[entry.stageID]?[wid] {
                                unmatchedSlots.append(
                                    PersistedPaneTabSlot(
                                        windowID: wid,
                                        bundleIdentifier: rec.bundleIdentifier,
                                        appName: rec.appName ?? "",
                                        title: rec.title,
                                        windowIndexHint: oldIdx,
                                        lastKnownFrame: rec.lastKnownFrame,
                                        isActiveTab: originalActiveWID == wid
                                    )
                                )
                            }
                        }
                        pane.windowIDs = restoredIDs
                        if pane.windowIDs.isEmpty {
                            pane.activeTabIndex = 0
                        } else {
                            pane.activeTabIndex = min(max(0, pane.activeTabIndex), pane.windowIDs.count - 1)
                        }
                        if !unmatchedSlots.isEmpty {
                            pendingSlotsByPaneID[pane.id] = unmatchedSlots
                        }
                    }
                    pane.syncLauncherState()
                    paneMap[pane.id] = pane
                }

                for (paneID, blueprint) in blueprintByPaneID where paneMap[paneID] == nil {
                    var pane = BentoPaneRuntimeState(id: paneID)
                    var restoredIDs: [WindowID] = []
                    var restoredActiveWID: WindowID?
                    var unmatchedSlots: [PersistedPaneTabSlot] = []
                    for slot in blueprint.slots {
                        let resolved = resolveRestoredWindowID(for: slot.windowID)
                        let mapped = resolved.mappedID
                        let slotLiveWindow = remappedWindowIDs[slot.windowID].flatMap { liveByID[$0] }
                            ?? (exactMatchedOldIDs.contains(slot.windowID) ? liveByID[slot.windowID] : nil)
                        if Self.isUnmanageableBlueprintSlot(slot, liveWindow: slotLiveWindow) {
                            continue
                        }
                        let isLiveInStage = resolved.isLiveInStage
                        let preserveHidden = !isLiveInStage && shouldPreserveInactiveHiddenWindow(
                            mappedID: mapped,
                            originalID: slot.windowID,
                            bundleID: slot.bundleIdentifier
                        )
                        if isLiveInStage || preserveHidden {
                            if !restoredIDs.contains(mapped) {
                                restoredIDs.append(mapped)
                            }
                            if slot.isActiveTab {
                                restoredActiveWID = mapped
                            }
                            if preserveHidden {
                                unmatchedSlots.append(slot)
                            }
                        } else {
                            unmatchedSlots.append(slot)
                        }
                    }
                    pane.windowIDs = restoredIDs
                    if let restoredActiveWID, let idx = restoredIDs.firstIndex(of: restoredActiveWID) {
                        pane.activeTabIndex = idx
                    } else if !restoredIDs.isEmpty {
                        pane.activeTabIndex = min(max(0, blueprint.activeTabIndex), restoredIDs.count - 1)
                    }
                    pane.syncLauncherState()
                    paneMap[paneID] = pane
                    if !unmatchedSlots.isEmpty {
                        pendingSlotsByPaneID[paneID] = unmatchedSlots
                    }
                }

                bentoPaneStatesByStageDisplay[sdKey] = paneMap
                if !pendingSlotsByPaneID.isEmpty {
                    pendingPaneTabBlueprintsBySDKey[sdKey] = pendingSlotsByPaneID
                }
            }

            if !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty {
                pendingRebootBlueprintExpiresAt = Date().addingTimeInterval(30 * 60)
            }

            for entry in savedLayout.tileTreeEntries {
                guard let stage = stageManager.stage(for: entry.stageID) else { continue }
                let sdKey = StageDisplayKey(stageID: entry.stageID, displayKey: entry.displayKey)
                var tree = entry.tree
                if let root = tree.root {
                    tree.root = Self.remapTileNode(root, windowMap: remappedWindowIDs)
                }
                if let focused = tree.focusedWindowID {
                    tree.focusedWindowID = remappedWindowIDs[focused] ?? focused
                }
                let validIDs = Set(stage.windows)
                for dead in Set(tree.allWindowIDs).subtracting(validIDs) {
                    _ = tileEngine.removeWindow(dead, from: &tree)
                }
                if tree.root != nil {
                    tileTreesByStageDisplay[sdKey] = tree
                }
            }

            for entry in savedLayout.savedNativeFrameEntries where stageManager.stage(for: entry.stageID) != nil {
                var dict: [WindowID: CGRect] = [:]
                for item in entry.frames {
                    if let mapped = remappedWindowIDs[item.windowID] {
                        dict[mapped] = item.rect.cgRect
                    } else if exactMatchedOldIDs.contains(item.windowID) {
                        dict[item.windowID] = item.rect.cgRect
                    }
                }
                if !dict.isEmpty {
                    savedNativeFramesByStage[entry.stageID] = dict
                }
            }
        }

        _ = claimRecentClosedTabSlotsIfNeeded(for: liveWindows)

        // Isolate inactive Stages' windows off the desktop right after relaunch!
        let isolatedCount = stageManager.enforceInactiveStageIsolationAfterLaunch()
        if isolatedCount > 0 {
            OpenStageLog.stage.info("Re-isolated \(isolatedCount) inactive-stage window(s) after relaunch.")
        }

        if shouldAutoRetileAnyActiveMonitor() {
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
            refreshStagesBarThumbnailsAndState()
        } else if stageManager.activeStage != nil {
            refreshStagesBarThumbnailsAndState()
        }
        updatePreShutdownLayoutBaselineIfHealthy(force: true)
    }

    @discardableResult
    func claimPendingRebootBlueprintsIfNeeded(for windows: [TrackedWindow]) async -> Bool {
        guard !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty else {
            return false
        }
        pruneExpiredPendingRebootBlueprintsIfNeeded()
        guard !pendingPaneTabBlueprintsBySDKey.isEmpty || !pendingStageWindowBlueprintsByStageID.isEmpty else {
            return false
        }
        let candidates = windows.filter {
            !claimedRebootLiveWindowIDs.contains($0.windowID)
                && !$0.isFullscreen
                && stageWindowPolicy.shouldManageWindow($0)
        }
        guard !candidates.isEmpty else { return false }

        var didClaimAny = false
        var needsBackgroundIsolation = false

        for liveWin in candidates {
            let liveBundle = (liveWin.bundleIdentifier ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !liveBundle.isEmpty else { continue }

            // 1. Find best matching unclaimed stage window record across all pending stages.
            var bestStageMatch: (stageID: StageID, record: WindowIdentityRecord, score: Double)?
            for (stageID, records) in pendingStageWindowBlueprintsByStageID {
                guard let ownerStage = stageManager.stage(for: stageID) else { continue }
                for rec in records where rec.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == liveBundle {
                    if rec.windowID != liveWin.windowID,
                       ownerStage.windows.contains(rec.windowID),
                       (ownerStage.windowRecords[rec.windowID]?.pid ?? rec.pid) == liveWin.pid {
                        continue
                    }
                    let score = scoreLaunchWindowMatch(rec, against: liveWin)
                    if bestStageMatch == nil || score > bestStageMatch!.score {
                        bestStageMatch = (stageID, rec, score)
                    }
                }
            }

            // 2. Determine target stage IDs and remove consumed pending stage records.
            var matchedOldID = bestStageMatch?.record.windowID
            var targetStageIDs: [StageID] = []
            var savedFrameByStage: [StageID: (frame: PersistedRect, displayKey: String?)] = [:]
            if let matchedOldID {
                for stageID in Array(pendingStageWindowBlueprintsByStageID.keys) {
                    guard stageManager.stage(for: stageID) != nil else { continue }
                    if let idx = pendingStageWindowBlueprintsByStageID[stageID]?.firstIndex(where: { $0.windowID == matchedOldID }),
                       var list = pendingStageWindowBlueprintsByStageID[stageID] {
                        let rec = list.remove(at: idx)
                        if list.isEmpty {
                            pendingStageWindowBlueprintsByStageID.removeValue(forKey: stageID)
                        } else {
                            pendingStageWindowBlueprintsByStageID[stageID] = list
                        }
                        targetStageIDs.append(stageID)
                        if let frame = rec.lastKnownFrame {
                            savedFrameByStage[stageID] = (frame, rec.displayKey)
                        }
                    }
                }
            }

            // 3. Find matching pane tab slots across pendingPaneTabBlueprintsBySDKey.
            var claimedPaneSlots: [(sdKey: StageDisplayKey, paneID: UUID, slot: PersistedPaneTabSlot)] = []
            for sdKey in Array(pendingPaneTabBlueprintsBySDKey.keys) {
                guard let ownerStage = stageManager.stage(for: sdKey.stageID) else { continue }
                guard var byPane = pendingPaneTabBlueprintsBySDKey[sdKey] else { continue }
                for paneID in Array(byPane.keys) {
                    guard var slots = byPane[paneID] else { continue }
                    let isEligiblePendingSlot: (PersistedPaneTabSlot) -> Bool = { slot in
                        guard slot.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == liveBundle else {
                            return false
                        }
                        if slot.windowID != liveWin.windowID,
                           ownerStage.windows.contains(slot.windowID),
                           ownerStage.windowRecords[slot.windowID]?.pid == liveWin.pid {
                            return false
                        }
                        return true
                    }
                    let matchIdx: Int?
                    if let matchedOldID {
                        matchIdx = slots.firstIndex(where: { $0.windowID == matchedOldID })
                    } else {
                        let eligibleIndices = slots.indices.filter { isEligiblePendingSlot(slots[$0]) }
                        matchIdx = eligibleIndices.max { lhs, rhs in
                            let lRec = WindowIdentityRecord(
                                windowID: slots[lhs].windowID,
                                pid: 0,
                                bundleIdentifier: slots[lhs].bundleIdentifier,
                                appName: slots[lhs].appName,
                                title: slots[lhs].title,
                                displayKey: sdKey.displayKey,
                                lastKnownFrame: slots[lhs].lastKnownFrame
                            )
                            let rRec = WindowIdentityRecord(
                                windowID: slots[rhs].windowID,
                                pid: 0,
                                bundleIdentifier: slots[rhs].bundleIdentifier,
                                appName: slots[rhs].appName,
                                title: slots[rhs].title,
                                displayKey: sdKey.displayKey,
                                lastKnownFrame: slots[rhs].lastKnownFrame
                            )
                            return scoreLaunchWindowMatch(lRec, against: liveWin) < scoreLaunchWindowMatch(rRec, against: liveWin)
                        }
                    }
                    if let matchIdx {
                        let slot = slots.remove(at: matchIdx)
                        if matchedOldID == nil {
                            matchedOldID = slot.windowID
                        }
                        if !targetStageIDs.contains(sdKey.stageID) {
                            targetStageIDs.append(sdKey.stageID)
                        }
                        if savedFrameByStage[sdKey.stageID] == nil, let slotFrame = slot.lastKnownFrame {
                            savedFrameByStage[sdKey.stageID] = (slotFrame, sdKey.displayKey)
                        }
                        claimedPaneSlots.append((sdKey, paneID, slot))
                        if slots.isEmpty {
                            byPane.removeValue(forKey: paneID)
                        } else {
                            byPane[paneID] = slots
                        }
                    }
                }
                if byPane.isEmpty {
                    pendingPaneTabBlueprintsBySDKey.removeValue(forKey: sdKey)
                } else {
                    pendingPaneTabBlueprintsBySDKey[sdKey] = byPane
                }
            }

            let validTargetStages = targetStageIDs.filter { stageManager.stage(for: $0) != nil }
            guard !validTargetStages.isEmpty || !claimedPaneSlots.isEmpty else { continue }

            didClaimAny = true
            claimedRebootLiveWindowIDs.insert(liveWin.windowID)

            isSuppressingAssignmentLayoutSync = true
            if validTargetStages.count > 1 {
                try? await stageManager.setWindowStages(liveWin.windowID, stageIDs: validTargetStages, showInAllStages: false)
            } else if let onlyStageID = validTargetStages.first {
                try? await stageManager.setWindowStages(liveWin.windowID, stageIDs: [onlyStageID], showInAllStages: false)
            }
            for sid in validTargetStages {
                if let matchedOldID,
                   matchedOldID != liveWin.windowID,
                   windowTracker.window(for: matchedOldID) == nil {
                    _ = try? await stageManager.removeWindow(matchedOldID, fromStageID: sid)
                }
                if let saved = savedFrameByStage[sid] {
                    stageManager.updateWindowFrameRecord(
                        liveWin.windowID,
                        inStageID: sid,
                        frame: saved.frame,
                        displayKey: saved.displayKey
                    )
                }
            }
            isSuppressingAssignmentLayoutSync = false

            // Remove `liveWin` (and any replaced dead ID) from non-owning Stage/Panes, then insert into exact saved pane & tab slot.
            let targetStageSet = Set(validTargetStages)
            for key in Array(bentoPaneStatesByStageDisplay.keys) where !targetStageSet.contains(key.stageID) {
                if var map = bentoPaneStatesByStageDisplay[key] {
                    var changed = false
                    for pid in Array(map.keys) {
                        if var st = map[pid], st.windowIDs.contains(liveWin.windowID) {
                            st.removeWindowsWithMRUFallback([liveWin.windowID])
                            map[pid] = st
                            changed = true
                        }
                    }
                    if changed {
                        bentoPaneStatesByStageDisplay[key] = map
                    }
                }
            }

            for claimed in claimedPaneSlots {
                var map = bentoPaneStatesByStageDisplay[claimed.sdKey] ?? [:]
                for otherPID in Array(map.keys) where otherPID != claimed.paneID {
                    if var otherState = map[otherPID], otherState.windowIDs.contains(liveWin.windowID) {
                        otherState.removeWindowsWithMRUFallback([liveWin.windowID])
                        map[otherPID] = otherState
                    }
                }
                var state = map[claimed.paneID] ?? BentoPaneRuntimeState(id: claimed.paneID)
                let previousActiveWID = state.activeWindowID
                state.windowIDs.removeAll { wid in
                    wid == liveWin.windowID || (wid == claimed.slot.windowID && windowTracker.window(for: wid) == nil)
                }
                let insertIdx = min(max(0, claimed.slot.windowIndexHint ?? state.windowIDs.count), state.windowIDs.count)
                state.windowIDs.insert(liveWin.windowID, at: insertIdx)
                if claimed.slot.isActiveTab {
                    state.activeTabIndex = insertIdx
                    state.recordMRUFocus(liveWin.windowID)
                } else if let previousActiveWID,
                          let preservedIdx = state.windowIDs.firstIndex(of: previousActiveWID) {
                    state.activeTabIndex = preservedIdx
                } else {
                    state.activeTabIndex = min(max(0, state.activeTabIndex), max(0, state.windowIDs.count - 1))
                }
                state.syncLauncherState()
                map[claimed.paneID] = state
                bentoPaneStatesByStageDisplay[claimed.sdKey] = map
            }

            if !validTargetStages.contains(where: { stageManager.isStageVisibleOnAnyDisplay($0) }) {
                needsBackgroundIsolation = true
            }
        }

        if pendingPaneTabBlueprintsBySDKey.isEmpty && pendingStageWindowBlueprintsByStageID.isEmpty {
            pendingRebootBlueprintExpiresAt = nil
        }

        if needsBackgroundIsolation {
            _ = stageManager.enforceInactiveStageIsolationAfterLaunch()
        }
        if didClaimAny {
            refreshStagesBarThumbnailsAndState()
            scheduleWorkspaceLayoutSave(reason: .periodic, delayMilliseconds: 250)
        }
        return didClaimAny
    }

    private func scoreLaunchWindowMatch(_ saved: WindowIdentityRecord, against live: TrackedWindow) -> Double {
        var score = 0.0
        if let savedTitle = saved.title, !savedTitle.isEmpty, savedTitle == live.title {
            score += 100.0
        }
        if let savedDisplay = saved.displayKey, savedDisplay == live.displayStableKey {
            score += 15.0
        }
        if let rect = saved.lastKnownFrame {
            let dx = abs(rect.x - Double(live.frame.origin.x))
            let dy = abs(rect.y - Double(live.frame.origin.y))
            let dw = abs(rect.width - Double(live.frame.width))
            let dh = abs(rect.height - Double(live.frame.height))
            let delta = dx + dy + dw + dh
            score += max(0.0, 40.0 - delta * 0.05)
        }
        return score
    }

    private func refreshStagesBarThumbnailsAndState() {
        stagesBarController.rebuildCards()
        menuBarManager.refresh()
    }

    func restoreSavedNativeFramesSynchronouslyOnQuit() {
        guard !savedNativeFramesByStage.isEmpty else { return }
        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        let orderedStages = stageManager.stages.sorted { lhs, rhs in
            let lhsActive = stageManager.isStageVisibleOnAnyDisplay(lhs.id) ? 1 : 0
            let rhsActive = stageManager.isStageVisibleOnAnyDisplay(rhs.id) ? 1 : 0
            return lhsActive < rhsActive
        }
        for stage in orderedStages {
            guard let frameMap = savedNativeFramesByStage[stage.id] else { continue }
            for (windowID, rect) in frameMap where !stashedIDs.contains(windowID) {
                let tracked = windowTracker.window(for: windowID)
                if tracked?.isFullscreen == true {
                    continue
                }
                let pid = tracked?.pid ?? stage.windowRecords[windowID]?.pid
                if let pid, pid > 0 {
                    _ = liveWindowFrameParker.restoreFrame(windowID: windowID, pid: pid, originalFrame: PersistedRect(rect))
                } else {
                    _ = liveWindowFrameParker.restoreFrame(windowID: windowID, originalFrame: PersistedRect(rect))
                }
            }
        }
    }
}
