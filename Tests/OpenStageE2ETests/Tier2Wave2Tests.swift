import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 2 Boundary & Negative Tests (Wave 2: M2-Core F11 & M3 F12–F14)")
struct Tier2Wave2Tests {

    // MARK: - Local Deterministic Concurrency & Harness Helpers

    private final class AsyncHoldGate: @unchecked Sendable {
        private struct State: Sendable {
            var entered = false
            var released = false
            var enterWaiter: CheckedContinuation<Void, Never>?
            var releaseWaiter: CheckedContinuation<Void, Never>?
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func enterAndWaitOnce() async {
            let shouldWait = lock.withLock { state -> Bool in
                if state.entered {
                    return false
                }
                state.entered = true
                let waiter = state.enterWaiter
                state.enterWaiter = nil
                waiter?.resume()
                return !state.released
            }
            guard shouldWait else { return }

            await withCheckedContinuation { continuation in
                let resumeImmediately = lock.withLock { state -> Bool in
                    if state.released {
                        return true
                    }
                    state.releaseWaiter = continuation
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }

        func waitUntilEntered() async {
            let alreadyEntered = lock.withLock { $0.entered }
            if alreadyEntered { return }

            await withCheckedContinuation { continuation in
                let resumeImmediately = lock.withLock { state -> Bool in
                    if state.entered {
                        return true
                    }
                    state.enterWaiter = continuation
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }

        func release() {
            let waiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.released = true
                let current = state.releaseWaiter
                state.releaseWaiter = nil
                return current
            }
            waiter?.resume()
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

    @MainActor
    private struct StageTestEnvironment {
        let workspace: E2ETempWorkspace
        let monitor: MonitorSnapshot
        let topologyProvider: E2EFakeDisplayTopologyProvider
        let fakeBridge: E2EFakeSkyLightBridge
        let spaceBridge: WindowSpaceBridge
        let stashJournal: WindowStashJournal
        let windowStash: WindowSpaceStash
        let nativeSpaceCoordinator: NativeSpaceCoordinator
        let desktopExposure: E2EFakeDesktopExposureProvider
        let stageStore: StageStore
        let windowTracker: E2EFakeWindowTracker
        let applier: E2EGatedWindowFrameApplier
        let stageManager: StageManager

        init(
            prefix: String,
            initialWindows: [TrackedWindow] = [],
            focusedWindowID: WindowID? = nil,
            transitionCooldownSeconds: TimeInterval = 0
        ) {
            let workspace = E2ETempWorkspace(prefix: prefix)
            let monitor = E2ELayoutFixtures.makeMonitor()
            let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])
            let fakeBridge = E2EFakeSkyLightBridge(
                capabilities: .full,
                managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
            )
            let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
            let stashJournal = WindowStashJournal(
                paths: workspace.paths,
                durableFile: workspace.durableFile,
                fileLock: E2EInMemoryFileLock(),
                ownerPID: 9100
            )
            let windowStash = WindowSpaceStash(
                spaceBridge: spaceBridge,
                journal: stashJournal,
                now: { Date(timeIntervalSince1970: 1_700_000_000) }
            )
            let nativeSpaceCoordinator = NativeSpaceCoordinator(
                spaceBridge: spaceBridge,
                transitionCooldownSeconds: transitionCooldownSeconds
            )
            let desktopExposure = E2EFakeDesktopExposureProvider()
            let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile)
            let windowTracker = E2EFakeWindowTracker(
                windows: initialWindows,
                focusedWindowID: focusedWindowID ?? initialWindows.first?.windowID
            )
            let applier = E2EGatedWindowFrameApplier()
            let stageManager = StageManager(
                stageStore: stageStore,
                windowStash: windowStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: nativeSpaceCoordinator,
                desktopExposure: desktopExposure,
                topologyProvider: topologyProvider,
                windowTracker: windowTracker,
                windowAccessibility: applier,
                stashJournal: stashJournal,
                now: { Date(timeIntervalSince1970: 1_700_000_000) }
            )

            self.workspace = workspace
            self.monitor = monitor
            self.topologyProvider = topologyProvider
            self.fakeBridge = fakeBridge
            self.spaceBridge = spaceBridge
            self.stashJournal = stashJournal
            self.windowStash = windowStash
            self.nativeSpaceCoordinator = nativeSpaceCoordinator
            self.desktopExposure = desktopExposure
            self.stageStore = stageStore
            self.windowTracker = windowTracker
            self.applier = applier
            self.stageManager = stageManager
        }

        func cleanup() {
            stageManager.shutdownCleanly()
            workspace.cleanup()
        }
    }

    // MARK: - F11: Stage Engine, Switch Arbitration, MenuBar & StagesBar (6 Tests, RL3 & RL4)

    @Test("T2-F11-01: Concurrent StageSwitchRequestArbiter collision resolves deterministically to latest stage E without lost or double-stashed windows")
    @MainActor
    func concurrentArbiterCollision() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1101, pid: 101, title: "W1", isFocused: true)
        let w2 = E2ELayoutFixtures.makeTrackedWindow(id: 1102, pid: 102, title: "W2")
        let w3 = E2ELayoutFixtures.makeTrackedWindow(id: 1103, pid: 103, title: "W3")
        let w4 = E2ELayoutFixtures.makeTrackedWindow(id: 1104, pid: 104, title: "W4")
        let w5 = E2ELayoutFixtures.makeTrackedWindow(id: 1105, pid: 105, title: "W5")

        let env = StageTestEnvironment(
            prefix: "t2f1101",
            initialWindows: [w1, w2, w3, w4, w5],
            focusedWindowID: w1.windowID
        )
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()

        let stageA = try #require(manager.activeStage)
        let stageB = try await manager.createStage(name: "B", mode: .native)
        let stageC = try await manager.createStage(name: "C", mode: .native)
        let stageD = try await manager.createStage(name: "D", mode: .native)
        let stageE = try await manager.createStage(name: "E", mode: .native)

        // Distribute w2..w5 to B..E so each inactive stage owns one stashed window.
        try await manager.moveWindow(w2.windowID, toStageID: stageB.id)
        try await manager.moveWindow(w3.windowID, toStageID: stageC.id)
        try await manager.moveWindow(w4.windowID, toStageID: stageD.id)
        try await manager.moveWindow(w5.windowID, toStageID: stageE.id)
        env.applier.clear()

        let gate = AsyncHoldGate()
        env.applier.setOnRaiseWindow { windowID in
            if windowID == w2.windowID {
                await gate.enterAndWaitOnce()
            }
        }

        // Fire B first and hold it mid-flight inside onRaiseWindow.
        let taskB1 = Task { @MainActor in
            try await manager.switchToStage(stageB.id, reason: .shortcut)
        }
        await gate.waitUntilEntered()

        // While B is in-flight, fire C, D, B simultaneously; track until 2 of the 3 have been coalesced.
        let burstDone = CompletionCounter()
        let taskC: Task<StageSwitchResult, Error> = Task { @MainActor in
            defer { burstDone.increment() }
            return try await manager.switchToStage(stageC.id, reason: .shortcut)
        }
        let taskD: Task<StageSwitchResult, Error> = Task { @MainActor in
            defer { burstDone.increment() }
            return try await manager.switchToStage(stageD.id, reason: .shortcut)
        }
        let taskB2: Task<StageSwitchResult, Error> = Task { @MainActor in
            defer { burstDone.increment() }
            return try await manager.switchToStage(stageB.id, reason: .shortcut)
        }

        await burstDone.waitUntil(count: 2)

        // Now submit E as the final request; it must supersede the sole pending waiter (3rd burst task).
        let taskE = Task { @MainActor in
            try await manager.switchToStage(stageE.id, reason: .shortcut)
        }
        await burstDone.waitUntil(count: 3)

        // All three intermediate requests (C, D, B) are already resolved as coalesced before B1 completes.
        let resC = try await taskC.value
        let resD = try await taskD.value
        let resB2 = try await taskB2.value

        for res in [resC, resD, resB2] {
            if case .coalesced = res {
                // Expected
            } else {
                Issue.record("Expected coalesced result for superseded burst switch, got \(res)")
            }
        }

        // Release B1 so B1 finishes cleanly and arbiter drains directly into E.
        gate.release()
        let resB1 = try await taskB1.value
        let resE = try await taskE.value

        if case let .switched(summaryB1) = resB1 {
            #expect(summaryB1.fromStageID == stageA.id)
            #expect(summaryB1.toStageID == stageB.id)
        } else {
            Issue.record("Expected B1 to complete as .switched, got \(resB1)")
        }

        if case let .switched(summaryE) = resE {
            #expect(summaryE.fromStageID == stageB.id)
            #expect(summaryE.toStageID == stageE.id)
            #expect(summaryE.focusedWindowID == w5.windowID)
        } else {
            Issue.record("Expected E to complete as .switched, got \(resE)")
        }

        #expect(manager.activeStageID == stageE.id)
        #expect(manager.previousStageID == stageB.id)
        #expect(env.spaceBridge.currentFreezeDepth == 0)

        // Verify no lost or double-stashed windows: exactly w1..w4 are stashed once, w5 is visible on E.
        let pendingEntries = try env.stashJournal.pendingRescueEntries()
        let stashedIDs = pendingEntries.map(\.windowID)
        #expect(stashedIDs.count == 4)
        #expect(Set(stashedIDs) == [w1.windowID, w2.windowID, w3.windowID, w4.windowID])
        #expect(!stashedIDs.contains(w5.windowID))

        // C and D never executed any raise/focus operations.
        #expect(!env.applier.raisedWindows.contains(w3.windowID))
        #expect(!env.applier.raisedWindows.contains(w4.windowID))
        #expect(env.applier.focusedWindows.last == w5.windowID)
    }

    @Test("T2-F11-02: Switch to already-active stage is no-op and unknown UUID throws stageNotFound with zero stashes")
    @MainActor
    func switchToAlreadyActiveOrUnknownStage() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1111, pid: 111, title: "ActiveWin", isFocused: true)
        let env = StageTestEnvironment(prefix: "t2f1102", initialWindows: [w1], focusedWindowID: w1.windowID)
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()
        let activeID = try #require(manager.activeStageID)

        let activeResult = try await manager.switchToStage(activeID, reason: .userAction)
        #expect(activeResult == .alreadyActive(activeID))

        let unknownID = StageID()
        await #expect(throws: StageManagerError.stageNotFound(unknownID)) {
            _ = try await manager.switchToStage(unknownID, reason: .userAction)
        }

        let bridgeSnapshot = env.fakeBridge.snapshot()
        #expect(bridgeSnapshot.disableUpdateCount == 0)
        #expect(bridgeSnapshot.reenableUpdateCount == 0)
        #expect(bridgeSnapshot.privateSpaces.isEmpty)
        #expect(try env.stashJournal.pendingRescueEntries().isEmpty)
        #expect(env.applier.operations.isEmpty)
        #expect(manager.activeStageID == activeID)
    }

    @Test("T2-F11-03: Deleting last remaining stage is rejected with cannotDeleteLastStage and keeps at least one stage")
    @MainActor
    func deleteLastRemainingStageRejected() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1121, pid: 121, title: "SoleWin", isFocused: true)
        let env = StageTestEnvironment(prefix: "t2f1103", initialWindows: [w1], focusedWindowID: w1.windowID)
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()
        #expect(manager.stages.count == 1)
        let soleStageID = try #require(manager.activeStageID)

        await #expect(throws: StageManagerError.cannotDeleteLastStage) {
            try await manager.deleteStage(id: soleStageID)
        }

        #expect(manager.stages.count >= 1)
        #expect(manager.stages.count == 1)
        #expect(manager.activeStageID == soleStageID)
        #expect(manager.stages[0].windows == [w1.windowID])

        // Verify StagesBarController also guards last stage deletion safely.
        let controller = StagesBarController(
            stageManager: manager,
            windowTracker: env.windowTracker,
            topologyProvider: env.topologyProvider,
            desktopExposure: env.desktopExposure,
            thumbnailProvider: E2EFakeStagesBarThumbnailProvider(),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        await controller.deleteStage(soleStageID)
        #expect(manager.stages.count == 1)
        #expect(controller.cards.count == 1)
    }

    @Test("T2-F11-04: Stage switch during active NativeSpaceCoordinator transition defers without interleaved stashing")
    @MainActor
    func switchDeferredDuringNativeSpaceTransition() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1131, pid: 131, title: "WinA", isFocused: true)
        let w2 = E2ELayoutFixtures.makeTrackedWindow(id: 1132, pid: 132, title: "WinB")
        let env = StageTestEnvironment(
            prefix: "t2f1104",
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID,
            transitionCooldownSeconds: 0
        )
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()
        let stageA = try #require(manager.activeStage)
        let stageB = try await manager.createStage(name: "SpaceB", mode: .native)
        try await manager.moveWindow(w2.windowID, toStageID: stageB.id)

        let baselineDisableCount = env.fakeBridge.snapshot().disableUpdateCount
        env.applier.clear()

        env.nativeSpaceCoordinator.beginNativeSpaceTransition()
        #expect(env.nativeSpaceCoordinator.isSpaceTransitionActive == true)

        let deferredResult = try await manager.switchToStage(stageB.id, reason: .shortcut)
        #expect(deferredResult == .deferred(.nativeSpaceTransition))
        #expect(manager.activeStageID == stageA.id)
        #expect(manager.pendingDeferredStageID == stageB.id)
        #expect(env.fakeBridge.snapshot().disableUpdateCount == baselineDisableCount)
        #expect(env.applier.operations.isEmpty)
        #expect(env.spaceBridge.currentFreezeDepth == 0)

        // End native Space transition and verify subsequent switch proceeds cleanly.
        env.nativeSpaceCoordinator.endNativeSpaceTransition()
        #expect(env.nativeSpaceCoordinator.isSpaceTransitionActive == false)

        let resumedResult = try await manager.switchToStage(stageB.id, reason: .shortcut)
        if case let .switched(summary) = resumedResult {
            #expect(summary.toStageID == stageB.id)
            #expect(summary.stashedWindowCount == 1)
            #expect(summary.restoredWindowCount == 1)
        } else {
            Issue.record("Expected switch to succeed once NativeSpace transition settled, got \(resumedResult)")
        }
        #expect(manager.activeStageID == stageB.id)
    }

    @Test("T2-F11-05: Switching from populated Stage A to empty Stage B stashes A cleanly and activates B")
    @MainActor
    func switchFromPopulatedToEmptyStage() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1141, pid: 141, title: "Doc1", isFocused: true)
        let w2 = E2ELayoutFixtures.makeTrackedWindow(id: 1142, pid: 142, title: "Doc2")
        let env = StageTestEnvironment(
            prefix: "t2f1105",
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()
        let stageA = try #require(manager.activeStage)
        let stageB = try await manager.createStage(name: "EmptyB", mode: .bentoBox)

        let toEmpty = try await manager.switchToStage(stageB.id, reason: .userAction)
        if case let .switched(summary) = toEmpty {
            #expect(summary.fromStageID == stageA.id)
            #expect(summary.toStageID == stageB.id)
            #expect(summary.stashedWindowCount == 2)
            #expect(summary.restoredWindowCount == 0)
            #expect(summary.focusedWindowID == nil)
        } else {
            Issue.record("Expected .switched to empty Stage B, got \(toEmpty)")
        }

        #expect(manager.activeStageID == stageB.id)
        #expect(manager.activeStage?.windows.isEmpty == true)
        #expect(env.spaceBridge.currentFreezeDepth == 0)

        let rescued = try env.stashJournal.pendingRescueEntries()
        #expect(Set(rescued.map(\.windowID)) == [w1.windowID, w2.windowID])

        // Switching back restores both windows from Stage A cleanly.
        let backToA = try await manager.switchToStage(stageA.id, reason: .userAction)
        if case let .switched(summaryBack) = backToA {
            #expect(summaryBack.stashedWindowCount == 0)
            #expect(summaryBack.restoredWindowCount == 2)
        } else {
            Issue.record("Expected .switched back to Stage A, got \(backToA)")
        }
        #expect(try env.stashJournal.pendingRescueEntries().isEmpty)
    }

    @Test("T2-F11-06: Blank/whitespace rename is rejected and invalid StagesBar drop/payload is ignored cleanly")
    @MainActor
    func blankRenameAndInvalidDropHandledCleanly() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1151, pid: 151, title: "Editor", isFocused: true)
        let env = StageTestEnvironment(
            prefix: "t2f1106",
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { env.cleanup() }

        let manager = env.stageManager
        try await manager.bootstrap()
        let stageA = try #require(manager.activeStage)
        try manager.renameStage(id: stageA.id, name: "Work")

        #expect(throws: StageManagerError.invalidStageName) {
            try manager.renameStage(id: stageA.id, name: "")
        }
        #expect(throws: StageManagerError.invalidStageName) {
            try manager.renameStage(id: stageA.id, name: "   \t\n  ")
        }
        #expect(manager.stage(for: stageA.id)?.name == "Work")

        let controller = StagesBarController(
            stageManager: manager,
            windowTracker: env.windowTracker,
            topologyProvider: env.topologyProvider,
            desktopExposure: env.desktopExposure,
            thumbnailProvider: E2EFakeStagesBarThumbnailProvider(),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        controller.renameStage(stageA.id, to: "   \n ")
        #expect(manager.stage(for: stageA.id)?.name == "Work")
        #expect(controller.cards.first(where: { $0.id == stageA.id })?.name == "Work")

        // Malformed drag wire string with non-numeric WindowID throws typed error.
        #expect(throws: StagesBarDragPayloadError.invalidWireRepresentation) {
            _ = try StagesBarDragPayload.fromWireString("openstage.window:not_a_window_id:")
        }

        // Dropping onto an unknown target StageID returns false without mutating existing stages.
        let invalidPayload = StagesBarDragPayload(windowID: WindowID(999_999), sourceStageID: stageA.id)
        _ = controller.beginWindowDrag(invalidPayload)
        let accepted = await controller.handleDrop(invalidPayload, ontoStage: StageID())
        #expect(accepted == false)
        #expect(controller.isDraggingWindow == false)
        #expect(manager.stages.count == 1)
        #expect(manager.stage(for: stageA.id)?.windows == [w1.windowID])
    }

    // MARK: - F12: DefaultWindowMode, 16-Zone Snap Engine & NativeTabGroups (5 Tests)

    @Test("T2-F12-01: Zero and negative safeArea rects in SnapEngine.targetFrame return non-NaN non-negative rects")
    func zeroAndNegativeSafeAreaClamping() {
        let engine = SnapEngine()
        let degenerateRects = [
            CGRect.zero,
            CGRect(x: 10, y: 20, width: -100, height: -50),
            CGRect(x: 0, y: 0, width: 0, height: 600),
            CGRect(x: 0, y: 0, width: 800, height: 0),
        ]

        for bounds in degenerateRects {
            for zone in SnapZone.allCases {
                let result = engine.targetFrame(for: zone, inSafeArea: bounds, innerGap: 12, backingScaleFactor: 2.0)
                #expect(!result.isNull)
                #expect(!result.origin.x.isNaN && !result.origin.y.isNaN)
                #expect(!result.size.width.isNaN && !result.size.height.isNaN)
                #expect(result.width >= 0 && result.height >= 0)
            }
        }
    }

    @Test("T2-F12-02: Excessive outer and inner gaps on 800x600 display clamp gracefully with non-negative dimensions")
    func excessiveGapsClampGracefully() {
        let engine = SnapEngine()
        let extremeRule = DisplaySpacingRule(outerInsets: .uniform(600), innerGap: 600)
        let monitor = E2ELayoutFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
            primaryDisplayHeight: 600,
            spacingRule: extremeRule
        )

        for zone in SnapZone.allCases {
            let monitorFrame = engine.targetFrame(for: zone, in: monitor)
            #expect(!monitorFrame.isNull)
            #expect(!monitorFrame.origin.x.isNaN && !monitorFrame.origin.y.isNaN)
            #expect(!monitorFrame.size.width.isNaN && !monitorFrame.size.height.isNaN)
            #expect(monitorFrame.width >= 0 && monitorFrame.height >= 0)

            let directFrame = engine.targetFrame(
                for: zone,
                inSafeArea: CGRect(x: 0, y: 0, width: 800, height: 600),
                innerGap: 600,
                backingScaleFactor: 1.0
            )
            #expect(!directFrame.isNull)
            #expect(!directFrame.origin.x.isNaN && !directFrame.origin.y.isNaN)
            #expect(!directFrame.size.width.isNaN && !directFrame.size.height.isNaN)
            #expect(directFrame.width >= 0 && directFrame.height >= 0)
        }
    }

    @Test("T2-F12-03: NativeTabGroupController rejects 0/1-window groups and dissolves cleanly when detaching down to 1 window")
    func tabGroupSingleWindowAndDissolveBoundaries() throws {
        let w1 = WindowID(1201)
        let w2 = WindowID(1202)
        let frame = CGRect(x: 50, y: 50, width: 800, height: 600)

        // Initializer ignores degenerate 0/1-window groups.
        let seededController = NativeTabGroupController(initialGroups: [
            NativeTabGroup(displayStableKey: "primary", frame: frame, windowIDs: []),
            NativeTabGroup(displayStableKey: "primary", frame: frame, windowIDs: [w1]),
        ])
        #expect(seededController.allGroups().isEmpty)

        // Explicit group creation requires >= 2 windows.
        #expect(throws: NativeTabGroupError.insufficientWindows) {
            _ = try seededController.createGroup(windowIDs: [], frame: frame, displayStableKey: "primary")
        }
        #expect(throws: NativeTabGroupError.insufficientWindows) {
            _ = try seededController.createGroup(windowIDs: [w1], frame: frame, displayStableKey: "primary")
        }

        let missingGroupID = UUID()
        #expect(throws: NativeTabGroupError.groupNotFound(missingGroupID)) {
            _ = try seededController.cycleTab(next: true, inGroup: missingGroupID)
        }

        // Create 2-window group and detach down to 1 window -> dissolves cleanly.
        let group = try seededController.createGroup(
            windowIDs: [w1, w2],
            frame: frame,
            displayStableKey: "primary",
            activeWindowID: w1
        )
        let detachRect = CGRect(x: 200, y: 200, width: 500, height: 400)
        let detachResult = try seededController.detachWindow(w2, newFrame: detachRect)

        #expect(detachResult.detachedWindowID == w2)
        #expect(detachResult.newFrame == detachRect)
        #expect(detachResult.removalOutcome == .dissolved(groupID: group.id, remainingWindowID: w1))
        #expect(seededController.allGroups().isEmpty)
        #expect(seededController.group(id: group.id) == nil)
        #expect(!seededController.isWindowGrouped(w1))
        #expect(!seededController.isWindowGrouped(w2))

        // Cycling dissolved group throws groupNotFound without crashing.
        #expect(throws: NativeTabGroupError.groupNotFound(group.id)) {
            _ = try seededController.cycleTab(next: false, inGroup: group.id)
        }
    }

    @Test("T2-F12-04: Adding duplicate window to NativeTabGroup is idempotent and preserves tab count")
    func duplicateWindowInTabGroupIsIdempotent() throws {
        let w1 = WindowID(1211)
        let w2 = WindowID(1212)
        let controller = NativeTabGroupController()
        let group = try controller.createGroup(
            windowIDs: [w1, w1, w2],
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            displayStableKey: "primary",
            activeWindowID: w2
        )
        #expect(group.windowIDs == [w1, w2])

        let afterDuplicateNoActivate = try controller.addWindow(w1, toGroup: group.id, activate: false)
        #expect(afterDuplicateNoActivate.windowIDs == [w1, w2])
        #expect(afterDuplicateNoActivate.windowIDs.count == 2)
        #expect(afterDuplicateNoActivate.activeWindowID == w2)

        let afterDuplicateActivate = try controller.addWindow(w1, toGroup: group.id, activate: true)
        #expect(afterDuplicateActivate.windowIDs == [w1, w2])
        #expect(afterDuplicateActivate.windowIDs.count == 2)
        #expect(afterDuplicateActivate.activeWindowID == w1)
    }

    @Test("T2-F12-05: Externally closed or non-existent window is pruned cleanly from NativeTabGroup")
    func externallyClosedAndNonExistentWindowInTabGroup() throws {
        let w1 = WindowID(1221)
        let w2 = WindowID(1222)
        let w3 = WindowID(1223)
        let controller = NativeTabGroupController()
        let group = try controller.createGroup(
            windowIDs: [w1, w2, w3],
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            displayStableKey: "primary",
            activeWindowID: w2
        )

        // Closing non-existent window is a safe no-op returning nil.
        let unknownOutcome = controller.handleWindowClosed(WindowID(99_999))
        #expect(unknownOutcome == nil)
        #expect(controller.group(id: group.id)?.windowIDs == [w1, w2, w3])

        // Closing active tab w2 prunes it and promotes a remaining valid tab.
        let closeW2 = controller.handleWindowClosed(w2)
        if case let .updatedGroup(updated) = closeW2 {
            #expect(updated.windowIDs == [w1, w3])
            #expect(updated.activeWindowID != w2)
            #expect(updated.activeWindowID != nil)
            if let active = updated.activeWindowID {
                #expect(updated.windowIDs.contains(active))
            }
        } else {
            Issue.record("Expected .updatedGroup after closing w2, got \(String(describing: closeW2))")
        }
        #expect(!controller.isWindowGrouped(w2))

        // Closing w1 dissolves the group leaving w3 standalone.
        let closeW1 = controller.handleWindowClosed(w1)
        #expect(closeW1 == .dissolved(groupID: group.id, remainingWindowID: w3))
        #expect(controller.allGroups().isEmpty)
    }

    // MARK: - F13: BSP TileEngine, Bento Presets, Tabbed Overlays & WindowBehaviorRules (6 Tests)

    @Test("T2-F13-01: Locked BentoPreset rejects structural mutations (splitPane, removePane, resizeSplit) leaving tree unchanged")
    func lockedBentoPresetRejectsStructuralMutations() throws {
        let solver = BentoLayoutSolver()

        // 1. P0-6: Built-in preset defaults to unlocked; explicitly lock to verify enforcement.
        var builtInPreset = try #require(TabbedLayoutPresetStore.builtInPresets.first)
        #expect(builtInPreset.isLockedStructure == false)
        builtInPreset.isLockedStructure = true
        let builtInPaneIDs = builtInPreset.rootNode.allPaneIDs
        let builtInFirstPane = try #require(builtInPaneIDs.first)
        let builtInOriginalRoot = builtInPreset.rootNode
        var builtInStates = solver.initialPaneStates(for: builtInPreset)

        let safeArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let solvedBuiltIn = solver.solve(preset: builtInPreset, in: safeArea, paneStates: builtInStates)
        let builtInSplitID = try #require(solvedBuiltIn.splitHandles.first?.splitID)

        #expect(throws: BentoLayoutError.structureLocked(presetID: builtInPreset.id)) {
            _ = try solver.splitPane(
                targetPaneID: builtInFirstPane,
                axis: .vertical,
                in: &builtInPreset,
                paneStates: &builtInStates
            )
        }
        #expect(throws: BentoLayoutError.structureLocked(presetID: builtInPreset.id)) {
            try solver.removePane(builtInFirstPane, from: &builtInPreset, paneStates: &builtInStates)
        }
        #expect(throws: BentoLayoutError.structureLocked(presetID: builtInPreset.id)) {
            _ = try solver.resizeSplit(splitID: builtInSplitID, newRatio: 0.7, in: &builtInPreset)
        }
        #expect(builtInPreset.rootNode == builtInOriginalRoot)

        // 2. Custom locked preset.
        let paneA = UUID()
        let paneB = UUID()
        let splitID = UUID()
        var customLocked = BentoPreset(
            name: "Custom Locked",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                id: splitID,
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let customOriginalRoot = customLocked.rootNode
        var customStates = solver.initialPaneStates(for: customLocked)

        #expect(throws: BentoLayoutError.structureLocked(presetID: customLocked.id)) {
            _ = try solver.splitPane(
                targetPaneID: paneA,
                axis: .horizontal,
                in: &customLocked,
                paneStates: &customStates
            )
        }
        #expect(throws: BentoLayoutError.structureLocked(presetID: customLocked.id)) {
            try solver.removePane(paneB, from: &customLocked, paneStates: &customStates)
        }
        #expect(throws: BentoLayoutError.structureLocked(presetID: customLocked.id)) {
            _ = try solver.resizeSplit(splitID: splitID, newRatio: 0.3, in: &customLocked)
        }
        #expect(customLocked.rootNode == customOriginalRoot)
    }

    @Test("T2-F13-02: Split ratio extremes (0.0, -0.5, 1.0, 1.5, NaN) clamp strictly to [0.15, 0.85]")
    func splitRatioExtremesClampedStrictly() throws {
        #expect(TileTreeRoot.clampRatio(0.0) == 0.15)
        #expect(TileTreeRoot.clampRatio(-0.5) == 0.15)
        #expect(TileTreeRoot.clampRatio(1.0) == 0.85)
        #expect(TileTreeRoot.clampRatio(1.5) == 0.85)
        #expect(TileTreeRoot.clampRatio(.nan) == 0.5)

        let w1 = WindowID(1311)
        let w2 = WindowID(1312)
        let extremeSplit = SplitNode(
            axis: .horizontal,
            ratio: -0.5,
            first: .leaf(WindowLeaf(windowID: w1)),
            second: .leaf(WindowLeaf(windowID: w2))
        )
        #expect(extremeSplit.ratio == 0.15)

        let engine = TileEngine(defaultResizeDelta: 0.25, minLeafSize: 120)
        let safeArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        var tree = TileTreeRoot(root: .split(extremeSplit), focusedWindowID: w1)

        for candidate in [CGFloat(0.0), -0.5, 1.0, 1.5] {
            let updated = try #require(
                engine.resizeSplit(splitID: extremeSplit.id, newRatio: candidate, in: &tree, safeArea: safeArea)
            )
            #expect(updated >= TileTreeRoot.minRatio && updated <= TileTreeRoot.maxRatio)
        }

        // NaN preserves prior valid ratio in [0.15, 0.85].
        let nanUpdated = try #require(
            engine.resizeSplit(splitID: extremeSplit.id, newRatio: .nan, in: &tree, safeArea: safeArea)
        )
        #expect(!nanUpdated.isNaN)
        #expect(nanUpdated >= TileTreeRoot.minRatio && nanUpdated <= TileTreeRoot.maxRatio)

        // Repeated grow/shrink cycles never breach [0.15, 0.85].
        for _ in 0..<15 {
            if let r = engine.growFocusedTile(in: &tree, safeArea: safeArea) {
                #expect(r >= TileTreeRoot.minRatio && r <= TileTreeRoot.maxRatio)
            }
        }
        for _ in 0..<15 {
            if let r = engine.shrinkFocusedTile(in: &tree, safeArea: safeArea) {
                #expect(r >= TileTreeRoot.minRatio && r <= TileTreeRoot.maxRatio)
            }
        }
    }

    @Test("T2-F13-03: Empty BSP tree and single-leaf focus, swap, and remove are safe no-ops")
    func emptyAndSingleLeafBSPOperations() {
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let w1 = WindowID(1321)
        let w2 = WindowID(1322)

        // Empty tree operations.
        var emptyTree = TileTreeRoot()
        #expect(engine.resolveFrames(tree: emptyTree, in: safeArea).isEmpty)
        #expect(engine.resolveSplits(tree: emptyTree, in: safeArea).isEmpty)
        #expect(engine.focus(direction: .left, in: &emptyTree, safeArea: safeArea) == nil)
        #expect(engine.focusNext(in: &emptyTree) == nil)
        #expect(engine.focusPrevious(in: &emptyTree) == nil)
        #expect(engine.swap(direction: .right, in: &emptyTree, safeArea: safeArea) == nil)
        #expect(engine.swapWindows(w1, w2, in: &emptyTree) == false)
        #expect(engine.removeWindow(w1, from: &emptyTree) == false)
        #expect(engine.growFocusedTile(in: &emptyTree, safeArea: safeArea) == nil)

        // Single-leaf tree operations.
        var singleTree = TileTreeRoot(root: .leaf(WindowLeaf(windowID: w1)), focusedWindowID: w1)
        #expect(engine.focus(direction: .right, in: &singleTree, safeArea: safeArea) == nil)
        #expect(singleTree.focusedWindowID == w1)
        #expect(engine.focusNext(in: &singleTree) == w1)
        #expect(engine.focusPrevious(in: &singleTree) == w1)
        #expect(engine.swap(direction: .left, in: &singleTree, safeArea: safeArea) == nil)
        #expect(singleTree.allWindowIDs == [w1])
        #expect(engine.removeWindow(w2, from: &singleTree) == false)
        #expect(singleTree.allWindowIDs == [w1])

        // Removing the single leaf leaves a clean empty tree.
        #expect(engine.removeWindow(w1, from: &singleTree) == true)
        #expect(singleTree.isEmpty)
        #expect(singleTree.root == nil)
        #expect(singleTree.focusedWindowID == nil)
    }

    @Test("T2-F13-04: Duplicate window insert into TileTreeRoot deduplicates so w1 appears once")
    func duplicateWindowInsertDeduplicatesInBSPTree() {
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let w1 = WindowID(1331)
        let w2 = WindowID(1332)

        var tree = TileTreeRoot()
        #expect(engine.insertWindow(w1, into: &tree) == true)
        #expect(engine.insertWindow(w1, into: &tree) == false)
        #expect(tree.allWindowIDs == [w1])
        #expect(tree.root?.leafCount == 1)

        #expect(engine.insertWindow(w2, into: &tree) == true)
        #expect(engine.insertWindow(w1, into: &tree, targetWindowID: w2) == false)
        #expect(engine.splitWindow(w2, with: w1, axis: .vertical, in: &tree) == false)
        #expect(tree.allWindowIDs.count == 2)
        #expect(Set(tree.allWindowIDs) == [w1, w2])

        let planned = AutoBSPPlanner(engine: engine).buildBalanced(
            windowIDs: [w1, w1, w2, w1],
            safeArea: safeArea
        )
        #expect(planned.allWindowIDs == [w1, w2])
    }

    @Test("T2-F13-05: High-density 32-window BSP on 1920x1080 safeArea yields 32 valid non-overlapping bounds")
    func highDensity32WindowBSP() {
        let engine = TileEngine()
        let planner = AutoBSPPlanner(engine: engine)
        let safeArea = CGRect(x: 0, y: 25, width: 1920, height: 1015)
        let windows = (1...32).map { WindowID(UInt32(1400 + $0)) }

        let tree = planner.buildBalanced(windowIDs: windows, safeArea: safeArea, gap: 4)
        let frames = engine.resolveFrames(tree: tree, in: safeArea, gap: 4)

        #expect(tree.allWindowIDs.count == 32)
        #expect(frames.count == 32)

        for wid in windows {
            guard let frame = frames[wid] else {
                Issue.record("Missing frame for window \(wid.rawValue)")
                continue
            }
            #expect(!frame.isNull)
            #expect(!frame.origin.x.isNaN && !frame.origin.y.isNaN)
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= safeArea.minX - 0.01)
            #expect(frame.minY >= safeArea.minY - 0.01)
            #expect(frame.maxX <= safeArea.maxX + 0.01)
            #expect(frame.maxY <= safeArea.maxY + 0.01)
        }

        // Pairwise non-overlap across all 32 solved leaves.
        for i in 0..<windows.count {
            for j in (i + 1)..<windows.count {
                guard let a = frames[windows[i]], let b = frames[windows[j]] else { continue }
                let overlap = a.intersection(b)
                let overlaps = !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01
                #expect(!overlaps, "Windows \(windows[i].rawValue) and \(windows[j].rawValue) overlapped: \(overlap)")
            }
        }
    }

    @Test("T2-F13-06: Corrupt tabbed-presets.json quarantines to .corrupt and falls back to built-in presets")
    func corruptTabbedPresetsQuarantinesAndFallsBack() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f1306")
        defer { workspace.cleanup() }

        let corruptBytes = Data("{corrupt_tabbed_presets_payload".utf8)
        try workspace.writeRawData(corruptBytes, to: workspace.paths.tabbedPresetsURL)

        let store = TabbedLayoutPresetStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let outcome = try store.load()

        if case let .quarantined(quarantineURL, _) = outcome {
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        } else {
            Issue.record("Expected .quarantined outcome for corrupt tabbed-presets.json, got \(outcome)")
        }

        #expect(!FileManager.default.fileExists(atPath: workspace.paths.tabbedPresetsURL.path))
        let corruptFiles = try workspace.corruptFiles(
            in: workspace.paths.rootURL,
            matchingFileNamePrefix: "tabbed-presets.json"
        )
        #expect(corruptFiles.count == 1)

        let presets = store.allPresets()
        #expect(presets.count == TabbedLayoutPresetStore.builtInPresets.count)
        #expect(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID) != nil)
        #expect(store.preset(id: TabbedLayoutPresetStore.focusSidebarPresetID) != nil)
        #expect(store.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID) != nil)
        #expect(store.preset(id: TabbedLayoutPresetStore.threeColumnsPresetID) != nil)
    }

    // MARK: - F14: CVDisplayLink Spring Animation, Single-Slot Mailbox & LayoutUndoStack (5 Tests, RL5)

    @Test("T2-F14-01: Overflow storm of 10,000 concurrent pushes on AnimationWriteMailbox while writer drains keeps pending <= 1 and delivers latest frame")
    func mailboxOverflowStormSingleSlotInvariant() async throws {
        let mailbox = AnimationWriteMailbox()
        let applier = E2EGatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let w1 = WindowID(1401)

        applier.setBatchGateEnabled(true)
        await writer.start()

        // Gate batch #1 inside applyBatchFrames so the writer is actively blocked draining.
        mailbox.publish([WindowFrameMutation(windowID: w1, frame: CGRect(x: 1, y: 1, width: 300, height: 300), animated: true)])
        await applier.waitUntilBatchEntered()

        // Storm 10,000 concurrent frame pushes across 10 tasks while writer holds batch #1.
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<10 {
                group.addTask {
                    for step in 0..<1_000 {
                        let x = CGFloat(worker * 1_000 + step)
                        let rect = CGRect(x: x, y: 20, width: 640, height: 480)
                        mailbox.publish([WindowFrameMutation(windowID: w1, frame: rect, animated: true)])
                    }
                }
            }
        }

        // Push deterministic latest frame while writer is still held at batch #1 gate.
        let latestFrame = CGRect(x: 999, y: 888, width: 777, height: 666)
        mailbox.publish([WindowFrameMutation(windowID: w1, frame: latestFrame, animated: true)])

        let gatedMetrics = mailbox.metrics
        #expect(gatedMetrics.totalPublished == 10_002)
        #expect(gatedMetrics.overwrittenCount >= 10_000)
        #expect(gatedMetrics.hasPending == true)
        #expect(mailbox.pendingBatchSnapshot()?.mutations.first?.frame == latestFrame)
        #expect(applier.inFlightBatchCount == 1)
        #expect(applier.maxInFlightBatchCount == 1)

        // Release gate and wait until both batch #1 and the single coalesced latest batch complete.
        applier.setBatchGateEnabled(false)
        for _ in 0..<500 {
            let stats = await writer.stats()
            if stats.batchesProcessed >= 2 && !mailbox.metrics.hasPending {
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }

        let finalStats = await writer.stats()
        let finalMetrics = mailbox.metrics
        #expect(finalStats.batchesProcessed == 2)
        #expect(finalMetrics.hasPending == false)
        #expect(finalMetrics.deliveredCount == 2)
        #expect(applier.appliedBatches.count == 2)
        #expect(applier.latestFramesByWindow[w1] == latestFrame)

        await writer.stop()
    }

    @Test("T2-F14-02: Zero-delta (from == to) and invalid spring params (stiffness <= 0) settle cleanly without NaN")
    func zeroDeltaAndInvalidSpringParamsSettleWithoutNaN() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let w1 = WindowID(1411)
        let w2 = WindowID(1412)

        // 1. Zero-delta settles immediately on first step.
        let exactRect = CGRect(x: 120, y: 80, width: 640, height: 480)
        let zeroAnimator = TileAnimator(enableDisplayLink: false)
        #expect(zeroAnimator.setTargets([w1: exactRect], currentFrames: [w1: exactRect], animated: true))
        let zeroMutations = zeroAnimator.step(dt: 1.0 / 60.0)
        #expect(zeroMutations.count == 1)
        #expect(zeroMutations[0].frame == exactRect)
        #expect(!zeroAnimator.isAnimating)
        #expect(zeroAnimator.activeWindowCount == 0)

        // 2. Invalid negative/zero spring params clamp safely and converge without NaN.
        let clampedFromZero = SpringConfiguration(
            stiffness: 0,
            dampingRatio: 0,
            convergenceThreshold: -5,
            maxDeltaTime: -1
        )
        #expect(clampedFromZero.stiffness == 10.0)
        #expect(clampedFromZero.dampingRatio == 0.1)
        #expect(clampedFromZero.convergenceThreshold == 0.1)
        #expect(clampedFromZero.maxDeltaTime == 1.0 / 240.0)

        let invalidAnimatorConfig = SpringConfiguration(
            stiffness: -50,
            dampingRatio: -2.0,
            convergenceThreshold: 0.75,
            maxDeltaTime: 1.0 / 30.0
        )
        #expect(invalidAnimatorConfig.stiffness == 10.0)
        #expect(invalidAnimatorConfig.dampingRatio == 0.1)

        let animator = TileAnimator(configuration: invalidAnimatorConfig, enableDisplayLink: false)
        let fromRect = CGRect(x: 0, y: 0, width: 200, height: 200)
        let toRect = CGRect(x: 100, y: 120, width: 400, height: 320)
        #expect(animator.setTargets([w2: toRect], currentFrames: [w2: fromRect], animated: true))

        var lastMutations: [WindowFrameMutation] = []
        for _ in 0..<1_500 where animator.isAnimating {
            lastMutations = animator.step(dt: 1.0 / 30.0)
            for m in lastMutations {
                #expect(!m.frame.origin.x.isNaN && !m.frame.origin.y.isNaN)
                #expect(!m.frame.size.width.isNaN && !m.frame.size.height.isNaN)
                #expect(m.frame.width >= 0 && m.frame.height >= 0)
            }
        }

        #expect(!animator.isAnimating)
        #expect(lastMutations.last?.frame == toRect)
    }

    @Test("T2-F14-03: Retargeting mid-flight from TargetA to TargetB preserves continuity and converges to TargetB")
    func retargetMidFlightConvergesToTargetB() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let applier = E2EGatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(mailbox: mailbox, enableDisplayLink: false)
        let w1 = WindowID(1421)

        await writer.start()

        let startRect = CGRect(x: 0, y: 0, width: 400, height: 400)
        let targetA = CGRect(x: 500, y: 100, width: 600, height: 500)
        let targetB = CGRect(x: 200, y: 300, width: 700, height: 600)

        #expect(animator.setTargets([w1: targetA], currentFrames: [w1: startRect], animated: true))

        var midFlightRect = startRect
        for _ in 0..<4 {
            let stepMutations = animator.step(dt: 1.0 / 60.0)
            if let frame = stepMutations.first?.frame {
                midFlightRect = frame
            }
        }
        #expect(animator.isAnimating)
        #expect(midFlightRect.origin.x > 0 && midFlightRect.origin.x < targetA.origin.x)

        // Retarget mid-flight to TargetB without resetting start frame.
        #expect(animator.setTargets([w1: targetB], animated: true))
        #expect(animator.activeWindowCount == 1)

        var finalMutations: [WindowFrameMutation] = []
        for _ in 0..<300 where animator.isAnimating {
            finalMutations = animator.step(dt: 1.0 / 60.0)
        }

        #expect(!animator.isAnimating)
        #expect(finalMutations.first?.frame == targetB)

        // Drain writer and confirm TargetB reached applier cleanly.
        for _ in 0..<200 {
            if applier.latestFramesByWindow[w1] == targetB && !mailbox.metrics.hasPending {
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(applier.latestFramesByWindow[w1] == targetB)
        await writer.stop()
    }

    @Test("T2-F14-04: Pop from empty LayoutUndoStack returns nil with zero frame writes")
    func popFromEmptyLayoutUndoStackReturnsNil() {
        let stack = LayoutUndoStack()
        let applier = E2EGatedWindowFrameApplier()
        let stageID = StageID()
        let w1 = WindowID(1431)

        let currentSnapshot = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "current",
            windowFrames: [w1: CGRect(x: 10, y: 10, width: 500, height: 400)]
        )

        #expect(stack.canUndo == false)
        #expect(stack.undoCount == 0)
        #expect(stack.peekUndo() == nil)

        let poppedUndo = stack.popUndo(current: currentSnapshot)
        #expect(poppedUndo == nil)
        #expect(stack.canRedo == false)
        #expect(stack.redoCount == 0)

        let poppedRedo = stack.popRedo(current: currentSnapshot)
        #expect(poppedRedo == nil)
        #expect(applier.appliedFrames.isEmpty)
        #expect(applier.appliedBatches.isEmpty)
    }

    @Test("T2-F14-05: LayoutUndoStack maxDepth (30) evicts oldest snapshots and preserves most recent 30")
    func layoutUndoStackMaxDepthEvictionCap() throws {
        let stack = LayoutUndoStack()
        #expect(stack.maxDepth == 30)

        let stageID = StageID()
        let w1 = WindowID(1441)

        for index in 1...50 {
            let snapshot = LayoutSnapshot(
                stageID: stageID,
                mode: .bentoBox,
                reason: "snap-\(index)",
                windowFrames: [w1: CGRect(x: CGFloat(index * 10), y: 0, width: 500, height: 500)]
            )
            stack.push(snapshot)
        }

        #expect(stack.undoCount == 30)
        #expect(stack.peekUndo()?.reason == "snap-50")

        var cursor = LayoutSnapshot(
            stageID: stageID,
            mode: .bentoBox,
            reason: "live",
            windowFrames: [w1: CGRect(x: 999, y: 0, width: 500, height: 500)]
        )

        var poppedReasons: [String] = []
        while let restored = stack.popUndo(current: cursor) {
            poppedReasons.append(restored.reason)
            cursor = restored
        }

        let expectedReasons = (21...50).reversed().map { "snap-\($0)" }
        #expect(poppedReasons.count == 30)
        #expect(poppedReasons == expectedReasons)
        #expect(stack.undoCount == 0)
        #expect(stack.popUndo(current: cursor) == nil)
    }
}
