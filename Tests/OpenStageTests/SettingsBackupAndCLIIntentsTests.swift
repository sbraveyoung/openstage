@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppIntents
import Darwin
import Foundation
import os
import Testing

private struct MockBackupFailureError: Error {}

/// Helper creating an isolated headless `AppContainer` with optional CLI socket server enabled.
@MainActor
private final class AgentFTestHarness {
    let base: M8AppTestHarness
    let container: AppContainer
    let cliSocketURL: URL
    private let ownsSeparateContainer: Bool

    init(enableCLISocketServer: Bool = false) {
        self.base = M8AppTestHarness()
        let shortID = String(UUID().uuidString.prefix(8))
        let socketURL = URL(fileURLWithPath: "/tmp/os-cli-test-\(shortID).sock", isDirectory: false)
        self.cliSocketURL = socketURL

        if enableCLISocketServer {
            var runtimeConfig = AppRuntimeConfiguration.headless
            runtimeConfig.enableCLISocketServer = true
            self.container = AppContainer(
                paths: base.paths,
                durableFile: DurableFile(),
                secretStore: base.secretStore,
                permissionsManager: base.permissionsManager,
                launchAtLoginManager: base.launchAtLoginManager,
                singleInstanceCoordinator: base.singleInstanceCoordinator,
                symbolLoader: base.container.symbolLoader,
                urlRouter: URLSchemeRouter(),
                userDefaults: base.userDefaults,
                runtimeConfiguration: runtimeConfig,
                axClient: base.axClient,
                skyLightBridge: base.skyLightBridge,
                displayScreenReader: base.displayScreenReader,
                displaySerialReader: base.displaySerialReader,
                windowThumbnailProvider: base.thumbnailProvider,
                browserScripting: base.browserScripting,
                aiTransport: base.aiTransport,
                symbolicHotKeyGuard: base.symbolicHotKeyGuard,
                carbonHotKeyManager: base.carbonHotKeyManager,
                eventTapManager: base.eventTapManager,
                multitouchFrameProvider: base.multitouchFrameProvider,
                multitouchWatcher: base.multitouchWatcher,
                runningAppProvider: base.runningAppProvider,
                notificationBadgeProvider: base.notificationBadgeProvider,
                cliSocketURL: socketURL
            )
            self.ownsSeparateContainer = true
        } else {
            self.container = base.container
            self.ownsSeparateContainer = false
        }
    }

    func cleanup() {
        if ownsSeparateContainer {
            container.shutdown()
        }
        _ = Darwin.unlink(cliSocketURL.path)
        base.cleanup()
    }
}

@Suite("Agent F — SettingsBackup 2.0, Local CLI Unix IPC & AppIntents", .serialized)
@MainActor
struct SettingsBackupAndCLIIntentsTests {

    // MARK: - F1: SettingsBackup 2.0

    @Test("F1.1: Legacy V1 SettingsBackup JSON decodes cleanly with nil 004-006 fields and preserves existing live stores")
    func legacyV1BackupDecodesAndPreservesLiveStores() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        // Pre-populate live 004-006 configs before importing a legacy V1 backup
        var existingRhythm = DailyRhythmConfigurationRecord.default
        existingRhythm.masterEnabled = true
        existingRhythm.dryRunModeEnabled = false
        _ = try harness.container.dailyRhythmManager.applyConfiguration(existingRhythm)

        try harness.container.singleWindowRemoteManager.applyConfigurationSynchronously(
            RemoteWindowControlConfigRecord(enabled: false, preferredPort: 18555, serviceName: "keepremote"),
            reconcileServer: false
        )
        harness.container.displayControlCoordinator.setNativeKeyTakeoverEnabled(true)
        harness.container.focusIntelligenceCoordinator.focusTracker.setVisualSpotlight(enabled: true, opacity: 0.31)

        // Write raw V1 JSON without any of the 4 new optional fields
        let v1JSON = """
        {
          "schemaVersion": 1,
          "exportedAt": "2025-05-01T12:00:00Z",
          "appVersion": "0.0.1",
          "generalPreferences": {
            "defaultWindowMode": "bentoBox",
            "launchAtLogin": false,
            "showMenuBarIcon": true,
            "autoCheckUpdates": true,
            "trackpadGesturesEnabled": true,
            "stagesBarConfig": {
              "edgeRawValue": "left",
              "hotEdgeThickness": 6,
              "autoShowDwellMs": 180,
              "autoHideDelayMs": 450,
              "panelWidth": 228,
              "panelHeightRatio": 0.78,
              "margin": 12,
              "isAutoHideEnabled": true
            },
            "switcherConfig": {
              "layoutModeRawValue": "grid",
              "groupingModeRawValue": "byStage",
              "sortOrderRawValue": "mru",
              "gridColumns": 4,
              "scopeRawValue": "allWindows",
              "enableLiveThumbnails": true,
              "interceptSystemSwitcherHotKeys": false,
              "includeMinimizedWindows": true,
              "currentDisplayOnly": false,
              "visibleSpacesOnly": false,
              "backgroundTint": 0.45,
              "keepOpenAfterRelease": false
            },
            "tilingConfig": {
              "resizeDelta": 0.05,
              "minLeafSize": 120,
              "dividerThickness": 10,
              "autoBSPEnabled": false,
              "preferFocusedLeaf": false,
              "dragToSnapEnabled": true,
              "dragToTileEnabled": true,
              "snapGap": 0,
              "bentoTabBarHeight": 28,
              "bentoReserveTabBarSpace": true,
              "ghostFramePreviewEnabled": true,
              "bentoSplitDropZoneFraction": 0.22,
              "bentoSwapDropZoneEnabled": true,
              "bentoKeepEmptyPaneOnLastClose": true,
              "bentoShowEmptyPaneCloseButton": true,
              "bentoAppearanceStyleRaw": "compact",
              "bentoPanePadding": 0,
              "bentoTabBarPadding": 0,
              "bentoPaneOpacity": 1.0,
              "bentoTabBarOpacity": 0.85,
              "bentoTabBarWidth": 180,
              "bentoIconRailWidth": 40,
              "bentoTabBarDisplayModeRaw": "iconAndTitle",
              "bentoTabBarPlacementRaw": "top",
              "bentoAutoHideTabBar": false,
              "bentoHideSingleWindowTabBar": false,
              "bentoSinglePaneVerticalTabs": false,
              "bentoTabWidthStyleRaw": "wide",
              "bentoTabTintModeRaw": "accent",
              "bentoActiveTabTextColorRaw": "primary",
              "bentoInactiveTabTextColorRaw": "secondary",
              "tabStackNewWindowPlacementRaw": "automatic",
              "tabStackAdjacentDirectionRaw": "right",
              "nativeStackEnabled": false,
              "nativeStackModifierRaw": "option",
              "nativeStackHoverEnabled": false,
              "nativeStackHoverDelay": 0.8
            },
            "springConfig": {
              "enabled": true,
              "stiffness": 320.0,
              "dampingRatio": 0.88,
              "convergenceThreshold": 0.75
            },
            "workspaceRestoreConfig": {
              "restoreBrowserTabs": true,
              "launchMissingApps": true,
              "defaultMissingDisplayPolicy": "moveToPrimary"
            },
            "aiPrivacyConfig": {
              "redactWindowTitles": false,
              "maxWindows": 80,
              "maxTitleLength": 120,
              "includeMinimizedWindows": true,
              "excludeHiddenWindows": false,
              "onlyActiveStage": false
            },
            "displayModeOverrides": {},
            "sharedStageBundleIDs": []
          },
          "monitorNicknames": {
            "disp-main-101": "Legacy Studio"
          },
          "displaySpacingDefault": {
            "outerInsets": { "top": 0, "left": 0, "bottom": 0, "right": 0 },
            "innerGap": 6
          },
          "displaySpacingOverrides": {},
          "shortcutPresetID": "openStageDefault",
          "shortcutBindings": [],
          "gestureBindings": [],
          "superkeyPreset": "controlOption",
          "superkeyCustomModifiersRaw": 0,
          "superkeyEnabled": true,
          "customShortcutPresets": [],
          "savedSetups": []
        }
        """
        let v1URL = harness.base.rootURL.appendingPathComponent("legacy-v1-backup.json")
        try Data(v1JSON.utf8).write(to: v1URL)

        let decoded = try harness.container.settingsBackupService.importDocument(from: v1URL)
        #expect(decoded.dailyRhythmConfig == nil)
        #expect(decoded.remoteWindowControlConfig == nil)
        #expect(decoded.displayControlConfig == nil)
        #expect(decoded.focusIntelligenceConfig == nil)
        #expect(decoded.monitorNicknames["disp-main-101"] == "Legacy Studio")

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: v1URL)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Legacy Studio")
        #expect(harness.container.preferencesStore.defaultWindowMode == .bentoBox)
        // Existing 004-006 stores are untouched when V1 backup omits them
        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == true)
        #expect(harness.container.singleWindowRemoteManager.configuration.serviceName == "keepremote")
        #expect(harness.container.displayControlCoordinator.configuration.nativeKeyTakeoverEnabled == true)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.visualSpotlightEnabled == true)
    }

    @Test("F1.2: SettingsBackup 2.0 round-trips 004/005/006 configs, isolates Keychain & journals, and resets to defaults")
    func v2FullRoundTripSecretIsolationAndReset() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let stageID = try #require(harness.container.stageManager.activeStageID?.rawValue)

        // 1. Seed Keychain secrets (BYOAI API key + Remote PIN/salt/HMAC signing key)
        let byoSentinel = "sk-ant-never-export-byoai-secret-999999"
        try harness.container.byoAITransport.saveAPIKey(byoSentinel, for: .openAI)
        let pairingPIN = try harness.container.singleWindowRemoteManager.rotatePairingPIN()
        let authResult = harness.container.singleWindowRemoteManager.authManager.verifyPINAndIssueSession(pairingPIN)
        let issuedSessionToken: String
        if case let .matched(token) = authResult {
            issuedSessionToken = token
        } else {
            Issue.record("Expected pairing PIN verification to issue a session token")
            return
        }
        let originalPinHash = try #require(
            try harness.base.secretStore.loadSecret(account: RemotePairingAuthManager.pinHashAccount)
        )
        let originalSigningKey = try #require(
            try harness.base.secretStore.loadSecret(account: RemotePairingAuthManager.signingKeyAccount)
        )

        // 2. Seed private journal & markdown files with sentinels that MUST NOT appear in backup
        let privateNoteSentinel = "PRIVATE_SHUTDOWN_THOUGHT_DO_NOT_EXPORT"
        let privateBrainDumpSentinel = "PRIVATE_BRAIN_DUMP_DO_NOT_EXPORT"
        try harness.container.dailyRhythmManager.saveShutdownNote(
            stoppedAt: privateNoteSentinel,
            tomorrowFirstStep: "Ship tests",
            todayOneWin: "Built V2 backup",
            strayThoughts: "Secret stray thought",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )
        try harness.container.dailyRhythmManager.appendNightBrainDump(privateBrainDumpSentinel)

        // 3. Configure all 4 new domains
        var rhythmCfg = DailyRhythmConfigurationRecord.default
        rhythmCfg.masterEnabled = true
        rhythmCfg.dryRunModeEnabled = false
        rhythmCfg.blocks = [
            RhythmBlockRecord.sleepTemplate(name: "Night Sleep", lockedStageIDs: [stageID]),
            RhythmBlockRecord.afternoonExerciseTemplate(name: "Walk Break", lockedStageIDs: [stageID])
        ]
        rhythmCfg.circadianDisplay = CircadianDisplayConfigRecord(
            ddcDimmingEnabled: true,
            targetBrightnessPercent: 18,
            warmOverlayEnabled: true,
            warmOverlayMaxOpacity: 0.34
        )
        rhythmCfg.deepWorkDefaults = DeepWorkShieldConfigRecord(
            defaultDurationMinutes: 60,
            shieldedStageIDs: [stageID],
            offerBreakOnComplete: false
        )
        rhythmCfg.curtainLockPolicy = CurtainLockPolicyRecord(
            keepAwakeDuringBreak: false,
            autoActionOnSleepSettle: .displaySleep,
            settleDelayMinutes: 5,
            reCoverOnUnlock: true
        )
        rhythmCfg.phoneStatusBridge = PhoneStatusBridgeConfigRecord(
            enabled: false,
            preferredPort: 18444,
            registerWithDevgate: true,
            serviceName: "myrhythm"
        )
        let rhythmErrors = try harness.container.dailyRhythmManager.applyConfiguration(rhythmCfg)
        #expect(rhythmErrors.isEmpty)

        let remoteCfg = RemoteWindowControlConfigRecord(
            enabled: false,
            preferredPort: 18510,
            registerWithDevgate: false,
            serviceName: "deskremote",
            idleTimeoutMinutes: 25,
            qualityPreset: .crisp,
            allowInputControl: false,
            excludedBundleIDs: ["com.1password.1password", "com.apple.keychainaccess"]
        )
        try harness.container.singleWindowRemoteManager.applyConfigurationSynchronously(
            remoteCfg,
            reconcileServer: false
        )

        harness.container.displayControlCoordinator.setNativeKeyTakeoverEnabled(true)
        harness.container.displayControlCoordinator.setRestoreLayoutOnReconnect(false)
        harness.container.displayControlCoordinator.setWarmPreset(.eveningWarm, forDisplayKey: "disp-ext-202")
        harness.container.displayControlCoordinator.setContrast(82, forDisplayKey: "disp-ext-202")
        harness.container.displayControlCoordinator.setSpeakerVolume(64, forDisplayKey: "disp-ext-202")
        harness.container.displayControlCoordinator.setInputSource(.hdmi2, forDisplayKey: "disp-ext-202")
        harness.container.displayControlCoordinator.saveCurrentArrangements()

        let focusTracker = harness.container.focusIntelligenceCoordinator.focusTracker
        focusTracker.setVisualSpotlight(enabled: true, opacity: 0.32)
        focusTracker.updateSoundscapeConfig { sound in
            sound.selectedKind = .gentleRain
            sound.volume = 0.58
            sound.autoPlayWithDeepWork = true
            sound.fadeInSeconds = 2.5
            sound.fadeOutSeconds = 1.8
        }
        focusTracker.setBreadcrumb(stageID: stageID, text: "Finish backup 2.0 tests")
        focusTracker.setIntentionRule(
            StageIntentionRuleRecord(
                stageID: stageID,
                principles: ["Stay focused", "No Slack"],
                softDailyBudgetMinutes: 120,
                showOnEntry: true
            )
        )

        // 4. Export backup & verify contents + secret/journal isolation
        let backupURL = harness.base.rootURL.appendingPathComponent("backup-v2.json")
        let exported = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        #expect(exported.schemaVersion == SettingsBackupDocument.currentSchemaVersion)
        #expect(exported.dailyRhythmConfig?.masterEnabled == true)
        #expect(exported.dailyRhythmConfig?.blocks.count == 2)
        #expect(exported.remoteWindowControlConfig == remoteCfg)
        #expect(exported.displayControlConfig?.nativeKeyTakeoverEnabled == true)
        #expect(exported.displayControlConfig?.perDisplayPreferences["disp-ext-202"]?.warmPreset == .eveningWarm)
        #expect(exported.focusIntelligenceConfig?.visualSpotlightEnabled == true)
        #expect(exported.focusIntelligenceConfig?.soundscape.selectedKind == .gentleRain)

        let rawJSON = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawJSON.contains(byoSentinel))
        #expect(!rawJSON.contains(pairingPIN))
        #expect(!rawJSON.contains(originalPinHash.base64EncodedString()))
        #expect(!rawJSON.contains(originalSigningKey.base64EncodedString()))
        #expect(!rawJSON.contains(privateNoteSentinel))
        #expect(!rawJSON.contains(privateBrainDumpSentinel))
        #expect(!rawJSON.contains("daily-rhythm-runtime.json"))
        #expect(!rawJSON.contains("daily-rhythm-journal.json"))
        #expect(!rawJSON.contains("cli.sock"))

        // 5. Verify ephemeral filename rejections for new runtime/journal/socket files
        for filename in ["daily-rhythm-runtime.json", "daily-rhythm-journal.json", "shutdown-notes.md", "night-brain-dump.md", "cli.sock"] {
            let forbiddenURL = harness.base.rootURL.appendingPathComponent(filename)
            #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: filename)) {
                try harness.container.settingsBackupService.export(document: exported, to: forbiddenURL)
            }
            #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: filename)) {
                _ = try harness.container.settingsBackupService.importDocument(from: forbiddenURL)
            }
        }

        // Verify remote Keychain secret keys cannot sneak into an imported JSON
        for secretKey in ["pin_hash", "pin_salt", "signing_key", "pairing_pin", "session_token"] {
            let leakURL = harness.base.rootURL.appendingPathComponent("leak-\(secretKey).json")
            let leakPayload = """
            {
              "schemaVersion": 2,
              "appVersion": "0.0.1",
              "remoteWindowControlConfig": {
                "\(secretKey)": "leaked-value"
              }
            }
            """
            try Data(leakPayload.utf8).write(to: leakURL)
            #expect(throws: SettingsBackupError.secretLeakageDetected(field: secretKey)) {
                _ = try harness.container.settingsBackupService.importDocument(from: leakURL)
            }
        }

        // 6. Reset all settings to defaults and verify all 4 domains reset while Keychain stays intact
        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.dailyRhythmManager.configuration == .default)
        #expect(harness.container.singleWindowRemoteManager.configuration == .default)
        #expect(harness.container.displayControlCoordinator.configuration == .default)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration == .default)
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(issuedSessionToken) == true)
        #expect(try harness.container.byoAITransport.loadAPIKey(for: .openAI) == byoSentinel)

        // 7. Import V2 backup and verify full live + persisted restoration and Keychain preservation
        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == true)
        #expect(harness.container.dailyRhythmManager.configuration.blocks.count == 2)
        #expect(harness.container.dailyRhythmManager.configuration.curtainLockPolicy.autoActionOnSleepSettle == .displaySleep)
        #expect(harness.container.dailyRhythmStore.loadConfiguration().value.masterEnabled == true)

        #expect(harness.container.singleWindowRemoteManager.configuration == remoteCfg)
        #expect(harness.container.singleWindowRemoteManager.store.loadConfiguration().value == remoteCfg)
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(issuedSessionToken) == true)
        #expect(try harness.base.secretStore.loadSecret(account: RemotePairingAuthManager.pinHashAccount) == originalPinHash)
        #expect(try harness.base.secretStore.loadSecret(account: RemotePairingAuthManager.signingKeyAccount) == originalSigningKey)

        #expect(harness.container.displayControlCoordinator.configuration.nativeKeyTakeoverEnabled == true)
        #expect(harness.container.displayControlCoordinator.configuration.restoreLayoutOnReconnect == false)
        #expect(harness.container.displayControlCoordinator.configuration.perDisplayPreferences["disp-ext-202"]?.warmPreset == .eveningWarm)
        #expect(harness.container.displayControlCoordinator.configuration.perDisplayPreferences["disp-ext-202"]?.lastKnownContrast == 82)
        #expect(harness.container.displayControlCoordinator.configuration.perDisplayPreferences["disp-ext-202"]?.lastKnownVolume == 64)
        #expect(harness.container.displayControlCoordinator.configuration.perDisplayPreferences["disp-ext-202"]?.lastInputSourceCode == DisplayInputSourcePreset.hdmi2.rawValue)

        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.visualSpotlightEnabled == true)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.visualSpotlightOpacity == 0.32)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.soundscape.selectedKind == .gentleRain)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.breadcrumb(for: stageID)?.noteText == "Finish backup 2.0 tests")
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.intentionRule(for: stageID)?.softDailyBudgetMinutes == 120)
        #expect(try harness.container.byoAITransport.loadAPIKey(for: .openAI) == byoSentinel)

        // 8. Verify RemoteWindowControlConfigRecord clamping on import preserves Keychain secrets
        var outOfRangeDoc = exported
        outOfRangeDoc.remoteWindowControlConfig = RemoteWindowControlConfigRecord(
            enabled: false,
            preferredPort: 80,
            registerWithDevgate: true,
            serviceName: "../invalid name",
            idleTimeoutMinutes: 999,
            qualityPreset: .dataSaver,
            allowInputControl: true,
            excludedBundleIDs: ["  com.example.App ", "COM.EXAMPLE.APP", ""]
        )
        let clampedURL = harness.base.rootURL.appendingPathComponent("clamped-remote.json")
        try harness.container.settingsBackupService.export(document: outOfRangeDoc, to: clampedURL)
        _ = try harness.container.settingsBackupCoordinator.importBackup(from: clampedURL)
        #expect(harness.container.singleWindowRemoteManager.configuration.preferredPort == RemoteWindowControlConfigRecord.minPort)
        #expect(harness.container.singleWindowRemoteManager.configuration.serviceName == RemoteWindowControlConfigRecord.defaultServiceName)
        #expect(harness.container.singleWindowRemoteManager.configuration.idleTimeoutMinutes == RemoteWindowControlConfigRecord.maxIdleTimeoutMinutes)
        #expect(harness.container.singleWindowRemoteManager.configuration.excludedBundleIDs == ["com.example.App"])
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(issuedSessionToken) == true)
    }

    @Test("F1.3: Mid-import failure atomically rolls back all stores including 004-006 configs")
    func atomicMidImportRollbackRestoresAllStores() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        // Establish baseline state
        try harness.container.monitorNicknameStore.setNickname("Baseline Studio", forStableKey: "disp-main-101")
        var baselineRhythm = DailyRhythmConfigurationRecord.default
        baselineRhythm.masterEnabled = false
        baselineRhythm.deepWorkDefaults.defaultDurationMinutes = 45
        _ = try harness.container.dailyRhythmManager.applyConfiguration(baselineRhythm)

        let baselineRemote = RemoteWindowControlConfigRecord(enabled: false, preferredPort: 18451, serviceName: "winremote")
        try harness.container.singleWindowRemoteManager.applyConfigurationSynchronously(baselineRemote, reconcileServer: false)

        harness.container.displayControlCoordinator.setNativeKeyTakeoverEnabled(false)
        harness.container.focusIntelligenceCoordinator.focusTracker.setVisualSpotlight(enabled: false, opacity: 0.20)

        var shouldFailFocusApply = true
        let coordinator = SettingsBackupCoordinator(
            backupService: harness.container.settingsBackupService,
            preferencesStore: harness.container.preferencesStore,
            monitorNicknameStore: harness.container.monitorNicknameStore,
            displaySpacingConfig: harness.container.displaySpacingConfig,
            shortcutPresetStore: harness.container.shortcutPresetStore,
            hotkeyRouter: harness.container.hotkeyRouter,
            trackpadMonitor: harness.container.rawTrackpadGestureMonitor,
            tabbedPresetStore: harness.container.tabbedPresetStore,
            snapWheelConfigStore: harness.container.snapWheelConfigStore,
            appRoutingRuleStore: harness.container.appRoutingRuleStore,
            windowBehaviorRules: harness.container.windowBehaviorRules,
            stageWindowPolicy: harness.container.stageWindowPolicy,
            userActionLibrary: harness.container.userActionLibrary,
            aiPromptLibrary: harness.container.aiPromptLibrary,
            savedSetupLibrary: harness.container.savedSetupLibrary,
            aiStagingManager: harness.container.aiStagingManager,
            dailyRhythmStore: harness.container.dailyRhythmStore,
            dailyRhythmManager: harness.container.dailyRhythmManager,
            remoteWindowControlStore: harness.container.singleWindowRemoteManager.store,
            singleWindowRemoteManager: harness.container.singleWindowRemoteManager,
            displayControlStore: harness.container.displayControlCoordinator.store,
            focusIntelligenceStore: harness.container.focusIntelligenceCoordinator.store,
            focusTimeTracker: harness.container.focusIntelligenceCoordinator.focusTracker,
            displayControlConfigProvider: { [weak container = harness.container] in
                container?.displayControlCoordinator.configuration
            },
            onDisplayControlConfigApplied: { [weak container = harness.container] cfg, _ in
                try container?.displayControlCoordinator.applyConfiguration(cfg)
            },
            onFocusIntelligenceConfigApplied: { [weak container = harness.container] cfg, notify in
                if notify && shouldFailFocusApply {
                    throw MockBackupFailureError()
                }
                try container?.focusIntelligenceCoordinator.focusTracker.applyConfiguration(cfg)
            }
        )

        var mutatedDoc = coordinator.makeBackupDocument(appVersion: "0.0.1")
        mutatedDoc.monitorNicknames["disp-main-101"] = "Mutated Before Crash"
        mutatedDoc.dailyRhythmConfig?.masterEnabled = true
        mutatedDoc.dailyRhythmConfig?.deepWorkDefaults.defaultDurationMinutes = 90
        mutatedDoc.remoteWindowControlConfig = RemoteWindowControlConfigRecord(
            enabled: false,
            preferredPort: 18600,
            serviceName: "mutatedremote",
            idleTimeoutMinutes: 30
        )
        mutatedDoc.displayControlConfig?.nativeKeyTakeoverEnabled = true
        mutatedDoc.focusIntelligenceConfig?.visualSpotlightEnabled = true

        #expect(throws: MockBackupFailureError.self) {
            try coordinator.applyBackupDocument(mutatedDoc)
        }

        // Verify ALL earlier stores rolled back to exact baseline
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Baseline Studio")
        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == false)
        #expect(harness.container.dailyRhythmManager.configuration.deepWorkDefaults.defaultDurationMinutes == 45)
        #expect(harness.container.singleWindowRemoteManager.configuration == baselineRemote)
        #expect(harness.container.displayControlCoordinator.configuration.nativeKeyTakeoverEnabled == false)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.visualSpotlightEnabled == false)

        // Verify pre-apply validation rejects invalid DailyRhythm config (protected remote target) without mutating any store
        var invalidRhythmDoc = mutatedDoc
        invalidRhythmDoc.monitorNicknames["disp-main-101"] = "Should Not Apply"
        invalidRhythmDoc.dailyRhythmConfig?.remoteTargets = [
            RemoteEntrypointTargetRecord(
                kind: .interactiveApp,
                identifier: "com.apple.loginwindow",
                displayName: "Login Window"
            )
        ]
        #expect(throws: SettingsBackupError.self) {
            try coordinator.applyBackupDocument(invalidRhythmDoc)
        }
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Baseline Studio")

        // Verify once failure clears, apply succeeds cleanly
        shouldFailFocusApply = false
        try coordinator.applyBackupDocument(mutatedDoc)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Mutated Before Crash")
        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == true)
        #expect(harness.container.displayControlCoordinator.configuration.nativeKeyTakeoverEnabled == true)
        #expect(harness.container.focusIntelligenceCoordinator.focusTracker.configuration.visualSpotlightEnabled == true)
    }

    // MARK: - F2: Local Unix-Domain CLI

    @Test("F2.1: Real AF_UNIX CLI server/client round-trips all commands, verifies 0600 permissions, and enforces exit codes")
    func cliRoundTripAllCommandsAndPermissions() async throws {
        let harness = AgentFTestHarness(enableCLISocketServer: true)
        defer { harness.cleanup() }
        await harness.container.start()

        // Verify CLI process exemption helper in AppDelegate
        #expect(AppDelegate.isAuxiliaryChildArguments(["/Applications/OpenStage.app/Contents/MacOS/OpenStage", "--cli", "status"]) == true)
        #expect(AppDelegate.isAuxiliaryChildArguments(["/Applications/OpenStage.app/Contents/MacOS/OpenStage", "--watchdog"]) == true)
        #expect(AppDelegate.isAuxiliaryChildArguments(["/Applications/OpenStage.app/Contents/MacOS/OpenStage"]) == false)

        // Verify --help runs synchronously without touching the daemon and returns 0
        var helpStdout = ""
        var helpStderr = ""
        let helpCode = OpenStageCLIEntryHandler.run(
            arguments: ["OpenStage", "--cli", "--help"],
            defaultPaths: harness.base.paths,
            stdout: { helpStdout += $0 },
            stderr: { helpStderr += $0 }
        )
        #expect(helpCode == 0)
        #expect(helpStdout.contains("status"))
        #expect(helpStdout.contains("stage switch"))
        #expect(helpStderr.isEmpty)

        // Verify socket exists on disk with strict 0600 permissions
        var socketStat = Darwin.stat()
        let lstatStatus = Darwin.lstat(harness.container.cliSocketURL.path, &socketStat)
        #expect(lstatStatus == 0)
        #expect((socketStat.st_mode & 0o777) == 0o600)

        // Create a second Stage and a custom Bento preset for switching/applying
        let stage2 = try await harness.container.stageManager.createStage(
            name: "Focus Lab",
            mode: .native,
            switchToNewStage: false
        )
        let customPreset = BentoPreset(
            name: "CLI Coding Split",
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Editor", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Terminal", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(customPreset, persist: true)

        // Pair remote session so `remote disconnect` can verify revocation
        let pin = try harness.container.singleWindowRemoteManager.rotatePairingPIN()
        let sessionToken: String
        if case let .matched(tok) = harness.container.singleWindowRemoteManager.authManager.verifyPINAndIssueSession(pin) {
            sessionToken = tok
        } else {
            Issue.record("Failed to issue remote session token")
            return
        }
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(sessionToken) == true)

        let client = OpenStageCLIClient(socketURL: harness.container.cliSocketURL)

        // 1. status --json
        let statusRes = try await client.sendAsync(OpenStageCLIRequest(arguments: ["status", "--json"]))
        #expect(statusRes.ok == true)
        #expect(statusRes.exitCode == 0)
        let statusJSON = try #require(statusRes.jsonPayload)
        let statusDict = try #require(
            try JSONSerialization.jsonObject(with: Data(statusJSON.utf8)) as? [String: Any]
        )
        #expect((statusDict["stageCount"] as? Int) == 2)

        // 2. stage list --json
        let listRes = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "list", "--json"]))
        #expect(listRes.ok == true)
        #expect(listRes.exitCode == 0)
        let listJSON = try #require(listRes.jsonPayload)
        let listArray = try #require(
            try JSONSerialization.jsonObject(with: Data(listJSON.utf8)) as? [[String: Any]]
        )
        #expect(listArray.count == 2)

        // 3. stage switch by name, then by 1-based index
        let switchByName = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", "Focus Lab"]))
        #expect(switchByName.ok == true)
        #expect(switchByName.exitCode == 0)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        let switchByIndex = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", "1"]))
        #expect(switchByIndex.ok == true)
        #expect(switchByIndex.exitCode == 0)
        #expect(harness.container.stageManager.activeStageID == harness.container.stageManager.stages[0].id)

        // 4. preset apply by name
        let presetRes = try await client.sendAsync(OpenStageCLIRequest(arguments: ["preset", "apply", "CLI Coding Split"]))
        #expect(presetRes.ok == true)
        #expect(presetRes.exitCode == 0)
        let activeStageID = try #require(harness.container.stageManager.activeStageID)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: activeStageID) == customPreset.id)

        // 5. rhythm status --json
        let rhythmStatus = try await client.sendAsync(OpenStageCLIRequest(arguments: ["rhythm", "status", "--json"]))
        #expect(rhythmStatus.ok == true)
        #expect(rhythmStatus.exitCode == 0)
        #expect(rhythmStatus.jsonPayload?.contains("\"phase\"") == true)

        // 6. rhythm deep-work start / stop
        let dwStart = try await client.sendAsync(OpenStageCLIRequest(arguments: ["rhythm", "deep-work", "start", "30"]))
        #expect(dwStart.ok == true)
        #expect(dwStart.exitCode == 0)
        #expect(harness.container.dailyRhythmManager.isDeepWorkActive == true)

        let dwStop = try await client.sendAsync(OpenStageCLIRequest(arguments: ["rhythm", "deep-work", "stop"]))
        #expect(dwStop.ok == true)
        #expect(dwStop.exitCode == 0)
        #expect(harness.container.dailyRhythmManager.isDeepWorkActive == false)

        // 7. display brightness
        let extDisplayKey = try #require(
            harness.container.monitorManager.connectedMonitors().first(where: { !$0.isBuiltIn })?.stableKey
        )
        let brightRes = try await client.sendAsync(
            OpenStageCLIRequest(arguments: ["display", "brightness", "50", "--display", "disp-ext-202"])
        )
        #expect(brightRes.ok == true)
        #expect(brightRes.exitCode == 0)
        #expect(harness.container.displayControlCoordinator.statesByDisplayKey[extDisplayKey]?.brightness == 50)

        // 8. remote status --json & remote disconnect
        let remoteStatus = try await client.sendAsync(OpenStageCLIRequest(arguments: ["remote", "status", "--json"]))
        #expect(remoteStatus.ok == true)
        #expect(remoteStatus.exitCode == 0)
        let remoteJSON = try #require(remoteStatus.jsonPayload)
        let remoteDict = try #require(
            try JSONSerialization.jsonObject(with: Data(remoteJSON.utf8)) as? [String: Any]
        )
        #expect((remoteDict["enabled"] as? Bool) == false)

        let remoteDisconnect = try await client.sendAsync(OpenStageCLIRequest(arguments: ["remote", "disconnect"]))
        #expect(remoteDisconnect.ok == true)
        #expect(remoteDisconnect.exitCode == 0)
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(sessionToken) == false)

        // 9. unknown command -> exit code 2
        let unknownRes = try await client.sendAsync(OpenStageCLIRequest(arguments: ["no-such-command"]))
        #expect(unknownRes.ok == false)
        #expect(unknownRes.exitCode == 2)

        // 10. Oversized payload (> 16KB) rejected cleanly on both client and raw server socket without wedging server
        let oversizedPayload = String(repeating: "a", count: OpenStageCLISocketServer.maxRequestBytes + 256)
        await #expect(throws: OpenStageCLIError.payloadTooLarge(maxBytes: OpenStageCLISocketServer.maxRequestBytes)) {
            _ = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", oversizedPayload]))
        }
        let serverSocketPath = harness.container.cliSocketURL.path
        let rawOversizeReply: OpenStageCLIResponse? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { _ = Darwin.close(fd) }
                guard var addr = try? OpenStageCLISocketServer.makeSockAddr(path: serverSocketPath) else {
                    continuation.resume(returning: nil)
                    return
                }
                let connected = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                guard connected == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                var rawData = Data(repeating: 0x41, count: OpenStageCLISocketServer.maxRequestBytes + 512)
                rawData.append(0x0A)
                try? OpenStageCLISocketServer.writeAll(rawData, to: fd)
                if let replyData = try? OpenStageCLISocketServer.readLine(from: fd, maxBytes: 4096),
                   let decoded = try? JSONDecoder().decode(OpenStageCLIResponse.self, from: replyData) {
                    continuation.resume(returning: decoded)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        #expect(rawOversizeReply?.ok == false)
        #expect(rawOversizeReply?.errorCode == "payload_too_large")
        // Server still serves subsequent valid commands cleanly
        let postOversizeStatus = try await client.sendAsync(OpenStageCLIRequest(arguments: ["status", "--json"]))
        #expect(postOversizeStatus.ok == true)
        #expect(postOversizeStatus.exitCode == 0)
    }

    @Test("F2.2: Formal Sleep Curfew blocks mutating CLI commands with exit code 3 while Dry-Run permits them and read-only succeeds")
    func cliCurfewInterlockExitCode3VsDryRun() async throws {
        let harness = AgentFTestHarness(enableCLISocketServer: true)
        defer { harness.cleanup() }
        await harness.container.start()

        let workStage = try #require(harness.container.stageManager.stages.first)
        let restStage = try await harness.container.stageManager.createStage(
            name: "Rest Stage",
            mode: .native,
            switchToNewStage: true
        )
        let preset = try #require(harness.container.tabbedPresetStore.allPresets().first)

        // Build Sleep block locking `workStage` with `restStage` as fallback
        var sleepBlock = RhythmBlockRecord.sleepTemplate(name: "Sleep Curfew", lockedStageIDs: [workStage.id.rawValue])
        sleepBlock.fallbackRestStageID = restStage.id.rawValue
        sleepBlock.enforcementLevel = .strictCurfew
        sleepBlock.lockWorkStages = true
        sleepBlock.showFullScreenOverlay = true

        // 1. Dry-Run enabled -> active Sleep phase MUST still permit stage switch & preset apply
        var dryConfig = DailyRhythmConfigurationRecord.default
        dryConfig.masterEnabled = true
        dryConfig.dryRunModeEnabled = true
        dryConfig.blocks = [sleepBlock]
        _ = try harness.container.dailyRhythmManager.applyConfiguration(dryConfig)
        harness.container.dailyRhythmManager.setTestingActivePhaseForQuitGuard(
            block: sleepBlock,
            cycleKey: "2026-12-25"
        )

        let client = OpenStageCLIClient(socketURL: harness.container.cliSocketURL)

        let drySwitch = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", workStage.name]))
        #expect(drySwitch.ok == true)
        #expect(drySwitch.exitCode == 0)
        #expect(harness.container.stageManager.activeStageID == workStage.id)

        // Switch back to rest stage and engage FORMAL Sleep Curfew (`dryRunModeEnabled = false`)
        _ = try await harness.container.stageManager.switchToStage(restStage.id)
        var formalConfig = dryConfig
        formalConfig.dryRunModeEnabled = false
        _ = try harness.container.dailyRhythmManager.applyConfiguration(formalConfig)
        harness.container.dailyRhythmManager.setTestingActivePhaseForQuitGuard(
            block: sleepBlock,
            cycleKey: "2026-12-25"
        )

        // Read-only & disconnect commands MUST succeed during formal Sleep Curfew
        #expect((try await client.sendAsync(OpenStageCLIRequest(arguments: ["status", "--json"]))).exitCode == 0)
        #expect((try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "list", "--json"]))).exitCode == 0)
        #expect((try await client.sendAsync(OpenStageCLIRequest(arguments: ["rhythm", "status", "--json"]))).exitCode == 0)
        #expect((try await client.sendAsync(OpenStageCLIRequest(arguments: ["remote", "status", "--json"]))).exitCode == 0)
        #expect((try await client.sendAsync(OpenStageCLIRequest(arguments: ["remote", "disconnect"]))).exitCode == 0)

        // Mutating commands MUST fail with exit code 3
        let blockedSwitch = try await client.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", workStage.name]))
        #expect(blockedSwitch.ok == false)
        #expect(blockedSwitch.exitCode == 3)
        #expect(harness.container.stageManager.activeStageID == restStage.id)

        let blockedPreset = try await client.sendAsync(OpenStageCLIRequest(arguments: ["preset", "apply", preset.id.uuidString]))
        #expect(blockedPreset.ok == false)
        #expect(blockedPreset.exitCode == 3)

        let blockedDeepWork = try await client.sendAsync(OpenStageCLIRequest(arguments: ["rhythm", "deep-work", "start", "25"]))
        #expect(blockedDeepWork.ok == false)
        #expect(blockedDeepWork.exitCode == 3)
        #expect(harness.container.dailyRhythmManager.isDeepWorkActive == false)

        let blockedBrightness = try await client.sendAsync(
            OpenStageCLIRequest(arguments: ["display", "brightness", "95", "--display", "disp-ext-202"])
        )
        #expect(blockedBrightness.ok == false)
        #expect(blockedBrightness.exitCode == 3)

        // Lowering brightness below circadian cap during Sleep Curfew remains permitted
        let lowerBrightness = try await client.sendAsync(
            OpenStageCLIRequest(arguments: ["display", "brightness", "10", "--display", "disp-ext-202"])
        )
        #expect(lowerBrightness.ok == true)
        #expect(lowerBrightness.exitCode == 0)
    }

    // MARK: - F3: Native macOS AppIntents

    @Test("F3.1: AppIntents reject cleanly when runtime is not started, and execute all 5 intents against live container")
    func appIntentsRoundTripAndUnstartedGuard() async throws {
        OpenStageAppIntentsRegistry.shared.clearForTesting()

        // Before runtime starts, intents fail cleanly with runtimeNotRunning
        await #expect(throws: OpenStageIntentError.runtimeNotRunning) {
            _ = try await GetDailyRhythmStatusIntent().perform()
        }

        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let stage2 = try await harness.container.stageManager.createStage(
            name: "Design Room",
            mode: .native,
            switchToNewStage: false
        )

        // 1. SwitchStageIntent
        let switchResult = try await SwitchStageIntent(stageName: "Design Room").perform()
        #expect(switchResult.value == "Design Room")
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // 2. ToggleDeepWorkIntent (enable -> disable)
        let startDW = try await ToggleDeepWorkIntent(enable: true, durationMinutes: 25).perform()
        #expect(startDW.value == true)
        #expect(harness.container.dailyRhythmManager.isDeepWorkActive == true)

        let stopDW = try await ToggleDeepWorkIntent(enable: false, durationMinutes: 25).perform()
        #expect(stopDW.value == false)
        #expect(harness.container.dailyRhythmManager.isDeepWorkActive == false)

        // 3. SetDisplayWarmPresetIntent
        let extDisplayKey = try #require(
            harness.container.monitorManager.connectedMonitors().first(where: { !$0.isBuiltIn })?.stableKey
        )
        let warmResult = try await SetDisplayWarmPresetIntent(preset: .eveningWarm, displayKey: "disp-ext-202").perform()
        #expect(warmResult.value == DisplayWarmPreset.eveningWarm.rawValue)
        #expect(harness.container.displayControlCoordinator.configuration.preference(forDisplayKey: extDisplayKey).warmPreset == .eveningWarm)

        // 4. GetDailyRhythmStatusIntent
        let statusResult = try await GetDailyRhythmStatusIntent().perform()
        let statusText = try #require(statusResult.value)
        #expect(statusText.localizedCaseInsensitiveContains("idle"))

        // 5. DisconnectPhoneRemoteIntent
        let pin = try harness.container.singleWindowRemoteManager.rotatePairingPIN()
        let issuedToken: String
        if case let .matched(tok) = harness.container.singleWindowRemoteManager.authManager.verifyPINAndIssueSession(pin) {
            issuedToken = tok
        } else {
            Issue.record("Expected pairing session token")
            return
        }
        let disconnectResult = try await DisconnectPhoneRemoteIntent().perform()
        #expect(disconnectResult.value?.isEmpty == false)
        #expect(harness.container.singleWindowRemoteManager.authManager.verifySessionToken(issuedToken) == false)

        // 6. Shortcuts Provider exposes discoverable phrases
        #expect(OpenStageShortcutsProvider.appShortcuts.count >= 5)
    }

    @Test("F3.2: AppIntents enforce formal Sleep Curfew interlock while keeping status & remote disconnect available")
    func appIntentsEnforceFormalSleepCurfew() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let workStage = try #require(harness.container.stageManager.stages.first)
        let restStage = try await harness.container.stageManager.createStage(
            name: "Night Rest",
            mode: .native,
            switchToNewStage: true
        )

        var sleepBlock = RhythmBlockRecord.sleepTemplate(name: "Sleep Lock", lockedStageIDs: [workStage.id.rawValue])
        sleepBlock.fallbackRestStageID = restStage.id.rawValue
        sleepBlock.enforcementLevel = .strictCurfew
        sleepBlock.lockWorkStages = true
        sleepBlock.showFullScreenOverlay = true

        var formalConfig = DailyRhythmConfigurationRecord.default
        formalConfig.masterEnabled = true
        formalConfig.dryRunModeEnabled = false
        formalConfig.blocks = [sleepBlock]
        _ = try harness.container.dailyRhythmManager.applyConfiguration(formalConfig)
        harness.container.dailyRhythmManager.setTestingActivePhaseForQuitGuard(
            block: sleepBlock,
            cycleKey: "2026-12-25"
        )

        // Mutating intents MUST reject under formal Sleep Curfew
        do {
            _ = try await SwitchStageIntent(stageName: workStage.name).perform()
            Issue.record("Expected SwitchStageIntent to reject under formal Sleep Curfew")
        } catch let error as OpenStageIntentError {
            if case .curfewBlocked = error {
                // expected
            } else {
                Issue.record("Expected .curfewBlocked, got \(error)")
            }
        }
        #expect(harness.container.stageManager.activeStageID == restStage.id)

        do {
            _ = try await ToggleDeepWorkIntent(enable: true, durationMinutes: 30).perform()
            Issue.record("Expected ToggleDeepWorkIntent to reject under formal Sleep Curfew")
        } catch let error as OpenStageIntentError {
            if case .curfewBlocked = error {
                // expected
            } else {
                Issue.record("Expected .curfewBlocked, got \(error)")
            }
        }

        do {
            _ = try await SetDisplayWarmPresetIntent(preset: .daylight, displayKey: "disp-ext-202").perform()
            Issue.record("Expected SetDisplayWarmPresetIntent(.daylight) to reject under formal Sleep Curfew")
        } catch let error as OpenStageIntentError {
            if case .curfewBlocked = error {
                // expected
            } else {
                Issue.record("Expected .curfewBlocked, got \(error)")
            }
        }

        // Read-only & disconnect intents MUST still succeed
        let status = try await GetDailyRhythmStatusIntent().perform()
        #expect(status.value?.localizedCaseInsensitiveContains("active") == true)
        _ = try await DisconnectPhoneRemoteIntent().perform()
    }

    // MARK: - Reviewer F Remediation Regression Tests (P1-1, P1-2, P2-1, P2-2, P3-1, P3-2)

    @Test("P1-1: Mid-import failure neither restarts running remote server nor corrupts status.phase/listeningPort")
    func midImportRollbackPreservesLiveRemoteStatusWithoutRestart() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let spyServer = NoOpRemoteWindowWebServer()
        let remoteStore = InMemoryRemoteWindowControlStore(
            initial: RemoteWindowControlConfigRecord(
                enabled: true,
                preferredPort: 18451,
                registerWithDevgate: false,
                serviceName: "livebridge"
            )
        )
        let remoteManager = SingleWindowRemoteManager(
            store: remoteStore,
            authManager: RemotePairingAuthManager(secretStore: harness.base.secretStore),
            captureProvider: NoOpSingleWindowCaptureProvider(),
            webServer: spyServer,
            inputInjector: NoOpRemoteInputInjector()
        )
        await remoteManager.start()
        #expect(spyServer.startCount == 1)
        #expect(remoteManager.status.phase == .ready)
        #expect(remoteManager.status.listeningPort == 18451)
        #expect(remoteManager.status.localURL != nil)

        let coordinator = SettingsBackupCoordinator(
            backupService: harness.container.settingsBackupService,
            preferencesStore: harness.container.preferencesStore,
            monitorNicknameStore: harness.container.monitorNicknameStore,
            displaySpacingConfig: harness.container.displaySpacingConfig,
            shortcutPresetStore: harness.container.shortcutPresetStore,
            hotkeyRouter: harness.container.hotkeyRouter,
            trackpadMonitor: harness.container.rawTrackpadGestureMonitor,
            tabbedPresetStore: harness.container.tabbedPresetStore,
            snapWheelConfigStore: harness.container.snapWheelConfigStore,
            appRoutingRuleStore: harness.container.appRoutingRuleStore,
            windowBehaviorRules: harness.container.windowBehaviorRules,
            stageWindowPolicy: harness.container.stageWindowPolicy,
            userActionLibrary: harness.container.userActionLibrary,
            aiPromptLibrary: harness.container.aiPromptLibrary,
            savedSetupLibrary: harness.container.savedSetupLibrary,
            aiStagingManager: harness.container.aiStagingManager,
            dailyRhythmStore: harness.container.dailyRhythmStore,
            dailyRhythmManager: harness.container.dailyRhythmManager,
            remoteWindowControlStore: remoteStore,
            singleWindowRemoteManager: remoteManager,
            displayControlStore: harness.container.displayControlCoordinator.store,
            focusIntelligenceStore: harness.container.focusIntelligenceCoordinator.store,
            focusTimeTracker: harness.container.focusIntelligenceCoordinator.focusTracker,
            onFocusIntelligenceConfigApplied: { _, notify in
                if notify { throw MockBackupFailureError() }
            }
        )

        // Scenario A: enabled true -> false fails at Step 14 -> status.phase & listeningPort must stay intact, zero stops
        var disableDoc = coordinator.makeBackupDocument(appVersion: "0.0.1")
        disableDoc.remoteWindowControlConfig?.enabled = false
        disableDoc.focusIntelligenceConfig = FocusIntelligenceConfigurationRecord(visualSpotlightEnabled: true)
        #expect(throws: MockBackupFailureError.self) {
            try coordinator.applyBackupDocument(disableDoc)
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(remoteManager.configuration.enabled == true)
        #expect(remoteManager.status.phase == .ready)
        #expect(remoteManager.status.listeningPort == 18451)
        #expect(remoteManager.status.localURL != nil)
        #expect(spyServer.stopCount == 0)
        #expect(spyServer.startCount == 1)

        // Scenario B: port 18451 -> 18600 fails at Step 14 -> server must NOT restart after rollback
        var portChangeDoc = coordinator.makeBackupDocument(appVersion: "0.0.1")
        portChangeDoc.remoteWindowControlConfig?.preferredPort = 18600
        portChangeDoc.focusIntelligenceConfig = FocusIntelligenceConfigurationRecord(visualSpotlightEnabled: true)
        #expect(throws: MockBackupFailureError.self) {
            try coordinator.applyBackupDocument(portChangeDoc)
        }
        try await Task.sleep(for: .milliseconds(40))
        #expect(remoteManager.configuration.preferredPort == 18451)
        #expect(remoteManager.status.phase == .ready)
        #expect(remoteManager.status.listeningPort == 18451)
        #expect(spyServer.startCount == 1)
        #expect(spyServer.stopCount == 0)
    }

    @Test("P1-2: Formal Sleep Curfew blocks SetDisplayWarmPresetIntent from brightening a software-dimmed display")
    func formalSleepCurfewBlocksWarmPresetSoftwareDimBrightening() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let extDisplayKey = try #require(
            harness.container.monitorManager.connectedMonitors().first(where: { !$0.isBuiltIn })?.stableKey
        )

        // Software-dim non-DDC external display to 10% brightness (softwareDimOpacity == 0.675)
        harness.container.displayControlCoordinator.setBrightness(10, forDisplayKey: extDisplayKey)
        let expectedDim = harness.container.displayControlCoordinator.configuration.preference(forDisplayKey: extDisplayKey).softwareDimOpacity
        #expect(expectedDim > 0.60)

        var sleepBlock = RhythmBlockRecord.sleepTemplate(name: "Sleep Lock", lockedStageIDs: [])
        sleepBlock.enforcementLevel = .strictCurfew
        var formalConfig = DailyRhythmConfigurationRecord.default
        formalConfig.masterEnabled = true
        formalConfig.dryRunModeEnabled = false
        formalConfig.blocks = [sleepBlock]
        _ = try harness.container.dailyRhythmManager.applyConfiguration(formalConfig)
        harness.container.dailyRhythmManager.setTestingActivePhaseForQuitGuard(
            block: sleepBlock,
            cycleKey: "2026-12-25"
        )

        // Both .nightCandle (0.35) and .eveningWarm (0.12) would brighten 0.675 -> MUST reject with .curfewBlocked
        for preset in [DisplayWarmPresetAppEnum.nightCandle, .eveningWarm, .daylight] {
            do {
                _ = try await SetDisplayWarmPresetIntent(preset: preset, displayKey: extDisplayKey).perform()
                Issue.record("Expected SetDisplayWarmPresetIntent(\(preset.rawValue)) to reject under formal Sleep Curfew when software dimmed to \(expectedDim)")
            } catch let error as OpenStageIntentError {
                if case .curfewBlocked = error {
                    // expected
                } else {
                    Issue.record("Expected .curfewBlocked for \(preset.rawValue), got \(error)")
                }
            }
        }
        let afterDim = harness.container.displayControlCoordinator.configuration.preference(forDisplayKey: extDisplayKey).softwareDimOpacity
        #expect(abs(afterDim - expectedDim) < 0.0001)
    }

    @Test("P2-1: Backup import and resetAllSettingsToDefaults reconcile live DailyRhythm phoneStatusServer and eyeCare202020 scheduler")
    func backupCommitAndResetReconcileDailyRhythmPhoneBridgeAndEyeCare() async throws {
        let harness = AgentFTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let spyPhoneServer = NoOpPhoneStatusServer()
        let rhythmManager = DailyRhythmManager(
            store: harness.container.dailyRhythmStore,
            stageManager: harness.container.stageManager,
            phoneStatusServer: spyPhoneServer
        )
        await rhythmManager.start()
        defer { rhythmManager.shutdown() }

        #expect(spyPhoneServer.startCount == 0)
        #expect(rhythmManager.hasActiveEyeCareTaskForTesting == false)

        let coordinator = SettingsBackupCoordinator(
            backupService: harness.container.settingsBackupService,
            preferencesStore: harness.container.preferencesStore,
            monitorNicknameStore: harness.container.monitorNicknameStore,
            displaySpacingConfig: harness.container.displaySpacingConfig,
            shortcutPresetStore: harness.container.shortcutPresetStore,
            hotkeyRouter: harness.container.hotkeyRouter,
            trackpadMonitor: harness.container.rawTrackpadGestureMonitor,
            tabbedPresetStore: harness.container.tabbedPresetStore,
            snapWheelConfigStore: harness.container.snapWheelConfigStore,
            appRoutingRuleStore: harness.container.appRoutingRuleStore,
            windowBehaviorRules: harness.container.windowBehaviorRules,
            stageWindowPolicy: harness.container.stageWindowPolicy,
            userActionLibrary: harness.container.userActionLibrary,
            aiPromptLibrary: harness.container.aiPromptLibrary,
            savedSetupLibrary: harness.container.savedSetupLibrary,
            aiStagingManager: harness.container.aiStagingManager,
            dailyRhythmStore: harness.container.dailyRhythmStore,
            dailyRhythmManager: rhythmManager
        )

        var importDoc = coordinator.makeBackupDocument(appVersion: "0.0.1")
        var rhythmCfg = DailyRhythmConfigurationRecord.default
        rhythmCfg.phoneStatusBridge = PhoneStatusBridgeConfigRecord(
            enabled: true,
            preferredPort: 18444,
            registerWithDevgate: false,
            serviceName: "backupstatus"
        )
        rhythmCfg.eyeCare202020 = EyeCare202020ConfigRecord(enabled: true, intervalMinutes: 25, breakSeconds: 20)
        importDoc.dailyRhythmConfig = rhythmCfg

        try coordinator.applyBackupDocument(importDoc)
        try await Task.sleep(for: .milliseconds(50))

        #expect(spyPhoneServer.startCount == 1)
        if case .running = rhythmManager.phoneStatusState {
            // expected
        } else {
            Issue.record("Expected phoneStatusState .running after backup import, got \(rhythmManager.phoneStatusState)")
        }
        #expect(rhythmManager.hasActiveEyeCareTaskForTesting == true)

        // Reset to defaults must stop phoneStatusServer and cancel eyeCareTask
        try coordinator.resetAllSettingsToDefaults()
        try await Task.sleep(for: .milliseconds(50))

        #expect(spyPhoneServer.stopCount >= 1)
        #expect(rhythmManager.phoneStatusState == .stopped)
        #expect(rhythmManager.hasActiveEyeCareTaskForTesting == false)
    }

    @Test("P2-2 & P3-1: CLI rejects invalid --socket flags with exit 2, enforces client lstat/mode/symlink security, and unlinks socket in deinit")
    func cliSocketParsingSecurityAndDeinitCleanup() async throws {
        let harness = AgentFTestHarness(enableCLISocketServer: true)
        defer { harness.cleanup() }
        await harness.container.start()

        // 1. P2-2a: Invalid --socket values MUST return exit code 2 (usage error)
        let badSocketInvocations: [[String]] = [
            ["OpenStage", "--cli", "status", "--socket", ""],
            ["OpenStage", "--cli", "status", "--socket", "   "],
            ["OpenStage", "--cli", "status", "--socket", "--json"],
            ["OpenStage", "--cli", "status", "--socket"],
            ["OpenStage", "--cli", "status", "--socket="],
            ["OpenStage", "--cli", "status", "--socket=--json"]
        ]
        for args in badSocketInvocations {
            var errOut = ""
            let code = OpenStageCLIEntryHandler.run(
                arguments: args,
                defaultPaths: harness.base.paths,
                stdout: { _ in },
                stderr: { errOut += $0 }
            )
            #expect(code == 2, "Expected exit code 2 for \(args), got \(code) (\(errOut))")
        }

        // 2. P2-2b: Client rejects non-socket regular file, symlink to socket, and loose-permission (0644) socket
        let regularFileURL = URL(fileURLWithPath: "/tmp/os-cli-reg-\(String(UUID().uuidString.prefix(8))).sock")
        defer { _ = Darwin.unlink(regularFileURL.path) }
        try Data("not a socket".utf8).write(to: regularFileURL)
        _ = Darwin.chmod(regularFileURL.path, 0o600)
        do {
            _ = try await OpenStageCLIClient(socketURL: regularFileURL).sendAsync(OpenStageCLIRequest(arguments: ["status"]))
            Issue.record("Expected regular file socket path to be rejected")
        } catch let error as OpenStageCLIError {
            if case .insecureSocket = error {} else {
                Issue.record("Expected .insecureSocket for regular file, got \(error)")
            }
        }

        let symlinkURL = URL(fileURLWithPath: "/tmp/os-cli-sym-\(String(UUID().uuidString.prefix(8))).sock")
        defer { _ = Darwin.unlink(symlinkURL.path) }
        try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: harness.container.cliSocketURL.path)
        do {
            _ = try await OpenStageCLIClient(socketURL: symlinkURL).sendAsync(OpenStageCLIRequest(arguments: ["status"]))
            Issue.record("Expected symlink socket path to be rejected")
        } catch let error as OpenStageCLIError {
            if case .insecureSocket = error {} else {
                Issue.record("Expected .insecureSocket for symlink, got \(error)")
            }
        }

        let looseSocketURL = URL(fileURLWithPath: "/tmp/os-cli-loose-\(String(UUID().uuidString.prefix(8))).sock")
        defer { _ = Darwin.unlink(looseSocketURL.path) }
        let looseServer = OpenStageCLISocketServer(socketURL: looseSocketURL)
        defer { looseServer.stopListening() }
        try looseServer.startListening { _ in .success(message: "ok") }
        #expect(Darwin.chmod(looseSocketURL.path, 0o644) == 0)
        do {
            _ = try await OpenStageCLIClient(socketURL: looseSocketURL).sendAsync(OpenStageCLIRequest(arguments: ["status"]))
            Issue.record("Expected 0644 loose-permission socket to be rejected")
        } catch let error as OpenStageCLIError {
            if case .insecureSocket = error {} else {
                Issue.record("Expected .insecureSocket for 0644 socket, got \(error)")
            }
        }

        // 3. P3-1: OpenStageCLISocketServer deinit unlinks socket and stops listener cleanly
        let deinitSocketURL = URL(fileURLWithPath: "/tmp/os-cli-deinit-\(String(UUID().uuidString.prefix(8))).sock")
        defer { _ = Darwin.unlink(deinitSocketURL.path) }
        do {
            var ephemeralServer: OpenStageCLISocketServer? = OpenStageCLISocketServer(socketURL: deinitSocketURL)
            try ephemeralServer?.startListening { _ in .success(message: "ok") }
            #expect(FileManager.default.fileExists(atPath: deinitSocketURL.path) == true)
            ephemeralServer = nil
            _ = ephemeralServer
        }
        #expect(FileManager.default.fileExists(atPath: deinitSocketURL.path) == false)
    }

    @Test("P3-2: CLI preset apply enforces curfew and assigns strictly on the single resolved focused Stage in multi-monitor setups")
    func cliPresetApplyConsistentMultiMonitorTargetStage() async throws {
        let harness = AgentFTestHarness(enableCLISocketServer: true)
        defer { harness.cleanup() }
        await harness.container.start()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMonitor = try #require(monitors.first(where: { $0.isMain }))
        let extMonitor = try #require(monitors.first(where: { !$0.isBuiltIn }))

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(
            name: "Secondary Monitor Stage",
            mode: .native,
            primaryDisplayKey: extMonitor.stableKey,
            switchToNewStage: false
        )

        // Pin Stage 1 on main monitor, Stage 2 on external monitor, and place a focused window on Stage 2
        _ = try await harness.container.stageManager.switchToStage(stage1.id, scope: .display(mainMonitor.stableKey))
        _ = try await harness.container.stageManager.switchToStage(stage2.id, scope: .display(extMonitor.stableKey))
        _ = try await harness.container.stageManager.switchToStage(stage1.id, scope: .display(mainMonitor.stableKey))

        let extPID: pid_t = 4242
        let extWinID = WindowID(9001)
        harness.base.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: extPID,
                bundleIdentifier: "com.apple.Terminal",
                localizedName: "Terminal",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.base.axClient.setWindows([
            AXWindowSnapshot(
                windowID: extWinID,
                pid: extPID,
                title: "External Shell",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: extMonitor.frame.minX + 100, y: extMonitor.frame.minY + 100, width: 800, height: 600),
                isMain: true,
                isFocused: true
            )
        ], for: extPID)
        await harness.container.windowTracker.refreshAll()
        _ = try await harness.container.stageManager.assignWindow(extWinID, toStageID: stage2.id)

        // Confirm multi-monitor split: activeStageID == stage1.id while focusedTargetStage()?.id == stage2.id
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(harness.container.focusedTargetStage()?.id == stage2.id)

        let customPreset = BentoPreset(
            name: "MultiMon Split",
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(customPreset, persist: true)
        let originalStage1Assignment = harness.container.tabbedPresetStore.assignedPresetID(for: stage1.id)

        let client = OpenStageCLIClient(socketURL: harness.container.cliSocketURL)

        // Part A: Shield ONLY Stage 2 (focusedTargetStage) -> preset apply MUST block with exit code 3
        await harness.container.dailyRhythmManager.startDeepWorkShield(
            durationMinutes: 30,
            shieldedStageIDs: [stage2.id.rawValue]
        )
        let blockedPreset = try await client.sendAsync(OpenStageCLIRequest(arguments: ["preset", "apply", "MultiMon Split"]))
        #expect(blockedPreset.ok == false)
        #expect(blockedPreset.exitCode == 3)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage2.id) != customPreset.id)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage1.id) == originalStage1Assignment)

        // Part B: Stop shield -> preset apply MUST assign ONLY to Stage 2 (focusedTargetStage) and NOT mutate Stage 1
        await harness.container.dailyRhythmManager.stopDeepWorkShield(completedNaturally: false)
        let appliedPreset = try await client.sendAsync(OpenStageCLIRequest(arguments: ["preset", "apply", "MultiMon Split"]))
        #expect(appliedPreset.ok == true)
        #expect(appliedPreset.exitCode == 0)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage2.id) == customPreset.id)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage1.id) == originalStage1Assignment)
    }
}
