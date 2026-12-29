import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation
import Observation

/// Appearance override for OpenStage windows/panels (P2-5).
public enum AppAppearanceOverride: String, Codable, Sendable, CaseIterable, Hashable {
    case system
    case light
    case dark
}

/// Quit behavior when terminating OpenStage (P2-5).
public enum AppQuitBehavior: String, Codable, Sendable, CaseIterable, Hashable {
    case restoreAllWindows
    case keepCurrentLayout
}

/// Floating TabStack tab bar placement (P1-4).
public typealias PresetTabBarPlacement = BentoTabBarPlacement

/// Persistent `UserDefaults`-backed observable store for non-secret user preferences
/// spanning General, StagesBar, Switcher, Tiling, Spring animation, Bento tab bar,
/// Workspaces, AI privacy, and Trackpad settings.
@MainActor
@Observable
public final class SettingsPreferencesStore: ReleaseUpdatePreferencesStoring {
    public enum Keys {
        public static let onboardingCompleted = "com.openstage.onboarding.completed.v1"
        public static let generalPreferencesData = "com.openstage.preferences.general.v1"
        public static let stagesBarFlashOnSwitch = "com.openstage.stagesBar.flashOnSwitch.v1"
        public static let magicKeyConfigurationData = "com.openstage.preferences.magicKey.v1"
        public static let aiExcludeHiddenWindows = "com.openstage.aiStaging.excludeHidden.v1"
        public static let aiOnlyActiveStage = "com.openstage.aiStaging.onlyActiveStage.v1"
        public static let extendedPreferencesData = "com.openstage.preferences.extended.v1"
    }

    public struct ExtendedPreferencesPayload: Codable, Sendable, Equatable {
        public var menuBarIndicatorStyleRaw: String = MenuBarIndicatorStyle.iconAndName.rawValue
        public var stagesBarPreviewStyleRaw: String = StagesBarPreviewStyle.thumbnails.rawValue
        public var stageOptionScrollEnabled: Bool = true
        public var stageSwitchOnSend: Bool = false
        public var stageFollowOnRuleRoute: Bool = true
        public var followActivatedWindowStage: Bool = false
        public var stageScopedCmdBacktick: Bool = true
        public var highlightSwitchedWindow: Bool = true
        public var appearanceOverrideRaw: String = AppAppearanceOverride.system.rawValue
        public var quitBehaviorRaw: String = AppQuitBehavior.restoreAllWindows.rawValue
        public var bentoTabBarPlacementRaw: String = PresetTabBarPlacement.top.rawValue
        public var bentoAutoHideTabBar: Bool = false
        public var bentoHideSingleWindowTabBar: Bool = false
        public var bentoSinglePaneVerticalTabs: Bool = false
        public var excludedDisplayKeys: [String] = []
        public var pinnedDisplayKeys: [String] = []
        public var menuBarConfiguration: MenuBarDisplayConfiguration = .default
        public var aiEndpointRegionRaw: String = AIEndpointRegionPreset.international.rawValue
        public var tabStackOverviewAutoShowOnMissionControl: Bool = true
        public var tabStackOverviewPreferThumbnails: Bool = true
        public var tabStackOverviewHotkey: ShortcutKeyCombo? = TabStackOverviewDefaults.defaultHotkey
        public var tabStackOverviewHotkeyConfigured: Bool = false
        public var confirmCloseStageShortcut: Bool = true
        public var updateChannelRaw: String = UpdateChannel.stableOnly.rawValue
        public var skippedUpdateIdentifier: String? = nil
        public var updateRemindLaterUntilEpoch: TimeInterval? = nil
        public var cachedUpdateETag: String? = nil
        public var lastUpdateCheckEpoch: TimeInterval? = nil
        public var cachedUpdateCandidate: ReleaseCandidate? = nil
        public var presetApplyTargetModeRaw: String = PresetApplyTargetMode.tabbedLayout.rawValue
        public var stageWindowHideStrategyRaw: String = StageWindowHideStrategy.appHide.rawValue
        public var stageSwitchTransitionCurtainEnabled: Bool = true

        private enum CodingKeys: String, CodingKey {
            case menuBarIndicatorStyleRaw, stagesBarPreviewStyleRaw
            case stageOptionScrollEnabled, stageSwitchOnSend, stageFollowOnRuleRoute
            case followActivatedWindowStage, stageScopedCmdBacktick, highlightSwitchedWindow
            case appearanceOverrideRaw, quitBehaviorRaw
            case bentoTabBarPlacementRaw, bentoAutoHideTabBar, bentoHideSingleWindowTabBar
            case bentoSinglePaneVerticalTabs
            case excludedDisplayKeys, pinnedDisplayKeys
            case menuBarConfiguration, aiEndpointRegionRaw
            case tabStackOverviewAutoShowOnMissionControl, tabStackOverviewPreferThumbnails
            case tabStackOverviewHotkey, tabStackOverviewHotkeyConfigured
            case confirmCloseStageShortcut
            case updateChannelRaw, skippedUpdateIdentifier
            case updateRemindLaterUntilEpoch, cachedUpdateETag, lastUpdateCheckEpoch, cachedUpdateCandidate
            case presetApplyTargetModeRaw
            case stageWindowHideStrategyRaw, stageSwitchTransitionCurtainEnabled
        }

        private enum LegacyCodingKeys: String, CodingKey {
            case tabStackOverviewModeRaw
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.menuBarIndicatorStyleRaw = try c.decodeIfPresent(String.self, forKey: .menuBarIndicatorStyleRaw) ?? MenuBarIndicatorStyle.iconAndName.rawValue
            self.stagesBarPreviewStyleRaw = try c.decodeIfPresent(String.self, forKey: .stagesBarPreviewStyleRaw) ?? StagesBarPreviewStyle.thumbnails.rawValue
            self.stageOptionScrollEnabled = try c.decodeIfPresent(Bool.self, forKey: .stageOptionScrollEnabled) ?? true
            self.stageSwitchOnSend = try c.decodeIfPresent(Bool.self, forKey: .stageSwitchOnSend) ?? false
            self.stageFollowOnRuleRoute = try c.decodeIfPresent(Bool.self, forKey: .stageFollowOnRuleRoute) ?? true
            self.followActivatedWindowStage = try c.decodeIfPresent(Bool.self, forKey: .followActivatedWindowStage) ?? false
            self.stageScopedCmdBacktick = try c.decodeIfPresent(Bool.self, forKey: .stageScopedCmdBacktick) ?? true
            self.highlightSwitchedWindow = try c.decodeIfPresent(Bool.self, forKey: .highlightSwitchedWindow) ?? true
            self.appearanceOverrideRaw = try c.decodeIfPresent(String.self, forKey: .appearanceOverrideRaw) ?? AppAppearanceOverride.system.rawValue
            self.quitBehaviorRaw = try c.decodeIfPresent(String.self, forKey: .quitBehaviorRaw) ?? AppQuitBehavior.restoreAllWindows.rawValue
            self.bentoTabBarPlacementRaw = try c.decodeIfPresent(String.self, forKey: .bentoTabBarPlacementRaw) ?? PresetTabBarPlacement.top.rawValue
            self.bentoAutoHideTabBar = try c.decodeIfPresent(Bool.self, forKey: .bentoAutoHideTabBar) ?? false
            self.bentoHideSingleWindowTabBar = try c.decodeIfPresent(Bool.self, forKey: .bentoHideSingleWindowTabBar) ?? false
            self.bentoSinglePaneVerticalTabs = try c.decodeIfPresent(Bool.self, forKey: .bentoSinglePaneVerticalTabs) ?? false
            self.excludedDisplayKeys = try c.decodeIfPresent([String].self, forKey: .excludedDisplayKeys) ?? []
            self.pinnedDisplayKeys = try c.decodeIfPresent([String].self, forKey: .pinnedDisplayKeys) ?? []
            self.menuBarConfiguration = try c.decodeIfPresent(MenuBarDisplayConfiguration.self, forKey: .menuBarConfiguration) ?? .default
            self.aiEndpointRegionRaw = try c.decodeIfPresent(String.self, forKey: .aiEndpointRegionRaw) ?? AIEndpointRegionPreset.international.rawValue
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let legacyModeRaw = try legacyContainer.decodeIfPresent(String.self, forKey: .tabStackOverviewModeRaw)
            let decodedAutoShow = try c.decodeIfPresent(Bool.self, forKey: .tabStackOverviewAutoShowOnMissionControl) ?? true
            self.tabStackOverviewAutoShowOnMissionControl = (legacyModeRaw == "off") ? false : decodedAutoShow
            self.tabStackOverviewPreferThumbnails = try c.decodeIfPresent(Bool.self, forKey: .tabStackOverviewPreferThumbnails) ?? true
            let hotkeyConfigured = try c.decodeIfPresent(Bool.self, forKey: .tabStackOverviewHotkeyConfigured) ?? false
            self.tabStackOverviewHotkeyConfigured = hotkeyConfigured
            if hotkeyConfigured {
                self.tabStackOverviewHotkey = try c.decodeIfPresent(ShortcutKeyCombo.self, forKey: .tabStackOverviewHotkey)
            } else {
                self.tabStackOverviewHotkey = TabStackOverviewDefaults.defaultHotkey
            }
            self.confirmCloseStageShortcut = try c.decodeIfPresent(Bool.self, forKey: .confirmCloseStageShortcut) ?? true
            self.updateChannelRaw = try c.decodeIfPresent(String.self, forKey: .updateChannelRaw) ?? UpdateChannel.stableOnly.rawValue
            self.skippedUpdateIdentifier = try c.decodeIfPresent(String.self, forKey: .skippedUpdateIdentifier)
            self.updateRemindLaterUntilEpoch = try c.decodeIfPresent(TimeInterval.self, forKey: .updateRemindLaterUntilEpoch)
            self.cachedUpdateETag = try c.decodeIfPresent(String.self, forKey: .cachedUpdateETag)
            self.lastUpdateCheckEpoch = try c.decodeIfPresent(TimeInterval.self, forKey: .lastUpdateCheckEpoch)
            self.cachedUpdateCandidate = try c.decodeIfPresent(ReleaseCandidate.self, forKey: .cachedUpdateCandidate)
            self.presetApplyTargetModeRaw = try c.decodeIfPresent(String.self, forKey: .presetApplyTargetModeRaw) ?? PresetApplyTargetMode.tabbedLayout.rawValue
            self.stageWindowHideStrategyRaw = try c.decodeIfPresent(String.self, forKey: .stageWindowHideStrategyRaw) ?? StageWindowHideStrategy.appHide.rawValue
            self.stageSwitchTransitionCurtainEnabled = try c.decodeIfPresent(Bool.self, forKey: .stageSwitchTransitionCurtainEnabled) ?? true
        }

        public init() {}
    }

    public var onboardingCompleted: Bool {
        didSet { persist() }
    }

    public var stagesBarFlashOnSwitch: Bool {
        didSet { persist() }
    }

    public var magicKeyConfiguration: MagicKeyConfiguration {
        didSet { persist() }
    }

    public var aiExcludeHiddenWindows: Bool {
        didSet {
            if !isApplyingBulkUpdate && aiPrivacyOptions.excludeHiddenWindows != aiExcludeHiddenWindows {
                isApplyingBulkUpdate = true
                aiPrivacyOptions.excludeHiddenWindows = aiExcludeHiddenWindows
                isApplyingBulkUpdate = false
            }
            persist()
        }
    }

    public var aiOnlyActiveStage: Bool {
        didSet {
            if !isApplyingBulkUpdate && aiPrivacyOptions.onlyActiveStage != aiOnlyActiveStage {
                isApplyingBulkUpdate = true
                aiPrivacyOptions.onlyActiveStage = aiOnlyActiveStage
                isApplyingBulkUpdate = false
            }
            persist()
        }
    }

    public var defaultWindowMode: DefaultWindowMode {
        didSet { persist() }
    }

    public var languageOverride: AppLanguage {
        didSet {
            L10n.activeLanguageOverride = languageOverride
            persist()
        }
    }

    public var showMenuBarIcon: Bool {
        didSet { persist() }
    }

    public var autoCheckUpdates: Bool {
        didSet { persist() }
    }

    public var trackpadGesturesEnabled: Bool {
        didSet { persist() }
    }

    public var stagesBarConfiguration: StagesBarConfiguration {
        didSet { persist() }
    }

    public var switcherLayoutMode: SwitcherLayoutMode {
        didSet { persist() }
    }

    public var switcherGroupingMode: SwitcherGroupingMode {
        didSet { persist() }
    }

    public var switcherSortOrder: SwitcherSortOrder {
        didSet { persist() }
    }

    public var switcherGridColumns: Int {
        didSet {
            let clamped = max(1, min(8, switcherGridColumns))
            if clamped != switcherGridColumns {
                switcherGridColumns = clamped
                return
            }
            persist()
        }
    }

    public var switcherDefaultScope: SwitcherDefaultScope {
        didSet { persist() }
    }

    public var switcherEnableLiveThumbnails: Bool {
        didSet { persist() }
    }

    public var switcherInterceptionEnabled: Bool {
        didSet { persist() }
    }

    public var switcherIncludeMinimized: Bool {
        didSet { persist() }
    }

    public var switcherCurrentDisplayOnly: Bool {
        didSet { persist() }
    }

    public var switcherVisibleSpacesOnly: Bool {
        didSet { persist() }
    }

    public var switcherBackgroundTint: Double {
        didSet {
            let clamped = switcherBackgroundTint.isFinite ? min(max(0.0, switcherBackgroundTint), 1.0) : 0.45
            if clamped != switcherBackgroundTint {
                switcherBackgroundTint = clamped
                return
            }
            persist()
        }
    }

    public var switcherKeepOpenAfterRelease: Bool {
        didSet { persist() }
    }

    public var tilingResizeDelta: Double {
        didSet {
            let clamped = min(max(0.01, tilingResizeDelta), 0.25)
            if clamped != tilingResizeDelta {
                tilingResizeDelta = clamped
                return
            }
            persist()
        }
    }

    public var tilingMinLeafSize: Double {
        didSet {
            let clamped = max(0, tilingMinLeafSize)
            if clamped != tilingMinLeafSize {
                tilingMinLeafSize = clamped
                return
            }
            persist()
        }
    }

    public var tilingDividerThickness: Double {
        didSet {
            let clamped = max(4, tilingDividerThickness)
            if clamped != tilingDividerThickness {
                tilingDividerThickness = clamped
                return
            }
            persist()
        }
    }

    public var tilingAutoBSPEnabled: Bool {
        didSet { persist() }
    }

    public var tilingPreferFocusedLeaf: Bool {
        didSet { persist() }
    }

    public var dragToSnapEnabled: Bool {
        didSet { persist() }
    }

    public var dragToTileEnabled: Bool {
        didSet { persist() }
    }

    public var snapGap: Double {
        didSet {
            let clamped = max(0, snapGap)
            if clamped != snapGap {
                snapGap = clamped
                return
            }
            persist()
        }
    }

    public var springAnimationEnabled: Bool {
        didSet { persist() }
    }

    public var springStiffness: Double {
        didSet {
            let clamped = max(10, springStiffness)
            if clamped != springStiffness {
                springStiffness = clamped
                return
            }
            persist()
        }
    }

    public var springDampingRatio: Double {
        didSet {
            let clamped = max(0.1, springDampingRatio)
            if clamped != springDampingRatio {
                springDampingRatio = clamped
                return
            }
            persist()
        }
    }

    public var springConvergenceThreshold: Double {
        didSet {
            let clamped = max(0.1, springConvergenceThreshold)
            if clamped != springConvergenceThreshold {
                springConvergenceThreshold = clamped
                return
            }
            persist()
        }
    }

    public var bentoTabBarHeight: Double {
        didSet {
            let clamped = max(18, bentoTabBarHeight)
            if clamped != bentoTabBarHeight {
                bentoTabBarHeight = clamped
                return
            }
            persist()
        }
    }

    public var bentoReserveTabBarSpace: Bool {
        didSet { persist() }
    }

    public var workspaceRestoreBrowserTabs: Bool {
        didSet { persist() }
    }

    public var workspaceLaunchMissingApps: Bool {
        didSet { persist() }
    }

    public var workspaceDefaultMissingDisplayPolicy: MissingDisplayPolicy {
        didSet { persist() }
    }

    public var aiPrivacyOptions: AIStagingPrivacyOptions {
        didSet {
            if !isApplyingBulkUpdate {
                isApplyingBulkUpdate = true
                if aiExcludeHiddenWindows != aiPrivacyOptions.excludeHiddenWindows {
                    aiExcludeHiddenWindows = aiPrivacyOptions.excludeHiddenWindows
                }
                if aiOnlyActiveStage != aiPrivacyOptions.onlyActiveStage {
                    aiOnlyActiveStage = aiPrivacyOptions.onlyActiveStage
                }
                isApplyingBulkUpdate = false
            }
            persist()
        }
    }

    public var displayModeOverrides: [String: DefaultWindowMode] {
        didSet { persist() }
    }

    public var sharedStageBundleIDs: [String] {
        didSet { persist() }
    }

    // MARK: - P1/P2 Extended Reactive Preferences
    public var menuBarIndicatorStyle: MenuBarIndicatorStyle {
        didSet { persist() }
    }
    public var stagesBarPreviewStyle: StagesBarPreviewStyle {
        didSet { persist() }
    }
    public var stageOptionScrollEnabled: Bool {
        didSet { persist() }
    }
    public var stageSwitchOnSend: Bool {
        didSet { persist() }
    }
    public var stageFollowOnRuleRoute: Bool {
        didSet { persist() }
    }
    public var followActivatedWindowStage: Bool {
        didSet {
            persist()
            onFollowActivatedWindowStageChanged?(followActivatedWindowStage)
        }
    }
    public var onFollowActivatedWindowStageChanged: ((Bool) -> Void)?
    public var stageScopedCmdBacktick: Bool {
        didSet { persist() }
    }
    public var highlightSwitchedWindow: Bool {
        didSet { persist() }
    }
    public var appearanceOverride: AppAppearanceOverride {
        didSet { persist() }
    }
    public var quitBehavior: AppQuitBehavior {
        didSet { persist() }
    }
    public var bentoTabBarPlacement: PresetTabBarPlacement {
        didSet { persist() }
    }
    public var bentoAutoHideTabBar: Bool {
        didSet { persist() }
    }
    public var bentoHideSingleWindowTabBar: Bool {
        didSet { persist() }
    }
    public var bentoSinglePaneVerticalTabs: Bool {
        didSet { persist() }
    }
    public var excludedDisplayKeys: Set<String> {
        didSet { persist() }
    }
    public var pinnedDisplayKeys: Set<String> {
        didSet { persist() }
    }
    public var menuBarConfiguration: MenuBarDisplayConfiguration {
        didSet { persist() }
    }
    public var aiEndpointRegion: AIEndpointRegionPreset {
        didSet { persist() }
    }
    public var tabStackOverviewAutoShowOnMissionControl: Bool {
        didSet { persist() }
    }
    public var tabStackOverviewPreferThumbnails: Bool {
        didSet { persist() }
    }
    public var tabStackOverviewHotkey: ShortcutKeyCombo? {
        didSet { persist() }
    }
    public var confirmCloseStageShortcut: Bool {
        didSet { persist() }
    }
    public var updateChannel: UpdateChannel {
        didSet { persist() }
    }
    public var skippedUpdateIdentifier: String? {
        didSet { persist() }
    }
    public var updateRemindLaterUntilEpoch: TimeInterval? {
        didSet { persist() }
    }
    public var cachedUpdateETag: String? {
        didSet { persist() }
    }
    public var lastUpdateCheckEpoch: TimeInterval? {
        didSet { persist() }
    }
    public var cachedUpdateCandidate: ReleaseCandidate? {
        didSet { persist() }
    }
    public var presetApplyTargetMode: PresetApplyTargetMode {
        didSet { persist() }
    }
    public var stageWindowHideStrategy: StageWindowHideStrategy {
        didSet { persist() }
    }
    public var stageSwitchTransitionCurtainEnabled: Bool {
        didSet { persist() }
    }

    public var updateRemindLaterUntil: Date? {
        get { updateRemindLaterUntilEpoch.map(Date.init(timeIntervalSince1970:)) }
        set { updateRemindLaterUntilEpoch = newValue?.timeIntervalSince1970 }
    }

    public var lastUpdateCheckDate: Date? {
        get { lastUpdateCheckEpoch.map(Date.init(timeIntervalSince1970:)) }
        set { lastUpdateCheckEpoch = newValue?.timeIntervalSince1970 }
    }

    // MARK: - M1 TabStack & NativeStack Preferences (#1–#14)
    public var ghostFramePreviewEnabled: Bool {
        didSet { persist() }
    }
    public var bentoSplitDropZoneFraction: Double {
        didSet {
            let clamped = min(max(0.0, bentoSplitDropZoneFraction), 0.40)
            if clamped != bentoSplitDropZoneFraction {
                bentoSplitDropZoneFraction = clamped
                return
            }
            persist()
        }
    }
    public var bentoSwapDropZoneEnabled: Bool {
        didSet { persist() }
    }
    public var bentoKeepEmptyPaneOnLastClose: Bool {
        didSet { persist() }
    }
    public var bentoShowEmptyPaneCloseButton: Bool {
        didSet { persist() }
    }
    public var bentoAppearanceStyle: BentoAppearanceStyle {
        didSet { persist() }
    }
    public var bentoPanePadding: Double {
        didSet {
            let clamped = max(0, bentoPanePadding)
            if clamped != bentoPanePadding {
                bentoPanePadding = clamped
                return
            }
            persist()
        }
    }
    public var bentoTabBarPadding: Double {
        didSet {
            let clamped = max(0, bentoTabBarPadding)
            if clamped != bentoTabBarPadding {
                bentoTabBarPadding = clamped
                return
            }
            persist()
        }
    }
    public var bentoPaneOpacity: Double {
        didSet {
            let clamped = min(max(0.1, bentoPaneOpacity), 1.0)
            if clamped != bentoPaneOpacity {
                bentoPaneOpacity = clamped
                return
            }
            persist()
        }
    }
    public var bentoTabBarOpacity: Double {
        didSet {
            let clamped = min(max(0.1, bentoTabBarOpacity), 1.0)
            if clamped != bentoTabBarOpacity {
                bentoTabBarOpacity = clamped
                return
            }
            persist()
        }
    }
    public var bentoTabBarWidth: Double {
        didSet {
            let clamped = min(max(140, bentoTabBarWidth), 320)
            if clamped != bentoTabBarWidth {
                bentoTabBarWidth = clamped
                return
            }
            persist()
        }
    }
    public var bentoIconRailWidth: Double {
        didSet {
            let clamped = min(max(32, bentoIconRailWidth), 48)
            if clamped != bentoIconRailWidth {
                bentoIconRailWidth = clamped
                return
            }
            persist()
        }
    }
    public var bentoTabBarDisplayMode: BentoTabBarDisplayMode {
        didSet { persist() }
    }
    public var bentoTabWidthStyle: BentoTabWidthStyle {
        didSet { persist() }
    }
    public var bentoTabTintMode: BentoTabTintMode {
        didSet { persist() }
    }
    public var bentoActiveTabTextColor: BentoTabTextColorOption {
        didSet { persist() }
    }
    public var bentoInactiveTabTextColor: BentoTabTextColorOption {
        didSet { persist() }
    }
    public var tabStackNewWindowPlacement: TabStackNewWindowPlacement {
        didSet { persist() }
    }
    public var tabStackAdjacentDirection: TabStackAdjacentDirection {
        didSet { persist() }
    }
    public var nativeStackEnabled: Bool {
        didSet { persist() }
    }
    public var nativeStackModifier: NativeStackModifierKey {
        didSet { persist() }
    }
    public var nativeStackHoverEnabled: Bool {
        didSet { persist() }
    }
    public var nativeStackHoverDelay: Double {
        didSet {
            let clamped = min(max(0.3, nativeStackHoverDelay), 3.0)
            if clamped != nativeStackHoverDelay {
                nativeStackHoverDelay = clamped
                return
            }
            persist()
        }
    }

    @ObservationIgnored
    public let userDefaults: UserDefaults
    @ObservationIgnored
    private var isApplyingBulkUpdate = false

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.onboardingCompleted = userDefaults.bool(forKey: Keys.onboardingCompleted)
        self.stagesBarFlashOnSwitch = userDefaults.bool(forKey: Keys.stagesBarFlashOnSwitch)
        if let magicData = userDefaults.data(forKey: Keys.magicKeyConfigurationData),
           let decodedMagic = try? JSONDecoder().decode(MagicKeyConfiguration.self, from: magicData) {
            self.magicKeyConfiguration = decodedMagic
        } else {
            self.magicKeyConfiguration = MagicKeyConfiguration()
        }

        let loadedRecord: GeneralPreferencesRecord
        if let data = userDefaults.data(forKey: Keys.generalPreferencesData),
           let decoded = try? JSONDecoder().decode(GeneralPreferencesRecord.self, from: data) {
            loadedRecord = decoded
        } else {
            loadedRecord = GeneralPreferencesRecord()
        }

        let resolvedExcludeHidden = (userDefaults.object(forKey: Keys.aiExcludeHiddenWindows) as? Bool)
            ?? loadedRecord.aiPrivacyConfig.excludeHiddenWindows
        let resolvedOnlyActive = (userDefaults.object(forKey: Keys.aiOnlyActiveStage) as? Bool)
            ?? loadedRecord.aiPrivacyConfig.onlyActiveStage
        self.aiExcludeHiddenWindows = resolvedExcludeHidden
        self.aiOnlyActiveStage = resolvedOnlyActive

        self.defaultWindowMode = loadedRecord.defaultWindowMode
        self.languageOverride = AppLanguage(rawValue: loadedRecord.languageOverride ?? "system") ?? .system
        self.showMenuBarIcon = loadedRecord.showMenuBarIcon
        self.autoCheckUpdates = loadedRecord.autoCheckUpdates
        self.trackpadGesturesEnabled = loadedRecord.trackpadGesturesEnabled
        self.stagesBarConfiguration = Self.stagesBarConfiguration(from: loadedRecord.stagesBarConfig)
        self.switcherLayoutMode = SwitcherLayoutMode(rawValue: loadedRecord.switcherConfig.layoutModeRawValue) ?? .grid
        self.switcherGroupingMode = SwitcherGroupingMode(rawValue: loadedRecord.switcherConfig.groupingModeRawValue) ?? .byStage
        self.switcherSortOrder = SwitcherSortOrder(rawValue: loadedRecord.switcherConfig.sortOrderRawValue) ?? .mru
        self.switcherGridColumns = max(1, loadedRecord.switcherConfig.gridColumns)
        self.switcherDefaultScope = SwitcherDefaultScope(rawValue: loadedRecord.switcherConfig.scopeRawValue) ?? .allWindows
        self.switcherEnableLiveThumbnails = loadedRecord.switcherConfig.enableLiveThumbnails
        var resolvedInterception = loadedRecord.switcherConfig.interceptSystemSwitcherHotKeys
        let interceptionMigrationKey = "openstage.migrated.switcherInterceptV2"
        if userDefaults === UserDefaults.standard, !userDefaults.bool(forKey: interceptionMigrationKey) {
            userDefaults.set(true, forKey: interceptionMigrationKey)
            resolvedInterception = true
        }
        self.switcherInterceptionEnabled = resolvedInterception
        self.switcherIncludeMinimized = loadedRecord.switcherConfig.includeMinimizedWindows
        self.switcherCurrentDisplayOnly = loadedRecord.switcherConfig.currentDisplayOnly
        self.switcherVisibleSpacesOnly = loadedRecord.switcherConfig.visibleSpacesOnly
        self.switcherBackgroundTint = min(max(0.0, loadedRecord.switcherConfig.backgroundTint), 1.0)
        self.switcherKeepOpenAfterRelease = loadedRecord.switcherConfig.keepOpenAfterRelease
        self.tilingResizeDelta = loadedRecord.tilingConfig.resizeDelta
        self.tilingMinLeafSize = loadedRecord.tilingConfig.minLeafSize
        self.tilingDividerThickness = loadedRecord.tilingConfig.dividerThickness
        var resolvedAutoBSP = loadedRecord.tilingConfig.autoBSPEnabled
        let autoTileMigrationKey = "openstage.migrated.nativeNoAutoTileV3"
        if userDefaults === UserDefaults.standard, !userDefaults.bool(forKey: autoTileMigrationKey) {
            userDefaults.set(true, forKey: autoTileMigrationKey)
            resolvedAutoBSP = false
        }
        self.tilingAutoBSPEnabled = resolvedAutoBSP
        self.tilingPreferFocusedLeaf = loadedRecord.tilingConfig.preferFocusedLeaf
        self.dragToSnapEnabled = loadedRecord.tilingConfig.dragToSnapEnabled
        self.dragToTileEnabled = loadedRecord.tilingConfig.dragToTileEnabled
        self.snapGap = loadedRecord.tilingConfig.snapGap
        self.springAnimationEnabled = loadedRecord.springConfig.enabled
        self.springStiffness = loadedRecord.springConfig.stiffness
        self.springDampingRatio = loadedRecord.springConfig.dampingRatio
        self.springConvergenceThreshold = loadedRecord.springConfig.convergenceThreshold
        self.bentoTabBarHeight = loadedRecord.tilingConfig.bentoTabBarHeight
        self.bentoReserveTabBarSpace = loadedRecord.tilingConfig.bentoReserveTabBarSpace
        self.ghostFramePreviewEnabled = loadedRecord.tilingConfig.ghostFramePreviewEnabled
        self.bentoSplitDropZoneFraction = min(max(0.0, loadedRecord.tilingConfig.bentoSplitDropZoneFraction), 0.40)
        self.bentoSwapDropZoneEnabled = loadedRecord.tilingConfig.bentoSwapDropZoneEnabled
        self.bentoKeepEmptyPaneOnLastClose = loadedRecord.tilingConfig.bentoKeepEmptyPaneOnLastClose
        self.bentoShowEmptyPaneCloseButton = loadedRecord.tilingConfig.bentoShowEmptyPaneCloseButton
        self.bentoAppearanceStyle = BentoAppearanceStyle(rawValue: loadedRecord.tilingConfig.bentoAppearanceStyleRaw) ?? .compact
        self.bentoPanePadding = max(0, loadedRecord.tilingConfig.bentoPanePadding)
        self.bentoTabBarPadding = max(0, loadedRecord.tilingConfig.bentoTabBarPadding)
        self.bentoPaneOpacity = min(max(0.1, loadedRecord.tilingConfig.bentoPaneOpacity), 1.0)
        self.bentoTabBarOpacity = min(max(0.1, loadedRecord.tilingConfig.bentoTabBarOpacity), 1.0)
        self.bentoTabBarWidth = min(max(140, loadedRecord.tilingConfig.bentoTabBarWidth), 320)
        self.bentoIconRailWidth = min(max(32, loadedRecord.tilingConfig.bentoIconRailWidth), 48)
        self.bentoTabBarDisplayMode = BentoTabBarDisplayMode(rawValue: loadedRecord.tilingConfig.bentoTabBarDisplayModeRaw) ?? .iconAndTitle
        self.bentoTabWidthStyle = BentoTabWidthStyle(rawValue: loadedRecord.tilingConfig.bentoTabWidthStyleRaw) ?? .wide
        self.bentoTabTintMode = BentoTabTintMode(rawValue: loadedRecord.tilingConfig.bentoTabTintModeRaw) ?? .accent
        self.bentoActiveTabTextColor = BentoTabTextColorOption(rawValue: loadedRecord.tilingConfig.bentoActiveTabTextColorRaw) ?? .primary
        self.bentoInactiveTabTextColor = BentoTabTextColorOption(rawValue: loadedRecord.tilingConfig.bentoInactiveTabTextColorRaw) ?? .secondary
        self.tabStackNewWindowPlacement = TabStackNewWindowPlacement(rawValue: loadedRecord.tilingConfig.tabStackNewWindowPlacementRaw) ?? .automatic
        self.tabStackAdjacentDirection = TabStackAdjacentDirection(rawValue: loadedRecord.tilingConfig.tabStackAdjacentDirectionRaw) ?? .right
        self.nativeStackEnabled = loadedRecord.tilingConfig.nativeStackEnabled
        self.nativeStackModifier = NativeStackModifierKey(rawValue: loadedRecord.tilingConfig.nativeStackModifierRaw) ?? .option
        self.nativeStackHoverEnabled = loadedRecord.tilingConfig.nativeStackHoverEnabled
        self.nativeStackHoverDelay = min(max(0.3, loadedRecord.tilingConfig.nativeStackHoverDelay), 3.0)
        self.workspaceRestoreBrowserTabs = loadedRecord.workspaceRestoreConfig.restoreBrowserTabs
        self.workspaceLaunchMissingApps = loadedRecord.workspaceRestoreConfig.launchMissingApps
        self.workspaceDefaultMissingDisplayPolicy = loadedRecord.workspaceRestoreConfig.defaultMissingDisplayPolicy
        self.aiPrivacyOptions = AIStagingPrivacyOptions(
            redactWindowTitles: loadedRecord.aiPrivacyConfig.redactWindowTitles,
            maxWindows: loadedRecord.aiPrivacyConfig.maxWindows,
            maxTitleLength: loadedRecord.aiPrivacyConfig.maxTitleLength,
            includeMinimizedWindows: loadedRecord.aiPrivacyConfig.includeMinimizedWindows,
            excludeHiddenWindows: resolvedExcludeHidden,
            onlyActiveStage: resolvedOnlyActive
        )
        self.displayModeOverrides = loadedRecord.displayModeOverrides
        self.sharedStageBundleIDs = loadedRecord.sharedStageBundleIDs

        let decodedExt: ExtendedPreferencesPayload?
        if let extData = userDefaults.data(forKey: Keys.extendedPreferencesData),
           let decoded = try? JSONDecoder().decode(ExtendedPreferencesPayload.self, from: extData) {
            decodedExt = decoded
        } else {
            decodedExt = nil
        }
        let ext = decodedExt ?? ExtendedPreferencesPayload()
        self.menuBarIndicatorStyle = MenuBarIndicatorStyle(rawValue: ext.menuBarIndicatorStyleRaw) ?? .iconAndName
        self.stagesBarPreviewStyle = StagesBarPreviewStyle(rawValue: ext.stagesBarPreviewStyleRaw) ?? .thumbnails
        self.stageOptionScrollEnabled = ext.stageOptionScrollEnabled
        self.stageSwitchOnSend = ext.stageSwitchOnSend
        self.stageFollowOnRuleRoute = ext.stageFollowOnRuleRoute
        self.followActivatedWindowStage = ext.followActivatedWindowStage
        self.stageScopedCmdBacktick = ext.stageScopedCmdBacktick
        self.highlightSwitchedWindow = ext.highlightSwitchedWindow
        self.appearanceOverride = AppAppearanceOverride(rawValue: ext.appearanceOverrideRaw) ?? .system
        self.quitBehavior = AppQuitBehavior(rawValue: ext.quitBehaviorRaw) ?? .restoreAllWindows
        let placementRaw = decodedExt?.bentoTabBarPlacementRaw ?? loadedRecord.tilingConfig.bentoTabBarPlacementRaw
        self.bentoTabBarPlacement = PresetTabBarPlacement(rawValue: placementRaw) ?? .top
        self.bentoAutoHideTabBar = decodedExt?.bentoAutoHideTabBar ?? loadedRecord.tilingConfig.bentoAutoHideTabBar
        self.bentoHideSingleWindowTabBar = decodedExt?.bentoHideSingleWindowTabBar ?? loadedRecord.tilingConfig.bentoHideSingleWindowTabBar
        self.bentoSinglePaneVerticalTabs = decodedExt?.bentoSinglePaneVerticalTabs ?? loadedRecord.tilingConfig.bentoSinglePaneVerticalTabs
        self.excludedDisplayKeys = Set(ext.excludedDisplayKeys)
        self.pinnedDisplayKeys = Set(ext.pinnedDisplayKeys)
        self.menuBarConfiguration = ext.menuBarConfiguration
        self.aiEndpointRegion = AIEndpointRegionPreset(rawValue: ext.aiEndpointRegionRaw) ?? .international
        self.tabStackOverviewAutoShowOnMissionControl = ext.tabStackOverviewAutoShowOnMissionControl
        self.tabStackOverviewPreferThumbnails = ext.tabStackOverviewPreferThumbnails
        self.tabStackOverviewHotkey = ext.tabStackOverviewHotkey
        self.confirmCloseStageShortcut = ext.confirmCloseStageShortcut
        self.updateChannel = UpdateChannel(rawValue: ext.updateChannelRaw) ?? .stableOnly
        self.skippedUpdateIdentifier = ext.skippedUpdateIdentifier
        self.updateRemindLaterUntilEpoch = ext.updateRemindLaterUntilEpoch
        self.cachedUpdateETag = ext.cachedUpdateETag
        self.lastUpdateCheckEpoch = ext.lastUpdateCheckEpoch
        self.cachedUpdateCandidate = ext.cachedUpdateCandidate
        self.presetApplyTargetMode = PresetApplyTargetMode(rawValue: ext.presetApplyTargetModeRaw) ?? .tabbedLayout
        self.stageWindowHideStrategy = StageWindowHideStrategy(rawValue: ext.stageWindowHideStrategyRaw) ?? .appHide
        self.stageSwitchTransitionCurtainEnabled = ext.stageSwitchTransitionCurtainEnabled

        let flushPaddingMigrationKey = "openstage.migrated.flushTabBarPaddingV1"
        if userDefaults === UserDefaults.standard, !userDefaults.bool(forKey: flushPaddingMigrationKey) {
            userDefaults.set(true, forKey: flushPaddingMigrationKey)
            if self.bentoTabBarPadding == 4, self.bentoAppearanceStyle != .custom {
                self.bentoTabBarPadding = 0
                persist()
            }
        }

        let keepFloatingMigrationKey = "openstage.migrated.keepNewWindowsFloatingV2"
        if userDefaults === UserDefaults.standard, !userDefaults.bool(forKey: keepFloatingMigrationKey) {
            userDefaults.set(true, forKey: keepFloatingMigrationKey)
            if self.tabStackNewWindowPlacement != .keepFloating {
                self.tabStackNewWindowPlacement = .keepFloating
                persist()
            }
        }

        let noAutoSwitchInactiveMigrationKey = "openstage.migrated.noAutoSwitchInactiveAppV1"
        if userDefaults === UserDefaults.standard, !userDefaults.bool(forKey: noAutoSwitchInactiveMigrationKey) {
            userDefaults.set(true, forKey: noAutoSwitchInactiveMigrationKey)
            if self.followActivatedWindowStage {
                self.followActivatedWindowStage = false
                persist()
            }
        }

        L10n.activeLanguageOverride = self.languageOverride
    }

    public var currentSpringConfiguration: SpringConfiguration {
        SpringConfiguration(
            stiffness: springStiffness,
            dampingRatio: springDampingRatio,
            convergenceThreshold: CGFloat(springConvergenceThreshold)
        )
    }

    public var currentWorkspaceRestoreConfiguration: WorkspaceRestoreConfiguration {
        WorkspaceRestoreConfiguration(
            restoreBrowserTabs: workspaceRestoreBrowserTabs,
            launchMissingApps: workspaceLaunchMissingApps
        )
    }

    public func makeGeneralPreferencesRecord(launchAtLogin: Bool) -> GeneralPreferencesRecord {
        GeneralPreferencesRecord(
            defaultWindowMode: defaultWindowMode,
            launchAtLogin: launchAtLogin,
            languageOverride: languageOverride == .system ? nil : languageOverride.rawValue,
            showMenuBarIcon: showMenuBarIcon,
            autoCheckUpdates: autoCheckUpdates,
            trackpadGesturesEnabled: trackpadGesturesEnabled,
            stagesBarConfig: StagesBarConfigRecord(
                edgeRawValue: stagesBarConfiguration.edge.rawValue,
                hotEdgeThickness: Double(stagesBarConfiguration.hotEdgeThickness),
                autoShowDwellMs: Int(stagesBarConfiguration.autoShowDwellDuration.components.seconds * 1_000
                    + stagesBarConfiguration.autoShowDwellDuration.components.attoseconds / 1_000_000_000_000_000),
                autoHideDelayMs: Int(stagesBarConfiguration.autoHideDelay.components.seconds * 1_000
                    + stagesBarConfiguration.autoHideDelay.components.attoseconds / 1_000_000_000_000_000),
                panelWidth: Double(stagesBarConfiguration.panelWidth),
                panelHeightRatio: Double(stagesBarConfiguration.panelHeightRatio),
                margin: Double(stagesBarConfiguration.margin),
                isAutoHideEnabled: stagesBarConfiguration.isAutoHideEnabled
            ),
            switcherConfig: SwitcherConfigRecord(
                layoutModeRawValue: switcherLayoutMode.rawValue,
                groupingModeRawValue: switcherGroupingMode.rawValue,
                sortOrderRawValue: switcherSortOrder.rawValue,
                gridColumns: switcherGridColumns,
                scopeRawValue: switcherDefaultScope.rawValue,
                enableLiveThumbnails: switcherEnableLiveThumbnails,
                interceptSystemSwitcherHotKeys: switcherInterceptionEnabled,
                includeMinimizedWindows: switcherIncludeMinimized,
                currentDisplayOnly: switcherCurrentDisplayOnly,
                visibleSpacesOnly: switcherVisibleSpacesOnly,
                backgroundTint: switcherBackgroundTint,
                keepOpenAfterRelease: switcherKeepOpenAfterRelease
            ),
            tilingConfig: TilingConfigRecord(
                resizeDelta: tilingResizeDelta,
                minLeafSize: tilingMinLeafSize,
                dividerThickness: tilingDividerThickness,
                autoBSPEnabled: tilingAutoBSPEnabled,
                preferFocusedLeaf: tilingPreferFocusedLeaf,
                dragToSnapEnabled: dragToSnapEnabled,
                dragToTileEnabled: dragToTileEnabled,
                snapGap: snapGap,
                bentoTabBarHeight: bentoTabBarHeight,
                bentoReserveTabBarSpace: bentoReserveTabBarSpace,
                ghostFramePreviewEnabled: ghostFramePreviewEnabled,
                bentoSplitDropZoneFraction: bentoSplitDropZoneFraction,
                bentoSwapDropZoneEnabled: bentoSwapDropZoneEnabled,
                bentoKeepEmptyPaneOnLastClose: bentoKeepEmptyPaneOnLastClose,
                bentoShowEmptyPaneCloseButton: bentoShowEmptyPaneCloseButton,
                bentoAppearanceStyleRaw: bentoAppearanceStyle.rawValue,
                bentoPanePadding: bentoPanePadding,
                bentoTabBarPadding: bentoTabBarPadding,
                bentoPaneOpacity: bentoPaneOpacity,
                bentoTabBarOpacity: bentoTabBarOpacity,
                bentoTabBarWidth: bentoTabBarWidth,
                bentoIconRailWidth: bentoIconRailWidth,
                bentoTabBarDisplayModeRaw: bentoTabBarDisplayMode.rawValue,
                bentoTabBarPlacementRaw: bentoTabBarPlacement.rawValue,
                bentoAutoHideTabBar: bentoAutoHideTabBar,
                bentoHideSingleWindowTabBar: bentoHideSingleWindowTabBar,
                bentoSinglePaneVerticalTabs: bentoSinglePaneVerticalTabs,
                bentoTabWidthStyleRaw: bentoTabWidthStyle.rawValue,
                bentoTabTintModeRaw: bentoTabTintMode.rawValue,
                bentoActiveTabTextColorRaw: bentoActiveTabTextColor.rawValue,
                bentoInactiveTabTextColorRaw: bentoInactiveTabTextColor.rawValue,
                tabStackNewWindowPlacementRaw: tabStackNewWindowPlacement.rawValue,
                tabStackAdjacentDirectionRaw: tabStackAdjacentDirection.rawValue,
                nativeStackEnabled: nativeStackEnabled,
                nativeStackModifierRaw: nativeStackModifier.rawValue,
                nativeStackHoverEnabled: nativeStackHoverEnabled,
                nativeStackHoverDelay: nativeStackHoverDelay
            ),
            springConfig: SpringConfigRecord(
                enabled: springAnimationEnabled,
                stiffness: springStiffness,
                dampingRatio: springDampingRatio,
                convergenceThreshold: springConvergenceThreshold
            ),
            workspaceRestoreConfig: WorkspaceRestoreConfigRecord(
                restoreBrowserTabs: workspaceRestoreBrowserTabs,
                launchMissingApps: workspaceLaunchMissingApps,
                defaultMissingDisplayPolicy: workspaceDefaultMissingDisplayPolicy
            ),
            aiPrivacyConfig: AIPrivacyConfigRecord(
                redactWindowTitles: aiPrivacyOptions.redactWindowTitles,
                maxWindows: aiPrivacyOptions.maxWindows,
                maxTitleLength: aiPrivacyOptions.maxTitleLength,
                includeMinimizedWindows: aiPrivacyOptions.includeMinimizedWindows,
                excludeHiddenWindows: aiPrivacyOptions.excludeHiddenWindows,
                onlyActiveStage: aiPrivacyOptions.onlyActiveStage
            ),
            displayModeOverrides: displayModeOverrides,
            sharedStageBundleIDs: sharedStageBundleIDs
        )
    }

    public func apply(_ record: GeneralPreferencesRecord) {
        isApplyingBulkUpdate = true
        defer {
            isApplyingBulkUpdate = false
            persist()
        }

        defaultWindowMode = record.defaultWindowMode
        languageOverride = AppLanguage(rawValue: record.languageOverride ?? "system") ?? .system
        L10n.activeLanguageOverride = languageOverride
        showMenuBarIcon = record.showMenuBarIcon
        autoCheckUpdates = record.autoCheckUpdates
        trackpadGesturesEnabled = record.trackpadGesturesEnabled
        stagesBarConfiguration = Self.stagesBarConfiguration(from: record.stagesBarConfig)
        switcherLayoutMode = SwitcherLayoutMode(rawValue: record.switcherConfig.layoutModeRawValue) ?? .grid
        switcherGroupingMode = SwitcherGroupingMode(rawValue: record.switcherConfig.groupingModeRawValue) ?? .byStage
        switcherSortOrder = SwitcherSortOrder(rawValue: record.switcherConfig.sortOrderRawValue) ?? .mru
        switcherGridColumns = max(1, record.switcherConfig.gridColumns)
        switcherDefaultScope = SwitcherDefaultScope(rawValue: record.switcherConfig.scopeRawValue) ?? .allWindows
        switcherEnableLiveThumbnails = record.switcherConfig.enableLiveThumbnails
        switcherInterceptionEnabled = record.switcherConfig.interceptSystemSwitcherHotKeys
        switcherIncludeMinimized = record.switcherConfig.includeMinimizedWindows
        switcherCurrentDisplayOnly = record.switcherConfig.currentDisplayOnly
        switcherVisibleSpacesOnly = record.switcherConfig.visibleSpacesOnly
        switcherBackgroundTint = min(max(0.0, record.switcherConfig.backgroundTint), 1.0)
        switcherKeepOpenAfterRelease = record.switcherConfig.keepOpenAfterRelease
        tilingResizeDelta = record.tilingConfig.resizeDelta
        tilingMinLeafSize = record.tilingConfig.minLeafSize
        tilingDividerThickness = record.tilingConfig.dividerThickness
        tilingAutoBSPEnabled = record.tilingConfig.autoBSPEnabled
        tilingPreferFocusedLeaf = record.tilingConfig.preferFocusedLeaf
        dragToSnapEnabled = record.tilingConfig.dragToSnapEnabled
        dragToTileEnabled = record.tilingConfig.dragToTileEnabled
        snapGap = record.tilingConfig.snapGap
        springAnimationEnabled = record.springConfig.enabled
        springStiffness = record.springConfig.stiffness
        springDampingRatio = record.springConfig.dampingRatio
        springConvergenceThreshold = record.springConfig.convergenceThreshold
        bentoTabBarHeight = record.tilingConfig.bentoTabBarHeight
        bentoReserveTabBarSpace = record.tilingConfig.bentoReserveTabBarSpace
        ghostFramePreviewEnabled = record.tilingConfig.ghostFramePreviewEnabled
        bentoSplitDropZoneFraction = min(max(0.0, record.tilingConfig.bentoSplitDropZoneFraction), 0.40)
        bentoSwapDropZoneEnabled = record.tilingConfig.bentoSwapDropZoneEnabled
        bentoKeepEmptyPaneOnLastClose = record.tilingConfig.bentoKeepEmptyPaneOnLastClose
        bentoShowEmptyPaneCloseButton = record.tilingConfig.bentoShowEmptyPaneCloseButton
        bentoAppearanceStyle = BentoAppearanceStyle(rawValue: record.tilingConfig.bentoAppearanceStyleRaw) ?? .compact
        bentoPanePadding = max(0, record.tilingConfig.bentoPanePadding)
        bentoTabBarPadding = max(0, record.tilingConfig.bentoTabBarPadding)
        bentoPaneOpacity = min(max(0.1, record.tilingConfig.bentoPaneOpacity), 1.0)
        bentoTabBarOpacity = min(max(0.1, record.tilingConfig.bentoTabBarOpacity), 1.0)
        bentoTabBarWidth = min(max(140, record.tilingConfig.bentoTabBarWidth), 320)
        bentoIconRailWidth = min(max(32, record.tilingConfig.bentoIconRailWidth), 48)
        bentoTabBarDisplayMode = BentoTabBarDisplayMode(rawValue: record.tilingConfig.bentoTabBarDisplayModeRaw) ?? .iconAndTitle
        bentoTabBarPlacement = PresetTabBarPlacement(rawValue: record.tilingConfig.bentoTabBarPlacementRaw) ?? .top
        bentoAutoHideTabBar = record.tilingConfig.bentoAutoHideTabBar
        bentoHideSingleWindowTabBar = record.tilingConfig.bentoHideSingleWindowTabBar
        bentoSinglePaneVerticalTabs = record.tilingConfig.bentoSinglePaneVerticalTabs
        bentoTabWidthStyle = BentoTabWidthStyle(rawValue: record.tilingConfig.bentoTabWidthStyleRaw) ?? .wide
        bentoTabTintMode = BentoTabTintMode(rawValue: record.tilingConfig.bentoTabTintModeRaw) ?? .accent
        bentoActiveTabTextColor = BentoTabTextColorOption(rawValue: record.tilingConfig.bentoActiveTabTextColorRaw) ?? .primary
        bentoInactiveTabTextColor = BentoTabTextColorOption(rawValue: record.tilingConfig.bentoInactiveTabTextColorRaw) ?? .secondary
        tabStackNewWindowPlacement = TabStackNewWindowPlacement(rawValue: record.tilingConfig.tabStackNewWindowPlacementRaw) ?? .automatic
        tabStackAdjacentDirection = TabStackAdjacentDirection(rawValue: record.tilingConfig.tabStackAdjacentDirectionRaw) ?? .right
        nativeStackEnabled = record.tilingConfig.nativeStackEnabled
        nativeStackModifier = NativeStackModifierKey(rawValue: record.tilingConfig.nativeStackModifierRaw) ?? .option
        nativeStackHoverEnabled = record.tilingConfig.nativeStackHoverEnabled
        nativeStackHoverDelay = min(max(0.3, record.tilingConfig.nativeStackHoverDelay), 3.0)
        workspaceRestoreBrowserTabs = record.workspaceRestoreConfig.restoreBrowserTabs
        workspaceLaunchMissingApps = record.workspaceRestoreConfig.launchMissingApps
        workspaceDefaultMissingDisplayPolicy = record.workspaceRestoreConfig.defaultMissingDisplayPolicy
        aiExcludeHiddenWindows = record.aiPrivacyConfig.excludeHiddenWindows
        aiOnlyActiveStage = record.aiPrivacyConfig.onlyActiveStage
        aiPrivacyOptions = AIStagingPrivacyOptions(
            redactWindowTitles: record.aiPrivacyConfig.redactWindowTitles,
            maxWindows: record.aiPrivacyConfig.maxWindows,
            maxTitleLength: record.aiPrivacyConfig.maxTitleLength,
            includeMinimizedWindows: record.aiPrivacyConfig.includeMinimizedWindows,
            excludeHiddenWindows: record.aiPrivacyConfig.excludeHiddenWindows,
            onlyActiveStage: record.aiPrivacyConfig.onlyActiveStage
        )
        displayModeOverrides = record.displayModeOverrides
        sharedStageBundleIDs = record.sharedStageBundleIDs
    }

    public func applyBentoAppearanceStyle(_ style: BentoAppearanceStyle) {
        isApplyingBulkUpdate = true
        defer {
            isApplyingBulkUpdate = false
            persist()
        }
        bentoAppearanceStyle = style
        switch style {
        case .compact:
            bentoPanePadding = 0
            bentoTabBarPadding = 0
            bentoPaneOpacity = 1.0
            bentoTabBarOpacity = 0.78
            bentoTabWidthStyle = .narrow
            bentoTabTintMode = .neutral
            bentoActiveTabTextColor = .primary
            bentoInactiveTabTextColor = .secondary
            snapGap = 4
        case .comfortable:
            bentoPanePadding = 4
            bentoTabBarPadding = 0
            bentoPaneOpacity = 1.0
            bentoTabBarOpacity = 0.92
            bentoTabWidthStyle = .wide
            bentoTabTintMode = .accent
            bentoActiveTabTextColor = .primary
            bentoInactiveTabTextColor = .secondary
            snapGap = 8
        case .custom:
            break
        }
    }

    public func resetBentoAppearanceToDefaults() {
        isApplyingBulkUpdate = true
        bentoAppearanceStyle = .compact
        bentoTabBarHeight = 28
        bentoReserveTabBarSpace = true
        bentoTabBarPlacement = .top
        bentoAutoHideTabBar = false
        bentoHideSingleWindowTabBar = false
        bentoSinglePaneVerticalTabs = false
        bentoShowEmptyPaneCloseButton = true
        bentoKeepEmptyPaneOnLastClose = true
        bentoSplitDropZoneFraction = 0.22
        bentoSwapDropZoneEnabled = true
        bentoPanePadding = 0
        bentoTabBarPadding = 0
        bentoPaneOpacity = 1.0
        bentoTabBarOpacity = 0.85
        bentoTabBarWidth = 180
        bentoIconRailWidth = 40
        bentoTabBarDisplayMode = .iconAndTitle
        bentoTabWidthStyle = .wide
        bentoTabTintMode = .accent
        bentoActiveTabTextColor = .primary
        bentoInactiveTabTextColor = .secondary
        snapGap = 0
        isApplyingBulkUpdate = false
        persist()
    }

    public func resetToDefaults() {
        isApplyingBulkUpdate = true
        stagesBarFlashOnSwitch = false
        magicKeyConfiguration = MagicKeyConfiguration()
        aiExcludeHiddenWindows = false
        aiOnlyActiveStage = false
        menuBarIndicatorStyle = .iconAndName
        stagesBarPreviewStyle = .thumbnails
        stageOptionScrollEnabled = true
        stageSwitchOnSend = false
        stageFollowOnRuleRoute = true
        followActivatedWindowStage = false
        stageScopedCmdBacktick = true
        highlightSwitchedWindow = true
        appearanceOverride = .system
        quitBehavior = .restoreAllWindows
        bentoTabBarPlacement = .top
        bentoAutoHideTabBar = false
        bentoHideSingleWindowTabBar = false
        bentoSinglePaneVerticalTabs = false
        excludedDisplayKeys = []
        pinnedDisplayKeys = []
        menuBarConfiguration = .default
        aiEndpointRegion = .international
        tabStackOverviewAutoShowOnMissionControl = true
        tabStackOverviewPreferThumbnails = true
        tabStackOverviewHotkey = TabStackOverviewDefaults.defaultHotkey
        confirmCloseStageShortcut = true
        updateChannel = .stableOnly
        skippedUpdateIdentifier = nil
        updateRemindLaterUntilEpoch = nil
        cachedUpdateETag = nil
        lastUpdateCheckEpoch = nil
        cachedUpdateCandidate = nil
        presetApplyTargetMode = .tabbedLayout
        stageWindowHideStrategy = .appHide
        stageSwitchTransitionCurtainEnabled = true
        isApplyingBulkUpdate = false
        apply(GeneralPreferencesRecord())
    }

    public func persist() {
        guard !isApplyingBulkUpdate else { return }
        userDefaults.set(onboardingCompleted, forKey: Keys.onboardingCompleted)
        userDefaults.set(stagesBarFlashOnSwitch, forKey: Keys.stagesBarFlashOnSwitch)
        userDefaults.set(aiExcludeHiddenWindows, forKey: Keys.aiExcludeHiddenWindows)
        userDefaults.set(aiOnlyActiveStage, forKey: Keys.aiOnlyActiveStage)
        if let magicData = try? JSONEncoder().encode(magicKeyConfiguration) {
            userDefaults.set(magicData, forKey: Keys.magicKeyConfigurationData)
        }
        var ext = ExtendedPreferencesPayload()
        ext.menuBarIndicatorStyleRaw = menuBarIndicatorStyle.rawValue
        ext.stagesBarPreviewStyleRaw = stagesBarPreviewStyle.rawValue
        ext.stageOptionScrollEnabled = stageOptionScrollEnabled
        ext.stageSwitchOnSend = stageSwitchOnSend
        ext.stageFollowOnRuleRoute = stageFollowOnRuleRoute
        ext.followActivatedWindowStage = followActivatedWindowStage
        ext.stageScopedCmdBacktick = stageScopedCmdBacktick
        ext.highlightSwitchedWindow = highlightSwitchedWindow
        ext.appearanceOverrideRaw = appearanceOverride.rawValue
        ext.quitBehaviorRaw = quitBehavior.rawValue
        ext.bentoTabBarPlacementRaw = bentoTabBarPlacement.rawValue
        ext.bentoAutoHideTabBar = bentoAutoHideTabBar
        ext.bentoHideSingleWindowTabBar = bentoHideSingleWindowTabBar
        ext.bentoSinglePaneVerticalTabs = bentoSinglePaneVerticalTabs
        ext.excludedDisplayKeys = excludedDisplayKeys.sorted()
        ext.pinnedDisplayKeys = pinnedDisplayKeys.sorted()
        ext.menuBarConfiguration = menuBarConfiguration
        ext.aiEndpointRegionRaw = aiEndpointRegion.rawValue
        ext.tabStackOverviewAutoShowOnMissionControl = tabStackOverviewAutoShowOnMissionControl
        ext.tabStackOverviewPreferThumbnails = tabStackOverviewPreferThumbnails
        ext.tabStackOverviewHotkey = tabStackOverviewHotkey
        ext.tabStackOverviewHotkeyConfigured = true
        ext.confirmCloseStageShortcut = confirmCloseStageShortcut
        ext.updateChannelRaw = updateChannel.rawValue
        ext.skippedUpdateIdentifier = skippedUpdateIdentifier
        ext.updateRemindLaterUntilEpoch = updateRemindLaterUntilEpoch
        ext.cachedUpdateETag = cachedUpdateETag
        ext.lastUpdateCheckEpoch = lastUpdateCheckEpoch
        ext.cachedUpdateCandidate = cachedUpdateCandidate
        ext.presetApplyTargetModeRaw = presetApplyTargetMode.rawValue
        ext.stageWindowHideStrategyRaw = stageWindowHideStrategy.rawValue
        ext.stageSwitchTransitionCurtainEnabled = stageSwitchTransitionCurtainEnabled
        if let extData = try? JSONEncoder().encode(ext) {
            userDefaults.set(extData, forKey: Keys.extendedPreferencesData)
        }
        let record = makeGeneralPreferencesRecord(launchAtLogin: false)
        if let data = try? JSONEncoder().encode(record) {
            userDefaults.set(data, forKey: Keys.generalPreferencesData)
        }
    }

    private static func stagesBarConfiguration(from record: StagesBarConfigRecord) -> StagesBarConfiguration {
        StagesBarConfiguration(
            edge: StagesBarEdge(rawValue: record.edgeRawValue) ?? .left,
            hotEdgeThickness: CGFloat(record.hotEdgeThickness),
            autoShowDwellDuration: .milliseconds(record.autoShowDwellMs),
            autoHideDelay: .milliseconds(record.autoHideDelayMs),
            panelWidth: CGFloat(record.panelWidth),
            panelHeightRatio: CGFloat(record.panelHeightRatio),
            margin: CGFloat(record.margin),
            isAutoHideEnabled: record.isAutoHideEnabled
        )
    }
}
