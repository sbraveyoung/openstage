import AppKit
import Carbon
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import os
import Testing

@Suite("M5 Phase 6 & v0.0.1 Alignment Tests", .serialized)
@MainActor
struct M5Phase6AlignmentTests {

    // MARK: - Feature #25: Settings 4 Groups, Merged 3-Tab Apps, Pin-on-Top & Cursor Screen

    @Test("#25: Settings sidebar 4 groups with 12 panels, merged 3-tab Apps, route compatibility, pin-on-top & cursor screen")
    func settingsReorganizationPinAndCursorScreen() async throws {
        #expect(SettingsSidebarGroup.allCases == [.core, .controls, .automation, .system])
        #expect(SettingsPanelID.allCases.count == 12)
        #expect(SettingsSidebarGroup.allCases.flatMap(\.panels).count == 12)
        #expect(Set(SettingsSidebarGroup.allCases.flatMap(\.panels)) == Set(SettingsPanelID.allCases))
        #expect(AppsSettingsTab.allCases == [.routing, .exceptions, .windowRules])

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let wc = harness.container.settingsWindowController

        // Route backward compatibility & ?tab=
        let routes: [(String, AppsSettingsTab)] = [
            ("openstage://settings/apps", .routing),
            ("openstage://settings/app-routing", .routing),
            ("openstage://settings/exclude-apps", .exceptions),
            ("openstage://settings/window-rules", .windowRules),
            ("openstage://settings/apps?tab=exceptions", .exceptions),
            ("openstage://settings/apps?tab=window-rules", .windowRules)
        ]
        for (raw, expectedTab) in routes {
            let parsed = try harness.container.urlRouter.parse(URL(string: raw)!)
            harness.container.handle(parsed)
            #expect(vm.selectedPanel == .apps)
            #expect(vm.selectedAppsTab == expectedTab)
        }

        // Window behavior popover "Manage All Rules…" routes directly to .apps + .windowRules
        harness.container.windowBehaviorPopoverController.onManageAllRules?()
        #expect(vm.selectedPanel == .apps)
        #expect(vm.selectedAppsTab == .windowRules)

        // Pin on top toggles window level
        let window = wc.show(panel: .general)
        #expect(wc.isPinnedOnTop == false)
        #expect(window.level == .normal)
        wc.setPinnedOnTop(true)
        #expect(wc.isPinnedOnTop == true)
        #expect(vm.isWindowPinnedOnTop == true)
        #expect(window.level == .floating)
        wc.togglePinnedOnTop()
        #expect(wc.isPinnedOnTop == false)
        #expect(window.level == .normal)

        // Cursor-screen centering selects monitor containing pointer
        let leftFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let leftVisible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let rightFrame = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
        let rightVisible = NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        let centeredOnRight = try #require(
            SettingsWindowController.centeredFrame(
                windowSize: NSSize(width: 960, height: 640),
                pointerLocation: NSPoint(x: 2000, y: 500),
                screens: [(frame: leftFrame, visibleFrame: leftVisible), (frame: rightFrame, visibleFrame: rightVisible)]
            )
        )
        #expect(centeredOnRight.midX > 1440)
        #expect(abs(centeredOnRight.midX - rightVisible.midX) < 1.0)
    }

    // MARK: - Feature #26: Standard/European Presets, 3-Track Shortcuts, Single-Key IME & System ⌘`/⌘<

    @Test("#26: Standard/European flavor non-destructive switch, 3-track mouse+keyboard+trackpad, single-key IME suppression & dynamic system ⌘`/⌘<")
    func shortcutsFlavor3TrackSingleKeyAndSystemCycle() throws {
        // Layout classifier
        #expect(KeyboardLayoutClassifier.detectDefaultFlavor(inputSourceLanguages: ["en-GB"], keyboardLayoutType: Int(kKeyboardISO)) == .european)
        #expect(KeyboardLayoutClassifier.detectDefaultFlavor(inputSourceLanguages: ["en-US"], keyboardLayoutType: Int(kKeyboardANSI)) == .standard)

        // Non-destructive switch preserves user custom bindings while remapping European system-safe slots
        var customPreset = ShortcutPreset.builtIn(.openStageDefault, keyboardFlavor: .standard)
        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.control, .option, .command])
        customPreset.bindings.removeAll { $0.action == .openAIStaging }
        customPreset.bindings.append(ShortcutBinding(action: .openAIStaging, combo: customCombo))
        let switchedEuro = customPreset.applyingKeyboardFlavor(.european)
        #expect(switchedEuro.keyboardFlavor == .european)
        #expect(switchedEuro.binding(for: .openAIStaging)?.combo == customCombo)
        #expect(switchedEuro.binding(for: .renameStage)?.combo != nil)
        let enabledCombos = switchedEuro.bindings.filter(\.isEnabled).compactMap(\.combo)
        #expect(Set(enabledCombos).count == enabledCombos.count)

        // Single-key shortcuts skip Carbon registration and respect text-input/IME suppression
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let driver = FakeSymbolicHotKeyDriver(
            initialStates: [.commandTabForward: true, .commandTabBackward: true, .commandBacktick: true],
            initialBindings: [
                .commandBacktick: SymbolicHotKeyBinding(
                    combo: ShortcutKeyCombo(keyCode: 10, modifiers: [.command]),
                    isEnabled: true
                )
            ]
        )
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let router = HotkeyRouter(
            preset: switchedEuro,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )

        let textInputLock = OSAllocatedUnfairLock(initialState: false)
        router.setSingleKeyTextInputSuppressionCheck { textInputLock.withLock { $0 } }

        let singleKeyS = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_S), modifiers: [])
        let singleKeyB = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [])
        let singleKeyW = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_W), modifiers: [])
        router.bind(singleKeyS, to: .showSnapWheel)
        router.syncBentoPresetHotkeys([(presetID: UUID(), combo: singleKeyB)])
        router.syncSavedWorkspaceHotkeys([(setupID: UUID(), combo: singleKeyW)])

        router.bindMouseButton(buttonNumber: 3, modifiers: [], to: .toggleAutoTile)

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // Unmodified single keys MUST NOT register via Carbon
        let registeredCombos = Set(carbon.registrations.values)
        #expect(!registeredCombos.contains(singleKeyS))
        #expect(!registeredCombos.contains(singleKeyB))
        #expect(!registeredCombos.contains(singleKeyW))

        // Dynamic system window cycle resolves to ISO ⌘< (keyCode 10) from SymbolicHotKey 27
        let resolvedCycle = router.resolvedSystemWindowCycleShortcut()
        #expect(resolvedCycle.isEnabledInSystem == true)
        #expect(resolvedCycle.combo?.keyCode == 10)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: 10, modifiers: [.command])) == .consume)
        #expect(dispatcher.dispatchedActions.last == .showAppWindowsSwitcher)

        // Single-key dispatches when text input / IME is inactive
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_S), modifiers: [])) == .consume)
        #expect(dispatcher.dispatchedActions.last == .showSnapWheel)

        // Single-key passes through when IME marked text / text field is active
        textInputLock.withLock { $0 = true }
        let countBeforeIME = dispatcher.dispatchedActions.count
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_S), modifiers: [])) == .passThrough)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_B), modifiers: [])) == .passThrough)
        #expect(dispatcher.dispatchedActions.count == countBeforeIME)

        // Mouse button 4 dispatches bound action
        textInputLock.withLock { $0 = false }
        #expect(tap.emit(EventTapEventSnapshot(kind: .otherMouseDown, keyCode: 0, modifiers: [], buttonNumber: 3)) == .consume)
        #expect(dispatcher.dispatchedActions.last == .toggleAutoTile)
    }

    // MARK: - Feature #27: Modular MenuBar, Rolling Redacted Log, Rescue & Restart

    @Test("#27: Modular MenuBar config, Mixed display mode, 10 MB rolling log redaction, Rescue Windows, Reveal Log & Restart")
    func menuBarModulesLogRedactionRescueAndRestart() throws {
        // MenuBar config enforces >= 1 module
        var config = MenuBarDisplayConfiguration.default
        #expect(config.enabledModules == [.logo, .stageIndex])
        #expect(config.setModuleEnabled(.logo, enabled: false) == true)
        #expect(config.enabledModules == [.stageIndex])
        #expect(config.setModuleEnabled(.stageIndex, enabled: false) == false) // Cannot disable the last module
        #expect(config.enabledModules == [.stageIndex])
        #expect(config.setModuleEnabled(.windowModes, enabled: true) == true)
        let mixedSnap = MenuBarSnapshot(
            activeStageID: nil,
            activeStageName: "Stage 1",
            activeMode: .native,
            connectedDisplayModes: [.native, .bentoBox],
            degradationMode: nil,
            isExposurePaused: false,
            stages: []
        )
        #expect(mixedSnap.isMixedDisplayModes == true)
        #expect(mixedSnap.windowModesSummary == L10n.string("menubar.mode.mixed", fallback: "Mixed"))
        let uniformSnap = MenuBarSnapshot(
            activeStageID: nil,
            activeStageName: "Stage 1",
            activeMode: .bentoBox,
            connectedDisplayModes: [.bentoBox, .bentoBox],
            degradationMode: nil,
            isExposurePaused: false,
            stages: []
        )
        #expect(uniformSnap.isMixedDisplayModes == false)

        // DiagnosticLogRedactor & RollingDiagnosticFileLogger (10 MB cap + excluded titles + tokens)
        let redactor = DiagnosticLogRedactor()
        redactor.updateExcludedWindowTitles(["TopSecret Bank Statement", "PrivateNote"])
        let rawLine = "Window 'TopSecret Bank Statement' token Bearer abc.def.ghi sk-1234567890abcdef123456 apiKey=my_secret_99"
        let redacted = redactor.redact(rawLine)
        #expect(!redacted.contains("TopSecret Bank Statement"))
        #expect(!redacted.contains("abc.def.ghi"))
        #expect(!redacted.contains("sk-1234567890abcdef123456"))
        #expect(!redacted.contains("my_secret_99"))
        #expect(redacted.contains("[REDACTED_TITLE]"))

        let tempLogDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-logtest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempLogDir) }
        let logger = RollingDiagnosticFileLogger(directoryURL: tempLogDir, maxTotalBytes: 4096, redactor: redactor)
        for i in 0..<80 {
            logger.append(level: "INFO", category: "Test", message: "Entry \(i): TopSecret Bank Statement \(String(repeating: "x", count: 90))")
        }
        logger.flush()
        let sizeA = (try? FileManager.default.attributesOfItem(atPath: logger.activeFileURL.path)[.size] as? Int) ?? 0
        let sizeB = (try? FileManager.default.attributesOfItem(atPath: logger.rotatedFileURL.path)[.size] as? Int) ?? 0
        #expect(sizeA + sizeB <= 4096 + 1024)
        let logContents = try String(contentsOf: logger.activeFileURL, encoding: .utf8)
        #expect(!logContents.contains("TopSecret Bank Statement"))
        #expect(logContents.contains("[REDACTED_TITLE]"))

        // Harness Rescue, Reveal & Restart wiring
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        harness.container.tabStackHiddenWindowIDs.insert(WindowID(701))
        var revealedURL: URL?
        var relaunchedURL: URL?
        var terminated = false
        harness.container.revealDiagnosticLogHandler = { revealedURL = $0 }
        harness.container.relaunchHandler = { relaunchedURL = $0 }
        harness.container.terminateHandler = { terminated = true }

        let rescueReport = harness.container.rescueAllWindows()
        #expect(rescueReport.restoredTabStackCount >= 1)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)

        harness.container.revealDiagnosticLog()
        #expect(revealedURL == OpenStageLog.diagnosticLogFileURL)

        harness.container.restartApplication()
        #expect(relaunchedURL != nil)
        #expect(terminated == true)
    }

    // MARK: - Feature #28: AI Staging Dual-Region, Offline Prompt Preview & Follow-Up

    @Test("#28: Dual-region catalog with MiniMax, zero-key Prompt Preview with excluded redaction, and multi-turn Change Request")
    func aiStagingDualRegionPromptPreviewAndRefine() async throws {
        // Dual-region catalog (28 providers)
        #expect(ModelsDevCatalog.providers.count == 28)
        let minimax = try #require(ModelsDevCatalog.provider(id: "minimax"))
        #expect(minimax.baseURL(for: .international) != minimax.baseURL(for: .domestic))
        #expect(ModelsDevCatalog.providers(prioritizing: .domestic).first?.domesticBaseURL != nil)

        // Excluded app redaction + zero-key Prompt Preview
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.secret.vault")

        let secretWin = WindowID(8801)
        let normalWin = WindowID(8802)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 881, bundleIdentifier: "com.secret.vault", localizedName: "SecretVault", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 882, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: secretWin, pid: 881, title: "Vault Master Password", frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        ], for: 881)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: normalWin, pid: 882, title: "Notes Draft", frame: CGRect(x: 600, y: 0, width: 600, height: 400))
        ], for: 882)
        await harness.container.windowTracker.refreshNow()

        let aiVM = harness.container.aiStagingPanelController.viewModel
        aiVM.promptText = "Organize my workspace"
        let preview = try #require(aiVM.buildPromptPreview())
        #expect(!preview.fullSerializedPayload.contains("Vault Master Password"))
        let hasVaultRedaction = preview.redactedWindows.contains { $0.bundleIdentifier == "com.secret.vault" && $0.reason == .excludedApp }
        #expect(hasVaultRedaction)

        // Region switch updates endpoint URL cleanly
        aiVM.applyCatalogProvider(minimax)
        aiVM.selectEndpointRegion(.domestic)
        #expect(aiVM.endpointURLString == minimax.baseURL(for: .domestic))
        aiVM.selectEndpointRegion(.international)
        #expect(aiVM.endpointURLString == minimax.baseURL(for: .international))

        // Multi-turn Change Request via AIStagingManager
        let activeStageID = harness.container.stageManager.activeStageID
        @MainActor
        final class ScriptedTransport: AIStagingTransporting {
            let targetStageID: StageID?
            var capturedRequests: [AIStagingTransportRequest] = []
            init(targetStageID: StageID?) { self.targetStageID = targetStageID }
            func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
                capturedRequests.append(request)
                let summary = capturedRequests.count == 1 ? "Initial Plan" : "Refined Plan"
                let plan = AIStagingPlanPayload(
                    summary: summary,
                    actions: [.setStageMode(stageID: targetStageID, stageName: nil, mode: capturedRequests.count == 1 ? .native : .bentoBox)]
                )
                return AIStagingTransportResponse(
                    rawText: summary,
                    plan: plan,
                    provider: request.provider,
                    modelIdentifier: request.modelIdentifier
                )
            }
        }

        let scripted = ScriptedTransport(targetStageID: activeStageID)
        let localManager = AIStagingManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            promptLibrary: harness.container.aiPromptLibrary,
            transport: scripted,
            privacyOptions: AIStagingPrivacyOptions(redactWindowTitles: false)
        )
        let localVM = AIStagingViewModel(manager: localManager)
        localVM.promptText = "Arrange Stage 1"
        let firstPlan = await localVM.submitPrompt()
        #expect(firstPlan?.summary == "Initial Plan")
        #expect(localVM.chatTurnCount == 1)

        localVM.changeRequestText = "Switch Stage 1 to TileGrid instead"
        let refinedPlan = await localVM.submitChangeRequest()
        #expect(refinedPlan?.summary == "Refined Plan")
        #expect(localVM.chatTurnCount == 2)
        #expect(scripted.capturedRequests.count == 2)
        #expect(scripted.capturedRequests[1].conversationHistory.count >= 2)
    }

    // MARK: - Feature #29: Onboarding Interactive Sandbox

    @Test("#29: Onboarding stays 5 steps, wires try callbacks & keyboard flavor, and exercises all 5 sandbox tasks")
    func onboardingSandboxAndWiring() throws {
        #expect(OnboardingStep.allCases.count == 5)
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let onboardingVM = harness.container.onboardingViewModel
        onboardingVM.applyQuickSetupKeyboardFlavor(.european)
        #expect(onboardingVM.selectedKeyboardFlavor == .european)
        #expect(harness.container.shortcutPresetStore.loadActivePreset().keyboardFlavor == .european)

        let sandbox = OnboardingSandboxState(keyboardFlavor: .standard)
        sandbox.switchStage(2)
        sandbox.addStage()
        sandbox.moveCard("safari", toStage: sandbox.activeStageIndex)
        sandbox.selectLayoutMode(.tabbedLayout)
        sandbox.triggerSnapSector("right")
        sandbox.selectKeyboardFlavor(.european)
        sandbox.updateSwitcherQuery("Xcode")
        #expect(sandbox.filteredSwitcherCards.map(\.id) == ["xcode"])
        #expect(sandbox.completedTasks == Set(OnboardingSandboxTaskKind.allCases))
    }

    // MARK: - Feature #30: v0.0.1 Version Alignment

    @Test("#30: Info.plist, fallbacks, release notes and DEVELOPMENT_CHECKLIST align on v0.0.1")
    func version001Alignment() throws {
        #expect(SettingsBackupCoordinator.currentAppVersion() == "0.0.1")
        #expect(RuntimeDiagnosticsSnapshot().appVersion == "0.0.1")
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        #expect(harness.container.settingsBackupCoordinator.makeBackupDocument().appVersion == "0.0.1")

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let plist = try #require(
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: plistURL),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        #expect(plist["CFBundleShortVersionString"] as? String == "0.0.1")
        #expect(plist["CFBundleVersion"] as? String == "1")

        let localizationsDir = repoRoot.appendingPathComponent("Resources/Localizations", isDirectory: true)
        for lang in [AppLanguage.english, .simplifiedChinese] {
            let notes = L10n.string("settings.update_support.release_notes_body", language: lang, searchDirectories: [localizationsDir])
            #expect(notes.contains("v0.0.1"))
            #expect(!notes.localizedCaseInsensitiveContains("paddle.com"))
        }
    }

    // MARK: - Iteration 2 Remediation Regression Tests

    @Test("R2-1: settings.shortcuts.conflict_reassigned formats safely with 2 arguments in EN & zh-Hans")
    func conflictReassignedFormatSafety() {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let localizationsDir = repoRoot.appendingPathComponent("Resources/Localizations", isDirectory: true)

        for lang in [AppLanguage.english, .simplifiedChinese] {
            let format = L10n.string(
                "settings.shortcuts.conflict_reassigned",
                language: lang,
                searchDirectories: [localizationsDir],
                fallback: "Reassigned %@ from %@."
            )
            let gestureTitle = L10n.localizedTitle(for: .fourFingerTap, language: lang)
            let actionTitle = L10n.localizedTitle(for: .showSnapWheel, language: lang)
            let formatted = String(format: format, gestureTitle, actionTitle)
            #expect(formatted.contains(gestureTitle))
            #expect(formatted.contains(actionTitle))
        }
    }

    @Test("R2-2: mouseConflictDescription detects default SnapWheel triggers and SnapWheel spares Cmd+MiddleClick")
    func mouseConflictDetectsDefaultSnapWheelTriggers() throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let vm = harness.container.settingsViewModel
        // Default SnapWheelConfiguration enables middleClickTriggerEnabled & ctrlOptRightClickTriggerEnabled with triggers == []
        #expect(vm.snapWheelConfigStore.configuration.triggers.isEmpty)
        #expect(vm.snapWheelConfigStore.configuration.middleClickTriggerEnabled == true)
        #expect(vm.snapWheelConfigStore.configuration.ctrlOptRightClickTriggerEnabled == true)

        #expect(vm.mouseConflictDescription(buttonNumber: 2, modifiers: [], excluding: .toggleAutoTile) != nil)
        #expect(vm.mouseConflictDescription(buttonNumber: 1, modifiers: [.control, .option], excluding: .toggleAutoTile) != nil)
        #expect(vm.mouseConflictDescription(buttonNumber: 2, modifiers: [.command], excluding: .toggleAutoTile) == nil)
        #expect(vm.mouseConflictDescription(buttonNumber: 3, modifiers: [], excluding: .toggleAutoTile) == nil)

        // SnapWheel preFilter must pass through Cmd+MiddleClick even when plain middleClickTriggerEnabled is true
        harness.container.snapWheelController.syncEventTapMirror()
        let cmdMiddleDisp = harness.container.snapWheelController.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .otherMouseDown, keyCode: 0, modifiers: [.command], buttonNumber: 2)
        )
        #expect(cmdMiddleDisp == .passThrough)

        // Disabling default SnapWheel triggers clears the conflict
        var cfg = vm.snapWheelConfigStore.configuration
        cfg.middleClickTriggerEnabled = false
        cfg.ctrlOptRightClickTriggerEnabled = false
        try vm.snapWheelConfigStore.update(cfg, persist: false)
        #expect(vm.mouseConflictDescription(buttonNumber: 2, modifiers: [], excluding: .toggleAutoTile) == nil)
        #expect(vm.mouseConflictDescription(buttonNumber: 1, modifiers: [.control, .option], excluding: .toggleAutoTile) == nil)
    }

    @Test("R2-3: Single-key .showSwitcher/.showAppWindowsSwitcher and Shift+<key> obey singleKeyTextInputSuppressionCheck")
    func singleKeySwitcherAndShiftReverseRespectTextInputSuppression() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardObj = SymbolicHotKeyGuard(
            driver: FakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )
        let textActiveLock = OSAllocatedUnfairLock(initialState: false)
        router.setSingleKeyTextInputSuppressionCheck { textActiveLock.withLock { $0 } }

        let keyS = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_S), modifiers: [])
        let keyA = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_A), modifiers: [])
        router.bind(keyS, to: .showSwitcher)
        router.bind(keyA, to: .showAppWindowsSwitcher)

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // Neither single-key switcher shortcut may register via Carbon
        let registered = Set(carbon.registrations.values)
        #expect(!registered.contains(keyS))
        #expect(!registered.contains(keyA))

        // While text/IME input is active, both direct single-key and Shift+<key> pass through without firing Switcher
        textActiveLock.withLock { $0 = true }
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_S), modifiers: [])) == .passThrough)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_S), modifiers: [.shift])) == .passThrough)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_A), modifiers: [])) == .passThrough)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift])) == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)

        // When text/IME input is inactive, single-key switcher shortcuts consume and dispatch normally
        textActiveLock.withLock { $0 = false }
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_S), modifiers: [])) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift])) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showAppWindowsSwitcher])
    }

    @Test("R2-4: All BuiltInShortcutPresetKind x ShortcutKeyboardFlavor combinations have zero duplicate enabled combos")
    func allPresetAndFlavorCombinationsHaveZeroDuplicates() {
        for kind in BuiltInShortcutPresetKind.allCases {
            for flavor in ShortcutKeyboardFlavor.allCases {
                let preset = ShortcutPreset.builtIn(kind, keyboardFlavor: flavor)
                let enabledCombos = preset.bindings.compactMap { $0.isEnabled ? $0.combo?.normalizedForMatching : nil }
                #expect(
                    Set(enabledCombos).count == enabledCombos.count,
                    "Duplicate combo in \(kind.rawValue) (\(flavor.rawValue))"
                )

                let flipped = preset.applyingKeyboardFlavor(flavor == .standard ? .european : .standard)
                let flippedCombos = flipped.bindings.compactMap { $0.isEnabled ? $0.combo?.normalizedForMatching : nil }
                #expect(
                    Set(flippedCombos).count == flippedCombos.count,
                    "Duplicate combo after flavor switch from \(kind.rawValue) (\(flavor.rawValue))"
                )
            }
        }
    }

    @Test("R2-5: Failed AIStaging submitPrompt and submitChangeRequest leave zero dangling streaming or orphaned turns")
    func aiStagingFailedTurnsLeaveCleanChatSession() async throws {
        enum ProbeAIError: Error {
            case simulatedFailure
        }

        @MainActor
        final class FailOnSecondTransport: AIStagingTransporting {
            let targetStageID: StageID?
            var shouldFailNext = false
            var callCount = 0
            init(targetStageID: StageID?) { self.targetStageID = targetStageID }
            func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
                callCount += 1
                if shouldFailNext {
                    throw ProbeAIError.simulatedFailure
                }
                let plan = AIStagingPlanPayload(
                    summary: "Plan V\(callCount)",
                    actions: [.setStageMode(stageID: targetStageID, stageName: nil, mode: .native)]
                )
                return AIStagingTransportResponse(
                    rawText: "Plan V\(callCount)",
                    plan: plan,
                    provider: request.provider,
                    modelIdentifier: request.modelIdentifier
                )
            }
        }

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let transport = FailOnSecondTransport(targetStageID: harness.container.stageManager.activeStageID)
        let manager = AIStagingManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            promptLibrary: harness.container.aiPromptLibrary,
            transport: transport
        )
        let vm = AIStagingViewModel(manager: manager)

        // 1. Failed initial submitPrompt leaves chatSession empty and no streaming turns
        transport.shouldFailNext = true
        vm.promptText = "Failing prompt"
        let failedInitial = await vm.submitPrompt()
        #expect(failedInitial == nil)
        #expect(vm.chatSession.messages.isEmpty)
        #expect(vm.chatTurnCount == 0)
        #expect(vm.errorMessage != nil)

        // 2. Successful initial submitPrompt creates 1 clean user + assistant turn
        transport.shouldFailNext = false
        vm.promptText = "Initial working prompt"
        let firstPlan = await vm.submitPrompt()
        #expect(firstPlan?.summary == "Plan V2")
        #expect(vm.chatSession.messages.count == 2)
        let allMessagesSettled = vm.chatSession.messages.allSatisfy { !$0.isStreaming && !$0.content.isEmpty }
        #expect(allMessagesSettled)

        // 3. Failed submitChangeRequest preserves existing pendingPlan and leaves zero streaming/empty assistant messages
        transport.shouldFailNext = true
        vm.changeRequestText = "Switch to TileGrid"
        let failedRefine = await vm.submitChangeRequest()
        #expect(failedRefine == nil)
        #expect(vm.pendingPlan?.summary == "Plan V2")
        #expect(vm.chatSession.messages.count == 2)
        let allMessagesSettledAfterRefine = vm.chatSession.messages.allSatisfy { !$0.isStreaming && !$0.content.isEmpty }
        #expect(allMessagesSettledAfterRefine)
        #expect(vm.chatTurnCount == 1)
    }

    @Test("R2-6: Updating stageExcludedApps or popupApps via Settings immediately updates OpenStageLog.redactor")
    func settingsExclusionChangeImmediatelyRefreshesLogRedactor() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let secretTitle = "SecondSecret_Payroll_\(UUID().uuidString)"
        let secretWin = WindowID(9910)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 991, bundleIdentifier: "com.acme.payroll", localizedName: "Payroll", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: secretWin, pid: 991, title: secretTitle, frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        ], for: 991)
        await harness.container.windowTracker.refreshNow()

        #expect(OpenStageLog.redactor.redact("Window: \(secretTitle)").contains(secretTitle))

        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.acme.payroll", persist: false)
        harness.container.settingsViewModel.syncFromLiveStores()

        let redacted = OpenStageLog.redactor.redact("Window: \(secretTitle)")
        #expect(!redacted.contains(secretTitle))
        #expect(redacted.contains("[REDACTED_TITLE]"))
    }

    @Test("R2-7: MenuBarDisplayConfiguration Decodable enforces >= 1 enabled module and normalizes order")
    func menuBarConfigurationDecodableEnforcesNonEmptyEnabledModules() throws {
        let emptyEnabledJSON = #"{"orderedModules":["stageName","unknownModule","stageName","logo"],"enabledModules":[],"stageIndexStyle":"stepper"}"#
        let decoded = try JSONDecoder().decode(MenuBarDisplayConfiguration.self, from: Data(emptyEnabledJSON.utf8))
        #expect(!decoded.enabledModules.isEmpty)
        #expect(decoded.enabledModules == [.stageName])
        #expect(decoded.orderedModules.first == .stageName)
        #expect(decoded.orderedModules.count == MenuBarModuleKind.allCases.count)
        #expect(Set(decoded.orderedModules).count == MenuBarModuleKind.allCases.count)
        #expect(decoded.stageIndexStyle == .stepper)

        let unknownOnlyEnabledJSON = #"{"enabledModules":["nonexistent_future_module"]}"#
        let decodedFallback = try JSONDecoder().decode(MenuBarDisplayConfiguration.self, from: Data(unknownOnlyEnabledJSON.utf8))
        #expect(decodedFallback.enabledModules == [.logo])
        #expect(decodedFallback.orderedModules == MenuBarModuleKind.allCases)
    }
}
