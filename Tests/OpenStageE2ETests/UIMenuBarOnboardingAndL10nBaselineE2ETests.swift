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
import SwiftUI
import Testing

@Suite("Phase 1 UI, MenuBar, Onboarding, Settings & L10n Baseline E2E Tests (Features #11-#15)", .serialized)
@MainActor
struct UIMenuBarOnboardingAndL10nBaselineE2ETests {

    // MARK: - Helpers

    private static func extractPrintfSpecifiers(from string: String) -> [String] {
        // Match escaped literal `%%` first so `%%` is tracked distinctly from `%` and never misparsed as a format specifier
        // (e.g. `"100%%d"` -> `["%%"]`), and omit `' '` from flags so prose percentages like `"100% done"` do not match `"% d"`.
        let pattern = #"%%|%(?:\d+\$)?[-+0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDuUxXoOfeEgGcCsSp]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.matches(in: string, range: range).compactMap { match in
            Range(match.range, in: string).map { String(string[$0]) }
        }
        .sorted()
    }

    // MARK: - Tier 1: Functional Baseline (T1-UI-01..06)

    @Test("T1-UI-01: SystemGlassView supports .regular/.clear/.hud style, tintColor, and cornerRadius mutations across LiquidGlassPanel")
    func systemGlassViewStyleTintAndCornerRadiusUpdates() {
        let glass = SystemGlassView(
            frame: NSRect(x: 0, y: 0, width: 260, height: 180),
            style: .regular,
            cornerRadius: 16,
            tintColor: .systemBlue,
            forceVisualEffectFallback: true
        )
        #expect(glass.activeBackend == .visualEffect)
        #expect(glass.glassStyle == .regular)
        #expect(glass.cornerRadius == 16)

        glass.glassStyle = .clear
        glass.cornerRadius = 24
        glass.tintColor = .systemPurple
        #expect(glass.glassStyle == .clear)
        #expect(glass.cornerRadius == 24)
        #expect(glass.tintColor == .systemPurple)
        #expect((glass.underlyingEffectView as? NSVisualEffectView)?.material == .underWindowBackground)

        glass.glassStyle = .hud
        #expect((glass.underlyingEffectView as? NSVisualEffectView)?.material == .hudWindow)

        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 220),
            cornerRadius: 20,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        #expect(panel.glassView.glassStyle == .hud)
        #expect(panel.glassView.cornerRadius == 20)
        #expect(panel.glassView.tintColor == nil)

        panel.glassView.glassStyle = .regular
        panel.glassView.tintColor = .systemTeal
        panel.glassView.cornerRadius = 14
        #expect(panel.glassView.glassStyle == .regular)
        #expect(panel.glassView.tintColor == .systemTeal)
        #expect(panel.glassView.cornerRadius == 14)
        #expect((panel.glassView.underlyingEffectView as? NSVisualEffectView)?.material == .popover)
        panel.close()
    }

    @Test("T1-UI-02: OnboardingViewModel.testBrowserAutomation handles all 4 TCC statuses, resetPermissionAndReopen, and title refresh")
    func onboardingAutomationTestResetAndLanguageTitleRefresh() async {
        let harness = E2EM8AppHarness(
            prefix: "t1ui02",
            axGranted: false,
            screenRecordingGranted: false,
            automationStatus: .targetNotRunning,
            onboardingCompleted: false
        )
        defer { harness.teardown() }
        await harness.start()

        let onboarding = harness.onboardingViewModel
        let controller = harness.onboardingWindowController
        let window = controller.show(step: .automation)

        // Test all 4 automation feedback states
        let statusExpectations: [(TCCPermissionStatus, Bool)] = [
            (.targetNotRunning, false),
            (.notDetermined, false),
            (.denied, false),
            (.granted, true)
        ]
        for (status, expectedSuccess) in statusExpectations {
            harness.tccChecker.setAutomationStatus(status)
            let returned = await onboarding.testBrowserAutomation()
            #expect(returned == status)
            #expect(onboarding.isTestingAutomation == false)
            #expect(onboarding.automationFeedbackIsSuccess == expectedSuccess)
            #expect(!(onboarding.automationFeedbackMessage ?? "").isEmpty)
        }

        // Accessibility recovery state visibility through OnboardingViewModel
        harness.tccChecker.setAXGranted(true)
        await onboarding.refreshPermissions()
        #expect(onboarding.recoveryState == .healthy)

        // resetPermissionAndReopen(.automation) triggers reset & refresh
        await onboarding.resetPermissionAndReopen(.automation)
        #expect(harness.tccChecker.state.automationCheckCount >= 5)

        // Language switch refreshes window title cleanly
        onboarding.selectedLanguage = .english
        controller.refreshWindowTitle(language: .english)
        let enTitle = window.title
        onboarding.selectedLanguage = .simplifiedChinese
        controller.refreshWindowTitle(language: .simplifiedChinese)
        let zhTitle = window.title
        #expect(!enTitle.isEmpty && !zhTitle.isEmpty)
        #expect(enTitle != zhTitle)
        #expect(enTitle.contains("OpenStage") && zhTitle.contains("OpenStage"))
    }

    @Test("T1-UI-03: SettingsViewModel manages monitor overrides, workspaces, shortcuts/gestures, regex validation, and resetAllSettings")
    func settingsViewModelOverridesWorkspacesShortcutsAndReset() async throws {
        let harness = E2EM8AppHarness(prefix: "t1ui03")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let displayKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)

        #expect(vm.isValidRegexPattern("^Xcode.*Main$") == true)
        #expect(vm.isValidRegexPattern("") == true)

        let customSpacing = DisplaySpacingRule(outerInsets: .uniform(12), innerGap: 16)
        vm.setDisplaySpacingOverride(customSpacing, forStableKey: displayKey)
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: displayKey) == customSpacing)

        vm.setDisplayModeOverride(.bentoBox, forStableKey: displayKey)
        #expect(harness.preferencesStore.displayModeOverrides[displayKey] == .bentoBox)

        let captured = try #require(await vm.captureWorkspace(name: "BaseSpace"))
        vm.renameWorkspace(id: captured.id, to: "RenamedSpace")
        #expect(harness.container.savedSetupLibrary.setup(id: captured.id)?.name == "RenamedSpace")
        vm.updateWorkspaceMissingDisplayPolicy(id: captured.id, policy: .holdInDisplayHoldingStage)
        #expect(harness.container.savedSetupLibrary.setup(id: captured.id)?.missingDisplayPolicy == .holdInDisplayHoldingStage)

        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_M), modifiers: [.command, .option, .control])
        vm.setShortcutBinding(customCombo, for: .retileStage)
        #expect(harness.container.hotkeyRouter.currentPreset.binding(for: .retileStage)?.combo == customCombo)

        vm.setShortcutBinding(nil, for: .retileStage)
        #expect(harness.container.hotkeyRouter.currentPreset.binding(for: .retileStage)?.combo == nil)
        #expect(harness.container.hotkeyRouter.currentPreset.binding(for: .retileStage)?.isEnabled == false)
        #expect(vm.activeShortcutPreset.binding(for: .retileStage)?.combo == nil)
        #expect(harness.container.hotkeyRouter.routeCombo(customCombo) == nil)

        // SettingsViewModel.searchText filtering across English and Simplified Chinese panel metadata
        vm.searchText = "Snap"
        #expect(vm.searchText == "Snap")
        let l10nDirs = harness.localizationSearchDirectories
        let matchedEnPanels = SettingsPanelID.allCases.filter { panel in
            panel.title(language: .english, searchDirectories: l10nDirs).localizedCaseInsensitiveContains(vm.searchText)
                || panel.rawValue.localizedCaseInsensitiveContains(vm.searchText)
        }
        #expect(matchedEnPanels == [.snapWheel])
        let hosting = NSHostingView(rootView: SettingsView(viewModel: vm, forceVisualEffectFallback: true))
        hosting.frame = NSRect(x: 0, y: 0, width: 920, height: 640)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)
        vm.searchText = ""

        vm.setGestureBinding(gesture: .fourFingerTap, action: .showSnapWheel, isEnabled: true)
        #expect(vm.isTrackpadGestureSnapWheelEnabled(.fourFingerTap) == true)

        vm.selectAIProvider(.openAI)
        vm.saveAIAPIKey("sk-preserve-on-reset")
        #expect(vm.hasStoredAPIKey == true)

        // resetAllSettings resets preferences & overrides while preserving Keychain secret
        vm.resetAllSettings()
        #expect(harness.preferencesStore.displayModeOverrides.isEmpty)
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: displayKey) == nil)
        #expect(try harness.byoAITransport.loadAPIKey(for: .openAI) == "sk-preserve-on-reset")
    }

    @Test("T1-UI-04: MenuBarManager drives window focus submenu, Move-to-Stage submenu, layout modes, and exposure/degradation warnings")
    func menuBarManagerSubmenusModesAndWarnings() async throws {
        let w1 = WindowID(5101)
        let w2 = WindowID(5102)
        let t1 = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: 910, appName: "Safari", title: "Docs", isFocused: true)
        let t2 = E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: 911, appName: "Notes", title: "Plan")

        let monitor = E2ELayoutFixtures.makeMonitor()
        let workspace = E2ETempWorkspace(prefix: "t1ui04")
        defer { workspace.cleanup() }

        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: .alphaOnly,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
        let nativeCoord = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)
        let exposure = E2EFakeDesktopExposureProvider()
        let tracker = E2EFakeWindowTracker(windows: [t1, t2], focusedWindowID: w1)
        let applier = E2EGatedWindowFrameApplier()
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeCoord,
            desktopExposure: exposure,
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal
        )
        defer { stageManager.shutdownCleanly() }

        try await stageManager.bootstrap()
        let stage1 = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(w1, toStageID: stage1.id)
        try await stageManager.assignWindow(w2, toStageID: stage1.id)
        let stage2 = try await stageManager.createStage(name: "Second", switchToNewStage: false)

        // Trigger degradation by switching stages under .alphaOnly
        _ = try await stageManager.switchToStage(stage2.id, reason: .userAction)
        _ = try await stageManager.switchToStage(stage1.id, reason: .userAction)

        let fakeStatusItem = E2EFakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: stageManager,
            windowTracker: tracker,
            windowAccessibility: applier,
            desktopExposure: exposure,
            statusItem: fakeStatusItem
        )
        defer { menuBar.teardown() }

        fakeStatusItem.simulateMenuOpen()
        #expect(menuBar.snapshot.degradationMode == .alphaOffscreenHide)
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.statusWarning.rawValue) != nil)

        let previousLanguage = L10n.activeLanguageOverride
        L10n.activeLanguageOverride = .english
        defer { L10n.activeLanguageOverride = previousLanguage }

        // Exposure active surfaces paused warning
        exposure.setActiveState(.missionControl)
        menuBar.refresh()
        #expect(menuBar.snapshot.isExposurePaused == true)
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.statusWarning.rawValue)?.title.contains("Paused") == true)

        L10n.activeLanguageOverride = .simplifiedChinese
        menuBar.refresh()
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.statusWarning.rawValue)?.title.contains("已暂停") == true)

        L10n.activeLanguageOverride = .english
        exposure.setActiveState(.none)
        menuBar.refresh()

        // Layout mode switching via MenuBarManager
        menuBar.triggerSetMode(.bentoBox)
        #expect(stageManager.activeStage?.mode == .bentoBox)

        // Focus window item & Move to Stage submenu item inside Stage 1's submenu
        let stageItems = fakeStatusItem.menuItems(withTag: MenuBarManager.MenuItemTag.stage.rawValue)
        let stage1Item = try #require(stageItems.first)
        let windowSubmenu = try #require(stage1Item.submenu)
        let w2MenuItem = try #require(windowSubmenu.items.first { ($0.representedObject as? WindowID) == w2 })
        #expect(fakeStatusItem.performAction(on: w2MenuItem) == true)
        let focusDeadline = ContinuousClock().now + .seconds(2)
        while ContinuousClock().now < focusDeadline && !applier.focusedWindows.contains(w2) {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(applier.focusedWindows.contains(w2))

        // P0-5: Window row no longer attaches a direct submenu (which swallowed direct focus clicks);
        // Move-to-Stage is a dedicated submenu row inside Stage 1's window submenu.
        #expect(w2MenuItem.submenu == nil)
        let moveRootItem = try #require(windowSubmenu.items.first { $0.submenu != nil })
        let moveMenu = try #require(moveRootItem.submenu)
        let w2MoveItem = try #require(moveMenu.items.first { $0.title == w2MenuItem.title })
        let moveDestSubmenu = try #require(w2MoveItem.submenu)
        let moveTargetItem = try #require(moveDestSubmenu.items.first)
        #expect(fakeStatusItem.performAction(on: moveTargetItem) == true)
        let moveDeadline = ContinuousClock().now + .seconds(2)
        while ContinuousClock().now < moveDeadline && stageManager.stageContaining(windowID: w2)?.id != stage2.id {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(stageManager.stageContaining(windowID: w2)?.id == stage2.id)
    }

    @Test("T1-UI-05: StagesBarController computes top/bottom/left/right panelFrame bounds and drives rename, mode change, and delete")
    func stagesBarGeometryAndStageMutations() async throws {
        let visible = CGRect(x: 0, y: 40, width: 1920, height: 1015)
        for edge in StagesBarEdge.allCases {
            let cfg = StagesBarConfiguration(edge: edge, panelWidth: 228, panelHeightRatio: 0.78, margin: 12)
            let rect = StagesBarController.panelFrame(for: visible, configuration: cfg, cardCount: 3)
            #expect(visible.contains(rect), "panelFrame outside visibleFrame for edge \(edge)")
            if edge.isHorizontal {
                #expect(rect.width > rect.height)
            } else {
                #expect(rect.height > rect.width)
            }
        }

        let monitor = E2ELayoutFixtures.makeMonitor(appKitVisibleFrame: visible)
        let workspace = E2ETempWorkspace(prefix: "t1ui05")
        defer { workspace.cleanup() }
        let bridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])))
        let journal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: bridge, journal: journal),
            spaceBridge: bridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: bridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let controller = StagesBarController(
            stageManager: stageManager,
            windowTracker: E2EFakeWindowTracker(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            configuration: StagesBarConfiguration(edge: .top),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        #expect(controller.viewModel.isHorizontal == true)
        await controller.viewModel.createStage()
        #expect(stageManager.stages.count == 2)

        let secondID = try #require(stageManager.stages.last?.id)
        controller.viewModel.renameStage(secondID, to: "设计工作台")
        controller.viewModel.setStageMode(secondID, mode: .bentoBox)
        #expect(stageManager.stage(for: secondID)?.name == "设计工作台")
        #expect(stageManager.stage(for: secondID)?.mode == .bentoBox)

        await controller.viewModel.deleteStage(secondID)
        #expect(stageManager.stages.count == 1)
    }

    @Test("T1-UI-06: Localizable.strings en & zh-Hans maintain identical printf specifiers and L10n runtime override switches cleanly")
    func localizationFormatSpecifierParityAndRuntimeOverride() throws {
        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))

        #expect(Set(enTable.keys) == Set(zhTable.keys))

        // Empirical self-checks on extractPrintfSpecifiers before scanning Localizable.strings
        #expect(Self.extractPrintfSpecifiers(from: "100% done") == Self.extractPrintfSpecifiers(from: "100% 完成"))
        #expect(Self.extractPrintfSpecifiers(from: "Save 50% space") == Self.extractPrintfSpecifiers(from: "节省 50% 空间"))
        #expect(Self.extractPrintfSpecifiers(from: "100%%") != Self.extractPrintfSpecifiers(from: "100%"))
        #expect(Self.extractPrintfSpecifiers(from: "100%% ready") != Self.extractPrintfSpecifiers(from: "100% ready"))
        #expect(Self.extractPrintfSpecifiers(from: "100%%d") == ["%%"])
        #expect(Self.extractPrintfSpecifiers(from: "Hello %1$@ (%2$d)") == Self.extractPrintfSpecifiers(from: "你好 %2$d (%1$@)"))
        #expect(Self.extractPrintfSpecifiers(from: "Count %d of %@") != Self.extractPrintfSpecifiers(from: "数量 %@"))

        for (key, enValue) in enTable {
            let zhValue = try #require(zhTable[key])
            #expect(
                Self.extractPrintfSpecifiers(from: enValue) == Self.extractPrintfSpecifiers(from: zhValue),
                "Printf format specifier mismatch for key '\(key)'"
            )
            #expect(!enValue.localizedCaseInsensitiveContains("paddle.com"))
            #expect(!zhValue.localizedCaseInsensitiveContains("paddle.com"))
        }

        let previousOverride = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousOverride }

        L10n.activeLanguageOverride = .english
        let enNav = L10n.string("settings.nav.stages", searchDirectories: [localizationsDir])
        L10n.activeLanguageOverride = .simplifiedChinese
        let zhNav = L10n.string("settings.nav.stages", searchDirectories: [localizationsDir])
        #expect(enNav == "Stages")
        #expect(zhNav == "Stages 工作台")
    }

    // MARK: - Tier 2: Boundary & Negative UI Cases (T2-UI-01..06)

    @Test("T2-UI-01: SystemGlassView handles zero and negative cornerRadius across default and visualEffect fallback without crashing")
    func systemGlassViewCornerRadiusBoundaries() {
        let combinations: [(cornerRadius: CGFloat, forceFallback: Bool)] = [
            (0, true),
            (-10, true),
            (0, false),
            (-10, false)
        ]

        for entry in combinations {
            let glass = SystemGlassView(
                frame: NSRect(x: 0, y: 0, width: 100, height: 100),
                style: entry.cornerRadius == 0 ? .regular : .clear,
                cornerRadius: entry.cornerRadius,
                forceVisualEffectFallback: entry.forceFallback
            )
            glass.setContentView(NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50)))
            #expect(glass.cornerRadius == entry.cornerRadius)
            #expect(glass.glassContentContainer != nil)
            if entry.forceFallback {
                #expect(glass.activeBackend == .visualEffect)
                let effectView = glass.underlyingEffectView as? NSVisualEffectView
                #expect(effectView != nil)
                if entry.cornerRadius == 0 {
                    #expect(effectView?.layer?.cornerRadius == 0)
                }
            }
        }
    }

    @Test("T2-UI-02: OnboardingViewModel clamps previousStep at .welcome, finishes at .quickSetup, and teardown is idempotent")
    func onboardingStepClampingAndTeardownIdempotency() async {
        let harness = E2EM8AppHarness(prefix: "t2ui02", axGranted: true, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.onboardingViewModel
        let controller = harness.onboardingWindowController

        vm.currentStep = .welcome
        vm.previousStep()
        #expect(vm.currentStep == .welcome)

        vm.currentStep = .quickSetup
        vm.nextStep()
        #expect(harness.preferencesStore.onboardingCompleted == true)

        _ = controller.show(step: .welcome)
        #expect(controller.isPresented == true)
        controller.teardown()
        controller.teardown()
        #expect(controller.isPresented == false)
        #expect(controller.window == nil)
    }

    @Test("T2-UI-03: SettingsViewModel rejects invalid regex, empty workspace rename, and nonexistent workspace restore")
    func settingsViewModelNegativeInputs() async throws {
        let harness = E2EM8AppHarness(prefix: "t2ui03")
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        #expect(vm.isValidRegexPattern("[unclosed(group") == false)

        let setup = try #require(await vm.captureWorkspace(name: "ValidSpace"))
        vm.renameWorkspace(id: setup.id, to: "   ")
        #expect(vm.errorMessage != nil)
        #expect(harness.container.savedSetupLibrary.setup(id: setup.id)?.name == "ValidSpace")

        await vm.restoreWorkspace(id: UUID())
        #expect(vm.errorMessage != nil)
    }

    @Test("T2-UI-04: MenuBarManager displays No Windows for empty stage, omits Move to Stage for single stage, and cleans up on teardown")
    func menuBarManagerEmptyStageSingleStageAndTeardown() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2ui04")
        defer { workspace.cleanup() }
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 5201, pid: 920, title: "Sole Window", isFocused: true)

        let bridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])))
        let journal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let tracker = E2EFakeWindowTracker(windows: [], focusedWindowID: nil)
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: bridge, journal: journal),
            spaceBridge: bridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: bridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let fakeStatusItem = E2EFakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: stageManager,
            windowTracker: tracker,
            windowAccessibility: E2EGatedWindowFrameApplier(),
            statusItem: fakeStatusItem
        )

        let previousLanguage = L10n.activeLanguageOverride
        L10n.activeLanguageOverride = .english
        defer { L10n.activeLanguageOverride = previousLanguage }

        fakeStatusItem.simulateMenuOpen()
        let stageMenuItem = try #require(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.stage.rawValue))
        #expect(stageMenuItem.submenu?.items.first?.title == "No Windows")

        L10n.activeLanguageOverride = .simplifiedChinese
        menuBar.refresh()
        let zhStageMenuItem = try #require(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.stage.rawValue))
        #expect(zhStageMenuItem.submenu?.items.first?.title == "暂无窗口")
        L10n.activeLanguageOverride = .english
        menuBar.refresh()

        tracker.setWindows([w1], focusedWindowID: w1.windowID, emitSnapshot: false)
        let soleStage = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(w1.windowID, toStageID: soleStage.id)
        menuBar.refresh()
        let updatedSubmenu = try #require(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.stage.rawValue)?.submenu)
        #expect(updatedSubmenu.items.first?.submenu == nil)

        menuBar.teardown()
        #expect(fakeStatusItem.isRemoved == true)
        #expect(fakeStatusItem.menu == nil)
    }

    @Test("T2-UI-05: StagesBarController blocks deleting the final stage, rejects blank rename, and clamps panelFrame on tiny displays")
    func stagesBarDeleteGuardBlankRenameAndTinyFrameClamp() async throws {
        let tinyVisible = CGRect(x: 10, y: 10, width: 180, height: 140)
        for edge in StagesBarEdge.allCases {
            let clamped = StagesBarController.panelFrame(
                for: tinyVisible,
                configuration: StagesBarConfiguration(edge: edge, panelWidth: 260, margin: 12),
                cardCount: 5
            )
            #expect(clamped.width <= tinyVisible.width)
            #expect(clamped.height <= tinyVisible.height)
            #expect(tinyVisible.contains(clamped))
        }

        let monitor = E2ELayoutFixtures.makeMonitor()
        let workspace = E2ETempWorkspace(prefix: "t2ui05")
        defer { workspace.cleanup() }
        let bridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])))
        let journal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: bridge, journal: journal),
            spaceBridge: bridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: bridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let controller = StagesBarController(
            stageManager: stageManager,
            windowTracker: E2EFakeWindowTracker(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let onlyStage = try #require(stageManager.stages.first)
        let originalName = onlyStage.name
        controller.viewModel.renameStage(onlyStage.id, to: "   \n\t  ")
        #expect(stageManager.stage(for: onlyStage.id)?.name == originalName)

        await controller.viewModel.deleteStage(onlyStage.id)
        #expect(stageManager.stages.count == 1)
    }

    @Test("T2-UI-06: CustomSymbolLoader loads all 6 SVGs and falls back cleanly to SF Symbol when SVG is absent")
    func customSymbolLoaderAllSixSVGsAndSFFallback() {
        let symbolsDir = E2EM8AppHarness.repositoryCustomSymbolsURL()
        let loader = CustomSymbolLoader(searchDirectories: [symbolsDir])

        let allSix = [
            "third_left",
            "third_center",
            "third_right",
            "two_thirds_left",
            "two_thirds_right",
            "center_two_thirds"
        ]
        for name in allSix {
            #expect(loader.resolveSVGURL(named: name) != nil)
            let img = loader.loadSymbol(named: name, pointSize: 16)
            #expect(img != nil)
            #expect(img?.isTemplate == true)
        }

        // Missing SVG falls back to SF Symbol cleanly
        #expect(loader.resolveSVGURL(named: "nonexistent_custom_svg") == nil)
        let fallbackImg = loader.loadSymbol(
            named: "nonexistent_custom_svg",
            fallbackSystemSymbol: "sparkles",
            pointSize: 14
        )
        #expect(fallbackImg != nil)
        #expect(fallbackImg?.isTemplate == true)

        // Both missing returns nil without crashing
        #expect(loader.loadSymbol(named: "nonexistent_svg_xyz", fallbackSystemSymbol: "nonexistent_sf_symbol_xyz") == nil)
    }
}
