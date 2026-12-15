import AppKit
import Combine
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

/// Domain coordinator dispatching all 66 global `ShortcutAction` commands (P3-5).
extension AppContainer {
    // MARK: - Complete 65-Action Dispatcher

    public func dispatchShortcutAction(_ action: ShortcutAction) async {
        lastDispatchedShortcutAction = action

        switch action {
        // Stages (12)
        case .nextStage:
            _ = try? await stageManager.switchToNextStage(reason: .shortcut)
        case .previousStage:
            _ = try? await stageManager.switchToPreviousStage(reason: .shortcut)
        case .lastStage:
            _ = try? await stageManager.switchToLastStage(reason: .shortcut)
        case .createStage:
            await ensureLiveDesktopWindowsTracked()
            let name = "Stage \(stageManager.stages.count + 1)"
            let primaryDisplayKey = activeMonitor(for: activeFocusedWindowID())?.stableKey
                ?? focusedTargetStage()?.primaryDisplayKey
            _ = try? await stageManager.createStage(
                name: name,
                mode: preferencesStore.defaultWindowMode,
                primaryDisplayKey: primaryDisplayKey,
                switchToNewStage: true
            )
        case .closeStage:
            if let targetID = focusedTargetStage()?.id ?? stageManager.activeStageID {
                _ = await deleteStageWithUndo(id: targetID, confirmIfNeeded: true)
            }
        case .renameStage:
            _ = settingsWindowController.show(panel: .stages)
        case .toggleStagesBar:
            pruneDeadStageWindows()
            stagesBarController.toggle()
        case .switchToStage1:
            _ = try? await stageManager.switchToStage(atIndex: 0, reason: .shortcut)
        case .switchToStage2:
            _ = try? await stageManager.switchToStage(atIndex: 1, reason: .shortcut)
        case .switchToStage3:
            _ = try? await stageManager.switchToStage(atIndex: 2, reason: .shortcut)
        case .switchToStage4:
            _ = try? await stageManager.switchToStage(atIndex: 3, reason: .shortcut)
        case .switchToStage5:
            _ = try? await stageManager.switchToStage(atIndex: 4, reason: .shortcut)

        // Move Window to Stage (6)
        case .moveFocusedWindowToNextStage:
            await moveFocusedWindow(offset: 1)
        case .moveFocusedWindowToPreviousStage:
            await moveFocusedWindow(offset: -1)
        case .moveFocusedWindowToNewStage:
            if let wid = activeFocusedWindowID() {
                let sourceDisplayKey = activeMonitor(for: wid)?.stableKey
                let stage = try? await stageManager.createStage(
                    name: "Stage \(stageManager.stages.count + 1)",
                    mode: preferencesStore.defaultWindowMode,
                    primaryDisplayKey: sourceDisplayKey,
                    switchToNewStage: false
                )
                if let stage {
                    await moveSingleWindow(wid, toStageID: stage.id)
                    if preferencesStore.stageSwitchOnSend {
                        let scope = sourceDisplayKey.map(StageSwitchScope.display)
                            ?? stageManager.recommendedWindowFocusSwitchScope(forWindowID: wid, inStageID: stage.id)
                        _ = try? await stageManager.switchToStage(stage.id, scope: scope, reason: .shortcut)
                    }
                }
            }
        case .moveFocusedWindowToStage1:
            await moveFocusedWindow(toStageIndex: 0)
        case .moveFocusedWindowToStage2:
            await moveFocusedWindow(toStageIndex: 1)
        case .moveFocusedWindowToStage3:
            await moveFocusedWindow(toStageIndex: 2)

        // 16-Zone Snap (16)
        case .snapLeftHalf, .snapRightHalf, .snapTopHalf, .snapBottomHalf,
             .snapTopLeftQuarter, .snapTopRightQuarter, .snapBottomLeftQuarter, .snapBottomRightQuarter,
             .snapLeftThird, .snapCenterThird, .snapRightThird,
             .snapLeftTwoThirds, .snapCenterTwoThirds, .snapRightTwoThirds,
             .snapMaximize, .snapCenter, .snapAlmostMaximize:
            if let zone = SnapZone(shortcutAction: action) {
                await applySnapZone(zone)
            }

        // Tiling / BSP & Layout Modes (14)
        case .setModeNative:
            await applyActiveStageMode(.native)
        case .setModeBentoBox:
            await applyActiveStageMode(.bentoBox)
        case .setModeTabbedLayout:
            await applyActiveStageMode(.tabbedLayout)
        case .cycleWindowMode:
            if let active = focusedTargetStage() {
                let all = DefaultWindowMode.allCases
                let idx = all.firstIndex(of: active.mode) ?? 0
                let next = all[(idx + 1) % all.count]
                await applyActiveStageMode(next)
            }
        case .retileStage:
            await retileActiveStage(forceInNativeMode: true)
        case .toggleAutoTile:
            preferencesStore.tilingAutoBSPEnabled.toggle()
            syncTilingAndSpringPreferences()
            if preferencesStore.tilingAutoBSPEnabled {
                await retileActiveStage()
            } else {
                await cleanupNativeTilingAndRestoreFrames()
            }
        case .focusTileLeft:
            await focusTile(direction: .left)
        case .focusTileRight:
            await focusTile(direction: .right)
        case .focusTileUp:
            await focusTile(direction: .up)
        case .focusTileDown:
            await focusTile(direction: .down)
        case .swapTileLeft:
            await swapTile(direction: .left)
        case .swapTileRight:
            await swapTile(direction: .right)
        case .swapTileUp:
            await swapTile(direction: .up)
        case .swapTileDown:
            await swapTile(direction: .down)

        // Tile Sizing, Undo, Rules & Display Move (7)
        case .growFocusedTile:
            await adjustFocusedTile(grow: true)
        case .shrinkFocusedTile:
            await adjustFocusedTile(grow: false)
        case .undoLayout:
            await performLayoutUndo()
        case .reflowAsGrid:
            await performReflowAsGrid()
        case .raiseFloats:
            await performRaiseFloats()
        case .toggleWindowFloat:
            if let wid = activeFocusedWindowID() {
                let beforeDecision = windowBehaviorDecision(for: wid)
                _ = windowBehaviorRules.toggleWindowFloat(wid)
                await applyWindowBehaviorTransition(for: wid, beforeDecision: beforeDecision)
            }
        case .toggleWindowTileIgnore:
            if let wid = activeFocusedWindowID() {
                let beforeDecision = windowBehaviorDecision(for: wid)
                _ = windowBehaviorRules.toggleWindowTileIgnore(wid)
                await applyWindowBehaviorTransition(for: wid, beforeDecision: beforeDecision)
            }
        case .moveWindowToNextDisplay:
            await moveFocusedWindowToAdjacentDisplay(delta: 1)
        case .moveWindowToPreviousDisplay:
            await moveFocusedWindowToAdjacentDisplay(delta: -1)

        // Window Lifecycle & Tabs (4)
        case .minimizeFocusedWindow:
            if let wid = activeFocusedWindowID() {
                await minimizeWindowViaAXThread(wid)
            }
        case .closeFocusedWindow:
            if let wid = activeFocusedWindowID() {
                try? await windowAccessibility.closeWindow(wid)
            }
        case .nextTabInPane:
            await cyclePaneTab(next: true)
        case .previousTabInPane:
            await cyclePaneTab(next: false)

        // Overlays, Switcher, Workspace, AI & Settings (6)
        case .showSwitcher:
            _ = switcherController.handleShortcutAction(.showSwitcher)
        case .showAppWindowsSwitcher:
            _ = switcherController.handleShortcutAction(.showAppWindowsSwitcher)
        case .showSnapWheel:
            _ = snapWheelController.toggle()
        case .openAIStaging:
            _ = aiStagingPanelController.show()
        case .saveCurrentWorkspace:
            let name = "Workspace \(savedSetupLibrary.allSetups().count + 1)"
            _ = await captureSavedWorkspace(name: name)
            settingsViewModel.syncFromLiveStores()
        case .openSettings:
            _ = settingsWindowController.show(panel: nil)
        }
    }

}
