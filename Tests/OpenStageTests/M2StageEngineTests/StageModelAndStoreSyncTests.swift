@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M2Core Stage Model & Store Sync")
struct StageModelAndStoreSyncTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2StageModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Stage roundtrips with StageSnapshotRecord and normalizes back-to-front Z-order")
    func stageRoundtripAndZOrderNormalization() {
        let stageID = StageID()
        let w1 = WindowID(101)
        let w2 = WindowID(102)
        let w3 = WindowID(103)
        let rec1 = WindowIdentityRecord(windowID: w1, pid: 10, bundleIdentifier: "com.apple.Terminal", displayKey: "DISP-A")
        let rec2 = WindowIdentityRecord(windowID: w2, pid: 11, bundleIdentifier: "com.apple.Safari", displayKey: "DISP-A")

        let snapshot = StageSnapshotRecord(
            id: stageID,
            name: "Coding",
            mode: .bentoBox,
            orderIndex: 2,
            isPinned: true,
            primaryDisplayKey: "DISP-A",
            windowIDs: [w1, w2, w1, w3],
            windows: [rec1, rec2],
            focusedWindowID: nil,
            zOrderWindowIDs: [w2, w1, WindowID(999)],
            nativeSpaceID: 42
        )

        var stage = Stage(from: snapshot)
        #expect(stage.windows == [w1, w2, w3])
        // Missing window w3 is placed behind known Z-order [w2, w1] (back-to-front).
        #expect(stage.zOrderWindowIDs == [w3, w2, w1])
        #expect(stage.focusedWindowID == w1)
        #expect(stage.focusedWindowByDisplay["DISP-A"] == w1)

        stage.recordFocus(w2, displayKey: "DISP-A")
        #expect(stage.zOrderWindowIDs == [w3, w1, w2])
        #expect(stage.focusedWindowID == w2)

        let restoration = stage.restorationZOrderBackToFront(forActiveDisplayKey: "DISP-A")
        #expect(restoration.ordered == [w3, w1, w2])
        #expect(restoration.focused == w2)

        // Removing frontmost w2 falls back to new frontmost (.last) = w1.
        let removed = stage.removeWindow(w2)
        #expect(removed)
        #expect(stage.zOrderWindowIDs == [w3, w1])
        #expect(stage.focusedWindowID == w1)

        let roundtripped = stage.toSnapshotRecord()
        #expect(roundtripped.id == stageID)
        #expect(roundtripped.windowIDs == [w1, w3])
        #expect(roundtripped.zOrderWindowIDs == [w3, w1])
        #expect(roundtripped.focusedWindowID == w1)
        #expect(roundtripped.windows.count == 2)
    }

    @Test("StageManager bootstrap creates default stage on empty store and reconciles initial windows")
    @MainActor
    func bootstrapEmptyStoreCreatesDefaultStage() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 201,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )

        try await harness.manager.bootstrap()

        #expect(harness.manager.isBootstrapped)
        #expect(harness.manager.stages.count == 1)
        #expect(harness.manager.stages[0].name == "Stage 1")
        #expect(harness.manager.activeStageID == harness.manager.stages[0].id)
        #expect(harness.manager.stages[0].windows == [w1.windowID])
        #expect(harness.manager.stages[0].focusedWindowID == w1.windowID)

        let persisted = harness.stageStore.currentSnapshot()
        #expect(persisted.stages.count == 1)
        #expect(persisted.activeStageID == harness.manager.activeStageID)
        #expect(persisted.stages[0].windowIDs == [w1.windowID])
    }

    @Test("StageManager bootstrap rescues pending stashed windows belonging to active Stage")
    @MainActor
    func bootstrapRescuesPendingActiveStageWindows() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let paths = AppSupportPaths(rootURL: dir)
        let preStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        _ = try preStore.load()
        let stageID = StageID()
        let w1 = WindowID(301)
        _ = try preStore.createStage(id: stageID, name: "Recovered", mode: .native, primaryDisplayKey: monitor.stableKey)
        try preStore.assignWindow(
            WindowIdentityRecord(windowID: w1, pid: 77, bundleIdentifier: "com.apple.Notes", displayKey: monitor.stableKey),
            toStageID: stageID
        )
        try preStore.setActiveStage(id: stageID)

        let preJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try preJournal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: w1,
                    pid: 77,
                    bundleIdentifier: "com.apple.Notes",
                    stageID: stageID,
                    stashMethod: .privateSpace,
                    stashSpaceID: 9001,
                    originalSpaceID: 1,
                    displayUUID: monitor.fingerprint.displayUUID,
                    originalAlpha: 1.0
                )
            ],
            stashSpaceID: 9001,
            method: .privateSpace
        )

        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        harness.skyLight.configure { state in
            state.privateSpaces.insert(9001)
            state.windowSpaces[w1] = [9001]
        }

        try await harness.manager.bootstrap()

        #expect(harness.manager.activeStageID == stageID)
        #expect(harness.skyLight.snapshot().windowSpaces[w1] == [1])
        #expect(try harness.stashJournal.pendingRescueEntries().isEmpty)
    }

    @Test("StageManager CRUD enforces validation, reordering, and active-stage deletion fallback")
    @MainActor
    func stageCRUDValidationAndDeletionFallback() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 401, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1]
        )

        try await harness.manager.bootstrap()
        let s1 = harness.manager.stages[0].id

        // Cannot delete last remaining stage.
        await #expect(throws: StageManagerError.cannotDeleteLastStage) {
            try await harness.manager.deleteStage(id: s1)
        }

        // Invalid rename rejected.
        #expect(throws: StageManagerError.invalidStageName) {
            try harness.manager.renameStage(id: s1, name: "   ")
        }

        let s2Stage = try await harness.manager.createStage(name: "Design", mode: .tabbedLayout, switchToNewStage: false)
        let s2 = s2Stage.id
        try harness.manager.renameStage(id: s1, name: "Engineering")
        try harness.manager.setStageMode(id: s1, mode: .bentoBox)
        try harness.manager.reorderStages([s2, s1])

        #expect(harness.manager.stages.map(\.id) == [s2, s1])
        #expect(harness.manager.stage(for: s1)?.name == "Engineering")
        #expect(harness.manager.stage(for: s1)?.mode == .bentoBox)

        // Delete currently active stage s1 -> window w1 moves to s2 and s2 becomes active.
        try await harness.manager.deleteStage(id: s1, moveWindowsTo: s2)
        #expect(harness.manager.stages.map(\.id) == [s2])
        #expect(harness.manager.activeStageID == s2)
        #expect(harness.manager.stage(for: s2)?.windows == [w1.windowID])
        #expect(harness.stageStore.currentSnapshot().activeStageID == s2)
    }

    @Test("Multi-display focus memory reconstructs across StageStore reload (P2C)")
    @MainActor
    func multiDisplayFocusReconstructionAcrossStageStoreReload() async throws {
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
        let wA1 = M2StageTestFixtures.makeTrackedWindow(
            id: 451,
            frame: CGRect(x: 50, y: 50, width: 600, height: 400),
            displayStableKey: monA.stableKey,
            displayID: monA.displayID
        )
        let wA2 = M2StageTestFixtures.makeTrackedWindow(
            id: 452,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayStableKey: monA.stableKey,
            displayID: monA.displayID
        )
        let wB = M2StageTestFixtures.makeTrackedWindow(
            id: 453,
            frame: CGRect(x: 1500, y: 100, width: 700, height: 500),
            displayStableKey: monB.stableKey,
            displayID: monB.displayID
        )

        let harness1 = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monA, monB],
            initialWindows: [wA1, wA2, wB]
        )
        try await harness1.manager.bootstrap()
        let stageID = harness1.manager.stages[0].id

        // Focus wA2 on monA, then wB on monB so global focus is wB while monA's last focus is wA2.
        harness1.windowTracker.emit(.focusedWindowChanged(wA2.windowID))
        await harness1.manager.waitForPendingTrackerEvents()
        harness1.windowTracker.emit(.focusedWindowChanged(wB.windowID))
        await harness1.manager.waitForPendingTrackerEvents()

        let harness2 = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monA, monB],
            initialWindows: [wA1, wA2, wB]
        )
        try await harness2.manager.bootstrap()

        guard let reloadedStage = harness2.manager.stage(for: stageID) else {
            Issue.record("Expected reloaded stage \(stageID)")
            return
        }
        #expect(reloadedStage.focusedWindowID == wB.windowID)
        #expect(reloadedStage.focusedWindowByDisplay[monA.stableKey] == wA2.windowID)
        #expect(reloadedStage.focusedWindowByDisplay[monB.stableKey] == wB.windowID)
        #expect(reloadedStage.restorationZOrderBackToFront(forActiveDisplayKey: monA.stableKey).focused == wA2.windowID)
        #expect(reloadedStage.restorationZOrderBackToFront(forActiveDisplayKey: monB.stableKey).focused == wB.windowID)
    }
}
