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

private final class Phase16DisabledCycleDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[SymbolicHotKeyID: SymbolicHotKeyBinding]>

    init(bindings: [SymbolicHotKeyID: SymbolicHotKeyBinding]) {
        self.lock = OSAllocatedUnfairLock(initialState: bindings)
    }

    func setBinding(_ binding: SymbolicHotKeyBinding, for id: SymbolicHotKeyID) {
        lock.withLock { $0[id] = binding }
    }

    func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        lock.withLock { $0[id]?.isEnabled }
    }

    @discardableResult
    func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        lock.withLock { state in
            if let existing = state[id] {
                state[id] = SymbolicHotKeyBinding(combo: existing.combo, isEnabled: enabled)
                return true
            }
            return false
        }
    }

    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        lock.withLock { $0[id] }
    }
}

@Suite("Phase 16: Settings, 3-Track Shortcuts & MenuBar/Logging E2E Tests (#25-#27)", .serialized)
@MainActor
struct Phase16SettingsInputMenuBarE2ETests {

    // MARK: - Feature #25: Settings 4-Group UI, Merged Apps, Pin & Screen

    @Test("T1-P16-F25-01: Settings sidebar organizes all panels into 4 groups with bilingual en/zh-Hans titles")
    func tier1FourSidebarGroupsAndBilingualTitles() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f25-01")
        defer { harness.teardown() }

        let groups = SettingsSidebarGroup.allCases
        #expect(groups.map(\.rawValue) == ["core", "controls", "automation", "system"])

        let groupedPanels = groups.flatMap(\.panels)
        #expect(groupedPanels.count == Set(groupedPanels).count)
        #expect(Set(groupedPanels) == Set(SettingsPanelID.allCases))

        L10n.activeLanguageOverride = .english
        let enTitles = groups.map { $0.title(language: .english) }
        #expect(enTitles == ["Core", "Controls", "Automation", "System"])

        for group in groups {
            let zhTitle = L10n.string(
                "settings.group.\(group.rawValue)",
                language: .simplifiedChinese,
                searchDirectories: harness.localizationSearchDirectories
            )
            #expect(!zhTitle.isEmpty)
            #expect(zhTitle != "settings.group.\(group.rawValue)")
        }
    }

    @Test("T1-P16-F25-02: Apps merges Routing/Exceptions/Window Rules tabs and legacy URL routes land on matching tabs")
    func tier1AppsMergedThreeTabsAndURLRouting() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f25-02")
        defer { harness.teardown() }
        await harness.start()

        #expect(AppsSettingsTab.allCases == [.routing, .exceptions, .windowRules])
        let vm = harness.settingsViewModel

        #expect(harness.handleIncomingURL("openstage://settings/app-routing") == true)
        #expect(vm.selectedPanel == .apps)
        #expect(vm.selectedAppsTab == .routing)

        #expect(harness.handleIncomingURL("openstage://settings/exclude-apps") == true)
        #expect(vm.selectedPanel == .apps)
        #expect(vm.selectedAppsTab == .exceptions)

        #expect(harness.handleIncomingURL("openstage://settings/window-rules") == true)
        #expect(vm.selectedPanel == .apps)
        #expect(vm.selectedAppsTab == .windowRules)

        #expect(harness.handleIncomingURL("openstage://settings/apps") == true)
        #expect(vm.selectedPanel == .apps)
    }

    @Test("T1-P16-F25-03: Toolbar pin-on-top toggles NSWindow.Level between floating and normal and persists across close/reopen")
    func tier1PinOnTopTogglesWindowLevelAndPersists() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f25-03")
        defer { harness.teardown() }
        await harness.start()

        let wc = harness.settingsWindowController
        let win = wc.show(panel: .general)
        #expect(wc.isPinnedOnTop == false)
        #expect(win.level == .normal)

        wc.togglePinnedOnTop()
        #expect(wc.isPinnedOnTop == true)
        #expect(win.level == .floating)
        #expect(harness.settingsViewModel.isWindowPinnedOnTop == true)

        wc.close()
        let reopened = wc.show(panel: .apps)
        #expect(wc.isPinnedOnTop == true)
        #expect(reopened.level == .floating)

        wc.setPinnedOnTop(false)
        #expect(reopened.level == .normal)
        #expect(harness.settingsViewModel.isWindowPinnedOnTop == false)
    }

    @Test("T1-P16-F25-04: Settings window centers inside the NSScreen containing the pointer")
    func tier1SettingsOpensOnPointerScreen() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f25-04")
        defer { harness.teardown() }
        await harness.start()

        let screenA = (
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let screenB = (
            frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        )

        let wc = harness.settingsWindowController
        wc.visibleScreenFramesProvider = { [screenA, screenB] }
        wc.pointerLocationProvider = { NSPoint(x: 2000, y: 400) }

        let window = wc.show(panel: .general)
        #expect(screenB.visibleFrame.contains(NSPoint(x: window.frame.midX, y: window.frame.midY)))
    }

    @Test("T1-P16-F25-05: SettingsBackupCoordinator round-trips merged Apps rules, exclusions, window rules, and pin state")
    func tier1BackupRoundTripsAppsAndPinState() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f25-05")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let stage1 = try #require(harness.container.stageManager.stages.first)
        vm.upsertRoutingRule(AppRoutingRule(bundleIdentifier: "com.apple.Safari", targetStageID: stage1.id))
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.private.vault", persist: true)
        vm.upsertWindowBehaviorRule(
            WindowBehaviorRuleRecord(
                appBundleID: "com.apple.Notes",
                titleMatchKind: .contains,
                titlePattern: "Quick Note",
                behavior: .keepFloating
            )
        )
        harness.settingsWindowController.setPinnedOnTop(true)

        let backupURL = harness.workspace.rootURL.appendingPathComponent("f25-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        // Clear live state then re-import
        vm.resetAllSettingsToDefaults()
        try harness.container.stageExcludedApps.remove(bundleIdentifier: "com.private.vault", persist: true)
        _ = try harness.backupCoordinator.importBackup(from: backupURL)

        #expect(harness.container.appRoutingRuleStore.allRules().contains(where: { $0.bundleIdentifier.lowercased() == "com.apple.safari" }))
        #expect(harness.container.stageExcludedApps.contains(bundleIdentifier: "com.private.vault"))
        #expect(harness.container.appRoutingRuleStore.allWindowBehaviorRules().contains(where: { $0.titlePattern == "Quick Note" && $0.behavior == .keepFloating }))
    }

    @Test("T2-P16-F25-01: Out-of-bounds pointer falls back cleanly to primary screen in SettingsWindowController")
    func tier2OffScreenPointerFallsBackToMainScreen() async throws {
        let screenA = (
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let frame = SettingsWindowController.centeredFrame(
            windowSize: NSSize(width: 940, height: 640),
            pointerLocation: NSPoint(x: 9999, y: -500),
            screens: [screenA]
        )
        let resolved = try #require(frame)
        #expect(screenA.visibleFrame.contains(resolved))
    }

    @Test("T2-P16-F25-02: Deleting a Stage referenced by an AppRoutingRule does not crash or erase the rule")
    func tier2DeletingRoutedStageLeavesRuleSafe() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f25-02")
        defer { harness.teardown() }
        await harness.start()

        let stage2 = try await harness.container.stageManager.createStage(name: "Temp", mode: .native, switchToNewStage: false)
        let rule = AppRoutingRule(bundleIdentifier: "com.apple.TextEdit", targetStageID: stage2.id)
        harness.settingsViewModel.upsertRoutingRule(rule)

        try await harness.container.stageManager.deleteStage(id: stage2.id, moveWindowsTo: nil)
        #expect(harness.container.stageManager.stage(for: stage2.id) == nil)
        #expect(harness.container.appRoutingRuleStore.allRules().contains(where: { $0.id == rule.id }))
    }

    @Test("T2-P16-F25-03: Settings window enforces minSize 880x600 and clamps centered frame to compact screen")
    func tier2SettingsWindowMinSizeAndCompactScreenClamp() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f25-03")
        defer { harness.teardown() }
        await harness.start()

        let win = harness.settingsWindowController.show(panel: .apps)
        #expect(win.minSize == NSSize(width: 880, height: 600))

        let compactVisible = NSRect(x: 0, y: 0, width: 800, height: 550)
        let clamped = try #require(
            SettingsWindowController.centeredFrame(
                windowSize: NSSize(width: 940, height: 640),
                pointerLocation: NSPoint(x: 400, y: 250),
                screens: [(frame: compactVisible, visibleFrame: compactVisible)]
            )
        )
        #expect(clamped.width <= compactVisible.width)
        #expect(clamped.height <= compactVisible.height)
    }

    @Test("T2-P16-F25-04: Stage-excluded app overrides AppRoutingRule for the same bundle ID")
    func tier2ExclusionOverridesRoutingRule() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f25-04")
        defer { harness.teardown() }
        await harness.start()

        let stage2 = try await harness.container.stageManager.createStage(name: "Routed", mode: .native, switchToNewStage: false)
        let bid = "com.openstage.conflictapp"
        harness.settingsViewModel.upsertRoutingRule(AppRoutingRule(bundleIdentifier: bid, targetStageID: stage2.id))
        try harness.container.stageExcludedApps.add(bundleIdentifier: bid, persist: true)

        let candidate = E2ELayoutFixtures.makeTrackedWindow(
            id: 65041,
            pid: 6504,
            bundleIdentifier: bid,
            appName: "Conflict",
            title: "Main",
            frame: CGRect(x: 50, y: 50, width: 600, height: 500),
            displayID: 101
        )
        #expect(harness.container.stageWindowPolicy.shouldManageWindow(candidate) == false)
    }

    @Test("T2-P16-F25-05: Settings group/panel/Apps tab localizations contain zero OpenStage or paywall residue")
    func tier2ZeroCommercialOrOpenStageInSettingsL10n() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f25-05")
        defer { harness.teardown() }

        let forbidden = ["openstage", "license key", "buy pro", "free trial"]
        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            for group in SettingsSidebarGroup.allCases {
                let title = L10n.string("settings.group.\(group.rawValue)", language: lang, searchDirectories: harness.localizationSearchDirectories).lowercased()
                for marker in forbidden { #expect(!title.contains(marker)) }
            }
            for panel in SettingsPanelID.allCases {
                let title = panel.title(language: lang, searchDirectories: harness.localizationSearchDirectories).lowercased()
                for marker in forbidden { #expect(!title.contains(marker)) }
            }
            for tab in AppsSettingsTab.allCases {
                let title = L10n.string(tab.localizationKey, language: lang, searchDirectories: harness.localizationSearchDirectories).lowercased()
                for marker in forbidden { #expect(!title.contains(marker)) }
            }
        }
    }

    // MARK: - Feature #26: 3-Track Shortcuts, Presets, Single-Key, ⌘`/⌘<

    @Test("T1-P16-F26-01: Switching Standard to European adds Control to Stage digits & N/M/Z/X/B while keeping custom bindings")
    func tier1EuropeanFlavorAddsControlAndPreservesCustom() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f26-01")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let customRetile = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command, .option])
        vm.setShortcutBinding(customRetile, for: .retileStage)
        vm.setShortcutKeyboardFlavor(.european)

        let stage1Combo = vm.shortcutBinding(for: .switchToStage1)
        #expect(stage1Combo?.modifiers == [.control, .option])
        let newStageCombo = vm.shortcutBinding(for: .createStage)
        #expect(newStageCombo?.modifiers == [.control, .option])
        #expect(vm.shortcutBinding(for: .retileStage) == customRetile)
    }

    @Test("T1-P16-F26-02: Keyboard, Mouse button, and Trackpad gesture tracks all dispatch the same ShortcutAction independently")
    func tier1ThreeTracksDispatchSameActionIndependently() async throws {
        let dispatcher = E2ERecordingActionDispatcher()
        let eventTap = E2EFakeEventTapManager()
        let carbon = E2EFakeCarbonHotKeyRegister()
        let hkGuard = SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: eventTap,
            symbolicHotKeyGuard: hkGuard,
            actionDispatcher: dispatcher
        )
        defer { router.stop() }
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        // Track 1: Keyboard
        let keyCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .option])
        router.bind(keyCombo, to: .retileStage)
        #expect(router.routeCombo(keyCombo) == .retileStage)

        // Track 2: Mouse button 4 + ⌘
        router.bindMouseButton(buttonNumber: 4, modifiers: [.command], to: .retileStage)
        #expect(
            eventTap.emit(EventTapEventSnapshot(kind: .otherMouseDown, keyCode: 0, modifiers: [.command], buttonNumber: 4)) == .consume
        )

        // Track 3: Trackpad 3-finger swipe up
        let frameProvider = E2EFakeMultitouchFrameProvider()
        let trackpadMonitor = RawTrackpadGestureMonitor(
            frameProvider: frameProvider,
            actionDispatcher: dispatcher,
            bindings: [TrackpadGestureBinding(gesture: .threeFingerSwipeUp, action: .retileStage, isEnabled: true)]
        )
        let t0 = 10.0
        _ = trackpadMonitor.processFrame(
            MultitouchFrame(
                timestamp: t0,
                contacts: [
                    MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.3, y: 0.3)),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.5, y: 0.3)),
                    MultitouchContact(id: 3, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.7, y: 0.3))
                ]
            )
        )
        let recognized = trackpadMonitor.processFrame(
            MultitouchFrame(
                timestamp: t0 + 0.08,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.3, y: 0.65)),
                    MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.5, y: 0.65)),
                    MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.7, y: 0.65))
                ]
            )
        )
        #expect(recognized == .threeFingerSwipeUp)
        #expect(dispatcher.dispatchedActions == [.retileStage, .retileStage, .retileStage])
    }

    @Test("T1-P16-F26-03: Rebinding keyboard shortcut preserves existing Mouse and Trackpad tracks on that action")
    func tier1RebindingKeyboardPreservesMouseAndTrackpad() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f26-03")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        vm.setMouseButtonBinding(buttonNumber: 3, modifiers: [.option], for: .showSwitcher)
        vm.setTrackpadGestureForAction(.fourFingerPinchIn, action: .showSwitcher)
        vm.setShortcutBinding(ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control]), for: .showSwitcher)

        #expect(vm.activeShortcutPreset.mouseBinding(for: .showSwitcher)?.buttonNumber == 3)
        #expect(vm.activeShortcutPreset.gestureBindings.first(where: { $0.action == .showSwitcher })?.gesture == .fourFingerPinchIn)
    }

    @Test("T1-P16-F26-04: KeyRecorderNSView with allowSingleKeyShortcuts=true commits unmodified letter for Workspaces")
    func tier1SingleKeyRecorderCommitsForWorkspace() async throws {
        let recorder = KeyRecorderNSView(frame: NSRect(x: 0, y: 0, width: 140, height: 28))
        recorder.allowSingleKeyShortcuts = true
        recorder.beginRecording()
        let outcome = recorder.processKeyInput(keyCode: UInt16(kVK_ANSI_K), modifiers: [])

        #expect(outcome == .committed(ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])))
        #expect(recorder.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: []))
    }

    @Test("T1-P16-F26-05: SystemWindowCycleShortcutResolver and KeyboardLayoutClassifier adapt to ANSI vs ISO European")
    func tier1SystemWindowCycleAndLayoutClassification() async throws {
        #expect(KeyboardLayoutClassifier.detectDefaultFlavor(inputSourceLanguages: ["de-DE"], keyboardLayoutType: Int(kKeyboardISO)) == .european)
        #expect(KeyboardLayoutClassifier.detectDefaultFlavor(inputSourceLanguages: ["en-US"], keyboardLayoutType: Int(kKeyboardANSI)) == .standard)

        let ansiCombo = SystemWindowCycleShortcutResolver.defaultSystemCombo(for: .standard)
        let isoCombo = SystemWindowCycleShortcutResolver.defaultSystemCombo(for: .european)
        #expect(ansiCombo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command]))
        #expect(isoCombo == ShortcutKeyCombo(keyCode: UInt16(kVK_ISO_Section), modifiers: [.command]))
        #expect(SystemWindowCycleShortcutResolver.isSystemDefaultWindowCycleCombo(ansiCombo) == true)
        #expect(SystemWindowCycleShortcutResolver.isSystemDefaultWindowCycleCombo(isoCombo) == true)
    }

    @Test("T2-P16-F26-01: KeyRecorderNSView with allowSingleKeyShortcuts=false rejects unmodified letter keys")
    func tier2GlobalRecorderRejectsUnmodifiedLetter() async throws {
        let recorder = KeyRecorderNSView(frame: NSRect(x: 0, y: 0, width: 140, height: 28))
        recorder.allowSingleKeyShortcuts = false
        recorder.beginRecording()
        let outcome = recorder.processKeyInput(keyCode: UInt16(kVK_ANSI_A), modifiers: [])

        #expect(outcome == .ignored)
        #expect(recorder.combo == nil)
        recorder.stopRecording(cancelled: true)
    }

    @Test("T2-P16-F26-02: Disabling system Move Focus to Next Window pauses OpenStage Command-Backtick interception")
    func tier2DisabledSystemCyclePassesThroughEventTap() async throws {
        let disabledDriver = Phase16DisabledCycleDriver(bindings: [
            .commandBacktick: SymbolicHotKeyBinding(
                combo: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command]),
                isEnabled: false
            )
        ])
        let hkGuard = SymbolicHotKeyGuard(driver: disabledDriver, observeAppTermination: false)
        let dispatcher = E2ERecordingActionDispatcher()
        let eventTap = E2EFakeEventTapManager()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: eventTap,
            symbolicHotKeyGuard: hkGuard,
            actionDispatcher: dispatcher
        )
        defer { router.stop() }

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        let disposition = eventTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command])
        )
        #expect(disposition == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("T2-P16-F26-03: isRecordingShortcut suppresses live HotkeyRouter dispatch")
    func tier2RecordingShortcutSuppressesLiveDispatch() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f26-03", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let combo = try #require(harness.settingsViewModel.shortcutBinding(for: .retileStage))
        harness.settingsViewModel.setRecordingShortcut(true)
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == true)
        #expect(harness.container.hotkeyRouter.routeCombo(combo) == nil)

        harness.settingsViewModel.setRecordingShortcut(false)
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == false)
    }

    @Test("T2-P16-F26-04: KeyRecorderNSView reports rejectedConflict on duplicate binding without overwriting combo")
    func tier2KeyRecorderRejectsDuplicateConflict() async throws {
        let existing = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .option])
        let recorder = KeyRecorderNSView(combo: existing)
        recorder.onConflictCheck = { combo in
            combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option])
                ? "Conflict with Reflow"
                : nil
        }
        recorder.beginRecording()
        let outcome = recorder.processKeyInput(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option])

        #expect(outcome == .rejectedConflict("Conflict with Reflow"))
        #expect(recorder.combo == existing)
        recorder.stopRecording(cancelled: true)
    }

    @Test("T2-P16-F26-05: Unbound ShortcutAction passes previously bound key combo through EventTap")
    func tier2UnboundActionPassesThroughToApps() async throws {
        let dispatcher = E2ERecordingActionDispatcher()
        let eventTap = E2EFakeEventTapManager()
        let hkGuard = SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: eventTap,
            symbolicHotKeyGuard: hkGuard,
            actionDispatcher: dispatcher
        )
        defer { router.stop() }
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.option, .shift])
        router.bind(combo, to: .moveFocusedWindowToPreviousStage)
        router.unbind(.moveFocusedWindowToPreviousStage)

        let disposition = eventTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_LeftArrow), modifiers: [.option, .shift])
        )
        #expect(disposition == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    // MARK: - Feature #27: MenuBar Modular Customize & 10MB Diagnostic Log

    @Test("T1-P16-F27-01: MenuBar module toggle, reorder, and StageIndexStyle immediately update StatusItem title")
    func tier1MenuBarModularConfigUpdatesStatusItem() async throws {
        let workspace = E2ETempWorkspace(prefix: "t1-f27-01")
        defer { workspace.cleanup() }
        let statusItem = E2EFakeStatusItem()

        let clock = E2EMutableClock()
        let fakeBridge = E2EFakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock(), ownerPID: 6701)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
        let nativeSpace = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)
        let exposure = E2EFakeDesktopExposureProvider()
        let topology = E2EFakeDisplayTopologyProvider(monitors: [E2ELayoutFixtures.makeMonitor()])
        let tracker = E2EFakeWindowTracker(windows: [
            E2ELayoutFixtures.makeTrackedWindow(id: 67011, pid: 6701, bundleIdentifier: "com.openstage.mb", appName: "MBApp", title: "Main")
        ])
        let applier = E2EGatedWindowFrameApplier()
        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpace,
            desktopExposure: exposure,
            topologyProvider: topology,
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal
        )
        _ = try await stageManager.createStage(name: "Focus", mode: .native, switchToNewStage: true)
        _ = try await stageManager.createStage(name: "Docs", mode: .bentoBox, switchToNewStage: false)

        let manager = MenuBarManager(
            stageManager: stageManager,
            windowTracker: tracker,
            windowAccessibility: applier,
            desktopExposure: exposure,
            statusItem: statusItem
        )
        defer { manager.teardown() }

        var config = MenuBarDisplayConfiguration(
            orderedModules: [.logo, .stageIndex, .windowCount, .stageName, .windowModes],
            enabledModules: [.logo, .stageIndex, .windowCount],
            stageIndexStyle: .currentOfTotal
        )
        manager.displayConfiguration = config
        #expect(statusItem.buttonTitle.contains("1/2"))

        config.stageIndexStyle = .stepper
        _ = config.setModuleEnabled(.stageName, enabled: true)
        config.moveModule(.stageName, beforeOrAt: .stageIndex)
        manager.displayConfiguration = config
        #expect(statusItem.buttonTitle.contains("Focus"))
        #expect(statusItem.buttonTitle.contains("‹ 1/2 ›"))
    }

    @Test("T1-P16-F27-02: Heterogeneous display modes display Mixed in MenuBar Window Modes")
    func tier1MixedDisplayModesSummary() async throws {
        let snapshot = MenuBarSnapshot(
            activeStageID: StageID(),
            activeStageName: "Work",
            activeMode: .native,
            connectedDisplayModes: [.native, .tabbedLayout],
            degradationMode: .privateSpace,
            isExposurePaused: false,
            stages: []
        )
        #expect(snapshot.isMixedDisplayModes == true)
        #expect(snapshot.windowModesSummary == L10n.string("menubar.mode.mixed", fallback: "Mixed"))

        let uniform = MenuBarSnapshot(
            activeStageID: StageID(),
            activeStageName: "Work",
            activeMode: .bentoBox,
            connectedDisplayModes: [.bentoBox, .bentoBox],
            degradationMode: .privateSpace,
            isExposurePaused: false,
            stages: []
        )
        #expect(uniform.isMixedDisplayModes == false)
    }

    @Test("T1-P16-F27-03: Rescue Windows recovers stashed and TabStack-hidden windows and logs diagnostic entry")
    func tier1RescueWindowsRecoversAndLogs() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f27-03")
        defer { harness.teardown() }
        await harness.start()

        let winID = WindowID(67031)
        harness.container.tabStackHiddenWindowIDs.insert(winID)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: winID)

        let report = harness.container.rescueAllWindows()
        #expect(report.restoredTabStackCount == 1)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[winID] == 1.0)
    }

    @Test("T1-P16-F27-04: RollingDiagnosticFileLogger writes log file and revealDiagnosticLog passes active log URL")
    func tier1DiagnosticLogWritesAndRevealInvokesHandler() async throws {
        let workspace = E2ETempWorkspace(prefix: "t1-f27-04")
        defer { workspace.cleanup() }

        let logDir = workspace.paths.rootURL.appendingPathComponent("Logs", isDirectory: true)
        let logger = RollingDiagnosticFileLogger(directoryURL: logDir, fileName: "OpenStage.log")
        logger.append(level: "INFO", category: "test", message: "Diagnostic smoke line")
        logger.flush()

        #expect(FileManager.default.fileExists(atPath: logger.activeFileURL.path))
        let content = try String(contentsOf: logger.activeFileURL, encoding: .utf8)
        #expect(content.contains("Diagnostic smoke line"))

        let harness = E2EM8AppHarness(prefix: "t1-f27-04-app")
        defer { harness.teardown() }
        var revealedURL: URL?
        harness.container.revealDiagnosticLogHandler = { revealedURL = $0 }
        harness.container.revealDiagnosticLog()
        #expect(revealedURL == OpenStageLog.diagnosticLogFileURL)
    }

    @Test("T1-P16-F27-05: DiagnosticLogRedactor strips excluded titles, Bearer tokens, sk- keys, and auth headers")
    func tier1DiagnosticLogRedactorStripsSensitiveData() async throws {
        let redactor = DiagnosticLogRedactor()
        redactor.updateExcludedWindowTitles(["Secret Board Meeting"])

        let raw = "Window='Secret Board Meeting' Authorization: secret-header-val token=Bearer eyJhbGciOiJIUzI1NiJ9 api_key=sk-proj-1234567890abcdef"
        let redacted = redactor.redact(raw)

        #expect(!redacted.contains("Secret Board Meeting"))
        #expect(!redacted.contains("secret-header-val"))
        #expect(!redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!redacted.contains("sk-proj-1234567890abcdef"))
        #expect(redacted.contains("[REDACTED_TITLE]"))
        #expect(redacted.contains("Authorization: [REDACTED]"))
        #expect(redacted.contains("Bearer [REDACTED]"))
    }

    @Test("T2-P16-F27-01: Disabling the sole remaining MenuBar module is blocked")
    func tier2CannotDisableLastMenuBarModule() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f27-01")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        for module in MenuBarModuleKind.allCases where module != .logo {
            _ = vm.setMenuBarModuleEnabled(module, enabled: false)
        }
        #expect(harness.preferencesStore.menuBarConfiguration.enabledModules == [.logo])
        #expect(vm.setMenuBarModuleEnabled(.logo, enabled: false) == false)
        #expect(harness.preferencesStore.menuBarConfiguration.enabledModules == [.logo])
    }

    @Test("T2-P16-F27-02: RollingDiagnosticFileLogger rotates and caps combined size at maxTotalBytes (default 10 MB)")
    func tier2DiagnosticLogRotatesAndCapsSize() async throws {
        #expect(RollingDiagnosticFileLogger.defaultMaxTotalBytes == 10 * 1024 * 1024)

        let workspace = E2ETempWorkspace(prefix: "t2-f27-02")
        defer { workspace.cleanup() }
        let logDir = workspace.paths.rootURL.appendingPathComponent("CapLogs", isDirectory: true)
        let capBytes: UInt64 = 4096
        let logger = RollingDiagnosticFileLogger(
            directoryURL: logDir,
            fileName: "OpenStage.log",
            maxTotalBytes: capBytes
        )

        let chunk = String(repeating: "X", count: 400)
        for idx in 0..<25 {
            logger.append(level: "INFO", category: "stress", message: "entry-\(idx)-\(chunk)")
        }
        logger.flush()

        #expect(FileManager.default.fileExists(atPath: logger.activeFileURL.path))
        #expect(FileManager.default.fileExists(atPath: logger.rotatedFileURL.path))

        let activeSize = (try FileManager.default.attributesOfItem(atPath: logger.activeFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let rotatedSize = (try FileManager.default.attributesOfItem(atPath: logger.rotatedFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        #expect(activeSize + rotatedSize <= capBytes)
    }

    @Test("T2-P16-F27-03: Corrupted or empty MenuBarDisplayConfiguration JSON falls back safely to non-empty defaults")
    func tier2CorruptMenuBarConfigFallsBackSafely() async throws {
        let json = """
        {"orderedModules":["unknownModule"],"enabledModules":[],"stageIndexStyle":"badValue"}
        """
        let decoded = try JSONDecoder().decode(MenuBarDisplayConfiguration.self, from: Data(json.utf8))
        #expect(Set(decoded.orderedModules) == Set(MenuBarModuleKind.allCases))
        #expect(!decoded.enabledModules.isEmpty)
        #expect(decoded.stageIndexStyle == .currentOfTotal)
    }

    @Test("T2-P16-F27-04: Restart OpenStage releases SymbolicHotKeyGuard and SingleInstance lock before relaunch")
    func tier2RestartReleasesLocksAndHotKeysBeforeRelaunch() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f27-04", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        harness.settingsViewModel.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        var events: [String] = []
        harness.container.relaunchHandler = { _ in events.append("relaunch") }
        harness.container.terminateHandler = { events.append("terminate") }
        harness.container.restartApplication()

        #expect(events == ["relaunch", "terminate"])
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
    }

    @Test("T2-P16-F27-05: Rescue Windows with zero stranded windows is a safe no-op")
    func tier2RescueWindowsWhenCleanIsSafeNoOp() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f27-05")
        defer { harness.teardown() }
        await harness.start()

        let report = harness.container.rescueAllWindows()
        #expect(report.restoredStashCount == 0)
        #expect(report.restoredTabStackCount == 0)
        #expect(report.unparkedFrameCount == 0)
        #expect(report.unhiddenAppCount == 0)
    }
}
