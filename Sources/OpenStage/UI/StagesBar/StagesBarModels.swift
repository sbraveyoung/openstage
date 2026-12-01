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
