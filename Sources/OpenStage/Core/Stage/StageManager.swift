import AppKit
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Observation
import os

private struct StageCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct ExposureProviderBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private final class StageManagerResources: @unchecked Sendable {
    private struct State: Sendable {
        var trackerCancellable: StageCancellableBox?
        var exposureObserverToken: UUID?
        var exposureProvider: ExposureProviderBox?
        var exposureObserverTask: Task<Void, Never>?
        var exposureResumeTask: Task<Void, Never>?
        var trackerEventTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTrackerCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(StageCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> StageCancellableBox? in
            let prev = state.trackerCancellable
            state.trackerCancellable = wrapped
            return prev
        }
        old?.rawValue.cancel()
    }

    func setExposureSubscription(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let wrappedProvider = provider.map(ExposureProviderBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, ExposureProviderBox?) in
            let prev = (state.exposureObserverToken, state.exposureProvider)
            state.exposureObserverToken = token
            state.exposureProvider = wrappedProvider
            return prev
        }
        if let oldToken = old.0 {
            old.1?.provider.removeObserver(oldToken)
        }
    }

    func setExposureObserverTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureObserverTask
            state.exposureObserverTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureObserverTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureObserverTask }
    }

    func setExposureResumeTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureResumeTask
            state.exposureResumeTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureResumeTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureResumeTask }
    }

    func setTrackerEventTask(_ task: Task<Void, Never>?) {
        lock.withLock { state in
            state.trackerEventTask = task
        }
    }

    func currentTrackerEventTask() -> Task<Void, Never>? {
        lock.withLock { $0.trackerEventTask }
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let current = state
            state = State()
            return current
        }
        snapshot.trackerCancellable?.rawValue.cancel()
        snapshot.exposureObserverTask?.cancel()
        snapshot.exposureResumeTask?.cancel()
        snapshot.trackerEventTask?.cancel()
        if let token = snapshot.exposureObserverToken {
            snapshot.exposureProvider?.provider.removeObserver(token)
        }
    }
}

/// Coordinates Stage lifecycle, serialized stage switching (`StageSwitchRequestArbiter`),
/// Red Line 3 SkyLight stashing + compositor freeze + crash recovery, Red Line 4 desktop
/// exposure / native fullscreen gating, focus/Z-order restoration, and `StageStore` sync.
@MainActor
@Observable
public final class StageManager {
    public private(set) var stages: [Stage] = []
    public private(set) var activeStageID: StageID?
    public private(set) var previousStageID: StageID?
    public private(set) var activeStageIDByDisplay: [String: StageID] = [:]
    public private(set) var previousStageIDByDisplay: [String: StageID] = [:]
    public private(set) var isSwitching: Bool = false
    public private(set) var pendingDeferredStageID: StageID?
    public private(set) var lastDegradationMode: StashMethod?
    public private(set) var lastDegradationReason: StashDegradationReason?
    public private(set) var isBootstrapped: Bool = false
    public private(set) var lastSwitchCompletedUptime: TimeInterval = 0
    /// Window IDs toggled as "Show in All Stages" so newly created Stages auto-include them (#22).
    public private(set) var showInAllStagesWindowIDs: Set<WindowID> = []
    /// PIDs detected repeatedly hiding themselves shortly after OpenStage unhides them (#7).
    public private(set) var selfHidingSuppressedPIDs: Set<pid_t> = []
    /// When `true`, newly created windows routed to an inactive Stage trigger an automatic switch to that Stage.
    public var followOnRuleRoute: Bool = false
    @ObservationIgnored
    public var isPIDHiddenByOpenStageOverride: ((pid_t) -> Bool)?
    /// Optional predicate consulted during Stage switch to decide whether a Stage's `lastKnownFrame` should be applied on switch-in (defaults to `stage.mode == .native`).
    @ObservationIgnored
    public var shouldRestoreFrameOnSwitch: ((Stage, WindowID) -> Bool)?

    @ObservationIgnored
    private var lastOpenStageUnhideUptimeByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    private var consecutiveSelfHideCountByPID: [pid_t: Int] = [:]

    @ObservationIgnored
    public let stageStore: any StageStoring
    @ObservationIgnored
    public let windowStash: any WindowSpaceStashing
    @ObservationIgnored
    public let spaceBridge: WindowSpaceBridge
    @ObservationIgnored
    public let nativeSpaceCoordinator: any NativeSpaceCoordinating
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let windowAccessibility: any WindowFrameApplying
    @ObservationIgnored
    public let policy: any StageWindowPolicyProviding
    @ObservationIgnored
    private let stashJournal: WindowStashJournal?
    @ObservationIgnored
    private let arbiter = StageSwitchRequestArbiter()
    @ObservationIgnored
    private let now: @Sendable () -> Date
    @ObservationIgnored
    private let resources = StageManagerResources()
    @ObservationIgnored
    private var stagesNeedingDeferredRestore: Set<StageID> = []
    @ObservationIgnored
    private var deferredRestoreDisplaysByStage: [StageID: Set<String>] = [:]
    @ObservationIgnored
    private var fullscreenDetachedOriginStageByWindowID: [WindowID: (stageIDs: [StageID], showInAllStages: Bool)] = [:]
    @ObservationIgnored
    private var appRoutingBypassByBundleID: [String: (stageID: StageID, expiresAt: Date)] = [:]
    @ObservationIgnored
    private var activeSwitchCount: Int = 0
    @ObservationIgnored
    private let eventsSubject = PassthroughSubject<StageManagerEvent, Never>()
    @ObservationIgnored
    private let switchSubject = PassthroughSubject<StageSwitchSummary, Never>()

    public var eventsPublisher: AnyPublisher<StageManagerEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    public var switchPublisher: AnyPublisher<StageSwitchSummary, Never> {
        switchSubject.eraseToAnyPublisher()
    }

    public var activeStage: Stage? {
        guard let activeStageID else { return nil }
        return stages.first { $0.id == activeStageID }
    }

    public func activeStageID(forDisplayKey displayKey: String) -> StageID? {
        activeStageIDByDisplay[displayKey] ?? activeStageID
    }

    public func activeStage(forDisplayKey displayKey: String) -> Stage? {
        guard let id = activeStageID(forDisplayKey: displayKey) else { return nil }
        return stage(for: id)
    }

    public func isStageVisibleOnAnyDisplay(_ stageID: StageID) -> Bool {
        if activeStageID == stageID {
            return true
        }
        let activeKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        if activeKeys.isEmpty {
            return activeStageIDByDisplay.values.contains(stageID)
        }
        return activeStageIDByDisplay.contains { key, sid in
            activeKeys.contains(key) && sid == stageID
        }
    }

    public func isWindowStashedOrHidden(_ windowID: WindowID) -> Bool {
        if windowTracker.window(for: windowID)?.isHiddenByApp == true {
            return true
        }
        if let entries = try? stashJournal?.pendingRescueEntries(),
           entries.contains(where: { $0.windowID == windowID && $0.stashMethod != .privateSpace }) {
            return true
        }
        let concreteStash = windowStash as? WindowSpaceStash
        if let liveVisibilityController = concreteStash?.visibilityContextUpdater as? LiveWindowVisibilityController,
           liveVisibilityController.isWindowHiddenParkedOrMinimized(windowID) {
            return true
        }
        if let tracked = windowTracker.window(for: windowID),
           let parker = concreteStash?.frameParker as? LiveWindowFrameParker {
            let bounds = topologyProvider.connectedMonitors().map(\.frame)
            if !bounds.isEmpty && parker.isFrameCornerParked(tracked.frame, in: bounds) {
                return true
            }
        }
        return false
    }

    public func isWindowCurrentlyVisibleInStage(_ windowID: WindowID, stageID: StageID) -> Bool {
        guard let targetStage = stage(for: stageID), targetStage.windows.contains(windowID) else {
            return false
        }
        let tracked = windowTracker.window(for: windowID)
        let record = targetStage.windowRecords[windowID]
        if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: targetStage) {
            return activeStageID(forDisplayKey: displayKey) == stageID
        }
        return isStageVisibleOnAnyDisplay(stageID)
    }

    public func recommendedWindowFocusSwitchScope(
        forWindowID windowID: WindowID,
        inStageID stageID: StageID
    ) -> StageSwitchScope {
        let nonPinnedMonitors = activeNonMirroredMonitors().filter { !$0.isPinned }
        guard nonPinnedMonitors.count > 1 else {
            return .global
        }
        let activeStageSet = Set(nonPinnedMonitors.compactMap { activeStageID(forDisplayKey: $0.stableKey) })
        guard activeStageSet.count > 1,
              let targetStage = stage(for: stageID) else {
            return .global
        }
        let tracked = windowTracker.window(for: windowID)
        let record = targetStage.windowRecords[windowID]
        if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: targetStage),
           nonPinnedMonitors.contains(where: { $0.stableKey == displayKey }) {
            return .display(displayKey)
        }
        return .global
    }

    public init(
        stageStore: any StageStoring,
        windowStash: any WindowSpaceStashing,
        spaceBridge: WindowSpaceBridge,
        nativeSpaceCoordinator: any NativeSpaceCoordinating,
        desktopExposure: any DesktopExposureProviding,
        topologyProvider: any DisplayTopologyProviding,
        windowTracker: any WindowTrackingProviding,
        windowAccessibility: any WindowFrameApplying,
        policy: any StageWindowPolicyProviding = DefaultStageWindowPolicy(),
        stashJournal: WindowStashJournal? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.stageStore = stageStore
        self.windowStash = windowStash
        self.spaceBridge = spaceBridge
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.desktopExposure = desktopExposure
        self.topologyProvider = topologyProvider
        self.windowTracker = windowTracker
        self.windowAccessibility = windowAccessibility
        self.policy = policy
        self.stashJournal = stashJournal ?? (windowStash as? WindowSpaceStash)?.journal
        self.now = now
    }

    deinit {
        resources.cleanup()
    }

    // MARK: - Bootstrap & Shutdown

    /// Restores active Stage mappings per display (and optional global fallback) during launch recovery.
    public func restoreActiveStagesByDisplay(
        _ displayMap: [String: StageID],
        fallbackGlobalActiveID: StageID?
    ) {
        let validIDs = Set(stages.map(\.id))
        for (displayKey, stageID) in displayMap where validIDs.contains(stageID) {
            activeStageIDByDisplay[displayKey] = stageID
        }
        if let fallbackGlobalActiveID, validIDs.contains(fallbackGlobalActiveID) {
            activeStageID = fallbackGlobalActiveID
            try? stageStore.setActiveStage(id: fallbackGlobalActiveID, previousID: previousStageID)
        }
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func bootstrap() async throws {
        let loadResult = try stageStore.load()
        var loadedStages = loadResult.materializedSnapshot.stages
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(Stage.init(from:))

        if loadedStages.isEmpty {
            let defaultRecord = try stageStore.createStage(
                id: StageID(),
                name: "Stage 1",
                mode: .native,
                primaryDisplayKey: primaryDisplayStableKey(),
                isPinned: false
            )
            try stageStore.setActiveStage(id: defaultRecord.id, previousID: nil)
            loadedStages = [Stage(from: defaultRecord)]
            activeStageID = defaultRecord.id
            previousStageID = nil
        } else {
            let candidateActive = loadResult.materializedSnapshot.activeStageID
            let resolvedActive: StageID
            if let candidateActive, loadedStages.contains(where: { $0.id == candidateActive }) {
                resolvedActive = candidateActive
            } else {
                resolvedActive = loadedStages[0].id
                try stageStore.setActiveStage(id: resolvedActive, previousID: nil)
            }
            activeStageID = resolvedActive

            if let prev = loadResult.materializedSnapshot.previousStageID,
               prev != resolvedActive,
               loadedStages.contains(where: { $0.id == prev }) {
                previousStageID = prev
            } else {
                previousStageID = nil
            }
        }

        stages = loadedStages
        showInAllStagesWindowIDs = Set(loadResult.materializedSnapshot.showInAllStagesWindowIDs)
        if let activeID = activeStageID {
            for monitor in activeNonMirroredMonitors() {
                activeStageIDByDisplay[monitor.stableKey] = activeID
            }
        }
        lastDegradationMode = windowStash.activeDegradationMode
        lastDegradationReason = windowStash.lastDegradationReason

        installSubscriptions()
        seedInactiveStashedVisibilityEntries()
        try recoverPendingStashedWindowsForActiveStage()
        try reconcileTrackedWindows(windowTracker.windows, focusedWindowID: windowTracker.focusedWindowID)

        isBootstrapped = true
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func shutdownCleanly() {
        resources.cleanup()
        if let concreteStash = windowStash as? WindowSpaceStash {
            concreteStash.shutdownCleanly()
        } else {
            let targetSpace = spaceBridge.activeUserSpaceID(
                forDisplayUUID: resolveDisplayUUID(for: nil, fallbackDisplayKey: activeStage?.primaryDisplayKey)
            )
            _ = try? windowStash.restoreAllStashedWindows(fallbackTargetSpaceID: targetSpace)
        }
    }

    /// Stops subscriptions cleanly without restoring stashed windows (used for `.keepCurrentLayout` quit behavior).
    public func suspendWithoutRestoring() {
        resources.cleanup()
        if let concreteStash = windowStash as? WindowSpaceStash {
            concreteStash.suspendWithoutRestoring()
        }
    }

    /// Reassigns `tracked` explicitly into `targetStageID`, removing it from any other Stage first.
    public func reassignWindow(_ tracked: TrackedWindow, toStageID targetStageID: StageID) throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        let timestamp = now()
        let record = Stage.identityRecord(from: tracked)
        for idx in stages.indices where idx != targetIdx && stages[idx].windows.contains(tracked.windowID) {
            if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: stages[idx].id)
                try stageStore.updateFocusAndZOrder(
                    stageID: stages[idx].id,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
            }
        }
        stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
        try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: nil)
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Re-stashes live windows belonging to inactive Stages after launch/relaunch so they do not
    /// remain stacked on the desktop alongside the active Stage.
    @discardableResult
    public func enforceInactiveStageIsolationAfterLaunch() -> Int {
        guard isBootstrapped, !stages.isEmpty else { return 0 }

        var activeIDs = Set<StageID>()
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        for displayStageID in activeStageIDByDisplay.values {
            activeIDs.insert(displayStageID)
        }

        let connectedMonitors = topologyProvider.connectedMonitors()
        let alreadyStashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
        let activeVisibleSet = activeVisibleWindowIDsAcrossDisplays()

        var inactiveStashRequests: [StashWindowRequest] = []
        for stage in stages {
            for wid in stage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: stage)
                if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: connectedMonitors) {
                    continue
                }

                let resolvedDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage)
                let activeOnWindowDisplay = resolvedDisplayKey.flatMap { activeStageIDByDisplay[$0] } ?? activeStageID
                guard stage.id != activeOnWindowDisplay else {
                    continue
                }
                guard !activeVisibleSet.contains(wid),
                      !alreadyStashedIDs.contains(wid),
                      let tracked,
                      !policy.isWindowSharedAcrossStages(tracked),
                      isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                    continue
                }
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: resolvedDisplayKey ?? stage.primaryDisplayKey
                )
                inactiveStashRequests.append(
                    StashWindowRequest(
                        windowID: wid,
                        pid: identity.pid,
                        bundleIdentifier: identity.bundleIdentifier,
                        stageID: stage.id,
                        displayUUID: displayUUID,
                        originalFrame: PersistedRect(tracked.frame)
                    )
                )
            }
        }

        guard !inactiveStashRequests.isEmpty else { return 0 }
        syncVisibilityContext(incomingWindowIDs: activeVisibleSet)
        do {
            let result = try windowStash.stashWindows(inactiveStashRequests)
            lastDegradationMode = result.methodUsed
            lastDegradationReason = result.degradationReason
            return result.records.count
        } catch {
            OpenStageLog.stage.error("Failed to re-stash inactive Stage windows after launch: \(error.localizedDescription)")
            return 0
        }
    }

    // MARK: - Stage Queries & Switching

    public func stage(for id: StageID) -> Stage? {
        stages.first { $0.id == id }
    }

    public func stagesContaining(windowID: WindowID) -> [Stage] {
        stages.filter { $0.windows.contains(windowID) }
    }

    public func updateWindowFrameRecord(
        _ windowID: WindowID,
        inStageID stageID: StageID,
        frame: PersistedRect,
        displayKey: String? = nil
    ) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }),
              var record = stages[idx].windowRecords[windowID] else {
            return
        }
        record.lastKnownFrame = frame
        if let displayKey {
            record.displayKey = displayKey
        }
        stages[idx].windowRecords[windowID] = record
        try? stageStore.updateWindowFrame(
            windowID: windowID,
            inStageID: stageID,
            frame: frame,
            displayKey: record.displayKey
        )
        if !isStageVisibleOnAnyDisplay(stageID) {
            let displayUUID = resolveDisplayUUID(for: nil, fallbackDisplayKey: record.displayKey ?? stages[idx].primaryDisplayKey)
            try? stashJournal?.updateOriginalFrameIfStashed(
                windowID: windowID,
                stageID: stageID,
                originalFrame: frame,
                displayUUID: displayUUID
            )
        }
    }

    public func recordFocusedWindow(
        _ windowID: WindowID,
        inStageID stageID: StageID,
        displayKey: String?
    ) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }),
              stages[idx].windows.contains(windowID) else {
            return
        }
        if let displayKey, !displayKey.isEmpty {
            for (existingKey, existingFocusedID) in stages[idx].focusedWindowByDisplay
            where existingFocusedID == windowID && existingKey != displayKey {
                stages[idx].focusedWindowByDisplay.removeValue(forKey: existingKey)
            }
        }
        stages[idx].recordFocus(windowID, displayKey: displayKey, timestamp: now())
        try? stageStore.updateFocusAndZOrder(
            stageID: stageID,
            focusedWindowID: stages[idx].focusedWindowID,
            zOrderWindowIDs: stages[idx].zOrderWindowIDs
        )
    }

    public func isWindowShownInAllStages(_ windowID: WindowID) -> Bool {
        showInAllStagesWindowIDs.contains(windowID)
    }

    public func stageSharingIneligibility(for windowID: WindowID) -> WindowStageSharingIneligibility? {
        let tracked = windowTracker.window(for: windowID)
        let cached = stagesContaining(windowID: windowID).first?.windowRecords[windowID]
        guard tracked != nil || cached != nil else {
            return .unsupportedWindow
        }
        if tracked?.isFullscreen == true || cached?.isNativeFullScreen == true || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID) {
            return .unsupportedWindow
        }
        let bundleID = tracked?.bundleIdentifier ?? cached?.bundleIdentifier
        if policy.isStageExcluded(bundleIdentifier: bundleID) {
            return .stageExcludedApp
        }
        let monitors = topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = monitors.first(where: { $0.displayID == displayID }),
           matched.isPinned {
            return .pinnedDisplay
        }
        if let displayKey = tracked?.displayStableKey ?? cached?.displayKey,
           let matched = monitors.first(where: { $0.stableKey == displayKey }),
           matched.isPinned {
            return .pinnedDisplay
        }
        return nil
    }

    public func stageContaining(windowID: WindowID) -> Stage? {
        if let tracked = windowTracker.window(for: windowID),
           let displayKey = tracked.displayStableKey,
           let displayActiveID = activeStageIDByDisplay[displayKey],
           let stage = stage(for: displayActiveID),
           stage.windows.contains(windowID) {
            return stage
        }
        if let active = activeStage, active.windows.contains(windowID) {
            return active
        }
        return stages.first { $0.windows.contains(windowID) }
    }

    @discardableResult
    public func switchToStage(
        _ targetID: StageID,
        reason: StageSwitchReason = .userAction
    ) async throws -> StageSwitchResult {
        try await switchToStage(targetID, scope: .global, reason: reason)
    }

    @discardableResult
    public func switchToStage(
        _ targetID: StageID,
        scope: StageSwitchScope,
        reason: StageSwitchReason = .userAction
    ) async throws -> StageSwitchResult {
        guard stages.contains(where: { $0.id == targetID }) else {
            throw StageManagerError.stageNotFound(targetID)
        }

        let request = StageSwitchRequest(
            targetStageID: targetID,
            scope: scope,
            reason: reason,
            requestedAt: now()
        )

        return try await arbiter.submit(request) { [weak self] queuedRequest in
            guard let self else { return .cancelled }
            return try await self.executeSerializedSwitch(queuedRequest)
        }
    }

    @discardableResult
    public func switchToNextStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard !stages.isEmpty else {
            throw StageManagerError.stageNotFound(StageID())
        }
        guard let currentID = activeStageID,
              let idx = stages.firstIndex(where: { $0.id == currentID }) else {
            return try await switchToStage(stages[0].id, reason: reason)
        }
        let nextIndex = (idx + 1) % stages.count
        return try await switchToStage(stages[nextIndex].id, reason: reason)
    }

    @discardableResult
    public func switchToPreviousStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard !stages.isEmpty else {
            throw StageManagerError.stageNotFound(StageID())
        }
        guard let currentID = activeStageID,
              let idx = stages.firstIndex(where: { $0.id == currentID }) else {
            return try await switchToStage(stages[0].id, reason: reason)
        }
        let prevIndex = (idx - 1 + stages.count) % stages.count
        return try await switchToStage(stages[prevIndex].id, reason: reason)
    }

    @discardableResult
    public func switchToLastStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        if let previousStageID, stages.contains(where: { $0.id == previousStageID }) {
            return try await switchToStage(previousStageID, reason: reason)
        }
        if let current = activeStageID {
            return .alreadyActive(current)
        }
        guard let first = stages.first else {
            throw StageManagerError.stageNotFound(StageID())
        }
        return try await switchToStage(first.id, reason: reason)
    }

    @discardableResult
    public func switchToStage(atIndex index: Int, reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard stages.indices.contains(index) else {
            throw StageManagerError.stageNotFound(StageID())
        }
        return try await switchToStage(stages[index].id, reason: reason)
    }

    public func waitForPendingExposureResume() async {
        await resources.currentExposureObserverTask()?.value
        await resources.currentExposureResumeTask()?.value
    }

    public func waitForPendingTrackerEvents() async {
        await resources.currentTrackerEventTask()?.value
    }

    internal func hasPendingSwitch(for scope: StageSwitchScope = .global) async -> Bool {
        await arbiter.hasPendingRequest(for: scope)
    }

    // MARK: - Stage CRUD

    @discardableResult
    public func createStage(
        name: String,
        mode: DefaultWindowMode = .native,
        primaryDisplayKey: String? = nil,
        isPinned: Bool = false,
        switchToNewStage: Bool = false
    ) async throws -> Stage {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageManagerError.invalidStageName
        }

        let resolvedDisplayKey = primaryDisplayKey ?? primaryDisplayStableKey()
        let record = try stageStore.createStage(
            id: StageID(),
            name: trimmed,
            mode: mode,
            primaryDisplayKey: resolvedDisplayKey,
            isPinned: isPinned
        )
        var created = Stage(from: record)
        let timestamp = now()
        for wid in showInAllStagesWindowIDs where !created.windows.contains(wid) {
            let tracked = windowTracker.window(for: wid)
            let existingRecord = stageContaining(windowID: wid)?.windowRecords[wid]
            let sharedRecord = buildIdentityRecord(windowID: wid, tracked: tracked, cached: existingRecord, stage: created)
            created.upsertWindow(wid, record: sharedRecord, timestamp: timestamp)
            try? stageStore.shareWindow(sharedRecord, toStageID: created.id, zIndex: nil)
        }
        stages.append(created)

        if activeStageID == nil {
            activeStageID = created.id
            for monitor in activeNonMirroredMonitors() {
                activeStageIDByDisplay[monitor.stableKey] = created.id
            }
            try stageStore.setActiveStage(id: created.id, previousID: nil)
        }

        eventsSubject.send(.stagesUpdated(stages))

        if switchToNewStage && activeStageID != created.id {
            _ = try await switchToStage(created.id, reason: .userAction)
        }

        return stage(for: created.id) ?? created
    }

    public func renameStage(id: StageID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageManagerError.invalidStageName
        }
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }

        try stageStore.renameStage(id: id, name: trimmed)
        stages[idx].name = trimmed
        stages[idx].updatedAt = now()
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func setStageMode(id: StageID, mode: DefaultWindowMode) throws {
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }

        try stageStore.setStageMode(id: id, mode: mode)
        stages[idx].mode = mode
        stages[idx].updatedAt = now()
        eventsSubject.send(.stageModeChanged(stageID: id, mode: mode))
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func reorderStages(_ orderedIDs: [StageID]) throws {
        let existingIDs = stages.map(\.id)
        guard orderedIDs.count == existingIDs.count,
              Set(orderedIDs) == Set(existingIDs) else {
            throw StageStoreError.invalidStageOrder
        }

        try stageStore.reorderStages(orderedIDs)
        var byID = Dictionary(uniqueKeysWithValues: stages.map { ($0.id, $0) })
        var reordered: [Stage] = []
        reordered.reserveCapacity(orderedIDs.count)
        for (index, id) in orderedIDs.enumerated() {
            if var item = byID.removeValue(forKey: id) {
                item.orderIndex = index
                reordered.append(item)
            }
        }
        stages = reordered
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func deleteStage(id: StageID, moveWindowsTo destinationStageID: StageID? = nil) async throws {
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }
        guard stages.count > 1 else {
            throw StageManagerError.cannotDeleteLastStage
        }

        let resolvedDestinationID: StageID
        if let destinationStageID {
            guard destinationStageID != id,
                  stages.contains(where: { $0.id == destinationStageID }) else {
                throw StageManagerError.invalidDestinationStage(destinationStageID)
            }
            resolvedDestinationID = destinationStageID
        } else {
            resolvedDestinationID = stages.first(where: { $0.id != id })!.id
        }

        let orderedWindowsToMove = stages[idx].restorationZOrderBackToFront(forActiveDisplayKey: nil).ordered
        let sourceFocusedID = stages[idx].focusedWindowID
        let deletingGlobalActiveStage = (activeStageID == id)
        let activeMonitorKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        let allDisplayKeysShowingDeleted = activeStageIDByDisplay
            .filter { $0.value == id }
            .map(\.key)
            .sorted()
        let affectedDisplayKeys = allDisplayKeysShowingDeleted.filter {
            activeMonitorKeys.isEmpty || activeMonitorKeys.contains($0)
        }
        let isVisibleOnAnyDisplay = deletingGlobalActiveStage || !affectedDisplayKeys.isEmpty
        let hasOtherDisplayWithDistinctStage = activeStageIDByDisplay.contains { key, sid in
            (activeMonitorKeys.isEmpty || activeMonitorKeys.contains(key))
                && sid != id
                && sid != resolvedDestinationID
        }

        let deleteTimestamp = now()
        var removedSharedWindowIDs: [WindowID] = []
        for wid in orderedWindowsToMove {
            let otherContainingCount = stages.filter { $0.id != id && $0.windows.contains(wid) }.count
            if otherContainingCount > 0 {
                if stages[idx].removeWindow(wid, timestamp: deleteTimestamp) {
                    removedSharedWindowIDs.append(wid)
                    try stageStore.removeWindow(windowID: wid, fromStageID: id)
                    try stageStore.updateFocusAndZOrder(
                        stageID: id,
                        focusedWindowID: stages[idx].focusedWindowID,
                        zOrderWindowIDs: stages[idx].zOrderWindowIDs
                    )
                }
            } else {
                try await moveWindow(
                    wid,
                    toStageID: resolvedDestinationID,
                    atZIndex: nil,
                    performVisibilityTransition: !isVisibleOnAnyDisplay
                )
            }
        }

        if isVisibleOnAnyDisplay,
           let destIdx = stages.firstIndex(where: { $0.id == resolvedDestinationID }),
           stages[destIdx].focusedWindowID == nil,
           let sourceFocusedID,
           stages[destIdx].windows.contains(sourceFocusedID) {
            let focusDisplayKey = stages[destIdx].windowRecords[sourceFocusedID]?.displayKey
                ?? primaryDisplayStableKey()
            stages[destIdx].recordFocus(sourceFocusedID, displayKey: focusDisplayKey, timestamp: now())
            try stageStore.updateFocusAndZOrder(
                stageID: resolvedDestinationID,
                focusedWindowID: stages[destIdx].focusedWindowID,
                zOrderWindowIDs: stages[destIdx].zOrderWindowIDs
            )
        }

        if deletingGlobalActiveStage {
            // Adopt destination as active and mark it for deferred restore BEFORE deleting `id`
            // or suspending on `switchToStage`, so any superseding switch sees `resolvedDestinationID`
            // as the true outgoing owner of the transferred visible windows.
            try stageStore.setActiveStage(id: resolvedDestinationID, previousID: nil)
        }

        try stageStore.deleteStage(id: id)

        let shouldUseGlobalRestoreSwitch = deletingGlobalActiveStage && !hasOtherDisplayWithDistinctStage
        if deletingGlobalActiveStage {
            activeStageID = resolvedDestinationID
            previousStageID = nil
        }
        if shouldUseGlobalRestoreSwitch {
            stagesNeedingDeferredRestore.insert(resolvedDestinationID)
        } else if !affectedDisplayKeys.isEmpty {
            deferredRestoreDisplaysByStage[resolvedDestinationID, default: []].formUnion(affectedDisplayKeys)
        }

        stages.removeAll { $0.id == id }
        for index in stages.indices {
            stages[index].orderIndex = index
        }
        if previousStageID == id {
            previousStageID = nil
        }
        for displayKey in allDisplayKeysShowingDeleted {
            activeStageIDByDisplay[displayKey] = resolvedDestinationID
        }
        for (displayKey, sid) in previousStageIDByDisplay where sid == id {
            previousStageIDByDisplay.removeValue(forKey: displayKey)
        }
        if pendingDeferredStageID == id {
            pendingDeferredStageID = nil
        }
        stagesNeedingDeferredRestore.remove(id)
        deferredRestoreDisplaysByStage.removeValue(forKey: id)

        eventsSubject.send(.stagesUpdated(stages))
        for wid in removedSharedWindowIDs {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: wid,
                removedFromStageIDs: [id],
                addedToStageIDs: []
            ))
        }

        if shouldUseGlobalRestoreSwitch {
            _ = try await switchToStage(resolvedDestinationID, reason: .userAction)
        } else if !affectedDisplayKeys.isEmpty {
            for displayKey in affectedDisplayKeys {
                _ = try await switchToStage(
                    resolvedDestinationID,
                    scope: .display(displayKey),
                    reason: .userAction
                )
            }
        }
    }

    // MARK: - Window Membership & Moves

    @discardableResult
    public func assignWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws -> Stage {
        try await moveWindow(windowID, toStageID: targetStageID, atZIndex: zIndex)
        guard let target = stage(for: targetStageID) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        return target
    }

    public func moveWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws {
        try await moveWindow(
            windowID,
            toStageID: targetStageID,
            atZIndex: zIndex,
            performVisibilityTransition: true
        )
    }

    /// Shares `windowID` into `targetStageID` while preserving all existing Stage memberships (#22).
    public func shareWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        let tracked = windowTracker.window(for: windowID)
        let existingStage = stageContaining(windowID: windowID)
        guard tracked != nil || existingStage != nil else {
            throw StageManagerError.windowNotManaged(windowID)
        }
        if let ineligibility = stageSharingIneligibility(for: windowID) {
            throw StageManagerError.windowIneligibleForSharing(windowID, ineligibility)
        }

        let wasVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let timestamp = now()
        let existingInTarget = stages[targetIdx].windowRecords[windowID]
        let baseRecord = existingInTarget
            ?? tracked.map(Stage.identityRecord(from:))
            ?? existingStage?.windowRecords[windowID]
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages[targetIdx].primaryDisplayKey
            )

        let didAdd = !stages[targetIdx].windows.contains(windowID)
        if didAdd {
            stages[targetIdx].upsertWindow(windowID, record: baseRecord, atZIndex: zIndex, timestamp: timestamp)
        } else if let zIndex {
            stages[targetIdx].upsertWindow(windowID, record: baseRecord, atZIndex: zIndex, timestamp: timestamp)
        }
        try stageStore.shareWindow(baseRecord, toStageID: targetStageID, zIndex: zIndex)

        let targetDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: baseRecord, stage: stages[targetIdx])
        let targetIsVisible = targetDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == targetStageID }
            ?? (targetStageID == activeStageID)
        if targetIsVisible {
            stages[targetIdx].recordFocus(
                windowID,
                displayKey: targetDisplayKey ?? baseRecord.displayKey ?? primaryDisplayStableKey(),
                timestamp: timestamp
            )
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )

        let willBeVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        if isEligibleForVisibilityTransition(tracked: tracked, record: baseRecord) {
            try await applyShareMembershipVisibilityTransition(
                windowID: windowID,
                tracked: tracked,
                record: baseRecord,
                wasVisible: wasVisible,
                willBeVisible: willBeVisible,
                fallbackStage: stages[targetIdx]
            )
        }

        if didAdd {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: windowID,
                removedFromStageIDs: [],
                addedToStageIDs: [targetStageID]
            ))
        }
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Replaces `windowID`'s full multi-stage membership and `showInAllStages` flag (#22).
    public func setWindowStages(
        _ windowID: WindowID,
        stageIDs: [StageID],
        showInAllStages: Bool
    ) async throws {
        let tracked = windowTracker.window(for: windowID)
        let existingStage = stageContaining(windowID: windowID)
        guard tracked != nil || existingStage != nil else {
            throw StageManagerError.windowNotManaged(windowID)
        }

        let knownStageIDs = Set(stages.map(\.id))
        for sid in stageIDs where !knownStageIDs.contains(sid) {
            throw StageManagerError.stageNotFound(sid)
        }

        var deduplicatedStageIDs: [StageID] = []
        var seen = Set<StageID>()
        for sid in stageIDs where seen.insert(sid).inserted {
            deduplicatedStageIDs.append(sid)
        }

        let resolvedTargetIDs = showInAllStages ? stages.map(\.id) : deduplicatedStageIDs
        guard !resolvedTargetIDs.isEmpty else {
            throw StageManagerError.cannotRemoveWindowFromOnlyStage(windowID)
        }
        if showInAllStages || resolvedTargetIDs.count > 1,
           let ineligibility = stageSharingIneligibility(for: windowID) {
            throw StageManagerError.windowIneligibleForSharing(windowID, ineligibility)
        }

        let wasVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let timestamp = now()
        let baseRecord = tracked.map(Stage.identityRecord(from:))
            ?? existingStage?.windowRecords[windowID]
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages.first(where: { $0.id == resolvedTargetIDs[0] })?.primaryDisplayKey
            )

        let targetSet = Set(resolvedTargetIDs)
        var touchedStageIndices: [Int] = []
        var addedStageIDs: [StageID] = []
        var removedStageIDs: [StageID] = []
        for idx in stages.indices {
            if targetSet.contains(stages[idx].id) {
                if !stages[idx].windows.contains(windowID) {
                    stages[idx].upsertWindow(windowID, record: baseRecord, timestamp: timestamp)
                    touchedStageIndices.append(idx)
                    addedStageIDs.append(stages[idx].id)
                }
            } else {
                if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                    touchedStageIndices.append(idx)
                    removedStageIDs.append(stages[idx].id)
                }
            }
        }

        if showInAllStages {
            showInAllStagesWindowIDs.insert(windowID)
        } else {
            showInAllStagesWindowIDs.remove(windowID)
        }

        try stageStore.setWindowStages(baseRecord, stageIDs: resolvedTargetIDs, showInAllStages: showInAllStages)
        for idx in touchedStageIndices {
            try stageStore.updateFocusAndZOrder(
                stageID: stages[idx].id,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }

        let willBeVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let destinationStage = stages.first(where: { targetSet.contains($0.id) })
        if isEligibleForVisibilityTransition(tracked: tracked, record: baseRecord) {
            try await applyShareMembershipVisibilityTransition(
                windowID: windowID,
                tracked: tracked,
                record: baseRecord,
                wasVisible: wasVisible,
                willBeVisible: willBeVisible,
                fallbackStage: destinationStage ?? existingStage
            )
        }

        if !removedStageIDs.isEmpty || !addedStageIDs.isEmpty {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: windowID,
                removedFromStageIDs: removedStageIDs,
                addedToStageIDs: addedStageIDs
            ))
        }
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Removes `windowID` from `stageID` when it belongs to at least two Stages without closing the OS window (#22).
    public func removeWindow(_ windowID: WindowID, fromStageID stageID: StageID) async throws {
        guard stages.contains(where: { $0.id == stageID }) else {
            throw StageManagerError.stageNotFound(stageID)
        }
        let containing = stagesContaining(windowID: windowID)
        guard containing.contains(where: { $0.id == stageID }) else {
            return
        }
        guard containing.count >= 2 else {
            throw StageManagerError.cannotRemoveWindowFromOnlyStage(windowID)
        }
        let remainingIDs = containing.map(\.id).filter { $0 != stageID }
        try await setWindowStages(windowID, stageIDs: remainingIDs, showInAllStages: false)
    }

    private func applyShareMembershipVisibilityTransition(
        windowID: WindowID,
        tracked: TrackedWindow?,
        record: WindowIdentityRecord,
        wasVisible: Bool,
        willBeVisible: Bool,
        fallbackStage: Stage?
    ) async throws {
        if wasVisible && !willBeVisible {
            guard !isWindowOnPinnedDisplay(tracked: tracked, record: record) else {
                syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
                return
            }
            let displayUUID = resolveDisplayUUID(
                for: tracked,
                fallbackDisplayKey: record.displayKey ?? fallbackStage?.primaryDisplayKey
            )
            let stashReq = StashWindowRequest(
                windowID: windowID,
                pid: record.pid,
                bundleIdentifier: record.bundleIdentifier,
                stageID: activeStageID ?? fallbackStage?.id,
                displayUUID: displayUUID,
                originalFrame: tracked.map { PersistedRect($0.frame) } ?? record.lastKnownFrame
            )
            let freezeAcquired = spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }
            syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
            let result = try windowStash.stashWindows([stashReq])
            lastDegradationMode = result.methodUsed
            lastDegradationReason = result.degradationReason
        } else if !wasVisible && willBeVisible {
            let resolvedDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: fallbackStage)
            let displayActiveStage = resolvedDisplayKey
                .flatMap { activeStageIDByDisplay[$0] }
                .flatMap { stage(for: $0) }
            let activeDestStage = displayActiveStage ?? activeStage ?? fallbackStage
            let displayUUID = resolveDisplayUUID(
                for: tracked,
                fallbackDisplayKey: record.displayKey ?? activeDestStage?.primaryDisplayKey
            )
            let targetSpace = spaceBridge.activeUserSpaceID(forDisplayUUID: displayUUID)
            let freezeAcquired = spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }
            var visibleWindows = activeVisibleWindowIDsAcrossDisplays()
            visibleWindows.insert(windowID)
            syncVisibilityContext(incomingWindowIDs: visibleWindows)
            _ = try windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpace)
            if let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker,
               let savedFrame = activeDestStage?.windowRecords[windowID]?.lastKnownFrame?.cgRect,
               let liveFrame = windowTracker.window(for: windowID)?.frame ?? LiveWindowFrameParker.liveWindowServerFrameLookup(windowID) {
                let monitorBounds = topologyProvider.connectedMonitors().map(\.frame)
                if parker.isFrameCornerParked(liveFrame, in: monitorBounds.isEmpty ? nil : monitorBounds),
                   !parker.isFrameCornerParked(savedFrame, in: monitorBounds.isEmpty ? nil : monitorBounds) {
                    _ = try? await windowAccessibility.applyFrame(savedFrame, to: windowID, animated: false)
                }
            }
            try? await windowAccessibility.raiseWindow(windowID)
            try? await windowAccessibility.focusWindow(windowID)
        } else {
            syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
        }
    }

    public func moveWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int?,
        performVisibilityTransition: Bool
    ) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }

        let preferredSourceStage = stageContaining(windowID: windowID)
        let sourceIdx = preferredSourceStage.flatMap { source in stages.firstIndex(where: { $0.id == source.id }) }
        let sourceStageID = sourceIdx.map { stages[$0].id }
        let timestamp = now()

        let tracked = windowTracker.window(for: windowID)
        let existingRecord = sourceIdx.flatMap { stages[$0].windowRecords[windowID] }
        let record = tracked.map(Stage.identityRecord(from:))
            ?? existingRecord
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages[targetIdx].primaryDisplayKey
            )

        let wasVisibleBeforeMove = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        showInAllStagesWindowIDs.remove(windowID)

        let otherStageCount = stages.filter { $0.id != targetStageID && $0.windows.contains(windowID) }.count
        if sourceStageID == targetStageID && otherStageCount == 0 {
            stages[targetIdx].upsertWindow(windowID, record: record, atZIndex: zIndex, timestamp: timestamp)
            try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: zIndex)
            try stageStore.updateFocusAndZOrder(
                stageID: targetStageID,
                focusedWindowID: stages[targetIdx].focusedWindowID,
                zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
            )
            eventsSubject.send(.stagesUpdated(stages))
            return
        }

        for idx in stages.indices where stages[idx].id != targetStageID {
            let sid = stages[idx].id
            if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                try stageStore.removeWindow(windowID: windowID, fromStageID: sid)
                // Keep StageStore focusedWindowID aligned with back-to-front `.last` convention.
                try stageStore.updateFocusAndZOrder(
                    stageID: sid,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
            }
        }

        stages[targetIdx].upsertWindow(windowID, record: record, atZIndex: zIndex, timestamp: timestamp)
        try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: zIndex)

        let sourceDisplayKey = sourceIdx.flatMap {
            resolvedWindowDisplayKey(tracked: tracked, record: existingRecord ?? record, stage: stages[$0])
        }
        let targetDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stages[targetIdx])
        let sourceIsVisible: Bool = wasVisibleBeforeMove || (sourceStageID.map { sid in
            sourceDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == sid }
                ?? (sid == activeStageID)
        } ?? false)
        let targetIsVisible: Bool = targetDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == targetStageID }
            ?? (targetStageID == activeStageID)

        if targetIsVisible {
            stages[targetIdx].recordFocus(
                windowID,
                displayKey: targetDisplayKey ?? record.displayKey ?? primaryDisplayStableKey(),
                timestamp: timestamp
            )
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )

        // Visibility transition when moving across active <-> inactive boundary on the window's display.
        let eligible = isEligibleForVisibilityTransition(tracked: tracked, record: record)
            && !isWindowOnPinnedDisplay(tracked: tracked, record: record)
        if eligible && performVisibilityTransition {
            if sourceIsVisible && !targetIsVisible {
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: sourceDisplayKey ?? record.displayKey ?? sourceIdx.flatMap { stages[$0].primaryDisplayKey }
                )
                let stashReq = StashWindowRequest(
                    windowID: windowID,
                    pid: record.pid,
                    bundleIdentifier: record.bundleIdentifier,
                    stageID: sourceStageID,
                    displayUUID: displayUUID,
                    originalFrame: tracked.map { PersistedRect($0.frame) } ?? record.lastKnownFrame
                )
                let freezeAcquired = spaceBridge.freezeCompositor()
                defer {
                    if freezeAcquired {
                        _ = spaceBridge.thawCompositor()
                    }
                }
                let visibleWindows = activeVisibleWindowIDsAcrossDisplays()
                syncVisibilityContext(incomingWindowIDs: visibleWindows)
                let result = try windowStash.stashWindows([stashReq])
                lastDegradationMode = result.methodUsed
                lastDegradationReason = result.degradationReason
            } else if !sourceIsVisible && targetIsVisible {
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: targetDisplayKey ?? record.displayKey ?? stages[targetIdx].primaryDisplayKey
                )
                let targetSpace = spaceBridge.activeUserSpaceID(forDisplayUUID: displayUUID)
                let freezeAcquired = spaceBridge.freezeCompositor()
                defer {
                    if freezeAcquired {
                        _ = spaceBridge.thawCompositor()
                    }
                }
                var visibleWindows = activeVisibleWindowIDsAcrossDisplays()
                visibleWindows.insert(windowID)
                syncVisibilityContext(incomingWindowIDs: visibleWindows)
                _ = try windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpace)
                try? await windowAccessibility.raiseWindow(windowID)
                try? await windowAccessibility.focusWindow(windowID)
            }
        }

        eventsSubject.send(.windowMoved(windowID: windowID, from: sourceStageID, to: targetStageID))
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func handleExposureChanged(isActive: Bool) {
        guard !isActive,
              let deferredID = pendingDeferredStageID,
              !nativeSpaceCoordinator.isSpaceTransitionActive,
              stages.contains(where: { $0.id == deferredID }) else {
            return
        }

        pendingDeferredStageID = nil
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = try? await self.switchToStage(deferredID, reason: .deferredExposureResume)
        }
        resources.setExposureResumeTask(task)
    }

    // MARK: - Private Switch Pipeline

    private func executeSerializedSwitch(_ request: StageSwitchRequest) async throws -> StageSwitchResult {
        let targetID = request.targetStageID
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetID }) else {
            throw StageManagerError.stageNotFound(targetID)
        }

        let scopedDisplayKey: String?
        switch request.scope {
        case .global:
            scopedDisplayKey = nil
        case let .display(displayKey):
            scopedDisplayKey = displayKey
        }

        let connectedMonitors = topologyProvider.connectedMonitors()
        let activeMonitors = activeNonMirroredMonitors()
        let pinnedDisplayKeys = Set(connectedMonitors.filter(\.isPinned).map(\.stableKey))
        let activeMonitorKeys = Set(activeMonitors.map(\.stableKey))

        let outgoingID: StageID? = scopedDisplayKey.map { activeStageID(forDisplayKey: $0) } ?? activeStageID
        let needsDeferredRestore: Bool
        if let scopedDisplayKey {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || (deferredRestoreDisplaysByStage[targetID]?.contains(scopedDisplayKey) == true)
        } else {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || !(deferredRestoreDisplaysByStage[targetID]?.isEmpty ?? true)
        }
        let allNonPinnedDisplaysMatchTarget: Bool
        if scopedDisplayKey != nil {
            allNonPinnedDisplaysMatchTarget = true
        } else {
            allNonPinnedDisplaysMatchTarget = activeStageIDByDisplay.allSatisfy { key, sid in
                if pinnedDisplayKeys.contains(key) { return true }
                if !activeMonitorKeys.isEmpty && !activeMonitorKeys.contains(key) { return true }
                return sid == targetID
            }
        }
        if outgoingID == targetID && allNonPinnedDisplaysMatchTarget && !needsDeferredRestore {
            if stagesNeedingDeferredRestore.isEmpty && deferredRestoreDisplaysByStage.isEmpty {
                pendingDeferredStageID = nil
            }
            return .alreadyActive(targetID)
        }

        // Red Line 4 Gate: Mission Control / Show Desktop / native Space transition.
        if desktopExposure.isExposureActive {
            let reason = StageSwitchDeferralReason.desktopExposureActive(desktopExposure.activeState)
            pendingDeferredStageID = targetID
            eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
            return .deferred(reason)
        }
        if nativeSpaceCoordinator.isSpaceTransitionActive {
            let reason = StageSwitchDeferralReason.nativeSpaceTransition
            pendingDeferredStageID = targetID
            eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
            return .deferred(reason)
        }

        pendingDeferredStageID = nil
        activeSwitchCount += 1
        isSwitching = true
        defer {
            activeSwitchCount = max(0, activeSwitchCount - 1)
            isSwitching = activeSwitchCount > 0
        }

        let outgoingStageIDs: [StageID]
        if scopedDisplayKey != nil {
            if let outgoingID, outgoingID != targetID {
                outgoingStageIDs = [outgoingID]
            } else {
                outgoingStageIDs = []
            }
        } else {
            var collected: [StageID] = []
            var seen = Set<StageID>()
            if let activeStageID, activeStageID != targetID, seen.insert(activeStageID).inserted {
                collected.append(activeStageID)
            }
            for monitor in activeMonitors where !monitor.isPinned {
                if let sid = activeStageIDByDisplay[monitor.stableKey],
                   sid != targetID,
                   seen.insert(sid).inserted {
                    collected.append(sid)
                }
            }
            if activeMonitors.isEmpty {
                for (key, sid) in activeStageIDByDisplay.sorted(by: { $0.key < $1.key })
                where !pinnedDisplayKeys.contains(key) && sid != targetID && seen.insert(sid).inserted {
                    collected.append(sid)
                }
            }
            outgoingStageIDs = collected
        }
        let outgoingIndices = outgoingStageIDs.compactMap { oid in stages.firstIndex(where: { $0.id == oid }) }
        let outgoingIdx = outgoingID.flatMap { oid in stages.firstIndex(where: { $0.id == oid }) }
        let isSameStageDeferredRestore = outgoingStageIDs.isEmpty && (outgoingID == targetID)
        let timestamp = now()

        if !isSameStageDeferredRestore,
           let liveFocused = windowTracker.focusedWindowID {
            for outIdx in outgoingIndices where stages[outIdx].windows.contains(liveFocused) {
                let liveTracked = windowTracker.window(for: liveFocused)
                let liveRecord = stages[outIdx].windowRecords[liveFocused]
                let displayKey = resolvedWindowDisplayKey(
                    tracked: liveTracked,
                    record: liveRecord,
                    stage: stages[outIdx]
                )
                let matchesScope: Bool
                if let scopedDisplayKey {
                    matchesScope = (displayKey == scopedDisplayKey)
                } else {
                    let activeOnWindowDisplay = displayKey.flatMap { activeStageIDByDisplay[$0] } ?? activeStageID
                    matchesScope = (activeOnWindowDisplay == stages[outIdx].id)
                }
                if matchesScope {
                    stages[outIdx].recordFocus(liveFocused, displayKey: displayKey, timestamp: timestamp)
                }
            }
        }

        if !isSameStageDeferredRestore, !outgoingIndices.isEmpty {
            let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            let monitorBounds = connectedMonitors.map(\.frame)
            let alreadyStashedIDsSnapshot = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
            for outIdx in outgoingIndices {
                for wid in stages[outIdx].windows where !alreadyStashedIDsSnapshot.contains(wid) {
                    let tracked = windowTracker.window(for: wid)
                    let liveFrame: CGRect? = tracked?.frame
                        ?? (NSApp != nil ? LiveWindowFrameParker.liveWindowServerFrameLookup(wid) : nil)
                    guard let liveFrame, liveFrame.width >= 1, liveFrame.height >= 1 else {
                        continue
                    }
                    if let parker, parker.isFrameCornerParked(liveFrame, in: monitorBounds.isEmpty ? nil : monitorBounds) {
                        continue
                    }
                    let resolvedKey = resolvedWindowDisplayKey(
                        tracked: tracked,
                        record: stages[outIdx].windowRecords[wid],
                        stage: stages[outIdx]
                    )
                    if let scopedDisplayKey {
                        if resolvedKey != scopedDisplayKey {
                            continue
                        }
                    } else if let resolvedKey,
                              let activeOnDisplay = activeStageIDByDisplay[resolvedKey],
                              activeOnDisplay != stages[outIdx].id {
                        continue
                    }
                    let persistedFrame = PersistedRect(liveFrame)
                    var updatedRecord = stages[outIdx].windowRecords[wid]
                        ?? buildIdentityRecord(windowID: wid, tracked: tracked, cached: nil, stage: stages[outIdx])
                    if updatedRecord.lastKnownFrame != persistedFrame || updatedRecord.displayKey != resolvedKey {
                        updatedRecord.lastKnownFrame = persistedFrame
                        updatedRecord.displayKey = resolvedKey
                        stages[outIdx].windowRecords[wid] = updatedRecord
                        try? stageStore.updateWindowFrame(
                            windowID: wid,
                            inStageID: stages[outIdx].id,
                            frame: persistedFrame,
                            displayKey: resolvedKey
                        )
                    }
                }
            }
        }

        let incomingStage = stages[targetIdx]
        let incomingWindowSet = Set(incomingStage.windows)

        // Partition outgoing windows to stash.
        var outgoingStashRequests: [StashWindowRequest] = []
        if !isSameStageDeferredRestore, !outgoingIndices.isEmpty {
            let alreadyStashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
            var seenStashWindowIDs = Set<WindowID>()
            for outIdx in outgoingIndices {
                let outgoingStage = stages[outIdx]
                for wid in outgoingStage.windows where !incomingWindowSet.contains(wid) && !alreadyStashedIDs.contains(wid) {
                    let tracked = windowTracker.window(for: wid)
                    let record = outgoingStage.windowRecords[wid]
                    if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: connectedMonitors) {
                        continue
                    }
                    if let tracked, policy.isWindowSharedAcrossStages(tracked) {
                        continue
                    }
                    let resolvedKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: outgoingStage)
                    if let scopedDisplayKey {
                        if resolvedKey != scopedDisplayKey {
                            continue
                        }
                    } else if let resolvedKey,
                              let activeOnDisplay = activeStageIDByDisplay[resolvedKey],
                              activeOnDisplay != outgoingStage.id {
                        continue
                    }
                    guard seenStashWindowIDs.insert(wid).inserted else {
                        continue
                    }
                    let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: outgoingStage)
                    guard isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                        continue
                    }
                    let displayUUID = resolveDisplayUUID(
                        for: tracked,
                        fallbackDisplayKey: scopedDisplayKey ?? identity.displayKey ?? outgoingStage.primaryDisplayKey
                    )
                    let originalFrame = tracked.map { PersistedRect($0.frame) } ?? identity.lastKnownFrame
                    outgoingStashRequests.append(
                        StashWindowRequest(
                            windowID: wid,
                            pid: identity.pid,
                            bundleIdentifier: identity.bundleIdentifier,
                            stageID: outgoingStage.id,
                            displayUUID: displayUUID,
                            originalFrame: originalFrame
                        )
                    )
                }
            }
        }

        // Partition incoming windows eligible for restore & Z-order/focus restoration.
        let pendingStashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
        var incomingRestoreIDs: [WindowID] = []
        var eligibleVisibleSet = Set<WindowID>()
        for wid in incomingStage.windows {
            let tracked = windowTracker.window(for: wid)
            let record = incomingStage.windowRecords[wid]
            if let scopedDisplayKey,
               resolvedWindowDisplayKey(tracked: tracked, record: record, stage: incomingStage) != scopedDisplayKey {
                continue
            }
            let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: incomingStage)
            guard pendingStashedIDs.contains(wid) || isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                continue
            }
            incomingRestoreIDs.append(wid)
            eligibleVisibleSet.insert(wid)
        }

        // Build incoming visible window set for LiveWindowVisibilityController, including windows remaining
        // visible on other displays during a per-display switch so shared-app processes aren't hidden.
        var incomingVisibleForTransition: Set<WindowID>
        if let scopedDisplayKey {
            incomingVisibleForTransition = Set(incomingRestoreIDs)
            for wid in incomingStage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = incomingStage.windowRecords[wid]
                if resolvedWindowDisplayKey(tracked: tracked, record: record, stage: incomingStage) == scopedDisplayKey {
                    incomingVisibleForTransition.insert(wid)
                }
            }
            for (otherDisplayKey, otherStageID) in activeStageIDByDisplay where otherDisplayKey != scopedDisplayKey {
                if let otherStage = stage(for: otherStageID) {
                    for wid in otherStage.windows {
                        let tracked = windowTracker.window(for: wid)
                        let record = otherStage.windowRecords[wid]
                        if resolvedWindowDisplayKey(tracked: tracked, record: record, stage: otherStage) == otherDisplayKey {
                            incomingVisibleForTransition.insert(wid)
                        }
                    }
                }
            }
        } else {
            incomingVisibleForTransition = incomingWindowSet
        }
        for win in windowTracker.windows where isWindowOnPinnedDisplay(tracked: win, record: nil, monitors: connectedMonitors) {
            incomingVisibleForTransition.insert(win.windowID)
        }
        syncVisibilityContext(incomingWindowIDs: incomingVisibleForTransition)

        let incomingDisplayUUID = resolveDisplayUUID(
            for: nil,
            fallbackDisplayKey: scopedDisplayKey ?? incomingStage.primaryDisplayKey
        )
        let targetUserSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: incomingDisplayUUID)

        var openStageHiddenPIDs = Set<pid_t>()
        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController

        var incomingPIDs = Set<pid_t>()
        var wasHiddenIncomingPIDs = Set<pid_t>()
        for wid in eligibleVisibleSet {
            let pid = windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
            if let pid, pid > 0 {
                let isManagedHidden = pendingStashedIDs.contains(wid)
                    || (liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true)
                    || (isPIDHiddenByOpenStageOverride?(pid) == true)
                if isManagedHidden {
                    openStageHiddenPIDs.insert(pid)
                }
                guard isManagedHidden && !selfHidingSuppressedPIDs.contains(pid) else {
                    continue
                }
                incomingPIDs.insert(pid)
                if NSApp != nil,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isTerminated,
                   app.isHidden {
                    wasHiddenIncomingPIDs.insert(pid)
                    recordOpenStageUnhide(pid: pid)
                    _ = app.unhide()
                }
            }
        }

        let signpostToken = Signpost.begin(.stageSwitch, name: "StageSwitch")
        defer { Signpost.end(signpostToken) }

        let originalLastDegradationMode = lastDegradationMode
        let originalLastDegradationReason = lastDegradationReason
        var newlyStashedWindowIDs: [WindowID] = []
        var newlyRestoredWindowIDs: [WindowID] = []

        var stashMethodUsed: StashMethod?
        var degradationReason: StashDegradationReason?
        var stashedCount = 0
        var restoredCount = 0
        let shouldUpdateGlobalActive = (scopedDisplayKey == nil || scopedDisplayKey == primaryDisplayStableKey() || activeStageID == nil)

        do {
            // Red Line 3: Guarded compositor freeze spanning stash -> restore -> store commit.
            // Thawed before async AX unhide/reopen/raise settling so WindowServer updates never stall.
            let freezeAcquired = spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }

            if !outgoingStashRequests.isEmpty {
                let stashResult = try windowStash.stashWindows(outgoingStashRequests)
                newlyStashedWindowIDs = stashResult.records.map(\.windowID)
                stashMethodUsed = stashResult.methodUsed
                degradationReason = stashResult.degradationReason
                stashedCount = stashResult.records.count
                lastDegradationMode = stashResult.methodUsed
                lastDegradationReason = stashResult.degradationReason
            }

            if !incomingRestoreIDs.isEmpty {
                let restoreResult = try windowStash.restoreWindows(
                    incomingRestoreIDs,
                    fallbackTargetSpaceID: targetUserSpaceID
                )
                newlyRestoredWindowIDs = restoreResult.restoredWindowIDs
                restoredCount = restoreResult.restoredWindowIDs.count
            }

            // Persist outgoing Z-order/focus & switch active Stage in store BEFORE mutating in-memory active state.
            if !isSameStageDeferredRestore {
                for outIdx in outgoingIndices {
                    let outgoing = stages[outIdx]
                    try stageStore.updateFocusAndZOrder(
                        stageID: outgoing.id,
                        focusedWindowID: outgoing.focusedWindowID,
                        zOrderWindowIDs: outgoing.zOrderWindowIDs
                    )
                }
            }

            let resolvedGlobalPreviousID = (outgoingID != targetID) ? outgoingID : previousStageID
            if !isSameStageDeferredRestore && shouldUpdateGlobalActive {
                try stageStore.setActiveStage(id: targetID, previousID: resolvedGlobalPreviousID)
            }
        } catch {
            if !newlyRestoredWindowIDs.isEmpty && !isSameStageDeferredRestore {
                let rollbackStashRequests: [StashWindowRequest] = newlyRestoredWindowIDs.map { wid in
                    let tracked = windowTracker.window(for: wid)
                    let record = incomingStage.windowRecords[wid]
                    let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: incomingStage)
                    let displayUUID = resolveDisplayUUID(
                        for: tracked,
                        fallbackDisplayKey: scopedDisplayKey ?? identity.displayKey ?? incomingStage.primaryDisplayKey
                    )
                    let originalFrame = tracked.map { PersistedRect($0.frame) } ?? identity.lastKnownFrame
                    return StashWindowRequest(
                        windowID: wid,
                        pid: identity.pid,
                        bundleIdentifier: identity.bundleIdentifier,
                        stageID: incomingStage.id,
                        displayUUID: displayUUID,
                        originalFrame: originalFrame
                    )
                }
                _ = try? windowStash.stashWindows(rollbackStashRequests)
            }

            if !newlyStashedWindowIDs.isEmpty {
                let outgoingDisplayUUID = resolveDisplayUUID(
                    for: nil,
                    fallbackDisplayKey: scopedDisplayKey ?? outgoingIdx.flatMap { stages[$0].primaryDisplayKey }
                )
                let outgoingUserSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: outgoingDisplayUUID)
                _ = try? windowStash.restoreWindows(
                    newlyStashedWindowIDs,
                    fallbackTargetSpaceID: outgoingUserSpaceID
                )
            }

            lastDegradationMode = originalLastDegradationMode
            lastDegradationReason = originalLastDegradationReason
            throw error
        }

        if !isSameStageDeferredRestore {
            if let scopedDisplayKey {
                previousStageIDByDisplay[scopedDisplayKey] = outgoingID
                activeStageIDByDisplay[scopedDisplayKey] = targetID
                if shouldUpdateGlobalActive {
                    previousStageID = (outgoingID != targetID) ? outgoingID : previousStageID
                    activeStageID = targetID
                }
            } else {
                previousStageID = (outgoingID != targetID) ? outgoingID : previousStageID
                activeStageID = targetID
                for monitor in activeMonitors where !monitor.isPinned {
                    previousStageIDByDisplay[monitor.stableKey] = activeStageIDByDisplay[monitor.stableKey] ?? outgoingID
                    activeStageIDByDisplay[monitor.stableKey] = targetID
                }
            }
        }
        stages[targetIdx].lastActiveAt = timestamp
        stages[targetIdx].updatedAt = timestamp
        if scopedDisplayKey == nil {
            stagesNeedingDeferredRestore.remove(targetID)
            deferredRestoreDisplaysByStage.removeValue(forKey: targetID)
            for oid in outgoingStageIDs {
                stagesNeedingDeferredRestore.remove(oid)
                deferredRestoreDisplaysByStage.removeValue(forKey: oid)
            }
        } else if let scopedDisplayKey {
            deferredRestoreDisplaysByStage[targetID]?.remove(scopedDisplayKey)
            if deferredRestoreDisplaysByStage[targetID]?.isEmpty == true {
                deferredRestoreDisplaysByStage.removeValue(forKey: targetID)
            }
            if activeStageID == targetID {
                stagesNeedingDeferredRestore.remove(targetID)
            }
        }

        // Restore Z-order strictly back-to-front, ending with focusWindow(focusedTarget).
        let focusDisplayKey: String?
        switch request.scope {
        case let .display(displayKey):
            focusDisplayKey = displayKey
        case .global:
            if let focused = incomingStage.focusedWindowID, eligibleVisibleSet.contains(focused) {
                focusDisplayKey = nil
            } else {
                focusDisplayKey = incomingStage.primaryDisplayKey
            }
        }
        let (rawOrdered, rawFocused) = stages[targetIdx].restorationZOrderBackToFront(
            forActiveDisplayKey: focusDisplayKey
        )
        var orderedEligible = rawOrdered.filter { eligibleVisibleSet.contains($0) }
        let resolvedFocused: WindowID?
        if let rawFocused, eligibleVisibleSet.contains(rawFocused) {
            resolvedFocused = rawFocused
        } else if request.scope != .global,
                  let fallbackFocused = stages[targetIdx].focusedWindowID,
                  eligibleVisibleSet.contains(fallbackFocused) {
            resolvedFocused = fallbackFocused
            orderedEligible.removeAll { $0 == fallbackFocused }
            orderedEligible.append(fallbackFocused)
        } else {
            resolvedFocused = orderedEligible.last
        }

        // Unhide only incoming-stage application processes that OpenStage itself hid/stashed and that are not
        // self-hiding tray/background apps (#7), then sync `WindowTracker` so retile sees `isHiddenByApp == false`.
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        for wid in eligibleVisibleSet {
            let pid = windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
            if let pid, pid > 0 {
                let isManagedHidden = pendingStashedIDs.contains(wid)
                    || openStageHiddenPIDs.contains(pid)
                    || (liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true)
                    || (isPIDHiddenByOpenStageOverride?(pid) == true)
                guard isManagedHidden && !selfHidingSuppressedPIDs.contains(pid) else {
                    continue
                }
                incomingPIDs.insert(pid)
                if NSApp != nil,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isTerminated,
                   app.isHidden {
                    wasHiddenIncomingPIDs.insert(pid)
                    recordOpenStageUnhide(pid: pid)
                    _ = app.unhide()
                }
            }
        }
        if NSApp != nil, let liveAccessibility {
            for pid in incomingPIDs {
                await liveAccessibility.setApplicationHidden(false, pid: pid)
            }
        }
        if !incomingPIDs.isEmpty {
            (windowTracker as? WindowTracker)?.markApplicationsUnhidden(pids: incomingPIDs)
        }

        if NSApp != nil && !wasHiddenIncomingPIDs.isEmpty {
            for _ in 0..<8 {
                var allReady = true
                for pid in wasHiddenIncomingPIDs where !selfHidingSuppressedPIDs.contains(pid) {
                    if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                        if app.isHidden {
                            _ = app.unhide()
                            allReady = false
                        }
                        if let liveAccessibility,
                           let wins = try? await liveAccessibility.enumerateWindows(pid: pid),
                           wins.isEmpty {
                            allReady = false
                        }
                    }
                }
                if allReady { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }

        do {
            let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            let monitorBounds = topologyProvider.connectedMonitors().map(\.frame)
            let outgoingWindowSet: Set<WindowID> = !isSameStageDeferredRestore
                ? Set(outgoingIndices.flatMap { stages[$0].windows })
                : []

            for wid in eligibleVisibleSet {
                guard let savedFrame = incomingStage.windowRecords[wid]?.lastKnownFrame?.cgRect,
                      savedFrame.width >= 1,
                      savedFrame.height >= 1 else {
                    continue
                }
                if let parker,
                   parker.isFrameCornerParked(savedFrame, in: monitorBounds.isEmpty ? nil : monitorBounds) {
                    continue
                }
                let liveFrame: CGRect? = (liveAccessibility != nil ? LiveWindowFrameParker.liveWindowServerFrameLookup(wid) : nil)
                    ?? windowTracker.window(for: wid)?.frame
                let isCornerParked = (parker != nil && liveFrame != nil)
                    ? parker!.isFrameCornerParked(liveFrame!, in: monitorBounds.isEmpty ? nil : monitorBounds)
                    : false
                let isSharedAcrossStages = outgoingWindowSet.contains(wid)
                    || stages.lazy.filter { $0.windows.contains(wid) }.count >= 2
                let shouldRestorePerStageFrame = shouldRestoreFrameOnSwitch?(incomingStage, wid)
                    ?? (incomingStage.mode == .native)

                if isCornerParked {
                    if let result = try? await windowAccessibility.applyFrame(savedFrame, to: wid, animated: false),
                       result.succeeded {
                        (windowTracker as? WindowTracker)?.recordAppliedFrame(result.appliedFrame ?? savedFrame, for: wid)
                    }
                } else if isSharedAcrossStages && shouldRestorePerStageFrame {
                    let alreadyAtSavedFrame = liveFrame.map {
                        abs($0.origin.x - savedFrame.origin.x) <= 2.0
                            && abs($0.origin.y - savedFrame.origin.y) <= 2.0
                            && abs($0.width - savedFrame.width) <= 2.0
                            && abs($0.height - savedFrame.height) <= 2.0
                    } ?? false
                    if !alreadyAtSavedFrame {
                        if let result = try? await windowAccessibility.applyFrame(savedFrame, to: wid, animated: false),
                           result.succeeded {
                            (windowTracker as? WindowTracker)?.recordAppliedFrame(result.appliedFrame ?? savedFrame, for: wid)
                        }
                    }
                }
            }
        }

        let focusPID: pid_t? = resolvedFocused.flatMap { wid in
            windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
        }
        if let focusPID, focusPID > 0, NSApp != nil,
           let focusApp = NSRunningApplication(processIdentifier: focusPID),
           !focusApp.isTerminated,
           (!focusApp.isHidden || openStageHiddenPIDs.contains(focusPID)) && !selfHidingSuppressedPIDs.contains(focusPID) {
            NSApp?.yieldActivation(to: focusApp)
            _ = focusApp.activate(options: [.activateAllWindows])
            await liveAccessibility?.setApplicationFrontmost(pid: focusPID)
        }

        for wid in orderedEligible {
            let widPID = windowTracker.window(for: wid)?.pid ?? incomingStage.windowRecords[wid]?.pid
            if let widPID, selfHidingSuppressedPIDs.contains(widPID) {
                continue
            }
            try? await windowAccessibility.raiseWindow(wid)
        }
        var didFocusPrimary = false
        if let resolvedFocused {
            let canFocus = focusPID.map { !selfHidingSuppressedPIDs.contains($0) } ?? true
            if canFocus {
                do {
                    try await windowAccessibility.focusWindow(resolvedFocused)
                    didFocusPrimary = true
                } catch {
                    didFocusPrimary = false
                }
            }
        }

        // Only reopen stashed/OpenStage-hidden apps that failed initial AX focus; never rescue self-hiding
        // or user-hidden background tray apps (#7).
        if NSApp != nil,
           let resolvedFocused,
           let focusPID, focusPID > 0,
           openStageHiddenPIDs.contains(focusPID),
           !selfHidingSuppressedPIDs.contains(focusPID),
           let focusApp = NSRunningApplication(processIdentifier: focusPID),
           !focusApp.isTerminated,
           (!didFocusPrimary || focusApp.isHidden) {
            if let bundleURL = focusApp.bundleURL {
                let openConfig = NSWorkspace.OpenConfiguration()
                openConfig.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: openConfig)
                try? await Task.sleep(for: .milliseconds(90))
            }
            if focusApp.isHidden {
                _ = focusApp.unhide()
            }
            NSApp?.yieldActivation(to: focusApp)
            _ = focusApp.activate(options: [.activateAllWindows])
            await liveAccessibility?.setApplicationFrontmost(pid: focusPID)
            var focusedAfterReopen = false
            do {
                try await windowAccessibility.raiseWindow(resolvedFocused)
                try await windowAccessibility.focusWindow(resolvedFocused)
                focusedAfterReopen = true
            } catch {
                focusedAfterReopen = false
            }
            if !focusedAfterReopen {
                let siblingCandidates = eligibleVisibleSet.filter { wid in
                    guard wid != resolvedFocused else { return false }
                    let sibPID = windowTracker.window(for: wid)?.pid ?? incomingStage.windowRecords[wid]?.pid
                    return sibPID == focusPID
                }
                if let bestSibling = siblingCandidates.max(by: { lhs, rhs in
                    let lArea = (windowTracker.window(for: lhs)?.frame ?? incomingStage.windowRecords[lhs]?.lastKnownFrame?.cgRect ?? .zero)
                    let rArea = (windowTracker.window(for: rhs)?.frame ?? incomingStage.windowRecords[rhs]?.lastKnownFrame?.cgRect ?? .zero)
                    return (lArea.width * lArea.height) < (rArea.width * rArea.height)
                }) {
                    try? await windowAccessibility.raiseWindow(bestSibling)
                    try? await windowAccessibility.focusWindow(bestSibling)
                }
            }
        }

        let isLayoutPaused = desktopExposure.isExposureActive
            || nativeSpaceCoordinator.shouldPauseRelayout(forDisplayIdentifier: incomingDisplayUUID)

        let summary = StageSwitchSummary(
            fromStageID: outgoingID,
            toStageID: targetID,
            reason: request.reason,
            stashedWindowCount: stashedCount,
            restoredWindowCount: restoredCount,
            focusedWindowID: resolvedFocused,
            stashMethodUsed: stashMethodUsed,
            degradationReason: degradationReason,
            isLayoutPaused: isLayoutPaused,
            completedAt: now()
        )

        lastSwitchCompletedUptime = ProcessInfo.processInfo.systemUptime
        eventsSubject.send(.stageSwitched(summary))
        eventsSubject.send(.stagesUpdated(stages))
        switchSubject.send(summary)
        return .switched(summary)
    }

    /// Ensures a specific window (e.g., chosen via Switcher) is un-stashed, un-hidden, activated,
    /// and rescued from offscreen corner parking or Dock minimization if needed.
    public func ensureWindowVisible(_ windowID: WindowID) async {
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        if let pendingEntry = pendingEntries.first(where: { $0.windowID == windowID }) {
            let ownerStage = pendingEntry.stageID.flatMap { stage(for: $0) } ?? stageContaining(windowID: windowID)
            var activeIDs = activeVisibleWindowIDsAcrossDisplays()
            activeIDs.insert(windowID)
            syncVisibilityContext(incomingWindowIDs: activeIDs)
            let targetDisplayUUID = resolveDisplayUUID(
                for: windowTracker.window(for: windowID),
                fallbackDisplayKey: ownerStage?.primaryDisplayKey ?? primaryDisplayStableKey()
            )
            let targetSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: targetDisplayUUID)
            _ = try? windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpaceID)
        }

        let owningStage = stageContaining(windowID: windowID)
        let pid = windowTracker.window(for: windowID)?.pid
            ?? owningStage?.windowRecords[windowID]?.pid
            ?? WindowAccessibility.liveWindowServerPIDLookup(windowID)
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        var wasHidden = false

        if let pid, pid > 0 {
            clearSelfHidingSuppression(pid: pid)
            if NSApp != nil,
               let app = NSRunningApplication(processIdentifier: pid),
               !app.isTerminated {
                if app.isHidden {
                    wasHidden = true
                    _ = app.unhide()
                }
                await liveAccessibility?.setApplicationHidden(false, pid: pid)
                NSApp?.yieldActivation(to: app)
                _ = app.activate(options: [.activateAllWindows])
                await liveAccessibility?.setApplicationFrontmost(pid: pid)
            }
            (windowTracker as? WindowTracker)?.markApplicationsUnhidden(pids: [pid])
            if let liveAccessibility {
                await liveAccessibility.unminimizeWindow(windowID, pid: pid)
                if wasHidden {
                    for _ in 0..<8 {
                        if let app = NSRunningApplication(processIdentifier: pid),
                           !app.isHidden,
                           let wins = try? await liveAccessibility.enumerateWindows(pid: pid),
                           !wins.isEmpty {
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(30))
                    }
                }
                if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, app.isHidden,
                   let bundleURL = app.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }

        if let savedFrame = owningStage?.windowRecords[windowID]?.lastKnownFrame?.cgRect,
           let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker {
            let liveFrame = LiveWindowFrameParker.liveWindowServerFrameLookup(windowID)
            let monitors = topologyProvider.connectedMonitors().map(\.frame)
            if let liveFrame, parker.isFrameCornerParked(liveFrame, in: monitors.isEmpty ? nil : monitors),
               !parker.isFrameCornerParked(savedFrame, in: monitors.isEmpty ? nil : monitors) {
                _ = try? await windowAccessibility.applyFrame(savedFrame, to: windowID, animated: false)
            }
        }
    }

    // MARK: - Self-Hiding App Guard (#7)

    public func shouldAutoUnhideDuringSwitch(pid: pid_t) -> Bool {
        guard pid > 0, !selfHidingSuppressedPIDs.contains(pid) else {
            return false
        }
        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController
        if liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true {
            return true
        }
        return isPIDHiddenByOpenStageOverride?(pid) == true
    }

    public func recordOpenStageUnhide(
        pid: pid_t,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0 else { return }
        lastOpenStageUnhideUptimeByPID[pid] = uptime
    }

    public func recordApplicationSelfHidden(
        pid: pid_t,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard pid > 0 else { return }
        if let lastUnhide = lastOpenStageUnhideUptimeByPID[pid], (uptime - lastUnhide) <= 2.5 {
            let nextCount = (consecutiveSelfHideCountByPID[pid] ?? 0) + 1
            consecutiveSelfHideCountByPID[pid] = nextCount
            if nextCount >= 2 {
                selfHidingSuppressedPIDs.insert(pid)
            }
        }
    }

    public func clearSelfHidingSuppression(pid: pid_t) {
        selfHidingSuppressedPIDs.remove(pid)
        consecutiveSelfHideCountByPID.removeValue(forKey: pid)
        lastOpenStageUnhideUptimeByPID.removeValue(forKey: pid)
    }

    // MARK: - WindowTracker & Exposure Reconciliation

    private func installSubscriptions() {
        let cancellable = Self.subscribeTracker(
            publisher: windowTracker.eventsPublisher,
            resources: resources,
            manager: self
        )
        resources.setTrackerCancellable(cancellable)

        let token = Self.subscribeExposure(
            provider: desktopExposure,
            resources: resources,
            manager: self
        )
        resources.setExposureSubscription(token: token, provider: desktopExposure)
    }

    private nonisolated static func subscribeTracker(
        publisher: AnyPublisher<WindowInventoryEvent, Never>,
        resources: StageManagerResources,
        manager: StageManager
    ) -> AnyCancellable {
        publisher
            .sink { [weak manager, resources] event in
                let task = Task { @MainActor [weak manager] in
                    guard !Task.isCancelled else { return }
                    manager?.handleTrackerEvent(event)
                }
                resources.setTrackerEventTask(task)
            }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: StageManagerResources,
        manager: StageManager
    ) -> UUID {
        provider.addObserver { [weak manager, resources] isActive in
            let task = Task { @MainActor [weak manager] in
                guard !Task.isCancelled else { return }
                manager?.handleExposureChanged(isActive: isActive)
            }
            resources.setExposureObserverTask(task)
        }
    }

    private func recoverPendingStashedWindowsForActiveStage() throws {
        guard let stashJournal, let activeID = activeStageID else { return }
        let pending = try stashJournal.pendingRescueEntries()
        guard !pending.isEmpty else { return }

        let activeWindows = Set(stage(for: activeID)?.windows ?? [])
        let rescueIDs = pending.compactMap { entry -> WindowID? in
            if entry.stageID == activeID || (entry.stageID == nil && activeWindows.contains(entry.windowID)) {
                return entry.windowID
            }
            return nil
        }

        guard !rescueIDs.isEmpty else { return }
        syncVisibilityContext(incomingWindowIDs: activeWindows)
        let targetSpace = spaceBridge.activeUserSpaceID(
            forDisplayUUID: resolveDisplayUUID(for: nil, fallbackDisplayKey: activeStage?.primaryDisplayKey)
        )
        _ = try windowStash.restoreWindows(rescueIDs, fallbackTargetSpaceID: targetSpace)
    }

    private func seedInactiveStashedVisibilityEntries() {
        guard let stashJournal,
              let visibilityUpdater = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater,
              let pending = try? stashJournal.pendingRescueEntries() else {
            return
        }
        let pendingIDs = Set(pending.map(\.windowID))
        let activeWindows = Set(activeStage?.windows ?? []).union(activeVisibleWindowIDsAcrossDisplays())
        var activeVisiblePIDs = Set<pid_t>()
        for wid in activeWindows where !pendingIDs.contains(wid) {
            if let pid = windowTracker.window(for: wid)?.pid, pid > 0 {
                activeVisiblePIDs.insert(pid)
                continue
            }
            for stage in stages {
                if let pid = stage.windowRecords[wid]?.pid, pid > 0 {
                    activeVisiblePIDs.insert(pid)
                    break
                }
            }
        }
        var pids: [WindowID: pid_t] = [:]
        var minimizedIDs = Set<WindowID>()
        for entry in pending where entry.stashMethod == .miniaturizeHide && entry.pid > 0 {
            if let activeID = activeStageID,
               entry.stageID == activeID || (entry.stageID == nil && activeWindows.contains(entry.windowID)) {
                continue
            }
            pids[entry.windowID] = entry.pid
            if activeVisiblePIDs.contains(entry.pid)
                || windowTracker.window(for: entry.windowID)?.isMinimized == true {
                minimizedIDs.insert(entry.windowID)
            }
        }
        if !pids.isEmpty {
            visibilityUpdater.seedStashedWindows(pids, minimizedWindowIDs: minimizedIDs)
        }
    }

    private func activeVisibleWindowIDsAcrossDisplays() -> Set<WindowID> {
        let connectedMonitors = topologyProvider.connectedMonitors()
        var visible = Set<WindowID>()
        for (displayKey, stageID) in activeStageIDByDisplay {
            guard let stage = stage(for: stageID) else { continue }
            for wid in stage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                if resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage) == displayKey {
                    visible.insert(wid)
                }
            }
        }
        if let active = activeStage {
            for wid in active.windows {
                let tracked = windowTracker.window(for: wid)
                let record = active.windowRecords[wid]
                if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: active) {
                    if activeStageIDByDisplay[displayKey] == nil {
                        visible.insert(wid)
                    }
                } else {
                    visible.insert(wid)
                }
            }
        }
        for win in windowTracker.windows where isWindowOnPinnedDisplay(tracked: win, record: nil, monitors: connectedMonitors) {
            visible.insert(win.windowID)
        }
        return visible
    }

    private func syncVisibilityContext(incomingWindowIDs: Set<WindowID>) {
        guard let visibilityUpdater = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater else {
            return
        }
        var resolvedIncoming = incomingWindowIDs
        var pidMap: [WindowID: pid_t] = [:]
        for win in windowTracker.windows {
            if win.pid > 0 {
                pidMap[win.windowID] = win.pid
            }
            if policy.isWindowSharedAcrossStages(win) {
                resolvedIncoming.insert(win.windowID)
            }
        }
        for stage in stages {
            for (wid, rec) in stage.windowRecords where rec.pid > 0 && pidMap[wid] == nil {
                pidMap[wid] = rec.pid
            }
        }
        visibilityUpdater.prepareTransition(incomingWindowIDs: resolvedIncoming, windowPIDs: pidMap)
    }

    private func handleTrackerEvent(_ event: WindowInventoryEvent) {
        switch event {
        case let .snapshotUpdated(trackedWindows):
            try? reconcileTrackedWindows(trackedWindows, focusedWindowID: windowTracker.focusedWindowID)
        case let .windowAdded(tracked):
            try? handleWindowAddedOrUpdated(tracked)
        case let .windowUpdated(tracked):
            try? handleWindowAddedOrUpdated(tracked)
        case let .windowClosed(tracked):
            try? handleWindowClosed(tracked.windowID)
        case let .focusedWindowChanged(windowID):
            try? handleFocusedWindowChanged(windowID)
        }
    }

    private func activeOwnerStageIndex(for tracked: TrackedWindow) -> Int? {
        if let displayKey = resolvedDisplayKey(for: tracked),
           let displayActiveID = activeStageIDByDisplay[displayKey],
           let idx = stages.firstIndex(where: { $0.id == displayActiveID && $0.windows.contains(tracked.windowID) }) {
            return idx
        }
        if let activeID = activeStageID,
           let idx = stages.firstIndex(where: { $0.id == activeID && $0.windows.contains(tracked.windowID) }) {
            return idx
        }
        return stages.firstIndex(where: { $0.windows.contains(tracked.windowID) })
    }

    private func resolvedDisplayKeyFromDisplayID(_ tracked: TrackedWindow) -> String? {
        guard let displayID = tracked.displayID else { return nil }
        return topologyProvider.connectedMonitors().first(where: { $0.displayID == displayID })?.stableKey
    }

    private func resolvedDisplayKey(for tracked: TrackedWindow) -> String? {
        if let key = tracked.displayStableKey, !key.isEmpty {
            return key
        }
        return resolvedDisplayKeyFromDisplayID(tracked)
    }

    private func isStageVisibleForWindow(_ stage: Stage, tracked: TrackedWindow) -> Bool {
        if let displayKey = resolvedDisplayKey(for: tracked),
           let displayActiveID = activeStageIDByDisplay[displayKey] {
            return stage.id == displayActiveID
        }
        return stage.id == activeStageID
    }

    private func visibleActiveStageIndex(for windowID: WindowID, tracked: TrackedWindow?) -> Int? {
        let displayKey = tracked.flatMap { resolvedDisplayKey(for: $0) }
        if let candidateID = displayKey.flatMap({ activeStageID(forDisplayKey: $0) }) ?? activeStageID,
           let idx = stages.firstIndex(where: { $0.id == candidateID && $0.windows.contains(windowID) }),
           tracked.map({ isStageVisibleForWindow(stages[idx], tracked: $0) }) ?? true {
            return idx
        }
        for displayActiveID in activeStageIDByDisplay.values {
            guard let idx = stages.firstIndex(where: { $0.id == displayActiveID && $0.windows.contains(windowID) }) else {
                continue
            }
            if let tracked {
                if isStageVisibleForWindow(stages[idx], tracked: tracked) {
                    return idx
                }
            } else {
                let recKey = stages[idx].windowRecords[windowID]?.displayKey ?? stages[idx].primaryDisplayKey
                if let recKey, activeStageID(forDisplayKey: recKey) == displayActiveID {
                    return idx
                }
            }
        }
        return nil
    }

    private func reconcileTrackedWindows(
        _ trackedWindows: [TrackedWindow],
        focusedWindowID: WindowID?
    ) throws {
        let timestamp = now()
        let stashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
        var didMutate = false

        for tracked in trackedWindows where policy.shouldManageWindow(tracked) {
            if tracked.isFullscreen || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID) {
                let containingIDs = stagesContaining(windowID: tracked.windowID).map(\.id)
                if !containingIDs.isEmpty {
                    let wasAllStages = showInAllStagesWindowIDs.contains(tracked.windowID)
                    fullscreenDetachedOriginStageByWindowID[tracked.windowID] = (containingIDs, wasAllStages)
                    showInAllStagesWindowIDs.remove(tracked.windowID)
                    for idx in stages.indices where stages[idx].windows.contains(tracked.windowID) {
                        let ownerID = stages[idx].id
                        if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                            try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: ownerID)
                            try stageStore.updateFocusAndZOrder(
                                stageID: ownerID,
                                focusedWindowID: stages[idx].focusedWindowID,
                                zOrderWindowIDs: stages[idx].zOrderWindowIDs
                            )
                            didMutate = true
                        }
                    }
                }
                continue
            }
            var record = Stage.identityRecord(from: tracked)
            if let ownerIdx = activeOwnerStageIndex(for: tracked) {
                fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID)
                let ownerIsVisible = isStageVisibleForWindow(stages[ownerIdx], tracked: tracked)
                if (stashedIDs.contains(tracked.windowID) || !ownerIsVisible),
                   let oldRecord = stages[ownerIdx].windowRecords[tracked.windowID] {
                    // Never overwrite real desktop geometry with off-screen park coordinates while stashed or inactive.
                    record.lastKnownFrame = oldRecord.lastKnownFrame
                    record.displayKey = oldRecord.displayKey ?? record.displayKey
                }
                let oldOwnerRecord = stages[ownerIdx].windowRecords[tracked.windowID]
                if oldOwnerRecord != record {
                    stages[ownerIdx].windowRecords[tracked.windowID] = record
                    stages[ownerIdx].updatedAt = timestamp
                    didMutate = true
                    if let persistFrame = record.lastKnownFrame,
                       oldOwnerRecord?.lastKnownFrame != persistFrame || oldOwnerRecord?.displayKey != record.displayKey {
                        try? stageStore.updateWindowFrame(
                            windowID: tracked.windowID,
                            inStageID: stages[ownerIdx].id,
                            frame: persistFrame,
                            displayKey: record.displayKey
                        )
                    }
                }
                for otherIdx in stages.indices where otherIdx != ownerIdx && stages[otherIdx].windows.contains(tracked.windowID) {
                    if let existingOther = stages[otherIdx].windowRecords[tracked.windowID] {
                        var refreshed = record
                        refreshed.lastKnownFrame = existingOther.lastKnownFrame
                        refreshed.displayKey = existingOther.displayKey ?? record.displayKey
                        if existingOther != refreshed {
                            stages[otherIdx].windowRecords[tracked.windowID] = refreshed
                            stages[otherIdx].updatedAt = timestamp
                            didMutate = true
                            if let persistFrame = refreshed.lastKnownFrame,
                               existingOther.lastKnownFrame != persistFrame || existingOther.displayKey != refreshed.displayKey {
                                try? stageStore.updateWindowFrame(
                                    windowID: tracked.windowID,
                                    inStageID: stages[otherIdx].id,
                                    frame: persistFrame,
                                    displayKey: refreshed.displayKey
                                )
                            }
                        }
                    }
                }
            } else {
                let remembered = fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID)
                if let remembered,
                   (remembered.showInAllStages || remembered.stageIDs.count > 1) {
                    let validRemembered = remembered.stageIDs.filter { sid in stages.contains { $0.id == sid } }
                    let targetIDs = remembered.showInAllStages ? stages.map(\.id) : validRemembered
                    if !targetIDs.isEmpty {
                        if remembered.showInAllStages {
                            showInAllStagesWindowIDs.insert(tracked.windowID)
                        }
                        for tid in targetIDs {
                            if let idx = stages.firstIndex(where: { $0.id == tid }) {
                                stages[idx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                            }
                        }
                        try stageStore.setWindowStages(record, stageIDs: targetIDs, showInAllStages: remembered.showInAllStages)
                        for tid in targetIDs {
                            if let idx = stages.firstIndex(where: { $0.id == tid }) {
                                try stageStore.updateFocusAndZOrder(
                                    stageID: tid,
                                    focusedWindowID: stages[idx].focusedWindowID,
                                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                                )
                            }
                        }
                        didMutate = true
                        continue
                    }
                }
                let displayActiveID = resolvedDisplayKey(for: tracked).flatMap { activeStageID(forDisplayKey: $0) } ?? activeStageID
                let rememberedTarget = remembered?.stageIDs.first
                let fallbackTarget: StageID? = (rememberedTarget != nil && displayActiveID != nil)
                    ? displayActiveID
                    : (rememberedTarget ?? displayActiveID)
                let bypassTarget = consumeAppRoutingBypassStageID(for: tracked, at: timestamp)
                if let targetID = bypassTarget ?? policy.preferredStageTarget(for: tracked, stages: stages) ?? fallbackTarget,
                   let targetIdx = stages.firstIndex(where: { $0.id == targetID }) {
                    stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                    try stageStore.assignWindow(record, toStageID: targetID, zIndex: nil)
                    if tracked.isFocused || focusedWindowID == tracked.windowID {
                        stages[targetIdx].recordFocus(
                            tracked.windowID,
                            displayKey: tracked.displayStableKey,
                            timestamp: timestamp
                        )
                    }
                    try stageStore.updateFocusAndZOrder(
                        stageID: targetID,
                        focusedWindowID: stages[targetIdx].focusedWindowID,
                        zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
                    )
                    didMutate = true
                }
            }
        }

        if let focusedWindowID {
            let trackedFocused = trackedWindows.first(where: { $0.windowID == focusedWindowID })
                ?? windowTracker.window(for: focusedWindowID)
            if let activeIdx = visibleActiveStageIndex(for: focusedWindowID, tracked: trackedFocused),
               stages[activeIdx].focusedWindowID != focusedWindowID {
                let targetStageID = stages[activeIdx].id
                let displayKey = trackedFocused?.displayStableKey
                    ?? stages[activeIdx].windowRecords[focusedWindowID]?.displayKey
                stages[activeIdx].recordFocus(focusedWindowID, displayKey: displayKey, timestamp: timestamp)
                try stageStore.updateFocusAndZOrder(
                    stageID: targetStageID,
                    focusedWindowID: stages[activeIdx].focusedWindowID,
                    zOrderWindowIDs: stages[activeIdx].zOrderWindowIDs
                )
                didMutate = true
            }
        }

        if didMutate {
            eventsSubject.send(.stagesUpdated(stages))
        }
    }

    private func handleWindowAddedOrUpdated(_ tracked: TrackedWindow) throws {
        guard policy.shouldManageWindow(tracked) else { return }
        let timestamp = now()
        if tracked.isFullscreen || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID) {
            // Native fullscreen apps occupy their own macOS Space and must stay Stage-independent
            // (never belonging exclusively to one Stage or pulling focus back to an inactive Stage).
            let containingIDs = stagesContaining(windowID: tracked.windowID).map(\.id)
            if !containingIDs.isEmpty {
                let wasAllStages = showInAllStagesWindowIDs.contains(tracked.windowID)
                fullscreenDetachedOriginStageByWindowID[tracked.windowID] = (containingIDs, wasAllStages)
                showInAllStagesWindowIDs.remove(tracked.windowID)
                var didDetach = false
                for idx in stages.indices where stages[idx].windows.contains(tracked.windowID) {
                    let ownerID = stages[idx].id
                    if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                        try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: ownerID)
                        try stageStore.updateFocusAndZOrder(
                            stageID: ownerID,
                            focusedWindowID: stages[idx].focusedWindowID,
                            zOrderWindowIDs: stages[idx].zOrderWindowIDs
                        )
                        didDetach = true
                    }
                }
                if didDetach {
                    eventsSubject.send(.stagesUpdated(stages))
                }
            }
            return
        }
        let remembered = fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID)
        let stashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
        var record = Stage.identityRecord(from: tracked)

        if let ownerIdx = activeOwnerStageIndex(for: tracked) {
            let ownerID = stages[ownerIdx].id
            let oldRecord = stages[ownerIdx].windowRecords[tracked.windowID]
            let isCurrentlyStashed = stashedIDs.contains(tracked.windowID)
            let ownerIsVisible = isStageVisibleForWindow(stages[ownerIdx], tracked: tracked)
            if isCurrentlyStashed || !ownerIsVisible, let oldRecord {
                record.lastKnownFrame = oldRecord.lastKnownFrame
                record.displayKey = oldRecord.displayKey ?? record.displayKey
            }
            stages[ownerIdx].windowRecords[tracked.windowID] = record
            stages[ownerIdx].updatedAt = timestamp
            if !isCurrentlyStashed && ownerIsVisible,
               let rect = record.lastKnownFrame,
               oldRecord?.lastKnownFrame != rect || oldRecord?.displayKey != record.displayKey {
                try stageStore.updateWindowFrame(
                    windowID: tracked.windowID,
                    inStageID: ownerID,
                    frame: rect,
                    displayKey: record.displayKey
                )
            }
            for otherIdx in stages.indices where otherIdx != ownerIdx && stages[otherIdx].windows.contains(tracked.windowID) {
                if let existingOther = stages[otherIdx].windowRecords[tracked.windowID] {
                    var refreshed = record
                    refreshed.lastKnownFrame = existingOther.lastKnownFrame
                    refreshed.displayKey = existingOther.displayKey ?? record.displayKey
                    if existingOther != refreshed {
                        stages[otherIdx].windowRecords[tracked.windowID] = refreshed
                        stages[otherIdx].updatedAt = timestamp
                    }
                }
            }
            if tracked.isFocused && ownerIsVisible && stages[ownerIdx].focusedWindowID != tracked.windowID {
                stages[ownerIdx].recordFocus(tracked.windowID, displayKey: tracked.displayStableKey, timestamp: timestamp)
                try stageStore.updateFocusAndZOrder(
                    stageID: ownerID,
                    focusedWindowID: stages[ownerIdx].focusedWindowID,
                    zOrderWindowIDs: stages[ownerIdx].zOrderWindowIDs
                )
            }
            eventsSubject.send(.stagesUpdated(stages))
            return
        }

        if let remembered, (remembered.showInAllStages || remembered.stageIDs.count > 1) {
            let validRemembered = remembered.stageIDs.filter { sid in stages.contains { $0.id == sid } }
            let targetIDs = remembered.showInAllStages ? stages.map(\.id) : validRemembered
            if !targetIDs.isEmpty {
                if remembered.showInAllStages {
                    showInAllStagesWindowIDs.insert(tracked.windowID)
                }
                for tid in targetIDs {
                    if let idx = stages.firstIndex(where: { $0.id == tid }) {
                        stages[idx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                    }
                }
                try stageStore.setWindowStages(record, stageIDs: targetIDs, showInAllStages: remembered.showInAllStages)
                for tid in targetIDs {
                    if let idx = stages.firstIndex(where: { $0.id == tid }) {
                        try stageStore.updateFocusAndZOrder(
                            stageID: tid,
                            focusedWindowID: stages[idx].focusedWindowID,
                            zOrderWindowIDs: stages[idx].zOrderWindowIDs
                        )
                    }
                }
                eventsSubject.send(.stagesUpdated(stages))
                return
            }
        }

        let bypassTargetID = consumeAppRoutingBypassStageID(for: tracked, at: timestamp)
        let routedTargetID = (bypassTargetID == nil)
            ? policy.preferredStageTarget(for: tracked, stages: stages)
            : nil
        let displayActiveID = resolvedDisplayKey(for: tracked).flatMap { activeStageID(forDisplayKey: $0) } ?? activeStageID
        guard let targetID = bypassTargetID ?? routedTargetID ?? remembered?.stageIDs.first ?? displayActiveID,
              let targetIdx = stages.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
        try stageStore.assignWindow(record, toStageID: targetID, zIndex: nil)
        let isTargetVisibleOnWindowDisplay = (targetID == displayActiveID)
            || (activeStageIDByDisplay.values.contains(targetID) && isStageVisibleForWindow(stages[targetIdx], tracked: tracked))
        if tracked.isFocused && isTargetVisibleOnWindowDisplay {
            stages[targetIdx].recordFocus(tracked.windowID, displayKey: tracked.displayStableKey, timestamp: timestamp)
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )
        eventsSubject.send(.stagesUpdated(stages))

        // Real App Routing execution (P1-6): when a routing rule directs a newly created window
        // to an inactive Stage, either follow to that Stage or stash the window out of the active Stage.
        if let routedTargetID, !isTargetVisibleOnWindowDisplay {
            if followOnRuleRoute {
                let routedWID = tracked.windowID
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let scope = self.recommendedWindowFocusSwitchScope(forWindowID: routedWID, inStageID: routedTargetID)
                    _ = try? await self.switchToStage(routedTargetID, scope: scope, reason: .userAction)
                }
            } else {
                // Ensure LiveWindowVisibilityController knows which windows remain visible on active Stage(s)
                // plus the routed window's PID so apps sharing windows across stages are minimized per-window
                // instead of hiding the entire active application.
                var activeVisibleWindowIDs = activeVisibleWindowIDsAcrossDisplays()
                activeVisibleWindowIDs.remove(tracked.windowID)
                syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDs)

                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: tracked.displayStableKey ?? stages[targetIdx].primaryDisplayKey
                )
                let req = StashWindowRequest(
                    windowID: tracked.windowID,
                    pid: tracked.pid,
                    bundleIdentifier: tracked.bundleIdentifier,
                    stageID: routedTargetID,
                    displayUUID: displayUUID,
                    originalFrame: PersistedRect(tracked.frame)
                )
                _ = try? windowStash.stashWindows([req])
            }
        }
    }

    /// Drops window IDs that no longer exist in WindowServer (closed apps, helper windows, stale journal entries).
    /// `liveWindowIDs` must include windows of hidden apps / other Spaces so stashed windows are never pruned.
    @discardableResult
    public func pruneWindows(notIn liveWindowIDs: Set<WindowID>) throws -> Int {
        guard !liveWindowIDs.isEmpty else { return 0 }
        let timestamp = now()
        var removed = 0
        for idx in stages.indices {
            let stale = stages[idx].windows.filter { !liveWindowIDs.contains($0) }
            guard !stale.isEmpty else { continue }
            let sid = stages[idx].id
            for wid in stale where stages[idx].removeWindow(wid, timestamp: timestamp) {
                showInAllStagesWindowIDs.remove(wid)
                fullscreenDetachedOriginStageByWindowID.removeValue(forKey: wid)
                try stageStore.removeWindow(windowID: wid, fromStageID: sid)
                removed += 1
            }
            try stageStore.updateFocusAndZOrder(
                stageID: sid,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }
        if removed > 0 {
            eventsSubject.send(.stagesUpdated(stages))
        }
        return removed
    }

    @discardableResult
    public func purgeSelfApplicationWindows() throws -> Int {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let timestamp = now()
        var removed = 0
        for idx in stages.indices {
            let selfOwned = stages[idx].windows.filter { wid in
                guard let rec = stages[idx].windowRecords[wid] else { return false }
                return rec.pid == selfPID || rec.bundleIdentifier.lowercased() == "com.openstage.macos"
            }
            guard !selfOwned.isEmpty else { continue }
            let sid = stages[idx].id
            for wid in selfOwned where stages[idx].removeWindow(wid, timestamp: timestamp) {
                try stageStore.removeWindow(windowID: wid, fromStageID: sid)
                removed += 1
            }
            try stageStore.updateFocusAndZOrder(
                stageID: sid,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }
        if removed > 0 {
            eventsSubject.send(.stagesUpdated(stages))
        }
        return removed
    }

    private func handleWindowClosed(_ windowID: WindowID) throws {
        let timestamp = now()
        showInAllStagesWindowIDs.remove(windowID)
        fullscreenDetachedOriginStageByWindowID.removeValue(forKey: windowID)
        var removedAny = false

        for idx in stages.indices {
            if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                let sid = stages[idx].id
                try stageStore.removeWindow(windowID: windowID, fromStageID: sid)
                try stageStore.updateFocusAndZOrder(
                    stageID: sid,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
                removedAny = true
            }
        }

        if removedAny {
            eventsSubject.send(.stagesUpdated(stages))
        }
    }

    private func handleFocusedWindowChanged(_ windowID: WindowID?) throws {
        guard let windowID else { return }
        let tracked = windowTracker.window(for: windowID)
        guard let activeIdx = visibleActiveStageIndex(for: windowID, tracked: tracked) else {
            return
        }

        let targetStageID = stages[activeIdx].id
        let displayKey = tracked?.displayStableKey
            ?? stages[activeIdx].windowRecords[windowID]?.displayKey
        stages[activeIdx].recordFocus(windowID, displayKey: displayKey, timestamp: now())
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[activeIdx].focusedWindowID,
            zOrderWindowIDs: stages[activeIdx].zOrderWindowIDs
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    // MARK: - App Routing Bypass (Switcher Open in Stage)

    /// Temporarily bypasses App Routing rules for the next newly opened window of `bundleIdentifier`
    /// so apps launched or reopened via Switcher `Open in <Stage>` land in `targetStageID`.
    public func suppressAppRouting(
        forBundleIdentifier bundleIdentifier: String,
        targetStageID: StageID,
        duration: TimeInterval = 12.0
    ) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        appRoutingBypassByBundleID[normalized] = (
            stageID: targetStageID,
            expiresAt: now().addingTimeInterval(max(0.5, duration))
        )
    }

    private func consumeAppRoutingBypassStageID(for tracked: TrackedWindow, at timestamp: Date) -> StageID? {
        guard let bundleID = tracked.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !bundleID.isEmpty,
              let entry = appRoutingBypassByBundleID[bundleID] else {
            return nil
        }
        appRoutingBypassByBundleID.removeValue(forKey: bundleID)
        guard timestamp <= entry.expiresAt,
              stages.contains(where: { $0.id == entry.stageID }) else {
            return nil
        }
        return entry.stageID
    }

    // MARK: - Helpers

    private func buildIdentityRecord(
        windowID: WindowID,
        tracked: TrackedWindow?,
        cached: WindowIdentityRecord?,
        stage: Stage
    ) -> WindowIdentityRecord {
        if let tracked {
            return Stage.identityRecord(from: tracked)
        }
        if let cached {
            return cached
        }
        return WindowIdentityRecord(
            windowID: windowID,
            pid: 0,
            bundleIdentifier: "",
            displayKey: stage.primaryDisplayKey
        )
    }

    private func isWindowOnPinnedDisplay(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord?,
        monitors: [MonitorSnapshot]? = nil
    ) -> Bool {
        let resolvedMonitors = monitors ?? topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = resolvedMonitors.first(where: { $0.displayID == displayID }),
           matched.isPinned {
            return true
        }
        if let displayKey = tracked?.displayStableKey ?? record?.displayKey,
           let matched = resolvedMonitors.first(where: { $0.stableKey == displayKey }),
           matched.isPinned {
            return true
        }
        return false
    }

    private func isEligibleForVisibilityTransition(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord
    ) -> Bool {
        if tracked?.isFullscreen == true || record.isNativeFullScreen {
            return false
        }
        if tracked?.isMinimized == true || record.isMinimized {
            return false
        }
        return nativeSpaceCoordinator.isWindowEligibleForStageStash(record)
    }

    private func activeNonMirroredMonitors() -> [MonitorSnapshot] {
        let monitors = topologyProvider.connectedMonitors()
        let nonMirrored = monitors.filter { !$0.isMirrored }
        return nonMirrored.isEmpty ? monitors : nonMirrored
    }

    private func resolvedWindowDisplayKey(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord?,
        stage: Stage?
    ) -> String? {
        if let key = tracked?.displayStableKey, !key.isEmpty {
            return key
        }
        if let did = tracked?.displayID,
           let matched = topologyProvider.connectedMonitors().first(where: { $0.displayID == did }) {
            return matched.stableKey
        }
        if let key = record?.displayKey, !key.isEmpty {
            return key
        }
        return stage?.primaryDisplayKey ?? primaryDisplayStableKey()
    }

    private func primaryDisplayStableKey() -> String? {
        let monitors = topologyProvider.connectedMonitors()
        return (monitors.first(where: { $0.isMain }) ?? monitors.first)?.stableKey
    }

    private func resolveDisplayUUID(
        for tracked: TrackedWindow?,
        fallbackDisplayKey: String?
    ) -> String? {
        let monitors = topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = monitors.first(where: { $0.displayID == displayID }) {
            return matched.fingerprint.displayUUID
        }
        if let stableKey = tracked?.displayStableKey ?? fallbackDisplayKey,
           let matched = monitors.first(where: { $0.stableKey == stableKey }) {
            return matched.fingerprint.displayUUID
        }
        if let displayID = tracked?.displayID,
           let bridged = spaceBridge.displayIdentifier(for: displayID) {
            return bridged
        }
        return (monitors.first(where: { $0.isMain }) ?? monitors.first)?.fingerprint.displayUUID
    }
}
