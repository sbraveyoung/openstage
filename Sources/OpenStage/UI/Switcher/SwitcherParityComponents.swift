import AppKit
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

// MARK: - JustifiedRow Proportional Grid Engine (P2-1)

/// Packs variable aspect-ratio window cards into crisp equal-height justified rows.
public struct JustifiedRowItem<ID: Hashable & Sendable>: Sendable, Equatable {
    public let id: ID
    public let aspectRatio: CGFloat

    public init(id: ID, aspectRatio: CGFloat) {
        self.id = id
        self.aspectRatio = max(0.45, min(3.0, aspectRatio.isFinite ? aspectRatio : 1.6))
    }
}

public struct JustifiedRowPlacement<ID: Hashable & Sendable>: Sendable, Equatable {
    public let id: ID
    public let width: CGFloat
    public let height: CGFloat

    public init(id: ID, width: CGFloat, height: CGFloat) {
        self.id = id
        self.width = width
        self.height = height
    }
}

public enum JustifiedRowPacker: Sendable {
    public static func pack<ID: Hashable & Sendable>(
        items: [JustifiedRowItem<ID>],
        availableWidth: CGFloat,
        targetRowHeight: CGFloat = 156,
        spacing: CGFloat = 12,
        maxItemsPerRow: Int = 5
    ) -> [[JustifiedRowPlacement<ID>]] {
        guard !items.isEmpty, availableWidth > 40 else { return [] }
        let safeHeight = max(60, targetRowHeight)
        let safeMax = max(1, maxItemsPerRow)
        var rows: [[JustifiedRowPlacement<ID>]] = []
        var currentRow: [JustifiedRowItem<ID>] = []
        var currentRatioSum: CGFloat = 0

        func flushRow(justify: Bool) {
            guard !currentRow.isEmpty else { return }
            let totalSpacing = spacing * CGFloat(max(0, currentRow.count - 1))
            let usableWidth = max(40, availableWidth - totalSpacing)
            let rowHeight: CGFloat
            if justify && currentRatioSum > 0 {
                rowHeight = min(safeHeight * 1.25, max(safeHeight * 0.72, usableWidth / currentRatioSum))
            } else {
                rowHeight = safeHeight
            }
            let placements = currentRow.map { item in
                JustifiedRowPlacement(
                    id: item.id,
                    width: max(84, rowHeight * item.aspectRatio),
                    height: rowHeight
                )
            }
            rows.append(placements)
            currentRow.removeAll(keepingCapacity: true)
            currentRatioSum = 0
        }

        for item in items {
            let nextRatioSum = currentRatioSum + item.aspectRatio
            let nextSpacing = spacing * CGFloat(currentRow.count)
            let projectedWidth = nextRatioSum * safeHeight + nextSpacing
            if !currentRow.isEmpty && (projectedWidth > availableWidth || currentRow.count >= safeMax) {
                flushRow(justify: true)
            }
            currentRow.append(item)
            currentRatioSum += item.aspectRatio
        }
        flushRow(justify: false)
        return rows
    }
}

// MARK: - Option-Tap Keep-Open State Machine (P2-1)

/// Tracks a standalone `Option` tap while Switcher is open to pin Switcher into Keep-Open mode.
public struct SwitcherKeepOpenDetector: Sendable, Equatable {
    public private(set) var isKeepOpenPinned: Bool = false
    private var optionDownTimestamp: TimeInterval?
    private var hadOtherKeyDuringOption: Bool = false

    public init() {}

    public mutating func reset() {
        isKeepOpenPinned = false
        optionDownTimestamp = nil
        hadOtherKeyDuringOption = false
    }

    public mutating func setPinned(_ pinned: Bool) {
        isKeepOpenPinned = pinned
        optionDownTimestamp = nil
        hadOtherKeyDuringOption = false
    }

    public mutating func recordKeyDown() {
        if optionDownTimestamp != nil {
            hadOtherKeyDuringOption = true
        }
    }

    /// Processes a modifier change and returns `true` if Keep-Open mode just toggled ON.
    @discardableResult
    public mutating func processFlagsChanged(
        _ modifiers: ShortcutModifiers,
        timestamp: TimeInterval,
        maxTapDuration: TimeInterval = 0.35
    ) -> Bool {
        let hasOption = modifiers.contains(.option)
        if hasOption && optionDownTimestamp == nil {
            optionDownTimestamp = timestamp
            hadOtherKeyDuringOption = false
            return false
        }
        if !hasOption, let downAt = optionDownTimestamp {
            optionDownTimestamp = nil
            let elapsed = timestamp - downAt
            if !hadOtherKeyDuringOption && elapsed >= 0 && elapsed <= maxTapDuration {
                isKeepOpenPinned.toggle()
                return isKeepOpenPinned
            }
        }
        return false
    }
}

// MARK: - SwitcherFooter (P2-1)

public struct SwitcherFooterView: View {
    public let language: AppLanguage
    public let isKeepOpenPinned: Bool
    public let canBringToActiveStage: Bool
    public let showsOptionKeepOpenHint: Bool
    public let onBringToActiveStage: () -> Void
    public let onToggleKeepOpen: () -> Void

    public init(
        language: AppLanguage = L10n.activeLanguageOverride,
        isKeepOpenPinned: Bool,
        canBringToActiveStage: Bool,
        showsOptionKeepOpenHint: Bool = true,
        onBringToActiveStage: @escaping () -> Void,
        onToggleKeepOpen: @escaping () -> Void
    ) {
        self.language = language
        self.isKeepOpenPinned = isKeepOpenPinned
        self.canBringToActiveStage = canBringToActiveStage
        self.showsOptionKeepOpenHint = showsOptionKeepOpenHint
        self.onBringToActiveStage = onBringToActiveStage
        self.onToggleKeepOpen = onToggleKeepOpen
    }

    public var body: some View {
        HStack(spacing: 12) {
            hintBadge("⏎", L10n.string("switcher.footer.switch", language: language, fallback: "Switch"))
            hintBadge("⌘1–9", L10n.string("switcher.footer.jump", language: language, fallback: "Stage 1–9"))
            hintBadge("⌘⌥W", L10n.string("switcher.footer.close", language: language, fallback: "Close"))
            hintBadge("⌘⌥G", L10n.string("switcher.footer.group", language: language, fallback: "Group"))
            Button(action: onToggleKeepOpen) {
                hintBadge(
                    showsOptionKeepOpenHint ? "⌥" : "•",
                    isKeepOpenPinned
                        ? L10n.string("switcher.footer.keep_open_on", language: language, fallback: "Pinned Open")
                        : L10n.string("switcher.footer.keep_open", language: language, fallback: "Keep Open"),
                    highlighted: isKeepOpenPinned
                )
            }
            .buttonStyle(.plain)

            Spacer()

            if canBringToActiveStage {
                Button(action: onBringToActiveStage) {
                    Label(
                        L10n.string("switcher.footer.bring_here", language: language, fallback: "Bring to Active Stage"),
                        systemImage: "arrow.down.left.circle.fill"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .compactHoverTooltip(
                    L10n.string("switcher.footer.bring_here_shortcut", language: language, fallback: "Bring Here (⌘⌥B)"),
                    placement: .top
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05))
    }

    private func hintBadge(_ keys: String, _ label: String, highlighted: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.caption2.weight(.semibold).monospaced())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(highlighted ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.10))
                )
            Text(label)
                .font(.caption2)
                .foregroundStyle(highlighted ? Color.accentColor : .secondary)
        }
    }
}

// MARK: - Split List+Preview View (P2-1)

public struct SwitcherListPreviewPane: View {
    public let selectedItem: SwitcherWindowItem?
    public let thumbnail: CGImage?
    public let language: AppLanguage
    public let browserTabsState: SwitcherBrowserTabsState
    public let onCommit: () -> Void
    public let onBringToActiveStage: () -> Void
    public let onCloseWindow: () -> Void
    public let onActivateBrowserTab: ((SwitcherBrowserTabItem) -> Void)?
    public let onOpenAutomationSettings: (() -> Void)?

    public init(
        selectedItem: SwitcherWindowItem?,
        thumbnail: CGImage?,
        language: AppLanguage = L10n.activeLanguageOverride,
        browserTabsState: SwitcherBrowserTabsState = .idle,
        onCommit: @escaping () -> Void,
        onBringToActiveStage: @escaping () -> Void,
        onCloseWindow: @escaping () -> Void,
        onActivateBrowserTab: ((SwitcherBrowserTabItem) -> Void)? = nil,
        onOpenAutomationSettings: (() -> Void)? = nil
    ) {
        self.selectedItem = selectedItem
        self.thumbnail = thumbnail
        self.language = language
        self.browserTabsState = browserTabsState
        self.onCommit = onCommit
        self.onBringToActiveStage = onBringToActiveStage
        self.onCloseWindow = onCloseWindow
        self.onActivateBrowserTab = onActivateBrowserTab
        self.onOpenAutomationSettings = onOpenAutomationSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = selectedItem {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                    Group {
                        if let thumbnail {
                            Image(decorative: thumbnail, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                                )
                                .shadow(color: Color.black.opacity(0.24), radius: 6, x: 0, y: 2)
                                .padding(8)
                        } else {
                            VStack(spacing: 6) {
                                Image(systemName: "macwindow")
                                    .font(.system(size: 36, weight: .light))
                                    .foregroundStyle(.secondary)
                                Text(item.appName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .id(item.windowID)
                    .transition(.opacity)
                }
                .animation(.easeOut(duration: 0.14), value: item.windowID)
                .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? item.appName : item.title)
                        .font(.headline)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Text(item.appName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !item.stageName.isEmpty {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text(item.stageName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        if item.needsAttention {
                            GlassStatusBadge(
                                L10n.string("switcher.badge.needs_attention", language: language, fallback: "Needs attention"),
                                tone: .warning,
                                compact: true
                            )
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button(L10n.string("switcher.footer.switch", language: language, fallback: "Switch"), action: onCommit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    if !item.isInActiveStage {
                        Button(
                            L10n.string("switcher.footer.bring_here", language: language, fallback: "Bring to Active Stage"),
                            action: onBringToActiveStage
                        )
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                    Button(role: .destructive, action: onCloseWindow) {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .compactHoverTooltip(
                        L10n.string("stagesbar.tooltip.close_window", language: language, fallback: "Close Window"),
                        placement: .top
                    )
                }

                if browserTabsState != .idle && browserTabsState != .unsupported {
                    browserTabsPreviewSection
                }
            } else {
                ContentUnavailableView(
                    L10n.string("switcher.empty_selection", language: language, fallback: "Select a Window"),
                    systemImage: "macwindow.on.rectangle"
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var browserTabsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "safari")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(L10n.string("switcher.browser_tabs.title", language: language, fallback: "Browser Tabs"))
                    .font(.caption.weight(.semibold))
                Spacer()
                if case let .loaded(tabs) = browserTabsState {
                    Text("\(tabs.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            switch browserTabsState {
            case .idle, .unsupported:
                EmptyView()
            case .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.string("settings.browser_tabs.loading", language: language, fallback: "Reading browser tabs…"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            case .permissionDenied:
                HStack(spacing: 8) {
                    Text(L10n.string("settings.browser_tabs.permission_required", language: language, fallback: "Grant Automation permission to preview and switch browser tabs."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if let onOpenAutomationSettings {
                        Button(L10n.string("workspace_restore.automation.open_settings", language: language)) {
                            onOpenAutomationSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            case let .loaded(tabs):
                if tabs.isEmpty {
                    Text(L10n.string("settings.browser_tabs.empty", language: language, fallback: "No open tabs found."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(tabs) { tab in
                                Button {
                                    onActivateBrowserTab?(tab)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(tab.isActive ? Color.accentColor : Color.secondary.opacity(0.35))
                                            .frame(width: 5, height: 5)
                                        Text(tab.title)
                                            .font(.caption2.weight(tab.isActive ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if let host = URL(string: tab.urlString)?.host {
                                            Text(host)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(tab.isActive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                )
        )
    }
}

// MARK: - SwitcherLandingHighlighter (P2-1)

/// Highlights the landed window with `WindowHighlightOverlayController` after Switcher commits.
@MainActor
public final class SwitcherLandingHighlighter {
    private let overlayController: WindowHighlightOverlayController

    public init(overlayController: WindowHighlightOverlayController) {
        self.overlayController = overlayController
    }

    public func highlightLandingWindow(cgFrame: CGRect, primaryDisplayHeight: CGFloat) {
        overlayController.flash(
            cgFrame: cgFrame,
            primaryDisplayHeight: primaryDisplayHeight,
            accentColor: .accentColor,
            duration: 0.55
        )
    }
}
