import Foundation
import os

/// Opaque token returned by `CompositorUpdateFreezing.disableUpdates()`.
public struct CompositorFreezeToken: Sendable, Hashable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

/// Decoupled hook for batch compositor freezing (`CGSDisableUpdate` / `CGSReenableUpdate`),
/// allowing `AppContainer` to wire `SkyLightBridge` without coupling `System/Accessibility`
/// to `System/SkyLight`.
public protocol CompositorUpdateFreezing: Sendable {
    func disableUpdates() -> CompositorFreezeToken?
    func reenableUpdates(_ token: CompositorFreezeToken)
}

/// Default no-op freezer used when SkyLight compositor freezing is unavailable or in unit tests.
public struct NoOpCompositorUpdateFreezer: CompositorUpdateFreezing, Sendable {
    public init() {}

    public func disableUpdates() -> CompositorFreezeToken? {
        nil
    }

    public func reenableUpdates(_ token: CompositorFreezeToken) {}
}

/// PID-scoped lease protocol enforcing Red Line 2: disable `AXEnhancedUserInterface`
/// before window frame mutations and guarantee paired restoration.
public protocol EnhancedUILeasing: Sendable {
    func withLease<T: Sendable>(
        for pid: pid_t,
        freezeCompositor: Bool,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T

    func withBatchLease<T: Sendable>(
        for pids: Set<pid_t>,
        freezeCompositor: Bool,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T

    func acquireSessionLease(for pids: Set<pid_t>) async -> Set<pid_t>
    func releaseSessionLease(for pids: Set<pid_t>) async
}

public extension EnhancedUILeasing {
    func acquireSessionLease(for pids: Set<pid_t>) async -> Set<pid_t> { [] }
    func releaseSessionLease(for pids: Set<pid_t>) async {}
}

/// Coordinates ref-counted, PID-scoped `AXEnhancedUserInterface` leases and optional
/// compositor update freezing with guaranteed paired cleanup on errors and task cancellation.
public final class EnhancedUITransactionCoordinator: EnhancedUILeasing, @unchecked Sendable {
    private struct PIDLeaseState: Sendable {
        var activeDepth: Int = 0
        var didDisableEnhancedUI: Bool = false
        var isTransitioning: Bool = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private struct FreezeState: Sendable {
        var depth: Int = 0
        var activeToken: CompositorFreezeToken?
        var isTransitioning: Bool = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let axClient: any AXClientProviding
    private let scheduler: any AppAXThreadScheduling
    private let compositorFreezer: any CompositorUpdateFreezing

    private let pidLock = OSAllocatedUnfairLock(initialState: [pid_t: PIDLeaseState]())
    private let freezeLock = OSAllocatedUnfairLock(initialState: FreezeState())

    public init(
        axClient: any AXClientProviding,
        scheduler: any AppAXThreadScheduling,
        compositorFreezer: any CompositorUpdateFreezing = NoOpCompositorUpdateFreezer()
    ) {
        self.axClient = axClient
        self.scheduler = scheduler
        self.compositorFreezer = compositorFreezer
    }

    public func withLease<T: Sendable>(
        for pid: pid_t,
        freezeCompositor: Bool = false,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()

        // Acquire PID AXEnhancedUserInterface lease BEFORE freezing the global WindowServer
        // compositor so cross-process AX IPC normally never runs inside a CGSDisableUpdate window.
        // Exception: bounded non-`.privateSpace` switch pre-restore (`restorePreParkedIncomingWindowsBatch`)
        // calls this with `freezeCompositor: false` inside the outer 0.35s unified freeze (65ms wait cap).
        try await acquirePIDLease(pid: pid)

        if freezeCompositor {
            await acquireCompositorFreeze()
        }

        do {
            let result = try await operation()
            if freezeCompositor {
                await releaseCompositorFreeze()
            }
            await releasePIDLease(pid: pid)
            return result
        } catch {
            if freezeCompositor {
                await releaseCompositorFreeze()
            }
            await releasePIDLease(pid: pid)
            throw error
        }
    }

    public func withBatchLease<T: Sendable>(
        for pids: Set<pid_t>,
        freezeCompositor: Bool = true,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()

        let orderedPIDs = pids.sorted()
        var acquiredPIDs: [pid_t] = []
        do {
            for pid in orderedPIDs {
                try await acquirePIDLease(pid: pid)
                acquiredPIDs.append(pid)
            }
        } catch {
            for pid in acquiredPIDs.reversed() {
                await releasePIDLease(pid: pid)
            }
            throw error
        }

        // Only freeze compositor after all per-PID AXEnhancedUserInterface leases are held,
        // and always thaw compositor before releasing PID leases.
        if freezeCompositor {
            await acquireCompositorFreeze()
        }

        do {
            let result = try await operation()
            if freezeCompositor {
                await releaseCompositorFreeze()
            }
            for pid in acquiredPIDs.reversed() {
                await releasePIDLease(pid: pid)
            }
            return result
        } catch {
            if freezeCompositor {
                await releaseCompositorFreeze()
            }
            for pid in acquiredPIDs.reversed() {
                await releasePIDLease(pid: pid)
            }
            throw error
        }
    }

    public func acquireSessionLease(for pids: Set<pid_t>) async -> Set<pid_t> {
        guard !pids.isEmpty else { return [] }
        var acquired = Set<pid_t>()
        for pid in pids.sorted() {
            guard !Task.isCancelled else { break }
            if (try? await acquirePIDLease(pid: pid)) != nil {
                acquired.insert(pid)
            }
        }
        return acquired
    }

    public func releaseSessionLease(for pids: Set<pid_t>) async {
        guard !pids.isEmpty else { return }
        for pid in pids.sorted().reversed() {
            await releasePIDLease(pid: pid)
        }
    }

    /// Returns the active lease nesting depth for `pid` (useful for diagnostics and testing).
    public func activeLeaseDepth(for pid: pid_t) -> Int {
        pidLock.withLock { $0[pid]?.activeDepth ?? 0 }
    }

    private func acquirePIDGate(pid: pid_t) async {
        await withCheckedContinuation { continuation in
            let enteredImmediately = pidLock.withLock { map -> Bool in
                var entry = map[pid] ?? PIDLeaseState()
                if !entry.isTransitioning {
                    entry.isTransitioning = true
                    map[pid] = entry
                    return true
                }
                entry.waiters.append(continuation)
                map[pid] = entry
                return false
            }
            if enteredImmediately {
                continuation.resume()
            }
        }
    }

    private func releasePIDGate(pid: pid_t) {
        let nextWaiter: CheckedContinuation<Void, Never>? = pidLock.withLock { map in
            guard var entry = map[pid] else { return nil }
            if !entry.waiters.isEmpty {
                let waiter = entry.waiters.removeFirst()
                map[pid] = entry
                return waiter
            }
            entry.isTransitioning = false
            if entry.activeDepth == 0 && !entry.didDisableEnhancedUI {
                map.removeValue(forKey: pid)
            } else {
                map[pid] = entry
            }
            return nil
        }
        nextWaiter?.resume()
    }

    private func acquirePIDLease(pid: pid_t) async throws {
        await acquirePIDGate(pid: pid)
        var gateReleased = false
        defer {
            if !gateReleased {
                releasePIDGate(pid: pid)
            }
        }

        try Task.checkCancellation()

        let currentDepth = pidLock.withLock { $0[pid]?.activeDepth ?? 0 }
        if currentDepth > 0 {
            pidLock.withLock { map in
                map[pid]?.activeDepth = currentDepth + 1
            }
            releasePIDGate(pid: pid)
            gateReleased = true
            return
        }

        let client = self.axClient
        let didDisable: Bool
        do {
            didDisable = try await scheduler.schedule(for: pid) {
                let wasEnabled: Bool
                do {
                    wasEnabled = try client.isEnhancedUserInterfaceEnabled(pid: pid)
                } catch AXClientError.attributeUnsupported {
                    return false
                }
                guard wasEnabled else { return false }
                do {
                    try client.setEnhancedUserInterfaceEnabled(false, pid: pid)
                    return true
                } catch AXClientError.attributeUnsupported {
                    return false
                }
            }
        } catch {
            throw error
        }

        pidLock.withLock { map in
            var entry = map[pid] ?? PIDLeaseState()
            entry.activeDepth = 1
            entry.didDisableEnhancedUI = didDisable
            map[pid] = entry
        }
        releasePIDGate(pid: pid)
        gateReleased = true
    }

    private func releasePIDLease(pid: pid_t) async {
        await acquirePIDGate(pid: pid)

        let shouldRestore = pidLock.withLock { map -> Bool in
            guard var entry = map[pid], entry.activeDepth > 0 else {
                return false
            }
            entry.activeDepth -= 1
            if entry.activeDepth == 0 {
                let restore = entry.didDisableEnhancedUI
                entry.didDisableEnhancedUI = false
                map[pid] = entry
                return restore
            }
            map[pid] = entry
            return false
        }

        if shouldRestore {
            let client = self.axClient
            await scheduler.performUncancellableCleanup(for: pid) {
                do {
                    try client.setEnhancedUserInterfaceEnabled(true, pid: pid)
                } catch {
                    OpenStageLog.accessibility.debug(
                        "Unable to restore AXEnhancedUserInterface for PID \(pid): \(error.localizedDescription)"
                    )
                }
            }
        }

        releasePIDGate(pid: pid)
    }

    private func acquireFreezeGate() async {
        await withCheckedContinuation { continuation in
            let enteredImmediately = freezeLock.withLock { state -> Bool in
                if !state.isTransitioning {
                    state.isTransitioning = true
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if enteredImmediately {
                continuation.resume()
            }
        }
    }

    private func releaseFreezeGate() {
        let nextWaiter: CheckedContinuation<Void, Never>? = freezeLock.withLock { state in
            if !state.waiters.isEmpty {
                return state.waiters.removeFirst()
            }
            state.isTransitioning = false
            return nil
        }
        nextWaiter?.resume()
    }

    private func acquireCompositorFreeze() async {
        await acquireFreezeGate()
        defer { releaseFreezeGate() }

        let shouldDisable = freezeLock.withLock { state -> Bool in
            state.depth += 1
            return state.depth == 1
        }
        guard shouldDisable else { return }

        let token = compositorFreezer.disableUpdates()
        freezeLock.withLock { state in
            state.activeToken = token
        }
    }

    private func releaseCompositorFreeze() async {
        await acquireFreezeGate()
        defer { releaseFreezeGate() }

        let tokenToReenable = freezeLock.withLock { state -> CompositorFreezeToken? in
            guard state.depth > 0 else { return nil }
            state.depth -= 1
            if state.depth == 0 {
                let token = state.activeToken
                state.activeToken = nil
                return token
            }
            return nil
        }
        if let tokenToReenable {
            compositorFreezer.reenableUpdates(tokenToReenable)
        }
    }
}
