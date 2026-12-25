@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import os

// MARK: - Display Test Doubles

public final class FakeDisplayHardwareSerialReader: DisplayHardwareSerialReading, @unchecked Sendable {
    private struct State: Sendable {
        var fingerprintsByID: [CGDirectDisplayID: DisplayFingerprint] = [:]
        var readCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(fingerprints: [CGDirectDisplayID: DisplayFingerprint] = [:]) {
        lock.withLock { $0.fingerprintsByID = fingerprints }
    }

    public var readCount: Int {
        lock.withLock { $0.readCount }
    }

    public func setFingerprint(_ fingerprint: DisplayFingerprint, for displayID: CGDirectDisplayID) {
        lock.withLock { $0.fingerprintsByID[displayID] = fingerprint }
    }

    public func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
        lock.withLock { state in
            state.readCount += 1
            return state.fingerprintsByID[displayID] ?? DisplayFingerprint(displayUUID: "fake-\(displayID)")
        }
    }
}

public final class FakeDisplayScreenReader: DisplayScreenReading, @unchecked Sendable {
    private struct State: Sendable {
        var displays: [RawDisplayInfo]
        var readCount: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(displays: [RawDisplayInfo] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: State(displays: displays))
    }

    public var readCount: Int {
        lock.withLock { $0.readCount }
    }

    public func setDisplays(_ displays: [RawDisplayInfo]) {
        lock.withLock { $0.displays = displays }
    }

    public func readDisplays() async -> [RawDisplayInfo] {
        lock.withLock { state in
            state.readCount += 1
            return state.displays
        }
    }
}

public final class FakeDisplayTopologyProvider: DisplayTopologyProviding, @unchecked Sendable {
    private struct State: Sendable {
        var monitors: [MonitorSnapshot]
        var continuations: [UUID: AsyncStream<DisplayTopologyChange>.Continuation] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let subject: CurrentValueSubject<DisplayTopologyChange, Never>

    public var topologyPublisher: AnyPublisher<DisplayTopologyChange, Never> {
        subject.eraseToAnyPublisher()
    }

    public init(monitors: [MonitorSnapshot] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: State(monitors: monitors))
        self.subject = CurrentValueSubject(DisplayTopologyChange(monitors: monitors, events: []))
    }

    public func setMonitors(_ monitors: [MonitorSnapshot], events: [DisplayTopologyEvent] = []) {
        let change = DisplayTopologyChange(monitors: monitors, events: events)
        let continuations = lock.withLock { state -> [AsyncStream<DisplayTopologyChange>.Continuation] in
            state.monitors = monitors
            return Array(state.continuations.values)
        }
        subject.send(change)
        for continuation in continuations {
            continuation.yield(change)
        }
    }

    public func connectedMonitors() -> [MonitorSnapshot] {
        lock.withLock { $0.monitors }
    }

    public func monitor(for displayID: CGDirectDisplayID) -> MonitorSnapshot? {
        lock.withLock { $0.monitors.first(where: { $0.displayID == displayID }) }
    }

    public func monitor(for fingerprint: DisplayFingerprint) -> MonitorSnapshot? {
        let key = fingerprint.stableKey
        return lock.withLock { state in
            state.monitors.first(where: { $0.stableKey == key })
                ?? state.monitors.first(where: { $0.fingerprint.displayUUID == fingerprint.displayUUID })
        }
    }

    public func monitor(containingCGPoint point: CGPoint) -> MonitorSnapshot? {
        lock.withLock { $0.monitors.first(where: { $0.frame.contains(point) }) }
    }

    public func monitor(containingCGRect rect: CGRect) -> MonitorSnapshot? {
        lock.withLock { state in
            var best: MonitorSnapshot?
            var bestArea: CGFloat = 0
            for monitor in state.monitors {
                let intersection = monitor.frame.intersection(rect)
                if !intersection.isNull && !intersection.isEmpty {
                    let area = intersection.width * intersection.height
                    if area > bestArea {
                        bestArea = area
                        best = monitor
                    }
                }
            }
            return best ?? state.monitors.first(where: { $0.isMain }) ?? state.monitors.first
        }
    }

    public func safeArea(for displayID: CGDirectDisplayID) -> CGRect? {
        monitor(for: displayID)?.safeAreaFrame
    }

    public func subscribeTopologyChanges() -> AsyncStream<DisplayTopologyChange> {
        let id = UUID()
        return AsyncStream { continuation in
            let initial = lock.withLock { state -> DisplayTopologyChange in
                state.continuations[id] = continuation
                return DisplayTopologyChange(monitors: state.monitors, events: [])
            }
            if !initial.monitors.isEmpty {
                continuation.yield(initial)
            }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = $0.continuations.removeValue(forKey: id) }
            }
        }
    }
}

// MARK: - Accessibility & Tracker Test Doubles

public final class FakeAXClient: AXClientProviding, @unchecked Sendable {
    private struct State: Sendable {
        var trusted: Bool = true
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var focusedWindowByPID: [pid_t: WindowID] = [:]
        var enhancedUIByPID: [pid_t: Bool] = [:]
        var unsupportedEnhancedUIPIDs: Set<pid_t> = []
        var injectedEnumerateErrorByPID: [pid_t: AXClientError] = [:]
        var injectedSetFrameErrorByWindow: [WindowID: AXClientError] = [:]
        var setFrameOverride: (@Sendable (CGRect, pid_t, WindowID) throws -> CGRect)?
        var splitterAdjustHandler: (@Sendable (pid_t, WindowID, CGFloat) throws -> Bool)?
        var splitterAdjustCalls: [(pid: pid_t, windowID: WindowID, targetLeadingWidth: CGFloat)] = []
        var maxSizeByWindow: [WindowID: CGSize] = [:]
        var injectedEnhancedUIReadErrorByPID: [pid_t: AXClientError] = [:]
        var observerHandlers: [pid_t: @Sendable (AXObserverNotificationEvent) -> Void] = [:]
        var remoteTokenMap: [Data: WindowID] = [:]

        var enumerateCallCounts: [pid_t: Int] = [:]
        var setFrameHistory: [(pid: pid_t, windowID: WindowID, frame: CGRect)] = []
        var enhancedUITransitions: [(pid: pid_t, enabled: Bool)] = []
        var raisedWindows: [WindowID] = []
        var focusedWindows: [WindowID] = []
        var closedWindows: [WindowID] = []
        var fullscreenTransitions: [(windowID: WindowID, fullscreen: Bool)] = []
        var setMinimizedHistory: [(windowID: WindowID, minimized: Bool)] = []
        var operationLog: [String] = []
        var attachCountByPID: [pid_t: Int] = [:]
        var detachCountByPID: [pid_t: Int] = [:]
        var mainThreadCallCount: Int = 0
        var callThreadNames: [String] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(trusted: Bool = true) {
        lock.withLock { $0.trusted = trusted }
    }

    public func setTrusted(_ trusted: Bool) {
        lock.withLock { $0.trusted = trusted }
    }

    public func setFrameOverride(_ handler: (@Sendable (CGRect, pid_t, WindowID) throws -> CGRect)?) {
        lock.withLock { $0.setFrameOverride = handler }
    }

    public func setSplitterAdjustHandler(_ handler: (@Sendable (pid_t, WindowID, CGFloat) throws -> Bool)?) {
        lock.withLock { $0.splitterAdjustHandler = handler }
    }

    public func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) {
        lock.withLock { $0.windowsByPID[pid] = windows }
    }

    public func setEnhancedUI(_ enabled: Bool, for pid: pid_t) {
        lock.withLock { $0.enhancedUIByPID[pid] = enabled }
    }

    public func setEnhancedUIUnsupported(_ unsupported: Bool, for pid: pid_t) {
        lock.withLock { state in
            if unsupported {
                state.unsupportedEnhancedUIPIDs.insert(pid)
            } else {
                state.unsupportedEnhancedUIPIDs.remove(pid)
            }
        }
    }

    public func setEnumerateError(_ error: AXClientError?, for pid: pid_t) {
        lock.withLock { $0.injectedEnumerateErrorByPID[pid] = error }
    }

    public func setFrameError(_ error: AXClientError?, for windowID: WindowID) {
        lock.withLock { $0.injectedSetFrameErrorByWindow[windowID] = error }
    }

    public func setMaxSize(_ size: CGSize?, for windowID: WindowID) {
        lock.withLock { $0.maxSizeByWindow[windowID] = size }
    }

    public func resetOperationLog() {
        lock.withLock { $0.operationLog.removeAll() }
    }

    public func setEnhancedUIReadError(_ error: AXClientError?, for pid: pid_t) {
        lock.withLock { $0.injectedEnhancedUIReadErrorByPID[pid] = error }
    }

    public func setRemoteToken(_ token: Data, resolvesTo windowID: WindowID) {
        lock.withLock { $0.remoteTokenMap[token] = windowID }
    }

    public var enhancedUITransitions: [(pid: pid_t, enabled: Bool)] {
        lock.withLock { $0.enhancedUITransitions }
    }

    public var setFrameHistory: [(pid: pid_t, windowID: WindowID, frame: CGRect)] {
        lock.withLock { $0.setFrameHistory }
    }

    public var splitterAdjustCalls: [(pid: pid_t, windowID: WindowID, targetLeadingWidth: CGFloat)] {
        lock.withLock { $0.splitterAdjustCalls }
    }

    public var mainThreadCallCount: Int {
        lock.withLock { $0.mainThreadCallCount }
    }

    public var callThreadNames: [String] {
        lock.withLock { $0.callThreadNames }
    }

    public var raisedWindows: [WindowID] { lock.withLock { $0.raisedWindows } }
    public var focusedWindows: [WindowID] { lock.withLock { $0.focusedWindows } }
    public var closedWindows: [WindowID] { lock.withLock { $0.closedWindows } }
    public var fullscreenTransitions: [(windowID: WindowID, fullscreen: Bool)] { lock.withLock { $0.fullscreenTransitions } }
    public var setMinimizedHistory: [(windowID: WindowID, minimized: Bool)] { lock.withLock { $0.setMinimizedHistory } }
    public var operationLog: [String] { lock.withLock { $0.operationLog } }

    public func enumerateCount(for pid: pid_t) -> Int {
        lock.withLock { $0.enumerateCallCounts[pid, default: 0] }
    }

    public func attachCount(for pid: pid_t) -> Int {
        lock.withLock { $0.attachCountByPID[pid, default: 0] }
    }

    public func detachCount(for pid: pid_t) -> Int {
        lock.withLock { $0.detachCountByPID[pid, default: 0] }
    }

    public func isAttached(pid: pid_t) -> Bool {
        lock.withLock { $0.observerHandlers[pid] != nil }
    }

    public func currentEnhancedUI(for pid: pid_t) -> Bool {
        lock.withLock { $0.enhancedUIByPID[pid] ?? false }
    }

    public func simulateEvent(_ event: AXObserverNotificationEvent) {
        let handler = lock.withLock { $0.observerHandlers[event.pid] }
        handler?(event)
    }

    private func recordThreadContext() {
        let isMain = Thread.isMainThread
        let name = Thread.current.name ?? "unnamed"
        lock.withLock { state in
            if isMain { state.mainThreadCallCount += 1 }
            state.callThreadNames.append(name)
        }
    }

    public func isProcessTrusted() -> Bool {
        lock.withLock { $0.trusted }
    }

    public func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.enumerateCallCounts[pid, default: 0] += 1
            if let error = state.injectedEnumerateErrorByPID[pid] {
                throw error
            }
            return state.windowsByPID[pid] ?? []
        }
    }

    public func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if let error = state.injectedEnumerateErrorByPID[pid] {
                throw error
            }
            return state.windowsByPID[pid]?.first(where: { $0.windowID == windowID })
        }
    }

    public func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            return state.focusedWindowByPID[pid]
                ?? state.windowsByPID[pid]?.first(where: \.isFocused)?.windowID
        }
    }

    public func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        recordThreadContext()
        let overrideHandler = lock.withLock { $0.setFrameOverride }
        let overriddenFrame: CGRect?
        if let overrideHandler {
            overriddenFrame = try overrideHandler(frame, pid, windowID)
        } else {
            overriddenFrame = nil
        }
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if let error = state.injectedSetFrameErrorByWindow[windowID] {
                throw error
            }
            guard var windows = state.windowsByPID[pid],
                  let idx = windows.firstIndex(where: { $0.windowID == windowID }) else {
                throw AXClientError.invalidWindowID(windowID)
            }
            let old = windows[idx]
            let appliedFrame: CGRect
            if let overriddenFrame {
                appliedFrame = overriddenFrame
            } else if let maxSize = state.maxSizeByWindow[windowID] {
                appliedFrame = CGRect(
                    x: frame.origin.x,
                    y: frame.origin.y,
                    width: min(frame.width, maxSize.width),
                    height: min(frame.height, maxSize.height)
                )
            } else {
                appliedFrame = frame
            }
            let updated = AXWindowSnapshot(
                windowID: old.windowID,
                pid: old.pid,
                title: old.title,
                role: old.role,
                subrole: old.subrole,
                identifier: old.identifier,
                frame: appliedFrame,
                isMinimized: old.isMinimized,
                isMain: old.isMain,
                isFocused: old.isFocused,
                isFullscreen: old.isFullscreen,
                isResizable: old.isResizable,
                isMovable: old.isMovable
            )
            windows[idx] = updated
            state.windowsByPID[pid] = windows
            state.setFrameHistory.append((pid: pid, windowID: windowID, frame: frame))
            state.operationLog.append("frame:\(windowID.rawValue)")
            return appliedFrame
        }
    }

    public func raiseWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.raisedWindows.append(windowID)
            state.operationLog.append("raise:\(windowID.rawValue)")
        }
    }

    public func focusWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.focusedWindowByPID[pid] = windowID
            state.focusedWindows.append(windowID)
            state.operationLog.append("focus:\(windowID.rawValue)")
        }
    }

    public func closeWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.closedWindows.append(windowID)
        }
    }

    public func setWindowFullscreen(_ fullscreen: Bool, pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.fullscreenTransitions.append((windowID: windowID, fullscreen: fullscreen))
            if var windows = state.windowsByPID[pid],
               let idx = windows.firstIndex(where: { $0.windowID == windowID }) {
                let old = windows[idx]
                windows[idx] = AXWindowSnapshot(
                    windowID: old.windowID,
                    pid: old.pid,
                    title: old.title,
                    role: old.role,
                    subrole: old.subrole,
                    identifier: old.identifier,
                    frame: old.frame,
                    isMinimized: old.isMinimized,
                    isMain: old.isMain,
                    isFocused: old.isFocused,
                    isFullscreen: fullscreen,
                    isResizable: old.isResizable,
                    isMovable: old.isMovable
                )
                state.windowsByPID[pid] = windows
            }
        }
    }

    public func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.setMinimizedHistory.append((windowID: windowID, minimized: minimized))
            state.operationLog.append("\(minimized ? "minimize" : "unminimize"):\(windowID.rawValue)")
            if var windows = state.windowsByPID[pid],
               let idx = windows.firstIndex(where: { $0.windowID == windowID }) {
                let old = windows[idx]
                windows[idx] = AXWindowSnapshot(
                    windowID: old.windowID,
                    pid: old.pid,
                    title: old.title,
                    role: old.role,
                    subrole: old.subrole,
                    identifier: old.identifier,
                    frame: old.frame,
                    isMinimized: minimized,
                    isMain: old.isMain,
                    isFocused: old.isFocused,
                    isFullscreen: old.isFullscreen,
                    isResizable: old.isResizable,
                    isMovable: old.isMovable
                )
                state.windowsByPID[pid] = windows
            }
        }
    }

    public func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if let error = state.injectedEnhancedUIReadErrorByPID[pid] {
                throw error
            }
            if state.unsupportedEnhancedUIPIDs.contains(pid) {
                throw AXClientError.attributeUnsupported("AXEnhancedUserInterface")
            }
            return state.enhancedUIByPID[pid] ?? false
        }
    }

    public func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if state.unsupportedEnhancedUIPIDs.contains(pid) {
                throw AXClientError.attributeUnsupported("AXEnhancedUserInterface")
            }
            state.enhancedUIByPID[pid] = enabled
            state.enhancedUITransitions.append((pid: pid, enabled: enabled))
        }
    }

    public func attachObserver(
        pid: pid_t,
        onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void
    ) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.observerHandlers[pid] = onEvent
            state.attachCountByPID[pid, default: 0] += 1
        }
    }

    public func detachObserver(pid: pid_t) throws {
        recordThreadContext()
        lock.withLock { state in
            state.observerHandlers.removeValue(forKey: pid)
            state.detachCountByPID[pid, default: 0] += 1
        }
    }

    public func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? {
        lock.withLock { $0.remoteTokenMap[token] }
    }

    public func adjustHorizontalSplitterIfAvailable(
        pid: pid_t,
        windowID: WindowID,
        targetLeadingWidth: CGFloat
    ) throws -> Bool {
        recordThreadContext()
        let handler = lock.withLock { state -> (@Sendable (pid_t, WindowID, CGFloat) throws -> Bool)? in
            state.splitterAdjustCalls.append((pid: pid, windowID: windowID, targetLeadingWidth: targetLeadingWidth))
            return state.splitterAdjustHandler
        }
        return try handler?(pid, windowID, targetLeadingWidth) ?? false
    }
}

public final class FakeCompositorUpdateFreezer: CompositorUpdateFreezing, @unchecked Sendable {
    private struct State: Sendable {
        var disableCount: Int = 0
        var reenableCount: Int = 0
        var activeTokens: Set<CompositorFreezeToken> = []
        var balancedHistory: [String] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var disableCount: Int { lock.withLock { $0.disableCount } }
    public var reenableCount: Int { lock.withLock { $0.reenableCount } }
    public var activeTokenCount: Int { lock.withLock { $0.activeTokens.count } }
    public var history: [String] { lock.withLock { $0.balancedHistory } }

    public func disableUpdates() -> CompositorFreezeToken? {
        let token = CompositorFreezeToken()
        lock.withLock { state in
            state.disableCount += 1
            state.activeTokens.insert(token)
            state.balancedHistory.append("disable")
        }
        return token
    }

    public func reenableUpdates(_ token: CompositorFreezeToken) {
        lock.withLock { state in
            state.reenableCount += 1
            state.activeTokens.remove(token)
            state.balancedHistory.append("reenable")
        }
    }
}

public final class FakeRunningApplicationProvider: RunningApplicationProviding, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[RunningApplicationDescriptor]>

    public init(apps: [RunningApplicationDescriptor] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: apps)
    }

    public func setApplications(_ apps: [RunningApplicationDescriptor]) {
        lock.withLock { $0 = apps }
    }

    public func runningApplications() -> [RunningApplicationDescriptor] {
        lock.withLock { $0 }
    }

    public func application(for pid: pid_t) -> RunningApplicationDescriptor? {
        lock.withLock { $0.first(where: { $0.pid == pid }) }
    }
}

public final class FakeWindowCloseVerifier: WindowCloseVerifying, @unchecked Sendable {
    private struct Key: Hashable, Sendable {
        let windowID: WindowID
        let pid: pid_t
    }

    private let lock = OSAllocatedUnfairLock(initialState: Set<Key>())

    public init(presentWindows: [(WindowID, pid_t)] = []) {
        lock.withLock { set in
            for (wid, pid) in presentWindows {
                set.insert(Key(windowID: wid, pid: pid))
            }
        }
    }

    public func setPresent(_ present: Bool, windowID: WindowID, pid: pid_t) {
        let key = Key(windowID: windowID, pid: pid)
        lock.withLock { set in
            if present {
                set.insert(key)
            } else {
                set.remove(key)
            }
        }
    }

    public func isWindowPresentInWindowServer(windowID: WindowID, pid: pid_t) -> Bool {
        lock.withLock { $0.contains(Key(windowID: windowID, pid: pid)) }
    }
}

public final class GatedCompositorUpdateFreezer: CompositorUpdateFreezing, @unchecked Sendable {
    private struct State: Sendable {
        var disableCount: Int = 0
        var reenableCount: Int = 0
        var activeTokens: Set<CompositorFreezeToken> = []
        var history: [String] = []
        var overlappingFreezeDetected: Bool = false

        var pauseOnDisable: Bool = false
        var pauseOnReenable: Bool = false
        var disableEntered: Bool = false
        var reenableEntered: Bool = false
        var disableEnteredWaiters: [CheckedContinuation<Void, Never>] = []
        var reenableEnteredWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let disableGate = DispatchSemaphore(value: 0)
    private let reenableGate = DispatchSemaphore(value: 0)

    public init(pauseOnDisable: Bool = false, pauseOnReenable: Bool = false) {
        lock.withLock { state in
            state.pauseOnDisable = pauseOnDisable
            state.pauseOnReenable = pauseOnReenable
        }
    }

    public var disableCount: Int { lock.withLock { $0.disableCount } }
    public var reenableCount: Int { lock.withLock { $0.reenableCount } }
    public var isCurrentlyFrozen: Bool { lock.withLock { !$0.activeTokens.isEmpty } }
    public var history: [String] { lock.withLock { $0.history } }
    public var overlappingFreezeDetected: Bool { lock.withLock { $0.overlappingFreezeDetected } }

    public func waitUntilDisableEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.disableEntered { return true }
                state.disableEnteredWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    public func resumeDisable() {
        disableGate.signal()
    }

    public func waitUntilReenableEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.reenableEntered { return true }
                state.reenableEnteredWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    public func resumeReenable() {
        reenableGate.signal()
    }

    public func disableUpdates() -> CompositorFreezeToken? {
        let (shouldPause, waiters) = lock.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.history.append("disable.begin")
            if !state.activeTokens.isEmpty {
                state.overlappingFreezeDetected = true
            }
            state.disableEntered = true
            let pause = state.pauseOnDisable
            state.pauseOnDisable = false
            let w = state.disableEnteredWaiters
            state.disableEnteredWaiters.removeAll()
            return (pause, w)
        }
        for waiter in waiters {
            waiter.resume()
        }
        if shouldPause {
            disableGate.wait()
        }

        let token = CompositorFreezeToken()
        lock.withLock { state in
            state.disableCount += 1
            state.activeTokens.insert(token)
            state.history.append("disable.end")
        }
        return token
    }

    public func reenableUpdates(_ token: CompositorFreezeToken) {
        let (shouldPause, waiters) = lock.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.history.append("reenable.begin")
            state.reenableEntered = true
            let pause = state.pauseOnReenable
            state.pauseOnReenable = false
            let w = state.reenableEnteredWaiters
            state.reenableEnteredWaiters.removeAll()
            return (pause, w)
        }
        for waiter in waiters {
            waiter.resume()
        }
        if shouldPause {
            reenableGate.wait()
        }

        lock.withLock { state in
            state.reenableCount += 1
            state.activeTokens.remove(token)
            state.history.append("reenable.end")
        }
    }
}

public final class GatedDisplayScreenReader: DisplayScreenReading, @unchecked Sendable {
    private struct State: Sendable {
        var queuedResponses: [[RawDisplayInfo]]
        var fallbackDisplays: [RawDisplayInfo]
        var pauseFirstRead: Bool
        var firstReadEntered: Bool = false
        var firstReadWaiters: [CheckedContinuation<Void, Never>] = []
        var firstReadResumeContinuation: CheckedContinuation<Void, Never>?
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(queuedResponses: [[RawDisplayInfo]], pauseFirstRead: Bool = true) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                queuedResponses: queuedResponses,
                fallbackDisplays: queuedResponses.last ?? [],
                pauseFirstRead: pauseFirstRead
            )
        )
    }

    public func waitUntilFirstReadEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.firstReadEntered { return true }
                state.firstReadWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    public func resumeFirstRead() {
        let cont = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            state.pauseFirstRead = false
            let c = state.firstReadResumeContinuation
            state.firstReadResumeContinuation = nil
            return c
        }
        cont?.resume()
    }

    public func readDisplays() async -> [RawDisplayInfo] {
        let (displays, shouldPause, waiters) = lock.withLock { state -> ([RawDisplayInfo], Bool, [CheckedContinuation<Void, Never>]) in
            let next: [RawDisplayInfo]
            if !state.queuedResponses.isEmpty {
                next = state.queuedResponses.removeFirst()
            } else {
                next = state.fallbackDisplays
            }
            if !state.firstReadEntered {
                state.firstReadEntered = true
                let w = state.firstReadWaiters
                state.firstReadWaiters.removeAll()
                return (next, state.pauseFirstRead, w)
            }
            return (next, false, [])
        }
        for waiter in waiters {
            waiter.resume()
        }
        if shouldPause {
            await withCheckedContinuation { continuation in
                let shouldResumeNow = lock.withLock { state -> Bool in
                    if !state.pauseFirstRead {
                        return true
                    }
                    state.firstReadResumeContinuation = continuation
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                }
            }
        }
        return displays
    }
}

public final class GatedAppAXThreadScheduler: AppAXThreadScheduling, @unchecked Sendable {
    private struct State: Sendable {
        var scheduleEntered: Bool = false
        var scheduleGateOpen: Bool = false
        var enteredWaiters: [CheckedContinuation<Void, Never>] = []
        var gateWaiters: [CheckedContinuation<Void, Never>] = []
        var activePIDs: Set<pid_t> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func waitUntilScheduleEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { state -> Bool in
                if state.scheduleEntered { return true }
                state.enteredWaiters.append(continuation)
                return false
            }
            if alreadyEntered {
                continuation.resume()
            }
        }
    }

    public func resumeSchedule() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.scheduleGateOpen = true
            let w = state.gateWaiters
            state.gateWaiters.removeAll()
            return w
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func schedule<T: Sendable>(
        for pid: pid_t,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let enteredWaiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.activePIDs.insert(pid)
            state.scheduleEntered = true
            let w = state.enteredWaiters
            state.enteredWaiters.removeAll()
            return w
        }
        for waiter in enteredWaiters {
            waiter.resume()
        }

        await withCheckedContinuation { continuation in
            let open = lock.withLock { state -> Bool in
                if state.scheduleGateOpen { return true }
                state.gateWaiters.append(continuation)
                return false
            }
            if open {
                continuation.resume()
            }
        }

        return try await Task.detached(priority: .userInitiated) {
            try operation()
        }.value
    }

    public func performUncancellableCleanup(
        for pid: pid_t,
        operation: @escaping @Sendable () -> Void
    ) async {
        await Task.detached(priority: .utility) {
            operation()
        }.value
    }

    public func reapThread(for pid: pid_t) {
        lock.withLock { _ = $0.activePIDs.remove(pid) }
    }

    public func reapTerminatedProcesses(runningPIDs: Set<pid_t>) {
        lock.withLock { state in
            state.activePIDs = state.activePIDs.intersection(runningPIDs)
        }
    }

    public func shutdownAll() {
        lock.withLock { $0.activePIDs.removeAll() }
    }

    public func activeThreadPIDs() -> Set<pid_t> {
        lock.withLock { $0.activePIDs }
    }
}
