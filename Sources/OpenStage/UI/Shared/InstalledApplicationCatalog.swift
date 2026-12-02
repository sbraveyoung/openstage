import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageLayout
import OpenStagePersistence
import SwiftUI

// MARK: - Global InstalledApplicationCatalog & Visual App Chooser (P2-5)

public struct CatalogApplicationEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String
    public let bundleURL: URL

    public init(bundleIdentifier: String, displayName: String, bundleURL: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.bundleURL = bundleURL
    }
}

/// Shared catalog enumerating installed macOS applications across `/Applications`,
/// `/System/Applications`, and `~/Applications` with cached icons for instant visual App Picker sheets.
@MainActor
@Observable
public final class InstalledApplicationCatalog {
    public static let shared = InstalledApplicationCatalog()

    public private(set) var applications: [CatalogApplicationEntry] = []
    public private(set) var isLoaded: Bool = false

    @ObservationIgnored
    private var iconCache: [String: NSImage] = [:]

    public init() {}

    public func loadIfNeeded() {
        guard !isLoaded else { return }
        reload()
    }

    public func reload() {
        var foundByBundleID: [String: CatalogApplicationEntry] = [:]
        let fm = FileManager.default
        let searchRoots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items where url.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: url),
                      let bid = bundle.bundleIdentifier,
                      !bid.isEmpty else { continue }
                if foundByBundleID[bid] != nil { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                foundByBundleID[bid] = CatalogApplicationEntry(
                    bundleIdentifier: bid,
                    displayName: name,
                    bundleURL: url
                )
            }
        }

        // Include currently running regular GUI apps even if installed outside standard directories.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bid = app.bundleIdentifier, !bid.isEmpty,
                  let url = app.bundleURL,
                  foundByBundleID[bid] == nil else { continue }
            let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
            foundByBundleID[bid] = CatalogApplicationEntry(
                bundleIdentifier: bid,
                displayName: name,
                bundleURL: url
            )
        }

        applications = foundByBundleID.values.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        isLoaded = true
    }

    public func search(_ query: String) -> [CatalogApplicationEntry] {
        loadIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return applications }
        return applications.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public func icon(for bundleIdentifier: String, size: CGFloat = 20) -> NSImage? {
        let key = "\(bundleIdentifier)#\(Int(size))"
        if let cached = iconCache[key] {
            return cached
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: size, height: size)
        iconCache[key] = img
        return img
    }
}

/// Reusable visual App Picker sheet replacing raw Bundle ID text fields (P2-5).
public struct InstalledApplicationPickerSheet: View {
    public let title: String
    public let language: AppLanguage
    public let excludedBundleIDs: Set<String>
    public let onSelect: (CatalogApplicationEntry) -> Void
    public let onCancel: () -> Void

    @State private var searchQuery: String = ""
    @State private var catalog = InstalledApplicationCatalog.shared

    public init(
        title: String,
        language: AppLanguage = L10n.activeLanguageOverride,
        excludedBundleIDs: Set<String> = [],
        onSelect: @escaping (CatalogApplicationEntry) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.language = language
        self.excludedBundleIDs = excludedBundleIDs
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                Button(L10n.string("common.cancel", language: language, fallback: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }

            TextField(L10n.string("common.search", language: language, fallback: "Search…"), text: $searchQuery)
                .textFieldStyle(.roundedBorder)

            let matches = catalog.search(searchQuery).filter { !excludedBundleIDs.contains($0.bundleIdentifier) }
            List(matches) { app in
                Button {
                    onSelect(app)
                } label: {
                    HStack(spacing: 10) {
                        if let icon = catalog.icon(for: app.bundleIdentifier, size: 22) {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 22, height: 22)
                        } else {
                            Image(systemName: "app.fill")
                                .frame(width: 22, height: 22)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.displayName)
                                .font(.body.weight(.medium))
                            Text(app.bundleIdentifier)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 280)
        }
        .padding(16)
        .frame(width: 400, height: 420)
        .onAppear {
            catalog.loadIfNeeded()
        }
    }
}

// MARK: - Interactive EditableBentoPresetBSP Canvas (P2-5)

/// Interactive visual BSP divider canvas allowing users to drag split dividers directly inside Settings.
public struct EditableBentoPresetBSPCanvas: View {
    @Environment(\.colorScheme) private var colorScheme
    public let preset: BentoPreset
    public let selectedPaneID: UUID?
    public let onUpdateSplitRatio: (UUID, Double) -> Void
    public let onSelectPane: ((UUID) -> Void)?
    public let onSplitPane: ((UUID, BentoSplitAxisRecord) -> Void)?
    public let onRemovePane: ((UUID) -> Void)?

    public init(
        preset: BentoPreset,
        selectedPaneID: UUID? = nil,
        onUpdateSplitRatio: @escaping (UUID, Double) -> Void,
        onSelectPane: ((UUID) -> Void)? = nil,
        onSplitPane: ((UUID, BentoSplitAxisRecord) -> Void)? = nil,
        onRemovePane: ((UUID) -> Void)? = nil
    ) {
        self.preset = preset
        self.selectedPaneID = selectedPaneID
        self.onUpdateSplitRatio = onUpdateSplitRatio
        self.onSelectPane = onSelectPane
        self.onSplitPane = onSplitPane
        self.onRemovePane = onRemovePane
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            let solver = BentoLayoutSolver(defaultTabBarHeight: 0)
            let canvasRect = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: bounds)
            let states = solver.initialPaneStates(for: preset)
            let solved = solver.solve(
                preset: preset,
                in: bounds,
                gap: 6,
                paneStates: states,
                tabBarHeight: 0,
                reserveTabBarSpace: false
            )

            ZStack(alignment: .topLeading) {
                if preset.canvasBounds != BentoPreset.fullScreenCanvasBounds {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(width: max(20, bounds.width), height: max(20, bounds.height))

                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(accent.opacity(0.35), lineWidth: 1)
                        .frame(width: max(20, canvasRect.width), height: max(20, canvasRect.height))
                        .position(x: canvasRect.midX, y: canvasRect.midY)
                }

                ForEach(solved.panes, id: \.id) { pane in
                    let isSelected = selectedPaneID == pane.id
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accent.opacity(isSelected ? 0.24 : 0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(accent.opacity(isSelected ? 0.95 : 0.42), lineWidth: isSelected ? 1.8 : 1)
                        )
                        .overlay(
                            VStack(spacing: 3) {
                                Text(pane.runtime.title ?? L10n.string("settings.bento_box.untitled_pane", fallback: "Pane"))
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                if !pane.runtime.pinnedBundleIDs.isEmpty {
                                    Text(String(format: L10n.string("settings.bento_box.pinned_count", fallback: "%d pinned"), pane.runtime.pinnedBundleIDs.count))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(Int(pane.frame.width))×\(Int(pane.frame.height))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                if isSelected && !preset.isLockedStructure && (onSplitPane != nil || onRemovePane != nil),
                                   pane.frame.width >= 68, pane.frame.height >= 48 {
                                    HStack(spacing: 4) {
                                        if let onSplitPane {
                                            Button {
                                                onSplitPane(pane.id, .horizontal)
                                            } label: {
                                                Image(systemName: "rectangle.split.2x1")
                                                    .font(.caption2)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                            .help(L10n.string("settings.bento_box.split_horizontal", fallback: "Split Left / Right"))
                                            .accessibilityLabel(Text(L10n.string("settings.bento_box.split_horizontal", fallback: "Split Left / Right")))

                                            Button {
                                                onSplitPane(pane.id, .vertical)
                                            } label: {
                                                Image(systemName: "rectangle.split.1x2")
                                                    .font(.caption2)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                            .help(L10n.string("settings.bento_box.split_vertical", fallback: "Split Top / Bottom"))
                                            .accessibilityLabel(Text(L10n.string("settings.bento_box.split_vertical", fallback: "Split Top / Bottom")))
                                        }
                                        if let onRemovePane, preset.rootNode.paneCount > 1 {
                                            Button(role: .destructive) {
                                                onRemovePane(pane.id)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption2)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                            .help(L10n.string("settings.bento_box.remove_pane", fallback: "Remove Pane"))
                                            .accessibilityLabel(Text(L10n.string("settings.bento_box.remove_pane", fallback: "Remove Pane")))
                                        }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                            .padding(4)
                        )
                        .frame(width: max(20, pane.frame.width), height: max(20, pane.frame.height))
                        .position(x: pane.frame.midX, y: pane.frame.midY)
                        .onTapGesture {
                            onSelectPane?(pane.id)
                        }
                }

                ForEach(solved.splitHandles, id: \.splitID) { handle in
                    let isHorizontal = handle.axis == .horizontal
                    let hitW: CGFloat = isHorizontal ? max(12, handle.dividerFrame.width) : max(24, handle.dividerFrame.width)
                    let hitH: CGFloat = isHorizontal ? max(24, handle.dividerFrame.height) : max(12, handle.dividerFrame.height)
                    Capsule(style: .continuous)
                        .fill(preset.isLockedStructure ? Color.secondary.opacity(0.35) : accent)
                        .frame(width: isHorizontal ? 4 : max(24, hitW * 0.4), height: isHorizontal ? max(24, hitH * 0.4) : 4)
                        .frame(width: hitW, height: hitH)
                        .contentShape(Rectangle())
                        .position(x: handle.dividerFrame.midX, y: handle.dividerFrame.midY)
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    guard !preset.isLockedStructure else { return }
                                    let newRatio: Double
                                    if isHorizontal {
                                        let span = max(1, handle.containerFrame.width)
                                        newRatio = Double((value.location.x - handle.containerFrame.minX) / span)
                                    } else {
                                        let span = max(1, handle.containerFrame.height)
                                        newRatio = Double((value.location.y - handle.containerFrame.minY) / span)
                                    }
                                    onUpdateSplitRatio(handle.splitID, BentoPresetNode.clampRatio(newRatio))
                                }
                        )
                }
            }
        }
        .frame(height: 170)
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}
