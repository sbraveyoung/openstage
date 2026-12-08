@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 2 Multi-Display & Live Auto-Retile Layout E2E Tests (Feature #5)", .serialized)
@MainActor
struct Phase2MultiDisplayLayoutE2ETests {

    // MARK: - Tier 1: Functional (P2-F05-01..03)

    @Test("T1-F05-01 (P2-F05-01): Per-monitor displayModeOverrides retile each display independently")
    func perMonitorDisplayModeOverridesRetileIndependently() async throws {
        let harness = E2EM8AppHarness(prefix: "p2f0501")
        defer { harness.cleanup() }

        let pid: pid_t = 1100
        let wMain1 = WindowID(11001)
        let wMain2 = WindowID(11002)
        let wExt1 = WindowID(11003)
        let wExt2 = WindowID(11004)
        let mainNative1 = CGRect(x: 40, y: 60, width: 640, height: 480)
        let mainNative2 = CGRect(x: 720, y: 60, width: 640, height: 480)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.layout", localizedName: "LayoutApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain1, pid: pid, title: "Main1", role: "AXWindow", subrole: "AXStandardWindow", frame: mainNative1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMain2, pid: pid, title: "Main2", role: "AXWindow", subrole: "AXStandardWindow", frame: mainNative2),
            AXWindowSnapshot(windowID: wExt1, pid: pid, title: "Ext1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1960, y: 60, width: 900, height: 600)),
            AXWindowSnapshot(windowID: wExt2, pid: pid, title: "Ext2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2860, y: 60, width: 900, height: 600))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        for wid in [wMain1, wMain2, wExt1, wExt2] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)
        }

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first { $0.isMain })
        let extMon = try #require(monitors.first { !$0.isMain })

        // Stage stays .native; override Monitor 2 -> .bentoBox via SettingsViewModel (does not force BSP on .native Monitor 1).
        harness.container.settingsViewModel.setDisplayModeOverride(.bentoBox, forStableKey: extMon.stableKey)
        for _ in 0..<25 where harness.axClient.setFrameHistory.contains(where: { $0.windowID == wExt1 || $0.windowID == wExt2 }) == false {
            try await Task.sleep(for: .milliseconds(20))
        }

        let extWrites = harness.axClient.setFrameHistory.filter { $0.windowID == wExt1 || $0.windowID == wExt2 }
        #expect(!extWrites.isEmpty)
        for write in extWrites {
            #expect(extMon.safeAreaFrame.contains(write.frame) || extMon.frame.intersects(write.frame))
            #expect(!mainMon.frame.intersects(write.frame))
        }
        // Main monitor remained .native (Auto-BSP off) so its windows preserved their exact native frames.
        #expect((try? harness.axClient.readWindowSnapshot(pid: pid, windowID: wMain1))?.frame == mainNative1)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pid, windowID: wMain2))?.frame == mainNative2)

        // Now set Monitor 1 -> .bentoBox and Monitor 2 -> .tabbedLayout (which reserves >= 30pt tab bar height).
        harness.container.settingsViewModel.setDisplayModeOverride(.bentoBox, forStableKey: mainMon.stableKey)
        harness.container.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: extMon.stableKey)
        await harness.container.dispatchShortcutAction(.retileStage)

        let mainFinal1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMain1 }?.frame)
        let mainFinal2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMain2 }?.frame)
        let extFinal1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wExt1 }?.frame)
        let extFinal2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wExt2 }?.frame)

        #expect(mainMon.safeAreaFrame.contains(mainFinal1))
        #expect(mainMon.safeAreaFrame.contains(mainFinal2))
        #expect(extMon.safeAreaFrame.contains(extFinal1))
        #expect(extMon.safeAreaFrame.contains(extFinal2))
        #expect(extFinal1.minY >= extMon.safeAreaFrame.minY + 30)
    }

    @Test("T1-F05-02 (P2-F05-02): Live auto-retile reacts to window open/close and monitor hotplug without pushing undo")
    func liveAutoRetileOnWindowOpenCloseAndMonitorHotplug() async throws {
        let harness = E2EM8AppHarness(prefix: "p2f0502")
        defer { harness.cleanup() }

        let pid: pid_t = 1200
        let w1 = WindowID(12001)
        let w2 = WindowID(12002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.autoretile", localizedName: "AutoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "A1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 50, y: 60, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let undoCountBefore = harness.container.layoutUndoStack.undoCount

        // 1. Open w2 dynamically -> 100ms debounced auto-retile tiles w2 without pushing undo.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "A1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 50, y: 60, width: 600, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "A2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 120, width: 600, height: 400))
        ], for: pid)
        await harness.container.windowTracker.refreshAll()

        for _ in 0..<40 where harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 }) == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let w2TiledFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 })?.frame)
        let w1SplitFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame)
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBefore)

        // 2. Close w2 -> auto-retile updates Bento pane overlays so only 1 window tab remains (zero empty-pane crash, no undo).
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "A1", role: "AXWindow", subrole: "AXStandardWindow", frame: w1SplitFrame, isMain: true, isFocused: true)
        ], for: pid)
        await harness.container.windowTracker.refreshAll()

        for _ in 0..<40 {
            let totalTabs = harness.container.presetPaneTabOverlayController.activeModels.values.reduce(0) { $0 + $1.tabs.count }
            if totalTabs == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let remainingTabs = harness.container.presetPaneTabOverlayController.activeModels.values.reduce(0) { $0 + $1.tabs.count }
        #expect(remainingTabs == 1)
        #expect(w2TiledFrame.width > 0)
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBefore)

        // 3. Hotplug display topology change (shrink main monitor width) -> 120ms debounced topology auto-retile.
        let countBeforeHotplug = harness.axClient.setFrameHistory.count
        let shrunkMain = RawDisplayInfo(
            displayID: 101,
            localizedName: "Shrunk Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            appKitVisibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 775),
            primaryDisplayHeight: 800,
            backingScaleFactor: 2.0,
            isMain: true
        )
        harness.displayScreenReader.setDisplays([shrunkMain])
        await harness.container.monitorManager.refresh()

        for _ in 0..<40 where harness.axClient.setFrameHistory.count == countBeforeHotplug {
            try await Task.sleep(for: .milliseconds(25))
        }
        let hotpluggedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame)
        #expect(hotpluggedFrame.width <= 1280)
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBefore)
    }

    @Test("T1-F05-03 (P2-F05-03 part 1): Inactive-stage .native restore and Bento preset switch pane state reset")
    func inactiveStageNativeRestoreAndBentoPresetReset() async throws {
        let harness = E2EM8AppHarness(prefix: "p2f0503a")
        defer { harness.cleanup() }

        let pid: pid_t = 1300
        let w1 = WindowID(13001)
        let w2 = WindowID(13002)
        let w3 = WindowID(13003)
        let originalNative1 = CGRect(x: 150, y: 150, width: 700, height: 500)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.restore", localizedName: "RestoreApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Doc1", role: "AXWindow", subrole: "AXStandardWindow", frame: originalNative1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "Doc2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 200, width: 600, height: 420)),
            AXWindowSnapshot(windowID: w3, pid: pid, title: "Doc3", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 260, y: 240, width: 600, height: 420))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: true)
        for wid in [w1, w2, w3] {
            _ = try await harness.container.stageManager.moveWindow(wid, toStageID: stage2.id)
        }

        // Transition Stage 2 .native -> .tabbedLayout while active (captures savedNativeFrames).
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let tiledFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        #expect(tiledFrame != originalNative1)

        // Verify preset switch resets activeModels to the new preset's pane IDs.
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage2.id, persist: true)
        try harness.container.stageManager.setStageMode(id: stage2.id, mode: .tabbedLayout)
        let dualPaneIDs = Set(try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)?.rootNode.allPaneIDs))
        for _ in 0..<25 where Set(harness.container.presetPaneTabOverlayController.activeModels.keys) != dualPaneIDs {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == dualPaneIDs)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.bentoTrioPresetID, to: stage2.id, persist: true)
        try harness.container.stageManager.setStageMode(id: stage2.id, mode: .tabbedLayout)
        let trioPaneIDs = Set(try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID)?.rootNode.allPaneIDs))
        for _ in 0..<25 where Set(harness.container.presetPaneTabOverlayController.activeModels.keys) != trioPaneIDs {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == trioPaneIDs)
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys).isDisjoint(with: dualPaneIDs))

        // Switch away to Stage 1, mark Stage 2 .native while inactive, then switch back -> pre-Bento frame restored.
        _ = try await harness.container.stageManager.switchToStage(stage1ID, reason: .userAction)
        try harness.container.stageManager.setStageMode(id: stage2.id, mode: .native)
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)

        for _ in 0..<25 where harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame != originalNative1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame == originalNative1)
    }

    @Test("T1-F05-04 (P2-F05-03 part 2): Post-animation Z-order raise executes after spring convergence in .bentoBox and .tabbedLayout")
    func postAnimationZOrderRaiseForBentoAndTabbed() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let harness = E2EM8AppHarness(prefix: "p2f0503b")
        defer { harness.cleanup() }

        let pid: pid_t = 1500
        let w1 = WindowID(15001)
        let w2 = WindowID(15002)
        let w3 = WindowID(15003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.raise", localizedName: "RaiseApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "R1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 600, height: 400)),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "R2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 140, y: 40, width: 600, height: 400)),
            AXWindowSnapshot(windowID: w3, pid: pid, title: "R3", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 240, y: 40, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = true
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        for wid in [w1, w2, w3] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)
        }

        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let bentoRaisesBefore = harness.axClient.raisedWindows.count
        #expect(harness.container.tileAnimator.isAnimating == true)

        for _ in 0..<240 where harness.container.tileAnimator.isAnimating {
            harness.container.tileAnimator.step(dt: 1.0 / 60.0)
            await Task.yield()
        }
        #expect(harness.container.tileAnimator.isAnimating == false)
        for _ in 0..<100 where harness.axClient.raisedWindows.count < bentoRaisesBefore + 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.raisedWindows.count >= bentoRaisesBefore + 2)
        #expect(harness.axClient.raisedWindows.last == w3)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let tabbedRaisesBefore = harness.axClient.raisedWindows.count
        for _ in 0..<240 where harness.container.tileAnimator.isAnimating {
            harness.container.tileAnimator.step(dt: 1.0 / 60.0)
            await Task.yield()
        }
        #expect(harness.container.tileAnimator.isAnimating == false)
        for _ in 0..<100 where harness.axClient.raisedWindows.count < tabbedRaisesBefore + 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.raisedWindows.count >= tabbedRaisesBefore + 2)
        #expect(harness.axClient.raisedWindows.last == w3)
    }

    // MARK: - Tier 2: Boundary & Negative Paths

    @Test("T2-F05-01: Frame-only window updates do not trigger recursive auto-retile storms")
    func frameOnlyUpdateDoesNotLoopAutoRetile() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f0501")
        defer { harness.cleanup() }

        let pid: pid_t = 1600
        let w1 = WindowID(16001)
        let w2 = WindowID(16002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.e2e.noloop", localizedName: "NoLoopApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "NL1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 50, y: 60, width: 600, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "NL2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 350, y: 60, width: 600, height: 400))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stageID)
        await harness.container.dispatchShortcutAction(.setModeBentoBox)

        let countAfterInitialRetile = harness.axClient.setFrameHistory.count

        // Emit pure frame drift on same monitor -> auto-retile must NOT re-fire.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "NL1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 70, y: 75, width: 615, height: 405), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "NL2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 365, y: 75, width: 615, height: 405))
        ], for: pid)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(200))

        #expect(harness.axClient.setFrameHistory.count == countAfterInitialRetile)
    }

    @Test("T2-F05-02: Unknown display override keys and empty-window Bento stages degrade cleanly")
    func unknownDisplayOverrideAndEmptyStageRetileBoundary() async throws {
        let harness = E2EM8AppHarness(prefix: "t2f0502")
        defer { harness.cleanup() }

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: "NONEXISTENT-DISPLAY-KEY")
        #expect(harness.container.windowBehaviorRules.resolvedDisplayMode(for: "NONEXISTENT-DISPLAY-KEY") == .bentoBox)

        // Retiling an empty stage in .bentoBox produces zero AX writes and empty-launcher pane overlays.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.axClient.setFrameHistory.isEmpty)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.values.allSatisfy {
            $0.tabs.isEmpty && $0.launcherState.isEmpty
        })

        // Assigning an unknown preset UUID throws cleanly without clearing valid state.
        let stageID = try #require(harness.container.stageManager.activeStageID)
        #expect(throws: (any Error).self) {
            try harness.container.tabbedPresetStore.assignPreset(UUID(), to: stageID, persist: false)
        }
    }
}
