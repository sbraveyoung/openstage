import AppKit
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

public struct PersistedBentoPaneEntry: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var displayKey: String
    public var paneStates: [BentoPaneRuntimeState]

    public init(stageID: StageID, displayKey: String, paneStates: [BentoPaneRuntimeState]) {
        self.stageID = stageID
        self.displayKey = displayKey
        self.paneStates = paneStates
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

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        savedAt: Date = Date(),
        activeStageID: StageID? = nil,
        activeStageIDByDisplay: [String: StageID] = [:],
        stageSnapshots: [PersistedStageLayoutSnapshot] = [],
        bentoPaneEntries: [PersistedBentoPaneEntry] = [],
        tileTreeEntries: [PersistedTileTreeEntry] = [],
        savedNativeFrameEntries: [PersistedSavedNativeFramesEntry] = [],
        showInAllStagesWindowIDs: [WindowID] = []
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
    }
}

extension AppContainer {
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

    public func captureWorkspaceLayoutRecord() -> RuntimeWorkspaceLayoutRecord {
        let stashedIDs = Set(((try? stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
        let stageSnapshots: [PersistedStageLayoutSnapshot] = stageManager.stages.map { stage in
            let orderedRecords: [WindowIdentityRecord] = stage.windows.compactMap { wid in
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
                    }
                    return rec
                }
                if let tracked = windowTracker.window(for: wid) {
                    return Stage.identityRecord(from: tracked)
                }
                return nil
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

        let bentoPaneEntries: [PersistedBentoPaneEntry] = bentoPaneStatesByStageDisplay
            .map { key, paneMap in
                PersistedBentoPaneEntry(
                    stageID: key.stageID,
                    displayKey: key.displayKey,
                    paneStates: paneMap.values.sorted { $0.id.uuidString < $1.id.uuidString }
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

        return RuntimeWorkspaceLayoutRecord(
            savedAt: Date(),
            activeStageID: stageManager.activeStageID,
            activeStageIDByDisplay: stageManager.activeStageIDByDisplay,
            stageSnapshots: stageSnapshots,
            bentoPaneEntries: bentoPaneEntries,
            tileTreeEntries: tileTreeEntries,
            savedNativeFrameEntries: savedNativeEntries,
            showInAllStagesWindowIDs: Array(stageManager.showInAllStagesWindowIDs).sorted { $0.rawValue < $1.rawValue }
        )
    }

    @discardableResult
    public func saveWorkspaceLayoutNow(reason: CheckpointReason = .periodic) -> Bool {
        let record = captureWorkspaceLayoutRecord()
        do {
            try paths.ensureDirectoriesExist()
            try durableFile.writeAtomically(record, to: paths.workspaceLayoutURL)
            _ = try? continuityCoordinator.captureCheckpoint(reason: reason)
            return true
        } catch {
            OpenStageLog.persistence.warning("Failed to persist workspace layout snapshot: \(error.localizedDescription)")
            return false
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
                try? await Task.sleep(for: .seconds(25))
                guard let self, !Task.isCancelled, self.isStarted else { break }
                _ = self.saveWorkspaceLayoutNow(reason: .periodic)
            }
        }
    }

    func restoreWorkspaceLayoutAndIsolateStagesOnLaunch(savedLayout: RuntimeWorkspaceLayoutRecord?) async {
        isSuppressingAssignmentLayoutSync = true
        defer { isSuppressingAssignmentLayoutSync = false }
        let liveWindows = windowTracker.windows
        let liveByID = Dictionary(uniqueKeysWithValues: liveWindows.map { ($0.windowID, $0) })
        var remappedWindowIDs: [WindowID: WindowID] = [:]

        if let savedLayout {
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
                    var list = persistedStagesByOldID[rec.windowID] ?? []
                    if !list.contains(snapshot.stageID) {
                        list.append(snapshot.stageID)
                        persistedStagesByOldID[rec.windowID] = list
                    }
                    perStageSavedRecordByOldID[snapshot.stageID, default: [:]][rec.windowID] = rec
                }
            }

            // Ensure any live window whose exact WindowID was recorded in `savedLayout` retains all persisted Stages & per-stage frames.
            for liveWin in liveWindows {
                guard let stageList = persistedStagesByOldID[liveWin.windowID] else { continue }
                let validList = stageList.filter { stageManager.stage(for: $0) != nil }
                guard !validList.isEmpty else { continue }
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
            let claimedLiveIDs = Set(
                liveWindows.compactMap { win -> WindowID? in
                    persistedStagesByOldID[win.windowID] != nil ? win.windowID : nil
                }
            )
            var remainingLive = liveWindows.filter { !claimedLiveIDs.contains($0.windowID) }
            var matchedLiveByOldID: [WindowID: TrackedWindow] = [:]
            for snapshot in savedLayout.stageSnapshots {
                guard stageManager.stage(for: snapshot.stageID) != nil else { continue }
                for rec in snapshot.windowRecords where liveByID[rec.windowID] == nil {
                    guard matchedLiveByOldID[rec.windowID] == nil else { continue }
                    let targetBundle = rec.bundleIdentifier.lowercased()
                    let candidateIndices = remainingLive.indices.filter {
                        (remainingLive[$0].bundleIdentifier?.lowercased() ?? "") == targetBundle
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

            // Restore Bento / Tabbed pane states and AutoBSP tile trees (applying any remapped WindowIDs).
            for entry in savedLayout.bentoPaneEntries {
                guard let stage = stageManager.stage(for: entry.stageID) else { continue }
                let stageWindows = Set(stage.windows)
                let sdKey = StageDisplayKey(stageID: entry.stageID, displayKey: entry.displayKey)
                var paneMap: [UUID: BentoPaneRuntimeState] = [:]
                for var pane in entry.paneStates {
                    pane.windowIDs = pane.windowIDs.compactMap { wid in
                        let mapped = remappedWindowIDs[wid] ?? wid
                        return stageWindows.contains(mapped) ? mapped : nil
                    }
                    if pane.windowIDs.isEmpty {
                        pane.activeTabIndex = 0
                    } else {
                        pane.activeTabIndex = min(max(0, pane.activeTabIndex), pane.windowIDs.count - 1)
                    }
                    pane.syncLauncherState()
                    paneMap[pane.id] = pane
                }
                bentoPaneStatesByStageDisplay[sdKey] = paneMap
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
                    let mapped = remappedWindowIDs[item.windowID] ?? item.windowID
                    dict[mapped] = item.rect.cgRect
                }
                if !dict.isEmpty {
                    savedNativeFramesByStage[entry.stageID] = dict
                }
            }
        }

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
        let stashedIDs = Set(((try? stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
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
