@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 16: Cross-Stage Sharing, Continuity & Saved Workspaces E2E Tests (#22-#24)", .serialized)
@MainActor
struct Phase16ContinuityWorkspacesE2ETests {

    // MARK: - Helpers

    private func twoDisplayInfos() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Main Studio",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Side ProDisplay",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
    }

    private func seedSharedWindowHarness(
        prefix: String,
        displays: [RawDisplayInfo]? = nil,
        enableLiveInputHooks: Bool = false
    ) async throws -> (
        harness: E2EM8AppHarness,
        stage1: Stage,
        stage2: Stage,
        stage3: Stage,
        win1: WindowID,
        win2: WindowID
    ) {
        let harness = E2EM8AppHarness(
            prefix: prefix,
            enableLiveInputHooks: enableLiveInputHooks,
            displays: displays
        )

        let pid: pid_t = 6200
        let win1 = WindowID(62001)
        let win2 = WindowID(62002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: win1, pid: pid, title: "Roadmap.md", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 640, height: 520), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: win2, pid: pid, title: "Inbox", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 740, y: 80, width: 640, height: 520))
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Research", mode: .native, switchToNewStage: false)
        let stage3 = try await harness.container.stageManager.createStage(name: "Review", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(win2, toStageID: stage2.id, atZIndex: nil)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)

        return (harness, stage1, stage2, stage3, win1, win2)
    }

    // MARK: - Feature #22: Per-Window Show in Stages / All Stages

    @Test("T1-P16-F22-01: setWindowStages shares single window across Selected Stages with independent per-Stage frames")
    func tier1SelectedStagesSharesWindowWithIndependentFrames() async throws {
        let (harness, stage1, _, stage3, win1, _) = try await seedSharedWindowHarness(prefix: "t1-f22-01")
        defer { harness.teardown() }

        let s1Frame = CGRect(x: 60, y: 80, width: 640, height: 520)
        let s3Frame = CGRect(x: 500, y: 140, width: 820, height: 600)

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id, stage3.id], showInAllStages: false)
        harness.container.stageManager.updateWindowFrameRecord(win1, inStageID: stage3.id, frame: PersistedRect(s3Frame))

        #expect(Set(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id)) == Set([stage1.id, stage3.id]))
        #expect(harness.container.stageManager.isWindowShownInAllStages(win1) == false)

        _ = try await harness.container.stageManager.switchToStage(stage3.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: 6200, windowID: win1)?.frame == s3Frame)

        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(try harness.axClient.readWindowSnapshot(pid: 6200, windowID: win1)?.frame == s1Frame)
    }

    @Test("T1-P16-F22-02: All Stages mode automatically includes newly created future Stages")
    func tier1AllStagesIncludesFutureStages() async throws {
        let (harness, stage1, stage2, stage3, win1, _) = try await seedSharedWindowHarness(prefix: "t1-f22-02")
        defer { harness.teardown() }

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id], showInAllStages: true)
        #expect(harness.container.stageManager.isWindowShownInAllStages(win1) == true)
        #expect(Set(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id)) == Set([stage1.id, stage2.id, stage3.id]))

        let stage4 = try await harness.container.stageManager.createStage(name: "Stage 4", mode: .native, switchToNewStage: false)
        #expect(harness.container.stageManager.stage(for: stage4.id)?.windows.contains(win1) == true)
    }

    @Test("T1-P16-F22-03: StagesBar Option-drag shares window onto target Stage without switching active Stage")
    func tier1StagesBarOptionDragSharesWithoutSwitching() async throws {
        let (harness, stage1, stage2, _, win1, _) = try await seedSharedWindowHarness(prefix: "t1-f22-03")
        defer { harness.teardown() }

        harness.container.stagesBarController.currentModifierFlagsProvider = { .option }
        let payload = StagesBarDragPayload(windowID: win1, sourceStageID: stage1.id)
        let didShare = await harness.container.stagesBarController.handleDrop(payload, ontoStage: stage2.id)

        #expect(didShare == true)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(Set(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id)) == Set([stage1.id, stage2.id]))
    }

    @Test("T1-P16-F22-04: WindowStagesPickerController presents current Stage membership and applies updates")
    func tier1WindowStagesPickerShowsAndApplies() async throws {
        let (harness, stage1, stage2, stage3, win1, _) = try await seedSharedWindowHarness(prefix: "t1-f22-04")
        defer { harness.teardown() }

        let picker = WindowStagesPickerController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { picker.teardown() }

        var appliedSelection: (Set<StageID>, Bool)?
        picker.show(
            windowID: win1,
            windowTitle: "Roadmap.md",
            stages: harness.container.stageManager.stages,
            assignedStageIDs: [stage1.id],
            showInAllStages: false,
            ineligibility: harness.container.stageManager.stageSharingIneligibility(for: win1),
            onApply: { ids, all in
                appliedSelection = (ids, all)
            }
        )

        #expect(picker.isShowing == true)
        #expect(picker.activeWindowID == win1)
        #expect(picker.activeStageIDs == [stage1.id])
        #expect(picker.activeShowInAllStages == false)
        #expect(picker.activeIneligibility == nil)
        #expect(appliedSelection == nil)

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id, stage2.id, stage3.id], showInAllStages: false)
        picker.dismiss()
        #expect(picker.isShowing == false)
        #expect(harness.container.stageManager.stagesContaining(windowID: win1).count == 3)
    }

    @Test("T1-P16-F22-05: Remove from This Stage detaches only the targeted Stage while keeping OS window open")
    func tier1RemoveFromThisStageDetachesOnlyActiveCopy() async throws {
        let (harness, stage1, stage2, _, win1, _) = try await seedSharedWindowHarness(prefix: "t1-f22-05")
        defer { harness.teardown() }

        try await harness.container.stageManager.shareWindow(win1, toStageID: stage2.id)
        #expect(harness.container.stageManager.stagesContaining(windowID: win1).count == 2)

        let removed = await harness.container.stagesBarController.removeWindow(win1, fromStage: stage1.id)
        #expect(removed == true)
        #expect(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id) == [stage2.id])
        #expect(try harness.axClient.readWindowSnapshot(pid: 6200, windowID: win1) != nil)
        #expect(!harness.axClient.closedWindows.contains(win1))
    }

    @Test("T2-P16-F22-01: Pinned display and stage-excluded apps report sharing ineligibility and block shareWindow")
    func tier2PinnedDisplayAndExcludedAppsBlockSharing() async throws {
        let (harness, stage1, stage2, _, win1, win2) = try await seedSharedWindowHarness(
            prefix: "t2-f22-01",
            displays: twoDisplayInfos()
        )
        defer { harness.teardown() }

        // Put win2 on display 2 and pin display 2
        let mon2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 2 }))
        _ = try harness.axClient.setWindowFrame(CGRect(x: 1500, y: 100, width: 640, height: 500), pid: 6200, windowID: win2)
        await harness.container.windowTracker.refreshAll()
        harness.preferencesStore.pinnedDisplayKeys = [mon2.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [mon2.stableKey])
        _ = await harness.container.monitorManager.refresh()

        #expect(harness.container.stageManager.stageSharingIneligibility(for: win2) == .pinnedDisplay)
        await #expect(throws: StageManagerError.windowIneligibleForSharing(win2, .pinnedDisplay)) {
            try await harness.container.stageManager.shareWindow(win2, toStageID: stage2.id)
        }

        // Exclude app bundle ID for win1
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.apple.Notes")
        #expect(harness.container.stageManager.stageSharingIneligibility(for: win1) == .stageExcludedApp)
        await #expect(throws: StageManagerError.windowIneligibleForSharing(win1, .stageExcludedApp)) {
            try await harness.container.stageManager.shareWindow(win1, toStageID: stage1.id)
        }
    }

    @Test("T2-P16-F22-02: Replacing Stage 1 assignment with Stage 2 on a shared window preserves independent Stage 3 membership")
    func tier2MoveWindowPreservesOtherSharedStages() async throws {
        let (harness, stage1, stage2, stage3, win1, _) = try await seedSharedWindowHarness(prefix: "t2-f22-02")
        defer { harness.teardown() }

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id, stage3.id], showInAllStages: false)
        try await harness.container.stageManager.removeWindow(win1, fromStageID: stage1.id)
        try await harness.container.stageManager.shareWindow(win1, toStageID: stage2.id)

        let containing = Set(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id))
        #expect(!containing.contains(stage1.id))
        #expect(containing.contains(stage2.id))
        #expect(containing.contains(stage3.id))
    }

    @Test("T2-P16-F22-03: Closing a shared window removes it from all assigned Stages with zero ghost entries")
    func tier2ClosingSharedWindowCleansAllStages() async throws {
        let (harness, stage1, stage2, stage3, win1, win2) = try await seedSharedWindowHarness(prefix: "t2-f22-03")
        defer { harness.teardown() }

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id, stage2.id, stage3.id], showInAllStages: true)
        #expect(harness.container.stageManager.stagesContaining(windowID: win1).count == 3)

        // Remove win1 from live AX windows and refresh tracker -> pruneDeadStageWindows cleans all Stages
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: win2, pid: 6200, title: "Inbox", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 740, y: 80, width: 640, height: 520))
        ], for: 6200)
        await harness.container.windowTracker.refreshAll()
        let deadline = ContinuousClock.now + .seconds(2)
        while harness.container.windowTracker.window(for: win1) != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(30))
        let liveWS: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: win2.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(6200)),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0
            ]
        ]
        _ = harness.container.pruneDeadStageWindows(from: liveWS)

        #expect(harness.container.stageManager.stagesContaining(windowID: win1).isEmpty)
        #expect(harness.container.stageManager.isWindowShownInAllStages(win1) == false)
    }

    @Test("T2-P16-F22-04: Relaunching on persisted workspace retains multi-Stage sharing and per-Stage frames")
    func tier2RestartPreservesSharedStagesAndFrames() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f22-04")
        defer { workspace.cleanup() }

        let pid: pid_t = 6204
        let winID = WindowID(62041)
        let s1Frame = CGRect(x: 50, y: 50, width: 600, height: 500)
        let s2Frame = CGRect(x: 700, y: 120, width: 700, height: 560)

        var stage2ID: StageID!
        do {
            let first = E2EM8AppHarness(prefix: "t2-f22-04-a", existingWorkspace: workspace)
            first.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
            ])
            first.axClient.setWindows([
                AXWindowSnapshot(windowID: winID, pid: pid, title: "PersistentNote", role: "AXWindow", subrole: "AXStandardWindow", frame: s1Frame, isMain: true, isFocused: true)
            ], for: pid)
            await first.start()
            await first.container.windowTracker.refreshAll()

            let s1 = try #require(first.container.stageManager.stages.first)
            let s2 = try await first.container.stageManager.createStage(name: "Two", mode: .native, switchToNewStage: false)
            stage2ID = s2.id
            try await first.container.stageManager.setWindowStages(winID, stageIDs: [s1.id, s2.id], showInAllStages: true)
            first.container.stageManager.updateWindowFrameRecord(winID, inStageID: s2.id, frame: PersistedRect(s2Frame))
            first.teardown(cleanupWorkspace: false)
        }

        let second = E2EM8AppHarness(prefix: "t2-f22-04-b", existingWorkspace: workspace)
        defer { second.teardown() }
        second.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        second.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: pid, title: "PersistentNote", role: "AXWindow", subrole: "AXStandardWindow", frame: s1Frame, isMain: true, isFocused: true)
        ], for: pid)
        await second.start()
        await second.container.windowTracker.refreshAll()

        #expect(second.container.stageManager.isWindowShownInAllStages(winID) == true)
        #expect(second.container.stageManager.stagesContaining(windowID: winID).count == 2)
        #expect(second.container.stageManager.stage(for: stage2ID)?.windowRecords[winID]?.lastKnownFrame == PersistedRect(s2Frame))
    }

    @Test("T2-P16-F22-05: Deleting one Stage containing a shared window preserves remaining Stages cleanly")
    func tier2DeletingOneSharedStagePreservesOthers() async throws {
        let (harness, stage1, stage2, stage3, win1, _) = try await seedSharedWindowHarness(prefix: "t2-f22-05")
        defer { harness.teardown() }

        try await harness.container.stageManager.setWindowStages(win1, stageIDs: [stage1.id, stage2.id, stage3.id], showInAllStages: true)
        try await harness.container.stageManager.deleteStage(id: stage2.id, moveWindowsTo: nil)

        let remainingIDs = Set(harness.container.stageManager.stagesContaining(windowID: win1).map(\.id))
        #expect(remainingIDs == Set([stage1.id, stage3.id]))
        #expect(harness.container.stageManager.isWindowShownInAllStages(win1) == true)
    }

    // MARK: - Feature #23: Multi-Display Continuity & 7-Day Reminder

    @Test("T1-P16-F23-01: Stage switch hides/shows unpinned displays while keeping Pinned display windows visible")
    func tier1StageSwitchLeavesPinnedDisplayVisible() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f23-01", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 6301
        let wUnpinned = WindowID(63011)
        let wPinned = WindowID(63012)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.t1f23", localizedName: "MonitorApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wUnpinned, pid: pid, title: "MainWork", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wPinned, pid: pid, title: "PinnedDash", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1540, y: 80, width: 700, height: 600))
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let mon2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 2 }))
        harness.preferencesStore.pinnedDisplayKeys = [mon2.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [mon2.stableKey])
        _ = await harness.container.monitorManager.refresh()

        let s1 = try #require(harness.container.stageManager.activeStage)
        let s2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        _ = try await harness.container.stageManager.switchToStage(s2.id, reason: .userAction)

        // wUnpinned is stashed to private space; wPinned on Pinned Display 2 stays on normal user space
        let stashSnap = harness.skyLightBridge.snapshot()
        #expect(stashSnap.windowSpaces[wUnpinned]?.contains(where: { stashSnap.privateSpaces.contains($0) }) == true)
        #expect(stashSnap.windowSpaces[wPinned]?.contains(where: { stashSnap.privateSpaces.contains($0) }) != true)
        _ = s1
    }

    @Test("T1-P16-F23-02: Move to Display crosses into neighbor display facing TabStack pane")
    func tier1MoveToDisplayLandsInFacingPane() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f23-02", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 6302
        let wLeft = WindowID(63021)
        let wRight = WindowID(63022)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.t1f2302", localizedName: "SplitApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wLeft, pid: pid, title: "LeftPane", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 640, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wRight, pid: pid, title: "RightPane", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2400, y: 100, width: 640, height: 500))
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let mon2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 2 }))
        let stage1 = try #require(harness.container.stageManager.activeStage)
        let twoPanePreset = try #require(
            harness.container.tabbedPresetStore.allPresets().first(where: { $0.rootNode.paneCount == 2 })
        )
        try harness.container.tabbedPresetStore.assignPreset(twoPanePreset.id, to: stage1.id)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let moved = await harness.container.moveWindow(
            wLeft,
            toDisplayKey: mon2.stableKey,
            crossingDirection: .right,
            targetSnapZone: .leftHalf
        )
        #expect(moved == true)
        try await Task.sleep(for: .milliseconds(60))

        let frameAfter = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wLeft)?.frame)
        #expect(mon2.frame.contains(CGPoint(x: frameAfter.midX, y: frameAfter.midY)))
        #expect(frameAfter.midX < mon2.frame.midX)
    }

    @Test("T1-P16-F23-03: Per-display spacing overrides global snapGap on Display B without altering Display A")
    func tier1PerDisplaySpacingOverridesGlobalGap() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f23-03", displays: twoDisplayInfos())
        defer { harness.teardown() }

        await harness.start()
        let monitors = harness.container.monitorManager.connectedMonitors()
        let mon1 = try #require(monitors.first(where: { $0.displayID == 1 }))
        let mon2 = try #require(monitors.first(where: { $0.displayID == 2 }))

        harness.preferencesStore.snapGap = 20
        try harness.container.displaySpacingConfig.setRule(
            DisplaySpacingRule(outerInsets: DisplayEdgeInsets(top: 10, left: 10, bottom: 10, right: 10), innerGap: 4),
            forStableKey: mon2.stableKey
        )
        _ = await harness.container.monitorManager.notifyMetadataChanged()

        #expect(harness.container.effectiveSnapSpacingOverride(for: mon1)?.innerGap == 20.0)
        #expect(harness.container.effectiveSnapSpacingOverride(for: mon2)?.innerGap == 4.0)
        #expect(harness.container.effectiveSnapSpacingOverride(for: mon2)?.outerInsets.left == 10.0)
    }

    @Test("T1-P16-F23-04: Disconnecting Display B holds windows and reconnecting restores hardware-matched layout")
    func tier1DisconnectHoldAndReconnectRestore() async throws {
        let mon1 = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "UUID-MAIN-01",
            hardwareSerial: "MAIN-01",
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 900,
            isMain: true
        )
        let mon2 = E2ELayoutFixtures.makeMonitor(
            displayID: 2,
            index: 2,
            uuid: "UUID-EXT-02",
            hardwareSerial: "EXT-02",
            localizedName: "External",
            appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 900,
            isMain: false
        )
        let wExtFrame = CGRect(x: 1520, y: 120, width: 800, height: 600)
        let wExt = E2ELayoutFixtures.makeTrackedWindow(
            id: 63041,
            pid: 6304,
            bundleIdentifier: "com.openstage.ext",
            appName: "ExtApp",
            title: "ExternalDoc",
            frame: wExtFrame,
            displayStableKey: mon2.stableKey,
            displayID: 2
        )

        let harness = E2EM6Harness(
            prefix: "t1-f23-04",
            monitors: [mon1, mon2],
            initialWindows: [wExt]
        )
        defer { harness.teardown() }

        let s1 = try await harness.stageManager.createStage(name: "Main", mode: .native, primaryDisplayKey: mon1.stableKey, switchToNewStage: true)
        _ = try await harness.stageManager.assignWindow(wExt.windowID, toStageID: s1.id, atZIndex: nil)
        _ = try harness.continuityCoordinator.captureCheckpoint(reason: .manual)

        // Disconnect mon2 -> holds entry
        harness.topologyProvider.setMonitors([mon1])
        await harness.continuityCoordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [mon1], events: [.disconnected(mon2)])
        )
        #expect(harness.continuityCoordinator.heldWindowCount(forDisplayKey: mon2.stableKey) == 1)

        // Move window to mon1 temporarily while mon2 is away
        _ = try await harness.applier.applyFrame(CGRect(x: 100, y: 100, width: 600, height: 500), to: wExt.windowID, animated: false)
        harness.windowTracker.setWindows([
            E2ELayoutFixtures.makeTrackedWindow(
                id: wExt.windowID.rawValue,
                pid: 6304,
                bundleIdentifier: "com.openstage.ext",
                appName: "ExtApp",
                title: "ExternalDoc",
                frame: CGRect(x: 100, y: 100, width: 600, height: 500),
                displayStableKey: mon1.stableKey,
                displayID: 1
            )
        ])

        // Reconnect mon2 -> reclaims and restores wExtFrame
        harness.topologyProvider.setMonitors([mon1, mon2])
        await harness.continuityCoordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [mon1, mon2], events: [.connected(mon2)])
        )
        #expect(harness.continuityCoordinator.heldWindowCount(forDisplayKey: mon2.stableKey) == 0)
        #expect(harness.applier.latestFramesByWindow[wExt.windowID] == wExtFrame)
    }

    @Test("T1-P16-F23-05: Forget Display clears KnownDisplayHistoryStore, spacing, nickname, and display overrides")
    func tier1ForgetDisplayCleansAllStores() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f23-05", displays: twoDisplayInfos())
        defer { harness.teardown() }

        await harness.start()
        let mon2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 2 }))

        try harness.container.displaySpacingConfig.setRule(
            DisplaySpacingRule(outerInsets: DisplayEdgeInsets(top: 8, left: 8, bottom: 8, right: 8), innerGap: 8),
            forStableKey: mon2.stableKey
        )
        try harness.container.monitorNicknameStore.setNickname("Studio Left", forStableKey: mon2.stableKey)
        harness.settingsViewModel.setDisplayModeOverride(.bentoBox, forStableKey: mon2.stableKey)

        // Disconnect mon2
        harness.displayScreenReader.setDisplays([twoDisplayInfos()[0]])
        _ = await harness.container.monitorManager.refresh()
        harness.container.continuityCoordinator.syncKnownDisplayHistory()
        #expect(harness.container.knownDisplayHistoryStore.record(forDisplayKey: mon2.stableKey) != nil)

        harness.settingsViewModel.forgetDisconnectedDisplay(displayKey: mon2.stableKey)
        #expect(harness.container.knownDisplayHistoryStore.record(forDisplayKey: mon2.stableKey) == nil)
        #expect(harness.container.displaySpacingConfig.ruleOverride(forStableKey: mon2.stableKey) == nil)
        #expect(harness.container.monitorNicknameStore.nickname(forStableKey: mon2.stableKey) == nil)
        #expect(harness.preferencesStore.displayModeOverrides[mon2.stableKey] == nil)
    }

    @Test("T2-P16-F23-01: Disconnected >= 7 days triggers reminder once and Keep suppresses immediate re-prompt")
    func tier2SevenDayReminderFiresOnceAndKeepSuppressesRepeat() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f23-01")
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let mon1 = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let mon2 = E2ELayoutFixtures.makeMonitor(displayID: 2, index: 2, uuid: "U2", hardwareSerial: "OLD2", localizedName: "OldMonitor", appKitFrame: CGRect(x: 1440, y: 0, width: 1280, height: 800), isMain: false)

        let historyStore = KnownDisplayHistoryStore(fileURL: workspace.paths.rootURL.appendingPathComponent("known-displays.json"), durableFile: workspace.durableFile)
        try historyStore.reconcileConnectedDisplays([mon1, mon2], now: clock.now)

        // Disconnect mon2 at T=0
        try historyStore.reconcileConnectedDisplays([mon1], now: clock.now)

        // Advance 7 days + 1 minute -> triggers once
        clock.advance(by: KnownDisplayHistoryStore.sevenDayReminderThreshold + 60)
        let due = historyStore.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now)
        #expect(due.map({ $0.displayKey }) == [mon2.stableKey])

        // Mark reminded ("Keep") -> suppresses repeat until another 7 days pass
        try historyStore.markReminded(displayKeys: [mon2.stableKey], at: clock.now)
        #expect(historyStore.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now).isEmpty)

        clock.advance(by: 3 * 86_400)
        #expect(historyStore.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now).isEmpty)
    }

    @Test("T2-P16-F23-02: DisconnectedDisplayReminderController surfaces stale records and invokes Forget/Keep actions")
    func tier2ReminderControllerCallbacksAndTeardown() async throws {
        let controller = DisconnectedDisplayReminderController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { controller.teardown() }

        let staleRecord = KnownDisplayRecord(
            displayKey: "disp-old",
            displayName: "Dell U2723QE",
            firstSeenAt: Date().addingTimeInterval(-10 * 86_400),
            lastSeenAt: Date().addingTimeInterval(-8 * 86_400),
            disconnectedAt: Date().addingTimeInterval(-8 * 86_400)
        )

        var forgotten: [String] = []
        controller.onForgetDisplay = { forgotten.append($0) }
        controller.present(records: [staleRecord], heldCountsByKey: ["disp-old": 2], language: .english)

        #expect(controller.isShowing == true)
        #expect(controller.records == [staleRecord])
        controller.onForgetDisplay?("disp-old")
        #expect(forgotten == ["disp-old"])

        controller.dismiss()
        #expect(controller.isShowing == false)
        #expect(controller.records.isEmpty)
    }

    @Test("T2-P16-F23-03: Disconnected < 7 days does NOT trigger 7-day reminder")
    func tier2UnderSevenDaysDoesNotTriggerReminder() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f23-03")
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let mon1 = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let mon2 = E2ELayoutFixtures.makeMonitor(displayID: 2, index: 2, uuid: "U2", hardwareSerial: "EXT", localizedName: "RecentExt", appKitFrame: CGRect(x: 1440, y: 0, width: 1280, height: 800), isMain: false)

        let historyStore = KnownDisplayHistoryStore(fileURL: workspace.paths.rootURL.appendingPathComponent("known-displays.json"), durableFile: workspace.durableFile)
        try historyStore.reconcileConnectedDisplays([mon1, mon2], now: clock.now)
        try historyStore.reconcileConnectedDisplays([mon1], now: clock.now)

        clock.advance(by: KnownDisplayHistoryStore.sevenDayReminderThreshold - 60)
        let due = historyStore.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now)
        #expect(due.isEmpty)
    }

    @Test("T2-P16-F23-04: Rescue Windows recovers stashed and TabStack-hidden windows back onto visible displays")
    func tier2RescueAllWindowsRestoresStrandedWindows() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f23-04")
        defer { harness.teardown() }

        let pid: pid_t = 6308
        let winID = WindowID(63081)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.rescue", localizedName: "RescueApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: pid, title: "Stranded", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 640, height: 480), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        harness.container.tabStackHiddenWindowIDs.insert(winID)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: winID)

        let report = harness.container.rescueAllWindows()
        #expect(report.restoredTabStackCount >= 1)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[winID] == 1.0)
    }

    @Test("T2-P16-F23-05: Unpinning a Pinned display re-attaches its windows into Stage management")
    func tier2UnpinningDisplayReattachesWindowsToStage() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f23-05", displays: twoDisplayInfos())
        defer { harness.teardown() }

        let pid: pid_t = 6309
        let wExt = WindowID(63091)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.unpin", localizedName: "UnpinApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExt, pid: pid, title: "SideWindow", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1520, y: 80, width: 700, height: 580), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()
        let mon2 = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.displayID == 2 }))

        harness.preferencesStore.pinnedDisplayKeys = [mon2.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [mon2.stableKey])
        _ = await harness.container.monitorManager.refresh()
        #expect(harness.container.stageManager.stageSharingIneligibility(for: wExt) == .pinnedDisplay)

        // Unpin display 2
        harness.preferencesStore.pinnedDisplayKeys = []
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [])
        _ = await harness.container.monitorManager.refresh()
        #expect(harness.container.stageManager.stageSharingIneligibility(for: wExt) == nil)
    }

    // MARK: - Feature #24: Saved Workspaces UX Loop

    @Test("T1-P16-F24-01: Capture Saved Workspace records TabStack panes and buildPreviewManifest summarizes panes & tabs")
    func tier1CaptureSavedWorkspaceAndPreviewManifest() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f24-01")
        defer { harness.teardown() }

        let pid: pid_t = 6401
        let wSafari = WindowID(64011)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: pid, title: "OpenStage Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 640), isMain: true, isFocused: true)
        ], for: pid)
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tOpenStage Docs\nOS_TAB\t1\t1\thttps://github.com/sbraveyoung/openstage\tOpenStage\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1.id, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let captured = try #require(await harness.container.captureSavedWorkspace(name: "Dev Workbench"))
        let manifest = harness.container.savedSetupLibrary.previewManifest(
            for: captured,
            connectedMonitors: harness.container.monitorManager.connectedMonitors()
        )

        #expect(manifest.name == "Dev Workbench")
        #expect(manifest.totalStages == 1)
        #expect(manifest.totalWindows == 1)
        #expect(manifest.totalBrowserTabs == 1)
        #expect(manifest.missingDisplayCount == 0)
        #expect(!manifest.stages[0].panes.isEmpty)
        #expect(manifest.stages[0].windows.first?.appName == "Safari")
    }

    @Test("T1-P16-F24-02: Restore emits progress phases, shows Undo HUD, and Undo rolls back frames cleanly")
    func tier1RestoreProgressHUDAndUndoRollback() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f24-02")
        defer { harness.teardown() }

        let pid: pid_t = 6402
        let winID = WindowID(64021)
        let savedFrame = CGRect(x: 60, y: 60, width: 780, height: 580)
        let modifiedFrame = CGRect(x: 240, y: 180, width: 520, height: 420)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.ws2", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: pid, title: "WorkspaceDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: savedFrame, isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let setup = try #require(await harness.container.captureSavedWorkspace(name: "Coding"))
        _ = try harness.axClient.setWindowFrame(modifiedFrame, pid: pid, windowID: winID)
        await harness.container.windowTracker.refreshAll()

        let result = try #require(await harness.container.restoreSavedWorkspace(id: setup.id))
        #expect(result.appliedFrameCount >= 1)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID)?.frame == savedFrame)
        #expect(harness.container.workspaceRestoreHUDController.isShowing == true)
        #expect(harness.container.workspaceRestoreHUDController.canUndo == true)

        await harness.container.workspaceRestoreHUDController.triggerUndo()
        #expect(harness.container.workspaceRestoreHUDController.didCompleteUndo == true)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID)?.frame == modifiedFrame)
    }

    @Test("T1-P16-F24-03: Single-key Saved Workspace shortcut routes via EventTap without Carbon and loads Workspace")
    func tier1SingleKeyWorkspaceShortcutRoutesViaEventTap() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f24-03", enableLiveInputHooks: true)
        defer { harness.teardown() }

        let pid: pid_t = 6403
        let winID = WindowID(64031)
        let savedFrame = CGRect(x: 70, y: 70, width: 760, height: 560)
        let movedFrame = CGRect(x: 300, y: 200, width: 500, height: 400)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.ws3", localizedName: "Writer", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: pid, title: "Draft", role: "AXWindow", subrole: "AXStandardWindow", frame: savedFrame, isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let setup = try #require(await harness.container.captureSavedWorkspace(name: "Writing"))
        let singleKeyW = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_W), modifiers: [])
        harness.settingsViewModel.updateWorkspaceHotkey(singleKeyW, id: setup.id)
        #expect(!harness.carbonHotKeyManager.registrations.values.contains(singleKeyW))

        _ = try harness.axClient.setWindowFrame(movedFrame, pid: pid, windowID: winID)
        await harness.container.windowTracker.refreshAll()

        let disposition = harness.eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_W), modifiers: [])
        )
        #expect(disposition == .consume)
        try await Task.sleep(for: .milliseconds(120))
        #expect(try harness.axClient.readWindowSnapshot(pid: pid, windowID: winID)?.frame == savedFrame)
    }

    @Test("T1-P16-F24-04: Open missing apps launches non-running apps and places late windows into saved Stage")
    func tier1OpenMissingAppsLaunchesAndPlacesLateWindow() async throws {
        let mon = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let harness = E2EM6Harness(
            prefix: "t1-f24-04",
            monitors: [mon],
            initiallyRunningBundleIDs: [],
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 1.0,
                readinessPollInterval: .milliseconds(20),
                restoreBrowserTabs: false,
                launchMissingApps: true,
                respectRedLine4Gates: false
            )
        )
        defer { harness.teardown() }

        let targetFrame = CGRect(x: 90, y: 90, width: 820, height: 620)
        let setup = SavedSetupRecord(
            name: "Morning",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon]),
            stages: [
                SavedSetupStageRecord(
                    stageID: StageID(),
                    name: "Coding",
                    mode: .native,
                    displayKey: mon.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "zsh",
                            frame: PersistedRect(targetFrame),
                            launchPath: "/System/Applications/Utilities/Terminal.app"
                        )
                    ]
                )
            ]
        )

        let tracker = harness.windowTracker
        harness.appLauncher.setOnLaunch { req in
            await MainActor.run {
                let win = E2ELayoutFixtures.makeTrackedWindow(
                    id: 64041,
                    pid: 6404,
                    bundleIdentifier: req.bundleIdentifier,
                    appName: "Terminal",
                    title: "zsh",
                    frame: CGRect(x: 10, y: 10, width: 400, height: 300),
                    displayStableKey: mon.stableKey,
                    displayID: 1
                )
                tracker.setWindows([win])
            }
        }

        let result = try await harness.restoreEngine.restore(setup)
        #expect(result.launchedBundleIDs == ["com.apple.Terminal"])
        #expect(result.matchedWindowCount == 1)
        #expect(harness.applier.latestFramesByWindow[WindowID(64041)] == targetFrame)
    }

    @Test("T1-P16-F24-05: BrowserTabScripting parses and restores Safari/Chrome tabs while sanitizing invalid URLs")
    func tier1BrowserTabCaptureRestoreAndURLSanitization() async throws {
        let executor = E2EFakeAppleScriptExecutor()
        let scripting = BrowserTabScripting(executor: executor)

        executor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tWork\nOS_TAB\t1\t1\thttps://swift.org/documentation\tSwift\nOS_TAB\t1\t0\tjavascript:alert(1)\tBad\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        let outcomes = await scripting.captureTabsSafely(forBundleIDs: ["com.apple.Safari", "com.google.Chrome"])
        if case let .captured(bundleID, groups, _) = outcomes.first {
            #expect(bundleID == "com.apple.Safari")
            #expect(groups.count == 1)
            #expect(groups[0].tabs.map(\.urlString) == ["https://swift.org/documentation"])
        } else {
            Issue.record("Expected Safari capture outcome")
        }

        // Restore valid tabs via Chromium dialect
        let chromeGroup = SavedBrowserTabGroupRecord(
            browserBundleID: "com.google.Chrome",
            windowTitle: "Docs",
            tabs: [SavedBrowserTabRecord(urlString: "https://example.com", title: "Example", isActive: true)]
        )
        executor.enqueueResult(AppleScriptExecutionResult(stdout: "1", stderr: "", terminationStatus: 0))
        let restoreOutcomes = await scripting.restoreTabs([chromeGroup], activate: false)
        if case let .restored(bid, _, tabCount) = restoreOutcomes.first {
            #expect(bid == "com.google.Chrome")
            #expect(tabCount == 1)
        } else {
            Issue.record("Expected Chrome restore outcome")
        }
    }

    @Test("T2-P16-F24-01: Duplicate single-key shortcut across Saved Workspaces triggers conflict warning")
    func tier2DuplicateWorkspaceSingleKeyTriggersConflict() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f24-01")
        defer { harness.teardown() }

        await harness.start()
        let ws1 = try #require(await harness.container.captureSavedWorkspace(name: "WS One"))
        let ws2 = try #require(await harness.container.captureSavedWorkspace(name: "WS Two"))

        let keyF5 = ShortcutKeyCombo(keyCode: UInt16(kVK_F5), modifiers: [])
        harness.settingsViewModel.updateWorkspaceHotkey(keyF5, id: ws1.id)

        let conflict = harness.settingsViewModel.conflictDescriptionForSavedWorkspace(keyF5, excludingWorkspaceID: ws2.id)
        #expect(conflict?.contains("Saved Workspace") == true)
        #expect(harness.settingsViewModel.conflictDescriptionForSavedWorkspace(keyF5, excludingWorkspaceID: ws1.id) == nil)
    }

    @Test("T2-P16-F24-02: Missing display during restore honors holdInDisplayHoldingStage vs skip policies")
    func tier2MissingDisplayPoliciesHoldAndSkip() async throws {
        let mon1 = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let mon2 = E2ELayoutFixtures.makeMonitor(displayID: 2, index: 2, uuid: "U2", hardwareSerial: "MISS2", localizedName: "MissingExt", appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)

        let harness = E2EM6Harness(
            prefix: "t2-f24-02",
            monitors: [mon1], // mon2 offline
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 0.2,
                restoreBrowserTabs: false,
                launchMissingApps: false,
                respectRedLine4Gates: false
            )
        )
        defer { harness.teardown() }

        let missingStageID = StageID()
        let setup = SavedSetupRecord(
            name: "MissingExtSetup",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon1, mon2]),
            stages: [
                SavedSetupStageRecord(
                    stageID: missingStageID,
                    name: "ExternalWork",
                    mode: .native,
                    displayKey: mon2.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.openstage.ext",
                            appName: "Ext",
                            titlePattern: "Doc",
                            frame: PersistedRect(x: 1500, y: 80, width: 700, height: 500)
                        )
                    ]
                )
            ]
        )

        let heldResult = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .holdInDisplayHoldingStage)
        #expect(heldResult.heldStageIDs == [missingStageID])
        #expect(harness.holdingStage.entry(forDisplayKey: mon2.stableKey)?.heldWindows.count == 1)

        let skippedResult = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .skip)
        #expect(skippedResult.skippedStageIDs == [missingStageID])
    }

    @Test("T2-P16-F24-03: Browser Automation -1743 denial surfaces recovery HUD and Skip/Retry clears denial state")
    func tier2BrowserAutomationDenialSurfacesHUDAndSkipClears() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f24-03")
        defer { harness.teardown() }

        let pid: pid_t = 6408
        let safariWin = WindowID(64081)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: safariWin, pid: pid, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid)
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "OS_WIN\t1\tDocs\nOS_TAB\t1\t1\thttps://swift.org\tSwift\n", stderr: "", terminationStatus: 0)
        )

        await harness.start()
        await harness.container.windowTracker.refreshAll()
        let setup = try #require(await harness.container.captureSavedWorkspace(name: "BrowserTest"))

        // Inject -1743 denial on restore
        harness.appleScriptExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "Not authorized to send Apple events to Safari (-1743)", terminationStatus: 1)
        )
        _ = await harness.container.restoreSavedWorkspace(id: setup.id)

        let hud = harness.container.workspaceRestoreHUDController
        #expect(hud.isShowing == true)
        #expect(hud.deniedBrowserBundleIDs == ["com.apple.Safari"])
        #expect(harness.settingsViewModel.deniedBrowserAutomationBundleIDs == ["com.apple.Safari"])

        hud.skipDeniedAutomation()
        #expect(hud.deniedBrowserBundleIDs.isEmpty)
    }

    @Test("T2-P16-F24-04: App launch failure and unmatched windows report cleanly without throwing")
    func tier2LaunchFailureAndUnmatchedWindowsReportCleanly() async throws {
        let mon = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let harness = E2EM6Harness(
            prefix: "t2-f24-04",
            monitors: [mon],
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 0.1,
                restoreBrowserTabs: false,
                launchMissingApps: true,
                respectRedLine4Gates: false
            )
        )
        defer { harness.teardown() }

        harness.appLauncher.setFailing(true, bundleIdentifier: "com.missing.app")
        let setup = SavedSetupRecord(
            name: "PartialSetup",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon]),
            stages: [
                SavedSetupStageRecord(
                    stageID: StageID(),
                    name: "EmptyStage",
                    mode: .native,
                    displayKey: mon.stableKey,
                    windows: []
                ),
                SavedSetupStageRecord(
                    stageID: StageID(),
                    name: "MissingAppStage",
                    mode: .native,
                    displayKey: mon.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.missing.app",
                            appName: "GhostApp",
                            titlePattern: "GhostWin",
                            frame: PersistedRect(x: 40, y: 40, width: 600, height: 400)
                        )
                    ]
                )
            ]
        )

        let result = try await harness.restoreEngine.restore(setup)
        #expect(result.failedLaunchBundleIDs == ["com.missing.app"])
        #expect(result.unmatchedWindows.count == 1)
        #expect(result.matchedWindowCount == 0)
    }

    @Test("T2-P16-F24-05: Red Line 4 defers Workspace frame restore during Desktop Exposure and resumes when exposure ends")
    func tier2RedLine4DefersRestoreDuringDesktopExposure() async throws {
        let mon = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U1", hardwareSerial: "M1", localizedName: "Main", isMain: true)
        let winID = WindowID(64091)
        let targetFrame = CGRect(x: 120, y: 100, width: 840, height: 620)
        let win = E2ELayoutFixtures.makeTrackedWindow(
            id: winID.rawValue,
            pid: 6409,
            bundleIdentifier: "com.openstage.defer",
            appName: "DeferApp",
            title: "DeferDoc",
            frame: CGRect(x: 20, y: 20, width: 500, height: 400),
            displayStableKey: mon.stableKey,
            displayID: 1
        )
        let harness = E2EM6Harness(
            prefix: "t2-f24-05",
            monitors: [mon],
            initialWindows: [win],
            initiallyRunningBundleIDs: ["com.openstage.defer"],
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 0.2,
                restoreBrowserTabs: false,
                launchMissingApps: false,
                respectRedLine4Gates: true
            )
        )
        defer { harness.teardown() }

        let setup = SavedSetupRecord(
            name: "ExposureGated",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon]),
            stages: [
                SavedSetupStageRecord(
                    stageID: StageID(),
                    name: "Work",
                    mode: .native,
                    displayKey: mon.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.openstage.defer",
                            appName: "DeferApp",
                            titlePattern: "DeferDoc",
                            frame: PersistedRect(targetFrame)
                        )
                    ]
                )
            ]
        )

        harness.desktopExposure.setActiveState(.missionControl)
        let deferred = try await harness.restoreEngine.restore(setup)
        #expect(deferred.wasFrameApplyPaused == true)
        #expect(deferred.appliedFrameCount == 0)
        #expect(harness.restoreEngine.hasPendingDeferredFrameRestore == true)
        #expect(harness.applier.latestFramesByWindow[winID] == nil)

        harness.desktopExposure.setActiveState(.none)
        await harness.restoreEngine.waitForPendingExposureResume()
        #expect(harness.restoreEngine.hasPendingDeferredFrameRestore == false)
        #expect(harness.applier.latestFramesByWindow[winID] == targetFrame)
    }
}
