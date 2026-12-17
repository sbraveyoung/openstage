import OpenStageLayout
import OpenStagePersistence
import SwiftUI

public struct BentoBoxSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var newPresetName: String = ""
    @State private var selectedPresetID: UUID?
    @State private var selectedPaneID: UUID?
    @State private var draftPaneID: UUID?
    @State private var paneTitleDraft: String = ""
    @State private var newPinnedBundleDraft: String = ""
    @State private var isShowingPinnedAppPicker: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let presets = viewModel.tabbedPresetStore.allPresets()
        let activePreset = presets.first(where: { $0.id == selectedPresetID }) ?? presets.first
        let resolvedPaneID = activePreset.flatMap { preset in
            (selectedPaneID.flatMap { preset.rootNode.containsPane(id: $0) ? $0 : nil })
                ?? preset.rootNode.allPaneIDs.first
        }

        Form {
            presetsSection(presets: presets, activePreset: activePreset)

            if let preset = activePreset {
                editorSection(preset: preset, resolvedPaneID: resolvedPaneID)
            }

            overviewSection
            tabBarSection
            appearanceSection
            behaviorSection
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .onAppear {
            if selectedPresetID == nil, let first = viewModel.tabbedPresetStore.allPresets().first {
                selectPreset(first)
            } else {
                let desc = activePreset?.rootNode.allPaneDescriptors().first(where: { $0.id == resolvedPaneID })
                syncPaneDraft(to: resolvedPaneID, title: desc?.title)
            }
        }
        .onChange(of: resolvedPaneID) { _, newPaneID in
            let currentPresets = viewModel.tabbedPresetStore.allPresets()
            let currentPreset = currentPresets.first(where: { $0.id == selectedPresetID }) ?? currentPresets.first
            let desc = currentPreset?.rootNode.allPaneDescriptors().first(where: { $0.id == newPaneID })
            syncPaneDraft(to: newPaneID, title: desc?.title)
        }
        .onChange(of: activePreset?.id) { _, newPresetID in
            let currentPresets = viewModel.tabbedPresetStore.allPresets()
            let currentPreset = currentPresets.first(where: { $0.id == newPresetID }) ?? currentPresets.first
            let targetPaneID = (selectedPaneID.flatMap { currentPreset?.rootNode.containsPane(id: $0) == true ? $0 : nil })
                ?? currentPreset?.rootNode.allPaneIDs.first
            let desc = currentPreset?.rootNode.allPaneDescriptors().first(where: { $0.id == targetPaneID })
            syncPaneDraft(to: targetPaneID, title: desc?.title)
        }
    }

    @ViewBuilder
    private func presetsSection(presets: [BentoPreset], activePreset: BentoPreset?) -> some View {
            let hasModifiedBuiltIn = presets.contains {
                $0.isBuiltIn && !TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry($0)
            }
            Section(L10n.string("settings.bento_box.presets_section", language: language)) {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(L10n.string("settings.bento_box.apply_target_mode", language: language)) {
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.presetApplyTargetMode },
                                set: { viewModel.setPresetApplyTargetMode($0) }
                            )
                        ) {
                            Text(L10n.string("settings.bento_box.target_mode.follow_stage", language: language))
                                .tag(PresetApplyTargetMode.followStage)
                            Text(L10n.string("settings.bento_box.target_mode.native", language: language))
                                .tag(PresetApplyTargetMode.native)
                            Text(L10n.string("settings.bento_box.target_mode.bento_box", language: language))
                                .tag(PresetApplyTargetMode.bentoBox)
                            Text(L10n.string("settings.bento_box.target_mode.tabstack", language: language))
                                .tag(PresetApplyTargetMode.tabbedLayout)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(maxWidth: 260, alignment: .trailing)
                    }

                    Text(L10n.string("settings.bento_box.apply_target_mode_hint", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    TextField(
                        L10n.string("settings.bento_box.new_preset_placeholder", language: language),
                        text: $newPresetName
                    )
                    Button(L10n.string("settings.bento_box.create_preset", language: language)) {
                        viewModel.createCustomBentoPreset(name: newPresetName)
                        newPresetName = ""
                    }
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if hasModifiedBuiltIn {
                        Button(L10n.string("settings.bento_box.reset_all_built_ins", language: language)) {
                            viewModel.resetAllBuiltInBentoPresets()
                            if let currentID = selectedPresetID,
                               let refreshed = viewModel.tabbedPresetStore.preset(id: currentID) {
                                selectPreset(refreshed)
                            }
                        }
                        .controlSize(.small)
                    }
                }

                ForEach(presets) { preset in
                    let needsBuiltInReset = preset.isBuiltIn && !TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry(preset)
                    GlassCard(
                        cornerRadius: 10,
                        padding: 12,
                        isSelected: activePreset?.id == preset.id,
                        isInteractive: true
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                BentoLayoutWireframeThumbnail(
                                    rootNode: preset.rootNode,
                                    canvasBounds: preset.canvasBounds,
                                    isSelected: activePreset?.id == preset.id
                                )
                                .frame(width: 56, height: 36)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(L10n.localizedPresetName(id: preset.id, fallbackName: preset.name, language: language))
                                            .font(.headline)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        GlassStatusBadge(
                                            L10n.string(
                                                preset.isBuiltIn ? "settings.bento_box.built_in" : "settings.bento_box.custom",
                                                language: language
                                            ),
                                            tone: preset.isBuiltIn ? .neutral : .info,
                                            compact: true
                                        )
                                    }
                                    Text(geometrySummary(for: preset))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                Spacer(minLength: 4)
                                KeyRecorderView(
                                    combo: Binding(
                                        get: { preset.hotkey },
                                        set: { viewModel.updateBentoPresetHotkey($0, presetID: preset.id) }
                                    ),
                                    language: language,
                                    useGlassBackground: false,
                                    onConflictCheck: { candidate in
                                        viewModel.conflictDescriptionForBentoPreset(candidate, excludingPresetID: preset.id)
                                    },
                                    onRecordingStateChanged: { isRecording in
                                        viewModel.setRecordingShortcut(isRecording)
                                    }
                                )
                                .frame(width: 148, height: 26)
                                Text(
                                    String(
                                        format: L10n.string("settings.bento_box.pane_count", language: language),
                                        preset.rootNode.paneCount
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }

                            LabeledContent(L10n.string("settings.bento_box.preset_preferred_mode", language: language)) {
                                Picker(
                                    "",
                                    selection: Binding<DefaultWindowMode?>(
                                        get: { preset.preferredMode },
                                        set: { newMode in
                                            try? viewModel.setBentoPresetPreferredMode(newMode, presetID: preset.id)
                                        }
                                    )
                                ) {
                                    Text(L10n.string("settings.bento_box.preset_preferred_mode.follow_global", language: language))
                                        .tag(Optional<DefaultWindowMode>.none)
                                    Text(L10n.string("settings.bento_box.target_mode.native", language: language))
                                        .tag(Optional<DefaultWindowMode>.some(.native))
                                    Text(L10n.string("settings.bento_box.target_mode.bento_box", language: language))
                                        .tag(Optional<DefaultWindowMode>.some(.bentoBox))
                                    Text(L10n.string("settings.bento_box.target_mode.tabstack", language: language))
                                        .tag(Optional<DefaultWindowMode>.some(.tabbedLayout))
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .frame(maxWidth: 240, alignment: .trailing)
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Toggle(
                                        L10n.string("settings.bento_box.lock_structure", language: language),
                                        isOn: Binding(
                                            get: { preset.isLockedStructure },
                                            set: { viewModel.setBentoPresetLocked($0, presetID: preset.id) }
                                        )
                                    )
                                    .toggleStyle(.switch)
                                    .controlSize(.small)

                                    Spacer(minLength: 4)

                                    if needsBuiltInReset {
                                        Button(L10n.string("settings.bento_box.reset_built_in", language: language)) {
                                            viewModel.resetBuiltInBentoPreset(id: preset.id)
                                            if activePreset?.id == preset.id,
                                               let refreshed = viewModel.tabbedPresetStore.preset(id: preset.id) {
                                                selectPreset(refreshed)
                                            }
                                        }
                                        .controlSize(.small)
                                    }

                                    Button(L10n.string("settings.bento_box.duplicate_custom", language: language)) {
                                        if let copy = viewModel.duplicateBentoPreset(id: preset.id) {
                                            selectPreset(copy)
                                        }
                                    }
                                    .controlSize(.small)

                                    if !preset.isBuiltIn {
                                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                                            let wasSelected = (selectedPresetID == preset.id || activePreset?.id == preset.id)
                                            viewModel.deleteBentoPreset(id: preset.id)
                                            if wasSelected {
                                                if let nextPreset = viewModel.tabbedPresetStore.allPresets().first {
                                                    selectPreset(nextPreset)
                                                } else {
                                                    selectedPresetID = nil
                                                    selectedPaneID = nil
                                                    syncPaneDraft(to: nil, title: nil)
                                                }
                                            }
                                        }
                                        .controlSize(.small)
                                    }
                                }

                                HStack(spacing: 10) {
                                    Spacer(minLength: 4)

                                    Button(L10n.string("settings.bento_box.assign_active_stage", language: language)) {
                                        viewModel.assignBentoPresetToActiveStage(preset.id)
                                    }
                                    .controlSize(.small)

                                    Menu {
                                        Button(L10n.string("settings.bento_box.apply_as_native", language: language)) {
                                            viewModel.assignBentoPresetToActiveStage(preset.id, targetMode: .native)
                                        }
                                        Button(L10n.string("settings.bento_box.apply_as_tilegrid", language: language)) {
                                            viewModel.assignBentoPresetToActiveStage(preset.id, targetMode: .bentoBox)
                                        }
                                        Button(L10n.string("settings.bento_box.apply_as_tabstack", language: language)) {
                                            viewModel.assignBentoPresetToActiveStage(preset.id, targetMode: .tabbedLayout)
                                        }
                                    } label: {
                                        Text(L10n.string("settings.bento_box.apply_as_menu", language: language))
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                    .onTapGesture {
                        selectPreset(preset)
                    }
                }
            }
    }

    @ViewBuilder
    private func editorSection(preset: BentoPreset, resolvedPaneID: UUID?) -> some View {
                Section(L10n.string("settings.bento_box.editor_section", language: language)) {
                    if preset.isLockedStructure {
                        GlassBanner(
                            tone: .info,
                            message: L10n.string("settings.bento_box.locked_hint", language: language),
                            cornerRadius: 10
                        ) {
                            Button(L10n.string("settings.bento_box.duplicate_custom", language: language)) {
                                if let copy = viewModel.duplicateBentoPreset(id: preset.id) {
                                    selectPreset(copy)
                                }
                            }
                            .controlSize(.small)
                        }
                    }

                    EditableBentoPresetBSPCanvas(
                        preset: preset,
                        selectedPaneID: resolvedPaneID,
                        onUpdateSplitRatio: { splitID, newRatio in
                            viewModel.updateBentoSplitRatio(presetID: preset.id, splitID: splitID, ratio: newRatio)
                        },
                        onSelectPane: { paneID in
                            selectedPresetID = preset.id
                            selectedPaneID = paneID
                            let desc = preset.rootNode.allPaneDescriptors().first(where: { $0.id == paneID })
                            syncPaneDraft(to: paneID, title: desc?.title)
                        },
                        onSplitPane: { paneID, axis in
                            performSplitPane(in: preset, paneID: paneID, axis: axis)
                        },
                        onRemovePane: { paneID in
                            performRemovePane(in: preset, paneID: paneID)
                        }
                    )
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(L10n.string("settings.bento_box.region_placement", language: language, fallback: "Screen Region"))
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button(L10n.string("settings.bento_box.region_full_screen", language: language, fallback: "Full Screen")) {
                                viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: BentoPreset.fullScreenCanvasBounds)
                            }
                            .controlSize(.mini)
                            Button(L10n.string("settings.bento_box.region_center", language: language, fallback: "Center")) {
                                viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: BentoPreset.centeredFocusCanvasBounds)
                            }
                            .controlSize(.mini)
                            Button(L10n.string("settings.bento_box.region_center_wide", language: language, fallback: "Center Wide")) {
                                viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: BentoPreset.centeredWideCanvasBounds)
                            }
                            .controlSize(.mini)
                            Button(L10n.string("settings.bento_box.region_left_two_thirds", language: language, fallback: "Left 2/3")) {
                                viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: BentoPreset.leftTwoThirdsCanvasBounds)
                            }
                            .controlSize(.mini)
                            Button(L10n.string("settings.bento_box.region_right_two_thirds", language: language, fallback: "Right 2/3")) {
                                viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: BentoPreset.rightTwoThirdsCanvasBounds)
                            }
                            .controlSize(.mini)
                        }
                        .disabled(preset.isLockedStructure)

                        HStack(spacing: 12) {
                            Slider(
                                value: Binding(
                                    get: { preset.canvasBounds.x },
                                    set: { newX in
                                        var updated = preset.canvasBounds
                                        updated.x = newX
                                        viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: updated)
                                    }
                                ),
                                in: 0.0...0.75,
                                step: 0.02
                            ) {
                                Text(String(
                                    format: L10n.string("settings.bento_box.region_x_format", language: language, fallback: "X %d%%"),
                                    Int((preset.canvasBounds.x * 100).rounded())
                                ))
                                    .font(.caption.monospacedDigit())
                            }
                            Slider(
                                value: Binding(
                                    get: { preset.canvasBounds.y },
                                    set: { newY in
                                        var updated = preset.canvasBounds
                                        updated.y = newY
                                        viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: updated)
                                    }
                                ),
                                in: 0.0...0.75,
                                step: 0.02
                            ) {
                                Text(String(
                                    format: L10n.string("settings.bento_box.region_y_format", language: language, fallback: "Y %d%%"),
                                    Int((preset.canvasBounds.y * 100).rounded())
                                ))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .disabled(preset.isLockedStructure)

                        HStack(spacing: 12) {
                            Slider(
                                value: Binding(
                                    get: { preset.canvasBounds.width },
                                    set: { newW in
                                        var updated = preset.canvasBounds
                                        updated.width = newW
                                        viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: updated)
                                    }
                                ),
                                in: 0.25...1.0,
                                step: 0.02
                            ) {
                                Text(String(
                                    format: L10n.string("settings.bento_box.region_w_format", language: language, fallback: "W %d%%"),
                                    Int((preset.canvasBounds.width * 100).rounded())
                                ))
                                    .font(.caption.monospacedDigit())
                            }
                            Slider(
                                value: Binding(
                                    get: { preset.canvasBounds.height },
                                    set: { newH in
                                        var updated = preset.canvasBounds
                                        updated.height = newH
                                        viewModel.updateBentoCanvasBounds(presetID: preset.id, canvasBounds: updated)
                                    }
                                ),
                                in: 0.25...1.0,
                                step: 0.02
                            ) {
                                Text(String(
                                    format: L10n.string("settings.bento_box.region_h_format", language: language, fallback: "H %d%%"),
                                    Int((preset.canvasBounds.height * 100).rounded())
                                ))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .disabled(preset.isLockedStructure)
                    }

                    if let paneID = resolvedPaneID,
                       let paneDesc = preset.rootNode.allPaneDescriptors().first(where: { $0.id == paneID }) {
                        HStack(spacing: 8) {
                            Button(L10n.string("settings.bento_box.split_horizontal", language: language)) {
                                performSplitPane(in: preset, paneID: paneID, axis: .horizontal)
                            }
                            .disabled(preset.isLockedStructure)

                            Button(L10n.string("settings.bento_box.split_vertical", language: language)) {
                                performSplitPane(in: preset, paneID: paneID, axis: .vertical)
                            }
                            .disabled(preset.isLockedStructure)

                            Spacer()

                            Button(L10n.string("settings.bento_box.remove_pane", language: language), role: .destructive) {
                                performRemovePane(in: preset, paneID: paneID)
                            }
                            .disabled(preset.isLockedStructure || preset.rootNode.paneCount <= 1)
                        }

                        let splits = Self.splitDescriptors(in: preset.rootNode)
                        ForEach(Array(splits.enumerated()), id: \.element.id) { index, split in
                            Slider(
                                value: Binding(
                                    get: { split.ratio },
                                    set: { newRatio in
                                        viewModel.updateBentoSplitRatio(presetID: preset.id, splitID: split.id, ratio: newRatio)
                                    }
                                ),
                                in: BentoPresetNode.minRatio...BentoPresetNode.maxRatio,
                                step: 0.05
                            ) {
                                Text(
                                    String(
                                        format: L10n.string("settings.bento_box.split_ratio", language: language),
                                        index + 1,
                                        split.axis == .horizontal
                                            ? L10n.string("settings.bento_box.axis_horizontal", language: language)
                                            : L10n.string("settings.bento_box.axis_vertical", language: language),
                                        Int((split.ratio * 100).rounded())
                                    )
                                )
                            }
                            .disabled(preset.isLockedStructure)
                        }

                        Divider()

                        HStack(spacing: 8) {
                            TextField(
                                L10n.string("settings.bento_box.pane_title_placeholder", language: language),
                                text: draftPaneID == paneID
                                    ? $paneTitleDraft
                                    : Binding(
                                        get: { paneDesc.title ?? "" },
                                        set: { newValue in
                                            draftPaneID = paneID
                                            paneTitleDraft = newValue
                                        }
                                    )
                            )
                            Button(L10n.string("common.save", language: language)) {
                                let rawTitle = (draftPaneID == paneID) ? paneTitleDraft : (paneDesc.title ?? "")
                                let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                                viewModel.updateBentoPaneMetadata(
                                    presetID: preset.id,
                                    paneID: paneID,
                                    title: rawTitle,
                                    pinnedBundleIDs: paneDesc.pinnedBundleIDs
                                )
                                syncPaneDraft(to: paneID, title: trimmed.isEmpty ? nil : trimmed)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.string("settings.bento_box.pinned_apps", language: language))
                                .font(.subheadline.weight(.medium))

                            HStack(spacing: 8) {
                                TextField(
                                    L10n.string("settings.apps.bundle_placeholder", language: language),
                                    text: $newPinnedBundleDraft
                                )
                                Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                                    isShowingPinnedAppPicker = true
                                }
                                .controlSize(.small)
                                Button(L10n.string("common.add", language: language)) {
                                    let trimmed = newPinnedBundleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty else { return }
                                    var updatedBundles = paneDesc.pinnedBundleIDs
                                    updatedBundles.append(trimmed)
                                    viewModel.updateBentoPaneMetadata(
                                        presetID: preset.id,
                                        paneID: paneID,
                                        title: paneDesc.title,
                                        pinnedBundleIDs: updatedBundles
                                    )
                                    newPinnedBundleDraft = ""
                                }
                                .disabled(newPinnedBundleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            .sheet(isPresented: $isShowingPinnedAppPicker) {
                                InstalledApplicationPickerSheet(
                                    title: L10n.string("common.choose_app", language: language, fallback: "Choose Application"),
                                    language: language,
                                    excludedBundleIDs: Set(paneDesc.pinnedBundleIDs),
                                    onSelect: { app in
                                        var updatedBundles = paneDesc.pinnedBundleIDs
                                        updatedBundles.append(app.bundleIdentifier)
                                        viewModel.updateBentoPaneMetadata(
                                            presetID: preset.id,
                                            paneID: paneID,
                                            title: paneDesc.title,
                                            pinnedBundleIDs: updatedBundles
                                        )
                                        isShowingPinnedAppPicker = false
                                    },
                                    onCancel: { isShowingPinnedAppPicker = false }
                                )
                            }

                            if paneDesc.pinnedBundleIDs.isEmpty {
                                Text(L10n.string("settings.bento_box.pinned_apps_empty", language: language))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(paneDesc.pinnedBundleIDs, id: \.self) { bundleID in
                                    HStack {
                                        Text(bundleID)
                                            .font(.caption.monospaced())
                                        Spacer()
                                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                                            let filtered = paneDesc.pinnedBundleIDs.filter { $0 != bundleID }
                                            viewModel.updateBentoPaneMetadata(
                                                presetID: preset.id,
                                                paneID: paneID,
                                                title: paneDesc.title,
                                                pinnedBundleIDs: filtered
                                            )
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                }
    }

    @ViewBuilder
    private var overviewSection: some View {
            Section(L10n.string("settings.bento_box.overview_section", language: language)) {
                Toggle(
                    L10n.string("settings.bento_box.overview_auto_show", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.tabStackOverviewAutoShowOnMissionControl },
                        set: { viewModel.setTabStackOverviewAutoShowOnMissionControl($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.bento_box.overview_prefer_thumbnails", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.tabStackOverviewPreferThumbnails },
                        set: { viewModel.setTabStackOverviewPreferThumbnails($0) }
                    )
                )

                LabeledContent(L10n.string("settings.bento_box.overview_hotkey", language: language)) {
                    KeyRecorderView(
                        combo: Binding(
                            get: { viewModel.preferencesStore.tabStackOverviewHotkey },
                            set: { viewModel.updateTabStackOverviewHotkey($0) }
                        ),
                        language: language,
                        useGlassBackground: false,
                        onConflictCheck: { candidate in
                            viewModel.conflictDescriptionForTabStackOverview(candidate)
                        },
                        onRecordingStateChanged: { isRecording in
                            viewModel.setRecordingShortcut(isRecording)
                        }
                    )
                    .frame(width: 170, height: 26)
                }

                Button(L10n.string("settings.bento_box.overview_open", language: language)) {
                    viewModel.openTabStackOverview()
                }
                .controlSize(.small)
            }
    }

    @ViewBuilder
    private var tabBarSection: some View {
            Section(L10n.string("settings.bento_box.tab_bar_section", language: language)) {
                Stepper(
                    "\(L10n.string("settings.bento_box.tab_bar_height", language: language)): \(Int(viewModel.preferencesStore.bentoTabBarHeight)) pt",
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoTabBarHeight },
                        set: {
                            viewModel.preferencesStore.bentoTabBarHeight = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 20...48,
                    step: 2
                )

                Toggle(
                    L10n.string("settings.bento_box.reserve_tab_bar", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoReserveTabBarSpace },
                        set: {
                            viewModel.preferencesStore.bentoReserveTabBarSpace = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                LabeledContent(L10n.string("settings.bento_box.tab_bar_placement", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoTabBarPlacement },
                            set: {
                                viewModel.preferencesStore.bentoTabBarPlacement = $0
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(PresetTabBarPlacement.allCases, id: \.self) { side in
                            Text(localizedPlacementTitle(side)).tag(side)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                Text(L10n.string("settings.bento_box.tab_bar_placement.help", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(
                    L10n.string("settings.bento_box.single_pane_vertical_tabs", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoSinglePaneVerticalTabs },
                        set: {
                            viewModel.preferencesStore.bentoSinglePaneVerticalTabs = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                if viewModel.preferencesStore.bentoTabBarPlacement == .left
                    || viewModel.preferencesStore.bentoTabBarPlacement == .right
                    || viewModel.preferencesStore.bentoSinglePaneVerticalTabs {
                    LabeledContent(L10n.string("settings.bento_box.tab_bar_display_mode", language: language)) {
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.preferencesStore.bentoTabBarDisplayMode },
                                set: {
                                    viewModel.preferencesStore.bentoTabBarDisplayMode = $0
                                    viewModel.notifyTilingSettingsChanged()
                                }
                            )
                        ) {
                            ForEach(BentoTabBarDisplayMode.allCases, id: \.self) { mode in
                                Text(localizedDisplayModeTitle(mode)).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }

                    if viewModel.preferencesStore.bentoTabBarDisplayMode == .iconsOnly {
                        Slider(
                            value: Binding(
                                get: { viewModel.preferencesStore.bentoIconRailWidth },
                                set: {
                                    viewModel.preferencesStore.bentoIconRailWidth = $0
                                    viewModel.notifyTilingSettingsChanged()
                                }
                            ),
                            in: 32...48,
                            step: 2
                        ) {
                            Text("\(L10n.string("settings.bento_box.icon_rail_width", language: language)): \(Int(viewModel.preferencesStore.bentoIconRailWidth)) pt")
                        }
                    } else {
                        Slider(
                            value: Binding(
                                get: { viewModel.preferencesStore.bentoTabBarWidth },
                                set: {
                                    viewModel.preferencesStore.bentoTabBarWidth = $0
                                    viewModel.notifyTilingSettingsChanged()
                                }
                            ),
                            in: 140...320,
                            step: 10
                        ) {
                            Text("\(L10n.string("settings.bento_box.vertical_bar_width", language: language)): \(Int(viewModel.preferencesStore.bentoTabBarWidth)) pt")
                        }
                    }
                }

                Toggle(
                    L10n.string("settings.bento_box.auto_hide_tab_bar", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoAutoHideTabBar },
                        set: {
                            viewModel.preferencesStore.bentoAutoHideTabBar = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Toggle(
                    L10n.string("settings.bento_box.hide_single_window_tab_bar", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoHideSingleWindowTabBar },
                        set: {
                            viewModel.preferencesStore.bentoHideSingleWindowTabBar = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )
            }
    }

    @ViewBuilder
    private var appearanceSection: some View {
            Section(L10n.string("settings.bento_box.appearance_section", language: language)) {
                LabeledContent(L10n.string("settings.bento_box.appearance_style", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoAppearanceStyle },
                            set: { viewModel.applyBentoAppearanceStyle($0) }
                        )
                    ) {
                        ForEach(BentoAppearanceStyle.allCases, id: \.self) { style in
                            Text(localizedAppearanceStyleTitle(style)).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoPanePadding },
                        set: {
                            viewModel.preferencesStore.bentoPanePadding = $0
                            viewModel.preferencesStore.bentoAppearanceStyle = .custom
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0...24,
                    step: 1
                ) {
                    Text("\(L10n.string("settings.bento_box.pane_padding", language: language)): \(Int(viewModel.preferencesStore.bentoPanePadding)) pt")
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoTabBarPadding },
                        set: {
                            viewModel.preferencesStore.bentoTabBarPadding = $0
                            viewModel.preferencesStore.bentoAppearanceStyle = .custom
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0...24,
                    step: 1
                ) {
                    Text("\(L10n.string("settings.bento_box.tab_bar_padding", language: language)): \(Int(viewModel.preferencesStore.bentoTabBarPadding)) pt")
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoPaneOpacity },
                        set: {
                            viewModel.preferencesStore.bentoPaneOpacity = $0
                            viewModel.preferencesStore.bentoAppearanceStyle = .custom
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.2...1.0,
                    step: 0.05
                ) {
                    Text("\(L10n.string("settings.bento_box.pane_opacity", language: language)): \(Int((viewModel.preferencesStore.bentoPaneOpacity * 100).rounded()))%")
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoTabBarOpacity },
                        set: {
                            viewModel.preferencesStore.bentoTabBarOpacity = $0
                            viewModel.preferencesStore.bentoAppearanceStyle = .custom
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.2...1.0,
                    step: 0.05
                ) {
                    Text("\(L10n.string("settings.bento_box.tab_bar_opacity", language: language)): \(Int((viewModel.preferencesStore.bentoTabBarOpacity * 100).rounded()))%")
                }

                LabeledContent(L10n.string("settings.bento_box.tab_width_style", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoTabWidthStyle },
                            set: {
                                viewModel.preferencesStore.bentoTabWidthStyle = $0
                                viewModel.preferencesStore.bentoAppearanceStyle = .custom
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(BentoTabWidthStyle.allCases, id: \.self) { widthStyle in
                            Text(localizedTabWidthTitle(widthStyle)).tag(widthStyle)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                LabeledContent(L10n.string("settings.bento_box.tab_tint_mode", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoTabTintMode },
                            set: {
                                viewModel.preferencesStore.bentoTabTintMode = $0
                                viewModel.preferencesStore.bentoAppearanceStyle = .custom
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(BentoTabTintMode.allCases, id: \.self) { tint in
                            Text(localizedTabTintTitle(tint)).tag(tint)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                LabeledContent(L10n.string("settings.bento_box.active_tab_text_color", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoActiveTabTextColor },
                            set: {
                                viewModel.preferencesStore.bentoActiveTabTextColor = $0
                                viewModel.preferencesStore.bentoAppearanceStyle = .custom
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(BentoTabTextColorOption.allCases, id: \.self) { option in
                            Text(localizedTextColorTitle(option)).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 160)
                }

                LabeledContent(L10n.string("settings.bento_box.inactive_tab_text_color", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.bentoInactiveTabTextColor },
                            set: {
                                viewModel.preferencesStore.bentoInactiveTabTextColor = $0
                                viewModel.preferencesStore.bentoAppearanceStyle = .custom
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(BentoTabTextColorOption.allCases, id: \.self) { option in
                            Text(localizedTextColorTitle(option)).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 160)
                }

                Button(L10n.string("settings.bento_box.reset_appearance_defaults", language: language)) {
                    viewModel.resetBentoAppearanceToDefaults()
                }
            }
    }

    @ViewBuilder
    private var behaviorSection: some View {
            Section(L10n.string("settings.bento_box.behavior_section", language: language)) {
                LabeledContent(L10n.string("settings.bento_box.new_window_placement", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.tabStackNewWindowPlacement },
                            set: {
                                viewModel.preferencesStore.tabStackNewWindowPlacement = $0
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(TabStackNewWindowPlacement.allCases, id: \.self) { rule in
                            Text(localizedNewWindowPlacementTitle(rule)).tag(rule)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                if viewModel.preferencesStore.tabStackNewWindowPlacement == .adjacentPane {
                    LabeledContent(L10n.string("settings.bento_box.adjacent_direction", language: language)) {
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.preferencesStore.tabStackAdjacentDirection },
                                set: {
                                    viewModel.preferencesStore.tabStackAdjacentDirection = $0
                                    viewModel.notifyTilingSettingsChanged()
                                }
                            )
                        ) {
                            ForEach(TabStackAdjacentDirection.allCases, id: \.self) { dir in
                                Text(localizedAdjacentDirectionTitle(dir)).tag(dir)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 240)
                    }
                }

                Toggle(
                    L10n.string("settings.bento_box.keep_empty_pane", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoKeepEmptyPaneOnLastClose },
                        set: {
                            viewModel.preferencesStore.bentoKeepEmptyPaneOnLastClose = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Toggle(
                    L10n.string("settings.bento_box.show_empty_pane_close", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoShowEmptyPaneCloseButton },
                        set: {
                            viewModel.preferencesStore.bentoShowEmptyPaneCloseButton = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Toggle(
                    L10n.string("settings.bento_box.enable_swap_drop_zone", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.bentoSwapDropZoneEnabled },
                        set: {
                            viewModel.preferencesStore.bentoSwapDropZoneEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.bentoSplitDropZoneFraction },
                        set: {
                            viewModel.preferencesStore.bentoSplitDropZoneFraction = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.0...0.40,
                    step: 0.02
                ) {
                    Text("\(L10n.string("settings.bento_box.split_drop_zone_size", language: language)): \(Int((viewModel.preferencesStore.bentoSplitDropZoneFraction * 100).rounded()))%")
                }
            }
    }

    private func resolveEditableTarget(for preset: BentoPreset, paneID: UUID) -> (presetID: UUID, paneID: UUID) {
        guard preset.isBuiltIn else {
            return (preset.id, paneID)
        }
        let originalPaneIDs = preset.rootNode.allPaneIDs
        let paneIndex = originalPaneIDs.firstIndex(of: paneID) ?? 0
        guard let copy = viewModel.duplicateBentoPreset(id: preset.id) else {
            return (preset.id, paneID)
        }
        selectedPresetID = copy.id
        let clonedIDs = copy.rootNode.allPaneIDs
        let mappedPaneID = clonedIDs.indices.contains(paneIndex) ? clonedIDs[paneIndex] : (clonedIDs.first ?? paneID)
        return (copy.id, mappedPaneID)
    }

    private func performSplitPane(in preset: BentoPreset, paneID: UUID, axis: BentoSplitAxisRecord) {
        let target = resolveEditableTarget(for: preset, paneID: paneID)
        if let createdID = viewModel.splitBentoPane(presetID: target.presetID, paneID: target.paneID, axis: axis) {
            selectedPresetID = target.presetID
            selectedPaneID = createdID
            let desc = viewModel.tabbedPresetStore.preset(id: target.presetID)?
                .rootNode.allPaneDescriptors().first(where: { $0.id == createdID })
            syncPaneDraft(to: createdID, title: desc?.title)
        }
    }

    private func performRemovePane(in preset: BentoPreset, paneID: UUID) {
        let target = resolveEditableTarget(for: preset, paneID: paneID)
        viewModel.removeBentoPane(presetID: target.presetID, paneID: target.paneID)
        selectedPresetID = target.presetID
        let remainingFirst = viewModel.tabbedPresetStore.preset(id: target.presetID)?
            .rootNode.allPaneDescriptors().first
        selectedPaneID = remainingFirst?.id
        syncPaneDraft(to: remainingFirst?.id, title: remainingFirst?.title)
    }

    private func geometrySummary(for preset: BentoPreset) -> String {
        let bounds = BentoPreset.clampCanvasBounds(preset.canvasBounds)
        let isFullScreen = abs(bounds.x) < 0.005
            && abs(bounds.y) < 0.005
            && abs(bounds.width - 1.0) < 0.005
            && abs(bounds.height - 1.0) < 0.005
        let wPct = Int((bounds.width * 100).rounded())
        let hPct = Int((bounds.height * 100).rounded())

        let treeSummary: String
        switch preset.rootNode {
        case .pane:
            if isFullScreen {
                return L10n.string("settings.bento_box.summary.single_full", language: language)
            }
            return String(
                format: L10n.string("settings.bento_box.summary.single_region", language: language),
                wPct,
                hPct
            )
        case let .split(_, .horizontal, ratio, .pane, .pane):
            let leftPct = Int((ratio * 100).rounded())
            treeSummary = String(
                format: L10n.string("settings.bento_box.summary.horizontal_two", language: language),
                leftPct,
                max(0, 100 - leftPct)
            )
        case let .split(_, .vertical, ratio, .pane, .pane):
            let topPct = Int((ratio * 100).rounded())
            treeSummary = String(
                format: L10n.string("settings.bento_box.summary.vertical_two", language: language),
                topPct,
                max(0, 100 - topPct)
            )
        case let .split(_, .horizontal, r1, .pane, .split(_, .horizontal, r2, .pane, .pane)):
            let c1 = Int((r1 * 100).rounded())
            let c2 = Int(((1.0 - r1) * r2 * 100).rounded())
            let c3 = max(0, 100 - c1 - c2)
            treeSummary = String(
                format: L10n.string("settings.bento_box.summary.three_columns", language: language),
                c1,
                c2,
                c3
            )
        case let .split(_, .horizontal, r1, .pane, .split(_, .vertical, r2, .pane, .pane)):
            let leftPct = Int((r1 * 100).rounded())
            let topPct = Int((r2 * 100).rounded())
            treeSummary = String(
                format: L10n.string("settings.bento_box.summary.trio_left_main", language: language),
                leftPct,
                topPct,
                max(0, 100 - topPct)
            )
        case .split(_, .horizontal, _, .split(_, .vertical, _, .pane, .pane), .split(_, .vertical, _, .pane, .pane)):
            treeSummary = L10n.string("settings.bento_box.summary.quad_grid", language: language)
        default:
            treeSummary = String(
                format: L10n.string("settings.bento_box.summary.custom_panes", language: language),
                preset.rootNode.paneCount
            )
        }

        if isFullScreen {
            return treeSummary
        }
        return String(
            format: L10n.string("settings.bento_box.summary.region_prefix", language: language),
            wPct,
            hPct,
            treeSummary
        )
    }

    private func selectPreset(_ preset: BentoPreset) {
        selectedPresetID = preset.id
        let firstPane = preset.rootNode.allPaneDescriptors().first
        selectedPaneID = firstPane?.id
        syncPaneDraft(to: firstPane?.id, title: firstPane?.title)
    }

    private func syncPaneDraft(to paneID: UUID?, title: String?) {
        draftPaneID = paneID
        paneTitleDraft = title ?? ""
    }

    private func localizedPlacementTitle(_ side: PresetTabBarPlacement) -> String {
        switch side {
        case .top: return L10n.string("settings.bento_box.placement.top", language: language)
        case .bottom: return L10n.string("settings.bento_box.placement.bottom", language: language)
        case .left: return L10n.string("settings.bento_box.placement.left", language: language)
        case .right: return L10n.string("settings.bento_box.placement.right", language: language)
        }
    }

    private func localizedDisplayModeTitle(_ mode: BentoTabBarDisplayMode) -> String {
        switch mode {
        case .iconAndTitle: return L10n.string("settings.bento_box.display_mode.icon_and_title", language: language)
        case .iconsOnly: return L10n.string("settings.bento_box.display_mode.icons_only", language: language)
        }
    }

    private func localizedAppearanceStyleTitle(_ style: BentoAppearanceStyle) -> String {
        switch style {
        case .compact: return L10n.string("settings.bento_box.style.compact", language: language)
        case .comfortable: return L10n.string("settings.bento_box.style.comfortable", language: language)
        case .custom: return L10n.string("settings.bento_box.style.custom", language: language)
        }
    }

    private func localizedTabWidthTitle(_ style: BentoTabWidthStyle) -> String {
        switch style {
        case .narrow: return L10n.string("settings.bento_box.tab_width.narrow", language: language)
        case .wide: return L10n.string("settings.bento_box.tab_width.wide", language: language)
        }
    }

    private func localizedTabTintTitle(_ tint: BentoTabTintMode) -> String {
        switch tint {
        case .neutral: return L10n.string("settings.bento_box.tab_tint.neutral", language: language)
        case .accent: return L10n.string("settings.bento_box.tab_tint.accent", language: language)
        }
    }

    private func localizedTextColorTitle(_ option: BentoTabTextColorOption) -> String {
        switch option {
        case .primary: return L10n.string("settings.bento_box.text_color.primary", language: language)
        case .secondary: return L10n.string("settings.bento_box.text_color.secondary", language: language)
        case .white: return L10n.string("settings.bento_box.text_color.white", language: language)
        case .black: return L10n.string("settings.bento_box.text_color.black", language: language)
        case .accent: return L10n.string("settings.bento_box.text_color.accent", language: language)
        }
    }

    private func localizedNewWindowPlacementTitle(_ rule: TabStackNewWindowPlacement) -> String {
        switch rule {
        case .keepFloating: return L10n.string("settings.bento_box.placement_rule.keep_floating", language: language)
        case .automatic: return L10n.string("settings.bento_box.placement_rule.automatic", language: language)
        case .activePane: return L10n.string("settings.bento_box.placement_rule.active_pane", language: language)
        case .adjacentPane: return L10n.string("settings.bento_box.placement_rule.adjacent_pane", language: language)
        case .ownPane: return L10n.string("settings.bento_box.placement_rule.own_pane", language: language)
        }
    }

    private func localizedAdjacentDirectionTitle(_ dir: TabStackAdjacentDirection) -> String {
        switch dir {
        case .left: return L10n.string("settings.bento_box.direction.left", language: language)
        case .right: return L10n.string("settings.bento_box.direction.right", language: language)
        case .above: return L10n.string("settings.bento_box.direction.above", language: language)
        case .below: return L10n.string("settings.bento_box.direction.below", language: language)
        }
    }

    private struct SplitDescriptor: Identifiable {
        let id: UUID
        let axis: BentoSplitAxisRecord
        let ratio: Double
    }

    private static func splitDescriptors(in node: BentoPresetNode) -> [SplitDescriptor] {
        switch node {
        case .pane:
            return []
        case let .split(id, axis, ratio, first, second):
            return [SplitDescriptor(id: id, axis: axis, ratio: ratio)]
                + splitDescriptors(in: first)
                + splitDescriptors(in: second)
        }
    }
}

private struct BentoLayoutWireframeThumbnail: View {
    @Environment(\.colorScheme) private var colorScheme
    let rootNode: BentoPresetNode
    let canvasBounds: PersistedRect
    let isSelected: Bool

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        GeometryReader { proxy in
            let paneRects = BentoLayoutWireframeGeometry.paneRects(
                rootNode: rootNode,
                canvasBounds: canvasBounds,
                in: proxy.size
            )
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                            .strokeBorder(isSelected ? accent : Color.primary.opacity(0.18), lineWidth: isSelected ? 1.2 : 0.75)
                    )
                ForEach(paneRects, id: \.id) { pane in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(isSelected ? accent.opacity(0.26) : Color.primary.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .strokeBorder(isSelected ? accent.opacity(0.7) : Color.primary.opacity(0.28), lineWidth: 0.6)
                        )
                        .frame(width: max(3, pane.rect.width - 2), height: max(3, pane.rect.height - 2))
                        .offset(x: pane.rect.minX + 1, y: pane.rect.minY + 1)
                }
            }
        }
    }
}

private struct BentoTreePreviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    let rootNode: BentoPresetNode
    let selectedPaneID: UUID?
    let untitledLabel: String
    let pinnedCountFormat: String
    let onSelectPane: (UUID) -> Void

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        GeometryReader { proxy in
            renderNode(rootNode, in: CGRect(origin: .zero, size: proxy.size), accent: accent)
        }
    }

    private func renderNode(_ node: BentoPresetNode, in rect: CGRect, accent: Color) -> AnyView {
        switch node {
        case let .pane(id, title, pinnedBundleIDs, _):
            let isSelected = id == selectedPaneID
            let displayTitle = (title?.isEmpty == false ? title! : untitledLabel)
            return AnyView(
                Button {
                    onSelectPane(id)
                } label: {
                    VStack(spacing: 4) {
                        Text(displayTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        if !pinnedBundleIDs.isEmpty {
                            Text(String(format: pinnedCountFormat, pinnedBundleIDs.count))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .fill(isSelected ? accent.opacity(0.22) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .strokeBorder(isSelected ? accent : Color.primary.opacity(0.18), lineWidth: isSelected ? ObsidianTheme.activeBorderWidth : 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(displayTitle)
                .frame(width: max(12, rect.width - 6), height: max(12, rect.height - 6))
                .position(x: rect.midX, y: rect.midY)
            )

        case let .split(_, axis, ratio, first, second):
            let clamped = CGFloat(BentoPresetNode.clampRatio(ratio))
            let firstRect: CGRect
            let secondRect: CGRect
            switch axis {
            case .horizontal:
                let w1 = rect.width * clamped
                firstRect = CGRect(x: rect.minX, y: rect.minY, width: w1, height: rect.height)
                secondRect = CGRect(x: rect.minX + w1, y: rect.minY, width: rect.width - w1, height: rect.height)
            case .vertical:
                let h1 = rect.height * clamped
                firstRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h1)
                secondRect = CGRect(x: rect.minX, y: rect.minY + h1, width: rect.width, height: rect.height - h1)
            }
            return AnyView(
                ZStack {
                    renderNode(first, in: firstRect, accent: accent)
                    renderNode(second, in: secondRect, accent: accent)
                }
            )
        }
    }
}

public struct TilingSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        Form {
            Section(L10n.string("settings.tiling.bsp_section", language: language)) {
                Toggle(
                    L10n.string("settings.tiling.auto_bsp", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.tilingAutoBSPEnabled },
                        set: {
                            viewModel.preferencesStore.tilingAutoBSPEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.tiling.prefer_focused", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.tilingPreferFocusedLeaf },
                        set: {
                            viewModel.preferencesStore.tilingPreferFocusedLeaf = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.tiling.drag_to_snap", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.dragToSnapEnabled },
                        set: {
                            viewModel.preferencesStore.dragToSnapEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )
                Toggle(
                    L10n.string("settings.tiling.drag_to_tile", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.dragToTileEnabled },
                        set: {
                            viewModel.preferencesStore.dragToTileEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Toggle(
                    L10n.string("settings.tiling.ghost_frame_preview", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.ghostFramePreviewEnabled },
                        set: {
                            viewModel.preferencesStore.ghostFramePreviewEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.tilingResizeDelta },
                        set: {
                            viewModel.preferencesStore.tilingResizeDelta = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.02...0.20,
                    step: 0.01
                ) {
                    Text("\(L10n.string("settings.tiling.resize_delta", language: language)): \(Int(viewModel.preferencesStore.tilingResizeDelta * 100))%")
                }

                Stepper(
                    "\(L10n.string("settings.tiling.min_leaf_size", language: language)): \(Int(viewModel.preferencesStore.tilingMinLeafSize)) pt",
                    value: Binding(
                        get: { viewModel.preferencesStore.tilingMinLeafSize },
                        set: {
                            viewModel.preferencesStore.tilingMinLeafSize = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 60...400,
                    step: 20
                )

                Stepper(
                    "\(L10n.string("settings.tiling.divider_thickness", language: language)): \(Int(viewModel.preferencesStore.tilingDividerThickness)) pt",
                    value: Binding(
                        get: { viewModel.preferencesStore.tilingDividerThickness },
                        set: {
                            viewModel.preferencesStore.tilingDividerThickness = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 4...24,
                    step: 2
                )

                Stepper(
                    "\(L10n.string("settings.tiling.snap_gap", language: language)): \(Int(viewModel.preferencesStore.snapGap)) pt",
                    value: Binding(
                        get: { viewModel.preferencesStore.snapGap },
                        set: {
                            viewModel.preferencesStore.snapGap = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0...32,
                    step: 2
                )
            }

            Section(L10n.string("settings.tiling.spring_section", language: language)) {
                Toggle(
                    L10n.string("settings.tiling.spring_enabled", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.springAnimationEnabled },
                        set: {
                            viewModel.preferencesStore.springAnimationEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.springStiffness },
                        set: {
                            viewModel.preferencesStore.springStiffness = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 120...600,
                    step: 10
                ) {
                    Text("\(L10n.string("settings.tiling.spring_stiffness", language: language)): \(Int(viewModel.preferencesStore.springStiffness))")
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.springDampingRatio },
                        set: {
                            viewModel.preferencesStore.springDampingRatio = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.4...1.4,
                    step: 0.04
                ) {
                    Text(String(format: "%@: %.2f", L10n.string("settings.tiling.spring_damping", language: language), viewModel.preferencesStore.springDampingRatio))
                }

                Slider(
                    value: Binding(
                        get: { viewModel.preferencesStore.springConvergenceThreshold },
                        set: {
                            viewModel.preferencesStore.springConvergenceThreshold = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    ),
                    in: 0.25...3.0,
                    step: 0.25
                ) {
                    Text(String(format: "%@: %.2f", L10n.string("settings.tiling.spring_threshold", language: language), viewModel.preferencesStore.springConvergenceThreshold))
                }
            }

            Section(L10n.string("settings.tiling.nativestack_section", language: language)) {
                Toggle(
                    L10n.string("settings.tiling.nativestack_enabled", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.nativeStackEnabled },
                        set: {
                            viewModel.preferencesStore.nativeStackEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                LabeledContent(L10n.string("settings.tiling.nativestack_modifier", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.nativeStackModifier },
                            set: {
                                viewModel.preferencesStore.nativeStackModifier = $0
                                viewModel.notifyTilingSettingsChanged()
                            }
                        )
                    ) {
                        ForEach(NativeStackModifierKey.allCases, id: \.self) { key in
                            Text(localizedModifierTitle(key)).tag(key)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                Toggle(
                    L10n.string("settings.tiling.nativestack_hover_enabled", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.nativeStackHoverEnabled },
                        set: {
                            viewModel.preferencesStore.nativeStackHoverEnabled = $0
                            viewModel.notifyTilingSettingsChanged()
                        }
                    )
                )

                if viewModel.preferencesStore.nativeStackHoverEnabled {
                    Slider(
                        value: Binding(
                            get: { viewModel.preferencesStore.nativeStackHoverDelay },
                            set: {
                                viewModel.preferencesStore.nativeStackHoverDelay = $0
                                viewModel.notifyTilingSettingsChanged()
                            }
                        ),
                        in: 0.3...3.0,
                        step: 0.1
                    ) {
                        Text(String(format: "%@: %.1fs", L10n.string("settings.tiling.nativestack_hover_delay", language: language), viewModel.preferencesStore.nativeStackHoverDelay))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
    }

    private func localizedModifierTitle(_ key: NativeStackModifierKey) -> String {
        switch key {
        case .option: return L10n.string("settings.tiling.modifier.option", language: language)
        case .command: return L10n.string("settings.tiling.modifier.command", language: language)
        case .control: return L10n.string("settings.tiling.modifier.control", language: language)
        case .shift: return L10n.string("settings.tiling.modifier.shift", language: language)
        case .none: return L10n.string("settings.tiling.modifier.none", language: language)
        }
    }
}
