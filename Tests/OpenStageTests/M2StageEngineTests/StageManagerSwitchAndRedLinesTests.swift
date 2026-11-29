@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

private actor RaiseWindowGate {
    private var armedWindowID: WindowID?
    private var entered = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func arm(windowID: WindowID) {
        armedWindowID = windowID
        entered = false
        entryWaiter = nil
        releaseWaiter = nil
    }

    func handleRaise(_ windowID: WindowID) async {
        guard windowID == armedWindowID else { return }
        armedWindowID = nil
        entered = true
        entryWaiter?.resume()
        entryWaiter = nil
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            entryWaiter = continuation
        }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private enum InjectedFaultError: Error, Sendable, Equatable {
    case restoreFailed
    case setActiveStageFailed
}

@Suite("M2Core StageManager Switch & Red Lines")
struct StageManagerSwitchAndRedLinesTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2StageSwitchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Red Line 3: stage switch brackets stash+restore+raise in single outer freeze and restores back-to-front Z-order")
    @MainActor
    func switchBracketsCompositorFreezeAndRestoresZOrder() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 7, displayUUID: "UUID-MAIN-7")
        let wOut1 = M2StageTestFixtures.makeTrackedWindow(
            id: 10,
            frame: CGRect(x: 50, y: 60, width: 700, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wInBack = M2StageTestFixtures.makeTrackedWindow(
            id: 20,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wInMid = M2StageTestFixtures.makeTrackedWindow(
            id: 21,
            frame: CGRect(x: 120, y: 120, width: 600, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wInFocus = M2StageTestFixtures.makeTrackedWindow(
            id: 22,
            frame: CGRect(x: 140, y: 140, width: 600, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [wOut1, wInBack, wInMid, wInFocus],
            focusedWindowID: wOut1.windowID
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false).id

        // Move incoming windows to stage2 in specific back-to-front Z-order [20, 21, 22].
        try await harness.manager.moveWindow(wInBack.windowID, toStageID: stage2)
        try await harness.manager.moveWindow(wInMid.windowID, toStageID: stage2)
        try await harness.manager.moveWindow(wInFocus.windowID, toStageID: stage2)
        // Inject a single raise error on wInMid to confirm resilience.
        harness.windowAccessibility.setFailingRaiseWindowIDs([wInMid.windowID])
        harness.windowAccessibility.clear()
        harness.skyLight.configure { $0.freezeHistory.removeAll() }

        let result = try await harness.manager.switchToStage(stage2, reason: .shortcut)
        guard case let .switched(summary) = result else {
            Issue.record("Expected switched summary, got \(result)")
            return
        }

        #expect(summary.fromStageID == stage1)
        #expect(summary.toStageID == stage2)
        #expect(summary.stashedWindowCount == 1)
        #expect(summary.restoredWindowCount == 3)
        #expect(summary.focusedWindowID == wInFocus.windowID)
        #expect(summary.stashMethodUsed == .privateSpace)

        // Single balanced outer freeze across entire switch.
        #expect(harness.skyLight.snapshot().freezeHistory == ["disable", "reenable"])
        #expect(harness.spaceBridge.isCompositorFrozen == false)

        // wOut1 stashed with displayUUID (not stableKey) and originalFrame.
        let rescueEntries = try harness.stashJournal.pendingRescueEntries()
        #expect(rescueEntries.count == 1)
        #expect(rescueEntries[0].windowID == wOut1.windowID)
        #expect(rescueEntries[0].displayUUID == "UUID-MAIN-7")
        #expect(rescueEntries[0].originalFrame == PersistedRect(wOut1.frame))

        // Strictly back-to-front raise followed by focusWindow(wInFocus).
        #expect(harness.windowAccessibility.operationLabels == [
            "raise:20",
            "raise:21",
            "raise:22",
            "focus:22"
        ])
    }

    @Test("Red Line 3: StashDegradation falls back to alphaOffscreenHide and miniaturizeHide cleanly")
    @MainActor
    func stashDegradationFallbackSurfacesOnSummary() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 501, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1],
            skyLightCapabilities: .alphaOnly
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id

        // 1. Alpha fallback when private spaces unavailable.
        let r1 = try await harness.manager.switchToStage(stage2)
        guard case let .switched(summary1) = r1 else {
            Issue.record("Expected alpha fallback switch")
            return
        }
        #expect(summary1.stashMethodUsed == .alphaOffscreenHide)
        #expect(harness.manager.lastDegradationMode == .alphaOffscreenHide)
        #expect(harness.skyLight.snapshot().windowAlphas[w1.windowID] == 0.0)
        #expect(harness.frameParker.snapshot().parkedWindows.contains(w1.windowID))

        // Switch back -> restores alpha and frame.
        _ = try await harness.manager.switchToStage(stage1)
        #expect(harness.skyLight.snapshot().windowAlphas[w1.windowID] == 1.0)
        #expect(!harness.frameParker.snapshot().parkedWindows.contains(w1.windowID))

        // 2. Miniaturize fallback when alpha also fails.
        harness.skyLight.configure { $0.failSetWindowAlpha = true }
        let r2 = try await harness.manager.switchToStage(stage2)
        guard case let .switched(summary2) = r2 else {
            Issue.record("Expected miniaturize fallback switch")
            return
        }
        #expect(summary2.stashMethodUsed == .miniaturizeHide)
        #expect(summary2.degradationReason == .alphaSetFailed)
        #expect(harness.miniaturizer.snapshot().miniaturizedWindows.contains(w1.windowID))
    }

    @Test("Red Line 4: native fullscreen and minimized windows are excluded from stash/restore and raise/focus")
    @MainActor
    func nativeFullscreenAndMinimizedExcludedFromStashRestore() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let normal = M2StageTestFixtures.makeTrackedWindow(id: 601, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let fullscreen = M2StageTestFixtures.makeTrackedWindow(id: 602, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFullscreen: true)
        let minimized = M2StageTestFixtures.makeTrackedWindow(id: 603, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isMinimized: true)
        let coordFS = M2StageTestFixtures.makeTrackedWindow(id: 604, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [normal, fullscreen, minimized, coordFS]
        )
        harness.nativeSpaceCoordinator.configure {
            $0.fullscreenWindowIDs.insert(coordFS.windowID)
        }
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id

        let res = try await harness.manager.switchToStage(stage2)
        guard case let .switched(summary) = res else {
            Issue.record("Expected switch")
            return
        }

        // Only `normal` (601) should have been stashed.
        #expect(summary.stashedWindowCount == 1)
        let entries = try harness.stashJournal.pendingRescueEntries()
        #expect(entries.map(\.windowID) == [normal.windowID])

        // Move minimized window to stage2, switch to stage1, then back to stage2 -> minimized is NOT restored/raised.
        try await harness.manager.moveWindow(minimized.windowID, toStageID: stage2)
        harness.windowAccessibility.clear()
        _ = try await harness.manager.switchToStage(stage1)
        #expect(!harness.windowAccessibility.operationLabels.contains("raise:\(minimized.windowID.rawValue)"))
        #expect(!harness.windowAccessibility.operationLabels.contains("raise:\(fullscreen.windowID.rawValue)"))
        #expect(!harness.windowAccessibility.operationLabels.contains("raise:\(coordFS.windowID.rawValue)"))
    }

    @Test("Red Line 4: desktop exposure defers switch without mutating SkyLight/AX and auto-resumes on clear")
    @MainActor
    func desktopExposureDefersAndAutoResumes() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 701, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1]
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id

        harness.desktopExposure.setActiveState(.missionControl)
        let deferredResult = try await harness.manager.switchToStage(stage2)
        #expect(deferredResult == .deferred(.desktopExposureActive(.missionControl)))
        #expect(harness.manager.activeStageID == stage1)
        #expect(harness.manager.pendingDeferredStageID == stage2)
        #expect(harness.skyLight.snapshot().freezeHistory.isEmpty)
        #expect(harness.windowAccessibility.operations.isEmpty)

        // Clearing exposure triggers auto-resume to stage2.
        harness.desktopExposure.setActiveState(.none)
        await harness.manager.waitForPendingExposureResume()

        #expect(harness.manager.activeStageID == stage2)
        #expect(harness.manager.pendingDeferredStageID == nil)
        #expect(try harness.stashJournal.pendingRescueEntries().map(\.windowID) == [w1.windowID])
    }

    @Test("WindowTracker events sync additions, focus Z-order, and removals with StageStore")
    @MainActor
    func windowTrackerSyncsAdditionsFocusAndRemovals() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 801, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = harness.manager.stages[0].id

        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 802, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        harness.windowTracker.emit(.windowAdded(w2))
        await harness.manager.waitForPendingTrackerEvents()

        #expect(harness.manager.stage(for: stage1)?.windows == [w1.windowID, w2.windowID])

        // Focus w1 -> moves w1 to front (.last) in back-to-front Z-order.
        harness.windowTracker.emit(.focusedWindowChanged(w1.windowID))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage1)?.zOrderWindowIDs == [w2.windowID, w1.windowID])
        #expect(harness.manager.stage(for: stage1)?.focusedWindowID == w1.windowID)

        // Close w1 -> Stage and StageStore both keep focusedWindowID == w2 (new frontmost).
        harness.windowTracker.emit(.windowClosed(w1))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage1)?.windows == [w2.windowID])
        #expect(harness.manager.stage(for: stage1)?.focusedWindowID == w2.windowID)
        #expect(harness.stageStore.stage(id: stage1)?.focusedWindowID == w2.windowID)
    }

    @Test("Multi-display switch uses displayUUID for SkyLight, defers on native Space transition, and shutdownCleanly restores")
    @MainActor
    func multiDisplayAndSpaceTransitionAndShutdown() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-PRIMARY",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let secondary = M2StageTestFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-SECONDARY",
            hardwareSerial: "SN-2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )
        let wSec = M2StageTestFixtures.makeTrackedWindow(
            id: 1201,
            frame: CGRect(x: 1500, y: 100, width: 900, height: 700),
            displayStableKey: secondary.stableKey,
            displayID: secondary.displayID,
            isFocused: true
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [primary, secondary],
            initialWindows: [wSec],
            focusedWindowID: wSec.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "Secondary", primaryDisplayKey: secondary.stableKey, switchToNewStage: false).id

        // Native space transition active defers switch cleanly.
        harness.nativeSpaceCoordinator.configure { $0.isSpaceTransitionActive = true }
        let deferred = try await harness.manager.switchToStage(stage2)
        #expect(deferred == .deferred(.nativeSpaceTransition))
        harness.nativeSpaceCoordinator.configure { $0.isSpaceTransitionActive = false }

        // Switch via cycle helper -> stashes wSec using secondary's displayUUID (not stableKey).
        let switched = try await harness.manager.switchToNextStage()
        guard case let .switched(summary) = switched else {
            Issue.record("Expected switchToNextStage to succeed")
            return
        }
        #expect(summary.toStageID == stage2)
        let rescue = try harness.stashJournal.pendingRescueEntries()
        #expect(rescue.count == 1)
        #expect(rescue[0].displayUUID == "UUID-SECONDARY")

        // switchToLastStage returns to stage1.
        _ = try await harness.manager.switchToLastStage()
        #expect(harness.manager.activeStageID == stage1)

        // Switch back to stage2 (stash wSec again), then shutdownCleanly restores all stashed windows.
        _ = try await harness.manager.switchToPreviousStage()
        #expect(try harness.stashJournal.pendingRescueEntries().count == 1)

        harness.manager.shutdownCleanly()
        #expect(try harness.stashJournal.pendingRescueEntries().isEmpty)
    }

    @Test("Global switch preserves Stage's most recent focusedWindowID across displays and falls back to primaryDisplayKey")
    @MainActor
    func globalSwitchPreservesMostRecentFocusedWindowAndFallsBackToPrimaryDisplay() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monA = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-MON-A",
            hardwareSerial: "SN-A",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let monB = M2StageTestFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-MON-B",
            hardwareSerial: "SN-B",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 1301,
            frame: CGRect(x: 50, y: 50, width: 600, height: 400),
            displayStableKey: monA.stableKey,
            displayID: monA.displayID
        )
        let w2 = M2StageTestFixtures.makeTrackedWindow(
            id: 1302,
            frame: CGRect(x: 1500, y: 80, width: 700, height: 500),
            displayStableKey: monB.stableKey,
            displayID: monB.displayID
        )
        let w3 = M2StageTestFixtures.makeTrackedWindow(
            id: 1303,
            frame: CGRect(x: 1600, y: 120, width: 700, height: 500),
            displayStableKey: monB.stableKey,
            displayID: monB.displayID
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monA, monB],
            initialWindows: [w1, w2, w3]
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(
            name: "Secondary",
            primaryDisplayKey: monB.stableKey,
            switchToNewStage: true
        ).id

        try await harness.manager.moveWindow(w1.windowID, toStageID: stage2)
        try await harness.manager.moveWindow(w2.windowID, toStageID: stage2)
        try await harness.manager.moveWindow(w3.windowID, toStageID: stage2)

        // Focus w1 on main display, then focus w2 on secondary display so stage2.focusedWindowID == w2.
        harness.windowTracker.emit(.focusedWindowChanged(w1.windowID))
        await harness.manager.waitForPendingTrackerEvents()
        harness.windowTracker.emit(.focusedWindowChanged(w2.windowID))
        await harness.manager.waitForPendingTrackerEvents()
        #expect(harness.manager.stage(for: stage2)?.focusedWindowID == w2.windowID)

        // Switch away to stage1, then back to stage2 -> must focus w2 (not stale main-display w1).
        _ = try await harness.manager.switchToStage(stage1)
        harness.windowAccessibility.clear()
        let backResult = try await harness.manager.switchToStage(stage2)
        guard case let .switched(backSummary) = backResult else {
            Issue.record("Expected switched to stage2")
            return
        }
        #expect(backSummary.focusedWindowID == w2.windowID)
        #expect(harness.windowAccessibility.operationLabels.last == "focus:\(w2.windowID.rawValue)")

        // Now test fallback when focusedWindowID is minimized:
        // Focus w3 on monB, then w1 on monA, then w2 on monA, and mark w2 minimized.
        // `orderedEligible.last` would be w1 (on main display monA), so only falling back to
        // `stage2.primaryDisplayKey` (monB -> w3) focuses w3 instead of w1.
        harness.windowTracker.emit(.focusedWindowChanged(w3.windowID))
        await harness.manager.waitForPendingTrackerEvents()
        harness.windowTracker.emit(.focusedWindowChanged(w1.windowID))
        await harness.manager.waitForPendingTrackerEvents()
        let w2OnMonA = M2StageTestFixtures.makeTrackedWindow(
            id: 1302,
            frame: CGRect(x: 80, y: 80, width: 600, height: 400),
            displayStableKey: monA.stableKey,
            displayID: monA.displayID
        )
        harness.windowTracker.emit(.windowUpdated(w2OnMonA))
        await harness.manager.waitForPendingTrackerEvents()
        harness.windowTracker.emit(.focusedWindowChanged(w2OnMonA.windowID))
        await harness.manager.waitForPendingTrackerEvents()

        let minimizedW2 = M2StageTestFixtures.makeTrackedWindow(
            id: 1302,
            frame: w2OnMonA.frame,
            displayStableKey: monA.stableKey,
            displayID: monA.displayID,
            isMinimized: true
        )
        harness.windowTracker.emit(.windowUpdated(minimizedW2))
        await harness.manager.waitForPendingTrackerEvents()

        _ = try await harness.manager.switchToStage(stage1)
        harness.windowAccessibility.clear()
        let fallbackResult = try await harness.manager.switchToStage(stage2)
        guard case let .switched(fallbackSummary) = fallbackResult else {
            Issue.record("Expected fallback switch to stage2")
            return
        }
        #expect(fallbackSummary.focusedWindowID == w3.windowID)
        #expect(harness.windowAccessibility.operationLabels.last == "focus:\(w3.windowID.rawValue)")
    }

    @Test("Deleting active stage avoids stashing transferred windows and restores destination after exposure (P3C)")
    @MainActor
    func deleteActiveStageTransfersWindowsWithoutStashingAndResumesAfterExposure() async throws {
        // Case 1: Inactive exposure — transferred windows are never stashed, destination windows are restored.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }

            let monitor = M2StageTestFixtures.makeMonitor()
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1401, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
            let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1402, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            let paths = AppSupportPaths(rootURL: dir)
            let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let displaySpaces = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
            let skyLight = FakeSkyLightBridge(capabilities: .full, managedDisplays: displaySpaces)
            skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
            let spaceBridge = WindowSpaceBridge(bridge: skyLight)
            let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let realStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
            let recordingStash = FaultInjectingWindowStash(underlying: realStash)
            let manager = StageManager(
                stageStore: stageStore,
                windowStash: recordingStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
                desktopExposure: FakeDesktopExposureProvider(),
                topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
                windowTracker: FakeWindowTracker(windows: [w1, w2], focusedWindowID: w1.windowID),
                windowAccessibility: FakeWindowFrameApplier(),
                stashJournal: stashJournal
            )
            try await manager.bootstrap()
            let s1 = manager.stages[0].id
            let s2 = try await manager.createStage(name: "S2", switchToNewStage: false).id
            try await manager.moveWindow(w2.windowID, toStageID: s2)
            #expect(try stashJournal.pendingRescueEntries().map(\.windowID) == [w2.windowID])

            recordingStash.clearCallHistory()
            try await manager.deleteStage(id: s1, moveWindowsTo: s2)

            #expect(manager.activeStageID == s2)
            #expect(manager.stage(for: s2)?.windows.contains(w1.windowID) == true)
            #expect(manager.stage(for: s2)?.windows.contains(w2.windowID) == true)
            #expect(try stashJournal.pendingRescueEntries().isEmpty)
            // w1 was never stashed during deleteStage.
            #expect(recordingStash.stashCallHistory.isEmpty)
        }

        // Case 2: Active desktop exposure (P3C) — w1 stays visible, s2 becomes active, exposure end restores w2.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }

            let monitor = M2StageTestFixtures.makeMonitor()
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1411, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
            let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1412, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            let harness = M2StageTestFixtures.makeStageHarness(
                tempDir: dir,
                monitors: [monitor],
                initialWindows: [w1, w2],
                focusedWindowID: w1.windowID
            )
            try await harness.manager.bootstrap()
            let s1 = harness.manager.stages[0].id
            let s2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
            try await harness.manager.moveWindow(w2.windowID, toStageID: s2)

            harness.desktopExposure.setActiveState(.missionControl)
            try await harness.manager.deleteStage(id: s1, moveWindowsTo: s2)

            #expect(harness.manager.activeStageID == s2)
            #expect(harness.manager.pendingDeferredStageID == s2)
            // Only w2 remains stashed; w1 was NOT stashed during delete under exposure.
            #expect(try harness.stashJournal.pendingRescueEntries().map(\.windowID) == [w2.windowID])

            harness.windowAccessibility.clear()
            harness.desktopExposure.setActiveState(.none)
            await harness.manager.waitForPendingExposureResume()

            #expect(harness.manager.activeStageID == s2)
            #expect(harness.manager.pendingDeferredStageID == nil)
            #expect(try harness.stashJournal.pendingRescueEntries().isEmpty)
            #expect(harness.skyLight.snapshot().windowSpaces[w2.windowID] == [1])
            #expect(harness.windowAccessibility.operationLabels.contains("raise:\(w1.windowID.rawValue)"))
            #expect(harness.windowAccessibility.operationLabels.contains("raise:\(w2.windowID.rawValue)"))
            #expect(harness.windowAccessibility.operationLabels.contains("focus:\(w1.windowID.rawValue)"))
        }
    }

    @Test("Rapid bounces S1->S2->S1 and S1->S2[mid-raise]->S3->S2 settle deterministically on latest target (P3B/V3)")
    @MainActor
    func rapidBounceDuringSwitchAlwaysSettlesOnLatestTarget() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1501, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1502, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 1503, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let s1 = harness.manager.stages[0].id
        let s2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
        let s3 = try await harness.manager.createStage(name: "S3", switchToNewStage: false).id
        try await harness.manager.moveWindow(w2.windowID, toStageID: s2)
        try await harness.manager.moveWindow(w3.windowID, toStageID: s3)

        let gate = RaiseWindowGate()
        harness.windowAccessibility.setOnRaiseWindow { wid in
            await gate.handleRaise(wid)
        }

        // Part 1: S1 -> S2 (paused mid-raise) -> S1 bounce.
        await gate.arm(windowID: w2.windowID)
        let taskToS2 = Task { @MainActor in
            try await harness.manager.switchToStage(s2)
        }
        await gate.waitUntilEntered()

        let taskBounceS1 = Task { @MainActor in
            try await harness.manager.switchToStage(s1)
        }
        while !(await harness.manager.hasPendingSwitch()) {
            await Task.yield()
        }
        await gate.release()

        _ = try await taskToS2.value
        let bounceS1Result = try await taskBounceS1.value
        guard case .switched = bounceS1Result else {
            Issue.record("Expected bounce back to S1 to switch, got \(bounceS1Result)")
            return
        }
        #expect(harness.manager.activeStageID == s1)
        #expect(harness.skyLight.snapshot().windowSpaces[w1.windowID] == [1])
        #expect(harness.windowAccessibility.operationLabels.last == "focus:\(w1.windowID.rawValue)")

        // Part 2: S1 -> S2 (paused mid-raise) -> S3 (queued) -> S2 (supersedes S3).
        await gate.arm(windowID: w2.windowID)
        let taskS2 = Task { @MainActor in
            try await harness.manager.switchToStage(s2)
        }
        await gate.waitUntilEntered()

        let taskS3 = Task { @MainActor in
            try await harness.manager.switchToStage(s3)
        }
        while !(await harness.manager.hasPendingSwitch()) {
            await Task.yield()
        }

        let taskBounceS2 = Task { @MainActor in
            try await harness.manager.switchToStage(s2)
        }
        let s3Result = try await taskS3.value
        #expect(s3Result == .coalesced(supersededBy: s2))

        await gate.release()
        _ = try await taskS2.value
        let bounceS2Result = try await taskBounceS2.value
        #expect(bounceS2Result == .alreadyActive(s2))
        #expect(harness.manager.activeStageID == s2)
    }

    @Test("Partial switch failure rolls back stash, restore, degradation state, and compositor freeze")
    @MainActor
    func partialSwitchRollbackRestoresOutgoingAndRestashesIncomingOnFailure() async throws {
        // Case A: restoreWindows throws after stashWindows succeeded.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }

            let monitor = M2StageTestFixtures.makeMonitor()
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1601, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
            let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1602, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

            let paths = AppSupportPaths(rootURL: dir)
            let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let displaySpaces = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
            let skyLight = FakeSkyLightBridge(capabilities: .full, managedDisplays: displaySpaces)
            skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
            let spaceBridge = WindowSpaceBridge(bridge: skyLight)
            let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let realStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
            let faultStash = FaultInjectingWindowStash(underlying: realStash)
            let nativeSpace = FakeNativeSpaceCoordinator()
            let exposure = FakeDesktopExposureProvider()
            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let tracker = FakeWindowTracker(windows: [w1, w2], focusedWindowID: w1.windowID)
            let ax = FakeWindowFrameApplier()

            let manager = StageManager(
                stageStore: stageStore,
                windowStash: faultStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: nativeSpace,
                desktopExposure: exposure,
                topologyProvider: topology,
                windowTracker: tracker,
                windowAccessibility: ax,
                stashJournal: stashJournal
            )
            try await manager.bootstrap()
            let s1 = manager.stages[0].id
            let s2 = try await manager.createStage(name: "S2", switchToNewStage: false).id
            try await manager.moveWindow(w2.windowID, toStageID: s2)
            #expect(try stashJournal.pendingRescueEntries().map(\.windowID) == [w2.windowID])

            faultStash.setRestoreError(InjectedFaultError.restoreFailed, oneShot: true)
            await #expect(throws: InjectedFaultError.restoreFailed) {
                try await manager.switchToStage(s2)
            }

            #expect(manager.activeStageID == s1)
            #expect(stageStore.currentSnapshot().activeStageID == s1)
            // w1 was rolled back to user space; only w2 remains stashed.
            #expect(try stashJournal.pendingRescueEntries().map(\.windowID) == [w2.windowID])
            #expect(skyLight.snapshot().windowSpaces[w1.windowID] == [1])
            #expect(spaceBridge.isCompositorFrozen == false)
            #expect(manager.isSwitching == false)
        }

        // Case B: stageStore.setActiveStage throws after stashWindows & restoreWindows succeeded.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }

            let monitor = M2StageTestFixtures.makeMonitor()
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1611, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
            let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1612, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

            let paths = AppSupportPaths(rootURL: dir)
            let realStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let faultStore = FaultInjectingStageStore(underlying: realStore)
            let displaySpaces = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
            let skyLight = FakeSkyLightBridge(capabilities: .full, managedDisplays: displaySpaces)
            skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
            let spaceBridge = WindowSpaceBridge(bridge: skyLight)
            let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
            let nativeSpace = FakeNativeSpaceCoordinator()
            let exposure = FakeDesktopExposureProvider()
            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let tracker = FakeWindowTracker(windows: [w1, w2], focusedWindowID: w1.windowID)
            let ax = FakeWindowFrameApplier()

            let manager = StageManager(
                stageStore: faultStore,
                windowStash: windowStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: nativeSpace,
                desktopExposure: exposure,
                topologyProvider: topology,
                windowTracker: tracker,
                windowAccessibility: ax,
                stashJournal: stashJournal
            )
            try await manager.bootstrap()
            let s1 = manager.stages[0].id
            let s2 = try await manager.createStage(name: "S2", switchToNewStage: false).id
            try await manager.moveWindow(w2.windowID, toStageID: s2)

            faultStore.setSetActiveStageError(InjectedFaultError.setActiveStageFailed, oneShot: true)
            await #expect(throws: InjectedFaultError.setActiveStageFailed) {
                try await manager.switchToStage(s2)
            }

            #expect(manager.activeStageID == s1)
            #expect(realStore.currentSnapshot().activeStageID == s1)
            // w1 rolled back to user space; w2 re-stashed in stashJournal.
            #expect(try stashJournal.pendingRescueEntries().map(\.windowID) == [w2.windowID])
            #expect(skyLight.snapshot().windowSpaces[w1.windowID] == [1])
            #expect(spaceBridge.isCompositorFrozen == false)
            #expect(manager.isSwitching == false)
        }
    }

    @Test("Coalesced active-stage delete whose superseder defers under exposure keeps destination restorable (N7b)")
    @MainActor
    func deleteActiveStageCoalescedThenSupersederDefersUnderExposureRestoresDestination() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1701, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1702, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 1703, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w4 = M2StageTestFixtures.makeTrackedWindow(id: 1704, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2, w3, w4],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let s2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
        let s3 = try await harness.manager.createStage(name: "S3", switchToNewStage: false).id
        let s4 = try await harness.manager.createStage(name: "S4", switchToNewStage: false).id
        try await harness.manager.moveWindow(w2.windowID, toStageID: s2)
        try await harness.manager.moveWindow(w3.windowID, toStageID: s3)
        try await harness.manager.moveWindow(w4.windowID, toStageID: s4)

        let gate = RaiseWindowGate()
        harness.windowAccessibility.setOnRaiseWindow { wid in
            await gate.handleRaise(wid)
        }

        await gate.arm(windowID: w3.windowID)
        let taskToS3 = Task { @MainActor in
            try await harness.manager.switchToStage(s3)
        }
        await gate.waitUntilEntered()

        let taskDeleteS3 = Task { @MainActor in
            try await harness.manager.deleteStage(id: s3, moveWindowsTo: s2)
        }
        while !(await harness.manager.hasPendingSwitch()) {
            await Task.yield()
        }

        // Supersede queued s2 switch with s4; once deleteStage resumes, s3 is deleted and s2 is active.
        let taskS4 = Task { @MainActor in
            try await harness.manager.switchToStage(s4)
        }
        try await taskDeleteS3.value

        harness.desktopExposure.setActiveState(.missionControl)
        await gate.release()
        _ = try await taskToS3.value
        let s4Result = try await taskS4.value
        #expect(s4Result == .deferred(.desktopExposureActive(.missionControl)))

        // User requests s2 while exposure is active; must defer rather than returning .alreadyActive.
        let s2DeferredResult = try await harness.manager.switchToStage(s2)
        #expect(s2DeferredResult == .deferred(.desktopExposureActive(.missionControl)))

        harness.desktopExposure.setActiveState(.none)
        await harness.manager.waitForPendingExposureResume()

        #expect(harness.manager.activeStageID == s2)
        #expect(harness.manager.pendingDeferredStageID == nil)
        #expect(harness.skyLight.snapshot().windowSpaces[w2.windowID] == [1])
        #expect(harness.skyLight.snapshot().windowSpaces[w3.windowID] == [1])
        let pendingIDs = Set(try harness.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!pendingIDs.contains(w2.windowID))
        #expect(!pendingIDs.contains(w3.windowID))
        #expect(pendingIDs.contains(w4.windowID))
    }

    @Test("Cancelled active-stage delete while queued leaves destination restorable on follow-up switch (N7c)")
    @MainActor
    func deleteActiveStageCancelledWhileQueuedRestoresDestinationOnFollowUpSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1711, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1712, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 1713, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let s2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
        let s3 = try await harness.manager.createStage(name: "S3", switchToNewStage: false).id
        try await harness.manager.moveWindow(w2.windowID, toStageID: s2)
        try await harness.manager.moveWindow(w3.windowID, toStageID: s3)

        let gate = RaiseWindowGate()
        harness.windowAccessibility.setOnRaiseWindow { wid in
            await gate.handleRaise(wid)
        }

        await gate.arm(windowID: w3.windowID)
        let taskToS3 = Task { @MainActor in
            try await harness.manager.switchToStage(s3)
        }
        await gate.waitUntilEntered()

        let taskDeleteS3 = Task { @MainActor in
            try await harness.manager.deleteStage(id: s3, moveWindowsTo: s2)
        }
        while !(await harness.manager.hasPendingSwitch()) {
            await Task.yield()
        }

        taskDeleteS3.cancel()
        try await taskDeleteS3.value

        await gate.release()
        _ = try await taskToS3.value

        let followUpResult = try await harness.manager.switchToStage(s2)
        guard case .switched = followUpResult else {
            Issue.record("Expected follow-up switch to s2 to restore destination windows, got \(followUpResult)")
            return
        }
        #expect(harness.manager.activeStageID == s2)
        #expect(harness.skyLight.snapshot().windowSpaces[w2.windowID] == [1])
        #expect(harness.skyLight.snapshot().windowSpaces[w3.windowID] == [1])
        let pendingIDs = Set(try harness.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!pendingIDs.contains(w2.windowID))
        #expect(!pendingIDs.contains(w3.windowID))
    }

    @Test("Coalesced active-stage delete whose superseder fails restore keeps destination restorable (N7)")
    @MainActor
    func deleteActiveStageCoalescedThenSupersederFailsRestoresDestinationOnFollowUpSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1721, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 1722, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 1723, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w4 = M2StageTestFixtures.makeTrackedWindow(id: 1724, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let displaySpaces = [
            ManagedDisplaySpacesSnapshot(
                displayIdentifier: monitor.fingerprint.displayUUID,
                currentSpaceID: 1,
                spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
            )
        ]
        let skyLight = FakeSkyLightBridge(capabilities: .full, managedDisplays: displaySpaces)
        skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let realStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
        let faultStash = FaultInjectingWindowStash(underlying: realStash)
        let ax = FakeWindowFrameApplier()
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: faultStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: FakeWindowTracker(windows: [w1, w2, w3, w4], focusedWindowID: w1.windowID),
            windowAccessibility: ax,
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        let s2 = try await manager.createStage(name: "S2", switchToNewStage: false).id
        let s3 = try await manager.createStage(name: "S3", switchToNewStage: false).id
        let s4 = try await manager.createStage(name: "S4", switchToNewStage: false).id
        try await manager.moveWindow(w2.windowID, toStageID: s2)
        try await manager.moveWindow(w3.windowID, toStageID: s3)
        try await manager.moveWindow(w4.windowID, toStageID: s4)

        let gate = RaiseWindowGate()
        ax.setOnRaiseWindow { wid in
            await gate.handleRaise(wid)
        }

        await gate.arm(windowID: w3.windowID)
        let taskToS3 = Task { @MainActor in
            try await manager.switchToStage(s3)
        }
        await gate.waitUntilEntered()

        let taskDeleteS3 = Task { @MainActor in
            try await manager.deleteStage(id: s3, moveWindowsTo: s2)
        }
        while !(await manager.hasPendingSwitch()) {
            await Task.yield()
        }

        faultStash.setRestoreError(InjectedFaultError.restoreFailed, oneShot: true)
        let taskS4 = Task { @MainActor in
            try await manager.switchToStage(s4)
        }
        try await taskDeleteS3.value

        await gate.release()
        _ = try await taskToS3.value
        await #expect(throws: InjectedFaultError.restoreFailed) {
            try await taskS4.value
        }

        let followUpResult = try await manager.switchToStage(s2)
        guard case .switched = followUpResult else {
            Issue.record("Expected follow-up switch to s2 to restore destination windows, got \(followUpResult)")
            return
        }
        #expect(manager.activeStageID == s2)
        #expect(skyLight.snapshot().windowSpaces[w2.windowID] == [1])
        #expect(skyLight.snapshot().windowSpaces[w3.windowID] == [1])
        let pendingIDs = Set(try stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(!pendingIDs.contains(w2.windowID))
        #expect(!pendingIDs.contains(w3.windowID))
        #expect(pendingIDs.contains(w4.windowID))
    }

    @Test("Superseding switch running before active-stage delete resumes stashes transferred windows (E2-S4BeforeDeleteResumes)")
    @MainActor
    func deleteActiveStageSupersederBeforeResumeStashesTransferredWindows() async throws {
        for round in 0..<25 {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }

            let monitor = M2StageTestFixtures.makeMonitor()
            let baseID = UInt32(1800 + round * 10)
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: baseID + 1, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
            let w2 = M2StageTestFixtures.makeTrackedWindow(id: baseID + 2, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            let w3 = M2StageTestFixtures.makeTrackedWindow(id: baseID + 3, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            let w4 = M2StageTestFixtures.makeTrackedWindow(id: baseID + 4, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

            let harness = M2StageTestFixtures.makeStageHarness(
                tempDir: dir,
                monitors: [monitor],
                initialWindows: [w1, w2, w3, w4],
                focusedWindowID: w1.windowID
            )
            try await harness.manager.bootstrap()

            let s1 = harness.manager.stages[0].id
            let s2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
            let s3 = try await harness.manager.createStage(name: "S3", switchToNewStage: false).id
            let s4 = try await harness.manager.createStage(name: "S4", switchToNewStage: false).id
            try await harness.manager.moveWindow(w2.windowID, toStageID: s2)
            try await harness.manager.moveWindow(w3.windowID, toStageID: s3)
            try await harness.manager.moveWindow(w4.windowID, toStageID: s4)

            let gate = RaiseWindowGate()
            harness.windowAccessibility.setOnRaiseWindow { wid in
                await gate.handleRaise(wid)
            }

            await gate.arm(windowID: w3.windowID)
            let taskToS3 = Task { @MainActor in
                try await harness.manager.switchToStage(s3)
            }
            await gate.waitUntilEntered()

            let tDel = Task(priority: .background) { @MainActor in
                try await harness.manager.deleteStage(id: s3, moveWindowsTo: s2)
            }
            while !(await harness.manager.hasPendingSwitch()) {
                await Task.yield()
            }

            let tS4 = Task(priority: .userInitiated) { @MainActor in
                try await harness.manager.switchToStage(s4)
            }
            let releaseTask = Task(priority: .userInitiated) {
                await gate.release()
            }

            await releaseTask.value
            _ = try await taskToS3.value
            let s4Result = try await tS4.value
            try await tDel.value

            guard case .switched = s4Result else {
                Issue.record("Round \(round): expected s4 switch to succeed, got \(s4Result)")
                return
            }

            #expect(harness.manager.activeStageID == s4)
            #expect(harness.manager.stage(for: s3) == nil)
            #expect(harness.skyLight.snapshot().windowSpaces[w3.windowID] != [1])
            #expect(harness.skyLight.snapshot().windowSpaces[w4.windowID] == [1])
            let pendingIDs = Set(try harness.stashJournal.pendingRescueEntries().map(\.windowID))
            #expect(pendingIDs.isSuperset(of: [w1.windowID, w2.windowID, w3.windowID]))
            #expect(!pendingIDs.contains(w4.windowID))

            // Follow-up switch to s1 must keep w3 stashed, and switch to s2 must restore both w2 and w3.
            _ = try await harness.manager.switchToStage(s1)
            #expect(harness.skyLight.snapshot().windowSpaces[w3.windowID] != [1])
            _ = try await harness.manager.switchToStage(s2)
            #expect(harness.skyLight.snapshot().windowSpaces[w2.windowID] == [1])
            #expect(harness.skyLight.snapshot().windowSpaces[w3.windowID] == [1])
        }
    }
}
