import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 3 Cross-Feature Pairwise Tests (Wave 2 Part A: T3-PW-01, 02, 07, 08, 09)")
struct Tier3Wave2PartATests {

    private final class RaiseGate: @unchecked Sendable {
        private var enteredContinuation: CheckedContinuation<Void, Never>?
        private var releaseContinuation: CheckedContinuation<Void, Never>?
        private var didEnter = false
        private var didRelease = false
        private let lock = NSLock()

        func enterAndWaitIfNeeded() async {
            let shouldWait: Bool = lock.withLock {
                if didEnter { return false }
                didEnter = true
                return true
            }
            guard shouldWait else { return }

            let entered = lock.withLock {
                let cont = enteredContinuation
                enteredContinuation = nil
                return cont
            }
            entered?.resume()

            await withCheckedContinuation { continuation in
                let alreadyReleased = lock.withLock { () -> Bool in
                    if didRelease { return true }
                    releaseContinuation = continuation
                    return false
                }
                if alreadyReleased {
                    continuation.resume()
                }
            }
        }

        func waitUntilEntered() async {
            let alreadyEntered = lock.withLock { didEnter }
            if alreadyEntered { return }
            await withCheckedContinuation { continuation in
                let nowEntered = lock.withLock { () -> Bool in
                    if didEnter { return true }
                    enteredContinuation = continuation
                    return false
                }
                if nowEntered {
                    continuation.resume()
                }
            }
        }

        func release() {
            let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                didRelease = true
                let c = releaseContinuation
                releaseContinuation = nil
                return c
            }
            cont?.resume()
        }
    }

    private final class CompletionCounter: @unchecked Sendable {
        private struct State: Sendable {
            var count = 0
            var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func increment() {
            let ready = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.count += 1
                let current = state.count
                var satisfied: [CheckedContinuation<Void, Never>] = []
                state.waiters.removeAll { waiter in
                    if current >= waiter.target {
                        satisfied.append(waiter.continuation)
                        return true
                    }
                    return false
                }
                return satisfied
            }
            for waiter in ready {
                waiter.resume()
            }
        }

        func waitUntil(count target: Int) async {
            await withCheckedContinuation { continuation in
                let alreadySatisfied = lock.withLock { state -> Bool in
                    if state.count >= target {
                        return true
                    }
                    state.waiters.append((target: target, continuation: continuation))
                    return false
                }
                if alreadySatisfied {
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - T3-PW-01: F06 × F08 (EnhancedUITransactionCoordinator × SkyLight Stash)

    @Test("T3-PW-01: F06×F08 Compositor freeze + per-PID EnhancedUI lease acquire/restore across SkyLight stash, degradation, and error")
    @MainActor
    func enhancedUILeaseAndCompositorFreezeWithSkyLightStash() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw01")
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let monitor = E2ELayoutFixtures.makeMonitor()
        let displaySpaces = E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])

        let pid1: pid_t = 5101
        let pid2: pid_t = 5102
        let pid3: pid_t = 5103
        let w1 = WindowID(101)
        let w2 = WindowID(102)
        let w3 = WindowID(103)

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: displaySpaces
        )
        fakeSkyLight.configure { state in
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [1]
            state.windowSpaces[w3] = [1]
            state.windowAlphas[w1] = 1.0
            state.windowAlphas[w2] = 1.0
            state.windowAlphas[w3] = 1.0
        }

        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let freezer = E2EBridgeCompositorFreezer(spaceBridge: spaceBridge)

        let fakeAX = E2EFakeAXClient(trusted: true)
        fakeAX.setWindows([
            E2ELayoutFixtures.makeAXWindowSnapshot(
                id: w1.rawValue,
                pid: pid1,
                title: "Editor",
                frame: CGRect(x: 20, y: 40, width: 700, height: 600),
                isFocused: true
            ),
        ], for: pid1)
        fakeAX.setWindows([
            E2ELayoutFixtures.makeAXWindowSnapshot(
                id: w2.rawValue,
                pid: pid2,
                title: "Browser",
                frame: CGRect(x: 740, y: 40, width: 700, height: 600)
            ),
        ], for: pid2)
        fakeAX.setWindows([
            E2ELayoutFixtures.makeAXWindowSnapshot(
                id: w3.rawValue,
                pid: pid3,
                title: "Notes",
                frame: CGRect(x: 100, y: 80, width: 640, height: 500),
                isFocused: true
            ),
        ], for: pid3)

        // PID 1 & 2 start with AXEnhancedUserInterface = true; PID 3 has it disabled.
        fakeAX.setEnhancedUI(true, for: pid1)
        fakeAX.setEnhancedUI(true, for: pid2)
        fakeAX.setEnhancedUI(false, for: pid3)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let enhancedUI = EnhancedUITransactionCoordinator(
            axClient: fakeAX,
            scheduler: registry,
            compositorFreezer: freezer
        )
        let windowAccessibility = WindowAccessibility(
            axClient: fakeAX,
            scheduler: registry,
            enhancedUICoordinator: enhancedUI,
            pidLookup: { _ in nil }
        )
        windowAccessibility.registerWindow(w1, pid: pid1)
        windowAccessibility.registerWindow(w2, pid: pid2)
        windowAccessibility.registerWindow(w3, pid: pid3)

        let fileLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { fileLock.release() }
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: fileLock,
            now: { fixedDate }
        )
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let frameParker = E2EFakeWindowFrameParker()
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            miniaturizer: miniaturizer,
            frameParker: frameParker,
            now: { fixedDate }
        )

        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        let nativeSpace = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver()
        )
        let exposure = E2EFakeDesktopExposureProvider()
        let topology = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let t1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1.rawValue,
            pid: pid1,
            bundleIdentifier: "com.test.editor",
            appName: "Editor",
            title: "Editor",
            frame: CGRect(x: 20, y: 40, width: 700, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let t2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.rawValue,
            pid: pid2,
            bundleIdentifier: "com.test.browser",
            appName: "Browser",
            title: "Browser",
            frame: CGRect(x: 740, y: 40, width: 700, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let t3 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3.rawValue,
            pid: pid3,
            bundleIdentifier: "com.test.notes",
            appName: "Notes",
            title: "Notes",
            frame: CGRect(x: 100, y: 80, width: 640, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let tracker = E2EFakeWindowTracker(windows: [t1, t2, t3], focusedWindowID: w1)

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpace,
            desktopExposure: exposure,
            topologyProvider: topology,
            windowTracker: tracker,
            windowAccessibility: windowAccessibility,
            stashJournal: stashJournal,
            now: { fixedDate }
        )
        try await stageManager.bootstrap()
        defer { stageManager.shutdownCleanly() }

        let stageA = try #require(stageManager.stages.first)
        let stageB = try await stageManager.createStage(
            name: "Stage B",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(w3, toStageID: stageB.id)

        // 1. Apply batch frames on Stage A (PID 1 & PID 2) -> RL2 disables & restores EnhancedUI + freezes compositor.
        let batchResults = try await windowAccessibility.applyBatchFrames([
            WindowFrameMutation(windowID: w1, pid: pid1, frame: CGRect(x: 0, y: 25, width: 960, height: 1015)),
            WindowFrameMutation(windowID: w2, pid: pid2, frame: CGRect(x: 960, y: 25, width: 960, height: 1015)),
        ])
        #expect(batchResults.count == 2)
        #expect(batchResults.allSatisfy { $0.succeeded })
        #expect(enhancedUI.activeLeaseDepth(for: pid1) == 0)
        #expect(enhancedUI.activeLeaseDepth(for: pid2) == 0)
        #expect(fakeAX.currentEnhancedUI(for: pid1) == true)
        #expect(fakeAX.currentEnhancedUI(for: pid2) == true)
        #expect(fakeAX.currentEnhancedUI(for: pid3) == false)
        #expect(freezer.disableCallCount == 1)
        #expect(freezer.reenableCallCount == 1)
        #expect(freezer.activeTokenCount == 0)
        #expect(spaceBridge.currentFreezeDepth == 0)

        let trace = fakeAX.writeTrace
        let pid1DisableIdx = try #require(trace.firstIndex(of: .setEnhancedUI(pid: pid1, enabled: false)))
        let pid1FrameIdx = try #require(trace.firstIndex(of: .setFrame(pid: pid1, windowID: w1, frame: CGRect(x: 0, y: 25, width: 960, height: 1015))))
        let pid1RestoreIdx = try #require(trace.firstIndex(of: .setEnhancedUI(pid: pid1, enabled: true)))
        #expect(pid1DisableIdx < pid1FrameIdx)
        #expect(pid1FrameIdx < pid1RestoreIdx)

        // 2. Switch Stage A -> Stage B (SkyLight private space stash + compositor freeze + AX raise/focus).
        let switchToB = try await stageManager.switchToStage(stageB.id, reason: .userAction)
        guard case let .switched(summaryB) = switchToB else {
            Issue.record("Expected .switched to Stage B, got \(switchToB)")
            return
        }
        #expect(summaryB.stashMethodUsed == .privateSpace)
        #expect(summaryB.stashedWindowCount == 2)
        #expect(fakeAX.raisedWindows.contains(w3))
        #expect(fakeAX.focusedWindows.contains(w3))
        #expect(spaceBridge.currentFreezeDepth == 0)

        let skySnapshot1 = fakeSkyLight.snapshot()
        #expect(skySnapshot1.disableUpdateCount == skySnapshot1.reenableUpdateCount)
        #expect(skySnapshot1.disableUpdateCount >= 2)
        #expect(skySnapshot1.freezeHistory.first == "disable")
        #expect(skySnapshot1.freezeHistory.last == "reenable")

        // 3. Inject SkyLight space-move failure -> StashDegradation fallback + EnhancedUI lease still paired.
        fakeSkyLight.configure { $0.failSpaceMove = true }
        let switchToA = try await stageManager.switchToStage(stageA.id, reason: .userAction)
        guard case let .switched(summaryA) = switchToA else {
            Issue.record("Expected .switched to Stage A under degradation, got \(switchToA)")
            return
        }
        #expect(summaryA.stashMethodUsed == .alphaOffscreenHide)
        #expect(summaryA.degradationReason == .spaceMoveFailed)
        #expect(stageManager.activeStageID == stageA.id)
        #expect(spaceBridge.currentFreezeDepth == 0)

        // 4. Exhaust all SkyLight & fallback strategies so WindowSpaceStash throws inside an EnhancedUI batch lease.
        fakeSkyLight.configure {
            $0.failSpaceCreate = true
            $0.failSpaceMove = true
            $0.failSetWindowAlpha = true
        }
        miniaturizer.configure { $0.failMiniaturize = true }

        var caughtStashError = false
        do {
            _ = try await enhancedUI.withBatchLease(for: [pid1, pid2], freezeCompositor: true) {
                try windowStash.stashWindows([
                    StashWindowRequest(
                        windowID: w1,
                        pid: pid1,
                        stageID: stageA.id,
                        displayUUID: monitor.fingerprint.displayUUID
                    ),
                    StashWindowRequest(
                        windowID: w2,
                        pid: pid2,
                        stageID: stageA.id,
                        displayUUID: monitor.fingerprint.displayUUID
                    ),
                ])
            }
        } catch let error as WindowSpaceStashError {
            if case .allDegradationMethodsFailed = error {
                caughtStashError = true
            }
        }
        #expect(caughtStashError)

        // RL2 + RL3 guarantees even after throw: every PID lease restored, compositor thawed.
        #expect(enhancedUI.activeLeaseDepth(for: pid1) == 0)
        #expect(enhancedUI.activeLeaseDepth(for: pid2) == 0)
        #expect(fakeAX.currentEnhancedUI(for: pid1) == true)
        #expect(fakeAX.currentEnhancedUI(for: pid2) == true)
        #expect(freezer.disableCallCount == freezer.reenableCallCount)
        #expect(freezer.activeTokenCount == 0)
        #expect(spaceBridge.currentFreezeDepth == 0)

        // Also verify StageManager.switchToStage throws cleanly without leaking compositor freeze.
        var caughtSwitchError = false
        do {
            _ = try await stageManager.switchToStage(stageB.id, reason: .userAction)
            Issue.record("Expected StageManager.switchToStage to throw WindowSpaceStashError")
        } catch is WindowSpaceStashError {
            caughtSwitchError = true
        }
        #expect(caughtSwitchError)
        #expect(stageManager.activeStageID == stageA.id)
        #expect(spaceBridge.currentFreezeDepth == 0)
        let finalSky = fakeSkyLight.snapshot()
        #expect(finalSky.disableUpdateCount == finalSky.reenableUpdateCount)
        #expect(fakeAX.mainThreadCallCount == 0)
    }

    // MARK: - T3-PW-02: F08 × F11 (StashDegradation × StageSwitchRequestArbiter)

    @Test("T3-PW-02: F08×F11 Rapid 3-switch burst under SkyLight spaceCreate failure coalesces via arbiter and restores cleanly")
    @MainActor
    func stashDegradationWithRapidArbiterBurst() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw02")
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_100)
        let monitor = E2ELayoutFixtures.makeMonitor()
        let displaySpaces = E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])

        let w1 = WindowID(111)
        let w2 = WindowID(112)
        let w3 = WindowID(113)
        let frame1 = CGRect(x: 40, y: 50, width: 700, height: 500)
        let frame2 = CGRect(x: 80, y: 70, width: 760, height: 540)
        let frame3 = CGRect(x: 120, y: 90, width: 820, height: 580)

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: displaySpaces
        )
        fakeSkyLight.configure { state in
            state.failSpaceCreate = true
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [1]
            state.windowSpaces[w3] = [1]
            state.windowAlphas[w1] = 1.0
            state.windowAlphas[w2] = 1.0
            state.windowAlphas[w3] = 1.0
        }

        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let fileLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { fileLock.release() }
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: fileLock,
            now: { fixedDate }
        )
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let frameParker = E2EFakeWindowFrameParker()
        frameParker.configure { state in
            state.frames[w1] = PersistedRect(frame1)
            state.frames[w2] = PersistedRect(frame2)
            state.frames[w3] = PersistedRect(frame3)
        }
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            miniaturizer: miniaturizer,
            frameParker: frameParker,
            now: { fixedDate }
        )

        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        let nativeSpace = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver()
        )
        let exposure = E2EFakeDesktopExposureProvider()
        let topology = E2EFakeDisplayTopologyProvider(monitors: [monitor])
        let applier = E2EGatedWindowFrameApplier()

        let t1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1.rawValue,
            pid: 5201,
            title: "Win 1",
            frame: frame1,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let t2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.rawValue,
            pid: 5202,
            title: "Win 2",
            frame: frame2,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let t3 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3.rawValue,
            pid: 5203,
            title: "Win 3",
            frame: frame3,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let tracker = E2EFakeWindowTracker(windows: [t1, t2, t3], focusedWindowID: w1)

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpace,
            desktopExposure: exposure,
            topologyProvider: topology,
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal,
            now: { fixedDate }
        )
        try await stageManager.bootstrap()
        defer { stageManager.shutdownCleanly() }

        let s1 = try #require(stageManager.stages.first)
        let s2 = try await stageManager.createStage(name: "Stage 2", primaryDisplayKey: monitor.stableKey)
        let s3 = try await stageManager.createStage(name: "Stage 3", primaryDisplayKey: monitor.stableKey)
        try await stageManager.assignWindow(w2, toStageID: s2.id)
        try await stageManager.assignWindow(w3, toStageID: s3.id)

        // Hold switch #1 (to s2) in-flight at raiseWindow(w2) so rapid burst #2a/#2b & #3 hit arbiter's pending slot.
        let gate = RaiseGate()
        applier.setOnRaiseWindow { wid in
            if wid == w2 {
                await gate.enterAndWaitIfNeeded()
            }
        }

        let task1 = Task { @MainActor in
            try await stageManager.switchToStage(s2.id, reason: .shortcut)
        }
        await gate.waitUntilEntered()

        let burstDone = CompletionCounter()
        let task2a: Task<StageSwitchResult, Error> = Task { @MainActor in
            defer { burstDone.increment() }
            return try await stageManager.switchToStage(s1.id, reason: .shortcut)
        }
        let task2b: Task<StageSwitchResult, Error> = Task { @MainActor in
            defer { burstDone.increment() }
            return try await stageManager.switchToStage(s1.id, reason: .shortcut)
        }
        // Once 1 of {task2a, task2b} completes as coalesced, the other is guaranteed in arbiter's pending slot.
        await burstDone.waitUntil(count: 1)

        let task3 = Task { @MainActor in
            try await stageManager.switchToStage(s3.id, reason: .shortcut)
        }
        // Deterministically wait for task3 to supersede the remaining pending request before releasing gate.
        await burstDone.waitUntil(count: 2)

        gate.release()

        let res1 = try await task1.value
        let res2a = try await task2a.value
        let res2b = try await task2b.value
        let res3 = try await task3.value

        guard case let .switched(summary1) = res1 else {
            Issue.record("Expected task1 to finish .switched(s2), got \(res1)")
            return
        }
        #expect(summary1.toStageID == s2.id)
        #expect(summary1.stashMethodUsed == .alphaOffscreenHide)
        #expect(summary1.degradationReason == .privateSpaceCreateFailed)

        let burstResults = [res2a, res2b]
        #expect(burstResults.contains(.coalesced(supersededBy: s1.id)))
        #expect(burstResults.contains(.coalesced(supersededBy: s3.id)))

        guard case let .switched(summary3) = res3 else {
            Issue.record("Expected task3 to win .switched(s3), got \(res3)")
            return
        }
        #expect(summary3.toStageID == s3.id)
        #expect(summary3.stashMethodUsed == .alphaOffscreenHide)
        #expect(stageManager.activeStageID == s3.id)
        #expect(stageManager.lastDegradationMode == .alphaOffscreenHide)
        #expect(stageManager.lastDegradationReason == .privateSpaceCreateFailed)

        // w3 must be visible (alpha 1.0, unparked); w1 & w2 must be stashed via alphaOffscreenHide.
        let midSky = fakeSkyLight.snapshot()
        let midParker = frameParker.snapshot()
        #expect(midSky.windowAlphas[w3] == 1.0)
        #expect(midSky.windowAlphas[w1] == 0.0)
        #expect(midSky.windowAlphas[w2] == 0.0)
        #expect(!midParker.parkedWindows.contains(w3))
        #expect(midParker.parkedWindows.contains(w1))
        #expect(midParker.parkedWindows.contains(w2))
        #expect(midSky.disableUpdateCount == midSky.reenableUpdateCount)

        // Switch back through s1 and shutdownCleanly -> zero orphaned invisible windows.
        _ = try await stageManager.switchToStage(s1.id, reason: .userAction)
        #expect(fakeSkyLight.snapshot().windowAlphas[w1] == 1.0)
        #expect(frameParker.snapshot().restoredFrames[w1] == PersistedRect(frame1))

        stageManager.shutdownCleanly()
        let postShutdownSky = fakeSkyLight.snapshot()
        let postShutdownParker = frameParker.snapshot()
        #expect(postShutdownSky.windowAlphas[w1] == 1.0)
        #expect(postShutdownSky.windowAlphas[w2] == 1.0)
        #expect(postShutdownSky.windowAlphas[w3] == 1.0)
        #expect(postShutdownParker.parkedWindows.isEmpty)
        #expect(try stashJournal.pendingRescueEntries().isEmpty)
    }

    // MARK: - T3-PW-07: F08 × F13 (NativeSpaceCoordinator × TileEngine BSP & WindowBehaviorRules)

    @Test("T3-PW-07: F08×F13 Native fullscreen window is excluded from BSP reflow so sibling windows tile cleanly")
    func nativeFullScreenWindowExcludedFromBSP() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let safeArea = monitor.safeAreaFrame
        let fullscreenSpaceID: CGSSpaceID = 20

        let w1 = WindowID(201)
        let w2 = WindowID(202)
        let w3 = WindowID(203)

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1"),
                        SkyLightSpaceDescriptor(spaceID: fullscreenSpaceID, type: .fullscreen, uuid: "FS-SPACE-20"),
                    ]
                ),
            ]
        )
        fakeSkyLight.configure { state in
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [fullscreenSpaceID]
            state.windowSpaces[w3] = [1]
        }

        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let nativeSpace = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver()
        )

        #expect(nativeSpace.isWindowInNativeFullScreen(windowID: w1) == false)
        #expect(nativeSpace.isWindowInNativeFullScreen(windowID: w2) == true)
        #expect(nativeSpace.isWindowInNativeFullScreen(windowID: w3) == false)

        let w2Record = WindowIdentityRecord(
            windowID: w2,
            pid: 5302,
            bundleIdentifier: "com.apple.Safari",
            title: "Fullscreen Video",
            displayKey: monitor.stableKey,
            lastKnownFrame: PersistedRect(monitor.frame),
            isNativeFullScreen: nativeSpace.isWindowInNativeFullScreen(windowID: w2)
        )
        #expect(nativeSpace.isWindowEligibleForStageStash(w2Record) == false)

        let engine = TileEngine()
        let planner = AutoBSPPlanner(engine: engine)
        let stageID = StageID()
        let gap: CGFloat = 8.0

        // Initially all 3 windows were in the BSP tree before w2 entered native fullscreen.
        let initialTree = planner.buildBalanced(
            windowIDs: [w1, w2, w3],
            stageID: stageID,
            displayStableKey: monitor.stableKey,
            safeArea: safeArea,
            gap: gap
        )
        #expect(initialTree.allWindowIDs == [w1, w2, w3])

        let rules = WindowBehaviorRules(defaultMode: .native)
        let candidates = [
            E2ELayoutFixtures.makeLayoutCandidate(
                id: w1.rawValue,
                pid: 5301,
                bundleIdentifier: "com.apple.Terminal",
                title: "Term",
                displayStableKey: monitor.stableKey,
                isFullscreen: nativeSpace.isWindowInNativeFullScreen(windowID: w1)
            ),
            E2ELayoutFixtures.makeLayoutCandidate(
                id: w2.rawValue,
                pid: 5302,
                bundleIdentifier: "com.apple.Safari",
                title: "Fullscreen Video",
                frame: monitor.frame,
                displayStableKey: monitor.stableKey,
                isFullscreen: nativeSpace.isWindowInNativeFullScreen(windowID: w2)
            ),
            E2ELayoutFixtures.makeLayoutCandidate(
                id: w3.rawValue,
                pid: 5303,
                bundleIdentifier: "com.apple.TextEdit",
                title: "Notes",
                displayStableKey: monitor.stableKey,
                isFullscreen: nativeSpace.isWindowInNativeFullScreen(windowID: w3)
            ),
        ]

        let reconciled = planner.reconcile(
            existing: initialTree,
            candidates: candidates,
            eligibility: rules,
            stageMode: .native,
            safeArea: safeArea,
            gap: gap
        )
        #expect(reconciled.allWindowIDs == [w1, w3])

        let resolvedFrames = engine.resolveFrames(tree: reconciled, in: safeArea, gap: gap)
        #expect(resolvedFrames[w2] == nil)
        let f1 = try #require(resolvedFrames[w1])
        let f3 = try #require(resolvedFrames[w3])
        #expect(safeArea.contains(f1))
        #expect(safeArea.contains(f3))
        #expect(!f1.intersects(f3))
        #expect(abs((f3.minX - f1.maxX) - gap) <= 0.5)

        // Apply reconciled BSP frames via AnimationWindowWriter -> w2 is untouched.
        let mailbox = AnimationWriteMailbox()
        let applier = E2EGatedWindowFrameApplier()
        let writer = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: applier,
            nativeSpaceCoordinator: nativeSpace
        )
        await writer.start()

        let animator = TileAnimator(
            mailbox: mailbox,
            nativeSpaceCoordinator: nativeSpace,
            enableDisplayLink: false
        )
        applier.setBatchGateEnabled(true)
        let didStart = animator.setTargets(resolvedFrames, animated: false)
        #expect(didStart == true)

        await applier.waitUntilBatchEntered()
        applier.releaseNextBatchGate()
        applier.setBatchGateEnabled(false)
        await writer.stop()

        let latestFrames = applier.latestFramesByWindow
        #expect(latestFrames[w1] == f1)
        #expect(latestFrames[w3] == f3)
        #expect(latestFrames[w2] == nil)
    }

    // MARK: - T3-PW-08: F06 × F14 (AXReadBudget / Cooldown × AnimationWriteMailbox / TileAnimator)

    @Test("T3-PW-08: F06×F14 60 spring steps coalesce in single-slot mailbox; cooled PID A skipped while PID B converges on AppAXThread")
    func mailboxCoalescingAndCooldownIsolation() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let pidA: pid_t = 6101
        let pidB: pid_t = 6102
        let wA = WindowID(211)
        let wB = WindowID(212)

        let startA = CGRect(x: 0, y: 25, width: 300, height: 400)
        let targetA = CGRect(x: 0, y: 25, width: 900, height: 1000)
        let startB = CGRect(x: 960, y: 25, width: 300, height: 400)
        let targetB = CGRect(x: 960, y: 25, width: 960, height: 1000)

        let fakeAX = E2EFakeAXClient(trusted: true)
        fakeAX.setWindows([
            E2ELayoutFixtures.makeAXWindowSnapshot(id: wA.rawValue, pid: pidA, title: "Hung App", frame: startA),
        ], for: pidA)
        fakeAX.setWindows([
            E2ELayoutFixtures.makeAXWindowSnapshot(id: wB.rawValue, pid: pidB, title: "Healthy App", frame: startB),
        ], for: pidB)
        fakeAX.setEnhancedUI(true, for: pidA)
        fakeAX.setEnhancedUI(true, for: pidB)

        let clock = E2EMutableClock()
        let cooldown = AXUnresponsiveProcessCooldown(
            failureThreshold: 2,
            baseCooldown: 10.0,
            maxCooldown: 30.0,
            now: { clock.now }
        )
        let readBudget = AXReadBudget(
            tickDuration: 1.0,
            maxReadsPerPIDPerTick: 2,
            maxGlobalReadsPerTick: 100,
            now: { clock.now }
        )
        let registry = AppAXThreadRegistry(
            cooldown: cooldown,
            observeWorkspaceNotifications: false
        )
        defer { registry.shutdownAll() }

        let enhancedUI = EnhancedUITransactionCoordinator(
            axClient: fakeAX,
            scheduler: registry
        )
        let windowAccessibility = WindowAccessibility(
            axClient: fakeAX,
            scheduler: registry,
            enhancedUICoordinator: enhancedUI,
            readBudget: readBudget,
            pidLookup: { _ in nil }
        )
        windowAccessibility.registerWindow(wA, pid: pidA)
        windowAccessibility.registerWindow(wB, pid: pidB)

        // Trip PID A into AXUnresponsiveProcessCooldown and consume its AXReadBudget tick quota.
        fakeAX.setEnumerateError(.cannotComplete(pidA), for: pidA)
        for _ in 0..<2 {
            do {
                _ = try await windowAccessibility.enumerateWindows(pid: pidA)
                Issue.record("Expected enumerateWindows(pidA) to fail with cannotComplete")
            } catch AXClientError.cannotComplete {
                // Expected failure driving cooldown.
            }
        }
        #expect(cooldown.isInCooldown(pid: pidA) == true)
        #expect(cooldown.isInCooldown(pid: pidB) == false)
        #expect(readBudget.remaining(for: pidA) == 0)
        #expect(readBudget.remaining(for: pidB) == 2)

        // Per-PID mailboxes, animators, and writers wired to the shared real WindowAccessibility (RL1 + RL5).
        let springConfig = SpringConfiguration(
            stiffness: 40.0,
            dampingRatio: 0.90,
            convergenceThreshold: 0.25,
            maxDeltaTime: 1.0 / 30.0
        )
        let mailboxA = AnimationWriteMailbox()
        let mailboxB = AnimationWriteMailbox()
        let animatorA = TileAnimator(configuration: springConfig, mailbox: mailboxA, enableDisplayLink: false)
        let animatorB = TileAnimator(configuration: springConfig, mailbox: mailboxB, enableDisplayLink: false)

        animatorA.setTargets([wA: targetA], currentFrames: [wA: startA], animated: true)
        animatorB.setTargets([wB: targetB], currentFrames: [wB: startB], animated: true)

        // Push 60 spring steps into each mailbox while writers are idle -> RL5 single-slot overwrite (zero backlog).
        for _ in 0..<60 {
            let emittedA = animatorA.step(dt: 1.0 / 240.0)
            let emittedB = animatorB.step(dt: 1.0 / 240.0)
            #expect(!emittedA.isEmpty)
            #expect(!emittedB.isEmpty)
        }

        let preDrainA = mailboxA.metrics
        let preDrainB = mailboxB.metrics
        #expect(preDrainA.totalPublished == 60)
        #expect(preDrainA.overwrittenCount == 59)
        #expect(preDrainA.hasPending == true)
        #expect(preDrainB.totalPublished == 60)
        #expect(preDrainB.overwrittenCount == 59)
        #expect(preDrainB.hasPending == true)

        let writerA = AnimationWindowWriter(mailbox: mailboxA, windowApplier: windowAccessibility)
        let writerB = AnimationWindowWriter(mailbox: mailboxB, windowApplier: windowAccessibility)
        await writerA.start()
        await writerB.start()

        // Wait for the single latest batch from the 60-step burst to be consumed by both writers.
        let burstDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < burstDeadline {
            let sA = await writerA.stats()
            let sB = await writerB.stats()
            if sA.writeErrors >= 1 && sB.batchesProcessed >= 1 {
                break
            }
            await Task.yield()
        }

        let midStatsA = await writerA.stats()
        let midStatsB = await writerB.stats()
        #expect(midStatsA.writeErrors >= 1)
        #expect(midStatsA.framesApplied == 0)
        #expect(midStatsB.batchesProcessed == 1)
        #expect(midStatsB.framesApplied == 1)

        // Step animatorB to full convergence so PID B receives its exact final frame.
        for _ in 0..<240 {
            if !animatorB.isAnimating { break }
            _ = animatorB.step(dt: 1.0 / 30.0)
        }
        #expect(animatorB.isAnimating == false)

        let convergenceDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < convergenceDeadline {
            if fakeAX.setFrameHistory.last(where: { $0.windowID == wB })?.frame == targetB {
                break
            }
            await Task.yield()
        }

        await writerA.stop()
        await writerB.stop()

        let finalStatsB = await writerB.stats()
        #expect(finalStatsB.framesApplied < 60)
        #expect(fakeAX.setFrameHistory.last(where: { $0.windowID == wB })?.frame == targetB)
        #expect(fakeAX.setFrameHistory.filter { $0.windowID == wA }.isEmpty)
        #expect(fakeAX.currentEnhancedUI(for: pidB) == true)
        #expect(fakeAX.mainThreadCallCount == 0)
    }

    // MARK: - T3-PW-09: F13 × F14 (TileEngine / AutoBSPPlanner × LayoutUndoStack & TileAnimator)

    @Test("T3-PW-09: F13×F14 BSP insert, resize, swap + two LayoutUndoStack pops animate cleanly back via TileAnimator")
    func bspTransformationsWithTwoStepLayoutUndoAndAnimation() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let monitor = E2ELayoutFixtures.makeMonitor()
        let safeArea = monitor.safeAreaFrame
        let stageID = StageID()
        let gap: CGFloat = 10.0

        let w1 = WindowID(301)
        let w2 = WindowID(302)
        let w3 = WindowID(303)

        let engine = TileEngine()
        let planner = AutoBSPPlanner(engine: engine)
        let undoStack = LayoutUndoStack(maxDepth: 30)

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320.0, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )
        let applier = E2EGatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        await writer.start()

        // Helper to drive TileAnimator to convergence and wait for AnimationWindowWriter delivery.
        func driveAnimation(
            from currentFrames: [WindowID: CGRect],
            to targetFrames: [WindowID: CGRect]
        ) async throws {
            let started = animator.setTargets(targetFrames, currentFrames: currentFrames, animated: true)
            #expect(started == true)

            for _ in 0..<240 {
                if !animator.isAnimating { break }
                _ = animator.step(dt: 1.0 / 30.0)
            }
            #expect(animator.isAnimating == false)

            let deliveryDeadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deliveryDeadline {
                let latest = applier.latestFramesByWindow
                let allMatched = targetFrames.allSatisfy { wid, rect in
                    latest[wid] == rect
                }
                if allMatched { break }
                await Task.yield()
            }
        }

        // 1. Insert w1, w2, w3 into BSP tree.
        var tree = planner.reconcile(
            existing: TileTreeRoot(stageID: stageID, displayStableKey: monitor.stableKey),
            eligibleWindows: [w1, w2, w3],
            safeArea: safeArea,
            gap: gap
        )
        #expect(tree.allWindowIDs == [w1, w3, w2])
        let frames0 = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        let snapshot0 = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "bsp-insert",
            windowFrames: frames0,
            tileTree: tree
        )

        // 2. Push snapshot0 and resize root split ratio (0.5 -> 0.7).
        undoStack.push(snapshot0)
        let splits = engine.resolveSplits(tree: tree, in: safeArea, gap: gap)
        let rootSplitID = try #require(splits.first?.splitID)
        let appliedRatio = engine.resizeSplit(
            splitID: rootSplitID,
            newRatio: 0.7,
            in: &tree,
            safeArea: safeArea,
            gap: gap
        )
        #expect(appliedRatio != nil)
        let frames1 = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        #expect(frames1 != frames0)
        let snapshot1 = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "bsp-resize",
            windowFrames: frames1,
            tileTree: tree
        )

        // 3. Push snapshot1, swap w1 <-> w3, and animate to swapped frames.
        undoStack.push(snapshot1)
        #expect(engine.swapWindows(w1, w3, in: &tree) == true)
        let frames2 = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        #expect(frames2[w1] == frames1[w3])
        #expect(frames2[w3] == frames1[w1])
        let snapshot2 = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "bsp-swap",
            windowFrames: frames2,
            tileTree: tree
        )

        try await driveAnimation(from: frames1, to: frames2)
        #expect(applier.latestFramesByWindow[w1] == frames2[w1])
        #expect(applier.latestFramesByWindow[w2] == frames2[w2])
        #expect(applier.latestFramesByWindow[w3] == frames2[w3])

        // 4. Pop undo #1 (reverts swap) and animate back to snapshot1.
        let undone1 = try #require(undoStack.popUndo(current: snapshot2))
        #expect(undone1.tileTree == snapshot1.tileTree)
        #expect(undone1.windowFrames == frames1)
        tree = try #require(undone1.tileTree)

        try await driveAnimation(from: frames2, to: undone1.windowFrames)
        #expect(applier.latestFramesByWindow[w1] == frames1[w1])
        #expect(applier.latestFramesByWindow[w2] == frames1[w2])
        #expect(applier.latestFramesByWindow[w3] == frames1[w3])

        // 5. Pop undo #2 (reverts resize) and animate back to snapshot0.
        let undone0 = try #require(undoStack.popUndo(current: undone1))
        #expect(undone0.tileTree == snapshot0.tileTree)
        #expect(undone0.windowFrames == frames0)
        tree = try #require(undone0.tileTree)

        try await driveAnimation(from: frames1, to: undone0.windowFrames)
        #expect(applier.latestFramesByWindow[w1] == frames0[w1])
        #expect(applier.latestFramesByWindow[w2] == frames0[w2])
        #expect(applier.latestFramesByWindow[w3] == frames0[w3])
        #expect(undoStack.canUndo == false)
        #expect(undoStack.redoCount == 2)

        await writer.stop()
    }
}
