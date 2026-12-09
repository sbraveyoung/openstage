import AppKit
import CoreGraphics
import Foundation
import os

/// Reason/mode for active desktop exposure or Space transition (Red Line 4).
public enum DesktopExposureState: String, Codable, Sendable, Equatable, Hashable {
    case none
    case missionControl
    case applicationWindows
    case showDesktop
    case nativeFullscreenTransition

    /// Returns `true` only for Dock / WindowManager full-desktop exposures (Mission Control,
    /// App Exposé, Show Desktop) where Desktop-Space tab bars must be ordered out, and `false`
    /// for `.none` and `.nativeFullscreenTransition` (Space swipes where Desktop-Space panels
    /// stay scoped to their Space natively via WindowServer).
    public var isDockExposure: Bool {
        switch self {
        case .missionControl, .applicationWindows, .showDesktop:
            return true
        case .none, .nativeFullscreenTransition:
            return false
        }
    }
}

/// Protocol providing thread-safe Mission Control / Show Desktop / fullscreen transition state (Red Line 4).
public protocol DesktopExposureProviding: Sendable {
    var isExposureActive: Bool { get }
    var activeState: DesktopExposureState { get }
    @discardableResult
    func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID
    func removeObserver(_ token: UUID)
}

/// Protocol abstracting on-screen Dock overlay inspection for deterministic testing.
public protocol DesktopExposureSampling: Sendable {
    func sampleExposureState() -> DesktopExposureState
}

/// Live `CGWindowListCopyWindowInfo` sampler detecting Dock (macOS 14–26) and WindowManager (macOS 27+)
/// Mission Control, App Exposé, and Show Desktop overlays without requiring AX calls on the main thread
/// (Red Line 1) or Screen Recording TCC.
public final class LiveDesktopExposureSampler: DesktopExposureSampling, @unchecked Sendable {
    private static let dockBundleIdentifier = "com.apple.dock"
    private static let windowManagerBundleIdentifier = "com.apple.WindowManager"

    private let baselineLock: OSAllocatedUnfairLock<Set<CGWindowID>>
    private let dockPIDsProvider: @Sendable () -> Set<pid_t>
    private let windowManagerPIDsProvider: @Sendable () -> Set<pid_t>

    public init(
        persistentDockSurfaceIDs: Set<CGWindowID>? = nil,
        dockPIDsProvider: (@Sendable () -> Set<pid_t>)? = nil,
        windowManagerPIDsProvider: (@Sendable () -> Set<pid_t>)? = nil
    ) {
        let resolvedDockPIDsProvider: @Sendable () -> Set<pid_t> = dockPIDsProvider ?? {
            LiveDesktopExposureSampler.liveProcessIDs(bundleIdentifier: LiveDesktopExposureSampler.dockBundleIdentifier)
        }
        let resolvedWMPIDsProvider: @Sendable () -> Set<pid_t> = windowManagerPIDsProvider ?? {
            LiveDesktopExposureSampler.liveProcessIDs(bundleIdentifier: LiveDesktopExposureSampler.windowManagerBundleIdentifier)
        }
        self.dockPIDsProvider = resolvedDockPIDsProvider
        self.windowManagerPIDsProvider = resolvedWMPIDsProvider
        let initialBaseline: Set<CGWindowID>
        if let persistentDockSurfaceIDs {
            initialBaseline = persistentDockSurfaceIDs
        } else if let windowInfo = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
            initialBaseline = Self.extractPersistentDockSurfaceIDs(from: windowInfo, dockPIDs: resolvedDockPIDsProvider())
        } else {
            initialBaseline = []
        }
        self.baselineLock = OSAllocatedUnfairLock(initialState: initialBaseline)
    }

    public var persistentDockSurfaceIDs: Set<CGWindowID> {
        baselineLock.withLock { $0 }
    }

    public func refreshPersistentDockBaseline() {
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let ids = Self.extractPersistentDockSurfaceIDs(from: windowInfo, dockPIDs: dockPIDsProvider())
        baselineLock.withLock { $0.formUnion(ids) }
    }

    public static func extractPersistentDockSurfaceIDs(
        from windowList: [[String: Any]],
        dockPIDs: Set<pid_t> = []
    ) -> Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        for entry in windowList {
            guard isDockWindowEntry(entry, dockPIDs: dockPIDs),
                  let rawID = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue
                ?? (entry[kCGWindowLayer as String] as? Int)
                ?? 0
            let name = (entry[kCGWindowName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if layer <= 0
                || name.contains("wallpaper")
                || name.contains("desktop picture")
                || name.contains("壁纸")
                || name == "dock"
                || name == "程序坞" {
                ids.insert(rawID)
            }
        }
        return ids
    }

    public func sampleExposureState() -> DesktopExposureState {
        let screens = Self.activeDisplayBounds()
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return .none
        }
        let baseline = baselineLock.withLock { $0 }
        return Self.classifyWindowList(
            windowInfo,
            screenBounds: screens,
            persistentDockSurfaceIDs: baseline,
            dockPIDs: dockPIDsProvider(),
            windowManagerPIDs: windowManagerPIDsProvider()
        )
    }

    public static func classifyWindowList(
        _ windowList: [[String: Any]],
        screenBounds: [CGRect],
        persistentDockSurfaceIDs: Set<CGWindowID> = [],
        dockPIDs: Set<pid_t> = [],
        windowManagerPIDs: Set<pid_t> = []
    ) -> DesktopExposureState {
        let fallbackBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let activeScreens = screenBounds.isEmpty ? [fallbackBounds] : screenBounds

        var matchedMissionControl = false
        var sawWindowManagerExposeShield = false

        for entry in windowList {
            let isDock = isDockWindowEntry(entry, dockPIDs: dockPIDs)
            let isWindowManager = !isDock && isWindowManagerWindowEntry(entry, windowManagerPIDs: windowManagerPIDs)
            guard isDock || isWindowManager else {
                continue
            }

            if let rawID = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               persistentDockSurfaceIDs.contains(rawID) {
                continue
            }

            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
                ?? (entry[kCGWindowAlpha as String] as? Double)
                ?? 1.0
            if alpha <= 0.01 {
                continue
            }

            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue
                ?? (entry[kCGWindowLayer as String] as? Int)
                ?? 0
            // Wallpaper, desktop picture, and fullscreen backdrop surfaces reside on layer <= 0.
            // Mission Control, App Exposé, and Show Desktop reside on elevated layers (> 0).
            guard layer > 0 else {
                continue
            }

            let name = (entry[kCGWindowName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if name.contains("wallpaper")
                || name.contains("desktop picture")
                || name.contains("fullscreen backdrop")
                || name.contains("壁纸") {
                continue
            }

            var windowRect = CGRect.zero
            if let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
               let parsedRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) {
                windowRect = parsedRect
            }

            let coversMajorScreenArea = activeScreens.contains { screen in
                windowRect.width >= screen.width * 0.80 && windowRect.height >= screen.height * 0.80
            }

            if isDock {
                // Unconditionally exclude the standard Dock bar window (which spans full screen at layer 20 when autohide=1).
                if layer <= 20 && (name == "dock" || name == "程序坞") {
                    continue
                }

                let isExposureLayer = [17, 18, 19, 20, 21, 101].contains(layer)
                guard isExposureLayer else {
                    continue
                }

                if !coversMajorScreenArea && name.isEmpty && layer <= 20 {
                    continue
                }

                if name.contains("show desktop") || name.contains("显示桌面") || layer == 21 {
                    return .showDesktop
                }
                if name.contains("application windows") || name.contains("应用程序窗口") || name.contains("expose") {
                    return .applicationWindows
                }
                if coversMajorScreenArea
                    || layer == 18
                    || layer == 101
                    || name.contains("mission control")
                    || name.contains("调度中心") {
                    matchedMissionControl = true
                }
            } else {
                // macOS 27+ moves Mission Control / Exposé overlay windows into com.apple.WindowManager
                // (observed live: ExposeShieldWindow at layer 19 full-screen, Spaces Bar at layer 14).
                if name.contains("show desktop") || name.contains("显示桌面") {
                    return .showDesktop
                }
                if name.contains("application windows")
                    || name.contains("应用程序窗口")
                    || name.contains("app expose") {
                    return .applicationWindows
                }
                if layer >= 10 && (
                    name == "spaces bar"
                        || name == "空间栏"
                        || name.contains("mission control")
                        || name.contains("调度中心")
                ) {
                    matchedMissionControl = true
                } else if layer >= 17 && coversMajorScreenArea && name.contains("exposeshield") {
                    sawWindowManagerExposeShield = true
                }
            }
        }

        if matchedMissionControl || sawWindowManagerExposeShield {
            return .missionControl
        }
        return .none
    }

    private static func isDockWindowEntry(_ entry: [String: Any], dockPIDs: Set<pid_t>) -> Bool {
        if !dockPIDs.isEmpty,
           let rawPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
           rawPID > 0 {
            return dockPIDs.contains(rawPID)
        }
        guard let owner = entry[kCGWindowOwnerName as String] as? String else {
            return false
        }
        return owner == "Dock" || owner == "程序坞"
    }

    private static func isWindowManagerWindowEntry(_ entry: [String: Any], windowManagerPIDs: Set<pid_t>) -> Bool {
        if !windowManagerPIDs.isEmpty,
           let rawPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
           rawPID > 0 {
            return windowManagerPIDs.contains(rawPID)
        }
        guard let owner = entry[kCGWindowOwnerName as String] as? String else {
            return false
        }
        return owner == "WindowManager" || owner == "窗口管理器"
    }

    private static func liveProcessIDs(bundleIdentifier: String) -> Set<pid_t> {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        return Set(apps.map(\.processIdentifier).filter { $0 > 0 })
    }

    private static func activeDisplayBounds() -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displayIDs, &displayCount) == .success else {
            return []
        }
        return displayIDs.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
    }
}

private struct WorkspaceObserverBox: @unchecked Sendable {
    let token: NSObjectProtocol
}

/// Red Line 4 gatekeeper tracking Mission Control, App Exposé, Show Desktop, and native fullscreen Space transitions.
public final class DesktopExposureMonitor: DesktopExposureProviding, @unchecked Sendable {
    private struct State {
        var dockState: DesktopExposureState = .none
        var spaceTransitionUntil: Date = .distantPast
        var lastPublishedActive: Bool = false
        var lastPublishedState: DesktopExposureState = .none
        var observers: [UUID: @Sendable (Bool) -> Void] = [:]
        var stateObservers: [UUID: @Sendable (DesktopExposureState) -> Void] = [:]
        var isMonitoring: Bool = false
        var isPausedForSleep: Bool = false
        var activePollIntervalMs: Int = 200
        var idlePollIntervalMs: Int = 1500
        var currentTimerIntervalMs: Int = 200
        var timer: DispatchSourceTimer?
        var workspaceObserver: WorkspaceObserverBox?
        var sleepObservers: [WorkspaceObserverBox] = []
    }

    public var isPausedForSleep: Bool {
        lock.withLock { $0.isPausedForSleep }
    }

    private let sampler: any DesktopExposureSampling
    private let spaceTransitionSettleDuration: TimeInterval
    private let now: @Sendable () -> Date
    private let queue: DispatchQueue
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        sampler: any DesktopExposureSampling = LiveDesktopExposureSampler(),
        spaceTransitionSettleDuration: TimeInterval = 0.45,
        now: @escaping @Sendable () -> Date = { Date() },
        queue: DispatchQueue = DispatchQueue(label: "com.openstage.desktop.exposure", qos: .userInitiated)
    ) {
        self.sampler = sampler
        self.spaceTransitionSettleDuration = max(0, spaceTransitionSettleDuration)
        self.now = now
        self.queue = queue
    }

    deinit {
        stopMonitoring()
    }

    public var isExposureActive: Bool {
        let currentDate = now()
        return lock.withLock { state in
            state.dockState != .none || currentDate < state.spaceTransitionUntil
        }
    }

    public var activeState: DesktopExposureState {
        let currentDate = now()
        return lock.withLock { state in
            if state.dockState != .none {
                return state.dockState
            }
            if currentDate < state.spaceTransitionUntil {
                return .nativeFullscreenTransition
            }
            return .none
        }
    }

    @discardableResult
    public func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let token = UUID()
        lock.withLock { state in
            state.observers[token] = observer
        }
        return token
    }

    @discardableResult
    public func addStateObserver(_ observer: @escaping @Sendable (DesktopExposureState) -> Void) -> UUID {
        let token = UUID()
        lock.withLock { state in
            state.stateObservers[token] = observer
        }
        return token
    }

    public func removeObserver(_ token: UUID) {
        lock.withLock { state in
            _ = state.observers.removeValue(forKey: token)
            _ = state.stateObservers.removeValue(forKey: token)
        }
    }

    public func startMonitoring(
        pollInterval: TimeInterval = 0.2,
        idlePollInterval: TimeInterval = 1.5,
        observeWorkspaceNotifications: Bool = true
    ) {
        let activeMs = max(20, Int(pollInterval * 1000))
        let idleMs = max(activeMs, Int(idlePollInterval * 1000))
        let alreadyMonitoring = lock.withLock { state -> Bool in
            if state.isMonitoring { return true }
            state.isMonitoring = true
            state.activePollIntervalMs = activeMs
            state.idlePollIntervalMs = idleMs
            state.currentTimerIntervalMs = idleMs
            return false
        }
        guard !alreadyMonitoring else { return }

        if observeWorkspaceNotifications {
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.notifyActiveSpaceDidChange()
            }
            let boxed = WorkspaceObserverBox(token: token)
            let sleepTokens = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setPausedForSleep(true)
                },
                center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setPausedForSleep(true)
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setPausedForSleep(false)
                },
                center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.setPausedForSleep(false)
                }
            ].map(WorkspaceObserverBox.init(token:))
            lock.withLock {
                $0.workspaceObserver = boxed
                $0.sleepObservers = sleepTokens
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(idleMs), leeway: .milliseconds(min(500, max(50, idleMs / 3))))
        timer.setEventHandler { [weak self] in
            _ = self?.evaluateNow()
        }
        lock.withLock { $0.timer = timer }
        timer.resume()
    }

    public func setPausedForSleep(_ paused: Bool) {
        let timerToUpdate = lock.withLock { state -> (DispatchSourceTimer, Int?)? in
            state.isPausedForSleep = paused
            guard let timer = state.timer else { return nil }
            return (timer, paused ? nil : state.currentTimerIntervalMs)
        }
        if let (timer, intervalMs) = timerToUpdate {
            if let intervalMs {
                timer.schedule(
                    deadline: .now() + .milliseconds(intervalMs),
                    repeating: .milliseconds(intervalMs),
                    leeway: .milliseconds(min(500, max(50, intervalMs / 3)))
                )
            } else {
                timer.schedule(deadline: .distantFuture)
            }
        }
        if !paused {
            requestOnDemandPoll()
        }
    }

    /// Triggers an immediate on-demand exposure poll on the monitor's background queue.
    public func requestOnDemandPoll() {
        queue.async { [weak self] in
            _ = self?.evaluateNow()
        }
    }

    public func stopMonitoring() {
        let (timer, observerBox, sleepObserverBoxes) = lock.withLock { state -> (DispatchSourceTimer?, WorkspaceObserverBox?, [WorkspaceObserverBox]) in
            state.isMonitoring = false
            state.isPausedForSleep = false
            let t = state.timer
            state.timer = nil
            let tok = state.workspaceObserver
            state.workspaceObserver = nil
            let sleepToks = state.sleepObservers
            state.sleepObservers = []
            return (t, tok, sleepToks)
        }
        timer?.cancel()
        if let observerBox {
            NSWorkspace.shared.notificationCenter.removeObserver(observerBox.token)
        }
        for box in sleepObserverBoxes {
            NSWorkspace.shared.notificationCenter.removeObserver(box.token)
        }
    }

    private static func resolvedExposureState(
        dockState: DesktopExposureState,
        spaceTransitionUntil: Date,
        currentDate: Date
    ) -> DesktopExposureState {
        if dockState != .none {
            return dockState
        }
        if currentDate < spaceTransitionUntil {
            return .nativeFullscreenTransition
        }
        return .none
    }

    /// Evaluates current Dock overlay & Space settle state synchronously and notifies observers on transitions.
    @discardableResult
    public func evaluateNow(overrideDockState: DesktopExposureState? = nil) -> Bool {
        if lock.withLock({ $0.isPausedForSleep }) {
            return isExposureActive
        }
        let sampled = overrideDockState ?? sampler.sampleExposureState()
        let currentDate = now()

        let (isActive, resolvedState, observersToNotify, stateObserversToNotify, reschedule): (
            Bool,
            DesktopExposureState,
            [@Sendable (Bool) -> Void],
            [@Sendable (DesktopExposureState) -> Void],
            (DispatchSourceTimer, Int)?
        ) = lock.withLock { state in
            state.dockState = sampled
            let resolved = Self.resolvedExposureState(
                dockState: state.dockState,
                spaceTransitionUntil: state.spaceTransitionUntil,
                currentDate: currentDate
            )
            let active = (resolved != .none)
            var timerReschedule: (DispatchSourceTimer, Int)?
            if !state.isPausedForSleep, let timer = state.timer {
                let desiredMs = active ? state.activePollIntervalMs : state.idlePollIntervalMs
                if desiredMs != state.currentTimerIntervalMs {
                    state.currentTimerIntervalMs = desiredMs
                    timerReschedule = (timer, desiredMs)
                }
            }
            var boolCallbacks: [@Sendable (Bool) -> Void] = []
            if active != state.lastPublishedActive {
                state.lastPublishedActive = active
                boolCallbacks = Array(state.observers.values)
            }
            var stateCallbacks: [@Sendable (DesktopExposureState) -> Void] = []
            if resolved != state.lastPublishedState {
                state.lastPublishedState = resolved
                stateCallbacks = Array(state.stateObservers.values)
            }
            return (active, resolved, boolCallbacks, stateCallbacks, timerReschedule)
        }

        if let (timer, intervalMs) = reschedule {
            timer.schedule(
                deadline: .now() + .milliseconds(intervalMs),
                repeating: .milliseconds(intervalMs),
                leeway: .milliseconds(min(500, max(50, intervalMs / 3)))
            )
        }

        for observer in observersToNotify {
            observer(isActive)
        }
        for observer in stateObserversToNotify {
            observer(resolvedState)
        }
        return isActive
    }

    /// Marks the start of a Space / native fullscreen transition settle window.
    public func notifyActiveSpaceDidChange() {
        let currentDate = now()
        let (isActive, resolvedState, observersToNotify, stateObserversToNotify, reschedule): (
            Bool,
            DesktopExposureState,
            [@Sendable (Bool) -> Void],
            [@Sendable (DesktopExposureState) -> Void],
            (DispatchSourceTimer, Int)?
        ) = lock.withLock { state in
            state.spaceTransitionUntil = currentDate.addingTimeInterval(spaceTransitionSettleDuration)
            let resolved = Self.resolvedExposureState(
                dockState: state.dockState,
                spaceTransitionUntil: state.spaceTransitionUntil,
                currentDate: currentDate
            )
            let active = (resolved != .none)
            var timerReschedule: (DispatchSourceTimer, Int)?
            if active, let timer = state.timer, state.currentTimerIntervalMs != state.activePollIntervalMs {
                state.currentTimerIntervalMs = state.activePollIntervalMs
                timerReschedule = (timer, state.activePollIntervalMs)
            }
            var boolCallbacks: [@Sendable (Bool) -> Void] = []
            if active != state.lastPublishedActive {
                state.lastPublishedActive = active
                boolCallbacks = Array(state.observers.values)
            }
            var stateCallbacks: [@Sendable (DesktopExposureState) -> Void] = []
            if resolved != state.lastPublishedState {
                state.lastPublishedState = resolved
                stateCallbacks = Array(state.stateObservers.values)
            }
            return (active, resolved, boolCallbacks, stateCallbacks, timerReschedule)
        }

        if let (timer, intervalMs) = reschedule {
            timer.schedule(
                deadline: .now() + .milliseconds(intervalMs),
                repeating: .milliseconds(intervalMs),
                leeway: .milliseconds(min(50, max(10, intervalMs / 4)))
            )
        }

        for observer in observersToNotify {
            observer(isActive)
        }
        for observer in stateObserversToNotify {
            observer(resolvedState)
        }
    }
}
