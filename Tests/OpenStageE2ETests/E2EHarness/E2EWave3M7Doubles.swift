import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import os

// MARK: - 1. M7 Workspace Action Launching Double

/// Deterministic `WorkspaceActionLaunching` boundary double for `UserActionRunner`
/// (`openApplication` and `openFile`) without invoking `NSWorkspace.shared`.
final class E2EFakeWorkspaceActionLauncher: WorkspaceActionLaunching, @unchecked Sendable {
    struct AppCall: Sendable, Equatable {
        let target: String
        let arguments: [String]
    }

    private struct State: Sendable {
        var openAppCalls: [AppCall] = []
        var openFileCalls: [String] = []
        var appError: (any Error)?
        var fileError: (any Error)?
        var appErrorsByTarget: [String: any Error] = [:]
        var fileErrorsByTarget: [String: any Error] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var openAppCalls: [AppCall] {
        lock.withLock { $0.openAppCalls }
    }

    var openFileCalls: [String] {
        lock.withLock { $0.openFileCalls }
    }

    func setAppError(_ error: (any Error)?) {
        lock.withLock { $0.appError = error }
    }

    func setFileError(_ error: (any Error)?) {
        lock.withLock { $0.fileError = error }
    }

    func setAppError(_ error: (any Error)?, forTarget target: String) {
        lock.withLock { state in
            if let error {
                state.appErrorsByTarget[target] = error
            } else {
                state.appErrorsByTarget.removeValue(forKey: target)
            }
        }
    }

    func setFileError(_ error: (any Error)?, forTarget target: String) {
        lock.withLock { state in
            if let error {
                state.fileErrorsByTarget[target] = error
            } else {
                state.fileErrorsByTarget.removeValue(forKey: target)
            }
        }
    }

    func reset() {
        lock.withLock { $0 = State() }
    }

    func openApplication(target: String, arguments: [String]) async throws {
        let error = lock.withLock { state -> (any Error)? in
            state.openAppCalls.append(AppCall(target: target, arguments: arguments))
            return state.appErrorsByTarget[target] ?? state.appError
        }
        if let error {
            throw error
        }
    }

    func openFile(target: String) async throws {
        let error = lock.withLock { state -> (any Error)? in
            state.openFileCalls.append(target)
            return state.fileErrorsByTarget[target] ?? state.fileError
        }
        if let error {
            throw error
        }
    }
}

// MARK: - 2. M7 HTTP Transport Double (Beneath Real BYOAIStagingTransport)

/// Deterministic `HTTPTransporting` boundary double replacing `URLSessionHTTPTransport`
/// beneath the real `BYOAIStagingTransport`.
final class E2EFakeHTTPTransport: HTTPTransporting, @unchecked Sendable {
    struct CannedResponse: Sendable {
        let statusCode: Int
        let data: Data
        let headers: [String: String]
        let useNonHTTPURLResponse: Bool

        init(
            statusCode: Int = 200,
            data: Data,
            headers: [String: String] = ["Content-Type": "application/json"],
            useNonHTTPURLResponse: Bool = false
        ) {
            self.statusCode = statusCode
            self.data = data
            self.headers = headers
            self.useNonHTTPURLResponse = useNonHTTPURLResponse
        }
    }

    private struct State: Sendable {
        var requests: [URLRequest] = []
        var queuedOutcomes: [Result<CannedResponse, any Error>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var recordedRequests: [URLRequest] {
        lock.withLock { $0.requests }
    }

    func enqueueResponse(
        statusCode: Int = 200,
        jsonObject: Any,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
        enqueue(.success(CannedResponse(statusCode: statusCode, data: data, headers: headers)))
    }

    func enqueueResponse(
        statusCode: Int = 200,
        string: String,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) {
        enqueue(.success(CannedResponse(statusCode: statusCode, data: Data(string.utf8), headers: headers)))
    }

    func enqueueResponse(
        statusCode: Int = 200,
        data: Data,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) {
        enqueue(.success(CannedResponse(statusCode: statusCode, data: data, headers: headers)))
    }

    func enqueueNonHTTPResponse(data: Data = Data()) {
        enqueue(.success(CannedResponse(data: data, useNonHTTPURLResponse: true)))
    }

    func enqueueError(_ error: any Error) {
        enqueue(.failure(error))
    }

    func enqueue(_ outcome: Result<CannedResponse, any Error>) {
        lock.withLock { $0.queuedOutcomes.append(outcome) }
    }

    func reset() {
        lock.withLock { $0 = State() }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let outcome = lock.withLock { state -> Result<CannedResponse, any Error> in
            state.requests.append(request)
            if state.queuedOutcomes.isEmpty {
                return .failure(AIStagingTransportError.networkError("No canned HTTP response queued."))
            }
            return state.queuedOutcomes.removeFirst()
        }

        switch outcome {
        case let .success(canned):
            let url = request.url ?? URL(string: "https://example.invalid")!
            if canned.useNonHTTPURLResponse {
                let nonHTTP = URLResponse(
                    url: url,
                    mimeType: "application/octet-stream",
                    expectedContentLength: canned.data.count,
                    textEncodingName: nil
                )
                return (canned.data, nonHTTP)
            }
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

// MARK: - 3. M7 App Launching Double

/// Deterministic `AppLaunching` boundary double for `AIStagingAction.launchApp`.
final class E2EFakeAppLauncher: AppLaunching, @unchecked Sendable {
    private struct State: Sendable {
        var launchedBundleIDs: [String] = []
        var failingBundleIDs: Set<String> = []
        var injectedErrorsByBundleID: [String: any Error] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var launchedBundleIDs: [String] {
        lock.withLock { $0.launchedBundleIDs }
    }

    func setFailingBundleIDs(_ ids: Set<String>) {
        lock.withLock { $0.failingBundleIDs = ids }
    }

    func setError(_ error: (any Error)?, forBundleID bundleID: String) {
        lock.withLock { state in
            if let error {
                state.injectedErrorsByBundleID[bundleID] = error
            } else {
                state.injectedErrorsByBundleID.removeValue(forKey: bundleID)
            }
        }
    }

    func reset() {
        lock.withLock { $0 = State() }
    }

    func launchApplication(bundleIdentifier: String) async throws {
        let failure = lock.withLock { state -> (any Error)? in
            state.launchedBundleIDs.append(bundleIdentifier)
            if let injected = state.injectedErrorsByBundleID[bundleIdentifier] {
                return injected
            }
            if state.failingBundleIDs.contains(bundleIdentifier) {
                return AIStagingManagerError.executionFailed(
                    stepIndex: -1,
                    reason: "Injected launch failure for \(bundleIdentifier)"
                )
            }
            return nil
        }
        if let failure {
            throw failure
        }
    }
}

// MARK: - 4. M7 AI Staging Transport Double (Optional Gated Mid-Flight / Error Double)

/// Deterministic `AIStagingTransporting` double with cancellation-safe async gating
/// for mid-flight cancellation, generation supersession, and isolated transport error tests.
final class E2EFakeAIStagingTransport: AIStagingTransporting, @unchecked Sendable {
    private struct GateWaiter: Sendable {
        let targetCount: Int
        let requiresActivePendingGate: Bool
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct PendingGate: Sendable {
        let id: UUID
        var continuation: CheckedContinuation<Void, Never>?
    }

    private struct State: Sendable {
        var requests: [AIStagingTransportRequest] = []
        var queuedResponses: [Result<AIStagingTransportResponse, any Error>] = []
        var gateEnabled: Bool = false
        var gateWaiters: [GateWaiter] = []
        var pendingGates: [PendingGate] = []
        var cancelledGateIDs: Set<UUID> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var recordedRequests: [AIStagingTransportRequest] {
        lock.withLock { $0.requests }
    }

    func enqueuePlan(
        _ plan: AIStagingPlanPayload,
        provider: AIProviderKind = .openAI,
        model: String = "gpt-4o",
        rawText: String? = nil,
        usage: AITokenUsage? = AITokenUsage(inputTokens: 120, outputTokens: 45)
    ) {
        let resolvedRawText: String
        if let rawText {
            resolvedRawText = rawText
        } else if let encoded = try? JSONEncoder().encode(plan),
                  let text = String(data: encoded, encoding: .utf8) {
            resolvedRawText = text
        } else {
            resolvedRawText = "{}"
        }
        let response = AIStagingTransportResponse(
            rawText: resolvedRawText,
            plan: plan,
            provider: provider,
            modelIdentifier: model,
            usage: usage
        )
        lock.withLock { $0.queuedResponses.append(.success(response)) }
    }

    func enqueueResponse(_ response: AIStagingTransportResponse) {
        lock.withLock { $0.queuedResponses.append(.success(response)) }
    }

    func enqueueError(_ error: any Error) {
        lock.withLock { $0.queuedResponses.append(.failure(error)) }
    }

    func setGateEnabled(_ enabled: Bool) {
        let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.gateEnabled = enabled
            if !enabled {
                let gates = state.pendingGates.compactMap(\.continuation)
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

    func waitUntilRequestEntered() async {
        await withCheckedContinuation { cont in
            let immediate = lock.withLock { state -> Bool in
                if state.pendingGates.contains(where: { $0.continuation != nil }) {
                    return true
                }
                state.gateWaiters.append(
                    GateWaiter(targetCount: 1, requiresActivePendingGate: true, continuation: cont)
                )
                return false
            }
            if immediate {
                cont.resume()
            }
        }
    }

    func waitUntilRequestCount(_ count: Int) async {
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
            if immediate {
                cont.resume()
            }
        }
    }

    func releaseGate(at index: Int? = nil) {
        let gate = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            if let index {
                guard index >= 0, index < state.pendingGates.count else { return nil }
                let pending = state.pendingGates[index].continuation
                state.pendingGates[index].continuation = nil
                return pending
            }
            guard let firstActive = state.pendingGates.firstIndex(where: { $0.continuation != nil }) else {
                return nil
            }
            let pending = state.pendingGates[firstActive].continuation
            state.pendingGates[firstActive].continuation = nil
            return pending
        }
        gate?.resume()
    }

    func reset() {
        setGateEnabled(false)
        lock.withLock { $0 = State() }
    }

    func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
        let (shouldGate, outcome) = lock.withLock { state -> (Bool, Result<AIStagingTransportResponse, any Error>) in
            state.requests.append(request)
            let nextOutcome: Result<AIStagingTransportResponse, any Error>
            if state.queuedResponses.isEmpty {
                nextOutcome = .failure(AIStagingTransportError.networkError("No canned AIStagingTransportResponse queued."))
            } else {
                nextOutcome = state.queuedResponses.removeFirst()
            }
            return (state.gateEnabled, nextOutcome)
        }

        if shouldGate {
            let gateID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                        if state.cancelledGateIDs.remove(gateID) != nil || !state.gateEnabled {
                            return [cont]
                        }
                        state.pendingGates.append(PendingGate(id: gateID, continuation: cont))
                        let totalCount = state.pendingGates.count
                        let hasActive = state.pendingGates.contains(where: { $0.continuation != nil })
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
            } onCancel: {
                self.cancelGate(id: gateID)
            }
        }

        try Task.checkCancellation()
        return try outcome.get()
    }

    private func cancelGate(id: UUID) {
        let continuation = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            if let index = state.pendingGates.firstIndex(where: { $0.id == id }) {
                let pending = state.pendingGates[index].continuation
                state.pendingGates[index].continuation = nil
                return pending
            }
            state.cancelledGateIDs.insert(id)
            return nil
        }
        continuation?.resume()
    }
}

// MARK: - 5. M7 User Action Process Supervisor Double (Optional Isolated Runner Double)

/// Optional `UserActionProcessSupervising` double for isolated runner/cancellation tests.
/// Real `UserActionProcessSupervisor` is used by default in `E2EM7Harness`.
final class E2EFakeUserActionProcessSupervisor: UserActionProcessSupervising, @unchecked Sendable {
    private struct State: Sendable {
        var requests: [SupervisedProcessRequest] = []
        var cancelledIDs: [UUID] = []
        var cancelAllCount: Int = 0
        var activeCount: Int = 0
        var nextResult: ProcessExecutionResult?
        var nextError: (any Error)?
        var queuedOutcomes: [Result<ProcessExecutionResult, any Error>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var activeExecutionCount: Int {
        lock.withLock { $0.activeCount }
    }

    var recordedRequests: [SupervisedProcessRequest] {
        lock.withLock { $0.requests }
    }

    var cancelledIDs: [UUID] {
        lock.withLock { $0.cancelledIDs }
    }

    var cancelAllCount: Int {
        lock.withLock { $0.cancelAllCount }
    }

    func configureResult(_ result: ProcessExecutionResult?, error: (any Error)? = nil) {
        lock.withLock {
            $0.nextResult = result
            $0.nextError = error
        }
    }

    func enqueueOutcome(_ outcome: Result<ProcessExecutionResult, any Error>) {
        lock.withLock { $0.queuedOutcomes.append(outcome) }
    }

    func setActiveExecutionCount(_ count: Int) {
        lock.withLock { $0.activeCount = count }
    }

    func reset() {
        lock.withLock { $0 = State() }
    }

    func runCommand(_ request: SupervisedProcessRequest) async throws -> ProcessExecutionResult {
        let outcome = lock.withLock { state -> Result<ProcessExecutionResult, any Error> in
            state.requests.append(request)
            if !state.queuedOutcomes.isEmpty {
                return state.queuedOutcomes.removeFirst()
            }
            if let error = state.nextError {
                return .failure(error)
            }
            return .success(
                state.nextResult ?? ProcessExecutionResult(
                    executionID: request.executionID,
                    exitCode: 0,
                    stdout: "ok",
                    stderr: "",
                    stdoutTruncated: false,
                    stderrTruncated: false,
                    duration: .milliseconds(5)
                )
            )
        }
        return try outcome.get()
    }

    func cancel(executionID: UUID) {
        lock.withLock { $0.cancelledIDs.append(executionID) }
    }

    func cancelAll() {
        lock.withLock { $0.cancelAllCount += 1 }
    }
}

// MARK: - 6. M7 Integrated E2E Harness

/// Integrated `@MainActor` E2E harness wiring real M7 domain stores/engines
/// (`AppRoutingRuleStore`, `PopupApps`, `StageExcludedApps`, `TileIgnoredApps`,
/// `RuleBackedStageWindowPolicy`, `WindowBehaviorRules`, `StageManager`,
/// `UserActionLibrary`, `UserActionRunner` + real `UserActionProcessSupervisor`,
/// `AIPromptLibrary`, `BYOAIStagingTransport`, `AIStagingManager`, and
/// headless `AIStagingPanelController`) over Wave 0/1/2/3 boundary doubles.
@MainActor
final class E2EM7Harness {
    let workspace: E2ETempWorkspace
    let clock: E2EMutableClock
    let monitors: [MonitorSnapshot]
    let topologyProvider: E2EFakeDisplayTopologyProvider
    let fakeBridge: E2EFakeSkyLightBridge
    let spaceBridge: WindowSpaceBridge
    let stashJournal: WindowStashJournal
    let miniaturizer: E2EFakeWindowMiniaturizer
    let frameParker: E2EFakeWindowFrameParker
    let windowStash: WindowSpaceStash
    let nativeSpaceCoordinator: NativeSpaceCoordinator
    let desktopExposure: E2EFakeDesktopExposureProvider
    let stageStore: StageStore
    let windowTracker: E2EFakeWindowTracker
    let frameApplier: E2EGatedWindowFrameApplier

    let behaviorRules: WindowBehaviorRules
    let ruleStore: AppRoutingRuleStore
    let popupApps: PopupApps
    let stageExcludedApps: StageExcludedApps
    let tileIgnoredApps: TileIgnoredApps
    let stagePolicy: RuleBackedStageWindowPolicy
    let stageManager: StageManager

    let userActionLibrary: UserActionLibrary
    let workspaceActionLauncher: E2EFakeWorkspaceActionLauncher
    let processSupervisor: UserActionProcessSupervisor
    let actionDispatcher: E2ERecordingActionDispatcher
    let userActionRunner: UserActionRunner

    let presetStore: TabbedLayoutPresetStore
    let promptLibrary: AIPromptLibrary
    let secretStore: InMemorySecretStore
    let httpTransport: E2EFakeHTTPTransport
    let byoTransport: BYOAIStagingTransport
    let fakeTransport: E2EFakeAIStagingTransport
    let appLauncher: E2EFakeAppLauncher
    let aiManager: AIStagingManager
    let panelController: AIStagingPanelController

    init(
        prefix: String = "e2e-m7",
        monitors: [MonitorSnapshot]? = nil,
        initialWindows: [TrackedWindow] = [],
        focusedWindowID: WindowID? = nil,
        skyLightCapabilities: SkyLightCapabilities = .full,
        seedBuiltInPrompts: Bool = true,
        seedBuiltInPresets: Bool = true,
        allowUnauthenticatedLocalEndpoint: Bool = true,
        privacyOptions: AIStagingPrivacyOptions = AIStagingPrivacyOptions(),
        useFakeStagingTransport: Bool = false,
        processSupervisorOverride: (any UserActionProcessSupervising)? = nil,
        windowMiniaturizerOverride: (any WindowMiniaturizing)? = nil
    ) {
        let workspace = E2ETempWorkspace(prefix: prefix)
        let clock = E2EMutableClock()
        let resolvedMonitors = monitors ?? [E2ELayoutFixtures.makeMonitor()]
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: resolvedMonitors)
        let displaySpaces = E2ELayoutFixtures.makeDisplaySpaces(for: resolvedMonitors)
        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: skyLightCapabilities,
            managedDisplays: displaySpaces
        )
        fakeBridge.configure { state in
            for monitor in resolvedMonitors {
                state.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9700
        )
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let frameParker = E2EFakeWindowFrameParker()
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            miniaturizer: windowMiniaturizerOverride ?? miniaturizer,
            frameParker: frameParker,
            now: { clock.now }
        )
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0
        )
        let desktopExposure = E2EFakeDesktopExposureProvider()
        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let windowTracker = E2EFakeWindowTracker(
            windows: initialWindows,
            focusedWindowID: focusedWindowID ?? initialWindows.first?.windowID
        )
        let frameApplier = E2EGatedWindowFrameApplier()

        let behaviorRules = WindowBehaviorRules()
        let ruleStore = AppRoutingRuleStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            behaviorRules: behaviorRules,
            now: { clock.now }
        )
        let popupApps = PopupApps(ruleStore: ruleStore)
        let stageExcludedApps = StageExcludedApps(ruleStore: ruleStore)
        let tileIgnoredApps = TileIgnoredApps(ruleStore: ruleStore)
        let stagePolicy = RuleBackedStageWindowPolicy(
            ruleStore: ruleStore,
            popupApps: popupApps,
            stageExcludedApps: stageExcludedApps
        )
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: frameApplier,
            policy: stagePolicy,
            stashJournal: stashJournal,
            now: { clock.now }
        )

        let userActionLibrary = UserActionLibrary(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let workspaceActionLauncher = E2EFakeWorkspaceActionLauncher()
        let processSupervisor = UserActionProcessSupervisor()
        let actionDispatcher = E2ERecordingActionDispatcher()
        let userActionRunner = UserActionRunner(
            library: userActionLibrary,
            workspaceLauncher: workspaceActionLauncher,
            processSupervisor: processSupervisorOverride ?? processSupervisor,
            actionDispatcher: actionDispatcher,
            now: { clock.now }
        )

        let presetStore = TabbedLayoutPresetStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            seedBuiltIns: seedBuiltInPresets,
            now: { clock.now }
        )
        let promptLibrary = AIPromptLibrary(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            seedBuiltIns: seedBuiltInPrompts,
            now: { clock.now }
        )
        let secretStore = InMemorySecretStore()
        let httpTransport = E2EFakeHTTPTransport()
        let byoTransport = BYOAIStagingTransport(
            secretStore: secretStore,
            httpTransport: httpTransport,
            allowUnauthenticatedLocalEndpoint: allowUnauthenticatedLocalEndpoint
        )
        let fakeTransport = E2EFakeAIStagingTransport()
        let appLauncher = E2EFakeAppLauncher()
        let aiManager = AIStagingManager(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            promptLibrary: promptLibrary,
            transport: useFakeStagingTransport ? fakeTransport : byoTransport,
            appLauncher: appLauncher,
            windowMiniaturizer: windowMiniaturizerOverride ?? miniaturizer,
            privacyOptions: privacyOptions,
            now: { clock.now }
        )
        let panelController = AIStagingPanelController(
            manager: aiManager,
            topologyProvider: topologyProvider,
            byoTransport: byoTransport,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )

        self.workspace = workspace
        self.clock = clock
        self.monitors = resolvedMonitors
        self.topologyProvider = topologyProvider
        self.fakeBridge = fakeBridge
        self.spaceBridge = spaceBridge
        self.stashJournal = stashJournal
        self.miniaturizer = miniaturizer
        self.frameParker = frameParker
        self.windowStash = windowStash
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.desktopExposure = desktopExposure
        self.stageStore = stageStore
        self.windowTracker = windowTracker
        self.frameApplier = frameApplier
        self.behaviorRules = behaviorRules
        self.ruleStore = ruleStore
        self.popupApps = popupApps
        self.stageExcludedApps = stageExcludedApps
        self.tileIgnoredApps = tileIgnoredApps
        self.stagePolicy = stagePolicy
        self.stageManager = stageManager
        self.userActionLibrary = userActionLibrary
        self.workspaceActionLauncher = workspaceActionLauncher
        self.processSupervisor = processSupervisor
        self.actionDispatcher = actionDispatcher
        self.userActionRunner = userActionRunner
        self.presetStore = presetStore
        self.promptLibrary = promptLibrary
        self.secretStore = secretStore
        self.httpTransport = httpTransport
        self.byoTransport = byoTransport
        self.fakeTransport = fakeTransport
        self.appLauncher = appLauncher
        self.aiManager = aiManager
        self.panelController = panelController
    }

    func bootstrap() async throws {
        try await stageManager.bootstrap()
    }

    func teardown() {
        panelController.teardown()
        userActionRunner.cancelAllRunningCommands()
        stageManager.shutdownCleanly()
        workspace.cleanup()
    }
}
