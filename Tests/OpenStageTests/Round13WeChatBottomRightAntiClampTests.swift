@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private final class Round13VisibilityDriverSpy: AppVisibilityControlling, @unchecked Sendable {
    private struct State: Sendable {
        var statusByPID: [pid_t: AppVisibilityStatus] = [:]
        var hideAttemptsByPID: [pid_t: Int] = [:]
        var hideSucceedsFromAttemptByPID: [pid_t: Int] = [:]
        var hideCallCount: Int = 0
        var unhideCallCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setStatus(_ status: AppVisibilityStatus, for pid: pid_t) {
        lock.withLock { $0.statusByPID[pid] = status }
    }

    /// Causes `hideApplication(for: pid)` to return `false` until the `attempt`-th call (1-based).
    /// Pass `Int.max` to make `hideApplication` always decline.
    func setHideSucceeds(fromAttempt attempt: Int, for pid: pid_t) {
        lock.withLock { $0.hideSucceedsFromAttemptByPID[pid] = attempt }
    }

    var hideCallCount: Int {
        lock.withLock { $0.hideCallCount }
    }

    func status(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statusByPID[pid] ?? .visible }
    }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statusByPID[pid] ?? .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCallCount += 1
            let attempt = state.hideAttemptsByPID[pid, default: 0] + 1
            state.hideAttemptsByPID[pid] = attempt
            if state.statusByPID[pid] == .hidden {
                return true
            }
            let threshold = state.hideSucceedsFromAttemptByPID[pid] ?? 1
            if attempt >= threshold {
                state.statusByPID[pid] = .hidden
                return true
            }
            return false
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCallCount += 1
            if state.statusByPID[pid] == .hidden {
                state.statusByPID[pid] = .visible
            }
            return true
        }
    }
}

private final class Round13AXClientSpy: AXClientProviding, @unchecked Sendable {
    private struct State: Sendable {
        var trusted: Bool = true
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var snapshotQueueByWindowID: [WindowID: [AXWindowSnapshot?]] = [:]
        var clampTransform: (@Sendable (CGRect, WindowID) -> CGRect)?
        var setFrameHistory: [(pid: pid_t, windowID: WindowID, requested: CGRect, applied: CGRect)] = []
        var appHiddenHistory: [(pid: pid_t, hidden: Bool)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) {
        lock.withLock { $0.windowsByPID[pid] = windows }
    }

    func setSnapshotSequence(_ sequence: [AXWindowSnapshot?], for windowID: WindowID) {
        lock.withLock { $0.snapshotQueueByWindowID[windowID] = sequence }
    }

    func setClampTransform(_ transform: (@Sendable (CGRect, WindowID) -> CGRect)?) {
        lock.withLock { $0.clampTransform = transform }
    }

    var setFrameHistory: [(pid: pid_t, windowID: WindowID, requested: CGRect, applied: CGRect)] {
        lock.withLock { $0.setFrameHistory }
    }

    func isProcessTrusted() -> Bool {
        lock.withLock { $0.trusted }
    }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        lock.withLock { $0.windowsByPID[pid] ?? [] }
    }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        lock.withLock { state in
            if var queue = state.snapshotQueueByWindowID[windowID], !queue.isEmpty {
                let next = queue.removeFirst()
                state.snapshotQueueByWindowID[windowID] = queue
                if let next {
                    var wins = state.windowsByPID[pid] ?? []
                    if let idx = wins.firstIndex(where: { $0.windowID == windowID }) {
                        wins[idx] = next
                    } else {
                        wins.append(next)
                    }
                    state.windowsByPID[pid] = wins
                }
                return next
            }
            return state.windowsByPID[pid]?.first(where: { $0.windowID == windowID })
        }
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
            state.setFrameHistory.append((pid: pid, windowID: windowID, requested: frame, applied: applied))
            return applied
        }
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {
        lock.withLock { $0.appHiddenHistory.append((pid: pid, hidden: hidden)) }
    }
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
    func detachObserver(pid: pid_t) throws {}
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

private final class Round13ImmediateAXScheduler: AppAXThreadScheduling, @unchecked Sendable {
    func schedule<T: Sendable>(
        for pid: pid_t,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            try operation()
        }.value
    }

    func performUncancellableCleanup(for pid: pid_t, operation: @escaping @Sendable () -> Void) async {
        await Task.detached(priority: .utility) { operation() }.value
    }

    func reapThread(for pid: pid_t) {}
    func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {}
    func shutdownAll() {}
    func activeThreadPIDs() -> Set<pid_t> { [] }
}

private final class Round13StageFrameApplierSpy: WindowFrameApplying, @unchecked Sendable {
    struct State: Sendable {
        var failWindowIDs: Set<WindowID> = []
        var appliedOperations: [(windowID: WindowID, frame: CGRect, animated: Bool)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setFailApplyFrame(_ shouldFail: Bool, for windowID: WindowID) {
        lock.withLock { state in
            if shouldFail {
                state.failWindowIDs.insert(windowID)
            } else {
                state.failWindowIDs.remove(windowID)
            }
        }
    }

    var appliedOperations: [(windowID: WindowID, frame: CGRect, animated: Bool)] {
        lock.withLock { $0.appliedOperations }
    }

    func clearOperations() {
        lock.withLock { $0.appliedOperations.removeAll() }
    }

    func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        let shouldFail = lock.withLock { state -> Bool in
            state.appliedOperations.append((windowID: windowID, frame: frame, animated: animated))
            return state.failWindowIDs.contains(windowID)
        }
        if shouldFail {
            return AXMutationResult(
                windowID: windowID,
                pid: 15737,
                requestedFrame: frame,
                appliedFrame: nil,
                succeeded: false,
                durationNanoseconds: 1
            )
        }
        return AXMutationResult(
            windowID: windowID,
            pid: 15737,
            requestedFrame: frame,
            appliedFrame: frame,
            succeeded: true,
            durationNanoseconds: 1
        )
    }

    func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        var results: [AXMutationResult] = []
        for mutation in mutations {
            results.append(try await applyFrame(mutation.frame, to: mutation.windowID, animated: mutation.animated))
        }
        return results
    }

    func raiseWindow(_ windowID: WindowID) async throws {}
    func focusWindow(_ windowID: WindowID) async throws {}
    func closeWindow(_ windowID: WindowID) async throws {}
}

@MainActor
private func waitUntil(
    timeoutMs: Int = 800,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
    while ContinuousClock.now < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite("Round 13 WeChat Bottom-Right Anti-Clamp Regression Tests")
@MainActor
struct Round13WeChatBottomRightAntiClampTests {
    nonisolated private static let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    nonisolated private static let centeredWeChatFrame = CGRect(x: 448, y: 206, width: 1664, height: 1058)
    nonisolated private static let clampedWeChatFrame = CGRect(x: 896, y: 382, width: 1664, height: 1058)
    nonisolated private static let weChatWID = WindowID(685)
    nonisolated private static let weChatPID: pid_t = 15737

    @Test("1. parkOffscreen rolls back synchronously and asynchronously when macOS clamps parked frame onto screen")
    func testParkOffscreenClampRollbackSyncAndAsync() async {
        // Part A: Sync path rejects clamped park, rolls back to sourceRect, fires callback, and returns false.
        let syncClient = Round13AXClientSpy()
        syncClient.setWindows([
            AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, title: "WeChat", frame: Self.centeredWeChatFrame)
        ], for: Self.weChatPID)
        syncClient.setClampTransform { frame, _ in
            frame.origin.x >= 2500 ? Self.clampedWeChatFrame : frame
        }

        let syncParker = LiveWindowFrameParker(
            axClient: syncClient,
            axThreadRegistry: nil,
            pidLookup: { _ in Self.weChatPID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )

        let rejectedSync = OSAllocatedUnfairLock(initialState: false)
        let syncResult = syncParker.parkOffscreen(
            windowID: Self.weChatWID,
            pid: Self.weChatPID,
            originalFrame: PersistedRect(Self.centeredWeChatFrame),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { wid, pid in
                #expect(wid == Self.weChatWID)
                #expect(pid == Self.weChatPID)
                rejectedSync.withLock { $0 = true }
            }
        )
        #expect(syncResult == false)
        #expect(rejectedSync.withLock { $0 } == true)
        #expect(syncClient.setFrameHistory.count == 2)
        #expect(syncClient.setFrameHistory.last?.applied == Self.centeredWeChatFrame)

        // Part B: Async path rejects clamped park, rolls back to sourceRect, and invokes callback.
        let asyncClient = Round13AXClientSpy()
        asyncClient.setWindows([
            AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, title: "WeChat", frame: Self.centeredWeChatFrame)
        ], for: Self.weChatPID)
        asyncClient.setClampTransform { frame, _ in
            frame.origin.x >= 2500 ? Self.clampedWeChatFrame : frame
        }
        let asyncParker = LiveWindowFrameParker(
            axClient: asyncClient,
            axThreadRegistry: Round13ImmediateAXScheduler(),
            pidLookup: { _ in Self.weChatPID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let rejectedAsync = OSAllocatedUnfairLock(initialState: false)
        _ = asyncParker.parkOffscreen(
            windowID: Self.weChatWID,
            pid: Self.weChatPID,
            originalFrame: PersistedRect(Self.centeredWeChatFrame),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in
                rejectedAsync.withLock { $0 = true }
            }
        )
        let asyncSettled = await waitUntil { rejectedAsync.withLock { $0 } && asyncClient.setFrameHistory.count == 2 }
        #expect(asyncSettled)
        #expect(asyncClient.setFrameHistory.last?.applied == Self.centeredWeChatFrame)

        // Part C: Normal un-clamped park succeeds without rollback.
        let okClient = Round13AXClientSpy()
        okClient.setWindows([
            AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, title: "WeChat", frame: Self.centeredWeChatFrame)
        ], for: Self.weChatPID)
        let okParker = LiveWindowFrameParker(
            axClient: okClient,
            axThreadRegistry: nil,
            pidLookup: { _ in Self.weChatPID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let rejectedOk = OSAllocatedUnfairLock(initialState: false)
        let okResult = okParker.parkOffscreen(
            windowID: Self.weChatWID,
            pid: Self.weChatPID,
            originalFrame: PersistedRect(Self.centeredWeChatFrame),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in rejectedOk.withLock { $0 = true } }
        )
        #expect(okResult == true)
        #expect(rejectedOk.withLock { $0 } == false)
        #expect(okClient.setFrameHistory.count == 1)
        #expect(okParker.isFrameCornerParked(okClient.setFrameHistory[0].applied, in: [Self.displayBounds]))

        // Part D: Bottom-right clamp detection must reject full-height right-half / full-width bottom-half tiles while catching clamped WeChat.
        let hdDisplay = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let rightHalfTile = CGRect(x: 960, y: 25, width: 960, height: 1055)
        let bottomHalfTile = CGRect(x: 0, y: 540, width: 1920, height: 540)
        #expect(LiveWindowFrameParker.isFrameClampedToBottomRightCorner(rightHalfTile, in: [hdDisplay]) == false)
        #expect(LiveWindowFrameParker.isFrameClampedToBottomRightCorner(bottomHalfTile, in: [hdDisplay]) == false)
        #expect(LiveWindowFrameParker.isFrameClampedToBottomRightCorner(Self.clampedWeChatFrame, in: [Self.displayBounds]) == true)
    }

    @Test("2. Declined hide retries via activation and multi-step backoff with zero park calls, and clamp rollback keeps state clean")
    func testDeclinedHideRetriesAndClampRollback() async {
        let stage2WID = WindowID(901)
        let stage2PID: pid_t = 20001

        // Part A: Activation-triggered retry hides declined frontmost app with zero parkOffscreen calls.
        let axA = Round13AXClientSpy()
        axA.setWindows([AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, frame: Self.centeredWeChatFrame)], for: Self.weChatPID)
        let driverA = Round13VisibilityDriverSpy()
        driverA.setHideSucceeds(fromAttempt: 2, for: Self.weChatPID)
        let schedulerA = Round13ImmediateAXScheduler()
        let parkerA = LiveWindowFrameParker(
            axClient: axA,
            axThreadRegistry: schedulerA,
            pidLookup: { $0 == Self.weChatWID ? Self.weChatPID : stage2PID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let controllerA = LiveWindowVisibilityController(
            axClient: axA,
            appVisibilityDriver: driverA,
            axThreadRegistry: schedulerA,
            frameParker: parkerA
        )
        controllerA.setRetryDelaysForTesting(declinedHideMs: [500, 500, 500])
        controllerA.prepareTransition(
            incomingWindowIDs: [stage2WID],
            windowPIDs: [Self.weChatWID: Self.weChatPID, stage2WID: stage2PID]
        )
        let miniA = controllerA.miniaturize(windowID: Self.weChatWID, fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame))
        #expect(miniA == true)
        #expect(controllerA.isPIDHiddenByOpenStage(Self.weChatPID) == true)

        controllerA.retryDeclinedHidesAfterIncomingActivation()
        #expect(driverA.status(for: Self.weChatPID) == .hidden)
        #expect(axA.setFrameHistory.count == 1)
        #expect(LiveWindowFrameParker.isFrameCornerParked(axA.setFrameHistory[0].applied, in: [Self.displayBounds]) == true)
        #expect(controllerA.isWindowHiddenParkedOrMinimized(Self.weChatWID) == true)
        #expect(controllerA.unminiaturize(windowID: Self.weChatWID) == true)
        let restoredA = await waitUntil { axA.setFrameHistory.last?.applied == Self.centeredWeChatFrame }
        #expect(restoredA)

        // Part B: Multi-step backoff succeeds on 3rd hide attempt after single FR-005 pre-park with zero extra park calls.
        let axB = Round13AXClientSpy()
        axB.setWindows([AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, frame: Self.centeredWeChatFrame)], for: Self.weChatPID)
        let driverB = Round13VisibilityDriverSpy()
        driverB.setHideSucceeds(fromAttempt: 3, for: Self.weChatPID)
        let schedulerB = Round13ImmediateAXScheduler()
        let parkerB = LiveWindowFrameParker(
            axClient: axB,
            axThreadRegistry: schedulerB,
            pidLookup: { $0 == Self.weChatWID ? Self.weChatPID : stage2PID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let controllerB = LiveWindowVisibilityController(
            axClient: axB,
            appVisibilityDriver: driverB,
            axThreadRegistry: schedulerB,
            frameParker: parkerB
        )
        controllerB.setRetryDelaysForTesting(declinedHideMs: [15, 25, 35])
        controllerB.prepareTransition(
            incomingWindowIDs: [stage2WID],
            windowPIDs: [Self.weChatWID: Self.weChatPID, stage2WID: stage2PID]
        )
        _ = controllerB.miniaturize(windowID: Self.weChatWID, fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame))
        let hidOnBackoff = await waitUntil { driverB.status(for: Self.weChatPID) == .hidden }
        #expect(hidOnBackoff)
        #expect(axB.setFrameHistory.count == 1)
        #expect(LiveWindowFrameParker.isFrameCornerParked(axB.setFrameHistory[0].applied, in: [Self.displayBounds]) == true)
        #expect(controllerB.unminiaturize(windowID: Self.weChatWID) == true)
        let restoredB = await waitUntil { axB.setFrameHistory.last?.applied == Self.centeredWeChatFrame }
        #expect(restoredB)

        // Part C: All hide retries decline AND AX clamps corner-park -> rolls back to centered and does not store parked/clamped frame.
        let axC = Round13AXClientSpy()
        axC.setWindows([AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, frame: Self.centeredWeChatFrame)], for: Self.weChatPID)
        axC.setClampTransform { frame, _ in frame.origin.x >= 2500 ? Self.clampedWeChatFrame : frame }
        let driverC = Round13VisibilityDriverSpy()
        driverC.setHideSucceeds(fromAttempt: Int.max, for: Self.weChatPID)
        let schedulerC = Round13ImmediateAXScheduler()
        let parkerC = LiveWindowFrameParker(
            axClient: axC,
            axThreadRegistry: schedulerC,
            pidLookup: { $0 == Self.weChatWID ? Self.weChatPID : stage2PID },
            frameLookup: { _ in Self.centeredWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let controllerC = LiveWindowVisibilityController(
            axClient: axC,
            appVisibilityDriver: driverC,
            axThreadRegistry: schedulerC,
            frameParker: parkerC
        )
        controllerC.setRetryDelaysForTesting(declinedHideMs: [10, 15])
        controllerC.prepareTransition(
            incomingWindowIDs: [stage2WID],
            windowPIDs: [Self.weChatWID: Self.weChatPID, stage2WID: stage2PID]
        )
        _ = controllerC.miniaturize(windowID: Self.weChatWID, fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame))
        let rolledBack = await waitUntil { axC.setFrameHistory.count >= 2 && axC.setFrameHistory.last?.applied == Self.centeredWeChatFrame }
        #expect(rolledBack)
        #expect(axC.setFrameHistory.last?.applied == Self.centeredWeChatFrame)

        _ = controllerC.unminiaturize(windowID: Self.weChatWID, fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(axC.setFrameHistory.allSatisfy { $0.requested != Self.clampedWeChatFrame })
    }

    @Test("3. Off-main hideSingleWindowViaParkOrMinimize prefers clean fallbackOriginalFrame over bottom-right clamped live frame")
    func testOffMainPrefersCleanFallbackOverClampedLiveFrame() async {
        let siblingWID = WindowID(686)
        let axClient = Round13AXClientSpy()
        axClient.setWindows([
            AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, title: "WeChat", frame: Self.clampedWeChatFrame),
            AXWindowSnapshot(windowID: siblingWID, pid: Self.weChatPID, title: "WeChat Sub", frame: CGRect(x: 100, y: 100, width: 500, height: 400)),
        ], for: Self.weChatPID)
        let driver = Round13VisibilityDriverSpy()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: nil,
            pidLookup: { _ in Self.weChatPID },
            frameLookup: { _ in Self.clampedWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: nil,
            frameParker: parker,
            originalFrameProvider: { _ in PersistedRect(Self.centeredWeChatFrame) }
        )
        // Same PID owns siblingWID in incoming stage -> forces single-window offscreen park.
        controller.prepareTransition(
            incomingWindowIDs: [siblingWID],
            windowPIDs: [Self.weChatWID: Self.weChatPID, siblingWID: Self.weChatPID]
        )

        let runOffMain: @Sendable () -> (wasMain: Bool, didPark: Bool) = {
            (Thread.isMainThread, controller.miniaturize(
                windowID: Self.weChatWID,
                fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame)
            ))
        }
        let outcome = await Task.detached(priority: .userInitiated) {
            runOffMain()
        }.value
        #expect(outcome.wasMain == false)
        #expect(outcome.didPark == true)

        let didRestore = controller.unminiaturize(windowID: Self.weChatWID)
        #expect(didRestore == true)
        #expect(axClient.setFrameHistory.last?.requested == Self.centeredWeChatFrame)
        #expect(axClient.setFrameHistory.last?.requested != Self.clampedWeChatFrame)
    }

    @Test("4. unminiaturize multi-step delayed restore recovers WeChat after initial nil AX snapshots")
    func testUnminiaturizeMultiStepDelayedRestoreAfterNilSnapshots() async {
        let axClient = Round13AXClientSpy()
        axClient.setSnapshotSequence([
            nil,
            nil,
            AXWindowSnapshot(windowID: Self.weChatWID, pid: Self.weChatPID, title: "WeChat", frame: Self.clampedWeChatFrame),
        ], for: Self.weChatWID)

        let driver = Round13VisibilityDriverSpy()
        driver.setStatus(.hidden, for: Self.weChatPID)
        let scheduler = Round13ImmediateAXScheduler()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: scheduler,
            pidLookup: { _ in Self.weChatPID },
            frameLookup: { _ in Self.clampedWeChatFrame },
            displaysProvider: { [Self.displayBounds] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: scheduler,
            frameParker: parker
        )
        controller.setRetryDelaysForTesting(unhideRestoreMs: [15, 25, 35, 45])
        controller.seedStashedWindows([Self.weChatWID: Self.weChatPID])

        let restored = controller.unminiaturize(
            windowID: Self.weChatWID,
            fallbackOriginalFrame: PersistedRect(Self.centeredWeChatFrame)
        )
        #expect(restored == true)

        let didMoveBackToCenter = await waitUntil {
            axClient.setFrameHistory.contains { $0.windowID == Self.weChatWID && $0.requested == Self.centeredWeChatFrame }
        }
        #expect(didMoveBackToCenter)
    }

    @Test("5. StageManager preserves centered native WeChat frame across absent-in-AX restore, >0.8s clamped arrival, rapid switch, and explicit user move")
    func testStageManagerAntiClampAndAutoRepair() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-round13-test5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-MAIN-2560",
            hardwareSerial: "SN-2560",
            index: 1,
            frame: Self.displayBounds,
            isMain: true
        )
        let weChatTracked = M2StageTestFixtures.makeTrackedWindow(
            id: Self.weChatWID.rawValue,
            pid: Self.weChatPID,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "WeChat",
            title: "WeChat",
            frame: Self.centeredWeChatFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let stage2Tracked = M2StageTestFixtures.makeTrackedWindow(
            id: 901,
            pid: 20001,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Work",
            frame: CGRect(x: 200, y: 120, width: 1200, height: 800),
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
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
        )
        skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let miniaturizer = FakeWindowMiniaturizer()
        let frameParker = FakeWindowFrameParker()
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            watchdog: nil,
            miniaturizer: miniaturizer,
            frameParker: frameParker
        )
        let nativeSpaceCoordinator = FakeNativeSpaceCoordinator()
        let desktopExposure = FakeDesktopExposureProvider()
        let topologyProvider = FakeDisplayTopologyProvider(monitors: [monitor])
        let windowTracker = FakeWindowTracker(windows: [weChatTracked, stage2Tracked], focusedWindowID: Self.weChatWID)
        let applierSpy = Round13StageFrameApplierSpy()
        let policy = FakeStageWindowPolicy()
        let clock = MutableClock()

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: applierSpy,
            policy: policy,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        manager.postSwitchVerificationDelay = nil

        try await manager.bootstrap()
        let stage1ID = manager.stages[0].id
        let stage2ID = try await manager.createStage(name: "工作", mode: .tabbedLayout, switchToNewStage: false).id
        try await manager.moveWindow(stage2Tracked.windowID, toStageID: stage2ID)

        // 1. Switch Stage 1 -> Stage 2; WeChat stashes cleanly with centered originalFrame.
        _ = try await manager.switchToStage(stage2ID)

        // 2. Simulate WeChat clamped at bottom-right while absent in AX when switching back Stage 2 -> Stage 1.
        let clampedArrival = M2StageTestFixtures.makeTrackedWindow(
            id: Self.weChatWID.rawValue,
            pid: Self.weChatPID,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "WeChat",
            title: "WeChat",
            frame: Self.clampedWeChatFrame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        windowTracker.setWindows([clampedArrival, stage2Tracked], focusedWindowID: stage2Tracked.windowID, emitSnapshot: false)
        applierSpy.setFailApplyFrame(true, for: Self.weChatWID)
        applierSpy.clearOperations()
        _ = try await manager.switchToStage(stage1ID)
        #expect(manager.hasPendingSwitchFrameRestoration(for: Self.weChatWID) == true)

        // 3. Sleep past the old 0.8s settle cutoff before WeChat arrives clamped at bottom-right.
        try? await Task.sleep(for: .milliseconds(900))
        applierSpy.setFailApplyFrame(false, for: Self.weChatWID)
        applierSpy.clearOperations()

        windowTracker.emit(.windowUpdated(clampedArrival))

        // Stage 1's saved record & stageStore must NEVER be poisoned with (896, 382),
        // and auto-repair must re-apply centeredFrame (448, 206).
        let autoRepaired = await waitUntil {
            applierSpy.appliedOperations.contains {
                $0.windowID == Self.weChatWID && $0.frame == Self.centeredWeChatFrame
            } && !manager.hasPendingSwitchFrameRestoration(for: Self.weChatWID)
        }
        #expect(autoRepaired)
        #expect(manager.stage(for: stage1ID)?.windowRecords[Self.weChatWID]?.lastKnownFrame == PersistedRect(Self.centeredWeChatFrame))
        #expect(stageStore.stage(id: stage1ID)?.windows.first(where: { $0.windowID == Self.weChatWID })?.lastKnownFrame == PersistedRect(Self.centeredWeChatFrame))

        // 4. Rapid re-switch: if window arrives clamped while applyFrame fails and user immediately switches Stage 1 -> Stage 2,
        // both Stage 1's record and the stashed originalFrame keep centeredFrame (448, 206).
        windowTracker.emit(.windowUpdated(weChatTracked))
        _ = try await manager.switchToStage(stage2ID)
        windowTracker.setWindows([clampedArrival, stage2Tracked], focusedWindowID: stage2Tracked.windowID, emitSnapshot: false)
        applierSpy.setFailApplyFrame(true, for: Self.weChatWID)
        _ = try await manager.switchToStage(stage1ID)
        windowTracker.emit(.windowUpdated(clampedArrival))
        _ = try await manager.switchToStage(stage2ID)

        #expect(manager.stage(for: stage1ID)?.windowRecords[Self.weChatWID]?.lastKnownFrame == PersistedRect(Self.centeredWeChatFrame))
        #expect(stageStore.stage(id: stage1ID)?.windows.first(where: { $0.windowID == Self.weChatWID })?.lastKnownFrame == PersistedRect(Self.centeredWeChatFrame))
        let pendingStash = try stashJournal.pendingRescueEntries().first(where: { $0.windowID == Self.weChatWID })
        #expect(pendingStash?.originalFrame == PersistedRect(Self.centeredWeChatFrame))

        // 5. Explicit user move (e.g., SnapDeck / manual placement via updateWindowFrameRecord) clears pending restoration and saves new frame.
        applierSpy.setFailApplyFrame(false, for: Self.weChatWID)
        _ = try await manager.switchToStage(stage1ID)
        manager.updateWindowFrameRecord(
            Self.weChatWID,
            inStageID: stage1ID,
            frame: PersistedRect(Self.clampedWeChatFrame),
            displayKey: monitor.stableKey
        )
        #expect(manager.hasPendingSwitchFrameRestoration(for: Self.weChatWID) == false)
        #expect(manager.stage(for: stage1ID)?.windowRecords[Self.weChatWID]?.lastKnownFrame == PersistedRect(Self.clampedWeChatFrame))
        #expect(stageStore.stage(id: stage1ID)?.windows.first(where: { $0.windowID == Self.weChatWID })?.lastKnownFrame == PersistedRect(Self.clampedWeChatFrame))
    }
}
