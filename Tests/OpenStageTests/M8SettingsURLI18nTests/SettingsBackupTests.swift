@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import Testing

@Suite("M8 SettingsBackup & SettingsBackupCoordinator")
@MainActor
struct SettingsBackupTests {
    @Test("SettingsBackupService round-trips full SettingsBackupDocument and sanitizes keys")
    func serviceRoundTripAndSanitization() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageBackupSvc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let service = SettingsBackupService()
        let backupURL = dir.appendingPathComponent("backup.json")

        let doc = SettingsBackupDocument(
            schemaVersion: SettingsBackupDocument.currentSchemaVersion,
            exportedAt: Date(timeIntervalSince1970: 1_750_000_000),
            appVersion: " 1.2.3 ",
            generalPreferences: GeneralPreferencesRecord(
                defaultWindowMode: .bentoBox,
                launchAtLogin: true,
                languageOverride: "zh-Hans",
                showMenuBarIcon: false,
                autoCheckUpdates: false,
                trackpadGesturesEnabled: false,
                stagesBarConfig: StagesBarConfigRecord(edgeRawValue: "right", hotEdgeThickness: 10),
                switcherConfig: SwitcherConfigRecord(layoutModeRawValue: "list", gridColumns: 3, interceptSystemSwitcherHotKeys: true),
                tilingConfig: TilingConfigRecord(resizeDelta: 0.08, minLeafSize: 160, snapGap: 8),
                springConfig: SpringConfigRecord(enabled: true, stiffness: 420, dampingRatio: 0.92, convergenceThreshold: 0.5),
                workspaceRestoreConfig: WorkspaceRestoreConfigRecord(restoreBrowserTabs: false, launchMissingApps: false, defaultMissingDisplayPolicy: .holdInDisplayHoldingStage),
                aiPrivacyConfig: AIPrivacyConfigRecord(redactWindowTitles: true, maxWindows: 40, maxTitleLength: 64, includeMinimizedWindows: false),
                displayModeOverrides: ["disp-1": .tabbedLayout],
                sharedStageBundleIDs: ["com.1password.1password"]
            ),
            monitorNicknames: [" disp-1 ": " Primary Studio ", "": "Ignored", "disp-2": "   "],
            displaySpacingDefault: DisplaySpacingRuleRecord(
                outerInsets: DisplayEdgeInsetsRecord(top: 4, left: 6, bottom: 4, right: 6),
                innerGap: 10
            ),
            displaySpacingOverrides: ["disp-1": DisplaySpacingRuleRecord(outerInsets: DisplayEdgeInsetsRecord(top: 12), innerGap: 14)],
            shortcutPresetID: "rectangleCompatible",
            shortcutBindings: [ShortcutBindingRecord(actionRawValue: "snapLeftHalf", keyCode: 123, modifiersRawValue: 6, isEnabled: true)],
            gestureBindings: [TrackpadGestureBindingRecord(gestureRawValue: "threeFingerSwipeLeft", actionRawValue: "nextStage", isEnabled: true)],
            superkeyPreset: "hyper",
            superkeyEnabled: true
        )

        try service.export(document: doc, to: backupURL)
        let imported = try service.importDocument(from: backupURL)

        #expect(imported.appVersion == "1.2.3")
        #expect(imported.monitorNicknames == ["disp-1": "Primary Studio"])
        #expect(imported.generalPreferences.defaultWindowMode == .bentoBox)
        #expect(imported.generalPreferences.languageOverride == "zh-Hans")
        #expect(imported.generalPreferences.switcherConfig.interceptSystemSwitcherHotKeys == true)
        #expect(imported.displaySpacingDefault.innerGap == 10)
        #expect(imported.shortcutPresetID == "rectangleCompatible")
    }

    @Test("SettingsBackupService rejects corrupt JSON, unsupported future schema, secret leakage, and ephemeral files")
    func serviceRejectsInvalidAndInsecureInputs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageBackupInvalid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let service = SettingsBackupService()

        // 1. Corrupt JSON
        let corruptURL = dir.appendingPathComponent("corrupt.json")
        try Data("{not valid json".utf8).write(to: corruptURL)
        #expect(throws: SettingsBackupError.self) {
            _ = try service.importDocument(from: corruptURL)
        }

        // 2. Unsupported future schemaVersion
        let futureURL = dir.appendingPathComponent("future.json")
        let futureJSON = """
        {
          "schemaVersion": 999,
          "appVersion": "9.0.0"
        }
        """
        try Data(futureJSON.utf8).write(to: futureURL)
        #expect(throws: SettingsBackupError.unsupportedSchemaVersion(found: 999, maxSupported: SettingsBackupDocument.currentSchemaVersion)) {
            _ = try service.importDocument(from: futureURL)
        }

        // 3. Secret leakage rejection (apiKey / access_token)
        let secretURL = dir.appendingPathComponent("secret.json")
        let secretJSON = """
        {
          "schemaVersion": 1,
          "appVersion": "1.0.0",
          "apiKey": "sk-should-never-be-exported"
        }
        """
        try Data(secretJSON.utf8).write(to: secretURL)
        #expect(throws: SettingsBackupError.secretLeakageDetected(field: "apiKey")) {
            _ = try service.importDocument(from: secretURL)
        }

        // 4. Ephemeral runtime file rejection
        for filename in SettingsBackupService.ephemeralRuntimeFilenames {
            let ephemeralURL = dir.appendingPathComponent(filename)
            #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: filename)) {
                try service.export(document: SettingsBackupDocument(), to: ephemeralURL)
            }
            #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: filename)) {
                _ = try service.importDocument(from: ephemeralURL)
            }
        }
    }

    @Test("SettingsBackupCoordinator snapshots & restores all live stores while excluding Keychain API keys and ephemeral files")
    func coordinatorFullRoundTripWithoutSecretLeakage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let sentinelAPIKey = "sk-test-secret-do-not-export-987654"

        // Configure diverse settings & save Keychain API key
        vm.selectAIProvider(.openAI)
        vm.aiModelInput = "gpt-4.1"
        vm.saveAIProviderConfig()
        vm.saveAIAPIKey(sentinelAPIKey)
        #expect(vm.hasStoredAPIKey == true)

        vm.setMonitorNickname("Desk Main", forStableKey: "disp-main-101")
        vm.setDefaultDisplaySpacing(
            DisplaySpacingRule(outerInsets: DisplayEdgeInsets(top: 8, left: 8, bottom: 8, right: 8), innerGap: 12)
        )
        vm.setDefaultWindowMode(.bentoBox)
        vm.setLanguageOverride(.simplifiedChinese)
        vm.setSwitcherInterceptionEnabled(true)
        vm.createCustomBentoPreset(name: "Coding Trio")
        vm.upsertRoutingRule(AppRoutingRule(bundleIdentifier: "com.apple.dt.Xcode", targetStageName: "Stage 1", preferredMode: .bentoBox))
        vm.upsertUserAction(UserActionRecord(name: "Open Terminal", kind: .openApplication, target: "com.apple.Terminal"))
        vm.upsertAIPrompt(AIPromptTemplateRecord(name: "Focus Layout", userPrompt: "Tile @stage cleanly"))
        let savedSetup = SavedSetupRecord(
            name: "Daily Rig",
            stages: [SavedSetupStageRecord(name: "Coding", mode: .bentoBox)]
        )
        try harness.container.savedSetupLibrary.save(savedSetup)

        let backupURL = harness.rootURL.appendingPathComponent("exported-settings.json")
        let exported = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        #expect(exported.monitorNicknames["disp-main-101"] == "Desk Main")

        // Verify exported JSON contains ZERO Keychain API keys or ephemeral filenames
        let rawBackupText = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawBackupText.contains(sentinelAPIKey))
        #expect(!rawBackupText.contains("apiKey"))
        #expect(!rawBackupText.contains("stage-store.journal.json"))
        #expect(!rawBackupText.contains("window-stash.journal.json"))

        // Mutate/reset live stores
        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == nil)
        #expect(harness.container.preferencesStore.defaultWindowMode == .native)
        #expect(harness.container.preferencesStore.languageOverride == .system)

        // Import backup and verify all live stores & preferences restore while Keychain stays intact
        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Desk Main")
        #expect(harness.container.displaySpacingConfig.defaultRule().innerGap == 12)
        #expect(harness.container.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(harness.container.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == true)
        #expect(harness.container.tabbedPresetStore.allPresets().contains { $0.name == "Coding Trio" })
        #expect(harness.container.appRoutingRuleStore.allRules().contains { $0.bundleIdentifier == "com.apple.dt.xcode" })
        #expect(harness.container.userActionLibrary.allActions().contains { $0.name == "Open Terminal" })
        #expect(harness.container.aiPromptLibrary.allPrompts().contains { $0.name == "Focus Layout" })
        #expect(harness.container.savedSetupLibrary.setup(id: savedSetup.id)?.name == "Daily Rig")
        #expect(try harness.container.byoAITransport.loadAPIKey(for: .openAI) == sentinelAPIKey)
    }

    @Test("AppRoutingRule priority, role, and subrole round-trip identically through SettingsBackupCoordinator")
    func appRoutingRuleExtraFieldsRoundTrip() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let ruleID = UUID()
        let richRule = AppRoutingRule(
            id: ruleID,
            bundleIdentifier: "com.apple.Safari",
            titleRegex: "^Docs",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 42,
            targetStageName: "Stage 1",
            preferredMode: .bentoBox,
            preferredDisplayKey: "disp-main-101",
            isEnabled: true
        )
        try harness.container.appRoutingRuleStore.upsertRule(richRule, persist: true)

        let backupURL = harness.rootURL.appendingPathComponent("routing-extras-backup.json")
        let exported = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        #expect(exported.appRoutingRuleExtras?.first(where: { $0.ruleID == ruleID })?.priority == 42)
        #expect(exported.appRoutingRuleExtras?.first(where: { $0.ruleID == ruleID })?.role == "AXWindow")
        #expect(exported.appRoutingRuleExtras?.first(where: { $0.ruleID == ruleID })?.subrole == "AXStandardWindow")

        // Delete live rule before restoring
        #expect(try harness.container.appRoutingRuleStore.deleteRule(id: ruleID, persist: true) == true)
        #expect(harness.container.appRoutingRuleStore.rule(id: ruleID) == nil)

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        let restored = try #require(harness.container.appRoutingRuleStore.rule(id: ruleID))
        #expect(restored.priority == 42)
        #expect(restored.role == "AXWindow")
        #expect(restored.subrole == "AXStandardWindow")
        #expect(restored.titleRegex == "^Docs")
        #expect(restored.targetStageName == "Stage 1")
        #expect(restored.preferredMode == .bentoBox)
        #expect(restored.preferredDisplayKey == "disp-main-101")
    }

    @Test("SettingsBackupCoordinator.importBackup rejects invalid regex, AI URL, SnapWheel, UserAction, and Bento presets without mutating live stores")
    func importBackupRejectsInvalidSubRecordsAtomically() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        vm.setMonitorNickname("Original Studio", forStableKey: "disp-main-101")
        vm.setDefaultWindowMode(.bentoBox)
        vm.setLanguageOverride(.english)
        let baselineRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Terminal",
            titleRegex: "^Shell",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 10,
            targetStageName: "Stage 1"
        )
        try harness.container.appRoutingRuleStore.upsertRule(baselineRule, persist: true)
        let persistedBaselineRules = harness.container.appRoutingRuleStore.allRules()
        let baselineSetup = SavedSetupRecord(name: "Baseline Rig", stages: [SavedSetupStageRecord(name: "Main")])
        try harness.container.savedSetupLibrary.save(baselineSetup)

        let baselineDoc = harness.container.settingsBackupCoordinator.makeBackupDocument(appVersion: "1.0.0")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Case A: Invalid routing titleRegex ("[unclosed") + attempted mutations
        var invalidRegexDoc = baselineDoc
        invalidRegexDoc.generalPreferences.defaultWindowMode = .tabbedLayout
        invalidRegexDoc.monitorNicknames["disp-main-101"] = "HACKED_REGEX"
        invalidRegexDoc.appRoutingRules = AppRoutingRulesRecord(
            routingRules: [
                AppRoutingRuleRecord(
                    bundleIdentifier: "com.apple.Safari",
                    titleRegex: "[unclosed",
                    targetStageName: "Stage 1",
                    isEnabled: true
                )
            ]
        )
        let invalidRegexURL = harness.rootURL.appendingPathComponent("invalid-regex.json")
        try encoder.encode(invalidRegexDoc).write(to: invalidRegexURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: invalidRegexURL)
        }

        // Case B: Invalid AI endpoint URL + attempted mutations
        var invalidURLDoc = baselineDoc
        invalidURLDoc.generalPreferences.defaultWindowMode = .native
        invalidURLDoc.monitorNicknames["disp-main-101"] = "HACKED_AI_URL"
        invalidURLDoc.aiPrompts = AIPromptsRecord(
            activeProvider: .openAICompatible,
            endpointURLString: "not a valid url",
            modelIdentifier: "local-model",
            prompts: AIPromptLibrary.builtInPrompts
        )
        let invalidAIURL = harness.rootURL.appendingPathComponent("invalid-ai-url.json")
        try encoder.encode(invalidURLDoc).write(to: invalidAIURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: invalidAIURL)
        }

        // Case C: Invalid SnapWheel radii + attempted mutations
        var invalidSnapWheelDoc = baselineDoc
        invalidSnapWheelDoc.monitorNicknames["disp-main-101"] = "HACKED_WHEEL"
        invalidSnapWheelDoc.snapWheelConfig = SnapWheelConfigRecord(
            innerRingRadius: 12.0,
            outerRingRadius: 160.0,
            antiMisfireDwellMilliseconds: 90,
            sectors: []
        )
        let invalidWheelURL = harness.rootURL.appendingPathComponent("invalid-wheel.json")
        try encoder.encode(invalidSnapWheelDoc).write(to: invalidWheelURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: invalidWheelURL)
        }

        // Case D: Routing rule missing destination (rejected by coordinator validation before any mutation)
        var missingDestDoc = baselineDoc
        missingDestDoc.monitorNicknames["disp-main-101"] = "HACKED_ROUTING_DEST"
        missingDestDoc.appRoutingRules = AppRoutingRulesRecord(
            routingRules: [
                AppRoutingRuleRecord(
                    bundleIdentifier: "com.apple.Safari",
                    titleRegex: "^Docs",
                    isEnabled: true
                )
            ]
        )
        let missingDestURL = harness.rootURL.appendingPathComponent("missing-dest.json")
        try encoder.encode(missingDestDoc).write(to: missingDestURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: missingDestURL)
        }

        // Case E: Invalid UserAction (unknown shortcut identifier) + Invalid Bento split ratio
        var invalidActionDoc = baselineDoc
        invalidActionDoc.monitorNicknames["disp-main-101"] = "HACKED_ACTION"
        invalidActionDoc.userActions = UserActionsRecord(
            actions: [
                UserActionRecord(
                    name: "Bad Shortcut",
                    kind: .shortcut,
                    target: "doesNotExistAction",
                    shortcutIdentifier: "doesNotExistAction"
                )
            ]
        )
        let invalidActionURL = harness.rootURL.appendingPathComponent("invalid-action.json")
        try encoder.encode(invalidActionDoc).write(to: invalidActionURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: invalidActionURL)
        }

        var invalidBentoDoc = baselineDoc
        invalidBentoDoc.monitorNicknames["disp-main-101"] = "HACKED_BENTO"
        invalidBentoDoc.tabbedPresets = TabbedPresetStoreRecord(
            presets: [
                BentoPresetRecord(
                    name: "Invalid Split",
                    rootNode: .split(
                        axis: .horizontal,
                        ratio: 1.5,
                        first: .pane(id: UUID(), title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                        second: .pane(id: UUID(), title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
                    )
                )
            ]
        )
        let invalidBentoURL = harness.rootURL.appendingPathComponent("invalid-bento.json")
        try encoder.encode(invalidBentoDoc).write(to: invalidBentoURL)
        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: invalidBentoURL)
        }

        // Assert ALL live stores remained 100% untouched after every rejected import
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Original Studio")
        #expect(harness.container.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(harness.container.preferencesStore.languageOverride == .english)
        #expect(harness.container.appRoutingRuleStore.allRules() == persistedBaselineRules)
        #expect(harness.container.savedSetupLibrary.setup(id: baselineSetup.id)?.name == "Baseline Rig")
    }

    @Test("SettingsBackupService importDocument and importOrQuarantine reject hyphenated, prefixed, and sk- secret tokens")
    func hardenedSecretDetectionInImportAndQuarantine() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageHardenedSecrets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let service = SettingsBackupService()

        let forbiddenKeys = [
            "x-api-key",
            "api-key",
            "openAI_api_key",
            "claudeApiKey",
            "refresh-token",
            "client_secret",
            "user_password",
            "proxy_authorization"
        ]
        for (idx, key) in forbiddenKeys.enumerated() {
            let fileURL = dir.appendingPathComponent("secret-key-\(idx).json")
            let payload = """
            {
              "schemaVersion": 1,
              "appVersion": "1.0.0",
              "nested": {
                "\(key)": "non-empty-credential"
              }
            }
            """
            try Data(payload.utf8).write(to: fileURL)
            #expect(throws: SettingsBackupError.secretLeakageDetected(field: key)) {
                _ = try service.importDocument(from: fileURL)
            }
            #expect(throws: SettingsBackupError.secretLeakageDetected(field: key)) {
                _ = try service.importOrQuarantine(from: fileURL)
            }
        }

        // Raw sk-... / sk-ant-... credential values in non-secret fields are also rejected
        let tokenURL = dir.appendingPathComponent("raw-sk-token.json")
        let tokenPayload = """
        {
          "schemaVersion": 1,
          "appVersion": "1.0.0",
          "monitorNicknames": {
            "disp-1": "sk-ant-1234567890abcdef"
          }
        }
        """
        try Data(tokenPayload.utf8).write(to: tokenURL)
        #expect(throws: SettingsBackupError.secretLeakageDetected(field: "disp-1")) {
            _ = try service.importDocument(from: tokenURL)
        }
        #expect(throws: SettingsBackupError.secretLeakageDetected(field: "disp-1")) {
            _ = try service.importOrQuarantine(from: tokenURL)
        }

        // Normal text containing hyphens/underscores without sk- tokens passes cleanly
        let cleanURL = dir.appendingPathComponent("clean-doc.json")
        let cleanDoc = SettingsBackupDocument(
            appVersion: "1.0.0",
            monitorNicknames: ["disp-1": "Desk-Monitor_task-layout-identifier"]
        )
        try service.export(document: cleanDoc, to: cleanURL)
        let imported = try service.importDocument(from: cleanURL)
        #expect(imported.monitorNicknames["disp-1"] == "Desk-Monitor_task-layout-identifier")
    }
}
