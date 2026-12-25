@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Combine
import CoreGraphics
import Foundation
import os
import Testing

private final class SpyRound11VisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    private struct State: Sendable {
        var statuses: [pid_t: AppVisibilityStatus] = [:]
        var declineHidePIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setStatus(_ status: AppVisibilityStatus, for pid: pid_t) {
        lock.withLock { $0.statuses[pid] = status }
    }

    func setDeclineHide(_ decline: Bool, for pid: pid_t) {
        lock.withLock { state in
            if decline {
                state.declineHidePIDs.insert(pid)
            } else {
                state.declineHidePIDs.remove(pid)
            }
        }
    }

    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statuses[pid] ?? .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCalls.append(pid)
            if state.declineHidePIDs.contains(pid) {
                return false
            }
            state.statuses[pid] = .hidden
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCalls.append(pid)
            state.statuses[pid] = .visible
            return true
        }
    }
}

private final class SpyRound11AXClient: AXClientProviding, @unchecked Sendable {
    struct HiddenCall: Sendable, Equatable {
        let hidden: Bool
        let pid: pid_t
    }

    struct SetFrameCall: Sendable, Equatable {
        let pid: pid_t
        let windowID: WindowID
        let frame: CGRect
    }

    private struct State: Sendable {
        var trusted: Bool = true
        var failSetApplicationHidden: Bool = false
        var hiddenCalls: [HiddenCall] = []
        var setFrameCalls: [SetFrameCall] = []
        var framesByWindowID: [WindowID: CGRect] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setFailSetApplicationHidden(_ fail: Bool) {
        lock.withLock { $0.failSetApplicationHidden = fail }
    }

    func setFrameSnapshot(_ frame: CGRect, for windowID: WindowID) {
        lock.withLock { $0.framesByWindowID[windowID] = frame }
    }

    func frameSnapshot(for windowID: WindowID) -> CGRect? {
        lock.withLock { $0.framesByWindowID[windowID] }
    }

    var hiddenCalls: [HiddenCall] { lock.withLock { $0.hiddenCalls } }
    var setFrameCalls: [SetFrameCall] { lock.withLock { $0.setFrameCalls } }

    func isProcessTrusted() -> Bool {
        lock.withLock { $0.trusted }
    }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] { [] }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        guard isProcessTrusted() else { throw AXClientError.accessibilityNotTrusted }
        let frame = lock.withLock { $0.framesByWindowID[windowID] }
        guard let frame else { return nil }
        return AXWindowSnapshot(
            windowID: windowID,
            pid: pid,
            title: "Win",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: frame
        )
    }

    func readFocusedWindowID(pid: pid_t) throws -> WindowID? { nil }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.framesByWindowID[windowID] = frame
            state.setFrameCalls.append(SetFrameCall(pid: pid, windowID: windowID, frame: frame))
            return frame
        }
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}

    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if state.failSetApplicationHidden {
                throw AXClientError.cannotComplete(pid)
            }
            state.hiddenCalls.append(HiddenCall(hidden: hidden, pid: pid))
        }
    }

    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
    func detachObserver(pid: pid_t) throws {}
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

private final class GatedAXScheduler: AppAXThreadScheduling, @unchecked Sendable {
    private struct State: Sendable {
        var gated: Bool = false
        var waitingContinuations: [CheckedContinuation<Void, Never>] = []
        var waiterHooks: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var inFlightCount: Int = 0
        var idleWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setGated(_ gated: Bool) {
        let toResume = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.gated = gated
            if !gated {
                let pending = state.waitingContinuations
                state.waitingContinuations.removeAll()
                return pending
            }
            return []
        }
        for cont in toResume {
            cont.resume()
        }
    }

    func waitUntilQueuedCount(_ count: Int) async {
        await withCheckedContinuation { cont in
            let satisfied = lock.withLock { state -> Bool in
                if state.waitingContinuations.count >= count {
                    return true
                }
                state.waiterHooks.append((target: count, continuation: cont))
                return false
            }
            if satisfied {
                cont.resume()
            }
        }
    }

    func waitUntilIdle() async {
        await withCheckedContinuation { cont in
            let idle = lock.withLock { state -> Bool in
                if state.inFlightCount == 0 && state.waitingContinuations.isEmpty {
                    return true
                }
                state.idleWaiters.append(cont)
                return false
            }
            if idle {
                cont.resume()
            }
        }
    }

    func schedule<T: Sendable>(for pid: pid_t, operation: @escaping @Sendable () throws -> T) async throws -> T {
        let shouldWait = lock.withLock { state -> Bool in
            state.inFlightCount += 1
            return state.gated
        }
        defer {
            let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.inFlightCount = max(0, state.inFlightCount - 1)
                if state.inFlightCount == 0 && state.waitingContinuations.isEmpty {
                    let copy = state.idleWaiters
                    state.idleWaiters.removeAll()
                    return copy
                }
                return []
            }
            for cont in waiters {
                cont.resume()
            }
        }

        if shouldWait {
            await withCheckedContinuation { cont in
                let (releaseNow, waitersToResume) = lock.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
                    guard state.gated else { return (true, []) }
                    state.waitingContinuations.append(cont)
                    let queued = state.waitingContinuations.count
                    var toResume: [CheckedContinuation<Void, Never>] = []
                    var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
                    for hook in state.waiterHooks {
                        if queued >= hook.target {
                            toResume.append(hook.continuation)
                        } else {
                            remaining.append(hook)
                        }
                    }
                    state.waiterHooks = remaining
                    return (false, toResume)
                }
                for w in waitersToResume {
                    w.resume()
                }
                if releaseNow {
                    cont.resume()
                }
            }
        }
        return try operation()
    }

    func performUncancellableCleanup(for pid: pid_t, operation: @escaping @Sendable () -> Void) async {
        operation()
    }

    func reapThread(for pid: pid_t) {}
    func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {}
    func shutdownAll() {}
    func activeThreadPIDs() -> Set<pid_t> { [] }
    func cooldownRemaining(for pid: pid_t) -> TimeInterval? { nil }
}

@Suite("Round 11 Stage Frame, Isolation & TabStack Z-Order Tests")
@MainActor
struct Round11StageFrameIsolationAndTabZOrderTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-round11-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("1. Declined NSRunningApplication.hide tries AXHidden=true before corner-parking")
    func declinedHideTriesAXHiddenBeforeCornerParking() {
        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let wechatFrame = CGRect(x: 448, y: 191, width: 1664, height: 1058)
        let pid: pid_t = 9001
        let wid = WindowID(685)

        let axClient = SpyRound11AXClient()
        axClient.setFrameSnapshot(wechatFrame, for: wid)
        let driver = SpyRound11VisibilityDriver()
        driver.setStatus(.visible, for: pid)
        driver.setDeclineHide(true, for: pid)

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { [axClient] id in axClient.frameSnapshot(for: id) },
            displaysProvider: { [displayBounds] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])

        #expect(controller.miniaturize(windowID: wid) == true)
        #expect(driver.hideCalls == [pid, pid])
        #expect(axClient.hiddenCalls == [SpyRound11AXClient.HiddenCall(hidden: true, pid: pid)])
        #expect(axClient.setFrameCalls.count == 1)
        #expect(axClient.setFrameCalls.first?.windowID == wid)
        #expect(LiveWindowFrameParker.isFrameCornerParked(axClient.setFrameCalls[0].frame, in: [displayBounds]) == true)
        #expect(controller.isPIDHiddenByOpenStage(pid) == true)

        // When AXHidden itself throws, fall back to the already pre-parked off-screen frame without double-parking.
        axClient.setFailSetApplicationHidden(true)
        #expect(controller.unminiaturize(windowID: wid) == true)
        #expect(axClient.setFrameCalls.count == 2)
        #expect(axClient.setFrameCalls.last?.frame == wechatFrame)
        driver.setStatus(.visible, for: pid)
        #expect(controller.miniaturize(windowID: wid) == true)
        #expect(axClient.setFrameCalls.count == 3)
        #expect(axClient.setFrameCalls.last?.windowID == wid)
        #expect(LiveWindowFrameParker.isFrameCornerParked(axClient.setFrameCalls.last!.frame, in: [displayBounds]) == true)
        #expect(controller.isPIDHiddenByOpenStage(pid) == false)
    }

    @Test("2. Corner-parked band & clamped bottom-right frame restore saved centered .native frame on switch")
    func clampedBottomRightFrameRestoresSavedNativeFrameOnSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let centeredFrame = CGRect(x: 448, y: 191, width: 1664, height: 1058)
        let clampedFrame = CGRect(x: 896, y: 382, width: 1664, height: 1058)
        let wechatWID = WindowID(685)
        let wechatPID: pid_t = 3001
        let otherWID = WindowID(686)
        let otherPID: pid_t = 3002

        let axClient = SpyRound11AXClient()
        axClient.setFrameSnapshot(centeredFrame, for: wechatWID)
        axClient.setFrameSnapshot(CGRect(x: 100, y: 100, width: 900, height: 700), for: otherWID)
        axClient.setFailSetApplicationHidden(true)

        let driver = SpyRound11VisibilityDriver()
        driver.setDeclineHide(true, for: wechatPID)

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-MAIN-R11",
            frame: displayBounds
        )
        let wWeChat = M2StageTestFixtures.makeTrackedWindow(
            id: wechatWID.rawValue,
            pid: wechatPID,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "WeChat",
            title: "WeChat",
            frame: centeredFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wStage2 = M2StageTestFixtures.makeTrackedWindow(
            id: otherWID.rawValue,
            pid: otherPID,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Stage2",
            frame: CGRect(x: 100, y: 100, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: .unavailable,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: CGSSpaceID(11),
                    spaces: [SkyLightSpaceDescriptor(spaceID: CGSSpaceID(11), type: .user, uuid: "S1")]
                )
            ]
        )
        skyLight.configure { state in
            state.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID
        }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let liveParker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { id in id == wechatWID ? wechatPID : otherPID },
            frameLookup: { [axClient] id in axClient.frameSnapshot(for: id) },
            displaysProvider: { [displayBounds] }
        )

        // Direct parked-band & bottom-right clamp detection assertions.
        #expect(liveParker.isFrameCornerParked(CGRect(x: 2558, y: 1402, width: 1200, height: 900)) == true)
        #expect(liveParker.isFrameCornerParked(CGRect(x: 2558, y: 1412, width: 1664, height: 1058)) == true)
        #expect(liveParker.isFrameClampedToBottomRightCorner(clampedFrame) == true)
        #expect(liveParker.isFrameClampedToBottomRightCorner(centeredFrame) == false)

        let visibilityController = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: liveParker
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            watchdog: nil,
            miniaturizer: visibilityController,
            frameParker: liveParker
        )
        let tracker = FakeWindowTracker(windows: [wWeChat, wStage2], focusedWindowID: wechatWID)
        let accessibility = FakeWindowFrameApplier()
        let policy = FakeStageWindowPolicy()
        let clock = MutableClock()
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: accessibility,
            policy: policy,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        try await manager.bootstrap()

        let stage1ID = manager.stages[0].id
        let stage2ID = try await manager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false).id
        try await manager.moveWindow(otherWID, toStageID: stage2ID)

        // Switch Stage 1 -> Stage 2: WeChat declines hide and falls back to corner park.
        _ = try await manager.switchToStage(stage2ID)

        // Simulate macOS clamping WeChat onscreen to bottom-right (896, 382) while stashed in Stage 1.
        axClient.setFrameSnapshot(clampedFrame, for: wechatWID)
        let clampedWeChat = M2StageTestFixtures.makeTrackedWindow(
            id: wechatWID.rawValue,
            pid: wechatPID,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "WeChat",
            title: "WeChat",
            frame: clampedFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        tracker.emit(.windowUpdated(clampedWeChat))

        // Stored centered frame in Stage 1 must not be overwritten while inactive/stashed.
        let savedStage1Frame = manager.stage(for: stage1ID)?.windowRecords[wechatWID]?.lastKnownFrame?.cgRect
        #expect(savedStage1Frame == centeredFrame)

        accessibility.clear()
        // Switch Stage 2 -> Stage 1: saved centered frame must be restored onto WeChat.
        _ = try await manager.switchToStage(stage1ID)

        let appliedCenteredOnWeChat = accessibility.operations.contains { op in
            if case let .applyFrame(wid, rect, _) = op {
                return wid == wechatWID && rect == centeredFrame
            }
            return false
        }
        let restoredByParker = axClient.setFrameCalls.last?.frame == centeredFrame && axClient.setFrameCalls.last?.windowID == wechatWID
        #expect(appliedCenteredOnWeChat || restoredByParker)
    }

    @Test("3. Grace-skipped inactive leak triggers post-switch sweep & background unhide re-isolation")
    func inactiveLeakSkippedDuringGraceIsCaughtByPostSwitchSweep() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-MAIN-LEAK")
        let stage1Win = M2StageTestFixtures.makeTrackedWindow(
            id: 1,
            pid: 1001,
            title: "Stage1",
            frame: CGRect(x: 60, y: 60, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let codexWin = M2StageTestFixtures.makeTrackedWindow(
            id: 97,
            pid: 1401,
            bundleIdentifier: "com.openai.codex",
            appName: "Codex",
            title: "Codex",
            frame: CGRect(x: 0, y: 60, width: 1200, height: 800),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let extraInactiveWin = M2StageTestFixtures.makeTrackedWindow(
            id: 99,
            pid: 1402,
            bundleIdentifier: "com.example.other",
            appName: "Other",
            title: "Other",
            frame: CGRect(x: 80, y: 80, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [stage1Win, codexWin, extraInactiveWin],
            focusedWindowID: stage1Win.windowID
        )
        harness.manager.inactiveLeakGuardGraceSeconds = 0.08
        try await harness.manager.bootstrap()

        let stage1ID = harness.manager.stages[0].id
        let stage2ID = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false).id
        try await harness.manager.moveWindow(codexWin.windowID, toStageID: stage2ID)
        try await harness.manager.moveWindow(extraInactiveWin.windowID, toStageID: stage2ID)

        _ = try await harness.manager.switchToStage(stage2ID)
        _ = try await harness.manager.switchToStage(stage1ID)

        // Simulate Codex escaping onto screen during the inactiveLeakGuardGraceSeconds window,
        // and simulate a stale journal removal as if Codex bypassed the previous stash.
        try harness.stashJournal.removeRestoredWindows([codexWin.windowID, extraInactiveWin.windowID])
        harness.windowTracker.emit(.windowUpdated(codexWin))

        let immediatelyPending = Set((try? harness.stashJournal.pendingRescueEntries())?.map(\.windowID) ?? [])
        #expect(!immediatelyPending.contains(codexWin.windowID))

        // Wait past the grace-scheduled post-switch verification sweep (~80ms + 30ms),
        // with bounded headroom for slower CI runners.
        var sweptPending = Set<WindowID>()
        let sweepDeadline = ContinuousClock.now + .milliseconds(1500)
        while ContinuousClock.now < sweepDeadline {
            sweptPending = Set((try? harness.stashJournal.pendingRescueEntries())?.map(\.windowID) ?? [])
            if sweptPending.contains(codexWin.windowID) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sweptPending.contains(codexWin.windowID))

        // Verify uninvited background unhide re-isolation skips PID recently unhidden by OpenStage,
        // and re-stashes uninvited inactive PID.
        try harness.stashJournal.removeRestoredWindows([extraInactiveWin.windowID])
        harness.manager.recordOpenStageUnhide(pid: 1401)
        harness.manager.reisolateUninvitedInactivePIDIfNeeded(1401)
        harness.manager.reisolateUninvitedInactivePIDIfNeeded(1402)

        let reisolatedPending = Set((try? harness.stashJournal.pendingRescueEntries())?.map(\.windowID) ?? [])
        #expect(reisolatedPending.contains(extraInactiveWin.windowID))
    }

    @Test("4. TabbedLayout switch promotes active tab over stale focusedWindowID and skips raising inactive siblings")
    func tabbedLayoutSwitchPrefersActiveTabOverStaleFocusedWindowAndSkipsInactiveRaise() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-MAIN-TAB")
        let s1Win = M2StageTestFixtures.makeTrackedWindow(
            id: 1,
            pid: 2000,
            title: "S1",
            frame: CGRect(x: 40, y: 60, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let qianwenWin = M2StageTestFixtures.makeTrackedWindow(
            id: 98,
            pid: 2001,
            bundleIdentifier: "com.qianwen.office",
            appName: "Qianwen",
            title: "千问办公",
            frame: CGRect(x: 0, y: 60, width: 1200, height: 800),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let kittyWin = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 2002,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            frame: CGRect(x: 0, y: 60, width: 1200, height: 800),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [s1Win, qianwenWin, kittyWin],
            focusedWindowID: s1Win.windowID
        )
        try await harness.manager.bootstrap()

        let stage2ID = try await harness.manager.createStage(name: "工作", mode: .tabbedLayout, switchToNewStage: false).id
        try await harness.manager.moveWindow(kittyWin.windowID, toStageID: stage2ID)
        try await harness.manager.moveWindow(qianwenWin.windowID, toStageID: stage2ID)
        harness.manager.recordFocusedWindow(qianwenWin.windowID, inStageID: stage2ID, displayKey: monitor.stableKey)
        // Stale Stage.focusedWindowID points at inactive sibling 98.
        #expect(harness.manager.stage(for: stage2ID)?.focusedWindowID == qianwenWin.windowID)

        harness.manager.tabStackPreferredFocusWindowIDProvider = { sid, _ in
            sid == stage2ID ? kittyWin.windowID : nil
        }
        harness.manager.tabStackInactiveWindowIDsForStageProvider = { sid in
            sid == stage2ID ? [qianwenWin.windowID] : []
        }

        harness.windowAccessibility.clear()
        let result = try await harness.manager.switchToStage(stage2ID)

        guard case let .switched(summary) = result else {
            Issue.record("Expected switched result, got \(String(describing: result))")
            return
        }
        #expect(summary.focusedWindowID == kittyWin.windowID)
        #expect(harness.manager.stage(for: stage2ID)?.focusedWindowID == kittyWin.windowID)

        let labels = harness.windowAccessibility.operationLabels
        #expect(labels.contains("raise:69"))
        #expect(labels.contains("focus:69"))
        #expect(!labels.contains("raise:98"))
    }

    @Test("5. Stale async setApplicationHidden(false) is blocked if PID is re-hidden before execution")
    func staleAsyncUnhideBlockedWhenPIDReHidden() async {
        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let pid: pid_t = 1401
        let wid = WindowID(97)

        let axClient = SpyRound11AXClient()
        axClient.setFrameSnapshot(CGRect(x: 0, y: 60, width: 1200, height: 800), for: wid)
        let driver = SpyRound11VisibilityDriver()
        driver.setStatus(.visible, for: pid)
        let scheduler = GatedAXScheduler()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: scheduler,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { [axClient] id in axClient.frameSnapshot(for: id) },
            displaysProvider: { [displayBounds] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: scheduler,
            frameParker: parker
        )

        // Hide wid cleanly first.
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid) == true)
        #expect(controller.isPIDHiddenByOpenStage(pid) == true)

        // Gate the AX scheduler while unminiaturizing so async setApplicationHidden(false) queues behind the gate.
        scheduler.setGated(true)
        #expect(controller.unminiaturize(windowID: wid) == true)
        await scheduler.waitUntilQueuedCount(1)

        // Immediately switch away and re-hide pid before the queued unhide executes.
        driver.setStatus(.visible, for: pid)
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid) == true)

        // Release the gate and drain all queued AX closures.
        scheduler.setGated(false)
        await scheduler.waitUntilIdle()

        let unhiddenPIDCall = axClient.hiddenCalls.contains { !$0.hidden && $0.pid == pid }
        #expect(unhiddenPIDCall == false)
        #expect(controller.isPIDHiddenByOpenStage(pid) == true)
    }
}
