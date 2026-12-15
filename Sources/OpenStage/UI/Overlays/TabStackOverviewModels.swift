import AppKit
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

/// Default constants for the full-screen TabStack Overview overlay.
public enum TabStackOverviewDefaults: Sendable {
    /// Default global hotkey (`⌃⌥O`, macOS keyCode 31) for toggling TabStack Overview.
    public static let defaultHotkey = ShortcutKeyCombo(keyCode: 31, modifiers: [.control, .option])
    /// Sentinel pane identifier representing non-tabbed floating windows in the overview tray.
    public static let floatingPaneID = UUID(uuidString: "00000000-0000-0000-0000-00000000F10A")!
    /// Default Retina-grade prewarm capture bounding box in physical pixels.
    public static let defaultThumbnailMaxPixelSize = CGSize(width: 1920, height: 1200)

    /// Computes a crisp Retina capture size (in physical pixels) scaled to the target display while
    /// capping memory footprint on ultra-high-DPI monitors.
    public static func resolvedThumbnailMaxPixelSize(
        forDisplayFrame appKitFrame: CGRect,
        backingScaleFactor: CGFloat
    ) -> CGSize {
        let scale = min(max(backingScaleFactor.isFinite ? backingScaleFactor : 2.0, 1.0), 3.0)
        guard appKitFrame.width.isFinite, appKitFrame.height.isFinite,
              appKitFrame.width > 0, appKitFrame.height > 0 else {
            return defaultThumbnailMaxPixelSize
        }
        let targetW = min(max((appKitFrame.width * scale * 0.85).rounded(), 1440), 2400)
        let targetH = min(max((appKitFrame.height * scale * 0.85).rounded(), 900), 1500)
        return CGSize(width: targetW, height: targetH)
    }

    /// Returns `true` when an already-cached thumbnail is substantially lower resolution than `targetMaxSize`
    /// along both axes (so aspect-ratio-constrained portrait/ultrawide captures are not repeatedly recaptured).
    public static func needsHighResUpgrade(_ image: CGImage, targetMaxSize: CGSize) -> Bool {
        guard targetMaxSize.width > 0, targetMaxSize.height > 0 else { return false }
        let widthRatio = CGFloat(image.width) / targetMaxSize.width
        let heightRatio = CGFloat(image.height) / targetMaxSize.height
        return widthRatio < 0.72 && heightRatio < 0.72
    }
}

/// Immutable descriptor for one window tab inside an overview pane (or floating window tray).
public struct TabStackOverviewTabItem: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let paneID: UUID
    public let appName: String
    public let title: String
    public let bundleIdentifier: String?
    public let pid: pid_t
    public let isActiveInPane: Bool
    public let isFocused: Bool
    public let isHidden: Bool
    public let isFloating: Bool
    public let notificationBadgeLabel: String?

    public var hasUnreadBadge: Bool {
        guard let notificationBadgeLabel else { return false }
        return !notificationBadgeLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        windowID: WindowID,
        paneID: UUID,
        appName: String,
        title: String,
        bundleIdentifier: String?,
        pid: pid_t,
        isActiveInPane: Bool,
        isFocused: Bool,
        isHidden: Bool,
        isFloating: Bool = false,
        notificationBadgeLabel: String? = nil
    ) {
        self.windowID = windowID
        self.paneID = paneID
        self.appName = appName
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.isActiveInPane = isActiveInPane
        self.isFocused = isFocused
        self.isHidden = isHidden
        self.isFloating = isFloating
        self.notificationBadgeLabel = notificationBadgeLabel
    }

    public func updatingBadgeLabel(_ newLabel: String?) -> TabStackOverviewTabItem {
        TabStackOverviewTabItem(
            windowID: windowID,
            paneID: paneID,
            appName: appName,
            title: title,
            bundleIdentifier: bundleIdentifier,
            pid: pid,
            isActiveInPane: isActiveInPane,
            isFocused: isFocused,
            isHidden: isHidden,
            isFloating: isFloating,
            notificationBadgeLabel: newLabel
        )
    }
}

/// Immutable descriptor for one TabStack pane inside a display snapshot.
public struct TabStackOverviewPaneItem: Identifiable, Sendable, Equatable {
    public var id: UUID { paneID }
    public let paneID: UUID
    public let title: String
    /// Normalized coordinates inside `[0, 1] x [0, 1]` using top-left origin.
    public let normalizedRect: CGRect
    /// Screen-space pane frame in CoreGraphics top-left coordinates.
    public let cgFrame: CGRect
    /// Screen-space pane frame in AppKit bottom-left coordinates.
    public let appKitFrame: CGRect
    public let activeWindowID: WindowID?
    public let tabs: [TabStackOverviewTabItem]
    /// Mirrors the pane's active desktop tab bar edge (`top`, `bottom`, `left`, or `right`).
    public let tabBarPlacement: PresetTabBarPlacement

    public var hiddenTabCount: Int {
        tabs.filter(\.isHidden).count
    }

    public var hasUnreadBadge: Bool {
        tabs.contains(where: \.hasUnreadBadge)
    }

    public var unreadCount: Int {
        tabs.reduce(0) { partial, tab in
            partial + TabStackOverviewGeometry.parsedBadgeCount(tab.notificationBadgeLabel)
        }
    }

    public init(
        paneID: UUID,
        title: String,
        normalizedRect: CGRect,
        cgFrame: CGRect,
        appKitFrame: CGRect,
        activeWindowID: WindowID?,
        tabs: [TabStackOverviewTabItem],
        tabBarPlacement: PresetTabBarPlacement = .top
    ) {
        self.paneID = paneID
        self.title = title
        self.normalizedRect = normalizedRect
        self.cgFrame = cgFrame
        self.appKitFrame = appKitFrame
        self.activeWindowID = activeWindowID
        self.tabs = tabs
        self.tabBarPlacement = tabBarPlacement
    }
}

/// Immutable per-display snapshot rendered by the full-screen TabStack Overview overlay.
public struct TabStackOverviewDisplaySnapshot: Identifiable, Sendable, Equatable {
    public var id: String { displayKey }
    public let displayKey: String
    public let displayID: CGDirectDisplayID
    public let displayName: String
    public let appKitFrame: CGRect
    public let cgFrame: CGRect
    public let stageID: StageID
    public let stageName: String
    public let presetName: String
    public let isTabbedMode: Bool
    public let panes: [TabStackOverviewPaneItem]
    public let floatingWindows: [TabStackOverviewTabItem]

    public var totalWindowCount: Int {
        panes.reduce(0) { $0 + $1.tabs.count } + floatingWindows.count
    }

    public var hiddenWindowCount: Int {
        panes.reduce(0) { $0 + $1.hiddenTabCount } + floatingWindows.filter(\.isHidden).count
    }

    public var totalUnreadBadgeCount: Int {
        panes.reduce(0) { $0 + $1.unreadCount }
            + floatingWindows.reduce(0) { $0 + TabStackOverviewGeometry.parsedBadgeCount($1.notificationBadgeLabel) }
    }

    public init(
        displayKey: String,
        displayID: CGDirectDisplayID,
        displayName: String,
        appKitFrame: CGRect,
        cgFrame: CGRect,
        stageID: StageID,
        stageName: String,
        presetName: String,
        isTabbedMode: Bool,
        panes: [TabStackOverviewPaneItem],
        floatingWindows: [TabStackOverviewTabItem] = []
    ) {
        self.displayKey = displayKey
        self.displayID = displayID
        self.displayName = displayName
        self.appKitFrame = appKitFrame
        self.cgFrame = cgFrame
        self.stageID = stageID
        self.stageName = stageName
        self.presetName = presetName
        self.isTabbedMode = isTabbedMode
        self.panes = panes
        self.floatingWindows = floatingWindows
    }

    public func updatingBadges(_ badgesByWindowID: [WindowID: String]) -> TabStackOverviewDisplaySnapshot {
        let updatedPanes = panes.map { pane in
            let updatedTabs = pane.tabs.map { tab in
                tab.updatingBadgeLabel(badgesByWindowID[tab.windowID])
            }
            return TabStackOverviewPaneItem(
                paneID: pane.paneID,
                title: pane.title,
                normalizedRect: pane.normalizedRect,
                cgFrame: pane.cgFrame,
                appKitFrame: pane.appKitFrame,
                activeWindowID: pane.activeWindowID,
                tabs: updatedTabs,
                tabBarPlacement: pane.tabBarPlacement
            )
        }
        let updatedFloating = floatingWindows.map { item in
            item.updatingBadgeLabel(badgesByWindowID[item.windowID])
        }
        return TabStackOverviewDisplaySnapshot(
            displayKey: displayKey,
            displayID: displayID,
            displayName: displayName,
            appKitFrame: appKitFrame,
            cgFrame: cgFrame,
            stageID: stageID,
            stageName: stageName,
            presetName: presetName,
            isTabbedMode: isTabbedMode,
            panes: updatedPanes,
            floatingWindows: updatedFloating
        )
    }
}

/// Composite identity for one tab chip inside a specific overview pane.
public struct TabStackOverviewPaneTabKey: Hashable, Sendable {
    public let paneID: UUID
    public let windowID: WindowID

    public init(paneID: UUID, windowID: WindowID) {
        self.paneID = paneID
        self.windowID = windowID
    }
}

/// Resolved drop target when dragging a floating window onto an upper pane tab bar in `TabStackOverview`.
public struct TabStackOverviewDropTarget: Sendable, Equatable {
    public let paneID: UUID
    /// Insertion index in `0...pane.tabs.count`.
    public let insertionIndex: Int
    /// `true` when pointer directly hovers the pane's tab strip; `false` when hovering the pane header/body.
    public let isDirectTabBarHit: Bool

    public init(paneID: UUID, insertionIndex: Int, isDirectTabBarHit: Bool) {
        self.paneID = paneID
        self.insertionIndex = insertionIndex
        self.isDirectTabBarHit = isDirectTabBarHit
    }
}

/// Active drag session state while dragging one or more floating window cards inside `TabStackOverview`.
public struct TabStackOverviewFloatingDragState: Sendable, Equatable {
    public let items: [TabStackOverviewTabItem]
    /// Pointer location in AppKit `NSWindow` coordinates (bottom-left origin).
    public var currentWindowPoint: CGPoint
    public var dropTarget: TabStackOverviewDropTarget?

    public var item: TabStackOverviewTabItem { items[0] }
    public var windowIDs: [WindowID] { items.map(\.windowID) }
    public var count: Int { items.count }

    public init(
        item: TabStackOverviewTabItem,
        currentWindowPoint: CGPoint,
        dropTarget: TabStackOverviewDropTarget? = nil
    ) {
        self.items = [item]
        self.currentWindowPoint = currentWindowPoint
        self.dropTarget = dropTarget
    }

    public init(
        items: [TabStackOverviewTabItem],
        currentWindowPoint: CGPoint,
        dropTarget: TabStackOverviewDropTarget? = nil
    ) {
        precondition(!items.isEmpty, "TabStackOverviewFloatingDragState requires at least one item")
        self.items = items
        self.currentWindowPoint = currentWindowPoint
        self.dropTarget = dropTarget
    }
}

/// Deterministic pure geometry, positional localization, and keyboard navigation helpers
/// for the full-screen TabStack Overview.
public enum TabStackOverviewGeometry: Sendable {
    public static func parsedBadgeCount(_ rawLabel: String?) -> Int {
        guard let raw = rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return 0
        }
        let digits = raw.filter(\.isWholeNumber)
        if let parsed = Int(digits), parsed > 0 {
            return parsed
        }
        return 1
    }

    public static func containerBounds(for paneFrames: [CGRect], fallback: CGRect) -> CGRect {
        let validFrames = paneFrames.filter { $0.width > 1 && $0.height > 1 }
        guard let first = validFrames.first else {
            return fallback
        }
        return validFrames.dropFirst().reduce(first) { $0.union($1) }
    }

    public static func normalizedRect(for paneFrame: CGRect, in containerBounds: CGRect) -> CGRect {
        guard containerBounds.width.isFinite, containerBounds.height.isFinite,
              containerBounds.width > 1, containerBounds.height > 1,
              paneFrame.width.isFinite, paneFrame.height.isFinite else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let rawX = (paneFrame.minX - containerBounds.minX) / containerBounds.width
        let rawY = (paneFrame.minY - containerBounds.minY) / containerBounds.height
        let rawW = paneFrame.width / containerBounds.width
        let rawH = paneFrame.height / containerBounds.height

        let clampedX = min(max(0.0, rawX), 0.98)
        let clampedY = min(max(0.0, rawY), 0.98)
        let clampedW = min(max(0.02, rawW), 1.0 - clampedX)
        let clampedH = min(max(0.02, rawH), 1.0 - clampedY)
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    public static func resolvedPaneTitle(
        explicitTitle: String?,
        normalizedRect: CGRect,
        index: Int,
        totalCount: Int,
        language: AppLanguage? = nil
    ) -> String {
        if let explicitTitle {
            let trimmed = explicitTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if totalCount <= 1 {
            return L10n.string("tabstack.overview.pane.main", language: language, fallback: "Main")
        }

        let midX = normalizedRect.midX
        let midY = normalizedRect.midY
        let fullWidth = normalizedRect.width >= 0.80
        let fullHeight = normalizedRect.height >= 0.80

        if fullHeight && !fullWidth {
            if midX < 0.36 {
                return L10n.string("tabstack.overview.pane.left", language: language, fallback: "Left")
            }
            if midX > 0.64 {
                return L10n.string("tabstack.overview.pane.right", language: language, fallback: "Right")
            }
            return L10n.string("tabstack.overview.pane.center", language: language, fallback: "Center")
        }

        if fullWidth && !fullHeight {
            if midY < 0.45 {
                return L10n.string("tabstack.overview.pane.top", language: language, fallback: "Top")
            }
            return L10n.string("tabstack.overview.pane.bottom", language: language, fallback: "Bottom")
        }

        if !fullWidth && !fullHeight {
            let isLeft = midX < 0.5
            let isTop = midY < 0.5
            switch (isLeft, isTop) {
            case (true, true):
                return L10n.string("tabstack.overview.pane.top_left", language: language, fallback: "Top-Left")
            case (true, false):
                return L10n.string("tabstack.overview.pane.bottom_left", language: language, fallback: "Bottom-Left")
            case (false, true):
                return L10n.string("tabstack.overview.pane.top_right", language: language, fallback: "Top-Right")
            case (false, false):
                return L10n.string("tabstack.overview.pane.bottom_right", language: language, fallback: "Bottom-Right")
            }
        }

        return String(
            format: L10n.string("tabstack.overview.pane.numbered_format", language: language, fallback: "Pane %d"),
            index + 1
        )
    }

    public static func nextFocusTarget(
        in panes: [TabStackOverviewPaneItem],
        floatingWindows: [TabStackOverviewTabItem] = [],
        current: WindowID?,
        delta: Int
    ) -> WindowID? {
        let ordered = panes.flatMap(\.tabs).map(\.windowID) + floatingWindows.map(\.windowID)
        guard !ordered.isEmpty else { return nil }
        guard let current, let idx = ordered.firstIndex(of: current) else {
            return delta >= 0 ? ordered.first : ordered.last
        }
        let count = ordered.count
        let nextIdx = ((idx + delta) % count + count) % count
        return ordered[nextIdx]
    }

    public static func resolveFloatingDropTarget(
        atWindowPoint point: CGPoint,
        panes: [TabStackOverviewPaneItem],
        paneCardRectsInWindow: [UUID: CGRect],
        tabBarRectsInWindow: [UUID: CGRect],
        tabChipRectsInWindow: [TabStackOverviewPaneTabKey: CGRect]
    ) -> TabStackOverviewDropTarget? {
        guard point.x.isFinite, point.y.isFinite else { return nil }

        // Pass 1: Direct hit on any pane's tab bar (expanded with ergonomic hit slop >= 54pt)
        for pane in panes {
            guard let barRect = tabBarRectsInWindow[pane.paneID],
                  barRect.width > 1, barRect.height > 1 else {
                continue
            }
            let hitRect: CGRect
            switch pane.tabBarPlacement {
            case .top, .bottom:
                hitRect = barRect.insetBy(dx: -8, dy: -12)
            case .left, .right:
                hitRect = barRect.insetBy(dx: -12, dy: -8)
            }
            guard hitRect.contains(point) else { continue }

            let insertionIndex: Int
            if pane.tabs.isEmpty {
                insertionIndex = 0
            } else {
                switch pane.tabBarPlacement {
                case .top, .bottom:
                    var countBefore = 0
                    for tab in pane.tabs {
                        let key = TabStackOverviewPaneTabKey(paneID: pane.paneID, windowID: tab.windowID)
                        if let chipRect = tabChipRectsInWindow[key], chipRect.width > 0 {
                            if chipRect.midX < point.x {
                                countBefore += 1
                            }
                        } else {
                            countBefore += 1
                        }
                    }
                    insertionIndex = min(max(0, countBefore), pane.tabs.count)
                case .left, .right:
                    // AppKit NSWindow coordinates have bottom-left origin: top chips have larger midY.
                    var countBefore = 0
                    for tab in pane.tabs {
                        let key = TabStackOverviewPaneTabKey(paneID: pane.paneID, windowID: tab.windowID)
                        if let chipRect = tabChipRectsInWindow[key], chipRect.height > 0 {
                            if chipRect.midY > point.y {
                                countBefore += 1
                            }
                        } else {
                            countBefore += 1
                        }
                    }
                    insertionIndex = min(max(0, countBefore), pane.tabs.count)
                }
            }
            return TabStackOverviewDropTarget(
                paneID: pane.paneID,
                insertionIndex: insertionIndex,
                isDirectTabBarHit: true
            )
        }

        // Pass 2: Forgiving fallback onto an upper pane card header/body docks at end of that pane's tab bar
        for pane in panes {
            guard let cardRect = paneCardRectsInWindow[pane.paneID],
                  cardRect.width > 1, cardRect.height > 1,
                  cardRect.contains(point) else {
                continue
            }
            return TabStackOverviewDropTarget(
                paneID: pane.paneID,
                insertionIndex: pane.tabs.count,
                isDirectTabBarHit: false
            )
        }

        return nil
    }
}

/// Bounded LRU in-memory cache storing recent live window thumbnails (`CGImage`) for instant Scheme A display.
@MainActor
public final class TabStackOverviewThumbnailCache {
    private struct Entry {
        var image: CGImage
        var sequence: UInt64
    }

    public let maxEntries: Int
    private var entries: [WindowID: Entry] = [:]
    private var sequenceCounter: UInt64 = 0

    public init(maxEntries: Int = 48) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int {
        entries.count
    }

    public func image(for windowID: WindowID) -> CGImage? {
        guard var entry = entries[windowID] else {
            return nil
        }
        sequenceCounter &+= 1
        entry.sequence = sequenceCounter
        entries[windowID] = entry
        return entry.image
    }

    public func store(_ image: CGImage, for windowID: WindowID) {
        guard windowID.rawValue != 0 else { return }
        sequenceCounter &+= 1
        entries[windowID] = Entry(image: image, sequence: sequenceCounter)
        evictIfNeeded()
    }

    public func remove(_ windowID: WindowID) {
        entries.removeValue(forKey: windowID)
    }

    public func prune(keeping validWindowIDs: Set<WindowID>) {
        guard !entries.isEmpty else { return }
        entries = entries.filter { validWindowIDs.contains($0.key) }
    }

    public func removeAll() {
        entries.removeAll()
    }

    private func evictIfNeeded() {
        while entries.count > maxEntries {
            guard let oldest = entries.min(by: { $0.value.sequence < $1.value.sequence })?.key else {
                break
            }
            entries.removeValue(forKey: oldest)
        }
    }
}

// MARK: - Shared Overview Subviews (Strictly ObsidianTheme Tokens)

/// Resolves app icon using running PID first, then `StagesBarAppIconCache`, falling back to crisp SF Symbol.
public struct TabStackOverviewAppIconView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let bundleIdentifier: String?
    public let pid: pid_t?
    public let size: CGFloat
    public var dimmed: Bool

    public init(
        bundleIdentifier: String?,
        pid: pid_t? = nil,
        size: CGFloat = 18,
        dimmed: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.size = size
        self.dimmed = dimmed
    }

    public var body: some View {
        Group {
            if let resolved = resolvedIcon() {
                Image(nsImage: resolved)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .opacity(dimmed ? 0.78 : 1.0)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: max(4, size * 0.24), style: .continuous)
                        .fill(ObsidianTheme.elevatedBackground(for: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: max(4, size * 0.24), style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                        )
                    Image(systemName: "macwindow")
                        .font(.system(size: max(ObsidianTheme.hudTinyFontSize, size * 0.52), weight: .medium))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
                .frame(width: size, height: size)
                .opacity(dimmed ? 0.78 : 1.0)
            }
        }
        .allowsHitTesting(false)
    }

    private func resolvedIcon() -> NSImage? {
        if let pid, pid > 0, let running = NSRunningApplication(processIdentifier: pid)?.icon {
            return running
        }
        return StagesBarAppIconCache.shared.icon(forBundleIdentifier: bundleIdentifier, pointSize: size)
    }
}

/// Crisp unread notification pill shared by Schemes A, B, and C using `ObsidianTheme.notificationDotRed`.
public struct TabStackNotificationBadgePill: View {
    @Environment(\.colorScheme) private var colorScheme

    public let label: String
    public var compact: Bool

    public init(_ label: String, compact: Bool = false) {
        self.label = label
        self.compact = compact
    }

    public var body: some View {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBulletOnly = trimmed.isEmpty || trimmed == "•"
        Group {
            if isBulletOnly {
                Circle()
                    .fill(ObsidianTheme.notificationDotRed)
                    .frame(width: compact ? 7 : 8, height: compact ? 7 : 8)
            } else {
                Text(trimmed)
                    .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, compact ? 4 : 5)
                    .padding(.vertical, 1)
                    .frame(minWidth: compact ? 14 : 16, minHeight: compact ? 14 : 16)
                    .background(ObsidianTheme.notificationDotRed, in: Capsule())
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(ObsidianTheme.panelBackground(for: colorScheme, opacity: 1.0), lineWidth: 1.0)
        )
        .allowsHitTesting(false)
    }
}
