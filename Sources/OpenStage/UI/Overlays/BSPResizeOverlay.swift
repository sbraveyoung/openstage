import AppKit
import OpenStageLayout
import OpenStageSystem
import CoreGraphics
import Observation
import os
import SwiftUI

/// Immutable view model for a single interactive BSP/Bento divider handle.
public struct BSPResizeHandleModel: Identifiable, Sendable, Equatable {
    public var id: UUID { splitID }
    public let splitID: UUID
    public let axis: TileSplitAxis
    public let ratio: CGFloat
    public let containerCGFrame: CGRect
    public let handleCGFrame: CGRect
    public let appKitFrame: CGRect
    public let isDragging: Bool
    public let isLocked: Bool
    public let visibleThickness: CGFloat

    public init(
        splitID: UUID,
        axis: TileSplitAxis,
        ratio: CGFloat,
        containerCGFrame: CGRect,
        handleCGFrame: CGRect,
        appKitFrame: CGRect,
        isDragging: Bool = false,
        isLocked: Bool = false,
        visibleThickness: CGFloat = 4.0
    ) {
        self.splitID = splitID
        self.axis = axis
        self.ratio = ratio
        self.containerCGFrame = containerCGFrame
        self.handleCGFrame = handleCGFrame
        self.appKitFrame = appKitFrame
        self.isDragging = isDragging
        self.isLocked = isLocked
        self.visibleThickness = min(max(4.0, visibleThickness), 24.0)
    }
}

/// View model for a 4-pane junction handle where a horizontal and vertical BSP divider intersect (P3-4).
public struct BSPJunctionHandleModel: Identifiable, Sendable, Equatable {
    public var id: String { "\(horizontalSplitID.uuidString)#\(verticalSplitID.uuidString)" }
    public let horizontalSplitID: UUID
    public let verticalSplitID: UUID
    public let intersectionCGPoint: CGPoint
    public let appKitFrame: CGRect

    public init(
        horizontalSplitID: UUID,
        verticalSplitID: UUID,
        intersectionCGPoint: CGPoint,
        appKitFrame: CGRect
    ) {
        self.horizontalSplitID = horizontalSplitID
        self.verticalSplitID = verticalSplitID
        self.intersectionCGPoint = intersectionCGPoint
        self.appKitFrame = appKitFrame
    }
}

/// Interactive circular knob rendered at a 4-pane horizontal×vertical BSP divider junction (P3-4).
public struct BSPJunctionHandleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let model: BSPJunctionHandleModel
    public let onDragChanged: @MainActor (CGSize) -> Void
    public let onDragEnded: @MainActor (CGSize) -> Void

    @State private var isDragging: Bool = false
    @State private var isHovered: Bool = false

    public init(
        model: BSPJunctionHandleModel,
        onDragChanged: @escaping @MainActor (CGSize) -> Void,
        onDragEnded: @escaping @MainActor (CGSize) -> Void
    ) {
        self.model = model
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        Circle()
            .fill(isDragging ? accent.opacity(0.9) : accent.opacity(0.65))
            .overlay(
                Circle()
                    .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.0)
            )
            .frame(width: 10, height: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
            .opacity((isHovered || isDragging) ? 1.0 : 0.0)
            .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered || isDragging)
            .onHover { hovering in
                isHovered = hovering
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        isDragging = true
                        onDragChanged(value.translation)
                    }
                    .onEnded { value in
                        isDragging = false
                        onDragEnded(value.translation)
                    }
            )
    }
}

/// Coordinates reference-counted `NSCursor` push/pop across multiple BSP divider handles
/// so rapidly moving between handles never corrupts the AppKit cursor stack.
@MainActor
private final class BSPResizeCursorCoordinator {
    private var activeAxesBySplitID: [UUID: TileSplitAxis] = [:]
    private var pushedAxis: TileSplitAxis?

    func updateHover(splitID: UUID, axis: TileSplitAxis, hovering: Bool) {
        if hovering {
            activeAxesBySplitID[splitID] = axis
            if pushedAxis == nil {
                Self.cursor(for: axis).push()
                pushedAxis = axis
            } else if pushedAxis != axis {
                Self.cursor(for: axis).set()
                pushedAxis = axis
            }
        } else {
            guard activeAxesBySplitID.removeValue(forKey: splitID) != nil else { return }
            if let nextAxis = activeAxesBySplitID.values.first {
                if pushedAxis != nextAxis {
                    Self.cursor(for: nextAxis).set()
                    pushedAxis = nextAxis
                }
            } else if pushedAxis != nil {
                NSCursor.pop()
                pushedAxis = nil
            }
        }
    }

    func reset() {
        activeAxesBySplitID.removeAll()
        if pushedAxis != nil {
            NSCursor.pop()
            pushedAxis = nil
        }
    }

    private static func cursor(for axis: TileSplitAxis) -> NSCursor {
        axis == .horizontal ? .resizeLeftRight : .resizeUpDown
    }
}

/// Interactive stealth pill handle rendered along a BSP split divider (invisible when idle, appears on hover/drag).
public struct BSPResizeHandleView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let model: BSPResizeHandleModel
    public let onDragChanged: @MainActor (CGSize) -> Void
    public let onDragEnded: @MainActor (CGSize) -> Void
    private let onHoverChanged: (@MainActor (UUID, TileSplitAxis, Bool) -> Void)?

    @State private var isHovered: Bool = false
    @State private var cursorPushed: Bool = false

    public init(
        model: BSPResizeHandleModel,
        onDragChanged: @escaping @MainActor (CGSize) -> Void,
        onDragEnded: @escaping @MainActor (CGSize) -> Void,
        onHoverChanged: (@MainActor (UUID, TileSplitAxis, Bool) -> Void)? = nil
    ) {
        self.model = model
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onHoverChanged = onHoverChanged
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        ZStack {
            Capsule(style: .continuous)
                .fill(model.isDragging ? accent.opacity(0.9) : accent.opacity(0.55))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(model.isDragging ? 0.55 : 0.25), lineWidth: 0.75)
                )
                .frame(
                    width: model.axis == .horizontal
                        ? min(model.visibleThickness, max(3, model.appKitFrame.width))
                        : min(44, max(18, model.appKitFrame.width * 0.45)),
                    height: model.axis == .horizontal
                        ? min(44, max(18, model.appKitFrame.height * 0.45))
                        : min(model.visibleThickness, max(3, model.appKitFrame.height))
                )
                .opacity((isHovered || model.isDragging) ? 1.0 : 0.0)
                .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered || model.isDragging)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            if let onHoverChanged {
                onHoverChanged(model.splitID, model.axis, hovering)
            } else if hovering && !cursorPushed {
                (model.axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                cursorPushed = true
            } else if !hovering && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .onDisappear {
            if let onHoverChanged {
                onHoverChanged(model.splitID, model.axis, false)
            } else if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    onDragChanged(value.translation)
                }
                .onEnded { value in
                    onDragEnded(value.translation)
                }
        )
    }
}

private struct ResizePanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class BSPResizeTeardownResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[ResizePanelBox]>(initialState: [])

    func setPanels(_ panels: [LiquidGlassPanel]) {
        lock.withLock { $0 = panels.map(ResizePanelBox.init(panel:)) }
    }

    func takePanels() -> [ResizePanelBox] {
        lock.withLock { current in
            let existing = current
            current.removeAll()
            return existing
        }
    }
}

/// Coordinates interactive `LiquidGlassPanel` resize handles along `TileSplitHandle` dividers
/// (`ignoresMouseEvents = false`, `glassStyle = .hud`) and bridges live drag events to `BSPResizeGhostOverlayController`.
@MainActor
@Observable
public final class BSPResizeOverlayController {
    public private(set) var activePanels: [UUID: LiquidGlassPanel] = [:]
    public private(set) var activeModels: [UUID: BSPResizeHandleModel] = [:]
    public private(set) var activeJunctionPanels: [String: LiquidGlassPanel] = [:]
    public private(set) var activeJunctionModels: [String: BSPJunctionHandleModel] = [:]
    public private(set) var draggingSplitIDs: Set<UUID> = []
    public var draggingSplitID: UUID? { draggingSplitIDs.first }

    public var isShowing: Bool {
        !activePanels.isEmpty
    }

    public var onDragBegan: (@MainActor (UUID, TileSplitAxis, CGFloat) -> Void)?
    public var onJunctionDragChanged: (@MainActor (UUID, UUID, CGSize) -> Void)?
    public var onJunctionDragEnded: (@MainActor (UUID, UUID, CGSize) -> Void)?

    /// Detects 4-pane junctions where a horizontal divider (`axis == .horizontal`, vertical line)
    /// and a vertical divider (`axis == .vertical`, horizontal line) intersect within `tolerance` points (P3-4).
    public static func detectFourPaneJunctions(
        from handles: [TileSplitHandle],
        primaryDisplayHeight: CGFloat,
        tolerance: CGFloat = 14.0
    ) -> [BSPJunctionHandleModel] {
        let verticalLines = handles.filter { $0.axis == .horizontal }
        let horizontalLines = handles.filter { $0.axis == .vertical }
        var results: [BSPJunctionHandleModel] = []
        let knobSize: CGFloat = 22.0

        for v in verticalLines {
            for h in horizontalLines {
                let x = v.dividerFrame.midX
                let y = h.dividerFrame.midY
                let xInH = x >= (h.dividerFrame.minX - tolerance) && x <= (h.dividerFrame.maxX + tolerance)
                let yInV = y >= (v.dividerFrame.minY - tolerance) && y <= (v.dividerFrame.maxY + tolerance)
                if xInH && yInV {
                    let cgKnob = CGRect(
                        x: x - knobSize * 0.5,
                        y: y - knobSize * 0.5,
                        width: knobSize,
                        height: knobSize
                    )
                    let appKitKnob = SafeAreaCalculator.toAppKitCoordinates(
                        cgKnob,
                        primaryDisplayHeight: primaryDisplayHeight
                    )
                    results.append(BSPJunctionHandleModel(
                        horizontalSplitID: v.splitID,
                        verticalSplitID: h.splitID,
                        intersectionCGPoint: CGPoint(x: x, y: y),
                        appKitFrame: appKitKnob
                    ))
                }
            }
        }
        return results
    }
    public var onDragChanged: (@MainActor (UUID, CGFloat) -> Void)?
    public var onDragEnded: (@MainActor (UUID, CGFloat) -> Void)?

    public var minHandleThickness: CGFloat
    public var handleLengthFraction: CGFloat

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = BSPResizeTeardownResources()
    @ObservationIgnored
    private var initialRatiosBySplitID: [UUID: CGFloat] = [:]
    @ObservationIgnored
    private var activeHostingViews: [UUID: FirstMouseHostingView<BSPResizeHandleView>] = [:]
    @ObservationIgnored
    private var activeJunctionHostingViews: [String: FirstMouseHostingView<BSPJunctionHandleView>] = [:]
    @ObservationIgnored
    private let cursorCoordinator = BSPResizeCursorCoordinator()

    public var activeDividerCGFrames: [CGRect] {
        activeModels.values.map(\.handleCGFrame)
    }

    public var isResizingDivider: Bool {
        !draggingSplitIDs.isEmpty
    }

    public init(
        minHandleThickness: CGFloat = 10.0,
        handleLengthFraction: CGFloat = 0.35,
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.minHandleThickness = min(max(4.0, minHandleThickness), 24.0)
        self.handleLengthFraction = min(max(0.15, handleLengthFraction), 1.0)
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        let panels = resources.takePanels()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
                activePanels.removeAll()
                activeHostingViews.removeAll()
                activeJunctionPanels.removeAll()
                activeJunctionHostingViews.removeAll()
            }
        } else if !panels.isEmpty {
            Task { @MainActor in
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    /// Shows interactive pill handles for `handles`, positioned in AppKit screen coordinates.
    public func showHandles(
        _ handles: [TileSplitHandle],
        primaryDisplayHeight: CGFloat
    ) {
        let targetIDs = Set(handles.map(\.splitID))
        for (splitID, panel) in activePanels where !targetIDs.contains(splitID) {
            panel.detachContentAndClose()
            activePanels.removeValue(forKey: splitID)
            activeHostingViews.removeValue(forKey: splitID)
            activeModels.removeValue(forKey: splitID)
            initialRatiosBySplitID.removeValue(forKey: splitID)
            draggingSplitIDs.remove(splitID)
        }

        for handle in handles {
            let clampedThickness = min(max(4.0, minHandleThickness), 24.0)
            let pillCGFrame = Self.handlePillCGFrame(
                for: handle,
                minThickness: clampedThickness,
                lengthFraction: handleLengthFraction
            )
            let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(
                pillCGFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let model = BSPResizeHandleModel(
                splitID: handle.splitID,
                axis: handle.axis,
                ratio: handle.ratio,
                containerCGFrame: handle.containerFrame,
                handleCGFrame: pillCGFrame,
                appKitFrame: appKitFrame,
                isDragging: draggingSplitIDs.contains(handle.splitID),
                isLocked: false,
                visibleThickness: clampedThickness
            )
            upsertPanel(for: model)
        }

        // P3-4: Render 4-pane circular junction knobs where horizontal and vertical dividers intersect.
        let junctions = Self.detectFourPaneJunctions(from: handles, primaryDisplayHeight: primaryDisplayHeight)
        let targetJunctionIDs = Set(junctions.map(\.id))
        for (junctionID, panel) in activeJunctionPanels where !targetJunctionIDs.contains(junctionID) {
            panel.detachContentAndClose()
            activeJunctionPanels.removeValue(forKey: junctionID)
            activeJunctionHostingViews.removeValue(forKey: junctionID)
            activeJunctionModels.removeValue(forKey: junctionID)
        }
        for junction in junctions {
            upsertJunctionPanel(for: junction)
        }

        resources.setPanels(Array(activePanels.values) + Array(activeJunctionPanels.values))
    }

    /// Programmatically begins a divider drag (also used by pointer/gesture handlers and deterministic tests).
    public func beginDrag(splitID: UUID) {
        guard let model = activeModels[splitID], !model.isLocked else { return }
        draggingSplitIDs.insert(splitID)
        initialRatiosBySplitID[splitID] = model.ratio
        updateModel(splitID: splitID, ratio: model.ratio, isDragging: true)
        onDragBegan?(splitID, model.axis, model.ratio)
    }

    /// Updates divider ratio from a CG/AX pointer delta relative to drag start and emits `onDragChanged`.
    @discardableResult
    public func updateDrag(splitID: UUID, cgDelta: CGSize) -> CGFloat? {
        guard let model = activeModels[splitID], !model.isLocked else { return nil }
        if !draggingSplitIDs.contains(splitID) {
            beginDrag(splitID: splitID)
        }
        let baseRatio = initialRatiosBySplitID[splitID] ?? model.ratio
        let span = model.axis == .horizontal ? model.containerCGFrame.width : model.containerCGFrame.height
        let delta = model.axis == .horizontal ? cgDelta.width : cgDelta.height
        let ratioDelta = (span > 0 && delta.isFinite) ? (delta / span) : 0
        let newRatio = TileTreeRoot.clampRatio(baseRatio + ratioDelta)
        updateModel(splitID: splitID, ratio: newRatio, isDragging: true)
        onDragChanged?(splitID, newRatio)
        return newRatio
    }

    /// Completes divider drag, emitting `onDragEnded`.
    @discardableResult
    public func endDrag(splitID: UUID, cgDelta: CGSize? = nil) -> CGFloat? {
        guard let existing = activeModels[splitID] else { return nil }
        let finalRatio: CGFloat
        if let cgDelta {
            finalRatio = updateDrag(splitID: splitID, cgDelta: cgDelta) ?? existing.ratio
        } else {
            finalRatio = existing.ratio
        }
        draggingSplitIDs.remove(splitID)
        initialRatiosBySplitID.removeValue(forKey: splitID)
        updateModel(splitID: splitID, ratio: finalRatio, isDragging: false)
        onDragEnded?(splitID, finalRatio)
        return finalRatio
    }

    public func dismiss() {
        for panel in activePanels.values {
            panel.detachContentAndClose()
        }
        for panel in activeJunctionPanels.values {
            panel.detachContentAndClose()
        }
        activePanels.removeAll()
        activeHostingViews.removeAll()
        activeModels.removeAll()
        activeJunctionPanels.removeAll()
        activeJunctionHostingViews.removeAll()
        activeJunctionModels.removeAll()
        initialRatiosBySplitID.removeAll()
        draggingSplitIDs.removeAll()
        cursorCoordinator.reset()
        resources.setPanels([])
    }

    public func teardown() {
        dismiss()
    }

    public static func handlePillCGFrame(
        for handle: TileSplitHandle,
        minThickness: CGFloat = 14.0,
        lengthFraction: CGFloat = 0.35
    ) -> CGRect {
        let div = handle.dividerFrame
        let grabThickness = max(12.0, min(max(4.0, minThickness), 24.0) * 3.0)
        switch handle.axis {
        case .horizontal:
            let width = max(grabThickness, div.width)
            let height = max(28.0, min(div.height, div.height * lengthFraction))
            return CGRect(
                x: div.midX - width / 2.0,
                y: div.midY - height / 2.0,
                width: width,
                height: height
            )
        case .vertical:
            let width = max(28.0, min(div.width, div.width * lengthFraction))
            let height = max(grabThickness, div.height)
            return CGRect(
                x: div.midX - width / 2.0,
                y: div.midY - height / 2.0,
                width: width,
                height: height
            )
        }
    }

    private func updateModel(splitID: UUID, ratio: CGFloat, isDragging: Bool) {
        guard let existing = activeModels[splitID] else { return }
        let updated = BSPResizeHandleModel(
            splitID: existing.splitID,
            axis: existing.axis,
            ratio: ratio,
            containerCGFrame: existing.containerCGFrame,
            handleCGFrame: existing.handleCGFrame,
            appKitFrame: existing.appKitFrame,
            isDragging: isDragging,
            isLocked: existing.isLocked,
            visibleThickness: existing.visibleThickness
        )
        upsertPanel(for: updated)
    }

    private func makeHandleView(for model: BSPResizeHandleModel) -> BSPResizeHandleView {
        let splitID = model.splitID
        return BSPResizeHandleView(
            model: model,
            onDragChanged: { [weak self] translation in
                // NSHostingView.isFlipped is true on macOS, so SwiftUI DragGesture.translation
                // already uses downward +Y matching CG top-left coordinates.
                _ = self?.updateDrag(
                    splitID: splitID,
                    cgDelta: CGSize(width: translation.width, height: translation.height)
                )
            },
            onDragEnded: { [weak self] translation in
                _ = self?.endDrag(
                    splitID: splitID,
                    cgDelta: CGSize(width: translation.width, height: translation.height)
                )
            },
            onHoverChanged: { [weak self] hoveredID, axis, hovering in
                self?.cursorCoordinator.updateHover(splitID: hoveredID, axis: axis, hovering: hovering)
            }
        )
    }

    private func upsertPanel(for model: BSPResizeHandleModel) {
        let handleView = makeHandleView(for: model)
        let panel: LiquidGlassPanel
        if let existing = activePanels[model.splitID] {
            panel = existing
            panel.setFrame(model.appKitFrame, display: true)
            if let existingHostingView = activeHostingViews[model.splitID] {
                existingHostingView.rootView = handleView
            } else {
                let hostingView = FirstMouseHostingView(rootView: handleView)
                hostingView.sizingOptions = []
                panel.contentView = hostingView
                activeHostingViews[model.splitID] = hostingView
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitFrame,
                cornerRadius: 8,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = false
            created.hasShadow = false
            created.isOpaque = false
            created.backgroundColor = .clear
            created.level = .floating
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hostingView = FirstMouseHostingView(rootView: handleView)
            hostingView.sizingOptions = []
            created.contentView = hostingView
            activePanels[model.splitID] = created
            activeHostingViews[model.splitID] = hostingView
            panel = created
        }

        activeModels[model.splitID] = model

        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }

    private func upsertJunctionPanel(for model: BSPJunctionHandleModel) {
        let hSplitID = model.horizontalSplitID
        let vSplitID = model.verticalSplitID
        let junctionView = BSPJunctionHandleView(
            model: model,
            onDragChanged: { [weak self] translation in
                guard let self else { return }
                let delta = CGSize(width: translation.width, height: translation.height)
                _ = self.updateDrag(splitID: hSplitID, cgDelta: delta)
                _ = self.updateDrag(splitID: vSplitID, cgDelta: delta)
                self.onJunctionDragChanged?(hSplitID, vSplitID, delta)
            },
            onDragEnded: { [weak self] translation in
                guard let self else { return }
                let delta = CGSize(width: translation.width, height: translation.height)
                _ = self.endDrag(splitID: hSplitID, cgDelta: delta)
                _ = self.endDrag(splitID: vSplitID, cgDelta: delta)
                self.onJunctionDragEnded?(hSplitID, vSplitID, delta)
            }
        )

        let panel: LiquidGlassPanel
        if let existing = activeJunctionPanels[model.id] {
            panel = existing
            panel.setFrame(model.appKitFrame, display: true)
            if let existingHosting = activeJunctionHostingViews[model.id] {
                existingHosting.rootView = junctionView
            } else {
                let hostingView = FirstMouseHostingView(rootView: junctionView)
                hostingView.sizingOptions = []
                panel.contentView = hostingView
                activeJunctionHostingViews[model.id] = hostingView
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitFrame,
                cornerRadius: 11,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = false
            created.hasShadow = false
            created.isOpaque = false
            created.backgroundColor = .clear
            created.level = .floating
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hostingView = FirstMouseHostingView(rootView: junctionView)
            hostingView.sizingOptions = []
            created.contentView = hostingView
            activeJunctionPanels[model.id] = created
            activeJunctionHostingViews[model.id] = hostingView
            panel = created
        }

        activeJunctionModels[model.id] = model
        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }
}
