import AppKit
import ApplicationServices
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import Combine
import Foundation
import os

// MARK: - Runtime Configuration

/// Controls live OS hooks and on-screen panel ordering so `AppContainer` runs both
/// as a full macOS desktop app (`.live`) and deterministically in headless unit/E2E tests (`.headless`).
public struct AppRuntimeConfiguration: Sendable, Equatable {
    public var orderPanelsOnScreen: Bool
    public var forceVisualEffectFallback: Bool
    public var enableLiveInputHooks: Bool
    public var enableDisplayLink: Bool
    public var observeSystemNotifications: Bool
    public var installStatusItem: Bool
    public var enableCLISocketServer: Bool

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        enableLiveInputHooks: Bool = true,
        enableDisplayLink: Bool = true,
        observeSystemNotifications: Bool = true,
        installStatusItem: Bool = true,
        enableCLISocketServer: Bool? = nil
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.enableLiveInputHooks = enableLiveInputHooks
        self.enableDisplayLink = enableDisplayLink
        self.observeSystemNotifications = observeSystemNotifications
        self.installStatusItem = installStatusItem
        self.enableCLISocketServer = enableCLISocketServer ?? orderPanelsOnScreen
    }

    public static let live = AppRuntimeConfiguration()

    public static let headless = AppRuntimeConfiguration(
        orderPanelsOnScreen: false,
        forceVisualEffectFallback: true,
        enableLiveInputHooks: false,
        enableDisplayLink: false,
        observeSystemNotifications: false,
        installStatusItem: false,
        enableCLISocketServer: false
    )
}

// MARK: - App-Layer Bridging Adapters

@MainActor
final class LaunchAtLoginAdapter: LaunchAtLoginControlling {
    let manager: LaunchAtLoginManager

    init(manager: LaunchAtLoginManager) {
        self.manager = manager
    }

    var isEnabled: Bool { manager.isEnabled }
    var statusDescription: String { manager.status.rawValue }

    func refresh() {
        _ = manager.refresh()
    }

    func setEnabled(_ enabled: Bool) throws {
        try manager.setEnabled(enabled)
    }

    func openSystemSettings() {
        manager.openSystemSettings()
    }
}

/// Bridges `WindowSpaceBridge` (`CGSDisableUpdate`/`CGSReenableUpdate`) to `CompositorUpdateFreezing`
/// for `EnhancedUITransactionCoordinator` (Red Line 2 & Red Line 3).
public final class WindowSpaceBridgeCompositorFreezer: CompositorUpdateFreezing, @unchecked Sendable {
    let spaceBridge: WindowSpaceBridge
    private let maxFreezeDuration: TimeInterval?
    private let tokenMap = OSAllocatedUnfairLock<[CompositorFreezeToken: UInt64]>(initialState: [:])

    public init(spaceBridge: WindowSpaceBridge, maxFreezeDuration: TimeInterval? = nil) {
        self.spaceBridge = spaceBridge
        self.maxFreezeDuration = maxFreezeDuration
    }

    public func disableUpdates() -> CompositorFreezeToken? {
        if let maxFreezeDuration {
            guard let bridgeToken = spaceBridge.freezeCompositorToken(maxDuration: maxFreezeDuration) else {
                return nil
            }
            let token = CompositorFreezeToken()
            tokenMap.withLock { $0[token] = bridgeToken }
            return token
        }
        return spaceBridge.freezeCompositor() ? CompositorFreezeToken() : nil
    }

    public func reenableUpdates(_ token: CompositorFreezeToken) {
        let bridgeToken = tokenMap.withLock { $0.removeValue(forKey: token) }
        if let bridgeToken {
            _ = spaceBridge.thawCompositor(token: bridgeToken)
        } else if maxFreezeDuration == nil {
            _ = spaceBridge.thawCompositor()
        }
    }
}

/// Thread-safe `WindowHitTesting` adapter querying the latest tracked window snapshot & active Stage Z-order
/// without hopping onto `@MainActor` from `EventTapThread`.
public final class TrackedWindowHitTester: WindowHitTesting, @unchecked Sendable {
    struct SnapshotState: Sendable {
        var windows: [TrackedWindow] = []
        var activeStageZOrder: [WindowID] = []
        var excludedWindowIDs: Set<WindowID> = []
        var excludedBundleIDs: Set<String> = []
        var cachedLiveCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)] = []
        var cachedLiveCandidatesUptime: TimeInterval = 0
        var hasCachedLiveCandidates: Bool = false
    }

    private static let liveCandidatesCacheTTL: TimeInterval = 0.06

    let lock = OSAllocatedUnfairLock(initialState: SnapshotState())
    private let liveFrontToBackWindowIDsProvider: (@Sendable () -> [WindowID])?
    private let liveOnScreenCandidatesProvider: (@Sendable () -> [(windowID: WindowID, pid: pid_t, frame: CGRect)])?

    public init(
        liveFrontToBackWindowIDsProvider: (@Sendable () -> [WindowID])? = nil,
        liveOnScreenCandidatesProvider: (@Sendable () -> [(windowID: WindowID, pid: pid_t, frame: CGRect)])? = nil
    ) {
        self.liveFrontToBackWindowIDsProvider = liveFrontToBackWindowIDsProvider
        self.liveOnScreenCandidatesProvider = liveOnScreenCandidatesProvider
    }

    public func update(
        windows: [TrackedWindow],
        activeStageZOrder: [WindowID],
        excludedWindowIDs: Set<WindowID> = [],
        excludedBundleIDs: Set<String> = []
    ) {
        lock.withLock { state in
            state.windows = windows
            state.activeStageZOrder = activeStageZOrder
            state.excludedWindowIDs = excludedWindowIDs
            state.excludedBundleIDs = Set(excludedBundleIDs.map { $0.lowercased() })
            state.hasCachedLiveCandidates = false
        }
    }

    private func isEligibleTrackedWindow(_ window: TrackedWindow, state: SnapshotState) -> Bool {
        guard !state.excludedWindowIDs.contains(window.windowID),
              !window.isMinimized,
              !window.isHiddenByApp,
              window.frame.width >= 80,
              window.frame.height >= 60,
              !WindowBehaviorRules.isExcludedSubrole(window.fingerprint.subrole),
              !WindowBehaviorRules.isHelperOrBackgroundBundleID(window.bundleIdentifier) else {
            return false
        }
        if let bid = window.bundleIdentifier?.lowercased(), state.excludedBundleIDs.contains(bid) {
            return false
        }
        return true
    }

    public func windowCandidate(at point: CGPoint) -> DraggedWindowCandidate? {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let state = lock.withLock { $0 }
        let knownIDs = Set(state.windows.map(\.windowID))
        let manageableByID = Dictionary(
            state.windows
                .filter { isEligibleTrackedWindow($0, state: state) }
                .map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let eligible = manageableByID.values.filter { $0.frame.contains(point) }
        let eligibleByID = Dictionary(eligible.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })

        var resolvedLiveCandidates: [(windowID: WindowID, pid: pid_t, frame: CGRect)]?
        if let provider = liveOnScreenCandidatesProvider {
            if state.hasCachedLiveCandidates,
               (nowUptime - state.cachedLiveCandidatesUptime) <= Self.liveCandidatesCacheTTL {
                resolvedLiveCandidates = state.cachedLiveCandidates
            } else {
                let fresh = provider()
                lock.withLock { s in
                    s.cachedLiveCandidates = fresh
                    s.cachedLiveCandidatesUptime = nowUptime
                    s.hasCachedLiveCandidates = true
                }
                resolvedLiveCandidates = fresh
            }
        }

        if let liveCandidates = resolvedLiveCandidates {
            for candidate in liveCandidates {
                guard !state.excludedWindowIDs.contains(candidate.windowID),
                      candidate.frame.contains(point) else {
                    continue
                }
                if let matched = manageableByID[candidate.windowID] {
                    return DraggedWindowCandidate(windowID: matched.windowID.rawValue, frame: candidate.frame)
                }
                if !knownIDs.contains(candidate.windowID) {
                    if let bid = NSRunningApplication(processIdentifier: candidate.pid)?.bundleIdentifier?.lowercased(),
                       state.excludedBundleIDs.contains(bid) || WindowBehaviorRules.isHelperOrBackgroundBundleID(bid) {
                        continue
                    }
                    return DraggedWindowCandidate(windowID: candidate.windowID.rawValue, frame: candidate.frame)
                }
            }
        }

        guard !eligible.isEmpty else { return nil }

        let frontOrder: [WindowID]? = resolvedLiveCandidates.map { $0.map(\.windowID) }
            ?? liveFrontToBackWindowIDsProvider?()
        if let frontOrder {
            for windowID in frontOrder {
                if let matched = eligibleByID[windowID] {
                    return DraggedWindowCandidate(windowID: matched.windowID.rawValue, frame: matched.frame)
                }
            }
        }
        for windowID in state.activeStageZOrder.reversed() {
            if let matched = eligibleByID[windowID] {
                return DraggedWindowCandidate(windowID: matched.windowID.rawValue, frame: matched.frame)
            }
        }
        if let focused = eligible.first(where: \.isFocused) {
            return DraggedWindowCandidate(windowID: focused.windowID.rawValue, frame: focused.frame)
        }
        let fallback = eligible[0]
        return DraggedWindowCandidate(windowID: fallback.windowID.rawValue, frame: fallback.frame)
    }
}

@MainActor
final class WeakAppContainerBox {
    weak var container: AppContainer?
}

private struct QuiescentDesktopExposureSampler: DesktopExposureSampling {
    func sampleExposureState() -> DesktopExposureState {
        .none
    }
}

@MainActor
final class NoOpStatusItemAdapter: StatusItemProviding {
    var buttonTitle: String = ""
    var buttonImage: NSImage?
    var toolTip: String?
    var menu: NSMenu?
    var isVisible: Bool = false

    func removeFromStatusBar() {}
}

/// Tracks recent physical pointer clicks targeting macOS system chrome (menu bar, status items,
/// tray dropdown menus, Thaw/Ice secondary bars, or Dock) so unprompted background focus steals
/// remain isolated while explicit user clicks from system menus jump back to the owning Stage.
final class SystemChromeClickTracker: @unchecked Sendable {
    struct CachedMonitor: Equatable {
        let frame: CGRect
        let safeArea: CGRect
    }

    struct WindowServerEntry {
        let ownerPID: pid_t
        let layer: Int
        let bounds: CGRect
        let alpha: Double
        let ownerName: String?
        let ownerBundleID: String?

        init(
            ownerPID: pid_t,
            layer: Int,
            bounds: CGRect,
            alpha: Double,
            ownerName: String? = nil,
            ownerBundleID: String? = nil
        ) {
            self.ownerPID = ownerPID
            self.layer = layer
            self.bounds = bounds
            self.alpha = alpha
            self.ownerName = ownerName
            self.ownerBundleID = ownerBundleID
        }
    }

    private static let knownSystemChromeBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.notificationcenterui",
        "com.apple.windowmanager",
        "com.apple.spotlight"
    ]

    private static let knownSystemChromeOwnerNames: Set<String> = [
        "dock",
        "control center",
        "控制中心",
        "systemuiserver",
        "notification center",
        "通知中心",
        "windowmanager",
        "spotlight",
        "聚焦",
        "window server"
    ]

    private struct State {
        var cachedMonitors: [CachedMonitor] = []
        var lastSystemChromeClickUptime: TimeInterval = 0
        var isNativeFullscreenActive: Bool = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    func updateMonitors(_ monitors: [MonitorSnapshot]) {
        updateCachedMonitors(monitors.map { CachedMonitor(frame: $0.frame, safeArea: $0.safeAreaFrame) })
    }

    func updateCachedMonitors(_ monitors: [CachedMonitor]) {
        lock.withLock { $0.cachedMonitors = monitors }
    }

    func setNativeFullscreenActive(_ active: Bool) {
        lock.withLock { $0.isNativeFullscreenActive = active }
    }

    static func isPointInSystemChromeGeometry(
        _ cgPoint: CGPoint,
        monitors: [CachedMonitor],
        isNativeFullscreenActive: Bool = false
    ) -> Bool {
        guard !isNativeFullscreenActive else { return false }
        return monitors.contains { $0.frame.contains(cgPoint) && !$0.safeArea.contains(cgPoint) }
    }

    static func isWindowServerSystemChromeHit(
        _ cgPoint: CGPoint,
        windows: [WindowServerEntry],
        selfPID: pid_t,
        monitors: [CachedMonitor],
        isNativeFullscreenActive: Bool = false
    ) -> Bool {
        let containingMonitor = monitors.first(where: { $0.frame.contains(cgPoint) })
        for win in windows {
            guard win.ownerPID != selfPID,
                  win.layer >= 20,
                  win.layer < 1000,
                  win.alpha > 0.01,
                  win.bounds.width >= 4,
                  win.bounds.height >= 4,
                  win.bounds.contains(cgPoint) else {
                continue
            }
            if let mon = containingMonitor {
                if win.bounds.width >= mon.frame.width * 0.95
                    && win.bounds.height >= mon.frame.height * 0.90 {
                    continue
                }
                // Thaw / Ice renders a full-width shadow overlay extending slightly below the menu bar.
                if win.layer == 24,
                   abs(win.bounds.minY - mon.frame.minY) <= 2,
                   win.bounds.width >= mon.frame.width * 0.95,
                   mon.safeArea.minY > mon.frame.minY,
                   win.bounds.maxY <= mon.safeArea.minY + 12,
                   cgPoint.y >= mon.safeArea.minY {
                    continue
                }
            }
            let normalizedBundle = win.ownerBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedOwner = win.ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isKnownSystemChromeProcess = (normalizedBundle.map { knownSystemChromeBundleIDs.contains($0) } ?? false)
                || (normalizedOwner.map { knownSystemChromeOwnerNames.contains($0) } ?? false)
            if isKnownSystemChromeProcess {
                return true
            }
            // On non-fullscreen Spaces, allow menu-bar-anchored chrome (status-item tray NSMenu dropdowns &
            // Thaw/Ice expanded secondary bars anchored right below safeArea.minY) and screen-edge Dock windows,
            // while rejecting mid-window in-app context menus (minY >> safeArea.minY) and all fullscreen popups.
            if !isNativeFullscreenActive, let mon = containingMonitor {
                if win.layer >= 24,
                   mon.safeArea.minY > mon.frame.minY,
                   win.bounds.minY <= mon.safeArea.minY + 12 {
                    return true
                }
                if win.layer == 20 {
                    let touchesBottom = abs(win.bounds.maxY - mon.frame.maxY) <= 4 && win.bounds.height <= 160
                    let touchesLeft = abs(win.bounds.minX - mon.frame.minX) <= 4 && win.bounds.width <= 160
                    let touchesRight = abs(win.bounds.maxX - mon.frame.maxX) <= 4 && win.bounds.width <= 160
                    if touchesBottom || touchesLeft || touchesRight {
                        return true
                    }
                }
            }
        }
        return false
    }

    @discardableResult
    func recordFastGeometryClick(
        atCGPoint cgPoint: CGPoint,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        lock.withLock { state in
            guard Self.isPointInSystemChromeGeometry(
                cgPoint,
                monitors: state.cachedMonitors,
                isNativeFullscreenActive: state.isNativeFullscreenActive
            ) else {
                return false
            }
            if uptime > state.lastSystemChromeClickUptime {
                state.lastSystemChromeClickUptime = uptime
            }
            return true
        }
    }

    @discardableResult
    func recordResolvedClick(
        atCGPoint cgPoint: CGPoint,
        isDown: Bool,
        isWindowServerSystemChrome: Bool,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        lock.withLock { state in
            let matchesGeometry = Self.isPointInSystemChromeGeometry(
                cgPoint,
                monitors: state.cachedMonitors,
                isNativeFullscreenActive: state.isNativeFullscreenActive
            )
            if matchesGeometry || isWindowServerSystemChrome {
                if uptime > state.lastSystemChromeClickUptime {
                    state.lastSystemChromeClickUptime = uptime
                }
                return true
            }
            if isDown && uptime >= state.lastSystemChromeClickUptime {
                state.lastSystemChromeClickUptime = 0
            }
            return false
        }
    }

    func hasRecentSystemChromeClick(
        within windowSeconds: TimeInterval = 2.0,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        lock.withLock { state in
            guard state.lastSystemChromeClickUptime > 0 else { return false }
            let elapsed = now - state.lastSystemChromeClickUptime
            return elapsed >= -0.05 && elapsed <= windowSeconds
        }
    }

    func clearRecentSystemChromeClick() {
        lock.withLock { state in
            state.lastSystemChromeClickUptime = 0
        }
    }
}

/// Immutable reference box avoiding Swift `inout` reabstraction thunk accumulation when reading
/// a closure stored inside `OSAllocatedUnfairLock` on the high-frequency `EventTapThread`.
final class DeferredSystemChromeCheckBox: Sendable {
    let invoke: @Sendable (CGPoint, TimeInterval, Bool) -> Void

    init(_ invoke: @escaping @Sendable (CGPoint, TimeInterval, Bool) -> Void) {
        self.invoke = invoke
    }
}

/// Forwards intercepted mouse-drag events from `EventTapManaging` into `DragInteractionCoordinator`
/// while preserving `HotkeyRouter` disposition semantics.
final class DragForwardingEventTapManager: EventTapManaging, @unchecked Sendable {
    let wrapped: any EventTapManaging
    private weak var dragCoordinator: DragInteractionCoordinator?
    private let systemChromeClickTracker: SystemChromeClickTracker?
    let trackpadLock = OSAllocatedUnfairLock<RawTrackpadGestureMonitor?>(initialState: nil)
    let deferredChromeCheckLock = OSAllocatedUnfairLock<DeferredSystemChromeCheckBox?>(initialState: nil)

    init(
        wrapped: any EventTapManaging,
        dragCoordinator: DragInteractionCoordinator,
        systemChromeClickTracker: SystemChromeClickTracker? = nil
    ) {
        self.wrapped = wrapped
        self.dragCoordinator = dragCoordinator
        self.systemChromeClickTracker = systemChromeClickTracker
    }

    func setTrackpadMonitor(_ monitor: RawTrackpadGestureMonitor?) {
        trackpadLock.withLock { $0 = monitor }
    }

    func setDeferredSystemChromeCheck(_ handler: (@Sendable (CGPoint, TimeInterval, Bool) -> Void)?) {
        deferredChromeCheckLock.withLock { $0 = handler.map(DeferredSystemChromeCheckBox.init) }
    }

    var isRunning: Bool { wrapped.isRunning }
    var timeoutRecoveryCount: Int { wrapped.timeoutRecoveryCount }

    func start(eventMask: CGEventMask, handler: @escaping EventTapCallback) throws {
        try wrapped.start(eventMask: eventMask) { [weak dragCoordinator, trackpadLock, systemChromeClickTracker, deferredChromeCheckLock] snapshot in
            switch snapshot.kind {
            case .leftMouseDown:
                _ = trackpadLock.withLock { $0 }?.notifyPhysicalClick(timestamp: snapshot.timestamp)
                _ = dragCoordinator?.processPointerEvent(
                    kind: snapshot.kind,
                    location: snapshot.mouseLocation,
                    modifiers: snapshot.modifiers
                )
            case .leftMouseDragged, .leftMouseUp:
                _ = dragCoordinator?.processPointerEvent(
                    kind: snapshot.kind,
                    location: snapshot.mouseLocation,
                    modifiers: snapshot.modifiers
                )
            case .keyDown, .keyUp, .flagsChanged,
                 .rightMouseDown, .rightMouseDragged, .rightMouseUp,
                 .otherMouseDown, .otherMouseDragged, .otherMouseUp,
                 .mouseMoved, .other:
                break
            }
            switch snapshot.kind {
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
                if let systemChromeClickTracker {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    let isDown = (snapshot.kind == .leftMouseDown || snapshot.kind == .rightMouseDown)
                    if !systemChromeClickTracker.recordFastGeometryClick(atCGPoint: snapshot.mouseLocation, uptime: uptime) {
                        deferredChromeCheckLock.withLock { $0 }?.invoke(snapshot.mouseLocation, uptime, isDown)
                    }
                }
            default:
                break
            }
            return handler(snapshot)
        }
    }

    func stop() {
        wrapped.stop()
    }
}

struct ContainerCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

struct ContainerExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

struct ContainerMonitorBox: @unchecked Sendable {
    let token: Any
}

final class AppContainerResources: @unchecked Sendable {
    struct State: Sendable {
        var cancellables: [ContainerCancellableBox] = []
        var dragListenerToken: UUID?
        var dragCoordinator: DragInteractionCoordinator?
        var exposureToken: UUID?
        var exposureProvider: ContainerExposureBox?
        var pointerMonitors: [ContainerMonitorBox] = []
        var stagesBarFlashTask: Task<Void, Never>?
        var thumbnailPrewarmTask: Task<Void, Never>?
    }

    let lock = OSAllocatedUnfairLock(initialState: State())

    func setCancellables(_ cancellables: [AnyCancellable]) {
        let wrapped = cancellables.map(ContainerCancellableBox.init(rawValue:))
        let previous = lock.withLock { state -> [ContainerCancellableBox] in
            let old = state.cancellables
            state.cancellables = wrapped
            return old
        }
        for item in previous {
            item.rawValue.cancel()
        }
    }

    func setDragListener(token: UUID?, coordinator: DragInteractionCoordinator?) {
        let previous = lock.withLock { state -> (UUID?, DragInteractionCoordinator?) in
            let old = (state.dragListenerToken, state.dragCoordinator)
            state.dragListenerToken = token
            state.dragCoordinator = coordinator
            return old
        }
        if let token = previous.0 {
            previous.1?.removeListener(token)
        }
    }

    func setExposureObserver(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let previous = lock.withLock { state -> (UUID?, ContainerExposureBox?) in
            let old = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = provider.map(ContainerExposureBox.init(provider:))
            return old
        }
        if let token = previous.0 {
            previous.1?.provider.removeObserver(token)
        }
    }

    func setPointerMonitors(_ monitors: [Any]) {
        let wrapped = monitors.map(ContainerMonitorBox.init(token:))
        let previous = lock.withLock { state -> [ContainerMonitorBox] in
            let old = state.pointerMonitors
            state.pointerMonitors = wrapped
            return old
        }
        Self.removeMonitors(previous)
    }

    func setStagesBarFlashTask(_ task: Task<Void, Never>?) {
        let previous = lock.withLock { state -> Task<Void, Never>? in
            let old = state.stagesBarFlashTask
            state.stagesBarFlashTask = task
            return old
        }
        previous?.cancel()
    }

    func setThumbnailPrewarmTask(_ task: Task<Void, Never>?) {
        let previous = lock.withLock { state -> Task<Void, Never>? in
            let old = state.thumbnailPrewarmTask
            state.thumbnailPrewarmTask = task
            return old
        }
        previous?.cancel()
    }

    var hasActiveThumbnailPrewarmTask: Bool {
        lock.withLock { $0.thumbnailPrewarmTask != nil }
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let copy = state
            state = State()
            return copy
        }
        snapshot.stagesBarFlashTask?.cancel()
        snapshot.thumbnailPrewarmTask?.cancel()
        for item in snapshot.cancellables {
            item.rawValue.cancel()
        }
        if let token = snapshot.dragListenerToken {
            snapshot.dragCoordinator?.removeListener(token)
        }
        if let token = snapshot.exposureToken {
            snapshot.exposureProvider?.provider.removeObserver(token)
        }
        Self.removeMonitors(snapshot.pointerMonitors)
    }

    static func removeMonitors(_ boxes: [ContainerMonitorBox]) {
        guard !boxes.isEmpty else { return }
        let work: @MainActor () -> Void = {
            for box in boxes {
                NSEvent.removeMonitor(box.token)
            }
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            Task { @MainActor in work() }
        }
    }
}

final class CachedInstalledApplicationProvider: InstalledApplicationProviding, @unchecked Sendable {
    struct CacheState: Sendable {
        var applications: [InstalledApplicationDescriptor] = []
        var expiresAt: TimeInterval = 0
        var hasLoadedOnce: Bool = false
        var isRefreshing: Bool = false
    }

    let wrapped: LiveInstalledApplicationProvider
    let ttlSeconds: TimeInterval
    let now: @Sendable () -> TimeInterval
    let lock = OSAllocatedUnfairLock(initialState: CacheState())

    init(
        wrapped: LiveInstalledApplicationProvider = LiveInstalledApplicationProvider(),
        ttlSeconds: TimeInterval = 60.0,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.wrapped = wrapped
        self.ttlSeconds = ttlSeconds
        self.now = now
    }

    func warmInBackgroundIfNeeded() {
        let currentTime = now()
        let shouldStart = lock.withLock { state -> Bool in
            guard !state.isRefreshing else { return false }
            guard !state.hasLoadedOnce || currentTime >= state.expiresAt else { return false }
            state.isRefreshing = true
            return true
        }
        guard shouldStart else { return }
        let wrappedProvider = wrapped
        let clock = now
        let ttl = ttlSeconds
        let lockRef = lock
        Task.detached(priority: .utility) {
            let fresh = wrappedProvider.installedApplications()
            let refreshedAt = clock()
            lockRef.withLock { state in
                state.applications = fresh
                state.expiresAt = refreshedAt + ttl
                state.hasLoadedOnce = true
                state.isRefreshing = false
            }
        }
    }

    func installedApplications() -> [InstalledApplicationDescriptor] {
        let currentTime = now()
        let decision = lock.withLock { state -> (apps: [InstalledApplicationDescriptor]?, shouldWarm: Bool) in
            guard state.hasLoadedOnce else {
                return (nil, false)
            }
            if currentTime < state.expiresAt {
                return (state.applications, false)
            }
            return (state.applications, true)
        }
        if decision.shouldWarm {
            warmInBackgroundIfNeeded()
        }
        if let apps = decision.apps {
            return apps
        }
        let fresh = wrapped.installedApplications()
        let loadedAt = now()
        lock.withLock { state in
            state.applications = fresh
            state.expiresAt = loadedAt + ttlSeconds
            state.hasLoadedOnce = true
            state.isRefreshing = false
        }
        return fresh
    }
}

// MARK: - AppContainer

/// Full M0–M8 composition root wiring Persistence, System, Layout, Core, and UI subsystems,
/// 3 App-layer adapters, fail-soft lifecycle startup/shutdown, and all 20 `openstage://` routes.
@MainActor
public final class AppContainer: URLRouteHandling {
    // MARK: - Configuration & Persistence
    public let paths: AppSupportPaths
    public let durableFile: DurableFile
    public let secretStore: any SecretStoring
    public let userDefaults: UserDefaults
    public let runtimeConfiguration: AppRuntimeConfiguration
    public let symbolLoader: CustomSymbolLoader
    public let urlRouter: URLSchemeRouter

    public let preferencesStore: SettingsPreferencesStore
    public let stageStore: StageStore
    public let stashJournal: WindowStashJournal
    public let tabbedPresetStore: TabbedLayoutPresetStore
    public let snapWheelConfigStore: SnapWheelConfigStore
    public let shortcutPresetStore: ShortcutPresetStore
    public let monitorNicknameStore: MonitorNicknameStore
    public let displaySpacingConfig: DisplaySpacingConfiguration
    public let savedSetupLibrary: SavedSetupLibrary
    public let userActionLibrary: UserActionLibrary
    public let aiPromptLibrary: AIPromptLibrary
    public let settingsBackupService: SettingsBackupService

    // MARK: - Permissions & App Lifecycle
    public let permissionsManager: PermissionsManager
    public let launchAtLoginManager: LaunchAtLoginManager
    public let singleInstanceCoordinator: SingleInstanceCoordinator
    public let cliSocketURL: URL
    public let cliSocketServer: OpenStageCLISocketServer

    // MARK: - System Subsystems
    public let skyLightBridge: any SkyLightBridging
    public let windowSpaceBridge: WindowSpaceBridge
    public let windowStashWatchdog: WindowStashWatchdog
    public let windowSpaceStash: WindowSpaceStash
    public let nativeSpaceCoordinator: NativeSpaceCoordinator
    public let monitorManager: MonitorManager
    public let windowThumbnailProvider: any WindowThumbnailProviding
    public let axThreadRegistry: AppAXThreadRegistry
    public let axClient: any AXClientProviding
    public let compositorFreezer: WindowSpaceBridgeCompositorFreezer
    public let enhancedUICoordinator: EnhancedUITransactionCoordinator
    public let windowAccessibility: WindowAccessibility
    public let liveWindowVisibilityController: LiveWindowVisibilityController
    public let liveWindowFrameParker: LiveWindowFrameParker
    public let axObserverAuthority: AXObserverLifecycleAuthority
    public let notificationBadgeMonitor: AppNotificationBadgeMonitor
    public let desktopExposureMonitor: DesktopExposureMonitor
    public let multitouchFrameProvider: any MultitouchFrameProviding
    public let multitouchWatcher: any MultitouchDeviceWatching
    public let carbonHotKeyManager: any CarbonHotKeyRegistering
    public let eventTapManager: any EventTapManaging
    public let symbolicHotKeyGuard: any SymbolicHotKeyGuarding
    public let magicKeyManager: MagicKeyManager
    public let windowHitTester: TrackedWindowHitTester
    public let dragDetector: TitleBarDragDetector
    public let dragCoordinator: DragInteractionCoordinator
    let systemChromeClickTracker: SystemChromeClickTracker
    public let actionDispatcher: ClosureActionDispatcher
    public let hotkeyRouter: HotkeyRouter
    public let rawTrackpadGestureMonitor: RawTrackpadGestureMonitor
    public let systemTrackpadGestureMonitor: SystemTrackpadGestureMonitor

    // MARK: - Layout Subsystems
    public let snapEngine: SnapEngine
    public let nativeTabGroupController: NativeTabGroupController
    public internal(set) var tileEngine: TileEngine
    public internal(set) var autoBSPPlanner: AutoBSPPlanner
    public let bentoSolver: BentoLayoutSolver
    public let layoutUndoStack: LayoutUndoStack
    public let animationMailbox: AnimationWriteMailbox
    public let tileAnimator: TileAnimator
    public let animationWindowWriter: AnimationWindowWriter

    // MARK: - Core Subsystems
    public let windowBehaviorRules: WindowBehaviorRules
    public let appRoutingRuleStore: AppRoutingRuleStore
    public let popupApps: PopupApps
    public let stageExcludedApps: StageExcludedApps
    public let tileIgnoredApps: TileIgnoredApps
    public let stageWindowPolicy: RuleBackedStageWindowPolicy
    public let runningAppProvider: any RunningApplicationProviding
    public let windowInventoryCoordinator: WindowInventoryCoordinator
    public let windowTracker: WindowTracker
    public let stageManager: StageManager
    public let preSleepGate: PreSleepTransitionGate
    public let stageSleepWakeGate: PreSleepTransitionGate
    public let continuityTopologyResolver: ContinuityTopologyResolver
    public let displayHoldingStage: DisplayHoldingStage
    public let knownDisplayHistoryStore: KnownDisplayHistoryStore
    public let continuityCoordinator: WorkspaceContinuityCoordinator
    public let browserTabScripting: BrowserTabScripting
    public let workspaceRestoreEngine: WorkspaceRestoreEngine
    public let userActionRunner: UserActionRunner
    public let byoAITransport: BYOAIStagingTransport
    public let aiStagingManager: AIStagingManager

    // MARK: - UI & M8 Controllers
    public let snapOverlayController: SnapOverlayController
    public let bspInsertionOverlayController: BSPInsertionOverlayController
    public let bspResizeGhostOverlayController: BSPResizeGhostOverlayController
    public let transitionGhostOverlay: LayoutTransitionGhostOverlayController
    public let stageTransitionCurtainController: StageTransitionCurtainController
    internal var ghostTransitionEnabledOverride: Bool?
    public let bspResizeOverlayController: BSPResizeOverlayController
    public let presetPaneTabOverlayController: PresetPaneTabOverlayController
    public let tabStackDropOverlayController: TabStackDropOverlayController
    public let displayIdentifyOverlayController: DisplayIdentifyOverlayController
    public let stagesBarController: StagesBarController
    public let tabStackOverviewController: TabStackOverviewController
    public let switcherController: SwitcherController
    public let snapWheelActionExecutor: LiveSnapWheelActionExecutor
    public let snapWheelController: SnapWheelController
    public let snapWheelEditorPresenter: SnapWheelLayoutEditorPresenter
    public let aiStagingPanelController: AIStagingPanelController
    public let windowBehaviorPopoverController: WindowBehaviorPopoverController
    public let windowStagesPickerController: WindowStagesPickerController
    public let workspaceRestoreHUDController: WorkspaceRestoreHUDController
    public let disconnectedDisplayReminderController: DisconnectedDisplayReminderController
    public let updateReminderController: UpdateReminderController
    public let releaseUpdateCoordinator: ReleaseUpdateCoordinator
    public let dailyRhythmStore: DailyRhythmStore
    public let dailyRhythmManager: DailyRhythmManager
    public let focusIntelligenceCoordinator: FocusIntelligenceCoordinator
    public let smartContextTriggerCoordinator: SmartContextTriggerCoordinator
    public let extensionsCoordinator: ExtensionsCoordinator
    public let singleWindowRemoteManager: SingleWindowRemoteManager
    public let circadianWarmTintOverlayController: CircadianWarmTintOverlayController
    public let displayControlHUDController: DisplayControlHUDController
    public let displayControlCoordinator: DisplayControlCoordinator
    public let eyeCareBorderOverlayController: EyeCareBorderOverlayController
    public let dailyRhythmOverlayController: DailyRhythmOverlayController
    public let windDownCardController: WindDownCardController
    public let morningHandoffController: MorningHandoffController
    public let menuBarManager: MenuBarManager
    public let settingsBackupCoordinator: SettingsBackupCoordinator
    public let settingsViewModel: SettingsViewModel
    public let settingsWindowController: SettingsWindowController
    public let onboardingViewModel: OnboardingViewModel
    public let onboardingWindowController: OnboardingWindowController
    private let cachedInstalledAppProvider: CachedInstalledApplicationProvider

    public internal(set) var lastHandledRoute: OpenStageRoute?
    public internal(set) var isStarted = false
    public internal(set) var lastDispatchedShortcutAction: ShortcutAction?

    struct StageDisplayKey: Hashable, Sendable {
        let stageID: StageID
        let displayKey: String
    }

    struct StageLayoutSignature: Equatable {
        struct MonitorState: Equatable {
            let displayKey: String
            let stageID: StageID
            let stageMode: DefaultWindowMode
            let effectiveMode: DefaultWindowMode
            let safeArea: CGRect
            let gap: CGFloat
        }

        struct WindowState: Equatable {
            let windowID: WindowID
            let displayKey: String
            let isMinimized: Bool
            let isFullscreen: Bool
            let isHiddenByApp: Bool
            let disposition: WindowLayoutDisposition
        }

        let stageID: StageID
        let stageMode: DefaultWindowMode
        let autoBSPEnabled: Bool
        let monitors: [MonitorState]
        let windows: [WindowState]
    }

    struct MultiDisplayUndoState {
        let stageMode: DefaultWindowMode
        let trees: [StageDisplayKey: TileTreeRoot]
        let paneStates: [StageDisplayKey: [UUID: BentoPaneRuntimeState]]
        let bentoPresetSnapshot: BentoPreset?
        let runtimeWindowOverrides: [WindowID: WindowBehaviorOverrideMode]
        let canvasBoundsOverrides: [StageDisplayKey: PersistedRect]
        let displayModeOverrides: [String: DefaultWindowMode]
    }

    struct PendingSplitResizeBaseline {
        let stageID: StageID
        let sdKey: StageDisplayKey
        let previousTree: TileTreeRoot?
        let previousPreset: BentoPreset?
        let snapshot: LayoutSnapshot
        let multiState: MultiDisplayUndoState
    }

    var tileTreesByStageDisplay: [StageDisplayKey: TileTreeRoot] = [:]
    var dismissedEmptyTabStageDisplays: Set<StageDisplayKey> = []
    public let terminalPaneLineage = TabbedTerminalPaneLineage()
    public let nativeFullscreenQuarantine = NativeFullscreenQuarantine()
    var nativeFullscreenTransitionGraceUntil: [WindowID: Date] = [:]
    public let driftRepairScheduler = DriftRepairScheduler()
    public let tileToastController: TileToastController
    public let windowHighlightOverlayController: WindowHighlightOverlayController
    public let menuBarHoverTooltipPresenter: MenuBarHoverTooltipPresenter
    public let nativeTabGroupStripOverlayController: NativeTabGroupStripOverlayController
    public let accessibilityPermissionFlowController: AccessibilityPermissionFlowController
    public let foregroundCommandArbiter = ForegroundCommandArbiter()
    public let activationPolicyCoordinator = ActivationPolicyCoordinator()
    public let inputResponsivenessMonitor = InputResponsivenessMonitor()
    public let mainThreadHeartbeat = MainThreadHeartbeat()
    public let appGroupStore = AppGroupStore()
    public let aiStagingChatSession = AIStagingChatSession()
    var lastSnapCycleState: (windowID: WindowID, zone: SnapZone, timestamp: TimeInterval)?
    var appUnhideObserver: NSObjectProtocol?
    var appHideObserver: NSObjectProtocol?
    var appActivationObserver: NSObjectProtocol?
    var activeSpaceObserver: NSObjectProtocol?
    var willPowerOffObserver: NSObjectProtocol?
    var workspaceSystemWakeObservers: [NSObjectProtocol] = []
    var distributedWakeObservers: [NSObjectProtocol] = []
    var symbolicHotKeyCacheObservers: [NSObjectProtocol] = []
    var dailyRhythmClockObserver: NSObjectProtocol?
    var dailyRhythmSleepWakeTask: Task<Void, Never>?
    var bentoPaneStatesByStageDisplay: [StageDisplayKey: [UUID: BentoPaneRuntimeState]] = [:]
    var zoomedPaneIDByStageDisplay: [StageDisplayKey: UUID] = [:]
    var canvasBoundsOverrideByStageDisplay: [StageDisplayKey: PersistedRect] = [:]
    struct ActivePresetContainerDragState {
        let sdKey: StageDisplayKey
        let initialBounds: PersistedRect
        var baseBounds: PersistedRect
        var didAutoUnmaximize: Bool
        let safeArea: CGRect
        let monitor: MonitorSnapshot
        let stage: Stage
    }
    var activePresetContainerDrag: ActivePresetContainerDragState?
    var liveContainerDragFrameTask: Task<Void, Never>?
    var pendingContainerDragFrames: [WindowID: CGRect] = [:]
    var lastObservedWindowFrameByID: [WindowID: CGRect] = [:]
    struct PendingOverviewFloatingSelection: Sendable, Equatable {
        let windowID: WindowID
        let stageID: StageID
        let displayKey: String
        let expiresAtUptime: TimeInterval
    }

    var focusedTabTitleSyncTask: Task<Void, Never>?
    var wakeUnlockWindowReconcileTask: Task<Void, Never>?
    var tabStackThumbnailPrewarmTask: Task<Void, Never>?
    var pendingOverviewFloatingSelection: PendingOverviewFloatingSelection?

    func activePendingOverviewFloatingWindowID(
        forStageID stageID: StageID,
        displayKey: String,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> WindowID? {
        guard let pending = pendingOverviewFloatingSelection else { return nil }
        if nowUptime >= pending.expiresAtUptime {
            pendingOverviewFloatingSelection = nil
            return nil
        }
        guard pending.stageID == stageID, pending.displayKey == displayKey else {
            return nil
        }
        return pending.windowID
    }

    func consumePendingOverviewFloatingSelection(
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> PendingOverviewFloatingSelection? {
        guard let pending = pendingOverviewFloatingSelection else { return nil }
        pendingOverviewFloatingSelection = nil
        guard nowUptime < pending.expiresAtUptime else { return nil }
        let isActiveOnDisplay = (stageManager.activeStage(forDisplayKey: pending.displayKey)?.id == pending.stageID)
            || (stageManager.activeStageID == pending.stageID)
        return isActiveOnDisplay ? pending : nil
    }

    var hasPendingOverviewDockedTabFocus: Bool = false
    var hasUnfinishedPostAnimationFocusActivation: Bool = false
    var overviewFloatingDockTask: Task<Void, Never>?

    func consumePendingOverviewDockedTabFocus() -> Bool {
        let pending = hasPendingOverviewDockedTabFocus
        hasPendingOverviewDockedTabFocus = false
        return pending
    }
    var canvasBoundsOverrideByStage: [StageID: PersistedRect] {
        get {
            var result: [StageID: PersistedRect] = [:]
            let monitors = activeNonMirroredMonitors()
            let primaryKey = monitors.first(where: \.isMain)?.stableKey ?? monitors.first?.stableKey
            if let primaryKey {
                for (sdKey, rect) in canvasBoundsOverrideByStageDisplay where sdKey.displayKey == primaryKey {
                    result[sdKey.stageID] = rect
                }
            }
            for (sdKey, rect) in canvasBoundsOverrideByStageDisplay where result[sdKey.stageID] == nil {
                result[sdKey.stageID] = rect
            }
            return result
        }
        set {
            let previous = self.canvasBoundsOverrideByStage
            let monitors = activeNonMirroredMonitors()
            let primaryKey = monitors.first(where: \.isMain)?.stableKey
                ?? monitors.first?.stableKey
                ?? "primary"
            let newStageIDs = Set(newValue.keys)
            for key in Array(canvasBoundsOverrideByStageDisplay.keys) where !newStageIDs.contains(key.stageID) {
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
            }
            for (stageID, rect) in newValue {
                guard previous[stageID] != rect else {
                    continue
                }
                let existingKeys = canvasBoundsOverrideByStageDisplay.keys.filter { $0.stageID == stageID }
                if existingKeys.isEmpty {
                    canvasBoundsOverrideByStageDisplay[StageDisplayKey(stageID: stageID, displayKey: primaryKey)] = rect
                } else {
                    for key in existingKeys {
                        canvasBoundsOverrideByStageDisplay[key] = rect
                    }
                }
            }
        }
    }
    /// Encapsulated state machine managing the five TabStack visibility window sets and
    /// process-hidden PIDs while automatically keeping the lock-protected cross-thread
    /// mirror (`hiddenWindowIDsSnapshot()`) synchronized on every mutation.
    final class TabStackVisibilityLedger: @unchecked Sendable {
        private let mirrorLock = OSAllocatedUnfairLock<Set<WindowID>>(initialState: [])

        var hiddenWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var retainedAlphaZeroWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var appHiddenWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var appHiddenPIDs: Set<pid_t> = []
        var minimizedWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var retainedMinimizedWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var parkedWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }
        var retainedParkedWindowIDs: Set<WindowID> = [] { didSet { syncMirror() } }

        func allHiddenWindowIDsSnapshot() -> Set<WindowID> {
            mirrorLock.withLock { $0 }
        }

        func removeAllHiddenSets() {
            hiddenWindowIDs.removeAll()
            retainedAlphaZeroWindowIDs.removeAll()
            appHiddenWindowIDs.removeAll()
            appHiddenPIDs.removeAll()
            minimizedWindowIDs.removeAll()
            retainedMinimizedWindowIDs.removeAll()
            parkedWindowIDs.removeAll()
            retainedParkedWindowIDs.removeAll()
        }

        private func syncMirror() {
            let union = hiddenWindowIDs
                .union(retainedAlphaZeroWindowIDs)
                .union(appHiddenWindowIDs)
                .union(minimizedWindowIDs)
                .union(retainedMinimizedWindowIDs)
                .union(parkedWindowIDs)
                .union(retainedParkedWindowIDs)
            mirrorLock.withLock { $0 = union }
        }
    }

    let tabStackVisibilityLedger = TabStackVisibilityLedger()
    var lastHotCornerExposurePollUptime: TimeInterval = -.infinity
    var nativeFullscreenExitGraceDurationOverride: TimeInterval?
    var tabStackHiddenWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.hiddenWindowIDs }
        set { tabStackVisibilityLedger.hiddenWindowIDs = newValue }
    }
    var retainedAlphaZeroTabWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.retainedAlphaZeroWindowIDs }
        set { tabStackVisibilityLedger.retainedAlphaZeroWindowIDs = newValue }
    }
    var tabStackAppHiddenWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.appHiddenWindowIDs }
        set { tabStackVisibilityLedger.appHiddenWindowIDs = newValue }
    }
    var tabStackAppHiddenPIDs: Set<pid_t> {
        get { tabStackVisibilityLedger.appHiddenPIDs }
        set { tabStackVisibilityLedger.appHiddenPIDs = newValue }
    }
    var tabStackMinimizedWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.minimizedWindowIDs }
        set { tabStackVisibilityLedger.minimizedWindowIDs = newValue }
    }
    var retainedMinimizedTabWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.retainedMinimizedWindowIDs }
        set { tabStackVisibilityLedger.retainedMinimizedWindowIDs = newValue }
    }
    var tabStackParkedWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.parkedWindowIDs }
        set { tabStackVisibilityLedger.parkedWindowIDs = newValue }
    }
    var retainedParkedTabWindowIDs: Set<WindowID> {
        get { tabStackVisibilityLedger.retainedParkedWindowIDs }
        set { tabStackVisibilityLedger.retainedParkedWindowIDs = newValue }
    }
    var tabStackParkedOriginalFramesByWindowID: [WindowID: PersistedRect] = [:]
    var tabStackCoveredBehindWindowIDs: Set<WindowID> = []
    var connectedDisplayBoundsLock = OSAllocatedUnfairLock<[CGRect]>(initialState: [])
    struct RecentClosedTabSlot: Sendable, Equatable {
        let closedWindowID: WindowID
        let closedPID: pid_t
        let stageID: StageID
        let displayKey: String
        let paneID: UUID
        let tabIndex: Int
        let wasActiveTab: Bool
        let bundleIdentifier: String
        let normalizedTitle: String
        let closedAtUptime: TimeInterval
        let closedAtDate: Date
    }

    var recentClosedTabSlotsByBundleID: [String: [RecentClosedTabSlot]] = [:]
    var recentClosedTabSlotRetentionSeconds: TimeInterval = 300.0
    var recentClosedTabSlotDiscoveryRetentionSeconds: TimeInterval = 86_400.0
    private static let recentClosedTabSlotPreCloseLaunchSlackSeconds: TimeInterval = 10.0
    private static let recentClosedTabSlotMaxTotalCount = 256
    var historicalTabSlotByBundleStageKey: [String: PersistedRecentClosedTabSlot] = [:]
    private static let historicalTabSlotRetentionSeconds: TimeInterval = 90.0 * 86_400.0
    private static let historicalTabSlotMaxTotalCount = 512

    private static func historicalTabSlotKey(
        bundleID: String,
        stageID: StageID,
        displayKey: String
    ) -> String {
        "\(bundleID)|\(stageID.rawValue.uuidString)|\(displayKey)"
    }

    func recordRecentClosedTabSlotIfNeeded(
        for window: TrackedWindow,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        nowDate: Date? = nil
    ) {
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        let normalizedWindowBundle = window.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedTitle = window.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        for (sdKey, paneMap) in bentoPaneStatesByStageDisplay {
            let recordBundle = stageManager.stage(for: sdKey.stageID)?
                .windowRecords[window.windowID]?
                .bundleIdentifier
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let bundleID = (normalizedWindowBundle?.isEmpty == false ? normalizedWindowBundle : nil)
                ?? (recordBundle?.isEmpty == false ? recordBundle : nil)
            guard let bundleID else { continue }
            for (paneID, paneState) in paneMap {
                guard let tabIndex = paneState.windowIDs.firstIndex(of: window.windowID) else {
                    continue
                }
                let slot = RecentClosedTabSlot(
                    closedWindowID: window.windowID,
                    closedPID: window.pid,
                    stageID: sdKey.stageID,
                    displayKey: sdKey.displayKey,
                    paneID: paneID,
                    tabIndex: tabIndex,
                    wasActiveTab: paneState.activeWindowID == window.windowID,
                    bundleIdentifier: bundleID,
                    normalizedTitle: normalizedTitle,
                    closedAtUptime: nowUptime,
                    closedAtDate: resolvedNowDate
                )
                var queue = (recentClosedTabSlotsByBundleID[bundleID] ?? []).filter {
                    max(0, resolvedNowDate.timeIntervalSince($0.closedAtDate)) <= recentClosedTabSlotDiscoveryRetentionSeconds
                        && !($0.closedWindowID == window.windowID && $0.stageID == sdKey.stageID && $0.displayKey == sdKey.displayKey)
                }
                queue.append(slot)
                if queue.count > 8 {
                    queue.removeFirst(queue.count - 8)
                }
                recentClosedTabSlotsByBundleID[bundleID] = queue
                let histKey = Self.historicalTabSlotKey(
                    bundleID: bundleID,
                    stageID: sdKey.stageID,
                    displayKey: sdKey.displayKey
                )
                historicalTabSlotByBundleStageKey[histKey] = PersistedRecentClosedTabSlot(
                    closedWindowID: window.windowID,
                    closedPID: window.pid,
                    stageID: sdKey.stageID,
                    displayKey: sdKey.displayKey,
                    paneID: paneID,
                    tabIndex: tabIndex,
                    wasActiveTab: paneState.activeWindowID == window.windowID,
                    bundleIdentifier: bundleID,
                    normalizedTitle: normalizedTitle,
                    closedAt: resolvedNowDate
                )
                break
            }
        }
        pruneExpiredRecentClosedTabSlots(relativeTo: resolvedNowDate)
        pruneExpiredHistoricalTabSlots(relativeTo: resolvedNowDate)
    }

    func refreshHistoricalTabSlotsFromLivePanes(nowDate: Date? = nil) {
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        for (sdKey, paneMap) in bentoPaneStatesByStageDisplay {
            guard let stage = stageManager.stage(for: sdKey.stageID) else { continue }
            for (paneID, paneState) in paneMap {
                for (tabIndex, wid) in paneState.windowIDs.enumerated() {
                    guard !stageManager.showInAllStagesWindowIDs.contains(wid) else { continue }
                    let tracked = windowTracker.window(for: wid)
                    let record = stage.windowRecords[wid]
                    let rawBundle = tracked?.bundleIdentifier ?? record?.bundleIdentifier
                    guard let bundleID = rawBundle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                          !bundleID.isEmpty else {
                        continue
                    }
                    let normalizedTitle = (tracked?.title ?? record?.title ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    let pid = tracked?.pid ?? record?.pid ?? 0
                    let wasActive = paneState.activeWindowID == wid
                    let key = Self.historicalTabSlotKey(
                        bundleID: bundleID,
                        stageID: sdKey.stageID,
                        displayKey: sdKey.displayKey
                    )
                    if let existing = historicalTabSlotByBundleStageKey[key],
                       existing.closedWindowID == wid,
                       existing.paneID == paneID,
                       existing.tabIndex == tabIndex,
                       existing.wasActiveTab == wasActive,
                       existing.normalizedTitle == normalizedTitle {
                        continue
                    }
                    historicalTabSlotByBundleStageKey[key] = PersistedRecentClosedTabSlot(
                        closedWindowID: wid,
                        closedPID: pid,
                        stageID: sdKey.stageID,
                        displayKey: sdKey.displayKey,
                        paneID: paneID,
                        tabIndex: tabIndex,
                        wasActiveTab: wasActive,
                        bundleIdentifier: bundleID,
                        normalizedTitle: normalizedTitle,
                        closedAt: resolvedNowDate
                    )
                }
            }
        }
        pruneExpiredHistoricalTabSlots(relativeTo: resolvedNowDate)
    }

    func snapshotHistoricalTabSlots(nowDate: Date? = nil) -> [PersistedRecentClosedTabSlot] {
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        pruneExpiredHistoricalTabSlots(relativeTo: resolvedNowDate)
        return historicalTabSlotByBundleStageKey.values
            .filter { stageManager.stages.isEmpty || stageManager.stage(for: $0.stageID) != nil }
            .sorted {
                if $0.bundleIdentifier != $1.bundleIdentifier {
                    return $0.bundleIdentifier < $1.bundleIdentifier
                }
                if $0.stageID.rawValue.uuidString != $1.stageID.rawValue.uuidString {
                    return $0.stageID.rawValue.uuidString < $1.stageID.rawValue.uuidString
                }
                return $0.displayKey < $1.displayKey
            }
    }

    func restorePersistedHistoricalTabSlots(
        _ slots: [PersistedRecentClosedTabSlot],
        replaceExisting: Bool = false,
        nowDate: Date? = nil
    ) {
        if replaceExisting {
            historicalTabSlotByBundleStageKey.removeAll()
        }
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        for entry in slots {
            let normalizedBundle = entry.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalizedBundle.isEmpty else { continue }
            let elapsed = max(0, resolvedNowDate.timeIntervalSince(entry.closedAt))
            guard elapsed <= Self.historicalTabSlotRetentionSeconds else { continue }
            let key = Self.historicalTabSlotKey(
                bundleID: normalizedBundle,
                stageID: entry.stageID,
                displayKey: entry.displayKey
            )
            if !replaceExisting,
               let existing = historicalTabSlotByBundleStageKey[key],
               existing.closedAt > entry.closedAt {
                continue
            }
            var sanitized = entry
            sanitized.bundleIdentifier = normalizedBundle
            historicalTabSlotByBundleStageKey[key] = sanitized
        }
        pruneExpiredHistoricalTabSlots(relativeTo: resolvedNowDate)
    }

    private func pruneExpiredHistoricalTabSlots(relativeTo currentDate: Date) {
        historicalTabSlotByBundleStageKey = historicalTabSlotByBundleStageKey.filter { _, slot in
            let elapsed = max(0, currentDate.timeIntervalSince(slot.closedAt))
            guard elapsed <= Self.historicalTabSlotRetentionSeconds else { return false }
            if !stageManager.stages.isEmpty {
                return stageManager.stage(for: slot.stageID) != nil
            }
            return true
        }
        if historicalTabSlotByBundleStageKey.count > Self.historicalTabSlotMaxTotalCount {
            let overflow = historicalTabSlotByBundleStageKey.count - Self.historicalTabSlotMaxTotalCount
            let oldestKeys = historicalTabSlotByBundleStageKey
                .sorted { $0.value.closedAt < $1.value.closedAt }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                historicalTabSlotByBundleStageKey.removeValue(forKey: key)
            }
        }
    }

    func lookupHistoricalTabSlot(
        forBundleID bundleID: String?,
        title _: String?,
        stageID: StageID,
        displayKey: String,
        validPaneIDs: Set<UUID>,
        nowDate: Date? = nil
    ) -> RecentClosedTabSlot? {
        guard let normalizedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalizedBundle.isEmpty else {
            return nil
        }
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        let exactKey = Self.historicalTabSlotKey(
            bundleID: normalizedBundle,
            stageID: stageID,
            displayKey: displayKey
        )
        let candidate = historicalTabSlotByBundleStageKey[exactKey] ?? historicalTabSlotByBundleStageKey.values.first {
            $0.bundleIdentifier == normalizedBundle
                && $0.stageID == stageID
                && validPaneIDs.contains($0.paneID)
        }
        guard let slot = candidate,
              validPaneIDs.contains(slot.paneID),
              max(0, resolvedNowDate.timeIntervalSince(slot.closedAt)) <= Self.historicalTabSlotRetentionSeconds else {
            return nil
        }
        return RecentClosedTabSlot(
            closedWindowID: slot.closedWindowID,
            closedPID: slot.closedPID,
            stageID: slot.stageID,
            displayKey: displayKey,
            paneID: slot.paneID,
            tabIndex: slot.tabIndex,
            wasActiveTab: slot.wasActiveTab,
            bundleIdentifier: normalizedBundle,
            normalizedTitle: slot.normalizedTitle,
            closedAtUptime: ProcessInfo.processInfo.systemUptime,
            closedAtDate: slot.closedAt
        )
    }

    func snapshotRecentClosedTabSlots(nowDate: Date? = nil) -> [PersistedRecentClosedTabSlot] {
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        pruneExpiredRecentClosedTabSlots(relativeTo: resolvedNowDate)
        return recentClosedTabSlotsByBundleID.values
            .flatMap { $0 }
            .filter { stageManager.stage(for: $0.stageID) != nil }
            .map { slot in
                PersistedRecentClosedTabSlot(
                    closedWindowID: slot.closedWindowID,
                    closedPID: slot.closedPID,
                    stageID: slot.stageID,
                    displayKey: slot.displayKey,
                    paneID: slot.paneID,
                    tabIndex: slot.tabIndex,
                    wasActiveTab: slot.wasActiveTab,
                    bundleIdentifier: slot.bundleIdentifier,
                    normalizedTitle: slot.normalizedTitle,
                    closedAt: slot.closedAtDate
                )
            }
            .sorted {
                if $0.bundleIdentifier != $1.bundleIdentifier {
                    return $0.bundleIdentifier < $1.bundleIdentifier
                }
                if $0.stageID.rawValue.uuidString != $1.stageID.rawValue.uuidString {
                    return $0.stageID.rawValue.uuidString < $1.stageID.rawValue.uuidString
                }
                if $0.paneID.uuidString != $1.paneID.uuidString {
                    return $0.paneID.uuidString < $1.paneID.uuidString
                }
                if $0.tabIndex != $1.tabIndex {
                    return $0.tabIndex < $1.tabIndex
                }
                return $0.closedWindowID.rawValue < $1.closedWindowID.rawValue
            }
    }

    func restorePersistedRecentClosedTabSlots(
        _ slots: [PersistedRecentClosedTabSlot],
        replaceExisting: Bool = false,
        nowDate: Date? = nil
    ) {
        if replaceExisting {
            recentClosedTabSlotsByBundleID.removeAll()
        }
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        let currentUptime = ProcessInfo.processInfo.systemUptime
        for entry in slots {
            let normalizedBundle = entry.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalizedBundle.isEmpty else { continue }
            let elapsed = max(0, resolvedNowDate.timeIntervalSince(entry.closedAt))
            guard elapsed <= recentClosedTabSlotDiscoveryRetentionSeconds else { continue }
            let restored = RecentClosedTabSlot(
                closedWindowID: entry.closedWindowID,
                closedPID: entry.closedPID,
                stageID: entry.stageID,
                displayKey: entry.displayKey,
                paneID: entry.paneID,
                tabIndex: entry.tabIndex,
                wasActiveTab: entry.wasActiveTab,
                bundleIdentifier: normalizedBundle,
                normalizedTitle: entry.normalizedTitle,
                closedAtUptime: max(0, currentUptime - elapsed),
                closedAtDate: entry.closedAt
            )
            var queue = (recentClosedTabSlotsByBundleID[normalizedBundle] ?? []).filter {
                !($0.closedWindowID == restored.closedWindowID && $0.stageID == restored.stageID && $0.displayKey == restored.displayKey)
            }
            queue.append(restored)
            queue.sort { $0.closedAtDate < $1.closedAtDate }
            if queue.count > 8 {
                queue.removeFirst(queue.count - 8)
            }
            recentClosedTabSlotsByBundleID[normalizedBundle] = queue
        }
        pruneExpiredRecentClosedTabSlots(relativeTo: resolvedNowDate)
    }

    private func pruneExpiredRecentClosedTabSlots(relativeTo currentDate: Date) {
        var total = 0
        for bundleID in Array(recentClosedTabSlotsByBundleID.keys) {
            let kept = (recentClosedTabSlotsByBundleID[bundleID] ?? []).filter { slot in
                max(0, currentDate.timeIntervalSince(slot.closedAtDate)) <= recentClosedTabSlotDiscoveryRetentionSeconds
            }
            if kept.isEmpty {
                recentClosedTabSlotsByBundleID.removeValue(forKey: bundleID)
            } else {
                recentClosedTabSlotsByBundleID[bundleID] = kept
                total += kept.count
            }
        }
        if total > Self.recentClosedTabSlotMaxTotalCount {
            var all: [(bundleID: String, slot: RecentClosedTabSlot)] = []
            all.reserveCapacity(total)
            for (bundleID, slots) in recentClosedTabSlotsByBundleID {
                for slot in slots {
                    all.append((bundleID, slot))
                }
            }
            all.sort { $0.slot.closedAtDate < $1.slot.closedAtDate }
            let kept = all.suffix(Self.recentClosedTabSlotMaxTotalCount)
            var rebuilt: [String: [RecentClosedTabSlot]] = [:]
            for item in kept {
                rebuilt[item.bundleID, default: []].append(item.slot)
            }
            recentClosedTabSlotsByBundleID = rebuilt
        }
    }

    func consumeRecentClosedTabSlot(
        forBundleID bundleID: String?,
        title: String?,
        pid: pid_t? = nil,
        stageID: StageID,
        displayKey: String,
        validPaneIDs: Set<UUID>,
        processLaunchDate: Date? = nil,
        rejectSamePIDEmptyTitle: Bool = false,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        nowDate: Date? = nil
    ) -> RecentClosedTabSlot? {
        guard let normalizedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalizedBundle.isEmpty,
              var queue = recentClosedTabSlotsByBundleID[normalizedBundle] else {
            return nil
        }
        let resolvedNowDate = nowDate ?? stageManager.currentTime()
        queue.removeAll { slot in
            max(0, resolvedNowDate.timeIntervalSince(slot.closedAtDate)) > recentClosedTabSlotDiscoveryRetentionSeconds
        }
        let retentionSeconds = recentClosedTabSlotRetentionSeconds
        let isWithinRelaunchWindow: (RecentClosedTabSlot) -> Bool = { slot in
            let discoveryElapsed = max(0, resolvedNowDate.timeIntervalSince(slot.closedAtDate))
            if let launchDate = processLaunchDate {
                let relaunchGap = launchDate.timeIntervalSince(slot.closedAtDate)
                if relaunchGap >= -Self.recentClosedTabSlotPreCloseLaunchSlackSeconds
                    && relaunchGap <= retentionSeconds {
                    return true
                }
                if relaunchGap > retentionSeconds {
                    return false
                }
            }
            let uptimeElapsed = max(0, nowUptime - slot.closedAtUptime)
            return max(discoveryElapsed, uptimeElapsed) <= retentionSeconds
        }
        guard !queue.isEmpty else {
            recentClosedTabSlotsByBundleID.removeValue(forKey: normalizedBundle)
            return nil
        }
        let normalizedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isCompatibleWithCallerPID: (RecentClosedTabSlot) -> Bool = { slot in
            // If the app process did NOT exit/relaunch (same running PID) and both titles are non-empty
            // and different (e.g., WeChat main window vs. separate voice/video call window), do not let
            // the sibling window hijack the closed window's tab slot.
            if let pid, pid > 0, slot.closedPID > 0, pid == slot.closedPID,
               !normalizedTitle.isEmpty, !slot.normalizedTitle.isEmpty,
               normalizedTitle != slot.normalizedTitle {
                return false
            }
            // FR-007: an empty-title auxiliary window of the SAME still-running process (e.g. a popup
            // that outlives its main window for a moment) must never inherit the slot its process closed.
            if rejectSamePIDEmptyTitle, let pid, pid > 0, slot.closedPID == pid, normalizedTitle.isEmpty {
                return false
            }
            return true
        }
        let matchIndex: Int?
        if !normalizedTitle.isEmpty,
           let exactIdx = queue.lastIndex(where: {
               $0.stageID == stageID
                   && $0.displayKey == displayKey
                   && validPaneIDs.contains($0.paneID)
                   && $0.normalizedTitle == normalizedTitle
                   && isWithinRelaunchWindow($0)
           }) {
            matchIndex = exactIdx
        } else {
            matchIndex = queue.lastIndex(where: {
                $0.stageID == stageID
                    && $0.displayKey == displayKey
                    && validPaneIDs.contains($0.paneID)
                    && isCompatibleWithCallerPID($0)
                    && isWithinRelaunchWindow($0)
            })
        }
        guard let idx = matchIndex else {
            if let launchDate = processLaunchDate {
                queue.removeAll { slot in
                    launchDate.timeIntervalSince(slot.closedAtDate) > recentClosedTabSlotRetentionSeconds
                        && max(0, resolvedNowDate.timeIntervalSince(slot.closedAtDate)) > recentClosedTabSlotRetentionSeconds
                }
            }
            if queue.isEmpty {
                recentClosedTabSlotsByBundleID.removeValue(forKey: normalizedBundle)
            } else {
                recentClosedTabSlotsByBundleID[normalizedBundle] = queue
            }
            return nil
        }
        let consumed = queue.remove(at: idx)
        if queue.isEmpty {
            recentClosedTabSlotsByBundleID.removeValue(forKey: normalizedBundle)
        } else {
            recentClosedTabSlotsByBundleID[normalizedBundle] = queue
        }
        return consumed
    }

    static func insertWindow(
        _ windowID: WindowID,
        into paneStates: inout [UUID: BentoPaneRuntimeState],
        using slot: RecentClosedTabSlot,
        isWindowFocused: Bool = false
    ) {
        guard var paneState = paneStates[slot.paneID],
              !paneState.windowIDs.contains(windowID) else {
            return
        }
        if slot.closedWindowID != windowID,
           let deadIndex = paneState.windowIDs.firstIndex(of: slot.closedWindowID) {
            paneState.windowIDs[deadIndex] = windowID
            paneState.mruWindowIDs.removeAll { $0 == slot.closedWindowID }
            if slot.wasActiveTab || isWindowFocused || paneState.activeTabIndex == deadIndex {
                paneState.activeTabIndex = deadIndex
                paneState.recordMRUFocus(windowID)
            }
            paneState.syncLauncherState()
            paneStates[slot.paneID] = paneState
            return
        }
        let insertIndex = min(max(0, slot.tabIndex), paneState.windowIDs.count)
        paneState.windowIDs.insert(windowID, at: insertIndex)
        if slot.wasActiveTab || isWindowFocused || paneState.windowIDs.count == 1 {
            paneState.activeTabIndex = insertIndex
            paneState.recordMRUFocus(windowID)
        } else if insertIndex <= paneState.activeTabIndex {
            paneState.activeTabIndex += 1
        }
        paneState.syncLauncherState()
        paneStates[slot.paneID] = paneState
    }

    func isExplicitlyManagedByRuleOrOverride(
        _ window: TrackedWindow,
        stageMode: DefaultWindowMode,
        displayKey: String?
    ) -> Bool {
        if windowBehaviorRules.runtimeWindowBehaviorOverride(for: window.windowID) == .manageInLayout {
            return true
        }
        let inspection = windowBehaviorRules.inspectBehavior(
            for: WindowLayoutCandidate(trackedWindow: window),
            stageMode: stageMode,
            displayStableKey: displayKey
        )
        return inspection.matchedRule != nil && inspection.effectiveMode == .manageInLayout
    }

    /// Returns `true` when `pid` already owns at least one other live (currently tracked),
    /// non-fullscreen managed window (excluding `.keepFloating` overrides/rules and auto-floating
    /// popups outside panes/tile trees), signaling that newly spawned windows are secondary/auxiliary.
    func pidOwnsOtherLiveManagedWindow(
        pid: pid_t,
        excludingWindowID: WindowID,
        inStageID: StageID? = nil
    ) -> Bool {
        guard pid > 0 else { return false }
        var assignedManagedWindowIDs = Set<WindowID>()
        for (sdKey, paneMap) in bentoPaneStatesByStageDisplay
        where inStageID == nil || sdKey.stageID == inStageID {
            for pane in paneMap.values {
                assignedManagedWindowIDs.formUnion(pane.windowIDs)
            }
        }
        for (sdKey, tree) in tileTreesByStageDisplay
        where inStageID == nil || sdKey.stageID == inStageID {
            assignedManagedWindowIDs.formUnion(tree.allWindowIDs)
        }
        return windowTracker.windows.contains { (other: TrackedWindow) -> Bool in
            guard other.pid == pid,
                  other.windowID != excludingWindowID,
                  !other.isFullscreen else {
                return false
            }
            let owningStage: Stage? = inStageID.flatMap { stageManager.stage(for: $0) }
                ?? stageManager.stageContaining(windowID: other.windowID)
            guard let owningStage, owningStage.windows.contains(other.windowID) else {
                return false
            }
            let otherDisplayKey = owningStage.windowRecords[other.windowID]?.displayKey
            if windowBehaviorRules.runtimeWindowBehaviorOverride(for: other.windowID) == .keepFloating {
                return false
            }
            let inspection = windowBehaviorRules.inspectBehavior(
                for: WindowLayoutCandidate(trackedWindow: other),
                stageMode: owningStage.mode,
                displayStableKey: otherDisplayKey
            )
            if inspection.effectiveMode == .keepFloating {
                return false
            }
            let effectiveMode: DefaultWindowMode
            if let otherDisplayKey, !otherDisplayKey.isEmpty {
                effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: otherDisplayKey, stageMode: owningStage.mode)
            } else {
                effectiveMode = owningStage.mode
            }
            if effectiveMode == .tabbedLayout || effectiveMode == .bentoBox || preferencesStore.tilingAutoBSPEnabled {
                return assignedManagedWindowIDs.contains(other.windowID)
            }
            return true
        }
    }

    @discardableResult
    func claimRecentClosedTabSlotsIfNeeded(
        for windows: [TrackedWindow],
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard (!recentClosedTabSlotsByBundleID.isEmpty || !historicalTabSlotByBundleStageKey.isEmpty),
              !windows.isEmpty else {
            return false
        }
        let monitors = activeNonMirroredMonitors()
        var claimedAny = false
        for window in windows {
            guard !window.isFullscreen,
                  windowBehaviorRules.runtimeWindowBehaviorOverride(for: window.windowID) != .keepFloating,
                  let owningStage = stageManager.stageContaining(windowID: window.windowID) else {
                continue
            }
            let displayKey = resolvedMonitor(for: window, in: monitors)?.stableKey
                ?? owningStage.windowRecords[window.windowID]?.displayKey
                ?? monitors.first?.stableKey
            guard let displayKey else { continue }
            // FR-007 / P2-2: Under keepFloating, block any new window spawned by a STILL-LIVE process
            // (even with an empty title) from claiming closed or historical tab slots unless explicitly managed.
            if preferencesStore.tabStackNewWindowPlacement == .keepFloating,
               !isExplicitlyManagedByRuleOrOverride(window, stageMode: owningStage.mode, displayKey: displayKey),
               pidOwnsOtherLiveManagedWindow(
                   pid: window.pid,
                   excludingWindowID: window.windowID,
                   inStageID: nil
               ) {
                continue
            }
            let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: displayKey, stageMode: owningStage.mode)
            guard effectiveMode == .tabbedLayout,
                  let config = resolvedPresetAndTabConfig(for: owningStage, displayKey: displayKey, effectiveMode: effectiveMode) else {
                continue
            }
            let sdKey = StageDisplayKey(stageID: owningStage.id, displayKey: displayKey)
            var paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
            let alreadyAssigned = paneStates.values.contains { $0.windowIDs.contains(window.windowID) }
            guard !alreadyAssigned else { continue }
            let validPaneIDs = Set(config.preset.rootNode.allPaneIDs)
            let wasHistRestored = stageManager.consumeHistoricalRestoreFlag(for: window.windowID)
            let rejectSamePIDEmptyTitle = preferencesStore.tabStackNewWindowPlacement == .keepFloating
                && !isExplicitlyManagedByRuleOrOverride(window, stageMode: owningStage.mode, displayKey: displayKey)
            let resolvedSlot = consumeRecentClosedTabSlot(
                forBundleID: window.bundleIdentifier,
                title: window.title,
                pid: window.pid,
                stageID: owningStage.id,
                displayKey: displayKey,
                validPaneIDs: validPaneIDs,
                processLaunchDate: window.processLaunchDate,
                rejectSamePIDEmptyTitle: rejectSamePIDEmptyTitle,
                nowUptime: nowUptime,
                nowDate: stageManager.currentTime()
            ) ?? ((wasHistRestored || !stageManager.isStageVisibleOnAnyDisplay(owningStage.id))
                ? lookupHistoricalTabSlot(
                    forBundleID: window.bundleIdentifier,
                    title: window.title,
                    stageID: owningStage.id,
                    displayKey: displayKey,
                    validPaneIDs: validPaneIDs,
                    nowDate: stageManager.currentTime()
                )
                : nil)
            guard let slot = resolvedSlot else {
                continue
            }
            Self.insertWindow(
                window.windowID,
                into: &paneStates,
                using: slot,
                isWindowFocused: window.isFocused
            )
            bentoPaneStatesByStageDisplay[sdKey] = paneStates
            claimedAny = true
        }
        return claimedAny
    }

    var lastTabStackHideUptimeByPID: [pid_t: TimeInterval] = [:]
    var lastTabStackHideActionUptime: TimeInterval = 0
    var tabStackHideBounceWindowSeconds: TimeInterval = 1.6
    var tabStackDockUnminimizeCooldownSeconds: TimeInterval = 1.6
    var lastTabStackMinimizeUptimeByWindowID: [WindowID: TimeInterval] = [:]
    var lastTabStackUnminimizeUptimeByWindowID: [WindowID: TimeInterval] = [:]
    var recentImplicitTabActivationUptimesByPaneID: [UUID: [TimeInterval]] = [:]
    var implicitTabActivationSuppressedUntilByPaneID: [UUID: TimeInterval] = [:]
    var tabStackVisibilityEpochByWindowID: [WindowID: UInt64] = [:]
    var tabStackDeferredResyncTasksByPID: [pid_t: Task<Void, Never>] = [:]
    var tabStackDeferredResyncTokensByPID: [pid_t: UUID] = [:]
    var tabStackPendingUnminimizeWindowIDs: Set<WindowID> = []
    var tabStackInFlightMinimizeWindowIDs: Set<WindowID> = []
    var tabStackDeclinedHideRetryTasksByPID: [pid_t: Task<Void, Never>] = [:]
    var tabStackDeclinedHideRetryEpochByPID: [pid_t: UInt64] = [:]
    var tabStackSelectionInFlightCount: Int = 0
    /// Monotonic generation bumped on every TabStack activation so a swap that resumes after a newer
    /// selection detects it is stale and never hides/parks the newer active tab (review P1-1).
    var tabStackActivationGeneration: UInt64 = 0
    var isCommittingTabStackSelection: Bool {
        tabStackSelectionInFlightCount > 0
    }
    var hasInFlightTabStackVisibilityTransition: Bool {
        !tabStackInFlightMinimizeWindowIDs.isEmpty
            || !tabStackPendingUnminimizeWindowIDs.isEmpty
            || !tabStackDeclinedHideRetryTasksByPID.isEmpty
    }
    var tabStackAppVisibilityDriver: (any AppVisibilityControlling)?
    var nativeWindowTabController: any NativeWindowTabControlling
    var enableTabStackSIPFallbackOverride: Bool?
    var enableTabStackCornerParkOverride: Bool?

    var isTabStackSIPFallbackEnabled: Bool {
        enableTabStackSIPFallbackOverride ?? (runtimeConfiguration.orderPanelsOnScreen && NSApp != nil)
    }

    var isTabStackCornerParkEnabled: Bool {
        enableTabStackCornerParkOverride ?? true
    }

    func syncCachedDisplayBoundsForFrameParker() {
        let bounds = monitorManager.connectedMonitors().map(\.frame)
        connectedDisplayBoundsLock.withLock { $0 = bounds }
    }

    func isWindowConcealedByTabStack(_ windowID: WindowID) -> Bool {
        tabStackHiddenWindowIDs.contains(windowID)
            || retainedAlphaZeroTabWindowIDs.contains(windowID)
            || tabStackAppHiddenWindowIDs.contains(windowID)
            || tabStackMinimizedWindowIDs.contains(windowID)
            || retainedMinimizedTabWindowIDs.contains(windowID)
            || tabStackParkedWindowIDs.contains(windowID)
            || retainedParkedTabWindowIDs.contains(windowID)
            || tabStackCoveredBehindWindowIDs.contains(windowID)
    }

    func resolvedTabStackVisibilityDriver() -> any AppVisibilityControlling {
        tabStackAppVisibilityDriver ?? LiveAppVisibilityDriver()
    }

    @discardableResult
    func nextTabStackVisibilityEpoch(for windowID: WindowID) -> UInt64 {
        let next = (tabStackVisibilityEpochByWindowID[windowID] ?? 0) &+ 1
        tabStackVisibilityEpochByWindowID[windowID] = next
        return next
    }

    func isWindowAppHiddenByTabStack(windowID: WindowID, pid: pid_t) -> Bool {
        tabStackAppHiddenWindowIDs.contains(windowID)
            || (pid > 0 && tabStackAppHiddenPIDs.contains(pid))
    }

    func isWindowMinimizedByTabStack(_ windowID: WindowID) -> Bool {
        tabStackMinimizedWindowIDs.contains(windowID)
            || retainedMinimizedTabWindowIDs.contains(windowID)
            || tabStackPendingUnminimizeWindowIDs.contains(windowID)
            || tabStackInFlightMinimizeWindowIDs.contains(windowID)
    }

    func isWindowParkedOrCoveredByTabStack(_ windowID: WindowID) -> Bool {
        tabStackParkedWindowIDs.contains(windowID)
            || retainedParkedTabWindowIDs.contains(windowID)
            || tabStackCoveredBehindWindowIDs.contains(windowID)
    }

    func recordTabStackUnminimizeInitiated(
        for windowID: WindowID,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        lastTabStackUnminimizeUptimeByWindowID[windowID] = nowUptime
        if lastTabStackUnminimizeUptimeByWindowID.count > 64 {
            lastTabStackUnminimizeUptimeByWindowID = lastTabStackUnminimizeUptimeByWindowID.filter {
                (nowUptime - $0.value) <= 5.0
            }
        }
    }

    func wasWindowRecentlyUnminimizedByTabStack(
        _ windowID: WindowID,
        within seconds: TimeInterval = 2.0,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard let stamped = lastTabStackUnminimizeUptimeByWindowID[windowID] else {
            return false
        }
        if (nowUptime - stamped) <= seconds {
            return true
        }
        lastTabStackUnminimizeUptimeByWindowID.removeValue(forKey: windowID)
        return false
    }

    func resetImplicitTabActivationOscillation(forPaneIDs paneIDs: some Sequence<UUID>) {
        for paneID in paneIDs {
            recentImplicitTabActivationUptimesByPaneID.removeValue(forKey: paneID)
            implicitTabActivationSuppressedUntilByPaneID.removeValue(forKey: paneID)
        }
    }

    func shouldTripImplicitTabActivationCircuitBreaker(
        forPaneID paneID: UUID,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        if let suppressedUntil = implicitTabActivationSuppressedUntilByPaneID[paneID] {
            if nowUptime < suppressedUntil {
                return true
            }
            implicitTabActivationSuppressedUntilByPaneID.removeValue(forKey: paneID)
        }
        var timestamps = (recentImplicitTabActivationUptimesByPaneID[paneID] ?? []).filter {
            (nowUptime - $0) <= 2.0
        }
        timestamps.append(nowUptime)
        if timestamps.count >= 3 {
            recentImplicitTabActivationUptimesByPaneID.removeValue(forKey: paneID)
            implicitTabActivationSuppressedUntilByPaneID[paneID] = nowUptime + 1.5
            OpenStageLog.app.warning(
                "Tripped implicit TabStack oscillation circuit breaker for pane \(paneID.uuidString); holding current active tab for 1.5s."
            )
            return true
        }
        recentImplicitTabActivationUptimesByPaneID[paneID] = timestamps
        return false
    }

    func isPIDInTabStackHideBounceWindow(
        _ pid: pid_t,
        within seconds: TimeInterval? = nil,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0 else { return false }
        let window = seconds ?? tabStackHideBounceWindowSeconds
        if let last = lastTabStackHideUptimeByPID[pid], (nowUptime - last) < window {
            return true
        }
        if tabStackAppHiddenPIDs.contains(pid),
           lastTabStackHideActionUptime > 0,
           (nowUptime - lastTabStackHideActionUptime) < window {
            return true
        }
        return false
    }

    func shouldSuppressTabStackFocusBounce(
        forPID pid: pid_t,
        isExplicitSystemChromeClick: Bool,
        within seconds: TimeInterval? = nil,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0, !isExplicitSystemChromeClick else { return false }
        if isCommittingTabStackSelection {
            return true
        }
        let window = seconds ?? tabStackHideBounceWindowSeconds
        let inRecentGlobalTabHide = lastTabStackHideActionUptime > 0
            && (nowUptime - lastTabStackHideActionUptime) < window
        guard hasInFlightTabStackVisibilityTransition
            || inRecentGlobalTabHide
            || isPIDInTabStackHideBounceWindow(pid, within: window, nowUptime: nowUptime) else {
            return false
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        let ownsActiveTab = visibility.active.contains { resolvePIDForTabWindow($0) == pid }
        let ownsInactiveTab = visibility.inactive.contains { resolvePIDForTabWindow($0) == pid }
        return ownsInactiveTab && !ownsActiveTab
    }

    func shouldSuppressTabStackFocusedWindowBounce(
        _ windowID: WindowID,
        isExplicitSystemChromeClick: Bool,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard !isExplicitSystemChromeClick else { return false }
        if isCommittingTabStackSelection {
            return true
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        guard visibility.inactive.contains(windowID), !visibility.active.contains(windowID) else {
            return false
        }
        if hasPendingOverviewDockedTabFocus || hasInFlightTabStackVisibilityTransition {
            return true
        }
        if isWindowAlphaOffscreenStashed(windowID) {
            return true
        }
        let window = tabStackHideBounceWindowSeconds
        if lastTabStackHideActionUptime > 0,
           (nowUptime - lastTabStackHideActionUptime) < window {
            return true
        }
        if isWindowMinimizedByTabStack(windowID),
           let lastMin = lastTabStackMinimizeUptimeByWindowID[windowID],
           (nowUptime - lastMin) < window {
            return true
        }
        if let pid = resolvePIDForTabWindow(windowID),
           stageManager.hasActiveOrRecentOverlayWindow(forPID: pid)
            || isPIDInTabStackHideBounceWindow(pid, within: window, nowUptime: nowUptime) {
            return true
        }
        return false
    }

    func isPIDRecentlyHiddenByTabStack(
        _ pid: pid_t,
        within seconds: TimeInterval = 2.0,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0 else { return false }
        if tabStackAppHiddenPIDs.contains(pid) {
            return true
        }
        if let last = lastTabStackHideUptimeByPID[pid] {
            if (nowUptime - last) <= seconds {
                return true
            }
            lastTabStackHideUptimeByPID.removeValue(forKey: pid)
        }
        return false
    }

    // `TabStackVisibilityLedger` automatically maintains its lock-protected mirror on mutation.
    var lastKnownBentoPresetIDByStage: [StageID: UUID] = [:]
    var lastKnownBentoPresetByStage: [StageID: BentoPreset] = [:]
    var overlayToRealPaneID: [UUID: (displayKey: String, realPaneID: UUID)] = [:]
    var overlayToRealSplitID: [UUID: (displayKey: String, realSplitID: UUID)] = [:]
    var multiDisplayUndoStateBySnapshotID: [UUID: MultiDisplayUndoState] = [:]
    var multiDisplayUndoSnapshotOrder: [UUID] = []
    struct DeletedStageUndoSnapshot {
        let name: String
        let mode: DefaultWindowMode
        let primaryDisplayKey: String?
        let isPinned: Bool
        let originalIndex: Int
        let wasActive: Bool
        let activeDisplayKeys: [String]
        let windowIDs: [WindowID]
        let focusedWindowID: WindowID?
        let assignedPresetID: UUID?
        let bentoPaneStatesByDisplayKey: [String: [UUID: BentoPaneRuntimeState]]
        let tileTreesByDisplayKey: [String: TileTreeRoot]
        let canvasBoundsOverrideByDisplayKey: [String: PersistedRect]
    }
    var deletedStageUndoStack: [DeletedStageUndoSnapshot] = []
    /// Optional confirmation hook for `.closeStage` shortcut (used in tests and custom UI flows).
    public var closeStageShortcutConfirmationHandler: (@MainActor (Stage) -> Bool)?
    var pendingSplitResizeUndoBySDKey: [StageDisplayKey: PendingSplitResizeBaseline] = [:]
    var savedNativeFramesByStage: [StageID: [WindowID: CGRect]] = [:]
    var lastFloatingFrameByWindowID: [WindowID: CGRect] = [:]
    var lastRestoredWorkspaceSetupID: UUID?
    var lastKnownStageModes: [StageID: DefaultWindowMode] = [:]
    var suppressStageModeEventRetile = false
    var isSuppressingAssignmentLayoutSync = false
    var isSuppressingNativeTabGroupMoveCleanup = false
    var isPerformingLayoutUndo = false
    var isShutDown = false
    var wasDesktopExposureActive = false
    var exposureRecoveryTask: Task<Void, Never>?
    var autoRetileTask: Task<Void, Never>?
    var stageModeTransitionTask: Task<Void, Never>?
    var stageActivationLayoutTask: Task<Void, Never>?
    var lastPreSwitchedOverlayStageID: StageID?
    var windowStageAssignmentsTask: Task<Void, Never>?
    var workspaceAutoSaveTask: Task<Void, Never>?
    var workspaceLayoutSaveDebounceTask: Task<Void, Never>?
    let workspaceSaveWriteQueue = DispatchQueue(
        label: "com.openstage.persistence.workspace.\(UUID().uuidString)",
        qos: .utility
    )
    var lastPersistedWorkspaceLayoutDigest: Data?
    public internal(set) var workspaceLayoutDiskWriteCount: Int = 0
    struct ObservedConstrainedWindowFrame: Sendable, Equatable {
        let requestedSize: CGSize
        let actualFrame: CGRect
    }

    var lastRequestedFrameByWindowID: [WindowID: CGRect] = [:]
    var observedConstrainedFrameByWindowID: [WindowID: ObservedConstrainedWindowFrame] = [:]
    var lastDirectConstrainedWriteUptimeByWindowID: [WindowID: TimeInterval] = [:]
    var unclampedTabContentFrameByWindowID: [WindowID: CGRect] = [:]
    var pendingPaneTabBlueprintsBySDKey: [StageDisplayKey: [UUID: [PersistedPaneTabSlot]]] = [:]
    var pendingStageWindowBlueprintsByStageID: [StageID: [WindowIdentityRecord]] = [:]
    var pendingRebootBlueprintExpiresAt: Date?
    var claimedRebootLiveWindowIDs: Set<WindowID> = []
    struct HealthyWorkspaceLayoutBaseline {
        let capturedAt: Date
        let totalStageWindows: Int
        let totalTabbedWindows: Int
        let record: RuntimeWorkspaceLayoutRecord
    }
    var preShutdownLayoutBaseline: HealthyWorkspaceLayoutBaseline?
    public internal(set) var isSystemPoweringOff: Bool = false
    public var bootSessionUUIDProvider: @Sendable () -> String? = AppContainer.currentSystemBootSessionUUID
    var postAnimationRaiseTask: Task<Void, Never>?
    var postAnimationRaiseEpoch: UInt64 = 0
    var postSamePIDMinimizeFocusTask: Task<Void, Never>?
    var postSamePIDMinimizeFocusEpoch: UInt64 = 0

    static let constrainedWindowSizeTolerance: CGFloat = 4.0

    @discardableResult
    func recordObservedWindowFrameAfterResize(
        windowID: WindowID,
        requestedFrame: CGRect,
        actualFrame: CGRect,
        bundleIdentifier: String?,
        fromDirectAXWrite: Bool = false
    ) -> Bool {
        if fromDirectAXWrite {
            lastDirectConstrainedWriteUptimeByWindowID[windowID] = ProcessInfo.processInfo.systemUptime
        }
        let displayBounds = monitorManager.connectedMonitors().map(\.frame)
        if !displayBounds.isEmpty
            && liveWindowFrameParker.isWindowCornerParked(windowID: windowID, frame: actualFrame, in: displayBounds) {
            return false
        }
        guard actualFrame.width >= 60.0, actualFrame.height >= 40.0 else {
            return false
        }
        if nativeSpaceCoordinator.isFrameConverged(
            actual: actualFrame,
            expected: requestedFrame,
            bundleIdentifier: bundleIdentifier,
            windowID: windowID
        ) {
            if let mTarget = managedPaneTargetsByWindowID[windowID],
               isTargetCurrentlyActiveNonNative(mTarget) {
                provenConvergedPaneSizeByWindowID[windowID] = requestedFrame.size
            }
            _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: windowID)
            _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: windowID)
            return observedConstrainedFrameByWindowID.removeValue(forKey: windowID) != nil
        }
        let tolerance = Self.constrainedWindowSizeTolerance
        let isConstrained = (actualFrame.width < requestedFrame.width - tolerance
            || actualFrame.height < requestedFrame.height - tolerance)
            && actualFrame.intersects(requestedFrame)
        if isConstrained {
            if !fromDirectAXWrite
                && hasProvenConvergedPaneSize(for: windowID, matching: requestedFrame.size) {
                return false
            }
            let next = ObservedConstrainedWindowFrame(
                requestedSize: requestedFrame.size,
                actualFrame: actualFrame
            )
            if let existing = observedConstrainedFrameByWindowID[windowID],
               abs(existing.requestedSize.width - next.requestedSize.width) <= 1.0,
               abs(existing.requestedSize.height - next.requestedSize.height) <= 1.0,
               abs(existing.actualFrame.origin.x - next.actualFrame.origin.x) <= 1.0,
               abs(existing.actualFrame.origin.y - next.actualFrame.origin.y) <= 1.0,
               abs(existing.actualFrame.width - next.actualFrame.width) <= 1.0,
               abs(existing.actualFrame.height - next.actualFrame.height) <= 1.0 {
                return false
            }
            observedConstrainedFrameByWindowID[windowID] = next
            return true
        }
        return observedConstrainedFrameByWindowID.removeValue(forKey: windowID) != nil
    }

    func adaptedSolvedPaneForConstrainedActiveWindow(
        _ pane: BentoSolvedPane,
        placement: BentoTabBarPlacement,
        reserveTabBarSpace: Bool
    ) -> BentoSolvedPane {
        guard let activeWID = pane.activeWindowID,
              let observed = observedConstrainedFrameByWindowID[activeWID] else {
            return pane
        }
        let tolerance = Self.constrainedWindowSizeTolerance
        guard abs(observed.requestedSize.width - pane.contentFrame.width) <= tolerance,
              abs(observed.requestedSize.height - pane.contentFrame.height) <= tolerance else {
            return pane
        }
        return pane.adaptedForConstrainedWindow(
            observed.actualFrame,
            placement: placement,
            reserveTabBarSpace: reserveTabBarSpace,
            tolerance: tolerance
        )
    }

    func reconcileObservedConstrainedFramesIfNeeded(for windows: [TrackedWindow]) {
        guard !windows.isEmpty,
              !isShutDown,
              !stageManager.isSwitching,
              !desktopExposureMonitor.isExposureActive,
              !tileAnimator.isAnimating,
              !animationMailbox.metrics.hasPending else {
            return
        }
        if NSApp != nil && (NSEvent.pressedMouseButtons & 1) != 0 {
            return
        }
        let tolerance = Self.constrainedWindowSizeTolerance
        let usesLiveAX = windowAccessibility.usesLiveAXClient || simulateLiveAXConstrainedFrameReconciliationForTesting
        let nowUptime = ProcessInfo.processInfo.systemUptime
        for win in windows {
            let wid = win.windowID
            guard !isManagedPaneAnimationActive(for: wid),
                  attachedSubwindowFallbackByWindowID[wid] == nil,
                  !completedAttachedSubwindowRebalances.contains(where: { $0.windowID == wid }),
                  !hasActivePostSubwindowCloseRestore(for: wid, nowUptime: nowUptime) else {
                continue
            }
            guard usesLiveAX || observedConstrainedFrameByWindowID[wid] != nil else { continue }
            if let directAt = lastDirectConstrainedWriteUptimeByWindowID[wid],
               (nowUptime - directAt) < 0.4 {
                continue
            }
            guard !win.isMinimized,
                  !win.isHiddenByApp,
                  !isWindowAlphaOffscreenStashed(wid),
                  !tabStackAppHiddenWindowIDs.contains(wid),
                  !isWindowMinimizedByTabStack(wid),
                  !tabStackParkedWindowIDs.contains(wid),
                  !retainedParkedTabWindowIDs.contains(wid),
                  let requested = lastRequestedFrameByWindowID[wid],
                  let unclamped = unclampedTabContentFrameByWindowID[wid],
                  !hasProvenConvergedPaneSize(for: wid, matching: requested.size),
                  abs(requested.width - unclamped.width) <= tolerance,
                  abs(requested.height - unclamped.height) <= tolerance else {
                continue
            }
            _ = recordObservedWindowFrameAfterResize(
                windowID: wid,
                requestedFrame: requested,
                actualFrame: win.frame,
                bundleIdentifier: win.bundleIdentifier
            )
        }
    }
    var nativeStackHoverTask: Task<Void, Never>?
    var nativeStackHoverTargetWindowID: WindowID?
    var nativeStackHoverReadyTargetWindowID: WindowID?
    var nativeStackHoverCompletedTargetWindowID: WindowID?
    var initialNativeSplitRatioByPairID: [UUID: Double] = [:]
    static let stageSwitchSettleDurationSeconds: TimeInterval = 0.75
    var stageSwitchSettleUntilUptime: TimeInterval = 0
    var isDragInteractionActive = false

    func armStageSwitchSettleWindow(duration: TimeInterval = AppContainer.stageSwitchSettleDurationSeconds) {
        let candidate = ProcessInfo.processInfo.systemUptime + max(0, duration)
        if candidate > stageSwitchSettleUntilUptime {
            stageSwitchSettleUntilUptime = candidate
        }
    }

    func clearStageSwitchSettleWindow() {
        stageSwitchSettleUntilUptime = 0
    }

    var isInStageSwitchSettleWindow: Bool {
        stageManager.isSwitching
            || (!isActiveWindowManagementDragInProgress()
                && ProcessInfo.processInfo.systemUptime < stageSwitchSettleUntilUptime)
    }
    var lastRetileStructureSignature: StageLayoutSignature?
    var lastActivatedStageUptimeByID: [StageID: TimeInterval] = [:]
    var postSwitchLayoutSettleTask: Task<Void, Never>?
    var materializedRescueRetileTask: Task<Void, Never>?
    var pendingMaterializedRescueStageIDs: Set<StageID> = []
    var pendingMaterializedRescueShouldActivateFocus = false
    var deferredReisolationTasksByPID: [pid_t: Task<Void, Never>] = [:]
    var deferredReisolationTokensByPID: [pid_t: UUID] = [:]
    var overlayConcealedOriginalFramesByWindowID: [WindowID: (pid: pid_t, frame: PersistedRect)] = [:]
    var postUnhideOverlayConcealTasksByPID: [pid_t: Task<Void, Never>] = [:]
    var postUnhideOverlayConcealTokensByPID: [pid_t: UUID] = [:]
    var lastObservedFrontmostPID: pid_t = 0
    var lastObservedFrontmostBundleID: String?
    var lastFinderActiveUptime: TimeInterval = 0
    var simulatedOnScreenWindowIDsForTesting: Set<WindowID>?
    var cachedOnScreenWindowIDsSnapshot: (uptime: TimeInterval, ids: Set<WindowID>)?

    struct AttachedSubwindowFallbackRecord: Sendable, Equatable {
        let windowID: WindowID
        let pid: pid_t
        let attachedOwnerPID: pid_t
        let stageID: StageID
        let displayKey: String
        let targetPaneFrame: CGRect
        let fallbackFrame: CGRect
        let attachedWindowID: WindowID

        init(
            windowID: WindowID,
            pid: pid_t,
            attachedOwnerPID: pid_t? = nil,
            stageID: StageID,
            displayKey: String,
            targetPaneFrame: CGRect,
            fallbackFrame: CGRect,
            attachedWindowID: WindowID
        ) {
            self.windowID = windowID
            self.pid = pid
            self.attachedOwnerPID = attachedOwnerPID ?? pid
            self.stageID = stageID
            self.displayKey = displayKey
            self.targetPaneFrame = targetPaneFrame
            self.fallbackFrame = fallbackFrame
            self.attachedWindowID = attachedWindowID
        }
    }

    struct ManagedWindowTarget: Sendable, Equatable {
        let windowID: WindowID
        let pid: pid_t
        let stageID: StageID
        let displayKey: String
        let monitorSafeArea: CGRect
        let targetPaneFrame: CGRect
        let effectiveMode: DefaultWindowMode
    }

    struct RebalancedAttachedSubwindowSignature: Hashable, Sendable {
        let windowID: WindowID
        let attachedWindowID: WindowID
        let targetPaneX: Int
        let targetPaneY: Int
        let targetPaneWidth: Int
        let targetPaneHeight: Int
    }

    var windowServerSubwindowsProvider: @Sendable () -> [WindowServerSubwindowEntry] = { [] }
    var isSubwindowAliveInWindowServer: @Sendable (_ windowID: WindowID, _ pid: pid_t) -> Bool = { _, _ in false }
    var targetedSplitterDragHandler: @Sendable (
        _ pid: pid_t,
        _ windowID: WindowID,
        _ windowCGFrame: CGRect,
        _ fromLeadingX: CGFloat,
        _ toLeadingX: CGFloat
    ) async -> Bool = { _, _, _, _, _ in false }
    var attachedSubwindowStepDelayNanoseconds: UInt64 = 65_000_000
    var driftConvergenceDebounceNanoseconds: UInt64 = 70_000_000
    var managedPaneTransitionFrameIntervalNanoseconds: UInt64 = 8_333_333
    var activeManagedPaneTransitionTokenByWindowID: [WindowID: UUID] = [:]

    func isManagedPaneAnimationActive(for windowID: WindowID) -> Bool {
        activeManagedPaneTransitionTokenByWindowID[windowID] != nil
            || inFlightSubwindowRebalanceWindowIDs.contains(windowID)
    }
    var attachedSubwindowFallbackByWindowID: [WindowID: AttachedSubwindowFallbackRecord] = [:]
    var managedPaneTargetsByWindowID: [WindowID: ManagedWindowTarget] = [:]
    var rebalancedAttachedSubwindowFailureCountBySignature: [RebalancedAttachedSubwindowSignature: Int] = [:]
    var completedAttachedSubwindowRebalances: Set<RebalancedAttachedSubwindowSignature> = []
    var inFlightSubwindowRebalanceWindowIDs: Set<WindowID> = []
    var isPerformingManagedWindowDriftConvergence = false
    var hasPendingPostConvergenceRecheck = false
    var exhaustedStandaloneOverflowSnapByWindowID: [WindowID: CGRect] = [:]
    var provenConvergedPaneSizeByWindowID: [WindowID: CGSize] = [:]
    var standaloneUnderflowSnapAttemptsByWindowID: [WindowID: Int] = [:]
    var exhaustedStandaloneUnderflowSnapByWindowID: [WindowID: CGRect] = [:]
    var postSubwindowCloseRestoreUntilByWindowID: [WindowID: TimeInterval] = [:]
    var postSubwindowCloseRestoreAttemptsByWindowID: [WindowID: Int] = [:]
    var simulateLiveAXConstrainedFrameReconciliationForTesting = false
    let independentManagedWindowIDsLock = OSAllocatedUnfairLock<Set<WindowID>>(initialState: [])

    func hasProvenConvergedPaneSize(
        for windowID: WindowID,
        matching expectedSize: CGSize
    ) -> Bool {
        guard let proven = provenConvergedPaneSizeByWindowID[windowID] else {
            return false
        }
        let tolerance = Self.constrainedWindowSizeTolerance
        return proven.width >= expectedSize.width - tolerance
            && proven.height >= expectedSize.height - tolerance
    }

    func hasActivePostSubwindowCloseRestore(
        for windowID: WindowID,
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard let deadline = postSubwindowCloseRestoreUntilByWindowID[windowID] else {
            return false
        }
        if nowUptime > deadline {
            postSubwindowCloseRestoreUntilByWindowID.removeValue(forKey: windowID)
            postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: windowID)
            return false
        }
        return true
    }

    func markPostSubwindowCloseRestoreNeeded(
        for windowID: WindowID,
        durationSeconds: TimeInterval = 1.5
    ) {
        guard managedPaneTargetsByWindowID[windowID]?.effectiveMode != .native else {
            return
        }
        postSubwindowCloseRestoreUntilByWindowID[windowID] = ProcessInfo.processInfo.systemUptime + durationSeconds
        postSubwindowCloseRestoreAttemptsByWindowID.removeValue(forKey: windowID)
        _ = observedConstrainedFrameByWindowID.removeValue(forKey: windowID)
        _ = exhaustedStandaloneOverflowSnapByWindowID.removeValue(forKey: windowID)
        _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: windowID)
        _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: windowID)
        if let target = managedPaneTargetsByWindowID[windowID] {
            driftRepairScheduler.recordExpectedFrames([windowID: target.targetPaneFrame], resetUnchangedAttempts: true)
        }
    }
    var managedWindowDriftConvergenceTask: Task<Void, Never>?
    var managedWindowFollowUpProbeTask: Task<Void, Never>?
    var attachedSubwindowCloseWatcherTask: Task<Void, Never>?
    var attachedSubwindowCloseWatcherToken = UUID()
    var suppressAttachedSubwindowRebalance = false

    nonisolated func protectedAlphaHiddenWindowIDs() -> Set<WindowID> {
        let stashed = stashJournal.cachedStashedWindowIDs()
        let tabHidden = tabStackVisibilityLedger.allHiddenWindowIDsSnapshot()
        return tabHidden.isEmpty ? stashed : stashed.union(tabHidden)
    }

    func resolvePIDForTabWindow(_ wid: WindowID) -> pid_t? {
        if let pid = windowTracker.window(for: wid)?.pid, pid > 0 {
            return pid
        }
        for stage in stageManager.stages {
            if let pid = stage.windowRecords[wid]?.pid, pid > 0 {
                return pid
            }
        }
        if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil {
            return WindowAccessibility.liveWindowServerPIDLookup(wid)
        }
        return nil
    }

    func isWindowStashedOrInactiveOnly(_ wid: WindowID) -> Bool {
        let stashed = stashJournal.cachedStashedWindowIDs()
        if stashed.contains(wid) {
            return true
        }
        let stageSets = activeStageVisibleAndInactiveOnlyWindowSets()
        return stageSets.inactiveOnly.contains(wid) && !stageSets.visible.contains(wid)
    }

    func pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: Bool) {
        var stillNeeded = Set<pid_t>()
        for wid in tabStackAppHiddenWindowIDs {
            if let pid = resolvePIDForTabWindow(wid), pid > 0 {
                stillNeeded.insert(pid)
            }
        }
        let orphaned = tabStackAppHiddenPIDs.subtracting(stillNeeded)
        guard !orphaned.isEmpty else { return }
        tabStackAppHiddenPIDs.subtract(orphaned)

        guard unhideEligible && isTabStackSIPFallbackEnabled else { return }
        let stashedIDs = stashJournal.cachedStashedWindowIDs()
        let stageSets = activeStageVisibleAndInactiveOnlyWindowSets()
        let driver = resolvedTabStackVisibilityDriver()
        var unhiddenPIDs: [pid_t] = []
        for pid in orphaned where pid > 0 {
            guard !liveWindowVisibilityController.isPIDHiddenByOpenStage(pid) else { continue }
            let pidOwnedInInactiveOnly = stageManager.stages.contains { stage in
                stage.windows.contains { wid in
                    guard stashedIDs.contains(wid) || (stageSets.inactiveOnly.contains(wid) && !stageSets.visible.contains(wid)) else {
                        return false
                    }
                    return resolvePIDForTabWindow(wid) == pid
                }
            }
            guard !pidOwnedInInactiveOnly else { continue }
            if driver.unhideApplication(pid: pid) {
                unhiddenPIDs.append(pid)
            }
        }
        if !unhiddenPIDs.isEmpty {
            windowTracker.markApplicationsUnhidden(pids: Set(unhiddenPIDs))
        }
    }

    func restoreTabStackAlphaAndUnhide(_ windowID: WindowID, respectAlphaStash: Bool = false) {
        let wasTracked = tabStackHiddenWindowIDs.contains(windowID)
            || retainedAlphaZeroTabWindowIDs.contains(windowID)
            || tabStackAppHiddenWindowIDs.contains(windowID)
            || tabStackMinimizedWindowIDs.contains(windowID)
            || retainedMinimizedTabWindowIDs.contains(windowID)
            || tabStackParkedWindowIDs.contains(windowID)
            || retainedParkedTabWindowIDs.contains(windowID)
            || tabStackCoveredBehindWindowIDs.contains(windowID)
            || tabStackPendingUnminimizeWindowIDs.contains(windowID)
            || tabStackInFlightMinimizeWindowIDs.contains(windowID)
        guard wasTracked else { return }

        let epoch = nextTabStackVisibilityEpoch(for: windowID)
        let stashedOrInactiveOnly = isWindowStashedOrInactiveOnly(windowID)

        if !respectAlphaStash || !isWindowAlphaOffscreenStashed(windowID) {
            _ = windowSpaceBridge.setWindowAlpha(1.0, for: windowID)
            retainedAlphaZeroTabWindowIDs.remove(windowID)
        }

        let resolvedPID = resolvePIDForTabWindow(windowID)
        let wasAppHidden = tabStackAppHiddenWindowIDs.remove(windowID) != nil
        let wasMinimized = (tabStackMinimizedWindowIDs.remove(windowID) != nil)
            || (retainedMinimizedTabWindowIDs.remove(windowID) != nil)
            || (tabStackPendingUnminimizeWindowIDs.remove(windowID) != nil)
            || (tabStackInFlightMinimizeWindowIDs.remove(windowID) != nil)
        let wasParked = (tabStackParkedWindowIDs.remove(windowID) != nil)
            || (retainedParkedTabWindowIDs.remove(windowID) != nil)
        let parkedOriginal = tabStackParkedOriginalFramesByWindowID.removeValue(forKey: windowID)
        tabStackCoveredBehindWindowIDs.remove(windowID)
        lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: windowID)
        tabStackHiddenWindowIDs.remove(windowID)
        if wasParked {
            try? stashJournal.removeRestoredParkedTabWindows([windowID])
        }

        if let pid = resolvedPID, pid > 0 {
            tabStackDeclinedHideRetryTasksByPID.removeValue(forKey: pid)?.cancel()
            tabStackDeclinedHideRetryEpochByPID[pid] = (tabStackDeclinedHideRetryEpochByPID[pid] ?? 0) &+ 1
            let stillHasAppHiddenSibling = tabStackAppHiddenWindowIDs.contains { otherWID in
                otherWID != windowID && resolvePIDForTabWindow(otherWID) == pid
            }
            if !stillHasAppHiddenSibling {
                let pidWasTrackedHidden = tabStackAppHiddenPIDs.remove(pid) != nil
                if (wasAppHidden || pidWasTrackedHidden),
                   isTabStackSIPFallbackEnabled,
                   !stashedOrInactiveOnly,
                   !liveWindowVisibilityController.isPIDHiddenByOpenStage(pid) {
                    _ = resolvedTabStackVisibilityDriver().unhideApplication(pid: pid)
                    windowTracker.markApplicationsUnhidden(pids: [pid])
                }
            }
            if wasParked, let parkedOriginal, !stashedOrInactiveOnly {
                _ = liveWindowFrameParker.restoreFrame(windowID: windowID, pid: pid, originalFrame: parkedOriginal)
            }
            if wasMinimized && isTabStackSIPFallbackEnabled && !stashedOrInactiveOnly {
                tabStackPendingUnminimizeWindowIDs.insert(windowID)
                recordTabStackUnminimizeInitiated(for: windowID)
                Task { @MainActor [weak self] in
                    await self?.completeTabStackUnminimize(windowID, pid: pid, expectedEpoch: epoch)
                }
            }
        }
    }

    func clearTabStackTrackingForUserMinimize(_ windowID: WindowID) {
        _ = nextTabStackVisibilityEpoch(for: windowID)
        tabStackHiddenWindowIDs.remove(windowID)
        tabStackAppHiddenWindowIDs.remove(windowID)
        tabStackMinimizedWindowIDs.remove(windowID)
        retainedMinimizedTabWindowIDs.remove(windowID)
        let wasParked = (tabStackParkedWindowIDs.remove(windowID) != nil)
            || (retainedParkedTabWindowIDs.remove(windowID) != nil)
        tabStackParkedOriginalFramesByWindowID.removeValue(forKey: windowID)
        tabStackCoveredBehindWindowIDs.remove(windowID)
        if wasParked {
            try? stashJournal.removeRestoredParkedTabWindows([windowID])
        }
        tabStackPendingUnminimizeWindowIDs.remove(windowID)
        tabStackInFlightMinimizeWindowIDs.remove(windowID)
        lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: windowID)
        lastTabStackUnminimizeUptimeByWindowID.removeValue(forKey: windowID)
        pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: false)
    }

    func unminimizeTabStackWindowSynchronouslyIfNeeded(
        _ windowID: WindowID,
        pid: pid_t,
        timeout: DispatchTimeInterval = .milliseconds(450)
    ) -> Bool {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        guard axClient.isProcessTrusted() else { return false }
        let semaphore = DispatchSemaphore(value: 0)
        let registry = axThreadRegistry
        let client = axClient
        let succeededBox = OSAllocatedUnfairLock(initialState: false)
        Task.detached(priority: .userInitiated) {
            do {
                try await registry.schedule(for: pid) {
                    try client.setMinimized(false, pid: pid, windowID: windowID)
                }
                succeededBox.withLock { $0 = true }
            } catch {
                succeededBox.withLock { $0 = false }
            }
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + timeout)
        return waitResult == .success && succeededBox.withLock { $0 }
    }

    /// Unminimizes multiple TabStack windows in parallel grouped by PID under a single
    /// bounded wall-clock deadline (`totalTimeout`), returning only windows that actually succeeded.
    func unminimizeTabStackWindowsBatchSynchronously(
        _ items: [(windowID: WindowID, pid: pid_t)],
        totalTimeout: DispatchTimeInterval = .milliseconds(600)
    ) -> Set<WindowID> {
        guard !items.isEmpty, axClient.isProcessTrusted() else { return [] }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let validItems = items.filter { $0.pid > 0 && $0.pid != selfPID }
        guard !validItems.isEmpty else { return [] }

        let registry = axThreadRegistry
        let client = axClient
        let succeededLock = OSAllocatedUnfairLock(initialState: Set<WindowID>())
        let grouped = Dictionary(grouping: validItems, by: \.pid)
        let group = DispatchGroup()

        for (pid, pidItems) in grouped {
            group.enter()
            Task.detached(priority: .userInitiated) {
                defer { group.leave() }
                for item in pidItems {
                    do {
                        try await registry.schedule(for: pid) {
                            try client.setMinimized(false, pid: pid, windowID: item.windowID)
                        }
                        succeededLock.withLock { _ = $0.insert(item.windowID) }
                    } catch {
                        // Leave out of succeeded set so tracking is preserved for retry/rescue.
                    }
                }
            }
        }

        _ = group.wait(timeout: .now() + totalTimeout)
        return succeededLock.withLock { $0 }
    }
    var appTerminationCancellable: AnyCancellable?
    var permissionHooksInstalled = false
    let resources = AppContainerResources()
    let weakBox = WeakAppContainerBox()

    public var revealDiagnosticLogHandler: @MainActor (URL) -> Void = { url in
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public var relaunchHandler: @MainActor (URL) -> Void = { bundleOrExecutableURL in
        let process = Process()
        if bundleOrExecutableURL.pathExtension == "app" {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", bundleOrExecutableURL.path]
        } else {
            process.executableURL = bundleOrExecutableURL
            process.arguments = []
        }
        try? process.run()
    }

    public var terminateHandler: @MainActor () -> Void = {
        NSApp?.terminate(nil)
    }

    public var confirmSensitiveURLRoute: (@MainActor (OpenStageRoute) -> Bool)?

    public init(
        paths: AppSupportPaths = .live(),
        durableFile: DurableFile = DurableFile(),
        secretStore: any SecretStoring = KeychainSecretStore(),
        permissionsManager: PermissionsManager? = nil,
        launchAtLoginManager: LaunchAtLoginManager? = nil,
        singleInstanceCoordinator: SingleInstanceCoordinator? = nil,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        urlRouter: URLSchemeRouter = URLSchemeRouter(),
        userDefaults: UserDefaults = .standard,
        runtimeConfiguration: AppRuntimeConfiguration = .live,
        axClient: (any AXClientProviding)? = nil,
        skyLightBridge: (any SkyLightBridging)? = nil,
        displayScreenReader: (any DisplayScreenReading)? = nil,
        displaySerialReader: (any DisplayHardwareSerialReading)? = nil,
        windowThumbnailProvider: (any WindowThumbnailProviding)? = nil,
        browserScripting: BrowserTabScripting? = nil,
        aiTransport: (any AIStagingTransporting)? = nil,
        symbolicHotKeyGuard: (any SymbolicHotKeyGuarding)? = nil,
        carbonHotKeyManager: (any CarbonHotKeyRegistering)? = nil,
        eventTapManager: (any EventTapManaging)? = nil,
        multitouchFrameProvider: (any MultitouchFrameProviding)? = nil,
        multitouchWatcher: (any MultitouchDeviceWatching)? = nil,
        runningAppProvider: (any RunningApplicationProviding)? = nil,
        notificationBadgeProvider: (any AppNotificationBadgeProviding)? = nil,
        desktopExposureMonitor: DesktopExposureMonitor? = nil,
        releaseHTTPFetcher: (any ReleaseHTTPFetching)? = nil,
        releaseBuildStamp: BuildVersionStamp = .current(),
        releaseURLOpener: (@MainActor (URL) -> Bool)? = nil,
        cliSocketURL: URL? = nil,
        eventsSocketURL: URL? = nil
    ) {
        self.paths = paths
        self.durableFile = durableFile
        self.secretStore = secretStore
        self.userDefaults = userDefaults
        self.runtimeConfiguration = runtimeConfiguration
        self.symbolLoader = symbolLoader
        self.urlRouter = urlRouter

        // 1. Persistence Stores
        let useAsyncPersistenceWrites = runtimeConfiguration.orderPanelsOnScreen
        self.preferencesStore = SettingsPreferencesStore(userDefaults: userDefaults)
        self.stageStore = StageStore(
            paths: paths,
            durableFile: durableFile,
            asyncWriteQueueEnabled: useAsyncPersistenceWrites
        )
        self.stashJournal = WindowStashJournal(
            paths: paths,
            durableFile: durableFile,
            asyncWriteQueueEnabled: useAsyncPersistenceWrites
        )
        self.tabbedPresetStore = TabbedLayoutPresetStore(paths: paths, durableFile: durableFile)
        self.snapWheelConfigStore = SnapWheelConfigStore(
            paths: paths,
            durableFile: durableFile,
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset,
            legacyUpgradeTarget: .twoRingPreset
        )
        self.shortcutPresetStore = ShortcutPresetStore(userDefaults: userDefaults)
        self.monitorNicknameStore = MonitorNicknameStore(paths: paths, durableFile: durableFile)
        self.displaySpacingConfig = DisplaySpacingConfiguration(paths: paths, durableFile: durableFile)
        self.savedSetupLibrary = SavedSetupLibrary(paths: paths, durableFile: durableFile)
        self.userActionLibrary = UserActionLibrary(paths: paths, durableFile: durableFile)
        self.aiPromptLibrary = AIPromptLibrary(paths: paths, durableFile: durableFile)
        self.settingsBackupService = SettingsBackupService(durableFile: durableFile)

        // 2. Permissions & App Lifecycle
        let resolvedPermissions = permissionsManager ?? PermissionsManager(
            observeSystemNotifications: runtimeConfiguration.observeSystemNotifications
        )
        self.permissionsManager = resolvedPermissions
        let resolvedLaunchAtLogin = launchAtLoginManager ?? LaunchAtLoginManager()
        self.launchAtLoginManager = resolvedLaunchAtLogin
        let resolvedCLISocketURL = UnixSocketSingleInstanceTransport.resolvedSocketURL(
            preferred: cliSocketURL ?? paths.cliSocketURL
        )
        self.cliSocketURL = resolvedCLISocketURL
        self.cliSocketServer = OpenStageCLISocketServer(socketURL: resolvedCLISocketURL)

        let heartbeat = self.mainThreadHeartbeat
        if let singleInstanceCoordinator {
            self.singleInstanceCoordinator = singleInstanceCoordinator
        } else {
            let lock = DistributedSingleInstanceLock(lockURL: paths.singleInstanceLockURL)
            let resolvedSocketURL = UnixSocketSingleInstanceTransport.resolvedSocketURL(
                preferred: paths.singleInstanceSocketURL
            )
            let transport = UnixSocketSingleInstanceTransport(socketURL: resolvedSocketURL)
            self.singleInstanceCoordinator = SingleInstanceCoordinator(
                lock: lock,
                transport: transport,
                pingHealthCheck: { heartbeat.isResponsive(maxStallSeconds: 1.5) }
            )
        }

        let resolvedAXRegistry = AppAXThreadRegistry(
            observeWorkspaceNotifications: runtimeConfiguration.observeSystemNotifications
        )
        self.axThreadRegistry = resolvedAXRegistry
        let journalRef = self.stashJournal
        let ledgerRef = self.tabStackVisibilityLedger
        let stashedProvider: @Sendable () -> Set<WindowID> = {
            let stashed = journalRef.cachedStashedWindowIDs()
            let tabHidden = ledgerRef.allHiddenWindowIDsSnapshot()
            return tabHidden.isEmpty ? stashed : stashed.union(tabHidden)
        }
        let resolvedAXClient = axClient ?? LiveAXClient(stashedWindowIDsProvider: stashedProvider)
        let managedIDsLock = self.independentManagedWindowIDsLock
        if let liveAX = resolvedAXClient as? LiveAXClient {
            liveAX.setStashedWindowIDsProvider(stashedProvider)
            liveAX.setExcludedManagedWindowIDsProvider { excludingWID in
                var ids = managedIDsLock.withLock { $0 }
                ids.remove(excludingWID)
                return ids
            }
            LiveAXClient.setAPIDisabledObserver { [weakBox] in
                Task { @MainActor in
                    weakBox.container?.permissionsManager.refreshSyncAccessibilityAndScreenRecording()
                }
            }
        }
        self.axClient = resolvedAXClient
        self.nativeWindowTabController = LiveNativeWindowTabController(
            axClient: resolvedAXClient,
            axThreadRegistry: resolvedAXRegistry,
            isLiveRuntime: runtimeConfiguration.orderPanelsOnScreen && NSApp != nil
        )
        let displayBoundsLock = self.connectedDisplayBoundsLock
        let resolvedFrameParker = LiveWindowFrameParker(
            axClient: resolvedAXClient,
            axThreadRegistry: resolvedAXRegistry,
            displaysProvider: {
                let cached = displayBoundsLock.withLock { $0 }
                return cached.isEmpty ? LiveWindowFrameParker.liveDisplayBounds() : cached
            }
        )
        self.liveWindowFrameParker = resolvedFrameParker
        let resolvedVisibilityController = LiveWindowVisibilityController(
            axClient: resolvedAXClient,
            axThreadRegistry: resolvedAXRegistry,
            frameParker: runtimeConfiguration.orderPanelsOnScreen ? resolvedFrameParker : nil,
            originalFrameProvider: { [weakBox] windowID in
                guard let container = weakBox.container else { return nil }
                if let parkedOrig = container.tabStackParkedOriginalFramesByWindowID[windowID] {
                    return parkedOrig
                }
                if let preferred = container.stageManager.stageContaining(windowID: windowID) {
                    if container.windowAccessibility.usesLiveAXClient {
                        if let fallback = container.attachedSubwindowFallbackByWindowID[windowID],
                           fallback.stageID == preferred.id {
                            return PersistedRect(fallback.fallbackFrame)
                        }
                        if let managed = container.managedPaneTargetsByWindowID[windowID],
                           managed.stageID == preferred.id,
                           managed.effectiveMode != .native {
                            return PersistedRect(managed.targetPaneFrame)
                        }
                    }
                    if let rect = preferred.windowRecords[windowID]?.lastKnownFrame {
                        return rect
                    }
                }
                for stage in container.stageManager.stages {
                    if let rect = stage.windowRecords[windowID]?.lastKnownFrame {
                        return rect
                    }
                }
                if container.windowAccessibility.usesLiveAXClient {
                    if let fallback = container.attachedSubwindowFallbackByWindowID[windowID] {
                        return PersistedRect(fallback.fallbackFrame)
                    }
                    if let managed = container.managedPaneTargetsByWindowID[windowID],
                       managed.effectiveMode != .native {
                        return PersistedRect(managed.targetPaneFrame)
                    }
                }
                return nil
            }
        )
        self.liveWindowVisibilityController = resolvedVisibilityController

        // 3. System Layer
        let resolvedSkyLight = skyLightBridge ?? SkyLightBridge()
        self.skyLightBridge = resolvedSkyLight
        let resolvedSpaceBridge = WindowSpaceBridge(bridge: resolvedSkyLight)
        self.windowSpaceBridge = resolvedSpaceBridge
        let resolvedWatchdog = WindowStashWatchdog()
        self.windowStashWatchdog = resolvedWatchdog
        let resolvedSpaceStash = WindowSpaceStash(
            spaceBridge: resolvedSpaceBridge,
            journal: stashJournal,
            watchdog: resolvedWatchdog,
            miniaturizer: runtimeConfiguration.orderPanelsOnScreen ? resolvedVisibilityController : nil,
            frameParker: runtimeConfiguration.orderPanelsOnScreen ? resolvedFrameParker : nil
        )
        self.windowSpaceStash = resolvedSpaceStash

        let spaceObserver: any NativeSpaceObserving = WorkspaceNativeSpaceObserver()
        let resolvedNativeSpace = NativeSpaceCoordinator(
            spaceBridge: resolvedSpaceBridge,
            quantizationPolicy: TerminalGridQuantizationPolicy(),
            observer: spaceObserver
        )
        self.nativeSpaceCoordinator = resolvedNativeSpace

        let resolvedMonitorManager = MonitorManager(
            screenReader: displayScreenReader ?? LiveDisplayScreenReader(),
            serialReader: displaySerialReader ?? LiveDisplayHardwareSerialReader(),
            nicknameStore: monitorNicknameStore,
            spacingConfig: displaySpacingConfig,
            observeSystemEvents: runtimeConfiguration.observeSystemNotifications
        )
        self.monitorManager = resolvedMonitorManager
        displayBoundsLock.withLock { $0 = resolvedMonitorManager.connectedMonitors().map(\.frame) }

        let resolvedThumbnailProvider = windowThumbnailProvider ?? WindowThumbnailProvider(
            permissionCheck: { [checker = resolvedPermissions.checker] in
                checker.checkScreenRecording()
            }
        )
        self.windowThumbnailProvider = resolvedThumbnailProvider

        let resolvedCompositorFreezer = WindowSpaceBridgeCompositorFreezer(
            spaceBridge: resolvedSpaceBridge,
            maxFreezeDuration: 0.28
        )
        self.compositorFreezer = resolvedCompositorFreezer
        let resolvedEnhancedUI = EnhancedUITransactionCoordinator(
            axClient: resolvedAXClient,
            scheduler: resolvedAXRegistry,
            compositorFreezer: resolvedCompositorFreezer
        )
        self.enhancedUICoordinator = resolvedEnhancedUI
        resolvedFrameParker.setEnhancedUICoordinator(resolvedEnhancedUI)
        let sharedAXReadBudget = AXReadBudget()
        let resolvedWindowAccessibility = WindowAccessibility(
            axClient: resolvedAXClient,
            scheduler: resolvedAXRegistry,
            enhancedUICoordinator: resolvedEnhancedUI,
            readBudget: sharedAXReadBudget
        )
        self.windowAccessibility = resolvedWindowAccessibility
        let resolvedObserverAuthority = AXObserverLifecycleAuthority(
            axClient: resolvedAXClient,
            scheduler: resolvedAXRegistry
        )
        self.axObserverAuthority = resolvedObserverAuthority

        self.notificationBadgeMonitor = AppNotificationBadgeMonitor(
            provider: notificationBadgeProvider ?? LiveDockNotificationBadgeProvider()
        )

        let resolvedExposureMonitor: DesktopExposureMonitor
        if let desktopExposureMonitor {
            resolvedExposureMonitor = desktopExposureMonitor
        } else if runtimeConfiguration.enableLiveInputHooks
                    || runtimeConfiguration.orderPanelsOnScreen
                    || runtimeConfiguration.observeSystemNotifications {
            resolvedExposureMonitor = DesktopExposureMonitor()
        } else {
            resolvedExposureMonitor = DesktopExposureMonitor(sampler: QuiescentDesktopExposureSampler())
        }
        self.desktopExposureMonitor = resolvedExposureMonitor

        let resolvedMultitouchProvider = multitouchFrameProvider ?? LiveMultitouchSupportBridge()
        self.multitouchFrameProvider = resolvedMultitouchProvider
        let resolvedMultitouchWatcher = multitouchWatcher ?? MultitouchDeviceWatcher(frameProvider: resolvedMultitouchProvider)
        self.multitouchWatcher = resolvedMultitouchWatcher

        let resolvedCarbon = carbonHotKeyManager ?? CarbonHotKeyManager()
        self.carbonHotKeyManager = resolvedCarbon
        let rawEventTap = eventTapManager ?? EventTapThread()
        if let liveTap = rawEventTap as? EventTapThread {
            liveTap.setLivenessCheck { heartbeat.isResponsive(maxStallSeconds: 1.5) }
        }
        let resolvedGuard = symbolicHotKeyGuard ?? SymbolicHotKeyGuard(
            observeAppTermination: runtimeConfiguration.observeSystemNotifications,
            persistenceURL: paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false),
            guaranteedEnabledOnRestoreIDs: runtimeConfiguration.enableLiveInputHooks
                ? SymbolicHotKeyGuard.systemSwitcherHotKeyIDs
                : []
        )
        self.symbolicHotKeyGuard = resolvedGuard
        let resolvedMagicKey = MagicKeyManager(configuration: preferencesStore.magicKeyConfiguration)
        self.magicKeyManager = resolvedMagicKey

        let liveFrontOrderProvider: (@Sendable () -> [WindowID])?
        let liveOnScreenCandidatesProvider: (@Sendable () -> [(windowID: WindowID, pid: pid_t, frame: CGRect)])?
        let liveWindowFrameProvider: (@Sendable (UInt32) -> CGRect?)?
        if runtimeConfiguration.orderPanelsOnScreen {
            liveFrontOrderProvider = { @Sendable in AppContainer.captureOnScreenFrontToBackWindowIDs() }
            liveOnScreenCandidatesProvider = { @Sendable in AppContainer.captureOnScreenFrontToBackCandidates() }
            liveWindowFrameProvider = { @Sendable wid in AppContainer.captureLiveWindowFrame(windowID: wid) }
            self.windowServerSubwindowsProvider = { @Sendable in AppContainer.captureOnScreenLayerZeroSubwindows() }
            self.isSubwindowAliveInWindowServer = { @Sendable wid, pid in
                AppContainer.checkWindowExistsInWindowServer(windowID: wid, ownerPID: pid)
            }
            self.targetedSplitterDragHandler = { @Sendable pid, wid, frame, fromX, toX in
                await AppContainer.postTargetedHorizontalSplitterDrag(
                    pid: pid,
                    windowID: wid,
                    windowCGFrame: frame,
                    fromLeadingX: fromX,
                    toLeadingX: toX
                )
            }
        } else {
            liveFrontOrderProvider = nil
            liveOnScreenCandidatesProvider = nil
            liveWindowFrameProvider = nil
        }
        let hitTester = TrackedWindowHitTester(
            liveFrontToBackWindowIDsProvider: liveFrontOrderProvider,
            liveOnScreenCandidatesProvider: liveOnScreenCandidatesProvider
        )
        self.windowHitTester = hitTester
        let detector = TitleBarDragDetector(
            hitTester: hitTester,
            liveWindowFrameProvider: liveWindowFrameProvider
        )
        self.dragDetector = detector
        let dragCoord = DragInteractionCoordinator(detector: detector, desktopExposure: resolvedExposureMonitor)
        self.dragCoordinator = dragCoord

        let chromeTracker = SystemChromeClickTracker()
        chromeTracker.updateMonitors(resolvedMonitorManager.connectedMonitors())
        self.systemChromeClickTracker = chromeTracker

        let wrappedEventTap = DragForwardingEventTapManager(
            wrapped: rawEventTap,
            dragCoordinator: dragCoord,
            systemChromeClickTracker: chromeTracker
        )
        self.eventTapManager = wrappedEventTap

        let box = self.weakBox
        let dispatcher = ClosureActionDispatcher { action in
            Task { @MainActor in
                await box.container?.dispatchShortcutAction(action)
            }
        }
        self.actionDispatcher = dispatcher

        let activePreset = shortcutPresetStore.loadActivePreset()
        self.hotkeyRouter = HotkeyRouter(
            preset: activePreset,
            carbonManager: resolvedCarbon,
            eventTapManager: wrappedEventTap,
            symbolicHotKeyGuard: resolvedGuard,
            magicKeyManager: resolvedMagicKey,
            actionDispatcher: dispatcher
        )
        let resolvedRawTrackpad = RawTrackpadGestureMonitor(
            frameProvider: resolvedMultitouchProvider,
            actionDispatcher: dispatcher,
            bindings: activePreset.gestureBindings
        )
        self.rawTrackpadGestureMonitor = resolvedRawTrackpad
        self.systemTrackpadGestureMonitor = SystemTrackpadGestureMonitor(
            actionDispatcher: dispatcher,
            bindings: activePreset.gestureBindings
        )
        wrappedEventTap.setTrackpadMonitor(resolvedRawTrackpad)

        // 4. Layout Layer
        let resolvedSnapEngine = SnapEngine()
        self.snapEngine = resolvedSnapEngine
        self.nativeTabGroupController = NativeTabGroupController()
        let resolvedTileEngine = TileEngine(
            defaultResizeDelta: CGFloat(preferencesStore.tilingResizeDelta),
            minLeafSize: CGFloat(preferencesStore.tilingMinLeafSize),
            defaultDividerHitThickness: CGFloat(preferencesStore.tilingDividerThickness)
        )
        self.tileEngine = resolvedTileEngine
        let resolvedAutoBSP = AutoBSPPlanner(
            engine: resolvedTileEngine,
            preferFocusedLeaf: preferencesStore.tilingPreferFocusedLeaf
        )
        self.autoBSPPlanner = resolvedAutoBSP
        let resolvedBentoSolver = BentoLayoutSolver(
            defaultTabBarHeight: CGFloat(preferencesStore.bentoTabBarHeight)
        )
        self.bentoSolver = resolvedBentoSolver
        let resolvedUndoStack = LayoutUndoStack(maxDepth: 30)
        self.layoutUndoStack = resolvedUndoStack

        let mailbox = AnimationWriteMailbox()
        self.animationMailbox = mailbox
        self.tileAnimator = TileAnimator(
            configuration: preferencesStore.currentSpringConfiguration,
            mailbox: mailbox,
            nativeSpaceCoordinator: resolvedNativeSpace,
            exposureProvider: resolvedExposureMonitor,
            enableDisplayLink: runtimeConfiguration.enableDisplayLink
        )
        let resolvedAnimationWriter = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: resolvedWindowAccessibility,
            nativeSpaceCoordinator: resolvedNativeSpace,
            exposureProvider: resolvedExposureMonitor
        )
        self.animationWindowWriter = resolvedAnimationWriter
        self.tileAnimator.setOnAnimationSessionEnded { [weak resolvedAnimationWriter] in
            guard let resolvedAnimationWriter else { return }
            Task {
                await resolvedAnimationWriter.releaseSessionLeases()
            }
        }

        // 5. Core Layer
        let behaviorRules = WindowBehaviorRules(
            displayModeOverrides: preferencesStore.displayModeOverrides,
            defaultMode: preferencesStore.defaultWindowMode
        )
        self.windowBehaviorRules = behaviorRules
        let routingStore = AppRoutingRuleStore(
            paths: paths,
            durableFile: durableFile,
            behaviorRules: behaviorRules
        )
        self.appRoutingRuleStore = routingStore
        let resolvedPopupApps = PopupApps(ruleStore: routingStore)
        let resolvedStageExcluded = StageExcludedApps(ruleStore: routingStore)
        let resolvedTileIgnored = TileIgnoredApps(ruleStore: routingStore)
        self.popupApps = resolvedPopupApps
        self.stageExcludedApps = resolvedStageExcluded
        self.tileIgnoredApps = resolvedTileIgnored

        let stagePolicy = RuleBackedStageWindowPolicy(
            ruleStore: routingStore,
            popupApps: resolvedPopupApps,
            stageExcludedApps: resolvedStageExcluded,
            sharedBundleIDs: preferencesStore.sharedStageBundleIDs
        )
        self.stageWindowPolicy = stagePolicy

        let resolvedAppProvider = runningAppProvider ?? LiveRunningApplicationProvider()
        self.runningAppProvider = resolvedAppProvider
        let inventoryCoord = WindowInventoryCoordinator(
            axClient: resolvedAXClient,
            scheduler: resolvedAXRegistry,
            readBudget: sharedAXReadBudget,
            topologyProvider: resolvedMonitorManager,
            appProvider: resolvedAppProvider,
            closeVerifier: LiveWindowCloseVerifier(stashedWindowIDsProvider: stashedProvider)
        )
        self.windowInventoryCoordinator = inventoryCoord
        let tracker = WindowTracker(
            coordinator: inventoryCoord,
            observerAuthority: resolvedObserverAuthority,
            topologyProvider: resolvedMonitorManager,
            appProvider: resolvedAppProvider,
            permissionsManager: resolvedPermissions,
            observeWorkspaceNotifications: runtimeConfiguration.observeSystemNotifications
        )
        self.windowTracker = tracker

        let resolvedStageManager = StageManager(
            stageStore: stageStore,
            windowStash: resolvedSpaceStash,
            spaceBridge: resolvedSpaceBridge,
            nativeSpaceCoordinator: resolvedNativeSpace,
            desktopExposure: resolvedExposureMonitor,
            topologyProvider: resolvedMonitorManager,
            windowTracker: tracker,
            windowAccessibility: resolvedWindowAccessibility,
            policy: stagePolicy,
            stashJournal: stashJournal
        )
        self.stageManager = resolvedStageManager

        let sleepGate = PreSleepTransitionGate(
            observer: runtimeConfiguration.observeSystemNotifications ? LiveWorkspaceNotificationObserver() : nil
        )
        self.preSleepGate = sleepGate
        let stageSleepGate = PreSleepTransitionGate(
            observer: runtimeConfiguration.observeSystemNotifications ? LiveWorkspaceNotificationObserver() : nil,
            wakeSettleDuration: 0
        )
        self.stageSleepWakeGate = stageSleepGate
        resolvedStageManager.sleepWakeGate = stageSleepGate
        tracker.onProcessTerminated = { [weakBox] pid in
            weakBox.container?.stageManager.purgeTerminatedPID(pid)
        }
        let continuityResolver = ContinuityTopologyResolver()
        self.continuityTopologyResolver = continuityResolver
        let holdingStage = DisplayHoldingStage()
        self.displayHoldingStage = holdingStage
        let knownDisplayStore = KnownDisplayHistoryStore(
            fileURL: paths.knownDisplaysURL,
            durableFile: durableFile
        )
        self.knownDisplayHistoryStore = knownDisplayStore

        self.continuityCoordinator = WorkspaceContinuityCoordinator(
            paths: paths,
            durableFile: durableFile,
            topologyProvider: resolvedMonitorManager,
            windowTracker: tracker,
            stageCoordinator: resolvedStageManager,
            stageStore: stageStore,
            frameApplier: resolvedWindowAccessibility,
            desktopExposure: resolvedExposureMonitor,
            nativeSpaceCoordinator: resolvedNativeSpace,
            eligibility: behaviorRules,
            sleepWakeGate: sleepGate,
            topologyResolver: continuityResolver,
            holdingStage: holdingStage,
            layoutUndoStack: resolvedUndoStack,
            knownDisplayHistoryStore: knownDisplayStore
        )
        self.continuityCoordinator.legacyDisconnectedDisplayProvider = { [weakBox] in
            guard let container = weakBox.container else { return [] }
            let nicknames = container.monitorNicknameStore.allNicknames()
            var seenKeys = Set<String>()
            var results: [(displayKey: String, displayName: String?)] = []
            func appendKey(_ rawKey: String) {
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, seenKeys.insert(key).inserted else { return }
                results.append((displayKey: key, displayName: nicknames[key]))
            }
            for key in container.displaySpacingConfig.allRuleOverrides().keys {
                appendKey(key)
            }
            for key in nicknames.keys {
                appendKey(key)
            }
            for key in container.preferencesStore.displayModeOverrides.keys {
                appendKey(key)
            }
            for key in container.preferencesStore.pinnedDisplayKeys {
                appendKey(key)
            }
            for key in container.preferencesStore.excludedDisplayKeys {
                appendKey(key)
            }
            return results
        }
        self.continuityCoordinator.onForgetDisplayKeys = { [weakBox] keys in
            guard let container = weakBox.container else { return }
            var excluded = container.preferencesStore.excludedDisplayKeys
            var pinned = container.preferencesStore.pinnedDisplayKeys
            var modeOverrides = container.preferencesStore.displayModeOverrides
            var excludedOrPinnedChanged = false
            var modeOverridesChanged = false
            for key in keys {
                try? container.displaySpacingConfig.setRule(nil, forStableKey: key)
                try? container.monitorNicknameStore.setNickname(nil, forStableKey: key)
                if excluded.remove(key) != nil { excludedOrPinnedChanged = true }
                if pinned.remove(key) != nil { excludedOrPinnedChanged = true }
                if modeOverrides.removeValue(forKey: key) != nil { modeOverridesChanged = true }
                container.windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: key)
            }
            if excludedOrPinnedChanged {
                container.preferencesStore.excludedDisplayKeys = excluded
                container.preferencesStore.pinnedDisplayKeys = pinned
                container.monitorManager.setExcludedAndPinnedKeys(excluded: excluded, pinned: pinned)
            }
            if modeOverridesChanged {
                container.preferencesStore.displayModeOverrides = modeOverrides
            }
            container.nativeSpaceCoordinator.pruneDisplays(keys: Set(keys))
        }
        self.continuityCoordinator.onDisplayReconfiguredRetile = { [weakBox] displayKey in
            guard let container = weakBox.container else { return }
            guard container.monitorManager.connectedMonitors().contains(where: { $0.stableKey == displayKey }),
                  let stageID = container.stageManager.activeStageID(forDisplayKey: displayKey) ?? container.stageManager.activeStageID,
                  let stage = container.stageManager.stage(for: stageID),
                  stage.mode != .native else {
                return
            }
            await container.retileActiveStage(recordUndo: false)
        }

        let resolvedBrowserScripting = browserScripting ?? BrowserTabScripting()
        self.browserTabScripting = resolvedBrowserScripting
        self.workspaceRestoreEngine = WorkspaceRestoreEngine(
            stageCoordinator: resolvedStageManager,
            topologyProvider: resolvedMonitorManager,
            windowTracker: tracker,
            windowAccessibility: resolvedWindowAccessibility,
            desktopExposure: resolvedExposureMonitor,
            nativeSpaceCoordinator: resolvedNativeSpace,
            eligibility: behaviorRules,
            sleepWakeGate: sleepGate,
            displayHolder: holdingStage,
            browserScripting: resolvedBrowserScripting,
            topologyResolver: continuityResolver,
            configuration: preferencesStore.currentWorkspaceRestoreConfiguration
        )

        self.userActionRunner = UserActionRunner(
            library: userActionLibrary,
            actionDispatcher: dispatcher
        )
        let resolvedBYOTransport = (aiTransport as? BYOAIStagingTransport)
            ?? BYOAIStagingTransport(secretStore: secretStore)
        self.byoAITransport = resolvedBYOTransport
        self.aiStagingManager = AIStagingManager(
            stageManager: resolvedStageManager,
            windowTracker: tracker,
            topologyProvider: resolvedMonitorManager,
            presetStore: tabbedPresetStore,
            behaviorRules: behaviorRules,
            snapEngine: resolvedSnapEngine,
            tileEngine: resolvedTileEngine,
            autoBSPPlanner: resolvedAutoBSP,
            bentoSolver: resolvedBentoSolver,
            promptLibrary: aiPromptLibrary,
            transport: aiTransport ?? resolvedBYOTransport,
            privacyOptions: preferencesStore.aiPrivacyOptions
        )

        // 6. UI Overlays & Product Controllers
        let orderPanels = runtimeConfiguration.orderPanelsOnScreen
        let forceFallback = runtimeConfiguration.forceVisualEffectFallback

        let resolvedSnapOverlay = SnapOverlayController(
            snapEngine: resolvedSnapEngine,
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.snapOverlayController = resolvedSnapOverlay
        self.bspInsertionOverlayController = BSPInsertionOverlayController(
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.bspResizeGhostOverlayController = BSPResizeGhostOverlayController(
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.transitionGhostOverlay = LayoutTransitionGhostOverlayController(
            orderPanelsOnScreen: runtimeConfiguration.orderPanelsOnScreen
        )
        self.stageTransitionCurtainController = StageTransitionCurtainController(
            orderPanelsOnScreen: runtimeConfiguration.orderPanelsOnScreen
        )
        self.bspResizeOverlayController = BSPResizeOverlayController(
            minHandleThickness: min(max(4, CGFloat(preferencesStore.tilingDividerThickness)), 24),
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.presetPaneTabOverlayController = PresetPaneTabOverlayController(
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.tabStackDropOverlayController = TabStackDropOverlayController(
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.displayIdentifyOverlayController = DisplayIdentifyOverlayController(
            topologyProvider: resolvedMonitorManager,
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )

        let barThumbnailProvider: any StagesBarThumbnailProviding = PlaceholderStagesBarThumbnailProvider()
        self.tileToastController = TileToastController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.windowHighlightOverlayController = WindowHighlightOverlayController(
            orderPanelsOnScreen: orderPanels
        )
        self.menuBarHoverTooltipPresenter = MenuBarHoverTooltipPresenter(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.nativeTabGroupStripOverlayController = NativeTabGroupStripOverlayController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.accessibilityPermissionFlowController = AccessibilityPermissionFlowController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.stagesBarController = StagesBarController(
            stageManager: resolvedStageManager,
            windowTracker: tracker,
            topologyProvider: resolvedMonitorManager,
            desktopExposure: resolvedExposureMonitor,
            thumbnailProvider: barThumbnailProvider,
            windowAccessibility: resolvedWindowAccessibility,
            configuration: preferencesStore.stagesBarConfiguration,
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )

        let routerForSwitcher = self.hotkeyRouter
        let switcherPermissionChecker = resolvedPermissions.checker
        self.tabStackOverviewController = TabStackOverviewController(
            thumbnailProvider: resolvedThumbnailProvider,
            permissionCheck: { switcherPermissionChecker.checkScreenRecording() },
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        let cachedInstalledAppProvider = CachedInstalledApplicationProvider()
        self.cachedInstalledAppProvider = cachedInstalledAppProvider
        self.switcherController = SwitcherController(
            stageManager: resolvedStageManager,
            windowTracker: tracker,
            windowAccessibility: resolvedWindowAccessibility,
            thumbnailProvider: resolvedThumbnailProvider,
            topologyProvider: resolvedMonitorManager,
            desktopExposure: resolvedExposureMonitor,
            inputMonitor: LiveSwitcherInputMonitor(
                enabled: orderPanels,
                isEventTapActive: { routerForSwitcher.isEventTapRunning }
            ),
            permissionCheck: { switcherPermissionChecker.checkScreenRecording() },
            gridColumns: preferencesStore.switcherGridColumns,
            enableLiveThumbnails: preferencesStore.switcherEnableLiveThumbnails,
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels,
            installedAppProvider: cachedInstalledAppProvider,
            onLaunchInstalledApp: { [weakBox] appItem, targetStageID in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    if let targetStageID {
                        container.stageManager.suppressAppRouting(
                            forBundleIdentifier: appItem.bundleIdentifier,
                            targetStageID: targetStageID,
                            duration: 12.0
                        )
                        if !container.stageManager.isStageVisibleOnAnyDisplay(targetStageID) {
                            let nonPinnedMonitors = container.activeNonMirroredMonitors().filter { !$0.isPinned }
                            let activeStageSet = Set(nonPinnedMonitors.compactMap { container.stageManager.activeStageID(forDisplayKey: $0.stableKey) })
                            let scope: StageSwitchScope
                            if nonPinnedMonitors.count > 1,
                               activeStageSet.count > 1,
                               let targetPrimary = container.stageManager.stage(for: targetStageID)?.primaryDisplayKey,
                               nonPinnedMonitors.contains(where: { $0.stableKey == targetPrimary }) {
                                scope = .display(targetPrimary)
                            } else {
                                scope = .global
                            }
                            _ = try? await container.stageManager.switchToStage(targetStageID, scope: scope, reason: .userAction)
                        }
                    }
                    guard container.runtimeConfiguration.orderPanelsOnScreen else { return true }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    do {
                        _ = try await NSWorkspace.shared.openApplication(at: appItem.bundleURL, configuration: config)
                        return true
                    } catch {
                        OpenStageLog.ui.warning("Switcher failed to launch \(appItem.bundleIdentifier): \(error.localizedDescription)")
                        return false
                    }
                }.value
            }
        )
        self.switcherController.preferActiveAppDefaultScope = (preferencesStore.switcherDefaultScope == .activeApp)
        self.switcherController.stageScopedAppWindows = preferencesStore.stageScopedCmdBacktick
        self.switcherController.keepOpenAfterRelease = preferencesStore.switcherKeepOpenAfterRelease
        self.switcherController.setLayoutMode(preferencesStore.switcherLayoutMode)
        self.switcherController.setGroupingMode(preferencesStore.switcherGroupingMode)
        self.switcherController.setSortOrder(preferencesStore.switcherSortOrder)
        self.switcherController.setIncludeMinimizedWindows(preferencesStore.switcherIncludeMinimized)
        self.switcherController.setCurrentDisplayOnly(preferencesStore.switcherCurrentDisplayOnly)
        self.switcherController.setVisibleSpacesOnly(preferencesStore.switcherVisibleSpacesOnly)
        self.switcherController.setBackgroundTint(preferencesStore.switcherBackgroundTint)
        self.switcherController.onBringWindowToActiveStage = { [weakBox] windowID, targetStageID in
            await weakBox.container?.moveSingleWindow(windowID, toStageID: targetStageID)
        }
        self.switcherController.triggerHoldModifiersProvider = { [weak routerForSwitcher] action in
            routerForSwitcher?.holdModifiers(for: action) ?? [.command]
        }
        self.switcherController.triggerKeyComboProvider = { [weakBox] action in
            weakBox.container?.shortcutPresetStore.loadActivePreset().binding(for: action)?.combo
        }
        self.switcherController.visibleSpaceWindowIDsProvider = { [weak resolvedSpaceBridge] candidateIDs in
            resolvedSpaceBridge?.visibleSpaceWindowIDs(from: candidateIDs)
        }
        self.switcherController.windowCloseVerifier = { [weakBox] windowID in
            guard let container = weakBox.container else { return false }
            guard let pid = container.windowTracker.window(for: windowID)?.pid
                ?? container.stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]?.pid else {
                return false
            }
            let windows = (try? await container.windowAccessibility.enumerateWindows(pid: pid)) ?? []
            return windows.contains(where: { $0.windowID == windowID })
        }

        let executor = LiveSnapWheelActionExecutor(
            snapEngine: resolvedSnapEngine,
            windowAccessibility: resolvedWindowAccessibility,
            actionDispatcher: dispatcher,
            presetStore: tabbedPresetStore,
            onApplyBentoPreset: { [weakBox] presetID, monitor in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    let targetStage = monitor.flatMap { container.stageManager.activeStage(forDisplayKey: $0.stableKey) }
                        ?? container.focusedTargetStage()
                        ?? container.stageManager.activeStage
                    guard let preset = container.tabbedPresetStore.preset(id: presetID),
                          targetStage != nil else {
                        return false
                    }
                    await container.handlePresetSelectPreset(presetID, onMonitor: monitor)
                    let toastFrame = monitor?.appKitFrame
                        ?? container.monitorManager.connectedMonitors().first(where: \.isMain)?.appKitFrame
                    container.tileToastController.show(
                        title: L10n.localizedPresetName(
                            id: preset.id,
                            fallbackName: preset.name,
                            language: container.preferencesStore.languageOverride
                        ),
                        symbolName: "rectangle.grid.2x2",
                        onScreen: toastFrame
                    )
                    return true
                }.value
            },
            onSnapZone: { [weakBox] zone, targetWindowID, monitor in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    return await container.handleVirtualAppSnapZone(
                        zone,
                        targetWindowID: targetWindowID,
                        monitor: monitor
                    )
                }.value
            },
            onMoveWindowToStage: { [weakBox] stageID, capturedWindowID in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    guard let wid = capturedWindowID ?? container.activeFocusedWindowID() else {
                        return false
                    }
                    let sourceDisplayKey = container.activeMonitor(for: wid)?.stableKey
                    await container.moveSingleWindow(wid, toStageID: stageID)
                    if container.preferencesStore.stageSwitchOnSend,
                       !container.stageManager.isStageVisibleOnAnyDisplay(stageID) {
                        let scope = container.resolvedSendSwitchScope(
                            forWindowID: wid,
                            targetStageID: stageID,
                            sourceDisplayKey: sourceDisplayKey
                        )
                        _ = try? await container.stageManager.switchToStage(stageID, scope: scope, reason: .userAction)
                    }
                    return true
                }.value
            },
            onSwitchStage: { [weakBox] stageID in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    _ = try? await container.stageManager.switchToStage(stageID, reason: .shortcut)
                    return true
                }.value
            },
            onRunUserAction: { [weakBox] actionID in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    do {
                        _ = try await container.userActionRunner.run(id: actionID)
                        return true
                    } catch {
                        OpenStageLog.actions.warning("SnapWheel UserAction \(actionID.uuidString) failed: \(error.localizedDescription)")
                        return false
                    }
                }.value
            },
            onMoveWindowInTabStack: { [weakBox] direction, capturedWindowID, monitor in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    let targetWID = capturedWindowID ?? container.activeFocusedWindowID()
                    guard let wid = targetWID else { return false }
                    let resolvedMon = monitor ?? container.activeMonitor(for: wid)
                    guard let resolvedMon else { return false }
                    return await container.moveWindowInTabStack(wid, direction: direction, on: resolvedMon)
                }.value
            },
            onTogglePaneZoom: { [weakBox] capturedWindowID, monitor in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    let targetWID = capturedWindowID ?? container.activeFocusedWindowID()
                    let resolvedMon = monitor ?? targetWID.flatMap { container.activeMonitor(for: $0) }
                        ?? container.activeMonitor(for: nil)
                    guard let resolvedMon else { return false }
                    return await container.togglePaneZoomForSnapWheel(windowID: targetWID, on: resolvedMon)
                }.value
            },
            onToggleNativeFullscreen: { [weakBox] capturedWindowID, _ in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    return await container.toggleWindowNativeFullscreen(capturedWindowID)
                }.value
            },
            onMoveWindowToDisplay: { [weakBox] displayKey, capturedWindowID in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    guard let wid = capturedWindowID ?? container.activeFocusedWindowID() else {
                        return false
                    }
                    return await container.moveWindow(wid, toDisplayKey: displayKey)
                }.value
            },
            onOpenWindowBehavior: { [weakBox] capturedWindowID, monitor in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    guard let wid = capturedWindowID ?? container.activeFocusedWindowID() else { return false }
                    container.presentWindowBehaviorPopover(for: wid, anchorPoint: nil, monitor: monitor)
                    return container.windowBehaviorPopoverController.isShowing
                }.value
            },
            onOpenWindowStagesPicker: { [weakBox] capturedWindowID, _ in
                await Task { @MainActor in
                    guard let container = weakBox.container else { return false }
                    guard let wid = capturedWindowID ?? container.activeFocusedWindowID() else { return false }
                    return container.presentWindowStagesPicker(for: wid, anchorAppKitPoint: nil)
                }.value
            }
        )
        self.snapWheelActionExecutor = executor
        self.snapWheelController = SnapWheelController(
            configStore: snapWheelConfigStore,
            snapEngine: resolvedSnapEngine,
            snapOverlayController: resolvedSnapOverlay,
            topologyProvider: resolvedMonitorManager,
            desktopExposure: resolvedExposureMonitor,
            symbolLoader: symbolLoader,
            actionExecutor: executor,
            windowTracker: tracker,
            isEventTapActive: { routerForSwitcher.isEventTapRunning },
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.snapWheelController.spacingOverrideProvider = { [weakBox] monitor in
            weakBox.container?.effectiveSnapSpacingOverride(for: monitor)
        }
        self.snapWheelController.fallbackTargetWindowIDProvider = { [weakBox] in
            weakBox.container?.activeFocusedWindowID()
        }
        self.snapWheelController.targetWindowInfoProvider = { [weakBox] windowID in
            guard let container = weakBox.container else { return nil }
            let resolvedID = windowID ?? container.activeFocusedWindowID()
            guard let wid = resolvedID else { return nil }
            let tracked = container.windowTracker.window(for: wid)
            let ownerStage = container.stageManager.stageContaining(windowID: wid)
                ?? container.focusedTargetStage()
            let fallbackRecord = ownerStage?.windowRecords[wid]
            let appName = tracked?.appName ?? fallbackRecord?.appName ?? ""
            let windowTitle = tracked?.title ?? fallbackRecord?.title ?? ""
            let bundleID = tracked?.bundleIdentifier ?? fallbackRecord?.bundleIdentifier
            return SnapDeckTargetWindowInfo(
                windowID: wid,
                appName: appName,
                windowTitle: windowTitle,
                bundleIdentifier: bundleID,
                stageName: ownerStage?.name
            )
        }
        self.snapWheelEditorPresenter = SnapWheelLayoutEditorPresenter(
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.aiStagingPanelController = AIStagingPanelController(
            manager: aiStagingManager,
            topologyProvider: resolvedMonitorManager,
            byoTransport: resolvedBYOTransport,
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.windowBehaviorPopoverController = WindowBehaviorPopoverController(
            topologyProvider: resolvedMonitorManager,
            forceVisualEffectFallback: forceFallback,
            orderPanelsOnScreen: orderPanels
        )
        self.windowStagesPickerController = WindowStagesPickerController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.workspaceRestoreHUDController = WorkspaceRestoreHUDController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.disconnectedDisplayReminderController = DisconnectedDisplayReminderController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.updateReminderController = UpdateReminderController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        let resolvedURLOpener: @MainActor (URL) -> Bool = releaseURLOpener ?? { url in
            guard let validated = ReleaseURLValidator.validatedReleaseURL(url) else { return false }
            guard orderPanels else { return true }
            return NSWorkspace.shared.open(validated)
        }
        self.releaseUpdateCoordinator = ReleaseUpdateCoordinator(
            preferences: preferencesStore,
            buildStamp: releaseBuildStamp,
            fetcher: releaseHTTPFetcher ?? URLSessionReleaseFetcher(),
            urlOpener: resolvedURLOpener
        )
        let drStore = DailyRhythmStore(paths: paths)
        self.dailyRhythmStore = drStore
        let drDDC: any DisplayHardwareControlling = orderPanels
            ? LiveDisplayDDCBridge()
            : NoOpDisplayBrightnessController()
        let drShortcuts: any SystemShortcutRunning = orderPanels
            ? makeSupervisedShortcutRunner(supervisor: UserActionProcessSupervisor())
            : NoOpSystemShortcutRunner()
        let drRemote: any RemoteEntrypointControlling = orderPanels
            ? LiveRemoteEntrypointController()
            : NoOpRemoteEntrypointController()
        let drAudio: any SleepAudioGuiding = orderPanels
            ? LiveBreathingAudioEngine()
            : NoOpSleepAudioGuide()
        let drSupervisor = UserActionProcessSupervisor()
        let drCommandExecutor: SystemCommandExecutor = { executable, arguments, timeout in
            let req = SupervisedProcessRequest(executablePath: executable, arguments: arguments, timeout: timeout)
            do {
                let res = try await drSupervisor.runCommand(req)
                return (res.exitCode, res.stdout, res.stderr)
            } catch let UserActionProcessError.timedOut(partial) {
                return (partial.exitCode, partial.stdout, partial.stderr)
            } catch {
                return (126, "", error.localizedDescription)
            }
        }
        let drLock: any SystemLockAndWakeControlling = orderPanels
            ? LiveSystemLockAndWakeController(commandExecutor: drCommandExecutor)
            : NoOpSystemLockAndWakeController()
        let drPhoneServer: any PhoneStatusServing = orderPanels
            ? LivePhoneStatusHTTPServer(registrar: LiveDevgateRouteRegistrar(commandExecutor: drCommandExecutor))
            : NoOpPhoneStatusServer()
        self.focusIntelligenceCoordinator = FocusIntelligenceCoordinator(
            paths: paths,
            durableFile: durableFile,
            orderPanelsOnScreen: orderPanels
        )
        let contextTriggerStore = ContextTriggerStore(paths: paths, durableFile: durableFile)
        self.smartContextTriggerCoordinator = SmartContextTriggerCoordinator(
            store: contextTriggerStore,
            topologyProvider: resolvedMonitorManager,
            soundscapeEngine: self.focusIntelligenceCoordinator.soundscapeEngine,
            observeWorkspaceNotifications: runtimeConfiguration.observeSystemNotifications,
            startUltradianTimer: runtimeConfiguration.observeSystemNotifications
        )
        self.extensionsCoordinator = ExtensionsCoordinator(
            paths: paths,
            durableFile: durableFile,
            eventsSocketURL: eventsSocketURL,
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: runtimeConfiguration.forceVisualEffectFallback
        )
        self.dailyRhythmManager = DailyRhythmManager(
            store: drStore,
            stageManager: resolvedStageManager,
            ddcController: drDDC,
            shortcutRunner: drShortcuts,
            remoteController: drRemote,
            audioGuide: drAudio,
            ambientSoundscape: self.focusIntelligenceCoordinator.soundscapeEngine,
            lockController: drLock,
            phoneStatusServer: drPhoneServer
        )
        let remoteStore = RemoteWindowControlStore(paths: paths, durableFile: durableFile)
        let remoteAuth = RemotePairingAuthManager(secretStore: secretStore)
        let remoteCapture: any SingleWindowCaptureProviding = orderPanels
            ? LiveSingleWindowCaptureProvider()
            : NoOpSingleWindowCaptureProvider()
        let remoteServer: any RemoteWindowWebServing = orderPanels
            ? LiveRemoteWindowWebServer(registrar: LiveDevgateRouteRegistrar(commandExecutor: drCommandExecutor))
            : NoOpRemoteWindowWebServer()
        let remoteInputInjector: any RemoteInputInjecting = orderPanels
            ? LiveRemoteInputInjector()
            : NoOpRemoteInputInjector()
        let remoteTracker = tracker
        let remoteStageManager = resolvedStageManager
        let remotePermissions = resolvedPermissions
        let remoteWindowContextCache = OSAllocatedUnfairLock<[UInt32: (context: RemoteTargetWindowContext, fetchedAt: TimeInterval, refreshing: Bool)]>(initialState: [:])
        let remoteLookupQueue = DispatchQueue(label: "com.openstage.remote-window.context-cache", qos: .userInteractive)
        self.singleWindowRemoteManager = SingleWindowRemoteManager(
            store: remoteStore,
            authManager: remoteAuth,
            captureProvider: remoteCapture,
            webServer: remoteServer,
            inputInjector: remoteInputInjector,
            eligibleWindowsProvider: {
                let focusedID = remoteTracker.focusedWindowID
                return remoteTracker.windows.compactMap { win -> EligibleWindowDescriptor? in
                    guard !win.isMinimized, !win.isHiddenByApp,
                          win.frame.width >= 80, win.frame.height >= 60,
                          !WindowBehaviorRules.isExcludedSubrole(win.fingerprint.subrole),
                          !WindowBehaviorRules.isHelperOrBackgroundBundleID(win.bundleIdentifier) else {
                        return nil
                    }
                    let appName = (win.appName?.isEmpty == false ? win.appName! : (win.bundleIdentifier ?? "App"))
                    return EligibleWindowDescriptor(
                        windowID: win.windowID.rawValue,
                        appName: appName,
                        title: win.title,
                        width: Int(win.frame.width.rounded()),
                        height: Int(win.frame.height.rounded()),
                        isFrontmost: focusedID == win.windowID
                    )
                }
            },
            windowStageIDsProvider: { rawID in
                let wid = WindowID(rawID)
                return Set(remoteStageManager.stages.filter { $0.windows.contains(wid) }.map(\.id.rawValue))
            },
            windowBundleIDProvider: { rawID in
                remoteTracker.window(for: WindowID(rawID))?.bundleIdentifier
            },
            windowContextProvider: { rawID in
                let wid = WindowID(rawID)
                let tracked = remoteTracker.window(for: wid)
                let nowUptime = ProcessInfo.processInfo.systemUptime
                if orderPanels {
                    let cached = remoteWindowContextCache.withLock { map -> RemoteTargetWindowContext? in
                        if let entry = map[rawID] {
                            let isStale = (nowUptime - entry.fetchedAt) >= 0.12
                            if isStale && !entry.refreshing {
                                map[rawID] = (entry.context, entry.fetchedAt, true)
                                remoteLookupQueue.async {
                                    let pid = tracked?.pid ?? WindowAccessibility.liveWindowServerPIDLookup(wid) ?? 0
                                    let frame = LiveWindowFrameParker.liveWindowServerFrameLookup(wid) ?? tracked?.frame
                                    remoteWindowContextCache.withLock { inner in
                                        if pid > 0, let frame, frame.width >= 1, frame.height >= 1 {
                                            inner[rawID] = (
                                                RemoteTargetWindowContext(windowID: rawID, pid: pid, frame: frame),
                                                ProcessInfo.processInfo.systemUptime,
                                                false
                                            )
                                        } else {
                                            inner.removeValue(forKey: rawID)
                                        }
                                    }
                                }
                            }
                            return entry.context
                        }
                        if let pid = tracked?.pid, pid > 0, tracked!.frame.width >= 1, tracked!.frame.height >= 1 {
                            let initial = RemoteTargetWindowContext(windowID: rawID, pid: pid, frame: tracked!.frame)
                            map[rawID] = (initial, nowUptime - 0.12, true)
                            remoteLookupQueue.async {
                                let livePID = WindowAccessibility.liveWindowServerPIDLookup(wid) ?? pid
                                let liveFrame = LiveWindowFrameParker.liveWindowServerFrameLookup(wid) ?? tracked!.frame
                                remoteWindowContextCache.withLock { inner in
                                    if livePID > 0, liveFrame.width >= 1, liveFrame.height >= 1 {
                                        inner[rawID] = (
                                            RemoteTargetWindowContext(windowID: rawID, pid: livePID, frame: liveFrame),
                                            ProcessInfo.processInfo.systemUptime,
                                            false
                                        )
                                    } else {
                                        inner.removeValue(forKey: rawID)
                                    }
                                }
                            }
                            return initial
                        }
                        return nil
                    }
                    if let cached { return cached }
                }
                guard let tracked, tracked.pid > 0, tracked.frame.width >= 1, tracked.frame.height >= 1 else {
                    return nil
                }
                return RemoteTargetWindowContext(windowID: rawID, pid: tracked.pid, frame: tracked.frame)
            },
            screenRecordingPermissionProvider: {
                remotePermissions.snapshot.screenRecording == .granted
            },
            accessibilityPermissionProvider: {
                remotePermissions.snapshot.accessibility == .granted
            }
        )
        self.circadianWarmTintOverlayController = CircadianWarmTintOverlayController(
            orderPanelsOnScreen: orderPanels
        )
        self.displayControlHUDController = DisplayControlHUDController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        let displayControlStore = DisplayControlStore(paths: paths, durableFile: durableFile)
        let displayModeController: any DisplayModeControlling = orderPanels
            ? LiveDisplayModeController(displayKeyProvider: { displayID in
                resolvedMonitorManager.monitor(for: displayID)?.stableKey ?? "display-\(displayID)"
            })
            : NoOpDisplayModeController()
        let resolvedLiveTap = (rawEventTap as? EventTapThread)
        let prefsForDisplayLang = preferencesStore
        self.displayControlCoordinator = DisplayControlCoordinator(
            store: displayControlStore,
            hardwareController: drDDC,
            modeController: displayModeController,
            monitorManager: resolvedMonitorManager,
            warmTintOverlayController: self.circadianWarmTintOverlayController,
            hudController: self.displayControlHUDController,
            eventTapThread: resolvedLiveTap,
            languageProvider: { prefsForDisplayLang.languageOverride }
        )
        self.eyeCareBorderOverlayController = EyeCareBorderOverlayController(
            orderPanelsOnScreen: orderPanels
        )
        self.dailyRhythmOverlayController = DailyRhythmOverlayController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.windDownCardController = WindDownCardController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )
        self.morningHandoffController = MorningHandoffController(
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )

        let statusItem: any StatusItemProviding = runtimeConfiguration.installStatusItem
            ? SystemStatusItemAdapter()
            : NoOpStatusItemAdapter()
        self.menuBarManager = MenuBarManager(
            stageManager: resolvedStageManager,
            windowTracker: tracker,
            windowAccessibility: resolvedWindowAccessibility,
            desktopExposure: resolvedExposureMonitor,
            symbolLoader: symbolLoader,
            statusItem: statusItem
        )
        self.menuBarManager.statusItem.isVisible = preferencesStore.showMenuBarIcon

        // 7. M8 Settings, Backup & Onboarding
        let launchAtLoginAdapter = LaunchAtLoginAdapter(manager: resolvedLaunchAtLogin)
        let settingsCallbacks = SettingsCallbacks()
        self.settingsBackupCoordinator = SettingsBackupCoordinator(
            backupService: settingsBackupService,
            preferencesStore: preferencesStore,
            launchAtLogin: launchAtLoginAdapter,
            monitorNicknameStore: monitorNicknameStore,
            displaySpacingConfig: displaySpacingConfig,
            shortcutPresetStore: shortcutPresetStore,
            hotkeyRouter: hotkeyRouter,
            trackpadMonitor: rawTrackpadGestureMonitor,
            tabbedPresetStore: tabbedPresetStore,
            snapWheelConfigStore: snapWheelConfigStore,
            appRoutingRuleStore: routingStore,
            windowBehaviorRules: behaviorRules,
            stageWindowPolicy: stagePolicy,
            userActionLibrary: userActionLibrary,
            aiPromptLibrary: aiPromptLibrary,
            savedSetupLibrary: savedSetupLibrary,
            aiStagingManager: aiStagingManager,
            dailyRhythmStore: drStore,
            dailyRhythmManager: self.dailyRhythmManager,
            remoteWindowControlStore: remoteStore,
            singleWindowRemoteManager: self.singleWindowRemoteManager,
            displayControlStore: displayControlStore,
            focusIntelligenceStore: self.focusIntelligenceCoordinator.store,
            focusTimeTracker: self.focusIntelligenceCoordinator.focusTracker,
            ritualPackStore: self.extensionsCoordinator.store,
            ritualPackEngine: self.extensionsCoordinator.engine,
            displayControlConfigProvider: { [box] in
                box.container?.displayControlCoordinator.configuration
            },
            onDailyRhythmConfigApplied: { [box] config, _ in
                guard let container = box.container else { return }
                let errors = try container.dailyRhythmManager.applyConfiguration(config)
                if !errors.isEmpty {
                    throw SettingsBackupError.invalidDocument(
                        reason: "dailyRhythmConfig validation failed during live apply."
                    )
                }
            },
            onDailyRhythmPostCommit: { [box] priorConfig in
                guard let container = box.container else { return }
                container.syncDailyRhythmPresentation()
                Task { @MainActor [weak container] in
                    await container?.dailyRhythmManager.reconcileLiveSubsystemsAfterBackupCommit(
                        previousConfig: priorConfig
                    )
                    container?.syncDailyRhythmPresentation()
                }
            },
            onDisplayControlConfigApplied: { [box] config, _ in
                try box.container?.displayControlCoordinator.applyConfiguration(config)
            },
            onFocusIntelligenceConfigApplied: { [box] config, _ in
                guard let container = box.container else { return }
                try container.focusIntelligenceCoordinator.focusTracker.applyConfiguration(config)
            },
            onFocusIntelligencePostCommit: { [box] in
                box.container?.focusIntelligenceCoordinator.syncAfterBackupRestore()
            },
            onRitualPacksPostCommit: { [box] in
                box.container?.extensionsCoordinator.reconcileAfterLibraryChange()
            },
            callbacks: settingsCallbacks
        )
        let settingsVM = SettingsViewModel(
            preferencesStore: preferencesStore,
            backupCoordinator: settingsBackupCoordinator,
            permissionsManager: resolvedPermissions,
            launchAtLogin: launchAtLoginAdapter,
            stageManager: resolvedStageManager,
            windowTracker: tracker,
            monitorManager: resolvedMonitorManager,
            monitorNicknameStore: monitorNicknameStore,
            displaySpacingConfig: displaySpacingConfig,
            savedSetupLibrary: savedSetupLibrary,
            workspaceRestoreEngine: workspaceRestoreEngine,
            continuityCoordinator: continuityCoordinator,
            snapWheelConfigStore: snapWheelConfigStore,
            snapWheelEditorPresenter: snapWheelEditorPresenter,
            switcherController: switcherController,
            tabbedPresetStore: tabbedPresetStore,
            aiStagingManager: aiStagingManager,
            aiPromptLibrary: aiPromptLibrary,
            byoAITransport: resolvedBYOTransport,
            userActionLibrary: userActionLibrary,
            userActionRunner: userActionRunner,
            appRoutingRuleStore: routingStore,
            popupApps: resolvedPopupApps,
            stageExcludedApps: resolvedStageExcluded,
            tileIgnoredApps: resolvedTileIgnored,
            windowBehaviorRules: behaviorRules,
            stageWindowPolicy: stagePolicy,
            shortcutPresetStore: shortcutPresetStore,
            hotkeyRouter: hotkeyRouter,
            symbolicHotKeyGuard: resolvedGuard,
            trackpadMonitor: rawTrackpadGestureMonitor,
            multitouchWatcher: resolvedMultitouchWatcher,
            symbolLoader: symbolLoader,
            callbacks: settingsCallbacks,
            magicKeyManager: resolvedMagicKey,
            dailyRhythmManager: self.dailyRhythmManager,
            singleWindowRemoteManager: self.singleWindowRemoteManager
        )
        self.settingsViewModel = settingsVM
        let switcherRef = self.switcherController
        let snapWheelRef = self.snapWheelController
        let overviewRef = self.tabStackOverviewController
        self.hotkeyRouter.setPreFilterHandler { snapshot in
            if snapshot.kind == .keyDown,
               AppContainer.isObservedScreenshotShortcut(keyCode: snapshot.keyCode, modifiers: snapshot.modifiers) {
                AppContainer.handleObservedScreenshotShortcutFromEventTap(box: box)
            }
            if overviewRef.handleEventTapSnapshot(snapshot) == .consume {
                return .consume
            }
            if switcherRef.handleEventTapSnapshot(snapshot) == .consume {
                return .consume
            }
            if snapWheelRef.handleEventTapSnapshot(snapshot) == .consume {
                return .consume
            }
            return .passThrough
        }
        self.settingsWindowController = SettingsWindowController(
            viewModel: settingsVM,
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )

        let onboardingVM = OnboardingViewModel(
            permissionsManager: resolvedPermissions,
            launchAtLogin: launchAtLoginAdapter,
            shortcutPresetStore: shortcutPresetStore,
            hotkeyRouter: hotkeyRouter,
            trackpadMonitor: rawTrackpadGestureMonitor,
            preferencesStore: preferencesStore,
            symbolLoader: symbolLoader
        )
        self.onboardingViewModel = onboardingVM
        self.onboardingWindowController = OnboardingWindowController(
            viewModel: onboardingVM,
            orderPanelsOnScreen: orderPanels,
            forceVisualEffectFallback: forceFallback
        )

        self.menuBarManager.indicatorStyle = preferencesStore.menuBarIndicatorStyle
        self.menuBarManager.displayConfiguration = preferencesStore.menuBarConfiguration
        self.menuBarManager.displayModesProvider = { [weakBox] in
            guard let container = weakBox.container,
                  let activeStage = container.stageManager.activeStage else {
                return []
            }
            let monitors = container.monitorManager.connectedMonitors()
            guard !monitors.isEmpty else {
                return [activeStage.mode]
            }
            return monitors.map { monitor in
                let stageForMonitor = container.stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? activeStage
                return container.windowBehaviorRules.resolvedDisplayMode(
                    for: monitor.stableKey,
                    stageMode: stageForMonitor.mode
                )
            }
        }
        self.menuBarManager.hoverTooltipPresenter = menuBarHoverTooltipPresenter
        self.menuBarManager.bentoPresetsProvider = { [weakBox] in
            guard let container = weakBox.container else { return [] }
            let activeStageID = container.focusedTargetStage()?.id ?? container.stageManager.activeStageID
            let assignedID = activeStageID.flatMap { container.tabbedPresetStore.assignedPresetID(for: $0) }
                ?? container.tabbedPresetStore.allPresets().first?.id
            return container.tabbedPresetStore.allPresets().map { preset in
                let displayName = L10n.localizedPresetName(
                    id: preset.id,
                    fallbackName: preset.name,
                    language: container.preferencesStore.languageOverride
                )
                return (id: preset.id, name: displayName, isAssigned: preset.id == assignedID)
            }
        }
        self.menuBarManager.onSelectBentoPreset = { [weakBox] presetID in
            Task { @MainActor in
                await weakBox.container?.handlePresetSelectPreset(presetID)
            }
        }
        self.stageManager.followOnRuleRoute = preferencesStore.stageFollowOnRuleRoute
        self.stageManager.isolateInactiveAppFocusSteals = !preferencesStore.followActivatedWindowStage
        self.liveWindowVisibilityController.setPreferEdgeParkOverAppHide(
            preferencesStore.stageWindowHideStrategy == .edgePark
        )
        self.preferencesStore.onFollowActivatedWindowStageChanged = { [weakBox] followActivated in
            weakBox.container?.stageManager.isolateInactiveAppFocusSteals = !followActivated
        }
        self.monitorManager.setExcludedAndPinnedKeys(
            excluded: preferencesStore.excludedDisplayKeys,
            pinned: preferencesStore.pinnedDisplayKeys
        )
        // Option B: StageStrip uses pure App Icon grid with unified horizontal height.
        self.stagesBarController.setPreviewStyle(.thumbnails)
        self.presetPaneTabOverlayController.tabBarPlacement = preferencesStore.bentoTabBarPlacement
        self.presetPaneTabOverlayController.tabBarDisplayMode = preferencesStore.bentoTabBarDisplayMode
        self.presetPaneTabOverlayController.hideSingleWindowTabBar = preferencesStore.bentoHideSingleWindowTabBar
        self.presetPaneTabOverlayController.autoHideTabBar = preferencesStore.bentoAutoHideTabBar
        self.presetPaneTabOverlayController.showEmptyPaneCloseButton = preferencesStore.bentoShowEmptyPaneCloseButton
        self.presetPaneTabOverlayController.language = preferencesStore.languageOverride
        self.presetPaneTabOverlayController.visualStyle = BentoTabBarVisualStyle(
            paneOpacity: preferencesStore.bentoPaneOpacity,
            tabBarOpacity: preferencesStore.bentoTabBarOpacity,
            tabWidthStyle: preferencesStore.bentoTabWidthStyle,
            tabTintMode: preferencesStore.bentoTabTintMode,
            activeTextColor: preferencesStore.bentoActiveTabTextColor,
            inactiveTextColor: preferencesStore.bentoInactiveTabTextColor,
            tabHeight: CGFloat(preferencesStore.bentoTabBarHeight),
            tabBarPadding: CGFloat(preferencesStore.bentoTabBarPadding),
            panePadding: CGFloat(preferencesStore.bentoPanePadding),
            verticalBarWidth: CGFloat(preferencesStore.bentoTabBarWidth),
            iconRailWidth: CGFloat(preferencesStore.bentoIconRailWidth)
        )
        self.hotkeyRouter.setBentoPresetHandler { [weakBox] presetID in
            Task { @MainActor in
                await weakBox.container?.handlePresetSelectPreset(presetID)
            }
        }
        self.snapWheelController.windowHitTester = windowHitTester
        self.snapWheelController.onApplyBentoPreset = { [weakBox] presetID in
            await Task { @MainActor in
                guard let container = weakBox.container else { return false }
                let targetStage = container.focusedTargetStage() ?? container.stageManager.activeStage
                guard let preset = container.tabbedPresetStore.preset(id: presetID),
                      targetStage != nil else {
                    return false
                }
                let targetMonitor = container.activeMonitor(for: container.activeFocusedWindowID())
                await container.handlePresetSelectPreset(presetID, onMonitor: targetMonitor)
                container.tileToastController.show(
                    title: L10n.localizedPresetName(
                        id: preset.id,
                        fallbackName: preset.name,
                        language: container.preferencesStore.languageOverride
                    ),
                    symbolName: "rectangle.grid.2x2",
                    onScreen: targetMonitor?.appKitFrame
                        ?? container.monitorManager.connectedMonitors().first(where: \.isMain)?.appKitFrame
                )
                return true
            }.value
        }
        self.nativeTabGroupStripOverlayController.onSelectTab = { [weak self] groupID, windowID in
            guard let self else { return }
            let updatedGroup = try? self.nativeTabGroupController.switchTab(to: windowID, inGroup: groupID)
            let partnerID: WindowID? = updatedGroup?.splitPairs
                .first(where: { $0.leftWindowID == windowID || $0.rightWindowID == windowID })
                .map { $0.leftWindowID == windowID ? $0.rightWindowID : $0.leftWindowID }
            if let win = self.windowTracker.windows.first(where: { $0.windowID == windowID }) {
                Task { @MainActor [weak self] in
                    if let partnerID {
                        try? await self?.windowAccessibility.raiseWindow(partnerID)
                    }
                    try? await self?.windowAccessibility.raiseWindow(windowID)
                    try? await self?.windowAccessibility.focusWindow(windowID)
                }
                if let app = NSRunningApplication(processIdentifier: win.pid) {
                    app.unhide()
                    _ = app.activate()
                }
            }
            self.acknowledgeNotificationBadgeIfViewed(forWindowID: windowID, ignoreOverlayGuard: true)
            self.refreshNativeTabGroupStrips()
        }
        self.nativeTabGroupStripOverlayController.language = preferencesStore.languageOverride
        self.nativeTabGroupStripOverlayController.onSplitGroup = { [weak self] groupID in
            guard let self,
                  let group = self.nativeTabGroupController.group(id: groupID),
                  group.windowIDs.count >= 2 else { return }
            let left = group.activeWindowID ?? group.windowIDs[0]
            let right = group.windowIDs.first(where: { $0 != left }) ?? group.windowIDs[1]
            self.openNativeSplitPair(inGroup: groupID, left: left, right: right)
        }
        self.nativeTabGroupStripOverlayController.onSplitTabs = { [weak self] groupID, left, right in
            self?.openNativeSplitPair(inGroup: groupID, left: left, right: right)
        }
        self.nativeTabGroupStripOverlayController.onResizeSplitPair = { [weak self] groupID, pairID, ratioDelta in
            guard let self,
                  let group = self.nativeTabGroupController.group(id: groupID),
                  let pair = group.splitPairs.first(where: { $0.id == pairID }) else { return }
            let baseRatio = self.initialNativeSplitRatioByPairID[pairID] ?? pair.ratio
            self.initialNativeSplitRatioByPairID[pairID] = baseRatio
            let targetRatio = baseRatio + Double(ratioDelta)
            guard let updatedGroup = try? self.nativeTabGroupController.resizeSplitPair(
                pairID: pairID,
                ratio: targetRatio,
                inGroup: groupID
            ),
                  let updatedPair = updatedGroup.splitPairs.first(where: { $0.id == pairID }) else { return }
            let frames = NativeTabGroupController.resolvedSplitFrames(for: updatedPair, in: updatedGroup.frame)
            let targets: [WindowID: CGRect] = [
                updatedPair.leftWindowID: frames.left,
                updatedPair.rightWindowID: frames.right
            ]
            if let mon = self.activeNonMirroredMonitors().first(where: { $0.frame.intersects(updatedGroup.frame) })
                ?? self.activeNonMirroredMonitors().first,
               let monStage = self.stageManager.activeStage(forDisplayKey: mon.stableKey) ?? self.stageManager.activeStage {
                let mode = self.windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                self.syncManagedPaneTargetsAfterSplitResize(
                    targets: targets,
                    stageID: monStage.id,
                    displayKey: mon.stableKey,
                    monitorSafeArea: mon.safeAreaFrame,
                    effectiveMode: mode
                )
            }
            Task { @MainActor [weak self] in
                await self?.applyTargetFrames(targets)
            }
            self.refreshNativeTabGroupStrips()
        }
        self.nativeTabGroupStripOverlayController.onResizeSplitPairEnded = { [weak self] _, pairID in
            self?.initialNativeSplitRatioByPairID.removeValue(forKey: pairID)
        }
        self.nativeTabGroupStripOverlayController.onEvenOutSplitPair = { [weak self] groupID, pairID in
            guard let self else { return }
            self.initialNativeSplitRatioByPairID.removeValue(forKey: pairID)
            guard let updatedGroup = try? self.nativeTabGroupController.evenOutSplitPair(pairID: pairID, inGroup: groupID),
                  let updatedPair = updatedGroup.splitPairs.first(where: { $0.id == pairID }) else { return }
            let frames = NativeTabGroupController.resolvedSplitFrames(for: updatedPair, in: updatedGroup.frame)
            let targets: [WindowID: CGRect] = [
                updatedPair.leftWindowID: frames.left,
                updatedPair.rightWindowID: frames.right
            ]
            if let mon = self.activeNonMirroredMonitors().first(where: { $0.frame.intersects(updatedGroup.frame) })
                ?? self.activeNonMirroredMonitors().first,
               let monStage = self.stageManager.activeStage(forDisplayKey: mon.stableKey) ?? self.stageManager.activeStage {
                let mode = self.windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                self.syncManagedPaneTargetsAfterSplitResize(
                    targets: targets,
                    stageID: monStage.id,
                    displayKey: mon.stableKey,
                    monitorSafeArea: mon.safeAreaFrame,
                    effectiveMode: mode
                )
            }
            Task { @MainActor [weak self] in
                await self?.applyTargetFrames(targets)
            }
            self.refreshNativeTabGroupStrips()
        }
        self.nativeTabGroupStripOverlayController.onCloseSplitPair = { [weak self] groupID, pairID in
            guard let self else { return }
            self.initialNativeSplitRatioByPairID.removeValue(forKey: pairID)
            let closedPair = self.nativeTabGroupController.group(id: groupID)?
                .splitPairs
                .first(where: { $0.id == pairID })
            _ = try? self.nativeTabGroupController.closeSplitPair(pairID: pairID, inGroup: groupID)
            if let group = self.nativeTabGroupController.group(id: groupID) {
                var targets: [WindowID: CGRect] = [:]
                if let closedPair {
                    targets[closedPair.leftWindowID] = group.frame
                    targets[closedPair.rightWindowID] = group.frame
                }
                if let active = group.activeWindowID {
                    targets[active] = group.frame
                }
                if !targets.isEmpty {
                    if let mon = self.activeNonMirroredMonitors().first(where: { $0.frame.intersects(group.frame) })
                        ?? self.activeNonMirroredMonitors().first,
                       let monStage = self.stageManager.activeStage(forDisplayKey: mon.stableKey) ?? self.stageManager.activeStage {
                        let mode = self.windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                        self.syncManagedPaneTargetsAfterSplitResize(
                            targets: targets,
                            stageID: monStage.id,
                            displayKey: mon.stableKey,
                            monitorSafeArea: mon.safeAreaFrame,
                            effectiveMode: mode
                        )
                    }
                    Task { @MainActor [weak self] in
                        await self?.applyTargetFrames(targets)
                    }
                }
            }
            self.refreshNativeTabGroupStrips()
        }
        self.nativeTabGroupStripOverlayController.onDetachTab = { [weak self] _, windowID in
            guard let self else { return }
            _ = self.removeWindowFromNativeTabGroup(
                windowID,
                asClosed: false,
                applyPartnerFramesImmediately: true
            )
        }
        self.nativeTabGroupStripOverlayController.onDragGroupEnded = { [weak self] groupID, translation in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleNativeTabGroupDragEnded(groupID: groupID, translation: translation)
            }
        }
        self.switcherController.landingHighlighter = SwitcherLandingHighlighter(
            overlayController: windowHighlightOverlayController
        )
        let activateTabbedPane: @MainActor @Sendable (WindowID, StageID?) async -> Void = { [weakBox] windowID, stageID in
            await Task { @MainActor in
                weakBox.container?.activateTabbedPaneForWindowIfNeeded(windowID: windowID, stageID: stageID)
            }.value
        }
        self.switcherController.onBeforeActivateWindow = activateTabbedPane
        self.stagesBarController.onBeforeActivateWindow = activateTabbedPane
        self.menuBarManager.onBeforeActivateWindow = activateTabbedPane

        // P3-2: ForegroundCommandArbiter serializes Switcher / SnapWheel / AIStaging / TabStackOverview HUDs.
        self.foregroundCommandArbiter.register(surface: .switcher) { [weak self] in
            self?.switcherController.dismiss()
        }
        self.foregroundCommandArbiter.register(surface: .snapWheel) { [weak self] in
            self?.snapWheelController.dismiss()
        }
        self.foregroundCommandArbiter.register(surface: .aiStaging) { [weak self] in
            self?.aiStagingPanelController.hide()
        }
        self.foregroundCommandArbiter.register(surface: .tabStackOverview) { [weak self] in
            self?.tabStackOverviewController.dismiss()
        }
        self.switcherController.onWillShow = { [weak self] in
            self?.foregroundCommandArbiter.activate(.switcher)
        }
        self.switcherController.onDidDismiss = { [weak self] in
            self?.foregroundCommandArbiter.deactivate(.switcher)
        }
        self.snapWheelController.onWillShow = { [weak self] in
            self?.foregroundCommandArbiter.activate(.snapWheel)
        }
        self.snapWheelController.onDidDismiss = { [weak self] in
            self?.foregroundCommandArbiter.deactivate(.snapWheel)
        }
        self.aiStagingPanelController.onWillShow = { [weak self] in
            self?.foregroundCommandArbiter.activate(.aiStaging)
        }
        self.aiStagingPanelController.onDidDismiss = { [weak self] in
            self?.foregroundCommandArbiter.deactivate(.aiStaging)
        }
        self.tabStackOverviewController.onWillShow = { [weak self] in
            self?.foregroundCommandArbiter.activate(.tabStackOverview)
        }
        self.tabStackOverviewController.onDidDismiss = { [weak self] in
            self?.foregroundCommandArbiter.deactivate(.tabStackOverview)
        }

        // P3-3: ActivationPolicyCoordinator elevates to .regular while Settings/Onboarding are visible.
        if orderPanels {
            self.settingsWindowController.onPresentationChanged = { [weak self] presented in
                guard let self else { return }
                if presented {
                    self.activationPolicyCoordinator.acquireRegularPolicy(token: "settings")
                } else {
                    self.activationPolicyCoordinator.releaseRegularPolicy(token: "settings")
                }
            }
            self.onboardingWindowController.onPresentationChanged = { [weak self] presented in
                guard let self else { return }
                if presented {
                    self.activationPolicyCoordinator.acquireRegularPolicy(token: "onboarding")
                } else {
                    self.activationPolicyCoordinator.releaseRegularPolicy(token: "onboarding")
                }
            }
        }

        // P2-6: Docked drag-app Accessibility permission helper panel.
        onboardingVM.onAccessibilitySettingsOpened = { [weak self] in
            guard let self, self.runtimeConfiguration.orderPanelsOnScreen else { return }
            self.accessibilityPermissionFlowController.show(
                language: self.preferencesStore.languageOverride,
                onOpenSystemSettings: { [weak self] in
                    self?.permissionsManager.openSystemSettings(for: .accessibility)
                },
                onResetTCC: { [weak self] in
                    guard let self else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.permissionsManager.resetAndRefreshPermission(.accessibility)
                    }
                }
            )
        }

        self.aiStagingManager.excludedBundleIDsProvider = { [weakBox] in
            guard let container = weakBox.container else {
                return (stageExcluded: [], popup: [])
            }
            return (
                stageExcluded: Set(container.stageExcludedApps.allBundleIDs()),
                popup: Set(container.popupApps.allBundleIDs())
            )
        }
        self.aiStagingManager.onDidApplyBentoPreset = { [weakBox] stageID, displayKey, preset, paneStates in
            guard let container = weakBox.container else { return }
            let sdKey = StageDisplayKey(stageID: stageID, displayKey: displayKey)
            container.bentoPaneStatesByStageDisplay[sdKey] = paneStates
            container.lastKnownBentoPresetIDByStage[stageID] = preset.id
            container.lastKnownBentoPresetByStage[stageID] = preset
        }
        self.aiStagingManager.onDidApplyTileTree = { [weakBox] stageID, displayKey, tree in
            guard let container = weakBox.container else { return }
            let sdKey = StageDisplayKey(stageID: stageID, displayKey: displayKey)
            container.tileTreesByStageDisplay[sdKey] = tree
        }
        self.aiStagingManager.onDidCompleteLayoutMutation = { [weakBox] in
            guard let container = weakBox.container,
                  container.stageManager.activeStageID != nil else {
                return
            }
            Task { @MainActor in
                await weakBox.container?.retileActiveStage(recordUndo: false)
            }
        }
        self.aiStagingManager.currentDisplayWarmPresetProvider = { [weakBox] displayKey in
            weakBox.container?.displayControlCoordinator.configuration
                .preference(forDisplayKey: displayKey)
                .warmPreset ?? .daylight
        }
        self.aiStagingManager.onApplyDisplayWarmPreset = { [weakBox] preset, displayKey in
            weakBox.container?.displayControlCoordinator.setWarmPreset(preset, forDisplayKey: displayKey)
        }
        self.aiStagingManager.isDeepWorkActiveProvider = { [weakBox] in
            weakBox.container?.dailyRhythmManager.isDeepWorkActive ?? false
        }
        self.aiStagingManager.activeDeepWorkSessionProvider = { [weakBox] in
            guard let manager = weakBox.container?.dailyRhythmManager,
                  let session = manager.runtimeState.activeDeepWorkSession,
                  manager.isDeepWorkActive else {
                return nil
            }
            let remaining = max(15, Int((session.endsAt.timeIntervalSinceNow / 60.0).rounded(.up)))
            return (durationMinutes: min(180, remaining), focusLabel: session.focusLabel)
        }
        self.aiStagingManager.onStartDeepWork = { [weakBox] durationMinutes, focusLabel in
            guard let container = weakBox.container else { return }
            let activeID = container.stageManager.activeStageID?.rawValue
            let defaults = container.dailyRhythmManager.configuration.deepWorkDefaults
            let shielded = defaults.shieldedStageIDs.isEmpty
                ? container.stageManager.stages.filter { $0.id.rawValue != activeID }.map(\.id.rawValue)
                : defaults.shieldedStageIDs
            await container.dailyRhythmManager.startDeepWorkShield(
                durationMinutes: durationMinutes,
                shieldedStageIDs: shielded,
                focusLabel: focusLabel ?? ""
            )
        }
        self.aiStagingManager.onStopDeepWork = { [weakBox] in
            await weakBox.container?.dailyRhythmManager.stopDeepWorkShield(completedNaturally: false)
        }

        self.aiStagingPanelController.viewModel.endpointRegion = preferencesStore.aiEndpointRegion
        self.aiStagingPanelController.viewModel.onEndpointRegionChanged = { [weakBox] region in
            weakBox.container?.preferencesStore.aiEndpointRegion = region
        }

        // P3-1: Enrich AIStagingWindowSnapshot with real AXDocument (cached on AppAXThread) or path-title fallback
        // (Red Line 1: zero synchronous AX IPC on the main thread).
        self.aiStagingManager.urlContextProvider = { tracked in
            if let docURL = tracked.documentURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !docURL.isEmpty {
                return (docURL, nil)
            }
            let title = tracked.title
            if title.hasPrefix("/") || title.hasPrefix("~/") {
                return (URL(fileURLWithPath: NSString(string: title).expandingTildeInPath).absoluteString, nil)
            }
            return (nil, nil)
        }

        applyAppAppearanceOverride(preferencesStore.appearanceOverride)
        box.container = self
        wrappedEventTap.setDeferredSystemChromeCheck { [weakBox] cgPoint, uptime, isDown in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = weakBox.container?.recordObservedPointerClickForSystemChrome(
                        atCGPoint: cgPoint,
                        isDown: isDown,
                        uptime: uptime
                    )
                }
            }
        }
        self.stageManager.hasRecentUserSystemChromeClickProvider = { [weakBox] in
            weakBox.container?.hasRecentSystemChromeActivationClick() ?? false
        }
        self.stageManager.runningProcessLaunchInfoProvider = { [weakBox] in
            (weakBox.container?.runningAppProvider.runningApplications() ?? []).map {
                ($0.pid, $0.bundleIdentifier, $0.launchDate)
            }
        }
        self.stageManager.isNativeFullscreenActiveProvider = { [weakBox] in
            weakBox.container?.isAnyDisplayOrFocusedWindowInNativeFullscreen() ?? false
        }
        self.stageManager.onConcealInactiveWindowDuringOverlaySession = { [weakBox] windowID, pid in
            weakBox.container?.concealInactiveWindowDuringOverlaySession(windowID: windowID, pid: pid)
        }
        self.stageManager.onScheduleDeferredOverlayReisolation = { [weakBox] pid in
            weakBox.container?.scheduleDeferredInactivePIDReisolation(for: pid)
        }
        self.notificationBadgeMonitor.onBadgesChanged = { [weakBox] _ in
            weakBox.container?.refreshTabOverlayNotificationBadges()
        }
        self.stageManager.tabStackInactiveWindowIDsProvider = { [weak self] in
            guard let self else { return [] }
            return self.tabStackHiddenWindowIDs.union(self.collectActiveMonitorTabStackVisibilitySets().inactive)
        }
        self.stageManager.tabStackInactiveWindowIDsForStageProvider = { [weak self] stageID in
            self?.collectTabStackVisibilitySets(forStageID: stageID).inactive ?? []
        }
        self.stageManager.onHandOffHiddenInactiveTabFrames = { [weak self] framesByWindowID in
            guard let self else { return }
            var records: [ParkedTabWindowRecord] = []
            let nowDate = Date()
            for (wid, originalFrame) in framesByWindowID {
                self.retainedParkedTabWindowIDs.insert(wid)
                self.tabStackParkedOriginalFramesByWindowID[wid] = originalFrame
                let pid = self.resolvePIDForTabWindow(wid) ?? 0
                if pid > 0 {
                    var owningStageID = self.stageManager.activeStageID ?? StageID()
                    var owningDisplayKey = self.activeNonMirroredMonitors().first?.stableKey ?? ""
                    var owningPaneID = UUID()
                    for (sdKey, paneMap) in self.bentoPaneStatesByStageDisplay {
                        if let match = paneMap.first(where: { $0.value.windowIDs.contains(wid) }) {
                            owningStageID = sdKey.stageID
                            owningDisplayKey = sdKey.displayKey
                            owningPaneID = match.key
                            break
                        }
                    }
                    let bundleID = (self.windowTracker.window(for: wid)?.bundleIdentifier ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    records.append(
                        ParkedTabWindowRecord(
                            windowID: wid,
                            pid: pid,
                            bundleIdentifier: bundleID,
                            stageID: owningStageID,
                            displayKey: owningDisplayKey,
                            paneID: owningPaneID,
                            originalFrame: originalFrame,
                            parkedAt: nowDate
                        )
                    )
                }
            }
            if !records.isEmpty {
                try? self.stashJournal.recordParkedTabWindows(records)
            }
        }
        self.stageManager.onHandOffHiddenInactiveTabs = { [weak self] windowIDs, pids in
            guard let self else { return }
            let nowUptime = ProcessInfo.processInfo.systemUptime
            self.tabStackHiddenWindowIDs.formUnion(windowIDs)
            self.tabStackAppHiddenWindowIDs.formUnion(windowIDs)
            for pid in pids where pid > 0 {
                self.tabStackAppHiddenPIDs.insert(pid)
                self.lastTabStackHideUptimeByPID[pid] = nowUptime
            }
            if !pids.isEmpty {
                self.lastTabStackHideActionUptime = nowUptime
            }
        }
        self.stageManager.tabStackPreferredFocusWindowIDProvider = { [weak self] stageID, displayKey in
            self?.preferredActiveTabWindowID(forStageID: stageID, displayKey: displayKey)
        }
        self.stageManager.isPIDHiddenByOpenStageOverride = { [weak self] pid in
            guard let self else { return false }
            return self.isPIDRecentlyHiddenByTabStack(pid)
        }
        self.stageManager.onWillBeginSwitch = { [weak self] in
            guard let self else { return }
            self.tileAnimator.cancelAll()
            self.activeManagedPaneTransitionTokenByWindowID.removeAll()
            self.autoRetileTask?.cancel()
            self.autoRetileTask = nil
            self.stageActivationLayoutTask?.cancel()
            self.stageActivationLayoutTask = nil
            self.materializedRescueRetileTask?.cancel()
            self.materializedRescueRetileTask = nil
            self.pendingMaterializedRescueStageIDs.removeAll()
            self.pendingMaterializedRescueShouldActivateFocus = false
            self.postAnimationRaiseTask?.cancel()
            self.postAnimationRaiseTask = nil
            self.postAnimationRaiseEpoch &+= 1
            self.hasUnfinishedPostAnimationFocusActivation = false
        }
        self.stageManager.onWillPrepareSwitchTransition = { [weak self] _, scope in
            guard let self,
                  !self.isShutDown,
                  self.preferencesStore.stageSwitchTransitionCurtainEnabled,
                  self.runtimeConfiguration.orderPanelsOnScreen,
                  self.windowAccessibility.usesLiveAXClient,
                  !self.isDockDesktopExposureActive,
                  !self.isAnyDisplayOrFocusedWindowInNativeFullscreen() else {
                return false
            }
            let monitors = self.activeNonMirroredMonitors()
            let participating: [MonitorSnapshot]
            switch scope {
            case .global:
                participating = monitors.filter { !$0.isPinned }
            case let .display(displayKey):
                participating = monitors.filter { $0.stableKey == displayKey && !$0.isPinned }
            }
            guard !participating.isEmpty else { return false }
            let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
            return await self.stageTransitionCurtainController.captureAndPresent(
                monitors: participating,
                primaryDisplayHeight: primaryHeight
            )
        }
        self.stageManager.onDidCompleteSwitchTransition = { [weak self] context in
            guard let self else { return }
            if context.dismissImmediately || self.isShutDown {
                self.stageTransitionCurtainController.dismissImmediately()
                return
            }
            let bounds = self.activeNonMirroredMonitors().map(\.frame)
            self.stageTransitionCurtainController.releaseWhenReady(
                expectedVisibleWindowIDs: context.expectedVisibleWindowIDs,
                expectedHiddenOrParkedWindowIDs: context.expectedHiddenOrParkedWindowIDs,
                hasInFlightReopen: context.hasInFlightReopen,
                usedEdgePark: context.usedEdgePark,
                monitorBounds: bounds
            )
        }
        self.stageManager.onWillCommitSwitchVisibility = { [weak self] in
            guard let self else { return }
            self.armStageSwitchSettleWindow()
            self.lastPreSwitchedOverlayStageID = nil
            self.tabStackThumbnailPrewarmTask?.cancel()
            self.tabStackThumbnailPrewarmTask = nil
            self.snapOverlayController.dismiss()
            self.bspInsertionOverlayController.dismiss()
            self.bspResizeGhostOverlayController.dismiss()
            self.bspResizeOverlayController.dismiss()
            self.tabStackDropOverlayController.dismiss()
            self.nativeTabGroupStripOverlayController.dismiss()
            CompactHoverTooltipController.shared.dismiss()
            self.presetPaneTabOverlayController.hideForStageTransition()
        }
        self.stageManager.onDidAbortSwitchVisibility = { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.lastPreSwitchedOverlayStageID = nil
            self.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
        }
        self.stageManager.onDidCommitSwitchState = { [weak self] targetStageID in
            guard let self,
                  !self.isShutDown else {
                return
            }
            self.armStageSwitchSettleWindow()
            guard !self.isDockDesktopExposureActive,
                  !self.isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                  let switchedStage = self.stageManager.stage(for: targetStageID) else {
                return
            }
            let monitors = self.activeNonMirroredMonitors()
            let usesTabbedOnActiveMonitor = monitors.isEmpty
                ? (switchedStage.mode == .tabbedLayout)
                : monitors.contains { monitor in
                    let monStage = self.stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? switchedStage
                    return self.windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: monStage.mode) == .tabbedLayout
                }
            guard usesTabbedOnActiveMonitor,
                  self.bentoPaneStatesByStageDisplay.keys.contains(where: { $0.stageID == targetStageID }) else {
                return
            }
            self.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
            self.lastPreSwitchedOverlayStageID = targetStageID
        }
        self.stageManager.onDidMaterializeRescuedStageWindow = { [weak self] stageID, windowID in
            guard let self, !self.isShutDown else { return }
            self.pendingMaterializedRescueStageIDs.insert(stageID)
            if stageID == self.stageManager.activeStageID,
               let stage = self.stageManager.stage(for: stageID),
               (stage.focusedWindowID == windowID || stage.windows.count == 1) {
                self.pendingMaterializedRescueShouldActivateFocus = true
            }
            self.materializedRescueRetileTask?.cancel()
            self.materializedRescueRetileTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(25))
                guard let self, !Task.isCancelled, !self.isShutDown else { return }
                let stageIDs = self.pendingMaterializedRescueStageIDs
                let shouldActivateFocus = self.pendingMaterializedRescueShouldActivateFocus
                self.pendingMaterializedRescueStageIDs.removeAll()
                self.pendingMaterializedRescueShouldActivateFocus = false
                self.materializedRescueRetileTask = nil
                guard !self.stageManager.isSwitching,
                      stageIDs.contains(where: { self.stageManager.isStageVisibleOnAnyDisplay($0) }) else {
                    return
                }
                await self.windowTracker.refreshAll()
                guard !self.isShutDown,
                      !self.stageManager.isSwitching,
                      stageIDs.contains(where: { self.stageManager.isStageVisibleOnAnyDisplay($0) }) else {
                    return
                }
                if self.shouldAutoRetileAnyActiveMonitor() {
                    self.lastRetileStructureSignature = nil
                    await self.retileActiveStage(
                        forceInNativeMode: false,
                        recordUndo: false,
                        activateFocusedTab: shouldActivateFocus,
                        suppressAnimation: true
                    )
                    self.presetPaneTabOverlayController.syncPanelZOrderRelativeToActiveWindows()
                }
            }
        }
        self.stageManager.shouldRestoreFrameOnSwitch = { [weak self] stage, _ in
            guard let self else { return stage.mode == .native }
            return stage.mode == .native && !self.preferencesStore.tilingAutoBSPEnabled
        }
        self.stageManager.preferredRevealFrameProvider = { [weak self] stage, windowID in
            self?.preferredRevealFrameForStageSwitch(stage: stage, windowID: windowID)
        }
        self.stageManager.onDidApplySwitchRevealFrames = { [weak self] frames in
            guard let self, !frames.isEmpty else { return }
            for (wid, rect) in frames {
                self.lastRequestedFrameByWindowID[wid] = rect
                self.lastObservedWindowFrameByID[wid] = rect
                _ = self.observedConstrainedFrameByWindowID.removeValue(forKey: wid)
            }
            self.driftRepairScheduler.recordExpectedFrames(frames, resetUnchangedAttempts: true)
        }
        wireCallbacks(settingsCallbacks: settingsCallbacks, onboardingVM: onboardingVM)
        installHitTesterSubscriptions()
        installDragCoordinatorListener()
        wireOverlayControllers()
    }

    deinit {
        resources.cleanup()
    }

    // MARK: - Lifecycle (`start` / `shutdown`)

    public func start() async {
        do {
            try paths.ensureDirectoriesExist()
        } catch {
            OpenStageLog.persistence.error("Failed to create App Support directories: \(error.localizedDescription)")
        }

        loadPersistedStoresFailSoft()
        syncExcludedDiagnosticLogTitles()
        let savedWorkspaceLayout = loadWorkspaceLayoutRecord()
        if runtimeConfiguration.orderPanelsOnScreen || runtimeConfiguration.observeSystemNotifications {
            cachedInstalledAppProvider.warmInBackgroundIfNeeded()
        }

        await monitorManager.refresh()
        systemChromeClickTracker.updateMonitors(monitorManager.connectedMonitors())
        _ = await permissionsManager.refreshAll(includeAutomation: false)
        installPermissionRecoveryHooksIfNeeded()
        permissionsManager.startMonitoring()
        if runtimeConfiguration.observeSystemNotifications || runtimeConfiguration.orderPanelsOnScreen {
            notificationBadgeMonitor.start()
        }

        dailyRhythmSleepWakeTask?.cancel()
        let drTransitions = stageSleepWakeGate.subscribeTransitions()
        dailyRhythmSleepWakeTask = Task { @MainActor [weak self] in
            for await transition in drTransitions {
                guard !Task.isCancelled else { return }
                guard let event = transition.event else { continue }
                let stillLocked = (transition.phase == .locked)
                await self?.dailyRhythmManager.handleSystemLifecycleEvent(event, isCurrentlyLocked: stillLocked)
                self?.focusIntelligenceCoordinator.handleSystemLifecycleEvent(event, isCurrentlyLocked: stillLocked)
                self?.smartContextTriggerCoordinator.handleSystemLifecycleEvent(event, isCurrentlyLocked: stillLocked)
                await self?.singleWindowRemoteManager.handleSystemLifecycleEvent(event)
            }
        }

        if runtimeConfiguration.observeSystemNotifications {
            OpenStageMotionPreferences.startObserving()
            nativeSpaceCoordinator.startObserving()
            preSleepGate.start()
            stageSleepWakeGate.start()
            installWorkspaceAppObservers()
            dailyRhythmClockObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name.NSSystemClockDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.dailyRhythmManager.reconcileNow()
                }
            }
        }
        if runtimeConfiguration.enableLiveInputHooks {
            mainThreadHeartbeat.start()
            LiveUCKeyTranslator.warmKeyboardLayoutCache()
            inputResponsivenessMonitor.start()
            desktopExposureMonitor.startMonitoring(
                observeWorkspaceNotifications: runtimeConfiguration.observeSystemNotifications
            )
            multitouchWatcher.start { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.settingsViewModel.syncFromLiveStores()
                }
            }
            syncTrackpadGestureMonitorState()
            if runtimeConfiguration.orderPanelsOnScreen {
                installLivePointerMonitors()
            }
        }

        await animationWindowWriter.start()
        await windowTracker.start()

        if let savedOrigins = savedWorkspaceLayout?.recentClosedStageOrigins, !savedOrigins.isEmpty {
            stageManager.restorePersistedRecentClosedOrigins(savedOrigins)
        }
        if let savedSlots = savedWorkspaceLayout?.recentClosedTabSlots, !savedSlots.isEmpty {
            restorePersistedRecentClosedTabSlots(savedSlots)
        }
        if let savedHistoricalOrigins = savedWorkspaceLayout?.historicalStageOrigins, !savedHistoricalOrigins.isEmpty {
            stageManager.restorePersistedHistoricalStageOrigins(savedHistoricalOrigins)
        }
        if let savedHistoricalSlots = savedWorkspaceLayout?.historicalTabSlots, !savedHistoricalSlots.isEmpty {
            restorePersistedHistoricalTabSlots(savedHistoricalSlots)
        }

        let didSystemReboot = Self.didSystemReboot(
            savedBootSessionUUID: savedWorkspaceLayout?.bootSessionUUID,
            currentBootSessionUUID: bootSessionUUIDProvider()
        )
        do {
            try await stageManager.bootstrap(clearStaleWindowMembershipsForReboot: didSystemReboot)
        } catch {
            OpenStageLog.stage.error("StageManager bootstrap failed (continuing fail-soft): \(error.localizedDescription)")
        }
        _ = try? stageManager.purgeSelfApplicationWindows()

        await ensureLiveDesktopWindowsTracked(pruneDeadWindows: false)
        await restoreWorkspaceLayoutAndIsolateStagesOnLaunch(savedLayout: savedWorkspaceLayout)
        lastKnownStageModes = Dictionary(uniqueKeysWithValues: stageManager.stages.map { ($0.id, $0.mode) })
        for stage in stageManager.stages where stage.mode == .bentoBox || stage.mode == .tabbedLayout {
            if let preset = tabbedPresetStore.assignedPreset(for: stage.id) ?? tabbedPresetStore.allPresets().first {
                lastKnownBentoPresetIDByStage[stage.id] = preset.id
                lastKnownBentoPresetByStage[stage.id] = preset
            }
        }

        continuityCoordinator.start()
        present7DayDisconnectedReminderIfNeeded()
        if runtimeConfiguration.orderPanelsOnScreen {
            releaseUpdateCoordinator.startAutomaticScheduling()
        }
        startPeriodicWorkspaceAutoSave()

        symbolicHotKeyGuard.recoverFromUncleanExitIfNeeded()

        if runtimeConfiguration.enableLiveInputHooks {
            startHotkeyRouterFailSoft()
        }
        syncBentoPresetHotkeys()
        syncSavedWorkspaceHotkeys()

        let routing = currentVisibleWindowRoutingContext()
        let excludedBundles = Set(popupApps.allBundleIDs()).union(stageExcludedApps.allBundleIDs())
        windowHitTester.update(
            windows: windowTracker.windows,
            activeStageZOrder: routing.zOrder,
            excludedWindowIDs: routing.excludedWindowIDs,
            excludedBundleIDs: excludedBundles
        )
        snapWheelController.updateMirroredWindowTitleBars(
            windows: windowTracker.windows,
            activeStageZOrder: routing.zOrder,
            excludedWindowIDs: routing.excludedWindowIDs
        )
        snapWheelController.syncEventTapMirror()
        stagesBarController.rebuildCards()
        menuBarManager.refresh()
        settingsViewModel.syncFromLiveStores()

        pruneDeadStageWindows()
        if runtimeConfiguration.observeSystemNotifications {
            appTerminationCancellable = NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didTerminateApplicationNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(400))
                        guard let self, !self.isSystemPoweringOff, !self.isShutDown else { return }
                        self.pruneDeadStageWindows()
                    }
                }
        }

        if runtimeConfiguration.orderPanelsOnScreen {
            scheduleLaunchThumbnailPrewarmIfEligible()
        }
        if runtimeConfiguration.orderPanelsOnScreen && NSApp != nil {
            focusedTabTitleSyncTask?.cancel()
            focusedTabTitleSyncTask = Task { @MainActor [weak self] in
                var healthCheckTick = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled, !self.isShutDown else { break }
                    guard self.isStarted,
                          !self.stageManager.isSwitching,
                          !self.desktopExposureMonitor.isExposureActive else {
                        continue
                    }
                    let shouldRunHealthCheck = (healthCheckTick % 3 == 0)
                    healthCheckTick += 1
                    if shouldRunHealthCheck,
                       !self.isActiveWindowManagementDragInProgress(),
                       !self.tileAnimator.isAnimating,
                       !self.managedPaneTargetsByWindowID.isEmpty {
                        await self.checkActiveManagedWindowsForAttachedSubwindowHealth()
                    }
                    guard !self.presetPaneTabOverlayController.activeModels.isEmpty
                              || !self.nativeTabGroupStripOverlayController.activeModels.isEmpty,
                          let focusedWID = self.windowTracker.focusedWindowID,
                          let tracked = self.windowTracker.window(for: focusedWID),
                          tracked.pid > 0 else {
                        continue
                    }
                    let isDisplayedInTabs = self.presetPaneTabOverlayController.activeModels.values.contains { model in
                        model.tabs.contains { $0.windowID == focusedWID }
                    } || self.nativeTabGroupStripOverlayController.activeModels.values.contains { model in
                        model.windowIDs.contains(focusedWID)
                    }
                    if isDisplayedInTabs {
                        await self.windowTracker.refreshFocusedWindowTitleIfStale(
                            windowID: focusedWID,
                            pid: tracked.pid,
                            staleThresholdSeconds: 3.0
                        )
                    }
                }
            }
        }

        updatePreShutdownLayoutBaselineIfHealthy(force: true)
        await dailyRhythmManager.start()
        await singleWindowRemoteManager.start()
        displayControlCoordinator.start(probeHardwareImmediately: runtimeConfiguration.orderPanelsOnScreen)
        focusIntelligenceCoordinator.start(container: self)
        smartContextTriggerCoordinator.start()
        extensionsCoordinator.start(enableEventSocket: runtimeConfiguration.enableCLISocketServer)
        syncDailyRhythmPresentation()
        isStarted = true
        OpenStageAppIntentsRegistry.shared.register(self)
        if runtimeConfiguration.enableCLISocketServer {
            do {
                try cliSocketServer.startListening { [weak self] request in
                    await Task { @MainActor [weak self] () -> OpenStageCLIResponse in
                        guard let self, self.isStarted, !self.isShutDown else {
                            return OpenStageCLIResponse.failure(
                                exitCode: .runtimeError,
                                errorCode: "not_running",
                                message: "OpenStage is not running."
                            )
                        }
                        return await OpenStageCLIDispatcher.dispatch(request, container: self)
                    }.value
                }
            } catch {
                OpenStageLog.app.warning("Failed to start local CLI Unix socket server: \(error.localizedDescription)")
            }
        }
        OpenStageLog.app.info("OpenStage AppContainer started.")
    }

    internal func scheduleLaunchThumbnailPrewarmIfEligible() {
        guard preferencesStore.switcherEnableLiveThumbnails,
              permissionsManager.snapshot.screenRecording == .granted else {
            resources.setThumbnailPrewarmTask(nil)
            return
        }
        var prioritizedIDs: [WindowID] = []
        var seen = Set<WindowID>()
        if let activeWindows = stageManager.activeStage?.windows {
            for wid in activeWindows where seen.insert(wid).inserted {
                prioritizedIDs.append(wid)
            }
        }
        for win in windowTracker.windows where seen.insert(win.windowID).inserted {
            prioritizedIDs.append(win.windowID)
        }
        for stage in stageManager.stages {
            for wid in stage.windows where seen.insert(wid).inserted {
                prioritizedIDs.append(wid)
            }
        }
        guard !prioritizedIDs.isEmpty else {
            resources.setThumbnailPrewarmTask(nil)
            return
        }
        let provider = windowThumbnailProvider
        let maxSize = switcherController.thumbnailMaxSize
        let task = Task(priority: .utility) { [weak resources] in
            await provider.prewarmThumbnails(windowIDs: prioritizedIDs, maxSize: maxSize)
            resources?.setThumbnailPrewarmTask(nil)
        }
        resources.setThumbnailPrewarmTask(task)
    }

    public func shutdown() {
        let wasStarted = isStarted
        isStarted = false
        isShutDown = true
        workspaceAutoSaveTask?.cancel()
        workspaceAutoSaveTask = nil
        if wasStarted {
            flushPendingWorkspaceLayoutSave()
        } else {
            workspaceLayoutSaveDebounceTask?.cancel()
            workspaceLayoutSaveDebounceTask = nil
        }
        stageStore.flushPendingWrites()
        stashJournal.flushPendingWrites()
        autoRetileTask?.cancel()
        autoRetileTask = nil
        stageModeTransitionTask?.cancel()
        stageModeTransitionTask = nil
        stageActivationLayoutTask?.cancel()
        stageActivationLayoutTask = nil
        postSwitchLayoutSettleTask?.cancel()
        postSwitchLayoutSettleTask = nil
        for (_, task) in deferredReisolationTasksByPID {
            task.cancel()
        }
        deferredReisolationTasksByPID.removeAll()
        deferredReisolationTokensByPID.removeAll()
        for (_, task) in postUnhideOverlayConcealTasksByPID {
            task.cancel()
        }
        postUnhideOverlayConcealTasksByPID.removeAll()
        postUnhideOverlayConcealTokensByPID.removeAll()
        overlayConcealedOriginalFramesByWindowID.removeAll()
        for (_, task) in tabStackDeclinedHideRetryTasksByPID {
            task.cancel()
        }
        tabStackDeclinedHideRetryTasksByPID.removeAll()
        tabStackDeclinedHideRetryEpochByPID.removeAll()
        tabStackPendingUnminimizeWindowIDs.removeAll()
        tabStackInFlightMinimizeWindowIDs.removeAll()
        lastObservedFrontmostPID = 0
        lastObservedFrontmostBundleID = nil
        lastFinderActiveUptime = 0
        deletedStageUndoStack.removeAll()
        cachedOnScreenWindowIDsSnapshot = nil
        retainedAlphaZeroTabWindowIDs.removeAll()
        windowStageAssignmentsTask?.cancel()
        windowStageAssignmentsTask = nil
        exposureRecoveryTask?.cancel()
        exposureRecoveryTask = nil
        wakeUnlockWindowReconcileTask?.cancel()
        wakeUnlockWindowReconcileTask = nil
        postAnimationRaiseTask?.cancel()
        postAnimationRaiseTask = nil
        postAnimationRaiseEpoch &+= 1
        postSamePIDMinimizeFocusTask?.cancel()
        postSamePIDMinimizeFocusTask = nil
        postSamePIDMinimizeFocusEpoch &+= 1
        lastRequestedFrameByWindowID.removeAll()
        observedConstrainedFrameByWindowID.removeAll()
        lastDirectConstrainedWriteUptimeByWindowID.removeAll()
        unclampedTabContentFrameByWindowID.removeAll()
        nativeStackHoverTask?.cancel()
        nativeStackHoverTask = nil
        nativeStackHoverTargetWindowID = nil
        nativeStackHoverReadyTargetWindowID = nil
        nativeStackHoverCompletedTargetWindowID = nil
        liveContainerDragFrameTask?.cancel()
        liveContainerDragFrameTask = nil
        activePresetContainerDrag = nil
        pendingContainerDragFrames.removeAll()
        lastObservedWindowFrameByID.removeAll()
        focusedTabTitleSyncTask?.cancel()
        focusedTabTitleSyncTask = nil
        managedWindowDriftConvergenceTask?.cancel()
        managedWindowDriftConvergenceTask = nil
        managedWindowFollowUpProbeTask?.cancel()
        managedWindowFollowUpProbeTask = nil
        attachedSubwindowCloseWatcherToken = UUID()
        attachedSubwindowCloseWatcherTask?.cancel()
        attachedSubwindowCloseWatcherTask = nil
        materializedRescueRetileTask?.cancel()
        materializedRescueRetileTask = nil
        pendingMaterializedRescueStageIDs.removeAll()
        pendingMaterializedRescueShouldActivateFocus = false
        attachedSubwindowFallbackByWindowID.removeAll()
        managedPaneTargetsByWindowID.removeAll()
        rebalancedAttachedSubwindowFailureCountBySignature.removeAll()
        completedAttachedSubwindowRebalances.removeAll()
        inFlightSubwindowRebalanceWindowIDs.removeAll()
        activeManagedPaneTransitionTokenByWindowID.removeAll()
        isPerformingManagedWindowDriftConvergence = false
        hasPendingPostConvergenceRecheck = false
        exhaustedStandaloneOverflowSnapByWindowID.removeAll()
        provenConvergedPaneSizeByWindowID.removeAll()
        standaloneUnderflowSnapAttemptsByWindowID.removeAll()
        exhaustedStandaloneUnderflowSnapByWindowID.removeAll()
        postSubwindowCloseRestoreUntilByWindowID.removeAll()
        postSubwindowCloseRestoreAttemptsByWindowID.removeAll()
        simulateLiveAXConstrainedFrameReconciliationForTesting = false
        independentManagedWindowIDsLock.withLock { $0.removeAll() }
        suppressAttachedSubwindowRebalance = false
        multiDisplayUndoSnapshotOrder.removeAll()
        initialNativeSplitRatioByPairID.removeAll()
        resources.cleanup()
        appTerminationCancellable?.cancel()
        appTerminationCancellable = nil
        if let observer = appUnhideObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appUnhideObserver = nil
        }
        if let observer = appHideObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appHideObserver = nil
        }
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
        if let observer = activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            activeSpaceObserver = nil
        }
        if let observer = willPowerOffObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            willPowerOffObserver = nil
        }
        for observer in workspaceSystemWakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceSystemWakeObservers.removeAll()
        for observer in distributedWakeObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        distributedWakeObservers.removeAll()
        for observer in symbolicHotKeyCacheObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        symbolicHotKeyCacheObservers.removeAll()
        if let observer = dailyRhythmClockObserver {
            NotificationCenter.default.removeObserver(observer)
            dailyRhythmClockObserver = nil
        }
        dailyRhythmSleepWakeTask?.cancel()
        dailyRhythmSleepWakeTask = nil
        hotkeyRouter.setPreFilterHandler(nil)
        hotkeyRouter.stop()
        mainThreadHeartbeat.stop()
        if wasStarted {
            symbolicHotKeyGuard.restoreAll()
            symbolicHotKeyGuard.ensureGuaranteedHotKeysEnabled()
        }
        rawTrackpadGestureMonitor.stop()
        systemTrackpadGestureMonitor.stop()
        multitouchWatcher.stop()
        _ = dragCoordinator.cancelActiveDragIfNeeded()

        continuityCoordinator.stop()
        preSleepGate.stop()
        stageSleepWakeGate.stop()
        FocusedElementRoleCache.shared.reset()
        tileAnimator.cancelAll()
        animationMailbox.close()
        for task in tabStackDeferredResyncTasksByPID.values {
            task.cancel()
        }
        tabStackDeferredResyncTasksByPID.removeAll()
        tabStackDeferredResyncTokensByPID.removeAll()
        Task { [writer = animationWindowWriter] in
            await writer.stop()
        }

        if wasStarted {
            if isSystemPoweringOff {
                stageManager.suspendWithoutRestoring(restorePreParkedFrames: false)
            } else if preferencesStore.quitBehavior == .restoreAllWindows {
                liveWindowVisibilityController.setSynchronousRestoreMode(true)
                liveWindowFrameParker.setSynchronousRestoreMode(true)
                restoreAllTabStackHiddenWindows(synchronous: true, includeRetainedMinimized: true)
                stageManager.shutdownCleanly()
                if runtimeConfiguration.orderPanelsOnScreen {
                    restoreSavedNativeFramesSynchronouslyOnQuit()
                }
            } else {
                liveWindowFrameParker.setSynchronousRestoreMode(true)
                restoreAllTabStackHiddenWindows(synchronous: true, includeRetainedMinimized: false, includeRetainedParked: true)
                stageManager.suspendWithoutRestoring(restorePreParkedFrames: true)
            }
        }
        Task { [tracker = windowTracker] in
            await tracker.stop()
        }
        axThreadRegistry.shutdownAll()

        nativeSpaceCoordinator.stopObserving()
        inputResponsivenessMonitor.stop()
        desktopExposureMonitor.stopMonitoring()
        permissionsManager.stopMonitoring()
        notificationBadgeMonitor.stop()
        nativeTabGroupStripOverlayController.teardown()
        accessibilityPermissionFlowController.teardown()
        foregroundCommandArbiter.dismissAll()

        snapOverlayController.teardown()
        tileToastController.teardown()
        windowHighlightOverlayController.teardown()
        menuBarHoverTooltipPresenter.teardown()
        CompactHoverTooltipController.shared.dismiss()
        bspInsertionOverlayController.teardown()
        bspResizeGhostOverlayController.teardown()
        bspResizeOverlayController.teardown()
        tabStackThumbnailPrewarmTask?.cancel()
        tabStackThumbnailPrewarmTask = nil
        overviewFloatingDockTask?.cancel()
        overviewFloatingDockTask = nil
        pendingOverviewFloatingSelection = nil
        hasPendingOverviewDockedTabFocus = false
        hasUnfinishedPostAnimationFocusActivation = false
        presetPaneTabOverlayController.teardown()
        stageTransitionCurtainController.teardown()
        tabStackOverviewController.teardown()
        tabStackDropOverlayController.teardown()
        displayIdentifyOverlayController.teardown()
        snapWheelController.teardown()
        switcherController.teardown()
        stagesBarController.teardown()
        aiStagingPanelController.teardown()
        windowBehaviorPopoverController.teardown()
        windowStagesPickerController.teardown()
        workspaceRestoreHUDController.teardown()
        disconnectedDisplayReminderController.teardown()
        releaseUpdateCoordinator.stopAutomaticScheduling()
        updateReminderController.teardown()
        dailyRhythmManager.shutdown()
        displayControlCoordinator.shutdown()
        focusIntelligenceCoordinator.shutdown()
        smartContextTriggerCoordinator.shutdown()
        extensionsCoordinator.shutdown()
        if runtimeConfiguration.orderPanelsOnScreen {
            singleWindowRemoteManager.shutdownWithBoundedCleanup(timeoutSeconds: 1.2)
        } else {
            singleWindowRemoteManager.shutdown()
        }
        circadianWarmTintOverlayController.hide()
        eyeCareBorderOverlayController.hide()
        dailyRhythmOverlayController.dismiss()
        windDownCardController.dismiss()
        morningHandoffController.dismiss()
        snapWheelEditorPresenter.close()
        menuBarManager.teardown()
        settingsWindowController.teardown()
        onboardingWindowController.teardown()

        singleInstanceCoordinator.release()
        cliSocketServer.stopListening()
        OpenStageAppIntentsRegistry.shared.unregister(self)
        OpenStageLog.flushDiagnosticLog()
        OpenStageLog.app.info("OpenStage AppContainer shut down.")
    }

    // MARK: - M5 System Actions (Rescue, Diagnostic Log, Restart)

    public struct WindowRescueReport: Sendable, Equatable {
        public let restoredStashCount: Int
        public let restoredTabStackCount: Int
        public let unparkedFrameCount: Int
        public let unhiddenAppCount: Int

        public var totalRescued: Int {
            restoredStashCount + restoredTabStackCount + unparkedFrameCount + unhiddenAppCount
        }
    }

    @discardableResult
    public func rescueAllWindows() -> WindowRescueReport {
        stashJournal.flushPendingWrites()
        liveWindowVisibilityController.setSynchronousRestoreMode(true)
        liveWindowFrameParker.setSynchronousRestoreMode(true)
        defer {
            stashJournal.flushPendingWrites()
            liveWindowVisibilityController.setSynchronousRestoreMode(false)
            liveWindowFrameParker.setSynchronousRestoreMode(false)
        }

        let stashResult = (try? windowSpaceStash.restoreAllStashedWindows(fallbackTargetSpaceID: nil))
        let restoredStashCount = stashResult?.restoredWindowIDs.count ?? 0

        let hiddenTabIDs = Array(tabStackHiddenWindowIDs.union(retainedAlphaZeroTabWindowIDs))
        var restoredTabStackCount = 0
        for wid in hiddenTabIDs {
            _ = nextTabStackVisibilityEpoch(for: wid)
            if windowSpaceBridge.setWindowAlpha(1.0, for: wid) {
                restoredTabStackCount += 1
            }
        }

        var unhiddenPIDs: Set<pid_t> = []
        var failedMinimizedTabWindowIDs = Set<WindowID>()
        var parkedBatchToRestore: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)] = []
        var seenParkedRestoreIDs = Set<WindowID>()
        let parkedCandidateIDs = tabStackParkedWindowIDs
            .union(retainedParkedTabWindowIDs)
            .union(Set(tabStackParkedOriginalFramesByWindowID.keys))
        for wid in parkedCandidateIDs {
            if let pid = resolvePIDForTabWindow(wid),
               pid > 0,
               let orig = tabStackParkedOriginalFramesByWindowID[wid],
               seenParkedRestoreIDs.insert(wid).inserted {
                parkedBatchToRestore.append((windowID: wid, pid: pid, originalFrame: orig))
            }
        }
        for persisted in (try? stashJournal.pendingParkedTabEntries()) ?? [] {
            if persisted.pid > 0, seenParkedRestoreIDs.insert(persisted.windowID).inserted {
                parkedBatchToRestore.append((windowID: persisted.windowID, pid: persisted.pid, originalFrame: persisted.originalFrame))
            }
        }
        if !parkedBatchToRestore.isEmpty {
            let parkedResults = liveWindowFrameParker.restoreFramesBatchSynchronously(
                parkedBatchToRestore,
                totalTimeout: .milliseconds(600)
            )
            let restoredParkedIDs = parkedResults.compactMap { $0.value ? $0.key : nil }
            let failedParkedItems = parkedBatchToRestore.filter { parkedResults[$0.windowID] != true }
            restoredTabStackCount += restoredParkedIDs.count
            if !restoredParkedIDs.isEmpty {
                try? stashJournal.removeRestoredParkedTabWindows(restoredParkedIDs)
            }
            tabStackParkedWindowIDs.removeAll()
            retainedParkedTabWindowIDs.removeAll()
            tabStackParkedOriginalFramesByWindowID.removeAll()
            for item in failedParkedItems {
                tabStackParkedWindowIDs.insert(item.windowID)
                tabStackParkedOriginalFramesByWindowID[item.windowID] = item.originalFrame
            }
        } else {
            tabStackParkedWindowIDs.removeAll()
            retainedParkedTabWindowIDs.removeAll()
            tabStackParkedOriginalFramesByWindowID.removeAll()
        }
        tabStackCoveredBehindWindowIDs.removeAll()

        if isTabStackSIPFallbackEnabled {
            let driver = resolvedTabStackVisibilityDriver()
            for pid in tabStackAppHiddenPIDs where pid > 0 {
                if driver.unhideApplication(pid: pid) {
                    unhiddenPIDs.insert(pid)
                    restoredTabStackCount += 1
                }
            }
            if !unhiddenPIDs.isEmpty {
                windowTracker.markApplicationsUnhidden(pids: unhiddenPIDs)
            }
            let minimizedIDs = Array(
                tabStackMinimizedWindowIDs
                    .union(retainedMinimizedTabWindowIDs)
                    .union(tabStackPendingUnminimizeWindowIDs)
            )
            var batchToUnminimize: [(windowID: WindowID, pid: pid_t)] = []
            for wid in minimizedIDs {
                _ = nextTabStackVisibilityEpoch(for: wid)
                if let pid = resolvePIDForTabWindow(wid), pid > 0 {
                    batchToUnminimize.append((windowID: wid, pid: pid))
                }
            }
            let succeededMinimizedIDs = unminimizeTabStackWindowsBatchSynchronously(
                batchToUnminimize,
                totalTimeout: .milliseconds(600)
            )
            restoredTabStackCount += succeededMinimizedIDs.count
            for item in batchToUnminimize where !succeededMinimizedIDs.contains(item.windowID) {
                failedMinimizedTabWindowIDs.insert(item.windowID)
            }
        }

        for (_, task) in tabStackDeclinedHideRetryTasksByPID {
            task.cancel()
        }
        tabStackDeclinedHideRetryTasksByPID.removeAll()
        tabStackDeclinedHideRetryEpochByPID.removeAll()
        tabStackHiddenWindowIDs.removeAll()
        retainedAlphaZeroTabWindowIDs.removeAll()
        tabStackAppHiddenWindowIDs.removeAll()
        tabStackAppHiddenPIDs.removeAll()
        if failedMinimizedTabWindowIDs.isEmpty {
            tabStackMinimizedWindowIDs.removeAll()
            retainedMinimizedTabWindowIDs.removeAll()
            tabStackPendingUnminimizeWindowIDs.removeAll()
        } else {
            tabStackMinimizedWindowIDs.formIntersection(failedMinimizedTabWindowIDs)
            retainedMinimizedTabWindowIDs.formIntersection(failedMinimizedTabWindowIDs)
            tabStackPendingUnminimizeWindowIDs.formIntersection(failedMinimizedTabWindowIDs)
        }
        tabStackInFlightMinimizeWindowIDs.removeAll()
        lastTabStackMinimizeUptimeByWindowID.removeAll()
        lastTabStackUnminimizeUptimeByWindowID.removeAll()
        recentImplicitTabActivationUptimesByPaneID.removeAll()
        implicitTabActivationSuppressedUntilByPaneID.removeAll()
        restoreSavedNativeFramesSynchronouslyOnQuit()

        let excludedBundles = Set(popupApps.allBundleIDs()).union(stageExcludedApps.allBundleIDs())
        let normalizedSelfBundleID = Bundle.main.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let monitors = monitorManager.connectedMonitors()
        let displayBounds = monitors.map(\.frame)
        let primaryVisible = (monitors.first(where: \.isMain) ?? monitors.first)?.visibleFrame
            ?? CGRect(x: 80, y: 80, width: 1000, height: 700)

        var unminiaturizeBatch: [(windowID: WindowID, fallbackOriginalFrame: PersistedRect?)] = []
        var unparkBatch: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect)] = []
        for tracked in windowTracker.windows {
            if let bid = tracked.bundleIdentifier?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !bid.isEmpty,
               excludedBundles.contains(bid) || bid == normalizedSelfBundleID {
                continue
            }
            _ = windowSpaceBridge.setWindowAlpha(1.0, for: tracked.windowID)
            if tracked.isMinimized || liveWindowVisibilityController.isPIDHiddenByOpenStage(tracked.pid) {
                if tracked.pid > 0, !unhiddenPIDs.contains(tracked.pid) {
                    _ = NSRunningApplication(processIdentifier: tracked.pid)?.unhide()
                    unhiddenPIDs.insert(tracked.pid)
                }
                unminiaturizeBatch.append((windowID: tracked.windowID, fallbackOriginalFrame: nil))
            }
            if tracked.isFullscreen { continue }
            let isCornerParked = !displayBounds.isEmpty
                && liveWindowFrameParker.isFrameCornerParked(tracked.frame, in: displayBounds)
            let isCompletelyOffscreen = !displayBounds.isEmpty
                && !displayBounds.contains(where: { $0.intersects(tracked.frame) })
            if isCornerParked || isCompletelyOffscreen {
                let width = max(480, min(tracked.frame.width > 120 ? tracked.frame.width : 840, primaryVisible.width * 0.8))
                let height = max(360, min(tracked.frame.height > 120 ? tracked.frame.height : 620, primaryVisible.height * 0.8))
                let safeRect = PersistedRect(
                    x: primaryVisible.midX - width / 2.0,
                    y: primaryVisible.midY - height / 2.0,
                    width: width,
                    height: height
                )
                unparkBatch.append((windowID: tracked.windowID, pid: tracked.pid, originalFrame: safeRect))
            }
        }

        if !unminiaturizeBatch.isEmpty {
            _ = liveWindowVisibilityController.unminiaturizeBatchSynchronously(
                unminiaturizeBatch,
                totalTimeout: .milliseconds(600)
            )
        }
        var unparkedFrameCount = 0
        if !unparkBatch.isEmpty {
            let unparkResults = liveWindowFrameParker.restoreFramesBatchSynchronously(
                unparkBatch,
                totalTimeout: .milliseconds(600)
            )
            unparkedFrameCount = unparkResults.values.filter { $0 }.count
        }

        menuBarManager.refresh()
        stagesBarController.rebuildCards()
        OpenStageLog.app.info(
            "Rescued windows (stash=\(restoredStashCount), tabStack=\(restoredTabStackCount), unparked=\(unparkedFrameCount), unhiddenApps=\(unhiddenPIDs.count))."
        )
        OpenStageLog.flushDiagnosticLog()
        return WindowRescueReport(
            restoredStashCount: restoredStashCount,
            restoredTabStackCount: restoredTabStackCount,
            unparkedFrameCount: unparkedFrameCount,
            unhiddenAppCount: unhiddenPIDs.count
        )
    }

    public func revealDiagnosticLog() {
        OpenStageLog.flushDiagnosticLog()
        revealDiagnosticLogHandler(OpenStageLog.diagnosticLogFileURL)
    }

    public func restartApplication() {
        OpenStageLog.app.info("Restarting OpenStage on user request.")
        OpenStageLog.flushDiagnosticLog()
        let launchURL = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleURL
            : (Bundle.main.executableURL ?? Bundle.main.bundleURL)
        shutdown()
        relaunchHandler(launchURL)
        terminateHandler()
    }

    public func syncExcludedDiagnosticLogTitles() {
        let excludedBundles = Set(popupApps.allBundleIDs()).union(stageExcludedApps.allBundleIDs())
        let excludedTitles = Set(windowTracker.windows
            .filter { win in
                guard let bid = win.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      !bid.isEmpty else { return false }
                return excludedBundles.contains(bid)
            }
            .map(\.title))
        OpenStageLog.updateExcludedWindowTitles(excludedTitles)
    }

    func hasRecentSystemChromeActivationClick(within windowSeconds: TimeInterval = 2.0) -> Bool {
        systemChromeClickTracker.hasRecentSystemChromeClick(within: windowSeconds)
    }

    func clearRecentSystemChromeActivationClick() {
        systemChromeClickTracker.clearRecentSystemChromeClick()
    }

    @discardableResult
    func recordObservedPointerClickForSystemChrome(
        atCGPoint cgPoint: CGPoint,
        isDown: Bool,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        windowServerWindows: [SystemChromeClickTracker.WindowServerEntry]? = nil
    ) -> Bool {
        let monitors = monitorManager.connectedMonitors()
        if !monitors.isEmpty {
            systemChromeClickTracker.updateMonitors(monitors)
        }
        let fullscreenNow = isAnyDisplayOrFocusedWindowInNativeFullscreen()
        systemChromeClickTracker.setNativeFullscreenActive(fullscreenNow)
        let hitSystemChrome: Bool
        if switcherController.isShowing || snapWheelController.isShowing {
            hitSystemChrome = false
        } else {
            let resolvedWindows: [SystemChromeClickTracker.WindowServerEntry]
            if let windowServerWindows {
                resolvedWindows = windowServerWindows
            } else if NSApp != nil {
                resolvedWindows = Self.captureOnScreenSystemChromeEntries()
            } else {
                resolvedWindows = []
            }
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let cachedMonitors = monitors.map {
                SystemChromeClickTracker.CachedMonitor(frame: $0.frame, safeArea: $0.safeAreaFrame)
            }
            hitSystemChrome = SystemChromeClickTracker.isWindowServerSystemChromeHit(
                cgPoint,
                windows: resolvedWindows,
                selfPID: selfPID,
                monitors: cachedMonitors,
                isNativeFullscreenActive: fullscreenNow
            )
        }
        if isDown && !hitSystemChrome && isStarted && !isShutDown
            && !desktopExposureMonitor.isExposureActive
            && !switcherController.isShowing
            && !snapWheelController.isShowing
            && notificationBadgeMonitor.hasVisibleBadges {
            acknowledgeFrontmostWindowBadgeIfClicked(atCGPoint: cgPoint)
        }
        return systemChromeClickTracker.recordResolvedClick(
            atCGPoint: cgPoint,
            isDown: isDown,
            isWindowServerSystemChrome: hitSystemChrome,
            uptime: uptime
        )
    }

    private func acknowledgeFrontmostWindowBadgeIfClicked(atCGPoint cgPoint: CGPoint) {
        if presetPaneTabOverlayController.activeModels.values.contains(where: { $0.cgTabBarFrame.contains(cgPoint) }) {
            return
        }
        let frontmostPID: pid_t? = lastObservedFrontmostPID > 0
            ? lastObservedFrontmostPID
            : (NSApp != nil ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil)
        guard let frontmostPID, frontmostPID > 0 else {
            return
        }
        var inactiveTabIDs: Set<WindowID>?
        for win in windowTracker.windows
        where win.pid == frontmostPID
            && !win.isMinimized
            && !win.isHiddenByApp
            && !tabStackHiddenWindowIDs.contains(win.windowID)
            && win.frame.contains(cgPoint) {
            let resolvedInactiveTabIDs: Set<WindowID>
            if let cached = inactiveTabIDs {
                resolvedInactiveTabIDs = cached
            } else {
                let fresh = collectActiveMonitorTabStackVisibilitySets().inactive
                inactiveTabIDs = fresh
                resolvedInactiveTabIDs = fresh
            }
            guard !resolvedInactiveTabIDs.contains(win.windowID) else {
                continue
            }
            let isInVisibleStage = stageManager.stages.contains { stage in
                stageManager.isStageVisibleOnAnyDisplay(stage.id)
                    && stage.windows.contains(win.windowID)
                    && stageManager.isWindowCurrentlyVisibleInStage(win.windowID, stageID: stage.id)
            }
            guard isInVisibleStage else { continue }
            guard let bundleID = win.bundleIdentifier ?? resolveBundleIdentifierForTabWindow(win.windowID),
                  notificationBadgeMonitor.badgeLabel(forBundleIdentifier: bundleID) != nil else {
                continue
            }
            guard !stageManager.hasActiveOrRecentOverlayWindow(forPID: frontmostPID) else {
                return
            }
            acknowledgeNotificationBadgeIfViewed(forBundleIdentifier: bundleID)
            break
        }
    }

    internal nonisolated static func captureOnScreenSystemChromeEntries() -> [SystemChromeClickTracker.WindowServerEntry] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info -> SystemChromeClickTracker.WindowServerEntry? in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 20, layer < 1000,
                  let pidVal = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pidVal > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                return nil
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let ownerName = info[kCGWindowOwnerName as String] as? String
            let ownerBundleID = LiveRunningApplicationProvider.cachedBundleIdentifier(forPID: pid_t(pidVal))
            return SystemChromeClickTracker.WindowServerEntry(
                ownerPID: pid_t(pidVal),
                layer: layer,
                bounds: bounds,
                alpha: alpha,
                ownerName: ownerName,
                ownerBundleID: ownerBundleID
            )
        }
    }

    internal nonisolated static func captureLiveWindowFrame(windowID: UInt32) -> CGRect? {
        guard windowID > 0,
              let list = CGWindowListCopyWindowInfo(
                  [.optionIncludingWindow],
                  CGWindowID(windowID)
              ) as? [[String: Any]],
              let info = list.first,
              let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              bounds.width > 0,
              bounds.height > 0 else {
            return nil
        }
        return bounds
    }

    internal nonisolated static func captureOnScreenFrontToBackCandidates() -> [(windowID: WindowID, pid: pid_t, frame: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info -> (windowID: WindowID, pid: pid_t, frame: CGRect)? in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0,
                  let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num > 0,
                  let pidVal = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pidVal > 0,
                  pidVal != selfPID,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 80,
                  bounds.height >= 60 else {
                return nil
            }
            return (windowID: WindowID(num), pid: pid_t(pidVal), frame: bounds)
        }
    }

    internal nonisolated static func captureOnScreenFrontToBackWindowIDs() -> [WindowID] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info -> WindowID? in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0,
                  let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num > 0 else {
                return nil
            }
            return WindowID(num)
        }
    }

    internal nonisolated static func captureOnScreenLayerZeroSubwindows() -> [WindowServerSubwindowEntry] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info -> WindowServerSubwindowEntry? in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0,
                  let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num > 0,
                  let pidVal = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pidVal > 0,
                  pidVal != selfPID,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 120,
                  bounds.height >= 120 else {
                return nil
            }
            return WindowServerSubwindowEntry(
                windowID: WindowID(num),
                ownerPID: pid_t(pidVal),
                frame: bounds,
                layer: layer,
                isOnScreen: true
            )
        }
    }

    internal nonisolated static func checkWindowExistsInWindowServer(
        windowID: WindowID,
        ownerPID: pid_t
    ) -> Bool {
        guard windowID.rawValue > 0,
              let list = CGWindowListCopyWindowInfo(
                  [.optionIncludingWindow],
                  CGWindowID(windowID.rawValue)
              ) as? [[String: Any]] else {
            return false
        }
        return list.contains { info in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let pidVal = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            guard layer == 0,
                  num == windowID.rawValue,
                  (ownerPID <= 0 || pid_t(pidVal) == ownerPID),
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                return false
            }
            return bounds.width >= 120 && bounds.height >= 120
        }
    }

    internal nonisolated static func postTargetedHorizontalSplitterDrag(
        pid: pid_t,
        windowID: WindowID,
        windowCGFrame: CGRect,
        fromLeadingX: CGFloat,
        toLeadingX: CGFloat
    ) async -> Bool {
        guard pid > 0,
              windowID.rawValue > 0,
              AXIsProcessTrusted(),
              windowCGFrame.width >= 600,
              windowCGFrame.height >= 240,
              abs(fromLeadingX - toLeadingX) >= 16,
              fromLeadingX > 80,
              fromLeadingX < windowCGFrame.width - 80,
              toLeadingX > 80,
              toLeadingX < windowCGFrame.width - 80,
              let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        let localY = round(windowCGFrame.height * 0.5)
        guard let downEvent = makeTargetedWindowMouseEvent(
            source: source,
            type: .leftMouseDown,
            windowID: windowID,
            windowCGFrame: windowCGFrame,
            localTopLeftPoint: CGPoint(x: fromLeadingX, y: localY),
            deltaX: 0,
            clickState: 1
        ) else {
            return false
        }
        downEvent.postToPid(pid)

        let steps = 4
        var previousX = fromLeadingX
        var lastPostedX = fromLeadingX
        var wasCancelled = false
        for step in 1...steps {
            try? await Task.sleep(for: .milliseconds(6))
            if Task.isCancelled {
                wasCancelled = true
                break
            }
            let progress = CGFloat(step) / CGFloat(steps)
            let nextX = round(fromLeadingX + (toLeadingX - fromLeadingX) * progress)
            let deltaX = Int64(round(nextX - previousX))
            previousX = nextX
            if let dragEvent = makeTargetedWindowMouseEvent(
                source: source,
                type: .leftMouseDragged,
                windowID: windowID,
                windowCGFrame: windowCGFrame,
                localTopLeftPoint: CGPoint(x: nextX, y: localY),
                deltaX: deltaX,
                clickState: 1
            ) {
                dragEvent.postToPid(pid)
                lastPostedX = nextX
            }
        }

        if !wasCancelled {
            try? await Task.sleep(for: .milliseconds(6))
            if Task.isCancelled {
                wasCancelled = true
            }
        }
        let releaseX = wasCancelled ? lastPostedX : toLeadingX
        if let upEvent = makeTargetedWindowMouseEvent(
            source: source,
            type: .leftMouseUp,
            windowID: windowID,
            windowCGFrame: windowCGFrame,
            localTopLeftPoint: CGPoint(x: releaseX, y: localY),
            deltaX: 0,
            clickState: 1
        ) {
            upEvent.postToPid(pid)
        }
        return !wasCancelled && !Task.isCancelled
    }

    private nonisolated static func makeTargetedWindowMouseEvent(
        source: CGEventSource,
        type: CGEventType,
        windowID: WindowID,
        windowCGFrame: CGRect,
        localTopLeftPoint: CGPoint,
        deltaX: Int64,
        clickState: Int64
    ) -> CGEvent? {
        let screenPoint = CGPoint(
            x: windowCGFrame.minX + localTopLeftPoint.x,
            y: windowCGFrame.minY + localTopLeftPoint.y
        )
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: screenPoint,
            mouseButton: .left
        ) else {
            return nil
        }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        event.setIntegerValueField(.mouseEventDeltaX, value: deltaX)
        if let windowNumberField = CGEventField(rawValue: 51) {
            event.setIntegerValueField(windowNumberField, value: Int64(windowID.rawValue))
        }
        if let underMouseWindowField = CGEventField(rawValue: 91) {
            event.setIntegerValueField(underMouseWindowField, value: Int64(windowID.rawValue))
        }
        // Patch SLSEventRecord window-local float32 coordinates (bytes 44..<52) so AppKit/Qt
        // resolves exact locationInWindow via postToPid without moving the physical cursor.
        guard let cfData = event.data else {
            return event
        }
        var data = cfData as Data
        guard data.count >= 52 else {
            return event
        }
        var bx = Float32(localTopLeftPoint.x).bitPattern.bigEndian
        var by = Float32(localTopLeftPoint.y).bitPattern.bigEndian
        withUnsafeBytes(of: &bx) { data.replaceSubrange(44..<48, with: $0) }
        withUnsafeBytes(of: &by) { data.replaceSubrange(48..<52, with: $0) }
        return CGEvent(withDataAllocator: nil, data: data as CFData) ?? event
    }
}
