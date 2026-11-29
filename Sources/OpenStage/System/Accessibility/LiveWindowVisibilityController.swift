import AppKit
import CoreGraphics
import Foundation
import OpenStagePersistence
import os

/// Process visibility state returned by `AppVisibilityControlling`.
public enum AppVisibilityStatus: Sendable, Equatable {
    case notRunningOrNonRegular
    case visible
    case hidden
}

/// Main-actor abstraction over `NSRunningApplication` hide/unhide operations for deterministic testing.
public protocol AppVisibilityControlling: Sendable {
    @MainActor func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus
    @MainActor func hideApplication(pid: pid_t) -> Bool
    @MainActor func unhideApplication(pid: pid_t) -> Bool
}

public struct LiveAppVisibilityDriver: AppVisibilityControlling, Sendable {
    public init() {}

    @MainActor
    public func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              app.activationPolicy == .regular else {
            return .notRunningOrNonRegular
        }
        return app.isHidden ? .hidden : .visible
    }

    @MainActor
    public func hideApplication(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        return app.hide() || app.isHidden
    }

    @MainActor
    public func unhideApplication(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        if app.isHidden {
            return app.unhide()
        }
        return true
    }
}

/// Concrete SIP-compatible visibility controller for `WindowSpaceStash`'s `.miniaturizeHide` tier.
/// When an application has no windows in the incoming stage, hides the entire `NSRunningApplication`
/// (`app.hide()` / `app.unhide()`) — instant, zero Dock animation, and works across spaces.
/// When the same application owns windows in BOTH outgoing and incoming stages (or when single-window
/// unhide must isolate inactive-stage siblings), falls back to per-window `kAXMinimizedAttribute`.
public final class LiveWindowVisibilityController: WindowVisibilityContextUpdating, @unchecked Sendable {
    private struct State: Sendable {
        var windowToPID: [WindowID: pid_t] = [:]
        var incomingWindowIDs: Set<WindowID> = []
        var hiddenPIDs: Set<pid_t> = []
        var hiddenWindowsByPID: [pid_t: Set<WindowID>] = [:]
        var minimizedWindows: Set<WindowID> = []
        var parkedFramesByWindowID: [WindowID: PersistedRect] = [:]
        var actionEpochByWindowID: [WindowID: UInt64] = [:]
        var synchronousRestoreMode: Bool = false
    }

    private let axClient: any AXClientProviding
    private let appVisibilityDriver: any AppVisibilityControlling
    private let axThreadRegistry: (any AppAXThreadScheduling)?
    private let frameParker: (any WindowFrameParking)?
    internal let originalFrameProvider: (@MainActor @Sendable (WindowID) -> PersistedRect?)?
    private let fallbackAXQueue = DispatchQueue(label: "com.openstage.visibility.ax.fallback", qos: .userInitiated)
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        axClient: any AXClientProviding,
        appVisibilityDriver: any AppVisibilityControlling = LiveAppVisibilityDriver(),
        axThreadRegistry: (any AppAXThreadScheduling)? = nil,
        frameParker: (any WindowFrameParking)? = nil,
        originalFrameProvider: (@MainActor @Sendable (WindowID) -> PersistedRect?)? = nil
    ) {
        self.axClient = axClient
        self.appVisibilityDriver = appVisibilityDriver
        self.axThreadRegistry = axThreadRegistry
        self.frameParker = frameParker
        self.originalFrameProvider = originalFrameProvider
    }

    public func setSynchronousRestoreMode(_ enabled: Bool) {
        lock.withLock { $0.synchronousRestoreMode = enabled }
    }

    public func isPIDHiddenByOpenStage(_ pid: pid_t) -> Bool {
        lock.withLock { $0.hiddenPIDs.contains(pid) }
    }

    public func isWindowHiddenParkedOrMinimized(_ windowID: WindowID) -> Bool {
        lock.withLock { state in
            if state.parkedFramesByWindowID[windowID] != nil || state.minimizedWindows.contains(windowID) {
                return true
            }
            if let pid = state.windowToPID[windowID],
               state.hiddenWindowsByPID[pid]?.contains(windowID) == true {
                return true
            }
            return false
        }
    }

    public func registerWindows(_ windowPIDs: [WindowID: pid_t]) {
        guard !windowPIDs.isEmpty else { return }
        lock.withLock { state in
            for (wid, pid) in windowPIDs where pid > 0 {
                state.windowToPID[wid] = pid
            }
        }
    }

    public func prepareTransition(incomingWindowIDs: Set<WindowID>, windowPIDs: [WindowID: pid_t]) {
        lock.withLock { state in
            state.incomingWindowIDs = incomingWindowIDs
            for (wid, pid) in windowPIDs where pid > 0 {
                state.windowToPID[wid] = pid
            }
        }
    }

    public func seedStashedWindows(_ windowPIDs: [WindowID: pid_t]) {
        seedStashedWindows(windowPIDs, minimizedWindowIDs: [])
    }

    public func seedStashedWindows(_ windowPIDs: [WindowID: pid_t], minimizedWindowIDs: Set<WindowID>) {
        guard !windowPIDs.isEmpty else { return }
        let trusted = axClient.isProcessTrusted()
        let driver = self.appVisibilityDriver

        let shouldUseAsyncAX = (axThreadRegistry != nil) || (Thread.isMainThread && axClient is LiveAXClient)

        var resolvedEntries: [(WindowID, pid_t, Bool)] = []
        resolvedEntries.reserveCapacity(windowPIDs.count)

        var visibilityByPID: [pid_t: AppVisibilityStatus] = [:]
        for (wid, pid) in windowPIDs where pid > 0 {
            let status: AppVisibilityStatus
            if let cached = visibilityByPID[pid] {
                status = cached
            } else {
                status = Self.performOnMainSync { driver.visibilityStatus(for: pid) }
                visibilityByPID[pid] = status
            }

            var isMinimized = minimizedWindowIDs.contains(wid)
            if !shouldUseAsyncAX {
                if !isMinimized && trusted,
                   let snapshot = try? axClient.readWindowSnapshot(pid: pid, windowID: wid),
                   snapshot.isMinimized {
                    isMinimized = true
                }
            }
            if !isMinimized && status == .visible {
                isMinimized = true
            }
            if status == .hidden && !minimizedWindowIDs.contains(wid) {
                let axExplicitlyMinimized: Bool
                if !shouldUseAsyncAX && trusted {
                    axExplicitlyMinimized = (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.isMinimized == true
                } else {
                    axExplicitlyMinimized = false
                }
                if !axExplicitlyMinimized {
                    isMinimized = false
                }
            }
            resolvedEntries.append((wid, pid, isMinimized))
        }

        if shouldUseAsyncAX && trusted {
            let entriesForAsyncCheck = resolvedEntries.filter { !$0.2 }
            for (wid, pid, _) in entriesForAsyncCheck {
                dispatchAX(for: pid) { [weak self, axClient] in
                    guard let self else { return }
                    guard let snapshot = try? axClient.readWindowSnapshot(pid: pid, windowID: wid),
                          snapshot.isMinimized else {
                        return
                    }
                    self.lock.withLock { state in
                        state.minimizedWindows.insert(wid)
                        state.hiddenWindowsByPID[pid]?.remove(wid)
                        if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                            state.hiddenWindowsByPID.removeValue(forKey: pid)
                            state.hiddenPIDs.remove(pid)
                        }
                    }
                }
            }
        }

        let entriesToSeed = resolvedEntries
        lock.withLock { state in
            for (wid, pid, isMinimized) in entriesToSeed {
                state.windowToPID[wid] = pid
                if isMinimized {
                    state.minimizedWindows.insert(wid)
                    state.hiddenWindowsByPID[pid]?.remove(wid)
                    if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                        state.hiddenWindowsByPID.removeValue(forKey: pid)
                        state.hiddenPIDs.remove(pid)
                    }
                } else {
                    state.hiddenPIDs.insert(pid)
                    state.hiddenWindowsByPID[pid, default: []].insert(wid)
                }
            }
        }
    }

    public func pruneTrackedWindows(_ windowIDs: [WindowID]) {
        guard !windowIDs.isEmpty else { return }
        lock.withLock { state in
            for wid in windowIDs {
                state.incomingWindowIDs.remove(wid)
                state.minimizedWindows.remove(wid)
                state.parkedFramesByWindowID.removeValue(forKey: wid)
                if let pid = state.windowToPID.removeValue(forKey: wid) {
                    state.hiddenWindowsByPID[pid]?.remove(wid)
                    if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                        state.hiddenWindowsByPID.removeValue(forKey: pid)
                        state.hiddenPIDs.remove(pid)
                    }
                }
            }
        }
    }

    public func miniaturize(windowID: WindowID) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        guard let pid = resolvePID(for: windowID), pid > 0, pid != selfPID else {
            return true
        }

        let (incomingCopy, pidMapCopy) = lock.withLock { ($0.incomingWindowIDs, $0.windowToPID) }
        let sharesAppWithIncomingStage = incomingCopy.contains { otherID in
            otherID != windowID && pidMapCopy[otherID] == pid
        }

        if !sharesAppWithIncomingStage {
            enum HideOutcome: Sendable {
                case nonRegularOrTerminated
                case hidden
                case declined
            }

            let driver = self.appVisibilityDriver
            let outcome = Self.performOnMainSync { () -> HideOutcome in
                switch driver.visibilityStatus(for: pid) {
                case .notRunningOrNonRegular:
                    return .nonRegularOrTerminated
                case .hidden:
                    return .hidden
                case .visible:
                    return driver.hideApplication(pid: pid) ? .hidden : .declined
                }
            }

            switch outcome {
            case .nonRegularOrTerminated:
                return true
            case .hidden:
                lock.withLock { state in
                    state.hiddenPIDs.insert(pid)
                    state.hiddenWindowsByPID[pid, default: []].insert(windowID)
                }
                return true
            case .declined:
                // Fall through cleanly to per-window AX minimize without stealing activation or spinning RunLoop.
                break
            }
        }

        // Same app owns windows in both stages (or app.hide() declined):
        // Prefer instant off-screen corner parking (`positionHidden`) to avoid macOS Dock minimize animations under SIP;
        // fall back to `kAXMinimizedAttribute` only when no frame parker is configured or parking fails.
        if hideSingleWindowViaParkOrMinimize(windowID: windowID, pid: pid) {
            return true
        }

        if !sharesAppWithIncomingStage {
            OpenStageLog.stage.warning("Could not hide outgoing-only window \(windowID.rawValue) (pid \(pid)); continuing stage switch without rollback.")
            return true
        }
        return false
    }

    private func hideSingleWindowViaParkOrMinimize(windowID: WindowID, pid: pid_t) -> Bool {
        if let frameParker {
            let mainProvidedFrame: PersistedRect? = originalFrameProvider.flatMap { provider in
                guard Thread.isMainThread else { return nil }
                return MainActor.assumeIsolated { provider(windowID) }
            }
            let capturedOriginalFrame = lock.withLock { $0.parkedFramesByWindowID[windowID] }
                ?? mainProvidedFrame
                ?? frameParker.readFrame(of: windowID)
            if let capturedOriginalFrame {
                let parked: Bool
                if let liveParker = frameParker as? LiveWindowFrameParker {
                    parked = liveParker.parkOffscreen(
                        windowID: windowID,
                        pid: pid,
                        originalFrame: capturedOriginalFrame,
                        avoidAdjacentDisplaySpill: true
                    )
                } else {
                    parked = frameParker.parkOffscreen(windowID: windowID, originalFrame: capturedOriginalFrame)
                }
                if parked {
                    lock.withLock { state in
                        state.parkedFramesByWindowID[windowID] = capturedOriginalFrame
                        state.minimizedWindows.remove(windowID)
                        state.hiddenWindowsByPID[pid]?.remove(windowID)
                        if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                            state.hiddenWindowsByPID.removeValue(forKey: pid)
                        }
                    }
                    return true
                }
            }
            // Zero Dock occupation rule: when frameParker is present (live macOS runtime),
            // never minimize Stage windows into the Dock even if offscreen parking could not complete.
            OpenStageLog.stage.debug("Zero-Dock hide skipped AXMinimize for window \(windowID.rawValue) (pid \(pid)).")
            return true
        }

        guard axClient.isProcessTrusted() else {
            return false
        }
        if shouldRouteAXAsynchronously {
            let expectedEpoch = lock.withLock { state -> UInt64 in
                let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.actionEpochByWindowID[windowID] = next
                state.minimizedWindows.insert(windowID)
                state.hiddenWindowsByPID[pid]?.remove(windowID)
                if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                    state.hiddenWindowsByPID.removeValue(forKey: pid)
                }
                return next
            }
            dispatchAX(for: pid) { [weak self, axClient] in
                guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                do {
                    try axClient.setMinimized(true, pid: pid, windowID: windowID)
                } catch {
                    OpenStageLog.stage.debug("Async AX minimize fallback failed for window \(windowID.rawValue): \(error.localizedDescription)")
                    self?.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            _ = state.minimizedWindows.remove(windowID)
                        }
                    }
                }
            }
            return true
        }
        do {
            try axClient.setMinimized(true, pid: pid, windowID: windowID)
            lock.withLock { state in
                state.actionEpochByWindowID[windowID] = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.minimizedWindows.insert(windowID)
                state.hiddenWindowsByPID[pid]?.remove(windowID)
                if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                    state.hiddenWindowsByPID.removeValue(forKey: pid)
                }
            }
            return true
        } catch {
            OpenStageLog.stage.debug("AX minimize fallback failed for window \(windowID.rawValue): \(error.localizedDescription)")
            return false
        }
    }

    public func unminiaturize(windowID: WindowID) -> Bool {
        unminiaturize(windowID: windowID, fallbackOriginalFrame: nil)
    }

    public func unminiaturize(windowID: WindowID, fallbackOriginalFrame: PersistedRect?) -> Bool {
        guard let pid = resolvePID(for: windowID), pid > 0 else {
            return true
        }

        let (wasMinimized, parkedFrame, siblingsToHide, syncRestore, expectedEpoch) = lock.withLock { state -> (Bool, PersistedRect?, [WindowID], Bool, UInt64) in
            let nextEpoch = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = nextEpoch
            let wasMin = state.minimizedWindows.remove(windowID) != nil
            let parked = state.parkedFramesByWindowID.removeValue(forKey: windowID)
            state.hiddenWindowsByPID[pid]?.remove(windowID)
            if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                state.hiddenWindowsByPID.removeValue(forKey: pid)
            }
            let remainingHidden = state.hiddenWindowsByPID[pid] ?? []
            let siblings = remainingHidden.subtracting(state.incomingWindowIDs)
            if remainingHidden.isEmpty || siblings.isEmpty {
                state.hiddenPIDs.remove(pid)
            }
            return (wasMin, parked, siblings.sorted { $0.rawValue < $1.rawValue }, state.synchronousRestoreMode, nextEpoch)
        }

        let driver = self.appVisibilityDriver
        let wasAppHidden = Self.performOnMainSync { () -> Bool in
            if driver.visibilityStatus(for: pid) == .hidden {
                _ = driver.unhideApplication(pid: pid)
                return true
            }
            return false
        }
        if wasAppHidden && axClient.isProcessTrusted() && shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                    return
                }
                try? axClient.setApplicationHidden(false, pid: pid)
            }
        }

        for sibling in siblingsToHide {
            _ = hideSingleWindowViaParkOrMinimize(windowID: sibling, pid: pid)
        }

        lock.withLock { state in
            if (state.hiddenWindowsByPID[pid]?.isEmpty ?? true) {
                state.hiddenPIDs.remove(pid)
            }
        }

        var restoredParkRect: PersistedRect?
        if let frameParker {
            let restoreWithParker: (PersistedRect) -> Void = { rect in
                if let liveParker = frameParker as? LiveWindowFrameParker {
                    _ = liveParker.restoreFrame(windowID: windowID, pid: pid, originalFrame: rect)
                } else {
                    _ = frameParker.restoreFrame(windowID: windowID, originalFrame: rect)
                }
            }
            if let parkedFrame {
                restoredParkRect = parkedFrame
                restoreWithParker(parkedFrame)
            } else if let liveParker = frameParker as? LiveWindowFrameParker,
                      let liveFrame = frameParker.readFrame(of: windowID)?.cgRect,
                      liveParker.isFrameCornerParked(liveFrame) {
                let mainProvidedFrame: PersistedRect? = originalFrameProvider.flatMap { provider in
                    guard Thread.isMainThread else { return nil }
                    return MainActor.assumeIsolated { provider(windowID) }
                }
                if let recoveryFrame = fallbackOriginalFrame ?? mainProvidedFrame {
                    restoredParkRect = recoveryFrame
                    restoreWithParker(recoveryFrame)
                }
            }
        }

        if wasMinimized && axClient.isProcessTrusted() {
            if syncRestore, let registry = axThreadRegistry {
                let semaphore = DispatchSemaphore(value: 0)
                let stateLock = self.lock
                Task.detached(priority: .userInitiated) { [axClient] in
                    _ = try? await registry.schedule(for: pid) {
                        guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                            return
                        }
                        try? axClient.setMinimized(false, pid: pid, windowID: windowID)
                    }
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + .milliseconds(450))
            } else if shouldRouteAXAsynchronously {
                dispatchAX(for: pid) { [weak self, axClient] in
                    guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                        return
                    }
                    try? axClient.setMinimized(false, pid: pid, windowID: windowID)
                }
            } else {
                try? axClient.setMinimized(false, pid: pid, windowID: windowID)
            }
        } else if axClient.isProcessTrusted() && shouldRouteAXAsynchronously {
            // Rescue windows left minimized on disk/Dock from earlier sessions, and re-apply parked-frame
            // recovery once an unhidden process finishes rebuilding its AX tree.
            let delayMs = wasAppHidden ? 140 : 0
            let finalRestoredParkRect = restoredParkRect
            let registry = axThreadRegistry
            let client = self.axClient
            let stateLock = self.lock
            Task.detached(priority: .userInitiated) { [weak self] in
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                let operation: @Sendable () -> Void = {
                    guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                        return
                    }
                    if let snapshot = try? client.readWindowSnapshot(pid: pid, windowID: windowID) {
                        if snapshot.isMinimized {
                            try? client.setMinimized(false, pid: pid, windowID: windowID)
                        }
                        if let rect = finalRestoredParkRect {
                            _ = try? client.setWindowFrame(rect.cgRect, pid: pid, windowID: windowID)
                        }
                    }
                }
                if let registry {
                    _ = try? await registry.schedule(for: pid) {
                        operation()
                    }
                } else if let self {
                    self.fallbackAXQueue.async(execute: operation)
                }
            }
        }
        return true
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

    private func resolvePID(for windowID: WindowID) -> pid_t? {
        if let cached = lock.withLock({ $0.windowToPID[windowID] }), cached > 0 {
            return cached
        }
        if let lookedUp = WindowAccessibility.liveWindowServerPIDLookup(windowID) {
            lock.withLock { $0.windowToPID[windowID] = lookedUp }
            return lookedUp
        }
        return nil
    }

    @discardableResult
    private static func performOnMainSync<T: Sendable>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { work() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { work() }
        }
    }
}
