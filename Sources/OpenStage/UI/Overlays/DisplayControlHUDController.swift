import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

public enum DisplayControlHUDKind: Sendable, Equatable {
    case brightness
    case contrast
    case volume
    case muted
    case inputSource
    case softwareDim

    public var symbolName: String {
        switch self {
        case .brightness: return "sun.max.fill"
        case .contrast: return "circle.lefthalf.filled"
        case .volume: return "speaker.wave.2.fill"
        case .muted: return "speaker.slash.fill"
        case .inputSource: return "cable.connector"
        case .softwareDim: return "moon.stars.fill"
        }
    }

    public func localizedTitle(language: AppLanguage) -> String {
        switch self {
        case .brightness:
            return L10n.string("display_control.brightness", language: language)
        case .contrast:
            return L10n.string("display_control.contrast", language: language)
        case .volume:
            return L10n.string("display_control.volume", language: language)
        case .muted:
            return L10n.string("display_control.muted", language: language)
        case .inputSource:
            return L10n.string("display_control.input_source", language: language)
        case .softwareDim:
            return L10n.string("display_control.hud.software_dim", language: language)
        }
    }
}

private final class DisplayControlHUDPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
    init(_ panel: LiquidGlassPanel) { self.panel = panel }
}

private final class DisplayControlHUDResources: @unchecked Sendable {
    private struct State {
        var levelPanel: DisplayControlHUDPanelBox?
        var revertPanel: DisplayControlHUDPanelBox?
        var levelDismissTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setLevelPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.levelPanel = panel.map(DisplayControlHUDPanelBox.init) }
    }

    func setRevertPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.revertPanel = panel.map(DisplayControlHUDPanelBox.init) }
    }

    func setLevelDismissTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.levelDismissTask
            state.levelDismissTask = task
            return prev
        }
        old?.cancel()
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let copy = state
            state = State()
            return copy
        }
        snapshot.levelDismissTask?.cancel()
        let panels = [snapshot.levelPanel?.panel, snapshot.revertPanel?.panel].compactMap { $0 }
        guard !panels.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for panel in panels {
                    panel.detachContentAndClose()
                }
            }
        } else {
            Task { @MainActor in
                for panel in panels {
                    panel.detachContentAndClose()
                }
            }
        }
    }
}

private final class DisplayControlHUDPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseDisplayHUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Single-layer Liquid Glass HUD controller for external display brightness/volume/input level feedback
/// (click-through) and interactive 15-second display mode confirmation / auto-revert banners.
@MainActor
@Observable
public final class DisplayControlHUDController {
    public private(set) var isShowingLevelHUD: Bool = false
    public private(set) var isShowingRevertHUD: Bool = false
    public private(set) var levelDisplayName: String = ""
    public private(set) var levelKind: DisplayControlHUDKind = .brightness
    public private(set) var levelPercentage: Int = 0
    public private(set) var levelDetailText: String?
    public private(set) var revertDisplayName: String = ""
    public private(set) var revertResolutionLabel: String = ""
    public private(set) var revertRemainingSeconds: Int = 0

    @ObservationIgnored
    public var onConfirmResolution: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRevertResolution: (@MainActor () -> Void)?

    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let levelAutoDismissDelay: Duration
    @ObservationIgnored
    private let resources = DisplayControlHUDResources()

    @ObservationIgnored
    public private(set) weak var activeLevelPanel: LiquidGlassPanel?
    @ObservationIgnored
    public private(set) weak var activeRevertPanel: LiquidGlassPanel?
    @ObservationIgnored
    private weak var levelHostingView: NSHostingView<DisplayLevelHUDView>?
    @ObservationIgnored
    private weak var revertHostingView: FirstMouseDisplayHUDHostingView<DisplayResolutionRevertHUDView>?

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        levelAutoDismissDelay: Duration = .milliseconds(1600)
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.levelAutoDismissDelay = levelAutoDismissDelay
    }

    deinit {
        resources.cleanup()
    }

    public func showLevel(
        displayName: String,
        kind: DisplayControlHUDKind,
        percentage: Int,
        detailText: String? = nil,
        targetScreenFrame: CGRect? = nil,
        language: AppLanguage = L10n.activeLanguageOverride
    ) {
        let clampedPct = min(max(0, percentage), 100)
        levelDisplayName = displayName
        levelKind = kind
        levelPercentage = clampedPct
        levelDetailText = detailText
        isShowingLevelHUD = true

        let rootView = DisplayLevelHUDView(
            displayName: displayName,
            kind: kind,
            percentage: clampedPct,
            detailText: detailText,
            language: language
        )
        let width: CGFloat = 248
        let height: CGFloat = 104
        let anchorFrame = targetScreenFrame
            ?? (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = CGRect(
            x: anchorFrame.midX - width / 2.0,
            y: anchorFrame.minY + 120,
            width: width,
            height: height
        )

        if let existing = activeLevelPanel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            existing.ignoresMouseEvents = true
            existing.level = .popUpMenu
            if let hosting = levelHostingView {
                hosting.rootView = rootView
            } else {
                let hosting = NSHostingView(rootView: rootView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                levelHostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let panel = DisplayControlHUDPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                cornerRadius: 16,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = []
            panel.setGlassContent(hosting)
            activeLevelPanel = panel
            levelHostingView = hosting
            resources.setLevelPanel(panel)
            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }

        let delay = levelAutoDismissDelay
        let task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.dismissLevelHUD()
        }
        resources.setLevelDismissTask(task)
    }

    public func dismissLevelHUD() {
        resources.setLevelDismissTask(nil)
        isShowingLevelHUD = false
        if let panel = activeLevelPanel {
            activeLevelPanel = nil
            levelHostingView = nil
            resources.setLevelPanel(nil)
            panel.detachContentAndClose()
        }
    }

    public func showResolutionRevert(
        displayName: String,
        resolutionLabel: String,
        remainingSeconds: Int,
        targetScreenFrame: CGRect? = nil,
        language: AppLanguage = L10n.activeLanguageOverride
    ) {
        revertDisplayName = displayName
        revertResolutionLabel = resolutionLabel
        revertRemainingSeconds = max(0, remainingSeconds)
        isShowingRevertHUD = true

        let rootView = DisplayResolutionRevertHUDView(
            displayName: displayName,
            resolutionLabel: resolutionLabel,
            remainingSeconds: revertRemainingSeconds,
            language: language,
            onConfirm: { [weak self] in
                self?.triggerConfirmResolution()
            },
            onRevert: { [weak self] in
                self?.triggerRevertResolution()
            }
        )
        let width: CGFloat = 412
        let height: CGFloat = 148
        let anchorFrame = targetScreenFrame
            ?? (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = CGRect(
            x: anchorFrame.midX - width / 2.0,
            y: anchorFrame.midY - height / 2.0,
            width: width,
            height: height
        )

        if let existing = activeRevertPanel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            existing.ignoresMouseEvents = false
            existing.level = .popUpMenu
            if let hosting = revertHostingView {
                hosting.rootView = rootView
            } else {
                let hosting = FirstMouseDisplayHUDHostingView(rootView: rootView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                revertHostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let panel = DisplayControlHUDPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                cornerRadius: 16,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = false
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = FirstMouseDisplayHUDHostingView(rootView: rootView)
            hosting.sizingOptions = []
            panel.setGlassContent(hosting)
            activeRevertPanel = panel
            revertHostingView = hosting
            resources.setRevertPanel(panel)
            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }
    }

    public func dismissResolutionRevertHUD() {
        isShowingRevertHUD = false
        revertRemainingSeconds = 0
        if let panel = activeRevertPanel {
            activeRevertPanel = nil
            revertHostingView = nil
            resources.setRevertPanel(nil)
            panel.detachContentAndClose()
        }
    }

    public func triggerConfirmResolution() {
        onConfirmResolution?()
    }

    public func triggerRevertResolution() {
        onRevertResolution?()
    }

    public func dismissAll() {
        dismissLevelHUD()
        dismissResolutionRevertHUD()
    }

    public func teardown() {
        dismissAll()
    }

    public static func accessibilitySummary(
        displayName: String,
        kind: DisplayControlHUDKind,
        percentage: Int,
        detailText: String?,
        language: AppLanguage
    ) -> String {
        let title = kind.localizedTitle(language: language)
        let trimmedDetail = detailText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .inputSource {
            if let trimmedDetail, !trimmedDetail.isEmpty {
                return "\(displayName) \(title) \(trimmedDetail)"
            }
            return "\(displayName) \(title)"
        }
        if let trimmedDetail, !trimmedDetail.isEmpty {
            return "\(displayName) \(trimmedDetail) \(percentage)%"
        }
        return "\(displayName) \(title) \(percentage)%"
    }
}

// MARK: - HUD SwiftUI Content Views (Single-Layer, Zero Nested Glass)

private struct DisplayLevelHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let displayName: String
    let kind: DisplayControlHUDKind
    let percentage: Int
    let detailText: String?
    let language: AppLanguage

    var body: some View {
        let fraction = Double(min(max(0, percentage), 100)) / 100.0
        let accent = kind == .muted
            ? ObsidianTheme.warning(for: colorScheme)
            : ObsidianTheme.primaryAccent(for: colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detailText ?? kind.localizedTitle(language: language))
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                if kind != .inputSource {
                    Text("\(percentage)%")
                        .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                }
            }

            if kind != .inputSource {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(ObsidianTheme.wellBackground(for: colorScheme))
                        Capsule()
                            .fill(accent)
                            .frame(width: max(0, geo.size.width * fraction))
                            .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: fraction)
                    }
                }
                .frame(height: 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            DisplayControlHUDController.accessibilitySummary(
                displayName: displayName,
                kind: kind,
                percentage: percentage,
                detailText: detailText,
                language: language
            )
        )
    }
}

private struct DisplayResolutionRevertHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let displayName: String
    let resolutionLabel: String
    let remainingSeconds: Int
    let language: AppLanguage
    let onConfirm: () -> Void
    let onRevert: () -> Void

    var body: some View {
        let confirmTitle = L10n.string("display_control.revert.confirm", language: language)
        let revertTitle = L10n.string("display_control.revert.revert_now", language: language)
        let countdownText = String(
            format: L10n.string("display_control.revert.countdown_fmt", language: language),
            remainingSeconds
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "display")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("display_control.revert.title", language: language))
                        .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                    Text("\(displayName) · \(resolutionLabel)")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                GlassStatusBadge(countdownText, tone: .warning, compact: true)
                    .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: remainingSeconds)
            }

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button(action: onRevert) {
                    Text(revertTitle)
                        .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .medium))
                        .frame(minWidth: 88, minHeight: 44)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(revertTitle)

                Button(action: onConfirm) {
                    Text(confirmTitle)
                        .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .semibold))
                        .frame(minWidth: 88, minHeight: 44)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(confirmTitle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
