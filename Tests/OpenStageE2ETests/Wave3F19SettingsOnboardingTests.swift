import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import Foundation
import Testing

@Suite("Wave 3 F19: 14 Settings Panels, SettingsBackup, URL Routes, Onboarding & i18n", .serialized)
@MainActor
struct Wave3F19SettingsOnboardingTests {

    // MARK: - Helpers

    private static let forbiddenCommercialTerms: [String] = [
        "Paddle",
        "StoreKit",
        "LicenseKey",
        "license_key",
        "Paywall",
        "ReceiptValidation",
        "ReceiptValidator",
        "SubscriptionManager",
        "activateLicense",
        "accountLogin",
        "DRM"
    ]

    private static func waitUntil(
        timeout: Duration = .seconds(5),
        interval: Duration = .milliseconds(15),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: interval)
        }
        return condition()
    }

    // MARK: - Tier 1: Happy Path (T1-F19-01 .. T1-F19-06)

    @Test("T1-F19-01: All 12 SettingsPanelID panels render in SettingsWindowController and UpdateSupport has zero licensing/DRM controls")
    func allFourteenSettingsPanelsAndCleanRoomUpdateSupport() async throws {
        #expect(SettingsPanelID.allCases.count == 12)
        #expect(SettingsPanelRoute.allCases.count == 15)
        #expect(Set(SettingsPanelID.allCases.map(\.rawValue)) == Set(SettingsPanelRoute.allCases.map { AppContainer.mapSettingsPanelRoute($0).rawValue }))

        let harness = E2EM8AppHarness(prefix: "t1f1901")
        defer { harness.teardown() }
        await harness.start()

        let controller = harness.settingsWindowController
        #expect(controller.orderPanelsOnScreen == false)
        #expect(controller.forceVisualEffectFallback == true)

        var presentedCount = 0
        for panel in SettingsPanelID.allCases {
            let window = controller.show(panel: panel)
            #expect(controller.isPresented == true)
            #expect(harness.settingsViewModel.selectedPanel == panel)
            #expect(window.contentView != nil)

            let enTitle = panel.title(
                language: .english,
                searchDirectories: harness.localizationSearchDirectories
            )
            let enSubtitle = panel.subtitle(
                language: .english,
                searchDirectories: harness.localizationSearchDirectories
            )
            #expect(!enTitle.isEmpty && enTitle != panel.localizationKey)
            #expect(!enSubtitle.isEmpty && enSubtitle != panel.subtitleLocalizationKey)
            presentedCount += 1
        }
        #expect(presentedCount == 12)

        // UpdateSupport diagnostics & clean-room verification
        _ = controller.show(panel: .updateSupport)
        #expect(harness.settingsViewModel.selectedPanel == .updateSupport)
        harness.settingsViewModel.refreshDiagnostics()

        let diagnosticsURL = harness.workspace.rootURL.appendingPathComponent("t1f1901-diagnostics.json")
        #expect(harness.settingsViewModel.exportDiagnosticsReport(to: diagnosticsURL) == true)
        let diagnosticsText = try String(contentsOf: diagnosticsURL, encoding: .utf8)
        #expect(diagnosticsText.contains("accessibilityStatus"))
        #expect(diagnosticsText.contains("stashMethod"))

        let updateSupportSourceURL = harness.repositoryRootURL()
            .appendingPathComponent("Sources/OpenStage/UI/Settings/Panels/UpdateSupportSettingsPanel.swift")
        let updateSupportSource = try String(contentsOf: updateSupportSourceURL, encoding: .utf8)

        for term in Self.forbiddenCommercialTerms {
            #expect(!diagnosticsText.localizedCaseInsensitiveContains(term))
            #expect(!updateSupportSource.localizedCaseInsensitiveContains(term))
        }

        controller.close()
        #expect(controller.isPresented == false)
    }

    @Test("T1-F19-02: SettingsBackup export/import round-trips full configuration across all stores without Keychain secret leakage")
    func settingsBackupExportImportRoundTrip() async throws {
        let sourceHarness = E2EM8AppHarness(prefix: "t1f1902-src")
        defer { sourceHarness.teardown() }
        await sourceHarness.start()

        let vm = sourceHarness.settingsViewModel
        let primaryDisplayKey = try #require(
            sourceHarness.container.monitorManager.connectedMonitors().first?.stableKey
        )

        // Populate general preferences, tiling, spring, switcher, stages bar, and launch at login
        vm.setLaunchAtLogin(true)
        vm.setDefaultWindowMode(.bentoBox)
        vm.setLanguageOverride(.simplifiedChinese)
        vm.setShowMenuBarIcon(false)
        vm.preferencesStore.autoCheckUpdates = false
        vm.setSwitcherInterceptionEnabled(true)
        vm.preferencesStore.tilingResizeDelta = 0.08
        vm.preferencesStore.springStiffness = 420
        vm.updateStagesBarConfiguration(StagesBarConfiguration(edge: .right, hotEdgeThickness: 10))

        // Populate stages/savedSetups, Bento presets, SnapWheel, routing rules, user actions, prompts, nicknames
        vm.setMonitorNickname("Primary Studio", forStableKey: primaryDisplayKey)
        vm.setDefaultDisplaySpacing(
            DisplaySpacingRule(
                outerInsets: DisplayEdgeInsets(top: 6, left: 8, bottom: 6, right: 8),
                innerGap: 12
            )
        )
        vm.applyBuiltInShortcutPreset(.rectangleCompatible)
        vm.createCustomBentoPreset(name: "Trio Studio")
        vm.updateSnapWheelSettings(
            enableHaptics: false,
            innerRingRadius: 68,
            outerRingRadius: 156,
            antiMisfireDwellMs: 140
        )

        let routingRule = AppRoutingRule(
            bundleIdentifier: "com.apple.dt.Xcode",
            titleRegex: "^Workspace",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            priority: 25,
            targetStageName: "Stage 1",
            preferredMode: .bentoBox,
            preferredDisplayKey: primaryDisplayKey,
            isEnabled: true
        )
        vm.upsertRoutingRule(routingRule)
        vm.setSharedBundleIDs(["com.apple.Notes"])
        vm.setFloatingBundleIDs(["com.apple.calculator"])

        let userAction = UserActionRecord(
            name: "Quick Tile",
            kind: .shortcut,
            target: "retileStage",
            shortcutIdentifier: "retileStage"
        )
        vm.upsertUserAction(userAction)

        vm.selectAIProvider(.openAI)
        vm.aiModelInput = "gpt-4.1"
        vm.saveAIProviderConfig()
        vm.upsertAIPrompt(AIPromptTemplateRecord(name: "Clean Research", userPrompt: "Arrange @stage cleanly"))
        vm.saveAIAPIKey("sk-secret-123")
        #expect(vm.hasStoredAPIKey == true)
        #expect(try sourceHarness.byoAITransport.loadAPIKey(for: .openAI) == "sk-secret-123")

        let savedSetup = SavedSetupRecord(
            name: "Daily Rig",
            stages: [
                SavedSetupStageRecord(name: "Coding", mode: .bentoBox, displayKey: primaryDisplayKey),
                SavedSetupStageRecord(name: "Docs", mode: .tabbedLayout, displayKey: primaryDisplayKey)
            ],
            missingDisplayPolicy: .holdInDisplayHoldingStage
        )
        try sourceHarness.container.savedSetupLibrary.save(savedSetup)

        // Export archive
        let backupURL = sourceHarness.workspace.rootURL.appendingPathComponent("export.openstagebackup")
        let exported = try sourceHarness.backupCoordinator.exportBackup(to: backupURL)
        #expect(exported.schemaVersion == SettingsBackupDocument.currentSchemaVersion)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))

        let rawBackupJSON = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawBackupJSON.contains("sk-secret-123"))
        #expect(!rawBackupJSON.contains("apiKey"))

        // Verify resetAllSettingsToDefaults resets core stores without wiping Keychain
        try sourceHarness.backupCoordinator.resetAllSettingsToDefaults()
        #expect(sourceHarness.preferencesStore.defaultWindowMode == .native)
        #expect(sourceHarness.preferencesStore.languageOverride == .system)
        #expect(sourceHarness.container.monitorNicknameStore.nickname(forStableKey: primaryDisplayKey) == nil)
        #expect(try sourceHarness.byoAITransport.loadAPIKey(for: .openAI) == "sk-secret-123")

        // Import into a clean second E2EM8AppHarness to guarantee complete cross-instance restoration
        let targetHarness = E2EM8AppHarness(prefix: "t1f1902-dst")
        defer { targetHarness.teardown() }
        await targetHarness.start()

        #expect(targetHarness.preferencesStore.defaultWindowMode == .native)
        #expect(targetHarness.container.monitorNicknameStore.nickname(forStableKey: primaryDisplayKey) == nil)
        #expect(targetHarness.container.savedSetupLibrary.setup(id: savedSetup.id) == nil)

        let imported = try targetHarness.backupCoordinator.importBackup(from: backupURL)
        #expect(imported.schemaVersion == exported.schemaVersion)
        #expect(imported.monitorNicknames == exported.monitorNicknames)
        #expect(imported.generalPreferences == exported.generalPreferences)
        #expect(imported.displaySpacingDefault == exported.displaySpacingDefault)
        #expect(imported.shortcutPresetID == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)

        #expect(targetHarness.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(targetHarness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(targetHarness.preferencesStore.showMenuBarIcon == false)
        #expect(targetHarness.preferencesStore.autoCheckUpdates == false)
        #expect(targetHarness.preferencesStore.switcherInterceptionEnabled == true)
        #expect(targetHarness.preferencesStore.tilingResizeDelta == 0.08)
        #expect(targetHarness.preferencesStore.springStiffness == 420)
        #expect(targetHarness.preferencesStore.stagesBarConfiguration.edge == .right)
        #expect(targetHarness.container.monitorNicknameStore.nickname(forStableKey: primaryDisplayKey) == "Primary Studio")
        #expect(targetHarness.container.displaySpacingConfig.defaultRule().innerGap == 12)
        #expect(targetHarness.container.snapWheelConfigStore.configuration.enableHaptics == false)
        #expect(targetHarness.container.snapWheelConfigStore.configuration.innerRingRadius == 68)
        #expect(targetHarness.container.snapWheelConfigStore.configuration.outerRingRadius == 156)
        #expect(targetHarness.container.snapWheelConfigStore.configuration.antiMisfireDwellMilliseconds == 140)
        #expect(targetHarness.container.tabbedPresetStore.allPresets().contains { $0.name == "Trio Studio" })
        #expect(targetHarness.container.stageWindowPolicy.sharedBundleIDs() == ["com.apple.notes"])
        #expect(targetHarness.container.appRoutingRuleStore.floatingBundleIDs() == ["com.apple.calculator"])

        let restoredRule = try #require(
            targetHarness.container.appRoutingRuleStore.allRules().first { $0.id == routingRule.id }
        )
        #expect(restoredRule.bundleIdentifier == "com.apple.dt.xcode")
        #expect(restoredRule.titleRegex == "^Workspace")
        #expect(restoredRule.role == "AXWindow")
        #expect(restoredRule.subrole == "AXStandardWindow")
        #expect(restoredRule.priority == 25)
        #expect(restoredRule.preferredMode == .bentoBox)

        #expect(targetHarness.container.userActionLibrary.allActions().contains { $0.id == userAction.id && $0.name == "Quick Tile" })
        #expect(targetHarness.container.aiPromptLibrary.allPrompts().contains { $0.name == "Clean Research" })
        #expect(targetHarness.container.aiPromptLibrary.providerSettings().modelIdentifier == "gpt-4.1")
        #expect(targetHarness.container.savedSetupLibrary.setup(id: savedSetup.id)?.stages.map(\.name) == ["Coding", "Docs"])
        #expect(targetHarness.container.shortcutPresetStore.loadActivePreset().id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(try targetHarness.byoAITransport.loadAPIKey(for: .openAI) == nil)
    }

    @Test("T1-F19-03: URLSchemeRouter parses all route groups deterministically and AppContainer executes live handlers")
    func urlSchemeRouterFullRouteGroupsAndLiveDispatch() async throws {
        // Part A: Spy verification across every route group
        let router = URLSchemeRouter()
        let spy = FakeURLRouteHandler()
        let sampleUUID = UUID()
        let encodedSamplePath = "/tmp/sample.openstagebackup"

        let spyCases: [(String, OpenStageRoute)] = [
            ("openstage://settings/shortcuts", .openSettings(panel: .shortcuts)),
            ("openstage://stage/switch?id=\(sampleUUID.uuidString)", .switchStage(.id(sampleUUID))),
            ("openstage://stage/next", .switchStage(.next)),
            ("openstage://stage/previous", .switchStage(.previous)),
            ("openstage://stage/create?name=Coding&mode=bentoBox", .createStage(name: "Coding", mode: .bentoBox)),
            ("openstage://workspace/restore?name=Desk", .restoreWorkspace(id: nil, name: "Desk")),
            ("openstage://workspace/save?name=Desk", .saveWorkspace(name: "Desk")),
            ("openstage://action/run?name=RunBuild", .runUserAction(id: nil, name: "RunBuild")),
            ("openstage://ai-staging/open?prompt=Focus", .openAIStaging(prompt: "Focus")),
            ("openstage://snap-wheel/show", .showSnapWheel),
            ("openstage://switcher/show?scope=app", .showSwitcher(appOnly: true)),
            ("openstage://onboarding", .openOnboarding),
            ("openstage://permissions/accessibility", .openPermissions(kind: .accessibility)),
            ("openstage://backup/export", .exportBackup),
            ("openstage://backup/import?path=\(encodedSamplePath)", .importBackup(path: encodedSamplePath))
        ]

        for (rawURL, expectedRoute) in spyCases {
            let url = try #require(URL(string: rawURL))
            let parsed = try router.route(url, using: spy)
            #expect(parsed == expectedRoute)
        }
        #expect(spy.handledRoutes == spyCases.map(\.1))

        // Part B: End-to-end AppContainer.handleIncomingURL(_:) execution with async Task observation
        let harness = E2EM8AppHarness(prefix: "t1f1903")
        defer { harness.teardown() }
        await harness.start()

        let initialStageID = try #require(harness.container.stageManager.activeStageID)
        let action = UserActionRecord(
            name: "ToggleBarURLAction",
            kind: .shortcut,
            target: "toggleStagesBar",
            shortcutIdentifier: "toggleStagesBar"
        )
        try harness.container.userActionLibrary.upsertAction(action, persist: true)

        // 1. settings/<panel>
        #expect(harness.handleIncomingURL("openstage://settings/tiling") == true)
        #expect(harness.container.lastHandledRoute == .openSettings(panel: .tiling))
        #expect(harness.settingsWindowController.isPresented == true)
        #expect(harness.settingsViewModel.selectedPanel == .tiling)

        // 2. stage/create, switch, next, previous
        #expect(harness.handleIncomingURL("openstage://stage/create?name=Design&mode=bentoBox") == true)
        let createdDesign = await Self.waitUntil {
            guard let created = harness.container.stageManager.stages.first(where: { $0.name == "Design" && $0.mode == .bentoBox }) else {
                return false
            }
            return harness.container.stageManager.activeStageID == created.id
        }
        #expect(createdDesign == true)
        let designStageID = try #require(harness.container.stageManager.stages.first { $0.name == "Design" }?.id)
        #expect(harness.container.stageManager.activeStageID == designStageID)

        #expect(harness.handleIncomingURL("openstage://stage/switch?id=\(initialStageID.rawValue.uuidString)") == true)
        let switchedInitial = await Self.waitUntil {
            harness.container.stageManager.activeStageID == initialStageID
        }
        #expect(switchedInitial == true)

        #expect(harness.handleIncomingURL("openstage://stage/next") == true)
        let switchedNext = await Self.waitUntil {
            harness.container.stageManager.activeStageID == designStageID
        }
        #expect(switchedNext == true)

        #expect(harness.handleIncomingURL("openstage://stage/previous") == true)
        let switchedPrev = await Self.waitUntil {
            harness.container.stageManager.activeStageID == initialStageID
        }
        #expect(switchedPrev == true)

        // 3. workspace/save & workspace/restore
        #expect(harness.handleIncomingURL("openstage://workspace/save?name=RouteSaved") == true)
        let savedWorkspaceReady = await Self.waitUntil {
            harness.container.savedSetupLibrary.setup(named: "RouteSaved") != nil
        }
        #expect(savedWorkspaceReady == true)

        #expect(harness.handleIncomingURL("openstage://workspace/restore?name=RouteSaved") == true)
        #expect(harness.container.lastHandledRoute == .restoreWorkspace(id: nil, name: "RouteSaved"))

        // 4. action/run
        #expect(harness.handleIncomingURL("openstage://action/run?id=\(action.id.uuidString)") == true)
        let actionDispatched = await Self.waitUntil {
            harness.container.lastDispatchedShortcutAction == .toggleStagesBar
        }
        #expect(actionDispatched == true)

        // 5. ai-staging/open
        #expect(harness.handleIncomingURL("openstage://ai-staging/open?prompt=Tile%20coding%20windows") == true)
        #expect(harness.container.aiStagingPanelController.isVisible == true)
        #expect(harness.container.aiStagingPanelController.viewModel.promptText == "Tile coding windows")

        // 6. snap-wheel/show
        #expect(harness.handleIncomingURL("openstage://snap-wheel/show") == true)
        #expect(harness.container.snapWheelController.isShowing == true)

        // 7. switcher/show
        #expect(harness.handleIncomingURL("openstage://switcher/show?scope=app") == true)
        #expect(harness.container.switcherController.isShowing == true)
        if case .appWindows = harness.container.switcherController.scope {
            // expected
        } else {
            Issue.record("Expected SwitcherScope.appWindows, got \(harness.container.switcherController.scope)")
        }

        // 8. onboarding & permissions
        #expect(harness.handleIncomingURL("openstage://onboarding") == true)
        #expect(harness.onboardingWindowController.isPresented == true)

        #expect(harness.handleIncomingURL("openstage://permissions/screen-recording") == true)
        #expect(harness.tccChecker.state.openSettingsKinds.contains(.screenRecording))

        // 9. backup/export & backup/import
        harness.preferencesStore.defaultWindowMode = .bentoBox
        #expect(harness.handleIncomingURL("openstage://backup/export") == true)
        let exportedBackupURL = harness.paths.rootURL.appendingPathComponent("OpenStage-Backup.json")
        #expect(FileManager.default.fileExists(atPath: exportedBackupURL.path))

        harness.preferencesStore.defaultWindowMode = .native
        let encodedPath = try #require(
            exportedBackupURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        )
        #expect(harness.handleIncomingURL("openstage://backup/import?path=\(encodedPath)") == true)
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)
    }

    @Test("T1-F19-04: OnboardingViewModel & OnboardingWindowController step cleanly, gate Accessibility, and persist completion")
    func onboardingStepFlowAndCompletion() async throws {
        #expect(OnboardingStep.allCases == [.welcome, .accessibility, .screenRecording, .automation, .quickSetup])

        let harness = E2EM8AppHarness(
            prefix: "t1f1904",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .notDetermined,
            onboardingCompleted: false
        )
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.preferencesStore.onboardingCompleted == false)

        let onboarding = harness.onboardingViewModel
        let controller = harness.onboardingWindowController

        let window = controller.show(step: .welcome)
        #expect(controller.isPresented == true)
        #expect(window.contentView != nil)
        #expect(onboarding.currentStep == .welcome)
        #expect(onboarding.canContinueCurrentStep == true)

        // Accessibility step gates continuation until granted
        onboarding.nextStep()
        #expect(onboarding.currentStep == .accessibility)
        #expect(onboarding.isAccessibilityGranted == false)
        #expect(onboarding.canContinueCurrentStep == false)

        _ = onboarding.requestAccessibility()
        #expect(harness.tccChecker.state.axPromptCount == 1)

        harness.tccChecker.setAXGranted(true)
        await onboarding.refreshPermissions()
        #expect(onboarding.isAccessibilityGranted == true)
        #expect(onboarding.canContinueCurrentStep == true)

        // Screen Recording & Automation steps
        onboarding.nextStep()
        #expect(onboarding.currentStep == .screenRecording)
        #expect(onboarding.canContinueCurrentStep == true)

        onboarding.nextStep()
        #expect(onboarding.currentStep == .automation)
        #expect(onboarding.canContinueCurrentStep == true)

        // Quick Setup & finish
        onboarding.nextStep()
        #expect(onboarding.currentStep == .quickSetup)
        #expect(onboarding.isLastStep == true)

        onboarding.selectedPresetKind = .rectangleCompatible
        onboarding.selectedStagesBarEdge = .right
        onboarding.finishOnboarding()
        controller.close()

        #expect(controller.isPresented == false)
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.userDefaults.bool(forKey: SettingsPreferencesStore.Keys.onboardingCompleted) == true)
        #expect(harness.container.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(harness.container.stagesBarController.configuration.edge == .right)
    }

    @Test("T1-F19-05: CustomSymbolLoader loads all 5 custom split SVG symbols as valid template NSImages")
    func customSymbolLoaderLoadsAllFiveSVGs() {
        let symbolsDir = E2EM8AppHarness.repositoryCustomSymbolsURL()
        let loader = CustomSymbolLoader(searchDirectories: [symbolsDir])

        let expectedSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right"
        ]

        var loadedCount = 0
        for name in expectedSymbols {
            let svgURL = loader.resolveSVGURL(named: name)
            #expect(svgURL != nil, "Missing SVG for \(name)")
            if let svgURL {
                #expect(FileManager.default.fileExists(atPath: svgURL.path))
            }

            let image = loader.loadSymbol(named: name, pointSize: 18)
            #expect(image != nil, "Failed to load NSImage for \(name)")
            #expect(image?.isTemplate == true)
            if let image {
                #expect(image.size.width > 0 && image.size.height > 0)
                loadedCount += 1
            }
        }
        #expect(loadedCount == 5)
    }

    @Test("T1-F19-06: Bilingual en.lproj & zh-Hans.lproj Localizable.strings have valid plist syntax, identical counts, and 100% key parity")
    func bilingualLocalizationParityAndValidity() throws {
        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let enStringsURL = localizationsDir.appendingPathComponent("en.lproj/Localizable.strings")
        let zhStringsURL = localizationsDir.appendingPathComponent("zh-Hans.lproj/Localizable.strings")

        let enData = try Data(contentsOf: enStringsURL)
        let zhData = try Data(contentsOf: zhStringsURL)
        let enPlist = try PropertyListSerialization.propertyList(from: enData, options: [], format: nil) as? [String: String]
        let zhPlist = try PropertyListSerialization.propertyList(from: zhData, options: [], format: nil) as? [String: String]
        let enParsed = try #require(enPlist)
        let zhParsed = try #require(zhPlist)

        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))

        #expect(enParsed.count == 1044)
        #expect(zhParsed.count == 1044)
        #expect(enTable.count == 1044)
        #expect(zhTable.count == 1044)
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        for (key, value) in enTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en value for \(key)")
        }
        for (key, value) in zhTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for \(key)")
        }

        for panel in SettingsPanelID.allCases {
            let enValue = L10n.string(panel.localizationKey, language: .english, searchDirectories: [localizationsDir])
            let zhValue = L10n.string(panel.localizationKey, language: .simplifiedChinese, searchDirectories: [localizationsDir])
            #expect(enValue != panel.localizationKey)
            #expect(zhValue != panel.localizationKey)
        }
        for step in OnboardingStep.allCases {
            let enValue = L10n.string(step.titleLocalizationKey, language: .english, searchDirectories: [localizationsDir])
            let zhValue = L10n.string(step.titleLocalizationKey, language: .simplifiedChinese, searchDirectories: [localizationsDir])
            #expect(enValue != step.titleLocalizationKey)
            #expect(zhValue != step.titleLocalizationKey)
        }
    }

    // MARK: - Tier 2: Boundary & Negative Cases (T2-F19-01 .. T2-F19-06)

    @Test("T2-F19-01: Corrupt or tampered SettingsBackup archive rejects cleanly without mutating live settings")
    func corruptBackupRejectedWithoutMutatingState() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f1901")
        defer { harness.teardown() }
        await harness.start()

        let primaryKey = try #require(
            harness.container.monitorManager.connectedMonitors().first?.stableKey
        )
        let vm = harness.settingsViewModel
        vm.setMonitorNickname("Keep Intact", forStableKey: primaryKey)
        vm.setDefaultWindowMode(.bentoBox)
        vm.setLanguageOverride(.english)

        let baselineSetup = SavedSetupRecord(
            name: "Baseline Setup",
            stages: [SavedSetupStageRecord(name: "Main", mode: .bentoBox)]
        )
        try harness.container.savedSetupLibrary.save(baselineSetup)

        let validURL = harness.workspace.rootURL.appendingPathComponent("valid.openstagebackup")
        _ = try harness.backupCoordinator.exportBackup(to: validURL)

        // Flip bytes / corrupt JSON payload
        var rawData = try Data(contentsOf: validURL)
        #expect(!rawData.isEmpty)
        rawData[0] = 0x58 // 'X' instead of '{'
        let corruptURL = harness.workspace.rootURL.appendingPathComponent("corrupt.openstagebackup")
        try rawData.write(to: corruptURL)

        #expect(throws: SettingsBackupError.self) {
            _ = try harness.backupCoordinator.importBackup(from: corruptURL)
        }
        #expect(vm.importBackup(from: corruptURL) == false)
        #expect(vm.errorMessage != nil)

        // Verify pre-import state remained untouched
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Keep Intact")
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(harness.preferencesStore.languageOverride == .english)
        #expect(harness.container.savedSetupLibrary.setup(id: baselineSetup.id)?.name == "Baseline Setup")
    }

    @Test("T2-F19-02: SettingsBackup with incompatible schemaVersion 9999 rejects cleanly without mutating live stores")
    func incompatibleFutureSchemaVersionRejected() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f1902")
        defer { harness.teardown() }
        await harness.start()

        let primaryKey = try #require(
            harness.container.monitorManager.connectedMonitors().first?.stableKey
        )
        let vm = harness.settingsViewModel
        vm.setMonitorNickname("Original Monitor", forStableKey: primaryKey)
        vm.setDefaultWindowMode(.tabbedLayout)
        vm.setDefaultDisplaySpacing(DisplaySpacingRule(outerInsets: .uniform(4), innerGap: 14))

        let futureBackupURL = harness.workspace.rootURL.appendingPathComponent("future-v9999.openstagebackup")
        let futurePayload = """
        {
          "schemaVersion": 9999,
          "appVersion": "99.0.0",
          "monitorNicknames": {
            "\(primaryKey)": "Tampered Future Name"
          }
        }
        """
        try Data(futurePayload.utf8).write(to: futureBackupURL)

        #expect(throws: SettingsBackupError.unsupportedSchemaVersion(
            found: 9999,
            maxSupported: SettingsBackupDocument.currentSchemaVersion
        )) {
            _ = try harness.backupCoordinator.importBackup(from: futureBackupURL)
        }

        // Verify zero mutation of existing state
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Original Monitor")
        #expect(harness.preferencesStore.defaultWindowMode == .tabbedLayout)
        #expect(harness.container.displaySpacingConfig.defaultRule().innerGap == 14)
    }

    @Test("T2-F19-03: Invalid openstage:// URLs and unknown panels reject cleanly with unchanged state")
    func invalidURLRoutesRejectedWithoutStateMutation() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f1903")
        defer { harness.teardown() }
        await harness.start()

        // Seed valid initial route and baseline state
        #expect(harness.handleIncomingURL("openstage://settings/general") == true)
        let baselineRoute = harness.container.lastHandledRoute
        let baselinePanel = harness.settingsViewModel.selectedPanel
        let baselineStageID = harness.container.stageManager.activeStageID
        let baselineStageCount = harness.container.stageManager.stages.count
        let baselineMode = harness.preferencesStore.defaultWindowMode

        let router = URLSchemeRouter()
        let invalidInputs: [(String, URLRouteError)] = [
            ("openstage://settings/nonexistent", .invalidParameterValue(name: "panel", value: "nonexistent")),
            ("openstage://stage/switch?id=not-a-uuid", .invalidParameterValue(name: "id", value: "not-a-uuid")),
            ("openstage://unknown/cmd", .unknownHost("unknown")),
            ("https://example.com/settings/general", .unsupportedScheme("https")),
            ("openstage://backup/import", .missingRequiredParameter("path"))
        ]

        for (rawURL, expectedError) in invalidInputs {
            let url = try #require(URL(string: rawURL))
            #expect(throws: expectedError) {
                _ = try router.parse(url)
            }
            #expect(harness.handleIncomingURL(url) == false)
        }

        #expect(harness.container.lastHandledRoute == baselineRoute)
        #expect(harness.settingsViewModel.selectedPanel == baselinePanel)
        #expect(harness.container.stageManager.activeStageID == baselineStageID)
        #expect(harness.container.stageManager.stages.count == baselineStageCount)
        #expect(harness.preferencesStore.defaultWindowMode == baselineMode)
    }

    @Test("T2-F19-04: Missing localization key lookup returns safe fallback string without crashing")
    func missingLocalizationKeySafeFallback() {
        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let missingKey = "missing.key.does.not.exist"

        let enResult = L10n.string(
            missingKey,
            language: .english,
            searchDirectories: [localizationsDir]
        )
        let zhResult = L10n.string(
            missingKey,
            language: .simplifiedChinese,
            searchDirectories: [localizationsDir]
        )
        let explicitFallback = L10n.string(
            missingKey,
            language: .english,
            searchDirectories: [localizationsDir],
            fallback: "Safe Fallback"
        )
        let nonexistentDirResult = L10n.string(
            missingKey,
            language: .english,
            searchDirectories: [URL(fileURLWithPath: "/nonexistent/openstage/l10n")]
        )

        #expect(enResult == missingKey)
        #expect(zhResult == missingKey)
        #expect(explicitFallback == "Safe Fallback")
        #expect(nonexistentDirResult == missingKey)
    }

    @Test("T2-F19-05: Re-opening Onboarding after completion preserves user settings and allows skipping denied permissions")
    func reopeningCompletedOnboardingAndSkippingDeniedPermissions() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t2f1905",
            axGranted: true,
            screenRecordingGranted: false,
            automationStatus: .denied,
            onboardingCompleted: true
        )
        defer { harness.teardown() }
        await harness.start()

        let primaryKey = try #require(
            harness.container.monitorManager.connectedMonitors().first?.stableKey
        )
        let vm = harness.settingsViewModel
        vm.setDefaultWindowMode(.bentoBox)
        vm.setLanguageOverride(.simplifiedChinese)
        vm.setMonitorNickname("Preserved Studio", forStableKey: primaryKey)
        vm.updateStagesBarConfiguration(StagesBarConfiguration(edge: .right, hotEdgeThickness: 9))
        #expect(harness.preferencesStore.onboardingCompleted == true)

        // Re-open Onboarding via openstage://onboarding
        #expect(harness.handleIncomingURL("openstage://onboarding") == true)
        #expect(harness.onboardingWindowController.isPresented == true)

        // Existing user settings remain untouched on re-open
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Preserved Studio")

        // Skip denied Screen Recording and Automation steps gracefully
        let onboarding = harness.onboardingViewModel
        onboarding.currentStep = .welcome
        onboarding.nextStep()
        #expect(onboarding.currentStep == .accessibility)
        #expect(onboarding.canContinueCurrentStep == true)

        onboarding.nextStep()
        #expect(onboarding.currentStep == .screenRecording)
        #expect(onboarding.isScreenRecordingGranted == false)
        #expect(onboarding.canContinueCurrentStep == true)

        onboarding.nextStep() // Skip Screen Recording
        #expect(onboarding.currentStep == .automation)
        #expect(onboarding.isAutomationGranted == false)
        #expect(onboarding.canContinueCurrentStep == true)

        onboarding.nextStep() // Skip Automation
        #expect(onboarding.currentStep == .quickSetup)

        harness.onboardingWindowController.close()
        #expect(harness.onboardingWindowController.isPresented == false)

        // User settings remain intact
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Preserved Studio")
        #expect(harness.container.stagesBarController.configuration.edge == .right)
    }

    @Test("T2-F19-06: Backup export excludes Keychain secret 'sk-secret-123' and import rejects injected apiKey before mutation")
    func backupExcludesKeychainSecretAndRejectsInjectedAPIKey() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f1906")
        defer { harness.teardown() }
        await harness.start()

        let primaryKey = try #require(
            harness.container.monitorManager.connectedMonitors().first?.stableKey
        )
        let vm = harness.settingsViewModel
        vm.setMonitorNickname("Safe Baseline", forStableKey: primaryKey)
        vm.selectAIProvider(.openAI)
        vm.saveAIAPIKey("sk-secret-123")
        #expect(try harness.byoAITransport.loadAPIKey(for: .openAI) == "sk-secret-123")

        let backupURL = harness.workspace.rootURL.appendingPathComponent("secret-check.openstagebackup")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        let rawBackup = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawBackup.contains("sk-secret-123"))
        #expect(!rawBackup.contains("apiKey"))

        // Tamper a JSON payload with an injected apiKey and mutated nickname -> must fail BEFORE mutating store
        let injectedURL = harness.workspace.rootURL.appendingPathComponent("injected-secret.openstagebackup")
        let injectedPayload = """
        {
          "schemaVersion": 1,
          "appVersion": "1.0.0",
          "apiKey": "sk-secret-123",
          "monitorNicknames": {
            "\(primaryKey)": "Mutated After Secret"
          }
        }
        """
        try Data(injectedPayload.utf8).write(to: injectedURL)

        #expect(throws: SettingsBackupError.secretLeakageDetected(field: "apiKey")) {
            _ = try harness.backupCoordinator.importBackup(from: injectedURL)
        }
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: primaryKey) == "Safe Baseline")
    }
}
