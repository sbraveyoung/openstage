@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon
import Darwin
import Foundation
import os
import Testing

private final class Batch1RecordingHTTPTransport: HTTPTransporting, @unchecked Sendable {
    var statusCode: Int = 200
    var body: Data = Data("{}".utf8)
    private(set) var capturedRequests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.openai.com/v1/responses")!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }
}

@Suite("Batch 1 P0 Hardening & Release Blocker Regressions", .serialized)
@MainActor
struct Batch1P0HardeningTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStage-\(prefix)-\(String(UUID().uuidString.prefix(8)))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("P0-1: Secondary transport stopListening preserves primary socket and secondary AppDelegate termination skips shutdown")
    func secondaryInstanceDoesNotUnlinkPrimarySocketOrFlushStash() async throws {
        let dir = try makeTempDir("b1-p01")
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketURL = dir.appendingPathComponent("s.sock", isDirectory: false)
        try Data("primary-sock".utf8).write(to: socketURL)

        let unownedSecondaryTransport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        unownedSecondaryTransport.stopListening()
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let paths = AppSupportPaths(rootURL: dir)
        try paths.ensureDirectoriesExist()
        let suiteName = "com.openstage.batch1.p01.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let journal = WindowStashJournal(paths: paths, asyncWriteQueueEnabled: false)
        let stashedRecord = StashedWindowRecord(
            windowID: WindowID(901),
            pid: 999999,
            stageID: StageID(),
            stashMethod: .miniaturizeHide,
            originalSpaceID: 1,
            displayUUID: "disp-main-101",
            originalFrame: PersistedRect(x: 100, y: 120, width: 600, height: 400),
            originalAlpha: 1.0
        )
        try journal.recordStashedWindows([stashedRecord], stashSpaceID: nil, method: .miniaturizeHide)
        #expect(try journal.readJournal()?.entries.count == 1)

        let lock = FakeSingleInstanceLock(initiallyLocked: true)
        let transport = InMemorySingleInstanceTransport(simulateTransportUnavailable: false, remotePID: 88888)
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport, currentPID: { 99999 })
        let permissions = PermissionsManager(
            checker: FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true),
            observeSystemNotifications: false
        )
        let secondaryContainer = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: permissions,
            launchAtLoginManager: LaunchAtLoginManager(service: FakeLaunchAtLoginService()),
            singleInstanceCoordinator: coordinator,
            userDefaults: defaults,
            runtimeConfiguration: .headless,
            axClient: FakeAXClient(),
            skyLightBridge: FakeSkyLightBridge()
        )
        var didTerminateApp = false
        let delegate = AppDelegate(container: secondaryContainer) {
            didTerminateApp = true
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(didTerminateApp == true)
        #expect(delegate.isExitingAsSecondaryInstance == true)

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(secondaryContainer.isShutDown == false)
        #expect(try journal.readJournal()?.entries.count == 1)

        #expect(AppDelegate.isWatchdogProcess(pid: -1) == true)
    }

    @Test("P0-3: WatchdogEntryHandler restores originalFrame for .miniaturizeHide stashed windows")
    func watchdogRescuesMiniaturizeHideOriginalFrame() throws {
        let dir = try makeTempDir("b1-p03")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        try paths.ensureDirectoriesExist()
        let journal = WindowStashJournal(paths: paths, asyncWriteQueueEnabled: false)
        let originalFrame = PersistedRect(x: 240, y: 140, width: 820, height: 640)
        try journal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: WindowID(685),
                    pid: 0,
                    stageID: StageID(),
                    stashMethod: .miniaturizeHide,
                    originalSpaceID: 1,
                    displayUUID: "disp-main-101",
                    originalFrame: originalFrame,
                    originalAlpha: 1.0
                )
            ],
            stashSpaceID: nil,
            method: .miniaturizeHide
        )

        let fakeParker = FakeWindowFrameParker()
        fakeParker.configure { state in
            state.frames[WindowID(685)] = PersistedRect(x: 1500, y: 980, width: 820, height: 640)
            state.parkedWindows.insert(WindowID(685))
        }

        let report = try WatchdogEntryHandler.performRescue(
            config: WatchdogCLIArguments(
                parentPID: 999999,
                journalURL: paths.windowStashJournalURL,
                lockURL: paths.windowStashLockURL
            ),
            skyLight: FakeSkyLightBridge(),
            fileLock: POSIXFileLock(lockURL: paths.windowStashLockURL),
            frameParker: fakeParker,
            symbolicHotKeyDriver: nil,
            restoreSystemSwitcherHotKeys: false,
            waitForLock: false
        )

        #expect(report.rescuedWindowIDs == [WindowID(685)])
        #expect(fakeParker.snapshot().restoredFrames[WindowID(685)] == originalFrame)
        #expect(!fakeParker.snapshot().parkedWindows.contains(WindowID(685)))
        #expect(try journal.readJournal()?.entries.isEmpty != false)
    }

    @Test("P0-4a: URLRouteDispatcher gates .runUserAction and .importBackup via confirmSensitiveURLRoute")
    func urlRouteDispatcherGatesSensitiveRoutes() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let action = UserActionRecord(name: "ToggleTile", kind: .shortcut, target: "toggleAutoTile")
        try harness.container.userActionLibrary.upsertAction(action, persist: true)

        let backupURL = harness.rootURL.appendingPathComponent("gate-backup.json", isDirectory: false)
        _ = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        harness.container.preferencesStore.defaultWindowMode = .native

        var confirmationChecks: [OpenStageRoute] = []
        harness.container.confirmSensitiveURLRoute = { route in
            confirmationChecks.append(route)
            return false
        }

        let encodedPath = backupURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let actionAccepted = harness.container.handleIncomingURL(URL(string: "openstage://action/run?name=ToggleTile")!)
        let importAccepted = harness.container.handleIncomingURL(URL(string: "openstage://backup/import?path=\(encodedPath)")!)
        #expect(actionAccepted == true)
        #expect(importAccepted == true)
        #expect(confirmationChecks.count == 2)

        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.container.lastDispatchedShortcutAction == nil)
        #expect(harness.container.preferencesStore.defaultWindowMode == .native)

        // When user confirms, both execute.
        harness.container.confirmSensitiveURLRoute = { _ in true }
        harness.container.preferencesStore.defaultWindowMode = .tabbedLayout
        _ = harness.container.handleIncomingURL(URL(string: "openstage://backup/import?path=\(encodedPath)")!)
        _ = harness.container.handleIncomingURL(URL(string: "openstage://action/run?id=\(action.id.uuidString)")!)

        let deadline = Date().addingTimeInterval(1.0)
        while harness.container.lastDispatchedShortcutAction != .toggleAutoTile && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.container.lastDispatchedShortcutAction == .toggleAutoTile)
    }

    @Test("P0-4b/c/d: BYOAI rejects non-loopback HTTP; DurableFile and IPC socket enforce 0600 permissions")
    func securityBYOAIAndPosixPermissions() throws {
        #expect(BYOAIStagingTransport.isValidHTTPURL(URL(string: "http://api.example.com/v1/chat/completions")!) == false)
        #expect(BYOAIStagingTransport.isValidHTTPURL(URL(string: "https://api.example.com/v1/chat/completions")!) == true)
        #expect(BYOAIStagingTransport.isValidHTTPURL(URL(string: "http://127.0.0.1:11434/v1/chat/completions")!) == true)
        #expect(BYOAIStagingTransport.isValidHTTPURL(URL(string: "http://localhost:8080/v1")!) == true)

        let dir = try makeTempDir("b1-p04")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("secret-state.json", isDirectory: false)
        let durable = DurableFile(useFullFsync: false, prettyPrinted: false)
        try durable.writeDataAtomically(Data("{\"ok\":true}".utf8), to: fileURL)

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.uint16Value
        #expect(fileMode == 0o600)

        let sockURL = dir.appendingPathComponent("ipc.sock", isDirectory: false)
        if sockURL.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes {
            let transport = UnixSocketSingleInstanceTransport(socketURL: sockURL)
            try transport.startListening { _ in SingleInstanceReply(pid: 1) }
            defer { transport.stopListening() }
            let sockAttrs = try FileManager.default.attributesOfItem(atPath: sockURL.path)
            let sockMode = (sockAttrs[.posixPermissions] as? NSNumber)?.uint16Value
            #expect(sockMode == 0o600)
        }
    }

    @Test("P0-5: Switcher handles Cmd+`/Cmd+< repeats, fast tap release, and NSTextView Cmd+A/C/V/Backspace")
    func switcherRepeatsFastReleaseAndSearchEditing() async throws {
        let dir = try makeTempDir("b1-p05")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Tab 1", isFocused: true
        )
        let w2 = M2StageTestFixtures.makeTrackedWindow(
            id: 2, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Tab 2"
        )
        let w3 = M2StageTestFixtures.makeTrackedWindow(
            id: 3, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell"
        )
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2, w3], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        // 1. Hold ⌘ + repeated ` (keyCode 50) & European < (keyCode 10) cycles .appWindows selection cleanly.
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            currentModifiers: { [.command] },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        controller.triggerHoldModifiersProvider = { _ in [.command] }
        controller.triggerKeyComboProvider = { action in
            action == .showAppWindowsSwitcher
                ? ShortcutKeyCombo(keyCode: 50, modifiers: [.command])
                : ShortcutKeyCombo(keyCode: 48, modifiers: [.command])
        }

        #expect(controller.handleShortcutAction(.showAppWindowsSwitcher) == true)
        #expect(controller.flattenedItems.count == 2)
        let initialSelected = controller.selectedWindowID

        #expect(controller.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 50, modifiers: [.command])
        ) == .consume)
        #expect(controller.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 10, modifiers: [.command])
        ) == .consume)
        for _ in 0..<8 { await Task.yield() }
        // Two steps around a 2-item list wrap back or step cleanly; confirm step changed after 1 tap:
        #expect(controller.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 50, modifiers: [.command])
        ) == .consume)
        for _ in 0..<8 { await Task.yield() }
        #expect(controller.selectedWindowID != initialSelected)
        controller.dismiss()

        // 2. Fast ⌘Tab tap-and-release detected on show() auto-commits instead of staying stuck.
        controller.liveHardwareModifiersProvider = { [] }
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        for _ in 0..<10 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(controller.isShowing == false)

        // 3. Focused search NSTextView receives Cmd+A/C/V/Backspace natively; Cmd+F does not append 'f' when opened interactively; Cmd+Backspace never closes windows.
        controller.liveHardwareModifiersProvider = { [.command] }
        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        controller.setSearchQuery("Safari")
        #expect(controller.handleKeyEvent(.focusSearch, modifiers: [.command]) == true)
        #expect(controller.searchQuery == "Safari")

        controller.setSearchQuery("")
        #expect(controller.handleKeyEvent(.backspace, modifiers: [.command]) == true)
        for _ in 0..<6 { await Task.yield() }
        let hadCloseOp = harness.windowAccessibility.operations.contains { op in
            if case .close = op { return true }
            return false
        }
        #expect(hadCloseOp == false)

        let switcherPanel = SwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            cornerRadius: 12,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        switcherPanel.allowsKeyFocus = true
        defer { switcherPanel.close() }
        let searchField = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        switcherPanel.setGlassContent(searchField)
        #expect(switcherPanel.makeFirstResponder(searchField) == true)

        var interceptedCount = 0
        let cmdA = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        ))
        let cmdBackspace = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51
        ))
        #expect(LiveSwitcherInputMonitor.processLocalEvent(cmdA, keyWindow: switcherPanel, onFlagsChanged: { _ in }) { _, _ in
            interceptedCount += 1
            return true
        } === cmdA)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(cmdBackspace, keyWindow: switcherPanel, onFlagsChanged: { _ in }) { _, _ in
            interceptedCount += 1
            return true
        } === cmdBackspace)

        let editingKeys: [(UInt16, String, NSEvent.ModifierFlags)] = [
            (8, "c", [.command]),
            (9, "v", [.command]),
            (7, "x", [.command]),
            (6, "z", [.command]),
            (6, "z", [.command, .shift])
        ]
        for (keyCode, ch, mods) in editingKeys {
            let evt = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: keyCode
            ))
            let result = LiveSwitcherInputMonitor.processLocalEvent(evt, keyWindow: switcherPanel, onFlagsChanged: { _ in }) { _, _ in
                interceptedCount += 1
                return true
            }
            #expect(result === evt)
        }
        #expect(interceptedCount == 0)

        // ⌘W must still be intercepted and routed to search (.character("w")) so panel never closes.
        let cmdW = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13
        ))
        var dispatchedEvents: [SwitcherKeyEvent] = []
        let cmdWResult = LiveSwitcherInputMonitor.processLocalEvent(cmdW, keyWindow: switcherPanel, onFlagsChanged: { _ in }) { keyEvent, _ in
            dispatchedEvents.append(keyEvent)
            return true
        }
        #expect(cmdWResult == nil)
        #expect(dispatchedEvents == [.character("w")])
    }

    @Test("P0-6: TabStack empty pane panel allows key focus while populated pane panel stays non-activating")
    func tabStackEmptyPanePanelAllowsKeyFocus() {
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let preset = TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.dualSplitPresetID })!
        let paneIDs = preset.rootNode.allPaneIDs
        var paneStates = solver.initialPaneStates(for: preset)
        paneStates[paneIDs[0]]?.windowIDs = [WindowID(42)]
        paneStates[paneIDs[0]]?.activeTabIndex = 0
        let solved = solver.solve(preset: preset, in: CGRect(x: 0, y: 25, width: 1400, height: 900), gap: 8, paneStates: paneStates)

        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.teardown() }

        controller.show(
            layout: solved,
            windowTitles: [WindowID(42): "Xcode"],
            primaryDisplayHeight: 1080
        )

        let populatedPanel = controller.activePanels[paneIDs[0]]
        let emptyPanel = controller.activePanels[paneIDs[1]]
        #expect(populatedPanel?.canBecomeKey == false)
        #expect(emptyPanel?.canBecomeKey == true)
    }

    @Test("P0-7: AI testConnection honors unsaved apiKeyInput & sends max_output_tokens >= 16; switcherDefaultScope syncs")
    func aiTestUsesUnsavedKeyWithValidTokensAndSwitcherScopeWires() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let http = Batch1RecordingHTTPTransport()
        let byo = BYOAIStagingTransport(
            secretStore: InMemorySecretStore(),
            httpTransport: http,
            allowUnauthenticatedLocalEndpoint: false
        )
        let aiManager = AIStagingManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            promptLibrary: harness.container.aiPromptLibrary,
            transport: byo
        )
        let aiController = AIStagingPanelController(
            manager: aiManager,
            byoTransport: byo,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { aiController.teardown() }

        let aiVM = aiController.viewModel
        aiVM.selectProvider(.openAI)
        aiVM.modelIdentifier = "gpt-4o"
        aiVM.endpointURLString = "https://api.openai.com/v1/responses"
        aiVM.apiKeyInput = "sk-unsaved-draft-key"
        #expect(byo.hasAPIKey(for: .openAI) == false)
        #expect(await aiVM.testConnection() == true)

        let firstReq = try #require(http.capturedRequests.last)
        #expect(firstReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-unsaved-draft-key")
        let firstBody = try #require(firstReq.httpBody)
        let firstJSON = try #require(try JSONSerialization.jsonObject(with: firstBody) as? [String: Any])
        #expect((firstJSON["max_output_tokens"] as? Int) ?? 0 >= 16)

        harness.container.settingsViewModel.selectAIProvider(.openAI)
        harness.container.settingsViewModel.aiModelInput = "gpt-4o"
        harness.container.settingsViewModel.aiEndpointURLInput = "https://api.openai.com/v1/responses"
        harness.container.settingsViewModel.apiKeyInput = "sk-settings-unsaved"

        // Wire dedicated BYO transport to settings VM for capture verification
        let settingsVM = SettingsViewModel(
            preferencesStore: harness.container.preferencesStore,
            backupCoordinator: harness.container.settingsBackupCoordinator,
            permissionsManager: harness.container.permissionsManager,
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
            aiStagingManager: aiManager,
            aiPromptLibrary: harness.container.aiPromptLibrary,
            byoAITransport: byo,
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
            trackpadMonitor: harness.container.settingsViewModel.trackpadMonitor,
            multitouchWatcher: harness.container.multitouchWatcher
        )
        settingsVM.selectAIProvider(.openAI)
        settingsVM.aiModelInput = "gpt-4o"
        settingsVM.aiEndpointURLInput = "https://api.openai.com/v1/responses"
        settingsVM.apiKeyInput = "sk-settings-unsaved"
        #expect(await settingsVM.testAIConnection() == true)
        let secondReq = try #require(http.capturedRequests.last)
        #expect(secondReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-settings-unsaved")
        let secondBody = try #require(secondReq.httpBody)
        let secondJSON = try #require(try JSONSerialization.jsonObject(with: secondBody) as? [String: Any])
        #expect((secondJSON["max_output_tokens"] as? Int) ?? 0 >= 16)

        harness.container.settingsViewModel.setSwitcherDefaultScope(.activeApp)
        #expect(harness.container.switcherController.preferActiveAppDefaultScope == true)
        harness.container.settingsViewModel.setSwitcherDefaultScope(.allWindows)
        #expect(harness.container.switcherController.preferActiveAppDefaultScope == false)
    }

    @Test("P0-8a: Re-running Onboarding preserves custom shortcuts & StageStrip edge when unmodified")
    func reopeningOnboardingPreservesCustomConfiguration() throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        harness.container.preferencesStore.onboardingCompleted = true
        var customEdgeConfig = harness.container.preferencesStore.stagesBarConfiguration
        customEdgeConfig.edge = .bottom
        harness.container.preferencesStore.stagesBarConfiguration = customEdgeConfig

        var preset = harness.container.shortcutPresetStore.loadActivePreset()
        let customCombo = ShortcutKeyCombo(keyCode: 40, modifiers: [.command, .option]) // ⌘⌥K
        let updatedBinding = ShortcutBinding(action: .showSnapWheel, combo: customCombo, isEnabled: true)
        if let idx = preset.bindings.firstIndex(where: { $0.action == .showSnapWheel }) {
            preset.bindings[idx] = updatedBinding
        } else {
            preset.bindings.append(updatedBinding)
        }
        try harness.container.shortcutPresetStore.saveActivePreset(preset)
        harness.container.hotkeyRouter.applyPreset(preset)

        let onboardingVM = harness.container.onboardingViewModel
        onboardingVM.syncFromPreferences()
        onboardingVM.nextStep()
        onboardingVM.finishOnboarding()

        let reloadedPreset = harness.container.shortcutPresetStore.loadActivePreset()
        #expect(reloadedPreset.binding(for: .showSnapWheel)?.combo == customCombo)
        #expect(harness.container.preferencesStore.stagesBarConfiguration.edge == .bottom)
    }

    @Test("P0-8b: AppBundleInstaller avoids self-deletion and installs atomically preserving destination on failure")
    func appBundleInstallerIsAtomicAndSafe() async throws {
        let dir = try makeTempDir("b1-p08")
        defer { try? FileManager.default.removeItem(at: dir) }

        let existingDest = dir.appendingPathComponent("OpenStage.app", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDest, withIntermediateDirectories: true)
        let sentinelURL = existingDest.appendingPathComponent("existing.txt", isDirectory: false)
        try Data("keep".utf8).write(to: sentinelURL)

        // 1. source == destination is a no-op that never deletes existing bundle.
        let sameOutcome = await AppBundleInstaller.installBundle(
            from: existingDest,
            to: existingDest,
            runPostInstallTools: false,
            language: .english
        )
        #expect(sameOutcome.success == true)
        #expect(FileManager.default.fileExists(atPath: sentinelURL.path))

        // 2. Failing source copy preserves existing destination intact.
        let missingSource = dir.appendingPathComponent("Missing.app", isDirectory: true)
        let failOutcome = await AppBundleInstaller.installBundle(
            from: missingSource,
            to: existingDest,
            runPostInstallTools: false,
            language: .english
        )
        #expect(failOutcome.success == false)
        #expect(FileManager.default.fileExists(atPath: sentinelURL.path))

        // 3. Valid new source atomically replaces existing destination.
        let newSource = dir.appendingPathComponent("NewOpenStage.app", isDirectory: true)
        try FileManager.default.createDirectory(at: newSource, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: newSource.appendingPathComponent("new.txt"))
        let okOutcome = await AppBundleInstaller.installBundle(
            from: newSource,
            to: existingDest,
            runPostInstallTools: false,
            language: .english
        )
        #expect(okOutcome.success == true)
        #expect(FileManager.default.fileExists(atPath: existingDest.appendingPathComponent("new.txt").path))
        #expect(!FileManager.default.fileExists(atPath: sentinelURL.path))
    }
}
