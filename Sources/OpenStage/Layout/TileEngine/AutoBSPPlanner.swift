import OpenStagePersistence
import CoreGraphics
import Foundation

/// Deterministic BSP auto-tiler reconciling a stage's eligible windows into a balanced
/// longest-edge BSP tree.
public struct AutoBSPPlanner: Sendable, Equatable {
    public let engine: TileEngine
    public let preferFocusedLeaf: Bool

    public init(
        engine: TileEngine = TileEngine(),
        preferFocusedLeaf: Bool = false
    ) {
        self.engine = engine
        self.preferFocusedLeaf = preferFocusedLeaf
    }

    /// Reconciles `existing` against `eligibleWindows` (preserving existing relative structure,
    /// pruning closed/ineligible windows, and splitting largest/longest-edge leaf for newcomers).
    public func reconcile(
        existing: TileTreeRoot,
        eligibleWindows: [WindowID],
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> TileTreeRoot {
        var uniqueWindows: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in eligibleWindows where seen.insert(wid).inserted {
            uniqueWindows.append(wid)
        }

        var tree = existing
        let validSet = Set(uniqueWindows)

        // 1. Prune windows no longer present/eligible.
        for existingID in tree.allWindowIDs where !validSet.contains(existingID) {
            _ = engine.removeWindow(existingID, from: &tree)
        }

        // 2. Insert newcomers deterministically using largest leaf & longest-axis split.
        let currentSet = Set(tree.allWindowIDs)
        for newID in uniqueWindows where !currentSet.contains(newID) {
            if tree.root == nil {
                engine.insertWindow(newID, into: &tree)
                continue
            }

            let frames = engine.resolveFrames(tree: tree, in: safeArea, gap: gap)
            let targetID = selectTargetLeaf(in: tree, frames: frames)
            let targetFrame = targetID.flatMap { frames[$0] } ?? safeArea
            let axis: TileSplitAxis = targetFrame.width >= targetFrame.height ? .horizontal : .vertical

            engine.insertWindow(
                newID,
                into: &tree,
                targetWindowID: targetID,
                placement: .split(axis: axis, slot: .second),
                ratio: 0.5
            )
        }

        if let focused = tree.focusedWindowID, !validSet.contains(focused) {
            tree.focusedWindowID = tree.allWindowIDs.first
        } else if tree.focusedWindowID == nil {
            tree.focusedWindowID = tree.allWindowIDs.first
        }

        return tree
    }

    /// Reconciles using `WindowLayoutEligibility` so float / ignoreTile / center / excluded windows
    /// are filtered out automatically before BSP tree synthesis.
    public func reconcile(
        existing: TileTreeRoot,
        candidates: [WindowLayoutCandidate],
        eligibility: any WindowLayoutEligibility,
        stageMode: DefaultWindowMode = .native,
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> TileTreeRoot {
        let eligibleIDs = candidates.compactMap { candidate -> WindowID? in
            let decision = eligibility.evaluate(
                candidate,
                stageMode: stageMode,
                displayStableKey: existing.displayStableKey
            )
            return decision.isTileEligible ? candidate.windowID : nil
        }
        return reconcile(existing: existing, eligibleWindows: eligibleIDs, safeArea: safeArea, gap: gap)
    }

    /// Builds a balanced longest-edge BSP tree from scratch for `windowIDs`.
    public func buildBalanced(
        windowIDs: [WindowID],
        stageID: StageID = StageID(),
        displayStableKey: String = "primary",
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> TileTreeRoot {
        var unique: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in windowIDs where seen.insert(wid).inserted {
            unique.append(wid)
        }

        guard !unique.isEmpty else {
            return TileTreeRoot(stageID: stageID, displayStableKey: displayStableKey)
        }

        let rootNode = buildBalancedNode(ArraySlice(unique), in: safeArea, gap: max(0, gap))
        return TileTreeRoot(
            stageID: stageID,
            displayStableKey: displayStableKey,
            root: rootNode,
            focusedWindowID: unique.first
        )
    }

    /// Inserts `windowID` at the root facing branch `(axis, slot)` while preserving/reconciling
    /// existing windows in the opposite branch (#23 cross-display facing-side placement).
    public func insertFacingWindow(
        _ windowID: WindowID,
        into existingTree: TileTreeRoot?,
        existingWindowIDs: [WindowID],
        axis: TileSplitAxis,
        slot: TileChildSlot,
        stageID: StageID,
        displayStableKey: String,
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> TileTreeRoot {
        var others: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in existingWindowIDs where wid != windowID && seen.insert(wid).inserted {
            others.append(wid)
        }
        guard !others.isEmpty else {
            return TileTreeRoot(
                stageID: stageID,
                displayStableKey: displayStableKey,
                root: .leaf(WindowLeaf(windowID: windowID)),
                focusedWindowID: windowID
            )
        }

        let otherTree: TileTreeRoot
        if let existingTree, existingTree.root != nil {
            let pruned = reconcile(
                existing: existingTree,
                eligibleWindows: others,
                safeArea: safeArea,
                gap: gap
            )
            if pruned.root != nil {
                otherTree = pruned
            } else {
                otherTree = buildBalanced(
                    windowIDs: others,
                    stageID: stageID,
                    displayStableKey: displayStableKey,
                    safeArea: safeArea,
                    gap: gap
                )
            }
        } else {
            otherTree = buildBalanced(
                windowIDs: others,
                stageID: stageID,
                displayStableKey: displayStableKey,
                safeArea: safeArea,
                gap: gap
            )
        }

        guard let otherRoot = otherTree.root else {
            return TileTreeRoot(
                stageID: stageID,
                displayStableKey: displayStableKey,
                root: .leaf(WindowLeaf(windowID: windowID)),
                focusedWindowID: windowID
            )
        }

        let incomingLeaf = TileNode.leaf(WindowLeaf(windowID: windowID))
        let split = SplitNode(
            axis: axis,
            ratio: 0.5,
            first: slot == .first ? incomingLeaf : otherRoot,
            second: slot == .first ? otherRoot : incomingLeaf
        )
        return TileTreeRoot(
            stageID: stageID,
            displayStableKey: displayStableKey,
            root: .split(split),
            focusedWindowID: windowID
        )
    }

    private func selectTargetLeaf(in tree: TileTreeRoot, frames: [WindowID: CGRect]) -> WindowID? {
        if preferFocusedLeaf,
           let focused = tree.focusedWindowID,
           frames[focused] != nil {
            return focused
        }

        var bestID: WindowID?
        var bestArea: CGFloat = -1
        for windowID in tree.allWindowIDs {
            guard let frame = frames[windowID] else { continue }
            let area = max(0, frame.width) * max(0, frame.height)
            if area > bestArea {
                bestArea = area
                bestID = windowID
            }
        }
        return bestID ?? tree.allWindowIDs.last
    }

    private func buildBalancedNode(
        _ slice: ArraySlice<WindowID>,
        in rect: CGRect,
        gap: CGFloat
    ) -> TileNode {
        if slice.count == 1, let only = slice.first {
            return .leaf(WindowLeaf(windowID: only))
        }

        let mid = slice.startIndex + slice.count / 2
        let firstSlice = slice[slice.startIndex..<mid]
        let secondSlice = slice[mid..<slice.endIndex]

        let ratio = CGFloat(firstSlice.count) / CGFloat(slice.count)
        let clampedRatio = TileTreeRoot.clampRatio(ratio)
        let axis: TileSplitAxis = rect.width >= rect.height ? .horizontal : .vertical

        let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
            rect,
            axis: axis.layoutAxis,
            ratio: clampedRatio,
            gap: gap
        )

        return .split(
            SplitNode(
                axis: axis,
                ratio: clampedRatio,
                first: buildBalancedNode(firstSlice, in: firstRect, gap: gap),
                second: buildBalancedNode(secondSlice, in: secondRect, gap: gap)
            )
        )
    }
}
