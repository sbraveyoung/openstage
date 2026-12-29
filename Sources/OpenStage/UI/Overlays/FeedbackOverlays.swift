import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

// MARK: - TileToast (P1-5)

public struct TileToastMessage: Sendable, Equatable {
    public let title: String
    public let subtitle: String?
    public let symbolName: String

    public init(title: String, subtitle: String? = nil, symbolName: String = "sparkles") {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
    }
}

@MainActor
@Observable
public final class TileToastViewModel {
    public var message: TileToastMessage?
    public init() {}
}

public struct TileToastView: View {
    public var viewModel: TileToastViewModel

    public init(viewModel: TileToastViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        if let message = viewModel.message {
            HStack(spacing: 10) {
                Image(systemName: message.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = message.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct FeedbackPanelBox: @unchecked Sendable {
    let panel: NSPanel
}

private final class FeedbackOverlayResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: FeedbackPanelBox?
        var dismissTask: Task<Void, Never>?
        var idleTeardownTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: NSPanel?) {
        lock.withLock { $0.panel = panel.map(FeedbackPanelBox.init(panel:)) }
    }

    func takePanel() -> FeedbackPanelBox? {
        lock.withLock { state in
            let prev = state.panel
            state.panel = nil
            return prev
        }
    }

    func setDismissTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.dismissTask
            state.dismissTask = task
            return prev
        }
        old?.cancel()
    }

    func setIdleTeardownTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.idleTeardownTask
            state.idleTeardownTask = task
            return prev
        }
        if old != task {
            old?.cancel()
        }
    }

    func clearIdleTeardownTaskWithoutCancelling() {
        lock.withLock { $0.idleTeardownTask = nil }
    }

    func takeAll() -> (panel: FeedbackPanelBox?, dismissTask: Task<Void, Never>?, idleTeardownTask: Task<Void, Never>?) {
        lock.withLock { state in
            let captured = (state.panel, state.dismissTask, state.idleTeardownTask)
            state = State()
            return captured
        }
    }

    @MainActor
    static func closePanelSafely(_ panel: NSPanel) {
        if let glassPanel = panel as? LiquidGlassPanel {
            glassPanel.detachContentAndClose()
        } else {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
    }
}

/// Global non-activating Liquid Glass toast pill for layout/mode/snap/undo feedback.
@MainActor
@Observable
public final class TileToastController {
    public private(set) var isShowing: Bool = false
    public private(set) var currentMessage: TileToastMessage?
    public let viewModel = TileToastViewModel()
    internal var activePanel: LiquidGlassPanel? { panel }

    @ObservationIgnored
    public var idleTeardownDelay: Duration
    @ObservationIgnored
    private let releaseBackingStoreOnIdleClose: Bool
    @ObservationIgnored
    private weak var panel: LiquidGlassPanel?
    @ObservationIgnored
    private var dismissTask: Task<Void, Never>?
    @ObservationIgnored
    private var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored
    private var idleTeardownGeneration: UInt64 = 0
    @ObservationIgnored
    private let resources = FeedbackOverlayResources()
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        releaseBackingStoreOnIdleClose: Bool? = nil,
        idleTeardownDelay: Duration = .seconds(30)
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.releaseBackingStoreOnIdleClose = releaseBackingStoreOnIdleClose ?? orderPanelsOnScreen
        self.idleTeardownDelay = idleTeardownDelay
    }

    deinit {
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        if let boxed = taken.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            } else {
                Task { @MainActor in
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            }
        }
    }

    public func show(
        title: String,
        subtitle: String? = nil,
        symbolName: String = "rectangle.grid.2x2",
        duration: TimeInterval = 1.4,
        onScreen screenFrame: CGRect? = nil
    ) {
        cancelIdleTeardown()
        let msg = TileToastMessage(title: title, subtitle: subtitle, symbolName: symbolName)
        currentMessage = msg
        viewModel.message = msg
        isShowing = true

        let targetScreen = screenFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let titleWidth = (title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
        ]).width
        let subtitleWidth: CGFloat = if let subtitle, !subtitle.isEmpty {
            (subtitle as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 10.5)
            ]).width
        } else {
            0
        }
        let width: CGFloat = min(460, max(190, ceil(max(titleWidth, subtitleWidth)) + 76))
        let height: CGFloat = (subtitle?.isEmpty == false) ? 48 : 38
        let rect = CGRect(
            x: targetScreen.midX - width / 2.0,
            y: targetScreen.minY + 46,
            width: width,
            height: height
        )

        if let existing = panel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            if orderPanelsOnScreen {
                existing.alphaValue = 1.0
                existing.orderFrontRegardless()
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: rect,
                cornerRadius: height / 2.0,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = true
            created.level = .popUpMenu
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hosting = NSHostingView(
                rootView: TileToastView(viewModel: viewModel)
                    .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
            )
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            resources.setPanel(created)
            panel = created
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }

        dismissTask?.cancel()
        if duration > 0 {
            let delayMs = max(100, Int(duration * 1000))
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
            dismissTask = task
            resources.setDismissTask(task)
        } else {
            dismissTask = nil
            resources.setDismissTask(nil)
        }
    }

    public func dismiss() {
        dismissInternal(scheduleIdleTeardown: true)
    }

    public func teardown() {
        dismissInternal(scheduleIdleTeardown: false)
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let active = taken.panel?.panel ?? panel {
            FeedbackOverlayResources.closePanelSafely(active)
        }
        panel = nil
    }

    private func dismissInternal(scheduleIdleTeardown: Bool) {
        dismissTask?.cancel()
        dismissTask = nil
        resources.setDismissTask(nil)
        isShowing = false
        currentMessage = nil
        viewModel.message = nil
        panel?.orderOut(nil)
        if scheduleIdleTeardown {
            scheduleIdleTeardownIfNeeded()
        } else {
            cancelIdleTeardown()
        }
    }

    private func cancelIdleTeardown() {
        idleTeardownGeneration &+= 1
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        resources.setIdleTeardownTask(nil)
    }

    private func scheduleIdleTeardownIfNeeded() {
        cancelIdleTeardown()
        guard releaseBackingStoreOnIdleClose, panel != nil, !isShowing else { return }
        let delay = idleTeardownDelay
        let expectedGeneration = idleTeardownGeneration
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.idleTeardownGeneration == expectedGeneration,
                  !self.isShowing else {
                return
            }
            self.releaseBackingStore()
        }
        idleTeardownTask = task
        resources.setIdleTeardownTask(task)
    }

    private func releaseBackingStore() {
        idleTeardownTask = nil
        resources.clearIdleTeardownTaskWithoutCancelling()
        guard let active = resources.takePanel()?.panel ?? panel else {
            panel = nil
            return
        }
        FeedbackOverlayResources.closePanelSafely(active)
        panel = nil
    }
}

// MARK: - WindowHighlightOverlay (P1-5 / P2-1 / P2-3)

private struct WindowHighlightRingView: View {
    let accentColor: Color
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(accentColor.opacity(0.92), lineWidth: 3.0)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(accentColor.opacity(0.08))
            )
            .shadow(color: accentColor.opacity(0.45), radius: 10)
    }
}

/// Renders a brief non-interactive highlight ring around a newly focused/switched/landed window.
@MainActor
@Observable
public final class WindowHighlightOverlayController {
    public private(set) var isShowing: Bool = false
    public private(set) var highlightedFrame: CGRect?
    internal var activePanel: NSPanel? { panel }

    @ObservationIgnored
    public var idleTeardownDelay: Duration
    @ObservationIgnored
    private let releaseBackingStoreOnIdleClose: Bool
    @ObservationIgnored
    private weak var panel: NSPanel?
    @ObservationIgnored
    private var hostingView: NSHostingView<WindowHighlightRingView>?
    @ObservationIgnored
    private var dismissTask: Task<Void, Never>?
    @ObservationIgnored
    private var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored
    private var idleTeardownGeneration: UInt64 = 0
    @ObservationIgnored
    private let resources = FeedbackOverlayResources()
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool

    public init(
        orderPanelsOnScreen: Bool = true,
        releaseBackingStoreOnIdleClose: Bool? = nil,
        idleTeardownDelay: Duration = .seconds(30)
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.releaseBackingStoreOnIdleClose = releaseBackingStoreOnIdleClose ?? orderPanelsOnScreen
        self.idleTeardownDelay = idleTeardownDelay
    }

    deinit {
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        if let boxed = taken.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            } else {
                Task { @MainActor in
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            }
        }
    }

    public func flash(
        cgFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        accentColor: Color = ObsidianTheme.primaryAccent(for: .dark),
        duration: TimeInterval = 0.55
    ) {
        guard cgFrame.width > 10, cgFrame.height > 10 else { return }
        cancelIdleTeardown()
        let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(
            cgFrame,
            primaryDisplayHeight: primaryDisplayHeight
        )
        highlightedFrame = appKitFrame
        isShowing = true

        let targetPanel: NSPanel
        if let existing = panel {
            targetPanel = existing
            existing.setFrame(appKitFrame, display: orderPanelsOnScreen)
        } else {
            let created = NSPanel(
                contentRect: appKitFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isReleasedWhenClosed = false
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.level = .popUpMenu
            created.collectionBehavior = [.ignoresCycle, .transient]
            resources.setPanel(created)
            panel = created
            targetPanel = created
        }

        let ringView = WindowHighlightRingView(accentColor: accentColor, cornerRadius: 12)
        if let existingHosting = hostingView, targetPanel.contentView === existingHosting {
            existingHosting.rootView = ringView
        } else {
            let hosting = NSHostingView(rootView: ringView)
            hosting.sizingOptions = []
            targetPanel.contentView = hosting
            hostingView = hosting
        }

        if orderPanelsOnScreen {
            targetPanel.alphaValue = 1.0
            targetPanel.orderFrontRegardless()
        }

        dismissTask?.cancel()
        if duration > 0 {
            let delayMs = max(80, Int(duration * 1000))
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
            dismissTask = task
            resources.setDismissTask(task)
        } else {
            dismissTask = nil
            resources.setDismissTask(nil)
        }
    }

    public func dismiss() {
        dismissInternal(scheduleIdleTeardown: true)
    }

    public func teardown() {
        dismissInternal(scheduleIdleTeardown: false)
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let active = taken.panel?.panel ?? panel {
            FeedbackOverlayResources.closePanelSafely(active)
        }
        hostingView = nil
        panel = nil
    }

    private func dismissInternal(scheduleIdleTeardown: Bool) {
        dismissTask?.cancel()
        dismissTask = nil
        resources.setDismissTask(nil)
        isShowing = false
        highlightedFrame = nil
        panel?.orderOut(nil)
        if scheduleIdleTeardown {
            scheduleIdleTeardownIfNeeded()
        } else {
            cancelIdleTeardown()
        }
    }

    private func cancelIdleTeardown() {
        idleTeardownGeneration &+= 1
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        resources.setIdleTeardownTask(nil)
    }

    private func scheduleIdleTeardownIfNeeded() {
        cancelIdleTeardown()
        guard releaseBackingStoreOnIdleClose, panel != nil, !isShowing else { return }
        let delay = idleTeardownDelay
        let expectedGeneration = idleTeardownGeneration
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.idleTeardownGeneration == expectedGeneration,
                  !self.isShowing else {
                return
            }
            self.releaseBackingStore()
        }
        idleTeardownTask = task
        resources.setIdleTeardownTask(task)
    }

    private func releaseBackingStore() {
        idleTeardownTask = nil
        resources.clearIdleTeardownTaskWithoutCancelling()
        guard let active = resources.takePanel()?.panel ?? panel else {
            hostingView = nil
            panel = nil
            return
        }
        FeedbackOverlayResources.closePanelSafely(active)
        hostingView = nil
        panel = nil
    }
}

private struct MenuBarHoverTooltipContentView: View {
    let snapshot: MenuBarHoverTooltipSnapshot
    let summaryText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(snapshot.stageName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(snapshot.stageIndex + 1)/\(max(1, snapshot.totalStages))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(summaryText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - MenuBarHoverTooltipPresenter (P1-5)

public struct MenuBarHoverTooltipSnapshot: Sendable, Equatable {
    public let stageName: String
    public let stageIndex: Int
    public let totalStages: Int
    public let modeTitle: String
    public let windowCount: Int

    public init(
        stageName: String,
        stageIndex: Int,
        totalStages: Int,
        modeTitle: String,
        windowCount: Int
    ) {
        self.stageName = stageName
        self.stageIndex = stageIndex
        self.totalStages = totalStages
        self.modeTitle = modeTitle
        self.windowCount = windowCount
    }
}

/// Liquid Glass hover tooltip anchored beneath the OpenStage MenuBar status item.
@MainActor
@Observable
public final class MenuBarHoverTooltipPresenter {
    public private(set) var isShowing: Bool = false
    public private(set) var currentSnapshot: MenuBarHoverTooltipSnapshot?
    internal var activePanel: LiquidGlassPanel? { panel }
    internal var activeHostingView: NSView? { hostingView }

    @ObservationIgnored
    public var idleTeardownDelay: Duration
    @ObservationIgnored
    private let releaseBackingStoreOnIdleClose: Bool
    @ObservationIgnored
    private weak var panel: LiquidGlassPanel?
    @ObservationIgnored
    private var hostingView: NSHostingView<MenuBarHoverTooltipContentView>?
    @ObservationIgnored
    private var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored
    private var idleTeardownGeneration: UInt64 = 0
    @ObservationIgnored
    private let resources = FeedbackOverlayResources()
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let defaultLanguage: AppLanguage?

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        language: AppLanguage? = nil,
        releaseBackingStoreOnIdleClose: Bool? = nil,
        idleTeardownDelay: Duration = .seconds(30)
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.defaultLanguage = language
        self.releaseBackingStoreOnIdleClose = releaseBackingStoreOnIdleClose ?? orderPanelsOnScreen
        self.idleTeardownDelay = idleTeardownDelay
    }

    deinit {
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        if let boxed = taken.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            } else {
                Task { @MainActor in
                    FeedbackOverlayResources.closePanelSafely(boxed.panel)
                }
            }
        }
    }

    public func show(
        snapshot: MenuBarHoverTooltipSnapshot,
        anchorAppKitFrame: CGRect,
        language: AppLanguage? = nil,
        screenVisibleFrame: CGRect? = nil
    ) {
        cancelIdleTeardown()
        currentSnapshot = snapshot
        isShowing = true

        let width: CGFloat = 220
        let height: CGFloat = 58
        let rawX = anchorAppKitFrame.midX - width / 2.0
        let rawY = anchorAppKitFrame.minY - height - 6
        let bounds = screenVisibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorAppKitFrame) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        let rect: CGRect
        if let bounds, bounds.width >= width + 16, bounds.height >= height + 16 {
            let clampedX = min(max(rawX, bounds.minX + 8), bounds.maxX - width - 8)
            let clampedY = min(max(rawY, bounds.minY + 8), bounds.maxY - height - 8)
            rect = CGRect(x: clampedX, y: clampedY, width: width, height: height)
        } else {
            rect = CGRect(x: rawX, y: rawY, width: width, height: height)
        }

        let summaryText = String(
            format: L10n.string("menubar.hover_tooltip.summary_format", language: language ?? defaultLanguage),
            snapshot.modeTitle,
            snapshot.windowCount
        )
        let content = MenuBarHoverTooltipContentView(snapshot: snapshot, summaryText: summaryText)

        if let existing = panel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            if let existingHosting = hostingView {
                existingHosting.rootView = content
            } else {
                let hosting = NSHostingView(rootView: content)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                hostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: rect,
                cornerRadius: 12,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = true
            created.level = .popUpMenu
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hosting = NSHostingView(rootView: content)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            hostingView = hosting
            resources.setPanel(created)
            panel = created
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }
    }

    public func dismiss() {
        dismissInternal(scheduleIdleTeardown: true)
    }

    public func teardown() {
        dismissInternal(scheduleIdleTeardown: false)
        let taken = resources.takeAll()
        taken.dismissTask?.cancel()
        taken.idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let active = taken.panel?.panel ?? panel {
            FeedbackOverlayResources.closePanelSafely(active)
        }
        hostingView = nil
        panel = nil
    }

    private func dismissInternal(scheduleIdleTeardown: Bool) {
        isShowing = false
        currentSnapshot = nil
        panel?.orderOut(nil)
        if scheduleIdleTeardown {
            scheduleIdleTeardownIfNeeded()
        } else {
            cancelIdleTeardown()
        }
    }

    private func cancelIdleTeardown() {
        idleTeardownGeneration &+= 1
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        resources.setIdleTeardownTask(nil)
    }

    private func scheduleIdleTeardownIfNeeded() {
        cancelIdleTeardown()
        guard releaseBackingStoreOnIdleClose, panel != nil, !isShowing else { return }
        let delay = idleTeardownDelay
        let expectedGeneration = idleTeardownGeneration
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.idleTeardownGeneration == expectedGeneration,
                  !self.isShowing else {
                return
            }
            self.releaseBackingStore()
        }
        idleTeardownTask = task
        resources.setIdleTeardownTask(task)
    }

    private func releaseBackingStore() {
        idleTeardownTask = nil
        resources.clearIdleTeardownTaskWithoutCancelling()
        guard let active = resources.takePanel()?.panel ?? panel else {
            hostingView = nil
            panel = nil
            return
        }
        FeedbackOverlayResources.closePanelSafely(active)
        hostingView = nil
        panel = nil
    }
}
