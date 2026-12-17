@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import os
import Testing

private enum TestSampleError: Error, Equatable {
    case boom
}

@Suite("M1 EnhancedUI Transaction Lease (Red Line 2)")
struct EnhancedUITransactionTests {
    @Test("Red Line 2: Disables AXEnhancedUserInterface before mutation and restores when originally true")
    func pairedDisableAndRestoreWhenEnabled() async throws {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(true, for: 42)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = FakeCompositorUpdateFreezer()
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        let observedDuringMutation = try await coordinator.withLease(for: 42, freezeCompositor: true) {
            axClient.currentEnhancedUI(for: 42)
        }

        #expect(observedDuringMutation == false)
        #expect(axClient.currentEnhancedUI(for: 42) == true)
        #expect(axClient.enhancedUITransitions.map(\.enabled) == [false, true])
        #expect(axClient.mainThreadCallCount == 0)
        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(freezer.activeTokenCount == 0)
        #expect(coordinator.activeLeaseDepth(for: 42) == 0)
    }

    @Test("Leaves AXEnhancedUserInterface false without spurious writes when originally false")
    func noSpuriousRestoreWhenOriginallyDisabled() async throws {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(false, for: 42)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let value = try await coordinator.withLease(for: 42) { 123 }

        #expect(value == 123)
        #expect(axClient.currentEnhancedUI(for: 42) == false)
        #expect(axClient.enhancedUITransitions.isEmpty)
    }

    @Test("Restores AXEnhancedUserInterface and thaws compositor on thrown error")
    func pairedRestoreOnThrownError() async {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(true, for: 77)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = FakeCompositorUpdateFreezer()
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        await #expect(throws: TestSampleError.boom) {
            try await coordinator.withLease(for: 77, freezeCompositor: true) { () -> Int in
                #expect(axClient.currentEnhancedUI(for: 77) == false)
                throw TestSampleError.boom
            }
        }

        #expect(axClient.currentEnhancedUI(for: 77) == true)
        #expect(axClient.enhancedUITransitions.map(\.enabled) == [false, true])
        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(freezer.activeTokenCount == 0)
    }

    @Test("Restores AXEnhancedUserInterface and thaws compositor on Task cancellation")
    func pairedRestoreOnTaskCancellation() async {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(true, for: 88)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = FakeCompositorUpdateFreezer()
        let sleepController = DeterministicSleepController()
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        let task = Task {
            try await coordinator.withLease(for: 88, freezeCompositor: true) {
                try await sleepController.sleep(.seconds(10))
                return "unreachable"
            }
        }

        await sleepController.waitUntilSleepCount(1)
        #expect(axClient.currentEnhancedUI(for: 88) == false)
        #expect(freezer.activeTokenCount == 1)

        task.cancel()
        _ = await task.result

        #expect(axClient.currentEnhancedUI(for: 88) == true)
        #expect(axClient.enhancedUITransitions.map(\.enabled) == [false, true])
        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(freezer.activeTokenCount == 0)
    }

    @Test("Nested leases and batch leases ref-count EnhancedUI and compositor freeze cleanly")
    func nestedAndBatchLeases() async throws {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(true, for: 10)
        axClient.setEnhancedUI(true, for: 20)
        axClient.setEnhancedUIUnsupported(true, for: 30)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = FakeCompositorUpdateFreezer()
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        try await coordinator.withBatchLease(for: Set([10, 20, 30]), freezeCompositor: true) {
            #expect(coordinator.activeLeaseDepth(for: 10) == 1)
            #expect(axClient.currentEnhancedUI(for: 10) == false)
            #expect(axClient.currentEnhancedUI(for: 20) == false)

            // Re-entrant nested lease for PID 10 does not re-enable on inner exit.
            try await coordinator.withLease(for: 10, freezeCompositor: true) {
                #expect(coordinator.activeLeaseDepth(for: 10) == 2)
                #expect(freezer.disableCount == 1)
            }
            #expect(coordinator.activeLeaseDepth(for: 10) == 1)
            #expect(axClient.currentEnhancedUI(for: 10) == false)
            #expect(freezer.reenableCount == 0)
        }

        #expect(axClient.currentEnhancedUI(for: 10) == true)
        #expect(axClient.currentEnhancedUI(for: 20) == true)
        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(coordinator.activeLeaseDepth(for: 10) == 0)
    }

    @Test("Concurrent withLease callers wait until disableUpdates completes before executing operations")
    func concurrentCallersWaitForDisableUpdatesCompletion() async throws {
        let axClient = FakeAXClient()
        axClient.setEnhancedUI(true, for: 10)
        axClient.setEnhancedUI(true, for: 20)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = GatedCompositorUpdateFreezer(pauseOnDisable: true)
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        let unfrozenExecutions = OSAllocatedUnfairLock(initialState: 0)
        let secondTaskEntered = OSAllocatedUnfairLock(initialState: false)

        let task1 = Task {
            try await coordinator.withLease(for: 10, freezeCompositor: true) {
                if !freezer.isCurrentlyFrozen {
                    unfrozenExecutions.withLock { $0 += 1 }
                }
            }
        }

        await freezer.waitUntilDisableEntered()

        let task2 = Task {
            try await coordinator.withLease(for: 20, freezeCompositor: true) {
                secondTaskEntered.withLock { $0 = true }
                if !freezer.isCurrentlyFrozen {
                    unfrozenExecutions.withLock { $0 += 1 }
                }
            }
        }

        // Wait until task2 has acquired its PID lease (which intentionally runs BEFORE
        // compositor freeze per 03-P0-1) and is queued behind task1's in-flight disableUpdates().
        for _ in 0..<200 where coordinator.activeLeaseDepth(for: 20) == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        // Task 2 MUST wait for Task 1's disableUpdates() to finish before entering operation().
        #expect(secondTaskEntered.withLock { $0 } == false)
        #expect(freezer.disableCount == 0)

        freezer.resumeDisable()
        _ = try await task1.value
        _ = try await task2.value

        #expect(unfrozenExecutions.withLock { $0 } == 0)
        #expect(secondTaskEntered.withLock { $0 } == true)
        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(!freezer.isCurrentlyFrozen)
    }

    @Test("Staggered reenableUpdates completes strictly before subsequent disableUpdates begins")
    func staggeredReenableCompletesBeforeNextDisable() async throws {
        let axClient = FakeAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let freezer = GatedCompositorUpdateFreezer(pauseOnReenable: true)
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )

        let task1 = Task {
            try await coordinator.withLease(for: 10, freezeCompositor: true) {
                // No-op mutation
            }
        }

        await freezer.waitUntilReenableEntered()

        let task2EnteredOperation = OSAllocatedUnfairLock(initialState: false)
        let task2 = Task {
            try await coordinator.withLease(for: 20, freezeCompositor: true) {
                task2EnteredOperation.withLock { $0 = true }
            }
        }

        for _ in 0..<20 {
            await Task.yield()
        }
        // Task 2 MUST NOT call disableUpdates() or enter operation() while Task 1 is still thawing.
        #expect(freezer.disableCount == 1)
        #expect(task2EnteredOperation.withLock { $0 } == false)

        freezer.resumeReenable()
        _ = try await task1.value
        _ = try await task2.value

        #expect(freezer.overlappingFreezeDetected == false)
        #expect(freezer.history == [
            "disable.begin", "disable.end",
            "reenable.begin", "reenable.end",
            "disable.begin", "disable.end",
            "reenable.begin", "reenable.end"
        ])
    }
}
