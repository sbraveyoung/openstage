import OpenStagePersistence
import OpenStageSystem
import SwiftUI

public struct MonitorsSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable public var viewModel: SettingsViewModel
    @State private var nicknameDrafts: [String: String] = [:]
    @State private var isConfirmingForgetAll: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let monitors = viewModel.monitorManager.connectedMonitors()
        let defaultRule = viewModel.displaySpacingConfig.defaultRule()
        let spacingOverrides = viewModel.displaySpacingConfig.allRuleOverrides()
        let disconnectedDisplays = viewModel.continuityCoordinator.disconnectedKnownDisplays()
        let staleReminders = viewModel.continuityCoordinator.pending7DayDisconnectedReminders

        Form {
            if !staleReminders.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "display.trianglebadge.exclamationmark")
                                .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                            Text(L10n.string("monitors.reminder.title", language: language))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button(L10n.string("monitors.reminder.keep", language: language)) {
                                viewModel.keepDisconnectedDisplayReminder(
                                    displayKeys: staleReminders.map(\.displayKey)
                                )
                            }
                            .controlSize(.small)
                        }
                        Text(L10n.string("monitors.reminder.subtitle", language: language))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.string("settings.monitors.connected_section", language: language)) {
                HStack(spacing: 10) {
                    Button(L10n.string("settings.monitors.identify_button", language: language)) {
                        viewModel.callbacks.onIdentifyDisplays?()
                    }
                    .buttonStyle(.borderedProminent)

                    Button(L10n.string("display_control.refresh", language: language)) {
                        Task { @MainActor in
                            await viewModel.refreshExternalDisplays()
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isProbingExternalDisplays)

                    Button(L10n.string("display_control.save_arrangement", language: language)) {
                        viewModel.saveCurrentDisplayArrangement()
                    }
                    .buttonStyle(.bordered)

                    if viewModel.isProbingExternalDisplays {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.string("display_control.probing", language: language))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if monitors.isEmpty {
                    Text(L10n.string("settings.monitors.empty", language: language))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(monitors) { monitor in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("\(monitor.index). \(monitor.displayName)")
                                    .font(.headline)
                                if monitor.isMain {
                                    GlassStatusBadge(
                                        L10n.string("settings.monitors.badge_main", language: language),
                                        tone: .info,
                                        compact: true
                                    )
                                }
                                if monitor.isBuiltIn {
                                    GlassStatusBadge(
                                        L10n.string("settings.monitors.badge_built_in", language: language),
                                        tone: .neutral,
                                        compact: true
                                    )
                                }
                                Spacer()
                                Text("\(Int(monitor.frame.width))×\(Int(monitor.frame.height)) @\(Int(monitor.backingScaleFactor))x")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }

                            Text("\(L10n.string("settings.monitors.key_prefix", language: language)): \(monitor.stableKey)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)

                            HStack {
                                TextField(
                                    L10n.string("settings.monitors.nickname_placeholder", language: language),
                                    text: Binding(
                                        get: { nicknameDrafts[monitor.stableKey] ?? (monitor.nickname ?? "") },
                                        set: { nicknameDrafts[monitor.stableKey] = $0 }
                                    )
                                )
                                Button(L10n.string("common.save", language: language)) {
                                    let value = nicknameDrafts[monitor.stableKey] ?? monitor.nickname
                                    viewModel.setMonitorNickname(value, forStableKey: monitor.stableKey)
                                }
                            }

                            LabeledContent(L10n.string("settings.monitors.mode_override", language: language)) {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { viewModel.preferencesStore.displayModeOverrides[monitor.stableKey] },
                                        set: { viewModel.setDisplayModeOverride($0, forStableKey: monitor.stableKey) }
                                    )
                                ) {
                                    Text(L10n.string("settings.monitors.mode_use_default", language: language)).tag(DefaultWindowMode?.none)
                                    ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                                        Text(modeDisplayName(mode)).tag(Optional(mode))
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: 220)
                            }

                            HStack(spacing: 16) {
                                Toggle(
                                    L10n.string("settings.monitors.exclude_display", language: language, fallback: "Exclude Display"),
                                    isOn: Binding(
                                        get: { viewModel.preferencesStore.excludedDisplayKeys.contains(monitor.stableKey) },
                                        set: { excluded in
                                            var keys = viewModel.preferencesStore.excludedDisplayKeys
                                            if excluded { keys.insert(monitor.stableKey) } else { keys.remove(monitor.stableKey) }
                                            viewModel.preferencesStore.excludedDisplayKeys = keys
                                            viewModel.monitorManager.setExcluded(excluded, forDisplayKey: monitor.stableKey)
                                            viewModel.syncFromLiveStores()
                                        }
                                    )
                                )
                                Toggle(
                                    L10n.string("settings.monitors.pin_display", language: language, fallback: "Pin Display Across Stages"),
                                    isOn: Binding(
                                        get: { viewModel.preferencesStore.pinnedDisplayKeys.contains(monitor.stableKey) },
                                        set: { pinned in
                                            var keys = viewModel.preferencesStore.pinnedDisplayKeys
                                            if pinned { keys.insert(monitor.stableKey) } else { keys.remove(monitor.stableKey) }
                                            viewModel.preferencesStore.pinnedDisplayKeys = keys
                                            viewModel.monitorManager.setPinned(pinned, forDisplayKey: monitor.stableKey)
                                            viewModel.syncFromLiveStores()
                                        }
                                    )
                                )
                            }
                            .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            externalDisplayControlSection(monitors: monitors)

            Section(L10n.string("settings.monitors.default_spacing_section", language: language)) {
                spacingEditor(
                    rule: defaultRule,
                    onUpdate: { viewModel.setDefaultDisplaySpacing($0) }
                )
            }

            Section(L10n.string("settings.monitors.override_spacing_section", language: language)) {
                if monitors.isEmpty {
                    Text(L10n.string("settings.monitors.empty", language: language))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(monitors) { monitor in
                        let activeOverride = spacingOverrides[monitor.stableKey]
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(
                                "\(monitor.index). \(monitor.displayName)",
                                isOn: Binding(
                                    get: { activeOverride != nil },
                                    set: { enabled in
                                        if enabled {
                                            viewModel.setDisplaySpacingOverride(defaultRule, forStableKey: monitor.stableKey)
                                        } else {
                                            viewModel.setDisplaySpacingOverride(nil, forStableKey: monitor.stableKey)
                                        }
                                    }
                                )
                            )

                            if let overrideRule = activeOverride {
                                spacingEditor(
                                    rule: overrideRule,
                                    onUpdate: { viewModel.setDisplaySpacingOverride($0, forStableKey: monitor.stableKey) }
                                )
                                .padding(.leading, 12)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section {
                if disconnectedDisplays.isEmpty {
                    Text(L10n.string("monitors.not_connected.empty", language: language))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(disconnectedDisplays) { record in
                        let disconnectedSince = record.disconnectedAt ?? record.lastSeenAt
                        let elapsedSeconds = max(0, Date().timeIntervalSince(disconnectedSince))
                        let daysDisconnected = Int(elapsedSeconds / 86_400)
                        let heldCount = viewModel.continuityCoordinator.heldWindowCount(forDisplayKey: record.displayKey)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.displayName)
                                    .font(.headline)
                                Text(
                                    String(
                                        format: L10n.string("monitors.not_connected.meta_format", language: language),
                                        daysDisconnected,
                                        heldCount
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(L10n.string("monitors.not_connected.forget", language: language), role: .destructive) {
                                viewModel.forgetDisconnectedDisplay(displayKey: record.displayKey)
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HStack {
                    Text(L10n.string("settings.monitors.not_connected_section", language: language))
                    Spacer()
                    if !disconnectedDisplays.isEmpty {
                        Button(L10n.string("monitors.not_connected.forget_all", language: language), role: .destructive) {
                            isConfirmingForgetAll = true
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .confirmationDialog(
            L10n.string("monitors.not_connected.forget_all_confirm_title", language: language),
            isPresented: $isConfirmingForgetAll,
            titleVisibility: .visible
        ) {
            Button(L10n.string("monitors.not_connected.forget_all_confirm_action", language: language), role: .destructive) {
                viewModel.forgetAllDisconnectedDisplays()
            }
            Button(L10n.string("common.cancel", language: language), role: .cancel) {}
        } message: {
            Text(L10n.string("monitors.not_connected.forget_all_confirm_message", language: language))
        }
    }

    // MARK: - External Display Control Section (Feature 005 Wave 2)

    @ViewBuilder
    private func externalDisplayControlSection(monitors: [MonitorSnapshot]) -> some View {
        Section(L10n.string("display_control.section_title", language: language)) {
            if let warning = viewModel.displayControlWarningMessage, !warning.isEmpty {
                GlassBanner(tone: .warning, message: warning)
            }

            if let pending = viewModel.pendingDisplayModeRevertToken {
                let countdown = String(
                    format: L10n.string("display_control.revert.countdown_fmt", language: language),
                    viewModel.pendingDisplayModeRevertSeconds
                )
                let keepLabel = L10n.string("display_control.revert.confirm", language: language)
                let revertLabel = L10n.string("display_control.revert.revert_now", language: language)

                GlassBanner(
                    tone: .warning,
                    iconName: "display",
                    message: "\(L10n.string("display_control.revert.title", language: language)) \(pending.appliedMode.label) · \(countdown)"
                ) {
                    HStack(spacing: 8) {
                        Button(revertLabel) {
                            viewModel.revertPendingDisplayResolution()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel(revertLabel)

                        Button(keepLabel) {
                            viewModel.confirmPendingDisplayResolution()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityLabel(keepLabel)
                    }
                }
                .animation(
                    ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion),
                    value: viewModel.pendingDisplayModeRevertSeconds
                )
            }

            Toggle(
                L10n.string("display_control.native_key_takeover", language: language),
                isOn: Binding(
                    get: { viewModel.displayControlConfig.nativeKeyTakeoverEnabled },
                    set: { viewModel.setDisplayControlNativeKeyTakeover($0) }
                )
            )

            Toggle(
                L10n.string("display_control.restore_layout_on_reconnect", language: language),
                isOn: Binding(
                    get: { viewModel.displayControlConfig.restoreLayoutOnReconnect },
                    set: { viewModel.setDisplayControlRestoreLayoutOnReconnect($0) }
                )
            )

            ForEach(monitors) { monitor in
                monitorDisplayControlCard(monitor: monitor)
            }
        }
    }

    public static func shouldShowFallbackNotice(
        isBuiltIn: Bool,
        ddcSupported: Bool,
        isProbing: Bool,
        ddcStatusReason: String?
    ) -> Bool {
        guard !isBuiltIn, !ddcSupported else { return false }
        if isProbing && ddcStatusReason == nil {
            return false
        }
        return true
    }

    public static func resolvedResolutionPickerState(
        availableModes: [DisplayResolutionPresetRecord],
        currentMode: DisplayResolutionPresetRecord?
    ) -> (modes: [DisplayResolutionPresetRecord], selectedID: String?) {
        var seenIDs = Set<String>()
        var deduplicated: [DisplayResolutionPresetRecord] = []
        for mode in availableModes where seenIDs.insert(mode.id).inserted {
            deduplicated.append(mode)
        }
        guard let currentMode else {
            return (deduplicated, deduplicated.first?.id)
        }
        if let matched = deduplicated.first(where: { $0.id == currentMode.id }) {
            return (deduplicated, matched.id)
        }
        let combined = [currentMode] + deduplicated
        return (combined, currentMode.id)
    }

    @ViewBuilder
    private func monitorDisplayControlCard(monitor: MonitorSnapshot) -> some View {
        let state = viewModel.displayControlState(forDisplayKey: monitor.stableKey)
        let dimPercent = Int((state.softwareDimOpacity * 100.0).rounded())
        let isInitialProbe = !monitor.isBuiltIn
            && !state.ddcSupported
            && viewModel.isProbingExternalDisplays
            && state.ddcStatusReason == nil
        let showFallbackNotice = Self.shouldShowFallbackNotice(
            isBuiltIn: monitor.isBuiltIn,
            ddcSupported: state.ddcSupported,
            isProbing: viewModel.isProbingExternalDisplays,
            ddcStatusReason: state.ddcStatusReason
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(monitor.index). \(monitor.displayName)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if !monitor.isBuiltIn {
                    if isInitialProbe {
                        GlassStatusBadge(
                            L10n.string("display_control.probing", language: language),
                            tone: .info,
                            compact: true
                        )
                    } else {
                        GlassStatusBadge(
                            L10n.string(
                                state.ddcSupported
                                    ? "display_control.badge.ddc_ready"
                                    : "display_control.badge.software_fallback",
                                language: language
                            ),
                            tone: state.ddcSupported ? .success : .neutral,
                            compact: true
                        )
                    }
                }
            }

            if showFallbackNotice {
                Text(L10n.string("display_control.fallback_notice", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !monitor.isBuiltIn && state.ddcSupported {
                LabeledContent(L10n.string("display_control.brightness", language: language)) {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(state.brightness) },
                                set: { viewModel.setDisplayControlBrightness(Int($0.rounded()), forDisplayKey: monitor.stableKey) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        .frame(maxWidth: 200)
                        .accessibilityLabel(L10n.string("display_control.brightness", language: language))
                        Text("\(state.brightness)%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                LabeledContent(L10n.string("display_control.contrast", language: language)) {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(state.contrast) },
                                set: { viewModel.setDisplayControlContrast(Int($0.rounded()), forDisplayKey: monitor.stableKey) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        .frame(maxWidth: 200)
                        .accessibilityLabel(L10n.string("display_control.contrast", language: language))
                        Text("\(state.contrast)%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                LabeledContent(L10n.string("display_control.volume", language: language)) {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(state.volume) },
                                set: { viewModel.setDisplayControlVolume(Int($0.rounded()), forDisplayKey: monitor.stableKey) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        .frame(maxWidth: 200)
                        .accessibilityLabel(L10n.string("display_control.volume", language: language))
                        Text(state.volume == 0
                            ? L10n.string("display_control.muted", language: language)
                            : "\(state.volume)%")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 38, alignment: .trailing)
                    }
                }

                LabeledContent(L10n.string("display_control.input_source", language: language)) {
                    Picker(
                        "",
                        selection: Binding<DisplayInputSourcePreset?>(
                            get: { state.inputSource },
                            set: { chosen in
                                guard let chosen else { return }
                                viewModel.setDisplayControlInputSource(chosen, forDisplayKey: monitor.stableKey)
                            }
                        )
                    ) {
                        if state.inputSource == nil {
                            Text("—").tag(DisplayInputSourcePreset?.none)
                        }
                        ForEach(DisplayInputSourcePreset.allCases) { preset in
                            Text(L10n.string(preset.localizationKey, language: language)).tag(Optional(preset))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }

            LabeledContent(L10n.string("display_control.warm_preset", language: language)) {
                Picker(
                    "",
                    selection: Binding(
                        get: { state.warmPreset },
                        set: { viewModel.setDisplayControlWarmPreset($0, forDisplayKey: monitor.stableKey) }
                    )
                ) {
                    ForEach(DisplayWarmPreset.allCases) { preset in
                        Text(L10n.string(preset.localizationKey, language: language)).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            LabeledContent(L10n.string("display_control.software_dimming", language: language)) {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { state.softwareDimOpacity },
                            set: { viewModel.setDisplayControlSoftwareDim($0, forDisplayKey: monitor.stableKey) }
                        ),
                        in: 0...PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity,
                        step: 0.01
                    )
                    .frame(maxWidth: 200)
                    .accessibilityLabel(L10n.string("display_control.software_dimming", language: language))
                    Text("\(dimPercent)%")
                        .font(.caption.monospacedDigit())
                        .frame(width: 38, alignment: .trailing)
                }
            }

            let resolutionPicker = Self.resolvedResolutionPickerState(
                availableModes: state.availableModes,
                currentMode: state.currentMode
            )
            if !resolutionPicker.modes.isEmpty, let selectedID = resolutionPicker.selectedID {
                LabeledContent(L10n.string("display_control.resolution", language: language)) {
                    Picker(
                        "",
                        selection: Binding<String>(
                            get: { selectedID },
                            set: { chosenID in
                                guard chosenID != selectedID,
                                      let chosen = resolutionPicker.modes.first(where: { $0.id == chosenID }) else {
                                    return
                                }
                                viewModel.selectDisplayControlResolution(chosen, forDisplayKey: monitor.stableKey)
                            }
                        )
                    ) {
                        ForEach(resolutionPicker.modes) { mode in
                            Text(mode.label).tag(mode.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }
        }
        .glassCard(padding: 12)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func spacingEditor(
        rule: DisplaySpacingRule,
        onUpdate: @escaping (DisplaySpacingRule) -> Void
    ) -> some View {
        Stepper(
            "\(L10n.string("settings.monitors.inner_gap", language: language)): \(Int(rule.innerGap)) pt",
            value: Binding(
                get: { Double(rule.innerGap) },
                set: { newGap in
                    onUpdate(DisplaySpacingRule(outerInsets: rule.outerInsets, innerGap: CGFloat(newGap)))
                }
            ),
            in: 0...48,
            step: 2
        )
        insetStepper(title: L10n.string("settings.monitors.inset_top", language: language), value: rule.outerInsets.top) { top in
            let insets = rule.outerInsets
            onUpdate(
                DisplaySpacingRule(
                    outerInsets: DisplayEdgeInsets(top: top, left: insets.left, bottom: insets.bottom, right: insets.right),
                    innerGap: rule.innerGap
                )
            )
        }
        insetStepper(title: L10n.string("settings.monitors.inset_left", language: language), value: rule.outerInsets.left) { left in
            let insets = rule.outerInsets
            onUpdate(
                DisplaySpacingRule(
                    outerInsets: DisplayEdgeInsets(top: insets.top, left: left, bottom: insets.bottom, right: insets.right),
                    innerGap: rule.innerGap
                )
            )
        }
        insetStepper(title: L10n.string("settings.monitors.inset_bottom", language: language), value: rule.outerInsets.bottom) { bottom in
            let insets = rule.outerInsets
            onUpdate(
                DisplaySpacingRule(
                    outerInsets: DisplayEdgeInsets(top: insets.top, left: insets.left, bottom: bottom, right: insets.right),
                    innerGap: rule.innerGap
                )
            )
        }
        insetStepper(title: L10n.string("settings.monitors.inset_right", language: language), value: rule.outerInsets.right) { right in
            let insets = rule.outerInsets
            onUpdate(
                DisplaySpacingRule(
                    outerInsets: DisplayEdgeInsets(top: insets.top, left: insets.left, bottom: insets.bottom, right: right),
                    innerGap: rule.innerGap
                )
            )
        }
    }

    private func modeDisplayName(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native: return L10n.string("mode.native", language: language)
        case .bentoBox: return L10n.string("mode.bento_box", language: language)
        case .tabbedLayout: return L10n.string("mode.tabstack", language: language)
        }
    }

    private func insetStepper(
        title: String,
        value: CGFloat,
        onChange: @escaping (CGFloat) -> Void
    ) -> some View {
        Stepper(
            "\(title): \(Int(value)) pt",
            value: Binding(
                get: { Double(value) },
                set: { onChange(CGFloat($0)) }
            ),
            in: 0...64,
            step: 2
        )
    }
}
