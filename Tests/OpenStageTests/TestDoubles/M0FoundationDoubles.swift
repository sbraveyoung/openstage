import OpenStage
import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

public final class FakeTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    private struct State {
        var accessibilityTrusted: Bool
        var screenRecordingGranted: Bool
        var automationStatus: TCCPermissionStatus
        var accessibilityPromptCount = 0
        var screenRecordingRequestCount = 0
        var automationCalls: [(bundleID: String, prompt: Bool, isMainThread: Bool)] = []
        var openedSettings: [TCCPermissionKind] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(
        accessibilityTrusted: Bool = false,
        screenRecordingGranted: Bool = false,
        automationStatus: TCCPermissionStatus = .notDetermined
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                accessibilityTrusted: accessibilityTrusted,
                screenRecordingGranted: screenRecordingGranted,
                automationStatus: automationStatus
            )
        )
    }

    public func setAccessibilityTrusted(_ trusted: Bool) {
        lock.withLock { $0.accessibilityTrusted = trusted }
    }

    public func setScreenRecordingGranted(_ granted: Bool) {
        lock.withLock { $0.screenRecordingGranted = granted }
    }

    public func setAutomationStatus(_ status: TCCPermissionStatus) {
        lock.withLock { $0.automationStatus = status }
    }

    public var accessibilityPromptCount: Int {
        lock.withLock { $0.accessibilityPromptCount }
    }

    public var screenRecordingRequestCount: Int {
        lock.withLock { $0.screenRecordingRequestCount }
    }

    public var automationCalls: [(bundleID: String, prompt: Bool, isMainThread: Bool)] {
        lock.withLock { $0.automationCalls }
    }

    public var openedSettings: [TCCPermissionKind] {
        lock.withLock { $0.openedSettings }
    }

    public func checkAccessibility(prompt: Bool) -> Bool {
        lock.withLock { state in
            if prompt {
                state.accessibilityPromptCount += 1
            }
            return state.accessibilityTrusted
        }
    }

    public func checkScreenRecording() -> Bool {
        lock.withLock { $0.screenRecordingGranted }
    }

    public func requestScreenRecording() -> Bool {
        lock.withLock { state in
            state.screenRecordingRequestCount += 1
            return state.screenRecordingGranted
        }
    }

    public func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        await Task.detached { [lock] in
            lock.withLock { state in
                state.automationCalls.append((bundleID: bundleIdentifier, prompt: prompt, isMainThread: Thread.isMainThread))
                return state.automationStatus
            }
        }.value
    }

    public func openSystemSettings(for kind: TCCPermissionKind) {
        lock.withLock { $0.openedSettings.append(kind) }
    }
}

public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private struct State {
        var storage: [String: Data] = [:]
        var injectedError: Error?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func setInjectedError(_ error: Error?) {
        lock.withLock { $0.injectedError = error }
    }

    public func saveSecret(_ data: Data, account: String) throws {
        try lock.withLock { state in
            if let error = state.injectedError { throw error }
            state.storage[account] = data
        }
    }

    public func loadSecret(account: String) throws -> Data? {
        try lock.withLock { state in
            if let error = state.injectedError { throw error }
            return state.storage[account]
        }
    }

    public func deleteSecret(account: String) throws {
        try lock.withLock { state in
            if let error = state.injectedError { throw error }
            state.storage.removeValue(forKey: account)
        }
    }
}

public final class FakeSingleInstanceLock: SingleInstanceLocking, @unchecked Sendable {
    private struct State {
        var isLocked: Bool
        var acquireAttempts = 0
        var breakCount = 0
        var releaseCount = 0
        var failAfterBreak = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(initiallyLocked: Bool = false, failAfterBreak: Bool = false) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(isLocked: initiallyLocked, failAfterBreak: failAfterBreak)
        )
    }

    public var isLocked: Bool { lock.withLock { $0.isLocked } }
    public var acquireAttempts: Int { lock.withLock { $0.acquireAttempts } }
    public var breakCount: Int { lock.withLock { $0.breakCount } }
    public var releaseCount: Int { lock.withLock { $0.releaseCount } }

    public func tryAcquire() -> Bool {
        lock.withLock { state in
            state.acquireAttempts += 1
            if state.failAfterBreak && state.breakCount > 0 {
                return false
            }
            if state.isLocked {
                return false
            }
            state.isLocked = true
            return true
        }
    }

    public func breakStaleLock() throws {
        lock.withLock { state in
            state.breakCount += 1
            state.isLocked = false
        }
    }

    public func release() {
        lock.withLock { state in
            state.releaseCount += 1
            state.isLocked = false
        }
    }
}

public final class InMemorySingleInstanceTransport: SingleInstanceTransporting, @unchecked Sendable {
    private struct State {
        var isListening = false
        var listenerHandler: (@Sendable (SingleInstanceMessage) -> SingleInstanceReply)?
        var receivedMessages: [SingleInstanceMessage] = []
        var sentMessages: [SingleInstanceMessage] = []
        var simulateTransportUnavailable = false
        var remainingPingFailures = 0
        var remotePID: Int32 = 4242
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        simulateTransportUnavailable: Bool = false,
        remainingPingFailures: Int = 0,
        remotePID: Int32 = 4242
    ) {
        lock.withLock { state in
            state.simulateTransportUnavailable = simulateTransportUnavailable
            state.remainingPingFailures = remainingPingFailures
            state.remotePID = remotePID
        }
    }

    public var isListening: Bool { lock.withLock { $0.isListening } }
    public var receivedMessages: [SingleInstanceMessage] { lock.withLock { $0.receivedMessages } }
    public var sentMessages: [SingleInstanceMessage] { lock.withLock { $0.sentMessages } }

    public func setSimulateTransportUnavailable(_ unavailable: Bool) {
        lock.withLock { $0.simulateTransportUnavailable = unavailable }
    }

    public func setRemainingPingFailures(_ count: Int) {
        lock.withLock { $0.remainingPingFailures = count }
    }

    public func startListening(
        onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply
    ) throws {
        lock.withLock { state in
            state.isListening = true
            state.listenerHandler = onMessage
        }
    }

    public func stopListening() {
        lock.withLock { state in
            state.isListening = false
            state.listenerHandler = nil
        }
    }

    public func send(_ message: SingleInstanceMessage) throws -> SingleInstanceReply {
        let handler: (@Sendable (SingleInstanceMessage) -> SingleInstanceReply)? = try lock.withLock { state in
            if state.simulateTransportUnavailable {
                throw SingleInstanceError.transportUnavailable(errno: ECONNREFUSED)
            }
            if message == .ping, state.remainingPingFailures > 0 {
                state.remainingPingFailures -= 1
                throw SingleInstanceError.transportUnavailable(errno: ECONNREFUSED)
            }
            state.sentMessages.append(message)
            state.receivedMessages.append(message)
            return state.listenerHandler
        }

        if let handler {
            return handler(message)
        }
        let pid = lock.withLock { $0.remotePID }
        return SingleInstanceReply(pid: pid)
    }
}

public final class FakeLaunchAtLoginService: LaunchAtLoginServicing, @unchecked Sendable {
    private struct State {
        var status: LaunchAtLoginStatus
        var registerCalls = 0
        var unregisterCalls = 0
        var openedSettingsCount = 0
        var errorToThrow: Error?
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(initialStatus: LaunchAtLoginStatus = .notRegistered) {
        self.lock = OSAllocatedUnfairLock(initialState: State(status: initialStatus))
    }

    public var status: LaunchAtLoginStatus { lock.withLock { $0.status } }
    public var registerCalls: Int { lock.withLock { $0.registerCalls } }
    public var unregisterCalls: Int { lock.withLock { $0.unregisterCalls } }
    public var openedSettingsCount: Int { lock.withLock { $0.openedSettingsCount } }

    public func setErrorToThrow(_ error: Error?) {
        lock.withLock { $0.errorToThrow = error }
    }

    public func register() throws {
        try lock.withLock { state in
            state.registerCalls += 1
            if let error = state.errorToThrow { throw error }
            state.status = .enabled
        }
    }

    public func unregister() throws {
        try lock.withLock { state in
            state.unregisterCalls += 1
            if let error = state.errorToThrow { throw error }
            state.status = .notRegistered
        }
    }

    public func openSystemSettingsLoginItems() {
        lock.withLock { $0.openedSettingsCount += 1 }
    }
}

public final class MutableClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    public init(initialDate: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.lock = OSAllocatedUnfairLock(initialState: initialDate)
    }

    public var now: Date {
        lock.withLock { $0 }
    }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

public final class DeterministicSleepController: @unchecked Sendable {
    private struct State {
        var recordedDurations: [Duration] = []
        var waiters: [CheckedContinuation<Void, Error>] = []
        var countWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var recordedDurations: [Duration] {
        lock.withLock { $0.recordedDurations }
    }

    public func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let satisfied = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                    state.recordedDurations.append(duration)
                    state.waiters.append(continuation)
                    let currentCount = state.recordedDurations.count
                    var ready: [CheckedContinuation<Void, Never>] = []
                    state.countWaiters.removeAll { item in
                        if currentCount >= item.target {
                            ready.append(item.continuation)
                            return true
                        }
                        return false
                    }
                    return ready
                }
                for item in satisfied {
                    item.resume()
                }
            }
        } onCancel: {
            self.cancelAll()
        }
    }

    public func waitUntilSleepCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let alreadySatisfied = lock.withLock { state -> Bool in
                if state.recordedDurations.count >= target {
                    return true
                }
                state.countWaiters.append((target: target, continuation: continuation))
                return false
            }
            if alreadySatisfied {
                continuation.resume()
            }
        }
    }

    public func resumeNext() {
        let waiter = lock.withLock { state -> CheckedContinuation<Void, Error>? in
            guard !state.waiters.isEmpty else { return nil }
            return state.waiters.removeFirst()
        }
        waiter?.resume()
    }

    public func cancelAll() {
        let (waiters, countWaiters) = lock.withLock {
            state -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<Void, Never>]) in
            let current = state.waiters
            let counters = state.countWaiters.map(\.continuation)
            state.waiters.removeAll()
            state.countWaiters.removeAll()
            return (current, counters)
        }
        for waiter in waiters {
            waiter.resume(throwing: CancellationError())
        }
        for counter in countWaiters {
            counter.resume()
        }
    }
}
