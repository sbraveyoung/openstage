import AppKit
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

@Suite("Tier 5 Adversarial Sweep Unit Regressions (Groups 1-5)", .serialized)
struct Tier5AdversarialSweepUnitTests {

    // MARK: - Group 1: Stage Isolation, Shared-Window Membership & inStageID Persistence

    @Test("T5-SWEEP-G1-01: StageStoreJournal.updateWindowFrame resolves display-matched stage before unrelated global activeStageID, and explicit inStageID isolates edits (S3-BUG-02)")
    func stageStoreJournalResolvesDisplayScopedActiveStage() throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-sweep-g1-01")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let paths = AppSupportPaths(rootURL: tempDir)
        let store = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let s1 = StageID()
        let s2 = StageID()
        let d1Key = "display:D1"
        let d2Key = "display:D2"
        let wid = WindowID(7101)
        let f1 = PersistedRect(x: 10, y: 20, width: 600, height: 400)
        let f2 = PersistedRect(x: 1600, y: 40, width: 800, height: 600)
        let f2Updated = PersistedRect(x: 1700, y: 80, width: 900, height: 650)
        let f1Updated = PersistedRect(x: 30, y: 50, width: 620, height: 420)

        let recS1 = WindowIdentityRecord(windowID: wid, pid: 101, bundleIdentifier: "com.test.app", appName: "Test", title: "Doc", displayKey: d1Key, lastKnownFrame: f1)
        let recS2 = WindowIdentityRecord(windowID: wid, pid: 101, bundleIdentifier: "com.test.app", appName: "Test", title: "Doc", displayKey: d2Key, lastKnownFrame: f2)

        _ = try store.createStage(id: s1, name: "S1", mode: .native, primaryDisplayKey: d1Key)
        _ = try store.createStage(id: s2, name: "S2", mode: .native, primaryDisplayKey: d2Key)
        try store.assignWindow(recS1, toStageID: s1)
        try store.shareWindow(recS2, toStageID: s2)
        try store.updateWindowFrame(windowID: wid, inStageID: s2, frame: f2, displayKey: d2Key)
        try store.setActiveStage(id: s1)

        // With global activeStageID == s1, implicit displayKey == d2Key must update s2 (NOT s1)
        try store.updateWindowFrame(windowID: wid, frame: f2Updated, displayKey: d2Key)
        let afterImplicit = store.currentSnapshot()
        #expect(afterImplicit.stages.first(where: { $0.id == s1 })?.windows.first(where: { $0.windowID == wid })?.lastKnownFrame == f1)
        #expect(afterImplicit.stages.first(where: { $0.id == s2 })?.windows.first(where: { $0.windowID == wid })?.lastKnownFrame == f2Updated)

        // Explicit inStageID == s1 while leaving s2 untouched
        try store.updateWindowFrame(windowID: wid, inStageID: s1, frame: f1Updated, displayKey: d1Key)
        let afterExplicit = store.currentSnapshot()
        #expect(afterExplicit.stages.first(where: { $0.id == s1 })?.windows.first(where: { $0.windowID == wid })?.lastKnownFrame == f1Updated)
        #expect(afterExplicit.stages.first(where: { $0.id == s2 })?.windows.first(where: { $0.windowID == wid })?.lastKnownFrame == f2Updated)
    }

    @Test("T5-SWEEP-G1-02: Continuity reconnect reclaim updates inactive stage records via inStageID without touching live AX (S3-BUG-08, S3-BUG-02)")
    @MainActor
    func continuityApplyReclaimedEntriesIsolatesInactiveStage() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-sweep-g1-02")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let d1 = M6ContinuityFixtures.makeMonitor(displayID: 1, displayUUID: "D1", hardwareSerial: "S1", index: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let d2 = M6ContinuityFixtures.makeMonitor(displayID: 2, displayUUID: "D2", hardwareSerial: "S2", index: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let wActive = M6ContinuityFixtures.makeTrackedWindow(id: 7201, title: "Active", frame: CGRect(x: 50, y: 50, width: 700, height: 500), displayStableKey: d1.stableKey, displayID: 1)
        let wInactiveD2Frame = CGRect(x: 1520, y: 120, width: 700, height: 500)
        let wInactive = M6ContinuityFixtures.makeTrackedWindow(id: 7202, title: "Inactive", frame: wInactiveD2Frame, displayStableKey: d2.stableKey, displayID: 2)

        let s1 = Stage(id: StageID(), name: "ActiveStage", windows: [wActive.windowID], windowRecords: [wActive.windowID: Stage.identityRecord(from: wActive)], primaryDisplayKey: d1.stableKey)
        let s2 = Stage(id: StageID(), name: "InactiveStage", windows: [wInactive.windowID], windowRecords: [wInactive.windowID: Stage.identityRecord(from: wInactive)], primaryDisplayKey: d2.stableKey)

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [d1, d2],
            initialWindows: [wActive, wInactive],
            stages: [s1, s2],
            activeStageID: s1.id
        )

        // Disconnect D2 -> holds inactive stage window on D2; mark stashed then reconnect D2 while s1 remains active
        await harness.coordinator.handleTopologyChange(DisplayTopologyChange(monitors: [d1], events: [.disconnected(d2)]))
        harness.stageCoordinator.stashedWindowIDs.insert(wInactive.windowID)
        let opsBeforeReconnect = harness.frameApplier.operations.count

        await harness.coordinator.handleTopologyChange(DisplayTopologyChange(monitors: [d1, d2], events: [.connected(d2)]))

        // Must NOT apply live AX frame mutations for inactive stage s2 window
        let touchedInactiveAX = harness.frameApplier.operations.dropFirst(opsBeforeReconnect).contains { op in
            if case let .applyFrame(wid, _, _) = op { return wid == wInactive.windowID }
            return false
        }
        #expect(touchedInactiveAX == false)

        let s2Record = harness.stageCoordinator.stage(for: s2.id)?.windowRecords[wInactive.windowID]
        #expect(s2Record?.displayKey == d2.stableKey)
        #expect(s2Record?.lastKnownFrame == PersistedRect(wInactiveD2Frame))
        let persistedS2 = harness.stageStore.currentSnapshot().stages.first(where: { $0.id == s2.id })?.windows.first(where: { $0.windowID == wInactive.windowID })
        #expect(persistedS2?.displayKey == d2.stableKey)
    }

    // MARK: - Group 2: StageManager Unhide, Multi-Display Isolation & Corner Parking

    @Test("T5-SWEEP-G2-01: LiveWindowFrameParker selects outer display bottom-right corner so parked window does not spill onto adjacent display (S4-BUG-01)")
    func liveWindowFrameParkerSelectsSafeNonSpillingDisplay() throws {
        let axClient = FakeAXClient()
        axClient.setTrusted(true)
        let wid = WindowID(7401)
        let pid: pid_t = 401
        let sourceFrame = CGRect(x: 100, y: 100, width: 900, height: 600)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Wide", frame: sourceFrame)
        ], for: pid)

        let dLeft = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let dRight = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { _ in pid },
            frameLookup: { _ in sourceFrame },
            displaysProvider: { [dLeft, dRight] }
        )
        parker.setSynchronousRestoreMode(true)
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: PersistedRect(sourceFrame), avoidAdjacentDisplaySpill: true) == true)

        let parkedFrame = try axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame ?? .zero
        // Must NOT spill into dLeft (must park on outer-most dRight bottom-right corner)
        #expect(parkedFrame.origin.x >= dRight.maxX - 4)
        #expect(parkedFrame.origin.y >= dRight.maxY - 4)
        #expect(!dLeft.intersects(parkedFrame))
    }

    @Test("T5-SWEEP-G2-02: handleDisconnectedMonitors holds shared/relocated window whose active record.displayKey is on disconnected display (S3-BUG-07)")
    @MainActor
    func continuityDisconnectIncludesWindowWhoseActiveRecordDisplayMatchesDisconnectedMonitor() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "t5-sweep-g2-02")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let d1 = M6ContinuityFixtures.makeMonitor(displayID: 1, displayUUID: "D1-UUID", hardwareSerial: "D1-SER", index: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let d2 = M6ContinuityFixtures.makeMonitor(displayID: 2, displayUUID: "D2-UUID", hardwareSerial: "D2-SER", index: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)

        let wOnD2 = M6ContinuityFixtures.makeTrackedWindow(
            id: 7501,
            title: "MovedToD2",
            frame: CGRect(x: 1500, y: 80, width: 700, height: 500),
            displayStableKey: d2.stableKey,
            displayID: d2.displayID
        )
        let stage1 = Stage(
            id: StageID(),
            name: "Main",
            windows: [wOnD2.windowID],
            windowRecords: [wOnD2.windowID: Stage.identityRecord(from: wOnD2)],
            primaryDisplayKey: d1.stableKey
        )
        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [d1, d2],
            initialWindows: [wOnD2],
            stages: [stage1],
            activeStageID: stage1.id
        )

        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [d1], events: [.disconnected(d2)])
        )

        let heldIDs = Set((harness.holdingStage.entry(forDisplayKey: d2.stableKey)?.activeHeldWindows ?? []).map(\.record.windowID))
        #expect(heldIDs.contains(wOnD2.windowID))
    }

    // MARK: - Group 4: WindowBehaviorRules, NativeTabGroupController & NativeTabGroupStripOverlay

    @Test("T5-SWEEP-G4-01: WindowBehaviorRules(.automatic) clears tileIgnoredWindowIDs; NativeTabGroupController addWindow/mergeGroups/restoreGroups preserve splits and active tab (S3-BUG-15, S3-BUG-16, S1-BUG-02)")
    @MainActor
    func rulesAutomaticAndNativeTabGroupControllerContracts() throws {
        let rules = WindowBehaviorRules()
        let wid = WindowID(7601)
        let candidate = WindowLayoutCandidate(windowID: wid, pid: 601, bundleIdentifier: "com.test.rule", appName: "Rule", title: "Doc")
        rules.setWindowTileIgnored(true, windowID: wid)
        #expect(rules.inspectBehavior(for: candidate, stageMode: .bentoBox).disposition == .ignoreTile)
        rules.setWindowBehaviorOverride(.keepFloating, for: wid)
        #expect(rules.inspectBehavior(for: candidate, stageMode: .bentoBox).disposition == .float)

        rules.setWindowBehaviorOverride(.automatic, for: wid)
        #expect(rules.inspectBehavior(for: candidate, stageMode: .bentoBox).disposition == .tile)
        #expect(rules.runtimeWindowBehaviorOverride(for: wid) == nil)

        let controller = NativeTabGroupController()
        let frame = CGRect(x: 40, y: 40, width: 900, height: 600)
        let w1 = WindowID(7611)
        let w2 = WindowID(7612)
        let w3 = WindowID(7613)
        let w4 = WindowID(7614)
        let w5 = WindowID(7615)

        let g1 = try controller.createGroup(windowIDs: [w1, w2], frame: frame, displayStableKey: "d1", activeWindowID: w1)
        // Inserting w3 at index 0 with activate: false must keep w1 active (S3-BUG-16)
        _ = try controller.addWindow(w3, toGroup: g1.id, atIndex: 0, activate: false)
        #expect(controller.group(id: g1.id)?.activeWindowID == w1)
        #expect(controller.group(id: g1.id)?.windowIDs.first == w3)

        // Merge source group carrying splitPairs preserves non-conflicting split pairs (S3-BUG-16)
        let g2 = try controller.createGroup(windowIDs: [w4, w5], frame: frame, displayStableKey: "d1", activeWindowID: w4)
        _ = try controller.openSplitPair(leftWindowID: w4, rightWindowID: w5, inGroup: g2.id, ratio: 0.4)
        let snapshotBeforeMerge = controller.allGroups()

        let merged = try controller.mergeGroups(sourceID: g2.id, into: g1.id, activateMergedFirst: false)
        let hasMergedW4W5Pair = merged.splitPairs.contains { $0.leftWindowID == w4 && $0.rightWindowID == w5 }
        #expect(hasMergedW4W5Pair == true)
        #expect(merged.activeWindowID == w1)

        // restoreGroups restores pre-merge group structure cleanly (S1-BUG-02)
        controller.restoreGroups(scopedToWindowIDs: Set([w1, w2, w3, w4, w5]), from: snapshotBeforeMerge)
        #expect(controller.allGroups().count == 2)
        #expect(controller.group(containing: w4)?.id == g2.id)
    }

    @Test("T5-SWEEP-G4-02: NativeTabGroupStripOverlayController reuses panel and hosting view across repeated sync refreshes (S4-BUG-09)")
    @MainActor
    func nativeTabGroupStripOverlayReusesHostingViews() {
        let controller = NativeTabGroupStripOverlayController(orderPanelsOnScreen: false)
        let gid = UUID()
        let w1 = WindowID(7701)
        let w2 = WindowID(7702)
        let group1 = NativeTabGroup(
            id: gid,
            displayStableKey: "d1",
            frame: CGRect(x: 100, y: 100, width: 500, height: 400),
            windowIDs: [w1, w2],
            activeWindowID: w1
        )
        let group2 = NativeTabGroup(
            id: gid,
            displayStableKey: "d1",
            frame: CGRect(x: 120, y: 110, width: 520, height: 400),
            windowIDs: [w1, w2],
            activeWindowID: w2
        )

        controller.sync(groups: [group1], windowTitles: [w1: "A", w2: "B"], primaryDisplayHeight: 900)
        let firstPanel = controller.activePanels[gid]
        let firstContent = firstPanel?.contentView

        controller.sync(groups: [group2], windowTitles: [w1: "A", w2: "B"], primaryDisplayHeight: 900)
        let secondPanel = controller.activePanels[gid]
        let secondContent = secondPanel?.contentView

        #expect(firstPanel != nil)
        #expect(firstPanel === secondPanel)
        #expect(firstContent != nil)
        #expect(firstContent === secondContent)
        controller.dismiss()
    }

    // MARK: - Group 5: Backup Validation, TCC Target Check & WindowSpaceBridge

    @Test("T5-SWEEP-G5-01: SettingsBackupService validates SnapWheel deadZoneRadius & submenuBandWidth (S3-BUG-01), LiveTCCPermissionChecker probes target bundleID (S4-BUG-02), and WindowSpaceBridge serializes stash space lifecycle (S4-BUG-10)")
    func backupSnapWheelValidationAndTCCAndSpaceBridge() async throws {
        let service = SettingsBackupService(durableFile: DurableFile(useFullFsync: false))

        // 1. S3-BUG-01: out-of-range deadZoneRadius / submenuBandWidth must throw invalidDocument
        var swCfgZeroDead = SnapWheelConfigRecord()
        swCfgZeroDead.deadZoneRadius = 0
        let doc1 = SettingsBackupDocument(appVersion: "0.0.1", snapWheelConfig: swCfgZeroDead)
        #expect(throws: SettingsBackupError.self) {
            _ = try service.validateAndSanitize(doc1)
        }

        var swCfgNegBand = SnapWheelConfigRecord()
        swCfgNegBand.submenuBandWidth = -5
        let doc2 = SettingsBackupDocument(appVersion: "0.0.1", snapWheelConfig: swCfgNegBand)
        #expect(throws: SettingsBackupError.self) {
            _ = try service.validateAndSanitize(doc2)
        }

        // 2. S4-BUG-02: checkAutomation queries exact target bundleIdentifier instead of short-circuiting on Safari
        let probedTargets = OSAllocatedUnfairLock(initialState: [String]())
        let checker = LiveTCCPermissionChecker { targetBundleID, _ in
            probedTargets.withLock { $0.append(targetBundleID) }
            return targetBundleID == "com.apple.Safari" ? .granted : .notDetermined
        }
        let chromeStatus = await checker.checkAutomation(bundleIdentifier: "com.google.Chrome", prompt: false)
        #expect(chromeStatus == .notDetermined)
        #expect(probedTargets.withLock { $0 } == ["com.google.Chrome"])

        // 3. S4-BUG-10: concurrent ensurePrivateStashSpace + destroyPrivateStashSpaceIfOwned
        let fakeBridge = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        await withTaskGroup(of: CGSSpaceID?.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    spaceBridge.ensurePrivateStashSpace()
                }
            }
            var createdIDs: [CGSSpaceID] = []
            for await sid in group {
                if let sid { createdIDs.append(sid) }
            }
            #expect(Set(createdIDs).count == 1)
        }
        #expect(spaceBridge.destroyPrivateStashSpaceIfOwned() == true)
        #expect(spaceBridge.destroyPrivateStashSpaceIfOwned() == false)
    }
}
