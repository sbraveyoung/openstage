import AppKit
import OpenStageLayout
import OpenStageSystem
import CoreGraphics
import Observation
import os
import SwiftUI

/// Immutable view model for the 16-zone snap preview glass panel.
public struct SnapOverlayModel: Sendable, Equatable {
    public let zone: SnapZone?
    public let title: String
    public let symbolName: String
    public let cgFrame: CGRect
    public let appKitFrame: CGRect

    public init(
        zone: SnapZone?,
        title: String,
        symbolName: String,
        cgFrame: CGRect,
        appKitFrame: CGRect
    ) {
        self.zone = zone
        self.title = title
        self.symbolName = symbolName
        self.cgFrame = cgFrame
        self.appKitFrame = appKitFrame
    }
}

/// SwiftUI badge content rendered inside `SnapOverlayController`'s `LiquidGlassPanel`.
public struct SnapOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let model: SnapOverlayModel

    public init(model: SnapOverlayModel) {
        self.model = model
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.75), lineWidth: 2)

            GlassCard(cornerRadius: ObsidianTheme.panelCornerRadius, padding: 14) {
                VStack(spacing: 8) {
                    Image(systemName: model.symbolName)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(model.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
        }
        .padding(4)
    }
}

private struct SnapPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class SnapOverlayTeardownResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<SnapPanelBox?>(initialState: nil)

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0 = panel.map(SnapPanelBox.init(panel:)) }
    }

    func takePanel() -> SnapPanelBox? {
        lock.withLock { current in
            let existing = current
            current = nil
            return existing
        }
    }
}

/// Coordinates a non-activating `LiquidGlassPanel` previewing the target `SnapZone`
/// in AppKit coordinates (`SafeAreaCalculator.toAppKitCoordinates`).
@MainActor
@Observable
public final class SnapOverlayController {
    public private(set) var activePanel: LiquidGlassPanel?
    public private(set) var activeModel: SnapOverlayModel?

    public var isShowing: Bool {
        activePanel != nil
    }

    public let snapEngine: SnapEngine

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = SnapOverlayTeardownResources()
    @ObservationIgnored
    private weak var activeHostingView: NSHostingView<SnapOverlayView>?

    public init(
        snapEngine: SnapEngine = SnapEngine(),
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.snapEngine = snapEngine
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

    /// Shows a snap preview for `zone` on `monitor`, converting the solved CG/AX frame to AppKit coordinates.
    public func showPreview(
        zone: SnapZone,
        on monitor: MonitorSnapshot,
        primaryDisplayHeight: CGFloat,
        spacingOverride: DisplaySpacingRule? = nil
    ) {
        let cgFrame = snapEngine.targetFrame(for: zone, in: monitor, spacingOverride: spacingOverride)
        let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(cgFrame, primaryDisplayHeight: primaryDisplayHeight)
        let model = SnapOverlayModel(
            zone: zone,
            title: L10n.localizedTitle(for: zone),
            symbolName: zone.symbolName,
            cgFrame: cgFrame,
            appKitFrame: appKitFrame
        )
        present(model: model)
    }

    /// Shows a snap preview for an arbitrary CG/AX rectangle (used by SnapWheel or custom previews).
    public func showCustomPreview(
        cgFrame: CGRect,
        label: String,
        symbolName: String = "rectangle.inset.filled",
        primaryDisplayHeight: CGFloat
    ) {
        let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(cgFrame, primaryDisplayHeight: primaryDisplayHeight)
        let model = SnapOverlayModel(
            zone: nil,
            title: label,
            symbolName: symbolName,
            cgFrame: cgFrame,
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

    private func present(model: SnapOverlayModel) {
        guard activePanel == nil || activeModel != model else { return }
        let panel: LiquidGlassPanel
        if let existing = activePanel {
            panel = existing
            panel.setFrame(model.appKitFrame, display: true)
            if let existingHostingView = activeHostingView {
                existingHostingView.rootView = SnapOverlayView(model: model)
            } else {
                let hostingView = NSHostingView(rootView: SnapOverlayView(model: model))
                hostingView.sizingOptions = []
                panel.setGlassContent(hostingView)
                activeHostingView = hostingView
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitFrame,
                cornerRadius: 16,
                glassStyle: .regular,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = true
            created.level = .floating
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hostingView = NSHostingView(rootView: SnapOverlayView(model: model))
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
