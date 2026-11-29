import Foundation
import os

/// Decision returned by `AXReadBudget.tryConsume(pid:cost:)`.
public enum AXReadBudgetDecision: Sendable, Equatable {
    case allowed(remainingForPID: Int, remainingGlobal: Int)
    case exhausted(retryAfter: TimeInterval)
}

/// Enforces per-PID and global AX read quotas within sliding/fixed budget ticks so
/// chatty applications cannot flood AX IPC.
public final class AXReadBudget: @unchecked Sendable {
    private struct State: Sendable {
        var windowStart: Date
        var globalReads: Int = 0
        var readsByPID: [pid_t: Int] = [:]
    }

    public let tickDuration: TimeInterval
    public let maxReadsPerPIDPerTick: Int
    public let maxGlobalReadsPerTick: Int

    private let now: @Sendable () -> Date
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        tickDuration: TimeInterval = 0.1,
        maxReadsPerPIDPerTick: Int = 32,
        maxGlobalReadsPerTick: Int = 128,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tickDuration = max(0.001, tickDuration)
        self.maxReadsPerPIDPerTick = max(1, maxReadsPerPIDPerTick)
        self.maxGlobalReadsPerTick = max(1, maxGlobalReadsPerTick)
        self.now = now
        self.lock = OSAllocatedUnfairLock(initialState: State(windowStart: now()))
    }

    public func tryConsume(pid: pid_t, cost: Int = 1) -> AXReadBudgetDecision {
        let clampedCost = max(1, cost)
        let currentDate = now()

        return lock.withLock { state in
            rollTickIfNeeded(&state, at: currentDate)

            let currentPIDReads = state.readsByPID[pid, default: 0]
            let nextPIDReads = currentPIDReads + clampedCost
            let nextGlobalReads = state.globalReads + clampedCost

            if nextPIDReads > maxReadsPerPIDPerTick || nextGlobalReads > maxGlobalReadsPerTick {
                let elapsed = max(0, currentDate.timeIntervalSince(state.windowStart))
                let retryAfter = max(0.001, tickDuration - elapsed)
                return .exhausted(retryAfter: retryAfter)
            }

            state.readsByPID[pid] = nextPIDReads
            state.globalReads = nextGlobalReads

            return .allowed(
                remainingForPID: max(0, maxReadsPerPIDPerTick - nextPIDReads),
                remainingGlobal: max(0, maxGlobalReadsPerTick - nextGlobalReads)
            )
        }
    }

    public func remaining(for pid: pid_t) -> Int {
        let currentDate = now()
        return lock.withLock { state in
            rollTickIfNeeded(&state, at: currentDate)
            let pidRemaining = max(0, maxReadsPerPIDPerTick - state.readsByPID[pid, default: 0])
            let globalRemaining = max(0, maxGlobalReadsPerTick - state.globalReads)
            return min(pidRemaining, globalRemaining)
        }
    }

    public func remainingGlobal() -> Int {
        let currentDate = now()
        return lock.withLock { state in
            rollTickIfNeeded(&state, at: currentDate)
            return max(0, maxGlobalReadsPerTick - state.globalReads)
        }
    }

    public func resetTick() {
        let currentDate = now()
        lock.withLock { state in
            state.windowStart = currentDate
            state.globalReads = 0
            state.readsByPID.removeAll(keepingCapacity: true)
        }
    }

    private func rollTickIfNeeded(_ state: inout State, at currentDate: Date) {
        if currentDate.timeIntervalSince(state.windowStart) >= tickDuration {
            state.windowStart = currentDate
            state.globalReads = 0
            state.readsByPID.removeAll(keepingCapacity: true)
        }
    }
}
