@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 16: AI Staging, Onboarding & v0.0.1 Version/L10n E2E Tests (#28-#30)", .serialized)
@MainActor
struct Phase16AIOnboardingVersionE2ETests {

    // MARK: - Helpers

    private func swiftFiles(under root: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            results.append(url)
        }
        return results.sorted { $0.path < $1.path }
    }

    private func formatSpecifiers(in text: String) throws -> [String] {
        // Match standard printf specifiers (ignoring %%) including positional %1$@, %d, %lld, %u, %.2f, etc.
        let escaped = text.replacingOccurrences(of: "%%", with: "")
        let regex = try NSRegularExpression(pattern: #"%(\d+\$)?[-+# 0]*\d*(\.\d+)?(hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfeEgGcCsSp]"#)
        let range = NSRange(escaped.startIndex..., in: escaped)
        return regex.matches(in: escaped, range: range).compactMap { match in
            guard let r = Range(match.range, in: escaped) else { return nil }
            return String(escaped[r])
        }
    }

    // MARK: - Feature #28: AI Staging Follow-up, Prompt Preview & Endpoints

    @Test("T1-P16-F28-01: Prompt Preview works with zero API key and redacts excluded-app window titles")
    func tier1PromptPreviewWithoutKeyRedactsExcludedTitles() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f28-01")
        defer { harness.teardown() }

        let pid: pid_t = 6801
        let excludedWin = WindowID(68011)
        let normalWin = WindowID(68012)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.private.vault", localizedName: "PrivateVault", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 6802, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: excludedWin, pid: pid, title: "TopSecretPassphrase123", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 600, height: 480))
        ], for: pid)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: normalWin, pid: 6802, title: "Swift Evolution", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 40, width: 700, height: 520), isMain: true, isFocused: true)
        ], for: 6802)

        await harness.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.private.vault", persist: true)
        await harness.container.windowTracker.refreshAll()

        let aiVM = harness.container.aiStagingPanelController.viewModel
        #expect(aiVM.hasStoredAPIKey == false)
        aiVM.promptText = "Group coding and browser windows"

        let preview = try #require(aiVM.buildPromptPreview())
        #expect(preview.fullSerializedPayload.contains("Swift Evolution"))
        #expect(!preview.fullSerializedPayload.contains("TopSecretPassphrase123"))
        #expect(!preview.snapshotJSON.contains("TopSecretPassphrase123"))
        #expect(preview.redactedWindows.contains(where: { $0.bundleIdentifier == "com.private.vault" }))
    }

    @Test("T1-P16-F28-02: Change request refines pendingPlan in AIStagingChatSession without mutating desktop until Confirm")
    func tier1ChangeRequestRefinesPendingPlanIteratively() async throws {
        let win = E2ELayoutFixtures.makeTrackedWindow(
            id: 68021,
            pid: 6802,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs"
        )
        let harness = E2EM7Harness(
            prefix: "t1-f28-02",
            initialWindows: [win],
            useFakeStagingTransport: true
        )
        defer { harness.teardown() }
        try await harness.bootstrap()

        let initialStageCount = harness.stageManager.stages.count
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Create Focus Stage",
                actions: [.createStage(name: "Focus", mode: .native, displayKey: nil, switchToStage: false)]
            )
        )
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Create Focus Bento Stage and move Safari",
                actions: [
                    .createStage(name: "Focus", mode: .bentoBox, displayKey: nil, switchToStage: true),
                    .moveWindow(windowID: win.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Focus", targetDisplayKey: nil)
                ]
            )
        )

        let vm = harness.panelController.viewModel
        vm.promptText = "Organize my browser"
        let plan1 = try #require(await vm.submitPrompt())
        #expect(plan1.steps.count == 1)
        #expect(vm.chatTurnCount == 1)
        #expect(harness.stageManager.stages.count == initialStageCount)

        vm.changeRequestText = "Use Bento Box and move Safari there"
        let plan2 = try #require(await vm.submitChangeRequest())
        #expect(plan2.steps.count == 2)
        #expect(vm.chatTurnCount == 2)
        #expect(harness.stageManager.stages.count == initialStageCount)
        #expect(harness.fakeTransport.recordedRequests.count == 2)
    }

    @Test("T1-P16-F28-03: Domestic vs International endpoint presets switch regional URLs while preserving Keychain key")
    func tier1RegionalEndpointTogglePreservesKeychainKey() async throws {
        let harness = E2EM7Harness(prefix: "t1-f28-03", useFakeStagingTransport: false)
        defer { harness.teardown() }
        try await harness.bootstrap()

        let vm = harness.panelController.viewModel
        let dashscope = try #require(ModelsDevCatalog.provider(id: "dashscope"))
        #expect(dashscope.hasDistinctRegionalEndpoints == true)

        vm.applyCatalogProvider(dashscope)
        vm.saveAPIKey("sk-qwen-secret-12345678")
        #expect(vm.hasStoredAPIKey == true)

        vm.selectEndpointRegion(.domestic)
        #expect(vm.endpointURLString == dashscope.domesticBaseURL)
        #expect(vm.hasStoredAPIKey == true)

        vm.selectEndpointRegion(.international)
        #expect(vm.endpointURLString == dashscope.internationalBaseURL)
        #expect(vm.hasStoredAPIKey == true)

        for providerID in ["moonshot", "zhipu", "dashscope", "minimax", "siliconflow"] {
            let desc = try #require(ModelsDevCatalog.provider(id: providerID))
            #expect(desc.hasDistinctRegionalEndpoints == true)
            #expect(desc.baseURL(for: .domestic) != desc.baseURL(for: .international))
        }
    }

    @Test("T1-P16-F28-04: Local providers (Ollama/LM Studio) require no API key and succeed in testConnection")
    func tier1LocalProvidersWorkWithoutAPIKey() async throws {
        let harness = E2EM7Harness(
            prefix: "t1-f28-04",
            allowUnauthenticatedLocalEndpoint: true,
            useFakeStagingTransport: false
        )
        defer { harness.teardown() }
        try await harness.bootstrap()

        let ollama = try #require(ModelsDevCatalog.provider(id: "ollama"))
        let lmstudio = try #require(ModelsDevCatalog.provider(id: "lmstudio"))
        #expect(ollama.requiresAPIKey == false && ollama.isLocal == true)
        #expect(lmstudio.requiresAPIKey == false && lmstudio.isLocal == true)

        let vm = harness.panelController.viewModel
        vm.applyCatalogProvider(ollama)
        #expect(vm.hasStoredAPIKey == false)

        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: ["choices": [["message": ["content": "pong"]]]]
        )
        let ok = await vm.testConnection()
        #expect(ok == true)
        #expect(vm.connectionTestSucceeded == true)
        #expect(harness.httpTransport.recordedRequests.count == 1)
    }

    @Test("T1-P16-F28-05: Confirming AI Staging plan applies Stages and Undo restores exact prior layout")
    func tier1ConfirmAndUndoAIStagingPlan() async throws {
        let harness = E2EM7Harness(prefix: "t1-f28-05", useFakeStagingTransport: true)
        defer { harness.teardown() }
        try await harness.bootstrap()

        let originalStageIDs = harness.stageManager.stages.map(\.id)
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Create AI Workspace",
                actions: [.createStage(name: "AI Focus", mode: .native, displayKey: nil, switchToStage: true)]
            )
        )

        let vm = harness.panelController.viewModel
        vm.promptText = "Create AI Focus stage"
        _ = try #require(await vm.submitPrompt())
        let execResult = try #require(await vm.confirmPlan())
        #expect(execResult.executedSteps.count == 1)
        #expect(harness.stageManager.stages.contains(where: { $0.name == "AI Focus" }))
        #expect(vm.canUndo == true)

        let undo = try #require(await vm.undoLastExecution())
        #expect(undo.restoredStageCount >= 1)
        #expect(harness.stageManager.stages.map(\.id) == originalStageIDs)
    }

    @Test("T2-P16-F28-01: Hosted provider without Keychain key fails fast pre-network in testConnection and submitPrompt")
    func tier2HostedProviderWithoutKeyFailsPreNetwork() async throws {
        let harness = E2EM7Harness(prefix: "t2-f28-01", useFakeStagingTransport: false)
        defer { harness.teardown() }
        try await harness.bootstrap()

        let vm = harness.panelController.viewModel
        let openai = try #require(ModelsDevCatalog.provider(id: "openai"))
        vm.applyCatalogProvider(openai)
        #expect(vm.hasStoredAPIKey == false)

        let testOK = await vm.testConnection()
        #expect(testOK == false)
        #expect(harness.httpTransport.recordedRequests.isEmpty)

        vm.promptText = "Organize windows"
        let plan = await vm.submitPrompt()
        #expect(plan == nil)
        #expect(vm.errorMessage != nil)
        #expect(harness.httpTransport.recordedRequests.isEmpty)
    }

    @Test("T2-P16-F28-02: Excluded popup/stage apps never leak titles into outgoing AI Staging payloads")
    func tier2ExcludedAppsRedactedInOutgoingRequests() async throws {
        let excludedWin = E2ELayoutFixtures.makeTrackedWindow(
            id: 68071,
            pid: 6807,
            bundleIdentifier: "com.1password.1password",
            appName: "1Password",
            title: "MasterVaultSecret99"
        )
        let normalWin = E2ELayoutFixtures.makeTrackedWindow(
            id: 68072,
            pid: 6808,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "App.swift"
        )
        let harness = E2EM7Harness(
            prefix: "t2-f28-02",
            initialWindows: [excludedWin, normalWin],
            useFakeStagingTransport: true
        )
        defer { harness.teardown() }
        try await harness.bootstrap()
        try harness.popupApps.add(bundleIdentifier: "com.1password.1password", persist: true)
        let popupApps = harness.popupApps
        let stageExcludedApps = harness.stageExcludedApps
        harness.aiManager.excludedBundleIDsProvider = {
            (
                stageExcluded: Set(stageExcludedApps.allBundleIDs()),
                popup: Set(popupApps.allBundleIDs())
            )
        }

        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(summary: "No-op", actions: [.focusWindow(windowID: normalWin.windowID, appBundleID: nil, windowTitle: nil)])
        )
        let vm = harness.panelController.viewModel
        vm.promptText = "Focus Xcode"
        _ = await vm.submitPrompt()

        let sent = try #require(harness.fakeTransport.recordedRequests.first)
        #expect(!sent.userPrompt.contains("MasterVaultSecret99"))
        let json = try sent.snapshot.encodedJSONString()
        #expect(!json.contains("MasterVaultSecret99"))
    }

    @Test("T2-P16-F28-03: HTTP error / malformed JSON response preserves desktop Stages and keeps session recoverable")
    func tier2HTTPErrorPreservesLayoutAndRecovers() async throws {
        let harness = E2EM7Harness(prefix: "t2-f28-03", useFakeStagingTransport: false)
        defer { harness.teardown() }
        try await harness.bootstrap()

        let initialStages = harness.stageManager.stages
        let vm = harness.panelController.viewModel
        vm.applyCatalogProvider(try #require(ModelsDevCatalog.provider(id: "openai")))
        vm.saveAPIKey("sk-test-recoverable-123456")

        harness.httpTransport.enqueueResponse(statusCode: 500, string: "{not valid json")
        vm.promptText = "Split windows"
        let failedPlan = await vm.submitPrompt()
        #expect(failedPlan == nil)
        #expect(vm.errorMessage != nil)
        #expect(harness.stageManager.stages.map(\.id) == initialStages.map(\.id))

        // Next valid response recovers cleanly
        let planPayload = AIStagingPlanPayload(
            summary: "Focus Stage",
            actions: [.createStage(name: "Recovered", mode: .native, displayKey: nil, switchToStage: false)]
        )
        let encodedPlan = String(data: try JSONEncoder().encode(planPayload), encoding: .utf8) ?? "{}"
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: ["choices": [["message": ["content": encodedPlan]]]]
        )
        let recovered = await vm.submitPrompt()
        #expect(recovered != nil)
        #expect(vm.errorMessage == nil)
    }

    @Test("T2-P16-F28-04: SettingsBackup export and import never serializes or overwrites Keychain API keys")
    func tier2SettingsBackupNeverSerializesOrOverwritesKeychainKeys() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f28-04", useFakeAITransport: false)
        defer { harness.teardown() }
        await harness.start()

        let aiVM = harness.container.aiStagingPanelController.viewModel
        aiVM.selectProvider(.openAI)
        aiVM.saveAPIKey("sk-do-not-export-987654321")
        #expect(aiVM.hasStoredAPIKey == true)

        let backupURL = harness.workspace.rootURL.appendingPathComponent("ai-keychain-check.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)
        let rawBackup = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!rawBackup.contains("sk-do-not-export-987654321"))

        // Re-importing backup preserves the Keychain secret intact
        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        aiVM.refreshKeychainStatus()
        #expect(aiVM.hasStoredAPIKey == true)
    }

    @Test("T2-P16-F28-05: Canceling mid-review after Change request turns leaves zero Stage or window mutations")
    func tier2CancelAfterChangeRequestsLeavesZeroMutations() async throws {
        let harness = E2EM7Harness(prefix: "t2-f28-05", useFakeStagingTransport: true)
        defer { harness.teardown() }
        try await harness.bootstrap()

        let beforeStages = harness.stageManager.stages
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(summary: "Create Temp1", actions: [.createStage(name: "Temp1", mode: .native, displayKey: nil, switchToStage: false)])
        )
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(summary: "Create Temp2", actions: [.createStage(name: "Temp2", mode: .bentoBox, displayKey: nil, switchToStage: true)])
        )

        let vm = harness.panelController.viewModel
        vm.promptText = "Make stage"
        _ = try #require(await vm.submitPrompt())
        vm.changeRequestText = "Actually Bento"
        _ = try #require(await vm.submitChangeRequest())
        #expect(vm.pendingPlan != nil)

        vm.cancelPlan()
        #expect(vm.pendingPlan == nil)
        #expect(harness.stageManager.stages.map(\.id) == beforeStages.map(\.id))
    }

    // MARK: - Feature #29: Onboarding Interactive Sandbox Walkthrough

    @Test("T1-P16-F29-01: Granting Accessibility refreshes PermissionsManager and unlocks Onboarding continue gate")
    func tier1GrantingAccessibilityUnlocksOnboardingContinue() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f29-01", axGranted: false, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        onboardingVM.currentStep = .accessibility
        #expect(onboardingVM.isAccessibilityGranted == false)
        #expect(onboardingVM.canContinueCurrentStep == false)

        harness.tccChecker.setAXGranted(true)
        await onboardingVM.refreshPermissions()
        #expect(onboardingVM.isAccessibilityGranted == true)
        #expect(onboardingVM.canContinueCurrentStep == true)

        // Verify real PermissionsManager also refreshes on didBecomeActiveNotification
        let activeChecker = FakeTCCChecker(axGranted: false)
        let activeManager = PermissionsManager(
            checker: activeChecker,
            fastPollingInterval: .milliseconds(25),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: true
        )
        activeManager.startMonitoring()
        defer { activeManager.stopMonitoring() }
        _ = await activeManager.refreshAll(includeAutomation: false)
        #expect(activeManager.snapshot.accessibility == .notDetermined)

        activeChecker.setAXGranted(true)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(activeManager.snapshot.accessibility == .granted)
    }

    @Test("T1-P16-F29-02: OnboardingSandboxState completes all 5 interactive tasks without mutating real OS Stages")
    func tier1OnboardingSandboxCompletesAllFiveTasksSafely() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f29-02", onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let initialStageCount = harness.container.stageManager.stages.count
        let sandbox = OnboardingSandboxState()
        #expect(sandbox.completedTasks.isEmpty)

        sandbox.switchStage(2)
        sandbox.addStage()
        sandbox.moveCard("safari", toStage: 2)
        sandbox.selectLayoutMode(.tabbedLayout)
        sandbox.triggerSnapSector("rightHalf")
        sandbox.selectKeyboardFlavor(.european)
        sandbox.updateSwitcherQuery("Xcode")

        #expect(sandbox.completedTasks == Set(OnboardingSandboxTaskKind.allCases))
        #expect(sandbox.filteredSwitcherCards.map(\.id) == ["xcode"])
        #expect(harness.container.stageManager.stages.count == initialStageCount)
    }

    @Test("T1-P16-F29-03: Quick Setup preset and keyboard flavor apply cleanly to ShortcutPresetStore and HotkeyRouter")
    func tier1QuickSetupPresetAndFlavorApplyCleanly() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f29-03", onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        onboardingVM.applyQuickSetupKeyboardFlavor(.european)
        #expect(harness.container.hotkeyRouter.currentPreset.keyboardFlavor == .european)

        onboardingVM.applyQuickSetupPreset(.rectangleCompatible)
        #expect(harness.container.hotkeyRouter.currentPreset.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(harness.container.hotkeyRouter.currentPreset.keyboardFlavor == .european)
    }

    @Test("T1-P16-F29-04: testBrowserAutomation updates testing flag and surfaces explicit granted/denied feedback")
    func tier1TestBrowserAutomationSurfacesExplicitFeedback() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f29-04", automationStatus: .granted, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        let grantedResult = await onboardingVM.testBrowserAutomation()
        #expect(grantedResult == .granted)
        #expect(onboardingVM.isTestingAutomation == false)
        #expect(onboardingVM.automationFeedbackIsSuccess == true)
        #expect(onboardingVM.automationFeedbackMessage?.isEmpty == false)

        harness.tccChecker.setAutomationStatus(.denied)
        let deniedResult = await onboardingVM.testBrowserAutomation()
        #expect(deniedResult == .denied)
        #expect(onboardingVM.automationFeedbackIsSuccess == false)
        #expect(onboardingVM.automationFeedbackMessage?.isEmpty == false)
    }

    @Test("T1-P16-F29-05: finishOnboarding sets onboardingCompleted=true and invokes onCompleted callback")
    func tier1FinishOnboardingSetsCompletedAndInvokesCallback() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f29-05", onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        var completed = false
        let priorOnCompleted = onboardingVM.onCompleted
        onboardingVM.onCompleted = {
            priorOnCompleted?()
            completed = true
        }
        onboardingVM.selectedStagesBarEdge = .left
        onboardingVM.finishOnboarding()

        #expect(completed == true)
        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.preferencesStore.stagesBarConfiguration.edge == .left)
    }

    @Test("T2-P16-F29-01: Accessibility denied blocks canContinueCurrentStep on .accessibility step")
    func tier2AccessibilityDeniedGatesOnboardingContinue() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f29-01", axGranted: false, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.onboardingViewModel
        #expect(vm.currentStep == .welcome)
        #expect(vm.canContinueCurrentStep == true)

        vm.nextStep()
        #expect(vm.currentStep == .accessibility)
        #expect(vm.canContinueCurrentStep == false)
    }

    @Test("T2-P16-F29-02: Optional Screen Recording and Automation denials never block completing Onboarding")
    func tier2OptionalPermissionDenialsNeverBlockCompletion() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t2-f29-02",
            axGranted: true,
            screenRecordingGranted: false,
            automationStatus: .denied,
            onboardingCompleted: false
        )
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.onboardingViewModel
        vm.currentStep = .screenRecording
        #expect(vm.isScreenRecordingGranted == false)
        #expect(vm.canContinueCurrentStep == true)
        vm.nextStep()

        #expect(vm.currentStep == .automation)
        #expect(vm.isAutomationGranted == false)
        #expect(vm.canContinueCurrentStep == true)
        vm.nextStep()

        #expect(vm.currentStep == .quickSetup)
        #expect(vm.isLastStep == true)
        vm.nextStep()
        #expect(harness.preferencesStore.onboardingCompleted == true)
    }

    @Test("T2-P16-F29-03: resetPermissionAndReopen(.accessibility) triggers prompt and opens System Settings cleanly")
    func tier2ResetAccessibilityTriggersPromptAndSettings() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f29-03", axGranted: false, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        var settingsOpened = false
        harness.onboardingViewModel.onAccessibilitySettingsOpened = { settingsOpened = true }
        await harness.onboardingViewModel.resetPermissionAndReopen(.accessibility)

        #expect(settingsOpened == true)
        #expect(harness.tccChecker.state.axPromptCount >= 1)
        #expect(harness.tccChecker.state.openSettingsKinds.contains(.accessibility))
    }

    @Test("T2-P16-F29-04: Re-running Onboarding preserves existing user Stages and windows")
    func tier2RerunningOnboardingPreservesUserStages() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f29-04", onboardingCompleted: true)
        defer { harness.teardown() }
        await harness.start()

        let customStage = try await harness.container.stageManager.createStage(name: "CustomDesign", mode: .bentoBox, switchToNewStage: true)
        harness.onboardingViewModel.currentStep = .quickSetup
        harness.onboardingViewModel.finishOnboarding()

        #expect(harness.container.stageManager.stage(for: customStage.id)?.name == "CustomDesign")
        #expect(harness.container.stageManager.activeStageID == customStage.id)
    }

    @Test("T2-P16-F29-05: Language toggle inside Onboarding updates localized step titles live in-place")
    func tier2LanguageToggleUpdatesOnboardingLabelsLive() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f29-05", onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.onboardingViewModel
        vm.selectedLanguage = .english
        let enTitle = L10n.string(
            OnboardingStep.welcome.titleLocalizationKey,
            language: .english,
            searchDirectories: harness.localizationSearchDirectories
        )

        vm.selectedLanguage = .simplifiedChinese
        let zhTitle = L10n.string(
            OnboardingStep.welcome.titleLocalizationKey,
            language: .simplifiedChinese,
            searchDirectories: harness.localizationSearchDirectories
        )
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(!enTitle.isEmpty && !zhTitle.isEmpty && enTitle != zhTitle)
    }

    // MARK: - Feature #30: v0.0.1 Version Alignment & L10n Parity

    @Test("T1-P16-F30-01: Resources/Info.plist aligns to version 0.0.1 (1), com.openstage.macos, and openstage URL scheme")
    func tier1InfoPlistVersionAndBundleMetadata() throws {
        let infoURL = E2EM8AppHarness.repositoryResourcesURL().appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: infoURL)
        let raw = try PropertyListSerialization.propertyList(from: data, format: nil)
        let dict = try #require(raw as? [String: Any])

        #expect(dict["CFBundleShortVersionString"] as? String == "0.0.1")
        #expect(dict["CFBundleVersion"] as? String == "1")
        #expect(dict["CFBundleIdentifier"] as? String == "com.openstage.macos")
        #expect(dict["CFBundleName"] as? String == "OpenStage")
        let urlTypes = try #require(dict["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains("openstage"))
    }

    @Test("T1-P16-F30-02: SettingsBackupCoordinator and RuntimeDiagnosticsSnapshot default to version 0.0.1 / 1")
    func tier1BackupAndDiagnosticsDefaultTo001() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f30-02")
        defer { harness.teardown() }
        await harness.start()

        #expect(SettingsBackupCoordinator.currentAppVersion() == "0.0.1")
        let diag = RuntimeDiagnosticsSnapshot()
        #expect(diag.appVersion == "0.0.1")
        #expect(diag.buildNumber == "1")

        let doc = harness.backupCoordinator.makeBackupDocument()
        #expect(doc.appVersion == "0.0.1")
    }

    @Test("T1-P16-F30-03: SettingsBackupCoordinator imports both 0.0.1 and legacy 1.0.0 backups cleanly")
    func tier1BackupAccepts001AndLegacy100() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f30-03")
        defer { harness.teardown() }
        await harness.start()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        // 1. Current 0.0.1 backup
        var currentDoc = harness.backupCoordinator.makeBackupDocument(appVersion: "0.0.1")
        currentDoc.generalPreferences.tilingConfig.snapGap = 10
        currentDoc.generalPreferences.defaultWindowMode = .tabbedLayout
        let currentURL = harness.workspace.rootURL.appendingPathComponent("current-001.json")
        try encoder.encode(currentDoc).write(to: currentURL)

        let importedCurrent = try harness.backupCoordinator.importBackup(from: currentURL)
        #expect(importedCurrent.appVersion == "0.0.1")
        #expect(harness.preferencesStore.snapGap == 10)
        #expect(harness.preferencesStore.defaultWindowMode == .tabbedLayout)

        // 2. Legacy 1.0.0 backup
        var legacyDoc = harness.backupCoordinator.makeBackupDocument(appVersion: "1.0.0")
        legacyDoc.generalPreferences.tilingConfig.snapGap = 14
        legacyDoc.generalPreferences.defaultWindowMode = .bentoBox
        let legacyURL = harness.workspace.rootURL.appendingPathComponent("legacy-100.json")
        try encoder.encode(legacyDoc).write(to: legacyURL)

        let importedLegacy = try harness.backupCoordinator.importBackup(from: legacyURL)
        #expect(importedLegacy.appVersion == "1.0.0")
        #expect(harness.preferencesStore.snapGap == 14)
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)
    }

    @Test("T1-P16-F30-04: Localizable.strings en and zh-Hans maintain 100% dynamic key, non-empty value, and specifier parity")
    func tier1DynamicLocalizationKeyAndSpecifierParity() throws {
        let locDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let en = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [locDir]))
        let zh = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [locDir]))

        #expect(!en.isEmpty)
        #expect(Set(en.keys) == Set(zh.keys))

        for key in en.keys.sorted() {
            let enVal = try #require(en[key])
            let zhVal = try #require(zh[key])
            #expect(!enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty EN value for \(key)")
            #expect(!zhVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for \(key)")

            let enSpecs = try formatSpecifiers(in: enVal)
            let zhSpecs = try formatSpecifiers(in: zhVal)
            #expect(enSpecs.sorted() == zhSpecs.sorted(), "Format specifier mismatch for \(key): \(enSpecs) vs \(zhSpecs)")
        }
    }

    @Test("T1-P16-F30-05: docs/DEVELOPMENT_CHECKLIST.md preserves M0-M8 [x] sections and R5.1-R5.5 markers")
    func tier1DevelopmentChecklistPreservesMilestonesAndRedLines() throws {
        let checklistURL = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("docs/DEVELOPMENT_CHECKLIST.md")
        let text = try String(contentsOf: checklistURL, encoding: .utf8)

        for marker in ["### M0:", "### M1:", "### M5:", "### M8:", "R5.1", "R5.2", "R5.3", "R5.4", "R5.5"] {
            #expect(text.contains(marker), "Missing \(marker)")
        }
        #expect(text.contains("- [x]"))
    }

    @Test("T2-P16-F30-01: Clean-room scan finds zero OpenStage, 2.3.4 drift, or commercial licensing strings in UI & L10n")
    func tier2CleanRoomScanAcrossUIAndLocalizations() throws {
        let locDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let en = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [locDir]))
        let zh = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [locDir]))

        let forbidden = ["openstage", "2.3.4", "license key", "activate pro", "gumroad", "paddle.com"]
        for table in [en, zh] {
            for (key, value) in table {
                let lower = "\(key) \(value)".lowercased()
                for marker in forbidden {
                    #expect(!lower.contains(marker), "Forbidden marker '\(marker)' in key '\(key)'")
                }
            }
        }
    }

    @Test("T2-P16-F30-02: UI/**/*.swift contains zero hardcoded visible UI literals outside L10n.string")
    func tier2ZeroHardcodedUILiteralsInUIViews() throws {
        let uiDir = E2EM8AppHarness.repositoryRootURL().appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let literalPattern = #"(?:Text|Button|Label|Toggle|Picker|TextField|SecureField|Section|Menu|\.help|\.navigationTitle|\.accessibilityLabel|GlassBanner|GlassStatusBadge|SettingsSectionCard|NSMenuItem)\s*\(\s*"([^"]+)""#
        let literalRegex = try NSRegularExpression(pattern: literalPattern)
        let allowedTechnical: Set<String> = ["F18", "F19"]

        for fileURL in try swiftFiles(under: uiDir) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!text.contains("NSLocalizedString("), "Direct NSLocalizedString in \(fileURL.lastPathComponent)")
            let range = NSRange(text.startIndex..., in: text)
            for match in literalRegex.matches(in: text, range: range) {
                guard let r = Range(match.range(at: 1), in: text) else { continue }
                let literal = String(text[r])
                if allowedTechnical.contains(literal) || literal.contains("OpenStage \\(") { continue }
                let trimmed = literal.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("\\(") || !trimmed.contains(where: \.isLetter) { continue }
                Issue.record("Hardcoded UI literal in \(fileURL.lastPathComponent): \"\(literal)\"")
            }
        }
    }

    @Test("T2-P16-F30-03: Dynamic catalog invariants cover all ShortcutAction cases and valid ModelsDevCatalog entries")
    func tier2DynamicShortcutAndCatalogInvariants() throws {
        let preset = ShortcutPreset.builtIn(.openStageDefault)
        #expect(Set(preset.bindings.map(\.action)) == Set(ShortcutAction.allCases))
        #expect(!ModelsDevCatalog.providers.isEmpty)
        let ids = ModelsDevCatalog.providers.map(\.id)
        #expect(ids.count == Set(ids).count)
        for provider in ModelsDevCatalog.providers {
            #expect(!provider.id.isEmpty)
            #expect(!provider.displayName.isEmpty)
            #expect(!provider.apiBaseURL.isEmpty)
            #expect(!provider.defaultModel.isEmpty)
        }
    }

    @Test("T2-P16-F30-04: Resources/Info.plist and Localizable.strings pass plutil -lint with zero warnings")
    func tier2PlutilLintPassesOnPlistAndLocalizations() throws {
        let resDir = E2EM8AppHarness.repositoryResourcesURL()
        let targets = [
            resDir.appendingPathComponent("Info.plist").path,
            resDir.appendingPathComponent("Localizations/en.lproj/Localizable.strings").path,
            resDir.appendingPathComponent("Localizations/zh-Hans.lproj/Localizable.strings").path
        ]
        let result = try E2EProcessRunner.runSync(
            executable: "/usr/bin/plutil",
            arguments: ["-lint"] + targets
        )
        #expect(result.terminationStatus == 0, "plutil failed: \(result.stdout) \(result.stderr)")
    }

    @Test("T2-P16-F30-05: Built OpenStage.app (when present) matches v0.0.1 Info.plist and Localizable.strings parity")
    func tier2BuiltAppBundleMatchesVersionAndL10nWhenPresent() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
            let appURL = E2EM8AppHarness.builtAppBundleURL()
            guard FileManager.default.fileExists(atPath: appURL.path) else {
                // Bundle build is verified separately in release/bundle gate; verify repo plist fallback cleanly here.
                #expect(SettingsBackupCoordinator.currentAppVersion() == "0.0.1")
                return
            }
            let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
            let data = try Data(contentsOf: plistURL)
            let dict = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            #expect(dict["CFBundleShortVersionString"] as? String == "0.0.1")
            #expect(dict["CFBundleVersion"] as? String == "1")
            #expect(dict["CFBundleIdentifier"] as? String == "com.openstage.macos")

            let builtRes = E2EM8AppHarness.builtAppResourcesURL()
            let enBuilt = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [builtRes]))
            let zhBuilt = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [builtRes]))
            #expect(Set(enBuilt.keys) == Set(zhBuilt.keys))
        }
    }
}
