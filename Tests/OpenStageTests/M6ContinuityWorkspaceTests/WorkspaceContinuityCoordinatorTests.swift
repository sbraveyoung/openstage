@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M6 WorkspaceContinuityCoordinator & WakeRestoreUndoTransaction")
struct WorkspaceContinuityCoordinatorTests {
    @MainActor
    @Test("Pre-sleep persists workspace-checkpoint.json and wake restores window frames + handles corrupt checkpoint quarantine")
    func preSleepCheckpointAndWakeRestore() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-wake")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let originalFrame = CGRect(x: 120, y: 80, width: 700, height: 500)
        let win1 = M6ContinuityFixtures.makeTrackedWindow(
            id: 11,
            title: "Editor",
            frame: originalFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [win1]
        )
        harness.gate.start()
        harness.coordinator.start()
        defer {
            harness.coordinator.stop()
            harness.gate.stop()
        }

        // Sleep triggers checkpoint write to workspace-checkpoint.json.
        harness.notificationObserver.emit(.willSleep)
        await harness.coordinator.waitForGateTransitions(1)

        #expect(FileManager.default.fileExists(atPath: harness.paths.workspaceCheckpointURL.path))
        let persisted = try harness.durableFile.readMigratableOrQuarantine(
            WorkspaceCheckpointRecord.self,
            from: harness.paths.workspaceCheckpointURL
        )
        #expect(persisted?.reason == .preSleep)
        #expect(persisted?.stages.first?.windows.first?.lastKnownFrame == PersistedRect(originalFrame))

        // Simulate macOS scrambling window position after wake.
        let scrambled = M6ContinuityFixtures.makeTrackedWindow(
            id: 11,
            title: "Editor",
            frame: CGRect(x: 10, y: 30, width: 400, height: 300),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([scrambled])

        // Wake & settle triggers restoration back to originalFrame.
        harness.notificationObserver.emit(.didWake)
        await harness.sleepController.waitUntilSleepCount(1)
        harness.clock.advance(by: 0.8)
        harness.sleepController.resumeNext()
        await harness.gate.waitForSettleTask()
        await harness.coordinator.waitForGateTransitions(3)

        #expect(harness.coordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.coordinator.lastRestoreSummary?.restoredWindowCount == 1)
        #expect(harness.frameApplier.operations.contains(.applyFrame(WindowID(11), originalFrame, false)))

        // Corrupt checkpoint file gets quarantined cleanly without throwing.
        try Data("{not valid json".utf8).write(to: harness.paths.workspaceCheckpointURL)
        let loadOutcome = try harness.coordinator.loadCheckpoint()
        if case let .quarantined(quarantineURL, _) = loadOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        } else {
            Issue.record("Expected corrupt checkpoint to be quarantined")
        }
    }

    @MainActor
    @Test("Red Line 4 defers wake restore during Mission Control / fullscreen transition and resumes when exposure ends")
    func redLine4DefersWakeRestoreAndExcludedWindowsSkipped() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-rl4")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let normalFrame = CGRect(x: 100, y: 100, width: 640, height: 480)
        let normalWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 21,
            title: "Normal",
            frame: normalFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let fullscreenWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 22,
            title: "FullscreenApp",
            frame: primary.frame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFullscreen: true
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [normalWin, fullscreenWin]
        )
        harness.eligibility.setDisposition(.exclude, for: fullscreenWin.windowID)
        harness.coordinator.start()
        defer { harness.coordinator.stop() }

        let checkpoint = try harness.coordinator.captureCheckpoint(reason: .manual)

        // Activate Mission Control exposure (Red Line 4).
        harness.desktopExposure.setActiveState(.missionControl)
        let deferred = try await harness.coordinator.restoreFromCheckpoint(checkpoint, reason: .preSleep)
        #expect(deferred.status == .deferred)
        #expect(harness.frameApplier.operations.isEmpty)
        #expect(harness.coordinator.pendingDeferredRestoreReason == .preSleep)

        // Ending Mission Control automatically resumes deferred restore while skipping fullscreenWin.
        harness.desktopExposure.setActiveState(.none)
        await harness.coordinator.waitForPendingTasks()
        await Task.yield()

        let summary = harness.coordinator.lastRestoreSummary
        #expect(summary?.status == .restored)
        #expect(summary?.restoredWindowCount == 1)
        #expect(summary?.skippedExcludedWindowIDs == [fullscreenWin.windowID])
        #expect(harness.frameApplier.operations.contains(.applyFrame(normalWin.windowID, normalFrame, false)))
        #expect(!harness.frameApplier.operations.contains(where: {
            if case .applyFrame(fullscreenWin.windowID, _, _) = $0 { return true }
            return false
        }))
    }

    @MainActor
    @Test("Multi-display disconnect -> hold -> reconnect -> reclaim -> WakeRestoreUndoTransaction rollback & idempotency")
    func multiDisplayDisconnectReconnectAndUndo() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-undo")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let external = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-2",
            hardwareSerial: "SN-2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )

        let extOriginalFrame = CGRect(x: 1500, y: 80, width: 900, height: 600)
        let extWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 31,
            title: "ExternalWindow",
            frame: extOriginalFrame,
            displayStableKey: external.stableKey,
            displayID: external.displayID
        )

        let stage1 = Stage(
            id: StageID(),
            name: "ExtStage",
            windows: [extWin.windowID],
            windowRecords: [extWin.windowID: Stage.identityRecord(from: extWin)],
            primaryDisplayKey: external.stableKey
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary, external],
            initialWindows: [extWin],
            stages: [stage1],
            activeStageID: stage1.id
        )

        // 1. Disconnect external monitor -> window relocated to primary & original frame held in DisplayHoldingStage.
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary], events: [.disconnected(external)])
        )
        #expect(harness.holdingStage.entries.count == 1)
        #expect(!harness.frameApplier.operations.isEmpty)

        // Update tracked window frame to reflect its temporary position on primary.
        let tempFrameOnPrimary = CGRect(x: 60, y: 60, width: 600, height: 400)
        let relocatedWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 31,
            title: "ExternalWindow",
            frame: tempFrameOnPrimary,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([relocatedWin])
        harness.frameApplier.clear()

        // 2. Reconnect external monitor -> reclaims from holdingStage and restores extOriginalFrame.
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary, external], events: [.connected(external)])
        )
        #expect(harness.holdingStage.isEmpty)
        #expect(harness.coordinator.lastRestoreSummary?.reclaimedDisplayKeys == [external.stableKey])
        #expect(harness.frameApplier.operations.contains(.applyFrame(extWin.windowID, extOriginalFrame, false)))

        // 3. Red Line 4 gate blocks undo rollback during active desktop exposure.
        harness.frameApplier.clear()
        harness.desktopExposure.setActiveState(.showDesktop)
        let deferredRollback = try await harness.coordinator.undoLastRestore()
        #expect(deferredRollback?.deferredForRedLine4 == true)
        #expect(harness.frameApplier.operations.isEmpty)

        // 4. Clearing exposure allows undo rollback to revert to tempFrameOnPrimary and restore holding entries.
        harness.desktopExposure.setActiveState(.none)
        let rollback = try await harness.coordinator.undoLastRestore()
        #expect(rollback?.deferredForRedLine4 == false)
        #expect(rollback?.wasAlreadyRolledBack == false)
        #expect(rollback?.restoredFrameCount == 1)
        #expect(harness.frameApplier.operations.contains(.applyFrame(extWin.windowID, tempFrameOnPrimary, false)))
        #expect(harness.holdingStage.entries.count == 1)

        // 5. Second undo is idempotent.
        let secondRollback = try await harness.coordinator.undoLastRestore()
        #expect(secondRollback?.wasAlreadyRolledBack == true)
        #expect(secondRollback?.restoredFrameCount == 0)
    }

    @MainActor
    @Test("Integration with real StageManager satisfies ContinuityStageCoordinating and switches with .continuity reason")
    func realStageManagerContinuityIntegration() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-real-sm")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let win1Frame = CGRect(x: 100, y: 80, width: 700, height: 500)
        let win1 = M6ContinuityFixtures.makeTrackedWindow(
            id: 41,
            title: "RealSMWindow",
            frame: win1Frame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let smHarness = M2StageTestFixtures.makeStageHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [win1]
        )
        try await smHarness.manager.bootstrap()
        let stage1ID = try #require(smHarness.manager.activeStageID)
        let stage2 = try await smHarness.manager.createStage(name: "Stage 2", switchToNewStage: false)

        let gate = FakeSleepWakeGate()
        let clock = smHarness.clock
        let continuity = WorkspaceContinuityCoordinator(
            paths: smHarness.paths,
            durableFile: DurableFile(useFullFsync: false),
            topologyProvider: smHarness.topologyProvider,
            windowTracker: smHarness.windowTracker,
            stageCoordinator: smHarness.manager,
            stageStore: smHarness.stageStore,
            frameApplier: smHarness.windowAccessibility,
            desktopExposure: smHarness.desktopExposure,
            nativeSpaceCoordinator: smHarness.nativeSpaceCoordinator,
            eligibility: FakeWindowLayoutEligibility(),
            sleepWakeGate: gate,
            now: { clock.now }
        )

        let checkpoint = try continuity.captureCheckpoint(reason: .preSleep)
        _ = try await smHarness.manager.switchToStage(stage2.id, reason: .userAction)
        #expect(smHarness.manager.activeStageID == stage2.id)

        let summary = try await continuity.restoreFromCheckpoint(checkpoint, reason: .preSleep)
        #expect(summary.status == .restored)
        #expect(summary.switchedToStageID == stage1ID)
        #expect(smHarness.manager.activeStageID == stage1ID)
    }

    @MainActor
    @Test("Plain screenLocked -> screenUnlocked without prior sleep performs zero checkpoint restores")
    func plainScreenLockUnlockPerformsZeroRestores() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-plain-lock")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let initialFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let win1 = M6ContinuityFixtures.makeTrackedWindow(
            id: 51,
            title: "MainWin",
            frame: initialFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [win1]
        )
        harness.gate.start()
        harness.coordinator.start()
        defer {
            harness.coordinator.stop()
            harness.gate.stop()
        }

        // Capture a manual checkpoint, then move the window as the user works.
        _ = try harness.coordinator.captureCheckpoint(reason: .manual)
        let movedWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 51,
            title: "MainWin",
            frame: CGRect(x: 400, y: 200, width: 800, height: 500),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([movedWin])

        // Plain lock -> unlock (no willSleep/didWake).
        harness.notificationObserver.emit(.screenLocked)
        await harness.coordinator.waitForGateTransitions(1)
        harness.notificationObserver.emit(.screenUnlocked)
        await harness.coordinator.waitForGateTransitions(2)

        #expect(harness.frameApplier.operations.isEmpty)
        #expect(harness.coordinator.lastRestoreSummary == nil)
    }

    @MainActor
    @Test("Disconnect -> screenLocked -> reconnect -> screenUnlocked resumes deferred reclaim cleanly")
    func deferredTopologyReclaimResumesOnScreenUnlock() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-continuity-lock-reclaim")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-PRI",
            hardwareSerial: "SN-PRI",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let external = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-EXT",
            hardwareSerial: "SN-EXT",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )

        let extFrame = CGRect(x: 1600, y: 120, width: 900, height: 600)
        let extWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 61,
            title: "ExtTerm",
            frame: extFrame,
            displayStableKey: external.stableKey,
            displayID: external.displayID
        )
        let stage1 = Stage(
            id: StageID(),
            name: "ExtStage",
            windows: [extWin.windowID],
            windowRecords: [extWin.windowID: Stage.identityRecord(from: extWin)],
            primaryDisplayKey: external.stableKey
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary, external],
            initialWindows: [extWin],
            stages: [stage1],
            activeStageID: stage1.id
        )
        harness.gate.start()
        harness.coordinator.start()
        defer {
            harness.coordinator.stop()
            harness.gate.stop()
        }

        // 1. Disconnect external monitor -> window held & temporarily moved to primary.
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary], events: [.disconnected(external)])
        )
        #expect(harness.holdingStage.entries.count == 1)

        let relocatedWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 61,
            title: "ExtTerm",
            frame: CGRect(x: 60, y: 60, width: 600, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([relocatedWin])
        harness.frameApplier.clear()

        // 2. Screen locks before external reconnects.
        harness.notificationObserver.emit(.screenLocked)
        await harness.coordinator.waitForGateTransitions(1)
        #expect(harness.gate.isRelayoutGated)

        // 3. Reconnect while locked -> reclaimed entry is deferred, zero frame mutations while locked.
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary, external], events: [.connected(external)])
        )
        #expect(harness.holdingStage.isEmpty)
        #expect(harness.coordinator.pendingDeferredRestoreReason == .topologyChange)
        #expect(harness.coordinator.lastRestoreSummary?.status == .deferred)
        #expect(harness.frameApplier.operations.isEmpty)

        // 4. Screen unlocks -> automatically resumes pendingReclaimedEntries via resumeDeferredRestoreIfReady().
        harness.notificationObserver.emit(.screenUnlocked)
        await harness.coordinator.waitForGateTransitions(2)

        #expect(harness.coordinator.pendingDeferredRestoreReason == nil)
        #expect(harness.coordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.coordinator.lastRestoreSummary?.reason == .topologyChange)
        #expect(harness.coordinator.lastRestoreSummary?.reclaimedDisplayKeys == [external.stableKey])
        #expect(harness.frameApplier.operations.contains(.applyFrame(extWin.windowID, extFrame, false)))
    }

    @Test("ContinuityTopologyResolver matches live windows case-insensitively by bundleIdentifier")
    func caseInsensitiveBundleIDMatchingInContinuity() {
        let resolver = ContinuityTopologyResolver()
        let live = M6ContinuityFixtures.makeTrackedWindow(
            id: 902,
            pid: 500,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Shell",
            frame: CGRect(x: 100, y: 100, width: 800, height: 600)
        )
        let record = WindowIdentityRecord(
            windowID: WindowID(901),
            pid: 499,
            bundleIdentifier: "COM.APPLE.TERMINAL",
            appName: "Terminal",
            title: "Shell",
            lastKnownFrame: PersistedRect(x: 100, y: 100, width: 800, height: 600)
        )

        let matched = resolver.matchLiveWindow(for: record, among: [live], alreadyMatched: [])
        #expect(matched?.windowID == live.windowID)
    }
}
