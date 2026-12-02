import AppKit
import OpenStageLayout
import OpenStageSystem
import CoreGraphics
import Observation
import os
import SwiftUI

/// Immutable view model for the BSP drag-insertion highlight overlay.
public struct BSPInsertionOverlayModel: Sendable, Equatable {
    public let axis: TileSplitAxis
    public let slot: TileChildSlot
    public let targetLeafCGFrame: CGRect
    public let insertionCGFrame: CGRect
    public let appKitFrame: CGRect

    public init(
        axis: TileSplitAxis,
        slot: TileChildSlot,
        targetLeafCGFrame: CGRect,
        insertionCGFrame: CGRect,
        appKitFrame: CGRect
    ) {
        self.axis = axis
        self.slot = slot
        self.targetLeafCGFrame = targetLeafCGFrame
        self.insertionCGFrame = insertionCGFrame
        self.appKitFrame = appKitFrame
    }

    public var directionSymbolName: String {
        switch (axis, slot) {
        case (.horizontal, .first): return "arrow.left.to.line"
        case (.horizontal, .second): return "arrow.right.to.line"
        case (.vertical, .first): return "arrow.up.to.line"
        case (.vertical, .second): return "arrow.down.to.line"
        }
    }

    public var label: String {
        switch (axis, slot) {
        case (.horizontal, .first):
            return L10n.string("overlay.bsp.split_left", fallback: "Split Left")
        case (.horizontal, .second):
            return L10n.string("overlay.bsp.split_right", fallback: "Split Right")
        case (.vertical, .first):
            return L10n.string("overlay.bsp.split_top", fallback: "Split Top")
        case (.vertical, .second):
            return L10n.string("overlay.bsp.split_bottom", fallback: "Split Bottom")
        }
    }
}

/// SwiftUI visual indicator for the target BSP insertion slot.
public struct BSPInsertionOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let model: BSPInsertionOverlayModel

    public init(model: BSPInsertionOverlayModel) {
        self.model = model
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        ZStack {
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .fill(accent.opacity(0.14))
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(accent.opacity(0.85), style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))

            GlassCard(cornerRadius: 10, padding: 12) {
                VStack(spacing: 6) {
                    Image(systemName: model.directionSymbolName)
                        .font(.system(size: 24, weight: .semibold))
                    Text(model.label)
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(3)
    }
}

private struct InsertionPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class BSPInsertionTeardownResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<InsertionPanelBox?>(initialState: nil)

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0 = panel.map(InsertionPanelBox.init(panel:)) }
    }

    func takePanel() -> InsertionPanelBox? {
        lock.withLock { current in
            let existing = current
            current = nil
            return existing
        }
    }
}

/// Coordinates a non-activating `LiquidGlassPanel` highlighting the target BSP insertion slot
/// during window drag-and-drop over a tiled stage.
@MainActor
@Observable
public final class BSPInsertionOverlayController {
    public private(set) var activePanel: LiquidGlassPanel?
    public private(set) var activeModel: BSPInsertionOverlayModel?

    public var isShowing: Bool {
        activePanel != nil
    }

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = BSPInsertionTeardownResources()
    @ObservationIgnored
    private weak var activeHostingView: NSHostingView<BSPInsertionOverlayView>?

    public init(
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        if let boxed = resources.takePanel() {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    boxed.panel.detachContentAndClose()
                    activePanel = nil
                    activeHostingView = nil
                    activeModel = nil
                }
            } else {
                Task { @MainActor in
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    /// Shows the BSP insertion preview over the `slot` half of `targetLeafCGFrame`.
    public func showInsertion(
        targetLeafCGFrame: CGRect,
        axis: TileSplitAxis,
        slot: TileChildSlot,
        ratio: CGFloat = 0.5,
        gap: CGFloat = 0,
        primaryDisplayHeight: CGFloat
    ) {
        let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
            targetLeafCGFrame,
            axis: axis.layoutAxis,
            ratio: TileTreeRoot.clampRatio(ratio),
            gap: max(0, gap)
        )
        let insertionCGFrame = (slot == .first) ? firstRect : secondRect
        let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(
            insertionCGFrame,
            primaryDisplayHeight: primaryDisplayHeight
        )
        let model = BSPInsertionOverlayModel(
            axis: axis,
            slot: slot,
            targetLeafCGFrame: targetLeafCGFrame,
            insertionCGFrame: insertionCGFrame,
            appKitFrame: appKitFrame
        )
        present(model: model)
    }

    public func dismiss() {
        if let panel = activePanel {
            panel.detachContentAndClose()
        }
        activePanel = nil
        activeHostingView = nil
        activeModel = nil
        resources.setPanel(nil)
    }

    public func teardown() {
        dismiss()
    }

    private func present(model: BSPInsertionOverlayModel) {
        let panel: LiquidGlassPanel
        if let existing = activePanel {
            panel = existing
            panel.setFrame(model.appKitFrame, display: true)
            if let existingHostingView = activeHostingView {
                existingHostingView.rootView = BSPInsertionOverlayView(model: model)
            } else {
                let hostingView = NSHostingView(rootView: BSPInsertionOverlayView(model: model))
                hostingView.sizingOptions = []
                panel.setGlassContent(hostingView)
                activeHostingView = hostingView
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitFrame,
                cornerRadius: 14,
                glassStyle: .clear,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = true
            created.level = .floating
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hostingView = NSHostingView(rootView: BSPInsertionOverlayView(model: model))
            hostingView.sizingOptions = []
            created.setGlassContent(hostingView)
            activePanel = created
            activeHostingView = hostingView
            panel = created
        }

        activeModel = model
        resources.setPanel(panel)

        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }
}
