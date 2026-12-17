import OpenStagePersistence
import CoreGraphics
import Foundation

/// Split orientation of a BSP `SplitNode`.
/// `.horizontal` places `first` on the left and `second` on the right (vertical divider).
/// `.vertical` places `first` on top and `second` on the bottom (horizontal divider).
public enum TileSplitAxis: String, Codable, Sendable, Equatable, Hashable {
    case horizontal
    case vertical

    public var layoutAxis: LayoutSplitAxis {
        switch self {
        case .horizontal: return .horizontal
        case .vertical: return .vertical
        }
    }
}

/// Child position inside a BSP `SplitNode`.
public enum TileChildSlot: String, Codable, Sendable, Equatable, Hashable {
    case first
    case second
}

/// Cardinal navigation / insertion direction in 2D BSP tile space.
public enum TileNavigationDirection: String, Codable, Sendable, Equatable, Hashable {
    case left
    case right
    case up
    case down

    public var axis: TileSplitAxis {
        switch self {
        case .left, .right: return .horizontal
        case .up, .down: return .vertical
        }
    }

    public var insertionSlot: TileChildSlot {
        switch self {
        case .left, .up: return .first
        case .right, .down: return .second
        }
    }
}

/// Placement specification when inserting a window into a BSP tree.
public enum TileInsertionPlacement: Sendable, Equatable {
    case split(axis: TileSplitAxis, slot: TileChildSlot)
    case direction(TileNavigationDirection)

    public var axisAndSlot: (axis: TileSplitAxis, slot: TileChildSlot) {
        switch self {
        case let .split(axis, slot):
            return (axis, slot)
        case let .direction(direction):
            return (direction.axis, direction.insertionSlot)
        }
    }
}

/// Leaf node holding a single managed `WindowID`.
public struct WindowLeaf: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var windowID: WindowID

    public init(id: UUID = UUID(), windowID: WindowID) {
        self.id = id
        self.windowID = windowID
    }
}

/// Internal BSP binary split node with clamped ratio in `[0.15, 0.85]`.
public struct SplitNode: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var axis: TileSplitAxis
    public var ratio: CGFloat
    public var first: TileNode
    public var second: TileNode

    public init(
        id: UUID = UUID(),
        axis: TileSplitAxis,
        ratio: CGFloat = 0.5,
        first: TileNode,
        second: TileNode
    ) {
        self.id = id
        self.axis = axis
        self.ratio = TileTreeRoot.clampRatio(ratio)
        self.first = first
        self.second = second
    }
}

/// Recursive BSP tree node.
public indirect enum TileNode: Codable, Sendable, Equatable, Hashable {
    case split(SplitNode)
    case leaf(WindowLeaf)

    public var allWindowIDs: [WindowID] {
        switch self {
        case let .leaf(leaf):
            return [leaf.windowID]
        case let .split(split):
            return split.first.allWindowIDs + split.second.allWindowIDs
        }
    }

    public var leafCount: Int {
        switch self {
        case .leaf:
            return 1
        case let .split(split):
            return split.first.leafCount + split.second.leafCount
        }
    }

    public func containsWindow(_ windowID: WindowID) -> Bool {
        switch self {
        case let .leaf(leaf):
            return leaf.windowID == windowID
        case let .split(split):
            return split.first.containsWindow(windowID) || split.second.containsWindow(windowID)
        }
    }

    public func findSplit(id: UUID) -> SplitNode? {
        switch self {
        case .leaf:
            return nil
        case let .split(split):
            if split.id == id {
                return split
            }
            return split.first.findSplit(id: id) ?? split.second.findSplit(id: id)
        }
    }

    /// Computes the true minimum pixel span required by this subtree along `axis`,
    /// summing coaxial child spans plus inter-tile gaps and taking the max across orthogonal splits.
    public func requiredMinSpan(
        along axis: TileSplitAxis,
        minLeafSize: CGFloat,
        gap: CGFloat
    ) -> CGFloat {
        let safeLeaf = max(0, minLeafSize)
        let safeGap = max(0, gap)
        switch self {
        case .leaf:
            return safeLeaf
        case let .split(split):
            let firstMin = split.first.requiredMinSpan(along: axis, minLeafSize: safeLeaf, gap: safeGap)
            let secondMin = split.second.requiredMinSpan(along: axis, minLeafSize: safeLeaf, gap: safeGap)
            if split.axis == axis {
                let clampedRatio = TileTreeRoot.clampRatio(split.ratio)
                let requiredByFirst = firstMin / clampedRatio
                let requiredBySecond = secondMin / (1.0 - clampedRatio)
                return max(firstMin + secondMin, max(requiredByFirst, requiredBySecond)) + safeGap
            }
            return max(firstMin, secondMin)
        }
    }
}

/// Root BSP container scoped to a `(stageID, displayStableKey)` pair.
public struct TileTreeRoot: Codable, Sendable, Equatable, Hashable {
    public static let minRatio: CGFloat = 0.15
    public static let maxRatio: CGFloat = 0.85
    public static let defaultMinLeafSize: CGFloat = 120.0

    public var stageID: StageID
    public var displayStableKey: String
    public var root: TileNode?
    public var focusedWindowID: WindowID?

    public init(
        stageID: StageID = StageID(),
        displayStableKey: String = "primary",
        root: TileNode? = nil,
        focusedWindowID: WindowID? = nil
    ) {
        self.stageID = stageID
        self.displayStableKey = displayStableKey
        self.root = root
        if let focusedWindowID, root?.containsWindow(focusedWindowID) == true {
            self.focusedWindowID = focusedWindowID
        } else {
            self.focusedWindowID = root?.allWindowIDs.first
        }
    }

    public var allWindowIDs: [WindowID] {
        root?.allWindowIDs ?? []
    }

    public var isEmpty: Bool {
        root == nil
    }

    public static func clampRatio(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, minRatio), maxRatio)
    }
}

/// Solved interactive split divider handle in CG/AX coordinates (consumed by `BSPResizeOverlay`).
public struct TileSplitHandle: Identifiable, Sendable, Equatable {
    public var id: UUID { splitID }
    public let splitID: UUID
    public let axis: TileSplitAxis
    public let ratio: CGFloat
    public let containerFrame: CGRect
    public let dividerFrame: CGRect
    public let firstFrame: CGRect
    public let secondFrame: CGRect

    public init(
        splitID: UUID,
        axis: TileSplitAxis,
        ratio: CGFloat,
        containerFrame: CGRect,
        dividerFrame: CGRect,
        firstFrame: CGRect,
        secondFrame: CGRect
    ) {
        self.splitID = splitID
        self.axis = axis
        self.ratio = ratio
        self.containerFrame = containerFrame
        self.dividerFrame = dividerFrame
        self.firstFrame = firstFrame
        self.secondFrame = secondFrame
    }
}
