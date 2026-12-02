import AppKit
import OpenStageSystem
import CoreGraphics
import Observation
import os
import SwiftUI

/// Target payload describing a translucent ghost outline and optional window/app metadata.
public struct BSPResizeGhostTarget: Sendable, Equatable {
    public let cgFrame: CGRect
    public let label: String?
    public let appName: String?
    public let bundleIdentifier: String?

    public init(
        cgFrame: CGRect,
        label: String? = nil,
        appName: String? = nil,
        bundleIdentifier: String? = nil
    ) {
        self.cgFrame = cgFrame
        self.label = label
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Immutable view model for a translucent ghost outline previewing a resized pane before AX commit.
public struct BSPResizeGhostRectModel: Identifiable, Sendable, Equatable {
    public let id: Int
    public let cgFrame: CGRect
    public let appKitFrame: CGRect
    public let label: String?
    public let appName: String?
    public let bundleIdentifier: String?

    public init(
        id: Int,
        cgFrame: CGRect,
        appKitFrame: CGRect,
        label: String? = nil,
        appName: String? = nil,
        bundleIdentifier: String? = nil
    ) {
        self.id = id
        self.cgFrame = cgFrame
        self.appKitFrame = appKitFrame
        self.label = label
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Rich app card rendered inside `BSPResizeGhostView` showing app icon, window title, and live dimensions (P3-4).
public struct BSPResizeGhostItemView: View {
    public let model: BSPResizeGhostRectModel

    public init(model: BSPResizeGhostRectModel) {
        self.model = model
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let bid = model.bundleIdentifier,
               let icon = StagesBarAppIconCache.shared.icon(forBundleIdentifier: bid, pointSize: 22) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let appName = model.appName, !appName.isEmpty {
                    Text(appName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let label = model.label, !label.isEmpty {
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text("\(Int(model.cgFrame.width)) × \(Int(model.cgFrame.height))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
                )
        )
        .shadow(color: Color.black.opacity(0.16), radius: 6, x: 0, y: 2)
    }
}

/// SwiftUI outline view rendered inside `BSPResizeGhostOverlayController`'s glass panels.
public struct BSPResizeGhostView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let model: BSPResizeGhostRectModel

    public init(model: BSPResizeGhostRectModel) {
        self.model = model
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        ZStack {
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .fill(accent.opacity(0.08))
            RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(accent.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))

            BSPResizeGhostItemView(model: model)
        }
        .padding(2)
    }
}

private struct GhostPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class BSPResizeGhostTeardownResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[GhostPanelBox]>(initialState: [])

    func setPanels(_ panels: [LiquidGlassPanel]) {
        lock.withLock { $0 = panels.map(GhostPanelBox.init(panel:)) }
    }

    func takePanels() -> [GhostPanelBox] {
        lock.withLock { current in
            let existing = current
            current.removeAll()
            return existing
        }
    }
}

/// Displays non-activating translucent ghost outlines (`ignoresMouseEvents = true`, `glassStyle = .clear`)
/// while a BSP or Bento divider is dragged, before final AX frame writes commit.
@MainActor
@Observable
public final class BSPResizeGhostOverlayController {
    public private(set) var activePanels: [LiquidGlassPanel] = []
    public private(set) var activeModels: [BSPResizeGhostRectModel] = []

    public var isShowing: Bool {
        !activePanels.isEmpty
    }

    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = BSPResizeGhostTeardownResources()
    @ObservationIgnored
    private var activeHostingViews: [NSHostingView<BSPResizeGhostView>] = []

    public init(
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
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
                activeModels.removeAll()
            }
        } else if !panels.isEmpty {
            Task { @MainActor in
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    /// Presents translucent ghost frames for each CG/AX rectangle in `cgRects`.
    public func showGhostRects(
        _ cgRects: [CGRect],
        primaryDisplayHeight: CGFloat,
        labels: [String] = []
    ) {
        let targets = cgRects.enumerated().map { idx, rect in
            BSPResizeGhostTarget(
                cgFrame: rect,
                label: idx < labels.count ? labels[idx] : nil
            )
        }
        showGhostTargets(targets, primaryDisplayHeight: primaryDisplayHeight)
    }

    /// Presents translucent ghost frames with rich window/app metadata for each target.
    public func showGhostTargets(
        _ targets: [BSPResizeGhostTarget],
        primaryDisplayHeight: CGFloat
    ) {
        guard !targets.isEmpty else {
            dismiss()
            return
        }

        // Trim extra panels if count shrank.
        while activePanels.count > targets.count {
            let removed = activePanels.removeLast()
            if activeHostingViews.count > activePanels.count {
                activeHostingViews.removeLast()
            }
            removed.detachContentAndClose()
        }

        var nextModels: [BSPResizeGhostRectModel] = []
        nextModels.reserveCapacity(targets.count)

        for (idx, target) in targets.enumerated() {
            let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(
                target.cgFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let model = BSPResizeGhostRectModel(
                id: idx,
                cgFrame: target.cgFrame,
                appKitFrame: appKitFrame,
                label: target.label,
                appName: target.appName,
                bundleIdentifier: target.bundleIdentifier
            )
            nextModels.append(model)

            let panel: LiquidGlassPanel
            if idx < activePanels.count {
                panel = activePanels[idx]
                panel.setFrame(appKitFrame, display: true)
                if idx < activeHostingViews.count {
                    activeHostingViews[idx].rootView = BSPResizeGhostView(model: model)
                } else {
                    let hostingView = NSHostingView(rootView: BSPResizeGhostView(model: model))
                    hostingView.sizingOptions = []
                    panel.setGlassContent(hostingView)
                    activeHostingViews.append(hostingView)
                }
            } else {
                let created = LiquidGlassPanel(
                    contentRect: appKitFrame,
                    cornerRadius: 12,
                    glassStyle: .clear,
                    forceVisualEffectFallback: forceVisualEffectFallback
                )
                created.ignoresMouseEvents = true
                created.level = .floating
                created.collectionBehavior = [.ignoresCycle, .transient]
                let hostingView = NSHostingView(rootView: BSPResizeGhostView(model: model))
                hostingView.sizingOptions = []
                created.setGlassContent(hostingView)
                activePanels.append(created)
                activeHostingViews.append(hostingView)
                panel = created
            }

            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }

        activeModels = nextModels
        resources.setPanels(activePanels)
    }

    public func dismiss() {
        for panel in activePanels {
            panel.detachContentAndClose()
        }
        activePanels.removeAll()
        activeHostingViews.removeAll()
        activeModels.removeAll()
        resources.setPanels([])
    }

    public func teardown() {
        dismiss()
    }
}
