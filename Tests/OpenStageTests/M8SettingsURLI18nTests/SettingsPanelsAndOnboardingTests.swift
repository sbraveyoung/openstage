@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import Testing

@Suite("M8 14 Settings Panels & Onboarding Flow")
@MainActor
struct SettingsPanelsAndOnboardingTests {
    @Test("All 12 SettingsPanelID cases align with 15 SettingsPanelRoute URLs and render in headless SettingsWindowController")
    func allFourteenSettingsPanelsAlignAndRender() async {
        #expect(SettingsPanelID.allCases.count == 12)
        #expect(SettingsPanelRoute.allCases.count == 15)

        let idSet = Set(SettingsPanelID.allCases.map(\.rawValue))
        let mappedRoutePanelSet = Set(SettingsPanelRoute.allCases.map { AppContainer.mapSettingsPanelRoute($0).rawValue })
        #expect(idSet == mappedRoutePanelSet)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let controller = harness.container.settingsWindowController
        for panel in SettingsPanelID.allCases {
            let window = controller.show(panel: panel)
            #expect(controller.isPresented == true)
            #expect(harness.container.settingsViewModel.selectedPanel == panel)
            #expect(window.contentView != nil)
        }
        controller.close()
        #expect(controller.isPresented == false)
    }

    @Test("SettingsViewModel mutates live stores across all 14 panel domains without licensing/DRM symbols")
    func settingsViewModelMutatesLiveStoresAcrossAllPanels() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel

        // 1. General
        vm.setLaunchAtLogin(true)
        #expect(vm.launchAtLoginEnabled == true)
        vm.setShowMenuBarIcon(false)
        #expect(harness.container.menuBarManager.statusItem.isVisible == false)
        vm.setLanguageOverride(.english)
        #expect(harness.container.preferencesStore.languageOverride == .english)

        // 2. Stages
        await vm.createStage(name: "Research", mode: .tabbedLayout)
        #expect(harness.container.stageManager.stages.contains { $0.name == "Research" })
        let researchStage = harness.container.stageManager.stages.first { $0.name == "Research" }!
        vm.renameStage(id: researchStage.id, name: "Deep Research")
        #expect(harness.container.stageManager.stage(for: researchStage.id)?.name == "Deep Research")
        vm.setStageMode(id: researchStage.id, mode: .bentoBox)
        #expect(harness.container.stageManager.stage(for: researchStage.id)?.mode == .bentoBox)

        // 3. Workspaces
        let setup = await vm.captureWorkspace(name: "Morning Desk")
        #expect(setup != nil)
        if let setup {
            vm.renameWorkspace(id: setup.id, to: "Afternoon Desk")
            vm.updateWorkspaceMissingDisplayPolicy(id: setup.id, policy: .skip)
            #expect(harness.container.savedSetupLibrary.setup(id: setup.id)?.name == "Afternoon Desk")
            #expect(harness.container.savedSetupLibrary.setup(id: setup.id)?.missingDisplayPolicy == .skip)
        }

        // 4. SnapWheel
        vm.updateSnapWheelSettings(enableHaptics: false, innerRingRadius: 68, outerRingRadius: 156, antiMisfireDwellMs: 140)
        #expect(harness.container.snapWheelConfigStore.configuration.enableHaptics == false)
        #expect(harness.container.snapWheelConfigStore.configuration.innerRingRadius == 68)
        #expect(harness.container.snapWheelConfigStore.configuration.outerRingRadius == 156)

        // 5. Switcher
        vm.setSwitcherLayoutMode(.list)
        vm.setSwitcherGroupingMode(.ungrouped)
        vm.setSwitcherSortOrder(.appName)
        vm.setSwitcherGridColumns(3)
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.container.switcherController.layoutMode == .list)
        #expect(harness.container.switcherController.groupingMode == .ungrouped)
        #expect(harness.container.switcherController.sortOrder == .appName)
        #expect(harness.container.preferencesStore.switcherGridColumns == 3)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled == true)

        // 6. Bento Box
        vm.createCustomBentoPreset(name: "Writer Split")
        let customPreset = harness.container.tabbedPresetStore.allPresets().first { $0.name == "Writer Split" }!
        vm.setBentoPresetLocked(true, presetID: customPreset.id)
        vm.assignBentoPresetToActiveStage(customPreset.id)
        #expect(harness.container.tabbedPresetStore.preset(id: customPreset.id)?.isLockedStructure == true)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: harness.container.stageManager.activeStageID!) == customPreset.id)
        vm.deleteBentoPreset(id: customPreset.id)
        #expect(harness.container.tabbedPresetStore.preset(id: customPreset.id) == nil)

        // 7. Tiling & Animation
        vm.preferencesStore.tilingResizeDelta = 0.08
        vm.preferencesStore.springStiffness = 380
        vm.notifyTilingSettingsChanged()
        #expect(vm.preferencesStore.tilingResizeDelta == 0.08)
        #expect(vm.preferencesStore.springStiffness == 380)

        // 8. AI Staging (Keychain isolation)
        vm.selectAIProvider(.anthropic)
        vm.aiModelInput = "claude-sonnet-4-20250514"
        vm.saveAIProviderConfig()
        vm.saveAIAPIKey("sk-ant-test-key")
        #expect(vm.hasStoredAPIKey == true)
        #expect(try harness.container.byoAITransport.loadAPIKey(for: .anthropic) == "sk-ant-test-key")
        vm.deleteAIAPIKey()
        #expect(vm.hasStoredAPIKey == false)

        // 9 & 10. Apps & ExcludeApps
        vm.setSharedBundleIDs(["com.apple.Notes"])
        vm.setFloatingBundleIDs(["com.apple.calculator"])
        vm.setCenteredBundleIDs(["com.apple.Preview"])
        #expect(harness.container.stageWindowPolicy.sharedBundleIDs() == ["com.apple.notes"])
        #expect(harness.container.appRoutingRuleStore.floatingBundleIDs() == ["com.apple.calculator"])
        #expect(harness.container.appRoutingRuleStore.centeredBundleIDs() == ["com.apple.preview"])
        vm.restoreRecommendedExclusions()
        #expect(!harness.container.stageExcludedApps.allBundleIDs().isEmpty)

        // 11. App Routing
        #expect(vm.isValidRegexPattern("^Project.*") == true)
        #expect(vm.isValidRegexPattern("[unclosed") == false)
        let rule = AppRoutingRule(bundleIdentifier: "com.apple.Safari", titleRegex: "^Docs", targetStageName: "Deep Research")
        vm.upsertRoutingRule(rule)
        #expect(harness.container.appRoutingRuleStore.allRules().contains { $0.id == rule.id })
        vm.setRoutingRuleEnabled(false, id: rule.id)
        #expect(harness.container.appRoutingRuleStore.allRules().first { $0.id == rule.id }?.isEnabled == false)
        vm.deleteRoutingRule(id: rule.id)

        // 12. Monitors
        vm.setMonitorNickname("Studio Left", forStableKey: "disp-main-101")
        vm.setDisplayModeOverride(.tabbedLayout, forStableKey: "disp-main-101")
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "disp-main-101") == "Studio Left")
        #expect(harness.container.windowBehaviorRules.resolvedDisplayMode(for: "disp-main-101") == .tabbedLayout)

        // 13. Shortcuts
        vm.applyBuiltInShortcutPreset(.yabaiVimStyle)
        #expect(vm.activeShortcutPreset.id == BuiltInShortcutPresetKind.yabaiVimStyle.rawValue)
        vm.setRecordingShortcut(true)
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == true)
        vm.setRecordingShortcut(false)
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == false)

        // 14. Update & Support (Diagnostics export without commercial/DRM fields)
        let diagURL = harness.rootURL.appendingPathComponent("diagnostics.json")
        #expect(vm.exportDiagnosticsReport(to: diagURL) == true)
        let diagJSON = try String(contentsOf: diagURL, encoding: .utf8)
        #expect(diagJSON.contains("accessibilityStatus"))
        #expect(!diagJSON.contains("LicenseKey"))
    }

    @Test("Onboarding PermissionFlow gates Accessibility step, tracks AX-loss hot-recovery, and completes quick setup")
    func onboardingFlowAndHotRecovery() async throws {
        let harness = M8AppTestHarness(
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .notDetermined
        )
        defer { harness.cleanup() }
        await harness.container.start()

        let onboarding = harness.container.onboardingViewModel
        let controller = harness.container.onboardingWindowController

        let window = controller.show(step: .welcome)
        #expect(controller.isPresented == true)
        #expect(window.contentView != nil)
        #expect(onboarding.currentStep == .welcome)

        onboarding.setLaunchAtLogin(true)
        #expect(onboarding.launchAtLoginEnabled == true)

        onboarding.nextStep()
        #expect(onboarding.currentStep == .accessibility)
        #expect(onboarding.canContinueCurrentStep == false)

        // Simulate user granting Accessibility in System Settings -> fast polling recovers state
        _ = onboarding.requestAccessibility()
        #expect(harness.tccChecker.accessibilityPromptCount == 1)
        harness.tccChecker.setAccessibilityTrusted(true)
        await onboarding.refreshPermissions()
        #expect(onboarding.isAccessibilityGranted == true)
        #expect(onboarding.canContinueCurrentStep == true)
        #expect(onboarding.recoveryState == .healthy)

        // Simulate AX permission loss -> hot-recovery state transition
        harness.tccChecker.setAccessibilityTrusted(false)
        await onboarding.refreshPermissions()
        #expect(onboarding.isAccessibilityGranted == false)
        if case .lostAwaitingRecovery = onboarding.recoveryState {
            // expected
        } else {
            Issue.record("Expected lostAwaitingRecovery, got \(onboarding.recoveryState)")
        }

        harness.tccChecker.setAccessibilityTrusted(true)
        await onboarding.refreshPermissions()
        #expect(onboarding.isAccessibilityGranted == true)
        if case .recovered = onboarding.recoveryState {
            // expected
        } else {
            Issue.record("Expected recovered state after AX re-grant, got \(onboarding.recoveryState)")
        }

        // Screen Recording & Automation steps can be skipped
        onboarding.nextStep()
        #expect(onboarding.currentStep == .screenRecording)
        #expect(onboarding.canContinueCurrentStep == true)

        onboarding.nextStep()
        #expect(onboarding.currentStep == .automation)
        #expect(onboarding.canContinueCurrentStep == true)

        // Quick Setup step applies preset, stages bar edge, and marks onboardingCompleted
        onboarding.nextStep()
        #expect(onboarding.currentStep == .quickSetup)
        onboarding.selectedPresetKind = .rectangleCompatible
        onboarding.selectedStagesBarEdge = .right
        onboarding.finishOnboarding()

        #expect(harness.container.preferencesStore.onboardingCompleted == true)
        #expect(harness.container.stagesBarController.configuration.edge == .right)
        #expect(harness.container.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
    }

    @Test("SettingsWindowController refreshes window.title on language override and show(panel:) reuse")
    func settingsWindowTitleRefreshesOnLanguageSwitch() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let controller = harness.container.settingsWindowController

        vm.setLanguageOverride(.english)
        let window = controller.show(panel: .general)
        #expect(window.title == "OpenStage Settings")

        vm.setLanguageOverride(.simplifiedChinese)
        #expect(window.title == "OpenStage 设置")

        let reused = controller.show(panel: .stages)
        #expect(reused === window)
        #expect(reused.title == "OpenStage 设置")

        // Verify direct L10n lookup works without explicit searchDirectories
        #expect(L10n.string("settings.title", language: .english) == "OpenStage Settings")
        #expect(L10n.string("settings.title", language: .simplifiedChinese) == "OpenStage 设置")
    }

    @Test("OnboardingWindowController refreshes window.title on live selectedLanguage changes without retain cycles")
    func onboardingWindowTitleRefreshesOnLiveLanguageSwitchWithoutRetainCycles() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let onboardingVM = harness.container.onboardingViewModel
        let onboardingWC = harness.container.onboardingWindowController

        onboardingVM.selectedLanguage = .english
        let ow = onboardingWC.show(step: .welcome)
        #expect(ow.title == "Welcome to OpenStage")

        // Switch language while window is open WITHOUT calling show() again
        onboardingVM.selectedLanguage = .simplifiedChinese
        #expect(ow.title == "欢迎使用 OpenStage")

        onboardingVM.selectedLanguage = .english
        #expect(ow.title == "Welcome to OpenStage")

        // External preferencesStore change + syncFromPreferences() also refreshes title
        harness.container.preferencesStore.languageOverride = .simplifiedChinese
        onboardingVM.syncFromPreferences()
        #expect(onboardingVM.selectedLanguage == .simplifiedChinese)
        #expect(ow.title == "欢迎使用 OpenStage")

        // Verify zero retain cycles & preserved pre-existing onLanguageChanged callback
        weak var weakVM: OnboardingViewModel?
        weak var weakController: OnboardingWindowController?
        var callbackObservedLanguages: [AppLanguage] = []

        do {
            let localDefaultsSuite = "com.openstage.m8tests.onboarding-rc.\(UUID().uuidString)"
            let localDefaults = UserDefaults(suiteName: localDefaultsSuite)!
            localDefaults.removePersistentDomain(forName: localDefaultsSuite)
            defer { localDefaults.removePersistentDomain(forName: localDefaultsSuite) }

            let localPrefs = SettingsPreferencesStore(userDefaults: localDefaults)
            let localPresetStore = ShortcutPresetStore(userDefaults: localDefaults)
            let localTCC = FakeTCCChecker(accessibilityTrusted: false, screenRecordingGranted: false, automationStatus: .notDetermined)
            let localPermissions = PermissionsManager(
                checker: localTCC,
                fastPollingInterval: .milliseconds(25),
                normalPollingInterval: .milliseconds(50),
                observeSystemNotifications: false
            )
            let localLogin = NoOpLaunchAtLoginController()

            let vm = OnboardingViewModel(
                permissionsManager: localPermissions,
                launchAtLogin: localLogin,
                shortcutPresetStore: localPresetStore,
                preferencesStore: localPrefs,
                onLanguageChanged: { lang in
                    callbackObservedLanguages.append(lang)
                }
            )
            let controller = OnboardingWindowController(
                viewModel: vm,
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true
            )
            weakVM = vm
            weakController = controller

            autoreleasepool {
                vm.selectedLanguage = .english
                let window = controller.show(step: .welcome)
                #expect(window.title == "Welcome to OpenStage")
                vm.selectedLanguage = .simplifiedChinese
                #expect(window.title == "欢迎使用 OpenStage")
                vm.selectedLanguage = .english
                #expect(window.title == "Welcome to OpenStage")
                controller.teardown()
            }
        }

        // 1) vm.selectedLanguage = .english, 2) show(step:) -> syncFromPreferences(), 3) .simplifiedChinese, 4) .english
        #expect(callbackObservedLanguages == [.english, .english, .simplifiedChinese, .english])
        #expect(weakController == nil)
        #expect(weakVM == nil)
    }
}
