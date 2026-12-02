import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import Foundation
import Observation

/// PermissionFlow-style onboarding steps.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome = 0
    case accessibility = 1
    case screenRecording = 2
    case automation = 3
    case quickSetup = 4

    public var id: Int { rawValue }

    public var titleLocalizationKey: String {
        switch self {
        case .welcome: return "onboarding.step.welcome.title"
        case .accessibility: return "onboarding.step.accessibility.title"
        case .screenRecording: return "onboarding.step.screen_recording.title"
        case .automation: return "onboarding.step.automation.title"
        case .quickSetup: return "onboarding.step.quick_setup.title"
        }
    }

    public var subtitleLocalizationKey: String {
        switch self {
        case .welcome: return "onboarding.step.welcome.subtitle"
        case .accessibility: return "onboarding.step.accessibility.subtitle"
        case .screenRecording: return "onboarding.step.screen_recording.subtitle"
        case .automation: return "onboarding.step.automation.subtitle"
        case .quickSetup: return "onboarding.step.quick_setup.subtitle"
        }
    }

    public var symbolName: String {
        switch self {
        case .welcome: return "sparkles.rectangle.stack"
        case .accessibility: return "hand.raised.circle"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .automation: return "gearshape.2"
        case .quickSetup: return "slider.horizontal.3"
        }
    }
}

/// `@MainActor @Observable` state machine driving the PermissionFlow-style onboarding UI.
@MainActor
@Observable
public final class OnboardingViewModel {
    public var currentStep: OnboardingStep = .welcome
    public var selectedLanguage: AppLanguage {
        didSet {
            preferencesStore.languageOverride = selectedLanguage
            onLanguageChanged?(selectedLanguage)
        }
    }
    public var selectedPresetKind: BuiltInShortcutPresetKind = .openStageDefault {
        didSet {
            if !isSyncingFromPreferences {
                didModifyPresetInSession = true
            }
        }
    }
    public var selectedKeyboardFlavor: ShortcutKeyboardFlavor = .standard
    public var selectedStagesBarEdge: StagesBarEdge {
        didSet {
            guard !isSyncingFromPreferences else { return }
            didModifyStagesBarEdgeInSession = true
            var config = preferencesStore.stagesBarConfiguration
            config.edge = selectedStagesBarEdge
            preferencesStore.stagesBarConfiguration = config
            onStagesBarEdgeChanged?(selectedStagesBarEdge)
        }
    }
    public private(set) var launchAtLoginEnabled: Bool
    public private(set) var lastStatusMessage: String?
    public private(set) var lastStatusIsError: Bool = false
    public private(set) var isTestingAutomation: Bool = false
    public private(set) var automationFeedbackMessage: String?
    public private(set) var automationFeedbackIsSuccess: Bool = false

    @ObservationIgnored
    public let permissionsManager: PermissionsManager
    @ObservationIgnored
    public let launchAtLogin: any LaunchAtLoginControlling
    @ObservationIgnored
    public let shortcutPresetStore: ShortcutPresetStore
    @ObservationIgnored
    public let hotkeyRouter: HotkeyRouter?
    @ObservationIgnored
    public let trackpadMonitor: RawTrackpadGestureMonitor?
    @ObservationIgnored
    public let preferencesStore: SettingsPreferencesStore
    @ObservationIgnored
    public let symbolLoader: CustomSymbolLoader
    @ObservationIgnored
    public var onStagesBarEdgeChanged: ((StagesBarEdge) -> Void)?
    @ObservationIgnored
    public var onLanguageChanged: ((AppLanguage) -> Void)?
    @ObservationIgnored
    public var onCompleted: (() -> Void)?
    @ObservationIgnored
    public var onTryStagesBar: (() -> Void)?
    @ObservationIgnored
    public var onTrySnapWheel: (() -> Void)?
    @ObservationIgnored
    public var onTrySwitcher: (() -> Void)?
    @ObservationIgnored
    private var isSyncingFromPreferences: Bool = false
    @ObservationIgnored
    private var didModifyPresetInSession: Bool = false
    @ObservationIgnored
    private var didModifyStagesBarEdgeInSession: Bool = false

    public init(
        permissionsManager: PermissionsManager,
        launchAtLogin: any LaunchAtLoginControlling,
        shortcutPresetStore: ShortcutPresetStore,
        hotkeyRouter: HotkeyRouter? = nil,
        trackpadMonitor: RawTrackpadGestureMonitor? = nil,
        preferencesStore: SettingsPreferencesStore,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        onStagesBarEdgeChanged: ((StagesBarEdge) -> Void)? = nil,
        onCompleted: (() -> Void)? = nil,
        onLanguageChanged: ((AppLanguage) -> Void)? = nil
    ) {
        self.permissionsManager = permissionsManager
        self.launchAtLogin = launchAtLogin
        self.shortcutPresetStore = shortcutPresetStore
        self.hotkeyRouter = hotkeyRouter
        self.trackpadMonitor = trackpadMonitor
        self.preferencesStore = preferencesStore
        self.symbolLoader = symbolLoader
        self.selectedLanguage = preferencesStore.languageOverride
        self.selectedStagesBarEdge = preferencesStore.stagesBarConfiguration.edge
        self.launchAtLoginEnabled = launchAtLogin.isEnabled
        self.onStagesBarEdgeChanged = onStagesBarEdgeChanged
        self.onCompleted = onCompleted
        self.onLanguageChanged = onLanguageChanged

        let activePreset = shortcutPresetStore.loadActivePreset()
        self.selectedKeyboardFlavor = activePreset.keyboardFlavor
        if let kind = BuiltInShortcutPresetKind(rawValue: activePreset.id) {
            self.selectedPresetKind = kind
        }
    }

    public var snapshot: TCCPermissionSnapshot {
        permissionsManager.snapshot
    }

    public var recoveryState: AccessibilityRecoveryState {
        permissionsManager.accessibilityRecoveryState
    }

    public var isAccessibilityGranted: Bool {
        permissionsManager.snapshot.accessibility == .granted
    }

    public var isScreenRecordingGranted: Bool {
        permissionsManager.snapshot.screenRecording == .granted
    }

    public var isAutomationGranted: Bool {
        permissionsManager.snapshot.automation == .granted
    }

    public var canContinueCurrentStep: Bool {
        switch currentStep {
        case .accessibility:
            return isAccessibilityGranted
        case .welcome, .screenRecording, .automation, .quickSetup:
            return true
        }
    }

    public var isLastStep: Bool {
        currentStep == .quickSetup
    }

    public func refreshPermissions() async {
        _ = await permissionsManager.refreshAll(includeAutomation: false)
        launchAtLogin.refresh()
        launchAtLoginEnabled = launchAtLogin.isEnabled
    }

    public func refreshAllPermissionsIncludingAutomation() async {
        _ = await permissionsManager.refreshAll(includeAutomation: true)
        launchAtLogin.refresh()
        launchAtLoginEnabled = launchAtLogin.isEnabled
    }

    @discardableResult
    public func testBrowserAutomation() async -> TCCPermissionStatus {
        isTestingAutomation = true
        automationFeedbackMessage = nil
        let status = await requestAutomation()
        isTestingAutomation = false

        switch status {
        case .granted:
            automationFeedbackIsSuccess = true
            automationFeedbackMessage = L10n.string("onboarding.automation.feedback_granted", language: selectedLanguage)
        case .denied:
            automationFeedbackIsSuccess = false
            automationFeedbackMessage = L10n.string("onboarding.automation.feedback_denied", language: selectedLanguage)
        case .notDetermined:
            automationFeedbackIsSuccess = false
            automationFeedbackMessage = L10n.string("onboarding.automation.feedback_not_determined", language: selectedLanguage)
        case .targetNotRunning:
            automationFeedbackIsSuccess = false
            automationFeedbackMessage = L10n.string("onboarding.automation.feedback_not_running", language: selectedLanguage)
        }
        return status
    }

    public func resetPermissionAndReopen(_ kind: TCCPermissionKind) async {
        _ = await permissionsManager.resetAndRefreshPermission(kind)
        switch kind {
        case .accessibility:
            _ = requestAccessibility()
            openAccessibilitySettings()
        case .screenRecording:
            _ = requestScreenRecording()
            openScreenRecordingSettings()
        case .automation:
            _ = await testBrowserAutomation()
        }
    }

    /// Synchronizes observable language & edge selections with `preferencesStore`
    /// and notifies `onLanguageChanged`.
    public func syncFromPreferences() {
        isSyncingFromPreferences = true
        defer { isSyncingFromPreferences = false }
        didModifyPresetInSession = false
        didModifyStagesBarEdgeInSession = false

        let storeLanguage = preferencesStore.languageOverride
        if selectedLanguage != storeLanguage {
            selectedLanguage = storeLanguage
        } else {
            onLanguageChanged?(storeLanguage)
        }
        let storeEdge = preferencesStore.stagesBarConfiguration.edge
        if selectedStagesBarEdge != storeEdge {
            selectedStagesBarEdge = storeEdge
        }
        let activePreset = shortcutPresetStore.loadActivePreset()
        if selectedKeyboardFlavor != activePreset.keyboardFlavor {
            selectedKeyboardFlavor = activePreset.keyboardFlavor
        }
        if let kind = BuiltInShortcutPresetKind(rawValue: activePreset.id),
           selectedPresetKind != kind {
            selectedPresetKind = kind
        }
    }

    public func reportStatus(_ message: String, isError: Bool) {
        lastStatusMessage = message
        lastStatusIsError = isError
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLogin.setEnabled(enabled)
            launchAtLoginEnabled = launchAtLogin.isEnabled
            lastStatusMessage = nil
            lastStatusIsError = false
        } catch {
            launchAtLoginEnabled = launchAtLogin.isEnabled
            lastStatusMessage = error.localizedDescription
            lastStatusIsError = true
        }
    }

    @discardableResult
    public func requestAccessibility() -> Bool {
        permissionsManager.requestAccessibilityPrompt()
    }

    public var onAccessibilitySettingsOpened: (@MainActor () -> Void)?

    public func openAccessibilitySettings() {
        permissionsManager.openSystemSettings(for: .accessibility)
        onAccessibilitySettingsOpened?()
    }

    @discardableResult
    public func requestScreenRecording() -> Bool {
        permissionsManager.requestScreenRecording()
    }

    public func openScreenRecordingSettings() {
        permissionsManager.openSystemSettings(for: .screenRecording)
    }

    @discardableResult
    public func requestAutomation(bundleIdentifier: String? = nil) async -> TCCPermissionStatus {
        await permissionsManager.requestAutomation(bundleIdentifier: bundleIdentifier)
    }

    public func openAutomationSettings() {
        permissionsManager.openSystemSettings(for: .automation)
    }

    public func installAppToApplicationsFolder() {
        let lang = selectedLanguage
        Task { @MainActor [weak self] in
            let outcome = await AppBundleInstaller.installToApplicationsFolder(language: lang)
            self?.lastStatusIsError = !outcome.success
            self?.lastStatusMessage = outcome.message
        }
    }

    public func applyQuickSetupPreset(_ kind: BuiltInShortcutPresetKind) {
        selectedPresetKind = kind
        do {
            let preset = try shortcutPresetStore.resetToBuiltIn(kind, keyboardFlavor: selectedKeyboardFlavor)
            hotkeyRouter?.applyPreset(preset)
            trackpadMonitor?.applyBindings(preset.gestureBindings)
            lastStatusMessage = nil
            lastStatusIsError = false
        } catch {
            lastStatusMessage = error.localizedDescription
            lastStatusIsError = true
        }
    }

    public func applyQuickSetupKeyboardFlavor(_ flavor: ShortcutKeyboardFlavor) {
        selectedKeyboardFlavor = flavor
        do {
            let current = shortcutPresetStore.loadActivePreset()
            let updated = current.applyingKeyboardFlavor(flavor)
            try shortcutPresetStore.saveActivePreset(updated)
            hotkeyRouter?.applyPreset(updated)
            trackpadMonitor?.applyBindings(updated.gestureBindings)
            lastStatusMessage = nil
            lastStatusIsError = false
        } catch {
            lastStatusMessage = error.localizedDescription
            lastStatusIsError = true
        }
    }

    public func nextStep() {
        guard let next = OnboardingStep(rawValue: currentStep.rawValue + 1) else {
            finishOnboarding()
            return
        }
        currentStep = next
    }

    public func previousStep() {
        guard let prev = OnboardingStep(rawValue: currentStep.rawValue - 1) else { return }
        currentStep = prev
    }

    public func finishOnboarding() {
        let isFirstRun = !preferencesStore.onboardingCompleted
        if isFirstRun || didModifyPresetInSession {
            applyQuickSetupPreset(selectedPresetKind)
        }
        if isFirstRun || didModifyStagesBarEdgeInSession {
            var config = preferencesStore.stagesBarConfiguration
            config.edge = selectedStagesBarEdge
            preferencesStore.stagesBarConfiguration = config
            onStagesBarEdgeChanged?(selectedStagesBarEdge)
        }
        didModifyPresetInSession = false
        didModifyStagesBarEdgeInSession = false
        preferencesStore.onboardingCompleted = true
        onCompleted?()
    }
}

// MARK: - Interactive Onboarding Sandbox State (#29)

public enum OnboardingSandboxTaskKind: String, CaseIterable, Identifiable, Sendable {
    case exploreStages
    case arrangeLayout
    case trySnapWheel
    case chooseKeyboardPreset
    case previewSwitcher

    public var id: String { rawValue }
}

public struct OnboardingSandboxCard: Identifiable, Sendable, Equatable {
    public let id: String
    public let appName: String
    public let windowTitle: String
    public let symbolName: String
    public var stageIndex: Int

    public init(id: String, appName: String, windowTitle: String, symbolName: String, stageIndex: Int) {
        self.id = id
        self.appName = appName
        self.windowTitle = windowTitle
        self.symbolName = symbolName
        self.stageIndex = stageIndex
    }
}

@MainActor
@Observable
public final class OnboardingSandboxState {
    public var activeStageIndex: Int = 1
    public var stageCount: Int = 3
    public var selectedLayoutMode: DefaultWindowMode = .bentoBox
    public var activeSnapSector: String = "left"
    public var selectedKeyboardFlavor: ShortcutKeyboardFlavor
    public var switcherQuery: String = ""
    public var mockCards: [OnboardingSandboxCard] = [
        OnboardingSandboxCard(id: "safari", appName: "Safari", windowTitle: "OpenStage Docs", symbolName: "safari", stageIndex: 1),
        OnboardingSandboxCard(id: "xcode", appName: "Xcode", windowTitle: "LayoutEngine.swift", symbolName: "hammer", stageIndex: 1),
        OnboardingSandboxCard(id: "notes", appName: "Notes", windowTitle: "Sprint Checklist", symbolName: "note.text", stageIndex: 2)
    ]
    public var completedTasks: Set<OnboardingSandboxTaskKind> = []

    public init(keyboardFlavor: ShortcutKeyboardFlavor = .standard) {
        self.selectedKeyboardFlavor = keyboardFlavor
    }

    public var activeStageCards: [OnboardingSandboxCard] {
        mockCards.filter { $0.stageIndex == activeStageIndex }
    }

    public var filteredSwitcherCards: [OnboardingSandboxCard] {
        let q = switcherQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return mockCards }
        return mockCards.filter {
            $0.appName.localizedCaseInsensitiveContains(q)
                || $0.windowTitle.localizedCaseInsensitiveContains(q)
        }
    }

    public func switchStage(_ index: Int) {
        guard (1...stageCount).contains(index) else { return }
        activeStageIndex = index
        completedTasks.insert(.exploreStages)
    }

    public func addStage() {
        stageCount = min(6, stageCount + 1)
        activeStageIndex = stageCount
        completedTasks.insert(.exploreStages)
    }

    public func moveCard(_ cardID: String, toStage index: Int) {
        guard (1...stageCount).contains(index),
              let idx = mockCards.firstIndex(where: { $0.id == cardID }) else { return }
        mockCards[idx].stageIndex = index
        completedTasks.insert(.exploreStages)
    }

    public func selectLayoutMode(_ mode: DefaultWindowMode) {
        selectedLayoutMode = mode
        completedTasks.insert(.arrangeLayout)
    }

    public func triggerSnapSector(_ sector: String) {
        activeSnapSector = sector
        completedTasks.insert(.trySnapWheel)
    }

    public func selectKeyboardFlavor(_ flavor: ShortcutKeyboardFlavor) {
        selectedKeyboardFlavor = flavor
        completedTasks.insert(.chooseKeyboardPreset)
    }

    public func updateSwitcherQuery(_ query: String) {
        switcherQuery = query
        completedTasks.insert(.previewSwitcher)
    }

    public func markSwitcherPreviewed() {
        completedTasks.insert(.previewSwitcher)
    }
}
