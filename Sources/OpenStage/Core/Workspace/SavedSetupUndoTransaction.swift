import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Pre-restore snapshot captured before applying a `SavedSetupRecord`.
public struct SavedSetupUndoSnapshot: Sendable, Equatable {
    public let id: UUID
    public let setupID: UUID
    public let setupName: String
    public let capturedAt: Date
    public let preRestoreStoreSnapshot: StageStoreSnapshot
    public let preRestoreShowInAllStagesWindowIDs: [WindowID]
    public let preRestoreWindowFrames: [WindowID: CGRect]
    public let preRestoreWindowDisplays: [WindowID: String]
    public let preRestoreWindowPIDs: [WindowID: pid_t]
    public let createdStageIDs: [StageID]

    public init(
        id: UUID = UUID(),
        setupID: UUID,
        setupName: String,
        capturedAt: Date,
        preRestoreStoreSnapshot: StageStoreSnapshot,
        preRestoreShowInAllStagesWindowIDs: [WindowID] = [],
        preRestoreWindowFrames: [WindowID: CGRect],
        preRestoreWindowDisplays: [WindowID: String] = [:],
        preRestoreWindowPIDs: [WindowID: pid_t] = [:],
        createdStageIDs: [StageID] = []
    ) {
        self.id = id
        self.setupID = setupID
        self.setupName = setupName
        self.capturedAt = capturedAt
        self.preRestoreStoreSnapshot = preRestoreStoreSnapshot
        self.preRestoreShowInAllStagesWindowIDs = preRestoreShowInAllStagesWindowIDs
        self.preRestoreWindowFrames = preRestoreWindowFrames
        self.preRestoreWindowDisplays = preRestoreWindowDisplays
        self.preRestoreWindowPIDs = preRestoreWindowPIDs
        self.createdStageIDs = createdStageIDs
    }
}

/// Outcome of rolling back a `SavedSetupUndoTransaction`.
public struct SavedSetupUndoResult: Sendable, Equatable {
    public let transactionID: UUID
    public let restoredFrameCount: Int
    public let restoredStageCount: Int
    public let removedCreatedStageCount: Int
    public let restoredActiveStageID: StageID?
    public let deferredForRedLine4: Bool

    public init(
        transactionID: UUID,
        restoredFrameCount: Int,
        restoredStageCount: Int,
        removedCreatedStageCount: Int,
        restoredActiveStageID: StageID?,
        deferredForRedLine4: Bool = false
    ) {
        self.transactionID = transactionID
        self.restoredFrameCount = restoredFrameCount
        self.restoredStageCount = restoredStageCount
        self.removedCreatedStageCount = removedCreatedStageCount
        self.restoredActiveStageID = restoredActiveStageID
        self.deferredForRedLine4 = deferredForRedLine4
    }
}

/// Errors thrown by `SavedSetupUndoTransaction`.
public enum SavedSetupUndoError: Error, Sendable, Equatable, LocalizedError {
    case alreadyRolledBack(UUID)

    public var errorDescription: String? {
        switch self {
        case let .alreadyRolledBack(id):
            return "Saved setup undo transaction \(id.uuidString) has already been rolled back."
        }
    }
}

/// Captures pre-restore stage & window geometry state and performs ordered, Red-Line-4-aware rollback.
public final class SavedSetupUndoTransaction: Identifiable, @unchecked Sendable {
    private struct MutableState: Sendable {
        var snapshot: SavedSetupUndoSnapshot
        var hasRolledBack: Bool = false
    }

    public let id: UUID
    private let lock: OSAllocatedUnfairLock<MutableState>

    public init(snapshot: SavedSetupUndoSnapshot) {
        self.id = snapshot.id
        self.lock = OSAllocatedUnfairLock(initialState: MutableState(snapshot: snapshot))
    }

    public var snapshot: SavedSetupUndoSnapshot {
        lock.withLock { $0.snapshot }
    }

    public var hasRolledBack: Bool {
        lock.withLock { $0.hasRolledBack }
    }

    public func appendCreatedStageID(_ stageID: StageID) {
        lock.withLock { state in
            if !state.snapshot.createdStageIDs.contains(stageID) {
                let s = state.snapshot
                state.snapshot = SavedSetupUndoSnapshot(
                    id: s.id,
                    setupID: s.setupID,
                    setupName: s.setupName,
                    capturedAt: s.capturedAt,
                    preRestoreStoreSnapshot: s.preRestoreStoreSnapshot,
                    preRestoreShowInAllStagesWindowIDs: s.preRestoreShowInAllStagesWindowIDs,
                    preRestoreWindowFrames: s.preRestoreWindowFrames,
                    preRestoreWindowDisplays: s.preRestoreWindowDisplays,
                    preRestoreWindowPIDs: s.preRestoreWindowPIDs,
                    createdStageIDs: s.createdStageIDs + [stageID]
                )
            }
        }
    }

    /// Reverts window frames, stage assignments, active stage, and created stages in safe order:
    /// 1. Check idempotency & Red Line 4 exposure/Space/sleep gate.
    /// 2. Restore pre-restore window frames via `WindowFrameApplying.applyBatchFrames`.
    /// 3. Restore pre-restore stage memberships BEFORE deleting created stages.
    /// 4. Switch back to `preRestoreStoreSnapshot.activeStageID` BEFORE deleting created stages.
    /// 5. Delete `createdStageIDs` (only while `stages.count > 1`).
    @MainActor
    public func rollback(
        stageCoordinator: any WorkspaceStageCoordinating,
        windowAccessibility: any WindowFrameApplying,
        desktopExposure: (any DesktopExposureProviding)? = nil,
        nativeSpaceCoordinator: (any NativeSpaceCoordinating)? = nil,
        sleepWakeGate: (any SleepWakeGating)? = nil
    ) async throws -> SavedSetupUndoResult {
        let currentSnapshot = try lock.withLock { state -> SavedSetupUndoSnapshot in
            if state.hasRolledBack {
                throw SavedSetupUndoError.alreadyRolledBack(state.snapshot.id)
            }
            return state.snapshot
        }

        // Red Line 4 gate: defer rollback if Mission Control / Show Desktop / Space transition / sleep-lock is active.
        if desktopExposure?.isExposureActive == true
            || nativeSpaceCoordinator?.shouldPauseRelayout(forDisplayIdentifier: nil) == true
            || sleepWakeGate?.isRelayoutGated == true {
            return SavedSetupUndoResult(
                transactionID: currentSnapshot.id,
                restoredFrameCount: 0,
                restoredStageCount: 0,
                removedCreatedStageCount: 0,
                restoredActiveStageID: nil,
                deferredForRedLine4: true
            )
        }

        // 1. Restore stage memberships BEFORE deleting created stages & before applying live AX frames.
        var restoredStageCount = 0
        var stageIDsByWindow: [WindowID: [StageID]] = [:]
        var stageRecordByID: [StageID: StageSnapshotRecord] = [:]
        for stageRecord in currentSnapshot.preRestoreStoreSnapshot.stages {
            guard stageCoordinator.stage(for: stageRecord.id) != nil else { continue }
            restoredStageCount += 1
            stageRecordByID[stageRecord.id] = stageRecord
            for wid in stageRecord.windowIDs {
                stageIDsByWindow[wid, default: []].append(stageRecord.id)
            }
        }
        let showInAllSet = Set(
            currentSnapshot.preRestoreShowInAllStagesWindowIDs
                + currentSnapshot.preRestoreStoreSnapshot.showInAllStagesWindowIDs
        )
        for wid in stageIDsByWindow.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let targetStageIDs = stageIDsByWindow[wid] ?? []
            let isShowInAll = showInAllSet.contains(wid)
            if !targetStageIDs.isEmpty || isShowInAll {
                _ = try? await stageCoordinator.setWindowStages(
                    wid,
                    stageIDs: targetStageIDs,
                    showInAllStages: isShowInAll
                )
            }
        }

        // 2. Switch back to pre-restore active Stage BEFORE deleting created stages and BEFORE applying live AX frames.
        var restoredActiveStageID: StageID?
        if let preActiveID = currentSnapshot.preRestoreStoreSnapshot.activeStageID,
           stageCoordinator.stage(for: preActiveID) != nil {
            if stageCoordinator.activeStageID != preActiveID {
                _ = try? await stageCoordinator.switchToStage(preActiveID, reason: .continuity)
            }
            restoredActiveStageID = preActiveID
        }

        // 3. Delete created stages safely while keeping at least 1 Stage alive.
        var removedCreatedCount = 0
        for createdID in currentSnapshot.createdStageIDs {
            guard stageCoordinator.stages.count > 1,
                  stageCoordinator.stage(for: createdID) != nil else {
                continue
            }
            try await stageCoordinator.deleteStage(id: createdID, moveWindowsTo: restoredActiveStageID)
            removedCreatedCount += 1
        }

        // 4. Restore pre-restore window frames for active-stage or unstashed windows (skipping native fullscreen & stashed inactive stages).
        var frameMutations: [WindowFrameMutation] = []
        var inactiveFrameUpdates: [(windowID: WindowID, stageID: StageID, frame: PersistedRect, displayKey: String?)] = []
        frameMutations.reserveCapacity(currentSnapshot.preRestoreWindowFrames.count)
        for wid in currentSnapshot.preRestoreWindowFrames.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let frame = currentSnapshot.preRestoreWindowFrames[wid] else { continue }
            if nativeSpaceCoordinator?.isWindowInNativeFullScreen(windowID: wid) == true {
                continue
            }
            let activeStagesContainingWindow = stageCoordinator.stages.filter {
                stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(wid)
            }
            let activeStageIDs = Set(activeStagesContainingWindow.map(\.id))
            let isStashed = stageCoordinator.isWindowStashedOrHidden(wid)
            if !activeStagesContainingWindow.isEmpty || !isStashed {
                frameMutations.append(
                    WindowFrameMutation(
                        windowID: wid,
                        pid: currentSnapshot.preRestoreWindowPIDs[wid],
                        frame: frame,
                        animated: false
                    )
                )
            }
            let inactiveStageIDs = (stageIDsByWindow[wid] ?? []).filter { !activeStageIDs.contains($0) }
            if !activeStagesContainingWindow.isEmpty || isStashed {
                for sid in inactiveStageIDs {
                    let recDisplayKey = stageRecordByID[sid]?.windows.first(where: { $0.windowID == wid })?.displayKey
                        ?? currentSnapshot.preRestoreWindowDisplays[wid]
                    let recFrame = stageRecordByID[sid]?.windows.first(where: { $0.windowID == wid })?.lastKnownFrame
                        ?? PersistedRect(frame)
                    inactiveFrameUpdates.append((
                        windowID: wid,
                        stageID: sid,
                        frame: recFrame,
                        displayKey: recDisplayKey
                    ))
                }
            }
        }

        var restoredFrameCount = 0
        if !frameMutations.isEmpty {
            let results = try await windowAccessibility.applyBatchFrames(frameMutations)
            for result in results where result.succeeded {
                restoredFrameCount += 1
                let persistedFrame = PersistedRect(result.requestedFrame)
                let fallbackDisplayKey = currentSnapshot.preRestoreWindowDisplays[result.windowID]
                let activeStagesContainingWindow = stageCoordinator.stages.filter {
                    stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(result.windowID)
                }
                let targetStageIDs = activeStagesContainingWindow.isEmpty
                    ? (stageIDsByWindow[result.windowID] ?? [])
                    : activeStagesContainingWindow.map(\.id)
                for sid in targetStageIDs {
                    stageCoordinator.updateWindowFrameRecord(
                        result.windowID,
                        inStageID: sid,
                        frame: persistedFrame,
                        displayKey: fallbackDisplayKey
                    )
                    try? stageCoordinator.stageStore.updateWindowFrame(
                        windowID: result.windowID,
                        inStageID: sid,
                        frame: persistedFrame,
                        displayKey: fallbackDisplayKey
                    )
                }
            }
        }
        for inactive in inactiveFrameUpdates {
            stageCoordinator.updateWindowFrameRecord(
                inactive.windowID,
                inStageID: inactive.stageID,
                frame: inactive.frame,
                displayKey: inactive.displayKey
            )
            try? stageCoordinator.stageStore.updateWindowFrame(
                windowID: inactive.windowID,
                inStageID: inactive.stageID,
                frame: inactive.frame,
                displayKey: inactive.displayKey
            )
        }

        lock.withLock { state in
            state.hasRolledBack = true
        }

        return SavedSetupUndoResult(
            transactionID: currentSnapshot.id,
            restoredFrameCount: restoredFrameCount,
            restoredStageCount: restoredStageCount,
            removedCreatedStageCount: removedCreatedCount,
            restoredActiveStageID: restoredActiveStageID,
            deferredForRedLine4: false
        )
    }
}
