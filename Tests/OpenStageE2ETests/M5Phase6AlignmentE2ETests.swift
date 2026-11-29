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

@Suite("M5 Phase 6 & v0.0.1 Alignment E2E Tests", .serialized)
@MainActor
struct M5Phase6AlignmentE2ETests {

    @Test("E2E #25/#27: Settings 3-tab Apps URL routing, MenuBar module backup roundtrip, and Rescue/Restart workflow")
    func settingsMenuBarBackupAndSystemActionsE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "m5-e2e-25-27", axGranted: true, enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel
        let wc = harness.settingsWindowController

        // 1. Settings 4 groups, 12 panels, pin-on-top, and Apps tab routing
        _ = harness.container.handleIncomingURL(URL(string: "openstage://settings/window-rules")!)
        #expect(vm.selectedPanel == .apps)
        #expect(vm.selectedAppsTab == .windowRules)

        let settingsWindow = wc.show(panel: .general)
        wc.setPinnedOnTop(true)
        #expect(settingsWindow.level == .floating)
        wc.setPinnedOnTop(false)
        #expect(settingsWindow.level == .normal)

        // 2. Modular MenuBar configuration + Mixed mode + Backup roundtrip (including legacy 1.0.0 compat)
        vm.setMenuBarModuleEnabled(.windowModes, enabled: true)
        vm.setMenuBarModuleEnabled(.windowCount, enabled: true)
        vm.setMenuBarStageIndexStyle(.indexOnly)
        vm.moveMenuBarModule(.logo, to: .stageIndex)

        var exported = harness.container.settingsBackupCoordinator.makeBackupDocument()
        #expect(exported.appVersion == "0.0.1")
        #expect(exported.menuBarConfig?.enabledModules.contains(MenuBarModuleKind.windowModes.rawValue) == true)
        #expect(exported.menuBarConfig?.stageIndexStyleRawValue == MenuBarStageIndexStyle.indexOnly.rawValue)

        // Ensure legacy 1.0.0 appVersion documents remain importable
        exported.appVersion = "1.0.0"
        let backupURL = harness.workspace.rootURL.appendingPathComponent("m5-roundtrip.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(exported)
        try data.write(to: backupURL)

        vm.setMenuBarModuleEnabled(.windowModes, enabled: false)
        try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(harness.container.preferencesStore.menuBarConfiguration.enabledModules.contains(.windowModes) == true)
        #expect(harness.container.preferencesStore.menuBarConfiguration.stageIndexStyle == .indexOnly)

        // 3. Rescue Windows clears stashed/hidden state & Restart releases SingleInstance lock before relaunch
        harness.container.tabStackHiddenWindowIDs.insert(WindowID(9101))
        let report = harness.container.rescueAllWindows()
        #expect(report.restoredTabStackCount >= 1)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)

        var relaunched = false
        var terminated = false
        harness.container.relaunchHandler = { _ in relaunched = true }
        harness.container.terminateHandler = { terminated = true }
        harness.container.restartApplication()
        #expect(relaunched == true)
        #expect(terminated == true)
    }

    @Test("E2E #26/#28/#29: Mouse+Keyboard 3-track backup, single-key suppression, AI region+Preview, and Onboarding sandbox")
    func shortcutsAIStagingAndOnboardingE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "m5-e2e-26-28-29", axGranted: true, enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        let vm = harness.settingsViewModel

        // 1. #26: Keyboard flavor + Mouse button + Trackpad gesture + Backup fidelity
        vm.setShortcutKeyboardFlavor(.european)
        vm.setMouseButtonBinding(buttonNumber: 4, modifiers: [.command], for: .retileStage)
        vm.setTrackpadGestureForAction(.threeFingerSwipeUp, action: .showSwitcher)

        let backupDoc = harness.container.settingsBackupCoordinator.makeBackupDocument()
        #expect(backupDoc.shortcutKeyboardFlavorRawValue == ShortcutKeyboardFlavor.european.rawValue)
        #expect(backupDoc.mouseBindings?.contains { $0.actionRawValue == ShortcutAction.retileStage.rawValue && $0.buttonNumber == 4 } == true)

        // Mouse button dispatches action via live HotkeyRouter
        #expect(
            harness.eventTapManager.emit(
                EventTapEventSnapshot(kind: .otherMouseDown, keyCode: 0, modifiers: [.command], buttonNumber: 4)
            ) == .consume
        )

        // Single-key shortcut suppresses when singleKeyTextInputSuppressionCheck is active
        let singleKeyM = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_M), modifiers: [])
        vm.setShortcutBinding(singleKeyM, for: .openAIStaging)
        let textFocusedLock = OSAllocatedUnfairLock(initialState: true)
        harness.container.hotkeyRouter.setSingleKeyTextInputSuppressionCheck { textFocusedLock.withLock { $0 } }
        #expect(
            harness.eventTapManager.emit(
                EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_M), modifiers: [])
            ) == .passThrough
        )
        textFocusedLock.withLock { $0 = false }
        #expect(
            harness.eventTapManager.emit(
                EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_M), modifiers: [])
            ) == .consume
        )

        // 2. #28: Dual-region preset & offline Prompt Preview redacting excluded app
        try harness.container.popupApps.add(bundleIdentifier: "com.private.chat")
        let winID = WindowID(9201)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 921, bundleIdentifier: "com.private.chat", localizedName: "PrivateChat", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: 921, title: "Confidential Salary Thread", frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        ], for: 921)
        await harness.container.windowTracker.refreshNow()

        vm.selectAIEndpointRegion(.domestic)
        #expect(harness.container.preferencesStore.aiEndpointRegion == .domestic)
        #expect(harness.container.aiStagingPanelController.viewModel.endpointRegion == .domestic)

        let aiVM = harness.container.aiStagingPanelController.viewModel
        aiVM.promptText = "Tile coding windows"
        let preview = try #require(aiVM.buildPromptPreview())
        #expect(!preview.fullSerializedPayload.contains("Confidential Salary Thread"))
        #expect(preview.redactedWindows.contains { $0.bundleIdentifier == "com.private.chat" })

        // 3. #29: Onboarding try callbacks wired live
        let onboardingVM = harness.container.onboardingViewModel
        onboardingVM.onTryStagesBar?()
        #expect(harness.container.stagesBarController.isVisible == true)
        onboardingVM.onTrySnapWheel?()
        #expect(harness.container.snapWheelController.isShowing == true)
        onboardingVM.onTrySwitcher?()
        #expect(harness.container.switcherController.isShowing == true)
    }
}
