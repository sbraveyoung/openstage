import AppKit
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import os
import Testing

@Suite("Tier 5 Adversarial Hardening E2E Verification", .serialized)
@MainActor
struct Tier5AdversarialHardeningE2ETests {
    @Test("T5-E2E-01: Switcher interception toggle & backup rollback while AX denied never suppresses system hotkeys")
    func t5SwitcherInterceptionZeroPulseAndRollbackE2E() async throws {
        let harness = E2EM8AppHarness(
            prefix: "t5-e2e-01",
            axGranted: false,
            enableLiveInputHooks: true
        )
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.container.hotkeyRouter.isStarted == true)
        #expect(!harness.eventTapManager.isRunning)

        harness.container.settingsViewModel.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)

        var doc = harness.container.settingsBackupCoordinator.makeBackupDocument(appVersion: "1.0.0")
        doc.generalPreferences.switcherConfig.interceptSystemSwitcherHotKeys = true
        try harness.container.settingsBackupCoordinator.applyBackupDocument(doc)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
    }

    @Test("T5-E2E-02: Switcher activeApp preview, gridColumns sync, live thumbnail toggle & workspace launchMissingApps E2E")
    func t5SwitcherPreviewGridThumbnailsAndWorkspaceConfigE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-e2e-02", axGranted: true, enableLiveInputHooks: true)
        defer { harness.teardown() }

        let wid = WindowID(55001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 550, bundleIdentifier: "com.e2e.active", localizedName: "ActiveE2E", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 550, title: "E2E Window", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 550)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        harness.container.preferencesStore.switcherDefaultScope = .activeApp
        harness.container.settingsViewModel.callbacks.onShowSwitcherPreview?()
        #expect(harness.container.switcherController.isShowing == true)
        #expect(harness.container.switcherController.flattenedItems.map(\.windowID) == [wid])
        harness.container.switcherController.dismiss()

        harness.container.settingsViewModel.setSwitcherGridColumns(3)
        #expect(harness.container.switcherController.gridColumns == 3)

        harness.container.preferencesStore.switcherEnableLiveThumbnails = false
        harness.container.settingsViewModel.callbacks.onSwitcherPreferencesChanged?()
        #expect(harness.container.switcherController.enableLiveThumbnails == false)

        harness.container.preferencesStore.workspaceLaunchMissingApps = false
        harness.container.settingsViewModel.callbacks.onWorkspaceRestoreConfigurationChanged?(
            harness.container.preferencesStore.currentWorkspaceRestoreConfiguration
        )
        #expect(harness.container.workspaceRestoreEngine.configuration.launchMissingApps == false)
    }

    @Test("T5-E2E-03: StagesBar drop failure, no-op tile undo guard & Bento/BSP overlay lifecycle E2E")
    func t5StagesBarDropNoOpUndoAndOverlayLifecycleE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-e2e-03", axGranted: true)
        defer { harness.teardown() }

        let wid1 = WindowID(66001)
        let wid2 = WindowID(66002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 660, bundleIdentifier: "com.e2e.tile", localizedName: "TileE2E", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid1, pid: 660, title: "T1", frame: CGRect(x: 0, y: 25, width: 900, height: 900), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wid2, pid: 660, title: "T2", frame: CGRect(x: 900, y: 25, width: 900, height: 900), isMain: false, isFocused: false)
        ], for: 660)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let activeStageID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        let missingDrop = await harness.container.stagesBarController.handleDrop(
            StagesBarDragPayload(windowID: WindowID(999999), sourceStageID: activeStageID),
            ontoStage: StageID()
        )
        #expect(missingDrop == false)

        let nonexistentWindowValidStageDrop = await harness.container.stagesBarController.handleDrop(
            StagesBarDragPayload(windowID: WindowID(999999), sourceStageID: activeStageID),
            ontoStage: stage2.id
        )
        #expect(nonexistentWindowValidStageDrop == false)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.isEmpty == true)

        _ = try await harness.container.stageManager.assignWindow(wid1, toStageID: activeStageID)
        await harness.container.dispatchShortcutAction(.swapTileLeft)
        #expect(harness.container.layoutUndoStack.undoCount == 0)

        _ = try await harness.container.stageManager.assignWindow(wid2, toStageID: activeStageID)
        await harness.container.dispatchShortcutAction(.retileStage)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)

        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)

        let validWindowDrop = await harness.container.stagesBarController.handleDrop(
            StagesBarDragPayload(windowID: wid1, sourceStageID: activeStageID),
            ontoStage: stage2.id
        )
        #expect(validWindowDrop == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wid1) == true)
    }

    @Test("T5-E2E-04: BYOAIStagingTransport .openAICompatible /responses & trailing-slash normalization matches connection tests")
    func t5OpenAICompatibleResponsesAndTrailingSlashParityE2E() async throws {
        // 1. Verify unified URL normalization across Transport, SettingsViewModel, and AIStagingPanelController.
        let endpointCases: [(input: String, expected: String)] = [
            ("https://local-proxy.example/v1/responses/", "https://local-proxy.example/v1/responses"),
            ("https://local-proxy.example/v1/responses", "https://local-proxy.example/v1/responses"),
            ("https://local-proxy.example/v1/chat/completions/", "https://local-proxy.example/v1/chat/completions"),
            ("https://local-proxy.example/v1/", "https://local-proxy.example/v1/chat/completions"),
            ("https://local-proxy.example/", "https://local-proxy.example/v1/chat/completions")
        ]
        for (input, expected) in endpointCases {
            let transportURL = try BYOAIStagingTransport.resolveEndpointURL(
                provider: .openAICompatible,
                endpointURLString: input
            )
            let settingsURL = try SettingsViewModel.resolveAITestEndpointURL(
                provider: .openAICompatible,
                endpointURLString: input
            )
            let panelURL = try AIStagingViewModel.resolveTestEndpointURL(
                provider: .openAICompatible,
                endpointURLString: input
            )
            #expect(transportURL.absoluteString == expected)
            #expect(settingsURL.absoluteString == expected)
            #expect(panelURL.absoluteString == expected)
        }

        let explicitResponsesBase = try BYOAIStagingTransport.resolveEndpointURL(
            provider: .openAICompatible,
            endpointURLString: "https://local-proxy.example/v1/",
            useOpenAIResponsesAPI: true
        )
        #expect(explicitResponsesBase.absoluteString == "https://local-proxy.example/v1/responses")

        // 2. End-to-end execution via E2EM7Harness + E2EFakeHTTPTransport on trailing-slash /responses/
        let m7 = E2EM7Harness(prefix: "t5-e2e-04-m7", useFakeStagingTransport: false)
        defer { m7.teardown() }
        try await m7.bootstrap()
        try m7.byoTransport.saveAPIKey("sk-compat-e2e-key", for: .openAICompatible)

        try m7.httpTransport.enqueueResponse(
            jsonObject: [
                "output": [
                    [
                        "content": [
                            [
                                "type": "output_text",
                                "text": "```json\n{\"summary\":\"ok\",\"actions\":[]}\n```"
                            ]
                        ]
                    ]
                ],
                "usage": ["input_tokens": 42, "output_tokens": 11]
            ]
        )

        let plan = try await m7.aiManager.preparePlan(
            prompt: "Verify layout",
            providerOverride: .openAICompatible,
            endpointOverride: "https://local-proxy.example/v1/responses/",
            modelOverride: "gpt-4.1-mini"
        )
        #expect(plan.summary == "ok")

        let snapshot = m7.aiManager.captureSnapshot()
        try m7.httpTransport.enqueueResponse(
            jsonObject: [
                "output_text": "{\"summary\":\"via flag\",\"actions\":[]}"
            ]
        )
        let flaggedResponse = try await m7.byoTransport.sendStagingRequest(
            AIStagingTransportRequest(
                provider: .openAICompatible,
                endpointURLString: "https://local-proxy.example/v1/",
                modelIdentifier: "gpt-4.1-mini",
                userPrompt: "Flagged Responses API",
                snapshot: snapshot,
                useOpenAIResponsesAPI: true
            )
        )
        #expect(flaggedResponse.plan.summary == "via flag")

        #expect(m7.httpTransport.recordedRequests.count == 2)
        for req in m7.httpTransport.recordedRequests {
            #expect(req.url?.absoluteString == "https://local-proxy.example/v1/responses")
            let bodyData = try #require(req.httpBody)
            let bodyDict = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(bodyDict["input"] != nil)
            #expect(bodyDict["max_output_tokens"] != nil)
            #expect(bodyDict["messages"] == nil)
            #expect(bodyDict["max_tokens"] == nil)
        }

        // 3. SettingsViewModel & AIStagingPanelController Test Connection parity
        let m8 = E2EM8AppHarness(prefix: "t5-e2e-04-m8", useFakeAITransport: false)
        defer { m8.teardown() }
        await m8.start()

        let vm = m8.settingsViewModel
        vm.selectAIProvider(.openAICompatible)
        vm.aiEndpointURLInput = "https://local-proxy.example/v1/responses/"
        vm.aiModelInput = "gpt-4.1-mini"
        vm.saveAIProviderConfig()
        vm.saveAIAPIKey("sk-compat-ui-key")

        try m8.httpTransport.enqueueResponse(jsonObject: ["id": "resp_test_1"])
        #expect(await vm.testAIConnection() == true)

        try m8.httpTransport.enqueueResponse(jsonObject: ["id": "resp_test_2"])
        let panelVM = m8.container.aiStagingPanelController.viewModel
        panelVM.syncFromDependencies()
        #expect(await panelVM.testConnection() == true)

        #expect(m8.httpTransport.recordedRequests.count == 2)
        for req in m8.httpTransport.recordedRequests {
            #expect(req.url?.absoluteString == "https://local-proxy.example/v1/responses")
            let bodyData = try #require(req.httpBody)
            let bodyDict = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(bodyDict["input"] as? String == "ping")
            #expect(bodyDict["max_output_tokens"] as? Int == 16)
            #expect(bodyDict["messages"] == nil)
            #expect(bodyDict["max_tokens"] == nil)
        }
    }

    @Test("T5-E2E-05: AIStaging privacy toggles filter hidden apps and inactive stages and survive SettingsBackup round-trip")
    func t5AIStagingPrivacyTogglesAndBackupRoundTripE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-e2e-05", axGranted: true)
        defer { harness.teardown() }

        let widVisible = WindowID(75001)
        let widHidden = WindowID(75002)
        let widStage2 = WindowID(75003)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: 751,
                bundleIdentifier: "com.e2e.visible",
                localizedName: "VisibleApp",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: 752,
                bundleIdentifier: "com.e2e.hidden",
                localizedName: "HiddenApp",
                isRegularActivationPolicy: true,
                isHidden: true,
                isActive: false
            ),
            RunningApplicationDescriptor(
                pid: 753,
                bundleIdentifier: "com.e2e.stage2",
                localizedName: "Stage2App",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widVisible, pid: 751, title: "Active Visible", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 751)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widHidden, pid: 752, title: "Hidden Secret", frame: CGRect(x: 60, y: 60, width: 700, height: 500))
        ], for: 752)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widStage2, pid: 753, title: "Inactive Stage Doc", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: 753)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Private Stage 2", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(widVisible, toStageID: stage1.id)
        try await harness.container.stageManager.assignWindow(widHidden, toStageID: stage1.id)
        try await harness.container.stageManager.assignWindow(widStage2, toStageID: stage2.id)

        // Default: both filters OFF -> all 3 windows and 2 stages appear.
        let baselineSnap = harness.container.aiStagingManager.captureSnapshot()
        #expect(Set(baselineSnap.windows.map(\.windowID)) == Set([widVisible, widHidden, widStage2]))
        #expect(baselineSnap.stages.count == 2)

        // Enable both privacy toggles via SettingsViewModel.
        let vm = harness.container.settingsViewModel
        vm.setAIExcludeHiddenWindows(true)
        vm.setAIOnlyActiveStage(true)
        #expect(harness.container.aiStagingManager.privacyOptions.excludeHiddenWindows == true)
        #expect(harness.container.aiStagingManager.privacyOptions.onlyActiveStage == true)

        let filteredSnap = harness.container.aiStagingManager.captureSnapshot()
        #expect(filteredSnap.windows.map(\.windowID) == [widVisible])
        #expect(filteredSnap.stages.map(\.stageID) == [stage1.id])
        #expect(filteredSnap.runningAppBundleIDs == ["com.e2e.visible"])

        // Export backup -> reset -> re-import into fresh harness.
        let backupURL = harness.workspace.paths.rootURL.appendingPathComponent("ai-privacy-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        // Toggle back to false -> restores full visibility.
        vm.setAIExcludeHiddenWindows(false)
        vm.setAIOnlyActiveStage(false)
        let restoredSnap = harness.container.aiStagingManager.captureSnapshot()
        #expect(Set(restoredSnap.windows.map(\.windowID)) == Set([widVisible, widHidden, widStage2]))
        #expect(restoredSnap.stages.count == 2)

        try harness.backupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.aiStagingManager.privacyOptions.excludeHiddenWindows == false)
        #expect(harness.container.aiStagingManager.privacyOptions.onlyActiveStage == false)

        let freshHarness = E2EM8AppHarness(prefix: "t5-e2e-05-fresh", axGranted: true)
        defer { freshHarness.teardown() }
        await freshHarness.start()
        _ = try freshHarness.backupCoordinator.importBackup(from: backupURL)

        #expect(freshHarness.preferencesStore.aiExcludeHiddenWindows == true)
        #expect(freshHarness.preferencesStore.aiOnlyActiveStage == true)
        #expect(freshHarness.container.aiStagingManager.privacyOptions.excludeHiddenWindows == true)
        #expect(freshHarness.container.aiStagingManager.privacyOptions.onlyActiveStage == true)
    }

    @Test("T5-E2E-06: Restarting StageManager with pending .miniaturizeHide journal unminiaturizes shared-PID windows on switch back")
    func t5PostRestartIntraAppAXUnminiaturizeRecoveryE2E() async throws {
        let workspace = E2ETempWorkspace(prefix: "t5-e2e-06")
        defer { workspace.cleanup() }

        let sharedPID: pid_t = 601
        let w1 = WindowID(60111)
        let w2 = WindowID(60112)
        let monitor = E2ELayoutFixtures.makeMonitor()

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: sharedPID, title: "Stage A Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: sharedPID, title: "Stage B Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 700, height: 500))
        ], for: sharedPID)
        let appVisibility = E2EFakeAppVisibilityDriver()
        let spaceBridge = WindowSpaceBridge(
            bridge: E2EFakeSkyLightBridge(
                capabilities: .unavailable,
                managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
            )
        )
        let t1 = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: sharedPID, title: "Stage A Doc", isFocused: true)
        let t2 = E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: sharedPID, title: "Stage B Doc")

        // Session 1: switch Stage A -> Stage B under .miniaturizeHide (AX-minimizing w1).
        let journal1 = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let vis1 = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVisibility)
        let stash1 = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal1, miniaturizer: vis1)
        let sm1 = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: stash1,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(windows: [t1, t2], focusedWindowID: w1),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal1
        )
        try await sm1.bootstrap()
        let stageA = try #require(sm1.stages.first)
        let stageB = try await sm1.createStage(name: "Stage B", switchToNewStage: false)
        try await sm1.assignWindow(w1, toStageID: stageA.id)
        try await sm1.assignWindow(w2, toStageID: stageB.id)

        _ = try await sm1.switchToStage(stageB.id, reason: .userAction)
        #expect(appVisibility.hideCalls.isEmpty)
        #expect(try axClient.readWindowSnapshot(pid: sharedPID, windowID: w1)?.isMinimized == true)
        let persistedEntries = try journal1.pendingRescueEntries()
        #expect(persistedEntries.map(\.windowID) == [w1])
        #expect(persistedEntries.first?.stashMethod == .miniaturizeHide)

        // Session 2: Simulate OpenStage restart (no shutdownCleanly) with persisted StageStore + WindowStashJournal.
        let t1Minimized = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: sharedPID, title: "Stage A Doc", isMinimized: true)
        let journal2 = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let vis2 = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVisibility)
        let stash2 = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal2, miniaturizer: vis2)
        let sm2 = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: stash2,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(windows: [t1Minimized, t2], focusedWindowID: w2),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal2
        )
        defer { sm2.shutdownCleanly() }
        try await sm2.bootstrap()
        #expect(sm2.activeStageID == stageB.id)

        // Switch Stage B -> Stage A after restart: w1 MUST be unminimized via AX and w2 isolated cleanly.
        _ = try await sm2.switchToStage(stageA.id, reason: .userAction)
        #expect(appVisibility.hideCalls.isEmpty)
        let unminimizedW1 = axClient.minimizeHistory.contains { $0.minimized == false && $0.pid == sharedPID && $0.windowID == w1 }
        #expect(unminimizedW1)
        #expect(try axClient.readWindowSnapshot(pid: sharedPID, windowID: w1)?.isMinimized == false)
        #expect(try axClient.readWindowSnapshot(pid: sharedPID, windowID: w2)?.isMinimized == true)
        let remainingAfterSwitch = try journal2.pendingRescueEntries()
        #expect(!remainingAfterSwitch.contains { $0.windowID == w1 })
    }

    @Test("T5-E2E-07: Watchdog restores .alphaOffscreenHide parked frames and dead-window prune clears stale WindowStashJournal entries")
    func t5WatchdogOffscreenRescueAndDeadWindowJournalPruneE2E() async throws {
        // Part A: Watchdog crash rescue under .alphaOffscreenHide restores originalFrame + alpha.
        let workspaceA = E2ETempWorkspace(prefix: "t5-e2e-07-a")
        defer { workspaceA.cleanup() }

        let widParked = WindowID(74001)
        let pidParked: pid_t = 740
        let originalFrame = CGRect(x: 120, y: 140, width: 800, height: 600)
        let parkedFrame = CGRect(x: 1918, y: 1078, width: 800, height: 600)
        let displayBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: widParked, pid: pidParked, title: "Parked", frame: parkedFrame)
        ], for: pidParked)
        let frameParker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == widParked ? pidParked : nil },
            frameLookup: { _ in nil },
            displaysProvider: { [displayBounds] }
        )

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .alphaOnly, managedDisplays: [])
        fakeBridge.configure { $0.windowAlphas[widParked] = 0.0 }

        let journal = WindowStashJournal(
            paths: workspaceA.paths,
            durableFile: workspaceA.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        try journal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: widParked,
                    pid: pidParked,
                    stashMethod: .alphaOffscreenHide,
                    originalFrame: PersistedRect(originalFrame),
                    originalAlpha: 1.0
                )
            ],
            stashSpaceID: nil,
            method: .alphaOffscreenHide
        )

        let config = WatchdogCLIArguments(
            parentPID: 9999,
            journalURL: workspaceA.paths.windowStashJournalURL,
            lockURL: workspaceA.paths.windowStashLockURL
        )
        let rescueReport = try WatchdogEntryHandler.performRescue(
            config: config,
            skyLight: fakeBridge,
            fileLock: E2EInMemoryFileLock(),
            durableFile: workspaceA.durableFile,
            frameParker: frameParker,
            waitForLock: false
        )
        #expect(rescueReport.rescuedWindowIDs == [widParked])
        #expect(rescueReport.failedWindowIDs.isEmpty)
        #expect(fakeBridge.snapshot().windowAlphas[widParked] == 1.0)
        #expect(axClient.setFrameHistory.last?.frame == originalFrame)
        #expect(try journal.pendingRescueEntries().isEmpty)

        // Part B: Dead-window prune removes dead stashed windows from Stage, WindowStashJournal, and destroys empty private space.
        let harness = E2EM8AppHarness(prefix: "t5-e2e-07-b", axGranted: true, skyLightCapabilities: .full)
        defer { harness.teardown() }

        let wAlive = WindowID(74101)
        let wDead = WindowID(74102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 741, bundleIdentifier: "com.e2e.alive", localizedName: "Alive", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 742, bundleIdentifier: "com.e2e.dead", localizedName: "Dead", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wAlive, pid: 741, title: "Alive", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 741)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDead, pid: 742, title: "Dead", frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        ], for: 742)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(wAlive, toStageID: stage1.id)
        try await harness.container.stageManager.assignWindow(wDead, toStageID: stage2.id)

        // Switch 1 -> 2 -> 1 so wDead is stashed into a private SkyLight space in WindowStashJournal.
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)

        let stashSID = try #require(harness.container.stashJournal.readJournal()?.stashSpaceID)
        #expect((try harness.container.stashJournal.pendingRescueEntries()).map(\.windowID) == [wDead])

        // Simulate wDead exiting while stashed (absent from WindowServer CGWindowList).
        let liveWindowInfoList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wAlive.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 40, y: 40, width: 800, height: 600).dictionaryRepresentation as NSDictionary
            ]
        ]
        let pruneResult = harness.container.pruneDeadStageWindows(from: liveWindowInfoList)
        #expect(pruneResult.removedFromStages == 1)
        #expect(pruneResult.removedFromStash == [wDead])
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.isEmpty == true)
        #expect(try harness.container.stashJournal.pendingRescueEntries().isEmpty)
        #expect(harness.skyLightBridge.snapshot().destroyedSpaces.contains(stashSID))
    }

    @Test("T5-E2E-08: SnapWheel .showSnapWheel toggles off when already open and rapid global middle-click release does not strand wheel")
    func t5SnapWheelToggleDismissalAndRapidMiddleClickRaceE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-e2e-08", axGranted: true)
        defer { harness.teardown() }
        await harness.start()

        // 1. In .toggle mode, dispatching .showSnapWheel twice opens then dismisses cleanly.
        harness.container.settingsViewModel.updateSnapWheelSettings(triggerMode: .toggle)
        #expect(harness.container.snapWheelController.isShowing == false)

        await harness.container.dispatchShortcutAction(.showSnapWheel)
        #expect(harness.container.snapWheelController.isShowing == true)

        await harness.container.dispatchShortcutAction(.showSnapWheel)
        #expect(harness.container.snapWheelController.isShowing == false)

        // 2. In .hold mode, if middle mouse button has already released (0) before deferred @MainActor show() executes,
        // SnapWheelController must NOT strand open with activeHoldSource == .none.
        let buttonsBox = OSAllocatedUnfairLock<Int>(initialState: 0)
        let controller = SnapWheelController(
            configStore: harness.container.snapWheelConfigStore,
            topologyProvider: harness.container.monitorManager,
            desktopExposure: harness.container.desktopExposureMonitor,
            actionExecutor: harness.container.snapWheelActionExecutor,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            pressedMouseButtonsProvider: { buttonsBox.withLock { $0 } }
        )
        defer { controller.teardown() }

        harness.container.settingsViewModel.updateSnapWheelSettings(triggerMode: .hold)

        // Simulate global monitor async hop where button already released before show() runs:
        buttonsBox.withLock { $0 = 0 }
        let fastReleaseShown = controller.toggle(
            atAppKitPoint: CGPoint(x: 600, y: 450),
            holdSource: .middleMouse,
            verifyHoldStillActive: true
        )
        #expect(fastReleaseShown == false)
        #expect(controller.isShowing == false)
        #expect(controller.activeHoldSource == .none)

        // When button IS still pressed at main-actor arrival, wheel opens with .middleMouse holdSource and releases cleanly.
        buttonsBox.withLock { $0 = 1 << 2 }
        let heldShown = controller.toggle(
            atAppKitPoint: CGPoint(x: 600, y: 450),
            holdSource: .middleMouse,
            verifyHoldStillActive: true
        )
        #expect(heldShown == true)
        #expect(controller.isShowing == true)
        #expect(controller.activeHoldSource == .middleMouse)

        buttonsBox.withLock { $0 = 0 }
        #expect(await controller.handleOtherMouseUp(buttonNumber: 2) == .cancelled)
        #expect(controller.isShowing == false)
    }

    @Test("T5-E2E-09: Corrupt persisted journals quarantine safely on startup and malformed/CJK openstage:// URLs never crash routing")
    func t5CorruptJournalQuarantineAndAdversarialURLResilienceE2E() async throws {
        let workspace = E2ETempWorkspace(prefix: "t5-e2e-09")
        defer { workspace.cleanup() }
        try workspace.paths.ensureDirectoriesExist()

        // 1. Write truncated/corrupt JSON into both stage-store.journal.json and window-stash.journal.json.
        try Data("{\"schemaVersion\":1,\"snapshot\":{".utf8).write(to: workspace.paths.stageStoreJournalURL)
        try Data("{corrupt-stash-journal".utf8).write(to: workspace.paths.windowStashJournalURL)

        let harness = E2EM8AppHarness(existingWorkspace: workspace)
        await harness.start()

        #expect(harness.container.stageManager.stages.count == 1)
        let rootEntries = try FileManager.default.contentsOfDirectory(atPath: workspace.paths.rootURL.path)
        #expect(rootEntries.contains { $0.hasPrefix("stage-store.journal.json.") && $0.hasSuffix(".corrupt") })
        #expect(rootEntries.contains { $0.hasPrefix("window-stash.journal.json.") && $0.hasSuffix(".corrupt") })
        #expect(try harness.container.stashJournal.pendingRescueEntries().isEmpty)

        let created = try await harness.container.stageManager.createStage(name: "Recovered", mode: .bentoBox, switchToNewStage: false)
        harness.teardown(cleanupWorkspace: false)

        let reloadedHarness = E2EM8AppHarness(existingWorkspace: workspace)
        defer { reloadedHarness.teardown() }
        await reloadedHarness.start()
        #expect(reloadedHarness.container.stageManager.stages.contains { $0.id == created.id && $0.name == "Recovered" })

        // 2. Adversarial & CJK openstage:// URL routing
        #expect(throws: URLRouteError.unknownHost("unknown-host")) {
            _ = try reloadedHarness.urlRouter.parse(URL(string: "openstage://unknown-host")!)
        }
        #expect(throws: URLRouteError.missingRequiredParameter("id|name|index")) {
            _ = try reloadedHarness.urlRouter.parse(URL(string: "openstage://stage/switch")!)
        }
        #expect(throws: URLRouteError.invalidParameterValue(name: "index", value: "-1")) {
            _ = try reloadedHarness.urlRouter.parse(URL(string: "openstage://stage/switch?index=-1")!)
        }
        #expect(throws: URLRouteError.self) {
            _ = try reloadedHarness.urlRouter.parse(URL(string: "openstage://")!)
        }

        // Out-of-range stage index parses cleanly and never crashes or corrupts active stage.
        let initialActiveID = reloadedHarness.container.stageManager.activeStageID
        #expect(reloadedHarness.handleIncomingURL("openstage://stage/switch?index=999") == true)
        await Task.yield()
        #expect(reloadedHarness.container.stageManager.activeStageID == initialActiveID)

        // CJK percent-encoded workspace name decodes UTF-8 accurately.
        let cjkURL = try #require(URL(string: "openstage://workspace/restore?name=%E5%B7%A5%E4%BD%9C%E5%8C%BA"))
        let cjkRoute = try reloadedHarness.urlRouter.parse(cjkURL)
        #expect(cjkRoute == .restoreWorkspace(id: nil, name: "工作区"))
        #expect(reloadedHarness.handleIncomingURL(cjkURL) == true)
    }
}

// MARK: - Tier 5 Phase 2 Adversarial Hardening E2E Tests

private final class DelayedBatchAXClient: AXClientProviding, @unchecked Sendable {
    private let wrapped: E2EFakeAXClient
    private struct State: Sendable {
        var gateWindowID: WindowID?
        var releaseSemaphore: DispatchSemaphore?
        var entered = false
        var enteredContinuation: CheckedContinuation<Void, Never>?
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(wrapped: E2EFakeAXClient) {
        self.wrapped = wrapped
    }

    func armGate(for windowID: WindowID) -> DispatchSemaphore {
        let releaseSem = DispatchSemaphore(value: 0)
        lock.withLock { state in
            state.gateWindowID = windowID
            state.releaseSemaphore = releaseSem
            state.entered = false
            state.enteredContinuation = nil
        }
        return releaseSem
    }

    func waitUntilEntered() async {
        let alreadyEntered = lock.withLock { $0.entered }
        if alreadyEntered { return }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { state -> Bool in
                if state.entered { return true }
                state.enteredContinuation = continuation
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func isProcessTrusted() -> Bool { wrapped.isProcessTrusted() }
    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] { try wrapped.enumerateWindows(pid: pid) }
    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        try wrapped.readWindowSnapshot(pid: pid, windowID: windowID)
    }
    func readFocusedWindowID(pid: pid_t) throws -> WindowID? { try wrapped.readFocusedWindowID(pid: pid) }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        let (relSem, cont): (DispatchSemaphore?, CheckedContinuation<Void, Never>?) = lock.withLock { state in
            guard state.gateWindowID == windowID,
                  let rel = state.releaseSemaphore else {
                return (nil, nil)
            }
            state.gateWindowID = nil
            state.entered = true
            let c = state.enteredContinuation
            state.enteredContinuation = nil
            return (rel, c)
        }
        cont?.resume()
        if let relSem {
            _ = relSem.wait(timeout: .now() + .seconds(5))
        }
        return try wrapped.setWindowFrame(frame, pid: pid, windowID: windowID)
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws { try wrapped.raiseWindow(pid: pid, windowID: windowID) }
    func focusWindow(pid: pid_t, windowID: WindowID) throws { try wrapped.focusWindow(pid: pid, windowID: windowID) }
    func closeWindow(pid: pid_t, windowID: WindowID) throws { try wrapped.closeWindow(pid: pid, windowID: windowID) }
    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        try wrapped.setMinimized(minimized, pid: pid, windowID: windowID)
    }
    func setWindowFullscreen(_ fullscreen: Bool, pid: pid_t, windowID: WindowID) throws {
        try wrapped.setWindowFullscreen(fullscreen, pid: pid, windowID: windowID)
    }
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {
        try wrapped.setApplicationHidden(hidden, pid: pid)
    }
    func setApplicationFrontmost(pid: pid_t) throws {
        try wrapped.setApplicationFrontmost(pid: pid)
    }
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool {
        try wrapped.isEnhancedUserInterfaceEnabled(pid: pid)
    }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {
        try wrapped.setEnhancedUserInterfaceEnabled(enabled, pid: pid)
    }
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {
        try wrapped.attachObserver(pid: pid, onEvent: onEvent)
    }
    func detachObserver(pid: pid_t) throws {
        try wrapped.detachObserver(pid: pid)
    }
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? {
        wrapped.resolveWindowIDFromRemoteToken(token)
    }
}

@Suite("Tier 5 Phase 2 Adversarial Hardening E2E Tests", .serialized)
@MainActor
struct Tier5Phase2AdversarialHardeningE2ETests {

    private func waitUntil(
        timeoutSeconds: Double = 2.0,
        _ condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - T5-WHEEL-01 (T5-BUG-3)

    @Test("T5-WHEEL-01: SnapWheel execute(.openWindowStagesPicker) returns false when no window is targeted and true only when picker opens")
    func t5WheelOpenWindowStagesPickerReturnValue() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-wheel-01", axGranted: true)
        defer { harness.teardown() }
        await harness.start()

        // No windows tracked / focused -> must return false and picker remains hidden
        let missingResult = await harness.container.snapWheelActionExecutor.execute(
            .openWindowStagesPicker,
            targetWindowID: nil,
            monitor: nil
        )
        #expect(missingResult == false)
        #expect(harness.container.windowStagesPickerController.isShowing == false)

        // Add a valid window -> execute with targetWindowID returns true and opens picker
        let wid = WindowID(81001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 810, bundleIdentifier: "com.t5.wheel", localizedName: "WheelApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 810, title: "Target", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 810)
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)

        let openedResult = await harness.container.snapWheelActionExecutor.execute(
            .openWindowStagesPicker,
            targetWindowID: wid,
            monitor: nil
        )
        #expect(openedResult == true)
        #expect(harness.container.windowStagesPickerController.isShowing == true)
        #expect(harness.container.windowStagesPickerController.activeWindowID == wid)
        harness.container.windowStagesPickerController.dismiss()
    }

    // MARK: - T5-RETILE-01 (T5-BUG-4 part 1)

    @Test("T5-RETILE-01: Mid-applyTargetFrames stage mutation is not absorbed into lastRetileStructureSignature and triggers follow-up auto-retile")
    func t5RetileMidAwaitMutationTriggersFollowUpAutoRetile() async throws {
        let workspace = E2ETempWorkspace(prefix: "t5-retile-01")
        defer { workspace.cleanup() }

        let rawAX = E2EFakeAXClient(trusted: true)
        let delayedAX = DelayedBatchAXClient(wrapped: rawAX)
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let fp = DisplayFingerprint(displayUUID: "MAIN-101-UUID", hardwareSerial: "SER-101", vendorID: 1, modelID: 1)
        let fingerprints: [CGDirectDisplayID: DisplayFingerprint] = [101: fp]
        let managedDisplay = E2ELayoutFixtures.makeMonitor(displayID: 101, index: 1, uuid: "MAIN-101-UUID", hardwareSerial: "SER-101", isMain: true)
        let runningApps = E2EFakeRunningApplicationProvider()
        let tcc = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let container = AppContainer(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            secretStore: InMemorySecretStore(),
            permissionsManager: PermissionsManager(checker: tcc, observeSystemNotifications: false),
            launchAtLoginManager: LaunchAtLoginManager(service: FakeLaunchAtLoginService()),
            singleInstanceCoordinator: SingleInstanceCoordinator(lock: FakeSingleInstanceLock(), transport: FakeSingleInstanceTransport()),
            symbolLoader: CustomSymbolLoader(searchDirectories: [E2EM8AppHarness.repositoryCustomSymbolsURL()]),
            userDefaults: workspace.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: delayedAX,
            skyLightBridge: E2EFakeSkyLightBridge(
                capabilities: .full,
                managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [managedDisplay])
            ),
            displayScreenReader: E2EFakeDisplayScreenReader(displays: displays),
            displaySerialReader: E2EFakeDisplayHardwareSerialReader(fingerprints: fingerprints),
            windowThumbnailProvider: E2EFakeWindowThumbnailProvider(),
            browserScripting: BrowserTabScripting(executor: E2EFakeAppleScriptExecutor()),
            aiTransport: E2EFakeAIStagingTransport(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false),
            carbonHotKeyManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: E2EFakeEventTapManager(),
            multitouchFrameProvider: E2EFakeMultitouchFrameProvider(),
            multitouchWatcher: E2EFakeMultitouchDeviceWatcher(),
            runningAppProvider: runningApps
        )
        defer { container.shutdown() }

        let w1 = WindowID(82001)
        let w2 = WindowID(82002)
        let w2InitialFrame = CGRect(x: 120, y: 120, width: 520, height: 420)
        runningApps.setApplications([
            RunningApplicationDescriptor(pid: 820, bundleIdentifier: "com.t5.retile1", localizedName: "RetileApp1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 821, bundleIdentifier: "com.t5.retile2", localizedName: "RetileApp2", isRegularActivationPolicy: true, isActive: false)
        ])
        rawAX.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 820, title: "W1", frame: CGRect(x: 40, y: 40, width: 600, height: 500), isMain: true, isFocused: true)
        ], for: 820)
        rawAX.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 821, title: "W2", frame: w2InitialFrame)
        ], for: 821)

        await container.start()
        container.preferencesStore.springAnimationEnabled = false
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        _ = try await container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await container.stageManager.moveWindow(w2, toStageID: stage2.id)
        try await Task.sleep(for: .milliseconds(160))

        // Arm gate on w1's setWindowFrame during retileActiveStage
        let w2CountBefore = rawAX.setFrameHistory.filter { $0.windowID == w2 }.count
        let releaseSem = delayedAX.armGate(for: w1)
        let retileTask = Task { @MainActor in
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }

        // Wait off-MainActor for applyTargetFrames -> setWindowFrame to enter
        await delayedAX.waitUntilEntered()

        // Mutate stage membership mid-applyTargetFrames await (move w2 from stage2 -> stage1 while w1 is being applied)
        try await container.stageManager.moveWindow(w2, toStageID: stageID)
        let w2CountMidAwait = rawAX.setFrameHistory.filter { $0.windowID == w2 }.count
        #expect(w2CountMidAwait == w2CountBefore)
        releaseSem.signal()
        await retileTask.value

        // Follow-up auto-retile must NOT be suppressed by post-yield signature stamping and must tile w2 within bounded delay
        let w2Tiled = await waitUntil(timeoutSeconds: 2.0) {
            rawAX.setFrameHistory.dropFirst(0).filter { $0.windowID == w2 }.count > w2CountBefore
                && rawAX.setFrameHistory.last(where: { $0.windowID == w2 })?.frame != w2InitialFrame
        }
        #expect(w2Tiled == true)
    }

    // MARK: - T5-RETILE-02 (T5-BUG-4 part 2)

    @Test("T5-RETILE-02: Debounced auto-retile reschedules across transient drag/switch guards and executes once guard clears")
    func t5RetileReschedulesAcrossTransientGuards() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-retile-02", axGranted: true)
        defer { harness.teardown() }

        let w1 = WindowID(82101)
        let w1Initial = CGRect(x: 90, y: 90, width: 550, height: 420)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 821, bundleIdentifier: "com.t5.retile2", localizedName: "RetileApp2", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 821, title: "W1", frame: w1Initial, isMain: true, isFocused: true)
        ], for: 821)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        // Allow initial mode/assignment events to settle before testing transient guard deferral
        try await Task.sleep(for: .milliseconds(160))
        harness.container.lastRetileStructureSignature = nil

        let historyBefore = harness.axClient.setFrameHistory.count
        harness.container.isDragInteractionActive = true
        harness.container.scheduleAutoRetile(delayMilliseconds: 30)

        // Wait past initial debounce while guard is active: must not retile yet
        try await Task.sleep(for: .milliseconds(120))
        #expect(harness.axClient.setFrameHistory[historyBefore...].contains { $0.windowID == w1 } == false)

        // Clear transient guard -> rescheduled retile must execute automatically
        harness.container.isDragInteractionActive = false
        let didRetile = await waitUntil(timeoutSeconds: 2.0) {
            harness.axClient.setFrameHistory[historyBefore...].contains { $0.windowID == w1 && $0.frame != w1Initial }
        }
        #expect(didRetile == true)
    }

    // MARK: - T5-DND-01 (T5-BUG-5)

    @Test("T5-DND-01: Dropping W2 onto .first (left and top) split zones places W2 in .first leaf and keeps W1 in .second leaf")
    func t5DnDSplitDropFirstPlacesDroppedWindowInFirstPane() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-dnd-01", axGranted: true)
        defer { harness.teardown() }

        let w1 = WindowID(83001)
        let w2 = WindowID(83002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 830, bundleIdentifier: "com.t5.dnd1", localizedName: "DnDApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 830, title: "TargetW1", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 830, title: "DraggedW2", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: 830)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first { $0.isMain })

        // Unlocked 1-pane Bento preset containing [w1, w2]
        let targetPaneID = UUID()
        let singlePanePreset = BentoPreset(
            id: UUID(),
            name: "Single Unlocked",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: targetPaneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        try harness.container.tabbedPresetStore.upsertPreset(singlePanePreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(singlePanePreset.id, to: stageID, persist: true)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stageID)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mainMon.stableKey)
        // Ensure deterministic order [w1, w2] inside targetPaneID, then split-drop w2 onto .first (horizontal = left)
        let overlayPaneID = try #require(harness.container.presetPaneTabOverlayController.activeModels.keys.first)

        await harness.container.handlePresetSplitDrop(
            windowID: w2,
            fromPane: overlayPaneID,
            ontoPane: overlayPaneID,
            axis: .horizontal,
            slot: .first,
            ratio: 0.4,
            closeEmptySource: false
        )

        let horizPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stageID))
        guard case let .split(_, axis, _, firstNode, secondNode) = horizPreset.rootNode,
              case let .pane(firstID, _, _, _) = firstNode,
              case let .pane(secondID, _, _, _) = secondNode else {
            Issue.record("Expected horizontal split node after .first split drop")
            return
        }
        #expect(axis == .horizontal)
        #expect(secondID == targetPaneID)
        #expect(firstID != targetPaneID)

        let statesAfterHoriz = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(statesAfterHoriz[firstID]?.windowIDs == [w2])
        #expect(statesAfterHoriz[secondID]?.windowIDs == [w1])

        let w2FrameHoriz = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w2 }?.frame)
        let w1FrameHoriz = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        #expect(w2FrameHoriz.minX < w1FrameHoriz.minX)

        // Now split-drop w2 onto .first (vertical = top) of targetPaneID containing w1
        let targetOverlayIDForSecond = harness.container.overlayToRealPaneID.first(where: { $0.value.realPaneID == targetPaneID })?.key ?? targetPaneID
        let sourceOverlayIDForFirst = harness.container.overlayToRealPaneID.first(where: { $0.value.realPaneID == firstID })?.key ?? firstID
        await harness.container.handlePresetSplitDrop(
            windowID: w2,
            fromPane: sourceOverlayIDForFirst,
            ontoPane: targetOverlayIDForSecond,
            axis: .vertical,
            slot: .first,
            ratio: 0.5,
            closeEmptySource: true
        )

        let w2FrameVert = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w2 }?.frame)
        let w1FrameVert = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        #expect(w2FrameVert.minY < w1FrameVert.minY)
    }

    // MARK: - T5-DND-02 (T5-BUG-6)

    @Test("T5-DND-02: DragDropCoordinator resolves per-display active Stage mode & windows on secondary monitor D2 independently of primary D1")
    func t5DnDResolvesPerDisplayActiveStageOnSecondaryMonitor() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-dnd-02", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let wD1 = WindowID(84001)
        let wD2 = WindowID(84002)
        let wDrag = WindowID(84003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 840, bundleIdentifier: "com.t5.dnd2", localizedName: "MultiMonApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 840, title: "D1Main", frame: CGRect(x: 60, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wD2, pid: 840, title: "D2Tab", frame: CGRect(x: 2000, y: 80, width: 700, height: 500)),
            AXWindowSnapshot(windowID: wDrag, pid: 840, title: "D2Drag", frame: CGRect(x: 2100, y: 120, width: 700, height: 500))
        ], for: 840)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID) // .native on D1
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(wD2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.stageManager.activeStage?.mode == .native)
        #expect(harness.container.stageManager.activeStage(forDisplayKey: d2.stableKey)?.id == s2.id)

        // Find the TabStack pane overlay rendered on D2 and drag wDrag over its tab-bar/pane interior
        let d2Pane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                d2.frame.intersects($0.cgTabBarFrame)
            }
        )
        let dropOnD2Pane = CGPoint(x: d2Pane.cgTabBarFrame.midX, y: d2Pane.cgTabBarFrame.midY + 120)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: dropOnD2Pane,
                startLocation: CGPoint(x: 2150, y: 150),
                window: DraggedWindowCandidate(windowID: wDrag.rawValue, frame: CGRect(x: 2100, y: 120, width: 700, height: 500)),
                modifiers: [],
                edgeProximity: nil
            )
        )

        #expect(harness.container.presetPaneTabOverlayController.activeModels[d2Pane.id]?.dropHighlight != nil)
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .cancelled,
                location: dropOnD2Pane,
                startLocation: CGPoint(x: 2150, y: 150),
                window: DraggedWindowCandidate(windowID: wDrag.rawValue, frame: CGRect(x: 2100, y: 120, width: 700, height: 500)),
                modifiers: [],
                edgeProximity: nil
            )
        )
    }

    // MARK: - T5-SWITCHER-01

    @Test("T5-SWITCHER-01: Switcher preserves active IME markedText session, supports committed CJK filtering, Cmd-Opt-B Bring Here, Cmd-1..9 jump, Cmd-Opt-G grouping, and Needs attention")
    func t5SwitcherIMEMarkedTextAndActions() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-switcher-01", axGranted: true)
        defer { harness.teardown() }

        let w1 = WindowID(85001)
        let w2 = WindowID(85002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 851, bundleIdentifier: "com.t5.sw1", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 852, bundleIdentifier: "com.t5.sw2", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 851, title: "中文笔记", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 851)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 852, title: "ProjectBuild", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: 852)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: stage1.id)
        try await harness.container.stageManager.assignWindow(w2, toStageID: stage2.id)

        let switcher = harness.container.switcherController
        // Configure close verification to report w1 still open (unsaved document) so Needs attention triggers
        switcher.closeVerificationDelay = .milliseconds(25)
        switcher.windowCloseVerifier = { $0 == w1 }

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        let panel = try #require(switcher.activePanel)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        panel.contentView?.addSubview(textView)
        #expect(panel.makeFirstResponder(textView) == true)

        // 1. Active IME marked text must NEVER be intercepted (Escape, Enter, Down arrow pass straight to IME)
        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText() == true)

        var keyDownCallbacks = 0
        for (keyCode, chars) in [(UInt16(53), ""), (UInt16(36), "\r"), (UInt16(125), "")] {
            let ev = try #require(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: keyCode
            ))
            let result = LiveSwitcherInputMonitor.processLocalEvent(
                ev,
                keyWindow: panel,
                onFlagsChanged: { _ in },
                onKeyDown: { _, _ in keyDownCallbacks += 1; return true }
            )
            #expect(result === ev)
        }
        #expect(keyDownCallbacks == 0)
        #expect(switcher.isShowing == true)

        // 2. Committed CJK query filters cleanly
        textView.unmarkText()
        switcher.setSearchQuery("中文")
        #expect(switcher.flattenedItems.map(\.windowID) == [w1])

        // 3. Needs attention badge appears when closeWindow leaves window open
        switcher.selectWindow(w1, interactive: true)
        await switcher.closeSelectedWindow()
        let markedAttention = await waitUntil(timeoutSeconds: 1.5) {
            switcher.flattenedItems.first(where: { $0.windowID == w1 })?.needsAttention == true
        }
        #expect(markedAttention == true)

        // 4. Cmd-Opt-G cycles grouping mode & Cmd-Opt-B brings w2 into active Stage 1
        switcher.setSearchQuery("")
        let initialGroup = switcher.groupingMode
        #expect(switcher.handleKeyEvent(.cycleGrouping, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode != initialGroup)

        switcher.selectWindow(w2, interactive: true)
        let brought = await switcher.bringSelectedWindowToActiveStage()
        #expect(brought == w2)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(w2) == true)

        // 5. Cmd-2 jumps directly to Stage 2
        #expect(switcher.handleKeyEvent(.jumpToStage(1), modifiers: [.command]) == true)
        let jumpedToStage2 = await waitUntil(timeoutSeconds: 1.5) {
            harness.container.stageManager.activeStageID == stage2.id && switcher.isShowing == false
        }
        #expect(jumpedToStage2 == true)
    }

    // MARK: - T5-AI-01

    @Test("T5-AI-01: AIStaging Prompt Preview succeeds keyless with excluded CJK titles & token redaction, and BYO Change Request preserves Stage constraints")
    func t5AIStagingKeylessPreviewRedactionAndBYOChangeRequest() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-ai-01", axGranted: true, useFakeAITransport: false)
        defer { harness.teardown() }

        let wSecret = WindowID(86001)
        let wDev = WindowID(86002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 861, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 862, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSecret, pid: 861, title: "微信", frame: CGRect(x: 40, y: 40, width: 600, height: 500))
        ], for: 861)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDev, pid: 862, title: "OpenStage", frame: CGRect(x: 100, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: 862)

        await harness.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.tencent.xinWeChat", persist: true)
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wDev, toStageID: stage1)

        // 1. Keyless Prompt Preview succeeds without API key and redacts excluded CJK title
        let aiVM = harness.container.aiStagingPanelController.viewModel
        #expect(aiVM.hasStoredAPIKey == false)
        aiVM.promptText = "Organize workspace"
        let preview = try #require(aiVM.buildPromptPreview())
        #expect(preview.fullSerializedPayload.contains("OpenStage"))
        #expect(!preview.fullSerializedPayload.contains("微信"))
        #expect(!preview.snapshotJSON.contains("微信"))
        #expect(harness.httpTransport.recordedRequests.isEmpty)

        // Diagnostic redactor strips both 2-char CJK title and BYO token
        let diagRedacted = OpenStageLog.redactor.redact("Prompt preview for 微信 with key AIzaSyDummyKey1234567890abcd")
        #expect(!diagRedacted.contains("微信"))
        #expect(!diagRedacted.contains("AIzaSyDummyKey1234567890abcd"))

        // 2. Configure BYO OpenAI-compatible endpoint & key, execute initial prompt + follow-up Change Request
        aiVM.selectProvider(.openAICompatible)
        aiVM.endpointURLString = "https://byo.example.test/v1/chat/completions"
        aiVM.modelIdentifier = "gpt-4.1-mini"
        aiVM.saveProviderSettings()
        aiVM.saveAPIKey("sk-byo-t5ai01-secret")
        #expect(aiVM.hasStoredAPIKey == true)

        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "choices": [[
                    "message": [
                        "content": "{\"summary\":\"Initial native plan\",\"actions\":[{\"type\":\"createStage\",\"name\":\"Coding\",\"mode\":\"native\",\"switchToStage\":false}]}"
                    ]
                ]]
            ]
        )
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "choices": [[
                    "message": [
                        "content": "{\"summary\":\"Follow-up bento plan\",\"actions\":[{\"type\":\"createStage\",\"name\":\"Coding\",\"mode\":\"bentoBox\",\"switchToStage\":true},{\"type\":\"moveWindow\",\"windowID\":86002,\"targetStageName\":\"Coding\"}]}"
                    ]
                ]]
            ]
        )

        let initialPlan = try #require(await aiVM.submitPrompt())
        #expect(initialPlan.summary == "Initial native plan")
        #expect(aiVM.chatTurnCount == 1)

        aiVM.changeRequestText = "Switch Coding stage to bentoBox and move Xcode there"
        let refinedPlan = try #require(await aiVM.submitChangeRequest())
        #expect(refinedPlan.summary == "Follow-up bento plan")
        #expect(aiVM.chatTurnCount == 2)
        #expect(harness.httpTransport.recordedRequests.count == 2)

        // Second HTTP request must carry conversationHistory from Turn 1
        let secondBody = try #require(harness.httpTransport.recordedRequests.last?.httpBody)
        let secondBodyStr = try #require(String(data: secondBody, encoding: .utf8))
        #expect(secondBodyStr.contains("Initial native plan"))
        #expect(!secondBodyStr.contains("微信"))
    }

    // MARK: - T5-SITE-01

    @Test("T5-SITE-01: site/ JS VM runtime handles all 4 sandboxes, bilingual/theme toggles, Alt+1..6, and malformed URL/hash boundary without errors")
    func t5SiteRuntimeSandboxesAndMalformedHashBoundary() throws {
        let root = E2EM8AppHarness.repositoryRootURL()
        let nodePath = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        let resolvedNode = try #require(nodePath, "node binary required for site/ JS VM verification")

        let syntaxCheck = try E2EProcessRunner.runSync(
            executable: resolvedNode,
            arguments: ["--check", "site/i18n.js", "site/app.js", "site/sandboxes.js", "site/docs.js"],
            currentDirectory: root
        )
        #expect(syntaxCheck.terminationStatus == 0, "Syntax check failed: \(syntaxCheck.stderr)")

        let probeScript = #"""
        const fs = require('fs');
        const vm = require('vm');

        function decodeEntities(s) {
          return String(s).replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'");
        }
        function encodeEntities(s) {
          return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
        }
        const VOID_TAGS = new Set(['area','base','br','col','embed','hr','img','input','link','meta','param','source','track','wbr']);
        function parseAttrs(attrStr) {
          const attrs = {};
          const re = /([a-zA-Z0-9_:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
          let m;
          while ((m = re.exec(attrStr)) !== null) {
            attrs[m[1].toLowerCase()] = decodeEntities(m[2] ?? m[3] ?? m[4] ?? '');
          }
          return attrs;
        }
        class DOMText {
          constructor(v) { this.nodeType = 3; this.nodeValue = String(v); this.parentNode = null; }
          get textContent() { return this.nodeValue; }
        }
        class DOMElement {
          constructor(tag, attrs, doc) {
            this.nodeType = 1;
            this.tagName = tag.toUpperCase();
            this.attributes = Object.assign({}, attrs || {});
            this.children = [];
            this.parentNode = null;
            this.ownerDocument = doc;
            this.listeners = {};
            this.style = {};
            this._value = this.attributes.value || '';
            this.hidden = Object.prototype.hasOwnProperty.call(this.attributes, 'hidden');
            this.isContentEditable = this.attributes.contenteditable === 'true';
            this.offsetTop = 0;
            this.offsetWidth = 100;
            this.colSpan = 1;
            const self = this;
            this.classList = {
              _list() { return (self.attributes.class || '').split(/\s+/).filter(Boolean); },
              contains(c) { return this._list().includes(c); },
              add(...cs) { const l = this._list(); cs.forEach(c => { if (c && !l.includes(c)) l.push(c); }); self.attributes.class = l.join(' '); },
              remove(...cs) { self.attributes.class = this._list().filter(c => !cs.includes(c)).join(' '); },
              toggle(c, force) { const next = force !== undefined ? !!force : !this.contains(c); if (next) this.add(c); else this.remove(c); return next; }
            };
            this.dataset = new Proxy({}, {
              get(_, p) { return typeof p === 'string' ? self.attributes['data-' + p.replace(/([A-Z])/g, '-$1').toLowerCase()] : undefined; },
              set(_, p, v) { if (typeof p === 'string') self.setAttribute('data-' + p.replace(/([A-Z])/g, '-$1').toLowerCase(), String(v)); return true; }
            });
          }
          get id() { return this.attributes.id || ''; }
          set id(v) { this.attributes.id = String(v); }
          get className() { return this.attributes.class || ''; }
          set className(v) { this.attributes.class = String(v); }
          get lang() { return this.attributes.lang || ''; }
          set lang(v) { this.attributes.lang = String(v); }
          get value() { return this._value; }
          set value(v) { this._value = String(v); }
          getAttribute(k) { const key = String(k).toLowerCase(); return Object.prototype.hasOwnProperty.call(this.attributes, key) ? this.attributes[key] : null; }
          setAttribute(k, v) { const key = String(k).toLowerCase(); this.attributes[key] = String(v); if (key === 'value') this._value = String(v); }
          hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, String(k).toLowerCase()); }
          appendChild(n) { n.parentNode = this; this.children.push(n); return n; }
          get textContent() { return this.children.map(c => c.textContent).join(''); }
          set textContent(v) { this.children = [new DOMText(v)]; this.children[0].parentNode = this; }
          get innerHTML() {
            return this.children.map(c => c.nodeType === 3 ? encodeEntities(c.nodeValue) : `<${c.tagName.toLowerCase()}>${c.innerHTML}</${c.tagName.toLowerCase()}>`).join('');
          }
          set innerHTML(html) { this.children = []; parseHTML(html, this.ownerDocument).forEach(ch => this.appendChild(ch)); }
          querySelectorAll(sel) {
            const out = [];
            const walk = (node) => { for (const c of node.children) { if (c.nodeType === 1) { if (matchesSelector(c, sel)) out.push(c); walk(c); } } };
            walk(this);
            return out;
          }
          querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
          closest(sel) { let cur = this; while (cur && cur.nodeType === 1) { if (matchesSelector(cur, sel)) return cur; cur = cur.parentNode; } return null; }
          getBoundingClientRect() { return { width: 960, height: 420, left: 0, top: 0, right: 960, bottom: 420 }; }
          scrollIntoView() {}
          addEventListener(t, fn) { (this.listeners[t] = this.listeners[t] || []).push(fn); }
          removeEventListener(t, fn) { if (this.listeners[t]) this.listeners[t] = this.listeners[t].filter(f => f !== fn); }
          dispatchEvent(ev) {
            const o = Object.assign({ type: '', target: this, currentTarget: this, preventDefault() {}, stopPropagation() {} }, ev || {});
            (this.listeners[o.type] || []).slice().forEach(fn => fn.call(this, o));
          }
          click() { this.dispatchEvent({ type: 'click', target: this }); }
        }
        function matchesSimple(el, part) {
          let rest = part.trim();
          if (!rest) return false;
          const tm = /^[a-zA-Z0-9_-]+/.exec(rest);
          if (tm) { if (el.tagName.toLowerCase() !== tm[0].toLowerCase()) return false; rest = rest.slice(tm[0].length); }
          while (rest.length > 0) {
            if (rest[0] === '#') { const m = /^#([a-zA-Z0-9_-]+)/.exec(rest); if (!m || el.id !== m[1]) return false; rest = rest.slice(m[0].length); }
            else if (rest[0] === '.') { const m = /^\.([a-zA-Z0-9_-]+)/.exec(rest); if (!m || !el.classList.contains(m[1])) return false; rest = rest.slice(m[0].length); }
            else if (rest[0] === '[') {
              const end = rest.indexOf(']'); if (end === -1) return false;
              const expr = rest.slice(1, end); rest = rest.slice(end + 1);
              const eq = expr.indexOf('=');
              if (eq === -1) { if (!el.hasAttribute(expr.trim().toLowerCase())) return false; }
              else {
                const k = expr.slice(0, eq).trim().toLowerCase();
                let v = expr.slice(eq + 1).trim();
                if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) v = v.slice(1, -1);
                if (el.getAttribute(k) !== v) return false;
              }
            } else return false;
          }
          return true;
        }
        function matchesSelector(el, sel) {
          return String(sel).split(',').some(chain => {
            const parts = chain.trim().split(/\s+/).filter(Boolean);
            if (!parts.length || !matchesSimple(el, parts[parts.length - 1])) return false;
            let cur = el.parentNode;
            for (let i = parts.length - 2; i >= 0; i--) {
              while (cur && !matchesSimple(cur, parts[i])) cur = cur.parentNode;
              if (!cur) return false;
              cur = cur.parentNode;
            }
            return true;
          });
        }
        function parseHTML(html, doc) {
          const root = new DOMElement('root', {}, doc);
          const stack = [root];
          let pos = 0;
          const src = String(html);
          while (pos < src.length) {
            const lt = src.indexOf('<', pos);
            if (lt === -1) { if (src.slice(pos)) stack[stack.length - 1].appendChild(new DOMText(decodeEntities(src.slice(pos)))); break; }
            if (lt > pos) stack[stack.length - 1].appendChild(new DOMText(decodeEntities(src.slice(pos, lt))));
            if (src.startsWith('<!--', lt)) { const ec = src.indexOf('-->', lt + 4); pos = ec === -1 ? src.length : ec + 3; continue; }
            if (src.slice(lt, lt + 2).toLowerCase() === '<!') { const gt = src.indexOf('>', lt + 2); pos = gt === -1 ? src.length : gt + 1; continue; }
            const gt = src.indexOf('>', lt + 1); if (gt === -1) break;
            const inside = src.slice(lt + 1, gt).trim(); pos = gt + 1;
            if (!inside) continue;
            if (inside[0] === '/') {
              const ct = inside.slice(1).trim().toLowerCase();
              for (let i = stack.length - 1; i >= 1; i--) { if (stack[i].tagName.toLowerCase() === ct) { stack.length = i; break; } }
              continue;
            }
            const selfClose = inside.endsWith('/');
            const clean = selfClose ? inside.slice(0, -1).trim() : inside;
            const sp = clean.search(/\s/);
            const tag = (sp === -1 ? clean : clean.slice(0, sp)).toLowerCase();
            const el = new DOMElement(tag, parseAttrs(sp === -1 ? '' : clean.slice(sp + 1)), doc);
            stack[stack.length - 1].appendChild(el);
            if (tag === 'script' || tag === 'style') {
              if (!selfClose) { const m = new RegExp('</' + tag + '\\s*>', 'i').exec(src.slice(pos)); if (m) pos += m.index + m[0].length; }
              continue;
            }
            if (!selfClose && !VOID_TAGS.has(tag)) stack.push(el);
          }
          return root.children;
        }
        function makeEnv(htmlFile, href, search) {
          const doc = {
            readyState: 'complete', title: '', activeElement: null, documentElement: null, body: null, listeners: {},
            createElement(t) { return new DOMElement(t, {}, doc); },
            getElementById(id) { return this.documentElement.querySelector('#' + id); },
            querySelector(s) { return this.documentElement.querySelector(s); },
            querySelectorAll(s) { return this.documentElement.querySelectorAll(s); },
            addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); },
            dispatchEvent(ev) { (this.listeners[ev.type] || []).slice().forEach(f => f(ev)); }
          };
          const parsed = parseHTML(fs.readFileSync(htmlFile, 'utf8'), doc);
          doc.documentElement = parsed.find(n => n.nodeType === 1 && n.tagName === 'HTML') || new DOMElement('html', {}, doc);
          doc.body = doc.documentElement.querySelector('body') || new DOMElement('body', {}, doc);
          const store = {};
          const winListeners = {};
          const sb = {
            window: null, global: null, console, setTimeout, clearTimeout,
            localStorage: { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = String(v); } },
            location: { href, search, hash: '#<script>alert(1)</script>' },
            history: { replaceState() {} },
            navigator: {}, scrollY: 0,
            matchMedia() { return { matches: false }; },
            CustomEvent: function(n, o) { this.type = n; this.detail = o && o.detail; },
            addEventListener(t, f) { (winListeners[t] = winListeners[t] || []).push(f); },
            removeEventListener(t, f) { if (winListeners[t]) winListeners[t] = winListeners[t].filter(x => x !== f); },
            dispatchEvent(ev) {
              const o = Object.assign({ preventDefault() {}, stopPropagation() {} }, ev || {});
              (winListeners[o.type] || []).slice().forEach(f => f.call(sb, o));
            },
            document: doc
          };
          sb.window = sb; sb.global = sb;
          return { sb, doc };
        }

        // Malformed ?lang=invalid&theme=bogus + XSS-style hash boundary on index.html
        const idx = makeEnv('site/index.html', 'https://sbraveyoung.github.io/openstage/?lang=fr_FR#<bad>', '?lang=fr_FR');
        const i18nSrc = fs.readFileSync('site/i18n.js', 'utf8').replace('var DICT =', 'var DICT = global.__DICT =');
        vm.runInNewContext(i18nSrc, idx.sb);
        vm.runInNewContext(fs.readFileSync('site/app.js', 'utf8'), idx.sb);
        vm.runInNewContext(fs.readFileSync('site/sandboxes.js', 'utf8'), idx.sb);

        // Alt+1..6 section jumps
        const toasts = [];
        for (let d = 1; d <= 6; d++) {
          idx.sb.dispatchEvent({ type: 'keydown', altKey: true, ctrlKey: false, metaKey: false, shiftKey: false, code: 'Digit' + d });
          toasts.push(idx.doc.getElementById('hud-toast').textContent);
        }

        // Toggle language & theme
        const defaultLang = idx.sb.OpenStageI18n.getLanguage();
        idx.doc.getElementById('lang-toggle').click();
        const toggledEn = idx.sb.OpenStageI18n.getLanguage();
        idx.doc.getElementById('theme-toggle').click();
        const themeAfterClick = idx.doc.documentElement.getAttribute('data-theme');

        // Verify all 4 sandbox DOM containers populated cleanly
        const sb1Len = idx.doc.getElementById('sandbox-stages').innerHTML.length;
        const sb2Len = idx.doc.getElementById('sandbox-tabstack').innerHTML.length;
        const sb3Len = idx.doc.getElementById('sandbox-snapwheel').innerHTML.length;
        const sb4Len = idx.doc.getElementById('sandbox-switcher').innerHTML.length;

        // Verify docs.js counts & non-empty bilingual dictionary entries
        const docs = makeEnv('site/docs.html', 'https://sbraveyoung.github.io/openstage/docs.html?lang=invalid', '?lang=invalid');
        vm.runInNewContext(i18nSrc, docs.sb);
        const docsSrc = fs.readFileSync('site/docs.js', 'utf8').replace('var DOCS_I18N =', 'var DOCS_I18N = global.__DOCS_I18N =');
        vm.runInNewContext(docsSrc, docs.sb);
        vm.runInNewContext(fs.readFileSync('site/app.js', 'utf8'), docs.sb);

        const zhDict = idx.sb.__DICT['zh-Hans'];
        const enDict = idx.sb.__DICT['en'];
        const emptyZh = Object.keys(zhDict).filter(k => !String(zhDict[k]).trim());
        const emptyEn = Object.keys(enDict).filter(k => !String(enDict[k]).trim());

        console.log(JSON.stringify({
          defaultLang,
          toggledEn,
          themeAfterClick,
          altToastCount: toasts.filter(Boolean).length,
          sb1Len, sb2Len, sb3Len, sb4Len,
          shortcutCount: docs.sb.OpenStageDocs.getShortcutCount(),
          providerCount: docs.sb.OpenStageDocs.getProviderCount(),
          gestureCount: docs.sb.OpenStageDocs.getGestureCount(),
          snapZoneCount: docs.sb.OpenStageDocs.getSnapZoneCount(),
          emptyZhCount: emptyZh.length,
          emptyEnCount: emptyEn.length,
          zhKeyCount: Object.keys(zhDict).length,
          enKeyCount: Object.keys(enDict).length
        }));
        """#

        let vmResult = try E2EProcessRunner.runSync(
            executable: resolvedNode,
            arguments: ["-e", probeScript],
            currentDirectory: root
        )
        #expect(vmResult.terminationStatus == 0, "JS VM probe failed: \(vmResult.stderr)")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(vmResult.stdout.utf8)) as? [String: Any])
        #expect(json["defaultLang"] as? String == "zh-Hans")
        #expect(json["toggledEn"] as? String == "en")
        #expect(json["themeAfterClick"] as? String == "light")
        #expect(json["altToastCount"] as? Int == 6)
        #expect((json["sb1Len"] as? Int ?? 0) > 100)
        #expect((json["sb2Len"] as? Int ?? 0) > 100)
        #expect((json["sb3Len"] as? Int ?? 0) > 100)
        #expect((json["sb4Len"] as? Int ?? 0) > 100)
        #expect(json["shortcutCount"] as? Int == 68)
        #expect(json["providerCount"] as? Int == 28)
        #expect(json["gestureCount"] as? Int == 38)
        #expect(json["snapZoneCount"] as? Int == 17)
        #expect(json["emptyZhCount"] as? Int == 0)
        #expect(json["emptyEnCount"] as? Int == 0)
        #expect(json["zhKeyCount"] as? Int == json["enKeyCount"] as? Int)
    }

    // MARK: - T5-DND-03 (T5-BUG-8)

    @Test("T5-DND-03: Cancelling or early-returning .ended drag over StagesBar, TabStack, or SnapZone cancels delayed NativeStack hover task")
    func t5DnDCancelOrEarlyEndedCancelsNativeStackHoverTask() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-dnd-03", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(85001)
        let w2 = WindowID(85002)
        let wTab = WindowID(85003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 850, bundleIdentifier: "com.t5.dnd3", localizedName: "HoverCancelApp", isRegularActivationPolicy: true, isActive: true)
        ])
        let w1Frame = CGRect(x: 120, y: 120, width: 600, height: 500)
        let w2Frame = CGRect(x: 300, y: 200, width: 600, height: 500)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 850, title: "DraggedW1", frame: w1Frame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 850, title: "TargetW2", frame: w2Frame),
            AXWindowSnapshot(windowID: wTab, pid: 850, title: "D2TabWindow", frame: CGRect(x: 2020, y: 120, width: 600, height: 500))
        ], for: 850)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        harness.container.preferencesStore.nativeStackHoverEnabled = true
        harness.container.preferencesStore.nativeStackHoverDelay = 0.3
        harness.container.preferencesStore.dragToSnapEnabled = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { !$0.isMain }))
        let s1 = try #require(harness.container.stageManager.activeStageID) // .native on Main
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(wTab, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let hoverPointOnW2 = CGPoint(x: 500, y: 400)
        let dragCandidate = DraggedWindowCandidate(windowID: w1.rawValue, frame: w1Frame)

        // 1. .moved over w2 -> 50ms -> .cancelled
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: hoverPointOnW2,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask != nil)
        #expect(harness.container.nativeStackHoverTargetWindowID == w2)
        try await Task.sleep(nanoseconds: 50_000_000)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .cancelled,
                location: hoverPointOnW2,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.isDragInteractionActive == false)
        #expect(harness.container.nativeStackHoverTask == nil)
        #expect(harness.container.nativeStackHoverTargetWindowID == nil)

        try await Task.sleep(nanoseconds: 450_000_000)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        // 2. .moved over w2 -> 50ms -> early-return .ended over StagesBar
        harness.container.stagesBarController.show(pinned: true)
        let barPanel = try #require(harness.container.stagesBarController.activePanel)
        let stagesBarCGPoint = CGPoint(x: barPanel.frame.midX, y: 1080 - barPanel.frame.midY)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: hoverPointOnW2,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask != nil)
        try await Task.sleep(nanoseconds: 50_000_000)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: stagesBarCGPoint,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask == nil)
        #expect(harness.container.nativeStackHoverTargetWindowID == nil)
        harness.container.stagesBarController.hide()

        try await Task.sleep(nanoseconds: 450_000_000)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        // 3. .moved over w2 -> 50ms -> early-return .ended over TabStack pane on D2
        let d2Pane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                d2.frame.intersects($0.cgTabBarFrame)
            }
        )
        let tabStackCGPoint = CGPoint(x: d2Pane.cgTabBarFrame.midX, y: d2Pane.cgTabBarFrame.midY + 120)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: hoverPointOnW2,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask != nil)
        try await Task.sleep(nanoseconds: 50_000_000)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: tabStackCGPoint,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask == nil)
        #expect(harness.container.nativeStackHoverTargetWindowID == nil)

        try await Task.sleep(nanoseconds: 450_000_000)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        // 4. .moved over w2 -> 50ms -> early-return .ended over SnapZone on Main left edge
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: hoverPointOnW2,
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask != nil)
        try await Task.sleep(nanoseconds: 50_000_000)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: CGPoint(x: 4, y: 400),
                startLocation: CGPoint(x: 150, y: 150),
                window: dragCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.nativeStackHoverTask == nil)
        #expect(harness.container.nativeStackHoverTargetWindowID == nil)

        try await Task.sleep(nanoseconds: 450_000_000)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
    }

    // MARK: - T5-RESCUE-01 (T5-BUG-9)

    @Test("T5-RESCUE-01: rescueAllWindows skips mixed-case bundle identifiers registered in stageExcludedApps")
    func t5RescueAllWindowsSkipsMixedCaseExcludedBundleID() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-rescue-01", axGranted: true)
        defer { harness.teardown() }

        let excludedWID = WindowID(86001)
        let offscreenFrame = CGRect(x: -2000, y: -2000, width: 400, height: 300)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: 860,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: excludedWID,
                pid: 860,
                title: "WeChat",
                frame: offscreenFrame,
                isMain: true,
                isFocused: false
            )
        ], for: 860)

        await harness.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.tencent.xinWeChat", persist: true)
        await harness.container.windowTracker.refreshAll()

        let trackedBefore = try #require(harness.container.windowTracker.windows.first { $0.windowID == excludedWID })
        #expect(trackedBefore.bundleIdentifier == "com.tencent.xinWeChat")
        #expect(trackedBefore.frame == offscreenFrame)

        let historyCountBefore = harness.axClient.setFrameHistory.filter { $0.windowID == excludedWID }.count
        let report = harness.container.rescueAllWindows()
        #expect(report.unparkedFrameCount == 0)

        let historyCountAfter = harness.axClient.setFrameHistory.filter { $0.windowID == excludedWID }.count
        #expect(historyCountAfter == historyCountBefore)

        await harness.container.windowTracker.refreshAll()
        let trackedAfter = try #require(harness.container.windowTracker.windows.first { $0.windowID == excludedWID })
        #expect(trackedAfter.frame == offscreenFrame)
    }

    // MARK: - T5-TAB-01 (T5-BUG-10)

    @Test("T5-TAB-01: cyclePaneTab syncs TabStack window alphas & hidden set on primary display and independent secondary-display Stages")
    func t5CyclePaneTabSyncsAlphaAndSecondaryDisplayStage() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-tab-01", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(91001)
        let w2 = WindowID(91002)
        let w3 = WindowID(92001)
        let w4 = WindowID(92002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.t5.tab.primary", localizedName: "PrimaryApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 920, bundleIdentifier: "com.t5.tab.secondary", localizedName: "SecondaryApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "Primary Tab 1", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 910, title: "Primary Tab 2", frame: CGRect(x: 120, y: 120, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: 910)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: 920, title: "Secondary Tab 1", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: w4, pid: 920, title: "Secondary Tab 2", frame: CGRect(x: 2040, y: 120, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: 920)
        harness.skyLightBridge.configure {
            $0.windowAlphas[w1] = 1.0
            $0.windowAlphas[w2] = 1.0
            $0.windowAlphas[w3] = 1.0
            $0.windowAlphas[w4] = 1.0
        }

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let pane1 = UUID()
        let pane2 = UUID()
        let preset1 = BentoPreset(
            id: UUID(),
            name: "T5 Single Pane D1",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let preset2 = BentoPreset(
            id: UUID(),
            name: "T5 Single Pane D2",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: pane2, title: "Secondary", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        try harness.container.tabbedPresetStore.upsertPreset(preset1, persist: true)
        try harness.container.tabbedPresetStore.upsertPreset(preset2, persist: true)

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try harness.container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try harness.container.tabbedPresetStore.assignPreset(preset1.id, to: stage1ID, persist: true)

        let stage2 = try await harness.container.stageManager.createStage(
            name: "Secondary TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(preset2.id, to: stage2.id, persist: true)

        try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        try await harness.container.stageManager.assignWindow(w3, toStageID: stage2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: stage2.id)
        _ = try await harness.container.stageManager.switchToStage(stage2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let d1OverlayPaneID = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                d1.frame.intersects($0.cgTabBarFrame)
            }?.id
        )
        let d2OverlayPaneID = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                d2.frame.intersects($0.cgTabBarFrame)
            }?.id
        )
        await harness.container.handlePresetSelectTab(paneID: d1OverlayPaneID, index: 0)
        await harness.container.handlePresetSelectTab(paneID: d2OverlayPaneID, index: 0)

        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: d1.stableKey)
        let sdKey2 = AppContainer.StageDisplayKey(stageID: stage2.id, displayKey: d2.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[pane1]?.windowIDs == [w1, w2])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[pane1]?.activeWindowID == w1)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w1))

        // Cycle forward: w1 -> w2
        await harness.container.dispatchShortcutAction(.nextTabInPane)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[pane1]?.activeWindowID == w2)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w1))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 0.0)

        // Cycle backward: w2 -> w1
        await harness.container.dispatchShortcutAction(.previousTabInPane)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?[pane1]?.activeWindowID == w1)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w1))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)

        // Focus w3 on D2 running independent Stage stage2 (while global activeStageID remains stage1ID)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.t5.tab.primary", localizedName: "PrimaryApp", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 920, bundleIdentifier: "com.t5.tab.secondary", localizedName: "SecondaryApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "Primary Tab 1", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: w2, pid: 910, title: "Primary Tab 2", frame: CGRect(x: 120, y: 120, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: 910)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: 920, title: "Secondary Tab 1", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w4, pid: 920, title: "Secondary Tab 2", frame: CGRect(x: 2040, y: 120, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: 920)
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.focusedWindowID == w3)
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.activeStage(forDisplayKey: d2.stableKey)?.id == stage2.id)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey2]?[pane2]?.windowIDs == [w3, w4])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey2]?[pane2]?.activeWindowID == w3)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w3] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w4] == 0.0)

        // Cycle forward on D2: w3 -> w4
        await harness.container.dispatchShortcutAction(.nextTabInPane)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey2]?[pane2]?.activeWindowID == w4)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w3))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w4))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w4] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w3] == 0.0)
    }

    // MARK: - T5-URL-01 (T5-BUG-11)

    @Test("T5-URL-01: 100% of documented openstage:// URL_ROUTES in site/docs.js parse and dispatch cleanly")
    func t5AllDocumentedSiteURLRoutesParseAndDispatch() async throws {
        let root = E2EM8AppHarness.repositoryRootURL()
        let docsJSURL = root.appendingPathComponent("site/docs.js")
        let docsJS = try String(contentsOf: docsJSURL, encoding: .utf8)

        let startMarker = try #require(docsJS.range(of: "var URL_ROUTES = ["))
        let endMarker = try #require(docsJS[startMarker.upperBound...].range(of: "];"))
        let routesBlock = String(docsJS[startMarker.lowerBound..<endMarker.upperBound])

        let regex = try NSRegularExpression(pattern: #"url:\s*'([^']+)'"#)
        let nsRange = NSRange(routesBlock.startIndex..<routesBlock.endIndex, in: routesBlock)
        let matches = regex.matches(in: routesBlock, range: nsRange)
        let documentedURLs: [String] = matches.compactMap { match in
            guard let range = Range(match.range(at: 1), in: routesBlock) else { return nil }
            return String(routesBlock[range])
        }

        #expect(documentedURLs.count >= 20)

        let harness = E2EM8AppHarness(prefix: "t5-url-01", axGranted: true)
        defer { harness.teardown() }
        await harness.start()

        _ = try await harness.container.stageManager.createStage(name: "Dev", mode: .native, switchToNewStage: false)
        try harness.container.savedSetupLibrary.save(SavedSetupRecord(name: "Writing"))

        let router = URLSchemeRouter()
        for rawURL in documentedURLs {
            let url = try #require(URL(string: rawURL), "Invalid documented URL: \(rawURL)")
            let parsed = try router.parse(url)
            #expect(harness.container.handleIncomingURL(url) == true, "Rejected documented route: \(rawURL)")
            #expect(harness.container.lastHandledRoute == parsed, "Route mismatch for \(rawURL)")
        }

        // Spot-check the 7 routes repaired in T5-BUG-11
        #expect(harness.container.handleIncomingURL(URL(string: "openstage://settings/core")!) == true)
        #expect(harness.container.settingsViewModel.selectedPanel == .general)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://settings/controls")!) == true)
        #expect(harness.container.settingsViewModel.selectedPanel == .shortcuts)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://settings/automation")!) == true)
        #expect(harness.container.settingsViewModel.selectedPanel == .workspaces)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://settings/system")!) == true)
        #expect(harness.container.settingsViewModel.selectedPanel == .updateSupport)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://tiling/reflow-grid")!) == true)
        #expect(harness.container.lastHandledRoute == .reflowGrid)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://tiling/cycle-mode")!) == true)
        #expect(harness.container.lastHandledRoute == .cycleWindowMode)

        #expect(harness.container.handleIncomingURL(URL(string: "openstage://diagnostics/rescue-windows")!) == true)
        #expect(harness.container.lastHandledRoute == .rescueWindows)
    }

    // MARK: - T5-RESET-01 (T5-BUG-12)

    @Test("T5-RESET-01: SettingsViewModel.resetAllSettingsToDefaults resets all stores, overrides, shortcuts, and interception while preserving Stages & Workspaces")
    func t5FactoryResetRestoresAllDefaultsAndPreservesStagesAndWorkspaces() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-reset-01", axGranted: true, enableLiveInputHooks: true, displays: displays)
        defer { harness.teardown() }

        await harness.start()

        _ = try await harness.container.stageManager.createStage(name: "Keep T5 Stage", mode: .native, switchToNewStage: false)
        _ = try await harness.container.savedSetupLibrary.captureCurrentSetup(
            name: "Keep T5 Workspace",
            stageCoordinator: harness.container.stageManager,
            topologyProvider: harness.container.monitorManager,
            windowTracker: harness.container.windowTracker
        )
        let stagesBefore = harness.container.stageManager.stages.map(\.id)
        let setupsBefore = harness.container.savedSetupLibrary.allSetups().map(\.id)

        let vm = harness.settingsViewModel
        let d2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { !$0.isMain }))
        let defaultRetileCombo = vm.shortcutBinding(for: .retileStage)

        vm.setDefaultWindowMode(.tabbedLayout)
        vm.setDisplayModeOverride(.bentoBox, forStableKey: d2.stableKey)
        harness.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
        harness.preferencesStore.bentoPanePadding = 12
        harness.preferencesStore.snapGap = 14
        harness.preferencesStore.stagesBarPreviewStyle = .list
        vm.setSwitcherInterceptionEnabled(false)
        vm.setTrackpadGesturesEnabled(false)
        let mutatedCombo = ShortcutKeyCombo(keyCode: 15, modifiers: [.command, .shift])
        vm.setShortcutBinding(mutatedCombo, for: .retileStage)
        vm.setDefaultDisplaySpacing(
            DisplaySpacingRule(
                outerInsets: DisplayEdgeInsets(top: 10, left: 10, bottom: 10, right: 10),
                innerGap: 16
            )
        )

        #expect(vm.shortcutBinding(for: .retileStage) == mutatedCombo)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == false)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled == false)

        vm.resetAllSettingsToDefaults()

        #expect(harness.container.windowBehaviorRules.resolvedDisplayMode(for: d2.stableKey) == .native)
        #expect(harness.container.preferencesStore.defaultWindowMode == .native)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides().isEmpty)
        #expect(harness.container.preferencesStore.displayModeOverrides.isEmpty)
        #expect(harness.container.preferencesStore.bentoTabBarDisplayMode == .iconAndTitle)
        #expect(harness.container.preferencesStore.bentoPanePadding == 0)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == true)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled == true)
        #expect(harness.container.preferencesStore.trackpadGesturesEnabled == true)
        #expect(vm.shortcutBinding(for: .retileStage) == defaultRetileCombo)
        #expect(harness.container.displaySpacingConfig.defaultRule().innerGap == 0)
        #expect(harness.container.preferencesStore.snapGap == 0)
        #expect(harness.container.preferencesStore.stagesBarPreviewStyle == .thumbnails)
        #expect(harness.container.stageManager.stages.map(\.id) == stagesBefore)
        #expect(harness.container.savedSetupLibrary.allSetups().map(\.id) == setupsBefore)
    }

    // MARK: - T5-STAGEMGR-01 (T5-BUG-13)

    @Test("T5-STAGEMGR-01: Independent secondary-display Stage handles focusedWindowChanged and unstashed rule-routed window creation")
    func t5SecondaryDisplayStageFocusAndRuleRoutingWithoutStash() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-stagemgr-01", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93101)
        let w2a = WindowID(93201)
        let w2b = WindowID(93202)
        let wRouted = WindowID(93203)
        let pid1: pid_t = 931
        let pid2: pid_t = 932
        let pidRouted: pid_t = 933
        let routedBundle = "com.t5.stagemgr.routed"

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.stagemgr.primary", localizedName: "PrimaryApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.stagemgr.secondary", localizedName: "SecondaryApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Main", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2a, pid: pid2, title: "D2 Win A", frame: CGRect(x: 2020, y: 100, width: 700, height: 500), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: w2b, pid: pid2, title: "D2 Win B", frame: CGRect(x: 2100, y: 140, width: 700, height: 500), isMain: false, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { !$0.isMain }))
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(
            name: "Independent D2",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        try await harness.container.stageManager.assignWindow(w2a, toStageID: stage2.id)
        try await harness.container.stageManager.assignWindow(w2b, toStageID: stage2.id)

        _ = try await harness.container.stageManager.switchToStage(
            stage2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == stage2.id)

        // Focus w2b on D2 while global activeStageID stays stage1ID
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.stagemgr.primary", localizedName: "PrimaryApp", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.stagemgr.secondary", localizedName: "SecondaryApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2a, pid: pid2, title: "D2 Win A", frame: CGRect(x: 2020, y: 100, width: 700, height: 500), isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: w2b, pid: pid2, title: "D2 Win B", frame: CGRect(x: 2100, y: 140, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: pid2)
        harness.axClient.simulateEvent(AXObserverNotificationEvent(pid: pid2, windowID: w2b, kind: .focusedWindowChanged))
        for _ in 0..<40 where harness.container.stageManager.stage(for: stage2.id)?.focusedWindowID != w2b {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.container.stageManager.stage(for: stage2.id)?.focusedWindowID == w2b)

        // Add AppRoutingRule targeting stage2.id with followOnRuleRoute = false and spawn wRouted on D2
        harness.container.preferencesStore.stageFollowOnRuleRoute = false
        harness.container.stageManager.followOnRuleRoute = false
        harness.settingsViewModel.upsertRoutingRule(AppRoutingRule(bundleIdentifier: routedBundle, targetStageID: stage2.id))

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.stagemgr.primary", localizedName: "PrimaryApp", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.stagemgr.secondary", localizedName: "SecondaryApp", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidRouted, bundleIdentifier: routedBundle, localizedName: "RoutedApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wRouted, pid: pidRouted, title: "Routed on D2", frame: CGRect(x: 2200, y: 180, width: 720, height: 520), isMain: true, isFocused: true)
        ], for: pidRouted)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<40 where harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wRouted) != true {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wRouted) == true)
        let stashedIDs = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedIDs.contains(wRouted))
        #expect(harness.container.stageManager.activeStageID == stage1ID)
    }

    // MARK: - T5-MULTIDISP-01 (T5-BUG-14)

    @Test("T5-MULTIDISP-01: Per-display MenuBar modes, onRemoveFromCurrentStage, and performRaiseFloats operate on secondary-display active Stage")
    func t5MultiDisplayMenuBarModesRemoveAndRaiseFloats() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-01", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let wMain = WindowID(94101)
        let wShared = WindowID(94201)
        let wFloat = WindowID(94202)
        let pidMain: pid_t = 941
        let pidSecondary: pid_t = 942

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMain, bundleIdentifier: "com.t5.multi.main", localizedName: "MainApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidSecondary, bundleIdentifier: "com.t5.multi.sec", localizedName: "SecApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidMain, title: "D1 Native", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidMain)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wShared, pid: pidSecondary, title: "Shared Window", frame: CGRect(x: 2020, y: 120, width: 700, height: 500), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wFloat, pid: pidSecondary, title: "Floating Palette", frame: CGRect(x: 2150, y: 180, width: 500, height: 400), isMain: false, isFocused: false)
        ], for: pidSecondary)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { !$0.isMain }))
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try harness.container.stageManager.setStageMode(id: stage1ID, mode: .native)

        let stage2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(wMain, toStageID: stage1ID)
        try await harness.container.stageManager.assignWindow(wShared, toStageID: stage1ID)
        try await harness.container.stageManager.assignWindow(wFloat, toStageID: stage2.id)
        try await harness.container.stageManager.setWindowStages(wShared, stageIDs: [stage1ID, stage2.id], showInAllStages: false)

        _ = try await harness.container.stageManager.switchToStage(
            stage2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == stage2.id)

        // 1. menuBarManager.displayModesProvider reflects [.native, .tabbedLayout]
        #expect(harness.container.menuBarManager.displayModesProvider?() == [.native, .tabbedLayout])

        // 2. onRemoveFromCurrentStage removes wShared from D2's stage2 while keeping it in stage1
        harness.container.presetPaneTabOverlayController.onRemoveFromCurrentStage?(wShared)
        for _ in 0..<40 where harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wShared) == true {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(wShared) == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wShared) == false)

        // 3. performRaiseFloats raises floating window wFloat inside D2's active stage2
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloat)
        let raisedBefore = harness.axClient.raisedWindows.count
        await harness.container.performRaiseFloats()
        let newlyRaised = Array(harness.axClient.raisedWindows.dropFirst(raisedBefore))
        #expect(newlyRaised.contains(wFloat))
        #expect(harness.axClient.raisedWindows.contains(wFloat))
    }

    // MARK: - T5-RAISE-FLOATS-01

    @Test("T5-RAISE-FLOATS-01: performRaiseFloats raises non-resizable, unassigned keepFloating, and minimized/hidden floats while skipping tiled pane tabs")
    func t5PerformRaiseFloatsCoversUnassignedNonResizableAndHiddenFloats() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-raise-floats-01", axGranted: true)
        defer { harness.teardown() }

        let wTiled = WindowID(94301)
        let wNonResizable = WindowID(94302)
        let wUnassignedFloat = WindowID(94303)
        let wMinimizedFloat = WindowID(94304)
        let pidTiled: pid_t = 943
        let pidNonResizable: pid_t = 944
        let pidUnassigned: pid_t = 945
        let pidMinimized: pid_t = 946

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTiled, bundleIdentifier: "com.t5.rf.tiled", localizedName: "CodeApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNonResizable, bundleIdentifier: "com.t5.rf.fixed", localizedName: "MiniProgram", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidUnassigned, bundleIdentifier: "com.t5.rf.unassigned", localizedName: "QuickNote", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidMinimized, bundleIdentifier: "com.t5.rf.minimized", localizedName: "HiddenFloat", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTiled, pid: pidTiled, title: "Editor", frame: CGRect(x: 0, y: 25, width: 960, height: 1000), isMain: true, isFocused: true, isResizable: true)
        ], for: pidTiled)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNonResizable, pid: pidNonResizable, title: "Fixed Utility", frame: CGRect(x: 420, y: 180, width: 420, height: 640), isMain: true, isFocused: false, isResizable: false)
        ], for: pidNonResizable)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wUnassignedFloat, pid: pidUnassigned, title: "Scratchpad", frame: CGRect(x: 680, y: 200, width: 480, height: 360), isMain: true, isFocused: false, isResizable: true)
        ], for: pidUnassigned)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMinimizedFloat, pid: pidMinimized, title: "Minimized Float", frame: CGRect(x: 520, y: 220, width: 440, height: 500), isMinimized: true, isMain: false, isFocused: false, isResizable: true)
        ], for: pidMinimized)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try harness.container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)

        try await harness.container.stageManager.assignWindow(wTiled, toStageID: stageID)
        try await harness.container.stageManager.assignWindow(wNonResizable, toStageID: stageID)
        try await harness.container.stageManager.assignWindow(wUnassignedFloat, toStageID: stageID)
        try await harness.container.stageManager.assignWindow(wMinimizedFloat, toStageID: stageID)

        // Only wTiled is assigned into a TabStack pane; the other three are floating windows
        // (non-resizable .ignoreTile, unassigned .keepFloating placement, and minimized/hidden float).
        let preset = try #require(harness.container.tabbedPresetStore.allPresets().first)
        let firstPaneID = try #require(preset.rootNode.allPaneIDs.first)
        var paneStates = harness.container.bentoSolver.initialPaneStates(for: preset)
        paneStates[firstPaneID]?.windowIDs = [wTiled]
        paneStates[firstPaneID]?.activeTabIndex = 0
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = paneStates

        let raisedBefore = harness.axClient.raisedWindows.count
        let focusedBefore = harness.axClient.focusedWindows.count
        await harness.container.performRaiseFloats()
        let newlyRaised = Set(harness.axClient.raisedWindows.dropFirst(raisedBefore))
        let newlyFocused = Array(harness.axClient.focusedWindows.dropFirst(focusedBefore))

        #expect(!newlyRaised.contains(wTiled), "Tiled pane window must not be raised as a floating window")
        #expect(newlyRaised.contains(wNonResizable), "Non-resizable floating window (.ignoreTile) must be raised")
        #expect(newlyRaised.contains(wUnassignedFloat), "Unassigned keepFloating window must be raised")
        #expect(newlyRaised.contains(wMinimizedFloat), "Hidden/minimized floating window must be unminimized and raised")
        #expect(!newlyFocused.isEmpty, "Top-most floating window must receive focus")
        #expect(newlyFocused.last != wTiled)
    }

    // MARK: - T5-MULTIDISP-02 (T5-BUG-15, T5-BUG-16, T5-BUG-17)

    @Test("T5-MULTIDISP-02: Split multi-display focus entry points, focused-stage shortcuts, global switch stash, and display-active deleteStage preserve stage isolation")
    func t5MultiDisplayFocusShortcutsGlobalSwitchAndDeleteIsolation() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-02", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(95101)
        let w2 = WindowID(95201)
        let pid1: pid_t = 951
        let pid2: pid_t = 952

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md2.main", localizedName: "MainApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md2.sec", localizedName: "SecApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.stageSwitchOnSend = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let s3 = try await harness.container.stageManager.createStage(
            name: "Third Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)

        // 1. T5-BUG-16: MenuBarManager, StagesBarController, and SwitcherController targeting w2 must not clobber D1 (s1) or stash w1.
        await harness.container.menuBarManager.triggerFocusWindow(w2)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        await harness.container.stagesBarController.focusWindow(w2, inStage: s2.id)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(w2, interactive: true)
        let committed = await switcher.commitSelection()
        #expect(committed == w2)
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        // 2. T5-BUG-17: Focus w2 on D2 (s2, idx 1); .setModeBentoBox and .moveFocusedWindowToNextStage target s2, not s1.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md2.main", localizedName: "MainApp", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md2.sec", localizedName: "SecApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.focusedWindowID == w2)

        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.stageManager.stage(for: s2.id)?.mode == .bentoBox)
        #expect(harness.container.stageManager.stage(for: s1)?.mode == .native)

        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNextStage)
        #expect(harness.container.stageManager.stage(for: s3.id)?.windows.contains(w2) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w2) == false)

        // 3. T5-BUG-15: Global switch from split D1(s1)/D2(s2) to s3 stashes BOTH w1 & w2;
        //    deleting D2-active s2 with moveWindowsTo: s3 binds D2 -> s3 and keeps w2 unstashed.
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)

        _ = try await harness.container.stageManager.switchToStage(s3.id, scope: .global, reason: .userAction)
        let stashedAfterGlobal = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(stashedAfterGlobal.contains(w1))
        #expect(stashedAfterGlobal.contains(w2))
        #expect(harness.container.stageManager.activeStageID == s3.id)

        // Restore split D1(s1)/D2(s2)
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .global, reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        let stashedBeforeDelete = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedBeforeDelete.contains(w1))
        #expect(!stashedBeforeDelete.contains(w2))
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)

        try await harness.container.stageManager.deleteStage(id: s2.id, moveWindowsTo: s3.id)
        #expect(harness.container.stageManager.stage(for: s2.id) == nil)
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id)
        #expect(harness.container.stageManager.stage(for: s3.id)?.windows.contains(w2) == true)
        let stashedAfterDelete = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedAfterDelete.contains(w1))
        #expect(!stashedAfterDelete.contains(w2))
    }

    // MARK: - T5-RESET-02 (T5-BUG-18)

    @Test("T5-RESET-02: SettingsViewModel.resetAllSettings clears MonitorManager display keys and restores recommended exclusions")
    func t5ResetAllSettingsClearsMonitorKeysAndRestoresRecommendedExclusions() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-reset-02", axGranted: true, displays: displays)
        defer { harness.teardown() }

        await harness.start()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        harness.preferencesStore.excludedDisplayKeys = [d2.stableKey]
        harness.preferencesStore.pinnedDisplayKeys = [d1.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(
            excluded: [d2.stableKey],
            pinned: [d1.stableKey]
        )
        try harness.container.stageExcludedApps.replaceAll(with: [], persist: true)
        try harness.container.tileIgnoredApps.replaceAll(with: [], persist: true)
        try harness.container.popupApps.replaceAll(with: [], persist: true)

        #expect(harness.container.monitorManager.excludedDisplayKeys == [d2.stableKey])
        #expect(harness.container.monitorManager.pinnedDisplayKeys == [d1.stableKey])
        #expect(harness.container.stageExcludedApps.allBundleIDs().isEmpty)
        #expect(harness.container.tileIgnoredApps.allBundleIDs().isEmpty)
        #expect(harness.container.popupApps.allBundleIDs().isEmpty)

        harness.settingsViewModel.resetAllSettings()

        #expect(harness.container.monitorManager.excludedDisplayKeys.isEmpty)
        #expect(harness.container.monitorManager.pinnedDisplayKeys.isEmpty)
        #expect(harness.preferencesStore.excludedDisplayKeys.isEmpty)
        #expect(harness.preferencesStore.pinnedDisplayKeys.isEmpty)
        #expect(!harness.container.stageExcludedApps.allBundleIDs().isEmpty)
        #expect(!harness.container.tileIgnoredApps.allBundleIDs().isEmpty)
        #expect(!harness.container.popupApps.allBundleIDs().isEmpty)
    }

    // MARK: - T5-MULTIDISP-03 (T5-BUG-19)

    @Test("T5-MULTIDISP-03: App activation on secondary display preserves primary display stage and scopes switches to target display")
    func t5MultiDisplayAppActivationPreservesDisplayIsolation() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-03", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(96101)
        let w2 = WindowID(96201)
        let w3 = WindowID(96301)
        let pid1: pid_t = 961
        let pid2: pid_t = 962
        let pid3: pid_t = 963

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md3.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md3.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md3.app3", localizedName: "App3", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Visible Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "D2 Hidden Stage Window", frame: CGRect(x: 2080, y: 140, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid3)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.followActivatedWindowStage = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 2",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 3",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s3.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)

        // Wait past the 0.35s cooldown
        try await Task.sleep(for: .milliseconds(450))

        // 1. Activate pid2 (w2 already visible on D2 in s2) -> must NOT clobber D1 or stash w1
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md3.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md3.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md3.app3", localizedName: "App3", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Visible Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)
        await harness.container.windowTracker.refreshAll()
        await harness.container.handleApplicationActivated(pid: pid2)

        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        let stashedAfterPid2 = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedAfterPid2.contains(w1))

        // 2. Activate pid3 (w3 in hidden s3 on D2) -> switches ONLY D2 to s3, keeps D1 on s1, stashes w2, unstashes w3
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md3.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md3.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md3.app3", localizedName: "App3", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Visible Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "D2 Hidden Stage Window", frame: CGRect(x: 2080, y: 140, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid3)
        await harness.container.windowTracker.refreshAll()
        await harness.container.handleApplicationActivated(pid: pid3)

        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id)
        let stashedAfterPid3 = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedAfterPid3.contains(w1))
        #expect(stashedAfterPid3.contains(w2))
        #expect(!stashedAfterPid3.contains(w3))
    }

    // MARK: - T5-MULTIDISP-04 (T5-BUG-20)

    @Test("T5-MULTIDISP-04: moveFocusedWindowToStage, moveFocusedWindowToNewStage, StagesBar drag-drop, and closeStage scope to focused display")
    func t5MultiDisplayMoveSendDragDropAndCloseStageIsolation() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-04", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(97101)
        let w2 = WindowID(97201)
        let pid1: pid_t = 971
        let pid2: pid_t = 972

        let focusW2: () async -> Void = {
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md4.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: false),
                RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md4.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
            ], for: pid1)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
            ], for: pid2)
            await harness.container.windowTracker.refreshAll()
        }

        await focusW2()
        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.stageSwitchOnSend = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 2",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 3",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await focusW2()
        #expect(harness.container.windowTracker.focusedWindowID == w2)

        // 1. .moveFocusedWindowToStage3 with stageSwitchOnSend = true switches D2 -> s3 while preserving D1 -> s1
        await harness.container.dispatchShortcutAction(.moveFocusedWindowToStage3)
        #expect(harness.container.stageManager.stage(for: s3.id)?.windows.contains(w2) == true)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        // 2. Move w2 back to s2, re-split D1/D2, .moveFocusedWindowToNewStage binds s4 to D2 and switches D2 -> s4
        try await harness.container.stageManager.moveWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .display(d1.stableKey), reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await focusW2()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNewStage)
        let s4 = try #require(harness.container.stageManager.stages.first(where: { $0.id != s1 && $0.id != s2.id && $0.id != s3.id }))
        #expect(s4.primaryDisplayKey == d2.stableKey)
        #expect(harness.container.stageManager.stage(for: s4.id)?.windows.contains(w2) == true)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s4.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        // 3. StagesBar drag-drop w2 onto s3 with stageSwitchOnSend = true switches D2 -> s3 and preserves D1 -> s1
        try await harness.container.stageManager.moveWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .display(d1.stableKey), reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await focusW2()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        harness.container.stagesBarController.show()
        let panelFrame = try #require(harness.container.stagesBarController.activePanel?.frame)
        let cards = harness.container.stagesBarController.cards
        let s3CardIdx = try #require(cards.firstIndex(where: { $0.id == s3.id }))
        let edge = harness.container.stagesBarController.configuration.edge
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let appKitDropPoint: CGPoint
        if edge.isHorizontal {
            let x = panelFrame.minX + ((CGFloat(s3CardIdx) + 0.5) / CGFloat(cards.count)) * panelFrame.width
            appKitDropPoint = CGPoint(x: x, y: panelFrame.midY)
        } else {
            let y = panelFrame.maxY - ((CGFloat(s3CardIdx) + 0.5) / CGFloat(cards.count)) * panelFrame.height
            appKitDropPoint = CGPoint(x: panelFrame.midX, y: y)
        }
        let cgDropPoint = CGPoint(x: appKitDropPoint.x, y: primaryHeight - appKitDropPoint.y)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: cgDropPoint,
                startLocation: CGPoint(x: 2100, y: 200),
                window: DraggedWindowCandidate(windowID: w2.rawValue, frame: CGRect(x: 2020, y: 100, width: 800, height: 600)),
                modifiers: [],
                edgeProximity: nil
            )
        )
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: cgDropPoint,
                startLocation: CGPoint(x: 2100, y: 200),
                window: DraggedWindowCandidate(windowID: w2.rawValue, frame: CGRect(x: 2020, y: 100, width: 800, height: 600)),
                modifiers: [],
                edgeProximity: nil
            )
        )

        for _ in 0..<80 {
            if harness.container.stageManager.stage(for: s3.id)?.windows.contains(w2) == true,
               harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        harness.container.stagesBarController.hide()

        #expect(harness.container.stageManager.stage(for: s3.id)?.windows.contains(w2) == true)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id)
        #expect(!Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID)).contains(w1))

        // 4. Re-split D1 -> s1 (w1), D2 -> s2 (w2 focused), .closeStage deletes s2 and keeps s1
        try await harness.container.stageManager.moveWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .display(d1.stableKey), reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await focusW2()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        await harness.container.dispatchShortcutAction(.closeStage)
        #expect(harness.container.stageManager.stage(for: s1) != nil)
        #expect(harness.container.stageManager.stage(for: s2.id) == nil)
    }

    // MARK: - T5-PINNED-01 (T5-BUG-21)

    @Test("T5-PINNED-01: Global stage switch does not overwrite activeStageIDByDisplay or stash windows on pinned displays")
    func t5PinnedDisplayPreservesActiveStageOnGlobalSwitch() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-pinned-01", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(98101)
        let w2 = WindowID(98201)
        let w3 = WindowID(98301)
        let pid1: pid_t = 981
        let pid2: pid_t = 982
        let pid3: pid_t = 983

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.pin.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.pin.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.pin.app3", localizedName: "App3", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Pinned Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "S3 Window", frame: CGRect(x: 150, y: 150, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid3)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Pinned Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let s3 = try await harness.container.stageManager.createStage(
            name: "S3 Target",
            mode: .native,
            primaryDisplayKey: d1.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s3.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        harness.container.monitorManager.setPinned(true, forDisplayKey: d2.stableKey)
        _ = await harness.container.monitorManager.refresh()

        _ = try await harness.container.stageManager.switchToStage(
            s3.id,
            scope: .global,
            reason: .userAction
        )

        #expect(harness.container.stageManager.activeStageID == s3.id)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s3.id)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        let stashed = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(stashed.contains(w1))
        #expect(!stashed.contains(w2))
    }

    // MARK: - T5-MULTIDISP-05 (T5-BUG-22, T5-BUG-23, Caveat 1)

    @Test("T5-MULTIDISP-05: Secondary-display tile ops, undoLayout, moveFocusedWindow(offset:), and SnapWheel bentoPreset preserve Display 1")
    func t5MultiDisplayTileOpsMoveOffsetAndSnapWheelBentoIsolation() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-05", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1a = WindowID(99101)
        let w1b = WindowID(99102)
        let w2a = WindowID(99201)
        let w2b = WindowID(99202)
        let pid1: pid_t = 991
        let pid2: pid_t = 992

        let setFocusOnW2a: () async -> Void = {
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md5.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: false),
                RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md5.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
            ])
            let f1a = (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1a)?.frame)
                ?? CGRect(x: 40, y: 60, width: 800, height: 600)
            let f1b = (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1b)?.frame)
                ?? CGRect(x: 960, y: 60, width: 800, height: 600)
            let f2a = (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2a)?.frame)
                ?? CGRect(x: 1960, y: 60, width: 800, height: 600)
            let f2b = (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2b)?.frame)
                ?? CGRect(x: 2880, y: 60, width: 800, height: 600)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: w1a, pid: pid1, title: "D1 A", frame: f1a, isMain: true, isFocused: false),
                AXWindowSnapshot(windowID: w1b, pid: pid1, title: "D1 B", frame: f1b, isMain: false, isFocused: false)
            ], for: pid1)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: w2a, pid: pid2, title: "D2 A", frame: f2a, isMain: true, isFocused: true),
                AXWindowSnapshot(windowID: w2b, pid: pid2, title: "D2 B", frame: f2b, isMain: false, isFocused: false)
            ], for: pid2)
            await harness.container.windowTracker.refreshAll()
        }

        await setFocusOnW2a()
        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = true
        harness.container.preferencesStore.stageSwitchOnSend = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 2",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1a, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w1b, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2a, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w2b, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await setFocusOnW2a()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.focusedWindowID == w2a)

        let w1aInitial = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1a)?.frame)
        let w1bInitial = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1b)?.frame)
        let w2aInitial = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2a)?.frame)
        let w2bInitial = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2b)?.frame)
        #expect(w2aInitial.minX >= 1920)
        #expect(w2bInitial.minX >= 1920)

        // 1. .growFocusedTile on D2 resizes w2a/w2b and leaves D1 w1a/w1b untouched
        await harness.container.dispatchShortcutAction(.growFocusedTile)
        await harness.container.windowTracker.refreshAll()
        let w1aAfterGrow = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1a)?.frame)
        let w1bAfterGrow = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1b)?.frame)
        let w2aAfterGrow = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2a)?.frame)
        let w2bAfterGrow = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2b)?.frame)
        #expect(w1aAfterGrow == w1aInitial)
        #expect(w1bAfterGrow == w1bInitial)
        #expect(w2aAfterGrow.width > w2aInitial.width)
        #expect(w2bAfterGrow.width < w2bInitial.width)

        // 2. .swapTileRight on D2 swaps w2a/w2b while preserving D1 w1a/w1b
        await harness.container.dispatchShortcutAction(.swapTileRight)
        await harness.container.windowTracker.refreshAll()
        let w1aAfterSwap = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1a)?.frame)
        let w1bAfterSwap = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1b)?.frame)
        let w2aAfterSwap = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2a)?.frame)
        let w2bAfterSwap = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2b)?.frame)
        #expect(w1aAfterSwap == w1aInitial)
        #expect(w1bAfterSwap == w1bInitial)
        #expect(w2aAfterSwap.minX > w2bAfterSwap.minX)

        // 3. .focusTileLeft on D2 focuses w2b (now on the left) without touching D1
        let focusCountBefore = harness.axClient.focusedWindows.count
        await harness.container.dispatchShortcutAction(.focusTileLeft)
        let focusOps = harness.axClient.focusedWindows[focusCountBefore...]
        #expect(focusOps.contains(w2b))
        #expect(!focusOps.contains(w1a))
        #expect(!focusOps.contains(w1b))

        // 4. .undoLayout reverts s2 on D2 back to pre-swap grown frames while keeping D1 unchanged
        await harness.container.dispatchShortcutAction(.undoLayout)
        await harness.container.windowTracker.refreshAll()
        let w1aAfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1a)?.frame)
        let w1bAfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1b)?.frame)
        let w2aAfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2a)?.frame)
        let w2bAfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2b)?.frame)
        #expect(w1aAfterUndo == w1aInitial)
        #expect(w1bAfterUndo == w1bInitial)
        #expect(w2aAfterUndo == w2aAfterGrow)
        #expect(w2bAfterUndo == w2bAfterGrow)

        // 5. .moveFocusedWindowToNextStage from s2 (D2) -> already-visible s1 (D1) keeps D2 on s2 and does not stash w2b
        await setFocusOnW2a()
        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNextStage)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w2a) == true)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        let stashedAfterMove = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashedAfterMove.contains(w2b))

        // 6. SnapWheel .bentoPreset executed with monitor == D2 applies TabStack/preset only to s2 and leaves s1 (.native) intact
        let dualPresetID = TabbedLayoutPresetStore.dualSplitPresetID
        let appliedOnD2 = await harness.container.snapWheelActionExecutor.execute(
            .bentoPreset(presetID: dualPresetID, label: "Dual Split"),
            targetWindowID: w2b,
            monitor: d2
        )
        #expect(appliedOnD2 == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.mode == .tabbedLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == dualPresetID)
        #expect(harness.container.stageManager.stage(for: s1)?.mode == .native)
    }

    // MARK: - T5-MULTIDISP-06 (T5-BUG-24)

    @Test("T5-MULTIDISP-06: AppRoutingRule followOnRuleRoute scopes stage switch to routed window display and preserves other displays")
    func t5MultiDisplayFollowOnRuleRoutePreservesOtherDisplays() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-06", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(99501)
        let w2 = WindowID(99502)
        let w3 = WindowID(99503)
        let pid1: pid_t = 995
        let pid2: pid_t = 996
        let pid3: pid_t = 997

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md6.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md6.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.stageFollowOnRuleRoute = true
        harness.container.stageManager.followOnRuleRoute = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage 2",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2 Routed Target",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)

        let rule = AppRoutingRule(
            bundleIdentifier: "com.t5.md6.routed",
            targetStageID: s3.id,
            targetStageName: s3.name,
            preferredDisplayKey: d2.stableKey
        )
        try harness.container.appRoutingRuleStore.upsertRule(rule, persist: true)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md6.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md6.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md6.routed", localizedName: "RoutedApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "Routed D2 Window", frame: CGRect(x: 2060, y: 120, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid3)

        await harness.container.windowTracker.refreshAll()

        let switchedD2 = await waitUntil(timeoutSeconds: 2.0) {
            harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id
                && !harness.container.stageManager.isSwitching
        }
        #expect(switchedD2 == true)
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(harness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s3.id)
        #expect(harness.container.stageManager.stage(for: s3.id)?.windows.contains(w3) == true)

        let stashed = Set(try harness.container.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!stashed.contains(w1))
        #expect(stashed.contains(w2))
        #expect(!stashed.contains(w3))
    }

    // MARK: - T5-MULTIDISP-07 (T5-BUG-25)

    @Test("T5-MULTIDISP-07: focusedTargetStage targets focused Display 2 Stage even when Display 1 Stage is empty or window is shared, while preserving single-display stale-focus guard")
    func t5FocusedTargetStageEmptyPrimaryDisplayAndStaleFocusGuard() async throws {
        // 1. Dual-display: D1 -> s1 (empty), D2 -> s2 (w2a focused)
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let dualHarness = E2EM8AppHarness(prefix: "t5-multidisp-07-dual", axGranted: true, displays: displays)
        defer { dualHarness.teardown() }

        let w2a = WindowID(99701)
        let pid2: pid_t = 998
        dualHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md7.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        dualHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2a, pid: pid2, title: "D2 Focused Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)

        await dualHarness.start()
        dualHarness.container.preferencesStore.springAnimationEnabled = false
        await dualHarness.container.windowTracker.refreshAll()

        let monitors = dualHarness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(dualHarness.container.stageManager.activeStageID)
        let s2 = try await dualHarness.container.stageManager.createStage(
            name: "D2 Focused Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await dualHarness.container.stageManager.assignWindow(w2a, toStageID: s2.id)
        _ = try await dualHarness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await dualHarness.container.windowTracker.refreshAll()

        #expect(dualHarness.container.stageManager.activeStageID == s1)
        #expect(dualHarness.container.stageManager.activeStageIDByDisplay[d1.stableKey] == s1)
        #expect(dualHarness.container.stageManager.activeStageIDByDisplay[d2.stableKey] == s2.id)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.windows.isEmpty == true)
        #expect(dualHarness.container.windowTracker.focusedWindowID == w2a)
        #expect(dualHarness.container.focusedTargetStage()?.id == s2.id)

        // Shared-window check: w2a shared in both s1 (D1) and s2 (D2) while live/focused on D2 must still resolve to s2
        try await dualHarness.container.stageManager.setWindowStages(w2a, stageIDs: [s1, s2.id], showInAllStages: false)
        #expect(dualHarness.container.focusedTargetStage()?.id == s2.id)
        try await dualHarness.container.stageManager.setWindowStages(w2a, stageIDs: [s2.id], showInAllStages: false)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.windows.isEmpty == true)

        // .setModeTabbedLayout targets s2 while keeping empty s1 in .native
        await dualHarness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(dualHarness.container.stageManager.stage(for: s2.id)?.mode == .tabbedLayout)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.mode == .native)

        // .cycleWindowMode cycles s2 (.tabbedLayout -> .native -> .bentoBox) while keeping s1 in .native
        await dualHarness.container.dispatchShortcutAction(.cycleWindowMode)
        #expect(dualHarness.container.stageManager.stage(for: s2.id)?.mode == .native)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.mode == .native)
        await dualHarness.container.dispatchShortcutAction(.cycleWindowMode)
        #expect(dualHarness.container.stageManager.stage(for: s2.id)?.mode == .bentoBox)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.mode == .native)

        // .closeStage deletes s2, moves w2a to s1, and keeps s1 alive
        await dualHarness.container.dispatchShortcutAction(.closeStage)
        #expect(dualHarness.container.stageManager.stage(for: s2.id) == nil)
        #expect(dualHarness.container.stageManager.stage(for: s1) != nil)
        #expect(dualHarness.container.stageManager.stage(for: s1)?.windows.contains(w2a) == true)

        // 2. Single-display stale-focus guard: s1 (w1) -> empty s2 while focusedWindowID still points to stashed w1
        let singleHarness = E2EM8AppHarness(prefix: "t5-multidisp-07-single", axGranted: true)
        defer { singleHarness.teardown() }

        let w1 = WindowID(99751)
        let pid1: pid_t = 999
        singleHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md7.single", localizedName: "SingleApp", isRegularActivationPolicy: true, isActive: true)
        ])
        singleHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Single D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)

        await singleHarness.start()
        singleHarness.container.preferencesStore.springAnimationEnabled = false
        await singleHarness.container.windowTracker.refreshAll()

        let singleS1 = try #require(singleHarness.container.stageManager.activeStageID)
        try await singleHarness.container.stageManager.assignWindow(w1, toStageID: singleS1)
        let singleS2 = try await singleHarness.container.stageManager.createStage(
            name: "Single Empty S2",
            mode: .native,
            switchToNewStage: false
        )

        _ = try await singleHarness.container.stageManager.switchToStage(singleS2.id, reason: .userAction)
        #expect(singleHarness.container.stageManager.activeStageID == singleS2.id)
        #expect(singleHarness.container.stageManager.stage(for: singleS2.id)?.windows.isEmpty == true)
        #expect(singleHarness.container.windowTracker.focusedWindowID == w1)
        #expect(singleHarness.container.focusedTargetStage()?.id == singleS2.id)
    }

    // MARK: - T5-MULTIDISP-08 (T5-BUG-26)

    @Test("T5-MULTIDISP-08: Empty primary TabStack stage retains placeholders & tab bars when D2 has windows in a different stage, without duplicating empty panes on shared D2")
    func t5EmptyPrimaryTabStackRetainsOverlaysWithSecondaryDisplayStageWindows() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-08", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w2 = WindowID(99802)
        let pid2: pid_t = 982
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md8.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.isMain }))
        let d2 = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await harness.container.windowTracker.refreshAll()

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let d1PlaceholdersAfterRetile = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter {
            d1.frame.intersects($0.cgContentFrame)
        }
        let d1TabBarsAfterRetile = harness.container.presetPaneTabOverlayController.activeModels.values.filter {
            d1.frame.intersects($0.cgTabBarFrame)
        }
        #expect(d1PlaceholdersAfterRetile.count == 2)
        #expect(d1TabBarsAfterRetile.count == 2)

        harness.container.refreshActiveOverlaysFromStoredState()
        let d1PlaceholdersAfterRefresh = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter {
            d1.frame.intersects($0.cgContentFrame)
        }
        let d1TabBarsAfterRefresh = harness.container.presetPaneTabOverlayController.activeModels.values.filter {
            d1.frame.intersects($0.cgTabBarFrame)
        }
        #expect(d1PlaceholdersAfterRefresh.count == 2)
        #expect(d1TabBarsAfterRefresh.count == 2)

        // Part 2: When D1 and D2 share s1 (.tabbedLayout) and w1 is on D1, D2 must NOT spawn spurious empty placeholders.
        let w1 = WindowID(99801)
        let pid1: pid_t = 981
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md8.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        await harness.container.windowTracker.refreshAll()
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        _ = try await harness.container.stageManager.switchToStage(
            s1,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        harness.container.refreshActiveOverlaysFromStoredState()

        let d2PlaceholdersShared = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter {
            d2.frame.intersects($0.cgContentFrame)
        }
        let d2TabBarsShared = harness.container.presetPaneTabOverlayController.activeModels.values.filter {
            d2.frame.intersects($0.cgTabBarFrame)
        }
        let d1TabBarsShared = harness.container.presetPaneTabOverlayController.activeModels.values.filter {
            d1.frame.intersects($0.cgTabBarFrame)
        }
        #expect(d2PlaceholdersShared.isEmpty)
        #expect(d2TabBarsShared.isEmpty)
        #expect(d1TabBarsShared.count == 2)
    }

    // MARK: - T5-MULTIDISP-09 (T5-BUG-27)

    @Test("T5-MULTIDISP-09: activeFocusedWindowID ignores stale focusedWindowID from stashed inactive stage while honoring showInAllStages")
    func t5ActiveFocusedWindowIDStaleGuardAndShowInAllStages() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-09", axGranted: true)
        defer { harness.teardown() }

        let w1 = WindowID(99901)
        let pid1: pid_t = 991
        let initialFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md9.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "S1 Window", frame: initialFrame, isMain: true, isFocused: true)
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        let s2 = try await harness.container.stageManager.createStage(
            name: "Empty S2",
            mode: .native,
            switchToNewStage: false
        )

        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)
        #expect(harness.container.stageManager.activeStageID == s2.id)
        #expect(harness.container.windowTracker.focusedWindowID == w1)
        #expect(harness.container.activeFocusedWindowID() == nil)

        let historyCountBefore = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.snapLeftHalf)
        let mutatedW1 = harness.axClient.setFrameHistory[historyCountBefore...].contains { $0.windowID == w1 }
        #expect(mutatedW1 == false)
        let w1FrameAfterSnap = try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame
        #expect(w1FrameAfterSnap == initialFrame)

        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNextStage)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.isEmpty == true)

        // When w1 is marked showInAllStages, activeFocusedWindowID() still resolves to w1.
        try await harness.container.stageManager.setWindowStages(w1, stageIDs: [s1, s2.id], showInAllStages: true)
        #expect(harness.container.activeFocusedWindowID() == w1)
    }

    // MARK: - T5-MULTIDISP-10 (T5-BUG-28)

    @Test("T5-MULTIDISP-10: openstage://stage/rename and close without ?id= target focusedTargetStage on Display 2 while explicit ?id= targets specified Stage")
    func t5URLRouteDispatcherRenameAndCloseTargetFocusedStage() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-10", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w2 = WindowID(99912)
        let pid2: pid_t = 992
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md10.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Focused", frame: CGRect(x: 2020, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { !$0.isMain }))
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let initialS1Name = try #require(harness.container.stageManager.stage(for: s1)?.name)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 Stage",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        await harness.container.windowTracker.refreshAll()
        #expect(harness.container.focusedTargetStage()?.id == s2.id)

        let renameFocusedURL = try #require(URL(string: "openstage://stage/rename?name=RenamedFocused"))
        #expect(harness.container.handleIncomingURL(renameFocusedURL) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.name == "RenamedFocused")
        #expect(harness.container.stageManager.stage(for: s1)?.name == initialS1Name)

        let renameExplicitS1URL = try #require(URL(string: "openstage://stage/rename?id=\(s1.rawValue.uuidString)&name=ExplicitPrimary"))
        #expect(harness.container.handleIncomingURL(renameExplicitS1URL) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.name == "ExplicitPrimary")
        #expect(harness.container.stageManager.stage(for: s2.id)?.name == "RenamedFocused")

        let closeFocusedURL = try #require(URL(string: "openstage://stage/close"))
        #expect(harness.container.handleIncomingURL(closeFocusedURL) == true)
        let closedS2 = await waitUntil(timeoutSeconds: 2.0) {
            harness.container.stageManager.stage(for: s2.id) == nil
        }
        #expect(closedS2 == true)
        #expect(harness.container.stageManager.stage(for: s1) != nil)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w2) == true)
    }

    // MARK: - T5-MULTIDISP-11 (T5-BUG-29)

    @Test("T5-MULTIDISP-11: moveWindow(_:toDisplayKey:) pushes layout undo snapshot for sourceStage so performLayoutUndo restores non-primary display Bento layout")
    func t5MoveWindowToDisplaySnapshotsSourceStageForLayoutUndo() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            ),
            RawDisplayInfo(
                displayID: 303,
                localizedName: "Tertiary",
                appKitFrame: CGRect(x: 3840, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 3840, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-11", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w2 = WindowID(99922)
        let w3 = WindowID(99923)
        let pid2: pid_t = 993
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md11.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 W2", frame: CGRect(x: 1960, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "D2 W3", frame: CGRect(x: 2700, y: 80, width: 700, height: 500), isMain: false, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))
        let d3 = try #require(monitors.first(where: { $0.displayID == 303 }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D2/D3 Bento Stage",
            mode: .bentoBox,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d2.stableKey),
            reason: .userAction
        )
        _ = try await harness.container.stageManager.switchToStage(
            s2.id,
            scope: .display(d3.stableKey),
            reason: .userAction
        )
        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        await harness.container.windowTracker.refreshAll()

        let w2Before = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame)
        let w3Before = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame)
        #expect(w2Before.minX >= 1920 && w2Before.maxX <= 3840)
        #expect(w3Before.minX >= 1920 && w3Before.maxX <= 3840)
        #expect(w2Before != w3Before)

        let moved = await harness.container.moveWindow(w2, toDisplayKey: d3.stableKey)
        #expect(moved == true)
        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.layoutUndoStack.peekUndo()?.stageID == s2.id)

        let w2AfterMove = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame)
        #expect(w2AfterMove.minX >= 3840)

        await harness.container.performLayoutUndo()
        await harness.container.windowTracker.refreshAll()

        let w2AfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame)
        let w3AfterUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame)
        #expect(w2AfterUndo == w2Before)
        #expect(w3AfterUndo == w3Before)
    }

    // MARK: - T5-MULTIDISP-12 (T5-BUG-30)

    @Test("T5-MULTIDISP-12: Empty secondary TabStack stage retains overlays when all monitors are empty and primary is non-native, while shared empty stage only spawns once")
    func t5EmptySecondaryTabStackRetainsOverlaysWhenAllMonitorsEmpty() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            ),
            RawDisplayInfo(
                displayID: 303,
                localizedName: "Tertiary",
                appKitFrame: CGRect(x: 3840, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 3840, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-12", axGranted: true, displays: displays)
        defer { harness.teardown() }
        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.displayID == 101 }))
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))
        let d3 = try #require(monitors.first(where: { $0.displayID == 303 }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s2.id, persist: true)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D3 Native",
            mode: .native,
            primaryDisplayKey: d3.stableKey,
            switchToNewStage: false
        )

        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s3.id, scope: .display(d3.stableKey), reason: .userAction)

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let d1Before = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d1.frame.intersects($0.cgContentFrame) }.count
        let d2Before = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d2.frame.intersects($0.cgContentFrame) }.count
        #expect(d1Before == 2)
        #expect(d2Before == 2)

        harness.container.refreshActiveOverlaysFromStoredState()
        let d1After = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d1.frame.intersects($0.cgContentFrame) }.count
        let d2After = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d2.frame.intersects($0.cgContentFrame) }.count
        let d2TabsAfter = harness.container.presetPaneTabOverlayController.activeModels.values.filter { d2.frame.intersects($0.cgTabBarFrame) }.count
        let d3After = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d3.frame.intersects($0.cgContentFrame) }.count
        #expect(d1After == 2)
        #expect(d2After == 2)
        #expect(d2TabsAfter == 2)
        #expect(d3After == 0)

        // Part 2: D1 (.native) + D2 and D3 sharing empty s2 (.tabbedLayout) -> overlays only on D2, 0 on D3.
        try harness.container.stageManager.setStageMode(id: s1, mode: .native)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d3.stableKey), reason: .userAction)

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        harness.container.refreshActiveOverlaysFromStoredState()

        let d1Shared = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d1.frame.intersects($0.cgContentFrame) }.count
        let d2Shared = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d2.frame.intersects($0.cgContentFrame) }.count
        let d2SharedTabs = harness.container.presetPaneTabOverlayController.activeModels.values.filter { d2.frame.intersects($0.cgTabBarFrame) }.count
        let d3Shared = harness.container.presetPaneTabOverlayController.emptyPlaceholderModels.values.filter { d3.frame.intersects($0.cgContentFrame) }.count
        let d3SharedTabs = harness.container.presetPaneTabOverlayController.activeModels.values.filter { d3.frame.intersects($0.cgTabBarFrame) }.count
        #expect(d1Shared == 0)
        #expect(d2Shared == 2)
        #expect(d2SharedTabs == 2)
        #expect(d3Shared == 0)
        #expect(d3SharedTabs == 0)
    }

    // MARK: - T5-MULTIDISP-13 (T5-BUG-31)

    @Test("T5-MULTIDISP-13: Cross-stage handlePresetMergeDrop and handlePresetSplitDrop transfer window ownership into targetStage and preserve multi-stage sharing")
    func t5CrossStageTabStackMergeAndSplitDropTransfersOwnership() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-13", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(99931)
        let w2 = WindowID(99932)
        let w3 = WindowID(99933)
        let pid1: pid_t = 994
        let pid2: pid_t = 995
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md13.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md13.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 W1", frame: CGRect(x: 80, y: 80, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "D1 W3", frame: CGRect(x: 1000, y: 80, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 W2", frame: CGRect(x: 2000, y: 80, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.displayID == 101 }))
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let d1PaneForW1 = try #require(
            harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w1)
        )
        let d2PaneForW2 = try #require(
            harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w2)
        )

        // 1. Cross-stage merge drop w1 from D1(s1) onto D2(s2)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: d1PaneForW1, targetPaneID: d2PaneForW2)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w1) == false)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windowRecords[w1]?.displayKey == d2.stableKey)
        let d2Key = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: d2.stableKey)
        let d1Key = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let d2HasW1 = harness.container.bentoPaneStatesByStageDisplay[d2Key]?.values.contains(where: { $0.windowIDs.contains(w1) }) ?? false
        let d1StillHasW1 = harness.container.bentoPaneStatesByStageDisplay[d1Key]?.values.contains(where: { $0.windowIDs.contains(w1) }) ?? false
        #expect(d2HasW1 == true)
        #expect(d1StillHasW1 == false)
        #expect((try harness.container.stashJournal.pendingRescueEntries()).contains(where: { $0.windowID == w1 }) == false)

        // 2. Cross-stage split drop w3 from D1(s1) onto D2(s2)
        let d1PaneForW3 = try #require(
            harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w3)
        )
        let d2PaneUpdated = try #require(
            harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w2)
        )
        await harness.container.handlePresetSplitDrop(
            windowID: w3,
            fromPane: d1PaneForW3,
            ontoPane: d2PaneUpdated,
            axis: .horizontal,
            slot: .second,
            ratio: 0.5,
            closeEmptySource: false
        )

        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w3) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w3) == false)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windowRecords[w3]?.displayKey == d2.stableKey)
        let d2HasW3 = harness.container.bentoPaneStatesByStageDisplay[d2Key]?.values.contains(where: { $0.windowIDs.contains(w3) }) ?? false
        #expect(d2HasW3 == true)

        // 3. Multi-stage sharing preservation: share w3 back into s1 while keeping s2, move w3 to D1, then merge drop onto D2(s2)
        try await harness.container.stageManager.setWindowStages(w3, stageIDs: [s1, s2.id], showInAllStages: false)
        _ = try await harness.container.windowAccessibility.applyFrame(CGRect(x: 120, y: 120, width: 700, height: 500), to: w3, animated: false)
        await harness.container.windowTracker.refreshNow()
        await harness.container.stageManager.waitForPendingTrackerEvents()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let sharedD1Pane = harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w3)
        let sharedD2Pane = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w2))
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: sharedD1Pane, targetPaneID: sharedD2Pane)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w3) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w3) == true)
        let d2HasSharedW3 = harness.container.bentoPaneStatesByStageDisplay[d2Key]?.values.contains(where: { $0.windowIDs.contains(w3) }) ?? false
        #expect(d2HasSharedW3 == true)
    }

    // MARK: - T5-MULTIDISP-14 (T5-BUG-32)

    @Test("T5-MULTIDISP-14: Cross-stage Auto-BSP commitBSPInsertion moves window into targetStage and retains it in target TileTreeRoot after retile")
    func t5CrossStageAutoBSPCommitInsertionTransfersOwnership() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-14", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(99941)
        let w2 = WindowID(99942)
        let pid1: pid_t = 996
        let pid2: pid_t = 997
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md14.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md14.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 W1", frame: CGRect(x: 80, y: 80, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 W2", frame: CGRect(x: 2000, y: 80, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.displayID == 101 }))
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 AutoBSP",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        await harness.container.commitBSPInsertion(
            windowID: w1,
            targetLeafID: w2,
            axis: .horizontal,
            slot: .second,
            stageID: s2.id,
            monitor: d2
        )
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w1) == false)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windowRecords[w1]?.displayKey == d2.stableKey)

        let d2Key = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: d2.stableKey)
        let d1Key = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.tileTreesByStageDisplay[d2Key]?.allWindowIDs.contains(w1) == true)
        #expect(harness.container.tileTreesByStageDisplay[d2Key]?.allWindowIDs.contains(w2) == true)
        #expect(harness.container.tileTreesByStageDisplay[d1Key]?.allWindowIDs.contains(w1) != true)
        #expect((try harness.container.stashJournal.pendingRescueEntries()).contains(where: { $0.windowID == w1 }) == false)
    }

    // MARK: - T5-MULTIDISP-15 (T5-BUG-33)

    @Test("T5-MULTIDISP-15: restoreWorkspaceLayoutAndIsolateStagesOnLaunch retiles secondary TabStack display when primary display is native")
    func t5LaunchRestoreRetilesSecondaryTabStackWhenPrimaryIsNative() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let workspace = E2ETempWorkspace(prefix: "t5-multidisp-15")
        defer { workspace.cleanup() }

        let w1 = WindowID(99951)
        let w2 = WindowID(99952)
        let w3 = WindowID(99953)
        let pid1: pid_t = 998
        let pid2: pid_t = 999
        let apps = [
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md15.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md15.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false)
        ]
        let p1Wins = [
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 Native", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ]
        let p2Wins = [
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Tab A", frame: CGRect(x: 2000, y: 100, width: 700, height: 500), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "D2 Tab B", frame: CGRect(x: 2800, y: 100, width: 700, height: 500), isMain: false, isFocused: false)
        ]

        var d2StableKey = ""
        do {
            let h1 = E2EM8AppHarness(prefix: "t5-multidisp-15-a", existingWorkspace: workspace, displays: displays)
            h1.runningAppProvider.setApplications(apps)
            h1.axClient.setWindows(p1Wins, for: pid1)
            h1.axClient.setWindows(p2Wins, for: pid2)
            await h1.start()
            h1.container.preferencesStore.springAnimationEnabled = false
            await h1.container.windowTracker.refreshAll()

            let monitors = h1.container.monitorManager.connectedMonitors()
            let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))
            d2StableKey = d2.stableKey

            let s1 = try #require(h1.container.stageManager.activeStageID)
            try await h1.container.stageManager.assignWindow(w1, toStageID: s1)

            let s2 = try await h1.container.stageManager.createStage(
                name: "D2 TabStack",
                mode: .tabbedLayout,
                primaryDisplayKey: d2.stableKey,
                switchToNewStage: false
            )
            try h1.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s2.id, persist: true)
            try await h1.container.stageManager.assignWindow(w2, toStageID: s2.id)
            try await h1.container.stageManager.assignWindow(w3, toStageID: s2.id)
            _ = try await h1.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
            await h1.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            _ = h1.container.saveWorkspaceLayoutNow(reason: .manual)
            h1.teardown(cleanupWorkspace: false)
        }

        let h2 = E2EM8AppHarness(prefix: "t5-multidisp-15-b", existingWorkspace: workspace, displays: displays)
        defer { h2.teardown() }
        h2.runningAppProvider.setApplications(apps)
        h2.axClient.setWindows(p1Wins, for: pid1)
        h2.axClient.setWindows(p2Wins, for: pid2)
        await h2.start()

        let d2 = try #require(h2.container.monitorManager.connectedMonitors().first(where: { $0.stableKey == d2StableKey }))
        let d2TabBars = h2.container.presetPaneTabOverlayController.activeModels.values.filter {
            d2.frame.intersects($0.cgTabBarFrame)
        }
        #expect(d2TabBars.count == 2)
    }

    // MARK: - T5-MULTIDISP-16 (T5-BUG-34)

    @Test("T5-MULTIDISP-16: SnapWheel injectedLiveStagesConfiguration and presentCombinedOverlays highlight stageForMon assigned Bento preset on secondary display")
    func t5SnapWheelAndOverlayPresetSelectionUsesDisplayStagePreset() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-16", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w2 = WindowID(99962)
        let pid2: pid_t = 1002
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md16.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "D2 Window", frame: CGRect(x: 2000, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))

        let presetA = TabbedLayoutPresetStore.dualSplitPresetID
        let presetB = TabbedLayoutPresetStore.focusSidebarPresetID

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(presetA, to: s1, persist: true)

        let s2 = try await harness.container.stageManager.createStage(
            name: "D2 TabStack",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(presetB, to: s2.id, persist: true)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let wheelConfig = harness.container.injectedLiveStagesConfiguration(
            from: .twoRingPreset,
            monitor: d2,
            targetWindowID: w2
        )
        let modesSector = try #require(
            wheelConfig.outerSectors.first(where: { sector in
                sector.subItems.contains { item in
                    if case .bentoPreset = item.action { return true }
                    return false
                }
            })
        )
        let checkedPresetIDs: [UUID] = modesSector.subItems.compactMap { item in
            guard case let .bentoPreset(presetID, _) = item.action,
                  item.label.hasPrefix("• ") else {
                return nil
            }
            return presetID
        }
        #expect(checkedPresetIDs == [presetB])

        let selectedOverlayPresets = harness.container.presetPaneTabOverlayController.availablePresets
            .filter(\.isSelected)
            .map(\.id)
        #expect(selectedOverlayPresets == [presetB])
    }

    // MARK: - T5-MULTIDISP-17 (T5-BUG-35)

    @Test("T5-MULTIDISP-17: NativeTabGroupStripOverlayController filters by active display stage .native mode and syncs across single & multi-display stage switches")
    func t5NativeTabGroupStripLifecycleAcrossSingleAndMultiDisplaySwitches() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-17", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(99971)
        let w2 = WindowID(99972)
        let w3 = WindowID(99973)
        let w4 = WindowID(99974)
        let w5 = WindowID(99975)
        let pid1: pid_t = 1011
        let pid2: pid_t = 1012
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md17.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md17.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1 A", frame: CGRect(x: 100, y: 120, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "D1 B", frame: CGRect(x: 180, y: 150, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w5, pid: pid1, title: "Other", frame: CGRect(x: 2100, y: 150, width: 800, height: 600))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "D2 A", frame: CGRect(x: 2000, y: 120, width: 800, height: 600), isMain: true),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "D2 B", frame: CGRect(x: 2080, y: 150, width: 800, height: 600))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first(where: { $0.displayID == 101 }))
        let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let s2Native = try await harness.container.stageManager.createStage(
            name: "D2 Native",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2Native.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2Native.id)

        let s3Tabbed = try await harness.container.stageManager.createStage(
            name: "D2 Tabbed",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(w5, toStageID: s3Tabbed.id)

        // Show s2Native on D2 while s1 remains active on D1.
        _ = try await harness.container.stageManager.switchToStage(s2Native.id, scope: .display(d2.stableKey), reason: .userAction)
        await harness.container.windowTracker.refreshAll()

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w4, onto: w3) == true)
        let g1 = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        let g2 = try #require(harness.container.nativeTabGroupController.group(containing: w3))
        #expect(g1.displayStableKey == d1.stableKey)
        #expect(g2.displayStableKey == d2.stableKey)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] != nil)

        // Multi-display switch: D2 switches away to s3Tabbed (.tabbedLayout) while D1 stays on s1 (.native).
        _ = try await harness.container.stageManager.switchToStage(s3Tabbed.id, scope: .display(d2.stableKey), reason: .userAction)
        let d2SwitchedDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < d2SwitchedDeadline {
            if harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil,
               harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] == nil {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] == nil)

        // Return D2 to s2Native (.native) -> D2's strip is restored alongside D1's.
        _ = try await harness.container.stageManager.switchToStage(s2Native.id, scope: .display(d2.stableKey), reason: .userAction)
        let d2RestoredDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < d2RestoredDeadline {
            if harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil,
               harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] != nil {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] != nil)

        // Global switch to s3Tabbed clears both strips; returning to s1 restores g1 on D1.
        _ = try await harness.container.stageManager.switchToStage(s3Tabbed.id, scope: .global, reason: .userAction)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)

        _ = try await harness.container.stageManager.switchToStage(s1, scope: .display(d1.stableKey), reason: .userAction)
        let d1RestoredDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < d1RestoredDeadline {
            if harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id] != nil {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g1.id]?.windowIDs == [w1, w2])
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g2.id] == nil)
    }

    // MARK: - T5-MULTIDISP-18 (T5-BUG-36)

    @Test("T5-MULTIDISP-18: captureWorkspaceLayoutRecord preserves primary activeStage windowRecord when shared window is live on secondary active display")
    func t5CaptureWorkspaceLayoutRecordDoesNotClobberPrimaryActiveStageSharedWindow() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let workspace = E2ETempWorkspace(prefix: "t5-multidisp-18")
        defer { workspace.cleanup() }

        let w1 = WindowID(99981)
        let pid1: pid_t = 1021
        let d1Frame = CGRect(x: 120, y: 130, width: 760, height: 540)
        let d2Frame = CGRect(x: 2050, y: 140, width: 840, height: 610)
        let apps = [
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md18.app1", localizedName: "SharedApp", isRegularActivationPolicy: true, isActive: true)
        ]

        var d1Key = ""
        var d2Key = ""
        var s1ID = StageID()
        var s2ID = StageID()

        do {
            let h1 = E2EM8AppHarness(prefix: "t5-multidisp-18-a", existingWorkspace: workspace, displays: displays)
            h1.runningAppProvider.setApplications(apps)
            h1.axClient.setWindows([
                AXWindowSnapshot(windowID: w1, pid: pid1, title: "Shared", frame: d1Frame, isMain: true, isFocused: true)
            ], for: pid1)

            await h1.start()
            await h1.container.windowTracker.refreshAll()

            let monitors = h1.container.monitorManager.connectedMonitors()
            let d1 = try #require(monitors.first(where: { $0.displayID == 101 }))
            let d2 = try #require(monitors.first(where: { $0.displayID == 202 }))
            d1Key = d1.stableKey
            d2Key = d2.stableKey

            s1ID = try #require(h1.container.stageManager.activeStageID)
            try await h1.container.stageManager.assignWindow(w1, toStageID: s1ID)
            h1.container.stageManager.updateWindowFrameRecord(
                w1,
                inStageID: s1ID,
                frame: PersistedRect(d1Frame),
                displayKey: d1Key
            )

            let s2 = try await h1.container.stageManager.createStage(
                name: "Secondary Stage",
                mode: .native,
                primaryDisplayKey: d2Key,
                switchToNewStage: false
            )
            s2ID = s2.id
            try await h1.container.stageManager.shareWindow(w1, toStageID: s2ID, atZIndex: nil)
            _ = try await h1.container.stageManager.switchToStage(s2ID, scope: .display(d2Key), reason: .userAction)

            // Move live w1 onto D2 while both s1 (D1, activeStageID) and s2 (D2) remain active.
            h1.axClient.setWindows([
                AXWindowSnapshot(windowID: w1, pid: pid1, title: "Shared", frame: d2Frame, isMain: true, isFocused: true)
            ], for: pid1)
            await h1.container.windowTracker.refreshAll()

            let captured = h1.container.captureWorkspaceLayoutRecord()
            let s1Snap = try #require(captured.stageSnapshots.first(where: { $0.stageID == s1ID }))
            let s2Snap = try #require(captured.stageSnapshots.first(where: { $0.stageID == s2ID }))
            let s1Rec = try #require(s1Snap.windowRecords.first(where: { $0.windowID == w1 }))
            let s2Rec = try #require(s2Snap.windowRecords.first(where: { $0.windowID == w1 }))

            #expect(s1Rec.displayKey == d1Key)
            #expect(s1Rec.lastKnownFrame?.cgRect == d1Frame)
            #expect(s2Rec.displayKey == d2Key)
            #expect(s2Rec.lastKnownFrame?.cgRect == d2Frame)

            _ = h1.container.saveWorkspaceLayoutNow(reason: .manual)
            h1.teardown(cleanupWorkspace: false)
        }

        let h2 = E2EM8AppHarness(prefix: "t5-multidisp-18-b", existingWorkspace: workspace, displays: displays)
        defer { h2.teardown() }
        h2.runningAppProvider.setApplications(apps)
        h2.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Shared", frame: d2Frame, isMain: true, isFocused: true)
        ], for: pid1)
        await h2.start()

        let restoredS1Rec = try #require(h2.container.stageManager.stage(for: s1ID)?.windowRecords[w1])
        #expect(restoredS1Rec.displayKey == d1Key)
        #expect(restoredS1Rec.lastKnownFrame?.cgRect == d1Frame)
    }

    // MARK: - T5-MULTIDISP-19 (T5-BUG-37)

    @Test("T5-MULTIDISP-19: StagesBarController.moveWindow, MenuBarManager.triggerMoveWindow, and DragDropCoordinator card drop clean up NativeTabGroup, tabStackHiddenWindowIDs, and Bento/AutoBSP state")
    func t5UiWindowMovesCleanUpNativeTabGroupHiddenTabsAndLayoutState() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-19", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(99991)
        let w2 = WindowID(99992)
        let w3 = WindowID(99993)
        let w4 = WindowID(99994)
        let pid1: pid_t = 1031
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md19.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 150, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 240, y: 180, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w4, pid: pid1, title: "W4", frame: CGRect(x: 320, y: 210, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(name: "Target Stage", mode: .native, switchToNewStage: false)

        // 1. StagesBarController.moveWindow removes w1 from NativeTabGroup, dismisses strip, and prunes savedNativeFramesByStage.
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        harness.container.savedNativeFramesByStage[s1] = [w1: CGRect(x: 80, y: 120, width: 800, height: 600), w2: CGRect(x: 160, y: 150, width: 800, height: 600)]
        #expect(harness.container.nativeTabGroupController.group(containing: w1) != nil)
        #expect(!harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)

        let movedViaStagesBar = await harness.container.stagesBarController.moveWindow(w1, toStage: s2.id)
        #expect(movedViaStagesBar == true)
        #expect(harness.container.nativeTabGroupController.group(containing: w1) == nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)
        #expect(harness.container.savedNativeFramesByStage[s1]?[w1] == nil)

        // 2. MenuBarManager.triggerMoveWindow un-hides hidden TabStack window w3 (alpha = 1.0) and prunes Bento pane state.
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let s1SDKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let paneID = try #require(harness.container.bentoPaneStatesByStageDisplay[s1SDKey]?.keys.first)
        var paneState = try #require(harness.container.bentoPaneStatesByStageDisplay[s1SDKey]?[paneID])
        paneState.windowIDs = [w2, w3, w4]
        paneState.activeTabIndex = 0
        paneState.syncLauncherState()
        harness.container.bentoPaneStatesByStageDisplay[s1SDKey] = [paneID: paneState]
        harness.container.syncTabStackInactiveVisibility(activeWindows: [w2], inactiveWindows: [w3, w4])
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w3))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w3] == 0.0)

        await harness.container.menuBarManager.triggerMoveWindow(w3, toStageID: s2.id)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w3))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w3] == 1.0)
        let prunedPane = try #require(harness.container.bentoPaneStatesByStageDisplay[s1SDKey]?[paneID])
        #expect(!prunedPane.windowIDs.contains(w3))

        // 3. DragDropCoordinator StagesBar card drop prunes AutoBSP tile tree state in source stage.
        try harness.container.stageManager.setStageMode(id: s1, mode: .native)
        harness.container.preferencesStore.tilingAutoBSPEnabled = true
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.tileTreesByStageDisplay[s1SDKey]?.allWindowIDs.contains(w4) == true)

        harness.container.stagesBarController.show(onDisplayID: d1.displayID, pinned: true)
        let panelFrame = try #require(harness.container.stagesBarController.activePanel?.frame)
        let cards = harness.container.stagesBarController.cards
        let s2Index = try #require(cards.firstIndex(where: { $0.id == s2.id }))
        let targetAppKitPoint: CGPoint
        if harness.container.stagesBarController.configuration.edge.isHorizontal {
            let slotWidth = panelFrame.width / CGFloat(max(1, cards.count))
            targetAppKitPoint = CGPoint(x: panelFrame.minX + slotWidth * (CGFloat(s2Index) + 0.5), y: panelFrame.midY)
        } else {
            let slotHeight = panelFrame.height / CGFloat(max(1, cards.count))
            let topSlotOffset = CGFloat(s2Index) + 0.5
            targetAppKitPoint = CGPoint(x: panelFrame.midX, y: panelFrame.maxY - slotHeight * topSlotOffset)
        }
        #expect(
            AppContainer.stagesBarCardID(
                atAppKitPoint: targetAppKitPoint,
                panelFrame: panelFrame,
                cards: cards,
                edge: harness.container.stagesBarController.configuration.edge
            ) == s2.id
        )
        let cgDropPoint = CGPoint(x: targetAppKitPoint.x, y: d1.frame.height - targetAppKitPoint.y)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: cgDropPoint,
                startLocation: CGPoint(x: 360, y: 240),
                window: DraggedWindowCandidate(windowID: w4.rawValue, frame: CGRect(x: 320, y: 210, width: 800, height: 600)),
                modifiers: [],
                edgeProximity: nil
            )
        )

        let dropDeadline = ContinuousClock.now + .milliseconds(1500)
        while ContinuousClock.now < dropDeadline {
            if harness.container.stageManager.stage(for: s2.id)?.windows.contains(w4) == true {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w4) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w4) == false)
        #expect(harness.container.tileTreesByStageDisplay[s1SDKey]?.allWindowIDs.contains(w4) != true)
    }

    // MARK: - T5-MULTIDISP-20 (T5-BUG-38)

    @Test("T5-MULTIDISP-20: .windowClosed in .native mode updates/dissolves NativeTabGroup, prunes split ratios, and dismisses strip")
    func t5WindowClosedInNativeModeUpdatesAndDissolvesNativeTabGroupAndStrip() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-20", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(91201)
        let w2 = WindowID(91202)
        let w3 = WindowID(91203)
        let pid1: pid_t = 1201
        let pid2: pid_t = 1202
        let pid3: pid_t = 1203
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md20.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md20.app2", localizedName: "App2", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md20.app3", localizedName: "App3", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 1100, height: 700), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "W2", frame: CGRect(x: 180, y: 140, width: 900, height: 640))
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "W3", frame: CGRect(x: 260, y: 160, width: 900, height: 640))
        ], for: pid3)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2, w3])

        // Make w2 the active tab and seed a split pair (w1, w2) with cached initial ratio to verify pruning.
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(group.id, w1, w2)
        let splitPair = try #require(harness.container.nativeTabGroupController.splitPair(containing: w2, inGroup: group.id))
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(group.id, splitPair.id, 0.1)
        #expect(harness.container.initialNativeSplitRatioByPairID[splitPair.id] != nil)

        try harness.container.nativeTabGroupController.switchTab(to: w2, inGroup: group.id)
        harness.container.refreshNativeTabGroupStrips()
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == w2)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[group.id]?.windowIDs == [w1, w2, w3])

        // Close w2 (activeWindowID) via app termination + refreshAll -> 3 -> 2 update.
        harness.axClient.setWindows([], for: pid2)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md20.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md20.app3", localizedName: "App3", isRegularActivationPolicy: true)
        ])
        await harness.container.windowTracker.refreshAll()

        let step1Deadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < step1Deadline {
            if harness.container.nativeTabGroupController.group(id: group.id)?.windowIDs == [w1, w3],
               harness.container.nativeTabGroupStripOverlayController.activeModels[group.id]?.windowIDs == [w1, w3] {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let updatedGroup = try #require(harness.container.nativeTabGroupController.group(id: group.id))
        #expect(updatedGroup.windowIDs == [w1, w3])
        #expect(updatedGroup.activeWindowID != nil && updatedGroup.activeWindowID != w2)
        #expect(updatedGroup.splitPairs.isEmpty)
        #expect(harness.container.initialNativeSplitRatioByPairID[splitPair.id] == nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[group.id]?.windowIDs == [w1, w3])

        // Close w3 -> 2 -> 1 dissolves group and dismisses strip in .native mode.
        harness.axClient.setWindows([], for: pid3)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md20.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        await harness.container.windowTracker.refreshAll()

        let step2Deadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < step2Deadline {
            if harness.container.nativeTabGroupController.allGroups().isEmpty,
               harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)
    }

    // MARK: - T5-MULTIDISP-21 (T5-BUG-39)

    @Test("T5-MULTIDISP-21: Desktop exposure entry dismisses NativeTabGroupStripOverlay and exit in .native mode restores it")
    func t5DesktopExposureExitInNativeModeRestoresNativeTabGroupStrip() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-21", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(91211)
        let w2 = WindowID(91212)
        let pid1: pid_t = 1211
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md21.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 100, y: 120, width: 820, height: 620), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 200, y: 160, width: 820, height: 620))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2])

        // Enter desktop exposure -> strip dismisses.
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)
        let dismissedDeadline = ContinuousClock.now + .milliseconds(800)
        while ContinuousClock.now < dismissedDeadline {
            if harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)

        // Exit desktop exposure in .native mode -> strip restores after space-transition grace window & recovery task settle.
        try await Task.sleep(for: .milliseconds(550))
        #expect(harness.container.desktopExposureMonitor.evaluateNow() == false)
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)
        let restoredDeadline = ContinuousClock.now + .milliseconds(1500)
        while ContinuousClock.now < restoredDeadline {
            if harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2] {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2])
    }

    // MARK: - T5-MULTIDISP-22 (T5-BUG-40)

    @Test("T5-MULTIDISP-22: tilingAutoBSPEnabled suppresses NativeTabGroup strips, drag-stacking, and .tabbedLayout -> .native conversion, and disabling restores strips")
    func t5AutoBspGuardsNativeTabGroupStripsDragStackingAndConversion() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-22", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(91221)
        let w2 = WindowID(91222)
        let w3 = WindowID(91223)
        let pid1: pid_t = 1221
        let f1 = CGRect(x: 80, y: 120, width: 800, height: 600)
        let f2 = CGRect(x: 200, y: 180, width: 800, height: 600)
        let f3 = CGRect(x: 400, y: 220, width: 700, height: 550)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md22.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: f1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: f2),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: f3)
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        harness.container.preferencesStore.nativeStackModifier = .option
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2])

        // 1. Enable AutoBSP -> windows BSP-tile and NativeTabGroup floating strip dismisses.
        await harness.container.dispatchShortcutAction(.toggleAutoTile)
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == true)
        let sdKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.tileTreesByStageDisplay[sdKey] != nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)

        // 2. Option-drag of w3 onto w1 while AutoBSP is active must NOT trigger NativeStack stacking.
        let liveW1Frame = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: CGPoint(x: liveW1Frame.midX, y: liveW1Frame.midY),
                startLocation: CGPoint(x: f3.midX, y: f3.minY + 12),
                window: DraggedWindowCandidate(windowID: w3.rawValue, frame: f3),
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.nativeTabGroupController.group(containing: w3) == nil)
        #expect(harness.container.nativeTabGroupController.group(id: g.id)?.windowIDs == [w1, w2])

        // 3. Disable AutoBSP -> restores NativeTabGroup frames and strip cleanly.
        await harness.container.dispatchShortcutAction(.toggleAutoTile)
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == false)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2])
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame == g.frame)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w2)?.frame == g.frame)

        // 4. .tabbedLayout -> .native while tilingAutoBSPEnabled == true does NOT create orphan NativeTabGroups or strips, and retile BSP-tiles cleanly.
        _ = try harness.container.nativeTabGroupController.removeWindow(w2)
        harness.container.refreshNativeTabGroupStrips()
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        let paneB = try #require(dualSplit.rootNode.allPaneIDs.last)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])

        harness.container.preferencesStore.tilingAutoBSPEnabled = true
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.tileTreesByStageDisplay[sdKey] != nil)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)
    }

    // MARK: - T5-MULTIDISP-23 (T5-BUG-41)

    @Test("T5-MULTIDISP-23: StageManager.removeWindow / setWindowStages updates/dissolves NativeTabGroup, refreshes strips, and cleans tabStackHiddenWindowIDs")
    func t5WindowStageAssignmentsChangedCleansUpNativeTabGroupAndHiddenTabStackState() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-23", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(91231)
        let w2 = WindowID(91232)
        let w3 = WindowID(91233)
        let pid1: pid_t = 1231
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md23.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 150, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 240, y: 180, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Other Stage", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)
        try await harness.container.stageManager.shareWindow(w1, toStageID: s2.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w2, toStageID: s2.id, atZIndex: nil)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        try harness.container.nativeTabGroupController.switchTab(to: w1, inGroup: g.id)
        harness.container.refreshNativeTabGroupStrips()
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w1, w2, w3])

        // 1. Remove active tab w1 from s1 via StageManager.removeWindow -> w1 leaves group, [w2, w3] keep live strip.
        try await harness.container.stageManager.removeWindow(w1, fromStageID: s1)
        let step1Deadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < step1Deadline {
            if harness.container.nativeTabGroupController.group(containing: w1) == nil,
               harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w2, w3] {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.group(containing: w1) == nil)
        let remaining = try #require(harness.container.nativeTabGroupController.group(id: g.id))
        #expect(remaining.windowIDs == [w2, w3])
        #expect(remaining.activeWindowID != w1)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w2, w3])

        // 2. Remove w2 from s1 via setWindowStages -> 2 -> 1 dissolves group and dismisses strip.
        try await harness.container.stageManager.setWindowStages(w2, stageIDs: [s2.id], showInAllStages: false)
        let step2Deadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < step2Deadline {
            if harness.container.nativeTabGroupController.allGroups().isEmpty,
               harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels.isEmpty)

        // 3. Inactive stage assignment change (!touchesActiveStage) cleans stale tabStackHiddenWindowIDs & restores alpha 1.0.
        let s3 = try await harness.container.stageManager.createStage(name: "Third Stage", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.shareWindow(w1, toStageID: s3.id, atZIndex: nil)
        harness.container.tabStackHiddenWindowIDs.insert(w1)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: w1)

        try await harness.container.stageManager.removeWindow(w1, fromStageID: s3.id)
        let step3Deadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < step3Deadline {
            if !harness.container.tabStackHiddenWindowIDs.contains(w1),
               harness.skyLightBridge.snapshot().windowAlphas[w1] == 1.0 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w1))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 1.0)
    }

    // MARK: - T5-MULTIDISP-24 (T5-BUG-42)

    @Test("T5-MULTIDISP-24: Split-pair partner frames restore to group.frame on .windowClosed, onCloseSplitPair with 3rd tab active, and onDetachTab")
    func t5NativeSplitPairPartnerFramesRestoreOnCloseDetachAndCloseSplit() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-24", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92001)
        let w2 = WindowID(92002)
        let w3 = WindowID(92003)
        let pid1: pid_t = 2001
        let pid2: pid_t = 2002
        let pid3: pid_t = 2003
        let groupOriginFrame = CGRect(x: 80, y: 120, width: 1100, height: 700)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md24.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md24.app2", localizedName: "App2", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md24.app3", localizedName: "App3", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: groupOriginFrame, isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "W2", frame: CGRect(x: 200, y: 180, width: 900, height: 600))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        // 1. 2-window split pair -> close w2 via .windowClosed -> surviving w1 restores to groupOriginFrame.
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        let g1 = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g1.id, w1, w2)
        let pair1 = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: g1.id))
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(g1.id, pair1.id, 0.05)

        let splitDeadline = ContinuousClock.now + .milliseconds(800)
        while ContinuousClock.now < splitDeadline {
            if let f1 = try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame,
               f1.width < groupOriginFrame.width - 100 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let splitW1Frame = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame)
        #expect(splitW1Frame.width < groupOriginFrame.width - 100)

        harness.axClient.setWindows([], for: pid2)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md24.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        await harness.container.windowTracker.refreshAll()

        let restoreDeadline1 = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < restoreDeadline1 {
            if harness.container.nativeTabGroupController.allGroups().isEmpty,
               (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == groupOriginFrame {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.initialNativeSplitRatioByPairID.isEmpty)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame == groupOriginFrame)

        // 2. 3-window group -> split (w1, w2), activate w3, then onCloseSplitPair restores w1, w2, and w3 to groupOriginFrame.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md24.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md24.app2", localizedName: "App2", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.t5.md24.app3", localizedName: "App3", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "W2", frame: CGRect(x: 200, y: 180, width: 900, height: 600))
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "W3", frame: CGRect(x: 240, y: 200, width: 900, height: 600))
        ], for: pid3)
        await harness.container.windowTracker.refreshAll()
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let g2 = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g2.id, w1, w2)
        let pair2 = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: g2.id))
        try harness.container.nativeTabGroupController.switchTab(to: w3, inGroup: g2.id)

        let splitDeadline2 = ContinuousClock.now + .milliseconds(800)
        while ContinuousClock.now < splitDeadline2 {
            if let f1 = try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame,
               let f2 = try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame,
               f1.width < groupOriginFrame.width - 100 && f2.width < groupOriginFrame.width - 100 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        harness.container.nativeTabGroupStripOverlayController.onCloseSplitPair?(g2.id, pair2.id)
        let restoreDeadline2 = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < restoreDeadline2 {
            if (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == groupOriginFrame,
               (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == groupOriginFrame,
               (try? harness.axClient.readWindowSnapshot(pid: pid3, windowID: w3)?.frame) == groupOriginFrame {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame == groupOriginFrame)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame == groupOriginFrame)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid3, windowID: w3)?.frame == groupOriginFrame)

        // 3. Re-split (w1, w2) and call onDetachTab(w2) -> surviving w1 restores to groupOriginFrame.
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g2.id, w1, w2)
        let splitDeadline3 = ContinuousClock.now + .milliseconds(800)
        while ContinuousClock.now < splitDeadline3 {
            if let f1 = try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame,
               f1.width < groupOriginFrame.width - 100 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        harness.container.nativeTabGroupStripOverlayController.onDetachTab?(g2.id, w2)
        let restoreDeadline3 = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < restoreDeadline3 {
            if harness.container.nativeTabGroupController.group(id: g2.id)?.windowIDs == [w1, w3],
               (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == groupOriginFrame {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.group(id: g2.id)?.windowIDs == [w1, w3])
        #expect(harness.container.nativeTabGroupController.group(id: g2.id)?.splitPairs.isEmpty == true)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame == groupOriginFrame)

        // 4. Re-split (w1, w3) and close w3 so .stagesUpdated + .windowClosed evict w3 and restore w1 deterministically.
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g2.id, w1, w3)
        let splitDeadline4 = ContinuousClock.now + .milliseconds(800)
        while ContinuousClock.now < splitDeadline4 {
            if let f1 = try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame,
               f1.width < groupOriginFrame.width - 100 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        harness.axClient.setWindows([], for: pid3)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md24.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        await harness.container.windowTracker.refreshAll()
        let restoreDeadline4 = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < restoreDeadline4 {
            if harness.container.nativeTabGroupController.allGroups().isEmpty,
               (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == groupOriginFrame {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame == groupOriginFrame)
    }

    // MARK: - T5-MULTIDISP-25 (T5-BUG-43)

    @Test("T5-MULTIDISP-25: cleanupNativeTilingAndRestoreFrames does not mutate parked windows of inactive stage NativeTabGroup on same monitor")
    func t5CleanupNativeTilingDoesNotMutateInactiveStageNativeTabGroup() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-25", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92011)
        let w2 = WindowID(92012)
        let w3 = WindowID(92013)
        let w4 = WindowID(92014)
        let pid1: pid_t = 2011
        let pid2: pid_t = 2012
        let groupFrame = CGRect(x: 100, y: 120, width: 800, height: 600)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md25.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md25.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 800, y: 80, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "W3", frame: groupFrame),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "W4", frame: CGRect(x: 240, y: 180, width: 800, height: 600))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w4, onto: w3) == true)
        _ = try await harness.container.stageManager.switchToStage(s1, reason: .userAction)

        let parkedFrame = CGRect(x: 1918, y: 1078, width: 800, height: 600)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "W3", frame: parkedFrame),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "W4", frame: parkedFrame)
        ], for: pid2)
        await harness.container.windowTracker.refreshAll()

        let parkedW3 = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame)
        let parkedW4 = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w4)?.frame)
        #expect(parkedW3 == parkedFrame)
        #expect(parkedW4 == parkedFrame)

        await harness.container.dispatchShortcutAction(.toggleAutoTile)
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == true)
        await harness.container.dispatchShortcutAction(.toggleAutoTile)
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == false)

        #expect(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame == parkedW3)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w4)?.frame == parkedW4)
    }

    // MARK: - T5-MULTIDISP-26 (T5-BUG-44)

    @Test("T5-MULTIDISP-26: Back-to-back windowStageAssignmentsChanged events serialize without dropping prior window cleanup")
    func t5WindowStageAssignmentsChangedSerializesWithoutDroppingCleanup() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-26", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92021)
        let w2 = WindowID(92022)
        let pid1: pid_t = 2021
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md26.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 800, y: 80, width: 700, height: 500))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Inactive Tabbed", mode: .tabbedLayout, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.shareWindow(w1, toStageID: s2.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w2, toStageID: s2.id, atZIndex: nil)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        let paneB = try #require(dualSplit.rootNode.allPaneIDs.last)
        let sdKey = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: d1.stableKey)
        var paneStates = harness.container.bentoSolver.initialPaneStates(for: dualSplit)
        paneStates[paneA]?.windowIDs = [w1]
        paneStates[paneA]?.activeTabIndex = 0
        paneStates[paneB]?.windowIDs = [w2]
        paneStates[paneB]?.activeTabIndex = 0
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = paneStates

        // Back-to-back removals from inactive s2 must BOTH clean bentoPaneStatesByStageDisplay.
        try await harness.container.stageManager.removeWindow(w1, fromStageID: s2.id)
        try await harness.container.stageManager.removeWindow(w2, fromStageID: s2.id)

        let cleanupDeadline = ContinuousClock.now + .milliseconds(1200)
        while ContinuousClock.now < cleanupDeadline {
            let remaining = Set(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? [])
            if remaining.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let remainingIDs = Set(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? [])
        #expect(!remainingIDs.contains(w1))
        #expect(!remainingIDs.contains(w2))
    }

    // MARK: - T5-MULTIDISP-27 (T5-BUG-45)

    @Test("T5-MULTIDISP-27: StageManager.deleteStage with shared windows reconciles NativeTabGroup and keeps remaining strip active")
    func t5DeleteStageWithSharedWindowsReconcilesNativeTabGroupAndStrip() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-27", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92031)
        let w2 = WindowID(92032)
        let w3 = WindowID(92033)
        let pid1: pid_t = 2031
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md27.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 160, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 240, y: 200, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        let s3 = try await harness.container.stageManager.createStage(name: "Stage 3", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)
        try await harness.container.stageManager.shareWindow(w1, toStageID: s3.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w2, toStageID: s2.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w3, toStageID: s2.id, atZIndex: nil)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        try harness.container.nativeTabGroupController.switchTab(to: w1, inGroup: g.id)
        harness.container.refreshNativeTabGroupStrips()

        try await harness.container.stageManager.deleteStage(id: s1, moveWindowsTo: s2.id)

        let reconcileDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < reconcileDeadline {
            if harness.container.nativeTabGroupController.group(containing: w1) == nil,
               harness.container.nativeTabGroupController.group(id: g.id)?.windowIDs == [w2, w3],
               harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w2, w3] {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.nativeTabGroupController.group(containing: w1) == nil)
        let updated = try #require(harness.container.nativeTabGroupController.group(id: g.id))
        #expect(updated.windowIDs == [w2, w3])
        #expect(updated.activeWindowID != nil && updated.activeWindowID != w1)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.windowIDs == [w2, w3])
    }

    // MARK: - T5-MULTIDISP-28 (T5-BUG-46)

    @Test("T5-MULTIDISP-28: Switching from .tabbedLayout to .native restores shared inactive tab alpha while preserving .alphaOffscreenHide stashed windows")
    func t5SwitchTabbedToNativeRestoresSharedInactiveTabAndRespectsAlphaStash() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-28", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92041)
        let w2 = WindowID(92042)
        let w3 = WindowID(92043)
        let pid1: pid_t = 2041
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md28.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 160, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 980, y: 120, width: 800, height: 600))
        ], for: pid1)
        harness.skyLightBridge.configure {
            $0.windowAlphas[w1] = 1.0
            $0.windowAlphas[w2] = 1.0
            $0.windowAlphas[w3] = 1.0
        }

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Native Stage", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.shareWindow(w2, toStageID: s2.id, atZIndex: nil)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        if let activeID = harness.container.bentoPaneStatesByStageDisplay[sd1]?[paneA]?.activeWindowID,
           activeID != w1,
           var paneStates = harness.container.bentoPaneStatesByStageDisplay[sd1] {
            paneStates[paneA]?.activeTabIndex = 0
            harness.container.bentoPaneStatesByStageDisplay[sd1] = paneStates
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)

        // Switch from .tabbedLayout s1 to .native s2 sharing inactive tab w2.
        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)
        let restoreDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < restoreDeadline {
            if !harness.container.tabStackHiddenWindowIDs.contains(w2),
               harness.skyLightBridge.snapshot().windowAlphas[w2] == 1.0 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 1.0)

        // Verify restoreAllTabStackHiddenWindows skips windows stashed with .alphaOffscreenHide.
        try harness.container.stashJournal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: w1,
                    pid: pid1,
                    bundleIdentifier: "com.t5.md28.app1",
                    stageID: s1,
                    stashMethod: .alphaOffscreenHide
                )
            ],
            stashSpaceID: nil,
            method: .alphaOffscreenHide
        )
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: w1)
        harness.container.tabStackHiddenWindowIDs.insert(w1)
        harness.container.restoreAllTabStackHiddenWindows()
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w1))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 0.0)
    }

    // MARK: - T5-MULTIDISP-29 (T5-BUG-47)

    @Test("T5-MULTIDISP-29: cyclePaneTab in NativeTabGroup refreshes NativeTabGroupStripOverlay and raises split partner before active tab")
    func t5CyclePaneTabInNativeTabGroupRefreshesStripAndRaisesSplitPartner() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-29", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(92051)
        let w2 = WindowID(92052)
        let w3 = WindowID(92053)
        let pid1: pid_t = 2051
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md29.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 900, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 160, width: 900, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 240, y: 200, width: 900, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g.id, w2, w3)
        try harness.container.nativeTabGroupController.switchTab(to: w1, inGroup: g.id)
        harness.container.refreshNativeTabGroupStrips()
        try harness.axClient.focusWindow(pid: pid1, windowID: w1)
        await harness.container.windowTracker.refreshAll()

        let raiseCountBefore = harness.axClient.raisedWindows.count
        await harness.container.dispatchShortcutAction(.nextTabInPane)

        #expect(harness.container.nativeTabGroupController.group(id: g.id)?.activeWindowID == w2)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.activeWindowID == w2)
        #expect(try harness.axClient.readFocusedWindowID(pid: pid1) == w2)
        let newRaises = Array(harness.axClient.raisedWindows.dropFirst(raiseCountBefore))
        #expect(newRaises == [w3, w2])
    }

    // MARK: - T5-MULTIDISP-30 (T5-BUG-49)

    @Test("T5-MULTIDISP-30: Switching .tabbedLayout -> .tabbedLayout under .alphaOffscreenHide keeps stashed inactive-stage tab at alpha 0.0")
    func t5SwitchTabbedToTabbedUnderAlphaOffscreenHideKeepsStashedTabHidden() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-30", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93001)
        let w2 = WindowID(93002)
        let w3 = WindowID(93003)
        let w4 = WindowID(93004)
        let pid1: pid_t = 3001
        let pid2: pid_t = 3002
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md30.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md30.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 60, y: 80, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 100, y: 120, width: 800, height: 600))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "W3", frame: CGRect(x: 140, y: 100, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "W4", frame: CGRect(x: 180, y: 140, width: 800, height: 600))
        ], for: pid2)
        harness.skyLightBridge.configure {
            $0.capabilities = .alphaOnly
            $0.windowAlphas[w1] = 1.0
            $0.windowAlphas[w2] = 1.0
            $0.windowAlphas[w3] = 1.0
            $0.windowAlphas[w4] = 1.0
        }

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Tabbed Stage 2", mode: .tabbedLayout, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s2.id, persist: true)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        if harness.container.bentoPaneStatesByStageDisplay[sd1]?[paneA]?.activeWindowID != w1,
           var states = harness.container.bentoPaneStatesByStageDisplay[sd1] {
            states[paneA]?.activeTabIndex = 0
            harness.container.bentoPaneStatesByStageDisplay[sd1] = states
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)

        // Switch from .tabbedLayout s1 -> .tabbedLayout s2 under .alphaOffscreenHide.
        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)
        let switchDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < switchDeadline {
            let pending = (try? harness.container.stashJournal.pendingRescueEntries()) ?? []
            if pending.contains(where: { $0.windowID == w1 && $0.stashMethod == .alphaOffscreenHide }),
               pending.contains(where: { $0.windowID == w2 && $0.stashMethod == .alphaOffscreenHide }),
               !harness.container.tabStackHiddenWindowIDs.contains(w2) {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        let pendingAfterSwitch = try harness.container.stashJournal.pendingRescueEntries()
        #expect(pendingAfterSwitch.contains(where: { $0.windowID == w2 && $0.stashMethod == .alphaOffscreenHide }))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 0.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))

        // Verify applyWindowBehaviorTransition also respects .alphaOffscreenHide stash on inactive w2.
        harness.container.tabStackHiddenWindowIDs.insert(w2)
        let beforeDecision = harness.container.windowBehaviorDecision(for: w2)
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: w2)
        await harness.container.applyWindowBehaviorTransition(for: w2, beforeDecision: beforeDecision)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
    }

    // MARK: - T5-MULTIDISP-31 (T5-BUG-50)

    @Test("T5-MULTIDISP-31: handlePresetTearOffTab persists .keepFloating across retile/RaiseFloats, handlePresetMergeDrop clears it, and undoLayout restores both")
    func t5TearOffAndMergePersistAndRestoreFloatingOverride() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-31", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93011)
        let w2 = WindowID(93012)
        let w3 = WindowID(93013)
        let pid1: pid_t = 3011
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md31.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 120, y: 120, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        let paneB = try #require(dualSplit.rootNode.allPaneIDs.last)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)

        let sdKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == nil)

        // 1. Tear off w2 -> marks .keepFloating, survives retileActiveStage, responds to .raiseFloats.
        await harness.container.handlePresetTearOffTab(paneID: paneA, windowID: w2)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let allPaneWindowsAfterTearOffRetile = Set(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        )
        #expect(!allPaneWindowsAfterTearOffRetile.contains(w2))
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)

        let raisesBefore = harness.axClient.raisedWindows.count
        await harness.container.dispatchShortcutAction(.raiseFloats)
        let newlyRaised = Array(harness.axClient.raisedWindows.dropFirst(raisesBefore))
        #expect(newlyRaised.contains(w2))

        // 2. Undo tearOffTab -> restores w2 into paneA AND clears .keepFloating.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == nil)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs.contains(w2) == true)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs.contains(w2) == true)

        // 3. Tear off w2 again, then re-merge via handlePresetMergeDrop -> clears .keepFloating, retile keeps w2 in paneA.
        await harness.container.handlePresetTearOffTab(paneID: paneA, windowID: w2)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == nil)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs.contains(w2) == true)

        // 4. Undo mergeTab -> restores floating override and removes w2 from paneA.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs.contains(w2) == false)
    }

    // MARK: - T5-MULTIDISP-32 (T5-BUG-51)

    @Test("T5-MULTIDISP-32: StageManager.deleteStage with 4-window cross-stage disjoint pairs splits groups, preserves split pair ratio, and keeps active strip visible")
    func t5DeleteStageWithFourWindowDisjointPairsSplitsGroupsAndPreservesStrip() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-32", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93021)
        let w2 = WindowID(93022)
        let w3 = WindowID(93023)
        let w4 = WindowID(93024)
        let pid1: pid_t = 3021
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md32.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 900, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 120, y: 140, width: 900, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 160, y: 160, width: 900, height: 600)),
            AXWindowSnapshot(windowID: w4, pid: pid1, title: "W4", frame: CGRect(x: 200, y: 180, width: 900, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        let s3 = try await harness.container.stageManager.createStage(name: "Stage 3", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s1)
        try await harness.container.stageManager.shareWindow(w1, toStageID: s3.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w2, toStageID: s3.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w3, toStageID: s2.id, atZIndex: nil)
        try await harness.container.stageManager.shareWindow(w4, toStageID: s2.id, atZIndex: nil)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w4, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g.id, w1, w2)
        let splitPair = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: g.id))
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(g.id, splitPair.id, -0.15)
        try harness.container.nativeTabGroupController.switchTab(to: w1, inGroup: g.id)
        harness.container.refreshNativeTabGroupStrips()

        try await harness.container.stageManager.deleteStage(id: s1, moveWindowsTo: s2.id)

        let reconcileDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < reconcileDeadline {
            let gW1 = harness.container.nativeTabGroupController.group(containing: w1)
            let gW3 = harness.container.nativeTabGroupController.group(containing: w3)
            if let gW1, let gW3,
               gW1.id != gW3.id,
               Set(gW1.windowIDs) == Set([w1, w2]),
               Set(gW3.windowIDs) == Set([w3, w4]),
               harness.container.nativeTabGroupStripOverlayController.activeModels[gW3.id]?.windowIDs == [w3, w4] {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        let groupForW1 = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        let groupForW3 = try #require(harness.container.nativeTabGroupController.group(containing: w3))
        #expect(groupForW1.id != groupForW3.id)
        #expect(Set(groupForW1.windowIDs) == Set([w1, w2]))
        #expect(Set(groupForW3.windowIDs) == Set([w3, w4]))
        #expect(groupForW1.splitPairs.count == 1)
        #expect(abs((groupForW1.splitPairs.first?.ratio ?? 0) - 0.35) < 0.001)
        #expect(groupForW3.activeWindowID != nil && Set([w3, w4]).contains(groupForW3.activeWindowID!))
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[groupForW3.id]?.windowIDs == [w3, w4])
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[groupForW1.id] == nil)
    }

    // MARK: - T5-MULTIDISP-33 (T5-BUG-52)

    @Test("T5-MULTIDISP-33: NativeTabGroupStripOverlay onSelectTab on split-pair tab raises split partner first and focuses selected tab")
    func t5NativeTabGroupOnSelectTabRaisesSplitPartnerAndFocusesSelectedTab() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-33", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93031)
        let w2 = WindowID(93032)
        let w3 = WindowID(93033)
        let pid1: pid_t = 3031
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md33.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 80, y: 120, width: 900, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 160, y: 160, width: 900, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 240, y: 200, width: 900, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let g = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        harness.container.nativeTabGroupStripOverlayController.onSplitTabs?(g.id, w2, w3)
        try harness.container.nativeTabGroupController.switchTab(to: w1, inGroup: g.id)
        harness.container.refreshNativeTabGroupStrips()
        try harness.axClient.focusWindow(pid: pid1, windowID: w1)
        await harness.container.windowTracker.refreshAll()

        let raiseCountBefore = harness.axClient.raisedWindows.count
        harness.container.nativeTabGroupStripOverlayController.onSelectTab?(g.id, w2)

        let selectDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < selectDeadline {
            if harness.axClient.raisedWindows.count >= raiseCountBefore + 2,
               (try? harness.axClient.readFocusedWindowID(pid: pid1)) == w2 {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        let newRaises = Array(harness.axClient.raisedWindows.dropFirst(raiseCountBefore))
        #expect(newRaises == [w3, w2])
        #expect(try harness.axClient.readFocusedWindowID(pid: pid1) == w2)
        #expect(harness.container.nativeTabGroupController.group(id: g.id)?.activeWindowID == w2)
        #expect(harness.container.nativeTabGroupStripOverlayController.activeModels[g.id]?.activeWindowID == w2)
    }

    // MARK: - T5-MULTIDISP-34 (T5-BUG-53)

    @Test("T5-MULTIDISP-34: handlePresetSplitDrop clears .keepFloating, keeps dropped window in new split pane across retile, and undoLayout restores .keepFloating and removes split pane")
    func t5SplitDropClearsKeepFloatingAndUndoRestoresBoth() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-34", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93041)
        let w2 = WindowID(93042)
        let w3 = WindowID(93043)
        let pid1: pid_t = 3041
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md34.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 120, y: 120, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "W3", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        let paneA = UUID()
        let paneB = UUID()
        let unlockedTwoPane = BentoPreset(
            id: UUID(),
            name: "Unlocked Two-Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Pane A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Pane B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(unlockedTwoPane, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(unlockedTwoPane.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)

        let sdKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])

        // 1. Tear off w2 -> marks .keepFloating.
        await harness.container.handlePresetTearOffTab(paneID: paneA, windowID: w2)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)

        // 2. Split-drop floating w2 onto paneA -> clears .keepFloating, creates split pane, and survives retileActiveStage.
        await harness.container.handlePresetSplitDrop(
            windowID: w2,
            fromPane: nil,
            ontoPane: paneA,
            axis: .horizontal,
            slot: .second,
            ratio: 0.5,
            closeEmptySource: false
        )
        let presetAfterSplit = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(presetAfterSplit.rootNode.paneCount == 3)
        let newPaneID = try #require(presetAfterSplit.rootNode.allPaneIDs.first { $0 != paneA && $0 != paneB })
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == nil)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[newPaneID]?.windowIDs == [w2])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1])

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let allPaneWindowsAfterRetile = Set(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        )
        #expect(allPaneWindowsAfterRetile.contains(w2))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[newPaneID]?.windowIDs == [w2])
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == nil)

        // 3. Undo splitDrop -> removes split pane and restores .keepFloating override on w2.
        await harness.container.dispatchShortcutAction(.undoLayout)
        let presetAfterUndo = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(presetAfterUndo.rootNode.paneCount == 2)
        #expect(Set(presetAfterUndo.rootNode.allPaneIDs) == Set([paneA, paneB]))
        let allPaneWindowsAfterUndo = Set(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        )
        #expect(!allPaneWindowsAfterUndo.contains(w2))
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w2) == .keepFloating)
    }

    // MARK: - T5-MULTIDISP-35 (T5-BUG-54)

    @Test("T5-MULTIDISP-35: Single handleTabDualDragEnded joining another pane and auto-closing empty source pane undoes in one Cmd+Z")
    func t5TabDualDragJoinAndAutoCloseUndoesInSingleUndo() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-35", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93051)
        let w2 = WindowID(93052)
        let pid1: pid_t = 3051
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md35.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let paneA = UUID()
        let paneB = UUID()
        let unlockedTwoPane = BentoPreset(
            id: UUID(),
            name: "Unlocked Two-Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Pane A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Pane B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(unlockedTwoPane, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(unlockedTwoPane.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneB)

        let sdKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.windowIDs == [w2])

        let dstStrip = try #require(harness.container.presetPaneTabOverlayController.activeModels[paneB]?.cgTabBarFrame)
        let appKitPt = CGPoint(x: dstStrip.midX, y: d1.appKitFrame.height - dstStrip.midY)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: paneA,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )

        let presetAfterDrop = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(presetAfterDrop.rootNode.paneCount == 1)
        #expect(presetAfterDrop.rootNode.allPaneIDs == [paneB])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA] == nil)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.windowIDs == [w2, w1])

        // A single Cmd+Z (.undoLayout) must restore both the closed paneA and w1/w2 membership.
        await harness.container.dispatchShortcutAction(.undoLayout)
        let presetAfterUndo = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(presetAfterUndo.rootNode.paneCount == 2)
        #expect(Set(presetAfterUndo.rootNode.allPaneIDs) == Set([paneA, paneB]))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.windowIDs == [w2])
    }

    // MARK: - T5-MULTIDISP-36 (T5-BUG-55)

    @Test("T5-MULTIDISP-36: reconcileAfterWindowBehaviorRuleChange respects .alphaOffscreenHide stash on inactive Stage windows")
    func t5ReconcileAfterRuleChangeRespectsAlphaOffscreenStash() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-36", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93061)
        let w2 = WindowID(93062)
        let w3 = WindowID(93063)
        let w4 = WindowID(93064)
        let pid1: pid_t = 3061
        let pid2: pid_t = 3062
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md36.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md36.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "W1", frame: CGRect(x: 60, y: 80, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "W2", frame: CGRect(x: 100, y: 120, width: 800, height: 600))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "W3", frame: CGRect(x: 140, y: 100, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "W4", frame: CGRect(x: 180, y: 140, width: 800, height: 600))
        ], for: pid2)
        harness.skyLightBridge.configure {
            $0.capabilities = .alphaOnly
            $0.windowAlphas[w1] = 1.0
            $0.windowAlphas[w2] = 1.0
            $0.windowAlphas[w3] = 1.0
            $0.windowAlphas[w4] = 1.0
        }

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Tabbed Stage 2", mode: .tabbedLayout, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)

        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: s2.id, persist: true)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        if harness.container.bentoPaneStatesByStageDisplay[sd1]?[paneA]?.activeWindowID != w1,
           var states = harness.container.bentoPaneStatesByStageDisplay[sd1] {
            states[paneA]?.activeTabIndex = 0
            harness.container.bentoPaneStatesByStageDisplay[sd1] = states
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)

        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)
        let switchDeadline = ContinuousClock.now + .milliseconds(1000)
        while ContinuousClock.now < switchDeadline {
            let pending = (try? harness.container.stashJournal.pendingRescueEntries()) ?? []
            if pending.contains(where: { $0.windowID == w1 && $0.stashMethod == .alphaOffscreenHide }),
               pending.contains(where: { $0.windowID == w2 && $0.stashMethod == .alphaOffscreenHide }),
               !harness.container.tabStackHiddenWindowIDs.contains(w2) {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)

        // Defensive invariant check: even if w2 remained in tabStackHiddenWindowIDs,
        // reconcileAfterWindowBehaviorRuleChange must NOT reset alpha to 1.0 while .alphaOffscreenHide stashed.
        harness.container.tabStackHiddenWindowIDs.insert(w2)
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: w2)
        await harness.container.reconcileAfterWindowBehaviorRuleChange()
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
    }

    // MARK: - T5-MULTIDISP-37 (T5-BUG-56)

    @Test("T5-MULTIDISP-37: Intra-strip tab reorder after TabStack dual drag dismisses TabStackDropOverlay cleanly")
    func t5IntraStripReorderAfterDualDragDismissesDropOverlay() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-37", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93071)
        let w2 = WindowID(93072)
        let w3 = WindowID(93073)
        let pid1: pid_t = 3071
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md37.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Tab1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "Tab2", frame: CGRect(x: 120, y: 120, width: 800, height: 600)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "Tab3", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s1)

        let paneA = UUID()
        let paneB = UUID()
        let twoPane = BentoPreset(
            id: UUID(),
            name: "Two Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Pane A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Pane B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(twoPane, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(twoPane.id, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)

        let sdKey = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])

        let overlay = harness.container.presetPaneTabOverlayController
        let paneAStrip = try #require(overlay.activeModels[paneA]?.cgTabBarFrame)
        let paneBFrame = try #require(overlay.paneFramesCGByID[paneB])
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: [d1])

        // 1. Drag w1 over paneB's split drop zone so TabStackDropOverlay becomes visible.
        let overPaneBAppKit = CGPoint(x: paneBFrame.minX + 12, y: primaryHeight - paneBFrame.midY)
        overlay.handleTabDragChanged(
            sourcePaneID: paneA,
            windowID: w1,
            globalAppKitPoint: overPaneBAppKit,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)
        #expect(!overlay.dropHighlights.isEmpty)

        // 2. Return to paneA's source tab strip and reorder w1 -> index 1.
        let insideStripAppKit = CGPoint(x: paneAStrip.midX, y: primaryHeight - paneAStrip.midY)
        overlay.handleTabDragEnded(
            sourcePaneID: paneA,
            windowID: w1,
            sourceIndex: 0,
            translation: CGSize(width: 90, height: 0),
            globalAppKitPoint: insideStripAppKit,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)
        #expect(overlay.dropHighlights.isEmpty)

        let didReorder = await waitUntil(timeoutSeconds: 1.5) {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w2, w1]
        }
        #expect(didReorder)
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)

        // 3. Direct handlePresetReorderTab also dismisses any active TabStackDropOverlay.
        overlay.handleTabDragChanged(
            sourcePaneID: paneA,
            windowID: w2,
            globalAppKitPoint: overPaneBAppKit,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)
        await harness.container.handlePresetReorderTab(paneID: paneA, windowID: w2, toIndex: 1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)
    }

    // MARK: - T5-MULTIDISP-38 (T5-BUG-57A)

    @Test("T5-MULTIDISP-38: Cross-stage TabStack joinAsTab does not auto-remove source Stage pane without undo")
    func t5CrossStageJoinAsTabDoesNotAutoCloseSourcePane() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-38", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93081)
        let w2 = WindowID(93082)
        let w3 = WindowID(93083)
        let w4 = WindowID(93084)
        let pid1: pid_t = 3081
        let pid2: pid_t = 3082
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md38.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md38.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "S1W1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "S1W2", frame: CGRect(x: 980, y: 60, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "S2W3", frame: CGRect(x: 2000, y: 60, width: 700, height: 500), isMain: true),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "S2W4", frame: CGRect(x: 2980, y: 60, width: 700, height: 500))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let p1A = UUID()
        let p1B = UUID()
        let preset1 = BentoPreset(
            id: UUID(),
            name: "S1 Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: p1A, title: "S1 A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: p1B, title: "S1 B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(preset1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(preset1.id, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "S2",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        let p2A = UUID()
        let p2B = UUID()
        let preset2 = BentoPreset(
            id: UUID(),
            name: "S2 Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: p2A, title: "S2 A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: p2B, title: "S2 B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(preset2, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(preset2.id, to: s2.id, persist: true)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)

        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let sd2 = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: d2.stableKey)
        harness.container.bentoPaneStatesByStageDisplay[sd1] = [
            p1A: BentoPaneRuntimeState(id: p1A, title: "S1 A", windowIDs: [w1], activeTabIndex: 0),
            p1B: BentoPaneRuntimeState(id: p1B, title: "S1 B", windowIDs: [w2], activeTabIndex: 0)
        ]
        harness.container.bentoPaneStatesByStageDisplay[sd2] = [
            p2A: BentoPaneRuntimeState(id: p2A, title: "S2 A", windowIDs: [w3], activeTabIndex: 0),
            p2B: BentoPaneRuntimeState(id: p2B, title: "S2 B", windowIDs: [w4], activeTabIndex: 0)
        ]
        harness.container.refreshActiveOverlaysFromStoredState()

        let srcOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w1))
        let dstOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w4))
        let dstStrip = try #require(harness.container.presetPaneTabOverlayController.activeModels[dstOverlay]?.cgTabBarFrame)
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let appKitPt = CGPoint(x: dstStrip.midX, y: primaryHeight - dstStrip.midY)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: srcOverlay,
            windowID: w1,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel?.resolution.sourcePaneWillClose == false)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: srcOverlay,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )

        #expect(harness.container.tabbedPresetStore.preset(id: preset1.id)?.rootNode.paneCount == 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[p2B]?.windowIDs == [w4, w1])
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w1) == false)

        // S1 still preserves both panes after focus/undo.
        try harness.axClient.focusWindow(pid: pid1, windowID: w2)
        await harness.container.windowTracker.refreshNow()
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.preset(id: preset1.id)?.rootNode.paneCount == 2)
    }

    // MARK: - T5-MULTIDISP-39 (T5-BUG-57B)

    @Test("T5-MULTIDISP-39: Structural preset edits fork built-in/shared dualSplitPresetID per Stage without corrupting other Stages and undo restores assignment")
    func t5SharedBuiltInPresetForksPerStageAndUndoRestores() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-39", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93091)
        let w2 = WindowID(93092)
        let w3 = WindowID(93093)
        let w4 = WindowID(93094)
        let pid1: pid_t = 3091
        let pid2: pid_t = 3092
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md39.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md39.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "S1W1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "S1W2", frame: CGRect(x: 980, y: 60, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "S2W3", frame: CGRect(x: 2000, y: 60, width: 700, height: 500), isMain: true),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "S2W4", frame: CGRect(x: 2980, y: 60, width: 700, height: 500))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let dualID = TabbedLayoutPresetStore.dualSplitPresetID
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: dualID))
        let leftPane = dualPreset.rootNode.allPaneIDs[0]
        let rightPane = dualPreset.rootNode.allPaneIDs[1]

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(dualID, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "S2",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(dualID, to: s2.id, persist: true)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)

        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let sd2 = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: d2.stableKey)
        harness.container.bentoPaneStatesByStageDisplay[sd1] = [
            leftPane: BentoPaneRuntimeState(id: leftPane, title: "Primary", windowIDs: [w1], activeTabIndex: 0),
            rightPane: BentoPaneRuntimeState(id: rightPane, title: "Secondary", windowIDs: [w2], activeTabIndex: 0)
        ]
        harness.container.bentoPaneStatesByStageDisplay[sd2] = [
            leftPane: BentoPaneRuntimeState(id: leftPane, title: "Primary", windowIDs: [w3], activeTabIndex: 0),
            rightPane: BentoPaneRuntimeState(id: rightPane, title: "Secondary", windowIDs: [w4], activeTabIndex: 0)
        ]
        harness.container.refreshActiveOverlaysFromStoredState()

        // 1. Cross-stage joinAsTab from S1.leftPane onto S2.rightPane must leave S2's leftPane intact.
        let s1LeftOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w1))
        let s2RightOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w4))
        let s2RightStrip = try #require(harness.container.presetPaneTabOverlayController.activeModels[s2RightOverlay]?.cgTabBarFrame)
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let s2AppKitPt = CGPoint(x: s2RightStrip.midX, y: primaryHeight - s2RightStrip.midY)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: s1LeftOverlay,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: s2AppKitPt,
            optionPressed: false
        )

        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s2.id)?.rootNode.paneCount == 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[leftPane]?.windowIDs == [w3])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[rightPane]?.windowIDs == [w4, w1])

        // 2. Removing S1's now-empty leftPane must fork a custom preset for S1 instead of mutating shared dualSplitPresetID.
        let s1LeftOverlayAfter = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == d1.stableKey && $0.value.realPaneID == leftPane })?.key
        )
        await harness.container.handlePresetRemovePane(paneID: s1LeftOverlayAfter)

        let s1Forked = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(s1Forked.id != dualID)
        #expect(s1Forked.isBuiltIn == false)
        #expect(s1Forked.rootNode.paneCount == 1)

        // Built-in dualSplitPresetID & S2 remain completely intact.
        #expect(harness.container.tabbedPresetStore.preset(id: dualID)?.rootNode.paneCount == 2)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == dualID)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[leftPane]?.windowIDs == [w3])

        // 3. Undo on S1 restores dualSplitPresetID assignment and 2-pane topology.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == dualID)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s1)?.rootNode.paneCount == 2)

        // 4. Splitting a pane on S1 also forks dualSplitPresetID without corrupting S2, and undo restores dualSplitPresetID.
        let s1RightOverlay = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == d1.stableKey && $0.value.realPaneID == rightPane })?.key
        )
        await harness.container.handlePresetSplitPane(paneID: s1RightOverlay, axis: .vertical)
        let s1SplitFork = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(s1SplitFork.id != dualID)
        #expect(s1SplitFork.isBuiltIn == false)
        #expect(s1SplitFork.rootNode.paneCount == 3)
        #expect(harness.container.tabbedPresetStore.preset(id: dualID)?.rootNode.paneCount == 2)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == dualID)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[leftPane]?.windowIDs == [w3])

        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == dualID)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s1)?.rootNode.paneCount == 2)
    }

    // MARK: - T5-MULTIDISP-40 (T5-BUG-57C)

    @Test("T5-MULTIDISP-40: Same-stage multi-display TabStack joinAsTab on D1 does not remove paneA while D2 still holds windows")
    func t5SameStageMultiDisplayJoinAsTabPreservesNonEmptyPaneOnOtherDisplay() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-40", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93101)
        let w2 = WindowID(93102)
        let w3 = WindowID(93103)
        let w4 = WindowID(93104)
        let pid1: pid_t = 3101
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md40.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "D1A", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "D1B", frame: CGRect(x: 980, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: pid1, title: "D2A", frame: CGRect(x: 2000, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w4, pid: pid1, title: "D2B", frame: CGRect(x: 2980, y: 60, width: 700, height: 500))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        harness.container.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let paneA = UUID()
        let paneB = UUID()
        let customTwo = BentoPreset(
            id: UUID(),
            name: "Shared MultiDisplay Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Pane A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Pane B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.upsertPreset(customTwo, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(customTwo.id, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        for wid in [w1, w2, w3, w4] {
            try await harness.container.stageManager.assignWindow(wid, toStageID: s1)
        }
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let sd2 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d2.stableKey)
        harness.container.bentoPaneStatesByStageDisplay[sd1] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Pane A", windowIDs: [w1], activeTabIndex: 0),
            paneB: BentoPaneRuntimeState(id: paneB, title: "Pane B", windowIDs: [w2], activeTabIndex: 0)
        ]
        harness.container.bentoPaneStatesByStageDisplay[sd2] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Pane A", windowIDs: [w3], activeTabIndex: 0),
            paneB: BentoPaneRuntimeState(id: paneB, title: "Pane B", windowIDs: [w4], activeTabIndex: 0)
        ]
        harness.container.refreshActiveOverlaysFromStoredState()

        let d1SrcOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w1))
        let d1DstOverlay = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w2))
        let d1DstStrip = try #require(harness.container.presetPaneTabOverlayController.activeModels[d1DstOverlay]?.cgTabBarFrame)
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let appKitPt = CGPoint(x: d1DstStrip.midX, y: primaryHeight - d1DstStrip.midY)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: d1SrcOverlay,
            windowID: w1,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel?.resolution.sourcePaneWillClose == false)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: d1SrcOverlay,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )

        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s1)?.rootNode.paneCount == 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd1]?[paneA]?.windowIDs.isEmpty == true)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd1]?[paneB]?.windowIDs == [w2, w1])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[paneA]?.windowIDs == [w3])
        #expect(harness.container.bentoPaneStatesByStageDisplay[sd2]?[paneB]?.windowIDs == [w4])
    }

    // MARK: - T5-MULTIDISP-41A (T5-BUG-58A)

    @Test("T5-MULTIDISP-41A: Live split resize with ghostFramePreviewEnabled=false preserves pre-drag undo in BentoBox and TabbedLayout")
    func t5LiveSplitResizePreservesUndoInBentoBoxAndTabbedLayout() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]

        // 1. BentoBox live resize undo
        let bspHarness = E2EM8AppHarness(prefix: "t5-multidisp-41a-bsp", axGranted: true, displays: displays)
        defer { bspHarness.teardown() }

        let w1 = WindowID(93111)
        let w2 = WindowID(93112)
        let pid1: pid_t = 3111
        bspHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md41a.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        bspHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "BSP1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "BSP2", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await bspHarness.start()
        bspHarness.container.preferencesStore.springAnimationEnabled = false
        bspHarness.container.preferencesStore.ghostFramePreviewEnabled = false
        await bspHarness.container.windowTracker.refreshAll()

        let d1 = try #require(bspHarness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(bspHarness.container.stageManager.activeStageID)
        try await bspHarness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await bspHarness.container.stageManager.assignWindow(w2, toStageID: s1)
        await bspHarness.container.dispatchShortcutAction(.setModeBentoBox)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let bspRootBefore = try #require(bspHarness.container.tileTreesByStageDisplay[sd1]?.root)
        guard case .split(let bspSplit) = bspRootBefore else {
            Issue.record("Expected root split in BentoBox tree")
            return
        }
        let bspSplitID = bspSplit.id
        #expect(abs(bspSplit.ratio - 0.5) < 0.01)

        await bspHarness.container.commitSplitResizeLive(splitID: bspSplitID, ratio: 0.62)
        await bspHarness.container.commitSplitResizeLive(splitID: bspSplitID, ratio: 0.72)
        await bspHarness.container.commitSplitResize(splitID: bspSplitID, ratio: 0.72)

        guard case .split(let bspSplitAfterCommit) = bspHarness.container.tileTreesByStageDisplay[sd1]?.root else {
            Issue.record("Expected root split after commitSplitResize")
            return
        }
        #expect(abs(bspSplitAfterCommit.ratio - 0.72) < 0.01)

        await bspHarness.container.dispatchShortcutAction(.undoLayout)
        #expect(bspHarness.container.stageManager.stage(for: s1)?.mode == .bentoBox)
        guard case .split(let bspSplitAfterUndo) = bspHarness.container.tileTreesByStageDisplay[sd1]?.root else {
            Issue.record("Expected root split after undo in BentoBox")
            return
        }
        #expect(abs(bspSplitAfterUndo.ratio - 0.5) < 0.01)

        // 2. TabbedLayout live resize undo (including drag-and-return-to-origin edge case)
        let tabHarness = E2EM8AppHarness(prefix: "t5-multidisp-41a-tab", axGranted: true, displays: displays)
        defer { tabHarness.teardown() }

        let tw1 = WindowID(93121)
        let tw2 = WindowID(93122)
        let tpid: pid_t = 3112
        tabHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: tpid, bundleIdentifier: "com.t5.md41a.app2", localizedName: "App2", isRegularActivationPolicy: true, isActive: true)
        ])
        tabHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: tw1, pid: tpid, title: "Tab1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: tw2, pid: tpid, title: "Tab2", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: tpid)

        await tabHarness.start()
        tabHarness.container.preferencesStore.springAnimationEnabled = false
        tabHarness.container.preferencesStore.ghostFramePreviewEnabled = false
        await tabHarness.container.windowTracker.refreshAll()

        let ts1 = try #require(tabHarness.container.stageManager.activeStageID)
        let pA = UUID()
        let pB = UUID()
        let tabSplitID = UUID()
        let customTwo = BentoPreset(
            id: UUID(),
            name: "Live Resize Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: tabSplitID,
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try tabHarness.container.tabbedPresetStore.upsertPreset(customTwo, persist: true)
        try tabHarness.container.tabbedPresetStore.assignPreset(customTwo.id, to: ts1, persist: true)
        try await tabHarness.container.stageManager.assignWindow(tw1, toStageID: ts1)
        try await tabHarness.container.stageManager.assignWindow(tw2, toStageID: ts1)
        await tabHarness.container.dispatchShortcutAction(.setModeTabbedLayout)

        await tabHarness.container.commitSplitResizeLive(splitID: tabSplitID, ratio: 0.62)
        await tabHarness.container.commitSplitResizeLive(splitID: tabSplitID, ratio: 0.72)
        await tabHarness.container.commitSplitResize(splitID: tabSplitID, ratio: 0.72)

        guard case .split(_, _, let afterCommitTabRatio, _, _) = tabHarness.container.tabbedPresetStore.assignedPreset(for: ts1)?.rootNode else {
            Issue.record("Expected split in TabbedLayout preset after commit")
            return
        }
        #expect(abs(afterCommitTabRatio - 0.72) < 0.01)

        await tabHarness.container.dispatchShortcutAction(.undoLayout)
        guard case .split(_, _, let afterUndoTabRatio, _, _) = tabHarness.container.tabbedPresetStore.assignedPreset(for: ts1)?.rootNode else {
            Issue.record("Expected split in TabbedLayout preset after undo")
            return
        }
        #expect(abs(afterUndoTabRatio - 0.5) < 0.01)

        // Dragging live to 0.65 and returning to 0.5 settles cleanly at 0.5.
        await tabHarness.container.commitSplitResizeLive(splitID: tabSplitID, ratio: 0.65)
        await tabHarness.container.commitSplitResize(splitID: tabSplitID, ratio: 0.5)
        guard case .split(_, _, let afterReturnRatio, _, _) = tabHarness.container.tabbedPresetStore.assignedPreset(for: ts1)?.rootNode else {
            Issue.record("Expected split in TabbedLayout preset after return to 0.5")
            return
        }
        #expect(abs(afterReturnRatio - 0.5) < 0.01)
    }

    // MARK: - T5-MULTIDISP-41B (T5-BUG-58B)

    @Test("T5-MULTIDISP-41B: commitSplitResizeLive, commitSplitResize, and handlePresetSelectCanvasBounds isolate shared/built-in dualSplitPresetID per Stage")
    func t5NonStructuralPresetEditsIsolateBuiltInAndSharedPresetsPerStage() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-41b", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93131)
        let w2 = WindowID(93132)
        let w3 = WindowID(93133)
        let w4 = WindowID(93134)
        let pid1: pid_t = 3131
        let pid2: pid_t = 3132
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md41b.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md41b.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "S1A", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "S1B", frame: CGRect(x: 980, y: 60, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "S2A", frame: CGRect(x: 2000, y: 60, width: 700, height: 500), isMain: true),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "S2B", frame: CGRect(x: 2980, y: 60, width: 700, height: 500))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.ghostFramePreviewEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let dualID = TabbedLayoutPresetStore.dualSplitPresetID
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: dualID))
        guard case .split(let dualSplitID, _, _, _, _) = dualPreset.rootNode else {
            Issue.record("Expected dualSplitPresetID root split")
            return
        }
        let leftPane = dualPreset.rootNode.allPaneIDs[0]

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(dualID, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "S2",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(dualID, to: s2.id, persist: true)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)

        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let w3Initial = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame)

        // 1. Live + final split resize on S1 forks dualSplitPresetID without corrupting S2 or dualSplitPresetID.
        let s1OverlaySplitID = try #require(
            harness.container.overlayToRealSplitID.first(where: { $0.value.displayKey == d1.stableKey && $0.value.realSplitID == dualSplitID })?.key
        )
        await harness.container.commitSplitResizeLive(splitID: s1OverlaySplitID, ratio: 0.65)
        await harness.container.commitSplitResize(splitID: s1OverlaySplitID, ratio: 0.72)

        let s1AfterResize = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(s1AfterResize.id != dualID)
        #expect(s1AfterResize.isBuiltIn == false)
        guard case .split(_, _, let s1Ratio, _, _) = s1AfterResize.rootNode else {
            Issue.record("Expected split in S1 forked preset")
            return
        }
        #expect(abs(s1Ratio - 0.72) < 0.01)

        let builtInAfterResize = try #require(harness.container.tabbedPresetStore.preset(id: dualID))
        guard case .split(_, _, let dualRatio, _, _) = builtInAfterResize.rootNode else {
            Issue.record("Expected split in built-in dualSplitPresetID")
            return
        }
        #expect(abs(dualRatio - 0.5) < 0.01)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == dualID)
        let w3AfterS1Resize = try #require(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w3)?.frame)
        #expect(w3AfterS1Resize == w3Initial)

        // Undo S1 restores dualSplitPresetID.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == dualID)

        // 2. handlePresetSelectCanvasBounds on S1 forks dualSplitPresetID without corrupting S2 or dualSplitPresetID.
        let s1OverlayPaneID = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == d1.stableKey && $0.value.realPaneID == leftPane })?.key
        )
        let customBounds = PersistedRect(x: 0.12, y: 0.07, width: 0.76, height: 0.86)
        await harness.container.handlePresetSelectCanvasBounds(paneID: s1OverlayPaneID, canvasBounds: customBounds)

        let s1AfterBounds = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(s1AfterBounds.id != dualID)
        #expect(s1AfterBounds.isBuiltIn == false)
        #expect(s1AfterBounds.canvasBounds == customBounds)
        #expect(harness.container.tabbedPresetStore.preset(id: dualID)?.canvasBounds == BentoPreset.fullScreenCanvasBounds)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s2.id)?.canvasBounds == BentoPreset.fullScreenCanvasBounds)

        // Undo S1 restores dualSplitPresetID and full-screen bounds.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == dualID)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s1)?.canvasBounds == BentoPreset.fullScreenCanvasBounds)
    }

    // MARK: - T5-MULTIDISP-42 (T5-BUG-59)

    @Test("T5-MULTIDISP-42: TabStack SnapZone and container drag capture and restore canvasBoundsOverrideByStageDisplay on undoLayout")
    func t5TabStackSnapZoneAndContainerDragRestoreCanvasBoundsOverrideOnUndo() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-42", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93141)
        let w2 = WindowID(93142)
        let pid1: pid_t = 3141
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md42.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Snap1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "Snap2", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let s1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let dualID = TabbedLayoutPresetStore.dualSplitPresetID
        try harness.container.tabbedPresetStore.assignPreset(dualID, to: s1, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let sd1 = AppContainer.StageDisplayKey(stageID: s1, displayKey: d1.stableKey)
        let w2FullInitial = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w2)?.frame)
        #expect(w2FullInitial.maxX > 1500)

        // 1. Snap TabStack to leftHalf -> undoLayout restores full-screen bounds.
        let snapped = await harness.container.handleVirtualAppSnapZone(.leftHalf, targetWindowID: w1, monitor: d1)
        #expect(snapped == true)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sd1] != nil)
        let w2AfterSnap = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w2)?.frame)
        #expect(w2AfterSnap.maxX <= 965)

        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sd1] == nil)
        let w2AfterSnapUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w2)?.frame)
        #expect(w2AfterSnapUndo.maxX > 1500)

        // 2. Multi-pane container drag must NOT drag along sibling panes (canvasBounds stays pinned).
        _ = await harness.container.handleVirtualAppSnapZone(.leftHalf, targetWindowID: w1, monitor: d1)
        let dualSnappedBounds = try #require(harness.container.canvasBoundsOverrideByStageDisplay[sd1])
        let dualPaneOverlayID = try #require(harness.container.presetPaneTabOverlayController.activeModels.keys.first)
        await harness.container.handlePresetContainerDragEnded(paneID: dualPaneOverlayID, translation: CGSize(width: 480, height: 0))
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sd1] == dualSnappedBounds)

        // 3. Single-pane container drag moves canvasBoundsOverride right -> undoLayout restores leftHalf override.
        let singlePreset = try #require(harness.container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.allPaneIDs.count == 1 }))
        try harness.container.tabbedPresetStore.assignPreset(singlePreset.id, to: s1, persist: true)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        _ = await harness.container.handleVirtualAppSnapZone(.leftHalf, targetWindowID: w1, monitor: d1)
        let snappedBounds = try #require(harness.container.canvasBoundsOverrideByStageDisplay[sd1])
        let paneAOverlayID = try #require(harness.container.presetPaneTabOverlayController.activeModels.keys.first)

        await harness.container.handlePresetContainerDragEnded(paneID: paneAOverlayID, translation: CGSize(width: 480, height: 0))
        let draggedBounds = try #require(harness.container.canvasBoundsOverrideByStageDisplay[sd1])
        #expect(draggedBounds.x > snappedBounds.x + 0.1)
        let w1AfterDrag = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame)
        #expect(w1AfterDrag.maxX > 1100)

        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sd1] == snappedBounds)
        let w1AfterDragUndo = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame)
        #expect(w1AfterDragUndo.maxX <= 965)
    }

    // MARK: - T5-MULTIDISP-43 (T5-BUG-60)

    @Test("T5-MULTIDISP-43: 3-step shared custom preset undo on Stage 1 does not overwrite Stage 2's modified preset")
    func t5ThreeStepSharedCustomPresetUndoDoesNotOverwriteOtherStage() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-43", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(93151)
        let w2 = WindowID(93152)
        let w3 = WindowID(93153)
        let w4 = WindowID(93154)
        let pid1: pid_t = 3151
        let pid2: pid_t = 3152
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md43.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.t5.md43.app2", localizedName: "App2", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "S1A", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "S1B", frame: CGRect(x: 980, y: 60, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "S2A", frame: CGRect(x: 2000, y: 60, width: 700, height: 500), isMain: true),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "S2B", frame: CGRect(x: 2980, y: 60, width: 700, height: 500))
        ], for: pid2)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let pA = UUID()
        let pB = UUID()
        let sharedCustom = BentoPreset(
            id: UUID(),
            name: "Shared Custom",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(sharedCustom, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(sharedCustom.id, to: s1, persist: true)
        try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)

        let s2 = try await harness.container.stageManager.createStage(
            name: "S2",
            mode: .tabbedLayout,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try harness.container.tabbedPresetStore.assignPreset(sharedCustom.id, to: s2.id, persist: true)
        try await harness.container.stageManager.assignWindow(w3, toStageID: s2.id)
        try await harness.container.stageManager.assignWindow(w4, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)

        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Step 1: S1 splits paneA -> forks sharedCustom into S1's own 3-pane preset.
        let s1PaneAOverlay = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == d1.stableKey && $0.value.realPaneID == pA })?.key
        )
        await harness.container.handlePresetSplitPane(paneID: s1PaneAOverlay, axis: .vertical)
        let s1ForkedID = try #require(harness.container.tabbedPresetStore.assignedPresetID(for: s1))
        #expect(s1ForkedID != sharedCustom.id)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s1)?.rootNode.paneCount == 3)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == sharedCustom.id)
        #expect(harness.container.tabbedPresetStore.preset(id: sharedCustom.id)?.rootNode.paneCount == 2)

        // Step 2: S2 (now sole user of sharedCustom.id) splits paneB -> modifies sharedCustom.id in place to 3 panes.
        let s2PaneBOverlay = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == d2.stableKey && $0.value.realPaneID == pB })?.key
        )
        await harness.container.handlePresetSplitPane(paneID: s2PaneBOverlay, axis: .vertical)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s2.id) == sharedCustom.id)
        #expect(harness.container.tabbedPresetStore.preset(id: sharedCustom.id)?.rootNode.paneCount == 3)

        // Step 3: Undo S1's split -> S1 reverts to 2 panes (forked copy), without overwriting S2's 3-pane sharedCustom.
        try harness.axClient.focusWindow(pid: pid1, windowID: w1)
        await harness.container.windowTracker.refreshNow()
        // Pop S2's undo snapshot first? Wait: undoLayout pops top of stack (S2), then S1!
        // Use a dedicated Stage-2 modification via tabbedPresetStore (or Settings preset editor) after S1's split
        // so S1's undo snapshot is on top of layoutUndoStack.
        await harness.container.dispatchShortcutAction(.undoLayout) // reverts S2 to 2 panes first
        #expect(harness.container.tabbedPresetStore.preset(id: sharedCustom.id)?.rootNode.paneCount == 2)

        var modifiedShared = try #require(harness.container.tabbedPresetStore.preset(id: sharedCustom.id))
        var s2PaneStates = harness.container.bentoSolver.initialPaneStates(for: modifiedShared)
        _ = try harness.container.bentoSolver.splitPane(
            targetPaneID: pB,
            axis: .vertical,
            ratio: 0.5,
            newPaneTitle: "S2 Extra",
            in: &modifiedShared,
            paneStates: &s2PaneStates
        )
        try harness.container.tabbedPresetStore.upsertPreset(modifiedShared, persist: true)
        #expect(harness.container.tabbedPresetStore.preset(id: sharedCustom.id)?.rootNode.paneCount == 3)

        // Now S1's split snapshot is on top of layoutUndoStack!
        await harness.container.dispatchShortcutAction(.undoLayout)

        let s1AfterUndo = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
        #expect(s1AfterUndo.rootNode.paneCount == 2)
        #expect(s1AfterUndo.id != sharedCustom.id)
        #expect(harness.container.tabbedPresetStore.preset(id: sharedCustom.id)?.rootNode.paneCount == 3)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: s2.id)?.rootNode.paneCount == 3)
    }

    // MARK: - T5-MULTIDISP-44 (T5-BUG-61)

    @Test("T5-MULTIDISP-44: WorkspaceContinuityCoordinator.restoreFromCheckpoint preserves multi-Stage shared window membership and distinct per-Stage frames")
    func t5RestoreFromCheckpointPreservesSharedWindowMembershipAndPerStageFrames() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t5-multidisp-44", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let wShared = WindowID(93161)
        let pid1: pid_t = 3161
        let f1 = CGRect(x: 80, y: 90, width: 760, height: 540)
        let f2 = CGRect(x: 2040, y: 120, width: 880, height: 620)
        let scrambledFrame = CGRect(x: 200, y: 200, width: 500, height: 400)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md44.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wShared, pid: pid1, title: "SharedDoc", frame: f2, isMain: true, isFocused: true)
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let d1 = try #require(monitors.first { $0.displayID == 101 })
        let d2 = try #require(monitors.first { $0.displayID == 202 })

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "S2 Shared Active",
            mode: .native,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )
        try await harness.container.stageManager.assignWindow(wShared, toStageID: s1)
        try await harness.container.stageManager.shareWindow(wShared, toStageID: s2.id)
        harness.container.stageManager.updateWindowFrameRecord(
            wShared,
            inStageID: s1,
            frame: PersistedRect(f1),
            displayKey: d1.stableKey
        )
        harness.container.stageManager.updateWindowFrameRecord(
            wShared,
            inStageID: s2.id,
            frame: PersistedRect(f2),
            displayKey: d2.stableKey
        )
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .global, reason: .userAction)
        harness.container.stageManager.updateWindowFrameRecord(
            wShared,
            inStageID: s1,
            frame: PersistedRect(f1),
            displayKey: d1.stableKey
        )
        harness.container.stageManager.updateWindowFrameRecord(
            wShared,
            inStageID: s2.id,
            frame: PersistedRect(f2),
            displayKey: d2.stableKey
        )

        let stage1Snap = try #require(harness.container.stageManager.stage(for: s1)).toSnapshotRecord()
        let stage2Snap = try #require(harness.container.stageManager.stage(for: s2.id)).toSnapshotRecord()
        let checkpoint = WorkspaceCheckpointRecord(
            capturedAt: Date(),
            reason: .preSleep,
            connectedDisplays: ContinuityTopologyResolver.makeTopologyRecords(from: monitors),
            activeStageID: s2.id,
            stages: [stage1Snap, stage2Snap],
            holdingStages: []
        )

        // Scramble live window frame (while on active s2) and verify checkpoint restore.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wShared, pid: pid1, title: "SharedDoc", frame: scrambledFrame, isMain: true, isFocused: true)
        ], for: pid1)
        await harness.container.windowTracker.refreshNow()

        let summary = try await harness.container.continuityCoordinator.restoreFromCheckpoint(checkpoint, reason: .preSleep)
        #expect(summary.status == .restored)
        #expect(summary.restoredWindowCount == 1)

        // Live window receives active Stage s2's f2 (NOT inactive s1's f1).
        let liveFrameAfter = try #require(try harness.axClient.readWindowSnapshot(pid: pid1, windowID: wShared)?.frame)
        #expect(liveFrameAfter == f2)

        // Both Stage memberships and distinct per-Stage records are preserved in StageManager AND StageStore.
        let s1After = try #require(harness.container.stageManager.stage(for: s1))
        let s2After = try #require(harness.container.stageManager.stage(for: s2.id))
        #expect(s1After.windows.contains(wShared))
        #expect(s2After.windows.contains(wShared))
        #expect(s1After.windowRecords[wShared]?.lastKnownFrame == PersistedRect(f1))
        #expect(s1After.windowRecords[wShared]?.displayKey == d1.stableKey)
        #expect(s2After.windowRecords[wShared]?.lastKnownFrame == PersistedRect(f2))
        #expect(s2After.windowRecords[wShared]?.displayKey == d2.stableKey)

        let storeSnapshot = harness.container.stageStore.currentSnapshot()
        let s1StoreRec = storeSnapshot.stages.first(where: { $0.id == s1 })?.windows.first(where: { $0.windowID == wShared })
        let s2StoreRec = storeSnapshot.stages.first(where: { $0.id == s2.id })?.windows.first(where: { $0.windowID == wShared })
        #expect(s1StoreRec?.lastKnownFrame == PersistedRect(f1))
        #expect(s1StoreRec?.displayKey == d1.stableKey)
        #expect(s2StoreRec?.lastKnownFrame == PersistedRect(f2))
        #expect(s2StoreRec?.displayKey == d2.stableKey)

        // Also verify switchToStage inside restoreFromCheckpoint (when currently on s1) does not clobber s1's restored (f1, d1).
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .global, reason: .userAction)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wShared, pid: pid1, title: "SharedDoc", frame: scrambledFrame, isMain: true, isFocused: true)
        ], for: pid1)
        await harness.container.windowTracker.refreshNow()

        let switchSummary = try await harness.container.continuityCoordinator.restoreFromCheckpoint(checkpoint, reason: .preSleep)
        #expect(switchSummary.status == .restored)
        #expect(switchSummary.switchedToStageID == s2.id)
        #expect(harness.container.stageManager.activeStageID == s2.id)
        #expect(harness.container.stageManager.stage(for: s1)?.windowRecords[wShared]?.lastKnownFrame == PersistedRect(f1))
        #expect(harness.container.stageManager.stage(for: s2.id)?.windowRecords[wShared]?.lastKnownFrame == PersistedRect(f2))
    }

    // MARK: - T5-MULTIDISP-45 (R17 Reviewer Findings 1, 2, 3)

    @Test("T5-MULTIDISP-45: Switcher TCC injection, headless single-key suppression, and onDragBegan stale resize-undo reset")
    func t5SwitcherTCCInjectionAndStaleSplitResizeUndoReset() async throws {
        // 1. Switcher respects injected PermissionsManager checker dynamically (no raw CGPreflightScreenCaptureAccess leak)
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = E2EM8AppHarness(
            prefix: "t5-multidisp-45",
            axGranted: true,
            screenRecordingGranted: false,
            enableLiveInputHooks: true,
            displays: displays
        )
        defer { harness.teardown() }

        let w1 = WindowID(93501)
        let w2 = WindowID(93502)
        let pid1: pid_t = 3501
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.t5.md45.app1", localizedName: "App1", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Doc1", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "Doc2", frame: CGRect(x: 980, y: 60, width: 800, height: 600))
        ], for: pid1)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.ghostFramePreviewEnabled = false
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        #expect(switcher.viewModel.hasScreenRecordingPermission == false)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.viewModel.hasScreenRecordingPermission == false)
        switcher.dismiss()

        harness.tccChecker.setScreenRecordingGranted(true)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.viewModel.hasScreenRecordingPermission == true)
        switcher.dismiss()

        // 2. Headless single-key suppression does not leak host AX focus when orderPanelsOnScreen == false
        let stage1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: stage1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: stage1)
        let setup = try #require(await harness.container.captureSavedWorkspace(name: "MD45"))
        let wKeyCode: UInt16 = 13 // kVK_ANSI_W
        let singleKeyW = ShortcutKeyCombo(keyCode: wKeyCode, modifiers: [])
        harness.settingsViewModel.updateWorkspaceHotkey(singleKeyW, id: setup.id)
        let disposition = harness.eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: wKeyCode, modifiers: [])
        )
        #expect(disposition == .consume)

        // 3. Mid-drag Desktop Exposure interruption leaves stale pending baseline only until next onDragBegan clears it
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sd1 = AppContainer.StageDisplayKey(stageID: stage1, displayKey: d1.stableKey)
        guard case .split(let initialSplit) = harness.container.tileTreesByStageDisplay[sd1]?.root else {
            Issue.record("Expected BentoBox split root")
            return
        }
        let splitID = initialSplit.id
        #expect(abs(initialSplit.ratio - 0.5) < 0.01)

        // Drag 1 starts at 0.5, live-resizes to 0.65, then Desktop Exposure interrupts before commit
        harness.container.bspResizeOverlayController.onDragBegan?(splitID, .horizontal, 0.5)
        await harness.container.commitSplitResizeLive(splitID: splitID, ratio: 0.65)
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)
        await harness.container.commitSplitResize(splitID: splitID, ratio: 0.65)
        // Interrupted commit left pendingSplitResizeUndoBySDKey populated
        #expect(harness.container.pendingSplitResizeUndoBySDKey[sd1] != nil)

        // Wait for settle window (~0.45s) to clear exposure
        try await Task.sleep(for: .milliseconds(520))
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)

        // Drag 2 begins from 0.65 -> onDragBegan MUST clear stale 0.5 baseline and capture 0.65
        harness.container.bspResizeOverlayController.onDragBegan?(splitID, .horizontal, 0.65)
        await harness.container.commitSplitResizeLive(splitID: splitID, ratio: 0.78)
        await harness.container.commitSplitResize(splitID: splitID, ratio: 0.78)

        await harness.container.dispatchShortcutAction(.undoLayout)
        guard case .split(let splitAfterUndo) = harness.container.tileTreesByStageDisplay[sd1]?.root else {
            Issue.record("Expected split after undo")
            return
        }
        #expect(abs(splitAfterUndo.ratio - 0.65) < 0.01)
    }
}
