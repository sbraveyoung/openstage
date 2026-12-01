@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import SwiftUI
import Testing

private final class MockHTTPTransport: HTTPTransporting, @unchecked Sendable {
    enum Behavior: Sendable {
        case success(statusCode: Int, body: Data)
        case failure(Error)
    }

    var behavior: Behavior
    private(set) var capturedRequests: [URLRequest] = []

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        switch behavior {
        case let .success(statusCode, body):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://api.openai.com/v1/chat/completions")!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (body, response)
        case let .failure(error):
            throw error
        }
    }
}

@Suite("M4A Glass Foundation, Onboarding, 14 Settings Panels & AppContainer Wiring")
@MainActor
struct M4AGlassOnboardingSettingsTests {
    @Test("GlassSurface environment fallback key, AppIconLoader, and localized KeyRecorder defaults")
    func glassSurfaceAppIconAndKeyRecorderDefaults() {
        let env = EnvironmentValues()
        #expect(env.openStageForceVisualEffectFallback == false)

        var overridden = env
        overridden.openStageForceVisualEffectFallback = true
        #expect(overridden.openStageForceVisualEffectFallback == true)

        let resourcesDir = URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
        let icon = AppIconLoader.loadAppIcon(searchDirectories: [resourcesDir], allowSourceTreeFallback: false)
        #expect(icon != nil)
        #expect(AppIconLoader.loadAppIcon(allowSourceTreeFallback: true) != nil)

        let missingIcon = AppIconLoader.loadAppIcon(
            bundle: Bundle(for: M8AppTestHarness.self),
            searchDirectories: [FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString)")],
            allowSourceTreeFallback: false
        )
        #expect(missingIcon == nil)

        let recorderEN = KeyRecorderNSView(
            placeholder: L10n.string("common.record_shortcut", language: .english),
            recordingPrompt: L10n.string("common.type_shortcut", language: .english),
            forceVisualEffectFallback: true
        )
        #expect(recorderEN.displayedText == "Record Shortcut")
        recorderEN.beginRecording()
        #expect(recorderEN.displayedText == "Type Shortcut…")

        let recorderZH = KeyRecorderNSView(
            placeholder: L10n.string("common.record_shortcut", language: .simplifiedChinese),
            recordingPrompt: L10n.string("common.type_shortcut", language: .simplifiedChinese),
            forceVisualEffectFallback: true
        )
        #expect(recorderZH.displayedText == "录制快捷键")
        recorderZH.beginRecording()
        #expect(recorderZH.displayedText == "请按下快捷键…")
    }

    @Test("OnboardingWindowController and SettingsWindowController configure transparent Liquid Glass windows and render all views")
    func windowControllersAndAllPanelsRender() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let onboardingWC = harness.container.onboardingWindowController
        for lang in [AppLanguage.english, .simplifiedChinese] {
            harness.container.onboardingViewModel.selectedLanguage = lang
            for step in OnboardingStep.allCases {
                let win = onboardingWC.show(step: step)
                #expect(win.backgroundColor == .clear)
                #expect(win.isOpaque == false)
                #expect(win.minSize == NSSize(width: 740, height: 500))
                #expect(win.contentView != nil)
            }
        }
        onboardingWC.close()

        let settingsWC = harness.container.settingsWindowController
        for lang in [AppLanguage.english, .simplifiedChinese] {
            harness.container.settingsViewModel.setLanguageOverride(lang)
            for panel in SettingsPanelID.allCases {
                let win = settingsWC.show(panel: panel)
                #expect(win.titlebarAppearsTransparent == true)
                #expect(win.backgroundColor == .clear)
                #expect(win.isOpaque == false)
                #expect(win.toolbarStyle == .unified)
                #expect(win.minSize == NSSize(width: 880, height: 600))
                #expect(win.contentView != nil)
            }
        }
        settingsWC.close()
    }

    @Test("SnapWheelConfigRecord triggerModeRawValue persists and decodes legacy JSON as toggle")
    func snapWheelConfigRecordTriggerModePersistence() throws {
        let holdRecord = SnapWheelConfigRecord(triggerModeRawValue: "hold")
        let encoded = try JSONEncoder().encode(holdRecord)
        let decoded = try JSONDecoder().decode(SnapWheelConfigRecord.self, from: encoded)
        #expect(decoded.triggerModeRawValue == "hold")

        let legacyJSON = """
        {
          "schemaVersion": 1,
          "updatedAt": 0,
          "enableHaptics": true,
          "innerRingRadius": 72,
          "outerRingRadius": 160,
          "antiMisfireDwellMilliseconds": 90,
          "sectors": []
        }
        """
        let legacyDecoded = try JSONDecoder().decode(SnapWheelConfigRecord.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.triggerModeRawValue == "toggle")
    }

    @Test("SettingsViewModel Stage reorder, Bento tree edits, SnapWheel triggerMode/outerSectors, UserAction enablement, Custom Presets, and MagicKey sync")
    func settingsViewModelNewControlsAndMutations() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel

        // 1. Stage reorder + flash on switch
        let s2 = try await harness.container.stageManager.createStage(name: "Second", mode: .native, switchToNewStage: false)
        let firstID = harness.container.stageManager.stages[0].id
        #expect(harness.container.stageManager.stages.map(\.id) == [firstID, s2.id])
        vm.moveStage(id: s2.id, delta: -1)
        #expect(harness.container.stageManager.stages.map(\.id) == [s2.id, firstID])
        vm.setStagesBarFlashOnSwitch(true)
        #expect(harness.container.preferencesStore.stagesBarFlashOnSwitch == true)

        // 2. Bento visual tree & pinned-app editing
        let duplicated = try #require(vm.duplicateBentoPreset(id: TabbedLayoutPresetStore.dualSplitPresetID, newName: "Custom Dual"))
        #expect(duplicated.isBuiltIn == false)
        #expect(duplicated.isLockedStructure == false)
        let firstPaneID = try #require(duplicated.rootNode.allPaneIDs.first)
        let splitPaneID = try #require(vm.splitBentoPane(presetID: duplicated.id, paneID: firstPaneID, axis: .vertical))
        vm.updateBentoPaneMetadata(presetID: duplicated.id, paneID: splitPaneID, title: "Docs", pinnedBundleIDs: ["com.apple.Safari"])
        let updatedPreset = try #require(harness.container.tabbedPresetStore.preset(id: duplicated.id))
        #expect(updatedPreset.rootNode.paneCount == 3)
        let docsPane = try #require(updatedPreset.rootNode.allPaneDescriptors().first(where: { $0.id == splitPaneID }))
        #expect(docsPane.title == "Docs")
        #expect(docsPane.pinnedBundleIDs == ["com.apple.safari"])
        vm.removeBentoPane(presetID: duplicated.id, paneID: splitPaneID)
        #expect(harness.container.tabbedPresetStore.preset(id: duplicated.id)?.rootNode.paneCount == 2)

        var lockRetileNotified = 0
        let prevTilingCB = vm.callbacks.onTilingPreferencesChanged
        vm.callbacks.onTilingPreferencesChanged = {
            lockRetileNotified += 1
            prevTilingCB?()
        }
        vm.setBentoPresetLocked(true, presetID: duplicated.id)
        #expect(harness.container.tabbedPresetStore.preset(id: duplicated.id)?.isLockedStructure == true)
        #expect(lockRetileNotified == 1)
        vm.callbacks.onTilingPreferencesChanged = prevTilingCB

        // 3. SnapWheel triggerMode + outerSectors
        let customAction = UserActionRecord(name: "Run Toggle Bar", kind: .shortcut, target: "toggleStagesBar", shortcutIdentifier: "toggleStagesBar")
        vm.upsertUserAction(customAction)
        vm.setUserActionEnabled(false, id: customAction.id)
        #expect(harness.container.userActionLibrary.action(id: customAction.id)?.isEnabled == false)
        vm.setUserActionEnabled(true, id: customAction.id)
        #expect(harness.container.userActionLibrary.action(id: customAction.id)?.isEnabled == true)

        let outerSector = SnapWheelSector(
            orderIndex: 0,
            label: "Run Toggle Bar",
            action: .userAction(actionID: customAction.id, label: customAction.name)
        )
        vm.updateSnapWheelSettings(triggerMode: .hold, outerSectors: [outerSector])
        #expect(harness.container.snapWheelConfigStore.configuration.triggerMode == .hold)
        #expect(harness.container.snapWheelConfigStore.configuration.outerSectors.count == 1)

        // 4. Custom shortcut presets & 65 actions categorized cleanly
        let allCategorizedActions = ShortcutActionCategory.allCases.flatMap { category in
            ShortcutAction.allCases.filter { $0.category == category }
        }
        #expect(allCategorizedActions.count == 68)
        vm.saveCurrentShortcutPresetAsCustom(name: "Studio Preset")
        let savedCustom = try #require(vm.customShortcutPresets.first(where: { $0.name == "Studio Preset" }))
        vm.applyBuiltInShortcutPreset(.minimal)
        #expect(vm.activeShortcutPreset.id == BuiltInShortcutPresetKind.minimal.rawValue)
        vm.applyCustomShortcutPreset(id: savedCustom.id)
        #expect(vm.activeShortcutPreset.id == savedCustom.id)
        vm.deleteCustomShortcutPreset(id: savedCustom.id)
        #expect(vm.customShortcutPresets.isEmpty)

        // 5. MagicKeyConfiguration syncs into AppContainer.magicKeyManager
        let updatedMagic = MagicKeyConfiguration(
            isEnabled: true,
            superkeyModifiers: [.control, .option],
            doubleTapModifiers: .option,
            doubleTapWindow: 0.40,
            doubleTapAction: .showSnapWheel,
            hyperKeyCode: 79
        )
        vm.updateMagicKeyConfiguration(updatedMagic)
        #expect(harness.container.preferencesStore.magicKeyConfiguration == updatedMagic)
        #expect(harness.container.magicKeyManager.configuration == updatedMagic)

        // 6. AI privacy toggles & resetToDefaults
        vm.setAIExcludeHiddenWindows(true)
        vm.setAIOnlyActiveStage(true)
        #expect(harness.container.preferencesStore.aiExcludeHiddenWindows == true)
        #expect(harness.container.preferencesStore.aiOnlyActiveStage == true)
        harness.container.preferencesStore.resetToDefaults()
        #expect(harness.container.preferencesStore.stagesBarFlashOnSwitch == false)
        #expect(harness.container.preferencesStore.aiExcludeHiddenWindows == false)
        #expect(harness.container.preferencesStore.aiOnlyActiveStage == false)
        #expect(harness.container.preferencesStore.magicKeyConfiguration == MagicKeyConfiguration())
    }

    @Test("SettingsViewModel AI Test Connection reports missing key, HTTP 200 success, HTTP 401 failure, and local loopback allowance")
    func aiTestConnectionPaths() async throws {
        let suite = "com.openstage.m4a.aitest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStage-AITest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let http = MockHTTPTransport(behavior: .success(statusCode: 200, body: Data("{}".utf8)))
        let secretStore = InMemorySecretStore()
        let transport = BYOAIStagingTransport(secretStore: secretStore, httpTransport: http)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = SettingsViewModel(
            preferencesStore: SettingsPreferencesStore(userDefaults: defaults),
            backupCoordinator: harness.container.settingsBackupCoordinator,
            permissionsManager: harness.permissionsManager,
            launchAtLogin: harness.container.settingsViewModel.launchAtLogin,
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            monitorManager: harness.container.monitorManager,
            monitorNicknameStore: harness.container.monitorNicknameStore,
            displaySpacingConfig: harness.container.displaySpacingConfig,
            savedSetupLibrary: harness.container.savedSetupLibrary,
            workspaceRestoreEngine: harness.container.workspaceRestoreEngine,
            continuityCoordinator: harness.container.continuityCoordinator,
            snapWheelConfigStore: harness.container.snapWheelConfigStore,
            snapWheelEditorPresenter: harness.container.snapWheelEditorPresenter,
            switcherController: harness.container.switcherController,
            tabbedPresetStore: harness.container.tabbedPresetStore,
            aiStagingManager: harness.container.aiStagingManager,
            aiPromptLibrary: AIPromptLibrary(paths: paths),
            byoAITransport: transport,
            userActionLibrary: harness.container.userActionLibrary,
            userActionRunner: harness.container.userActionRunner,
            appRoutingRuleStore: harness.container.appRoutingRuleStore,
            popupApps: harness.container.popupApps,
            stageExcludedApps: harness.container.stageExcludedApps,
            tileIgnoredApps: harness.container.tileIgnoredApps,
            windowBehaviorRules: harness.container.windowBehaviorRules,
            stageWindowPolicy: harness.container.stageWindowPolicy,
            shortcutPresetStore: harness.container.shortcutPresetStore,
            hotkeyRouter: harness.container.hotkeyRouter,
            symbolicHotKeyGuard: harness.container.symbolicHotKeyGuard,
            trackpadMonitor: harness.container.rawTrackpadGestureMonitor,
            multitouchWatcher: harness.multitouchWatcher
        )

        // 1. Missing API key for OpenAI fails before network call
        vm.selectAIProvider(.openAI)
        #expect(await vm.testAIConnection() == false)
        #expect(vm.aiConnectionTestSucceeded == false)
        #expect(http.capturedRequests.isEmpty)

        // 2. Saved API key + HTTP 200 succeeds
        vm.saveAIAPIKey("sk-test-valid")
        #expect(await vm.testAIConnection() == true)
        #expect(vm.aiConnectionTestSucceeded == true)
        #expect(http.capturedRequests.count == 1)

        // 3. HTTP 401 fails clearly
        http.behavior = .success(statusCode: 401, body: Data("unauthorized".utf8))
        #expect(await vm.testAIConnection() == false)
        #expect(vm.aiConnectionTestSucceeded == false)

        // 4. Local loopback OpenAI-compatible allows unauthenticated connection test
        http.behavior = .success(statusCode: 200, body: Data("{}".utf8))
        vm.selectAIProvider(.openAICompatible)
        vm.aiEndpointURLInput = "http://127.0.0.1:11434/v1/chat/completions"
        #expect(await vm.testAIConnection() == true)
        #expect(vm.aiConnectionTestSucceeded == true)
    }

    @Test("AppContainer wires SnapWheel UserAction execution, Switcher app launch, displayModeOverride immediate retile, and StagesBar flashOnSwitch")
    func appContainerUICallbacksAndRetile() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pid: pid_t = 7701
        let wid = WindowID(77011)
        let originalFrame = CGRect(x: 100, y: 120, width: 640, height: 480)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Note", frame: originalFrame, isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stage1ID)

        // 1. LiveSnapWheelActionExecutor runs UserActionRecord via UserActionRunner
        let actionRecord = UserActionRecord(name: "Toggle Bar", kind: .shortcut, target: "toggleStagesBar", shortcutIdentifier: "toggleStagesBar")
        try harness.container.userActionLibrary.upsertAction(actionRecord, persist: true)
        let ranUserAction = await harness.container.snapWheelActionExecutor.execute(
            .userAction(actionID: actionRecord.id, label: actionRecord.name),
            targetWindowID: wid,
            monitor: nil
        )
        #expect(ranUserAction == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.container.lastDispatchedShortcutAction == .toggleStagesBar)

        // 2. SwitcherController has cached installedAppProvider & onLaunchInstalledApp switching stage
        #expect(harness.container.switcherController.installedAppProvider != nil)
        #expect(harness.container.switcherController.onLaunchInstalledApp != nil)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage Two", mode: .native, switchToNewStage: false)
        let appItem = SwitcherAppItem(
            bundleIdentifier: "com.apple.TextEdit",
            name: "TextEdit",
            bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
            score: 100
        )
        let launched = await harness.container.switcherController.onLaunchInstalledApp?(appItem, stage2.id)
        #expect(launched == true)
        #expect(harness.container.stageManager.activeStageID == stage2.id)
        _ = try await harness.container.stageManager.switchToStage(stage1ID, reason: .userAction)

        // 3. setDisplayModeOverride(.bentoBox) immediately retiles even when Auto-BSP is off; nil restores native frame
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == false)
        let primaryMonitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let beforeOverrideWrites = harness.axClient.setFrameHistory.count
        harness.container.settingsViewModel.setDisplayModeOverride(.bentoBox, forStableKey: primaryMonitorKey)
        for _ in 0..<30 where harness.axClient.setFrameHistory.count <= beforeOverrideWrites {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(harness.axClient.setFrameHistory.count > beforeOverrideWrites)

        let afterBentoWrites = harness.axClient.setFrameHistory.count
        harness.container.settingsViewModel.setDisplayModeOverride(nil, forStableKey: primaryMonitorKey)
        for _ in 0..<30 where harness.axClient.setFrameHistory.count <= afterBentoWrites {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(harness.axClient.setFrameHistory.last?.frame == originalFrame)

        // 4. stagesBarFlashOnSwitch flashes StagesBar visible on shortcut stage switch into populated Bento stage and auto-hides after delay
        var barConfig = harness.container.preferencesStore.stagesBarConfiguration
        barConfig.autoHideDelay = .milliseconds(100)
        harness.container.settingsViewModel.updateStagesBarConfiguration(barConfig)

        let bentoStage = try await harness.container.stageManager.createStage(name: "Populated Bento", mode: .bentoBox, switchToNewStage: false)
        let pidBento: pid_t = 7702
        let widBento = WindowID(77021)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false),
            RunningApplicationDescriptor(pid: pidBento, bundleIdentifier: "com.example.docs", localizedName: "Docs", isRegularActivationPolicy: true, isHidden: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widBento, pid: pidBento, title: "Docs Window", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: pidBento)
        await harness.container.windowTracker.refreshAll()
        _ = try await harness.container.stageManager.assignWindow(widBento, toStageID: bentoStage.id)

        harness.container.stagesBarController.hide()
        #expect(harness.container.stagesBarController.visibilityState.isVisible == false)
        harness.container.settingsViewModel.setStagesBarFlashOnSwitch(true)
        _ = try await harness.container.stageManager.switchToStage(bentoStage.id, reason: .shortcut)
        #expect(harness.container.stagesBarController.visibilityState.isVisible == true)

        // Wait for retile + hideDelay (max(450ms, 100ms)) to elapse and confirm auto-hide fires cleanly
        for _ in 0..<40 where harness.container.stagesBarController.visibilityState.isVisible {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(harness.container.stagesBarController.visibilityState.isVisible == false)

        // 5. Editing live Bento preset pane metadata updates active pane state while keeping assigned windows
        let customBento = try #require(
            harness.container.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.dualSplitPresetID,
                newName: "Live Metadata Preset"
            )
        )
        harness.container.settingsViewModel.assignBentoPresetToActiveStage(customBento.id)
        try await Task.sleep(for: .milliseconds(80))
        let targetPaneID = try #require(customBento.rootNode.allPaneIDs.first)
        harness.container.settingsViewModel.updateBentoPaneMetadata(
            presetID: customBento.id,
            paneID: targetPaneID,
            title: "Updated Pane Title",
            pinnedBundleIDs: ["com.example.docs"]
        )
        for _ in 0..<30 where !harness.container.presetPaneTabOverlayController.activeModels.values.contains(where: { $0.paneTitle == "Updated Pane Title" }) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let refreshedModel = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first { $0.paneTitle == "Updated Pane Title" }
        )
        #expect(refreshedModel.launcherState.suggestedBundleIDs == ["com.example.docs"])
        #expect(refreshedModel.tabs.contains { $0.windowID == widBento })
    }

    @Test("SettingsViewModel.resetAllSettings resets MagicKeyManager, stagesBarFlashOnSwitch, and clears displayModeOverrides with native frame restore")
    func resetAllSettingsSyncsMagicKeyFlashAndDisplayModeOverrides() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pid: pid_t = 7711
        let wid = WindowID(77111)
        let originalFrame = CGRect(x: 120, y: 140, width: 640, height: 480)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Reset Note", frame: originalFrame, isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stage1ID)

        let vm = harness.container.settingsViewModel
        let primaryMonitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)

        let customMagic = MagicKeyConfiguration(
            isEnabled: true,
            superkeyModifiers: [.control, .option],
            doubleTapModifiers: .command,
            doubleTapWindow: 0.35,
            doubleTapAction: .showSwitcher,
            hyperKeyCode: 79
        )
        vm.updateMagicKeyConfiguration(customMagic)
        vm.setStagesBarFlashOnSwitch(true)

        let beforeOverrideWrites = harness.axClient.setFrameHistory.count
        vm.setDisplayModeOverride(.tabbedLayout, forStableKey: primaryMonitorKey)
        for _ in 0..<30 where harness.axClient.setFrameHistory.count <= beforeOverrideWrites {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(harness.container.preferencesStore.displayModeOverrides[primaryMonitorKey] == .tabbedLayout)
        #expect(harness.container.magicKeyManager.configuration == customMagic)
        #expect(vm.magicKeyConfiguration == customMagic)
        #expect(harness.container.preferencesStore.stagesBarFlashOnSwitch == true)

        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)

        vm.resetAllSettings()
        for _ in 0..<40 where harness.container.presetPaneTabOverlayController.isShowing {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)

        // Reset restores springAnimationEnabled = true; in headless harness (enableDisplayLink == false),
        // step tileAnimator until spring convergence flushes the restored native frame to AX.
        for _ in 0..<240 where harness.container.tileAnimator.isAnimating {
            harness.container.tileAnimator.step(dt: 1.0 / 60.0)
        }
        for _ in 0..<30 where harness.axClient.setFrameHistory.last?.frame != originalFrame {
            try await Task.sleep(for: .milliseconds(20))
        }

        let defaultMagic = MagicKeyConfiguration()
        #expect(harness.container.preferencesStore.magicKeyConfiguration == defaultMagic)
        #expect(harness.container.magicKeyManager.configuration == defaultMagic)
        #expect(vm.magicKeyConfiguration == defaultMagic)
        #expect(harness.container.preferencesStore.stagesBarFlashOnSwitch == false)
        #expect(harness.container.preferencesStore.displayModeOverrides.isEmpty)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides().isEmpty)
        #expect(harness.axClient.setFrameHistory.last?.frame == originalFrame)
    }

    @Test("OnboardingViewModel tracks lastStatusIsError accurately on status errors")
    func onboardingViewModelStatusErrorTone() {
        struct FailingLaunchError: LocalizedError {
            var errorDescription: String? { "LaunchItem denied" }
        }
        @MainActor
        final class FailingLaunchAtLogin: LaunchAtLoginControlling {
            var isEnabled: Bool = false
            var statusDescription: String { "denied" }
            func refresh() {}
            func setEnabled(_ enabled: Bool) throws { throw FailingLaunchError() }
            func openSystemSettings() {}
        }

        let suite = "com.openstage.m4a.onboarding.err.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = OnboardingViewModel(
            permissionsManager: PermissionsManager(checker: FakeTCCChecker(), observeSystemNotifications: false),
            launchAtLogin: FailingLaunchAtLogin(),
            shortcutPresetStore: ShortcutPresetStore(userDefaults: defaults),
            preferencesStore: SettingsPreferencesStore(userDefaults: defaults)
        )
        #expect(vm.lastStatusIsError == false)
        vm.setLaunchAtLogin(true)
        #expect(vm.lastStatusMessage == "LaunchItem denied")
        #expect(vm.lastStatusIsError == true)

        vm.applyQuickSetupPreset(.minimal)
        #expect(vm.lastStatusMessage == nil)
        #expect(vm.lastStatusIsError == false)
    }

    @Test("SettingsBackupCoordinator rejects invalid SnapWheel outerSectors action identifiers")
    func settingsBackupRejectsInvalidOuterSectorAction() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        var doc = harness.container.settingsBackupCoordinator.makeBackupDocument()
        doc.snapWheelConfig = SnapWheelConfigRecord(
            innerRingRadius: 72,
            outerRingRadius: 160,
            antiMisfireDwellMilliseconds: 90,
            sectors: [
                SnapWheelSectorRecord(orderIndex: 0, label: "Left", actionIdentifier: "snap:leftHalf"),
                SnapWheelSectorRecord(orderIndex: 1, label: "Right", actionIdentifier: "snap:rightHalf")
            ],
            outerSectors: [
                SnapWheelSectorRecord(orderIndex: 0, label: "Bad", actionIdentifier: "invalid:unknownAction")
            ]
        )
        let badURL = harness.rootURL.appendingPathComponent("bad-outer.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(doc).write(to: badURL)

        #expect(throws: Error.self) {
            _ = try harness.container.settingsBackupCoordinator.importBackup(from: badURL)
        }
    }

    @Test("en.lproj and zh-Hans.lproj preserve 100% key parity and matching printf format specifiers")
    func localizationParityAndPrintfSpecifiers() throws {
        let localizationsDir = URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Localizations", isDirectory: true)
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))

        #expect(enTable.keys.sorted() == zhTable.keys.sorted())

        let specifierRegex = try NSRegularExpression(pattern: "%(?:\\d+\\$)?[@dDuUxXoOfeEgGcCsSp]|%%")
        for key in enTable.keys.sorted() {
            let enVal = enTable[key]!
            let zhVal = zhTable[key]!
            let enSpecs = specifierRegex.matches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal)).map {
                String(enVal[Range($0.range, in: enVal)!])
            }
            let zhSpecs = specifierRegex.matches(in: zhVal, range: NSRange(zhVal.startIndex..., in: zhVal)).map {
                String(zhVal[Range($0.range, in: zhVal)!])
            }
            #expect(enSpecs == zhSpecs, "Printf specifier mismatch for key \(key): en=\(enSpecs) vs zh=\(zhSpecs)")
            #expect(!enVal.localizedCaseInsensitiveContains("paddle.com"), "Unexpected commercial marker in en key \(key)")
            #expect(!zhVal.localizedCaseInsensitiveContains("paddle.com"), "Unexpected commercial marker in zh key \(key)")
        }

        // Verify all 65 ShortcutAction cases, 38 TrackpadGesture cases, and 16 SnapZone cases have bilingual keys
        for action in ShortcutAction.allCases {
            let key = "shortcut.action.\(action.rawValue)"
            #expect(enTable[key]?.isEmpty == false, "Missing en localization for \(key)")
            #expect(zhTable[key]?.isEmpty == false, "Missing zh-Hans localization for \(key)")
        }
        for gesture in TrackpadGesture.allCases {
            let key = "trackpad.gesture.\(gesture.rawValue)"
            #expect(enTable[key]?.isEmpty == false, "Missing en localization for \(key)")
            #expect(zhTable[key]?.isEmpty == false, "Missing zh-Hans localization for \(key)")
        }
        for zone in SnapZone.allCases {
            let key = "snap_zone.\(zone.rawValue)"
            #expect(enTable[key]?.isEmpty == false, "Missing en localization for \(key)")
            #expect(zhTable[key]?.isEmpty == false, "Missing zh-Hans localization for \(key)")
        }
        #expect(enTable["settings.bento_box.copy_name_format"]?.isEmpty == false)
        #expect(zhTable["settings.bento_box.copy_name_format"]?.isEmpty == false)
        #expect(enTable["settings.bento_box.default_pane_name"]?.isEmpty == false)
        #expect(zhTable["settings.bento_box.default_pane_name"]?.isEmpty == false)
    }
}
