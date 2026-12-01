@preconcurrency import Carbon.HIToolbox
import OpenStageSystem
import SwiftUI

public struct ShortcutsSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var filterText: String = ""
    @State private var customPresetName: String = ""
    @State private var expandedCategories: Set<ShortcutActionCategory> = [.stages, .snap]
    @State private var trackConflictMessage: String?

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let preset = viewModel.activeShortcutPreset
        let magic = viewModel.magicKeyConfiguration

        Form {
            Section(L10n.string("settings.shortcuts.preset_section", language: language)) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(BuiltInShortcutPresetKind.allCases, id: \.self) { kind in
                        Button(localizedPresetName(kind)) {
                            viewModel.applyBuiltInShortcutPreset(kind)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                }

                LabeledContent(L10n.string("settings.shortcuts.keyboard_flavor", language: language, fallback: "Keyboard Preset Layout")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { preset.keyboardFlavor },
                            set: { viewModel.setShortcutKeyboardFlavor($0) }
                        )
                    ) {
                        Text(L10n.string("settings.shortcuts.flavor.standard", language: language, fallback: "Standard (ANSI)")).tag(ShortcutKeyboardFlavor.standard)
                        Text(L10n.string("settings.shortcuts.flavor.european", language: language, fallback: "European (ISO)")).tag(ShortcutKeyboardFlavor.european)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                Toggle(
                    L10n.string("settings.shortcuts.superkey_enable", language: language),
                    isOn: Binding(
                        get: { preset.superkey.isEnabled },
                        set: { enabled in
                            var config = preset.superkey
                            config.isEnabled = enabled
                            viewModel.updateSuperkeyConfig(config)
                        }
                    )
                )

                LabeledContent(L10n.string("settings.shortcuts.superkey_preset", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { preset.superkey.preset },
                            set: { newPreset in
                                var config = preset.superkey
                                config.preset = newPreset
                                viewModel.updateSuperkeyConfig(config)
                            }
                        )
                    ) {
                        ForEach(ShortcutSuperkeyPreset.allCases, id: \.self) { item in
                            Text(localizedSuperkeyPreset(item)).tag(item)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                LabeledContent(L10n.string("settings.shortcuts.superkey_tap_fallback", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { preset.superkey.tapFallbackAction },
                            set: { newAction in
                                var config = preset.superkey
                                config.tapFallbackAction = newAction
                                viewModel.updateSuperkeyConfig(config)
                            }
                        )
                    ) {
                        Text(L10n.string("common.none", language: language)).tag(ShortcutAction?.none)
                        ForEach(ShortcutAction.allCases, id: \.self) { action in
                            Text(localizedActionTitle(action)).tag(Optional(action))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
            }

            Section(L10n.string("settings.shortcuts.custom_presets_section", language: language)) {
                HStack(spacing: 8) {
                    TextField(
                        L10n.string("settings.shortcuts.custom_preset_placeholder", language: language),
                        text: $customPresetName
                    )
                    Button(L10n.string("settings.shortcuts.save_custom_preset", language: language)) {
                        viewModel.saveCurrentShortcutPresetAsCustom(name: customPresetName)
                        customPresetName = ""
                    }
                    .disabled(customPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if viewModel.customShortcutPresets.isEmpty {
                    Text(L10n.string("settings.shortcuts.custom_presets_empty", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.customShortcutPresets) { custom in
                        HStack {
                            Text(custom.name)
                                .font(.headline)
                            Spacer()
                            Button(L10n.string("common.apply", language: language)) {
                                viewModel.applyCustomShortcutPreset(id: custom.id)
                            }
                            .controlSize(.small)
                            Button(L10n.string("common.delete", language: language), role: .destructive) {
                                viewModel.deleteCustomShortcutPreset(id: custom.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section(L10n.string("settings.shortcuts.magic_key_section", language: language)) {
                Toggle(
                    L10n.string("settings.shortcuts.magic_key_enable", language: language),
                    isOn: Binding(
                        get: { magic.isEnabled },
                        set: { enabled in
                            var updated = viewModel.magicKeyConfiguration
                            updated.isEnabled = enabled
                            viewModel.updateMagicKeyConfiguration(updated)
                        }
                    )
                )

                LabeledContent(L10n.string("settings.shortcuts.magic_key_double_tap_mod", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { DoubleTapModifierChoice(modifiers: magic.doubleTapModifiers) },
                            set: { choice in
                                var updated = viewModel.magicKeyConfiguration
                                updated.doubleTapModifiers = choice.modifiers
                                viewModel.updateMagicKeyConfiguration(updated)
                            }
                        )
                    ) {
                        Text(L10n.string("common.none", language: language)).tag(DoubleTapModifierChoice.none)
                        Text(L10n.string("settings.shortcuts.modifier.command", language: language)).tag(DoubleTapModifierChoice.command)
                        Text(L10n.string("settings.shortcuts.modifier.option", language: language)).tag(DoubleTapModifierChoice.option)
                        Text(L10n.string("settings.shortcuts.modifier.control", language: language)).tag(DoubleTapModifierChoice.control)
                        Text(L10n.string("settings.shortcuts.modifier.shift", language: language)).tag(DoubleTapModifierChoice.shift)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }

                LabeledContent(L10n.string("settings.shortcuts.magic_key_double_tap_action", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { magic.doubleTapAction },
                            set: { action in
                                var updated = viewModel.magicKeyConfiguration
                                updated.doubleTapAction = action
                                viewModel.updateMagicKeyConfiguration(updated)
                            }
                        )
                    ) {
                        Text(L10n.string("common.none", language: language)).tag(ShortcutAction?.none)
                        ForEach(ShortcutAction.allCases, id: \.self) { action in
                            Text(localizedActionTitle(action)).tag(Optional(action))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                Slider(
                    value: Binding(
                        get: { magic.doubleTapWindow },
                        set: { newWindow in
                            var updated = viewModel.magicKeyConfiguration
                            updated.doubleTapWindow = newWindow
                            viewModel.updateMagicKeyConfiguration(updated)
                        }
                    ),
                    in: 0.15...0.60,
                    step: 0.02
                ) {
                    Text(
                        String(
                            format: "%@: %.2f s",
                            L10n.string("settings.shortcuts.magic_key_double_tap_window", language: language),
                            magic.doubleTapWindow
                        )
                    )
                }

                LabeledContent(L10n.string("settings.shortcuts.magic_key_hyper_key", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { magic.hyperKeyCode },
                            set: { code in
                                var updated = viewModel.magicKeyConfiguration
                                updated.hyperKeyCode = code
                                viewModel.updateMagicKeyConfiguration(updated)
                            }
                        )
                    ) {
                        Text(L10n.string("common.none", language: language)).tag(UInt16?.none)
                        Text(L10n.string("settings.shortcuts.hyper_caps_lock", language: language)).tag(Optional(UInt16(kVK_CapsLock)))
                        Text("F18").tag(Optional(UInt16(kVK_F18)))
                        Text("F19").tag(Optional(UInt16(kVK_F19)))
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }

            Section(L10n.string("settings.shortcuts.symbolic_guard_section", language: language)) {
                let suppressed = viewModel.symbolicHotKeyGuard.suppressedIDs.sorted { $0.rawValue < $1.rawValue }
                LabeledContent(L10n.string("settings.shortcuts.event_tap_running", language: language)) {
                    let eventTapActive = viewModel.hotkeyRouter.isEventTapRunning
                    GlassStatusBadge(
                        L10n.string(
                            eventTapActive
                                ? "settings.shortcuts.status_active"
                                : "settings.shortcuts.status_inactive",
                            language: language
                        ),
                        tone: eventTapActive ? .success : .warning,
                        compact: true
                    )
                }
                LabeledContent(L10n.string("settings.shortcuts.suppressed_symbolic", language: language)) {
                    Text(
                        suppressed.isEmpty
                            ? L10n.string("common.none", language: language)
                            : suppressed.map { "\($0.rawValue)" }.joined(separator: ", ")
                    )
                    .font(.caption.monospaced())
                }
            }

            Section(L10n.string("settings.shortcuts.bindings_section", language: language)) {
                TextField(L10n.string("common.search", language: language), text: $filterText)

                if let trackConflictMessage, !trackConflictMessage.isEmpty {
                    GlassBanner(tone: .warning, message: trackConflictMessage, cornerRadius: 8)
                }

                HStack(spacing: 8) {
                    Text(L10n.string("settings.shortcuts.track.action", language: language, fallback: "Action"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(L10n.string("settings.shortcuts.track.keyboard", language: language, fallback: "Keyboard"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 150, alignment: .center)
                    Text(L10n.string("settings.shortcuts.track.mouse", language: language, fallback: "Mouse"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 140, alignment: .center)
                    Text(L10n.string("settings.shortcuts.track.trackpad", language: language, fallback: "Trackpad"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 160, alignment: .center)
                }

                let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
                ForEach(ShortcutActionCategory.allCases, id: \.self) { category in
                    let actions = ShortcutAction.allCases.filter { action in
                        guard action.category == category else { return false }
                        guard !trimmed.isEmpty else { return true }
                        let title = localizedActionTitle(action)
                        return title.localizedCaseInsensitiveContains(trimmed)
                            || action.displayTitle.localizedCaseInsensitiveContains(trimmed)
                            || action.rawValue.localizedCaseInsensitiveContains(trimmed)
                    }

                    if !actions.isEmpty {
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { !trimmed.isEmpty || expandedCategories.contains(category) },
                                set: { isOpen in
                                    if isOpen {
                                        expandedCategories.insert(category)
                                    } else {
                                        expandedCategories.remove(category)
                                    }
                                }
                            )
                        ) {
                            ForEach(actions, id: \.self) { action in
                                let currentCombo = preset.binding(for: action)?.combo
                                let currentMouse = MouseTriggerChoice(binding: preset.mouseBinding(for: action))
                                let currentGesture = viewModel.trackpadGestureBinding(for: action)

                                HStack(spacing: 8) {
                                    Text(localizedActionTitle(action))
                                        .font(.callout)
                                        .lineLimit(2)
                                    Spacer()
                                    KeyRecorderView(
                                        combo: Binding(
                                            get: { currentCombo },
                                            set: { viewModel.setShortcutBinding($0, for: action) }
                                        ),
                                        language: language,
                                        useGlassBackground: false,
                                        allowSingleKeyShortcuts: true,
                                        onConflictCheck: { candidate in
                                            viewModel.hotkeyRouter.conflictDescription(for: candidate, excluding: action)
                                        },
                                        onRecordingStateChanged: { isRecording in
                                            viewModel.setRecordingShortcut(isRecording, for: action)
                                        }
                                    )
                                    .frame(width: 150, height: 28)

                                    Picker(
                                        "",
                                        selection: Binding(
                                            get: { currentMouse },
                                            set: { choice in
                                                if let spec = choice.spec {
                                                    if let conflict = viewModel.mouseConflictDescription(
                                                        buttonNumber: spec.buttonNumber,
                                                        modifiers: spec.modifiers,
                                                        excluding: action
                                                    ) {
                                                        trackConflictMessage = conflict
                                                    } else {
                                                        trackConflictMessage = nil
                                                        viewModel.setMouseButtonBinding(
                                                            buttonNumber: spec.buttonNumber,
                                                            modifiers: spec.modifiers,
                                                            for: action
                                                        )
                                                    }
                                                } else {
                                                    trackConflictMessage = nil
                                                    viewModel.setMouseButtonBinding(buttonNumber: nil, for: action)
                                                }
                                            }
                                        )
                                    ) {
                                        ForEach(MouseTriggerChoice.allCases, id: \.self) { choice in
                                            Text(localizedMouseChoice(choice)).tag(choice)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 140)

                                    Picker(
                                        "",
                                        selection: Binding(
                                            get: { currentGesture },
                                            set: { newGesture in
                                                if let newGesture,
                                                   let conflict = preset.gestureBindings.first(where: { $0.gesture == newGesture && $0.action != action && $0.isEnabled }) {
                                                    trackConflictMessage = String(
                                                        format: L10n.string("settings.shortcuts.conflict_reassigned", language: language, fallback: "Reassigned %@ from %@."),
                                                        L10n.localizedTitle(for: newGesture, language: language),
                                                        localizedActionTitle(conflict.action)
                                                    )
                                                } else {
                                                    trackConflictMessage = nil
                                                }
                                                viewModel.setTrackpadGestureForAction(newGesture, action: action)
                                            }
                                        )
                                    ) {
                                        Text(L10n.string("settings.shortcuts.unassigned", language: language)).tag(TrackpadGesture?.none)
                                        ForEach(TrackpadGesture.allCases, id: \.self) { gesture in
                                            Text(L10n.localizedTitle(for: gesture, language: language)).tag(Optional(gesture))
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 160)
                                }
                            }
                        } label: {
                            HStack {
                                Text(localizedCategoryTitle(category))
                                    .font(.headline)
                                Spacer()
                                GlassStatusBadge("\(actions.count)", tone: .neutral, compact: true)
                            }
                        }
                    }
                }
            }

            Section(L10n.string("settings.shortcuts.trackpad_section", language: language)) {
                Toggle(
                    L10n.string("settings.shortcuts.trackpad_enable", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.trackpadGesturesEnabled },
                        set: { viewModel.setTrackpadGesturesEnabled($0) }
                    )
                )
                LabeledContent(L10n.string("settings.shortcuts.trackpad_devices", language: language)) {
                    Text("\(viewModel.trackpadConnectedCount)")
                }

                ForEach(TrackpadGesture.allCases, id: \.self) { gesture in
                    let existing = preset.gestureBindings.first { $0.gesture == gesture }
                    HStack {
                        Text(L10n.localizedTitle(for: gesture, language: language))
                            .font(.callout)
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { existing?.isEnabled == true ? existing?.action : nil },
                                set: { newAction in
                                    viewModel.setGestureBinding(gesture: gesture, action: newAction, isEnabled: true)
                                }
                            )
                        ) {
                            Text(L10n.string("settings.shortcuts.unassigned", language: language)).tag(ShortcutAction?.none)
                            ForEach(ShortcutAction.allCases, id: \.self) { action in
                                Text(localizedActionTitle(action)).tag(Optional(action))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
    }

    private func localizedPresetName(_ kind: BuiltInShortcutPresetKind) -> String {
        L10n.string("shortcut.preset.\(kind.rawValue)", language: language, fallback: kind.displayName)
    }

    private func localizedSuperkeyPreset(_ preset: ShortcutSuperkeyPreset) -> String {
        L10n.string("settings.shortcuts.superkey_preset.\(preset.rawValue)", language: language, fallback: preset.rawValue)
    }

    private func localizedCategoryTitle(_ category: ShortcutActionCategory) -> String {
        L10n.string("shortcut.category.\(category.rawValue)", language: language, fallback: category.rawValue)
    }

    private func localizedActionTitle(_ action: ShortcutAction) -> String {
        L10n.localizedTitle(for: action, language: language)
    }

    private func localizedMouseChoice(_ choice: MouseTriggerChoice) -> String {
        switch choice {
        case .none:
            return L10n.string("settings.shortcuts.unassigned", language: language)
        case .middleClick:
            return L10n.string("settings.shortcuts.mouse.middle_click", language: language, fallback: "Middle Click")
        case .button4:
            return L10n.string("settings.shortcuts.mouse.button4", language: language, fallback: "Mouse Button 4")
        case .button5:
            return L10n.string("settings.shortcuts.mouse.button5", language: language, fallback: "Mouse Button 5")
        case .ctrlOptRightClick:
            return L10n.string("settings.shortcuts.mouse.ctrl_opt_right", language: language, fallback: "⌃⌥Right Click")
        case .cmdMiddleClick:
            return L10n.string("settings.shortcuts.mouse.cmd_middle", language: language, fallback: "⌘Middle Click")
        }
    }
}

private enum MouseTriggerChoice: Hashable, CaseIterable {
    case none
    case middleClick
    case button4
    case button5
    case ctrlOptRightClick
    case cmdMiddleClick

    init(binding: MouseButtonBinding?) {
        guard let binding, binding.isEnabled else {
            self = .none
            return
        }
        let mods = binding.modifiers.canonicalized
        switch (binding.buttonNumber, mods) {
        case (2, []): self = .middleClick
        case (3, []): self = .button4
        case (4, []): self = .button5
        case (1, [.control, .option]): self = .ctrlOptRightClick
        case (2, [.command]): self = .cmdMiddleClick
        default: self = .none
        }
    }

    var spec: (buttonNumber: Int, modifiers: ShortcutModifiers)? {
        switch self {
        case .none: return nil
        case .middleClick: return (2, [])
        case .button4: return (3, [])
        case .button5: return (4, [])
        case .ctrlOptRightClick: return (1, [.control, .option])
        case .cmdMiddleClick: return (2, [.command])
        }
    }
}

private enum DoubleTapModifierChoice: Hashable {
    case none
    case command
    case option
    case control
    case shift

    init(modifiers: ShortcutModifiers?) {
        guard let mods = modifiers?.canonicalized, !mods.isEmpty else {
            self = .none
            return
        }
        if mods == .command { self = .command }
        else if mods == .option { self = .option }
        else if mods == .control { self = .control }
        else if mods == .shift { self = .shift }
        else { self = .none }
    }

    var modifiers: ShortcutModifiers? {
        switch self {
        case .none: return nil
        case .command: return .command
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        }
    }
}
