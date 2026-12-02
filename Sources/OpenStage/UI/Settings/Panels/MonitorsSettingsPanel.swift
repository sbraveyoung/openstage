import OpenStagePersistence
import OpenStageSystem
import SwiftUI

public struct MonitorsSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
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
                Button(L10n.string("settings.monitors.identify_button", language: language)) {
                    viewModel.callbacks.onIdentifyDisplays?()
                }
                .buttonStyle(.borderedProminent)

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
