@testable import OpenStagePersistence
import CoreGraphics
import Foundation
import Testing

@Suite("M2Base Persistence & StageStore")
struct PersistenceRecordsAndStageStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2BasePersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("All 9 SchemaMigratable v1 records roundtrip cleanly via DurableFile without secrets in JSON")
    func allNineSchemaMigratableRecordsRoundtrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let durable = DurableFile()
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let stageID = StageID()
        let windowID = WindowID(777)
        let fp = DisplayFingerprint(displayUUID: "DISP-1", hardwareSerial: "SN123", vendorID: 1, modelID: 2)
        let rect = PersistedRect(CGRect(x: 10, y: 20, width: 800, height: 600))
        let win = WindowIdentityRecord(
            windowID: windowID,
            pid: 512,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh",
            displayKey: fp.stableKey,
            lastKnownFrame: rect
        )
        let stage = StageSnapshotRecord(
            id: stageID,
            name: "Coding",
            mode: .bentoBox,
            orderIndex: 0,
            isPinned: true,
            primaryDisplayKey: fp.stableKey,
            windows: [win],
            focusedWindowID: windowID,
            zOrderWindowIDs: [windowID],
            updatedAt: fixedDate
        )
        let display = DisplayTopologyRecord(fingerprint: fp, bounds: rect, safeArea: rect, isPrimary: true, nickname: "Main")

        // 1. StageStoreJournalRecord
        let r1 = StageStoreJournalRecord(
            lastCompactedAt: fixedDate,
            nextSequenceNumber: 2,
            snapshot: StageStoreSnapshot(activeStageID: stageID, stages: [stage]),
            entries: [StageJournalEntry(sequence: 1, timestamp: fixedDate, operation: .renameStage(stageID: stageID, name: "Work"))]
        )
        let u1 = dir.appendingPathComponent("1.json")
        try durable.writeAtomically(r1, to: u1)
        #expect(try durable.readMigratableOrQuarantine(StageStoreJournalRecord.self, from: u1) == r1)

        // 2. WindowStashJournalRecord
        let r2 = WindowStashJournalRecord(
            ownerPID: 1234,
            updatedAt: fixedDate,
            stashSpaceID: 9001,
            stashMethod: .privateSpace,
            entries: [
                StashedWindowRecord(
                    windowID: windowID,
                    pid: 512,
                    bundleIdentifier: "com.apple.Terminal",
                    stageID: stageID,
                    stashMethod: .privateSpace,
                    stashSpaceID: 9001,
                    originalSpaceID: 1,
                    displayUUID: "DISP-1",
                    originalFrame: rect,
                    originalAlpha: 0.9,
                    stashedAt: fixedDate
                )
            ]
        )
        let u2 = dir.appendingPathComponent("2.json")
        try durable.writeAtomically(r2, to: u2)
        #expect(try durable.readMigratableOrQuarantine(WindowStashJournalRecord.self, from: u2) == r2)

        // 3. WorkspaceCheckpointRecord
        let r3 = WorkspaceCheckpointRecord(
            capturedAt: fixedDate,
            reason: .preSleep,
            connectedDisplays: [display],
            activeStageID: stageID,
            stages: [stage],
            holdingStages: [
                DisplayHoldingStageRecord(
                    id: StageID(),
                    missingDisplayKey: fp.stableKey,
                    displayFingerprint: fp,
                    stages: [stage],
                    heldAt: fixedDate
                )
            ]
        )
        let u3 = dir.appendingPathComponent("3.json")
        try durable.writeAtomically(r3, to: u3)
        #expect(try durable.readMigratableOrQuarantine(WorkspaceCheckpointRecord.self, from: u3) == r3)

        // 4. SavedSetupRecord
        let r4 = SavedSetupRecord(
            name: "Work Setup",
            createdAt: fixedDate,
            updatedAt: fixedDate,
            displayTopology: [display],
            stages: [
                SavedSetupStageRecord(
                    stageID: stageID,
                    name: "Browsers",
                    mode: .native,
                    displayKey: fp.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Safari",
                            frame: rect,
                            browserTabs: [
                                SavedBrowserTabGroupRecord(
                                    browserBundleID: "com.apple.Safari",
                                    tabs: [SavedBrowserTabRecord(urlString: "https://example.com", title: "Example", isActive: true)]
                                )
                            ]
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .holdInDisplayHoldingStage
        )
        let u4 = dir.appendingPathComponent("4.json")
        try durable.writeAtomically(r4, to: u4)
        #expect(try durable.readMigratableOrQuarantine(SavedSetupRecord.self, from: u4) == r4)

        // 5. TabbedPresetStoreRecord
        let paneID = UUID()
        let r5 = TabbedPresetStoreRecord(
            updatedAt: fixedDate,
            presets: [
                BentoPresetRecord(
                    name: "Split 60/40",
                    isBuiltIn: true,
                    isLockedStructure: true,
                    rootNode: .split(
                        axis: .horizontal,
                        ratio: 0.6,
                        first: .pane(id: paneID, title: "Editor", pinnedBundleIDs: ["com.apple.dt.Xcode"], activeTabIndex: 0),
                        second: .pane(id: UUID(), title: "Term", pinnedBundleIDs: ["com.apple.Terminal"], activeTabIndex: 0)
                    )
                )
            ],
            stagePresetAssignments: [stageID: paneID]
        )
        let u5 = dir.appendingPathComponent("5.json")
        try durable.writeAtomically(r5, to: u5)
        #expect(try durable.readMigratableOrQuarantine(TabbedPresetStoreRecord.self, from: u5) == r5)

        // 6. SnapWheelConfigRecord
        let r6 = SnapWheelConfigRecord(
            updatedAt: fixedDate,
            triggerShortcut: "opt+space",
            sectors: [
                SnapWheelSectorRecord(
                    orderIndex: 0,
                    label: "Left Half",
                    actionIdentifier: "snap.leftHalf",
                    subItems: [SnapWheelSectorRecord(orderIndex: 0, label: "Left Third", actionIdentifier: "snap.leftThird")]
                )
            ]
        )
        let u6 = dir.appendingPathComponent("6.json")
        try durable.writeAtomically(r6, to: u6)
        #expect(try durable.readMigratableOrQuarantine(SnapWheelConfigRecord.self, from: u6) == r6)

        // 7. AppRoutingRulesRecord
        let r7 = AppRoutingRulesRecord(
            updatedAt: fixedDate,
            routingRules: [AppRoutingRuleRecord(bundleIdentifier: "com.apple.Terminal", targetStageID: stageID, preferredMode: .bentoBox)],
            popupBundleIDs: ["com.1password.1password"],
            stageExcludedBundleIDs: ["com.raycast.macos"],
            tileIgnoredBundleIDs: ["com.apple.calculator"],
            floatingBundleIDs: ["com.apple.ActivityMonitor"],
            centeredBundleIDs: ["com.apple.SystemPreferences"]
        )
        let u7 = dir.appendingPathComponent("7.json")
        try durable.writeAtomically(r7, to: u7)
        #expect(try durable.readMigratableOrQuarantine(AppRoutingRulesRecord.self, from: u7) == r7)

        // 8. UserActionsRecord
        let r8 = UserActionsRecord(
            updatedAt: fixedDate,
            actions: [
                UserActionRecord(name: "Open Term", kind: .openApplication, target: "com.apple.Terminal"),
                UserActionRecord(name: "Run Script", kind: .command, target: "/usr/bin/true", arguments: ["--quiet"])
            ]
        )
        let u8 = dir.appendingPathComponent("8.json")
        try durable.writeAtomically(r8, to: u8)
        #expect(try durable.readMigratableOrQuarantine(UserActionsRecord.self, from: u8) == r8)

        // 9. AIPromptsRecord
        let r9 = AIPromptsRecord(
            updatedAt: fixedDate,
            activeProvider: .anthropic,
            endpointURLString: "https://api.anthropic.com/v1/messages",
            modelIdentifier: "claude-sonnet",
            prompts: [AIPromptTemplateRecord(name: "Focus", userPrompt: "Group coding windows", updatedAt: fixedDate)]
        )
        let u9 = dir.appendingPathComponent("9.json")
        try durable.writeAtomically(r9, to: u9)
        let rawAIJson = try String(contentsOf: u9, encoding: .utf8)
        #expect(!rawAIJson.contains("apiKey"))
        #expect(try durable.readMigratableOrQuarantine(AIPromptsRecord.self, from: u9) == r9)
    }

    @Test("SchemaMigratable rejects unsupported legacy/future versions and quarantines corrupt JSON")
    func schemaMigrationAndQuarantine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let durable = DurableFile()
        let legacyURL = dir.appendingPathComponent("legacy.json")
        try Data(#"{"schemaVersion":0}"#.utf8).write(to: legacyURL)

        #expect(throws: SchemaError.legacyVersionRequiresMigration(found: 0, current: 1)) {
            _ = try durable.readMigratableOrQuarantine(StageStoreJournalRecord.self, from: legacyURL)
        }

        let futureURL = dir.appendingPathComponent("future.json")
        try Data(#"{"schemaVersion":99}"#.utf8).write(to: futureURL)
        #expect(throws: SchemaError.unsupportedFutureVersion(found: 99, maxSupported: 1)) {
            _ = try durable.readMigratableOrQuarantine(StageStoreJournalRecord.self, from: futureURL)
        }

        let corruptURL = dir.appendingPathComponent("stage-store.journal.json")
        try Data("{corrupt".utf8).write(to: corruptURL)
        let journal = StageStoreJournal(fileURL: corruptURL, durableFile: durable)
        let loadResult = try journal.loadOrCreate()
        #expect(loadResult.wasQuarantined)
        #expect(loadResult.quarantineURL != nil)
        #expect(loadResult.materializedSnapshot.stages.isEmpty)
    }

    @Test("StageStoreJournal appends deterministically, replays out-of-order entries, and compacts at threshold")
    func stageStoreJournalReplayAndCompaction() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let journalURL = dir.appendingPathComponent("stage-store.journal.json")
        let journal = StageStoreJournal(
            fileURL: journalURL,
            configuration: StageStoreJournalConfiguration(compactionThresholdEntries: 4)
        )

        var record = StageStoreJournalRecord()
        let s1 = StageID()
        let s2 = StageID()
        let w1 = WindowIdentityRecord(windowID: WindowID(10), pid: 100, bundleIdentifier: "com.apple.Safari")

        #expect(try journal.append(.createStage(StageSnapshotRecord(id: s1, name: "One")), to: &record) == false)
        #expect(try journal.append(.createStage(StageSnapshotRecord(id: s2, name: "Two")), to: &record) == false)
        #expect(try journal.append(.assignWindow(window: w1, toStageID: s1, zIndex: 0), to: &record) == false)
        #expect(record.entries.count == 3)
        #expect(record.nextSequenceNumber == 4)

        // 4th entry hits threshold -> triggers automatic compaction.
        #expect(try journal.append(.renameStage(stageID: s1, name: "Renamed One"), to: &record) == true)
        #expect(record.entries.isEmpty)
        #expect(record.snapshot.stages.count == 2)
        #expect(record.snapshot.stages.first(where: { $0.id == s1 })?.name == "Renamed One")
        #expect(record.snapshot.stages.first(where: { $0.id == s1 })?.windowIDs == [WindowID(10)])

        // Verify deterministic out-of-order replay.
        let outOfOrder = [
            StageJournalEntry(sequence: 2, operation: .renameStage(stageID: s2, name: "Final Two")),
            StageJournalEntry(sequence: 1, operation: .renameStage(stageID: s2, name: "Intermediate Two"))
        ]
        let replayed = StageStoreJournal.replay(snapshot: record.snapshot, entries: outOfOrder)
        #expect(replayed.stages.first(where: { $0.id == s2 })?.name == "Final Two")
    }

    @Test("StageStore persists CRUD, window moves, display overrides, validation errors, and reload")
    func stageStoreCRUDAndReload() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = StageStore(paths: paths)
        _ = try store.load()

        let s1 = StageID()
        let s2 = StageID()
        _ = try store.createStage(id: s1, name: "Alpha", mode: .native, primaryDisplayKey: "D1")
        _ = try store.createStage(id: s2, name: "Beta", mode: .bentoBox, primaryDisplayKey: "D1")

        #expect(throws: StageStoreError.duplicateStageID(s1)) {
            _ = try store.createStage(id: s1, name: "Dup")
        }
        let missingID = StageID()
        #expect(throws: StageStoreError.stageNotFound(missingID)) {
            try store.renameStage(id: missingID, name: "Missing")
        }
        #expect(throws: StageStoreError.invalidStageOrder) {
            try store.reorderStages([s1])
        }

        let win = WindowIdentityRecord(windowID: WindowID(42), pid: 99, bundleIdentifier: "com.apple.Notes")
        try store.assignWindow(win, toStageID: s1, zIndex: nil)
        try store.assignWindow(win, toStageID: s2, zIndex: 0) // Moves from s1 -> s2 without duplicate
        try store.updateWindowFrame(windowID: WindowID(42), frame: PersistedRect(x: 1, y: 2, width: 300, height: 400), displayKey: "D2")
        try store.updateFocusAndZOrder(stageID: s2, focusedWindowID: WindowID(42), zOrderWindowIDs: [WindowID(42)])
        try store.setActiveStage(id: s2, previousID: s1)
        try store.reorderStages([s2, s1])
        try store.setDisplayModeOverride(displayKey: "D1", mode: .tabbedLayout)

        // Reload via fresh StageStore instance to verify uncompacted WAL replay on startup.
        let reloadedStore = StageStore(paths: paths)
        let loadResult = try reloadedStore.load()
        #expect(loadResult.replayedEntryCount == 9)

        let snap = reloadedStore.currentSnapshot()
        #expect(snap.activeStageID == s2)
        #expect(snap.previousStageID == s1)
        #expect(snap.stages.map(\.id) == [s2, s1])
        #expect(snap.stages.first(where: { $0.id == s1 })?.windowIDs.isEmpty == true)
        #expect(snap.stages.first(where: { $0.id == s2 })?.windows.first?.lastKnownFrame == PersistedRect(x: 1, y: 2, width: 300, height: 400))
        #expect(snap.displayModeOverrides["D1"] == .tabbedLayout)

        try reloadedStore.removeWindow(windowID: WindowID(42), fromStageID: s2)
        try reloadedStore.deleteStage(id: s1)
        try reloadedStore.compact()
        #expect(reloadedStore.currentJournalRecord().entries.isEmpty)
        #expect(reloadedStore.currentSnapshot().stages.count == 1)
    }

    @Test("StageStore preserves focus on same-stage reassign and supports commitAtomicSnapshot")
    func stageStoreFocusPreservationAndCommitSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = StageStore(paths: paths)
        _ = try store.load()

        let s1 = StageID()
        let w1 = WindowIdentityRecord(windowID: WindowID(11), pid: 1, bundleIdentifier: "com.apple.Terminal")
        let w2 = WindowIdentityRecord(windowID: WindowID(12), pid: 1, bundleIdentifier: "com.apple.Safari")
        _ = try store.createStage(id: s1, name: "Main")
        try store.assignWindow(w1, toStageID: s1)
        try store.assignWindow(w2, toStageID: s1)
        try store.updateFocusAndZOrder(stageID: s1, focusedWindowID: w1.windowID, zOrderWindowIDs: [w1.windowID, w2.windowID])

        // Reassigning w1 within s1 should preserve focusedWindowID == w1.windowID.
        var updatedW1 = w1
        updatedW1.title = "Updated Title"
        try store.assignWindow(updatedW1, toStageID: s1, zIndex: 1)
        #expect(store.stage(id: s1)?.focusedWindowID == w1.windowID)
        #expect(store.stage(id: s1)?.windows.first(where: { $0.windowID == w1.windowID })?.title == "Updated Title")

        let replacement = StageStoreSnapshot(
            activeStageID: s1,
            stages: [StageSnapshotRecord(id: s1, name: "Replaced", mode: .tabbedLayout)]
        )
        try store.commitAtomicSnapshot(replacement)
        #expect(store.currentSnapshot() == replacement)
        #expect(store.currentJournalRecord().entries.isEmpty)
    }

    @Test("WindowStashJournal upserts, partially removes, clears, and quarantines corrupt payload")
    func windowStashJournalLifecycleAndQuarantine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths)
        let w1 = StashedWindowRecord(windowID: WindowID(1), pid: 10, stashMethod: .privateSpace, stashSpaceID: 500, originalAlpha: 0.8)
        let w2 = StashedWindowRecord(windowID: WindowID(2), pid: 11, stashMethod: .privateSpace, stashSpaceID: 500, originalAlpha: 1.0)

        try journal.recordStashedWindows([w1, w2], stashSpaceID: 500, method: .privateSpace)
        #expect(try journal.pendingRescueEntries().map(\.windowID) == [WindowID(1), WindowID(2)])
        #expect(try journal.readJournal()?.stashSpaceID == 500)

        // Partial removal keeps stashSpaceID alive for remaining entry.
        try journal.removeRestoredWindows([WindowID(1)])
        let afterPartial = try journal.readJournal()
        #expect(afterPartial?.entries.map(\.windowID) == [WindowID(2)])
        #expect(afterPartial?.stashSpaceID == 500)

        // Removing final entry clears stashSpaceID.
        try journal.removeRestoredWindows([WindowID(2)])
        let afterFull = try journal.readJournal()
        #expect(afterFull?.entries.isEmpty == true)
        #expect(afterFull?.stashSpaceID == nil)

        // Corrupt JSON is quarantined cleanly.
        try Data("not-valid-json".utf8).write(to: paths.windowStashJournalURL)
        let outcome = try journal.readJournalWithOutcome()
        switch outcome {
        case let .quarantined(quarantineURL, _):
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        default:
            Issue.record("Expected corrupt window stash journal to be quarantined.")
        }
    }

    @Test("StageStoreJournal append and compact preserve caller inout record when disk write fails")
    func stageStoreJournalInoutExceptionSafety() throws {
        let dir = try makeTempDir()
        let roDir = dir.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        let journalURL = roDir.appendingPathComponent("stage-store.journal.json")
        let journal = StageStoreJournal(
            fileURL: journalURL,
            configuration: StageStoreJournalConfiguration(compactionThresholdEntries: 10)
        )

        var record = StageStoreJournalRecord()
        let s1 = StageID()
        try journal.append(.createStage(StageSnapshotRecord(id: s1, name: "Initial")), to: &record)
        try journal.append(.renameStage(stageID: s1, name: "Updated"), to: &record)
        #expect(record.entries.count == 2)

        // Make directory read-only so atomic temp-file creation fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
        let snapshotBeforeFailure = record

        var appendThrew = false
        do {
            _ = try journal.append(.renameStage(stageID: s1, name: "ShouldNotPersist"), to: &record)
        } catch {
            appendThrew = true
        }
        #expect(appendThrew == true)
        #expect(record == snapshotBeforeFailure)

        var compactThrew = false
        do {
            try journal.compact(&record)
        } catch {
            compactThrew = true
        }
        #expect(compactThrew == true)
        #expect(record == snapshotBeforeFailure)
        #expect(record.entries.count == 2)
    }
}
