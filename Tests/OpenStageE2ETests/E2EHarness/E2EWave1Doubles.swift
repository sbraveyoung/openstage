import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import os

// MARK: - M1 Display Boundary Doubles

final class E2EFakeDisplayHardwareSerialReader: DisplayHardwareSerialReading, @unchecked Sendable {
    private struct State: Sendable {
        var fingerprintsByID: [CGDirectDisplayID: DisplayFingerprint] = [:]
        var readCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(fingerprints: [CGDirectDisplayID: DisplayFingerprint] = [:]) {
        lock.withLock { $0.fingerprintsByID = fingerprints }
    }

    var readCount: Int { lock.withLock { $0.readCount } }

    func setFingerprint(_ fingerprint: DisplayFingerprint, for displayID: CGDirectDisplayID) {
        lock.withLock { $0.fingerprintsByID[displayID] = fingerprint }
    }

    func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
        lock.withLock { state in
            state.readCount += 1
            return state.fingerprintsByID[displayID] ?? DisplayFingerprint(displayUUID: "e2e-display-\(displayID)")
        }
    }
}

final class E2EFakeDisplayScreenReader: DisplayScreenReading, @unchecked Sendable {
    private struct State: Sendable {
        var displays: [RawDisplayInfo]
        var readCount: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(displays: [RawDisplayInfo] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: State(displays: displays))
    }

    var readCount: Int { lock.withLock { $0.readCount } }

    func setDisplays(_ displays: [RawDisplayInfo]) {
        lock.withLock { $0.displays = displays }
    }

    func readDisplays() async -> [RawDisplayInfo] {
        lock.withLock { state in
            state.readCount += 1
            return state.displays
        }
    }
}

final class E2EFakeDisplayTopologyProvider: DisplayTopologyProviding, @unchecked Sendable {
    private struct State: Sendable {
        var monitors: [MonitorSnapshot]
        var continuations: [UUID: AsyncStream<DisplayTopologyChange>.Continuation] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let subject: CurrentValueSubject<DisplayTopologyChange, Never>

    var topologyPublisher: AnyPublisher<DisplayTopologyChange, Never> {
        subject.eraseToAnyPublisher()
    }

    init(monitors: [MonitorSnapshot] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: State(monitors: monitors))
        self.subject = CurrentValueSubject(DisplayTopologyChange(monitors: monitors, events: []))
    }

    func setMonitors(_ monitors: [MonitorSnapshot], events: [DisplayTopologyEvent] = []) {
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

    func connectedMonitors() -> [MonitorSnapshot] {
        lock.withLock { $0.monitors }
    }

    func monitor(for displayID: CGDirectDisplayID) -> MonitorSnapshot? {
        lock.withLock { $0.monitors.first(where: { $0.displayID == displayID }) }
    }

    func monitor(for fingerprint: DisplayFingerprint) -> MonitorSnapshot? {
        let key = fingerprint.stableKey
        return lock.withLock { state in
            state.monitors.first(where: { $0.stableKey == key })
                ?? state.monitors.first(where: { $0.fingerprint.displayUUID == fingerprint.displayUUID })
        }
    }

    func monitor(containingCGPoint point: CGPoint) -> MonitorSnapshot? {
        lock.withLock { $0.monitors.first(where: { !$0.isMirrored && $0.frame.contains(point) }) }
    }

    func monitor(containingCGRect rect: CGRect) -> MonitorSnapshot? {
        lock.withLock { state in
            let candidates = state.monitors.filter { !$0.isMirrored }
            var best: MonitorSnapshot?
            var bestArea: CGFloat = 0
            for monitor in candidates {
                let intersection = monitor.frame.intersection(rect)
                if !intersection.isNull && !intersection.isEmpty {
                    let area = intersection.width * intersection.height
                    if area > bestArea {
                        bestArea = area
                        best = monitor
                    }
                }
            }
            return best ?? candidates.first(where: { $0.isMain }) ?? candidates.first
        }
    }

    func safeArea(for displayID: CGDirectDisplayID) -> CGRect? {
        monitor(for: displayID)?.safeAreaFrame
    }

    func subscribeTopologyChanges() -> AsyncStream<DisplayTopologyChange> {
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

// MARK: - M1 Accessibility & Tracker Boundary Doubles

final class E2EFakeAXClient: AXClientProviding, @unchecked Sendable {
    enum TraceEntry: Sendable, Equatable {
        case setEnhancedUI(pid: pid_t, enabled: Bool)
        case setFrame(pid: pid_t, windowID: WindowID, frame: CGRect)
    }

    private struct State: Sendable {
        var trusted: Bool = true
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var focusedWindowByPID: [pid_t: WindowID] = [:]
        var enhancedUIByPID: [pid_t: Bool] = [:]
        var unsupportedEnhancedUIPIDs: Set<pid_t> = []
        var injectedEnumerateErrorByPID: [pid_t: AXClientError] = [:]
        var transientEnumerateErrorsByPID: [pid_t: [AXClientError]] = [:]
        var injectedSetFrameErrorByWindow: [WindowID: AXClientError] = [:]
        var injectedEnhancedUIReadErrorByPID: [pid_t: AXClientError] = [:]
        var observerHandlers: [pid_t: @Sendable (AXObserverNotificationEvent) -> Void] = [:]
        var remoteTokenMap: [Data: WindowID] = [:]

        var enumerateCallCounts: [pid_t: Int] = [:]
        var setFrameHistory: [(pid: pid_t, windowID: WindowID, frame: CGRect)] = []
        var enhancedUITransitions: [(pid: pid_t, enabled: Bool)] = []
        var writeTrace: [TraceEntry] = []
        var raisedWindows: [WindowID] = []
        var focusedWindows: [WindowID] = []
        var closedWindows: [WindowID] = []
        var minimizeHistory: [(minimized: Bool, pid: pid_t, windowID: WindowID)] = []
        var failingMinimizeWindowIDs: Set<WindowID> = []
        var attachCountByPID: [pid_t: Int] = [:]
        var detachCountByPID: [pid_t: Int] = [:]
        var mainThreadCallCount: Int = 0
        var callThreadNames: [String] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(trusted: Bool = true) {
        lock.withLock { $0.trusted = trusted }
    }

    func setTrusted(_ trusted: Bool) { lock.withLock { $0.trusted = trusted } }
    func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) { lock.withLock { $0.windowsByPID[pid] = windows } }
    func setEnhancedUI(_ enabled: Bool, for pid: pid_t) { lock.withLock { $0.enhancedUIByPID[pid] = enabled } }

    func setEnhancedUIUnsupported(_ unsupported: Bool, for pid: pid_t) {
        lock.withLock { state in
            if unsupported {
                state.unsupportedEnhancedUIPIDs.insert(pid)
            } else {
                state.unsupportedEnhancedUIPIDs.remove(pid)
            }
        }
    }

    func setEnumerateError(_ error: AXClientError?, for pid: pid_t) {
        lock.withLock { $0.injectedEnumerateErrorByPID[pid] = error }
    }

    func enqueueTransientEnumerateError(_ error: AXClientError, for pid: pid_t) {
        lock.withLock { $0.transientEnumerateErrorsByPID[pid, default: []].append(error) }
    }

    func setFrameError(_ error: AXClientError?, for windowID: WindowID) {
        lock.withLock { $0.injectedSetFrameErrorByWindow[windowID] = error }
    }

    func setEnhancedUIReadError(_ error: AXClientError?, for pid: pid_t) {
        lock.withLock { $0.injectedEnhancedUIReadErrorByPID[pid] = error }
    }

    func setRemoteToken(_ token: Data, resolvesTo windowID: WindowID) {
        lock.withLock { $0.remoteTokenMap[token] = windowID }
    }

    var enhancedUITransitions: [(pid: pid_t, enabled: Bool)] { lock.withLock { $0.enhancedUITransitions } }
    var writeTrace: [TraceEntry] { lock.withLock { $0.writeTrace } }
    var setFrameHistory: [(pid: pid_t, windowID: WindowID, frame: CGRect)] { lock.withLock { $0.setFrameHistory } }
    var mainThreadCallCount: Int { lock.withLock { $0.mainThreadCallCount } }
    var callThreadNames: [String] { lock.withLock { $0.callThreadNames } }
    var raisedWindows: [WindowID] { lock.withLock { $0.raisedWindows } }
    var focusedWindows: [WindowID] { lock.withLock { $0.focusedWindows } }
    var closedWindows: [WindowID] { lock.withLock { $0.closedWindows } }
    var minimizeHistory: [(minimized: Bool, pid: pid_t, windowID: WindowID)] { lock.withLock { $0.minimizeHistory } }

    func setFailingMinimize(_ failing: Bool, for windowID: WindowID) {
        lock.withLock { state in
            if failing {
                state.failingMinimizeWindowIDs.insert(windowID)
            } else {
                state.failingMinimizeWindowIDs.remove(windowID)
            }
        }
    }

    func enumerateCount(for pid: pid_t) -> Int { lock.withLock { $0.enumerateCallCounts[pid, default: 0] } }
    func attachCount(for pid: pid_t) -> Int { lock.withLock { $0.attachCountByPID[pid, default: 0] } }
    func detachCount(for pid: pid_t) -> Int { lock.withLock { $0.detachCountByPID[pid, default: 0] } }
    func currentEnhancedUI(for pid: pid_t) -> Bool { lock.withLock { $0.enhancedUIByPID[pid] ?? false } }

    func simulateEvent(_ event: AXObserverNotificationEvent) {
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

    func isProcessTrusted() -> Bool {
        lock.withLock { $0.trusted }
    }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.enumerateCallCounts[pid, default: 0] += 1
            if var queue = state.transientEnumerateErrorsByPID[pid], !queue.isEmpty {
                let err = queue.removeFirst()
                state.transientEnumerateErrorsByPID[pid] = queue
                throw err
            }
            if let error = state.injectedEnumerateErrorByPID[pid] {
                throw error
            }
            return state.windowsByPID[pid] ?? []
        }
    }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if var queue = state.transientEnumerateErrorsByPID[pid], !queue.isEmpty {
                let err = queue.removeFirst()
                state.transientEnumerateErrorsByPID[pid] = queue
                throw err
            }
            if let error = state.injectedEnumerateErrorByPID[pid] {
                throw error
            }
            return state.windowsByPID[pid]?.first(where: { $0.windowID == windowID })
        }
    }

    func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        recordThreadContext()
        return try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            return state.focusedWindowByPID[pid]
                ?? state.windowsByPID[pid]?.first(where: \.isFocused)?.windowID
        }
    }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        recordThreadContext()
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
            let updated = AXWindowSnapshot(
                windowID: old.windowID,
                pid: old.pid,
                title: old.title,
                role: old.role,
                subrole: old.subrole,
                identifier: old.identifier,
                frame: frame,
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
            state.writeTrace.append(.setFrame(pid: pid, windowID: windowID, frame: frame))
            return frame
        }
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.raisedWindows.append(windowID)
        }
    }

    func focusWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.focusedWindowByPID[pid] = windowID
            state.focusedWindows.append(windowID)
        }
    }

    func closeWindow(pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            state.closedWindows.append(windowID)
        }
    }

    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if state.failingMinimizeWindowIDs.contains(windowID) {
                throw AXClientError.cannotComplete(pid)
            }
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
            state.minimizeHistory.append((minimized: minimized, pid: pid, windowID: windowID))
        }
    }

    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool {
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

    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {
        recordThreadContext()
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if state.unsupportedEnhancedUIPIDs.contains(pid) {
                throw AXClientError.attributeUnsupported("AXEnhancedUserInterface")
            }
            state.enhancedUIByPID[pid] = enabled
            state.enhancedUITransitions.append((pid: pid, enabled: enabled))
            state.writeTrace.append(.setEnhancedUI(pid: pid, enabled: enabled))
        }
    }

    func attachObserver(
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

    func detachObserver(pid: pid_t) throws {
        recordThreadContext()
        lock.withLock { state in
            state.observerHandlers.removeValue(forKey: pid)
            state.detachCountByPID[pid, default: 0] += 1
        }
    }

    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? {
        lock.withLock { $0.remoteTokenMap[token] }
    }
}

final class E2EFakeAppVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    private struct State: Sendable {
        var statuses: [pid_t: AppVisibilityStatus] = [:]
        var declineHidePIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setStatus(_ status: AppVisibilityStatus, for pid: pid_t) {
        lock.withLock { $0.statuses[pid] = status }
    }

    func setDeclineHide(_ decline: Bool, for pid: pid_t) {
        lock.withLock { state in
            if decline {
                state.declineHidePIDs.insert(pid)
            } else {
                state.declineHidePIDs.remove(pid)
            }
        }
    }

    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statuses[pid] ?? .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCalls.append(pid)
            if state.declineHidePIDs.contains(pid) {
                return false
            }
            state.statuses[pid] = .hidden
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCalls.append(pid)
            state.statuses[pid] = .visible
            return true
        }
    }
}

final class E2EFakeCompositorUpdateFreezer: CompositorUpdateFreezing, @unchecked Sendable {
    private struct State: Sendable {
        var disableCount: Int = 0
        var reenableCount: Int = 0
        var activeTokens: Set<CompositorFreezeToken> = []
        var balancedHistory: [String] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var disableCount: Int { lock.withLock { $0.disableCount } }
    var reenableCount: Int { lock.withLock { $0.reenableCount } }
    var activeTokenCount: Int { lock.withLock { $0.activeTokens.count } }
    var history: [String] { lock.withLock { $0.balancedHistory } }

    func disableUpdates() -> CompositorFreezeToken? {
        let token = CompositorFreezeToken()
        lock.withLock { state in
            state.disableCount += 1
            state.activeTokens.insert(token)
            state.balancedHistory.append("disable")
        }
        return token
    }

    func reenableUpdates(_ token: CompositorFreezeToken) {
        lock.withLock { state in
            state.reenableCount += 1
            state.activeTokens.remove(token)
            state.balancedHistory.append("reenable")
        }
    }
}

final class E2EFakeRunningApplicationProvider: RunningApplicationProviding, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[RunningApplicationDescriptor]>

    init(apps: [RunningApplicationDescriptor] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: apps)
    }

    func setApplications(_ apps: [RunningApplicationDescriptor]) {
        lock.withLock { $0 = apps }
    }

    func runningApplications() -> [RunningApplicationDescriptor] {
        lock.withLock { $0 }
    }

    func application(for pid: pid_t) -> RunningApplicationDescriptor? {
        lock.withLock { $0.first(where: { $0.pid == pid }) }
    }
}

final class E2EFakeWindowCloseVerifier: WindowCloseVerifying, @unchecked Sendable {
    private struct Key: Hashable, Sendable {
        let windowID: WindowID
        let pid: pid_t
    }

    private let lock = OSAllocatedUnfairLock(initialState: Set<Key>())

    init(presentWindows: [(WindowID, pid_t)] = []) {
        lock.withLock { set in
            for (wid, pid) in presentWindows {
                set.insert(Key(windowID: wid, pid: pid))
            }
        }
    }

    func setPresent(_ present: Bool, windowID: WindowID, pid: pid_t) {
        let key = Key(windowID: windowID, pid: pid)
        lock.withLock { set in
            if present {
                set.insert(key)
            } else {
                set.remove(key)
            }
        }
    }

    func isWindowPresentInWindowServer(windowID: WindowID, pid: pid_t) -> Bool {
        lock.withLock { $0.contains(Key(windowID: windowID, pid: pid)) }
    }
}

// MARK: - M2-Base SkyLight, FileLock & Watchdog Doubles

final class E2EFakeSkyLightBridge: SkyLightBridging, @unchecked Sendable {
    struct State: Sendable {
        var capabilities: SkyLightCapabilities
        var connectionID: CGSConnectionID = 1001
        var failMainConnection: Bool = false
        var failDisableUpdate: Bool = false
        var failReenableUpdate: Bool = false
        var failSpaceCreate: Bool = false
        var failSpaceMove: Bool = false
        var failMoveToManagedSpace: Bool = false
        var failSetWindowAlpha: Bool = false
        var failSpaceDestroy: Bool = false

        var disableUpdateCount: Int = 0
        var reenableUpdateCount: Int = 0
        var freezeHistory: [String] = []

        var nextPrivateSpaceID: CGSSpaceID = 9000
        var privateSpaces: Set<CGSSpaceID> = []
        var destroyedSpaces: [CGSSpaceID] = []
        var spaceLevels: [CGSSpaceID: Int32] = [:]
        var managedDisplays: [ManagedDisplaySpacesSnapshot] = []
        var windowSpaces: [WindowID: Set<CGSSpaceID>] = [:]
        var windowAlphas: [WindowID: Float] = [:]
        var activeMenuBarDisplay: String?
        var displayUUIDByID: [CGDirectDisplayID: String] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        capabilities: SkyLightCapabilities = .full,
        managedDisplays: [ManagedDisplaySpacesSnapshot] = [
            ManagedDisplaySpacesSnapshot(
                displayIdentifier: "DISPLAY-PRIMARY-UUID",
                currentSpaceID: 1,
                spaces: [
                    SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1"),
                    SkyLightSpaceDescriptor(spaceID: 2, type: .user, uuid: "SPACE-2"),
                ]
            )
        ]
    ) {
        var initial = State(capabilities: capabilities)
        initial.managedDisplays = managedDisplays
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func configure(_ body: @Sendable (inout State) -> Void) { lock.withLock { body(&$0) } }
    func snapshot() -> State { lock.withLock { $0 } }

    var isAvailable: Bool {
        lock.withLock { $0.capabilities.frameworkLoaded && $0.capabilities.connection }
    }

    var capabilities: SkyLightCapabilities {
        lock.withLock { $0.capabilities }
    }

    func mainConnectionID() -> CGSConnectionID? {
        lock.withLock { state in
            guard state.capabilities.frameworkLoaded,
                  state.capabilities.connection,
                  !state.failMainConnection else {
                return nil
            }
            return state.connectionID
        }
    }

    func disableUpdate(connectionID: CGSConnectionID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.updateFreeze, !state.failDisableUpdate else { return -1 }
            state.disableUpdateCount += 1
            state.freezeHistory.append("disable")
            return 0
        }
    }

    func reenableUpdate(connectionID: CGSConnectionID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.updateFreeze, !state.failReenableUpdate else { return -1 }
            state.reenableUpdateCount += 1
            state.freezeHistory.append("reenable")
            return 0
        }
    }

    func copySpacesForWindows(
        connectionID: CGSConnectionID,
        mask: CGSSpaceMask,
        windowIDs: [WindowID]
    ) -> [CGSSpaceID] {
        lock.withLock { state in
            guard state.capabilities.windowSpaces else { return [] }
            var result: [CGSSpaceID] = []
            for wid in windowIDs {
                let sids = state.windowSpaces[wid] ?? []
                for sid in sids.sorted() {
                    if mask == .allSpaces || !state.privateSpaces.contains(sid) {
                        result.append(sid)
                    }
                }
            }
            return result
        }
    }

    func setWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID, alpha: Float) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.windowAlpha, !state.failSetWindowAlpha else { return -1 }
            state.windowAlphas[windowID] = alpha
            return 0
        }
    }

    func getWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID) -> Float? {
        lock.withLock { state in
            guard state.capabilities.windowAlpha else { return nil }
            return state.windowAlphas[windowID] ?? 1.0
        }
    }

    func copyManagedDisplaySpaces(connectionID: CGSConnectionID) -> [ManagedDisplaySpacesSnapshot] {
        lock.withLock { state in
            guard state.capabilities.managedDisplaySpaces else { return [] }
            return state.managedDisplays
        }
    }

    func setActiveMenuBarDisplayIdentifier(connectionID: CGSConnectionID, identifier: String) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.menuBarDisplaySwitch else { return -1 }
            state.activeMenuBarDisplay = identifier
            return 0
        }
    }

    func spaceCreate(connectionID: CGSConnectionID, type: Int32) -> CGSSpaceID? {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle, !state.failSpaceCreate else { return nil }
            let sid = state.nextPrivateSpaceID
            state.nextPrivateSpaceID += 1
            state.privateSpaces.insert(sid)
            return sid
        }
    }

    func spaceDestroy(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failSpaceDestroy,
                  state.privateSpaces.remove(spaceID) != nil else {
                return -1
            }
            state.destroyedSpaces.append(spaceID)
            return 0
        }
    }

    func spaceSetAbsoluteLevel(connectionID: CGSConnectionID, spaceID: CGSSpaceID, level: Int32) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle else { return -1 }
            state.spaceLevels[spaceID] = level
            return 0
        }
    }

    func spaceGetType(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> SkyLightSpaceType {
        lock.withLock { state in
            if state.privateSpaces.contains(spaceID) {
                return .privateSpace
            }
            for display in state.managedDisplays {
                if let match = display.spaces.first(where: { $0.spaceID == spaceID }) {
                    return match.type
                }
            }
            return .unknown
        }
    }

    func spaceAddWindowsAndRemoveFromSpaces(
        connectionID: CGSConnectionID,
        spaceID: CGSSpaceID,
        windowIDs: [WindowID],
        mask: CGSSpaceMask
    ) -> Bool {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failSpaceMove,
                  spaceID != 0,
                  !windowIDs.isEmpty else {
                return false
            }
            for wid in windowIDs {
                state.windowSpaces[wid] = [spaceID]
            }
            return true
        }
    }

    func moveWindowsToManagedSpace(
        connectionID: CGSConnectionID,
        windowIDs: [WindowID],
        spaceID: CGSSpaceID
    ) -> Bool {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failMoveToManagedSpace,
                  spaceID != 0,
                  !windowIDs.isEmpty else {
                return false
            }
            for wid in windowIDs {
                state.windowSpaces[wid] = [spaceID]
            }
            return true
        }
    }

    func displayIdentifier(for displayID: CGDirectDisplayID) -> String? {
        lock.withLock { $0.displayUUIDByID[displayID] }
    }
}

final class E2EFakeWindowMiniaturizer: WindowMiniaturizing, @unchecked Sendable {
    struct State: Sendable {
        var miniaturizedWindows: Set<WindowID> = []
        var unminiaturizedHistory: [WindowID] = []
        var failMiniaturize: Bool = false
        var failUnminiaturize: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func configure(_ body: @Sendable (inout State) -> Void) { lock.withLock { body(&$0) } }
    func snapshot() -> State { lock.withLock { $0 } }

    func miniaturize(windowID: WindowID) -> Bool {
        lock.withLock { state in
            guard !state.failMiniaturize else { return false }
            state.miniaturizedWindows.insert(windowID)
            return true
        }
    }

    func unminiaturize(windowID: WindowID) -> Bool {
        lock.withLock { state in
            guard !state.failUnminiaturize else { return false }
            state.miniaturizedWindows.remove(windowID)
            state.unminiaturizedHistory.append(windowID)
            return true
        }
    }
}

final class E2EFakeWindowFrameParker: WindowFrameParking, @unchecked Sendable {
    struct State: Sendable {
        var frames: [WindowID: PersistedRect] = [:]
        var parkedWindows: Set<WindowID> = []
        var restoredFrames: [WindowID: PersistedRect] = [:]
        var failPark: Bool = false
        var failRestore: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func configure(_ body: @Sendable (inout State) -> Void) { lock.withLock { body(&$0) } }
    func snapshot() -> State { lock.withLock { $0 } }

    func readFrame(of windowID: WindowID) -> PersistedRect? {
        lock.withLock { $0.frames[windowID] }
    }

    func parkOffscreen(windowID: WindowID, originalFrame: PersistedRect?) -> Bool {
        lock.withLock { state in
            guard !state.failPark else { return false }
            if let originalFrame {
                state.frames[windowID] = originalFrame
            }
            state.parkedWindows.insert(windowID)
            return true
        }
    }

    func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        lock.withLock { state in
            guard !state.failRestore else { return false }
            state.parkedWindows.remove(windowID)
            state.frames[windowID] = originalFrame
            state.restoredFrames[windowID] = originalFrame
            return true
        }
    }
}

final class E2EFakeWatchdogProcessSpawner: WatchdogProcessSpawning, @unchecked Sendable {
    struct SpawnCall: Sendable, Equatable {
        let executablePath: String
        let arguments: [String]
        let assignedPID: Int32
    }

    private struct State: Sendable {
        var nextPID: Int32 = 42000
        var spawnCalls: [SpawnCall] = []
        var alivePIDs: Set<Int32> = []
        var terminatedPIDs: [Int32] = []
        var failSpawn: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setFailSpawn(_ fail: Bool) { lock.withLock { $0.failSpawn = fail } }
    var spawnCalls: [SpawnCall] { lock.withLock { $0.spawnCalls } }
    var terminatedPIDs: [Int32] { lock.withLock { $0.terminatedPIDs } }

    func spawnWatchdog(executablePath: String, arguments: [String]) throws -> Int32 {
        try lock.withLock { state in
            if state.failSpawn {
                throw WatchdogSpawnError.spawnFailed(errno: EAGAIN)
            }
            let pid = state.nextPID
            state.nextPID += 1
            state.alivePIDs.insert(pid)
            state.spawnCalls.append(
                SpawnCall(executablePath: executablePath, arguments: arguments, assignedPID: pid)
            )
            return pid
        }
    }

    func isProcessAlive(pid: Int32) -> Bool {
        lock.withLock { $0.alivePIDs.contains(pid) }
    }

    func terminateProcess(pid: Int32) {
        lock.withLock { state in
            state.alivePIDs.remove(pid)
            state.terminatedPIDs.append(pid)
        }
    }
}

final class E2EFakeNativeSpaceObserver: NativeSpaceObserving, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    func startObserving(onActiveSpaceDidChange: @escaping @Sendable () -> Void) {
        lock.withLock { $0 = onActiveSpaceDidChange }
    }

    func stopObserving() {
        lock.withLock { $0 = nil }
    }

    func triggerSpaceChange() {
        let handler = lock.withLock { $0 }
        handler?()
    }
}

/// Shared in-memory lock coordinator to test multi-handle `FileLocking` contention deterministically.
final class E2EInMemoryFileLockHub: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    func tryAcquire(ownerID: UUID) -> Bool {
        lock.withLock { holder in
            if holder == nil || holder == ownerID {
                holder = ownerID
                return true
            }
            return false
        }
    }

    func release(ownerID: UUID) {
        lock.withLock { holder in
            if holder == ownerID {
                holder = nil
            }
        }
    }

    func isLockedByOther(ownerID: UUID) -> Bool {
        lock.withLock { holder in
            guard let holder else { return false }
            return holder != ownerID
        }
    }
}

final class E2EInMemoryFileLock: FileLocking, @unchecked Sendable {
    private let hub: E2EInMemoryFileLockHub
    private let ownerID = UUID()
    private let localHeld = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(hub: E2EInMemoryFileLockHub = E2EInMemoryFileLockHub()) {
        self.hub = hub
    }

    var isHeld: Bool { localHeld.withLock { $0 } }

    func tryAcquireExclusive() throws -> Bool {
        let acquired = hub.tryAcquire(ownerID: ownerID)
        if acquired {
            localHeld.withLock { $0 = true }
        }
        return acquired
    }

    func acquireExclusive() throws {
        guard try tryAcquireExclusive() else {
            throw FileLockError.lockFailed(path: "in-memory-lock", errno: EWOULDBLOCK)
        }
    }

    func isLockedByAnotherProcess() throws -> Bool {
        hub.isLockedByOther(ownerID: ownerID)
    }

    func release() {
        localHeld.withLock { $0 = false }
        hub.release(ownerID: ownerID)
    }
}

// MARK: - M4-Input Boundary Doubles

final class E2ERecordingActionDispatcher: ActionDispatching, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[ShortcutAction]>(initialState: [])

    var dispatchedActions: [ShortcutAction] { lock.withLock { $0 } }

    func dispatch(_ action: ShortcutAction) {
        lock.withLock { $0.append(action) }
    }

    func clear() {
        lock.withLock { $0.removeAll() }
    }
}

/// Composes `DesktopExposureProviding` gating around an inner `ActionDispatching` sink (RL4).
final class E2EDesktopExposureGatedDispatcher: ActionDispatching, @unchecked Sendable {
    private let exposureProvider: any DesktopExposureProviding
    private let inner: any ActionDispatching
    private let blockedCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    init(exposureProvider: any DesktopExposureProviding, inner: any ActionDispatching) {
        self.exposureProvider = exposureProvider
        self.inner = inner
    }

    var blockedCount: Int { blockedCountLock.withLock { $0 } }

    func dispatch(_ action: ShortcutAction) {
        if exposureProvider.isExposureActive {
            blockedCountLock.withLock { $0 += 1 }
            return
        }
        inner.dispatch(action)
    }
}

final class E2EFakeEventTapManager: EventTapManaging, @unchecked Sendable {
    private struct State: Sendable {
        var isRunning: Bool = false
        var timeoutRecoveryCount: Int = 0
        var handler: EventTapCallback?
        var startCount: Int = 0
        var stopCount: Int = 0
        var shouldFailOnStart: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(shouldFailOnStart: Bool = false) {
        self.lock = OSAllocatedUnfairLock(initialState: State(shouldFailOnStart: shouldFailOnStart))
    }

    var isRunning: Bool { lock.withLock { $0.isRunning } }
    var timeoutRecoveryCount: Int { lock.withLock { $0.timeoutRecoveryCount } }
    var startCount: Int { lock.withLock { $0.startCount } }
    var stopCount: Int { lock.withLock { $0.stopCount } }

    func setShouldFailOnStart(_ fail: Bool) { lock.withLock { $0.shouldFailOnStart = fail } }

    func start(eventMask: CGEventMask, handler: @escaping EventTapCallback) throws {
        try lock.withLock { state in
            if state.shouldFailOnStart {
                throw EventTapError.tapCreationFailed
            }
            if state.isRunning {
                throw EventTapError.alreadyRunning
            }
            state.isRunning = true
            state.handler = handler
            state.startCount += 1
        }
    }

    func stop() {
        lock.withLock { state in
            state.isRunning = false
            state.handler = nil
            state.stopCount += 1
        }
    }

    @discardableResult
    func emit(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        let handler = lock.withLock { state -> EventTapCallback? in
            guard state.isRunning else { return nil }
            return state.handler
        }
        return handler?(snapshot) ?? .passThrough
    }

    func simulateTimeoutReenable() {
        lock.withLock { state in
            guard state.isRunning else { return }
            state.timeoutRecoveryCount += 1
        }
    }
}

final class E2EFakeCarbonHotKeyRegister: CarbonHotKeyRegistering, @unchecked Sendable {
    private struct State: Sendable {
        var handler: (@Sendable (UInt32) -> Void)?
        var registrations: [UInt32: ShortcutKeyCombo] = [:]
        var unregisterAllCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var registrations: [UInt32: ShortcutKeyCombo] { lock.withLock { $0.registrations } }
    var unregisterAllCount: Int { lock.withLock { $0.unregisterAllCount } }

    func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
        lock.withLock { $0.handler = handler }
    }

    @discardableResult
    func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
        try lock.withLock { state in
            if state.registrations[id] != nil {
                throw CarbonHotKeyError.duplicateHotKeyID(id)
            }
            state.registrations[id] = combo
            return RegisteredHotKeyToken(id: id)
        }
    }

    func unregister(id: UInt32) {
        lock.withLock { _ = $0.registrations.removeValue(forKey: id) }
    }

    func unregisterAll() {
        lock.withLock { state in
            state.registrations.removeAll()
            state.unregisterAllCount += 1
        }
    }

    @discardableResult
    func trigger(combo: ShortcutKeyCombo) -> Bool {
        let match = lock.withLock { state -> (UInt32, (@Sendable (UInt32) -> Void)?)? in
            guard let id = state.registrations.first(where: { $0.value == combo })?.key else {
                return nil
            }
            return (id, state.handler)
        }
        guard let (id, handler) = match else { return false }
        handler?(id)
        return true
    }
}

final class E2EFakeSymbolicHotKeyDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private struct State: Sendable {
        var states: [SymbolicHotKeyID: Bool]
        var setCalls: [(id: SymbolicHotKeyID, enabled: Bool)] = []
        var failMutations: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialStates: [SymbolicHotKeyID: Bool] = [:]) {
        self.lock = OSAllocatedUnfairLock(initialState: State(states: initialStates))
    }

    var setCalls: [(id: SymbolicHotKeyID, enabled: Bool)] { lock.withLock { $0.setCalls } }

    func setFailMutations(_ fail: Bool) { lock.withLock { $0.failMutations = fail } }
    func currentState(_ id: SymbolicHotKeyID) -> Bool? { lock.withLock { $0.states[id] } }

    func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        lock.withLock { $0.states[id] }
    }

    @discardableResult
    func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        lock.withLock { state in
            state.setCalls.append((id: id, enabled: enabled))
            if state.failMutations {
                return false
            }
            state.states[id] = enabled
            return true
        }
    }
}

final class E2EFakeMultitouchFrameProvider: MultitouchFrameProviding, @unchecked Sendable {
    private struct State: Sendable {
        var isFrameworkAvailable: Bool
        var deviceCount: Int
        var isMonitoring: Bool = false
        var handler: MultitouchFrameHandler?
        var refreshCount: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(isFrameworkAvailable: Bool = true, deviceCount: Int = 1) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(isFrameworkAvailable: isFrameworkAvailable, deviceCount: deviceCount)
        )
    }

    var isFrameworkAvailable: Bool { lock.withLock { $0.isFrameworkAvailable } }
    var isMonitoring: Bool { lock.withLock { $0.isMonitoring } }
    var refreshCount: Int { lock.withLock { $0.refreshCount } }

    func setFrameworkAvailable(_ available: Bool) { lock.withLock { $0.isFrameworkAvailable = available } }
    func setDeviceCount(_ count: Int) { lock.withLock { $0.deviceCount = count } }

    @discardableResult
    func startMonitoring(handler: @escaping MultitouchFrameHandler) throws -> Int {
        try lock.withLock { state in
            guard state.isFrameworkAvailable else {
                throw MultitouchBridgeError.frameworkUnavailable
            }
            state.isMonitoring = true
            state.handler = handler
            return state.deviceCount
        }
    }

    func stopMonitoring() {
        lock.withLock { state in
            state.isMonitoring = false
            state.handler = nil
        }
    }

    func activeDeviceCount() -> Int {
        lock.withLock { $0.deviceCount }
    }

    @discardableResult
    func refreshDevices() -> Int {
        lock.withLock { state in
            state.refreshCount += 1
            return state.deviceCount
        }
    }

    func emit(_ frame: MultitouchFrame) {
        let handler = lock.withLock { state -> MultitouchFrameHandler? in
            guard state.isMonitoring else { return nil }
            return state.handler
        }
        handler?(frame)
    }
}

final class E2EFakeDesktopExposureSampler: DesktopExposureSampling, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<DesktopExposureState>

    init(initialState: DesktopExposureState = .none) {
        self.lock = OSAllocatedUnfairLock(initialState: initialState)
    }

    func setState(_ state: DesktopExposureState) { lock.withLock { $0 = state } }

    func sampleExposureState() -> DesktopExposureState {
        lock.withLock { $0 }
    }
}

final class E2EFakeDesktopExposureProvider: DesktopExposureProviding, @unchecked Sendable {
    private struct State: Sendable {
        var activeState: DesktopExposureState
        var observers: [UUID: @Sendable (Bool) -> Void] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialState: DesktopExposureState = .none) {
        self.lock = OSAllocatedUnfairLock(initialState: State(activeState: initialState))
    }

    var isExposureActive: Bool { lock.withLock { $0.activeState != .none } }
    var activeState: DesktopExposureState { lock.withLock { $0.activeState } }

    func setActiveState(_ newState: DesktopExposureState) {
        let (changed, observers) = lock.withLock { state -> (Bool?, [@Sendable (Bool) -> Void]) in
            let wasActive = state.activeState != .none
            state.activeState = newState
            let isNowActive = newState != .none
            if wasActive != isNowActive {
                return (isNowActive, Array(state.observers.values))
            }
            return (nil, [])
        }
        if let changed {
            for observer in observers {
                observer(changed)
            }
        }
    }

    @discardableResult
    func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let token = UUID()
        lock.withLock { $0.observers[token] = observer }
        return token
    }

    func removeObserver(_ token: UUID) {
        lock.withLock { _ = $0.observers.removeValue(forKey: token) }
    }
}

final class E2EFakeWindowHitTester: WindowHitTesting, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[DraggedWindowCandidate]>

    init(windows: [DraggedWindowCandidate] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: windows)
    }

    func setWindows(_ windows: [DraggedWindowCandidate]) { lock.withLock { $0 = windows } }

    func windowCandidate(at point: CGPoint) -> DraggedWindowCandidate? {
        lock.withLock { windows in
            windows.first { $0.frame.contains(point) }
        }
    }
}

struct E2EFakeScreenBoundsProvider: ScreenBoundsProviding, Sendable {
    let frames: [CGRect]

    init(frames: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 900)]) {
        self.frames = frames
    }

    func screenFrames() -> [CGRect] {
        frames
    }
}

struct E2EFakeKeyCodeTranslator: KeyCodeTranslating, Sendable {
    private let overrides: [UInt16: String]

    init(overrides: [UInt16: String] = [:]) {
        self.overrides = overrides
    }

    func keyLabel(for keyCode: UInt16, modifiers: ShortcutModifiers) -> String {
        if let custom = overrides[keyCode] {
            return custom
        }
        return LiveUCKeyTranslator.specialKeyName(for: keyCode) ?? "K\(keyCode)"
    }
}
