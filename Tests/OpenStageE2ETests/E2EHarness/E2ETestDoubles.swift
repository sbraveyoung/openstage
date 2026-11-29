@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import os

// MARK: - TCC Permission Checking Double

final class FakeTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    struct State: Sendable {
        var axGranted: Bool
        var screenRecordingGranted: Bool
        var automationStatus: TCCPermissionStatus
        var axCheckCount: Int = 0
        var axPromptCount: Int = 0
        var screenRecordingCheckCount: Int = 0
        var screenRecordingRequestCount: Int = 0
        var automationCheckCount: Int = 0
        var checkedAutomationBundleIDs: [String] = []
        var openSettingsKinds: [TCCPermissionKind] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        axGranted: Bool = true,
        screenRecordingGranted: Bool = true,
        automationStatus: TCCPermissionStatus = .granted
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                axGranted: axGranted,
                screenRecordingGranted: screenRecordingGranted,
                automationStatus: automationStatus
            )
        )
    }

    var state: State {
        lock.withLock { $0 }
    }

    func setAXGranted(_ granted: Bool) {
        lock.withLock { $0.axGranted = granted }
    }

    func setScreenRecordingGranted(_ granted: Bool) {
        lock.withLock { $0.screenRecordingGranted = granted }
    }

    func setAutomationStatus(_ status: TCCPermissionStatus) {
        lock.withLock { $0.automationStatus = status }
    }

    func checkAccessibility(prompt: Bool) -> Bool {
        lock.withLock { state in
            state.axCheckCount += 1
            if prompt {
                state.axPromptCount += 1
            }
            return state.axGranted
        }
    }

    func checkScreenRecording() -> Bool {
        lock.withLock { state in
            state.screenRecordingCheckCount += 1
            return state.screenRecordingGranted
        }
    }

    func requestScreenRecording() -> Bool {
        lock.withLock { state in
            state.screenRecordingRequestCount += 1
            return state.screenRecordingGranted
        }
    }

    func checkAutomation(bundleIdentifier: String, prompt _: Bool) async -> TCCPermissionStatus {
        lock.withLock { state in
            state.automationCheckCount += 1
            state.checkedAutomationBundleIDs.append(bundleIdentifier)
            return state.automationStatus
        }
    }

    func openSystemSettings(for kind: TCCPermissionKind) {
        lock.withLock { state in
            state.openSettingsKinds.append(kind)
        }
    }
}

final class E2EBurstCoalescingTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    private struct State: Sendable {
        var automationCalls: Int = 0
        var checkedBundleIDs: [String] = []
        var pendingContinuations: [CheckedContinuation<TCCPermissionStatus, Never>] = []
        var callWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var automationCallCount: Int { lock.withLock { $0.automationCalls } }
    var checkedBundleIDs: [String] { lock.withLock { $0.checkedBundleIDs } }

    func checkAccessibility(prompt: Bool) -> Bool { true }
    func checkScreenRecording() -> Bool { true }
    func requestScreenRecording() -> Bool { true }
    func openSystemSettings(for kind: TCCPermissionKind) {}

    func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.automationCalls += 1
                state.checkedBundleIDs.append(bundleIdentifier)
                state.pendingContinuations.append(continuation)
                var satisfied: [CheckedContinuation<Void, Never>] = []
                var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
                for item in state.callWaiters {
                    if state.automationCalls >= item.target {
                        satisfied.append(item.continuation)
                    } else {
                        remaining.append(item)
                    }
                }
                state.callWaiters = remaining
                return satisfied
            }
            for item in ready { item.resume() }
        }
    }

    func waitUntilAutomationCallCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { state -> Bool in
                if state.automationCalls >= target { return true }
                state.callWaiters.append((target: target, continuation: continuation))
                return false
            }
            if done { continuation.resume() }
        }
    }

    func resumeAll(with status: TCCPermissionStatus) {
        let continuations = lock.withLock { state -> [CheckedContinuation<TCCPermissionStatus, Never>] in
            let copy = state.pendingContinuations
            state.pendingContinuations.removeAll()
            return copy
        }
        for item in continuations {
            item.resume(returning: status)
        }
    }
}

// MARK: - Keychain Secret Store Double

final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private struct State {
        var storage: [String: Data] = [:]
        var injectedSaveError: (any Error)?
        var injectedLoadError: (any Error)?
        var injectedDeleteError: (any Error)?
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    func setSaveError(_ error: (any Error)?) {
        lock.withLock { $0.injectedSaveError = error }
    }

    func setLoadError(_ error: (any Error)?) {
        lock.withLock { $0.injectedLoadError = error }
    }

    func setDeleteError(_ error: (any Error)?) {
        lock.withLock { $0.injectedDeleteError = error }
    }

    func allAccounts() -> [String] {
        lock.withLock { Array($0.storage.keys).sorted() }
    }

    func saveSecret(_ data: Data, account: String) throws {
        try lock.withLock { state in
            if let error = state.injectedSaveError {
                throw error
            }
            state.storage[account] = data
        }
    }

    func loadSecret(account: String) throws -> Data? {
        try lock.withLock { state in
            if let error = state.injectedLoadError {
                throw error
            }
            return state.storage[account]
        }
    }

    func deleteSecret(account: String) throws {
        try lock.withLock { state in
            if let error = state.injectedDeleteError {
                throw error
            }
            state.storage.removeValue(forKey: account)
        }
    }
}

// MARK: - Launch at Login Double

final class FakeLaunchAtLoginService: LaunchAtLoginServicing, @unchecked Sendable {
    struct State: Sendable {
        var status: LaunchAtLoginStatus
        var registerCalls: Int = 0
        var unregisterCalls: Int = 0
        var openSettingsCalls: Int = 0
        var statusOnRegister: LaunchAtLoginStatus = .enabled
        var statusOnUnregister: LaunchAtLoginStatus = .notRegistered
    }

    private struct Faults {
        var registerError: (any Error)?
        var unregisterError: (any Error)?
    }

    private let stateLock: OSAllocatedUnfairLock<State>
    private let faultsLock = OSAllocatedUnfairLock<Faults>(initialState: Faults())

    init(initialStatus: LaunchAtLoginStatus = .notRegistered) {
        self.stateLock = OSAllocatedUnfairLock(initialState: State(status: initialStatus))
    }

    var status: LaunchAtLoginStatus {
        stateLock.withLock { $0.status }
    }

    var snapshot: State {
        stateLock.withLock { $0 }
    }

    func setRegisterError(_ error: (any Error)?) {
        faultsLock.withLock { $0.registerError = error }
    }

    func setUnregisterError(_ error: (any Error)?) {
        faultsLock.withLock { $0.unregisterError = error }
    }

    func setStatus(_ status: LaunchAtLoginStatus) {
        stateLock.withLock { $0.status = status }
    }

    func register() throws {
        let injectedError = faultsLock.withLock { $0.registerError }
        try stateLock.withLock { state in
            state.registerCalls += 1
            if let injectedError {
                throw injectedError
            }
            state.status = state.statusOnRegister
        }
    }

    func unregister() throws {
        let injectedError = faultsLock.withLock { $0.unregisterError }
        try stateLock.withLock { state in
            state.unregisterCalls += 1
            if let injectedError {
                throw injectedError
            }
            state.status = state.statusOnUnregister
        }
    }

    func openSystemSettingsLoginItems() {
        stateLock.withLock { $0.openSettingsCalls += 1 }
    }
}

// MARK: - Single Instance Lock & Transport Doubles

final class FakeSingleInstanceLock: SingleInstanceLocking, @unchecked Sendable {
    struct State: Sendable {
        var canAcquire: Bool
        var acquireAfterBreak: Bool
        var isHeld: Bool = false
        var tryAcquireCalls: Int = 0
        var breakCalls: Int = 0
        var releaseCalls: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let breakErrorLock = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)

    init(canAcquire: Bool = true, acquireAfterBreak: Bool = true) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(canAcquire: canAcquire, acquireAfterBreak: acquireAfterBreak)
        )
    }

    var state: State {
        lock.withLock { $0 }
    }

    func setBreakError(_ error: (any Error)?) {
        breakErrorLock.withLock { $0 = error }
    }

    func tryAcquire() -> Bool {
        lock.withLock { state in
            state.tryAcquireCalls += 1
            guard state.canAcquire && !state.isHeld else { return false }
            state.isHeld = true
            return true
        }
    }

    func breakStaleLock() throws {
        let injected = breakErrorLock.withLock { $0 }
        if let injected {
            throw injected
        }
        lock.withLock { state in
            state.breakCalls += 1
            state.isHeld = false
            state.canAcquire = state.acquireAfterBreak
        }
    }

    func release() {
        lock.withLock { state in
            state.releaseCalls += 1
            state.isHeld = false
        }
    }
}

final class FakeSingleInstanceTransport: SingleInstanceTransporting, @unchecked Sendable {
    struct State: Sendable {
        var isListening: Bool = false
        var pingFailuresRemaining: Int = 0
        var replyPID: Int32
        var sentMessages: [SingleInstanceMessage] = []
        var startListeningCalls: Int = 0
        var stopListeningCalls: Int = 0
    }

    private let stateLock: OSAllocatedUnfairLock<State>
    private let handlerLock = OSAllocatedUnfairLock<(@Sendable (SingleInstanceMessage) -> SingleInstanceReply)?>(initialState: nil)
    private let errorLock = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)

    init(replyPID: Int32 = 4242, pingFailuresRemaining: Int = 0) {
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(pingFailuresRemaining: pingFailuresRemaining, replyPID: replyPID)
        )
    }

    var state: State {
        stateLock.withLock { $0 }
    }

    func setSendError(_ error: (any Error)?) {
        errorLock.withLock { $0 = error }
    }

    func startListening(onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply) throws {
        handlerLock.withLock { $0 = onMessage }
        stateLock.withLock { state in
            state.isListening = true
            state.startListeningCalls += 1
        }
    }

    func stopListening() {
        handlerLock.withLock { $0 = nil }
        stateLock.withLock { state in
            state.isListening = false
            state.stopListeningCalls += 1
        }
    }

    func send(_ message: SingleInstanceMessage) throws -> SingleInstanceReply {
        if let injected = errorLock.withLock({ $0 }) {
            throw injected
        }

        let shouldFailPing = stateLock.withLock { state -> Bool in
            state.sentMessages.append(message)
            if case .ping = message, state.pingFailuresRemaining > 0 {
                state.pingFailuresRemaining -= 1
                return true
            }
            return false
        }
        if shouldFailPing {
            throw SingleInstanceError.transportUnavailable(errno: ECONNREFUSED)
        }

        if let handler = handlerLock.withLock({ $0 }) {
            return handler(message)
        }
        return SingleInstanceReply(pid: stateLock.withLock { $0.replyPID })
    }
}

// MARK: - URL Route Handler Spy

@MainActor
final class FakeURLRouteHandler: URLRouteHandling {
    private(set) var handledRoutes: [OpenStageRoute] = []

    func handle(_ route: OpenStageRoute) {
        handledRoutes.append(route)
    }
}
