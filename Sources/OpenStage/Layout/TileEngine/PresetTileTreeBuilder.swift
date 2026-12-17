import OpenStagePersistence
import CoreGraphics
import Foundation

/// Output from converting a `BentoPreset` into a tab-less TileGrid `TileTreeRoot`.
public struct PresetTileTreeResult: Sendable, Equatable {
    public let tree: TileTreeRoot
    public let assignedWindowIDs: [WindowID]
    public let overflowWindowIDs: [WindowID]
    public let canvasRect: CGRect

    public init(
        tree: TileTreeRoot,
        assignedWindowIDs: [WindowID],
        overflowWindowIDs: [WindowID],
        canvasRect: CGRect
    ) {
        self.tree = tree
        self.assignedWindowIDs = assignedWindowIDs
        self.overflowWindowIDs = overflowWindowIDs
        self.canvasRect = canvasRect
    }
}

/// Output from solving one-shot macOS Native placement frames against a `BentoPreset`.
public struct PresetNativePlacementPlan: Sendable, Equatable {
    public let framesByWindowID: [WindowID: CGRect]
    public let canvasRect: CGRect

    public init(framesByWindowID: [WindowID: CGRect], canvasRect: CGRect) {
        self.framesByWindowID = framesByWindowID
        self.canvasRect = canvasRect
    }
}

/// Pure layout planner that projects `BentoPreset` topologies into tab-less TileGrid trees or one-shot Native frames.
public enum PresetTileTreeBuilder {

    /// Builds a tab-less `TileTreeRoot` preserving the preset's split axes and clamped `[0.15, 0.85]` ratios.
    public static func buildTileTree(
        preset: BentoPreset,
        candidates: [(windowID: WindowID, bundleID: String?)],
        stageID: StageID,
        displayStableKey: String,
        safeArea: CGRect,
        gap: CGFloat = 0,
        keepExtraWindowsFloating: Bool = false,
        focusedWindowID: WindowID? = nil,
        autoBSPPlanner: AutoBSPPlanner = AutoBSPPlanner()
    ) -> PresetTileTreeResult {
        let canvasRect = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)
        let assignment = assignCandidatesToPanes(preset: preset, candidates: candidates)

        guard let rootNode = buildCollapsedTileNode(
            from: preset.rootNode,
            assignedWindowByPaneID: assignment.windowByPaneID
        ) else {
            return PresetTileTreeResult(
                tree: TileTreeRoot(stageID: stageID, displayStableKey: displayStableKey),
                assignedWindowIDs: [],
                overflowWindowIDs: [],
                canvasRect: canvasRect
            )
        }

        var tree = TileTreeRoot(
            stageID: stageID,
            displayStableKey: displayStableKey,
            root: rootNode,
            focusedWindowID: resolveFocus(
                requestedFocus: focusedWindowID,
                availableWindows: assignment.assignedWindowIDs
            )
        )

        let finalAssigned: [WindowID]
        let finalOverflow: [WindowID]
        if !keepExtraWindowsFloating, !assignment.overflowWindowIDs.isEmpty {
            let allCandidates = assignment.assignedWindowIDs + assignment.overflowWindowIDs
            tree = autoBSPPlanner.reconcile(
                existing: tree,
                eligibleWindows: allCandidates,
                safeArea: canvasRect,
                gap: gap
            )
            tree.focusedWindowID = resolveFocus(
                requestedFocus: focusedWindowID,
                availableWindows: tree.allWindowIDs
            )
            finalAssigned = allCandidates
            finalOverflow = []
        } else {
            finalAssigned = assignment.assignedWindowIDs
            finalOverflow = assignment.overflowWindowIDs
        }

        return PresetTileTreeResult(
            tree: tree,
            assignedWindowIDs: finalAssigned,
            overflowWindowIDs: finalOverflow,
            canvasRect: canvasRect
        )
    }

    /// Computes one-shot window target frames against the preset's pane geometry without creating a continuous tile tree.
    public static func solveNativePlacementFrames(
        preset: BentoPreset,
        candidates: [(windowID: WindowID, bundleID: String?)],
        in safeArea: CGRect,
        gap: CGFloat = 0
    ) -> PresetNativePlacementPlan {
        guard safeArea.size.width > 0 && safeArea.size.height > 0 else {
            return PresetNativePlacementPlan(framesByWindowID: [:], canvasRect: .zero)
        }
        let canvasRect = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)
        guard canvasRect.size.width > 0 && canvasRect.size.height > 0 else {
            return PresetNativePlacementPlan(framesByWindowID: [:], canvasRect: canvasRect)
        }
        let assignment = assignCandidatesToPanes(preset: preset, candidates: candidates)
        guard !assignment.windowByPaneID.isEmpty else {
            return PresetNativePlacementPlan(framesByWindowID: [:], canvasRect: canvasRect)
        }

        var paneFrames: [UUID: CGRect] = [:]
        collectPaneRects(
            node: preset.rootNode,
            in: canvasRect,
            gap: max(0, gap),
            output: &paneFrames
        )

        var framesByWindowID: [WindowID: CGRect] = [:]
        for (paneID, windowID) in assignment.windowByPaneID {
            if let rect = paneFrames[paneID] {
                framesByWindowID[windowID] = rect
            }
        }
        return PresetNativePlacementPlan(framesByWindowID: framesByWindowID, canvasRect: canvasRect)
    }

    // MARK: - Helpers

    private struct PaneAssignment {
        let windowByPaneID: [UUID: WindowID]
        let assignedWindowIDs: [WindowID]
        let overflowWindowIDs: [WindowID]
    }

    private static func assignCandidatesToPanes(
        preset: BentoPreset,
        candidates: [(windowID: WindowID, bundleID: String?)]
    ) -> PaneAssignment {
        var deduped: [(windowID: WindowID, bundleID: String?)] = []
        var seenWindowIDs = Set<WindowID>()
        for candidate in candidates where seenWindowIDs.insert(candidate.windowID).inserted {
            deduped.append(candidate)
        }

        let panes = preset.rootNode.allPaneDescriptors()
        var windowByPaneID: [UUID: WindowID] = [:]
        var usedWindowIDs = Set<WindowID>()

        // Pass 1: route pinned bundle IDs (case-insensitive) to their matching panes first.
        for pane in panes {
            let normalizedPinned = pane.pinnedBundleIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !normalizedPinned.isEmpty else { continue }

            var matchedWindowID: WindowID?
            for targetBundle in normalizedPinned {
                if let candidate = deduped.first(where: {
                    !usedWindowIDs.contains($0.windowID) &&
                    $0.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetBundle
                }) {
                    matchedWindowID = candidate.windowID
                    break
                }
            }
            if let matchedWindowID {
                windowByPaneID[pane.id] = matchedWindowID
                usedWindowIDs.insert(matchedWindowID)
            }
        }

        // Pass 2: assign remaining candidates in front-to-back order into unoccupied panes.
        let remainingCandidates = deduped.filter { !usedWindowIDs.contains($0.windowID) }
        var remainingCursor = 0
        for pane in panes where windowByPaneID[pane.id] == nil {
            guard remainingCursor < remainingCandidates.count else { break }
            let winID = remainingCandidates[remainingCursor].windowID
            remainingCursor += 1
            windowByPaneID[pane.id] = winID
            usedWindowIDs.insert(winID)
        }

        let assignedWindowIDs = panes.compactMap { windowByPaneID[$0.id] }
        let overflowWindowIDs = remainingCandidates[remainingCursor...].map(\.windowID)
        return PaneAssignment(
            windowByPaneID: windowByPaneID,
            assignedWindowIDs: assignedWindowIDs,
            overflowWindowIDs: overflowWindowIDs
        )
    }

    private static func buildCollapsedTileNode(
        from node: BentoPresetNode,
        assignedWindowByPaneID: [UUID: WindowID]
    ) -> TileNode? {
        switch node {
        case let .pane(id, _, _, _):
            guard let windowID = assignedWindowByPaneID[id] else {
                return nil
            }
            return .leaf(WindowLeaf(windowID: windowID))

        case let .split(id, axis, ratio, first, second):
            let firstTile = buildCollapsedTileNode(from: first, assignedWindowByPaneID: assignedWindowByPaneID)
            let secondTile = buildCollapsedTileNode(from: second, assignedWindowByPaneID: assignedWindowByPaneID)
            switch (firstTile, secondTile) {
            case let (.some(lhs), .some(rhs)):
                return .split(
                    SplitNode(
                        id: id,
                        axis: tileSplitAxis(for: axis),
                        ratio: TileTreeRoot.clampRatio(CGFloat(ratio)),
                        first: lhs,
                        second: rhs
                    )
                )
            case let (.some(lhs), .none):
                return lhs
            case let (.none, .some(rhs)):
                return rhs
            case (.none, .none):
                return nil
            }
        }
    }

    private static func collectPaneRects(
        node: BentoPresetNode,
        in rect: CGRect,
        gap: CGFloat,
        output: inout [UUID: CGRect]
    ) {
        switch node {
        case let .pane(id, _, _, _):
            output[id] = rect.integral

        case let .split(_, axis, ratio, first, second):
            let clamped = CGFloat(BentoPresetNode.clampRatio(ratio))
            let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
                rect,
                axis: LayoutSplitAxis(record: axis),
                ratio: clamped,
                gap: gap
            )
            collectPaneRects(node: first, in: firstRect, gap: gap, output: &output)
            collectPaneRects(node: second, in: secondRect, gap: gap, output: &output)
        }
    }

    private static func tileSplitAxis(for axis: BentoSplitAxisRecord) -> TileSplitAxis {
        switch axis {
        case .horizontal:
            return .horizontal
        case .vertical:
            return .vertical
        }
    }

    private static func resolveFocus(requestedFocus: WindowID?, availableWindows: [WindowID]) -> WindowID? {
        if let requestedFocus, availableWindows.contains(requestedFocus) {
            return requestedFocus
        }
        return availableWindows.first
    }
}
