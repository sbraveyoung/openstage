import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Foundation

/// Snapshots live configuration across M0–M8 + Features 004–006 stores into `SettingsBackupDocument`
/// and atomically validates + applies imported backups back into live stores.
///
/// Security invariants:
/// - Never reads, exports, or overwrites `SecretStoring` (Keychain BYOAI API keys,
///   Remote Window pairing PIN hash/salt, or HMAC session signing keys).
/// - Never exports or imports ephemeral runtime journals/locks/sockets (`openstage.lock`, `ipc.sock`,
///   `cli.sock`, `window-stash.journal.json*`, `stage-store.journal.json`, `workspace-checkpoint.json`,
///   `daily-rhythm-runtime.json`, `daily-rhythm-journal.json`, `shutdown-notes.md`, `night-brain-dump.md`).
@MainActor
public final class SettingsBackupCoordinator {
    public let backupService: SettingsBackupService
    public let preferencesStore: SettingsPreferencesStore
    public let launchAtLogin: (any LaunchAtLoginControlling)?
    public let monitorNicknameStore: MonitorNicknameStore
    public let displaySpacingConfig: DisplaySpacingConfiguration
    public let shortcutPresetStore: ShortcutPresetStore
    public let hotkeyRouter: HotkeyRouter?
    public let trackpadMonitor: RawTrackpadGestureMonitor?
    public let tabbedPresetStore: TabbedLayoutPresetStore
    public let snapWheelConfigStore: SnapWheelConfigStore
    public let appRoutingRuleStore: AppRoutingRuleStore
    public let windowBehaviorRules: WindowBehaviorRules
    public let stageWindowPolicy: RuleBackedStageWindowPolicy?
    public let userActionLibrary: UserActionLibrary
    public let aiPromptLibrary: AIPromptLibrary
    public let savedSetupLibrary: SavedSetupLibrary
    public let aiStagingManager: AIStagingManager?
    public let dailyRhythmStore: (any DailyRhythmStoring)?
    public let dailyRhythmManager: DailyRhythmManager?
    public let remoteWindowControlStore: (any RemoteWindowControlStoring)?
    public let singleWindowRemoteManager: SingleWindowRemoteManager?
    public let displayControlStore: (any DisplayControlStoring)?
    public let focusIntelligenceStore: (any FocusIntelligenceStoring)?
    public let focusTimeTracker: StageFocusTimeTracker?
    public let ritualPackStore: (any RitualPackStoring)?
    public let ritualPackEngine: RitualPackEngine?
    public let displayControlConfigProvider: (@MainActor () -> DisplayControlConfigurationRecord?)?
    public let onDailyRhythmConfigApplied: (@MainActor (DailyRhythmConfigurationRecord, Bool) throws -> Void)?
    public let onDailyRhythmPostCommit: (@MainActor (DailyRhythmConfigurationRecord) -> Void)?
    public let onDisplayControlConfigApplied: (@MainActor (DisplayControlConfigurationRecord, Bool) throws -> Void)?
    public let onFocusIntelligenceConfigApplied: (@MainActor (FocusIntelligenceConfigurationRecord, Bool) throws -> Void)?
    public let onFocusIntelligencePostCommit: (@MainActor () -> Void)?
    public let onRitualPacksPostCommit: (@MainActor () -> Void)?
    public let callbacks: SettingsCallbacks?

    public init(
        backupService: SettingsBackupService = SettingsBackupService(),
        preferencesStore: SettingsPreferencesStore,
        launchAtLogin: (any LaunchAtLoginControlling)? = nil,
        monitorNicknameStore: MonitorNicknameStore,
        displaySpacingConfig: DisplaySpacingConfiguration,
        shortcutPresetStore: ShortcutPresetStore,
        hotkeyRouter: HotkeyRouter? = nil,
        trackpadMonitor: RawTrackpadGestureMonitor? = nil,
        tabbedPresetStore: TabbedLayoutPresetStore,
        snapWheelConfigStore: SnapWheelConfigStore,
        appRoutingRuleStore: AppRoutingRuleStore,
        windowBehaviorRules: WindowBehaviorRules,
        stageWindowPolicy: RuleBackedStageWindowPolicy? = nil,
        userActionLibrary: UserActionLibrary,
        aiPromptLibrary: AIPromptLibrary,
        savedSetupLibrary: SavedSetupLibrary,
        aiStagingManager: AIStagingManager? = nil,
        dailyRhythmStore: (any DailyRhythmStoring)? = nil,
        dailyRhythmManager: DailyRhythmManager? = nil,
        remoteWindowControlStore: (any RemoteWindowControlStoring)? = nil,
        singleWindowRemoteManager: SingleWindowRemoteManager? = nil,
        displayControlStore: (any DisplayControlStoring)? = nil,
        focusIntelligenceStore: (any FocusIntelligenceStoring)? = nil,
        focusTimeTracker: StageFocusTimeTracker? = nil,
        ritualPackStore: (any RitualPackStoring)? = nil,
        ritualPackEngine: RitualPackEngine? = nil,
        displayControlConfigProvider: (@MainActor () -> DisplayControlConfigurationRecord?)? = nil,
        onDailyRhythmConfigApplied: (@MainActor (DailyRhythmConfigurationRecord, Bool) throws -> Void)? = nil,
        onDailyRhythmPostCommit: (@MainActor (DailyRhythmConfigurationRecord) -> Void)? = nil,
        onDisplayControlConfigApplied: (@MainActor (DisplayControlConfigurationRecord, Bool) throws -> Void)? = nil,
        onFocusIntelligenceConfigApplied: (@MainActor (FocusIntelligenceConfigurationRecord, Bool) throws -> Void)? = nil,
        onFocusIntelligencePostCommit: (@MainActor () -> Void)? = nil,
        onRitualPacksPostCommit: (@MainActor () -> Void)? = nil,
        callbacks: SettingsCallbacks? = nil
    ) {
        self.backupService = backupService
        self.preferencesStore = preferencesStore
        self.launchAtLogin = launchAtLogin
        self.monitorNicknameStore = monitorNicknameStore
        self.displaySpacingConfig = displaySpacingConfig
        self.shortcutPresetStore = shortcutPresetStore
        self.hotkeyRouter = hotkeyRouter
        self.trackpadMonitor = trackpadMonitor
        self.tabbedPresetStore = tabbedPresetStore
        self.snapWheelConfigStore = snapWheelConfigStore
        self.appRoutingRuleStore = appRoutingRuleStore
        self.windowBehaviorRules = windowBehaviorRules
        self.stageWindowPolicy = stageWindowPolicy
        self.userActionLibrary = userActionLibrary
        self.aiPromptLibrary = aiPromptLibrary
        self.savedSetupLibrary = savedSetupLibrary
        self.aiStagingManager = aiStagingManager
        self.dailyRhythmStore = dailyRhythmStore
        self.dailyRhythmManager = dailyRhythmManager
        self.remoteWindowControlStore = remoteWindowControlStore
        self.singleWindowRemoteManager = singleWindowRemoteManager
        self.displayControlStore = displayControlStore
        self.focusIntelligenceStore = focusIntelligenceStore
        self.focusTimeTracker = focusTimeTracker
        self.ritualPackStore = ritualPackStore
        self.ritualPackEngine = ritualPackEngine
        self.displayControlConfigProvider = displayControlConfigProvider
        self.onDailyRhythmConfigApplied = onDailyRhythmConfigApplied
        self.onDailyRhythmPostCommit = onDailyRhythmPostCommit
        self.onDisplayControlConfigApplied = onDisplayControlConfigApplied
        self.onFocusIntelligenceConfigApplied = onFocusIntelligenceConfigApplied
        self.onFocusIntelligencePostCommit = onFocusIntelligencePostCommit
        self.onRitualPacksPostCommit = onRitualPacksPostCommit
        self.callbacks = callbacks
    }

    public func makeBackupDocument(appVersion: String = SettingsBackupCoordinator.currentAppVersion()) -> SettingsBackupDocument {
        let activePreset = hotkeyRouter?.currentPreset ?? shortcutPresetStore.loadActivePreset()
        let customPresets = shortcutPresetStore.loadCustomPresets()
        let prefsRecord = preferencesStore.makeGeneralPreferencesRecord(
            launchAtLogin: launchAtLogin?.isEnabled ?? false
        )

        let defaultSpacing = Self.makeSpacingRecord(from: displaySpacingConfig.defaultRule())
        let spacingOverrides = displaySpacingConfig.allRuleOverrides().mapValues(Self.makeSpacingRecord(from:))

        let tabbedRecord = TabbedPresetStoreRecord(
            presets: tabbedPresetStore.allPresets().map(\.record),
            stagePresetAssignments: tabbedPresetStore.allStageAssignments()
        )
        let snapWheelRecord = snapWheelConfigStore.configuration.toRecord()
        let routingRecord = appRoutingRuleStore.exportRulesRecord()
        let routingExtras = appRoutingRuleStore.allRules().map { rule in
            AppRoutingRuleExtraRecord(
                ruleID: rule.id,
                priority: rule.priority,
                role: rule.role,
                subrole: rule.subrole
            )
        }
        let userActionsRecord = UserActionsRecord(actions: userActionLibrary.allActions())
        let providerSettings = aiPromptLibrary.providerSettings()
        let aiPromptsRecord = AIPromptsRecord(
            activeProvider: providerSettings.provider,
            endpointURLString: providerSettings.endpointURLString,
            modelIdentifier: providerSettings.modelIdentifier,
            prompts: aiPromptLibrary.allPrompts()
        )

        let menuBarConfigRecord = MenuBarDisplayConfigRecord(
            orderedModules: preferencesStore.menuBarConfiguration.orderedModules.map(\.rawValue),
            enabledModules: preferencesStore.menuBarConfiguration.enabledModules.map(\.rawValue).sorted(),
            stageIndexStyleRawValue: preferencesStore.menuBarConfiguration.stageIndexStyle.rawValue
        )

        let dailyRhythmRecord = dailyRhythmManager?.configuration ?? dailyRhythmStore?.loadConfiguration().value
        let remoteControlRecord = singleWindowRemoteManager?.configuration ?? remoteWindowControlStore?.loadConfiguration().value
        let displayControlRecord = displayControlConfigProvider?() ?? displayControlStore?.loadConfiguration().configuration
        let focusIntelligenceRecord = focusTimeTracker?.configuration ?? focusIntelligenceStore?.loadConfiguration().value
        let ritualPacksRecord = ritualPackEngine?.currentLibraryRecord() ?? ritualPackStore?.loadLibrary().value

        return SettingsBackupDocument(
            schemaVersion: SettingsBackupDocument.currentSchemaVersion,
            exportedAt: Date(),
            appVersion: appVersion,
            generalPreferences: prefsRecord,
            monitorNicknames: monitorNicknameStore.allNicknames(),
            displaySpacingDefault: defaultSpacing,
            displaySpacingOverrides: spacingOverrides,
            shortcutPresetID: activePreset.id,
            shortcutBindings: activePreset.bindings.map {
                ShortcutBindingRecord(
                    actionRawValue: $0.action.rawValue,
                    keyCode: $0.combo?.keyCode,
                    modifiersRawValue: $0.combo?.modifiers.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            gestureBindings: activePreset.gestureBindings.map {
                TrackpadGestureBindingRecord(
                    gestureRawValue: $0.gesture.rawValue,
                    actionRawValue: $0.action.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            superkeyPreset: activePreset.superkey.preset.rawValue,
            superkeyCustomModifiersRaw: activePreset.superkey.customModifiers.rawValue,
            superkeyEnabled: activePreset.superkey.isEnabled,
            superkeyTapFallbackActionRawValue: activePreset.superkey.tapFallbackAction?.rawValue,
            customShortcutPresets: customPresets.map(Self.makeShortcutPresetBackupRecord(from:)),
            tabbedPresets: tabbedRecord,
            snapWheelConfig: snapWheelRecord,
            appRoutingRules: routingRecord,
            appRoutingRuleExtras: routingExtras,
            userActions: userActionsRecord,
            aiPrompts: aiPromptsRecord,
            savedSetups: savedSetupLibrary.allSetups(),
            mouseBindings: activePreset.mouseBindings.map {
                MouseButtonBindingRecord(
                    buttonNumber: $0.buttonNumber,
                    modifiersRawValue: $0.modifiers.rawValue,
                    actionRawValue: $0.action.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            shortcutKeyboardFlavorRawValue: activePreset.keyboardFlavor.rawValue,
            menuBarConfig: menuBarConfigRecord,
            aiEndpointRegionRawValue: preferencesStore.aiEndpointRegion.rawValue,
            updateChannelRawValue: preferencesStore.updateChannel.rawValue,
            skippedUpdateIdentifier: preferencesStore.skippedUpdateIdentifier,
            presetApplyTargetModeRawValue: preferencesStore.presetApplyTargetMode.rawValue,
            dailyRhythmConfig: dailyRhythmRecord,
            remoteWindowControlConfig: remoteControlRecord,
            displayControlConfig: displayControlRecord,
            focusIntelligenceConfig: focusIntelligenceRecord,
            ritualPacks: ritualPacksRecord
        )
    }

    @discardableResult
    public func exportBackup(to url: URL, appVersion: String = SettingsBackupCoordinator.currentAppVersion()) throws -> SettingsBackupDocument {
        let document = makeBackupDocument(appVersion: appVersion)
        try backupService.export(document: document, to: url)
        return document
    }

    @discardableResult
    public func importBackup(from url: URL) throws -> SettingsBackupDocument {
        let document = try backupService.importDocument(from: url)
        try applyBackupDocument(document)
        return document
    }

    public func applyBackupDocument(_ document: SettingsBackupDocument) throws {
        let sanitized = try validateForLiveApply(document)
        let rollbackSnapshot = makeBackupDocument(appVersion: sanitized.appVersion)

        do {
            try applyValidatedDocument(sanitized, notifyCallbacks: true)
        } catch {
            try? applyValidatedDocument(rollbackSnapshot, notifyCallbacks: false)
            throw error
        }
    }

    private func validateForLiveApply(_ document: SettingsBackupDocument) throws -> SettingsBackupDocument {
        let sanitized = try backupService.validateAndSanitize(document)

        if let snapWheelRecord = sanitized.snapWheelConfig {
            let language = preferencesStore.languageOverride
            for sector in snapWheelRecord.sectors + snapWheelRecord.outerSectors {
                guard SnapWheelActionTarget(actionIdentifier: sector.actionIdentifier) != nil else {
                    throw SettingsBackupError.invalidDocument(
                        reason: String(
                            format: L10n.string(
                                "error.backup_unknown_snapwheel_action",
                                language: language,
                                fallback: "Unknown SnapDeck action identifier “%@”."
                            ),
                            sector.actionIdentifier
                        )
                    )
                }
                for sub in sector.subItems {
                    guard SnapWheelActionTarget(actionIdentifier: sub.actionIdentifier) != nil else {
                        throw SettingsBackupError.invalidDocument(
                            reason: String(
                                format: L10n.string(
                                    "error.backup_unknown_snapwheel_action",
                                    language: language,
                                    fallback: "Unknown SnapDeck action identifier “%@”."
                                ),
                                sub.actionIdentifier
                            )
                        )
                    }
                }
            }
            let config = SnapWheelConfiguration(record: snapWheelRecord)
            let validationErrors = config.validate()
            if !validationErrors.isEmpty {
                throw SnapWheelStoreError.validationFailed(validationErrors)
            }
        }

        if let routingRecord = sanitized.appRoutingRules {
            for ruleRecord in routingRecord.routingRules {
                let trimmedBundle = ruleRecord.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedBundle.isEmpty else {
                    throw AppRoutingRuleError.emptyBundleIdentifier
                }
                let trimmedStageName = ruleRecord.targetStageName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedDisplayKey = ruleRecord.preferredDisplayKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ruleRecord.targetStageID != nil
                    || (trimmedStageName?.isEmpty == false)
                    || ruleRecord.preferredMode != nil
                    || (trimmedDisplayKey?.isEmpty == false) else {
                    throw AppRoutingRuleError.missingRoutingDestination
                }
                if let pattern = ruleRecord.titleRegex?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pattern.isEmpty {
                    do {
                        _ = try NSRegularExpression(pattern: pattern, options: [])
                    } catch {
                        throw AppRoutingRuleError.invalidTitleRegex(
                            pattern: pattern,
                            reason: error.localizedDescription
                        )
                    }
                }
            }
            for bRule in routingRecord.windowBehaviorRules {
                let trimmedBundle = bRule.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedBundle.isEmpty else {
                    throw AppRoutingRuleError.emptyBundleIdentifier
                }
                if bRule.titleMatchKind == .regex {
                    let pattern = bRule.titlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !pattern.isEmpty else {
                        throw AppRoutingRuleError.invalidTitleRegex(pattern: "", reason: "Pattern cannot be empty")
                    }
                    do {
                        _ = try NSRegularExpression(pattern: pattern, options: [])
                    } catch {
                        throw AppRoutingRuleError.invalidTitleRegex(
                            pattern: pattern,
                            reason: error.localizedDescription
                        )
                    }
                }
            }
        }

        if let actionsRecord = sanitized.userActions {
            for action in actionsRecord.actions {
                _ = try UserActionLibrary.validateAndSanitize(action)
            }
        }

        if let dailyRhythm = sanitized.dailyRhythmConfig {
            let validationErrors = DailyRhythmScheduler().validateConfiguration(
                dailyRhythm,
                protectedIdentifiers: RemoteEntrypointSafetyDenylist.protectedIdentifiers()
            )
            if !validationErrors.isEmpty {
                throw SettingsBackupError.invalidDocument(
                    reason: "dailyRhythmConfig validation failed (\(validationErrors.count) error(s))."
                )
            }
        }

        return sanitized
    }

    private func applyValidatedDocument(_ document: SettingsBackupDocument, notifyCallbacks: Bool) throws {
        let priorDisplayOverrides = windowBehaviorRules.allDisplayModeOverrides().merging(
            preferencesStore.displayModeOverrides,
            uniquingKeysWith: { _, prefs in prefs }
        )

        // 1. General & module preferences
        preferencesStore.apply(document.generalPreferences)
        if let menuBarRecord = document.menuBarConfig {
            let ordered = menuBarRecord.orderedModules.compactMap(MenuBarModuleKind.init(rawValue:))
            let enabled = Set(menuBarRecord.enabledModules.compactMap(MenuBarModuleKind.init(rawValue:)))
            let style = MenuBarStageIndexStyle(rawValue: menuBarRecord.stageIndexStyleRawValue) ?? .currentOfTotal
            preferencesStore.menuBarConfiguration = MenuBarDisplayConfiguration(
                orderedModules: ordered,
                enabledModules: enabled,
                stageIndexStyle: style
            )
        }
        if let rawRegion = document.aiEndpointRegionRawValue,
           let region = AIEndpointRegionPreset(rawValue: rawRegion) {
            preferencesStore.aiEndpointRegion = region
        }
        if let rawChannel = document.updateChannelRawValue,
           let channel = UpdateChannel(rawValue: rawChannel) {
            preferencesStore.updateChannel = channel
        } else {
            preferencesStore.updateChannel = .stableOnly
        }
        preferencesStore.skippedUpdateIdentifier = document.skippedUpdateIdentifier
        if let rawTargetMode = document.presetApplyTargetModeRawValue,
           let targetMode = PresetApplyTargetMode(rawValue: rawTargetMode) {
            preferencesStore.presetApplyTargetMode = targetMode
        } else {
            preferencesStore.presetApplyTargetMode = .tabbedLayout
        }
        try? launchAtLogin?.setEnabled(document.generalPreferences.launchAtLogin)

        // 2. Display nicknames & spacing
        let existingNicknames = monitorNicknameStore.allNicknames()
        for key in existingNicknames.keys where document.monitorNicknames[key] == nil {
            try monitorNicknameStore.setNickname(nil, forStableKey: key)
        }
        for (key, nickname) in document.monitorNicknames {
            try monitorNicknameStore.setNickname(nickname, forStableKey: key)
        }

        try displaySpacingConfig.setDefaultRule(Self.makeSpacingRule(from: document.displaySpacingDefault))
        let existingSpacingKeys = Array(displaySpacingConfig.allRuleOverrides().keys)
        for key in existingSpacingKeys where document.displaySpacingOverrides[key] == nil {
            try displaySpacingConfig.setRule(nil, forStableKey: key)
        }
        for (key, overrideRecord) in document.displaySpacingOverrides {
            try displaySpacingConfig.setRule(Self.makeSpacingRule(from: overrideRecord), forStableKey: key)
        }

        // 3. Per-display mode overrides & shared bundle IDs
        windowBehaviorRules.setDefaultMode(document.generalPreferences.defaultWindowMode)
        for key in windowBehaviorRules.allDisplayModeOverrides().keys
        where document.generalPreferences.displayModeOverrides[key] == nil {
            windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: key)
        }
        for (key, mode) in document.generalPreferences.displayModeOverrides {
            windowBehaviorRules.setDisplayModeOverride(mode, forDisplayStableKey: key)
        }
        stageWindowPolicy?.setSharedBundleIDs(document.generalPreferences.sharedStageBundleIDs)

        // 4. Shortcut presets & live router
        let restoredPreset = Self.makeShortcutPreset(from: document)
        try shortcutPresetStore.saveActivePreset(restoredPreset)
        let incomingCustomIDs = Set(document.customShortcutPresets.map(\.id))
        for existingCustom in shortcutPresetStore.loadCustomPresets() where !incomingCustomIDs.contains(existingCustom.id) {
            try shortcutPresetStore.deleteCustomPreset(id: existingCustom.id)
        }
        for custom in document.customShortcutPresets {
            try shortcutPresetStore.saveCustomPreset(Self.makeShortcutPreset(from: custom))
        }
        hotkeyRouter?.applyPreset(restoredPreset)
        if !notifyCallbacks || callbacks?.onSwitcherPreferencesChanged == nil {
            hotkeyRouter?.setSwitcherInterceptionEnabled(
                document.generalPreferences.switcherConfig.interceptSystemSwitcherHotKeys
            )
        }
        trackpadMonitor?.applyBindings(restoredPreset.gestureBindings)
        if !notifyCallbacks || callbacks?.onTrackpadGesturesEnabledChanged == nil {
            if !document.generalPreferences.trackpadGesturesEnabled {
                trackpadMonitor?.stop()
            }
        }

        // 5. Bento/Tabbed presets
        if let tabbedRecord = document.tabbedPresets {
            let existingIDs = Set(tabbedPresetStore.allPresets().filter { !$0.isBuiltIn }.map(\.id))
            let incomingIDs = Set(tabbedRecord.presets.map(\.id))
            for staleID in existingIDs.subtracting(incomingIDs) {
                try tabbedPresetStore.deletePreset(id: staleID, persist: false)
            }
            for presetRecord in tabbedRecord.presets {
                try tabbedPresetStore.upsertPreset(BentoPreset(record: presetRecord), persist: false)
            }
            for stageID in tabbedPresetStore.allStageAssignments().keys {
                try tabbedPresetStore.clearAssignment(for: stageID, persist: false)
            }
            for (stageID, presetID) in tabbedRecord.stagePresetAssignments where tabbedPresetStore.preset(id: presetID) != nil {
                try tabbedPresetStore.assignPreset(presetID, to: stageID, persist: false)
            }
            try tabbedPresetStore.save()
        }

        // 6. SnapWheel configuration
        if let snapWheelRecord = document.snapWheelConfig {
            let config = SnapWheelConfiguration(record: snapWheelRecord)
            try snapWheelConfigStore.update(config, persist: true)
        }

        // 7. App routing rules & exclusion lists (preserving priority, role, subrole via appRoutingRuleExtras)
        if let routingRecord = document.appRoutingRules {
            let extrasByID = Dictionary(
                (document.appRoutingRuleExtras ?? []).map { ($0.ruleID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let existingRuleIDs = appRoutingRuleStore.allRules().map(\.id)
            for id in existingRuleIDs {
                _ = try appRoutingRuleStore.deleteRule(id: id, persist: false)
            }
            try appRoutingRuleStore.updateBundleLists(
                popupBundleIDs: routingRecord.popupBundleIDs,
                stageExcludedBundleIDs: routingRecord.stageExcludedBundleIDs,
                tileIgnoredBundleIDs: routingRecord.tileIgnoredBundleIDs,
                floatingBundleIDs: routingRecord.floatingBundleIDs,
                centeredBundleIDs: routingRecord.centeredBundleIDs,
                persist: false
            )
            for ruleRecord in routingRecord.routingRules {
                let extra = extrasByID[ruleRecord.id]
                let rule = AppRoutingRule(
                    id: ruleRecord.id,
                    bundleIdentifier: ruleRecord.bundleIdentifier,
                    titleRegex: ruleRecord.titleRegex,
                    role: extra?.role,
                    subrole: extra?.subrole,
                    priority: extra?.priority ?? 0,
                    targetStageID: ruleRecord.targetStageID,
                    targetStageName: ruleRecord.targetStageName,
                    preferredMode: ruleRecord.preferredMode,
                    preferredDisplayKey: ruleRecord.preferredDisplayKey,
                    isEnabled: ruleRecord.isEnabled
                )
                try appRoutingRuleStore.upsertRule(rule, persist: false)
            }
            try appRoutingRuleStore.replaceAllWindowBehaviorRules(routingRecord.windowBehaviorRules, persist: false)
            try appRoutingRuleStore.save()
            appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
        }

        // 8. User actions
        if let actionsRecord = document.userActions {
            let existingIDs = userActionLibrary.allActions().map(\.id)
            for id in existingIDs {
                _ = try userActionLibrary.deleteAction(id: id, persist: false)
            }
            for action in actionsRecord.actions {
                try userActionLibrary.upsertAction(action, persist: false)
            }
            try userActionLibrary.save()
        }

        // 9. AI prompts & non-secret provider metadata (never touches Keychain API keys)
        if let aiRecord = document.aiPrompts {
            try aiPromptLibrary.updateProviderSettings(
                provider: aiRecord.activeProvider,
                endpointURLString: aiRecord.endpointURLString,
                modelIdentifier: aiRecord.modelIdentifier,
                persist: false
            )
            let customExisting = aiPromptLibrary.allPrompts().filter { !$0.isBuiltIn }.map(\.id)
            for id in customExisting {
                try aiPromptLibrary.deletePrompt(id: id, persist: false)
            }
            for prompt in aiRecord.prompts {
                try aiPromptLibrary.upsertPrompt(prompt, persist: false)
            }
            try aiPromptLibrary.save()
        }
        aiStagingManager?.privacyOptions = preferencesStore.aiPrivacyOptions

        // 10. Saved setups (prune stale setups not in backup, then upsert incoming)
        let incomingSetupIDs = Set(document.savedSetups.map(\.id))
        for existingSetup in savedSetupLibrary.allSetups() where !incomingSetupIDs.contains(existingSetup.id) {
            try savedSetupLibrary.delete(id: existingSetup.id)
        }
        for setup in document.savedSetups {
            try savedSetupLibrary.save(setup)
        }

        // 11. Daily Rhythm configuration (persistence/state write only; live side effects deferred until post-commit)
        let priorDailyRhythmConfig = dailyRhythmManager?.configuration ?? .default
        var didApplyDailyRhythm = false
        if let dailyRhythmConfig = document.dailyRhythmConfig {
            if let onDailyRhythmConfigApplied {
                try onDailyRhythmConfigApplied(dailyRhythmConfig, notifyCallbacks)
            } else if let dailyRhythmManager {
                let errors = try dailyRhythmManager.applyConfiguration(dailyRhythmConfig)
                if !errors.isEmpty {
                    throw SettingsBackupError.invalidDocument(
                        reason: "dailyRhythmConfig validation failed during live apply."
                    )
                }
            } else if let dailyRhythmStore {
                try dailyRhythmStore.saveConfiguration(dailyRhythmConfig)
            }
            didApplyDailyRhythm = true
        }

        // 12. Single-Window Remote Control non-secret configuration (strictly preserves Keychain secrets;
        // live server start/stop and `status` reconciliation are deferred until all 14 domains commit!)
        let priorRemoteConfig = singleWindowRemoteManager?.configuration ?? .default
        var didApplyRemoteConfig = false
        if let remoteConfig = document.remoteWindowControlConfig {
            let clamped = RemoteWindowControlConfigRecord(
                schemaVersion: remoteConfig.schemaVersion,
                enabled: remoteConfig.enabled,
                preferredPort: remoteConfig.preferredPort,
                registerWithDevgate: remoteConfig.registerWithDevgate,
                serviceName: remoteConfig.serviceName,
                idleTimeoutMinutes: remoteConfig.idleTimeoutMinutes,
                qualityPreset: remoteConfig.qualityPreset,
                allowInputControl: remoteConfig.allowInputControl,
                excludedBundleIDs: remoteConfig.excludedBundleIDs
            )
            if let singleWindowRemoteManager {
                try singleWindowRemoteManager.applyConfigurationSynchronously(
                    clamped,
                    reconcileServer: false
                )
            } else if let remoteWindowControlStore {
                try remoteWindowControlStore.saveConfiguration(clamped)
            }
            didApplyRemoteConfig = true
        }

        // 13. External Display Control configuration
        if let displayConfig = document.displayControlConfig {
            if let onDisplayControlConfigApplied {
                try onDisplayControlConfigApplied(displayConfig, notifyCallbacks)
            } else if let displayControlStore {
                try displayControlStore.saveConfiguration(displayConfig)
            }
        }

        // 14. Focus Intelligence configuration
        var didApplyFocusConfig = false
        if let focusConfig = document.focusIntelligenceConfig {
            if let onFocusIntelligenceConfigApplied {
                try onFocusIntelligenceConfigApplied(focusConfig, notifyCallbacks)
            } else if let focusTimeTracker {
                try focusTimeTracker.applyConfiguration(focusConfig)
            } else if let focusIntelligenceStore {
                try focusIntelligenceStore.saveConfiguration(focusConfig)
            }
            didApplyFocusConfig = true
        }

        // 15. Ritual Packs & Open Control Plane policy (persist store first so I/O failures trigger rollback)
        var didApplyRitualPacks = false
        if let packsLibrary = document.ritualPacks {
            if let ritualPackStore {
                try ritualPackStore.saveLibrary(packsLibrary)
                ritualPackEngine?.applyLibrary(packsLibrary, persist: false, notifyPresentation: false)
            } else if let ritualPackEngine {
                ritualPackEngine.applyLibrary(packsLibrary, persist: true, notifyPresentation: false)
            }
            didApplyRitualPacks = true
        }

        guard notifyCallbacks else { return }

        // Post-commit live reconciliation for Features 004-007 (only fires after ALL 15 stores succeeded!)
        if didApplyDailyRhythm {
            if let onDailyRhythmPostCommit {
                onDailyRhythmPostCommit(priorDailyRhythmConfig)
            } else if let dailyRhythmManager {
                Task { @MainActor [weak dailyRhythmManager] in
                    await dailyRhythmManager?.reconcileLiveSubsystemsAfterBackupCommit(
                        previousConfig: priorDailyRhythmConfig
                    )
                }
            }
        }
        if didApplyRemoteConfig {
            singleWindowRemoteManager?.reconcileLiveServerAfterConfigurationChange(
                previousConfig: priorRemoteConfig
            )
        }
        if didApplyFocusConfig {
            onFocusIntelligencePostCommit?()
        }
        if didApplyRitualPacks {
            onRitualPacksPostCommit?()
        }

        // Notify live UI / engine listeners
        callbacks?.onMenuBarVisibilityChanged?(preferencesStore.showMenuBarIcon)
        callbacks?.onMenuBarConfigurationChanged?(preferencesStore.menuBarConfiguration)
        callbacks?.onAIEndpointRegionChanged?(preferencesStore.aiEndpointRegion)
        callbacks?.onAutoCheckUpdatesChanged?(preferencesStore.autoCheckUpdates)
        callbacks?.onUpdateChannelChanged?(preferencesStore.updateChannel)
        callbacks?.onUpdatePreferencesImported?()
        callbacks?.onStagesBarConfigurationChanged?(preferencesStore.stagesBarConfiguration)
        callbacks?.onStagesBarFlashOnSwitchChanged?(preferencesStore.stagesBarFlashOnSwitch)
        callbacks?.onSwitcherPreferencesChanged?()
        callbacks?.onTilingPreferencesChanged?()
        let newDisplayOverrides = preferencesStore.displayModeOverrides
        for key in Set(priorDisplayOverrides.keys).union(newDisplayOverrides.keys).sorted()
        where priorDisplayOverrides[key] != newDisplayOverrides[key] {
            callbacks?.onDisplayModeOverrideChanged?(key, newDisplayOverrides[key])
        }
        callbacks?.onMagicKeyConfigurationChanged?(preferencesStore.magicKeyConfiguration)
        callbacks?.onTrackpadGesturesEnabledChanged?(preferencesStore.trackpadGesturesEnabled)
        callbacks?.onWorkspaceRestoreConfigurationChanged?(preferencesStore.currentWorkspaceRestoreConfiguration)
        callbacks?.onBentoPresetHotkeysChanged?()
        callbacks?.onSavedWorkspaceHotkeysChanged?()
        callbacks?.onDisplaySpacingChanged?(nil)
    }

    public func resetAllSettingsToDefaults() throws {
        let priorDisplayOverrides = windowBehaviorRules.allDisplayModeOverrides().merging(
            preferencesStore.displayModeOverrides,
            uniquingKeysWith: { _, prefs in prefs }
        )
        preferencesStore.resetToDefaults()
        aiStagingManager?.privacyOptions = preferencesStore.aiPrivacyOptions
        windowBehaviorRules.setDefaultMode(preferencesStore.defaultWindowMode)
        for key in windowBehaviorRules.allDisplayModeOverrides().keys {
            windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: key)
        }
        let defaultPreset = try shortcutPresetStore.resetToBuiltIn(.openStageDefault)
        hotkeyRouter?.applyPreset(defaultPreset)
        hotkeyRouter?.setSwitcherInterceptionEnabled(preferencesStore.switcherInterceptionEnabled)
        trackpadMonitor?.applyBindings(defaultPreset.gestureBindings)
        try snapWheelConfigStore.resetToDefaults(persist: true)
        stageWindowPolicy?.setSharedBundleIDs([])
        for rule in appRoutingRuleStore.allRules() {
            _ = try? appRoutingRuleStore.deleteRule(id: rule.id, persist: false)
        }
        try? appRoutingRuleStore.updateBundleLists(
            popupBundleIDs: [],
            stageExcludedBundleIDs: [],
            tileIgnoredBundleIDs: [],
            floatingBundleIDs: [],
            centeredBundleIDs: [],
            persist: false
        )
        try? appRoutingRuleStore.replaceAllWindowBehaviorRules([], persist: true)
        windowBehaviorRules.clearAllRuntimeWindowOverrides()
        appRoutingRuleStore.syncBehaviorRules(windowBehaviorRules)
        for stageID in tabbedPresetStore.allStageAssignments().keys {
            try? tabbedPresetStore.clearAssignment(for: stageID, persist: false)
        }
        for preset in tabbedPresetStore.allPresets() where preset.preferredMode != nil {
            try? tabbedPresetStore.setPreferredMode(nil, forPresetID: preset.id, persist: false)
        }
        try? tabbedPresetStore.save()
        try displaySpacingConfig.setDefaultRule(.zero)
        for key in displaySpacingConfig.allRuleOverrides().keys {
            try displaySpacingConfig.setRule(nil, forStableKey: key)
        }
        for key in monitorNicknameStore.allNicknames().keys {
            try monitorNicknameStore.setNickname(nil, forStableKey: key)
        }
        // Reset Features 004-006 configurations to defaults (without disturbing Keychain secrets)
        let priorDailyRhythmConfig = dailyRhythmManager?.configuration ?? .default
        let priorRemoteConfig = singleWindowRemoteManager?.configuration ?? .default
        if let onDailyRhythmConfigApplied {
            try onDailyRhythmConfigApplied(.default, true)
        } else if let dailyRhythmManager {
            _ = try dailyRhythmManager.applyConfiguration(.default)
        } else if let dailyRhythmStore {
            try dailyRhythmStore.saveConfiguration(.default)
        }
        if let singleWindowRemoteManager {
            try singleWindowRemoteManager.applyConfigurationSynchronously(.default, reconcileServer: false)
        } else if let remoteWindowControlStore {
            try remoteWindowControlStore.saveConfiguration(.default)
        }
        if let onDisplayControlConfigApplied {
            try onDisplayControlConfigApplied(.default, true)
        } else if let displayControlStore {
            try displayControlStore.saveConfiguration(.default)
        }
        if let onFocusIntelligenceConfigApplied {
            try onFocusIntelligenceConfigApplied(.default, true)
        } else if let focusTimeTracker {
            try focusTimeTracker.applyConfiguration(.default)
        } else if let focusIntelligenceStore {
            try focusIntelligenceStore.saveConfiguration(.default)
        }
        if let ritualPackStore {
            try ritualPackStore.saveLibrary(.default)
            ritualPackEngine?.applyLibrary(.default, persist: false, notifyPresentation: false)
        } else if let ritualPackEngine {
            ritualPackEngine.applyLibrary(.default, persist: true, notifyPresentation: false)
        }

        // Post-commit live reconciliation for Features 004-006 after reset writes succeed
        if let onDailyRhythmPostCommit {
            onDailyRhythmPostCommit(priorDailyRhythmConfig)
        } else if let dailyRhythmManager {
            Task { @MainActor [weak dailyRhythmManager] in
                await dailyRhythmManager?.reconcileLiveSubsystemsAfterBackupCommit(
                    previousConfig: priorDailyRhythmConfig
                )
            }
        }
        singleWindowRemoteManager?.reconcileLiveServerAfterConfigurationChange(
            previousConfig: priorRemoteConfig
        )
        onFocusIntelligencePostCommit?()
        onRitualPacksPostCommit?()
        callbacks?.onMenuBarVisibilityChanged?(preferencesStore.showMenuBarIcon)
        callbacks?.onMenuBarConfigurationChanged?(preferencesStore.menuBarConfiguration)
        callbacks?.onAIEndpointRegionChanged?(preferencesStore.aiEndpointRegion)
        callbacks?.onAutoCheckUpdatesChanged?(preferencesStore.autoCheckUpdates)
        callbacks?.onUpdateChannelChanged?(preferencesStore.updateChannel)
        callbacks?.onUpdatePreferencesImported?()
        callbacks?.onStagesBarConfigurationChanged?(preferencesStore.stagesBarConfiguration)
        callbacks?.onStagesBarFlashOnSwitchChanged?(preferencesStore.stagesBarFlashOnSwitch)
        callbacks?.onSwitcherPreferencesChanged?()
        callbacks?.onTilingPreferencesChanged?()
        let newDisplayOverrides = preferencesStore.displayModeOverrides
        for key in Set(priorDisplayOverrides.keys).union(newDisplayOverrides.keys).sorted()
        where priorDisplayOverrides[key] != newDisplayOverrides[key] {
            callbacks?.onDisplayModeOverrideChanged?(key, newDisplayOverrides[key])
        }
        callbacks?.onMagicKeyConfigurationChanged?(preferencesStore.magicKeyConfiguration)
        callbacks?.onTrackpadGesturesEnabledChanged?(preferencesStore.trackpadGesturesEnabled)
        callbacks?.onWorkspaceRestoreConfigurationChanged?(preferencesStore.currentWorkspaceRestoreConfiguration)
        callbacks?.onBentoPresetHotkeysChanged?()
        callbacks?.onSavedWorkspaceHotkeysChanged?()
        callbacks?.onDisplaySpacingChanged?(nil)
    }

    public static func currentAppVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.1"
    }

    // MARK: - Mapping Helpers

    private static func makeSpacingRecord(from rule: DisplaySpacingRule) -> DisplaySpacingRuleRecord {
        DisplaySpacingRuleRecord(
            outerInsets: DisplayEdgeInsetsRecord(
                top: Double(rule.outerInsets.top),
                left: Double(rule.outerInsets.left),
                bottom: Double(rule.outerInsets.bottom),
                right: Double(rule.outerInsets.right)
            ),
            innerGap: Double(rule.innerGap)
        )
    }

    private static func makeSpacingRule(from record: DisplaySpacingRuleRecord) -> DisplaySpacingRule {
        DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets(
                top: CGFloat(record.outerInsets.top),
                left: CGFloat(record.outerInsets.left),
                bottom: CGFloat(record.outerInsets.bottom),
                right: CGFloat(record.outerInsets.right)
            ),
            innerGap: CGFloat(record.innerGap)
        )
    }

    private static func makeShortcutPresetBackupRecord(from preset: ShortcutPreset) -> ShortcutPresetBackupRecord {
        ShortcutPresetBackupRecord(
            schemaVersion: preset.schemaVersion,
            id: preset.id,
            name: preset.name,
            superkeyEnabled: preset.superkey.isEnabled,
            superkeyPreset: preset.superkey.preset.rawValue,
            superkeyCustomModifiersRaw: preset.superkey.customModifiers.rawValue,
            superkeyTapFallbackActionRawValue: preset.superkey.tapFallbackAction?.rawValue,
            bindings: preset.bindings.map {
                ShortcutBindingRecord(
                    actionRawValue: $0.action.rawValue,
                    keyCode: $0.combo?.keyCode,
                    modifiersRawValue: $0.combo?.modifiers.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            gestureBindings: preset.gestureBindings.map {
                TrackpadGestureBindingRecord(
                    gestureRawValue: $0.gesture.rawValue,
                    actionRawValue: $0.action.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            mouseBindings: preset.mouseBindings.map {
                MouseButtonBindingRecord(
                    buttonNumber: $0.buttonNumber,
                    modifiersRawValue: $0.modifiers.rawValue,
                    actionRawValue: $0.action.rawValue,
                    isEnabled: $0.isEnabled
                )
            },
            keyboardFlavorRawValue: preset.keyboardFlavor.rawValue
        )
    }

    private static func makeShortcutPreset(from document: SettingsBackupDocument) -> ShortcutPreset {
        let superkeyPreset = ShortcutSuperkeyPreset(rawValue: document.superkeyPreset) ?? .controlOption
        let tapFallback = document.superkeyTapFallbackActionRawValue.flatMap(ShortcutAction.init(rawValue:))
        let superkey = ShortcutSuperkeyConfig(
            isEnabled: document.superkeyEnabled,
            preset: superkeyPreset,
            customModifiers: ShortcutModifiers(rawValue: document.superkeyCustomModifiersRaw),
            tapFallbackAction: tapFallback
        )
        let flavor = document.shortcutKeyboardFlavorRawValue.flatMap(ShortcutKeyboardFlavor.init(rawValue:)) ?? .standard
        let baseKind = BuiltInShortcutPresetKind(rawValue: document.shortcutPresetID) ?? .openStageDefault
        let fallbackPreset = ShortcutPreset.builtIn(baseKind, superkey: superkey, keyboardFlavor: flavor)

        let bindings = decodeBindings(document.shortcutBindings, fallback: fallbackPreset.bindings)
        let gestures = decodeGestureBindings(document.gestureBindings, fallback: fallbackPreset.gestureBindings)
        let mouseBindings = decodeMouseBindings(document.mouseBindings ?? [])

        return ShortcutPreset(
            id: document.shortcutPresetID,
            name: fallbackPreset.name,
            superkey: superkey,
            bindings: bindings,
            gestureBindings: gestures,
            mouseBindings: mouseBindings,
            keyboardFlavor: flavor
        )
    }

    private static func makeShortcutPreset(from record: ShortcutPresetBackupRecord) -> ShortcutPreset {
        let superkeyPreset = ShortcutSuperkeyPreset(rawValue: record.superkeyPreset) ?? .controlOption
        let tapFallback = record.superkeyTapFallbackActionRawValue.flatMap(ShortcutAction.init(rawValue:))
        let superkey = ShortcutSuperkeyConfig(
            isEnabled: record.superkeyEnabled,
            preset: superkeyPreset,
            customModifiers: ShortcutModifiers(rawValue: record.superkeyCustomModifiersRaw),
            tapFallbackAction: tapFallback
        )
        let flavor = record.keyboardFlavorRawValue.flatMap(ShortcutKeyboardFlavor.init(rawValue:)) ?? .standard
        let bindings = decodeBindings(record.bindings, fallback: [])
        let gestures = decodeGestureBindings(record.gestureBindings, fallback: ShortcutPreset.defaultGestureBindings())
        let mouseBindings = decodeMouseBindings(record.mouseBindings ?? [])
        return ShortcutPreset(
            schemaVersion: record.schemaVersion,
            id: record.id,
            name: record.name,
            superkey: superkey,
            bindings: bindings,
            gestureBindings: gestures,
            mouseBindings: mouseBindings,
            keyboardFlavor: flavor
        )
    }

    private static func decodeMouseBindings(_ records: [MouseButtonBindingRecord]) -> [MouseButtonBinding] {
        records.compactMap { record in
            guard let action = ShortcutAction(rawValue: record.actionRawValue) else { return nil }
            return MouseButtonBinding(
                buttonNumber: record.buttonNumber,
                modifiers: ShortcutModifiers(rawValue: record.modifiersRawValue),
                action: action,
                isEnabled: record.isEnabled
            )
        }
    }

    private static func decodeBindings(
        _ records: [ShortcutBindingRecord],
        fallback: [ShortcutBinding]
    ) -> [ShortcutBinding] {
        guard !records.isEmpty else { return fallback }
        var decoded: [ShortcutBinding] = []
        for record in records {
            guard let action = ShortcutAction(rawValue: record.actionRawValue) else { continue }
            let combo: ShortcutKeyCombo?
            if let keyCode = record.keyCode, let modsRaw = record.modifiersRawValue {
                combo = ShortcutKeyCombo(keyCode: keyCode, modifiers: ShortcutModifiers(rawValue: modsRaw))
            } else {
                combo = nil
            }
            decoded.append(ShortcutBinding(action: action, combo: combo, isEnabled: record.isEnabled))
        }
        return decoded.isEmpty ? fallback : decoded
    }

    private static func decodeGestureBindings(
        _ records: [TrackpadGestureBindingRecord],
        fallback: [TrackpadGestureBinding]
    ) -> [TrackpadGestureBinding] {
        guard !records.isEmpty else { return fallback }
        var decoded: [TrackpadGestureBinding] = []
        for record in records {
            guard let gesture = TrackpadGesture(rawValue: record.gestureRawValue),
                  let action = ShortcutAction(rawValue: record.actionRawValue) else {
                continue
            }
            decoded.append(TrackpadGestureBinding(gesture: gesture, action: action, isEnabled: record.isEnabled))
        }
        return decoded.isEmpty ? fallback : decoded
    }
}
