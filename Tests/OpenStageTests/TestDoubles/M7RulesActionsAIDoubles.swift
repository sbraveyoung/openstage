@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os

// MARK: - Feature #35 User Action Doubles

public final class FakeWorkspaceActionLauncher: WorkspaceActionLaunching, @unchecked Sendable {
    public struct AppCall: Sendable, Equatable {
        public let target: String
        public let arguments: [String]
    }

    private struct State: Sendable {
        var openAppCalls: [AppCall] = []
        var openFileCalls: [String] = []
        var appError: Error?
        var fileError: Error?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var openAppCalls: [AppCall] { lock.withLock { $0.openAppCalls } }
    public var openFileCalls: [String] { lock.withLock { $0.openFileCalls } }

    public func setAppError(_ error: Error?) { lock.withLock { $0.appError = error } }
    public func setFileError(_ error: Error?) { lock.withLock { $0.fileError = error } }

    public func openApplication(target: String, arguments: [String]) async throws {
        let error = lock.withLock { state -> Error? in
            state.openAppCalls.append(AppCall(target: target, arguments: arguments))
            return state.appError
        }
        if let error { throw error }
    }

    public func openFile(target: String) async throws {
        let error = lock.withLock { state -> Error? in
            state.openFileCalls.append(target)
            return state.fileError
        }
        if let error { throw error }
    }
}

public final class FakeUserActionProcessSupervisor: UserActionProcessSupervising, @unchecked Sendable {
    private struct State: Sendable {
        var requests: [SupervisedProcessRequest] = []
        var cancelledIDs: [UUID] = []
        var cancelAllCount: Int = 0
        var nextResult: ProcessExecutionResult?
        var nextError: Error?
        var activeCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var activeExecutionCount: Int { lock.withLock { $0.activeCount } }
    public var recordedRequests: [SupervisedProcessRequest] { lock.withLock { $0.requests } }
    public var cancelledIDs: [UUID] { lock.withLock { $0.cancelledIDs } }
    public var cancelAllCount: Int { lock.withLock { $0.cancelAllCount } }

    public func configureResult(_ result: ProcessExecutionResult?, error: Error? = nil) {
        lock.withLock {
            $0.nextResult = result
            $0.nextError = error
        }
    }

    public func runCommand(_ request: SupervisedProcessRequest) async throws -> ProcessExecutionResult {
        let (result, error) = lock.withLock { state -> (ProcessExecutionResult?, Error?) in
            state.requests.append(request)
            return (state.nextResult, state.nextError)
        }
        if let error { throw error }
        return result ?? ProcessExecutionResult(
            executionID: request.executionID,
            exitCode: 0,
            stdout: "ok",
            stderr: "",
            stdoutTruncated: false,
            stderrTruncated: false,
            duration: .milliseconds(5)
        )
    }

    public func cancel(executionID: UUID) {
        lock.withLock { $0.cancelledIDs.append(executionID) }
    }

    public func cancelAll() {
        lock.withLock { $0.cancelAllCount += 1 }
    }
}

// MARK: - Feature #36 AI Staging Doubles

public final class FakeHTTPTransport: HTTPTransporting, @unchecked Sendable {
    public struct CannedResponse: Sendable {
        public let statusCode: Int
        public let data: Data
        public let headers: [String: String]

        public init(statusCode: Int = 200, data: Data, headers: [String: String] = ["Content-Type": "application/json"]) {
            self.statusCode = statusCode
            self.data = data
            self.headers = headers
        }
    }

    private struct State: Sendable {
        var requests: [URLRequest] = []
        var queuedOutcomes: [Result<CannedResponse, Error>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var recordedRequests: [URLRequest] { lock.withLock { $0.requests } }

    public func enqueueResponse(statusCode: Int = 200, jsonObject: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
        enqueue(.success(CannedResponse(statusCode: statusCode, data: data)))
    }

    public func enqueueResponse(statusCode: Int = 200, string: String) {
        enqueue(.success(CannedResponse(statusCode: statusCode, data: Data(string.utf8))))
    }

    public func enqueueError(_ error: Error) {
        enqueue(.failure(error))
    }

    public func enqueue(_ outcome: Result<CannedResponse, Error>) {
        lock.withLock { $0.queuedOutcomes.append(outcome) }
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let outcome = lock.withLock { state -> Result<CannedResponse, Error> in
            state.requests.append(request)
            if state.queuedOutcomes.isEmpty {
                return .failure(AIStagingTransportError.networkError("No canned HTTP response queued."))
            }
            return state.queuedOutcomes.removeFirst()
        }

        switch outcome {
        case let .success(canned):
            let url = request.url ?? URL(string: "https://example.invalid")!
            let http = HTTPURLResponse(
                url: url,
                statusCode: canned.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: canned.headers
            )!
            return (canned.data, http)
        case let .failure(error):
            throw error
        }
    }
}

public final class FakeAIStagingTransport: AIStagingTransporting, @unchecked Sendable {
    private struct GateWaiter: Sendable {
        let targetCount: Int
        let requiresActivePendingGate: Bool
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State: Sendable {
        var requests: [AIStagingTransportRequest] = []
        var queuedResponses: [Result<AIStagingTransportResponse, Error>] = []
        var gateEnabled: Bool = false
        var gateWaiters: [GateWaiter] = []
        var pendingGates: [CheckedContinuation<Void, Never>?] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var recordedRequests: [AIStagingTransportRequest] { lock.withLock { $0.requests } }

    public func enqueuePlan(_ plan: AIStagingPlanPayload, provider: AIProviderKind = .openAI, model: String = "gpt-4o") {
        let response = AIStagingTransportResponse(
            rawText: "{\"summary\":\"\(plan.summary)\"}",
            plan: plan,
            provider: provider,
            modelIdentifier: model,
            usage: AITokenUsage(inputTokens: 120, outputTokens: 45)
        )
        lock.withLock { $0.queuedResponses.append(.success(response)) }
    }

    public func enqueueError(_ error: Error) {
        lock.withLock { $0.queuedResponses.append(.failure(error)) }
    }

    public func setGateEnabled(_ enabled: Bool) {
        let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.gateEnabled = enabled
            if !enabled {
                let gates = state.pendingGates.compactMap { $0 }
                state.pendingGates.removeAll()
                let waiters = state.gateWaiters.map(\.continuation)
                state.gateWaiters.removeAll()
                return gates + waiters
            }
            return []
        }
        for cont in toResume {
            cont.resume()
        }
    }

    public func waitUntilRequestEntered() async {
        await withCheckedContinuation { cont in
            let immediate = lock.withLock { state -> Bool in
                if state.pendingGates.contains(where: { $0 != nil }) {
                    return true
                }
                state.gateWaiters.append(
                    GateWaiter(targetCount: 1, requiresActivePendingGate: true, continuation: cont)
                )
                return false
            }
            if immediate { cont.resume() }
        }
    }

    public func waitUntilRequestCount(_ count: Int) async {
        let target = max(1, count)
        await withCheckedContinuation { cont in
            let immediate = lock.withLock { state -> Bool in
                if state.pendingGates.count >= target {
                    return true
                }
                state.gateWaiters.append(
                    GateWaiter(targetCount: target, requiresActivePendingGate: false, continuation: cont)
                )
                return false
            }
            if immediate { cont.resume() }
        }
    }

    public func releaseGate(at index: Int? = nil) {
        let gate = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            if let index {
                guard index >= 0, index < state.pendingGates.count else { return nil }
                let pending = state.pendingGates[index]
                state.pendingGates[index] = nil
                return pending
            }
            guard let firstActive = state.pendingGates.firstIndex(where: { $0 != nil }) else {
                return nil
            }
            let pending = state.pendingGates[firstActive]
            state.pendingGates[firstActive] = nil
            return pending
        }
        gate?.resume()
    }

    public func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
        let (shouldGate, outcome) = lock.withLock { state -> (Bool, Result<AIStagingTransportResponse, Error>) in
            state.requests.append(request)
            let nextOutcome: Result<AIStagingTransportResponse, Error>
            if state.queuedResponses.isEmpty {
                nextOutcome = .failure(AIStagingTransportError.networkError("No canned AIStagingTransportResponse queued."))
            } else {
                nextOutcome = state.queuedResponses.removeFirst()
            }
            return (state.gateEnabled, nextOutcome)
        }

        if shouldGate {
            await withCheckedContinuation { cont in
                let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                    if !state.gateEnabled {
                        return [cont]
                    }
                    state.pendingGates.append(cont)
                    let totalCount = state.pendingGates.count
                    let hasActive = state.pendingGates.contains(where: { $0 != nil })
                    var ready: [CheckedContinuation<Void, Never>] = []
                    var remaining: [GateWaiter] = []
                    for waiter in state.gateWaiters {
                        let satisfied = waiter.requiresActivePendingGate
                            ? hasActive
                            : (totalCount >= waiter.targetCount)
                        if satisfied {
                            ready.append(waiter.continuation)
                        } else {
                            remaining.append(waiter)
                        }
                    }
                    state.gateWaiters = remaining
                    return ready
                }
                for contToResume in toResume {
                    contToResume.resume()
                }
            }
        }

        try Task.checkCancellation()
        return try outcome.get()
    }
}

public final class FakeAppLauncher: AppLaunching, @unchecked Sendable {
    private struct State: Sendable {
        var launchedBundleIDs: [String] = []
        var failingBundleIDs: Set<String> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var launchedBundleIDs: [String] { lock.withLock { $0.launchedBundleIDs } }

    public func setFailingBundleIDs(_ ids: Set<String>) {
        lock.withLock { $0.failingBundleIDs = ids }
    }

    public func launchApplication(bundleIdentifier: String) async throws {
        let shouldFail = lock.withLock { state -> Bool in
            state.launchedBundleIDs.append(bundleIdentifier)
            return state.failingBundleIDs.contains(bundleIdentifier)
        }
        if shouldFail {
            throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "Injected launch failure for \(bundleIdentifier)")
        }
    }
}

public struct AIStagingTestHarness {
    public let stageHarness: StageTestHarness
    public let presetStore: TabbedLayoutPresetStore
    public let behaviorRules: WindowBehaviorRules
    public let promptLibrary: AIPromptLibrary
    public let secretStore: InMemorySecretStore
    public let fakeTransport: FakeAIStagingTransport
    public let fakeAppLauncher: FakeAppLauncher
    public let aiManager: AIStagingManager
}

public enum M7TestFixtures {
    @MainActor
    public static func makeAIStagingHarness(
        tempDir: URL,
        monitors: [MonitorSnapshot]? = nil,
        initialWindows: [TrackedWindow] = [],
        focusedWindowID: WindowID? = nil
    ) -> AIStagingTestHarness {
        let stageHarness = M2StageTestFixtures.makeStageHarness(
            tempDir: tempDir,
            monitors: monitors,
            initialWindows: initialWindows,
            focusedWindowID: focusedWindowID
        )
        let clock = stageHarness.clock
        let presetStore = TabbedLayoutPresetStore(
            paths: stageHarness.paths,
            durableFile: DurableFile(useFullFsync: false),
            seedBuiltIns: true,
            now: { clock.now }
        )
        let behaviorRules = WindowBehaviorRules()
        let promptLibrary = AIPromptLibrary(
            paths: stageHarness.paths,
            durableFile: DurableFile(useFullFsync: false),
            seedBuiltIns: true,
            now: { clock.now }
        )
        let secretStore = InMemorySecretStore()
        let fakeTransport = FakeAIStagingTransport()
        let fakeAppLauncher = FakeAppLauncher()

        let aiManager = AIStagingManager(
            stageManager: stageHarness.manager,
            windowTracker: stageHarness.windowTracker,
            topologyProvider: stageHarness.topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            promptLibrary: promptLibrary,
            transport: fakeTransport,
            appLauncher: fakeAppLauncher,
            windowMiniaturizer: stageHarness.miniaturizer,
            now: { clock.now }
        )

        return AIStagingTestHarness(
            stageHarness: stageHarness,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            promptLibrary: promptLibrary,
            secretStore: secretStore,
            fakeTransport: fakeTransport,
            fakeAppLauncher: fakeAppLauncher,
            aiManager: aiManager
        )
    }

    public static func makeTrackedWindow(
        id: UInt32,
        pid: pid_t = 500,
        bundleIdentifier: String,
        appName: String,
        title: String,
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        displayStableKey: String? = "0610:0001:SN-PRIMARY",
        displayID: CGDirectDisplayID? = 1,
        isMinimized: Bool = false,
        isFocused: Bool = false
    ) -> TrackedWindow {
        let wid = WindowID(id)
        let snapshot = AXWindowSnapshot(
            windowID: wid,
            pid: pid,
            title: title,
            role: role,
            subrole: subrole,
            frame: frame,
            isMinimized: isMinimized,
            isMain: isFocused,
            isFocused: isFocused,
            isFullscreen: false
        )
        let fp = WindowFingerprint(snapshot: snapshot, bundleIdentifier: bundleIdentifier, processName: appName)
        return TrackedWindow(
            windowID: wid,
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            title: title,
            frame: frame,
            displayStableKey: displayStableKey,
            displayID: displayID,
            isMinimized: isMinimized,
            isFocused: isFocused,
            isMain: isFocused,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: fp,
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}
