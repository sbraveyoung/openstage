import AppKit
import CoreGraphics
import Observation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import os
import SwiftUI

/// Immutable view model for the TabStack dual-target drag-and-drop overlay (#2).
public struct TabStackDropOverlayModel: Sendable, Equatable {
    public let paneID: UUID
    public let paneCGFrame: CGRect
    public let paneAppKitFrame: CGRect
    public let previewCGFrame: CGRect
    public let resolution: TabStackDropResolution
    public let language: AppLanguage

    public init(
        paneID: UUID,
        paneCGFrame: CGRect,
        paneAppKitFrame: CGRect,
        previewCGFrame: CGRect,
        resolution: TabStackDropResolution,
        language: AppLanguage = .english
    ) {
        self.paneID = paneID
        self.paneCGFrame = paneCGFrame
        self.paneAppKitFrame = paneAppKitFrame
        self.previewCGFrame = previewCGFrame
        self.resolution = resolution
        self.language = language
    }

    public var splitPreviewLocalRect: CGRect {
        localRect(fromCGFrame: previewCGFrame) ?? CGRect(origin: .zero, size: paneAppKitFrame.size)
    }

    /// Exact local top-left rect matching `TabStackDropZoneResolver.effectiveSwapZoneRect` so the
    /// rendered dashed "Drop to Swap" box aligns pixel-for-pixel with the pointer hit-test zone.
    public var swapZoneLocalRect: CGRect? {
        guard resolution.showSwapZone else { return nil }
        let fallbackFraction = Double(resolution.splitZonePercent) / 100.0
        guard let swapCG = resolution.swapZoneCGFrame
            ?? TabStackDropZoneResolver.effectiveSwapZoneRect(for: paneCGFrame, splitDropZoneFraction: fallbackFraction) else {
            return nil
        }
        let clamped = swapCG.intersection(paneCGFrame)
        guard !clamped.isNull, clamped.width >= 20, clamped.height >= 20 else {
            return nil
        }
        return localRect(fromCGFrame: clamped)
    }

    private func localRect(fromCGFrame cgFrame: CGRect) -> CGRect? {
        guard paneCGFrame.width > 0, paneCGFrame.height > 0 else {
            return nil
        }
        let scaleX = paneAppKitFrame.width / paneCGFrame.width
        let scaleY = paneAppKitFrame.height / paneCGFrame.height
        return CGRect(
            x: (cgFrame.minX - paneCGFrame.minX) * scaleX,
            y: (cgFrame.minY - paneCGFrame.minY) * scaleY,
            width: max(0, cgFrame.width * scaleX),
            height: max(0, cgFrame.height * scaleY)
        )
    }
}

/// Dual-target TabStack drop overlay rendering Join as Tab, dashed Drop to Swap, live Split %, and Source: Pane Closes (#2).
public struct TabStackDropOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let model: TabStackDropOverlayModel

    public init(model: TabStackDropOverlayModel) {
        self.model = model
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let warn = ObsidianTheme.warning(for: colorScheme)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )

            if model.resolution.highlight == .split || model.resolution.highlight == .splitRejectedLocked {
                let preview = model.splitPreviewLocalRect
                let isLocked = (model.resolution.highlight == .splitRejectedLocked)
                let tint: Color = isLocked ? warn : accent
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.22))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            tint.opacity(0.9),
                            style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
                        )
                    GlassCard(cornerRadius: 10, padding: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: isLocked ? "lock.fill" : splitSymbolName)
                                .font(.system(size: ObsidianTheme.hudSubtitleFontSize, weight: .semibold))
                            Text(splitLabelText(isLocked: isLocked))
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(isLocked ? warn : Color.primary)
                    }
                }
                .frame(width: max(40, preview.width), height: max(40, preview.height))
                .offset(x: preview.minX, y: preview.minY)
            }

            let swapLocal = model.swapZoneLocalRect
            let overlaySize = model.paneAppKitFrame.size

            // Primary Join-as-Tab pill centered in the non-swap upper area so it never overlaps the dashed swap frame.
            let joinCenterY: CGFloat = {
                if let swapLocal {
                    let topBand = overlaySize.height * CGFloat(min(max(0, model.resolution.splitZonePercent), 40)) / 100.0
                    let upperMid = (topBand + swapLocal.minY) * 0.5
                    return max(28, min(swapLocal.minY - 26, upperMid))
                }
                return overlaySize.height * 0.5
            }()
            HStack(spacing: 6) {
                Image(systemName: "plus.rectangle.on.rectangle")
                    .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                Text(L10n.string("overlay.tabstack_drop.join_as_tab", language: model.language))
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        model.resolution.highlight == .joinAsTab
                            ? accent.opacity(0.85)
                            : Color.black.opacity(0.35)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        model.resolution.highlight == .joinAsTab
                            ? Color.white.opacity(0.65)
                            : Color.white.opacity(0.22),
                        lineWidth: 1.2
                    )
            )
            .foregroundStyle(.white)
            .position(x: overlaySize.width * 0.5, y: joinCenterY)

            // Dashed Drop-to-Swap target positioned at the exact hit-test rectangle (1:1 pointer alignment).
            if let swapLocal {
                let swapActive = (model.resolution.highlight == .swap)
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(swapActive ? accent.opacity(0.28) : Color.black.opacity(0.20))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            swapActive ? accent : Color.white.opacity(0.50),
                            style: StrokeStyle(lineWidth: swapActive ? 2.5 : 1.5, dash: [7, 5])
                        )
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .semibold))
                        Text(L10n.string("overlay.tabstack_drop.drop_to_swap", language: model.language))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(swapActive ? accent.opacity(0.82) : Color.black.opacity(0.35))
                    )
                    .foregroundStyle(.white)
                }
                .frame(width: swapLocal.width, height: swapLocal.height)
                .offset(x: swapLocal.minX, y: swapLocal.minY)
            }

            if model.resolution.sourcePaneWillClose {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.badge.minus")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .medium))
                    Text(L10n.string("overlay.tabstack_drop.source_pane_closes", language: model.language))
                        .font(.caption2.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(warn.opacity(0.24))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(warn.opacity(0.6), lineWidth: 1)
                )
                .foregroundStyle(.white)
                .position(x: overlaySize.width * 0.5, y: max(22, overlaySize.height - 20))
            }
        }
        .frame(width: model.paneAppKitFrame.width, height: model.paneAppKitFrame.height, alignment: .topLeading)
    }

    private var splitSymbolName: String {
        switch model.resolution.target {
        case let .split(_, axis, slot, _, _):
            switch (axis, slot) {
            case (.horizontal, .first): return "rectangle.lefthalf.inset.filled"
            case (.horizontal, .second): return "rectangle.righthalf.inset.filled"
            case (.vertical, .first): return "rectangle.tophalf.inset.filled"
            case (.vertical, .second): return "rectangle.bottomhalf.inset.filled"
            }
        default:
            return "rectangle.split.2x1"
        }
    }

    private func splitLabelText(isLocked: Bool) -> String {
        if isLocked {
            return L10n.string("overlay.tabstack_drop.structure_locked", language: model.language)
        }
        let pct = max(1, model.resolution.splitZonePercent)
        if case let .split(_, _, _, _, zonePercent) = model.resolution.target {
            return String(
                format: L10n.string("overlay.tabstack_drop.split_percent_format", language: model.language),
                max(1, zonePercent)
            )
        }
        return String(
            format: L10n.string("overlay.tabstack_drop.split_percent_format", language: model.language),
            pct
        )
    }
}

private struct TabStackDropPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class TabStackDropTeardownResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<TabStackDropPanelBox?>(initialState: nil)

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0 = panel.map(TabStackDropPanelBox.init(panel:)) }
    }

    func takePanel() -> LiquidGlassPanel? {
        lock.withLock {
            let panel = $0?.panel
            $0 = nil
            return panel
        }
    }
}

/// Manages the non-activating floating TabStack dual-target drop preview overlay panel (#2).
@MainActor
@Observable
public final class TabStackDropOverlayController {
    public private(set) var activeModel: TabStackDropOverlayModel?
    public private(set) var activePanel: LiquidGlassPanel?

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = TabStackDropTeardownResources()
    @ObservationIgnored
    private weak var activeHostingView: NSHostingView<TabStackDropOverlayView>?

    public init(
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        if let panel = resources.takePanel() {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    panel.detachContentAndClose()
                    activePanel = nil
                    activeHostingView = nil
                    activeModel = nil
                }
            } else {
                Task { @MainActor in
                    panel.detachContentAndClose()
                }
            }
        }
    }

    public func showDropPreview(
        for resolution: TabStackDropResolution,
        pane: BentoSolvedPane,
        primaryDisplayHeight: CGFloat,
        language: AppLanguage
    ) {
        // Anchor the drop preview strictly to contentFrame when available so the frosted
        // glass overlay never covers the tab bar during Chrome-style reordering or merges.
        let hasDistinctContentFrame = pane.contentFrame.width >= 40 && pane.contentFrame.height >= 40
        let overlayCGFrame = hasDistinctContentFrame ? pane.contentFrame : pane.frame
        let clampedPreview = resolution.previewCGFrame.intersection(overlayCGFrame)
        let effectivePreviewCGFrame = (!clampedPreview.isNull && clampedPreview.width >= 1 && clampedPreview.height >= 1)
            ? clampedPreview
            : overlayCGFrame
        let paneAppKit = SafeAreaCalculator.toAppKitCoordinates(
            overlayCGFrame,
            primaryDisplayHeight: primaryDisplayHeight
        )
        let model = TabStackDropOverlayModel(
            paneID: pane.id,
            paneCGFrame: overlayCGFrame,
            paneAppKitFrame: paneAppKit,
            previewCGFrame: effectivePreviewCGFrame,
            resolution: resolution,
            language: language
        )
        activeModel = model

        if let panel = activePanel {
            panel.setFrame(paneAppKit, display: true)
            if let hosting = activeHostingView {
                hosting.rootView = TabStackDropOverlayView(model: model)
            } else {
                let hosting = NSHostingView(rootView: TabStackDropOverlayView(model: model))
                hosting.sizingOptions = []
                panel.setGlassContent(hosting)
                activeHostingView = hosting
            }
            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
            return
        }

        let panel = LiquidGlassPanel(
            contentRect: paneAppKit,
            cornerRadius: 12,
            glassStyle: .clear,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.ignoresCycle, .transient]
        let hosting = NSHostingView(rootView: TabStackDropOverlayView(model: model))
        hosting.sizingOptions = []
        panel.setGlassContent(hosting)
        activePanel = panel
        activeHostingView = hosting
        resources.setPanel(panel)
        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }

    public func dismiss() {
        activeModel = nil
        if let panel = activePanel {
            panel.detachContentAndClose()
        }
        activePanel = nil
        activeHostingView = nil
        resources.setPanel(nil)
    }

    public func teardown() {
        dismiss()
    }
}
