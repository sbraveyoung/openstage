import Foundation

public struct StageStoreJournalConfiguration: Sendable, Equatable {
    public let compactionThresholdEntries: Int

    public init(compactionThresholdEntries: Int = 64) {
        self.compactionThresholdEntries = max(1, compactionThresholdEntries)
    }
}

public struct StageStoreLoadResult: Sendable, Equatable {
    public let record: StageStoreJournalRecord
    public let materializedSnapshot: StageStoreSnapshot
    public let wasQuarantined: Bool
    public let quarantineURL: URL?
    public let replayedEntryCount: Int

    public init(
        record: StageStoreJournalRecord,
        materializedSnapshot: StageStoreSnapshot,
        wasQuarantined: Bool,
        quarantineURL: URL?,
        replayedEntryCount: Int
    ) {
        self.record = record
        self.materializedSnapshot = materializedSnapshot
        self.wasQuarantined = wasQuarantined
        self.quarantineURL = quarantineURL
        self.replayedEntryCount = replayedEntryCount
    }
}

/// Deterministic write-ahead journal for `StageStore` mutations with threshold compaction
/// and corrupt payload quarantine via `DurableFile`.
public final class StageStoreJournal: @unchecked Sendable {
    public let fileURL: URL
    public let durableFile: DurableFile
    public let configuration: StageStoreJournalConfiguration
    private let now: @Sendable () -> Date

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        configuration: StageStoreJournalConfiguration = StageStoreJournalConfiguration(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.configuration = configuration
        self.now = now
    }

    public func loadOrCreate() throws -> StageStoreLoadResult {
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            StageStoreJournalRecord.self,
            from: fileURL
        )

        switch outcome {
        case let .loaded(loadedRecord):
            var normalized = loadedRecord
            let maxSeq = normalized.entries.map(\.sequence).max() ?? 0
            if normalized.nextSequenceNumber <= maxSeq {
                normalized.nextSequenceNumber = maxSeq + 1
            }
            let materialized = Self.replay(snapshot: normalized.snapshot, entries: normalized.entries)
            return StageStoreLoadResult(
                record: normalized,
                materializedSnapshot: materialized,
                wasQuarantined: false,
                quarantineURL: nil,
                replayedEntryCount: normalized.entries.count
            )

        case .missing:
            let empty = StageStoreJournalRecord(lastCompactedAt: now())
            return StageStoreLoadResult(
                record: empty,
                materializedSnapshot: empty.snapshot,
                wasQuarantined: false,
                quarantineURL: nil,
                replayedEntryCount: 0
            )

        case let .quarantined(quarantineURL, _):
            let empty = StageStoreJournalRecord(lastCompactedAt: now())
            return StageStoreLoadResult(
                record: empty,
                materializedSnapshot: empty.snapshot,
                wasQuarantined: true,
                quarantineURL: quarantineURL,
                replayedEntryCount: 0
            )
        }
    }

    /// Appends an operation to `record`, triggers threshold compaction if configured, and persists atomically.
    /// Returns `true` if compaction occurred during this append.
    @discardableResult
    public func append(
        _ operation: StageJournalOperation,
        to record: inout StageStoreJournalRecord,
        autoCompact: Bool = true
    ) throws -> Bool {
        try appendBatch([operation], to: &record, autoCompact: autoCompact)
    }

    /// Appends multiple operations to `record` in sequence and performs at most ONE atomic disk write.
    /// Returns `true` if threshold compaction occurred.
    @discardableResult
    public func appendBatch(
        _ operations: [StageJournalOperation],
        to record: inout StageStoreJournalRecord,
        autoCompact: Bool = true
    ) throws -> Bool {
        guard !operations.isEmpty else { return false }
        var candidate = record
        let compacted = prepareAppendBatch(operations, to: &candidate, autoCompact: autoCompact)
        try durableFile.writeAtomically(candidate, to: fileURL)
        record = candidate
        return compacted
    }

    /// Mutates `record` in memory for `operations` (folding into `record.snapshot` if compaction threshold is met)
    /// without performing disk I/O so callers can coalesce background flushes.
    @discardableResult
    public func prepareAppendBatch(
        _ operations: [StageJournalOperation],
        to record: inout StageStoreJournalRecord,
        autoCompact: Bool = true
    ) -> Bool {
        guard !operations.isEmpty else { return false }
        let timestamp = now()
        for operation in operations {
            let entry = StageJournalEntry(
                sequence: record.nextSequenceNumber,
                timestamp: timestamp,
                operation: operation
            )
            record.nextSequenceNumber &+= 1
            record.entries.append(entry)
        }
        if autoCompact && record.entries.count >= configuration.compactionThresholdEntries {
            record.snapshot = Self.replay(snapshot: record.snapshot, entries: record.entries)
            record.entries.removeAll(keepingCapacity: false)
            record.lastCompactedAt = timestamp
            return true
        }
        return false
    }

    /// Folds all pending `entries` into `record.snapshot`, clears `entries`, and persists atomically.
    public func compact(_ record: inout StageStoreJournalRecord) throws {
        var candidate = record
        candidate.snapshot = Self.replay(snapshot: candidate.snapshot, entries: candidate.entries)
        candidate.entries.removeAll(keepingCapacity: false)
        candidate.lastCompactedAt = now()
        try durableFile.writeAtomically(candidate, to: fileURL)
        record = candidate
    }

    /// Atomically replaces the journal with a fresh compacted snapshot.
    public func commitSnapshot(
        _ snapshot: StageStoreSnapshot,
        nextSequenceNumber: UInt64 = 1
    ) throws -> StageStoreJournalRecord {
        let record = StageStoreJournalRecord(
            schemaVersion: StageStoreJournalRecord.currentSchemaVersion,
            lastCompactedAt: now(),
            nextSequenceNumber: max(1, nextSequenceNumber),
            snapshot: snapshot,
            entries: []
        )
        try durableFile.writeAtomically(record, to: fileURL)
        return record
    }

    /// Pure deterministic reducer applying `entries` in ascending sequence order onto `snapshot`.
    public static func replay(
        snapshot: StageStoreSnapshot,
        entries: [StageJournalEntry]
    ) -> StageStoreSnapshot {
        guard !entries.isEmpty else { return snapshot }
        let sorted = entries.sorted { lhs, rhs in
            if lhs.sequence != rhs.sequence {
                return lhs.sequence < rhs.sequence
            }
            return lhs.timestamp < rhs.timestamp
        }

        var result = snapshot
        for entry in sorted {
            apply(entry.operation, timestamp: entry.timestamp, to: &result)
        }
        return result
    }

    private static func apply(
        _ operation: StageJournalOperation,
        timestamp: Date,
        to snapshot: inout StageStoreSnapshot
    ) {
        switch operation {
        case let .createStage(stage):
            guard !snapshot.stages.contains(where: { $0.id == stage.id }) else { return }
            var newStage = stage
            newStage.orderIndex = snapshot.stages.count
            for sharedWindowID in snapshot.showInAllStagesWindowIDs where !newStage.windowIDs.contains(sharedWindowID) {
                if let existingRecord = snapshot.stages.lazy.flatMap(\.windows).first(where: { $0.windowID == sharedWindowID }) {
                    newStage.windows.append(existingRecord)
                    newStage.windowIDs.append(sharedWindowID)
                    if !newStage.zOrderWindowIDs.contains(sharedWindowID) {
                        newStage.zOrderWindowIDs.append(sharedWindowID)
                    }
                }
            }
            snapshot.stages.append(newStage)

        case let .deleteStage(stageID):
            snapshot.stages.removeAll { $0.id == stageID }
            for idx in snapshot.stages.indices {
                snapshot.stages[idx].orderIndex = idx
            }
            if snapshot.activeStageID == stageID {
                snapshot.activeStageID = snapshot.stages.first?.id
            }
            if snapshot.previousStageID == stageID {
                snapshot.previousStageID = nil
            }

        case let .renameStage(stageID, name):
            guard let idx = snapshot.stages.firstIndex(where: { $0.id == stageID }) else { return }
            snapshot.stages[idx].name = name
            snapshot.stages[idx].updatedAt = timestamp

        case let .setStageMode(stageID, mode):
            guard let idx = snapshot.stages.firstIndex(where: { $0.id == stageID }) else { return }
            snapshot.stages[idx].mode = mode
            snapshot.stages[idx].updatedAt = timestamp

        case let .reorderStages(orderedIDs):
            var remaining = snapshot.stages
            var reordered: [StageSnapshotRecord] = []
            reordered.reserveCapacity(remaining.count)
            for id in orderedIDs {
                if let idx = remaining.firstIndex(where: { $0.id == id }) {
                    reordered.append(remaining.remove(at: idx))
                }
            }
            reordered.append(contentsOf: remaining)
            for idx in reordered.indices {
                reordered[idx].orderIndex = idx
            }
            snapshot.stages = reordered

        case let .setActiveStage(stageID, previousStageID):
            snapshot.activeStageID = stageID
            snapshot.previousStageID = previousStageID

        case let .assignWindow(window, targetStageID, zIndex):
            snapshot.showInAllStagesWindowIDs.removeAll { $0 == window.windowID }
            for idx in snapshot.stages.indices where snapshot.stages[idx].id != targetStageID {
                removeWindow(window.windowID, from: &snapshot.stages[idx], timestamp: timestamp)
            }
            guard let targetIdx = snapshot.stages.firstIndex(where: { $0.id == targetStageID }) else { return }
            let wasFocusedInTarget = snapshot.stages[targetIdx].focusedWindowID == window.windowID
            removeWindow(window.windowID, from: &snapshot.stages[targetIdx], timestamp: timestamp)
            snapshot.stages[targetIdx].windows.append(window)
            snapshot.stages[targetIdx].windowIDs.append(window.windowID)
            if let zIndex, zIndex >= 0, zIndex <= snapshot.stages[targetIdx].zOrderWindowIDs.count {
                snapshot.stages[targetIdx].zOrderWindowIDs.insert(window.windowID, at: zIndex)
            } else {
                snapshot.stages[targetIdx].zOrderWindowIDs.append(window.windowID)
            }
            if wasFocusedInTarget {
                snapshot.stages[targetIdx].focusedWindowID = window.windowID
            }
            snapshot.stages[targetIdx].updatedAt = timestamp

        case let .shareWindow(window, targetStageID, zIndex):
            guard let targetIdx = snapshot.stages.firstIndex(where: { $0.id == targetStageID }) else { return }
            let alreadyPresent = snapshot.stages[targetIdx].windowIDs.contains(window.windowID)
                || snapshot.stages[targetIdx].windows.contains(where: { $0.windowID == window.windowID })
            if !alreadyPresent {
                snapshot.stages[targetIdx].windows.append(window)
                snapshot.stages[targetIdx].windowIDs.append(window.windowID)
            } else if !snapshot.stages[targetIdx].windows.contains(where: { $0.windowID == window.windowID }) {
                snapshot.stages[targetIdx].windows.append(window)
            }
            if !snapshot.stages[targetIdx].windowIDs.contains(window.windowID) {
                snapshot.stages[targetIdx].windowIDs.append(window.windowID)
            }
            snapshot.stages[targetIdx].zOrderWindowIDs.removeAll { $0 == window.windowID }
            if let zIndex, zIndex >= 0, zIndex <= snapshot.stages[targetIdx].zOrderWindowIDs.count {
                snapshot.stages[targetIdx].zOrderWindowIDs.insert(window.windowID, at: zIndex)
            } else {
                snapshot.stages[targetIdx].zOrderWindowIDs.append(window.windowID)
            }
            snapshot.stages[targetIdx].updatedAt = timestamp

        case let .setWindowStages(window, stageIDs, showInAllStages):
            if showInAllStages {
                if !snapshot.showInAllStagesWindowIDs.contains(window.windowID) {
                    snapshot.showInAllStagesWindowIDs.append(window.windowID)
                }
            } else {
                snapshot.showInAllStagesWindowIDs.removeAll { $0 == window.windowID }
            }
            let validStageIDs = Set(snapshot.stages.map(\.id))
            let targetIDs: Set<StageID> = if showInAllStages {
                validStageIDs
            } else {
                Set(stageIDs).intersection(validStageIDs)
            }
            for idx in snapshot.stages.indices {
                let sid = snapshot.stages[idx].id
                if targetIDs.contains(sid) {
                    if !snapshot.stages[idx].windows.contains(where: { $0.windowID == window.windowID }) {
                        snapshot.stages[idx].windows.append(window)
                    }
                    if !snapshot.stages[idx].windowIDs.contains(window.windowID) {
                        snapshot.stages[idx].windowIDs.append(window.windowID)
                    }
                    if !snapshot.stages[idx].zOrderWindowIDs.contains(window.windowID) {
                        snapshot.stages[idx].zOrderWindowIDs.append(window.windowID)
                    }
                    snapshot.stages[idx].updatedAt = timestamp
                } else {
                    removeWindow(window.windowID, from: &snapshot.stages[idx], timestamp: timestamp)
                }
            }

        case let .removeWindow(windowID, stageID):
            guard let idx = snapshot.stages.firstIndex(where: { $0.id == stageID }) else { return }
            removeWindow(windowID, from: &snapshot.stages[idx], timestamp: timestamp)
            let stillInAnyStage = snapshot.stages.contains {
                $0.windowIDs.contains(windowID) || $0.windows.contains(where: { $0.windowID == windowID })
            }
            if !stillInAnyStage {
                snapshot.showInAllStagesWindowIDs.removeAll { $0 == windowID }
            }

        case let .updateWindowFrame(windowID, frame, displayKey):
            let activeMatchesDisplay: Int? = displayKey.flatMap { dKey in
                snapshot.activeStageID.flatMap { activeID in
                    snapshot.stages.firstIndex { stage in
                        stage.id == activeID && stage.windows.contains {
                            $0.windowID == windowID && ($0.displayKey == dKey || ($0.displayKey == nil && stage.primaryDisplayKey == dKey))
                        }
                    }
                }
            }
            let displayMatchedIdx: Int? = displayKey.flatMap { dKey in
                snapshot.stages.firstIndex { stage in
                    stage.windows.contains { $0.windowID == windowID && $0.displayKey == dKey }
                } ?? snapshot.stages.firstIndex { stage in
                    stage.primaryDisplayKey == dKey && stage.windows.contains { $0.windowID == windowID }
                }
            }
            let preferredStageIdx: Int? = activeMatchesDisplay
                ?? displayMatchedIdx
                ?? snapshot.activeStageID.flatMap { activeID in
                    snapshot.stages.firstIndex {
                        $0.id == activeID && $0.windows.contains { $0.windowID == windowID }
                    }
                }
                ?? snapshot.stages.firstIndex {
                    $0.windows.contains { $0.windowID == windowID }
                }
            if let sIdx = preferredStageIdx,
               let wIdx = snapshot.stages[sIdx].windows.firstIndex(where: { $0.windowID == windowID })
            {
                snapshot.stages[sIdx].windows[wIdx].lastKnownFrame = frame
                if let displayKey {
                    snapshot.stages[sIdx].windows[wIdx].displayKey = displayKey
                }
                snapshot.stages[sIdx].updatedAt = timestamp
            }

        case let .updateWindowFrameInStage(windowID, stageID, frame, displayKey):
            guard let sIdx = snapshot.stages.firstIndex(where: { $0.id == stageID }),
                  let wIdx = snapshot.stages[sIdx].windows.firstIndex(where: { $0.windowID == windowID })
            else {
                return
            }
            snapshot.stages[sIdx].windows[wIdx].lastKnownFrame = frame
            if let displayKey {
                snapshot.stages[sIdx].windows[wIdx].displayKey = displayKey
            }
            snapshot.stages[sIdx].updatedAt = timestamp

        case let .updateFocusAndZOrder(stageID, focusedWindowID, zOrderWindowIDs):
            guard let idx = snapshot.stages.firstIndex(where: { $0.id == stageID }) else { return }
            snapshot.stages[idx].focusedWindowID = focusedWindowID
            snapshot.stages[idx].zOrderWindowIDs = zOrderWindowIDs
            snapshot.stages[idx].updatedAt = timestamp

        case let .setDisplayModeOverride(displayKey, mode):
            if let mode {
                snapshot.displayModeOverrides[displayKey] = mode
            } else {
                snapshot.displayModeOverrides.removeValue(forKey: displayKey)
            }

        case let .setFullscreenDetachedOrigin(windowID, origin):
            let key = String(windowID.rawValue)
            if let origin {
                snapshot.fullscreenDetachedOriginsByWindowID[key] = origin
            } else {
                snapshot.fullscreenDetachedOriginsByWindowID.removeValue(forKey: key)
            }
        }
    }

    private static func removeWindow(
        _ windowID: WindowID,
        from stage: inout StageSnapshotRecord,
        timestamp: Date
    ) {
        let hadWindow = stage.windows.contains { $0.windowID == windowID }
            || stage.windowIDs.contains(windowID)
            || stage.zOrderWindowIDs.contains(windowID)
        guard hadWindow else { return }

        stage.windows.removeAll { $0.windowID == windowID }
        stage.windowIDs.removeAll { $0 == windowID }
        stage.zOrderWindowIDs.removeAll { $0 == windowID }
        if stage.focusedWindowID == windowID {
            stage.focusedWindowID = stage.zOrderWindowIDs.first ?? stage.windowIDs.first
        }
        stage.updatedAt = timestamp
    }
}
