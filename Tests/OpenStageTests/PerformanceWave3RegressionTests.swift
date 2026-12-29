@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Performance Wave 3 Regressions")
struct PerformanceWave3RegressionTests {
    private final class OneShotSpyAXClient: AXClientProviding, @unchecked Sendable {
        struct State: Sendable {
            var fullSetFrameCalls: [(pid: pid_t, windowID: WindowID, frame: CGRect)] = []
            var oneShotCalls: [(pid: pid_t, windowID: WindowID, frame: CGRect, positionOnly: Bool)] = []
            var enhancedUIEnabledByPID: [pid_t: Bool] = [:]
        }

        private let lock = OSAllocatedUnfairLock<State>(initialState: State())

        func snapshot() -> State {
            lock.withLock { $0 }
        }

        func isProcessTrusted() -> Bool { true }
        func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] { [] }
        func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? { nil }
        func readFocusedWindowID(pid: pid_t) throws -> WindowID? { nil }

        func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
            lock.withLock { $0.fullSetFrameCalls.append((pid: pid, windowID: windowID, frame: frame)) }
            return frame
        }

        func setWindowFrameOneShotUnchecked(
            _ frame: CGRect,
            positionOnly: Bool,
            pid: pid_t,
            windowID: WindowID
        ) throws -> CGRect {
            lock.withLock {
                $0.oneShotCalls.append((pid: pid, windowID: windowID, frame: frame, positionOnly: positionOnly))
            }
            return frame
        }

        func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
        func focusWindow(pid: pid_t, windowID: WindowID) throws {}
        func closeWindow(pid: pid_t, windowID: WindowID) throws {}
        func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool {
            lock.withLock { $0.enhancedUIEnabledByPID[pid] ?? false }
        }
        func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {
            lock.withLock { $0.enhancedUIEnabledByPID[pid] = enabled }
        }
        func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
        func detachObserver(pid: pid_t) throws {}
        func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
    }

    private final class MockWindowServerFocus: WindowServerFocusing, @unchecked Sendable {
        let shouldSucceed: Bool
        private let callsLock = OSAllocatedUnfairLock<[(pid: pid_t, windowID: WindowID)]>(initialState: [])

        init(shouldSucceed: Bool) {
            self.shouldSucceed = shouldSucceed
        }

        var isAvailable: Bool { true }
        var calls: [(pid: pid_t, windowID: WindowID)] { callsLock.withLock { $0 } }

        @discardableResult
        func focusWindow(pid: pid_t, windowID: WindowID) -> Bool {
            callsLock.withLock { $0.append((pid: pid, windowID: windowID)) }
            return shouldSucceed
        }
    }

    // MARK: - Test 1: LiveWindowServerFocus uses only _SLPSSetFrontProcessWithOptions (zero synthetic click injection)

    @Test("LiveWindowServerFocus uses only _SLPSSetFrontProcessWithOptions with flag 0x200 and zero synthetic click injection")
    func liveWindowServerFocusUsesOnlySetFrontProcessWithoutSyntheticClickInjection() {
        let recordedCalls = OSAllocatedUnfairLock<[(windowID: UInt32, flags: UInt32)]>(initialState: [])
        let getPSNCalls = OSAllocatedUnfairLock<[pid_t]>(initialState: [])

        let focus = LiveWindowServerFocus(
            getProcessForPID: { pid, psnPtr in
                getPSNCalls.withLock { $0.append(pid) }
                psnPtr.storeBytes(of: UInt32(0), toByteOffset: 0, as: UInt32.self)
                psnPtr.storeBytes(of: UInt32(pid), toByteOffset: 4, as: UInt32.self)
                return 0
            },
            setFrontProcess: { psnPtr, wid, flags in
                #expect(psnPtr.load(fromByteOffset: 4, as: UInt32.self) == 4242)
                recordedCalls.withLock { $0.append((windowID: wid, flags: flags)) }
                return CGError.success.rawValue
            }
        )

        #expect(focus.isAvailable == true)
        #expect(focus.focusWindow(pid: 0, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: -1, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: ProcessInfo.processInfo.processIdentifier, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: 4242, windowID: WindowID(0)) == false)
        #expect(getPSNCalls.withLock { $0.isEmpty })
        #expect(recordedCalls.withLock { $0.isEmpty })

        #expect(focus.focusWindow(pid: 4242, windowID: WindowID(0x12345678)) == true)
        #expect(getPSNCalls.withLock { $0 } == [4242])
        let calls = recordedCalls.withLock { $0 }
        #expect(calls.count == 1)
        #expect(calls.first?.windowID == 0x12345678)
        #expect(calls.first?.flags == 0x200)
    }

    // MARK: - Test 2: LiveWindowServerFocus safety & availability

    @Test("LiveWindowServerFocus resolves SPIs on macOS and safely rejects invalid PIDs and window IDs")
    func liveWindowServerFocusSafetyAndAvailability() {
        let focus = LiveWindowServerFocus.shared
        #expect(focus.isAvailable == true)
        #expect(focus.focusWindow(pid: 0, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: -1, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: ProcessInfo.processInfo.processIdentifier, windowID: WindowID(100)) == false)
        #expect(focus.focusWindow(pid: 1234, windowID: WindowID(0)) == false)
    }

    // MARK: - Test 3: WindowServerWindowQuery parsing & empty fast paths

    @Test("WindowServerWindowQuery parses valid window dictionaries and short-circuits empty queries")
    func windowServerWindowQueryParsingAndEmptyFastPaths() {
        let bounds = CGRect(x: 120, y: 80, width: 1024, height: 768)
        let dict: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: UInt32(9876)),
            kCGWindowOwnerPID as String: NSNumber(value: Int32(4321)),
            kCGWindowLayer as String: NSNumber(value: 0),
            kCGWindowBounds as String: bounds.dictionaryRepresentation,
            kCGWindowIsOnscreen as String: NSNumber(value: true),
            kCGWindowAlpha as String: NSNumber(value: 0.75)
        ]
        let parsed = WindowServerWindowQuery.parseWindowInfo(dict)
        #expect(parsed == WindowServerWindowInfo(
            windowID: WindowID(9876),
            pid: 4321,
            frame: bounds,
            layer: 0,
            isOnscreen: true,
            alpha: 0.75
        ))

        let missingID: [String: Any] = [
            kCGWindowOwnerPID as String: NSNumber(value: Int32(4321))
        ]
        #expect(WindowServerWindowQuery.parseWindowInfo(missingID) == nil)
        #expect(WindowServerWindowQuery.descriptions(for: []).isEmpty)
        #expect(WindowServerWindowQuery.frames(for: []).isEmpty)
        #expect(WindowServerWindowQuery.windowInfos(for: []).isEmpty)
    }

    // MARK: - Test 4: StageSwitchRevealPlanner

    @Test("StageSwitchRevealPlanner classifies skip/positionOnly/fullFrame and async reopen deferral")
    func stageSwitchRevealPlannerDecisions() {
        let target = CGRect(x: 100, y: 120, width: 900, height: 650)
        #expect(StageSwitchRevealPlanner.frameWriteMode(
            liveFrame: CGRect(x: 101, y: 119, width: 900.5, height: 650),
            targetFrame: target
        ) == .skip)
        #expect(StageSwitchRevealPlanner.frameWriteMode(
            liveFrame: CGRect(x: 420, y: 120, width: 900.5, height: 649.5),
            targetFrame: target
        ) == .positionOnly)
        #expect(StageSwitchRevealPlanner.frameWriteMode(
            liveFrame: CGRect(x: 100, y: 120, width: 700, height: 650),
            targetFrame: target
        ) == .fullFrame)
        #expect(StageSwitchRevealPlanner.frameWriteMode(
            liveFrame: nil,
            targetFrame: target
        ) == .fullFrame)

        #expect(StageSwitchRevealPlanner.shouldDeferReopenToBackground(
            usesLiveAXClient: true,
            hasOnScreenOverride: false,
            hasReopenOverride: false,
            overrideFlag: nil
        ) == true)
        #expect(StageSwitchRevealPlanner.shouldDeferReopenToBackground(
            usesLiveAXClient: true,
            hasOnScreenOverride: true,
            hasReopenOverride: false,
            overrideFlag: nil
        ) == false)
        #expect(StageSwitchRevealPlanner.shouldDeferReopenToBackground(
            usesLiveAXClient: false,
            hasOnScreenOverride: true,
            hasReopenOverride: true,
            overrideFlag: true
        ) == true)
        #expect(StageSwitchRevealPlanner.shouldDeferReopenToBackground(
            usesLiveAXClient: true,
            hasOnScreenOverride: false,
            hasReopenOverride: false,
            overrideFlag: false
        ) == false)
    }

    // MARK: - Test 5: LiveAXClient accepts injectable WindowServerFocusing

    @Test("LiveAXClient uses injected WindowServerFocusing fast path and falls back to AX when it returns false")
    func liveAXClientInjectableWindowServerFocus() {
        let fastPathMock = MockWindowServerFocus(shouldSucceed: true)
        let fastClient = LiveAXClient(windowServerFocus: fastPathMock)
        if fastClient.isProcessTrusted() {
            // Fast path returns cleanly without touching AX element resolution.
            try? fastClient.focusWindow(pid: 999_999, windowID: WindowID(999_999))
            #expect(fastPathMock.calls.count == 1)
            #expect(fastPathMock.calls.first?.pid == 999_999)
            #expect(fastPathMock.calls.first?.windowID == WindowID(999_999))
        } else {
            #expect(throws: (any Error).self) {
                try fastClient.focusWindow(pid: 999_999, windowID: WindowID(999_999))
            }
        }

        let fallbackMock = MockWindowServerFocus(shouldSucceed: false)
        let fallbackClient = LiveAXClient(windowServerFocus: fallbackMock)
        #expect(throws: (any Error).self) {
            try fallbackClient.focusWindow(pid: 999_999, windowID: WindowID(999_999))
        }
    }

    // MARK: - Test 6: WindowAccessibility one-shot unchecked & positionOnly batch routing

    @Test("WindowAccessibility routes applyFrameOneShot and oneShotUnchecked batch mutations directly")
    func windowAccessibilityOneShotUncheckedRouting() async throws {
        let spy = OneShotSpyAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let enhancedUI = EnhancedUITransactionCoordinator(axClient: spy, scheduler: registry)
        let accessibility = WindowAccessibility(
            axClient: spy,
            scheduler: registry,
            enhancedUICoordinator: enhancedUI
        )

        let widA = WindowID(81001)
        let widB = WindowID(81002)
        accessibility.registerWindow(widA, pid: 8101)
        accessibility.registerWindow(widB, pid: 8102)

        let frameA = CGRect(x: 20, y: 40, width: 800, height: 600)
        let frameB = CGRect(x: 900, y: 40, width: 700, height: 500)

        let singleResult = try await accessibility.applyFrameOneShot(frameA, positionOnly: true, to: widA)
        #expect(singleResult.succeeded == true)
        #expect(singleResult.appliedFrame == frameA)

        let batchResults = try await accessibility.applyBatchFrames(
            [
                WindowFrameMutation(windowID: widA, pid: 8101, frame: frameA, animated: false, oneShotUnchecked: true, positionOnly: true),
                WindowFrameMutation(windowID: widB, pid: 8102, frame: frameB, animated: false, oneShotUnchecked: true, positionOnly: false)
            ],
            freezeCompositor: false
        )
        #expect(batchResults.count == 2)
        #expect(batchResults.allSatisfy { $0.succeeded })

        let snap = spy.snapshot()
        #expect(snap.fullSetFrameCalls.isEmpty)
        #expect(snap.oneShotCalls.count == 3)
        #expect(snap.oneShotCalls.contains { $0.windowID == widA && $0.positionOnly == true })
        #expect(snap.oneShotCalls.contains { $0.windowID == widB && $0.positionOnly == false })
    }

    // MARK: - Test 7: StageManager reveal freeze balance & async background reopen

    @Test("StageManager balances reveal compositor freeze and defers post-switch reopen without blocking switchToStage")
    @MainActor
    func stageManagerRevealFreezeAndDeferredReopen() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let stageManager = harness.container.stageManager

        let s1 = try await stageManager.createStage(name: "S1", switchToNewStage: true)
        let s2 = try await stageManager.createStage(name: "S2", switchToNewStage: false)

        let widOut = WindowID(92001)
        let widIn = WindowID(92002)
        let pidOut: pid_t = 9201
        let pidIn: pid_t = 9202

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidOut, bundleIdentifier: "com.test.Out", localizedName: "Out", isActive: true),
            RunningApplicationDescriptor(pid: pidIn, bundleIdentifier: "com.test.In", localizedName: "In", isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widOut, pid: pidOut, title: "Out", frame: CGRect(x: 20, y: 20, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidOut)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widIn, pid: pidIn, title: "In", frame: CGRect(x: 120, y: 80, width: 900, height: 650), isMain: true, isFocused: true)
        ], for: pidIn)
        await harness.container.windowTracker.refreshAll()
        try await stageManager.bootstrap()
        try await stageManager.moveWindow(widOut, toStageID: s1.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(widIn, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)

        let reopenStarted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let reopenFinished = OSAllocatedUnfairLock<Bool>(initialState: false)
        let onScreen = OSAllocatedUnfairLock<Bool>(initialState: false)

        stageManager.deferPostSwitchReopenToBackgroundOverride = true
        stageManager.isWindowOnScreenInWindowServerOverride = { wid in
            wid == widIn ? onScreen.withLock { $0 } : true
        }
        stageManager.openApplicationReopenOverride = { wid, _ in
            guard wid == widIn else { return }
            reopenStarted.withLock { $0 = true }
            try? await Task.sleep(for: .milliseconds(120))
            onScreen.withLock { $0 = true }
            reopenFinished.withLock { $0 = true }
        }

        // Simulate non-privateSpace degradation (alphaOffscreenHide) so the 45ms reveal freeze runs.
        harness.skyLightBridge.configure {
            $0.failSpaceCreate = true
        }
        // First visit s2 then return to s1 so widIn is genuinely stashed (creating a pendingPostStashMaterialization entry).
        _ = try await stageManager.switchToStage(s2.id)
        _ = try await stageManager.switchToStage(s1.id)

        let freezesBefore = harness.skyLightBridge.snapshot().disableUpdateCount
        _ = try await stageManager.switchToStage(s2.id)

        #expect(stageManager.isSwitching == false)
        // Must return immediately without waiting for the 45ms settle + 120ms async reopen.
        #expect(reopenFinished.withLock { $0 } == false)
        let skySnap = harness.skyLightBridge.snapshot()
        #expect(skySnap.disableUpdateCount == skySnap.reenableUpdateCount)
        // Non-privateSpace degradation now holds ONE unbroken compositor freeze across stash + restore + reveal + raise.
        #expect(skySnap.disableUpdateCount - freezesBefore == 1)

        // Allow deferred reopen task to finish cleanly.
        for _ in 0..<200 {
            if reopenFinished.withLock({ $0 }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(reopenStarted.withLock { $0 } == true)
        #expect(reopenFinished.withLock { $0 } == true)
    }

    // MARK: - Test 8: Readiness poll skips blocking AX enumeration inside compositor freeze

    @Test("StageSwitchRevealPlanner skips blocking AX enumeration inside live compositor freeze")
    func stageSwitchReadinessSkipsBlockingAXEnumerationInsideCompositorFreeze() {
        #expect(StageSwitchRevealPlanner.shouldRunAXReadinessEnumeration(
            isCompositorFrozen: true,
            usesLiveWindowServerReadiness: true
        ) == false)
        #expect(StageSwitchRevealPlanner.shouldRunAXReadinessEnumeration(
            isCompositorFrozen: true,
            usesLiveWindowServerReadiness: false
        ) == true)
        #expect(StageSwitchRevealPlanner.shouldRunAXReadinessEnumeration(
            isCompositorFrozen: false,
            usesLiveWindowServerReadiness: true
        ) == true)
        #expect(StageSwitchRevealPlanner.shouldRunAXReadinessEnumeration(
            isCompositorFrozen: false,
            usesLiveWindowServerReadiness: false
        ) == true)

        #expect(StageSwitchRevealPlanner.maxReadinessPollAttempts(
            isCompositorFrozen: true,
            usesLiveWindowServerReadiness: true
        ) == 2)
        #expect(StageSwitchRevealPlanner.maxReadinessPollAttempts(
            isCompositorFrozen: true,
            usesLiveWindowServerReadiness: false
        ) == 4)
        #expect(StageSwitchRevealPlanner.maxReadinessPollAttempts(
            isCompositorFrozen: false,
            usesLiveWindowServerReadiness: true
        ) == 6)
        #expect(StageSwitchRevealPlanner.maxReadinessPollAttempts(
            isCompositorFrozen: false,
            usesLiveWindowServerReadiness: false
        ) == 6)
    }

    // MARK: - Test 9: Post-switch verification sweep deduplicates reopen while in-flight or in cooldown

    @Test("Post-switch verification sweep skips duplicate reopen while reveal is in-flight or within cooldown, while explicit repeat switch retries immediately")
    @MainActor
    func postSwitchVerificationSweepSkipsDuplicateReopenWhileRevealInFlightOrInCooldown() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let stageManager = harness.container.stageManager
        #expect(StageManager.postStashSweepReopenCooldownSeconds >= 0.3)
        #expect(stageManager.effectivePostStashSweepReopenCooldownSeconds == StageManager.postStashSweepReopenCooldownSeconds)
        stageManager.postSwitchVerificationDelay = .milliseconds(280)
        #expect(StageManager.postStashSweepReopenCooldownSeconds >= 0.3)
        #expect(stageManager.effectivePostStashSweepReopenCooldownSeconds == StageManager.postStashSweepReopenCooldownSeconds)
        stageManager.postSwitchVerificationDelay = nil
        stageManager.deferPostSwitchReopenToBackgroundOverride = true
        stageManager.postStashSweepReopenCooldownOverride = 10.0

        let s1 = try await stageManager.createStage(name: "S1", switchToNewStage: true)
        let s2 = try await stageManager.createStage(name: "S2", switchToNewStage: false)

        let widOut = WindowID(95001)
        let widIn = WindowID(95002)
        let pidOut: pid_t = 9501
        let pidIn: pid_t = 9502

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidOut, bundleIdentifier: "com.test.Out", localizedName: "Out", isActive: true),
            RunningApplicationDescriptor(pid: pidIn, bundleIdentifier: "com.test.WeChat", localizedName: "WeChat", isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widOut, pid: pidOut, title: "Out", frame: CGRect(x: 20, y: 20, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidOut)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widIn, pid: pidIn, title: "WeChat", frame: CGRect(x: 120, y: 80, width: 900, height: 650), isMain: true, isFocused: true)
        ], for: pidIn)
        await harness.container.windowTracker.refreshAll()
        try await stageManager.bootstrap()
        try await stageManager.moveWindow(widOut, toStageID: s1.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(widIn, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)

        let reopenCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let onScreen = OSAllocatedUnfairLock<Bool>(initialState: false)
        let releaseFirstReopen = OSAllocatedUnfairLock<Bool>(initialState: false)

        stageManager.isWindowOnScreenInWindowServerOverride = { wid in
            wid == widIn ? onScreen.withLock { $0 } : true
        }
        stageManager.openApplicationReopenOverride = { wid, _ in
            guard wid == widIn else { return }
            let count = reopenCount.withLock { c -> Int in
                c += 1
                return c
            }
            if count == 1 {
                for _ in 0..<200 {
                    if releaseFirstReopen.withLock({ $0 }) { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        // Prime s2 stash state.
        _ = try await stageManager.switchToStage(s2.id)
        _ = try await stageManager.switchToStage(s1.id)
        reopenCount.withLock { $0 = 0 }

        // Switch back to s2: deferred reopen starts and stays in-flight.
        _ = try await stageManager.switchToStage(s2.id)
        for _ in 0..<100 {
            if reopenCount.withLock({ $0 }) >= 1 && stageManager.isPostSwitchReopenInFlightForCurrentSwitch { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(reopenCount.withLock { $0 } == 1)
        #expect(stageManager.isPostSwitchReopenInFlightForCurrentSwitch == true)

        // Verification sweep while reveal is in-flight must NOT fire a duplicate reopen.
        await stageManager.performPostSwitchVerificationSweep()
        #expect(reopenCount.withLock { $0 } == 1)

        // Let the first reopen finish (including its 6x45ms post-reopen visibility poll) and stamp lastReopenAttemptUptime.
        releaseFirstReopen.withLock { $0 = true }
        for _ in 0..<120 {
            if !stageManager.isPostSwitchReopenInFlightForCurrentSwitch { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(stageManager.isPostSwitchReopenInFlightForCurrentSwitch == false)
        #expect(reopenCount.withLock { $0 } == 1)

        // Verification sweep inside configured cooldown must NOT fire a duplicate reopen.
        await stageManager.performPostSwitchVerificationSweep()
        #expect(reopenCount.withLock { $0 } == 1)

        // Explicit repeat switchToStage(s2) (.alreadyActive) MUST still retry immediately (minReopenCooldown == 0).
        let repeatResult = try await stageManager.switchToStage(s2.id)
        #expect(repeatResult == .alreadyActive(s2.id))
        #expect(reopenCount.withLock { $0 } == 2)
    }

    // MARK: - Test 10: Redundant post-switch raise/focus skip predicate

    @Test("AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus enforces all freshness, focus, and Z-order invariants")
    func postSwitchRedundantRaiseAndFocusSkipPredicate() {
        let wLeft = WindowID(101)
        let wBottom = WindowID(102)
        let wRight = WindowID(103)
        let wInactiveTab = WindowID(104)

        let baseResult = AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.25,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        )
        #expect(baseResult == true)

        // activateFocusedTab == false -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: false,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.25,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        ) == false)

        // Stale switch (> 0.5s) -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.6,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        ) == false)

        // Never switched (0) -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 0,
            nowUptime: 0.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        ) == false)

        // Target != activeStageFocusedWindowID -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wLeft,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        ) == false)

        // Target PID != frontmostAppPID -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 501,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wLeft, wInactiveTab]
        ) == false)

        // Missing eligible window onscreen -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wInactiveTab]
        ) == false)

        // Other eligible active window ahead of finalTarget -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wBottom, wRight, wLeft, wInactiveTab]
        ) == false)

        // Inactive tab sibling ahead of any eligible active window -> false
        #expect(AppContainer.shouldSkipRedundantPostSwitchRaiseAndFocus(
            activateFocusedTab: true,
            lastSwitchCompletedUptime: 100.0,
            nowUptime: 100.1,
            finalTargetWindowID: wRight,
            activeStageFocusedWindowID: wRight,
            targetPID: 500,
            frontmostAppPID: 500,
            eligibleActiveWindowIDs: [wLeft, wBottom, wRight],
            inactiveSiblingWindowIDs: [wInactiveTab],
            frontToBackOnScreenWindowIDs: [wRight, wBottom, wInactiveTab, wLeft]
        ) == false)
    }

    // MARK: - Test 11: Readiness poll excludes off-screen and alpha-0 WindowServer entries

    @Test("StageManager.onscreenWindowIDs excludes off-screen and near-zero-alpha entries during readiness polling")
    func readinessSnapshotFiltersOffscreenAndZeroAlphaWindows() {
        let onScreenVisible = StageManager.WindowServerSnapshotEntry(
            windowID: WindowID(1),
            pid: 100,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnscreen: true,
            alpha: 1.0
        )
        let offScreenOpaque = StageManager.WindowServerSnapshotEntry(
            windowID: WindowID(2),
            pid: 100,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnscreen: false,
            alpha: 1.0
        )
        let onScreenTransparent = StageManager.WindowServerSnapshotEntry(
            windowID: WindowID(3),
            pid: 100,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnscreen: true,
            alpha: 0.0
        )
        let onScreenThreshold = StageManager.WindowServerSnapshotEntry(
            windowID: WindowID(4),
            pid: 100,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            isOnscreen: true,
            alpha: 0.05
        )
        let filtered = StageManager.onscreenWindowIDs(from: [
            WindowID(1): onScreenVisible,
            WindowID(2): offScreenOpaque,
            WindowID(3): onScreenTransparent,
            WindowID(4): onScreenThreshold
        ])
        #expect(filtered == Set([WindowID(1), WindowID(4)]))
    }
}

@Suite("Stage Switch Anti-Flash & No-Stretch Regressions")
struct StageSwitchAntiFlashRegressionsTests {
    private final class StubVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
        private let hiddenLock = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])

        init(initiallyHidden: Set<pid_t> = []) {
            hiddenLock.withLock { $0 = initiallyHidden }
        }

        @MainActor
        func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
            hiddenLock.withLock { $0.contains(pid) ? .hidden : .visible }
        }

        @MainActor
        func hideApplication(pid: pid_t) -> Bool {
            hiddenLock.withLock { _ = $0.insert(pid) }
            return true
        }

        @MainActor
        func unhideApplication(pid: pid_t) -> Bool {
            hiddenLock.withLock { _ = $0.remove(pid) }
            return true
        }
    }

    @Test("Stage-switch handleActivatedStageLayout suppresses spring and ghost animations and snaps immediately to Bento pane")
    @MainActor
    func handleActivatedStageLayoutSuppressesSpringAndGhost() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true

        let pid: pid_t = 9301
        let wid = WindowID(93001)
        let staleFullFrame = CGRect(x: 4, y: 34, width: 2524, height: 1366)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Doc", frame: staleFullFrame, isMain: true, isFocused: true)
        ], for: pid)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await Task.yield()
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stageID, persist: false)
        container.stageManager.updateWindowFrameRecord(wid, inStageID: stageID, frame: PersistedRect(staleFullFrame))
        let stage = try #require(container.stageManager.stage(for: stageID))

        await container.handleActivatedStageLayout(stage)

        #expect(container.tileAnimator.isAnimating == false)
        #expect(container.transitionGhostOverlay.isAnimating == false)
        let applied = try #require(try? harness.axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(applied != staleFullFrame)
        let managed = try #require(container.managedPaneTargetsByWindowID[wid])
        #expect(abs(applied.origin.x - managed.targetPaneFrame.origin.x) <= 2.0)
        #expect(abs(applied.origin.y - managed.targetPaneFrame.origin.y) <= 2.0)
        #expect(abs(applied.width - managed.targetPaneFrame.width) <= 2.0)
        #expect(abs(applied.height - managed.targetPaneFrame.height) <= 2.0)
    }

    @Test("LiveWindowVisibilityController.cancelPendingFrameRestores prevents stale delayed restore from overwriting Bento frame")
    @MainActor
    func cancelPendingFrameRestoresBlocksStaleOverwrite() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 9302
        let wid = WindowID(93002)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let staleOriginal = CGRect(x: 4, y: 34, width: 2524, height: 1366)
        let bentoTarget = CGRect(x: 1280, y: 765, width: 1280, height: 675)

        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Preview", frame: staleOriginal, isMain: true, isFocused: true)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let driver = StubVisibilityDriver(initiallyHidden: [])
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in staleOriginal },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: registry,
            frameParker: parker
        )
        controller.setRetryDelaysForTesting(unhideRestoreMs: [30])
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(staleOriginal)))

        controller.prepareTransition(incomingWindowIDs: [wid], windowPIDs: [wid: pid])
        #expect(controller.unminiaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(staleOriginal)))

        // Simulate Bento retile snapping the window to its pane frame and canceling delayed stale restore.
        _ = try axClient.setWindowFrame(bentoTarget, pid: pid, windowID: wid)
        controller.cancelPendingFrameRestores(for: [wid])

        try? await Task.sleep(for: .milliseconds(90))
        let after = try #require(try? axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(after == bentoTarget)
    }

    @Test("StageManager.preferredRevealFrameProvider restores corner-parked incoming window directly to Bento pane frame")
    @MainActor
    func stageManagerPreferredRevealFrameProviderRestoresDirectlyToPane() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let stageManager = harness.container.stageManager

        let s1 = try await stageManager.createStage(name: "S1", switchToNewStage: true)
        let s2 = try await stageManager.createStage(name: "S2", switchToNewStage: false)

        let pidOut: pid_t = 9303
        let pidIn: pid_t = 9304
        let widOut = WindowID(93003)
        let widIn = WindowID(93004)
        let staleOriginal = CGRect(x: 4, y: 34, width: 2524, height: 1366)
        let bentoTarget = CGRect(x: 1280, y: 765, width: 1280, height: 675)
        let parkedFrame = CGRect(x: 2558, y: 1438, width: 1280, height: 675)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidOut, bundleIdentifier: "com.test.Out", localizedName: "Out", isActive: true),
            RunningApplicationDescriptor(pid: pidIn, bundleIdentifier: "com.test.In", localizedName: "In", isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widOut, pid: pidOut, title: "Out", frame: CGRect(x: 20, y: 20, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidOut)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widIn, pid: pidIn, title: "In", frame: staleOriginal, isMain: true, isFocused: true)
        ], for: pidIn)
        await harness.container.windowTracker.refreshAll()
        try await stageManager.bootstrap()
        try await stageManager.moveWindow(widOut, toStageID: s1.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(widIn, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)
        stageManager.updateWindowFrameRecord(widIn, inStageID: s2.id, frame: PersistedRect(staleOriginal))
        stageManager.preferredRevealFrameProvider = { stage, wid in
            (stage.id == s2.id && wid == widIn) ? bentoTarget : nil
        }

        // Simulate widIn currently corner-parked after departure from s2.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widIn, pid: pidIn, title: "In", frame: parkedFrame, isMain: true, isFocused: true)
        ], for: pidIn)
        await harness.container.windowTracker.refreshAll()

        _ = try await stageManager.switchToStage(s2.id)

        let restored = try #require(try? harness.axClient.readWindowSnapshot(pid: pidIn, windowID: widIn)?.frame)
        #expect(restored == bentoTarget)
    }

    @Test("LiveWindowVisibilityController.restorePreParkedIncomingWindowsBatch honors targetFrameOverrides")
    @MainActor
    func restorePreParkedIncomingWindowsBatchHonorsTargetOverrides() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 9305
        let wid = WindowID(93005)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let staleOriginal = CGRect(x: 4, y: 34, width: 2524, height: 1366)
        let bentoTarget = CGRect(x: 904, y: 60, width: 1656, height: 1380)

        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Orca", frame: staleOriginal, isMain: true, isFocused: true)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let driver = StubVisibilityDriver(initiallyHidden: [])
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in staleOriginal },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: registry,
            frameParker: parker
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        controller.preParkOutgoingWindowsBatch([(wid, PersistedRect(staleOriginal))], totalTimeout: .milliseconds(120))
        #expect(controller.parkedOriginalFrame(for: wid) == PersistedRect(staleOriginal))

        controller.restorePreParkedIncomingWindowsBatch(
            [wid],
            targetFrameOverrides: [wid: PersistedRect(bentoTarget)],
            totalTimeout: .milliseconds(120)
        )

        let restored = try #require(try? axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(restored == bentoTarget)
    }

    @Test("LiveAXClient.writeOneShotAttributes uses Size -> Position -> Size when resizing and Position only when positionOnly")
    func oneShotAttributeWriteOrderPreventsEdgeClamping() {
        var resizeOrder: [String] = []
        LiveAXClient.writeOneShotAttributes(
            positionOnly: false,
            setPosition: { resizeOrder.append("position") },
            setSize: { resizeOrder.append("size") }
        )
        #expect(resizeOrder == ["size", "position", "size"])

        var positionOrder: [String] = []
        LiveAXClient.writeOneShotAttributes(
            positionOnly: true,
            setPosition: { positionOrder.append("position") },
            setSize: { positionOrder.append("size") }
        )
        #expect(positionOrder == ["position"])
    }

    // MARK: - BetterStage 2.3.4 Zero-Flash Stage Switch Parity Regressions

    @Test("Default LiveWindowVisibilityController skips corner-park on exclusive-PID app.hide() while parking shared-PID windows")
    @MainActor
    func defaultVisibilityControllerSkipsExclusivePreParkButParksSharedPID() throws {
        let axClient = FakeAXClient(trusted: true)
        let pidExcl: pid_t = 9401
        let pidShared: pid_t = 9402
        let widExcl = WindowID(94011)
        let widSharedOut = WindowID(94021)
        let widSharedIn = WindowID(94022)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let frame = CGRect(x: 120, y: 120, width: 1000, height: 700)

        axClient.setWindows([
            AXWindowSnapshot(windowID: widExcl, pid: pidExcl, title: "Excl", role: "AXWindow", subrole: "AXStandardWindow", frame: frame, isMain: true, isFocused: true)
        ], for: pidExcl)
        axClient.setWindows([
            AXWindowSnapshot(windowID: widSharedOut, pid: pidShared, title: "SharedOut", role: "AXWindow", subrole: "AXStandardWindow", frame: frame, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: widSharedIn, pid: pidShared, title: "SharedIn", role: "AXWindow", subrole: "AXStandardWindow", frame: frame, isMain: true, isFocused: true)
        ], for: pidShared)

        let driver = StubVisibilityDriver(initiallyHidden: [])
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { wid in
                if wid == widExcl { return pidExcl }
                if wid == widSharedOut || wid == widSharedIn { return pidShared }
                return nil
            },
            frameLookup: { wid in
                if wid == widExcl { return (try? axClient.readWindowSnapshot(pid: pidExcl, windowID: widExcl))?.frame }
                return (try? axClient.readWindowSnapshot(pid: pidShared, windowID: wid))?.frame
            },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker
        )
        #expect(controller.preParkBeforeAppHide == false)

        // Exclusive-PID departure: app.hide() runs with ZERO corner-park frame writes.
        controller.prepareTransition(incomingWindowIDs: [widSharedIn], windowPIDs: [widExcl: pidExcl, widSharedOut: pidShared, widSharedIn: pidShared])
        axClient.resetOperationLog()
        #expect(controller.miniaturize(windowID: widExcl, fallbackOriginalFrame: PersistedRect(frame)))
        #expect(!axClient.operationLog.contains("frame:\(widExcl.rawValue)"))
        #expect(controller.parkedOriginalFrame(for: widExcl) == nil)
        let exclAfter = try #require(try axClient.readWindowSnapshot(pid: pidExcl, windowID: widExcl)?.frame)
        #expect(exclAfter == frame)

        // Shared-PID departure: falls through to per-window offscreen corner parking.
        #expect(controller.miniaturize(windowID: widSharedOut, fallbackOriginalFrame: PersistedRect(frame)))
        #expect(axClient.operationLog.contains("frame:\(widSharedOut.rawValue)"))
        let sharedAfter = try #require(try axClient.readWindowSnapshot(pid: pidShared, windowID: widSharedOut)?.frame)
        #expect(LiveWindowFrameParker.isFrameCornerParked(sharedAfter, in: [display]))
    }

    @Test("LiveWindowVisibilityController.unminiaturize honors incoming reveal frame overrides over stale parked frame")
    @MainActor
    func unminiaturizeHonorsIncomingRevealFrameOverrides() async throws {
        let axClient = FakeAXClient(trusted: true)
        let pid: pid_t = 9403
        let wid = WindowID(94031)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let staleOriginal = CGRect(x: 4, y: 34, width: 2524, height: 1366)
        let bentoTarget = CGRect(x: 1280, y: 60, width: 1280, height: 675)

        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "AlphaEngine", role: "AXWindow", subrole: "AXStandardWindow", frame: staleOriginal, isMain: true, isFocused: true)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let driver = StubVisibilityDriver(initiallyHidden: [])
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: registry,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        controller.setRetryDelaysForTesting(unhideRestoreMs: [25, 45])
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(staleOriginal)))

        controller.prepareTransition(incomingWindowIDs: [wid], windowPIDs: [wid: pid])
        controller.setIncomingRevealFrameOverrides([wid: PersistedRect(bentoTarget)])
        #expect(controller.unminiaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(staleOriginal)))

        // Keep settle wait past the [25, 45]ms delayed retry schedule so a regression overwriting bentoTarget is caught.
        try? await Task.sleep(for: .milliseconds(90))
        let after = try #require(try axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(after == bentoTarget)
    }

    @Test("StageManager non-privateSpace switch uses single unbroken freeze, applies preferredRevealFrame to non-parked window, heals record, and reports applied frames")
    @MainActor
    func stageManagerNonPrivateSpaceUnifiedFreezeAndNonParkedPreferredReveal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("os-unified-freeze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        defer { journal.releaseLease() }
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let skyLight = FakeSkyLightBridge()
        skyLight.configure {
            $0.failSpaceCreate = true
        }
        let bridge = WindowSpaceBridge(bridge: skyLight)
        let axClient = FakeAXClient(trusted: true)
        let driver = StubVisibilityDriver(initiallyHidden: [])
        let monitor = M2StageTestFixtures.makeMonitor(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        let display = monitor.frame
        let staleFrame = CGRect(x: 0, y: 30, width: 2560, height: 705)
        let bentoTarget = CGRect(x: 1280, y: 60, width: 1280, height: 675)
        let pidOut: pid_t = 9411
        let pidIn: pid_t = 9412
        let widOut = WindowID(94111)
        let widIn = WindowID(94121)

        axClient.setWindows([
            AXWindowSnapshot(windowID: widOut, pid: pidOut, title: "Out", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 20, y: 20, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidOut)
        axClient.setWindows([
            AXWindowSnapshot(windowID: widIn, pid: pidIn, title: "AlphaEngine", role: "AXWindow", subrole: "AXStandardWindow", frame: staleFrame, isMain: true, isFocused: true)
        ], for: pidIn)

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == widOut ? pidOut : ($0 == widIn ? pidIn : nil) },
            frameLookup: { wid in
                wid == widOut
                    ? (try? axClient.readWindowSnapshot(pid: pidOut, windowID: widOut))?.frame
                    : (wid == widIn ? (try? axClient.readWindowSnapshot(pid: pidIn, windowID: widIn))?.frame : nil)
            },
            displaysProvider: { [display] }
        )
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker
        )
        let stash = WindowSpaceStash(
            spaceBridge: bridge,
            journal: journal,
            miniaturizer: visibility,
            frameParker: parker
        )
        let tracker = FakeWindowTracker(
            windows: [
                M2StageTestFixtures.makeTrackedWindow(id: widOut.rawValue, pid: pidOut, bundleIdentifier: "com.test.out", appName: "Out", title: "Out", frame: CGRect(x: 20, y: 20, width: 800, height: 600), displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true),
                M2StageTestFixtures.makeTrackedWindow(id: widIn.rawValue, pid: pidIn, bundleIdentifier: "com.test.in", appName: "AlphaEngine", title: "AlphaEngine", frame: staleFrame, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            ],
            focusedWindowID: widOut
        )
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let enhanced = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let applier = WindowAccessibility(axClient: axClient, scheduler: registry, enhancedUICoordinator: enhanced)
        applier.registerWindow(widOut, pid: pidOut)
        applier.registerWindow(widIn, pid: pidIn)
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: stash,
            spaceBridge: bridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: applier,
            policy: DefaultStageWindowPolicy(),
            stashJournal: journal
        )
        try await manager.bootstrap()
        let s1 = manager.stages[0].id
        let s2 = try await manager.createStage(name: "Invest", mode: .tabbedLayout, switchToNewStage: false).id
        try await manager.moveWindow(widOut, toStageID: s1, atZIndex: nil, performVisibilityTransition: false)
        try await manager.moveWindow(widIn, toStageID: s2, atZIndex: nil, performVisibilityTransition: false)
        manager.updateWindowFrameRecord(widIn, inStageID: s2, frame: PersistedRect(staleFrame))
        manager.preferredRevealFrameProvider = { stage, wid in
            (stage.id == s2 && wid == widIn) ? bentoTarget : nil
        }

        var reportedAppliedFrames: [WindowID: CGRect] = [:]
        manager.onDidApplySwitchRevealFrames = { frames in
            reportedAppliedFrames.merge(frames) { _, new in new }
        }

        // Prime degradation mode to non-.privateSpace before measuring the target switch.
        _ = try await manager.switchToStage(s2)
        _ = try await manager.switchToStage(s1)
        let freezeHistoryBefore = skyLight.snapshot().freezeHistory.count
        reportedAppliedFrames.removeAll()

        _ = try await manager.switchToStage(s2)

        let freezeHistoryDelta = Array(skyLight.snapshot().freezeHistory.dropFirst(freezeHistoryBefore))
        #expect(freezeHistoryDelta == ["disable", "reenable"])
        let actualIn = try #require(try axClient.readWindowSnapshot(pid: pidIn, windowID: widIn)?.frame)
        #expect(actualIn == bentoTarget)
        #expect(reportedAppliedFrames[widIn] == bentoTarget)
        #expect(manager.stage(for: s2)?.windowRecords[widIn]?.lastKnownFrame == PersistedRect(bentoTarget))
    }

    @Test("Stage-switch settle window suppresses spring animation across drift repair, auto-retile, and managed pane transition")
    @MainActor
    func settleWindowSuppressesAllPostSwitchAnimations() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true

        let pid: pid_t = 9421
        let wid = WindowID(94211)
        let start = CGRect(x: 0, y: 30, width: 1800, height: 1000)
        let target = CGRect(x: 0, y: 30, width: 900, height: 600)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.test.settle", localizedName: "SettleApp", isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: start, isMain: true, isFocused: true)
        ], for: pid)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        try await container.stageManager.moveWindow(wid, toStageID: stageID, atZIndex: nil, performVisibilityTransition: false)
        try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        container.armStageSwitchSettleWindow(duration: 2.0)
        #expect(container.isInStageSwitchSettleWindow)

        // Drain the async mode transition task first so it does not race with the drift assertion,
        // and verify handleStageModeTransition also suppresses spring animation during the settle window.
        await container.stageModeTransitionTask?.value
        #expect(!container.tileAnimator.isAnimating)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: start, isMain: true, isFocused: true)
        ], for: pid)
        await container.windowTracker.refreshAll()

        // 1. Bounded drift repair snaps immediately without TileAnimator.
        container.driftRepairScheduler.recordExpectedFrames([wid: target], resetUnchangedAttempts: true)
        await container.performBoundedDriftRepairIfNeeded()
        #expect(!container.tileAnimator.isAnimating)
        let afterDrift = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(afterDrift == target)

        // 2. Managed pane transition snaps in 1 write without 60-frame interpolation.
        let outcome = await container.applyManagedPaneTransition(
            windowID: wid,
            pid: pid,
            from: start,
            to: target,
            bundleIdentifier: "com.test.settle",
            expectedStageID: stageID,
            expectedDisplayKey: nil,
            resetDriftAttempts: true,
            manageInFlightGuard: false,
            requireActiveNonNativeTarget: false,
            recordResizeOutcome: false
        )
        #expect(outcome.framesEmitted == 1)
        #expect(!container.tileAnimator.isAnimating)

        // 3. Debounced auto-retile suppresses animation during settle window.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: start, isMain: true, isFocused: true)
        ], for: pid)
        await container.windowTracker.refreshAll()
        container.lastRetileStructureSignature = nil
        await container.executeDebouncedAutoRetile()
        #expect(!container.tileAnimator.isAnimating)
    }

    @Test("LiveWindowFrameParker.restoreFramesBatchSynchronously leases AXEnhancedUserInterface when resizing")
    @MainActor
    func restoreFramesBatchDisablesAndRestoresEnhancedUIWhenResizing() async throws {
        let axClient = FakeAXClient(trusted: true)
        let pid: pid_t = 9431
        let wid = WindowID(94311)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let shrunk = CGRect(x: 2558, y: 1438, width: 400, height: 900)
        let target = CGRect(x: 1280, y: 60, width: 1280, height: 675)

        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Home", role: "AXWindow", subrole: "AXStandardWindow", frame: shrunk, isMain: true, isFocused: true)
        ], for: pid)
        axClient.setEnhancedUI(true, for: pid)

        let euiDuringFrameWrite = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        axClient.setFrameOverride { req, p, _ in
            euiDuringFrameWrite.withLock { $0 = try? axClient.isEnhancedUserInterfaceEnabled(pid: p) }
            return req
        }

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let enhanced = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in shrunk },
            displaysProvider: { [display] },
            enhancedUICoordinator: enhanced
        )

        let results = parker.restoreFramesBatchSynchronously(
            [(windowID: wid, pid: pid, originalFrame: PersistedRect(target))],
            totalTimeout: .milliseconds(250)
        )
        #expect(results[wid] == true)
        #expect(euiDuringFrameWrite.withLock { $0 } == false)
        #expect(axClient.enhancedUITransitions.map(\.enabled) == [false, true])
    }

    @Test("WindowSpaceBridgeCompositorFreezer holds freeze past 120ms when configured with 280ms watchdog and thaws cleanly")
    func compositorFreezerHoldsPast120msAndThawsCleanly() async throws {
        let skyLight = FakeSkyLightBridge()
        let bridge = WindowSpaceBridge(bridge: skyLight, maxFreezeDuration: 0.08)
        let freezer = WindowSpaceBridgeCompositorFreezer(spaceBridge: bridge, maxFreezeDuration: 0.28)

        let token = try #require(freezer.disableUpdates())
        try? await Task.sleep(for: .milliseconds(150))
        #expect(bridge.isCompositorFrozen)
        #expect(skyLight.snapshot().freezeHistory == ["disable"])

        freezer.reenableUpdates(token)
        #expect(!bridge.isCompositorFrozen)
        #expect(skyLight.snapshot().freezeHistory == ["disable", "reenable"])

        // Double-thaw of a consumed token must NOT fall through to bare thawCompositor()
        // or decrement a newer concurrent freeze.
        let newerToken = try #require(freezer.disableUpdates())
        freezer.reenableUpdates(token)
        #expect(bridge.isCompositorFrozen)
        #expect(skyLight.snapshot().freezeHistory == ["disable", "reenable", "disable"])
        freezer.reenableUpdates(newerToken)
        #expect(!bridge.isCompositorFrozen)
        #expect(skyLight.snapshot().freezeHistory == ["disable", "reenable", "disable", "reenable"])
    }
}
