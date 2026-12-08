import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Tier 1 Feature Coverage Tests (Wave 2: M3 F13 & F14)")
struct Tier1Wave2F13F14Tests {

    // MARK: - Helpers

    private static func assertRectsNonOverlapping(
        _ frames: [WindowID: CGRect],
        within safeArea: CGRect,
        minGap: CGFloat = 0
    ) {
        let sorted = frames.sorted { $0.key.rawValue < $1.key.rawValue }
        for (wid, rect) in sorted {
            #expect(!rect.isNull && !rect.isEmpty, "Window \(wid.rawValue) has invalid frame \(rect)")
            #expect(rect.width > 0 && rect.height > 0)
            #expect(rect.minX >= safeArea.minX - 0.01)
            #expect(rect.minY >= safeArea.minY - 0.01)
            #expect(rect.maxX <= safeArea.maxX + 0.01)
            #expect(rect.maxY <= safeArea.maxY + 0.01)
        }

        for i in 0..<sorted.count {
            for j in (i + 1)..<sorted.count {
                let a = sorted[i].value
                let b = sorted[j].value
                let overlap = a.intersection(b)
                let hasOverlap = !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01
                #expect(!hasOverlap, "Windows \(sorted[i].key.rawValue) and \(sorted[j].key.rawValue) overlapped: \(overlap)")

                if minGap > 0 {
                    let yOverlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                    let xOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
                    if yOverlap > 0.01 {
                        let horizSep = max(b.minX - a.maxX, a.minX - b.maxX)
                        #expect(horizSep >= minGap - 0.01)
                    }
                    if xOverlap > 0.01 {
                        let vertSep = max(b.minY - a.maxY, a.minY - b.maxY)
                        #expect(vertSep >= minGap - 0.01)
                    }
                }
            }
        }
    }

    // MARK: - F13: BSP TileEngine, Bento Presets, Tabbed Overlays & WindowBehaviorRules (6 Tests)

    @Test("T1-F13-01: TileEngine & AutoBSPPlanner insert 4 windows with balanced non-overlapping bounds")
    func bspTileEngineAndAutoBSPPlannerFourWindows() throws {
        let engine = TileEngine()
        let planner = AutoBSPPlanner(engine: engine)
        let stageID = StageID()
        let safeArea = CGRect(x: 0, y: 25, width: 1600, height: 960)
        let gap: CGFloat = 8
        let windows = [WindowID(1301), WindowID(1302), WindowID(1303), WindowID(1304)]

        // 1. Incremental reconciliation from empty tree.
        let reconciled = planner.reconcile(
            existing: TileTreeRoot(stageID: stageID, displayStableKey: "display-1"),
            eligibleWindows: windows,
            safeArea: safeArea,
            gap: gap
        )
        #expect(Set(reconciled.allWindowIDs) == Set(windows))
        #expect(reconciled.root?.leafCount == 4)
        let reconciledFrames = engine.resolveFrames(tree: reconciled, in: safeArea, gap: gap)
        #expect(reconciledFrames.count == 4)
        Self.assertRectsNonOverlapping(reconciledFrames, within: safeArea, minGap: gap)

        // 2. Balanced BSP build produces a symmetric 2x2 split hierarchy (3 internal splits, 4 leaves).
        let balanced = planner.buildBalanced(
            windowIDs: windows,
            stageID: stageID,
            displayStableKey: "display-1",
            safeArea: safeArea,
            gap: gap
        )
        #expect(balanced.allWindowIDs == windows)
        #expect(balanced.focusedWindowID == windows[0])

        let handles = engine.resolveSplits(tree: balanced, in: safeArea, gap: gap)
        #expect(handles.count == 3)

        let balancedFrames = engine.resolveFrames(tree: balanced, in: safeArea, gap: gap)
        #expect(balancedFrames.count == 4)
        Self.assertRectsNonOverlapping(balancedFrames, within: safeArea, minGap: gap)

        // Verify expected symmetric 50/50 split dimensions with 8pt inner gap.
        let expectedWidth = (safeArea.width - gap) / 2.0
        let expectedHeight = (safeArea.height - gap) / 2.0
        for wid in windows {
            let frame = try #require(balancedFrames[wid])
            #expect(abs(frame.width - expectedWidth) < 0.01)
            #expect(abs(frame.height - expectedHeight) < 0.01)
        }
    }

    @Test("T1-F13-02: BSP focus, swap, resize (+0.1), and remove (w2) collapse split cleanly")
    func bspFocusSwapResizeAndRemove() throws {
        let engine = TileEngine(defaultResizeDelta: 0.1, minLeafSize: 120)
        let planner = AutoBSPPlanner(engine: engine)
        let safeArea = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let gap: CGFloat = 10
        let w1 = WindowID(1311)
        let w2 = WindowID(1312)
        let w3 = WindowID(1313)
        let w4 = WindowID(1314)

        var tree = planner.buildBalanced(
            windowIDs: [w1, w2, w3, w4],
            stageID: StageID(),
            displayStableKey: "display-1",
            safeArea: safeArea,
            gap: gap
        )
        let initialFrames = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        #expect(tree.focusedWindowID == w1)

        // Focus right -> w3, focus down -> w4, focus left -> w2, cycle next/previous.
        let focusedRight = engine.focus(direction: .right, in: &tree, safeArea: safeArea, gap: gap)
        #expect(focusedRight == w3)
        #expect(tree.focusedWindowID == w3)

        let focusedDown = engine.focus(direction: .down, in: &tree, safeArea: safeArea, gap: gap)
        #expect(focusedDown == w4)
        let focusedLeft = engine.focus(direction: .left, in: &tree, safeArea: safeArea, gap: gap)
        #expect(focusedLeft == w2)
        #expect(engine.focusPrevious(in: &tree) == w1)
        #expect(tree.focusedWindowID == w1)

        // Swap w1 with its right neighbor (w3) and verify leaf frames exchange while structure holds.
        let swapped = try #require(engine.swap(direction: .right, in: &tree, safeArea: safeArea, gap: gap))
        #expect(swapped == (w1, w3))
        let postSwapFrames = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        #expect(postSwapFrames[w1] == initialFrames[w3])
        #expect(postSwapFrames[w3] == initialFrames[w1])

        // Swap back so w1 returns to top-left first slot, then resize (+0.1 -> 0.6, -0.1 -> 0.5).
        #expect(engine.swapWindows(w1, w3, in: &tree))
        let grownRatio = try #require(engine.growFocusedTile(delta: 0.1, in: &tree, safeArea: safeArea, gap: gap))
        #expect(abs(grownRatio - 0.6) < 0.001)

        let postGrowFrames = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        let w1Grown = try #require(postGrowFrames[w1])
        let w2Shrunk = try #require(postGrowFrames[w2])
        #expect(w1Grown.height > w2Shrunk.height)

        let shrunkRatio = try #require(engine.shrinkFocusedTile(delta: 0.1, in: &tree, safeArea: safeArea, gap: gap))
        #expect(abs(shrunkRatio - 0.5) < 0.001)

        // Remove w2: its parent split collapses and surviving sibling w1 expands to full left-half height.
        #expect(engine.removeWindow(w2, from: &tree) == true)
        #expect(tree.allWindowIDs == [w1, w3, w4])
        #expect(engine.resolveSplits(tree: tree, in: safeArea, gap: gap).count == 2)

        let postRemoveFrames = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
        #expect(postRemoveFrames[w2] == nil)
        let w1Expanded = try #require(postRemoveFrames[w1])
        #expect(abs(w1Expanded.height - safeArea.height) < 0.01)
        Self.assertRectsNonOverlapping(postRemoveFrames, within: safeArea, minGap: gap)
    }

    @Test("T1-F13-03: BSPInsertionOverlayController, BSPResizeOverlayController, and BSPResizeGhostOverlayController geometries")
    @MainActor
    func bspOverlaysGeometryAndDragPreview() throws {
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 25, width: 1920, height: 1015)
        let primaryHeight: CGFloat = 1080
        let gap: CGFloat = 8
        let w1 = WindowID(1321)
        let w2 = WindowID(1322)

        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "display-1")
        #expect(engine.insertWindow(w1, into: &tree))
        #expect(engine.insertWindow(w2, into: &tree, targetWindowID: w1, placement: .split(axis: .horizontal, slot: .second), ratio: 0.5))

        // 1. Insertion preview overlay aligns with TileEngine.previewInsertion.
        let insertionPreview = try #require(
            engine.previewInsertion(
                targetWindowID: w2,
                placement: .split(axis: .vertical, slot: .second),
                ratio: 0.5,
                tree: tree,
                in: safeArea,
                gap: gap
            )
        )

        let insertionOverlay = BSPInsertionOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        insertionOverlay.showInsertion(
            targetLeafCGFrame: insertionPreview.targetLeafFrame,
            axis: .vertical,
            slot: .second,
            ratio: 0.5,
            gap: gap,
            primaryDisplayHeight: primaryHeight
        )
        #expect(insertionOverlay.isShowing)
        #expect(insertionOverlay.activePanel?.ignoresMouseEvents == true)
        let insertionModel = try #require(insertionOverlay.activeModel)
        #expect(insertionModel.insertionCGFrame == insertionPreview.insertedSlotFrame)
        #expect(
            insertionModel.appKitFrame == SafeAreaCalculator.toAppKitCoordinates(
                insertionPreview.insertedSlotFrame,
                primaryDisplayHeight: primaryHeight
            )
        )
        insertionOverlay.dismiss()
        #expect(!insertionOverlay.isShowing)
        #expect(insertionOverlay.activeModel == nil)

        // 2. Resize handle + ghost outline overlays stay synchronized during divider drag.
        let handles = engine.resolveSplits(tree: tree, in: safeArea, gap: gap)
        #expect(handles.count == 1)
        let splitHandle = try #require(handles.first)

        let resizeOverlay = BSPResizeOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        let ghostOverlay = BSPResizeGhostOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        var dragEvents: [(UUID, CGFloat)] = []
        var endedRatios: [CGFloat] = []
        resizeOverlay.onDragChanged = { splitID, newRatio in
            dragEvents.append((splitID, newRatio))
            var previewTree = tree
            _ = engine.resizeSplit(splitID: splitID, newRatio: newRatio, in: &previewTree, safeArea: safeArea, gap: gap)
            let updatedFrames = engine.resolveFrames(tree: previewTree, in: safeArea, gap: gap)
            let orderedRects = [w1, w2].compactMap { updatedFrames[$0] }
            ghostOverlay.showGhostRects(orderedRects, primaryDisplayHeight: primaryHeight, labels: ["Left", "Right"])
        }
        resizeOverlay.onDragEnded = { _, finalRatio in
            endedRatios.append(finalRatio)
        }

        resizeOverlay.showHandles(handles, primaryDisplayHeight: primaryHeight)
        #expect(resizeOverlay.isShowing)
        #expect(resizeOverlay.activePanels.count == 1)
        #expect(resizeOverlay.activePanels[splitHandle.splitID]?.ignoresMouseEvents == false)

        let handleModel = try #require(resizeOverlay.activeModels[splitHandle.splitID])
        let expectedPillFrame = BSPResizeOverlayController.handlePillCGFrame(
            for: splitHandle,
            minThickness: resizeOverlay.minHandleThickness,
            lengthFraction: resizeOverlay.handleLengthFraction
        )
        #expect(handleModel.handleCGFrame == expectedPillFrame)

        resizeOverlay.beginDrag(splitID: splitHandle.splitID)
        let updatedRatio = try #require(
            resizeOverlay.updateDrag(
                splitID: splitHandle.splitID,
                cgDelta: CGSize(width: splitHandle.containerFrame.width * 0.1, height: 0)
            )
        )
        #expect(abs(updatedRatio - 0.6) < 0.001)
        #expect(dragEvents.count == 1)
        #expect(ghostOverlay.isShowing)
        #expect(ghostOverlay.activeModels.count == 2)
        #expect(ghostOverlay.activePanels.allSatisfy { $0.ignoresMouseEvents == true })

        var expectedTree = tree
        _ = engine.resizeSplit(splitID: splitHandle.splitID, newRatio: updatedRatio, in: &expectedTree, safeArea: safeArea, gap: gap)
        let expectedGhostFrames = engine.resolveFrames(tree: expectedTree, in: safeArea, gap: gap)
        #expect(ghostOverlay.activeModels[0].cgFrame == expectedGhostFrames[w1])
        #expect(ghostOverlay.activeModels[1].cgFrame == expectedGhostFrames[w2])

        let finalRatio = try #require(resizeOverlay.endDrag(splitID: splitHandle.splitID, cgDelta: nil))
        #expect(abs(finalRatio - 0.6) < 0.001)
        #expect(endedRatios.count == 1)

        ghostOverlay.dismiss()
        resizeOverlay.dismiss()
        #expect(!ghostOverlay.isShowing)
        #expect(!resizeOverlay.isShowing)
    }

    @Test("T1-F13-04: BentoPresetNode, BentoLayoutSolver, and TabbedLayoutPresetStore persist and solve 3-pane preset")
    func bentoPresetSolverAndStoreRoundTrip() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f1304")
        defer { workspace.cleanup() }

        let pane1ID = UUID()
        let pane2ID = UUID()
        let pane3ID = UUID()
        let customPreset = BentoPreset(
            name: "Coding 3-Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(
                    id: pane1ID,
                    title: "Editor",
                    pinnedBundleIDs: ["com.apple.dt.Xcode"],
                    activeTabIndex: 0
                ),
                second: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(
                        id: pane2ID,
                        title: "Browser",
                        pinnedBundleIDs: ["com.apple.Safari"],
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: pane3ID,
                        title: "Terminal",
                        pinnedBundleIDs: ["com.apple.Terminal"],
                        activeTabIndex: 0
                    )
                )
            )
        )
        #expect(customPreset.rootNode.paneCount == 3)
        #expect(customPreset.rootNode.allPaneIDs == [pane1ID, pane2ID, pane3ID])

        let stageID = StageID()
        let store = TabbedLayoutPresetStore(paths: workspace.paths, durableFile: workspace.durableFile)
        try store.upsertPreset(customPreset, persist: true)
        try store.assignPreset(customPreset.id, to: stageID, persist: true)

        #expect(FileManager.default.fileExists(atPath: workspace.paths.tabbedPresetsURL.path))
        #expect(try workspace.tempFiles(in: workspace.paths.rootURL).isEmpty)
        let rawText = try String(data: workspace.readRawData(at: workspace.paths.tabbedPresetsURL), encoding: .utf8) ?? ""
        #expect(rawText.contains("\"schemaVersion\""))

        // Reload fresh store from disk and verify preset + stage assignment survive.
        let reloadedStore = TabbedLayoutPresetStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let loadOutcome = try reloadedStore.load()
        if case .loaded = loadOutcome {
            // Expected.
        } else {
            Issue.record("Expected .loaded outcome from tabbed-presets.json, got \(loadOutcome)")
        }

        let reloadedPreset = try #require(reloadedStore.preset(id: customPreset.id))
        #expect(reloadedPreset.id == customPreset.id)
        #expect(reloadedPreset.name == customPreset.name)
        #expect(reloadedPreset.isBuiltIn == customPreset.isBuiltIn)
        #expect(reloadedPreset.isLockedStructure == customPreset.isLockedStructure)
        #expect(reloadedPreset.record == customPreset.record)
        #expect(reloadedPreset == BentoPreset(record: customPreset.record))
        #expect(reloadedStore.assignedPresetID(for: stageID) == customPreset.id)
        #expect(reloadedStore.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID) != nil)

        // Solve 3-pane frames with windows assigned to Pane 1 (2 tabs) and Pane 2 (1 tab), Pane 3 empty.
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28, defaultDividerHitThickness: 10)
        var paneStates = solver.initialPaneStates(for: reloadedPreset)
        let w1 = WindowID(1331)
        let w2 = WindowID(1332)
        let w3 = WindowID(1333)
        try solver.mergeTab(w1, fromPane: nil, intoPane: pane1ID, activate: true, preset: reloadedPreset, paneStates: &paneStates)
        try solver.mergeTab(w2, fromPane: nil, intoPane: pane1ID, activate: false, preset: reloadedPreset, paneStates: &paneStates)
        try solver.mergeTab(w3, fromPane: nil, intoPane: pane2ID, activate: true, preset: reloadedPreset, paneStates: &paneStates)

        let safeArea = CGRect(x: 0, y: 25, width: 1920, height: 1015)
        let solved = solver.solve(preset: reloadedPreset, in: safeArea, gap: 8, paneStates: paneStates)
        #expect(solved.panes.count == 3)
        #expect(solved.splitHandles.count == 2)
        #expect(solved.windowMutations.count == 3)

        let solvedPane1 = try #require(solved.pane(id: pane1ID))
        let solvedPane2 = try #require(solved.pane(id: pane2ID))
        let solvedPane3 = try #require(solved.pane(id: pane3ID))

        #expect(solvedPane1.activeWindowID == w1)
        #expect(solvedPane1.inactiveWindowIDs == [w2])
        #expect(solvedPane1.tabBarFrame.height == 28)
        #expect(abs(solvedPane1.tabBarFrame.maxY - solvedPane1.contentFrame.minY) < 0.01)
        #expect(solvedPane2.activeWindowID == w3)
        #expect(solvedPane3.activeWindowID == nil)
        #expect(solvedPane3.runtime.launcherState.isEmpty == true)
        #expect(solvedPane3.runtime.launcherState.suggestedBundleIDs == ["com.apple.Terminal"])

        // Verify pane frames are non-overlapping and contained inside safeArea.
        let paneFrames = [w1: solvedPane1.frame, w2: solvedPane2.frame, w3: solvedPane3.frame]
        Self.assertRectsNonOverlapping(paneFrames, within: safeArea, minGap: 8)
    }

    @Test("T1-F13-05: PresetPaneTabOverlayController supports tear-off, merge tab, Option-swap, and empty-pane launcher")
    @MainActor
    func presetPaneTabOverlayInteractions() throws {
        let paneA = UUID()
        let paneB = UUID()
        var preset = BentoPreset(
            name: "Locked 2-Pane with Pinned App",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Left", pinnedBundleIDs: ["com.apple.Safari"], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Right", pinnedBundleIDs: ["com.apple.Terminal"], activeTabIndex: 0)
            )
        )

        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        var paneStates = solver.initialPaneStates(for: preset)
        let w1 = WindowID(1341)
        let w2 = WindowID(1342)
        let w3 = WindowID(1343)
        let w4 = WindowID(1344)

        try solver.mergeTab(w1, fromPane: nil, intoPane: paneA, activate: true, preset: preset, paneStates: &paneStates)
        try solver.mergeTab(w2, fromPane: nil, intoPane: paneA, activate: false, preset: preset, paneStates: &paneStates)
        try solver.mergeTab(w3, fromPane: nil, intoPane: paneB, activate: true, preset: preset, paneStates: &paneStates)

        let safeArea = CGRect(x: 0, y: 25, width: 1920, height: 1015)
        let primaryHeight: CGFloat = 1080
        let floatTarget = CGRect(x: 300, y: 200, width: 640, height: 480)
        let windowTitles: [WindowID: String] = [
            w1: "Editor",
            w2: "Notes",
            w3: "Docs",
            w4: "Terminal"
        ]

        let overlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        var tornOffMutations: [WindowFrameMutation] = []
        var launchedBundleIDs: [String] = []

        func refreshOverlay() {
            let solved = solver.solve(preset: preset, in: safeArea, gap: 8, paneStates: paneStates)
            overlay.show(layout: solved, windowTitles: windowTitles, primaryDisplayHeight: primaryHeight)
        }

        overlay.onSelectTab = { paneID, index in
            try? solver.selectTab(index: index, inPane: paneID, paneStates: &paneStates)
            refreshOverlay()
        }
        overlay.onTearOffTab = { paneID, windowID in
            if let mutation = try? solver.tearOffToFloat(windowID, fromPane: paneID, floatFrame: floatTarget, paneStates: &paneStates) {
                tornOffMutations.append(mutation)
            }
            refreshOverlay()
        }
        overlay.onMergeDrop = { windowID, fromPane, targetPane in
            _ = try? solver.dropWindow(
                windowID,
                fromPane: fromPane,
                ontoPane: targetPane,
                interaction: .mergeTab(activate: true),
                preset: &preset,
                paneStates: &paneStates
            )
            refreshOverlay()
        }
        overlay.onOptionSwap = { sourcePane, targetPane in
            _ = try? solver.dropWindow(
                w1,
                fromPane: sourcePane,
                ontoPane: targetPane,
                interaction: .optionSwap(swapAllTabs: true),
                preset: &preset,
                paneStates: &paneStates
            )
            refreshOverlay()
        }
        overlay.onLaunchAppInEmptyPane = { paneID, bundleID in
            _ = try? solver.launchAppInEmptyPane(bundleID: bundleID, paneID: paneID, paneStates: &paneStates)
            launchedBundleIDs.append(bundleID)
            refreshOverlay()
        }

        refreshOverlay()
        #expect(overlay.isShowing)
        #expect(overlay.activePanels.count == 2)
        #expect(overlay.activeModels[paneA]?.isLockedStructure == true)
        #expect(overlay.activeModels[paneA]?.tabs.map(\.windowID) == [w1, w2])
        #expect(overlay.activeModels[paneA]?.tabs.first(where: \.isActive)?.windowID == w1)

        // 1. Click/select tab index 1 in Pane A -> activates w2.
        overlay.triggerSelectTab(paneID: paneA, index: 1)
        #expect(paneStates[paneA]?.activeWindowID == w2)
        #expect(overlay.activeModels[paneA]?.tabs.first(where: \.isActive)?.windowID == w2)

        // 2. Tear off w2 to floating -> w2 removed from Pane A, w1 active again.
        overlay.triggerTearOffTab(paneID: paneA, windowID: w2)
        #expect(tornOffMutations == [WindowFrameMutation(windowID: w2, frame: floatTarget, animated: false)])
        #expect(paneStates[paneA]?.windowIDs == [w1])
        #expect(paneStates[paneA]?.activeWindowID == w1)

        // 3. Merge dropped w2 onto Pane B with merge drop highlight -> Pane B holds [w3, w2].
        overlay.setDropHighlight(.mergeTab, forPane: paneB)
        #expect(overlay.activeModels[paneB]?.dropHighlight == .mergeTab)
        overlay.triggerMergeDrop(windowID: w2, fromPane: nil, ontoPane: paneB)
        #expect(paneStates[paneB]?.windowIDs == [w3, w2])
        #expect(paneStates[paneB]?.activeWindowID == w2)

        // 4. Option-swap Pane A and Pane B -> exchanges pane window assignments cleanly even while locked.
        overlay.setDropHighlight(.optionSwap, forPane: paneB)
        #expect(overlay.activeModels[paneB]?.dropHighlight == .optionSwap)
        overlay.triggerOptionSwap(sourcePaneID: paneA, targetPaneID: paneB)
        #expect(paneStates[paneA]?.windowIDs == [w3, w2])
        #expect(paneStates[paneB]?.windowIDs == [w1])

        // 5. Tear off w1 from Pane B so Pane B becomes empty and exposes launcher state.
        overlay.triggerTearOffTab(paneID: paneB, windowID: w1)
        let emptyPaneModel = try #require(overlay.activeModels[paneB])
        #expect(emptyPaneModel.tabs.isEmpty)
        #expect(emptyPaneModel.launcherState.isEmpty == true)
        #expect(emptyPaneModel.launcherState.suggestedBundleIDs == ["com.apple.Terminal"])

        overlay.triggerLaunchApp(paneID: paneB, bundleID: "com.apple.Terminal")
        #expect(launchedBundleIDs == ["com.apple.Terminal"])
        #expect(overlay.activeModels[paneB]?.launcherState.pendingLaunchBundleID == "com.apple.Terminal")

        // When the launched app opens w4, consumePendingLaunch routes w4 into Pane B.
        let claimedPane = solver.consumePendingLaunch(forBundleID: "com.apple.Terminal", windowID: w4, paneStates: &paneStates)
        #expect(claimedPane == paneB)
        refreshOverlay()
        #expect(overlay.activeModels[paneB]?.tabs.map(\.windowID) == [w4])
        #expect(overlay.activeModels[paneB]?.launcherState.isEmpty == false)

        overlay.dismiss()
        #expect(!overlay.isShowing)
    }

    @Test("T1-F13-06: Real WindowBehaviorRules evaluates float, tile-ignore, center, and mixed cross-display modes")
    func windowBehaviorRulesAndMixedCrossDisplayModes() throws {
        let (primaryMonitor, secondaryMonitor) = E2ELayoutFixtures.makeDualMonitorPair()

        let rulesRecord = AppRoutingRulesRecord(
            tileIgnoredBundleIDs: ["com.example.AppB"],
            floatingBundleIDs: ["com.example.AppA"],
            centeredBundleIDs: ["com.example.AppC"]
        )
        let rules = WindowBehaviorRules(
            rulesRecord: rulesRecord,
            displayModeOverrides: [
                primaryMonitor.stableKey: .bentoBox,
                secondaryMonitor.stableKey: .native
            ],
            defaultMode: .native
        )

        let wTile1 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1351,
            pid: 601,
            bundleIdentifier: "com.example.TileOne",
            appName: "TileOne",
            frame: CGRect(x: 20, y: 40, width: 700, height: 500),
            displayStableKey: primaryMonitor.stableKey
        )
        let wTile2 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1352,
            pid: 602,
            bundleIdentifier: "com.example.TileTwo",
            appName: "TileTwo",
            frame: CGRect(x: 800, y: 40, width: 700, height: 500),
            displayStableKey: primaryMonitor.stableKey
        )
        let wFloat = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1353,
            pid: 603,
            bundleIdentifier: "com.example.AppA",
            appName: "AppA",
            frame: CGRect(x: 100, y: 100, width: 420, height: 320),
            displayStableKey: primaryMonitor.stableKey
        )
        let wIgnore = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1354,
            pid: 604,
            bundleIdentifier: "com.example.AppB",
            appName: "AppB",
            frame: CGRect(x: 200, y: 150, width: 500, height: 350),
            displayStableKey: primaryMonitor.stableKey
        )
        let wCenter = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1355,
            pid: 605,
            bundleIdentifier: "com.example.AppC",
            appName: "AppC",
            frame: CGRect(x: 50, y: 50, width: 800, height: 600),
            displayStableKey: primaryMonitor.stableKey
        )
        let wDisplay2 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 1356,
            pid: 606,
            bundleIdentifier: "com.example.TileOne",
            appName: "TileOne",
            frame: CGRect(x: 1960, y: 60, width: 900, height: 600),
            displayStableKey: secondaryMonitor.stableKey
        )

        let floatDecision = rules.evaluate(wFloat, stageMode: .bentoBox, displayStableKey: primaryMonitor.stableKey)
        #expect(floatDecision.disposition == .float)
        #expect(!floatDecision.isTileEligible)
        #expect(floatDecision.isSnapEligible)
        #expect(floatDecision.effectiveMode == .bentoBox)

        let ignoreDecision = rules.evaluate(wIgnore, stageMode: .bentoBox, displayStableKey: primaryMonitor.stableKey)
        #expect(ignoreDecision.disposition == .ignoreTile)
        #expect(!ignoreDecision.isTileEligible)
        #expect(ignoreDecision.isSnapEligible)

        let centerDecision = rules.evaluate(wCenter, stageMode: .bentoBox, displayStableKey: primaryMonitor.stableKey)
        #expect(centerDecision.disposition == .center)
        #expect(!centerDecision.isTileEligible)
        #expect(centerDecision.isSnapEligible)

        let centeredRect = rules.centeredFrame(for: wCenter.frame.size, in: primaryMonitor)
        let expectedCentered = LayoutGeometry.centeredRect(size: wCenter.frame.size, within: primaryMonitor.safeAreaFrame)
        #expect(centeredRect == expectedCentered)

        // TileEngine / AutoBSPPlanner tiles only eligible candidates on Display 1 (excludes AppA, AppB, AppC).
        let engine = TileEngine()
        let planner = AutoBSPPlanner(engine: engine)
        let display1Tree = planner.reconcile(
            existing: TileTreeRoot(stageID: StageID(), displayStableKey: primaryMonitor.stableKey),
            candidates: [wTile1, wFloat, wIgnore, wCenter, wTile2],
            eligibility: rules,
            stageMode: .bentoBox,
            safeArea: primaryMonitor.safeAreaFrame,
            gap: 8
        )
        #expect(display1Tree.allWindowIDs == [wTile1.windowID, wTile2.windowID])
        let tiledFrames = engine.resolveFrames(tree: display1Tree, in: primaryMonitor.safeAreaFrame, gap: 8)
        #expect(tiledFrames.count == 2)
        Self.assertRectsNonOverlapping(tiledFrames, within: primaryMonitor.safeAreaFrame, minGap: 8)

        // Mixed cross-display modes: Display 1 resolves .bentoBox while Display 2 resolves .native.
        #expect(rules.resolvedDisplayMode(for: primaryMonitor.stableKey, stageMode: .bentoBox) == .bentoBox)
        #expect(rules.resolvedDisplayMode(for: secondaryMonitor.stableKey, stageMode: .bentoBox) == .native)

        let crossDisplayDecision = rules.handleCrossDisplayTransition(
            candidate: wDisplay2,
            toDisplay: secondaryMonitor,
            stageMode: .bentoBox
        )
        #expect(crossDisplayDecision.disposition == .tile)
        #expect(crossDisplayDecision.effectiveMode == .native)
        #expect(crossDisplayDecision.targetDisplayStableKey == secondaryMonitor.stableKey)

        // Runtime toggle override works per-window and restores cleanly.
        #expect(rules.toggleWindowFloat(wTile1.windowID) == true)
        #expect(rules.evaluate(wTile1, stageMode: .bentoBox, displayStableKey: primaryMonitor.stableKey).disposition == .float)
        #expect(rules.toggleWindowFloat(wTile1.windowID) == false)
        #expect(rules.evaluate(wTile1, stageMode: .bentoBox, displayStableKey: primaryMonitor.stableKey).disposition == .tile)
    }

    // MARK: - F14: CVDisplayLink Spring Animation, Single-Slot Mailbox & LayoutUndoStack (5 Tests, RL5)

    @Test("T1-F14-01: AnimationWriteMailbox (RL5) overwrites 50 rapid updates and consumer pops 1 latest batch")
    func mailboxSingleSlotOverwritesFiftyUpdates() async throws {
        let mailbox = AnimationWriteMailbox()
        let w1 = WindowID(1401)
        var lastExpectedRect = CGRect.zero

        for step in 1...50 {
            let rect = CGRect(x: CGFloat(step * 10), y: 20, width: 500, height: 400)
            lastExpectedRect = rect
            let gen = mailbox.publish([WindowFrameMutation(windowID: w1, frame: rect, animated: true)])
            #expect(gen == UInt64(step))
        }

        let preDrainMetrics = mailbox.metrics
        #expect(preDrainMetrics.totalPublished == 50)
        #expect(preDrainMetrics.overwrittenCount == 49)
        #expect(preDrainMetrics.deliveredCount == 0)
        #expect(preDrainMetrics.hasPending == true)

        let poppedBatch = try #require(await mailbox.takeNextBatch())
        #expect(poppedBatch.generation == 50)
        #expect(poppedBatch.mutations == [WindowFrameMutation(windowID: w1, frame: lastExpectedRect, animated: true)])

        let postDrainMetrics = mailbox.metrics
        #expect(postDrainMetrics.hasPending == false)
        #expect(postDrainMetrics.deliveredCount == 1)
        #expect(mailbox.pendingBatchSnapshot() == nil)

        mailbox.close()
        let nextAfterClose = await mailbox.takeNextBatch()
        #expect(nextAfterClose == nil)
    }

    @Test("T1-F14-02: TileAnimator (enableDisplayLink: false + step(dt:)) converges spring to target rect and settles")
    func tileAnimatorSpringConvergence() throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(mailbox: mailbox, enableDisplayLink: false)
        let w1 = WindowID(1411)

        let startRect = CGRect(x: 0, y: 0, width: 400, height: 400)
        let targetRect = CGRect(x: 500, y: 200, width: 600, height: 700)

        let accepted = animator.setTargets(
            [w1: targetRect],
            currentFrames: [w1: startRect],
            animated: true
        )
        #expect(accepted)
        #expect(animator.isAnimating)
        #expect(animator.activeWindowCount == 1)
        #expect(!animator.isDisplayLinkRunning)

        var xPositions: [CGFloat] = [startRect.origin.x]
        var lastMutations: [WindowFrameMutation] = []
        var stepCount = 0

        for _ in 0..<400 where animator.isAnimating {
            stepCount += 1
            lastMutations = animator.step(dt: 1.0 / 60.0)
            if let rect = lastMutations.first?.frame {
                xPositions.append(rect.origin.x)
            }
        }

        #expect(stepCount > 1)
        #expect(!animator.isAnimating)
        #expect(animator.activeWindowCount == 0)
        #expect(!animator.isDisplayLinkRunning)
        #expect(lastMutations == [WindowFrameMutation(windowID: w1, frame: targetRect, animated: true)])
        #expect(xPositions.first == 0)
        #expect(xPositions.contains(where: { $0 > 0 && $0 < targetRect.origin.x }))
        #expect(xPositions.last == targetRect.origin.x)
        #expect(mailbox.metrics.totalPublished == UInt64(stepCount))
        #expect(mailbox.pendingBatchSnapshot()?.mutations == lastMutations)
    }

    @Test("T1-F14-03: AnimationWindowWriter drains mailbox batches to E2EGatedWindowFrameApplier asynchronously")
    func animationWindowWriterDrainsToApplier() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let applier = E2EGatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(mailbox: mailbox, enableDisplayLink: false)
        let w1 = WindowID(1421)

        await writer.start()
        #expect(await writer.isRunning == true)

        let startRect = CGRect(x: 20, y: 40, width: 500, height: 450)
        let targetRect = CGRect(x: 640, y: 120, width: 760, height: 680)
        #expect(animator.setTargets([w1: targetRect], currentFrames: [w1: startRect], animated: true))

        for _ in 0..<400 where animator.isAnimating {
            _ = animator.step(dt: 1.0 / 60.0)
        }
        #expect(!animator.isAnimating)

        // Wait deterministically for the async actor consumer to drain the final coalesced target frame.
        for _ in 0..<500 {
            if applier.latestFramesByWindow[w1] == targetRect && !mailbox.metrics.hasPending {
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }

        let stats = await writer.stats()
        #expect(applier.latestFramesByWindow[w1] == targetRect)
        #expect(stats.batchesProcessed >= 1)
        #expect(stats.framesApplied >= 1)
        #expect(stats.writeErrors == 0)
        #expect(stats.lastAppliedGeneration != nil)
        #expect(!mailbox.metrics.hasPending)

        await writer.stop()
        #expect(await writer.isRunning == false)
    }

    @Test("T1-F14-04: LayoutUndoStack push/pop restores snapshots in strict LIFO order")
    func layoutUndoStackLIFOPushPop() async throws {
        let stack = LayoutUndoStack()
        let applier = E2EGatedWindowFrameApplier()
        let stageID = StageID()
        let w1 = WindowID(1431)
        let w2 = WindowID(1432)

        let s1 = LayoutSnapshot(
            stageID: stageID,
            mode: .bentoBox,
            reason: "S1",
            windowFrames: [
                w1: CGRect(x: 0, y: 0, width: 800, height: 900),
                w2: CGRect(x: 800, y: 0, width: 800, height: 900)
            ]
        )
        let s2 = LayoutSnapshot(
            stageID: stageID,
            mode: .bentoBox,
            reason: "S2",
            windowFrames: [
                w1: CGRect(x: 0, y: 0, width: 1000, height: 900),
                w2: CGRect(x: 1000, y: 0, width: 600, height: 900)
            ]
        )
        let s3 = LayoutSnapshot(
            stageID: stageID,
            mode: .bentoBox,
            reason: "S3",
            windowFrames: [
                w1: CGRect(x: 0, y: 0, width: 1200, height: 900),
                w2: CGRect(x: 1200, y: 0, width: 400, height: 900)
            ]
        )
        let s4Current = LayoutSnapshot(
            stageID: stageID,
            mode: .bentoBox,
            reason: "S4-Current",
            windowFrames: [
                w1: CGRect(x: 0, y: 0, width: 1400, height: 900),
                w2: CGRect(x: 1400, y: 0, width: 200, height: 900)
            ]
        )

        stack.push(s1)
        stack.push(s2)
        stack.push(s3)
        #expect(stack.undoCount == 3)
        #expect(stack.canUndo)
        #expect(!stack.canRedo)

        // First undo pops S3 and applies its frames.
        let restored1 = try #require(stack.popUndo(current: s4Current))
        #expect(restored1 == s3)
        #expect(stack.undoCount == 2)
        #expect(stack.redoCount == 1)
        _ = try await applier.applyBatchFrames(
            restored1.windowFrames
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { WindowFrameMutation(windowID: $0.key, frame: $0.value, animated: false) }
        )
        #expect(applier.latestFramesByWindow == s3.windowFrames)

        // Second undo pops S2 and leaves S1 at top of stack.
        let restored2 = try #require(stack.popUndo(current: restored1))
        #expect(restored2 == s2)
        #expect(stack.undoCount == 1)
        #expect(stack.redoCount == 2)
        #expect(stack.peekUndo() == s1)
        _ = try await applier.applyBatchFrames(
            restored2.windowFrames
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { WindowFrameMutation(windowID: $0.key, frame: $0.value, animated: false) }
        )
        #expect(applier.latestFramesByWindow == s2.windowFrames)

        // Redo restores S3 cleanly.
        let redone = try #require(stack.popRedo(current: restored2))
        #expect(redone == s3)
        #expect(stack.undoCount == 2)
        #expect(stack.redoCount == 1)
    }

    @Test("T1-F14-05: Pre-snap frame restoration restores exact pre-snap CGRect via LayoutUndoStack + WindowFrameApplying")
    func restorePreSnapFrameViaUndoStack() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let snapEngine = SnapEngine()
        let stack = LayoutUndoStack()
        let applier = E2EGatedWindowFrameApplier()
        let stageID = StageID()
        let w1 = WindowID(1441)

        let preSnapFrame = CGRect(x: 180, y: 140, width: 720, height: 540)
        let snappedFrame = snapEngine.targetFrame(for: .rightHalf, in: monitor)
        #expect(snappedFrame != preSnapFrame)

        // Record pre-snap snapshot before snapping window w1.
        let preSnapSnapshot = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "pre-snap",
            windowFrames: [w1: preSnapFrame]
        )
        stack.push(preSnapSnapshot)

        _ = try await applier.applyFrame(snappedFrame, to: w1, animated: false)
        #expect(applier.latestFramesByWindow[w1] == snappedFrame)

        // Restore pre-snap frame by popping from LayoutUndoStack and applying to WindowFrameApplying.
        let postSnapSnapshot = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "post-snap",
            windowFrames: [w1: snappedFrame]
        )
        let restored = try #require(stack.popUndo(current: postSnapSnapshot))
        let targetPreSnapRect = try #require(restored.windowFrames[w1])
        #expect(targetPreSnapRect == preSnapFrame)

        _ = try await applier.applyFrame(targetPreSnapRect, to: w1, animated: false)
        #expect(applier.latestFramesByWindow[w1] == preSnapFrame)
        #expect(stack.undoCount == 0)
        #expect(stack.canRedo == true)
    }
}
