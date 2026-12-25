import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Single animation frame batch published by `TileAnimator` and consumed by `AnimationWindowWriter`.
public struct AnimationFrameBatch: Sendable, Equatable {
    public let generation: UInt64
    public let mutations: [WindowFrameMutation]
    public let isFinalBatch: Bool
    public let enqueuedAt: ContinuousClock.Instant

    public init(
        generation: UInt64,
        mutations: [WindowFrameMutation],
        isFinalBatch: Bool = true,
        enqueuedAt: ContinuousClock.Instant = ContinuousClock.now
    ) {
        self.generation = generation
        self.mutations = mutations
        self.isFinalBatch = isFinalBatch
        self.enqueuedAt = enqueuedAt
    }
}

/// Diagnostic counters proving Red Line 5 single-slot overwrite behavior without frame queueing.
public struct AnimationMailboxMetrics: Sendable, Equatable {
    public let totalPublished: UInt64
    public let overwrittenCount: UInt64
    public let deliveredCount: UInt64
    public let hasPending: Bool
    public let isClosed: Bool

    public init(
        totalPublished: UInt64,
        overwrittenCount: UInt64,
        deliveredCount: UInt64,
        hasPending: Bool,
        isClosed: Bool
    ) {
        self.totalPublished = totalPublished
        self.overwrittenCount = overwrittenCount
        self.deliveredCount = deliveredCount
        self.hasPending = hasPending
        self.isClosed = isClosed
    }
}

/// Red Line 5 single-slot overwriting mailbox bridging `TileAnimator` (`CVDisplayLink`)
/// to `AnimationWindowWriter` with zero frame backlog.
public final class AnimationWriteMailbox: @unchecked Sendable {
    private struct State: Sendable {
        var pending: AnimationFrameBatch?
        var nextGeneration: UInt64 = 1
        var lastDeliveredGeneration: UInt64 = 0
        var isClosed: Bool = false
        var waiter: CheckedContinuation<AnimationFrameBatch?, Never>?
        var totalPublished: UInt64 = 0
        var overwrittenCount: UInt64 = 0
        var deliveredCount: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    deinit {
        close()
    }

    public var metrics: AnimationMailboxMetrics {
        lock.withLock { state in
            AnimationMailboxMetrics(
                totalPublished: state.totalPublished,
                overwrittenCount: state.overwrittenCount,
                deliveredCount: state.deliveredCount,
                hasPending: state.pending != nil,
                isClosed: state.isClosed
            )
        }
    }

    /// Highest `AnimationFrameBatch.generation` actually delivered via `takeNextBatch()` or direct waiter handoff.
    public var lastDeliveredGeneration: UInt64 {
        lock.withLock { $0.lastDeliveredGeneration }
    }

    public func pendingBatchSnapshot() -> AnimationFrameBatch? {
        lock.withLock { $0.pending }
    }

    /// Removes any pending unconsumed mutations targeting `windowIDs` while keeping sibling mutations intact.
    public func stripPendingMutations(for windowIDs: Set<WindowID>) {
        guard !windowIDs.isEmpty else { return }
        lock.withLock { state in
            guard let pending = state.pending else { return }
            let filtered = pending.mutations.filter { !windowIDs.contains($0.windowID) }
            if filtered.isEmpty {
                state.pending = nil
            } else if filtered.count != pending.mutations.count {
                state.pending = AnimationFrameBatch(
                    generation: pending.generation,
                    mutations: filtered,
                    isFinalBatch: pending.isFinalBatch,
                    enqueuedAt: pending.enqueuedAt
                )
            }
        }
    }

    /// Publishes `mutations` into the single pending slot, unconditionally overwriting any
    /// unconsumed previous batch so slow AX writes never build a backlog.
    @discardableResult
    public func publish(_ mutations: [WindowFrameMutation], isFinalBatch: Bool = true) -> UInt64? {
        let now = ContinuousClock.now

        let delivery: (generation: UInt64, batch: AnimationFrameBatch, waiter: CheckedContinuation<AnimationFrameBatch?, Never>?)? =
            lock.withLock { state in
                guard !state.isClosed else { return nil }
                let generation = state.nextGeneration
                state.nextGeneration &+= 1
                state.totalPublished &+= 1

                let batch = AnimationFrameBatch(
                    generation: generation,
                    mutations: mutations,
                    isFinalBatch: isFinalBatch,
                    enqueuedAt: now
                )

                if let waiter = state.waiter {
                    state.waiter = nil
                    state.pending = nil
                    state.deliveredCount &+= 1
                    state.lastDeliveredGeneration = generation
                    return (generation, batch, waiter)
                }

                if state.pending != nil {
                    state.overwrittenCount &+= 1
                }
                state.pending = batch
                return (generation, batch, nil)
            }

        guard let delivery else { return nil }
        delivery.waiter?.resume(returning: delivery.batch)
        return delivery.generation
    }

    /// Suspends cleanly until a pending batch is available or the mailbox is closed / task is cancelled.
    public func takeNextBatch() async -> AnimationFrameBatch? {
        if Task.isCancelled {
            return nil
        }

        // Fast path if a batch is already waiting or mailbox is closed.
        enum ImmediateResult {
            case batch(AnimationFrameBatch)
            case closed
            case wait
        }

        let immediate = lock.withLock { state -> ImmediateResult in
            if state.isClosed {
                return .closed
            }
            if let pending = state.pending {
                state.pending = nil
                state.deliveredCount &+= 1
                state.lastDeliveredGeneration = pending.generation
                return .batch(pending)
            }
            return .wait
        }

        switch immediate {
        case let .batch(batch):
            return batch
        case .closed:
            return nil
        case .wait:
            break
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum RegistrationAction {
                    case resumeImmediately(AnimationFrameBatch?)
                    case suspended
                }

                let existingWaiterToCancel: CheckedContinuation<AnimationFrameBatch?, Never>?
                let action: RegistrationAction

                (action, existingWaiterToCancel) = lock.withLock { state in
                    if state.isClosed || Task.isCancelled {
                        return (.resumeImmediately(nil), nil)
                    }
                    if let pending = state.pending {
                        state.pending = nil
                        state.deliveredCount &+= 1
                        state.lastDeliveredGeneration = pending.generation
                        return (.resumeImmediately(pending), nil)
                    }
                    let previousWaiter = state.waiter
                    state.waiter = continuation
                    return (.suspended, previousWaiter)
                }

                existingWaiterToCancel?.resume(returning: nil)
                if case let .resumeImmediately(result) = action {
                    continuation.resume(returning: result)
                }
            }
        } onCancel: { [weak self] in
            self?.cancelPendingWaiter()
        }
    }

    /// Closes the mailbox, clearing any pending batch and waking any suspended consumer with `nil`.
    public func close() {
        let waiter = lock.withLock { state -> CheckedContinuation<AnimationFrameBatch?, Never>? in
            state.isClosed = true
            state.pending = nil
            let currentWaiter = state.waiter
            state.waiter = nil
            return currentWaiter
        }
        waiter?.resume(returning: nil)
    }

    /// Re-opens a closed mailbox (useful in tests or writer restarts).
    public func reopen() {
        lock.withLock { state in
            state.isClosed = false
        }
    }

    private func cancelPendingWaiter() {
        let waiter = lock.withLock { state -> CheckedContinuation<AnimationFrameBatch?, Never>? in
            let currentWaiter = state.waiter
            state.waiter = nil
            return currentWaiter
        }
        waiter?.resume(returning: nil)
    }
}
