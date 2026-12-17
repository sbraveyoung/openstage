import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// High-level `WindowFrameApplying` facade combining per-PID `AppAXThreadScheduling`,
/// `EnhancedUILeasing` (Red Line 2), and `AXReadBudget`.
public final class WindowAccessibility: WindowFrameApplying, @unchecked Sendable {
    private let axClient: any AXClientProviding
    private let scheduler: any AppAXThreadScheduling
    private let enhancedUICoordinator: any EnhancedUILeasing
    private let readBudget: AXReadBudget
    private let pidLookup: @Sendable (WindowID) -> pid_t?
    private let windowToPIDLock = OSAllocatedUnfairLock(initialState: [WindowID: pid_t]())

    public init(
        axClient: any AXClientProviding,
        scheduler: any AppAXThreadScheduling,
        enhancedUICoordinator: any EnhancedUILeasing,
        readBudget: AXReadBudget = AXReadBudget(),
        pidLookup: @escaping @Sendable (WindowID) -> pid_t? = WindowAccessibility.liveWindowServerPIDLookup
    ) {
        self.axClient = axClient
        self.scheduler = scheduler
        self.enhancedUICoordinator = enhancedUICoordinator
        self.readBudget = readBudget
        self.pidLookup = pidLookup
    }

    public var usesLiveAXClient: Bool {
        axClient is LiveAXClient
    }

    public func registerWindows(_ snapshots: [AXWindowSnapshot]) {
        windowToPIDLock.withLock { map in
            for snapshot in snapshots {
                map[snapshot.windowID] = snapshot.pid
            }
        }
    }

    public func registerWindow(_ windowID: WindowID, pid: pid_t) {
        windowToPIDLock.withLock { $0[windowID] = pid }
    }

    public func enumerateWindows(pid: pid_t) async throws -> [AXWindowSnapshot] {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return [] }
        if let retryAfter = scheduler.cooldownRemaining(for: pid) {
            throw AXClientError.processInCooldown(pid: pid, retryAfter: retryAfter)
        }
        if case let .exhausted(retryAfter) = readBudget.tryConsume(pid: pid) {
            throw AXClientError.readBudgetExhausted(pid: pid, retryAfter: retryAfter)
        }
        let client = self.axClient
        let snapshots = try await scheduler.schedule(for: pid) {
            try client.enumerateWindows(pid: pid)
        }
        registerWindows(snapshots)
        return snapshots
    }

    public func readWindowSnapshot(windowID: WindowID, pid explicitPID: pid_t? = nil) async throws -> AXWindowSnapshot? {
        let pid = try explicitPID ?? resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if case let .exhausted(retryAfter) = readBudget.tryConsume(pid: pid) {
            throw AXClientError.readBudgetExhausted(pid: pid, retryAfter: retryAfter)
        }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        return try await scheduler.schedule(for: pid) {
            try client.readWindowSnapshot(pid: pid, windowID: windowID)
        }
    }

    public func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool = false) async throws -> AXMutationResult {
        let pid = try resolvePID(for: windowID)
        return try await applyFrame(frame, to: windowID, pid: pid, animated: animated)
    }

    public func applyFrame(
        _ frame: CGRect,
        to windowID: WindowID,
        pid: pid_t,
        animated: Bool = false
    ) async throws -> AXMutationResult {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            return AXMutationResult(
                windowID: windowID,
                pid: pid,
                requestedFrame: frame,
                appliedFrame: frame,
                succeeded: false,
                durationNanoseconds: 0,
                error: .processNotFound(pid)
            )
        }
        registerWindow(windowID, pid: pid)
        let start = ContinuousClock.now
        let client = self.axClient
        let scheduler = self.scheduler

        let appliedFrame = try await enhancedUICoordinator.withLease(for: pid, freezeCompositor: false) {
            try await scheduler.schedule(for: pid) {
                try client.setWindowFrame(frame, pid: pid, windowID: windowID)
            }
        }

        let elapsed = Self.elapsedNanoseconds(since: start)
        return AXMutationResult(
            windowID: windowID,
            pid: pid,
            requestedFrame: frame,
            appliedFrame: appliedFrame,
            succeeded: true,
            durationNanoseconds: elapsed,
            error: nil
        )
    }

    public func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        try await applyBatchFrames(mutations, freezeCompositor: true)
    }

    public func applyBatchFrames(
        _ mutations: [WindowFrameMutation],
        freezeCompositor: Bool
    ) async throws -> [AXMutationResult] {
        guard !mutations.isEmpty else { return [] }

        var resolvedPIDs: [pid_t?] = Array(repeating: nil, count: mutations.count)
        var affectedPIDs = Set<pid_t>()

        let selfPID = ProcessInfo.processInfo.processIdentifier
        for (index, mutation) in mutations.enumerated() {
            if let pid = mutation.pid ?? lookupPID(for: mutation.windowID), pid > 0, pid != selfPID {
                resolvedPIDs[index] = pid
                affectedPIDs.insert(pid)
                registerWindow(mutation.windowID, pid: pid)
            }
        }

        let groupedByPID = Dictionary(grouping: mutations.indices.compactMap { idx -> (Int, WindowFrameMutation, pid_t)? in
            guard let pid = resolvedPIDs[idx] else { return nil }
            return (idx, mutations[idx], pid)
        }, by: { $0.2 })

        let client = self.axClient
        let scheduler = self.scheduler

        let perIndexResults: [Int: AXMutationResult] = try await enhancedUICoordinator.withBatchLease(
            for: affectedPIDs,
            freezeCompositor: freezeCompositor
        ) {
            await withTaskGroup(of: [(Int, AXMutationResult)].self) { group in
                for (pid, items) in groupedByPID {
                    group.addTask {
                        var groupResults: [(Int, AXMutationResult)] = []
                        groupResults.reserveCapacity(items.count)
                        for (index, mutation, _) in items {
                            let start = ContinuousClock.now
                            do {
                                let applied = try await scheduler.schedule(for: pid) {
                                    try client.setWindowFrame(
                                        mutation.frame,
                                        pid: pid,
                                        windowID: mutation.windowID
                                    )
                                }
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: applied,
                                        succeeded: true,
                                        durationNanoseconds: elapsed,
                                        error: nil
                                    )
                                ))
                            } catch let axError as AXClientError {
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: nil,
                                        succeeded: false,
                                        durationNanoseconds: elapsed,
                                        error: axError
                                    )
                                ))
                            } catch {
                                let elapsed = Self.elapsedNanoseconds(since: start)
                                groupResults.append((
                                    index,
                                    AXMutationResult(
                                        windowID: mutation.windowID,
                                        pid: pid,
                                        requestedFrame: mutation.frame,
                                        appliedFrame: nil,
                                        succeeded: false,
                                        durationNanoseconds: elapsed,
                                        error: .axError(-1, context: error.localizedDescription)
                                    )
                                ))
                            }
                        }
                        return groupResults
                    }
                }

                var merged: [Int: AXMutationResult] = [:]
                for await batch in group {
                    for (index, result) in batch {
                        merged[index] = result
                    }
                }
                return merged
            }
        }

        return mutations.indices.map { index in
            if let result = perIndexResults[index] {
                return result
            }
            let mutation = mutations[index]
            return AXMutationResult(
                windowID: mutation.windowID,
                pid: 0,
                requestedFrame: mutation.frame,
                appliedFrame: nil,
                succeeded: false,
                durationNanoseconds: 0,
                error: .invalidWindowID(mutation.windowID)
            )
        }
    }

    public func acquireAnimationSessionLeases(
        for mutations: [WindowFrameMutation],
        excludingPIDs: Set<pid_t>
    ) async -> Set<pid_t> {
        guard !mutations.isEmpty else { return [] }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var pids = Set<pid_t>()
        for mutation in mutations {
            if let pid = mutation.pid ?? lookupPID(for: mutation.windowID),
               pid > 0,
               pid != selfPID,
               !excludingPIDs.contains(pid) {
                pids.insert(pid)
                registerWindow(mutation.windowID, pid: pid)
            }
        }
        guard !pids.isEmpty else { return [] }
        return await enhancedUICoordinator.acquireSessionLease(for: pids)
    }

    public func releaseAnimationSessionLeases(for pids: Set<pid_t>) async {
        guard !pids.isEmpty else { return }
        await enhancedUICoordinator.releaseSessionLease(for: pids)
    }

    public func raiseWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.raiseWindow(pid: pid, windowID: windowID)
        }
    }

    public func focusWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.focusWindow(pid: pid, windowID: windowID)
        }
    }

    public func unminimizeWindow(_ windowID: WindowID, pid explicitPID: pid_t? = nil) async {
        guard let pid = explicitPID ?? lookupPID(for: windowID),
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setMinimized(false, pid: pid, windowID: windowID)
        }
    }

    @discardableResult
    public func minimizeWindow(_ windowID: WindowID, pid explicitPID: pid_t? = nil) async -> Bool {
        guard let pid = explicitPID ?? lookupPID(for: windowID),
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier else { return false }
        registerWindow(windowID, pid: pid)
        let client = self.axClient
        do {
            try await scheduler.schedule(for: pid) {
                try client.setMinimized(true, pid: pid, windowID: windowID)
            }
            return true
        } catch {
            return false
        }
    }

    public func setApplicationHidden(_ hidden: Bool, pid: pid_t) async {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setApplicationHidden(hidden, pid: pid)
        }
    }

    public func setApplicationFrontmost(pid: pid_t) async {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try? await scheduler.schedule(for: pid) {
            try client.setApplicationFrontmost(pid: pid)
        }
    }

    public func closeWindow(_ windowID: WindowID) async throws {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let client = self.axClient
        try await scheduler.schedule(for: pid) {
            try client.closeWindow(pid: pid, windowID: windowID)
        }
    }

    /// Toggles the native macOS `AXFullScreen` attribute for `windowID` and returns the new target state.
    public func toggleWindowFullscreen(_ windowID: WindowID) async throws -> Bool {
        let pid = try resolvePID(for: windowID)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        let client = self.axClient
        return try await scheduler.schedule(for: pid) {
            let isCurrentlyFullscreen = (try? client.readWindowSnapshot(pid: pid, windowID: windowID))?.isFullscreen ?? false
            let target = !isCurrentlyFullscreen
            try client.setWindowFullscreen(target, pid: pid, windowID: windowID)
            return target
        }
    }

    private func lookupPID(for windowID: WindowID) -> pid_t? {
        if let cached = windowToPIDLock.withLock({ $0[windowID] }) {
            return cached
        }
        if let lookedUp = pidLookup(windowID) {
            registerWindow(windowID, pid: lookedUp)
            return lookedUp
        }
        return nil
    }

    private func resolvePID(for windowID: WindowID) throws -> pid_t {
        guard let pid = lookupPID(for: windowID) else {
            throw AXClientError.invalidWindowID(windowID)
        }
        return pid
    }

    private static func elapsedNanoseconds(since start: ContinuousClock.Instant) -> UInt64 {
        let duration = start.duration(to: ContinuousClock.now)
        let seconds = UInt64(max(0, duration.components.seconds))
        let attoseconds = UInt64(max(0, duration.components.attoseconds))
        return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    }

    public static func liveWindowServerPIDLookup(_ windowID: WindowID) -> pid_t? {
        if let pid = matchPID(
            in: CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID.rawValue)) as? [[String: Any]],
            windowID: windowID
        ) {
            return pid
        }
        return matchPID(
            in: CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
            windowID: windowID
        )
    }

    private static func matchPID(in list: [[String: Any]]?, windowID: WindowID) -> pid_t? {
        guard let list else { return nil }
        for info in list {
            if let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               num == windowID.rawValue,
               let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber {
                return pid_t(pidNum.int32Value)
            }
        }
        return nil
    }
}
