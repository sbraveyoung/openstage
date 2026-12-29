import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

public struct StagesSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var newStageName: String = ""
    @State private var newStageMode: DefaultWindowMode = .native
    @State private var renamingStageID: StageID?
    @State private var stageRenameDraft: String = ""

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let stages = viewModel.stageManager.stages

        Form {
            Section(L10n.string("settings.stages.list_section", language: language)) {
                LabeledContent(L10n.string("settings.stages.default_mode", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.defaultWindowMode },
                            set: { viewModel.setDefaultWindowMode($0) }
                        )
                    ) {
                        ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                            Text(modeLabel(mode)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                HStack(spacing: 8) {
                    TextField(
                        L10n.string("settings.stages.new_stage_placeholder", language: language),
                        text: $newStageName
                    )
                    Picker("", selection: $newStageMode) {
                        ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                            Text(modeLabel(mode)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)

                    Button(L10n.string("common.create", language: language)) {
                        let candidate = newStageName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !candidate.isEmpty else { return }
                        let mode = newStageMode
                        newStageName = ""
                        Task { @MainActor in
                            await viewModel.createStage(name: candidate, mode: mode)
                        }
                    }
                    .disabled(newStageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                    VStack(alignment: .leading, spacing: 8) {
                        if renamingStageID == stage.id {
                            HStack(spacing: 8) {
                                TextField(
                                    L10n.string("settings.stages.new_stage_placeholder", language: language),
                                    text: $stageRenameDraft
                                )
                                .onSubmit { commitStageRename(stageID: stage.id) }
                                Button(L10n.string("common.save", language: language)) {
                                    commitStageRename(stageID: stage.id)
                                }
                                .controlSize(.small)
                                .disabled(stageRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button(L10n.string("common.cancel", language: language)) {
                                    renamingStageID = nil
                                }
                                .controlSize(.small)
                            }
                        } else {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(stage.name)
                                            .fontWeight(stage.id == viewModel.stageManager.activeStageID ? .semibold : .regular)
                                        if stage.id == viewModel.stageManager.activeStageID {
                                            GlassStatusBadge(
                                                L10n.string("settings.stages.active_badge", language: language),
                                                tone: .info,
                                                compact: true
                                            )
                                        }
                                    }
                                    Text(
                                        String(
                                            format: L10n.string("settings.stages.window_summary", language: language),
                                            stage.windows.count,
                                            modeLabel(stage.mode)
                                        )
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button {
                                    viewModel.moveStage(id: stage.id, delta: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(index == 0)
                                .compactHoverTooltip(L10n.string("settings.stages.move_up", language: language), placement: .top)

                                Button {
                                    viewModel.moveStage(id: stage.id, delta: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(index >= stages.count - 1)
                                .compactHoverTooltip(L10n.string("settings.stages.move_down", language: language), placement: .top)

                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { stage.mode },
                                        set: { viewModel.setStageMode(id: stage.id, mode: $0) }
                                    )
                                ) {
                                    ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                                        Text(modeLabel(mode)).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 132)

                                Button(L10n.string("common.rename", language: language)) {
                                    stageRenameDraft = stage.name
                                    renamingStageID = stage.id
                                }
                                .controlSize(.small)

                                Button(L10n.string("common.open", language: language)) {
                                    Task { @MainActor in
                                        await viewModel.switchToStage(id: stage.id)
                                    }
                                }
                                .controlSize(.small)

                                Button(L10n.string("common.delete", language: language), role: .destructive) {
                                    Task { @MainActor in
                                        await viewModel.deleteStage(id: stage.id)
                                    }
                                }
                                .controlSize(.small)
                                .disabled(stages.count <= 1)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.string("settings.stages.bar_section", language: language)) {
                let config = viewModel.preferencesStore.stagesBarConfiguration

                LabeledContent(L10n.string("settings.stages.bar_edge", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { config.edge },
                            set: { newEdge in
                                var updated = viewModel.preferencesStore.stagesBarConfiguration
                                updated.edge = newEdge
                                viewModel.updateStagesBarConfiguration(updated)
                            }
                        )
                    ) {
                        ForEach(StagesBarEdge.allCases, id: \.self) { edge in
                            Text(localizedEdgeName(edge)).tag(edge)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                Toggle(
                    L10n.string("settings.stages.bar_auto_hide", language: language),
                    isOn: Binding(
                        get: { config.isAutoHideEnabled },
                        set: { enabled in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.isAutoHideEnabled = enabled
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    )
                )

                Toggle(
                    L10n.string("settings.stages.bar_flash_on_switch", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stagesBarFlashOnSwitch },
                        set: { viewModel.setStagesBarFlashOnSwitch($0) }
                    )
                )

                Stepper(
                    "\(L10n.string("settings.stages.bar_thickness", language: language)): \(Int(config.hotEdgeThickness)) px",
                    value: Binding(
                        get: { Double(config.hotEdgeThickness) },
                        set: { val in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.hotEdgeThickness = CGFloat(val)
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    ),
                    in: 1...24,
                    step: 1
                )

                let dwellMs = durationMilliseconds(config.autoShowDwellDuration)
                Stepper(
                    "\(L10n.string("settings.stages.bar_dwell", language: language)): \(dwellMs) ms",
                    value: Binding(
                        get: { dwellMs },
                        set: { val in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.autoShowDwellDuration = .milliseconds(val)
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    ),
                    in: 50...1000,
                    step: 25
                )

                let hideDelayMs = durationMilliseconds(config.autoHideDelay)
                Stepper(
                    "\(L10n.string("settings.stages.bar_hide_delay", language: language)): \(hideDelayMs) ms",
                    value: Binding(
                        get: { hideDelayMs },
                        set: { val in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.autoHideDelay = .milliseconds(val)
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    ),
                    in: 100...2000,
                    step: 50
                )

                Stepper(
                    "\(L10n.string("settings.stages.bar_width", language: language)): \(Int(config.panelWidth)) pt",
                    value: Binding(
                        get: { Double(config.panelWidth) },
                        set: { val in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.panelWidth = CGFloat(val)
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    ),
                    in: 160...380,
                    step: 10
                )

                Slider(
                    value: Binding(
                        get: { Double(config.panelHeightRatio) },
                        set: { val in
                            var updated = viewModel.preferencesStore.stagesBarConfiguration
                            updated.panelHeightRatio = CGFloat(val)
                            viewModel.updateStagesBarConfiguration(updated)
                        }
                    ),
                    in: 0.35...0.95
                ) {
                    Text("\(L10n.string("settings.stages.bar_height_ratio", language: language)): \(Int(config.panelHeightRatio * 100))%")
                }
            }

            Section(L10n.string("settings.stages.behavior_section", language: language, fallback: "Stage Behavior")) {
                Toggle(
                    L10n.string("settings.stages.behavior.option_scroll", language: language, fallback: "Option + Scroll to switch Stages"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stageOptionScrollEnabled },
                        set: { viewModel.preferencesStore.stageOptionScrollEnabled = $0 }
                    )
                )
                Toggle(
                    L10n.string("settings.stages.behavior.switch_on_send", language: language, fallback: "Switch to target Stage when sending a window"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stageSwitchOnSend },
                        set: { viewModel.preferencesStore.stageSwitchOnSend = $0 }
                    )
                )
                Toggle(
                    L10n.string("settings.stages.behavior.follow_rule_route", language: language, fallback: "Follow Stage when App Routing moves a new window"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stageFollowOnRuleRoute },
                        set: {
                            viewModel.preferencesStore.stageFollowOnRuleRoute = $0
                            viewModel.stageManager.followOnRuleRoute = $0
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.stages.behavior.follow_activated", language: language, fallback: "Follow Stage when activating an app from Dock"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.followActivatedWindowStage },
                        set: {
                            viewModel.preferencesStore.followActivatedWindowStage = $0
                            viewModel.stageManager.isolateInactiveAppFocusSteals = !$0
                        }
                    )
                )
                Toggle(
                    String(
                        format: L10n.string("settings.stages.behavior.scoped_cmd_backtick", language: language, fallback: "Scope %@ window cycling to active Stage"),
                        viewModel.hotkeyRouter.resolvedSystemWindowCycleShortcut().displayLabel()
                    ),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stageScopedCmdBacktick },
                        set: {
                            viewModel.preferencesStore.stageScopedCmdBacktick = $0
                            viewModel.switcherController.stageScopedAppWindows = $0
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.stages.behavior.highlight_switched", language: language, fallback: "Briefly highlight focused window after Stage switch"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.highlightSwitchedWindow },
                        set: { viewModel.preferencesStore.highlightSwitchedWindow = $0 }
                    )
                )
                Toggle(
                    L10n.string("settings.stages.confirm_close_shortcut", language: language, fallback: "Confirm before closing a non-empty Stage with shortcut"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.confirmCloseStageShortcut },
                        set: { viewModel.preferencesStore.confirmCloseStageShortcut = $0 }
                    )
                )
                LabeledContent(L10n.string("settings.stages.behavior.hide_strategy", language: language, fallback: "Window Hiding")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.stageWindowHideStrategy },
                            set: { viewModel.setStageWindowHideStrategy($0) }
                        )
                    ) {
                        Text(L10n.string("settings.stages.behavior.hide_strategy.app_hide", language: language, fallback: "App Hide"))
                            .tag(StageWindowHideStrategy.appHide)
                        Text(L10n.string("settings.stages.behavior.hide_strategy.edge_park", language: language, fallback: "Edge Park"))
                            .tag(StageWindowHideStrategy.edgePark)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
                Toggle(
                    L10n.string("settings.stages.behavior.transition_curtain", language: language, fallback: "Transition Curtain"),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.stageSwitchTransitionCurtainEnabled },
                        set: { viewModel.setStageSwitchTransitionCurtainEnabled($0) }
                    )
                )
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
    }

    private func commitStageRename(stageID: StageID) {
        let trimmed = stageRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.renameStage(id: stageID, name: trimmed)
        renamingStageID = nil
    }

    private func durationMilliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    private func localizedEdgeName(_ edge: StagesBarEdge) -> String {
        switch edge {
        case .left: return L10n.string("stages_edge.left", language: language)
        case .right: return L10n.string("stages_edge.right", language: language)
        case .bottom: return L10n.string("stages_edge.bottom", language: language)
        case .top: return L10n.string("stages_edge.top", language: language)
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

public struct WorkspacesSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    @State private var workspaceName: String = ""
    @State private var renamingWorkspaceID: UUID?
    @State private var workspaceRenameDraft: String = ""
    @State private var isShowingVisualRestorePicker: Bool = false
    @State private var isShowingVisualSavePicker: Bool = false
    @State private var hoveredWorkspaceID: UUID?

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        Form {
            Section(L10n.string("settings.workspaces.capture_section", language: language)) {
                HStack {
                    TextField(
                        L10n.string("settings.workspaces.capture_name_placeholder", language: language),
                        text: $workspaceName
                    )
                    Button(L10n.string("settings.workspaces.capture_button", language: language)) {
                        let trimmed = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        workspaceName = ""
                        Task { @MainActor in
                            _ = await viewModel.captureWorkspace(name: trimmed)
                        }
                    }
                    .disabled(workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 10) {
                    Button(L10n.string("saved_setup.save_picker.title", language: language, fallback: "Save Current Workspace Setup")) {
                        isShowingVisualSavePicker = true
                    }
                    .controlSize(.small)

                    Button(L10n.string("saved_setup.picker.title", language: language, fallback: "Restore Workspace Setup")) {
                        isShowingVisualRestorePicker = true
                    }
                    .controlSize(.small)
                    .disabled(viewModel.savedSetupLibrary.allSetups().isEmpty)
                }

                Toggle(
                    L10n.string("settings.workspaces.restore_browser_tabs", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.workspaceRestoreBrowserTabs },
                        set: { enabled in
                            viewModel.preferencesStore.workspaceRestoreBrowserTabs = enabled
                            viewModel.callbacks.onWorkspaceRestoreConfigurationChanged?(
                                viewModel.preferencesStore.currentWorkspaceRestoreConfiguration
                            )
                        }
                    )
                )

                BrowserTabsLivePreviewCard(language: language) {
                    viewModel.openAutomationSystemSettings()
                }

                Toggle(
                    L10n.string("settings.workspaces.launch_missing_apps", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.workspaceLaunchMissingApps },
                        set: { enabled in
                            viewModel.preferencesStore.workspaceLaunchMissingApps = enabled
                            viewModel.callbacks.onWorkspaceRestoreConfigurationChanged?(
                                viewModel.preferencesStore.currentWorkspaceRestoreConfiguration
                            )
                        }
                    )
                )

                LabeledContent(L10n.string("settings.workspaces.missing_display_policy", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.workspaceDefaultMissingDisplayPolicy },
                            set: { policy in
                                viewModel.preferencesStore.workspaceDefaultMissingDisplayPolicy = policy
                                viewModel.callbacks.onWorkspaceRestoreConfigurationChanged?(
                                    viewModel.preferencesStore.currentWorkspaceRestoreConfiguration
                                )
                            }
                        )
                    ) {
                        Text(policyLabel(.moveToPrimary)).tag(MissingDisplayPolicy.moveToPrimary)
                        Text(policyLabel(.holdInDisplayHoldingStage)).tag(MissingDisplayPolicy.holdInDisplayHoldingStage)
                        Text(policyLabel(.skip)).tag(MissingDisplayPolicy.skip)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }

            if !viewModel.deniedBrowserAutomationBundleIDs.isEmpty {
                Section {
                    let browserNames = viewModel.deniedBrowserAutomationBundleIDs
                        .map(WorkspaceRestoreHUDController.browserDisplayName(forBundleID:))
                        .joined(separator: ", ")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                            Text(
                                String(
                                    format: L10n.string("workspace_restore.automation.denied_format", language: language),
                                    browserNames
                                )
                            )
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 8) {
                            Button(L10n.string("workspace_restore.automation.open_settings", language: language)) {
                                viewModel.openAutomationSystemSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button(L10n.string("workspace_restore.automation.retry", language: language)) {
                                Task { @MainActor in
                                    await viewModel.retryDeniedBrowserAutomation()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(L10n.string("workspace_restore.automation.skip", language: language)) {
                                viewModel.dismissDeniedAutomationBanner()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(L10n.string("settings.workspaces.saved_section", language: language)) {
                let setups = viewModel.savedSetupLibrary.allSetups()
                if setups.isEmpty {
                    Text(L10n.string("settings.workspaces.empty", language: language))
                        .foregroundStyle(.secondary)
                } else {
                    let monitors = viewModel.monitorManager.connectedMonitors()
                    ForEach(setups, id: \.id) { setup in
                        VStack(alignment: .leading, spacing: 8) {
                            if renamingWorkspaceID == setup.id {
                                HStack(spacing: 8) {
                                    TextField(
                                        L10n.string("settings.workspaces.capture_name_placeholder", language: language),
                                        text: $workspaceRenameDraft
                                    )
                                    .onSubmit { commitWorkspaceRename(id: setup.id) }
                                    Button(L10n.string("common.save", language: language)) {
                                        commitWorkspaceRename(id: setup.id)
                                    }
                                    .controlSize(.small)
                                    .disabled(workspaceRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    Button(L10n.string("common.cancel", language: language)) {
                                        renamingWorkspaceID = nil
                                    }
                                    .controlSize(.small)
                                }
                            } else {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(setup.name)
                                            .font(.headline)
                                        Text(
                                            String(
                                                format: L10n.string("settings.workspaces.setup_summary", language: language),
                                                setup.stages.count,
                                                setup.displayTopology.count
                                            )
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(L10n.string("common.rename", language: language)) {
                                        workspaceRenameDraft = setup.name
                                        renamingWorkspaceID = setup.id
                                    }
                                    .controlSize(.small)
                                    Button(L10n.string("common.restore", language: language)) {
                                        Task { @MainActor in
                                            await viewModel.restoreWorkspace(id: setup.id)
                                        }
                                    }
                                    .controlSize(.small)
                                    Button(L10n.string("common.delete", language: language), role: .destructive) {
                                        viewModel.deleteWorkspace(id: setup.id)
                                    }
                                    .controlSize(.small)
                                }
                            }

                            LabeledContent(L10n.string("settings.workspaces.missing_display_policy", language: language)) {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { setup.missingDisplayPolicy },
                                        set: { viewModel.updateWorkspaceMissingDisplayPolicy(id: setup.id, policy: $0) }
                                    )
                                ) {
                                    Text(policyLabel(.moveToPrimary)).tag(MissingDisplayPolicy.moveToPrimary)
                                    Text(policyLabel(.holdInDisplayHoldingStage)).tag(MissingDisplayPolicy.holdInDisplayHoldingStage)
                                    Text(policyLabel(.skip)).tag(MissingDisplayPolicy.skip)
                                }
                                .labelsHidden()
                                .frame(maxWidth: 230)
                            }
                            .font(.caption)

                            LabeledContent(L10n.string("settings.workspaces.hotkey_label", language: language)) {
                                KeyRecorderView(
                                    combo: Binding(
                                        get: {
                                            setup.hotkey.map {
                                                ShortcutKeyCombo(
                                                    keyCode: $0.keyCode,
                                                    modifiers: ShortcutModifiers(rawValue: $0.modifiersRawValue)
                                                )
                                            }
                                        },
                                        set: { viewModel.updateWorkspaceHotkey($0, id: setup.id) }
                                    ),
                                    language: language,
                                    useGlassBackground: false,
                                    allowSingleKeyShortcuts: true,
                                    onConflictCheck: { candidate in
                                        viewModel.conflictDescriptionForSavedWorkspace(
                                            candidate,
                                            excludingWorkspaceID: setup.id
                                        )
                                    },
                                    onRecordingStateChanged: { recording in
                                        viewModel.setRecordingShortcut(recording)
                                    }
                                )
                                .frame(width: 170, height: 26)
                            }
                            .font(.caption)

                            if hoveredWorkspaceID == setup.id {
                                SavedSetupManifestPreviewView(
                                    manifest: SavedSetupLibrary.buildPreviewManifest(
                                        for: setup,
                                        connectedMonitors: monitors
                                    ),
                                    language: language
                                )
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            if hovering {
                                hoveredWorkspaceID = setup.id
                            } else if hoveredWorkspaceID == setup.id {
                                hoveredWorkspaceID = nil
                            }
                        }
                    }
                }
            }

            Section(L10n.string("settings.workspaces.continuity_section", language: language)) {
                LabeledContent(L10n.string("settings.workspaces.held_displays", language: language)) {
                    Text("\(viewModel.continuityCoordinator.heldEntries.count)")
                }
                LabeledContent(L10n.string("settings.workspaces.last_checkpoint", language: language)) {
                    if let cp = viewModel.continuityCoordinator.lastCheckpoint {
                        Text(
                            String(
                                format: L10n.string("settings.workspaces.checkpoint_summary", language: language),
                                checkpointReasonLabel(cp.reason),
                                cp.stages.count
                            )
                        )
                    } else {
                        Text(L10n.string("common.none", language: language))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(L10n.string("settings.workspaces.browsers_section", language: language)) {
                ForEach(SupportedBrowser.allCases, id: \.self) { browser in
                    LabeledContent(browser.rawValue) {
                        Text(browser.primaryBundleID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingVisualRestorePicker) {
            SavedSetupPickerView(
                setups: viewModel.savedSetupLibrary.allSetups(),
                monitors: viewModel.monitorManager.connectedMonitors(),
                language: language,
                onRestore: { setupID in
                    isShowingVisualRestorePicker = false
                    Task { @MainActor in
                        await viewModel.restoreWorkspace(id: setupID)
                    }
                },
                onCancel: {
                    isShowingVisualRestorePicker = false
                }
            )
        }
        .sheet(isPresented: $isShowingVisualSavePicker) {
            SavedSetupSavePickerView(
                monitors: viewModel.monitorManager.connectedMonitors(),
                language: language,
                onSave: { name in
                    isShowingVisualSavePicker = false
                    Task { @MainActor in
                        _ = await viewModel.captureWorkspace(name: name)
                    }
                },
                onCancel: {
                    isShowingVisualSavePicker = false
                }
            )
        }
    }

    private func commitWorkspaceRename(id: UUID) {
        let trimmed = workspaceRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.renameWorkspace(id: id, to: trimmed)
        renamingWorkspaceID = nil
    }

    private func policyLabel(_ policy: MissingDisplayPolicy) -> String {
        switch policy {
        case .moveToPrimary:
            return L10n.string("settings.workspaces.policy.move_primary", language: language)
        case .holdInDisplayHoldingStage:
            return L10n.string("settings.workspaces.policy.hold_stage", language: language)
        case .skip:
            return L10n.string("settings.workspaces.policy.skip", language: language)
        }
    }

    private func checkpointReasonLabel(_ reason: CheckpointReason) -> String {
        switch reason {
        case .preSleep:
            return L10n.string("settings.workspaces.checkpoint_reason.pre_sleep", language: language, fallback: "Pre-Sleep")
        case .topologyChange:
            return L10n.string("settings.workspaces.checkpoint_reason.topology_change", language: language, fallback: "Display Change")
        case .manual:
            return L10n.string("settings.workspaces.checkpoint_reason.manual", language: language, fallback: "Manual")
        case .periodic:
            return L10n.string("settings.workspaces.checkpoint_reason.periodic", language: language, fallback: "Periodic")
        }
    }
}
