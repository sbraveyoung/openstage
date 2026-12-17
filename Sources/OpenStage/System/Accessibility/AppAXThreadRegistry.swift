import AppKit
import Foundation
import os

/// Coordinates per-PID AX work execution on isolated `AppAXThread` instances.
public protocol AppAXThreadScheduling: Sendable {
    func schedule<T: Sendable>(for pid: pid_t, operation: @escaping @Sendable () throws -> T) async throws -> T
    func performUncancellableCleanup(for pid: pid_t, operation: @escaping @Sendable () -> Void) async
    func reapThread(for pid: pid_t)
    func reapTerminatedProcesses(runningPIDs: Set<pid_t>)
    func shutdownAll()
    func activeThreadPIDs() -> Set<pid_t>
    func cooldownRemaining(for pid: pid_t) -> TimeInterval?
}

public extension AppAXThreadScheduling {
    func cooldownRemaining(for pid: pid_t) -> TimeInterval? { nil }
}

/// Manages dedicated per-PID `AppAXThread` lifecycles, integrates unresponsive cooldown
/// gating, and reaps threads deterministically when orchestrated by `AXObserverLifecycleAuthority`.
public final class AppAXThreadRegistry: AppAXThreadScheduling, @unchecked Sendable {
    private struct State: Sendable {
        var threads: [pid_t: any AppAXThreadProtocol] = [:]
        var isShutdown = false
    }

    public let cooldown: AXUnresponsiveProcessCooldown
    private let threadFactory: @Sendable (pid_t) -> any AppAXThreadProtocol
    private let isProcessAlive: (@Sendable (pid_t) -> Bool)?
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        cooldown: AXUnresponsiveProcessCooldown = AXUnresponsiveProcessCooldown(),
        observeWorkspaceNotifications: Bool = true,
        isProcessAlive: (@Sendable (pid_t) -> Bool)? = nil,
        threadFactory: @escaping @Sendable (pid_t) -> any AppAXThreadProtocol = { AppAXThread(pid: $0) }
    ) {
        self.cooldown = cooldown
        self.threadFactory = threadFactory
        if let isProcessAlive {
            self.isProcessAlive = isProcessAlive
        } else if observeWorkspaceNotifications {
            // In live production runtime, verify process liveness before spawning a new thread
            // so in-flight queries after process termination cannot resurrect zombie AppAXThreads.
            // Termination reaping is orchestrated strictly by WindowTracker -> AXObserverLifecycleAuthority
            // (detach AXObserver on owning thread BEFORE stopping the thread) rather than a racing
            // synchronous NSWorkspace observer here.
            self.isProcessAlive = { pid in
                guard pid > 0 else { return false }
                let posixAlive = (kill(pid, 0) == 0 || errno == EPERM)
                guard posixAlive else { return false }
                return NSRunningApplication(processIdentifier: pid)?.isTerminated != true
            }
        } else {
            self.isProcessAlive = nil
        }
    }

    deinit {
        shutdownAll()
    }

    public func schedule<T: Sendable>(
        for pid: pid_t,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            throw AXClientError.cannotComplete(pid)
        }
        if let retryAfter = cooldown.cooldownRemaining(for: pid) {
            throw AXClientError.processInCooldown(pid: pid, retryAfter: retryAfter)
        }

        let thread = try obtainThread(for: pid)

        do {
            let result = try await thread.perform(operation)
            cooldown.recordSuccess(for: pid)
            return result
        } catch let error as AXClientError {
            if case .cannotComplete = error {
                cooldown.recordFailure(for: pid)
            }
            throw error
        } catch {
            throw error
        }
    }

    public func performUncancellableCleanup(
        for pid: pid_t,
        operation: @escaping @Sendable () -> Void
    ) async {
        let thread: (any AppAXThreadProtocol)? = lock.withLock { state in
            guard !state.isShutdown else { return nil }
            return state.threads[pid]
        }
        guard let thread else { return }
        await thread.performUncancellableCleanup(operation)
    }

    public func reapThread(for pid: pid_t) {
        let removed: (any AppAXThreadProtocol)? = lock.withLock { state in
            state.threads.removeValue(forKey: pid)
        }
        removed?.stop()
        cooldown.reset(pid: pid)
    }

    public func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {
        let deadThreads: [any AppAXThreadProtocol] = lock.withLock { state in
            var stopped: [any AppAXThreadProtocol] = []
            for (pid, thread) in state.threads where !runningPIDs.contains(pid) {
                stopped.append(thread)
                state.threads.removeValue(forKey: pid)
            }
            return stopped
        }
        for thread in deadThreads {
            thread.stop()
            cooldown.reset(pid: thread.pid)
        }
    }

    public func shutdownAll() {
        let allThreads: [any AppAXThreadProtocol] = lock.withLock { state in
            state.isShutdown = true
            let threads = Array(state.threads.values)
            state.threads.removeAll()
            return threads
        }
        for thread in allThreads {
            thread.stop()
        }
        cooldown.resetAll()
    }

    public func activeThreadPIDs() -> Set<pid_t> {
        lock.withLock { Set($0.threads.keys) }
    }

    public func cooldownRemaining(for pid: pid_t) -> TimeInterval? {
        cooldown.cooldownRemaining(for: pid)
    }

    private func obtainThread(for pid: pid_t) throws -> any AppAXThreadProtocol {
        let existing = lock.withLock { state -> (Bool, (any AppAXThreadProtocol)?) in
            (state.isShutdown, state.threads[pid])
        }
        if existing.0 {
            throw AXClientError.threadStopped(pid)
        }
        if let thread = existing.1, thread.isRunning {
            return thread
        }
        if let isProcessAlive, !isProcessAlive(pid) {
            throw AXClientError.processNotFound(pid)
        }

        // Create thread outside lock to avoid holding OSAllocatedUnfairLock during Thread startup wait.
        let created = threadFactory(pid)
        let outcome: (thread: any AppAXThreadProtocol, isShutdown: Bool, insertedCreated: Bool) = lock.withLock { state in
            if state.isShutdown {
                return (created, true, false)
            }
            if let current = state.threads[pid], current.isRunning {
                return (current, false, false)
            }
            state.threads[pid] = created
            return (created, false, true)
        }

        if outcome.isShutdown {
            created.stop()
            throw AXClientError.threadStopped(pid)
        }
        if !outcome.insertedCreated {
            created.stop()
        }
        return outcome.thread
    }
}
