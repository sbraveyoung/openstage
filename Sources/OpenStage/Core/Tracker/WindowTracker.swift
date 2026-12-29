import AppKit
import OpenStagePersistence
import OpenStageSystem
import Combine
import Foundation
import Observation
import os

private struct WorkspaceObserverBox: @unchecked Sendable {
    let rawValue: NSObjectProtocol
}

private struct CancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct KeyValueObservationBox: @unchecked Sendable {
    let rawValue: NSKeyValueObservation
}

private final class TrackerResources: @unchecked Sendable {
    private struct State: Sendable {
        var inventoryStreamTask: Task<Void, Never>?
        var axEventsTask: Task<Void, Never>?
        var recoveryTask: Task<Void, Never>?
        var topologyRefreshTask: Task<Void, Never>?
        var unattachedReconcileTask: Task<Void, Never>?
        var kvoReconcileTask: Task<Void, Never>?
        var topologyCancellable: CancellableBox?
        var runningAppsObservation: KeyValueObservationBox?
        var launchObserver: WorkspaceObserverBox?
        var terminateObserver: WorkspaceObserverBox?
        var activateObserver: WorkspaceObserverBox?
        var unhideObserver: WorkspaceObserverBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTasks(
        inventoryStreamTask: Task<Void, Never>?,
        axEventsTask: Task<Void, Never>?,
        topologyCancellable: CancellableBox?
    ) {
        let old = lock.withLock { state -> (Task<Void, Never>?, Task<Void, Never>?, CancellableBox?, Task<Void, Never>?) in
            let prev = (state.inventoryStreamTask, state.axEventsTask, state.topologyCancellable, state.topologyRefreshTask)
            state.inventoryStreamTask = inventoryStreamTask
            state.axEventsTask = axEventsTask
            state.topologyCancellable = topologyCancellable
            state.topologyRefreshTask = nil
            return prev
        }
        old.0?.cancel()
        old.1?.cancel()
        old.2?.rawValue.cancel()
        old.3?.cancel()
    }

    func setTopologyRefreshTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.topologyRefreshTask
            state.topologyRefreshTask = task
            return prev
        }
        old?.cancel()
    }

    func currentTopologyRefreshTask() -> Task<Void, Never>? {
        lock.withLock { $0.topologyRefreshTask }
    }

    func setRecoveryTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.recoveryTask
            state.recoveryTask = task
            return prev
        }
        old?.cancel()
    }

    func currentRecoveryTask() -> Task<Void, Never>? {
        lock.withLock { $0.recoveryTask }
    }

    func setObservers(
        launch: NSObjectProtocol?,
        terminate: NSObjectProtocol?,
        activate: NSObjectProtocol? = nil,
        unhide: NSObjectProtocol? = nil
    ) {
        let wrappedLaunch = launch.map(WorkspaceObserverBox.init(rawValue:))
        let wrappedTerminate = terminate.map(WorkspaceObserverBox.init(rawValue:))
        let wrappedActivate = activate.map(WorkspaceObserverBox.init(rawValue:))
        let wrappedUnhide = unhide.map(WorkspaceObserverBox.init(rawValue:))
        let old = lock.withLock { state -> (WorkspaceObserverBox?, WorkspaceObserverBox?, WorkspaceObserverBox?, WorkspaceObserverBox?) in
            let prev = (state.launchObserver, state.terminateObserver, state.activateObserver, state.unhideObserver)
            state.launchObserver = wrappedLaunch
            state.terminateObserver = wrappedTerminate
            state.activateObserver = wrappedActivate
            state.unhideObserver = wrappedUnhide
            return prev
        }
        if let prevLaunch = old.0 {
            NSWorkspace.shared.notificationCenter.removeObserver(prevLaunch.rawValue)
        }
        if let prevTerm = old.1 {
            NSWorkspace.shared.notificationCenter.removeObserver(prevTerm.rawValue)
        }
        if let prevActivate = old.2 {
            NSWorkspace.shared.notificationCenter.removeObserver(prevActivate.rawValue)
        }
        if let prevUnhide = old.3 {
            NSWorkspace.shared.notificationCenter.removeObserver(prevUnhide.rawValue)
        }
    }

    func setUnattachedReconcileTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.unattachedReconcileTask
            state.unattachedReconcileTask = task
            return prev
        }
        old?.cancel()
    }

    func setKVOReconcileTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.kvoReconcileTask
            state.kvoReconcileTask = task
            return prev
        }
        old?.cancel()
    }

    func setRunningAppsObservation(_ observation: KeyValueObservationBox?) {
        let old = lock.withLock { state -> KeyValueObservationBox? in
            let prev = state.runningAppsObservation
            state.runningAppsObservation = observation
            return prev
        }
        old?.rawValue.invalidate()
    }

    func cancelAndCleanup() {
        let resources = lock.withLock { state -> State in
            let current = state
            state = State()
            return current
        }
        resources.inventoryStreamTask?.cancel()
        resources.axEventsTask?.cancel()
        resources.recoveryTask?.cancel()
        resources.topologyRefreshTask?.cancel()
        resources.unattachedReconcileTask?.cancel()
        resources.kvoReconcileTask?.cancel()
        resources.topologyCancellable?.rawValue.cancel()
        resources.runningAppsObservation?.rawValue.invalidate()
        if let launch = resources.launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(launch.rawValue)
        }
        if let terminate = resources.terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminate.rawValue)
        }
        if let activate = resources.activateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activate.rawValue)
        }
        if let unhide = resources.unhideObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(unhide.rawValue)
        }
    }
}

/// `@MainActor @Observable` facade exposing live tracked windows, Combine publishers,
/// AX observer wiring, topology updates, and Accessibility permission loss/recovery handling.
@MainActor
@Observable
public final class WindowTracker {
    public static let defaultUnattachedReconcileInterval: Duration = .seconds(30)

    public private(set) var windows: [TrackedWindow] = []
    public private(set) var focusedWindowID: WindowID?
    public private(set) var isTracking: Bool = false
    public private(set) var isPausedForPermissionLoss: Bool = false
    @ObservationIgnored
    public var onProcessTerminated: (@MainActor (pid_t) -> Void)?

    @ObservationIgnored
    public let coordinator: WindowInventoryCoordinator
    @ObservationIgnored
    private let observerAuthority: AXObserverLifecycleAuthority
    @ObservationIgnored
    private let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    private let appProvider: any RunningApplicationProviding
    @ObservationIgnored
    private let permissionsManager: PermissionsManager?
    @ObservationIgnored
    private let observeWorkspaceNotifications: Bool
    @ObservationIgnored
    private let unattachedReconcileInterval: Duration
    @ObservationIgnored
    internal var kvoReconcileDebounce: Duration = .milliseconds(250)
    @ObservationIgnored
    internal private(set) var kvoReconcileExecutionCount: Int = 0

    @ObservationIgnored
    private let windowsSubject = CurrentValueSubject<[TrackedWindow], Never>([])
    @ObservationIgnored
    private let eventsSubject = PassthroughSubject<WindowInventoryEvent, Never>()
    @ObservationIgnored
    private let resources = TrackerResources()
    @ObservationIgnored
    private var appliedSequence: UInt64 = 0
    @ObservationIgnored
    private var trackingEpoch: UInt64 = 0
    @ObservationIgnored
    private var windowsByID: [WindowID: TrackedWindow] = [:]
    @ObservationIgnored
    private var lastEmptyReconcileUptimeByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    private let attachedWindowlessBackoffSeconds: TimeInterval = 30.0

    public var windowsPublisher: AnyPublisher<[TrackedWindow], Never> {
        windowsSubject.eraseToAnyPublisher()
    }

    public var eventsPublisher: AnyPublisher<WindowInventoryEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    public init(
        coordinator: WindowInventoryCoordinator,
        observerAuthority: AXObserverLifecycleAuthority,
        topologyProvider: any DisplayTopologyProviding,
        appProvider: any RunningApplicationProviding = LiveRunningApplicationProvider(),
        permissionsManager: PermissionsManager? = nil,
        observeWorkspaceNotifications: Bool = true,
        unattachedReconcileInterval: Duration = WindowTracker.defaultUnattachedReconcileInterval
    ) {
        self.coordinator = coordinator
        self.observerAuthority = observerAuthority
        self.topologyProvider = topologyProvider
        self.appProvider = appProvider
        self.permissionsManager = permissionsManager
        self.observeWorkspaceNotifications = observeWorkspaceNotifications
        self.unattachedReconcileInterval = unattachedReconcileInterval

        installPermissionHooks()
    }

    deinit {
        resources.cancelAndCleanup()
    }

    public func start() async {
        guard !isTracking else { return }
        trackingEpoch &+= 1
        isTracking = true

        let inventoryStream = await coordinator.subscribeSequencedEvents()
        let inventoryTask = Task { @MainActor [weak self] in
            for await (sequence, event) in inventoryStream {
                self?.applyInventoryEvent(event, sequence: sequence)
            }
        }

        let axStream = observerAuthority.subscribeEvents()
        let axTask = Task { [weak self] in
            for await event in axStream {
                await self?.coordinator.handleAXEvent(event)
            }
        }

        let cancellable = Self.subscribeTopology(
            provider: topologyProvider,
            resources: resources,
            tracker: self
        )

        resources.setTasks(
            inventoryStreamTask: inventoryTask,
            axEventsTask: axTask,
            topologyCancellable: cancellable
        )

        if observeWorkspaceNotifications {
            installWorkspaceObservers()
        }

        if let permissionsManager, permissionsManager.snapshot.accessibility != .granted {
            isPausedForPermissionLoss = true
            return
        }

        isPausedForPermissionLoss = false
        await attachRunningApplicationsAndRefresh()
    }

    public func stop() async {
        guard isTracking else { return }
        trackingEpoch &+= 1
        isTracking = false
        lastEmptyReconcileUptimeByPID.removeAll()
        resources.cancelAndCleanup()
        await observerAuthority.detachAll()
    }

    @discardableResult
    public func refreshAll() async -> [TrackedWindow] {
        guard !isPausedForPermissionLoss else { return windows }
        lastEmptyReconcileUptimeByPID.removeAll()
        if isTracking {
            let startEpoch = trackingEpoch
            let attached = observerAuthority.attachedPIDs()
            let regularApps = appProvider.runningApplications().filter(\.isRegularActivationPolicy)
            for app in regularApps where !attached.contains(app.pid) {
                guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
                    break
                }
                try? await observerAuthority.attach(pid: app.pid)
            }
        }
        let result = await coordinator.refreshAllWithSequence()
        applySnapshot(result.windows, sequence: result.sequence)
        return result.windows
    }

    public func reconcileUnattachedRegularApplications(includeAttachedWindowless: Bool = true) async {
        guard isTracking, !isPausedForPermissionLoss else { return }
        let startEpoch = trackingEpoch
        let attached = observerAuthority.attachedPIDs()
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let regularApps = appProvider.regularRunningApplications().filter {
            $0.pid != selfPID
                && $0.bundleIdentifier?.lowercased() != "com.openstage.macos"
        }
        for app in regularApps {
            let isAttached = attached.contains(app.pid)
            let hasNoWindows = windows(for: app.pid).isEmpty
            if !hasNoWindows {
                lastEmptyReconcileUptimeByPID.removeValue(forKey: app.pid)
            }
            guard !isAttached || hasNoWindows else { continue }
            if isAttached && hasNoWindows && !includeAttachedWindowless {
                let nowUptime = ProcessInfo.processInfo.systemUptime
                if nowUptime - (lastEmptyReconcileUptimeByPID[app.pid] ?? -.infinity) < attachedWindowlessBackoffSeconds {
                    continue
                }
                lastEmptyReconcileUptimeByPID[app.pid] = nowUptime
            }
            guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
                return
            }
            if !isAttached {
                try? await observerAuthority.attach(pid: app.pid)
                guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
                    return
                }
            }
            await refresh(pid: app.pid)
        }
    }

    public func refreshNow() async {
        guard isTracking, !isPausedForPermissionLoss else { return }
        await attachRunningApplicationsAndRefresh()
    }

    /// Populates `windows` from a WindowServer fallback snapshot when live app startup has no
    /// AX-tracked windows yet (e.g. before Accessibility is granted or on first stage creation).
    public func seedFallbackSnapshotIfEmpty(_ fallbackWindows: [TrackedWindow]) {
        guard windows.isEmpty, !fallbackWindows.isEmpty else { return }
        let sorted = fallbackWindows.sorted { lhs, rhs in
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            return lhs.windowID.rawValue < rhs.windowID.rawValue
        }
        applySnapshotState(sorted)
        eventsSubject.send(.snapshotUpdated(sorted))
    }

    public func refresh(pid: pid_t) async {
        guard !isPausedForPermissionLoss else { return }
        let result = await coordinator.refreshWithSequence(pid: pid)
        applySnapshot(result.windows, sequence: result.sequence)
    }

    public func refreshFocusedWindowTitleIfStale(
        windowID: WindowID,
        pid: pid_t,
        staleThresholdSeconds: TimeInterval = 3.0
    ) async {
        guard !isPausedForPermissionLoss else { return }
        if let updated = await coordinator.refreshFocusedWindowTitleIfStale(
            windowID: windowID,
            pid: pid,
            staleThresholdSeconds: staleThresholdSeconds
        ) {
            windowsByID[updated.windowID] = updated
            if let idx = windows.firstIndex(where: { $0.windowID == updated.windowID }) {
                windows[idx] = updated
            }
        }
    }

    public func window(for id: WindowID) -> TrackedWindow? {
        windowsByID[id]
    }

    public func markApplicationsUnhidden(pids: Set<pid_t>) {
        guard !pids.isEmpty else { return }
        var changed = false
        let updated = windows.map { win -> TrackedWindow in
            guard pids.contains(win.pid), win.isHiddenByApp else { return win }
            changed = true
            return TrackedWindow(
                windowID: win.windowID,
                pid: win.pid,
                bundleIdentifier: win.bundleIdentifier,
                appName: win.appName,
                title: win.title,
                frame: win.frame,
                displayStableKey: win.displayStableKey,
                displayID: win.displayID,
                isMinimized: win.isMinimized,
                isFocused: win.isFocused,
                isMain: win.isMain,
                isFullscreen: win.isFullscreen,
                isHiddenByApp: false,
                fingerprint: win.fingerprint,
                lastSeenAt: win.lastSeenAt,
                documentURL: win.documentURL,
                processLaunchDate: win.processLaunchDate
            )
        }
        if changed {
            applySnapshotState(updated)
            eventsSubject.send(.snapshotUpdated(updated))
        }
        Task { [coordinator] in
            await coordinator.markApplicationsUnhidden(pids: pids)
        }
    }

    public func recordAppliedFrame(_ frame: CGRect, for windowID: WindowID, emitSnapshotEvent: Bool = true) {
        var changed = false
        let updated = windows.map { win -> TrackedWindow in
            guard win.windowID == windowID, win.frame != frame else { return win }
            changed = true
            return TrackedWindow(
                windowID: win.windowID,
                pid: win.pid,
                bundleIdentifier: win.bundleIdentifier,
                appName: win.appName,
                title: win.title,
                frame: frame,
                displayStableKey: win.displayStableKey,
                displayID: win.displayID,
                isMinimized: win.isMinimized,
                isFocused: win.isFocused,
                isMain: win.isMain,
                isFullscreen: win.isFullscreen,
                isHiddenByApp: win.isHiddenByApp,
                fingerprint: win.fingerprint,
                lastSeenAt: win.lastSeenAt,
                documentURL: win.documentURL,
                processLaunchDate: win.processLaunchDate
            )
        }
        if changed {
            applySnapshotState(updated)
            if emitSnapshotEvent {
                eventsSubject.send(.snapshotUpdated(updated))
            }
        }
        Task { [coordinator] in
            await coordinator.recordAppliedFrame(frame, for: windowID)
        }
    }

    public func windows(for pid: pid_t) -> [TrackedWindow] {
        windows.filter { $0.pid == pid }
    }

    public func windows(onDisplayStableKey stableKey: String) -> [TrackedWindow] {
        windows.filter { $0.displayStableKey == stableKey }
    }

    public func handleAccessibilityLost() async {
        trackingEpoch &+= 1
        isPausedForPermissionLoss = true
        await observerAuthority.detachAll()
        await coordinator.resetForPermissionLoss()
    }

    public func handleAccessibilityRecovered() async {
        isPausedForPermissionLoss = false
        guard isTracking else { return }
        await attachRunningApplicationsAndRefresh()
    }

    public func waitForPendingRecovery() async {
        await resources.currentRecoveryTask()?.value
    }

    public func waitForPendingTopologyRefresh() async {
        while let task = resources.currentTopologyRefreshTask() {
            await task.value
            let latest = resources.currentTopologyRefreshTask()
            if latest == nil || latest == task {
                break
            }
        }
    }

    private nonisolated static func subscribeTopology(
        provider: any DisplayTopologyProviding,
        resources: TrackerResources,
        tracker: WindowTracker
    ) -> CancellableBox {
        let cancellable = provider.topologyPublisher
            .dropFirst()
            .sink { [weak tracker, resources] _ in
                let refreshTask = Task { @MainActor [weak tracker] in
                    guard !Task.isCancelled else { return }
                    await tracker?.handleTopologyChanged()
                }
                resources.setTopologyRefreshTask(refreshTask)
            }
        return CancellableBox(rawValue: cancellable)
    }

    private nonisolated static func observeRunningApplications(
        tracker: WindowTracker
    ) -> KeyValueObservationBox {
        let observation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak tracker] _, _ in
            Task { @MainActor [weak tracker] in
                tracker?.handleRunningApplicationsChanged()
            }
        }
        return KeyValueObservationBox(rawValue: observation)
    }

    internal func handleRunningApplicationsChanged() {
        guard isTracking, !isPausedForPermissionLoss else { return }
        let debounce = kvoReconcileDebounce
        let startEpoch = trackingEpoch
        let task = Task { @MainActor [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard let self,
                  self.isTracking,
                  !self.isPausedForPermissionLoss,
                  self.trackingEpoch == startEpoch,
                  !Task.isCancelled else {
                return
            }
            self.kvoReconcileExecutionCount += 1
            await self.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
        }
        resources.setKVOReconcileTask(task)
    }

    private func handleTopologyChanged() async {
        let startEpoch = trackingEpoch
        guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled else { return }
        let result = await coordinator.refreshDisplayAssignmentsWithSequence()
        guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else { return }
        applySnapshot(result.windows, sequence: result.sequence)
    }

    private func attachRunningApplicationsAndRefresh() async {
        let startEpoch = trackingEpoch
        guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled else { return }

        let regularApps = appProvider.runningApplications().filter(\.isRegularActivationPolicy)
        for app in regularApps {
            guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
                return
            }
            try? await observerAuthority.attach(pid: app.pid)
            if !isTracking || isPausedForPermissionLoss || Task.isCancelled || trackingEpoch != startEpoch {
                await observerAuthority.detach(pid: app.pid)
                return
            }
        }

        guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
            return
        }
        let result = await coordinator.refreshAllWithSequence()
        guard isTracking, !isPausedForPermissionLoss, !Task.isCancelled, trackingEpoch == startEpoch else {
            return
        }
        applySnapshot(result.windows, sequence: result.sequence)
    }

    private func installPermissionHooks() {
        guard let permissionsManager else { return }

        let previousInitiallyGranted = permissionsManager.onAccessibilityInitiallyGranted
        permissionsManager.onAccessibilityInitiallyGranted = { [weak self] in
            previousInitiallyGranted?()
            let task = Task<Void, Never> { @MainActor [weak self] in
                await self?.handleAccessibilityRecovered()
            }
            self?.resources.setRecoveryTask(task)
        }

        let previousLost = permissionsManager.onAccessibilityLost
        permissionsManager.onAccessibilityLost = { [weak self] in
            previousLost?()
            let task = Task<Void, Never> { @MainActor [weak self] in
                await self?.handleAccessibilityLost()
            }
            self?.resources.setRecoveryTask(task)
        }

        let previousRecovered = permissionsManager.onAccessibilityRecovered
        permissionsManager.onAccessibilityRecovered = { [weak self] in
            previousRecovered?()
            let task = Task<Void, Never> { @MainActor [weak self] in
                await self?.handleAccessibilityRecovered()
            }
            self?.resources.setRecoveryTask(task)
        }
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let launchToken = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  app.bundleIdentifier?.lowercased() != "com.openstage.macos" else {
                return
            }
            let pid = app.processIdentifier
            LiveRunningApplicationProvider.evictCachedMetadata(forPID: pid)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastEmptyReconcileUptimeByPID.removeValue(forKey: pid)
                let startEpoch = self.trackingEpoch
                for delayMs in [0, 400, 1000, 1500, 2500] {
                    if delayMs > 0 {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                    }
                    guard self.isTracking,
                          !self.isPausedForPermissionLoss,
                          self.trackingEpoch == startEpoch,
                          !Task.isCancelled else {
                        return
                    }
                    guard self.appProvider.application(for: pid)?.isRegularActivationPolicy == true else {
                        continue
                    }
                    if !self.observerAuthority.attachedPIDs().contains(pid) {
                        try? await self.observerAuthority.attach(pid: pid)
                    }
                    guard self.isTracking,
                          !self.isPausedForPermissionLoss,
                          self.trackingEpoch == startEpoch else {
                        return
                    }
                    await self.refresh(pid: pid)
                    if self.observerAuthority.attachedPIDs().contains(pid) && !self.windows(for: pid).isEmpty {
                        break
                    }
                }
            }
        }

        let ensureAttachedOnWake: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  app.bundleIdentifier?.lowercased() != "com.openstage.macos" else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                guard let self,
                      self.isTracking,
                      !self.isPausedForPermissionLoss else { return }
                self.lastEmptyReconcileUptimeByPID.removeValue(forKey: pid)
                if !self.observerAuthority.attachedPIDs().contains(pid) || self.windows(for: pid).isEmpty {
                    let startEpoch = self.trackingEpoch
                    try? await self.observerAuthority.attach(pid: pid)
                    guard self.isTracking,
                          !self.isPausedForPermissionLoss,
                          self.trackingEpoch == startEpoch else { return }
                    await self.refresh(pid: pid)
                }
            }
        }
        let activateToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main,
            using: ensureAttachedOnWake
        )
        let unhideToken = center.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main,
            using: ensureAttachedOnWake
        )

        let terminateToken = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            LiveRunningApplicationProvider.evictCachedMetadata(forPID: pid)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastEmptyReconcileUptimeByPID.removeValue(forKey: pid)
                var running = Set(self.appProvider.runningApplications().map(\.pid))
                running.remove(pid)
                await self.observerAuthority.reapTerminatedPIDs(runningPIDs: running)
                await self.coordinator.refresh(pid: pid)
                self.onProcessTerminated?(pid)
            }
        }

        resources.setObservers(
            launch: launchToken,
            terminate: terminateToken,
            activate: activateToken,
            unhide: unhideToken
        )
        resources.setRunningAppsObservation(Self.observeRunningApplications(tracker: self))

        let interval = unattachedReconcileInterval
        let tolerance: Duration? = interval >= .seconds(10) ? .seconds(5) : nil
        let reconcileTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let tolerance {
                    try? await Task.sleep(for: interval, tolerance: tolerance)
                } else {
                    try? await Task.sleep(for: interval)
                }
                guard let self, !Task.isCancelled, self.isTracking else { break }
                await self.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
            }
        }
        resources.setUnattachedReconcileTask(reconcileTask)
    }

    private func applyInventoryEvent(_ event: WindowInventoryEvent, sequence: UInt64) {
        if sequence > appliedSequence {
            appliedSequence = sequence
            switch event {
            case let .snapshotUpdated(updated):
                applySnapshotState(updated)
            case let .focusedWindowChanged(windowID):
                focusedWindowID = windowID
            case .windowAdded, .windowUpdated, .windowClosed:
                break
            }
        }
        eventsSubject.send(event)
    }

    private func applySnapshot(_ updated: [TrackedWindow], sequence: UInt64) {
        guard sequence >= appliedSequence else { return }
        appliedSequence = sequence
        applySnapshotState(updated)
    }

    private func applySnapshotState(_ updated: [TrackedWindow]) {
        if windows != updated {
            windows = updated
            windowsByID = Dictionary(
                updated.map { ($0.windowID, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            windowsSubject.send(updated)
        } else if windowsByID.count != updated.count {
            windowsByID = Dictionary(
                updated.map { ($0.windowID, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
        }
        focusedWindowID = updated.first(where: \.isFocused)?.windowID
    }
}
