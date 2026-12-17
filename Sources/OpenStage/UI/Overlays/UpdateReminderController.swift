import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStageSystem
import SwiftUI
import os

private final class UpdateReminderPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
    init(_ panel: LiquidGlassPanel) { self.panel = panel }
}

private final class UpdateReminderResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<UpdateReminderPanelBox?>(initialState: nil)

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0 = panel.map(UpdateReminderPanelBox.init) }
    }

    func cleanup() {
        let box = lock.withLock { current -> UpdateReminderPanelBox? in
            let prev = current
            current = nil
            return prev
        }
        if let panel = box?.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    panel.detachContentAndClose()
                }
            } else {
                Task { @MainActor in
                    panel.detachContentAndClose()
                }
            }
        }
    }
}

/// Non-activating floating glass panel ensuring update reminders never steal focus or disrupt CJK IME composition.
public final class UpdateReminderPanel: LiquidGlassPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

private final class FirstMouseUpdateReminderHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Non-intrusive floating reminder card controller surfacing available GitHub Releases (Option A browser download).
@MainActor
@Observable
public final class UpdateReminderController {
    public private(set) var isShowing: Bool = false
    public private(set) var candidate: ReleaseCandidate?
    public var language: AppLanguage = L10n.activeLanguageOverride

    @ObservationIgnored
    public var onDownload: (@MainActor (ReleaseCandidate) -> Void)?
    @ObservationIgnored
    public var onRemindLater: (@MainActor (ReleaseCandidate) -> Void)?
    @ObservationIgnored
    public var onSkipVersion: (@MainActor (ReleaseCandidate) -> Void)?

    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let resources = UpdateReminderResources()
    @ObservationIgnored
    public private(set) var activePanel: UpdateReminderPanel?
    @ObservationIgnored
    private weak var hostingView: FirstMouseUpdateReminderHostingView<UpdateReminderView>?

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    deinit {
        resources.cleanup()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                activePanel = nil
                hostingView = nil
            }
        }
    }

    public func present(
        candidate: ReleaseCandidate,
        language: AppLanguage = L10n.activeLanguageOverride
    ) {
        self.candidate = candidate
        self.language = language
        self.isShowing = true

        let rootView = makeRootView(candidate: candidate, language: language)
        let width: CGFloat = 420
        let height: CGFloat = 310
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = CGRect(
            x: screenFrame.maxX - width - 24,
            y: screenFrame.maxY - height - 24,
            width: width,
            height: height
        )

        if let existing = activePanel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            if let hostingView {
                hostingView.rootView = rootView
            } else {
                let hosting = FirstMouseUpdateReminderHostingView(rootView: rootView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                self.hostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let created = UpdateReminderPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                cornerRadius: ObsidianTheme.panelCornerRadius,
                glassStyle: .hud,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.level = .popUpMenu
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = FirstMouseUpdateReminderHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            self.activePanel = created
            self.hostingView = hosting
            resources.setPanel(created)
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }
    }

    public func refreshLanguage(_ language: AppLanguage) {
        self.language = language
        guard isShowing, let candidate else { return }
        hostingView?.rootView = makeRootView(candidate: candidate, language: language)
    }

    public func dismiss() {
        isShowing = false
        candidate = nil
        if let active = activePanel {
            activePanel = nil
            hostingView = nil
            resources.setPanel(nil)
            active.detachContentAndClose()
        }
    }

    public func teardown() {
        dismiss()
    }

    func triggerDownload() {
        guard let current = candidate else { return }
        dismiss()
        onDownload?(current)
    }

    func triggerRemindLater() {
        guard let current = candidate else { return }
        dismiss()
        onRemindLater?(current)
    }

    func triggerSkipVersion() {
        guard let current = candidate else { return }
        dismiss()
        onSkipVersion?(current)
    }

    private func makeRootView(candidate: ReleaseCandidate, language: AppLanguage) -> UpdateReminderView {
        UpdateReminderView(
            candidate: candidate,
            language: language,
            onDownload: { [weak self] in
                self?.triggerDownload()
            },
            onRemindLater: { [weak self] in
                self?.triggerRemindLater()
            },
            onSkipVersion: { [weak self] in
                self?.triggerSkipVersion()
            },
            onClose: { [weak self] in
                self?.triggerRemindLater()
            }
        )
    }
}

private struct UpdateReminderView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDownloadHovered = false

    let candidate: ReleaseCandidate
    let language: AppLanguage
    let onDownload: () -> Void
    let onRemindLater: () -> Void
    let onSkipVersion: () -> Void
    let onClose: () -> Void

    private var titleText: String {
        String(
            format: L10n.string("updates.reminder.title", language: language),
            candidate.displayTitle
        )
    }

    private var badgeText: String {
        switch candidate.kind {
        case .stable:
            return L10n.string("updates.reminder.badge.stable", language: language)
        case .rollingLatest:
            return L10n.string("updates.reminder.badge.rolling", language: language)
        }
    }

    private var notesText: String {
        let trimmed = candidate.summaryNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return L10n.string("updates.reminder.empty_notes", language: language)
        }
        return trimmed
    }

    var body: some View {
        let hoverTransition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                OpenStageAppIconView(size: 36)

                VStack(alignment: .leading, spacing: 4) {
                    Text(titleText)
                        .font(.system(size: ObsidianTheme.hudSubtitleFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        GlassStatusBadge(
                            badgeText,
                            tone: candidate.kind == .stable ? .success : .info,
                            compact: true
                        )
                        if let sha = candidate.commitSHA, candidate.kind == .rollingLatest {
                            ObsidianKeycapBadge(sha, highlighted: true)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .frame(
                            width: ObsidianTheme.iconButtonMinHitSize,
                            height: ObsidianTheme.iconButtonMinHitSize
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("common.close", language: language))
            }

            ScrollView(.vertical, showsIndicators: true) {
                Text(notesText)
                    .font(.system(size: ObsidianTheme.hudBodyFontSize))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 140)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                    .fill(ObsidianTheme.cardBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                    )
            )

            HStack(spacing: 8) {
                Button(action: onSkipVersion) {
                    Text(L10n.string("updates.reminder.skip_version", language: language))
                        .font(.system(size: ObsidianTheme.hudBodyFontSize))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .frame(minWidth: 44, minHeight: max(ObsidianTheme.iconButtonMinHitSize, 28))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("updates.reminder.skip_version", language: language))

                Spacer(minLength: 4)

                Button(action: onRemindLater) {
                    Text(L10n.string("updates.reminder.remind_later", language: language))
                        .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .accessibilityLabel(L10n.string("updates.reminder.remind_later", language: language))

                Button(action: onDownload) {
                    Text(L10n.string("updates.reminder.download_action", language: language))
                        .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                .fill(
                                    ObsidianTheme.primaryAccent(for: colorScheme)
                                        .opacity(isDownloadHovered ? 0.88 : 1.0)
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isDownloadHovered = hovering
                }
                .animation(hoverTransition, value: isDownloadHovered)
                .accessibilityLabel(L10n.string("updates.reminder.download_action", language: language))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .obsidianPanelChrome(cornerRadius: ObsidianTheme.panelCornerRadius)
    }
}
