@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon
import Darwin
import Foundation
import os
import Testing

private final class Batch2CountingSymbolicHotKeyDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)

    var bindingQueryCount: Int {
        lock.withLock { $0 }
    }

    func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        true
    }

    func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        true
    }

    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        lock.withLock { $0 += 1 }
        return SymbolicHotKeyBinding(
            combo: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command]),
            isEnabled: true
        )
    }
}

private final class Batch2RecordingHTTPTransport: HTTPTransporting, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    var recordedRequests: [URLRequest] {
        lock.withLock { $0 }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { $0.append(request) }
        let json = """
        {"id":"cmpl-1","choices":[{"message":{"content":"{\\"summary\\":\\"ok\\",\\"actions\\":[]}"}}]}
        """
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.openai.com/v1/chat/completions")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(json.utf8), response)
    }
}

private final class Batch2SlowWorkspaceLauncher: WorkspaceAppLaunching, @unchecked Sendable {
    private struct State {
        var didEnterLaunch: CheckedContinuation<Void, Never>?
        var releaseLaunch: CheckedContinuation<Void, Never>?
        var entered = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func isApplicationRunning(bundleIdentifier: String) -> Bool {
        false
    }

    func launchApplication(_ request: WorkspaceAppLaunchRequest) async throws {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.entered = true
                state.releaseLaunch = cont
                let w = state.didEnterLaunch
                state.didEnterLaunch = nil
                return w
            }
            waiter?.resume()
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.entered { return true }
                state.didEnterLaunch = cont
                return false
            }
            if alreadyEntered {
                cont.resume()
            }
        }
    }

    func resume() {
        let cont = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            let c = state.releaseLaunch
            state.releaseLaunch = nil
            return c
        }
        cont?.resume()
    }
}

private final class Batch2SlowAIAppLauncher: AppLaunching, @unchecked Sendable {
    private struct State {
        var didEnter: CheckedContinuation<Void, Never>?
        var release: CheckedContinuation<Void, Never>?
        var entered = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func launchApplication(bundleIdentifier: String) async throws {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.entered = true
                state.release = cont
                let w = state.didEnter
                state.didEnter = nil
                return w
            }
            waiter?.resume()
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.entered { return true }
                state.didEnter = cont
                return false
            }
            if alreadyEntered {
                cont.resume()
            }
        }
    }

    func resume() {
        let cont = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            let c = state.release
            state.release = nil
            return c
        }
        cont?.resume()
    }
}

private final class Batch2VisibilitySpy: AppVisibilityControlling, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[pid_t]>(initialState: [])

    var hiddenPIDCalls: [pid_t] {
        lock.withLock { $0 }
    }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        .visible
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { $0.append(pid) }
        return false
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        true
    }
}

private final class Batch2AXClientSpy: AXClientProviding, @unchecked Sendable {
    private struct State: Sendable {
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var clampTransform: (@Sendable (CGRect, WindowID) -> CGRect)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) {
        lock.withLock { $0.windowsByPID[pid] = windows }
    }

    func setClampTransform(_ transform: (@Sendable (CGRect, WindowID) -> CGRect)?) {
        lock.withLock { $0.clampTransform = transform }
    }

    func isProcessTrusted() -> Bool { true }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        lock.withLock { $0.windowsByPID[pid] ?? [] }
    }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        lock.withLock { $0.windowsByPID[pid]?.first(where: { $0.windowID == windowID }) }
    }

    func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        lock.withLock { $0.windowsByPID[pid]?.first(where: \.isFocused)?.windowID }
    }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        lock.withLock { state in
            let applied = state.clampTransform?(frame, windowID) ?? frame
            if var wins = state.windowsByPID[pid],
               let idx = wins.firstIndex(where: { $0.windowID == windowID }) {
                let old = wins[idx]
                wins[idx] = AXWindowSnapshot(
                    windowID: old.windowID,
                    pid: old.pid,
                    title: old.title,
                    role: old.role,
                    subrole: old.subrole,
                    identifier: old.identifier,
                    frame: applied,
                    isMinimized: old.isMinimized,
                    isMain: old.isMain,
                    isFocused: old.isFocused,
                    isFullscreen: old.isFullscreen,
                    isResizable: old.isResizable,
                    isMovable: old.isMovable
                )
                state.windowsByPID[pid] = wins
            }
            return applied
        }
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {}
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
    func detachObserver(pid: pid_t) throws {}
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

private final class Batch2DetachedAXScheduler: AppAXThreadScheduling, @unchecked Sendable {
    func schedule<T: Sendable>(
        for pid: pid_t,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try operation()
        }.value
    }

    func performUncancellableCleanup(for pid: pid_t, operation: @escaping @Sendable () -> Void) async {}
    func reapThread(for pid: pid_t) {}
    func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {}
    func shutdownAll() {}
    func activeThreadPIDs() -> Set<pid_t> { [] }
}

@Suite("Batch 2A Core, System & Overlay P1 Regressions", .serialized)
@MainActor
struct Batch2ACoreSystemOverlayTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStage-\(prefix)-\(String(UUID().uuidString.prefix(8)))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("P1-1: WorkspaceContinuityCoordinator.captureCheckpoint preserves persisted lastKnownFrame for stashed/parked windows")
    func continuityCheckpointPreservesPersistedFrameForParkedWindows() async throws {
        let dir = try makeTempDir("b2a-p11")
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let centeredFrame = CGRect(x: 320, y: 150, width: 800, height: 600)
        let parkedFrame = CGRect(x: 1438, y: 898, width: 800, height: 600)
        let win1 = M6ContinuityFixtures.makeTrackedWindow(
            id: 501,
            title: "WeChat",
            frame: centeredFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [primary],
            initialWindows: [win1]
        )
        try await harness.manager.bootstrap()
        let stage1ID = try #require(harness.manager.activeStageID)
        harness.manager.updateWindowFrameRecord(
            win1.windowID,
            inStageID: stage1ID,
            frame: PersistedRect(centeredFrame),
            displayKey: primary.stableKey
        )
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.manager.switchToStage(stage2.id, reason: .userAction)

        // Simulate corner-parked frame in live tracker while window is stashed in Stage 1.
        let parkedTracked = M6ContinuityFixtures.makeTrackedWindow(
            id: 501,
            title: "WeChat",
            frame: parkedFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([parkedTracked], focusedWindowID: nil)

        let clock = harness.clock
        let continuity = WorkspaceContinuityCoordinator(
            paths: harness.paths,
            durableFile: DurableFile(useFullFsync: false),
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            stageCoordinator: harness.manager,
            stageStore: harness.stageStore,
            frameApplier: harness.windowAccessibility,
            desktopExposure: harness.desktopExposure,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            eligibility: FakeWindowLayoutEligibility(),
            sleepWakeGate: FakeSleepWakeGate(),
            now: { clock.now }
        )

        let checkpoint = try continuity.captureCheckpoint(reason: .preSleep)
        let stage1Snap = try #require(checkpoint.stages.first(where: { $0.id == stage1ID }))
        let savedRecord = try #require(stage1Snap.windows.first(where: { $0.windowID == win1.windowID }))
        #expect(savedRecord.lastKnownFrame == PersistedRect(centeredFrame))
    }

    @Test("P1-2: HotkeyRouter skips symbolicHotKeyBinding queries on unmodified typing keys")
    func hotkeyRouterSkipsSystemCycleIPCOnUnmodifiedKeys() throws {
        let driver = Batch2CountingSymbolicHotKeyDriver()
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let tap = FakeEventTapManager()
        let carbon = FakeCarbonHotKeyRegister()
        let dispatcher = RecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: .builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        let baseQueries = driver.bindingQueryCount
        let unmodifiedKeyCodes: [UInt16] = [
            UInt16(kVK_ANSI_A),
            UInt16(kVK_Space),
            UInt16(kVK_Return),
            UInt16(kVK_Delete)
        ]
        for keyCode in unmodifiedKeyCodes {
            _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: keyCode, modifiers: []))
            _ = router.routeCombo(ShortcutKeyCombo(keyCode: keyCode, modifiers: []))
        }
        #expect(driver.bindingQueryCount == baseQueries)
    }

    @Test("P1-3: TileAnimator.handleDisplayLinkTick uses CVGetHostClockFrequency timebase and clamps dt")
    func tileAnimatorHostTimebaseAndClamp() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(mailbox: mailbox, enableDisplayLink: false)
        let wid = WindowID(710)
        let accepted = animator.setTargets(
            [wid: CGRect(x: 500, y: 100, width: 400, height: 300)],
            currentFrames: [wid: CGRect(x: 0, y: 100, width: 400, height: 300)],
            animated: true
        )
        #expect(accepted == true)

        // Baseline tick sets lastDisplayLinkTimestamp.
        animator.handleDisplayLinkTick(
            nowTimestamp: 10_000_000,
            outputPeriod: 10,
            timeScale: 600,
            hostFrequency: 24_000_000
        )
        // +400_000 host ticks at 24MHz = 0.01667s; must step smoothly and remain animating (not jump to 666s!).
        animator.handleDisplayLinkTick(
            nowTimestamp: 10_400_000,
            outputPeriod: 10,
            timeScale: 600,
            hostFrequency: 24_000_000
        )
        #expect(animator.isAnimating == true)

        // 10-second stall (+240_000_000 host ticks at 24MHz) must be clamped <= 0.05s and not instantaneously converge.
        animator.handleDisplayLinkTick(
            nowTimestamp: 250_400_000,
            outputPeriod: 10,
            timeScale: 600,
            hostFrequency: 24_000_000
        )
        #expect(animator.isAnimating == true)
    }

    @Test("P1-5: LiveWindowFrameParker tracks parked state and LiveWindowVisibilityController drops stale async clamp hide")
    func frameParkerTrackingAndEpochGuardedClampRetry() async {
        let wid = WindowID(808)
        let pid: pid_t = 8080
        let displayBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let centered = CGRect(x: 300, y: 200, width: 700, height: 500)
        let clamped = CGRect(x: 1220, y: 580, width: 700, height: 500)

        let ax = Batch2AXClientSpy()
        ax.setWindows([AXWindowSnapshot(windowID: wid, pid: pid, frame: centered)], for: pid)
        let parker = LiveWindowFrameParker(
            axClient: ax,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in centered },
            displaysProvider: { [displayBounds] }
        )
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wid) == false)
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: PersistedRect(centered)) == true)
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wid) == true)
        #expect(parker.restoreFrame(windowID: wid, originalFrame: PersistedRect(centered)) == true)
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wid) == false)

        // Epoch-guarded async clamp retry: when miniaturize runs off-main, main thread is blocked awaiting it;
        // bumping prepareTransition immediately after return invalidates the queued main-async hideApplication call.
        ax.setWindows([AXWindowSnapshot(windowID: wid, pid: pid, frame: centered)], for: pid)
        ax.setClampTransform { rect, _ in rect.origin.x >= 1900 ? clamped : rect }
        let driver = Batch2VisibilitySpy()
        let scheduler = Batch2DetachedAXScheduler()
        let clampedParker = LiveWindowFrameParker(
            axClient: ax,
            axThreadRegistry: scheduler,
            pidLookup: { _ in pid },
            frameLookup: { _ in centered },
            displaysProvider: { [displayBounds] }
        )
        let vis = LiveWindowVisibilityController(
            axClient: ax,
            appVisibilityDriver: driver,
            axThreadRegistry: scheduler,
            frameParker: clampedParker
        )
        let incomingOther = WindowID(809)
        vis.prepareTransition(
            incomingWindowIDs: [incomingOther],
            windowPIDs: [wid: pid, incomingOther: pid]
        )

        await Task.detached {
            _ = vis.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(centered))
        }.value

        // Immediately supersede epoch before letting main queue drain the clamp callback's DispatchQueue.main.async.
        vis.prepareTransition(incomingWindowIDs: [wid], windowPIDs: [wid: pid])
        try? await Task.sleep(for: .milliseconds(40))
        #expect(driver.hiddenPIDCalls.isEmpty)
    }

    @Test("P1-6a/b: WorkspaceRestoreEngine and AIStagingManager reject reentrant execution and fire layout sync hooks")
    func restoreAndAIStagingReentrancyAndLayoutHooks() async throws {
        let dir = try makeTempDir("b2a-p16ab")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M6ContinuityFixtures.makeMonitor(
            displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true
        )
        let smHarness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor], initialWindows: [])
        try await smHarness.manager.bootstrap()

        let slowRestoreLauncher = Batch2SlowWorkspaceLauncher()
        let restoreEngine = WorkspaceRestoreEngine(
            stageCoordinator: smHarness.manager,
            topologyProvider: smHarness.topologyProvider,
            windowTracker: smHarness.windowTracker,
            windowAccessibility: smHarness.windowAccessibility,
            desktopExposure: smHarness.desktopExposure,
            nativeSpaceCoordinator: smHarness.nativeSpaceCoordinator,
            eligibility: FakeWindowLayoutEligibility(),
            appLauncher: slowRestoreLauncher,
            configuration: WorkspaceRestoreConfiguration(appReadinessTimeoutSeconds: 0.05)
        )
        let setup = SavedSetupRecord(
            name: "Reentrant Test",
            stages: [
                SavedSetupStageRecord(
                    name: "Dev",
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Safari",
                            appName: "Safari",
                            titlePattern: "Docs",
                            frame: PersistedRect(x: 0, y: 25, width: 700, height: 600)
                        )
                    ]
                )
            ]
        )

        let firstRestore = Task { try await restoreEngine.restore(setup) }
        await slowRestoreLauncher.waitUntilEntered()
        #expect(restoreEngine.isRestoring == true)
        await #expect(throws: WorkspaceRestoreError.alreadyRestoring) {
            _ = try await restoreEngine.restore(setup)
        }
        slowRestoreLauncher.resume()
        _ = try await firstRestore.value

        // AIStagingManager reentrancy + layout callback test
        let aiDir = try makeTempDir("b2a-p16b-ai")
        defer { try? FileManager.default.removeItem(at: aiDir) }
        let aiWin = M7TestFixtures.makeTrackedWindow(
            id: 901,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh",
            displayStableKey: monitor.stableKey
        )
        let aiStageHarness = M2StageTestFixtures.makeStageHarness(
            tempDir: aiDir,
            monitors: [monitor],
            initialWindows: [aiWin],
            focusedWindowID: aiWin.windowID
        )
        try await aiStageHarness.manager.bootstrap()
        let presetStore = TabbedLayoutPresetStore(paths: aiStageHarness.paths, durableFile: DurableFile(useFullFsync: false), seedBuiltIns: true)
        let fakeTransport = FakeAIStagingTransport()
        let slowLauncher = Batch2SlowAIAppLauncher()
        let aiManager = AIStagingManager(
            stageManager: aiStageHarness.manager,
            windowTracker: aiStageHarness.windowTracker,
            topologyProvider: aiStageHarness.topologyProvider,
            presetStore: presetStore,
            behaviorRules: WindowBehaviorRules(),
            promptLibrary: AIPromptLibrary(paths: aiStageHarness.paths, durableFile: DurableFile(useFullFsync: false), seedBuiltIns: true),
            transport: fakeTransport,
            appLauncher: slowLauncher
        )

        var appliedBentoPresetCount = 0
        var appliedTileTreeCount = 0
        var completedMutationCount = 0
        aiManager.onDidApplyBentoPreset = { _, _, _, _ in appliedBentoPresetCount += 1 }
        aiManager.onDidApplyTileTree = { _, _, _ in appliedTileTreeCount += 1 }
        aiManager.onDidCompleteLayoutMutation = { completedMutationCount += 1 }

        fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Slow launch",
                actions: [.launchApp(bundleIdentifier: "com.apple.Safari", targetStageID: nil, targetStageName: nil)]
            )
        )
        _ = try await aiManager.preparePlan(prompt: "Launch Safari")
        let firstExec = Task { try await aiManager.confirmAndExecutePendingPlan() }
        await slowLauncher.waitUntilEntered()
        #expect(aiManager.isExecuting == true)
        await #expect(throws: AIStagingManagerError.executionAlreadyInProgress) {
            _ = try await aiManager.confirmAndExecutePendingPlan()
        }
        slowLauncher.resume()
        _ = try await firstExec.value

        fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Bento + Balance",
                actions: [
                    .applyBentoPreset(stageID: nil, stageName: nil, presetID: TabbedLayoutPresetStore.dualSplitPresetID, presetName: nil),
                    .tileBalance(stageID: nil, stageName: nil, displayKey: nil)
                ]
            )
        )
        _ = try await aiManager.preparePlan(prompt: "Apply preset and balance")
        _ = try await aiManager.confirmAndExecutePendingPlan()
        #expect(appliedBentoPresetCount == 1)
        #expect(appliedTileTreeCount == 1)
        #expect(completedMutationCount == 2)
    }

    @Test("P1-6c/d/e/f: Reasoning model payloads, spaced script paths, factory reset cleanup, and BrowserTabScripting OS markers")
    func transportReasoningModelsSpacedPathsResetAndBrowserScripting() async throws {
        // 1. Reasoning model detection & /chat/completions payload formatting
        #expect(BYOAIStagingTransport.isReasoningModel("o1") == true)
        #expect(BYOAIStagingTransport.isReasoningModel("o3-mini") == true)
        #expect(BYOAIStagingTransport.isReasoningModel("openai/o4-mini") == true)
        #expect(BYOAIStagingTransport.isReasoningModel("gpt-5") == true)
        #expect(BYOAIStagingTransport.isReasoningModel("gpt-4.1-mini") == false)
        #expect(BYOAIStagingTransport.isReasoningModel("ollama") == false)

        let testReq = try BYOAIStagingTransport.makeConnectionTestURLRequest(
            provider: .openAI,
            endpointURL: URL(string: "https://api.openai.com/v1/chat/completions")!,
            model: "o3-mini",
            apiKey: "sk-test",
            timeoutSeconds: 10
        )
        let testBody = try #require(testReq.httpBody)
        let testJSON = try #require(try JSONSerialization.jsonObject(with: testBody) as? [String: Any])
        #expect(testJSON["max_completion_tokens"] as? Int == 16)
        #expect(testJSON["max_tokens"] == nil)
        #expect(testJSON["temperature"] == nil)

        let http = Batch2RecordingHTTPTransport()
        let secretStore = InMemorySecretStore()
        let transport = BYOAIStagingTransport(secretStore: secretStore, httpTransport: http)
        try transport.saveAPIKey("sk-reason", for: .openAI)
        let snap = AIStagingSnapshot(
            capturedAt: Date(timeIntervalSince1970: 1_750_000_000),
            activeStageID: nil,
            focusedWindowID: nil,
            displays: [],
            stages: [],
            windows: [],
            availablePresets: [],
            runningAppBundleIDs: []
        )
        let req = AIStagingTransportRequest(
            provider: .openAI,
            endpointURLString: "https://api.openai.com/v1/chat/completions",
            modelIdentifier: "gpt-5",
            userPrompt: "Arrange",
            snapshot: snap
        )
        _ = try await transport.sendStagingRequest(req)
        let sentBody = try #require(http.recordedRequests.last?.httpBody)
        let sentJSON = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(sentJSON["max_completion_tokens"] != nil)
        #expect(sentJSON["max_tokens"] == nil)
        #expect(sentJSON["temperature"] == nil)

        // 2. UserActionRunner spaced executable path
        let dir = try makeTempDir("b2a space dir")
        defer { try? FileManager.default.removeItem(at: dir) }
        let scriptURL = dir.appendingPathComponent("run helper.sh", isDirectory: false)
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let runner = UserActionRunner(
            library: UserActionLibrary(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false)),
            actionDispatcher: RecordingActionDispatcher()
        )
        let action = UserActionRecord(name: "Spaced Script", kind: .command, target: scriptURL.path, arguments: ["--flag"])
        let procReq = runner.makeProcessRequest(from: action)
        #expect(procReq.executablePath == scriptURL.path)
        #expect(procReq.arguments == ["--flag"])

        // 3. SettingsBackupCoordinator.resetAllSettingsToDefaults clears shared bundles, rules, exclusions & preset assignments
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()
        harness.container.settingsViewModel.setSharedBundleIDs(["com.apple.Notes"])
        try harness.container.appRoutingRuleStore.setFloatingBundleIDs(["com.apple.Calculator"], persist: true)
        try harness.container.appRoutingRuleStore.upsertRule(
            AppRoutingRule(bundleIdentifier: "com.apple.Safari", targetStageName: "Focus"),
            persist: true
        )
        let stageID = try #require(harness.container.stageManager.stages.first?.id)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stageID, persist: true)

        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.stageWindowPolicy.sharedBundleIDs().isEmpty)
        #expect(harness.container.appRoutingRuleStore.allRules().isEmpty)
        #expect(harness.container.appRoutingRuleStore.floatingBundleIDs().isEmpty)
        #expect(harness.container.tabbedPresetStore.allStageAssignments().isEmpty)

        // 4. BrowserTabScripting OS_WIN / OS_TAB parsing and unknown prefix safety
        let scripting = BrowserTabScripting(executor: FakeAppleScriptExecutor())
        let safariScript = scripting.buildSaveScript(bundleIdentifier: "com.apple.Safari", dialect: .safari)
        #expect(safariScript.contains("\"OS_WIN\" & tabChar &"))
        #expect(safariScript.contains("\"OS_TAB\" & tabChar &"))
        let osParsed = BrowserTabScripting.parseSaveOutput(
            "OS_WIN\t1\tDocs\nOS_TAB\t1\t1\thttps://apple.com\tApple\n",
            bundleIdentifier: "com.apple.Safari"
        )
        let unknownParsed = BrowserTabScripting.parseSaveOutput(
            "LEGACY_WIN\t1\tDocs\nLEGACY_TAB\t1\t1\thttps://apple.com\tApple\n",
            bundleIdentifier: "com.apple.Safari"
        )
        #expect(osParsed.count == 1)
        #expect(osParsed[0].tabs.first?.urlString == "https://apple.com")
        #expect(unknownParsed.isEmpty)
    }

    @Test("P1-7: Overlays fix 4-pane junction drag, 1-window Native strip close, toast width, edge clamping & hostingView reuse")
    func overlayRegressionsP17() {
        // 1. BSPResizeOverlay 4-pane junction drag keeps both splits active with linear ratios
        let hSplitID = UUID()
        let vSplitID = UUID()
        let container = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let hHandle = TileSplitHandle(
            splitID: hSplitID,
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: container,
            dividerFrame: CGRect(x: 497, y: 0, width: 6, height: 1000),
            firstFrame: CGRect(x: 0, y: 0, width: 497, height: 1000),
            secondFrame: CGRect(x: 503, y: 0, width: 497, height: 1000)
        )
        let vHandle = TileSplitHandle(
            splitID: vSplitID,
            axis: .vertical,
            ratio: 0.5,
            containerFrame: container,
            dividerFrame: CGRect(x: 0, y: 497, width: 1000, height: 6),
            firstFrame: CGRect(x: 0, y: 0, width: 1000, height: 497),
            secondFrame: CGRect(x: 0, y: 503, width: 1000, height: 497)
        )
        let resize = BSPResizeOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { resize.teardown() }
        resize.showHandles([hHandle, vHandle], primaryDisplayHeight: 1080)

        for step in [20.0, 60.0, 100.0] {
            let delta = CGSize(width: step, height: step)
            _ = resize.updateDrag(splitID: hSplitID, cgDelta: delta)
            _ = resize.updateDrag(splitID: vSplitID, cgDelta: delta)
        }
        #expect(resize.draggingSplitIDs == Set([hSplitID, vSplitID]))
        let finalH = resize.endDrag(splitID: hSplitID, cgDelta: CGSize(width: 100, height: 100))
        let finalV = resize.endDrag(splitID: vSplitID, cgDelta: CGSize(width: 100, height: 100))
        #expect(abs((finalH ?? 0) - 0.6) < 0.001)
        #expect(abs((finalV ?? 0) - 0.6) < 0.001)
        #expect(resize.isResizingDivider == false)

        // 2. NativeTabGroupStripOverlay closes stale strip when group drops to 1 window
        let strip = NativeTabGroupStripOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { strip.teardown() }
        let gid = UUID()
        let w1 = WindowID(1)
        let w2 = WindowID(2)
        strip.sync(
            groups: [
                NativeTabGroup(id: gid, displayStableKey: "d1", frame: CGRect(x: 100, y: 100, width: 500, height: 400), windowIDs: [w1, w2], activeWindowID: w1)
            ],
            windowTitles: [w1: "One", w2: "Two"],
            primaryDisplayHeight: 1080
        )
        #expect(strip.activePanels[gid] != nil)
        strip.sync(
            groups: [
                NativeTabGroup(id: gid, displayStableKey: "d1", frame: CGRect(x: 100, y: 100, width: 500, height: 400), windowIDs: [w1], activeWindowID: w1)
            ],
            windowTitles: [w1: "One"],
            primaryDisplayHeight: 1080
        )
        #expect(strip.activePanels[gid] == nil)

        // 3. TileToast width for CJK subtitle, WindowHighlight & MenuBarHoverTooltip hostingView reuse + edge clamp
        let toast = TileToastController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { toast.teardown() }
        toast.show(title: "OK", subtitle: nil, onScreen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let narrowWidth = toast.activePanel?.frame.width ?? 0
        toast.show(
            title: "对齐",
            subtitle: "这是一个非常长的中文副标题用于验证提示胶囊自适应宽度扩展效果",
            onScreen: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let wideWidth = toast.activePanel?.frame.width ?? 0
        #expect(wideWidth > narrowWidth + 40)

        let highlight = WindowHighlightOverlayController(orderPanelsOnScreen: false)
        defer { highlight.teardown() }
        highlight.flash(cgFrame: CGRect(x: 100, y: 100, width: 400, height: 300), primaryDisplayHeight: 1080)
        let firstHighlightContent = highlight.activePanel?.contentView
        highlight.flash(cgFrame: CGRect(x: 200, y: 150, width: 420, height: 310), primaryDisplayHeight: 1080)
        #expect(firstHighlightContent != nil)
        #expect(highlight.activePanel?.contentView === firstHighlightContent)

        let tooltip = MenuBarHoverTooltipPresenter(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { tooltip.teardown() }
        let snapshot = MenuBarHoverTooltipSnapshot(stageName: "Stage 1", stageIndex: 0, totalStages: 3, modeTitle: "Native", windowCount: 2)
        tooltip.show(
            snapshot: snapshot,
            anchorAppKitFrame: CGRect(x: 1410, y: 876, width: 24, height: 22),
            screenVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let firstTooltipHost = tooltip.activeHostingView
        let panelFrame = tooltip.activePanel?.frame ?? .zero
        #expect(panelFrame.maxX <= 1432.5)
        #expect(panelFrame.maxY <= 867.5)

        tooltip.show(
            snapshot: MenuBarHoverTooltipSnapshot(stageName: "Stage 2", stageIndex: 1, totalStages: 3, modeTitle: "Bento", windowCount: 4),
            anchorAppKitFrame: CGRect(x: 10, y: 876, width: 24, height: 22),
            screenVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        #expect(tooltip.activeHostingView === firstTooltipHost)
        #expect((tooltip.activePanel?.frame.minX ?? 0) >= 7.5)
    }
}
