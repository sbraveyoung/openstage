import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Lifecycle state of a wake or topology-restore undo transaction.
public enum WakeRestoreTransactionState: String, Codable, Sendable, Equatable {
    case prepared
    case committed
    case rolledBack
}

/// Immutable per-window pre-restore state captured before applying continuity frame mutations.
public struct WakeRestoreWindowCapture: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: pid_t
    public let frameBeforeRestore: CGRect
    public let stageIDBeforeRestore: StageID?
    public let displayKeyBeforeRestore: String?
    public let isNativeFullScreen: Bool

    public init(
        windowID: WindowID,
        pid: pid_t,
        frameBeforeRestore: CGRect,
        stageIDBeforeRestore: StageID?,
        displayKeyBeforeRestore: String?,
        isNativeFullScreen: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.frameBeforeRestore = frameBeforeRestore
        self.stageIDBeforeRestore = stageIDBeforeRestore
        self.displayKeyBeforeRestore = displayKeyBeforeRestore
        self.isNativeFullScreen = isNativeFullScreen
    }
}

/// Result returned when rolling back a `WakeRestoreUndoTransaction`.
public struct WakeRestoreRollbackResult: Sendable, Equatable {
    public let transactionID: UUID
    public let restoredFrameCount: Int
    public let failedWindowIDs: [WindowID]
    public let restoredActiveStageID: StageID?
    public let wasAlreadyRolledBack: Bool
    public let deferredForRedLine4: Bool

    public init(
        transactionID: UUID,
        restoredFrameCount: Int,
        failedWindowIDs: [WindowID],
        restoredActiveStageID: StageID?,
        wasAlreadyRolledBack: Bool,
        deferredForRedLine4: Bool
    ) {
        self.transactionID = transactionID
        self.restoredFrameCount = restoredFrameCount
        self.failedWindowIDs = failedWindowIDs
        self.restoredActiveStageID = restoredActiveStageID
        self.wasAlreadyRolledBack = wasAlreadyRolledBack
        self.deferredForRedLine4 = deferredForRedLine4
    }
}

/// Atomic snapshot + idempotent rollback transaction for wake and display-topology restoration.
public final class WakeRestoreUndoTransaction: Identifiable, @unchecked Sendable {
    private struct MutableState: Sendable {
        var status: WakeRestoreTransactionState = .prepared
        var appliedMutations: [WindowFrameMutation] = []
        var reclaimedHoldingIDs: [StageID] = []
    }

    public let id: UUID
    public let createdAt: Date
    public let reason: CheckpointReason
    public let preRestoreActiveStageID: StageID?
    public let preRestoreStages: [StageSnapshotRecord]
    public let preRestoreShowInAllStagesWindowIDs: Set<WindowID>
    public let preRestoreHoldingRecords: [DisplayHoldingStageRecord]
    public let preRestoreTopologies: [DisplayTopologyRecord]
    public let capturedWindows: [WindowID: WakeRestoreWindowCapture]

    private let lock = OSAllocatedUnfairLock(initialState: MutableState())

    public init(
        id: UUID = UUID(),
        createdAt: Date,
        reason: CheckpointReason,
        preRestoreActiveStageID: StageID?,
        preRestoreStages: [StageSnapshotRecord],
        preRestoreShowInAllStagesWindowIDs: Set<WindowID> = [],
        preRestoreHoldingRecords: [DisplayHoldingStageRecord],
        preRestoreTopologies: [DisplayTopologyRecord] = [],
        capturedWindows: [WindowID: WakeRestoreWindowCapture]
    ) {
        self.id = id
        self.createdAt = createdAt
        self.reason = reason
        self.preRestoreActiveStageID = preRestoreActiveStageID
        self.preRestoreStages = preRestoreStages
        self.preRestoreShowInAllStagesWindowIDs = preRestoreShowInAllStagesWindowIDs
        self.preRestoreHoldingRecords = preRestoreHoldingRecords
        self.preRestoreTopologies = preRestoreTopologies
        self.capturedWindows = capturedWindows
    }

    public var status: WakeRestoreTransactionState {
        lock.withLock { $0.status }
    }

    public var appliedMutations: [WindowFrameMutation] {
        lock.withLock { $0.appliedMutations }
    }

    public var reclaimedHoldingIDs: [StageID] {
        lock.withLock { $0.reclaimedHoldingIDs }
    }

    public static func capture(
        reason: CheckpointReason,
        windows: [TrackedWindow],
        stages: [StageSnapshotRecord],
        activeStageID: StageID?,
        showInAllStagesWindowIDs: Set<WindowID> = [],
        holdingRecords: [DisplayHoldingStageRecord],
        topologies: [DisplayTopologyRecord] = [],
        now: Date = Date()
    ) -> WakeRestoreUndoTransaction {
        var stageByWindowID: [WindowID: StageID] = [:]
        for stage in stages {
            for wid in stage.windowIDs {
                stageByWindowID[wid] = stage.id
            }
        }

        var captures: [WindowID: WakeRestoreWindowCapture] = [:]
        captures.reserveCapacity(windows.count)
        for window in windows {
            captures[window.windowID] = WakeRestoreWindowCapture(
                windowID: window.windowID,
                pid: window.pid,
                frameBeforeRestore: window.frame,
                stageIDBeforeRestore: stageByWindowID[window.windowID],
                displayKeyBeforeRestore: window.displayStableKey,
                isNativeFullScreen: window.isFullscreen
            )
        }

        return WakeRestoreUndoTransaction(
            createdAt: now,
            reason: reason,
            preRestoreActiveStageID: activeStageID,
            preRestoreStages: stages,
            preRestoreShowInAllStagesWindowIDs: showInAllStagesWindowIDs,
            preRestoreHoldingRecords: holdingRecords,
            preRestoreTopologies: topologies,
            capturedWindows: captures
        )
    }

    public func recordAppliedMutations(
        _ mutations: [WindowFrameMutation],
        reclaimedHoldingIDs: [StageID] = []
    ) {
        lock.withLock { state in
            state.appliedMutations.append(contentsOf: mutations)
            state.reclaimedHoldingIDs.append(contentsOf: reclaimedHoldingIDs)
        }
    }

    public func markCommitted() {
        lock.withLock { state in
            if state.status == .prepared {
                state.status = .committed
            }
        }
    }

    /// Reverts frames applied by this transaction via `WindowFrameApplying.applyBatchFrames`,
    /// restores holding entries and stage memberships/active stage, respecting Red Line 4 gating.
    @MainActor
    public func rollback(
        using frameApplier: any WindowFrameApplying,
        stageCoordinator: (any ContinuityStageCoordinating)? = nil,
        stageStore: (any StageStoring)? = nil,
        holdingStage: DisplayHoldingStage? = nil,
        desktopExposure: (any DesktopExposureProviding)? = nil,
        nativeSpaceCoordinator: (any NativeSpaceCoordinating)? = nil,
        sleepWakeGate: (any SleepWakeGating)? = nil
    ) async throws -> WakeRestoreRollbackResult {
        let (alreadyRolledBack, recordedMutations) = lock.withLock { state -> (Bool, [WindowFrameMutation]) in
            if state.status == .rolledBack {
                return (true, [])
            }
            return (false, state.appliedMutations)
        }

        if alreadyRolledBack {
            return WakeRestoreRollbackResult(
                transactionID: id,
                restoredFrameCount: 0,
                failedWindowIDs: [],
                restoredActiveStageID: nil,
                wasAlreadyRolledBack: true,
                deferredForRedLine4: false
            )
        }

        // Red Line 4 gate: never mutate frames or switch stages during Mission Control, Show Desktop,
        // active Space transition, native fullscreen, or sleep/lock settle.
        if desktopExposure?.isExposureActive == true
            || nativeSpaceCoordinator?.shouldPauseRelayout(forDisplayIdentifier: nil) == true
            || sleepWakeGate?.isRelayoutGated == true {
            return WakeRestoreRollbackResult(
                transactionID: id,
                restoredFrameCount: 0,
                failedWindowIDs: [],
                restoredActiveStageID: nil,
                wasAlreadyRolledBack: false,
                deferredForRedLine4: true
            )
        }

        var reverseMutations: [WindowFrameMutation] = []
        var seenWindowIDs = Set<WindowID>()
        for mutation in recordedMutations where seenWindowIDs.insert(mutation.windowID).inserted {
            guard let captured = capturedWindows[mutation.windowID] else { continue }
            guard !captured.isNativeFullScreen,
                  nativeSpaceCoordinator?.isWindowInNativeFullScreen(windowID: captured.windowID) != true else {
                continue
            }
            reverseMutations.append(
                WindowFrameMutation(
                    windowID: captured.windowID,
                    pid: captured.pid,
                    frame: captured.frameBeforeRestore,
                    animated: false
                )
            )
        }

        if let stageCoordinator {
            // 1. Restore full per-window multi-stage memberships (preserving sharing & showInAllStages).
            var stageIDsByWindow: [WindowID: [StageID]] = [:]
            for stageSnapshot in preRestoreStages where stageCoordinator.stage(for: stageSnapshot.id) != nil {
                for wid in stageSnapshot.windowIDs {
                    stageIDsByWindow[wid, default: []].append(stageSnapshot.id)
                }
            }
            for wid in stageIDsByWindow.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                let targetStageIDs = stageIDsByWindow[wid] ?? []
                let isShowInAll = preRestoreShowInAllStagesWindowIDs.contains(wid)
                if !targetStageIDs.isEmpty || isShowInAll {
                    try? await stageCoordinator.setWindowStages(
                        wid,
                        stageIDs: targetStageIDs,
                        showInAllStages: isShowInAll
                    )
                }
            }

            // 2. Switch back to preRestoreActiveStageID BEFORE applying live AX frames.
            if let preActive = preRestoreActiveStageID,
               stageCoordinator.activeStageID != preActive,
               stageCoordinator.stage(for: preActive) != nil {
                _ = try? await stageCoordinator.switchToStage(preActive, reason: .continuity)
            }
        }

        var activeMutations: [WindowFrameMutation] = []
        var inactiveCaptures: [(windowID: WindowID, stageID: StageID, frame: PersistedRect, displayKey: String?)] = []
        var claimedLiveWindowIDs: Set<WindowID> = []
        for mutation in reverseMutations {
            let wid = mutation.windowID
            let stageIDsForWindow = preRestoreStages
                .filter { $0.windowIDs.contains(wid) }
                .map(\.id)
            let isVisibleInActiveStage: Bool
            let isStashedOrHidden: Bool
            if let stageCoordinator {
                isVisibleInActiveStage = stageCoordinator.stages.contains {
                    stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(wid)
                }
                isStashedOrHidden = stageCoordinator.isWindowStashedOrHidden(wid)
            } else {
                isVisibleInActiveStage = true
                isStashedOrHidden = false
            }
            if !claimedLiveWindowIDs.contains(wid) && (isVisibleInActiveStage || !isStashedOrHidden) {
                claimedLiveWindowIDs.insert(wid)
                activeMutations.append(mutation)
            } else {
                let fallbackStageID = capturedWindows[wid]?.stageIDBeforeRestore ?? stageIDsForWindow.first
                if let targetStageID = fallbackStageID {
                    inactiveCaptures.append((
                        windowID: wid,
                        stageID: targetStageID,
                        frame: PersistedRect(mutation.frame),
                        displayKey: capturedWindows[wid]?.displayKeyBeforeRestore
                    ))
                }
            }
        }

        var restoredCount = 0
        var failedIDs: [WindowID] = []
        if !activeMutations.isEmpty {
            let results = try await frameApplier.applyBatchFrames(activeMutations)
            for result in results {
                if result.succeeded {
                    restoredCount += 1
                    let persistedFrame = PersistedRect(result.requestedFrame)
                    let displayKey = capturedWindows[result.windowID]?.displayKeyBeforeRestore
                    let targetStageIDs: [StageID]
                    if let stageCoordinator {
                        let activeStages = stageCoordinator.stages.filter {
                            stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(result.windowID)
                        }
                        targetStageIDs = activeStages.isEmpty
                            ? (capturedWindows[result.windowID]?.stageIDBeforeRestore.map { [$0] } ?? [])
                            : activeStages.map(\.id)
                    } else {
                        targetStageIDs = capturedWindows[result.windowID]?.stageIDBeforeRestore.map { [$0] } ?? []
                    }
                    for sid in targetStageIDs {
                        stageCoordinator?.updateWindowFrameRecord(
                            result.windowID,
                            inStageID: sid,
                            frame: persistedFrame,
                            displayKey: displayKey
                        )
                        try? stageStore?.updateWindowFrame(
                            windowID: result.windowID,
                            inStageID: sid,
                            frame: persistedFrame,
                            displayKey: displayKey
                        )
                    }
                } else {
                    failedIDs.append(result.windowID)
                }
            }
        }
        for inactive in inactiveCaptures {
            stageCoordinator?.updateWindowFrameRecord(
                inactive.windowID,
                inStageID: inactive.stageID,
                frame: inactive.frame,
                displayKey: inactive.displayKey
            )
            try? stageStore?.updateWindowFrame(
                windowID: inactive.windowID,
                inStageID: inactive.stageID,
                frame: inactive.frame,
                displayKey: inactive.displayKey
            )
        }

        holdingStage?.load(from: preRestoreHoldingRecords, knownTopologies: preRestoreTopologies)

        lock.withLock { state in
            state.status = .rolledBack
        }

        return WakeRestoreRollbackResult(
            transactionID: id,
            restoredFrameCount: restoredCount,
            failedWindowIDs: failedIDs,
            restoredActiveStageID: preRestoreActiveStageID,
            wasAlreadyRolledBack: false,
            deferredForRedLine4: false
        )
    }
}
