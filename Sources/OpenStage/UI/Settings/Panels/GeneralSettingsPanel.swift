import AppKit
import OpenStageCore
import OpenStageSystem
import SwiftUI
import UniformTypeIdentifiers

public struct GeneralSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var draggedModule: MenuBarModuleKind?
    @State private var showFactoryResetConfirmation: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let menuBarConfig = viewModel.preferencesStore.menuBarConfiguration

        Form {
            Section(L10n.string("settings.general.startup_section", language: language)) {
                Toggle(
                    L10n.string("settings.general.launch_at_login", language: language),
                    isOn: Binding(
                        get: { viewModel.launchAtLoginEnabled },
                        set: { viewModel.setLaunchAtLogin($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.general.show_menubar_icon", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.showMenuBarIcon },
                        set: { viewModel.setShowMenuBarIcon($0) }
                    )
                )

                LabeledContent(L10n.string("settings.general.language", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.languageOverride },
                            set: { viewModel.setLanguageOverride($0) }
                        )
                    ) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(L10n.string(lang.localizationKey, language: language)).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }

                LabeledContent(L10n.string("settings.general.appearance", language: language, fallback: "Appearance")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.appearanceOverride },
                            set: { newVal in
                                viewModel.preferencesStore.appearanceOverride = newVal
                                switch newVal {
                                case .system: NSApp?.appearance = nil
                                case .light: NSApp?.appearance = NSAppearance(named: .aqua)
                                case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
                                }
                            }
                        )
                    ) {
                        Text(L10n.string("settings.general.appearance.system", language: language, fallback: "System")).tag(AppAppearanceOverride.system)
                        Text(L10n.string("settings.general.appearance.light", language: language, fallback: "Light")).tag(AppAppearanceOverride.light)
                        Text(L10n.string("settings.general.appearance.dark", language: language, fallback: "Dark")).tag(AppAppearanceOverride.dark)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }

                LabeledContent(L10n.string("settings.general.quit_behavior", language: language, fallback: "On Quit")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.quitBehavior },
                            set: { viewModel.preferencesStore.quitBehavior = $0 }
                        )
                    ) {
                        Text(L10n.string("settings.general.quit.restore", language: language, fallback: "Restore All Windows")).tag(AppQuitBehavior.restoreAllWindows)
                        Text(L10n.string("settings.general.quit.keep", language: language, fallback: "Keep Current Layout")).tag(AppQuitBehavior.keepCurrentLayout)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }

            Section(L10n.string("settings.general.menubar_modules_section", language: language, fallback: "Menu Bar Customization")) {
                Text(L10n.string("settings.general.menubar_modules_hint", language: language, fallback: "Toggle modules and drag rows to customize the menu bar order."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(menuBarConfig.orderedModules) { module in
                        let isEnabled = menuBarConfig.enabledModules.contains(module)
                        let isLastEnabled = isEnabled && menuBarConfig.enabledModules.count <= 1
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .foregroundStyle(.secondary)
                            Toggle(
                                localizedMenuBarModuleTitle(module),
                                isOn: Binding(
                                    get: { isEnabled },
                                    set: { newValue in
                                        _ = viewModel.setMenuBarModuleEnabled(module, enabled: newValue)
                                    }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .disabled(isLastEnabled)
                            Spacer()
                            GlassStatusBadge(menuBarModuleSample(module), tone: isEnabled ? .info : .neutral, compact: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )
                        .draggable(module.rawValue) {
                            Text(localizedMenuBarModuleTitle(module))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first,
                                  let source = MenuBarModuleKind(rawValue: raw),
                                  source != module else {
                                return false
                            }
                            viewModel.moveMenuBarModule(source, to: module)
                            return true
                        }
                    }
                }

                LabeledContent(L10n.string("settings.general.menubar_stage_index_style", language: language, fallback: "Stage Index Format")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { menuBarConfig.stageIndexStyle },
                            set: { viewModel.setMenuBarStageIndexStyle($0) }
                        )
                    ) {
                        Text(L10n.string("settings.general.menubar_stage_index.current_total", language: language, fallback: "3/7"))
                            .tag(MenuBarStageIndexStyle.currentOfTotal)
                        Text(L10n.string("settings.general.menubar_stage_index.stepper", language: language, fallback: "‹ 3/7 ›"))
                            .tag(MenuBarStageIndexStyle.stepper)
                        Text(L10n.string("settings.general.menubar_stage_index.index_only", language: language, fallback: "3"))
                            .tag(MenuBarStageIndexStyle.indexOnly)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
            }

            Section(L10n.string("settings.general.permissions_section", language: language)) {
                permissionRow(
                    title: L10n.string("tcc.accessibility.title", language: language),
                    status: viewModel.permissionsManager.snapshot.accessibility,
                    primaryButtonTitle: L10n.string("onboarding.action.grant", language: language),
                    onRequest: {
                        _ = viewModel.permissionsManager.requestAccessibilityPrompt()
                        viewModel.permissionsManager.openSystemSettings(for: .accessibility)
                    },
                    onOpenSettings: { viewModel.permissionsManager.openSystemSettings(for: .accessibility) },
                    onReset: {
                        Task { @MainActor in
                            _ = await viewModel.permissionsManager.resetAndRefreshPermission(.accessibility)
                            _ = viewModel.permissionsManager.requestAccessibilityPrompt()
                            viewModel.permissionsManager.openSystemSettings(for: .accessibility)
                            viewModel.statusMessage = L10n.string("tcc.reset.feedback", language: language)
                        }
                    }
                )
                permissionRow(
                    title: L10n.string("tcc.screen_recording.title", language: language),
                    status: viewModel.permissionsManager.snapshot.screenRecording,
                    primaryButtonTitle: L10n.string("onboarding.action.grant", language: language),
                    onRequest: {
                        let granted = viewModel.permissionsManager.requestScreenRecording()
                        if !granted {
                            AppBundleInstaller.revealCurrentAppInFinder()
                        }
                        viewModel.permissionsManager.openSystemSettings(for: .screenRecording)
                    },
                    onOpenSettings: { viewModel.permissionsManager.openSystemSettings(for: .screenRecording) },
                    onReset: {
                        Task { @MainActor in
                            _ = await viewModel.permissionsManager.resetAndRefreshPermission(.screenRecording)
                            let granted = viewModel.permissionsManager.requestScreenRecording()
                            if !granted {
                                AppBundleInstaller.revealCurrentAppInFinder()
                            }
                            viewModel.permissionsManager.openSystemSettings(for: .screenRecording)
                            viewModel.statusMessage = L10n.string("tcc.reset.feedback", language: language)
                        }
                    }
                )
                if viewModel.permissionsManager.snapshot.screenRecording != .granted {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("settings.permissions.screen_recording_manual_hint", language: language))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button(L10n.string("settings.permissions.reveal_in_finder", language: language)) {
                                AppBundleInstaller.revealCurrentAppInFinder()
                            }
                            .controlSize(.small)

                            if viewModel.isRunningOutsideApplications {
                                Button(L10n.string("settings.permissions.install_applications", language: language)) {
                                    viewModel.installAppToApplicationsFolder()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                permissionRow(
                    title: L10n.string("tcc.automation.title", language: language),
                    status: viewModel.permissionsManager.snapshot.automation,
                    primaryButtonTitle: L10n.string("onboarding.action.test_automation", language: language),
                    onRequest: {
                        Task { @MainActor in
                            viewModel.errorMessage = nil
                            viewModel.statusMessage = L10n.string("onboarding.automation.testing", language: language)
                            let status = await viewModel.permissionsManager.requestAutomation()
                            switch status {
                            case .granted:
                                viewModel.statusMessage = L10n.string("onboarding.automation.feedback_granted", language: language)
                            case .denied:
                                viewModel.statusMessage = nil
                                viewModel.errorMessage = L10n.string("onboarding.automation.feedback_denied", language: language)
                            case .notDetermined:
                                viewModel.statusMessage = L10n.string("onboarding.automation.feedback_not_determined", language: language)
                            case .targetNotRunning:
                                viewModel.statusMessage = L10n.string("onboarding.automation.feedback_not_running", language: language)
                            }
                        }
                    },
                    onOpenSettings: { viewModel.permissionsManager.openSystemSettings(for: .automation) },
                    onReset: {
                        Task { @MainActor in
                            _ = await viewModel.permissionsManager.resetAndRefreshPermission(.automation)
                            viewModel.statusMessage = L10n.string("tcc.reset.feedback", language: language)
                        }
                    }
                )

                BrowserTabsLivePreviewCard(language: language) {
                    viewModel.permissionsManager.openSystemSettings(for: .automation)
                }

                HStack(spacing: 12) {
                    Button(L10n.string("common.refresh", language: language)) {
                        Task { @MainActor in
                            _ = await viewModel.permissionsManager.refreshAll(includeAutomation: true)
                        }
                    }
                    Button(L10n.string("settings.general.open_onboarding", language: language)) {
                        viewModel.callbacks.onOpenOnboarding?()
                    }
                }
            }

            Section(L10n.string("settings.general.backup_section", language: language)) {
                HStack(spacing: 12) {
                    Button(L10n.string("settings.general.export_backup", language: language)) {
                        presentExportPanel()
                    }
                    Button(L10n.string("settings.general.import_backup", language: language)) {
                        presentImportPanel()
                    }
                    Spacer()
                    Button(L10n.string("settings.general.factory_reset", language: language, fallback: "Factory Reset"), role: .destructive) {
                        showFactoryResetConfirmation = true
                    }
                    .confirmationDialog(
                        L10n.string("settings.reset.confirm_title", language: language),
                        isPresented: $showFactoryResetConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button(
                            L10n.string("settings.reset.confirm_action", language: language),
                            role: .destructive
                        ) {
                            viewModel.resetAllSettingsToDefaults()
                        }
                        Button(L10n.string("common.cancel", language: language), role: .cancel) {}
                    } message: {
                        Text(L10n.string("settings.reset.confirm_message", language: language))
                    }
                }
                Text(L10n.string("backup.secret_excluded_note", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .task {
            _ = await viewModel.permissionsManager.refreshAll(includeAutomation: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard viewModel.isSettingsWindowPresented else { return }
            Task { @MainActor in
                _ = await viewModel.permissionsManager.refreshAll(includeAutomation: true)
            }
        }
    }

    private func permissionRow(
        title: String,
        status: TCCPermissionStatus,
        primaryButtonTitle: String,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        GlassCard(cornerRadius: 10, padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    GlassStatusBadge(statusText(status), tone: statusTone(status), compact: true)
                }

                HStack(spacing: 8) {
                    Button(primaryButtonTitle, action: onRequest)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button(L10n.string("common.open", language: language), action: onOpenSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer(minLength: 4)
                    Button(L10n.string("common.reset", language: language), action: onReset)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private func statusTone(_ status: TCCPermissionStatus) -> GlassSurfaceTone {
        switch status {
        case .granted: return .success
        case .denied: return .error
        case .notDetermined, .targetNotRunning: return .warning
        }
    }

    private func statusText(_ status: TCCPermissionStatus) -> String {
        switch status {
        case .granted: return L10n.string("tcc.status.granted", language: language)
        case .denied: return L10n.string("tcc.status.denied", language: language)
        case .notDetermined, .targetNotRunning: return L10n.string("tcc.status.not_determined", language: language)
        }
    }

    private func presentExportPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OpenStage-Backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            _ = viewModel.exportBackup(to: url)
        }
    }

    private func localizedMenuBarModuleTitle(_ module: MenuBarModuleKind) -> String {
        switch module {
        case .logo:
            return L10n.string("settings.general.menubar_module.logo", language: language, fallback: "OpenStage Logo")
        case .stageIndex:
            return L10n.string("settings.general.menubar_module.stage_index", language: language, fallback: "Stage Index")
        case .windowCount:
            return L10n.string("settings.general.menubar_module.window_count", language: language, fallback: "Total Window Count")
        case .stageName:
            return L10n.string("settings.general.menubar_module.stage_name", language: language, fallback: "Stage Name")
        case .windowModes:
            return L10n.string("settings.general.menubar_module.window_modes", language: language, fallback: "Window Modes")
        }
    }

    private func menuBarModuleSample(_ module: MenuBarModuleKind) -> String {
        let totalStages = max(1, viewModel.stageManager.stages.count)
        let activeIdx = viewModel.stageManager.stages.firstIndex(where: { $0.id == viewModel.stageManager.activeStageID }) ?? 0
        switch module {
        case .logo:
            return "◎"
        case .stageIndex:
            switch viewModel.preferencesStore.menuBarConfiguration.stageIndexStyle {
            case .currentOfTotal: return "\(activeIdx + 1)/\(totalStages)"
            case .stepper: return "‹ \(activeIdx + 1)/\(totalStages) ›"
            case .indexOnly: return "\(activeIdx + 1)"
            }
        case .windowCount:
            let count = Set(viewModel.stageManager.stages.flatMap(\.windows)).count
            return "\(count)"
        case .stageName:
            return viewModel.stageManager.activeStage?.name ?? L10n.string("app.name", language: language)
        case .windowModes:
            let activeMode = viewModel.stageManager.activeStage?.mode ?? .native
            return MenuBarManager.modeDisplayName(activeMode)
        }
    }

    private func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            _ = viewModel.importBackup(from: url)
        }
    }
}

/// Interactive browser-tab live preview card shared between General -> Permissions and Workspaces Settings (#5).
struct BrowserTabsLivePreviewCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let language: AppLanguage
    let onOpenAutomationSettings: () -> Void

    @State private var isExpanded: Bool = false
    @State private var isLoading: Bool = false
    @State private var didLoadOnce: Bool = false
    @State private var browserGroups: [(browser: SupportedBrowser, bundleID: String, tabs: [BrowserTabScripting.LiveBrowserTabEntry])] = []
    @State private var deniedBundleIDs: [String] = []
    @State private var failureDetails: [(bundleID: String, reason: String)] = []

    var body: some View {
        GlassCard(cornerRadius: ObsidianTheme.cardCornerRadius, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "safari")
                        .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("settings.browser_tabs.preview_title", language: language, fallback: "Live Browser Tabs Preview"))
                            .font(.subheadline.weight(.semibold))
                        Text(L10n.string("settings.browser_tabs.preview_subtitle", language: language, fallback: "Inspect and jump directly to open tabs in Safari, Chrome, Edge, or Arc."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button(
                        isExpanded
                            ? L10n.string("common.refresh", language: language)
                            : L10n.string("settings.browser_tabs.preview_button", language: language, fallback: "Preview Browser Tabs")
                    ) {
                        isExpanded = true
                        Task { @MainActor in
                            await loadRunningTabs()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isLoading)
                }

                if isExpanded {
                    Divider()

                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.string("settings.browser_tabs.loading", language: language, fallback: "Reading browser tabs…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if !deniedBundleIDs.isEmpty && browserGroups.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                            Text(L10n.string("settings.browser_tabs.permission_required", language: language, fallback: "Grant Automation permission to preview and switch browser tabs."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.string("workspace_restore.automation.open_settings", language: language)) {
                                onOpenAutomationSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else if didLoadOnce && browserGroups.isEmpty && !failureDetails.isEmpty {
                        let summary = failureDetails
                            .map { "\(WorkspaceRestoreHUDController.browserDisplayName(forBundleID: $0.bundleID)): \($0.reason)" }
                            .joined(separator: "; ")
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                            Text(
                                String(
                                    format: L10n.string(
                                        "settings.browser_tabs.capture_failed_format",
                                        language: language,
                                        fallback: "Could not read browser tabs: %@"
                                    ),
                                    summary
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    } else if didLoadOnce && browserGroups.isEmpty {
                        Text(L10n.string("settings.browser_tabs.no_running_browser", language: language, fallback: "No open tabs found in running supported browsers (Safari, Chrome, Edge, Brave, Arc, Vivaldi, Opera)."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(browserGroups, id: \.bundleID) { group in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(WorkspaceRestoreHUDController.browserDisplayName(forBundleID: group.bundleID)) (\(group.tabs.count))")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)

                                        ForEach(group.tabs) { tab in
                                            Button {
                                                Task { @MainActor in
                                                    _ = await BrowserTabScripting().activateTab(
                                                        bundleIdentifier: tab.bundleIdentifier,
                                                        windowIndex: tab.windowIndex,
                                                        tabIndex: tab.tabIndex,
                                                        tabURL: tab.urlString
                                                    )
                                                }
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Circle()
                                                        .fill(tab.isActive ? ObsidianTheme.primaryAccent(for: colorScheme) : Color.secondary.opacity(0.35))
                                                        .frame(width: 6, height: 6)
                                                    Text(tab.title)
                                                        .font(.caption.weight(tab.isActive ? .semibold : .regular))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    Spacer(minLength: 6)
                                                    if let host = URL(string: tab.urlString)?.host {
                                                        Text(host)
                                                            .font(.caption2)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(
                                                    RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                                        .fill(tab.isActive ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.12) : Color.primary.opacity(0.05))
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel(tab.title)
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    }
                }
            }
        }
    }

    @MainActor
    private func loadRunningTabs() async {
        isLoading = true
        defer {
            isLoading = false
            didLoadOnce = true
        }
        let runningBundleIDs = BrowserTabScripting.runningSupportedBrowserBundleIDs(includeGecko: false)
        guard !runningBundleIDs.isEmpty else {
            browserGroups = []
            deniedBundleIDs = []
            failureDetails = []
            return
        }
        let captured = await BrowserTabScripting().captureRunningBrowserTabsDetailed(
            bundleIdentifiers: runningBundleIDs,
            timeout: .seconds(8)
        )
        browserGroups = captured.tabsByBrowser
        deniedBundleIDs = captured.deniedBundleIDs
        failureDetails = captured.failedReasons
    }
}
