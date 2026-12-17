import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Recursive domain node describing a Bento / Tabbed layout preset tree.
public indirect enum BentoPresetNode: Codable, Sendable, Equatable, Hashable {
    case split(
        id: UUID = UUID(),
        axis: BentoSplitAxisRecord,
        ratio: Double,
        first: BentoPresetNode,
        second: BentoPresetNode
    )
    case pane(
        id: UUID,
        title: String?,
        pinnedBundleIDs: [String],
        activeTabIndex: Int
    )

    public static let minRatio: Double = 0.15
    public static let maxRatio: Double = 0.85

    public static func clampRatio(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, minRatio), maxRatio)
    }

    public init(record: BentoPresetNodeRecord) {
        self.init(record: record, path: "root")
    }

    private init(record: BentoPresetNodeRecord, path: String) {
        switch record {
        case let .split(axis, ratio, first, second):
            self = .split(
                id: Self.deterministicSplitUUID(path: path),
                axis: axis,
                ratio: Self.clampRatio(ratio),
                first: BentoPresetNode(record: first, path: "\(path).0"),
                second: BentoPresetNode(record: second, path: "\(path).1")
            )
        case let .pane(id, title, pinnedBundleIDs, activeTabIndex):
            self = .pane(
                id: id,
                title: title,
                pinnedBundleIDs: pinnedBundleIDs,
                activeTabIndex: max(0, activeTabIndex)
            )
        }
    }

    public var record: BentoPresetNodeRecord {
        switch self {
        case let .split(_, axis, ratio, first, second):
            return .split(
                axis: axis,
                ratio: Self.clampRatio(ratio),
                first: first.record,
                second: second.record
            )
        case let .pane(id, title, pinnedBundleIDs, activeTabIndex):
            return .pane(
                id: id,
                title: title,
                pinnedBundleIDs: pinnedBundleIDs,
                activeTabIndex: max(0, activeTabIndex)
            )
        }
    }

    public var paneCount: Int {
        switch self {
        case .pane:
            return 1
        case let .split(_, _, _, first, second):
            return first.paneCount + second.paneCount
        }
    }

    public var allPaneIDs: [UUID] {
        switch self {
        case let .pane(id, _, _, _):
            return [id]
        case let .split(_, _, _, first, second):
            return first.allPaneIDs + second.allPaneIDs
        }
    }

    public func allPaneDescriptors() -> [(id: UUID, title: String?, pinnedBundleIDs: [String], activeTabIndex: Int)] {
        switch self {
        case let .pane(id, title, pinnedBundleIDs, activeTabIndex):
            return [(id, title, pinnedBundleIDs, activeTabIndex)]
        case let .split(_, _, _, first, second):
            return first.allPaneDescriptors() + second.allPaneDescriptors()
        }
    }

    public func containsPane(id targetID: UUID) -> Bool {
        switch self {
        case let .pane(id, _, _, _):
            return id == targetID
        case let .split(_, _, _, first, second):
            return first.containsPane(id: targetID) || second.containsPane(id: targetID)
        }
    }

    private static func deterministicSplitUUID(path: String) -> UUID {
        // FNV-1a 128-bit split across two 64-bit hashes for stable split IDs across record roundtrips.
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for byte in path.utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 0x100000001b3
            h2 &*= 0x100000001b3
            h2 ^= UInt64(byte) &+ 0x9e3779b97f4a7c15
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: h1.bigEndian) { src in
            for i in 0..<8 { bytes[i] = src[i] }
        }
        withUnsafeBytes(of: h2.bigEndian) { src in
            for i in 0..<8 { bytes[8 + i] = src[i] }
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Complete Bento / Tabbed preset definition bridging 1:1 to `BentoPresetRecord`.
public struct BentoPreset: Identifiable, Codable, Sendable, Equatable, Hashable {
    public static let fullScreenCanvasBounds = PersistedRect(x: 0, y: 0, width: 1, height: 1)
    public static let centeredFocusCanvasBounds = PersistedRect(x: 0.12, y: 0.07, width: 0.76, height: 0.86)
    public static let centeredWideCanvasBounds = PersistedRect(x: 0.08, y: 0.06, width: 0.84, height: 0.88)
    public static let leftTwoThirdsCanvasBounds = PersistedRect(x: 0.0, y: 0.0, width: 0.66, height: 1.0)
    public static let rightTwoThirdsCanvasBounds = PersistedRect(x: 0.34, y: 0.0, width: 0.66, height: 1.0)

    public static func clampCanvasBounds(_ rect: PersistedRect) -> PersistedRect {
        let w = rect.width.isFinite ? min(max(rect.width, 0.25), 1.0) : 1.0
        let h = rect.height.isFinite ? min(max(rect.height, 0.25), 1.0) : 1.0
        let x = rect.x.isFinite ? min(max(rect.x, 0.0), max(0.0, 1.0 - w)) : 0.0
        let y = rect.y.isFinite ? min(max(rect.y, 0.0), max(0.0, 1.0 - h)) : 0.0
        return PersistedRect(x: x, y: y, width: w, height: h)
    }

    public var id: UUID
    public var name: String
    public var isBuiltIn: Bool
    public var isLockedStructure: Bool
    public var rootNode: BentoPresetNode
    public var canvasBounds: PersistedRect
    public var hotkey: ShortcutKeyCombo?
    public var preferredMode: DefaultWindowMode?

    public init(
        id: UUID = UUID(),
        name: String,
        isBuiltIn: Bool = false,
        isLockedStructure: Bool = false,
        rootNode: BentoPresetNode,
        canvasBounds: PersistedRect = BentoPreset.fullScreenCanvasBounds,
        hotkey: ShortcutKeyCombo? = nil,
        preferredMode: DefaultWindowMode? = nil
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isLockedStructure = isLockedStructure
        self.rootNode = rootNode
        self.canvasBounds = Self.clampCanvasBounds(canvasBounds)
        self.hotkey = hotkey
        self.preferredMode = preferredMode
    }

    public init(record: BentoPresetRecord) {
        let decodedHotkey = record.hotkey.map {
            ShortcutKeyCombo(keyCode: $0.keyCode, modifiers: ShortcutModifiers(rawValue: $0.modifiersRawValue))
        }
        self.init(
            id: record.id,
            name: record.name,
            isBuiltIn: record.isBuiltIn,
            isLockedStructure: record.isLockedStructure,
            rootNode: BentoPresetNode(record: record.rootNode),
            canvasBounds: Self.clampCanvasBounds(record.canvasBounds ?? Self.fullScreenCanvasBounds),
            hotkey: decodedHotkey,
            preferredMode: record.preferredMode
        )
    }

    public var record: BentoPresetRecord {
        let clamped = Self.clampCanvasBounds(canvasBounds)
        let hotkeyRecord = hotkey.map {
            PersistedKeyComboRecord(keyCode: $0.keyCode, modifiersRawValue: $0.modifiers.rawValue)
        }
        return BentoPresetRecord(
            id: id,
            name: name,
            isBuiltIn: isBuiltIn,
            isLockedStructure: isLockedStructure,
            rootNode: rootNode.record,
            canvasBounds: clamped == Self.fullScreenCanvasBounds ? nil : clamped,
            hotkey: hotkeyRecord,
            preferredMode: preferredMode
        )
    }
}

/// Single source of truth for Bento / TabStack wireframe geometry in CG top-left coordinates,
/// matching `BentoLayoutSolver.solve(..., gap: 0)` 1:1 across thumbnails, BSP editors, and live windows.
public enum BentoLayoutWireframeGeometry: Sendable {
    public static func canvasRect(
        for canvasBounds: PersistedRect,
        in size: CGSize
    ) -> CGRect {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return .zero
        }
        let norm = BentoPreset.clampCanvasBounds(canvasBounds)
        return CGRect(
            x: size.width * CGFloat(norm.x),
            y: size.height * CGFloat(norm.y),
            width: size.width * CGFloat(norm.width),
            height: size.height * CGFloat(norm.height)
        ).integral
    }

    public static func paneRects(
        rootNode: BentoPresetNode,
        canvasBounds: PersistedRect = BentoPreset.fullScreenCanvasBounds,
        in size: CGSize
    ) -> [(id: UUID, rect: CGRect)] {
        let rootRect = canvasRect(for: canvasBounds, in: size)
        guard rootRect.width > 0, rootRect.height > 0 else {
            return []
        }
        var results: [(id: UUID, rect: CGRect)] = []
        collectPaneRects(rootNode, in: rootRect, into: &results)
        return results
    }

    private static func collectPaneRects(
        _ node: BentoPresetNode,
        in rect: CGRect,
        into results: inout [(id: UUID, rect: CGRect)]
    ) {
        switch node {
        case let .pane(id, _, _, _):
            results.append((id: id, rect: rect))
        case let .split(_, axis, ratio, first, second):
            let clamped = CGFloat(BentoPresetNode.clampRatio(ratio))
            let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
                rect,
                axis: LayoutSplitAxis(record: axis),
                ratio: clamped,
                gap: 0,
                dividerThickness: 0
            )
            collectPaneRects(first, in: firstRect, into: &results)
            collectPaneRects(second, in: secondRect, into: &results)
        }
    }
}
