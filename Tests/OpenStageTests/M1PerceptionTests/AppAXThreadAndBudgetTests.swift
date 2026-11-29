@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import Testing

@Suite("M1 AppAXThread, Registry, Cooldown, and ReadBudget")
struct AppAXThreadAndBudgetTests {
    private struct ThreadProbe: Sendable, Equatable {
        let isMainThread: Bool
        let threadObjectID: ObjectIdentifier
        let threadName: String
        let threadPID: pid_t?
    }

    @Test("Red Line 1: AppAXThreadRegistry executes per-PID operations on distinct non-main dedicated threads")
    func perPIDThreadIsolationAndReuse() async throws {
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let probeA1 = try await registry.schedule(for: 101) {
            ThreadProbe(
                isMainThread: Thread.isMainThread,
                threadObjectID: ObjectIdentifier(Thread.current),
                threadName: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID
            )
        }
        let probeA2 = try await registry.schedule(for: 101) {
            ThreadProbe(
                isMainThread: Thread.isMainThread,
                threadObjectID: ObjectIdentifier(Thread.current),
                threadName: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID
            )
        }
        let probeB = try await registry.schedule(for: 202) {
            ThreadProbe(
                isMainThread: Thread.isMainThread,
                threadObjectID: ObjectIdentifier(Thread.current),
                threadName: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID
            )
        }

        #expect(probeA1.isMainThread == false)
        #expect(probeA2.isMainThread == false)
        #expect(probeB.isMainThread == false)

        #expect(probeA1.threadPID == 101)
        #expect(probeB.threadPID == 202)
        #expect(probeA1.threadName == "com.openstage.ax.pid-101")
        #expect(probeB.threadName == "com.openstage.ax.pid-202")

        // Same PID reuses the exact same Thread; distinct PIDs use distinct Threads.
        #expect(probeA1.threadObjectID == probeA2.threadObjectID)
        #expect(probeA1.threadObjectID != probeB.threadObjectID)
        #expect(registry.activeThreadPIDs() == Set([101, 202]))
    }

    private struct CapturedThread: @unchecked Sendable {
        let thread: Thread
        let objectID: ObjectIdentifier
    }

    @Test("AppAXThreadRegistry reaps dead threads and rejects work after shutdown")
    func threadReapingAndShutdown() async throws {
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)

        let first = try await registry.schedule(for: 10) {
            CapturedThread(thread: Thread.current, objectID: ObjectIdentifier(Thread.current))
        }
        _ = try await registry.schedule(for: 20) { 1 }
        #expect(registry.activeThreadPIDs() == Set([10, 20]))

        registry.reapTerminatedProcesses(runningPIDs: Set([10]))
        #expect(registry.activeThreadPIDs() == Set([10]))

        // Reaping PID 10 forces a fresh thread if scheduled again later.
        registry.reapThread(for: 10)
        #expect(registry.activeThreadPIDs().isEmpty)
        let second = try await registry.schedule(for: 10) {
            CapturedThread(thread: Thread.current, objectID: ObjectIdentifier(Thread.current))
        }
        #expect(second.thread !== first.thread)
        #expect(second.objectID != first.objectID)
        withExtendedLifetime(first) {}

        registry.shutdownAll()
        #expect(registry.activeThreadPIDs().isEmpty)

        await #expect(throws: AXClientError.threadStopped(10)) {
            try await registry.schedule(for: 10) { 42 }
        }
    }

    @Test("AXUnresponsiveProcessCooldown applies exponential backoff and short-circuits hung PIDs")
    func cooldownExponentialBackoffAndShortCircuit() async throws {
        let clock = MutableClock()
        let cooldown = AXUnresponsiveProcessCooldown(
            failureThreshold: 2,
            baseCooldown: 1.0,
            maxCooldown: 8.0,
            now: { clock.now }
        )
        let registry = AppAXThreadRegistry(cooldown: cooldown, observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        // Failure 1 (below threshold 2): no cooldown yet.
        await #expect(throws: AXClientError.cannotComplete(500)) {
            try await registry.schedule(for: 500) { () -> Int in
                throw AXClientError.cannotComplete(500)
            }
        }
        #expect(!cooldown.isInCooldown(pid: 500))

        // Failure 2 (reaches threshold): enters 1.0s cooldown.
        await #expect(throws: AXClientError.cannotComplete(500)) {
            try await registry.schedule(for: 500) { () -> Int in
                throw AXClientError.cannotComplete(500)
            }
        }
        #expect(cooldown.isInCooldown(pid: 500))
        #expect(cooldown.cooldownRemaining(for: 500) == 1.0)

        // While in cooldown, registry short-circuits before executing closure.
        await #expect(throws: AXClientError.processInCooldown(pid: 500, retryAfter: 1.0)) {
            try await registry.schedule(for: 500) { 999 }
        }

        // Advance past 1.0s, fail again -> exponential backoff doubles to 2.0s.
        clock.advance(by: 1.1)
        #expect(!cooldown.isInCooldown(pid: 500))
        await #expect(throws: AXClientError.cannotComplete(500)) {
            try await registry.schedule(for: 500) { () -> Int in
                throw AXClientError.cannotComplete(500)
            }
        }
        #expect(cooldown.cooldownRemaining(for: 500) == 2.0)

        // Advance past 2.0s and succeed -> resets failure count completely.
        clock.advance(by: 2.1)
        let value = try await registry.schedule(for: 500) { 77 }
        #expect(value == 77)
        #expect(cooldown.consecutiveFailures(for: 500) == 0)
    }

    @Test("AXReadBudget enforces per-PID and global quotas and rolls over on tick advance")
    func readBudgetQuotasAndRollover() {
        let clock = MutableClock()
        let budget = AXReadBudget(
            tickDuration: 0.1,
            maxReadsPerPIDPerTick: 2,
            maxGlobalReadsPerTick: 3,
            now: { clock.now }
        )

        #expect(budget.tryConsume(pid: 1) == .allowed(remainingForPID: 1, remainingGlobal: 2))
        #expect(budget.tryConsume(pid: 1) == .allowed(remainingForPID: 0, remainingGlobal: 1))

        // PID 1 exhausted its per-PID quota of 2.
        if case let .exhausted(retryAfter) = budget.tryConsume(pid: 1) {
            #expect(retryAfter > 0 && retryAfter <= 0.1)
        } else {
            Issue.record("Expected per-PID budget exhaustion")
        }

        // PID 2 can still consume the 1 remaining global read.
        #expect(budget.tryConsume(pid: 2) == .allowed(remainingForPID: 1, remainingGlobal: 0))

        // Global quota of 3 is now exhausted even for PID 3.
        if case .exhausted = budget.tryConsume(pid: 3) {
            // expected
        } else {
            Issue.record("Expected global budget exhaustion")
        }

        // Advancing clock past tickDuration resets quotas cleanly.
        clock.advance(by: 0.11)
        #expect(budget.remaining(for: 1) == 2)
        #expect(budget.remainingGlobal() == 3)
        #expect(budget.tryConsume(pid: 1) == .allowed(remainingForPID: 1, remainingGlobal: 2))
    }

    @Test("AppAXThread deinit stops dedicated thread cleanly without explicit stop()")
    func deinitStopsThreadWithoutExplicitStop() async throws {
        weak var weakThread: AppAXThread?
        do {
            let thread = AppAXThread(pid: 901)
            weakThread = thread
            let threadPID = try await thread.perform {
                AppAXThread.currentThreadPID
            }
            #expect(threadPID == 901)
        }
        #expect(weakThread == nil)
    }
}
