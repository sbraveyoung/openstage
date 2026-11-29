import ApplicationServices
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

private final class ReattachCancellationGatedScheduler: AppAXThreadScheduling, @unchecked Sendable {
    private struct State: Sendable {
        var gateSchedule: Bool = false
        var scheduleEntered: Bool = false
        var scheduleGateOpen: Bool = false
        var scheduleEnteredWaiters: [CheckedContinuation<Void, Never>] = []
        var scheduleGateWaiters: [CheckedContinuation<Void, Never>] = []

        var gateCleanup: Bool = false
        var cleanupEntered: Bool = false
        var cleanupGateOpen: Bool = false
        var cleanupEnteredWaiters: [CheckedContinuation<Void, Never>] = []
        var cleanupGateWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func gateNextSchedule() {
        lock.withLock { state in
            state.gateSchedule = true
            state.scheduleEntered = false
            state.scheduleGateOpen = false
        }
    }

    func waitUntilScheduleEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.scheduleEntered { return true }
                state.scheduleEnteredWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    func resumeSchedule() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.scheduleGateOpen = true
            let w = state.scheduleGateWaiters
            state.scheduleGateWaiters.removeAll()
            return w
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func gateNextCleanup() {
        lock.withLock { state in
            state.gateCleanup = true
            state.cleanupEntered = false
            state.cleanupGateOpen = false
        }
    }

    func waitUntilCleanupEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.cleanupEntered { return true }
                state.cleanupEnteredWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    func resumeCleanup() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.cleanupGateOpen = true
            let w = state.cleanupGateWaiters
            state.cleanupGateWaiters.removeAll()
            return w
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func schedule<T: Sendable>(
        for pid: pid_t,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let (shouldWait, enteredWaiters) = lock.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
            let gate = state.gateSchedule
            state.gateSchedule = false
            if gate {
                state.scheduleEntered = true
            }
            let w = gate ? state.scheduleEnteredWaiters : []
            if gate {
                state.scheduleEnteredWaiters.removeAll()
            }
            return (gate, w)
        }
        for waiter in enteredWaiters {
            waiter.resume()
        }

        if shouldWait {
            await withCheckedContinuation { continuation in
                let open = lock.withLock { state -> Bool in
                    if state.scheduleGateOpen { return true }
                    state.scheduleGateWaiters.append(continuation)
                    return false
                }
                if open {
                    continuation.resume()
                }
            }
        }

        return try await Task.detached(priority: .userInitiated) {
            try operation()
        }.value
    }

    func performUncancellableCleanup(
        for pid: pid_t,
        operation: @escaping @Sendable () -> Void
    ) async {
        let (shouldWait, enteredWaiters) = lock.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
            let gate = state.gateCleanup
            state.gateCleanup = false
            if gate {
                state.cleanupEntered = true
            }
            let w = gate ? state.cleanupEnteredWaiters : []
            if gate {
                state.cleanupEnteredWaiters.removeAll()
            }
            return (gate, w)
        }
        for waiter in enteredWaiters {
            waiter.resume()
        }

        if shouldWait {
            await withCheckedContinuation { continuation in
                let open = lock.withLock { state -> Bool in
                    if state.cleanupGateOpen { return true }
                    state.cleanupGateWaiters.append(continuation)
                    return false
                }
                if open {
                    continuation.resume()
                }
            }
        }

        await Task.detached(priority: .utility) {
            operation()
        }.value
    }

    func reapThread(for pid: pid_t) {}
    func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {}
    func shutdownAll() {}
    func activeThreadPIDs() -> Set<pid_t> { [] }
}

@Suite("M1 WindowAccessibility, LiveAXClient, and AXObserverLifecycleAuthority")
struct WindowAccessibilityAndClientTests {
    @Test("LiveAXClient resolves private HIServices symbols and maps AXError codes accurately")
    func liveAXClientSymbolsAndErrorMapping() {
        // Both _AXUIElementGetWindow and _AXUIElementCreateWithRemoteToken exist in HIServices.
        #expect(LiveAXClient.isGetWindowSymbolAvailable == true)
        #expect(LiveAXClient.isRemoteTokenSymbolAvailable == true)

        #expect(LiveAXClient.mapAXError(.invalidUIElement, context: "test") == .invalidElement)
        #expect(LiveAXClient.mapAXError(.cannotComplete, context: "test", pid: 42) == .cannotComplete(42))
        #expect(LiveAXClient.mapAXError(.attributeUnsupported, context: "AXTitle") == .attributeUnsupported("AXTitle"))
        #expect(LiveAXClient.mapAXError(.actionUnsupported, context: "AXRaise") == .actionUnsupported("AXRaise"))
        #expect(LiveAXClient.mapAXError(.apiDisabled, context: "test") == .apiDisabled)
        #expect(LiveAXClient.mapAXError(.notImplemented, context: "spi") == .symbolUnavailable("spi"))
    }

    @Test("WindowAccessibility applies single and batch frames across PIDs with EnhancedUI lease and compositor freeze")
    func windowAccessibilitySingleAndBatchMutations() async throws {
        let axClient = FakeAXClient()
        let w1 = AXWindowSnapshot(windowID: WindowID(1001), pid: 10, title: "Editor", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let w2 = AXWindowSnapshot(windowID: WindowID(2001), pid: 20, title: "Terminal", frame: CGRect(x: 800, y: 0, width: 600, height: 600))
        axClient.setWindows([w1], for: 10)
        axClient.setWindows([w2], for: 20)
        axClient.setEnhancedUI(true, for: 10)
        axClient.setEnhancedUI(true, for: 20)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = FakeCompositorUpdateFreezer()
        let leaseCoordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: leaseCoordinator,
            pidLookup: { _ in nil }
        )

        let enumerated10 = try await accessibility.enumerateWindows(pid: 10)
        #expect(enumerated10.count == 1)
        accessibility.registerWindows([w2])

        let target1 = CGRect(x: 50, y: 50, width: 1000, height: 700)
        let singleResult = try await accessibility.applyFrame(target1, to: WindowID(1001), animated: false)
        #expect(singleResult.succeeded == true)
        #expect(singleResult.appliedFrame == target1)
        #expect(axClient.currentEnhancedUI(for: 10) == true)

        let batchTarget1 = CGRect(x: 0, y: 40, width: 1280, height: 1360)
        let batchTarget2 = CGRect(x: 1280, y: 40, width: 1280, height: 1360)
        let batchResults = try await accessibility.applyBatchFrames([
            WindowFrameMutation(windowID: WindowID(1001), frame: batchTarget1, animated: false),
            WindowFrameMutation(windowID: WindowID(2001), frame: batchTarget2, animated: false),
            WindowFrameMutation(windowID: WindowID(9999), frame: .zero, animated: false)
        ])

        #expect(batchResults.count == 3)
        #expect(batchResults[0].windowID == WindowID(1001))
        #expect(batchResults[0].succeeded == true)
        #expect(batchResults[0].appliedFrame == batchTarget1)
        #expect(batchResults[1].windowID == WindowID(2001))
        #expect(batchResults[1].succeeded == true)
        #expect(batchResults[1].appliedFrame == batchTarget2)
        #expect(batchResults[2].windowID == WindowID(9999))
        #expect(batchResults[2].succeeded == false)
        #expect(batchResults[2].error == .invalidWindowID(WindowID(9999)))

        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(axClient.mainThreadCallCount == 0)

        try await accessibility.raiseWindow(WindowID(1001))
        try await accessibility.focusWindow(WindowID(2001))
        try await accessibility.closeWindow(WindowID(1001))
        #expect(axClient.raisedWindows == [WindowID(1001)])
        #expect(axClient.focusedWindows == [WindowID(2001)])
        #expect(axClient.closedWindows == [WindowID(1001)])
    }

    @Test("AXObserverLifecycleAuthority attaches idempotently, reaps dead PIDs, and reattaches on recovery")
    func observerLifecycleAuthority() async throws {
        let axClient = FakeAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)

        try await authority.attach(pid: 10)
        try await authority.attach(pid: 10) // idempotent duplicate
        try await authority.attach(pid: 20)

        #expect(axClient.attachCount(for: 10) == 1)
        #expect(axClient.attachCount(for: 20) == 1)
        #expect(authority.attachedPIDs() == Set([10, 20]))

        let stream = authority.subscribeEvents()
        var iterator = stream.makeAsyncIterator()
        let expectedEvent = AXObserverNotificationEvent(pid: 10, windowID: WindowID(1), kind: .windowCreated)
        axClient.simulateEvent(expectedEvent)
        let received = await iterator.next()
        #expect(received == expectedEvent)

        // Reap PID 20 (terminated).
        await authority.reapTerminatedPIDs(runningPIDs: Set([10]))
        #expect(authority.attachedPIDs() == Set([10]))
        #expect(axClient.detachCount(for: 20) == 1)
        #expect(registry.activeThreadPIDs() == Set([10]))

        // Reattach all (e.g., on Accessibility recovery).
        await authority.reattachAll()
        #expect(axClient.detachCount(for: 10) == 1)
        #expect(axClient.attachCount(for: 10) == 2)
    }

    @Test("AXObserverLifecycleAuthority still detaches AXClient when AppAXThreadRegistry reaped the PID thread first")
    func detachStillRunsWhenThreadAlreadyReaped() async throws {
        let axClient = FakeAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)

        try await authority.attach(pid: 4001)
        #expect(authority.attachedPIDs() == Set([4001]))
        #expect(axClient.attachCount(for: 4001) == 1)

        // Simulate synchronous NSWorkspace.didTerminateApplicationNotification reaping the thread
        // before WindowTracker's async MainActor Task invokes reapTerminatedPIDs.
        registry.reapThread(for: 4001)
        #expect(registry.activeThreadPIDs().isEmpty)

        await authority.reapTerminatedPIDs(runningPIDs: [])
        #expect(!authority.attachedPIDs().contains(4001))
        #expect(axClient.detachCount(for: 4001) == 1)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("AXObserverLifecycleAuthority rolls back attach across Task cancellation and concurrent detachAll")
    func attachCancellationAndDetachAllRace() async throws {
        let axClient = FakeAXClient()
        let scheduler = GatedAppAXThreadScheduler()
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)

        // Case 1: Task cancelled while attach is awaiting scheduler.schedule.
        let cancelTask = Task {
            try await authority.attach(pid: 5001)
        }
        await scheduler.waitUntilScheduleEntered()
        cancelTask.cancel()
        scheduler.resumeSchedule()

        await #expect(throws: CancellationError.self) {
            try await cancelTask.value
        }
        #expect(!authority.attachedPIDs().contains(5001))
        #expect(axClient.detachCount(for: 5001) == 1)

        // Case 2: detachAll() runs while attach is in flight.
        let gatedScheduler2 = GatedAppAXThreadScheduler()
        let authority2 = AXObserverLifecycleAuthority(axClient: axClient, scheduler: gatedScheduler2)
        let attachTask = Task {
            try await authority2.attach(pid: 5002)
        }
        await gatedScheduler2.waitUntilScheduleEntered()
        await authority2.detachAll()
        gatedScheduler2.resumeSchedule()
        try await attachTask.value

        #expect(authority2.attachedPIDs().isEmpty)
        #expect(axClient.detachCount(for: 5002) == 1)
    }

    @Test("AXObserverLifecycleAuthority serializes post-detach re-attach while invalidated attach unwinds (Probe 1E)")
    func postDetachReattachWhileInvalidatedAttachUnwinds() async throws {
        // Case 1: ungate then immediately call attach(pid:) after detach(pid:).
        let axClient = FakeAXClient()
        let scheduler1 = GatedAppAXThreadScheduler()
        let authority1 = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler1)

        let staleAttach1 = Task {
            try await authority1.attach(pid: 7001)
        }
        await scheduler1.waitUntilScheduleEntered()
        await authority1.detach(pid: 7001)
        scheduler1.resumeSchedule()
        try await authority1.attach(pid: 7001)
        try await staleAttach1.value

        #expect(authority1.attachedPIDs() == Set([7001]))
        #expect(axClient.isAttached(pid: 7001) == true)

        // Case 2: queue re-attach BEFORE ungating, and also verify detachAll -> re-attach.
        let scheduler2 = GatedAppAXThreadScheduler()
        let authority2 = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler2)

        let staleAttach2 = Task {
            try await authority2.attach(pid: 7002)
        }
        await scheduler2.waitUntilScheduleEntered()
        await authority2.detachAll()
        let freshAttach2 = Task {
            try await authority2.attach(pid: 7002)
        }
        scheduler2.resumeSchedule()
        try await staleAttach2.value
        try await freshAttach2.value

        #expect(authority2.attachedPIDs() == Set([7002]))
        #expect(axClient.isAttached(pid: 7002) == true)
    }

    @Test("AXObserverLifecycleAuthority leaves zero ghost observers and zero main-thread detaches under concurrent storm (Probe 1F)")
    func concurrentAttachCancelDetachReapStorm() async {
        let axClient = FakeAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let pids: [pid_t] = [8001, 8002, 8003, 8004]

        for round in 0..<20 {
            await withTaskGroup(of: Void.self) { group in
                for pid in pids {
                    group.addTask {
                        let t = Task {
                            try? await authority.attach(pid: pid)
                        }
                        if (round + Int(pid)) % 3 == 0 {
                            t.cancel()
                        }
                        await t.value
                    }
                    group.addTask {
                        try? await authority.attach(pid: pid)
                    }
                    group.addTask {
                        await authority.detach(pid: pid)
                    }
                }
                if round % 4 == 0 {
                    group.addTask {
                        await authority.reattachAll()
                    }
                }
                if round % 5 == 0 {
                    group.addTask {
                        await authority.detachAll()
                    }
                }
                group.addTask {
                    await authority.reapTerminatedPIDs(runningPIDs: Set([8001, 8002]))
                }
            }
        }

        await authority.detachAll()
        #expect(authority.attachedPIDs().isEmpty)
        for pid in pids {
            #expect(axClient.isAttached(pid: pid) == false)
        }
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("AXObserverLifecycleAuthority clears attachedPIDs and allows re-attach when reattachAll is cancelled in flight (Probe 1E-5)")
    func reattachAllCancellationClearsAttachedPIDsAndAllowsReattach() async throws {
        let axClient = FakeAXClient()
        let scheduler = ReattachCancellationGatedScheduler()
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let pid: pid_t = 7005

        // Case 1: Cancel while scheduler.schedule is in flight (invalidatedAfterAttach).
        try await authority.attach(pid: pid)
        #expect(authority.attachedPIDs() == Set([pid]))
        #expect(axClient.isAttached(pid: pid) == true)

        scheduler.gateNextSchedule()
        let reattachAfterTask = Task {
            await authority.reattachAll()
        }
        await scheduler.waitUntilScheduleEntered()
        reattachAfterTask.cancel()
        scheduler.resumeSchedule()
        await reattachAfterTask.value

        #expect(!authority.attachedPIDs().contains(pid))
        #expect(!axClient.isAttached(pid: pid))

        // Subsequent attach(pid:) must not treat the detached PID as already attached.
        try await authority.attach(pid: pid)
        #expect(authority.attachedPIDs().contains(pid))
        #expect(axClient.isAttached(pid: pid) == true)

        // Case 2: Cancel while pre-attach detachObserverSafely cleanup is in flight (invalidatedBeforeAttach).
        scheduler.gateNextCleanup()
        let reattachBeforeTask = Task {
            await authority.reattachAll()
        }
        await scheduler.waitUntilCleanupEntered()
        reattachBeforeTask.cancel()
        scheduler.resumeCleanup()
        await reattachBeforeTask.value

        #expect(!authority.attachedPIDs().contains(pid))
        #expect(!axClient.isAttached(pid: pid))

        try await authority.attach(pid: pid)
        #expect(authority.attachedPIDs().contains(pid))
        #expect(axClient.isAttached(pid: pid) == true)
        #expect(axClient.mainThreadCallCount == 0)
    }
}
