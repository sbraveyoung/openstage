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

/// Live `CGWindowListCopyWindowInfo` sampler detecting Dock Mission Control, App Exposé, and Show Desktop overlays
/// without requiring AX calls on the main thread (Red Line 1) or Screen Recording TCC.
public final class LiveDesktopExposureSampler: DesktopExposureSampling, @unchecked Sendable {
    private let baselineLock: OSAllocatedUnfairLock<Set<CGWindowID>>

    public init(persistentDockSurfaceIDs: Set<CGWindowID>? = nil) {
        let initialBaseline: Set<CGWindowID>
        if let persistentDockSurfaceIDs {
            initialBaseline = persistentDockSurfaceIDs
        } else if let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            initialBaseline = Self.extractPersistentDockSurfaceIDs(from: windowInfo)
        } else {
            initialBaseline = []
        }
        self.baselineLock = OSAllocatedUnfairLock(initialState: initialBaseline)
    }

    public var persistentDockSurfaceIDs: Set<CGWindowID> {
        baselineLock.withLock { $0 }
    }

    public func refreshPersistentDockBaseline() {
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let ids = Self.extractPersistentDockSurfaceIDs(from: windowInfo)
        baselineLock.withLock { $0.formUnion(ids) }
    }

    public static func extractPersistentDockSurfaceIDs(from windowList: [[String: Any]]) -> Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        for entry in windowList {
            guard let owner = entry[kCGWindowOwnerName as String] as? String,
                  owner == "Dock",
                  let rawID = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue
                ?? (entry[kCGWindowLayer as String] as? Int)
                ?? 0
            let name = (entry[kCGWindowName as String] as? String ?? "").lowercased()
            if layer <= 0 || name.contains("wallpaper") || name.contains("desktop picture") || name == "dock" {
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
            persistentDockSurfaceIDs: baseline
        )
    }

    public static func classifyWindowList(
        _ windowList: [[String: Any]],
        screenBounds: [CGRect],
        persistentDockSurfaceIDs: Set<CGWindowID> = []
    ) -> DesktopExposureState {
        let fallbackBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let activeScreens = screenBounds.isEmpty ? [fallbackBounds] : screenBounds

        for entry in windowList {
            guard let owner = entry[kCGWindowOwnerName as String] as? String,
                  owner == "Dock" else {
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
            // macOS Dock owns full-screen wallpaper/desktop picture surfaces on layer <= 0.
            // Mission Control, App Exposé, and Show Desktop always reside on elevated exposure layers (> 0).
            guard layer > 0 else {
                continue
            }

            let name = (entry[kCGWindowName as String] as? String ?? "").lowercased()
            if name.contains("wallpaper") || name.contains("desktop picture") {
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

            let isExposureLayer = [17, 18, 19, 20, 21, 101].contains(layer)
            guard isExposureLayer else {
                continue
            }

            // Exclude the standard Dock bar window when it sits on normal/dock layer without full-screen coverage.
            if !coversMajorScreenArea && (name == "dock" || name.isEmpty) && layer <= 20 {
                continue
            }

            if name.contains("show desktop") || layer == 21 {
                return .showDesktop
            }
            if name.contains("application windows") || name.contains("expose") {
                return .applicationWindows
            }
            if coversMajorScreenArea || layer == 18 || layer == 101 || name.contains("mission control") {
                return .missionControl
            }
        }

        return .none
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
        var observers: [UUID: @Sendable (Bool) -> Void] = [:]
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

    public func removeObserver(_ token: UUID) {
        lock.withLock { state in
            _ = state.observers.removeValue(forKey: token)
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

    /// Evaluates current Dock overlay & Space settle state synchronously and notifies observers on transitions.
    @discardableResult
    public func evaluateNow() -> Bool {
        if lock.withLock({ $0.isPausedForSleep }) {
            return isExposureActive
        }
        let sampled = sampler.sampleExposureState()
        let currentDate = now()

        let (isActive, observersToNotify, reschedule): (Bool, [@Sendable (Bool) -> Void], (DispatchSourceTimer, Int)?) = lock.withLock { state in
            state.dockState = sampled
            let active = state.dockState != .none || currentDate < state.spaceTransitionUntil
            var timerReschedule: (DispatchSourceTimer, Int)?
            if !state.isPausedForSleep, let timer = state.timer {
                let desiredMs = active ? state.activePollIntervalMs : state.idlePollIntervalMs
                if desiredMs != state.currentTimerIntervalMs {
                    state.currentTimerIntervalMs = desiredMs
                    timerReschedule = (timer, desiredMs)
                }
            }
            if active != state.lastPublishedActive {
                state.lastPublishedActive = active
                return (active, Array(state.observers.values), timerReschedule)
            }
            return (active, [], timerReschedule)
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
        return isActive
    }

    /// Marks the start of a Space / native fullscreen transition settle window.
    public func notifyActiveSpaceDidChange() {
        let currentDate = now()
        let (observersToNotify, reschedule): ([@Sendable (Bool) -> Void], (DispatchSourceTimer, Int)?) = lock.withLock { state in
            state.spaceTransitionUntil = currentDate.addingTimeInterval(spaceTransitionSettleDuration)
            let active = state.dockState != .none || currentDate < state.spaceTransitionUntil
            var timerReschedule: (DispatchSourceTimer, Int)?
            if active, let timer = state.timer, state.currentTimerIntervalMs != state.activePollIntervalMs {
                state.currentTimerIntervalMs = state.activePollIntervalMs
                timerReschedule = (timer, state.activePollIntervalMs)
            }
            if active != state.lastPublishedActive {
                state.lastPublishedActive = active
                return (Array(state.observers.values), timerReschedule)
            }
            return ([], timerReschedule)
        }

        if let (timer, intervalMs) = reschedule {
            timer.schedule(
                deadline: .now() + .milliseconds(intervalMs),
                repeating: .milliseconds(intervalMs),
                leeway: .milliseconds(min(50, max(10, intervalMs / 4)))
            )
        }

        if !observersToNotify.isEmpty {
            for observer in observersToNotify {
                observer(true)
            }
        }
    }
}
