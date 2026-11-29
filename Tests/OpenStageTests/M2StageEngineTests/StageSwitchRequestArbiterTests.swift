@testable import OpenStageCore
@testable import OpenStagePersistence
import Foundation
import os
import Testing

private actor ArbiterGate {
    private var inFlightCount = 0
    private var maxConcurrentCount = 0
    private var executedTargets: [StageID] = []
    private var releaseWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var entryWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func enter(target: StageID, gateID: UUID?) async {
        inFlightCount += 1
        maxConcurrentCount = max(maxConcurrentCount, inFlightCount)
        executedTargets.append(target)

        let ready = entryWaiters.filter { executedTargets.count >= $0.target }
        entryWaiters.removeAll { executedTargets.count >= $0.target }
        for item in ready {
            item.continuation.resume()
        }

        if let gateID {
            await withCheckedContinuation { continuation in
                releaseWaiters[gateID] = continuation
            }
        }
        inFlightCount -= 1
    }

    func waitForEntryCount(_ count: Int) async {
        if executedTargets.count >= count {
            return
        }
        await withCheckedContinuation { continuation in
            entryWaiters.append((target: count, continuation: continuation))
        }
    }

    func release(gateID: UUID) {
        releaseWaiters.removeValue(forKey: gateID)?.resume()
    }

    func snapshot() -> (maxConcurrent: Int, targets: [StageID]) {
        (maxConcurrentCount, executedTargets)
    }
}

@Suite("M2Core StageSwitchRequestArbiter")
struct StageSwitchRequestArbiterTests {
    @Test("Rapid burst coalesces intermediate requests (latest-wins) without overlapping execution")
    func rapidBurstCoalescesLatestWins() async throws {
        let arbiter = StageSwitchRequestArbiter()
        let gate = ArbiterGate()

        let stageB = StageID()
        let stageC = StageID()
        let stageD = StageID()
        let gateB = UUID()

        let taskB = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageB)) { req in
                await gate.enter(target: req.targetStageID, gateID: gateB)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: nil,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        await gate.waitForEntryCount(1)
        #expect(await arbiter.isSwitching == true)

        let taskC = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageC)) { req in
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: stageB,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        while !(await arbiter.hasPendingRequest(for: .global)) {
            await Task.yield()
        }

        let taskD = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageD)) { req in
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: stageB,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        // C must immediately resolve as superseded by D before B even completes.
        let resultC = try await taskC.value
        #expect(resultC == .coalesced(supersededBy: stageD))

        await gate.release(gateID: gateB)
        let resultB = try await taskB.value
        let resultD = try await taskD.value

        if case let .switched(summaryB) = resultB {
            #expect(summaryB.toStageID == stageB)
        } else {
            Issue.record("Expected B to switch, got \(resultB)")
        }

        if case let .switched(summaryD) = resultD {
            #expect(summaryD.toStageID == stageD)
        } else {
            Issue.record("Expected D to switch, got \(resultD)")
        }

        let stats = await gate.snapshot()
        #expect(stats.maxConcurrent == 1)
        #expect(stats.targets == [stageB, stageD])
        #expect(await arbiter.isSwitching == false)
    }

    @Test("Re-entrant submission queues behind active execution without deadlock")
    func reentrantSubmissionQueuesCleanly() async throws {
        let arbiter = StageSwitchRequestArbiter()
        let gate = ArbiterGate()
        let stage1 = StageID()
        let stage2 = StageID()
        let reentrantHandle = OSAllocatedUnfairLock<Task<StageSwitchResult, Error>?>(initialState: nil)

        let firstResult = try await arbiter.submit(StageSwitchRequest(targetStageID: stage1)) { req in
            let nested = Task {
                try await arbiter.submit(StageSwitchRequest(targetStageID: stage2)) { nestedReq in
                    await gate.enter(target: nestedReq.targetStageID, gateID: nil)
                    return .switched(
                        StageSwitchSummary(
                            fromStageID: stage1,
                            toStageID: nestedReq.targetStageID,
                            reason: nestedReq.reason,
                            stashedWindowCount: 0,
                            restoredWindowCount: 0,
                            focusedWindowID: nil,
                            stashMethodUsed: nil,
                            degradationReason: nil,
                            isLayoutPaused: false
                        )
                    )
                }
            }
            reentrantHandle.withLock { $0 = nested }
            while !(await arbiter.hasPendingRequest(for: .global)) {
                await Task.yield()
            }
            await gate.enter(target: req.targetStageID, gateID: nil)
            return .switched(
                StageSwitchSummary(
                    fromStageID: nil,
                    toStageID: req.targetStageID,
                    reason: req.reason,
                    stashedWindowCount: 0,
                    restoredWindowCount: 0,
                    focusedWindowID: nil,
                    stashMethodUsed: nil,
                    degradationReason: nil,
                    isLayoutPaused: false
                )
            )
        }

        if case let .switched(summary1) = firstResult {
            #expect(summary1.toStageID == stage1)
        } else {
            Issue.record("Expected stage1 switch, got \(firstResult)")
        }

        let nestedTask = reentrantHandle.withLock { $0 }
        let nestedResult = try await nestedTask?.value
        if case let .switched(summary2)? = nestedResult {
            #expect(summary2.toStageID == stage2)
        } else {
            Issue.record("Expected re-entrant stage2 switch, got \(String(describing: nestedResult))")
        }

        let stats = await gate.snapshot()
        #expect(stats.maxConcurrent == 1)
        #expect(stats.targets == [stage1, stage2])
    }

    @Test("Pre-execution cancellation of pending queued request returns .cancelled without interrupting active switch")
    func preExecutionCancellationReturnsCancelled() async throws {
        let arbiter = StageSwitchRequestArbiter()
        let gate = ArbiterGate()
        let stageA = StageID()
        let stageB = StageID()
        let gateA = UUID()

        let activeTask = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageA)) { req in
                await gate.enter(target: req.targetStageID, gateID: gateA)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: nil,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        await gate.waitForEntryCount(1)

        let cancelledTask = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageB)) { req in
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .alreadyActive(req.targetStageID)
            }
        }

        while !(await arbiter.hasPendingRequest(for: .global)) {
            await Task.yield()
        }

        cancelledTask.cancel()
        let cancelledResult = try await cancelledTask.value
        #expect(cancelledResult == .cancelled)

        await gate.release(gateID: gateA)
        let activeResult = try await activeTask.value
        if case let .switched(summary) = activeResult {
            #expect(summary.toStageID == stageA)
        } else {
            Issue.record("Expected active task A to complete, got \(activeResult)")
        }

        let stats = await gate.snapshot()
        #expect(stats.targets == [stageA])
    }

    @Test("Bounce A->B->A and duplicate A->B->B execute cleanly without skipping or double-running")
    func bounceAndDuplicateTransitions() async throws {
        let arbiter = StageSwitchRequestArbiter()
        let gate = ArbiterGate()
        let stageA = StageID()
        let stageB = StageID()
        let gateB = UUID()

        let task1 = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageB)) { req in
                await gate.enter(target: req.targetStageID, gateID: gateB)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: stageA,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }
        await gate.waitForEntryCount(1)

        // Duplicate B while B is active, then bounce back to A before B finishes.
        let dupB = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageB)) { req in
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .alreadyActive(req.targetStageID)
            }
        }
        while !(await arbiter.hasPendingRequest(for: .global)) {
            await Task.yield()
        }
        let bounceA = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stageA)) { req in
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: stageB,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        let dupResult = try await dupB.value
        #expect(dupResult == .coalesced(supersededBy: stageA))

        await gate.release(gateID: gateB)
        _ = try await task1.value
        let bounceResult = try await bounceA.value
        if case let .switched(summary) = bounceResult {
            #expect(summary.toStageID == stageA)
        } else {
            Issue.record("Expected bounce back to stageA, got \(bounceResult)")
        }

        let stats = await gate.snapshot()
        #expect(stats.targets == [stageB, stageA])
    }

    @Test("Cancelled initial caller does not leak Task.isCancelled into subsequent queued request")
    func cancelledInitialCallerDoesNotLeakCancellationToQueuedRequest() async throws {
        let arbiter = StageSwitchRequestArbiter()
        let gate = ArbiterGate()
        let stage1 = StageID()
        let stage2 = StageID()
        let gate1 = UUID()
        let observedQueuedCancelled = OSAllocatedUnfairLock<Bool?>(initialState: nil)

        let task1 = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stage1)) { req in
                await gate.enter(target: req.targetStageID, gateID: gate1)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: nil,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        await gate.waitForEntryCount(1)

        let task2 = Task {
            try await arbiter.submit(StageSwitchRequest(targetStageID: stage2)) { req in
                let isCancelledInsideExecutor = Task.isCancelled
                observedQueuedCancelled.withLock { $0 = isCancelledInsideExecutor }
                try Task.checkCancellation()
                await gate.enter(target: req.targetStageID, gateID: nil)
                return .switched(
                    StageSwitchSummary(
                        fromStageID: stage1,
                        toStageID: req.targetStageID,
                        reason: req.reason,
                        stashedWindowCount: 0,
                        restoredWindowCount: 0,
                        focusedWindowID: nil,
                        stashMethodUsed: nil,
                        degradationReason: nil,
                        isLayoutPaused: false
                    )
                )
            }
        }

        while !(await arbiter.hasPendingRequest(for: .global)) {
            await Task.yield()
        }

        // Cancel initial caller while task1 is running and draining scope.
        task1.cancel()
        await gate.release(gateID: gate1)

        _ = try await task1.value
        let result2 = try await task2.value

        #expect(observedQueuedCancelled.withLock { $0 } == false)
        if case let .switched(summary2) = result2 {
            #expect(summary2.toStageID == stage2)
        } else {
            Issue.record("Expected queued task2 to switch cleanly, got \(result2)")
        }
    }
}
