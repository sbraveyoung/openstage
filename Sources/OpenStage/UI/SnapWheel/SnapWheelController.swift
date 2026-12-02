import AppKit
import Combine
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI

/// Action execution boundary for `SnapWheelController`, decoupling `SnapEngine`/`WindowFrameApplying`,
/// `ActionDispatching`, and `BentoPreset` application for deterministic testing.
public protocol SnapWheelActionExecuting: Sendable {
    func execute(
        _ target: SnapWheelActionTarget,
        targetWindowID: WindowID?,
        monitor: MonitorSnapshot?
    ) async -> Bool
}

/// Live executor routing SnapWheel selections to `SnapEngine` + `WindowFrameApplying`,
/// `ActionDispatching`, and `TabbedLayoutPresetStore` / `StageManager` Bento hooks.
public final class LiveSnapWheelActionExecutor: SnapWheelActionExecuting, @unchecked Sendable {
    public let snapEngine: SnapEngine
    public let windowAccessibility: any WindowFrameApplying
    public let actionDispatcher: any ActionDispatching
    public let presetStore: TabbedLayoutPresetStore?
    private let onApplyBentoPreset: (@Sendable (UUID, MonitorSnapshot?) async -> Bool)?
    private let onSnapZone: (@Sendable (SnapZone, WindowID?, MonitorSnapshot?) async -> Bool)?
    private let onMoveWindowToStage: (@Sendable (StageID, WindowID?) async -> Bool)?
    private let onSwitchStage: (@Sendable (StageID) async -> Bool)?
    private let onRunUserAction: (@Sendable (UUID) async -> Bool)?
    private let onMoveWindowInTabStack: (@Sendable (TabStackDirection, WindowID?, MonitorSnapshot?) async -> Bool)?
    private let onTogglePaneZoom: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)?
    private let onToggleNativeFullscreen: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)?
    private let onMoveWindowToDisplay: (@Sendable (String, WindowID?) async -> Bool)?
    private let onOpenWindowBehavior: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)?
    private let onOpenWindowStagesPicker: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)?

    public init(
        snapEngine: SnapEngine = SnapEngine(),
        windowAccessibility: any WindowFrameApplying,
        actionDispatcher: any ActionDispatching,
        presetStore: TabbedLayoutPresetStore? = nil,
        onApplyBentoPreset: (@Sendable (UUID, MonitorSnapshot?) async -> Bool)? = nil,
        onSnapZone: (@Sendable (SnapZone, WindowID?, MonitorSnapshot?) async -> Bool)? = nil,
        onMoveWindowToStage: (@Sendable (StageID, WindowID?) async -> Bool)? = nil,
        onSwitchStage: (@Sendable (StageID) async -> Bool)? = nil,
        onRunUserAction: (@Sendable (UUID) async -> Bool)? = nil,
        onMoveWindowInTabStack: (@Sendable (TabStackDirection, WindowID?, MonitorSnapshot?) async -> Bool)? = nil,
        onTogglePaneZoom: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)? = nil,
        onToggleNativeFullscreen: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)? = nil,
        onMoveWindowToDisplay: (@Sendable (String, WindowID?) async -> Bool)? = nil,
        onOpenWindowBehavior: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)? = nil,
        onOpenWindowStagesPicker: (@Sendable (WindowID?, MonitorSnapshot?) async -> Bool)? = nil
    ) {
        self.snapEngine = snapEngine
        self.windowAccessibility = windowAccessibility
        self.actionDispatcher = actionDispatcher
        self.presetStore = presetStore
        self.onApplyBentoPreset = onApplyBentoPreset
        self.onSnapZone = onSnapZone
        self.onMoveWindowToStage = onMoveWindowToStage
        self.onSwitchStage = onSwitchStage
        self.onRunUserAction = onRunUserAction
        self.onMoveWindowInTabStack = onMoveWindowInTabStack
        self.onTogglePaneZoom = onTogglePaneZoom
        self.onToggleNativeFullscreen = onToggleNativeFullscreen
        self.onMoveWindowToDisplay = onMoveWindowToDisplay
        self.onOpenWindowBehavior = onOpenWindowBehavior
        self.onOpenWindowStagesPicker = onOpenWindowStagesPicker
    }

    public func execute(
        _ target: SnapWheelActionTarget,
        targetWindowID: WindowID?,
        monitor: MonitorSnapshot?
    ) async -> Bool {
        switch target {
        case let .snapZone(zone):
            if let onSnapZone {
                return await onSnapZone(zone, targetWindowID, monitor)
            }
            guard let targetWindowID, let monitor else {
                // Fallback to shortcut dispatch if no window/monitor context was captured
                actionDispatcher.dispatch(zone.shortcutAction)
                return true
            }
            let frame = snapEngine.targetFrame(for: zone, in: monitor)
            do {
                _ = try await windowAccessibility.applyFrame(frame, to: targetWindowID, animated: true)
                return true
            } catch {
                OpenStageLog.ui.warning("SnapWheel failed to apply snap zone \(zone.rawValue): \(error.localizedDescription)")
                return false
            }

        case let .shortcut(action):
            actionDispatcher.dispatch(action)
            return true

        case let .bentoPreset(presetID, _):
            if let onApplyBentoPreset {
                return await onApplyBentoPreset(presetID, monitor)
            }
            if let presetStore, presetStore.preset(id: presetID) != nil {
                actionDispatcher.dispatch(.setModeBentoBox)
                return true
            }
            return false

        case let .moveToStage(stageID, _):
            if let onMoveWindowToStage {
                return await onMoveWindowToStage(stageID, targetWindowID)
            }
            return false

        case let .switchStage(stageID, _):
            if let onSwitchStage {
                return await onSwitchStage(stageID)
            }
            return false

        case let .userAction(actionID, _):
            if let onRunUserAction {
                return await onRunUserAction(actionID)
            }
            return false

        case let .moveToPane(direction):
            if let onMoveWindowInTabStack {
                return await onMoveWindowInTabStack(direction, targetWindowID, monitor)
            }
            return false

        case .togglePaneZoom:
            if let onTogglePaneZoom {
                return await onTogglePaneZoom(targetWindowID, monitor)
            }
            return false

        case .toggleNativeFullscreen:
            if let onToggleNativeFullscreen {
                return await onToggleNativeFullscreen(targetWindowID, monitor)
            }
            return false

        case let .moveToDisplay(displayKey, _):
            if let onMoveWindowToDisplay {
                return await onMoveWindowToDisplay(displayKey, targetWindowID)
            }
            return false

        case .openWindowBehaviorPopover:
            if let onOpenWindowBehavior {
                return await onOpenWindowBehavior(targetWindowID, monitor)
            }
            return false

        case .openWindowStagesPicker:
            if let onOpenWindowStagesPicker {
                return await onOpenWindowStagesPicker(targetWindowID, monitor)
            }
            return false

        case .submenuOnly:
            return false
        }
    }
}

private struct SnapWheelPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private struct SnapWheelExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private struct SnapWheelEventMonitorBox: @unchecked Sendable {
    let monitor: Any
}

private struct SnapWheelCancellableBox: @unchecked Sendable {
    let cancellable: AnyCancellable
}

private struct SnapWheelObserverBox: @unchecked Sendable {
    let observer: NSObjectProtocol
}

private final class SnapWheelTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: SnapWheelPanelBox?
        var captionPanel: SnapWheelPanelBox?
        var exposureToken: UUID?
        var exposureProvider: SnapWheelExposureBox?
        var exposureTask: Task<Void, Never>?
        var delayedTriggerTask: Task<Void, Never>?
        var eventMonitors: [SnapWheelEventMonitorBox] = []
        var windowTrackerCancellable: SnapWheelCancellableBox?
        var configStoreCancellable: SnapWheelCancellableBox?
        var screenParametersObserver: SnapWheelObserverBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setWindowTrackerCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(SnapWheelCancellableBox.init(cancellable:))
        let old = lock.withLock { state -> SnapWheelCancellableBox? in
            let prev = state.windowTrackerCancellable
            state.windowTrackerCancellable = wrapped
            return prev
        }
        old?.cancellable.cancel()
    }

    func setConfigStoreCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(SnapWheelCancellableBox.init(cancellable:))
        let old = lock.withLock { state -> SnapWheelCancellableBox? in
            let prev = state.configStoreCancellable
            state.configStoreCancellable = wrapped
            return prev
        }
        old?.cancellable.cancel()
    }

    func setScreenParametersObserver(_ observer: NSObjectProtocol?) {
        let wrapped = observer.map(SnapWheelObserverBox.init(observer:))
        let old = lock.withLock { state -> SnapWheelObserverBox? in
            let prev = state.screenParametersObserver
            state.screenParametersObserver = wrapped
            return prev
        }
        if let old {
            NotificationCenter.default.removeObserver(old.observer)
        }
    }

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.panel = panel.map(SnapWheelPanelBox.init(panel:)) }
    }

    func setCaptionPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.captionPanel = panel.map(SnapWheelPanelBox.init(panel:)) }
    }

    func setExposureTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureTask
            state.exposureTask = task
            return prev
        }
        old?.cancel()
    }

    func setDelayedTriggerTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.delayedTriggerTask
            state.delayedTriggerTask = task
            return prev
        }
        old?.cancel()
    }

    func setExposure(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let old = lock.withLock { state -> (UUID?, SnapWheelExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = provider.map(SnapWheelExposureBox.init(provider:))
            return prev
        }
        if let token = old.0 {
            old.1?.provider.removeObserver(token)
        }
    }

    func setEventMonitors(_ monitors: [Any]) {
        let wrapped = monitors.map(SnapWheelEventMonitorBox.init(monitor:))
        let old = lock.withLock { state -> [SnapWheelEventMonitorBox] in
            let prev = state.eventMonitors
            state.eventMonitors = wrapped
            return prev
        }
        if !old.isEmpty {
            Self.removeMonitors(old)
        }
    }

    func takeAll() -> (
        panel: SnapWheelPanelBox?,
        captionPanel: SnapWheelPanelBox?,
        exposureToken: UUID?,
        exposureProvider: SnapWheelExposureBox?,
        exposureTask: Task<Void, Never>?,
        delayedTriggerTask: Task<Void, Never>?,
        eventMonitors: [SnapWheelEventMonitorBox],
        windowTrackerCancellable: SnapWheelCancellableBox?,
        configStoreCancellable: SnapWheelCancellableBox?,
        screenParametersObserver: SnapWheelObserverBox?
    ) {
        lock.withLock { state in
            let captured = (
                state.panel,
                state.captionPanel,
                state.exposureToken,
                state.exposureProvider,
                state.exposureTask,
                state.delayedTriggerTask,
                state.eventMonitors,
                state.windowTrackerCancellable,
                state.configStoreCancellable,
                state.screenParametersObserver
            )
            state = State()
            return captured
        }
    }

    static func removeMonitors(_ boxes: [SnapWheelEventMonitorBox]) {
        guard !boxes.isEmpty else { return }
        if Thread.isMainThread {
            for box in boxes {
                NSEvent.removeMonitor(box.monitor)
            }
        } else {
            Task { @MainActor in
                for box in boxes {
                    NSEvent.removeMonitor(box.monitor)
                }
            }
        }
    }
}

/// Input source currently holding the SnapWheel open when `activeTriggerMode == .hold`.
public enum SnapWheelHoldSource: Sendable, Equatable {
    case none
    case middleMouse
    case rightMouse
    case extraMouse(buttonNumber: Int)
    case keyboard(modifiers: ShortcutModifiers)
}

/// Coordinates the multi-ring glass `SnapWheel` panel, edge clamping, outer-ring anti-misfire
/// trajectory tracking, haptic ticks, live `SnapOverlayController` hover preview, Red Line 4
/// exposure gating, and action dispatch.
@MainActor
@Observable
public final class SnapWheelController {
    public let viewModel: SnapWheelViewModel
    public private(set) var isShowing: Bool = false
    public private(set) var activePanel: LiquidGlassPanel?
    public private(set) var captionPanel: LiquidGlassPanel?
    public private(set) var wheelFrame: CGRect = .zero
    public private(set) var wheelCenterAppKitPoint: CGPoint = .zero
    public private(set) var activeMonitor: MonitorSnapshot?
    public private(set) var targetWindowID: WindowID?
    public private(set) var activeTriggerMode: SnapWheelTriggerMode = .toggle
    public private(set) var activeHoldSource: SnapWheelHoldSource = .none
    public private(set) var selectionState: SnapWheelSelectionState = .deadZone {
        didSet {
            viewModel.selectionState = selectionState
        }
    }

    @ObservationIgnored
    public let configStore: SnapWheelConfigStore
    @ObservationIgnored
    public let snapEngine: SnapEngine
    @ObservationIgnored
    public let snapOverlayController: SnapOverlayController?
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let hapticTicker: SnapWheelHapticTicker
    @ObservationIgnored
    public let symbolLoader: CustomSymbolLoader
    @ObservationIgnored
    public let actionExecutor: any SnapWheelActionExecuting
    @ObservationIgnored
    public let windowTracker: (any WindowTrackingProviding)?

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let now: @Sendable () -> TimeInterval
    @ObservationIgnored
    private let cursorLocationProvider: @MainActor () -> CGPoint
    @ObservationIgnored
    private let pressedMouseButtonsProvider: @MainActor () -> Int
    @ObservationIgnored
    private let modifierFlagsProvider: @MainActor () -> ShortcutModifiers
    @ObservationIgnored
    private var trajectoryGuard = SnapWheelTrajectoryGuard()
    @ObservationIgnored
    public var configurationTransform: (@MainActor (SnapWheelConfiguration) -> SnapWheelConfiguration)?
    @ObservationIgnored
    public var contextConfigurationTransform: (@MainActor (SnapWheelConfiguration, MonitorSnapshot?, WindowID?) -> SnapWheelConfiguration)?
    @ObservationIgnored
    public var tabStackPreviewFrameProvider: (@MainActor (SnapWheelActionTarget, WindowID?, MonitorSnapshot?) -> CGRect?)?
    @ObservationIgnored
    public var spacingOverrideProvider: (@MainActor (MonitorSnapshot) -> DisplaySpacingRule?)?
    @ObservationIgnored
    public var onExecuteUserAction: (@Sendable (UUID) async -> Bool)?
    @ObservationIgnored
    public var onApplyBentoPreset: (@Sendable (UUID) async -> Bool)?
    @ObservationIgnored
    public var windowHitTester: (any WindowHitTesting)?
    @ObservationIgnored
    public var fallbackTargetWindowIDProvider: (@MainActor () -> WindowID?)?
    @ObservationIgnored
    public var targetWindowInfoProvider: (@MainActor (WindowID?) -> SnapDeckTargetWindowInfo?)?
    @ObservationIgnored
    public var onWillShow: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onDidDismiss: (@MainActor () -> Void)?
    @ObservationIgnored
    private let isEventTapActive: @Sendable () -> Bool
    @ObservationIgnored
    private var activePresentedConfiguration: SnapWheelConfiguration?
    @ObservationIgnored
    private var baseAnchorAppKitPoint: CGPoint = .zero
    @ObservationIgnored
    private var shownAtTime: TimeInterval = 0
    @ObservationIgnored
    private var lastDeckHit: SnapDeckHitResult = .background
    @ObservationIgnored
    private var pinnedDeckSubmenuParent: SnapDeckSubmenuParent?
    @ObservationIgnored
    private var lastDeckLocalPoint: CGPoint?
    @ObservationIgnored
    private var deckTileHoverCandidate: (hit: SnapDeckHitResult, enteredAt: TimeInterval)?
    @ObservationIgnored
    private let resources = SnapWheelTeardownResources()

    public static let defaultTitleBarHeight: CGFloat = 38

    @ObservationIgnored
    private var cachedActiveStageZOrder: [WindowID] = []
    @ObservationIgnored
    private var cachedExcludedWindowIDs: Set<WindowID> = []

    private struct MirroredWindowTitleBar: Sendable, Equatable {
        let windowFrame: CGRect
        let titleBarRect: CGRect
    }

    private struct EventTapMirrorState: Sendable {
        var isShowing: Bool = false
        var triggerMode: SnapWheelTriggerMode = .toggle
        var holdSource: SnapWheelHoldSource = .none
        var wheelCenterAppKit: CGPoint = .zero
        var panelFrameAppKit: CGRect = .zero
        var outerHitRadius: CGFloat = 180
        var primaryScreenHeight: CGFloat = 900
        var middleClickTriggerEnabled: Bool = true
        var ctrlOptRightClickTriggerEnabled: Bool = true
        var customTriggers: [SnapWheelTriggerSpec] = []
        /// Visible tracked window title-bar regions ordered top-most first (CG global top-left coordinates)
        /// so `EventTapThread` evaluates `titleBarOnly` with zero AX IPC.
        var visibleWindowTitleBars: [MirroredWindowTitleBar] = []

        func isPointInVisibleTitleBar(_ cgPoint: CGPoint) -> Bool {
            guard let topWindow = visibleWindowTitleBars.first(where: { $0.windowFrame.contains(cgPoint) }) else {
                return false
            }
            return topWindow.titleBarRect.contains(cgPoint)
        }
    }

    @ObservationIgnored
    private let eventTapMirror = OSAllocatedUnfairLock<EventTapMirrorState>(initialState: EventTapMirrorState())

    @ObservationIgnored
    private let moveDrainScheduled = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// Updates cached visible window title-bar rects mirrored to `EventTapThread` without any AX IPC.
    public func updateMirroredWindowTitleBars(
        windows: [TrackedWindow],
        activeStageZOrder: [WindowID]? = nil,
        excludedWindowIDs: Set<WindowID>? = nil
    ) {
        if let activeStageZOrder {
            cachedActiveStageZOrder = activeStageZOrder
        }
        if let excludedWindowIDs {
            cachedExcludedWindowIDs = excludedWindowIDs
        }
        let mirrored = Self.buildMirroredTitleBars(
            windows: windows,
            activeStageZOrder: cachedActiveStageZOrder,
            excludedWindowIDs: cachedExcludedWindowIDs
        )
        eventTapMirror.withLock { $0.visibleWindowTitleBars = mirrored }
    }

    private static func buildMirroredTitleBars(
        windows: [TrackedWindow],
        activeStageZOrder: [WindowID],
        excludedWindowIDs: Set<WindowID>
    ) -> [MirroredWindowTitleBar] {
        let eligible = windows.filter { win in
            !excludedWindowIDs.contains(win.windowID)
                && !win.isMinimized
                && !win.isHiddenByApp
                && win.frame.origin.x.isFinite
                && win.frame.origin.y.isFinite
                && win.frame.width.isFinite
                && win.frame.height.isFinite
                && win.frame.width > 0
                && win.frame.height > 0
        }
        guard !eligible.isEmpty else { return [] }

        var ordered: [TrackedWindow] = []
        ordered.reserveCapacity(eligible.count)
        var seen = Set<WindowID>()

        for win in eligible where win.isFocused {
            if seen.insert(win.windowID).inserted {
                ordered.append(win)
            }
        }
        let byID = Dictionary(eligible.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        for wid in activeStageZOrder.reversed() {
            if let win = byID[wid], seen.insert(wid).inserted {
                ordered.append(win)
            }
        }
        for win in eligible {
            if seen.insert(win.windowID).inserted {
                ordered.append(win)
            }
        }

        return ordered.map { win in
            let titleHeight = min(win.frame.height, defaultTitleBarHeight)
            let titleBarRect = CGRect(
                x: win.frame.minX,
                y: win.frame.minY,
                width: win.frame.width,
                height: titleHeight
            )
            return MirroredWindowTitleBar(windowFrame: win.frame, titleBarRect: titleBarRect)
        }
    }

    /// Refreshes the thread-safe mirror read by `CGEventTap` for mouse trigger interception
    /// and outside-wheel cancel detection.
    public func syncEventTapMirror() {
        let config = configStore.configuration
        let primaryHeight = NSScreen.screens.first?.frame.height ?? activeMonitor?.frame.height ?? 900
        let outerRadius = max(wheelFrame.width, wheelFrame.height) * 0.5 + 16
        let mirroredTitleBars: [MirroredWindowTitleBar]
        if let tracker = windowTracker {
            mirroredTitleBars = Self.buildMirroredTitleBars(
                windows: tracker.windows,
                activeStageZOrder: cachedActiveStageZOrder,
                excludedWindowIDs: cachedExcludedWindowIDs
            )
        } else {
            mirroredTitleBars = eventTapMirror.withLock { $0.visibleWindowTitleBars }
        }
        let state = EventTapMirrorState(
            isShowing: isShowing,
            triggerMode: activeTriggerMode,
            holdSource: activeHoldSource,
            wheelCenterAppKit: wheelCenterAppKitPoint,
            panelFrameAppKit: wheelFrame,
            outerHitRadius: max(120, outerRadius),
            primaryScreenHeight: primaryHeight,
            middleClickTriggerEnabled: config.middleClickTriggerEnabled,
            ctrlOptRightClickTriggerEnabled: config.ctrlOptRightClickTriggerEnabled,
            customTriggers: config.triggers,
            visibleWindowTitleBars: mirroredTitleBars
        )
        eventTapMirror.withLock { $0 = state }
    }

    /// Handles a left mouse down event while the SnapDeck is visible. Clicking outside the panel's
    /// rectangular frame (or clicking its close button) immediately cancels and dismisses it.
    @discardableResult
    public func handleLeftMouseDown(globalAppKitPoint: CGPoint) -> Bool {
        guard isShowing else { return false }
        if !wheelFrame.isEmpty {
            if !wheelFrame.insetBy(dx: -8, dy: -8).contains(globalAppKitPoint) {
                dismiss()
                return true
            }
            let deckLocal = CGPoint(
                x: globalAppKitPoint.x - wheelFrame.minX,
                y: wheelFrame.maxY - globalAppKitPoint.y
            )
            let config = activePresentedConfiguration ?? configStore.configuration
            if SnapDeckLayoutGeometry.hitTest(
                deckLocalPoint: deckLocal,
                configuration: config,
                activeSubmenuParent: viewModel.activeDeckSubmenuParent
            ) == .closeButton {
                dismiss()
                return true
            }
            return false
        }
        let dx = globalAppKitPoint.x - wheelCenterAppKitPoint.x
        let dy = globalAppKitPoint.y - wheelCenterAppKitPoint.y
        let distance = hypot(dx, dy)
        let outerLimit = max(wheelFrame.width, wheelFrame.height) * 0.5 + 16
        if distance > outerLimit {
            dismiss()
            return true
        }
        return false
    }

    private enum EventTapMirrorAction: Sendable {
        case passThrough
        case consumeOnly
        case customTrigger(holdSource: SnapWheelHoldSource, delayMs: Int, blockDefaultClick: Bool)
        case builtInMouseTrigger(holdSource: SnapWheelHoldSource)
        case dismiss
        case activeLeftMouseDown(appKitPoint: CGPoint)
        case activeLeftMouseUp(appKitPoint: CGPoint)
        case activeOtherMouseUp(buttonNumber: Int)
        case activeRightMouseUp
        case activeCommitKey
        case activeKeyUp(keyCode: UInt16)
        case activeFlagsChanged(modifiers: ShortcutModifiers)
    }

    /// High-priority `CGEventTap` pre-filter invoked from `EventTapThread`.
    /// Consumes SnapWheel mouse triggers (middle-click, Ctrl+Opt+Right-click) before they leak to
    /// underlying apps, and consumes active-wheel clicks/keys (including outside-wheel cancel clicks).
    public nonisolated func handleEventTapSnapshot(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        let action: EventTapMirrorAction = eventTapMirror.withLock { state in
            if !state.isShowing {
                // 1. Evaluate explicit multi-trigger specs without copying array storage on pass-throughs.
                var anySpecMatched = false
                for spec in state.customTriggers where spec.matches(snapshot: snapshot) {
                    anySpecMatched = true
                    if !spec.titleBarOnly || state.isPointInVisibleTitleBar(snapshot.mouseLocation) {
                        let holdSource: SnapWheelHoldSource = {
                            switch spec.kind {
                            case .middleMouse:
                                return .middleMouse
                            case .extraMouseButton:
                                return spec.buttonNumber == 2
                                    ? .middleMouse
                                    : .extraMouse(buttonNumber: spec.buttonNumber)
                            case .rightMouseWithModifiers:
                                return .rightMouse
                            case .keyboardShortcut:
                                return .keyboard(modifiers: spec.modifiers)
                            }
                        }()
                        return .customTrigger(
                            holdSource: holdSource,
                            delayMs: spec.activationDelayMs,
                            blockDefaultClick: spec.blockDefaultClick
                        )
                    }
                }
                if anySpecMatched {
                    return .passThrough
                }

                // 2. Built-in middle-click & Ctrl+Opt+Right-click toggles
                let isMiddle = state.middleClickTriggerEnabled
                    && snapshot.kind == .otherMouseDown
                    && snapshot.buttonNumber == 2
                    && snapshot.modifiers.canonicalized.isEmpty
                let isCtrlOptRight = state.ctrlOptRightClickTriggerEnabled
                    && snapshot.kind == .rightMouseDown
                    && snapshot.modifiers.isSuperset(of: [.control, .option])
                if isMiddle || isCtrlOptRight {
                    return .builtInMouseTrigger(holdSource: isMiddle ? .middleMouse : .rightMouse)
                }
                return .passThrough
            }

            // Wheel is currently visible: intercept & consume pointer/key events cleanly.
            switch snapshot.kind {
            case .leftMouseDown:
                let appKitPoint = CGPoint(
                    x: snapshot.mouseLocation.x,
                    y: state.primaryScreenHeight - snapshot.mouseLocation.y
                )
                let isOutside: Bool = {
                    if !state.panelFrameAppKit.isEmpty {
                        return !state.panelFrameAppKit.insetBy(dx: -8, dy: -8).contains(appKitPoint)
                    }
                    return hypot(
                        appKitPoint.x - state.wheelCenterAppKit.x,
                        appKitPoint.y - state.wheelCenterAppKit.y
                    ) > state.outerHitRadius
                }()
                return isOutside ? .dismiss : .activeLeftMouseDown(appKitPoint: appKitPoint)

            case .leftMouseUp:
                let appKitPoint = CGPoint(
                    x: snapshot.mouseLocation.x,
                    y: state.primaryScreenHeight - snapshot.mouseLocation.y
                )
                return .activeLeftMouseUp(appKitPoint: appKitPoint)

            case .otherMouseUp:
                let expectedButton: Int? = {
                    switch state.holdSource {
                    case .middleMouse: return 2
                    case let .extraMouse(buttonNumber): return buttonNumber
                    default: return snapshot.buttonNumber == 2 ? 2 : nil
                    }
                }()
                guard let expectedButton, snapshot.buttonNumber == expectedButton else {
                    return .passThrough
                }
                return .activeOtherMouseUp(buttonNumber: snapshot.buttonNumber)

            case .rightMouseUp:
                return state.triggerMode == .hold ? .activeRightMouseUp : .consumeOnly

            case .rightMouseDown:
                return .dismiss

            case .keyDown:
                if snapshot.keyCode == 53 { // Escape
                    return .dismiss
                }
                if snapshot.keyCode == 36 || snapshot.keyCode == 76 { // Return / Keypad Enter
                    return .activeCommitKey
                }
                return .passThrough

            case .keyUp:
                return state.triggerMode == .hold ? .activeKeyUp(keyCode: snapshot.keyCode) : .passThrough

            case .flagsChanged:
                return state.triggerMode == .hold ? .activeFlagsChanged(modifiers: snapshot.modifiers) : .passThrough

            default:
                return .passThrough
            }
        }

        switch action {
        case .passThrough:
            return .passThrough

        case .consumeOnly:
            return .consume

        case let .customTrigger(holdSource, delayMs, blockDefaultClick):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if delayMs > 0 {
                        let task = Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(delayMs))
                            guard let self, !Task.isCancelled else { return }
                            self.resources.setDelayedTriggerTask(nil)
                            _ = self.toggle(
                                atAppKitPoint: NSEvent.mouseLocation,
                                holdSource: holdSource,
                                verifyHoldStillActive: true
                            )
                        }
                        self.resources.setDelayedTriggerTask(task)
                    } else {
                        self.resources.setDelayedTriggerTask(nil)
                        let shouldVerifyHold = self.orderPanelsOnScreen
                            && self.configStore.configuration.triggerMode == .hold
                        _ = self.toggle(
                            atAppKitPoint: NSEvent.mouseLocation,
                            holdSource: holdSource,
                            verifyHoldStillActive: shouldVerifyHold
                        )
                    }
                }
            }
            return blockDefaultClick ? .consume : .passThrough

        case let .builtInMouseTrigger(holdSource):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.resources.setDelayedTriggerTask(nil)
                    let shouldVerifyHold = self.orderPanelsOnScreen
                        && self.configStore.configuration.triggerMode == .hold
                    _ = self.toggle(
                        atAppKitPoint: NSEvent.mouseLocation,
                        holdSource: holdSource,
                        verifyHoldStillActive: shouldVerifyHold
                    )
                }
            }
            return .consume

        case .dismiss:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.dismiss()
                }
            }
            return .consume

        case let .activeLeftMouseDown(appKitPoint):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing, self.orderPanelsOnScreen else { return }
                    if !self.handleLeftMouseDown(globalAppKitPoint: appKitPoint) {
                        self.handleDeckPointerMoved(globalAppKitPoint: appKitPoint)
                    }
                }
            }
            return .consume

        case let .activeLeftMouseUp(appKitPoint):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing, !self.shouldSuppressLeftMouseUpBounce() else { return }
                    if self.orderPanelsOnScreen && !self.wheelFrame.isEmpty && self.wheelFrame.contains(appKitPoint) {
                        self.handleDeckPointerMoved(globalAppKitPoint: appKitPoint)
                    }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleLeftMouseUp()
                    }
                }
            }
            return .consume

        case let .activeOtherMouseUp(button):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleOtherMouseUp(buttonNumber: button)
                    }
                }
            }
            return .consume

        case .activeRightMouseUp:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleRightMouseUp()
                    }
                }
            }
            return .consume

        case .activeCommitKey:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.commitSelection()
                    }
                }
            }
            return .consume

        case let .activeKeyUp(code):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleKeyUp(keyCode: code)
                    }
                }
            }
            return .consume

        case let .activeFlagsChanged(mods):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleModifierFlagsChanged(mods)
                    }
                }
            }
            return .passThrough
        }
    }

    public init(
        configStore: SnapWheelConfigStore,
        snapEngine: SnapEngine = SnapEngine(),
        snapOverlayController: SnapOverlayController? = nil,
        topologyProvider: any DisplayTopologyProviding,
        desktopExposure: any DesktopExposureProviding,
        hapticTicker: SnapWheelHapticTicker? = nil,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        actionExecutor: any SnapWheelActionExecuting,
        windowTracker: (any WindowTrackingProviding)? = nil,
        isEventTapActive: @escaping @Sendable () -> Bool = { false },
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        cursorLocationProvider: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        pressedMouseButtonsProvider: @escaping @MainActor () -> Int = { NSEvent.pressedMouseButtons },
        modifierFlagsProvider: (@MainActor () -> ShortcutModifiers)? = nil
    ) {
        self.configStore = configStore
        self.snapEngine = snapEngine
        self.snapOverlayController = snapOverlayController
        self.topologyProvider = topologyProvider
        self.desktopExposure = desktopExposure
        self.hapticTicker = hapticTicker ?? SnapWheelHapticTicker(now: now)
        self.symbolLoader = symbolLoader
        self.actionExecutor = actionExecutor
        self.windowTracker = windowTracker
        self.isEventTapActive = isEventTapActive
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.now = now
        self.cursorLocationProvider = cursorLocationProvider
        self.pressedMouseButtonsProvider = pressedMouseButtonsProvider
        self.modifierFlagsProvider = modifierFlagsProvider ?? {
            SnapWheelController.shortcutModifiers(from: NSEvent.modifierFlags)
        }

        self.viewModel = SnapWheelViewModel(configuration: configStore.configuration)
        self.viewModel.controller = self

        syncEventTapMirror()
        installExposureObserver()
        if let tracker = windowTracker {
            let cancellable = tracker.windowsPublisher.sink { [weak self] windows in
                self?.updateMirroredWindowTitleBars(windows: windows)
            }
            resources.setWindowTrackerCancellable(cancellable)
        }
        let configCancellable = configStore.configurationPublisher.sink { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.syncEventTapMirror()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.syncEventTapMirror()
                }
            }
        }
        resources.setConfigStoreCancellable(configCancellable)
        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncEventTapMirror()
            }
        }
        resources.setScreenParametersObserver(screenObserver)
    }

    deinit {
        let captured = resources.takeAll()
        captured.windowTrackerCancellable?.cancellable.cancel()
        captured.configStoreCancellable?.cancellable.cancel()
        if let screenObserver = captured.screenParametersObserver?.observer {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        captured.exposureTask?.cancel()
        captured.delayedTriggerTask?.cancel()
        if let token = captured.exposureToken {
            captured.exposureProvider?.provider.removeObserver(token)
        }
        SnapWheelTeardownResources.removeMonitors(captured.eventMonitors)
        let panelsToClose = [captured.panel?.panel, captured.captionPanel?.panel].compactMap { $0 }
        if !panelsToClose.isEmpty {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    for panel in panelsToClose {
                        panel.detachContentAndClose()
                    }
                    activePanel = nil
                    captionPanel = nil
                }
            } else {
                Task { @MainActor in
                    for panel in panelsToClose {
                        panel.detachContentAndClose()
                    }
                }
            }
        }
    }

    /// Toggles the SnapWheel in `.toggle` mode (dismissing if already visible), or presents it in `.hold` mode.
    @discardableResult
    public func toggle(
        atAppKitPoint point: CGPoint? = nil,
        monitor: MonitorSnapshot? = nil,
        targetWindowID: WindowID? = nil,
        triggerMode: SnapWheelTriggerMode? = nil,
        holdSource: SnapWheelHoldSource? = nil,
        verifyHoldStillActive: Bool = false
    ) -> Bool {
        let baseConfig = configStore.configuration
        let config = configurationTransform?(baseConfig) ?? baseConfig
        let resolvedTriggerMode = triggerMode ?? config.triggerMode
        if isShowing && resolvedTriggerMode == .toggle {
            dismiss()
            return false
        }
        return show(
            atAppKitPoint: point,
            monitor: monitor,
            targetWindowID: targetWindowID,
            triggerMode: triggerMode,
            holdSource: holdSource,
            verifyHoldStillActive: verifyHoldStillActive
        )
    }

    /// Shows the radial SnapWheel centered near `atAppKitPoint` (clamped inside the monitor's visible frame).
    /// Returns `false` if Red Line 4 desktop exposure is active or no monitors are available.
    @discardableResult
    public func show(
        atAppKitPoint point: CGPoint? = nil,
        monitor: MonitorSnapshot? = nil,
        targetWindowID: WindowID? = nil,
        triggerMode: SnapWheelTriggerMode? = nil,
        holdSource: SnapWheelHoldSource? = nil,
        verifyHoldStillActive: Bool = false
    ) -> Bool {
        // Red Line 4: never present during Mission Control / Show Desktop / Space transition.
        resources.setDelayedTriggerTask(nil)
        guard !desktopExposure.isExposureActive else {
            return false
        }

        onWillShow?()

        let monitors = topologyProvider.connectedMonitors()
        let rawAnchorPoint = point ?? cursorLocationProvider()
        let resolvedMonitor = monitor
            ?? resolveMonitor(forAppKitPoint: rawAnchorPoint, monitors: monitors)
            ?? monitors.first(where: \.isMain)
            ?? monitors.first

        guard let resolvedMonitor else {
            return false
        }

        let anchorPoint: CGPoint
        if point == nil {
            if rawAnchorPoint.x.isFinite && rawAnchorPoint.y.isFinite {
                anchorPoint = rawAnchorPoint
            } else {
                let visibleFrame = resolvedMonitor.appKitVisibleFrame
                anchorPoint = CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
            }
        } else {
            guard rawAnchorPoint.x.isFinite, rawAnchorPoint.y.isFinite else {
                return false
            }
            anchorPoint = rawAnchorPoint
        }

        let fallbackTargetID = fallbackTargetWindowIDProvider?() ?? windowTracker?.focusedWindowID
        let resolvedTargetWindowID: WindowID?
        if let explicit = targetWindowID {
            resolvedTargetWindowID = explicit
        } else if let hitTester = windowHitTester {
            let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
            let cgAnchor = CGPoint(x: anchorPoint.x, y: primaryHeight - anchorPoint.y)
            resolvedTargetWindowID = SnapWheelFixedBoundsLayout.targetWindowUnderCursor(
                atCGPoint: cgAnchor,
                hitTester: hitTester,
                fallbackWindowID: fallbackTargetID
            )
        } else {
            resolvedTargetWindowID = fallbackTargetID
        }

        let baseConfig = configStore.configuration
        let config = contextConfigurationTransform?(baseConfig, resolvedMonitor, resolvedTargetWindowID)
            ?? configurationTransform?(baseConfig)
            ?? baseConfig
        guard config.outerRingRadius.isFinite, config.outerRingRadius > 0 else {
            return false
        }

        let resolvedTriggerMode = triggerMode ?? config.triggerMode
        let resolvedHoldSource: SnapWheelHoldSource
        if resolvedTriggerMode == .hold {
            let liveButtons = pressedMouseButtonsProvider()
            let liveModifiers = modifierFlagsProvider()
            if let holdSource {
                if verifyHoldStillActive {
                    let stillPressed: Bool
                    switch holdSource {
                    case .middleMouse:
                        stillPressed = (liveButtons & (1 << 2)) != 0
                    case .rightMouse:
                        stillPressed = (liveButtons & (1 << 1)) != 0
                    case let .extraMouse(buttonNumber):
                        stillPressed = buttonNumber >= 0
                            && buttonNumber < Int.bitWidth
                            && (liveButtons & (1 << buttonNumber)) != 0
                    case let .keyboard(mods):
                        stillPressed = mods.isEmpty || mods.isSubset(of: liveModifiers)
                    case .none:
                        stillPressed = false
                    }
                    guard stillPressed else {
                        if isShowing {
                            dismiss()
                        }
                        return false
                    }
                }
                resolvedHoldSource = holdSource
            } else {
                if (liveButtons & (1 << 2)) != 0 {
                    resolvedHoldSource = .middleMouse
                } else if (liveButtons & (1 << 1)) != 0 {
                    resolvedHoldSource = .rightMouse
                } else if !liveModifiers.isEmpty {
                    resolvedHoldSource = .keyboard(modifiers: liveModifiers)
                } else {
                    if verifyHoldStillActive {
                        if isShowing {
                            dismiss()
                        }
                        return false
                    }
                    resolvedHoldSource = .none
                }
            }
        } else {
            resolvedHoldSource = .none
        }

        let deckSize = SnapDeckLayoutGeometry.deckSize(for: config)
        guard deckSize.width.isFinite, deckSize.width > 0, deckSize.height.isFinite, deckSize.height > 0 else {
            return false
        }

        let desiredRect = CGRect(
            x: anchorPoint.x - deckSize.width * 0.5,
            y: anchorPoint.y - deckSize.height * 0.5,
            width: deckSize.width,
            height: deckSize.height
        )
        let clampedRect = LayoutGeometry.clampRect(desiredRect, within: resolvedMonitor.appKitVisibleFrame)
        guard clampedRect.origin.x.isFinite,
              clampedRect.origin.y.isFinite,
              clampedRect.size.width.isFinite,
              clampedRect.size.height.isFinite else {
            return false
        }

        activePresentedConfiguration = config
        viewModel.configuration = config
        viewModel.activeDeckSubmenuParent = nil
        viewModel.pinnedDeckSubmenuParent = nil
        viewModel.targetWindowInfo = targetWindowInfoProvider?(resolvedTargetWindowID)
            ?? defaultTargetWindowInfo(for: resolvedTargetWindowID)
        baseAnchorAppKitPoint = CGPoint(x: clampedRect.midX, y: clampedRect.midY)

        activeTriggerMode = resolvedTriggerMode
        activeHoldSource = resolvedHoldSource

        activeMonitor = resolvedMonitor
        self.targetWindowID = resolvedTargetWindowID
        wheelFrame = clampedRect
        wheelCenterAppKitPoint = CGPoint(x: clampedRect.midX, y: clampedRect.midY)
        lastDeckHit = .background
        pinnedDeckSubmenuParent = nil
        lastDeckLocalPoint = nil
        deckTileHoverCandidate = nil

        trajectoryGuard.reset()
        hapticTicker.reset()
        hapticTicker.enableHaptics = config.enableHaptics
        hapticTicker.strength = config.hapticStrength
        selectionState = .deadZone
        shownAtTime = now()
        isShowing = true
        syncEventTapMirror()

        presentPanel(frame: clampedRect, cornerRadius: SnapDeckLayoutGeometry.cornerRadius)
        if orderPanelsOnScreen {
            installInputMonitors()
        }
        return true
    }

    public func handleDeckPointerMoved(globalAppKitPoint: CGPoint) {
        guard isShowing else { return }
        let deckLocal = CGPoint(
            x: globalAppKitPoint.x - wheelFrame.minX,
            y: wheelFrame.maxY - globalAppKitPoint.y
        )
        handleDeckLocalPointerMoved(deckLocalPoint: deckLocal)
    }

    public func handleDeckLocalPointerMoved(
        deckLocalPoint: CGPoint,
        timestamp: TimeInterval? = nil
    ) {
        guard isShowing else { return }
        if desktopExposure.isExposureActive {
            dismiss()
            return
        }
        let config = activePresentedConfiguration ?? configStore.configuration
        if viewModel.configuration != config {
            viewModel.configuration = config
        }
        let currentTime = timestamp ?? now()
        let layout = SnapDeckLayoutGeometry.layout(
            for: config,
            activeSubmenuParent: viewModel.activeDeckSubmenuParent
        )
        let activeParentRect: CGRect? = {
            guard let activeParent = viewModel.activeDeckSubmenuParent else { return nil }
            switch activeParent {
            case let .inner(idx): return layout.innerTileRects[idx]
            case let .outer(idx): return layout.outerTileRects[idx]
            }
        }()
        let deltaY = lastDeckLocalPoint.map { deckLocalPoint.y - $0.y } ?? 0
        let isCrossingTowardDrawer: Bool = {
            guard viewModel.activeDeckSubmenuParent != nil else { return false }
            let withinDrawerBandX = deckLocalPoint.x >= layout.submenuDrawerRect.minX - 16
                && deckLocalPoint.x <= layout.submenuDrawerRect.maxX + 16
            let aboveDrawer = deckLocalPoint.y < layout.submenuDrawerRect.minY
            let belowParentTop = activeParentRect.map { deckLocalPoint.y >= $0.minY - 4.0 } ?? true
            // Allow downward and diagonal-horizontal glides toward the drawer; only break immediately on deliberate upward retreat.
            let notRetreatingUp = deltaY >= -2.5
            return withinDrawerBandX && aboveDrawer && belowParentTop && notRetreatingUp
        }()
        lastDeckLocalPoint = deckLocalPoint

        let hit = SnapDeckLayoutGeometry.hitTest(
            deckLocalPoint: deckLocalPoint,
            configuration: config,
            activeSubmenuParent: viewModel.activeDeckSubmenuParent
        )
        lastDeckHit = hit

        switch hit {
        case .closeButton, .background:
            deckTileHoverCandidate = nil
            selectDeckState(
                .deadZone,
                stickySubmenuParent: pinnedDeckSubmenuParent ?? viewModel.activeDeckSubmenuParent
            )
        case .cancelCenter:
            pinnedDeckSubmenuParent = nil
            viewModel.pinnedDeckSubmenuParent = nil
            deckTileHoverCandidate = nil
            selectDeckState(.deadZone, stickySubmenuParent: nil)
        case .drawerBridge:
            deckTileHoverCandidate = nil
        case let .innerTile(idx):
            guard config.sectors.indices.contains(idx) else { return }
            let hasSub = !config.sectors[idx].subItems.isEmpty
            let resolvedParent = resolvedHoveredSubmenuParent(
                hit: hit,
                nextParent: hasSub ? .inner(idx) : nil,
                currentTime: currentTime,
                isCrossingTowardDrawer: isCrossingTowardDrawer,
                configuration: config
            )
            selectDeckState(
                .innerSector(index: idx, enteredAt: currentTime, submenuArmed: hasSub),
                stickySubmenuParent: resolvedParent
            )
        case let .outerTile(idx):
            guard config.outerSectors.indices.contains(idx) else { return }
            let hasSub = !config.outerSectors[idx].subItems.isEmpty
            let resolvedParent = resolvedHoveredSubmenuParent(
                hit: hit,
                nextParent: hasSub ? .outer(idx) : nil,
                currentTime: currentTime,
                isCrossingTowardDrawer: isCrossingTowardDrawer,
                configuration: config
            )
            selectDeckState(
                .outerRing(index: idx, enteredAt: currentTime, submenuArmed: hasSub),
                stickySubmenuParent: resolvedParent
            )
        case let .submenuItem(parent, subIdx):
            deckTileHoverCandidate = nil
            switch parent {
            case let .inner(parentIdx):
                selectDeckState(
                    .outerSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: currentTime),
                    stickySubmenuParent: parent
                )
            case let .outer(parentIdx):
                selectDeckState(
                    .outerRingSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: currentTime),
                    stickySubmenuParent: parent
                )
            }
        }
    }

    private func resolvedHoveredSubmenuParent(
        hit: SnapDeckHitResult,
        nextParent: SnapDeckSubmenuParent?,
        currentTime: TimeInterval,
        isCrossingTowardDrawer: Bool,
        configuration: SnapWheelConfiguration
    ) -> SnapDeckSubmenuParent? {
        if let pinned = pinnedDeckSubmenuParent {
            deckTileHoverCandidate = nil
            return pinned
        }
        if let currentParent = viewModel.activeDeckSubmenuParent,
           currentParent != nextParent,
           isCrossingTowardDrawer {
            let dwellSeconds = max(nextParent == nil ? 0.36 : 0.24, Double(configuration.antiMisfireDwellMilliseconds) / 1000.0)
            if let candidate = deckTileHoverCandidate, candidate.hit == hit {
                if currentTime - candidate.enteredAt < dwellSeconds {
                    return currentParent
                }
                deckTileHoverCandidate = nil
                return nextParent
            }
            deckTileHoverCandidate = (hit, currentTime)
            return currentParent
        }
        deckTileHoverCandidate = nil
        return nextParent
    }

    public func selectDeckState(
        _ nextState: SnapWheelSelectionState,
        stickySubmenuParent: SnapDeckSubmenuParent?
    ) {
        guard isShowing else { return }
        guard !selectionState.matchesSelectionIgnoringTimestamp(nextState)
                || viewModel.activeDeckSubmenuParent != stickySubmenuParent else {
            return
        }
        let config = activePresentedConfiguration ?? configStore.configuration
        if viewModel.configuration != config {
            viewModel.configuration = config
        }
        viewModel.activeDeckSubmenuParent = stickySubmenuParent
        selectionState = nextState
        trajectoryGuard.setState(nextState)
        _ = hapticTicker.update(
            selection: nextState,
            enabledOverride: config.enableHaptics,
            strengthOverride: config.hapticStrength
        )
        updateSnapPreview(for: nextState, configuration: config)
    }

    public func commitDeckState(_ nextState: SnapWheelSelectionState) {
        guard isShowing else { return }
        let config = activePresentedConfiguration ?? configStore.configuration
        if viewModel.configuration != config {
            viewModel.configuration = config
        }
        let sticky = Self.submenuParent(for: nextState, configuration: config)
        selectDeckState(nextState, stickySubmenuParent: sticky)
        Task { @MainActor [weak self] in
            _ = await self?.commitSelection()
        }
    }

    public func handlePointerMoved(globalAppKitPoint: CGPoint) {
        guard isShowing else { return }
        let local = CGPoint(
            x: globalAppKitPoint.x - wheelCenterAppKitPoint.x,
            y: globalAppKitPoint.y - wheelCenterAppKitPoint.y
        )
        handlePointerMoved(localAppKitPoint: local)
    }

    public func handlePointerMoved(localAppKitPoint: CGPoint) {
        guard isShowing else { return }
        if desktopExposure.isExposureActive {
            dismiss()
            return
        }

        let config = activePresentedConfiguration ?? configStore.configuration
        if viewModel.configuration != config {
            viewModel.configuration = config
        }
        let nextState = trajectoryGuard.update(
            localAppKitPoint: localAppKitPoint,
            timestamp: now(),
            configuration: config
        )
        selectionState = nextState
        viewModel.activeDeckSubmenuParent = Self.submenuParent(for: nextState, configuration: config)
        updatePanelGeometryForSelection(configuration: config)
        _ = hapticTicker.update(
            selection: nextState,
            enabledOverride: config.enableHaptics,
            strengthOverride: config.hapticStrength
        )
        updateSnapPreview(for: nextState, configuration: config)
    }

    private func updatePanelGeometryForSelection(configuration config: SnapWheelConfiguration) {
        // Fixed rectangular bounds prevent any panel resize/jitter when submenus expand or collapse.
        _ = config
    }

    @discardableResult
    public func commitSelection() async -> SnapWheelCommitOutcome {
        guard isShowing else { return .cancelled }

        if lastDeckHit == .closeButton {
            dismiss()
            return .cancelled
        }

        let config = activePresentedConfiguration ?? configStore.configuration
        let hoveredSector = resolvedHoveredSector(for: selectionState, configuration: config)
        if let hoveredSector, hoveredSector.action == .submenuOnly, !hoveredSector.subItems.isEmpty {
            if activeTriggerMode == .toggle {
                let targetParent = Self.submenuParent(for: selectionState, configuration: config)
                if pinnedDeckSubmenuParent == targetParent {
                    pinnedDeckSubmenuParent = nil
                    viewModel.pinnedDeckSubmenuParent = nil
                    viewModel.activeDeckSubmenuParent = nil
                } else {
                    pinnedDeckSubmenuParent = targetParent
                    viewModel.pinnedDeckSubmenuParent = targetParent
                    viewModel.activeDeckSubmenuParent = targetParent
                }
                return .cancelled
            }
            dismiss()
            return .cancelled
        }
        if let hoveredSector, !hoveredSector.isEnabled {
            dismiss()
            return .cancelled
        }

        let outcome = SnapWheelTrajectoryGuard.resolveCommit(for: selectionState, configuration: config)
        let capturedWindowID = targetWindowID
        let capturedMonitor = activeMonitor

        switch outcome {
        case let .execute(target, _):
            _ = hapticTicker.triggerCommit(
                enabledOverride: config.enableHaptics,
                strengthOverride: config.hapticStrength
            )
            dismiss()
            var executed = await actionExecutor.execute(
                target,
                targetWindowID: capturedWindowID,
                monitor: capturedMonitor
            )
            if !executed, case let .userAction(actionID, _) = target, let onExecuteUserAction {
                executed = await onExecuteUserAction(actionID)
            }
            if !executed, case let .bentoPreset(presetID, _) = target, let onApplyBentoPreset {
                executed = await onApplyBentoPreset(presetID)
            }
            _ = executed
        case .cancelled:
            dismiss()
        }

        return outcome
    }

    @discardableResult
    public func handleLeftMouseUp() async -> SnapWheelCommitOutcome? {
        guard isShowing else { return nil }
        if shouldSuppressLeftMouseUpBounce() {
            return nil
        }
        return await commitSelection()
    }

    @discardableResult
    public func handleOtherMouseUp(buttonNumber: Int) async -> SnapWheelCommitOutcome? {
        guard isShowing else { return nil }
        guard activeTriggerMode == .hold else { return nil }
        switch activeHoldSource {
        case .middleMouse:
            guard buttonNumber == 2 else { return nil }
        case let .extraMouse(expected):
            guard buttonNumber == expected else { return nil }
        default:
            guard buttonNumber == 2 else { return nil }
        }
        return await handleTriggerRelease()
    }

    @discardableResult
    public func handleRightMouseUp() async -> SnapWheelCommitOutcome? {
        guard isShowing else { return nil }
        guard activeTriggerMode == .hold else { return nil }
        return await handleTriggerRelease()
    }

    @discardableResult
    public func handleModifierFlagsChanged(_ modifiers: ShortcutModifiers) async -> SnapWheelCommitOutcome? {
        guard isShowing, activeTriggerMode == .hold else { return nil }
        guard case let .keyboard(heldMods) = activeHoldSource,
              !heldMods.isEmpty,
              !heldMods.isSubset(of: modifiers) else {
            return nil
        }
        return await handleTriggerRelease()
    }

    @discardableResult
    public func handleKeyUp(keyCode: UInt16) async -> SnapWheelCommitOutcome? {
        guard isShowing, activeTriggerMode == .hold else { return nil }
        guard keyCode != 53 && keyCode != 36 && keyCode != 76 else { return nil }
        if case let .keyboard(heldMods) = activeHoldSource, heldMods.isEmpty {
            return await handleTriggerRelease()
        }
        return nil
    }

    @discardableResult
    public func handleTriggerRelease() async -> SnapWheelCommitOutcome {
        guard isShowing else { return .cancelled }
        return await commitSelection()
    }

    public func dismiss() {
        resources.setDelayedTriggerTask(nil)
        guard isShowing || activePanel != nil || captionPanel != nil else { return }
        isShowing = false
        activeTriggerMode = .toggle
        activeHoldSource = .none
        activePresentedConfiguration = nil
        baseAnchorAppKitPoint = .zero
        lastDeckHit = .background
        pinnedDeckSubmenuParent = nil
        lastDeckLocalPoint = nil
        deckTileHoverCandidate = nil
        viewModel.activeDeckSubmenuParent = nil
        viewModel.pinnedDeckSubmenuParent = nil
        viewModel.targetWindowInfo = nil
        selectionState = .deadZone
        trajectoryGuard.reset()
        hapticTicker.reset()
        snapOverlayController?.dismiss()
        resources.setEventMonitors([])
        syncEventTapMirror()
        onDidDismiss?()

        if let panel = activePanel {
            activePanel = nil
            resources.setPanel(nil)
            panel.detachContentAndClose()
        } else {
            resources.setPanel(nil)
        }

        if let caption = captionPanel {
            captionPanel = nil
            resources.setCaptionPanel(nil)
            caption.detachContentAndClose()
        } else {
            resources.setCaptionPanel(nil)
        }
    }

    public func teardown() {
        dismiss()
        resources.setDelayedTriggerTask(nil)
        resources.setExposureTask(nil)
        resources.setExposure(token: nil, provider: nil)
        resources.setScreenParametersObserver(nil)
    }

    /// Computes the AppKit screen-coordinate frame for the detached SnapWheel caption HUD
    /// so it sits cleanly outside `wheelFrame` (below by default, flipped above near screen bottom).
    public static func captionPanelFrame(
        forWheelFrame wheelFrame: CGRect,
        monitorVisibleFrame: CGRect,
        capsuleSize: CGSize = CGSize(width: 280, height: 42),
        gap: CGFloat = 12
    ) -> CGRect {
        let clampedWidth = min(capsuleSize.width, max(120, monitorVisibleFrame.width - 12))
        let clampedHeight = capsuleSize.height
        let minX = monitorVisibleFrame.minX + 6
        let maxX = max(minX, monitorVisibleFrame.maxX - clampedWidth - 6)
        let originX = min(max(wheelFrame.midX - clampedWidth * 0.5, minX), maxX)

        let preferredBelowY = wheelFrame.minY - gap - clampedHeight
        let flippedAboveY = wheelFrame.maxY + gap
        let originY: CGFloat
        if preferredBelowY >= monitorVisibleFrame.minY + 4 {
            originY = preferredBelowY
        } else if flippedAboveY + clampedHeight <= monitorVisibleFrame.maxY - 4 {
            originY = flippedAboveY
        } else {
            let maxY = max(monitorVisibleFrame.minY + 4, monitorVisibleFrame.maxY - clampedHeight - 4)
            originY = min(max(preferredBelowY, monitorVisibleFrame.minY + 4), maxY)
        }
        return CGRect(x: originX, y: originY, width: clampedWidth, height: clampedHeight)
    }

    // MARK: - Private Helpers

    private func installExposureObserver() {
        let token = Self.subscribeExposure(
            provider: desktopExposure,
            resources: resources,
            controller: self
        )
        resources.setExposure(token: token, provider: desktopExposure)
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: SnapWheelTeardownResources,
        controller: SnapWheelController
    ) -> UUID {
        provider.addObserver { [weak controller, resources] isActive in
            guard isActive else { return }
            let task = Task { @MainActor [weak controller] in
                guard !Task.isCancelled else { return }
                controller?.dismiss()
            }
            resources.setExposureTask(task)
        }
    }

    private func presentPanel(frame: CGRect, cornerRadius: CGFloat) {
        let isClassic = viewModel.configuration.stylePreset == .classic
        let glassStyle: SystemGlassStyle = isClassic ? .clear : .hud
        let tintColor: NSColor? = isClassic ? nil : ObsidianTheme.panelTintNSColor
        let panel: LiquidGlassPanel
        let isFreshPanel: Bool
        if let existing = activePanel {
            isFreshPanel = false
            panel = existing
            panel.level = .popUpMenu
            panel.collectionBehavior.insert(.fullScreenAuxiliary)
            panel.setFrame(frame, display: orderPanelsOnScreen)
            panel.glassView.cornerRadius = cornerRadius
            panel.glassView.glassStyle = glassStyle
            panel.glassView.tintColor = tintColor
            panel.hasShadow = !isClassic
        } else {
            isFreshPanel = true
            let created = LiquidGlassPanel(
                contentRect: frame,
                cornerRadius: cornerRadius,
                glassStyle: glassStyle,
                tintColor: tintColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.hasShadow = !isClassic
            created.level = .popUpMenu
            created.collectionBehavior.insert(.fullScreenAuxiliary)
            let hostingView = NSHostingView(
                rootView: SnapWheelView(
                    viewModel: viewModel,
                    symbolLoader: symbolLoader,
                    showsEmbeddedCapsule: false
                )
                .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
            )
            hostingView.sizingOptions = []
            created.setGlassContent(hostingView)
            activePanel = created
            resources.setPanel(created)
            panel = created
        }

        if orderPanelsOnScreen {
            if isFreshPanel && !OpenStageMotionPreferences.shouldReduceMotion {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1.0
                }
            } else {
                panel.alphaValue = 1.0
                panel.orderFrontRegardless()
            }
        }
    }

    private func defaultTargetWindowInfo(for windowID: WindowID?) -> SnapDeckTargetWindowInfo? {
        guard let windowID else { return nil }
        guard let tracked = windowTracker?.window(for: windowID) else {
            return SnapDeckTargetWindowInfo(
                windowID: windowID,
                appName: "",
                windowTitle: "",
                bundleIdentifier: nil,
                stageName: nil
            )
        }
        return SnapDeckTargetWindowInfo(
            windowID: tracked.windowID,
            appName: tracked.appName ?? "",
            windowTitle: tracked.title,
            bundleIdentifier: tracked.bundleIdentifier,
            stageName: nil
        )
    }

    private static func submenuParent(
        for selectionState: SnapWheelSelectionState,
        configuration: SnapWheelConfiguration
    ) -> SnapDeckSubmenuParent? {
        switch selectionState {
        case let .innerSector(idx, _, armed) where armed:
            if configuration.sectors.indices.contains(idx), !configuration.sectors[idx].subItems.isEmpty {
                return .inner(idx)
            }
            return nil
        case let .outerSubmenu(parentIdx, _, _):
            if configuration.sectors.indices.contains(parentIdx), !configuration.sectors[parentIdx].subItems.isEmpty {
                return .inner(parentIdx)
            }
            return nil
        case let .outerRing(idx, _, armed) where armed:
            if configuration.outerSectors.indices.contains(idx), !configuration.outerSectors[idx].subItems.isEmpty {
                return .outer(idx)
            }
            return nil
        case let .outerRingSubmenu(parentIdx, _, _):
            if configuration.outerSectors.indices.contains(parentIdx), !configuration.outerSectors[parentIdx].subItems.isEmpty {
                return .outer(parentIdx)
            }
            return nil
        default:
            return nil
        }
    }

    private func shouldSuppressLeftMouseUpBounce() -> Bool {
        let elapsed = now() - shownAtTime
        return elapsed >= 0 && elapsed < 0.22 && selectionState == .deadZone
    }

    private nonisolated static func shortcutModifiers(from flags: NSEvent.ModifierFlags) -> ShortcutModifiers {
        var result: ShortcutModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.function) { result.insert(.function) }
        return result
    }

    private func installInputMonitors() {
        var monitors: [Any] = []
        let eventTapActive = isEventTapActive()
        // When CGEventTap is active, clicks, keys, and modifier changes are intercepted and consumed
        // once in handleEventTapSnapshot; only pointer movement/drag tracking is needed here so
        // .flagsChanged and hold-release never double-fire.
        let mask: NSEvent.EventTypeMask = eventTapActive
            ? [.mouseMoved, .leftMouseDragged, .otherMouseDragged, .rightMouseDragged]
            : [
                .mouseMoved, .leftMouseDragged, .otherMouseDragged, .rightMouseDragged,
                .leftMouseDown, .leftMouseUp, .otherMouseUp, .rightMouseUp, .rightMouseDown,
                .keyDown, .keyUp, .flagsChanged
            ]

        if let localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] event in
                guard let self, self.isShowing else { return event }
                switch event.type {
                case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
                    self.scheduleCoalescedPointerMoveDrain()
                    return event
                case .otherMouseDragged:
                    if self.isActiveOtherMouseButton(event.buttonNumber) {
                        self.scheduleCoalescedPointerMoveDrain()
                    }
                    return event
                case .leftMouseDown:
                    let point = NSEvent.mouseLocation
                    if self.handleLeftMouseDown(globalAppKitPoint: point) {
                        return nil
                    }
                    if !self.wheelFrame.isEmpty && self.wheelFrame.contains(point) {
                        self.handleDeckPointerMoved(globalAppKitPoint: point)
                    }
                    return event
                case .leftMouseUp:
                    if self.shouldSuppressLeftMouseUpBounce() {
                        return event
                    }
                    let point = NSEvent.mouseLocation
                    if !self.wheelFrame.isEmpty && self.wheelFrame.contains(point) {
                        self.handleDeckPointerMoved(globalAppKitPoint: point)
                    }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleLeftMouseUp()
                    }
                    return nil
                case .otherMouseUp:
                    let buttonNumber = event.buttonNumber
                    guard self.isActiveOtherMouseButton(buttonNumber) else { return event }
                    if self.activeTriggerMode == .hold {
                        Task { @MainActor [weak self] in
                            _ = await self?.handleOtherMouseUp(buttonNumber: buttonNumber)
                        }
                    }
                    return nil
                case .rightMouseUp:
                    guard self.activeTriggerMode == .hold else { return event }
                    Task { @MainActor [weak self] in
                        _ = await self?.handleRightMouseUp()
                    }
                    return nil
                case .rightMouseDown:
                    self.dismiss()
                    return nil
                case .keyDown:
                    if event.keyCode == 53 { // Escape
                        self.dismiss()
                        return nil
                    }
                    if event.keyCode == 36 || event.keyCode == 76 { // Return / Keypad Enter
                        Task { @MainActor [weak self] in
                            _ = await self?.commitSelection()
                        }
                        return nil
                    }
                    return event
                case .keyUp:
                    let keyCode = event.keyCode
                    if self.activeTriggerMode == .hold,
                       case let .keyboard(mods) = self.activeHoldSource,
                       mods.isEmpty,
                       keyCode != 53, keyCode != 36, keyCode != 76 {
                        Task { @MainActor [weak self] in
                            _ = await self?.handleKeyUp(keyCode: keyCode)
                        }
                        return nil
                    }
                    return event
                case .flagsChanged:
                    let mods = Self.shortcutModifiers(from: event.modifierFlags)
                    if self.activeTriggerMode == .hold {
                        Task { @MainActor [weak self] in
                            _ = await self?.handleModifierFlagsChanged(mods)
                        }
                    }
                    return event
                default:
                    return event
                }
            }
        ) {
            monitors.append(localMonitor)
        }

        if let globalMonitor = Self.installGlobalPointerMonitor(controller: self, eventTapActive: eventTapActive) {
            monitors.append(globalMonitor)
        }

        resources.setEventMonitors(monitors)
    }

    private nonisolated func isActiveOtherMouseButton(_ buttonNumber: Int) -> Bool {
        let holdSource = eventTapMirror.withLock { $0.holdSource }
        switch holdSource {
        case .middleMouse:
            return buttonNumber == 2
        case let .extraMouse(expected):
            return buttonNumber == expected
        default:
            return buttonNumber == 2
        }
    }

    private nonisolated static func installGlobalPointerMonitor(
        controller: SnapWheelController,
        eventTapActive: Bool
    ) -> Any? {
        let mask: NSEvent.EventTypeMask = eventTapActive
            ? [.mouseMoved, .leftMouseDragged, .otherMouseDragged, .rightMouseDragged]
            : [
                .mouseMoved, .leftMouseDragged, .otherMouseDragged, .rightMouseDragged,
                .leftMouseDown, .leftMouseUp, .otherMouseUp, .rightMouseUp, .rightMouseDown,
                .keyDown, .keyUp, .flagsChanged
            ]
        return NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: { [weak controller] event in
                guard let controller else { return }
                let eventType = event.type
                switch eventType {
                case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
                    controller.scheduleCoalescedPointerMoveDrain()
                    return
                case .otherMouseDragged:
                    if controller.isActiveOtherMouseButton(event.buttonNumber) {
                        controller.scheduleCoalescedPointerMoveDrain()
                    }
                    return
                case .leftMouseDown:
                    DispatchQueue.main.async { [weak controller] in
                        MainActor.assumeIsolated {
                            _ = controller?.handleLeftMouseDown(globalAppKitPoint: NSEvent.mouseLocation)
                        }
                    }
                    return
                default:
                    break
                }

                let buttonNumber = (eventType == .otherMouseUp) ? event.buttonNumber : 0
                let keyCode = (eventType == .keyDown || eventType == .keyUp) ? event.keyCode : 0
                let mods = (eventType == .flagsChanged)
                    ? Self.shortcutModifiers(from: event.modifierFlags)
                    : []
                DispatchQueue.main.async { [weak controller] in
                    MainActor.assumeIsolated {
                        guard let controller, controller.isShowing else { return }
                        switch eventType {
                        case .leftMouseUp:
                            guard !controller.shouldSuppressLeftMouseUpBounce() else { return }
                            let point = NSEvent.mouseLocation
                            if !controller.wheelFrame.isEmpty && controller.wheelFrame.contains(point) {
                                controller.handleDeckPointerMoved(globalAppKitPoint: point)
                            }
                            Task { @MainActor [weak controller] in
                                _ = await controller?.handleLeftMouseUp()
                            }
                        case .otherMouseUp:
                            Task { @MainActor [weak controller] in
                                _ = await controller?.handleOtherMouseUp(buttonNumber: buttonNumber)
                            }
                        case .rightMouseUp:
                            Task { @MainActor [weak controller] in
                                _ = await controller?.handleRightMouseUp()
                            }
                        case .rightMouseDown:
                            controller.dismiss()
                        case .keyDown:
                            if keyCode == 53 {
                                controller.dismiss()
                            } else if keyCode == 36 || keyCode == 76 {
                                Task { @MainActor [weak controller] in
                                    _ = await controller?.commitSelection()
                                }
                            }
                        case .keyUp:
                            Task { @MainActor [weak controller] in
                                _ = await controller?.handleKeyUp(keyCode: keyCode)
                            }
                        case .flagsChanged:
                            Task { @MainActor [weak controller] in
                                _ = await controller?.handleModifierFlagsChanged(mods)
                            }
                        default:
                            break
                        }
                    }
                }
            }
        )
    }

    private nonisolated func scheduleCoalescedPointerMoveDrain() {
        let shouldSchedule = moveDrainScheduled.withLock { flag -> Bool in
            if flag { return false }
            flag = true
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.moveDrainScheduled.withLock { $0 = false }
                guard self.isShowing else { return }
                self.handleDeckPointerMoved(globalAppKitPoint: NSEvent.mouseLocation)
            }
        }
    }

    private func resolvedHoveredSector(
        for state: SnapWheelSelectionState,
        configuration: SnapWheelConfiguration
    ) -> SnapWheelSector? {
        switch state {
        case .deadZone:
            return nil
        case let .innerSector(index, _, _):
            return configuration.sectors.indices.contains(index) ? configuration.sectors[index] : nil
        case let .outerSubmenu(parentIndex, subIndex, _):
            guard configuration.sectors.indices.contains(parentIndex) else { return nil }
            let parent = configuration.sectors[parentIndex]
            if let subIndex, parent.subItems.indices.contains(subIndex) {
                return parent.subItems[subIndex]
            }
            return parent
        case let .outerRing(index, _, _):
            return configuration.outerSectors.indices.contains(index) ? configuration.outerSectors[index] : nil
        case let .outerRingSubmenu(parentIndex, subIndex, _):
            guard configuration.outerSectors.indices.contains(parentIndex) else { return nil }
            let parent = configuration.outerSectors[parentIndex]
            if let subIndex, parent.subItems.indices.contains(subIndex) {
                return parent.subItems[subIndex]
            }
            return parent
        }
    }

    private func updateSnapPreview(
        for state: SnapWheelSelectionState,
        configuration: SnapWheelConfiguration
    ) {
        guard let snapOverlayController, let monitor = activeMonitor else { return }
        guard let hoveredSector = resolvedHoveredSector(for: state, configuration: configuration),
              hoveredSector.isEnabled else {
            snapOverlayController.dismiss()
            return
        }

        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: topologyProvider.connectedMonitors())
        switch hoveredSector.action {
        case let .snapZone(zone):
            snapOverlayController.showPreview(
                zone: zone,
                on: monitor,
                primaryDisplayHeight: primaryHeight,
                spacingOverride: spacingOverrideProvider?(monitor)
            )
        case .moveToPane, .togglePaneZoom:
            if let previewFrame = tabStackPreviewFrameProvider?(hoveredSector.action, targetWindowID, monitor) {
                snapOverlayController.showCustomPreview(
                    cgFrame: previewFrame,
                    label: hoveredSector.localizedLabel(),
                    symbolName: hoveredSector.effectiveSymbolName,
                    primaryDisplayHeight: primaryHeight
                )
            } else {
                snapOverlayController.dismiss()
            }
        default:
            snapOverlayController.dismiss()
        }
    }

    private func resolveMonitor(
        forAppKitPoint point: CGPoint,
        monitors: [MonitorSnapshot]
    ) -> MonitorSnapshot? {
        guard point.x.isFinite, point.y.isFinite else {
            return nil
        }
        if let exact = monitors.first(where: { $0.appKitFrame.contains(point) }) {
            return exact
        }
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        if primaryHeight > 0 {
            let cgPoint = CGPoint(x: point.x, y: primaryHeight - point.y)
            return topologyProvider.monitor(containingCGPoint: cgPoint)
        }
        return nil
    }
}
