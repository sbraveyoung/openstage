import SwiftUI

/// Root 12-panel Settings view styled with `SystemGlassBackground` and unified Liquid Glass split navigation.
public struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    public var forceVisualEffectFallback: Bool
    public weak var controller: SettingsWindowController?

    public init(
        viewModel: SettingsViewModel,
        forceVisualEffectFallback: Bool = false,
        controller: SettingsWindowController? = nil
    ) {
        self.viewModel = viewModel
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.controller = controller
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    private var filteredPanels: [SettingsPanelID] {
        let query = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SettingsPanelID.allCases }
        return SettingsPanelID.allCases.filter { panel in
            panel.title(language: language).localizedCaseInsensitiveContains(query)
                || panel.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    public var body: some View {
        NavigationSplitView {
            Group {
                if filteredPanels.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(L10n.string("settings.search.empty", language: language))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
                } else {
                    List(selection: $viewModel.selectedPanel) {
                        let visibleSet = Set(filteredPanels)
                        ForEach(SettingsSidebarGroup.allCases) { group in
                            let groupPanels = group.panels.filter { visibleSet.contains($0) }
                            if !groupPanels.isEmpty {
                                Section(group.title(language: language)) {
                                    ForEach(groupPanels) { panel in
                                        Label(panel.title(language: language), systemImage: panel.symbolName)
                                            .tag(panel)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                }
            }
            .scrollIndicators(.automatic)
            .searchable(text: $viewModel.searchText, prompt: L10n.string("common.search", language: language))
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 265)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                panelHeader
                Divider()
                    .opacity(0.6)
                if let error = viewModel.errorMessage {
                    statusStrip(message: error, isError: true)
                } else if let status = viewModel.statusMessage {
                    statusStrip(message: status, isError: false)
                }
                panelBody
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollIndicators(.automatic)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    SystemGlassBackground(
                        style: .hud,
                        cornerRadius: 0,
                        tintColor: ObsidianTheme.panelTintNSColor,
                        forceVisualEffectFallback: forceVisualEffectFallback
                    )
                    ObsidianTheme.panelBackground(
                        for: colorScheme,
                        opacity: colorScheme == .dark ? 0.76 : 0.84
                    )
                    .allowsHitTesting(false)
                }
                .ignoresSafeArea()
            }
        }
        .tint(ObsidianTheme.primaryAccent(for: colorScheme))
        .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
        .scrollIndicators(.automatic)
        .frame(minWidth: 880, minHeight: 600)
    }

    private var panelHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.selectedPanel.title(language: language))
                    .font(.title2.weight(.semibold))
                Text(viewModel.selectedPanel.subtitle(language: language))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func statusStrip(message: String, isError: Bool) -> some View {
        GlassBanner(
            tone: isError ? .error : .success,
            iconName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
            message: message,
            cornerRadius: 10
        ) {
            Button(L10n.string("common.close", language: language)) {
                viewModel.errorMessage = nil
                viewModel.statusMessage = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var panelBody: some View {
        switch viewModel.selectedPanel {
        case .general:
            GeneralSettingsPanel(viewModel: viewModel)
        case .stages:
            StagesSettingsPanel(viewModel: viewModel)
        case .workspaces:
            WorkspacesSettingsPanel(viewModel: viewModel)
        case .snapWheel:
            SnapWheelSettingsPanel(viewModel: viewModel)
        case .switcher:
            SwitcherSettingsPanel(viewModel: viewModel)
        case .bentoBox:
            BentoBoxSettingsPanel(viewModel: viewModel)
        case .tiling:
            TilingSettingsPanel(viewModel: viewModel)
        case .aiStaging:
            AIStagingSettingsPanel(viewModel: viewModel)
        case .apps:
            AppsSettingsPanel(viewModel: viewModel)
        case .monitors:
            MonitorsSettingsPanel(viewModel: viewModel)
        case .shortcuts:
            ShortcutsSettingsPanel(viewModel: viewModel)
        case .updateSupport:
            UpdateSupportSettingsPanel(viewModel: viewModel)
        }
    }
}

/// Compact trailing titlebar/toolbar accessory displaying the active version badge and pin-on-top toggle.
public struct SettingsTitlebarAccessoryView: View {
    @Bindable public var viewModel: SettingsViewModel
    public weak var controller: SettingsWindowController?

    public init(viewModel: SettingsViewModel, controller: SettingsWindowController?) {
        self.viewModel = viewModel
        self.controller = controller
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        HStack(spacing: 8) {
            ObsidianKeycapBadge("v\(SettingsBackupCoordinator.currentAppVersion())")

            Button {
                if let controller {
                    controller.togglePinnedOnTop()
                } else {
                    viewModel.isWindowPinnedOnTop.toggle()
                }
            } label: {
                Image(systemName: viewModel.isWindowPinnedOnTop ? "pin.fill" : "pin")
                    .foregroundStyle(viewModel.isWindowPinnedOnTop ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.borderless)
            .compactHoverTooltip(
                L10n.string("settings.toolbar.pin_on_top", language: language, fallback: "Keep Settings on Top"),
                placement: .bottom
            )
        }
        .padding(.trailing, 12)
        .padding(.vertical, 4)
    }
}
