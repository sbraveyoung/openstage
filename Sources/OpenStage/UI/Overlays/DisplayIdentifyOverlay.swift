import AppKit
import OpenStageSystem
import Combine
import CoreGraphics
import Observation
import os
import SwiftUI

/// Immutable view model for a monitor's identification badge overlay.
public struct DisplayIdentifyBadgeModel: Sendable, Equatable, Identifiable {
    public var id: CGDirectDisplayID { displayID }
    public let displayID: CGDirectDisplayID
    public let index: Int
    public let title: String
    public let subtitle: String?
    public let isMain: Bool

    public init(
        displayID: CGDirectDisplayID,
        index: Int,
        title: String,
        subtitle: String?,
        isMain: Bool
    ) {
        self.displayID = displayID
        self.index = index
        self.title = title
        self.subtitle = subtitle
        self.isMain = isMain
    }

    public init(monitor: MonitorSnapshot) {
        let resolution = "\(Int(monitor.frame.width)) × \(Int(monitor.frame.height))"
        let subtitleText: String?
        if let nickname = monitor.nickname, !nickname.isEmpty {
            subtitleText = "\(monitor.localizedName) · \(resolution)"
        } else {
            subtitleText = resolution
        }
        self.init(
            displayID: monitor.displayID,
            index: monitor.index,
            title: monitor.displayName,
            subtitle: subtitleText,
            isMain: monitor.isMain
        )
    }
}

/// SwiftUI HUD badge content hosted inside `LiquidGlassPanel` for identifying connected displays.
public struct DisplayIdentifyBadgeView: View {
    public let model: DisplayIdentifyBadgeModel

    public init(model: DisplayIdentifyBadgeModel) {
        self.model = model
    }

    public var body: some View {
        HStack(spacing: 16) {
            GlassCard(cornerRadius: 16, padding: 0) {
                Text("\(model.index)")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .frame(width: 64, height: 64)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.title)
                        .font(.headline)
                        .lineLimit(1)
                    if model.isMain {
                        GlassStatusBadge(
                            L10n.string("settings.monitors.badge_main", fallback: "Main"),
                            tone: .info,
                            compact: true
                        )
                    }
                }
                if let subtitle = model.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}

private struct OverlayPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private struct OverlayCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private final class OverlayTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var dismissTask: Task<Void, Never>?
        var topologyRefreshTask: Task<Void, Never>?
        var topologyCancellable: OverlayCancellableBox?
        var panels: [OverlayPanelBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setDismissTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.dismissTask
            state.dismissTask = task
            return prev
        }
        old?.cancel()
    }

    func currentDismissTask() -> Task<Void, Never>? {
        lock.withLock { $0.dismissTask }
    }

    func setTopologyRefreshTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.topologyRefreshTask
            state.topologyRefreshTask = task
            return prev
        }
        old?.cancel()
    }

    func currentTopologyRefreshTask() -> Task<Void, Never>? {
        lock.withLock { $0.topologyRefreshTask }
    }

    func setTopologyCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(OverlayCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> OverlayCancellableBox? in
            let prev = state.topologyCancellable
            state.topologyCancellable = wrapped
            return prev
        }
        old?.rawValue.cancel()
    }

    var hasTopologyCancellable: Bool {
        lock.withLock { $0.topologyCancellable != nil }
    }

    func setPanels(_ panels: [LiquidGlassPanel]) {
        let wrapped = panels.map(OverlayPanelBox.init(panel:))
        lock.withLock { $0.panels = wrapped }
    }

    func takeAllForTeardown() -> (Task<Void, Never>?, Task<Void, Never>?, OverlayCancellableBox?, [OverlayPanelBox]) {
        lock.withLock { state in
            let result = (state.dismissTask, state.topologyRefreshTask, state.topologyCancellable, state.panels)
            state.dismissTask = nil
            state.topologyRefreshTask = nil
            state.topologyCancellable = nil
            state.panels.removeAll()
            return result
        }
    }
}

/// Coordinates per-display non-activating `LiquidGlassPanel` identification overlays positioned
/// in AppKit screen coordinates (`appKitVisibleFrame`).
@MainActor
@Observable
public final class DisplayIdentifyOverlayController {
    public private(set) var activePanels: [CGDirectDisplayID: LiquidGlassPanel] = [:]
    public private(set) var activeModels: [CGDirectDisplayID: DisplayIdentifyBadgeModel] = [:]

    public var isShowing: Bool {
        !activePanels.isEmpty
    }

    public let badgeSize: CGSize
    public let defaultDuration: Duration

    @ObservationIgnored
    private let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private let resources = OverlayTeardownResources()
    @ObservationIgnored
    private var activeHostingViews: [CGDirectDisplayID: NSHostingView<DisplayIdentifyBadgeView>] = [:]

    public init(
        topologyProvider: any DisplayTopologyProviding,
        badgeSize: CGSize = CGSize(width: 300, height: 136),
        defaultDuration: Duration = .seconds(2.5),
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.topologyProvider = topologyProvider
        self.badgeSize = badgeSize
        self.defaultDuration = defaultDuration
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.sleep = sleep
    }

    deinit {
        let (dismissTask, topologyRefreshTask, cancellable, panels) = resources.takeAllForTeardown()
        dismissTask?.cancel()
        topologyRefreshTask?.cancel()
        cancellable?.rawValue.cancel()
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

    public func show(duration: Duration? = nil) {
        resources.setDismissTask(nil)

        rebuildPanels()

        Self.installTopologySubscriptionIfNeeded(
            provider: topologyProvider,
            resources: resources,
            controller: self
        )

        let effectiveDuration = duration ?? defaultDuration
        let sleepFn = self.sleep
        let task = Task { @MainActor [weak self] in
            do {
                try await sleepFn(effectiveDuration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
        resources.setDismissTask(task)
    }

    private nonisolated static func installTopologySubscriptionIfNeeded(
        provider: any DisplayTopologyProviding,
        resources: OverlayTeardownResources,
        controller: DisplayIdentifyOverlayController
    ) {
        guard !resources.hasTopologyCancellable else { return }
        let cancellable = provider.topologyPublisher
            .dropFirst()
            .sink { [weak controller, resources] _ in
                let refreshTask = Task { @MainActor [weak controller] in
                    guard !Task.isCancelled else { return }
                    controller?.refreshIfShowing()
                }
                resources.setTopologyRefreshTask(refreshTask)
            }
        resources.setTopologyCancellable(cancellable)
    }

    public func refreshIfShowing() {
        guard isShowing else { return }
        rebuildPanels()
    }

    public func dismiss() {
        resources.setDismissTask(nil)
        resources.setTopologyRefreshTask(nil)
        resources.setTopologyCancellable(nil)

        for panel in activePanels.values {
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

    public func waitForPendingAutoDismiss() async {
        await resources.currentDismissTask()?.value
    }

    public func waitForPendingTopologyRefresh() async {
        while let task = resources.currentTopologyRefreshTask() {
            await task.value
            let latest = resources.currentTopologyRefreshTask()
            if latest == nil || latest == task {
                break
            }
        }
    }

    internal var activeDismissTask: Task<Void, Never>? {
        resources.currentDismissTask()
    }

    private func rebuildPanels() {
        let monitors = topologyProvider.connectedMonitors().filter { !$0.isMirrored }
        let targetMonitors = monitors.isEmpty ? topologyProvider.connectedMonitors() : monitors
        let targetIDs = Set(targetMonitors.map(\.displayID))

        for (displayID, panel) in activePanels where !targetIDs.contains(displayID) {
            panel.detachContentAndClose()
            activePanels.removeValue(forKey: displayID)
            activeHostingViews.removeValue(forKey: displayID)
            activeModels.removeValue(forKey: displayID)
        }

        for monitor in targetMonitors {
            let model = DisplayIdentifyBadgeModel(monitor: monitor)
            let frame = Self.panelFrame(for: monitor.appKitVisibleFrame, badgeSize: badgeSize)

            let panel: LiquidGlassPanel
            if let existing = activePanels[monitor.displayID] {
                panel = existing
                panel.setFrame(frame, display: true)
                if let existingHostingView = activeHostingViews[monitor.displayID] {
                    existingHostingView.rootView = DisplayIdentifyBadgeView(model: model)
                } else {
                    let hostingView = NSHostingView(rootView: DisplayIdentifyBadgeView(model: model))
                    hostingView.sizingOptions = []
                    panel.setGlassContent(hostingView)
                    activeHostingViews[monitor.displayID] = hostingView
                }
            } else {
                let created = LiquidGlassPanel(
                    contentRect: frame,
                    cornerRadius: 24,
                    glassStyle: .hud,
                    forceVisualEffectFallback: forceVisualEffectFallback
                )
                created.ignoresMouseEvents = true
                created.level = .statusBar
                created.collectionBehavior = [.ignoresCycle, .transient]
                let hostingView = NSHostingView(rootView: DisplayIdentifyBadgeView(model: model))
                hostingView.sizingOptions = []
                created.setGlassContent(hostingView)
                activePanels[monitor.displayID] = created
                activeHostingViews[monitor.displayID] = hostingView
                panel = created
            }

            activeModels[monitor.displayID] = model

            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }
        resources.setPanels(Array(activePanels.values))
    }

    public static func panelFrame(for appKitVisibleFrame: CGRect, badgeSize: CGSize) -> CGRect {
        let width = min(badgeSize.width, max(80, appKitVisibleFrame.width))
        let height = min(badgeSize.height, max(60, appKitVisibleFrame.height))
        let originX = appKitVisibleFrame.midX - width / 2.0
        let originY = appKitVisibleFrame.midY - height / 2.0
        let clampedX = min(max(appKitVisibleFrame.minX, originX), max(appKitVisibleFrame.minX, appKitVisibleFrame.maxX - width))
        let clampedY = min(max(appKitVisibleFrame.minY, originY), max(appKitVisibleFrame.minY, appKitVisibleFrame.maxY - height))
        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }
}
