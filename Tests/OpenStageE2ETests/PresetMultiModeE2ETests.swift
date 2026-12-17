@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@Suite("Preset Multi-Mode Layout E2E Tests", .serialized)
@MainActor
struct PresetMultiModeE2ETests {

    private func mainDisplay() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
    }

    private func seedTwoWindowHarness(
        prefix: String,
        initialMode: DefaultWindowMode = .native,
        frame1: CGRect = CGRect(x: 80, y: 110, width: 720, height: 540),
        frame2: CGRect = CGRect(x: 240, y: 180, width: 760, height: 560)
    ) async throws -> (
        harness: E2EM8AppHarness,
        stageID: StageID,
        win1: WindowID,
        win2: WindowID,
        pid1: pid_t,
        pid2: pid_t,
        monitor: MonitorSnapshot
    ) {
        let harness = E2EM8AppHarness(
            prefix: prefix,
            axGranted: true,
            screenRecordingGranted: true,
            enableLiveInputHooks: false,
            displays: mainDisplay()
        )
        let pid1: pid_t = 8101
        let pid2: pid_t = 8102
        let win1 = WindowID(81011)
        let win2 = WindowID(81021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pid1,
                bundleIdentifier: "com.apple.TextEdit",
                localizedName: "TextEdit",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pid2,
                bundleIdentifier: "com.apple.Terminal",
                localizedName: "Terminal",
                isRegularActivationPolicy: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: win1,
                pid: pid1,
                title: "Notes.txt",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: frame1,
                isMain: true,
                isFocused: true
            )
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: win2,
                pid: pid2,
                title: "zsh",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: frame2
            )
        ], for: pid2)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        if harness.container.stageManager.stage(for: stageID)?.mode != initialMode {
            try harness.container.stageManager.setStageMode(id: stageID, mode: initialMode)
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        return (harness, stageID, win1, win2, pid1, pid2, monitor)
    }

    private func axFrame(harness: E2EM8AppHarness, pid: pid_t, windowID: WindowID) throws -> CGRect {
        let windows = try harness.axClient.enumerateWindows(pid: pid)
        return try #require(windows.first(where: { $0.windowID == windowID })).frame
    }

    @Test("E2E-002-01: macOS Native Stage + Follow Stage snaps windows once, keeps drag freedom, shows zero overlays, and undoes cleanly")
    func nativeFollowStageOneShotSnapDragFreedomAndUndo() async throws {
        let preFrame1 = CGRect(x: 90, y: 120, width: 700, height: 520)
        let preFrame2 = CGRect(x: 310, y: 200, width: 740, height: 540)
        let (harness, stageID, win1, win2, pid1, pid2, monitor) = try await seedTwoWindowHarness(
            prefix: "e2e-002-native",
            initialMode: .native,
            frame1: preFrame1,
            frame2: preFrame2
        )
        defer { harness.cleanup() }

        harness.settingsViewModel.setPresetApplyTargetMode(.followStage)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID, onMonitor: monitor)

        let stage = try #require(harness.container.stageManager.stage(for: stageID))
        #expect(stage.mode == .native)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        #expect(harness.container.bspResizeOverlayController.activeModels.isEmpty)

        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
        #expect(harness.container.tileTreesByStageDisplay[sdKey] == nil)

        let snapped1 = try axFrame(harness: harness, pid: pid1, windowID: win1)
        let snapped2 = try axFrame(harness: harness, pid: pid2, windowID: win2)
        #expect(snapped1 != preFrame1)
        #expect(snapped2 != preFrame2)
        #expect(!snapped1.intersects(snapped2))

        // Simulate user freely dragging win1 after one-shot snap -> must stay free on non-forced retile!
        let customDraggedFrame = CGRect(x: 420, y: 220, width: 650, height: 480)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: win1,
                pid: pid1,
                title: "Notes.txt",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: customDraggedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pid1)
        await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let postRetile1 = try axFrame(harness: harness, pid: pid1, windowID: win1)
        #expect(postRetile1 == customDraggedFrame)

        // Undo restores pre-preset native frames
        await harness.container.performLayoutUndo()
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(try axFrame(harness: harness, pid: pid1, windowID: win1) == preFrame1)
        #expect(try axFrame(harness: harness, pid: pid2, windowID: win2) == preFrame2)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
    }

    @Test("E2E-002-02: TileGrid (bentoBox) preset seeds tab-less BSP tree, honors partial canvasBounds, supports divider resize, and undoes")
    func tileGridFollowStageAndPartialCanvasBoundsResizeAndUndo() async throws {
        let preFrame1 = CGRect(x: 60, y: 90, width: 680, height: 500)
        let preFrame2 = CGRect(x: 220, y: 160, width: 700, height: 520)
        let (harness, stageID, win1, win2, pid1, pid2, monitor) = try await seedTwoWindowHarness(
            prefix: "e2e-002-tilegrid",
            initialMode: .native,
            frame1: preFrame1,
            frame2: preFrame2
        )
        defer { harness.cleanup() }

        // Explicit TileGrid application from Native Stage using Centered Dual (partial canvasBounds)
        await harness.container.handlePresetSelectPreset(
            TabbedLayoutPresetStore.centeredDualPresetID,
            onMonitor: monitor,
            targetMode: .bentoBox
        )

        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        #expect(!harness.container.bspResizeOverlayController.activeModels.isEmpty)

        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
        let treeBeforeDrag = try #require(harness.container.tileTreesByStageDisplay[sdKey])
        #expect(Set(treeBeforeDrag.allWindowIDs) == Set([win1, win2]))
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey] == BentoPreset.centeredWideCanvasBounds)

        let safeArea = harness.container.effectiveLayoutSafeArea(for: monitor).safeArea
        let centeredDualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.centeredDualPresetID))
        let expectedCanvas = BentoLayoutSolver.resolvedCanvasRect(for: centeredDualPreset, in: safeArea)

        let gridFrame1 = try axFrame(harness: harness, pid: pid1, windowID: win1)
        let gridFrame2 = try axFrame(harness: harness, pid: pid2, windowID: win2)
        #expect(expectedCanvas.contains(gridFrame1))
        #expect(expectedCanvas.contains(gridFrame2))
        #expect(gridFrame1.minX > safeArea.minX) // Centered inset rather than full screen edge

        // Interactive BSP divider drag updates ratio and frames within centered canvas
        let splitHandle = try #require(harness.container.bspResizeOverlayController.activeModels.values.first)
        await harness.container.commitSplitResize(splitID: splitHandle.splitID, ratio: 0.35)

        let treeAfterDrag = try #require(harness.container.tileTreesByStageDisplay[sdKey])
        if case let .split(splitNode) = treeAfterDrag.root {
            #expect(abs(splitNode.ratio - 0.35) < 0.01)
        } else {
            Issue.record("Expected root split in TileTree after divider resize")
        }
        let resizedFrame1 = try axFrame(harness: harness, pid: pid1, windowID: win1)
        #expect(resizedFrame1.width < gridFrame1.width)
        #expect(expectedCanvas.contains(resizedFrame1))

        // Undo resize -> restores 50/50 centered dual; second undo -> restores pre-preset native stage & clears overrides
        await harness.container.performLayoutUndo()
        await harness.container.performLayoutUndo()
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey] == nil)
        #expect(try axFrame(harness: harness, pid: pid1, windowID: win1) == preFrame1)
        #expect(try axFrame(harness: harness, pid: pid2, windowID: win2) == preFrame2)
    }

    @Test("E2E-002-03: MenuBar, SnapWheel, and Settings honor precedence while legacy default preserves TabStack")
    func entryPointPrecedenceAndLegacyCompatibility() async throws {
        let (harness, stageID, _, _, _, _, _) = try await seedTwoWindowHarness(
            prefix: "e2e-002-precedence",
            initialMode: .native
        )
        defer { harness.cleanup() }

        // Default unconfigured presetApplyTargetMode == .tabbedLayout -> MenuBar switches native stage to TabStack
        #expect(harness.preferencesStore.presetApplyTargetMode == .tabbedLayout)
        harness.container.menuBarManager.onSelectBentoPreset?(TabbedLayoutPresetStore.dualSplitPresetID)
        try await Task.sleep(for: .milliseconds(80))
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(!harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        // Per-preset preferredMode (.native) overrides global .tabbedLayout via SnapWheel
        try harness.settingsViewModel.setBentoPresetPreferredMode(.native, presetID: TabbedLayoutPresetStore.dualSplitPresetID)
        let appliedSnapWheel = await harness.container.snapWheelController.onApplyBentoPreset?(TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(appliedSnapWheel == true)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        // Explicit targetMode (.bentoBox) overrides preset.preferredMode (.native)
        harness.settingsViewModel.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.dualSplitPresetID, targetMode: .bentoBox)
        try await Task.sleep(for: .milliseconds(80))
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .bentoBox)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        // Smoke render BentoBoxSettingsPanel in both languages
        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            harness.settingsViewModel.setLanguageOverride(lang)
            let hosting = NSHostingView(rootView: BentoBoxSettingsPanel(viewModel: harness.settingsViewModel))
            hosting.frame = CGRect(x: 0, y: 0, width: 760, height: 640)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.height > 0)
        }
    }

    @Test("E2E-002-04: Dual-display per-display mode overrides and scoped onMonitor preset application preserve sibling monitor & undo cleanly")
    func dualDisplayFollowStageAndScopedMonitorPresetIsolation() async throws {
        let displays = [
            mainDisplay()[0],
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary Ultrawide",
                appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = E2EM8AppHarness(
            prefix: "e2e-002-dual-display",
            axGranted: true,
            screenRecordingGranted: true,
            enableLiveInputHooks: false,
            displays: displays
        )
        defer { harness.cleanup() }

        let pid1: pid_t = 8201
        let pid2: pid_t = 8202
        let w1 = WindowID(82011)
        let w2 = WindowID(82012)
        let w3 = WindowID(82021)
        let w4 = WindowID(82022)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "M1-1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 120, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "M1-2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 240, y: 160, width: 700, height: 500))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid2, title: "M2-1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2040, y: 100, width: 760, height: 520)),
            AXWindowSnapshot(windowID: w4, pid: pid2, title: "M2-2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2240, y: 180, width: 760, height: 520))
        ], for: pid2)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        let monitors = harness.container.monitorManager.connectedMonitors()
        #expect(monitors.count == 2)
        let mon1 = monitors[0]
        let mon2 = monitors[1]
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon1.stableKey)
        let sdKey2 = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon2.stableKey)

        // Monitor 1 stays .native while Monitor 2 overrides to .bentoBox; targetMonitor == nil + Follow Stage
        try harness.container.stageManager.setStageMode(id: stageID, mode: .native)
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: mon2.stableKey)
        harness.preferencesStore.displayModeOverrides = harness.container.windowBehaviorRules.allDisplayModeOverrides()
        harness.settingsViewModel.setPresetApplyTargetMode(.followStage)

        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID, onMonitor: nil)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.tileTreesByStageDisplay[sdKey1] == nil)
        #expect(Set(harness.container.tileTreesByStageDisplay[sdKey2]?.allWindowIDs ?? []) == Set([w3, w4]))

        // Scoped onMonitor: mon1 with explicit Centered Dual (.bentoBox) must keep mon2's tree untouched and set mon1 override
        let tree2Before = try #require(harness.container.tileTreesByStageDisplay[sdKey2])
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.centeredDualPresetID, onMonitor: mon1, targetMode: .bentoBox)

        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon1.stableKey] == .bentoBox)
        #expect(harness.container.tileTreesByStageDisplay[sdKey2] == tree2Before)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey1] == BentoPreset.centeredWideCanvasBounds)

        // Undo restores mon1 override back to nil without disturbing mon2
        await harness.container.performLayoutUndo()
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides()[mon1.stableKey] == nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey1] == nil)
        #expect(harness.container.tileTreesByStageDisplay[sdKey2] == tree2Before)
    }
}
