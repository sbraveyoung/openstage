@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 4 Phase 1 Real-World Application Scenarios (T4-E2E-SC-01..04)", .serialized)
@MainActor
struct Tier4Phase1ScenarioExpansionTests {

    @Test("T4-E2E-SC-01: Multilingual First-Run Onboarding to Configured Workspace (#1, #2, #12, #13, #15)")
    func scenarioMultilingualFirstRunOnboardingToWorkspace() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t4sc01",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .targetNotRunning,
            onboardingCompleted: false
        )
        defer { harness.teardown() }
        await harness.start()

        let onboarding = harness.onboardingViewModel
        let window = harness.onboardingWindowController.show(step: .welcome)
        #expect(onboarding.currentStep == .welcome)

        // 1. Switch language to Simplified Chinese on Welcome
        onboarding.selectedLanguage = .simplifiedChinese
        #expect(window.title.contains("OpenStage"))
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)

        // 2. Accessibility gate -> grant AX -> advance
        onboarding.nextStep()
        #expect(onboarding.currentStep == .accessibility)
        #expect(onboarding.canContinueCurrentStep == false)
        harness.tccChecker.setAXGranted(true)
        await onboarding.refreshPermissions()
        #expect(onboarding.canContinueCurrentStep == true)

        // 3. Screen Recording skip -> Automation probe (.targetNotRunning -> .granted)
        onboarding.nextStep()
        #expect(onboarding.currentStep == .screenRecording)
        onboarding.nextStep()
        #expect(onboarding.currentStep == .automation)
        #expect(await onboarding.testBrowserAutomation() == .targetNotRunning)
        #expect(onboarding.automationFeedbackIsSuccess == false)
        harness.tccChecker.setAutomationStatus(.granted)
        #expect(await onboarding.testBrowserAutomation() == .granted)
        #expect(onboarding.automationFeedbackIsSuccess == true)

        // 4. Quick Setup -> choose Rectangle Compatible + Right edge -> finish
        onboarding.nextStep()
        #expect(onboarding.currentStep == .quickSetup)
        onboarding.selectedPresetKind = .rectangleCompatible
        onboarding.selectedStagesBarEdge = .right
        onboarding.finishOnboarding()
        harness.onboardingWindowController.close()

        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.container.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(harness.container.stagesBarController.configuration.edge == .right)

        // 5. Re-open via openstage://onboarding preserves user configuration
        #expect(harness.handleIncomingURL("openstage://onboarding") == true)
        #expect(harness.onboardingWindowController.isPresented == true)
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(harness.preferencesStore.stagesBarConfiguration.edge == .right)
    }

    @Test("T4-E2E-SC-02: Shortcut Customization, Recording Suspension & Carbon/EventTap Dedup Session (#10, #13, #14)")
    func scenarioShortcutCustomizationRecordingAndDedup() async throws {
        let harness = E2EM8AppHarness(prefix: "t4sc02", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let recorder = KeyRecorderNSView(forceVisualEffectFallback: true)
        recorder.onRecordingStateChanged = { vm.setRecordingShortcut($0) }
        recorder.onConflictCheck = { harness.container.hotkeyRouter.conflictDescription(for: $0) }
        recorder.onCommit = { vm.setShortcutBinding($0, for: .toggleStagesBar) }

        // 1. Enter recording mode -> Carbon bindings suspended
        recorder.beginRecording()
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == true)
        #expect(harness.carbonHotKeyManager.registrations.isEmpty)

        // 2. Spotlight Cmd+Space rejected
        let conflict = recorder.processKeyInput(keyCode: UInt16(kVK_Space), modifiers: [.command])
        if case .rejectedConflict = conflict {
            // Expected
        } else {
            Issue.record("Expected Spotlight conflict rejection, got \(conflict)")
        }

        // 3. Commit custom combo -> Carbon restored
        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .option, .control])
        #expect(recorder.processKeyInput(keyCode: customCombo.keyCode, modifiers: customCombo.modifiers) == .committed(customCombo))
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == false)
        #expect(harness.carbonHotKeyManager.registrations.values.contains(customCombo))

        // 4. Dual EventTap + Carbon within <80ms fires once; auto-repeat suppressed; beyond 110ms fires again
        let spy = E2ERecordingActionDispatcher()
        let dedupTap = E2EFakeEventTapManager()
        let dedupCarbon = E2EFakeCarbonHotKeyRegister()
        let dedupRouter = HotkeyRouter(
            preset: ShortcutPreset(
                id: "t4sc02-dedup",
                name: "Dedup",
                bindings: [ShortcutBinding(action: .toggleStagesBar, combo: customCombo, isEnabled: true)]
            ),
            carbonManager: dedupCarbon,
            eventTapManager: dedupTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: spy
        )
        try dedupRouter.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { dedupRouter.stop() }

        _ = dedupTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: customCombo.keyCode, modifiers: customCombo.modifiers, timestamp: 1.0))
        _ = dedupCarbon.trigger(combo: customCombo)
        _ = dedupTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: customCombo.keyCode, modifiers: customCombo.modifiers, isAutoRepeat: true, timestamp: 1.01))
        #expect(spy.dispatchedActions.count == 1)

        try await Task.sleep(for: .milliseconds(110))
        _ = dedupCarbon.trigger(combo: customCombo)
        #expect(spy.dispatchedActions.count == 2)

        // 5. Option+2 switches to Stage 2 via live AppContainer optionStageDigitHandler
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = harness.eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_2), modifiers: [.option], timestamp: 2.0)
        )
        let deadline = ContinuousClock().now + .seconds(2)
        while ContinuousClock().now < deadline && harness.container.stageManager.activeStageID != stage2.id {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.stageManager.activeStageID == stage2.id)
    }

    @Test("T4-E2E-SC-03: Multi-Display Configuration, 6 CustomSymbols & MenuBar/Overlay Orchestration (#5, #13, #14, #16)")
    func scenarioMultiDisplaySixSymbolsAndMenuBarOrchestration() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()
        let rawDisplays = [
            RawDisplayInfo(
                displayID: primary.displayID,
                localizedName: primary.localizedName,
                appKitFrame: primary.appKitFrame,
                appKitVisibleFrame: primary.appKitVisibleFrame,
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: secondary.displayID,
                localizedName: secondary.localizedName,
                appKitFrame: secondary.appKitFrame,
                appKitVisibleFrame: secondary.appKitVisibleFrame,
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]

        let harness = E2EM8AppHarness(
            prefix: "t4sc03",
            displays: rawDisplays,
            displayFingerprints: [
                primary.displayID: primary.fingerprint,
                secondary.displayID: secondary.fingerprint
            ]
        )
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        vm.setMonitorNickname("Main Studio", forStableKey: primary.stableKey)
        vm.setMonitorNickname("Side Vertical", forStableKey: secondary.stableKey)
        vm.setDisplaySpacingOverride(DisplaySpacingRule(outerInsets: .uniform(12), innerGap: 10), forStableKey: primary.stableKey)
        vm.setDisplayModeOverride(.bentoBox, forStableKey: secondary.stableKey)

        let refreshedMonitors = (await harness.container.monitorManager.notifyMetadataChanged()).monitors
        #expect(refreshedMonitors.count == 2)

        harness.container.displayIdentifyOverlayController.show(duration: .seconds(5))
        defer { harness.container.displayIdentifyOverlayController.dismiss() }
        #expect(harness.container.displayIdentifyOverlayController.activeModels[primary.displayID]?.title == "Main Studio")
        #expect(harness.container.displayIdentifyOverlayController.activeModels[secondary.displayID]?.title == "Side Vertical")

        for symbolName in ["third_left", "third_center", "third_right", "two_thirds_left", "two_thirds_right", "center_two_thirds"] {
            let loaded = try #require(harness.symbolLoader.loadSymbol(named: symbolName, pointSize: 16))
            #expect(loaded.isTemplate == true)
        }

        let fakeStatus = E2EFakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            windowAccessibility: harness.container.windowAccessibility,
            desktopExposure: harness.container.desktopExposureMonitor,
            symbolLoader: harness.symbolLoader,
            statusItem: fakeStatus
        )
        defer { menuBar.teardown() }

        let stage2 = await menuBar.triggerCreateStage(name: "Dual Display Stage")
        #expect(stage2 != nil)
        menuBar.triggerSetMode(.tabbedLayout)
        #expect(harness.container.stageManager.activeStage?.mode == .tabbedLayout)

        let updatedPrimary = try #require(refreshedMonitors.first { $0.displayID == primary.displayID })
        let leftRect = SnapEngine().targetFrame(for: .leftHalf, in: updatedPrimary)
        #expect(leftRect.minX - updatedPrimary.visibleFrame.minX == 12)
    }

    @Test("T4-E2E-SC-04: AIStaging Mid-Text @mention Composition, Review Gate, Undo & Backup Round-Trip (#9, #13, #14, #15)")
    func scenarioAIStagingMidTextReviewUndoAndBackup() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 7401,
            pid: 940,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Architecture",
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )
        let m7 = E2EM7Harness(
            prefix: "t4sc04",
            monitors: [primary, secondary],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { m7.teardown() }
        try await m7.bootstrap()

        let stage1 = try #require(m7.stageManager.stages.first)
        try m7.stageManager.renameStage(id: stage1.id, name: "Engineering")
        _ = m7.aiManager.captureSnapshot()

        try m7.byoTransport.saveAPIKey("sk-scenario-04-secret", for: .openAI)
        let controller = m7.panelController
        let vm = controller.viewModel
        _ = controller.show(initialPrompt: "Organize  nicely")

        let editedPrompt = "Organize @Stage:Eng nicely"
        vm.updatePromptText(editedPrompt, cursorUTF16Offset: "Organize @Stage:Eng".utf16.count)
        let stageSuggestion = try #require(vm.mentionSuggestions.first { $0.kind == .stage })
        vm.insertMentionSuggestion(stageSuggestion)
        #expect(vm.promptText.contains("@stage:"))
        #expect(vm.promptText.contains("nicely"))

        vm.saveCustomPrompt(name: "Engineering Clean")
        #expect(m7.promptLibrary.allPrompts().contains { $0.name == "Engineering Clean" })

        let planJSON: [String: Any] = [
            "id": "chatcmpl-t4sc04",
            "choices": [[
                "message": [
                    "role": "assistant",
                    "content": #"{"summary":"Create Design Stage and rename Engineering","actions":[{"type":"createStage","name":"Design","mode":"bentoBox","switchToStage":false},{"type":"renameStage","stageName":"Engineering","newName":"Core Eng"}],"warnings":[]}"#
                ]
            ]]
        ]
        try m7.httpTransport.enqueueResponse(statusCode: 200, jsonObject: planJSON)

        let plan = try #require(await vm.submitPrompt())
        #expect(plan.steps.count == 2)
        // Toggle step 0 off and back on to exercise review gate without executing early
        vm.toggleStep(plan.steps[0].id)
        #expect(vm.pendingPlan?.steps[0].isSelected == false)
        #expect(m7.stageManager.stages.count == 1)
        vm.toggleStep(plan.steps[0].id)
        #expect(vm.pendingPlan?.steps[0].isSelected == true)

        let execResult = try #require(await vm.confirmPlan())
        #expect(execResult.executedSteps.count == 2)
        #expect(m7.stageManager.stages.contains { $0.name == "Design" })
        #expect(m7.stageManager.stage(for: stage1.id)?.name == "Core Eng")

        controller.launchUndoTask()
        await controller.waitForPendingTasks()
        #expect(m7.stageManager.stages.count == 1)
        #expect(m7.stageManager.stage(for: stage1.id)?.name == "Engineering")

        // Verify custom prompt survives SettingsBackup export/import while Keychain secret stays excluded
        let appHarness = E2EM8AppHarness(prefix: "t4sc04-bak")
        defer { appHarness.teardown() }
        await appHarness.start()
        appHarness.settingsViewModel.upsertAIPrompt(
            AIPromptTemplateRecord(name: "Engineering Clean", userPrompt: vm.promptText, isBuiltIn: false)
        )
        appHarness.settingsViewModel.selectAIProvider(.openAI)
        appHarness.settingsViewModel.saveAIAPIKey("sk-scenario-04-secret")

        let backupURL = appHarness.workspace.rootURL.appendingPathComponent("t4sc04.openstagebackup")
        _ = try appHarness.backupCoordinator.exportBackup(to: backupURL)
        let rawBackup = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawBackup.contains("sk-scenario-04-secret"))
        #expect(rawBackup.contains("Engineering Clean"))

        appHarness.settingsViewModel.resetAllSettings()
        _ = try appHarness.backupCoordinator.importBackup(from: backupURL)
        #expect(appHarness.container.aiPromptLibrary.allPrompts().contains { $0.name == "Engineering Clean" })
    }
}
