import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import SwiftUI
import Testing
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI

@Suite("Milestone M4 (Phase 5): Features #22, #23, and #24 Unit & Integration Suite", .serialized)
@MainActor
struct M4Feature22to24Tests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Feature #22: Per-Window Show in Stages / All Stages + Independent Per-Stage Frames + Switcher/Picker

    @Test("F22-01: Multi-stage membership, Show in All Stages auto-include, >=2 removal invariant, and eligibility guard")
    func multiStageShowInAllStagesInvariantAndEligibility() async throws {
        let dir = try makeTempDir("m4-f22-01")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1")
        let winNormal = M2StageTestFixtures.makeTrackedWindow(
            id: 2201,
            pid: 510,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Shared Doc",
            frame: CGRect(x: 40, y: 60, width: 700, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let winExcluded = M2StageTestFixtures.makeTrackedWindow(
            id: 2202,
            pid: 511,
            bundleIdentifier: "com.example.ExcludedApp",
            appName: "ExcludedApp",
            title: "Excluded",
            frame: CGRect(x: 100, y: 100, width: 500, height: 400),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [winNormal, winExcluded],
            focusedWindowID: winNormal.windowID
        )
        harness.policy.configure {
            $0.stageExcludedBundleIDs = ["com.example.excludedapp"]
        }

        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false)

        // Cannot remove from only stage (invariant >= 2), and never closes OS window.
        await #expect(throws: StageManagerError.cannotRemoveWindowFromOnlyStage(winNormal.windowID)) {
            try await harness.manager.removeWindow(winNormal.windowID, fromStageID: stage1.id)
        }
        #expect(!harness.windowAccessibility.operationLabels.contains("close:\(winNormal.windowID.rawValue)"))

        // Stage-excluded app cannot be shared.
        #expect(harness.manager.stageSharingIneligibility(for: winExcluded.windowID) == .stageExcludedApp)
        await #expect(throws: StageManagerError.windowIneligibleForSharing(winExcluded.windowID, .stageExcludedApp)) {
            try await harness.manager.shareWindow(winExcluded.windowID, toStageID: stage2.id)
        }

        // Pinned-display window cannot be shared.
        let pinnedMonitor = MonitorSnapshot(
            displayID: monitor.displayID,
            fingerprint: monitor.fingerprint,
            index: monitor.index,
            localizedName: monitor.localizedName,
            nickname: monitor.nickname,
            frame: monitor.frame,
            visibleFrame: monitor.visibleFrame,
            safeAreaFrame: monitor.safeAreaFrame,
            appKitFrame: monitor.appKitFrame,
            appKitVisibleFrame: monitor.appKitVisibleFrame,
            appKitSafeAreaFrame: monitor.appKitSafeAreaFrame,
            spacingRule: monitor.spacingRule,
            backingScaleFactor: monitor.backingScaleFactor,
            isMain: monitor.isMain,
            isBuiltIn: monitor.isBuiltIn,
            mirroredMasterDisplayID: monitor.mirroredMasterDisplayID,
            isExcluded: monitor.isExcluded,
            isPinned: true
        )
        harness.topologyProvider.setMonitors([pinnedMonitor])
        #expect(harness.manager.stageSharingIneligibility(for: winNormal.windowID) == .pinnedDisplay)
        harness.topologyProvider.setMonitors([monitor])
        #expect(harness.manager.stageSharingIneligibility(for: winNormal.windowID) == nil)

        // Toggle Show in All Stages -> assigns to both Stage 1 & Stage 2 and auto-includes Stage 3.
        try await harness.manager.setWindowStages(
            winNormal.windowID,
            stageIDs: [stage1.id, stage2.id],
            showInAllStages: true
        )
        #expect(harness.manager.isWindowShownInAllStages(winNormal.windowID))
        #expect(Set(harness.manager.stagesContaining(windowID: winNormal.windowID).map(\.id)) == Set([stage1.id, stage2.id]))

        let stage3 = try await harness.manager.createStage(name: "Stage 3", switchToNewStage: false)
        #expect(harness.manager.stage(for: stage3.id)?.windows.contains(winNormal.windowID) == true)

        // Removing from Stage 2 leaves Stage 1 & Stage 3 intact and clears showInAllStages.
        try await harness.manager.removeWindow(winNormal.windowID, fromStageID: stage2.id)
        #expect(!harness.manager.isWindowShownInAllStages(winNormal.windowID))
        #expect(Set(harness.manager.stagesContaining(windowID: winNormal.windowID).map(\.id)) == Set([stage1.id, stage3.id]))
        #expect(!harness.windowAccessibility.operationLabels.contains("close:\(winNormal.windowID.rawValue)"))
    }

    @Test("F22-02: Shared window preserves independent per-stage frames across Stage switches")
    func sharedWindowIndependentPerStageFramesAcrossSwitches() async throws {
        let dir = try makeTempDir("m4-f22-02")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-F22-FRAMES")
        let s1Frame = CGRect(x: 20, y: 40, width: 680, height: 820)
        let s2Frame = CGRect(x: 740, y: 40, width: 680, height: 820)
        let win = M2StageTestFixtures.makeTrackedWindow(
            id: 2210,
            pid: 520,
            bundleIdentifier: "com.apple.Finder",
            appName: "Finder",
            title: "Project",
            frame: s1Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false)
        try await harness.manager.shareWindow(win.windowID, toStageID: stage2.id)

        // Give Stage 2 a distinct independent frame for the shared window.
        harness.manager.updateWindowFrameRecord(win.windowID, inStageID: stage2.id, frame: PersistedRect(s2Frame))
        #expect(harness.manager.stage(for: stage1.id)?.windowRecords[win.windowID]?.lastKnownFrame == PersistedRect(s1Frame))
        #expect(harness.manager.stage(for: stage2.id)?.windowRecords[win.windowID]?.lastKnownFrame == PersistedRect(s2Frame))

        // Switch Stage 1 -> Stage 2: restores Stage 2's frame without overwriting Stage 1's frame.
        harness.windowAccessibility.clear()
        _ = try await harness.manager.switchToStage(stage2.id, reason: .userAction)
        let appliedS2 = harness.windowAccessibility.operations.contains { op in
            if case let .applyFrame(wid, rect, _) = op { return wid == win.windowID && rect == s2Frame }
            return false
        }
        #expect(appliedS2)
        #expect(harness.manager.stage(for: stage1.id)?.windowRecords[win.windowID]?.lastKnownFrame == PersistedRect(s1Frame))

        // Simulate window moved to s2Moved on Stage 2, then switch back to Stage 1 -> Stage 1 restores s1Frame!
        let s2Moved = CGRect(x: 800, y: 80, width: 600, height: 700)
        harness.windowTracker.setWindows([
            M2StageTestFixtures.makeTrackedWindow(
                id: 2210,
                pid: 520,
                bundleIdentifier: "com.apple.Finder",
                appName: "Finder",
                title: "Project",
                frame: s2Moved,
                displayStableKey: monitor.stableKey,
                displayID: monitor.displayID,
                isFocused: true
            )
        ], focusedWindowID: win.windowID)
        harness.windowAccessibility.clear()
        _ = try await harness.manager.switchToStage(stage1.id, reason: .userAction)
        let appliedS1 = harness.windowAccessibility.operations.contains { op in
            if case let .applyFrame(wid, rect, _) = op { return wid == win.windowID && rect == s1Frame }
            return false
        }
        #expect(appliedS1)
        #expect(harness.manager.stage(for: stage2.id)?.windowRecords[win.windowID]?.lastKnownFrame == PersistedRect(s2Moved))
    }

    @Test("F22-03: RuntimeWorkspaceLayoutRecord persists multi-stage records, per-stage frames, and showInAllStagesWindowIDs")
    func relaunchPersistenceMultiStageAndShowInAllStages() throws {
        let dir = try makeTempDir("m4-f22-03")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-RELAUNCH")
        let s1Frame = CGRect(x: 0, y: 25, width: 600, height: 800)
        let s2Frame = CGRect(x: 700, y: 25, width: 700, height: 800)

        let win = M2StageTestFixtures.makeTrackedWindow(
            id: 2230,
            pid: 530,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Scratchpad",
            frame: s1Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let persistenceURL = paths.rootURL.appendingPathComponent("runtime-workspace-layout.json")
        let stage1ID = StageID()
        let stage2ID = StageID()
        var rec1 = Stage.identityRecord(from: win)
        rec1.lastKnownFrame = PersistedRect(s1Frame)
        var rec2 = Stage.identityRecord(from: win)
        rec2.lastKnownFrame = PersistedRect(s2Frame)

        let payload = RuntimeWorkspaceLayoutRecord(
            activeStageID: stage1ID,
            stageSnapshots: [
                PersistedStageLayoutSnapshot(stageID: stage1ID, windowRecords: [rec1]),
                PersistedStageLayoutSnapshot(stageID: stage2ID, windowRecords: [rec2])
            ],
            savedNativeFrameEntries: [
                PersistedSavedNativeFramesEntry(stageID: stage1ID, frames: [PersistedWindowFrameEntry(windowID: win.windowID, rect: PersistedRect(s1Frame))]),
                PersistedSavedNativeFramesEntry(stageID: stage2ID, frames: [PersistedWindowFrameEntry(windowID: win.windowID, rect: PersistedRect(s2Frame))])
            ],
            showInAllStagesWindowIDs: [win.windowID]
        )
        let durable = DurableFile(useFullFsync: false)
        try durable.writeAtomically(payload, to: persistenceURL)

        let reloaded = try durable.readOrQuarantineCorruptWithOutcome(RuntimeWorkspaceLayoutRecord.self, from: persistenceURL)
        guard case let .loaded(loadedRecord) = reloaded else {
            Issue.record("Expected loaded RuntimeWorkspaceLayoutRecord")
            return
        }
        #expect(loadedRecord.stageSnapshots.count == 2)
        #expect(loadedRecord.stageSnapshots[0].windowRecords.first?.lastKnownFrame == PersistedRect(s1Frame))
        #expect(loadedRecord.stageSnapshots[1].windowRecords.first?.lastKnownFrame == PersistedRect(s2Frame))
        #expect(loadedRecord.showInAllStagesWindowIDs == [win.windowID])
    }

    @Test("F22-04: WindowStagesPickerView & WindowStagesPickerController render safely and Switcher byStage dedupes per Stage")
    func windowStagesPickerAndSwitcherByStage() async throws {
        let stage1 = Stage(id: StageID(), name: "Coding", mode: .native)
        let stage2 = Stage(id: StageID(), name: "Docs", mode: .native)

        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            let view = WindowStagesPickerView(
                windowTitle: "Notes",
                stages: [stage1, stage2],
                assignedStageIDs: [stage1.id, stage2.id],
                initialShowInAllStages: false,
                ineligibility: .pinnedDisplay,
                language: lang,
                onCancel: {},
                onApply: { _, _ in }
            )
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 280, height: 320)
            host.layoutSubtreeIfNeeded()
        }

        let pickerController = WindowStagesPickerController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        var appliedResult: (Set<StageID>, Bool)?
        pickerController.show(
            windowID: WindowID(2240),
            windowTitle: "Notes",
            stages: [stage1, stage2],
            assignedStageIDs: [stage1.id],
            showInAllStages: false,
            ineligibility: nil,
            language: .english,
            onApply: { ids, showAll in appliedResult = (ids, showAll) }
        )
        #expect(pickerController.isShowing == true)
        #expect(pickerController.activeWindowID == WindowID(2240))
        pickerController.dismiss()
        #expect(pickerController.isShowing == false)
        #expect(appliedResult == nil)

        // Switcher grouping byStage lists shared window under BOTH stages (once per stage).
        let dir = try makeTempDir("m4-f22-switcher")
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-SWITCHER")
        let sharedID = WindowID(2241)
        let win = M2StageTestFixtures.makeTrackedWindow(
            id: sharedID.rawValue,
            pid: 540,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Reference",
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: sharedID
        )
        try await harness.manager.bootstrap()
        let swStage2 = try await harness.manager.createStage(name: "Docs", mode: .native, switchToNewStage: false)
        try await harness.manager.shareWindow(sharedID, toStageID: swStage2.id)

        let switcher = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        switcher.setGroupingMode(.byStage)
        _ = switcher.show(scope: .allWindows, interactive: true)
        defer { switcher.dismiss() }

        #expect(switcher.groups.count == 2)
        for group in switcher.groups {
            #expect(group.items.filter { $0.windowID == sharedID }.count == 1)
        }
    }

    // MARK: - Feature #23: 2D Display Continuity, Facing Side Pane, Per-Display Spacing & 7-Day Disconnected Reminder

    @Test("F23-01: SnapEngine 2D adjacentMonitor, repeated top/bottom crossing, and Bento facingPaneID")
    func snapEngine2DNeighborsRepeatedCrossingAndFacingPane() {
        let engine = SnapEngine()
        let topLeft = M2StageTestFixtures.makeMonitor(
            displayID: 1, displayUUID: "TL", index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true
        )
        let topRight = M2StageTestFixtures.makeMonitor(
            displayID: 2, displayUUID: "TR", index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900), isMain: false
        )
        let bottomLeft = M2StageTestFixtures.makeMonitor(
            displayID: 3, displayUUID: "BL", index: 3,
            frame: CGRect(x: 0, y: 900, width: 1440, height: 900), isMain: false
        )
        let bottomRight = M2StageTestFixtures.makeMonitor(
            displayID: 4, displayUUID: "BR", index: 4,
            frame: CGRect(x: 1440, y: 900, width: 1440, height: 900), isMain: false
        )
        let grid = [topLeft, topRight, bottomLeft, bottomRight]

        #expect(SnapEngine.adjacentMonitor(from: topLeft, direction: .right, in: grid, allowWrap: false)?.displayID == 2)
        #expect(SnapEngine.adjacentMonitor(from: topLeft, direction: .bottom, in: grid, allowWrap: false)?.displayID == 3)
        #expect(SnapEngine.adjacentMonitor(from: bottomRight, direction: .left, in: grid, allowWrap: false)?.displayID == 3)
        #expect(SnapEngine.adjacentMonitor(from: bottomRight, direction: .top, in: grid, allowWrap: false)?.displayID == 2)
        #expect(SnapEngine.adjacentMonitor(from: topLeft, direction: .top, in: grid, allowWrap: false) == nil)
        #expect(SnapEngine.adjacentMonitor(from: topLeft, direction: .top, in: grid, allowWrap: true)?.displayID == 3)

        // First repeat of .leftHalf stays on same monitor cycling to .leftTwoThirds;
        // edge repeat crosses onto adjacent display's facingHalfZone!
        let step1Left = engine.resolveRepeatedSnap(requestedZone: .leftHalf, lastZone: .leftHalf, currentMonitor: topRight, monitors: grid)
        #expect(step1Left.zone == .leftTwoThirds && step1Left.monitor.displayID == topRight.displayID)
        let stepCrossLeft = engine.resolveRepeatedSnap(requestedZone: .leftHalf, lastZone: .leftThird, currentMonitor: topRight, monitors: grid)
        #expect(stepCrossLeft.zone == .rightHalf && stepCrossLeft.monitor.displayID == topLeft.displayID)

        let stepCrossTop = engine.resolveRepeatedSnap(requestedZone: .topHalf, lastZone: .topRightQuarter, currentMonitor: bottomLeft, monitors: grid)
        #expect(stepCrossTop.zone == .bottomHalf && stepCrossTop.monitor.displayID == topLeft.displayID)
        let stepCrossBottom = engine.resolveRepeatedSnap(requestedZone: .bottomHalf, lastZone: .bottomRightQuarter, currentMonitor: topLeft, monitors: grid)
        #expect(stepCrossBottom.zone == .topHalf && stepCrossBottom.monitor.displayID == bottomLeft.displayID)

        // BentoLayoutSolver.facingPaneID picks the entering-side pane for each crossing direction.
        let solver = BentoLayoutSolver()
        let leftHalfPreset = TabbedLayoutPresetStore.builtInPresets.first(where: { $0.rootNode.paneCount == 2 })!
        let solved = solver.solve(preset: leftHalfPreset, in: topRight.visibleFrame, gap: 8, paneStates: solver.initialPaneStates(for: leftHalfPreset))
        let leftMost = solved.panes.min(by: { $0.frame.minX < $1.frame.minX })?.id
        let rightMost = solved.panes.max(by: { $0.frame.maxX < $1.frame.maxX })?.id
        #expect(BentoLayoutSolver.facingPaneID(in: solved.panes, crossingDirection: .right) == leftMost)
        #expect(BentoLayoutSolver.facingPaneID(in: solved.panes, crossingDirection: .left) == rightMost)
    }

    @Test("F23-02: KnownDisplayHistoryStore & WorkspaceContinuityCoordinator 7-day reminder lifecycle")
    func knownDisplayHistoryStoreAnd7DayReminder() throws {
        let dir = try makeTempDir("m4-f23-02")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = KnownDisplayHistoryStore(fileURL: paths.knownDisplaysURL, durableFile: DurableFile(useFullFsync: false))
        try store.load()

        let mon1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-MAIN", index: 1, isMain: true)
        let mon2 = M2StageTestFixtures.makeMonitor(displayID: 2, displayUUID: "UUID-EXT", index: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        _ = try store.reconcileConnectedDisplays([mon1, mon2], now: t0)
        #expect(store.disconnectedRecords(connectedDisplayKeys: Set([mon1.stableKey, mon2.stableKey])).isEmpty)

        // Disconnect mon2 at t0 + 1h.
        let tDisconnect = t0.addingTimeInterval(3_600)
        _ = try store.reconcileConnectedDisplays([mon1], now: tDisconnect)
        #expect(store.record(forDisplayKey: mon2.stableKey)?.disconnectedAt == tDisconnect)

        // At 6 days, NOT stale yet.
        let t6Days = tDisconnect.addingTimeInterval(6 * 86_400)
        #expect(store.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: t6Days).isEmpty)

        // At 7 days, mon2 surfaces once; markReminded suppresses repeat reminder until reconnect.
        let t7Days = tDisconnect.addingTimeInterval(7 * 86_400 + 10)
        let stale = store.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: t7Days)
        #expect(stale.map(\.displayKey) == [mon2.stableKey])

        try store.markReminded(displayKeys: [mon2.stableKey], at: t7Days)
        #expect(store.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: t7Days.addingTimeInterval(86_400)).isEmpty)

        // Reconnect clears disconnectedAt + reminded7DayAt; reload from disk preserves history.
        _ = try store.reconcileConnectedDisplays([mon1, mon2], now: t7Days.addingTimeInterval(2 * 86_400))
        let reloaded = KnownDisplayHistoryStore(fileURL: paths.knownDisplaysURL, durableFile: DurableFile(useFullFsync: false))
        try reloaded.load()
        #expect(reloaded.record(forDisplayKey: mon2.stableKey)?.disconnectedAt == nil)
        #expect(reloaded.record(forDisplayKey: mon2.stableKey)?.reminded7DayAt == nil)

        try reloaded.forgetDisplay(displayKey: mon2.stableKey)
        #expect(reloaded.record(forDisplayKey: mon2.stableKey) == nil)
    }

    @Test("F23-03: DisconnectedDisplayReminderController presents, dismisses, and wires Forget / Open Settings / Keep")
    func disconnectedDisplayReminderControllerCallbacks() {
        let controller = DisconnectedDisplayReminderController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        var forgotten: [String] = []
        var openedSettings = false
        var keptKeys: [[String]] = []
        controller.onForgetDisplay = { forgotten.append($0) }
        controller.onOpenDisplaysSettings = { openedSettings = true }
        controller.onKeep = { keptKeys.append($0) }

        let rec = KnownDisplayRecord(
            displayKey: "UUID-DELL-4K",
            displayName: "Dell 4K",
            firstSeenAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_000),
            disconnectedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        controller.present(records: [rec], heldCountsByKey: ["UUID-DELL-4K": 3], language: .english)
        #expect(controller.isShowing == true)
        #expect(controller.records == [rec])

        controller.onKeep?(controller.records.map(\.displayKey))
        controller.dismiss()
        #expect(keptKeys == [["UUID-DELL-4K"]])
        #expect(controller.isShowing == false)

        controller.present(records: [rec], heldCountsByKey: ["UUID-DELL-4K": 3], language: .simplifiedChinese)
        controller.onForgetDisplay?("UUID-DELL-4K")
        controller.onOpenDisplaysSettings?()
        controller.teardown()
        #expect(forgotten == ["UUID-DELL-4K"])
        #expect(openedSettings == true)
    }

    // MARK: - Feature #24: Saved Workspaces UX Loop, Single-Key EventTap Routing & FeedbackOverlays L10n

    @Test("F24-01: SavedSetupRecord decodes legacy JSON lacking panes/hotkey and captures panes + hotkey cleanly")
    func savedSetupBackwardCompatibleDecodeAndHotkey() async throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Legacy Setup",
          "createdAt": 1700000000,
          "updatedAt": 1700000000,
          "displayTopology": [],
          "stages": [
            {
              "name": "Main",
              "mode": "tabbedLayout",
              "windows": []
            }
          ],
          "missingDisplayPolicy": "moveToPrimary"
        }
        """
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(SavedSetupRecord.self, from: Data(legacyJSON.utf8))
        #expect(legacy.name == "Legacy Setup")
        #expect(legacy.hotkey == nil)
        #expect(legacy.stages.first?.panes.isEmpty == true)

        let dir = try makeTempDir("m4-f24-01")
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-F24-1")
        let win = M2StageTestFixtures.makeTrackedWindow(
            id: 2401, pid: 710, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs",
            frame: CGRect(x: 20, y: 40, width: 900, height: 700),
            displayStableKey: monitor.stableKey, displayID: monitor.displayID
        )
        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(tempDir: dir, monitors: [monitor], initialWindows: [win])

        var capturedOutcomes: [BrowserCaptureOutcome] = []
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )

        let stageID = harness.stageCoordinator.stages[0].id
        let paneRecord = SavedSetupPaneRecord(id: UUID(), title: "Browser", displayKey: monitor.stableKey, windowIndices: [0], activeTabIndex: 0)
        let setup = try await harness.library.captureCurrentSetup(
            name: "Coding Loop",
            stageCoordinator: harness.stageCoordinator,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            browserScripting: harness.browserScripting,
            paneLayoutProvider: { id in id == stageID ? [paneRecord] : [] },
            onCaptureBrowserOutcomes: { capturedOutcomes = $0 }
        )
        #expect(setup.stages.first?.panes == [paneRecord])
        #expect(capturedOutcomes.count == 1)

        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        let updated = try harness.library.updateHotkey(id: setup.id, hotkey: combo)
        #expect(updated.hotkey == PersistedKeyComboRecord(keyCode: combo.keyCode, modifiersRawValue: 0))

        let manifest = SavedSetupLibrary.buildPreviewManifest(for: updated, connectedMonitors: [monitor])
        #expect(manifest.hotkey == combo)
        #expect(manifest.stages.first?.paneCount == 1)
    }

    @Test("F24-02: HotkeyRouter routes single-key Saved Workspace hotkeys strictly via EventTap (never Carbon) with text-input guard")
    func hotkeyRouterSingleKeyEventTapOnlyAndCrossPoolConflict() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardMock = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let router = HotkeyRouter(
            preset: .builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardMock,
            actionDispatcher: dispatcher
        )

        let singleSetupID = UUID()
        let modifiedSetupID = UUID()
        let singleKeyCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        let modifiedCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_9), modifiers: [.command, .option, .control])

        let firedSetupIDs = OSAllocatedUnfairLock<[UUID]>(initialState: [])
        let suppressionLock = OSAllocatedUnfairLock<Bool>(initialState: false)
        router.setSavedWorkspaceHandler { id in
            firedSetupIDs.withLock { $0.append(id) }
        }
        router.setSingleKeyTextInputSuppressionCheck { suppressionLock.withLock { $0 } }

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        router.syncSavedWorkspaceHotkeys([
            (setupID: singleSetupID, combo: singleKeyCombo),
            (setupID: modifiedSetupID, combo: modifiedCombo)
        ])

        // Modified workspace hotkey is registered in Carbon; single-key printable 'k' is NEVER registered in Carbon.
        #expect(carbon.registrations.values.contains(modifiedCombo))
        #expect(!carbon.registrations.values.contains(singleKeyCombo))

        // While text input is focused, single-key 'k' passes through without triggering restore; modified combo still fires.
        suppressionLock.withLock { $0 = true }
        let suppressedDisp = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_K), modifiers: []))
        #expect(suppressedDisp == .passThrough)
        #expect(firedSetupIDs.withLock { $0 }.isEmpty)

        // With no text input active, EventTap dispatches single-key 'k' to savedWorkspaceHandler.
        suppressionLock.withLock { $0 = false }
        let activeDisp = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_K), modifiers: []))
        #expect(activeDisp == .consume)
        #expect(firedSetupIDs.withLock { $0 } == [singleSetupID])

        // Carbon trigger fires modified workspace hotkey cleanly.
        #expect(carbon.trigger(combo: modifiedCombo))
        #expect(firedSetupIDs.withLock { $0 } == [singleSetupID, modifiedSetupID])

        // Cross-pool conflict checks ignore excludingWorkspaceID and catch collisions with other setups.
        #expect(router.conflictDescription(for: singleKeyCombo, excludingWorkspaceID: singleSetupID) == nil)
        #expect(router.conflictDescription(for: singleKeyCombo, excludingWorkspaceID: modifiedSetupID) != nil)
    }

    @Test("F24-03: KeyRecorderNSView accepts single key only when allowSingleKeyShortcuts = true")
    func keyRecorderSingleKeyMode() {
        let translator = FakeKeyCodeTranslator(overrides: [UInt16(kVK_ANSI_K): "K"])
        let restricted = KeyRecorderNSView(
            combo: nil,
            placeholder: "Record",
            translator: translator,
            forceVisualEffectFallback: true
        )
        restricted.allowSingleKeyShortcuts = false
        restricted.beginRecording()
        #expect(restricted.processKeyInput(keyCode: UInt16(kVK_ANSI_K), modifiers: []) == .ignored)
        #expect(restricted.combo == nil)

        let allowed = KeyRecorderNSView(
            combo: nil,
            placeholder: "Record",
            translator: translator,
            forceVisualEffectFallback: true
        )
        allowed.allowSingleKeyShortcuts = true
        allowed.beginRecording()
        let singleCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        #expect(allowed.processKeyInput(keyCode: UInt16(kVK_ANSI_K), modifiers: []) == .committed(singleCombo))
        #expect(allowed.combo == singleCombo)
    }

    @Test("F24-04: WorkspaceRestoreEngine reports progress phases, retries denied browser tabs, and WorkspaceRestoreHUDController handles Undo & Automation recovery")
    func workspaceRestoreProgressRetryAndHUDController() async throws {
        let dir = try makeTempDir("m4-f24-04")
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-HUD")
        let safariWin = M2StageTestFixtures.makeTrackedWindow(
            id: 2450, pid: 720, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs",
            frame: CGRect(x: 40, y: 40, width: 900, height: 700),
            displayStableKey: monitor.stableKey, displayID: monitor.displayID
        )
        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(tempDir: dir, monitors: [monitor], initialWindows: [safariWin])

        let setup = SavedSetupRecord(
            id: UUID(),
            name: "Browser Focus",
            displayTopology: [
                DisplayTopologyRecord(fingerprint: monitor.fingerprint, bounds: PersistedRect(monitor.frame), safeArea: PersistedRect(monitor.visibleFrame), isPrimary: true)
            ],
            stages: [
                SavedSetupStageRecord(
                    stageID: harness.stageCoordinator.stages[0].id,
                    name: "Default Stage",
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Safari",
                            appName: "Safari",
                            titlePattern: "Docs",
                            frame: PersistedRect(safariWin.frame),
                            browserTabs: [
                                SavedBrowserTabGroupRecord(
                                    browserBundleID: "com.apple.Safari",
                                    windowTitle: "Docs",
                                    tabs: [SavedBrowserTabRecord(urlString: "https://swift.org", title: "Swift")]
                                )
                            ]
                        )
                    ]
                )
            ]
        )

        var phases: [WorkspaceRestorePhase] = []
        harness.restoreEngine.onProgress = { phases.append($0.phase) }
        // First attempt returns -1743 TCC denial.
        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )
        let result = try await harness.restoreEngine.restore(setup)
        #expect(phases.contains(.preparing))
        #expect(phases.contains(.launchingApps))
        #expect(phases.contains(.applyingWindowLayouts))
        #expect(phases.contains(.restoringBrowserTabs))
        #expect(phases.contains(.completed))
        #expect(WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: result.browserRestoreOutcomes) == ["com.apple.Safari"])

        // Wire HUD controller & verify Undo + Retry Automation recovery.
        let hud = WorkspaceRestoreHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        var didUndo = false
        var didOpenAutomation = false
        hud.onUndo = { didUndo = true }
        hud.onOpenAutomationSettings = { didOpenAutomation = true }
        hud.onRetryBrowserTabs = { bundles in
            harness.scriptExecutor.enqueueResult(
                AppleScriptExecutionResult(stdout: "OK", stderr: "", terminationStatus: 0)
            )
            return await harness.restoreEngine.retryBrowserTabs(for: setup, bundleIDs: bundles)
        }

        hud.showResult(
            result,
            canUndo: harness.restoreEngine.lastUndoTransaction != nil,
            language: .english
        )
        #expect(hud.isShowing == true)
        #expect(hud.deniedBrowserBundleIDs == ["com.apple.Safari"])

        hud.triggerOpenAutomationSettings()
        #expect(didOpenAutomation == true)

        await hud.triggerRetryDeniedBrowsers()
        #expect(hud.deniedBrowserBundleIDs.isEmpty)

        await hud.triggerUndo()
        #expect(didUndo == true)
        #expect(hud.didCompleteUndo == true)
    }

    @Test("F24-05: MenuBarHoverTooltipPresenter renders localized summary format in English & Simplified Chinese without hardcoded literals")
    func menuBarHoverTooltipLocalizedSummary() {
        let presenter = MenuBarHoverTooltipPresenter(orderPanelsOnScreen: false, forceVisualEffectFallback: true, language: .english)
        presenter.show(
            snapshot: MenuBarHoverTooltipSnapshot(stageName: "Coding", stageIndex: 0, totalStages: 3, modeTitle: "TileGrid", windowCount: 4),
            anchorAppKitFrame: CGRect(x: 900, y: 1050, width: 32, height: 24),
            language: .simplifiedChinese
        )
        #expect(presenter.isShowing == true)
        let zhExpected = String(format: L10n.string("menubar.hover_tooltip.summary_format", language: .simplifiedChinese), "TileGrid", 4)
        let enExpected = String(format: L10n.string("menubar.hover_tooltip.summary_format", language: .english), "TileGrid", 4)
        #expect(zhExpected.contains("4 个窗口"))
        #expect(enExpected.contains("4 windows"))
        #expect(zhExpected != enExpected)
        presenter.dismiss()
        #expect(presenter.isShowing == false)
    }

    // MARK: - Iteration 2 Regression Tests (Features #22, #23, #24)

    @Test("F22-05 (F22.6): Switcher byStage selects and commits non-first Stage for a shared window")
    func switcherByStageSelectsAndCommitsTargetStageForSharedWindow() async throws {
        let dir = try makeTempDir("m4-f22-05")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-F22-6")
        let wShared = WindowID(2261)
        let wOther = WindowID(2262)
        let win1 = M2StageTestFixtures.makeTrackedWindow(
            id: wShared.rawValue,
            pid: 551,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Shared Doc",
            frame: CGRect(x: 40, y: 40, width: 700, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let win2 = M2StageTestFixtures.makeTrackedWindow(
            id: wOther.rawValue,
            pid: 552,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Other Note",
            frame: CGRect(x: 100, y: 100, width: 700, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [win1, win2],
            focusedWindowID: wShared
        )
        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false)
        try await harness.manager.moveWindow(wOther, toStageID: stage2.id)
        try await harness.manager.shareWindow(wShared, toStageID: stage2.id)
        #expect(harness.manager.activeStageID == stage1.id)

        let switcher = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        switcher.setGroupingMode(.byStage)
        _ = switcher.show(scope: .allWindows, interactive: true)
        defer { switcher.dismiss() }

        let stage2SharedItem = try #require(
            switcher.flattenedItems.first(where: { $0.windowID == wShared && $0.stageID == stage2.id })
        )
        switcher.selectItem(stage2SharedItem.selectionKey, interactive: true)
        #expect(switcher.selectedItemKey == stage2SharedItem.selectionKey)
        #expect(switcher.selectedWindowID == wShared)

        let committed = await switcher.commitSelection()
        #expect(committed == wShared)
        #expect(harness.manager.activeStageID == stage2.id)
    }

    @Test("F22-06 (F22.3b / StageStoreJournal / StagesBar / MenuBar / originalFrameProvider): Removal guards, All Stages deleteStage persistence, and cleanup+retile")
    func removalGuardsAllStagesDeleteStagePersistenceAndCleanupRetile() async throws {
        // 1. StageStoreJournal preserves showInAllStagesWindowIDs when deleteStage removes window from deleted stage only.
        let dir = try makeTempDir("m4-f22-06-journal")
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-F22-DEL")
        let win = M2StageTestFixtures.makeTrackedWindow(
            id: 2265,
            pid: 555,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Pinned",
            frame: CGRect(x: 20, y: 20, width: 600, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let stageHarness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID
        )
        try await stageHarness.manager.bootstrap()
        let s1 = try #require(stageHarness.manager.stages.first)
        let s2 = try await stageHarness.manager.createStage(name: "Temp Stage", switchToNewStage: false)
        try await stageHarness.manager.setWindowStages(win.windowID, stageIDs: [s1.id, s2.id], showInAllStages: true)
        try await stageHarness.manager.deleteStage(id: s2.id)

        let reloadedStore = StageStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        try reloadedStore.load()
        #expect(reloadedStore.currentSnapshot().showInAllStagesWindowIDs.contains(win.windowID))

        let stageHarness2 = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [win],
            focusedWindowID: win.windowID
        )
        try await stageHarness2.manager.bootstrap()
        let s3 = try await stageHarness2.manager.createStage(name: "Stage 3", switchToNewStage: false)
        #expect(stageHarness2.manager.stage(for: s3.id)?.windows.contains(win.windowID) == true)

        // 2. AppContainer: onRemoveFromCurrentStage preserves pane state when removeWindow throws on last stage,
        //    StagesBar/MenuBar removal cleans up pane state and retiles, and originalFrameProvider prefers active Stage.
        let appHarness = M8AppTestHarness()
        defer { appHarness.cleanup() }
        let w1 = WindowID(22661)
        let w2 = WindowID(22662)
        let s1WinFrame = CGRect(x: 50, y: 50, width: 600, height: 500)
        let s2WinFrame = CGRect(x: 300, y: 120, width: 800, height: 620)
        appHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 556, bundleIdentifier: "com.openstage.f22r2", localizedName: "TestApp", isRegularActivationPolicy: true, isActive: true)
        ])
        appHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 556, title: "W1", role: "AXWindow", subrole: "AXStandardWindow", frame: s1WinFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 556, title: "W2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 50, width: 600, height: 500))
        ], for: 556)
        await appHarness.container.start()
        appHarness.container.preferencesStore.springAnimationEnabled = false
        await appHarness.container.windowTracker.refreshAll()

        let activeS1 = try #require(appHarness.container.stageManager.activeStage)
        try appHarness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: activeS1.id, persist: true)
        await appHarness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let mon = try #require(appHarness.container.activeNonMirroredMonitors().first)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: activeS1.id, displayKey: mon.stableKey)

        // Trigger onRemoveFromCurrentStage on w1 while w1 is in ONLY 1 Stage -> pane state MUST retain w1!
        appHarness.container.presetPaneTabOverlayController.onRemoveFromCurrentStage?(w1)
        try await Task.sleep(for: .milliseconds(80))
        let hasW1InOnlyStage = appHarness.container.bentoPaneStatesByStageDisplay[sdKey1]?.values.contains(where: { $0.windowIDs.contains(w1) }) ?? false
        #expect(hasW1InOnlyStage == true)

        // Share w1 with Stage 2 and give Stage 2 a distinct frame -> originalFrameProvider returns active Stage's frame.
        let activeS2 = try await appHarness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        try await appHarness.container.stageManager.shareWindow(w1, toStageID: activeS2.id)
        _ = try appHarness.axClient.setWindowFrame(s1WinFrame, pid: 556, windowID: w1)
        await appHarness.container.windowTracker.refreshAll()
        appHarness.container.stageManager.updateWindowFrameRecord(w1, inStageID: activeS1.id, frame: PersistedRect(s1WinFrame))
        appHarness.container.stageManager.updateWindowFrameRecord(w1, inStageID: activeS2.id, frame: PersistedRect(s2WinFrame))
        _ = try await appHarness.container.stageManager.switchToStage(activeS2.id, reason: .userAction)
        #expect(appHarness.container.liveWindowVisibilityController.originalFrameProvider?(w1) == PersistedRect(s2WinFrame))
        _ = try await appHarness.container.stageManager.switchToStage(activeS1.id, reason: .userAction)
        let currentS1 = try #require(appHarness.container.stageManager.stage(for: activeS1.id))
        let expectedS1PaneFrame = try #require(
            appHarness.container.preferredRevealFrameForStageSwitch(stage: currentS1, windowID: w1)
        )
        #expect(expectedS1PaneFrame != s2WinFrame)
        #expect(appHarness.container.liveWindowVisibilityController.originalFrameProvider?(w1) == PersistedRect(expectedS1PaneFrame))

        // Remove w1 via StagesBarController -> cleans bentoPaneStatesByStageDisplay and retiles active Stage 1.
        let removedByStagesBar = await appHarness.container.stagesBarController.removeWindow(w1, fromStage: activeS1.id)
        #expect(removedByStagesBar == true)
        try await Task.sleep(for: .milliseconds(80))
        let hasW1AfterStagesBar = appHarness.container.bentoPaneStatesByStageDisplay[sdKey1]?.values.contains(where: { $0.windowIDs.contains(w1) }) ?? false
        #expect(hasW1AfterStagesBar == false)

        // Re-share w1 back to Stage 1, then remove w2 via MenuBarManager -> cleans bentoPaneStatesByStageDisplay.
        try await appHarness.container.stageManager.shareWindow(w1, toStageID: activeS1.id)
        try await appHarness.container.stageManager.shareWindow(w2, toStageID: activeS2.id)
        try await Task.sleep(for: .milliseconds(80))
        appHarness.container.menuBarManager.refresh()
        let stageMenuItem = try #require(
            appHarness.container.menuBarManager.menu.items.first(where: { ($0.representedObject as? StageID) == activeS1.id })
        )
        let removeSubmenuTitle = L10n.string("window_stages.remove_from_this_stage")
        let removeRoot = try #require(stageMenuItem.submenu?.items.first(where: { $0.title == removeSubmenuTitle }))
        let removeMenu = try #require(removeRoot.submenu)
        let w2Index = try #require(removeMenu.items.firstIndex(where: {
            $0.title.contains("W2")
        }))
        removeMenu.performActionForItem(at: w2Index)
        try await Task.sleep(for: .milliseconds(100))
        let hasW2AfterMenuBar = appHarness.container.bentoPaneStatesByStageDisplay[sdKey1]?.values.contains(where: { $0.windowIDs.contains(w2) }) ?? false
        #expect(hasW2AfterMenuBar == false)
    }

    @Test("F23-04 (F23.2b): BentoBox cross-display move places window on facing side pane and updates focusedWindowByDisplay")
    func bentoBoxCrossDisplayFacingSideAndFocusTracking() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Mon A",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Mon B",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = M8AppTestHarness(displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 561
        let wA1 = WindowID(23201)
        let wA2 = WindowID(23202)
        let wB1 = WindowID(23203)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.f23b", localizedName: "BentoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA1, pid: pid, title: "A1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 50, y: 50, width: 800, height: 900), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wA2, pid: pid, title: "A2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 950, y: 50, width: 800, height: 900)),
            AXWindowSnapshot(windowID: wB1, pid: pid, title: "B1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2000, y: 50, width: 900, height: 900))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingPreferFocusedLeaf = true
        harness.container.syncTilingAndSpringPreferences()
        await harness.container.windowTracker.refreshAll()
        await harness.container.dispatchShortcutAction(.setModeBentoBox)

        let monitors = harness.container.activeNonMirroredMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 1 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 2 }))

        // Cross .right from Mon A -> Mon B: wA1 lands on LEFT facing half of Mon B (midX < monB.midX).
        #expect(await harness.container.moveWindow(wA1, toDisplayKey: monB.stableKey, crossingDirection: .right, targetSnapZone: .leftHalf) == true)
        let frameAfterRight = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wA1)?.frame)
        #expect(frameAfterRight.midX < monB.frame.midX)
        #expect(harness.container.stageManager.activeStage?.focusedWindowByDisplay[monB.stableKey] == wA1)

        // Cross .left from Mon B -> Mon A: wB1 lands on RIGHT facing half of Mon A (midX > monA.midX).
        #expect(await harness.container.moveWindow(wB1, toDisplayKey: monA.stableKey, crossingDirection: .left, targetSnapZone: .rightHalf) == true)
        let frameAfterLeft = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wB1)?.frame)
        #expect(frameAfterLeft.midX > monA.frame.midX)
        #expect(harness.container.stageManager.activeStage?.focusedWindowByDisplay[monA.stableKey] == wB1)
    }

    @Test("F23-05 (F23.2c): Display-scoped canvasBoundsOverride isolates displays and clears stale bounds on vertical boundary crossing")
    func tabbedLayoutPerDisplayCanvasBoundsAndCrossDisplayClear() async throws {
        // Vertical monitor stack in CG top-left coordinates: Mon Top (y: 0..1080), Mon Bottom (y: 1080..2160).
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Mon Bottom",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Mon Top",
                appKitFrame: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = M8AppTestHarness(displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 562
        let wBot = WindowID(23301)
        let wTop = WindowID(23302)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.f23c", localizedName: "TabApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wBot, pid: pid, title: "Bot", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 1160, width: 800, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wTop, pid: pid, title: "Top", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 800, height: 600))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        let quadPreset = try #require(harness.container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.paneCount == 4 }))
        try harness.container.tabbedPresetStore.assignPreset(quadPreset.id, to: stage1.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monitors = harness.container.activeNonMirroredMonitors()
        let monBot = try #require(monitors.first(where: { $0.displayID == 1 }))
        let monTop = try #require(monitors.first(where: { $0.displayID == 2 }))

        // Repeated topHalf snaps on Mon Bottom compress Mon Bottom's scoped override without shrinking Mon Top.
        await harness.container.applySnapZone(.topHalf)
        await harness.container.applySnapZone(.topHalf)
        await harness.container.applySnapZone(.topHalf)

        let botSDKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monBot.stableKey)
        let topSDKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: monTop.stableKey)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[botSDKey] != nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[topSDKey] == nil)

        // Next topHalf crosses .top into Mon Top -> lands in bottom facing half of full Mon Top (midY >= monTop.frame.midY).
        await harness.container.applySnapZone(.topHalf)
        let crossedFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wBot)?.frame)
        #expect(crossedFrame.midY >= monTop.frame.midY)
        #expect(crossedFrame.width >= monTop.frame.width * 0.4)
    }

    @Test("F23-06 (F23.3b & Legacy Disconnected Union): Global snapGap applies across Snap/BentoBox/TabbedLayout and legacy disconnected keys surface & forget")
    func globalSnapGapConsistencyAndLegacyDisconnectedUnion() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Mon A",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Mon B",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = M8AppTestHarness(displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 563
        let wB1 = WindowID(23401)
        let wB2 = WindowID(23402)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.f23gap", localizedName: "GapApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB1, pid: pid, title: "B1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2000, y: 40, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wB2, pid: pid, title: "B2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2800, y: 40, width: 700, height: 600))
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.activeNonMirroredMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 1 }))
        #expect(monitors.contains(where: { $0.displayID == 2 }))

        harness.container.preferencesStore.snapGap = 12
        try harness.container.displaySpacingConfig.setRule(
            DisplaySpacingRule(outerInsets: .zero, innerGap: 24),
            forStableKey: monA.stableKey
        )
        _ = await harness.container.monitorManager.notifyMetadataChanged()
        let refreshedMonB = try #require(harness.container.activeNonMirroredMonitors().first(where: { $0.displayID == 2 }))
        #expect(harness.container.effectiveLayoutSafeArea(for: refreshedMonB).gap == 12.0)

        // BentoBox retile on Display B (no per-display override) uses global snapGap = 12.0.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let fB1 = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wB1)?.frame)
        let fB2 = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wB2)?.frame)
        let leftB = min(fB1.maxX, fB2.maxX)
        let rightB = max(fB1.minX, fB2.minX)
        #expect(abs((rightB - leftB) - 12.0) <= 1.0)

        // TabbedLayout retile on Display B also uses global snapGap = 12.0.
        let stage1 = try #require(harness.container.stageManager.activeStage)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let tB1 = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wB1)?.frame)
        let tB2 = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wB2)?.frame)
        let tLeft = min(tB1.maxX, tB2.maxX)
        let tRight = max(tB1.minX, tB2.minX)
        #expect(abs((tRight - tLeft) - 12.0) <= 1.0)

        // Legacy disconnected display keys across all 5 stores surface in disconnectedKnownDisplays() and clean up.
        try harness.container.displaySpacingConfig.setRule(DisplaySpacingRule(outerInsets: .zero, innerGap: 16), forStableKey: "LEGACY-SPACING")
        try harness.container.monitorNicknameStore.setNickname("Legacy Nick", forStableKey: "LEGACY-NICK")
        harness.container.preferencesStore.displayModeOverrides = ["LEGACY-MODE": .bentoBox]
        harness.container.preferencesStore.pinnedDisplayKeys = ["LEGACY-PIN"]
        harness.container.preferencesStore.excludedDisplayKeys = ["LEGACY-EXCL"]

        let disconnectedKeys = Set(harness.container.continuityCoordinator.disconnectedKnownDisplays().map(\.displayKey))
        #expect(disconnectedKeys.isSuperset(of: ["LEGACY-SPACING", "LEGACY-NICK", "LEGACY-MODE", "LEGACY-PIN", "LEGACY-EXCL"]))

        harness.container.continuityCoordinator.forgetDisconnectedDisplay(displayKey: "LEGACY-NICK")
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: "LEGACY-NICK") == nil)
        harness.container.continuityCoordinator.forgetAllDisconnectedDisplays()
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: "LEGACY-SPACING") == nil)
        #expect(harness.container.preferencesStore.displayModeOverrides["LEGACY-MODE"] == nil)
        #expect(!harness.container.preferencesStore.pinnedDisplayKeys.contains("LEGACY-PIN"))
        #expect(!harness.container.preferencesStore.excludedDisplayKeys.contains("LEGACY-EXCL"))
    }

    @Test("F24-06: ShortcutActionRouter.saveCurrentWorkspace captures panes & browser denial outcomes and preview manifest exposes pane/window rows")
    func shortcutSaveWorkspaceAndManifestPreviewDetails() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pid: pid_t = 570
        let safariWin = WindowID(24601)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: safariWin, pid: pid, title: "Release Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pid)
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stage1 = try #require(harness.container.stageManager.activeStage)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        await harness.container.dispatchShortcutAction(.saveCurrentWorkspace)
        let saved = try #require(harness.container.savedSetupLibrary.allSetups().first)
        #expect(!saved.stages[0].panes.isEmpty)
        #expect(harness.container.settingsViewModel.deniedBrowserAutomationBundleIDs == ["com.apple.Safari"])

        let monitors = harness.container.activeNonMirroredMonitors()
        let manifest = SavedSetupLibrary.buildPreviewManifest(for: saved, connectedMonitors: monitors)
        let firstStage = try #require(manifest.stages.first)
        #expect(!firstStage.panes.isEmpty)
        #expect(firstStage.windows.first?.appName == "Safari")
        #expect(firstStage.windows.first?.title == "Release Notes")

        for lang in [AppLanguage.english, AppLanguage.simplifiedChinese] {
            let view = SavedSetupManifestPreviewView(manifest: manifest, language: lang)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 340, height: 260)
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test("F23-07 (P5.3 / P5.3b): Stage 1 native transition, clearLayoutState, and compatibility projection preserve Stage 2 per-display canvasBoundsOverrides")
    func stageOneNativeAndClearPreserveStageTwoPerDisplayCanvasBoundsOverrides() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Mon1",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Mon2",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = M8AppTestHarness(displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 571
        let w1 = WindowID(23701)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.p53", localizedName: "StageApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "S1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.activeNonMirroredMonitors()
        let mon1 = try #require(monitors.first(where: { $0.displayID == 1 }))
        let mon2 = try #require(monitors.first(where: { $0.displayID == 2 }))

        let s1 = try #require(harness.container.stageManager.activeStage)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        try harness.container.stageManager.setStageMode(id: s2.id, mode: .tabbedLayout)

        let s2Mon1Key = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: mon1.stableKey)
        let s2Mon2Key = AppContainer.StageDisplayKey(stageID: s2.id, displayKey: mon2.stableKey)
        let s2Mon1Bounds = PersistedRect(x: 0.0, y: 0.0, width: 0.5, height: 1.0)
        let s2Mon2Bounds = PersistedRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0)
        harness.container.canvasBoundsOverrideByStageDisplay[s2Mon1Key] = s2Mon1Bounds
        harness.container.canvasBoundsOverrideByStageDisplay[s2Mon2Key] = s2Mon2Bounds

        // Real-world flow (P5.3b): switch Stage 1 to .tabbedLayout, snap Mon1, then back to .native via shortcut.
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.applySnapZone(.leftHalf)
        let s1Mon1Key = AppContainer.StageDisplayKey(stageID: s1.id, displayKey: mon1.stableKey)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s1Mon1Key] != nil)

        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s1Mon1Key] == nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon1Key] == s2Mon1Bounds)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon2Key] == s2Mon2Bounds)

        // Direct clearLayoutState(forStageID: s1.id) (P5.3): must leave Stage 2's per-display bounds intact.
        harness.container.canvasBoundsOverrideByStageDisplay[s1Mon1Key] = PersistedRect(x: 0.25, y: 0.0, width: 0.5, height: 1.0)
        harness.container.clearLayoutState(forStageID: s1.id)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s1Mon1Key] == nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon1Key] == s2Mon1Bounds)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon2Key] == s2Mon2Bounds)

        // Compatibility projection mutation/removal for s1 must never clobber s2's distinct per-display entries.
        harness.container.canvasBoundsOverrideByStage[s1.id] = PersistedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon1Key] == s2Mon1Bounds)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon2Key] == s2Mon2Bounds)
        harness.container.canvasBoundsOverrideByStage.removeValue(forKey: s1.id)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s1Mon1Key] == nil)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon1Key] == s2Mon1Bounds)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[s2Mon2Key] == s2Mon2Bounds)
    }

    @Test("F23-08 (DragDropCoordinator): handlePresetRemovePane on secondary monitor uses that monitor's canvasBoundsOverride")
    func handlePresetRemovePaneUsesSecondaryMonitorCanvasBoundsOverride() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Mon1",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Mon2",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = M8AppTestHarness(displays: displays)
        defer { harness.cleanup() }

        let pid: pid_t = 572
        let wMon2 = WindowID(23801)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.rmpane", localizedName: "PaneApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMon2, pid: pid, title: "Mon2Win", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2000, y: 60, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.activeNonMirroredMonitors()
        let mon1 = try #require(monitors.first(where: { $0.displayID == 1 }))
        let mon2 = try #require(monitors.first(where: { $0.displayID == 2 }))
        let s1 = try #require(harness.container.stageManager.activeStage)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: s1.id, persist: true)
        let mon1Bounds = PersistedRect(x: 0.0, y: 0.0, width: 0.5, height: 1.0)
        let mon2Bounds = PersistedRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0)
        harness.container.canvasBoundsOverrideByStageDisplay[AppContainer.StageDisplayKey(stageID: s1.id, displayKey: mon1.stableKey)] = mon1Bounds
        harness.container.canvasBoundsOverrideByStageDisplay[AppContainer.StageDisplayKey(stageID: s1.id, displayKey: mon2.stableKey)] = mon2Bounds

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let mon2OverlayPaneID = try #require(
            harness.container.overlayToRealPaneID.first(where: { $0.value.displayKey == mon2.stableKey })?.key
        )
        await harness.container.handlePresetRemovePane(paneID: mon2OverlayPaneID)

        let updatedPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1.id))
        #expect(updatedPreset.rootNode.paneCount == 1)
        #expect(updatedPreset.canvasBounds == mon2Bounds)
    }
}
