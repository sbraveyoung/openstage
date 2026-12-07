import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

// MARK: - ForegroundCommandArbiter (P3-2)

public enum ForegroundUISurface: String, Sendable, Equatable, Hashable, CaseIterable {
    case switcher
    case snapWheel
    case aiStaging
    case tabStackOverview
    case savedSetupPicker
    case settings
    case onboarding
}

/// Serializes conflicting foreground HUDs/commands so opening one surface cleanly dismisses
/// mutually exclusive overlays (e.g., opening Switcher dismisses SnapWheel and vice versa) (P3-2).
@MainActor
@Observable
public final class ForegroundCommandArbiter {
    public private(set) var activeSurface: ForegroundUISurface?
    @ObservationIgnored
    private var dismissHandlers: [ForegroundUISurface: @MainActor () -> Void] = [:]

    public init() {}

    public func register(surface: ForegroundUISurface, onDismiss: @escaping @MainActor () -> Void) {
        dismissHandlers[surface] = onDismiss
    }

    public func activate(_ surface: ForegroundUISurface) {
        if let current = activeSurface, current != surface {
            dismissHandlers[current]?()
        }
        activeSurface = surface
    }

    public func deactivate(_ surface: ForegroundUISurface) {
        if activeSurface == surface {
            activeSurface = nil
        }
    }

    public func dismissAll() {
        for handler in dismissHandlers.values {
            handler()
        }
        activeSurface = nil
    }
}

// MARK: - Visual Multi-Display Topology Mini-Map (P3-2)

public struct DisplayTopologyMiniMapView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let monitors: [MonitorSnapshot]
    public let highlightedDisplayKey: String?

    public init(monitors: [MonitorSnapshot], highlightedDisplayKey: String? = nil) {
        self.monitors = monitors
        self.highlightedDisplayKey = highlightedDisplayKey
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let accentLabel = ObsidianTheme.accentText(for: colorScheme)
        GeometryReader { geo in
            let union = monitors.reduce(CGRect.null) { acc, m in acc.union(m.frame) }
            let safeW = max(1, union.width)
            let safeH = max(1, union.height)
            let scale = min((geo.size.width - 12) / safeW, (geo.size.height - 12) / safeH)
            let offsetX = (geo.size.width - safeW * scale) * 0.5 - union.minX * scale
            let offsetY = (geo.size.height - safeH * scale) * 0.5 - union.minY * scale

            ZStack(alignment: .topLeading) {
                ForEach(monitors) { mon in
                    let isHighlighted = highlightedDisplayKey == mon.stableKey || mon.isMain
                    let rect = CGRect(
                        x: mon.frame.minX * scale + offsetX,
                        y: mon.frame.minY * scale + offsetY,
                        width: max(18, mon.frame.width * scale - 3),
                        height: max(12, mon.frame.height * scale - 3)
                    )
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHighlighted ? accent.opacity(0.22) : Color.primary.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(isHighlighted ? accent : Color.primary.opacity(0.28), lineWidth: 1)
                        )
                        .overlay(
                            Text("\(mon.index)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isHighlighted ? accentLabel : .secondary)
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .frame(height: 68)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - SavedSetupPickerView & SavedSetupSavePickerView (P3-2)

public struct SavedSetupPickerView: View {
    public let setups: [SavedSetupRecord]
    public let monitors: [MonitorSnapshot]
    public let language: AppLanguage
    public let onRestore: (UUID) -> Void
    public let onCancel: () -> Void

    @State private var hoveredSetupID: UUID?

    public init(
        setups: [SavedSetupRecord],
        monitors: [MonitorSnapshot],
        language: AppLanguage = L10n.activeLanguageOverride,
        onRestore: @escaping (UUID) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.setups = setups
        self.monitors = monitors
        self.language = language
        self.onRestore = onRestore
        self.onCancel = onCancel
    }

    public var body: some View {
        let previewSetup = hoveredSetupID.flatMap { id in setups.first { $0.id == id } } ?? setups.first
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.string("saved_setup.picker.title", language: language, fallback: "Restore Workspace Setup"))
                    .font(.headline)
                Spacer()
                Button(L10n.string("common.cancel", language: language, fallback: "Cancel"), action: onCancel)
            }
            DisplayTopologyMiniMapView(monitors: monitors)
            List(setups, id: \.id) { setup in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(setup.name)
                            .font(.subheadline.weight(.semibold))
                        Text(
                            String(
                                format: L10n.string("settings.workspaces.setup_summary", language: language),
                                setup.stages.count,
                                setup.displayTopology.count
                            )
                        )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.string("common.restore", language: language, fallback: "Restore")) {
                        onRestore(setup.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        hoveredSetupID = setup.id
                    } else if hoveredSetupID == setup.id {
                        hoveredSetupID = nil
                    }
                }
            }
            .frame(minHeight: 170)

            if let previewSetup {
                let manifest = SavedSetupLibrary.buildPreviewManifest(
                    for: previewSetup,
                    connectedMonitors: monitors
                )
                SavedSetupManifestPreviewView(manifest: manifest, language: language)
            }
        }
        .padding(16)
        .frame(width: 460, height: 500)
    }
}

/// Hover manifest preview summarizing a Saved Workspace's displays (available/relocated/missing), Stages, windows, panes, and browser tabs (#24).
public struct SavedSetupManifestPreviewView: View {
    public let manifest: SavedSetupPreviewManifest
    public let language: AppLanguage

    public init(
        manifest: SavedSetupPreviewManifest,
        language: AppLanguage = L10n.activeLanguageOverride
    ) {
        self.manifest = manifest
        self.language = language
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(manifest.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(
                    String(
                        format: L10n.string("saved_setup.preview.totals_format", language: language),
                        manifest.totalStages,
                        manifest.totalWindows,
                        manifest.totalBrowserTabs
                    )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if !manifest.displays.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(manifest.displays) { display in
                        HStack(spacing: 6) {
                            Image(systemName: "display")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(display.displayName)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            GlassStatusBadge(
                                statusTitle(display.status),
                                tone: statusTone(display.status),
                                compact: true
                            )
                        }
                    }
                }
            }

            if !manifest.stages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(manifest.stages) { stage in
                        HStack(spacing: 6) {
                            Text(stage.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(modeLabel(stage.mode))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text(
                                String(
                                    format: L10n.string("saved_setup.preview.stage_counts_format", language: language),
                                    stage.windowCount,
                                    stage.paneCount,
                                    stage.browserTabCount
                                )
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        if !stage.panes.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(stage.panes.prefix(3).enumerated()), id: \.element.id) { paneIdx, pane in
                                    let resolvedTitle = pane.title.isEmpty
                                        ? String(
                                            format: L10n.string("settings.bento_box.default_pane_name", language: language),
                                            paneIdx + 1
                                        )
                                        : pane.title
                                    let rowSummary = String(
                                        format: L10n.string("saved_setup.preview.pane_row_format", language: language),
                                        resolvedTitle,
                                        pane.windowCount
                                    )
                                    let detailText = pane.windowLabels.isEmpty
                                        ? rowSummary
                                        : "\(rowSummary): \(pane.windowLabels.prefix(2).joined(separator: ", "))"
                                    Text(detailText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if stage.panes.count > 3 {
                                    Text(
                                        String(
                                            format: L10n.string("saved_setup.preview.more_count_format", language: language),
                                            stage.panes.count - 3
                                        )
                                    )
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.leading, 8)
                        }
                        if !stage.windows.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(stage.windows.prefix(4))) { win in
                                    let rowText = win.title.isEmpty ? win.appName : "\(win.appName) — \(win.title)"
                                    Text(rowText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if stage.windows.count > 4 {
                                    Text(
                                        String(
                                            format: L10n.string("saved_setup.preview.more_count_format", language: language),
                                            stage.windows.count - 4
                                        )
                                    )
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.leading, 8)
                        } else if !stage.appNames.isEmpty {
                            Text(stage.appNames.joined(separator: ", "))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func statusTitle(_ status: SavedSetupPreviewDisplayStatus) -> String {
        switch status {
        case .available:
            return L10n.string("saved_setup.preview.display_available", language: language)
        case .relocated:
            return L10n.string("saved_setup.preview.display_relocated", language: language)
        case .missing:
            return L10n.string("saved_setup.preview.display_missing", language: language)
        }
    }

    private func statusTone(_ status: SavedSetupPreviewDisplayStatus) -> GlassSurfaceTone {
        switch status {
        case .available:
            return .success
        case .relocated:
            return .warning
        case .missing:
            return .error
        }
    }

    private func modeLabel(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native: return L10n.string("mode.native", language: language)
        case .bentoBox: return L10n.string("mode.bento_box", language: language)
        case .tabbedLayout: return L10n.string("mode.tabstack", language: language)
        }
    }
}

public struct SavedSetupSavePickerView: View {
    public let monitors: [MonitorSnapshot]
    public let language: AppLanguage
    public let onSave: (String) -> Void
    public let onCancel: () -> Void

    @State private var nameDraft: String = ""

    public init(
        monitors: [MonitorSnapshot],
        language: AppLanguage = L10n.activeLanguageOverride,
        onSave: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.monitors = monitors
        self.language = language
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("saved_setup.save_picker.title", language: language, fallback: "Save Current Workspace Setup"))
                .font(.headline)
            DisplayTopologyMiniMapView(monitors: monitors)
            TextField(
                L10n.string("settings.workspaces.capture_name_placeholder", language: language, fallback: "Workspace name"),
                text: $nameDraft
            )
            .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L10n.string("common.cancel", language: language, fallback: "Cancel"), action: onCancel)
                Button(L10n.string("common.save", language: language, fallback: "Save")) {
                    let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSave(trimmed)
                }
                .buttonStyle(.borderedProminent)
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
