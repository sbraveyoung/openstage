import OpenStageCore
import OpenStagePersistence
import SwiftUI

public struct AIStagingSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    @State private var newPromptName: String = ""
    @State private var newPromptBody: String = ""
    @State private var isShowingInstructionsWizard: Bool = false
    @State private var offlinePromptPreview: AIStagingPromptPreview?
    @State private var isShowingPromptPreview: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        Form {
            Section(L10n.string("settings.ai_staging.provider_section", language: language)) {
                LabeledContent(L10n.string("settings.ai_staging.provider", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.activeAIProvider },
                            set: { viewModel.selectAIProvider($0) }
                        )
                    ) {
                        ForEach(AIProviderMetadata.supportedProviders, id: \.self) { provider in
                            Text(AIProviderMetadata.displayName(for: provider)).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }

                if viewModel.isOnDeviceAIProviderSelected {
                    let availability = viewModel.onDeviceAIModelAvailability
                    LabeledContent(L10n.string("ai_v2.on_device.status_label", language: language)) {
                        GlassStatusBadge(
                            availability.isAvailable
                                ? L10n.string("ai_v2.badge.on_device", language: language)
                                : L10n.string(
                                    availability.unavailableReason?.localizationKey ?? "ai_v2.on_device.unavailable_generic",
                                    language: language
                                ),
                            tone: availability.isAvailable ? .success : .warning,
                            compact: true
                        )
                    }

                    HStack(spacing: 12) {
                        Button {
                            if let preview = try? viewModel.buildOfflinePromptPreview() {
                                offlinePromptPreview = preview
                                isShowingPromptPreview = true
                            }
                        } label: {
                            Label(
                                L10n.string("aistaging.action.preview_prompt", language: language, fallback: "Prompt Preview"),
                                systemImage: "doc.text.magnifyingglass"
                            )
                        }

                        Button {
                            Task { @MainActor in
                                _ = await viewModel.testAIConnection()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.isTestingAIConnection {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(L10n.string("ai_v2.on_device.check_availability", language: language))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.isTestingAIConnection)
                    }

                    if let testMessage = viewModel.aiConnectionTestMessage, !testMessage.isEmpty {
                        GlassBanner(
                            tone: viewModel.aiConnectionTestSucceeded ? .success : .error,
                            message: testMessage,
                            cornerRadius: 10
                        )
                    }
                } else {
                    LabeledContent(L10n.string("settings.ai_staging.endpoint_region", language: language, fallback: "Endpoint Region")) {
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.preferencesStore.aiEndpointRegion },
                                set: { viewModel.selectAIEndpointRegion($0) }
                            )
                        ) {
                            Text(L10n.string("settings.ai_staging.region.international", language: language, fallback: "International"))
                                .tag(AIEndpointRegionPreset.international)
                            Text(L10n.string("settings.ai_staging.region.domestic", language: language, fallback: "Domestic (CN)"))
                                .tag(AIEndpointRegionPreset.domestic)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 240)
                    }

                    LabeledContent(L10n.string("settings.ai_staging.catalog_preset", language: language, fallback: "Provider Catalog")) {
                        Menu(L10n.string("settings.ai_staging.catalog_preset", language: language, fallback: "Provider Catalog")) {
                            ForEach(ModelsDevCatalog.providers(prioritizing: viewModel.preferencesStore.aiEndpointRegion)) { descriptor in
                                Button("\(descriptor.displayName) — \(descriptor.defaultModel)") {
                                    viewModel.applyCatalogProvider(descriptor)
                                }
                            }
                        }
                        .frame(maxWidth: 240, alignment: .trailing)
                    }

                    TextField(
                        L10n.string("settings.ai_staging.endpoint", language: language),
                        text: $viewModel.aiEndpointURLInput
                    )
                    .onSubmit { viewModel.saveAIProviderConfig() }

                    TextField(
                        L10n.string("settings.ai_staging.model", language: language),
                        text: $viewModel.aiModelInput
                    )
                    .onSubmit { viewModel.saveAIProviderConfig() }

                    HStack(spacing: 12) {
                        Button(L10n.string("common.save", language: language)) {
                            viewModel.saveAIProviderConfig()
                        }

                        Button {
                            if let preview = try? viewModel.buildOfflinePromptPreview() {
                                offlinePromptPreview = preview
                                isShowingPromptPreview = true
                            }
                        } label: {
                            Label(
                                L10n.string("aistaging.action.preview_prompt", language: language, fallback: "Prompt Preview"),
                                systemImage: "doc.text.magnifyingglass"
                            )
                        }

                        Button {
                            Task { @MainActor in
                                _ = await viewModel.testAIConnection()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.isTestingAIConnection {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(L10n.string("settings.ai_staging.test_connection", language: language))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.isTestingAIConnection)
                    }

                    if let testMessage = viewModel.aiConnectionTestMessage, !testMessage.isEmpty {
                        GlassBanner(
                            tone: viewModel.aiConnectionTestSucceeded ? .success : .error,
                            message: testMessage,
                            cornerRadius: 10
                        )
                    }

                    HStack {
                        SecureField(
                            L10n.string("settings.ai_staging.api_key", language: language),
                            text: $viewModel.apiKeyInput
                        )
                        Button(L10n.string("common.save", language: language)) {
                            viewModel.saveAIAPIKey(viewModel.apiKeyInput)
                        }
                        .disabled(viewModel.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if viewModel.hasStoredAPIKey {
                            Button(L10n.string("common.delete", language: language), role: .destructive) {
                                viewModel.deleteAIAPIKey()
                            }
                        }
                    }

                    Text(
                        viewModel.hasStoredAPIKey
                            ? L10n.string("settings.ai_staging.api_key_saved", language: language)
                            : L10n.string("settings.ai_staging.api_key_missing", language: language)
                    )
                    .font(.caption)
                    .foregroundStyle(viewModel.hasStoredAPIKey ? ObsidianTheme.accentText(for: colorScheme) : .secondary)
                }
            }

            Section(L10n.string("settings.ai_staging.privacy_section", language: language)) {
                Toggle(
                    L10n.string("settings.ai_staging.redact_titles", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.aiPrivacyOptions.redactWindowTitles },
                        set: {
                            viewModel.preferencesStore.aiPrivacyOptions.redactWindowTitles = $0
                            viewModel.syncAIPrivacyOptions()
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.ai_staging.exclude_hidden", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.aiExcludeHiddenWindows },
                        set: { viewModel.setAIExcludeHiddenWindows($0) }
                    )
                )
                Toggle(
                    L10n.string("settings.ai_staging.exclude_minimized", language: language),
                    isOn: Binding(
                        get: { !viewModel.preferencesStore.aiPrivacyOptions.includeMinimizedWindows },
                        set: {
                            viewModel.preferencesStore.aiPrivacyOptions.includeMinimizedWindows = !$0
                            viewModel.syncAIPrivacyOptions()
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.ai_staging.only_active_stage", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.aiOnlyActiveStage },
                        set: { viewModel.setAIOnlyActiveStage($0) }
                    )
                )
                Stepper(
                    "\(L10n.string("settings.ai_staging.max_windows", language: language)): \(viewModel.preferencesStore.aiPrivacyOptions.maxWindows)",
                    value: Binding(
                        get: { viewModel.preferencesStore.aiPrivacyOptions.maxWindows },
                        set: {
                            viewModel.preferencesStore.aiPrivacyOptions.maxWindows = $0
                            viewModel.syncAIPrivacyOptions()
                        }
                    ),
                    in: 10...200,
                    step: 10
                )
                Stepper(
                    "\(L10n.string("settings.ai_staging.max_title_length", language: language)): \(viewModel.preferencesStore.aiPrivacyOptions.maxTitleLength)",
                    value: Binding(
                        get: { viewModel.preferencesStore.aiPrivacyOptions.maxTitleLength },
                        set: {
                            viewModel.preferencesStore.aiPrivacyOptions.maxTitleLength = $0
                            viewModel.syncAIPrivacyOptions()
                        }
                    ),
                    in: 24...240,
                    step: 16
                )
            }

            Section(L10n.string("context_trigger.section.title", language: language)) {
                LabeledContent(L10n.string("context_trigger.display.connect_preset", language: language)) {
                    Picker(
                        "",
                        selection: Binding<DisplayWarmPreset?>(
                            get: { viewModel.contextTriggerConfig.applyWarmPresetOnExternalConnect },
                            set: { viewModel.setExternalConnectWarmPreset($0) }
                        )
                    ) {
                        Text(L10n.string("context_trigger.display.preset_off", language: language))
                            .tag(DisplayWarmPreset?.none)
                        ForEach(DisplayWarmPreset.allCases) { preset in
                            Text(L10n.string(preset.localizationKey, language: language))
                                .tag(Optional(preset))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }

                Toggle(
                    L10n.string("context_trigger.display.auto_rebalance", language: language),
                    isOn: Binding(
                        get: { viewModel.contextTriggerConfig.autoRebalanceOnTopologyChange },
                        set: { viewModel.setAutoRebalanceOnTopologyChange($0) }
                    )
                )

                HStack {
                    Toggle(
                        L10n.string("context_trigger.meeting.shield_toggle", language: language),
                        isOn: Binding(
                            get: { viewModel.contextTriggerConfig.meetingShieldEnabled },
                            set: { viewModel.setMeetingShieldEnabled($0) }
                        )
                    )
                    if viewModel.isMeetingShieldActive {
                        Spacer()
                        GlassStatusBadge(
                            L10n.string("context_trigger.meeting.active_badge", language: language),
                            tone: .info,
                            compact: true
                        )
                    }
                }

                if viewModel.contextTriggerConfig.meetingShieldEnabled {
                    HStack(spacing: 8) {
                        TextField(
                            L10n.string("context_trigger.meeting.apps_label", language: language),
                            text: $viewModel.meetingBundleIDsInput
                        )
                        .onSubmit {
                            viewModel.updateMeetingAppBundleIDs(fromCommaSeparated: viewModel.meetingBundleIDsInput)
                        }
                        Button(L10n.string("common.save", language: language)) {
                            viewModel.updateMeetingAppBundleIDs(fromCommaSeparated: viewModel.meetingBundleIDsInput)
                        }
                    }
                }

                Toggle(
                    L10n.string("context_trigger.ultradian.toggle", language: language),
                    isOn: Binding(
                        get: { viewModel.contextTriggerConfig.ultradianCoachEnabled },
                        set: { viewModel.setUltradianCoachEnabled($0) }
                    )
                )

                if viewModel.contextTriggerConfig.ultradianCoachEnabled {
                    Stepper(
                        String(
                            format: L10n.string("context_trigger.ultradian.threshold_fmt", language: language),
                            viewModel.contextTriggerConfig.continuousWorkThresholdMinutes
                        ),
                        value: Binding(
                            get: { viewModel.contextTriggerConfig.continuousWorkThresholdMinutes },
                            set: { viewModel.setUltradianThresholdMinutes($0) }
                        ),
                        in: ContextTriggerConfigurationRecord.minUltradianThresholdMinutes...ContextTriggerConfigurationRecord.maxUltradianThresholdMinutes,
                        step: 5
                    )

                    Stepper(
                        String(
                            format: L10n.string("context_trigger.ultradian.idle_reset_fmt", language: language),
                            viewModel.contextTriggerConfig.idleResetMinutes
                        ),
                        value: Binding(
                            get: { viewModel.contextTriggerConfig.idleResetMinutes },
                            set: { viewModel.setUltradianIdleResetMinutes($0) }
                        ),
                        in: ContextTriggerConfigurationRecord.minIdleResetMinutes...ContextTriggerConfigurationRecord.maxIdleResetMinutes,
                        step: 1
                    )
                }
            }

            Section(L10n.string("settings.ai_staging.prompts_section", language: language)) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(
                        L10n.string("settings.ai_staging.prompt_name_placeholder", language: language),
                        text: $newPromptName
                    )
                    TextField(
                        L10n.string("settings.ai_staging.prompt_body_placeholder", language: language),
                        text: $newPromptBody
                    )
                    HStack {
                        Button(L10n.string("common.add", language: language)) {
                            let record = AIPromptTemplateRecord(
                                name: newPromptName,
                                userPrompt: newPromptBody
                            )
                            viewModel.upsertAIPrompt(record)
                            newPromptName = ""
                            newPromptBody = ""
                        }
                        .disabled(
                            newPromptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || newPromptBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        Spacer()
                        Button(L10n.string("aistaging.wizard.title", language: language, fallback: "AI Instructions Wizard")) {
                            isShowingInstructionsWizard = true
                        }
                        Button(L10n.string("settings.ai_staging.open_panel", language: language)) {
                            viewModel.callbacks.onShowAIStagingPanel?()
                        }
                    }
                }

                ForEach(viewModel.aiPromptLibrary.allPrompts(), id: \.id) { prompt in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prompt.name).font(.headline)
                            Text(prompt.userPrompt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        if !prompt.isBuiltIn {
                            Button(L10n.string("common.delete", language: language), role: .destructive) {
                                viewModel.deleteAIPrompt(id: prompt.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingInstructionsWizard) {
            AIInstructionsWizardView(
                language: language,
                appGroups: AppGroupStore.defaultGroups,
                onSaveInstructions: { generatedPrompt in
                    let record = AIPromptTemplateRecord(
                        name: L10n.string("aistaging.wizard.title", language: language, fallback: "AI Instructions Wizard"),
                        userPrompt: generatedPrompt
                    )
                    viewModel.upsertAIPrompt(record)
                    isShowingInstructionsWizard = false
                },
                onCancel: {
                    isShowingInstructionsWizard = false
                }
            )
        }
        .sheet(isPresented: $isShowingPromptPreview) {
            if let preview = offlinePromptPreview {
                AIStagingPromptPreviewSheetView(preview: preview, language: language) {
                    isShowingPromptPreview = false
                }
            }
        }
    }
}
