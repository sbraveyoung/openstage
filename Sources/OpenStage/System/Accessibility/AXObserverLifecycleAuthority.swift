import Combine
import Foundation
import os

/// Manages `AXObserver` attachment, reaping for terminated PIDs, and bulk reattachment
/// after Accessibility TCC trust recovery.
public final class AXObserverLifecycleAuthority: @unchecked Sendable {
    private final class AttachGateWaiter: @unchecked Sendable {
        let id = UUID()
        var continuation: CheckedContinuation<Void, any Error>?
        var isSettled: Bool = false
    }

    private struct State: Sendable {
        var attachedPIDs: Set<pid_t> = []
        var attachingPIDs: Set<pid_t> = []
        var attachGateWaiters: [pid_t: [AttachGateWaiter]] = [:]
        var pidEpochs: [pid_t: UInt64] = [:]
        var globalEpoch: UInt64 = 0
        var continuations: [UUID: AsyncStream<AXObserverNotificationEvent>.Continuation] = [:]
    }

    private let axClient: any AXClientProviding
    private let scheduler: any AppAXThreadScheduling
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let eventSubject = PassthroughSubject<AXObserverNotificationEvent, Never>()

    public var eventsPublisher: AnyPublisher<AXObserverNotificationEvent, Never> {
        eventSubject.eraseToAnyPublisher()
    }

    public init(
        axClient: any AXClientProviding,
        scheduler: any AppAXThreadScheduling
    ) {
        self.axClient = axClient
        self.scheduler = scheduler
    }

    deinit {
        let continuations = lock.withLock { state -> [AsyncStream<AXObserverNotificationEvent>.Continuation] in
            let all = Array(state.continuations.values)
            state.continuations.removeAll()
            return all
        }
        for continuation in continuations {
            continuation.finish()
        }
    }

    public func attachedPIDs() -> Set<pid_t> {
        lock.withLock { $0.attachedPIDs }
    }

    public func subscribeEvents() -> AsyncStream<AXObserverNotificationEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { $0.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id: id)
            }
        }
    }

    /// Idempotently attaches an `AXObserver` on `pid`'s dedicated `AppAXThread`.
    public func attach(pid: pid_t) async throws {
        try Task.checkCancellation()

        // Capture epoch before waiting on the per-PID gate so any detach/reap/detachAll
        // issued before or while queued invalidates this attempt rather than letting it
        // attach after teardown.
        let initialEpoch = lock.withLock { state in
            (globalEpoch: state.globalEpoch, pidEpoch: state.pidEpochs[pid, default: 0])
        }

        try await acquireAttachGate(pid: pid)
        defer { releaseAttachGate(pid: pid) }

        try Task.checkCancellation()

        let shouldSkip = lock.withLock { state -> Bool in
            if state.attachedPIDs.contains(pid) {
                return true
            }
            if state.globalEpoch != initialEpoch.globalEpoch
                || state.pidEpochs[pid, default: 0] != initialEpoch.pidEpoch {
                return true
            }
            return false
        }
        guard !shouldSkip else { return }

        let client = self.axClient
        let handler: @Sendable (AXObserverNotificationEvent) -> Void = { [weak self] event in
            self?.broadcast(event)
        }
        try await scheduler.schedule(for: pid) {
            try client.attachObserver(pid: pid, onEvent: handler)
        }

        let isCancelled = Task.isCancelled
        let shouldCommit = lock.withLock { state -> Bool in
            let sameGlobal = state.globalEpoch == initialEpoch.globalEpoch
            let samePID = state.pidEpochs[pid, default: 0] == initialEpoch.pidEpoch
            if !isCancelled && sameGlobal && samePID {
                state.attachedPIDs.insert(pid)
                return true
            }
            return false
        }

        if !shouldCommit {
            await detachObserverSafely(pid: pid)
            if isCancelled {
                throw CancellationError()
            }
        }
    }

    /// Detaches an `AXObserver` for `pid`, ignoring benign errors if the process already exited.
    public func detach(pid: pid_t) async {
        let shouldDetach = lock.withLock { state -> Bool in
            let wasAttached = state.attachedPIDs.remove(pid) != nil
            let wasAttaching = state.attachingPIDs.contains(pid)
            state.pidEpochs[pid, default: 0] &+= 1
            return wasAttached || wasAttaching
        }
        guard shouldDetach else { return }

        await detachObserverSafely(pid: pid)
    }

    /// Detaches observers for terminated processes and reaps their dedicated `AppAXThread`s.
    public func reapTerminatedPIDs(runningPIDs: Set<pid_t>) async {
        let deadPIDs = lock.withLock { state -> [pid_t] in
            let tracked = state.attachedPIDs.union(state.attachingPIDs)
            let dead = tracked.filter { !runningPIDs.contains($0) }
            state.attachedPIDs.subtract(dead)
            for pid in dead {
                state.pidEpochs[pid, default: 0] &+= 1
            }
            return Array(dead).sorted()
        }

        for pid in deadPIDs {
            await detachObserverSafely(pid: pid)
        }
        scheduler.reapTerminatedProcesses(runningPIDs: runningPIDs)
        // Reclaim pidEpochs entries for terminated PIDs once detached and no longer attaching
        // to prevent unbounded map growth across long sessions and PID reuse.
        lock.withLock { state in
            for pid in deadPIDs where !state.attachedPIDs.contains(pid) && !state.attachingPIDs.contains(pid) {
                state.pidEpochs.removeValue(forKey: pid)
            }
        }
    }

    /// Detaches and re-attaches all tracked PIDs (e.g. after Accessibility permission hot-recovery).
    public func reattachAll() async {
        let snapshot = lock.withLock { state -> (pids: [pid_t], globalEpoch: UInt64) in
            (Array(state.attachedPIDs).sorted(), state.globalEpoch)
        }

        for pid in snapshot.pids {
            guard !Task.isCancelled else { break }
            await reattachSinglePID(pid: pid, expectedGlobalEpoch: snapshot.globalEpoch)
        }
    }

    private func reattachSinglePID(pid: pid_t, expectedGlobalEpoch: UInt64) async {
        do {
            try await acquireAttachGate(pid: pid)
        } catch {
            return
        }
        defer { releaseAttachGate(pid: pid) }

        guard !Task.isCancelled else { return }

        let pidEpoch = lock.withLock { state -> UInt64? in
            guard state.globalEpoch == expectedGlobalEpoch,
                  state.attachedPIDs.contains(pid) else {
                return nil
            }
            return state.pidEpochs[pid, default: 0]
        }
        guard let pidEpoch else { return }

        await detachObserverSafely(pid: pid)

        let isCancelledBeforeAttach = Task.isCancelled
        let invalidatedBeforeAttach = lock.withLock { state -> Bool in
            let invalidated = isCancelledBeforeAttach
                || state.globalEpoch != expectedGlobalEpoch
                || state.pidEpochs[pid, default: 0] != pidEpoch
                || !state.attachedPIDs.contains(pid)
            if invalidated {
                _ = state.attachedPIDs.remove(pid)
            }
            return invalidated
        }
        if invalidatedBeforeAttach {
            return
        }

        let client = self.axClient
        do {
            let handler: @Sendable (AXObserverNotificationEvent) -> Void = { [weak self] event in
                self?.broadcast(event)
            }
            try await scheduler.schedule(for: pid) {
                try client.attachObserver(pid: pid, onEvent: handler)
            }

            let isCancelledAfterAttach = Task.isCancelled
            let invalidatedAfterAttach = lock.withLock { state -> Bool in
                let invalidated = isCancelledAfterAttach
                    || state.globalEpoch != expectedGlobalEpoch
                    || state.pidEpochs[pid, default: 0] != pidEpoch
                    || !state.attachedPIDs.contains(pid)
                if invalidated {
                    _ = state.attachedPIDs.remove(pid)
                }
                return invalidated
            }
            if invalidatedAfterAttach {
                await detachObserverSafely(pid: pid)
            }
        } catch {
            OpenStageLog.accessibility.warning(
                "Failed to reattach AXObserver for PID \(pid): \(error.localizedDescription)"
            )
            lock.withLock { _ = $0.attachedPIDs.remove(pid) }
        }
    }

    private func acquireAttachGate(pid: pid_t) async throws {
        try Task.checkCancellation()
        let waiter = AttachGateWaiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Action {
                    case resumeSuccess
                    case resumeCancelled
                    case wait
                }
                let action = lock.withLock { state -> Action in
                    if Task.isCancelled || waiter.isSettled {
                        waiter.isSettled = true
                        return .resumeCancelled
                    }
                    if !state.attachingPIDs.contains(pid) {
                        state.attachingPIDs.insert(pid)
                        waiter.isSettled = true
                        return .resumeSuccess
                    }
                    waiter.continuation = continuation
                    state.attachGateWaiters[pid, default: []].append(waiter)
                    return .wait
                }
                switch action {
                case .resumeSuccess:
                    continuation.resume()
                case .resumeCancelled:
                    continuation.resume(throwing: CancellationError())
                case .wait:
                    break
                }
            }
        } onCancel: {
            let contToCancel = lock.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard !waiter.isSettled else { return nil }
                waiter.isSettled = true
                let cont = waiter.continuation
                waiter.continuation = nil
                if var list = state.attachGateWaiters[pid] {
                    list.removeAll { $0.id == waiter.id }
                    if list.isEmpty {
                        state.attachGateWaiters.removeValue(forKey: pid)
                    } else {
                        state.attachGateWaiters[pid] = list
                    }
                }
                return cont
            }
            contToCancel?.resume(throwing: CancellationError())
        }
    }

    private func releaseAttachGate(pid: pid_t) {
        let nextCont = lock.withLock { state -> CheckedContinuation<Void, any Error>? in
            while var list = state.attachGateWaiters[pid], !list.isEmpty {
                let waiter = list.removeFirst()
                if list.isEmpty {
                    state.attachGateWaiters.removeValue(forKey: pid)
                } else {
                    state.attachGateWaiters[pid] = list
                }
                if !waiter.isSettled {
                    waiter.isSettled = true
                    let cont = waiter.continuation
                    waiter.continuation = nil
                    return cont
                }
            }
            state.attachingPIDs.remove(pid)
            return nil
        }
        nextCont?.resume()
    }

    public func detachAll() async {
        let pids = lock.withLock { state -> [pid_t] in
            state.globalEpoch &+= 1
            let all = Array(state.attachedPIDs).sorted()
            state.attachedPIDs.removeAll()
            return all
        }
        for pid in pids {
            await detachObserverSafely(pid: pid)
        }
    }

    /// Runs `client.detachObserver(pid:)` on `pid`'s dedicated `AppAXThread` if still alive,
    /// falling back to a background utility task if the thread was already stopped or reaped.
    private func detachObserverSafely(pid: pid_t) async {
        let executedOnThread = OSAllocatedUnfairLock(initialState: false)
        let client = self.axClient
        await scheduler.performUncancellableCleanup(for: pid) {
            executedOnThread.withLock { $0 = true }
            try? client.detachObserver(pid: pid)
        }
        if !executedOnThread.withLock({ $0 }) {
            await Task.detached(priority: .utility) {
                try? client.detachObserver(pid: pid)
            }.value
        }
    }

    private func broadcast(_ event: AXObserverNotificationEvent) {
        eventSubject.send(event)
        let continuations = lock.withLock { Array($0.continuations.values) }
        for continuation in continuations {
            continuation.yield(event)
        }
    }

    private func removeContinuation(id: UUID) {
        lock.withLock { _ = $0.continuations.removeValue(forKey: id) }
    }
}
