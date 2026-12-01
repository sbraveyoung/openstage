import CoreGraphics
import Foundation
import OpenStagePersistence

/// Target window metadata surfaced in the SnapDeck header so users always see
/// which window and Stage an action will affect.
public struct SnapDeckTargetWindowInfo: Sendable, Equatable {
    public let windowID: WindowID?
    public let appName: String
    public let windowTitle: String
    public let bundleIdentifier: String?
    public let stageName: String?

    public init(
        windowID: WindowID?,
        appName: String,
        windowTitle: String,
        bundleIdentifier: String?,
        stageName: String?
    ) {
        self.windowID = windowID
        self.appName = appName
        self.windowTitle = windowTitle
        self.bundleIdentifier = bundleIdentifier
        self.stageName = stageName
    }
}

/// Identifies which parent tile/card owns the currently expanded inline SnapDeck submenu drawer.
public enum SnapDeckSubmenuParent: Sendable, Equatable, Hashable {
    case inner(Int)
    case outer(Int)

    public func subItems(in configuration: SnapWheelConfiguration) -> [SnapWheelSector] {
        switch self {
        case let .inner(index):
            guard configuration.sectors.indices.contains(index) else { return [] }
            return configuration.sectors[index].subItems
        case let .outer(index):
            guard configuration.outerSectors.indices.contains(index) else { return [] }
            return configuration.outerSectors[index].subItems
        }
    }

    public func parentSector(in configuration: SnapWheelConfiguration) -> SnapWheelSector? {
        switch self {
        case let .inner(index):
            return configuration.sectors.indices.contains(index) ? configuration.sectors[index] : nil
        case let .outer(index):
            return configuration.outerSectors.indices.contains(index) ? configuration.outerSectors[index] : nil
        }
    }
}

/// Hit-test outcome in top-left SwiftUI local coordinates inside a rectangular SnapDeck.
public enum SnapDeckHitResult: Sendable, Equatable {
    case closeButton
    case cancelCenter
    case innerTile(Int)
    case outerTile(Int)
    case submenuItem(parent: SnapDeckSubmenuParent, subIndex: Int)
    case drawerBridge
    case background
}

/// Precomputed deterministic `CGRect` frames (top-left local coordinates) shared by both
/// SwiftUI layout rendering and pointer hit-testing inside SnapDeck.
public struct SnapDeckComputedLayout: Sendable, Equatable {
    public let deckSize: CGSize
    public let headerRect: CGRect
    public let closeButtonRect: CGRect
    public let screenGridRect: CGRect
    public let innerTileRects: [Int: CGRect]
    public let centerCancelRect: CGRect
    public let actionDockRect: CGRect?
    public let outerTileRects: [Int: CGRect]
    public let submenuDrawerRect: CGRect
    public let submenuHeaderRect: CGRect
    public let submenuItemRects: [Int: CGRect]
}

/// Pure geometric layout & hit-test calculator for rectangular screen-matrix `SnapDeck`.
public enum SnapDeckLayoutGeometry: Sendable {
    public static let cornerRadius: CGFloat = 20.0
    public static let outerPadding: CGFloat = 14.0
    public static let headerHeight: CGFloat = 36.0
    public static let screenGridHeight: CGFloat = 176.0
    public static let actionDockHeight: CGFloat = 98.0
    public static let sectionSpacing: CGFloat = 8.0

    /// Spatial 3×3 slot mapping `(column, row)` for standard 8-direction layouts (`0 = Top` clockwise).
    private static let spatialSlots8: [(col: Int, row: Int)] = [
        (1, 0), // 0: Top
        (2, 0), // 1: Top-Right
        (2, 1), // 2: Right
        (2, 2), // 3: Bottom-Right
        (1, 2), // 4: Bottom
        (0, 2), // 5: Bottom-Left
        (0, 1), // 6: Left
        (0, 0)  // 7: Top-Left
    ]

    public static func deckSize(for configuration: SnapWheelConfiguration) -> CGSize {
        configuration.outerSectors.isEmpty
            ? CGSize(width: 488, height: 376)
            : CGSize(width: 560, height: 488)
    }

    /// Maps an 8-sector spatial grid slot `(col, row)` in `0..<3` to either sector index or center cancel (`nil`).
    public static func spatialSectorIndex(col: Int, row: Int) -> Int? {
        spatialSlots8.firstIndex { $0.col == col && $0.row == row }
    }

    public static func layout(
        for configuration: SnapWheelConfiguration,
        activeSubmenuParent: SnapDeckSubmenuParent?
    ) -> SnapDeckComputedLayout {
        let size = deckSize(for: configuration)
        let contentWidth = size.width - outerPadding * 2.0

        let headerRect = CGRect(x: outerPadding, y: 12.0, width: contentWidth, height: headerHeight)
        let closeButtonRect = CGRect(
            x: headerRect.maxX - 36.0,
            y: headerRect.minY + 4.0,
            width: 28.0,
            height: 28.0
        )

        let screenGridRect = CGRect(
            x: outerPadding,
            y: headerRect.maxY + sectionSpacing,
            width: contentWidth,
            height: screenGridHeight
        )

        let gridInner = screenGridRect.insetBy(dx: 8.0, dy: 8.0)
        var innerTileRects: [Int: CGRect] = [:]
        let centerCancelRect: CGRect
        let innerGap: CGFloat = 6.0

        if configuration.sectors.count == 8 {
            let cellWidth = (gridInner.width - innerGap * 2.0) / 3.0
            let cellHeight = (gridInner.height - innerGap * 2.0) / 3.0
            for (idx, slot) in spatialSlots8.enumerated() {
                innerTileRects[idx] = CGRect(
                    x: gridInner.minX + CGFloat(slot.col) * (cellWidth + innerGap),
                    y: gridInner.minY + CGFloat(slot.row) * (cellHeight + innerGap),
                    width: cellWidth,
                    height: cellHeight
                )
            }
            centerCancelRect = CGRect(
                x: gridInner.minX + cellWidth + innerGap,
                y: gridInner.minY + cellHeight + innerGap,
                width: cellWidth,
                height: cellHeight
            )
        } else {
            let cancelStripHeight: CGFloat = 26.0
            let tileAreaHeight = max(40.0, gridInner.height - cancelStripHeight - 6.0)
            let count = max(1, configuration.sectors.count)
            let cols = count <= 6 ? 3 : 4
            let rows = max(1, Int(ceil(Double(count) / Double(cols))))
            let cellWidth = (gridInner.width - innerGap * CGFloat(max(0, cols - 1))) / CGFloat(cols)
            let cellHeight = (tileAreaHeight - innerGap * CGFloat(max(0, rows - 1))) / CGFloat(rows)
            for idx in 0..<configuration.sectors.count {
                let col = idx % cols
                let row = idx / cols
                innerTileRects[idx] = CGRect(
                    x: gridInner.minX + CGFloat(col) * (cellWidth + innerGap),
                    y: gridInner.minY + CGFloat(row) * (cellHeight + innerGap),
                    width: cellWidth,
                    height: cellHeight
                )
            }
            let cancelWidth: CGFloat = min(176.0, gridInner.width * 0.5)
            centerCancelRect = CGRect(
                x: gridInner.midX - cancelWidth * 0.5,
                y: gridInner.maxY - cancelStripHeight,
                width: cancelWidth,
                height: cancelStripHeight
            )
        }

        let actionDockRect: CGRect?
        var outerTileRects: [Int: CGRect] = [:]
        if !configuration.outerSectors.isEmpty {
            let dockRect = CGRect(
                x: outerPadding,
                y: screenGridRect.maxY + sectionSpacing,
                width: contentWidth,
                height: actionDockHeight
            )
            actionDockRect = dockRect
            let outerCount = configuration.outerSectors.count
            let cols = outerCount <= 4 ? max(1, outerCount) : (outerCount <= 8 ? 4 : min(6, Int(ceil(Double(outerCount) / 2.0))))
            let rows = max(1, Int(ceil(Double(outerCount) / Double(cols))))
            let dockGap: CGFloat = 6.0
            let cardWidth = (dockRect.width - dockGap * CGFloat(max(0, cols - 1))) / CGFloat(cols)
            let cardHeight = (dockRect.height - dockGap * CGFloat(max(0, rows - 1))) / CGFloat(rows)
            for idx in 0..<outerCount {
                let col = idx % cols
                let row = idx / cols
                outerTileRects[idx] = CGRect(
                    x: dockRect.minX + CGFloat(col) * (cardWidth + dockGap),
                    y: dockRect.minY + CGFloat(row) * (cardHeight + dockGap),
                    width: cardWidth,
                    height: cardHeight
                )
            }
        } else {
            actionDockRect = nil
        }

        let drawerMinY = (actionDockRect?.maxY ?? screenGridRect.maxY) + sectionSpacing
        let drawerRect = CGRect(
            x: outerPadding,
            y: drawerMinY,
            width: contentWidth,
            height: max(88.0, size.height - drawerMinY - 12.0)
        )
        let drawerInner = drawerRect.insetBy(dx: 10.0, dy: 8.0)
        let submenuHeaderRect = CGRect(
            x: drawerInner.minX,
            y: drawerInner.minY,
            width: drawerInner.width,
            height: 22.0
        )

        var submenuItemRects: [Int: CGRect] = [:]
        if let parent = activeSubmenuParent {
            let subItems = parent.subItems(in: configuration)
            if !subItems.isEmpty {
                let subArea = CGRect(
                    x: drawerInner.minX,
                    y: submenuHeaderRect.maxY + 6.0,
                    width: drawerInner.width,
                    height: max(28.0, drawerInner.maxY - (submenuHeaderRect.maxY + 6.0))
                )
                let cols = subItems.count > 12 ? 5 : min(4, max(1, subItems.count))
                let rows = max(1, Int(ceil(Double(subItems.count) / Double(cols))))
                let subGap: CGFloat = rows >= 3 ? 4.0 : 6.0
                let itemW = max(12.0, (subArea.width - subGap * CGFloat(max(0, cols - 1))) / CGFloat(cols))
                let rawRowH = (subArea.height - subGap * CGFloat(max(0, rows - 1))) / CGFloat(rows)
                let itemH = max(14.0, rows <= 2 ? min(42.0, rawRowH) : rawRowH)
                for idx in 0..<subItems.count {
                    let col = idx % cols
                    let row = idx / cols
                    submenuItemRects[idx] = CGRect(
                        x: subArea.minX + CGFloat(col) * (itemW + subGap),
                        y: subArea.minY + CGFloat(row) * (itemH + subGap),
                        width: itemW,
                        height: itemH
                    )
                }
            }
        }

        return SnapDeckComputedLayout(
            deckSize: size,
            headerRect: headerRect,
            closeButtonRect: closeButtonRect,
            screenGridRect: screenGridRect,
            innerTileRects: innerTileRects,
            centerCancelRect: centerCancelRect,
            actionDockRect: actionDockRect,
            outerTileRects: outerTileRects,
            submenuDrawerRect: drawerRect,
            submenuHeaderRect: submenuHeaderRect,
            submenuItemRects: submenuItemRects
        )
    }

    public static func hitTest(
        deckLocalPoint: CGPoint,
        configuration: SnapWheelConfiguration,
        activeSubmenuParent: SnapDeckSubmenuParent?
    ) -> SnapDeckHitResult {
        guard deckLocalPoint.x.isFinite, deckLocalPoint.y.isFinite else {
            return .background
        }
        let layout = self.layout(for: configuration, activeSubmenuParent: activeSubmenuParent)

        if layout.closeButtonRect.insetBy(dx: -4, dy: -4).contains(deckLocalPoint) {
            return .closeButton
        }
        if layout.centerCancelRect.contains(deckLocalPoint) {
            return .cancelCenter
        }
        if let hitInner = layout.innerTileRects.first(where: { $0.value.contains(deckLocalPoint) }) {
            return .innerTile(hitInner.key)
        }
        if let hitOuter = layout.outerTileRects.first(where: { $0.value.contains(deckLocalPoint) }) {
            return .outerTile(hitOuter.key)
        }
        if let activeSubmenuParent {
            if let hitSub = layout.submenuItemRects.first(where: { $0.value.contains(deckLocalPoint) }) {
                return .submenuItem(parent: activeSubmenuParent, subIndex: hitSub.key)
            }
            if layout.submenuDrawerRect.insetBy(dx: -4, dy: -8).contains(deckLocalPoint) {
                return .drawerBridge
            }
        }
        if CGRect(origin: .zero, size: layout.deckSize).contains(deckLocalPoint) {
            return .background
        }
        return .background
    }
}
