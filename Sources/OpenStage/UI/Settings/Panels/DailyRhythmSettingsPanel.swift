import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import UniformTypeIdentifiers

private enum DailyRhythmSettingsTab: String, CaseIterable, Identifiable {
    case schedule
    case sleepAndWellness
    case remoteAndTrends

    var id: String { rawValue }
}

public struct DailyRhythmSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel

    @State private var activeTab: DailyRhythmSettingsTab = .schedule
    @State private var selectedBlockID: UUID?
    @State private var validationBanner: String?
    @State private var statusBanner: String?
    @State private var testShortcutName: String = ""
    @State private var showAppPicker: Bool = false
    @State private var showServiceForm: Bool = false
    @State private var newServiceLabel: String = ""
    @State private var newServiceDisplayName: String = ""
    @State private var newSnackName: String = ""
    @State private var newSnackReps: Int = 15
    @State private var newSnackUnit: String = "reps"
    @State private var deepWorkMinutes: Int = 45
    @State private var deepWorkLabel: String = ""
    @State private var isTestingDim: Bool = false
    @State private var isTestingShortcut: Bool = false
    @State private var revealRemotePIN: Bool = false
    @State private var selectedIntentionStageID: UUID?
    @State private var principleDraft1: String = ""
    @State private var principleDraft2: String = ""
    @State private var principleDraft3: String = ""
    @State private var softBudgetEnabledDraft: Bool = false
    @State private var softBudgetMinutesDraft: Int = 60
    @State private var showOnEntryDraft: Bool = true
    @State private var dismissedFocusLoadWarning: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    private var manager: DailyRhythmManager? {
        viewModel.dailyRhythmManager
    }

    public var body: some View {
        if let manager {
            let _ = manager.revision
            VStack(alignment: .leading, spacing: 0) {
                stickyHeader(manager: manager)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                Divider().opacity(0.45)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if let validationBanner {
                            GlassBanner(tone: .error, iconName: "exclamationmark.triangle.fill", message: validationBanner)
                        }
                        if let statusBanner {
                            GlassBanner(tone: .success, iconName: "checkmark.circle.fill", message: statusBanner)
                        }
                        if let warning = manager.lastLoadWarning {
                            GlassBanner(tone: .warning, iconName: "exclamationmark.circle.fill", message: warning)
                        }
                        if !dismissedFocusLoadWarning,
                           let focusWarning = viewModel.focusTracker?.lastLoadWarning {
                            HStack(spacing: 8) {
                                GlassBanner(
                                    tone: .warning,
                                    iconName: "exclamationmark.circle.fill",
                                    message: focusWarning
                                )
                                Button(L10n.string("common.close", language: language)) {
                                    dismissedFocusLoadWarning = true
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                                .frame(minHeight: 44)
                                .accessibilityLabel(L10n.string("common.close", language: language))
                            }
                        }
                        switch activeTab {
                        case .schedule:
                            scheduleTabContent(manager: manager)
                        case .sleepAndWellness:
                            sleepAndWellnessTabContent(manager: manager)
                        case .remoteAndTrends:
                            remoteAndTrendsTabContent(manager: manager)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .onAppear {
                InstalledApplicationCatalog.shared.loadIfNeeded()
                deepWorkMinutes = manager.configuration.deepWorkDefaults.defaultDurationMinutes
                if selectedBlockID == nil {
                    selectedBlockID = manager.configuration.blocks.first?.id
                }
                if selectedIntentionStageID == nil {
                    let initialStageID = viewModel.stageManager.activeStageID?.rawValue
                        ?? viewModel.stageManager.stages.first?.id.rawValue
                    selectedIntentionStageID = initialStageID
                    loadIntentionDrafts(for: initialStageID)
                }
            }
            .sheet(isPresented: $showAppPicker) {
                RemoteTargetPickerSheet(
                    language: language,
                    existingBundleIDs: Set(manager.configuration.remoteTargets.map { $0.identifier.lowercased() }),
                    onPick: { entry in
                        let target = RemoteEntrypointTargetRecord(
                            kind: .interactiveApp,
                            identifier: entry.bundleIdentifier,
                            displayName: entry.displayName,
                            autoRestoreOnEnd: true
                        )
                        applyOutcome(try? manager.setRemoteTarget(target, add: true))
                        showAppPicker = false
                    },
                    onCancel: {
                        showAppPicker = false
                    }
                )
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "moon.stars")
                    .font(.largeTitle)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                Text(L10n.string("daily_rhythm.unavailable", language: language))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Sticky Top Header (Master, Dry-Run & 3-Tab Segmented Switch)

    private func stickyHeader(manager: DailyRhythmManager) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("daily_rhythm.master.title", language: language))
                        .font(.headline)
                    Text("\(L10n.string("daily_rhythm.status.phase_label", language: language)): \(phaseTitle(manager.currentPhase))")
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
                Spacer()
                if manager.isDryRunActive {
                    GlassStatusBadge(
                        String(format: L10n.string("daily_rhythm.dry_run.badge_fmt", language: language), manager.dryRunElapsedDays),
                        tone: .warning
                    )
                    Button(L10n.string("daily_rhythm.dry_run.approve_formal", language: language)) {
                        try? manager.approveFormalMode()
                        statusBanner = L10n.string("daily_rhythm.dry_run.formal_enabled", language: language)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ObsidianTheme.primaryAccent(for: colorScheme))
                    .controlSize(.small)
                } else {
                    Button(L10n.string("daily_rhythm.dry_run.switch_back", language: language)) {
                        let outcome = try? manager.setDryRunMode(true)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately {
                            statusBanner = L10n.string("daily_rhythm.dry_run.enabled_msg", language: language)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Toggle(
                    "",
                    isOn: Binding(
                        get: { manager.configuration.masterEnabled },
                        set: { newValue in
                            applyOutcome(try? manager.requestSetMasterEnabled(newValue))
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
            }

            if manager.isDryRunActive {
                Text(L10n.string("daily_rhythm.dry_run.banner_hint", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
            }

            Picker("", selection: $activeTab) {
                Text(L10n.string("daily_rhythm.tab.schedule", language: language)).tag(DailyRhythmSettingsTab.schedule)
                Text(L10n.string("daily_rhythm.tab.wellness", language: language)).tag(DailyRhythmSettingsTab.sleepAndWellness)
                Text(L10n.string("daily_rhythm.tab.remote_trends", language: language)).tag(DailyRhythmSettingsTab.remoteAndTrends)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Tab 1: Schedule, Templates, Custom Presets, Editor & Deep Work

    @ViewBuilder
    private func scheduleTabContent(manager: DailyRhythmManager) -> some View {
        if !manager.configuration.pendingEdits.isEmpty {
            pendingEditsSection(manager: manager)
        }
        templatesAndBlocksSection(manager: manager)
        previewGallerySection(manager: manager)
        if let selectedID = selectedBlockID ?? manager.configuration.blocks.first?.id,
           let block = manager.configuration.blocks.first(where: { $0.id == selectedID }) {
            blockEditorSection(block: block, manager: manager)
        }
        deepWorkShieldSection(manager: manager)
        if let tracker = viewModel.focusTracker {
            ambientSoundscapeSection(tracker: tracker)
            stageIntentionsSection(tracker: tracker)
        }
    }

    // MARK: - Tab 2: Display, 20-20-20 Eye Care, Exercise Snacks, Audio, Nudges & Shortcuts

    @ViewBuilder
    private func sleepAndWellnessTabContent(manager: DailyRhythmManager) -> some View {
        circadianDisplaySection(manager: manager)
        lockScreenSynergySection(manager: manager)
        eyeCareSection(manager: manager)
        exerciseSnacksSection(manager: manager)
        sleepAudioSection(manager: manager)
        circadianNudgesSection(manager: manager)
        shortcutsSection(manager: manager)
    }

    // MARK: - Tab 3: Remote Targets, Bedside Phone Checklist & 7-Day Trends

    @ViewBuilder
    private func remoteAndTrendsTabContent(manager: DailyRhythmManager) -> some View {
        phoneStatusBridgeSection(manager: manager)
        if let remoteManager = viewModel.singleWindowRemoteManager {
            singleWindowRemoteSection(remoteManager: remoteManager)
        }
        remoteTargetsSection(manager: manager)
        bedsidePhoneDefenseSection(manager: manager)
        if let tracker = viewModel.focusTracker {
            habitRadarAndThemesSection(manager: manager, tracker: tracker)
        }
        sevenDayTrendSection(manager: manager)
        safeRecoverySection(manager: manager)
    }

    // MARK: - Pending Tomorrow Edits

    private func pendingEditsSection(manager: DailyRhythmManager) -> some View {
        flatCard(tint: ObsidianTheme.warning(for: colorScheme)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("daily_rhythm.pending.title", language: language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                ForEach(manager.configuration.pendingEdits) { edit in
                    HStack {
                        Text("\(pendingEditSummary(edit)) · \(edit.effectiveCycleKey)")
                            .font(.caption)
                        Spacer()
                        Button(L10n.string("common.cancel", language: language)) {
                            try? manager.cancelPendingEdit(id: edit.id)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
    }

    // MARK: - Idempotent Built-In Templates, Custom Presets & Full-Row Selectable List

    private func templatesAndBlocksSection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.templates.title", language: language))
                    .font(.headline)

                HStack(spacing: 8) {
                    builtInTemplateButton(key: "sleep", labelKey: "daily_rhythm.template.sleep", manager: manager) {
                        RhythmBlockRecord.sleepTemplate(
                            name: L10n.string("daily_rhythm.template.sleep", language: language),
                            lockedStageIDs: defaultWorkStageIDs()
                        )
                    }
                    builtInTemplateButton(key: "lunch", labelKey: "daily_rhythm.template.lunch", manager: manager) {
                        RhythmBlockRecord.lunchTemplate(
                            name: L10n.string("daily_rhythm.template.lunch", language: language),
                            lockedStageIDs: defaultWorkStageIDs()
                        )
                    }
                    builtInTemplateButton(key: "exercise", labelKey: "daily_rhythm.template.exercise", manager: manager) {
                        RhythmBlockRecord.afternoonExerciseTemplate(
                            name: L10n.string("daily_rhythm.template.exercise", language: language),
                            lockedStageIDs: defaultWorkStageIDs()
                        )
                    }
                    builtInTemplateButton(key: "dinner", labelKey: "daily_rhythm.template.dinner", manager: manager) {
                        RhythmBlockRecord.dinnerTemplate(
                            name: L10n.string("daily_rhythm.template.dinner", language: language),
                            lockedStageIDs: defaultWorkStageIDs()
                        )
                    }
                }

                HStack(spacing: 6) {
                    Text(L10n.string("daily_rhythm.custom_presets.label", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    Button(L10n.string("daily_rhythm.preset.hydration", language: language)) {
                        let block = RhythmBlockRecord.hydrationTemplate(name: L10n.string("daily_rhythm.preset.hydration", language: language))
                        let outcome = try? manager.addTemplateBlock(block)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately { selectedBlockID = block.id }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("daily_rhythm.preset.bio_break", language: language)) {
                        let block = RhythmBlockRecord.bioBreakTemplate(name: L10n.string("daily_rhythm.preset.bio_break", language: language))
                        let outcome = try? manager.addTemplateBlock(block)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately { selectedBlockID = block.id }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("daily_rhythm.preset.eye_rest", language: language)) {
                        let block = RhythmBlockRecord.eyeRestTemplate(name: L10n.string("daily_rhythm.preset.eye_rest", language: language))
                        let outcome = try? manager.addTemplateBlock(block)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately { selectedBlockID = block.id }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("daily_rhythm.preset.leisure", language: language)) {
                        let block = RhythmBlockRecord.leisureTemplate(name: L10n.string("daily_rhythm.preset.leisure", language: language))
                        let outcome = try? manager.addTemplateBlock(block)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately { selectedBlockID = block.id }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("daily_rhythm.preset.blank", language: language)) {
                        let idx = manager.configuration.blocks.count + 1
                        let block = RhythmBlockRecord.customBlockTemplate(
                            name: "\(L10n.string("daily_rhythm.preset.blank_name", language: language)) \(idx)",
                            startMinutes: 600 + ((idx * 15) % 420),
                            durationMinutes: 10
                        )
                        let outcome = try? manager.addTemplateBlock(block)
                        applyOutcome(outcome)
                        if outcome == .appliedImmediately { selectedBlockID = block.id }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if manager.configuration.blocks.isEmpty {
                    Text(L10n.string("daily_rhythm.blocks.empty", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .padding(.vertical, 6)
                } else {
                    ForEach(manager.configuration.blocks) { block in
                        let isSelected = (selectedBlockID ?? manager.configuration.blocks.first?.id) == block.id
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(isSelected ? ObsidianTheme.primaryAccent(for: colorScheme) : Color.clear)
                                .frame(width: 3, height: 26)
                            Image(systemName: iconForBlock(block))
                                .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(block.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                Text("\(DailyRhythmScheduler.formatMinutes(block.effectiveStartMinutes))–\(DailyRhythmScheduler.formatMinutes(block.effectiveEndMinutes)) · \(DailyRhythmScheduler.spanDurationMinutes(start: block.effectiveStartMinutes, end: block.effectiveEndMinutes)) min")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            }
                            Spacer()
                            GlassStatusBadge(enforcementTitle(block.enforcementLevel), tone: enforcementTone(block.enforcementLevel), compact: true)
                            if block.disconnectRemoteEntrypoints {
                                GlassStatusBadge(L10n.string("daily_rhythm.badge.remote_off", language: language), tone: .warning, compact: true)
                            }
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { block.enabled },
                                    set: { enabled in
                                        var updated = block
                                        updated.enabled = enabled
                                        applyOutcome(try? manager.requestUpdateBlock(updated))
                                    }
                                )
                            )
                            .labelsHidden()
                            Button {
                                let outcome = try? manager.requestDeleteBlock(id: block.id)
                                applyOutcome(outcome)
                                if outcome == .appliedImmediately && selectedBlockID == block.id {
                                    selectedBlockID = manager.configuration.blocks.first?.id
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .fill(isSelected ? ObsidianTheme.elevatedBackground(for: colorScheme) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedBlockID = block.id
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5-Mode Safe Preview Gallery

    private func previewGallerySection(manager: DailyRhythmManager) -> some View {
        let selectedBlock = manager.configuration.blocks.first(where: { $0.id == selectedBlockID })
            ?? manager.configuration.blocks.first
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(
                        L10n.string("daily_rhythm.preview.title", language: language),
                        systemImage: "eye.fill"
                    )
                    .font(.headline)
                    Spacer()
                    if manager.activePreviewMode != nil {
                        Button(L10n.string("daily_rhythm.preview.close_active", language: language)) {
                            manager.closeAllPreviews()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 132), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    previewModePill(
                        mode: .gentleReminder,
                        icon: "bell.fill",
                        labelKey: "daily_rhythm.preview.gentle",
                        manager: manager,
                        block: selectedBlock
                    )
                    previewModePill(
                        mode: .focusedBreakOverlay,
                        icon: "figure.run",
                        labelKey: "daily_rhythm.preview.focused",
                        manager: manager,
                        block: selectedBlock
                    )
                    previewModePill(
                        mode: .strictCurfewPassModal,
                        icon: "lock.shield.fill",
                        labelKey: "daily_rhythm.preview.strict_modal",
                        manager: manager,
                        block: selectedBlock
                    )
                    previewModePill(
                        mode: .lockStagesOnlyBanner,
                        icon: "rectangle.3.group.fill",
                        labelKey: "daily_rhythm.preview.lock_stages",
                        manager: manager,
                        block: selectedBlock
                    )
                    previewModePill(
                        mode: .fullScreenSleepOverlay,
                        icon: "moon.stars.fill",
                        labelKey: "daily_rhythm.preview.fullscreen_curtain",
                        manager: manager,
                        block: selectedBlock
                    )
                }
            }
        }
    }

    private func previewModePill(
        mode: DailyRhythmPreviewMode,
        icon: String,
        labelKey: String,
        manager: DailyRhythmManager,
        block: RhythmBlockRecord?
    ) -> some View {
        let isActive = (manager.activePreviewMode == mode)
        let title = L10n.string(labelKey, language: language)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            manager.openPreview(mode, for: block)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(
                isActive
                    ? ObsidianTheme.onPrimary(for: colorScheme)
                    : ObsidianTheme.primaryText(for: colorScheme)
            )
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(
                shape
                    .fill(
                        isActive
                            ? ObsidianTheme.primaryAccent(for: colorScheme)
                            : ObsidianTheme.wellBackground(for: colorScheme)
                    )
                    .overlay(
                        shape.strokeBorder(
                            isActive
                                ? ObsidianTheme.primaryAccent(for: colorScheme)
                                : ObsidianTheme.border(for: colorScheme),
                            lineWidth: 1
                        )
                    )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func builtInTemplateButton(
        key: String,
        labelKey: String,
        manager: DailyRhythmManager,
        makeTemplate: @escaping @MainActor () -> RhythmBlockRecord
    ) -> some View {
        let existing = manager.existingBlock(matchingTemplateKey: key)
        let title = L10n.string(labelKey, language: language)
        let isAdded = (existing != nil)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            if let existing {
                selectedBlockID = existing.id
            } else {
                let block = makeTemplate()
                if let res = try? manager.addOrSelectTemplateBlock(block) {
                    applyOutcome(res.outcome)
                    selectedBlockID = res.blockID
                }
            }
        } label: {
            Text(isAdded ? "✓ \(title)" : title)
                .font(.caption.weight(isAdded ? .semibold : .medium))
                .foregroundStyle(
                    isAdded
                        ? ObsidianTheme.accentText(for: colorScheme)
                        : ObsidianTheme.primaryText(for: colorScheme)
                )
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(
                    shape
                        .fill(
                            isAdded
                                ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12)
                                : ObsidianTheme.wellBackground(for: colorScheme)
                        )
                        .overlay(
                            shape.strokeBorder(
                                isAdded
                                    ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.65)
                                    : ObsidianTheme.border(for: colorScheme),
                                lineWidth: 1
                            )
                        )
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Block Editor (Unified 3-Way Enforcement & Desktop Mode, Flexible Duration)

    private func blockEditorSection(block: RhythmBlockRecord, manager: DailyRhythmManager) -> some View {
        let durationMinutes = DailyRhythmScheduler.spanDurationMinutes(start: block.startMinutes, end: block.endMinutes)
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(L10n.string("daily_rhythm.editor.title", language: language)): \(block.name)")
                        .font(.headline)
                    Spacer()
                    Button(L10n.string("daily_rhythm.dry_run.preview_overlay_btn", language: language)) {
                        manager.openDryRunOverlayPreview(for: block)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                BlockNameDraftRow(
                    label: L10n.string("daily_rhythm.editor.block_name", language: language),
                    saveLabel: L10n.string("daily_rhythm.shortcuts.save_hook", language: language),
                    value: block.name
                ) { newName in
                    guard !newName.isEmpty else {
                        validationBanner = L10n.string("daily_rhythm.error.empty_name", language: language)
                        return
                    }
                    var updated = block
                    updated.name = newName
                    applyOutcome(try? manager.requestUpdateBlock(updated))
                }

                timeRow(
                    label: L10n.string("daily_rhythm.editor.start_time", language: language),
                    minutes: block.startMinutes
                ) { newMinutes in
                    var updated = block
                    updated.startMinutes = newMinutes
                    applyOutcome(try? manager.requestUpdateBlock(updated))
                }

                timeRow(
                    label: L10n.string("daily_rhythm.editor.end_time", language: language),
                    minutes: block.endMinutes
                ) { newMinutes in
                    var updated = block
                    updated.endMinutes = newMinutes
                    applyOutcome(try? manager.requestUpdateBlock(updated))
                }

                if block.category != .sleep {
                    HStack(spacing: 8) {
                        Text(L10n.string("daily_rhythm.editor.duration", language: language))
                            .font(.caption)
                        Spacer()
                        Stepper(
                            "\(durationMinutes) min",
                            value: Binding(
                                get: { min(max(1, durationMinutes), 720) },
                                set: { newDuration in
                                    var updated = block
                                    updated.endMinutes = (block.startMinutes + newDuration) % 1440
                                    applyOutcome(try? manager.requestUpdateBlock(updated))
                                }
                            ),
                            in: 1...720,
                            step: durationMinutes < 10 ? 1 : 5
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string("daily_rhythm.editor.weekdays", language: language))
                        .font(.caption)
                    HStack(spacing: 6) {
                        ForEach(weekdayEntries, id: \.day) { entry in
                            let isSelected = block.activeWeekdays.contains(entry.day)
                            let pillShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                            Button {
                                var updated = block
                                if isSelected {
                                    updated.activeWeekdays.remove(entry.day)
                                } else {
                                    updated.activeWeekdays.insert(entry.day)
                                }
                                applyOutcome(try? manager.requestUpdateBlock(updated))
                            } label: {
                                Text(entry.label)
                                    .font(.caption.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(
                                        isSelected
                                            ? ObsidianTheme.onPrimary(for: colorScheme)
                                            : ObsidianTheme.secondaryText(for: colorScheme)
                                    )
                                    .frame(minWidth: 34, minHeight: 28)
                                    .background(
                                        pillShape
                                            .fill(
                                                isSelected
                                                    ? ObsidianTheme.primaryAccent(for: colorScheme)
                                                    : ObsidianTheme.wellBackground(for: colorScheme)
                                            )
                                            .overlay(
                                                pillShape.strokeBorder(
                                                    isSelected
                                                        ? ObsidianTheme.primaryAccent(for: colorScheme)
                                                        : ObsidianTheme.border(for: colorScheme),
                                                    lineWidth: 1
                                                )
                                            )
                                    )
                                    .contentShape(pillShape)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(entry.label)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                HStack {
                    Text(L10n.string("daily_rhythm.editor.wind_down_minutes", language: language))
                        .font(.caption)
                    Spacer()
                    Stepper(
                        "\(block.windDownMinutes) min",
                        value: Binding(
                            get: { block.windDownMinutes },
                            set: { value in
                                var updated = block
                                updated.windDownMinutes = value
                                applyOutcome(try? manager.requestUpdateBlock(updated))
                            }
                        ),
                        in: 0...60,
                        step: 1
                    )
                }

                HStack {
                    Text(L10n.string("daily_rhythm.editor.enforcement_level", language: language))
                        .font(.caption)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { block.enforcementLevel },
                            set: { level in
                                var updated = block
                                updated.enforcementLevel = level
                                switch level {
                                case .gentleReminder:
                                    updated.desktopInterceptionMode = .reminderCard
                                    updated.allowEarlyDismiss = true
                                    updated.earlyDismissWaitSeconds = 0
                                    updated.allowSnooze = true
                                    updated.disconnectRemoteEntrypoints = false
                                case .focusedBreak:
                                    updated.desktopInterceptionMode = .fullScreenOverlay
                                    updated.allowEarlyDismiss = true
                                    updated.earlyDismissWaitSeconds = 10
                                    updated.allowSnooze = true
                                    updated.disconnectRemoteEntrypoints = false
                                case .strictCurfew:
                                    updated.desktopInterceptionMode = .fullScreenOverlay
                                    updated.allowEarlyDismiss = false
                                    updated.earlyDismissWaitSeconds = 60
                                    updated.allowSnooze = false
                                }
                                applyOutcome(try? manager.requestUpdateBlock(updated))
                            }
                        )
                    ) {
                        Text(L10n.string("daily_rhythm.level.gentle", language: language)).tag(RhythmEnforcementLevel.gentleReminder)
                        Text(L10n.string("daily_rhythm.level.focused", language: language)).tag(RhythmEnforcementLevel.focusedBreak)
                        Text(L10n.string("daily_rhythm.level.strict", language: language)).tag(RhythmEnforcementLevel.strictCurfew)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                }

                HStack {
                    Text(L10n.string("daily_rhythm.editor.desktop_mode", language: language))
                        .font(.caption)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { block.desktopInterceptionMode },
                            set: { mode in
                                var updated = block
                                updated.desktopInterceptionMode = mode
                                applyOutcome(try? manager.requestUpdateBlock(updated))
                            }
                        )
                    ) {
                        Text(L10n.string("daily_rhythm.mode.reminder_card", language: language)).tag(DesktopInterceptionMode.reminderCard)
                        Text(L10n.string("daily_rhythm.mode.lock_stages_only", language: language)).tag(DesktopInterceptionMode.lockWorkStagesOnly)
                        Text(L10n.string("daily_rhythm.mode.fullscreen_overlay", language: language)).tag(DesktopInterceptionMode.fullScreenOverlay)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                }

                if block.enforcementLevel != .strictCurfew {
                    HStack(spacing: 14) {
                        Toggle(
                            L10n.string("daily_rhythm.editor.allow_early_dismiss", language: language),
                            isOn: Binding(
                                get: { block.allowEarlyDismiss },
                                set: { v in
                                    var updated = block
                                    updated.allowEarlyDismiss = v
                                    applyOutcome(try? manager.requestUpdateBlock(updated))
                                }
                            )
                        )
                        .font(.caption)

                        if block.allowEarlyDismiss {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { block.earlyDismissWaitSeconds },
                                    set: { sec in
                                        var updated = block
                                        updated.earlyDismissWaitSeconds = sec
                                        applyOutcome(try? manager.requestUpdateBlock(updated))
                                    }
                                )
                            ) {
                                ForEach([0, 5, 10, 30, 60], id: \.self) { sec in
                                    Text("\(sec)s").tag(sec)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 72)
                        }

                        Toggle(
                            L10n.string("daily_rhythm.editor.allow_snooze", language: language),
                            isOn: Binding(
                                get: { block.allowSnooze },
                                set: { v in
                                    var updated = block
                                    updated.allowSnooze = v
                                    applyOutcome(try? manager.requestUpdateBlock(updated))
                                }
                            )
                        )
                        .font(.caption)
                    }
                }

                if block.desktopInterceptionMode != .reminderCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("daily_rhythm.editor.locked_stages", language: language))
                            .font(.caption)
                        ForEach(viewModel.stageManager.stages) { stage in
                            let isLocked = block.lockedStageIDs.contains(stage.id.rawValue)
                            Toggle(
                                stage.name,
                                isOn: Binding(
                                    get: { isLocked },
                                    set: { locked in
                                        var updated = block
                                        if locked {
                                            if !updated.lockedStageIDs.contains(stage.id.rawValue) {
                                                updated.lockedStageIDs.append(stage.id.rawValue)
                                            }
                                        } else {
                                            updated.lockedStageIDs.removeAll { $0 == stage.id.rawValue }
                                        }
                                        applyOutcome(try? manager.requestUpdateBlock(updated))
                                    }
                                )
                            )
                            .font(.caption)
                        }
                        HStack {
                            Text(L10n.string("daily_rhythm.editor.fallback_stage", language: language))
                                .font(.caption)
                            Spacer()
                            Picker(
                                "",
                                selection: Binding(
                                    get: { block.fallbackRestStageID },
                                    set: { restID in
                                        var updated = block
                                        updated.fallbackRestStageID = restID
                                        applyOutcome(try? manager.requestUpdateBlock(updated))
                                    }
                                )
                            ) {
                                Text(L10n.string("daily_rhythm.editor.clean_desktop", language: language)).tag(UUID?.none)
                                ForEach(viewModel.stageManager.stages) { stage in
                                    Text(stage.name).tag(UUID?.some(stage.id.rawValue))
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 200)
                        }
                    }
                }

                if block.enforcementLevel == .strictCurfew {
                    Toggle(
                        L10n.string("daily_rhythm.editor.disconnect_remote", language: language),
                        isOn: Binding(
                            get: { block.disconnectRemoteEntrypoints },
                            set: { value in
                                var updated = block
                                updated.disconnectRemoteEntrypoints = value
                                applyOutcome(try? manager.requestUpdateBlock(updated))
                            }
                        )
                    )
                    .font(.callout)

                    if block.disconnectRemoteEntrypoints && !manager.configuration.remoteTargets.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.string("daily_rhythm.editor.block_remote_targets", language: language))
                                .font(.caption)
                            ForEach(manager.configuration.remoteTargets) { target in
                                let bound = block.remoteTargetIDs.contains(target.id)
                                Toggle(
                                    target.displayName,
                                    isOn: Binding(
                                        get: { bound },
                                        set: { enabled in
                                            var updated = block
                                            if enabled {
                                                if !updated.remoteTargetIDs.contains(target.id) {
                                                    updated.remoteTargetIDs.append(target.id)
                                                }
                                            } else {
                                                updated.remoteTargetIDs.removeAll { $0 == target.id }
                                            }
                                            applyOutcome(try? manager.requestUpdateBlock(updated))
                                        }
                                    )
                                )
                                .font(.caption)
                            }
                        }
                    }
                }

                if block.category == .sleep, let plan = block.gradualPlan {
                    Divider()
                    gradualPlanSection(block: block, plan: plan, manager: manager)
                }
            }
        }
    }

    private func gradualPlanSection(
        block: RhythmBlockRecord,
        plan: GradualBedtimePlanRecord,
        manager: DailyRhythmManager
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("daily_rhythm.gradual.title", language: language))
                .font(.subheadline.weight(.semibold))
            let summaryKey = plan.advanceMode == .calendarDays
                ? "daily_rhythm.gradual.summary_calendar_fmt"
                : "daily_rhythm.gradual.summary_compliant_fmt"
            Text(String(
                format: L10n.string(summaryKey, language: language),
                DailyRhythmScheduler.formatMinutes(plan.currentEffectiveStartMinutes),
                DailyRhythmScheduler.formatMinutes(plan.targetStartMinutes),
                plan.stepMinutes,
                plan.advanceThreshold
            ))
            .font(.caption)
            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

            timeRow(
                label: L10n.string("daily_rhythm.gradual.initial_start", language: language),
                minutes: plan.initialStartMinutes
            ) { v in
                var updated = block
                updated.gradualPlan?.initialStartMinutes = v
                if plan.lastAdvancedCycleKey == nil && !manager.scheduler.isInCommitmentLock(block: block, config: manager.configuration, at: Date()) {
                    updated.gradualPlan?.currentEffectiveStartMinutes = v
                }
                applyOutcome(try? manager.requestUpdateBlock(updated))
            }
            timeRow(
                label: L10n.string("daily_rhythm.gradual.target_start", language: language),
                minutes: plan.targetStartMinutes
            ) { v in
                var updated = block
                updated.gradualPlan?.targetStartMinutes = v
                applyOutcome(try? manager.requestUpdateBlock(updated))
            }

            HStack {
                Text(L10n.string("daily_rhythm.gradual.step_minutes", language: language))
                    .font(.caption)
                Spacer()
                Stepper(
                    "\(plan.stepMinutes) min",
                    value: Binding(
                        get: { plan.stepMinutes },
                        set: { v in
                            var updated = block
                            updated.gradualPlan?.stepMinutes = v
                            applyOutcome(try? manager.requestUpdateBlock(updated))
                        }
                    ),
                    in: 5...60,
                    step: 5
                )
            }

            HStack {
                Text(L10n.string("daily_rhythm.gradual.advance_mode", language: language))
                    .font(.caption)
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { plan.advanceMode },
                        set: { mode in
                            var updated = block
                            updated.gradualPlan?.advanceMode = mode
                            applyOutcome(try? manager.requestUpdateBlock(updated))
                        }
                    )
                ) {
                    Text(L10n.string("daily_rhythm.gradual.mode_calendar", language: language)).tag(GradualAdvanceMode.calendarDays)
                    Text(L10n.string("daily_rhythm.gradual.mode_compliant", language: language)).tag(GradualAdvanceMode.compliantNights)
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            HStack {
                Text(L10n.string("daily_rhythm.gradual.threshold", language: language))
                    .font(.caption)
                Spacer()
                Stepper(
                    "\(plan.advanceThreshold)",
                    value: Binding(
                        get: { plan.advanceThreshold },
                        set: { v in
                            var updated = block
                            updated.gradualPlan?.advanceThreshold = v
                            applyOutcome(try? manager.requestUpdateBlock(updated))
                        }
                    ),
                    in: 1...14
                )
            }

            HStack {
                Text(L10n.string("daily_rhythm.gradual.end_strategy", language: language))
                    .font(.caption)
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { plan.endTimeStrategy },
                        set: { strat in
                            var updated = block
                            updated.gradualPlan?.endTimeStrategy = strat
                            applyOutcome(try? manager.requestUpdateBlock(updated))
                        }
                    )
                ) {
                    Text(L10n.string("daily_rhythm.gradual.end_shift", language: language)).tag(GradualEndTimeStrategy.shiftWithStart)
                    Text(L10n.string("daily_rhythm.gradual.end_fixed", language: language)).tag(GradualEndTimeStrategy.fixedWakeAnchor)
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            let preview = manager.scheduler.previewGradualSchedule(for: plan, days: max(4, plan.advanceThreshold * 4))
            let sampled = stride(from: 0, to: preview.count, by: max(1, plan.advanceThreshold)).prefix(4).map {
                "D\(preview[$0].dayOffset) \(DailyRhythmScheduler.formatMinutes(preview[$0].startMinutes))"
            }.joined(separator: " → ")
            Text("\(L10n.string("daily_rhythm.gradual.preview", language: language)): \(sampled)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

            Toggle(
                L10n.string("daily_rhythm.gradual.paused", language: language),
                isOn: Binding(
                    get: { plan.paused },
                    set: { paused in
                        var updated = block
                        updated.gradualPlan?.paused = paused
                        applyOutcome(try? manager.requestUpdateBlock(updated))
                    }
                )
            )
            .font(.caption)
        }
    }

    // MARK: - Deep Work Stage Shield

    private func deepWorkShieldSection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L10n.string("daily_rhythm.deep_work.title", language: language), systemImage: "shield.lefthalf.filled")
                        .font(.headline)
                    Spacer()
                    if let endsAt = manager.deepWorkEndsAt {
                        Text(endsAt, style: .timer)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                    }
                }
                Text(L10n.string("daily_rhythm.deep_work.subtitle", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                if manager.isDeepWorkActive {
                    HStack {
                        Text(manager.deepWorkFocusLabel.isEmpty
                            ? L10n.string("daily_rhythm.deep_work.running", language: language)
                            : manager.deepWorkFocusLabel)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button(L10n.string("daily_rhythm.deep_work.stop", language: language)) {
                            Task { @MainActor in
                                await manager.stopDeepWorkShield(completedNaturally: false)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    HStack(spacing: 8) {
                        Picker("", selection: $deepWorkMinutes) {
                            ForEach([45, 60, 90], id: \.self) { mins in
                                Text("\(mins) min").tag(mins)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                        TextField(
                            L10n.string("daily_rhythm.deep_work.label_placeholder", language: language),
                            text: $deepWorkLabel
                        )
                        .textFieldStyle(.roundedBorder)
                        Button(L10n.string("daily_rhythm.deep_work.start", language: language)) {
                            let activeID = viewModel.stageManager.activeStageID?.rawValue
                            let shielded = manager.configuration.deepWorkDefaults.shieldedStageIDs.isEmpty
                                ? viewModel.stageManager.stages.filter { $0.id.rawValue != activeID }.map(\.id.rawValue)
                                : manager.configuration.deepWorkDefaults.shieldedStageIDs
                            Task { @MainActor in
                                try? manager.updateDeepWorkDefaults { $0.defaultDurationMinutes = deepWorkMinutes }
                                await manager.startDeepWorkShield(
                                    durationMinutes: deepWorkMinutes,
                                    shieldedStageIDs: shielded,
                                    focusLabel: deepWorkLabel
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ObsidianTheme.primaryAccent(for: colorScheme))
                    }
                }

                if let tracker = viewModel.focusTracker {
                    let _ = tracker.revision
                    Divider().opacity(0.45)
                    Toggle(
                        L10n.string("focus_intel.spotlight.enable", language: language),
                        isOn: Binding(
                            get: { tracker.configuration.visualSpotlightEnabled },
                            set: { enabled in
                                tracker.setVisualSpotlight(enabled: enabled)
                                viewModel.onFocusIntelligenceChanged?()
                            }
                        )
                    )
                    .font(.callout)
                    .accessibilityLabel(L10n.string("focus_intel.spotlight.enable", language: language))

                    if tracker.configuration.visualSpotlightEnabled {
                        HStack(spacing: 10) {
                            Text(String(
                                format: L10n.string("focus_intel.spotlight.opacity_fmt", language: language),
                                Int((tracker.configuration.visualSpotlightOpacity * 100.0).rounded())
                            ))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            Slider(
                                value: Binding(
                                    get: { tracker.configuration.visualSpotlightOpacity },
                                    set: { val in
                                        tracker.setVisualSpotlight(enabled: true, opacity: val)
                                        viewModel.onFocusIntelligenceChanged?()
                                    }
                                ),
                                in: FocusIntelligenceConfigurationRecord.minSpotlightOpacity...FocusIntelligenceConfigurationRecord.maxSpotlightOpacity
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Offline Ambient Soundscape (Feature 005 Wave 3)

    private func ambientSoundscapeSection(tracker: StageFocusTimeTracker) -> some View {
        let _ = tracker.revision
        let _ = viewModel.isAmbientSoundscapePlaying
        let cfg = tracker.configuration.soundscape
        let isPlaying = viewModel.ambientSoundscape?.isPlaying ?? viewModel.isAmbientSoundscapePlaying
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(
                        L10n.string("focus_intel.soundscape.title", language: language),
                        systemImage: "waveform.path.ecg"
                    )
                    .font(.headline)
                    Spacer()
                    Button {
                        if let engine = viewModel.ambientSoundscape {
                            if isPlaying {
                                engine.fadeOutAndStop(fadeOutSeconds: cfg.fadeOutSeconds)
                                viewModel.isAmbientSoundscapePlaying = false
                            } else {
                                engine.play(
                                    kind: cfg.selectedKind,
                                    volume: cfg.volume,
                                    fadeInSeconds: cfg.fadeInSeconds
                                )
                                viewModel.isAmbientSoundscapePlaying = true
                            }
                            viewModel.onFocusIntelligenceChanged?()
                        }
                    } label: {
                        Label(
                            L10n.string(
                                isPlaying ? "focus_intel.soundscape.stop" : "focus_intel.soundscape.play",
                                language: language
                            ),
                            systemImage: isPlaying ? "stop.fill" : "play.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            isPlaying
                                ? ObsidianTheme.primaryText(for: colorScheme)
                                : ObsidianTheme.onPrimary(for: colorScheme)
                        )
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .fill(
                                    isPlaying
                                        ? ObsidianTheme.elevatedBackground(for: colorScheme)
                                        : ObsidianTheme.primaryAccent(for: colorScheme)
                                )
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string(
                        isPlaying ? "focus_intel.soundscape.stop" : "focus_intel.soundscape.play",
                        language: language
                    ))
                }

                Picker(
                    "",
                    selection: Binding(
                        get: { cfg.selectedKind },
                        set: { kind in
                            tracker.updateSoundscapeConfig { $0.selectedKind = kind }
                            if isPlaying, let engine = viewModel.ambientSoundscape {
                                engine.play(kind: kind, volume: cfg.volume, fadeInSeconds: cfg.fadeInSeconds)
                            }
                            viewModel.onFocusIntelligenceChanged?()
                        }
                    )
                ) {
                    Text(L10n.string("focus_intel.soundscape.pink", language: language)).tag(AmbientSoundscapeKind.pinkNoise)
                    Text(L10n.string("focus_intel.soundscape.brown", language: language)).tag(AmbientSoundscapeKind.brownNoise)
                    Text(L10n.string("focus_intel.soundscape.rain", language: language)).tag(AmbientSoundscapeKind.gentleRain)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HStack(spacing: 10) {
                    Text(L10n.string("focus_intel.soundscape.volume", language: language))
                        .font(.caption)
                    Slider(
                        value: Binding(
                            get: { cfg.volume },
                            set: { vol in
                                tracker.updateSoundscapeConfig { $0.volume = vol }
                                viewModel.ambientSoundscape?.setVolume(vol)
                                viewModel.onFocusIntelligenceChanged?()
                            }
                        ),
                        in: AmbientSoundscapeConfigRecord.minVolume...AmbientSoundscapeConfigRecord.maxVolume
                    )
                    Text("\(Int((cfg.volume * 100.0).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .frame(width: 40, alignment: .trailing)
                }

                Toggle(
                    L10n.string("focus_intel.soundscape.auto_deep_work", language: language),
                    isOn: Binding(
                        get: { cfg.autoPlayWithDeepWork },
                        set: { enabled in
                            tracker.updateSoundscapeConfig { $0.autoPlayWithDeepWork = enabled }
                            viewModel.onFocusIntelligenceChanged?()
                        }
                    )
                )
                .font(.callout)

                HStack(spacing: 14) {
                    Stepper(
                        String(format: L10n.string("focus_intel.soundscape.fade_in_fmt", language: language), cfg.fadeInSeconds),
                        value: Binding(
                            get: { cfg.fadeInSeconds },
                            set: { val in
                                tracker.updateSoundscapeConfig { $0.fadeInSeconds = val }
                                viewModel.onFocusIntelligenceChanged?()
                            }
                        ),
                        in: AmbientSoundscapeConfigRecord.minFadeSeconds...AmbientSoundscapeConfigRecord.maxFadeSeconds,
                        step: 0.5
                    )
                    Stepper(
                        String(format: L10n.string("focus_intel.soundscape.fade_out_fmt", language: language), cfg.fadeOutSeconds),
                        value: Binding(
                            get: { cfg.fadeOutSeconds },
                            set: { val in
                                tracker.updateSoundscapeConfig { $0.fadeOutSeconds = val }
                                viewModel.onFocusIntelligenceChanged?()
                            }
                        ),
                        in: AmbientSoundscapeConfigRecord.minFadeSeconds...AmbientSoundscapeConfigRecord.maxFadeSeconds,
                        step: 0.5
                    )
                }
                .font(.caption.monospacedDigit())
            }
        }
    }

    // MARK: - Per-Stage Principles & Soft Daily Time Budget (Feature 005 Wave 3)

    private func stageIntentionsSection(tracker: StageFocusTimeTracker) -> some View {
        let _ = tracker.revision
        let stages = viewModel.stageManager.stages
        let stageUUIDs = stages.map(\.id.rawValue)
        let targetID = stages.first(where: { $0.id.rawValue == selectedIntentionStageID })?.id.rawValue
            ?? stages.first?.id.rawValue
        let todayMinutes = targetID.map { tracker.totalSecondsToday(for: $0) / 60 } ?? 0

        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(
                        L10n.string("focus_intel.principles.title", language: language),
                        systemImage: "checklist"
                    )
                    .font(.headline)
                    Spacer()
                    if targetID != nil {
                        GlassStatusBadge(
                            String(format: L10n.string("focus_intel.principles.today_elapsed_fmt", language: language), todayMinutes),
                            tone: .info,
                            compact: true
                        )
                    }
                }

                if !stages.isEmpty {
                    HStack {
                        Text(L10n.string("focus_intel.principles.stage_label", language: language))
                            .font(.caption)
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { targetID ?? stages[0].id.rawValue },
                                set: { newID in
                                    selectedIntentionStageID = newID
                                    loadIntentionDrafts(for: newID)
                                }
                            )
                        ) {
                            ForEach(stages) { stage in
                                Text(stage.name).tag(stage.id.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }

                    Toggle(
                        L10n.string("focus_intel.principles.show_on_entry", language: language),
                        isOn: $showOnEntryDraft
                    )
                    .font(.caption)

                    HStack {
                        Toggle(
                            L10n.string("focus_intel.principles.soft_budget_enable", language: language),
                            isOn: $softBudgetEnabledDraft
                        )
                        .font(.caption)
                        Spacer()
                        if softBudgetEnabledDraft {
                            Stepper(
                                String(
                                    format: L10n.string("focus_intel.principles.budget_minutes_fmt", language: language),
                                    softBudgetMinutesDraft
                                ),
                                value: $softBudgetMinutesDraft,
                                in: StageIntentionRuleRecord.minBudgetMinutes...StageIntentionRuleRecord.maxBudgetMinutes,
                                step: 15
                            )
                            .font(.caption.monospacedDigit())
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        IMEMarkedTextSafeField(
                            text: $principleDraft1,
                            placeholder: String(format: L10n.string("focus_intel.principles.rule_placeholder_fmt", language: language), 1),
                            isDarkAppearance: colorScheme == .dark
                        )
                        .frame(height: 28)

                        IMEMarkedTextSafeField(
                            text: $principleDraft2,
                            placeholder: String(format: L10n.string("focus_intel.principles.rule_placeholder_fmt", language: language), 2),
                            isDarkAppearance: colorScheme == .dark
                        )
                        .frame(height: 28)

                        IMEMarkedTextSafeField(
                            text: $principleDraft3,
                            placeholder: String(format: L10n.string("focus_intel.principles.rule_placeholder_fmt", language: language), 3),
                            isDarkAppearance: colorScheme == .dark
                        )
                        .frame(height: 28)
                    }

                    HStack(spacing: 8) {
                        Button(L10n.string("focus_intel.principles.save", language: language)) {
                            guard let stageID = targetID else { return }
                            let rule = StageIntentionRuleRecord(
                                stageID: stageID,
                                principles: [principleDraft1, principleDraft2, principleDraft3],
                                softDailyBudgetMinutes: softBudgetEnabledDraft ? softBudgetMinutesDraft : nil,
                                showOnEntry: showOnEntryDraft
                            )
                            tracker.setIntentionRule(rule)
                            loadIntentionDrafts(for: stageID)
                            viewModel.onFocusIntelligenceChanged?()
                            statusBanner = L10n.string("focus_intel.principles.saved", language: language)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ObsidianTheme.primaryAccent(for: colorScheme))
                        .controlSize(.small)

                        Button(L10n.string("focus_intel.principles.preview", language: language)) {
                            guard let stageID = targetID else { return }
                            viewModel.onPreviewStagePrinciples?(stageID)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button(L10n.string("focus_intel.principles.clear", language: language)) {
                            guard let stageID = targetID else { return }
                            tracker.clearIntentionRule(stageID: stageID)
                            loadIntentionDrafts(for: stageID)
                            viewModel.onFocusIntelligenceChanged?()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
        .onChange(of: stageUUIDs) { _, updatedIDs in
            if let current = selectedIntentionStageID, !updatedIDs.contains(current) {
                let fallback = updatedIDs.first
                selectedIntentionStageID = fallback
                loadIntentionDrafts(for: fallback)
            } else if selectedIntentionStageID == nil, let first = updatedIDs.first {
                selectedIntentionStageID = first
                loadIntentionDrafts(for: first)
            }
        }
    }

    private func loadIntentionDrafts(for stageID: UUID?) {
        guard let stageID, let rule = viewModel.focusTracker?.intentionRule(for: stageID) else {
            principleDraft1 = ""
            principleDraft2 = ""
            principleDraft3 = ""
            softBudgetEnabledDraft = false
            softBudgetMinutesDraft = 60
            showOnEntryDraft = true
            return
        }
        principleDraft1 = rule.principles.indices.contains(0) ? rule.principles[0] : ""
        principleDraft2 = rule.principles.indices.contains(1) ? rule.principles[1] : ""
        principleDraft3 = rule.principles.indices.contains(2) ? rule.principles[2] : ""
        if let budget = rule.softDailyBudgetMinutes {
            softBudgetEnabledDraft = true
            softBudgetMinutesDraft = budget
        } else {
            softBudgetEnabledDraft = false
            softBudgetMinutesDraft = 60
        }
        showOnEntryDraft = rule.showOnEntry
    }

    // MARK: - 4-Axis Habit Radar, Calm Curtain Themes & 15s Daily Wrap-Up (Feature 005 Wave 3)

    private func habitRadarAndThemesSection(
        manager: DailyRhythmManager,
        tracker: StageFocusTimeTracker
    ) -> some View {
        let _ = tracker.revision
        let summary = HabitRadarCalculator().compute(journal: manager.journal, referenceDate: Date())
        let selectedTheme = tracker.resolvedCurtainTheme(unlockedThemes: summary.unlockedThemes)

        return VStack(alignment: .leading, spacing: 14) {
            flatCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(
                            L10n.string("focus_intel.radar.title", language: language),
                            systemImage: "hexagon.fill"
                        )
                        .font(.headline)
                        Spacer()
                        Button(L10n.string("focus_intel.wrapup.preview_btn", language: language)) {
                            viewModel.onPreviewDailyWrapUp?()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if summary.isEmptyHistory {
                        Text(L10n.string("focus_intel.radar.empty_hint", language: language))
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }

                    HStack(alignment: .center, spacing: 20) {
                        HabitRadarDiamondView(
                            bodyScore: summary.bodyScore,
                            focusScore: summary.focusScore,
                            visionScore: summary.visionScore,
                            rhythmScore: summary.rhythmScore,
                            bodyLabel: L10n.string("focus_intel.radar.axis_body", language: language),
                            focusLabel: L10n.string("focus_intel.radar.axis_focus", language: language),
                            visionLabel: L10n.string("focus_intel.radar.axis_vision", language: language),
                            rhythmLabel: L10n.string("focus_intel.radar.axis_rhythm", language: language)
                        )
                        .frame(width: 268, height: 204)

                        VStack(alignment: .leading, spacing: 10) {
                            radarMetricRow(
                                label: L10n.string("focus_intel.radar.streak_current", language: language),
                                value: String(format: L10n.string("focus_intel.radar.days_fmt", language: language), summary.activeDaysStreak)
                            )
                            radarMetricRow(
                                label: L10n.string("focus_intel.radar.streak_longest", language: language),
                                value: String(format: L10n.string("focus_intel.radar.days_fmt", language: language), summary.longestStreak)
                            )
                            radarMetricRow(
                                label: L10n.string("focus_intel.radar.active_days", language: language),
                                value: String(format: L10n.string("focus_intel.radar.days_fmt", language: language), summary.totalActiveDays)
                            )
                        }
                        Spacer(minLength: 0)
                    }
                }
            }

            flatCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            L10n.string("focus_intel.theme.title", language: language),
                            systemImage: "paintpalette.fill"
                        )
                        .font(.headline)
                        Spacer()
                        Button(L10n.string("focus_intel.theme.preview_curtain", language: language)) {
                            manager.openPreview(.fullScreenSleepOverlay)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 10)],
                        alignment: .leading,
                        spacing: 10
                    ) {
                        ForEach(CurtainThemeID.allCases) { theme in
                            let isUnlocked = summary.unlockedThemes.contains(theme)
                            let isSelected = (selectedTheme == theme)
                            let title = L10n.string(theme.localizationKey, language: language)
                            let shape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)

                            Button {
                                guard isUnlocked else { return }
                                if tracker.setSelectedCurtainTheme(theme, unlockedThemes: summary.unlockedThemes) {
                                    viewModel.onFocusIntelligenceChanged?()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .fill(ObsidianTheme.curtainDeepBase(for: colorScheme, theme: theme))
                                            .frame(width: 28, height: 28)
                                        Circle()
                                            .fill(ObsidianTheme.curtainAccent(for: colorScheme, theme: theme))
                                            .frame(width: 12, height: 12)
                                    }
                                    .overlay(
                                        Circle()
                                            .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 1)
                                    )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                            .lineLimit(1)
                                        Text(
                                            isUnlocked
                                                ? L10n.string("focus_intel.theme.unlocked", language: language)
                                                : String(
                                                    format: L10n.string("focus_intel.theme.unlock_days_fmt", language: language),
                                                    theme.unlockActiveDays
                                                )
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                        .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)

                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                                    } else if !isUnlocked {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2)
                                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .background(
                                    shape
                                        .fill(
                                            isSelected
                                                ? ObsidianTheme.elevatedBackground(for: colorScheme)
                                                : ObsidianTheme.wellBackground(for: colorScheme)
                                        )
                                        .overlay(
                                            shape.strokeBorder(
                                                isSelected
                                                    ? ObsidianTheme.primaryAccent(for: colorScheme)
                                                    : ObsidianTheme.border(for: colorScheme),
                                                lineWidth: isSelected ? ObsidianTheme.activeBorderWidth : ObsidianTheme.borderWidth
                                            )
                                        )
                                )
                                .opacity(isUnlocked ? 1.0 : 0.65)
                                .contentShape(shape)
                            }
                            .disabled(!isUnlocked)
                            .buttonStyle(.plain)
                            .accessibilityLabel(title)
                        }
                    }
                }
            }
        }
    }

    private func radarMetricRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
            Text(label)
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
        }
    }

    // MARK: - 3-Layer System Lock-Screen Synergy (Feature 005 Wave 1)

    private func lockScreenSynergySection(manager: DailyRhythmManager) -> some View {
        let policy = manager.configuration.curtainLockPolicy
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.lock_synergy.title", language: language))
                    .font(.headline)
                Text(L10n.string("daily_rhythm.lock_synergy.subtitle", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                Toggle(
                    L10n.string("daily_rhythm.lock_synergy.keep_awake", language: language),
                    isOn: Binding(
                        get: { policy.keepAwakeDuringBreak },
                        set: { value in applyLockPolicyUpdate(manager) { $0.keepAwakeDuringBreak = value } }
                    )
                )
                .font(.callout)

                HStack {
                    Text(L10n.string("daily_rhythm.lock_synergy.sleep_auto_action", language: language))
                        .font(.caption)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { policy.autoActionOnSleepSettle },
                            set: { action in applyLockPolicyUpdate(manager) { $0.autoActionOnSleepSettle = action } }
                        )
                    ) {
                        Text(L10n.string("daily_rhythm.lock_synergy.action_none", language: language)).tag(SleepSettleAutoAction.none)
                        Text(L10n.string("daily_rhythm.lock_synergy.action_display_sleep", language: language)).tag(SleepSettleAutoAction.displaySleep)
                        Text(L10n.string("daily_rhythm.lock_synergy.action_lock_screen", language: language)).tag(SleepSettleAutoAction.lockScreen)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                if policy.autoActionOnSleepSettle != .none {
                    HStack {
                        Text(String(
                            format: L10n.string("daily_rhythm.lock_synergy.settle_delay_fmt", language: language),
                            policy.settleDelayMinutes
                        ))
                        .font(.caption)
                        Spacer()
                        Stepper(
                            "",
                            value: Binding(
                                get: { policy.settleDelayMinutes },
                                set: { mins in applyLockPolicyUpdate(manager) { $0.settleDelayMinutes = mins } }
                            ),
                            in: 1...15,
                            step: 1
                        )
                        .labelsHidden()
                    }
                    if manager.isDryRunActive {
                        Text(L10n.string("daily_rhythm.lock_synergy.dry_run_hint", language: language))
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    }
                }

                Toggle(
                    L10n.string("daily_rhythm.lock_synergy.recover_on_unlock", language: language),
                    isOn: Binding(
                        get: { policy.reCoverOnUnlock },
                        set: { value in applyLockPolicyUpdate(manager) { $0.reCoverOnUnlock = value } }
                    )
                )
                .font(.callout)
            }
        }
    }

    private func applyLockPolicyUpdate(_ manager: DailyRhythmManager, _ update: (inout CurtainLockPolicyRecord) -> Void) {
        do {
            try manager.updateCurtainLockPolicy(update)
            validationBanner = nil
        } catch {
            statusBanner = nil
            validationBanner = error.localizedDescription
        }
    }

    // MARK: - Private Read-Only Phone Live Status Bridge (Feature 005 Wave 1)

    private func phoneStatusBridgeSection(manager: DailyRhythmManager) -> some View {
        let cfg = manager.configuration.phoneStatusBridge
        let state = manager.phoneStatusState
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("daily_rhythm.phone_status.title", language: language))
                        .font(.headline)
                    Spacer()
                    switch state {
                    case .running:
                        GlassStatusBadge(
                            L10n.string("daily_rhythm.phone_status.state_running", language: language),
                            tone: .success,
                            compact: true
                        )
                    case .stopped:
                        GlassStatusBadge(
                            L10n.string("daily_rhythm.phone_status.state_stopped", language: language),
                            tone: .neutral,
                            compact: true
                        )
                    case .failed:
                        GlassStatusBadge(
                            L10n.string("daily_rhythm.phone_status.state_failed", language: language),
                            tone: .error,
                            compact: true
                        )
                    }
                }

                Text(L10n.string("daily_rhythm.phone_status.subtitle", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                Toggle(
                    L10n.string("daily_rhythm.phone_status.enable", language: language),
                    isOn: Binding(
                        get: { cfg.enabled },
                        set: { enabled in
                            Task { @MainActor in
                                do {
                                    try await manager.updatePhoneStatusBridgeConfig { $0.enabled = enabled }
                                    validationBanner = nil
                                } catch {
                                    statusBanner = nil
                                    validationBanner = error.localizedDescription
                                }
                            }
                        }
                    )
                )
                .font(.callout)

                Toggle(
                    L10n.string("daily_rhythm.phone_status.register_devgate", language: language),
                    isOn: Binding(
                        get: { cfg.registerWithDevgate },
                        set: { value in
                            Task { @MainActor in
                                do {
                                    try await manager.updatePhoneStatusBridgeConfig { $0.registerWithDevgate = value }
                                    validationBanner = nil
                                } catch {
                                    statusBanner = nil
                                    validationBanner = error.localizedDescription
                                }
                            }
                        }
                    )
                )
                .font(.caption)

                if case let .running(_, localURL, privateURL, warning) = state {
                    let primaryURL = privateURL ?? localURL
                    let jsonURL = primaryURL.appendingPathComponent("status.json")
                    Text(primaryURL.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let warning {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    }
                    HStack(spacing: 8) {
                        Button(L10n.string("daily_rhythm.phone_status.copy_url", language: language)) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(primaryURL.absoluteString, forType: .string)
                            statusBanner = L10n.string("daily_rhythm.phone_status.copied", language: language)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(L10n.string("daily_rhythm.phone_status.copy_json", language: language)) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(jsonURL.absoluteString, forType: .string)
                            statusBanner = L10n.string("daily_rhythm.phone_status.copied", language: language)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(L10n.string("daily_rhythm.phone_status.open_browser", language: language)) {
                            NSWorkspace.shared.open(primaryURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if case let .failed(reason) = state {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                }
            }
        }
    }

    // MARK: - Single-Window Phone Remote Control (Feature 006 Wave A)

    private func singleWindowRemoteSection(remoteManager: SingleWindowRemoteManager) -> some View {
        let _ = remoteManager.revision
        let cfg = remoteManager.configuration
        let status = remoteManager.status
        let badge = remoteWindowStatusBadge(status.phase)
        let primaryURL = status.privateURL ?? status.localURL
        let screenRecOK = viewModel.permissionsManager.snapshot.screenRecording == .granted
        let axOK = viewModel.permissionsManager.snapshot.accessibility == .granted
        let idleLabel = String(
            format: L10n.string("remote_window.idle_timeout_fmt", language: language),
            cfg.idleTimeoutMinutes
        )

        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("remote_window.title", language: language))
                        .font(.headline)
                    Spacer()
                    GlassStatusBadge(badge.title, tone: badge.tone, compact: true)
                }

                Text(L10n.string("remote_window.subtitle", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                Toggle(
                    L10n.string("remote_window.enable", language: language),
                    isOn: Binding(
                        get: { cfg.enabled },
                        set: { enabled in
                            Task { @MainActor in
                                do {
                                    try await remoteManager.setEnabled(enabled)
                                    validationBanner = nil
                                } catch {
                                    statusBanner = nil
                                    validationBanner = error.localizedDescription
                                }
                            }
                        }
                    )
                )
                .font(.callout)

                Toggle(
                    L10n.string("remote_window.register_devgate", language: language),
                    isOn: Binding(
                        get: { cfg.registerWithDevgate },
                        set: { value in
                            Task { @MainActor in
                                do {
                                    try await remoteManager.updateConfiguration { $0.registerWithDevgate = value }
                                    validationBanner = nil
                                } catch {
                                    statusBanner = nil
                                    validationBanner = error.localizedDescription
                                }
                            }
                        }
                    )
                )
                .font(.caption)

                if cfg.enabled {
                    if !screenRecOK {
                        HStack(spacing: 8) {
                            Text(L10n.string("remote_window.permission.screen_recording_missing", language: language))
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                            Spacer()
                            Button(L10n.string("onboarding.action.open_settings", language: language)) {
                                viewModel.permissionsManager.openSystemSettings(for: .screenRecording)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    if !axOK {
                        HStack(spacing: 8) {
                            Text(L10n.string("remote_window.permission.accessibility_missing", language: language))
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            Spacer()
                            Button(L10n.string("onboarding.action.open_settings", language: language)) {
                                viewModel.permissionsManager.openSystemSettings(for: .accessibility)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    if let warning = status.warning, !warning.isEmpty {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    }

                    if let primaryURL {
                        Text(primaryURL.absoluteString)
                            .font(.caption.monospaced())
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 8) {
                            Button(L10n.string("remote_window.copy_url", language: language)) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(primaryURL.absoluteString, forType: .string)
                                statusBanner = L10n.string("remote_window.copied", language: language)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(L10n.string("remote_window.open_browser", language: language)) {
                                NSWorkspace.shared.open(primaryURL)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(L10n.string("remote_window.pairing.pin_label", language: language))
                            .font(.caption)
                        let pinText: String = {
                            guard let pin = remoteManager.activePairingPIN else { return "------" }
                            return revealRemotePIN ? pin : "••••••"
                        }()
                        Text(pinText)
                            .font(.callout.monospacedDigit().weight(.semibold))
                        Spacer()
                        Button(
                            L10n.string(
                                revealRemotePIN ? "remote_window.pairing.hide" : "remote_window.pairing.reveal",
                                language: language
                            )
                        ) {
                            revealRemotePIN.toggle()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(L10n.string("remote_window.pairing.copy_pin", language: language)) {
                            if let pin = remoteManager.activePairingPIN {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(pin, forType: .string)
                                statusBanner = L10n.string("remote_window.copied", language: language)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(L10n.string("remote_window.pairing.rotate_pin", language: language)) {
                            do {
                                _ = try remoteManager.rotatePairingPIN()
                                revealRemotePIN = true
                                validationBanner = nil
                            } catch {
                                validationBanner = error.localizedDescription
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            Text(L10n.string("remote_window.quality.label", language: language))
                                .font(.caption)
                                .lineLimit(1)
                            Picker(
                                "",
                                selection: Binding(
                                    get: { cfg.qualityPreset },
                                    set: { preset in
                                        Task { @MainActor in
                                            try? await remoteManager.updateConfiguration { $0.qualityPreset = preset }
                                        }
                                    }
                                )
                            ) {
                                Text(L10n.string("remote_window.quality.auto", language: language)).tag(RemoteVideoQualityPreset.auto)
                                Text(L10n.string("remote_window.quality.crisp", language: language)).tag(RemoteVideoQualityPreset.crisp)
                                Text(L10n.string("remote_window.quality.data_saver", language: language)).tag(RemoteVideoQualityPreset.dataSaver)
                            }
                            .labelsHidden()
                            .frame(maxWidth: 160)

                            Spacer()

                            Stepper(
                                idleLabel,
                                value: Binding(
                                    get: { cfg.idleTimeoutMinutes },
                                    set: { minutes in
                                        Task { @MainActor in
                                            try? await remoteManager.updateConfiguration { $0.idleTimeoutMinutes = minutes }
                                        }
                                    }
                                ),
                                in: RemoteWindowControlConfigRecord.minIdleTimeoutMinutes...RemoteWindowControlConfigRecord.maxIdleTimeoutMinutes
                            )
                            .font(.caption)
                            .lineLimit(1)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(L10n.string("remote_window.quality.label", language: language))
                                    .font(.caption)
                                    .lineLimit(1)
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { cfg.qualityPreset },
                                        set: { preset in
                                            Task { @MainActor in
                                                try? await remoteManager.updateConfiguration { $0.qualityPreset = preset }
                                            }
                                        }
                                    )
                                ) {
                                    Text(L10n.string("remote_window.quality.auto", language: language)).tag(RemoteVideoQualityPreset.auto)
                                    Text(L10n.string("remote_window.quality.crisp", language: language)).tag(RemoteVideoQualityPreset.crisp)
                                    Text(L10n.string("remote_window.quality.data_saver", language: language)).tag(RemoteVideoQualityPreset.dataSaver)
                                }
                                .labelsHidden()
                                .frame(maxWidth: 160)
                            }
                            Stepper(
                                idleLabel,
                                value: Binding(
                                    get: { cfg.idleTimeoutMinutes },
                                    set: { minutes in
                                        Task { @MainActor in
                                            try? await remoteManager.updateConfiguration { $0.idleTimeoutMinutes = minutes }
                                        }
                                    }
                                ),
                                in: RemoteWindowControlConfigRecord.minIdleTimeoutMinutes...RemoteWindowControlConfigRecord.maxIdleTimeoutMinutes
                            )
                            .font(.caption)
                            .lineLimit(1)
                        }
                    }

                    HStack {
                        Toggle(
                            L10n.string("remote_window.allow_input", language: language),
                            isOn: Binding(
                                get: { cfg.allowInputControl },
                                set: { value in
                                    Task { @MainActor in
                                        try? await remoteManager.updateConfiguration { $0.allowInputControl = value }
                                    }
                                }
                            )
                        )
                        .font(.caption)
                        Spacer()
                        Button(L10n.string("remote_window.pairing.disconnect_revoke", language: language)) {
                            Task { @MainActor in
                                await remoteManager.disconnectAndRevoke()
                                revealRemotePIN = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ObsidianTheme.destructive(for: colorScheme))
                        .controlSize(.small)
                    }
                }
            }
        }
        .onChange(of: cfg.enabled) { _, isEnabled in
            if !isEnabled { revealRemotePIN = false }
        }
        .onChange(of: status.phase == .curfewLocked) { _, isLocked in
            if isLocked { revealRemotePIN = false }
        }
        .onDisappear {
            revealRemotePIN = false
        }
    }

    private func remoteWindowStatusBadge(_ phase: RemoteSessionPhase) -> (title: String, tone: GlassSurfaceTone) {
        switch phase {
        case .disabled:
            return (L10n.string("remote_window.status.disabled", language: language), .neutral)
        case .ready:
            return (L10n.string("remote_window.status.ready", language: language), .info)
        case .streaming:
            return (L10n.string("remote_window.status.streaming", language: language), .success)
        case .viewOnly:
            return (L10n.string("remote_window.status.view_only", language: language), .warning)
        case .paused:
            return (L10n.string("remote_window.status.paused", language: language), .warning)
        case .curfewLocked:
            return (L10n.string("remote_window.status.curfew_locked", language: language), .error)
        case .failed:
            return (L10n.string("remote_window.status.failed", language: language), .error)
        }
    }

    // MARK: - 20-20-20 Eye Care Border Section

    private func eyeCareSection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.eyecare.title", language: language))
                    .font(.headline)
                Toggle(
                    L10n.string("daily_rhythm.eyecare.enable", language: language),
                    isOn: Binding(
                        get: { manager.configuration.eyeCare202020.enabled },
                        set: { enabled in try? manager.updateEyeCareConfig { $0.enabled = enabled } }
                    )
                )
                .font(.callout)
                HStack(spacing: 12) {
                    Stepper(
                        String(format: L10n.string("daily_rhythm.eyecare.interval_fmt", language: language), manager.configuration.eyeCare202020.intervalMinutes),
                        value: Binding(
                            get: { manager.configuration.eyeCare202020.intervalMinutes },
                            set: { v in try? manager.updateEyeCareConfig { $0.intervalMinutes = v } }
                        ),
                        in: 10...90,
                        step: 5
                    )
                    Stepper(
                        String(format: L10n.string("daily_rhythm.eyecare.seconds_fmt", language: language), manager.configuration.eyeCare202020.breakSeconds),
                        value: Binding(
                            get: { manager.configuration.eyeCare202020.breakSeconds },
                            set: { v in try? manager.updateEyeCareConfig { $0.breakSeconds = v } }
                        ),
                        in: 10...60,
                        step: 5
                    )
                    Spacer()
                    Button(L10n.string("daily_rhythm.eyecare.preview", language: language)) {
                        manager.triggerEyeCareBreakPreview()
                    }
                    .buttonStyle(.bordered)
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Exercise Snacks Library Section

    private func exerciseSnacksSection(manager: DailyRhythmManager) -> some View {
        let trend = manager.sevenDayTrend()
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("daily_rhythm.snack.title", language: language))
                        .font(.headline)
                    Spacer()
                    GlassStatusBadge(
                        String(format: L10n.string("daily_rhythm.snack.today_sets_fmt", language: language), trend.todayExerciseSets),
                        tone: .success,
                        compact: true
                    )
                }
                if !trend.todayExerciseSummary.isEmpty {
                    Text(trend.todayExerciseSummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                }
                ForEach(manager.configuration.exerciseSnacks) { snack in
                    HStack {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { snack.enabled },
                                set: { enabled in try? manager.toggleExerciseSnack(id: snack.id, enabled: enabled) }
                            )
                        )
                        .labelsHidden()
                        Text(localizedSnackName(snack))
                            .font(.callout)
                        Text(snack.unit == "sec" ? "\(snack.repCount) s" : "\(snack.repCount) ×")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        Spacer()
                        Button(L10n.string("daily_rhythm.snack.plus_one", language: language)) {
                            try? manager.completeExerciseSnack(snack)
                            statusBanner = "\(localizedSnackName(snack)) +1"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button {
                            try? manager.removeExerciseSnack(id: snack.id)
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 8) {
                    TextField(L10n.string("daily_rhythm.snack.add_placeholder", language: language), text: $newSnackName)
                        .textFieldStyle(.roundedBorder)
                    Stepper("\(newSnackReps)", value: $newSnackReps, in: 1...200, step: 5)
                        .frame(width: 96)
                    Picker("", selection: $newSnackUnit) {
                        Text(L10n.string("daily_rhythm.snack.unit_reps", language: language)).tag("reps")
                        Text(L10n.string("daily_rhythm.snack.unit_sec", language: language)).tag("sec")
                    }
                    .labelsHidden()
                    .frame(width: 72)
                    Button(L10n.string("daily_rhythm.remote.add_confirm", language: language)) {
                        let trimmed = newSnackName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            validationBanner = L10n.string("daily_rhythm.snack.empty_name", language: language)
                            return
                        }
                        validationBanner = nil
                        try? manager.addExerciseSnack(name: trimmed, repCount: newSnackReps, unit: newSnackUnit)
                        newSnackName = ""
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: - Circadian Display (DELL U2725QE DDC/CI + Warm Tint)

    private func circadianDisplaySection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.display.title", language: language))
                    .font(.headline)
                Text(L10n.string("daily_rhythm.display.osd_hint", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                Toggle(
                    L10n.string("daily_rhythm.display.ddc_enabled", language: language),
                    isOn: Binding(
                        get: { manager.configuration.circadianDisplay.ddcDimmingEnabled },
                        set: { enabled in try? manager.updateCircadianDisplay { $0.ddcDimmingEnabled = enabled } }
                    )
                )
                .font(.callout)

                Toggle(
                    L10n.string("daily_rhythm.display.warm_overlay_enabled", language: language),
                    isOn: Binding(
                        get: { manager.configuration.circadianDisplay.warmOverlayEnabled },
                        set: { enabled in try? manager.updateCircadianDisplay { $0.warmOverlayEnabled = enabled } }
                    )
                )
                .font(.callout)

                HStack {
                    Text("\(L10n.string("daily_rhythm.display.target_brightness", language: language)): \(manager.configuration.circadianDisplay.targetBrightnessPercent)%")
                        .font(.caption)
                    Spacer()
                    Stepper(
                        "",
                        value: Binding(
                            get: { manager.configuration.circadianDisplay.targetBrightnessPercent },
                            set: { value in try? manager.updateCircadianDisplay { $0.targetBrightnessPercent = value } }
                        ),
                        in: 5...50,
                        step: 5
                    )
                    .labelsHidden()
                }

                HStack {
                    Button(isTestingDim
                        ? L10n.string("daily_rhythm.testing", language: language)
                        : L10n.string("daily_rhythm.display.test_button", language: language)) {
                        isTestingDim = true
                        Task { @MainActor in
                            let result = await manager.testDisplayDimming()
                            isTestingDim = false
                            statusBanner = result.message
                        }
                    }
                    .disabled(isTestingDim)
                    .buttonStyle(.bordered)
                    if let msg = manager.ddcStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    // MARK: - Sleep Audio & Local NSDR

    private func sleepAudioSection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.audio.title", language: language))
                    .font(.headline)
                Toggle(
                    L10n.string("daily_rhythm.audio.enable_pacer", language: language),
                    isOn: Binding(
                        get: { manager.configuration.audioGuide.pacerSoundEnabled },
                        set: { enabled in try? manager.updateSleepAudio { $0.pacerSoundEnabled = enabled } }
                    )
                )
                .font(.callout)

                HStack(spacing: 10) {
                    Text(L10n.string("daily_rhythm.audio.volume", language: language))
                        .font(.caption)
                    Slider(
                        value: Binding(
                            get: { manager.configuration.audioGuide.pacerVolume },
                            set: { value in try? manager.updateSleepAudio { $0.pacerVolume = min(max(0.0, value), 1.0) } }
                        ),
                        in: 0.0...1.0
                    )
                    Text("\(Int((manager.configuration.audioGuide.pacerVolume * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .frame(width: 40, alignment: .trailing)
                }

                HStack {
                    Text(manager.configuration.audioGuide.localAudioFilePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                        ?? L10n.string("daily_rhythm.audio.no_file", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                    Spacer()
                    Button(L10n.string("daily_rhythm.audio.pick_file", language: language)) {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .wav, .audio]
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url {
                            try? manager.updateSleepAudio { $0.localAudioFilePath = url.path }
                        }
                    }
                    .buttonStyle(.bordered)
                    if manager.configuration.audioGuide.localAudioFilePath != nil {
                        Button(L10n.string("daily_rhythm.audio.clear_file", language: language)) {
                            try? manager.updateSleepAudio { $0.localAudioFilePath = nil }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
    }

    // MARK: - 4 Dynamic Circadian Anchor Nudges

    private func circadianNudgesSection(manager: DailyRhythmManager) -> some View {
        let sleepBlock = manager.configuration.blocks.first { $0.enabled && $0.category == .sleep }
        let caffeineLabel = sleepBlock.map {
            DailyRhythmScheduler.formatMinutes($0.effectiveStartMinutes - manager.configuration.circadianNudges.caffeineLeadMinutes)
        }
        let warmBathLabel = sleepBlock.map {
            DailyRhythmScheduler.formatMinutes($0.effectiveStartMinutes - manager.configuration.circadianNudges.warmBathLeadMinutes)
        }
        let noNewBigTaskLabel = sleepBlock.map {
            DailyRhythmScheduler.formatMinutes(
                $0.effectiveStartMinutes - $0.windDownMinutes - manager.configuration.circadianNudges.noNewBigTaskLeadMinutes
            )
        }
        return flatCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("daily_rhythm.nudges.title", language: language))
                    .font(.headline)
                Toggle(
                    L10n.string("daily_rhythm.nudge.morningSunlight.title", language: language),
                    isOn: Binding(
                        get: { manager.configuration.circadianNudges.morningSunlightEnabled },
                        set: { v in try? manager.updateCircadianNudges { $0.morningSunlightEnabled = v } }
                    )
                )
                nudgeToggleRow(
                    title: L10n.string("daily_rhythm.nudge.caffeineCutoff.title", language: language),
                    computedTime: caffeineLabel,
                    isOn: Binding(
                        get: { manager.configuration.circadianNudges.caffeineCutoffEnabled },
                        set: { v in try? manager.updateCircadianNudges { $0.caffeineCutoffEnabled = v } }
                    )
                )
                nudgeToggleRow(
                    title: L10n.string("daily_rhythm.nudge.warmBath.title", language: language),
                    computedTime: warmBathLabel,
                    isOn: Binding(
                        get: { manager.configuration.circadianNudges.warmBathEnabled },
                        set: { v in try? manager.updateCircadianNudges { $0.warmBathEnabled = v } }
                    )
                )
                nudgeToggleRow(
                    title: L10n.string("daily_rhythm.nudge.noNewBigTask.title", language: language),
                    computedTime: noNewBigTaskLabel,
                    isOn: Binding(
                        get: { manager.configuration.circadianNudges.noNewBigTaskEnabled },
                        set: { v in try? manager.updateCircadianNudges { $0.noNewBigTaskEnabled = v } }
                    )
                )
            }
            .font(.callout)
        }
    }

    // MARK: - System Shortcuts (3 Hooks + Template Folder)

    private func shortcutsSection(manager: DailyRhythmManager) -> some View {
        let block = manager.configuration.blocks.first(where: { $0.id == selectedBlockID }) ?? manager.configuration.blocks.first
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("daily_rhythm.shortcuts.title", language: language))
                        .font(.headline)
                    Spacer()
                    Button(L10n.string("daily_rhythm.shortcuts.open_templates", language: language)) {
                        if let store = manager.store as? DailyRhythmStore {
                            let dir = store.paths.dailyRhythmDirectory.appendingPathComponent("shortcuts", isDirectory: true)
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button(L10n.string("daily_rhythm.shortcuts.refresh", language: language)) {
                        Task { @MainActor in
                            await manager.refreshInstalledShortcuts()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let block {
                    Text("\(L10n.string("daily_rhythm.editor.title", language: language)): \(block.name)")
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    ShortcutHookFieldRow(
                        label: L10n.string("daily_rhythm.shortcuts.wind_down_start", language: language),
                        noneLabel: L10n.string("daily_rhythm.shortcuts.none", language: language),
                        manualPlaceholder: L10n.string("daily_rhythm.shortcuts.manual_placeholder", language: language),
                        saveLabel: L10n.string("daily_rhythm.shortcuts.save_hook", language: language),
                        value: block.onWindDownStartShortcutName ?? "",
                        available: manager.availableShortcuts
                    ) { newName in
                        var updated = block
                        updated.onWindDownStartShortcutName = newName.isEmpty ? nil : newName
                        applyOutcome(try? manager.requestUpdateBlock(updated))
                    }
                    ShortcutHookFieldRow(
                        label: L10n.string("daily_rhythm.shortcuts.block_start", language: language),
                        noneLabel: L10n.string("daily_rhythm.shortcuts.none", language: language),
                        manualPlaceholder: L10n.string("daily_rhythm.shortcuts.manual_placeholder", language: language),
                        saveLabel: L10n.string("daily_rhythm.shortcuts.save_hook", language: language),
                        value: block.onStartShortcutName ?? "",
                        available: manager.availableShortcuts
                    ) { newName in
                        var updated = block
                        updated.onStartShortcutName = newName.isEmpty ? nil : newName
                        applyOutcome(try? manager.requestUpdateBlock(updated))
                    }
                    ShortcutHookFieldRow(
                        label: L10n.string("daily_rhythm.shortcuts.block_end", language: language),
                        noneLabel: L10n.string("daily_rhythm.shortcuts.none", language: language),
                        manualPlaceholder: L10n.string("daily_rhythm.shortcuts.manual_placeholder", language: language),
                        saveLabel: L10n.string("daily_rhythm.shortcuts.save_hook", language: language),
                        value: block.onEndShortcutName ?? "",
                        available: manager.availableShortcuts
                    ) { newName in
                        var updated = block
                        updated.onEndShortcutName = newName.isEmpty ? nil : newName
                        applyOutcome(try? manager.requestUpdateBlock(updated))
                    }
                } else {
                    Text(L10n.string("daily_rhythm.blocks.empty", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }

                HStack(spacing: 8) {
                    TextField(
                        L10n.string("daily_rhythm.shortcuts.test_placeholder", language: language),
                        text: $testShortcutName
                    )
                    .textFieldStyle(.roundedBorder)
                    Button(isTestingShortcut
                        ? L10n.string("daily_rhythm.testing", language: language)
                        : L10n.string("daily_rhythm.shortcuts.test_button", language: language)) {
                        let target = testShortcutName.isEmpty ? (block?.onStartShortcutName ?? "") : testShortcutName
                        guard !target.isEmpty else { return }
                        isTestingShortcut = true
                        Task { @MainActor in
                            let result = await manager.testShortcut(named: target)
                            isTestingShortcut = false
                            statusBanner = "\(result.shortcutName): \(result.message)"
                        }
                    }
                    .disabled(isTestingShortcut)
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: - Remote Targets

    private func remoteTargetsSection(manager: DailyRhythmManager) -> some View {
        flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("daily_rhythm.remote.title", language: language))
                        .font(.headline)
                    Spacer()
                    Button(L10n.string("daily_rhythm.remote.add_service", language: language)) {
                        showServiceForm.toggle()
                    }
                    .buttonStyle(.bordered)
                    Button(L10n.string("daily_rhythm.remote.add_app", language: language)) {
                        showAppPicker = true
                    }
                    .buttonStyle(.bordered)
                }
                if showServiceForm {
                    HStack(spacing: 8) {
                        TextField(
                            L10n.string("daily_rhythm.remote.service_label_placeholder", language: language),
                            text: $newServiceLabel
                        )
                        .textFieldStyle(.roundedBorder)
                        TextField(
                            L10n.string("daily_rhythm.remote.service_name_placeholder", language: language),
                            text: $newServiceDisplayName
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 160)
                        Button(L10n.string("daily_rhythm.remote.add_confirm", language: language)) {
                            let label = newServiceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !label.isEmpty else { return }
                            let display = newServiceDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let target = RemoteEntrypointTargetRecord(
                                kind: .userService,
                                identifier: label,
                                displayName: display.isEmpty ? label : display,
                                autoRestoreOnEnd: true
                            )
                            let outcome = try? manager.setRemoteTarget(target, add: true)
                            applyOutcome(outcome)
                            if outcome == .appliedImmediately {
                                newServiceLabel = ""
                                newServiceDisplayName = ""
                                showServiceForm = false
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Text(L10n.string("daily_rhythm.remote.offline_note", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

                if manager.configuration.remoteTargets.isEmpty {
                    Text(L10n.string("daily_rhythm.remote.empty", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                } else {
                    ForEach(manager.configuration.remoteTargets) { target in
                        HStack {
                            Text(target.displayName)
                                .font(.subheadline)
                            Text(target.identifier)
                                .font(.caption.monospaced())
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                .lineLimit(1)
                            Spacer()
                            Toggle(
                                L10n.string("daily_rhythm.remote.auto_restore", language: language),
                                isOn: Binding(
                                    get: { target.autoRestoreOnEnd },
                                    set: { enabled in
                                        try? manager.updateRemoteTargetAutoRestore(id: target.id, enabled: enabled)
                                    }
                                )
                            )
                            .font(.caption)
                            .toggleStyle(.checkbox)
                            Button {
                                applyOutcome(try? manager.setRemoteTarget(target, add: false))
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4-Layer Bedside Phone Lockdown Checklist

    private func bedsidePhoneDefenseSection(manager: DailyRhythmManager) -> some View {
        let checklist = manager.configuration.bedsidePhoneChecklist
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("daily_rhythm.phone.title", language: language))
                        .font(.headline)
                    Spacer()
                    GlassStatusBadge("\(checklist.completedCount)/5", tone: checklist.isComplete ? .success : .info)
                }

                Toggle(
                    L10n.string("daily_rhythm.phone.step1", language: language),
                    isOn: Binding(
                        get: { checklist.iCloudFocusShared },
                        set: { v in try? manager.updateBedsidePhoneChecklist { $0.iCloudFocusShared = v } }
                    )
                )
                Toggle(
                    L10n.string("daily_rhythm.phone.step2", language: language),
                    isOn: Binding(
                        get: { checklist.sleepFocusGrayscaleConfigured },
                        set: { v in try? manager.updateBedsidePhoneChecklist { $0.sleepFocusGrayscaleConfigured = v } }
                    )
                )
                Toggle(
                    L10n.string("daily_rhythm.phone.step3", language: language),
                    isOn: Binding(
                        get: { checklist.screenTimeLimitsConfigured },
                        set: { v in try? manager.updateBedsidePhoneChecklist { $0.screenTimeLimitsConfigured = v } }
                    )
                )
                Toggle(
                    L10n.string("daily_rhythm.phone.step4", language: language),
                    isOn: Binding(
                        get: { checklist.chargerOutsideBedReach },
                        set: { v in try? manager.updateBedsidePhoneChecklist { $0.chargerOutsideBedReach = v } }
                    )
                )
                Toggle(
                    L10n.string("daily_rhythm.phone.step5", language: language),
                    isOn: Binding(
                        get: { checklist.morningAutoReverseConfigured },
                        set: { v in try? manager.updateBedsidePhoneChecklist { $0.morningAutoReverseConfigured = v } }
                    )
                )

                Button(L10n.string("daily_rhythm.phone.copy_recipe", language: language)) {
                    let recipe = [
                        L10n.string("daily_rhythm.phone.step1", language: language),
                        L10n.string("daily_rhythm.phone.step2", language: language),
                        L10n.string("daily_rhythm.phone.step3", language: language),
                        L10n.string("daily_rhythm.phone.step4", language: language),
                        L10n.string("daily_rhythm.phone.step5", language: language)
                    ].joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(recipe, forType: .string)
                    statusBanner = L10n.string("daily_rhythm.phone.copied", language: language)
                }
                .buttonStyle(.bordered)
            }
            .font(.callout)
        }
    }

    // MARK: - 7-Day Trend & Preview Controls

    private func sevenDayTrendSection(manager: DailyRhythmManager) -> some View {
        let trend = manager.sevenDayTrend()
        return flatCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("daily_rhythm.trend.title", language: language))
                    .font(.headline)
                HStack(spacing: 18) {
                    VStack(alignment: .leading) {
                        Text("\(trend.compliantDays)/7").font(.title3.weight(.semibold))
                        Text(L10n.string("daily_rhythm.trend.compliant_days", language: language))
                            .font(.caption).foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                    VStack(alignment: .leading) {
                        Text("\(trend.phoneFreeBedStreak)").font(.title3.weight(.semibold))
                        Text(L10n.string("daily_rhythm.trend.phone_free_streak", language: language))
                            .font(.caption).foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                    VStack(alignment: .leading) {
                        Text("\(trend.totalEmergencyPasses)").font(.title3.weight(.semibold))
                        Text(L10n.string("daily_rhythm.trend.passes_used", language: language))
                            .font(.caption).foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                    VStack(alignment: .leading) {
                        Text("\(trend.todayExerciseSets)/\(trend.sevenDayExerciseSets)").font(.title3.weight(.semibold))
                        Text(L10n.string("daily_rhythm.trend.exercise_sets", language: language))
                            .font(.caption).foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button(L10n.string("daily_rhythm.morning.preview_btn", language: language)) {
                        manager.previewMorningMomentum()
                    }
                    .buttonStyle(.bordered)
                    Button(L10n.string("daily_rhythm.dry_run.preview_overlay_btn", language: language)) {
                        let block = manager.configuration.blocks.first(where: { $0.id == selectedBlockID }) ?? manager.configuration.blocks.first
                        manager.openDryRunOverlayPreview(for: block)
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button(L10n.string("daily_rhythm.morning.open_journals", language: language)) {
                        if let dir = (manager.store as? DailyRhythmStore)?.paths.dailyRhythmDirectory {
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func safeRecoverySection(manager: DailyRhythmManager) -> some View {
        flatCard {
            HStack {
                Text(L10n.string("daily_rhythm.master.subtitle", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                Spacer()
                Button(L10n.string("daily_rhythm.safe_recovery.button", language: language)) {
                    Task { @MainActor in
                        await manager.performSafeRecovery()
                        await viewModel.singleWindowRemoteManager?.performSafeRecovery()
                        viewModel.onPerformFocusSafeRecovery?()
                        statusBanner = L10n.string("daily_rhythm.safe_recovery.done", language: language)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Lightweight Flat Card (Zero Per-Card Offscreen Shadows for Smooth Scrolling)

    private func flatCard<Content: View>(
        tint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
        return content()
            .padding(14)
            .background(
                shape
                    .fill(ObsidianTheme.cardBackground(for: colorScheme))
                    .overlay(
                        shape.strokeBorder(
                            tint?.opacity(0.50) ?? ObsidianTheme.border(for: colorScheme),
                            lineWidth: ObsidianTheme.borderWidth
                        )
                    )
            )
    }

    // MARK: - Helpers

    private func timeRow(
        label: String,
        minutes: Int,
        onChange: @escaping @MainActor (Int) -> Void
    ) -> some View {
        let clamped = ((minutes % 1440) + 1440) % 1440
        let hour = clamped / 60
        let minute = clamped % 60
        return HStack(spacing: 8) {
            Text(label).font(.caption)
            Spacer()
            Picker("", selection: Binding(get: { hour }, set: { newHour in onChange((newHour * 60) + minute) })) {
                ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d", h)).tag(h) }
            }
            .labelsHidden()
            .frame(width: 68)
            Text(":").font(.caption.monospacedDigit())
            Picker("", selection: Binding(get: { minute }, set: { newMin in onChange((hour * 60) + newMin) })) {
                ForEach(0..<60, id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
            }
            .labelsHidden()
            .frame(width: 68)
        }
    }

    private func nudgeToggleRow(title: String, computedTime: String?, isOn: Binding<Bool>) -> some View {
        HStack {
            Toggle(title, isOn: isOn)
            Spacer()
            if let computedTime {
                Text(computedTime)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
        }
    }

    private var weekdayEntries: [(day: Int, label: String)] {
        if language == .simplifiedChinese {
            return [(2, "一"), (3, "二"), (4, "三"), (5, "四"), (6, "五"), (7, "六"), (1, "日")]
        }
        return [(2, "Mo"), (3, "Tu"), (4, "We"), (5, "Th"), (6, "Fr"), (7, "Sa"), (1, "Su")]
    }

    private func applyOutcome(_ outcome: RuleMutationOutcome?) {
        guard let outcome else { return }
        switch outcome {
        case .appliedImmediately:
            validationBanner = nil
        case .stagedForTomorrow:
            validationBanner = nil
            statusBanner = L10n.string("daily_rhythm.pending.staged_message", language: language)
        case let .rejected(errors):
            statusBanner = nil
            validationBanner = errors.map { errorDescription($0) }.joined(separator: "；")
        }
    }

    private func errorDescription(_ error: DailyRhythmValidationError) -> String {
        switch error {
        case .emptyName: return L10n.string("daily_rhythm.error.empty_name", language: language)
        case .zeroDuration: return L10n.string("daily_rhythm.error.zero_duration", language: language)
        case .fullDayLockout: return L10n.string("daily_rhythm.error.full_day", language: language)
        case .exceedsMaxDailyOverlayDuration: return L10n.string("daily_rhythm.error.max_14h", language: language)
        case .invalidWeekdays: return L10n.string("daily_rhythm.error.weekdays", language: language)
        case .invalidWindDownMinutes: return L10n.string("daily_rhythm.error.wind_down", language: language)
        case .invalidGradualPlan: return L10n.string("daily_rhythm.error.gradual", language: language)
        case .invalidShortcutName: return L10n.string("daily_rhythm.error.shortcut_name", language: language)
        case .protectedRemoteTarget: return L10n.string("daily_rhythm.error.protected_target", language: language)
        case .duplicateBlock: return L10n.string("daily_rhythm.error.duplicate_block", language: language)
        case .cannotEnableDryRunDuringLock: return L10n.string("daily_rhythm.error.dry_run_locked", language: language)
        }
    }

    private func defaultWorkStageIDs() -> [UUID] {
        viewModel.stageManager.stages.first.map { [$0.id.rawValue] } ?? []
    }

    private func iconForBlock(_ block: RhythmBlockRecord) -> String {
        if let custom = block.customSymbolName, !custom.isEmpty { return custom }
        switch block.category {
        case .sleep: return "moon.stars.fill"
        case .exercise: return "figure.run"
        case .meal: return "fork.knife"
        case .custom: return "clock.fill"
        }
    }

    private func enforcementTitle(_ level: RhythmEnforcementLevel) -> String {
        switch level {
        case .gentleReminder: return L10n.string("daily_rhythm.level.gentle", language: language)
        case .focusedBreak: return L10n.string("daily_rhythm.level.focused", language: language)
        case .strictCurfew: return L10n.string("daily_rhythm.level.strict", language: language)
        }
    }

    private func enforcementTone(_ level: RhythmEnforcementLevel) -> GlassSurfaceTone {
        switch level {
        case .gentleReminder: return .info
        case .focusedBreak: return .warning
        case .strictCurfew: return .error
        }
    }

    private func localizedSnackName(_ snack: ExerciseSnackRecord) -> String {
        guard let key = snack.builtinKey else { return snack.name }
        switch key {
        case "pushups": return L10n.string("daily_rhythm.snack.pushups", language: language)
        case "squats": return L10n.string("daily_rhythm.snack.squats", language: language)
        case "wall_sit": return L10n.string("daily_rhythm.snack.wall_sit", language: language)
        case "chin_tucks": return L10n.string("daily_rhythm.snack.chin_tucks", language: language)
        case "scapular_squeezes": return L10n.string("daily_rhythm.snack.scapular_squeezes", language: language)
        default: return snack.name
        }
    }

    private func phaseTitle(_ phase: CurfewPhase) -> String {
        switch phase {
        case .idle: return L10n.string("daily_rhythm.phase.idle", language: language)
        case .preWindDownCue: return L10n.string("daily_rhythm.phase.preWindDownCue", language: language)
        case .windDown: return L10n.string("daily_rhythm.phase.windDown", language: language)
        case .active: return L10n.string("daily_rhythm.phase.active", language: language)
        case .temporaryPass: return L10n.string("daily_rhythm.phase.temporaryPass", language: language)
        case .ended: return L10n.string("daily_rhythm.phase.ended", language: language)
        }
    }

    private func pendingEditSummary(_ edit: PendingNextDayRuleEditRecord) -> String {
        switch edit.target {
        case .masterSwitchDisabled: return L10n.string("daily_rhythm.pending.master_off", language: language)
        case let .blockUpdate(block): return block.name
        case .blockDelete: return L10n.string("daily_rhythm.pending.block_delete", language: language)
        }
    }
}

private struct BlockNameDraftRow: View {
    let label: String
    let saveLabel: String
    let value: String
    let onCommit: @MainActor (String) -> Void
    @State private var draft: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption)
            Spacer()
            TextField("", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .onSubmit { onCommit(draft.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button(saveLabel) {
                onCommit(draft.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, newValue in
            if draft != newValue { draft = newValue }
        }
    }
}

private struct ShortcutHookFieldRow: View {
    let label: String
    let noneLabel: String
    let manualPlaceholder: String
    let saveLabel: String
    let value: String
    let available: [String]
    let onCommit: @MainActor (String) -> Void
    @State private var draftName: String = ""

    var body: some View {
        HStack {
            Text(label).font(.caption)
            Spacer()
            Picker(
                "",
                selection: Binding(get: { value }, set: { newVal in
                    draftName = newVal
                    onCommit(newVal)
                })
            ) {
                Text(noneLabel).tag("")
                if !value.isEmpty && !available.contains(value) {
                    Text(value).tag(value)
                }
                ForEach(available, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 180)
            TextField(manualPlaceholder, text: $draftName)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 130)
                .onSubmit { onCommit(draftName.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button(saveLabel) {
                onCommit(draftName.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .buttonStyle(.bordered)
            .font(.caption)
        }
        .onAppear { draftName = value }
        .onChange(of: value) { _, newValue in
            if draftName != newValue { draftName = newValue }
        }
    }
}

private struct RemoteTargetPickerSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    let language: AppLanguage
    let existingBundleIDs: Set<String>
    let onPick: (CatalogApplicationEntry) -> Void
    let onCancel: () -> Void
    @State private var search: String = ""

    private var entries: [CatalogApplicationEntry] {
        let all = InstalledApplicationCatalog.shared.applications.filter {
            !RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: $0.bundleIdentifier)
                && !existingBundleIDs.contains($0.bundleIdentifier.lowercased())
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("daily_rhythm.remote.picker_title", language: language))
                .font(.headline)
            TextField(L10n.string("common.search", language: language), text: $search)
                .textFieldStyle(.roundedBorder)
            List(entries) { entry in
                Button {
                    onPick(entry)
                } label: {
                    HStack {
                        Text(entry.displayName)
                        Spacer()
                        Text(entry.bundleIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(height: 300)
            HStack {
                Spacer()
                Button(L10n.string("common.cancel", language: language), action: onCancel)
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

private struct HabitRadarDiamondView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let bodyScore: Int
    let focusScore: Int
    let visionScore: Int
    let rhythmScore: Int
    let bodyLabel: String
    let focusLabel: String
    let visionLabel: String
    let rhythmLabel: String

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            let radius = max(24, min(geo.size.width * 0.22, geo.size.height * 0.30))
            let leftGutter = max(48, center.x - radius - 10)
            let rightGutter = max(48, geo.size.width - (center.x + radius + 10))
            let accent = ObsidianTheme.primaryAccent(for: colorScheme)
            let gridColor = ObsidianTheme.border(for: colorScheme)

            ZStack {
                ForEach([0.33, 0.66, 1.0], id: \.self) { level in
                    diamondPath(center: center, top: level, right: level, bottom: level, left: level, radius: radius)
                        .stroke(gridColor.opacity(0.65), lineWidth: 1)
                }

                Path { path in
                    path.move(to: CGPoint(x: center.x, y: center.y - radius))
                    path.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                    path.move(to: CGPoint(x: center.x - radius, y: center.y))
                    path.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                }
                .stroke(gridColor.opacity(0.45), lineWidth: 1)

                let dataPath = diamondPath(
                    center: center,
                    top: max(0.06, Double(bodyScore) / 100.0),
                    right: max(0.06, Double(focusScore) / 100.0),
                    bottom: max(0.06, Double(visionScore) / 100.0),
                    left: max(0.06, Double(rhythmScore) / 100.0),
                    radius: radius
                )
                dataPath
                    .fill(accent.opacity(colorScheme == .dark ? 0.28 : 0.22))
                dataPath
                    .stroke(accent, lineWidth: 1.5)
                    .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: bodyScore + focusScore + visionScore + rhythmScore)

                axisBadge("\(bodyLabel) \(bodyScore)", position: CGPoint(x: center.x, y: center.y - radius - 16))
                axisBadge("\(visionLabel) \(visionScore)", position: CGPoint(x: center.x, y: center.y + radius + 16))

                Text("\(rhythmLabel) \(rhythmScore)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: leftGutter, alignment: .trailing)
                    .position(x: leftGutter * 0.5, y: center.y)

                Text("\(focusLabel) \(focusScore)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: rightGutter, alignment: .leading)
                    .position(x: geo.size.width - (rightGutter * 0.5), y: center.y)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bodyLabel) \(bodyScore), \(focusLabel) \(focusScore), \(visionLabel) \(visionScore), \(rhythmLabel) \(rhythmScore)")
    }

    private func diamondPath(
        center: CGPoint,
        top: Double,
        right: Double,
        bottom: Double,
        left: Double,
        radius: CGFloat
    ) -> Path {
        Path { path in
            path.move(to: CGPoint(x: center.x, y: center.y - radius * top))
            path.addLine(to: CGPoint(x: center.x + radius * right, y: center.y))
            path.addLine(to: CGPoint(x: center.x, y: center.y + radius * bottom))
            path.addLine(to: CGPoint(x: center.x - radius * left, y: center.y))
            path.closeSubpath()
        }
    }

    private func axisBadge(_ text: String, position: CGPoint) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            .lineLimit(1)
            .fixedSize()
            .position(position)
    }
}
