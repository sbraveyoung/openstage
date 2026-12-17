import AppKit
import Combine
import Foundation
import Observation
import os

public enum AccessibilityRecoveryState: Sendable, Equatable {
    case awaitingInitialGrant
    case healthy
    case lostAwaitingRecovery(since: Date)
    case recovered(at: Date)
}

private struct ObserverToken: @unchecked Sendable {
    let rawValue: NSObjectProtocol
}

private final class MonitoringResources: @unchecked Sendable {
    private struct State: Sendable {
        var task: Task<Void, Never>?
        var observer: ObserverToken?
        var appActiveObserver: ObserverToken?
        var wakeObserver: ObserverToken?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTask(_ task: Task<Void, Never>?) {
        let previous = lock.withLock { state -> Task<Void, Never>? in
            let old = state.task
            state.task = task
            return old
        }
        previous?.cancel()
    }

    func setObserver(_ observer: NSObjectProtocol?) {
        let wrapped = observer.map(ObserverToken.init(rawValue:))
        let previous = lock.withLock { state -> ObserverToken? in
            let old = state.observer
            state.observer = wrapped
            return old
        }
        if let previous {
            DistributedNotificationCenter.default().removeObserver(previous.rawValue)
        }
    }

    func setAppActiveObserver(_ observer: NSObjectProtocol?) {
        let wrapped = observer.map(ObserverToken.init(rawValue:))
        let previous = lock.withLock { state -> ObserverToken? in
            let old = state.appActiveObserver
            state.appActiveObserver = wrapped
            return old
        }
        if let previous {
            NotificationCenter.default.removeObserver(previous.rawValue)
        }
    }

    func setWakeObserver(_ observer: NSObjectProtocol?) {
        let wrapped = observer.map(ObserverToken.init(rawValue:))
        let previous = lock.withLock { state -> ObserverToken? in
            let old = state.wakeObserver
            state.wakeObserver = wrapped
            return old
        }
        if let previous {
            NSWorkspace.shared.notificationCenter.removeObserver(previous.rawValue)
        }
    }

    var hasTask: Bool {
        lock.withLock { $0.task != nil }
    }

    var hasObserver: Bool {
        lock.withLock { $0.observer != nil }
    }

    var hasAppActiveObserver: Bool {
        lock.withLock { $0.appActiveObserver != nil }
    }

    var hasWakeObserver: Bool {
        lock.withLock { $0.wakeObserver != nil }
    }

    func cancelAndCleanup() {
        let (task, observer, appActiveObserver, wakeObserver) = lock.withLock { state -> (Task<Void, Never>?, ObserverToken?, ObserverToken?, ObserverToken?) in
            let existing = (state.task, state.observer, state.appActiveObserver, state.wakeObserver)
            state.task = nil
            state.observer = nil
            state.appActiveObserver = nil
            state.wakeObserver = nil
            return existing
        }
        task?.cancel()
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer.rawValue)
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver.rawValue)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver.rawValue)
        }
    }
}

/// Manages TCC permission checks, onboarding prompts, and hot-recovery when Accessibility trust
/// is revoked and re-granted while OpenStage is running.
@MainActor
@Observable
public final class PermissionsManager {
    public private(set) var snapshot: TCCPermissionSnapshot
    public private(set) var accessibilityRecoveryState: AccessibilityRecoveryState
    public private(set) var isMonitoring: Bool = false
    public private(set) var lastCheckDate: Date?
    public private(set) var currentPollingInterval: Duration

    public var onAccessibilityInitiallyGranted: (@MainActor () -> Void)?
    public var onAccessibilityLost: (@MainActor () -> Void)?
    public var onAccessibilityRecovered: (@MainActor () -> Void)?

    public let defaultAutomationTargetBundleID: String
    public let fastPollingInterval: Duration
    public let normalPollingInterval: Duration

    @ObservationIgnored
    public let checker: any TCCPermissionChecking
    @ObservationIgnored
    private let now: @Sendable () -> Date
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private let observeSystemNotifications: Bool
    @ObservationIgnored
    private let pausePollingWhenHealthy: Bool
    @ObservationIgnored
    public internal(set) var monitoringTickCount: Int = 0
    @ObservationIgnored
    public var isIdlePollingSuspended: Bool {
        isMonitoring && !monitoringResources.hasTask
    }
    private enum PendingEffect {
        case snapshot(TCCPermissionSnapshot)
        case accessibilityInitiallyGranted
        case accessibilityLost
        case accessibilityRecovered
    }

    @ObservationIgnored
    private let snapshotSubject: CurrentValueSubject<TCCPermissionSnapshot, Never>
    @ObservationIgnored
    private var hasEverBeenGrantedAccessibility = false
    @ObservationIgnored
    private let monitoringResources = MonitoringResources()
    @ObservationIgnored
    private var pendingEffects: [PendingEffect] = []
    @ObservationIgnored
    private var isDeliveringEffects = false
    @ObservationIgnored
    private var automationCheckGeneration: UInt64 = 0
    @ObservationIgnored
    private var appActiveBurstDeadline: Date?
    @ObservationIgnored
    private var inFlightAppActiveTask: Task<TCCPermissionSnapshot, Never>?
    @ObservationIgnored
    private var inFlightAppActiveTaskToken: UUID?
    @ObservationIgnored
    private var lastAppActiveRefresh: (timestamp: Date, snapshot: TCCPermissionSnapshot)?

    public var snapshotPublisher: AnyPublisher<TCCPermissionSnapshot, Never> {
        snapshotSubject.eraseToAnyPublisher()
    }

    public var accessibilityLostDuringSession: Bool {
        if case .lostAwaitingRecovery = accessibilityRecoveryState {
            return true
        }
        return false
    }

    public init(
        checker: any TCCPermissionChecking = LiveTCCPermissionChecker(),
        defaultAutomationTargetBundleID: String = "com.apple.systemevents",
        fastPollingInterval: Duration = .milliseconds(500),
        normalPollingInterval: Duration = .seconds(2),
        observeSystemNotifications: Bool = true,
        pausePollingWhenHealthy: Bool? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        self.checker = checker
        self.defaultAutomationTargetBundleID = defaultAutomationTargetBundleID
        self.fastPollingInterval = fastPollingInterval
        self.normalPollingInterval = normalPollingInterval
        self.observeSystemNotifications = observeSystemNotifications
        self.pausePollingWhenHealthy = pausePollingWhenHealthy ?? observeSystemNotifications
        self.now = now
        self.sleep = sleep

        let axGranted = checker.checkAccessibility(prompt: false)
        let screenGranted = checker.checkScreenRecording()
        let initialSnapshot = TCCPermissionSnapshot(
            accessibility: axGranted ? .granted : .notDetermined,
            screenRecording: screenGranted ? .granted : .notDetermined,
            automation: .notDetermined
        )
        self.snapshot = initialSnapshot
        self.snapshotSubject = CurrentValueSubject(initialSnapshot)
        if axGranted {
            self.hasEverBeenGrantedAccessibility = true
            self.accessibilityRecoveryState = .healthy
            self.currentPollingInterval = normalPollingInterval
        } else {
            self.accessibilityRecoveryState = .awaitingInitialGrant
            self.currentPollingInterval = fastPollingInterval
        }
    }

    deinit {
        monitoringResources.cancelAndCleanup()
    }

    @discardableResult
    public func refreshAll(includeAutomation: Bool = true) async -> TCCPermissionSnapshot {
        if includeAutomation, let deadline = appActiveBurstDeadline {
            if let inFlight = inFlightAppActiveTask {
                return await inFlight.value
            }
            if now() <= deadline, let cached = lastAppActiveRefresh {
                return cached.snapshot
            }
            appActiveBurstDeadline = nil
            lastAppActiveRefresh = nil
        }
        return await performRefreshAll(includeAutomation: includeAutomation)
    }

    private func performRefreshAll(includeAutomation: Bool) async -> TCCPermissionSnapshot {
        let automationStatus: TCCPermissionStatus
        if includeAutomation {
            automationCheckGeneration &+= 1
            let generation = automationCheckGeneration
            let checkedAutomationStatus = await checker.checkAutomation(
                bundleIdentifier: defaultAutomationTargetBundleID,
                prompt: false
            )
            if generation == automationCheckGeneration {
                automationStatus = checkedAutomationStatus
            } else {
                automationStatus = snapshot.automation
            }
        } else {
            automationStatus = snapshot.automation
        }

        let axGranted = checker.checkAccessibility(prompt: false)
        let screenGranted = checker.checkScreenRecording()
        let updated = TCCPermissionSnapshot(
            accessibility: axGranted ? .granted : (hasEverBeenGrantedAccessibility ? .denied : .notDetermined),
            screenRecording: screenGranted ? .granted : .notDetermined,
            automation: automationStatus
        )
        if !Task.isCancelled {
            applyUpdatedSnapshot(updated)
        }
        return updated
    }

    @discardableResult
    public func refreshSyncAccessibilityAndScreenRecording() -> TCCPermissionSnapshot {
        let axGranted = checker.checkAccessibility(prompt: false)
        let screenGranted = checker.checkScreenRecording()
        let updated = TCCPermissionSnapshot(
            accessibility: axGranted ? .granted : (hasEverBeenGrantedAccessibility ? .denied : .notDetermined),
            screenRecording: screenGranted ? .granted : .notDetermined,
            automation: snapshot.automation
        )
        applyUpdatedSnapshot(updated)
        return updated
    }

    @discardableResult
    public func requestAccessibilityPrompt() -> Bool {
        let granted = checker.checkAccessibility(prompt: true)
        _ = refreshSyncAccessibilityAndScreenRecording()
        return granted
    }

    @discardableResult
    public func requestScreenRecording() -> Bool {
        let granted = checker.requestScreenRecording()
        _ = refreshSyncAccessibilityAndScreenRecording()
        return granted
    }

    @discardableResult
    public func requestAutomation(bundleIdentifier: String? = nil) async -> TCCPermissionStatus {
        appActiveBurstDeadline = nil
        lastAppActiveRefresh = nil
        inFlightAppActiveTaskToken = nil
        inFlightAppActiveTask?.cancel()
        inFlightAppActiveTask = nil
        let target = bundleIdentifier ?? defaultAutomationTargetBundleID
        automationCheckGeneration &+= 1
        let generation = automationCheckGeneration
        let status = await checker.checkAutomation(bundleIdentifier: target, prompt: true)
        let axGranted = checker.checkAccessibility(prompt: false)
        let screenGranted = checker.checkScreenRecording()
        let automationStatus = (generation == automationCheckGeneration) ? status : snapshot.automation
        let updated = TCCPermissionSnapshot(
            accessibility: axGranted ? .granted : (hasEverBeenGrantedAccessibility ? .denied : .notDetermined),
            screenRecording: screenGranted ? .granted : .notDetermined,
            automation: automationStatus
        )
        if !Task.isCancelled {
            applyUpdatedSnapshot(updated)
        }
        return updated.automation
    }

    public func openSystemSettings(for kind: TCCPermissionKind) {
        checker.openSystemSettings(for: kind)
    }

    @discardableResult
    public func resetAndRefreshPermission(_ kind: TCCPermissionKind) async -> TCCPermissionSnapshot {
        appActiveBurstDeadline = nil
        lastAppActiveRefresh = nil
        inFlightAppActiveTaskToken = nil
        inFlightAppActiveTask?.cancel()
        inFlightAppActiveTask = nil
        let checker = self.checker
        _ = await Task.detached(priority: .userInitiated) {
            checker.resetTCCPermission(for: kind)
        }.value
        return await refreshAll(includeAutomation: true)
    }

    private var accessibilityNotificationRecheckTask: Task<Void, Never>?

    public func handleAccessibilityNotification() async {
        await refreshAll(includeAutomation: false)
        // macOS occasionally delivers `com.apple.accessibility.api` 100-250ms before
        // `AXIsProcessTrusted()` flips in the kernel; schedule a single delayed secondary recheck
        // using Task.sleep so we never hijack the monitoring polling loop's injected sleep clock.
        guard observeSystemNotifications else { return }
        accessibilityNotificationRecheckTask?.cancel()
        accessibilityNotificationRecheckTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            _ = await self?.refreshAll(includeAutomation: false)
        }
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        if observeSystemNotifications && !monitoringResources.hasObserver {
            let observer = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAccessibilityNotification()
                }
            }
            monitoringResources.setObserver(observer)
        }

        if observeSystemNotifications && !monitoringResources.hasAppActiveObserver {
            let appObserver = Self.makeAppActiveObserver(manager: self)
            monitoringResources.setAppActiveObserver(appObserver)
        }

        if observeSystemNotifications && !monitoringResources.hasWakeObserver {
            let wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    _ = await self?.refreshAll(includeAutomation: false)
                }
            }
            monitoringResources.setWakeObserver(wakeObserver)
        }

        syncPollingTaskState()
    }

    private func syncPollingTaskState() {
        guard isMonitoring else {
            monitoringResources.setTask(nil)
            return
        }
        let shouldSuspendPolling: Bool
        if pausePollingWhenHealthy {
            switch accessibilityRecoveryState {
            case .healthy, .recovered:
                shouldSuspendPolling = true
            case .awaitingInitialGrant, .lostAwaitingRecovery:
                shouldSuspendPolling = false
            }
        } else {
            shouldSuspendPolling = false
        }

        if shouldSuspendPolling {
            monitoringResources.setTask(nil)
            return
        }

        guard !monitoringResources.hasTask else { return }
        let sleep = self.sleep
        let task = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let interval = await self?.performMonitoringTick() else {
                    break
                }
                do {
                    try await sleep(interval)
                } catch {
                    break
                }
            }
        }
        monitoringResources.setTask(task)
    }

    public func stopMonitoring() {
        isMonitoring = false
        appActiveBurstDeadline = nil
        lastAppActiveRefresh = nil
        inFlightAppActiveTaskToken = nil
        accessibilityNotificationRecheckTask?.cancel()
        accessibilityNotificationRecheckTask = nil
        inFlightAppActiveTask?.cancel()
        inFlightAppActiveTask = nil
        monitoringResources.cancelAndCleanup()
    }

    private nonisolated static func makeAppActiveObserver(manager: PermissionsManager) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak manager] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    manager?.handleAppDidBecomeActiveNotification()
                }
            } else {
                Task { @MainActor [weak manager] in
                    manager?.handleAppDidBecomeActiveNotification()
                }
            }
        }
    }

    private func handleAppDidBecomeActiveNotification() {
        let timestamp = now()
        appActiveBurstDeadline = timestamp.addingTimeInterval(0.35)
        if inFlightAppActiveTask != nil {
            return
        }
        if let cached = lastAppActiveRefresh, timestamp.timeIntervalSince(cached.timestamp) < 0.35 {
            return
        }
        lastAppActiveRefresh = nil
        let token = UUID()
        inFlightAppActiveTaskToken = token
        inFlightAppActiveTask = Task { @MainActor [weak self] in
            guard let self else { return TCCPermissionSnapshot() }
            let result = await self.performRefreshAll(includeAutomation: true)
            guard !Task.isCancelled, self.inFlightAppActiveTaskToken == token else {
                return result
            }
            self.lastAppActiveRefresh = (self.now(), result)
            self.inFlightAppActiveTask = nil
            self.inFlightAppActiveTaskToken = nil
            return result
        }
    }

    private func performMonitoringTick() async -> Duration {
        monitoringTickCount &+= 1
        await refreshAll(includeAutomation: false)
        return currentPollingInterval
    }

    private func applyUpdatedSnapshot(_ updated: TCCPermissionSnapshot) {
        let timestamp = now()
        lastCheckDate = timestamp

        let axGranted = updated.accessibility == .granted
        var transitionEffect: PendingEffect?

        switch accessibilityRecoveryState {
        case .awaitingInitialGrant:
            if axGranted {
                hasEverBeenGrantedAccessibility = true
                accessibilityRecoveryState = .healthy
                currentPollingInterval = normalPollingInterval
                OpenStageLog.permissions.info("Accessibility trust granted initially; activating live hooks.")
                transitionEffect = .accessibilityInitiallyGranted
            } else {
                currentPollingInterval = fastPollingInterval
            }

        case .healthy, .recovered:
            if !axGranted {
                accessibilityRecoveryState = .lostAwaitingRecovery(since: timestamp)
                currentPollingInterval = fastPollingInterval
                OpenStageLog.permissions.fault("Accessibility trust lost during active session; entering hot-recovery polling.")
                transitionEffect = .accessibilityLost
            } else {
                currentPollingInterval = normalPollingInterval
            }

        case .lostAwaitingRecovery:
            if axGranted {
                accessibilityRecoveryState = .recovered(at: timestamp)
                currentPollingInterval = normalPollingInterval
                OpenStageLog.permissions.info("Accessibility trust restored; hot-recovery triggered.")
                transitionEffect = .accessibilityRecovered
            } else {
                currentPollingInterval = fastPollingInterval
            }
        }

        let snapshotChanged = snapshot != updated
        if snapshotChanged {
            snapshot = updated
            pendingEffects.append(.snapshot(updated))
        }
        if let transitionEffect {
            pendingEffects.append(transitionEffect)
        }

        syncPollingTaskState()
        drainPendingEffects()
    }

    private func drainPendingEffects() {
        guard !isDeliveringEffects else { return }
        isDeliveringEffects = true
        defer {
            pendingEffects.removeAll(keepingCapacity: false)
            isDeliveringEffects = false
        }

        var index = 0
        while index < pendingEffects.count {
            let effect = pendingEffects[index]
            index += 1
            switch effect {
            case let .snapshot(committed):
                snapshotSubject.send(committed)
            case .accessibilityInitiallyGranted:
                onAccessibilityInitiallyGranted?()
            case .accessibilityLost:
                onAccessibilityLost?()
            case .accessibilityRecovered:
                onAccessibilityRecovered?()
            }
        }
    }
}
