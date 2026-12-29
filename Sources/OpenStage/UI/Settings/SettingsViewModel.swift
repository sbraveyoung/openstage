import AppKit
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation
import Observation

/// Unified `@MainActor @Observable` view model driving all 12 Settings panels
/// directly from live M0–M7 stores and M8 `SettingsPreferencesStore` / `SettingsBackupCoordinator`.
@MainActor
@Observable
public final class SettingsViewModel {
    public var selectedPanel: SettingsPanelID
    public var selectedAppsTab: AppsSettingsTab = .routing
    public var selectedExtensionsTab: ExtensionsSettingsTab = .modules
    public var isWindowPinnedOnTop: Bool = false
    public var isSettingsWindowPresented: Bool = false
    public var searchText: String = ""
    public var statusMessage: String?
    public var errorMessage: String?
    public var diagnosticsSnapshot: RuntimeDiagnosticsSnapshot

    // MARK: - Live Subsystem References
    @ObservationIgnored
    public let preferencesStore: SettingsPreferencesStore
    @ObservationIgnored
    public let backupCoordinator: SettingsBackupCoordinator
    @ObservationIgnored
    public let permissionsManager: PermissionsManager
    @ObservationIgnored
    public let launchAtLogin: any LaunchAtLoginControlling
    @ObservationIgnored
    public let stageManager: StageManager
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let monitorManager: MonitorManager
    @ObservationIgnored
    public let monitorNicknameStore: MonitorNicknameStore
    @ObservationIgnored
    public let displaySpacingConfig: DisplaySpacingConfiguration
    @ObservationIgnored
    public let savedSetupLibrary: SavedSetupLibrary
    @ObservationIgnored
    public let workspaceRestoreEngine: WorkspaceRestoreEngine
    @ObservationIgnored
    public let continuityCoordinator: WorkspaceContinuityCoordinator
    @ObservationIgnored
    public let snapWheelConfigStore: SnapWheelConfigStore
    @ObservationIgnored
    public private(set) var snapWheelEditorViewModel: SnapWheelEditorViewModel
    @ObservationIgnored
    public let snapWheelEditorPresenter: SnapWheelLayoutEditorPresenter
    @ObservationIgnored
    public let switcherController: SwitcherController
    @ObservationIgnored
    public let tabbedPresetStore: TabbedLayoutPresetStore
    @ObservationIgnored
    public let aiStagingManager: AIStagingManager
    @ObservationIgnored
    public let aiPromptLibrary: AIPromptLibrary
    @ObservationIgnored
    public let byoAITransport: BYOAIStagingTransport
    @ObservationIgnored
    public let userActionLibrary: UserActionLibrary
    @ObservationIgnored
    public let userActionRunner: UserActionRunner
    @ObservationIgnored
    public let appRoutingRuleStore: AppRoutingRuleStore
    @ObservationIgnored
    public let popupApps: PopupApps
    @ObservationIgnored
    public let stageExcludedApps: StageExcludedApps
    @ObservationIgnored
    public let tileIgnoredApps: TileIgnoredApps
    @ObservationIgnored
    public let windowBehaviorRules: WindowBehaviorRules
    @ObservationIgnored
    public let stageWindowPolicy: RuleBackedStageWindowPolicy
    @ObservationIgnored
    public let shortcutPresetStore: ShortcutPresetStore
    @ObservationIgnored
    public let hotkeyRouter: HotkeyRouter
    @ObservationIgnored
    public let symbolicHotKeyGuard: any SymbolicHotKeyGuarding
    @ObservationIgnored
    public let trackpadMonitor: RawTrackpadGestureMonitor
    @ObservationIgnored
    public let multitouchWatcher: any MultitouchDeviceWatching
    @ObservationIgnored
    public let symbolLoader: CustomSymbolLoader
    @ObservationIgnored
    public let magicKeyManager: MagicKeyManager?
    @ObservationIgnored
    public let dailyRhythmManager: DailyRhythmManager?
    @ObservationIgnored
    public let singleWindowRemoteManager: SingleWindowRemoteManager?
    @ObservationIgnored
    public let callbacks: SettingsCallbacks
    @ObservationIgnored
    public var onLanguageChanged: ((AppLanguage) -> Void)?

    // MARK: - Focus Intelligence & Habit Radar (Feature 005 Wave 3)
    @ObservationIgnored
    public var focusTracker: StageFocusTimeTracker?
    @ObservationIgnored
    public var ambientSoundscape: (any AmbientSoundscapeSynthesizing)?
    @ObservationIgnored
    public var onFocusIntelligenceChanged: (() -> Void)?
    @ObservationIgnored
    public var onPreviewDailyWrapUp: (() -> Void)?
    @ObservationIgnored
    public var onPreviewStagePrinciples: ((UUID) -> Void)?
    @ObservationIgnored
    public var onPerformFocusSafeRecovery: (() -> Void)?
    public var isAmbientSoundscapePlaying: Bool = false

    // MARK: - UI Observable Mirrors / Drafts
    public var launchAtLoginEnabled: Bool = false
    public var apiKeyInput: String = ""
    public private(set) var hasStoredAPIKey: Bool = false
    public private(set) var activeAIProvider: AIProviderKind = .openAI
    public var aiEndpointURLInput: String = ""
    public var aiModelInput: String = "gpt-4o"
    public private(set) var isTestingAIConnection: Bool = false
    public private(set) var aiConnectionTestMessage: String?
    public private(set) var aiConnectionTestSucceeded: Bool = false

    // MARK: - Extensions, Ritual Packs & Open Control Plane
    @ObservationIgnored
    public var ritualPackEngine: RitualPackEngine?
    @ObservationIgnored
    public var eventBus: OpenStageEventBus?
    public var ritualPacksRevision: UInt64 = 0
    public var recentControlEvents: [OpenStageEvent] = []
    public var eventSubscriberCount: Int = 0
    public var isControlPlaneListening: Bool = false
    public var isGeneratingAIPack: Bool = false
    public var aiGeneratedPackDraft: RitualPackRecord?
    public var aiPackGeneratorUsedAI: Bool = false
    public var aiPackGeneratorError: String?
    public var cliSocketPathDisplay: String = ""
    public var eventsSocketPathDisplay: String = ""

    @ObservationIgnored
    public var onTriggerRitualPack: ((String) -> Void)?
    @ObservationIgnored
    public var onImportRitualPackURL: ((URL) -> Void)?
    @ObservationIgnored
    public var onExportRitualPack: ((UUID?) -> Void)?
    @ObservationIgnored
    public var onGenerateRitualPackWithAI: ((String) async -> Void)?
    @ObservationIgnored
    public var onTestExternalSurface: ((String) -> Void)?
    @ObservationIgnored
    public var onDismissExternalSurfaces: (() -> Void)?
    @ObservationIgnored
    public var onControlPlanePolicyChanged: ((Bool, Bool) -> Void)?
    @ObservationIgnored
    public var onClearControlEvents: (() -> Void)?

    public func mcpConfigSnippetJSON(executablePath: String? = nil) -> String {
        let resolvedBinary = executablePath
            ?? Bundle.main.executableURL?.path
            ?? "/Applications/OpenStage.app/Contents/MacOS/OpenStage"
        let obj: [String: Any] = [
            "mcpServers": [
                "openstage": [
                    "command": resolvedBinary,
                    "args": ["--mcp"]
                ]
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "{}"
    }

    public func syncRitualPacksState() {
        ritualPacksRevision &+= 1
        if let bus = eventBus {
            recentControlEvents = Array(bus.recentEvents().suffix(20).reversed())
            eventSubscriberCount = bus.activeSubscriberCount
            isControlPlaneListening = bus.isListening
        }
    }

    // MARK: - AI Staging 2.0 & Smart Context Triggers
    public var contextTriggerConfig: ContextTriggerConfigurationRecord = .default
    public var isMeetingShieldActive: Bool = false
    public var activeMeetingBundleID: String?
    public var ultradianContinuousMinutes: Int = 0
    public var meetingBundleIDsInput: String = ContextTriggerConfigurationRecord.defaultMeetingBundleIDs.joined(separator: ", ")

    @ObservationIgnored
    public var onContextTriggerConfigChanged: ((ContextTriggerConfigurationRecord) -> Void)?

    public private(set) var activeShortcutPreset: ShortcutPreset
    public private(set) var customShortcutPresets: [ShortcutPreset] = []
    public private(set) var magicKeyConfiguration: MagicKeyConfiguration
    public private(set) var trackpadConnectedCount: Int = 0
    public private(set) var deniedBrowserAutomationBundleIDs: [String] = []
    public private(set) var lastDeniedWorkspaceSetupID: UUID?
    public private(set) var updateStatusSnapshot: UpdateCheckStatusSnapshot = UpdateCheckStatusSnapshot()

    // Revision ticker so non-@Observable stores trigger clean SwiftUI refreshes after mutations
    public private(set) var storeRevision: UInt64 = 0

    // MARK: - External Display Control (Feature 005 Wave 2)

    public struct ExternalDisplayControlMonitorState: Sendable, Equatable, Identifiable {
        public var id: String { displayKey }
        public var displayKey: String
        public var ddcSupported: Bool
        public var ddcStatusReason: String?
        public var brightness: Int
        public var brightnessMaximum: Int
        public var contrast: Int
        public var contrastMaximum: Int
        public var volume: Int
        public var volumeMaximum: Int
        public var inputSource: DisplayInputSourcePreset?
        public var softwareDimOpacity: Double
        public var warmPreset: DisplayWarmPreset
        public var warmTintOpacity: Double
        public var availableModes: [DisplayResolutionPresetRecord]
        public var currentMode: DisplayResolutionPresetRecord?

        public init(
            displayKey: String,
            ddcSupported: Bool = false,
            ddcStatusReason: String? = nil,
            brightness: Int = 70,
            brightnessMaximum: Int = 100,
            contrast: Int = 75,
            contrastMaximum: Int = 100,
            volume: Int = 50,
            volumeMaximum: Int = 100,
            inputSource: DisplayInputSourcePreset? = nil,
            softwareDimOpacity: Double = 0.0,
            warmPreset: DisplayWarmPreset = .daylight,
            warmTintOpacity: Double = 0.0,
            availableModes: [DisplayResolutionPresetRecord] = [],
            currentMode: DisplayResolutionPresetRecord? = nil
        ) {
            self.displayKey = displayKey
            self.ddcSupported = ddcSupported
            self.ddcStatusReason = ddcStatusReason
            self.brightness = min(max(0, brightness), 100)
            self.brightnessMaximum = max(1, brightnessMaximum)
            self.contrast = min(max(0, contrast), 100)
            self.contrastMaximum = max(1, contrastMaximum)
            self.volume = min(max(0, volume), 100)
            self.volumeMaximum = max(1, volumeMaximum)
            self.inputSource = inputSource
            self.softwareDimOpacity = PerDisplayControlPreferenceRecord.clampOpacity(
                softwareDimOpacity,
                max: PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity
            )
            self.warmPreset = warmPreset
            self.warmTintOpacity = PerDisplayControlPreferenceRecord.clampOpacity(
                warmTintOpacity,
                max: PerDisplayControlPreferenceRecord.maxWarmTintOpacity
            )
            self.availableModes = availableModes
            self.currentMode = currentMode
        }
    }

    public var displayControlConfig: DisplayControlConfigurationRecord = .default
    public var displayControlStatesByKey: [String: ExternalDisplayControlMonitorState] = [:]
    public var pendingDisplayModeRevertToken: DisplayModeApplyToken?
    public var pendingDisplayModeRevertSeconds: Int = 0
    public var displayControlWarningMessage: String?
    public var isProbingExternalDisplays: Bool = false

    @ObservationIgnored
    public var onDisplayControlRefreshRequested: (() async -> Void)?
    @ObservationIgnored
    public var onDisplayControlBrightnessChanged: ((String, Int) -> Void)?
    @ObservationIgnored
    public var onDisplayControlContrastChanged: ((String, Int) -> Void)?
    @ObservationIgnored
    public var onDisplayControlVolumeChanged: ((String, Int) -> Void)?
    @ObservationIgnored
    public var onDisplayControlInputSourceSelected: ((String, DisplayInputSourcePreset) -> Void)?
    @ObservationIgnored
    public var onDisplayControlSoftwareDimChanged: ((String, Double) -> Void)?
    @ObservationIgnored
    public var onDisplayControlWarmPresetSelected: ((String, DisplayWarmPreset) -> Void)?
    @ObservationIgnored
    public var onDisplayControlResolutionSelected: ((String, DisplayResolutionPresetRecord) -> Void)?
    @ObservationIgnored
    public var onDisplayControlConfirmResolution: (() -> Void)?
    @ObservationIgnored
    public var onDisplayControlRevertResolution: (() -> Void)?
    @ObservationIgnored
    public var onDisplayControlKeyTakeoverChanged: ((Bool) -> Void)?
    @ObservationIgnored
    public var onDisplayControlRestoreLayoutOnReconnectChanged: ((Bool) -> Void)?
    @ObservationIgnored
    public var onDisplayControlSaveArrangementRequested: (() -> Void)?

    public func displayControlState(forDisplayKey displayKey: String) -> ExternalDisplayControlMonitorState {
        if let existing = displayControlStatesByKey[displayKey] {
            return existing
        }
        let pref = displayControlConfig.preference(forDisplayKey: displayKey)
        return ExternalDisplayControlMonitorState(
            displayKey: displayKey,
            contrast: pref.lastKnownContrast ?? 75,
            volume: pref.lastKnownVolume ?? 50,
            inputSource: pref.lastInputSourceCode.flatMap(DisplayInputSourcePreset.init(rawValue:)),
            softwareDimOpacity: pref.softwareDimOpacity,
            warmPreset: pref.warmPreset,
            warmTintOpacity: pref.warmTintOpacity
        )
    }

    public func setDisplayControlBrightness(_ value: Int, forDisplayKey displayKey: String) {
        let clamped = min(max(0, value), 100)
        var state = displayControlState(forDisplayKey: displayKey)
        state.brightness = clamped
        displayControlStatesByKey[displayKey] = state
        onDisplayControlBrightnessChanged?(displayKey, clamped)
        storeRevision &+= 1
    }

    public func setDisplayControlContrast(_ value: Int, forDisplayKey displayKey: String) {
        let clamped = min(max(0, value), 100)
        var state = displayControlState(forDisplayKey: displayKey)
        state.contrast = clamped
        displayControlStatesByKey[displayKey] = state
        onDisplayControlContrastChanged?(displayKey, clamped)
        storeRevision &+= 1
    }

    public func setDisplayControlVolume(_ value: Int, forDisplayKey displayKey: String) {
        let clamped = min(max(0, value), 100)
        var state = displayControlState(forDisplayKey: displayKey)
        state.volume = clamped
        displayControlStatesByKey[displayKey] = state
        onDisplayControlVolumeChanged?(displayKey, clamped)
        storeRevision &+= 1
    }

    public func setDisplayControlInputSource(_ preset: DisplayInputSourcePreset, forDisplayKey displayKey: String) {
        var state = displayControlState(forDisplayKey: displayKey)
        state.inputSource = preset
        displayControlStatesByKey[displayKey] = state
        onDisplayControlInputSourceSelected?(displayKey, preset)
        storeRevision &+= 1
    }

    public func setDisplayControlSoftwareDim(_ opacity: Double, forDisplayKey displayKey: String) {
        let clamped = PerDisplayControlPreferenceRecord.clampOpacity(
            opacity,
            max: PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity
        )
        var state = displayControlState(forDisplayKey: displayKey)
        state.softwareDimOpacity = clamped
        displayControlStatesByKey[displayKey] = state
        onDisplayControlSoftwareDimChanged?(displayKey, clamped)
        storeRevision &+= 1
    }

    public func setDisplayControlWarmPreset(_ preset: DisplayWarmPreset, forDisplayKey displayKey: String) {
        var state = displayControlState(forDisplayKey: displayKey)
        state.warmPreset = preset
        state.warmTintOpacity = preset.warmTintOpacity
        state.softwareDimOpacity = preset.softwareDimOpacity
        displayControlStatesByKey[displayKey] = state
        onDisplayControlWarmPresetSelected?(displayKey, preset)
        storeRevision &+= 1
    }

    public func selectDisplayControlResolution(_ mode: DisplayResolutionPresetRecord, forDisplayKey displayKey: String) {
        onDisplayControlResolutionSelected?(displayKey, mode)
        storeRevision &+= 1
    }

    public func confirmPendingDisplayResolution() {
        onDisplayControlConfirmResolution?()
        storeRevision &+= 1
    }

    public func revertPendingDisplayResolution() {
        onDisplayControlRevertResolution?()
        storeRevision &+= 1
    }

    public func setDisplayControlNativeKeyTakeover(_ enabled: Bool) {
        displayControlConfig.nativeKeyTakeoverEnabled = enabled
        onDisplayControlKeyTakeoverChanged?(enabled)
        storeRevision &+= 1
    }

    public func setDisplayControlRestoreLayoutOnReconnect(_ enabled: Bool) {
        displayControlConfig.restoreLayoutOnReconnect = enabled
        onDisplayControlRestoreLayoutOnReconnectChanged?(enabled)
        storeRevision &+= 1
    }

    public func saveCurrentDisplayArrangement() {
        onDisplayControlSaveArrangementRequested?()
        storeRevision &+= 1
    }

    public func refreshExternalDisplays() async {
        await onDisplayControlRefreshRequested?()
        storeRevision &+= 1
    }

    public init(
        initialPanel: SettingsPanelID = .general,
        preferencesStore: SettingsPreferencesStore,
        backupCoordinator: SettingsBackupCoordinator,
        permissionsManager: PermissionsManager,
        launchAtLogin: any LaunchAtLoginControlling,
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        monitorManager: MonitorManager,
        monitorNicknameStore: MonitorNicknameStore,
        displaySpacingConfig: DisplaySpacingConfiguration,
        savedSetupLibrary: SavedSetupLibrary,
        workspaceRestoreEngine: WorkspaceRestoreEngine,
        continuityCoordinator: WorkspaceContinuityCoordinator,
        snapWheelConfigStore: SnapWheelConfigStore,
        snapWheelEditorViewModel: SnapWheelEditorViewModel? = nil,
        snapWheelEditorPresenter: SnapWheelLayoutEditorPresenter,
        switcherController: SwitcherController,
        tabbedPresetStore: TabbedLayoutPresetStore,
        aiStagingManager: AIStagingManager,
        aiPromptLibrary: AIPromptLibrary,
        byoAITransport: BYOAIStagingTransport,
        userActionLibrary: UserActionLibrary,
        userActionRunner: UserActionRunner,
        appRoutingRuleStore: AppRoutingRuleStore,
        popupApps: PopupApps,
        stageExcludedApps: StageExcludedApps,
        tileIgnoredApps: TileIgnoredApps,
        windowBehaviorRules: WindowBehaviorRules,
        stageWindowPolicy: RuleBackedStageWindowPolicy,
        shortcutPresetStore: ShortcutPresetStore,
        hotkeyRouter: HotkeyRouter,
        symbolicHotKeyGuard: any SymbolicHotKeyGuarding,
        trackpadMonitor: RawTrackpadGestureMonitor,
        multitouchWatcher: any MultitouchDeviceWatching,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        callbacks: SettingsCallbacks = SettingsCallbacks(),
        magicKeyManager: MagicKeyManager? = nil,
        dailyRhythmManager: DailyRhythmManager? = nil,
        singleWindowRemoteManager: SingleWindowRemoteManager? = nil
    ) {
        self.selectedPanel = initialPanel
        self.preferencesStore = preferencesStore
        self.backupCoordinator = backupCoordinator
        self.permissionsManager = permissionsManager
        self.launchAtLogin = launchAtLogin
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.monitorManager = monitorManager
        self.monitorNicknameStore = monitorNicknameStore
        self.displaySpacingConfig = displaySpacingConfig
        self.savedSetupLibrary = savedSetupLibrary
        self.workspaceRestoreEngine = workspaceRestoreEngine
        self.continuityCoordinator = continuityCoordinator
        self.snapWheelConfigStore = snapWheelConfigStore
        self.snapWheelEditorViewModel = snapWheelEditorViewModel ?? SnapWheelEditorViewModel(
            configStore: snapWheelConfigStore,
            presetStore: tabbedPresetStore,
            symbolLoader: symbolLoader
        )
        self.snapWheelEditorPresenter = snapWheelEditorPresenter
        self.switcherController = switcherController
        self.tabbedPresetStore = tabbedPresetStore
        self.aiStagingManager = aiStagingManager
        self.aiPromptLibrary = aiPromptLibrary
        self.byoAITransport = byoAITransport
        self.userActionLibrary = userActionLibrary
        self.userActionRunner = userActionRunner
        self.appRoutingRuleStore = appRoutingRuleStore
        self.popupApps = popupApps
        self.stageExcludedApps = stageExcludedApps
        self.tileIgnoredApps = tileIgnoredApps
        self.windowBehaviorRules = windowBehaviorRules
        self.stageWindowPolicy = stageWindowPolicy
        self.shortcutPresetStore = shortcutPresetStore
        self.hotkeyRouter = hotkeyRouter
        self.symbolicHotKeyGuard = symbolicHotKeyGuard
        self.trackpadMonitor = trackpadMonitor
        self.multitouchWatcher = multitouchWatcher
        self.symbolLoader = symbolLoader
        self.magicKeyManager = magicKeyManager
        self.dailyRhythmManager = dailyRhythmManager
        self.singleWindowRemoteManager = singleWindowRemoteManager
        self.callbacks = callbacks
        self.activeShortcutPreset = hotkeyRouter.currentPreset
        self.magicKeyConfiguration = magicKeyManager?.configuration ?? preferencesStore.magicKeyConfiguration
        self.diagnosticsSnapshot = callbacks.onDiagnosticsRequested?() ?? RuntimeDiagnosticsSnapshot()

        syncFromLiveStores()
    }

    public func syncFromLiveStores() {
        launchAtLogin.refresh()
        launchAtLoginEnabled = launchAtLogin.isEnabled

        let provider = aiPromptLibrary.providerSettings()
        activeAIProvider = provider.provider
        aiEndpointURLInput = provider.endpointURLString ?? ""
        aiModelInput = provider.modelIdentifier
        hasStoredAPIKey = provider.provider == .appleIntelligence
            ? false
            : byoAITransport.hasAPIKey(for: provider.provider)
        aiStagingManager.privacyOptions = preferencesStore.aiPrivacyOptions

        activeShortcutPreset = hotkeyRouter.currentPreset
        customShortcutPresets = shortcutPresetStore.loadCustomPresets()
        magicKeyConfiguration = magicKeyManager?.configuration ?? preferencesStore.magicKeyConfiguration
        trackpadConnectedCount = multitouchWatcher.connectedDeviceCount
        diagnosticsSnapshot = callbacks.onDiagnosticsRequested?() ?? diagnosticsSnapshot
        updateStatusSnapshot = callbacks.onUpdateStatusSnapshotRequested?() ?? UpdateCheckStatusSnapshot(
            state: updateStatusSnapshot.state,
            isManualCheckResult: updateStatusSnapshot.isManualCheckResult,
            lastCheckedAt: preferencesStore.lastUpdateCheckDate,
            skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
            embeddedCommitSHA: updateStatusSnapshot.embeddedCommitSHA ?? BuildVersionStamp.current().shortCommitSHA
        )
        callbacks.onExcludedAppsChanged?()
        storeRevision &+= 1
        onLanguageChanged?(preferencesStore.languageOverride)
    }

    // MARK: - Panel 1: General & Backup

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLogin.setEnabled(enabled)
            launchAtLoginEnabled = launchAtLogin.isEnabled
            errorMessage = nil
        } catch {
            launchAtLoginEnabled = launchAtLogin.isEnabled
            errorMessage = error.localizedDescription
        }
    }

    public func setShowMenuBarIcon(_ visible: Bool) {
        preferencesStore.showMenuBarIcon = visible
        callbacks.onMenuBarVisibilityChanged?(visible)
    }

    @discardableResult
    public func setMenuBarModuleEnabled(_ module: MenuBarModuleKind, enabled: Bool) -> Bool {
        var config = preferencesStore.menuBarConfiguration
        guard config.setModuleEnabled(module, enabled: enabled) else {
            return false
        }
        preferencesStore.menuBarConfiguration = config
        callbacks.onMenuBarConfigurationChanged?(config)
        storeRevision &+= 1
        return true
    }

    public func moveMenuBarModule(_ source: MenuBarModuleKind, to target: MenuBarModuleKind) {
        var config = preferencesStore.menuBarConfiguration
        config.moveModule(source, beforeOrAt: target)
        preferencesStore.menuBarConfiguration = config
        callbacks.onMenuBarConfigurationChanged?(config)
        storeRevision &+= 1
    }

    public func moveMenuBarModules(fromOffsets source: IndexSet, toOffset destination: Int) {
        var config = preferencesStore.menuBarConfiguration
        config.moveModules(fromOffsets: source, toOffset: destination)
        preferencesStore.menuBarConfiguration = config
        callbacks.onMenuBarConfigurationChanged?(config)
        storeRevision &+= 1
    }

    public func setMenuBarStageIndexStyle(_ style: MenuBarStageIndexStyle) {
        var config = preferencesStore.menuBarConfiguration
        config.stageIndexStyle = style
        preferencesStore.menuBarConfiguration = config
        callbacks.onMenuBarConfigurationChanged?(config)
        storeRevision &+= 1
    }

    private func performFactoryReset() throws {
        try backupCoordinator.resetAllSettingsToDefaults()
        preferencesStore.excludedDisplayKeys = []
        preferencesStore.pinnedDisplayKeys = []
        monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [])
        restoreRecommendedExclusions()
        magicKeyManager?.configuration = preferencesStore.magicKeyConfiguration
        syncFromLiveStores()
        statusMessage = L10n.string(
            "settings.general.factory_reset_done",
            language: preferencesStore.languageOverride,
            fallback: "Settings restored to defaults."
        )
        errorMessage = nil
        storeRevision &+= 1
    }

    public func resetAllSettingsToDefaults() {
        do {
            try performFactoryReset()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setLanguageOverride(_ language: AppLanguage) {
        preferencesStore.languageOverride = language
        storeRevision &+= 1
        onLanguageChanged?(language)
    }

    @discardableResult
    public func exportBackup(to url: URL) -> Bool {
        do {
            _ = try backupCoordinator.exportBackup(to: url)
            statusMessage = L10n.string("backup.export_success", language: preferencesStore.languageOverride)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func importBackup(from url: URL) -> Bool {
        do {
            _ = try backupCoordinator.importBackup(from: url)
            magicKeyManager?.configuration = preferencesStore.magicKeyConfiguration
            syncFromLiveStores()
            statusMessage = L10n.string("backup.import_success", language: preferencesStore.languageOverride)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Panel 2: Stages

    public func setDefaultWindowMode(_ mode: DefaultWindowMode) {
        preferencesStore.defaultWindowMode = mode
        windowBehaviorRules.setDefaultMode(mode)
        storeRevision &+= 1
    }

    public func updateStagesBarConfiguration(_ config: StagesBarConfiguration) {
        preferencesStore.stagesBarConfiguration = config
        callbacks.onStagesBarConfigurationChanged?(config)
        storeRevision &+= 1
    }

    public func setStagesBarPreviewStyle(_ style: StagesBarPreviewStyle) {
        style.save()
        callbacks.onStagesBarPreviewStyleChanged?(style)
        storeRevision &+= 1
    }

    public func setTabStackOverviewAutoShowOnMissionControl(_ enabled: Bool) {
        preferencesStore.tabStackOverviewAutoShowOnMissionControl = enabled
        callbacks.onTabStackOverviewPreferencesChanged?()
        storeRevision &+= 1
    }

    public func setTabStackOverviewPreferThumbnails(_ enabled: Bool) {
        preferencesStore.tabStackOverviewPreferThumbnails = enabled
        callbacks.onTabStackOverviewPreferencesChanged?()
        storeRevision &+= 1
    }

    public func updateTabStackOverviewHotkey(_ combo: ShortcutKeyCombo?) {
        preferencesStore.tabStackOverviewHotkey = combo?.normalizedForMatching
        callbacks.onTabStackOverviewHotkeyChanged?(preferencesStore.tabStackOverviewHotkey)
        storeRevision &+= 1
    }

    public func openTabStackOverview() {
        callbacks.onOpenTabStackOverview?()
    }

    public func conflictDescriptionForTabStackOverview(_ combo: ShortcutKeyCombo) -> String? {
        hotkeyRouter.conflictDescription(
            for: combo,
            excluding: nil,
            excludingPresetID: nil,
            excludingWorkspaceID: nil,
            excludingTabStackOverview: true
        )
    }

    public func setStagesBarFlashOnSwitch(_ enabled: Bool) {
        preferencesStore.stagesBarFlashOnSwitch = enabled
        callbacks.onStagesBarFlashOnSwitchChanged?(enabled)
        storeRevision &+= 1
    }

    public func setStageWindowHideStrategy(_ strategy: StageWindowHideStrategy) {
        preferencesStore.stageWindowHideStrategy = strategy
        callbacks.onStageWindowHideStrategyChanged?(strategy)
        storeRevision &+= 1
    }

    public func setStageSwitchTransitionCurtainEnabled(_ enabled: Bool) {
        preferencesStore.stageSwitchTransitionCurtainEnabled = enabled
        callbacks.onStageSwitchTransitionCurtainChanged?(enabled)
        storeRevision &+= 1
    }

    public func reorderStages(_ orderedIDs: [StageID]) {
        do {
            try stageManager.reorderStages(orderedIDs)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func moveStage(id: StageID, delta: Int) {
        let current = stageManager.stages
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = index + delta
        guard targetIndex >= 0, targetIndex < current.count, targetIndex != index else { return }
        var ids = current.map(\.id)
        let moved = ids.remove(at: index)
        ids.insert(moved, at: targetIndex)
        reorderStages(ids)
    }

    public func createStage(name: String, mode: DefaultWindowMode = .native) async {
        do {
            _ = try await stageManager.createStage(name: name, mode: mode, switchToNewStage: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func renameStage(id: StageID, name: String) {
        do {
            try stageManager.renameStage(id: id, name: name)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setStageMode(id: StageID, mode: DefaultWindowMode) {
        do {
            try stageManager.setStageMode(id: id, mode: mode)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteStage(id: StageID) async {
        do {
            try await stageManager.deleteStage(id: id)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func switchToStage(id: StageID) async {
        do {
            _ = try await stageManager.switchToStage(id, reason: .userAction)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Panel 3: Workspaces

    @discardableResult
    public func captureWorkspace(name: String) async -> SavedSetupRecord? {
        do {
            if let customCapture = callbacks.onCaptureWorkspaceRequested {
                if let captured = await customCapture(name) {
                    errorMessage = nil
                    callbacks.onSavedWorkspaceHotkeysChanged?()
                    storeRevision &+= 1
                    return captured
                }
                return nil
            }
            var capturedDenied: [String] = []
            let record = try await savedSetupLibrary.captureCurrentSetup(
                name: name,
                stageCoordinator: stageManager,
                topologyProvider: monitorManager,
                windowTracker: windowTracker,
                browserScripting: workspaceRestoreEngine.browserScripting,
                missingDisplayPolicy: preferencesStore.workspaceDefaultMissingDisplayPolicy,
                includeBrowserTabs: preferencesStore.workspaceRestoreBrowserTabs,
                onCaptureBrowserOutcomes: { outcomes in
                    capturedDenied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
                }
            )
            deniedBrowserAutomationBundleIDs = capturedDenied
            lastDeniedWorkspaceSetupID = capturedDenied.isEmpty ? nil : record.id
            errorMessage = nil
            callbacks.onSavedWorkspaceHotkeysChanged?()
            storeRevision &+= 1
            return record
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func restoreWorkspace(id: UUID) async {
        guard let setup = savedSetupLibrary.setup(id: id) else {
            errorMessage = SavedSetupLibraryError.setupNotFound(id).localizedDescription
            return
        }
        do {
            let result: WorkspaceRestoreResult
            if let customRestore = callbacks.onRestoreWorkspaceRequested,
               let delegated = await customRestore(id) {
                result = delegated
            } else {
                result = try await workspaceRestoreEngine.restore(
                    setup,
                    missingDisplayPolicyOverride: setup.missingDisplayPolicy
                )
            }
            let denied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: result.browserRestoreOutcomes)
            deniedBrowserAutomationBundleIDs = denied
            lastDeniedWorkspaceSetupID = denied.isEmpty ? nil : id
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func renameWorkspace(id: UUID, to newName: String) {
        do {
            _ = try savedSetupLibrary.rename(id: id, to: newName)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateWorkspaceMissingDisplayPolicy(id: UUID, policy: MissingDisplayPolicy) {
        do {
            _ = try savedSetupLibrary.updateMissingDisplayPolicy(id: id, policy: policy)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateWorkspaceHotkey(_ combo: ShortcutKeyCombo?, id: UUID) {
        do {
            _ = try savedSetupLibrary.updateHotkey(id: id, hotkey: combo)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onSavedWorkspaceHotkeysChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func conflictDescriptionForSavedWorkspace(
        _ combo: ShortcutKeyCombo,
        excludingWorkspaceID: UUID
    ) -> String? {
        hotkeyRouter.conflictDescription(
            for: combo,
            excluding: nil,
            excludingPresetID: nil,
            excludingWorkspaceID: excludingWorkspaceID
        )
    }

    public func deleteWorkspace(id: UUID) {
        do {
            try savedSetupLibrary.delete(id: id)
            if lastDeniedWorkspaceSetupID == id {
                lastDeniedWorkspaceSetupID = nil
                deniedBrowserAutomationBundleIDs = []
            }
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onSavedWorkspaceHotkeysChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDeniedBrowserAutomationBundleIDs(_ bundleIDs: [String], setupID: UUID? = nil) {
        deniedBrowserAutomationBundleIDs = bundleIDs
        lastDeniedWorkspaceSetupID = bundleIDs.isEmpty ? nil : setupID
        storeRevision &+= 1
    }

    public func dismissDeniedAutomationBanner() {
        deniedBrowserAutomationBundleIDs = []
        lastDeniedWorkspaceSetupID = nil
        storeRevision &+= 1
    }

    public func openAutomationSystemSettings() {
        if let onOpenAutomationSettings = callbacks.onOpenAutomationSettings {
            onOpenAutomationSettings()
        } else {
            permissionsManager.openSystemSettings(for: .automation)
        }
    }

    public func retryDeniedBrowserAutomation() async {
        let targets = deniedBrowserAutomationBundleIDs
        guard !targets.isEmpty else { return }
        if let setupID = lastDeniedWorkspaceSetupID,
           let setup = savedSetupLibrary.setup(id: setupID) {
            let outcomes = await workspaceRestoreEngine.retryBrowserTabs(for: setup, bundleIDs: targets)
            let stillDenied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
            deniedBrowserAutomationBundleIDs = stillDenied
            if stillDenied.isEmpty {
                lastDeniedWorkspaceSetupID = nil
            }
            storeRevision &+= 1
        } else if let scripting = workspaceRestoreEngine.browserScripting {
            let outcomes = await scripting.captureTabsSafely(forBundleIDs: targets)
            let stillDenied = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
            deniedBrowserAutomationBundleIDs = stillDenied
            if stillDenied.isEmpty {
                lastDeniedWorkspaceSetupID = nil
            }
            storeRevision &+= 1
        }
    }

    // MARK: - Panel 4: SnapWheel

    public func updateSnapWheelSettings(
        enableHaptics: Bool? = nil,
        hapticStrength: SnapWheelHapticStrength? = nil,
        stylePreset: SnapWheelStylePreset? = nil,
        middleClickEnabled: Bool? = nil,
        ctrlOptRightClickEnabled: Bool? = nil,
        deadZoneRadius: CGFloat? = nil,
        innerRingRadius: CGFloat? = nil,
        outerRingRadius: CGFloat? = nil,
        submenuBandWidth: CGFloat? = nil,
        antiMisfireDwellMs: Int? = nil,
        triggerMode: SnapWheelTriggerMode? = nil,
        outerSectors: [SnapWheelSector]? = nil,
        customPalette: SnapWheelCustomPalette? = nil,
        clearCustomPalette: Bool = false,
        triggers: [SnapWheelTriggerSpec]? = nil
    ) {
        var config = snapWheelConfigStore.configuration
        if let enableHaptics { config.enableHaptics = enableHaptics }
        if let hapticStrength { config.hapticStrength = hapticStrength }
        if let stylePreset { config.stylePreset = stylePreset }
        if let middleClickEnabled { config.middleClickTriggerEnabled = middleClickEnabled }
        if let ctrlOptRightClickEnabled { config.ctrlOptRightClickTriggerEnabled = ctrlOptRightClickEnabled }
        if let deadZoneRadius { config.deadZoneRadius = deadZoneRadius }
        if let innerRingRadius { config.innerRingRadius = innerRingRadius }
        if let outerRingRadius { config.outerRingRadius = outerRingRadius }
        if let submenuBandWidth { config.submenuBandWidth = submenuBandWidth }
        if let antiMisfireDwellMs { config.antiMisfireDwellMilliseconds = antiMisfireDwellMs }
        if let triggerMode { config.triggerMode = triggerMode }
        if clearCustomPalette {
            config.customPalette = nil
        } else if let customPalette {
            config.customPalette = customPalette
        }
        if let triggers {
            config.triggers = triggers
        }
        if let outerSectors {
            config.outerSectors = outerSectors.enumerated().map { idx, sector in
                var updated = sector
                updated.orderIndex = idx
                return updated
            }
        }

        do {
            try snapWheelConfigStore.update(config, persist: true)
            refreshSnapWheelEditor()
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func isTrackpadGestureSnapWheelEnabled(_ gesture: TrackpadGesture) -> Bool {
        activeShortcutPreset.gestureBindings.contains {
            $0.gesture == gesture && $0.isEnabled && $0.action == .showSnapWheel
        }
    }

    public func setTrackpadGestureSnapWheel(_ gesture: TrackpadGesture, enabled: Bool) {
        if enabled {
            setGestureBinding(gesture: gesture, action: .showSnapWheel, isEnabled: true)
        } else {
            setGestureBinding(gesture: gesture, action: nil, isEnabled: false)
        }
    }

    public func refreshSnapWheelEditor() {
        snapWheelEditorViewModel = SnapWheelEditorViewModel(
            configStore: snapWheelConfigStore,
            presetStore: tabbedPresetStore,
            symbolLoader: symbolLoader
        )
    }

    // MARK: - Panel 5: Switcher

    public func setSwitcherLayoutMode(_ mode: SwitcherLayoutMode) {
        preferencesStore.switcherLayoutMode = mode
        switcherController.setLayoutMode(mode)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherGroupingMode(_ mode: SwitcherGroupingMode) {
        preferencesStore.switcherGroupingMode = mode
        switcherController.setGroupingMode(mode)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherSortOrder(_ order: SwitcherSortOrder) {
        preferencesStore.switcherSortOrder = order
        switcherController.setSortOrder(order)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherGridColumns(_ columns: Int) {
        preferencesStore.switcherGridColumns = columns
        switcherController.setGridColumns(preferencesStore.switcherGridColumns)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherIncludeMinimized(_ enabled: Bool) {
        preferencesStore.switcherIncludeMinimized = enabled
        switcherController.setIncludeMinimizedWindows(enabled)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherCurrentDisplayOnly(_ enabled: Bool) {
        preferencesStore.switcherCurrentDisplayOnly = enabled
        switcherController.setCurrentDisplayOnly(enabled)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherVisibleSpacesOnly(_ enabled: Bool) {
        preferencesStore.switcherVisibleSpacesOnly = enabled
        switcherController.setVisibleSpacesOnly(enabled)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherBackgroundTint(_ tint: Double) {
        preferencesStore.switcherBackgroundTint = tint
        switcherController.setBackgroundTint(preferencesStore.switcherBackgroundTint)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherKeepOpenAfterRelease(_ enabled: Bool) {
        preferencesStore.switcherKeepOpenAfterRelease = enabled
        switcherController.keepOpenAfterRelease = enabled
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherEnableLiveThumbnails(_ enabled: Bool) {
        preferencesStore.switcherEnableLiveThumbnails = enabled
        switcherController.setEnableLiveThumbnails(enabled)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherDefaultScope(_ scope: SwitcherDefaultScope) {
        preferencesStore.switcherDefaultScope = scope
        switcherController.preferActiveAppDefaultScope = (scope == .activeApp)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setSwitcherInterceptionEnabled(_ enabled: Bool) {
        preferencesStore.switcherInterceptionEnabled = enabled
        if let onSwitcherPreferencesChanged = callbacks.onSwitcherPreferencesChanged {
            onSwitcherPreferencesChanged()
        } else {
            hotkeyRouter.setSwitcherInterceptionEnabled(enabled)
        }
        storeRevision &+= 1
    }

    public func shortcutBinding(for action: ShortcutAction) -> ShortcutKeyCombo? {
        let binding = activeShortcutPreset.binding(for: action)
        guard binding?.isEnabled == true else { return nil }
        return binding?.combo
    }

    public func applySwitcherTriggerPreset(_ combo: ShortcutKeyCombo) {
        let isSystemCmdTab = combo.keyCode == 48 && combo.modifiers.intersection([.command, .option, .control]) == [.command]
        if isSystemCmdTab && !preferencesStore.switcherInterceptionEnabled {
            preferencesStore.switcherInterceptionEnabled = true
        }
        setShortcutBinding(combo, for: .showSwitcher)
        callbacks.onSwitcherPreferencesChanged?()
    }

    public func setRecordingSwitcherShortcut(_ isRecording: Bool) {
        hotkeyRouter.isRecordingShortcut = isRecording
        if isRecording {
            _ = symbolicHotKeyGuard.suppress([.commandTabForward, .commandTabBackward])
        } else {
            hotkeyRouter.syncSymbolicHotKeyGuard()
        }
        storeRevision &+= 1
    }

    // MARK: - Panel 6: Bento Box

    public func createCustomBentoPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let language = preferencesStore.languageOverride
        let preset = BentoPreset(
            id: UUID(),
            name: trimmed,
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(
                    id: UUID(),
                    title: L10n.string("settings.bento_box.default_left_pane", language: language, fallback: "Left"),
                    pinnedBundleIDs: [],
                    activeTabIndex: 0
                ),
                second: .pane(
                    id: UUID(),
                    title: L10n.string("settings.bento_box.default_right_pane", language: language, fallback: "Right"),
                    pinnedBundleIDs: [],
                    activeTabIndex: 0
                )
            )
        )
        do {
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public var presetApplyTargetMode: PresetApplyTargetMode {
        preferencesStore.presetApplyTargetMode
    }

    public func setPresetApplyTargetMode(_ mode: PresetApplyTargetMode) {
        preferencesStore.presetApplyTargetMode = mode
        storeRevision &+= 1
    }

    public func setBentoPresetLocked(_ isLocked: Bool, presetID: UUID) {
        do {
            try tabbedPresetStore.setLockedStructure(isLocked, forPresetID: presetID, persist: true)
            errorMessage = nil
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setBentoPresetPreferredMode(_ preferredMode: DefaultWindowMode?, presetID: UUID) throws {
        do {
            try tabbedPresetStore.setPreferredMode(preferredMode, forPresetID: presetID, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    public func assignBentoPresetToActiveStage(_ presetID: UUID, targetMode: DefaultWindowMode? = nil) {
        guard let activeStageID = stageManager.activeStageID else { return }
        guard let preset = tabbedPresetStore.preset(id: presetID) else {
            errorMessage = TabbedLayoutPresetStoreError.presetNotFound(presetID).localizedDescription
            return
        }
        if let onAssignBentoPresetWithModeRequested = callbacks.onAssignBentoPresetWithModeRequested {
            onAssignBentoPresetWithModeRequested(presetID, targetMode)
            errorMessage = nil
            storeRevision &+= 1
            return
        }
        if targetMode == nil,
           let onAssignBentoPresetRequested = callbacks.onAssignBentoPresetRequested {
            onAssignBentoPresetRequested(presetID)
            errorMessage = nil
            storeRevision &+= 1
            return
        }
        do {
            let currentStageMode = stageManager.stage(for: activeStageID)?.mode ?? preferencesStore.defaultWindowMode
            let resolvedMode = targetMode
                ?? preset.preferredMode
                ?? preferencesStore.presetApplyTargetMode.resolvedMode(currentStageMode: currentStageMode)
            try tabbedPresetStore.assignPreset(presetID, to: activeStageID, persist: true)
            try stageManager.setStageMode(id: activeStageID, mode: resolvedMode)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteBentoPreset(id: UUID) {
        do {
            try tabbedPresetStore.deletePreset(id: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onBentoPresetHotkeysChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func resetBuiltInBentoPreset(id: UUID) {
        do {
            try tabbedPresetStore.resetBuiltInPreset(id: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onBentoCanvasBoundsChanged?(id)
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func resetAllBuiltInBentoPresets() {
        do {
            try tabbedPresetStore.resetAllBuiltInPresets(persist: true)
            errorMessage = nil
            storeRevision &+= 1
            for builtIn in TabbedLayoutPresetStore.builtInPresets {
                callbacks.onBentoCanvasBoundsChanged?(builtIn.id)
            }
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func duplicateBentoPreset(id: UUID, newName: String? = nil) -> BentoPreset? {
        guard let source = tabbedPresetStore.preset(id: id) else { return nil }
        let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let localizedSourceName = L10n.localizedPresetName(
            id: source.id,
            fallbackName: source.name,
            language: preferencesStore.languageOverride
        )
        let copyName = (trimmed?.isEmpty == false
            ? trimmed!
            : String(
                format: L10n.string("settings.bento_box.copy_name_format", language: preferencesStore.languageOverride),
                localizedSourceName
            ))
        let clonedRoot = Self.cloneBentoNodeWithFreshIDs(source.rootNode)
        let duplicate = BentoPreset(
            id: UUID(),
            name: copyName,
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: clonedRoot,
            canvasBounds: source.canvasBounds,
            preferredMode: source.preferredMode
        )
        do {
            try tabbedPresetStore.upsertPreset(duplicate, persist: true)
            errorMessage = nil
            storeRevision &+= 1
            return duplicate
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func splitBentoPane(presetID: UUID, paneID: UUID, axis: BentoSplitAxisRecord) -> UUID? {
        guard var preset = tabbedPresetStore.preset(id: presetID) else { return nil }
        let solver = BentoLayoutSolver()
        var paneStates: [UUID: BentoPaneRuntimeState] = [:]
        do {
            let newPaneID = try solver.splitPane(
                targetPaneID: paneID,
                axis: axis,
                ratio: 0.5,
                newPaneTitle: String(
                    format: L10n.string("settings.bento_box.default_pane_name", language: preferencesStore.languageOverride),
                    preset.rootNode.paneCount + 1
                ),
                in: &preset,
                paneStates: &paneStates
            )
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            notifyTilingSettingsChanged()
            return newPaneID
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func removeBentoPane(presetID: UUID, paneID: UUID) {
        guard var preset = tabbedPresetStore.preset(id: presetID) else { return }
        let solver = BentoLayoutSolver()
        var paneStates: [UUID: BentoPaneRuntimeState] = [:]
        do {
            try solver.removePane(paneID, from: &preset, paneStates: &paneStates)
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateBentoSplitRatio(presetID: UUID, splitID: UUID, ratio: Double) {
        guard var preset = tabbedPresetStore.preset(id: presetID) else { return }
        let solver = BentoLayoutSolver()
        do {
            _ = try solver.resizeSplit(splitID: splitID, newRatio: ratio, in: &preset)
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateBentoCanvasBounds(presetID: UUID, canvasBounds: PersistedRect) {
        guard var preset = tabbedPresetStore.preset(id: presetID),
              !preset.isLockedStructure else {
            return
        }
        preset.canvasBounds = BentoPreset.clampCanvasBounds(canvasBounds)
        do {
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onBentoCanvasBoundsChanged?(presetID)
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateBentoPresetHotkey(_ combo: ShortcutKeyCombo?, presetID: UUID) {
        guard var preset = tabbedPresetStore.preset(id: presetID) else { return }
        preset.hotkey = combo
        do {
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onBentoPresetHotkeysChanged?()
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func conflictDescriptionForBentoPreset(
        _ combo: ShortcutKeyCombo,
        excludingPresetID: UUID
    ) -> String? {
        hotkeyRouter.conflictDescription(
            for: combo,
            excluding: nil,
            excludingPresetID: excludingPresetID
        )
    }

    public func applyBentoAppearanceStyle(_ style: BentoAppearanceStyle) {
        preferencesStore.applyBentoAppearanceStyle(style)
        notifyTilingSettingsChanged()
    }

    public func resetBentoAppearanceToDefaults() {
        preferencesStore.resetBentoAppearanceToDefaults()
        notifyTilingSettingsChanged()
    }

    public func updateBentoPaneMetadata(
        presetID: UUID,
        paneID: UUID,
        title: String?,
        pinnedBundleIDs: [String]
    ) {
        guard var preset = tabbedPresetStore.preset(id: presetID) else { return }
        let normalizedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (normalizedTitle?.isEmpty == false) ? normalizedTitle : nil
        let normalizedBundles = AppRoutingRuleStore.normalizeBundleIDList(pinnedBundleIDs)
        preset.rootNode = Self.updatingPaneMetadata(
            in: preset.rootNode,
            paneID: paneID,
            title: finalTitle,
            pinnedBundleIDs: normalizedBundles
        )
        do {
            try tabbedPresetStore.upsertPreset(preset, persist: true)
            errorMessage = nil
            notifyTilingSettingsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func cloneBentoNodeWithFreshIDs(_ node: BentoPresetNode) -> BentoPresetNode {
        switch node {
        case let .pane(_, title, pinnedBundleIDs, activeTabIndex):
            return .pane(id: UUID(), title: title, pinnedBundleIDs: pinnedBundleIDs, activeTabIndex: activeTabIndex)
        case let .split(_, axis, ratio, first, second):
            return .split(
                id: UUID(),
                axis: axis,
                ratio: ratio,
                first: cloneBentoNodeWithFreshIDs(first),
                second: cloneBentoNodeWithFreshIDs(second)
            )
        }
    }

    private static func updatingPaneMetadata(
        in node: BentoPresetNode,
        paneID: UUID,
        title: String?,
        pinnedBundleIDs: [String]
    ) -> BentoPresetNode {
        switch node {
        case let .pane(id, _, _, activeTabIndex):
            guard id == paneID else { return node }
            return .pane(id: id, title: title, pinnedBundleIDs: pinnedBundleIDs, activeTabIndex: activeTabIndex)
        case let .split(splitID, axis, ratio, first, second):
            return .split(
                id: splitID,
                axis: axis,
                ratio: ratio,
                first: updatingPaneMetadata(in: first, paneID: paneID, title: title, pinnedBundleIDs: pinnedBundleIDs),
                second: updatingPaneMetadata(in: second, paneID: paneID, title: title, pinnedBundleIDs: pinnedBundleIDs)
            )
        }
    }

    // MARK: - Panel 7: Tiling & Animation

    public func notifyTilingSettingsChanged() {
        callbacks.onTilingPreferencesChanged?()
        storeRevision &+= 1
    }

    // MARK: - Panel 8: AI Staging

    public func selectAIEndpointRegion(_ region: AIEndpointRegionPreset) {
        preferencesStore.aiEndpointRegion = region
        if let matched = ModelsDevCatalog.descriptorMatchingEndpoint(aiEndpointURLInput),
           matched.hasDistinctRegionalEndpoints {
            aiEndpointURLInput = matched.baseURL(for: region)
            saveAIProviderConfig()
        } else {
            storeRevision &+= 1
        }
        callbacks.onAIEndpointRegionChanged?(region)
    }

    public func applyCatalogProvider(_ descriptor: ModelsDevProviderDescriptor) {
        switch descriptor.id {
        case "openai":
            activeAIProvider = .openAI
        case "anthropic":
            activeAIProvider = .anthropic
        default:
            activeAIProvider = .openAICompatible
        }
        aiEndpointURLInput = descriptor.baseURL(for: preferencesStore.aiEndpointRegion)
        aiModelInput = descriptor.defaultModel
        hasStoredAPIKey = byoAITransport.hasAPIKey(for: activeAIProvider)
        saveAIProviderConfig()
    }

    public func buildOfflinePromptPreview(
        prompt: String = "",
        systemPrompt: String? = nil
    ) throws -> AIStagingPromptPreview {
        try aiStagingManager.buildPromptPreview(
            prompt: prompt,
            systemPrompt: systemPrompt
        )
    }

    public func selectAIProvider(_ provider: AIProviderKind) {
        activeAIProvider = provider
        aiConnectionTestMessage = nil
        aiConnectionTestSucceeded = false
        if provider == .appleIntelligence {
            aiEndpointURLInput = ""
            aiModelInput = AIProviderMetadata.defaultModel(for: .appleIntelligence)
            hasStoredAPIKey = false
        } else {
            if aiModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || AIProviderMetadata.supportedProviders.contains(where: { AIProviderMetadata.defaultModel(for: $0) == aiModelInput }) {
                aiModelInput = AIProviderMetadata.defaultModel(for: provider)
            }
            hasStoredAPIKey = byoAITransport.hasAPIKey(for: provider)
        }
        saveAIProviderConfig()
    }

    public var isOnDeviceAIProviderSelected: Bool {
        AIProviderMetadata.isOnDevice(activeAIProvider)
    }

    public var onDeviceAIModelAvailability: OnDeviceModelAvailability {
        byoAITransport.onDeviceTransport.checkAvailability()
    }

    public func saveAIProviderConfig() {
        do {
            try aiPromptLibrary.updateProviderSettings(
                provider: activeAIProvider,
                endpointURLString: aiEndpointURLInput,
                modelIdentifier: aiModelInput,
                persist: true
            )
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveAIAPIKey(_ key: String) {
        guard activeAIProvider != .appleIntelligence else {
            apiKeyInput = ""
            hasStoredAPIKey = false
            return
        }
        do {
            try byoAITransport.saveAPIKey(key, for: activeAIProvider)
            hasStoredAPIKey = byoAITransport.hasAPIKey(for: activeAIProvider)
            apiKeyInput = ""
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteAIAPIKey() {
        guard activeAIProvider != .appleIntelligence else {
            apiKeyInput = ""
            hasStoredAPIKey = false
            return
        }
        do {
            try byoAITransport.deleteAPIKey(for: activeAIProvider)
            hasStoredAPIKey = false
            apiKeyInput = ""
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func syncAIPrivacyOptions() {
        aiStagingManager.privacyOptions = preferencesStore.aiPrivacyOptions
        storeRevision &+= 1
    }

    public func setAIExcludeHiddenWindows(_ excluded: Bool) {
        preferencesStore.aiExcludeHiddenWindows = excluded
        syncAIPrivacyOptions()
    }

    public func setAIOnlyActiveStage(_ onlyActive: Bool) {
        preferencesStore.aiOnlyActiveStage = onlyActive
        syncAIPrivacyOptions()
    }

    @discardableResult
    public func testAIConnection() async -> Bool {
        let language = preferencesStore.languageOverride
        isTestingAIConnection = true
        aiConnectionTestMessage = nil
        aiConnectionTestSucceeded = false
        defer { isTestingAIConnection = false }

        if activeAIProvider == .appleIntelligence {
            switch onDeviceAIModelAvailability {
            case .available:
                aiConnectionTestSucceeded = true
                aiConnectionTestMessage = L10n.string("ai_v2.on_device.ready", language: language)
                return true
            case let .unavailable(reason):
                aiConnectionTestSucceeded = false
                aiConnectionTestMessage = L10n.string(
                    reason.localizationKey,
                    language: language,
                    fallback: reason.defaultDescription
                )
                return false
            }
        }

        let model = aiModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            aiConnectionTestMessage = L10n.string("settings.ai_staging.test_missing_model", language: language)
            return false
        }

        let endpointURL: URL
        do {
            endpointURL = try Self.resolveAITestEndpointURL(
                provider: activeAIProvider,
                endpointURLString: aiEndpointURLInput
            )
        } catch {
            aiConnectionTestMessage = error.localizedDescription
            return false
        }

        let draftKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey: String?
        if !draftKey.isEmpty {
            apiKey = draftKey
        } else {
            do {
                apiKey = try byoAITransport.loadAPIKey(for: activeAIProvider)
            } catch {
                aiConnectionTestMessage = error.localizedDescription
                return false
            }
        }

        if apiKey == nil {
            let isLoopbackLocal = activeAIProvider == .openAICompatible
                && byoAITransport.allowUnauthenticatedLocalEndpoint
                && BYOAIStagingTransport.isLoopbackHost(endpointURL.host)
            if !isLoopbackLocal {
                aiConnectionTestMessage = L10n.string("settings.ai_staging.test_missing_key", language: language)
                return false
            }
        }

        do {
            let urlRequest = try BYOAIStagingTransport.makeConnectionTestURLRequest(
                provider: activeAIProvider,
                endpointURL: endpointURL,
                model: model,
                apiKey: apiKey,
                timeoutSeconds: min(15.0, byoAITransport.requestTimeoutSeconds)
            )
            let (_, response) = try await byoAITransport.httpTransport.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                aiConnectionTestMessage = L10n.string("settings.ai_staging.test_invalid_response", language: language)
                return false
            }
            if (200..<300).contains(httpResponse.statusCode) {
                aiConnectionTestSucceeded = true
                aiConnectionTestMessage = String(
                    format: L10n.string("settings.ai_staging.test_success", language: language),
                    httpResponse.statusCode,
                    model
                )
                return true
            } else {
                aiConnectionTestMessage = String(
                    format: L10n.string("settings.ai_staging.test_http_error", language: language),
                    httpResponse.statusCode
                )
                return false
            }
        } catch {
            aiConnectionTestMessage = error.localizedDescription
            return false
        }
    }

    internal static func resolveAITestEndpointURL(
        provider: AIProviderKind,
        endpointURLString: String?
    ) throws -> URL {
        try BYOAIStagingTransport.resolveEndpointURL(
            provider: provider,
            endpointURLString: endpointURLString
        )
    }

    public func upsertAIPrompt(_ prompt: AIPromptTemplateRecord) {
        do {
            try aiPromptLibrary.upsertPrompt(prompt, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteAIPrompt(id: UUID) {
        do {
            try aiPromptLibrary.deletePrompt(id: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - AI Staging 2.0 & Smart Context Triggers

    public func syncContextTriggerState(
        config: ContextTriggerConfigurationRecord,
        isMeetingShieldActive: Bool,
        activeMeetingBundleID: String?,
        ultradianContinuousMinutes: Int
    ) {
        let bundleIDsChanged = config.meetingAppBundleIDs != self.contextTriggerConfig.meetingAppBundleIDs
        self.contextTriggerConfig = config
        self.isMeetingShieldActive = isMeetingShieldActive
        self.activeMeetingBundleID = activeMeetingBundleID
        self.ultradianContinuousMinutes = max(0, ultradianContinuousMinutes)
        if bundleIDsChanged {
            self.meetingBundleIDsInput = config.meetingAppBundleIDs.joined(separator: ", ")
        }
        storeRevision &+= 1
    }

    public func setExternalConnectWarmPreset(_ preset: DisplayWarmPreset?) {
        contextTriggerConfig.applyWarmPresetOnExternalConnect = preset
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func setAutoRebalanceOnTopologyChange(_ enabled: Bool) {
        contextTriggerConfig.autoRebalanceOnTopologyChange = enabled
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func setMeetingShieldEnabled(_ enabled: Bool) {
        contextTriggerConfig.meetingShieldEnabled = enabled
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func updateMeetingAppBundleIDs(fromCommaSeparated text: String) {
        let parsed = text
            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" })
            .map(String.init)
        contextTriggerConfig.meetingAppBundleIDs = parsed
        meetingBundleIDsInput = contextTriggerConfig.meetingAppBundleIDs.joined(separator: ", ")
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func setUltradianCoachEnabled(_ enabled: Bool) {
        contextTriggerConfig.ultradianCoachEnabled = enabled
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func setUltradianThresholdMinutes(_ minutes: Int) {
        contextTriggerConfig.continuousWorkThresholdMinutes = minutes
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    public func setUltradianIdleResetMinutes(_ minutes: Int) {
        contextTriggerConfig.idleResetMinutes = minutes
        onContextTriggerConfigChanged?(contextTriggerConfig)
        storeRevision &+= 1
    }

    // MARK: - Panel 9 & 10: User Actions, Shared Apps, Exclusions

    public func upsertUserAction(_ action: UserActionRecord) {
        do {
            try userActionLibrary.upsertAction(action, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteUserAction(id: UUID) {
        do {
            _ = try userActionLibrary.deleteAction(id: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setUserActionEnabled(_ enabled: Bool, id: UUID) {
        do {
            try userActionLibrary.setEnabled(enabled, forActionID: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func runUserAction(id: UUID) async -> UserActionExecutionResult? {
        do {
            let result = try await userActionRunner.run(id: id)
            errorMessage = nil
            storeRevision &+= 1
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func setSharedBundleIDs(_ bundleIDs: [String]) {
        let normalized = AppRoutingRuleStore.normalizeBundleIDList(bundleIDs)
        preferencesStore.sharedStageBundleIDs = normalized
        stageWindowPolicy.setSharedBundleIDs(normalized)
        storeRevision &+= 1
    }

    public func setFloatingBundleIDs(_ bundleIDs: [String]) {
        do {
            try appRoutingRuleStore.setFloatingBundleIDs(bundleIDs, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setCenteredBundleIDs(_ bundleIDs: [String]) {
        do {
            try appRoutingRuleStore.setCenteredBundleIDs(bundleIDs, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func restoreRecommendedExclusions() {
        do {
            try stageExcludedApps.restoreRecommendedDefaults(persist: false)
            try tileIgnoredApps.restoreRecommendedDefaults(persist: false)
            try popupApps.restoreRecommendedDefaults(persist: true)
            appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
            callbacks.onExcludedAppsChanged?()
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Panel 11: App Routing

    public func isValidRegexPattern(_ pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return (try? NSRegularExpression(pattern: trimmed)) != nil
    }

    public func upsertRoutingRule(_ rule: AppRoutingRule) {
        do {
            try appRoutingRuleStore.upsertRule(rule, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteRoutingRule(id: UUID) {
        do {
            _ = try appRoutingRuleStore.deleteRule(id: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setRoutingRuleEnabled(_ enabled: Bool, id: UUID) {
        do {
            try appRoutingRuleStore.setRuleEnabled(enabled, forRuleID: id, persist: true)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Window Behavior Rules (#18)

    public func windowBehaviorRulesList() -> [WindowBehaviorRuleRecord] {
        appRoutingRuleStore.allWindowBehaviorRules()
    }

    public func runtimeWindowBehaviorOverrides() -> [(windowID: WindowID, mode: WindowBehaviorOverrideMode, title: String, appName: String?)] {
        let overrides = windowBehaviorRules.allRuntimeWindowOverrides()
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        return overrides
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { wid, mode in
                let tracked = trackedByID[wid]
                let title = tracked?.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle = (title?.isEmpty == false)
                    ? title!
                    : String(format: L10n.string("common.window_number", language: preferencesStore.languageOverride), wid.rawValue)
                return (windowID: wid, mode: mode, title: resolvedTitle, appName: tracked?.appName)
            }
    }

    public func upsertWindowBehaviorRule(_ rule: WindowBehaviorRuleRecord) {
        do {
            try appRoutingRuleStore.upsertWindowBehaviorRule(rule, persist: true)
            appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onWindowBehaviorRulesChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setWindowBehaviorRuleEnabled(_ enabled: Bool, id: UUID) {
        do {
            _ = try appRoutingRuleStore.setWindowBehaviorRuleEnabled(enabled, forRuleID: id, persist: true)
            appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onWindowBehaviorRulesChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteWindowBehaviorRule(id: UUID) {
        do {
            _ = try appRoutingRuleStore.deleteWindowBehaviorRule(id: id, persist: true)
            appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
            errorMessage = nil
            storeRevision &+= 1
            callbacks.onWindowBehaviorRulesChanged?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setSessionWindowBehaviorOverride(_ mode: WindowBehaviorModeRecord, for windowID: WindowID) {
        windowBehaviorRules.setWindowBehaviorOverride(mode, for: windowID)
        storeRevision &+= 1
        callbacks.onWindowBehaviorRulesChanged?()
    }

    // MARK: - Panel 12: Monitors

    public func setMonitorNickname(_ nickname: String?, forStableKey key: String) {
        do {
            try monitorNicknameStore.setNickname(nickname, forStableKey: key)
            Task { @MainActor [monitorManager] in
                _ = await monitorManager.notifyMetadataChanged()
            }
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDefaultDisplaySpacing(_ rule: DisplaySpacingRule) {
        do {
            try displaySpacingConfig.setDefaultRule(rule)
            Task { @MainActor [monitorManager] in
                _ = await monitorManager.notifyMetadataChanged()
            }
            callbacks.onDisplaySpacingChanged?(nil)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setDisplaySpacingOverride(_ rule: DisplaySpacingRule?, forStableKey key: String) {
        do {
            try displaySpacingConfig.setRule(rule, forStableKey: key)
            Task { @MainActor [monitorManager] in
                _ = await monitorManager.notifyMetadataChanged()
            }
            callbacks.onDisplaySpacingChanged?(key)
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func forgetDisconnectedDisplay(displayKey: String) {
        continuityCoordinator.forgetDisconnectedDisplay(displayKey: displayKey)
        try? displaySpacingConfig.setRule(nil, forStableKey: displayKey)
        try? monitorNicknameStore.setNickname(nil, forStableKey: displayKey)

        var excluded = preferencesStore.excludedDisplayKeys
        let didChangeExcluded = excluded.remove(displayKey) != nil
        if didChangeExcluded {
            preferencesStore.excludedDisplayKeys = excluded
        }
        var pinned = preferencesStore.pinnedDisplayKeys
        let didChangePinned = pinned.remove(displayKey) != nil
        if didChangePinned {
            preferencesStore.pinnedDisplayKeys = pinned
        }
        if didChangeExcluded || didChangePinned {
            monitorManager.setExcludedAndPinnedKeys(
                excluded: preferencesStore.excludedDisplayKeys,
                pinned: preferencesStore.pinnedDisplayKeys
            )
        }

        var overrides = preferencesStore.displayModeOverrides
        if overrides.removeValue(forKey: displayKey) != nil {
            preferencesStore.displayModeOverrides = overrides
        }
        windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: displayKey)
        callbacks.onDisplayModeOverrideChanged?(displayKey, nil)
        errorMessage = nil
        storeRevision &+= 1
    }

    public func forgetAllDisconnectedDisplays() {
        let keys = continuityCoordinator.disconnectedKnownDisplays().map(\.displayKey)
        guard !keys.isEmpty else { return }
        for key in keys {
            try? displaySpacingConfig.setRule(nil, forStableKey: key)
            try? monitorNicknameStore.setNickname(nil, forStableKey: key)
            windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: key)
        }
        var excluded = preferencesStore.excludedDisplayKeys
        var pinned = preferencesStore.pinnedDisplayKeys
        var modeOverrides = preferencesStore.displayModeOverrides
        for key in keys {
            excluded.remove(key)
            pinned.remove(key)
            modeOverrides.removeValue(forKey: key)
        }
        preferencesStore.excludedDisplayKeys = excluded
        preferencesStore.pinnedDisplayKeys = pinned
        preferencesStore.displayModeOverrides = modeOverrides
        monitorManager.setExcludedAndPinnedKeys(excluded: excluded, pinned: pinned)
        continuityCoordinator.forgetAllDisconnectedDisplays()
        for key in keys {
            callbacks.onDisplayModeOverrideChanged?(key, nil)
        }
        errorMessage = nil
        storeRevision &+= 1
    }

    public func keepDisconnectedDisplayReminder(displayKeys: [String]) {
        continuityCoordinator.keepDisconnectedDisplayReminder(displayKeys: displayKeys)
        storeRevision &+= 1
    }

    public func setDisplayModeOverride(_ mode: DefaultWindowMode?, forStableKey key: String) {
        var overrides = preferencesStore.displayModeOverrides
        if let mode {
            overrides[key] = mode
        } else {
            overrides.removeValue(forKey: key)
        }
        preferencesStore.displayModeOverrides = overrides
        windowBehaviorRules.setDisplayModeOverride(mode, forDisplayStableKey: key)
        callbacks.onDisplayModeOverrideChanged?(key, mode)
        storeRevision &+= 1
    }

    // MARK: - Panel 13: Shortcuts & Gestures

    public func applyBuiltInShortcutPreset(_ kind: BuiltInShortcutPresetKind) {
        do {
            let preset = try shortcutPresetStore.resetToBuiltIn(
                kind,
                superkey: activeShortcutPreset.superkey,
                keyboardFlavor: activeShortcutPreset.keyboardFlavor
            )
            hotkeyRouter.applyPreset(preset)
            trackpadMonitor.applyBindings(preset.gestureBindings)
            activeShortcutPreset = preset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setShortcutKeyboardFlavor(_ flavor: ShortcutKeyboardFlavor) {
        let updated = activeShortcutPreset.applyingKeyboardFlavor(flavor)
        do {
            try shortcutPresetStore.saveActivePreset(updated)
            hotkeyRouter.applyPreset(updated)
            activeShortcutPreset = hotkeyRouter.currentPreset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setMouseButtonBinding(
        buttonNumber: Int?,
        modifiers: ShortcutModifiers = [],
        for action: ShortcutAction
    ) {
        if let buttonNumber {
            hotkeyRouter.bindMouseButton(buttonNumber: buttonNumber, modifiers: modifiers, to: action, replaceExistingConflict: true)
        } else {
            hotkeyRouter.unbindMouseButton(for: action)
        }
        let updated = hotkeyRouter.currentPreset
        try? shortcutPresetStore.saveActivePreset(updated)
        activeShortcutPreset = updated
        storeRevision &+= 1
    }

    public func mouseConflictDescription(
        buttonNumber: Int,
        modifiers: ShortcutModifiers = [],
        excluding action: ShortcutAction
    ) -> String? {
        if let routerConflict = hotkeyRouter.mouseConflictDescription(
            buttonNumber: buttonNumber,
            modifiers: modifiers,
            excluding: action
        ) {
            return routerConflict
        }
        let config = snapWheelConfigStore.configuration
        let triggers: [SnapWheelTriggerSpec] = config.triggers
        let canonicalModifiers = modifiers.canonicalized
        var hasSnapWheelConflict = false
        for trigger in triggers where trigger.isEnabled {
            switch trigger.kind {
            case .middleMouse:
                if buttonNumber == 2 && canonicalModifiers == trigger.modifiers.canonicalized {
                    hasSnapWheelConflict = true
                }
            case .rightMouseWithModifiers:
                if buttonNumber == 1 && canonicalModifiers == trigger.modifiers.canonicalized {
                    hasSnapWheelConflict = true
                }
            case .extraMouseButton:
                if trigger.buttonNumber == buttonNumber && canonicalModifiers == trigger.modifiers.canonicalized {
                    hasSnapWheelConflict = true
                }
            case .keyboardShortcut:
                break
            }
            if hasSnapWheelConflict { break }
        }
        if !hasSnapWheelConflict {
            if config.middleClickTriggerEnabled && buttonNumber == 2 && canonicalModifiers.isEmpty {
                hasSnapWheelConflict = true
            } else if config.ctrlOptRightClickTriggerEnabled
                && buttonNumber == 1
                && canonicalModifiers == ShortcutModifiers([.control, .option]) {
                hasSnapWheelConflict = true
            }
        }
        if hasSnapWheelConflict {
            let label = MouseButtonBinding(
                buttonNumber: buttonNumber,
                modifiers: canonicalModifiers,
                action: action
            ).displayTitle()
            return String(
                format: L10n.string(
                    "settings.shortcuts.conflict_snapwheel",
                    language: preferencesStore.languageOverride,
                    fallback: "Conflicts with %@ (SnapDeck trigger)."
                ),
                label
            )
        }
        return nil
    }

    public func trackpadGestureBinding(for action: ShortcutAction) -> TrackpadGesture? {
        activeShortcutPreset.gestureBindings.first { $0.action == action && $0.isEnabled }?.gesture
    }

    public func setTrackpadGestureForAction(_ gesture: TrackpadGesture?, action: ShortcutAction) {
        var updated = activeShortcutPreset
        updated.gestureBindings.removeAll { $0.action == action }
        if let gesture {
            updated.gestureBindings.removeAll { $0.gesture == gesture }
            updated.gestureBindings.append(
                TrackpadGestureBinding(gesture: gesture, action: action, isEnabled: true)
            )
        }
        do {
            try shortcutPresetStore.saveActivePreset(updated)
            hotkeyRouter.applyPreset(updated)
            trackpadMonitor.applyBindings(updated.gestureBindings)
            activeShortcutPreset = hotkeyRouter.currentPreset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveCurrentShortcutPresetAsCustom(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var custom = activeShortcutPreset
        custom.id = "custom.\(UUID().uuidString)"
        custom.name = trimmed
        do {
            try shortcutPresetStore.saveCustomPreset(custom)
            customShortcutPresets = shortcutPresetStore.loadCustomPresets()
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func applyCustomShortcutPreset(id: String) {
        guard let preset = customShortcutPresets.first(where: { $0.id == id }) else { return }
        do {
            try shortcutPresetStore.saveActivePreset(preset)
            hotkeyRouter.applyPreset(preset)
            trackpadMonitor.applyBindings(preset.gestureBindings)
            activeShortcutPreset = hotkeyRouter.currentPreset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteCustomShortcutPreset(id: String) {
        do {
            try shortcutPresetStore.deleteCustomPreset(id: id)
            customShortcutPresets = shortcutPresetStore.loadCustomPresets()
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func updateMagicKeyConfiguration(_ config: MagicKeyConfiguration) {
        magicKeyConfiguration = config
        preferencesStore.magicKeyConfiguration = config
        magicKeyManager?.configuration = config
        callbacks.onMagicKeyConfigurationChanged?(config)
        storeRevision &+= 1
    }

    public func updateSuperkeyConfig(_ config: ShortcutSuperkeyConfig) {
        var updated = activeShortcutPreset
        updated.superkey = config
        do {
            try shortcutPresetStore.saveActivePreset(updated)
            hotkeyRouter.applyPreset(updated)
            activeShortcutPreset = hotkeyRouter.currentPreset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setShortcutBinding(_ combo: ShortcutKeyCombo?, for action: ShortcutAction) {
        if let combo {
            hotkeyRouter.bind(combo, to: action, replaceExistingConflict: true)
        } else {
            hotkeyRouter.unbind(action)
        }
        let updated = hotkeyRouter.currentPreset
        try? shortcutPresetStore.saveActivePreset(updated)
        activeShortcutPreset = updated
        storeRevision &+= 1
    }

    public func cancelAllShortcutRecording() {
        setRecordingShortcut(false, for: .showSwitcher)
        setRecordingShortcut(false, for: .showAppWindowsSwitcher)
    }

    public func setRecordingShortcut(_ isRecording: Bool) {
        hotkeyRouter.isRecordingShortcut = isRecording
    }

    public func setRecordingShortcut(_ isRecording: Bool, for action: ShortcutAction) {
        switch action {
        case .showSwitcher:
            setRecordingSwitcherShortcut(isRecording)
        case .showAppWindowsSwitcher:
            hotkeyRouter.isRecordingShortcut = isRecording
            if isRecording {
                _ = symbolicHotKeyGuard.suppress([.commandBacktick])
            } else {
                hotkeyRouter.syncSymbolicHotKeyGuard()
            }
            storeRevision &+= 1
        default:
            setRecordingShortcut(isRecording)
        }
    }

    public func setTrackpadGesturesEnabled(_ enabled: Bool) {
        preferencesStore.trackpadGesturesEnabled = enabled
        callbacks.onTrackpadGesturesEnabledChanged?(enabled)
        storeRevision &+= 1
    }

    public func setGestureBinding(gesture: TrackpadGesture, action: ShortcutAction?, isEnabled: Bool) {
        var updated = activeShortcutPreset
        updated.gestureBindings.removeAll { $0.gesture == gesture }
        if let action {
            updated.gestureBindings.append(
                TrackpadGestureBinding(gesture: gesture, action: action, isEnabled: isEnabled)
            )
        }
        do {
            try shortcutPresetStore.saveActivePreset(updated)
            hotkeyRouter.applyPreset(updated)
            trackpadMonitor.applyBindings(updated.gestureBindings)
            activeShortcutPreset = hotkeyRouter.currentPreset
            errorMessage = nil
            storeRevision &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Panel 14: Update & Support

    public func refreshDiagnostics() {
        diagnosticsSnapshot = callbacks.onDiagnosticsRequested?() ?? diagnosticsSnapshot
        storeRevision &+= 1
    }

    public func setAutoCheckUpdates(_ enabled: Bool) {
        preferencesStore.autoCheckUpdates = enabled
        callbacks.onAutoCheckUpdatesChanged?(enabled)
        storeRevision &+= 1
    }

    public func setUpdateChannel(_ channel: UpdateChannel) {
        guard preferencesStore.updateChannel != channel else { return }
        preferencesStore.updateChannel = channel
        preferencesStore.cachedUpdateETag = nil
        preferencesStore.cachedUpdateCandidate = nil
        preferencesStore.lastUpdateCheckDate = nil
        statusMessage = nil
        errorMessage = nil
        callbacks.onUpdateChannelChanged?(channel)
        if callbacks.onUpdateStatusSnapshotRequested == nil {
            updateStatusSnapshot = UpdateCheckStatusSnapshot(
                state: .idle,
                isManualCheckResult: false,
                lastCheckedAt: nil,
                skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
                embeddedCommitSHA: updateStatusSnapshot.embeddedCommitSHA ?? BuildVersionStamp.current().shortCommitSHA
            )
        } else {
            syncUpdateStatusFromCallbacksOrStore()
        }
        storeRevision &+= 1
    }

    public func checkForUpdatesNow() async {
        let language = preferencesStore.languageOverride
        statusMessage = nil
        errorMessage = nil
        if let onCheckForUpdates = callbacks.onCheckForUpdatesRequested {
            updateStatusSnapshot.state = .checking
            storeRevision &+= 1
            await onCheckForUpdates()
            syncUpdateStatusFromCallbacksOrStore()
            switch updateStatusSnapshot.state {
            case .upToDate:
                statusMessage = L10n.string("settings.update_support.status.up_to_date", language: language)
                errorMessage = nil
            case .updateAvailable, .failed, .idle, .checking:
                statusMessage = nil
                errorMessage = nil
            }
        } else {
            let now = Date()
            preferencesStore.lastUpdateCheckDate = now
            updateStatusSnapshot = UpdateCheckStatusSnapshot(
                state: .upToDate(checkedAt: now),
                isManualCheckResult: true,
                lastCheckedAt: now,
                skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
                embeddedCommitSHA: BuildVersionStamp.current().shortCommitSHA
            )
            statusMessage = L10n.string("settings.update_support.status.up_to_date", language: language)
        }
        storeRevision &+= 1
    }

    public func openAvailableUpdate(_ candidate: ReleaseCandidate) {
        callbacks.onOpenAvailableUpdateRequested?(candidate)
    }

    public func clearSkippedUpdate() {
        preferencesStore.skippedUpdateIdentifier = nil
        callbacks.onClearSkippedUpdateRequested?()
        syncUpdateStatusFromCallbacksOrStore()
        storeRevision &+= 1
    }

    public func applyUpdateStatusSnapshot(_ snapshot: UpdateCheckStatusSnapshot) {
        let upToDateBanner = L10n.string(
            "settings.update_support.status.up_to_date",
            language: preferencesStore.languageOverride
        )
        if statusMessage == upToDateBanner {
            if case .upToDate = snapshot.state {
                // Keep active up-to-date confirmation banner.
            } else {
                statusMessage = nil
            }
        }
        updateStatusSnapshot = snapshot
        storeRevision &+= 1
    }

    private func syncUpdateStatusFromCallbacksOrStore() {
        updateStatusSnapshot = callbacks.onUpdateStatusSnapshotRequested?() ?? UpdateCheckStatusSnapshot(
            state: updateStatusSnapshot.state,
            isManualCheckResult: updateStatusSnapshot.isManualCheckResult,
            lastCheckedAt: preferencesStore.lastUpdateCheckDate,
            skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
            embeddedCommitSHA: updateStatusSnapshot.embeddedCommitSHA ?? BuildVersionStamp.current().shortCommitSHA
        )
    }

    public func exportDiagnosticsReport(to url: URL) -> Bool {
        refreshDiagnostics()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(diagnosticsSnapshot)
            try data.write(to: url, options: .atomic)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func resetAllSettings() {
        resetAllSettingsToDefaults()
    }

    public var isRunningOutsideApplications: Bool {
        AppBundleInstaller.isRunningOutsideApplications
    }

    public func installAppToApplicationsFolder() {
        let language = preferencesStore.languageOverride
        Task { @MainActor [weak self] in
            let outcome = await AppBundleInstaller.installToApplicationsFolder(language: language)
            guard let self else { return }
            if outcome.success {
                self.statusMessage = outcome.message
                self.errorMessage = nil
            } else {
                self.errorMessage = outcome.message
            }
        }
    }
}

/// Shared helper to reveal the active `.app` bundle for Screen Recording drag-and-drop
/// or install an ad-hoc build cleanly into `/Applications`.
@MainActor
public enum AppBundleInstaller {
    public static var isRunningOutsideApplications: Bool {
        let bundleURL = Bundle.main.bundleURL
        return bundleURL.pathExtension == "app" && !bundleURL.path.hasPrefix("/Applications/")
    }

    public static func revealCurrentAppInFinder() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return }
        NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
    }

    public static func installToApplicationsFolder(language: AppLanguage) async -> (success: Bool, message: String) {
        let sourceURL = Bundle.main.bundleURL
        guard sourceURL.pathExtension == "app" else {
            return (false, L10n.string("settings.permissions.install_applications_not_bundle", language: language))
        }
        let destinationURL = URL(fileURLWithPath: "/Applications/\(sourceURL.lastPathComponent)")
        let bundleID = Bundle.main.bundleIdentifier ?? "com.openstage.macos"
        let outcome = await installBundleOutcome(
            from: sourceURL,
            to: destinationURL,
            bundleID: bundleID,
            runPostInstallTools: true,
            language: language
        )
        if outcome.didInstall {
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
        }
        return (outcome.success, outcome.message)
    }

    public static func installBundle(
        from sourceURL: URL,
        to destinationURL: URL,
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.openstage.macos",
        runPostInstallTools: Bool = true,
        language: AppLanguage
    ) async -> (success: Bool, message: String) {
        let outcome = await installBundleOutcome(
            from: sourceURL,
            to: destinationURL,
            bundleID: bundleID,
            runPostInstallTools: runPostInstallTools,
            language: language
        )
        return (outcome.success, outcome.message)
    }

    private static func installBundleOutcome(
        from sourceURL: URL,
        to destinationURL: URL,
        bundleID: String,
        runPostInstallTools: Bool,
        language: AppLanguage
    ) async -> (success: Bool, message: String, didInstall: Bool) {
        let canonicalSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath().path
        let canonicalDestination = destinationURL.standardizedFileURL.resolvingSymlinksInPath().path
        if canonicalSource == canonicalDestination {
            return (
                true,
                L10n.string("settings.permissions.install_applications_already_installed", language: language),
                false
            )
        }

        let stagingURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).install-\(UUID().uuidString)")

        let copyStageResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: stagingURL.path) {
                    try fm.removeItem(at: stagingURL)
                }
                try fm.copyItem(at: sourceURL, to: stagingURL)
                return .success(())
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
                return .failure(error)
            }
        }.value

        if case let .failure(error) = copyStageResult {
            return (false, error.localizedDescription, false)
        }

        if runPostInstallTools {
            await runProcessAsync(
                executableURL: URL(fileURLWithPath: "/usr/bin/xattr"),
                arguments: ["-cr", stagingURL.path]
            )
        }

        let swapResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            defer { try? fm.removeItem(at: stagingURL) }
            do {
                if fm.fileExists(atPath: destinationURL.path) {
                    _ = try fm.replaceItemAt(
                        destinationURL,
                        withItemAt: stagingURL,
                        backupItemName: nil,
                        options: []
                    )
                } else {
                    try fm.moveItem(at: stagingURL, to: destinationURL)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        if case let .failure(error) = swapResult {
            return (false, error.localizedDescription, false)
        }

        if runPostInstallTools {
            await runProcessAsync(
                executableURL: URL(fileURLWithPath: "/usr/bin/tccutil"),
                arguments: ["reset", "ScreenCapture", bundleID]
            )
        }

        return (true, L10n.string("settings.permissions.install_applications_success", language: language), true)
    }

    private static func runProcessAsync(executableURL: URL, arguments: [String]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            process.terminationHandler = { _ in
                continuation.resume()
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume()
            }
        }
    }
}
