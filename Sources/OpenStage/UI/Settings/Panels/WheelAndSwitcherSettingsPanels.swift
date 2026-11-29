@preconcurrency import Carbon.HIToolbox
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

public struct SnapWheelSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var newOuterSectorLabel: String = ""
    @State private var newOuterTargetChoice: SnapWheelOuterTargetChoice = .snapZone(.maximize)

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let config = viewModel.snapWheelConfigStore.configuration
        let enabledUserActions = viewModel.userActionLibrary.enabledActions()

        Form {
            Section(L10n.string("settings.snap_wheel.appearance_section", language: language)) {
                LabeledContent(L10n.string("settings.snap_wheel.style", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { config.stylePreset },
                            set: { viewModel.updateSnapWheelSettings(stylePreset: $0) }
                        )
                    ) {
                        Text(L10n.string("settings.snap_wheel.style.glass", language: language))
                            .tag(SnapWheelStylePreset.glass)
                        Text(L10n.string("settings.snap_wheel.style.classic", language: language))
                            .tag(SnapWheelStylePreset.classic)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                Toggle(
                    L10n.string("settings.snap_wheel.custom_colors_enabled", language: language, fallback: "Custom Ring HEX Colors"),
                    isOn: Binding(
                        get: { config.customPalette != nil },
                        set: { enabled in
                            if enabled {
                                viewModel.updateSnapWheelSettings(customPalette: SnapWheelCustomPalette())
                            } else {
                                viewModel.updateSnapWheelSettings(clearCustomPalette: true)
                            }
                        }
                    )
                )

                if let palette = config.customPalette {
                    HStack(spacing: 10) {
                        TextField(
                            L10n.string("settings.snap_wheel.hex_inner", language: language, fallback: "Inner #HEX"),
                            text: Binding(
                                get: { palette.innerRingHex },
                                set: {
                                    var updated = palette
                                    updated.innerRingHex = $0
                                    viewModel.updateSnapWheelSettings(customPalette: updated)
                                }
                            )
                        )
                        TextField(
                            L10n.string("settings.snap_wheel.hex_outer", language: language, fallback: "Outer #HEX"),
                            text: Binding(
                                get: { palette.outerRingHex },
                                set: {
                                    var updated = palette
                                    updated.outerRingHex = $0
                                    viewModel.updateSnapWheelSettings(customPalette: updated)
                                }
                            )
                        )
                        TextField(
                            L10n.string("settings.snap_wheel.hex_accent", language: language, fallback: "Accent #HEX"),
                            text: Binding(
                                get: { palette.accentHighlightHex },
                                set: {
                                    var updated = palette
                                    updated.accentHighlightHex = $0
                                    viewModel.updateSnapWheelSettings(customPalette: updated)
                                }
                            )
                        )
                    }
                    .font(.caption.monospaced())
                }
            }

            Section(L10n.string("settings.snap_wheel.triggers_section", language: language)) {
                LabeledContent(L10n.string("settings.snap_wheel.trigger_mode", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { config.triggerMode },
                            set: { viewModel.updateSnapWheelSettings(triggerMode: $0) }
                        )
                    ) {
                        Text(L10n.string("settings.snap_wheel.trigger_mode.toggle", language: language))
                            .tag(SnapWheelTriggerMode.toggle)
                        Text(L10n.string("settings.snap_wheel.trigger_mode.hold", language: language))
                            .tag(SnapWheelTriggerMode.hold)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                Text(L10n.string("settings.snap_wheel.trigger_mode_hint", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(
                    L10n.string("settings.snap_wheel.trigger.four_finger_tap", language: language),
                    isOn: Binding(
                        get: { viewModel.isTrackpadGestureSnapWheelEnabled(.fourFingerTap) },
                        set: { viewModel.setTrackpadGestureSnapWheel(.fourFingerTap, enabled: $0) }
                    )
                )

                Toggle(
                    L10n.string("settings.snap_wheel.trigger.five_finger_tap", language: language),
                    isOn: Binding(
                        get: { viewModel.isTrackpadGestureSnapWheelEnabled(.fiveFingerTap) },
                        set: { viewModel.setTrackpadGestureSnapWheel(.fiveFingerTap, enabled: $0) }
                    )
                )

                Toggle(
                    L10n.string("settings.snap_wheel.trigger.middle_click", language: language),
                    isOn: Binding(
                        get: { config.middleClickTriggerEnabled },
                        set: { viewModel.updateSnapWheelSettings(middleClickEnabled: $0) }
                    )
                )

                Toggle(
                    L10n.string("settings.snap_wheel.trigger.ctrl_opt_right_click", language: language),
                    isOn: Binding(
                        get: { config.ctrlOptRightClickTriggerEnabled },
                        set: { viewModel.updateSnapWheelSettings(ctrlOptRightClickEnabled: $0) }
                    )
                )

                Text(L10n.string("settings.snap_wheel.trigger_hint", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(Array(config.triggers.enumerated()), id: \.element.id) { index, trigger in
                    HStack(spacing: 8) {
                        Toggle(
                            trigger.kind.rawValue,
                            isOn: Binding(
                                get: { trigger.isEnabled },
                                set: { enabled in
                                    var updated = config.triggers
                                    updated[index].isEnabled = enabled
                                    viewModel.updateSnapWheelSettings(triggers: updated)
                                }
                            )
                        )
                        Toggle(
                            L10n.string("settings.snap_wheel.trigger.titlebar_only", language: language, fallback: "Title Bar Only"),
                            isOn: Binding(
                                get: { trigger.titleBarOnly },
                                set: { val in
                                    var updated = config.triggers
                                    updated[index].titleBarOnly = val
                                    viewModel.updateSnapWheelSettings(triggers: updated)
                                }
                            )
                        )
                        .toggleStyle(.checkbox)
                        Toggle(
                            L10n.string("settings.snap_wheel.trigger.block_click", language: language, fallback: "Block Click"),
                            isOn: Binding(
                                get: { trigger.blockDefaultClick },
                                set: { val in
                                    var updated = config.triggers
                                    updated[index].blockDefaultClick = val
                                    viewModel.updateSnapWheelSettings(triggers: updated)
                                }
                            )
                        )
                        .toggleStyle(.checkbox)
                        Button(role: .destructive) {
                            var updated = config.triggers
                            updated.remove(at: index)
                            viewModel.updateSnapWheelSettings(triggers: updated)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                Button(L10n.string("settings.snap_wheel.trigger.add_custom", language: language, fallback: "Add Custom Mouse Trigger")) {
                    var updated = config.triggers
                    updated.append(SnapWheelTriggerSpec(kind: .extraMouseButton, buttonNumber: 3, titleBarOnly: false, activationDelayMs: 0, blockDefaultClick: true))
                    viewModel.updateSnapWheelSettings(triggers: updated)
                }
                .controlSize(.small)
            }

            Section(L10n.string("settings.snap_wheel.behavior_section", language: language)) {
                LabeledContent(L10n.string("settings.snap_wheel.haptic_strength", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { config.hapticStrength },
                            set: { newStrength in
                                viewModel.updateSnapWheelSettings(hapticStrength: newStrength)
                                switch newStrength {
                                case .off:
                                    break
                                case .subtle, .medium:
                                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                case .strong:
                                    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                                }
                            }
                        )
                    ) {
                        Text(L10n.string("settings.snap_wheel.haptic.off", language: language))
                            .tag(SnapWheelHapticStrength.off)
                        Text(L10n.string("settings.snap_wheel.haptic.subtle", language: language))
                            .tag(SnapWheelHapticStrength.subtle)
                        Text(L10n.string("settings.snap_wheel.haptic.medium", language: language))
                            .tag(SnapWheelHapticStrength.medium)
                        Text(L10n.string("settings.snap_wheel.haptic.strong", language: language))
                            .tag(SnapWheelHapticStrength.strong)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                let maxInnerRadius = min(140.0, max(48.0, Double(config.outerRingRadius) - 8.0))
                let minOuterRadius = max(100.0, Double(config.innerRingRadius) + 8.0)

                Stepper(
                    "\(L10n.string("settings.snap_wheel.dead_zone_radius", language: language, fallback: "Center Dead Zone")): \(Int(config.deadZoneRadius)) pt",
                    value: Binding(
                        get: { Double(config.deadZoneRadius) },
                        set: { viewModel.updateSnapWheelSettings(deadZoneRadius: CGFloat($0)) }
                    ),
                    in: 14...max(18, Double(config.innerRingRadius) - 8),
                    step: 2
                )

                Stepper(
                    "\(L10n.string("settings.snap_wheel.inner_radius", language: language)): \(Int(config.innerRingRadius)) pt",
                    value: Binding(
                        get: { Double(config.innerRingRadius) },
                        set: { viewModel.updateSnapWheelSettings(innerRingRadius: CGFloat($0)) }
                    ),
                    in: 44...maxInnerRadius,
                    step: 4
                )

                Stepper(
                    "\(L10n.string("settings.snap_wheel.outer_radius", language: language)): \(Int(config.outerRingRadius)) pt",
                    value: Binding(
                        get: { Double(config.outerRingRadius) },
                        set: { viewModel.updateSnapWheelSettings(outerRingRadius: CGFloat($0)) }
                    ),
                    in: minOuterRadius...260,
                    step: 8
                )

                Stepper(
                    "\(L10n.string("settings.snap_wheel.submenu_band_width", language: language, fallback: "Submenu Ring Width")): \(Int(config.submenuBandWidth)) pt",
                    value: Binding(
                        get: { Double(config.submenuBandWidth) },
                        set: { viewModel.updateSnapWheelSettings(submenuBandWidth: CGFloat($0)) }
                    ),
                    in: 36...120,
                    step: 4
                )

                Stepper(
                    "\(L10n.string("settings.snap_wheel.dwell_ms", language: language)): \(config.antiMisfireDwellMilliseconds) ms",
                    value: Binding(
                        get: { config.antiMisfireDwellMilliseconds },
                        set: { viewModel.updateSnapWheelSettings(antiMisfireDwellMs: $0) }
                    ),
                    in: 20...400,
                    step: 10
                )

                HStack(spacing: 12) {
                    Button(L10n.string("settings.snap_wheel.open_editor", language: language)) {
                        viewModel.refreshSnapWheelEditor()
                        _ = viewModel.snapWheelEditorPresenter.present(viewModel: viewModel.snapWheelEditorViewModel)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(L10n.string("settings.snap_wheel.preview_wheel", language: language)) {
                        viewModel.callbacks.onShowSnapWheelPreview?()
                    }
                }
            }

            Section(
                String(
                    format: L10n.string("settings.snap_wheel.inner_sectors_section", language: language),
                    config.sectors.count
                )
            ) {
                ForEach(config.sectors) { sector in
                    HStack {
                        Text(sector.localizedLabel(language: language))
                        Spacer()
                        Text(
                            String(
                                format: L10n.string("settings.snap_wheel.sector_summary", language: language),
                                L10n.localizedTitle(for: sector.action, language: language),
                                sector.subItems.count
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section(
                String(
                    format: L10n.string("settings.snap_wheel.outer_sectors_section", language: language),
                    config.outerSectors.count
                )
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(
                        L10n.string("settings.snap_wheel.outer_sector_label", language: language),
                        text: $newOuterSectorLabel
                    )

                    LabeledContent(L10n.string("settings.snap_wheel.outer_sector_target", language: language)) {
                        Picker("", selection: $newOuterTargetChoice) {
                            ForEach(SnapZone.allCases, id: \.self) { zone in
                                Text(L10n.localizedTitle(for: zone, language: language))
                                    .tag(SnapWheelOuterTargetChoice.snapZone(zone))
                            }
                            ForEach(enabledUserActions, id: \.id) { action in
                                Text("\(L10n.string("settings.snap_wheel.user_action_prefix", language: language)): \(action.name)")
                                    .tag(SnapWheelOuterTargetChoice.userAction(id: action.id, name: action.name))
                            }
                            ForEach([ShortcutAction.retileStage, .toggleStagesBar, .showSwitcher, .openAIStaging], id: \.self) { shortcut in
                                Text(L10n.localizedTitle(for: shortcut, language: language))
                                    .tag(SnapWheelOuterTargetChoice.shortcut(shortcut))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }

                    Button(L10n.string("settings.snap_wheel.add_outer_sector", language: language)) {
                        let target = newOuterTargetChoice.target
                        let trimmed = newOuterSectorLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let resolvedLabel = trimmed.isEmpty ? L10n.localizedTitle(for: target, language: language) : trimmed
                        let newSector = SnapWheelSector(
                            orderIndex: config.outerSectors.count,
                            label: resolvedLabel,
                            iconName: target.defaultSymbolName,
                            action: target
                        )
                        var updated = config.outerSectors
                        updated.append(newSector)
                        viewModel.updateSnapWheelSettings(outerSectors: updated)
                        newOuterSectorLabel = ""
                    }
                }

                if config.outerSectors.isEmpty {
                    Text(L10n.string("settings.snap_wheel.outer_sectors_empty", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(config.outerSectors.enumerated()), id: \.element.id) { index, sector in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sector.localizedLabel(language: language))
                                    .font(.headline)
                                Text(
                                    String(
                                        format: L10n.string("settings.snap_wheel.sector_summary", language: language),
                                        L10n.localizedTitle(for: sector.action, language: language),
                                        sector.subItems.count
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                moveOuterSector(at: index, delta: -1, current: config.outerSectors)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(index == 0)

                            Button {
                                moveOuterSector(at: index, delta: 1, current: config.outerSectors)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(index >= config.outerSectors.count - 1)

                            Button(L10n.string("common.delete", language: language), role: .destructive) {
                                let updated = config.outerSectors.filter { $0.id != sector.id }
                                viewModel.updateSnapWheelSettings(outerSectors: updated)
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
    }

    private func moveOuterSector(at index: Int, delta: Int, current: [SnapWheelSector]) {
        let targetIndex = index + delta
        guard targetIndex >= 0, targetIndex < current.count, targetIndex != index else { return }
        var updated = current
        let item = updated.remove(at: index)
        updated.insert(item, at: targetIndex)
        viewModel.updateSnapWheelSettings(outerSectors: updated)
    }
}

private enum SnapWheelOuterTargetChoice: Hashable {
    case snapZone(SnapZone)
    case shortcut(ShortcutAction)
    case userAction(id: UUID, name: String)

    var target: SnapWheelActionTarget {
        switch self {
        case let .snapZone(zone): return .snapZone(zone)
        case let .shortcut(action): return .shortcut(action)
        case let .userAction(id, name): return .userAction(actionID: id, label: name)
        }
    }
}

public struct SwitcherSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let cmdTabSuppressed = viewModel.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward)
        Form {
            Section(L10n.string("settings.switcher.interception_section", language: language)) {
                Toggle(
                    L10n.string("settings.switcher.intercept_hotkeys", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherInterceptionEnabled },
                        set: { viewModel.setSwitcherInterceptionEnabled($0) }
                    )
                )

                LabeledContent(L10n.string("settings.switcher.trigger_shortcut", language: language)) {
                    HStack(spacing: 8) {
                        KeyRecorderView(
                            combo: Binding(
                                get: { viewModel.shortcutBinding(for: .showSwitcher) },
                                set: { newCombo in
                                    viewModel.setShortcutBinding(newCombo, for: .showSwitcher)
                                    viewModel.callbacks.onSwitcherPreferencesChanged?()
                                }
                            ),
                            language: language,
                            useGlassBackground: false,
                            onConflictCheck: { candidate in
                                viewModel.hotkeyRouter.conflictDescription(for: candidate, excluding: .showSwitcher)
                            },
                            onRecordingStateChanged: { isRecording in
                                viewModel.setRecordingSwitcherShortcut(isRecording)
                            }
                        )
                        .frame(width: 150, height: 28)

                        Button(L10n.string("settings.switcher.preset_cmd_tab", language: language)) {
                            viewModel.applySwitcherTriggerPreset(
                                ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.command])
                            )
                        }
                        .controlSize(.small)

                        Button(L10n.string("settings.switcher.preset_ctrl_tab", language: language)) {
                            viewModel.applySwitcherTriggerPreset(
                                ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control])
                            )
                        }
                        .controlSize(.small)

                        Button(L10n.string("settings.switcher.preset_opt_tab", language: language)) {
                            viewModel.applySwitcherTriggerPreset(
                                ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.option])
                            )
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent(L10n.string("settings.switcher.app_windows_shortcut", language: language)) {
                    HStack(spacing: 8) {
                        KeyRecorderView(
                            combo: Binding(
                                get: { viewModel.shortcutBinding(for: .showAppWindowsSwitcher) },
                                set: { newCombo in
                                    viewModel.setShortcutBinding(newCombo, for: .showAppWindowsSwitcher)
                                    viewModel.callbacks.onSwitcherPreferencesChanged?()
                                }
                            ),
                            language: language,
                            useGlassBackground: false,
                            onConflictCheck: { candidate in
                                viewModel.hotkeyRouter.conflictDescription(for: candidate, excluding: .showAppWindowsSwitcher)
                            },
                            onRecordingStateChanged: { isRecording in
                                viewModel.setRecordingShortcut(isRecording, for: .showAppWindowsSwitcher)
                            }
                        )
                        .frame(width: 150, height: 28)

                        let resolvedCycle = viewModel.hotkeyRouter.resolvedSystemWindowCycleShortcut()
                        GlassStatusBadge(
                            resolvedCycle.isEnabledInSystem
                                ? resolvedCycle.displayLabel()
                                : L10n.string("settings.switcher.system_cycle_disabled", language: language, fallback: "System Off"),
                            tone: resolvedCycle.isEnabledInSystem ? .neutral : .warning,
                            compact: true
                        )
                    }
                }

                LabeledContent(L10n.string("settings.switcher.system_cmd_tab_status", language: language)) {
                    GlassStatusBadge(
                        cmdTabSuppressed
                            ? L10n.string("settings.switcher.cmd_tab_intercepted", language: language)
                            : L10n.string("settings.switcher.cmd_tab_restored", language: language),
                        tone: cmdTabSuppressed ? .info : .success,
                        compact: true
                    )
                }
            }

            Section(L10n.string("settings.switcher.layout_section", language: language)) {
                LabeledContent(L10n.string("settings.switcher.layout_mode", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.switcherLayoutMode },
                            set: { viewModel.setSwitcherLayoutMode($0) }
                        )
                    ) {
                        Text(L10n.string("settings.switcher.layout_grid", language: language))
                            .tag(SwitcherLayoutMode.grid)
                        Text(L10n.string("settings.switcher.layout_list", language: language))
                            .tag(SwitcherLayoutMode.list)
                        Text(L10n.string("settings.switcher.layout_list_preview", language: language, fallback: "List + Preview"))
                            .tag(SwitcherLayoutMode.listPreview)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                LabeledContent(L10n.string("settings.switcher.grouping_mode", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.switcherGroupingMode },
                            set: { viewModel.setSwitcherGroupingMode($0) }
                        )
                    ) {
                        Text(L10n.string("switcher.group.stages", language: language))
                            .tag(SwitcherGroupingMode.byStage)
                        Text(L10n.string("switcher.group.apps", language: language))
                            .tag(SwitcherGroupingMode.byApp)
                        Text(L10n.string("switcher.group.displays", language: language))
                            .tag(SwitcherGroupingMode.byDisplay)
                        Text(L10n.string("switcher.group.all", language: language))
                            .tag(SwitcherGroupingMode.ungrouped)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                LabeledContent(L10n.string("settings.switcher.sort_order", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.switcherSortOrder },
                            set: { viewModel.setSwitcherSortOrder($0) }
                        )
                    ) {
                        Text(L10n.string("settings.switcher.sort.mru", language: language))
                            .tag(SwitcherSortOrder.mru)
                        Text(L10n.string("settings.switcher.sort.stage_order", language: language))
                            .tag(SwitcherSortOrder.stageOrder)
                        Text(L10n.string("settings.switcher.sort.app_name", language: language))
                            .tag(SwitcherSortOrder.appName)
                        Text(L10n.string("settings.switcher.sort.window_title", language: language))
                            .tag(SwitcherSortOrder.windowTitle)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                Stepper(
                    "\(L10n.string("settings.switcher.grid_columns", language: language)): \(viewModel.preferencesStore.switcherGridColumns)",
                    value: Binding(
                        get: { viewModel.preferencesStore.switcherGridColumns },
                        set: { viewModel.setSwitcherGridColumns($0) }
                    ),
                    in: 1...8
                )

                LabeledContent(L10n.string("settings.switcher.background_tint", language: language)) {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { viewModel.preferencesStore.switcherBackgroundTint },
                                set: { viewModel.setSwitcherBackgroundTint($0) }
                            ),
                            in: 0...1
                        )
                        .frame(maxWidth: 180)
                        Text("\(Int((viewModel.preferencesStore.switcherBackgroundTint * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                LabeledContent(L10n.string("settings.switcher.scope", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.switcherDefaultScope },
                            set: { viewModel.preferencesStore.switcherDefaultScope = $0 }
                        )
                    ) {
                        Text(L10n.string("settings.switcher.scope.all_windows", language: language))
                            .tag(SwitcherDefaultScope.allWindows)
                        Text(L10n.string("settings.switcher.scope.active_app", language: language))
                            .tag(SwitcherDefaultScope.activeApp)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }

                Toggle(
                    L10n.string("settings.switcher.keep_open_after_release", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherKeepOpenAfterRelease },
                        set: { viewModel.setSwitcherKeepOpenAfterRelease($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.switcher.enable_thumbnails", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherEnableLiveThumbnails },
                        set: { viewModel.setSwitcherEnableLiveThumbnails($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.switcher.include_minimized", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherIncludeMinimized },
                        set: { viewModel.setSwitcherIncludeMinimized($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.switcher.current_display_only", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherCurrentDisplayOnly },
                        set: { viewModel.setSwitcherCurrentDisplayOnly($0) }
                    )
                )

                Toggle(
                    L10n.string("settings.switcher.visible_spaces_only", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.switcherVisibleSpacesOnly },
                        set: { viewModel.setSwitcherVisibleSpacesOnly($0) }
                    )
                )

                Button(L10n.string("settings.switcher.preview_switcher", language: language)) {
                    viewModel.callbacks.onShowSwitcherPreview?()
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
    }
}
