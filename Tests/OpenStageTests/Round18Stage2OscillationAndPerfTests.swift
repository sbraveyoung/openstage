@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import Observation
import os
import Testing

@Suite("Round 18: Accidental Stage Delete Undo, Stage 2 Auto-Switch & Perf", .serialized)
struct Round18Stage2OscillationAndPerfTests {
    @Test("R18-1: Deleting a stage via .closeStage can be undone in one step restoring name, order, preset, panes, and windows")
    @MainActor
    func closeStageShortcutDeleteCanBeUndoneRestoringOrderPresetPanesAndWindows() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pidA: pid_t = 9811
        let pidB: pid_t = 9812
        let pidC: pid_t = 9813
        let wA = WindowID(98111)
        let wB = WindowID(98121)
        let wC = WindowID(98131)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.a", localizedName: "AppA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.b", localizedName: "AppB", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidC, bundleIdentifier: "com.example.c", localizedName: "AppC", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidB)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wC, pid: pidC, title: "C", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 100, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidC)

        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "工作", mode: .tabbedLayout, switchToNewStage: false)
        let stage3 = try await container.stageManager.createStage(name: "投资", mode: .native, switchToNewStage: false)

        try await container.stageManager.moveWindow(wB, toStageID: stage2.id)
        try await container.stageManager.moveWindow(wC, toStageID: stage2.id)
        _ = try await container.stageManager.switchToStage(stage2.id, reason: .userAction)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage2.id, displayKey: mon.stableKey)
        let paneIDs = Array((container.bentoPaneStatesByStageDisplay[sdKey] ?? [:]).keys).sorted { $0.uuidString < $1.uuidString }
        #expect(paneIDs.count == 2)
        let leftPaneID = paneIDs[0]
        let rightPaneID = paneIDs[1]
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "Left", windowIDs: [wB], activeTabIndex: 0, mruWindowIDs: [wB]),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Right", windowIDs: [wC], activeTabIndex: 0, mruWindowIDs: [wC])
        ]

        #expect(container.preferencesStore.confirmCloseStageShortcut == true)
        #expect(container.stageManager.stages.map(\.name) == [container.stageManager.stage(for: stage1ID)!.name, "工作", "投资"])
        #expect(container.stageManager.activeStageID == stage2.id)

        // When confirmation guard declines, .closeStage MUST NOT delete the non-empty stage
        var confirmCalls: [String] = []
        container.closeStageShortcutConfirmationHandler = { stage in
            confirmCalls.append(stage.name)
            return false
        }
        await container.dispatchShortcutAction(.closeStage)
        #expect(confirmCalls == ["工作"])
        #expect(container.stageManager.stages.count == 3)
        #expect(container.stageManager.activeStageID == stage2.id)

        // When confirmation guard approves, .closeStage deletes the stage and pushes an undo snapshot
        container.closeStageShortcutConfirmationHandler = { stage in
            confirmCalls.append(stage.name)
            return true
        }
        await container.dispatchShortcutAction(.closeStage)
        #expect(confirmCalls == ["工作", "工作"])
        #expect(container.stageManager.stages.count == 2)
        #expect(container.stageManager.stages.contains(where: { $0.name == "工作" }) == false)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wB) == true)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wC) == true)

        // One-step Undo via performLayoutUndo() (⌥Z) restores deleted stage "工作" at index 1 with mode, preset, panes, and windows
        await container.performLayoutUndo()
        try #require(container.stageManager.stages.count == 3)
        #expect(container.stageManager.stages[1].name == "工作")
        #expect(container.stageManager.stages[2].id == stage3.id)
        let restoredStage = container.stageManager.stages[1]
        #expect(restoredStage.mode == .tabbedLayout)
        #expect(container.stageManager.activeStageID == restoredStage.id)
        #expect(Set(restoredStage.windows).isSuperset(of: [wB, wC]))
        #expect(container.tabbedPresetStore.assignedPresetID(for: restoredStage.id) == TabbedLayoutPresetStore.dualSplitPresetID)
        let restoredSDKey = AppContainer.StageDisplayKey(stageID: restoredStage.id, displayKey: mon.stableKey)
        let restoredPaneStates = container.bentoPaneStatesByStageDisplay[restoredSDKey]
        #expect(restoredPaneStates?[leftPaneID]?.windowIDs == [wB])
        #expect(restoredPaneStates?[rightPaneID]?.windowIDs == [wC])
    }

    @Test("R18-2: Quick Look layer 3 is not a screenshot overlay, Finder sibling tab hiding is not suppressed, and unfocused inactive tab activation does not hijack pane")
    @MainActor
    func stage2FinderQuickLookAndInactiveActivationDoNotCauseAutoSwitching() async throws {
        let monitors = [(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeArea: CGRect(x: 0, y: 38, width: 2560, height: 1402))]
        // Finder Quick Look / NSFloatingWindowLevel (layer == 3) MUST NOT be treated as an elevated screenshot overlay
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 3,
                bounds: CGRect(x: 910, y: 64, width: 741, height: 1341),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == false
        )
        // Screenshot overlays (layer 25 outside menu strip, layer 1000) MUST still be treated as elevated overlays
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 25,
                bounds: CGRect(x: 420, y: 380, width: 380, height: 48),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 1000,
                bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        harness.skyLightBridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = true
        }

        let driver = FakeTabStackVisibilityDriver()
        let pidFinder: pid_t = 9821
        let pidKitty: pid_t = 9822
        let pidQingzhou: pid_t = 9823
        let wFinder = WindowID(98211)
        let wKitty = WindowID(98221)
        let wQingzhou = WindowID(98231)

        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidKitty, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidQingzhou, bundleIdentifier: "com.qingzhou.app", localizedName: "轻舟", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidFinder)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wKitty, pid: pidKitty, title: "zsh", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidKitty)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wQingzhou, pid: pidQingzhou, title: "轻舟", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidQingzhou)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        states[paneID] = BentoPaneRuntimeState(
            id: paneID,
            title: "Main",
            windowIDs: [wFinder, wKitty, wQingzhou],
            activeTabIndex: 0,
            mruWindowIDs: [wFinder, wKitty, wQingzhou]
        )
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wFinder)
        // Simulate Finder currently visible AND marked with recent user-initiated open (plus kitty)
        container.lastFinderActiveUptime = ProcessInfo.processInfo.systemUptime
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidFinder, duration: 3.5)
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidKitty, duration: 3.5)

        // Switching tab to Qingzhou MUST still hide currently-visible Finder and Kitty (never blocked by hasRecentUserInitiatedOpen)
        states[paneID]?.activeTabIndex = 2
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wQingzhou)
        #expect(driver.visibilityStatus(for: pidFinder) == .hidden)
        #expect(driver.visibilityStatus(for: pidKitty) == .hidden)
        #expect(driver.visibilityStatus(for: pidQingzhou) == .visible)

        // Advance past tabStackHideBounceWindowSeconds so handleApplicationActivated is NOT suppressed by cooldown.
        // Simulate Finder activating WITHOUT explicit Dock click and WITHOUT wFinder being focused (e.g., Quick Look / Z-order activation).
        container.lastTabStackHideActionUptime = 0
        container.lastTabStackHideUptimeByPID.removeAll()
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidKitty, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidQingzhou, bundleIdentifier: "com.qingzhou.app", localizedName: "轻舟", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidFinder)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wQingzhou, pid: pidQingzhou, title: "轻舟", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidQingzhou)
        await container.windowTracker.refreshAll()
        await container.handleApplicationActivated(pid: pidFinder)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wQingzhou)

        // Explicit system chrome click (menu bar / Dock strip outside safeAreaFrame) MUST still switch to Finder's tab.
        let systemChromePoint = CGPoint(x: mon.frame.midX, y: mon.frame.minY + 4)
        let recordedChromeClick = container.recordObservedPointerClickForSystemChrome(
            atCGPoint: systemChromePoint,
            isDown: true,
            uptime: ProcessInfo.processInfo.systemUptime
        )
        #expect(recordedChromeClick == true)
        await container.handleApplicationActivated(pid: pidFinder)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wFinder)
    }

    @Test("R18-3: ensureWindowVisible skips NSWorkspace.openApplication reopen when window is already on-screen and app is not hidden")
    @MainActor
    func ensureWindowVisibleSkipsReopenWhenAlreadyOnScreenEvenIfFocusThrows() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pidApp: pid_t = 9831
        let wApp = WindowID(98311)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.qingzhou.app", localizedName: "轻舟", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wApp, pid: pidApp, title: "轻舟", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 1000, height: 700), isMain: true, isFocused: false)
        ], for: pidApp)

        let container = harness.container
        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        var reopenCount = 0
        var isOnScreen = true
        container.stageManager.isWindowOnScreenInWindowServerOverride = { _ in isOnScreen }
        container.stageManager.openApplicationReopenOverride = { _, _ in
            reopenCount += 1
            isOnScreen = true
        }

        // Cause focusWindow to fail (`didFocus == false`) while window is already on-screen and app is not hidden.
        harness.axClient.setTrusted(false)
        await container.stageManager.ensureWindowVisible(wApp, wasRecentlyUnhidden: true)
        #expect(reopenCount == 0)

        // When window genuinely remains off-screen (`stillOffscreen == true`), reopen MUST still trigger.
        isOnScreen = false
        await container.stageManager.ensureWindowVisible(wApp, wasRecentlyUnhidden: true)
        #expect(reopenCount == 1)
    }

    @Test("R18-4: L10n lookup returns consistent bilingual values and cancelFileDragHover produces zero @Observable mutations when idle")
    @MainActor
    func l10nCachingAndIdleCancelFileDragHoverAvoidSpuriousObservationMutations() {
        let en1 = L10n.string("settings.stages.bar_section", language: .english)
        let en2 = L10n.string("settings.stages.bar_section", language: .english)
        let zh1 = L10n.string("settings.stages.bar_section", language: .simplifiedChinese)
        let zh2 = L10n.string("settings.stages.bar_section", language: .simplifiedChinese)
        #expect(en1 == en2)
        #expect(zh1 == zh2)
        #expect(en1 != "settings.stages.bar_section")
        #expect(zh1 != "settings.stages.bar_section")
        #expect(en1 != zh1)

        let controller = PresetPaneTabOverlayController(orderPanelsOnScreen: false)
        let mutationCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        withObservationTracking {
            _ = controller.activeFileDragHoverTarget
        } onChange: {
            mutationCount.withLock { $0 += 1 }
        }
        controller.cancelFileDragHover()
        #expect(mutationCount.withLock { $0 } == 0)
    }
}
