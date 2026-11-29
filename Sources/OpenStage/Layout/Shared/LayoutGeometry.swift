import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Split orientation shared across BSP tiling and Bento preset layout solvers.
/// `.horizontal` places children side-by-side (left | right) separated by a vertical divider.
/// `.vertical` places children stacked (top / bottom) separated by a horizontal divider.
public enum LayoutSplitAxis: String, Codable, Sendable, Equatable, Hashable {
    case horizontal
    case vertical

    public init(record: BentoSplitAxisRecord) {
        switch record {
        case .horizontal:
            self = .horizontal
        case .vertical:
            self = .vertical
        }
    }

    public var bentoRecord: BentoSplitAxisRecord {
        switch self {
        case .horizontal:
            return .horizontal
        case .vertical:
            return .vertical
        }
    }
}

/// Pure CG/AX top-left coordinate geometry helpers shared across all M3 layout engines.
public enum LayoutGeometry: Sendable {
    /// Splits `rect` along `axis` with normalized `ratio` and inner `gap`, returning `(first, second, divider)`.
    public static func splitRect(
        _ rect: CGRect,
        axis: LayoutSplitAxis,
        ratio: CGFloat,
        gap: CGFloat = 0,
        dividerThickness: CGFloat = 0
    ) -> (first: CGRect, second: CGRect, divider: CGRect) {
        let safeRatio = ratio.isFinite ? ratio : 0.5
        let clampedRatio = min(max(safeRatio, 0.05), 0.95)
        let safeGap = gap.isFinite ? max(0, gap) : 0
        let safeWidth = rect.width.isFinite ? max(0, rect.width) : 0
        let safeHeight = rect.height.isFinite ? max(0, rect.height) : 0
        let safeDividerThickness = dividerThickness.isFinite ? max(0, dividerThickness) : 0

        switch axis {
        case .horizontal:
            let effectiveGap = min(safeGap, safeWidth)
            let usableWidth = max(0, safeWidth - effectiveGap)
            let firstWidth = min(usableWidth, (usableWidth * clampedRatio).rounded(.toNearestOrAwayFromZero))
            let secondWidth = max(0, usableWidth - firstWidth)
            let first = CGRect(x: rect.minX, y: rect.minY, width: firstWidth, height: safeHeight)
            let second = CGRect(
                x: rect.minX + firstWidth + effectiveGap,
                y: rect.minY,
                width: secondWidth,
                height: safeHeight
            )
            let handleWidth = max(effectiveGap, safeDividerThickness)
            let dividerCenterX = rect.minX + firstWidth + effectiveGap / 2.0
            let divider = CGRect(
                x: dividerCenterX - handleWidth / 2.0,
                y: rect.minY,
                width: handleWidth,
                height: safeHeight
            )
            return (first, second, divider)

        case .vertical:
            let effectiveGap = min(safeGap, safeHeight)
            let usableHeight = max(0, safeHeight - effectiveGap)
            let firstHeight = min(usableHeight, (usableHeight * clampedRatio).rounded(.toNearestOrAwayFromZero))
            let secondHeight = max(0, usableHeight - firstHeight)
            let first = CGRect(x: rect.minX, y: rect.minY, width: safeWidth, height: firstHeight)
            let second = CGRect(
                x: rect.minX,
                y: rect.minY + firstHeight + effectiveGap,
                width: safeWidth,
                height: secondHeight
            )
            let handleHeight = max(effectiveGap, safeDividerThickness)
            let dividerCenterY = rect.minY + firstHeight + effectiveGap / 2.0
            let divider = CGRect(
                x: rect.minX,
                y: dividerCenterY - handleHeight / 2.0,
                width: safeWidth,
                height: handleHeight
            )
            return (first, second, divider)
        }
    }

    /// Applies outer `DisplayEdgeInsets` in CG/AX top-left coordinates with pixel-safe non-negative clamping.
    public static func applyOuterInsets(_ rect: CGRect, insets: DisplayEdgeInsets) -> CGRect {
        let left = max(0, insets.left)
        let right = max(0, insets.right)
        let top = max(0, insets.top)
        let bottom = max(0, insets.bottom)

        let width = max(0, rect.width - left - right)
        let height = max(0, rect.height - top - bottom)
        let x = min(rect.maxX, rect.minX + left)
        let y = min(rect.maxY, rect.minY + top)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Insets `rect` uniformly by `gap` on all sides, clamping to zero size.
    public static func insetForGap(_ rect: CGRect, gap: CGFloat) -> CGRect {
        let safeGap = max(0, gap)
        return applyOuterInsets(rect, insets: .uniform(safeGap))
    }

    /// Computes effective CG/AX safe area for `monitor`, optionally applying a `DisplaySpacingRule` override
    /// against `monitor.visibleFrame`.
    public static func effectiveSafeArea(
        for monitor: MonitorSnapshot,
        spacingOverride: DisplaySpacingRule? = nil
    ) -> (safeArea: CGRect, innerGap: CGFloat) {
        if let spacingOverride {
            return (
                safeArea: applyOuterInsets(monitor.visibleFrame, insets: spacingOverride.outerInsets),
                innerGap: max(0, spacingOverride.innerGap)
            )
        }
        return (
            safeArea: monitor.safeAreaFrame,
            innerGap: max(0, monitor.spacingRule.innerGap)
        )
    }

    /// Returns primary display height used by `SafeAreaCalculator.toAppKitCoordinates(_:primaryDisplayHeight:)`.
    public static func primaryDisplayHeight(from monitors: [MonitorSnapshot]) -> CGFloat {
        monitors.first(where: \.isMain)?.frame.height ?? monitors.first?.frame.height ?? 0
    }

    /// Clamps `rect` so its size and origin stay inside `bounds` (when `bounds` is non-empty).
    public static func clampRect(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        guard !bounds.isNull && !bounds.isEmpty else {
            return CGRect(
                x: rect.origin.x,
                y: rect.origin.y,
                width: max(0, rect.width),
                height: max(0, rect.height)
            )
        }
        let width = min(max(0, rect.width), bounds.width)
        let height = min(max(0, rect.height), bounds.height)
        let maxX = bounds.maxX - width
        let maxY = bounds.maxY - height
        let x = min(max(rect.origin.x, bounds.minX), maxX)
        let y = min(max(rect.origin.y, bounds.minY), maxY)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Centers a rect of `size` (clamped to `bounds.size`) inside `bounds`.
    public static func centeredRect(size: CGSize, within bounds: CGRect) -> CGRect {
        let width = min(max(0, size.width), max(0, bounds.width))
        let height = min(max(0, size.height), max(0, bounds.height))
        let x = (bounds.minX + (bounds.width - width) / 2.0).rounded(.toNearestOrAwayFromZero)
        let y = (bounds.minY + (bounds.height - height) / 2.0).rounded(.toNearestOrAwayFromZero)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Snaps rect coordinates to device pixel grid for a given backing scale factor.
    public static func pixelSnap(_ rect: CGRect, backingScaleFactor: CGFloat = 1.0) -> CGRect {
        let scale = max(1.0, backingScaleFactor)
        return CGRect(
            x: (rect.origin.x * scale).rounded() / scale,
            y: (rect.origin.y * scale).rounded() / scale,
            width: max(0, (rect.size.width * scale).rounded() / scale),
            height: max(0, (rect.size.height * scale).rounded() / scale)
        )
    }
}
