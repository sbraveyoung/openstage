@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import os
import Testing

private final class FakeTabStackVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    private struct State: Sendable {
        var hiddenPIDs: Set<pid_t> = []
        var nonRegularOrDeadPIDs: Set<pid_t> = []
        var declineHidePIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func configure(_ body: @Sendable (inout Set<pid_t>, inout Set<pid_t>) -> Void) {
        lock.withLock { state in
            body(&state.nonRegularOrDeadPIDs, &state.declineHidePIDs)
        }
    }

    var hiddenPIDs: Set<pid_t> { lock.withLock { $0.hiddenPIDs } }
    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { state in
            if state.nonRegularOrDeadPIDs.contains(pid) {
                return .notRunningOrNonRegular
            }
            return state.hiddenPIDs.contains(pid) ? .hidden : .visible
        }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCalls.append(pid)
            guard !state.nonRegularOrDeadPIDs.contains(pid),
                  !state.declineHidePIDs.contains(pid) else {
                return false
            }
            state.hiddenPIDs.insert(pid)
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCalls.append(pid)
            guard !state.nonRegularOrDeadPIDs.contains(pid) else {
                return false
            }
            state.hiddenPIDs.remove(pid)
            return true
        }
    }
}

@Suite("TabStack Mission Control SIP Isolation & Consistent Tab Sizing", .serialized)
struct TabStackMissionControlIsolationTests {
    @MainActor
    private func waitUntil(
        timeoutMs: Int = 1200,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func configureSIPEnforcedSkyLight(_ bridge: FakeSkyLightBridge) {
        bridge.configure { state in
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
    }

    @Test("T1: Distinct-PID inactive tabs fall back to app.hide() under SIP and survive retile in TabStack pane")
    @MainActor
    func distinctPIDInactiveTabsHideViaAppHideAndSurviveRetile() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidActive: pid_t = 9101
        let pidInactive: pid_t = 9102
        let wActive = WindowID(91011)
        let wInactive = WindowID(91021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.active", localizedName: "ActiveApp", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidInactive, bundleIdentifier: "com.example.inactive", localizedName: "InactiveApp", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidActive, title: "Active", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidActive)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wInactive, pid: pidInactive, title: "Inactive", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidInactive)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wActive, wInactive],
                activeTabIndex: 0,
                mruWindowIDs: [wActive, wInactive]
            )
        ]

        container.syncTabStackInactiveVisibility(activeWindows: [wActive], inactiveWindows: [wInactive])

        #expect(driver.hiddenPIDs.contains(pidInactive))
        #expect(!driver.hiddenPIDs.contains(pidActive))
        #expect(container.tabStackHiddenWindowIDs.contains(wInactive))
        #expect(container.tabStackAppHiddenPIDs.contains(pidInactive))
        #expect(container.protectedAlphaHiddenWindowIDs().contains(wInactive))

        // Simulate macOS reporting InactiveApp as isHidden == true and ensure retile preserves the tab in its pane.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.active", localizedName: "ActiveApp", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidInactive, bundleIdentifier: "com.example.inactive", localizedName: "InactiveApp", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let paneAfter = container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]
        #expect(paneAfter?.windowIDs.contains(wInactive) == true)
        #expect(driver.hiddenPIDs.contains(pidInactive))
        #expect(!driver.hiddenPIDs.contains(pidActive))
    }

    @Test("T2: Same-PID inactive sibling tab minimizes ONLY the inactive window without hiding active PID")
    @MainActor
    func samePIDInactiveSiblingMinimizesWindowOnlyAndSurvivesRetile() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidGemini: pid_t = 9201
        let wGem1 = WindowID(92011)
        let wGem2 = WindowID(92012)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidGemini, bundleIdentifier: "com.example.gemini", localizedName: "Gemini", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGem1, pid: pidGemini, title: "Gem Active", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wGem2, pid: pidGemini, title: "Gem Inactive", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pidGemini)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wGem1, wGem2],
                activeTabIndex: 0,
                mruWindowIDs: [wGem1, wGem2]
            )
        ]

        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2])
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem2))?.isMinimized == true
        }

        #expect(!driver.hideCalls.contains(pidGemini))
        #expect(!container.tabStackAppHiddenPIDs.contains(pidGemini))
        #expect(container.tabStackMinimizedWindowIDs.contains(wGem2))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem2))?.isMinimized == true)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem1))?.isMinimized == false)

        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let paneAfter = container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]
        #expect(paneAfter?.windowIDs == [wGem1, wGem2])
    }

    @Test("T3: Protected PIDs (floating window, active overlay, Finder open, fullscreen) are never app-hidden")
    @MainActor
    func protectedPIDsAreNeverAppHidden() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidActive: pid_t = 9301
        let pidWeChat: pid_t = 9302
        let pidFloaterApp: pid_t = 9303
        let wActive = WindowID(93011)
        let wWeChatTab = WindowID(93021)
        let wFloaterTab = WindowID(93031)
        let wFloater = WindowID(93032)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.active", localizedName: "Active", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFloaterApp, bundleIdentifier: "com.example.floaterapp", localizedName: "FloaterApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidActive, title: "Active", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidActive)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChatTab, pid: pidWeChat, title: "WeChat", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFloaterTab, pid: pidFloaterApp, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wFloater, pid: pidFloaterApp, title: "Floating Palette", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 400, height: 300), isMain: false, isFocused: false)
        ], for: pidFloaterApp)

        container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloater)
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        container.syncTabStackInactiveVisibility(activeWindows: [wActive], inactiveWindows: [wWeChatTab, wFloaterTab])

        try? await Task.sleep(for: .milliseconds(50))
        #expect(!driver.hideCalls.contains(pidWeChat))
        #expect(!driver.hideCalls.contains(pidFloaterApp))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChatTab))?.isMinimized == false)
    }

    @Test("T4 & T5: Switching or externally activating a tab unhides/unminimizes first, suppresses self-hide detection, and re-enforces pane contentFrame")
    @MainActor
    func tabSwitchAndExternalActivationRestoreAndEnforcePaneContentFrame() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidA: pid_t = 9401
        let pidB: pid_t = 9402
        let wA = WindowID(94011)
        let wB = WindowID(94021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.appA", localizedName: "AppA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.appB", localizedName: "AppB", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Win A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Win B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 200, width: 700, height: 500), isMain: true, isFocused: false)
        ], for: pidB)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var initialStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        initialStates[paneID]?.windowIDs = [wA, wB]
        initialStates[paneID]?.activeTabIndex = 0
        initialStates[paneID]?.mruWindowIDs = [wA, wB]

        await container.commitTabStackSelection(sdKey: sdKey, paneStates: initialStates, activeWindowID: wA)
        let expectedFrame = try #require(container.presetPaneTabOverlayController.contentFrame(forWindowID: wA))
        #expect(container.zoomedPaneIDByStageDisplay[sdKey] == nil)
        #expect(driver.hiddenPIDs.contains(pidB))
        // T4 self-hide protection: didHide caused by TabStack must not mark pidB as self-hiding
        #expect(container.stageManager.shouldAutoUnhideDuringSwitch(pid: pidB) == true)
        #expect(container.isPIDRecentlyHiddenByTabStack(pidB) == true)

        // Drift Win B's frame before clicking tab 1 (Win B) — even unzoomed, commitTabStackSelection must snap Win B to expectedFrame
        _ = try harness.axClient.setWindowFrame(CGRect(x: 140, y: 150, width: 640, height: 480), pid: pidB, windowID: wB)
        await container.windowTracker.refreshAll()

        var switchedStates = initialStates
        switchedStates[paneID]?.activeTabIndex = 1
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: switchedStates, activeWindowID: wB)

        #expect(!driver.hiddenPIDs.contains(pidB))
        #expect(driver.unhideCalls.contains(pidB))
        #expect(driver.hiddenPIDs.contains(pidA))
        let snappedB = try #require(try harness.axClient.readWindowSnapshot(pid: pidB, windowID: wB)).frame
        #expect(abs(snappedB.origin.x - expectedFrame.origin.x) <= 2.0)
        #expect(abs(snappedB.origin.y - expectedFrame.origin.y) <= 2.0)
        #expect(abs(snappedB.width - expectedFrame.width) <= 2.0)
        #expect(abs(snappedB.height - expectedFrame.height) <= 2.0)

        // T5: Drift Win A again and externally activate it via activateTabbedPaneForWindowIfNeeded
        _ = try harness.axClient.setWindowFrame(CGRect(x: 310, y: 180, width: 600, height: 450), pid: pidA, windowID: wA)
        await container.windowTracker.refreshAll()
        container.activateTabbedPaneForWindowIfNeeded(windowID: wA, stageID: stageID)
        await waitUntil {
            guard let rect = try? harness.axClient.readWindowSnapshot(pid: pidA, windowID: wA)?.frame else { return false }
            return abs(rect.width - expectedFrame.width) <= 2.0 && abs(rect.height - expectedFrame.height) <= 2.0
        }
        let snappedA = try #require(try harness.axClient.readWindowSnapshot(pid: pidA, windowID: wA)).frame
        #expect(abs(snappedA.width - expectedFrame.width) <= 2.0)
        #expect(abs(snappedA.height - expectedFrame.height) <= 2.0)
    }

    @Test("T6 & T7: Stage switch retains minimized same-PID tab on Stage 1 while restoreAll & rescueAll unhide/unminimize active tabs cleanly")
    @MainActor
    func stageSwitchRetainsMinimizedTabAndRestoreAllRescueAllUnhideCleanly() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        harness.skyLightBridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: true,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: true,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = true
        }

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidGem: pid_t = 9501
        let pidNote: pid_t = 9502
        let pidStage2: pid_t = 9503
        let wGem1 = WindowID(95011)
        let wGem2 = WindowID(95012)
        let wNote = WindowID(95021)
        let wStage2 = WindowID(95031)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidGem, bundleIdentifier: "com.example.gem", localizedName: "Gem", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNote, bundleIdentifier: "com.example.note", localizedName: "Note", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidStage2, bundleIdentifier: "com.example.s2", localizedName: "Stage2App", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGem1, pid: pidGem, title: "Gem 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wGem2, pid: pidGem, title: "Gem 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pidGem)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNote, pid: pidNote, title: "Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidNote)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage2, pid: pidStage2, title: "Stage 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pidStage2)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native)
        try await container.stageManager.moveWindow(wStage2, toStageID: stage2.id, atZIndex: nil)

        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey1]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey1] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wGem1, wGem2, wNote],
                activeTabIndex: 0,
                mruWindowIDs: [wGem1, wGem2, wNote]
            )
        ]

        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == true
        }
        #expect(driver.hiddenPIDs.contains(pidNote))
        #expect(container.tabStackMinimizedWindowIDs.contains(wGem2))

        // T7: Switch to Stage 2 -> Stage 1's minimized same-PID tab must move to retainedMinimizedTabWindowIDs and stay minimized (not unminimized onto Stage 2)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [], inactiveWindows: [])
        #expect(container.retainedMinimizedTabWindowIDs.contains(wGem2))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == true)

        // Return to Stage 1 -> Gem 2 stays inside pane and remains minimized as inactive tab while Gem 1 returns
        _ = try await container.stageManager.switchToStage(stage1ID, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        #expect(container.tabStackMinimizedWindowIDs.contains(wGem2))
        #expect(driver.hiddenPIDs.contains(pidNote))

        // T6a: Switch Stage 1 -> .native calls restoreAllTabStackHiddenWindows(), unhiding Note and unminimizing Gem 2
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .native)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == false
        }
        #expect(!driver.hiddenPIDs.contains(pidNote))
        #expect(container.tabStackAppHiddenPIDs.isEmpty)
        #expect(container.tabStackMinimizedWindowIDs.isEmpty)

        // T6b: Re-hide under TabStack and invoke rescueAllWindows()
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        container.bentoPaneStatesByStageDisplay[sdKey1] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wGem1, wGem2, wNote],
                activeTabIndex: 0,
                mruWindowIDs: [wGem1, wGem2, wNote]
            )
        ]
        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == true
        }
        let report = container.rescueAllWindows()
        #expect(report.restoredTabStackCount >= 2)
        #expect(!driver.hiddenPIDs.contains(pidNote))
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == false
        }
    }

    @Test("T8: User Dock unminimize after cooldown clears tabStackMinimizedWindowIDs and activates that tab")
    @MainActor
    func dockUnminimizeActivatesTabAfterCooldown() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidGem: pid_t = 9601
        let wGem1 = WindowID(96011)
        let wGem2 = WindowID(96012)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidGem, bundleIdentifier: "com.example.gem", localizedName: "Gem", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGem1, pid: pidGem, title: "Gem 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wGem2, pid: pidGem, title: "Gem 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pidGem)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wGem1, wGem2],
                activeTabIndex: 0,
                mruWindowIDs: [wGem1, wGem2]
            )
        ]

        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2])
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == true
        }
        // Backdate minimize timestamp past 0.8s cooldown and simulate Dock unminimize event
        container.lastTabStackMinimizeUptimeByWindowID[wGem2] = ProcessInfo.processInfo.systemUptime - 2.0
        try harness.axClient.setMinimized(false, pid: pidGem, windowID: wGem2)
        await container.windowTracker.refreshAll()

        await waitUntil {
            container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wGem2
        }
        #expect(!container.tabStackMinimizedWindowIDs.contains(wGem2))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wGem2)
    }

    @Test("T9: 4-finger swipe up triggers immediate DesktopExposureMonitor poll without waiting 1.5s idle timer")
    @MainActor
    func fourFingerSwipeUpTriggersImmediateExposurePoll() async throws {
        let suiteName = "com.openstage.t9.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageT9-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: rootURL)
        }

        let paths = AppSupportPaths(rootURL: rootURL)
        let permissionsManager = PermissionsManager(
            checker: FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true, automationStatus: .granted),
            fastPollingInterval: .milliseconds(25),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: false
        )
        let exposureSampler = FakeDesktopExposureSampler(initialState: .none)
        let exposureMonitor = DesktopExposureMonitor(sampler: exposureSampler)
        let multitouchProvider = FakeMultitouchFrameProvider()
        let multitouchWatcher = FakeMultitouchDeviceWatcher(initialDeviceCount: 1)

        let runtimeConfig = AppRuntimeConfiguration(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            enableLiveInputHooks: true,
            enableDisplayLink: false,
            observeSystemNotifications: false,
            installStatusItem: false
        )
        let container = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: permissionsManager,
            launchAtLoginManager: LaunchAtLoginManager(service: FakeLaunchAtLoginService(initialStatus: .notRegistered)),
            singleInstanceCoordinator: SingleInstanceCoordinator(lock: FakeSingleInstanceLock(), transport: InMemorySingleInstanceTransport()),
            symbolLoader: CustomSymbolLoader(searchDirectories: [M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)]),
            urlRouter: URLSchemeRouter(),
            userDefaults: defaults,
            runtimeConfiguration: runtimeConfig,
            axClient: FakeAXClient(),
            skyLightBridge: FakeSkyLightBridge(),
            displayScreenReader: FakeDisplayScreenReader(displays: []),
            displaySerialReader: FakeDisplayHardwareSerialReader(fingerprints: [:]),
            windowThumbnailProvider: FakeWindowThumbnailProvider(),
            browserScripting: BrowserTabScripting(executor: FakeAppleScriptExecutor()),
            aiTransport: FakeAIStagingTransport(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false, persistenceURL: rootURL.appendingPathComponent("shk.json")),
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: multitouchProvider,
            multitouchWatcher: multitouchWatcher,
            runningAppProvider: FakeRunningApplicationProvider(),
            notificationBadgeProvider: FakeAppNotificationBadgeProvider(),
            desktopExposureMonitor: exposureMonitor
        )
        await container.start()
        defer { container.shutdown() }

        exposureSampler.setState(.missionControl)
        let startContacts = (0..<4).map { i in
            MultitouchContact(id: Int32(i + 1), phase: .makeTouch, normalizedPosition: CGPoint(x: 0.25 + CGFloat(i) * 0.12, y: 0.35))
        }
        let endContacts = (0..<4).map { i in
            MultitouchContact(id: Int32(i + 1), phase: .touching, normalizedPosition: CGPoint(x: 0.25 + CGFloat(i) * 0.12, y: 0.72))
        }
        multitouchProvider.emit(MultitouchFrame(timestamp: 100.0, contacts: startContacts))
        multitouchProvider.emit(MultitouchFrame(timestamp: 100.06, contacts: endContacts))

        await waitUntil(timeoutMs: 400) {
            container.desktopExposureMonitor.isExposureActive
        }
        #expect(container.desktopExposureMonitor.isExposureActive == true)
    }
}
