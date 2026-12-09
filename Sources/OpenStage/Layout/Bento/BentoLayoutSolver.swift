import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Floating TabStack tab bar placement (#8).
public enum BentoTabBarPlacement: String, Codable, Sendable, CaseIterable, Hashable {
    case top
    case bottom
    case left
    case right
}

/// TabStack vertical/horizontal tab bar display mode (#8).
public enum BentoTabBarDisplayMode: String, Codable, Sendable, CaseIterable, Hashable {
    case iconAndTitle
    case iconsOnly
}

/// Preset appearance style for TabStack / Bento panes (#10).
public enum BentoAppearanceStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case compact
    case comfortable
    case custom
}

/// Tab width sizing mode inside TabStack strips (#10).
public enum BentoTabWidthStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case narrow
    case wide
}

/// Active tab pill tint mode (#10).
public enum BentoTabTintMode: String, Codable, Sendable, CaseIterable, Hashable {
    case neutral
    case accent
}

/// Text contrast color option for active/inactive tabs (#10).
public enum BentoTabTextColorOption: String, Codable, Sendable, CaseIterable, Hashable {
    case primary
    case secondary
    case white
    case black
    case accent
}

/// New window placement rule for TabStack (#11).
public enum TabStackNewWindowPlacement: String, Codable, Sendable, CaseIterable, Hashable {
    case keepFloating
    case automatic
    case activePane
    case adjacentPane
    case ownPane
}

/// Preferred direction when placing a new window into an adjacent pane (#11).
public enum TabStackAdjacentDirection: String, Codable, Sendable, CaseIterable, Hashable {
    case left
    case right
    case above
    case below
}

/// 8-way compass direction for moving a window between TabStack panes via SnapWheel (#16).
public enum TabStackDirection: String, Codable, Sendable, CaseIterable, Hashable {
    case north
    case northEast
    case east
    case southEast
    case south
    case southWest
    case west
    case northWest
}

/// Modifier key used for NativeStack drag-stacking (#14).
public enum NativeStackModifierKey: String, Codable, Sendable, CaseIterable, Hashable {
    case option
    case command
    case control
    case shift
    case none
}

/// Complete layout geometry configuration for TabStack / Bento tab bars (#8, #9, #10).
public struct BentoTabBarLayoutConfig: Sendable, Equatable {
    public var placement: BentoTabBarPlacement
    public var displayMode: BentoTabBarDisplayMode
    public var tabBarHeight: CGFloat
    public var verticalBarWidth: CGFloat
    public var iconRailWidth: CGFloat
    public var reserveTabBarSpace: Bool
    public var autoHideTabBar: Bool
    public var panePadding: CGFloat
    public var tabBarPadding: CGFloat

    public init(
        placement: BentoTabBarPlacement = .top,
        displayMode: BentoTabBarDisplayMode = .iconAndTitle,
        tabBarHeight: CGFloat = 28,
        verticalBarWidth: CGFloat = 180,
        iconRailWidth: CGFloat = 40,
        reserveTabBarSpace: Bool = true,
        autoHideTabBar: Bool = false,
        panePadding: CGFloat = 0,
        tabBarPadding: CGFloat = 0
    ) {
        self.placement = placement
        self.displayMode = displayMode
        self.tabBarHeight = max(0, tabBarHeight)
        self.verticalBarWidth = min(max(140, verticalBarWidth), 320)
        self.iconRailWidth = min(max(32, iconRailWidth), 48)
        self.reserveTabBarSpace = reserveTabBarSpace
        self.autoHideTabBar = autoHideTabBar
        self.panePadding = max(0, panePadding)
        self.tabBarPadding = max(0, tabBarPadding)
    }
}

/// Visual drop-target highlight kind for TabStack drag-and-drop (#2).
public enum TabStackDropHighlightKind: String, Sendable, Equatable {
    case joinAsTab
    case swap
    case split
    case splitRejectedLocked
}

/// Resolved drop target inside a TabStack pane (#2).
public enum TabStackDropTarget: Sendable, Equatable {
    case joinAsTab(paneID: UUID)
    case swap(sourcePaneID: UUID?, targetPaneID: UUID)
    case split(targetPaneID: UUID, axis: BentoSplitAxisRecord, slot: TileChildSlot, ratio: Double, zonePercent: Int)
    case splitRejectedLocked(targetPaneID: UUID)
}

/// Complete resolution output for dual-target TabStack drag-and-drop (#2).
public struct TabStackDropResolution: Sendable, Equatable {
    public let target: TabStackDropTarget
    public let highlight: TabStackDropHighlightKind
    public let sourcePaneWillClose: Bool
    public let previewCGFrame: CGRect
    public let showSwapZone: Bool
    public let splitZonePercent: Int
    public let swapZoneCGFrame: CGRect?

    public init(
        target: TabStackDropTarget,
        highlight: TabStackDropHighlightKind,
        sourcePaneWillClose: Bool,
        previewCGFrame: CGRect,
        showSwapZone: Bool,
        splitZonePercent: Int,
        swapZoneCGFrame: CGRect? = nil
    ) {
        self.target = target
        self.highlight = highlight
        self.sourcePaneWillClose = sourcePaneWillClose
        self.previewCGFrame = previewCGFrame
        self.showSwapZone = showSwapZone
        self.splitZonePercent = splitZonePercent
        self.swapZoneCGFrame = swapZoneCGFrame
    }
}

/// Pure geometry resolver for TabStack dual-target drag-and-drop (`Join as Tab`, dashed `Drop to Swap`, edge `Split %`, and `Source: Pane Closes`) (#2).
public enum TabStackDropZoneResolver: Sendable {
    public static func dashedSwapZoneRect(for contentFrame: CGRect) -> CGRect {
        let w = max(40, contentFrame.width * 0.72)
        let h = max(36, contentFrame.height * 0.30)
        return CGRect(
            x: contentFrame.midX - w / 2.0,
            y: contentFrame.minY + contentFrame.height * 0.56,
            width: w,
            height: min(h, max(20, contentFrame.height * 0.36))
        )
    }

    /// Returns the exact reachable dashed swap-zone rectangle inside `contentFrame` clipped strictly
    /// inside the non-split interior band, shared as the single source of truth by both hit-testing
    /// and `TabStackDropOverlayView` drawing so pointer alignment and highlight state match 1:1.
    public static func effectiveSwapZoneRect(
        for contentFrame: CGRect,
        splitDropZoneFraction: Double
    ) -> CGRect? {
        guard contentFrame.width > 0, contentFrame.height > 0 else { return nil }
        let base = dashedSwapZoneRect(for: contentFrame)
        let clampedFrac = min(max(0.0, splitDropZoneFraction), 0.40)
        guard clampedFrac > 0.001, contentFrame.width > 20, contentFrame.height > 20 else {
            return (base.width >= 36 && base.height >= 24) ? base : nil
        }
        // Inset by +1pt past the `minDist <= clampedFrac` edge-split boundary so every pixel
        // inside the returned rectangle resolves strictly to `.swap` (never intercepted by split).
        let insetX = contentFrame.width * CGFloat(clampedFrac) + 1.0
        let insetY = contentFrame.height * CGFloat(clampedFrac) + 1.0
        let inner = CGRect(
            x: contentFrame.minX + insetX,
            y: contentFrame.minY + insetY,
            width: max(0, contentFrame.width - insetX * 2.0),
            height: max(0, contentFrame.height - insetY * 2.0)
        )
        let clipped = base.intersection(inner)
        guard !clipped.isNull, clipped.width >= 36, clipped.height >= 24 else {
            return nil
        }
        return clipped
    }

    public static func resolve(
        point: CGPoint,
        in pane: BentoSolvedPane,
        isLockedStructure: Bool,
        sourcePaneID: UUID?,
        sourcePaneWindowCount: Int,
        keepEmptyPaneOnLastClose: Bool,
        splitDropZoneFraction: Double,
        swapDropZoneEnabled: Bool,
        optionPressed: Bool
    ) -> TabStackDropResolution {
        let clampedFrac = min(max(0.0, splitDropZoneFraction), 0.40)
        let splitZonePct = Int((clampedFrac * 100.0).rounded())
        let canSwapWithSource = (sourcePaneID != nil && sourcePaneID != pane.id)
        let content = pane.contentFrame.isEmpty ? pane.frame : pane.contentFrame
        let effectiveSwapRect: CGRect? = canSwapWithSource
            ? (effectiveSwapZoneRect(for: content, splitDropZoneFraction: clampedFrac)
                ?? (optionPressed ? dashedSwapZoneRect(for: content) : nil))
            : nil
        let showSwapZone = canSwapWithSource && (
            (swapDropZoneEnabled && effectiveSwapRect != nil) || optionPressed
        )
        let sourceWillClose = canSwapWithSource && sourcePaneWindowCount == 1 && !keepEmptyPaneOnLastClose

        // Tab bars remain Join targets even when Swap is disabled or Option is held.
        if !pane.tabBarFrame.isEmpty && pane.tabBarFrame.contains(point) {
            return TabStackDropResolution(
                target: .joinAsTab(paneID: pane.id),
                highlight: .joinAsTab,
                sourcePaneWillClose: sourceWillClose,
                previewCGFrame: pane.frame,
                showSwapZone: showSwapZone,
                splitZonePercent: splitZonePct,
                swapZoneCGFrame: showSwapZone ? effectiveSwapRect : nil
            )
        }

        if optionPressed && canSwapWithSource {
            return TabStackDropResolution(
                target: .swap(sourcePaneID: sourcePaneID, targetPaneID: pane.id),
                highlight: .swap,
                sourcePaneWillClose: false,
                previewCGFrame: pane.frame,
                showSwapZone: showSwapZone,
                splitZonePercent: splitZonePct,
                swapZoneCGFrame: showSwapZone ? effectiveSwapRect : nil
            )
        }

        if clampedFrac > 0.001, content.width > 20, content.height > 20 {
            let normX = min(max(0.0, Double((point.x - content.minX) / content.width)), 1.0)
            let normY = min(max(0.0, Double((point.y - content.minY) / content.height)), 1.0)
            let distLeft = normX
            let distRight = 1.0 - normX
            let distTop = normY
            let distBottom = 1.0 - normY
            let minDist = min(min(distLeft, distRight), min(distTop, distBottom))
            if minDist <= clampedFrac {
                let axis: BentoSplitAxisRecord
                let slot: TileChildSlot
                if min(distLeft, distRight) <= min(distTop, distBottom) {
                    axis = .horizontal
                    slot = distLeft <= distRight ? .first : .second
                } else {
                    axis = .vertical
                    slot = distTop <= distBottom ? .first : .second
                }
                let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
                    pane.frame,
                    axis: LayoutSplitAxis(record: axis),
                    ratio: 0.5
                )
                let splitPreview = (slot == .first) ? firstRect : secondRect
                if isLockedStructure {
                    return TabStackDropResolution(
                        target: .splitRejectedLocked(targetPaneID: pane.id),
                        highlight: .splitRejectedLocked,
                        sourcePaneWillClose: false,
                        previewCGFrame: splitPreview,
                        showSwapZone: showSwapZone,
                        splitZonePercent: splitZonePct,
                        swapZoneCGFrame: showSwapZone ? effectiveSwapRect : nil
                    )
                }
                return TabStackDropResolution(
                    target: .split(targetPaneID: pane.id, axis: axis, slot: slot, ratio: 0.5, zonePercent: 50),
                    highlight: .split,
                    sourcePaneWillClose: sourceWillClose,
                    previewCGFrame: splitPreview,
                    showSwapZone: showSwapZone,
                    splitZonePercent: splitZonePct,
                    swapZoneCGFrame: showSwapZone ? effectiveSwapRect : nil
                )
            }
        }

        if showSwapZone && swapDropZoneEnabled, let effectiveSwapRect, effectiveSwapRect.contains(point) {
            return TabStackDropResolution(
                target: .swap(sourcePaneID: sourcePaneID, targetPaneID: pane.id),
                highlight: .swap,
                sourcePaneWillClose: false,
                previewCGFrame: pane.frame,
                showSwapZone: showSwapZone,
                splitZonePercent: splitZonePct,
                swapZoneCGFrame: effectiveSwapRect
            )
        }

        return TabStackDropResolution(
            target: .joinAsTab(paneID: pane.id),
            highlight: .joinAsTab,
            sourcePaneWillClose: sourceWillClose,
            previewCGFrame: pane.frame,
            showSwapZone: showSwapZone,
            splitZonePercent: splitZonePct,
            swapZoneCGFrame: showSwapZone ? effectiveSwapRect : nil
        )
    }

    /// Resolves an intentional dock zone when dragging a floating/unassigned window over a TabStack pane.
    /// Occupied pane interiors return `nil` unless Option is held or cursor enters the dock strip / outer split edge, so users can freely reposition floating popups without auto-snapping.
    public static func resolveFloatingDockZone(
        point: CGPoint,
        in pane: BentoSolvedPane,
        tabBarDockRect: CGRect,
        isLockedStructure: Bool,
        splitDropZoneFraction: Double,
        optionPressed: Bool = false
    ) -> TabStackDropResolution? {
        let clampedFrac = min(max(0.0, splitDropZoneFraction), 0.40)
        let splitZonePct = Int((clampedFrac * 100.0).rounded())

        if pane.runtime.windowIDs.isEmpty || optionPressed {
            return TabStackDropResolution(
                target: .joinAsTab(paneID: pane.id),
                highlight: .joinAsTab,
                sourcePaneWillClose: false,
                previewCGFrame: pane.frame,
                showSwapZone: false,
                splitZonePercent: splitZonePct
            )
        }

        if !tabBarDockRect.isEmpty && tabBarDockRect.contains(point) {
            return TabStackDropResolution(
                target: .joinAsTab(paneID: pane.id),
                highlight: .joinAsTab,
                sourcePaneWillClose: false,
                previewCGFrame: pane.frame,
                showSwapZone: false,
                splitZonePercent: splitZonePct
            )
        }

        if !isLockedStructure && clampedFrac > 0.001 {
            let content = pane.contentFrame.isEmpty ? pane.frame : pane.contentFrame
            if content.width > 20, content.height > 20 {
                let floatingEdgeFrac = min(clampedFrac, 0.12)
                let horizBand = min(content.width * CGFloat(floatingEdgeFrac), 72.0)
                let vertBand = min(content.height * CGFloat(floatingEdgeFrac), 72.0)
                let distLeft = max(0, point.x - content.minX)
                let distRight = max(0, content.maxX - point.x)
                let distTop = max(0, point.y - content.minY)
                let distBottom = max(0, content.maxY - point.y)
                let minHorizDist = min(distLeft, distRight)
                let minVertDist = min(distTop, distBottom)
                let inHoriz = minHorizDist <= horizBand
                let inVert = minVertDist <= vertBand

                if inHoriz || inVert {
                    let chooseHorizontal: Bool
                    if inHoriz && inVert {
                        let horizRatio = minHorizDist / max(1, horizBand)
                        let vertRatio = minVertDist / max(1, vertBand)
                        chooseHorizontal = horizRatio <= vertRatio
                    } else {
                        chooseHorizontal = inHoriz
                    }

                    let axis: BentoSplitAxisRecord
                    let slot: TileChildSlot
                    if chooseHorizontal {
                        axis = .horizontal
                        slot = distLeft <= distRight ? .first : .second
                    } else {
                        axis = .vertical
                        slot = distTop <= distBottom ? .first : .second
                    }

                    let (firstRect, secondRect, _) = LayoutGeometry.splitRect(
                        pane.frame,
                        axis: LayoutSplitAxis(record: axis),
                        ratio: 0.5
                    )
                    let splitPreview = (slot == .first) ? firstRect : secondRect
                    return TabStackDropResolution(
                        target: .split(targetPaneID: pane.id, axis: axis, slot: slot, ratio: 0.5, zonePercent: 50),
                        highlight: .split,
                        sourcePaneWillClose: false,
                        previewCGFrame: splitPreview,
                        showSwapZone: false,
                        splitZonePercent: splitZonePct
                    )
                }
            }
        }

        return nil
    }
}

/// Errors surfaced by `BentoLayoutSolver` when performing tab, launcher, or structural mutations.
public enum BentoLayoutError: Error, Sendable, Equatable, LocalizedError {
    case structureLocked(presetID: UUID)
    case paneNotFound(UUID)
    case splitNotFound(UUID)
    case windowNotFound(WindowID)
    case invalidTabIndex(Int)
    case cannotRemoveLastPane

    public var errorDescription: String? {
        switch self {
        case let .structureLocked(presetID):
            return "Bento preset \(presetID.uuidString) has locked structure; split/remove/resize mutations are rejected."
        case let .paneNotFound(paneID):
            return "Bento pane \(paneID.uuidString) was not found."
        case let .splitNotFound(splitID):
            return "Bento split \(splitID.uuidString) was not found."
        case let .windowNotFound(windowID):
            return "Window \(windowID.rawValue) was not found in the target Bento pane."
        case let .invalidTabIndex(index):
            return "Tab index \(index) is out of bounds for Bento pane."
        case .cannotRemoveLastPane:
            return "Cannot remove the final remaining pane from a Bento preset."
        }
    }
}

/// Launcher state exposed for empty Bento / Tabbed panes.
public struct EmptyPaneLauncherState: Codable, Sendable, Equatable, Hashable {
    public var isEmpty: Bool
    public var suggestedBundleIDs: [String]
    public var pendingLaunchBundleID: String?

    public init(
        isEmpty: Bool = true,
        suggestedBundleIDs: [String] = [],
        pendingLaunchBundleID: String? = nil
    ) {
        self.isEmpty = isEmpty
        self.suggestedBundleIDs = suggestedBundleIDs
        self.pendingLaunchBundleID = pendingLaunchBundleID
    }
}

/// Mutable runtime tab + launcher state attached to a single `BentoPresetNode.pane`.
public struct BentoPaneRuntimeState: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var title: String?
    public var windowIDs: [WindowID]
    public var activeTabIndex: Int
    public var pinnedBundleIDs: [String]
    public var launcherState: EmptyPaneLauncherState
    /// Most-recently-used stack of `WindowID`s in this pane (most recent at index 0) (#5).
    public var mruWindowIDs: [WindowID]

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case windowIDs
        case activeTabIndex
        case pinnedBundleIDs
        case launcherState
        case mruWindowIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let title = try c.decodeIfPresent(String.self, forKey: .title)
        let windowIDs = try c.decodeIfPresent([WindowID].self, forKey: .windowIDs) ?? []
        let activeTabIndex = try c.decodeIfPresent(Int.self, forKey: .activeTabIndex) ?? 0
        let pinnedBundleIDs = try c.decodeIfPresent([String].self, forKey: .pinnedBundleIDs) ?? []
        let launcherState = try c.decodeIfPresent(EmptyPaneLauncherState.self, forKey: .launcherState)
        let mruWindowIDs = try c.decodeIfPresent([WindowID].self, forKey: .mruWindowIDs) ?? []
        self.init(
            id: id,
            title: title,
            windowIDs: windowIDs,
            activeTabIndex: activeTabIndex,
            pinnedBundleIDs: pinnedBundleIDs,
            launcherState: launcherState,
            mruWindowIDs: mruWindowIDs
        )
    }

    public init(
        id: UUID,
        title: String? = nil,
        windowIDs: [WindowID] = [],
        activeTabIndex: Int = 0,
        pinnedBundleIDs: [String] = [],
        launcherState: EmptyPaneLauncherState? = nil,
        mruWindowIDs: [WindowID] = []
    ) {
        self.id = id
        self.title = title
        var seen = Set<WindowID>()
        let unique = windowIDs.filter { seen.insert($0).inserted }
        self.windowIDs = unique
        self.activeTabIndex = unique.isEmpty ? 0 : min(max(0, activeTabIndex), unique.count - 1)
        self.pinnedBundleIDs = pinnedBundleIDs
        if let launcherState {
            var synced = launcherState
            synced.isEmpty = unique.isEmpty
            self.launcherState = synced
        } else {
            self.launcherState = EmptyPaneLauncherState(
                isEmpty: unique.isEmpty,
                suggestedBundleIDs: pinnedBundleIDs,
                pendingLaunchBundleID: nil
            )
        }
        var mruSeen = Set<WindowID>()
        var normalizedMRU = mruWindowIDs.filter { seen.contains($0) && mruSeen.insert($0).inserted }
        if !unique.isEmpty {
            let activeWID = unique[self.activeTabIndex]
            normalizedMRU.removeAll { $0 == activeWID }
            normalizedMRU.insert(activeWID, at: 0)
            for wid in unique where !normalizedMRU.contains(wid) {
                normalizedMRU.append(wid)
            }
        }
        self.mruWindowIDs = normalizedMRU
    }

    public var activeWindowID: WindowID? {
        guard !windowIDs.isEmpty else { return nil }
        let idx = min(max(0, activeTabIndex), windowIDs.count - 1)
        return windowIDs[idx]
    }

    public var inactiveWindowIDs: [WindowID] {
        guard let active = activeWindowID else { return [] }
        return windowIDs.filter { $0 != active }
    }

    public mutating func recordMRUFocus(_ windowID: WindowID) {
        guard windowIDs.contains(windowID) else { return }
        mruWindowIDs.removeAll { $0 == windowID }
        mruWindowIDs.insert(windowID, at: 0)
    }

    public mutating func normalizeMRU() {
        let validSet = Set(windowIDs)
        var seen = Set<WindowID>()
        mruWindowIDs = mruWindowIDs.filter { validSet.contains($0) && seen.insert($0).inserted }
        if let active = activeWindowID {
            mruWindowIDs.removeAll { $0 == active }
            mruWindowIDs.insert(active, at: 0)
        }
        for wid in windowIDs where !mruWindowIDs.contains(wid) {
            mruWindowIDs.append(wid)
        }
    }

    /// Removes `removed` windows and falls back to the most recently used remaining tab if the active tab left (#5).
    @discardableResult
    public mutating func removeWindowsWithMRUFallback(_ removed: Set<WindowID>) -> Bool {
        guard !removed.isEmpty else { return false }
        let previousActive = activeWindowID
        let oldIndex = activeTabIndex
        let beforeCount = windowIDs.count

        windowIDs.removeAll { removed.contains($0) }
        mruWindowIDs.removeAll { removed.contains($0) }
        guard windowIDs.count != beforeCount else { return false }

        if windowIDs.isEmpty {
            activeTabIndex = 0
        } else if let previousActive, removed.contains(previousActive) {
            if let mruCandidate = mruWindowIDs.first(where: { windowIDs.contains($0) }),
               let mruIndex = windowIDs.firstIndex(of: mruCandidate) {
                activeTabIndex = mruIndex
            } else {
                activeTabIndex = min(max(0, oldIndex), windowIDs.count - 1)
            }
        } else if let previousActive, let preservedIdx = windowIDs.firstIndex(of: previousActive) {
            activeTabIndex = preservedIdx
        } else {
            activeTabIndex = min(max(0, activeTabIndex), windowIDs.count - 1)
        }
        syncLauncherState()
        return true
    }

    public mutating func syncLauncherState() {
        launcherState.isEmpty = windowIDs.isEmpty
        if launcherState.suggestedBundleIDs.isEmpty && !pinnedBundleIDs.isEmpty {
            launcherState.suggestedBundleIDs = pinnedBundleIDs
        }
        if windowIDs.isEmpty {
            activeTabIndex = 0
            mruWindowIDs.removeAll()
        } else {
            activeTabIndex = min(max(0, activeTabIndex), windowIDs.count - 1)
            normalizeMRU()
        }
    }
}

/// Interactive split divider handle solved from a `BentoPresetNode.split`.
public struct BentoSplitHandle: Identifiable, Sendable, Equatable {
    public var id: UUID { splitID }
    public let splitID: UUID
    public let axis: BentoSplitAxisRecord
    public let ratio: Double
    public let containerFrame: CGRect
    public let dividerFrame: CGRect
    public let firstFrame: CGRect
    public let secondFrame: CGRect
    public let isLocked: Bool

    public init(
        splitID: UUID,
        axis: BentoSplitAxisRecord,
        ratio: Double,
        containerFrame: CGRect,
        dividerFrame: CGRect,
        firstFrame: CGRect,
        secondFrame: CGRect,
        isLocked: Bool
    ) {
        self.splitID = splitID
        self.axis = axis
        self.ratio = ratio
        self.containerFrame = containerFrame
        self.dividerFrame = dividerFrame
        self.firstFrame = firstFrame
        self.secondFrame = secondFrame
        self.isLocked = isLocked
    }
}

/// Solved CG/AX geometry for a single pane and its active/inactive tabs.
public struct BentoSolvedPane: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let frame: CGRect
    public let tabBarFrame: CGRect
    public let contentFrame: CGRect
    public let runtime: BentoPaneRuntimeState
    public let activeWindowID: WindowID?
    public let inactiveWindowIDs: [WindowID]

    public init(
        id: UUID,
        frame: CGRect,
        tabBarFrame: CGRect,
        contentFrame: CGRect,
        runtime: BentoPaneRuntimeState,
        activeWindowID: WindowID?,
        inactiveWindowIDs: [WindowID]
    ) {
        self.id = id
        self.frame = frame
        self.tabBarFrame = tabBarFrame
        self.contentFrame = contentFrame
        self.runtime = runtime
        self.activeWindowID = activeWindowID
        self.inactiveWindowIDs = inactiveWindowIDs
    }

    /// Shrinks this solved pane's overlay geometry (`frame`, `tabBarFrame`, `contentFrame`)
    /// to hug `actualFrame` when the active application enforces a maximum window size smaller
    /// than the preset pane's `contentFrame`. Never expands beyond the preset geometry and
    /// ignores tiny or non-intersecting (e.g. corner-parked) window frames.
    public func adaptedForConstrainedWindow(
        _ actualFrame: CGRect,
        placement: BentoTabBarPlacement,
        reserveTabBarSpace: Bool,
        tolerance: CGFloat = 4.0
    ) -> BentoSolvedPane {
        guard actualFrame.width >= 60.0,
              actualFrame.height >= 40.0,
              contentFrame.width > 0,
              contentFrame.height > 0,
              actualFrame.intersects(frame) else {
            return self
        }

        let shrinkW = actualFrame.width < contentFrame.width - tolerance
        let shrinkH = actualFrame.height < contentFrame.height - tolerance
        guard shrinkW || shrinkH else {
            return self
        }

        let adaptedW = shrinkW ? min(actualFrame.width, contentFrame.width) : contentFrame.width
        let adaptedH = shrinkH ? min(actualFrame.height, contentFrame.height) : contentFrame.height
        let adaptedX = shrinkW
            ? min(max(actualFrame.minX, contentFrame.minX), max(contentFrame.minX, contentFrame.maxX - adaptedW))
            : contentFrame.minX
        let adaptedY = shrinkH
            ? min(max(actualFrame.minY, contentFrame.minY), max(contentFrame.minY, contentFrame.maxY - adaptedH))
            : contentFrame.minY
        let adaptedContent = CGRect(x: adaptedX, y: adaptedY, width: adaptedW, height: adaptedH)

        if tabBarFrame.isEmpty || tabBarFrame.width <= 0 || tabBarFrame.height <= 0 {
            return BentoSolvedPane(
                id: id,
                frame: adaptedContent,
                tabBarFrame: .zero,
                contentFrame: adaptedContent,
                runtime: runtime,
                activeWindowID: activeWindowID,
                inactiveWindowIDs: inactiveWindowIDs
            )
        }

        let adaptedTabBar: CGRect
        switch placement {
        case .top:
            let barH = tabBarFrame.height
            let barY: CGFloat
            if reserveTabBarSpace {
                let gap = max(0, contentFrame.minY - tabBarFrame.maxY)
                barY = max(frame.minY, adaptedContent.minY - gap - barH)
            } else {
                barY = adaptedContent.minY
            }
            adaptedTabBar = CGRect(x: adaptedContent.minX, y: barY, width: adaptedContent.width, height: barH)
        case .bottom:
            let barH = tabBarFrame.height
            let barY: CGFloat
            if reserveTabBarSpace {
                let gap = max(0, tabBarFrame.minY - contentFrame.maxY)
                barY = min(frame.maxY - barH, adaptedContent.maxY + gap)
            } else {
                barY = max(adaptedContent.minY, adaptedContent.maxY - barH)
            }
            adaptedTabBar = CGRect(x: adaptedContent.minX, y: barY, width: adaptedContent.width, height: barH)
        case .left:
            let barW = tabBarFrame.width
            let barX: CGFloat
            if reserveTabBarSpace {
                let gap = max(0, contentFrame.minX - tabBarFrame.maxX)
                barX = max(frame.minX, adaptedContent.minX - gap - barW)
            } else {
                barX = adaptedContent.minX
            }
            adaptedTabBar = CGRect(x: barX, y: adaptedContent.minY, width: barW, height: adaptedContent.height)
        case .right:
            let barW = tabBarFrame.width
            let barX: CGFloat
            if reserveTabBarSpace {
                let gap = max(0, tabBarFrame.minX - contentFrame.maxX)
                barX = min(frame.maxX - barW, adaptedContent.maxX + gap)
            } else {
                barX = max(adaptedContent.minX, adaptedContent.maxX - barW)
            }
            adaptedTabBar = CGRect(x: barX, y: adaptedContent.minY, width: barW, height: adaptedContent.height)
        }

        return BentoSolvedPane(
            id: id,
            frame: adaptedContent.union(adaptedTabBar),
            tabBarFrame: adaptedTabBar,
            contentFrame: adaptedContent,
            runtime: runtime,
            activeWindowID: activeWindowID,
            inactiveWindowIDs: inactiveWindowIDs
        )
    }
}

/// Complete solved Bento/Tabbed layout output ready for `TileAnimator` / `WindowFrameApplying` and `PresetPaneTabOverlay`.
public struct BentoSolvedLayout: Sendable, Equatable {
    public let presetID: UUID
    public let isLockedStructure: Bool
    public let panes: [BentoSolvedPane]
    public let splitHandles: [BentoSplitHandle]
    public let windowMutations: [WindowFrameMutation]

    public init(
        presetID: UUID,
        isLockedStructure: Bool,
        panes: [BentoSolvedPane],
        splitHandles: [BentoSplitHandle],
        windowMutations: [WindowFrameMutation]
    ) {
        self.presetID = presetID
        self.isLockedStructure = isLockedStructure
        self.panes = panes
        self.splitHandles = splitHandles
        self.windowMutations = windowMutations
    }

    public func pane(id: UUID) -> BentoSolvedPane? {
        panes.first(where: { $0.id == id })
    }
}

/// Interaction modes when dragging/dropping a window or tab onto a Bento layout.
public enum BentoDropInteraction: Sendable, Equatable {
    case mergeTab(activate: Bool = true)
    case optionSwap(swapAllTabs: Bool = false)
    case tearOffToFloat(frame: CGRect)
    case splitPane(axis: BentoSplitAxisRecord, slot: TileChildSlot, ratio: Double = 0.5)
}

/// Outcome returned by `BentoLayoutSolver.dropWindow(...)`.
public enum BentoDropOutcome: Sendable, Equatable {
    case mergedIntoPane(targetPaneID: UUID, windowID: WindowID)
    case swappedPanes(sourcePaneID: UUID, targetPaneID: UUID)
    case tornOffToFloat(windowID: WindowID, frame: CGRect, sourcePaneID: UUID)
    case splitCreatedPane(newPaneID: UUID, targetPaneID: UUID, windowID: WindowID)
}

/// Pure solver & state coordinator for Bento / Tabbed layouts:
/// - Resolves CG/AX pane rectangles, tab-bar regions, and split handles
/// - Handles drag tear-off, tab merge, Option-swap, tab cycling, and empty-pane App launching
/// - Strictly rejects structural mutations (`splitPane`, `removePane`, `resizeSplit`) when `isLockedStructure == true`
public struct BentoLayoutSolver: Sendable, Equatable {
    public let defaultTabBarHeight: CGFloat
    public let defaultDividerHitThickness: CGFloat

    public init(
        defaultTabBarHeight: CGFloat = 28.0,
        defaultDividerHitThickness: CGFloat = 10.0
    ) {
        self.defaultTabBarHeight = max(0, defaultTabBarHeight)
        self.defaultDividerHitThickness = max(4.0, defaultDividerHitThickness)
    }

    /// Initializes clean `BentoPaneRuntimeState` entries for every leaf pane in `preset`.
    public func initialPaneStates(for preset: BentoPreset) -> [UUID: BentoPaneRuntimeState] {
        var states: [UUID: BentoPaneRuntimeState] = [:]
        for descriptor in preset.rootNode.allPaneDescriptors() {
            states[descriptor.id] = BentoPaneRuntimeState(
                id: descriptor.id,
                title: descriptor.title,
                windowIDs: [],
                activeTabIndex: descriptor.activeTabIndex,
                pinnedBundleIDs: descriptor.pinnedBundleIDs
            )
        }
        return states
    }

    /// Selects the pane ID in `preset` that sits on the side a window enters when crossing displays in `direction`
    /// (e.g., moving `.right` enters the destination display's left-most pane; `.left` enters its right-most pane).
    public func facingPaneID(
        in preset: BentoPreset,
        crossingDirection direction: SnapEdgeDirection
    ) -> UUID? {
        let solved = solve(
            preset: preset,
            in: CGRect(x: 0, y: 0, width: 1000, height: 1000),
            gap: 0,
            paneStates: [:]
        )
        return Self.facingPaneID(in: solved.panes, crossingDirection: direction)
    }

    /// Selects the pane ID from pre-solved panes on the entering side for `direction`.
    public static func facingPaneID(
        in panes: [BentoSolvedPane],
        crossingDirection direction: SnapEdgeDirection
    ) -> UUID? {
        guard !panes.isEmpty else { return nil }
        switch direction {
        case .right:
            // Entering from left edge -> smallest minX, tie-break top-most/middle.
            return panes.min { lhs, rhs in
                if abs(lhs.frame.minX - rhs.frame.minX) > 1.0 {
                    return lhs.frame.minX < rhs.frame.minX
                }
                return lhs.frame.midY < rhs.frame.midY
            }?.id
        case .left:
            // Entering from right edge -> largest maxX.
            return panes.max { lhs, rhs in
                if abs(lhs.frame.maxX - rhs.frame.maxX) > 1.0 {
                    return lhs.frame.maxX < rhs.frame.maxX
                }
                return lhs.frame.midY > rhs.frame.midY
            }?.id
        case .bottom:
            // Entering from top edge -> smallest minY.
            return panes.min { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 1.0 {
                    return lhs.frame.minY < rhs.frame.minY
                }
                return lhs.frame.midX < rhs.frame.midX
            }?.id
        case .top:
            // Entering from bottom edge -> largest maxY.
            return panes.max { lhs, rhs in
                if abs(lhs.frame.maxY - rhs.frame.maxY) > 1.0 {
                    return lhs.frame.maxY < rhs.frame.maxY
                }
                return lhs.frame.midX > rhs.frame.midX
            }?.id
        }
    }

    /// Solves CG/AX pane rects, split handles, and `WindowFrameMutation`s for `preset` inside `safeArea`.
    public static func resolvedCanvasRect(for preset: BentoPreset, in safeArea: CGRect) -> CGRect {
        let norm = BentoPreset.clampCanvasBounds(preset.canvasBounds)
        return CGRect(
            x: safeArea.minX + safeArea.width * CGFloat(norm.x),
            y: safeArea.minY + safeArea.height * CGFloat(norm.y),
            width: safeArea.width * CGFloat(norm.width),
            height: safeArea.height * CGFloat(norm.height)
        ).integral
    }

    public func solve(
        preset: BentoPreset,
        in safeArea: CGRect,
        gap: CGFloat = 0,
        paneStates: [UUID: BentoPaneRuntimeState],
        tabBarHeight: CGFloat? = nil,
        reserveTabBarSpace: Bool = true,
        tabBarConfig: BentoTabBarLayoutConfig? = nil
    ) -> BentoSolvedLayout {
        let canvasRect = Self.resolvedCanvasRect(for: preset, in: safeArea)
        guard canvasRect.width > 0 && canvasRect.height > 0 else {
            return BentoSolvedLayout(
                presetID: preset.id,
                isLockedStructure: preset.isLockedStructure,
                panes: [],
                splitHandles: [],
                windowMutations: []
            )
        }

        let resolvedConfig = tabBarConfig ?? BentoTabBarLayoutConfig(
            placement: .top,
            displayMode: .iconAndTitle,
            tabBarHeight: max(0, tabBarHeight ?? defaultTabBarHeight),
            reserveTabBarSpace: reserveTabBarSpace,
            autoHideTabBar: false
        )
        let safeGap = max(0, gap)
        var solvedPanes: [BentoSolvedPane] = []
        var handles: [BentoSplitHandle] = []
        var mutations: [WindowFrameMutation] = []

        solveNode(
            preset.rootNode,
            in: canvasRect,
            gap: safeGap,
            isLocked: preset.isLockedStructure,
            paneStates: paneStates,
            tabBarConfig: resolvedConfig,
            panes: &solvedPanes,
            handles: &handles,
            mutations: &mutations
        )

        return BentoSolvedLayout(
            presetID: preset.id,
            isLockedStructure: preset.isLockedStructure,
            panes: solvedPanes,
            splitHandles: handles,
            windowMutations: mutations
        )
    }

    // MARK: - Drag Tear-Off, Merge Tab, Option-Swap & Structural Drops

    /// Unified drop handler enforcing `isLockedStructure` for topological changes while permitting
    /// tear-off, tab merging, and Option-swap even on locked presets.
    @discardableResult
    public func dropWindow(
        _ windowID: WindowID,
        fromPane sourcePaneID: UUID?,
        ontoPane targetPaneID: UUID?,
        interaction: BentoDropInteraction,
        preset: inout BentoPreset,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws -> BentoDropOutcome {
        switch interaction {
        case let .mergeTab(activate):
            guard let targetPaneID else {
                throw BentoLayoutError.paneNotFound(UUID())
            }
            try mergeTab(
                windowID,
                fromPane: sourcePaneID,
                intoPane: targetPaneID,
                activate: activate,
                preset: preset,
                paneStates: &paneStates
            )
            return .mergedIntoPane(targetPaneID: targetPaneID, windowID: windowID)

        case let .optionSwap(swapAllTabs):
            guard let sourcePaneID else {
                throw BentoLayoutError.paneNotFound(UUID())
            }
            guard let targetPaneID else {
                throw BentoLayoutError.paneNotFound(UUID())
            }
            try optionSwap(
                paneA: sourcePaneID,
                paneB: targetPaneID,
                swapAllTabs: swapAllTabs,
                preset: preset,
                paneStates: &paneStates
            )
            return .swappedPanes(sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)

        case let .tearOffToFloat(floatFrame):
            let resolvedSource: UUID
            if let sourcePaneID {
                resolvedSource = sourcePaneID
            } else if let found = paneStates.values.first(where: { $0.windowIDs.contains(windowID) })?.id {
                resolvedSource = found
            } else {
                throw BentoLayoutError.windowNotFound(windowID)
            }
            _ = try tearOffToFloat(
                windowID,
                fromPane: resolvedSource,
                floatFrame: floatFrame,
                paneStates: &paneStates
            )
            return .tornOffToFloat(windowID: windowID, frame: floatFrame, sourcePaneID: resolvedSource)

        case let .splitPane(axis, slot, ratio):
            guard !preset.isLockedStructure else {
                throw BentoLayoutError.structureLocked(presetID: preset.id)
            }
            guard let targetPaneID else {
                throw BentoLayoutError.paneNotFound(UUID())
            }
            let newPaneID = try splitPane(
                targetPaneID: targetPaneID,
                axis: axis,
                slot: slot,
                ratio: ratio,
                in: &preset,
                paneStates: &paneStates
            )
            try mergeTab(
                windowID,
                fromPane: sourcePaneID,
                intoPane: newPaneID,
                activate: true,
                preset: preset,
                paneStates: &paneStates
            )
            return .splitCreatedPane(newPaneID: newPaneID, targetPaneID: targetPaneID, windowID: windowID)
        }
    }

    /// Detaches `windowID` from `sourcePaneID` into a floating frame (valid even when structure is locked).
    public func tearOffToFloat(
        _ windowID: WindowID,
        fromPane sourcePaneID: UUID,
        floatFrame: CGRect,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws -> WindowFrameMutation {
        guard var sourceState = paneStates[sourcePaneID] else {
            throw BentoLayoutError.paneNotFound(sourcePaneID)
        }
        guard sourceState.windowIDs.contains(windowID) else {
            throw BentoLayoutError.windowNotFound(windowID)
        }
        sourceState.removeWindowsWithMRUFallback([windowID])
        paneStates[sourcePaneID] = sourceState

        return WindowFrameMutation(windowID: windowID, frame: floatFrame, animated: false)
    }

    /// Moves/merges `windowID` into `targetPaneID` as a tab (valid even when structure is locked).
    public func mergeTab(
        _ windowID: WindowID,
        fromPane sourcePaneID: UUID?,
        intoPane targetPaneID: UUID,
        activate: Bool = true,
        preset: BentoPreset? = nil,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        if let preset, !preset.rootNode.containsPane(id: targetPaneID) {
            throw BentoLayoutError.paneNotFound(targetPaneID)
        }

        // Ensure `targetPaneID` exists in `paneStates` (synthesize if preset holds it).
        if paneStates[targetPaneID] == nil {
            if let descriptor = preset?.rootNode.allPaneDescriptors().first(where: { $0.id == targetPaneID }) {
                paneStates[targetPaneID] = BentoPaneRuntimeState(
                    id: descriptor.id,
                    title: descriptor.title,
                    pinnedBundleIDs: descriptor.pinnedBundleIDs
                )
            } else {
                throw BentoLayoutError.paneNotFound(targetPaneID)
            }
        }

        // Remove from explicit sourcePaneID or any other pane containing `windowID`.
        let effectiveSourceID = sourcePaneID ?? paneStates.values.first(where: { $0.windowIDs.contains(windowID) })?.id
        if let effectiveSourceID, effectiveSourceID != targetPaneID, var sourceState = paneStates[effectiveSourceID] {
            if sourceState.removeWindowsWithMRUFallback([windowID]) {
                paneStates[effectiveSourceID] = sourceState
            }
        }

        var targetState = paneStates[targetPaneID]!
        if let existingIdx = targetState.windowIDs.firstIndex(of: windowID) {
            if activate {
                targetState.activeTabIndex = existingIdx
                targetState.recordMRUFocus(windowID)
            }
        } else {
            targetState.windowIDs.append(windowID)
            if activate || targetState.windowIDs.count == 1 {
                targetState.activeTabIndex = targetState.windowIDs.count - 1
                targetState.recordMRUFocus(windowID)
            }
        }
        targetState.syncLauncherState()
        paneStates[targetPaneID] = targetState
    }

    /// Performs an Option-drag swap between `paneA` and `paneB` without changing tree structure
    /// (valid even when `isLockedStructure == true`).
    public func optionSwap(
        paneA: UUID,
        paneB: UUID,
        swapAllTabs: Bool = false,
        preset: BentoPreset? = nil,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        guard paneA != paneB else { return }
        if let preset {
            guard preset.rootNode.containsPane(id: paneA) else { throw BentoLayoutError.paneNotFound(paneA) }
            guard preset.rootNode.containsPane(id: paneB) else { throw BentoLayoutError.paneNotFound(paneB) }
        }
        guard var stateA = paneStates[paneA] else { throw BentoLayoutError.paneNotFound(paneA) }
        guard var stateB = paneStates[paneB] else { throw BentoLayoutError.paneNotFound(paneB) }

        if swapAllTabs {
            let tempWindows = stateA.windowIDs
            let tempIndex = stateA.activeTabIndex
            let tempMRU = stateA.mruWindowIDs
            stateA.windowIDs = stateB.windowIDs
            stateA.activeTabIndex = stateB.activeTabIndex
            stateA.mruWindowIDs = stateB.mruWindowIDs
            stateB.windowIDs = tempWindows
            stateB.activeTabIndex = tempIndex
            stateB.mruWindowIDs = tempMRU
        } else {
            let activeA = stateA.activeWindowID
            let activeB = stateB.activeWindowID
            let idxA = min(max(0, stateA.activeTabIndex), max(0, stateA.windowIDs.count - 1))
            let idxB = min(max(0, stateB.activeTabIndex), max(0, stateB.windowIDs.count - 1))

            switch (activeA, activeB) {
            case let (.some(winA), .some(winB)):
                stateA.windowIDs[idxA] = winB
                stateA.recordMRUFocus(winB)
                stateB.windowIDs[idxB] = winA
                stateB.recordMRUFocus(winA)
            case let (.some(winA), .none):
                stateA.removeWindowsWithMRUFallback([winA])
                stateB.windowIDs.append(winA)
                stateB.activeTabIndex = stateB.windowIDs.count - 1
                stateB.recordMRUFocus(winA)
            case let (.none, .some(winB)):
                stateB.removeWindowsWithMRUFallback([winB])
                stateA.windowIDs.append(winB)
                stateA.activeTabIndex = stateA.windowIDs.count - 1
                stateA.recordMRUFocus(winB)
            case (.none, .none):
                break
            }
        }

        stateA.syncLauncherState()
        stateB.syncLauncherState()
        paneStates[paneA] = stateA
        paneStates[paneB] = stateB
    }

    // MARK: - Locked-Structure Protected Topological Operations

    /// Splits `targetPaneID` into two panes. Strictly throws `BentoLayoutError.structureLocked`
    /// when `preset.isLockedStructure == true`.
    @discardableResult
    public func splitPane(
        targetPaneID: UUID,
        axis: BentoSplitAxisRecord,
        slot: TileChildSlot = .second,
        ratio: Double = 0.5,
        newPaneTitle: String? = nil,
        pinnedBundleIDs: [String] = [],
        in preset: inout BentoPreset,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws -> UUID {
        guard !preset.isLockedStructure else {
            throw BentoLayoutError.structureLocked(presetID: preset.id)
        }
        guard preset.rootNode.containsPane(id: targetPaneID) else {
            throw BentoLayoutError.paneNotFound(targetPaneID)
        }

        let newPaneID = UUID()
        let newPane = BentoPresetNode.pane(
            id: newPaneID,
            title: newPaneTitle,
            pinnedBundleIDs: pinnedBundleIDs,
            activeTabIndex: 0
        )
        preset.rootNode = insertPane(
            newPane,
            splittingPaneID: targetPaneID,
            axis: axis,
            slot: slot,
            ratio: BentoPresetNode.clampRatio(ratio),
            in: preset.rootNode
        )
        paneStates[newPaneID] = BentoPaneRuntimeState(
            id: newPaneID,
            title: newPaneTitle,
            windowIDs: [],
            activeTabIndex: 0,
            pinnedBundleIDs: pinnedBundleIDs
        )
        return newPaneID
    }

    /// Removes `paneID` from `preset`. Strictly throws `BentoLayoutError.structureLocked`
    /// when `preset.isLockedStructure == true`.
    public func removePane(
        _ paneID: UUID,
        from preset: inout BentoPreset,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        guard !preset.isLockedStructure else {
            throw BentoLayoutError.structureLocked(presetID: preset.id)
        }
        guard preset.rootNode.containsPane(id: paneID) else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        guard preset.rootNode.paneCount > 1 else {
            throw BentoLayoutError.cannotRemoveLastPane
        }
        if let updated = removePaneNode(paneID, in: preset.rootNode) {
            preset.rootNode = updated
        }
        paneStates.removeValue(forKey: paneID)
    }

    /// Resizes `splitID` inside `preset`. Strictly throws `BentoLayoutError.structureLocked`
    /// when `preset.isLockedStructure == true`. Non-finite `newRatio` falls back to `0.5`.
    @discardableResult
    public func resizeSplit(
        splitID: UUID,
        newRatio: Double,
        in preset: inout BentoPreset
    ) throws -> Double {
        guard !preset.isLockedStructure else {
            throw BentoLayoutError.structureLocked(presetID: preset.id)
        }
        let clamped = BentoPresetNode.clampRatio(newRatio)
        var didUpdate = false
        preset.rootNode = updateSplitRatio(splitID: splitID, newRatio: clamped, in: preset.rootNode, didUpdate: &didUpdate)
        guard didUpdate else {
            throw BentoLayoutError.splitNotFound(splitID)
        }
        return clamped
    }

    /// Reorganizes all existing leaf panes of `preset` into a balanced equal-sized grid preserving pane IDs and metadata (#4).
    public func reflowAsGrid(in preset: inout BentoPreset) throws {
        guard !preset.isLockedStructure else {
            throw BentoLayoutError.structureLocked(presetID: preset.id)
        }
        let descriptors = preset.rootNode.allPaneDescriptors()
        guard descriptors.count > 1 else { return }

        let colCount = Int(ceil(sqrt(Double(descriptors.count))))
        var rows: [[BentoPresetNode]] = []
        var idx = 0
        while idx < descriptors.count {
            let end = min(idx + colCount, descriptors.count)
            let rowLeaves = descriptors[idx..<end].map { desc in
                BentoPresetNode.pane(
                    id: desc.id,
                    title: desc.title,
                    pinnedBundleIDs: desc.pinnedBundleIDs,
                    activeTabIndex: desc.activeTabIndex
                )
            }
            rows.append(rowLeaves)
            idx = end
        }

        let rowNodes: [BentoPresetNode] = rows.compactMap { rowLeaves in
            Self.buildBalancedSplitTree(nodes: rowLeaves, axis: .horizontal)
        }
        if let balancedRoot = Self.buildBalancedSplitTree(nodes: rowNodes, axis: .vertical) {
            preset.rootNode = balancedRoot
        }
    }

    private static func buildBalancedSplitTree(
        nodes: [BentoPresetNode],
        axis: BentoSplitAxisRecord
    ) -> BentoPresetNode? {
        guard !nodes.isEmpty else { return nil }
        if nodes.count == 1 {
            return nodes[0]
        }
        let mid = nodes.count / 2
        let firstNodes = Array(nodes[..<mid])
        let secondNodes = Array(nodes[mid...])
        guard let first = buildBalancedSplitTree(nodes: firstNodes, axis: axis),
              let second = buildBalancedSplitTree(nodes: secondNodes, axis: axis) else {
            return nodes.first
        }
        let ratio = BentoPresetNode.clampRatio(Double(firstNodes.count) / Double(nodes.count))
        return .split(id: UUID(), axis: axis, ratio: ratio, first: first, second: second)
    }

    // MARK: - Tab Selection & Empty-Pane App Launcher

    public func selectTab(
        index: Int,
        inPane paneID: UUID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        guard var state = paneStates[paneID] else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        guard index >= 0 && index < state.windowIDs.count else {
            throw BentoLayoutError.invalidTabIndex(index)
        }
        state.activeTabIndex = index
        state.recordMRUFocus(state.windowIDs[index])
        state.syncLauncherState()
        paneStates[paneID] = state
    }

    /// Reorders `windowID` within `paneID` to `toIndex` and focuses the moved tab.
    public func reorderTab(
        _ windowID: WindowID,
        toIndex: Int,
        inPane paneID: UUID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        guard var state = paneStates[paneID] else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        guard let sourceIndex = state.windowIDs.firstIndex(of: windowID) else {
            throw BentoLayoutError.windowNotFound(windowID)
        }
        guard !state.windowIDs.isEmpty else { return }
        state.windowIDs.remove(at: sourceIndex)
        let boundedIndex = min(max(0, toIndex), state.windowIDs.count)
        state.windowIDs.insert(windowID, at: boundedIndex)
        state.activeTabIndex = boundedIndex
        state.recordMRUFocus(windowID)
        state.syncLauncherState()
        paneStates[paneID] = state
    }

    /// Reorders one or more selected tabs (`windowIDs`) within `paneID` as a contiguous block,
    /// preserving their original relative order in the strip, and focuses `leadWindowID`.
    public func reorderTabs(
        _ windowIDs: [WindowID],
        leadWindowID: WindowID? = nil,
        toIndex: Int,
        inPane paneID: UUID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws {
        guard var state = paneStates[paneID] else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        let requestedSet = Set(windowIDs)
        let moving = state.windowIDs.filter { requestedSet.contains($0) }
        guard !moving.isEmpty else {
            throw BentoLayoutError.windowNotFound(leadWindowID ?? windowIDs.first ?? WindowID(0))
        }
        if moving.count == 1 {
            try reorderTab(moving[0], toIndex: toIndex, inPane: paneID, paneStates: &paneStates)
            return
        }
        let movingSet = Set(moving)
        let effectiveLead = leadWindowID.flatMap { movingSet.contains($0) ? $0 : nil } ?? moving[0]
        let leadSourceIndex = state.windowIDs.firstIndex(of: effectiveLead) ?? 0
        let clampedTarget = min(max(0, toIndex), max(0, state.windowIDs.count - 1))
        let movingLeft = clampedTarget < leadSourceIndex

        var remaining: [WindowID] = []
        remaining.reserveCapacity(state.windowIDs.count - moving.count)
        var insertionIndex = 0
        for (idx, wid) in state.windowIDs.enumerated() where !movingSet.contains(wid) {
            if movingLeft ? (idx < clampedTarget) : (idx <= clampedTarget) {
                insertionIndex += 1
            }
            remaining.append(wid)
        }
        let boundedInsertion = min(max(0, insertionIndex), remaining.count)
        remaining.insert(contentsOf: moving, at: boundedInsertion)
        state.windowIDs = remaining
        if let leadNewIndex = remaining.firstIndex(of: effectiveLead) {
            state.activeTabIndex = leadNewIndex
        } else {
            state.activeTabIndex = min(max(0, boundedInsertion), max(0, remaining.count - 1))
        }
        state.recordMRUFocus(effectiveLead)
        state.syncLauncherState()
        paneStates[paneID] = state
    }

    @discardableResult
    public func cycleTab(
        next: Bool,
        inPane paneID: UUID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws -> WindowID? {
        guard var state = paneStates[paneID] else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        guard !state.windowIDs.isEmpty else {
            return nil
        }
        let count = state.windowIDs.count
        let current = min(max(0, state.activeTabIndex), count - 1)
        state.activeTabIndex = next ? (current + 1) % count : (current - 1 + count) % count
        if let active = state.activeWindowID {
            state.recordMRUFocus(active)
        }
        state.syncLauncherState()
        paneStates[paneID] = state
        return state.activeWindowID
    }

    /// Marks `bundleID` as pending launch inside an empty Bento pane so the newly opened window
    /// routes directly into `paneID`.
    public func launchAppInEmptyPane(
        bundleID: String,
        paneID: UUID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) throws -> EmptyPaneLauncherState {
        guard var state = paneStates[paneID] else {
            throw BentoLayoutError.paneNotFound(paneID)
        }
        state.launcherState.pendingLaunchBundleID = bundleID
        if !state.launcherState.suggestedBundleIDs.contains(bundleID) {
            state.launcherState.suggestedBundleIDs.append(bundleID)
        }
        state.syncLauncherState()
        paneStates[paneID] = state
        return state.launcherState
    }

    /// Claims a pending empty-pane launch target when a new window matching `bundleID` appears.
    @discardableResult
    public func consumePendingLaunch(
        forBundleID bundleID: String,
        windowID: WindowID,
        paneStates: inout [UUID: BentoPaneRuntimeState]
    ) -> UUID? {
        let normalized = bundleID.lowercased()
        let orderedIDs = paneStates.keys.sorted { $0.uuidString < $1.uuidString }
        for paneID in orderedIDs {
            guard var state = paneStates[paneID],
                  let pending = state.launcherState.pendingLaunchBundleID,
                  pending.lowercased() == normalized else {
                continue
            }
            state.launcherState.pendingLaunchBundleID = nil
            if !state.windowIDs.contains(windowID) {
                state.windowIDs.append(windowID)
                state.activeTabIndex = state.windowIDs.count - 1
            }
            state.recordMRUFocus(windowID)
            state.syncLauncherState()
            paneStates[paneID] = state
            return paneID
        }
        return nil
    }

    /// Reconciles live `eligibleWindows` into `preset` panes (pruning closed windows with MRU fallback
    /// and routing new windows via pending launch -> pinned bundleID -> configured placement rule).
    public func reconcileWindows(
        _ eligibleWindows: [(windowID: WindowID, bundleID: String?)],
        preset: BentoPreset,
        paneStates: inout [UUID: BentoPaneRuntimeState],
        retainedWindowIDs: Set<WindowID>? = nil
    ) {
        var mutablePreset = preset
        reconcileWindows(
            eligibleWindows,
            preset: &mutablePreset,
            paneStates: &paneStates,
            retainedWindowIDs: retainedWindowIDs,
            activePaneID: nil,
            newWindowPlacement: .automatic,
            adjacentDirection: .right,
            solvedPaneFrames: [:]
        )
    }

    /// Extended reconcile supporting New Window Placement (`automatic`, `activePane`, `adjacentPane`, `ownPane`) (#11).
    public func reconcileWindows(
        _ eligibleWindows: [(windowID: WindowID, bundleID: String?)],
        preset: inout BentoPreset,
        paneStates: inout [UUID: BentoPaneRuntimeState],
        retainedWindowIDs: Set<WindowID>? = nil,
        activePaneID: UUID? = nil,
        newWindowPlacement: TabStackNewWindowPlacement = .automatic,
        adjacentDirection: TabStackAdjacentDirection = .right,
        solvedPaneFrames: [UUID: CGRect] = [:]
    ) {
        for descriptor in preset.rootNode.allPaneDescriptors() where paneStates[descriptor.id] == nil {
            paneStates[descriptor.id] = BentoPaneRuntimeState(
                id: descriptor.id,
                title: descriptor.title,
                pinnedBundleIDs: descriptor.pinnedBundleIDs
            )
        }

        let keepWindowSet = retainedWindowIDs ?? Set(eligibleWindows.map(\.windowID))
        for paneID in preset.rootNode.allPaneIDs {
            guard var state = paneStates[paneID] else { continue }
            let removed = Set(state.windowIDs.filter { !keepWindowSet.contains($0) })
            if !removed.isEmpty {
                state.removeWindowsWithMRUFallback(removed)
                paneStates[paneID] = state
            }
        }

        var currentSolvedFrames = solvedPaneFrames
        if currentSolvedFrames.isEmpty && newWindowPlacement == .adjacentPane {
            let preview = solve(
                preset: preset,
                in: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                gap: 0,
                paneStates: paneStates
            )
            currentSolvedFrames = Dictionary(uniqueKeysWithValues: preview.panes.map { ($0.id, $0.frame) })
        }

        var assignedWindows = Set(preset.rootNode.allPaneIDs.flatMap { paneStates[$0]?.windowIDs ?? [] })
        let hadExistingPaneAssignments = !assignedWindows.isEmpty
        for item in eligibleWindows {
            guard assignedWindows.insert(item.windowID).inserted else {
                continue
            }
            if let bundleID = item.bundleID,
               consumePendingLaunch(forBundleID: bundleID, windowID: item.windowID, paneStates: &paneStates) != nil {
                continue
            }

            let paneOrder = preset.rootNode.allPaneIDs
            if let bundleID = item.bundleID?.lowercased(),
               let pinnedPaneID = paneOrder.first(where: { pid in
                   paneStates[pid]?.pinnedBundleIDs.contains(where: { $0.lowercased() == bundleID }) == true
               }) {
                try? mergeTab(item.windowID, fromPane: nil, intoPane: pinnedPaneID, activate: true, preset: preset, paneStates: &paneStates)
                continue
            }

            let targetPaneID: UUID?
            let resolvedActiveOrFirst = (activePaneID.flatMap { paneOrder.contains($0) ? $0 : nil }) ?? paneOrder.first
            switch newWindowPlacement {
            case .keepFloating:
                targetPaneID = nil
            case .automatic:
                if !hadExistingPaneAssignments,
                   let emptyPane = paneOrder.first(where: { (paneStates[$0]?.windowIDs.isEmpty ?? true) }) {
                    targetPaneID = emptyPane
                } else {
                    targetPaneID = resolvedActiveOrFirst
                }
            case .activePane:
                targetPaneID = resolvedActiveOrFirst
            case .adjacentPane:
                if let anchorID = resolvedActiveOrFirst,
                   let neighbor = Self.findAdjacentPane(
                       from: anchorID,
                       direction: adjacentDirection,
                       paneOrder: paneOrder,
                       paneFrames: currentSolvedFrames
                   ) {
                    targetPaneID = neighbor
                } else {
                    targetPaneID = resolvedActiveOrFirst
                }
            case .ownPane:
                if let emptyPane = paneOrder.first(where: { (paneStates[$0]?.windowIDs.isEmpty ?? true) }) {
                    targetPaneID = emptyPane
                } else if !preset.isLockedStructure,
                          let splitAnchor = resolvedActiveOrFirst {
                    let axis: BentoSplitAxisRecord = (adjacentDirection == .above || adjacentDirection == .below) ? .vertical : .horizontal
                    let slot: TileChildSlot = (adjacentDirection == .left || adjacentDirection == .above) ? .first : .second
                    targetPaneID = try? splitPane(
                        targetPaneID: splitAnchor,
                        axis: axis,
                        slot: slot,
                        ratio: 0.5,
                        in: &preset,
                        paneStates: &paneStates
                    )
                } else {
                    targetPaneID = resolvedActiveOrFirst
                }
            }

            if let targetPaneID {
                try? mergeTab(item.windowID, fromPane: nil, intoPane: targetPaneID, activate: true, preset: preset, paneStates: &paneStates)
            }
        }
    }

    private static func findAdjacentPane(
        from anchorID: UUID,
        direction: TabStackAdjacentDirection,
        paneOrder: [UUID],
        paneFrames: [UUID: CGRect]
    ) -> UUID? {
        let others = paneOrder.filter { $0 != anchorID }
        guard !others.isEmpty else { return nil }
        guard let anchorRect = paneFrames[anchorID] else {
            guard let idx = paneOrder.firstIndex(of: anchorID) else { return others.first }
            switch direction {
            case .left, .above:
                return paneOrder[(idx - 1 + paneOrder.count) % paneOrder.count]
            case .right, .below:
                return paneOrder[(idx + 1) % paneOrder.count]
            }
        }

        let directionalCandidates = others.compactMap { candidateID -> (id: UUID, distance: CGFloat)? in
            guard let rect = paneFrames[candidateID] else { return nil }
            let dx = rect.midX - anchorRect.midX
            let dy = rect.midY - anchorRect.midY
            switch direction {
            case .left:
                guard dx < -1 else { return nil }
                return (candidateID, abs(dx) + abs(dy) * 0.5)
            case .right:
                guard dx > 1 else { return nil }
                return (candidateID, abs(dx) + abs(dy) * 0.5)
            case .above:
                guard dy < -1 else { return nil }
                return (candidateID, abs(dy) + abs(dx) * 0.5)
            case .below:
                guard dy > 1 else { return nil }
                return (candidateID, abs(dy) + abs(dx) * 0.5)
            }
        }
        if let best = directionalCandidates.min(by: { $0.distance < $1.distance }) {
            return best.id
        }
        guard let idx = paneOrder.firstIndex(of: anchorID) else { return others.first }
        switch direction {
        case .left, .above:
            return paneOrder[(idx - 1 + paneOrder.count) % paneOrder.count]
        case .right, .below:
            return paneOrder[(idx + 1) % paneOrder.count]
        }
    }

    /// Resolves the closest neighbor pane in an 8-way compass direction for TabStack SnapWheel navigation (#16).
    /// Returns `nil` when no pane lies in the requested direction (never wraps around).
    public static func findAdjacentPane(
        from anchorID: UUID,
        direction: TabStackDirection,
        paneFrames: [UUID: CGRect]
    ) -> UUID? {
        guard let anchor = paneFrames[anchorID] else { return nil }
        let tolerance: CGFloat = 2.0

        func horizontalOverlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            max(0, min(a.maxX, b.maxX) - max(a.minX, b.minX))
        }

        func verticalOverlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            max(0, min(a.maxY, b.maxY) - max(a.minY, b.minY))
        }

        struct ScoredCandidate {
            let id: UUID
            let primaryGap: CGFloat
            let secondaryDelta: CGFloat
            let frame: CGRect
        }

        let candidates: [ScoredCandidate] = paneFrames.compactMap { candidateID, rect in
            guard candidateID != anchorID else { return nil }
            let dx = rect.midX - anchor.midX
            let dy = rect.midY - anchor.midY
            let hOverlap = horizontalOverlap(anchor, rect)
            let vOverlap = verticalOverlap(anchor, rect)

            switch direction {
            case .north:
                guard dy < -tolerance, hOverlap > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: abs(anchor.minY - rect.maxY),
                    secondaryDelta: abs(dx),
                    frame: rect
                )
            case .south:
                guard dy > tolerance, hOverlap > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: abs(rect.minY - anchor.maxY),
                    secondaryDelta: abs(dx),
                    frame: rect
                )
            case .west:
                guard dx < -tolerance, vOverlap > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: abs(anchor.minX - rect.maxX),
                    secondaryDelta: abs(dy),
                    frame: rect
                )
            case .east:
                guard dx > tolerance, vOverlap > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: abs(rect.minX - anchor.maxX),
                    secondaryDelta: abs(dy),
                    frame: rect
                )
            case .northEast:
                guard dx > tolerance, dy < -tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: hypot(dx, dy),
                    secondaryDelta: abs(abs(dx) - abs(dy)),
                    frame: rect
                )
            case .southEast:
                guard dx > tolerance, dy > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: hypot(dx, dy),
                    secondaryDelta: abs(abs(dx) - abs(dy)),
                    frame: rect
                )
            case .southWest:
                guard dx < -tolerance, dy > tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: hypot(dx, dy),
                    secondaryDelta: abs(abs(dx) - abs(dy)),
                    frame: rect
                )
            case .northWest:
                guard dx < -tolerance, dy < -tolerance else { return nil }
                return ScoredCandidate(
                    id: candidateID,
                    primaryGap: hypot(dx, dy),
                    secondaryDelta: abs(abs(dx) - abs(dy)),
                    frame: rect
                )
            }
        }

        return candidates.min { lhs, rhs in
            if abs(lhs.primaryGap - rhs.primaryGap) > 0.5 {
                return lhs.primaryGap < rhs.primaryGap
            }
            if abs(lhs.secondaryDelta - rhs.secondaryDelta) > 0.5 {
                return lhs.secondaryDelta < rhs.secondaryDelta
            }
            if abs(lhs.frame.minY - rhs.frame.minY) > 0.5 {
                return lhs.frame.minY < rhs.frame.minY
            }
            if abs(lhs.frame.minX - rhs.frame.minX) > 0.5 {
                return lhs.frame.minX < rhs.frame.minX
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }?.id
    }

    // MARK: - Private Tree Helpers

    private func solveNode(
        _ node: BentoPresetNode,
        in rect: CGRect,
        gap: CGFloat,
        isLocked: Bool,
        paneStates: [UUID: BentoPaneRuntimeState],
        tabBarConfig: BentoTabBarLayoutConfig,
        panes: inout [BentoSolvedPane],
        handles: inout [BentoSplitHandle],
        mutations: inout [WindowFrameMutation]
    ) {
        switch node {
        case let .pane(id, title, pinnedBundleIDs, activeTabIndex):
            var runtime = paneStates[id] ?? BentoPaneRuntimeState(
                id: id,
                title: title,
                windowIDs: [],
                activeTabIndex: activeTabIndex,
                pinnedBundleIDs: pinnedBundleIDs
            )
            runtime.syncLauncherState()

            let effectiveReserve = tabBarConfig.reserveTabBarSpace && !tabBarConfig.autoHideTabBar
            let tabBarFrame: CGRect
            let baseContentFrame: CGRect

            if tabBarConfig.autoHideTabBar {
                tabBarFrame = .zero
                baseContentFrame = rect
            } else {
                let tabPad = min(tabBarConfig.tabBarPadding, min(rect.width, rect.height) * 0.15)
                switch tabBarConfig.placement {
                case .top:
                    let h = min(tabBarConfig.tabBarHeight, rect.height)
                    tabBarFrame = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h)
                    if effectiveReserve && h > 0 {
                        let inset = min(rect.height, h + tabPad)
                        baseContentFrame = CGRect(x: rect.minX, y: rect.minY + inset, width: rect.width, height: max(0, rect.height - inset))
                    } else {
                        baseContentFrame = rect
                    }
                case .bottom:
                    let h = min(tabBarConfig.tabBarHeight, rect.height)
                    tabBarFrame = CGRect(x: rect.minX, y: max(rect.minY, rect.maxY - h), width: rect.width, height: h)
                    if effectiveReserve && h > 0 {
                        let inset = min(rect.height, h + tabPad)
                        baseContentFrame = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, rect.height - inset))
                    } else {
                        baseContentFrame = rect
                    }
                case .left:
                    let desiredW = tabBarConfig.displayMode == .iconsOnly ? tabBarConfig.iconRailWidth : tabBarConfig.verticalBarWidth
                    let w = min(desiredW, rect.width * 0.45)
                    tabBarFrame = CGRect(x: rect.minX, y: rect.minY, width: w, height: rect.height)
                    if effectiveReserve && w > 0 {
                        let inset = min(rect.width, w + tabPad)
                        baseContentFrame = CGRect(x: rect.minX + inset, y: rect.minY, width: max(0, rect.width - inset), height: rect.height)
                    } else {
                        baseContentFrame = rect
                    }
                case .right:
                    let desiredW = tabBarConfig.displayMode == .iconsOnly ? tabBarConfig.iconRailWidth : tabBarConfig.verticalBarWidth
                    let w = min(desiredW, rect.width * 0.45)
                    tabBarFrame = CGRect(x: max(rect.minX, rect.maxX - w), y: rect.minY, width: w, height: rect.height)
                    if effectiveReserve && w > 0 {
                        let inset = min(rect.width, w + tabPad)
                        baseContentFrame = CGRect(x: rect.minX, y: rect.minY, width: max(0, rect.width - inset), height: rect.height)
                    } else {
                        baseContentFrame = rect
                    }
                }
            }

            let clampedPanePad = min(tabBarConfig.panePadding, min(baseContentFrame.width, baseContentFrame.height) * 0.25)
            let contentFrame = clampedPanePad > 0
                ? LayoutGeometry.insetForGap(baseContentFrame, gap: clampedPanePad)
                : baseContentFrame

            let active = runtime.activeWindowID
            let inactive = runtime.inactiveWindowIDs
            panes.append(
                BentoSolvedPane(
                    id: id,
                    frame: rect,
                    tabBarFrame: tabBarFrame,
                    contentFrame: contentFrame,
                    runtime: runtime,
                    activeWindowID: active,
                    inactiveWindowIDs: inactive
                )
            )
            for windowID in runtime.windowIDs {
                mutations.append(WindowFrameMutation(windowID: windowID, frame: contentFrame, animated: false))
            }

        case let .split(id, axis, ratio, first, second):
            let effectiveThickness = max(gap, defaultDividerHitThickness)
            let (firstRect, secondRect, dividerRect) = LayoutGeometry.splitRect(
                rect,
                axis: LayoutSplitAxis(record: axis),
                ratio: CGFloat(ratio),
                gap: gap,
                dividerThickness: effectiveThickness
            )
            handles.append(
                BentoSplitHandle(
                    splitID: id,
                    axis: axis,
                    ratio: ratio,
                    containerFrame: rect,
                    dividerFrame: dividerRect,
                    firstFrame: firstRect,
                    secondFrame: secondRect,
                    isLocked: isLocked
                )
            )
            solveNode(
                first,
                in: firstRect,
                gap: gap,
                isLocked: isLocked,
                paneStates: paneStates,
                tabBarConfig: tabBarConfig,
                panes: &panes,
                handles: &handles,
                mutations: &mutations
            )
            solveNode(
                second,
                in: secondRect,
                gap: gap,
                isLocked: isLocked,
                paneStates: paneStates,
                tabBarConfig: tabBarConfig,
                panes: &panes,
                handles: &handles,
                mutations: &mutations
            )
        }
    }

    private func insertPane(
        _ newPane: BentoPresetNode,
        splittingPaneID targetPaneID: UUID,
        axis: BentoSplitAxisRecord,
        slot: TileChildSlot,
        ratio: Double,
        in node: BentoPresetNode
    ) -> BentoPresetNode {
        switch node {
        case let .pane(id, _, _, _):
            guard id == targetPaneID else { return node }
            let first = (slot == .first) ? newPane : node
            let second = (slot == .first) ? node : newPane
            return .split(id: UUID(), axis: axis, ratio: ratio, first: first, second: second)

        case let .split(id, splitAxis, splitRatio, first, second):
            let updatedFirst = first.containsPane(id: targetPaneID)
                ? insertPane(newPane, splittingPaneID: targetPaneID, axis: axis, slot: slot, ratio: ratio, in: first)
                : first
            let updatedSecond = second.containsPane(id: targetPaneID)
                ? insertPane(newPane, splittingPaneID: targetPaneID, axis: axis, slot: slot, ratio: ratio, in: second)
                : second
            return .split(id: id, axis: splitAxis, ratio: splitRatio, first: updatedFirst, second: updatedSecond)
        }
    }

    private func removePaneNode(_ paneID: UUID, in node: BentoPresetNode) -> BentoPresetNode? {
        switch node {
        case let .pane(id, _, _, _):
            return id == paneID ? nil : node
        case let .split(id, axis, ratio, first, second):
            if first.containsPane(id: paneID) {
                if let updatedFirst = removePaneNode(paneID, in: first) {
                    return .split(id: id, axis: axis, ratio: ratio, first: updatedFirst, second: second)
                }
                return second
            }
            if second.containsPane(id: paneID) {
                if let updatedSecond = removePaneNode(paneID, in: second) {
                    return .split(id: id, axis: axis, ratio: ratio, first: first, second: updatedSecond)
                }
                return first
            }
            return node
        }
    }

    private func updateSplitRatio(
        splitID: UUID,
        newRatio: Double,
        in node: BentoPresetNode,
        didUpdate: inout Bool
    ) -> BentoPresetNode {
        guard case let .split(id, axis, ratio, first, second) = node else {
            return node
        }
        if id == splitID {
            didUpdate = true
            return .split(id: id, axis: axis, ratio: newRatio, first: first, second: second)
        }
        let updatedFirst = updateSplitRatio(splitID: splitID, newRatio: newRatio, in: first, didUpdate: &didUpdate)
        let updatedSecond = didUpdate
            ? second
            : updateSplitRatio(splitID: splitID, newRatio: newRatio, in: second, didUpdate: &didUpdate)
        return .split(id: id, axis: axis, ratio: ratio, first: updatedFirst, second: updatedSecond)
    }

    /// Migrates existing pane tab assignments across preset switches without auto-balancing tabs
    /// across panes. Matches by pane UUID first, then ordinal index clamped to `newPreset`'s pane list;
    /// newly added panes remain empty unless manually populated.
    public func migratePaneStates(
        from oldPaneStates: [UUID: BentoPaneRuntimeState],
        oldPreset: BentoPreset?,
        to newPreset: BentoPreset
    ) -> [UUID: BentoPaneRuntimeState] {
        var migrated = initialPaneStates(for: newPreset)
        let newOrder = newPreset.rootNode.allPaneIDs
        guard !newOrder.isEmpty else { return migrated }

        let oldOrder: [UUID] = oldPreset?.rootNode.allPaneIDs
            ?? oldPaneStates.keys.sorted { $0.uuidString < $1.uuidString }
        var seenWindows = Set<WindowID>()

        for (oldIndex, oldPaneID) in oldOrder.enumerated() {
            guard let oldState = oldPaneStates[oldPaneID] else { continue }
            let targetPaneID: UUID
            if migrated[oldPaneID] != nil {
                targetPaneID = oldPaneID
            } else {
                let clampedIndex = min(oldIndex, newOrder.count - 1)
                targetPaneID = newOrder[clampedIndex]
            }
            guard var targetState = migrated[targetPaneID] else { continue }
            for wid in oldState.windowIDs where seenWindows.insert(wid).inserted {
                targetState.windowIDs.append(wid)
            }
            if let oldActive = oldState.activeWindowID,
               let activeIdx = targetState.windowIDs.firstIndex(of: oldActive) {
                targetState.activeTabIndex = activeIdx
            } else if !targetState.windowIDs.isEmpty {
                targetState.activeTabIndex = min(targetState.activeTabIndex, targetState.windowIDs.count - 1)
            }
            for mruID in oldState.mruWindowIDs.reversed() where targetState.windowIDs.contains(mruID) {
                targetState.recordMRUFocus(mruID)
            }
            targetState.title = targetState.title ?? oldState.title
            targetState.syncLauncherState()
            migrated[targetPaneID] = targetState
        }

        for (oldPaneID, oldState) in oldPaneStates.sorted(by: { $0.key.uuidString < $1.key.uuidString })
        where !oldOrder.contains(oldPaneID) {
            let fallbackPaneID = (migrated[oldPaneID] != nil) ? oldPaneID : newOrder[0]
            guard var targetState = migrated[fallbackPaneID] else { continue }
            for wid in oldState.windowIDs where seenWindows.insert(wid).inserted {
                targetState.windowIDs.append(wid)
            }
            targetState.syncLauncherState()
            migrated[fallbackPaneID] = targetState
        }

        return migrated
    }
}
