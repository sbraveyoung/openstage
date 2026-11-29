@testable import OpenStageLayout
@testable import OpenStagePersistence
import CoreGraphics
import Foundation
import Testing

@Suite("M3 TileEngine & AutoBSPPlanner")
struct TileEngineAndAutoBSPTests {
    @Test("BSP insert, split, remove sibling promotion, directional focus, and swap")
    func bspTreeMutationsFocusAndSwap() {
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 25, width: 1600, height: 975)
        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")

        let w1 = WindowID(1)
        let w2 = WindowID(2)
        let w3 = WindowID(3)

        engine.insertWindow(w1, into: &tree)
        engine.insertWindow(w2, into: &tree, targetWindowID: w1, placement: .split(axis: .horizontal, slot: .second))
        engine.insertWindow(w3, into: &tree, targetWindowID: w2, placement: .split(axis: .vertical, slot: .second))

        let frames = engine.resolveFrames(tree: tree, in: safeArea, gap: 10)
        #expect(frames.count == 3)
        #expect(frames[w1]!.maxX < frames[w2]!.minX)
        #expect(frames[w2]!.maxY < frames[w3]!.minY)

        // Directional focus: currently focused on w3 (bottom-right)
        #expect(tree.focusedWindowID == w3)
        #expect(engine.focus(direction: .up, in: &tree, safeArea: safeArea, gap: 10) == w2)
        #expect(engine.focus(direction: .left, in: &tree, safeArea: safeArea, gap: 10) == w1)
        #expect(engine.focus(direction: .right, in: &tree, safeArea: safeArea, gap: 10) == w2)

        // Directional swap: w2 <-> w1
        let swapped = engine.swap(direction: .left, in: &tree, safeArea: safeArea, gap: 10)
        #expect(swapped != nil)
        let swappedFrames = engine.resolveFrames(tree: tree, in: safeArea, gap: 10)
        #expect(swappedFrames[w2] == frames[w1])
        #expect(swappedFrames[w1] == frames[w2])

        // Remove w1 (top-right): w3 promotes up to right half
        #expect(engine.removeWindow(w1, from: &tree))
        let afterRemove = engine.resolveFrames(tree: tree, in: safeArea, gap: 10)
        #expect(afterRemove.count == 2)
        #expect(afterRemove[w3]!.height == safeArea.height)
        #expect(tree.focusedWindowID != nil)
    }

    @Test("Split resize clamps to [0.15, 0.85] and enforces minLeafSize when feasible")
    func splitResizeAndMinLeafClamping() throws {
        let engine = TileEngine(defaultResizeDelta: 0.1, minLeafSize: 200)
        let safeArea = CGRect(x: 0, y: 0, width: 1010, height: 800) // usable width = 1000 with gap=10
        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")

        let w1 = WindowID(10)
        let w2 = WindowID(20)
        engine.insertWindow(w1, into: &tree)
        engine.insertWindow(w2, into: &tree, targetWindowID: w1, placement: .split(axis: .horizontal, slot: .second))

        let handles = engine.resolveSplits(tree: tree, in: safeArea, gap: 10)
        #expect(handles.count == 1)
        let splitID = handles[0].splitID

        // Without minLeafSize container, clamps to [0.15, 0.85]
        let clampedNoContainer = engine.resizeSplit(splitID: splitID, newRatio: 0.02, in: &tree)
        #expect(clampedNoContainer == 0.15)

        // With safeArea (usable=1000, minLeafSize=200 -> min ratio 0.20, max ratio 0.80)
        let clampedLow = engine.resizeSplit(splitID: splitID, newRatio: 0.05, in: &tree, safeArea: safeArea, gap: 10)
        #expect(clampedLow == 0.20)
        let clampedHigh = engine.resizeSplit(splitID: splitID, newRatio: 0.99, in: &tree, safeArea: safeArea, gap: 10)
        #expect(clampedHigh == 0.80)

        // Grow/shrink focused tile when focused is `.second` child (w2)
        tree.focusedWindowID = w2
        let afterGrow = try #require(engine.growFocusedTile(delta: 0.10, in: &tree, safeArea: safeArea, gap: 10))
        #expect(abs(afterGrow - 0.70) < 0.0001) // ratio decreases so second child grows from 0.20 -> 0.30
        let afterShrink = try #require(engine.shrinkFocusedTile(delta: 0.05, in: &tree, safeArea: safeArea, gap: 10))
        #expect(abs(afterShrink - 0.75) < 0.0001)
    }

    @Test("AutoBSPPlanner reconciles eligible windows deterministically and respects WindowLayoutEligibility")
    func autoBSPPlannerReconcileAndEligibility() {
        let planner = AutoBSPPlanner()
        let safeArea = CGRect(x: 0, y: 0, width: 1600, height: 1000)

        let eligibility = FakeWindowLayoutEligibility([
            WindowID(1): .tile,
            WindowID(2): .float,
            WindowID(3): .tile,
            WindowID(4): .ignoreTile,
            WindowID(5): .tile
        ])

        let candidates = [1, 2, 3, 4, 5].map {
            WindowLayoutCandidate(windowID: WindowID($0), pid: 100, bundleIdentifier: "com.test.app\($0)")
        }

        let initial = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")
        let planned = planner.reconcile(
            existing: initial,
            candidates: candidates,
            eligibility: eligibility,
            stageMode: .native,
            safeArea: safeArea,
            gap: 10
        )

        #expect(Set(planned.allWindowIDs) == Set([WindowID(1), WindowID(3), WindowID(5)]))
        let frames = planner.engine.resolveFrames(tree: planned, in: safeArea, gap: 10)
        #expect(frames.count == 3)
        // First split on wide 1600x1000 is horizontal; second splits largest leaf (w1: 795x1000) vertically because height > width!
        #expect(frames[WindowID(3)]!.height == 1000)
        #expect(frames[WindowID(1)]!.minY < frames[WindowID(5)]!.minY)

        // Balanced builder for 4 windows
        let balanced = planner.buildBalanced(
            windowIDs: [WindowID(11), WindowID(12), WindowID(13), WindowID(14)],
            safeArea: safeArea,
            gap: 8
        )
        let balancedFrames = planner.engine.resolveFrames(tree: balanced, in: safeArea, gap: 8)
        #expect(balancedFrames.count == 4)
        for rect in balancedFrames.values {
            #expect(rect.width > 700 && rect.height > 450)
        }
    }

    @Test("TileTreeRoot and TileEngine resist NaN/Inf ratio poisoning and deep split collapse")
    func nonFiniteRatioAndDeepSplitGracefulDegradation() throws {
        for badRatio in [CGFloat.nan, .infinity, -.infinity] {
            #expect(TileTreeRoot.clampRatio(badRatio) == 0.5)
        }

        let engine = TileEngine()
        let safeArea = CGRect(x: 10, y: 25, width: 1600, height: 975)
        var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN")
        engine.insertWindow(WindowID(1), into: &tree)
        engine.insertWindow(WindowID(2), into: &tree, targetWindowID: WindowID(1), placement: .split(axis: .horizontal, slot: .second), ratio: 0.7)

        let splitID = try #require(engine.resolveSplits(tree: tree, in: safeArea, gap: 8).first?.splitID)
        for badRatio in [CGFloat.nan, .infinity, -.infinity] {
            let result = engine.resizeSplit(splitID: splitID, newRatio: badRatio, in: &tree, safeArea: safeArea, gap: 8)
            #expect(result?.isFinite == true)
            #expect(result == 0.7)
            let frames = engine.resolveFrames(tree: tree, in: safeArea, gap: 8)
            for frame in frames.values {
                #expect(frame.minX.isFinite && frame.minY.isFinite && frame.width > 0 && frame.height > 0)
            }
        }

        // Deep 25-level chained horizontal splits inside 1600pt container must never collapse leaves to 0 width or escape safeArea
        var deepTree = TileTreeRoot(stageID: StageID(), displayStableKey: "DEEP")
        engine.insertWindow(WindowID(1), into: &deepTree)
        for idx in 2...26 {
            engine.insertWindow(
                WindowID(UInt32(idx)),
                into: &deepTree,
                targetWindowID: WindowID(UInt32(idx - 1)),
                placement: .split(axis: .horizontal, slot: .second),
                ratio: 0.5
            )
        }
        let deepFrames = engine.resolveFrames(tree: deepTree, in: safeArea, gap: 8)
        #expect(deepFrames.count == 26)
        for (_, frame) in deepFrames {
            #expect(frame.width >= 1.0 && frame.height >= 1.0)
            #expect(safeArea.contains(frame))
        }
    }

    @Test("TileEngine directionalNeighbor breaks exact geometric ties deterministically by lowest WindowID")
    func directionalNeighborDeterministicTieBreak() {
        let engine = TileEngine()
        let safeArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)

        // Left pane = WindowID(1); right side split vertically into WindowID(50) (top) and WindowID(10) (bottom)
        // Both right panes are equidistant horizontally and symmetric vertically from WindowID(1)'s center.
        let rightSplit = TileNode.split(
            SplitNode(
                axis: .vertical,
                ratio: 0.5,
                first: .leaf(WindowLeaf(windowID: WindowID(50))),
                second: .leaf(WindowLeaf(windowID: WindowID(10)))
            )
        )
        let root = TileNode.split(
            SplitNode(
                axis: .horizontal,
                ratio: 0.5,
                first: .leaf(WindowLeaf(windowID: WindowID(1))),
                second: rightSplit
            )
        )

        for _ in 0..<10 {
            var tree = TileTreeRoot(stageID: StageID(), displayStableKey: "MAIN", root: root, focusedWindowID: WindowID(1))
            let next = engine.focus(direction: .right, in: &tree, safeArea: safeArea, gap: 0)
            #expect(next == WindowID(10))
        }
    }
}
