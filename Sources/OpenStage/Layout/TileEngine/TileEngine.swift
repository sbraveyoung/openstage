import OpenStagePersistence
import CoreGraphics
import Foundation

/// Pure BSP tiling engine solving leaf frames, split handles, insertions, removals,
/// directional focus/swap, and constrained split resizing in CG/AX coordinates.
public struct TileEngine: Sendable, Equatable {
    public let defaultResizeDelta: CGFloat
    public let minLeafSize: CGFloat
    public let defaultDividerHitThickness: CGFloat

    public init(
        defaultResizeDelta: CGFloat = 0.05,
        minLeafSize: CGFloat = TileTreeRoot.defaultMinLeafSize,
        defaultDividerHitThickness: CGFloat = 10.0
    ) {
        self.defaultResizeDelta = max(0.01, min(0.25, defaultResizeDelta))
        self.minLeafSize = max(0, minLeafSize)
        self.defaultDividerHitThickness = max(4.0, defaultDividerHitThickness)
    }

    // MARK: - Frame & Handle Resolution

    /// Solves final CG/AX rectangles for every leaf window in `tree` within `safeArea` using `gap`.
    public func resolveFrames(
        tree: TileTreeRoot,
        in safeArea: CGRect,
        gap: CGFloat = 0
    ) -> [WindowID: CGRect] {
        guard let root = tree.root, safeArea.width > 0, safeArea.height > 0 else {
            return [:]
        }
        var frames: [WindowID: CGRect] = [:]
        solveNodeFrames(root, in: safeArea, gap: max(0, gap), frames: &frames)
        return frames
    }

    /// Solves interactive divider handles for every `SplitNode` in `tree` within `safeArea`.
    public func resolveSplits(
        tree: TileTreeRoot,
        in safeArea: CGRect,
        gap: CGFloat = 0,
        dividerThickness: CGFloat? = nil
    ) -> [TileSplitHandle] {
        guard let root = tree.root, safeArea.width > 0, safeArea.height > 0 else {
            return []
        }
        let effectiveThickness = max(max(0, gap), dividerThickness ?? defaultDividerHitThickness)
        var handles: [TileSplitHandle] = []
        collectSplitHandles(
            root,
            in: safeArea,
            gap: max(0, gap),
            dividerThickness: effectiveThickness,
            handles: &handles
        )
        return handles
    }

    /// Resolves the target leaf rectangle and resulting `first`/`second` preview rects for a BSP drag insertion.
    public func previewInsertion(
        targetWindowID: WindowID?,
        placement: TileInsertionPlacement,
        ratio: CGFloat = 0.5,
        tree: TileTreeRoot,
        in safeArea: CGRect,
        gap: CGFloat = 0
    ) -> (targetLeafFrame: CGRect, insertedSlotFrame: CGRect, siblingSlotFrame: CGRect)? {
        let frames = resolveFrames(tree: tree, in: safeArea, gap: gap)
        let leafFrame: CGRect
        if let targetWindowID, let resolved = frames[targetWindowID] {
            leafFrame = resolved
        } else if let focused = tree.focusedWindowID, let resolved = frames[focused] {
            leafFrame = resolved
        } else if let firstWindow = tree.allWindowIDs.first, let resolved = frames[firstWindow] {
            leafFrame = resolved
        } else {
            return (safeArea, safeArea, safeArea)
        }

        let (axis, slot) = placement.axisAndSlot
        let (first, second, _) = LayoutGeometry.splitRect(
            leafFrame,
            axis: axis.layoutAxis,
            ratio: TileTreeRoot.clampRatio(ratio),
            gap: max(0, gap)
        )
        switch slot {
        case .first:
            return (leafFrame, first, second)
        case .second:
            return (leafFrame, second, first)
        }
    }

    // MARK: - Tree Mutations

    /// Inserts `windowID` into `tree`. If `windowID` already exists in `tree`, returns without duplicating it.
    @discardableResult
    public func insertWindow(
        _ windowID: WindowID,
        into tree: inout TileTreeRoot,
        targetWindowID: WindowID? = nil,
        placement: TileInsertionPlacement = .split(axis: .horizontal, slot: .second),
        ratio: CGFloat = 0.5
    ) -> Bool {
        if tree.root?.containsWindow(windowID) == true {
            tree.focusedWindowID = windowID
            return false
        }

        let newLeaf = TileNode.leaf(WindowLeaf(windowID: windowID))
        guard let existingRoot = tree.root else {
            tree.root = newLeaf
            tree.focusedWindowID = windowID
            return true
        }

        let effectiveTarget = targetWindowID
            ?? tree.focusedWindowID
            ?? existingRoot.allWindowIDs.last
        let (axis, slot) = placement.axisAndSlot
        let clampedRatio = TileTreeRoot.clampRatio(ratio)

        if let effectiveTarget, existingRoot.containsWindow(effectiveTarget) {
            tree.root = replaceLeaf(
                in: existingRoot,
                targetWindowID: effectiveTarget,
                withNewLeaf: newLeaf,
                axis: axis,
                slot: slot,
                ratio: clampedRatio
            )
        } else {
            let split = SplitNode(
                axis: axis,
                ratio: clampedRatio,
                first: slot == .first ? newLeaf : existingRoot,
                second: slot == .first ? existingRoot : newLeaf
            )
            tree.root = .split(split)
        }
        tree.focusedWindowID = windowID
        return true
    }

    /// Explicitly splits `existingWindowID` with `newWindowID` along `axis`.
    @discardableResult
    public func splitWindow(
        _ existingWindowID: WindowID,
        with newWindowID: WindowID,
        axis: TileSplitAxis,
        slot: TileChildSlot = .second,
        ratio: CGFloat = 0.5,
        in tree: inout TileTreeRoot
    ) -> Bool {
        guard existingWindowID != newWindowID else { return false }
        if tree.root == nil {
            tree.root = .leaf(WindowLeaf(windowID: existingWindowID))
        }
        guard tree.root?.containsWindow(existingWindowID) == true else {
            return false
        }
        return insertWindow(
            newWindowID,
            into: &tree,
            targetWindowID: existingWindowID,
            placement: .split(axis: axis, slot: slot),
            ratio: ratio
        )
    }

    /// Removes `windowID` from `tree`, promoting its surviving sibling and updating `focusedWindowID`.
    @discardableResult
    public func removeWindow(_ windowID: WindowID, from tree: inout TileTreeRoot) -> Bool {
        guard let root = tree.root, root.containsWindow(windowID) else {
            return false
        }
        let previousOrdered = root.allWindowIDs
        let removedIndex = previousOrdered.firstIndex(of: windowID) ?? 0
        let updatedRoot = removeLeaf(windowID, in: root)
        tree.root = updatedRoot

        if tree.focusedWindowID == windowID || tree.focusedWindowID == nil {
            let remaining = updatedRoot?.allWindowIDs ?? []
            if remaining.isEmpty {
                tree.focusedWindowID = nil
            } else {
                let fallbackIndex = min(removedIndex, remaining.count - 1)
                tree.focusedWindowID = remaining[fallbackIndex]
            }
        }
        return true
    }

    // MARK: - Directional Focus & Swapping

    /// Moves focus to the best-matching neighbor in `direction` using solved CG/AX geometry.
    @discardableResult
    public func focus(
        direction: TileNavigationDirection,
        in tree: inout TileTreeRoot,
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> WindowID? {
        guard let target = directionalNeighbor(
            direction: direction,
            in: tree,
            safeArea: safeArea,
            gap: gap
        ) else {
            return nil
        }
        tree.focusedWindowID = target
        return target
    }

    @discardableResult
    public func focusNext(in tree: inout TileTreeRoot) -> WindowID? {
        let windows = tree.allWindowIDs
        guard !windows.isEmpty else { return nil }
        guard let focused = tree.focusedWindowID,
              let idx = windows.firstIndex(of: focused) else {
            tree.focusedWindowID = windows[0]
            return windows[0]
        }
        let next = windows[(idx + 1) % windows.count]
        tree.focusedWindowID = next
        return next
    }

    @discardableResult
    public func focusPrevious(in tree: inout TileTreeRoot) -> WindowID? {
        let windows = tree.allWindowIDs
        guard !windows.isEmpty else { return nil }
        guard let focused = tree.focusedWindowID,
              let idx = windows.firstIndex(of: focused) else {
            tree.focusedWindowID = windows[0]
            return windows[0]
        }
        let prev = windows[(idx - 1 + windows.count) % windows.count]
        tree.focusedWindowID = prev
        return prev
    }

    /// Swaps the currently focused window with its directional neighbor without mutating tree topology.
    @discardableResult
    public func swap(
        direction: TileNavigationDirection,
        in tree: inout TileTreeRoot,
        safeArea: CGRect,
        gap: CGFloat = 0
    ) -> (WindowID, WindowID)? {
        guard let focused = tree.focusedWindowID ?? tree.allWindowIDs.first,
              let neighbor = directionalNeighbor(
                direction: direction,
                in: tree,
                safeArea: safeArea,
                gap: gap
              ),
              focused != neighbor else {
            return nil
        }
        guard swapWindows(focused, neighbor, in: &tree) else {
            return nil
        }
        return (focused, neighbor)
    }

    /// Swaps `firstWindowID` and `secondWindowID` leaf payloads in place.
    @discardableResult
    public func swapWindows(
        _ firstWindowID: WindowID,
        _ secondWindowID: WindowID,
        in tree: inout TileTreeRoot
    ) -> Bool {
        guard firstWindowID != secondWindowID,
              let root = tree.root,
              root.containsWindow(firstWindowID),
              root.containsWindow(secondWindowID) else {
            return false
        }
        tree.root = swapLeafPayloads(in: root, a: firstWindowID, b: secondWindowID)
        return true
    }

    // MARK: - Split Resizing & Ratio Clamping

    /// Updates `splitID`'s ratio, clamping to `[0.15, 0.85]` and optionally preserving `minLeafSize`
    /// within the split's resolved container in `safeArea`. Non-finite `newRatio` keeps the existing ratio.
    @discardableResult
    public func resizeSplit(
        splitID: UUID,
        newRatio: CGFloat,
        in tree: inout TileTreeRoot,
        safeArea: CGRect? = nil,
        gap: CGFloat = 0,
        minLeafSize overrideMinLeafSize: CGFloat? = nil
    ) -> CGFloat? {
        guard let root = tree.root else { return nil }
        guard let existingSplit = root.findSplit(id: splitID) else { return nil }

        let effectiveMinLeaf = max(0, overrideMinLeafSize ?? minLeafSize)
        var effectiveBounds = (min: TileTreeRoot.minRatio, max: TileTreeRoot.maxRatio)
        if let safeArea,
           let handle = resolveSplits(tree: tree, in: safeArea, gap: gap)
            .first(where: { $0.splitID == splitID }) {
            let span = handle.axis == .horizontal ? handle.containerFrame.width : handle.containerFrame.height
            let safeGap = max(0, gap)
            let usable = max(0, span - safeGap)
            if usable > 0 && effectiveMinLeaf > 0 {
                let firstMinSpan = existingSplit.first.requiredMinSpan(
                    along: handle.axis,
                    minLeafSize: effectiveMinLeaf,
                    gap: safeGap
                )
                let secondMinSpan = existingSplit.second.requiredMinSpan(
                    along: handle.axis,
                    minLeafSize: effectiveMinLeaf,
                    gap: safeGap
                )
                let totalRequired = firstMinSpan + secondMinSpan
                if usable >= totalRequired {
                    let minAllowed = firstMinSpan / usable
                    let maxAllowed = 1.0 - (secondMinSpan / usable)
                    let combinedMin = max(TileTreeRoot.minRatio, minAllowed)
                    let combinedMax = min(TileTreeRoot.maxRatio, maxAllowed)
                    if combinedMin <= combinedMax {
                        effectiveBounds = (combinedMin, combinedMax)
                    } else {
                        let proportional = TileTreeRoot.clampRatio(firstMinSpan / totalRequired)
                        effectiveBounds = (proportional, proportional)
                    }
                } else if totalRequired > 0 {
                    // Container is narrower than the nested leaves' combined minimum span;
                    // allocate proportionally to each branch's required minimum span.
                    let proportional = TileTreeRoot.clampRatio(firstMinSpan / totalRequired)
                    effectiveBounds = (proportional, proportional)
                } else {
                    effectiveBounds = (0.5, 0.5)
                }
            }
        }

        let targetRatio = newRatio.isFinite ? newRatio : TileTreeRoot.clampRatio(existingSplit.ratio)
        let clamped = min(max(targetRatio, effectiveBounds.min), effectiveBounds.max)
        var didUpdate = false
        tree.root = updateSplitRatio(in: root, splitID: splitID, newRatio: clamped, didUpdate: &didUpdate)
        return didUpdate ? clamped : nil
    }

    /// Grows the focused leaf by adjusting its nearest parent split ratio.
    @discardableResult
    public func growFocusedTile(
        delta: CGFloat? = nil,
        in tree: inout TileTreeRoot,
        safeArea: CGRect? = nil,
        gap: CGFloat = 0,
        minLeafSize overrideMinLeafSize: CGFloat? = nil
    ) -> CGFloat? {
        adjustFocusedTile(
            delta: abs(delta ?? defaultResizeDelta),
            in: &tree,
            safeArea: safeArea,
            gap: gap,
            minLeafSize: overrideMinLeafSize
        )
    }

    /// Shrinks the focused leaf by adjusting its nearest parent split ratio.
    @discardableResult
    public func shrinkFocusedTile(
        delta: CGFloat? = nil,
        in tree: inout TileTreeRoot,
        safeArea: CGRect? = nil,
        gap: CGFloat = 0,
        minLeafSize overrideMinLeafSize: CGFloat? = nil
    ) -> CGFloat? {
        adjustFocusedTile(
            delta: -abs(delta ?? defaultResizeDelta),
            in: &tree,
            safeArea: safeArea,
            gap: gap,
            minLeafSize: overrideMinLeafSize
        )
    }

    /// Adjusts the nearest parent split of `focusedWindowID` so the focused leaf grows when `delta > 0`
    /// and shrinks when `delta < 0`.
    @discardableResult
    public func adjustFocusedTile(
        delta: CGFloat,
        in tree: inout TileTreeRoot,
        safeArea: CGRect? = nil,
        gap: CGFloat = 0,
        minLeafSize overrideMinLeafSize: CGFloat? = nil
    ) -> CGFloat? {
        guard let root = tree.root,
              let focused = tree.focusedWindowID ?? root.allWindowIDs.first,
              let parent = findParentSplit(of: focused, in: root) else {
            return nil
        }

        let signedDelta = (parent.slot == .first) ? delta : -delta
        return resizeSplit(
            splitID: parent.split.id,
            newRatio: parent.split.ratio + signedDelta,
            in: &tree,
            safeArea: safeArea,
            gap: gap,
            minLeafSize: overrideMinLeafSize
        )
    }

    // MARK: - Private Tree Helpers

    private func solveNodeFrames(
        _ node: TileNode,
        in rect: CGRect,
        gap: CGFloat,
        frames: inout [WindowID: CGRect]
    ) {
        switch node {
        case let .leaf(leaf):
            frames[leaf.windowID] = rect
        case let .split(split):
            let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
                rect,
                axis: split.axis.layoutAxis,
                ratio: split.ratio,
                gap: gap
            )
            if firstRect.width >= 1, firstRect.height >= 1, secondRect.width >= 1, secondRect.height >= 1 {
                solveNodeFrames(split.first, in: firstRect, gap: gap, frames: &frames)
                solveNodeFrames(split.second, in: secondRect, gap: gap, frames: &frames)
            } else {
                // Deep split below gap budget: retry without inner gap before falling back to container rect.
                let (noGapFirst, noGapSecond, _) = LayoutGeometry.splitRect(
                    rect,
                    axis: split.axis.layoutAxis,
                    ratio: split.ratio,
                    gap: 0
                )
                if noGapFirst.width >= 1, noGapFirst.height >= 1, noGapSecond.width >= 1, noGapSecond.height >= 1 {
                    solveNodeFrames(split.first, in: noGapFirst, gap: 0, frames: &frames)
                    solveNodeFrames(split.second, in: noGapSecond, gap: 0, frames: &frames)
                } else {
                    // Container span is below minimum 2pt viability; preserve non-zero bounds inside `rect`.
                    solveNodeFrames(split.first, in: rect, gap: 0, frames: &frames)
                    solveNodeFrames(split.second, in: rect, gap: 0, frames: &frames)
                }
            }
        }
    }

    private func collectSplitHandles(
        _ node: TileNode,
        in rect: CGRect,
        gap: CGFloat,
        dividerThickness: CGFloat,
        handles: inout [TileSplitHandle]
    ) {
        guard case let .split(split) = node else { return }
        let (firstRect, secondRect, dividerRect) = LayoutGeometry.splitRect(
            rect,
            axis: split.axis.layoutAxis,
            ratio: split.ratio,
            gap: gap,
            dividerThickness: dividerThickness
        )
        handles.append(
            TileSplitHandle(
                splitID: split.id,
                axis: split.axis,
                ratio: split.ratio,
                containerFrame: rect,
                dividerFrame: dividerRect,
                firstFrame: firstRect,
                secondFrame: secondRect
            )
        )
        collectSplitHandles(split.first, in: firstRect, gap: gap, dividerThickness: dividerThickness, handles: &handles)
        collectSplitHandles(split.second, in: secondRect, gap: gap, dividerThickness: dividerThickness, handles: &handles)
    }

    private func replaceLeaf(
        in node: TileNode,
        targetWindowID: WindowID,
        withNewLeaf newLeaf: TileNode,
        axis: TileSplitAxis,
        slot: TileChildSlot,
        ratio: CGFloat
    ) -> TileNode {
        switch node {
        case let .leaf(leaf):
            guard leaf.windowID == targetWindowID else {
                return node
            }
            let first = (slot == .first) ? newLeaf : node
            let second = (slot == .first) ? node : newLeaf
            return .split(SplitNode(axis: axis, ratio: ratio, first: first, second: second))

        case var .split(split):
            if split.first.containsWindow(targetWindowID) {
                split.first = replaceLeaf(
                    in: split.first,
                    targetWindowID: targetWindowID,
                    withNewLeaf: newLeaf,
                    axis: axis,
                    slot: slot,
                    ratio: ratio
                )
            } else if split.second.containsWindow(targetWindowID) {
                split.second = replaceLeaf(
                    in: split.second,
                    targetWindowID: targetWindowID,
                    withNewLeaf: newLeaf,
                    axis: axis,
                    slot: slot,
                    ratio: ratio
                )
            }
            return .split(split)
        }
    }

    private func removeLeaf(_ windowID: WindowID, in node: TileNode) -> TileNode? {
        switch node {
        case let .leaf(leaf):
            return leaf.windowID == windowID ? nil : node

        case var .split(split):
            if split.first.containsWindow(windowID) {
                if let updatedFirst = removeLeaf(windowID, in: split.first) {
                    split.first = updatedFirst
                    return .split(split)
                }
                return split.second
            }
            if split.second.containsWindow(windowID) {
                if let updatedSecond = removeLeaf(windowID, in: split.second) {
                    split.second = updatedSecond
                    return .split(split)
                }
                return split.first
            }
            return .split(split)
        }
    }

    private func swapLeafPayloads(in node: TileNode, a: WindowID, b: WindowID) -> TileNode {
        switch node {
        case var .leaf(leaf):
            if leaf.windowID == a {
                leaf.windowID = b
            } else if leaf.windowID == b {
                leaf.windowID = a
            }
            return .leaf(leaf)
        case var .split(split):
            split.first = swapLeafPayloads(in: split.first, a: a, b: b)
            split.second = swapLeafPayloads(in: split.second, a: a, b: b)
            return .split(split)
        }
    }

    private func updateSplitRatio(
        in node: TileNode,
        splitID: UUID,
        newRatio: CGFloat,
        didUpdate: inout Bool
    ) -> TileNode {
        guard case var .split(split) = node else { return node }
        if split.id == splitID {
            split.ratio = newRatio
            didUpdate = true
            return .split(split)
        }
        split.first = updateSplitRatio(in: split.first, splitID: splitID, newRatio: newRatio, didUpdate: &didUpdate)
        if !didUpdate {
            split.second = updateSplitRatio(in: split.second, splitID: splitID, newRatio: newRatio, didUpdate: &didUpdate)
        }
        return .split(split)
    }

    private func findParentSplit(
        of windowID: WindowID,
        in node: TileNode
    ) -> (split: SplitNode, slot: TileChildSlot)? {
        guard case let .split(split) = node else { return nil }
        if case let .leaf(firstLeaf) = split.first, firstLeaf.windowID == windowID {
            return (split, .first)
        }
        if case let .leaf(secondLeaf) = split.second, secondLeaf.windowID == windowID {
            return (split, .second)
        }
        if split.first.containsWindow(windowID) {
            return findParentSplit(of: windowID, in: split.first)
        }
        if split.second.containsWindow(windowID) {
            return findParentSplit(of: windowID, in: split.second)
        }
        return nil
    }

    private func directionalNeighbor(
        direction: TileNavigationDirection,
        in tree: TileTreeRoot,
        safeArea: CGRect,
        gap: CGFloat
    ) -> WindowID? {
        let frames = resolveFrames(tree: tree, in: safeArea, gap: gap)
        guard let focused = tree.focusedWindowID ?? tree.allWindowIDs.first,
              let originRect = frames[focused] else {
            return nil
        }

        let originCenter = CGPoint(x: originRect.midX, y: originRect.midY)
        var bestCandidate: (windowID: WindowID, secondaryPenalty: CGFloat, primaryDistance: CGFloat, centerDistance: CGFloat)?

        let sortedFrames = frames.sorted { $0.key.rawValue < $1.key.rawValue }
        for (candidateID, candidateRect) in sortedFrames where candidateID != focused {
            let candidateCenter = CGPoint(x: candidateRect.midX, y: candidateRect.midY)
            let isInDirection: Bool
            let primaryGap: CGFloat
            let secondaryOverlap: CGFloat

            switch direction {
            case .left:
                isInDirection = candidateCenter.x < originCenter.x - 0.5
                primaryGap = candidateRect.maxX <= originRect.minX
                    ? (originRect.minX - candidateRect.maxX)
                    : (originCenter.x - candidateCenter.x)
                secondaryOverlap = intervalOverlap(originRect.minY, originRect.maxY, candidateRect.minY, candidateRect.maxY)
            case .right:
                isInDirection = candidateCenter.x > originCenter.x + 0.5
                primaryGap = candidateRect.minX >= originRect.maxX
                    ? (candidateRect.minX - originRect.maxX)
                    : (candidateCenter.x - originCenter.x)
                secondaryOverlap = intervalOverlap(originRect.minY, originRect.maxY, candidateRect.minY, candidateRect.maxY)
            case .up:
                isInDirection = candidateCenter.y < originCenter.y - 0.5
                primaryGap = candidateRect.maxY <= originRect.minY
                    ? (originRect.minY - candidateRect.maxY)
                    : (originCenter.y - candidateCenter.y)
                secondaryOverlap = intervalOverlap(originRect.minX, originRect.maxX, candidateRect.minX, candidateRect.maxX)
            case .down:
                isInDirection = candidateCenter.y > originCenter.y + 0.5
                primaryGap = candidateRect.minY >= originRect.maxY
                    ? (candidateRect.minY - originRect.maxY)
                    : (candidateCenter.y - originCenter.y)
                secondaryOverlap = intervalOverlap(originRect.minX, originRect.maxX, candidateRect.minX, candidateRect.maxX)
            }

            guard isInDirection else { continue }

            let secondaryPenalty: CGFloat = secondaryOverlap > 0
                ? 0
                : abs(direction.axis == .horizontal ? candidateCenter.y - originCenter.y : candidateCenter.x - originCenter.x) + 1000
            let dx = candidateCenter.x - originCenter.x
            let dy = candidateCenter.y - originCenter.y
            let centerDist = hypot(dx, dy)

            if let current = bestCandidate {
                let candidateScore = (secondaryPenalty, primaryGap, centerDist, candidateID.rawValue)
                let currentScore = (current.secondaryPenalty, current.primaryDistance, current.centerDistance, current.windowID.rawValue)
                if candidateScore < currentScore {
                    bestCandidate = (candidateID, secondaryPenalty, primaryGap, centerDist)
                }
            } else {
                bestCandidate = (candidateID, secondaryPenalty, primaryGap, centerDist)
            }
        }

        return bestCandidate?.windowID
    }

    private func intervalOverlap(_ aMin: CGFloat, _ aMax: CGFloat, _ bMin: CGFloat, _ bMax: CGFloat) -> CGFloat {
        max(0, min(aMax, bMax) - max(aMin, bMin))
    }
}
