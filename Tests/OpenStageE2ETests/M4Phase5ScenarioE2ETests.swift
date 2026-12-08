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
import Testing

@Suite("Milestone M4 (Phase 5): Features #22, #23, and #24 End-to-End Scenarios", .serialized)
@MainActor
struct M4Phase5ScenarioE2ETests {

    @Test("E2E-F22: Horizontal StagesBar hit-testing, Option-drag share, independent per-stage frames, and Remove without closing OS window")
    func e2eFeature22OptionDragSharePerStageFramesAndRemoveInvariant() async throws {
        let harness = E2EM8AppHarness(prefix: "e2e-f22")
        defer { harness.cleanup() }

        let pid: pid_t = 5220
        let winID = WindowID(52201)
        let s1Frame = CGRect(x: 40, y: 60, width: 700, height: 600)
        let s2Frame = CGRect(x: 780, y: 80, width: 720, height: 620)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid,
                bundleIdentifier: "com.openstage.e2e.f22",
                localizedName: "EditorApp",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: winID,
                pid: pid,
                title: "Notes.md",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: s1Frame,
                isMain: true,
                isFocused: true
            )
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Docs", mode: .native, switchToNewStage: false)

        // Verify horizontal (.top / .bottom) StagesBar card hit-testing resolves all cards cleanly.
        let horizontalCards = [
            StageCardViewModel(id: stage1.id, name: stage1.name, mode: stage1.mode, orderIndex: 0, isActive: true, isPinned: false, windows: []),
            StageCardViewModel(id: stage2.id, name: stage2.name, mode: stage2.mode, orderIndex: 1, isActive: false, isPinned: false, windows: [])
        ]
        let topPanelFrame = CGRect(x: 400, y: 980, width: 400, height: 96)
        #expect(AppContainer.stagesBarCardID(atAppKitPoint: CGPoint(x: 450, y: 1020), panelFrame: topPanelFrame, cards: horizontalCards, edge: .top) == stage1.id)
        #expect(AppContainer.stagesBarCardID(atAppKitPoint: CGPoint(x: 750, y: 1020), panelFrame: topPanelFrame, cards: horizontalCards, edge: .top) == stage2.id)

        // Option-drag share via StagesBarController shares without removing from Stage 1 and never switches stages.
        harness.container.stagesBarController.currentModifierFlagsProvider = { .option }
        let payload = StagesBarDragPayload(windowID: winID, sourceStageID: stage1.id)
        let didShare = await harness.container.stagesBarController.handleDrop(payload, ontoStage: stage2.id)
        #expect(didShare == true)
        #expect(harness.container.stageManager.stagesContaining(windowID: winID).count == 2)
        #expect(harness.container.stageManager.activeStageID == stage1.id)

        // Update Stage 2 frame and verify switch restores Stage 2 frame while keeping Stage 1's frame untouched.
        harness.container.stageManager.updateWindowFrameRecord(winID, inStageID: stage2.id, frame: PersistedRect(s2Frame))
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID)?.frame == s2Frame)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windowRecords[winID]?.lastKnownFrame == PersistedRect(s1Frame))

        // Switch back to Stage 1 restores s1Frame.
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID)?.frame == s1Frame)

        // Remove from Stage 2 leaves window intact in Stage 1 and never calls closeWindow.
        try await harness.container.stageManager.removeWindow(winID, fromStageID: stage2.id)
        #expect(harness.container.stageManager.stagesContaining(windowID: winID).map(\.id) == [stage1.id])
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID) != nil)
        #expect(!harness.axClient.closedWindows.contains(winID))
    }

    @Test("E2E-F23: Per-display spacing override honored over global snapGap, TabStack facing-pane display crossing, and Forget Display cleanup")
    func e2eFeature23PerDisplaySpacingCrossingAndForgetDisplay() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Primary Left",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Secondary Right",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "e2e-f23", displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 5230
        let wLeft = WindowID(52301)
        let wRightExist = WindowID(52302)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.f23", localizedName: "WorkApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wLeft, pid: pid, title: "LeftWin", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wRightExist, pid: pid, title: "RightExisting", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2500, y: 120, width: 700, height: 600))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        #expect(monitors.count == 2)
        let mon1 = try #require(monitors.first(where: { $0.displayID == 1 }))
        let mon2 = try #require(monitors.first(where: { $0.displayID == 2 }))

        // Per-display spacing override must NOT be clobbered by global snapGap = 24.
        harness.container.preferencesStore.snapGap = 24
        try harness.container.displaySpacingConfig.setRule(
            DisplaySpacingRule(outerInsets: DisplayEdgeInsets(top: 12, left: 12, bottom: 12, right: 12), innerGap: 6),
            forStableKey: mon2.stableKey
        )
        _ = await harness.container.monitorManager.notifyMetadataChanged()
        #expect(harness.container.effectiveSnapSpacingOverride(for: mon2)?.innerGap == 6.0)
        #expect(harness.container.effectiveSnapSpacingOverride(for: mon1)?.innerGap == 24.0)

        // Put active Stage into .tabbedLayout with a 2-pane split preset on Monitor 2 and cross wLeft rightward.
        let stage1 = try #require(harness.container.stageManager.activeStage)
        let twoPanePreset = try #require(
            harness.container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.paneCount == 2 })
        )
        try harness.container.tabbedPresetStore.assignPreset(twoPanePreset.id, to: stage1.id)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        // Move wLeft eastward into Monitor 2 -> lands in the leftmost (facing) pane on Monitor 2!
        let moved = await harness.container.moveWindow(
            wLeft,
            toDisplayKey: mon2.stableKey,
            crossingDirection: .right,
            targetSnapZone: .leftHalf
        )
        #expect(moved == true)
        try await Task.sleep(for: .milliseconds(80))

        let movedFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wLeft)?.frame)
        #expect(mon2.frame.contains(CGPoint(x: movedFrame.midX, y: movedFrame.midY)))
        // Leftmost pane minX matches Monitor 2 left inset (1440 + 12 = 1452).
        #expect(abs(movedFrame.minX - (mon2.visibleFrame.minX + 12.0)) <= 4.0)

        // Disconnect Monitor 2, write per-display metadata + nickname, verify Forget Display cleans ALL stores.
        try harness.container.monitorNicknameStore.setNickname("Studio 5K", forStableKey: mon2.stableKey)
        harness.container.preferencesStore.excludedDisplayKeys = [mon2.stableKey]
        harness.container.preferencesStore.pinnedDisplayKeys = [mon2.stableKey]
        harness.container.preferencesStore.displayModeOverrides = [mon2.stableKey: .bentoBox]
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: mon2.stableKey)
        harness.displayScreenReader.setDisplays([displays[0]])
        _ = await harness.container.monitorManager.refresh()

        let settingsVM = harness.container.settingsViewModel
        settingsVM.forgetDisconnectedDisplay(displayKey: mon2.stableKey)
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: mon2.stableKey) == nil)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: mon2.stableKey) == nil)
        #expect(!harness.container.preferencesStore.excludedDisplayKeys.contains(mon2.stableKey))
        #expect(!harness.container.preferencesStore.pinnedDisplayKeys.contains(mon2.stableKey))
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon2.stableKey] == nil)
        #expect(harness.container.knownDisplayHistoryStore.record(forDisplayKey: mon2.stableKey) == nil)
    }

    @Test("E2E-F24: Capture Saved Workspace, bind single-key EventTap hotkey, URL restore triggers -1743 HUD recovery + retry + Undo rollback")
    func e2eFeature24WorkspaceCaptureSingleKeyRestoreHUDAndUndo() async throws {
        let harness = E2EM8AppHarness(prefix: "e2e-f24")
        defer { harness.cleanup() }

        let pid: pid_t = 5240
        let safariWin = WindowID(52401)
        let safariFrame = CGRect(x: 60, y: 80, width: 960, height: 680)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: safariWin, pid: pid, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: safariFrame, isMain: true, isFocused: true)
        ], for: pid)

        // Capture returns 1 Safari tab.
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tDocs\nOS_TAB\t1\t1\thttps://swift.org\tSwift\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let captured = try #require(
            await harness.container.captureSavedWorkspace(name: "Swift Docs")
        )
        let settingsVM = harness.container.settingsViewModel
        let singleKeyK = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        settingsVM.updateWorkspaceHotkey(singleKeyK, id: captured.id)

        // Single-key workspace hotkey is NOT registered in Carbon; routed exclusively via EventTap.
        #expect(!harness.carbonHotKeyManager.registrations.values.contains(singleKeyK))
        #expect(harness.container.savedSetupLibrary.setup(id: captured.id)?.hotkey == PersistedKeyComboRecord(keyCode: singleKeyK.keyCode, modifiersRawValue: 0))

        // Modify live window frame so restore moves it back, and queue -1743 Automation denial on Safari tab restore.
        _ = try harness.axClient.setWindowFrame(CGRect(x: 200, y: 200, width: 500, height: 400), pid: pid, windowID: safariWin)
        await harness.container.windowTracker.refreshAll()
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "",
                stderr: "Not authorized to send Apple events to Safari (-1743)",
                terminationStatus: 1
            )
        )

        // Trigger restore via URLSchemeRouter -> AppContainer.restoreSavedWorkspace -> HUD surfaces -1743 recovery.
        let url = try #require(URL(string: "openstage://workspace/restore?name=Swift%20Docs"))
        _ = try harness.urlRouter.route(url, using: harness.container)
        let restoreDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < restoreDeadline {
            let appliedFrame = try harness.axClient.readWindowSnapshot(pid: pid, windowID: safariWin)?.frame
            if harness.container.workspaceRestoreHUDController.isShowing
                && harness.container.workspaceRestoreHUDController.deniedBrowserBundleIDs == ["com.apple.Safari"]
                && appliedFrame == safariFrame {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(harness.container.workspaceRestoreHUDController.isShowing == true)
        #expect(harness.container.workspaceRestoreHUDController.deniedBrowserBundleIDs == ["com.apple.Safari"])
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: safariWin)?.frame == safariFrame)

        // Grant permission & retry browser tabs from HUD -> clears denial banner.
        harness.appleScriptExecutor.enqueueResult(AppleScriptExecutionResult(stdout: "OK", stderr: "", terminationStatus: 0))
        await harness.container.workspaceRestoreHUDController.triggerRetryDeniedBrowsers()
        #expect(harness.container.workspaceRestoreHUDController.deniedBrowserBundleIDs.isEmpty)

        // Clickable Undo in HUD rolls back frame cleanly!
        await harness.container.workspaceRestoreHUDController.triggerUndo()
        #expect(harness.container.workspaceRestoreHUDController.didCompleteUndo == true)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: safariWin)?.frame == CGRect(x: 200, y: 200, width: 500, height: 400))
    }

    @Test("E2E-F22-R2: Switcher byStage commits Stage 2 on shared window and StagesBar removeWindow retiles active Stage")
    func e2eFeature22RegressionSwitcherByStageAndStagesBarRetile() async throws {
        let harness = E2EM8AppHarness(prefix: "e2e-f22-r2")
        defer { harness.cleanup() }

        let pid: pid_t = 5250
        let wShared = WindowID(52501)
        let wPeer = WindowID(52502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.f22r2", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wShared, pid: pid, title: "Shared", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 650, height: 520), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wPeer, pid: pid, title: "Peer", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 720, y: 40, width: 650, height: 520))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStage)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        try await harness.container.stageManager.shareWindow(wShared, toStageID: s2.id)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s1.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let mon = try #require(harness.container.activeNonMirroredMonitors().first)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: s1.id, displayKey: mon.stableKey)

        // Removing wShared via StagesBar cleans up Stage 1 pane layout state and keeps wShared in Stage 2.
        #expect(await harness.container.stagesBarController.removeWindow(wShared, fromStage: s1.id) == true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey1]?.values.contains(where: { $0.windowIDs.contains(wShared) }) == false)

        // Re-share wShared to Stage 1, open Switcher in .byStage, select Stage 2 entry and commit -> switches to Stage 2.
        try await harness.container.stageManager.shareWindow(wShared, toStageID: s1.id)
        harness.container.switcherController.setGroupingMode(.byStage)
        #expect(harness.container.switcherController.show(scope: .allWindows, interactive: true) == true)
        let s2Item = try #require(
            harness.container.switcherController.flattenedItems.first(where: { $0.windowID == wShared && $0.stageID == s2.id })
        )
        harness.container.switcherController.selectItem(s2Item.selectionKey, interactive: true)
        let committed = await harness.container.switcherController.commitSelection()
        #expect(committed == wShared)
        #expect(harness.container.stageManager.activeStageID == s2.id)
    }

    @Test("E2E-F23-R2: BentoBox cross-display facing side, global snapGap parity, and ShortcutAction.saveCurrentWorkspace pane capture")
    func e2eFeature23And24Regression() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Left",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                primaryDisplayHeight: 900,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Right",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
                primaryDisplayHeight: 900,
                isMain: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "e2e-f23-r2", displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 5260
        let wL = WindowID(52601)
        let wR = WindowID(52602)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wL, pid: pid, title: "LeftDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 600, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wR, pid: pid, title: "RightDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1520, y: 60, width: 600, height: 500))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingPreferFocusedLeaf = true
        harness.container.preferencesStore.snapGap = 12
        harness.container.syncTilingAndSpringPreferences()
        await harness.container.windowTracker.refreshAll()
        await harness.container.dispatchShortcutAction(.setModeBentoBox)

        let monitors = harness.container.activeNonMirroredMonitors()
        let monRight = try #require(monitors.first(where: { $0.displayID == 2 }))
        #expect(await harness.container.moveWindow(wL, toDisplayKey: monRight.stableKey, crossingDirection: .right, targetSnapZone: .leftHalf) == true)
        let movedL = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wL)?.frame)
        let stayedR = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wR)?.frame)
        #expect(movedL.midX < monRight.frame.midX)
        #expect(abs((stayedR.minX - movedL.maxX) - 12.0) <= 1.0)

        // Switch to TabbedLayout and save via ShortcutAction.saveCurrentWorkspace -> panes & browser outcomes preserved.
        let active = try #require(harness.container.stageManager.activeStage)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: active.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )
        await harness.container.dispatchShortcutAction(.saveCurrentWorkspace)
        let saved = try #require(harness.container.savedSetupLibrary.allSetups().first)
        #expect(!saved.stages[0].panes.isEmpty)
        #expect(harness.container.settingsViewModel.deniedBrowserAutomationBundleIDs == ["com.apple.Safari"])
    }
}
