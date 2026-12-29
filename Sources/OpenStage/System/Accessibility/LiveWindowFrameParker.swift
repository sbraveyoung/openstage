import CoreGraphics
import Foundation
import OpenStagePersistence
import os

/// Concrete `WindowFrameParking` implementation used by `WindowSpaceStash` `.alphaOffscreenHide`
/// degradation so alpha-hidden windows are parked at the bottom-right corner of a valid active
/// display (`(display.maxX - 2, display.maxY - 2)`) rather than intercepting clicks in place.
public final class LiveWindowFrameParker: WindowFrameParking, @unchecked Sendable {
    private let axClient: any AXClientProviding
    private let axThreadRegistry: (any AppAXThreadScheduling)?
    private let fallbackAXQueue = DispatchQueue(label: "com.openstage.frameparker.ax.fallback", qos: .userInitiated)
    private let pidLookup: @Sendable (WindowID) -> pid_t?
    private let frameLookup: @Sendable (WindowID) -> CGRect?
    private let hasCustomFrameLookup: Bool
    private struct State: Sendable {
        var synchronousRestore: Bool = false
        var actionEpochByWindowID: [WindowID: UInt64] = [:]
        var parkedOrRolledBackWindowIDs: Set<WindowID> = []
    }

    private let desktopBoundsProvider: (@Sendable () -> CGRect)?
    private let displaysProvider: (@Sendable () -> [CGRect])?
    private let enhancedUILock = OSAllocatedUnfairLock<(any EnhancedUILeasing)?>(initialState: nil)
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        axClient: any AXClientProviding,
        axThreadRegistry: (any AppAXThreadScheduling)? = nil,
        pidLookup: @escaping @Sendable (WindowID) -> pid_t? = WindowAccessibility.liveWindowServerPIDLookup,
        frameLookup: (@Sendable (WindowID) -> CGRect?)? = nil,
        desktopBoundsProvider: (@Sendable () -> CGRect)? = nil,
        displaysProvider: (@Sendable () -> [CGRect])? = nil,
        enhancedUICoordinator: (any EnhancedUILeasing)? = nil
    ) {
        self.axClient = axClient
        self.axThreadRegistry = axThreadRegistry
        self.pidLookup = pidLookup
        self.hasCustomFrameLookup = (frameLookup != nil)
        self.frameLookup = frameLookup ?? LiveWindowFrameParker.liveWindowServerFrameLookup
        self.desktopBoundsProvider = desktopBoundsProvider
        self.displaysProvider = displaysProvider
        if let enhancedUICoordinator {
            self.enhancedUILock.withLock { $0 = enhancedUICoordinator }
        }
    }

    public func setEnhancedUICoordinator(_ coordinator: (any EnhancedUILeasing)?) {
        enhancedUILock.withLock { $0 = coordinator }
    }

    /// Expected off-screen corner frame `parkOffscreen*` would target for `sourceRect` (nil when no safe display).
    public func expectedParkedFrame(for sourceRect: CGRect, avoidAdjacentDisplaySpill: Bool = true) -> CGRect? {
        Self.selectSafeParkDisplayAndFrame(
            from: resolvedValidDisplays(from: nil),
            for: sourceRect,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        )?.frame
    }

    internal var usesLiveWindowServerLookup: Bool {
        !hasCustomFrameLookup && (axClient is LiveAXClient)
    }

    public func isWindowAlreadyCornerParkedInWindowServer(
        _ windowID: WindowID,
        in displays: [CGRect]? = nil
    ) -> Bool {
        guard hasCustomFrameLookup || (axClient is LiveAXClient),
              let liveFrame = frameLookup(windowID),
              !liveFrame.isNull,
              liveFrame.width > 0,
              liveFrame.height > 0 else {
            return false
        }
        return Self.isFrameCornerParked(liveFrame, in: resolvedValidDisplays(from: displays))
    }

    internal func isWindowAlreadyCornerParked(
        _ windowID: WindowID,
        preFetchedFrame: CGRect?,
        in displays: [CGRect]? = nil
    ) -> Bool {
        guard hasCustomFrameLookup || (axClient is LiveAXClient) else {
            return false
        }
        let resolvedFrame = preFetchedFrame ?? frameLookup(windowID)
        guard let liveFrame = resolvedFrame,
              !liveFrame.isNull,
              liveFrame.width > 0,
              liveFrame.height > 0 else {
            return false
        }
        return Self.isFrameCornerParked(liveFrame, in: resolvedValidDisplays(from: displays))
    }

    private func applyRestoreTarget(
        _ targetRect: CGRect,
        pid: pid_t,
        windowID: WindowID
    ) throws -> CGRect {
        if axClient is LiveAXClient,
           let liveFrame = frameLookup(windowID),
           !liveFrame.isNull,
           abs(liveFrame.width - targetRect.width) <= 1.0,
           abs(liveFrame.height - targetRect.height) <= 1.0 {
            let applied = try axClient.setWindowPositionFast(
                targetRect.origin,
                fallbackFrame: targetRect,
                pid: pid,
                windowID: windowID,
                acceptAppliedFrame: { applied in
                    abs(applied.origin.x - targetRect.origin.x) <= 2.0
                        && abs(applied.origin.y - targetRect.origin.y) <= 2.0
                        && abs(applied.width - targetRect.width) <= 1.0
                        && abs(applied.height - targetRect.height) <= 1.0
                }
            )
            if abs(applied.width - targetRect.width) > 1.0
                || abs(applied.height - targetRect.height) > 1.0 {
                return try axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
            }
            return applied
        }
        return try axClient.setWindowFrame(targetRect, pid: pid, windowID: windowID)
    }

    public func readFrame(of windowID: WindowID) -> PersistedRect? {
        if let cgFrame = frameLookup(windowID), !cgFrame.isNull, cgFrame.width > 0, cgFrame.height > 0 {
            return PersistedRect(cgFrame)
        }
        // Red Line 1: never run synchronous LiveAXClient IPC on the main thread.
        guard !(Thread.isMainThread && (axThreadRegistry != nil || axClient is LiveAXClient)) else {
            return nil
        }
        guard axClient.isProcessTrusted(),
              let pid = pidLookup(windowID),
              pid > 0,
              let snapshot = try? axClient.readWindowSnapshot(pid: pid, windowID: windowID),
              !snapshot.frame.isNull,
              snapshot.frame.width > 0,
              snapshot.frame.height > 0 else {
            return nil
        }
        return PersistedRect(snapshot.frame)
    }

    public func parkOffscreen(
        windowID: WindowID,
        originalFrame: PersistedRect?
    ) -> Bool {
        parkOffscreen(
            windowID: windowID,
            originalFrame: originalFrame,
            avoidAdjacentDisplaySpill: true
        )
    }

    public func parkOffscreen(
        windowID: WindowID,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool
    ) -> Bool {
        guard let pid = pidLookup(windowID), pid > 0 else {
            return false
        }
        return parkOffscreen(
            windowID: windowID,
            pid: pid,
            originalFrame: originalFrame,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        )
    }

    public func parkOffscreen(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool = true,
        onRejectedByClamp: (@Sendable (WindowID, pid_t) -> Void)? = nil
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let validDisplays = resolvedValidDisplays(from: nil)
        if isWindowAlreadyCornerParkedInWindowServer(windowID, in: validDisplays) {
            lock.withLock { state in
                state.actionEpochByWindowID[windowID] = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.parkedOrRolledBackWindowIDs.insert(windowID)
            }
            return true
        }
        let sourceRect = originalFrame?.cgRect ?? readFrame(of: windowID)?.cgRect
        guard let sourceRect, !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else {
            return false
        }
        guard let parked = Self.selectSafeParkDisplayAndFrame(
            from: validDisplays,
            for: sourceRect,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        ) else {
            return false
        }
        let parkedFrame = parked.frame
        let expectedEpoch = lock.withLock { state -> UInt64 in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            state.parkedOrRolledBackWindowIDs.insert(windowID)
            return next
        }
        if shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard let self,
                      self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                guard let applied = try? axClient.setWindowPositionFast(
                    parkedFrame.origin,
                    fallbackFrame: parkedFrame,
                    pid: pid,
                    windowID: windowID,
                    acceptAppliedFrame: { applied in
                        applied.width > 0 && applied.height > 0 && Self.isFrameCornerParked(applied, in: validDisplays)
                    }
                ) else {
                    let stillCurrent = self.lock.withLock { state -> Bool in
                        guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        return true
                    }
                    if stillCurrent {
                        onRejectedByClamp?(windowID, pid)
                    }
                    return
                }
                if applied.width <= 0 || applied.height <= 0 {
                    // Hidden/background processes (e.g. Qt/WeChat during unhide transition) can return
                    // `(0,0,0,0)` from AX read-back; treat this as unreadable rather than an onscreen clamp
                    // so we never write `sourceRect` back or fire `onRejectedByClamp` -> `app.hide()`.
                    self.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        }
                    }
                    return
                }
                if !self.isFrameCornerParked(applied, in: validDisplays) {
                    let stillCurrent = self.lock.withLock { state -> Bool in
                        guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                        return true
                    }
                    guard stillCurrent else {
                        return
                    }
                    _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                    OpenStageLog.stage.info(
                        "Rolled back clamped offscreen park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                    )
                    onRejectedByClamp?(windowID, pid)
                }
            }
            return true
        }
        do {
            let applied = try axClient.setWindowPositionFast(
                parkedFrame.origin,
                fallbackFrame: parkedFrame,
                pid: pid,
                windowID: windowID,
                acceptAppliedFrame: { applied in
                    applied.width > 0 && applied.height > 0 && Self.isFrameCornerParked(applied, in: validDisplays)
                }
            )
            if applied.width <= 0 || applied.height <= 0 {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                return false
            }
            if !isFrameCornerParked(applied, in: validDisplays) {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                OpenStageLog.stage.info(
                    "Rolled back clamped offscreen park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                )
                onRejectedByClamp?(windowID, pid)
                return false
            }
            return true
        } catch {
            let stillCurrent = lock.withLock { state -> Bool in
                guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                return true
            }
            if stillCurrent {
                onRejectedByClamp?(windowID, pid)
            }
            return false
        }
    }

    /// Awaits off-screen corner parking directly on the per-PID AX thread so callers can enforce
    /// strict ordering (e.g., incoming restore/raise before outgoing park) without racing detached writes.
    @discardableResult
    public func parkOffscreenAsync(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool = true,
        onRejectedByClamp: (@Sendable (WindowID, pid_t) -> Void)? = nil
    ) async -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let validDisplays = resolvedValidDisplays(from: nil)
        if isWindowAlreadyCornerParkedInWindowServer(windowID, in: validDisplays) {
            lock.withLock { state in
                state.actionEpochByWindowID[windowID] = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.parkedOrRolledBackWindowIDs.insert(windowID)
            }
            return true
        }
        let sourceRect = originalFrame?.cgRect ?? readFrame(of: windowID)?.cgRect
        guard let sourceRect, !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else {
            return false
        }
        guard let parked = Self.selectSafeParkDisplayAndFrame(
            from: validDisplays,
            for: sourceRect,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        ) else {
            return false
        }
        let parkedFrame = parked.frame
        let expectedEpoch = lock.withLock { state -> UInt64 in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            state.parkedOrRolledBackWindowIDs.insert(windowID)
            return next
        }
        let performPark: @Sendable () -> Bool = { [weak self, axClient] in
            guard let self,
                  self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                return false
            }
            guard let applied = try? axClient.setWindowPositionFast(
                parkedFrame.origin,
                fallbackFrame: parkedFrame,
                pid: pid,
                windowID: windowID,
                acceptAppliedFrame: { applied in
                    applied.width > 0 && applied.height > 0 && Self.isFrameCornerParked(applied, in: validDisplays)
                }
            ) else {
                let stillCurrent = self.lock.withLock { state -> Bool in
                    guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                    _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    return true
                }
                if stillCurrent {
                    onRejectedByClamp?(windowID, pid)
                }
                return false
            }
            if applied.width <= 0 || applied.height <= 0 {
                self.lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                return false
            }
            if !self.isFrameCornerParked(applied, in: validDisplays) {
                let stillCurrent = self.lock.withLock { state -> Bool in
                    guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                    _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    return true
                }
                guard stillCurrent else { return false }
                _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                OpenStageLog.stage.info(
                    "Rolled back clamped offscreen park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                )
                onRejectedByClamp?(windowID, pid)
                return false
            }
            return true
        }
        if let registry = axThreadRegistry {
            return (try? await registry.schedule(for: pid) { performPark() }) ?? false
        }
        if axClient is LiveAXClient {
            return await withCheckedContinuation { cont in
                fallbackAXQueue.async {
                    cont.resume(returning: performPark())
                }
            }
        }
        return performPark()
    }

    @discardableResult
    public func restoreFrameAsync(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect
    ) async -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let targetRect = originalFrame.cgRect
        let (expectedEpoch, wasTracked) = lock.withLock { state -> (UInt64, Bool) in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            let removed = state.parkedOrRolledBackWindowIDs.remove(windowID) != nil
            return (next, removed)
        }
        let performRestore: @Sendable () -> Bool = { [weak self] in
            guard let self,
                  self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                return false
            }
            do {
                _ = try self.applyRestoreTarget(targetRect, pid: pid, windowID: windowID)
                return true
            } catch {
                if wasTracked {
                    self.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.parkedOrRolledBackWindowIDs.insert(windowID)
                        }
                    }
                }
                return false
            }
        }
        if let registry = axThreadRegistry {
            return (try? await registry.schedule(for: pid) { performRestore() }) ?? false
        }
        if axClient is LiveAXClient {
            return await withCheckedContinuation { cont in
                fallbackAXQueue.async {
                    cont.resume(returning: performRestore())
                }
            }
        }
        return performRestore()
    }

    public enum PreHideParkOutcome: Sendable, Equatable {
        case parked
        case rejectedByClamp
        case timedOut
        case skipped
    }

    /// Pre-parks a window at an unshared outer display corner strictly before `NSRunningApplication.hide()`
    /// so OS-level `LaunchServices` wakeups cannot flash the window across the center of the screen.
    /// Uses a bounded `axThreadRegistry` wait (Red Line 1 compliant: never runs live AX IPC on main thread).
    @discardableResult
    public func parkOffscreenBeforeHide(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool = true,
        timeout: DispatchTimeInterval = .milliseconds(60),
        onRejectedByClamp: (@Sendable (WindowID, pid_t) -> Void)? = nil
    ) -> Bool {
        parkOffscreenBeforeHideOutcome(
            windowID: windowID,
            pid: pid,
            originalFrame: originalFrame,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill,
            timeout: timeout,
            onRejectedByClamp: onRejectedByClamp
        ) == .parked
    }

    @discardableResult
    public func parkOffscreenBeforeHideOutcome(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect?,
        avoidAdjacentDisplaySpill: Bool = true,
        timeout: DispatchTimeInterval = .milliseconds(60),
        onRejectedByClamp: (@Sendable (WindowID, pid_t) -> Void)? = nil
    ) -> PreHideParkOutcome {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return .skipped
        }
        let validDisplays = resolvedValidDisplays(from: nil)
        if isWindowAlreadyCornerParkedInWindowServer(windowID, in: validDisplays) {
            lock.withLock { state in
                state.actionEpochByWindowID[windowID] = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.parkedOrRolledBackWindowIDs.insert(windowID)
            }
            return .parked
        }
        let sourceRect: CGRect?
        if let provided = originalFrame?.cgRect,
           !provided.isNull, provided.width > 0, provided.height > 0,
           !Self.isFrameCornerParked(provided, in: validDisplays) {
            sourceRect = provided
        } else {
            sourceRect = readFrame(of: windowID)?.cgRect
        }
        guard let sourceRect, !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else {
            return .skipped
        }
        guard let parked = Self.selectSafeParkDisplayAndFrame(
            from: validDisplays,
            for: sourceRect,
            avoidAdjacentDisplaySpill: avoidAdjacentDisplaySpill
        ) else {
            return .skipped
        }
        let parkedFrame = parked.frame
        let expectedEpoch = lock.withLock { state -> UInt64 in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            state.parkedOrRolledBackWindowIDs.insert(windowID)
            return next
        }
        let performPark: @Sendable () -> PreHideParkOutcome = { [weak self, axClient] in
            guard let self,
                  self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                return .skipped
            }
            guard let applied = try? axClient.setWindowPositionFast(
                parkedFrame.origin,
                fallbackFrame: parkedFrame,
                pid: pid,
                windowID: windowID,
                acceptAppliedFrame: { applied in
                    applied.width > 0 && applied.height > 0 && Self.isFrameCornerParked(applied, in: validDisplays)
                }
            ) else {
                let stillCurrent = self.lock.withLock { state -> Bool in
                    guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                    _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    return true
                }
                if stillCurrent {
                    onRejectedByClamp?(windowID, pid)
                }
                return .rejectedByClamp
            }
            if applied.width <= 0 || applied.height <= 0 {
                self.lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    }
                }
                return .skipped
            }
            if !self.isFrameCornerParked(applied, in: validDisplays) {
                let stillCurrent = self.lock.withLock { state -> Bool in
                    guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return false }
                    _ = state.parkedOrRolledBackWindowIDs.remove(windowID)
                    return true
                }
                guard stillCurrent else { return .skipped }
                _ = try? axClient.setWindowFrame(sourceRect, pid: pid, windowID: windowID)
                OpenStageLog.stage.info(
                    "Rolled back clamped pre-hide park for window \(windowID.rawValue) (pid \(pid)): applied=(\(Int(applied.origin.x)),\(Int(applied.origin.y))) -> source=(\(Int(sourceRect.origin.x)),\(Int(sourceRect.origin.y)))."
                )
                onRejectedByClamp?(windowID, pid)
                return .rejectedByClamp
            }
            return .parked
        }
        if let registry = axThreadRegistry {
            let semaphore = DispatchSemaphore(value: 0)
            let resultBox = OSAllocatedUnfairLock<PreHideParkOutcome>(initialState: .timedOut)
            Task.detached(priority: .userInitiated) {
                let outcome = (try? await registry.schedule(for: pid) { performPark() }) ?? .skipped
                resultBox.withLock { $0 = outcome }
                semaphore.signal()
            }
            let waited = semaphore.wait(timeout: .now() + timeout)
            if waited == .success {
                return resultBox.withLock { $0 }
            }
            // Bump epoch to cancel not-yet-started queued IPC, but KEEP windowID in
            // parkedOrRolledBackWindowIDs because an in-flight setWindowFrame may finish after timeout.
            lock.withLock { state in
                if state.actionEpochByWindowID[windowID] == expectedEpoch {
                    state.actionEpochByWindowID[windowID] = expectedEpoch &+ 1
                }
            }
            return .timedOut
        }
        if Thread.isMainThread && axClient is LiveAXClient {
            let semaphore = DispatchSemaphore(value: 0)
            let resultBox = OSAllocatedUnfairLock<PreHideParkOutcome>(initialState: .timedOut)
            fallbackAXQueue.async {
                let outcome = performPark()
                resultBox.withLock { $0 = outcome }
                semaphore.signal()
            }
            let waited = semaphore.wait(timeout: .now() + timeout)
            if waited == .success {
                return resultBox.withLock { $0 }
            }
            lock.withLock { state in
                if state.actionEpochByWindowID[windowID] == expectedEpoch {
                    state.actionEpochByWindowID[windowID] = expectedEpoch &+ 1
                }
            }
            return .timedOut
        }
        return performPark()
    }

    /// Bounded restore issued strictly before `NSRunningApplication.unhide()` so returning
    /// pre-parked Stage windows regain their original geometry before becoming visible.
    @discardableResult
    public func restoreFrameBeforeUnhide(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect,
        timeout: DispatchTimeInterval = .milliseconds(60)
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let targetRect = originalFrame.cgRect
        let (expectedEpoch, wasTracked) = lock.withLock { state -> (UInt64, Bool) in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            let removed = state.parkedOrRolledBackWindowIDs.remove(windowID) != nil
            return (next, removed)
        }
        let performRestore: @Sendable () -> Bool = { [weak self] in
            guard let self,
                  self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                return false
            }
            do {
                _ = try self.applyRestoreTarget(targetRect, pid: pid, windowID: windowID)
                return true
            } catch {
                if wasTracked {
                    self.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.parkedOrRolledBackWindowIDs.insert(windowID)
                        }
                    }
                }
                return false
            }
        }
        if let registry = axThreadRegistry {
            let semaphore = DispatchSemaphore(value: 0)
            let resultBox = OSAllocatedUnfairLock<Bool>(initialState: false)
            Task.detached(priority: .userInitiated) {
                let ok = (try? await registry.schedule(for: pid) { performRestore() }) ?? false
                resultBox.withLock { $0 = ok }
                semaphore.signal()
            }
            let waited = semaphore.wait(timeout: .now() + timeout)
            let ok = (waited == .success) && resultBox.withLock { $0 }
            if !ok, wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return ok
        }
        if Thread.isMainThread && axClient is LiveAXClient {
            let semaphore = DispatchSemaphore(value: 0)
            let resultBox = OSAllocatedUnfairLock<Bool>(initialState: false)
            fallbackAXQueue.async {
                let ok = performRestore()
                resultBox.withLock { $0 = ok }
                semaphore.signal()
            }
            let waited = semaphore.wait(timeout: .now() + timeout)
            let ok = (waited == .success) && resultBox.withLock { $0 }
            if !ok, wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return ok
        }
        return performRestore()
    }

    private func resolvedValidDisplays(from displays: [CGRect]?) -> [CGRect] {
        let candidateDisplays = displays
            ?? displaysProvider?()
            ?? (desktopBoundsProvider.map { [$0()] } ?? Self.liveDisplayBounds())
        return candidateDisplays.filter {
            !$0.isNull && !$0.isEmpty && $0.width >= 4 && $0.height >= 4
        }
    }

    public static func isFrameCornerParked(_ rect: CGRect, in displays: [CGRect]) -> Bool {
        guard !displays.isEmpty else { return false }
        let rectArea = max(0, rect.width) * max(0, rect.height)
        if rectArea > 0 {
            // If >15% of the window's area is visibly inside any display (i.e. <85% offscreen),
            // it is a normal visible window (e.g., a small utility/PiP widget in the bottom-right
            // corner or a window in the top-left of a diagonally adjacent monitor), NOT corner-parked.
            var totalVisibleArea: CGFloat = 0
            for display in displays {
                let overlap = display.intersection(rect)
                if !overlap.isNull && !overlap.isEmpty {
                    let overlapArea = overlap.width * overlap.height
                    if overlapArea > rectArea * 0.15 {
                        return false
                    }
                    totalVisibleArea += overlapArea
                }
            }
            if totalVisibleArea > rectArea * 0.15 {
                return false
            }
        }
        for display in displays {
            let nearBottomRight = rect.origin.x >= display.maxX - 64
                && rect.origin.y >= display.maxY - 80
                && rect.origin.x <= display.maxX + 64
                && rect.origin.y <= display.maxY + 80
            let strandedBottomEdge = rect.origin.y >= display.maxY - 48
                && rect.origin.y <= display.maxY + 80
                && rect.maxX > display.minX
                && rect.minX < display.maxX
            let strandedRightEdge = rect.origin.x >= display.maxX - 48
                && rect.origin.x <= display.maxX + 64
                && rect.maxY > display.minY
                && rect.minY < display.maxY
            if nearBottomRight || strandedBottomEdge || strandedRightEdge {
                return true
            }
        }
        return !displays.contains(where: { $0.intersects(rect) })
    }

    /// Computes a centered, fully onscreen rescue frame inside the closest display safe area
    /// for windows whose live and saved frames were both stranded off-edge.
    public static func rescuedOnscreenFrame(for rect: CGRect, in safeAreas: [CGRect]) -> CGRect? {
        guard rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.width.isFinite,
              rect.height.isFinite,
              rect.width >= 1,
              rect.height >= 1 else {
            return nil
        }
        let validSafeAreas = safeAreas.filter { !$0.isNull && !$0.isEmpty && $0.width >= 80 && $0.height >= 60 }
        guard !validSafeAreas.isEmpty else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let targetSafeArea = validSafeAreas.first(where: { $0.contains(center) })
            ?? validSafeAreas.min(by: { lhs, rhs in
                let ldx = lhs.midX - center.x
                let ldy = lhs.midY - center.y
                let rdx = rhs.midX - center.x
                let rdy = rhs.midY - center.y
                return (ldx * ldx + ldy * ldy) < (rdx * rdx + rdy * rdy)
            })
            ?? validSafeAreas[0]
        let clampedW = min(rect.width, targetSafeArea.width)
        let clampedH = min(rect.height, targetSafeArea.height)
        let originX = (targetSafeArea.minX + floor((targetSafeArea.width - clampedW) * 0.5)).rounded()
        let originY = (targetSafeArea.minY + floor((targetSafeArea.height - clampedH) * 0.5)).rounded()
        return CGRect(x: originX, y: originY, width: clampedW, height: clampedH)
    }

    public func isFrameCornerParked(_ rect: CGRect, in displays: [CGRect]? = nil) -> Bool {
        let validDisplays = resolvedValidDisplays(from: displays)
        return Self.isFrameCornerParked(rect, in: validDisplays)
    }

    /// Ledger-first corner-park check: prefers explicit `parkedOrRolledBackWindowIDs` tracking,
    /// falling back to the strict >=85%-offscreen geometric heuristic for cold-start orphan rescue.
    public func isWindowCornerParked(
        windowID: WindowID,
        frame: CGRect,
        in displays: [CGRect]? = nil
    ) -> Bool {
        if isWindowTrackedAsParkedOrRolledBack(windowID) {
            return true
        }
        return isFrameCornerParked(frame, in: displays)
    }

    /// Detects a window frame that macOS clamped flush against a display's bottom-right edge
    /// (typically after corner-parking `(maxX-2, maxY-2)` when `NSRunningApplication.hide()` declined).
    public static func isFrameClampedToBottomRightCorner(_ rect: CGRect, in displays: [CGRect]) -> Bool {
        guard !displays.isEmpty else { return false }
        return displays.contains { display in
            abs(rect.maxX - display.maxX) <= 12
                && abs(rect.maxY - display.maxY) <= 12
                && (rect.origin.x > display.origin.x + 24 && rect.origin.y > display.origin.y + 80)
        }
    }

    public func isFrameClampedToBottomRightCorner(_ rect: CGRect, in displays: [CGRect]? = nil) -> Bool {
        let validDisplays = resolvedValidDisplays(from: displays)
        return Self.isFrameClampedToBottomRightCorner(rect, in: validDisplays)
    }

    private static func selectSafeParkDisplayAndFrame(
        from displays: [CGRect],
        for sourceRect: CGRect,
        avoidAdjacentDisplaySpill: Bool
    ) -> (display: CGRect, frame: CGRect)? {
        guard !displays.isEmpty else { return nil }
        func candidateFrame(on display: CGRect) -> CGRect? {
            let origin = CGPoint(x: display.maxX - 2, y: display.maxY - 2)
            guard display.contains(origin) else { return nil }
            return CGRect(origin: origin, size: sourceRect.size)
        }
        func spillsOntoOtherDisplay(_ frame: CGRect, anchorDisplay: CGRect) -> Bool {
            displays.contains { other in
                other != anchorDisplay && other.intersects(frame)
            }
        }
        if let preferred = selectParkDisplay(from: displays, for: sourceRect),
           let preferredFrame = candidateFrame(on: preferred),
           (!avoidAdjacentDisplaySpill || !spillsOntoOtherDisplay(preferredFrame, anchorDisplay: preferred)) {
            return (preferred, preferredFrame)
        }
        let cleanCandidates = displays
            .sorted { ($0.maxX, $0.maxY) > ($1.maxX, $1.maxY) }
            .compactMap { display -> (display: CGRect, frame: CGRect)? in
                guard let frame = candidateFrame(on: display),
                      !spillsOntoOtherDisplay(frame, anchorDisplay: display) else {
                    return nil
                }
                return (display, frame)
            }
        if let bestClean = cleanCandidates.first {
            return bestClean
        }
        if let fallbackDisplay = selectParkDisplay(from: displays, for: sourceRect),
           let fallbackFrame = candidateFrame(on: fallbackDisplay) {
            return (fallbackDisplay, fallbackFrame)
        }
        return nil
    }

    private static func selectParkDisplay(from displays: [CGRect], for sourceRect: CGRect) -> CGRect? {
        guard !displays.isEmpty else { return nil }
        let intersecting = displays.compactMap { display -> (display: CGRect, area: CGFloat)? in
            let intersection = display.intersection(sourceRect)
            guard !intersection.isNull, !intersection.isEmpty else { return nil }
            return (display, intersection.width * intersection.height)
        }
        if let best = intersecting.max(by: { $0.area < $1.area }) {
            return best.display
        }
        return displays.max { ($0.maxX, $0.maxY) < ($1.maxX, $1.maxY) }
    }

    public func setSynchronousRestoreMode(_ enabled: Bool) {
        lock.withLock { $0.synchronousRestore = enabled }
    }

    public var isSynchronousRestoreMode: Bool {
        lock.withLock { $0.synchronousRestore }
    }

    public func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        guard let pid = pidLookup(windowID), pid > 0 else {
            return false
        }
        return restoreFrame(windowID: windowID, pid: pid, originalFrame: originalFrame)
    }

    public func isWindowTrackedAsParkedOrRolledBack(_ windowID: WindowID) -> Bool {
        lock.withLock { $0.parkedOrRolledBackWindowIDs.contains(windowID) }
    }

    public func clearTrackedParkState(for windowID: WindowID) {
        lock.withLock {
            _ = $0.parkedOrRolledBackWindowIDs.remove(windowID)
            _ = $0.actionEpochByWindowID.removeValue(forKey: windowID)
        }
    }

    public func restoreFrame(
        windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect,
        timeout: DispatchTimeInterval = .milliseconds(450)
    ) -> Bool {
        guard axClient.isProcessTrusted(), pid > 0 else {
            return false
        }
        let targetRect = originalFrame.cgRect
        let (syncMode, expectedEpoch, wasTracked) = lock.withLock { state -> (Bool, UInt64, Bool) in
            let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = next
            let removed = state.parkedOrRolledBackWindowIDs.remove(windowID) != nil
            return (state.synchronousRestore, next, removed)
        }
        if syncMode, let registry = axThreadRegistry {
            let semaphore = DispatchSemaphore(value: 0)
            let stateLock = self.lock
            let succeededBox = OSAllocatedUnfairLock(initialState: false)
            Task.detached(priority: .userInitiated) { [self] in
                do {
                    let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                        guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                            return false
                        }
                        _ = try self.applyRestoreTarget(targetRect, pid: pid, windowID: windowID)
                        return true
                    }
                    succeededBox.withLock { $0 = applied }
                } catch {
                    succeededBox.withLock { $0 = false }
                }
                semaphore.signal()
            }
            let waitResult = semaphore.wait(timeout: .now() + timeout)
            let ok = (waitResult == .success) && succeededBox.withLock { $0 }
            if !ok, wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return ok
        }
        if !syncMode && shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self] in
                guard let self,
                      self.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                _ = try? self.applyRestoreTarget(targetRect, pid: pid, windowID: windowID)
            }
            return true
        }
        do {
            _ = try applyRestoreTarget(targetRect, pid: pid, windowID: windowID)
            return true
        } catch {
            if wasTracked {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.parkedOrRolledBackWindowIDs.insert(windowID)
                    }
                }
            }
            return false
        }
    }

    /// Restores multiple parked/offscreen frames concurrently grouped by PID under a single
    /// bounded wall-clock deadline (`totalTimeout`), avoiding O(K * 450ms) serial main-thread stalls.
    public func restoreFramesBatchSynchronously(
        _ items: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)],
        totalTimeout: DispatchTimeInterval = .milliseconds(600)
    ) -> [WindowID: Bool] {
        guard !items.isEmpty else { return [:] }
        guard axClient.isProcessTrusted() else {
            return Dictionary(uniqueKeysWithValues: items.map { ($0.windowID, false) })
        }
        guard let registry = axThreadRegistry else {
            var results: [WindowID: Bool] = [:]
            for item in items {
                results[item.windowID] = restoreFrame(
                    windowID: item.windowID,
                    pid: item.pid,
                    originalFrame: item.originalFrame
                )
            }
            return results
        }

        struct PreparedItem: Sendable {
            let windowID: WindowID
            let pid: pid_t
            let targetRect: CGRect
            let expectedEpoch: UInt64
            let wasTracked: Bool
            let liveFrame: CGRect?
        }

        var staged: [(windowID: WindowID, pid: pid_t, targetRect: CGRect, expectedEpoch: UInt64, wasTracked: Bool)] = []
        staged.reserveCapacity(items.count)
        var initialResults: [WindowID: Bool] = [:]
        for item in items {
            guard item.pid > 0 else {
                initialResults[item.windowID] = false
                continue
            }
            let (expectedEpoch, wasTracked) = lock.withLock { state -> (UInt64, Bool) in
                let next = (state.actionEpochByWindowID[item.windowID] ?? 0) &+ 1
                state.actionEpochByWindowID[item.windowID] = next
                let removed = state.parkedOrRolledBackWindowIDs.remove(item.windowID) != nil
                return (next, removed)
            }
            staged.append((
                windowID: item.windowID,
                pid: item.pid,
                targetRect: item.originalFrame.cgRect,
                expectedEpoch: expectedEpoch,
                wasTracked: wasTracked
            ))
            initialResults[item.windowID] = false
        }

        guard !staged.isEmpty else { return initialResults }
        let preFetchedFrames: [WindowID: CGRect] = usesLiveWindowServerLookup
            ? Self.liveWindowServerFramesLookup(staged.map(\.windowID))
            : [:]
        let prepared = staged.map { item in
            PreparedItem(
                windowID: item.windowID,
                pid: item.pid,
                targetRect: item.targetRect,
                expectedEpoch: item.expectedEpoch,
                wasTracked: item.wasTracked,
                liveFrame: preFetchedFrames[item.windowID]
            )
        }

        let resultsLock = OSAllocatedUnfairLock(initialState: initialResults)
        let grouped = Dictionary(grouping: prepared, by: \.pid)
        let group = DispatchGroup()
        let stateLock = self.lock

        for (pid, pidItems) in grouped {
            group.enter()
            let enhancedUI = enhancedUILock.withLock { $0 }
            let needsResizeInGroup = pidItems.contains { item in
                guard let liveFrame = item.liveFrame, !liveFrame.isNull else { return true }
                return abs(liveFrame.width - item.targetRect.width) > 1.0
                    || abs(liveFrame.height - item.targetRect.height) > 1.0
            }
            Task.detached(priority: .userInitiated) { [self] in
                defer { group.leave() }
                let runItems: @Sendable () async -> Void = {
                    for item in pidItems {
                        do {
                            let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                                guard stateLock.withLock({ $0.actionEpochByWindowID[item.windowID] }) == item.expectedEpoch else {
                                    return false
                                }
                                if self.axClient is LiveAXClient {
                                    let sizeMatches: Bool = {
                                        guard let liveFrame = item.liveFrame, !liveFrame.isNull else { return false }
                                        return abs(liveFrame.width - item.targetRect.width) <= 1.0
                                            && abs(liveFrame.height - item.targetRect.height) <= 1.0
                                    }()
                                    _ = try self.axClient.setWindowFrameOneShotUnchecked(
                                        item.targetRect,
                                        positionOnly: sizeMatches,
                                        pid: item.pid,
                                        windowID: item.windowID
                                    )
                                } else {
                                    _ = try self.applyRestoreTarget(item.targetRect, pid: pid, windowID: item.windowID)
                                }
                                return true
                            }
                            if applied {
                                resultsLock.withLock { $0[item.windowID] = true }
                            }
                        } catch {
                            // Leave false in resultsLock so caller preserves rescue journal entry.
                        }
                    }
                }
                if needsResizeInGroup, let enhancedUI {
                    try? await enhancedUI.withLease(for: pid, freezeCompositor: false) {
                        await runItems()
                    }
                } else {
                    await runItems()
                }
            }
        }

        _ = group.wait(timeout: .now() + totalTimeout)
        let finalResults = resultsLock.withLock { $0 }
        for item in prepared where finalResults[item.windowID] != true && item.wasTracked {
            lock.withLock { state in
                if state.actionEpochByWindowID[item.windowID] == item.expectedEpoch {
                    state.parkedOrRolledBackWindowIDs.insert(item.windowID)
                }
            }
        }
        return finalResults
    }

    private var shouldRouteAXAsynchronously: Bool {
        axThreadRegistry != nil || (Thread.isMainThread && axClient is LiveAXClient)
    }

    private func dispatchAX(for pid: pid_t, operation: @escaping @Sendable () -> Void) {
        if let registry = axThreadRegistry {
            Task.detached(priority: .userInitiated) {
                _ = try? await registry.schedule(for: pid) {
                    operation()
                }
            }
            return
        }
        fallbackAXQueue.async(execute: operation)
    }

    public static func liveWindowServerFrameLookup(_ windowID: WindowID) -> CGRect? {
        WindowServerWindowQuery.frame(for: windowID)
    }

    public static func liveWindowServerFramesLookup(_ windowIDs: [WindowID]) -> [WindowID: CGRect] {
        WindowServerWindowQuery.frames(for: windowIDs)
    }

    public static func liveDisplayBounds() -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success, displayCount > 0 else {
            return [CGDisplayBounds(CGMainDisplayID())]
        }
        return displays.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
    }

    public static func liveDesktopUnionBounds() -> CGRect {
        let unionRect = liveDisplayBounds().reduce(CGRect.null) { $0.union($1) }
        return unionRect.isNull ? CGDisplayBounds(CGMainDisplayID()) : unionRect
    }
}
