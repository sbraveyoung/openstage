import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Protocol decoupling Workspace restoration (Feature #32) from concrete `DisplayHoldingStage` (Feature #31).
public protocol WorkspaceDisplayHolding: Sendable {
    func holdSavedStage(
        _ stage: SavedSetupStageRecord,
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint?,
        sourceTopology: DisplayTopologyRecord?
    ) async
}

public extension WorkspaceDisplayHolding {
    func holdSavedStage(
        _ stage: SavedSetupStageRecord,
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint?
    ) async {
        await holdSavedStage(
            stage,
            missingDisplayKey: missingDisplayKey,
            displayFingerprint: displayFingerprint,
            sourceTopology: nil
        )
    }
}

/// Per-window metadata tracked while its original display is disconnected.
public struct HeldWindowState: Codable, Sendable, Equatable {
    public let record: WindowIdentityRecord
    public let originalStageID: StageID
    public let originalDisplayKey: String
    public let heldAt: Date
    public var userRelocated: Bool

    public init(
        record: WindowIdentityRecord,
        originalStageID: StageID,
        originalDisplayKey: String,
        heldAt: Date,
        userRelocated: Bool = false
    ) {
        self.record = record
        self.originalStageID = originalStageID
        self.originalDisplayKey = originalDisplayKey
        self.heldAt = heldAt
        self.userRelocated = userRelocated
    }
}

/// In-memory holding entry representing stages & windows preserved for a missing display.
public struct DisplayHoldingEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: StageID
    public let missingDisplayKey: String
    public let displayFingerprint: DisplayFingerprint
    public var displayTopology: DisplayTopologyRecord?
    public var stages: [StageSnapshotRecord]
    public var heldWindows: [WindowID: HeldWindowState]
    public let heldAt: Date

    public init(
        id: StageID = StageID(),
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint,
        displayTopology: DisplayTopologyRecord? = nil,
        stages: [StageSnapshotRecord] = [],
        heldWindows: [WindowID: HeldWindowState] = [:],
        heldAt: Date = Date()
    ) {
        self.id = id
        self.missingDisplayKey = missingDisplayKey
        self.displayFingerprint = displayFingerprint
        self.displayTopology = displayTopology
        self.stages = stages
        self.heldWindows = heldWindows
        self.heldAt = heldAt
    }

    public init(from record: DisplayHoldingStageRecord, displayTopology: DisplayTopologyRecord? = nil) {
        var rebuiltWindows: [WindowID: HeldWindowState] = [:]
        for stage in record.stages {
            for win in stage.windows {
                rebuiltWindows[win.windowID] = HeldWindowState(
                    record: win,
                    originalStageID: stage.id,
                    originalDisplayKey: win.displayKey ?? record.missingDisplayKey,
                    heldAt: record.heldAt,
                    userRelocated: false
                )
            }
        }
        self.init(
            id: record.id,
            missingDisplayKey: record.missingDisplayKey,
            displayFingerprint: record.displayFingerprint,
            displayTopology: displayTopology,
            stages: record.stages,
            heldWindows: rebuiltWindows,
            heldAt: record.heldAt
        )
    }

    public var activeHeldWindows: [HeldWindowState] {
        heldWindows.values
            .filter { !$0.userRelocated }
            .sorted { $0.record.windowID.rawValue < $1.record.windowID.rawValue }
    }

    public func toPersistenceRecord() -> DisplayHoldingStageRecord {
        let nonRelocatedIDs = Set(activeHeldWindows.map(\.record.windowID))
        let filteredStages: [StageSnapshotRecord] = stages.map { stage in
            let remainingWindows = stage.windows.filter { nonRelocatedIDs.contains($0.windowID) }
            let remainingIDs = stage.windowIDs.filter { nonRelocatedIDs.contains($0) }
            return StageSnapshotRecord(
                id: stage.id,
                name: stage.name,
                mode: stage.mode,
                orderIndex: stage.orderIndex,
                isPinned: stage.isPinned,
                primaryDisplayKey: stage.primaryDisplayKey,
                windowIDs: remainingIDs,
                windows: remainingWindows,
                focusedWindowID: stage.focusedWindowID.flatMap { nonRelocatedIDs.contains($0) ? $0 : nil },
                zOrderWindowIDs: stage.zOrderWindowIDs.filter { nonRelocatedIDs.contains($0) },
                nativeSpaceID: stage.nativeSpaceID,
                updatedAt: stage.updatedAt
            )
        }
        return DisplayHoldingStageRecord(
            id: id,
            missingDisplayKey: missingDisplayKey,
            displayFingerprint: displayFingerprint,
            stages: filteredStages,
            heldAt: heldAt
        )
    }
}

/// Thread-safe store preserving stages and window frames for disconnected monitors until the monitor returns
/// or the user explicitly relocates the window (preventing unwanted yank-back).
public final class DisplayHoldingStage: WorkspaceDisplayHolding, @unchecked Sendable {
    private struct State: Sendable {
        var entriesByDisplayKey: [String: DisplayHoldingEntry] = [:]
        var nextSyntheticWindowCounter: UInt32 = 1
    }

    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public var entries: [DisplayHoldingEntry] {
        lock.withLock { state in
            state.entriesByDisplayKey.values.sorted { $0.heldAt < $1.heldAt }
        }
    }

    public var isEmpty: Bool {
        lock.withLock { $0.entriesByDisplayKey.isEmpty }
    }

    public func entry(forDisplayKey displayKey: String) -> DisplayHoldingEntry? {
        lock.withLock { $0.entriesByDisplayKey[displayKey] }
    }

    /// Holds stages & window records for a disconnected display, preserving any existing `userRelocated` flags.
    @discardableResult
    public func holdDisplay(
        topology: DisplayTopologyRecord,
        stages: [StageSnapshotRecord],
        windows: [(window: WindowIdentityRecord, stageID: StageID)],
        at timestamp: Date? = nil
    ) -> DisplayHoldingEntry {
        let heldTimestamp = timestamp ?? now()
        let key = topology.fingerprint.stableKey

        return lock.withLock { state in
            var entry = state.entriesByDisplayKey[key] ?? DisplayHoldingEntry(
                id: StageID(),
                missingDisplayKey: key,
                displayFingerprint: topology.fingerprint,
                displayTopology: topology,
                stages: [],
                heldWindows: [:],
                heldAt: heldTimestamp
            )

            entry.displayTopology = topology

            var mergedStagesByID = Dictionary(uniqueKeysWithValues: entry.stages.map { ($0.id, $0) })
            for stage in stages {
                mergedStagesByID[stage.id] = stage
            }
            entry.stages = mergedStagesByID.values.sorted { $0.orderIndex < $1.orderIndex }

            for (windowRecord, stageID) in windows {
                let wasUserRelocated = entry.heldWindows[windowRecord.windowID]?.userRelocated ?? false
                entry.heldWindows[windowRecord.windowID] = HeldWindowState(
                    record: windowRecord,
                    originalStageID: stageID,
                    originalDisplayKey: windowRecord.displayKey ?? key,
                    heldAt: heldTimestamp,
                    userRelocated: wasUserRelocated
                )
            }

            state.entriesByDisplayKey[key] = entry
            return entry
        }
    }

    /// Reclaims any holding entries matching a newly connected `monitor`, filtering out user-relocated windows.
    public func reclaim(
        for monitor: MonitorSnapshot,
        resolver: ContinuityTopologyResolver = ContinuityTopologyResolver()
    ) -> [DisplayHoldingEntry] {
        lock.withLock { state in
            var reclaimed: [DisplayHoldingEntry] = []
            var keysToRemove: [String] = []

            for (key, entry) in state.entriesByDisplayKey {
                let resolution = resolver.resolveDisplay(
                    forKey: entry.missingDisplayKey,
                    fingerprint: entry.displayFingerprint,
                    expectedBounds: entry.displayTopology?.bounds.cgRect,
                    sourceTopology: entry.displayTopology,
                    in: [monitor],
                    allowFallbackToPrimary: false
                )
                switch resolution.confidence {
                case .exactStableKey, .displayUUID, .vendorModelAndDimensions:
                    var cleanEntry = entry
                    cleanEntry.heldWindows = entry.heldWindows.filter { !$0.value.userRelocated }
                    let activeIDs = Set(cleanEntry.heldWindows.keys)
                    cleanEntry.stages = entry.stages.map { stage in
                        StageSnapshotRecord(
                            id: stage.id,
                            name: stage.name,
                            mode: stage.mode,
                            orderIndex: stage.orderIndex,
                            isPinned: stage.isPinned,
                            primaryDisplayKey: stage.primaryDisplayKey,
                            windowIDs: stage.windowIDs.filter { activeIDs.contains($0) },
                            windows: stage.windows.filter { activeIDs.contains($0.windowID) },
                            focusedWindowID: stage.focusedWindowID.flatMap { activeIDs.contains($0) ? $0 : nil },
                            zOrderWindowIDs: stage.zOrderWindowIDs.filter { activeIDs.contains($0) },
                            nativeSpaceID: stage.nativeSpaceID,
                            updatedAt: stage.updatedAt
                        )
                    }
                    reclaimed.append(cleanEntry)
                    keysToRemove.append(key)
                case .fallbackPrimary, .unmatched:
                    continue
                }
            }

            for key in keysToRemove {
                state.entriesByDisplayKey.removeValue(forKey: key)
            }
            return reclaimed.sorted { $0.heldAt < $1.heldAt }
        }
    }

    /// Re-inserts a previously reclaimed entry (e.g. when restoration was deferred by Red Line 4).
    public func restoreEntries(_ entries: [DisplayHoldingEntry]) {
        guard !entries.isEmpty else { return }
        lock.withLock { state in
            for entry in entries {
                state.entriesByDisplayKey[entry.missingDisplayKey] = entry
            }
        }
    }

    /// Marks a held window as manually relocated by the user so monitor reconnect will not yank it back.
    @discardableResult
    public func markWindowRelocatedByUser(_ windowID: WindowID) -> Bool {
        lock.withLock { state in
            var marked = false
            for key in Array(state.entriesByDisplayKey.keys) {
                guard var entry = state.entriesByDisplayKey[key] else { continue }
                if var held = entry.heldWindows[windowID] {
                    held.userRelocated = true
                    entry.heldWindows[windowID] = held
                    state.entriesByDisplayKey[key] = entry
                    marked = true
                }
            }
            return marked
        }
    }

    /// Releases a window from all holding entries (e.g. when the window closes).
    public func releaseWindow(_ windowID: WindowID) {
        lock.withLock { state in
            for key in Array(state.entriesByDisplayKey.keys) {
                guard var entry = state.entriesByDisplayKey[key] else { continue }
                entry.heldWindows.removeValue(forKey: windowID)
                entry.stages = entry.stages.map { stage in
                    StageSnapshotRecord(
                        id: stage.id,
                        name: stage.name,
                        mode: stage.mode,
                        orderIndex: stage.orderIndex,
                        isPinned: stage.isPinned,
                        primaryDisplayKey: stage.primaryDisplayKey,
                        windowIDs: stage.windowIDs.filter { $0 != windowID },
                        windows: stage.windows.filter { $0.windowID != windowID },
                        focusedWindowID: stage.focusedWindowID == windowID ? nil : stage.focusedWindowID,
                        zOrderWindowIDs: stage.zOrderWindowIDs.filter { $0 != windowID },
                        nativeSpaceID: stage.nativeSpaceID,
                        updatedAt: stage.updatedAt
                    )
                }
                if entry.heldWindows.isEmpty && entry.stages.allSatisfy({ $0.windowIDs.isEmpty }) {
                    state.entriesByDisplayKey.removeValue(forKey: key)
                } else {
                    state.entriesByDisplayKey[key] = entry
                }
            }
        }
    }

    public func dismissEntry(id: StageID) {
        lock.withLock { state in
            let keysToRemove = state.entriesByDisplayKey.compactMap { $0.value.id == id ? $0.key : nil }
            for key in keysToRemove {
                state.entriesByDisplayKey.removeValue(forKey: key)
            }
        }
    }

    @discardableResult
    public func removeEntry(forDisplayKey displayKey: String) -> DisplayHoldingEntry? {
        lock.withLock { state in
            state.entriesByDisplayKey.removeValue(forKey: displayKey)
        }
    }

    public func clearAll() {
        lock.withLock { $0.entriesByDisplayKey.removeAll() }
    }

    public func exportRecords() -> [DisplayHoldingStageRecord] {
        entries.map { $0.toPersistenceRecord() }
    }

    public func load(
        from records: [DisplayHoldingStageRecord],
        knownTopologies: [DisplayTopologyRecord] = []
    ) {
        lock.withLock { state in
            state.entriesByDisplayKey.removeAll()
            for record in records {
                let topo = ContinuityTopologyResolver.findTopologyRecord(
                    forKey: record.missingDisplayKey,
                    in: knownTopologies
                )
                state.entriesByDisplayKey[record.missingDisplayKey] = DisplayHoldingEntry(
                    from: record,
                    displayTopology: topo
                )
            }
        }
    }

    // MARK: - WorkspaceDisplayHolding Conformance

    public func holdSavedStage(
        _ stage: SavedSetupStageRecord,
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint?,
        sourceTopology: DisplayTopologyRecord? = nil
    ) async {
        let resolvedFingerprint = displayFingerprint
            ?? sourceTopology?.fingerprint
            ?? DisplayFingerprint(displayUUID: missingDisplayKey)
        let timestamp = now()

        let topology: DisplayTopologyRecord
        if let sourceTopology {
            topology = DisplayTopologyRecord(
                fingerprint: resolvedFingerprint,
                bounds: sourceTopology.bounds,
                safeArea: sourceTopology.safeArea,
                isPrimary: sourceTopology.isPrimary,
                nickname: sourceTopology.nickname
            )
        } else {
            topology = DisplayTopologyRecord(
                fingerprint: resolvedFingerprint,
                bounds: PersistedRect(x: 0, y: 0, width: 1440, height: 900),
                safeArea: PersistedRect(x: 0, y: 24, width: 1440, height: 876),
                isPrimary: false,
                nickname: nil
            )
        }

        let key = topology.fingerprint.stableKey
        lock.withLock { state in
            var entry = state.entriesByDisplayKey[key] ?? DisplayHoldingEntry(
                id: StageID(),
                missingDisplayKey: key,
                displayFingerprint: topology.fingerprint,
                displayTopology: topology,
                stages: [],
                heldWindows: [:],
                heldAt: timestamp
            )
            entry.displayTopology = topology

            var existingIDs = Set(entry.heldWindows.keys)
            var windowRecords: [WindowIdentityRecord] = []
            windowRecords.reserveCapacity(stage.windows.count)

            for savedWin in stage.windows {
                let syntheticID = Self.allocateSyntheticWindowID(
                    counter: &state.nextSyntheticWindowCounter,
                    existingIDs: &existingIDs
                )
                let record = WindowIdentityRecord(
                    windowID: syntheticID,
                    pid: 0,
                    bundleIdentifier: savedWin.bundleIdentifier,
                    appName: savedWin.appName,
                    title: savedWin.titlePattern,
                    displayKey: missingDisplayKey,
                    lastKnownFrame: savedWin.frame
                )
                windowRecords.append(record)
                entry.heldWindows[syntheticID] = HeldWindowState(
                    record: record,
                    originalStageID: stage.stageID,
                    originalDisplayKey: missingDisplayKey,
                    heldAt: timestamp,
                    userRelocated: false
                )
            }

            let snapshotStage = StageSnapshotRecord(
                id: stage.stageID,
                name: stage.name,
                mode: stage.mode,
                orderIndex: entry.stages.count,
                isPinned: false,
                primaryDisplayKey: missingDisplayKey,
                windowIDs: windowRecords.map(\.windowID),
                windows: windowRecords,
                focusedWindowID: windowRecords.first?.windowID,
                zOrderWindowIDs: windowRecords.map(\.windowID),
                nativeSpaceID: nil,
                updatedAt: timestamp
            )

            var mergedStagesByID = Dictionary(uniqueKeysWithValues: entry.stages.map { ($0.id, $0) })
            mergedStagesByID[snapshotStage.id] = snapshotStage
            entry.stages = mergedStagesByID.values.sorted { $0.orderIndex < $1.orderIndex }

            state.entriesByDisplayKey[key] = entry
        }
    }

    private static func allocateSyntheticWindowID(
        counter: inout UInt32,
        existingIDs: inout Set<WindowID>
    ) -> WindowID {
        while true {
            let suffix = counter & 0x7FFF_FFFF
            counter = counter >= 0x7FFF_FFFF ? 1 : (counter + 1)
            let candidate = WindowID(0x8000_0000 | (suffix == 0 ? 1 : suffix))
            if existingIDs.insert(candidate).inserted {
                return candidate
            }
        }
    }
}
