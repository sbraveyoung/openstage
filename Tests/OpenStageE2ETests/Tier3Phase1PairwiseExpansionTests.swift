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

@Suite("Tier 3 Phase 1 Pairwise Combinatorial Expansion (13 Pairs)", .serialized)
@MainActor
struct Tier3Phase1PairwiseExpansionTests {

    private static func waitUntil(
        timeout: Duration = .seconds(5),
        interval: Duration = .milliseconds(15),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: interval)
        }
        return condition()
    }

    @Test("T3-E2E-PW-01 (#1 x #2): OpenStage coexistence contract accepts openstage:// while isolating sibling thirdparty.lock & rejecting thirdparty://")
    func pairFeature1AndFeature2Coexistence() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw01")
        defer { workspace.cleanup() }

        let legacyLock = DistributedSingleInstanceLock(
            lockURL: workspace.rootURL.appendingPathComponent("thirdparty.lock", isDirectory: false)
        )
        #expect(legacyLock.tryAcquire() == true)
        defer { legacyLock.release() }

        let harness = E2EM8AppHarness(prefix: "t3pw01-app", existingWorkspace: workspace)
        defer { harness.teardown() }
        await harness.start()

        let openLock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        #expect(openLock.tryAcquire() == true)
        openLock.release()

        #expect(harness.handleIncomingURL("openstage://settings/shortcuts") == true)
        #expect(harness.settingsViewModel.selectedPanel == .shortcuts)
        #expect(harness.handleIncomingURL("thirdparty://settings/general") == false)
        #expect(harness.settingsViewModel.selectedPanel == .shortcuts)
    }

    @Test("T3-E2E-PW-02 (#1 x #15): Info.plist TCC usage descriptions & Localizable.strings en/zh-Hans enforce OpenStage brand purity")
    func pairFeature1AndFeature15BrandPurityAcrossPlistAndL10n() async throws {
        let localizationsDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [localizationsDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [localizationsDir]))
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        for (k, v) in enTable {
            #expect(!v.localizedCaseInsensitiveContains("paddle.com"), "en[\(k)] leaked commercial marker")
        }
        for (k, v) in zhTable {
            #expect(!v.localizedCaseInsensitiveContains("paddle.com"), "zh[\(k)] leaked commercial marker")
        }

        try await E2EBundleArtifactLock.withExclusiveAccess {
            let infoPlistURL = E2EM8AppHarness.builtAppBundleURL().appendingPathComponent("Contents/Info.plist")
            let data = try Data(contentsOf: infoPlistURL)
            let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            for key in ["NSAccessibilityUsageDescription", "NSScreenCaptureUsageDescription", "NSAppleEventsUsageDescription"] {
                let desc = try #require(plist[key] as? String)
                #expect(desc.contains("OpenStage"))
                #expect(!desc.localizedCaseInsensitiveContains("paddle.com"))
            }
        }
    }

    @Test("T3-E2E-PW-03 (#2 x #13): SingleInstanceCoordinator delivers all 14 openstage://settings/<panel> + backup routes to Settings")
    func pairFeature2AndFeature13AllSettingsAndBackupRoutes() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw03")
        defer { harness.teardown() }
        await harness.start()

        let router = URLSchemeRouter()
        let resolvedSocket = harness.workspace.resolvedSingleInstanceSocketURL(
            preferred: harness.paths.singleInstanceSocketURL
        )
        let lockA = DistributedSingleInstanceLock(lockURL: harness.paths.singleInstanceLockURL)
        let lockB = DistributedSingleInstanceLock(lockURL: harness.paths.singleInstanceLockURL)
        let transportA = E2ESandboxAwareSingleInstanceTransport(socketURL: resolvedSocket)
        let transportB = E2ESandboxAwareSingleInstanceTransport(socketURL: resolvedSocket, fallbackTarget: transportA)
        let primary = SingleInstanceCoordinator(lock: lockA, transport: transportA, currentPID: { 9301 })
        let secondary = SingleInstanceCoordinator(lock: lockB, transport: transportB, currentPID: { 9302 })
        defer {
            secondary.release()
            primary.release()
        }

        let deliveredURLs = OSAllocatedUnfairLock<[URL]>(initialState: [])
        #expect(try primary.acquireOrForward { msg in
            if case let .openURL(url) = msg {
                deliveredURLs.withLock { $0.append(url) }
                Task { @MainActor in
                    _ = harness.container.handleIncomingURL(url)
                }
            }
        } == .primary)

        for routeCase in SettingsPanelRoute.allCases {
            let url = try #require(URL(string: "openstage://settings/\(routeCase.rawValue)"))
            let expectedRoute = try router.parse(url)
            let expectedPanel = AppContainer.mapSettingsPanelRoute(routeCase)
            #expect(try secondary.acquireOrForward(launchURL: url) == .secondaryHandledByExistingInstance)
            let applied = await Self.waitUntil {
                harness.container.lastHandledRoute == expectedRoute
                    && harness.settingsViewModel.selectedPanel == expectedPanel
            }
            #expect(applied == true, "SingleInstanceCoordinator failed to route \(url.absoluteString)")
        }

        #expect(deliveredURLs.withLock { $0.count } == 15)

        let exportURL = try #require(URL(string: "openstage://backup/export"))
        #expect(try secondary.acquireOrForward(launchURL: exportURL) == .secondaryHandledByExistingInstance)
        let backupURL = harness.paths.rootURL.appendingPathComponent("OpenStage-Backup.json")
        let exported = await Self.waitUntil {
            FileManager.default.fileExists(atPath: backupURL.path)
        }
        #expect(exported == true)

        // Mutate setting after export, then restore via openstage://backup/import over SingleInstanceCoordinator.
        harness.settingsViewModel.setDefaultWindowMode(.bentoBox)
        #expect(harness.preferencesStore.defaultWindowMode == .bentoBox)

        let encodedPath = try #require(backupURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let importURL = try #require(URL(string: "openstage://backup/import?path=\(encodedPath)"))
        let expectedImportRoute = try router.parse(importURL)
        #expect(try secondary.acquireOrForward(launchURL: importURL) == .secondaryHandledByExistingInstance)
        let imported = await Self.waitUntil {
            harness.container.lastHandledRoute == expectedImportRoute
                && harness.preferencesStore.defaultWindowMode == .native
        }
        #expect(imported == true)
    }

    @Test("T3-E2E-PW-07 (#7 x #14): StagesBarController create/rename/mode/delete mutations sync identically to MenuBarManager")
    func pairFeature7AndFeature14StagesBarToMenuBarSync() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw07")
        defer { harness.teardown() }
        await harness.start()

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

        let stagesBar = harness.container.stagesBarController
        await stagesBar.viewModel.createStage()
        let createdID = try #require(harness.container.stageManager.stages.last?.id)

        stagesBar.viewModel.renameStage(createdID, to: "Studio Sync")
        stagesBar.viewModel.setStageMode(createdID, mode: .tabbedLayout)

        menuBar.refresh()
        #expect(menuBar.snapshot.stages.count == 2)
        #expect(menuBar.snapshot.activeStageID == createdID)
        #expect(menuBar.snapshot.activeStageName == "Studio Sync")
        #expect(menuBar.snapshot.activeMode == .tabbedLayout)
        #expect(fakeStatus.buttonTitle.contains("Studio Sync"))

        await stagesBar.viewModel.deleteStage(createdID)
        menuBar.refresh()
        #expect(menuBar.snapshot.stages.count == 1)
    }

    @Test("T3-E2E-PW-10 (#8 x #13): SnapWheelEditorViewModel edits propagate to SnapWheelController and survive SettingsBackup round-trip")
    func pairFeature8AndFeature13SnapWheelEditorAndBackup() async throws {
        let src = E2EM8AppHarness(prefix: "t3pw10-src")
        defer { src.teardown() }
        await src.start()

        let editor = src.settingsViewModel.snapWheelEditorViewModel
        let targetSectorID = try #require(editor.draft.sectors.first?.id)
        editor.updateSector(id: targetSectorID, label: "Center Max", action: .snapZone(.almostMaximize))
        editor.setRadii(inner: 88, outer: 184)
        editor.setAntiMisfireDwell(135)
        editor.setEnableHaptics(false)
        try editor.save()

        let monitor = try #require(src.container.monitorManager.connectedMonitors().first)
        #expect(src.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 500, y: 500), monitor: monitor) == true)
        #expect(src.container.snapWheelController.viewModel.configuration.innerRingRadius == 88)
        #expect(src.container.snapWheelController.viewModel.configuration.outerRingRadius == 184)
        src.container.snapWheelController.dismiss()

        let backupURL = src.workspace.rootURL.appendingPathComponent("snapwheel-pair.openstagebackup")
        _ = try src.backupCoordinator.exportBackup(to: backupURL)

        let dst = E2EM8AppHarness(prefix: "t3pw10-dst")
        defer { dst.teardown() }
        await dst.start()
        _ = try dst.backupCoordinator.importBackup(from: backupURL)

        #expect(dst.container.snapWheelConfigStore.configuration.innerRingRadius == 88)
        #expect(dst.container.snapWheelConfigStore.configuration.outerRingRadius == 184)
        #expect(dst.container.snapWheelConfigStore.configuration.antiMisfireDwellMilliseconds == 135)
        #expect(dst.container.snapWheelConfigStore.configuration.enableHaptics == false)
        #expect(dst.container.snapWheelConfigStore.configuration.sectors.first?.label == "Center Max")
    }

    @Test("T3-E2E-PW-11 (#9 x #10): Switcher interactive CJK search pairs cleanly with HotkeyRouter SymbolicHotKeyGuard suppression")
    func pairFeature9AndFeature10SwitcherAndHotkeyRouter() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 6101, pid: 810, appName: "备忘录", title: "项目规划", displayStableKey: monitor.stableKey, isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 6102, pid: 811, appName: "Safari", title: "Swift Docs", displayStableKey: monitor.stableKey
        )
        let m5 = E2EM5Harness(
            prefix: "t3pw11",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { m5.teardown() }
        try await m5.stageManager.bootstrap()

        let driver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let fakeTap = E2EFakeEventTapManager()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: m5.actionDispatcher
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }
        #expect(driver.currentState(.commandTabForward) == false)

        let tapDisp = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command], timestamp: 1.0)
        )
        #expect(tapDisp == .consume)
        #expect(m5.actionDispatcher.dispatchedActions == [.showSwitcher])

        #expect(m5.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(m5.switcherInputMonitor.emitKeyDown(.character("规")) == true)
        #expect(m5.switcherController.searchQuery == "规")
        #expect(m5.switcherController.flattenedItems.map(\.windowID) == [w1.windowID])

        _ = await m5.switcherController.commitSelection()
        #expect(m5.switcherController.isShowing == false)

        // Verify real CJK IME hasMarkedText() protection through LiveSwitcherInputMonitor on SwitcherPanel
        let imePanel = SwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
            cornerRadius: 16,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        imePanel.isReleasedWhenClosed = false
        defer { imePanel.close() }
        imePanel.allowsKeyFocus = true
        let searchTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        imePanel.setGlassContent(searchTextView)
        #expect(imePanel.makeFirstResponder(searchTextView) == true)
        #expect(LiveSwitcherInputMonitor.activeSwitcherSearchTextView(in: imePanel) === searchTextView)

        searchTextView.setMarkedText(
            "gui",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(searchTextView.hasMarkedText() == true)

        let escEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: imePanel.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: UInt16(kVK_Escape)
            )
        )
        let returnEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: imePanel.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: UInt16(kVK_Return)
            )
        )

        var interceptedEvents: [SwitcherKeyEvent] = []
        let onKeyDown: @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool = { event, _ in
            interceptedEvents.append(event)
            return true
        }

        // While IME marked text is active, Escape and Return must pass through to NSTextView unmodified.
        #expect(LiveSwitcherInputMonitor.processLocalEvent(escEvent, keyWindow: imePanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) != nil)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(returnEvent, keyWindow: imePanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) != nil)
        #expect(interceptedEvents.isEmpty)

        // Once composition unmarks, Escape is intercepted normally.
        searchTextView.unmarkText()
        #expect(searchTextView.hasMarkedText() == false)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(escEvent, keyWindow: imePanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(interceptedEvents == [.escape])
    }

    @Test("T3-E2E-PW-12 (#9 x #13): AIStagingViewModel @mention + execution + undo syncs with SettingsViewModel & StageManager")
    func pairFeature9AndFeature13AIStagingAndSettings() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 6201, pid: 820, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs",
            displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true
        )
        let m7 = E2EM7Harness(
            prefix: "t3pw12",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { m7.teardown() }
        try await m7.bootstrap()

        try m7.byoTransport.saveAPIKey("sk-pw12-key", for: .openAI)
        let vm = m7.panelController.viewModel
        vm.updatePromptText("Move @Sa", cursorUTF16Offset: "Move @Sa".utf16.count)
        let safariSuggestion = try #require(vm.mentionSuggestions.first { $0.insertText.contains("Safari") })
        vm.insertMentionSuggestion(safariSuggestion)
        vm.saveCustomPrompt(name: "PW12 Custom")
        #expect(m7.promptLibrary.allPrompts().contains { $0.name == "PW12 Custom" })

        let planJSON: [String: Any] = [
            "id": "chatcmpl-pw12",
            "choices": [[
                "message": [
                    "role": "assistant",
                    "content": #"{"summary":"Create AI Stage","actions":[{"type":"createStage","name":"AI Focus","mode":"bentoBox","switchToStage":true}],"warnings":[]}"#
                ]
            ]]
        ]
        try m7.httpTransport.enqueueResponse(statusCode: 200, jsonObject: planJSON)

        _ = await vm.submitPrompt()
        _ = await vm.confirmPlan()
        #expect(m7.stageManager.stages.contains { $0.name == "AI Focus" })

        _ = await vm.undoLastExecution()
        #expect(!m7.stageManager.stages.contains { $0.name == "AI Focus" })
    }

    @Test("T3-E2E-PW-13 (#10 x #13): SettingsViewModel.setRecordingShortcut suspends HotkeyRouter while KeyRecorderNSView checks preset & Cmd+Space conflicts")
    func pairFeature10AndFeature13SettingsRecordingAndKeyRecorder() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw13", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let recorder = KeyRecorderNSView(forceVisualEffectFallback: true)
        recorder.onRecordingStateChanged = { isRecording in
            vm.setRecordingShortcut(isRecording)
        }
        recorder.onConflictCheck = { combo in
            harness.container.hotkeyRouter.conflictDescription(for: combo, excluding: .retileStage)
        }
        recorder.onCommit = { combo in
            vm.setShortcutBinding(combo, for: .retileStage)
        }

        #expect(harness.container.hotkeyRouter.isRecordingShortcut == false)
        recorder.beginRecording()
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == true)
        #expect(harness.carbonHotKeyManager.registrations.isEmpty)

        // 1. Preset-binding conflict against another enabled ShortcutAction
        let otherBinding = try #require(
            harness.container.hotkeyRouter.currentPreset.bindings.first {
                $0.isEnabled && $0.action != .retileStage && $0.combo != nil
            }
        )
        let otherCombo = try #require(otherBinding.combo)
        let presetConflictOutcome = recorder.processKeyInput(keyCode: otherCombo.keyCode, modifiers: otherCombo.modifiers)
        if case let .rejectedConflict(message) = presetConflictOutcome {
            #expect(message.contains(otherBinding.action.displayTitle))
        } else {
            Issue.record("Expected preset-binding conflict rejection, got \(presetConflictOutcome)")
        }
        #expect(recorder.isRecording == true)
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == true)

        // 2. macOS Spotlight Cmd+Space conflict
        let spotlightOutcome = recorder.processKeyInput(keyCode: UInt16(kVK_Space), modifiers: [.command])
        if case let .rejectedConflict(message) = spotlightOutcome {
            #expect(message.localizedCaseInsensitiveContains("Spotlight"))
        } else {
            Issue.record("Expected Spotlight conflict rejection, got \(spotlightOutcome)")
        }

        let validCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .option, .control])
        let commitOutcome = recorder.processKeyInput(keyCode: validCombo.keyCode, modifiers: validCombo.modifiers)
        #expect(commitOutcome == .committed(validCombo))
        #expect(harness.container.hotkeyRouter.isRecordingShortcut == false)
        #expect(harness.container.hotkeyRouter.currentPreset.binding(for: .retileStage)?.combo == validCombo)
        #expect(harness.carbonHotKeyManager.registrations.values.contains(validCombo))
    }

    @Test("T3-E2E-PW-14 (#10 x #14): Option+1..9 hotkey routing switches stages in parity with MenuBarManager & StagesBar")
    func pairFeature10AndFeature14OptionDigitStageSwitch() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw14", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage Two", switchToNewStage: false)
        let stage3 = try await harness.container.stageManager.createStage(name: "Stage Three", switchToNewStage: false)
        #expect(harness.container.stageManager.activeStageID == stage1.id)

        let fakeStatus = E2EFakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            windowAccessibility: harness.container.windowAccessibility,
            desktopExposure: harness.container.desktopExposureMonitor,
            statusItem: fakeStatus
        )
        defer { menuBar.teardown() }

        // Route Option+3 through EventTap -> HotkeyRouter -> optionStageDigitHandler
        let disp = harness.eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_3), modifiers: [.option], timestamp: 1.0)
        )
        #expect(disp == .consume)

        let switchedTo3 = await Self.waitUntil {
            harness.container.stageManager.activeStageID == stage3.id
        }
        #expect(switchedTo3 == true)

        menuBar.refresh()
        #expect(menuBar.snapshot.activeStageID == stage3.id)
        #expect(harness.container.stagesBarController.cards.first(where: { $0.id == stage3.id })?.isActive == true)

        _ = await menuBar.triggerSwitchStage(stage2.id)
        #expect(harness.container.stagesBarController.cards.first(where: { $0.id == stage2.id })?.isActive == true)
    }

    @Test("T3-E2E-PW-16 (#12 x #15): OnboardingWindowController language toggle updates title, all 5 step labels, and PreferencesStore")
    func pairFeature12AndFeature15OnboardingLanguageToggle() async {
        let harness = E2EM8AppHarness(prefix: "t3pw16", onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboarding = harness.onboardingViewModel
        let controller = harness.onboardingWindowController
        let window = controller.show(step: .welcome)
        let l10nDirs = harness.localizationSearchDirectories

        onboarding.selectedLanguage = .english
        #expect(harness.preferencesStore.languageOverride == .english)
        #expect(window.title == L10n.string("onboarding.title", language: .english, searchDirectories: l10nDirs))

        onboarding.selectedLanguage = .simplifiedChinese
        #expect(harness.preferencesStore.languageOverride == .simplifiedChinese)
        #expect(window.title == L10n.string("onboarding.title", language: .simplifiedChinese, searchDirectories: l10nDirs))

        for step in OnboardingStep.allCases {
            let enTitle = L10n.string(step.titleLocalizationKey, language: .english, searchDirectories: l10nDirs)
            let zhTitle = L10n.string(step.titleLocalizationKey, language: .simplifiedChinese, searchDirectories: l10nDirs)
            #expect(enTitle != step.titleLocalizationKey)
            #expect(zhTitle != step.titleLocalizationKey)
        }

        onboarding.selectedLanguage = .system
        #expect(harness.preferencesStore.languageOverride == .system)
    }

    @Test("T3-E2E-PW-17 (#13 x #14): SettingsViewModel per-display spacing/nickname/mode overrides update DisplayIdentifyOverlay & SnapEngine")
    func pairFeature13AndFeature14MonitorsSettingsAndOverlays() async throws {
        let harness = E2EM8AppHarness(prefix: "t3pw17")
        defer { harness.teardown() }
        await harness.start()

        let monitors = harness.container.monitorManager.connectedMonitors()
        #expect(monitors.count == 2)
        let primary = monitors[0]
        let secondary = monitors[1]

        let vm = harness.settingsViewModel
        vm.setMonitorNickname("Studio Primary", forStableKey: primary.stableKey)
        vm.setDisplaySpacingOverride(DisplaySpacingRule(outerInsets: .uniform(16), innerGap: 12), forStableKey: primary.stableKey)
        vm.setDisplayModeOverride(.bentoBox, forStableKey: secondary.stableKey)

        let updatedMonitors = (await harness.container.monitorManager.notifyMetadataChanged()).monitors
        let updatedPrimary = try #require(updatedMonitors.first { $0.displayID == primary.displayID })
        #expect(updatedPrimary.nickname == "Studio Primary")

        harness.container.displayIdentifyOverlayController.show(duration: .seconds(5))
        defer { harness.container.displayIdentifyOverlayController.dismiss() }
        let badge = try #require(harness.container.displayIdentifyOverlayController.activeModels[primary.displayID])
        #expect(badge.title == "Studio Primary")

        let snappedLeft = SnapEngine().targetFrame(for: .leftHalf, in: updatedPrimary)
        #expect(snappedLeft.minX - updatedPrimary.visibleFrame.minX == 16)
        #expect(harness.preferencesStore.displayModeOverrides[secondary.stableKey] == .bentoBox)
    }

    @Test("T3-E2E-PW-19 (#16 x #17): CustomSymbolLoader loads all 6 SVGs and verify_e2e.sh resource/manifest invariants hold")
    func pairFeature16AndFeature17SixSVGsAndVerifyScriptInvariants() throws {
        let symbols = [
            "third_left", "third_center", "third_right",
            "two_thirds_left", "two_thirds_right", "center_two_thirds"
        ]
        let loader = CustomSymbolLoader(searchDirectories: [E2EM8AppHarness.repositoryCustomSymbolsURL()])
        for sym in symbols {
            let img = try #require(loader.loadSymbol(named: sym, pointSize: 16))
            #expect(img.isTemplate == true)
        }

        let verifyScriptURL = E2EM8AppHarness.repositoryRootURL()
            .appendingPathComponent("scripts/verify_e2e.sh", isDirectory: false)
        let scriptText = try String(contentsOf: verifyScriptURL, encoding: .utf8)
        for sym in symbols {
            #expect(scriptText.contains(sym), "verify_e2e.sh missing symbol entry for \(sym)")
        }
        #expect(scriptText.contains("${sym}.svg"), "verify_e2e.sh missing SVG loop template ${sym}.svg")
        #expect(scriptText.contains("com.openstage.macos"))
        #expect(scriptText.contains("openstage"))
    }

    @Test("T3-E2E-PW-20 (#17 x #18): Built OpenStage.app passes codesign, otool -L Apple-only linkage, and --watchdog readiness gate")
    func pairFeature17AndFeature18BuiltAppReadinessGate() async throws {
        try await E2EBundleArtifactLock.withExclusiveAccess {
            let appURL = E2EM8AppHarness.builtAppBundleURL()
            let binaryURL = appURL.appendingPathComponent("Contents/MacOS/OpenStage", isDirectory: false)
            #expect(FileManager.default.isExecutableFile(atPath: binaryURL.path))

            let codesignRes = try E2EProcessRunner.runSync(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", appURL.path]
            )
            #expect(codesignRes.terminationStatus == 0)

            let otoolRes = try E2EProcessRunner.runSync(
                executable: "/usr/bin/otool",
                arguments: ["-L", binaryURL.path]
            )
            #expect(otoolRes.terminationStatus == 0)
            let dylibs = otoolRes.stdout.split(separator: "\n").dropFirst().map {
                let s = String($0).trimmingCharacters(in: .whitespaces)
                if let r = s.range(of: " (compatibility version ") { return String(s[..<r.lowerBound]) }
                return s
            }.filter { !$0.isEmpty }
            for dylib in dylibs {
                #expect(
                    dylib.hasPrefix("/System/Library/")
                        || dylib.hasPrefix("/usr/lib/")
                        || (dylib.hasPrefix("@rpath/libswift") && dylib.hasSuffix(".dylib"))
                )
            }

            let smokeWorkspace = E2ETempWorkspace(prefix: "t3pw20")
            defer { smokeWorkspace.cleanup() }
            let wdRes = try E2EProcessRunner.runSync(
                executable: binaryURL.path,
                arguments: ["--watchdog"],
                environment: [
                    "CFFIXED_USER_HOME": smokeWorkspace.rootURL.path,
                    "HOME": smokeWorkspace.rootURL.path,
                    "TMPDIR": smokeWorkspace.rootURL.path
                ],
                timeoutSeconds: 10.0
            )
            #expect(wdRes.terminationStatus == 0)
        }
    }
}
