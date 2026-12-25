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

internal final class FakeTabStackVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    enum VisibilityEvent: Equatable, Sendable {
        case hide(pid_t)
        case unhide(pid_t)
    }

    private struct State: Sendable {
        var hiddenPIDs: Set<pid_t> = []
        var nonRegularOrDeadPIDs: Set<pid_t> = []
        var declineHidePIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
        var events: [VisibilityEvent] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func configure(_ body: @Sendable (inout Set<pid_t>, inout Set<pid_t>) -> Void) {
        lock.withLock { state in
            body(&state.nonRegularOrDeadPIDs, &state.declineHidePIDs)
        }
    }

    func resetEvents() {
        lock.withLock { state in
            state.events.removeAll()
        }
    }

    var hiddenPIDs: Set<pid_t> { lock.withLock { $0.hiddenPIDs } }
    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }
    var events: [VisibilityEvent] { lock.withLock { $0.events } }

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
            state.events.append(.hide(pid))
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
            state.events.append(.unhide(pid))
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

        let syncT2 = container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2])
        await syncT2.task?.value

        #expect(!driver.hideCalls.contains(pidGemini))
        #expect(!container.tabStackAppHiddenPIDs.contains(pidGemini))
        #expect(container.tabStackParkedWindowIDs.contains(wGem2))
        #expect(container.tabStackMinimizedWindowIDs.isEmpty)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem2))?.isMinimized == false)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem1))?.isMinimized == false)
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        let parkedGem2 = try #require(try harness.axClient.readWindowSnapshot(pid: pidGemini, windowID: wGem2))
        #expect(LiveWindowFrameParker.isFrameCornerParked(parkedGem2.frame, in: displayBounds))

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

        let sync1 = container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        await sync1.task?.value
        #expect(driver.hiddenPIDs.contains(pidNote))
        #expect(container.tabStackParkedWindowIDs.contains(wGem2))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.isMinimized == false)

        // T7: Switch to Stage 2 -> Stage 1's parked same-PID tab moves to retainedParkedTabWindowIDs and stays parked
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [], inactiveWindows: [])
        #expect(container.retainedParkedTabWindowIDs.contains(wGem2))
        let displayBoundsT7 = container.monitorManager.connectedMonitors().map(\.frame)
        let parkedDuringStage2 = try #require(try harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))
        #expect(LiveWindowFrameParker.isFrameCornerParked(parkedDuringStage2.frame, in: displayBoundsT7))

        // Return to Stage 1 -> Gem 2 stays inside pane and remains parked as inactive tab while Gem 1 returns
        _ = try await container.stageManager.switchToStage(stage1ID, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        #expect(container.tabStackParkedWindowIDs.contains(wGem2))
        #expect(driver.hiddenPIDs.contains(pidNote))

        // T6a: Switch Stage 1 -> .native calls restoreAllTabStackHiddenWindows(), unhiding Note and unparking Gem 2
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .native)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await waitUntil {
            guard let frame = (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.frame else { return false }
            return !LiveWindowFrameParker.isFrameCornerParked(frame, in: displayBoundsT7)
        }
        #expect(!driver.hiddenPIDs.contains(pidNote))
        #expect(container.tabStackAppHiddenPIDs.isEmpty)
        #expect(container.tabStackParkedWindowIDs.isEmpty)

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
        let sync2 = container.syncTabStackInactiveVisibility(activeWindows: [wGem1], inactiveWindows: [wGem2, wNote])
        await sync2.task?.value
        #expect(container.tabStackParkedWindowIDs.contains(wGem2))
        let report = container.rescueAllWindows()
        #expect(report.restoredTabStackCount >= 2)
        #expect(!driver.hiddenPIDs.contains(pidNote))
        await waitUntil {
            guard let frame = (try? harness.axClient.readWindowSnapshot(pid: pidGem, windowID: wGem2))?.frame else { return false }
            return !LiveWindowFrameParker.isFrameCornerParked(frame, in: displayBoundsT7)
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
        container.enableTabStackCornerParkOverride = false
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

    @Test("T10: Cross-stage move records target stageID in stash journal and merge-drop into multi-app TabStack skips hidden-tab AX writes and suppresses focus bounce-back loop")
    @MainActor
    func crossStageMoveAndMergeDropSuppressesFocusBounceLoop() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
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

        let pidPages: pid_t = 9601
        let pidObsidian: pid_t = 9602
        let pidWiz: pid_t = 9603
        let wPages = WindowID(96011)
        let wObsidian = WindowID(96021)
        let wWiz = WindowID(96031)
        let sentinelHiddenFrame = CGRect(x: 111, y: 122, width: 555, height: 444)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidPages, bundleIdentifier: "com.apple.Pages", localizedName: "Pages", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidObsidian, bundleIdentifier: "md.obsidian", localizedName: "Obsidian", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidWiz, bundleIdentifier: "cn.wiznote.desktop", localizedName: "WizNote", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPages, pid: pidPages, title: "Pages Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: sentinelHiddenFrame, isMain: true, isFocused: false)
        ], for: pidPages)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wObsidian, pid: pidObsidian, title: "Vault", role: "AXWindow", subrole: "AXStandardWindow", frame: sentinelHiddenFrame, isMain: true, isFocused: false)
        ], for: pidObsidian)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWiz, pid: pidWiz, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 160, width: 820, height: 600), isMain: true, isFocused: true)
        ], for: pidWiz)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage2ID = try #require(container.stageManager.activeStageID)
        let stage3 = try await container.stageManager.createStage(name: "Stage 3")
        _ = try container.stageManager.setStageMode(id: stage3.id, mode: .tabbedLayout)

        try await container.stageManager.moveWindow(wPages, toStageID: stage3.id)
        try await container.stageManager.moveWindow(wObsidian, toStageID: stage3.id)
        // Move WizNote from active Stage 2 -> inactive Stage 3 and verify stash journal tags targetStageID (Stage 3), not sourceStageID (Stage 2).
        try await container.stageManager.moveWindow(wWiz, toStageID: stage3.id)
        let pendingEntries = try container.stashJournal.pendingRescueEntries()
        let wizStashEntry = try #require(pendingEntries.first(where: { $0.windowID == wWiz }))
        #expect(wizStashEntry.stageID == stage3.id)

        // Switch to Stage 3 with single pane containing [wPages, wObsidian] (active = wObsidian)
        _ = try await container.stageManager.switchToStage(stage3.id, scope: .global, reason: .userAction)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage3.id, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var initialStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        initialStates[paneID]?.windowIDs = [wPages, wObsidian]
        initialStates[paneID]?.activeTabIndex = 1
        initialStates[paneID]?.mruWindowIDs = [wObsidian, wPages]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: initialStates, activeWindowID: wObsidian)

        // Wait past Stage 3 switch cooldown (0.30s) so handleApplicationActivated is NOT bypassed by stage-switch cooldown.
        try await Task.sleep(for: .milliseconds(350))
        // Set distinctive drifted frames on wPages and wObsidian to prove merge-drop skips AX frame writes on hidden inactive tabs.
        _ = try harness.axClient.setWindowFrame(sentinelHiddenFrame, pid: pidPages, windowID: wPages)
        _ = try harness.axClient.setWindowFrame(sentinelHiddenFrame, pid: pidObsidian, windowID: wObsidian)
        await container.windowTracker.refreshAll()

        // Drag WizNote onto the tab bar of paneID
        let overlayPaneID = container.overlayToRealPaneID.first(where: { $0.value.realPaneID == paneID })?.key ?? paneID
        let merged = await container.handlePresetMergeDrop(windowID: wWiz, sourcePaneID: nil, targetPaneID: overlayPaneID)
        #expect(merged == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWiz)
        #expect(driver.hiddenPIDs.contains(pidObsidian))
        #expect(driver.hiddenPIDs.contains(pidPages))
        #expect(!driver.hiddenPIDs.contains(pidWiz))

        // Hidden tabs MUST NOT receive AX frame writes during merge-drop
        #expect((try harness.axClient.readWindowSnapshot(pid: pidPages, windowID: wPages))?.frame == sentinelHiddenFrame)
        #expect((try harness.axClient.readWindowSnapshot(pid: pidObsidian, windowID: wObsidian))?.frame == sentinelHiddenFrame)

        // Simulate macOS hide-cascade synthetic focus bounce-back onto Obsidian & Pages immediately after merge-drop
        await container.handleApplicationActivated(pid: pidObsidian)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWiz)
        await container.handleApplicationActivated(pid: pidPages)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWiz)
        container.handleTrackerEventForAutoRetile(.focusedWindowChanged(wObsidian))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWiz)
        container.handleTrackerEventForAutoRetile(.focusedWindowChanged(wPages))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWiz)

        // Explicit system-chrome (Dock) click MUST still activate Obsidian immediately even within hide cooldown
        container.systemChromeClickTracker.recordResolvedClick(
            atCGPoint: .zero,
            isDown: true,
            isWindowServerSystemChrome: true
        )
        await container.handleApplicationActivated(pid: pidObsidian)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wObsidian)

        // Clear system-chrome flag and wait past the 1.25s hide-bounce window -> genuine Cmd+Tab (non-chrome) activation MUST work
        container.systemChromeClickTracker.recordResolvedClick(
            atCGPoint: .zero,
            isDown: true,
            isWindowServerSystemChrome: false
        )
        try await Task.sleep(for: .milliseconds(1300))
        await container.handleApplicationActivated(pid: pidPages)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wPages)
        #expect(stage2ID != stage3.id)
    }

    @Test("T11: activateTabbedPaneForWindowIfNeeded unhides target app BEFORE hiding outgoing sibling to prevent hide-cascade activation")
    @MainActor
    func activateTabbedPaneUnhidesTargetBeforeHidingOutgoing() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidA: pid_t = 9611
        let pidB: pid_t = 9612
        let wA = WindowID(96111)
        let wB = WindowID(96121)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.orderA", localizedName: "OrderA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.orderB", localizedName: "OrderB", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 900, height: 700), isMain: true, isFocused: false)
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
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        states[paneID]?.windowIDs = [wA, wB]
        states[paneID]?.activeTabIndex = 0
        states[paneID]?.mruWindowIDs = [wA, wB]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wA)

        driver.resetEvents()
        container.activateTabbedPaneForWindowIfNeeded(windowID: wB, stageID: stageID)
        // Hidden-app activation runs the show-before-hide swap asynchronously; wait for it to finish.
        await waitUntil { driver.events.contains(.hide(pidA)) }
        let unhideIdx = try #require(driver.events.firstIndex(of: .unhide(pidB)))
        let hideIdx = try #require(driver.events.firstIndex(of: .hide(pidA)))
        #expect(unhideIdx < hideIdx)
    }

    @Test("T12: Multi-pane TabStack supports vertical sidebar and icons-only rail via quick toggles without single-pane restriction")
    @MainActor
    func multiPaneVerticalSidebarAndIconsOnlyRail() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidA: pid_t = 9621
        let pidB: pid_t = 9622
        let wA = WindowID(96211)
        let wB = WindowID(96221)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.mpA", localizedName: "MPA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.mpB", localizedName: "MPB", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Left", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Right", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 40, width: 700, height: 700), isMain: true, isFocused: false)
        ], for: pidB)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let anyOverlayPaneID = try #require(container.presetPaneTabOverlayController.activeModels.keys.first)
        #expect(container.presetPaneTabOverlayController.activeModels.count == 2)
        #expect(container.presetPaneTabOverlayController.activeModels[anyOverlayPaneID]?.isSinglePane == false)
        #expect(container.preferencesStore.bentoTabBarPlacement == .top)

        // Toggle vertical sidebar from a multi-pane tab bar -> applies .left to ALL panes
        container.presetPaneTabOverlayController.onToggleVerticalTabs?(anyOverlayPaneID)
        await waitUntil {
            container.presetPaneTabOverlayController.activeModels.values.allSatisfy { $0.placement == .left }
        }
        #expect(container.preferencesStore.bentoTabBarPlacement == .left)

        // Toggle compact icon rail -> applies .iconsOnly (40pt) to ALL panes with non-overlapping contentFrame
        container.presetPaneTabOverlayController.onToggleVerticalRailCompact?(anyOverlayPaneID)
        await waitUntil {
            container.presetPaneTabOverlayController.activeModels.values.allSatisfy { $0.displayMode == .iconsOnly }
        }
        #expect(container.preferencesStore.bentoTabBarDisplayMode == .iconsOnly)
        let expectedWidth = CGFloat(container.preferencesStore.bentoIconRailWidth)
        for model in container.presetPaneTabOverlayController.activeModels.values {
            #expect(model.placement == .left)
            #expect(model.displayMode == .iconsOnly)
            #expect(abs(model.cgTabBarFrame.width - expectedWidth) <= 1.0)
            let firstWindowID = try #require(model.tabs.first?.windowID)
            let contentFrame = try #require(container.presetPaneTabOverlayController.contentFrame(forWindowID: firstWindowID))
            #expect(contentFrame.minX >= model.cgTabBarFrame.maxX - 0.5)
        }

        // Toggle vertical sidebar back off -> returns to .top
        container.presetPaneTabOverlayController.onToggleVerticalTabs?(anyOverlayPaneID)
        await waitUntil {
            container.presetPaneTabOverlayController.activeModels.values.allSatisfy { $0.placement == .top }
        }
        #expect(container.preferencesStore.bentoTabBarPlacement == .top)
    }

    @Test("T13: Rapid Stage switch hide notifications do not poison selfHidingSuppressedPIDs and tab activation clears prior suppression")
    @MainActor
    func rapidStageSwitchDoesNotPoisonSelfHidingSuppression() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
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
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 9631
        let pidWork: pid_t = 9632
        let wWeChat = WindowID(96311)
        let wWork = WindowID(96321)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "com.example.work", localizedName: "Work", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWork, pid: pidWork, title: "Work", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidWork)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Work")
        try await container.stageManager.moveWindow(wWork, toStageID: stage2.id)

        // Rapid Stage 1 -> Stage 2 -> Stage 1 -> Stage 2 with delayed didHide notifications right after each switch
        container.stageManager.recordOpenStageUnhide(pid: pidWeChat)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        container.stageManager.recordApplicationSelfHidden(pid: pidWeChat)

        _ = try await container.stageManager.switchToStage(stage1ID, scope: .global, reason: .userAction)
        container.stageManager.recordOpenStageUnhide(pid: pidWeChat)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        container.stageManager.recordApplicationSelfHidden(pid: pidWeChat)

        container.stageManager.isPIDHiddenByOpenStageOverride = { $0 == pidWeChat }
        #expect(!container.stageManager.selfHidingSuppressedPIDs.contains(pidWeChat))
        #expect(container.stageManager.shouldAutoUnhideDuringSwitch(pid: pidWeChat) == true)

        // Genuine repeated self-hides (no recent switch hide) STILL suppress, and prepareTabStackWindowForActivation clears suppression
        let tFuture = ProcessInfo.processInfo.systemUptime + 10.0
        container.stageManager.recordOpenStageUnhide(pid: pidWeChat, uptime: tFuture)
        container.stageManager.recordApplicationSelfHidden(pid: pidWeChat, uptime: tFuture + 0.2)
        container.stageManager.recordOpenStageUnhide(pid: pidWeChat, uptime: tFuture + 0.5)
        container.stageManager.recordApplicationSelfHidden(pid: pidWeChat, uptime: tFuture + 0.7)
        #expect(container.stageManager.selfHidingSuppressedPIDs.contains(pidWeChat))
        #expect(container.stageManager.shouldAutoUnhideDuringSwitch(pid: pidWeChat) == false)

        _ = container.prepareTabStackWindowForActivation(wWeChat)
        #expect(!container.stageManager.selfHidingSuppressedPIDs.contains(pidWeChat))
        #expect(container.stageManager.shouldAutoUnhideDuringSwitch(pid: pidWeChat) == true)
    }

    @Test("T14: PresetPaneTabOverlayController reuses pooled panels across Stage switches with disjoint pane UUIDs and drains pool on teardown")
    @MainActor
    func presetPaneTabOverlayReusesPooledPanelsAcrossStageSwitches() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        func makeSolvedLayout(paneIDs: [UUID], windowBase: UInt32) -> BentoSolvedLayout {
            let panes = paneIDs.enumerated().map { idx, id in
                let wid = WindowID(windowBase + UInt32(idx))
                let frame = CGRect(x: CGFloat(idx) * 400, y: 25, width: 400, height: 800)
                let tabBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 28)
                let content = CGRect(x: frame.minX, y: frame.minY + 28, width: frame.width, height: frame.height - 28)
                let runtime = BentoPaneRuntimeState(
                    id: id,
                    title: "Pane \(idx)",
                    windowIDs: [wid],
                    activeTabIndex: 0,
                    mruWindowIDs: [wid]
                )
                return BentoSolvedPane(
                    id: id,
                    frame: frame,
                    tabBarFrame: tabBar,
                    contentFrame: content,
                    runtime: runtime,
                    activeWindowID: wid,
                    inactiveWindowIDs: []
                )
            }
            return BentoSolvedLayout(
                presetID: UUID(),
                isLockedStructure: false,
                panes: panes,
                splitHandles: [],
                windowMutations: []
            )
        }

        let stageAPanes = [UUID(), UUID(), UUID()]
        let stageBPanes = [UUID(), UUID(), UUID()]
        let stageCPanes = [UUID()]

        controller.show(layout: makeSolvedLayout(paneIDs: stageAPanes, windowBase: 100), primaryDisplayHeight: 900)
        let stageAObjectIDs = Set(controller.activePanels.values.map(ObjectIdentifier.init))
        #expect(stageAObjectIDs.count == 3)
        #expect(controller.reusedPanelCount == 0)

        // Switch Stage A (3 panes) -> Stage B (3 disjoint UUIDs): all 3 LiquidGlassPanels reused in-place
        controller.show(layout: makeSolvedLayout(paneIDs: stageBPanes, windowBase: 200), primaryDisplayHeight: 900)
        let stageBObjectIDs = Set(controller.activePanels.values.map(ObjectIdentifier.init))
        #expect(stageBObjectIDs == stageAObjectIDs)
        #expect(controller.reusedPanelCount == 3)

        // Switch Stage B (3 panes) -> Stage C (1 pane) -> back to Stage A (3 panes): 2 idle pooled panels come right back
        controller.show(layout: makeSolvedLayout(paneIDs: stageCPanes, windowBase: 300), primaryDisplayHeight: 900)
        #expect(controller.activePanels.count == 1)
        controller.show(layout: makeSolvedLayout(paneIDs: stageAPanes, windowBase: 100), primaryDisplayHeight: 900)
        let returnedObjectIDs = Set(controller.activePanels.values.map(ObjectIdentifier.init))
        #expect(returnedObjectIDs == stageAObjectIDs)
        #expect(controller.reusedPanelCount == 7)

        controller.teardown()
        #expect(controller.activePanels.isEmpty)
    }

    @Test("T15: Brand-new app stays floating under keepFloating while recently quit/updated app returns to its exact pane and tab index")
    @MainActor
    func keepFloatingForBrandNewAppAndRestoreUpdatedAppToOriginalTabSlot() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidA: pid_t = 9641
        let pidUpdaterOld: pid_t = 9642
        let pidUpdaterNew: pid_t = 9643
        let pidBrandNew: pid_t = 9644
        let pidC: pid_t = 9645
        let wA = WindowID(96411)
        let wUpdaterOld = WindowID(96421)
        let wUpdaterNew = WindowID(96431)
        let wBrandNew = WindowID(96441)
        let wC = WindowID(96451)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.slotA", localizedName: "SlotA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidUpdaterOld, bundleIdentifier: "com.example.updater", localizedName: "Updater", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidC, bundleIdentifier: "com.example.slotC", localizedName: "SlotC", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wUpdaterOld, pid: pidUpdaterOld, title: "Workspace", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: false)
        ], for: pidUpdaterOld)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wC, pid: pidC, title: "C", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: false)
        ], for: pidC)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneIDs = Array((container.bentoPaneStatesByStageDisplay[sdKey] ?? [:]).keys).sorted { $0.uuidString < $1.uuidString }
        let targetPaneID = try #require(paneIDs.last)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        for otherPaneID in paneIDs where otherPaneID != targetPaneID {
            states[otherPaneID]?.windowIDs = []
            states[otherPaneID]?.activeTabIndex = 0
            states[otherPaneID]?.mruWindowIDs = []
        }
        states[targetPaneID]?.windowIDs = [wA, wUpdaterOld, wC]
        states[targetPaneID]?.activeTabIndex = 1
        states[targetPaneID]?.mruWindowIDs = [wUpdaterOld, wA, wC]
        container.bentoPaneStatesByStageDisplay[sdKey] = states

        // 1. Open a truly brand-new app -> must stay floating (NOT snapped into any pane)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.slotA", localizedName: "SlotA", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidUpdaterOld, bundleIdentifier: "com.example.updater", localizedName: "Updater", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidC, bundleIdentifier: "com.example.slotC", localizedName: "SlotC", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidBrandNew, bundleIdentifier: "com.example.brandnew", localizedName: "BrandNew", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wBrandNew, pid: pidBrandNew, title: "Fresh", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 200, width: 600, height: 420), isMain: true, isFocused: true)
        ], for: pidBrandNew)
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stageID)?.windows.contains(wBrandNew) == true
        }
        #expect(container.stageManager.stage(for: stageID)?.windows.contains(wBrandNew) == true)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let allAssignedAfterNew = Set((container.bentoPaneStatesByStageDisplay[sdKey]?.values ?? [:].values).flatMap(\.windowIDs))
        #expect(!allAssignedAfterNew.contains(wBrandNew))

        // 2. Simulate Updater quitting for an update -> closes wUpdaterOld from targetPaneID index 1 via real tracker event
        harness.axClient.setWindows([], for: pidUpdaterOld)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.slotA", localizedName: "SlotA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidC, bundleIdentifier: "com.example.slotC", localizedName: "SlotC", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidBrandNew, bundleIdentifier: "com.example.brandnew", localizedName: "BrandNew", isRegularActivationPolicy: true, isActive: false)
        ])
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stageID)?.windows.contains(wUpdaterOld) == false
                && !(container.recentClosedTabSlotsByBundleID["com.example.updater"] ?? []).isEmpty
        }
        #expect((container.recentClosedTabSlotsByBundleID["com.example.updater"] ?? []).count == 1)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[targetPaneID]?.windowIDs == [wA, wC])

        // 3. Updated app relaunches shortly after with a NEW PID & NEW windowID -> snaps right back to targetPaneID index 1!
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.slotA", localizedName: "SlotA", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidUpdaterNew, bundleIdentifier: "com.example.updater", localizedName: "Updater", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidC, bundleIdentifier: "com.example.slotC", localizedName: "SlotC", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidBrandNew, bundleIdentifier: "com.example.brandnew", localizedName: "BrandNew", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wUpdaterNew, pid: pidUpdaterNew, title: "Workspace", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 150, y: 120, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: pidUpdaterNew)
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stageID)?.windows.contains(wUpdaterNew) == true
        }
        #expect(container.stageManager.stage(for: stageID)?.windows.contains(wUpdaterNew) == true)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let restoredPane = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[targetPaneID])
        #expect(restoredPane.windowIDs == [wA, wUpdaterNew, wC])
        #expect(restoredPane.activeTabIndex == 1)
        // Brand-new app STILL remains floating
        let allAssignedFinal = Set((container.bentoPaneStatesByStageDisplay[sdKey]?.values ?? [:].values).flatMap(\.windowIDs))
        #expect(!allAssignedFinal.contains(wBrandNew))
    }

    @Test("T16: WeChat call sibling window preserves hidden/unminimizing main window in TabStack pane and never hijacks RecentClosedTabSlot")
    @MainActor
    func weChatCallSiblingPreservesMainWindowInTabStack() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidWeChat: pid_t = 9801
        let pidMowen: pid_t = 9802
        let wMain = WindowID(98011)
        let wCall = WindowID(98012)
        let wMowen = WindowID(98021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "com.example.mowen", localizedName: "墨问", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMowen, pid: pidMowen, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidMowen)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)

        let displayKey = try #require(container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: displayKey)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wMowen, wMain]
        states[paneID]?.activeTabIndex = 0
        container.bentoPaneStatesByStageDisplay[sdKey] = states
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // 1. Hidden WeChat opens a floating voice/video call window (AX returns ONLY [wCall], hiding wMain)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "com.example.mowen", localizedName: "墨问", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCall, pid: pidWeChat, title: "语音聊天", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 900, y: 120, width: 360, height: 640), isMain: false, isFocused: false)
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stageID)?.windows.contains(wCall) == true
        }
        // wMain MUST remain tracked (not scheduled for close) while app.isHidden == true!
        #expect(container.windowTracker.window(for: wMain) != nil)
        #expect(container.windowTracker.window(for: wMain)?.isHiddenByApp == true)

        // 2. WeChat unhides to show call window; wMain temporarily missing from AX with stale hidden flag -> must stay in pane
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "com.example.mowen", localizedName: "墨问", isRegularActivationPolicy: true, isActive: false)
        ])
        await container.windowTracker.refreshAll()
        #expect(container.windowTracker.window(for: wMain)?.isHiddenByApp == false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs.contains(wMain) == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs.contains(wCall) == false)

        // 3. During async unminimize grace window, wMain still reporting isMinimized == true must stay in pane
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMinimized: true, isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wCall, pid: pidWeChat, title: "语音聊天", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 900, y: 120, width: 360, height: 640), isMain: false, isFocused: false)
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        container.tabStackMinimizedWindowIDs.remove(wMain)
        container.retainedMinimizedTabWindowIDs.remove(wMain)
        container.recordTabStackUnminimizeInitiated(for: wMain)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs.contains(wMain) == true)

        // 4. RecentClosedTabSlot must NOT let same-PID sibling ("语音聊天") hijack main window ("微信") slot
        if let mainTracked = container.windowTracker.window(for: wMain) {
            container.recordRecentClosedTabSlotIfNeeded(for: mainTracked)
        }
        let hijacked = container.consumeRecentClosedTabSlot(
            forBundleID: "com.tencent.xinWeChat",
            title: "语音聊天",
            pid: pidWeChat,
            stageID: stageID,
            displayKey: displayKey,
            validPaneIDs: [paneID]
        )
        #expect(hijacked == nil)
        let genuineNewPID = container.consumeRecentClosedTabSlot(
            forBundleID: "com.tencent.xinWeChat",
            title: "微信",
            pid: pidWeChat + 99,
            stageID: stageID,
            displayKey: displayKey,
            validPaneIDs: [paneID]
        )
        #expect(genuineNewPID?.closedWindowID == wMain)
    }

    @Test("T17: Drag-reordering an inactive tab unhides the dragged tab and hides the previous active tab")
    @MainActor
    func handlePresetReorderTabCommitsVisibilitySelection() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidMowen: pid_t = 9811
        let pidWeChat: pid_t = 9812
        let wMowen = WindowID(98111)
        let wWeChat = WindowID(98121)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "com.example.mowen", localizedName: "墨问", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMowen, pid: pidMowen, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidMowen)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)

        let displayKey = try #require(container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: displayKey)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wMowen, wWeChat]
        states[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wMowen)
        #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)
        #expect(driver.visibilityStatus(for: pidMowen) == .visible)

        let overlayPaneID = try #require(container.overlayToRealPaneID.first(where: { $0.value.realPaneID == paneID })?.key)
        await container.handlePresetReorderTab(paneID: overlayPaneID, windowID: wWeChat, toIndex: 0)

        let reordered = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID])
        #expect(reordered.windowIDs == [wWeChat, wMowen])
        #expect(reordered.activeWindowID == wWeChat)
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        #expect(driver.visibilityStatus(for: pidMowen) == .hidden)
        #expect(!container.tabStackAppHiddenWindowIDs.contains(wWeChat))
        #expect(container.tabStackAppHiddenWindowIDs.contains(wMowen))
    }

    @Test("T18: Declined app.hide falls back to per-window minimize, global bounce window blocks non-hidden inactive PIDs, and oscillation circuit breaker halts rapid implicit ping-pong")
    @MainActor
    func declinedHideFallbackBounceGuardAndCircuitBreaker() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let pidActive: pid_t = 9821
        let pidNoHide: pid_t = 9822
        let pidThird: pid_t = 9823
        driver.configure { _, decline in
            decline.insert(pidNoHide)
        }

        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let wActive = WindowID(98211)
        let wNoHide = WindowID(98221)
        let wThird = WindowID(98231)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNoHide, bundleIdentifier: "com.example.ccswitch", localizedName: "CC Switch", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidThird, bundleIdentifier: "com.example.adspower", localizedName: "AdsPower", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidActive, title: "kitty", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidActive)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNoHide, pid: pidNoHide, title: "CC Switch", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidNoHide)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wThird, pid: pidThird, title: "AdsPower", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidThird)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)

        let displayKey = try #require(container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: displayKey)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wActive, wNoHide, wThird]
        states[paneID]?.activeTabIndex = 0
        let epochBefore = container.postAnimationRaiseEpoch
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wActive)
        #expect(container.postAnimationRaiseEpoch > epochBefore)

        // 1. After 80ms declined-hide retry, pidNoHide MUST fall back to per-window AX minimize
        await waitUntil(timeoutMs: 1200) {
            container.tabStackMinimizedWindowIDs.contains(wNoHide)
                && (try? harness.axClient.readWindowSnapshot(pid: pidNoHide, windowID: wNoHide)?.isMinimized) == true
        }
        #expect(container.tabStackMinimizedWindowIDs.contains(wNoHide))
        #expect(!container.tabStackAppHiddenWindowIDs.contains(wNoHide))

        // 2. Global hide-bounce window suppresses focus bounce even for a non-app-hidden inactive tab PID
        container.lastTabStackHideUptimeByPID.removeValue(forKey: pidNoHide)
        container.lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
        #expect(container.shouldSuppressTabStackFocusBounce(forPID: pidNoHide, isExplicitSystemChromeClick: false))
        #expect(!container.shouldSuppressTabStackFocusBounce(forPID: pidNoHide, isExplicitSystemChromeClick: true))
        #expect(container.shouldSuppressTabStackFocusedWindowBounce(wNoHide, isExplicitSystemChromeClick: false))

        // 3. Per-pane oscillation circuit breaker halts 3rd rapid implicit switch inside 2.0s
        container.activateTabbedPaneForWindowIfNeeded(windowID: wThird, stageID: stageID, isExplicitSelection: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wThird)
        container.activateTabbedPaneForWindowIfNeeded(windowID: wActive, stageID: stageID, isExplicitSelection: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wActive)
        // 3rd implicit ping-pong trips breaker and MUST hold wActive
        container.activateTabbedPaneForWindowIfNeeded(windowID: wThird, stageID: stageID, isExplicitSelection: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wActive)
        // Explicit selection resets breaker and switches immediately
        container.activateTabbedPaneForWindowIfNeeded(windowID: wThird, stageID: stageID, isExplicitSelection: true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wThird)
    }

    @Test("T19: Multi-tab Stage switch hands off already-hidden inactive tabs without unhiding their processes and skips inactive AX frame writes")
    @MainActor
    func multiTabStageSwitchHandsOffHiddenInactiveTabsWithoutUnhide() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageT19-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let driver = FakeTabStackVisibilityDriver()
        let ax = FakeAXClient()
        let bridge = FakeSkyLightBridge()
        configureSIPEnforcedSkyLight(bridge)
        let vis = LiveWindowVisibilityController(axClient: ax, appVisibilityDriver: driver)
        let journal = WindowStashJournal(paths: AppSupportPaths(rootURL: dir))
        let spaceBridge = WindowSpaceBridge(bridge: bridge)
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal, miniaturizer: vis)

        let pidActive: pid_t = 9831
        let pidInactive1: pid_t = 9832
        let pidInactive2: pid_t = 9833
        let wActive = WindowID(98311)
        let wInactive1 = WindowID(98321)
        let wInactive2 = WindowID(98331)
        vis.registerWindows([wActive: pidActive, wInactive1: pidInactive1, wInactive2: pidInactive2])
        _ = try stash.stashWindows([
            StashWindowRequest(windowID: wActive, pid: pidActive, bundleIdentifier: "com.example.a", stageID: StageID(), displayUUID: "d1", originalFrame: nil),
            StashWindowRequest(windowID: wInactive1, pid: pidInactive1, bundleIdentifier: "com.example.b", stageID: StageID(), displayUUID: "d1", originalFrame: nil),
            StashWindowRequest(windowID: wInactive2, pid: pidInactive2, bundleIdentifier: "com.example.c", stageID: StageID(), displayUUID: "d1", originalFrame: nil)
        ])
        #expect(driver.visibilityStatus(for: pidActive) == .hidden)
        #expect(driver.visibilityStatus(for: pidInactive1) == .hidden)
        #expect(driver.visibilityStatus(for: pidInactive2) == .hidden)

        let unhideCountBefore = driver.unhideCalls.count
        let handoff = try stash.restoreWindows(
            [wActive, wInactive1, wInactive2],
            fallbackTargetSpaceID: nil,
            keepHiddenInactiveTabWindowIDs: [wInactive1, wInactive2]
        )
        // All 3 removed cleanly from stash journal, active PID unhidden, inactive PIDs NEVER woken!
        #expect(Set(handoff.result.restoredWindowIDs) == Set([wActive, wInactive1, wInactive2]))
        #expect(handoff.handedOffHiddenWindowIDs == Set([wInactive1, wInactive2]))
        #expect(handoff.handedOffHiddenPIDs == Set([pidInactive1, pidInactive2]))
        #expect(driver.visibilityStatus(for: pidActive) == .visible)
        #expect(driver.visibilityStatus(for: pidInactive1) == .hidden)
        #expect(driver.visibilityStatus(for: pidInactive2) == .hidden)
        #expect(Array(driver.unhideCalls.dropFirst(unhideCountBefore)) == [pidActive])
        #expect(!vis.isPIDHiddenByOpenStage(pidInactive1))
        #expect(!vis.isPIDHiddenByOpenStage(pidInactive2))
        #expect((try journal.pendingRescueEntries()).isEmpty)
    }

    @Test("T20: Reordering an inactive WeChat/Qt tab that stays offscreen after unhide triggers reopen rescue and drag-release suppresses stale-index tab tap")
    @MainActor
    func reorderOffscreenWeChatTriggersReopenRescueAndSuppressesStaleTap() async throws {
        // 1. Drag-release tap suppression guard prevents simultaneous Button release from activating stale pre-reorder index.
        #expect(PresetPaneTabOverlayView.shouldSuppressTabTapAfterDrag(isDragging: true, lastCompletedDragUptime: 0, nowUptime: 100.0))
        #expect(PresetPaneTabOverlayView.shouldSuppressTabTapAfterDrag(isDragging: false, lastCompletedDragUptime: 100.0, nowUptime: 100.05))
        #expect(!PresetPaneTabOverlayView.shouldSuppressTabTapAfterDrag(isDragging: false, lastCompletedDragUptime: 100.0, nowUptime: 100.40))
        #expect(!PresetPaneTabOverlayView.shouldSuppressTabTapAfterDrag(isDragging: false, lastCompletedDragUptime: 0, nowUptime: 100.0))

        // 2. Reordering hidden WeChat when WindowServer keeps wid offscreen after `app.unhide()` triggers reopen rescue.
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidMowen: pid_t = 9871
        let pidWeChat: pid_t = 9872
        let wMowen = WindowID(98711)
        let wWeChat = WindowID(98721)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMowen, pid: pidMowen, title: "创作 — 墨问", role: "AXWindow", subrole: "AXDialog", frame: CGRect(x: 448, y: 236, width: 1664, height: 1028), isMain: true, isFocused: true)
        ], for: pidMowen)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 448, y: 236, width: 1664, height: 1028), isMain: true, isFocused: false)
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)

        let displayKey = try #require(container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: displayKey)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wMowen, wWeChat]
        states[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wMowen)
        #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)

        // Simulate macOS 27 Qt/WeChat staying off-screen (on=0) after `app.unhide()` until reopen event fires.
        var weChatOnScreen = false
        var reopenedPairs: [(WindowID, pid_t)] = []
        container.stageManager.isWindowOnScreenInWindowServerOverride = { wid in
            wid == wWeChat ? weChatOnScreen : true
        }
        container.stageManager.openApplicationReopenOverride = { wid, pid in
            reopenedPairs.append((wid, pid))
            if wid == wWeChat {
                weChatOnScreen = true
            }
        }

        let overlayPaneID = try #require(container.overlayToRealPaneID.first(where: { $0.value.realPaneID == paneID })?.key)
        await container.handlePresetReorderTab(paneID: overlayPaneID, windowID: wWeChat, toIndex: 0)

        #expect(reopenedPairs.count == 1)
        #expect(reopenedPairs.first?.0 == wWeChat)
        #expect(reopenedPairs.first?.1 == pidWeChat)
        #expect(weChatOnScreen == true)
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        #expect(driver.visibilityStatus(for: pidMowen) == .hidden)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wWeChat, wMowen])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wWeChat)
    }

    @Test("T21: WindowInventoryCoordinator suppresses false windowClosed when AX close re-check throws cooldown or timeout on a live regular app")
    func closeConfirmationSuppressesTransientAXCooldownOrTimeoutErrors() async {
        let axClient = FakeAXClient()
        let pwaPID: pid_t = 12458
        let pwaWID = WindowID(561)
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(
                pid: pwaPID,
                bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk",
                localizedName: "Polymarket",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            )
        ])
        let pwaSnapshot = AXWindowSnapshot(
            windowID: pwaWID,
            pid: pwaPID,
            title: "Polymarket",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 4, y: 64, width: 1274, height: 1372),
            isMain: true,
            isFocused: false
        )
        axClient.setWindows([pwaSnapshot], for: pwaPID)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let topology = FakeDisplayTopologyProvider(monitors: [
            M2StageTestFixtures.makeMonitor()
        ])
        // Even if WindowServer probe momentarily returns false, a transient AX cooldown/timeout
        // must NOT confirm a window close while the regular process is still alive.
        let closeVerifier = FakeWindowCloseVerifier(presentWindows: [])
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            closeConfirmationDelay: .milliseconds(5)
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().map(\.windowID) == [pwaWID])

        // 1) Process enters AX cooldown after a transient windowDestroyed notification.
        axClient.setEnumerateError(.processInCooldown(pid: pwaPID, retryAfter: 30.0), for: pwaPID)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: pwaPID, windowID: pwaWID, kind: .windowDestroyed)
        )
        await coordinator.processPendingCloseConfirmationsNow()
        #expect(await coordinator.currentWindows().map(\.windowID) == [pwaWID])

        // 2) Same protection for transient `.cannotComplete` IPC timeout.
        axClient.setEnumerateError(.cannotComplete(pwaPID), for: pwaPID)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: pwaPID, windowID: pwaWID, kind: .windowDestroyed)
        )
        await coordinator.processPendingCloseConfirmationsNow()
        #expect(await coordinator.currentWindows().map(\.windowID) == [pwaWID])

        // 3) Once AX responds cleanly with [] and WindowServer agrees absent, genuine close succeeds.
        axClient.setEnumerateError(nil, for: pwaPID)
        axClient.setWindows([], for: pwaPID)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: pwaPID, windowID: pwaWID, kind: .windowDestroyed)
        )
        await coordinator.processPendingCloseConfirmationsNow()
        #expect(await coordinator.currentWindows().isEmpty)
    }

    @Test("T22: StageManager ignores transient SkyLight fullscreen reports during Space transition and restores fullscreen-detached windows to their original Stage in reconcileTrackedWindows")
    @MainActor
    func spaceTransitionGuardAndFullscreenReconcileReturnToOriginStage() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT22-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wPWA1 = M2StageTestFixtures.makeTrackedWindow(
            id: 506,
            pid: 10140,
            bundleIdentifier: "com.google.Chrome.app.bjcpbc",
            appName: "A股看板",
            title: "",
            frame: CGRect(x: 4, y: 64, width: 1274, height: 1372),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wPWA2 = M2StageTestFixtures.makeTrackedWindow(
            id: 561,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalion",
            appName: "Polymarket",
            title: "",
            frame: CGRect(x: 4, y: 64, width: 1274, height: 1372),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wPWA1, wPWA2],
            focusedWindowID: wWork.windowID
        )
        try await harness.manager.bootstrap()
        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wPWA1.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wPWA2.windowID, toStageID: stage3.id)
        #expect(harness.manager.activeStageID == stage2ID)
        #expect(Set(harness.manager.stage(for: stage3.id)?.windows ?? []) == Set([wPWA1.windowID, wPWA2.windowID]))

        // 1) Transient SkyLight fullscreen space query during Space animation (AX isFullscreen == false) must NOT detach Stage 3 windows.
        harness.nativeSpaceCoordinator.configure {
            $0.isSpaceTransitionActive = true
            $0.fullscreenWindowIDs = [wPWA1.windowID, wPWA2.windowID]
        }
        harness.windowTracker.emit(.snapshotUpdated([wWork, wPWA1, wPWA2]))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(Set(harness.manager.stage(for: stage3.id)?.windows ?? []) == Set([wPWA1.windowID, wPWA2.windowID]))

        // 2) Settled fullscreen detach followed by exit while Stage 2 is active must restore via reconcileTrackedWindows to Stage 3, NOT Stage 2.
        harness.nativeSpaceCoordinator.configure {
            $0.isSpaceTransitionActive = false
            $0.fullscreenWindowIDs = [wPWA1.windowID, wPWA2.windowID]
        }
        harness.windowTracker.emit(.snapshotUpdated([wWork, wPWA1, wPWA2]))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.isEmpty == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows == [wWork.windowID])

        harness.nativeSpaceCoordinator.configure {
            $0.isSpaceTransitionActive = false
            $0.fullscreenWindowIDs = []
        }
        harness.windowTracker.emit(.snapshotUpdated([wWork, wPWA1, wPWA2]))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(Set(harness.manager.stage(for: stage3.id)?.windows ?? []) == Set([wPWA1.windowID, wPWA2.windowID]))
        #expect(harness.manager.stage(for: stage2ID)?.windows == [wWork.windowID])
    }

    @Test("T23: StageManager restores transiently closed live (WindowID, pid) back to origin Stage even when same-bundle sibling exists, clears on moveWindow, and ignores recycled WindowID with new PID")
    @MainActor
    func detachedWindowOriginRestoresSameWindowIDAndPIDAcrossTransientClose() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT23-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        // Sibling with identical bundleID on another PID (models WeChat splash 100934 preventing bundle-level recentClosed recording).
        let wWeChatSibling = M2StageTestFixtures.makeTrackedWindow(
            id: 100934,
            pid: 554,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            title: "登录",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wWeChatMain = M2StageTestFixtures.makeTrackedWindow(
            id: 100942,
            pid: 553,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            title: "微信",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wPWA = M2StageTestFixtures.makeTrackedWindow(
            id: 561,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalion",
            appName: "Polymarket",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wWeChatSibling, wWeChatMain, wPWA],
            focusedWindowID: wWork.windowID
        )
        try await harness.manager.bootstrap()
        let stage2ID = harness.manager.stages[0].id
        let stage1 = try await harness.manager.createStage(name: "个人", switchToNewStage: false)
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wWeChatMain.windowID, toStageID: stage1.id)
        try await harness.manager.moveWindow(wPWA.windowID, toStageID: stage3.id)
        harness.manager.isolateInactiveAppFocusSteals = false

        // 1) Transient close of wWeChatMain while same-bundle sibling wWeChatSibling stays owned in Stage 2:
        //    bundle-level recentClosedStageByBundleID is skipped, yet same (100942, pid=553) must return to Stage 1.
        harness.windowTracker.emit(.windowClosed(wWeChatMain))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.recentClosedOriginStageID(forBundleIdentifier: "com.tencent.xinWeChat") == nil)
        #expect(harness.manager.stage(for: stage1.id)?.windows.contains(wWeChatMain.windowID) == false)

        harness.windowTracker.emit(.windowAdded(wWeChatMain))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage1.id)?.windows.contains(wWeChatMain.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wWeChatMain.windowID) == false)

        // 2) Same (561, pid=12458) pruned then returning in `.snapshotUpdated` returns to Stage 3 even if focused without isolation.
        let wPWAFocused = M2StageTestFixtures.makeTrackedWindow(
            id: 561,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalion",
            appName: "Polymarket",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        _ = try harness.manager.pruneWindows(notIn: Set([wWork.windowID, wWeChatSibling.windowID, wWeChatMain.windowID]))
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wPWA.windowID) == false)
        harness.windowTracker.emit(.snapshotUpdated([wWork, wWeChatSibling, wWeChatMain, wPWAFocused]))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wPWA.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wPWA.windowID) == false)

        // 3) Explicit moveWindow updates/clears stale origin so a subsequent transient close returns to the NEW Stage (Stage 2).
        try await harness.manager.moveWindow(wPWA.windowID, toStageID: stage2ID)
        harness.windowTracker.emit(.windowClosed(wPWA))
        await harness.manager.waitForPendingTrackerEvents()
        harness.windowTracker.emit(.windowAdded(wPWA))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wPWA.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wPWA.windowID) == false)

        // 4) Recycled WindowID with a DIFFERENT PID must NOT inherit Stage 3.
        try await harness.manager.moveWindow(wPWA.windowID, toStageID: stage3.id)
        harness.windowTracker.emit(.windowClosed(wPWA))
        await harness.manager.waitForPendingTrackerEvents()
        let wRecycledDifferentPID = M2StageTestFixtures.makeTrackedWindow(
            id: 561,
            pid: 99999,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "New",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        harness.windowTracker.emit(.windowAdded(wRecycledDifferentPID))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wRecycledDifferentPID.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wRecycledDifferentPID.windowID) == false)
    }

    @Test("T24: StageManager clears remembered detached window origin when origin Stage is deleted")
    @MainActor
    func detachedWindowOriginClearedWhenOriginStageDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT24-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wPWA = M2StageTestFixtures.makeTrackedWindow(
            id: 78118,
            pid: 15477,
            bundleIdentifier: "com.google.Chrome.app.kmmfmgg",
            appName: "Alpha派",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wPWA],
            focusedWindowID: wWork.windowID
        )
        try await harness.manager.bootstrap()
        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wPWA.windowID, toStageID: stage3.id)

        harness.windowTracker.emit(.windowClosed(wPWA))
        await harness.manager.waitForPendingTrackerEvents()
        try await harness.manager.deleteStage(id: stage3.id, moveWindowsTo: stage2ID)

        harness.windowTracker.emit(.windowAdded(wPWA))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wPWA.windowID) == true)
    }

    @Test("T25: LiveWindowCloseVerifier fails open when CGWindowListCopyWindowInfo returns nil")
    func liveWindowCloseVerifierFailsOpenOnNilWindowList() {
        #expect(
            LiveWindowCloseVerifier.isWindowPresent(
                windowID: WindowID(561),
                pid: 12458,
                inOptionalWindowInfoList: nil
            ) == true
        )
        #expect(
            LiveWindowCloseVerifier.isWindowPresent(
                windowID: WindowID(561),
                pid: 12458,
                inOptionalWindowInfoList: []
            ) == false
        )
    }

    @Test("T26: hideForStageTransition clears active tab panels immediately while preserving pooled panels and disabling panel window animations")
    @MainActor
    func hideForStageTransitionClearsActivePanelsWhilePreservingPool() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        func makeSolvedLayout(paneIDs: [UUID], windowBase: UInt32) -> BentoSolvedLayout {
            let panes = paneIDs.enumerated().map { idx, id in
                let wid = WindowID(windowBase + UInt32(idx))
                let frame = CGRect(x: CGFloat(idx) * 400, y: 25, width: 400, height: 800)
                let tabBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 28)
                let content = CGRect(x: frame.minX, y: frame.minY + 28, width: frame.width, height: frame.height - 28)
                let runtime = BentoPaneRuntimeState(
                    id: id,
                    title: "Pane \(idx)",
                    windowIDs: [wid],
                    activeTabIndex: 0,
                    mruWindowIDs: [wid]
                )
                return BentoSolvedPane(
                    id: id,
                    frame: frame,
                    tabBarFrame: tabBar,
                    contentFrame: content,
                    runtime: runtime,
                    activeWindowID: wid,
                    inactiveWindowIDs: []
                )
            }
            return BentoSolvedLayout(
                presetID: UUID(),
                isLockedStructure: false,
                panes: panes,
                splitHandles: [],
                windowMutations: []
            )
        }

        let stageAPanes = [UUID(), UUID(), UUID()]
        let stageBPanes = [UUID()]
        let stageCPanes = [UUID(), UUID(), UUID()]

        controller.show(layout: makeSolvedLayout(paneIDs: stageAPanes, windowBase: 500), primaryDisplayHeight: 900)
        let stageAObjectIDs = Set(controller.activePanels.values.map(ObjectIdentifier.init))
        #expect(stageAObjectIDs.count == 3)
        #expect(controller.activePanels.values.allSatisfy { $0.animationBehavior == .none })

        // Instant transition hide drops every active panel immediately while retaining them in the reuse pool.
        controller.hideForStageTransition()
        #expect(controller.activePanels.isEmpty)
        #expect(controller.activeModels.isEmpty)
        #expect(controller.paneFramesCGByID.isEmpty)
        #expect(!controller.isShowing)
        #expect(controller.recycledPanelCount == 3)

        // Switching to a 1-pane Stage reuses 1 panel and keeps the remaining 2 idle in the pool.
        controller.show(layout: makeSolvedLayout(paneIDs: stageBPanes, windowBase: 600), primaryDisplayHeight: 900)
        #expect(controller.activePanels.count == 1)
        #expect(controller.recycledPanelCount == 2)
        #expect(controller.reusedPanelCount == 1)
        let stageBID = controller.activePanels.values.first.map(ObjectIdentifier.init)
        #expect(stageBID.map { stageAObjectIDs.contains($0) } == true)

        // Hide again and expand back to 3 panes: exact same 3 LiquidGlassPanel instances come right back.
        controller.hideForStageTransition()
        #expect(controller.activePanels.isEmpty)
        #expect(controller.recycledPanelCount == 3)

        controller.show(layout: makeSolvedLayout(paneIDs: stageCPanes, windowBase: 700), primaryDisplayHeight: 900)
        let stageCObjectIDs = Set(controller.activePanels.values.map(ObjectIdentifier.init))
        #expect(stageCObjectIDs == stageAObjectIDs)
        #expect(controller.reusedPanelCount == 4)
        #expect(controller.recycledPanelCount == 0)
    }

    @Test("T27: StageManager fires transition visibility hooks inside freeze before stash and after commit, skipping no-op and deferred switches")
    @MainActor
    func stageManagerTransitionVisibilityHookOrderingAndGuards() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-t27-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 9701,
            pid: 7001,
            bundleIdentifier: "com.example.one",
            appName: "One",
            title: "One",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = M2StageTestFixtures.makeTrackedWindow(
            id: 9702,
            pid: 7002,
            bundleIdentifier: "com.example.two",
            appName: "Two",
            title: "Two",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        let spyStash = FaultInjectingWindowStash(underlying: harness.windowStash)
        let clock = harness.clock
        let manager = StageManager(
            stageStore: harness.stageStore,
            windowStash: spyStash,
            spaceBridge: harness.spaceBridge,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            desktopExposure: harness.desktopExposure,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            policy: harness.policy,
            stashJournal: harness.stashJournal,
            now: { clock.now }
        )
        try await manager.bootstrap()
        let stage1ID = manager.stages[0].id
        let stage2 = try await manager.createStage(name: "Stage 2", switchToNewStage: false)
        try await manager.moveWindow(w2.windowID, toStageID: stage2.id)

        var timeline: [String] = []
        var wasFrozenDuringWillCommit = false
        var stashCountDuringWillCommit = -1
        var activeStageDuringDidCommit: StageID?
        var raiseCountDuringDidCommit = -1

        let eventToken = manager.eventsPublisher.sink { event in
            if case .stageSwitched = event {
                timeline.append("stageSwitched")
            }
        }
        defer { _ = eventToken }

        let baselineRaiseCount = harness.windowAccessibility.operations.filter {
            if case .raise = $0 { return true }
            return false
        }.count

        manager.onWillCommitSwitchVisibility = {
            wasFrozenDuringWillCommit = harness.spaceBridge.isCompositorFrozen
            stashCountDuringWillCommit = spyStash.stashCallHistory.count
            timeline.append("willCommitVisibility")
        }
        manager.onDidCommitSwitchState = { committedID in
            activeStageDuringDidCommit = manager.activeStageID
            let currentRaises = harness.windowAccessibility.operations.filter {
                if case .raise = $0 { return true }
                return false
            }.count
            raiseCountDuringDidCommit = currentRaises - baselineRaiseCount
            timeline.append("didCommitState:\(committedID == stage2.id)")
        }
        manager.onDidAbortSwitchVisibility = {
            timeline.append("didAbortVisibility")
        }

        // 1. No-op switch to already-active stage must NOT touch visibility hooks.
        let noopResult = try await manager.switchToStage(stage1ID)
        if case .alreadyActive = noopResult {} else {
            Issue.record("Expected .alreadyActive, got \(noopResult)")
        }
        #expect(timeline.isEmpty)

        // 2. Deferred switch during native Space transition must NOT hide active tab bars.
        harness.nativeSpaceCoordinator.configure { $0.isSpaceTransitionActive = true }
        let deferredResult = try await manager.switchToStage(stage2.id)
        if case .deferred = deferredResult {} else {
            Issue.record("Expected .deferred, got \(deferredResult)")
        }
        #expect(timeline.isEmpty)
        harness.nativeSpaceCoordinator.configure { $0.isSpaceTransitionActive = false }

        // 3. Real switch hides under compositor freeze BEFORE stash, then commits state BEFORE raiseWindow & stageSwitched.
        spyStash.clearCallHistory()
        _ = try await manager.switchToStage(stage2.id)
        #expect(wasFrozenDuringWillCommit == true)
        #expect(stashCountDuringWillCommit == 0)
        #expect(activeStageDuringDidCommit == stage2.id)
        #expect(raiseCountDuringDidCommit == 0)
        #expect(timeline == ["willCommitVisibility", "didCommitState:true", "stageSwitched"])
        #expect(harness.windowAccessibility.operations.contains(.raise(w2.windowID)))
    }

    @Test("T28: StageManager invokes onDidAbortSwitchVisibility when stashWindows throws so overlays recover")
    @MainActor
    func stageManagerInvokesAbortHookWhenStashThrows() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-t28-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 9801,
            pid: 7101,
            bundleIdentifier: "com.example.alpha",
            appName: "Alpha",
            title: "Alpha",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = M2StageTestFixtures.makeTrackedWindow(
            id: 9802,
            pid: 7102,
            bundleIdentifier: "com.example.beta",
            appName: "Beta",
            title: "Beta",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        let faultStash = FaultInjectingWindowStash(underlying: harness.windowStash)
        let clock = harness.clock
        let manager = StageManager(
            stageStore: harness.stageStore,
            windowStash: faultStash,
            spaceBridge: harness.spaceBridge,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            desktopExposure: harness.desktopExposure,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            policy: harness.policy,
            stashJournal: harness.stashJournal,
            now: { clock.now }
        )
        try await manager.bootstrap()
        let stage1ID = manager.stages[0].id
        let stage2 = try await manager.createStage(name: "Stage 2", switchToNewStage: false)
        try await manager.moveWindow(w2.windowID, toStageID: stage2.id)

        var willCommitCount = 0
        var didCommitCount = 0
        var didAbortCount = 0
        manager.onWillCommitSwitchVisibility = { willCommitCount += 1 }
        manager.onDidCommitSwitchState = { _ in didCommitCount += 1 }
        manager.onDidAbortSwitchVisibility = { didAbortCount += 1 }

        faultStash.setStashError(WindowSpaceStashError.leaseAcquisitionFailed, oneShot: true)
        do {
            _ = try await manager.switchToStage(stage2.id)
            Issue.record("Expected stash error to propagate")
        } catch {
            // expected
        }
        #expect(willCommitCount == 1)
        #expect(didCommitCount == 0)
        #expect(didAbortCount == 1)
        #expect(manager.activeStageID == stage1ID)
    }

    @Test("T29: AppContainer clears outgoing tab bars immediately on switch and swaps cached incoming tab bars before async layout runs")
    @MainActor
    func appContainerClearsOutgoingAndSwapsCachedIncomingTabBarsImmediately() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let wA1 = WindowID(99101)
        let wA2 = WindowID(99102)
        let wB1 = WindowID(99201)
        let wC1 = WindowID(99301)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9911, bundleIdentifier: "com.example.a1", localizedName: "A1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9912, bundleIdentifier: "com.example.a2", localizedName: "A2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9921, bundleIdentifier: "com.example.b1", localizedName: "B1", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9931, bundleIdentifier: "com.example.c1", localizedName: "C1", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA1, pid: 9911, title: "A1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 600, height: 700), isMain: true, isFocused: true)
        ], for: 9911)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA2, pid: 9912, title: "A2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 600, y: 40, width: 600, height: 700), isMain: true, isFocused: false)
        ], for: 9912)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB1, pid: 9921, title: "B1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 800, height: 700), isMain: true, isFocused: false)
        ], for: 9921)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wC1, pid: 9931, title: "C1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 800, height: 700), isMain: true, isFocused: false)
        ], for: 9931)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageAID = try #require(container.stageManager.activeStageID)
        let stageB = try await container.stageManager.createStage(name: "Stage B", switchToNewStage: false)
        let stageC = try await container.stageManager.createStage(name: "Stage C", switchToNewStage: false)
        try await container.stageManager.moveWindow(wB1, toStageID: stageB.id)
        try await container.stageManager.moveWindow(wC1, toStageID: stageC.id)

        _ = try container.stageManager.setStageMode(id: stageAID, mode: .tabbedLayout)
        _ = try container.stageManager.setStageMode(id: stageB.id, mode: .tabbedLayout)
        _ = try container.stageManager.setStageMode(id: stageC.id, mode: .tabbedLayout)

        // Assign a multi-pane preset to Stage A and a 1-pane preset to Stage B.
        let presets = container.tabbedPresetStore.allPresets()
        let multiPanePreset = try #require(presets.first(where: { $0.rootNode.allPaneIDs.count >= 2 }))
        let singlePanePreset = try #require(presets.first(where: { $0.rootNode.allPaneIDs.count == 1 }))
        try container.tabbedPresetStore.assignPreset(multiPanePreset.id, to: stageAID, persist: false)
        try container.tabbedPresetStore.assignPreset(singlePanePreset.id, to: stageB.id, persist: false)
        try container.tabbedPresetStore.assignPreset(singlePanePreset.id, to: stageC.id, persist: false)

        // Populate cached pane state for Stage B by visiting it once, then return to Stage A.
        _ = try await container.stageManager.switchToStage(stageB.id)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
        #expect(container.presetPaneTabOverlayController.activePanels.count == 1)

        _ = try await container.stageManager.switchToStage(stageAID)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
        let stageAPaneCount = container.presetPaneTabOverlayController.activePanels.count
        #expect(stageAPaneCount >= 2)

        // Wrap StageManager hooks to observe overlay state right at `stageSwitched` (before async handleActivatedStageLayout runs).
        var observedPanelCountAtStageSwitched = -1
        var observedWindowIDsAtStageSwitched: Set<WindowID> = []
        let sub = container.stageManager.eventsPublisher.sink { event in
            if case let .stageSwitched(summary) = event {
                observedPanelCountAtStageSwitched = container.presetPaneTabOverlayController.activePanels.count
                observedWindowIDsAtStageSwitched = Set(
                    container.presetPaneTabOverlayController.activeModels.values.flatMap { $0.tabs.map(\.windowID) }
                )
                _ = summary
            }
        }
        defer { _ = sub }

        // A -> B (cached 1-pane): immediately swapped to Stage B's 1 pane at stageSwitched with zero Stage A residue.
        _ = try await container.stageManager.switchToStage(stageB.id)
        #expect(observedPanelCountAtStageSwitched == 1)
        #expect(observedWindowIDsAtStageSwitched.contains(wB1))
        #expect(!observedWindowIDsAtStageSwitched.contains(wA1))
        #expect(!observedWindowIDsAtStageSwitched.contains(wA2))
        #expect(container.presetPaneTabOverlayController.reusedPanelCount >= 1)

        // B -> C (uncached first visit): outgoing Stage B bar is already hidden (0 active panels) at stageSwitched!
        _ = try await container.stageManager.switchToStage(stageC.id)
        #expect(observedPanelCountAtStageSwitched == 0)
        #expect(observedWindowIDsAtStageSwitched.isEmpty)
    }

    @Test("T30: WindowSpaceStash batches managedDisplaySpaces and skips alpha IPC under miniaturizeHide; WindowServer readiness marks onscreen PIDs ready")
    func stashBatchesSkyLightQueriesAndWindowServerReadinessSkipsOnscreenPIDs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-t30-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        try paths.ensureDirectoriesExist()
        let journal = WindowStashJournal(paths: paths, asyncWriteQueueEnabled: false)
        let caps = SkyLightCapabilities(
            frameworkLoaded: true,
            connection: true,
            updateFreeze: true,
            windowSpaces: true,
            windowAlpha: false,
            managedDisplaySpaces: true,
            privateSpaceLifecycle: false,
            menuBarDisplaySwitch: false,
            displayUUIDBridge: true
        )
        let fakeBridge = FakeSkyLightBridge(capabilities: caps)
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let miniaturizer = FakeWindowMiniaturizer()
        let stash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: journal,
            miniaturizer: miniaturizer
        )

        let requests = (0..<10).map { idx in
            StashWindowRequest(
                windowID: WindowID(UInt32(88000 + idx)),
                pid: pid_t(8800 + idx),
                bundleIdentifier: "com.example.app\(idx)",
                stageID: StageID(),
                displayUUID: "DISPLAY-PRIMARY-UUID",
                originalFrame: PersistedRect(CGRect(x: 0, y: 0, width: 800, height: 600))
            )
        }
        let result = try stash.stashWindows(requests)
        #expect(result.records.count == 10)
        let snap = fakeBridge.snapshot()
        #expect(snap.copyManagedDisplaySpacesCallCount <= 1)
        #expect(snap.getWindowAlphaCallCount == 0)

        let ready = StageManager.readyPIDsFromOnscreenWindowIDs(
            candidatePIDs: [101, 102, 103],
            expectedWIDsByPID: [
                101: [WindowID(1001)],
                102: [WindowID(2001), WindowID(2002)],
                103: []
            ],
            onscreenWindowIDs: [WindowID(1001), WindowID(2002)]
        )
        #expect(ready == Set<pid_t>([101, 102]))
    }

    @Test("T31: BentoLayoutSolver.reorderTabs moves multi-selected tabs preserving relative order rightward, leftward, and in-place")
    func bentoSolverReorderTabsPreservesRelativeOrder() throws {
        let solver = BentoLayoutSolver()
        let paneID = UUID()
        let wA = WindowID(1)
        let wB = WindowID(2)
        let wC = WindowID(3)
        let wD = WindowID(4)
        let wE = WindowID(5)

        func makeStates() -> [UUID: BentoPaneRuntimeState] {
            [
                paneID: BentoPaneRuntimeState(
                    id: paneID,
                    title: "Main",
                    windowIDs: [wA, wB, wC, wD, wE],
                    activeTabIndex: 0,
                    mruWindowIDs: [wA]
                )
            ]
        }

        // 1. Non-contiguous {B, D} dragged right onto E(4) -> [A, C, E, B, D], lead B active (index 3).
        var s1 = makeStates()
        try solver.reorderTabs([wD, wB], leadWindowID: wB, toIndex: 4, inPane: paneID, paneStates: &s1)
        #expect(s1[paneID]?.windowIDs == [wA, wC, wE, wB, wD])
        #expect(s1[paneID]?.activeWindowID == wB)

        // 2. Non-contiguous {B, D} dragged left onto A(0) -> [B, D, A, C, E], lead D active (index 1).
        var s2 = makeStates()
        try solver.reorderTabs([wB, wD], leadWindowID: wD, toIndex: 0, inPane: paneID, paneStates: &s2)
        #expect(s2[paneID]?.windowIDs == [wB, wD, wA, wC, wE])
        #expect(s2[paneID]?.activeWindowID == wD)

        // 3. Contiguous {A, B} dragged right past C(2) -> [C, A, B, D, E], lead A active.
        var s3 = makeStates()
        try solver.reorderTabs([wA, wB], leadWindowID: wA, toIndex: 2, inPane: paneID, paneStates: &s3)
        #expect(s3[paneID]?.windowIDs == [wC, wA, wB, wD, wE])
        #expect(s3[paneID]?.activeWindowID == wA)

        // 4. Single unfocused tab D dragged left to index 1 -> [A, D, B, C, E].
        var s4 = makeStates()
        try solver.reorderTabs([wD], leadWindowID: wD, toIndex: 1, inPane: paneID, paneStates: &s4)
        #expect(s4[paneID]?.windowIDs == [wA, wD, wB, wC, wE])
        #expect(s4[paneID]?.activeWindowID == wD)
    }

    @Test("T32: PresetPaneTabOverlayController manages Cmd/Shift multi-select without focusing, scopes to one pane, prunes closed tabs, and resolves drag payloads")
    @MainActor
    func presetPaneTabOverlayMultiSelectStateAndDragPayloads() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        let pane1 = UUID()
        let pane2 = UUID()
        let w1 = WindowID(3101)
        let w2 = WindowID(3102)
        let w3 = WindowID(3103)
        let w4 = WindowID(3104)
        let w5 = WindowID(3201)

        func makeLayout(pane1Windows: [WindowID], active1: Int = 0) -> BentoSolvedLayout {
            let p1 = BentoSolvedPane(
                id: pane1,
                frame: CGRect(x: 0, y: 25, width: 600, height: 800),
                tabBarFrame: CGRect(x: 0, y: 25, width: 600, height: 28),
                contentFrame: CGRect(x: 0, y: 53, width: 600, height: 772),
                runtime: BentoPaneRuntimeState(id: pane1, title: "P1", windowIDs: pane1Windows, activeTabIndex: active1),
                activeWindowID: pane1Windows.indices.contains(active1) ? pane1Windows[active1] : nil,
                inactiveWindowIDs: pane1Windows.enumerated().compactMap { $0.offset == active1 ? nil : $0.element }
            )
            let p2 = BentoSolvedPane(
                id: pane2,
                frame: CGRect(x: 600, y: 25, width: 600, height: 800),
                tabBarFrame: CGRect(x: 600, y: 25, width: 600, height: 28),
                contentFrame: CGRect(x: 600, y: 53, width: 600, height: 772),
                runtime: BentoPaneRuntimeState(id: pane2, title: "P2", windowIDs: [w5], activeTabIndex: 0),
                activeWindowID: w5,
                inactiveWindowIDs: []
            )
            return BentoSolvedLayout(presetID: UUID(), isLockedStructure: false, panes: [p1, p2], splitHandles: [], windowMutations: [])
        }

        var selectedActivations: [(UUID, Int)] = []
        controller.onSelectTab = { paneID, idx in
            selectedActivations.append((paneID, idx))
        }

        controller.show(layout: makeLayout(pane1Windows: [w1, w2, w3, w4], active1: 0), primaryDisplayHeight: 900)

        // Cmd-click two unfocused tabs (w4, w2): does NOT trigger focus/activation; ordered visually as [w2, w4].
        controller.handleTabClick(paneID: pane1, index: 3, commandPressed: true, shiftPressed: false)
        controller.handleTabClick(paneID: pane1, index: 1, commandPressed: true, shiftPressed: false)
        #expect(selectedActivations.isEmpty)
        #expect(controller.selectedWindowIDs(inPane: pane1) == [w2, w4])
        #expect(controller.activeModels[pane1]?.tabs.filter(\.isSelected).map(\.windowID) == [w2, w4])
        #expect(controller.resolvedDraggedWindowIDs(forPane: pane1, leadWindowID: w4) == [w2, w4])
        // Dragging an unselected unfocused tab (w3) returns only [w3].
        #expect(controller.resolvedDraggedWindowIDs(forPane: pane1, leadWindowID: w3) == [w3])

        // Shift-click index 3 with anchor w2 selects contiguous [w2, w3, w4].
        controller.handleTabClick(paneID: pane1, index: 3, commandPressed: false, shiftPressed: true)
        #expect(controller.selectedWindowIDs(inPane: pane1) == [w2, w3, w4])
        #expect(selectedActivations.isEmpty)

        // Closing w3 prunes it automatically on next show(layout:).
        controller.show(layout: makeLayout(pane1Windows: [w1, w2, w4], active1: 0), primaryDisplayHeight: 900)
        #expect(controller.selectedWindowIDs(inPane: pane1) == [w2, w4])

        // Cmd-clicking a tab in pane2 clears pane1 selection.
        controller.handleTabClick(paneID: pane2, index: 0, commandPressed: true, shiftPressed: false)
        #expect(controller.selectedWindowIDs(inPane: pane1).isEmpty)
        #expect(controller.selectedWindowIDs(inPane: pane2) == [w5])

        // Plain click clears selection and triggers onSelectTab.
        controller.handleTabClick(paneID: pane1, index: 1, commandPressed: false, shiftPressed: false)
        #expect(controller.selectedWindowIDs(inPane: pane2).isEmpty)
        #expect(selectedActivations.count == 1)
        #expect(selectedActivations[0].0 == pane1 && selectedActivations[0].1 == 1)

        // Transition hide clears any remaining selection.
        controller.handleTabClick(paneID: pane1, index: 2, commandPressed: true, shiftPressed: false)
        #expect(controller.selectedWindowIDs(inPane: pane1) == [w4])
        controller.hideForStageTransition()
        #expect(controller.selectedWindowIDsByPaneID.isEmpty)
    }

    @Test("T33: TabChipInteractionNSView supports first-mouse unfocused drag without click suppression failure and forwards Cmd/Shift click modifiers")
    @MainActor
    func tabChipInteractionNSViewFirstMouseDragAndModifierClicks() {
        let view = TabChipInteractionNSView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        #expect(view.acceptsFirstMouse(for: nil) == true)

        var clicks: [(cmd: Bool, shift: Bool)] = []
        var dragChangedCount = 0
        var lastEndedTranslation: CGSize?
        var lastEndedOption = false
        view.onClick = { cmd, shift in
            clicks.append((cmd, shift))
        }
        view.onDragChanged = { _, _, _ in
            dragChangedCount += 1
        }
        view.onDragEnded = { translation, _, opt in
            lastEndedTranslation = translation
            lastEndedOption = opt
        }

        // 1. Direct drag >= 4pt starts immediately and NEVER invokes onClick.
        view.simulatePointerDown(screenAppKitPoint: CGPoint(x: 100, y: 800), modifiers: [])
        view.simulatePointerDragged(screenAppKitPoint: CGPoint(x: 112, y: 800), modifiers: [.option])
        view.simulatePointerUp(screenAppKitPoint: CGPoint(x: 130, y: 790), localPoint: CGPoint(x: 14, y: 14), modifiers: [.option])
        #expect(dragChangedCount == 1)
        #expect(lastEndedTranslation == CGSize(width: 30, height: 10))
        #expect(lastEndedOption == true)
        #expect(clicks.isEmpty)

        // 2. Cmd-click where user releases Cmd just before mouseUp still delivers commandPressed = true.
        view.simulatePointerDown(screenAppKitPoint: CGPoint(x: 100, y: 800), modifiers: [.command])
        view.simulatePointerUp(screenAppKitPoint: CGPoint(x: 101, y: 800), localPoint: CGPoint(x: 14, y: 14), modifiers: [])
        #expect(clicks.count == 1)
        #expect(clicks[0].cmd == true && clicks[0].shift == false)
    }

    @Test("T34: AppContainer supports batch merge, split-drop (unhiding unfocused lead tab), reorder, and cascaded tear-off for multi-selected tabs")
    @MainActor
    func appContainerBatchMultiTabMergeSplitReorderAndTearOff() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let w1 = WindowID(94101)
        let w2 = WindowID(94102)
        let w3 = WindowID(94103)
        let w4 = WindowID(94104)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9411, bundleIdentifier: "com.example.t1", localizedName: "T1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9412, bundleIdentifier: "com.example.t2", localizedName: "T2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9413, bundleIdentifier: "com.example.t3", localizedName: "T3", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9414, bundleIdentifier: "com.example.t4", localizedName: "T4", isRegularActivationPolicy: true, isActive: false)
        ])
        for (wid, pid, title, focused) in [(w1, pid_t(9411), "T1", true), (w2, pid_t(9412), "T2", false), (w3, pid_t(9413), "T3", false), (w4, pid_t(9414), "T4", false)] {
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wid, pid: pid, title: title, role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: focused)
            ], for: pid)
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        let twoPanePreset = try #require(container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.allPaneIDs.count == 2 }))
        try container.tabbedPresetStore.assignPreset(twoPanePreset.id, to: stageID, persist: false)
        let monitor = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
        let paneIDs = twoPanePreset.rootNode.allPaneIDs
        let paneA = paneIDs[0]
        let paneB = paneIDs[1]

        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "A", windowIDs: [w1, w2, w3, w4], activeTabIndex: 0, mruWindowIDs: [w1]),
            paneB: BentoPaneRuntimeState(id: paneB, title: "B", windowIDs: [], activeTabIndex: 0, mruWindowIDs: [])
        ]
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)

        // 1. Batch intra-pane reorder of unfocused [w2, w4] -> front [w2, w4, w1, w3].
        await container.handlePresetReorderTabs(paneID: paneA, windowIDs: [w2, w4], leadWindowID: w2, toIndex: 0)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w2, w4, w1, w3])

        // 2. Batch merge unfocused [w4, w3] from paneA -> paneB (keeping w2, w1 in paneA).
        let merged = await container.handlePresetMergeDrop(
            windowIDs: [w4, w3],
            leadWindowID: w4,
            sourcePaneID: paneA,
            targetPaneID: paneB
        )
        #expect(merged == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w2, w1])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.windowIDs == [w4, w3])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.activeWindowID == w4)

        // 3. Batch split-drop of [w4, w3] with simulated hidden unfocused lead w3 creates one new pane and unhides w3.
        container.tabStackAppHiddenWindowIDs.insert(w3)
        let beforePaneCount = container.bentoPaneStatesByStageDisplay[sdKey]?.count ?? 0
        await container.handlePresetSplitDrop(
            windowIDs: [w4, w3],
            leadWindowID: w3,
            fromPane: paneB,
            ontoPane: paneA,
            axis: .horizontal,
            slot: .second,
            ratio: 0.5,
            closeEmptySource: true
        )
        let afterStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(afterStates.count == beforePaneCount) // split +1, closed empty paneB -1
        let splitPane = try #require(afterStates.values.first(where: { $0.windowIDs == [w4, w3] }))
        #expect(splitPane.activeWindowID == w3)
        #expect(!container.tabStackAppHiddenWindowIDs.contains(w3))

        // 4. Batch tear-off detaches [w4, w3] to floating windows.
        let splitOverlayID = container.overlayToRealPaneID.first(where: { $0.value.realPaneID == splitPane.id })?.key ?? splitPane.id
        await container.handlePresetTearOffTabs(paneID: splitOverlayID, windowIDs: [w4, w3])
        #expect(container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w4) == .keepFloating)
        #expect(container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: w3) == .keepFloating)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[splitPane.id]?.windowIDs.isEmpty == true)
    }

    @Test("T35: Dragging multi-selected unfocused tabs onto StagesBar moves or Option-shares the whole group to the target Stage")
    @MainActor
    func draggingMultiSelectedUnfocusedTabsOntoStagesBarMovesBatch() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.stageSwitchOnSend = false

        let w1 = WindowID(95101)
        let w2 = WindowID(95102)
        let w3 = WindowID(95103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9511, bundleIdentifier: "com.example.s1", localizedName: "S1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9512, bundleIdentifier: "com.example.s2", localizedName: "S2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9513, bundleIdentifier: "com.example.s3", localizedName: "S3", isRegularActivationPolicy: true, isActive: false)
        ])
        for (wid, pid, title, focused) in [(w1, pid_t(9511), "S1", true), (w2, pid_t(9512), "S2", false), (w3, pid_t(9513), "S3", false)] {
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wid, pid: pid, title: title, role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 700, height: 700), isMain: true, isFocused: focused)
            ], for: pid)
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Dest", switchToNewStage: false)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        _ = try container.stageManager.setStageMode(id: stage2.id, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)

        let monitor = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: monitor.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey]?[paneID] = BentoPaneRuntimeState(
            id: paneID,
            title: "Main",
            windowIDs: [w1, w2, w3],
            activeTabIndex: 0,
            mruWindowIDs: [w1]
        )
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)

        // Show StagesBar and compute a point directly over stage2's card.
        container.stagesBarController.show(onDisplayID: nil, pinned: true)
        let panelFrame = try #require(container.stagesBarController.activePanel?.frame)
        let cards = container.stagesBarController.cards
        let stage2Idx = try #require(cards.firstIndex(where: { $0.id == stage2.id }))
        let cardPoint: CGPoint
        if container.stagesBarController.configuration.edge == .left || container.stagesBarController.configuration.edge == .right {
            let slotH = panelFrame.height / CGFloat(max(1, cards.count))
            cardPoint = CGPoint(x: panelFrame.midX, y: panelFrame.maxY - (CGFloat(stage2Idx) + 0.5) * slotH)
        } else {
            let slotW = panelFrame.width / CGFloat(max(1, cards.count))
            cardPoint = CGPoint(x: panelFrame.minX + (CGFloat(stage2Idx) + 0.5) * slotW, y: panelFrame.midY)
        }

        // Drag changed highlights stage2 card on StagesBar.
        container.handleTabDualDragChanged(
            sourcePaneID: paneID,
            windowIDs: [w2, w3],
            leadWindowID: w2,
            globalAppKitPoint: cardPoint,
            optionPressed: false
        )
        #expect(container.stagesBarController.viewModel.externalDropTargetedStageID == stage2.id)

        // Drag ended moves both unfocused tabs [w2, w3] to stage2 while keeping active w1 in stage1.
        await container.handleTabDualDragEnded(
            sourcePaneID: paneID,
            windowIDs: [w2, w3],
            leadWindowID: w2,
            sourceIndex: 1,
            translation: .zero,
            globalAppKitPoint: cardPoint,
            optionPressed: false
        )
        #expect(container.stagesBarController.viewModel.externalDropTargetedStageID == nil)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(w2) == true)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(w3) == true)
        #expect(container.stageManager.stage(for: stage1ID)?.windows == [w1])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [w1])
    }

    @Test("T36: Multi-pane whole tab box drag does not move sibling panes or canvasBounds and swaps all tabs onto dashed swap target")
    @MainActor
    func multiPaneWholeTabBoxDragIsolatesSiblingsAndSwapsAllTabs() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let wA1 = WindowID(96101)
        let wA2 = WindowID(96102)
        let wB1 = WindowID(96201)
        let wB2 = WindowID(96202)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9611, bundleIdentifier: "com.example.pa1", localizedName: "PA1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9612, bundleIdentifier: "com.example.pa2", localizedName: "PA2", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9621, bundleIdentifier: "com.example.pb1", localizedName: "PB1", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9622, bundleIdentifier: "com.example.pb2", localizedName: "PB2", isRegularActivationPolicy: true, isActive: false)
        ])
        for (wid, pid, title, focused) in [
            (wA1, pid_t(9611), "PA1", true),
            (wA2, pid_t(9612), "PA2", false),
            (wB1, pid_t(9621), "PB1", false),
            (wB2, pid_t(9622), "PB2", false)
        ] {
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wid, pid: pid, title: title, role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 600, height: 700), isMain: true, isFocused: focused)
            ], for: pid)
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        let twoPanePreset = try #require(container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.allPaneIDs.count == 2 }))
        try container.tabbedPresetStore.assignPreset(twoPanePreset.id, to: stageID, persist: false)
        let monitor = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)
        let paneA = twoPanePreset.rootNode.allPaneIDs[0]
        let paneB = twoPanePreset.rootNode.allPaneIDs[1]

        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "A", windowIDs: [wA1, wA2], activeTabIndex: 0, mruWindowIDs: [wA1]),
            paneB: BentoPaneRuntimeState(id: paneB, title: "B", windowIDs: [wB1, wB2], activeTabIndex: 0, mruWindowIDs: [wB1])
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let paneBFrameBefore = try #require(container.presetPaneTabOverlayController.activeModels[paneB]?.cgTabBarFrame)
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: container.monitorManager.connectedMonitors())
        let paneBContent = try #require(container.presetPaneTabOverlayController.contentFrame(forWindowID: wB1))
        let swapRect = try #require(
            TabStackDropZoneResolver.effectiveSwapZoneRect(
                for: paneBContent,
                splitDropZoneFraction: container.preferencesStore.bentoSplitDropZoneFraction
            )
        )
        let swapAppKitPoint = CGPoint(x: swapRect.midX, y: primaryHeight - swapRect.midY)

        // 1. Dragging paneA's blank area over paneB must NOT alter canvasBounds or move paneB's frame.
        container.handlePresetContainerDragChanged(
            paneID: paneA,
            translation: CGSize(width: 240, height: 120),
            globalAppKitPoint: swapAppKitPoint,
            optionPressed: false
        )
        #expect(container.canvasBoundsOverrideByStageDisplay[sdKey] == nil)
        #expect(container.presetPaneTabOverlayController.activeModels[paneB]?.cgTabBarFrame == paneBFrameBefore)
        #expect(container.tabStackDropOverlayController.activeModel?.resolution.highlight == .swap)

        // 2. Dropping paneA onto paneB's dashed swap zone swaps ALL tabs between paneA and paneB.
        await container.handlePresetContainerDragEnded(
            paneID: paneA,
            translation: CGSize(width: 240, height: 120),
            globalAppKitPoint: swapAppKitPoint,
            optionPressed: false
        )
        #expect(container.canvasBoundsOverrideByStageDisplay[sdKey] == nil)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [wB1, wB2])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneB]?.windowIDs == [wA1, wA2])

        // 3. Single-pane Stage blank-area drag still moves its own canvasBounds freely.
        let singlePreset = try #require(container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.allPaneIDs.count == 1 }))
        try container.tabbedPresetStore.assignPreset(singlePreset.id, to: stageID, persist: false)
        let soloPane = singlePreset.rootNode.allPaneIDs[0]
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            soloPane: BentoPaneRuntimeState(id: soloPane, title: "Solo", windowIDs: [wA1], activeTabIndex: 0, mruWindowIDs: [wA1])
        ]
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
        await container.handlePresetContainerDragEnded(
            paneID: soloPane,
            translation: CGSize(width: 120, height: 80),
            globalAppKitPoint: CGPoint(x: 300, y: 500),
            optionPressed: false
        )
        #expect(container.canvasBoundsOverrideByStageDisplay[sdKey] != nil)
    }

    @Test("T37: Drop-to-Swap rendered rect aligns pixel-for-pixel with TabStackDropZoneResolver hit-testing")
    @MainActor
    func dropToSwapRenderedRectMatchesPointerHitTestOneToOne() throws {
        let sourcePaneID = UUID()
        let targetPaneID = UUID()
        let frame = CGRect(x: 480, y: 25, width: 480, height: 850)
        let tabBar = CGRect(x: 480, y: 25, width: 480, height: 28)
        let content = CGRect(x: 480, y: 53, width: 480, height: 822)
        let targetPane = BentoSolvedPane(
            id: targetPaneID,
            frame: frame,
            tabBarFrame: tabBar,
            contentFrame: content,
            runtime: BentoPaneRuntimeState(id: targetPaneID, title: "Target", windowIDs: [WindowID(50)], activeTabIndex: 0),
            activeWindowID: WindowID(50),
            inactiveWindowIDs: []
        )
        let splitFrac = 0.20

        let initialRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: content.midX, y: content.minY + content.height * 0.35),
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: sourcePaneID,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: splitFrac,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        let overlay = TabStackDropOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.showDropPreview(for: initialRes, pane: targetPane, primaryDisplayHeight: 900, language: .english)
        let model = try #require(overlay.activeModel)
        let localSwap = try #require(model.swapZoneLocalRect)

        // Convert rendered local rect directly back to screen CG coordinates (zero padding offset).
        let drawnSwapCG = CGRect(
            x: model.paneCGFrame.minX + localSwap.minX,
            y: model.paneCGFrame.minY + localSwap.minY,
            width: localSwap.width,
            height: localSwap.height
        )
        let resolverSwapCG = try #require(initialRes.swapZoneCGFrame)
        #expect(abs(drawnSwapCG.minX - resolverSwapCG.minX) < 0.01)
        #expect(abs(drawnSwapCG.minY - resolverSwapCG.minY) < 0.01)
        #expect(abs(drawnSwapCG.width - resolverSwapCG.width) < 0.01)
        #expect(abs(drawnSwapCG.height - resolverSwapCG.height) < 0.01)

        // Every interior corner & center of the drawn box MUST highlight `.swap`.
        let insideSamples = [
            CGPoint(x: drawnSwapCG.midX, y: drawnSwapCG.midY),
            CGPoint(x: drawnSwapCG.minX + 1.0, y: drawnSwapCG.minY + 1.0),
            CGPoint(x: drawnSwapCG.maxX - 1.0, y: drawnSwapCG.minY + 1.0),
            CGPoint(x: drawnSwapCG.minX + 1.0, y: drawnSwapCG.maxY - 1.0),
            CGPoint(x: drawnSwapCG.maxX - 1.0, y: drawnSwapCG.maxY - 1.0)
        ]
        for pt in insideSamples {
            let res = TabStackDropZoneResolver.resolve(
                point: pt,
                in: targetPane,
                isLockedStructure: false,
                sourcePaneID: sourcePaneID,
                sourcePaneWindowCount: 2,
                keepEmptyPaneOnLastClose: false,
                splitDropZoneFraction: splitFrac,
                swapDropZoneEnabled: true,
                optionPressed: false
            )
            #expect(res.highlight == .swap)
        }

        // Points just outside all 4 edges of the drawn box MUST NOT highlight `.swap`.
        let abovePt = CGPoint(x: drawnSwapCG.midX, y: drawnSwapCG.minY - 2.0)
        let belowPt = CGPoint(x: drawnSwapCG.midX, y: drawnSwapCG.maxY + 2.0)
        let leftPt = CGPoint(x: drawnSwapCG.minX - 2.0, y: drawnSwapCG.midY)
        let rightPt = CGPoint(x: drawnSwapCG.maxX + 2.0, y: drawnSwapCG.midY)
        #expect(TabStackDropZoneResolver.resolve(point: abovePt, in: targetPane, isLockedStructure: false, sourcePaneID: sourcePaneID, sourcePaneWindowCount: 2, keepEmptyPaneOnLastClose: false, splitDropZoneFraction: splitFrac, swapDropZoneEnabled: true, optionPressed: false).highlight == .joinAsTab)
        #expect(TabStackDropZoneResolver.resolve(point: belowPt, in: targetPane, isLockedStructure: false, sourcePaneID: sourcePaneID, sourcePaneWindowCount: 2, keepEmptyPaneOnLastClose: false, splitDropZoneFraction: splitFrac, swapDropZoneEnabled: true, optionPressed: false).highlight == .split)
        #expect(TabStackDropZoneResolver.resolve(point: leftPt, in: targetPane, isLockedStructure: false, sourcePaneID: sourcePaneID, sourcePaneWindowCount: 2, keepEmptyPaneOnLastClose: false, splitDropZoneFraction: splitFrac, swapDropZoneEnabled: true, optionPressed: false).highlight == .split)
        #expect(TabStackDropZoneResolver.resolve(point: rightPt, in: targetPane, isLockedStructure: false, sourcePaneID: sourcePaneID, sourcePaneWindowCount: 2, keepEmptyPaneOnLastClose: false, splitDropZoneFraction: splitFrac, swapDropZoneEnabled: true, optionPressed: false).highlight == .split)
    }

    @Test("T38: Chrome PWA batch relaunch discovered after 474s fullscreen stay returns unfocused & focused windows to inactive Stage 3 and original tab slots")
    @MainActor
    func delayedDiscoveryChromePWABatchRelaunchReturnsToStage3() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT38-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wCheeseOld = M2StageTestFixtures.makeTrackedWindow(
            id: 462,
            pid: 9497,
            bundleIdentifier: "com.google.Chrome.app.albkokhkhiedcohobcdjmocgaomiogog",
            appName: "芝士财富",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wCLSOld = M2StageTestFixtures.makeTrackedWindow(
            id: 491,
            pid: 9817,
            bundleIdentifier: "com.google.Chrome.app.ffiebogflbocfiddjlhocfegdmiedlif",
            appName: "财联社",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wCherryOld = M2StageTestFixtures.makeTrackedWindow(
            id: 88644,
            pid: 69525,
            bundleIdentifier: "com.google.Chrome.app.aeemokpfileefhiilmmdbgjlpkkmekmn",
            appName: "樱桃年卡会员专属系列课",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wCheeseOld, wCLSOld, wCherryOld],
            focusedWindowID: wWork.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        try await harness.manager.bootstrap()

        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wCheeseOld.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wCLSOld.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wCherryOld.windowID, toStageID: stage3.id)

        // Chrome update terminates all 3 PWAs in inactive Stage 3 simultaneously at T=0 (16:05:00).
        let closedAt = harness.clock.now
        harness.windowTracker.emit(.windowClosed(wCheeseOld))
        harness.windowTracker.emit(.windowClosed(wCLSOld))
        harness.windowTracker.emit(.windowClosed(wCherryOld))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.isEmpty == true)

        // Chrome relaunches all 3 PWAs at T+7s (16:05:07) with NEW PIDs & NEW WindowIDs,
        // while the user stays inside Chrome's native fullscreen Space for 474s (until 16:12:54).
        let relaunchedAt = closedAt.addingTimeInterval(7.0)
        harness.clock.advance(by: 474.0)

        let wCheeseNew = TrackedWindow(
            windowID: WindowID(107514),
            pid: 7074,
            bundleIdentifier: wCheeseOld.bundleIdentifier,
            appName: wCheeseOld.appName,
            title: "",
            frame: CGRect(x: 451, y: 251, width: 800, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wCheeseOld.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: relaunchedAt
        )
        let wCLSNew = TrackedWindow(
            windowID: WindowID(107520),
            pid: 7082,
            bundleIdentifier: wCLSOld.bundleIdentifier,
            appName: wCLSOld.appName,
            title: "",
            frame: CGRect(x: 4, y: 64, width: 800, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wCLSOld.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: relaunchedAt
        )
        // Cherry (pid=7105, wid=107540) holds focus on Desktop Space 3 when user exits fullscreen Chrome!
        let wCherryNewFocused = TrackedWindow(
            windowID: WindowID(107540),
            pid: 7105,
            bundleIdentifier: wCherryOld.bundleIdentifier,
            appName: wCherryOld.appName,
            title: "",
            frame: CGRect(x: 4, y: 64, width: 800, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wCherryOld.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: relaunchedAt
        )

        harness.windowTracker.setWindows([wWork, wCheeseNew, wCLSNew, wCherryNewFocused], focusedWindowID: wCherryNewFocused.windowID)
        harness.windowTracker.emit(.snapshotUpdated([wWork, wCheeseNew, wCLSNew, wCherryNewFocused]))
        await harness.manager.waitForPendingTrackerEvents()

        let stage2Windows = Set(harness.manager.stage(for: stage2ID)?.windows ?? [])
        let stage3Windows = Set(harness.manager.stage(for: stage3.id)?.windows ?? [])
        #expect(stage2Windows == Set([wWork.windowID]))
        #expect(stage3Windows == Set([wCheeseNew.windowID, wCLSNew.windowID, wCherryNewFocused.windowID]))

        // Verify all 3 leaked inactive-stage windows (including focused Cherry) were stashed out of Stage 2.
        let stashedIDs = Set(((try? harness.stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
        #expect(stashedIDs.contains(wCheeseNew.windowID))
        #expect(stashedIDs.contains(wCLSNew.windowID))
        #expect(stashedIDs.contains(wCherryNewFocused.windowID))
    }

    @Test("T39: Intentional late manual reopen (>300s launch gap) and single-app Dock click stay in active Stage 2")
    @MainActor
    func lateManualReopenAndSingleDockClickStayInActiveStage() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT39-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wLateOld = M2StageTestFixtures.makeTrackedWindow(
            id: 501,
            pid: 5001,
            bundleIdentifier: "com.google.Chrome.app.latereopen",
            appName: "LateApp",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wDockOld = M2StageTestFixtures.makeTrackedWindow(
            id: 502,
            pid: 5002,
            bundleIdentifier: "com.google.Chrome.app.dockclick",
            appName: "DockApp",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wLateOld, wDockOld],
            focusedWindowID: wWork.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        try await harness.manager.bootstrap()

        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wLateOld.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wDockOld.windowID, toStageID: stage3.id)

        // 1) User closes LateApp in Stage 3 at T=0, then manually launches a NEW PID 900s later.
        harness.windowTracker.emit(.windowClosed(wLateOld))
        await harness.manager.waitForPendingTrackerEvents()

        harness.clock.advance(by: 900.0)
        let wLateNew = TrackedWindow(
            windowID: WindowID(1501),
            pid: 15001,
            bundleIdentifier: wLateOld.bundleIdentifier,
            appName: wLateOld.appName,
            title: "",
            frame: wLateOld.frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: false,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wLateOld.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: harness.clock.now
        )
        harness.windowTracker.emit(.windowAdded(wLateNew))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wLateNew.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wLateNew.windowID) == false)

        // 2) User closes single app DockApp (>5s separated from LateApp), then clicks Dock 10s later.
        harness.clock.advance(by: 20.0)
        harness.windowTracker.emit(.windowClosed(wDockOld))
        await harness.manager.waitForPendingTrackerEvents()

        harness.clock.advance(by: 10.0)
        harness.manager.hasRecentUserSystemChromeClickProvider = { true }
        let wDockNew = TrackedWindow(
            windowID: WindowID(1502),
            pid: 15002,
            bundleIdentifier: wDockOld.bundleIdentifier,
            appName: wDockOld.appName,
            title: "",
            frame: wDockOld.frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wDockOld.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: harness.clock.now.addingTimeInterval(-0.5)
        )
        harness.windowTracker.emit(.windowAdded(wDockNew))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wDockNew.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wDockNew.windowID) == false)
    }

    @Test("T40: Simultaneous batch close resists transient system-chrome click; delayed auto-relaunch works even when followActivatedWindowStage is enabled")
    @MainActor
    func batchCloseFocusedRelaunchAndFollowMode() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT40-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let wWork = M2StageTestFixtures.makeTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wA = M2StageTestFixtures.makeTrackedWindow(
            id: 601,
            pid: 6001,
            bundleIdentifier: "com.google.Chrome.app.batcha",
            appName: "BatchA",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wB = M2StageTestFixtures.makeTrackedWindow(
            id: 602,
            pid: 6002,
            bundleIdentifier: "com.google.Chrome.app.batchb",
            appName: "BatchB",
            title: "",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wA, wB],
            focusedWindowID: wWork.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        try await harness.manager.bootstrap()

        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        try await harness.manager.moveWindow(wA.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wB.windowID, toStageID: stage3.id)

        // Both PWAs close within 0.2s (Chrome update batch exit).
        let closedAt = harness.clock.now
        harness.windowTracker.emit(.windowClosed(wA))
        harness.clock.advance(by: 0.2)
        harness.windowTracker.emit(.windowClosed(wB))
        await harness.manager.waitForPendingTrackerEvents()

        // 1) BatchA relaunches focused at T+7s right while user clicked a menu bar item.
        harness.clock.advance(by: 7.0)
        harness.manager.hasRecentUserSystemChromeClickProvider = { true }
        let wANew = TrackedWindow(
            windowID: WindowID(1601),
            pid: 16001,
            bundleIdentifier: wA.bundleIdentifier,
            appName: wA.appName,
            title: "",
            frame: wA.frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wA.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: closedAt.addingTimeInterval(7.0)
        )
        harness.windowTracker.emit(.windowAdded(wANew))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wANew.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wANew.windowID) == false)

        // 2) BatchB launched at T+7s, discovered 500s later while followActivatedWindowStage=true (isolate=false).
        harness.manager.hasRecentUserSystemChromeClickProvider = { false }
        harness.manager.isolateInactiveAppFocusSteals = false
        harness.clock.advance(by: 493.0)
        let wBNew = TrackedWindow(
            windowID: WindowID(1602),
            pid: 16002,
            bundleIdentifier: wB.bundleIdentifier,
            appName: wB.appName,
            title: "",
            frame: wB.frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: wB.fingerprint,
            lastSeenAt: harness.clock.now,
            processLaunchDate: closedAt.addingTimeInterval(7.0)
        )
        harness.windowTracker.emit(.windowAdded(wBNew))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wBNew.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wBNew.windowID) == false)
    }

    @Test("T41: Persisted recentClosedStageOrigins and recentClosedTabSlots survive workspace layout round-trip and delayed AX discovery")
    @MainActor
    func persistedRecentClosedOriginsAcrossRelaunch() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidWork: pid_t = 9410
        let pidAnchor: pid_t = 9411
        let pidPWAOld: pid_t = 9412
        let pidPWANew: pid_t = 9413
        let wWork = WindowID(94101)
        let wAnchor = WindowID(94111)
        let wPWAOld = WindowID(94121)
        let wPWANew = WindowID(94131)
        let pwaBundle = "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk"

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidPWAOld, bundleIdentifier: pwaBundle, localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWork, pid: pidWork, title: "tmux", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidWork)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wAnchor, pid: pidAnchor, title: "同花顺", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidAnchor)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPWAOld, pid: pidPWAOld, title: "", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pidPWAOld)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage2ID = try #require(container.stageManager.activeStageID)
        let stage3 = try await container.stageManager.createStage(name: "投资", switchToNewStage: false)
        _ = try container.stageManager.setStageMode(id: stage3.id, mode: .tabbedLayout)
        try await container.stageManager.moveWindow(wAnchor, toStageID: stage3.id)
        try await container.stageManager.moveWindow(wPWAOld, toStageID: stage3.id)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let preset = try #require(container.tabbedPresetStore.allPresets().first)
        try container.tabbedPresetStore.assignPreset(preset.id, to: stage3.id)
        let paneID = try #require(preset.rootNode.allPaneIDs.first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage3.id, displayKey: mon.stableKey)
        var paneState = BentoPaneRuntimeState(id: paneID)
        paneState.windowIDs = [wAnchor, wPWAOld]
        paneState.activeTabIndex = 0
        paneState.mruWindowIDs = [wAnchor, wPWAOld]
        container.bentoPaneStatesByStageDisplay[sdKey] = [paneID: paneState]

        // Close PWA in Stage 3 while Stage 2 is active, then save workspace-layout.json.
        let closedAt = Date()
        harness.axClient.setWindows([], for: pidPWAOld)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false)
        ])
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stage3.id)?.windows.contains(wPWAOld) == false
                && !(container.recentClosedTabSlotsByBundleID[pwaBundle.lowercased()] ?? []).isEmpty
        }

        #expect(container.saveWorkspaceLayoutNow(reason: .manual) == true)
        let saved = try #require(container.loadWorkspaceLayoutRecord())
        let savedOrigins = try #require(saved.recentClosedStageOrigins)
        let savedSlots = try #require(saved.recentClosedTabSlots)
        let normalizedBundle = pwaBundle.lowercased()
        let hasSavedOrigin = savedOrigins.contains { origin in
            origin.bundleIdentifier == normalizedBundle && origin.stageID == stage3.id
        }
        let hasSavedSlot = savedSlots.contains { slot in
            slot.bundleIdentifier == normalizedBundle
                && slot.stageID == stage3.id
                && slot.paneID == paneID
                && slot.tabIndex == 1
        }
        #expect(hasSavedOrigin)
        #expect(hasSavedSlot)

        // Simulate clearing in-memory caches (as on OpenStage restart) and restoring from the persisted JSON
        // with timestamps backdated by 480s (8 minutes in fullscreen Chrome), while new PID launched +7s after close.
        let backdatedClosedAt = closedAt.addingTimeInterval(-480.0)
        let promptLaunchAt = backdatedClosedAt.addingTimeInterval(7.0)
        let backdatedOrigins = savedOrigins.map { origin in
            PersistedRecentClosedStageOrigin(
                bundleIdentifier: origin.bundleIdentifier,
                stageID: origin.stageID,
                closedAt: backdatedClosedAt,
                isBatchClose: origin.isBatchClose
            )
        }
        let backdatedSlots = savedSlots.map { slot in
            PersistedRecentClosedTabSlot(
                closedWindowID: slot.closedWindowID,
                closedPID: slot.closedPID,
                stageID: slot.stageID,
                displayKey: slot.displayKey,
                paneID: slot.paneID,
                tabIndex: slot.tabIndex,
                wasActiveTab: slot.wasActiveTab,
                bundleIdentifier: slot.bundleIdentifier,
                normalizedTitle: slot.normalizedTitle,
                closedAt: backdatedClosedAt
            )
        }
        container.stageManager.restorePersistedRecentClosedOrigins(backdatedOrigins, replaceExisting: true)
        container.restorePersistedRecentClosedTabSlots(backdatedSlots, replaceExisting: true)

        // New PWA window is finally discovered 480s after close (process launched at close + 7s).
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidPWANew, bundleIdentifier: pwaBundle, localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: true, launchDate: promptLaunchAt)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPWANew, pid: pidPWANew, title: "", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 4, y: 64, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidPWANew)
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stage3.id)?.windows.contains(wPWANew) == true
        }

        #expect(container.stageManager.stage(for: stage3.id)?.windows.contains(wPWANew) == true)
        #expect(container.stageManager.stage(for: stage2ID)?.windows.contains(wPWANew) == false)

        // Reclaim exact tab slot in Stage 3 even though 480s (> 300s) elapsed before discovery!
        _ = container.claimRecentClosedTabSlotsIfNeeded(for: container.windowTracker.windows)
        let restoredPane = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID])
        #expect(restoredPane.windowIDs == [wAnchor, wPWANew])
    }

    @Test("T42: BentoSolvedPane.adaptedForConstrainedWindow handles all 4 placements, reserve/overlay, autoHide, and rejects tiny/parked frames")
    func adaptedForConstrainedWindowPureGeometry() {
        let paneID = UUID()
        let wActive = WindowID(94201)
        let runtime = BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wActive], activeTabIndex: 0, mruWindowIDs: [wActive])

        // 1. Top placement, reserveTabBarSpace == true (matches live 知识星球 829x1028 inside 1664x1028)
        let topPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 448, y: 206, width: 1664, height: 1058),
            tabBarFrame: CGRect(x: 448, y: 206, width: 1664, height: 30),
            contentFrame: CGRect(x: 448, y: 236, width: 1664, height: 1028),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedTop = topPane.adaptedForConstrainedWindow(
            CGRect(x: 448, y: 236, width: 829, height: 1028),
            placement: .top,
            reserveTabBarSpace: true
        )
        #expect(adaptedTop.tabBarFrame == CGRect(x: 448, y: 206, width: 829, height: 30))
        #expect(adaptedTop.contentFrame == CGRect(x: 448, y: 236, width: 829, height: 1028))
        #expect(adaptedTop.frame == CGRect(x: 448, y: 206, width: 829, height: 1058))

        // 2. Top placement, reserveTabBarSpace == false (overlay) with centered constrained window
        let topOverlayPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            tabBarFrame: CGRect(x: 0, y: 0, width: 1600, height: 32),
            contentFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedTopOverlay = topOverlayPane.adaptedForConstrainedWindow(
            CGRect(x: 200, y: 120, width: 500, height: 600),
            placement: .top,
            reserveTabBarSpace: false
        )
        #expect(adaptedTopOverlay.tabBarFrame == CGRect(x: 200, y: 120, width: 500, height: 32))

        // 3. Bottom placement, reserve == true and reserve == false
        let bottomPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 0, width: 1280, height: 1380),
            tabBarFrame: CGRect(x: 0, y: 1346, width: 1280, height: 34),
            contentFrame: CGRect(x: 0, y: 0, width: 1280, height: 1340),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedBottomReserve = bottomPane.adaptedForConstrainedWindow(
            CGRect(x: 0, y: 0, width: 500, height: 699),
            placement: .bottom,
            reserveTabBarSpace: true
        )
        #expect(adaptedBottomReserve.tabBarFrame == CGRect(x: 0, y: 705, width: 500, height: 34))
        let adaptedBottomOverlay = bottomPane.adaptedForConstrainedWindow(
            CGRect(x: 0, y: 0, width: 500, height: 699),
            placement: .bottom,
            reserveTabBarSpace: false
        )
        #expect(adaptedBottomOverlay.tabBarFrame == CGRect(x: 0, y: 665, width: 500, height: 34))

        // 4. Left placement, reserve == true and reserve == false
        let leftPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 0, width: 1280, height: 1000),
            tabBarFrame: CGRect(x: 0, y: 0, width: 44, height: 1000),
            contentFrame: CGRect(x: 50, y: 0, width: 1230, height: 1000),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedLeftReserve = leftPane.adaptedForConstrainedWindow(
            CGRect(x: 50, y: 100, width: 600, height: 540),
            placement: .left,
            reserveTabBarSpace: true
        )
        #expect(adaptedLeftReserve.tabBarFrame == CGRect(x: 0, y: 100, width: 44, height: 540))
        let adaptedLeftOverlay = leftPane.adaptedForConstrainedWindow(
            CGRect(x: 50, y: 100, width: 600, height: 540),
            placement: .left,
            reserveTabBarSpace: false
        )
        #expect(adaptedLeftOverlay.tabBarFrame == CGRect(x: 50, y: 100, width: 44, height: 540))

        // 5. Right placement, reserve == true and reserve == false
        let rightPane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 0, width: 1280, height: 1000),
            tabBarFrame: CGRect(x: 1236, y: 0, width: 44, height: 1000),
            contentFrame: CGRect(x: 0, y: 0, width: 1230, height: 1000),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedRightReserve = rightPane.adaptedForConstrainedWindow(
            CGRect(x: 0, y: 40, width: 700, height: 520),
            placement: .right,
            reserveTabBarSpace: true
        )
        #expect(adaptedRightReserve.tabBarFrame == CGRect(x: 706, y: 40, width: 44, height: 520))
        let adaptedRightOverlay = rightPane.adaptedForConstrainedWindow(
            CGRect(x: 0, y: 40, width: 700, height: 520),
            placement: .right,
            reserveTabBarSpace: false
        )
        #expect(adaptedRightOverlay.tabBarFrame == CGRect(x: 656, y: 40, width: 44, height: 520))

        // 6. Auto-hide tab bar (tabBarFrame == .zero) preserves .zero and shrinks frame/contentFrame
        let autoHidePane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            tabBarFrame: .zero,
            contentFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            runtime: runtime,
            activeWindowID: wActive,
            inactiveWindowIDs: []
        )
        let adaptedAutoHide = autoHidePane.adaptedForConstrainedWindow(
            CGRect(x: 0, y: 0, width: 829, height: 600),
            placement: .top,
            reserveTabBarSpace: false
        )
        #expect(adaptedAutoHide.tabBarFrame == .zero)
        #expect(adaptedAutoHide.frame == CGRect(x: 0, y: 0, width: 829, height: 600))
        #expect(adaptedAutoHide.contentFrame == CGRect(x: 0, y: 0, width: 829, height: 600))

        // 7. Rejects within-tolerance deltas, oversized frames, tiny frames, and non-intersecting parked frames
        #expect(topPane.adaptedForConstrainedWindow(CGRect(x: 448, y: 236, width: 1661, height: 1025), placement: .top, reserveTabBarSpace: true) == topPane)
        #expect(topPane.adaptedForConstrainedWindow(CGRect(x: 448, y: 236, width: 1900, height: 1200), placement: .top, reserveTabBarSpace: true) == topPane)
        #expect(topPane.adaptedForConstrainedWindow(CGRect(x: 448, y: 236, width: 40, height: 30), placement: .top, reserveTabBarSpace: true) == topPane)
        #expect(topPane.adaptedForConstrainedWindow(CGRect(x: 2558, y: 1412, width: 829, height: 1028), placement: .top, reserveTabBarSpace: true) == topPane)
    }

    @Test("T43: Tab bar preserves full preset pane length for size-limited active app while still requesting unclamped width for resizable sibling")
    @MainActor
    func tabBarPreservesFullPresetLengthForConstrainedActiveWindowAndRestoresFullWidth() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.bentoReserveTabBarSpace = true
        container.preferencesStore.bentoTabBarPlacement = .top
        container.preferencesStore.bentoAutoHideTabBar = false

        let pidWeChat: pid_t = 9431
        let pidNote: pid_t = 9432
        let wMini = WindowID(94311) // Size-limited mini-program (e.g. 知识星球)
        let wFull = WindowID(94321) // Resizable sibling app

        let capSize = CGSize(width: 620, height: 480)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNote, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMini, pid: pidWeChat, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: capSize.width, height: capSize.height), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFull, pid: pidNote, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1000, height: 700), isMain: false, isFocused: false)
        ], for: pidNote)
        harness.axClient.setMaxSize(capSize, for: wMini)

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
                windowIDs: [wMini, wFull],
                activeTabIndex: 0,
                mruWindowIDs: [wMini, wFull]
            )
        ]

        // Retile with size-limited wMini active -> tab bar MUST keep full solved preset pane width (never shrink to 620pt)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let fullWidth = mon.safeAreaFrame.width
        let fullHeight = mon.safeAreaFrame.height
        let topMiniModel = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(topMiniModel.cgTabBarFrame.width > capSize.width + 100.0)
        #expect(abs(topMiniModel.cgTabBarFrame.width - fullWidth) <= 32.0)

        // Bottom placement -> tab bar retains full preset pane width
        container.preferencesStore.bentoTabBarPlacement = .bottom
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let bottomMiniModel = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(bottomMiniModel.cgTabBarFrame.width > capSize.width + 100.0)
        #expect(abs(bottomMiniModel.cgTabBarFrame.width - fullWidth) <= 32.0)

        // Left placement -> vertical tab rail retains full preset pane height
        container.preferencesStore.bentoTabBarPlacement = .left
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let leftMiniModel = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(leftMiniModel.cgTabBarFrame.height > capSize.height + 100.0)
        #expect(abs(leftMiniModel.cgTabBarFrame.height - fullHeight) <= 32.0)

        // Right placement -> vertical tab rail retains full preset pane height
        container.preferencesStore.bentoTabBarPlacement = .right
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let rightMiniModel = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(rightMiniModel.cgTabBarFrame.height > capSize.height + 100.0)
        #expect(abs(rightMiniModel.cgTabBarFrame.height - fullHeight) <= 32.0)

        // Switch back to .top and switch active tab to resizable wFull -> still full width
        container.preferencesStore.bentoTabBarPlacement = .top
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        var switchToFull = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        switchToFull[paneID]?.activeTabIndex = 1
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: switchToFull, activeWindowID: wFull)
        let fullModel = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(fullModel.cgTabBarFrame.width > capSize.width + 100.0)

        // Switch back to wMini -> enforceActiveTabContentFrameIfNeeded MUST still request unclamped full width (never shrink-lock)
        // AND tab bar stays at full preset width.
        let historyCountBefore = harness.axClient.setFrameHistory.count
        var switchBackToMini = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        switchBackToMini[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: switchBackToMini, activeWindowID: wMini)
        let requestedForMini = harness.axClient.setFrameHistory.dropFirst(historyCountBefore).last { $0.windowID == wMini }
        #expect((requestedForMini?.frame.width ?? 0) > capSize.width + 100.0)
        let miniModelAgain = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(miniModelAgain.cgTabBarFrame.width > capSize.width + 100.0)
        #expect(abs(miniModelAgain.cgTabBarFrame.width - fullWidth) <= 32.0)
    }

    @Test("T44: Same-PID WeChat tab switch minimizes outgoing mini-program BEFORE raising and focusing main window")
    @MainActor
    func samePIDTabSwitchMinimizesSiblingBeforeRaisingAndFocusingActive() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.enableTabStackCornerParkOverride = false
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 9441
        let wMain = WindowID(94411)
        let wMini = WindowID(94412)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1200, height: 760), isMinimized: true, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: wMini, pid: pidWeChat, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 829, height: 760), isMinimized: false, isMain: true, isFocused: true)
        ], for: pidWeChat)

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
                windowIDs: [wMain, wMini],
                activeTabIndex: 1,
                mruWindowIDs: [wMini, wMain]
            )
        ]
        container.tabStackMinimizedWindowIDs.insert(wMain)
        container.tabStackHiddenWindowIDs.insert(wMain)
        // Align wMain to the exact solved pane content frame so enforceActiveTabContentFrameIfNeeded
        // takes zero async AX hops, proving commitTabStackSelection explicitly awaits minimizeWindow.
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
        if let exactContent = container.unclampedTabContentFrameByWindowID[wMain] {
            _ = try harness.axClient.setWindowFrame(exactContent, pid: pidWeChat, windowID: wMain)
            container.windowTracker.recordAppliedFrame(exactContent, for: wMain, emitSnapshotEvent: false)
        }

        harness.axClient.resetOperationLog()
        var nextStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        nextStates[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: nextStates, activeWindowID: wMain)

        let log = harness.axClient.operationLog
        let minIdx = try #require(log.firstIndex(of: "minimize:\(wMini.rawValue)"))
        let raiseIdx = try #require(log.lastIndex(of: "raise:\(wMain.rawValue)"))
        let focusIdx = try #require(log.lastIndex(of: "focus:\(wMain.rawValue)"))
        #expect(minIdx < raiseIdx)
        #expect(minIdx < focusIdx)
    }

    @Test("T45: Dock-unminimize cooldown covers ~1.14s genie animation without bouncing active tab back")
    @MainActor
    func dockUnminimizeCooldownSuppressesMidGenieBounce() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.enableTabStackCornerParkOverride = false
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 9451
        let wMain = WindowID(94511)
        let wMini = WindowID(94512)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1200, height: 760), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMini, pid: pidWeChat, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 829, height: 760), isMain: false, isFocused: false)
        ], for: pidWeChat)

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
                windowIDs: [wMain, wMini],
                activeTabIndex: 0,
                mruWindowIDs: [wMain, wMini]
            )
        ]

        container.syncTabStackInactiveVisibility(activeWindows: [wMain], inactiveWindows: [wMini])
        await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wMini))?.isMinimized == true
        }

        // At 1.15s elapsed (macOS genie animation for WeChat takes ~1.14s), isMinimized == false must NOT bounce tab back
        container.lastTabStackMinimizeUptimeByWindowID[wMini] = ProcessInfo.processInfo.systemUptime - 1.15
        try harness.axClient.setMinimized(false, pid: pidWeChat, windowID: wMini)
        await container.windowTracker.refreshAll()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(container.tabStackMinimizedWindowIDs.contains(wMini))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wMain)

        // Past cooldown (2.0s elapsed), intentional user Dock unminimize still activates wMini
        container.lastTabStackMinimizeUptimeByWindowID[wMini] = ProcessInfo.processInfo.systemUptime - 2.0
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wMini
        }
        #expect(!container.tabStackMinimizedWindowIDs.contains(wMini))
    }

    @Test("T46: Switching from same-PID minimized tab to a distinct-PID app preserves minimized tracking and never evicts WeChat from tab bar")
    @MainActor
    func samePIDMinimizedTabNotEvictedAfterSwitchingToDistinctPIDApp() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidMowen: pid_t = 9461
        let pidWeChat: pid_t = 9462
        let wMowen = WindowID(94611)
        let wWeChat = WindowID(94621)
        let wMini = WindowID(94622)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMowen, pid: pidMowen, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1200, height: 760), isMain: true, isFocused: false)
        ], for: pidMowen)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1200, height: 760), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMini, pid: pidWeChat, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 829, height: 760), isMain: false, isFocused: false)
        ], for: pidWeChat)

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
                windowIDs: [wMowen, wWeChat, wMini],
                activeTabIndex: 1,
                mruWindowIDs: [wWeChat, wMowen, wMini]
            )
        ]

        // 1. Switch 微信 -> 知识星球 (same PID): corner-parks wWeChat (zero minimize) and app-hides wMowen
        let displayBoundsT46 = container.monitorManager.connectedMonitors().map(\.frame)
        var s1 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s1[paneID]?.activeTabIndex = 2
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s1, activeWindowID: wMini)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))?.isMinimized == false)
        #expect(container.tabStackParkedWindowIDs.contains(wWeChat))
        #expect(driver.hiddenPIDs.contains(pidMowen))

        // 2. Switch 知识星球 -> 墨问 (distinct PID): app-hides pidWeChat while wWeChat stays retained parked
        var s2 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s2[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s2, activeWindowID: wMowen)
        #expect(driver.hiddenPIDs.contains(pidWeChat))
        #expect(container.retainedParkedTabWindowIDs.contains(wWeChat))

        // 3. Tracker refresh & retile while 墨问 is active MUST keep wWeChat in the tab bar
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMowen, wWeChat, wMini])

        // 4. Switch 墨问 -> 知识星球: wWeChat stays in tab bar and remains parked under tabStackParkedWindowIDs
        var s3 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s3[paneID]?.activeTabIndex = 2
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s3, activeWindowID: wMini)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMowen, wWeChat, wMini])
        #expect(container.tabStackParkedWindowIDs.contains(wWeChat))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))?.isMinimized == false)

        // 5. Switch 知识星球 -> 墨问 -> 微信 directly: wWeChat unparks cleanly and stays in tab bar
        var s4 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s4[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s4, activeWindowID: wMowen)
        var s5 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s5[paneID]?.activeTabIndex = 1
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s5, activeWindowID: wWeChat)
        let weChatRestored = try #require(try harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))
        let miniParked = try #require(try harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wMini))
        #expect(!LiveWindowFrameParker.isFrameCornerParked(weChatRestored.frame, in: displayBoundsT46))
        #expect(LiveWindowFrameParker.isFrameCornerParked(miniParked.frame, in: displayBoundsT46))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMowen, wWeChat, wMini])

        // 6. Switch to 墨问 while wMini is parked, then switch stage to .native -> active-stage retained wMini MUST unpark
        var s6 = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        s6[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: s6, activeWindowID: wMowen)
        #expect(container.retainedParkedTabWindowIDs.contains(wMini))
        _ = try container.stageManager.setStageMode(id: stageID, mode: .native)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await waitUntil {
            guard let frame = (try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wMini))?.frame else { return false }
            return !LiveWindowFrameParker.isFrameCornerParked(frame, in: displayBoundsT46)
        }
        let miniRestored = try #require(try harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wMini))
        #expect(!LiveWindowFrameParker.isFrameCornerParked(miniRestored.frame, in: displayBoundsT46))
        #expect(!container.retainedParkedTabWindowIDs.contains(wMini))
    }

    private func makeTestTrackedWindow(
        id: UInt32,
        pid: pid_t,
        bundleIdentifier: String,
        appName: String,
        title: String = "",
        monitor: MonitorSnapshot,
        isFocused: Bool = false,
        lastSeenAt: Date,
        processLaunchDate: Date? = nil
    ) -> TrackedWindow {
        let base = M2StageTestFixtures.makeTrackedWindow(
            id: id,
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            title: title,
            frame: CGRect(x: 4, y: 64, width: 900, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: isFocused
        )
        return TrackedWindow(
            windowID: base.windowID,
            pid: base.pid,
            bundleIdentifier: base.bundleIdentifier,
            appName: base.appName,
            title: base.title,
            frame: base.frame,
            displayStableKey: base.displayStableKey,
            displayID: base.displayID,
            isMinimized: false,
            isFocused: isFocused,
            isMain: isFocused,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: base.fingerprint,
            lastSeenAt: lastSeenAt,
            processLaunchDate: processLaunchDate
        )
    }

    @Test("T47: Multi-day expired recentClosedOrigins + screen-locked Chrome update spawning 7 PWAs + post-unlock stage switch before AX discovery returns all 7 to Stage 3")
    @MainActor
    func multiDayExpiredOriginsLockedChromeUpdateReturnsAllSevenPWAsToStage3() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT47-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let wWeChat = makeTestTrackedWindow(
            id: 711,
            pid: 1388,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            title: "微信",
            monitor: monitor,
            isFocused: false,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-3600)
        )
        let wKitty = makeTestTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-3600)
        )
        let pwaSpecs: [(oldWID: UInt32, oldPID: pid_t, newWID: UInt32, newPID: pid_t, bundle: String, name: String)] = [
            (201, 2001, 4332, 91056, "com.google.Chrome.app.albkokhkhiedcohobcdjmocgaomiogog", "芝士财富"),
            (202, 2002, 4334, 91117, "com.google.Chrome.app.mfghjafobghogekdnkikloickpkbiboe", "AndaClaw"),
            (203, 2003, 4336, 91127, "com.google.Chrome.app.ffiebogflbocfiddjlhocfegdmiedlif", "财联社"),
            (204, 2004, 4338, 91132, "com.google.Chrome.app.bjcpbcmapbpkfippkpkodmhocpobhpdn", "A股看板"),
            (205, 2005, 4340, 91136, "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk", "Polymarket"),
            (206, 2006, 4342, 91141, "com.google.Chrome.app.kmmfmggmbgicggekimghejadkoeidmaj", "Alpha派"),
            (207, 2007, 4344, 91146, "com.google.Chrome.app.aeemokpfileefhiilmmdbgjlpkkmekmn", "樱桃年卡")
        ]
        let oldPWAs = pwaSpecs.map { spec in
            makeTestTrackedWindow(
                id: spec.oldWID,
                pid: spec.oldPID,
                bundleIdentifier: spec.bundle,
                appName: spec.name,
                monitor: monitor,
                lastSeenAt: baseDate,
                processLaunchDate: baseDate.addingTimeInterval(-1800)
            )
        }

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWeChat, wKitty] + oldPWAs,
            focusedWindowID: wKitty.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        let testClock = harness.clock
        let sleepGate = PreSleepTransitionGate(wakeSettleDuration: 0, now: { testClock.now })
        harness.manager.sleepWakeGate = sleepGate

        try await harness.manager.bootstrap()
        let stage1ID = harness.manager.stages[0].id
        try harness.manager.renameStage(id: stage1ID, name: "个人")
        let stage2 = try await harness.manager.createStage(name: "工作", switchToNewStage: true)
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)

        try await harness.manager.moveWindow(wWeChat.windowID, toStageID: stage1ID)
        try await harness.manager.moveWindow(wKitty.windowID, toStageID: stage2.id)
        for oldPWA in oldPWAs {
            try await harness.manager.moveWindow(oldPWA.windowID, toStageID: stage3.id)
        }

        // All 7 PWAs close in Stage 3 at T=0; Stage 2 remains active.
        for oldPWA in oldPWAs {
            harness.windowTracker.emit(.windowClosed(oldPWA))
        }
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.isEmpty == true)

        // Advance 4.5 days (> 86,400s): short-term recentClosedOrigins expires, while historical origins remain.
        harness.clock.advance(by: 388_800.0)
        #expect(harness.manager.snapshotRecentClosedOrigins().isEmpty)
        let historicalOrigins = harness.manager.snapshotHistoricalStageOrigins()
        for spec in pwaSpecs {
            #expect(historicalOrigins.contains { $0.bundleIdentifier == spec.bundle.lowercased() && $0.stageID == stage3.id })
        }
        harness.manager.restorePersistedHistoricalStageOrigins(historicalOrigins, replaceExisting: true)
        #expect(harness.manager.snapshotHistoricalStageOrigins().count >= pwaSpecs.count)

        // Screen locks on Stage 2; 10s later Chrome auto-updates while locked and spawns all 7 PWAs.
        sleepGate.handleEvent(.screenLocked)
        harness.clock.advance(by: 10.0)

        let cheeseLaunchAt = harness.clock.now
        let wCheeseNew = makeTestTrackedWindow(
            id: pwaSpecs[0].newWID,
            pid: pwaSpecs[0].newPID,
            bundleIdentifier: pwaSpecs[0].bundle,
            appName: pwaSpecs[0].name,
            monitor: monitor,
            lastSeenAt: cheeseLaunchAt,
            processLaunchDate: cheeseLaunchAt
        )
        harness.windowTracker.setWindows([wWeChat, wKitty, wCheeseNew], focusedWindowID: wKitty.windowID)
        harness.windowTracker.emit(.windowAdded(wCheeseNew))
        await harness.manager.waitForPendingTrackerEvents()

        // Remaining 6 PWAs launch 3s later during lock, without AX windows discovered yet.
        harness.clock.advance(by: 3.0)
        let otherLaunchAt = harness.clock.now

        // 2,600s later screen unlocks; 2s later user switches to Stage 1 before AX discovers the remaining 6 PWAs.
        harness.clock.advance(by: 2600.0)
        sleepGate.handleEvent(.screenUnlocked)
        harness.clock.advance(by: 2.0)
        _ = try await harness.manager.switchToStage(stage1ID)

        // 8s later AX finally discovers all 6 PWAs (with AndaClaw focused) while Stage 1 is active.
        harness.clock.advance(by: 8.0)
        let otherNewPWAs = pwaSpecs.dropFirst().enumerated().map { idx, spec in
            makeTestTrackedWindow(
                id: spec.newWID,
                pid: spec.newPID,
                bundleIdentifier: spec.bundle,
                appName: spec.name,
                monitor: monitor,
                isFocused: idx == 0,
                lastSeenAt: harness.clock.now,
                processLaunchDate: otherLaunchAt
            )
        }
        let allNewPWAs = [wCheeseNew] + otherNewPWAs
        harness.windowTracker.setWindows(
            [wWeChat, wKitty] + allNewPWAs,
            focusedWindowID: otherNewPWAs[0].windowID
        )
        harness.windowTracker.emit(.snapshotUpdated([wWeChat, wKitty] + allNewPWAs))
        await harness.manager.waitForPendingTrackerEvents()

        let stage1Windows = Set(harness.manager.stage(for: stage1ID)?.windows ?? [])
        let stage2Windows = Set(harness.manager.stage(for: stage2.id)?.windows ?? [])
        let stage3Windows = Set(harness.manager.stage(for: stage3.id)?.windows ?? [])
        let expectedNewIDs = Set(allNewPWAs.map(\.windowID))

        #expect(stage1Windows == Set([wWeChat.windowID]))
        #expect(stage2Windows == Set([wKitty.windowID]))
        #expect(stage3Windows == expectedNewIDs)

        let stashedIDs = Set(((try? harness.stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
        #expect(expectedNewIDs.isSubset(of: stashedIDs))
    }

    @Test("T48: Awake >24h Chrome-host relaunch and sequential 2-app burst pull back to Stage 3, while intentional single manual reopen stays in active Stage 2")
    @MainActor
    func awakeMultiDayChromeHostAndSequentialBurstReturnWhileSingleManualStays() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT48-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let wWork = makeTestTrackedWindow(
            id: 69,
            pid: 1373,
            bundleIdentifier: "net.kovidgoyal.kitty",
            appName: "kitty",
            title: "tmux",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-3600)
        )
        let wPwaA = makeTestTrackedWindow(
            id: 301,
            pid: 3001,
            bundleIdentifier: "com.google.Chrome.app.hostrelaunch",
            appName: "HostPWA",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-1000)
        )
        let wBurst1Old = makeTestTrackedWindow(
            id: 302,
            pid: 3002,
            bundleIdentifier: "com.google.Chrome.app.burstone",
            appName: "BurstOne",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-1000)
        )
        let wBurst2Old = makeTestTrackedWindow(
            id: 303,
            pid: 3003,
            bundleIdentifier: "com.google.Chrome.app.bursttwo",
            appName: "BurstTwo",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-1000)
        )
        let wManualOld = makeTestTrackedWindow(
            id: 304,
            pid: 3004,
            bundleIdentifier: "com.google.Chrome.app.manualsingle",
            appName: "ManualSingle",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-1000)
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wWork, wPwaA, wBurst1Old, wBurst2Old, wManualOld],
            focusedWindowID: wWork.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        try await harness.manager.bootstrap()

        let stage2ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        for wid in [wPwaA.windowID, wBurst1Old.windowID, wBurst2Old.windowID, wManualOld.windowID] {
            try await harness.manager.moveWindow(wid, toStageID: stage3.id)
        }

        // All 4 close in Stage 3; advance 2 days (172,800s) while Stage 2 stays active and unlocked.
        for win in [wPwaA, wBurst1Old, wBurst2Old, wManualOld] {
            harness.windowTracker.emit(.windowClosed(win))
        }
        await harness.manager.waitForPendingTrackerEvents()
        harness.clock.advance(by: 172_800.0)

        // Subcase A: Chrome host restarted 5s ago -> HostPWA relaunches alone -> returns to Stage 3.
        let chromeRestartAt = harness.clock.now.addingTimeInterval(-5.0)
        harness.manager.runningProcessLaunchInfoProvider = {
            [(pid: 90396, bundleIdentifier: "com.google.Chrome", launchDate: chromeRestartAt)]
        }
        let wPwaANew = makeTestTrackedWindow(
            id: 1301,
            pid: 13001,
            bundleIdentifier: wPwaA.bundleIdentifier ?? "",
            appName: wPwaA.appName ?? "",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: harness.clock.now,
            processLaunchDate: harness.clock.now.addingTimeInterval(-1.0)
        )
        harness.windowTracker.setWindows([wWork, wPwaANew], focusedWindowID: wPwaANew.windowID)
        harness.windowTracker.emit(.windowAdded(wPwaANew))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wPwaANew.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wPwaANew.windowID) == false)

        // Subcase B: Clear Chrome host signal, then 2 apps arrive sequentially 3s apart -> BOTH pull back to Stage 3.
        harness.clock.advance(by: 60.0)
        harness.manager.runningProcessLaunchInfoProvider = { [] }
        let burstT = harness.clock.now
        let wBurst1New = makeTestTrackedWindow(
            id: 1302,
            pid: 13002,
            bundleIdentifier: wBurst1Old.bundleIdentifier ?? "",
            appName: wBurst1Old.appName ?? "",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: burstT,
            processLaunchDate: burstT
        )
        harness.windowTracker.setWindows([wWork, wPwaANew, wBurst1New], focusedWindowID: wBurst1New.windowID)
        harness.windowTracker.emit(.windowAdded(wBurst1New))
        await harness.manager.waitForPendingTrackerEvents()

        harness.clock.advance(by: 3.0)
        let wBurst2New = makeTestTrackedWindow(
            id: 1303,
            pid: 13003,
            bundleIdentifier: wBurst2Old.bundleIdentifier ?? "",
            appName: wBurst2Old.appName ?? "",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: harness.clock.now,
            processLaunchDate: burstT.addingTimeInterval(2.0)
        )
        harness.windowTracker.setWindows([wWork, wPwaANew, wBurst1New, wBurst2New], focusedWindowID: wBurst2New.windowID)
        harness.windowTracker.emit(.windowAdded(wBurst2New))
        await harness.manager.waitForPendingTrackerEvents()

        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wBurst1New.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wBurst2New.windowID) == true)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wBurst1New.windowID) == false)
        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wBurst2New.windowID) == false)

        // Subcase C: 60s later, single intentional manual reopen of ManualSingle in active Stage 2 -> stays in Stage 2!
        harness.clock.advance(by: 60.0)
        let wManualNew = makeTestTrackedWindow(
            id: 1304,
            pid: 13004,
            bundleIdentifier: wManualOld.bundleIdentifier ?? "",
            appName: wManualOld.appName ?? "",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: harness.clock.now,
            processLaunchDate: harness.clock.now
        )
        harness.windowTracker.setWindows(
            [wWork, wPwaANew, wBurst1New, wBurst2New, wManualNew],
            focusedWindowID: wManualNew.windowID
        )
        harness.windowTracker.emit(.windowAdded(wManualNew))
        await harness.manager.waitForPendingTrackerEvents()

        #expect(harness.manager.stage(for: stage2ID)?.windows.contains(wManualNew.windowID) == true)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(wManualNew.windowID) == false)
    }

    @Test("T49: Explicit move updates historical affinity, stage deletion cleans closed-app affinity, and resident old-PID new window stays in active Stage")
    @MainActor
    func moveUpdatesAffinityDeleteCleansAndResidentPIDNotHijacked() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageT49-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let wStage1Anchor = makeTestTrackedWindow(
            id: 701,
            pid: 7001,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate.addingTimeInterval(-3600)
        )
        let residentPID: pid_t = 4100
        let residentLaunchAt = baseDate
        let wAppXOld = makeTestTrackedWindow(
            id: 702,
            pid: residentPID,
            bundleIdentifier: "com.example.residentapp",
            appName: "ResidentApp",
            title: "First Window",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: residentLaunchAt
        )
        let wToBeDeletedClosed = makeTestTrackedWindow(
            id: 703,
            pid: 4101,
            bundleIdentifier: "com.example.tempstageapp",
            appName: "TempApp",
            monitor: monitor,
            lastSeenAt: baseDate,
            processLaunchDate: baseDate
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wStage1Anchor, wAppXOld, wToBeDeletedClosed],
            focusedWindowID: wStage1Anchor.windowID
        )
        harness.manager.isolateInactiveAppFocusSteals = true
        try await harness.manager.bootstrap()

        let stage1ID = harness.manager.stages[0].id
        let stage3 = try await harness.manager.createStage(name: "投资", switchToNewStage: false)
        let stage4 = try await harness.manager.createStage(name: "临时", switchToNewStage: false)

        // Move AppX to Stage 3, then explicitly move to Stage 4 -> historical origin updates to Stage 4.
        try await harness.manager.moveWindow(wAppXOld.windowID, toStageID: stage3.id)
        try await harness.manager.moveWindow(wAppXOld.windowID, toStageID: stage4.id)
        try await harness.manager.moveWindow(wToBeDeletedClosed.windowID, toStageID: stage4.id)
        #expect(harness.manager.snapshotHistoricalStageOrigins().contains {
            $0.bundleIdentifier == "com.example.residentapp" && $0.stageID == stage4.id
        })

        // Advance 60s and close AppX's window (Cmd+W while residentPID stays running).
        harness.clock.advance(by: 60.0)
        harness.windowTracker.emit(.windowClosed(wAppXOld))
        harness.windowTracker.emit(.windowClosed(wToBeDeletedClosed))
        await harness.manager.waitForPendingTrackerEvents()

        // Advance 2 days, switch to Stage 3 then Stage 1, and open a new window of the SAME residentPID.
        harness.clock.advance(by: 172_800.0)
        _ = try await harness.manager.switchToStage(stage3.id)
        harness.clock.advance(by: 5.0)
        _ = try await harness.manager.switchToStage(stage1ID)
        harness.clock.advance(by: 5.0)

        let wAppXNewSamePID = makeTestTrackedWindow(
            id: 1702,
            pid: residentPID,
            bundleIdentifier: "com.example.residentapp",
            appName: "ResidentApp",
            title: "New Window",
            monitor: monitor,
            isFocused: true,
            lastSeenAt: harness.clock.now,
            processLaunchDate: residentLaunchAt
        )
        harness.windowTracker.setWindows([wStage1Anchor, wAppXNewSamePID], focusedWindowID: wAppXNewSamePID.windowID)
        harness.windowTracker.emit(.windowAdded(wAppXNewSamePID))
        await harness.manager.waitForPendingTrackerEvents()

        // Resident pre-existing process opening a new window after stage switch must stay in Stage 1.
        #expect(harness.manager.stage(for: stage1ID)?.windows.contains(wAppXNewSamePID.windowID) == true)
        #expect(harness.manager.stage(for: stage4.id)?.windows.contains(wAppXNewSamePID.windowID) == false)

        // Delete Stage 4 -> stale closed-app historical origin for TempApp must be removed.
        try await harness.manager.deleteStage(id: stage4.id)
        #expect(!harness.manager.snapshotHistoricalStageOrigins().contains {
            $0.bundleIdentifier == "com.example.tempstageapp"
        })
    }

    @Test("T50: Persisted historicalStageOrigins and historicalTabSlots survive >4d gap across workspace-layout round-trip and restore Stage 3 pane tab slot")
    @MainActor
    func persistedHistoricalOriginsAndTabSlotsRestoreStage3AndPaneAfterFourDays() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidWork: pid_t = 9510
        let pidAnchor: pid_t = 9511
        let pidPWAOld: pid_t = 9512
        let pidPWANew: pid_t = 9513
        let wWork = WindowID(95101)
        let wAnchor = WindowID(95111)
        let wPWAOld = WindowID(95121)
        let wPWANew = WindowID(95131)
        let pwaBundle = "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk"
        let normalizedBundle = pwaBundle.lowercased()

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: true, launchDate: Date().addingTimeInterval(-3600)),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false, launchDate: Date().addingTimeInterval(-3600)),
            RunningApplicationDescriptor(pid: pidPWAOld, bundleIdentifier: pwaBundle, localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: false, launchDate: Date().addingTimeInterval(-3600))
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWork, pid: pidWork, title: "tmux", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidWork)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wAnchor, pid: pidAnchor, title: "同花顺", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidAnchor)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPWAOld, pid: pidPWAOld, title: "Polymarket", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 30, width: 900, height: 700), isMain: false, isFocused: false)
        ], for: pidPWAOld)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage2ID = try #require(container.stageManager.activeStageID)
        let stage3 = try await container.stageManager.createStage(name: "投资", switchToNewStage: false)
        _ = try container.stageManager.setStageMode(id: stage3.id, mode: .tabbedLayout)
        try await container.stageManager.moveWindow(wAnchor, toStageID: stage3.id)
        try await container.stageManager.moveWindow(wPWAOld, toStageID: stage3.id)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let preset = try #require(container.tabbedPresetStore.allPresets().first)
        try container.tabbedPresetStore.assignPreset(preset.id, to: stage3.id)
        let paneID = try #require(preset.rootNode.allPaneIDs.first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage3.id, displayKey: mon.stableKey)
        var paneState = BentoPaneRuntimeState(id: paneID)
        paneState.windowIDs = [wAnchor, wPWAOld]
        paneState.activeTabIndex = 0
        paneState.mruWindowIDs = [wAnchor, wPWAOld]
        container.bentoPaneStatesByStageDisplay[sdKey] = [paneID: paneState]

        // Close PWA in Stage 3 while Stage 2 is active and persist workspace-layout.json.
        harness.axClient.setWindows([], for: pidPWAOld)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: true, launchDate: Date().addingTimeInterval(-3600)),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false, launchDate: Date().addingTimeInterval(-3600))
        ])
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stage3.id)?.windows.contains(wPWAOld) == false
                && !(container.recentClosedTabSlotsByBundleID[normalizedBundle] ?? []).isEmpty
        }

        #expect(container.saveWorkspaceLayoutNow(reason: .manual) == true)
        let saved = try #require(container.loadWorkspaceLayoutRecord())
        let savedHistoricalOrigins = try #require(saved.historicalStageOrigins)
        let savedHistoricalSlots = try #require(saved.historicalTabSlots)
        #expect(savedHistoricalOrigins.contains {
            $0.bundleIdentifier == normalizedBundle && $0.stageID == stage3.id
        })
        #expect(savedHistoricalSlots.contains {
            $0.bundleIdentifier == normalizedBundle && $0.stageID == stage3.id && $0.paneID == paneID && $0.tabIndex == 1
        })

        // Wipe short-term 24h caches and backdate historical origins/slots by 4.5 days (> 86,400s).
        let fourAndAHalfDaysAgo = Date().addingTimeInterval(-388_800.0)
        container.stageManager.restorePersistedRecentClosedOrigins([], replaceExisting: true)
        container.restorePersistedRecentClosedTabSlots([], replaceExisting: true)
        container.stageManager.restorePersistedHistoricalStageOrigins(
            savedHistoricalOrigins.map {
                PersistedHistoricalStageOrigin(
                    bundleIdentifier: $0.bundleIdentifier,
                    stageID: $0.stageID,
                    lastPID: $0.lastPID,
                    updatedAt: fourAndAHalfDaysAgo
                )
            },
            replaceExisting: true
        )
        container.restorePersistedHistoricalTabSlots(
            savedHistoricalSlots.map {
                PersistedRecentClosedTabSlot(
                    closedWindowID: $0.closedWindowID,
                    closedPID: $0.closedPID,
                    stageID: $0.stageID,
                    displayKey: $0.displayKey,
                    paneID: $0.paneID,
                    tabIndex: $0.tabIndex,
                    wasActiveTab: $0.wasActiveTab,
                    bundleIdentifier: $0.bundleIdentifier,
                    normalizedTitle: $0.normalizedTitle,
                    closedAt: fourAndAHalfDaysAgo
                )
            },
            replaceExisting: true
        )

        // Screen locks on Stage 2 and Chrome restarts & respawns the PWA during lock.
        container.stageSleepWakeGate.handleEvent(.screenLocked)
        let relaunchAt = Date()
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWork, bundleIdentifier: "net.kovidgoyal.kitty", localizedName: "kitty", isRegularActivationPolicy: true, isActive: false, launchDate: Date().addingTimeInterval(-3600)),
            RunningApplicationDescriptor(pid: pidAnchor, bundleIdentifier: "cn.com.10jqka.macstockPro", localizedName: "同花顺", isRegularActivationPolicy: true, isActive: false, launchDate: Date().addingTimeInterval(-3600)),
            RunningApplicationDescriptor(pid: pidPWANew, bundleIdentifier: pwaBundle, localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: true, launchDate: relaunchAt)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPWANew, pid: pidPWANew, title: "Polymarket", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 4, y: 64, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidPWANew)
        await container.windowTracker.refreshAll()
        await waitUntil {
            container.stageManager.stage(for: stage3.id)?.windows.contains(wPWANew) == true
        }

        #expect(container.stageManager.stage(for: stage3.id)?.windows.contains(wPWANew) == true)
        #expect(container.stageManager.stage(for: stage2ID)?.windows.contains(wPWANew) == false)

        _ = container.claimRecentClosedTabSlotsIfNeeded(for: container.windowTracker.windows)
        let restoredPane = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID])
        #expect(restoredPane.windowIDs == [wAnchor, wPWANew])
    }
}
