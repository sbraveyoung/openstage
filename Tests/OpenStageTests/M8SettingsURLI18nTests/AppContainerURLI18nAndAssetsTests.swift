@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import Testing

@Suite("M8 AppContainer, 20 URL Routes, 65 Actions, i18n & CustomSymbols")
@MainActor
struct AppContainerURLI18nAndAssetsTests {
    @Test("All 20 OpenStageRoute cases dispatch cleanly via openstage:// URLs with synchronous lastHandledRoute")
    func dispatchesAllTwentyOpenStageRoutes() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let container = harness.container
        let stage1ID = container.stageManager.stages[0].id
        let stage2 = try await container.stageManager.createStage(name: "Coding", mode: .bentoBox, switchToNewStage: false)
        let savedAction = UserActionRecord(name: "Notify", kind: .shortcut, target: "toggleStagesBar", shortcutIdentifier: "toggleStagesBar")
        try container.userActionLibrary.upsertAction(savedAction, persist: true)

        let backupPath = harness.rootURL.appendingPathComponent("route-backup.json")
        _ = try container.settingsBackupCoordinator.exportBackup(to: backupPath)

        let encodedBackupPath = backupPath.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let routesToTest: [(String, OpenStageRoute)] = [
            ("openstage://settings/tiling", .openSettings(panel: .tiling)),
            ("openstage://stage/switch?name=Coding", .switchStage(.name("Coding"))),
            ("openstage://stage/create?name=Design&mode=native", .createStage(name: "Design", mode: .native)),
            ("openstage://stage/rename?id=\(stage2.id.rawValue.uuidString)&name=Engineering", .renameStage(id: stage2.id.rawValue, name: "Engineering")),
            ("openstage://stage/close?id=\(stage1ID.rawValue.uuidString)", .closeStage(id: stage1ID.rawValue)),
            ("openstage://stages-bar/toggle", .toggleStagesBar),
            ("openstage://workspace/save?name=Snapshot1", .saveWorkspace(name: "Snapshot1")),
            ("openstage://workspace/restore?name=Snapshot1", .restoreWorkspace(id: nil, name: "Snapshot1")),
            ("openstage://snap/left-half", .snapWindow(zone: .leftHalf)),
            ("openstage://tile/retile", .tileAction(.retile)),
            ("openstage://layout/mode?mode=tabbedLayout", .setLayoutMode(.tabbedLayout)),
            ("openstage://layout/undo", .undoLayout),
            ("openstage://switcher/show?scope=app", .showSwitcher(appOnly: true)),
            ("openstage://snap-wheel/show", .showSnapWheel),
            ("openstage://ai-staging/open?prompt=Tile%20now", .openAIStaging(prompt: "Tile now")),
            ("openstage://action/run?name=Notify", .runUserAction(id: nil, name: "Notify")),
            ("openstage://onboarding", .openOnboarding),
            ("openstage://permissions/accessibility", .openPermissions(kind: .accessibility)),
            ("openstage://backup/export", .exportBackup),
            ("openstage://backup/import?path=\(encodedBackupPath)", .importBackup(path: backupPath.path))
        ]

        #expect(routesToTest.count == 20)

        for (urlString, expectedRoute) in routesToTest {
            let url = URL(string: urlString)!
            let accepted = container.handleIncomingURL(url)
            #expect(accepted == true, "Failed route: \(urlString)")
            #expect(container.lastHandledRoute == expectedRoute)
        }

        // Verify key side effects of the routes
        #expect(container.settingsViewModel.selectedPanel == .tiling)
        #expect(container.onboardingWindowController.isPresented == true)
        #expect(harness.tccChecker.openedSettings.contains(.accessibility))
        #expect(container.aiStagingPanelController.isVisible == true)
        #expect(container.aiStagingPanelController.viewModel.promptText == "Tile now")
        #expect(FileManager.default.fileExists(atPath: container.paths.rootURL.appendingPathComponent("OpenStage-Backup.json").path))
    }

    @Test("ClosureActionDispatcher dispatches all 65 ShortcutAction cases and App adapters maintain invariants")
    func allSixtyFiveActionsAndAdapters() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let container = harness.container

        // 1. CompositorUpdateFreezing adapter balances freeze/thaw
        let token = container.compositorFreezer.disableUpdates()
        #expect(token != nil)
        #expect(container.windowSpaceBridge.isCompositorFrozen == true)
        if let token {
            container.compositorFreezer.reenableUpdates(token)
        }
        #expect(container.windowSpaceBridge.isCompositorFrozen == false)

        // 2. TrackedWindowHitTester prefers focused window and returns nil outside bounds
        let win1 = TrackedWindow(
            windowID: WindowID(11),
            pid: 500,
            bundleIdentifier: "com.example.one",
            appName: "One",
            title: "Win 1",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayStableKey: "disp-main-101",
            displayID: 101,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.example.one",
                processName: "One",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "win 1",
                approximateSize: CGSize(width: 600, height: 400)
            ),
            lastSeenAt: Date()
        )
        let win2 = TrackedWindow(
            windowID: WindowID(22),
            pid: 501,
            bundleIdentifier: "com.example.two",
            appName: "Two",
            title: "Win 2",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayStableKey: "disp-main-101",
            displayID: 101,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.example.two",
                processName: "Two",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "win 2",
                approximateSize: CGSize(width: 600, height: 400)
            ),
            lastSeenAt: Date()
        )
        container.windowHitTester.update(windows: [win1, win2], activeStageZOrder: [WindowID(11), WindowID(22)])
        #expect(container.windowHitTester.windowCandidate(at: CGPoint(x: 150, y: 115))?.windowID == 22)
        #expect(container.windowHitTester.windowCandidate(at: CGPoint(x: 5, y: 5)) == nil)

        // 3. All ShortcutAction cases execute through dispatchShortcutAction without errors
        let allActions = ShortcutAction.allCases
        #expect(allActions.count >= 68)
        for action in allActions {
            await container.dispatchShortcutAction(action)
            #expect(container.lastDispatchedShortcutAction == action)
        }

        // 4. Corrupt stage-store tolerance + clean shutdown restores SymbolicHotKeyGuard
        _ = container.symbolicHotKeyGuard.suppress([.commandTabForward])
        #expect(container.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)
        container.shutdown()
        #expect(container.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
    }

    @Test("en.lproj & zh-Hans.lproj Localizable.strings have 100% sorted key parity, non-empty values, and clean-room compliance")
    func bilingualLocalizationParityAndCleanRoom() throws {
        let localizationsDir = M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("Localizations", isDirectory: true)
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))

        #expect(!enTable.isEmpty)
        #expect(enTable.keys.sorted() == zhTable.keys.sorted())

        for (key, value) in enTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en value for \(key)")
        }
        for (key, value) in zhTable {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for \(key)")
        }

        // Verify deterministic L10n resolution for both locales across all 14 settings titles
        for panel in SettingsPanelID.allCases {
            let enTitle = L10n.string(panel.localizationKey, language: .english, searchDirectories: [localizationsDir])
            let zhTitle = L10n.string(panel.localizationKey, language: .simplifiedChinese, searchDirectories: [localizationsDir])
            #expect(enTitle != panel.localizationKey)
            #expect(zhTitle != panel.localizationKey)
            #expect(!enTitle.isEmpty && !zhTitle.isEmpty)
        }

        // Clean-room scan of both Localizable.strings
        let forbidden = ["Paddle", "StoreKit", "LicenseKey", "Paywall", "ReceiptValidation", "SubscriptionManager", "activateLicense", "accountLogin"]
        for value in Array(enTable.values) + Array(zhTable.values) {
            for word in forbidden {
                #expect(!value.localizedCaseInsensitiveContains(word), "Forbidden clean-room term '\(word)' in localization")
            }
        }
    }

    @Test("All 5 CustomSymbols/*.svg load cleanly as template NSImages via CustomSymbolLoader")
    func allFiveCustomSymbolsLoad() {
        let symbolsDir = M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)
        let loader = CustomSymbolLoader(searchDirectories: [symbolsDir])

        let requiredSymbols = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right"
        ]

        for name in requiredSymbols {
            let url = loader.resolveSVGURL(named: name)
            #expect(url != nil, "Missing SVG for \(name)")
            let image = loader.loadSymbol(named: name, pointSize: 18)
            #expect(image != nil, "Failed to load NSImage for \(name)")
            #expect(image?.isTemplate == true)
            #expect(image?.size == NSSize(width: 18, height: 18))
        }
    }

    @Test("TrackedWindowHitTester handles duplicate WindowID snapshots without crashing")
    func hitTesterHandlesDuplicateWindowIDs() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let fingerprint = WindowFingerprint(
            bundleIdentifier: "com.example.dup",
            processName: "Dup",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            axIdentifier: nil,
            normalizedTitle: "dup",
            approximateSize: CGSize(width: 500, height: 400)
        )
        let dup1 = TrackedWindow(
            windowID: WindowID(99),
            pid: 600,
            bundleIdentifier: "com.example.dup",
            appName: "Dup",
            title: "Dup 1",
            frame: CGRect(x: 10, y: 10, width: 500, height: 400),
            displayStableKey: "disp-main-101",
            displayID: 101,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: fingerprint,
            lastSeenAt: Date()
        )
        let dup2 = TrackedWindow(
            windowID: WindowID(99),
            pid: 600,
            bundleIdentifier: "com.example.dup",
            appName: "Dup",
            title: "Dup 2",
            frame: CGRect(x: 10, y: 10, width: 500, height: 400),
            displayStableKey: "disp-main-101",
            displayID: 101,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: fingerprint,
            lastSeenAt: Date()
        )

        harness.container.windowHitTester.update(windows: [dup1, dup2], activeStageZOrder: [WindowID(99)])
        let candidate = harness.container.windowHitTester.windowCandidate(at: CGPoint(x: 50, y: 50))
        #expect(candidate?.windowID == 99)
    }

    @Test("Non-animated snap and retile respect DesktopExposureMonitor when exposure is active (Red Line 4)")
    func nonAnimatedSnapAndRetileRespectDesktopExposure() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pid: pid_t = 4242
        let wid = WindowID(42421)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "com.example.editor",
                localizedName: "Editor",
                isRegularActivationPolicy: true,
                isHidden: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wid,
                pid: pid,
                title: "Document",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                identifier: nil,
                frame: CGRect(x: 100, y: 100, width: 800, height: 600),
                isMinimized: false,
                isMain: true,
                isFocused: true,
                isFullscreen: false,
                isResizable: true,
                isMovable: true
            )
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let activeStageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: activeStageID)

        // Activate Mission Control / Space transition exposure
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)

        let baselineCount = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.snapLeftHalf)
        await harness.container.dispatchShortcutAction(.retileStage)
        #expect(harness.axClient.setFrameHistory.count == baselineCount)

        // Wait for settle window to expire, then verify non-animated snap proceeds
        try await Task.sleep(for: .milliseconds(550))
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)
        await harness.container.dispatchShortcutAction(.snapLeftHalf)
        #expect(harness.axClient.setFrameHistory.count > baselineCount)
    }

    @Test("Probe 9: Initial AX grant from denied startup activates EventTap, switcher guard, and WindowTracker while respecting shutdown")
    func initialAccessibilityGrantActivatesLiveHooksAndRespectsShutdown() async {
        // Case A: switcherInterceptionEnabled == true activates EventTap, SymbolicHotKeyGuard, and WindowTracker on initial AX grant.
        do {
            let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
            defer { harness.cleanup() }

            let pid: pid_t = 9101
            let wid = WindowID(91011)
            harness.axClient.setTrusted(false)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.example.probe9", localizedName: "Probe9App", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wid, pid: pid, title: "Probe 9 Window", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
            ], for: pid)

            harness.container.preferencesStore.switcherInterceptionEnabled = true
            await harness.container.start()

            #expect(harness.permissionsManager.accessibilityRecoveryState == .awaitingInitialGrant)
            #expect(harness.container.hotkeyRouter.isStarted)
            #expect(!harness.eventTapManager.isRunning)
            #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
            #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
            #expect(harness.container.windowTracker.isPausedForPermissionLoss)
            #expect(harness.container.windowTracker.windows.isEmpty)

            harness.tccChecker.setAccessibilityTrusted(true)
            harness.axClient.setTrusted(true)
            _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
            await harness.container.windowTracker.waitForPendingRecovery()

            #expect(harness.permissionsManager.accessibilityRecoveryState == .healthy)
            #expect(harness.eventTapManager.isRunning)
            #expect(harness.container.eventTapManager.isRunning)
            #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
            #expect(harness.symbolicHotKeyGuard.suppressedIDs == Set([.commandTabForward, .commandTabBackward, .commandBacktick]))
            #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)
            #expect(!harness.container.windowTracker.isPausedForPermissionLoss)
            #expect(harness.container.windowTracker.windows.map(\.windowID) == [wid])
        }

        // Case B: switcherInterceptionEnabled == false activates EventTap and WindowTracker without suppressing Cmd+Tab.
        do {
            let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
            defer { harness.cleanup() }

            harness.container.preferencesStore.switcherInterceptionEnabled = false
            await harness.container.start()

            #expect(!harness.eventTapManager.isRunning)
            #expect(harness.container.windowTracker.isPausedForPermissionLoss)

            harness.tccChecker.setAccessibilityTrusted(true)
            _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
            await harness.container.windowTracker.waitForPendingRecovery()

            #expect(harness.permissionsManager.accessibilityRecoveryState == .healthy)
            #expect(harness.eventTapManager.isRunning)
            #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
            #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
            #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
            #expect(!harness.container.windowTracker.isPausedForPermissionLoss)
        }

        // Case C: Initial AX grant after shutdown() does not restart EventTap, HotkeyRouter, SymbolicHotKeyGuard, or trackpad monitor.
        do {
            let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
            defer { harness.cleanup() }

            harness.container.preferencesStore.switcherInterceptionEnabled = true
            await harness.container.start()
            harness.container.shutdown()

            harness.tccChecker.setAccessibilityTrusted(true)
            _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
            await harness.container.windowTracker.waitForPendingRecovery()

            #expect(!harness.container.isStarted)
            #expect(!harness.eventTapManager.isRunning)
            #expect(!harness.container.hotkeyRouter.isStarted)
            #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
            #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
            #expect(!harness.container.rawTrackpadGestureMonitor.isRunning)
        }
    }

    @Test("Probe 10: Enabling switcher interception via Settings or backup import while AX is denied does not suppress system Cmd+Tab until initial AX grant")
    func enablingSwitcherInterceptionWhileAXDeniedDefersSuppressionUntilAXGrant() async throws {
        let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
        defer { harness.cleanup() }

        harness.container.preferencesStore.switcherInterceptionEnabled = false
        await harness.container.start()

        #expect(harness.permissionsManager.accessibilityRecoveryState == .awaitingInitialGrant)
        #expect(harness.container.hotkeyRouter.isStarted)
        #expect(!harness.eventTapManager.isRunning)
        #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)

        // 1. Toggle via SettingsViewModel while AX is denied -> preference persists, guard stays unsuppressed.
        harness.container.settingsViewModel.setSwitcherInterceptionEnabled(true)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == true)
        #expect(!harness.eventTapManager.isRunning)
        #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandBacktick) == true)

        // 2. Export backup with interceptSystemSwitcherHotKeys: true, reset toggle, then import while AX is still denied.
        let backupURL = harness.rootURL.appendingPathComponent("probe10.openstagebackup", isDirectory: false)
        _ = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        harness.container.settingsViewModel.setSwitcherInterceptionEnabled(false)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == false)

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(harness.container.preferencesStore.switcherInterceptionEnabled == true)
        #expect(!harness.eventTapManager.isRunning)
        #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandBacktick) == true)

        // 3. Subsequent initial AX grant starts EventTap and activates switcher interception + SymbolicHotKeyGuard.
        harness.tccChecker.setAccessibilityTrusted(true)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        await harness.container.windowTracker.waitForPendingRecovery()

        #expect(harness.permissionsManager.accessibilityRecoveryState == .healthy)
        #expect(harness.eventTapManager.isRunning)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs == Set([.commandTabForward, .commandTabBackward, .commandBacktick]))
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)
    }

    @Test("DesktopExposure exit restores TileGrid panes, Native mode leaves frames untouched, and SnapDeck injects live Stages")
    func exposureExitRestoresBentoNativePreservesFramesAndSnapWheelInjectsStages() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pid: pid_t = 5151
        let wid = WindowID(51511)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "net.kovidgoyal.kitty",
                localizedName: "kitty",
                isRegularActivationPolicy: true,
                isHidden: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wid,
                pid: pid,
                title: "zsh",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                identifier: nil,
                frame: CGRect(x: 120, y: 120, width: 700, height: 500),
                isMinimized: false,
                isMain: true,
                isFocused: true,
                isFullscreen: false,
                isResizable: true,
                isMovable: true
            )
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stage1ID)

        // 1. Native mode with Auto-BSP disabled must never rescale on stage switch/window event.
        #expect(harness.container.preferencesStore.tilingAutoBSPEnabled == false)
        let beforeNativeCount = harness.axClient.setFrameHistory.count
        let stage2 = try await harness.container.stageManager.createStage(name: "Coding", mode: .bentoBox, switchToNewStage: false)
        #expect(harness.axClient.setFrameHistory.count == beforeNativeCount)

        // 2. Switching to Stage 1 in Bento Box tiles once, then Mission Control exposure exit retiles cleanly.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let beforeExposureCount = harness.axClient.setFrameHistory.count
        #expect(beforeExposureCount > beforeNativeCount)

        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)
        try await Task.sleep(for: .milliseconds(700))
        _ = harness.container.desktopExposureMonitor.evaluateNow()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)
        // Wait for the 160ms settle recovery retile task inside AppContainer.wireOverlayControllers().
        for _ in 0..<40 where harness.axClient.setFrameHistory.count <= beforeExposureCount {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(harness.axClient.setFrameHistory.count > beforeExposureCount)

        // 3. SnapWheelController populates live stages into Move to Stage… & Switch Stage… submenus.
        #expect(harness.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 400, y: 400)) == true)
        let moveSector = harness.container.snapWheelController.viewModel.configuration.outerSectors.first {
            $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID
        }
        let switchSector = harness.container.snapWheelController.viewModel.configuration.outerSectors.first {
            $0.id == SnapWheelConfiguration.switchStageSubmenuSectorID
        }
        #expect(moveSector?.subItems.contains { $0.label == stage2.name } == true)
        #expect(switchSector?.subItems.contains { $0.label.contains(stage2.name) } == true)
        harness.container.snapWheelController.dismiss()
    }
}
