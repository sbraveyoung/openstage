@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
import CoreGraphics
import Foundation
import Testing

@Suite("PresetTileTreeBuilder & Native Placement")
struct PresetTileTreeBuilderTests {
    private let stageID = StageID(UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!)
    private let displayKey = "MAIN-DISPLAY"
    private let safeArea = CGRect(x: 0, y: 25, width: 1600, height: 975)

    private func makeSplitPreset(
        ratio1: Double = 0.5,
        ratio2: Double = 0.5,
        canvasBounds: PersistedRect = BentoPreset.fullScreenCanvasBounds,
        pinned1: [String] = [],
        pinned2: [String] = [],
        pinned3: [String] = []
    ) -> BentoPreset {
        BentoPreset(
            id: UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000001")!,
            name: "Builder Test Trio",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000001")!,
                axis: .horizontal,
                ratio: ratio1,
                first: .pane(
                    id: UUID(uuidString: "DDDDDDDD-0000-4000-8000-000000000001")!,
                    title: "Left",
                    pinnedBundleIDs: pinned1,
                    activeTabIndex: 0
                ),
                second: .split(
                    id: UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000002")!,
                    axis: .vertical,
                    ratio: ratio2,
                    first: .pane(
                        id: UUID(uuidString: "DDDDDDDD-0000-4000-8000-000000000002")!,
                        title: "TopRight",
                        pinnedBundleIDs: pinned2,
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: UUID(uuidString: "DDDDDDDD-0000-4000-8000-000000000003")!,
                        title: "BottomRight",
                        pinnedBundleIDs: pinned3,
                        activeTabIndex: 0
                    )
                )
            ),
            canvasBounds: canvasBounds
        )
    }

    // MARK: - buildTileTree (.bentoBox)

    @Test("buildTileTree preserves split axes, clamps out-of-range ratios, and matches TileEngine geometry")
    func buildTileTreePreservesAxesAndClampsRatios() throws {
        let preset = makeSplitPreset(ratio1: 0.05, ratio2: 0.96)
        let originalSnapshot = preset

        let w1 = WindowID(101)
        let w2 = WindowID(102)
        let w3 = WindowID(103)
        let candidates: [(windowID: WindowID, bundleID: String?)] = [
            (w1, "com.example.one"),
            (w2, "com.example.two"),
            (w3, "com.example.three")
        ]

        let result = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: candidates,
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea,
            gap: 10
        )

        #expect(preset == originalSnapshot)
        #expect(result.canvasRect == BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea))
        #expect(result.assignedWindowIDs == [w1, w2, w3])
        #expect(result.overflowWindowIDs.isEmpty)

        guard case let .split(rootSplit) = result.tree.root else {
            Issue.record("Expected root split node")
            return
        }
        #expect(rootSplit.axis == .horizontal)
        #expect(abs(rootSplit.ratio - 0.15) < 0.0001)

        guard case let .leaf(leftLeaf) = rootSplit.first else {
            Issue.record("Expected left window leaf")
            return
        }
        #expect(leftLeaf.windowID == w1)

        guard case let .split(rightSplit) = rootSplit.second else {
            Issue.record("Expected right vertical split")
            return
        }
        #expect(rightSplit.axis == .vertical)
        #expect(abs(rightSplit.ratio - 0.85) < 0.0001)

        let frames = TileEngine().resolveFrames(tree: result.tree, in: result.canvasRect, gap: 10)
        #expect(frames.count == 3)
        #expect(frames[w1]!.maxX < frames[w2]!.minX)
        #expect(frames[w2]!.maxY < frames[w3]!.minY)
    }

    @Test("buildTileTree routes pinnedBundleIDs case-insensitively before remaining z-order candidates")
    func buildTileTreeRoutesPinnedBundleIDsFirst() throws {
        let preset = makeSplitPreset(
            pinned1: ["com.apple.Terminal"],
            pinned2: [],
            pinned3: ["com.apple.Safari"]
        )
        let wXcode = WindowID(201)
        let wSafari = WindowID(202)
        let wTerminal = WindowID(203)
        let candidates: [(windowID: WindowID, bundleID: String?)] = [
            (wXcode, "com.apple.dt.Xcode"),
            (wSafari, "COM.APPLE.SAFARI"),
            (wTerminal, "com.apple.terminal")
        ]

        let result = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: candidates,
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea
        )

        let frames = TileEngine().resolveFrames(tree: result.tree, in: result.canvasRect, gap: 0)
        #expect(frames.count == 3)
        // Left pane -> Terminal, BottomRight -> Safari, TopRight -> leftover Xcode
        #expect(frames[wTerminal]!.minX == result.canvasRect.minX)
        #expect(frames[wTerminal]!.height == result.canvasRect.height)
        #expect(frames[wXcode]!.minX > frames[wTerminal]!.minX)
        #expect(frames[wXcode]!.minY < frames[wSafari]!.minY)
    }

    @Test("buildTileTree collapses empty branches proportionally when window count is less than panes")
    func buildTileTreeCollapsesEmptyBranchesWhenFewerWindowsThanPanes() throws {
        let preset = makeSplitPreset(ratio1: 0.6, ratio2: 0.5)
        let w1 = WindowID(301)
        let w2 = WindowID(302)

        let result = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: [(w1, "com.test.a"), (w2, "com.test.b")],
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea,
            gap: 8
        )

        #expect(result.assignedWindowIDs == [w1, w2])
        #expect(result.overflowWindowIDs.isEmpty)
        #expect(Set(result.tree.allWindowIDs) == Set([w1, w2]))

        let splits = TileEngine().resolveSplits(tree: result.tree, in: result.canvasRect, gap: 8)
        #expect(splits.count == 1)

        let frames = TileEngine().resolveFrames(tree: result.tree, in: result.canvasRect, gap: 8)
        #expect(frames.count == 2)
        // Both panes expand vertically to fill full canvasRect height because the 3rd pane collapsed.
        #expect(frames[w1]!.height == result.canvasRect.height)
        #expect(frames[w2]!.height == result.canvasRect.height)
    }

    @Test("buildTileTree sub-splits overflow windows with AutoBSPPlanner when keepExtraWindowsFloating is false")
    func buildTileTreeSubSplitsOverflowWindowsWhenNotFloating() throws {
        let preset = makeSplitPreset(ratio1: 0.5, ratio2: 0.5)
        let windows = (1...5).map { (WindowID(UInt32(400 + $0)), Optional("com.test.w\($0)")) }

        let result = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: windows,
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea,
            gap: 8,
            keepExtraWindowsFloating: false
        )

        #expect(result.assignedWindowIDs.count == 5)
        #expect(result.overflowWindowIDs.isEmpty)
        #expect(Set(result.tree.allWindowIDs) == Set(windows.map(\.0)))

        let frames = TileEngine().resolveFrames(tree: result.tree, in: result.canvasRect, gap: 8)
        #expect(frames.count == 5)
        for (_, frame) in frames {
            #expect(frame.width > 0 && frame.height > 0)
            #expect(result.canvasRect.contains(frame))
        }
    }

    @Test("buildTileTree keeps overflow windows floating when keepExtraWindowsFloating is true")
    func buildTileTreeRespectsKeepExtraWindowsFloating() throws {
        let preset = makeSplitPreset(ratio1: 0.5, ratio2: 0.5)
        let windows = (1...5).map { (WindowID(UInt32(500 + $0)), Optional("com.test.w\($0)")) }

        let result = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: windows,
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea,
            gap: 8,
            keepExtraWindowsFloating: true
        )

        #expect(result.assignedWindowIDs == [WindowID(501), WindowID(502), WindowID(503)])
        #expect(result.overflowWindowIDs == [WindowID(504), WindowID(505)])
        #expect(Set(result.tree.allWindowIDs) == Set([WindowID(501), WindowID(502), WindowID(503)]))
    }

    @Test("buildTileTree returns empty TileTreeRoot cleanly for zero windows and honors focusedWindowID")
    func buildTileTreeHandlesZeroWindowsAndCanvasBounds() throws {
        let partialBounds = PersistedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let preset = makeSplitPreset(canvasBounds: partialBounds)

        let emptyResult = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: [],
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea
        )

        #expect(emptyResult.tree.root == nil)
        #expect(emptyResult.assignedWindowIDs.isEmpty)
        #expect(emptyResult.overflowWindowIDs.isEmpty)
        #expect(emptyResult.canvasRect == BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea))

        let focused = WindowID(602)
        let populated = PresetTileTreeBuilder.buildTileTree(
            preset: preset,
            candidates: [(WindowID(601), "com.a"), (focused, "com.b")],
            stageID: stageID,
            displayStableKey: displayKey,
            safeArea: safeArea,
            focusedWindowID: focused
        )
        #expect(populated.tree.focusedWindowID == focused)
        #expect(populated.canvasRect == BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea))
    }

    // MARK: - solveNativePlacementFrames (.native)

    @Test("solveNativePlacementFrames computes one-shot frames with pinned priority, gap, and partial canvasBounds")
    func solveNativePlacementFramesRespectsCanvasBoundsPinnedAndOverflow() throws {
        let partialBounds = PersistedRect(x: 0.1, y: 0.08, width: 0.8, height: 0.84)
        let preset = makeSplitPreset(
            ratio1: 0.5,
            ratio2: 0.5,
            canvasBounds: partialBounds,
            pinned1: ["com.pinned.primary"]
        )
        let wOverflow = WindowID(701)
        let wPinned = WindowID(702)
        let wThird = WindowID(703)
        let wFourth = WindowID(704)

        let plan = PresetTileTreeBuilder.solveNativePlacementFrames(
            preset: preset,
            candidates: [
                (wOverflow, "com.other.one"),
                (wPinned, "COM.PINNED.PRIMARY"),
                (wThird, "com.other.two"),
                (wFourth, "com.other.three")
            ],
            in: safeArea,
            gap: 12
        )

        let expectedCanvas = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)
        #expect(plan.canvasRect == expectedCanvas)
        #expect(plan.framesByWindowID.count == 3)
        #expect(plan.framesByWindowID[wFourth] == nil)
        #expect(plan.framesByWindowID[wPinned]!.minX == expectedCanvas.minX)
        for (_, frame) in plan.framesByWindowID {
            #expect(expectedCanvas.contains(frame))
            #expect(frame.width > 0 && frame.height > 0)
        }
        // Gap between left primary and right column
        #expect(plan.framesByWindowID[wPinned]!.maxX < plan.framesByWindowID[wOverflow]!.minX)
    }

    @Test("solveNativePlacementFrames handles zero candidates and fewer candidates than panes")
    func solveNativePlacementFramesHandlesZeroAndSparseCandidates() throws {
        let preset = makeSplitPreset()

        let emptyPlan = PresetTileTreeBuilder.solveNativePlacementFrames(
            preset: preset,
            candidates: [],
            in: safeArea,
            gap: 8
        )
        #expect(emptyPlan.framesByWindowID.isEmpty)
        #expect(emptyPlan.canvasRect == BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea))

        let w1 = WindowID(801)
        let w2 = WindowID(802)
        let sparsePlan = PresetTileTreeBuilder.solveNativePlacementFrames(
            preset: preset,
            candidates: [(w1, "com.test.one"), (w2, "com.test.two")],
            in: safeArea,
            gap: 8
        )
        #expect(sparsePlan.framesByWindowID.count == 2)
        #expect(sparsePlan.framesByWindowID[w1] != sparsePlan.framesByWindowID[w2])
    }

    @Test("solveNativePlacementFrames returns empty frames for zero or negative safeArea")
    func solveNativePlacementFramesGuardsNonPositiveCanvasRect() {
        let preset = makeSplitPreset()
        let candidates: [(windowID: WindowID, bundleID: String?)] = [
            (WindowID(901), "com.test.one"),
            (WindowID(902), "com.test.two")
        ]

        let zeroPlan = PresetTileTreeBuilder.solveNativePlacementFrames(
            preset: preset,
            candidates: candidates,
            in: .zero,
            gap: 8
        )
        #expect(zeroPlan.framesByWindowID.isEmpty)

        let negativeWidthPlan = PresetTileTreeBuilder.solveNativePlacementFrames(
            preset: preset,
            candidates: candidates,
            in: CGRect(x: 0, y: 0, width: -10, height: 600),
            gap: 8
        )
        #expect(negativeWidthPlan.framesByWindowID.isEmpty)
    }
}
