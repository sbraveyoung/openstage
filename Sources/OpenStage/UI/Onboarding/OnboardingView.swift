import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

/// PermissionFlow-style Liquid Glass onboarding wizard for OpenStage.
public struct OnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable public var viewModel: OnboardingViewModel
    public var forceVisualEffectFallback: Bool
    public weak var controller: OnboardingWindowController?
    @State private var isShowingPostStartWalkthrough: Bool = false
    @State private var isAppleStageManagerEnabled: Bool = false
    @State private var isDisablingAppleStageManager: Bool = false

    private static let quickSetupSummaryActions: [ShortcutAction] = [
        .nextStage,
        .previousStage,
        .toggleStagesBar,
        .snapLeftHalf,
        .snapRightHalf,
        .snapMaximize,
        .showSnapWheel,
        .showSwitcher
    ]

    public init(
        viewModel: OnboardingViewModel,
        forceVisualEffectFallback: Bool = false,
        controller: OnboardingWindowController? = nil
    ) {
        self.viewModel = viewModel
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.controller = controller
    }

    private var language: AppLanguage {
        viewModel.selectedLanguage
    }

    public var body: some View {
        ZStack {
            SystemGlassBackground(
                style: .hud,
                cornerRadius: 0,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            .ignoresSafeArea()

            ObsidianTheme.panelBackground(
                for: colorScheme,
                opacity: colorScheme == .dark ? 0.78 : 0.84
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            HStack(spacing: 0) {
                sidebar
                    .frame(width: 224)
                    .padding(.top, 44)
                    .padding(.bottom, 22)
                    .padding(.horizontal, 16)

                Divider()
                    .opacity(0.65)

                VStack(alignment: .leading, spacing: 18) {
                    stepProgressBar
                    recoveryBanner
                    if let status = viewModel.lastStatusMessage, !status.isEmpty {
                        GlassBanner(
                            tone: viewModel.lastStatusIsError ? .error : .info,
                            message: status
                        )
                    }
                    if isAppleStageManagerEnabled {
                        GlassBanner(
                            tone: .warning,
                            iconName: "exclamationmark.triangle.fill",
                            message: L10n.string(
                                "onboarding.stage_manager_conflict",
                                language: language,
                                fallback: "macOS Stage Manager is currently enabled and may conflict with OpenStage window visibility."
                            )
                        ) {
                            Button {
                                guard !isDisablingAppleStageManager else { return }
                                isDisablingAppleStageManager = true
                                Task {
                                    let stillEnabled = await Task.detached(priority: .userInitiated) {
                                        _ = StageManagerConflictDetector.disableAppleStageManager()
                                        return StageManagerConflictDetector.isAppleStageManagerEnabled()
                                    }.value
                                    isDisablingAppleStageManager = false
                                    isAppleStageManagerEnabled = stillEnabled
                                    if stillEnabled {
                                        viewModel.reportStatus(
                                            L10n.string(
                                                "onboarding.stage_manager_disable_failed",
                                                language: language,
                                                fallback: "Could not turn off macOS Stage Manager automatically. Please turn it off in System Settings → Desktop & Dock."
                                            ),
                                            isError: true
                                        )
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if isDisablingAppleStageManager {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text(L10n.string("onboarding.action.disable_stage_manager", language: language, fallback: "Disable Stage Manager"))
                                }
                            }
                            .controlSize(.small)
                            .disabled(isDisablingAppleStageManager)
                        }
                    }
                    stepHeader
                    ScrollView {
                        stepBody
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.vertical, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    footerControls
                }
                .padding(.top, 36)
                .padding([.horizontal, .bottom], 26)
            }
        }
        .tint(ObsidianTheme.primaryAccent(for: colorScheme))
        .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
        .scrollIndicators(.automatic)
        .frame(minWidth: 740, minHeight: 500)
        .sheet(isPresented: $isShowingPostStartWalkthrough) {
            PostStartOnboardingView(
                language: language,
                initialKeyboardFlavor: viewModel.selectedKeyboardFlavor,
                onTryStagesBar: {
                    viewModel.onTryStagesBar?()
                },
                onTrySnapWheel: {
                    viewModel.onTrySnapWheel?()
                },
                onTrySwitcher: {
                    viewModel.onTrySwitcher?()
                },
                onSelectMode: { mode in
                    viewModel.preferencesStore.defaultWindowMode = mode
                },
                onSelectKeyboardFlavor: { flavor in
                    viewModel.applyQuickSetupKeyboardFlavor(flavor)
                },
                onFinish: {
                    isShowingPostStartWalkthrough = false
                    viewModel.finishOnboarding()
                    controller?.close()
                }
            )
        }
        .task {
            await viewModel.refreshPermissions()
            isAppleStageManagerEnabled = await Task.detached(priority: .utility) {
                StageManagerConflictDetector.isAppleStageManagerEnabled()
            }.value
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard controller?.isPresented ?? true,
                  controller?.orderPanelsOnScreen ?? true else {
                return
            }
            Task { @MainActor in
                await viewModel.refreshAllPermissionsIncludingAutomation()
                isAppleStageManagerEnabled = await Task.detached(priority: .utility) {
                    StageManagerConflictDetector.isAppleStageManagerEnabled()
                }.value
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                OpenStageAppIconView(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("app.name", language: language))
                        .font(.headline)
                    Text(L10n.string("onboarding.title", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 6)

            ForEach(OnboardingStep.allCases) { step in
                let isCurrent = viewModel.currentStep == step
                let stepTitle = L10n.string(step.titleLocalizationKey, language: language)
                Button {
                    withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                        viewModel.currentStep = step
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: stepStatusSymbol(for: step))
                            .foregroundStyle(stepStatusColor(for: step))
                            .frame(width: 18)
                        Text(stepTitle)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? .primary : .secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                            .fill(isCurrent ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.16) : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                    .strokeBorder(
                                        isCurrent ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.38) : Color.clear,
                                        lineWidth: 0.75
                                    )
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stepTitle)
            }

            Spacer()
        }
    }

    private var stepProgressBar: some View {
        let total = OnboardingStep.allCases.count
        let currentIndex = viewModel.currentStep.rawValue + 1
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases) { step in
                    let isReached = step.rawValue <= viewModel.currentStep.rawValue
                    Capsule(style: .continuous)
                        .fill(isReached ? ObsidianTheme.primaryAccent(for: colorScheme) : Color.primary.opacity(0.14))
                        .frame(height: 5)
                }
            }
            Text(String(format: L10n.string("onboarding.step_progress", language: language), currentIndex, total))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var recoveryBanner: some View {
        switch viewModel.recoveryState {
        case .lostAwaitingRecovery:
            GlassBanner(
                tone: .warning,
                iconName: "exclamationmark.triangle.fill",
                message: L10n.string("tcc.recovery.awaiting", language: language)
            ) {
                Button(L10n.string("onboarding.action.open_settings", language: language)) {
                    viewModel.openAccessibilitySettings()
                }
                .controlSize(.small)
            }
        case .recovered:
            GlassBanner(
                tone: .success,
                iconName: "checkmark.circle.fill",
                message: L10n.string("tcc.recovery.recovered", language: language)
            )
        case .awaitingInitialGrant, .healthy:
            EmptyView()
        }
    }

    private var stepHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: viewModel.currentStep.symbolName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.tint)
                Text(L10n.string(viewModel.currentStep.titleLocalizationKey, language: language))
                    .font(.title2.weight(.semibold))
            }
            Text(L10n.string(viewModel.currentStep.subtitleLocalizationKey, language: language))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch viewModel.currentStep {
        case .welcome:
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(padding: 16) {
                    HStack(spacing: 14) {
                        OpenStageAppIconView(size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.string("app.name", language: language))
                                .font(.title3.weight(.semibold))
                            Text(L10n.string("app.tagline", language: language))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                }

                GlassCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        LabeledContent(L10n.string("onboarding.language_label", language: language)) {
                            Picker("", selection: $viewModel.selectedLanguage) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(L10n.string(lang.localizationKey, language: language))
                                        .tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 280)
                        }

                        Divider()

                        Toggle(
                            L10n.string("onboarding.launch_at_login", language: language),
                            isOn: Binding(
                                get: { viewModel.launchAtLoginEnabled },
                                set: { viewModel.setLaunchAtLogin($0) }
                            )
                        )
                    }
                }
            }

        case .accessibility:
            permissionCard(
                titleKey: "tcc.accessibility.title",
                descriptionKey: "tcc.accessibility.description",
                status: viewModel.snapshot.accessibility,
                primaryTitleKey: "onboarding.action.grant",
                isLoading: false,
                feedbackMessage: nil,
                primaryAction: {
                    _ = viewModel.requestAccessibility()
                    viewModel.openAccessibilitySettings()
                },
                secondaryAction: { viewModel.openAccessibilitySettings() },
                resetAction: {
                    Task { @MainActor in
                        await viewModel.resetPermissionAndReopen(.accessibility)
                    }
                }
            )

        case .screenRecording:
            VStack(alignment: .leading, spacing: 12) {
                permissionCard(
                    titleKey: "tcc.screen_recording.title",
                    descriptionKey: "tcc.screen_recording.description",
                    status: viewModel.snapshot.screenRecording,
                    primaryTitleKey: "onboarding.action.grant",
                    isLoading: false,
                    feedbackMessage: viewModel.snapshot.screenRecording == .granted
                        ? nil
                        : (L10n.string("settings.permissions.screen_recording_manual_hint", language: language), false),
                    primaryAction: {
                        let granted = viewModel.requestScreenRecording()
                        if !granted && (controller?.orderPanelsOnScreen ?? true) {
                            AppBundleInstaller.revealCurrentAppInFinder()
                        }
                        viewModel.openScreenRecordingSettings()
                    },
                    secondaryAction: { viewModel.openScreenRecordingSettings() },
                    resetAction: {
                        Task { @MainActor in
                            await viewModel.resetPermissionAndReopen(.screenRecording)
                            if (controller?.orderPanelsOnScreen ?? true) && !viewModel.isScreenRecordingGranted {
                                AppBundleInstaller.revealCurrentAppInFinder()
                            }
                        }
                    }
                )

                if !viewModel.isScreenRecordingGranted && Bundle.main.bundleURL.pathExtension == "app" {
                    HStack(spacing: 10) {
                        Button(L10n.string("settings.permissions.reveal_in_finder", language: language)) {
                            AppBundleInstaller.revealCurrentAppInFinder()
                        }
                        .controlSize(.small)

                        if AppBundleInstaller.isRunningOutsideApplications {
                            Button(L10n.string("settings.permissions.install_applications", language: language)) {
                                viewModel.installAppToApplicationsFolder()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

        case .automation:
            permissionCard(
                titleKey: "tcc.automation.title",
                descriptionKey: "tcc.automation.description",
                status: viewModel.snapshot.automation,
                primaryTitleKey: "onboarding.action.test_automation",
                isLoading: viewModel.isTestingAutomation,
                feedbackMessage: viewModel.automationFeedbackMessage.map { ($0, viewModel.automationFeedbackIsSuccess) },
                primaryAction: {
                    Task { @MainActor in
                        _ = await viewModel.testBrowserAutomation()
                    }
                },
                secondaryAction: { viewModel.openAutomationSettings() },
                resetAction: {
                    Task { @MainActor in
                        await viewModel.resetPermissionAndReopen(.automation)
                    }
                }
            )

        case .quickSetup:
            VStack(alignment: .leading, spacing: 14) {
                GlassCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        LabeledContent(L10n.string("onboarding.preset_label", language: language)) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { viewModel.selectedPresetKind },
                                    set: { viewModel.applyQuickSetupPreset($0) }
                                )
                            ) {
                                ForEach(BuiltInShortcutPresetKind.allCases, id: \.self) { kind in
                                    Text(localizedPresetName(kind)).tag(kind)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 240)
                        }

                        Divider()

                        LabeledContent(L10n.string("onboarding.keyboard_flavor_label", language: language, fallback: "Keyboard Layout")) {
                            Picker(
                                "",
                                selection: Binding(
                                    get: { viewModel.selectedKeyboardFlavor },
                                    set: { viewModel.applyQuickSetupKeyboardFlavor($0) }
                                )
                            ) {
                                Text(L10n.string("settings.shortcuts.flavor.standard", language: language, fallback: "Standard (ANSI)"))
                                    .tag(ShortcutKeyboardFlavor.standard)
                                Text(L10n.string("settings.shortcuts.flavor.european", language: language, fallback: "European (ISO)"))
                                    .tag(ShortcutKeyboardFlavor.european)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }

                        Divider()

                        LabeledContent(L10n.string("onboarding.stages_edge_label", language: language)) {
                            Picker("", selection: $viewModel.selectedStagesBarEdge) {
                                ForEach(StagesBarEdge.allCases, id: \.self) { edge in
                                    Text(localizedEdgeName(edge)).tag(edge)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 280)
                        }
                    }
                }

                quickSetupShortcutSummary

                Button(L10n.string("onboarding.walkthrough.launch", language: language, fallback: "Start 5-Step Interactive Walkthrough")) {
                    isShowingPostStartWalkthrough = true
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var quickSetupShortcutSummary: some View {
        let preset = ShortcutPreset.builtIn(
            viewModel.selectedPresetKind,
            keyboardFlavor: viewModel.selectedKeyboardFlavor
        )
        let translator = LiveUCKeyTranslator()
        return GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("onboarding.quick_setup.shortcut_summary", language: language))
                    .font(.subheadline.weight(.semibold))

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 8) {
                    ForEach(Self.quickSetupSummaryActions, id: \.self) { action in
                        let combo = preset.binding(for: action)?.combo
                        HStack(spacing: 6) {
                            Text(L10n.string("shortcut.action.\(action.rawValue)", language: language, fallback: action.displayTitle))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(combo.map { translator.displayString(for: $0) } ?? "—")
                                .font(.caption.monospaced().weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func permissionCard(
        titleKey: String,
        descriptionKey: String,
        status: TCCPermissionStatus,
        primaryTitleKey: String,
        isLoading: Bool,
        feedbackMessage: (text: String, isSuccess: Bool)?,
        primaryAction: @escaping () -> Void,
        secondaryAction: @escaping () -> Void,
        resetAction: @escaping () -> Void
    ) -> some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L10n.string(titleKey, language: language))
                        .font(.headline)
                    Spacer()
                    statusBadge(for: status)
                }

                Text(L10n.string(descriptionKey, language: language))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Button(action: primaryAction) {
                        HStack(spacing: 6) {
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(L10n.string(primaryTitleKey, language: language))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading)

                    Button(L10n.string("onboarding.action.open_settings", language: language), action: secondaryAction)
                        .buttonStyle(.bordered)
                }

                if let feedbackMessage {
                    GlassBanner(
                        tone: feedbackMessage.isSuccess ? .success : .warning,
                        iconName: feedbackMessage.isSuccess ? "checkmark.circle.fill" : "info.circle.fill",
                        message: feedbackMessage.text,
                        cornerRadius: 10
                    )
                }

                if status != .granted {
                    Button(L10n.string("onboarding.action.reset_tcc", language: language), action: resetAction)
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        }
    }

    private func statusBadge(for status: TCCPermissionStatus) -> some View {
        let key: String
        let tone: GlassSurfaceTone
        switch status {
        case .granted:
            key = "tcc.status.granted"
            tone = .success
        case .denied:
            key = "tcc.status.denied"
            tone = .error
        case .notDetermined, .targetNotRunning:
            key = "tcc.status.not_determined"
            tone = .warning
        }
        return GlassStatusBadge(L10n.string(key, language: language), tone: tone)
    }

    private var footerControls: some View {
        HStack {
            if viewModel.currentStep != .welcome {
                Button(L10n.string("onboarding.action.back", language: language)) {
                    viewModel.previousStep()
                }
            }

            Spacer()

            if (viewModel.currentStep == .accessibility && !viewModel.isAccessibilityGranted)
                || viewModel.currentStep == .screenRecording
                || viewModel.currentStep == .automation {
                Button(L10n.string("onboarding.action.skip_for_now", language: language)) {
                    viewModel.nextStep()
                }
                .buttonStyle(.bordered)
            }

            if viewModel.isLastStep {
                Button(L10n.string("onboarding.action.finish", language: language)) {
                    viewModel.finishOnboarding()
                    controller?.close()
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button(L10n.string("common.continue", language: language)) {
                    viewModel.nextStep()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.currentStep == .accessibility && !viewModel.isAccessibilityGranted)
            }
        }
    }

    private func localizedEdgeName(_ edge: StagesBarEdge) -> String {
        switch edge {
        case .left: return L10n.string("stages_edge.left", language: language)
        case .right: return L10n.string("stages_edge.right", language: language)
        case .bottom: return L10n.string("stages_edge.bottom", language: language)
        case .top: return L10n.string("stages_edge.top", language: language)
        }
    }

    private func localizedPresetName(_ kind: BuiltInShortcutPresetKind) -> String {
        L10n.string("shortcut.preset.\(kind.rawValue)", language: language, fallback: kind.displayName)
    }

    private func stepStatusSymbol(for step: OnboardingStep) -> String {
        switch step {
        case .welcome, .quickSetup:
            return step.symbolName
        case .accessibility:
            return viewModel.isAccessibilityGranted ? "checkmark.circle.fill" : step.symbolName
        case .screenRecording:
            return viewModel.isScreenRecordingGranted ? "checkmark.circle.fill" : step.symbolName
        case .automation:
            return viewModel.isAutomationGranted ? "checkmark.circle.fill" : step.symbolName
        }
    }

    private func stepStatusColor(for step: OnboardingStep) -> Color {
        switch step {
        case .accessibility:
            return viewModel.isAccessibilityGranted
                ? ObsidianTheme.accentText(for: colorScheme)
                : ObsidianTheme.warning(for: colorScheme)
        case .screenRecording:
            return viewModel.isScreenRecordingGranted ? ObsidianTheme.accentText(for: colorScheme) : .secondary
        case .automation:
            return viewModel.isAutomationGranted ? ObsidianTheme.accentText(for: colorScheme) : .secondary
        case .welcome, .quickSetup:
            return viewModel.currentStep == step ? ObsidianTheme.accentText(for: colorScheme) : .secondary
        }
    }
}
