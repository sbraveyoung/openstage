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
    private struct PendingDeclinedHide: Sendable {
        let windowID: WindowID
        let expectedEpoch: UInt64
        let fallbackOriginalFrame: PersistedRect?
    }

    private struct State: Sendable {
        var windowToPID: [WindowID: pid_t] = [:]
        var incomingWindowIDs: Set<WindowID> = []
        var hiddenPIDs: Set<pid_t> = []
        var hiddenWindowsByPID: [pid_t: Set<WindowID>] = [:]
        var minimizedWindows: Set<WindowID> = []
        var parkedFramesByWindowID: [WindowID: PersistedRect] = [:]
        var incomingRevealFrameOverridesByWindowID: [WindowID: PersistedRect] = [:]
        var preParkedInTransitionByWindowID: [WindowID: (didPrePark: Bool, originalFrame: PersistedRect?)] = [:]
        var actionEpochByWindowID: [WindowID: UInt64] = [:]
        var frameRestoreRevisionByWindowID: [WindowID: UInt64] = [:]
        var pendingRestoreTasksByWindowID: [WindowID: Task<Void, Never>] = [:]
        var pendingHideRetryTasksByWindowID: [WindowID: Task<Void, Never>] = [:]
        var pendingDeclinedHideByPID: [pid_t: PendingDeclinedHide] = [:]
        var appHideImmuneWindowIDs: Set<WindowID> = []
        var recentlyUnminimizedUptimeByWindowID: [WindowID: TimeInterval] = [:]
        var declinedHideRetryDelaysMs: [Int] = [60, 120, 220, 350]
        var unhideRestoreRetryDelaysMs: [Int] = [140, 180, 280, 450]
        var postHideVerifyDelayMs: Int = 140
        var synchronousRestoreMode: Bool = false
        var preferEdgeParkOverAppHide: Bool = false
    }

    public let preParkBeforeAppHide: Bool
    private let axClient: any AXClientProviding
    private let appVisibilityDriver: any AppVisibilityControlling
    private let axThreadRegistry: (any AppAXThreadScheduling)?
    private let frameParker: (any WindowFrameParking)?
    internal let originalFrameProvider: (@MainActor @Sendable (WindowID) -> PersistedRect?)?
    private let onScreenWindowChecker: (@Sendable (WindowID) -> Bool)?
    private let fallbackAXQueue = DispatchQueue(label: "com.openstage.visibility.ax.fallback", qos: .userInitiated)
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        axClient: any AXClientProviding,
        appVisibilityDriver: any AppVisibilityControlling = LiveAppVisibilityDriver(),
        axThreadRegistry: (any AppAXThreadScheduling)? = nil,
        frameParker: (any WindowFrameParking)? = nil,
        originalFrameProvider: (@MainActor @Sendable (WindowID) -> PersistedRect?)? = nil,
        onScreenWindowChecker: (@Sendable (WindowID) -> Bool)? = nil,
        preParkBeforeAppHide: Bool = false
    ) {
        self.preParkBeforeAppHide = preParkBeforeAppHide
        self.axClient = axClient
        self.appVisibilityDriver = appVisibilityDriver
        self.axThreadRegistry = axThreadRegistry
        self.frameParker = frameParker
        self.originalFrameProvider = originalFrameProvider
        self.onScreenWindowChecker = onScreenWindowChecker
    }

    internal func setRetryDelaysForTesting(
        declinedHideMs: [Int]? = nil,
        unhideRestoreMs: [Int]? = nil,
        postHideVerifyMs: Int? = nil
    ) {
        lock.withLock { state in
            if let declinedHideMs {
                state.declinedHideRetryDelaysMs = declinedHideMs
            }
            if let unhideRestoreMs {
                state.unhideRestoreRetryDelaysMs = unhideRestoreMs
            }
            if let postHideVerifyMs {
                state.postHideVerifyDelayMs = max(0, postHideVerifyMs)
            }
        }
    }

    public func wasWindowRecentlyUnminimized(_ windowID: WindowID, within seconds: TimeInterval = 1.5) -> Bool {
        lock.withLock { state in
            guard let ts = state.recentlyUnminimizedUptimeByWindowID[windowID] else { return false }
            let elapsed = ProcessInfo.processInfo.systemUptime - ts
            return elapsed >= -0.05 && elapsed <= seconds
        }
    }

    public func retryDeclinedHidesAfterIncomingActivation() {
        let candidates = lock.withLock { state -> [(pid: pid_t, entry: PendingDeclinedHide)] in
            state.pendingDeclinedHideByPID.compactMap { pid, entry in
                guard state.actionEpochByWindowID[entry.windowID] == entry.expectedEpoch,
                      state.hiddenPIDs.contains(pid),
                      !state.incomingWindowIDs.contains(entry.windowID) else {
                    return nil
                }
                return (pid: pid, entry: entry)
            }
        }
        guard !candidates.isEmpty else { return }

        let driver = self.appVisibilityDriver
        let outcomes: [(pid: pid_t, entry: PendingDeclinedHide, status: AppVisibilityStatus)] = Self.performOnMainSync {
            candidates.map { item in
                switch driver.visibilityStatus(for: item.pid) {
                case .notRunningOrNonRegular:
                    return (item.pid, item.entry, .notRunningOrNonRegular)
                case .hidden:
                    return (item.pid, item.entry, .hidden)
                case .visible:
                    let hid = driver.hideApplication(pid: item.pid)
                    return (item.pid, item.entry, hid ? .hidden : .visible)
                }
            }
        }

        let (cancelledTasks, axRetryPIDs) = lock.withLock { state -> ([Task<Void, Never>], [(pid: pid_t, wid: WindowID, epoch: UInt64)]) in
            var cancelled: [Task<Void, Never>] = []
            var retries: [(pid: pid_t, wid: WindowID, epoch: UInt64)] = []
            for item in outcomes {
                guard state.actionEpochByWindowID[item.entry.windowID] == item.entry.expectedEpoch,
                      state.hiddenPIDs.contains(item.pid) else {
                    continue
                }
                switch item.status {
                case .hidden:
                    state.pendingDeclinedHideByPID.removeValue(forKey: item.pid)
                    if let task = state.pendingHideRetryTasksByWindowID.removeValue(forKey: item.entry.windowID) {
                        cancelled.append(task)
                    }
                case .notRunningOrNonRegular:
                    state.pendingDeclinedHideByPID.removeValue(forKey: item.pid)
                    if let task = state.pendingHideRetryTasksByWindowID.removeValue(forKey: item.entry.windowID) {
                        cancelled.append(task)
                    }
                    state.hiddenWindowsByPID[item.pid]?.remove(item.entry.windowID)
                    if state.hiddenWindowsByPID[item.pid]?.isEmpty == true {
                        state.hiddenWindowsByPID.removeValue(forKey: item.pid)
                        state.hiddenPIDs.remove(item.pid)
                    }
                case .visible:
                    retries.append((item.pid, item.entry.windowID, item.entry.expectedEpoch))
                }
            }
            return (cancelled, retries)
        }
        for task in cancelledTasks {
            task.cancel()
        }
        if !axRetryPIDs.isEmpty && axClient.isProcessTrusted() {
            for item in axRetryPIDs {
                if shouldRouteAXAsynchronously {
                    dispatchAX(for: item.pid) { [weak self, axClient] in
                        guard let self else { return }
                        let stillPending = self.lock.withLock { state in
                            state.actionEpochByWindowID[item.wid] == item.epoch
                                && state.hiddenPIDs.contains(item.pid)
                        }
                        guard stillPending else { return }
                        try? axClient.setApplicationHidden(true, pid: item.pid)
                    }
                } else {
                    try? axClient.setApplicationHidden(true, pid: item.pid)
                }
            }
        }
    }

    public func setSynchronousRestoreMode(_ enabled: Bool) {
        lock.withLock { $0.synchronousRestoreMode = enabled }
    }

    public var preferEdgeParkOverAppHide: Bool {
        lock.withLock { $0.preferEdgeParkOverAppHide }
    }

    public func setPreferEdgeParkOverAppHide(_ enabled: Bool) {
        lock.withLock { $0.preferEdgeParkOverAppHide = enabled }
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
            state.preParkedInTransitionByWindowID.removeAll()
            state.incomingRevealFrameOverridesByWindowID.removeAll()
            for (wid, pid) in windowPIDs where pid > 0 {
                state.windowToPID[wid] = pid
            }
        }
    }

    public func setIncomingRevealFrameOverrides(_ overrides: [WindowID: PersistedRect]) {
        guard !overrides.isEmpty else { return }
        lock.withLock { state in
            for (wid, rect) in overrides {
                state.incomingRevealFrameOverridesByWindowID[wid] = rect
            }
        }
    }

    public func parkedOriginalFrame(for windowID: WindowID) -> PersistedRect? {
        lock.withLock { $0.parkedFramesByWindowID[windowID] }
    }

    public func hasAnyParkedWindow(forPID pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return lock.withLock { state in
            state.parkedFramesByWindowID.keys.contains { state.windowToPID[$0] == pid }
        }
    }

    /// Pre-parks eligible outgoing Stage windows in parallel across distinct PIDs under one shared
    /// timeout deadline so Stage departure avoids per-window serial `@MainActor` blocking (`P1-2`).
    public func preParkOutgoingWindowsBatch(
        _ targets: [(windowID: WindowID, originalFrame: PersistedRect?)],
        totalTimeout: DispatchTimeInterval = .milliseconds(55)
    ) {
        guard !targets.isEmpty, let liveParker = frameParker as? LiveWindowFrameParker else {
            return
        }
        let preFetchedFrames: [WindowID: CGRect]? = liveParker.usesLiveWindowServerLookup
            ? LiveWindowFrameParker.liveWindowServerFramesLookup(targets.map(\.windowID))
            : nil
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let driver = self.appVisibilityDriver
        var eligible: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect, expectedEpoch: UInt64)] = []
        var alreadyParked: [(windowID: WindowID, originalFrame: PersistedRect, expectedEpoch: UInt64)] = []
        var visibilityByPID: [pid_t: AppVisibilityStatus] = [:]
        for item in targets {
            guard let pid = resolvePID(for: item.windowID), pid > 0, pid != selfPID else { continue }
            let snapshot = lock.withLock { state -> (Bool, Bool, PersistedRect?, UInt64) in
                let shares = state.incomingWindowIDs.contains { $0 != item.windowID && state.windowToPID[$0] == pid }
                let immune = state.appHideImmuneWindowIDs.contains(item.windowID)
                let saved = state.parkedFramesByWindowID[item.windowID]
                let epoch = state.actionEpochByWindowID[item.windowID] ?? 0
                return (shares, immune, saved, epoch)
            }
            guard !snapshot.0 && !snapshot.1 else { continue }
            let status: AppVisibilityStatus
            if let cached = visibilityByPID[pid] {
                status = cached
            } else {
                status = Self.performOnMainSync { driver.visibilityStatus(for: pid) }
                visibilityByPID[pid] = status
            }
            guard status == .visible else { continue }
            let mainProvidedFrame: PersistedRect? = originalFrameProvider.flatMap { provider in
                guard Thread.isMainThread else { return nil }
                return MainActor.assumeIsolated { provider(item.windowID) }
            }
            let cleanMain = mainProvidedFrame.flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
            let cleanFallback = item.originalFrame.flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
            let preFetchedFrame = preFetchedFrames?[item.windowID]
            let originalToSave: PersistedRect? = snapshot.2 ?? cleanMain ?? cleanFallback ?? {
                if let preFetchedFrame,
                   !preFetchedFrame.isNull,
                   preFetchedFrame.width > 0,
                   preFetchedFrame.height > 0 {
                    return liveParker.isFrameCornerParked(preFetchedFrame) ? nil : PersistedRect(preFetchedFrame)
                }
                if preFetchedFrames != nil {
                    return nil
                }
                return liveParker.readFrame(of: item.windowID).flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
            }()
            guard let originalToSave else { continue }
            let isAlreadyParked: Bool
            if preFetchedFrames != nil {
                if let preFetchedFrame {
                    isAlreadyParked = liveParker.isWindowAlreadyCornerParked(
                        item.windowID,
                        preFetchedFrame: preFetchedFrame
                    )
                } else {
                    isAlreadyParked = false
                }
            } else {
                isAlreadyParked = liveParker.isWindowAlreadyCornerParkedInWindowServer(item.windowID)
            }
            if isAlreadyParked {
                alreadyParked.append((item.windowID, originalToSave, snapshot.3))
                continue
            }
            eligible.append((item.windowID, pid, originalToSave, snapshot.3))
        }
        if !alreadyParked.isEmpty {
            let skippedItems = alreadyParked
            lock.withLock { state in
                for item in skippedItems {
                    guard (state.actionEpochByWindowID[item.windowID] ?? 0) == item.expectedEpoch else { continue }
                    state.parkedFramesByWindowID[item.windowID] = item.originalFrame
                    state.preParkedInTransitionByWindowID[item.windowID] = (true, item.originalFrame)
                }
            }
        }
        guard !eligible.isEmpty else { return }

        let groupedByPID = Dictionary(grouping: eligible, by: \.pid)
        let outcomesBox = OSAllocatedUnfairLock<[WindowID: LiveWindowFrameParker.PreHideParkOutcome]>(initialState: [:])
        let group = DispatchGroup()
        for (_, pidItems) in groupedByPID {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                for item in pidItems {
                    let rejectedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
                    let outcome = liveParker.parkOffscreenBeforeHideOutcome(
                        windowID: item.windowID,
                        pid: item.pid,
                        originalFrame: item.originalFrame,
                        avoidAdjacentDisplaySpill: true,
                        timeout: totalTimeout,
                        onRejectedByClamp: { _, _ in
                            rejectedLock.withLock { $0 = true }
                        }
                    )
                    let finalOutcome: LiveWindowFrameParker.PreHideParkOutcome = rejectedLock.withLock { $0 } ? .rejectedByClamp : outcome
                    outcomesBox.withLock { $0[item.windowID] = finalOutcome }
                }
            }
        }
        _ = group.wait(timeout: .now() + totalTimeout)
        let eligibleItems = eligible
        let outcomes = outcomesBox.withLock { $0 }
        lock.withLock { state in
            for item in eligibleItems {
                guard (state.actionEpochByWindowID[item.windowID] ?? 0) == item.expectedEpoch else { continue }
                let outcome = outcomes[item.windowID] ?? .timedOut
                switch outcome {
                case .parked:
                    state.parkedFramesByWindowID[item.windowID] = item.originalFrame
                    state.preParkedInTransitionByWindowID[item.windowID] = (true, item.originalFrame)
                case .timedOut:
                    // In-flight setWindowFrame may finish after deadline; preserve originalFrame for restore.
                    state.parkedFramesByWindowID[item.windowID] = item.originalFrame
                    state.preParkedInTransitionByWindowID[item.windowID] = (false, item.originalFrame)
                case .rejectedByClamp:
                    state.parkedFramesByWindowID.removeValue(forKey: item.windowID)
                    state.preParkedInTransitionByWindowID[item.windowID] = (false, item.originalFrame)
                case .skipped:
                    state.preParkedInTransitionByWindowID[item.windowID] = (false, nil)
                }
            }
        }
    }

    public func cancelPendingFrameRestores(for windowIDs: Set<WindowID>) {
        guard !windowIDs.isEmpty else { return }
        let tasksToCancel = lock.withLock { state -> [Task<Void, Never>] in
            var tasks: [Task<Void, Never>] = []
            for wid in windowIDs {
                state.frameRestoreRevisionByWindowID[wid] = (state.frameRestoreRevisionByWindowID[wid] ?? 0) &+ 1
                if let task = state.pendingRestoreTasksByWindowID.removeValue(forKey: wid) {
                    tasks.append(task)
                }
            }
            return tasks
        }
        for task in tasksToCancel {
            task.cancel()
        }
    }

    /// Restores pre-parked incoming Stage windows strictly BEFORE `NSRunningApplication.unhide()`
    /// so returning windows regain their original geometry before becoming visible, clearing
    /// succeeded entries from `parkedFramesByWindowID` to avoid duplicate restores in `unminiaturize`.
    /// Must stay synchronous because the caller unhides synchronously right after; bounded to 65ms total
    /// (parallel per PID, position-only AX when size is unchanged) to limit main-thread latency.
    public func restorePreParkedIncomingWindowsBatch(
        _ windowIDs: Set<WindowID>,
        targetFrameOverrides: [WindowID: PersistedRect] = [:],
        totalTimeout: DispatchTimeInterval = .milliseconds(65)
    ) {
        guard !windowIDs.isEmpty, let liveParker = frameParker as? LiveWindowFrameParker else {
            return
        }
        let batch: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)] = lock.withLock { state in
            windowIDs.compactMap { wid in
                guard let frame = state.parkedFramesByWindowID[wid],
                      let pid = state.windowToPID[wid],
                      pid > 0 else {
                    return nil
                }
                let targetFrame = targetFrameOverrides[wid]
                    ?? state.incomingRevealFrameOverridesByWindowID[wid]
                    ?? frame
                return (windowID: wid, pid: pid, originalFrame: targetFrame)
            }
        }
        guard !batch.isEmpty else { return }
        let results = liveParker.restoreFramesBatchSynchronously(batch, totalTimeout: totalTimeout)
        let restoredIDs = results.compactMap { $0.value ? $0.key : nil }
        guard !restoredIDs.isEmpty else { return }
        let tasksToCancel = lock.withLock { state -> [Task<Void, Never>] in
            var cancelled: [Task<Void, Never>] = []
            for wid in restoredIDs {
                state.parkedFramesByWindowID.removeValue(forKey: wid)
                state.preParkedInTransitionByWindowID.removeValue(forKey: wid)
                state.incomingRevealFrameOverridesByWindowID.removeValue(forKey: wid)
                state.frameRestoreRevisionByWindowID[wid] = (state.frameRestoreRevisionByWindowID[wid] ?? 0) &+ 1
                if let task = state.pendingRestoreTasksByWindowID.removeValue(forKey: wid) {
                    cancelled.append(task)
                }
            }
            return cancelled
        }
        for task in tasksToCancel {
            task.cancel()
        }
    }

    /// Synchronously restores pre-parked Stage-departure frames without unhiding their processes
    /// (used on `.keepCurrentLayout` quit so macOS never persists off-screen saved positions).
    @discardableResult
    public func restorePreParkedFramesSynchronouslyWithoutUnhiding(
        totalTimeout: DispatchTimeInterval = .milliseconds(600)
    ) -> [WindowID: Bool] {
        guard let liveParker = frameParker as? LiveWindowFrameParker else {
            return [:]
        }
        let batch: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)] = lock.withLock { state in
            state.parkedFramesByWindowID.compactMap { wid, frame in
                guard let pid = state.windowToPID[wid], pid > 0 else { return nil }
                return (windowID: wid, pid: pid, originalFrame: frame)
            }
        }
        guard !batch.isEmpty else { return [:] }
        let results = liveParker.restoreFramesBatchSynchronously(batch, totalTimeout: totalTimeout)
        let restoredIDs = results.compactMap { $0.value ? $0.key : nil }
        if !restoredIDs.isEmpty {
            lock.withLock { state in
                for wid in restoredIDs {
                    state.parkedFramesByWindowID.removeValue(forKey: wid)
                    state.preParkedInTransitionByWindowID.removeValue(forKey: wid)
                }
            }
        }
        return results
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
        let cancelledTasks = lock.withLock { state -> [Task<Void, Never>] in
            var tasks: [Task<Void, Never>] = []
            for wid in windowIDs {
                state.incomingWindowIDs.remove(wid)
                state.minimizedWindows.remove(wid)
                state.parkedFramesByWindowID.removeValue(forKey: wid)
                state.incomingRevealFrameOverridesByWindowID.removeValue(forKey: wid)
                state.appHideImmuneWindowIDs.remove(wid)
                state.recentlyUnminimizedUptimeByWindowID.removeValue(forKey: wid)
                state.actionEpochByWindowID.removeValue(forKey: wid)
                state.frameRestoreRevisionByWindowID.removeValue(forKey: wid)
                if let task = state.pendingRestoreTasksByWindowID.removeValue(forKey: wid) {
                    tasks.append(task)
                }
                if let hideTask = state.pendingHideRetryTasksByWindowID.removeValue(forKey: wid) {
                    tasks.append(hideTask)
                }
                if let pid = state.windowToPID.removeValue(forKey: wid) {
                    if state.pendingDeclinedHideByPID[pid]?.windowID == wid {
                        state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                    }
                    state.hiddenWindowsByPID[pid]?.remove(wid)
                    if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                        state.hiddenWindowsByPID.removeValue(forKey: pid)
                        state.hiddenPIDs.remove(pid)
                    }
                }
            }
            return tasks
        }
        for task in cancelledTasks {
            task.cancel()
        }
    }

    public func miniaturize(windowID: WindowID) -> Bool {
        miniaturize(windowID: windowID, fallbackOriginalFrame: nil)
    }

    public func miniaturize(windowID: WindowID, fallbackOriginalFrame: PersistedRect?) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        guard let pid = resolvePID(for: windowID), pid > 0, pid != selfPID else {
            return true
        }

        // Always advance action epoch and cancel any delayed unminiaturize/hide-retry task BEFORE hiding so rapid
        // A -> B -> C switches can never let a stale B task fire while Stage C is active.
        let (incomingCopy, pidMapCopy, taskToCancel, retryTaskToCancel, expectedEpoch, knownImmuneToAppHide, prefersEdgePark) = lock.withLock { state -> (Set<WindowID>, [WindowID: pid_t], Task<Void, Never>?, Task<Void, Never>?, UInt64, Bool, Bool) in
            let nextEpoch = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = nextEpoch
            state.recentlyUnminimizedUptimeByWindowID.removeValue(forKey: windowID)
            let cancelledRestore = state.pendingRestoreTasksByWindowID.removeValue(forKey: windowID)
            let cancelledHideRetry = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
            if state.pendingDeclinedHideByPID[pid]?.windowID == windowID {
                state.pendingDeclinedHideByPID.removeValue(forKey: pid)
            }
            return (
                state.incomingWindowIDs,
                state.windowToPID,
                cancelledRestore,
                cancelledHideRetry,
                nextEpoch,
                state.appHideImmuneWindowIDs.contains(windowID),
                state.preferEdgeParkOverAppHide
            )
        }
        taskToCancel?.cancel()
        retryTaskToCancel?.cancel()

        var attemptedEdgePark = false
        if prefersEdgePark && frameParker != nil {
            attemptedEdgePark = true
            if hideSingleWindowViaParkOrMinimize(
                windowID: windowID,
                pid: pid,
                fallbackOriginalFrame: fallbackOriginalFrame,
                allowOutgoingRetryOnClampReject: true,
                allowAXMinimizeFallback: false,
                expectedEpoch: expectedEpoch,
                returnFalseIfUnparked: true
            ) {
                return true
            }
        }

        let sharesAppWithIncomingStage = incomingCopy.contains { otherID in
            otherID != windowID && pidMapCopy[otherID] == pid
        }

        if !sharesAppWithIncomingStage && !knownImmuneToAppHide {
            enum HideOutcome: Sendable {
                case nonRegularOrTerminated
                case alreadyHidden
                case newlyHidden
                case declined
            }

            let driver = self.appVisibilityDriver
            let preParkResult: (didPrePark: Bool, originalFrame: PersistedRect?) = {
                guard self.preParkBeforeAppHide else {
                    return (false, nil)
                }
                if let cachedBatch = lock.withLock({ $0.preParkedInTransitionByWindowID.removeValue(forKey: windowID) }) {
                    return cachedBatch
                }
                guard let liveParker = frameParker as? LiveWindowFrameParker else {
                    return (false, nil)
                }
                let status = Self.performOnMainSync { driver.visibilityStatus(for: pid) }
                guard status == .visible else {
                    return (false, nil)
                }
                let mainProvidedFrame: PersistedRect? = originalFrameProvider.flatMap { provider in
                    guard Thread.isMainThread else { return nil }
                    return MainActor.assumeIsolated { provider(windowID) }
                }
                let cleanMainProvided = mainProvidedFrame.flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
                let cleanFallback = fallbackOriginalFrame.flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
                let cleanLive: PersistedRect? = (cleanMainProvided == nil && cleanFallback == nil)
                    ? liveParker.readFrame(of: windowID).flatMap { liveParker.isFrameCornerParked($0.cgRect) ? nil : $0 }
                    : nil
                guard let originalToSave = lock.withLock({ $0.parkedFramesByWindowID[windowID] })
                    ?? cleanMainProvided
                    ?? cleanFallback
                    ?? cleanLive else {
                    return (false, nil)
                }
                let rejectedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
                let outcome = liveParker.parkOffscreenBeforeHideOutcome(
                    windowID: windowID,
                    pid: pid,
                    originalFrame: originalToSave,
                    avoidAdjacentDisplaySpill: true,
                    timeout: .milliseconds(60),
                    onRejectedByClamp: { _, _ in
                        rejectedLock.withLock { $0 = true }
                    }
                )
                let effectiveOutcome: LiveWindowFrameParker.PreHideParkOutcome = rejectedLock.withLock { $0 } ? .rejectedByClamp : outcome
                switch effectiveOutcome {
                case .parked:
                    lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.parkedFramesByWindowID[windowID] = originalToSave
                        }
                    }
                    return (true, originalToSave)
                case .timedOut:
                    // Keep original frame because the in-flight park IPC may still complete after timeout.
                    lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.parkedFramesByWindowID[windowID] = originalToSave
                        }
                    }
                    return (false, originalToSave)
                case .rejectedByClamp:
                    lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.parkedFramesByWindowID.removeValue(forKey: windowID)
                        }
                    }
                    return (false, originalToSave)
                case .skipped:
                    return (false, nil)
                }
            }()
            let hideResult = Self.performOnMainSync { () -> (outcome: HideOutcome, hasLiveApp: Bool) in
                let hasLiveApp = (NSApp != nil)
                switch driver.visibilityStatus(for: pid) {
                case .notRunningOrNonRegular:
                    return (.nonRegularOrTerminated, hasLiveApp)
                case .hidden:
                    return (.alreadyHidden, hasLiveApp)
                case .visible:
                    return (driver.hideApplication(pid: pid) ? .newlyHidden : .declined, hasLiveApp)
                }
            }
            if hideResult.outcome == .nonRegularOrTerminated, preParkResult.didPrePark {
                lock.withLock { _ = $0.parkedFramesByWindowID.removeValue(forKey: windowID) }
                if let orig = preParkResult.originalFrame, let liveParker = frameParker as? LiveWindowFrameParker {
                    _ = liveParker.restoreFrame(windowID: windowID, pid: pid, originalFrame: orig)
                }
            }

            switch hideResult.outcome {
            case .nonRegularOrTerminated:
                return true
            case .alreadyHidden:
                if isWindowStillOnScreenInWindowServer(windowID, hasLiveApp: hideResult.hasLiveApp) {
                    lock.withLock { _ = $0.appHideImmuneWindowIDs.insert(windowID) }
                    OpenStageLog.stage.info(
                        "Window \(windowID.rawValue) (pid \(pid)) ignored NSRunningApplication.hide(); falling back to per-window hide."
                    )
                    break
                }
                markPIDHidden(pid, windowID: windowID)
                return true
            case .newlyHidden:
                markPIDHidden(pid, windowID: windowID)
                if onScreenWindowChecker != nil || (axClient is LiveAXClient && hideResult.hasLiveApp) {
                    let preResolvedOriginalFrame = resolveFallbackOriginalFrame(
                        windowID: windowID,
                        explicitFallback: fallbackOriginalFrame
                    )
                    schedulePostHideOnScreenVerification(
                        windowID: windowID,
                        pid: pid,
                        expectedEpoch: expectedEpoch,
                        fallbackOriginalFrame: preResolvedOriginalFrame,
                        hasLiveApp: hideResult.hasLiveApp
                    )
                }
                return true
            case .declined:
                if frameParker != nil, axClient.isProcessTrusted() {
                    if !shouldRouteAXAsynchronously {
                        let axHid: Bool
                        do {
                            try axClient.setApplicationHidden(true, pid: pid)
                            axHid = true
                        } catch {
                            axHid = false
                        }
                        let driverNowHidden = Self.performOnMainSync {
                            driver.visibilityStatus(for: pid) == .hidden || driver.hideApplication(pid: pid)
                        }
                        if axHid || driverNowHidden {
                            markPIDHidden(pid, windowID: windowID)
                            return true
                        }
                    } else {
                        let preResolvedOriginalFrame = resolveFallbackOriginalFrame(
                            windowID: windowID,
                            explicitFallback: fallbackOriginalFrame
                        )
                        scheduleDeclinedHideAXAndRetry(
                            windowID: windowID,
                            pid: pid,
                            expectedEpoch: expectedEpoch,
                            fallbackOriginalFrame: preResolvedOriginalFrame
                        )
                        return true
                    }
                }
                // Fall through cleanly to per-window park/minimize without stealing activation or spinning RunLoop.
                break
            }
        }

        let isImmuneToAppHide = lock.withLock { $0.appHideImmuneWindowIDs.contains(windowID) }

        // Same app owns windows in both stages (or app.hide() declined / ignored):
        // Prefer instant off-screen corner parking (`positionHidden`) to avoid macOS Dock minimize animations under SIP;
        // fall back to `kAXMinimizedAttribute` when no frame parker is configured OR when `app.hide()` proved immune.
        if attemptedEdgePark && !isImmuneToAppHide {
            if !sharesAppWithIncomingStage {
                OpenStageLog.stage.warning("Could not hide outgoing-only window \(windowID.rawValue) (pid \(pid)); continuing stage switch without rollback.")
                return true
            }
            return false
        }

        if hideSingleWindowViaParkOrMinimize(
            windowID: windowID,
            pid: pid,
            fallbackOriginalFrame: fallbackOriginalFrame,
            allowAXMinimizeFallback: isImmuneToAppHide,
            expectedEpoch: expectedEpoch
        ) {
            return true
        }

        if !sharesAppWithIncomingStage {
            OpenStageLog.stage.warning("Could not hide outgoing-only window \(windowID.rawValue) (pid \(pid)); continuing stage switch without rollback.")
            return true
        }
        return false
    }

    private func hideSingleWindowViaParkOrMinimize(
        windowID: WindowID,
        pid: pid_t,
        fallbackOriginalFrame: PersistedRect? = nil,
        allowOutgoingRetryOnClampReject: Bool = false,
        allowAXMinimizeFallback: Bool = false,
        expectedEpoch: UInt64? = nil,
        returnFalseIfUnparked: Bool = false
    ) -> Bool {
        if let frameParker {
            if let expectedEpoch {
                let stillEligible = lock.withLock { state in
                    state.actionEpochByWindowID[windowID] == expectedEpoch
                        && !state.incomingWindowIDs.contains(windowID)
                }
                guard stillEligible else {
                    return true
                }
            }
            if !allowAXMinimizeFallback,
               let liveParker = frameParker as? LiveWindowFrameParker,
               liveParker.isWindowTrackedAsParkedOrRolledBack(windowID) {
                let alreadyPreParked = lock.withLock { state -> Bool in
                    if let expectedEpoch, state.actionEpochByWindowID[windowID] != expectedEpoch {
                        return false
                    }
                    guard state.parkedFramesByWindowID[windowID] != nil else {
                        return false
                    }
                    state.minimizedWindows.remove(windowID)
                    state.hiddenWindowsByPID[pid]?.remove(windowID)
                    if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                        state.hiddenWindowsByPID.removeValue(forKey: pid)
                        state.hiddenPIDs.remove(pid)
                    }
                    return true
                }
                if alreadyPreParked {
                    return true
                }
            }
            let mainProvidedFrame: PersistedRect? = originalFrameProvider.flatMap { provider in
                guard Thread.isMainThread else { return nil }
                return MainActor.assumeIsolated { provider(windowID) }
            }
            let liveParker = frameParker as? LiveWindowFrameParker
            let readLiveFrame = frameParker.readFrame(of: windowID)
            let cleanMainProvided = mainProvidedFrame.flatMap { rect in
                (liveParker?.isFrameCornerParked(rect.cgRect) == true) ? nil : rect
            }
            let cleanFallback = fallbackOriginalFrame.flatMap { rect in
                (liveParker?.isFrameCornerParked(rect.cgRect) == true) ? nil : rect
            }
            let preferredNonLive = cleanMainProvided ?? cleanFallback
            let cleanLiveFrame: PersistedRect? = {
                guard let readLiveFrame else { return nil }
                if let liveParker {
                    if liveParker.isFrameCornerParked(readLiveFrame.cgRect) {
                        return nil
                    }
                    if liveParker.isFrameClampedToBottomRightCorner(readLiveFrame.cgRect),
                       let preferredNonLive,
                       !liveParker.isFrameClampedToBottomRightCorner(preferredNonLive.cgRect) {
                        return nil
                    }
                }
                return readLiveFrame
            }()
            let epochSnapshot = lock.withLock { state -> UInt64 in
                state.actionEpochByWindowID[windowID] ?? 0
            }
            let capturedOriginalFrame = lock.withLock { $0.parkedFramesByWindowID[windowID] }
                ?? cleanMainProvided
                ?? cleanFallback
                ?? cleanLiveFrame
                ?? mainProvidedFrame
                ?? fallbackOriginalFrame
                ?? readLiveFrame
            var wasRejectedByClamp = false
            if let capturedOriginalFrame {
                let rejectedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
                let parked: Bool
                if let liveParker {
                    let driver = self.appVisibilityDriver
                    let client = self.axClient
                    parked = liveParker.parkOffscreen(
                        windowID: windowID,
                        pid: pid,
                        originalFrame: capturedOriginalFrame,
                        avoidAdjacentDisplaySpill: true,
                        onRejectedByClamp: { [weak self] rejectedWID, rejectedPID in
                            guard let self else {
                                rejectedLock.withLock { $0 = true }
                                return
                            }
                            enum RejectFollowUp {
                                case none
                                case retryAppHide
                                case axMinimizeFallback
                            }
                            let followUp = self.lock.withLock { state -> RejectFollowUp in
                                rejectedLock.withLock { $0 = true }
                                guard (state.actionEpochByWindowID[rejectedWID] ?? 0) == epochSnapshot else {
                                    return .none
                                }
                                state.parkedFramesByWindowID.removeValue(forKey: rejectedWID)
                                if allowAXMinimizeFallback && !state.incomingWindowIDs.contains(rejectedWID) {
                                    return .axMinimizeFallback
                                }
                                guard allowOutgoingRetryOnClampReject,
                                      Self.shouldAllowClampHideRetry(
                                          state: state,
                                          rejectedWID: rejectedWID,
                                          rejectedPID: rejectedPID,
                                          expectedEpoch: epochSnapshot
                                      ) else {
                                    return .none
                                }
                                return .retryAppHide
                            }
                            switch followUp {
                            case .none:
                                break
                            case .axMinimizeFallback:
                                if self.shouldRouteAXAsynchronously {
                                    _ = self.applyAXMinimizeFallback(
                                        windowID: rejectedWID,
                                        pid: rejectedPID,
                                        expectedEpoch: epochSnapshot
                                    )
                                }
                            case .retryAppHide:
                                let isRetryStillValid: @Sendable () -> Bool = { [weak self] in
                                    guard let self else { return false }
                                    return self.lock.withLock { state in
                                        Self.shouldAllowClampHideRetry(
                                            state: state,
                                            rejectedWID: rejectedWID,
                                            rejectedPID: rejectedPID,
                                            expectedEpoch: epochSnapshot
                                        )
                                    }
                                }
                                let performMainHideAndVerify: @MainActor @Sendable () -> Void = { [weak self] in
                                    guard let self, isRetryStillValid() else { return }
                                    let status = driver.visibilityStatus(for: rejectedPID)
                                    guard status != .notRunningOrNonRegular else { return }
                                    if status == .hidden || driver.hideApplication(pid: rejectedPID) {
                                        self.markPIDHidden(rejectedPID, windowID: rejectedWID)
                                        if self.onScreenWindowChecker != nil || self.axClient is LiveAXClient {
                                            self.schedulePostHideOnScreenVerification(
                                                windowID: rejectedWID,
                                                pid: rejectedPID,
                                                expectedEpoch: epochSnapshot,
                                                fallbackOriginalFrame: capturedOriginalFrame,
                                                hasLiveApp: true
                                            )
                                        }
                                    } else {
                                        self.scheduleDeclinedHideAXAndRetry(
                                            windowID: rejectedWID,
                                            pid: rejectedPID,
                                            expectedEpoch: epochSnapshot,
                                            fallbackOriginalFrame: capturedOriginalFrame
                                        )
                                    }
                                }
                                if Thread.isMainThread {
                                    MainActor.assumeIsolated { performMainHideAndVerify() }
                                } else {
                                    DispatchQueue.main.async {
                                        MainActor.assumeIsolated { performMainHideAndVerify() }
                                    }
                                }
                                if isRetryStillValid() && client.isProcessTrusted() {
                                    try? client.setApplicationHidden(true, pid: rejectedPID)
                                }
                            }
                        }
                    )
                } else {
                    parked = frameParker.parkOffscreen(windowID: windowID, originalFrame: capturedOriginalFrame)
                }
                let rejected = rejectedLock.withLock { $0 }
                wasRejectedByClamp = rejected
                if parked {
                    let didRecordPark = lock.withLock { state -> Bool in
                        guard !rejected else {
                            return false
                        }
                        if let expectedEpoch, state.actionEpochByWindowID[windowID] != expectedEpoch {
                            return false
                        }
                        state.parkedFramesByWindowID[windowID] = capturedOriginalFrame
                        state.minimizedWindows.remove(windowID)
                        state.hiddenWindowsByPID[pid]?.remove(windowID)
                        if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                            state.hiddenWindowsByPID.removeValue(forKey: pid)
                            state.hiddenPIDs.remove(pid)
                        }
                        return true
                    }
                    if didRecordPark {
                        return true
                    }
                }
            }
            if allowAXMinimizeFallback {
                return applyAXMinimizeFallback(windowID: windowID, pid: pid, expectedEpoch: expectedEpoch)
            }
            if returnFalseIfUnparked && !wasRejectedByClamp {
                return false
            }
            // Zero Dock occupation rule: when frameParker is present (live macOS runtime),
            // never minimize Stage windows into the Dock even if offscreen parking could not complete.
            OpenStageLog.stage.debug("Zero-Dock hide skipped AXMinimize for window \(windowID.rawValue) (pid \(pid)).")
            return true
        }

        return applyAXMinimizeFallback(windowID: windowID, pid: pid, expectedEpoch: expectedEpoch)
    }

    private func applyAXMinimizeFallback(
        windowID: WindowID,
        pid: pid_t,
        expectedEpoch: UInt64?
    ) -> Bool {
        guard axClient.isProcessTrusted() else {
            return false
        }
        if shouldRouteAXAsynchronously {
            let assignedEpoch = lock.withLock { state -> UInt64? in
                if let expectedEpoch, state.actionEpochByWindowID[windowID] != expectedEpoch {
                    return nil
                }
                let next = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.actionEpochByWindowID[windowID] = next
                state.minimizedWindows.insert(windowID)
                state.hiddenWindowsByPID[pid]?.remove(windowID)
                if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                    state.hiddenWindowsByPID.removeValue(forKey: pid)
                    state.hiddenPIDs.remove(pid)
                }
                return next
            }
            guard let assignedEpoch else {
                return true
            }
            dispatchAX(for: pid) { [weak self, axClient] in
                guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == assignedEpoch else {
                    return
                }
                do {
                    try axClient.setMinimized(true, pid: pid, windowID: windowID)
                } catch {
                    OpenStageLog.stage.debug("Async AX minimize fallback failed for window \(windowID.rawValue): \(error.localizedDescription)")
                    self?.lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == assignedEpoch {
                            _ = state.minimizedWindows.remove(windowID)
                        }
                    }
                }
            }
            return true
        }
        let epochStillValid = lock.withLock { state -> Bool in
            if let expectedEpoch, state.actionEpochByWindowID[windowID] != expectedEpoch {
                return false
            }
            return true
        }
        guard epochStillValid else {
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
                    state.hiddenPIDs.remove(pid)
                }
            }
            return true
        } catch {
            OpenStageLog.stage.debug("AX minimize fallback failed for window \(windowID.rawValue): \(error.localizedDescription)")
            return false
        }
    }

    private func isWindowStillOnScreenInWindowServer(_ windowID: WindowID, hasLiveApp: Bool) -> Bool {
        if let onScreenWindowChecker {
            return onScreenWindowChecker(windowID)
        }
        guard hasLiveApp,
              axClient is LiveAXClient,
              let list = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  number == windowID.rawValue else {
                continue
            }
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            var rect = CGRect.zero
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
                _ = CGRectMakeWithDictionaryRepresentation(boundsDict, &rect)
            }
            if isOnscreen && alpha >= 0.05 && rect.width >= 80 && rect.height >= 60 {
                return true
            }
        }
        return false
    }

    private func schedulePostHideOnScreenVerification(
        windowID: WindowID,
        pid: pid_t,
        expectedEpoch: UInt64,
        fallbackOriginalFrame: PersistedRect?,
        hasLiveApp: Bool
    ) {
        let verifyDelayMs = lock.withLock { max(0, $0.postHideVerifyDelayMs) }
        let driver = self.appVisibilityDriver
        let verifyTask = Task.detached(priority: .userInitiated) { [weak self] in
            if verifyDelayMs > 0 {
                try? await Task.sleep(for: .milliseconds(verifyDelayMs))
            }
            guard let self, !Task.isCancelled else { return }
            let stillPendingHide = self.lock.withLock { state -> Bool in
                state.actionEpochByWindowID[windowID] == expectedEpoch
                    && state.hiddenPIDs.contains(pid)
                    && !state.incomingWindowIDs.contains(windowID)
            }
            guard stillPendingHide else { return }

            let appStatus = await MainActor.run { driver.visibilityStatus(for: pid) }
            guard appStatus == .hidden,
                  self.isWindowStillOnScreenInWindowServer(windowID, hasLiveApp: hasLiveApp) else {
                self.lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        _ = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                    }
                }
                return
            }

            let canEscalate = self.lock.withLock { state -> Bool in
                guard state.actionEpochByWindowID[windowID] == expectedEpoch,
                      state.hiddenPIDs.contains(pid),
                      !state.incomingWindowIDs.contains(windowID) else {
                    return false
                }
                _ = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                state.appHideImmuneWindowIDs.insert(windowID)
                return true
            }
            guard canEscalate else { return }
            OpenStageLog.stage.info(
                "Window \(windowID.rawValue) (pid \(pid)) remained onscreen despite app.isHidden == true; escalating to per-window park/AXMinimize fallback."
            )
            _ = self.hideSingleWindowViaParkOrMinimize(
                windowID: windowID,
                pid: pid,
                fallbackOriginalFrame: fallbackOriginalFrame,
                allowAXMinimizeFallback: true,
                expectedEpoch: expectedEpoch
            )
        }
        let previousTask = lock.withLock { state -> Task<Void, Never>? in
            guard state.actionEpochByWindowID[windowID] == expectedEpoch else {
                return verifyTask
            }
            let prev = state.pendingHideRetryTasksByWindowID[windowID]
            state.pendingHideRetryTasksByWindowID[windowID] = verifyTask
            return prev
        }
        previousTask?.cancel()
    }

    public func unminiaturize(windowID: WindowID) -> Bool {
        unminiaturize(windowID: windowID, fallbackOriginalFrame: nil)
    }

    /// Releases stash-ownership tracking for a window hidden via process-level `app.hide()`
    /// (including windows pre-parked off-screen prior to `app.hide()`) WITHOUT waking or unhiding
    /// the application process, returning its recorded `parkedOriginalFrame` when present.
    public func releaseAppHiddenWindowWithoutUnhidingWithFrame(
        windowID: WindowID
    ) -> (pid: pid_t, parkedOriginalFrame: PersistedRect?)? {
        guard let pid = resolvePID(for: windowID), pid > 0 else {
            return nil
        }
        let driver = self.appVisibilityDriver
        let isCurrentlyHidden = Self.performOnMainSync {
            driver.visibilityStatus(for: pid) == .hidden
        }
        guard isCurrentlyHidden else {
            return nil
        }
        let (released, parkedFrame, priorRestoreTask, priorHideRetryTask) = lock.withLock {
            state -> (Bool, PersistedRect?, Task<Void, Never>?, Task<Void, Never>?) in
            guard !state.minimizedWindows.contains(windowID),
                  state.hiddenWindowsByPID[pid]?.contains(windowID) == true else {
                return (false, nil, nil, nil)
            }
            let poppedParked = state.parkedFramesByWindowID.removeValue(forKey: windowID)
            state.actionEpochByWindowID[windowID] = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            let prevRestore = state.pendingRestoreTasksByWindowID.removeValue(forKey: windowID)
            let prevRetry = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
            state.hiddenWindowsByPID[pid]?.remove(windowID)
            if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                state.hiddenWindowsByPID.removeValue(forKey: pid)
                state.hiddenPIDs.remove(pid)
            }
            return (true, poppedParked, prevRestore, prevRetry)
        }
        guard released else {
            return nil
        }
        priorRestoreTask?.cancel()
        priorHideRetryTask?.cancel()
        return (pid, parkedFrame)
    }

    public func releaseAppHiddenWindowWithoutUnhiding(windowID: WindowID) -> pid_t? {
        releaseAppHiddenWindowWithoutUnhidingWithFrame(windowID: windowID)?.pid
    }

    internal func parkedFrameForTesting(_ windowID: WindowID) -> PersistedRect? {
        lock.withLock { $0.parkedFramesByWindowID[windowID] }
    }

    public func unminiaturize(windowID: WindowID, fallbackOriginalFrame: PersistedRect?) -> Bool {
        guard let pid = resolvePID(for: windowID), pid > 0 else {
            return true
        }

        let (wasMinimized, parkedFrame, overrideFrame, siblingsToHide, syncRestore, expectedEpoch, priorRestoreTask, priorHideRetryTask, wasTrackedHidden) = lock.withLock { state -> (Bool, PersistedRect?, PersistedRect?, [WindowID], Bool, UInt64, Task<Void, Never>?, Task<Void, Never>?, Bool) in
            let nextEpoch = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
            state.actionEpochByWindowID[windowID] = nextEpoch
            let prevTask = state.pendingRestoreTasksByWindowID.removeValue(forKey: windowID)
            let prevHideRetryTask = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
            let wasMin = state.minimizedWindows.remove(windowID) != nil
            if wasMin {
                state.recentlyUnminimizedUptimeByWindowID[windowID] = ProcessInfo.processInfo.systemUptime
            }
            let parked = state.parkedFramesByWindowID.removeValue(forKey: windowID)
            let revealOverride = state.incomingRevealFrameOverridesByWindowID.removeValue(forKey: windowID)
            let trackedHidden = state.hiddenPIDs.contains(pid)
                || (state.hiddenWindowsByPID[pid]?.contains(windowID) == true)
            state.hiddenWindowsByPID[pid]?.remove(windowID)
            if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                state.hiddenWindowsByPID.removeValue(forKey: pid)
            }
            let remainingHidden = state.hiddenWindowsByPID[pid] ?? []
            let siblings = remainingHidden.subtracting(state.incomingWindowIDs)
            if remainingHidden.isEmpty || siblings.isEmpty {
                state.hiddenPIDs.remove(pid)
            }
            return (wasMin, parked, revealOverride, siblings.sorted { $0.rawValue < $1.rawValue }, state.synchronousRestoreMode, nextEpoch, prevTask, prevHideRetryTask, trackedHidden)
        }
        priorRestoreTask?.cancel()
        priorHideRetryTask?.cancel()

        // P1-5: Restore parked geometry strictly BEFORE unhiding the owning application.
        let effectiveParkedTarget = overrideFrame ?? parkedFrame
        var restoredParkRect: PersistedRect?
        var parkRestoreSucceeded = true
        var didRestoreParkedBeforeUnhide = false
        if parkedFrame != nil, let effectiveParkedTarget, let liveParker = frameParker as? LiveWindowFrameParker {
            restoredParkRect = effectiveParkedTarget
            parkRestoreSucceeded = liveParker.restoreFrameBeforeUnhide(
                windowID: windowID,
                pid: pid,
                originalFrame: effectiveParkedTarget,
                timeout: .milliseconds(60)
            )
            didRestoreParkedBeforeUnhide = parkRestoreSucceeded
        }

        let driver = self.appVisibilityDriver
        let wasAppHidden = Self.performOnMainSync { () -> Bool in
            if driver.visibilityStatus(for: pid) == .hidden {
                _ = driver.unhideApplication(pid: pid)
                return true
            }
            return false
        }
        if (wasAppHidden || wasTrackedHidden) && axClient.isProcessTrusted() && shouldRouteAXAsynchronously {
            dispatchAX(for: pid) { [weak self, axClient] in
                guard let self else { return }
                let canUnhide = self.lock.withLock { state in
                    state.actionEpochByWindowID[windowID] == expectedEpoch
                        && !state.hiddenPIDs.contains(pid)
                }
                guard canUnhide else {
                    return
                }
                try? axClient.setApplicationHidden(false, pid: pid)
            }
        }

        for sibling in siblingsToHide {
            let siblingFallback = resolveFallbackOriginalFrame(windowID: sibling, explicitFallback: nil)
            _ = hideSingleWindowViaParkOrMinimize(
                windowID: sibling,
                pid: pid,
                fallbackOriginalFrame: siblingFallback
            )
        }

        lock.withLock { state in
            if (state.hiddenWindowsByPID[pid]?.isEmpty ?? true) {
                state.hiddenPIDs.remove(pid)
            }
        }

        let rawFallbackRect = resolveFallbackOriginalFrame(
            windowID: windowID,
            explicitFallback: fallbackOriginalFrame
        )
        let fallbackRect = overrideFrame ?? rawFallbackRect
        if let frameParker {
            let restoreWithParker: (PersistedRect) -> Bool = { rect in
                if let liveParker = frameParker as? LiveWindowFrameParker {
                    return liveParker.restoreFrame(windowID: windowID, pid: pid, originalFrame: rect)
                } else {
                    return frameParker.restoreFrame(windowID: windowID, originalFrame: rect)
                }
            }
            if let parkedFrame, let effectiveParkedTarget {
                if !didRestoreParkedBeforeUnhide {
                    restoredParkRect = effectiveParkedTarget
                    parkRestoreSucceeded = restoreWithParker(effectiveParkedTarget)
                    if !parkRestoreSucceeded {
                        // Preserve remembered frame on failure in both sync and async modes.
                        lock.withLock { state in
                            if state.actionEpochByWindowID[windowID] == expectedEpoch {
                                state.parkedFramesByWindowID[windowID] = parkedFrame
                            }
                        }
                    }
                }
            } else if let liveParker = frameParker as? LiveWindowFrameParker,
                      let liveFrame = frameParker.readFrame(of: windowID)?.cgRect {
                let needsBottomRightRescue = fallbackRect.map { recovery in
                    liveParker.isFrameClampedToBottomRightCorner(liveFrame)
                        && !liveParker.isFrameClampedToBottomRightCorner(recovery.cgRect)
                } ?? false
                if (liveParker.isFrameCornerParked(liveFrame) || needsBottomRightRescue),
                   let recoveryFrame = fallbackRect {
                    restoredParkRect = recoveryFrame
                    parkRestoreSucceeded = restoreWithParker(recoveryFrame)
                }
            }
        }

        if wasMinimized {
            guard axClient.isProcessTrusted() else {
                lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch {
                        state.minimizedWindows.insert(windowID)
                    }
                }
                return false
            }
            if syncRestore, let registry = axThreadRegistry {
                let semaphore = DispatchSemaphore(value: 0)
                let stateLock = self.lock
                let succeededBox = OSAllocatedUnfairLock(initialState: false)
                Task.detached(priority: .userInitiated) { [axClient] in
                    do {
                        let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                            guard stateLock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                                return false
                            }
                            try axClient.setMinimized(false, pid: pid, windowID: windowID)
                            return true
                        }
                        succeededBox.withLock { $0 = applied }
                    } catch {
                        succeededBox.withLock { $0 = false }
                    }
                    semaphore.signal()
                }
                let waitResult = semaphore.wait(timeout: .now() + .milliseconds(450))
                let unminimizedOK = (waitResult == .success) && succeededBox.withLock { $0 }
                if !unminimizedOK {
                    lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.minimizedWindows.insert(windowID)
                        }
                    }
                    return false
                }
            } else if shouldRouteAXAsynchronously {
                dispatchAX(for: pid) { [weak self, axClient] in
                    guard self?.lock.withLock({ $0.actionEpochByWindowID[windowID] }) == expectedEpoch else {
                        return
                    }
                    try? axClient.setMinimized(false, pid: pid, windowID: windowID)
                }
            } else {
                do {
                    try axClient.setMinimized(false, pid: pid, windowID: windowID)
                } catch {
                    lock.withLock { state in
                        if state.actionEpochByWindowID[windowID] == expectedEpoch {
                            state.minimizedWindows.insert(windowID)
                        }
                    }
                    return false
                }
            }
        } else if syncRestore && axClient.isProcessTrusted() {
            let probeAndUnminimize: @Sendable () throws -> Bool = { [axClient] in
                guard let snapshot = try axClient.readWindowSnapshot(pid: pid, windowID: windowID) else {
                    return true
                }
                if snapshot.isMinimized {
                    try axClient.setMinimized(false, pid: pid, windowID: windowID)
                }
                return true
            }
            if let registry = axThreadRegistry {
                let semaphore = DispatchSemaphore(value: 0)
                let succeededBox = OSAllocatedUnfairLock(initialState: false)
                Task.detached(priority: .userInitiated) {
                    do {
                        let ok = try await registry.schedule(for: pid) {
                            try probeAndUnminimize()
                        }
                        succeededBox.withLock { $0 = ok }
                    } catch {
                        succeededBox.withLock { $0 = false }
                    }
                    semaphore.signal()
                }
                let waitResult = semaphore.wait(timeout: .now() + .milliseconds(450))
                if waitResult != .success || !succeededBox.withLock({ $0 }) {
                    return false
                }
            } else {
                do {
                    _ = try probeAndUnminimize()
                } catch {
                    return false
                }
            }
        } else if axClient.isProcessTrusted() && shouldRouteAXAsynchronously {
            // Rescue windows left minimized on disk/Dock from earlier sessions, and re-apply parked-frame
            // recovery once an unhidden process finishes rebuilding its AX tree across bounded retries.
            let configuredUnhideDelays = lock.withLock { $0.unhideRestoreRetryDelaysMs }
            let retryDelaysMs: [Int] = (wasAppHidden || wasTrackedHidden || restoredParkRect != nil)
                ? (configuredUnhideDelays.isEmpty ? [140, 180, 280, 450] : configuredUnhideDelays)
                : (fallbackRect != nil ? [0, 140] : [0])
            let finalRestoredParkRect = restoredParkRect
            let fallbackRecoveryRect = fallbackRect
            let liveParkerForCheck = frameParker as? LiveWindowFrameParker
            let registry = axThreadRegistry
            let client = self.axClient
            let stateLock = self.lock
            let expectedFrameRestoreRevision = lock.withLock { $0.frameRestoreRevisionByWindowID[windowID] ?? 0 }
            let delayedTask = Task.detached(priority: .userInitiated) { [weak self] in
                enum StepOutcome: Sendable {
                    case completed
                    case retryNeeded
                }

                for delayMs in retryDelaysMs {
                    if delayMs > 0 {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                    }
                    guard !Task.isCancelled else { break }
                    let canContinue = stateLock.withLock { state in
                        state.actionEpochByWindowID[windowID] == expectedEpoch
                            && (state.frameRestoreRevisionByWindowID[windowID] ?? 0) == expectedFrameRestoreRevision
                            && !state.hiddenPIDs.contains(pid)
                    }
                    guard canContinue else { break }

                    let performStep: @Sendable () -> StepOutcome = {
                        let canApply = stateLock.withLock { state in
                            state.actionEpochByWindowID[windowID] == expectedEpoch
                                && (state.frameRestoreRevisionByWindowID[windowID] ?? 0) == expectedFrameRestoreRevision
                                && !state.hiddenPIDs.contains(pid)
                        }
                        guard canApply else {
                            return .completed
                        }
                        guard let snapshot = try? client.readWindowSnapshot(pid: pid, windowID: windowID) else {
                            return .retryNeeded
                        }
                        if snapshot.isMinimized {
                            try? client.setMinimized(false, pid: pid, windowID: windowID)
                        }
                        let targetRect: CGRect?
                        if let rect = finalRestoredParkRect {
                            targetRect = rect.cgRect
                        } else if let fallbackRecoveryRect, let liveParkerForCheck {
                            let isStuckParked = liveParkerForCheck.isFrameCornerParked(snapshot.frame)
                                || (liveParkerForCheck.isFrameClampedToBottomRightCorner(snapshot.frame)
                                    && !liveParkerForCheck.isFrameClampedToBottomRightCorner(fallbackRecoveryRect.cgRect))
                            targetRect = isStuckParked ? fallbackRecoveryRect.cgRect : nil
                        } else {
                            targetRect = nil
                        }
                        if let targetRect {
                            let needsMove = abs(snapshot.frame.origin.x - targetRect.origin.x) > 2.0
                                || abs(snapshot.frame.origin.y - targetRect.origin.y) > 2.0
                                || abs(snapshot.frame.width - targetRect.width) > 2.0
                                || abs(snapshot.frame.height - targetRect.height) > 2.0
                            if needsMove {
                                let stillCurrentBeforeWrite = stateLock.withLock { state in
                                    state.actionEpochByWindowID[windowID] == expectedEpoch
                                        && (state.frameRestoreRevisionByWindowID[windowID] ?? 0) == expectedFrameRestoreRevision
                                        && !state.hiddenPIDs.contains(pid)
                                }
                                guard stillCurrentBeforeWrite else {
                                    return .completed
                                }
                                guard let applied = try? client.setWindowFrame(targetRect, pid: pid, windowID: windowID) else {
                                    return .retryNeeded
                                }
                                let closeEnough = abs(applied.origin.x - targetRect.origin.x) <= 4.0
                                    && abs(applied.origin.y - targetRect.origin.y) <= 4.0
                                    && abs(applied.width - targetRect.width) <= 4.0
                                    && abs(applied.height - targetRect.height) <= 4.0
                                return closeEnough ? .completed : .retryNeeded
                            }
                        }
                        return .completed
                    }

                    let outcome: StepOutcome
                    if let registry {
                        do {
                            outcome = try await registry.schedule(for: pid) {
                                performStep()
                            }
                        } catch AXClientError.processInCooldown, AXClientError.threadStopped, AXClientError.accessibilityNotTrusted {
                            outcome = .completed
                        } catch {
                            outcome = .retryNeeded
                        }
                    } else if let self {
                        outcome = await withCheckedContinuation { cont in
                            self.fallbackAXQueue.async {
                                cont.resume(returning: performStep())
                            }
                        }
                    } else {
                        outcome = .completed
                    }

                    if outcome == .completed {
                        break
                    }
                }
                self?.lock.withLock { state in
                    if state.actionEpochByWindowID[windowID] == expectedEpoch,
                       (state.frameRestoreRevisionByWindowID[windowID] ?? 0) == expectedFrameRestoreRevision {
                        state.pendingRestoreTasksByWindowID.removeValue(forKey: windowID)
                    }
                }
            }
            let prev = lock.withLock { state -> Task<Void, Never>? in
                guard state.actionEpochByWindowID[windowID] == expectedEpoch,
                      (state.frameRestoreRevisionByWindowID[windowID] ?? 0) == expectedFrameRestoreRevision else {
                    return delayedTask
                }
                let previous = state.pendingRestoreTasksByWindowID[windowID]
                state.pendingRestoreTasksByWindowID[windowID] = delayedTask
                return previous
            }
            prev?.cancel()
        }
        let succeeded = syncRestore ? parkRestoreSucceeded : true
        if parkRestoreSucceeded, (syncRestore || restoredParkRect == nil),
           let liveParker = frameParker as? LiveWindowFrameParker {
            liveParker.clearTrackedParkState(for: windowID)
        }
        return succeeded
    }

    public var isSynchronousRestoreMode: Bool {
        lock.withLock { $0.synchronousRestoreMode }
    }

    /// Restores multiple hidden/minimized/parked windows concurrently across PIDs under a single
    /// bounded `totalTimeout` budget, executing AppKit unhides synchronously on the caller thread
    /// before dispatching cross-process AX IPC in parallel per PID.
    public func unminiaturizeBatchSynchronously(
        _ items: [(windowID: WindowID, fallbackOriginalFrame: PersistedRect?)],
        totalTimeout: DispatchTimeInterval = .milliseconds(600)
    ) -> [WindowID: Bool] {
        guard !items.isEmpty else { return [:] }
        guard let registry = axThreadRegistry else {
            var results: [WindowID: Bool] = [:]
            for item in items {
                results[item.windowID] = unminiaturize(
                    windowID: item.windowID,
                    fallbackOriginalFrame: item.fallbackOriginalFrame
                )
            }
            return results
        }

        struct PendingAXRestore: Sendable {
            let windowID: WindowID
            let pid: pid_t
            let expectedEpoch: UInt64
            let wasMinimized: Bool
            let parkedFrame: PersistedRect?
            let targetFrameToRestore: PersistedRect?
        }

        var results: [WindowID: Bool] = [:]
        var pendingAX: [PendingAXRestore] = []
        var unhiddenPIDs = Set<pid_t>()
        let driver = self.appVisibilityDriver
        let isTrusted = axClient.isProcessTrusted()

        for item in items {
            let windowID = item.windowID
            guard let pid = resolvePID(for: windowID), pid > 0 else {
                results[windowID] = true
                continue
            }

            let (wasMinimized, parkedFrame, revealOverrideFrame, siblingsToHide, expectedEpoch, priorRestoreTask, priorHideRetryTask) = lock.withLock {
                state -> (Bool, PersistedRect?, PersistedRect?, [WindowID], UInt64, Task<Void, Never>?, Task<Void, Never>?) in
                let nextEpoch = (state.actionEpochByWindowID[windowID] ?? 0) &+ 1
                state.actionEpochByWindowID[windowID] = nextEpoch
                let prevTask = state.pendingRestoreTasksByWindowID.removeValue(forKey: windowID)
                let prevHideRetryTask = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                let wasMin = state.minimizedWindows.remove(windowID) != nil
                if wasMin {
                    state.recentlyUnminimizedUptimeByWindowID[windowID] = ProcessInfo.processInfo.systemUptime
                }
                let parked = state.parkedFramesByWindowID.removeValue(forKey: windowID)
                let revealOverride = state.incomingRevealFrameOverridesByWindowID.removeValue(forKey: windowID)
                state.hiddenWindowsByPID[pid]?.remove(windowID)
                if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                    state.hiddenWindowsByPID.removeValue(forKey: pid)
                }
                let remainingHidden = state.hiddenWindowsByPID[pid] ?? []
                let siblings = remainingHidden.subtracting(state.incomingWindowIDs)
                if remainingHidden.isEmpty || siblings.isEmpty {
                    state.hiddenPIDs.remove(pid)
                }
                return (wasMin, parked, revealOverride, siblings.sorted { $0.rawValue < $1.rawValue }, nextEpoch, prevTask, prevHideRetryTask)
            }
            priorRestoreTask?.cancel()
            priorHideRetryTask?.cancel()

            if !unhiddenPIDs.contains(pid) {
                let didUnhide = Self.performOnMainSync { () -> Bool in
                    if driver.visibilityStatus(for: pid) == .hidden {
                        _ = driver.unhideApplication(pid: pid)
                        return true
                    }
                    return false
                }
                if didUnhide {
                    unhiddenPIDs.insert(pid)
                }
            }

            let batchWindowIDs = Set(items.map(\.windowID))
            for sibling in siblingsToHide where !batchWindowIDs.contains(sibling) {
                let siblingFallback = resolveFallbackOriginalFrame(windowID: sibling, explicitFallback: nil)
                _ = hideSingleWindowViaParkOrMinimize(
                    windowID: sibling,
                    pid: pid,
                    fallbackOriginalFrame: siblingFallback
                )
            }

            lock.withLock { state in
                if state.hiddenWindowsByPID[pid]?.isEmpty ?? true {
                    state.hiddenPIDs.remove(pid)
                }
            }

            let fallbackRect = resolveFallbackOriginalFrame(
                windowID: windowID,
                explicitFallback: item.fallbackOriginalFrame
            )
            var targetFrameToRestore: PersistedRect? = revealOverrideFrame ?? parkedFrame
            if targetFrameToRestore == nil,
               let liveParker = frameParker as? LiveWindowFrameParker,
               let liveFrame = frameParker?.readFrame(of: windowID)?.cgRect {
                let needsBottomRightRescue = fallbackRect.map { recovery in
                    liveParker.isFrameClampedToBottomRightCorner(liveFrame)
                        && !liveParker.isFrameClampedToBottomRightCorner(recovery.cgRect)
                } ?? false
                if (liveParker.isFrameCornerParked(liveFrame) || needsBottomRightRescue),
                   let recoveryFrame = fallbackRect {
                    targetFrameToRestore = recoveryFrame
                }
            }

            let needsAXWork = isTrusted
            if needsAXWork {
                results[windowID] = false
                pendingAX.append(
                    PendingAXRestore(
                        windowID: windowID,
                        pid: pid,
                        expectedEpoch: expectedEpoch,
                        wasMinimized: wasMinimized,
                        parkedFrame: parkedFrame,
                        targetFrameToRestore: targetFrameToRestore
                    )
                )
            } else if wasMinimized || targetFrameToRestore != nil {
                // Accessibility is untrusted, so we cannot unminimize or unpark this window.
                // Report failure and restore tracking state so WindowSpaceStash keeps its rescue journal entry.
                lock.withLock { state in
                    guard state.actionEpochByWindowID[windowID] == expectedEpoch else { return }
                    if wasMinimized {
                        state.minimizedWindows.insert(windowID)
                    }
                    if let parkedFrame {
                        state.parkedFramesByWindowID[windowID] = parkedFrame
                    }
                }
                results[windowID] = false
            } else {
                results[windowID] = true
            }
        }

        guard !pendingAX.isEmpty else {
            return results
        }

        let resultsLock = OSAllocatedUnfairLock(initialState: results)
        let restoredFrameWIDsLock = OSAllocatedUnfairLock<Set<WindowID>>(initialState: [])
        let grouped = Dictionary(grouping: pendingAX, by: \.pid)
        let group = DispatchGroup()
        let stateLock = self.lock
        let liveParker = frameParker as? LiveWindowFrameParker

        for (pid, pidItems) in grouped {
            group.enter()
            Task.detached(priority: .userInitiated) { [axClient] in
                defer { group.leave() }
                for pending in pidItems {
                    do {
                        let applied = try await registry.schedule(for: pid) { () throws -> Bool in
                            guard stateLock.withLock({ $0.actionEpochByWindowID[pending.windowID] }) == pending.expectedEpoch else {
                                return false
                            }
                            if let rect = pending.targetFrameToRestore {
                                _ = try axClient.setWindowFrame(rect.cgRect, pid: pid, windowID: pending.windowID)
                                liveParker?.clearTrackedParkState(for: pending.windowID)
                                restoredFrameWIDsLock.withLock { _ = $0.insert(pending.windowID) }
                            }
                            if pending.wasMinimized {
                                try axClient.setMinimized(false, pid: pid, windowID: pending.windowID)
                            } else if let snapshot = try? axClient.readWindowSnapshot(pid: pid, windowID: pending.windowID),
                                      snapshot.isMinimized {
                                try axClient.setMinimized(false, pid: pid, windowID: pending.windowID)
                            }
                            liveParker?.clearTrackedParkState(for: pending.windowID)
                            return true
                        }
                        if applied {
                            resultsLock.withLock { $0[pending.windowID] = true }
                        }
                    } catch {
                        // Leave false so caller preserves rescue journal entry.
                    }
                }
            }
        }

        _ = group.wait(timeout: .now() + totalTimeout)
        let finalResults = resultsLock.withLock { $0 }
        let restoredFrameWIDs = restoredFrameWIDsLock.withLock { $0 }
        for pending in pendingAX where finalResults[pending.windowID] != true {
            lock.withLock { state in
                guard state.actionEpochByWindowID[pending.windowID] == pending.expectedEpoch else { return }
                if pending.wasMinimized {
                    state.minimizedWindows.insert(pending.windowID)
                }
                if let parkedFrame = pending.parkedFrame, !restoredFrameWIDs.contains(pending.windowID) {
                    state.parkedFramesByWindowID[pending.windowID] = parkedFrame
                }
            }
        }
        return finalResults
    }

    private func resolveFallbackOriginalFrame(
        windowID: WindowID,
        explicitFallback: PersistedRect?
    ) -> PersistedRect? {
        if let explicitFallback {
            return explicitFallback
        }
        guard let provider = originalFrameProvider, Thread.isMainThread else {
            return nil
        }
        return MainActor.assumeIsolated { provider(windowID) }
    }

    private func markPIDHidden(_ pid: pid_t, windowID: WindowID) {
        let extraCancelledTasks = lock.withLock { state -> [Task<Void, Never>] in
            state.hiddenPIDs.insert(pid)
            state.hiddenWindowsByPID[pid, default: []].insert(windowID)
            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
            var tasks: [Task<Void, Never>] = []
            if let retryTask = state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID) {
                tasks.append(retryTask)
            }
            for (otherWID, otherPID) in state.windowToPID where otherPID == pid && otherWID != windowID && !state.incomingWindowIDs.contains(otherWID) {
                state.actionEpochByWindowID[otherWID] = (state.actionEpochByWindowID[otherWID] ?? 0) &+ 1
                if let task = state.pendingRestoreTasksByWindowID.removeValue(forKey: otherWID) {
                    tasks.append(task)
                }
                if let retry = state.pendingHideRetryTasksByWindowID.removeValue(forKey: otherWID) {
                    tasks.append(retry)
                }
            }
            return tasks
        }
        for task in extraCancelledTasks {
            task.cancel()
        }
    }

    private func scheduleDeclinedHideAXAndRetry(
        windowID: WindowID,
        pid: pid_t,
        expectedEpoch: UInt64,
        fallbackOriginalFrame: PersistedRect?
    ) {
        markPIDHidden(pid, windowID: windowID)
        let delays = lock.withLock { state -> [Int] in
            state.pendingDeclinedHideByPID[pid] = PendingDeclinedHide(
                windowID: windowID,
                expectedEpoch: expectedEpoch,
                fallbackOriginalFrame: fallbackOriginalFrame
            )
            return state.declinedHideRetryDelaysMs.isEmpty ? [60, 120, 220, 350] : state.declinedHideRetryDelaysMs
        }
        let axClient = self.axClient
        let driver = self.appVisibilityDriver
        dispatchAX(for: pid) { [weak self, axClient] in
            guard let self else { return }
            let stillPendingHide = self.lock.withLock { state in
                state.actionEpochByWindowID[windowID] == expectedEpoch
                    && state.hiddenPIDs.contains(pid)
            }
            guard stillPendingHide else { return }
            try? axClient.setApplicationHidden(true, pid: pid)
        }
        let retryTask = Task.detached(priority: .userInitiated) { [weak self] in
            enum RetryStatus: Sendable {
                case hidden
                case notRunningOrNonRegular
                case stillVisible
            }

            for (idx, delayMs) in delays.enumerated() {
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                guard let self, !Task.isCancelled else { return }
                let shouldProceed = self.lock.withLock { state in
                    state.actionEpochByWindowID[windowID] == expectedEpoch
                        && state.hiddenPIDs.contains(pid)
                        && !state.incomingWindowIDs.contains(windowID)
                }
                guard shouldProceed else {
                    self.lock.withLock { state in
                        if state.pendingDeclinedHideByPID[pid]?.windowID == windowID
                            && state.pendingDeclinedHideByPID[pid]?.expectedEpoch == expectedEpoch {
                            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                        }
                    }
                    return
                }

                let status = await MainActor.run { () -> RetryStatus in
                    switch driver.visibilityStatus(for: pid) {
                    case .notRunningOrNonRegular:
                        return .notRunningOrNonRegular
                    case .hidden:
                        return .hidden
                    case .visible:
                        return driver.hideApplication(pid: pid) ? .hidden : .stillVisible
                    }
                }

                enum StepAction: Sendable {
                    case finishWithoutParking
                    case retryNext
                    case parkFallback
                }

                let action = self.lock.withLock { state -> StepAction in
                    let isFinalStep = (idx + 1) >= delays.count
                    let validEpoch = state.actionEpochByWindowID[windowID] == expectedEpoch
                    switch status {
                    case .hidden:
                        if validEpoch {
                            state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                        }
                        if state.pendingDeclinedHideByPID[pid]?.expectedEpoch == expectedEpoch {
                            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                        }
                        return .finishWithoutParking
                    case .notRunningOrNonRegular:
                        if validEpoch {
                            state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                        }
                        if state.pendingDeclinedHideByPID[pid]?.expectedEpoch == expectedEpoch {
                            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                        }
                        state.hiddenWindowsByPID[pid]?.remove(windowID)
                        if state.hiddenWindowsByPID[pid]?.isEmpty == true {
                            state.hiddenWindowsByPID.removeValue(forKey: pid)
                            state.hiddenPIDs.remove(pid)
                        }
                        return .finishWithoutParking
                    case .stillVisible:
                        guard validEpoch,
                              state.hiddenPIDs.contains(pid),
                              !state.incomingWindowIDs.contains(windowID) else {
                            if state.pendingDeclinedHideByPID[pid]?.expectedEpoch == expectedEpoch {
                                state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                            }
                            return .finishWithoutParking
                        }
                        if !isFinalStep {
                            return .retryNext
                        }
                        state.pendingHideRetryTasksByWindowID.removeValue(forKey: windowID)
                        if state.pendingDeclinedHideByPID[pid]?.expectedEpoch == expectedEpoch {
                            state.pendingDeclinedHideByPID.removeValue(forKey: pid)
                        }
                        return .parkFallback
                    }
                }

                switch action {
                case .finishWithoutParking:
                    return
                case .retryNext:
                    self.dispatchAX(for: pid) { [weak self, axClient] in
                        guard let self else { return }
                        let stillPending = self.lock.withLock { state in
                            state.actionEpochByWindowID[windowID] == expectedEpoch
                                && state.hiddenPIDs.contains(pid)
                        }
                        guard stillPending else { return }
                        try? axClient.setApplicationHidden(true, pid: pid)
                    }
                case .parkFallback:
                    _ = self.hideSingleWindowViaParkOrMinimize(
                        windowID: windowID,
                        pid: pid,
                        fallbackOriginalFrame: fallbackOriginalFrame,
                        allowOutgoingRetryOnClampReject: true,
                        expectedEpoch: expectedEpoch
                    )
                    return
                }
            }
        }
        let previousRetry = lock.withLock { state -> Task<Void, Never>? in
            guard state.actionEpochByWindowID[windowID] == expectedEpoch else {
                return retryTask
            }
            let prev = state.pendingHideRetryTasksByWindowID[windowID]
            state.pendingHideRetryTasksByWindowID[windowID] = retryTask
            return prev
        }
        previousRetry?.cancel()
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

    private static func shouldAllowClampHideRetry(
        state: State,
        rejectedWID: WindowID,
        rejectedPID: pid_t,
        expectedEpoch: UInt64
    ) -> Bool {
        guard (state.actionEpochByWindowID[rejectedWID] ?? 0) == expectedEpoch else {
            return false
        }
        guard !state.incomingWindowIDs.contains(rejectedWID),
              !state.incomingWindowIDs.contains(where: { otherWID in
                  otherWID != rejectedWID && state.windowToPID[otherWID] == rejectedPID
              }) else {
            return false
        }
        return true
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
