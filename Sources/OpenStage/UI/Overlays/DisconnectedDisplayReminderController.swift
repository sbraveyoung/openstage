import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

private final class DisconnectedReminderPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
    init(_ panel: LiquidGlassPanel) { self.panel = panel }
}

private final class DisconnectedReminderResources: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<DisconnectedReminderPanelBox?>(initialState: nil)

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0 = panel.map(DisconnectedReminderPanelBox.init) }
    }

    func cleanup() {
        let box = lock.withLock { current -> DisconnectedReminderPanelBox? in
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

private final class DisconnectedReminderPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseReminderHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Non-blocking Liquid Glass reminder surfaced when a known display stays disconnected >= 7 days (#23).
@MainActor
@Observable
public final class DisconnectedDisplayReminderController {
    public private(set) var isShowing: Bool = false
    public private(set) var records: [KnownDisplayRecord] = []
    public var language: AppLanguage = L10n.activeLanguageOverride

    @ObservationIgnored
    public var onForgetDisplay: (@MainActor (_ displayKey: String) -> Void)?
    @ObservationIgnored
    public var onOpenDisplaysSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onKeep: (@MainActor (_ displayKeys: [String]) -> Void)?

    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let resources = DisconnectedReminderResources()
    @ObservationIgnored
    private weak var panel: DisconnectedReminderPanel?
    @ObservationIgnored
    private weak var hostingView: FirstMouseReminderHostingView<DisconnectedDisplayReminderView>?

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
                panel = nil
                hostingView = nil
            }
        }
    }

    public func present(
        records: [KnownDisplayRecord],
        heldCountsByKey: [String: Int] = [:],
        language: AppLanguage = L10n.activeLanguageOverride
    ) {
        guard !records.isEmpty else {
            dismiss()
            return
        }
        self.records = records
        self.language = language
        self.isShowing = true

        let rootView = DisconnectedDisplayReminderView(
            records: records,
            heldCountsByKey: heldCountsByKey,
            language: language,
            onForgetDisplay: { [weak self] key in
                self?.onForgetDisplay?(key)
            },
            onOpenDisplaysSettings: { [weak self] in
                self?.onOpenDisplaysSettings?()
                self?.dismiss()
            },
            onKeep: { [weak self] in
                let keys = records.map(\.displayKey)
                self?.dismiss()
                self?.onKeep?(keys)
            }
        )

        let width: CGFloat = 410
        let height: CGFloat = min(320, CGFloat(116 + records.count * 44))
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = CGRect(
            x: screenFrame.maxX - width - 24,
            y: screenFrame.maxY - height - 24,
            width: width,
            height: height
        )

        if let existing = panel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            if let hostingView {
                hostingView.rootView = rootView
            } else {
                let hosting = FirstMouseReminderHostingView(rootView: rootView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                self.hostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let created = DisconnectedReminderPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                cornerRadius: 16,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.level = .popUpMenu
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = FirstMouseReminderHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            self.panel = created
            self.hostingView = hosting
            resources.setPanel(created)
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }
    }

    public func dismiss() {
        isShowing = false
        records = []
        if let active = panel {
            panel = nil
            hostingView = nil
            resources.setPanel(nil)
            active.detachContentAndClose()
        }
    }

    public func teardown() {
        dismiss()
    }
}

private struct DisconnectedDisplayReminderView: View {
    @Environment(\.colorScheme) private var colorScheme
    let records: [KnownDisplayRecord]
    let heldCountsByKey: [String: Int]
    let language: AppLanguage
    let onForgetDisplay: (String) -> Void
    let onOpenDisplaysSettings: () -> Void
    let onKeep: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: ObsidianTheme.hudTitleFontSize, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("monitors.reminder.title", language: language))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L10n.string("monitors.reminder.subtitle", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(records) { record in
                        let days = max(
                            7,
                            Int((Date().timeIntervalSince(record.disconnectedAt ?? record.lastSeenAt)) / 86_400)
                        )
                        let heldCount = heldCountsByKey[record.displayKey] ?? 0
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(
                                    String(
                                        format: L10n.string("monitors.reminder.item_meta_format", language: language),
                                        days,
                                        heldCount
                                    )
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button(L10n.string("monitors.not_connected.forget", language: language)) {
                                onForgetDisplay(record.displayKey)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack(spacing: 8) {
                Button(L10n.string("monitors.reminder.open_settings", language: language)) {
                    onOpenDisplaysSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button(L10n.string("monitors.reminder.keep", language: language)) {
                    onKeep()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
