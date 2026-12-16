import AppKit
import OpenStageSystem
import Foundation
import os

/// System sleep/wake and screen-lock lifecycle events handled by `PreSleepTransitionGate`.
public enum SleepWakeLifecycleEvent: String, Codable, Sendable, Equatable, CaseIterable {
    case willSleep
    case didWake
    case screensDidSleep
    case screensDidWake
    case screenLocked
    case screenUnlocked
}

/// Current transition phase of `PreSleepTransitionGate`.
public enum PreSleepTransitionPhase: Sendable, Equatable {
    case awake
    case sleeping
    case locked
    case settlingAfterWake(until: Date)
}

/// Transition snapshot emitted whenever `PreSleepTransitionGate` processes an event or finishes settling.
public struct SleepWakeGateTransition: Sendable, Equatable {
    public let event: SleepWakeLifecycleEvent?
    public let phase: PreSleepTransitionPhase
    public let isRelayoutGated: Bool
    public let didCompleteWakeSettle: Bool
    public let timestamp: Date

    public init(
        event: SleepWakeLifecycleEvent?,
        phase: PreSleepTransitionPhase,
        isRelayoutGated: Bool,
        didCompleteWakeSettle: Bool = false,
        timestamp: Date
    ) {
        self.event = event
        self.phase = phase
        self.isRelayoutGated = isRelayoutGated
        self.didCompleteWakeSettle = didCompleteWakeSettle
        self.timestamp = timestamp
    }
}

/// Abstracts `NSWorkspace` + `DistributedNotificationCenter` sleep/wake/lock observations for testing.
public protocol WorkspaceNotificationObserving: Sendable {
    func startObserving(handler: @escaping @Sendable (SleepWakeLifecycleEvent) -> Void)
    func stopObserving()
}

/// Live observer listening to `NSWorkspace` sleep/wake notifications and screen lock/unlock distributed notifications.
public final class LiveWorkspaceNotificationObserver: WorkspaceNotificationObserving, @unchecked Sendable {
    private final class TokenBox: @unchecked Sendable {
        let center: NotificationCenter
        let token: any NSObjectProtocol

        init(center: NotificationCenter, token: any NSObjectProtocol) {
            self.center = center
            self.token = token
        }
    }

    private let lock = OSAllocatedUnfairLock<[TokenBox]>(initialState: [])

    public init() {}

    deinit {
        stopObserving()
    }

    public func startObserving(handler: @escaping @Sendable (SleepWakeLifecycleEvent) -> Void) {
        stopObserving()

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()

        let workspaceSpecs: [(Notification.Name, SleepWakeLifecycleEvent)] = [
            (NSWorkspace.willSleepNotification, .willSleep),
            (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.screensDidWakeNotification, .screensDidWake)
        ]

        let distributedSpecs: [(Notification.Name, SleepWakeLifecycleEvent)] = [
            (Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked)
        ]

        var tokens: [TokenBox] = []
        tokens.reserveCapacity(workspaceSpecs.count + distributedSpecs.count)

        for (name, event) in workspaceSpecs {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                handler(event)
            }
            tokens.append(TokenBox(center: workspaceCenter, token: token))
        }

        for (name, event) in distributedSpecs {
            let token = distributedCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                handler(event)
            }
            tokens.append(TokenBox(center: distributedCenter, token: token))
        }

        let finalTokens = tokens
        lock.withLock { current in
            current = finalTokens
        }
    }

    public func stopObserving() {
        let tokens = lock.withLock { current -> [TokenBox] in
            let existing = current
            current = []
            return existing
        }
        for box in tokens {
            box.center.removeObserver(box.token)
        }
    }
}

/// Boundary protocol for gating window relayout and workspace restoration across sleep/wake and screen-lock transitions (Red Line 4).
public protocol SleepWakeGating: Sendable {
    var currentPhase: PreSleepTransitionPhase { get }
    var isRelayoutGated: Bool { get }
    var hasPendingWakeRestore: Bool { get }
    func subscribeTransitions() -> AsyncStream<SleepWakeGateTransition>
    func handleEvent(_ event: SleepWakeLifecycleEvent)
    func wasDateDuringOrBeforeRecentSleepOrLock(_ date: Date, postUnlockGraceSeconds: TimeInterval) -> Bool
}

public extension SleepWakeGating {
    func wasDateDuringOrBeforeRecentSleepOrLock(_ date: Date, postUnlockGraceSeconds: TimeInterval = 1.5) -> Bool {
        isRelayoutGated
    }
}

/// Coordinates pre-sleep checkpoint triggers, screen-lock holding, and post-wake settle debouncing
/// so wake restores never race display hotplug or locked desktop transitions.
public final class PreSleepTransitionGate: SleepWakeGating, @unchecked Sendable {
    private struct State: Sendable {
        var isSleeping: Bool = false
        var isScreenLocked: Bool = false
        var lastSuspendedPeriodStart: Date?
        var lastSuspendedPeriodEnd: Date?
        var settleUntil: Date = .distantPast
        var pendingWakeRestore: Bool = false
        var settleGeneration: UInt64 = 0
        var settleTask: Task<Void, Never>?
        var isObserving: Bool = false
        var continuations: [UUID: AsyncStream<SleepWakeGateTransition>.Continuation] = [:]
        var onWillSleep: (@Sendable (SleepWakeLifecycleEvent) -> Void)?
        var onWakeSettled: (@Sendable () -> Void)?
    }

    public let wakeSettleDuration: TimeInterval
    public let treatScreenSleepAsSleep: Bool
    private let observer: (any WorkspaceNotificationObserving)?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        observer: (any WorkspaceNotificationObserving)? = nil,
        wakeSettleDuration: TimeInterval = 0.75,
        treatScreenSleepAsSleep: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.observer = observer
        self.wakeSettleDuration = max(0, wakeSettleDuration)
        self.treatScreenSleepAsSleep = treatScreenSleepAsSleep
        self.now = now
        self.sleep = sleep
    }

    deinit {
        stop()
    }

    public var currentPhase: PreSleepTransitionPhase {
        let currentDate = now()
        return lock.withLock { Self.derivePhase(from: $0, at: currentDate) }
    }

    public var isRelayoutGated: Bool {
        let currentDate = now()
        return lock.withLock { Self.deriveIsGated(from: $0, at: currentDate) }
    }

    public var hasPendingWakeRestore: Bool {
        lock.withLock { $0.pendingWakeRestore }
    }

    /// Returns `true` when `date` falls inside an active or recently completed sleep/screen-lock interval,
    /// allowing delayed Accessibility discovery after unlock to detect processes spawned while locked.
    public func wasDateDuringOrBeforeRecentSleepOrLock(
        _ date: Date,
        postUnlockGraceSeconds: TimeInterval = 1.5
    ) -> Bool {
        let currentDate = now()
        return lock.withLock { state in
            if state.isSleeping || state.isScreenLocked || Self.deriveIsGated(from: state, at: currentDate) {
                if let start = state.lastSuspendedPeriodStart {
                    return date >= start.addingTimeInterval(-2.0)
                }
                return true
            }
            if let end = state.lastSuspendedPeriodEnd {
                let lowerBound = (state.lastSuspendedPeriodStart ?? end.addingTimeInterval(-86_400)).addingTimeInterval(-2.0)
                return date >= lowerBound && date <= end.addingTimeInterval(max(0, postUnlockGraceSeconds))
            }
            return false
        }
    }

    public func setOnWillSleep(_ hook: (@Sendable (SleepWakeLifecycleEvent) -> Void)?) {
        lock.withLock { $0.onWillSleep = hook }
    }

    public func setOnWakeSettled(_ hook: (@Sendable () -> Void)?) {
        lock.withLock { $0.onWakeSettled = hook }
    }

    public func start() {
        let shouldStart = lock.withLock { state -> Bool in
            if state.isObserving { return false }
            state.isObserving = true
            return true
        }
        guard shouldStart else { return }
        observer?.startObserving { [weak self] event in
            self?.handleEvent(event)
        }
    }

    public func stop() {
        let (task, continuations) = lock.withLock { state -> (Task<Void, Never>?, [AsyncStream<SleepWakeGateTransition>.Continuation]) in
            state.isObserving = false
            let activeTask = state.settleTask
            state.settleTask = nil
            state.settleGeneration &+= 1
            let activeContinuations = Array(state.continuations.values)
            state.continuations.removeAll()
            return (activeTask, activeContinuations)
        }
        observer?.stopObserving()
        task?.cancel()
        for continuation in continuations {
            continuation.finish()
        }
    }

    public func subscribeTransitions() -> AsyncStream<SleepWakeGateTransition> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { state in
                state.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { state in
                    _ = state.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func handleEvent(_ event: SleepWakeLifecycleEvent) {
        let currentDate = now()

        enum PostLockAction {
            case none
            case invokeWillSleep(SleepWakeLifecycleEvent, (@Sendable (SleepWakeLifecycleEvent) -> Void)?)
            case scheduleSettle(generation: UInt64, duration: TimeInterval)
            case completeImmediately((@Sendable () -> Void)?)
        }

        let (taskToCancel, transition, action, continuations) = lock.withLock { state -> (
            Task<Void, Never>?,
            SleepWakeGateTransition,
            PostLockAction,
            [AsyncStream<SleepWakeGateTransition>.Continuation]
        ) in
            var cancelTask: Task<Void, Never>?
            var postAction: PostLockAction = .none
            let wasSuspended = state.isSleeping || state.isScreenLocked

            switch event {
            case .willSleep:
                cancelTask = state.settleTask
                state.settleTask = nil
                state.settleGeneration &+= 1
                state.settleUntil = .distantPast
                state.isSleeping = true
                postAction = .invokeWillSleep(event, state.onWillSleep)

            case .screensDidSleep:
                guard treatScreenSleepAsSleep else { break }
                cancelTask = state.settleTask
                state.settleTask = nil
                state.settleGeneration &+= 1
                state.settleUntil = .distantPast
                state.isSleeping = true
                postAction = .invokeWillSleep(event, state.onWillSleep)

            case .screenLocked:
                cancelTask = state.settleTask
                state.settleTask = nil
                state.settleGeneration &+= 1
                state.settleUntil = .distantPast
                state.isScreenLocked = true

            case .didWake:
                state.isSleeping = false
                state.pendingWakeRestore = true
                if state.isScreenLocked {
                    cancelTask = state.settleTask
                    state.settleTask = nil
                    state.settleGeneration &+= 1
                    state.settleUntil = .distantPast
                } else {
                    cancelTask = state.settleTask
                    state.settleTask = nil
                    state.settleGeneration &+= 1
                    if wakeSettleDuration <= 0 {
                        state.settleUntil = .distantPast
                        state.pendingWakeRestore = false
                        postAction = .completeImmediately(state.onWakeSettled)
                    } else {
                        state.settleUntil = currentDate.addingTimeInterval(wakeSettleDuration)
                        postAction = .scheduleSettle(generation: state.settleGeneration, duration: wakeSettleDuration)
                    }
                }

            case .screensDidWake:
                guard treatScreenSleepAsSleep else { break }
                if state.isSleeping {
                    state.isSleeping = false
                    state.pendingWakeRestore = true
                    if !state.isScreenLocked {
                        cancelTask = state.settleTask
                        state.settleTask = nil
                        state.settleGeneration &+= 1
                        if wakeSettleDuration <= 0 {
                            state.settleUntil = .distantPast
                            state.pendingWakeRestore = false
                            postAction = .completeImmediately(state.onWakeSettled)
                        } else {
                            state.settleUntil = currentDate.addingTimeInterval(wakeSettleDuration)
                            postAction = .scheduleSettle(generation: state.settleGeneration, duration: wakeSettleDuration)
                        }
                    }
                }

            case .screenUnlocked:
                state.isScreenLocked = false
                if !state.isSleeping && state.pendingWakeRestore {
                    cancelTask = state.settleTask
                    state.settleTask = nil
                    state.settleGeneration &+= 1
                    if wakeSettleDuration <= 0 {
                        state.settleUntil = .distantPast
                        state.pendingWakeRestore = false
                        postAction = .completeImmediately(state.onWakeSettled)
                    } else {
                        state.settleUntil = currentDate.addingTimeInterval(wakeSettleDuration)
                        postAction = .scheduleSettle(generation: state.settleGeneration, duration: wakeSettleDuration)
                    }
                }
            }

            let isNowSuspended = state.isSleeping || state.isScreenLocked
            if !wasSuspended && isNowSuspended {
                state.lastSuspendedPeriodStart = currentDate
            } else if wasSuspended && !isNowSuspended {
                state.lastSuspendedPeriodEnd = currentDate
            }

            let phase = Self.derivePhase(from: state, at: currentDate)
            let isGated = Self.deriveIsGated(from: state, at: currentDate)
            let didCompleteImmediately: Bool
            if case .completeImmediately = postAction {
                didCompleteImmediately = true
            } else {
                didCompleteImmediately = false
            }
            let emitted = SleepWakeGateTransition(
                event: event,
                phase: phase,
                isRelayoutGated: isGated,
                didCompleteWakeSettle: didCompleteImmediately,
                timestamp: currentDate
            )
            return (cancelTask, emitted, postAction, Array(state.continuations.values))
        }

        taskToCancel?.cancel()

        OpenStageLog.continuity.debug(
            "PreSleepTransitionGate event=\(event.rawValue, privacy: .public) gated=\(transition.isRelayoutGated, privacy: .public)"
        )

        for continuation in continuations {
            continuation.yield(transition)
        }

        switch action {
        case .none:
            break
        case let .invokeWillSleep(ev, hook):
            hook?(ev)
        case let .completeImmediately(hook):
            hook?()
        case let .scheduleSettle(generation, duration):
            let sleepFn = self.sleep
            let settleTask = Task { [weak self] in
                let millis = max(1, Int((duration * 1000.0).rounded(.up)))
                do {
                    try await sleepFn(.milliseconds(millis))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.finishSettle(forGeneration: generation)
            }
            let shouldCancelCreated = lock.withLock { state -> Bool in
                guard state.settleGeneration == generation,
                      !state.isSleeping,
                      !state.isScreenLocked else {
                    return true
                }
                state.settleTask = settleTask
                return false
            }
            if shouldCancelCreated {
                settleTask.cancel()
            }
        }
    }

    /// Completes any pending wake settle immediately when the current clock has reached `settleUntil`.
    @discardableResult
    public func completeSettleIfDue() -> Bool {
        let currentDate = now()
        let generation = lock.withLock { state -> UInt64? in
            guard state.pendingWakeRestore,
                  !state.isSleeping,
                  !state.isScreenLocked,
                  currentDate >= state.settleUntil else {
                return nil
            }
            return state.settleGeneration
        }
        guard let generation else { return false }
        return finishSettle(forGeneration: generation)
    }

    /// Awaits any in-flight settle timer task (useful in deterministic tests).
    public func waitForSettleTask() async {
        let task = lock.withLock { $0.settleTask }
        await task?.value
    }

    @discardableResult
    private func finishSettle(forGeneration generation: UInt64) -> Bool {
        let currentDate = now()
        let result = lock.withLock { state -> (
            Task<Void, Never>?,
            SleepWakeGateTransition,
            (@Sendable () -> Void)?,
            [AsyncStream<SleepWakeGateTransition>.Continuation]
        )? in
            guard state.settleGeneration == generation,
                  !state.isSleeping,
                  !state.isScreenLocked,
                  state.pendingWakeRestore else {
                return nil
            }

            let task = state.settleTask
            state.settleTask = nil
            state.settleUntil = .distantPast
            state.pendingWakeRestore = false

            let transition = SleepWakeGateTransition(
                event: nil,
                phase: .awake,
                isRelayoutGated: false,
                didCompleteWakeSettle: true,
                timestamp: currentDate
            )
            return (task, transition, state.onWakeSettled, Array(state.continuations.values))
        }

        guard let (task, transition, hook, continuations) = result else {
            return false
        }
        task?.cancel()

        for continuation in continuations {
            continuation.yield(transition)
        }
        hook?()
        return true
    }

    private static func derivePhase(from state: State, at date: Date) -> PreSleepTransitionPhase {
        if state.isSleeping {
            return .sleeping
        }
        if state.isScreenLocked {
            return .locked
        }
        if date < state.settleUntil {
            return .settlingAfterWake(until: state.settleUntil)
        }
        return .awake
    }

    private static func deriveIsGated(from state: State, at date: Date) -> Bool {
        state.isSleeping || state.isScreenLocked || date < state.settleUntil
    }
}
