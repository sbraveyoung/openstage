import CoreGraphics
import OpenStagePersistence
import Foundation
import SwiftUI
import UniformTypeIdentifiers

public enum StagesBarEdge: String, Codable, Sendable, CaseIterable, Hashable {
    case left
    case right
    case bottom
    case top

    public var isHorizontal: Bool {
        self == .bottom || self == .top
    }
}

public struct StagesBarConfiguration: Codable, Sendable, Equatable {
    public var edge: StagesBarEdge
    public var hotEdgeThickness: CGFloat
    public var autoShowDwellDuration: Duration
    public var autoHideDelay: Duration
    public var panelWidth: CGFloat
    public var panelHeightRatio: CGFloat
    public var margin: CGFloat
    public var isAutoHideEnabled: Bool

    public init(
        edge: StagesBarEdge = .left,
        hotEdgeThickness: CGFloat = 6,
        autoShowDwellDuration: Duration = .milliseconds(180),
        autoHideDelay: Duration = .milliseconds(450),
        panelWidth: CGFloat = 228,
        panelHeightRatio: CGFloat = 0.78,
        margin: CGFloat = 12,
        isAutoHideEnabled: Bool = true
    ) {
        self.edge = edge
        self.hotEdgeThickness = max(1, hotEdgeThickness)
        self.autoShowDwellDuration = autoShowDwellDuration
        self.autoHideDelay = autoHideDelay
        self.panelWidth = max(140, panelWidth)
        self.panelHeightRatio = min(max(0.25, panelHeightRatio), 0.96)
        self.margin = max(0, margin)
        self.isAutoHideEnabled = isAutoHideEnabled
    }
}

public enum StagesBarVisibilityState: Sendable, Equatable {
    case hidden
    case hoverDwelling(displayID: CGDirectDisplayID)
    case visible(displayID: CGDirectDisplayID, pinned: Bool)
    case hideScheduled(displayID: CGDirectDisplayID)

    public var isVisible: Bool {
        switch self {
        case .visible, .hideScheduled:
            return true
        case .hidden, .hoverDwelling:
            return false
        }
    }

    public var displayID: CGDirectDisplayID? {
        switch self {
        case .hidden:
            return nil
        case let .hoverDwelling(displayID),
             let .visible(displayID, _),
             let .hideScheduled(displayID):
            return displayID
        }
    }

    public var isPinned: Bool {
        if case let .visible(_, pinned) = self {
            return pinned
        }
        return false
    }
}

public protocol StagesBarThumbnailProviding: Sendable {
    func thumbnail(for windowID: WindowID, maxSize: CGSize) async -> CGImage?
}

public struct PlaceholderStagesBarThumbnailProvider: StagesBarThumbnailProviding, Sendable {
    public init() {}

    public func thumbnail(for windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        nil
    }
}

public struct StageCardWindowItem: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let title: String
    public let appName: String?
    public let bundleIdentifier: String?
    public let isFocused: Bool
    public let isMinimized: Bool
    public let isFullscreen: Bool
    public let sharedStageCount: Int

    public init(
        windowID: WindowID,
        title: String,
        appName: String?,
        bundleIdentifier: String?,
        isFocused: Bool,
        isMinimized: Bool,
        isFullscreen: Bool,
        sharedStageCount: Int = 1
    ) {
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isFocused = isFocused
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
        self.sharedStageCount = max(1, sharedStageCount)
    }

    public var chipLabel: String {
        if let appName, !appName.isEmpty {
            return appName
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(format: L10n.string("common.window_number", fallback: "Window #%u"), windowID.rawValue)
            : trimmed
    }
}

/// How StagesBar cards render their apps: a compact one-row-per-app list, a thumbnail grid, or a 2x2 collage.
public enum StagesBarPreviewStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case list
    case thumbnails
    case collage

    public static let userDefaultsKey = "com.openstage.stagesBar.previewStyle.v1"

    public static func load(from defaults: UserDefaults = .standard) -> StagesBarPreviewStyle {
        defaults.string(forKey: userDefaultsKey).flatMap(StagesBarPreviewStyle.init(rawValue:)) ?? .list
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.userDefaultsKey)
    }

    public var toggled: StagesBarPreviewStyle {
        switch self {
        case .list: return .thumbnails
        case .thumbnails: return .collage
        case .collage: return .list
        }
    }

    /// Partitions a Stage's app groups for the 2x2 collage card (#7):
    /// shows up to 4 apps directly when <= 4, or first 3 apps + remaining overflow when > 4.
    public static func collagePartition(
        groups: [StageCardAppGroup]
    ) -> (visible: [StageCardAppGroup], overflow: [StageCardAppGroup]) {
        guard groups.count > 4 else {
            return (visible: groups, overflow: [])
        }
        return (visible: Array(groups.prefix(3)), overflow: Array(groups.dropFirst(3)))
    }
}

/// One entry per application inside a Stage card (multiple windows of the same app collapse into one group).
public struct StageCardAppGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let appName: String?
    public let bundleIdentifier: String?
    public let windowIDs: [WindowID]
    public let frontmostWindowID: WindowID
    public let title: String
    public let isFocused: Bool
    public let isMinimized: Bool
    public let sharedStageCount: Int

    public var windowCount: Int { windowIDs.count }

    public var displayName: String {
        if let appName, !appName.isEmpty { return appName }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? String(format: L10n.string("common.window_number", fallback: "Window #%u"), frontmostWindowID.rawValue)
            : trimmed
    }
}

public struct StageCardViewModel: Identifiable, Sendable, Equatable {
    public let id: StageID
    public let name: String
    public let mode: DefaultWindowMode
    public let orderIndex: Int
    public let isActive: Bool
    public let isPinned: Bool
    public let windows: [StageCardWindowItem]

    public init(
        id: StageID,
        name: String,
        mode: DefaultWindowMode,
        orderIndex: Int,
        isActive: Bool,
        isPinned: Bool,
        windows: [StageCardWindowItem]
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.orderIndex = orderIndex
        self.isActive = isActive
        self.isPinned = isPinned
        self.windows = windows
    }

    /// Windows grouped per application, preserving first-appearance order. The frontmost window of a group is the
    /// focused window when present, otherwise the last (front-most) window in back-to-front order.
    public var appGroups: [StageCardAppGroup] {
        var order: [String] = []
        var buckets: [String: [StageCardWindowItem]] = [:]
        for item in windows {
            let key = item.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
                ?? item.appName.flatMap { $0.isEmpty ? nil : $0 }
                ?? "window-\(item.windowID.rawValue)"
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        return order.compactMap { key in
            guard let items = buckets[key], let last = items.last else { return nil }
            let front = items.first(where: \.isFocused) ?? last
            return StageCardAppGroup(
                id: key,
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier,
                windowIDs: items.map(\.windowID),
                frontmostWindowID: front.windowID,
                title: front.title,
                isFocused: items.contains(where: \.isFocused),
                isMinimized: items.allSatisfy(\.isMinimized),
                sharedStageCount: items.map(\.sharedStageCount).max() ?? 1
            )
        }
    }
}

public enum StagesBarDragPayloadError: Error, Sendable, Equatable {
    case invalidWireRepresentation
}

public struct StagesBarDragPayload: Codable, Sendable, Equatable, Transferable {
    public let windowID: WindowID
    public let sourceStageID: StageID?

    private static let prefix = "openstage.window:"

    public init(windowID: WindowID, sourceStageID: StageID? = nil) {
        self.windowID = windowID
        self.sourceStageID = sourceStageID
    }

    public var wireString: String {
        "\(Self.prefix)\(windowID.rawValue):\(sourceStageID?.rawValue.uuidString ?? "")"
    }

    public static func fromWireString(_ raw: String) throws -> StagesBarDragPayload {
        guard raw.hasPrefix(prefix) else {
            throw StagesBarDragPayloadError.invalidWireRepresentation
        }
        let remainder = String(raw.dropFirst(prefix.count))
        let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let rawWindowID = parts.first.flatMap({ UInt32($0) }) else {
            throw StagesBarDragPayloadError.invalidWireRepresentation
        }
        let sourceStage: StageID?
        if parts.count > 1 && !parts[1].isEmpty {
            guard let uuid = UUID(uuidString: String(parts[1])) else {
                throw StagesBarDragPayloadError.invalidWireRepresentation
            }
            sourceStage = StageID(uuid)
        } else {
            sourceStage = nil
        }
        return StagesBarDragPayload(windowID: WindowID(rawWindowID), sourceStageID: sourceStage)
    }

    public static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(
            exporting: { $0.wireString },
            importing: { try StagesBarDragPayload.fromWireString($0) }
        )
    }
}

public struct StagesBarStageReorderPayload: Codable, Sendable, Equatable, Transferable {
    public let stageID: StageID

    private static let prefix = "openstage.stage:"

    public init(stageID: StageID) {
        self.stageID = stageID
    }

    public var wireString: String {
        "\(Self.prefix)\(stageID.rawValue.uuidString)"
    }

    public static func fromWireString(_ raw: String) throws -> StagesBarStageReorderPayload {
        guard raw.hasPrefix(prefix) else {
            throw StagesBarDragPayloadError.invalidWireRepresentation
        }
        let remainder = String(raw.dropFirst(prefix.count))
        guard let uuid = UUID(uuidString: remainder) else {
            throw StagesBarDragPayloadError.invalidWireRepresentation
        }
        return StagesBarStageReorderPayload(stageID: StageID(uuid))
    }

    public static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(
            exporting: { $0.wireString },
            importing: { try StagesBarStageReorderPayload.fromWireString($0) }
        )
    }
}

/// Insertion seam side shown on a hovered neighbor card while dragging a stage before crossing its swap threshold.
public enum StagesBarInsertionEdge: String, Sendable, Equatable {
    /// Top edge in vertical StageStrip, left edge in horizontal StageStrip.
    case leading
    /// Bottom edge in vertical StageStrip, right edge in horizontal StageStrip.
    case trailing
}

/// Identifies the neighbor card and seam edge showing a pre-swap stage reorder indicator.
public struct StagesBarReorderEdgeHint: Sendable, Equatable {
    public let stageID: StageID
    public let edge: StagesBarInsertionEdge

    public init(stageID: StageID, edge: StagesBarInsertionEdge) {
        self.stageID = stageID
        self.edge = edge
    }
}

/// Pure, oscillation-free reorder geometry and preview projection for `StagesBarView` stage dragging.
public enum StagesBarStageReorderLogic: Sendable {
    public static let defaultCardSpacing: CGFloat = 10.0
    private static let minimumDeadZonePoints: CGFloat = 32.0
    private static let minimumOverlapRatio: CGFloat = 0.28

    /// Computes the axis distance into `targetExtent` required to swap a dragged card past a neighbor
    /// without ping-pong oscillation across arbitrary positive `(sourceExtent, targetExtent)` ratios.
    ///
    /// Moving `source` past `target` shifts `target` backward by `source + spacing`, so requiring
    /// `2 * d > target - (source + spacing)` guarantees a strictly positive dead zone of at least
    /// `min(source + spacing, 32pt)` for every positive card size pair.
    public static func swapThreshold(
        sourceExtent: CGFloat?,
        targetExtent: CGFloat,
        spacing: CGFloat = defaultCardSpacing
    ) -> CGFloat {
        guard targetExtent.isFinite, targetExtent > 0 else { return 0 }
        let midpoint = targetExtent * 0.50
        guard let sourceExtent, sourceExtent.isFinite, sourceExtent > 0 else {
            return midpoint
        }
        let safeSpacing = (spacing.isFinite && spacing >= 0) ? spacing : 0
        let halfMargin = minimumDeadZonePoints * 0.50
        let stabilityFloor = (targetExtent - sourceExtent - safeSpacing) * 0.50 + halfMargin
        let responsiveFloor = targetExtent * minimumOverlapRatio
        return min(midpoint, max(responsiveFloor, stabilityFloor))
    }

    /// Projects canonical `cards` into `previewOrder`, resilient to concurrent stage additions or removals.
    public static func orderedCards(
        _ cards: [StageCardViewModel],
        previewOrder: [StageID]?
    ) -> [StageCardViewModel] {
        guard let previewOrder, !previewOrder.isEmpty else { return cards }
        var byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        var projected: [StageCardViewModel] = []
        projected.reserveCapacity(cards.count)
        for id in previewOrder {
            if let card = byID.removeValue(forKey: id) {
                projected.append(card)
            }
        }
        if !byID.isEmpty {
            for card in cards where byID[card.id] != nil {
                projected.append(card)
            }
        }
        return projected
    }

    /// Evaluates dragging `draggedID` over `targetID` at local `axisPosition` (`y` vertically, `x` horizontally).
    /// Returns either a new preview order (when crossing threshold or jumping across skipped cards) or a
    /// pre-swap seam edge hint on `targetID`.
    public static func evaluateHover(
        currentOrder: [StageID],
        draggedID: StageID,
        targetID: StageID,
        axisPosition: CGFloat,
        targetExtent: CGFloat,
        sourceExtent: CGFloat? = nil,
        spacing: CGFloat = defaultCardSpacing
    ) -> (updatedOrder: [StageID]?, edgeHint: StagesBarInsertionEdge?) {
        guard draggedID != targetID,
              let sourceIndex = currentOrder.firstIndex(of: draggedID),
              let targetIndex = currentOrder.firstIndex(of: targetID) else {
            return (nil, nil)
        }
        guard targetExtent.isFinite, targetExtent > 1, axisPosition.isFinite else {
            var next = currentOrder
            let moved = next.remove(at: sourceIndex)
            next.insert(moved, at: targetIndex)
            return (next, nil)
        }

        let clampedPos = min(max(axisPosition, 0), targetExtent)
        let threshold = swapThreshold(
            sourceExtent: sourceExtent,
            targetExtent: targetExtent,
            spacing: spacing
        )

        if sourceIndex < targetIndex {
            if clampedPos >= threshold {
                var next = currentOrder
                let moved = next.remove(at: sourceIndex)
                next.insert(moved, at: targetIndex)
                return (next, nil)
            }
            if targetIndex - sourceIndex > 1 {
                var next = currentOrder
                let moved = next.remove(at: sourceIndex)
                next.insert(moved, at: targetIndex - 1)
                return (next, nil)
            }
            return (nil, .leading)
        } else {
            if clampedPos <= targetExtent - threshold {
                var next = currentOrder
                let moved = next.remove(at: sourceIndex)
                next.insert(moved, at: targetIndex)
                return (next, nil)
            }
            if sourceIndex - targetIndex > 1 {
                var next = currentOrder
                let moved = next.remove(at: sourceIndex)
                next.insert(moved, at: targetIndex + 1)
                return (next, nil)
            }
            return (nil, .trailing)
        }
    }

    /// Moves `draggedID` to the trailing slot of `currentOrder` (e.g. when hovering over `+ New Stage`).
    public static func moveToEnd(
        currentOrder: [StageID],
        draggedID: StageID
    ) -> [StageID]? {
        guard let sourceIndex = currentOrder.firstIndex(of: draggedID),
              sourceIndex < currentOrder.count - 1 else {
            return nil
        }
        var next = currentOrder
        let moved = next.remove(at: sourceIndex)
        next.append(moved)
        return next
    }

    /// Resolves the final stage order to persist on drop. Prefers a mutated `previewOrder` (including drops
    /// onto the dragged card's own placeholder slot or between-card gaps). When `allowFallback` is `false`
    /// (live hover already kept the order unchanged), avoids a surprise post-release swap.
    public static func resolvedCommitOrder(
        canonicalOrder: [StageID],
        previewOrder: [StageID]?,
        draggedID: StageID,
        fallbackTargetID: StageID?,
        allowFallback: Bool
    ) -> [StageID]? {
        guard canonicalOrder.contains(draggedID) else { return nil }
        if let previewOrder {
            let canonicalSet = Set(canonicalOrder)
            var normalized = previewOrder.filter { canonicalSet.contains($0) }
            let seen = Set(normalized)
            for id in canonicalOrder where !seen.contains(id) {
                normalized.append(id)
            }
            if normalized.count == canonicalOrder.count, normalized != canonicalOrder {
                return normalized
            }
        }
        guard allowFallback,
              let fallbackTargetID,
              fallbackTargetID != draggedID,
              let sourceIndex = canonicalOrder.firstIndex(of: draggedID),
              let targetIndex = canonicalOrder.firstIndex(of: fallbackTargetID) else {
            return nil
        }
        var next = canonicalOrder
        let moved = next.remove(at: sourceIndex)
        next.insert(moved, at: targetIndex)
        return next == canonicalOrder ? nil : next
    }
}
