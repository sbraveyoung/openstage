import Foundation
import os

public enum StageStoreError: Error, Sendable, Equatable, LocalizedError {
    case stageNotFound(StageID)
    case duplicateStageID(StageID)
    case invalidStageOrder

    public var errorDescription: String? {
        switch self {
        case let .stageNotFound(id):
            return "Stage \(id) does not exist in StageStore."
        case let .duplicateStageID(id):
            return "Stage \(id) already exists in StageStore."
        case .invalidStageOrder:
            return "Stage reorder IDs must match the exact set of existing Stage IDs."
        }
    }
}

/// Thread-safe persistence interface for Stage definitions, active selection, and window assignments.
public protocol StageStoring: Sendable {
    func load() throws -> StageStoreLoadResult
    func currentSnapshot() -> StageStoreSnapshot
    func stage(id: StageID) -> StageSnapshotRecord?

    @discardableResult
    func createStage(
        id: StageID,
        name: String,
        mode: DefaultWindowMode,
        primaryDisplayKey: String?,
        isPinned: Bool
    ) throws -> StageSnapshotRecord

    func renameStage(id: StageID, name: String) throws
    func setStageMode(id: StageID, mode: DefaultWindowMode) throws
    func deleteStage(id: StageID) throws
    func reorderStages(_ orderedIDs: [StageID]) throws
    func setActiveStage(id: StageID?, previousID: StageID?) throws
    func assignWindow(_ window: WindowIdentityRecord, toStageID stageID: StageID, zIndex: Int?) throws
    func shareWindow(_ window: WindowIdentityRecord, toStageID stageID: StageID, zIndex: Int?) throws
    func setWindowStages(_ window: WindowIdentityRecord, stageIDs: [StageID], showInAllStages: Bool) throws
    func removeWindow(windowID: WindowID, fromStageID stageID: StageID) throws
    func updateWindowFrame(windowID: WindowID, frame: PersistedRect, displayKey: String?) throws
    func updateWindowFrame(windowID: WindowID, inStageID stageID: StageID, frame: PersistedRect, displayKey: String?) throws
    func updateFocusAndZOrder(stageID: StageID, focusedWindowID: WindowID?, zOrderWindowIDs: [WindowID]) throws
    func setDisplayModeOverride(displayKey: String, mode: DefaultWindowMode?) throws
    func commitAtomicSnapshot(_ snapshot: StageStoreSnapshot) throws
    func compact() throws
}

public extension StageStoring {
    func shareWindow(_ window: WindowIdentityRecord, toStageID stageID: StageID, zIndex: Int?) throws {
        try assignWindow(window, toStageID: stageID, zIndex: zIndex)
    }

    func setWindowStages(_ window: WindowIdentityRecord, stageIDs: [StageID], showInAllStages: Bool) throws {
        if let target = stageIDs.first {
            try assignWindow(window, toStageID: target, zIndex: nil)
        }
    }

    func updateWindowFrame(
        windowID: WindowID,
        inStageID _: StageID,
        frame: PersistedRect,
        displayKey: String?
    ) throws {
        try updateWindowFrame(windowID: windowID, frame: frame, displayKey: displayKey)
    }
}

/// Linearized, crash-safe Stage store backed by `StageStoreJournal` and `OSAllocatedUnfairLock`.
public final class StageStore: StageStoring, @unchecked Sendable {
    private struct State {
        var record: StageStoreJournalRecord
        var materializedSnapshot: StageStoreSnapshot
    }

    public let journal: StageStoreJournal
    private let stateLock: OSAllocatedUnfairLock<State>
    private let now: @Sendable () -> Date

    public init(
        journal: StageStoreJournal,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.journal = journal
        self.now = now
        let initial = StageStoreJournalRecord(lastCompactedAt: now())
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(record: initial, materializedSnapshot: initial.snapshot)
        )
    }

    public convenience init(
        paths: AppSupportPaths = .live(),
        durableFile: DurableFile = DurableFile(),
        configuration: StageStoreJournalConfiguration = StageStoreJournalConfiguration(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let journal = StageStoreJournal(
            fileURL: paths.stageStoreJournalURL,
            durableFile: durableFile,
            configuration: configuration,
            now: now
        )
        self.init(journal: journal, now: now)
    }

    @discardableResult
    public func load() throws -> StageStoreLoadResult {
        try stateLock.withLock { state in
            let result = try journal.loadOrCreate()
            state.record = result.record
            state.materializedSnapshot = result.materializedSnapshot
            return result
        }
    }

    public func currentSnapshot() -> StageStoreSnapshot {
        stateLock.withLock { $0.materializedSnapshot }
    }

    public func currentJournalRecord() -> StageStoreJournalRecord {
        stateLock.withLock { $0.record }
    }

    public func stage(id: StageID) -> StageSnapshotRecord? {
        stateLock.withLock { state in
            state.materializedSnapshot.stages.first { $0.id == id }
        }
    }

    @discardableResult
    public func createStage(
        id: StageID = StageID(),
        name: String,
        mode: DefaultWindowMode = .native,
        primaryDisplayKey: String? = nil,
        isPinned: Bool = false
    ) throws -> StageSnapshotRecord {
        try stateLock.withLock { state in
            if state.materializedSnapshot.stages.contains(where: { $0.id == id }) {
                throw StageStoreError.duplicateStageID(id)
            }
            let newStage = StageSnapshotRecord(
                id: id,
                name: name,
                mode: mode,
                orderIndex: state.materializedSnapshot.stages.count,
                isPinned: isPinned,
                primaryDisplayKey: primaryDisplayKey,
                updatedAt: now()
            )
            try applyOperation(.createStage(newStage), to: &state)
            return state.materializedSnapshot.stages.first { $0.id == id } ?? newStage
        }
    }

    public func renameStage(id: StageID, name: String) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == id }) else {
                throw StageStoreError.stageNotFound(id)
            }
            try applyOperation(.renameStage(stageID: id, name: name), to: &state)
        }
    }

    public func setStageMode(id: StageID, mode: DefaultWindowMode) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == id }) else {
                throw StageStoreError.stageNotFound(id)
            }
            try applyOperation(.setStageMode(stageID: id, mode: mode), to: &state)
        }
    }

    public func deleteStage(id: StageID) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == id }) else {
                throw StageStoreError.stageNotFound(id)
            }
            try applyOperation(.deleteStage(stageID: id), to: &state)
        }
    }

    public func reorderStages(_ orderedIDs: [StageID]) throws {
        try stateLock.withLock { state in
            let existingIDs = state.materializedSnapshot.stages.map(\.id)
            guard orderedIDs.count == existingIDs.count,
                  Set(orderedIDs) == Set(existingIDs) else {
                throw StageStoreError.invalidStageOrder
            }
            try applyOperation(.reorderStages(orderedIDs: orderedIDs), to: &state)
        }
    }

    public func setActiveStage(id: StageID?, previousID: StageID? = nil) throws {
        try stateLock.withLock { state in
            if let id, !state.materializedSnapshot.stages.contains(where: { $0.id == id }) {
                throw StageStoreError.stageNotFound(id)
            }
            let resolvedPrevious = previousID ?? state.materializedSnapshot.activeStageID
            try applyOperation(
                .setActiveStage(stageID: id, previousStageID: resolvedPrevious),
                to: &state
            )
        }
    }

    public func assignWindow(
        _ window: WindowIdentityRecord,
        toStageID stageID: StageID,
        zIndex: Int? = nil
    ) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == stageID }) else {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .assignWindow(window: window, toStageID: stageID, zIndex: zIndex),
                to: &state
            )
        }
    }

    public func shareWindow(
        _ window: WindowIdentityRecord,
        toStageID stageID: StageID,
        zIndex: Int? = nil
    ) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == stageID }) else {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .shareWindow(window: window, toStageID: stageID, zIndex: zIndex),
                to: &state
            )
        }
    }

    public func setWindowStages(
        _ window: WindowIdentityRecord,
        stageIDs: [StageID],
        showInAllStages: Bool
    ) throws {
        try stateLock.withLock { state in
            let knownStageIDs = Set(state.materializedSnapshot.stages.map(\.id))
            for stageID in stageIDs where !knownStageIDs.contains(stageID) {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .setWindowStages(window: window, stageIDs: stageIDs, showInAllStages: showInAllStages),
                to: &state
            )
        }
    }

    public func removeWindow(windowID: WindowID, fromStageID stageID: StageID) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == stageID }) else {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .removeWindow(windowID: windowID, fromStageID: stageID),
                to: &state
            )
        }
    }

    public func updateWindowFrame(windowID: WindowID, frame: PersistedRect, displayKey: String? = nil) throws {
        try stateLock.withLock { state in
            try applyOperation(
                .updateWindowFrame(windowID: windowID, frame: frame, displayKey: displayKey),
                to: &state
            )
        }
    }

    public func updateWindowFrame(
        windowID: WindowID,
        inStageID stageID: StageID,
        frame: PersistedRect,
        displayKey: String? = nil
    ) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == stageID }) else {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .updateWindowFrameInStage(windowID: windowID, stageID: stageID, frame: frame, displayKey: displayKey),
                to: &state
            )
        }
    }

    public func updateFocusAndZOrder(
        stageID: StageID,
        focusedWindowID: WindowID?,
        zOrderWindowIDs: [WindowID]
    ) throws {
        try stateLock.withLock { state in
            guard state.materializedSnapshot.stages.contains(where: { $0.id == stageID }) else {
                throw StageStoreError.stageNotFound(stageID)
            }
            try applyOperation(
                .updateFocusAndZOrder(
                    stageID: stageID,
                    focusedWindowID: focusedWindowID,
                    zOrderWindowIDs: zOrderWindowIDs
                ),
                to: &state
            )
        }
    }

    public func setDisplayModeOverride(displayKey: String, mode: DefaultWindowMode?) throws {
        try stateLock.withLock { state in
            try applyOperation(
                .setDisplayModeOverride(displayKey: displayKey, mode: mode),
                to: &state
            )
        }
    }

    public func commitAtomicSnapshot(_ snapshot: StageStoreSnapshot) throws {
        try stateLock.withLock { state in
            let record = try journal.commitSnapshot(
                snapshot,
                nextSequenceNumber: state.record.nextSequenceNumber
            )
            state.record = record
            state.materializedSnapshot = snapshot
        }
    }

    public func compact() throws {
        try stateLock.withLock { state in
            var working = state.record
            try journal.compact(&working)
            state.record = working
            state.materializedSnapshot = working.snapshot
        }
    }

    private func applyOperation(_ operation: StageJournalOperation, to state: inout State) throws {
        var workingRecord = state.record
        let prevEntryCount = workingRecord.entries.count
        _ = try journal.append(operation, to: &workingRecord, autoCompact: true)
        state.record = workingRecord
        if workingRecord.entries.isEmpty {
            // Threshold compaction folded everything into `workingRecord.snapshot`.
            state.materializedSnapshot = workingRecord.snapshot
        } else if workingRecord.entries.count > prevEntryCount, let newest = workingRecord.entries.last {
            state.materializedSnapshot = StageStoreJournal.replay(
                snapshot: state.materializedSnapshot,
                entries: [newest]
            )
        } else {
            state.materializedSnapshot = StageStoreJournal.replay(
                snapshot: workingRecord.snapshot,
                entries: workingRecord.entries
            )
        }
    }
}
