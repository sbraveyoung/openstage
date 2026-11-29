import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Normalized `[0, 1]` rectangle in CG/AX top-left coordinates representing a `SnapZone` before gap application.
public struct SnapNormalizedRect: Sendable, Equatable, Hashable {
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat

    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func rect(in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX + bounds.width * x,
            y: bounds.minY + bounds.height * y,
            width: bounds.width * width,
            height: bounds.height * height
        )
    }
}

/// Cardinal edge-crossing direction between neighboring displays in global CG coordinates.
public enum SnapEdgeDirection: String, Codable, Sendable, Equatable, CaseIterable {
    case left
    case right
    case top
    case bottom

    /// Opposite edge half-zone where a window lands after crossing in this direction.
    public var facingHalfZone: SnapZone {
        switch self {
        case .left:
            return .rightHalf
        case .right:
            return .leftHalf
        case .top:
            return .bottomHalf
        case .bottom:
            return .topHalf
        }
    }
}

/// Complete 16-zone snap enumeration aligned 1:1 with `ShortcutAction` snap cases.
public enum SnapZone: String, Codable, Sendable, CaseIterable, Hashable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case centerTwoThirds
    case rightTwoThirds
    case maximize
    case center
    case almostMaximize

    public init?(shortcutAction: ShortcutAction) {
        switch shortcutAction {
        case .snapLeftHalf: self = .leftHalf
        case .snapRightHalf: self = .rightHalf
        case .snapTopHalf: self = .topHalf
        case .snapBottomHalf: self = .bottomHalf
        case .snapTopLeftQuarter: self = .topLeftQuarter
        case .snapTopRightQuarter: self = .topRightQuarter
        case .snapBottomLeftQuarter: self = .bottomLeftQuarter
        case .snapBottomRightQuarter: self = .bottomRightQuarter
        case .snapLeftThird: self = .leftThird
        case .snapCenterThird: self = .centerThird
        case .snapRightThird: self = .rightThird
        case .snapLeftTwoThirds: self = .leftTwoThirds
        case .snapCenterTwoThirds: self = .centerTwoThirds
        case .snapRightTwoThirds: self = .rightTwoThirds
        case .snapMaximize: self = .maximize
        case .snapCenter: self = .center
        case .snapAlmostMaximize: self = .almostMaximize
        default: return nil
        }
    }

    public var shortcutAction: ShortcutAction {
        switch self {
        case .leftHalf: return .snapLeftHalf
        case .rightHalf: return .snapRightHalf
        case .topHalf: return .snapTopHalf
        case .bottomHalf: return .snapBottomHalf
        case .topLeftQuarter: return .snapTopLeftQuarter
        case .topRightQuarter: return .snapTopRightQuarter
        case .bottomLeftQuarter: return .snapBottomLeftQuarter
        case .bottomRightQuarter: return .snapBottomRightQuarter
        case .leftThird: return .snapLeftThird
        case .centerThird: return .snapCenterThird
        case .rightThird: return .snapRightThird
        case .leftTwoThirds: return .snapLeftTwoThirds
        case .centerTwoThirds: return .snapCenterTwoThirds
        case .rightTwoThirds: return .snapRightTwoThirds
        case .maximize: return .snapMaximize
        case .center: return .snapCenter
        case .almostMaximize: return .snapAlmostMaximize
        }
    }

    public var displayTitle: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeftQuarter: return "Top Left Quarter"
        case .topRightQuarter: return "Top Right Quarter"
        case .bottomLeftQuarter: return "Bottom Left Quarter"
        case .bottomRightQuarter: return "Bottom Right Quarter"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two-Thirds"
        case .centerTwoThirds: return "Center Two-Thirds"
        case .rightTwoThirds: return "Right Two-Thirds"
        case .maximize: return "Maximize"
        case .center: return "Center"
        case .almostMaximize: return "Almost Maximize"
        }
    }

    public var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeftQuarter: return "rectangle.inset.topleft.filled"
        case .topRightQuarter: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter: return "rectangle.inset.bottomright.filled"
        case .leftThird: return "rectangle.split.3x1"
        case .centerThird: return "rectangle.center.inset.filled"
        case .rightThird: return "rectangle.split.3x1"
        case .leftTwoThirds: return "rectangle.split.2x1"
        case .centerTwoThirds: return "center_two_thirds"
        case .rightTwoThirds: return "rectangle.split.2x1"
        case .maximize: return "rectangle.inset.filled"
        case .center: return "rectangle.center.inset.filled"
        case .almostMaximize: return "rectangle.inset.filled"
        }
    }

    public var customSymbolName: String? {
        switch self {
        case .leftThird: return "third_left"
        case .centerThird: return "third_center"
        case .rightThird: return "third_right"
        case .leftTwoThirds: return "two_thirds_left"
        case .centerTwoThirds: return "center_two_thirds"
        case .rightTwoThirds: return "two_thirds_right"
        default: return nil
        }
    }

    public func normalizedRect(configuration: SnapConfiguration = SnapConfiguration()) -> SnapNormalizedRect {
        switch self {
        case .leftHalf:
            return SnapNormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf:
            return SnapNormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf:
            return SnapNormalizedRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf:
            return SnapNormalizedRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeftQuarter:
            return SnapNormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRightQuarter:
            return SnapNormalizedRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeftQuarter:
            return SnapNormalizedRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRightQuarter:
            return SnapNormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .leftThird:
            return SnapNormalizedRect(x: 0, y: 0, width: 1.0 / 3.0, height: 1)
        case .centerThird:
            return SnapNormalizedRect(x: 1.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1)
        case .rightThird:
            return SnapNormalizedRect(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1)
        case .leftTwoThirds:
            return SnapNormalizedRect(x: 0, y: 0, width: 2.0 / 3.0, height: 1)
        case .centerTwoThirds:
            return SnapNormalizedRect(x: 1.0 / 6.0, y: 0, width: 2.0 / 3.0, height: 1)
        case .rightTwoThirds:
            return SnapNormalizedRect(x: 1.0 / 3.0, y: 0, width: 2.0 / 3.0, height: 1)
        case .maximize:
            return SnapNormalizedRect(x: 0, y: 0, width: 1, height: 1)
        case .center:
            let w = configuration.centerWidthScale
            let h = configuration.centerHeightScale
            return SnapNormalizedRect(x: (1.0 - w) / 2.0, y: (1.0 - h) / 2.0, width: w, height: h)
        case .almostMaximize:
            let s = configuration.almostMaximizeScale
            return SnapNormalizedRect(x: (1.0 - s) / 2.0, y: (1.0 - s) / 2.0, width: s, height: s)
        }
    }
}

/// Configurable ratios and hot-zone thresholds for `SnapEngine`.
public struct SnapConfiguration: Codable, Sendable, Equatable {
    public var almostMaximizeScale: CGFloat
    public var centerWidthScale: CGFloat
    public var centerHeightScale: CGFloat
    public var edgeTriggerInset: CGFloat
    public var cornerTriggerSize: CGFloat

    public init(
        almostMaximizeScale: CGFloat = 0.90,
        centerWidthScale: CGFloat = 0.65,
        centerHeightScale: CGFloat = 0.75,
        edgeTriggerInset: CGFloat = 24.0,
        cornerTriggerSize: CGFloat = 72.0
    ) {
        self.almostMaximizeScale = min(max(almostMaximizeScale, 0.2), 0.99)
        self.centerWidthScale = min(max(centerWidthScale, 0.2), 0.99)
        self.centerHeightScale = min(max(centerHeightScale, 0.2), 0.99)
        self.edgeTriggerInset = max(4.0, edgeTriggerInset)
        self.cornerTriggerSize = max(12.0, cornerTriggerSize)
    }
}

/// Modifier flags influencing cursor-hit `SnapZone` selection during window drags.
public struct SnapHitModifiers: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let shift = SnapHitModifiers(rawValue: 1 << 0)
    public static let option = SnapHitModifiers(rawValue: 1 << 1)
    public static let control = SnapHitModifiers(rawValue: 1 << 2)
    public static let command = SnapHitModifiers(rawValue: 1 << 3)
    public static let none: SnapHitModifiers = []

    public init(shortcutModifiers: ShortcutModifiers) {
        var result: SnapHitModifiers = []
        if shortcutModifiers.contains(.shift) { result.insert(.shift) }
        if shortcutModifiers.contains(.option) { result.insert(.option) }
        if shortcutModifiers.contains(.control) { result.insert(.control) }
        if shortcutModifiers.contains(.command) { result.insert(.command) }
        self = result
    }
}

/// Computes gap-aware CG/AX target frames for all 16 `SnapZone`s and resolves cursor-hit snap zones.
public struct SnapEngine: Sendable, Equatable {
    public let configuration: SnapConfiguration

    public init(configuration: SnapConfiguration = SnapConfiguration()) {
        self.configuration = configuration
    }

    /// Computes target CG/AX frame for `zone` inside `monitor` using `spacingOverride ?? monitor.spacingRule`.
    public func targetFrame(
        for zone: SnapZone,
        in monitor: MonitorSnapshot,
        spacingOverride: DisplaySpacingRule? = nil
    ) -> CGRect {
        let (safeArea, innerGap) = LayoutGeometry.effectiveSafeArea(
            for: monitor,
            spacingOverride: spacingOverride
        )
        return targetFrame(
            for: zone,
            inSafeArea: safeArea,
            innerGap: innerGap,
            backingScaleFactor: monitor.backingScaleFactor
        )
    }

    /// Computes target CG/AX frame for `zone` directly inside a safe-area `CGRect` with `innerGap`.
    public func targetFrame(
        for zone: SnapZone,
        inSafeArea safeArea: CGRect,
        innerGap: CGFloat = 0,
        backingScaleFactor: CGFloat = 1.0
    ) -> CGRect {
        guard safeArea.width > 0 && safeArea.height > 0 else {
            return CGRect(origin: safeArea.origin, size: .zero)
        }

        let g = max(0, innerGap)
        let w2 = max(0, (safeArea.width - g) / 2.0)
        let h2 = max(0, (safeArea.height - g) / 2.0)
        let w3 = max(0, (safeArea.width - 2.0 * g) / 3.0)
        let w23 = max(0, w3 * 2.0 + g)

        let raw: CGRect
        switch zone {
        case .leftHalf:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY, width: w2, height: safeArea.height)
        case .rightHalf:
            raw = CGRect(x: safeArea.minX + w2 + g, y: safeArea.minY, width: max(0, safeArea.width - w2 - g), height: safeArea.height)
        case .topHalf:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY, width: safeArea.width, height: h2)
        case .bottomHalf:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY + h2 + g, width: safeArea.width, height: max(0, safeArea.height - h2 - g))
        case .topLeftQuarter:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY, width: w2, height: h2)
        case .topRightQuarter:
            raw = CGRect(x: safeArea.minX + w2 + g, y: safeArea.minY, width: max(0, safeArea.width - w2 - g), height: h2)
        case .bottomLeftQuarter:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY + h2 + g, width: w2, height: max(0, safeArea.height - h2 - g))
        case .bottomRightQuarter:
            raw = CGRect(
                x: safeArea.minX + w2 + g,
                y: safeArea.minY + h2 + g,
                width: max(0, safeArea.width - w2 - g),
                height: max(0, safeArea.height - h2 - g)
            )
        case .leftThird:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY, width: w3, height: safeArea.height)
        case .centerThird:
            raw = CGRect(x: safeArea.minX + w3 + g, y: safeArea.minY, width: w3, height: safeArea.height)
        case .rightThird:
            let x = safeArea.minX + 2.0 * (w3 + g)
            raw = CGRect(x: x, y: safeArea.minY, width: max(0, safeArea.maxX - x), height: safeArea.height)
        case .leftTwoThirds:
            raw = CGRect(x: safeArea.minX, y: safeArea.minY, width: w23, height: safeArea.height)
        case .centerTwoThirds:
            let x = safeArea.minX + max(0, (safeArea.width - w23) / 2.0)
            raw = CGRect(x: x, y: safeArea.minY, width: w23, height: safeArea.height)
        case .rightTwoThirds:
            let x = safeArea.minX + w3 + g
            raw = CGRect(x: x, y: safeArea.minY, width: max(0, safeArea.maxX - x), height: safeArea.height)
        case .maximize:
            raw = safeArea
        case .center:
            let size = CGSize(
                width: safeArea.width * configuration.centerWidthScale,
                height: safeArea.height * configuration.centerHeightScale
            )
            raw = LayoutGeometry.centeredRect(size: size, within: safeArea)
        case .almostMaximize:
            let size = CGSize(
                width: safeArea.width * configuration.almostMaximizeScale,
                height: safeArea.height * configuration.almostMaximizeScale
            )
            raw = LayoutGeometry.centeredRect(size: size, within: safeArea)
        }

        return LayoutGeometry.clampRect(
            LayoutGeometry.pixelSnap(raw, backingScaleFactor: backingScaleFactor),
            within: safeArea
        )
    }

    /// Resolves repeated-Snap shortcut cycling (P1-6):
    /// Pressing the same directional snap repeatedly cycles size ratios (e.g. `1/2 -> 2/3 -> 1/3`)
    /// and crosses onto an adjacent monitor when available.
    public func resolveRepeatedSnap(
        requestedZone: SnapZone,
        lastZone: SnapZone?,
        currentMonitor: MonitorSnapshot,
        monitors: [MonitorSnapshot]
    ) -> (zone: SnapZone, monitor: MonitorSnapshot) {
        let nonMirrored = monitors
            .filter { !$0.isMirrored && !$0.isExcluded }
            .sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        guard let lastZone else {
            return (requestedZone, currentMonitor)
        }

        let cycle: [SnapZone]
        let crossDirection: SnapEdgeDirection?
        switch requestedZone {
        case .leftHalf:
            cycle = [.leftHalf, .leftTwoThirds, .leftThird]
            crossDirection = .left
        case .rightHalf:
            cycle = [.rightHalf, .rightTwoThirds, .rightThird]
            crossDirection = .right
        case .center:
            cycle = [.center, .centerTwoThirds, .almostMaximize, .maximize]
            crossDirection = nil
        case .topHalf:
            cycle = [.topHalf, .topLeftQuarter, .topRightQuarter]
            crossDirection = .top
        case .bottomHalf:
            cycle = [.bottomHalf, .bottomLeftQuarter, .bottomRightQuarter]
            crossDirection = .bottom
        default:
            return (requestedZone, currentMonitor)
        }

        guard let currentIndex = cycle.firstIndex(of: lastZone) else {
            return (requestedZone, currentMonitor)
        }
        let nextIndex = currentIndex + 1
        if nextIndex < cycle.count {
            return (cycle[nextIndex], currentMonitor)
        }
        // End of cycle: if cross-display neighbor exists in this direction, jump to adjacent monitor's facing edge.
        if let crossDirection,
           let adjacentMonitor = Self.adjacentMonitor(
               from: currentMonitor,
               direction: crossDirection,
               in: nonMirrored,
               allowWrap: true
           ) {
            return (crossDirection.facingHalfZone, adjacentMonitor)
        }
        return (cycle[0], currentMonitor)
    }

    /// Maps an edge-hugging `SnapZone` to its boundary crossing direction.
    public static func crossingDirection(for zone: SnapZone) -> SnapEdgeDirection? {
        switch zone {
        case .leftHalf, .leftThird, .leftTwoThirds:
            return .left
        case .rightHalf, .rightThird, .rightTwoThirds:
            return .right
        case .topHalf:
            return .top
        case .bottomHalf:
            return .bottom
        default:
            return nil
        }
    }

    /// Resolves the closest 2D spatial neighbor monitor in `direction` (in CG/AX coordinates).
    /// When `allowWrap` is true and no monitor lies strictly beyond `current` in `direction`,
    /// wraps to the opposite edge along that axis if any monitor is separated along that axis.
    public static func adjacentMonitor(
        from current: MonitorSnapshot,
        direction: SnapEdgeDirection,
        in monitors: [MonitorSnapshot],
        allowWrap: Bool = true
    ) -> MonitorSnapshot? {
        let candidates = monitors.filter { !$0.isMirrored && $0.stableKey != current.stableKey }
        guard !candidates.isEmpty else { return nil }

        let cf = current.frame
        switch direction {
        case .left:
            let strictlyLeft = candidates.filter { $0.frame.midX < cf.midX - 1.0 }
            if let best = strictlyLeft.min(by: { lhs, rhs in
                let lhsOverlap = min(lhs.frame.maxY, cf.maxY) > max(lhs.frame.minY, cf.minY)
                let rhsOverlap = min(rhs.frame.maxY, cf.maxY) > max(rhs.frame.minY, cf.minY)
                if lhsOverlap != rhsOverlap { return lhsOverlap }
                let lhsDistX = cf.minX - lhs.frame.maxX
                let rhsDistX = cf.minX - rhs.frame.maxX
                if abs(lhsDistX - rhsDistX) > 1.0 { return lhsDistX < rhsDistX }
                return abs(lhs.frame.midY - cf.midY) < abs(rhs.frame.midY - cf.midY)
            }) {
                return best
            }
            guard allowWrap else { return nil }
            let separated = candidates.filter {
                abs($0.frame.midX - cf.midX) > min($0.frame.width, cf.width) * 0.25
            }
            return separated.max { $0.frame.midX < $1.frame.midX }

        case .right:
            let strictlyRight = candidates.filter { $0.frame.midX > cf.midX + 1.0 }
            if let best = strictlyRight.min(by: { lhs, rhs in
                let lhsOverlap = min(lhs.frame.maxY, cf.maxY) > max(lhs.frame.minY, cf.minY)
                let rhsOverlap = min(rhs.frame.maxY, cf.maxY) > max(rhs.frame.minY, cf.minY)
                if lhsOverlap != rhsOverlap { return lhsOverlap }
                let lhsDistX = lhs.frame.minX - cf.maxX
                let rhsDistX = rhs.frame.minX - cf.maxX
                if abs(lhsDistX - rhsDistX) > 1.0 { return lhsDistX < rhsDistX }
                return abs(lhs.frame.midY - cf.midY) < abs(rhs.frame.midY - cf.midY)
            }) {
                return best
            }
            guard allowWrap else { return nil }
            let separated = candidates.filter {
                abs($0.frame.midX - cf.midX) > min($0.frame.width, cf.width) * 0.25
            }
            return separated.min { $0.frame.midX < $1.frame.midX }

        case .top:
            let strictlyAbove = candidates.filter { $0.frame.midY < cf.midY - 1.0 }
            if let best = strictlyAbove.min(by: { lhs, rhs in
                let lhsOverlap = min(lhs.frame.maxX, cf.maxX) > max(lhs.frame.minX, cf.minX)
                let rhsOverlap = min(rhs.frame.maxX, cf.maxX) > max(rhs.frame.minX, cf.minX)
                if lhsOverlap != rhsOverlap { return lhsOverlap }
                let lhsDistY = cf.minY - lhs.frame.maxY
                let rhsDistY = cf.minY - rhs.frame.maxY
                if abs(lhsDistY - rhsDistY) > 1.0 { return lhsDistY < rhsDistY }
                return abs(lhs.frame.midX - cf.midX) < abs(rhs.frame.midX - cf.midX)
            }) {
                return best
            }
            guard allowWrap else { return nil }
            let separated = candidates.filter {
                abs($0.frame.midY - cf.midY) > min($0.frame.height, cf.height) * 0.25
            }
            return separated.max { $0.frame.midY < $1.frame.midY }

        case .bottom:
            let strictlyBelow = candidates.filter { $0.frame.midY > cf.midY + 1.0 }
            if let best = strictlyBelow.min(by: { lhs, rhs in
                let lhsOverlap = min(lhs.frame.maxX, cf.maxX) > max(lhs.frame.minX, cf.minX)
                let rhsOverlap = min(rhs.frame.maxX, cf.maxX) > max(rhs.frame.minX, cf.minX)
                if lhsOverlap != rhsOverlap { return lhsOverlap }
                let lhsDistY = lhs.frame.minY - cf.maxY
                let rhsDistY = rhs.frame.minY - cf.maxY
                if abs(lhsDistY - rhsDistY) > 1.0 { return lhsDistY < rhsDistY }
                return abs(lhs.frame.midX - cf.midX) < abs(rhs.frame.midX - cf.midX)
            }) {
                return best
            }
            guard allowWrap else { return nil }
            let separated = candidates.filter {
                abs($0.frame.midY - cf.midY) > min($0.frame.height, cf.height) * 0.25
            }
            return separated.min { $0.frame.midY < $1.frame.midY }
        }
    }

    /// Resolves a `SnapZone` from a global CG/AX cursor position on `monitor`, taking corner/edge hot zones
    /// and modifier overrides (`shift` for thirds, `option` for two-thirds / almostMaximize / center) into account.
    public func resolveZone(
        atCGPoint point: CGPoint,
        in monitor: MonitorSnapshot,
        modifiers: SnapHitModifiers = .none
    ) -> SnapZone? {
        resolveZone(atCGPoint: point, inBounds: monitor.frame, modifiers: modifiers)
    }

    /// Resolves a `SnapZone` from a global CG/AX cursor position within an arbitrary CG/AX display bounds rectangle.
    public func resolveZone(
        atCGPoint point: CGPoint,
        inBounds bounds: CGRect,
        modifiers: SnapHitModifiers = .none
    ) -> SnapZone? {
        guard !bounds.isNull && !bounds.isEmpty, bounds.contains(point) else {
            return nil
        }

        let edgeInset = min(configuration.edgeTriggerInset, min(bounds.width, bounds.height) / 3.0)
        let cornerSize = min(configuration.cornerTriggerSize, min(bounds.width, bounds.height) / 2.5)

        let distLeft = point.x - bounds.minX
        let distRight = bounds.maxX - point.x
        let distTop = point.y - bounds.minY
        let distBottom = bounds.maxY - point.y

        let inLeftCorner = distLeft <= cornerSize
        let inRightCorner = distRight <= cornerSize
        let inTopCorner = distTop <= cornerSize
        let inBottomCorner = distBottom <= cornerSize

        let nearLeftEdge = distLeft <= edgeInset
        let nearRightEdge = distRight <= edgeInset
        let nearTopEdge = distTop <= edgeInset
        let nearBottomEdge = distBottom <= edgeInset

        // Corner hot zones take precedence when cursor is near an intersecting corner.
        if (nearLeftEdge && inTopCorner) || (nearTopEdge && inLeftCorner) {
            return .topLeftQuarter
        }
        if (nearRightEdge && inTopCorner) || (nearTopEdge && inRightCorner) {
            return .topRightQuarter
        }
        if (nearLeftEdge && inBottomCorner) || (nearBottomEdge && inLeftCorner) {
            return .bottomLeftQuarter
        }
        if (nearRightEdge && inBottomCorner) || (nearBottomEdge && inRightCorner) {
            return .bottomRightQuarter
        }

        // Top edge: maximize (Option -> almostMaximize).
        if nearTopEdge {
            return modifiers.contains(.option) ? .almostMaximize : .maximize
        }

        // Left edge: leftHalf (Shift -> leftThird, Option -> leftTwoThirds).
        if nearLeftEdge {
            if modifiers.contains(.shift) { return .leftThird }
            if modifiers.contains(.option) { return .leftTwoThirds }
            return .leftHalf
        }

        // Right edge: rightHalf (Shift -> rightThird, Option -> rightTwoThirds).
        if nearRightEdge {
            if modifiers.contains(.shift) { return .rightThird }
            if modifiers.contains(.option) { return .rightTwoThirds }
            return .rightHalf
        }

        // Bottom edge: bottomHalf (Shift in middle third -> centerThird, Option -> center).
        if nearBottomEdge {
            if modifiers.contains(.option) {
                return .center
            }
            if modifiers.contains(.shift) {
                let thirdStart = bounds.minX + bounds.width / 3.0
                let thirdEnd = bounds.minX + (bounds.width * 2.0) / 3.0
                if point.x >= thirdStart && point.x <= thirdEnd {
                    return .centerThird
                }
            }
            return .bottomHalf
        }

        return nil
    }
}
