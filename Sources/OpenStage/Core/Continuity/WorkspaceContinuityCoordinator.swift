import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Observation
import os

/// Narrow `@MainActor` stage coordination protocol satisfied directly by `StageManager`
/// without requiring modifications to `StageManager.swift`.
@MainActor
public protocol ContinuityStageCoordinating: AnyObject {
    var stages: [Stage] { get }
    var activeStageID: StageID? { get }
    func stage(for id: StageID) -> Stage?
    func stageContaining(windowID: WindowID) -> Stage?
    func stagesContaining(windowID: WindowID) -> [Stage]
    func isWindowShownInAllStages(_ windowID: WindowID) -> Bool
    func isStageVisibleOnAnyDisplay(_ stageID: StageID) -> Bool
    func isWindowStashedOrHidden(_ windowID: WindowID) -> Bool
    func activeStageID(forDisplayKey displayKey: String) -> StageID?
    func updateWindowFrameRecord(_ windowID: WindowID, inStageID stageID: StageID, frame: PersistedRect, displayKey: String?)
    @discardableResult
    func switchToStage(_ targetID: StageID, reason: StageSwitchReason) async throws -> StageSwitchResult
    func moveWindow(_ windowID: WindowID, toStageID targetStageID: StageID, atZIndex zIndex: Int?) async throws
    func shareWindow(_ windowID: WindowID, toStageID targetStageID: StageID, atZIndex zIndex: Int?) async throws
    func setWindowStages(_ windowID: WindowID, stageIDs: [StageID], showInAllStages: Bool) async throws
}

extension ContinuityStageCoordinating {
    public func stagesContaining(windowID: WindowID) -> [Stage] {
        stages.filter { $0.windows.contains(windowID) }
    }

    public func isWindowShownInAllStages(_: WindowID) -> Bool {
        false
    }

    public func isStageVisibleOnAnyDisplay(_ stageID: StageID) -> Bool {
        activeStageID == stageID
    }

    public func isWindowStashedOrHidden(_: WindowID) -> Bool {
        false
    }

    public func activeStageID(forDisplayKey _: String) -> StageID? {
        activeStageID
    }

    public func updateWindowFrameRecord(
        _: WindowID,
        inStageID _: StageID,
        frame _: PersistedRect,
        displayKey _: String?
    ) {}

    public func shareWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int?
    ) async throws {
        try await moveWindow(windowID, toStageID: targetStageID, atZIndex: zIndex)
    }

    public func setWindowStages(
        _ windowID: WindowID,
        stageIDs: [StageID],
        showInAllStages: Bool
    ) async throws {
        let targets = showInAllStages ? stages.map(\.id) : stageIDs
        guard let first = targets.first else { return }
        try await moveWindow(windowID, toStageID: first, atZIndex: nil)
        for sid in targets.dropFirst() {
            try await shareWindow(windowID, toStageID: sid, atZIndex: nil)
        }
    }
}

extension StageManager: ContinuityStageCoordinating {}

/// Outcome status of a continuity restore or topology reconciliation pass.
public enum ContinuityRestoreStatus: String, Sendable, Equatable {
    case restored
    case deferred
    case noCheckpoint
    case nothingToRestore
}

/// Summary produced after a wake/checkpoint/reclaim continuity restore pass.
public struct ContinuityRestoreSummary: Sendable, Equatable {
    public let status: ContinuityRestoreStatus
    public let reason: CheckpointReason
    public let restoredWindowCount: Int
    public let reclaimedDisplayKeys: [String]
    public let skippedExcludedWindowIDs: [WindowID]
    public let switchedToStageID: StageID?
    public let undoTransactionID: UUID?
    public let completedAt: Date

    public init(
        status: ContinuityRestoreStatus,
        reason: CheckpointReason,
        restoredWindowCount: Int,
        reclaimedDisplayKeys: [String] = [],
        skippedExcludedWindowIDs: [WindowID] = [],
        switchedToStageID: StageID? = nil,
        undoTransactionID: UUID? = nil,
        completedAt: Date = Date()
    ) {
        self.status = status
        self.reason = reason
        self.restoredWindowCount = restoredWindowCount
        self.reclaimedDisplayKeys = reclaimedDisplayKeys
        self.skippedExcludedWindowIDs = skippedExcludedWindowIDs
        self.switchedToStageID = switchedToStageID
        self.undoTransactionID = undoTransactionID
        self.completedAt = completedAt
    }
}

private struct ContinuityCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct ContinuityExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private final class ContinuityResources: @unchecked Sendable {
    private struct State: Sendable {
        var topologyCancellable: ContinuityCancellableBox?
        var gateTask: Task<Void, Never>?
        var topologyTask: Task<Void, Never>?
        var exposureToken: UUID?
        var exposureProvider: ContinuityExposureBox?
        var exposureResumeTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTopologyCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(ContinuityCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> ContinuityCancellableBox? in
            let prev = state.topologyCancellable
            state.topologyCancellable = wrapped
            return prev
        }
        old?.rawValue.cancel()
    }

    func setGateTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.gateTask
            state.gateTask = task
            return prev
        }
        old?.cancel()
    }

    func setTopologyTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.topologyTask
            state.topologyTask = task
            return prev
        }
        old?.cancel()
    }

    func setExposureSubscription(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let box = provider.map(ContinuityExposureBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, ContinuityExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = box
            return prev
        }
        if let token = old.0 {
            old.1?.provider.removeObserver(token)
        }
    }

    func setExposureResumeTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureResumeTask
            state.exposureResumeTask = task
            return prev
        }
        old?.cancel()
    }

    func currentTopologyTask() -> Task<Void, Never>? {
        lock.withLock { $0.topologyTask }
    }

    func currentExposureResumeTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureResumeTask }
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let current = state
            state = State()
            return current
        }
        snapshot.topologyCancellable?.rawValue.cancel()
        snapshot.gateTask?.cancel()
        snapshot.topologyTask?.cancel()
        snapshot.exposureResumeTask?.cancel()
        if let token = snapshot.exposureToken {
            snapshot.exposureProvider?.provider.removeObserver(token)
        }
    }
}

/// Orchestrates multi-display topology continuity, pre-sleep checkpointing (`workspace-checkpoint.json`),
/// disconnected-display holding (`DisplayHoldingStage`), wake restoration, Red Line 4 gating/deferral,
/// and atomic wake undo transactions.
@MainActor
@Observable
public final class WorkspaceContinuityCoordinator {
    public private(set) var lastCheckpoint: WorkspaceCheckpointRecord?
    public private(set) var lastRestoreSummary: ContinuityRestoreSummary?
    public private(set) var lastUndoTransaction: WakeRestoreUndoTransaction?
    public private(set) var pendingDeferredRestoreReason: CheckpointReason?
    public private(set) var heldEntries: [DisplayHoldingEntry] = []
    public private(set) var pending7DayDisconnectedReminders: [KnownDisplayRecord] = []
    public private(set) var isObserving: Bool = false
    public private(set) var processedGateTransitionCount: Int = 0

    @ObservationIgnored
    public let paths: AppSupportPaths
    @ObservationIgnored
    public let durableFile: DurableFile
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let stageCoordinator: any ContinuityStageCoordinating
    @ObservationIgnored
    public let stageStore: any StageStoring
    @ObservationIgnored
    public let frameApplier: any WindowFrameApplying
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let nativeSpaceCoordinator: any NativeSpaceCoordinating
    @ObservationIgnored
    public let eligibility: any WindowLayoutEligibility
    @ObservationIgnored
    public let sleepWakeGate: any SleepWakeGating
    @ObservationIgnored
    public let topologyResolver: ContinuityTopologyResolver
    @ObservationIgnored
    public let holdingStage: DisplayHoldingStage
    @ObservationIgnored
    public let layoutUndoStack: LayoutUndoStack?
    @ObservationIgnored
    public let knownDisplayHistoryStore: KnownDisplayHistoryStore?
    @ObservationIgnored
    public var legacyDisconnectedDisplayProvider: (@MainActor () -> [(displayKey: String, displayName: String?)])?
    @ObservationIgnored
    public var onForgetDisplayKeys: (@MainActor ([String]) -> Void)?
    @ObservationIgnored
    public var onDisplayReconfiguredRetile: (@MainActor (String) async -> Void)?
    @ObservationIgnored
    private let now: @Sendable () -> Date
    @ObservationIgnored
    private let resources = ContinuityResources()
    @ObservationIgnored
    private var pendingDeferredCheckpoint: WorkspaceCheckpointRecord?
    @ObservationIgnored
    private var pendingReclaimedEntries: [DisplayHoldingEntry] = []
    @ObservationIgnored
    private var pendingDisconnectedRelocations: [(tracked: TrackedWindow, stageMode: DefaultWindowMode, sourceSafeArea: CGRect?)] = []
    @ObservationIgnored
    private var lastKnownMonitorsByDisplayID: [CGDirectDisplayID: MonitorSnapshot] = [:]
    @ObservationIgnored
    private var gateCountWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored
    private var lastPersistedCheckpointDigest: Data?
    @ObservationIgnored
    public internal(set) var checkpointDiskWriteCount: Int = 0

    public init(
        paths: AppSupportPaths = .live(),
        durableFile: DurableFile = DurableFile(),
        topologyProvider: any DisplayTopologyProviding,
        windowTracker: any WindowTrackingProviding,
        stageCoordinator: any ContinuityStageCoordinating,
        stageStore: any StageStoring,
        frameApplier: any WindowFrameApplying,
        desktopExposure: any DesktopExposureProviding,
        nativeSpaceCoordinator: any NativeSpaceCoordinating,
        eligibility: any WindowLayoutEligibility,
        sleepWakeGate: any SleepWakeGating,
        topologyResolver: ContinuityTopologyResolver = ContinuityTopologyResolver(),
        holdingStage: DisplayHoldingStage = DisplayHoldingStage(),
        layoutUndoStack: LayoutUndoStack? = nil,
        knownDisplayHistoryStore: KnownDisplayHistoryStore? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.paths = paths
        self.durableFile = durableFile
        self.topologyProvider = topologyProvider
        self.windowTracker = windowTracker
        self.stageCoordinator = stageCoordinator
        self.stageStore = stageStore
        self.frameApplier = frameApplier
        self.desktopExposure = desktopExposure
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.eligibility = eligibility
        self.sleepWakeGate = sleepWakeGate
        self.topologyResolver = topologyResolver
        self.holdingStage = holdingStage
        self.layoutUndoStack = layoutUndoStack
        self.knownDisplayHistoryStore = knownDisplayHistoryStore
        self.now = now
        for monitor in topologyProvider.connectedMonitors() where !monitor.isMirrored {
            self.lastKnownMonitorsByDisplayID[monitor.displayID] = monitor
        }
    }

    deinit {
        resources.cleanup()
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isObserving else { return }
        isObserving = true

        _ = try? loadCheckpoint()
        syncKnownDisplayHistory(monitors: topologyProvider.connectedMonitors())
        _ = evaluate7DayDisconnectedReminders()

        let topologyCancellable = Self.subscribeTopology(
            provider: topologyProvider,
            resources: resources,
            coordinator: self
        )
        resources.setTopologyCancellable(topologyCancellable)

        let gateStream = sleepWakeGate.subscribeTransitions()
        let gateTask = Task { @MainActor [weak self] in
            for await transition in gateStream {
                await self?.handleSleepWakeTransition(transition)
            }
        }
        resources.setGateTask(gateTask)

        let exposureToken = Self.subscribeExposure(
            provider: desktopExposure,
            resources: resources,
            coordinator: self
        )
        resources.setExposureSubscription(token: exposureToken, provider: desktopExposure)
    }

    public func stop() {
        guard isObserving else { return }
        isObserving = false
        resources.cleanup()
    }

    public func waitForPendingTasks() async {
        await resources.currentTopologyTask()?.value
        await resources.currentExposureResumeTask()?.value
    }

    public func waitForGateTransitions(_ targetCount: Int) async {
        if processedGateTransitionCount >= targetCount {
            return
        }
        await withCheckedContinuation { continuation in
            gateCountWaiters.append((target: targetCount, continuation: continuation))
        }
    }

    // MARK: - Checkpoint Persistence

    @discardableResult
    public func loadCheckpoint() throws -> DurableReadOutcome<WorkspaceCheckpointRecord> {
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            WorkspaceCheckpointRecord.self,
            from: paths.workspaceCheckpointURL
        )
        switch outcome {
        case let .loaded(record):
            lastCheckpoint = record
            holdingStage.load(from: record.holdingStages, knownTopologies: record.connectedDisplays)
            heldEntries = holdingStage.entries
        case .missing:
            lastCheckpoint = nil
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.continuity.error(
                "Quarantined corrupt workspace checkpoint to \(quarantineURL.path, privacy: .public): \(reason, privacy: .public)"
            )
            lastCheckpoint = nil
        }
        return outcome
    }

    @discardableResult
    public func captureCheckpoint(reason: CheckpointReason) throws -> WorkspaceCheckpointRecord {
        let signpost = Signpost.begin(.continuity, name: "CaptureCheckpoint")
        defer { Signpost.end(signpost) }

        let monitors = topologyProvider.connectedMonitors()
        let displayBounds = monitors.map(\.frame)
        let topologies = ContinuityTopologyResolver.makeTopologyRecords(from: monitors)
        for monitor in monitors where !monitor.isMirrored {
            lastKnownMonitorsByDisplayID[monitor.displayID] = monitor
        }
        let liveByID = Dictionary(uniqueKeysWithValues: windowTracker.windows.map { ($0.windowID, $0) })

        let stageSnapshots: [StageSnapshotRecord] = stageCoordinator.stages.map { stage in
            let isStageVisible = stageCoordinator.isStageVisibleOnAnyDisplay(stage.id)
            var snapshot = stage.toSnapshotRecord()
            snapshot.windows = snapshot.windows.map { record in
                guard let live = liveByID[record.windowID] else { return record }
                var updated = record
                let isStashedOrParked = stageCoordinator.isWindowStashedOrHidden(record.windowID)
                    || (!displayBounds.isEmpty && LiveWindowFrameParker.isFrameCornerParked(live.frame, in: displayBounds))
                    || (!isStageVisible && !displayBounds.isEmpty && LiveWindowFrameParker.isFrameClampedToBottomRightCorner(live.frame, in: displayBounds))
                if isStashedOrParked && record.lastKnownFrame != nil {
                    if !live.title.isEmpty {
                        updated.title = live.title
                    }
                    updated.isNativeFullScreen = live.isFullscreen
                } else {
                    updated.lastKnownFrame = PersistedRect(live.frame)
                    updated.displayKey = live.displayStableKey ?? record.displayKey
                    updated.title = live.title
                    updated.isNativeFullScreen = live.isFullscreen
                    updated.isMinimized = live.isMinimized
                }
                return updated
            }
            return snapshot
        }

        let checkpoint = WorkspaceCheckpointRecord(
            capturedAt: now(),
            reason: reason,
            connectedDisplays: topologies,
            activeStageID: stageCoordinator.activeStageID,
            stages: stageSnapshots,
            holdingStages: holdingStage.exportRecords()
        )

        let digest = Self.checkpointSemanticDigest(for: checkpoint)
        if reason == .periodic,
           FileManager.default.fileExists(atPath: paths.workspaceCheckpointURL.path),
           let digest,
           digest == lastPersistedCheckpointDigest {
            lastCheckpoint = checkpoint
            heldEntries = holdingStage.entries
            return checkpoint
        }

        try durableFile.writeAtomically(checkpoint, to: paths.workspaceCheckpointURL)
        lastPersistedCheckpointDigest = digest
        checkpointDiskWriteCount &+= 1
        lastCheckpoint = checkpoint
        heldEntries = holdingStage.entries
        return checkpoint
    }

    private static func checkpointSemanticDigest(for checkpoint: WorkspaceCheckpointRecord) -> Data? {
        let normalized = WorkspaceCheckpointRecord(
            capturedAt: Date(timeIntervalSince1970: 0),
            reason: .periodic,
            connectedDisplays: checkpoint.connectedDisplays,
            activeStageID: checkpoint.activeStageID,
            stages: checkpoint.stages,
            holdingStages: checkpoint.holdingStages
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(normalized)
    }

    // MARK: - User Relocation Tracking

    /// Marks a window as explicitly moved by the user to another display so reconnecting its
    /// previous monitor will not yank it back.
    @discardableResult
    public func notifyUserRelocatedWindow(_ windowID: WindowID) -> Bool {
        let marked = holdingStage.markWindowRelocatedByUser(windowID)
        if marked {
            heldEntries = holdingStage.entries
        }
        return marked
    }

    // MARK: - Restore & Topology Handling

    @discardableResult
    public func restoreFromCheckpoint(
        _ checkpoint: WorkspaceCheckpointRecord? = nil,
        reason: CheckpointReason = .preSleep
    ) async throws -> ContinuityRestoreSummary {
        let resolvedCheckpoint: WorkspaceCheckpointRecord
        if let checkpoint {
            resolvedCheckpoint = checkpoint
        } else if let pendingDeferredCheckpoint {
            resolvedCheckpoint = pendingDeferredCheckpoint
        } else if let lastCheckpoint {
            resolvedCheckpoint = lastCheckpoint
        } else if case let .loaded(loaded) = try loadCheckpoint() {
            resolvedCheckpoint = loaded
        } else {
            let summary = ContinuityRestoreSummary(
                status: .noCheckpoint,
                reason: reason,
                restoredWindowCount: 0,
                completedAt: now()
            )
            lastRestoreSummary = summary
            return summary
        }

        if isRelayoutGated() {
            pendingDeferredRestoreReason = reason
            pendingDeferredCheckpoint = resolvedCheckpoint
            let summary = ContinuityRestoreSummary(
                status: .deferred,
                reason: reason,
                restoredWindowCount: 0,
                completedAt: now()
            )
            lastRestoreSummary = summary
            return summary
        }

        let signpost = Signpost.begin(.continuity, name: "RestoreCheckpoint")
        defer { Signpost.end(signpost) }

        pendingDeferredRestoreReason = nil
        pendingDeferredCheckpoint = nil

        let monitors = topologyProvider.connectedMonitors()
        let liveWindows = windowTracker.windows
        let showInAllWindowIDs = Set(
            liveWindows.map(\.windowID).filter { stageCoordinator.isWindowShownInAllStages($0) }
        )
        let transaction = WakeRestoreUndoTransaction.capture(
            reason: reason,
            windows: liveWindows,
            stages: stageCoordinator.stages.map { $0.toSnapshotRecord() },
            activeStageID: stageCoordinator.activeStageID,
            showInAllStagesWindowIDs: showInAllWindowIDs,
            holdingRecords: holdingStage.exportRecords(),
            topologies: resolvedCheckpoint.connectedDisplays,
            now: now()
        )

        var skippedExcluded: [WindowID] = []
        var frameTargetStageAndDisplay: [(windowID: WindowID, pid: pid_t, frame: CGRect, displayKey: String?, targetStageID: StageID, isWritableLive: Bool)] = []
        struct FallbackHeldDisplayBucket {
            let topology: DisplayTopologyRecord
            var stagesByID: [StageID: StageSnapshotRecord] = [:]
            var pairs: [(window: WindowIdentityRecord, stageID: StageID)] = []
        }
        var fallbackHeldByDisplayKey: [String: FallbackHeldDisplayBucket] = [:]
        var activeStageIDsOnConnectedDisplays = Set<StageID>()
        if let activeID = stageCoordinator.activeStageID {
            activeStageIDsOnConnectedDisplays.insert(activeID)
        }
        for mon in monitors {
            if let displayActiveID = stageCoordinator.activeStageID(forDisplayKey: mon.stableKey) {
                activeStageIDsOnConnectedDisplays.insert(displayActiveID)
            }
        }
        let prioritizedStages = resolvedCheckpoint.stages.sorted { lhs, rhs in
            let lhsRank: Int = if lhs.id == resolvedCheckpoint.activeStageID {
                0
            } else if activeStageIDsOnConnectedDisplays.contains(lhs.id) {
                1
            } else {
                2
            }
            let rhsRank: Int = if rhs.id == resolvedCheckpoint.activeStageID {
                0
            } else if activeStageIDsOnConnectedDisplays.contains(rhs.id) {
                1
            } else {
                2
            }
            return lhsRank < rhsRank
        }

        for stageRecord in prioritizedStages {
            var claimedInStage = Set<WindowID>()
            for windowRecord in stageRecord.windows {
                guard let liveWindow = topologyResolver.matchLiveWindow(
                    for: windowRecord,
                    among: liveWindows,
                    alreadyMatched: claimedInStage
                ) else {
                    continue
                }
                claimedInStage.insert(liveWindow.windowID)

                let candidateDisplayKey = windowRecord.displayKey ?? stageRecord.primaryDisplayKey
                let displayResolution = topologyResolver.resolveDisplay(
                    forKey: candidateDisplayKey,
                    knownTopologies: resolvedCheckpoint.connectedDisplays,
                    in: monitors,
                    allowFallbackToPrimary: true
                )
                guard let targetMonitor = displayResolution.matchedMonitor else { continue }

                if !isWindowEligibleForContinuityRecord(liveWindow, stageMode: stageRecord.mode, displayKey: targetMonitor.stableKey) {
                    if !skippedExcluded.contains(liveWindow.windowID) {
                        skippedExcluded.append(liveWindow.windowID)
                    }
                    continue
                }

                if displayResolution.confidence == .fallbackPrimary,
                   let missingKey = candidateDisplayKey,
                   !missingKey.isEmpty,
                   missingKey != targetMonitor.stableKey,
                   let sourceTopo = displayResolution.sourceTopology
                    ?? ContinuityTopologyResolver.findTopologyRecord(
                        forKey: missingKey,
                        in: resolvedCheckpoint.connectedDisplays
                    ) {
                    var bucket = fallbackHeldByDisplayKey[missingKey] ?? FallbackHeldDisplayBucket(topology: sourceTopo)
                    bucket.stagesByID[stageRecord.id] = stageRecord
                    bucket.pairs.append((window: windowRecord, stageID: stageRecord.id))
                    fallbackHeldByDisplayKey[missingKey] = bucket
                }

                let originalFrame = windowRecord.lastKnownFrame?.cgRect ?? liveWindow.frame
                let sourceSafeArea = displayResolution.sourceTopology?.safeArea.cgRect
                let resolvedGeometry = topologyResolver.resolveWindowFrame(
                    originalFrame: originalFrame,
                    sourceSafeArea: sourceSafeArea,
                    targetMonitor: targetMonitor,
                    confidence: displayResolution.confidence
                )

                frameTargetStageAndDisplay.append(
                    (
                        windowID: liveWindow.windowID,
                        pid: liveWindow.pid,
                        frame: resolvedGeometry.frame,
                        displayKey: targetMonitor.stableKey,
                        targetStageID: stageRecord.id,
                        isWritableLive: isWindowWritableForLiveRelayout(liveWindow)
                    )
                )
            }
        }

        if !fallbackHeldByDisplayKey.isEmpty {
            let holdTimestamp = now()
            for (_, bucket) in fallbackHeldByDisplayKey.sorted(by: { $0.key < $1.key }) {
                _ = holdingStage.holdDisplay(
                    topology: bucket.topology,
                    stages: Array(bucket.stagesByID.values),
                    windows: bucket.pairs,
                    at: holdTimestamp
                )
            }
            heldEntries = holdingStage.entries
        }

        // 1. Restore stage memberships BEFORE switching stages, preserving existing sharing & showInAllStages.
        let targetStageCountByWindowID = Dictionary(grouping: frameTargetStageAndDisplay, by: \.windowID).mapValues(\.count)
        for entry in frameTargetStageAndDisplay {
            if let targetStage = stageCoordinator.stage(for: entry.targetStageID),
               !targetStage.windows.contains(entry.windowID) {
                let hasPreExistingSharing = stageCoordinator.isWindowShownInAllStages(entry.windowID)
                    || stageCoordinator.stagesContaining(windowID: entry.windowID).count > 1
                if (targetStageCountByWindowID[entry.windowID] ?? 1) > 1 || hasPreExistingSharing {
                    try? await stageCoordinator.shareWindow(
                        entry.windowID,
                        toStageID: entry.targetStageID,
                        atZIndex: nil
                    )
                } else {
                    try? await stageCoordinator.moveWindow(
                        entry.windowID,
                        toStageID: entry.targetStageID,
                        atZIndex: nil
                    )
                }
            }
        }

        // 2. Switch to checkpoint's active Stage BEFORE applying live AX frames so inactive Stage windows stay stashed.
        var switchedStageID: StageID?
        if let targetActiveStageID = resolvedCheckpoint.activeStageID,
           stageCoordinator.stage(for: targetActiveStageID) != nil,
           stageCoordinator.activeStageID != targetActiveStageID {
            _ = try? await stageCoordinator.switchToStage(targetActiveStageID, reason: .continuity)
            switchedStageID = targetActiveStageID
        }

        var postSwitchActiveStageIDs = Set<StageID>()
        if let activeID = stageCoordinator.activeStageID {
            postSwitchActiveStageIDs.insert(activeID)
        }
        for mon in monitors {
            if let displayActiveID = stageCoordinator.activeStageID(forDisplayKey: mon.stableKey) {
                postSwitchActiveStageIDs.insert(displayActiveID)
            }
        }
        for stage in stageCoordinator.stages where stageCoordinator.isStageVisibleOnAnyDisplay(stage.id) {
            postSwitchActiveStageIDs.insert(stage.id)
        }

        var mutations: [WindowFrameMutation] = []
        var claimedLiveIDs = Set<WindowID>()
        var liveEntries: [(windowID: WindowID, pid: pid_t, frame: CGRect, displayKey: String?, targetStageID: StageID)] = []
        var inactiveEntries: [(windowID: WindowID, pid: pid_t, frame: CGRect, displayKey: String?, targetStageID: StageID)] = []

        for entry in frameTargetStageAndDisplay where postSwitchActiveStageIDs.contains(entry.targetStageID) {
            let recordTuple = (
                windowID: entry.windowID,
                pid: entry.pid,
                frame: entry.frame,
                displayKey: entry.displayKey,
                targetStageID: entry.targetStageID
            )
            if entry.isWritableLive && !stageCoordinator.isWindowStashedOrHidden(entry.windowID) {
                liveEntries.append(recordTuple)
                if claimedLiveIDs.insert(entry.windowID).inserted {
                    mutations.append(
                        WindowFrameMutation(
                            windowID: entry.windowID,
                            pid: entry.pid,
                            frame: entry.frame,
                            animated: false
                        )
                    )
                }
            } else {
                inactiveEntries.append(recordTuple)
            }
        }
        let hiddenLiveIDs = Set(liveWindows.filter { $0.isHiddenByApp || $0.isMinimized }.map(\.windowID))
        for entry in frameTargetStageAndDisplay where !postSwitchActiveStageIDs.contains(entry.targetStageID) {
            let recordTuple = (
                windowID: entry.windowID,
                pid: entry.pid,
                frame: entry.frame,
                displayKey: entry.displayKey,
                targetStageID: entry.targetStageID
            )
            let isStashed = !entry.isWritableLive
                || stageCoordinator.isWindowStashedOrHidden(entry.windowID)
                || hiddenLiveIDs.contains(entry.windowID)
            if !isStashed && claimedLiveIDs.insert(entry.windowID).inserted {
                liveEntries.append(recordTuple)
                mutations.append(
                    WindowFrameMutation(
                        windowID: entry.windowID,
                        pid: entry.pid,
                        frame: entry.frame,
                        animated: false
                    )
                )
            } else {
                inactiveEntries.append(recordTuple)
            }
        }

        var restoredCount = 0
        if !mutations.isEmpty {
            let results = try await frameApplier.applyBatchFrames(mutations)
            let succeededIDs = Set(results.filter(\.succeeded).map(\.windowID))
            restoredCount = succeededIDs.count

            for entry in liveEntries where succeededIDs.contains(entry.windowID) {
                let persistedFrame = PersistedRect(entry.frame)
                stageCoordinator.updateWindowFrameRecord(
                    entry.windowID,
                    inStageID: entry.targetStageID,
                    frame: persistedFrame,
                    displayKey: entry.displayKey
                )
                try? stageStore.updateWindowFrame(
                    windowID: entry.windowID,
                    inStageID: entry.targetStageID,
                    frame: persistedFrame,
                    displayKey: entry.displayKey
                )
            }
            transaction.recordAppliedMutations(mutations)
        }

        for entry in inactiveEntries {
            let persistedFrame = PersistedRect(entry.frame)
            stageCoordinator.updateWindowFrameRecord(
                entry.windowID,
                inStageID: entry.targetStageID,
                frame: persistedFrame,
                displayKey: entry.displayKey
            )
            try? stageStore.updateWindowFrame(
                windowID: entry.windowID,
                inStageID: entry.targetStageID,
                frame: persistedFrame,
                displayKey: entry.displayKey
            )
        }

        transaction.markCommitted()
        lastUndoTransaction = transaction

        let status: ContinuityRestoreStatus = (restoredCount > 0 || !inactiveEntries.isEmpty || switchedStageID != nil) ? .restored : .nothingToRestore
        let summary = ContinuityRestoreSummary(
            status: status,
            reason: reason,
            restoredWindowCount: restoredCount,
            reclaimedDisplayKeys: [],
            skippedExcludedWindowIDs: skippedExcluded,
            switchedToStageID: switchedStageID,
            undoTransactionID: transaction.id,
            completedAt: now()
        )
        lastRestoreSummary = summary
        return summary
    }

    public func handleTopologyChange(_ change: DisplayTopologyChange) async {
        var disconnectedMonitors: [MonitorSnapshot] = []
        var connectedMonitors: [MonitorSnapshot] = []
        var reconfiguredMonitors: [MonitorSnapshot] = []
        var seenDisconnectedKeys = Set<String>()

        for event in change.events {
            switch event {
            case let .disconnected(monitor):
                if seenDisconnectedKeys.insert(monitor.stableKey).inserted {
                    disconnectedMonitors.append(monitor)
                }
            case let .mirrored(displayID, _):
                if let priorMonitor = resolvePriorMonitorSnapshot(for: displayID, currentMonitors: change.monitors),
                   seenDisconnectedKeys.insert(priorMonitor.stableKey).inserted {
                    disconnectedMonitors.append(priorMonitor)
                }
            case let .connected(monitor), let .unmirrored(monitor):
                connectedMonitors.append(monitor)
            case let .reconfigured(monitor):
                if !monitor.isMirrored {
                    reconfiguredMonitors.append(monitor)
                }
            }
        }

        let remainingActiveMonitors = change.monitors.filter { !$0.isMirrored }
        let effectiveRemainingMonitors = remainingActiveMonitors.isEmpty ? change.monitors : remainingActiveMonitors

        if !disconnectedMonitors.isEmpty {
            await handleDisconnectedMonitors(disconnectedMonitors, remainingMonitors: effectiveRemainingMonitors)
        }

        if !connectedMonitors.isEmpty {
            await handleConnectedMonitors(connectedMonitors, allMonitors: change.monitors)
        }

        if !reconfiguredMonitors.isEmpty {
            await handleReconfiguredMonitors(reconfiguredMonitors, allMonitors: change.monitors)
        }

        if disconnectedMonitors.isEmpty && connectedMonitors.isEmpty && reconfiguredMonitors.isEmpty && !change.monitors.isEmpty {
            _ = try? captureCheckpoint(reason: .topologyChange)
        }

        for monitor in change.monitors where !monitor.isMirrored {
            lastKnownMonitorsByDisplayID[monitor.displayID] = monitor
        }

        syncKnownDisplayHistory(monitors: change.monitors)
        _ = evaluate7DayDisconnectedReminders()
    }

    // MARK: - Disconnected Display History & 7-Day Reminders (#23)

    public func syncKnownDisplayHistory(monitors: [MonitorSnapshot]? = nil) {
        guard let historyStore = knownDisplayHistoryStore else { return }
        let resolvedMonitors = monitors ?? topologyProvider.connectedMonitors()
        let currentNow = now()
        _ = try? historyStore.reconcileConnectedDisplays(resolvedMonitors, now: currentNow)
        let connectedKeys = Set(resolvedMonitors.map(\.stableKey))
        for entry in holdingStage.entries where !connectedKeys.contains(entry.missingDisplayKey) {
            if historyStore.record(forDisplayKey: entry.missingDisplayKey) == nil {
                let name = entry.displayTopology?.nickname
                    ?? entry.displayFingerprint.hardwareSerial
                    ?? entry.missingDisplayKey
                _ = try? historyStore.recordKnownDisconnectedDisplay(
                    displayKey: entry.missingDisplayKey,
                    displayName: name,
                    disconnectedAt: entry.heldAt,
                    now: currentNow
                )
            }
        }
    }

    @discardableResult
    public func evaluate7DayDisconnectedReminders(
        threshold: TimeInterval = KnownDisplayHistoryStore.sevenDayReminderThreshold
    ) -> [KnownDisplayRecord] {
        guard let historyStore = knownDisplayHistoryStore else {
            pending7DayDisconnectedReminders = []
            return []
        }
        let connectedKeys = Set(topologyProvider.connectedMonitors().map(\.stableKey))
        let stale = historyStore.staleDisconnectedDisplays(
            connectedDisplayKeys: connectedKeys,
            threshold: threshold,
            now: now()
        )
        pending7DayDisconnectedReminders = stale
        return stale
    }

    public func disconnectedKnownDisplays() -> [KnownDisplayRecord] {
        let connectedKeys = Set(topologyProvider.connectedMonitors().map(\.stableKey))
        var recordsByKey: [String: KnownDisplayRecord] = [:]
        if let historyStore = knownDisplayHistoryStore {
            for record in historyStore.disconnectedRecords(connectedDisplayKeys: connectedKeys) {
                recordsByKey[record.displayKey] = record
            }
        }
        for entry in holdingStage.entries where !connectedKeys.contains(entry.missingDisplayKey) {
            if recordsByKey[entry.missingDisplayKey] == nil {
                let name = entry.displayTopology?.nickname
                    ?? entry.displayFingerprint.hardwareSerial
                    ?? entry.missingDisplayKey
                recordsByKey[entry.missingDisplayKey] = KnownDisplayRecord(
                    displayKey: entry.missingDisplayKey,
                    displayName: name,
                    firstSeenAt: entry.heldAt,
                    lastSeenAt: entry.heldAt,
                    disconnectedAt: entry.heldAt,
                    reminded7DayAt: nil
                )
            }
        }
        let timestamp = now()
        for legacy in legacyDisconnectedDisplayProvider?() ?? [] {
            let key = legacy.displayKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !connectedKeys.contains(key), recordsByKey[key] == nil else {
                continue
            }
            let resolvedName: String
            if let name = legacy.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                resolvedName = name
            } else {
                resolvedName = key
            }
            recordsByKey[key] = KnownDisplayRecord(
                displayKey: key,
                displayName: resolvedName,
                firstSeenAt: timestamp,
                lastSeenAt: timestamp,
                disconnectedAt: nil,
                reminded7DayAt: nil
            )
        }
        return recordsByKey.values.sorted {
            let lhsDate = $0.disconnectedAt ?? $0.lastSeenAt
            let rhsDate = $1.disconnectedAt ?? $1.lastSeenAt
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            return $0.displayKey < $1.displayKey
        }
    }

    public func heldWindowCount(forDisplayKey displayKey: String) -> Int {
        holdingStage.entries
            .first { $0.missingDisplayKey == displayKey }?
            .activeHeldWindows.count ?? 0
    }

    public func forgetDisconnectedDisplay(displayKey: String) {
        _ = holdingStage.removeEntry(forDisplayKey: displayKey)
        heldEntries = holdingStage.entries
        pendingReclaimedEntries.removeAll { $0.missingDisplayKey == displayKey }
        try? knownDisplayHistoryStore?.forgetDisplay(displayKey: displayKey)
        pending7DayDisconnectedReminders.removeAll { $0.displayKey == displayKey }
        onForgetDisplayKeys?([displayKey])
        _ = try? captureCheckpoint(reason: .manual)
    }

    public func forgetAllDisconnectedDisplays() {
        let keys = disconnectedKnownDisplays().map(\.displayKey)
        guard !keys.isEmpty else { return }
        for key in keys {
            _ = holdingStage.removeEntry(forDisplayKey: key)
            pendingReclaimedEntries.removeAll { $0.missingDisplayKey == key }
        }
        heldEntries = holdingStage.entries
        try? knownDisplayHistoryStore?.forgetDisplays(keys)
        let keySet = Set(keys)
        pending7DayDisconnectedReminders.removeAll { keySet.contains($0.displayKey) }
        onForgetDisplayKeys?(keys)
        _ = try? captureCheckpoint(reason: .manual)
    }

    public func keepDisconnectedDisplayReminder(displayKeys: [String]) {
        guard !displayKeys.isEmpty else { return }
        try? knownDisplayHistoryStore?.markReminded(displayKeys: displayKeys, at: now())
        let dismissedSet = Set(displayKeys)
        pending7DayDisconnectedReminders.removeAll { dismissedSet.contains($0.displayKey) }
    }

    @discardableResult
    public func resumeDeferredRestoreIfReady() async throws -> ContinuityRestoreSummary? {
        guard !isRelayoutGated() else {
            return nil
        }

        if !pendingReclaimedEntries.isEmpty {
            let entriesToRestore = pendingReclaimedEntries
            pendingReclaimedEntries = []
            pendingDeferredRestoreReason = nil
            return try await applyReclaimedEntries(entriesToRestore, monitors: topologyProvider.connectedMonitors())
        }

        if !pendingDisconnectedRelocations.isEmpty {
            let pending = pendingDisconnectedRelocations
            pendingDisconnectedRelocations = []
            let monitors = topologyProvider.connectedMonitors().filter { !$0.isMirrored }
            let remaining = monitors.isEmpty ? topologyProvider.connectedMonitors() : monitors
            let relocatedCount = await applyDisconnectedRelocations(pending, remainingMonitors: remaining)
            if pendingDeferredRestoreReason == .topologyChange && pendingDeferredCheckpoint == nil {
                pendingDeferredRestoreReason = nil
                let summary = ContinuityRestoreSummary(
                    status: relocatedCount > 0 ? .restored : .nothingToRestore,
                    reason: .topologyChange,
                    restoredWindowCount: relocatedCount,
                    completedAt: now()
                )
                lastRestoreSummary = summary
                return summary
            }
        }

        if let reason = pendingDeferredRestoreReason {
            return try await restoreFromCheckpoint(pendingDeferredCheckpoint, reason: reason)
        }

        return nil
    }

    @discardableResult
    public func undoLastRestore() async throws -> WakeRestoreRollbackResult? {
        guard let transaction = lastUndoTransaction else { return nil }
        let result = try await transaction.rollback(
            using: frameApplier,
            stageCoordinator: stageCoordinator,
            stageStore: stageStore,
            holdingStage: holdingStage,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            sleepWakeGate: sleepWakeGate
        )
        if !result.deferredForRedLine4 {
            heldEntries = holdingStage.entries
            _ = try? captureCheckpoint(reason: .manual)
        }
        return result
    }

    // MARK: - Private Helpers

    private func handleSleepWakeTransition(_ transition: SleepWakeGateTransition) async {
        switch transition.event {
        case .willSleep, .screensDidSleep:
            if case .sleeping = transition.phase {
                _ = try? captureCheckpoint(reason: .preSleep)
            }
        case .didWake, .screensDidWake, .screenUnlocked, nil:
            if !transition.isRelayoutGated, case .awake = transition.phase {
                if pendingDeferredRestoreReason != nil || !pendingReclaimedEntries.isEmpty || !pendingDisconnectedRelocations.isEmpty {
                    _ = try? await resumeDeferredRestoreIfReady()
                } else if transition.didCompleteWakeSettle {
                    _ = try? await restoreFromCheckpoint(nil, reason: .preSleep)
                }
            }
        case .screenLocked:
            break
        }
        processedGateTransitionCount += 1
        let current = processedGateTransitionCount
        var ready: [CheckedContinuation<Void, Never>] = []
        gateCountWaiters.removeAll { waiter in
            if current >= waiter.target {
                ready.append(waiter.continuation)
                return true
            }
            return false
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    private func handleDisconnectedMonitors(
        _ disconnected: [MonitorSnapshot],
        remainingMonitors: [MonitorSnapshot]
    ) async {
        let liveWindows = windowTracker.windows
        let previousTopologies = lastCheckpoint?.connectedDisplays ?? []
        let timestamp = now()

        var windowsToRelocate: [(tracked: TrackedWindow, stageMode: DefaultWindowMode, sourceSafeArea: CGRect?)] = []
        var relocatedWindowIDs = Set<WindowID>()

        for monitor in disconnected {
            let key = monitor.stableKey
            pendingReclaimedEntries.removeAll { $0.missingDisplayKey == key }
            if pendingReclaimedEntries.isEmpty && pendingDeferredRestoreReason == .topologyChange {
                pendingDeferredRestoreReason = nil
            }
            let topoRecord = ContinuityTopologyResolver.findTopologyRecord(forKey: key, in: previousTopologies)
                ?? DisplayTopologyRecord(
                    fingerprint: monitor.fingerprint,
                    bounds: PersistedRect(monitor.frame),
                    safeArea: PersistedRect(ContinuityTopologyResolver.effectiveTargetSafeArea(for: monitor)),
                    isPrimary: monitor.isMain,
                    nickname: monitor.nickname
                )

            let remainingDisplayKeys = Set(remainingMonitors.map(\.stableKey))
            var remainingActiveStageIDs = Set<StageID>()
            if let globalActive = stageCoordinator.activeStageID {
                remainingActiveStageIDs.insert(globalActive)
            }
            for mon in remainingMonitors {
                if let dispActive = stageCoordinator.activeStageID(forDisplayKey: mon.stableKey) {
                    remainingActiveStageIDs.insert(dispActive)
                }
            }

            let activeDisplayStageID = stageCoordinator.activeStageID(forDisplayKey: key) ?? stageCoordinator.activeStageID
            var affectedStages: [StageSnapshotRecord] = []
            var inactiveHeldPairs: [(window: WindowIdentityRecord, stageID: StageID)] = []
            var activeHeldPairs: [(window: WindowIdentityRecord, stageID: StageID)] = []

            for stage in stageCoordinator.stages {
                var stageWindows: [WindowIdentityRecord] = []
                for wid in stage.windows {
                    let tracked = liveWindows.first(where: { $0.windowID == wid })
                    let existingRecord = stage.windowRecords[wid]
                    let isLiveAndOwnedOnRemainingDisplay: Bool = {
                        guard let tracked,
                              let trackedDisplayKey = tracked.displayStableKey,
                              remainingDisplayKeys.contains(trackedDisplayKey) else {
                            return false
                        }
                        return stageCoordinator.stages.contains { otherStage in
                            remainingActiveStageIDs.contains(otherStage.id)
                                && otherStage.windows.contains(wid)
                                && (otherStage.windowRecords[wid]?.displayKey == trackedDisplayKey
                                    || otherStage.primaryDisplayKey == trackedDisplayKey)
                        }
                    }()
                    let belongsToMissingDisplay: Bool
                    if isLiveAndOwnedOnRemainingDisplay {
                        belongsToMissingDisplay = false
                    } else if let tracked {
                        // Use strict non-fallback intersection so even if WindowTracker's concurrent
                        // topology refresh already reassigned an offscreen window's displayID to main,
                        // a frame still sitting inside the disconnected monitor's bounds is recognized.
                        let strictlyOnDisconnectedBounds = topologyProvider.monitorStrictlyIntersecting(tracked.frame) == nil
                            && monitor.frame.intersects(tracked.frame)
                        belongsToMissingDisplay = tracked.displayStableKey == key
                            || tracked.displayID == monitor.displayID
                            || existingRecord?.displayKey == key
                            || strictlyOnDisconnectedBounds
                            || (existingRecord == nil && stage.primaryDisplayKey == key)
                    } else {
                        belongsToMissingDisplay = existingRecord?.displayKey == key
                            || (existingRecord == nil && stage.primaryDisplayKey == key)
                    }

                    guard belongsToMissingDisplay else { continue }

                    let identityRecord: WindowIdentityRecord
                    if let tracked {
                        let windowShovedOffMissingDisplay: Bool = {
                            guard let existingRecord,
                                  existingRecord.displayKey == key,
                                  let prevFrame = existingRecord.lastKnownFrame?.cgRect else {
                                return false
                            }
                            return monitor.frame.intersects(prevFrame) && !monitor.frame.intersects(tracked.frame)
                        }()
                        if relocatedWindowIDs.insert(wid).inserted {
                            windowsToRelocate.append(
                                (tracked: tracked, stageMode: stage.mode, sourceSafeArea: topoRecord.safeArea.cgRect)
                            )
                        }
                        if windowShovedOffMissingDisplay, let existingRecord {
                            // WindowServer already pushed the window onto a remaining monitor during the
                            // hot-unplug debounce window; preserve its pre-disconnect external-display frame.
                            identityRecord = existingRecord
                        } else if existingRecord == nil || stage.id == activeDisplayStageID {
                            var captured = Stage.identityRecord(from: tracked)
                            if captured.displayKey != key {
                                captured.displayKey = key
                            }
                            identityRecord = captured
                        } else if let existingRecord {
                            identityRecord = existingRecord
                        } else {
                            continue
                        }
                    } else if let existingRecord {
                        identityRecord = existingRecord
                    } else {
                        continue
                    }

                    stageWindows.append(identityRecord)
                    if stage.id == activeDisplayStageID {
                        activeHeldPairs.append((window: identityRecord, stageID: stage.id))
                    } else {
                        inactiveHeldPairs.append((window: identityRecord, stageID: stage.id))
                    }
                }

                if stage.primaryDisplayKey == key || !stageWindows.isEmpty {
                    let snapshot = StageSnapshotRecord(
                        id: stage.id,
                        name: stage.name,
                        mode: stage.mode,
                        orderIndex: stage.orderIndex,
                        isPinned: stage.isPinned,
                        primaryDisplayKey: stage.primaryDisplayKey ?? key,
                        windowIDs: stageWindows.map(\.windowID),
                        windows: stageWindows,
                        focusedWindowID: stage.focusedWindowID,
                        zOrderWindowIDs: stage.zOrderWindowIDs.filter { wid in stageWindows.contains(where: { $0.windowID == wid }) },
                        nativeSpaceID: stage.nativeSpaceID,
                        updatedAt: timestamp
                    )
                    affectedStages.append(snapshot)
                }
            }

            let heldPairs = inactiveHeldPairs + activeHeldPairs
            if !affectedStages.isEmpty || !heldPairs.isEmpty {
                _ = holdingStage.holdDisplay(
                    topology: topoRecord,
                    stages: affectedStages,
                    windows: heldPairs,
                    at: timestamp
                )
            }
        }

        heldEntries = holdingStage.entries

        // Temporarily relocate live windows from disconnected monitors to a connected fallback monitor if not Red-Line-4 gated.
        if !windowsToRelocate.isEmpty && !remainingMonitors.isEmpty {
            if isRelayoutGated() {
                pendingDisconnectedRelocations = windowsToRelocate
                if pendingDeferredRestoreReason == nil {
                    pendingDeferredRestoreReason = .topologyChange
                }
            } else {
                _ = await applyDisconnectedRelocations(windowsToRelocate, remainingMonitors: remainingMonitors)
            }
        }

        _ = try? captureCheckpoint(reason: .topologyChange)
    }

    @discardableResult
    private func applyDisconnectedRelocations(
        _ items: [(tracked: TrackedWindow, stageMode: DefaultWindowMode, sourceSafeArea: CGRect?)],
        remainingMonitors: [MonitorSnapshot]
    ) async -> Int {
        guard let fallback = remainingMonitors.first(where: { !$0.isMirrored && $0.isMain })
            ?? remainingMonitors.first(where: { !$0.isMirrored })
            ?? remainingMonitors.first else {
            return 0
        }
        var mutations: [WindowFrameMutation] = []
        for item in items {
            guard isWindowEligibleForRelayout(
                item.tracked,
                stageMode: item.stageMode,
                displayKey: fallback.stableKey
            ) else {
                continue
            }
            let resolved = topologyResolver.resolveWindowFrame(
                originalFrame: item.tracked.frame,
                sourceSafeArea: item.sourceSafeArea,
                targetMonitor: fallback,
                confidence: .fallbackPrimary
            )
            mutations.append(
                WindowFrameMutation(
                    windowID: item.tracked.windowID,
                    pid: item.tracked.pid,
                    frame: resolved.frame,
                    animated: false
                )
            )
        }
        guard !mutations.isEmpty else { return 0 }
        let results = (try? await frameApplier.applyBatchFrames(mutations)) ?? []
        return results.filter(\.succeeded).count
    }

    private func resolvePriorMonitorSnapshot(
        for displayID: CGDirectDisplayID,
        currentMonitors: [MonitorSnapshot]
    ) -> MonitorSnapshot? {
        if let cached = lastKnownMonitorsByDisplayID[displayID], !cached.isMirrored {
            return cached
        }
        let currentMatch = currentMonitors.first(where: { $0.displayID == displayID })
        if let topo = lastCheckpoint?.connectedDisplays.first(where: {
            if let currentMatch {
                return $0.fingerprint.stableKey == currentMatch.stableKey
            }
            return false
        }) ?? lastCheckpoint?.connectedDisplays.first(where: { !$0.isPrimary }) {
            let bounds = topo.bounds.cgRect
            let safeArea = topo.safeArea.cgRect
            return MonitorSnapshot(
                displayID: displayID,
                fingerprint: topo.fingerprint,
                index: currentMatch?.index ?? 1,
                localizedName: currentMatch?.localizedName ?? topo.nickname ?? "Display \(displayID)",
                nickname: topo.nickname ?? currentMatch?.nickname,
                frame: bounds,
                visibleFrame: safeArea,
                safeAreaFrame: safeArea,
                appKitFrame: currentMatch?.appKitFrame ?? bounds,
                appKitVisibleFrame: currentMatch?.appKitVisibleFrame ?? safeArea,
                appKitSafeAreaFrame: currentMatch?.appKitSafeAreaFrame ?? safeArea,
                spacingRule: currentMatch?.spacingRule ?? .zero,
                backingScaleFactor: currentMatch?.backingScaleFactor ?? 1.0,
                isMain: topo.isPrimary,
                isBuiltIn: currentMatch?.isBuiltIn ?? false,
                mirroredMasterDisplayID: nil,
                isExcluded: currentMatch?.isExcluded ?? false,
                isPinned: currentMatch?.isPinned ?? false
            )
        }
        return currentMatch
    }

    private func handleReconfiguredMonitors(
        _ reconfigured: [MonitorSnapshot],
        allMonitors: [MonitorSnapshot]
    ) async {
        let liveWindows = windowTracker.windows
        let liveByID = Dictionary(uniqueKeysWithValues: liveWindows.map { ($0.windowID, $0) })
        let previousTopologies = lastCheckpoint?.connectedDisplays ?? []

        var activeStageIDs = Set<StageID>()
        if let activeID = stageCoordinator.activeStageID {
            activeStageIDs.insert(activeID)
        }
        for mon in allMonitors {
            if let dispActive = stageCoordinator.activeStageID(forDisplayKey: mon.stableKey) {
                activeStageIDs.insert(dispActive)
            }
        }

        var mutations: [WindowFrameMutation] = []
        var liveUpdates: [(windowID: WindowID, frame: CGRect, displayKey: String, stageID: StageID)] = []
        var inactiveUpdates: [(windowID: WindowID, frame: CGRect, displayKey: String, stageID: StageID)] = []
        var claimedLiveIDs = Set<WindowID>()
        var displaysToRetile: [String] = []

        for monitor in reconfigured {
            let previousSafeArea: CGRect? = {
                if let cached = lastKnownMonitorsByDisplayID[monitor.displayID] {
                    return ContinuityTopologyResolver.effectiveTargetSafeArea(for: cached)
                }
                return ContinuityTopologyResolver.findTopologyRecord(
                    forKey: monitor.stableKey,
                    in: previousTopologies
                )?.safeArea.cgRect
            }()
            let newSafeArea = ContinuityTopologyResolver.effectiveTargetSafeArea(for: monitor)

            let safeAreaChanged: Bool = {
                guard let previousSafeArea else { return true }
                return abs(previousSafeArea.origin.x - newSafeArea.origin.x) > 2.0
                    || abs(previousSafeArea.origin.y - newSafeArea.origin.y) > 2.0
                    || abs(previousSafeArea.width - newSafeArea.width) > 2.0
                    || abs(previousSafeArea.height - newSafeArea.height) > 2.0
            }()
            guard safeAreaChanged else { continue }
            displaysToRetile.append(monitor.stableKey)

            for stage in stageCoordinator.stages {
                let isStageActive = activeStageIDs.contains(stage.id)
                for wid in stage.windows {
                    let existingRecord = stage.windowRecords[wid]
                    let liveWindow = liveByID[wid]
                    let belongsToMonitor = existingRecord?.displayKey == monitor.stableKey
                        || liveWindow?.displayStableKey == monitor.stableKey
                        || (existingRecord == nil && stage.primaryDisplayKey == monitor.stableKey)
                    guard belongsToMonitor, let liveWindow else { continue }
                    guard isWindowEligibleForContinuityRecord(
                        liveWindow,
                        stageMode: stage.mode,
                        displayKey: monitor.stableKey
                    ) else { continue }

                    let sourceFrame = existingRecord?.lastKnownFrame?.cgRect ?? liveWindow.frame
                    let resolved = topologyResolver.resolveWindowFrame(
                        originalFrame: sourceFrame,
                        sourceSafeArea: previousSafeArea,
                        targetMonitor: monitor,
                        confidence: .exactStableKey
                    )

                    let isWritable = isStageActive && isWindowWritableForLiveRelayout(liveWindow)
                    if isWritable && !isRelayoutGated() && claimedLiveIDs.insert(wid).inserted {
                        mutations.append(
                            WindowFrameMutation(
                                windowID: wid,
                                pid: liveWindow.pid,
                                frame: resolved.frame,
                                animated: false
                            )
                        )
                        liveUpdates.append((wid, resolved.frame, monitor.stableKey, stage.id))
                    } else {
                        inactiveUpdates.append((wid, resolved.frame, monitor.stableKey, stage.id))
                    }
                }
            }
        }

        if !mutations.isEmpty {
            let results = (try? await frameApplier.applyBatchFrames(mutations)) ?? []
            let succeededIDs = Set(results.filter(\.succeeded).map(\.windowID))
            for update in liveUpdates where succeededIDs.contains(update.windowID) {
                let persisted = PersistedRect(update.frame)
                stageCoordinator.updateWindowFrameRecord(
                    update.windowID,
                    inStageID: update.stageID,
                    frame: persisted,
                    displayKey: update.displayKey
                )
                try? stageStore.updateWindowFrame(
                    windowID: update.windowID,
                    inStageID: update.stageID,
                    frame: persisted,
                    displayKey: update.displayKey
                )
            }
        }

        for update in inactiveUpdates {
            let persisted = PersistedRect(update.frame)
            stageCoordinator.updateWindowFrameRecord(
                update.windowID,
                inStageID: update.stageID,
                frame: persisted,
                displayKey: update.displayKey
            )
            try? stageStore.updateWindowFrame(
                windowID: update.windowID,
                inStageID: update.stageID,
                frame: persisted,
                displayKey: update.displayKey
            )
        }

        for displayKey in displaysToRetile where !isRelayoutGated() {
            await onDisplayReconfiguredRetile?(displayKey)
        }

        _ = try? captureCheckpoint(reason: .topologyChange)
    }

    private func handleConnectedMonitors(
        _ connected: [MonitorSnapshot],
        allMonitors: [MonitorSnapshot]
    ) async {
        var reclaimed: [DisplayHoldingEntry] = []
        for monitor in connected {
            reclaimed.append(contentsOf: holdingStage.reclaim(for: monitor, resolver: topologyResolver))
        }
        heldEntries = holdingStage.entries

        guard !reclaimed.isEmpty else {
            _ = try? captureCheckpoint(reason: .topologyChange)
            return
        }

        if isRelayoutGated() {
            pendingReclaimedEntries.append(contentsOf: reclaimed)
            pendingDeferredRestoreReason = .topologyChange
            lastRestoreSummary = ContinuityRestoreSummary(
                status: .deferred,
                reason: .topologyChange,
                restoredWindowCount: 0,
                completedAt: now()
            )
            return
        }

        _ = try? await applyReclaimedEntries(reclaimed, monitors: allMonitors)
    }

    private func applyReclaimedEntries(
        _ reclaimed: [DisplayHoldingEntry],
        monitors: [MonitorSnapshot]
    ) async throws -> ContinuityRestoreSummary {
        let liveWindows = windowTracker.windows
        let transaction = WakeRestoreUndoTransaction.capture(
            reason: .topologyChange,
            windows: liveWindows,
            stages: stageCoordinator.stages.map { $0.toSnapshotRecord() },
            activeStageID: stageCoordinator.activeStageID,
            holdingRecords: holdingStage.exportRecords() + reclaimed.map { $0.toPersistenceRecord() },
            topologies: ContinuityTopologyResolver.makeTopologyRecords(from: monitors),
            now: now()
        )

        var mutations: [WindowFrameMutation] = []
        var skippedExcluded: [WindowID] = []
        var reclaimedKeys: [String] = []
        var claimedIDs = Set<WindowID>()
        var postApplyUpdates: [(windowID: WindowID, frame: CGRect, displayKey: String, stageID: StageID)] = []
        var inactiveRecordUpdates: [(windowID: WindowID, frame: CGRect, displayKey: String, stageID: StageID)] = []
        var activeStageIDsOnConnectedDisplays = Set<StageID>()
        if let activeID = stageCoordinator.activeStageID {
            activeStageIDsOnConnectedDisplays.insert(activeID)
        }
        for mon in monitors {
            if let displayActiveID = stageCoordinator.activeStageID(forDisplayKey: mon.stableKey) {
                activeStageIDsOnConnectedDisplays.insert(displayActiveID)
            }
        }

        for entry in reclaimed {
            reclaimedKeys.append(entry.missingDisplayKey)
            let displayResolution = topologyResolver.resolveDisplay(
                forKey: entry.missingDisplayKey,
                fingerprint: entry.displayFingerprint,
                expectedBounds: entry.displayTopology?.bounds.cgRect,
                sourceTopology: entry.displayTopology,
                in: monitors,
                allowFallbackToPrimary: false
            )
            guard let targetMonitor = displayResolution.matchedMonitor else { continue }

            for heldWindow in entry.activeHeldWindows {
                guard let liveWindow = topologyResolver.matchLiveWindow(
                    for: heldWindow.record,
                    among: liveWindows,
                    alreadyMatched: claimedIDs
                ) else {
                    continue
                }
                let isOriginalStageActive = activeStageIDsOnConnectedDisplays.contains(heldWindow.originalStageID)
                let isOwnedByAnotherActiveStage = activeStageIDsOnConnectedDisplays.contains { activeID in
                    activeID != heldWindow.originalStageID
                        && stageCoordinator.stage(for: activeID)?.windows.contains(liveWindow.windowID) == true
                }
                if !isOriginalStageActive && isOwnedByAnotherActiveStage {
                    continue
                }
                claimedIDs.insert(liveWindow.windowID)

                let stageMode = stageCoordinator.stage(for: heldWindow.originalStageID)?.mode ?? .native
                if !isWindowEligibleForContinuityRecord(liveWindow, stageMode: stageMode, displayKey: targetMonitor.stableKey) {
                    skippedExcluded.append(liveWindow.windowID)
                    continue
                }

                let originalFrame = heldWindow.record.lastKnownFrame?.cgRect ?? liveWindow.frame
                let resolved = topologyResolver.resolveWindowFrame(
                    originalFrame: originalFrame,
                    sourceSafeArea: entry.displayTopology?.safeArea.cgRect,
                    targetMonitor: targetMonitor,
                    confidence: displayResolution.confidence
                )
                let isStashedInactive = !isWindowWritableForLiveRelayout(liveWindow)
                    || (!isOriginalStageActive && (
                        stageCoordinator.isWindowStashedOrHidden(liveWindow.windowID)
                            || liveWindow.isHiddenByApp
                            || liveWindow.isMinimized
                    ))
                if isStashedInactive {
                    inactiveRecordUpdates.append(
                        (
                            windowID: liveWindow.windowID,
                            frame: resolved.frame,
                            displayKey: targetMonitor.stableKey,
                            stageID: heldWindow.originalStageID
                        )
                    )
                    continue
                }
                mutations.append(
                    WindowFrameMutation(
                        windowID: liveWindow.windowID,
                        pid: liveWindow.pid,
                        frame: resolved.frame,
                        animated: false
                    )
                )
                postApplyUpdates.append(
                    (
                        windowID: liveWindow.windowID,
                        frame: resolved.frame,
                        displayKey: targetMonitor.stableKey,
                        stageID: heldWindow.originalStageID
                    )
                )
            }
        }

        var restoredCount = 0
        if !mutations.isEmpty {
            let results = try await frameApplier.applyBatchFrames(mutations)
            let succeededIDs = Set(results.filter(\.succeeded).map(\.windowID))
            restoredCount = succeededIDs.count

            for update in postApplyUpdates where succeededIDs.contains(update.windowID) {
                let persistedFrame = PersistedRect(update.frame)
                stageCoordinator.updateWindowFrameRecord(
                    update.windowID,
                    inStageID: update.stageID,
                    frame: persistedFrame,
                    displayKey: update.displayKey
                )
                try? stageStore.updateWindowFrame(
                    windowID: update.windowID,
                    inStageID: update.stageID,
                    frame: persistedFrame,
                    displayKey: update.displayKey
                )
                if let targetStage = stageCoordinator.stage(for: update.stageID),
                   !targetStage.windows.contains(update.windowID) {
                    let keepSharing = stageCoordinator.isWindowShownInAllStages(update.windowID)
                        || stageCoordinator.stagesContaining(windowID: update.windowID).count > 1
                    if keepSharing {
                        try? await stageCoordinator.shareWindow(
                            update.windowID,
                            toStageID: update.stageID,
                            atZIndex: nil
                        )
                    } else {
                        try? await stageCoordinator.moveWindow(
                            update.windowID,
                            toStageID: update.stageID,
                            atZIndex: nil
                        )
                    }
                }
            }
            transaction.recordAppliedMutations(
                mutations,
                reclaimedHoldingIDs: reclaimed.map(\.id)
            )
        } else if !inactiveRecordUpdates.isEmpty {
            transaction.recordAppliedMutations([], reclaimedHoldingIDs: reclaimed.map(\.id))
        }

        for update in inactiveRecordUpdates {
            let persistedFrame = PersistedRect(update.frame)
            stageCoordinator.updateWindowFrameRecord(
                update.windowID,
                inStageID: update.stageID,
                frame: persistedFrame,
                displayKey: update.displayKey
            )
            try? stageStore.updateWindowFrame(
                windowID: update.windowID,
                inStageID: update.stageID,
                frame: persistedFrame,
                displayKey: update.displayKey
            )
        }

        transaction.markCommitted()
        lastUndoTransaction = transaction
        heldEntries = holdingStage.entries
        _ = try? captureCheckpoint(reason: .topologyChange)

        let summary = ContinuityRestoreSummary(
            status: (restoredCount > 0 || !inactiveRecordUpdates.isEmpty) ? .restored : .nothingToRestore,
            reason: .topologyChange,
            restoredWindowCount: restoredCount,
            reclaimedDisplayKeys: reclaimedKeys,
            skippedExcludedWindowIDs: skippedExcluded,
            switchedToStageID: nil,
            undoTransactionID: transaction.id,
            completedAt: now()
        )
        lastRestoreSummary = summary
        return summary
    }

    private func isRelayoutGated() -> Bool {
        sleepWakeGate.isRelayoutGated
            || desktopExposure.isExposureActive
            || nativeSpaceCoordinator.shouldPauseRelayout(forDisplayIdentifier: nil)
    }

    /// Layout-rule eligibility check (excludes fullscreen & explicit WindowBehaviorRules `.exclude`,
    /// while intentionally allowing SIP-hidden (`isHiddenByApp`) and minimized background windows
    /// so their Stage/StageStore `displayKey` and projected `lastKnownFrame` stay updated).
    private func isWindowEligibleForContinuityRecord(
        _ tracked: TrackedWindow,
        stageMode: DefaultWindowMode,
        displayKey: String?
    ) -> Bool {
        if tracked.isFullscreen {
            return false
        }
        if nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID) {
            return false
        }
        let decision = eligibility.evaluate(
            WindowLayoutCandidate(trackedWindow: tracked),
            stageMode: stageMode,
            displayStableKey: displayKey
        )
        return decision.disposition != .exclude
    }

    /// Live AX frame writability check: minimized, app-hidden, or stashed windows must not receive
    /// live AX `setWindowFrame` writes and are instead routed to `inactiveEntries` / `inactiveRecordUpdates`.
    private func isWindowWritableForLiveRelayout(_ tracked: TrackedWindow) -> Bool {
        !tracked.isMinimized
            && !tracked.isHiddenByApp
            && !stageCoordinator.isWindowStashedOrHidden(tracked.windowID)
    }

    private func isWindowEligibleForRelayout(
        _ tracked: TrackedWindow,
        stageMode: DefaultWindowMode,
        displayKey: String?
    ) -> Bool {
        isWindowEligibleForContinuityRecord(tracked, stageMode: stageMode, displayKey: displayKey)
            && isWindowWritableForLiveRelayout(tracked)
    }

    private nonisolated static func subscribeTopology(
        provider: any DisplayTopologyProviding,
        resources: ContinuityResources,
        coordinator: WorkspaceContinuityCoordinator
    ) -> AnyCancellable {
        provider.topologyPublisher
            .dropFirst()
            .sink { [weak coordinator, resources] change in
                let task = Task { @MainActor [weak coordinator] in
                    guard !Task.isCancelled else { return }
                    await coordinator?.handleTopologyChange(change)
                }
                resources.setTopologyTask(task)
            }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: ContinuityResources,
        coordinator: WorkspaceContinuityCoordinator
    ) -> UUID {
        provider.addObserver { [weak coordinator, resources] isActive in
            guard !isActive else { return }
            let task = Task { @MainActor [weak coordinator] in
                guard !Task.isCancelled else { return }
                _ = try? await coordinator?.resumeDeferredRestoreIfReady()
            }
            resources.setExposureResumeTask(task)
        }
    }
}
