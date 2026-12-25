@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private final class LocalTabStackVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.contains(pid) ? .hidden : .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { _ = $0.insert(pid) }
        return true
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { _ = $0.remove(pid) }
        return true
    }
}

@Suite("Feature 003 — Zero-Flash Multi-Window E2E Tests", .serialized)
@MainActor
struct ZeroFlashMultiWindowE2ETests {
    private func configureSIPEnforcedSkyLight(_ bridge: E2EFakeSkyLightBridge) {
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

    @Test("E2E-B1 (FR-002): Same-PID tab switch parks outgoing with zero minimizeWindow calls and no focus-settle polling")
    func samePIDTabSwitchParksWithoutMinimizeOrFocusSettlePolling() async throws {
        let harness = E2EM8AppHarness(prefix: "zf-b1")
        defer { harness.teardown() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = LocalTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8811
        let w1 = WindowID(88111)
        let w2 = WindowID(88112)
        let originalFrame1 = CGRect(x: 40, y: 60, width: 1200, height: 760)
        let originalFrame2 = CGRect(x: 40, y: 60, width: 1200, height: 760)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pidApp, title: "Report1.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: originalFrame1, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: w2, pid: pidApp, title: "Report2.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: originalFrame2, isMain: true, isFocused: true)
        ], for: pidApp)

        await harness.start()
        _ = await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [w1, w2], activeTabIndex: 1, mruWindowIDs: [w2, w1])
        ]

        let initialSync = container.syncTabStackInactiveVisibility(activeWindows: [w2], inactiveWindows: [w1])
        await initialSync.task?.value
        #expect(container.tabStackParkedWindowIDs.contains(w1))
        #expect(!container.tabStackParkedWindowIDs.contains(w2))

        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)
        // P3-6: Do NOT manually seed tabStackParkedOriginalFramesByWindowID[w1]; rely on real parking state.
        #expect(container.tabStackParkedOriginalFramesByWindowID[w1] != nil)

        let frameHistoryBefore = harness.axClient.setFrameHistory.count
        let raisedBefore = harness.axClient.raisedWindows.count
        let minimizeBefore = harness.axClient.minimizeHistory.count

        var nextStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        nextStates[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: nextStates, activeWindowID: w1)

        let frameDelta = Array(harness.axClient.setFrameHistory.dropFirst(frameHistoryBefore))
        let raisedDelta = Array(harness.axClient.raisedWindows.dropFirst(raisedBefore))
        let minimizeDelta = Array(harness.axClient.minimizeHistory.dropFirst(minimizeBefore))

        #expect(minimizeDelta.filter { $0.minimized }.isEmpty)
        #expect(raisedDelta.contains(w1))
        let restoreW1Idx = try #require(frameDelta.firstIndex(where: { $0.windowID == w1 }))
        let parkW2Idx = try #require(frameDelta.lastIndex(where: { $0.windowID == w2 }))
        #expect(restoreW1Idx < parkW2Idx)
        #expect(container.postSamePIDMinimizeFocusTask == nil)
        #expect(container.tabStackParkedWindowIDs.contains(w2))
        #expect(!container.tabStackParkedWindowIDs.contains(w1))
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        let w2Snap = try #require(try harness.axClient.readWindowSnapshot(pid: pidApp, windowID: w2))
        let w1Snap = try #require(try harness.axClient.readWindowSnapshot(pid: pidApp, windowID: w1))
        #expect(LiveWindowFrameParker.isFrameCornerParked(w2Snap.frame, in: displayBounds))
        #expect(!LiveWindowFrameParker.isFrameCornerParked(w1Snap.frame, in: displayBounds))
    }

    @Test("E2E-C1 (FR-006): Brand-new untracked window spawned at parked corner is rescued and centered at natural size")
    func cascadeSpawnAtParkedCornerIsRescuedAndCentered() async throws {
        let harness = E2EM8AppHarness(prefix: "zf-c1")
        defer { harness.teardown() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8821
        let wChild = WindowID(88211)
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        let primary = try #require(container.monitorManager.connectedMonitors().first(where: \.isMain) ?? container.monitorManager.connectedMonitors().first)
        let spawnedOffscreen = CGRect(x: primary.frame.maxX - 2, y: primary.frame.maxY - 2, width: 640, height: 480)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.acme.cascade", localizedName: "Cascade", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChild, pid: pidApp, title: "Child Window", role: "AXWindow", subrole: "AXStandardWindow", frame: spawnedOffscreen, isMain: true, isFocused: true)
        ], for: pidApp)

        await harness.start()
        _ = await container.windowTracker.refreshAll()
        let childTracked = try #require(container.windowTracker.window(for: wChild))
        container.handleTrackerEventForAutoRetile(.windowAdded(childTracked))

        let deadline = ContinuousClock.now + .milliseconds(1200)
        while ContinuousClock.now < deadline {
            if let snap = try? harness.axClient.readWindowSnapshot(pid: pidApp, windowID: wChild),
               !LiveWindowFrameParker.isFrameCornerParked(snap.frame, in: displayBounds) {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        let rescued = try #require(try harness.axClient.readWindowSnapshot(pid: pidApp, windowID: wChild))
        #expect(!LiveWindowFrameParker.isFrameCornerParked(rescued.frame, in: displayBounds))
        #expect(abs(rescued.frame.width - 640.0) <= 1.0)
        #expect(abs(rescued.frame.height - 480.0) <= 1.0)
        #expect(abs(rescued.frame.midX - primary.safeAreaFrame.midX) <= 4.0)
        #expect(abs(rescued.frame.midY - primary.safeAreaFrame.midY) <= 4.0)
    }

    @Test("E2E-D1 (FR-009): Manual dock of floating secondary window enrolls it into zero-flash corner-park switching")
    func manualDockOfFloatingSecondaryWindowEnrollsInCornerPark() async throws {
        let harness = E2EM8AppHarness(prefix: "zf-d1")
        defer { harness.teardown() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = LocalTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidApp: pid_t = 8831
        let wMain = WindowID(88311)
        let wPopup = WindowID(88312)
        let popupFrame = CGRect(x: 340, y: 180, width: 420, height: 600)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.acme.messenger", localizedName: "Messenger", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidApp, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wPopup, pid: pidApp, title: "", role: "AXWindow", subrole: "AXStandardWindow", frame: popupFrame, isMain: false, isFocused: true)
        ], for: pidApp)

        await harness.start()
        _ = await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wMain], activeTabIndex: 0, mruWindowIDs: [wMain])
        ]

        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMain])

        // Explicitly dock the floating popup via Overview/manual docking path.
        await container.dockFloatingWindowsFromTabStackOverview(
            windowIDs: [wPopup],
            targetPaneID: paneID,
            insertionIndex: 1,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: false
        )
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMain, wPopup])

        // Switching back to wMain corner-parks wPopup with zero minimize calls.
        let minBefore = harness.axClient.minimizeHistory.count
        var sMain = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        sMain[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: sMain, activeWindowID: wMain)
        let minDelta = Array(harness.axClient.minimizeHistory.dropFirst(minBefore))
        #expect(minDelta.filter { $0.minimized }.isEmpty)
        #expect(container.tabStackParkedWindowIDs.contains(wPopup))
    }
}
