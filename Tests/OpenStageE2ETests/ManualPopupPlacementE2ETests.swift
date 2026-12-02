@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Manual Popup Placement & Drag-to-Dock Tests", .serialized)
@MainActor
struct ManualPopupPlacementE2ETests {

    // MARK: - Helpers

    private func singleDisplay() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
    }

    private func twoPanePreset(
        pane1ID: UUID = UUID(),
        pane2ID: UUID = UUID(),
        isLockedStructure: Bool = false
    ) -> BentoPreset {
        BentoPreset(
            id: UUID(),
            name: "Two Pane Manual Dock Test",
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pane1ID, title: "Pane 1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Pane 2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    // MARK: - 1. Unit / Pure Solver & Drop Zone Geometry

    @Test("BentoLayoutSolver reconcileWindows with keepFloating leaves popups unassigned while honoring pendingLaunch and pinnedBundleIDs")
    func solverKeepFloatingLeavesPopupsUnassignedAndHonorsExplicitRoutes() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = BentoPreset(
            name: "KeepFloating Solver Test",
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pane1, title: "Primary", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2, title: "Secondary", pinnedBundleIDs: ["com.apple.Terminal"], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver()
        var mutablePreset = preset
        var states = solver.initialPaneStates(for: preset)

        let wExisting = WindowID(88001)
        let wPopup = WindowID(88002)
        let wPinned = WindowID(88003)
        let wPending = WindowID(88004)

        states[pane1]?.windowIDs = [wExisting]
        states[pane1]?.activeTabIndex = 0
        _ = try solver.launchAppInEmptyPane(bundleID: "com.apple.Notes", paneID: pane2, paneStates: &states)

        solver.reconcileWindows(
            [
                (wExisting, "com.apple.Safari"),
                (wPopup, "com.tencent.xinWeChat"),
                (wPinned, "com.apple.Terminal"),
                (wPending, "com.apple.Notes")
            ],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .keepFloating
        )

        #expect(states[pane1]?.windowIDs == [wExisting])
        #expect(states[pane2]?.windowIDs == [wPinned, wPending])
        let allAssigned = Set(states.values.flatMap(\.windowIDs))
        #expect(!allAssigned.contains(wPopup))
    }

    @Test("TabStackDropZoneResolver resolveFloatingDockZone docks via empty pane, tab bar, or unlocked outer edge while ignoring occupied interior")
    func floatingDockZoneGeometryRules() throws {
        let emptyPaneID = UUID()
        let occupiedPaneID = UUID()
        let emptyPane = BentoSolvedPane(
            id: emptyPaneID,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            tabBarFrame: CGRect(x: 0, y: 0, width: 800, height: 28),
            contentFrame: CGRect(x: 0, y: 28, width: 800, height: 572),
            runtime: BentoPaneRuntimeState(id: emptyPaneID, title: "Empty", windowIDs: []),
            activeWindowID: nil,
            inactiveWindowIDs: []
        )
        let occupiedPane = BentoSolvedPane(
            id: occupiedPaneID,
            frame: CGRect(x: 800, y: 0, width: 800, height: 600),
            tabBarFrame: CGRect(x: 800, y: 0, width: 800, height: 28),
            contentFrame: CGRect(x: 800, y: 28, width: 800, height: 572),
            runtime: BentoPaneRuntimeState(id: occupiedPaneID, title: "Busy", windowIDs: [WindowID(99001)], activeTabIndex: 0),
            activeWindowID: WindowID(99001),
            inactiveWindowIDs: []
        )

        // 1. Empty pane accepts drop anywhere inside interior.
        let emptyRes = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: emptyPane.contentFrame.midX, y: emptyPane.contentFrame.midY),
            in: emptyPane,
            tabBarDockRect: emptyPane.tabBarFrame,
            isLockedStructure: false,
            splitDropZoneFraction: 0.20
        )
        #expect(emptyRes?.target == .joinAsTab(paneID: emptyPaneID))
        #expect(emptyRes?.highlight == .joinAsTab)

        // 2. Occupied pane center interior returns nil so floating popup can move freely.
        let occupiedCenter = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: occupiedPane.contentFrame.midX, y: occupiedPane.contentFrame.midY),
            in: occupiedPane,
            tabBarDockRect: CGRect(x: 800, y: 0, width: 800, height: 48),
            isLockedStructure: false,
            splitDropZoneFraction: 0.20
        )
        #expect(occupiedCenter == nil)

        // 3. Occupied pane tab bar dock rect joins as tab.
        let occupiedTabBar = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: 1200, y: 18),
            in: occupiedPane,
            tabBarDockRect: CGRect(x: 800, y: 0, width: 800, height: 48),
            isLockedStructure: false,
            splitDropZoneFraction: 0.20
        )
        #expect(occupiedTabBar?.target == .joinAsTab(paneID: occupiedPaneID))
        #expect(occupiedTabBar?.highlight == .joinAsTab)

        // 4. Outer split edge on unlocked pane resolves split, and returns nil on locked pane.
        let outerEdgeUnlocked = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: occupiedPane.contentFrame.maxX - 10, y: occupiedPane.contentFrame.midY),
            in: occupiedPane,
            tabBarDockRect: CGRect(x: 800, y: 0, width: 800, height: 48),
            isLockedStructure: false,
            splitDropZoneFraction: 0.20
        )
        if case let .split(targetPaneID, axis, slot, _, _) = outerEdgeUnlocked?.target {
            #expect(targetPaneID == occupiedPaneID)
            #expect(axis == .horizontal)
            #expect(slot == .second)
        } else {
            Issue.record("Expected .split target when dropping floating window on unlocked outer edge")
        }

        let outerEdgeLocked = TabStackDropZoneResolver.resolveFloatingDockZone(
            point: CGPoint(x: occupiedPane.contentFrame.maxX - 10, y: occupiedPane.contentFrame.midY),
            in: occupiedPane,
            tabBarDockRect: CGRect(x: 800, y: 0, width: 800, height: 48),
            isLockedStructure: true,
            splitDropZoneFraction: 0.20
        )
        #expect(outerEdgeLocked == nil)
    }

    // MARK: - 2. TabStack E2E (.tabbedLayout)

    @Test("TabStack under keepFloating seeds initial windows on mode switch, leaves subsequent regular & terminal popups floating without z-order burial, and docks via manual drag")
    func tabbedLayoutKeepFloatingPopupsAndManualDragDock() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            id: UUID(),
            name: "Single Pane Unlockable",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let harness = E2EM8AppHarness(prefix: "manual-popup-tabbed", displays: singleDisplay())
        defer { harness.teardown() }

        let wInitial = WindowID(91001)
        let safariPID: pid_t = 9101
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: safariPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wInitial, pid: safariPID, title: "Safari Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: safariPID)

        harness.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        harness.preferencesStore.springAnimationEnabled = false

        await harness.start()
        _ = await harness.container.windowTracker.refreshAll()

        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        try harness.container.tabbedPresetStore.upsertPreset(preset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(preset.id, to: stage.id, persist: true)

        // 1. Explicit mode transition .native -> .tabbedLayout initially tiles existing windows.
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs == [wInitial])

        // Record terminal pane lineage for Terminal to ensure keepFloating skips lineage auto-preseed too.
        let wSeededTerm = WindowID(91000)
        harness.container.terminalPaneLineage.record(
            windowID: wSeededTerm,
            bundleIdentifier: "com.apple.Terminal",
            stageID: stage.id,
            displayKey: monitor.stableKey,
            paneID: pane1
        )

        // 2. Pop up a new floating window AND a terminal window while using the Stage.
        let wPopup = WindowID(91002)
        let popupPID: pid_t = 9102
        let popupNaturalFrame = CGRect(x: 520, y: 260, width: 460, height: 340)
        let wTermPopup = WindowID(91003)
        let termPID: pid_t = 9103
        let termNaturalFrame = CGRect(x: 980, y: 300, width: 640, height: 420)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: safariPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: popupPID, bundleIdentifier: "com.example.ModalTools", localizedName: "ModalTools", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: termPID, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPopup, pid: popupPID, title: "Preferences Popup", role: "AXWindow", subrole: "AXStandardWindow", frame: popupNaturalFrame, isMain: true, isFocused: true)
        ], for: popupPID)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTermPopup, pid: termPID, title: "Terminal Prompt", role: "AXWindow", subrole: "AXStandardWindow", frame: termNaturalFrame, isMain: true, isFocused: true)
        ], for: termPID)

        _ = await harness.container.windowTracker.refreshAll()
        let popupsIngested = await waitUntil {
            let stageWins = harness.container.stageManager.stage(for: stage.id)?.windows ?? []
            return stageWins.contains(wPopup)
                && stageWins.contains(wTermPopup)
                && harness.container.windowTracker.focusedWindowID == wPopup
        }
        #expect(popupsIngested)
        try? await Task.sleep(for: .milliseconds(150))

        let raisedCountBeforeRetile = harness.axClient.raisedWindows.count
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Both popped-up windows stay unassigned and retain their natural frames.
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs == [wInitial])
        #expect(harness.container.windowTracker.window(for: wPopup)?.frame == popupNaturalFrame)
        #expect(harness.container.windowTracker.window(for: wTermPopup)?.frame == termNaturalFrame)
        let frameWritesForPopups = harness.axClient.setFrameHistory.filter { $0.windowID == wPopup || $0.windowID == wTermPopup }
        #expect(frameWritesForPopups.isEmpty)

        // Post-retile raise did NOT raise the pane window over the focused floating popup.
        let raisedDelta = Array(harness.axClient.raisedWindows.dropFirst(raisedCountBeforeRetile))
        #expect(!raisedDelta.contains(wInitial))

        // 3. Dragging floating wPopup over occupied pane interior does NOT preview or absorb on drop.
        let paneFrameCG = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pane1])
        let paneTabBarCG = try #require(harness.container.presetPaneTabOverlayController.activeModels[pane1]?.cgTabBarFrame)
        let interiorPt = CGPoint(x: paneFrameCG.midX, y: paneFrameCG.midY)
        let popupCandidate = DraggedWindowCandidate(windowID: wPopup.rawValue, frame: popupNaturalFrame)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: interiorPt,
                startLocation: CGPoint(x: popupNaturalFrame.midX, y: popupNaturalFrame.midY),
                window: popupCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights.isEmpty)
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: interiorPt,
                startLocation: CGPoint(x: popupNaturalFrame.midX, y: popupNaturalFrame.midY),
                window: popupCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs == [wInitial])

        // 4. Manually dragging wPopup onto pane1's tab bar strip merges it into pane1 cleanly.
        let tabBarDropPt = CGPoint(x: paneTabBarCG.midX, y: paneTabBarCG.midY)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: tabBarDropPt,
                startLocation: CGPoint(x: popupNaturalFrame.midX, y: popupNaturalFrame.midY),
                window: popupCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights[pane1] == .mergeTab)
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: tabBarDropPt,
                startLocation: CGPoint(x: popupNaturalFrame.midX, y: popupNaturalFrame.midY),
                window: popupCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        let merged = await waitUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs.contains(wPopup) == true
        }
        #expect(merged)

        // 5. Manually dragging floating wTermPopup onto the unlocked right split edge creates a split pane.
        let rightEdgeDropPt = CGPoint(x: paneFrameCG.maxX - 8, y: paneFrameCG.midY)
        let termCandidate = DraggedWindowCandidate(windowID: wTermPopup.rawValue, frame: termNaturalFrame)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: rightEdgeDropPt,
                startLocation: CGPoint(x: termNaturalFrame.midX, y: termNaturalFrame.midY),
                window: termCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights[pane1] == .splitPane)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: rightEdgeDropPt,
                startLocation: CGPoint(x: termNaturalFrame.midX, y: termNaturalFrame.midY),
                window: termCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        let splitCompleted = await waitUntil {
            let states = harness.container.bentoPaneStatesByStageDisplay[sdKey]
            return (states?.count == 2) && (states?.values.contains(where: { $0.windowIDs.contains(wTermPopup) }) == true)
        }
        #expect(splitCompleted)
    }

    // MARK: - 3. TileGrid E2E (.bentoBox)

    @Test("TileGrid (.bentoBox) under keepFloating leaves new popup floating, suppresses center BSP snap, and manually docks via edge BSP drop")
    func tileGridKeepFloatingPopupAndManualEdgeDock() async throws {
        let harness = E2EM8AppHarness(prefix: "manual-popup-tilegrid", displays: singleDisplay())
        defer { harness.teardown() }

        let w1 = WindowID(92001)
        let w2 = WindowID(92002)
        let pid1: pid_t = 9201
        let pid2: pid_t = 9202
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Left", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "Right", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 900, y: 40, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pid2)

        harness.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        harness.preferencesStore.dragToTileEnabled = true
        harness.preferencesStore.springAnimationEnabled = false

        await harness.start()
        _ = await harness.container.windowTracker.refreshAll()

        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)

        // Initial transition to .bentoBox tiles [w1, w2].
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let initialTree = try #require(harness.container.tileTreesByStageDisplay[sdKey])
        #expect(Set(initialTree.allWindowIDs) == Set([w1, w2]))

        // Pop up wPopup while using TileGrid stage.
        let wPopup = WindowID(92003)
        let popupPID: pid_t = 9203
        let popupFrame = CGRect(x: 620, y: 310, width: 520, height: 380)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: popupPID, bundleIdentifier: "com.example.Inspect", localizedName: "Inspect", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPopup, pid: popupPID, title: "Inspector Popup", role: "AXWindow", subrole: "AXStandardWindow", frame: popupFrame, isMain: true, isFocused: true)
        ], for: popupPID)

        _ = await harness.container.windowTracker.refreshAll()
        let popupIngested = await waitUntil {
            harness.container.stageManager.stage(for: stage.id)?.windows.contains(wPopup) == true
        }
        #expect(popupIngested)
        try? await Task.sleep(for: .milliseconds(150))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let afterPopupTree = try #require(harness.container.tileTreesByStageDisplay[sdKey])
        #expect(Set(afterPopupTree.allWindowIDs) == Set([w1, w2]))
        #expect(!afterPopupTree.allWindowIDs.contains(wPopup))
        #expect(harness.axClient.setFrameHistory.filter { $0.windowID == wPopup }.isEmpty)

        // Resolve solved leaf frames for hit-testing center vs edge drag.
        let (safeArea, gap) = harness.container.effectiveLayoutSafeArea(for: monitor)
        let solvedFrames = harness.container.tileEngine.resolveFrames(tree: afterPopupTree, in: safeArea, gap: gap)
        let targetLeafFrame = try #require(solvedFrames[w2])

        // Dragging floating popup over leaf center interior must NOT trigger BSP insertion.
        let centerPlan = harness.container.resolveBSPInsertionPlan(
            at: CGPoint(x: targetLeafFrame.midX, y: targetLeafFrame.midY),
            draggedWindowID: wPopup,
            on: monitor
        )
        #expect(centerPlan == nil)

        // Also mark .keepFloating override to verify manual edge BSP drop clears explicit float override too.
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wPopup)

        // Dragging to outer edge of leaf w2 triggers BSP insertion and clears .keepFloating override on drop.
        let edgePt = CGPoint(x: targetLeafFrame.maxX - 12, y: targetLeafFrame.midY)
        let edgePlan = harness.container.resolveBSPInsertionPlan(
            at: edgePt,
            draggedWindowID: wPopup,
            on: monitor
        )
        #expect(edgePlan?.targetLeafID == w2)
        #expect(edgePlan?.axis == .horizontal)
        #expect(edgePlan?.slot == .second)

        let candidate = DraggedWindowCandidate(windowID: wPopup.rawValue, frame: popupFrame)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: edgePt,
                startLocation: CGPoint(x: popupFrame.midX, y: popupFrame.midY),
                window: candidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.bspInsertionOverlayController.activeModel != nil)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: edgePt,
                startLocation: CGPoint(x: popupFrame.midX, y: popupFrame.midY),
                window: candidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        let bspInserted = await waitUntil {
            harness.container.tileTreesByStageDisplay[sdKey]?.allWindowIDs.contains(wPopup) == true
        }
        #expect(bspInserted)
        #expect(harness.container.windowBehaviorRules.runtimeWindowBehaviorOverride(for: wPopup) == nil)
    }

    // MARK: - 4. SettingsBackup & Localization Parity

    @Test("TabStackNewWindowPlacement.keepFloating round-trips via SettingsBackup and has bilingual localization strings")
    func keepFloatingBackupRoundTripAndBilingualStrings() throws {
        let harness = E2EM8AppHarness(prefix: "manual-popup-backup")
        defer { harness.teardown() }

        harness.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        let backupURL = harness.workspace.rootURL.appendingPathComponent("keep-floating-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.preferencesStore.tabStackNewWindowPlacement = .automatic
        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.tabStackNewWindowPlacement == .keepFloating)

        for lang in [AppLanguage.english, .simplifiedChinese] {
            let localized = harness.localizedString("settings.bento_box.placement_rule.keep_floating", language: lang)
            #expect(!localized.isEmpty && localized != "settings.bento_box.placement_rule.keep_floating")
        }
    }
}
