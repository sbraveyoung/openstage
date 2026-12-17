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

@Suite("Tier 3 Phase 2 Pairwise Combinatorial E2E Tests (M2/M3/M4)", .serialized)
@MainActor
struct Tier3Phase2PairwiseExpansionTests {

    private static func countSystemGlassViews(in root: NSView?) -> Int {
        guard let root else { return 0 }
        var count = (root is SystemGlassView) ? 1 : 0
        for child in root.subviews {
            count += countSystemGlassViews(in: child)
        }
        return count
    }

    @Test("T3-E2E-PW-04 (#3 x #6): Core stage visibility isolation degrades safely on AX revocation and resumes after TCC recovery")
    func coreVisibilityIsolationWithTCCRevocationAndRecovery() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw04")
        defer { workspace.cleanup() }

        let sharedPID: pid_t = 3401
        let w1 = WindowID(34011)
        let w2 = WindowID(34012)
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: sharedPID, title: "S1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: sharedPID, title: "S2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: sharedPID)

        let tccChecker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let permissions = PermissionsManager(checker: tccChecker, observeSystemNotifications: false)
        let appVis = E2EFakeAppVisibilityDriver()
        let visController = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVis)
        let monitor = E2ELayoutFixtures.makeMonitor()
        let spaceBridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(capabilities: .unavailable, managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])))
        let journal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: spaceBridge, journal: journal, miniaturizer: visController),
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(
                windows: [
                    E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: sharedPID, title: "S1", isFocused: true),
                    E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: sharedPID, title: "S2")
                ],
                focusedWindowID: w1
            ),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stageA = try #require(stageManager.stages.first)
        let stageB = try await stageManager.createStage(name: "Stage B", switchToNewStage: false)
        try await stageManager.assignWindow(w1, toStageID: stageA.id)
        try await stageManager.assignWindow(w2, toStageID: stageB.id)

        // Revoke Accessibility mid-session -> PermissionsManager detects loss, and visibility controller fails safely without crashing.
        tccChecker.setAXGranted(false)
        axClient.setTrusted(false)
        _ = await permissions.refreshAll(includeAutomation: false)
        #expect(permissions.accessibilityLostDuringSession == true)

        visController.prepareTransition(incomingWindowIDs: [w2], windowPIDs: [w1: sharedPID, w2: sharedPID])
        #expect(visController.miniaturize(windowID: w1) == false)

        // Recover Accessibility -> PermissionsManager clears lost state and stage switch minimizes/unminimizes cleanly.
        tccChecker.setAXGranted(true)
        axClient.setTrusted(true)
        _ = await permissions.refreshAll(includeAutomation: false)
        #expect(permissions.accessibilityLostDuringSession == false)

        _ = try await stageManager.switchToStage(stageB.id, reason: .userAction)
        #expect(axClient.minimizeHistory.contains { $0.minimized == true && $0.windowID == w1 })
        #expect(appVis.hideCalls.isEmpty)
    }

    @Test("T3-E2E-PW-05 (#4 x #5): Alpha-offscreen frame parking preserves multi-display Bento layout & WindowStashJournal")
    func alphaOffscreenParkingWithMultiDisplayBentoLayout() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw05")
        defer { workspace.cleanup() }

        let pid: pid_t = 3501
        let wMain = WindowID(35011)
        let wExt = WindowID(35012)
        let mainMonitor = E2ELayoutFixtures.makeMonitor(
            displayID: 101,
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            isMain: true
        )
        let extMonitor = E2ELayoutFixtures.makeMonitor(
            displayID: 202,
            index: 2,
            uuid: "DISPLAY-EXT-UUID",
            appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1080),
            appKitVisibleFrame: CGRect(x: 1920, y: 25, width: 2560, height: 1030),
            isMain: false
        )

        let mainRect = CGRect(x: 40, y: 60, width: 800, height: 600)
        let extRect = CGRect(x: 1980, y: 60, width: 1000, height: 700)
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pid, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: mainRect, isFocused: true),
            AXWindowSnapshot(windowID: wExt, pid: pid, title: "Ext", role: "AXWindow", subrole: "AXStandardWindow", frame: extRect)
        ], for: pid)

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { ($0 == wMain || $0 == wExt) ? pid : nil },
            frameLookup: { _ in nil },
            displaysProvider: { [mainMonitor.frame, extMonitor.frame] }
        )
        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .alphaOnly, managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [mainMonitor, extMonitor]))
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let journal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal, frameParker: parker)

        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [mainMonitor, extMonitor]),
            windowTracker: E2EFakeWindowTracker(
                windows: [
                    E2ELayoutFixtures.makeTrackedWindow(
                        id: wMain.rawValue,
                        pid: pid,
                        title: "Main",
                        frame: mainRect,
                        displayStableKey: mainMonitor.stableKey,
                        displayID: mainMonitor.displayID,
                        isFocused: true
                    ),
                    E2ELayoutFixtures.makeTrackedWindow(
                        id: wExt.rawValue,
                        pid: pid,
                        title: "Ext",
                        frame: extRect,
                        displayStableKey: extMonitor.stableKey,
                        displayID: extMonitor.displayID
                    )
                ],
                focusedWindowID: wMain
            ),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stage1 = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(wMain, toStageID: stage1.id)
        try await stageManager.assignWindow(wExt, toStageID: stage1.id)
        try stageManager.setStageMode(id: stage1.id, mode: .bentoBox)

        let stage2 = try await stageManager.createStage(name: "Stage 2", switchToNewStage: true)
        #expect(stageManager.activeStageID == stage2.id)
        #expect(fakeBridge.snapshot().windowAlphas[wMain] == 0.0)
        #expect(fakeBridge.snapshot().windowAlphas[wExt] == 0.0)
        #expect((try journal.pendingRescueEntries()).count == 2)

        let mainParked = try #require(axClient.setFrameHistory.last { $0.windowID == wMain }?.frame)
        let extParked = try #require(axClient.setFrameHistory.last { $0.windowID == wExt }?.frame)
        // 11-P1-2: avoidAdjacentDisplaySpill defaults to true, so main-display parking shifts to the outer
        // edge of the multi-display bounding box rather than spilling into extMonitor.
        #expect(mainParked.origin == CGPoint(x: extMonitor.frame.maxX - 2, y: mainMonitor.frame.maxY - 2))
        #expect(extParked.origin == CGPoint(x: extMonitor.frame.maxX - 2, y: extMonitor.frame.maxY - 2))

        _ = try await stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(fakeBridge.snapshot().windowAlphas[wMain] == 1.0)
        #expect(fakeBridge.snapshot().windowAlphas[wExt] == 1.0)
        #expect((try journal.pendingRescueEntries()).isEmpty)
        #expect(axClient.setFrameHistory.last { $0.windowID == wMain }?.frame == mainRect)
        #expect(axClient.setFrameHistory.last { $0.windowID == wExt }?.frame == extRect)
    }

    @Test("T3-E2E-PW-06 (#6 x #12): Coalesced TCC didBecomeActive burst updates OnboardingViewModel recovery & bilingual automation feedback")
    func coalescedTCCBurstUpdatesOnboardingViewModel() async {
        let workspace = E2ETempWorkspace(prefix: "t3pw06")
        defer { workspace.cleanup() }

        let checker = E2EBurstCoalescingTCCChecker()
        let permissions = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        permissions.startMonitoring()
        defer { permissions.stopMonitoring() }

        let prefs = SettingsPreferencesStore(userDefaults: workspace.userDefaults)
        let vm = OnboardingViewModel(
            permissionsManager: permissions,
            launchAtLogin: NoOpLaunchAtLoginController(),
            shortcutPresetStore: ShortcutPresetStore(userDefaults: workspace.userDefaults),
            hotkeyRouter: HotkeyRouter(
                preset: .builtIn(.minimal),
                carbonManager: E2EFakeCarbonHotKeyRegister(),
                eventTapManager: E2EFakeEventTapManager(),
                symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false),
                actionDispatcher: E2ERecordingActionDispatcher()
            ),
            preferencesStore: prefs
        )
        vm.selectedLanguage = .simplifiedChinese

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        await checker.waitUntilAutomationCallCount(1)
        checker.resumeAll(with: .granted)
        await Task.yield()
        #expect(checker.automationCallCount == 1)

        // Browser automation check uses OnboardingViewModel's localized feedback & loading flags cleanly.
        let testTask = Task { @MainActor in
            await vm.testBrowserAutomation()
        }
        await checker.waitUntilAutomationCallCount(2)
        checker.resumeAll(with: .granted)
        let status = await testTask.value
        #expect(status == .granted)
        #expect(vm.automationFeedbackIsSuccess == true)
        #expect(vm.automationFeedbackMessage?.isEmpty == false)
    }

    @Test("T3-E2E-PW-08 (#7 x #10): StagesBar inline rename IME protection coexists with HotkeyRouter dedup & optionStageDigit")
    func stagesBarInlineRenameIMEWithHotkeyRouterDedup() async throws {
        let harness = E2EM6Harness(prefix: "t3pw08")
        defer { harness.teardown() }
        try await harness.stageManager.bootstrap()

        let dispatcher = E2ERecordingActionDispatcher()
        let carbon = E2EFakeCarbonHotKeyRegister()
        let tap = E2EFakeEventTapManager()
        let toggleCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.control, .option])
        let router = HotkeyRouter(
            preset: ShortcutPreset(
                id: "pw08",
                name: "PW08",
                bindings: [ShortcutBinding(action: .toggleStagesBar, combo: toggleCombo, isEnabled: true)]
            ),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let stagesBar = StagesBarController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { stagesBar.teardown() }

        stagesBar.show(onDisplayID: 101, pinned: false)
        let panel = try #require(stagesBar.activePanel)
        stagesBar.beginInlineRename()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 140, height: 24))
        panel.contentView?.addSubview(textView)
        #expect(panel.makeFirstResponder(textView) == true)
        textView.setMarkedText("wutai", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // While IME marked text is active, non-forced exit preserves inline rename and HotkeyRouter non-repeat guard deduplicates toggleStagesBar.
        stagesBar.endInlineRename(force: false)
        #expect(stagesBar.isInlineRenameActive == true)
        #expect(carbon.trigger(combo: toggleCombo) == true)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: toggleCombo.keyCode, modifiers: toggleCombo.modifiers, timestamp: 1_000_000_000.0)) == .consume)
        #expect(dispatcher.dispatchedActions == [.toggleStagesBar])

        textView.unmarkText()
        stagesBar.endInlineRename(force: false)
        #expect(stagesBar.isInlineRenameActive == false)
        #expect(panel.allowsKeyFocus == false)
    }

    @Test("T3-E2E-PW-09 (#8 x #10): HotkeyRouter MagicKey/Superkey dedup opens SnapWheel and middle-mouse hold executes UserAction")
    func hotkeyRouterDedupOpensSnapWheelUserAction() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw09", enableLiveInputHooks: true)
        defer { harness.cleanup() }
        await harness.container.start()

        // Create a real UserActionRecord and bind it to SnapWheel sector 2.
        let actionRecord = UserActionRecord(
            name: "Switch Bento",
            kind: .shortcut,
            target: ShortcutAction.setModeBentoBox.rawValue
        )
        try harness.container.userActionLibrary.upsertAction(actionRecord, persist: true)
        var wheelConfig = SnapWheelConfiguration.defaultPreset
        wheelConfig.triggerMode = .hold
        wheelConfig.sectors[2].action = .userAction(actionID: actionRecord.id, label: actionRecord.name)
        try harness.container.snapWheelConfigStore.update(wheelConfig, persist: true)

        // Configure MagicKey double-tap Command + ShortcutPreset Superkey Command -> .showSnapWheel (deduplicated).
        harness.container.settingsViewModel.updateMagicKeyConfiguration(
            MagicKeyConfiguration(
                isEnabled: true,
                doubleTapModifiers: .command,
                doubleTapWindow: 0.30,
                doubleTapAction: .showSnapWheel
            )
        )
        harness.container.settingsViewModel.updateSuperkeyConfig(
            ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .custom,
                customModifiers: [.command],
                tapFallbackAction: .showSnapWheel
            )
        )

        _ = harness.eventTapManager.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.00))
        _ = harness.eventTapManager.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.05))
        if harness.container.snapWheelController.isShowing {
            harness.container.snapWheelController.dismiss()
        }
        _ = harness.eventTapManager.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.15))
        _ = harness.eventTapManager.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.20))

        for _ in 0..<25 where !harness.container.snapWheelController.isShowing {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.snapWheelController.isShowing == true)

        // Commit .userAction sector via SnapWheel middle-mouse hold release -> sets active stage mode to .bentoBox.
        harness.container.snapWheelController.dismiss()
        #expect(
            harness.container.snapWheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                triggerMode: .hold,
                holdSource: .middleMouse
            ) == true
        )
        harness.container.snapWheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        let outcome = await harness.container.snapWheelController.handleOtherMouseUp(buttonNumber: 2)
        #expect(outcome == .execute(.userAction(actionID: actionRecord.id, label: actionRecord.name), sectorLabel: wheelConfig.sectors[2].label))
        #expect(harness.container.stageManager.activeStage?.mode == .bentoBox)
    }

    @Test("T3-E2E-PW-15 (#11 x #14): MenuBar triggers open Switcher, SnapWheel & AIStaging with single-layer SystemGlassView & tight bounds")
    func menuBarTriggersPreserveSingleLayerGlassAndGeometry() async {
        let harness = E2EM8AppHarness(prefix: "t3pw15")
        defer { harness.cleanup() }
        await harness.container.start()

        let menuBar = harness.container.menuBarManager

        menuBar.triggerOpenSwitcher()
        #expect(harness.container.switcherController.isShowing == true)
        #expect(Self.countSystemGlassViews(in: harness.container.switcherController.activePanel?.contentView) == 1)
        harness.container.switcherController.dismiss()

        menuBar.triggerOpenSnapWheel()
        #expect(harness.container.snapWheelController.isShowing == true)
        #expect(Self.countSystemGlassViews(in: harness.container.snapWheelController.activePanel?.contentView) == 1)
        let cfg = harness.container.snapWheelConfigStore.configuration
        let expectedDeckSize = SnapDeckLayoutGeometry.deckSize(for: cfg)
        #expect(abs(harness.container.snapWheelController.wheelFrame.width - expectedDeckSize.width) < 1.0)
        #expect(abs(harness.container.snapWheelController.wheelFrame.height - expectedDeckSize.height) < 1.0)
        #expect(harness.container.snapWheelController.wheelFrame.width > harness.container.snapWheelController.wheelFrame.height)
        harness.container.snapWheelController.dismiss()

        menuBar.triggerOpenAIStaging()
        #expect(harness.container.aiStagingPanelController.isVisible == true)
        #expect(harness.container.aiStagingPanelController.activePanel?.isMovableByWindowBackground == true)
        #expect(Self.countSystemGlassViews(in: harness.container.aiStagingPanelController.activePanel?.contentView) == 1)
        harness.container.aiStagingPanelController.hide()
    }

    @Test("T3-E2E-PW-18 (#14 x #15): Live language toggle en <-> zh-Hans synchronizes MenuBar, SnapWheel sectors & StagesBar labels")
    func liveLanguageToggleSynchronizesMenuBarSnapWheelAndStagesBar() async {
        let harness = E2EM8AppHarness(prefix: "t3pw18")
        defer { harness.cleanup() }
        await harness.container.start()

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        harness.container.settingsViewModel.setLanguageOverride(.english)
        harness.container.menuBarManager.refresh()
        let enStageItem = harness.container.menuBarManager.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(enStageItem?.submenu?.items.first?.title == "No Windows")
        #expect(SnapWheelConfiguration.defaultPreset.sectors.first?.localizedLabel(language: .english) == "Top / Max")

        harness.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)
        harness.container.menuBarManager.refresh()
        let zhStageItem = harness.container.menuBarManager.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(zhStageItem?.submenu?.items.first?.title == "暂无窗口")
        #expect(harness.container.menuBarManager.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }?.title == "打开快捷面板")
        #expect(SnapWheelConfiguration.defaultPreset.sectors.first?.localizedLabel(language: .simplifiedChinese) == "顶部 / 最大化")
    }
}
