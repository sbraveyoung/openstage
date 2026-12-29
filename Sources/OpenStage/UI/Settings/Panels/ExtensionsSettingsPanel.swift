import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import UniformTypeIdentifiers

/// 2-tab Settings panel for declarative Ritual Packs & the open local Control Plane (CLI / Events / MCP).
public struct ExtensionsSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel

    @State private var editingPack: RitualPackRecord?
    @State private var isCreatingNewPack: Bool = false
    @State private var showAIGenerator: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    private var packs: [RitualPackRecord] {
        _ = viewModel.ritualPacksRevision
        return viewModel.ritualPackEngine?.packs ?? RitualPackRecord.builtInDefaults()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $viewModel.selectedExtensionsTab) {
                Text(L10n.string("extensions.tab.modules", language: language))
                    .tag(ExtensionsSettingsTab.modules)
                Text(L10n.string("extensions.tab.control", language: language))
                    .tag(ExtensionsSettingsTab.controlPlane)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 340)
            .padding(.horizontal, 20)
            .padding(.top, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if viewModel.selectedExtensionsTab == .modules {
                        modulesTabContent
                    } else {
                        controlPlaneTabContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .sheet(item: $editingPack) { draft in
            RitualPackEditorSheet(
                draft: draft,
                isNew: isCreatingNewPack,
                stages: viewModel.stageManager.stages,
                userActions: viewModel.userActionLibrary.allActions(),
                language: language,
                onSave: { updated in
                    do {
                        _ = try viewModel.ritualPackEngine?.upsertPack(updated)
                        viewModel.syncRitualPacksState()
                        editingPack = nil
                    } catch {
                        viewModel.errorMessage = error.localizedDescription
                    }
                },
                onCancel: {
                    editingPack = nil
                }
            )
        }
        .sheet(isPresented: $showAIGenerator) {
            RitualPackAIGeneratorSheet(
                viewModel: viewModel,
                language: language,
                onAccept: { pack in
                    do {
                        _ = try viewModel.ritualPackEngine?.upsertPack(pack)
                        viewModel.aiGeneratedPackDraft = nil
                        viewModel.aiPackGeneratorError = nil
                        viewModel.syncRitualPacksState()
                        showAIGenerator = false
                    } catch {
                        viewModel.aiPackGeneratorError = error.localizedDescription
                    }
                },
                onClose: {
                    showAIGenerator = false
                }
            )
        }
        .onAppear {
            viewModel.syncRitualPacksState()
        }
    }

    // MARK: - Modules Tab

    private var modulesTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button {
                    isCreatingNewPack = true
                    editingPack = RitualPackRecord(
                        slug: "custom-ritual",
                        name: language == .simplifiedChinese ? "新提醒模块" : "New Module",
                        detail: "",
                        symbolName: "sparkles",
                        category: .custom,
                        isBuiltIn: false,
                        enabled: true,
                        trigger: .interval(minutes: 45),
                        presentation: .floatingCard
                    )
                } label: {
                    Label(L10n.string("extensions.action.new_module", language: language), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    viewModel.aiGeneratedPackDraft = nil
                    viewModel.aiPackGeneratorError = nil
                    showAIGenerator = true
                } label: {
                    Label(L10n.string("extensions.action.ai_generate", language: language), systemImage: "sparkles")
                }
                .buttonStyle(.bordered)

                Button {
                    presentImportPanel()
                } label: {
                    Label(L10n.string("extensions.action.import", language: language), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)

                Button {
                    viewModel.onExportRitualPack?(nil)
                } label: {
                    Label(L10n.string("extensions.action.export_all", language: language), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)

                Spacer()
            }

            // Protected Core Module: Sleep Curfew
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.string("extensions.core.sleep_title", language: language))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        badgePill(
                            L10n.string("extensions.core.protected_badge", language: language),
                            tint: ObsidianTheme.warning(for: colorScheme)
                        )
                    }
                    Text(L10n.string("extensions.core.sleep_desc", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(2)
                }

                Spacer()

                Button(L10n.string("extensions.core.open_daily_rhythm", language: language)) {
                    viewModel.selectedPanel = .dailyRhythm
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)

            // Built-in & Custom Pack Cards
            VStack(spacing: 10) {
                ForEach(packs) { pack in
                    packRowCard(pack)
                }
            }
        }
    }

    private func packRowCard(_ pack: RitualPackRecord) -> some View {
        let todayCount = viewModel.ritualPackEngine?.todayCompletionCount(for: pack.id) ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: pack.symbolName)
                    .font(.title3)
                    .foregroundStyle(
                        pack.enabled
                            ? ObsidianTheme.primaryAccent(for: colorScheme)
                            : ObsidianTheme.secondaryText(for: colorScheme)
                    )
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(pack.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                        badgePill(
                            presentationLabel(pack.presentation),
                            tint: ObsidianTheme.secondaryAccent(for: colorScheme)
                        )
                        if todayCount > 0 {
                            badgePill(
                                String(format: L10n.string("extensions.badge.today_fmt", language: language), todayCount),
                                tint: ObsidianTheme.primaryAccent(for: colorScheme)
                            )
                        }
                    }

                    if !pack.detail.isEmpty {
                        Text(pack.detail)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            .lineLimit(2)
                    }

                    HStack(spacing: 8) {
                        Text(triggerSummary(pack))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        if pack.contextGuard.deferDuringMeeting {
                            badgePill(
                                L10n.string("extensions.guard.meeting_pill", language: language),
                                tint: ObsidianTheme.secondaryAccent(for: colorScheme)
                            )
                        }
                        if pack.contextGuard.deferUntilStageTransition {
                            badgePill(
                                L10n.string("extensions.guard.stage_pill", language: language),
                                tint: ObsidianTheme.primaryAccent(for: colorScheme)
                            )
                        }
                    }
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { pack.enabled },
                    set: { newValue in
                        do {
                            _ = try viewModel.ritualPackEngine?.setPackEnabled(newValue, matching: pack.id.uuidString)
                            viewModel.syncRitualPacksState()
                        } catch {
                            viewModel.errorMessage = error.localizedDescription
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            HStack(spacing: 8) {
                Button(L10n.string("extensions.action.run_now", language: language)) {
                    viewModel.onTriggerRitualPack?(pack.id.uuidString)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.string("extensions.action.edit", language: language)) {
                    isCreatingNewPack = false
                    editingPack = pack
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.string("extensions.action.export_one", language: language)) {
                    viewModel.onExportRitualPack?(pack.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if pack.isBuiltIn {
                    Button(L10n.string("extensions.action.reset", language: language)) {
                        _ = viewModel.ritualPackEngine?.resetBuiltInPack(id: pack.id)
                        viewModel.syncRitualPacksState()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                } else {
                    Button(L10n.string("extensions.action.delete", language: language)) {
                        do {
                            try viewModel.ritualPackEngine?.deletePack(id: pack.id)
                            viewModel.errorMessage = nil
                        } catch {
                            viewModel.errorMessage = error.localizedDescription
                        }
                        viewModel.syncRitualPacksState()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)
    }

    // MARK: - Control Plane & MCP Tab

    private var controlPlaneTabContent: some View {
        let engine = viewModel.ritualPackEngine
        let controlEnabled = engine?.controlPlaneEnabled ?? true
        let surfacesEnabled = engine?.externalUISurfacesEnabled ?? true
        let snippet = viewModel.mcpConfigSnippetJSON()

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("extensions.control.policies_title", language: language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))

                Toggle(isOn: Binding(
                    get: { controlEnabled },
                    set: { newValue in
                        viewModel.onControlPlanePolicyChanged?(newValue, surfacesEnabled)
                        viewModel.syncRitualPacksState()
                    }
                )) {
                    Text(L10n.string("extensions.control.enable_ipc", language: language))
                        .font(.callout)
                }

                Toggle(isOn: Binding(
                    get: { surfacesEnabled },
                    set: { newValue in
                        viewModel.onControlPlanePolicyChanged?(controlEnabled, newValue)
                        viewModel.syncRitualPacksState()
                    }
                )) {
                    Text(L10n.string("extensions.control.enable_surfaces", language: language))
                        .font(.callout)
                }
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)

            // Local Sockets Status
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.string("extensions.control.sockets_title", language: language))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    Spacer()
                    badgePill(
                        viewModel.isControlPlaneListening
                            ? L10n.string("extensions.control.status_active", language: language)
                            : L10n.string("extensions.control.status_stopped", language: language),
                        tint: viewModel.isControlPlaneListening
                            ? ObsidianTheme.primaryAccent(for: colorScheme)
                            : ObsidianTheme.secondaryText(for: colorScheme)
                    )
                }

                endpointRow(label: "CLI", path: viewModel.cliSocketPathDisplay)
                endpointRow(label: L10n.string("extensions.control.events_label", language: language), path: viewModel.eventsSocketPathDisplay)

                Text(String(
                    format: L10n.string("extensions.control.subscribers_fmt", language: language),
                    viewModel.eventSubscriberCount
                ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)

            // MCP Configuration Snippet
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.string("extensions.control.mcp_title", language: language))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    Spacer()
                    Button(L10n.string("extensions.control.copy_json", language: language)) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snippet, forType: .string)
                        viewModel.statusMessage = L10n.string("extensions.control.copied", language: language)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Text(snippet)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.wellBackground(for: colorScheme))
                    )
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)

            // Surface Preview Tests
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("extensions.control.test_title", language: language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))

                HStack(spacing: 8) {
                    Button(L10n.string("extensions.control.test_card", language: language)) {
                        viewModel.onTestExternalSurface?("card")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("extensions.control.test_rim", language: language)) {
                        viewModel.onTestExternalSurface?("rim")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(L10n.string("extensions.control.test_pacer", language: language)) {
                        viewModel.onTestExternalSurface?("pacer")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button(L10n.string("extensions.control.dismiss_all", language: language)) {
                        viewModel.onDismissExternalSurfaces?()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)

            // Recent Events Feed
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.string("extensions.control.events_title", language: language))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    Spacer()
                    Button(L10n.string("extensions.control.refresh", language: language)) {
                        viewModel.syncRitualPacksState()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    Button(L10n.string("extensions.control.clear", language: language)) {
                        viewModel.onClearControlEvents?()
                        viewModel.syncRitualPacksState()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }

                if viewModel.recentControlEvents.isEmpty {
                    Text(L10n.string("extensions.control.events_empty", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .padding(.vertical, 6)
                } else {
                    ForEach(viewModel.recentControlEvents.prefix(12)) { ev in
                        HStack(spacing: 8) {
                            badgePill(ev.type, tint: ObsidianTheme.secondaryAccent(for: colorScheme))
                            Text(ev.summary)
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                .lineLimit(1)
                            Spacer()
                            Text(String(ev.timestampISO8601.suffix(13).prefix(8)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        }
                    }
                }
            }
            .padding(14)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)
        }
    }

    // MARK: - Helpers

    private func endpointRow(label: String, path: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                .frame(width: 48, alignment: .leading)
            Text(path.isEmpty ? "—" : path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.14))
            )
    }

    private func presentationLabel(_ kind: RitualPresentationKind) -> String {
        switch kind {
        case .floatingCard:
            return L10n.string("extensions.presentation.card", language: language)
        case .rimGlow:
            return L10n.string("extensions.presentation.rim", language: language)
        case .pacerRing:
            return L10n.string("extensions.presentation.pacer", language: language)
        }
    }

    private func triggerSummary(_ pack: RitualPackRecord) -> String {
        let winStart = Self.formatMinutes(pack.activeWindowStartMinutes)
        let winEnd = Self.formatMinutes(pack.activeWindowEndMinutes)
        let triggerText: String
        switch pack.trigger {
        case let .dailyTime(minutes):
            triggerText = Self.formatMinutes(minutes)
        case let .interval(minutes):
            triggerText = String(format: L10n.string("extensions.trigger.interval_fmt", language: language), minutes)
        case let .continuousWork(minutes):
            triggerText = String(format: L10n.string("extensions.trigger.continuous_fmt", language: language), minutes)
        case .stageTransition:
            triggerText = L10n.string("extensions.trigger.stage_switch", language: language)
        case .manual:
            triggerText = L10n.string("extensions.trigger.manual", language: language)
        }
        return "\(triggerText) · \(winStart)–\(winEnd)"
    }

    private static func formatMinutes(_ minutes: Int) -> String {
        let clamped = max(0, min(1439, minutes))
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    private func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.onImportRitualPackURL?(url)
            viewModel.syncRitualPacksState()
        }
    }
}

// MARK: - Pack Editor Sheet

private struct RitualPackEditorSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @State var draft: RitualPackRecord
    let isNew: Bool
    let stages: [Stage]
    let userActions: [UserActionRecord]
    let language: AppLanguage
    let onSave: (RitualPackRecord) -> Void
    let onCancel: () -> Void

    @State private var triggerKind: String = "interval"
    @State private var triggerMinutes: Int = 45
    @State private var dailyHour: Int = 12
    @State private var dailyMinute: Int = 0
    @State private var startHour: Int = 9
    @State private var startMinute: Int = 0
    @State private var endHour: Int = 21
    @State private var endMinute: Int = 0
    @State private var pacerPhases: [PacerPhaseStepRecord] = []
    @State private var pacerCycles: Int = 8
    @State private var pacerAudioCue: Bool = true
    @State private var pacerPlacement: RitualPacerPlacement = .screenCenter
    @State private var hookShortcutName: String = ""
    @State private var validationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew
                 ? L10n.string("extensions.editor.new_title", language: language)
                 : L10n.string("extensions.editor.edit_title", language: language))
                .font(.headline)

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
            }

            Form {
                TextField(L10n.string("extensions.editor.name", language: language), text: $draft.name)
                TextField(L10n.string("extensions.editor.slug", language: language), text: $draft.slug)
                TextField(L10n.string("extensions.editor.detail", language: language), text: $draft.detail)
                TextField(L10n.string("extensions.editor.symbol", language: language), text: $draft.symbolName)

                LabeledContent(L10n.string("extensions.editor.trigger", language: language)) {
                    Picker("", selection: $triggerKind) {
                        Text(L10n.string("extensions.trigger.kind_interval", language: language)).tag("interval")
                        Text(L10n.string("extensions.trigger.kind_daily", language: language)).tag("dailyTime")
                        Text(L10n.string("extensions.trigger.kind_continuous", language: language)).tag("continuousWork")
                        Text(L10n.string("extensions.trigger.stage_switch", language: language)).tag("stageTransition")
                        Text(L10n.string("extensions.trigger.manual", language: language)).tag("manual")
                    }
                    .labelsHidden()
                }

                if triggerKind == "interval" || triggerKind == "continuousWork" {
                    Stepper(value: $triggerMinutes, in: 5...(triggerKind == "interval" ? 720 : 240), step: 5) {
                        Text(String(
                            format: L10n.string(
                                triggerKind == "continuousWork"
                                    ? "extensions.trigger.continuous_fmt"
                                    : "extensions.trigger.interval_fmt",
                                language: language
                            ),
                            triggerMinutes
                        ))
                    }
                    .onChange(of: triggerKind) { _, newValue in
                        if newValue == "continuousWork" && triggerMinutes > 240 {
                            triggerMinutes = 240
                        }
                    }
                } else if triggerKind == "dailyTime" {
                    HStack {
                        Stepper(String(format: "%02d:%02d", dailyHour, dailyMinute), value: $dailyHour, in: 0...23)
                        Stepper("", value: $dailyMinute, in: 0...55, step: 5)
                            .labelsHidden()
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Stepper(String(format: "%02d:%02d", startHour, startMinute), value: $startHour, in: 0...23)
                            .monospacedDigit()
                        Stepper("", value: $startMinute, in: 0...59, step: 5)
                            .labelsHidden()
                        Text("–")
                        Stepper(String(format: "%02d:%02d", endHour, endMinute), value: $endHour, in: 0...23)
                            .monospacedDigit()
                        Stepper("", value: $endMinute, in: 0...59, step: 5)
                            .labelsHidden()
                    }
                }

                LabeledContent(L10n.string("extensions.editor.presentation", language: language)) {
                    Picker("", selection: $draft.presentation) {
                        Text(L10n.string("extensions.presentation.card", language: language)).tag(RitualPresentationKind.floatingCard)
                        Text(L10n.string("extensions.presentation.rim", language: language)).tag(RitualPresentationKind.rimGlow)
                        Text(L10n.string("extensions.presentation.pacer", language: language)).tag(RitualPresentationKind.pacerRing)
                    }
                    .labelsHidden()
                }

                if draft.presentation == .rimGlow {
                    LabeledContent(L10n.string("extensions.editor.rim_tone", language: language)) {
                        Picker("", selection: $draft.rimTone) {
                            Text(L10n.string("extensions.tone.accent", language: language)).tag(RitualRimTone.accent)
                            Text(L10n.string("extensions.tone.warm", language: language)).tag(RitualRimTone.warm)
                            Text(L10n.string("extensions.tone.calm", language: language)).tag(RitualRimTone.calm)
                            Text(L10n.string("extensions.tone.alert", language: language)).tag(RitualRimTone.warning)
                        }
                        .labelsHidden()
                    }
                    Stepper("\(draft.rimDurationSeconds)s", value: $draft.rimDurationSeconds, in: 3...120)
                }

                if draft.presentation == .pacerRing {
                    Section(L10n.string("extensions.editor.pacer_section", language: language)) {
                        LabeledContent(L10n.string("extensions.editor.pacer_placement", language: language)) {
                            Picker("", selection: $pacerPlacement) {
                                Text(L10n.string("extensions.pacer.placement_cursor", language: language)).tag(RitualPacerPlacement.followCursor)
                                Text(L10n.string("extensions.pacer.placement_center", language: language)).tag(RitualPacerPlacement.screenCenter)
                            }
                            .labelsHidden()
                        }
                        Stepper(value: $pacerCycles, in: RitualPacerConfigRecord.minCycles...RitualPacerConfigRecord.maxCycles) {
                            Text(String(format: L10n.string("extensions.editor.pacer_cycles_fmt", language: language), pacerCycles))
                        }
                        Toggle(L10n.string("extensions.editor.pacer_audio", language: language), isOn: $pacerAudioCue)

                        ForEach($pacerPhases) { $phase in
                            HStack(spacing: 6) {
                                TextField(L10n.string("extensions.editor.phase_label", language: language), text: $phase.label)
                                    .frame(minWidth: 72)
                                Picker("", selection: $phase.kind) {
                                    Text(phaseKindLabel(.contract)).tag(PacerPhaseKind.contract)
                                    Text(phaseKindLabel(.hold)).tag(PacerPhaseKind.hold)
                                    Text(phaseKindLabel(.relax)).tag(PacerPhaseKind.relax)
                                    Text(phaseKindLabel(.inhale)).tag(PacerPhaseKind.inhale)
                                    Text(phaseKindLabel(.exhale)).tag(PacerPhaseKind.exhale)
                                    Text(phaseKindLabel(.move)).tag(PacerPhaseKind.move)
                                }
                                .labelsHidden()
                                .frame(width: 96)
                                Stepper("\(phase.durationSeconds)s", value: $phase.durationSeconds, in: 1...120)
                                    .monospacedDigit()
                                if pacerPhases.count > 1 {
                                    Button {
                                        let removeID = phase.id
                                        pacerPhases.removeAll { $0.id == removeID }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }

                        if pacerPhases.count < RitualPacerConfigRecord.maxPhases {
                            Button(L10n.string("extensions.editor.add_phase", language: language)) {
                                pacerPhases.append(
                                    PacerPhaseStepRecord(
                                        label: language == .simplifiedChinese ? "放松" : "Relax",
                                        kind: .relax,
                                        durationSeconds: 5
                                    )
                                )
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                        }
                    }
                }

                Section(L10n.string("extensions.editor.hook_section", language: language)) {
                    LabeledContent(L10n.string("extensions.editor.hook_kind", language: language)) {
                        Picker("", selection: $draft.actionHook.kind) {
                            Text(L10n.string("extensions.editor.hook_none", language: language)).tag(RitualActionHookKind.none)
                            Text(L10n.string("extensions.editor.hook_stage", language: language)).tag(RitualActionHookKind.switchStage)
                            Text(L10n.string("extensions.editor.hook_shortcut", language: language)).tag(RitualActionHookKind.runShortcut)
                            Text(L10n.string("extensions.editor.hook_action", language: language)).tag(RitualActionHookKind.runUserAction)
                        }
                        .labelsHidden()
                    }

                    if draft.actionHook.kind == .switchStage && !stages.isEmpty {
                        LabeledContent(L10n.string("extensions.editor.hook_stage", language: language)) {
                            Picker("", selection: Binding<UUID?>(
                                get: { draft.actionHook.stageID ?? stages.first?.id.rawValue },
                                set: { draft.actionHook.stageID = $0 }
                            )) {
                                ForEach(stages) { stage in
                                    Text(stage.name).tag(Optional(stage.id.rawValue))
                                }
                            }
                            .labelsHidden()
                        }
                    } else if draft.actionHook.kind == .runShortcut {
                        TextField(L10n.string("extensions.editor.hook_shortcut_name", language: language), text: $hookShortcutName)
                    } else if draft.actionHook.kind == .runUserAction && !userActions.isEmpty {
                        LabeledContent(L10n.string("extensions.editor.hook_action", language: language)) {
                            Picker("", selection: Binding<UUID?>(
                                get: { draft.actionHook.userActionID ?? userActions.first?.id },
                                set: { draft.actionHook.userActionID = $0 }
                            )) {
                                ForEach(userActions, id: \.id) { action in
                                    Text(action.name).tag(Optional(action.id))
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }

                Toggle(L10n.string("extensions.guard.meeting_toggle", language: language), isOn: $draft.contextGuard.deferDuringMeeting)
                Toggle(L10n.string("extensions.guard.stage_toggle", language: language), isOn: $draft.contextGuard.deferUntilStageTransition)

                if !stages.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("extensions.guard.scoped_stages", language: language))
                            .font(.caption)
                        ForEach(stages) { stage in
                            Toggle(stage.name, isOn: Binding(
                                get: { draft.contextGuard.scopedStageIDs.contains(stage.id.rawValue) },
                                set: { included in
                                    if included {
                                        if !draft.contextGuard.scopedStageIDs.contains(stage.id.rawValue) {
                                            draft.contextGuard.scopedStageIDs.append(stage.id.rawValue)
                                        }
                                    } else {
                                        draft.contextGuard.scopedStageIDs.removeAll { $0 == stage.id.rawValue }
                                    }
                                }
                            ))
                            .controlSize(.small)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 360)

            HStack {
                Spacer()
                Button(L10n.string("common.cancel", language: language)) {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button(L10n.string("common.save", language: language)) {
                    var updated = draft
                    switch triggerKind {
                    case "dailyTime":
                        updated.trigger = .dailyTime(minutesFromMidnight: dailyHour * 60 + dailyMinute)
                    case "continuousWork":
                        updated.trigger = .continuousWork(minutes: triggerMinutes)
                    case "stageTransition":
                        updated.trigger = .stageTransition
                    case "manual":
                        updated.trigger = .manual
                    default:
                        updated.trigger = .interval(minutes: triggerMinutes)
                    }
                    updated.activeWindowStartMinutes = startHour * 60 + startMinute
                    updated.activeWindowEndMinutes = endHour * 60 + endMinute
                    if updated.presentation == .pacerRing {
                        let resolvedPhases = pacerPhases.isEmpty ? [
                            PacerPhaseStepRecord(label: language == .simplifiedChinese ? "收缩" : "Contract", kind: .contract, durationSeconds: 5),
                            PacerPhaseStepRecord(label: language == .simplifiedChinese ? "放松" : "Relax", kind: .relax, durationSeconds: 5)
                        ] : pacerPhases
                        updated.pacer = RitualPacerConfigRecord(
                            phases: resolvedPhases,
                            cycles: pacerCycles,
                            enableAudioCue: pacerAudioCue,
                            placement: pacerPlacement
                        )
                    }
                    switch updated.actionHook.kind {
                    case .none:
                        updated.actionHook = .none
                    case .switchStage:
                        updated.actionHook.stageID = updated.actionHook.stageID ?? stages.first?.id.rawValue
                        updated.actionHook.shortcutName = nil
                        updated.actionHook.userActionID = nil
                    case .runShortcut:
                        updated.actionHook.shortcutName = hookShortcutName
                        updated.actionHook.stageID = nil
                        updated.actionHook.userActionID = nil
                    case .runUserAction:
                        updated.actionHook.userActionID = updated.actionHook.userActionID ?? userActions.first?.id
                        updated.actionHook.stageID = nil
                        updated.actionHook.shortcutName = nil
                    }
                    do {
                        let validated = try updated.validated()
                        onSave(validated)
                    } catch {
                        validationError = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear {
            startHour = draft.activeWindowStartMinutes / 60
            startMinute = draft.activeWindowStartMinutes % 60
            endHour = draft.activeWindowEndMinutes / 60
            endMinute = draft.activeWindowEndMinutes % 60
            if let existing = draft.pacer, !existing.phases.isEmpty {
                pacerPhases = existing.phases
                pacerCycles = existing.cycles
                pacerAudioCue = existing.enableAudioCue
                pacerPlacement = existing.placement
            } else {
                pacerPhases = [
                    PacerPhaseStepRecord(label: language == .simplifiedChinese ? "收缩" : "Contract", kind: .contract, durationSeconds: 5),
                    PacerPhaseStepRecord(label: language == .simplifiedChinese ? "放松" : "Relax", kind: .relax, durationSeconds: 5)
                ]
                pacerCycles = 8
                pacerAudioCue = true
                pacerPlacement = (draft.id == RitualPackRecord.kegelPacerID || draft.slug == "kegel-pacer") ? .followCursor : .screenCenter
            }
            hookShortcutName = draft.actionHook.shortcutName ?? ""
            switch draft.trigger {
            case let .dailyTime(mins):
                triggerKind = "dailyTime"
                dailyHour = mins / 60
                dailyMinute = mins % 60
            case let .interval(mins):
                triggerKind = "interval"
                triggerMinutes = mins
            case let .continuousWork(mins):
                triggerKind = "continuousWork"
                triggerMinutes = mins
            case .stageTransition:
                triggerKind = "stageTransition"
            case .manual:
                triggerKind = "manual"
            }
        }
    }

    private func phaseKindLabel(_ kind: PacerPhaseKind) -> String {
        switch kind {
        case .contract: return L10n.string("extensions.editor.phase_contract", language: language)
        case .hold: return L10n.string("extensions.editor.phase_hold", language: language)
        case .relax: return L10n.string("extensions.editor.phase_relax", language: language)
        case .inhale: return L10n.string("extensions.editor.phase_inhale", language: language)
        case .exhale: return L10n.string("extensions.editor.phase_exhale", language: language)
        case .move: return L10n.string("extensions.editor.phase_move", language: language)
        }
    }
}

// MARK: - AI Pack Generator Sheet

private struct RitualPackAIGeneratorSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: SettingsViewModel
    let language: AppLanguage
    let onAccept: (RitualPackRecord) -> Void
    let onClose: () -> Void

    @State private var promptText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("extensions.ai.title", language: language))
                .font(.headline)

            TextField(
                L10n.string("extensions.ai.placeholder", language: language),
                text: $promptText,
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(3...5)

            if let err = viewModel.aiPackGeneratorError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
            }

            if let draft = viewModel.aiGeneratedPackDraft {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: draft.symbolName)
                            .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                        Text(draft.name)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(viewModel.aiPackGeneratorUsedAI
                             ? "AI"
                             : L10n.string("extensions.ai.source_template", language: language))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.secondaryAccent(for: colorScheme))
                    }
                    if !draft.detail.isEmpty {
                        Text(draft.detail)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                }
                .padding(12)
                .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius)
            }

            HStack {
                Button(L10n.string("common.close", language: language)) {
                    onClose()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    Task {
                        await viewModel.onGenerateRitualPackWithAI?(promptText)
                    }
                } label: {
                    if viewModel.isGeneratingAIPack {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L10n.string("extensions.ai.generate", language: language))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isGeneratingAIPack || promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let draft = viewModel.aiGeneratedPackDraft {
                    Button(L10n.string("extensions.ai.add", language: language)) {
                        onAccept(draft)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}
