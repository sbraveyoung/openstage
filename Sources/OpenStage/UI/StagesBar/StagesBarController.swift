import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI

/// `LiquidGlassPanel` subclass supporting conditional key-window focus during inline stage rename
/// and preserving macOS CJK IME composition (`NSTextView.hasMarkedText()`).
@MainActor
public final class StagesBarPanel: LiquidGlassPanel {
    public var allowsKeyFocus: Bool = false
    internal var onEditableTextMouseDown: (@MainActor () -> Void)?

    public override var canBecomeKey: Bool {
        allowsKeyFocus
    }

    public override var canBecomeMain: Bool {
        false
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           let contentView,
           let hitView = contentView.hitTest(event.locationInWindow),
           Self.isOrHasEditableTextAncestor(hitView, upTo: contentView) {
            onEditableTextMouseDown?()
        }
        super.sendEvent(event)
    }

    private static func isOrHasEditableTextAncestor(_ view: NSView, upTo rootView: NSView) -> Bool {
        var cursor: NSView? = view
        while let current = cursor {
            if let textView = current as? NSTextView, textView.isEditable {
                return true
            }
            if let textField = current as? NSTextField, textField.isEditable {
                return true
            }
            if current === rootView {
                break
            }
            cursor = current.superview
        }
        return false
    }
}

private struct StagesBarPanelBox: @unchecked Sendable {
    let panel: StagesBarPanel
}

private struct StagesBarCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct StagesBarExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private struct StagesBarDragMonitorBox: @unchecked Sendable {
    let monitor: Any
}

private struct StagesBarObserverBox: @unchecked Sendable {
    let observer: NSObjectProtocol
}

private final class StagesBarTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var dwellTask: Task<Void, Never>?
        var hideTask: Task<Void, Never>?
        var refreshTask: Task<Void, Never>?
        var thumbnailTask: Task<Void, Never>?
        var exposureObserverTask: Task<Void, Never>?
        var stageCancellable: StagesBarCancellableBox?
        var trackerCancellable: StagesBarCancellableBox?
        var exposureToken: UUID?
        var exposureProvider: StagesBarExposureBox?
        var panel: StagesBarPanelBox?
        var retiringPanel: StagesBarPanelBox?
        var dragMonitors: [StagesBarDragMonitorBox] = []
        var stageDragMonitors: [StagesBarDragMonitorBox] = []
        var panelObservers: [StagesBarObserverBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setDwellTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.dwellTask
            state.dwellTask = task
            return prev
        }
        old?.cancel()
    }

    func currentDwellTask() -> Task<Void, Never>? {
        lock.withLock { $0.dwellTask }
    }

    func setHideTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.hideTask
            state.hideTask = task
            return prev
        }
        old?.cancel()
    }

    func currentHideTask() -> Task<Void, Never>? {
        lock.withLock { $0.hideTask }
    }

    func setRefreshTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.refreshTask
            state.refreshTask = task
            return prev
        }
        old?.cancel()
    }

    func setThumbnailTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.thumbnailTask
            state.thumbnailTask = task
            return prev
        }
        old?.cancel()
    }

    func setExposureObserverTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureObserverTask
            state.exposureObserverTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureObserverTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureObserverTask }
    }

    func setCancellables(stage: AnyCancellable?, tracker: AnyCancellable?) {
        let wrappedStage = stage.map(StagesBarCancellableBox.init(rawValue:))
        let wrappedTracker = tracker.map(StagesBarCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> (StagesBarCancellableBox?, StagesBarCancellableBox?) in
            let prev = (state.stageCancellable, state.trackerCancellable)
            state.stageCancellable = wrappedStage
            state.trackerCancellable = wrappedTracker
            return prev
        }
        old.0?.rawValue.cancel()
        old.1?.rawValue.cancel()
    }

    func setExposure(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let wrappedProvider = provider.map(StagesBarExposureBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, StagesBarExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = wrappedProvider
            return prev
        }
        if let token = old.0 {
            old.1?.provider.removeObserver(token)
        }
    }

    func setPanel(_ panel: StagesBarPanel?) {
        let wrappedPanel = panel.map(StagesBarPanelBox.init(panel:))
        lock.withLock { $0.panel = wrappedPanel }
    }

    func setRetiringPanel(_ panel: StagesBarPanel?) {
        let wrappedPanel = panel.map(StagesBarPanelBox.init(panel:))
        lock.withLock { $0.retiringPanel = wrappedPanel }
    }

    func replaceDragMonitors(_ monitors: [Any]) -> [StagesBarDragMonitorBox] {
        let wrapped = monitors.map(StagesBarDragMonitorBox.init(monitor:))
        return lock.withLock { state in
            let prev = state.dragMonitors
            state.dragMonitors = wrapped
            return prev
        }
    }

    func clearDragMonitors() -> [StagesBarDragMonitorBox] {
        lock.withLock { state in
            let prev = state.dragMonitors
            state.dragMonitors = []
            return prev
        }
    }

    func replaceStageDragMonitors(_ monitors: [Any]) -> [StagesBarDragMonitorBox] {
        let wrapped = monitors.map(StagesBarDragMonitorBox.init(monitor:))
        return lock.withLock { state in
            let prev = state.stageDragMonitors
            state.stageDragMonitors = wrapped
            return prev
        }
    }

    func clearStageDragMonitors() -> [StagesBarDragMonitorBox] {
        lock.withLock { state in
            let prev = state.stageDragMonitors
            state.stageDragMonitors = []
            return prev
        }
    }

    func replacePanelObservers(_ observers: [NSObjectProtocol]) -> [StagesBarObserverBox] {
        let wrapped = observers.map(StagesBarObserverBox.init(observer:))
        return lock.withLock { state in
            let prev = state.panelObservers
            state.panelObservers = wrapped
            return prev
        }
    }

    func clearPanelObservers() -> [StagesBarObserverBox] {
        lock.withLock { state in
            let prev = state.panelObservers
            state.panelObservers = []
            return prev
        }
    }

    func takeAllForTeardown() -> (
        dwellTask: Task<Void, Never>?,
        hideTask: Task<Void, Never>?,
        refreshTask: Task<Void, Never>?,
        thumbnailTask: Task<Void, Never>?,
        exposureObserverTask: Task<Void, Never>?,
        stageCancellable: StagesBarCancellableBox?,
        trackerCancellable: StagesBarCancellableBox?,
        exposureToken: UUID?,
        exposureProvider: StagesBarExposureBox?,
        panel: StagesBarPanelBox?,
        retiringPanel: StagesBarPanelBox?,
        dragMonitors: [StagesBarDragMonitorBox],
        stageDragMonitors: [StagesBarDragMonitorBox],
        panelObservers: [StagesBarObserverBox]
    ) {
        lock.withLock { state in
            let result = (
                state.dwellTask,
                state.hideTask,
                state.refreshTask,
                state.thumbnailTask,
                state.exposureObserverTask,
                state.stageCancellable,
                state.trackerCancellable,
                state.exposureToken,
                state.exposureProvider,
                state.panel,
                state.retiringPanel,
                state.dragMonitors,
                state.stageDragMonitors,
                state.panelObservers
            )
            state = State()
            return result
        }
    }
}

/// View model bridging `StagesBarView` to `StagesBarController` via a weak reference
/// so `StagesBarPanel` -> `NSHostingView` -> `StagesBarView` never retains the controller.
@MainActor
@Observable
public final class StagesBarViewModel {
    public internal(set) var cards: [StageCardViewModel] = []
    public internal(set) var thumbnails: [WindowID: CGImage] = [:]
    public internal(set) var isPinned: Bool = false
    public internal(set) var isHorizontal: Bool = false
    public internal(set) var isDraggingWindow: Bool = false
    public internal(set) var isDraggingStage: Bool = false
    public internal(set) var draggingStageID: StageID?
    public internal(set) var previewStageOrder: [StageID]?
    public internal(set) var reorderEdgeHint: StagesBarReorderEdgeHint?
    public internal(set) var isOptionDragModifierActive: Bool = false
    public internal(set) var externalDropTargetedStageID: StageID?
    public internal(set) var isInlineRenameActive: Bool = false
    public internal(set) var previewStyle: StagesBarPreviewStyle = .list

    /// Live-ordered cards rendered by `StagesBarView`, reflecting in-flight stage drag preview order.
    public var displayedCards: [StageCardViewModel] {
        StagesBarStageReorderLogic.orderedCards(cards, previewOrder: previewStageOrder)
    }

    /// Synchronously exposes the active in-app window drag payload so `DropDelegate.performDrop` avoids async lag.
    public var draggingWindowPayload: StagesBarDragPayload? {
        controller?.draggingPayload
    }

    public var hasActiveMarkedText: Bool {
        controller?.hasActiveMarkedText ?? false
    }

    @ObservationIgnored
    internal weak var controller: StagesBarController?

    public init(controller: StagesBarController? = nil) {
        self.controller = controller
    }

    public func beginInlineRename() {
        controller?.beginInlineRename()
    }

    public func endInlineRename(force: Bool = false) {
        controller?.endInlineRename(force: force)
    }

    public func setPreviewStyle(_ style: StagesBarPreviewStyle) {
        controller?.setPreviewStyle(style)
    }

    public func togglePreviewStyle() {
        controller?.setPreviewStyle(previewStyle.toggled)
    }

    public func setPinned(_ pinned: Bool) {
        controller?.setPinned(pinned)
    }

    @discardableResult
    public func createStage(switchToNewStage: Bool = true) async -> Stage? {
        await controller?.createStage(switchToNewStage: switchToNewStage)
    }

    public func hide() {
        controller?.hide()
    }

    public func switchToStage(_ id: StageID) async {
        _ = await controller?.switchToStage(id)
    }

    public func renameStage(_ id: StageID, to newName: String) {
        controller?.renameStage(id, to: newName)
    }

    public func setStageMode(_ id: StageID, mode: DefaultWindowMode) {
        controller?.setStageMode(id, mode: mode)
    }

    public func deleteStage(_ id: StageID) async {
        await controller?.deleteStage(id)
    }

    public func focusWindow(_ windowID: WindowID, inStage stageID: StageID) async {
        await controller?.focusWindow(windowID, inStage: stageID)
    }

    public var allStages: [Stage] {
        controller?.allStages ?? []
    }

    public func assignedStageIDs(for windowID: WindowID) -> Set<StageID> {
        controller?.assignedStageIDs(for: windowID) ?? []
    }

    public func isWindowShownInAllStages(_ windowID: WindowID) -> Bool {
        controller?.isWindowShownInAllStages(windowID) ?? false
    }

    public func stageSharingIneligibility(for windowID: WindowID) -> WindowStageSharingIneligibility? {
        controller?.stageSharingIneligibility(for: windowID)
    }

    public func moveWindow(_ windowID: WindowID, toStage stageID: StageID) async {
        _ = await controller?.moveWindow(windowID, toStage: stageID)
    }

    public func shareWindow(_ windowID: WindowID, toStage stageID: StageID) async {
        _ = await controller?.shareWindow(windowID, toStage: stageID)
    }

    public func setWindowStages(_ windowID: WindowID, stageIDs: [StageID], showInAllStages: Bool) async {
        _ = await controller?.setWindowStages(windowID, stageIDs: stageIDs, showInAllStages: showInAllStages)
    }

    public func removeWindow(_ windowID: WindowID, fromStage stageID: StageID) async {
        _ = await controller?.removeWindow(windowID, fromStage: stageID)
    }

    public func closeWindow(_ windowID: WindowID) async {
        await controller?.closeWindow(windowID)
    }

    public func openWindowBehavior(for windowID: WindowID) {
        controller?.onWindowBehavior?(windowID)
    }

    @discardableResult
    public func beginWindowDrag(windowID: WindowID, sourceStageID: StageID) -> UUID {
        controller?.beginWindowDrag(StagesBarDragPayload(windowID: windowID, sourceStageID: sourceStageID)) ?? UUID()
    }

    public func endWindowDrag(token: UUID? = nil) {
        controller?.endWindowDrag(token: token)
    }

    public func handleDrop(
        _ payload: StagesBarDragPayload,
        ontoStage targetStageID: StageID,
        optionShare: Bool? = nil
    ) async -> Bool {
        await controller?.handleDrop(payload, ontoStage: targetStageID, optionShare: optionShare) ?? false
    }

    @discardableResult
    public func beginStageDrag(stageID: StageID? = nil) -> UUID {
        controller?.beginStageDrag(stageID: stageID) ?? UUID()
    }

    public func endStageDrag(token: UUID? = nil) {
        controller?.endStageDrag(token: token)
    }

    @discardableResult
    public func updateStageReorderHover(
        targetStageID: StageID,
        axisPosition: CGFloat,
        targetExtent: CGFloat,
        sourceExtent: CGFloat? = nil,
        spacing: CGFloat = StagesBarStageReorderLogic.defaultCardSpacing
    ) -> Bool {
        controller?.updateStageReorderHover(
            targetStageID: targetStageID,
            axisPosition: axisPosition,
            targetExtent: targetExtent,
            sourceExtent: sourceExtent,
            spacing: spacing
        ) ?? false
    }

    public func clearStageReorderEdgeHint(for targetStageID: StageID? = nil) {
        controller?.clearStageReorderEdgeHint(for: targetStageID)
    }

    @discardableResult
    public func previewMoveDraggedStageToEnd() -> Bool {
        controller?.previewMoveDraggedStageToEnd() ?? false
    }

    @discardableResult
    public func commitStageReorderPreview(
        draggedStageID: StageID? = nil,
        fallbackTargetID: StageID? = nil
    ) -> Bool {
        controller?.commitStageReorderPreview(
            draggedStageID: draggedStageID,
            fallbackTargetID: fallbackTargetID
        ) ?? false
    }

    @discardableResult
    public func moveStage(_ sourceID: StageID, ontoTarget targetID: StageID) -> Bool {
        controller?.reorderStage(sourceID, onto: targetID) ?? false
    }
}

/// Coordinates the floating glass StagesBar `LiquidGlassPanel`, hot-edge dwell/auto-hide
/// state machine, Mission Control/Show Desktop suppression, multi-display positioning,
/// window thumbnails, and drag-and-drop moves across stages.
@MainActor
@Observable
public final class StagesBarController {
    public let viewModel: StagesBarViewModel
    public private(set) var visibilityState: StagesBarVisibilityState = .hidden {
        didSet {
            viewModel.isPinned = visibilityState.isPinned
        }
    }
    public private(set) var cards: [StageCardViewModel] = [] {
        didSet {
            viewModel.cards = cards
        }
    }
    public private(set) var activePanel: StagesBarPanel?
    @ObservationIgnored
    private var retiringPanel: StagesBarPanel?
    public private(set) var activeDisplayID: CGDirectDisplayID?
    public private(set) var isDraggingWindow: Bool = false {
        didSet {
            viewModel.isDraggingWindow = isDraggingWindow
        }
    }
    public private(set) var isDraggingStage: Bool = false {
        didSet {
            viewModel.isDraggingStage = isDraggingStage
        }
    }
    public private(set) var draggingStageID: StageID? {
        didSet {
            viewModel.draggingStageID = draggingStageID
        }
    }
    public private(set) var previewStageOrder: [StageID]? {
        didSet {
            viewModel.previewStageOrder = previewStageOrder
        }
    }
    public private(set) var reorderEdgeHint: StagesBarReorderEdgeHint? {
        didSet {
            viewModel.reorderEdgeHint = reorderEdgeHint
        }
    }
    @ObservationIgnored
    private var didEvaluateHoverDuringStageDrag: Bool = false
    public private(set) var isOptionDragModifierActive: Bool = false {
        didSet {
            viewModel.isOptionDragModifierActive = isOptionDragModifierActive
        }
    }
    @ObservationIgnored
    public var currentModifierFlagsProvider: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    public private(set) var isInlineRenameActive: Bool = false {
        didSet {
            viewModel.isInlineRenameActive = isInlineRenameActive
        }
    }
    public var hasActiveMarkedText: Bool {
        (activePanel?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
    public private(set) var activeDragID: UUID?
    public private(set) var activeStageDragID: UUID?
    public private(set) var draggingPayload: StagesBarDragPayload?
    public private(set) var thumbnails: [WindowID: CGImage] = [:] {
        didSet {
            viewModel.thumbnails = thumbnails
        }
    }
    public var configuration: StagesBarConfiguration {
        didSet {
            viewModel.isHorizontal = configuration.edge.isHorizontal
            if visibilityState.isVisible, let displayID = activeDisplayID {
                updatePanelFrame(forDisplayID: displayID)
            }
        }
    }
    public private(set) var previewStyle: StagesBarPreviewStyle = StagesBarPreviewStyle.load() {
        didSet {
            viewModel.previewStyle = previewStyle
        }
    }

    public func setPreviewStyle(_ style: StagesBarPreviewStyle) {
        guard style != previewStyle else { return }
        previewStyle = style
        style.save()
        if visibilityState.isVisible {
            if let displayID = activeDisplayID {
                updatePanelFrame(forDisplayID: displayID)
            } else if let monitor = resolveMonitor(forDisplayID: nil) {
                let frame = Self.panelFrame(
                    for: monitor.appKitVisibleFrame,
                    configuration: configuration,
                    cardCount: cards.count,
                    previewStyle: previewStyle
                )
                activePanel?.setFrame(frame, display: true)
            }
            scheduleThumbnailRefresh()
        }
    }

    public var isVisible: Bool {
        visibilityState.isVisible
    }

    /// 3-state visibility tier aligned with P2-3 (`.hidden` / `.peek` / `.revealed`).
    public var presentationTier: StagesBarPresentationTier {
        switch visibilityState {
        case .hidden:
            return .hidden
        case .hoverDwelling:
            return .peek
        case .visible, .hideScheduled:
            return .revealed
        }
    }

    /// Preview cycling (`Opt+Tab`) advancing highlighted Stage card while StagesBar is visible.
    public private(set) var previewStageIndex: Int = 0

    @discardableResult
    public func cyclePreviewStage(delta: Int = 1) -> StageID? {
        guard !cards.isEmpty else { return nil }
        let count = cards.count
        previewStageIndex = ((previewStageIndex + delta) % count + count) % count
        return cards[previewStageIndex].id
    }

    @ObservationIgnored
    private let stageManager: StageManager
    @ObservationIgnored
    public var onBeforeActivateWindow: (@MainActor (WindowID, StageID?) async -> Void)?
    @ObservationIgnored
    public var onWindowBehavior: (@MainActor (WindowID) -> Void)?

    public var allStages: [Stage] {
        stageManager.stages
    }

    public func assignedStageIDs(for windowID: WindowID) -> Set<StageID> {
        Set(stageManager.stages.filter { $0.windows.contains(windowID) }.map(\.id))
    }

    public func isWindowShownInAllStages(_ windowID: WindowID) -> Bool {
        stageManager.isWindowShownInAllStages(windowID)
    }

    public func stageSharingIneligibility(for windowID: WindowID) -> WindowStageSharingIneligibility? {
        stageManager.stageSharingIneligibility(for: windowID)
    }

    public func setOptionDragModifierActive(_ active: Bool) {
        if isOptionDragModifierActive != active {
            isOptionDragModifierActive = active
        }
    }

    public func setExternalDropTarget(stageID: StageID?, optionShare: Bool) {
        viewModel.externalDropTargetedStageID = stageID
        setOptionDragModifierActive(optionShare)
    }
    @ObservationIgnored
    private let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    private let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    private let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    private let thumbnailProvider: any StagesBarThumbnailProviding
    @ObservationIgnored
    private let windowAccessibility: (any WindowFrameApplying)?
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private let isPrimaryMouseButtonDown: (@MainActor @Sendable () -> Bool)?
    @ObservationIgnored
    private var sawMouseButtonDownDuringDrag = false
    @ObservationIgnored
    private var sawMouseButtonDownDuringStageDrag = false
    @ObservationIgnored
    public var isNativeFullscreenActiveProvider: (@MainActor () -> Bool)?
    @ObservationIgnored
    private let resources = StagesBarTeardownResources()

    public init(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        topologyProvider: any DisplayTopologyProviding,
        desktopExposure: (any DesktopExposureProviding)? = nil,
        thumbnailProvider: any StagesBarThumbnailProviding = PlaceholderStagesBarThumbnailProvider(),
        windowAccessibility: (any WindowFrameApplying)? = nil,
        configuration: StagesBarConfiguration = StagesBarConfiguration(),
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isPrimaryMouseButtonDown: (@MainActor @Sendable () -> Bool)? = nil
    ) {
        self.viewModel = StagesBarViewModel()
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.topologyProvider = topologyProvider
        self.desktopExposure = desktopExposure ?? stageManager.desktopExposure
        self.thumbnailProvider = thumbnailProvider
        self.windowAccessibility = windowAccessibility
        self.configuration = configuration
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.sleep = sleep
        self.isPrimaryMouseButtonDown = isPrimaryMouseButtonDown ?? (
            orderPanelsOnScreen ? { @MainActor @Sendable in (NSEvent.pressedMouseButtons & 1) != 0 } : nil
        )

        self.viewModel.controller = self
        self.viewModel.isHorizontal = configuration.edge.isHorizontal
        self.viewModel.isPinned = visibilityState.isPinned
        self.viewModel.previewStyle = previewStyle

        installSubscriptions()
        rebuildCards()
    }

    deinit {
        let taken = resources.takeAllForTeardown()
        taken.dwellTask?.cancel()
        taken.hideTask?.cancel()
        taken.refreshTask?.cancel()
        taken.thumbnailTask?.cancel()
        taken.exposureObserverTask?.cancel()
        taken.stageCancellable?.rawValue.cancel()
        taken.trackerCancellable?.rawValue.cancel()
        Self.removePanelObservers(taken.panelObservers)
        if let token = taken.exposureToken {
            taken.exposureProvider?.provider.removeObserver(token)
        }
        let allDragMonitors = taken.dragMonitors + taken.stageDragMonitors
        if !allDragMonitors.isEmpty {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    Self.removeDragMonitors(allDragMonitors)
                }
            } else {
                Task { @MainActor in
                    Self.removeDragMonitors(allDragMonitors)
                }
            }
        }
        let panelsToClose = [taken.panel?.panel, taken.retiringPanel?.panel].compactMap { $0 }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for panel in panelsToClose {
                    panel.onEditableTextMouseDown = nil
                    panel.detachContentAndClose()
                }
                activePanel = nil
                retiringPanel = nil
            }
        } else if !panelsToClose.isEmpty {
            Task { @MainActor in
                for panel in panelsToClose {
                    panel.onEditableTextMouseDown = nil
                    panel.detachContentAndClose()
                }
            }
        }
    }

    public func teardown() {
        endWindowDrag()
        endStageDrag()
        if let retiring = retiringPanel {
            retiringPanel = nil
            resources.setRetiringPanel(nil)
            retiring.onEditableTextMouseDown = nil
            retiring.detachContentAndClose()
        }
        hide()
        let taken = resources.takeAllForTeardown()
        taken.dwellTask?.cancel()
        taken.hideTask?.cancel()
        taken.refreshTask?.cancel()
        taken.thumbnailTask?.cancel()
        taken.exposureObserverTask?.cancel()
        taken.stageCancellable?.rawValue.cancel()
        taken.trackerCancellable?.rawValue.cancel()
        Self.removePanelObservers(taken.panelObservers)
        if let token = taken.exposureToken {
            taken.exposureProvider?.provider.removeObserver(token)
        }
        Self.removeDragMonitors(taken.dragMonitors)
        Self.removeDragMonitors(taken.stageDragMonitors)
        for panel in [taken.panel?.panel, taken.retiringPanel?.panel].compactMap({ $0 }) {
            panel.onEditableTextMouseDown = nil
            panel.detachContentAndClose()
        }
        activePanel = nil
        retiringPanel = nil
    }

    // MARK: - Visibility & Hot-Edge State Machine

    public func show(onDisplayID displayID: CGDirectDisplayID? = nil, pinned: Bool = false) {
        if !pinned && (desktopExposure.isExposureActive || (isNativeFullscreenActiveProvider?() ?? false)) {
            return
        }

        resources.setDwellTask(nil)
        resources.setHideTask(nil)

        guard let monitor = resolveMonitor(forDisplayID: displayID) else {
            return
        }

        rebuildCards()
        visibilityState = .visible(displayID: monitor.displayID, pinned: pinned)
        activeDisplayID = monitor.displayID
        presentPanel(on: monitor)
        scheduleThumbnailRefresh()
    }

    public func hide() {
        endInlineRename(force: true)
        endWindowDrag()
        endStageDrag()
        resources.setDwellTask(nil)
        resources.setHideTask(nil)
        resources.setThumbnailTask(nil)
        if !thumbnails.isEmpty {
            thumbnails.removeAll()
        }
        Self.removePanelObservers(resources.clearPanelObservers())

        visibilityState = .hidden
        activeDisplayID = nil

        if let panel = activePanel {
            activePanel = nil
            resources.setPanel(nil)
            panel.onEditableTextMouseDown = nil
            if orderPanelsOnScreen && !OpenStageMotionPreferences.shouldReduceMotion {
                if let previousRetiring = retiringPanel {
                    retiringPanel = nil
                    resources.setRetiringPanel(nil)
                    previousRetiring.onEditableTextMouseDown = nil
                    previousRetiring.detachContentAndClose()
                }
                retiringPanel = panel
                resources.setRetiringPanel(panel)
                let exitFrame = Self.slideOffsetFrame(for: panel.frame, edge: configuration.edge, offset: 14)
                NSAnimationContext.runAnimationGroup(
                    { context in
                        context.duration = 0.16
                        context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                        panel.animator().alphaValue = 0
                        panel.animator().setFrame(exitFrame, display: true)
                    },
                    completionHandler: { [weak self, weak panel] in
                        Task { @MainActor [weak self, weak panel] in
                            guard let panel else { return }
                            panel.detachContentAndClose()
                            if let self, self.retiringPanel === panel {
                                self.retiringPanel = nil
                                self.resources.setRetiringPanel(nil)
                            }
                        }
                    }
                )
            } else {
                panel.detachContentAndClose()
            }
        }
    }

    public func beginInlineRename() {
        guard visibilityState.isVisible, let panel = activePanel else { return }
        resources.setHideTask(nil)
        if case let .hideScheduled(displayID) = visibilityState {
            visibilityState = .visible(displayID: displayID, pinned: false)
        }
        isInlineRenameActive = true
        panel.allowsKeyFocus = true
        if orderPanelsOnScreen {
            panel.styleMask.remove(.nonactivatingPanel)
            NSApp?.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    public func endInlineRename(force: Bool = false) {
        if !force && hasActiveMarkedText {
            return
        }
        isInlineRenameActive = false
        guard let panel = activePanel else { return }
        panel.allowsKeyFocus = false
        if panel.firstResponder is NSTextView {
            panel.makeFirstResponder(nil)
        }
        if orderPanelsOnScreen {
            panel.styleMask.insert(.nonactivatingPanel)
            if panel.isKeyWindow && visibilityState.isVisible {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
        }
    }

    public func toggle(onDisplayID displayID: CGDirectDisplayID? = nil) {
        if visibilityState.isVisible {
            hide()
        } else {
            show(onDisplayID: displayID, pinned: true)
        }
    }

    public func setPinned(_ pinned: Bool) {
        if case let .visible(displayID, _) = visibilityState {
            visibilityState = .visible(displayID: displayID, pinned: pinned)
        } else if case let .hideScheduled(displayID) = visibilityState, pinned {
            resources.setHideTask(nil)
            visibilityState = .visible(displayID: displayID, pinned: true)
        }
    }

    public func handleCursorMoved(toCGPoint cgPoint: CGPoint) {
        let monitors = topologyProvider.connectedMonitors()
        let primaryHeight = (monitors.first(where: { $0.isMain }) ?? monitors.first)?.frame.height ?? 0
        let appKitPoint = CGPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
        handleCursorMoved(toAppKitPoint: appKitPoint)
    }

    public func handleCursorMoved(toAppKitPoint point: CGPoint) {
        let monitors = topologyProvider.connectedMonitors()
        let targetMonitor = monitors.first { $0.appKitFrame.contains(point) }
        let inHotEdge = targetMonitor.map {
            Self.isPoint(point, inHotEdgeOf: $0.appKitFrame, configuration: configuration)
        } ?? false

        if case .hidden = visibilityState, !isDraggingWindow, !isDraggingStage, !inHotEdge {
            return
        }

        if desktopExposure.isExposureActive || (isNativeFullscreenActiveProvider?() ?? false) {
            endWindowDrag()
            endStageDrag()
            resources.setDwellTask(nil)
            resources.setHideTask(nil)
            if !visibilityState.isPinned {
                hide()
            }
            return
        }

        if isDraggingWindow, let isPrimaryMouseButtonDown {
            if isPrimaryMouseButtonDown() {
                sawMouseButtonDownDuringDrag = true
            } else if sawMouseButtonDownDuringDrag {
                endWindowDrag()
            }
        }

        if isDraggingStage, let isPrimaryMouseButtonDown {
            if isPrimaryMouseButtonDown() {
                sawMouseButtonDownDuringStageDrag = true
            } else if sawMouseButtonDownDuringStageDrag {
                endStageDrag()
            }
        }

        let inChildWindow = activePanel?.childWindows?.contains(where: { $0.isVisible && $0.frame.contains(point) }) ?? false
        let inPanel = (activePanel?.frame.contains(point) ?? false) || inChildWindow

        if inPanel || isDraggingWindow || isDraggingStage || isInlineRenameActive || hasActiveMarkedText {
            resources.setHideTask(nil)
            if case let .hideScheduled(displayID) = visibilityState {
                visibilityState = .visible(displayID: displayID, pinned: false)
            }
            return
        }

        if inHotEdge, let monitor = targetMonitor {
            resources.setHideTask(nil)

            switch visibilityState {
            case .hidden:
                startHoverDwell(on: monitor)
            case let .hoverDwelling(existingDisplayID):
                if existingDisplayID != monitor.displayID {
                    startHoverDwell(on: monitor)
                }
            case let .visible(existingDisplayID, pinned):
                if !pinned && existingDisplayID != monitor.displayID {
                    activeDisplayID = monitor.displayID
                    visibilityState = .visible(displayID: monitor.displayID, pinned: false)
                    presentPanel(on: monitor)
                }
            case let .hideScheduled(existingDisplayID):
                if existingDisplayID != monitor.displayID {
                    activeDisplayID = monitor.displayID
                    visibilityState = .visible(displayID: monitor.displayID, pinned: false)
                    presentPanel(on: monitor)
                } else {
                    visibilityState = .visible(displayID: existingDisplayID, pinned: false)
                }
            }
            return
        }

        // Cursor is outside both hot-edge and panel, and not actively dragging.
        switch visibilityState {
        case .hoverDwelling:
            resources.setDwellTask(nil)
            visibilityState = .hidden
        case let .visible(displayID, pinned: false) where configuration.isAutoHideEnabled:
            scheduleAutoHide(for: displayID)
        case .visible, .hideScheduled, .hidden:
            break
        }
    }

    public func waitForPendingTransition() async {
        await resources.currentExposureObserverTask()?.value
        while let task = resources.currentDwellTask() ?? resources.currentHideTask() {
            await task.value
        }
    }

    // MARK: - Drag & Drop & Stage CRUD Actions

    @discardableResult
    public func beginWindowDrag(_ payload: StagesBarDragPayload) -> UUID {
        let token = UUID()
        activeDragID = token
        isDraggingWindow = true
        isOptionDragModifierActive = currentModifierFlagsProvider().contains(.option)
        draggingPayload = payload
        sawMouseButtonDownDuringDrag = isPrimaryMouseButtonDown?() ?? false
        resources.setHideTask(nil)
        if case let .hideScheduled(displayID) = visibilityState {
            visibilityState = .visible(displayID: displayID, pinned: false)
        }
        installDragMonitorsIfNeeded(for: token)
        return token
    }

    public func endWindowDrag(token: UUID? = nil) {
        if let token {
            guard activeDragID == token else { return }
        }
        activeDragID = nil
        isDraggingWindow = false
        isOptionDragModifierActive = false
        viewModel.externalDropTargetedStageID = nil
        draggingPayload = nil
        sawMouseButtonDownDuringDrag = false
        let removed = resources.clearDragMonitors()
        Self.removeDragMonitors(removed)
    }

    @discardableResult
    public func beginStageDrag(stageID: StageID? = nil) -> UUID {
        let token = UUID()
        activeStageDragID = token
        isDraggingStage = true
        draggingStageID = stageID
        previewStageOrder = stageID != nil ? cards.map(\.id) : nil
        reorderEdgeHint = nil
        didEvaluateHoverDuringStageDrag = false
        sawMouseButtonDownDuringStageDrag = isPrimaryMouseButtonDown?() ?? false
        resources.setHideTask(nil)
        if case let .hideScheduled(displayID) = visibilityState {
            visibilityState = .visible(displayID: displayID, pinned: false)
        }
        installStageDragMonitorsIfNeeded(for: token)
        return token
    }

    public func endStageDrag(token: UUID? = nil) {
        if let token {
            guard activeStageDragID == token else { return }
        }
        activeStageDragID = nil
        isDraggingStage = false
        draggingStageID = nil
        previewStageOrder = nil
        reorderEdgeHint = nil
        didEvaluateHoverDuringStageDrag = false
        sawMouseButtonDownDuringStageDrag = false
        let removed = resources.clearStageDragMonitors()
        Self.removeDragMonitors(removed)
    }

    @discardableResult
    public func updateStageReorderHover(
        targetStageID: StageID,
        axisPosition: CGFloat,
        targetExtent: CGFloat,
        sourceExtent: CGFloat? = nil,
        spacing: CGFloat = StagesBarStageReorderLogic.defaultCardSpacing
    ) -> Bool {
        guard isDraggingStage, let draggedID = draggingStageID else { return false }
        didEvaluateHoverDuringStageDrag = true
        if draggedID == targetStageID {
            if reorderEdgeHint != nil {
                reorderEdgeHint = nil
            }
            return false
        }
        let currentOrder = previewStageOrder ?? cards.map(\.id)
        let evaluation = StagesBarStageReorderLogic.evaluateHover(
            currentOrder: currentOrder,
            draggedID: draggedID,
            targetID: targetStageID,
            axisPosition: axisPosition,
            targetExtent: targetExtent,
            sourceExtent: sourceExtent,
            spacing: spacing
        )
        if let updatedOrder = evaluation.updatedOrder {
            previewStageOrder = updatedOrder
            reorderEdgeHint = nil
            if orderPanelsOnScreen {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            return true
        }
        let nextHint = evaluation.edgeHint.map { StagesBarReorderEdgeHint(stageID: targetStageID, edge: $0) }
        if reorderEdgeHint != nextHint {
            reorderEdgeHint = nextHint
        }
        return false
    }

    public func clearStageReorderEdgeHint(for targetStageID: StageID? = nil) {
        guard let current = reorderEdgeHint else { return }
        if targetStageID == nil || current.stageID == targetStageID {
            reorderEdgeHint = nil
        }
    }

    @discardableResult
    public func previewMoveDraggedStageToEnd() -> Bool {
        guard isDraggingStage, let draggedID = draggingStageID else { return false }
        didEvaluateHoverDuringStageDrag = true
        let currentOrder = previewStageOrder ?? cards.map(\.id)
        guard let updatedOrder = StagesBarStageReorderLogic.moveToEnd(
            currentOrder: currentOrder,
            draggedID: draggedID
        ) else {
            reorderEdgeHint = nil
            return false
        }
        previewStageOrder = updatedOrder
        reorderEdgeHint = nil
        if orderPanelsOnScreen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        return true
    }

    @discardableResult
    public func commitStageReorderPreview(
        draggedStageID: StageID? = nil,
        fallbackTargetID: StageID? = nil
    ) -> Bool {
        defer { endStageDrag() }
        guard let sourceID = draggedStageID ?? draggingStageID else { return false }
        let canonicalOrder = stageManager.stages.map(\.id)
        guard let targetOrder = StagesBarStageReorderLogic.resolvedCommitOrder(
            canonicalOrder: canonicalOrder,
            previewOrder: previewStageOrder,
            draggedID: sourceID,
            fallbackTargetID: fallbackTargetID,
            allowFallback: !didEvaluateHoverDuringStageDrag
        ) else {
            return false
        }
        do {
            try stageManager.reorderStages(targetOrder)
            rebuildCards()
            return true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar commitStageReorderPreview(\(sourceID.rawValue.uuidString)) failed: \(error.localizedDescription)"
            )
            return false
        }
    }

    @discardableResult
    public func reorderStage(_ sourceID: StageID, onto targetID: StageID) -> Bool {
        defer { endStageDrag() }
        guard sourceID != targetID else { return false }
        var orderedIDs = stageManager.stages.map(\.id)
        guard let sourceIndex = orderedIDs.firstIndex(of: sourceID),
              let targetIndex = orderedIDs.firstIndex(of: targetID) else {
            return false
        }
        let moved = orderedIDs.remove(at: sourceIndex)
        orderedIDs.insert(moved, at: targetIndex)
        do {
            try stageManager.reorderStages(orderedIDs)
            rebuildCards()
            return true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar reorderStage(\(sourceID.rawValue.uuidString) -> \(targetID.rawValue.uuidString)) failed: \(error.localizedDescription)"
            )
            return false
        }
    }

    @discardableResult
    public func switchToStage(_ stageID: StageID) async -> StageSwitchResult? {
        let result = try? await stageManager.switchToStage(stageID, reason: .stagesBar)
        rebuildCards()
        return result
    }

    @discardableResult
    public func createStage(
        name: String? = nil,
        mode: DefaultWindowMode = .native,
        switchToNewStage: Bool = true
    ) async -> Stage? {
        let resolvedName = name ?? String(
            format: L10n.string("stagesbar.default_stage_name", fallback: "Stage %d"),
            stageManager.stages.count + 1
        )
        let created = try? await stageManager.createStage(
            name: resolvedName,
            mode: mode,
            switchToNewStage: switchToNewStage
        )
        rebuildCards()
        return created
    }

    public func renameStage(_ stageID: StageID, to newName: String) {
        try? stageManager.renameStage(id: stageID, name: newName)
        endInlineRename(force: true)
        rebuildCards()
    }

    public func deleteStage(_ stageID: StageID) async {
        try? await stageManager.deleteStage(id: stageID, moveWindowsTo: nil)
        rebuildCards()
    }

    public func setStageMode(_ stageID: StageID, mode: DefaultWindowMode) {
        try? stageManager.setStageMode(id: stageID, mode: mode)
        rebuildCards()
    }

    public func focusWindow(_ windowID: WindowID, inStage stageID: StageID) async {
        await onBeforeActivateWindow?(windowID, stageID)
        if !stageManager.isWindowCurrentlyVisibleInStage(windowID, stageID: stageID) {
            let scope = stageManager.recommendedWindowFocusSwitchScope(forWindowID: windowID, inStageID: stageID)
            let result = try? await stageManager.switchToStage(stageID, scope: scope, reason: .stagesBar)
            switch result {
            case .switched, .alreadyActive:
                break
            case .deferred, .coalesced, .cancelled, .none:
                rebuildCards()
                return
            }
        }
        await stageManager.ensureWindowVisible(windowID)
        try? await windowAccessibility?.raiseWindow(windowID)
        try? await windowAccessibility?.focusWindow(windowID)
        if orderPanelsOnScreen {
            let pid = windowTracker.window(for: windowID)?.pid
                ?? stageManager.stage(for: stageID)?.windowRecords[windowID]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(windowID)
            if let pid, pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                if app.isHidden {
                    app.unhide()
                }
                NSApp?.yieldActivation(to: app)
                _ = app.activate()
            }
        }
        rebuildCards()
    }

    public func closeWindow(_ windowID: WindowID) async {
        try? await windowAccessibility?.closeWindow(windowID)
        await windowTracker.refreshNow()
        rebuildCards()
    }

    @discardableResult
    public func moveWindow(_ windowID: WindowID, toStage targetStageID: StageID) async -> Bool {
        guard windowTracker.window(for: windowID) != nil || stageManager.stageContaining(windowID: windowID) != nil else {
            OpenStageLog.ui.warning(
                "StagesBar moveWindow(\(windowID.rawValue)) ignored: window does not exist in tracker or stages"
            )
            endWindowDrag()
            return false
        }
        let moved: Bool
        do {
            try await stageManager.moveWindow(windowID, toStageID: targetStageID, atZIndex: nil)
            moved = true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar moveWindow(\(windowID.rawValue)) to stage \(targetStageID.rawValue.uuidString) failed: \(error.localizedDescription)"
            )
            moved = false
        }
        endWindowDrag()
        rebuildCards()
        return moved
    }

    @discardableResult
    public func shareWindow(_ windowID: WindowID, toStage targetStageID: StageID) async -> Bool {
        guard windowTracker.window(for: windowID) != nil || stageManager.stageContaining(windowID: windowID) != nil else {
            OpenStageLog.ui.warning(
                "StagesBar shareWindow(\(windowID.rawValue)) ignored: window does not exist in tracker or stages"
            )
            endWindowDrag()
            return false
        }
        let shared: Bool
        do {
            try await stageManager.shareWindow(windowID, toStageID: targetStageID, atZIndex: nil)
            shared = true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar shareWindow(\(windowID.rawValue)) to stage \(targetStageID.rawValue.uuidString) failed: \(error.localizedDescription)"
            )
            shared = false
        }
        endWindowDrag()
        rebuildCards()
        return shared
    }

    @discardableResult
    public func setWindowStages(
        _ windowID: WindowID,
        stageIDs: [StageID],
        showInAllStages: Bool
    ) async -> Bool {
        let updated: Bool
        do {
            try await stageManager.setWindowStages(
                windowID,
                stageIDs: stageIDs,
                showInAllStages: showInAllStages
            )
            updated = true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar setWindowStages(\(windowID.rawValue)) failed: \(error.localizedDescription)"
            )
            updated = false
        }
        rebuildCards()
        return updated
    }

    @discardableResult
    public func removeWindow(_ windowID: WindowID, fromStage stageID: StageID) async -> Bool {
        let removed: Bool
        do {
            try await stageManager.removeWindow(windowID, fromStageID: stageID)
            removed = true
        } catch {
            OpenStageLog.ui.warning(
                "StagesBar removeWindow(\(windowID.rawValue)) from stage \(stageID.rawValue.uuidString) failed: \(error.localizedDescription)"
            )
            removed = false
        }
        rebuildCards()
        return removed
    }

    public func handleDrop(
        _ payload: StagesBarDragPayload,
        ontoStage targetStageID: StageID,
        optionShare: Bool? = nil
    ) async -> Bool {
        guard stageManager.stage(for: targetStageID) != nil else {
            endWindowDrag()
            return false
        }
        let shouldShare = optionShare ?? (currentModifierFlagsProvider().contains(.option) || isOptionDragModifierActive)
        if shouldShare {
            return await shareWindow(payload.windowID, toStage: targetStageID)
        }
        return await moveWindow(payload.windowID, toStage: targetStageID)
    }

    public func refreshThumbnails(
        maxSize: CGSize = CGSize(width: 96, height: 64),
        onlyFrontmostPerApp: Bool = false
    ) async {
        let activeWindowIDs: Set<WindowID>
        if onlyFrontmostPerApp {
            activeWindowIDs = Set(cards.flatMap { $0.appGroups.map(\.frontmostWindowID) })
        } else {
            activeWindowIDs = Set(cards.flatMap { $0.windows.map(\.windowID) })
        }
        guard !activeWindowIDs.isEmpty else {
            if !thumbnails.isEmpty {
                thumbnails.removeAll()
            }
            return
        }

        var updated = thumbnails.filter { activeWindowIDs.contains($0.key) }
        let sortedIDs = activeWindowIDs.sorted(by: { $0.rawValue < $1.rawValue })
        let provider = self.thumbnailProvider
        let maxConcurrent = 4
        await withTaskGroup(of: (WindowID, CGImage?).self) { group in
            var nextIndex = 0
            let initialCount = min(maxConcurrent, sortedIDs.count)
            while nextIndex < initialCount {
                let wid = sortedIDs[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return (wid, nil) }
                    let img = await provider.thumbnail(for: wid, maxSize: maxSize)
                    return (wid, img)
                }
            }
            while let (wid, image) = await group.next() {
                if let image {
                    updated[wid] = image
                }
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if nextIndex < sortedIDs.count {
                    let nextWID = sortedIDs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (nextWID, nil) }
                        let img = await provider.thumbnail(for: nextWID, maxSize: maxSize)
                        return (nextWID, img)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return }
        let currentWindowIDs = Set(cards.flatMap { $0.windows.map(\.windowID) })
        thumbnails = updated.filter { currentWindowIDs.contains($0.key) }
    }

    public func rebuildCards() {
        let trackedByID = Dictionary(uniqueKeysWithValues: windowTracker.windows.map { ($0.windowID, $0) })
        let activeID = stageManager.activeStageID
        var sharedCountByWindow: [WindowID: Int] = [:]
        for stage in stageManager.stages {
            for wid in stage.windows {
                sharedCountByWindow[wid, default: 0] += 1
            }
        }
        cards = stageManager.stages.map { stage in
            let items = stage.windows.map { wid -> StageCardWindowItem in
                let sharedCount = sharedCountByWindow[wid] ?? 1
                if let tracked = trackedByID[wid] {
                    return StageCardWindowItem(
                        windowID: wid,
                        title: tracked.title,
                        appName: tracked.appName,
                        bundleIdentifier: tracked.bundleIdentifier,
                        isFocused: stage.focusedWindowID == wid || tracked.isFocused,
                        isMinimized: tracked.isMinimized,
                        isFullscreen: tracked.isFullscreen,
                        sharedStageCount: sharedCount
                    )
                }
                let record = stage.windowRecords[wid]
                return StageCardWindowItem(
                    windowID: wid,
                    title: record?.title ?? "",
                    appName: record?.appName,
                    bundleIdentifier: record?.bundleIdentifier,
                    isFocused: stage.focusedWindowID == wid,
                    isMinimized: record?.isMinimized ?? false,
                    isFullscreen: record?.isNativeFullScreen ?? false,
                    sharedStageCount: sharedCount
                )
            }
            return StageCardViewModel(
                id: stage.id,
                name: stage.name,
                mode: stage.mode,
                orderIndex: stage.orderIndex,
                isActive: stage.id == activeID,
                isPinned: stage.isPinned,
                windows: items
            )
        }
        let activeWindowIDs = Set(cards.flatMap { $0.windows.map(\.windowID) })
        if !thumbnails.isEmpty {
            thumbnails = thumbnails.filter { activeWindowIDs.contains($0.key) }
        }
        if activePanel != nil {
            if let displayID = activeDisplayID {
                updatePanelFrame(forDisplayID: displayID)
            } else if let monitor = resolveMonitor(forDisplayID: nil) {
                let frame = Self.panelFrame(
                    for: monitor.appKitVisibleFrame,
                    configuration: configuration,
                    cardCount: cards.count,
                    previewStyle: previewStyle
                )
                if activePanel?.frame != frame {
                    activePanel?.setFrame(frame, display: true)
                }
            }
        }
    }

    // MARK: - Geometry Helpers

    public nonisolated static func panelFrame(
        for appKitVisibleFrame: CGRect,
        configuration: StagesBarConfiguration,
        cardCount: Int? = nil,
        previewStyle: StagesBarPreviewStyle = .list
    ) -> CGRect {
        let margin = configuration.margin
        let maxW = max(80, appKitVisibleFrame.width - margin * 2)
        let maxH = max(80, appKitVisibleFrame.height - margin * 2)

        let rawRect: CGRect
        switch configuration.edge {
        case .left:
            let width = min(configuration.panelWidth, maxW)
            let height = min(maxH, max(120, appKitVisibleFrame.height * configuration.panelHeightRatio))
            let x = appKitVisibleFrame.minX + margin
            let y = appKitVisibleFrame.midY - height / 2.0
            rawRect = CGRect(x: x, y: y, width: width, height: height)

        case .right:
            let width = min(configuration.panelWidth, maxW)
            let height = min(maxH, max(120, appKitVisibleFrame.height * configuration.panelHeightRatio))
            let x = appKitVisibleFrame.maxX - margin - width
            let y = appKitVisibleFrame.midY - height / 2.0
            rawRect = CGRect(x: x, y: y, width: width, height: height)

        case .bottom:
            let maxAllowedW = min(maxW, max(160, appKitVisibleFrame.width * configuration.panelHeightRatio))
            let baseHorizontalHeight: CGFloat = min(184, max(148, configuration.panelWidth * 0.78))
            let targetHorizontalHeight: CGFloat = (previewStyle == .collage || previewStyle == .thumbnails)
                ? min(212, max(baseHorizontalHeight, 206))
                : baseHorizontalHeight
            let width: CGFloat
            let height: CGFloat
            if let cardCount {
                width = min(maxAllowedW, max(320, CGFloat(max(1, cardCount)) * 258 + 34))
                height = min(maxH, targetHorizontalHeight)
            } else {
                width = maxAllowedW
                height = min(maxH, targetHorizontalHeight)
            }
            let x = appKitVisibleFrame.midX - width / 2.0
            let y = appKitVisibleFrame.minY + margin
            rawRect = CGRect(x: x, y: y, width: width, height: height)

        case .top:
            let maxAllowedW = min(maxW, max(160, appKitVisibleFrame.width * configuration.panelHeightRatio))
            let baseHorizontalHeight: CGFloat = min(184, max(148, configuration.panelWidth * 0.78))
            let targetHorizontalHeight: CGFloat = (previewStyle == .collage || previewStyle == .thumbnails)
                ? min(212, max(baseHorizontalHeight, 206))
                : baseHorizontalHeight
            let width: CGFloat
            let height: CGFloat
            if let cardCount {
                width = min(maxAllowedW, max(320, CGFloat(max(1, cardCount)) * 258 + 34))
                height = min(maxH, targetHorizontalHeight)
            } else {
                width = maxAllowedW
                height = min(maxH, targetHorizontalHeight)
            }
            let x = appKitVisibleFrame.midX - width / 2.0
            let notchClearance: CGFloat = max(margin, 14)
            let y = appKitVisibleFrame.maxY - notchClearance - height
            rawRect = CGRect(x: x, y: y, width: width, height: height)
        }

        let clampedX = min(
            max(appKitVisibleFrame.minX, rawRect.origin.x),
            max(appKitVisibleFrame.minX, appKitVisibleFrame.maxX - rawRect.width)
        )
        let clampedY = min(
            max(appKitVisibleFrame.minY, rawRect.origin.y),
            max(appKitVisibleFrame.minY, appKitVisibleFrame.maxY - rawRect.height)
        )
        return CGRect(x: clampedX, y: clampedY, width: rawRect.width, height: rawRect.height)
    }

    public nonisolated static func isPoint(
        _ appKitPoint: CGPoint,
        inHotEdgeOf appKitFrame: CGRect,
        configuration: StagesBarConfiguration
    ) -> Bool {
        guard appKitFrame.contains(appKitPoint) else { return false }
        let t = configuration.hotEdgeThickness
        switch configuration.edge {
        case .left:
            return appKitPoint.x <= appKitFrame.minX + t
        case .right:
            return appKitPoint.x >= appKitFrame.maxX - t
        case .bottom:
            return appKitPoint.y <= appKitFrame.minY + t
        case .top:
            return appKitPoint.y >= appKitFrame.maxY - t
        }
    }

    // MARK: - Private Implementation

    private func startHoverDwell(on monitor: MonitorSnapshot) {
        let targetDisplayID = monitor.displayID
        visibilityState = .hoverDwelling(displayID: targetDisplayID)

        let delay = configuration.autoShowDwellDuration
        let sleepFn = self.sleep
        let task = Task { @MainActor [weak self] in
            do {
                try await sleepFn(delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.resources.setDwellTask(nil)
            guard !self.desktopExposure.isExposureActive,
                  case .hoverDwelling(let pendingID) = self.visibilityState,
                  pendingID == targetDisplayID else {
                return
            }
            self.show(onDisplayID: targetDisplayID, pinned: false)
        }
        resources.setDwellTask(task)
    }

    private func scheduleAutoHide(for displayID: CGDirectDisplayID) {
        guard !isInlineRenameActive && !hasActiveMarkedText else {
            resources.setHideTask(nil)
            if case let .hideScheduled(existingID) = visibilityState {
                visibilityState = .visible(displayID: existingID, pinned: false)
            }
            return
        }
        visibilityState = .hideScheduled(displayID: displayID)

        let delay = configuration.autoHideDelay
        let sleepFn = self.sleep
        let task = Task { @MainActor [weak self] in
            do {
                try await sleepFn(delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.resources.setHideTask(nil)
            guard !self.isDraggingWindow,
                  !self.isDraggingStage,
                  !self.isInlineRenameActive,
                  !self.hasActiveMarkedText,
                  case .hideScheduled = self.visibilityState else {
                return
            }
            self.hide()
        }
        resources.setHideTask(task)
    }

    private static func slideOffsetFrame(
        for targetFrame: CGRect,
        edge: StagesBarEdge,
        offset: CGFloat
    ) -> CGRect {
        switch edge {
        case .left:
            return targetFrame.offsetBy(dx: -offset, dy: 0)
        case .right:
            return targetFrame.offsetBy(dx: offset, dy: 0)
        case .bottom:
            return targetFrame.offsetBy(dx: 0, dy: -offset)
        case .top:
            return targetFrame.offsetBy(dx: 0, dy: offset)
        }
    }

    private func presentPanel(on monitor: MonitorSnapshot) {
        let frame = Self.panelFrame(
            for: monitor.appKitVisibleFrame,
            configuration: configuration,
            cardCount: cards.count,
            previewStyle: previewStyle
        )
        if let retiring = retiringPanel {
            retiringPanel = nil
            resources.setRetiringPanel(nil)
            retiring.onEditableTextMouseDown = nil
            retiring.detachContentAndClose()
        }

        let panel: StagesBarPanel
        let isFreshPanel: Bool
        if let existing = activePanel {
            isFreshPanel = false
            panel = existing
            panel.setFrame(frame, display: true)
        } else {
            isFreshPanel = true
            let created = StagesBarPanel(
                contentRect: frame,
                cornerRadius: ObsidianTheme.panelCornerRadius,
                glassStyle: .hud,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.level = .floating
            created.collectionBehavior = [.ignoresCycle, .transient]
            created.onEditableTextMouseDown = { [weak self] in
                self?.beginInlineRename()
            }
            let hostingView = NSHostingView(
                rootView: StagesBarView(viewModel: viewModel)
                    .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
            )
            hostingView.sizingOptions = []
            created.setGlassContent(hostingView)
            activePanel = created
            resources.setPanel(created)
            installPanelObservers(for: created)
            panel = created
        }

        if orderPanelsOnScreen {
            if isFreshPanel {
                let startFrame = Self.slideOffsetFrame(for: frame, edge: configuration.edge, offset: 18)
                panel.alphaValue = 0
                panel.setFrame(startFrame, display: false)
                if isInlineRenameActive {
                    panel.allowsKeyFocus = true
                    panel.styleMask.remove(.nonactivatingPanel)
                    NSApp?.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                } else {
                    panel.orderFrontRegardless()
                }
                if OpenStageMotionPreferences.shouldReduceMotion {
                    panel.alphaValue = 1.0
                    panel.setFrame(frame, display: true)
                } else {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.20
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1.0
                        panel.animator().setFrame(frame, display: true)
                    }
                }
            } else {
                panel.alphaValue = 1.0
                if isInlineRenameActive {
                    panel.allowsKeyFocus = true
                    panel.styleMask.remove(.nonactivatingPanel)
                    NSApp?.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                } else {
                    panel.orderFrontRegardless()
                }
            }
        }
    }

    private func installPanelObservers(for panel: StagesBarPanel) {
        let resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.endInlineRename(force: false)
            }
        }
        let endEditingObserver = NotificationCenter.default.addObserver(
            forName: NSText.didEndEditingNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak panel] notification in
            nonisolated(unsafe) let rawObject = notification.object
            MainActor.assumeIsolated {
                guard let self, let panel, self.activePanel === panel else { return }
                if let textView = rawObject as? NSView, textView.window === panel {
                    self.endInlineRename(force: false)
                }
            }
        }
        let stale = resources.replacePanelObservers([resignObserver, endEditingObserver])
        Self.removePanelObservers(stale)
    }

    private func installDragMonitorsIfNeeded(for token: UUID) {
        let previous = resources.clearDragMonitors()
        Self.removeDragMonitors(previous)

        guard orderPanelsOnScreen else { return }

        var newMonitors: [Any] = []
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .keyDown, .flagsChanged, .leftMouseDragged],
            handler: { [weak self] event in
                if event.type == .leftMouseUp || (event.type == .keyDown && event.keyCode == 53) {
                    Task { @MainActor [weak self] in
                        self?.endWindowDrag(token: token)
                    }
                } else if event.type == .flagsChanged || event.type == .leftMouseDragged {
                    let optionDown = event.modifierFlags.contains(.option)
                    Task { @MainActor [weak self] in
                        guard let self, self.activeDragID == token else { return }
                        self.setOptionDragModifierActive(optionDown)
                    }
                }
                return event
            }
        ) {
            newMonitors.append(local)
        }

        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseUp, .flagsChanged, .leftMouseDragged],
            handler: { [weak self] event in
                if event.type == .leftMouseUp {
                    Task { @MainActor [weak self] in
                        self?.endWindowDrag(token: token)
                    }
                } else {
                    let optionDown = event.modifierFlags.contains(.option)
                    Task { @MainActor [weak self] in
                        guard let self, self.activeDragID == token else { return }
                        self.setOptionDragModifierActive(optionDown)
                    }
                }
            }
        ) {
            newMonitors.append(global)
        }

        let stale = resources.replaceDragMonitors(newMonitors)
        Self.removeDragMonitors(stale)
    }

    private func installStageDragMonitorsIfNeeded(for token: UUID) {
        let previous = resources.clearStageDragMonitors()
        Self.removeDragMonitors(previous)

        guard orderPanelsOnScreen else { return }

        var newMonitors: [Any] = []
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .mouseMoved, .keyDown], handler: { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.endStageDrag(token: token)
                }
            } else if event.type == .leftMouseUp {
                // Allow DropDelegate.performDrop to commit previewStageOrder synchronously before cleanup.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    self?.endStageDrag(token: token)
                }
            } else if event.type == .mouseMoved && (NSEvent.pressedMouseButtons & 1) == 0 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(80))
                    self?.endStageDrag(token: token)
                }
            }
            return event
        }) {
            newMonitors.append(local)
        }

        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .mouseMoved], handler: { [weak self] event in
            if event.type == .leftMouseUp {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    self?.endStageDrag(token: token)
                }
            } else if event.type == .mouseMoved && (NSEvent.pressedMouseButtons & 1) == 0 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(80))
                    self?.endStageDrag(token: token)
                }
            }
        }) {
            newMonitors.append(global)
        }

        let stale = resources.replaceStageDragMonitors(newMonitors)
        Self.removeDragMonitors(stale)
    }

    private static func removeDragMonitors(_ monitors: [StagesBarDragMonitorBox]) {
        for box in monitors {
            NSEvent.removeMonitor(box.monitor)
        }
    }

    private nonisolated static func removePanelObservers(_ observers: [StagesBarObserverBox]) {
        for box in observers {
            NotificationCenter.default.removeObserver(box.observer)
        }
    }

    private func updatePanelFrame(forDisplayID displayID: CGDirectDisplayID) {
        guard let monitor = resolveMonitor(forDisplayID: displayID) else { return }
        let frame = Self.panelFrame(
            for: monitor.appKitVisibleFrame,
            configuration: configuration,
            cardCount: cards.count,
            previewStyle: previewStyle
        )
        activePanel?.setFrame(frame, display: true)
    }

    private func resolveMonitor(forDisplayID displayID: CGDirectDisplayID?) -> MonitorSnapshot? {
        if let displayID, let matched = topologyProvider.monitor(for: displayID) {
            return matched
        }
        let monitors = topologyProvider.connectedMonitors()
        return monitors.first(where: { $0.isMain }) ?? monitors.first
    }

    private func scheduleThumbnailRefresh() {
        guard previewStyle == .thumbnails || previewStyle == .collage else {
            if !thumbnails.isEmpty { thumbnails.removeAll() }
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            await self?.refreshThumbnails(
                maxSize: CGSize(width: 208, height: 132),
                onlyFrontmostPerApp: true
            )
        }
        resources.setThumbnailTask(task)
    }

    private func handleExposureChanged(isActive: Bool) {
        if isActive {
            endInlineRename(force: true)
            endWindowDrag()
            endStageDrag()
            resources.setDwellTask(nil)
            resources.setHideTask(nil)
            if !visibilityState.isPinned {
                hide()
            }
        }
    }

    private func installSubscriptions() {
        let stageCancellable = Self.subscribeStageEvents(
            publisher: stageManager.eventsPublisher,
            resources: resources,
            controller: self
        )
        let trackerCancellable = Self.subscribeTrackerEvents(
            publisher: windowTracker.windowsPublisher,
            resources: resources,
            controller: self
        )
        resources.setCancellables(stage: stageCancellable, tracker: trackerCancellable)

        let token = Self.subscribeExposure(
            provider: desktopExposure,
            resources: resources,
            controller: self
        )
        resources.setExposure(token: token, provider: desktopExposure)
    }

    private nonisolated static func subscribeStageEvents(
        publisher: AnyPublisher<StageManagerEvent, Never>,
        resources: StagesBarResourcesAlias,
        controller: StagesBarController
    ) -> AnyCancellable {
        publisher
            .sink { [weak controller, resources] _ in
                let task = Task { @MainActor [weak controller] in
                    guard !Task.isCancelled else { return }
                    controller?.rebuildCards()
                }
                resources.setRefreshTask(task)
            }
    }

    private nonisolated static func subscribeTrackerEvents(
        publisher: AnyPublisher<[TrackedWindow], Never>,
        resources: StagesBarResourcesAlias,
        controller: StagesBarController
    ) -> AnyCancellable {
        publisher
            .dropFirst()
            .sink { [weak controller, resources] _ in
                let task = Task { @MainActor [weak controller] in
                    guard !Task.isCancelled else { return }
                    controller?.rebuildCards()
                }
                resources.setRefreshTask(task)
            }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: StagesBarResourcesAlias,
        controller: StagesBarController
    ) -> UUID {
        provider.addObserver { [weak controller, resources] isActive in
            let task = Task { @MainActor [weak controller] in
                guard !Task.isCancelled else { return }
                controller?.handleExposureChanged(isActive: isActive)
            }
            resources.setExposureObserverTask(task)
        }
    }
}

private typealias StagesBarResourcesAlias = StagesBarTeardownResources
