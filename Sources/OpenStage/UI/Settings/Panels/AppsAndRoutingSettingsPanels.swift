import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

public struct AppsSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    @State private var actionName: String = ""
    @State private var actionKind: UserActionKindRecord = .openApplication
    @State private var actionTarget: String = ""
    @State private var actionShortcut: ShortcutAction = .nextStage
    @State private var sharedBundleInput: String = ""
    @State private var floatingBundleInput: String = ""
    @State private var centeredBundleInput: String = ""
    @State private var activeAppPickerTarget: String?
    @State private var editingRuleID: UUID?
    @State private var ruleAppBundleID: String = ""
    @State private var ruleAppName: String = ""
    @State private var ruleMatchKind: WindowTitleMatchKindRecord = .any
    @State private var ruleTitlePattern: String = ""
    @State private var ruleBehavior: WindowBehaviorModeRecord = .keepFloating

    @State private var stageExcludedInput: String = ""
    @State private var tileIgnoredInput: String = ""
    @State private var popupInput: String = ""
    @State private var bundleID: String = ""
    @State private var titleRegex: String = ""
    @State private var targetStageName: String = ""
    @State private var preferredMode: DefaultWindowMode? = nil
    @State private var preferredDisplayKey: String? = nil
    @State private var priority: Int = 0
    @State private var testBundle: String = ""
    @State private var testTitle: String = ""
    @State private var testMatchResult: String = ""

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    private var hasRoutingDestination: Bool {
        !targetStageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || preferredMode != nil
            || preferredDisplayKey != nil
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("", selection: $viewModel.selectedAppsTab) {
                    ForEach(AppsSettingsTab.allCases) { tab in
                        Text(L10n.string(tab.localizationKey, language: language)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)

            Form {
                switch viewModel.selectedAppsTab {
                case .routing:
                    routingTabSections
                case .exceptions:
                    exceptionsTabSections
                case .windowRules:
                    windowBehaviorRulesSection
                }
            }
            .scrollContentBackground(.hidden)
            .scrollIndicators(.automatic)
            .formStyle(.grouped)
        }
        .sheet(isPresented: Binding(
            get: { activeAppPickerTarget != nil },
            set: { if !$0 { activeAppPickerTarget = nil } }
        )) {
            InstalledApplicationPickerSheet(
                title: L10n.string("common.choose_app", language: language, fallback: "Choose Application"),
                language: language,
                onSelect: { app in
                    let target = activeAppPickerTarget
                    activeAppPickerTarget = nil
                    switch target {
                    case "actionTarget":
                        actionTarget = app.bundleIdentifier
                        if actionName.isEmpty { actionName = app.displayName }
                    case "routingBundle":
                        bundleID = app.bundleIdentifier
                    case "shared":
                        var updated = viewModel.stageWindowPolicy.sharedBundleIDs()
                        if !updated.contains(app.bundleIdentifier) { updated.append(app.bundleIdentifier) }
                        viewModel.setSharedBundleIDs(updated)
                    case "floating":
                        var updated = viewModel.appRoutingRuleStore.floatingBundleIDs()
                        if !updated.contains(app.bundleIdentifier) { updated.append(app.bundleIdentifier) }
                        viewModel.setFloatingBundleIDs(updated)
                    case "centered":
                        var updated = viewModel.appRoutingRuleStore.centeredBundleIDs()
                        if !updated.contains(app.bundleIdentifier) { updated.append(app.bundleIdentifier) }
                        viewModel.setCenteredBundleIDs(updated)
                    case "stageExcluded":
                        try? viewModel.stageExcludedApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                        viewModel.syncFromLiveStores()
                    case "tileIgnored":
                        try? viewModel.tileIgnoredApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                        viewModel.syncFromLiveStores()
                    case "popup":
                        try? viewModel.popupApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                        viewModel.syncFromLiveStores()
                    case "windowBehaviorRule":
                        ruleAppBundleID = app.bundleIdentifier
                        ruleAppName = app.displayName
                    default:
                        break
                    }
                },
                onCancel: { activeAppPickerTarget = nil }
            )
        }
    }

    @ViewBuilder
    private var routingTabSections: some View {
        let regexValid = viewModel.isValidRegexPattern(titleRegex)
        let monitors = viewModel.monitorManager.connectedMonitors()

        Section {
            Text(L10n.string("settings.app_routing.subtitle", language: language))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section(L10n.string("settings.app_routing.rules_section", language: language)) {
            HStack(spacing: 8) {
                TextField(
                    L10n.string("settings.app_routing.bundle_placeholder", language: language),
                    text: $bundleID
                )
                Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                    activeAppPickerTarget = "routingBundle"
                }
                .controlSize(.small)
            }
            HStack {
                TextField(
                    L10n.string("settings.app_routing.title_regex_placeholder", language: language),
                    text: $titleRegex
                )
                if !titleRegex.isEmpty {
                    Text(
                        regexValid
                            ? L10n.string("settings.app_routing.regex_valid", language: language)
                            : L10n.string("settings.app_routing.regex_invalid", language: language)
                    )
                    .font(.caption)
                    .foregroundStyle(regexValid ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.destructive(for: colorScheme))
                }
            }
            TextField(
                L10n.string("settings.app_routing.target_stage_placeholder", language: language),
                text: $targetStageName
            )

            LabeledContent(L10n.string("settings.app_routing.preferred_mode", language: language)) {
                Picker("", selection: $preferredMode) {
                    Text(L10n.string("settings.app_routing.no_override", language: language)).tag(DefaultWindowMode?.none)
                    ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                        Text(routingModeDisplayName(mode)).tag(Optional(mode))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            LabeledContent(L10n.string("settings.app_routing.preferred_display", language: language)) {
                Picker("", selection: $preferredDisplayKey) {
                    Text(L10n.string("settings.app_routing.any_display", language: language)).tag(String?.none)
                    ForEach(monitors) { monitor in
                        Text(monitor.displayName).tag(Optional(monitor.stableKey))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            Stepper(
                "\(L10n.string("settings.app_routing.priority", language: language)): \(priority)",
                value: $priority,
                in: -100...100
            )

            Button(L10n.string("common.add", language: language)) {
                let trimmedStage = targetStageName.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedRegex = titleRegex.trimmingCharacters(in: .whitespacesAndNewlines)
                let rule = AppRoutingRule(
                    bundleIdentifier: bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                    titleRegex: trimmedRegex.isEmpty ? nil : trimmedRegex,
                    priority: priority,
                    targetStageName: trimmedStage.isEmpty ? nil : trimmedStage,
                    preferredMode: preferredMode,
                    preferredDisplayKey: preferredDisplayKey
                )
                viewModel.upsertRoutingRule(rule)
                bundleID = ""
                titleRegex = ""
                targetStageName = ""
                preferredMode = nil
                preferredDisplayKey = nil
                priority = 0
            }
            .disabled(
                bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !regexValid
                    || !hasRoutingDestination
            )

            ForEach(viewModel.appRoutingRuleStore.allRules()) { rule in
                HStack {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { rule.isEnabled },
                            set: { viewModel.setRoutingRuleEnabled($0, id: rule.id) }
                        )
                    )
                    .labelsHidden()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.bundleIdentifier).font(.headline.monospaced())
                        Text(routingRuleSummary(rule))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.string("common.delete", language: language), role: .destructive) {
                        viewModel.deleteRoutingRule(id: rule.id)
                    }
                    .controlSize(.small)
                }
            }
        }

        Section(L10n.string("settings.app_routing.test_section", language: language)) {
            TextField(
                L10n.string("settings.app_routing.test_bundle", language: language),
                text: $testBundle
            )
            TextField(
                L10n.string("settings.app_routing.test_title", language: language),
                text: $testTitle
            )
            Button(L10n.string("settings.app_routing.test_match", language: language)) {
                let candidate = AppRoutingMatchCandidate(bundleIdentifier: testBundle, title: testTitle)
                if let decision = viewModel.appRoutingRuleStore.match(candidate: candidate, stages: viewModel.stageManager.stages) {
                    let stageDesc = decision.rule.targetStageName ?? L10n.string("common.none", language: language)
                    let modeDesc = decision.preferredMode.map(routingModeDisplayName) ?? L10n.string("common.none", language: language)
                    testMatchResult = String(
                        format: L10n.string("settings.app_routing.match_found", language: language),
                        decision.rule.bundleIdentifier,
                        stageDesc,
                        modeDesc
                    )
                } else {
                    testMatchResult = L10n.string("settings.app_routing.match_none", language: language)
                }
            }
            if !testMatchResult.isEmpty {
                Text(testMatchResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        Section(L10n.string("settings.apps.actions_section", language: language)) {
            TextField(
                L10n.string("settings.apps.action_name", language: language),
                text: $actionName
            )
            LabeledContent(L10n.string("settings.apps.action_kind", language: language)) {
                Picker("", selection: $actionKind) {
                    Text(kindLabel(.openApplication)).tag(UserActionKindRecord.openApplication)
                    Text(kindLabel(.openFile)).tag(UserActionKindRecord.openFile)
                    Text(kindLabel(.command)).tag(UserActionKindRecord.command)
                    Text(kindLabel(.shortcut)).tag(UserActionKindRecord.shortcut)
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            if actionKind == .shortcut {
                LabeledContent(L10n.string("settings.apps.kind.shortcut", language: language)) {
                    Picker("", selection: $actionShortcut) {
                        ForEach(ShortcutAction.allCases, id: \.self) { action in
                            Text(L10n.string("shortcut.action.\(action.rawValue)", language: language, fallback: action.displayTitle))
                                .tag(action)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            } else {
                HStack(spacing: 8) {
                    TextField(
                        L10n.string("settings.apps.action_target", language: language),
                        text: $actionTarget
                    )
                    if actionKind == .openApplication {
                        Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                            activeAppPickerTarget = "actionTarget"
                        }
                        .controlSize(.small)
                    }
                }
            }

            Button(L10n.string("common.add", language: language)) {
                let record = UserActionRecord(
                    name: actionName,
                    kind: actionKind,
                    target: actionKind == .shortcut ? actionShortcut.rawValue : actionTarget,
                    shortcutIdentifier: actionKind == .shortcut ? actionShortcut.rawValue : nil
                )
                viewModel.upsertUserAction(record)
                actionName = ""
                actionTarget = ""
            }
            .disabled(
                actionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (actionKind != .shortcut && actionTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            )

            let actions = viewModel.userActionLibrary.allActions()
            if actions.isEmpty {
                Text(L10n.string("settings.apps.actions_empty", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(actions, id: \.id) { action in
                    HStack(spacing: 10) {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { action.isEnabled },
                                set: { viewModel.setUserActionEnabled($0, id: action.id) }
                            )
                        )
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.name).font(.headline)
                            Text("\(kindLabel(action.kind)): \(action.target)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.string("common.run", language: language)) {
                            Task { @MainActor in
                                _ = await viewModel.runUserAction(id: action.id)
                            }
                        }
                        .controlSize(.small)
                        .disabled(!action.isEnabled)
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            viewModel.deleteUserAction(id: action.id)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var exceptionsTabSections: some View {
        Section {
            Text(L10n.string("settings.exclude_apps.subtitle", language: language))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(L10n.string("settings.exclude_apps.restore_defaults", language: language)) {
                viewModel.restoreRecommendedExclusions()
            }
        }

        bundleListSection(
            title: L10n.string("settings.exclude_apps.stage_excluded", language: language),
            bundleIDs: viewModel.stageExcludedApps.allBundleIDs(),
            input: $stageExcludedInput,
            pickerKey: "stageExcluded",
            onAdd: { bundle in
                try? viewModel.stageExcludedApps.add(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            },
            onRemove: { bundle in
                try? viewModel.stageExcludedApps.remove(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            }
        )

        bundleListSection(
            title: L10n.string("settings.exclude_apps.tile_ignored", language: language),
            bundleIDs: viewModel.tileIgnoredApps.allBundleIDs(),
            input: $tileIgnoredInput,
            pickerKey: "tileIgnored",
            onAdd: { bundle in
                try? viewModel.tileIgnoredApps.add(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            },
            onRemove: { bundle in
                try? viewModel.tileIgnoredApps.remove(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            }
        )

        bundleListSection(
            title: L10n.string("settings.exclude_apps.popup_apps", language: language),
            bundleIDs: viewModel.popupApps.allBundleIDs(),
            input: $popupInput,
            pickerKey: "popup",
            onAdd: { bundle in
                try? viewModel.popupApps.add(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            },
            onRemove: { bundle in
                try? viewModel.popupApps.remove(bundleIdentifier: bundle, persist: true)
                viewModel.syncFromLiveStores()
            }
        )

        bundleListSection(
            title: L10n.string("settings.apps.shared_section", language: language),
            bundleIDs: viewModel.stageWindowPolicy.sharedBundleIDs(),
            input: $sharedBundleInput,
            pickerKey: "shared",
            onAdd: { bundle in
                var updated = viewModel.stageWindowPolicy.sharedBundleIDs()
                updated.append(bundle)
                viewModel.setSharedBundleIDs(updated)
            },
            onRemove: { bundle in
                let updated = viewModel.stageWindowPolicy.sharedBundleIDs().filter { $0 != bundle }
                viewModel.setSharedBundleIDs(updated)
            }
        )

        bundleListSection(
            title: L10n.string("settings.apps.floating_section", language: language),
            bundleIDs: viewModel.appRoutingRuleStore.floatingBundleIDs(),
            input: $floatingBundleInput,
            pickerKey: "floating",
            onAdd: { bundle in
                var updated = viewModel.appRoutingRuleStore.floatingBundleIDs()
                updated.append(bundle)
                viewModel.setFloatingBundleIDs(updated)
            },
            onRemove: { bundle in
                let updated = viewModel.appRoutingRuleStore.floatingBundleIDs().filter { $0 != bundle }
                viewModel.setFloatingBundleIDs(updated)
            }
        )

        bundleListSection(
            title: L10n.string("settings.apps.centered_section", language: language),
            bundleIDs: viewModel.appRoutingRuleStore.centeredBundleIDs(),
            input: $centeredBundleInput,
            pickerKey: "centered",
            onAdd: { bundle in
                var updated = viewModel.appRoutingRuleStore.centeredBundleIDs()
                updated.append(bundle)
                viewModel.setCenteredBundleIDs(updated)
            },
            onRemove: { bundle in
                let updated = viewModel.appRoutingRuleStore.centeredBundleIDs().filter { $0 != bundle }
                viewModel.setCenteredBundleIDs(updated)
            }
        )
    }

    private func routingModeDisplayName(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native: return L10n.string("mode.native", language: language)
        case .bentoBox: return L10n.string("mode.bento_box", language: language)
        case .tabbedLayout: return L10n.string("mode.tabstack", language: language)
        }
    }

    private func routingRuleSummary(_ rule: AppRoutingRule) -> String {
        var parts: [String] = []
        if let regex = rule.titleRegex, !regex.isEmpty {
            parts.append("\(L10n.string("settings.app_routing.summary_regex", language: language)): \(regex)")
        }
        if let stage = rule.targetStageName {
            parts.append("\(L10n.string("settings.app_routing.summary_stage", language: language)): \(stage)")
        }
        if let mode = rule.preferredMode {
            parts.append(routingModeDisplayName(mode))
        }
        if let display = rule.preferredDisplayKey {
            parts.append(display)
        }
        parts.append("p=\(rule.priority)")
        return parts.joined(separator: " • ")
    }

    private var isRuleRegexValid: Bool {
        guard ruleMatchKind == .regex else { return true }
        let trimmed = ruleTitlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return viewModel.isValidRegexPattern(trimmed)
    }

    private var canSaveWindowRule: Bool {
        let trimmedBundle = ruleAppBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundle.isEmpty else { return false }
        if ruleMatchKind != .any {
            if ruleMatchKind == .exact {
                return !ruleTitlePattern.isEmpty
            }
            let trimmedPattern = ruleTitlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPattern.isEmpty else { return false }
            return isRuleRegexValid
        }
        return true
    }

    @ViewBuilder
    private var windowBehaviorRulesSection: some View {
        Section(L10n.string("settings.apps.window_rules_section", language: language)) {
            HStack(spacing: 8) {
                TextField(
                    L10n.string("settings.apps.bundle_placeholder", language: language),
                    text: $ruleAppBundleID
                )
                Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                    activeAppPickerTarget = "windowBehaviorRule"
                }
                .controlSize(.small)
            }

            LabeledContent(L10n.string("window_behavior.match_label", language: language)) {
                Picker("", selection: $ruleMatchKind) {
                    Text(L10n.string("window_behavior.match.any", language: language))
                        .tag(WindowTitleMatchKindRecord.any)
                    Text(L10n.string("window_behavior.match.contains", language: language))
                        .tag(WindowTitleMatchKindRecord.contains)
                    Text(L10n.string("window_behavior.match.exact", language: language))
                        .tag(WindowTitleMatchKindRecord.exact)
                    Text(L10n.string("window_behavior.match.regex", language: language))
                        .tag(WindowTitleMatchKindRecord.regex)
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            if ruleMatchKind != .any {
                TextField(
                    L10n.string("window_behavior.title_pattern_placeholder", language: language),
                    text: $ruleTitlePattern
                )
                if ruleMatchKind == .regex && !isRuleRegexValid {
                    Text(L10n.string("window_behavior.invalid_regex", language: language))
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                }
            }

            LabeledContent(L10n.string("window_behavior.mode_label", language: language)) {
                Picker("", selection: $ruleBehavior) {
                    Text(L10n.string("window_behavior.mode.keep_floating", language: language))
                        .tag(WindowBehaviorModeRecord.keepFloating)
                    Text(L10n.string("window_behavior.mode.manage_in_layout", language: language))
                        .tag(WindowBehaviorModeRecord.manageInLayout)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
            }

            HStack(spacing: 8) {
                Button(
                    editingRuleID == nil
                        ? L10n.string("settings.apps.add_window_rule", language: language)
                        : L10n.string("window_behavior.save_rule", language: language)
                ) {
                    let record = WindowBehaviorRuleRecord(
                        id: editingRuleID ?? UUID(),
                        appBundleID: ruleAppBundleID,
                        appName: ruleAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : ruleAppName,
                        titleMatchKind: ruleMatchKind,
                        titlePattern: ruleMatchKind == .any ? "" : ruleTitlePattern,
                        behavior: ruleBehavior,
                        isEnabled: true
                    )
                    viewModel.upsertWindowBehaviorRule(record)
                    resetRuleDraft()
                }
                .disabled(!canSaveWindowRule)

                if editingRuleID != nil {
                    Button(L10n.string("common.cancel", language: language)) {
                        resetRuleDraft()
                    }
                    .controlSize(.small)
                }
            }

            let rules = viewModel.windowBehaviorRulesList()
            if rules.isEmpty {
                Text(L10n.string("settings.apps.window_rules_empty", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rules) { rule in
                    HStack(spacing: 10) {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { rule.isEnabled },
                                set: { viewModel.setWindowBehaviorRuleEnabled($0, id: rule.id) }
                            )
                        )
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.appName ?? rule.appBundleID)
                                .font(.headline)
                            Text(ruleSummary(rule))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        GlassStatusBadge(
                            behaviorModeLabel(rule.behavior),
                            tone: rule.behavior == .keepFloating ? .warning : .info,
                            compact: true
                        )
                        Button(L10n.string("common.edit", language: language)) {
                            editingRuleID = rule.id
                            ruleAppBundleID = rule.appBundleID
                            ruleAppName = rule.appName ?? ""
                            ruleMatchKind = rule.titleMatchKind
                            ruleTitlePattern = rule.titlePattern
                            ruleBehavior = rule.behavior == .automatic ? .keepFloating : rule.behavior
                        }
                        .controlSize(.small)
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            if editingRuleID == rule.id {
                                resetRuleDraft()
                            }
                            viewModel.deleteWindowBehaviorRule(id: rule.id)
                        }
                        .controlSize(.small)
                    }
                }
            }

            let sessionOverrides = viewModel.runtimeWindowBehaviorOverrides()
            if !sessionOverrides.isEmpty {
                Divider()
                Text(L10n.string("settings.apps.session_overrides_header", language: language))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(sessionOverrides, id: \.windowID) { entry in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.appName.map { "\($0) — \(entry.title)" } ?? entry.title)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        Spacer()
                        GlassStatusBadge(
                            entry.mode == .keepFloating
                                ? L10n.string("window_behavior.mode.keep_floating", language: language)
                                : L10n.string("window_behavior.mode.manage_in_layout", language: language),
                            tone: entry.mode == .keepFloating ? .warning : .info,
                            compact: true
                        )
                        Button(L10n.string("window_behavior.reset_override", language: language)) {
                            viewModel.setSessionWindowBehaviorOverride(.automatic, for: entry.windowID)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func resetRuleDraft() {
        editingRuleID = nil
        ruleAppBundleID = ""
        ruleAppName = ""
        ruleMatchKind = .any
        ruleTitlePattern = ""
        ruleBehavior = .keepFloating
    }

    private func behaviorModeLabel(_ mode: WindowBehaviorModeRecord) -> String {
        switch mode {
        case .automatic:
            return L10n.string("window_behavior.mode.automatic", language: language)
        case .manageInLayout:
            return L10n.string("window_behavior.mode.manage_in_layout", language: language)
        case .keepFloating:
            return L10n.string("window_behavior.mode.keep_floating", language: language)
        }
    }

    private func ruleSummary(_ rule: WindowBehaviorRuleRecord) -> String {
        switch rule.titleMatchKind {
        case .any:
            return rule.appBundleID
        case .exact:
            return "\(rule.appBundleID) · \(L10n.string("window_behavior.match.exact", language: language)): \(rule.titlePattern)"
        case .contains:
            return "\(rule.appBundleID) · \(L10n.string("window_behavior.match.contains", language: language)): \(rule.titlePattern)"
        case .regex:
            return "\(rule.appBundleID) · \(L10n.string("window_behavior.match.regex", language: language)): \(rule.titlePattern)"
        }
    }

    private func kindLabel(_ kind: UserActionKindRecord) -> String {
        switch kind {
        case .openApplication: return L10n.string("settings.apps.kind.open_app", language: language)
        case .openFile: return L10n.string("settings.apps.kind.open_file", language: language)
        case .command: return L10n.string("settings.apps.kind.command", language: language)
        case .shortcut: return L10n.string("settings.apps.kind.shortcut", language: language)
        }
    }

    private func bundleListSection(
        title: String,
        bundleIDs: [String],
        input: Binding<String>,
        pickerKey: String? = nil,
        onAdd: @escaping (String) -> Void,
        onRemove: @escaping (String) -> Void
    ) -> some View {
        Section(title) {
            HStack {
                TextField(L10n.string("settings.apps.bundle_placeholder", language: language), text: input)
                if let pickerKey {
                    Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                        activeAppPickerTarget = pickerKey
                    }
                    .controlSize(.small)
                }
                Button(L10n.string("common.add", language: language)) {
                    let trimmed = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onAdd(trimmed)
                    input.wrappedValue = ""
                }
                .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if bundleIDs.isEmpty {
                Text(L10n.string("settings.apps.bundle_list_empty", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(bundleIDs, id: \.self) { bundleID in
                    HStack {
                        Text(bundleID).font(.body.monospaced())
                        Spacer()
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            onRemove(bundleID)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

public struct ExcludeAppsSettingsPanel: View {
    @Bindable public var viewModel: SettingsViewModel
    @State private var stageExcludedInput: String = ""
    @State private var tileIgnoredInput: String = ""
    @State private var popupInput: String = ""
    @State private var activeExclusionPicker: String?

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        Form {
            Section {
                Button(L10n.string("settings.exclude_apps.restore_defaults", language: language)) {
                    viewModel.restoreRecommendedExclusions()
                }
            }

            exclusionSection(
                title: L10n.string("settings.exclude_apps.stage_excluded", language: language),
                store: viewModel.stageExcludedApps,
                input: $stageExcludedInput,
                pickerKey: "stageExcluded"
            )

            exclusionSection(
                title: L10n.string("settings.exclude_apps.tile_ignored", language: language),
                store: viewModel.tileIgnoredApps,
                input: $tileIgnoredInput,
                pickerKey: "tileIgnored"
            )

            exclusionSection(
                title: L10n.string("settings.exclude_apps.popup_apps", language: language),
                store: viewModel.popupApps,
                input: $popupInput,
                pickerKey: "popup"
            )
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { activeExclusionPicker != nil },
            set: { if !$0 { activeExclusionPicker = nil } }
        )) {
            InstalledApplicationPickerSheet(
                title: L10n.string("common.choose_app", language: language, fallback: "Choose Application"),
                language: language,
                onSelect: { app in
                    let target = activeExclusionPicker
                    activeExclusionPicker = nil
                    switch target {
                    case "stageExcluded":
                        try? viewModel.stageExcludedApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                    case "tileIgnored":
                        try? viewModel.tileIgnoredApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                    case "popup":
                        try? viewModel.popupApps.add(bundleIdentifier: app.bundleIdentifier, persist: true)
                    default:
                        break
                    }
                    viewModel.syncFromLiveStores()
                },
                onCancel: { activeExclusionPicker = nil }
            )
        }
    }

    private func exclusionSection<S: AppBundleExclusionManaging>(
        title: String,
        store: S,
        input: Binding<String>,
        pickerKey: String
    ) -> some View {
        let items = store.allBundleIDs()
        return Section(title) {
            HStack {
                TextField(L10n.string("settings.apps.bundle_placeholder", language: language), text: input)
                Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                    activeExclusionPicker = pickerKey
                }
                .controlSize(.small)
                Button(L10n.string("common.add", language: language)) {
                    let trimmed = input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    try? store.add(bundleIdentifier: trimmed, persist: true)
                    input.wrappedValue = ""
                    viewModel.syncFromLiveStores()
                }
                .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if items.isEmpty {
                Text(L10n.string("settings.apps.bundle_list_empty", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items, id: \.self) { bundleID in
                    HStack {
                        Text(bundleID).font(.body.monospaced())
                        Spacer()
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            try? store.remove(bundleIdentifier: bundleID, persist: true)
                            viewModel.syncFromLiveStores()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

public struct AppRoutingSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    @State private var bundleID: String = ""
    @State private var titleRegex: String = ""
    @State private var targetStageName: String = ""
    @State private var preferredMode: DefaultWindowMode? = nil
    @State private var preferredDisplayKey: String? = nil
    @State private var priority: Int = 0
    @State private var testBundle: String = ""
    @State private var testTitle: String = ""
    @State private var testMatchResult: String = ""
    @State private var isShowingRoutingAppPicker: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    private var hasRoutingDestination: Bool {
        !targetStageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || preferredMode != nil
            || preferredDisplayKey != nil
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let regexValid = viewModel.isValidRegexPattern(titleRegex)
        let monitors = viewModel.monitorManager.connectedMonitors()

        Form {
            Section(L10n.string("settings.app_routing.rules_section", language: language)) {
                HStack(spacing: 8) {
                    TextField(
                        L10n.string("settings.app_routing.bundle_placeholder", language: language),
                        text: $bundleID
                    )
                    Button(L10n.string("common.choose_app", language: language, fallback: "Choose App…")) {
                        isShowingRoutingAppPicker = true
                    }
                    .controlSize(.small)
                }
                HStack {
                    TextField(
                        L10n.string("settings.app_routing.title_regex_placeholder", language: language),
                        text: $titleRegex
                    )
                    if !titleRegex.isEmpty {
                        Text(
                            regexValid
                                ? L10n.string("settings.app_routing.regex_valid", language: language)
                                : L10n.string("settings.app_routing.regex_invalid", language: language)
                        )
                        .font(.caption)
                        .foregroundStyle(regexValid ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.destructive(for: colorScheme))
                    }
                }
                TextField(
                    L10n.string("settings.app_routing.target_stage_placeholder", language: language),
                    text: $targetStageName
                )

                LabeledContent(L10n.string("settings.app_routing.preferred_mode", language: language)) {
                    Picker("", selection: $preferredMode) {
                        Text(L10n.string("settings.app_routing.no_override", language: language)).tag(DefaultWindowMode?.none)
                        ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                            Text(modeDisplayName(mode)).tag(Optional(mode))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                LabeledContent(L10n.string("settings.app_routing.preferred_display", language: language)) {
                    Picker("", selection: $preferredDisplayKey) {
                        Text(L10n.string("settings.app_routing.any_display", language: language)).tag(String?.none)
                        ForEach(monitors) { monitor in
                            Text(monitor.displayName).tag(Optional(monitor.stableKey))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }

                Stepper(
                    "\(L10n.string("settings.app_routing.priority", language: language)): \(priority)",
                    value: $priority,
                    in: -100...100
                )

                Button(L10n.string("common.add", language: language)) {
                    let trimmedStage = targetStageName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedRegex = titleRegex.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rule = AppRoutingRule(
                        bundleIdentifier: bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                        titleRegex: trimmedRegex.isEmpty ? nil : trimmedRegex,
                        priority: priority,
                        targetStageName: trimmedStage.isEmpty ? nil : trimmedStage,
                        preferredMode: preferredMode,
                        preferredDisplayKey: preferredDisplayKey
                    )
                    viewModel.upsertRoutingRule(rule)
                    bundleID = ""
                    titleRegex = ""
                    targetStageName = ""
                    preferredMode = nil
                    preferredDisplayKey = nil
                    priority = 0
                }
                .disabled(
                    bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !regexValid
                        || !hasRoutingDestination
                )

                ForEach(viewModel.appRoutingRuleStore.allRules()) { rule in
                    HStack {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { rule.isEnabled },
                                set: { viewModel.setRoutingRuleEnabled($0, id: rule.id) }
                            )
                        )
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.bundleIdentifier).font(.headline.monospaced())
                            Text(ruleSummary(rule))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            viewModel.deleteRoutingRule(id: rule.id)
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(L10n.string("settings.app_routing.test_section", language: language)) {
                TextField(
                    L10n.string("settings.app_routing.test_bundle", language: language),
                    text: $testBundle
                )
                TextField(
                    L10n.string("settings.app_routing.test_title", language: language),
                    text: $testTitle
                )
                Button(L10n.string("settings.app_routing.test_match", language: language)) {
                    let candidate = AppRoutingMatchCandidate(bundleIdentifier: testBundle, title: testTitle)
                    if let decision = viewModel.appRoutingRuleStore.match(candidate: candidate, stages: viewModel.stageManager.stages) {
                        let stageDesc = decision.rule.targetStageName ?? L10n.string("common.none", language: language)
                        let modeDesc = decision.preferredMode.map(modeDisplayName) ?? L10n.string("common.none", language: language)
                        testMatchResult = String(
                            format: L10n.string("settings.app_routing.match_found", language: language),
                            decision.rule.bundleIdentifier,
                            stageDesc,
                            modeDesc
                        )
                    } else {
                        testMatchResult = L10n.string("settings.app_routing.match_none", language: language)
                    }
                }
                if !testMatchResult.isEmpty {
                    Text(testMatchResult)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingRoutingAppPicker) {
            InstalledApplicationPickerSheet(
                title: L10n.string("common.choose_app", language: language, fallback: "Choose Application"),
                language: language,
                onSelect: { app in
                    bundleID = app.bundleIdentifier
                    isShowingRoutingAppPicker = false
                },
                onCancel: { isShowingRoutingAppPicker = false }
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

    private func ruleSummary(_ rule: AppRoutingRule) -> String {
        var parts: [String] = ["\(L10n.string("settings.app_routing.priority", language: language)): \(rule.priority)"]
        if let regex = rule.titleRegex {
            parts.append("\(L10n.string("settings.app_routing.summary_regex", language: language)): /\(regex)/")
        }
        if let stage = rule.targetStageName {
            parts.append("\(L10n.string("settings.app_routing.summary_stage", language: language)): \(stage)")
        }
        if let mode = rule.preferredMode {
            parts.append("\(L10n.string("settings.app_routing.preferred_mode", language: language)): \(modeDisplayName(mode))")
        }
        if let display = rule.preferredDisplayKey {
            parts.append("\(L10n.string("settings.app_routing.preferred_display", language: language)): \(display)")
        }
        return parts.joined(separator: " · ")
    }
}
