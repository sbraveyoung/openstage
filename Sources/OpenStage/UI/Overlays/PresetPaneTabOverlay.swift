import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Observation
import os
import QuartzCore
import SwiftUI

/// Visual representation of a single tab item inside a Bento/Tabbed pane strip.
public struct PresetPaneTabItemModel: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let title: String
    public let bundleIdentifier: String?
    public let pid: pid_t?
    public let isActive: Bool
    public let isSelected: Bool
    public let sharedStageCount: Int
    public let hasNotificationBadge: Bool
    public let notificationBadgeLabel: String?

    public init(
        windowID: WindowID,
        title: String,
        bundleIdentifier: String? = nil,
        pid: pid_t? = nil,
        isActive: Bool,
        isSelected: Bool = false,
        sharedStageCount: Int = 1,
        hasNotificationBadge: Bool = false,
        notificationBadgeLabel: String? = nil
    ) {
        self.windowID = windowID
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.isActive = isActive
        self.isSelected = isSelected
        self.sharedStageCount = max(1, sharedStageCount)
        self.hasNotificationBadge = hasNotificationBadge
        self.notificationBadgeLabel = notificationBadgeLabel
    }
}

/// Quick preset option shown in live Tabbed strip layout menus.
public struct PresetQuickChoice: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let isSelected: Bool

    public init(id: UUID, name: String, isSelected: Bool) {
        self.id = id
        self.name = name
        self.isSelected = isSelected
    }
}

/// Visual drop-target state shown when dragging a window/tab over a Bento pane tab strip.
public enum PresetPaneDropHighlight: String, Sendable, Equatable {
    case mergeTab
    case optionSwap
    case splitPane
    case splitRejectedLocked
}

/// Visual styling configuration for TabStack panes and tab strips (#8, #10).
public struct BentoTabBarVisualStyle: Sendable, Equatable {
    public var paneOpacity: Double
    public var tabBarOpacity: Double
    public var tabWidthStyle: BentoTabWidthStyle
    public var tabTintMode: BentoTabTintMode
    public var activeTextColor: BentoTabTextColorOption
    public var inactiveTextColor: BentoTabTextColorOption
    public var tabHeight: CGFloat
    public var tabBarPadding: CGFloat
    public var panePadding: CGFloat
    public var verticalBarWidth: CGFloat
    public var iconRailWidth: CGFloat

    public static let `default` = BentoTabBarVisualStyle()

    public init(
        paneOpacity: Double = 0.85,
        tabBarOpacity: Double = 0.90,
        tabWidthStyle: BentoTabWidthStyle = .wide,
        tabTintMode: BentoTabTintMode = .accent,
        activeTextColor: BentoTabTextColorOption = .primary,
        inactiveTextColor: BentoTabTextColorOption = .secondary,
        tabHeight: CGFloat = 28.0,
        tabBarPadding: CGFloat = 0.0,
        panePadding: CGFloat = 0.0,
        verticalBarWidth: CGFloat = 180.0,
        iconRailWidth: CGFloat = 40.0
    ) {
        self.paneOpacity = min(max(0.2, paneOpacity), 1.0)
        self.tabBarOpacity = min(max(0.2, tabBarOpacity), 1.0)
        self.tabWidthStyle = tabWidthStyle
        self.tabTintMode = tabTintMode
        self.activeTextColor = activeTextColor
        self.inactiveTextColor = inactiveTextColor
        self.tabHeight = min(max(20.0, tabHeight), 48.0)
        self.tabBarPadding = max(0.0, tabBarPadding)
        self.panePadding = max(0.0, panePadding)
        self.verticalBarWidth = min(max(140.0, verticalBarWidth), 320.0)
        self.iconRailWidth = min(max(32.0, iconRailWidth), 48.0)
    }

    public static func swiftUIColor(for option: BentoTabTextColorOption, colorScheme: ColorScheme = .dark) -> Color {
        switch option {
        case .primary: return .primary
        case .secondary: return .secondary
        case .white: return .white
        case .black: return .black
        case .accent: return ObsidianTheme.accentText(for: colorScheme)
        }
    }
}

/// Immutable view model for a full-size frosted placeholder inside an empty TabStack pane (#1).
public struct EmptyPanePlaceholderModel: Identifiable, Sendable, Equatable {
    public var id: UUID { paneID }
    public let paneID: UUID
    public let paneTitle: String?
    public let cgContentFrame: CGRect
    public let appKitContentFrame: CGRect
    public let launcherState: EmptyPaneLauncherState
    public let isLockedStructure: Bool
    public let canRemovePane: Bool
    public let showCloseButton: Bool
    public let dropHighlight: PresetPaneDropHighlight?
    public let visualStyle: BentoTabBarVisualStyle
    public let language: AppLanguage

    public init(
        paneID: UUID,
        paneTitle: String?,
        cgContentFrame: CGRect,
        appKitContentFrame: CGRect,
        launcherState: EmptyPaneLauncherState,
        isLockedStructure: Bool,
        canRemovePane: Bool,
        showCloseButton: Bool = true,
        dropHighlight: PresetPaneDropHighlight? = nil,
        visualStyle: BentoTabBarVisualStyle = .default,
        language: AppLanguage = .english
    ) {
        self.paneID = paneID
        self.paneTitle = paneTitle
        self.cgContentFrame = cgContentFrame
        self.appKitContentFrame = appKitContentFrame
        self.launcherState = launcherState
        self.isLockedStructure = isLockedStructure
        self.canRemovePane = canRemovePane
        self.showCloseButton = showCloseButton
        self.dropHighlight = dropHighlight
        self.visualStyle = visualStyle
        self.language = language
    }
}

private struct OptionEventMonitorBox: @unchecked Sendable {
    let monitor: Any
}

/// Tracks Option modifier key state dynamically while context menus are displayed (#6).
@MainActor
@Observable
final class OptionModifierMonitor {
    var isOptionPressed: Bool = NSEvent.modifierFlags.contains(.option)

    @ObservationIgnored
    private let lock = OSAllocatedUnfairLock<OptionEventMonitorBox?>(initialState: nil)

    deinit {
        releaseMonitor()
    }

    func start() {
        isOptionPressed = NSEvent.modifierFlags.contains(.option)
        let alreadyInstalled = lock.withLock { $0 != nil }
        guard !alreadyInstalled else { return }
        if let installed = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.isOptionPressed = event.modifierFlags.contains(.option)
            }
            return event
        }) {
            let box = OptionEventMonitorBox(monitor: installed)
            lock.withLock { $0 = box }
        }
    }

    func stop() {
        releaseMonitor()
    }

    private nonisolated func releaseMonitor() {
        guard let existing = lock.withLock({ state -> OptionEventMonitorBox? in
            let prev = state
            state = nil
            return prev
        }) else {
            return
        }
        if Thread.isMainThread {
            NSEvent.removeMonitor(existing.monitor)
        } else {
            Task { @MainActor in
                NSEvent.removeMonitor(existing.monitor)
            }
        }
    }
}

/// Full-size frosted glass placeholder displayed over an empty Bento/TabStack pane's content frame (#1).
public struct EmptyPanePlaceholderView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let model: EmptyPanePlaceholderModel
    public let onLaunchApp: @MainActor (UUID, String) -> Void
    public let onRemovePane: (@MainActor (UUID) -> Void)?
    public let onLauncherPopoverChanged: (@MainActor (UUID, Bool) -> Void)?

    @State private var showLauncherPopover: Bool = false
    @State private var searchQuery: String = ""

    public init(
        model: EmptyPanePlaceholderModel,
        onLaunchApp: @escaping @MainActor (UUID, String) -> Void,
        onRemovePane: (@MainActor (UUID) -> Void)? = nil,
        onLauncherPopoverChanged: (@MainActor (UUID, Bool) -> Void)? = nil
    ) {
        self.model = model
        self.onLaunchApp = onLaunchApp
        self.onRemovePane = onRemovePane
        self.onLauncherPopoverChanged = onLauncherPopoverChanged
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
        let borderColor: Color = model.dropHighlight != nil
            ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.85)
            : ObsidianTheme.border(for: colorScheme)
        ZStack(alignment: .topTrailing) {
            shape
                .fill(ObsidianTheme.wellBackground(for: colorScheme).opacity(max(0.65, model.visualStyle.paneOpacity * 0.85)))
                .overlay(
                    shape
                        .strokeBorder(
                            borderColor,
                            style: StrokeStyle(lineWidth: model.dropHighlight != nil ? 2 : 1, dash: [6, 5])
                        )
                )

            if model.showCloseButton && model.canRemovePane && !model.isLockedStructure, let onRemovePane {
                Button {
                    onRemovePane(model.paneID)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
                .buttonStyle(.plain)
                .compactHoverTooltip(
                    L10n.string("overlay.preset_tab.remove_pane_help", language: model.language),
                    placement: .bottom
                )
            }

            VStack(spacing: 10) {
                Image(systemName: "macwindow.badge.plus")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)

                if let title = model.paneTitle, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }

                Text(L10n.string("overlay.empty_pane.drag_window_here", language: model.language))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let pending = model.launcherState.pendingLaunchBundleID {
                    Label(
                        String(
                            format: L10n.string("overlay.preset_tab.launching_format", language: model.language),
                            pending.split(separator: ".").last.map(String.init) ?? pending
                        ),
                        systemImage: "hourglass"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Button {
                        InstalledApplicationCatalog.shared.loadIfNeeded()
                        showLauncherPopover = true
                    } label: {
                        Label(
                            L10n.string("overlay.empty_pane.launch_app_here", language: model.language),
                            systemImage: "plus.app"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .popover(isPresented: $showLauncherPopover) {
                        launcherPopoverContent
                    }
                    .onChange(of: showLauncherPopover) { _, open in
                        onLauncherPopoverChanged?(model.paneID, open)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .opacity(max(0.2, min(1.0, model.visualStyle.paneOpacity)))
    }

    private var launcherPopoverContent: some View {
        let catalogApps = InstalledApplicationCatalog.shared.applications
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredCatalog = query.isEmpty
            ? Array(catalogApps.prefix(40))
            : catalogApps.filter {
                $0.displayName.localizedCaseInsensitiveContains(query)
                    || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
            }
        return VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("overlay.empty_pane.launch_app_here", language: model.language))
                .font(.headline)
            TextField(
                L10n.string("overlay.preset_tab.search_apps", language: model.language),
                text: $searchQuery
            )
            .textFieldStyle(.roundedBorder)

            if !model.launcherState.suggestedBundleIDs.isEmpty && query.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.launcherState.suggestedBundleIDs, id: \.self) { bid in
                            Button {
                                showLauncherPopover = false
                                onLaunchApp(model.paneID, bid)
                            } label: {
                                Text(bid.split(separator: ".").last.map(String.init) ?? bid)
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(filteredCatalog) { app in
                        Button {
                            showLauncherPopover = false
                            onLaunchApp(model.paneID, app.bundleIdentifier)
                        } label: {
                            HStack(spacing: 8) {
                                if let icon = InstalledApplicationCatalog.shared.icon(
                                    for: app.bundleIdentifier,
                                    size: 18
                                ) {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.displayName)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(app.bundleIdentifier)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(width: 260, height: 220)
        }
        .padding(12)
    }
}

/// Immutable view model for a floating `PresetPaneTabOverlay` strip pinned to an edge of a `BentoSolvedPane`.
public struct PresetPaneTabOverlayModel: Identifiable, Sendable, Equatable {
    public var id: UUID { paneID }
    public let paneID: UUID
    public let paneTitle: String?
    public let cgTabBarFrame: CGRect
    public let appKitTabBarFrame: CGRect
    public let tabs: [PresetPaneTabItemModel]
    public let launcherState: EmptyPaneLauncherState
    public let isLockedStructure: Bool
    public let isZoomed: Bool
    public let canRemovePane: Bool
    public let placement: PresetTabBarPlacement
    public let displayMode: BentoTabBarDisplayMode
    public let showEmptyPaneCloseButton: Bool
    public let isAutoHideRevealed: Bool
    public let visualStyle: BentoTabBarVisualStyle
    public let language: AppLanguage
    public let dropHighlight: PresetPaneDropHighlight?
    public let availablePresets: [PresetQuickChoice]
    public let isSinglePane: Bool

    public init(
        paneID: UUID,
        paneTitle: String?,
        cgTabBarFrame: CGRect,
        appKitTabBarFrame: CGRect,
        tabs: [PresetPaneTabItemModel],
        launcherState: EmptyPaneLauncherState,
        isLockedStructure: Bool,
        isZoomed: Bool = false,
        canRemovePane: Bool = false,
        placement: PresetTabBarPlacement = .top,
        displayMode: BentoTabBarDisplayMode = .iconAndTitle,
        showEmptyPaneCloseButton: Bool = true,
        isAutoHideRevealed: Bool = false,
        visualStyle: BentoTabBarVisualStyle = .default,
        language: AppLanguage = .english,
        dropHighlight: PresetPaneDropHighlight? = nil,
        availablePresets: [PresetQuickChoice] = [],
        isSinglePane: Bool = false
    ) {
        self.paneID = paneID
        self.paneTitle = paneTitle
        self.cgTabBarFrame = cgTabBarFrame
        self.appKitTabBarFrame = appKitTabBarFrame
        self.tabs = tabs
        self.launcherState = launcherState
        self.isLockedStructure = isLockedStructure
        self.isZoomed = isZoomed
        self.canRemovePane = canRemovePane
        self.placement = placement
        self.displayMode = displayMode
        self.showEmptyPaneCloseButton = showEmptyPaneCloseButton
        self.isAutoHideRevealed = isAutoHideRevealed
        self.visualStyle = visualStyle
        self.language = language
        self.dropHighlight = dropHighlight
        self.availablePresets = availablePresets
        self.isSinglePane = isSinglePane
    }
}

private enum PresetPaneTabOverlayCoordinateSpace {
    static let strip = "PresetPaneTabStripSpace"
}

private struct PresetPaneTabChipLayoutPreference: Equatable, Sendable {
    var chipFrames: [WindowID: CGRect] = [:]
    var viewportFrame: CGRect? = nil
    var tabsContentWidth: CGFloat? = nil
}

private struct PresetPaneTabChipLayoutPreferenceKey: PreferenceKey {
    static let defaultValue = PresetPaneTabChipLayoutPreference()

    static func reduce(
        value: inout PresetPaneTabChipLayoutPreference,
        nextValue: () -> PresetPaneTabChipLayoutPreference
    ) {
        let next = nextValue()
        if !next.chipFrames.isEmpty {
            value.chipFrames.merge(next.chipFrames) { _, new in new }
        }
        if let viewport = next.viewportFrame {
            value.viewportFrame = viewport
        }
        if let contentWidth = next.tabsContentWidth {
            value.tabsContentWidth = max(value.tabsContentWidth ?? 0, contentWidth)
        }
    }
}

/// Computed horizontal tab bar layout metrics for Chrome-style compression without scrolling (#4).
public struct HorizontalTabLayoutMetrics: Equatable, Sendable {
    public let chipWidths: [CGFloat]
    public let isCompressed: Bool
    public let showsTitles: Bool
    public let iconSize: CGFloat
    public let horizontalPadding: CGFloat
    public let spacing: CGFloat
    public let showsDetachButton: [Bool]
}

/// SwiftUI view for a single Bento/Tabbed pane's tab bar, macOS-style top-left traffic lights,
/// split/remove menu, hover window-tiling menu trigger, app icons, tear-off controls, and launcher.
public struct PresetPaneTabOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let model: PresetPaneTabOverlayModel
    public let onSelectTab: @MainActor (UUID, Int) -> Void
    public let onTabClicked: (@MainActor (UUID, Int, Bool, Bool) -> Void)?
    public let onTearOffTab: @MainActor (UUID, WindowID) -> Void
    public let onTearOffTabs: (@MainActor (UUID, [WindowID]) -> Void)?
    public let onClearTabSelection: (@MainActor (UUID) -> Void)?
    public let onLaunchApp: @MainActor (UUID, String) -> Void
    public let onToggleZoomPane: (@MainActor (UUID) -> Void)?
    public let onCloseWindow: (@MainActor (WindowID) -> Void)?
    public let onClosePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)?
    public let onMinimizeWindow: (@MainActor (WindowID) -> Void)?
    public let onMinimizePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)?
    public let onReorderTab: (@MainActor (UUID, WindowID, Int) -> Void)?
    public let onSplitPane: (@MainActor (UUID, BentoSplitAxisRecord) -> Void)?
    public let onRemovePane: (@MainActor (UUID) -> Void)?
    public let onSelectSnapZone: (@MainActor (UUID, SnapZone) -> Void)?
    public let onToggleNativeFullscreen: (@MainActor (WindowID) -> Void)?
    public let onZoomButtonHoverChanged: (@MainActor (UUID, Bool) -> Void)?
    public let onTabDragChanged: (@MainActor (UUID, WindowID, CGPoint, Bool) -> Void)?
    public let onTabDragEnded: (@MainActor (UUID, WindowID, Int, CGSize, CGPoint, Bool) -> Void)?
    public let onSelectPreset: (@MainActor (UUID) -> Void)?
    public let onSelectCanvasBounds: (@MainActor (UUID, PersistedRect) -> Void)?
    public let onContainerDragChanged: (@MainActor (UUID, CGSize) -> Void)?
    public let onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)?
    public let onContainerDragAtPointChanged: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)?
    public let onContainerDragAtPointEnded: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)?
    public let onContainerDoubleClick: (@MainActor (UUID) -> Void)?
    public let onQuitApp: (@MainActor (WindowID, Bool) -> Void)?
    public let onReflowAsGrid: (@MainActor () -> Void)?
    public let onRaiseFloats: (@MainActor () -> Void)?
    public let onWindowBehavior: (@MainActor (WindowID) -> Void)?
    public let onShowInStages: (@MainActor (WindowID) -> Void)?
    public let onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)?
    public let onToggleVerticalTabs: (@MainActor (UUID) -> Void)?
    public let onSetTabBarPlacement: (@MainActor (PresetTabBarPlacement) -> Void)?
    public let onToggleVerticalRailCompact: (@MainActor (UUID) -> Void)?
    public let onLiveTabChipFramesChanged: (@MainActor @Sendable (UUID, [WindowID: CGRect]) -> Void)?
    public let onRequestEmptyPaneFocus: (@MainActor (UUID) -> Void)?
    @State private var launcherQuery: String = ""
    @FocusState private var isLauncherSearchFocused: Bool
    @State private var draggingWindowID: WindowID?
    @State private var draggingWindowIDs: Set<WindowID> = []
    @State private var draggingSourceIndex: Int?
    @State private var dragTranslation: CGSize = .zero
    @State private var measuredChipFrames: [WindowID: CGRect] = [:]
    @State private var liveReorderTargetIndex: Int?
    @State private var lastCompletedTabDragUptime: TimeInterval = 0
    @State private var isHoveringTrafficLights: Bool = false
    @State private var optionMonitor = OptionModifierMonitor()

    public init(
        model: PresetPaneTabOverlayModel,
        onSelectTab: @escaping @MainActor (UUID, Int) -> Void,
        onTabClicked: (@MainActor (UUID, Int, Bool, Bool) -> Void)? = nil,
        onTearOffTab: @escaping @MainActor (UUID, WindowID) -> Void,
        onTearOffTabs: (@MainActor (UUID, [WindowID]) -> Void)? = nil,
        onClearTabSelection: (@MainActor (UUID) -> Void)? = nil,
        onLaunchApp: @escaping @MainActor (UUID, String) -> Void,
        onToggleZoomPane: (@MainActor (UUID) -> Void)? = nil,
        onCloseWindow: (@MainActor (WindowID) -> Void)? = nil,
        onClosePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)? = nil,
        onMinimizeWindow: (@MainActor (WindowID) -> Void)? = nil,
        onMinimizePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)? = nil,
        onReorderTab: (@MainActor (UUID, WindowID, Int) -> Void)? = nil,
        onSplitPane: (@MainActor (UUID, BentoSplitAxisRecord) -> Void)? = nil,
        onRemovePane: (@MainActor (UUID) -> Void)? = nil,
        onSelectSnapZone: (@MainActor (UUID, SnapZone) -> Void)? = nil,
        onToggleNativeFullscreen: (@MainActor (WindowID) -> Void)? = nil,
        onZoomButtonHoverChanged: (@MainActor (UUID, Bool) -> Void)? = nil,
        onTabDragChanged: (@MainActor (UUID, WindowID, CGPoint, Bool) -> Void)? = nil,
        onTabDragEnded: (@MainActor (UUID, WindowID, Int, CGSize, CGPoint, Bool) -> Void)? = nil,
        onSelectPreset: (@MainActor (UUID) -> Void)? = nil,
        onSelectCanvasBounds: (@MainActor (UUID, PersistedRect) -> Void)? = nil,
        onContainerDragChanged: (@MainActor (UUID, CGSize) -> Void)? = nil,
        onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)? = nil,
        onContainerDragAtPointChanged: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)? = nil,
        onContainerDragAtPointEnded: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)? = nil,
        onContainerDoubleClick: (@MainActor (UUID) -> Void)? = nil,
        onQuitApp: (@MainActor (WindowID, Bool) -> Void)? = nil,
        onReflowAsGrid: (@MainActor () -> Void)? = nil,
        onRaiseFloats: (@MainActor () -> Void)? = nil,
        onWindowBehavior: (@MainActor (WindowID) -> Void)? = nil,
        onShowInStages: (@MainActor (WindowID) -> Void)? = nil,
        onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)? = nil,
        onToggleVerticalTabs: (@MainActor (UUID) -> Void)? = nil,
        onSetTabBarPlacement: (@MainActor (PresetTabBarPlacement) -> Void)? = nil,
        onToggleVerticalRailCompact: (@MainActor (UUID) -> Void)? = nil,
        onLiveTabChipFramesChanged: (@MainActor @Sendable (UUID, [WindowID: CGRect]) -> Void)? = nil,
        onRequestEmptyPaneFocus: (@MainActor (UUID) -> Void)? = nil
    ) {
        self.model = model
        self.onSelectTab = onSelectTab
        self.onTabClicked = onTabClicked
        self.onTearOffTab = onTearOffTab
        self.onTearOffTabs = onTearOffTabs
        self.onClearTabSelection = onClearTabSelection
        self.onLaunchApp = onLaunchApp
        self.onToggleZoomPane = onToggleZoomPane
        self.onCloseWindow = onCloseWindow
        self.onClosePaneAllWindows = onClosePaneAllWindows
        self.onMinimizeWindow = onMinimizeWindow
        self.onMinimizePaneAllWindows = onMinimizePaneAllWindows
        self.onReorderTab = onReorderTab
        self.onSplitPane = onSplitPane
        self.onRemovePane = onRemovePane
        self.onSelectSnapZone = onSelectSnapZone
        self.onToggleNativeFullscreen = onToggleNativeFullscreen
        self.onZoomButtonHoverChanged = onZoomButtonHoverChanged
        self.onTabDragChanged = onTabDragChanged
        self.onTabDragEnded = onTabDragEnded
        self.onSelectPreset = onSelectPreset
        self.onSelectCanvasBounds = onSelectCanvasBounds
        self.onContainerDragChanged = onContainerDragChanged
        self.onContainerDragEnded = onContainerDragEnded
        self.onContainerDragAtPointChanged = onContainerDragAtPointChanged
        self.onContainerDragAtPointEnded = onContainerDragAtPointEnded
        self.onContainerDoubleClick = onContainerDoubleClick
        self.onQuitApp = onQuitApp
        self.onReflowAsGrid = onReflowAsGrid
        self.onRaiseFloats = onRaiseFloats
        self.onWindowBehavior = onWindowBehavior
        self.onShowInStages = onShowInStages
        self.onRemoveFromCurrentStage = onRemoveFromCurrentStage
        self.onToggleVerticalTabs = onToggleVerticalTabs
        self.onSetTabBarPlacement = onSetTabBarPlacement
        self.onToggleVerticalRailCompact = onToggleVerticalRailCompact
        self.onLiveTabChipFramesChanged = onLiveTabChipFramesChanged
        self.onRequestEmptyPaneFocus = onRequestEmptyPaneFocus
    }

    private var activeTab: PresetPaneTabItemModel? {
        model.tabs.first(where: \.isActive) ?? model.tabs.first
    }

    private var isVerticalRail: Bool {
        model.placement == .left || model.placement == .right
    }

    private var tooltipPlacement: CompactTooltipPlacement {
        switch model.placement {
        case .top: return .bottom
        case .bottom: return .top
        case .left: return .trailing
        case .right: return .leading
        }
    }

    private var stripCornerRadii: RectangleCornerRadii {
        let r: CGFloat = 8
        switch model.placement {
        case .top:
            return RectangleCornerRadii(topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r)
        case .bottom:
            return RectangleCornerRadii(topLeading: 0, bottomLeading: r, bottomTrailing: r, topTrailing: 0)
        case .left:
            return RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0)
        case .right:
            return RectangleCornerRadii(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
        }
    }

    private var hasSplitOrLayoutActions: Bool {
        (!model.isLockedStructure && (onSplitPane != nil || (model.canRemovePane && onRemovePane != nil)))
            || onReflowAsGrid != nil
            || onRaiseFloats != nil
    }

    public var body: some View {
        let paneID = model.paneID
        let barSize = model.cgTabBarFrame.size
        let liveFramesCallback = onLiveTabChipFramesChanged
        Group {
            if isVerticalRail {
                verticalRailBody
            } else {
                horizontalBarBody
            }
        }
        .coordinateSpace(name: PresetPaneTabOverlayCoordinateSpace.strip)
        .background(
            ObsidianTheme.panelBackground(
                for: colorScheme,
                opacity: model.isAutoHideRevealed
                    ? max(0.94, model.visualStyle.tabBarOpacity)
                    : max(0.84, model.visualStyle.tabBarOpacity * 0.94)
            )
        )
        .opacity(model.isAutoHideRevealed ? 1.0 : model.visualStyle.tabBarOpacity)
        .overlay(
            UnevenRoundedRectangle(cornerRadii: stripCornerRadii, style: .continuous)
                .strokeBorder(
                    model.dropHighlight == nil ? ObsidianTheme.border(for: colorScheme) : highlightBorderColor,
                    lineWidth: model.dropHighlight == nil ? ObsidianTheme.borderWidth : 1.5
                )
        )
        .onPreferenceChange(PresetPaneTabChipLayoutPreferenceKey.self) { preference in
            guard draggingWindowID == nil else { return }
            let stripBounds = CGRect(origin: .zero, size: barSize)
            let clipBounds: CGRect
            if let viewport = preference.viewportFrame {
                let intersected = stripBounds.intersection(viewport)
                clipBounds = (!intersected.isNull && intersected.width >= 1 && intersected.height >= 1)
                    ? intersected
                    : stripBounds
            } else {
                clipBounds = stripBounds
            }
            var clippedFrames: [WindowID: CGRect] = [:]
            clippedFrames.reserveCapacity(preference.chipFrames.count)
            for (windowID, rect) in preference.chipFrames {
                let clipped = rect.intersection(clipBounds)
                if !clipped.isNull && clipped.width >= 1 && clipped.height >= 1 {
                    clippedFrames[windowID] = clipped
                }
            }
            if model.tabs.isEmpty {
                measuredChipFrames = [:]
            } else if !clippedFrames.isEmpty {
                measuredChipFrames = clippedFrames
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    liveFramesCallback?(paneID, clippedFrames)
                }
            } else {
                Task { @MainActor in
                    liveFramesCallback?(paneID, clippedFrames)
                }
            }
        }
        .onAppear {
            optionMonitor.start()
        }
        .onDisappear {
            optionMonitor.stop()
        }
        .contextMenu {
            paneSplitContextMenuItems
        }
    }

    private var trailingContainerDragSpace: some View {
        ContainerDragRegionRepresentable(
            onDragChanged: { translation in
                onContainerDragChanged?(model.paneID, translation)
            },
            onDragEnded: { translation in
                onContainerDragEnded?(model.paneID, translation)
            },
            onDragAtPointChanged: { translation, screenPoint, optionPressed in
                onContainerDragAtPointChanged?(model.paneID, translation, screenPoint, optionPressed)
            },
            onDragAtPointEnded: { translation, screenPoint, optionPressed in
                onContainerDragAtPointEnded?(model.paneID, translation, screenPoint, optionPressed)
            },
            onDoubleClick: {
                onContainerDoubleClick?(model.paneID)
            },
            onBlankClick: {
                onClearTabSelection?(model.paneID)
            }
        )
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var horizontalBarBody: some View {
        HStack(spacing: 6) {
            trafficLightCluster()

            if hasSplitOrLayoutActions {
                paneActionMenuButton
            }

            if onToggleVerticalTabs != nil {
                verticalTabsToggleButton
            }

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 12)

            if model.tabs.isEmpty {
                emptyPaneLauncherStrip
                trailingContainerDragSpace
            } else {
                GeometryReader { proxy in
                    let metrics = PresetPaneTabOverlayController.horizontalTabMetrics(
                        for: model,
                        availableWidth: proxy.size.width
                    )
                    HStack(spacing: 0) {
                        HStack(spacing: metrics.spacing) {
                            ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                                let width = metrics.chipWidths.indices.contains(index)
                                    ? metrics.chipWidths[index]
                                    : nil
                                let showDetach = metrics.showsDetachButton.indices.contains(index)
                                    ? metrics.showsDetachButton[index]
                                    : true
                                tabChip(
                                    tab,
                                    index: index,
                                    horizontalMetrics: metrics,
                                    allocatedWidth: width,
                                    showsDetachButton: showDetach
                                )
                            }
                        }
                        .layoutPriority(1)
                        .background(
                            GeometryReader { viewportProxy in
                                Color.clear.preference(
                                    key: PresetPaneTabChipLayoutPreferenceKey.self,
                                    value: PresetPaneTabChipLayoutPreference(
                                        chipFrames: [:],
                                        viewportFrame: viewportProxy.frame(in: .named(PresetPaneTabOverlayCoordinateSpace.strip))
                                    )
                                )
                            }
                        )
                        trailingContainerDragSpace
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let highlight = model.dropHighlight {
                dropBadge(for: highlight)
            }

            if model.isLockedStructure {
                Image(systemName: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .compactHoverTooltip(
                        L10n.string("overlay.preset_tab.locked_help", language: model.language),
                        placement: tooltipPlacement
                    )
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 8 + min(model.visualStyle.tabBarPadding, 24))
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var verticalRailBody: some View {
        let iconsOnly = (model.displayMode == .iconsOnly)
        return VStack(alignment: iconsOnly ? .center : .leading, spacing: 6) {
            if iconsOnly {
                VStack(spacing: 5) {
                    trafficLightCluster(isCompactVertical: true)
                    if onToggleVerticalTabs != nil
                        || onToggleVerticalRailCompact != nil
                        || hasSplitOrLayoutActions {
                        VStack(spacing: 3) {
                            if onToggleVerticalTabs != nil {
                                verticalTabsToggleButton
                            }
                            if onToggleVerticalRailCompact != nil {
                                verticalRailCollapseButton
                            }
                            if hasSplitOrLayoutActions {
                                paneActionMenuButton
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 4) {
                    trafficLightCluster()
                    Spacer(minLength: 2)
                    if onToggleVerticalTabs != nil {
                        verticalTabsToggleButton
                    }
                    if onToggleVerticalRailCompact != nil {
                        verticalRailCollapseButton
                    }
                    if hasSplitOrLayoutActions {
                        paneActionMenuButton
                    }
                    if model.isLockedStructure {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .compactHoverTooltip(
                                L10n.string("overlay.preset_tab.locked_help", language: model.language),
                                placement: tooltipPlacement
                            )
                    }
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(height: 1)

            if model.tabs.isEmpty {
                if iconsOnly {
                    Button {
                        if let first = model.launcherState.suggestedBundleIDs.first {
                            onLaunchApp(model.paneID, first)
                        }
                    } label: {
                        Image(systemName: "plus.app")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .compactHoverTooltip(
                        L10n.string("overlay.empty_pane.launch_app_here", language: model.language),
                        placement: tooltipPlacement
                    )
                } else {
                    emptyPaneLauncherStrip
                }
            } else {
                let verticalTabList = VStack(alignment: iconsOnly ? .center : .leading, spacing: 4) {
                    ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                        if iconsOnly {
                            iconOnlyTabChip(tab, index: index)
                        } else {
                            tabChip(tab, index: index)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: iconsOnly ? .center : .leading)

                ViewThatFits(in: .vertical) {
                    verticalTabList
                    ScrollView(.vertical, showsIndicators: !iconsOnly) {
                        verticalTabList
                    }
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: PresetPaneTabChipLayoutPreferenceKey.self,
                            value: PresetPaneTabChipLayoutPreference(
                                chipFrames: [:],
                                viewportFrame: proxy.frame(in: .named(PresetPaneTabOverlayCoordinateSpace.strip))
                            )
                        )
                    }
                )
            }

            trailingContainerDragSpace
                .frame(minHeight: 16, maxHeight: .infinity)
        }
        .padding(.horizontal, (iconsOnly ? 3 : 7) + (iconsOnly ? 0 : min(model.visualStyle.tabBarPadding * 0.5, 12)))
        .padding(.vertical, 6 + min(model.visualStyle.tabBarPadding, 24))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var verticalTabsToggleButton: some View {
        let helpKey = isVerticalRail
            ? "overlay.preset_tab.switch_to_horizontal_tabs"
            : "overlay.preset_tab.switch_to_vertical_tabs"
        let helpText = L10n.string(helpKey, language: model.language)
        return Button {
            onToggleVerticalTabs?(model.paneID)
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .semibold))
                .foregroundStyle(isVerticalRail ? ObsidianTheme.primaryAccent(for: colorScheme) : Color.secondary)
                .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                        .fill(isVerticalRail ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.14) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(helpText)
        .compactHoverTooltip(helpText, placement: tooltipPlacement)
    }

    private var verticalRailCollapseButton: some View {
        let isCollapsed = (model.displayMode == .iconsOnly)
        let helpText = isCollapsed
            ? L10n.string("overlay.preset_tab.expand_vertical_rail", language: model.language)
            : L10n.string("overlay.preset_tab.collapse_vertical_rail", language: model.language)
        return Button {
            onToggleVerticalRailCompact?(model.paneID)
        } label: {
            Image(systemName: isCollapsed ? "chevron.right.to.line" : "chevron.left.to.line")
                .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(helpText)
        .compactHoverTooltip(helpText, placement: tooltipPlacement)
    }

    private var paneActionMenuButton: some View {
        let splitMenuHelp = L10n.string("overlay.preset_tab.split_menu_help", language: model.language)
        return Menu {
            paneSplitContextMenuItems
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(splitMenuHelp)
        .compactHoverTooltip(splitMenuHelp, placement: tooltipPlacement)
    }

    private func trafficLightCluster(isCompactVertical: Bool = false) -> some View {
        let currentTab = activeTab
        let paneWindowIDs = model.tabs.map(\.windowID)
        let canClosePane = if model.tabs.isEmpty {
            (model.showEmptyPaneCloseButton && model.canRemovePane && !model.isLockedStructure && onRemovePane != nil)
                || onClosePaneAllWindows != nil
        } else {
            onClosePaneAllWindows != nil || (onCloseWindow != nil && currentTab != nil)
        }
        let closeHelp = model.tabs.isEmpty
            ? L10n.string("overlay.preset_tab.remove_pane_help", language: model.language, fallback: "Remove Empty Pane")
            : L10n.string("overlay.preset_tab.close_pane_all_help", language: model.language, fallback: "Close Pane & All Apps")
        let canMinimize = !model.tabs.isEmpty && (onMinimizePaneAllWindows != nil || (onMinimizeWindow != nil && currentTab != nil))
        let minimizeHelp = L10n.string("overlay.preset_tab.minimize_pane_all_help", language: model.language, fallback: "Minimize All Apps in Pane")
        let canZoomOrTile = onToggleZoomPane != nil || onSelectSnapZone != nil || onToggleNativeFullscreen != nil

        let dotDiameter: CGFloat = isCompactVertical ? 9 : 12
        let dotSpacing: CGFloat = isCompactVertical ? 2.5 : 6
        let mainSymbolSize: CGFloat = isCompactVertical ? 5.5 : 7.5
        let zoomSymbolSize: CGFloat = isCompactVertical ? 5.0 : 6.5

        return HStack(spacing: dotSpacing) {
            trafficLightButton(
                color: ObsidianTheme.trafficRed,
                symbolName: "xmark",
                diameter: dotDiameter,
                symbolSize: mainSymbolSize,
                isEnabled: canClosePane,
                helpText: closeHelp
            ) {
                if model.tabs.isEmpty {
                    if model.canRemovePane && !model.isLockedStructure, let onRemovePane {
                        onRemovePane(model.paneID)
                    } else {
                        onClosePaneAllWindows?(model.paneID, [])
                    }
                } else if let onClosePaneAllWindows {
                    onClosePaneAllWindows(model.paneID, paneWindowIDs)
                } else if let currentTab {
                    onCloseWindow?(currentTab.windowID)
                }
            }

            trafficLightButton(
                color: ObsidianTheme.trafficYellow,
                symbolName: "minus",
                diameter: dotDiameter,
                symbolSize: mainSymbolSize,
                isEnabled: canMinimize,
                helpText: minimizeHelp
            ) {
                if let onMinimizePaneAllWindows {
                    onMinimizePaneAllWindows(model.paneID, paneWindowIDs)
                } else if let currentTab {
                    onMinimizeWindow?(currentTab.windowID)
                }
            }

            trafficLightButton(
                color: ObsidianTheme.trafficGreen,
                symbolName: model.isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                diameter: dotDiameter,
                symbolSize: zoomSymbolSize,
                isEnabled: canZoomOrTile,
                helpText: L10n.string(
                    model.isZoomed ? "snapwheel.action.restore_pane" : "snapwheel.action.zoom_pane",
                    language: model.language,
                    fallback: model.isZoomed ? "Restore Tab Group" : "Fullscreen Tab Group"
                )
            ) {
                onToggleZoomPane?(model.paneID)
            }
            .onHover { hovering in
                guard canZoomOrTile else { return }
                onZoomButtonHoverChanged?(model.paneID, hovering)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringTrafficLights = hovering
        }
    }

    private func trafficLightButton(
        color: Color,
        symbolName: String,
        diameter: CGFloat,
        symbolSize: CGFloat,
        isEnabled: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isEnabled ? color : Color.primary.opacity(0.14))
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(isEnabled ? 0.18 : 0.08), lineWidth: 0.5)
                    )
                if isHoveringTrafficLights && isEnabled {
                    Image(systemName: symbolName)
                        .font(.system(size: symbolSize, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.72))
                }
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(helpText))
        .compactHoverTooltip(helpText, placement: tooltipPlacement)
    }

    @ViewBuilder
    private var paneSplitContextMenuItems: some View {
        if let onSplitPane, !model.isLockedStructure {
            Button {
                onSplitPane(model.paneID, .horizontal)
            } label: {
                Label(
                    L10n.string("settings.bento_box.split_horizontal", language: model.language, fallback: "Split Left / Right"),
                    systemImage: "rectangle.split.2x1"
                )
            }
            Button {
                onSplitPane(model.paneID, .vertical)
            } label: {
                Label(
                    L10n.string("settings.bento_box.split_vertical", language: model.language, fallback: "Split Top / Bottom"),
                    systemImage: "rectangle.split.1x2"
                )
            }
        }
        if model.canRemovePane && !model.isLockedStructure, let onRemovePane {
            if onSplitPane != nil {
                Divider()
            }
            Button(role: .destructive) {
                onRemovePane(model.paneID)
            } label: {
                Label(
                    L10n.string("settings.bento_box.remove_pane", language: model.language),
                    systemImage: "trash"
                )
            }
        }
        if onReflowAsGrid != nil || onRaiseFloats != nil {
            Divider()
        }
        if let onReflowAsGrid {
            Button {
                onReflowAsGrid()
            } label: {
                Label(
                    L10n.string("overlay.preset_tab.reflow_as_grid", language: model.language),
                    systemImage: "square.grid.2x2"
                )
            }
        }
        if let onRaiseFloats {
            Button {
                onRaiseFloats()
            } label: {
                Label(
                    L10n.string("overlay.preset_tab.raise_floats", language: model.language),
                    systemImage: "macwindow.on.rectangle"
                )
            }
        }
        if onSetTabBarPlacement != nil || onToggleVerticalTabs != nil {
            Divider()
        }
        if let onSetTabBarPlacement {
            Menu {
                ForEach(PresetTabBarPlacement.allCases, id: \.self) { side in
                    Button {
                        onSetTabBarPlacement(side)
                    } label: {
                        let titleKey: String = {
                            switch side {
                            case .top: return "settings.bento_box.placement.top"
                            case .bottom: return "settings.bento_box.placement.bottom"
                            case .left: return "settings.bento_box.placement.left"
                            case .right: return "settings.bento_box.placement.right"
                            }
                        }()
                        if model.placement == side {
                            Label(L10n.string(titleKey, language: model.language), systemImage: "checkmark")
                        } else {
                            Text(L10n.string(titleKey, language: model.language))
                        }
                    }
                }
            } label: {
                Label(
                    L10n.string("settings.bento_box.tab_bar_placement", language: model.language),
                    systemImage: "rectangle.inset.filled"
                )
            }
        }
        if onToggleVerticalTabs != nil {
            Button {
                onToggleVerticalTabs?(model.paneID)
            } label: {
                Label(
                    L10n.string(
                        isVerticalRail
                            ? "overlay.preset_tab.switch_to_horizontal_tabs"
                            : "overlay.preset_tab.switch_to_vertical_tabs",
                        language: model.language
                    ),
                    systemImage: "sidebar.left"
                )
            }
        }
        if isVerticalRail, onToggleVerticalRailCompact != nil {
            Button {
                onToggleVerticalRailCompact?(model.paneID)
            } label: {
                Label(
                    L10n.string(
                        model.displayMode == .iconsOnly
                            ? "overlay.preset_tab.expand_vertical_rail"
                            : "overlay.preset_tab.collapse_vertical_rail",
                        language: model.language
                    ),
                    systemImage: model.displayMode == .iconsOnly ? "chevron.right.to.line" : "chevron.left.to.line"
                )
            }
        }
    }

    @ViewBuilder
    private func notificationDotBadge(diameter: CGFloat) -> some View {
        Circle()
            .fill(ObsidianTheme.destructive(for: colorScheme))
            .frame(width: diameter, height: diameter)
            .overlay(
                Circle()
                    .strokeBorder(ObsidianTheme.panelBackground(for: colorScheme, opacity: 1.0), lineWidth: 1.2)
            )
            .shadow(color: ObsidianTheme.destructive(for: colorScheme).opacity(0.45), radius: 1.5, x: 0, y: 0)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func iconOnlyTabChip(_ tab: PresetPaneTabItemModel, index: Int) -> some View {
        let baseTooltipText: String = {
            if let bid = tab.bundleIdentifier {
                let appName = Self.shortAppName(bid)
                return appName.caseInsensitiveCompare(tab.title) == .orderedSame
                    ? tab.title
                    : "\(appName) · \(tab.title)"
            }
            return tab.title
        }()
        let tooltipText: String = {
            if let badge = tab.notificationBadgeLabel, !badge.isEmpty {
                return "\(baseTooltipText) (\(badge))"
            }
            return baseTooltipText
        }()
        let isLeadDragged = (draggingWindowID == tab.windowID)
        let isCompanionDragged = (draggingWindowID != nil && draggingWindowID != tab.windowID && draggingWindowIDs.contains(tab.windowID))
        withChromeTabReorderBehavior(
            tab: tab,
            index: index,
            defaultSpan: 28,
            spacing: 4
        ) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let icon = Self.appIcon(for: tab.bundleIdentifier, pid: tab.pid) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: 16, weight: .medium))
                    }
                }
                if tab.hasNotificationBadge {
                    notificationDotBadge(diameter: 7.0)
                        .offset(x: 2.5, y: -2.0)
                }
                if isLeadDragged && draggingWindowIDs.count > 1 {
                    dragCountPillBadge(count: draggingWindowIDs.count)
                        .offset(x: 5.0, y: -4.0)
                }
            }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .fill(tabPillFillColor(isActive: tab.isActive, isSelected: tab.isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .strokeBorder(
                        tabPillBorderColor(isActive: tab.isActive, isSelected: tab.isSelected),
                        lineWidth: tab.isSelected ? 1.5 : ObsidianTheme.borderWidth
                    )
            )
            .opacity(isCompanionDragged ? 0.45 : 1.0)
            .scaleEffect(isCompanionDragged ? 0.94 : 1.0)
            .overlay(tabInteractionOverlay(tab: tab, index: index, accessibilityTitle: tooltipText))
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PresetPaneTabChipLayoutPreferenceKey.self,
                    value: PresetPaneTabChipLayoutPreference(
                        chipFrames: [tab.windowID: proxy.frame(in: .named(PresetPaneTabOverlayCoordinateSpace.strip))],
                        viewportFrame: nil
                    )
                )
            }
        )
        .compactHoverTooltip(tooltipText, placement: tooltipPlacement)
        .contextMenu {
            tabContextMenuItems(tab, index: index)
        }
    }

    private func shouldIgnoreTabButtonTapAfterDrag(
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        Self.shouldSuppressTabTapAfterDrag(
            isDragging: draggingWindowID != nil,
            lastCompletedDragUptime: lastCompletedTabDragUptime,
            nowUptime: nowUptime
        )
    }

    public static func shouldSuppressTabTapAfterDrag(
        isDragging: Bool,
        lastCompletedDragUptime: TimeInterval,
        nowUptime: TimeInterval,
        cooldownSeconds: TimeInterval = 0.30
    ) -> Bool {
        if isDragging { return true }
        guard lastCompletedDragUptime > 0 else { return false }
        let elapsed = nowUptime - lastCompletedDragUptime
        return elapsed >= 0 && elapsed < cooldownSeconds
    }

    private func dragCountPillBadge(count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(
                Capsule(style: .continuous)
                    .fill(ObsidianTheme.primaryAccent(for: colorScheme))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.65), lineWidth: 0.75)
            )
            .allowsHitTesting(false)
    }

    private func handleChipClick(index: Int, commandPressed: Bool, shiftPressed: Bool) {
        guard !shouldIgnoreTabButtonTapAfterDrag() else { return }
        if let onTabClicked {
            onTabClicked(model.paneID, index, commandPressed, shiftPressed)
        } else {
            onSelectTab(model.paneID, index)
        }
    }

    private func handleChipDragChanged(
        tab: PresetPaneTabItemModel,
        index: Int,
        translation: CGSize,
        screenAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        if draggingWindowID != tab.windowID {
            let selectedIDs = Set(model.tabs.filter(\.isSelected).map(\.windowID))
            draggingWindowIDs = selectedIDs.contains(tab.windowID) && selectedIDs.count > 1
                ? selectedIDs
                : [tab.windowID]
            draggingWindowID = tab.windowID
            draggingSourceIndex = index
        }
        dragTranslation = translation
        let delta = isVerticalRail ? translation.height : translation.width
        let perpDrift = abs(isVerticalRail ? translation.width : translation.height)
        if perpDrift <= 28, model.tabs.count > 1 {
            liveReorderTargetIndex = PresetPaneTabOverlayController.computeReorderTargetIndex(
                sourceIndex: index,
                tabs: model.tabs,
                chipFrames: measuredChipFrames,
                delta: delta,
                isVertical: isVerticalRail
            )
        } else {
            liveReorderTargetIndex = nil
        }
        onTabDragChanged?(
            model.paneID,
            tab.windowID,
            screenAppKitPoint,
            optionPressed
        )
    }

    private func handleChipDragEnded(
        tab: PresetPaneTabItemModel,
        index: Int,
        translation: CGSize,
        screenAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        draggingWindowID = nil
        draggingWindowIDs = []
        draggingSourceIndex = nil
        dragTranslation = .zero
        liveReorderTargetIndex = nil
        lastCompletedTabDragUptime = ProcessInfo.processInfo.systemUptime
        onTabDragEnded?(
            model.paneID,
            tab.windowID,
            index,
            translation,
            screenAppKitPoint,
            optionPressed
        )
    }

    private func tabInteractionOverlay(
        tab: PresetPaneTabItemModel,
        index: Int,
        accessibilityTitle: String
    ) -> some View {
        TabChipInteractionRepresentable(
            accessibilityTitle: accessibilityTitle,
            onClick: { cmd, shift in
                handleChipClick(index: index, commandPressed: cmd, shiftPressed: shift)
            },
            onDragChanged: { translation, screenPoint, optionPressed in
                handleChipDragChanged(
                    tab: tab,
                    index: index,
                    translation: translation,
                    screenAppKitPoint: screenPoint,
                    optionPressed: optionPressed
                )
            },
            onDragEnded: { translation, screenPoint, optionPressed in
                handleChipDragEnded(
                    tab: tab,
                    index: index,
                    translation: translation,
                    screenAppKitPoint: screenPoint,
                    optionPressed: optionPressed
                )
            }
        )
    }

    private func chromeReorderSiblingShift(
        forIndex index: Int,
        tabID: WindowID,
        defaultSpan: CGFloat,
        spacing: CGFloat
    ) -> CGFloat {
        guard draggingWindowID != tabID,
              !draggingWindowIDs.contains(tabID),
              let srcIdx = draggingSourceIndex,
              let dstIdx = liveReorderTargetIndex,
              srcIdx != dstIdx,
              model.tabs.indices.contains(srcIdx) else {
            return 0
        }
        let draggedID = model.tabs[srcIdx].windowID
        let draggedRect = measuredChipFrames[draggedID]
        let measuredSpan = isVerticalRail ? draggedRect?.height : draggedRect?.width
        let effectiveSpan = max(16, (measuredSpan ?? defaultSpan) + spacing)
        if dstIdx > srcIdx, index > srcIdx, index <= dstIdx {
            return -effectiveSpan
        }
        if dstIdx < srcIdx, index < srcIdx, index >= dstIdx {
            return effectiveSpan
        }
        return 0
    }

    private func withChromeTabReorderBehavior<Content: View>(
        tab: PresetPaneTabItemModel,
        index: Int,
        defaultSpan: CGFloat,
        spacing: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isDragged = (draggingWindowID == tab.windowID)
        let isDetachedAxis = isDragged && liveReorderTargetIndex == nil
        let siblingShift = chromeReorderSiblingShift(
            forIndex: index,
            tabID: tab.windowID,
            defaultSpan: defaultSpan,
            spacing: spacing
        )
        let offsetX: CGFloat = isDragged
            ? (!isVerticalRail || isDetachedAxis ? dragTranslation.width : 0)
            : (isVerticalRail ? 0 : siblingShift)
        let offsetY: CGFloat = isDragged
            ? (isVerticalRail || isDetachedAxis ? dragTranslation.height : 0)
            : (isVerticalRail ? siblingShift : 0)
        return content()
            .scaleEffect(isDragged ? 1.03 : 1.0)
            .opacity(isDragged ? 0.94 : 1.0)
            .shadow(color: isDragged ? Color.black.opacity(0.22) : .clear, radius: isDragged ? 6 : 0, x: 0, y: isDragged ? 2 : 0)
            .offset(x: offsetX, y: offsetY)
            .zIndex(isDragged ? 20 : 0)
            .animation(
                (isDragged || reduceMotion) ? nil : .interactiveSpring(response: 0.2, dampingFraction: 0.85),
                value: liveReorderTargetIndex
            )
    }

    private func tabPillFillColor(isActive: Bool, isSelected: Bool = false) -> Color {
        if isSelected {
            return ObsidianTheme.primaryAccent(for: colorScheme)
                .opacity(colorScheme == .dark ? 0.28 : 0.16)
        }
        if !isActive {
            return ObsidianTheme.wellBackground(for: colorScheme).opacity(0.55)
        }
        let card = ObsidianTheme.cardBackground(for: colorScheme)
        switch model.visualStyle.tabTintMode {
        case .neutral: return card
        case .accent: return ObsidianTheme.elevatedBackground(for: colorScheme)
        }
    }

    private func tabPillBorderColor(isActive: Bool, isSelected: Bool = false) -> Color {
        if isSelected {
            return ObsidianTheme.primaryAccent(for: colorScheme)
        }
        if !isActive {
            return ObsidianTheme.border(for: colorScheme).opacity(0.65)
        }
        switch model.visualStyle.tabTintMode {
        case .neutral: return ObsidianTheme.strongBorder(for: colorScheme)
        case .accent: return ObsidianTheme.primaryAccent(for: colorScheme)
        }
    }

    @ViewBuilder
    private func tabContextMenuItems(_ tab: PresetPaneTabItemModel, index: Int) -> some View {
        let selectedIDs = model.tabs.filter(\.isSelected).map(\.windowID)
        if tab.isSelected && selectedIDs.count > 1 {
            if let onTearOffTabs {
                Button(
                    String(
                        format: L10n.string(
                            "overlay.preset_tab.detach_selected_format",
                            language: model.language,
                            fallback: "Detach %d selected tabs to floating windows"
                        ),
                        selectedIDs.count
                    )
                ) {
                    onTearOffTabs(model.paneID, selectedIDs)
                }
            }
            if let onClearTabSelection {
                Button(
                    L10n.string(
                        "overlay.preset_tab.clear_selection",
                        language: model.language,
                        fallback: "Clear tab selection"
                    )
                ) {
                    onClearTabSelection(model.paneID)
                }
            }
            Divider()
        }
        Button(L10n.string("overlay.preset_tab.focus", language: model.language)) {
            onSelectTab(model.paneID, index)
        }
        Button(L10n.string("overlay.preset_tab.detach_help", language: model.language)) {
            onTearOffTab(model.paneID, tab.windowID)
        }
        if let onToggleZoomPane {
            Button(L10n.string("overlay.preset_tab.zoom_help", language: model.language)) {
                onToggleZoomPane(model.paneID)
            }
        }
        if !model.isLockedStructure && (onSplitPane != nil || (model.canRemovePane && onRemovePane != nil))
            || onReflowAsGrid != nil
            || onRaiseFloats != nil {
            Divider()
            paneSplitContextMenuItems
        }
        if onWindowBehavior != nil || onShowInStages != nil || (tab.sharedStageCount >= 2 && onRemoveFromCurrentStage != nil) {
            Divider()
        }
        if let onWindowBehavior {
            Button(L10n.string("window_behavior.menu_item", language: model.language)) {
                onWindowBehavior(tab.windowID)
            }
        }
        if let onShowInStages {
            Button(L10n.string("window_stages.menu_item", language: model.language)) {
                onShowInStages(tab.windowID)
            }
        }
        if tab.sharedStageCount >= 2, let onRemoveFromCurrentStage {
            Button(L10n.string("window_stages.remove_from_this_stage", language: model.language)) {
                onRemoveFromCurrentStage(tab.windowID)
            }
        }
        if onCloseWindow != nil || onQuitApp != nil {
            Divider()
        }
        if let onCloseWindow {
            Button(L10n.string("common.close", language: model.language), role: .destructive) {
                onCloseWindow(tab.windowID)
            }
        }
        if let onQuitApp {
            let relaunch = optionMonitor.isOptionPressed || NSEvent.modifierFlags.contains(.option)
            Button(
                L10n.string(
                    relaunch ? "overlay.preset_tab.relaunch_app" : "overlay.preset_tab.quit_app",
                    language: model.language
                ),
                role: .destructive
            ) {
                onQuitApp(tab.windowID, relaunch)
            }
        }
    }

    @ViewBuilder
    private func tabChip(
        _ tab: PresetPaneTabItemModel,
        index: Int,
        horizontalMetrics: HorizontalTabLayoutMetrics? = nil,
        allocatedWidth: CGFloat? = nil,
        showsDetachButton: Bool = true
    ) -> some View {
        let labelScale = max(0.85, min(1.35, model.visualStyle.tabHeight / 28.0))
        let showsTitles = horizontalMetrics?.showsTitles ?? true
        let iconSide = horizontalMetrics?.iconSize ?? (18 * labelScale)
        let horizontalPad = horizontalMetrics?.horizontalPadding ?? 8
        let isCompressedHorizontal = !isVerticalRail && (horizontalMetrics?.isCompressed == true)
        let maxChipWidth: CGFloat? = isVerticalRail
            ? nil
            : (isCompressedHorizontal ? nil : (model.visualStyle.tabWidthStyle == .narrow ? 136 : nil))
        let textColor = BentoTabBarVisualStyle.swiftUIColor(
            for: tab.isActive ? model.visualStyle.activeTextColor : model.visualStyle.inactiveTextColor,
            colorScheme: colorScheme
        )
        let isLeadDragged = (draggingWindowID == tab.windowID)
        let isCompanionDragged = (draggingWindowID != nil && draggingWindowID != tab.windowID && draggingWindowIDs.contains(tab.windowID))
        let chipCard = HStack(spacing: isVerticalRail ? 6 : 4) {
            if isVerticalRail {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        tab.isSelected || tab.isActive
                            ? ObsidianTheme.primaryAccent(for: colorScheme)
                            : Color.clear
                    )
                    .frame(width: 3, height: 14)
            }
            HStack(spacing: isVerticalRail ? 6 : 4) {
                ZStack(alignment: .topTrailing) {
                    if let icon = Self.appIcon(for: tab.bundleIdentifier, pid: tab.pid) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .frame(width: iconSide, height: iconSide)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: max(10, iconSide * 0.78), weight: .medium))
                            .foregroundStyle(textColor.opacity(0.85))
                            .frame(width: iconSide, height: iconSide)
                    }
                    if tab.hasNotificationBadge {
                        notificationDotBadge(diameter: 6.5)
                            .offset(x: 2.5, y: -2.0)
                    }
                }
                if showsTitles {
                    Text(tab.title)
                        .font(.system(size: 12 * labelScale, weight: (tab.isActive || tab.isSelected) ? .semibold : .regular))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(
                maxWidth: isCompressedHorizontal ? .infinity : maxChipWidth,
                alignment: showsTitles ? .leading : .center
            )
            .contentShape(Rectangle())
            .overlay(tabInteractionOverlay(tab: tab, index: index, accessibilityTitle: tab.title))

            if tab.sharedStageCount > 1 && showsDetachButton {
                if showsDetachButton {
                    Button {
                        onShowInStages?(tab.windowID)
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "square.on.square")
                                .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold))
                            Text("\(tab.sharedStageCount)")
                        }
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            ObsidianTheme.primaryAccent(for: colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12),
                            in: RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("window_stages.shared_badge_tooltip", language: model.language))
                    .compactHoverTooltip(
                        L10n.string("window_stages.shared_badge_tooltip", language: model.language),
                        placement: tooltipPlacement
                    )
                }
            }

            if isVerticalRail {
                Spacer(minLength: 2)
            }

            if showsDetachButton {
                DetachTabButtonView(
                    helpText: L10n.string("overlay.preset_tab.detach_help", language: model.language),
                    tooltipPlacement: tooltipPlacement
                ) {
                    onTearOffTab(model.paneID, tab.windowID)
                }
            }
        }
        .padding(.horizontal, horizontalPad)
        .padding(.vertical, (isVerticalRail ? 5 : 3) * labelScale)
        .frame(
            width: isCompressedHorizontal ? allocatedWidth : nil,
            alignment: showsTitles ? .leading : .center
        )
        .frame(maxWidth: isVerticalRail ? .infinity : nil, alignment: .leading)
        .background(
            RoundedRectangle(
                cornerRadius: isVerticalRail ? ObsidianTheme.cardCornerRadius : ObsidianTheme.tabCornerRadius,
                style: .continuous
            )
            .fill(tabPillFillColor(isActive: tab.isActive, isSelected: tab.isSelected))
            .overlay(
                RoundedRectangle(
                    cornerRadius: isVerticalRail ? ObsidianTheme.cardCornerRadius : ObsidianTheme.tabCornerRadius,
                    style: .continuous
                )
                .strokeBorder(
                    tabPillBorderColor(isActive: tab.isActive, isSelected: tab.isSelected),
                    lineWidth: tab.isSelected ? 1.5 : ObsidianTheme.borderWidth
                )
            )
        )
        .overlay(alignment: .topTrailing) {
            if isLeadDragged && draggingWindowIDs.count > 1 {
                dragCountPillBadge(count: draggingWindowIDs.count)
                    .offset(x: 4, y: -5)
            }
        }
        .opacity(isCompanionDragged ? 0.45 : 1.0)
        .scaleEffect(isCompanionDragged ? 0.94 : 1.0)
        .overlay(alignment: .bottom) {
            if !isVerticalRail && tab.isActive {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(ObsidianTheme.primaryAccent(for: colorScheme))
                    .frame(height: 1.5)
                    .padding(.horizontal, 6)
            }
        }
        let chipContent = withChromeTabReorderBehavior(
            tab: tab,
            index: index,
            defaultSpan: isVerticalRail ? (28 * labelScale) : (allocatedWidth ?? 96),
            spacing: isVerticalRail ? 4 : (horizontalMetrics?.spacing ?? 5)
        ) {
            chipCard
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PresetPaneTabChipLayoutPreferenceKey.self,
                    value: PresetPaneTabChipLayoutPreference(
                        chipFrames: [tab.windowID: proxy.frame(in: .named(PresetPaneTabOverlayCoordinateSpace.strip))],
                        viewportFrame: nil
                    )
                )
            }
        )
        .contextMenu {
            tabContextMenuItems(tab, index: index)
        }

        if !showsTitles {
            chipContent
                .compactHoverTooltip(tab.title, placement: tooltipPlacement)
        } else {
            chipContent
        }
    }

    @ViewBuilder
    private var emptyPaneLauncherStrip: some View {
        HStack(spacing: 4) {
            if let pending = model.launcherState.pendingLaunchBundleID {
                Label(
                    String(
                        format: L10n.string("overlay.preset_tab.launching_format", language: model.language, fallback: "Launching %@…"),
                        Self.shortAppName(pending)
                    ),
                    systemImage: "hourglass"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                let candidates = model.launcherState.suggestedBundleIDs.isEmpty
                    ? ["com.apple.Safari", "com.apple.Terminal", "com.apple.finder"]
                    : model.launcherState.suggestedBundleIDs
                let filtered = launcherQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? candidates
                    : candidates.filter {
                        Self.shortAppName($0).localizedCaseInsensitiveContains(launcherQuery)
                            || $0.localizedCaseInsensitiveContains(launcherQuery)
                    }
                Text(L10n.string("overlay.preset_tab.empty_pane", language: model.language, fallback: "Empty Pane"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TextField(L10n.string("overlay.preset_tab.search_apps", language: model.language, fallback: "Launch app…"), text: $launcherQuery)
                    .textFieldStyle(.plain)
                    .font(.caption2)
                    .frame(width: 82)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.wellBackground(for: colorScheme))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                            )
                    )
                    .focused($isLauncherSearchFocused)
                    .onChange(of: isLauncherSearchFocused) { _, focused in
                        if focused {
                            onRequestEmptyPaneFocus?(model.paneID)
                        }
                    }
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            onRequestEmptyPaneFocus?(model.paneID)
                            isLauncherSearchFocused = true
                        }
                    )
                ForEach(filtered.prefix(4), id: \.self) { bundleID in
                    Button {
                        onLaunchApp(model.paneID, bundleID)
                    } label: {
                        Label(Self.shortAppName(bundleID), systemImage: "plus.app")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.cardBackground(for: colorScheme))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                            )
                    )
                }
            }
        }
    }

    private func dropBadge(for highlight: PresetPaneDropHighlight) -> some View {
        let text: String
        let tone: GlassSurfaceTone
        switch highlight {
        case .mergeTab:
            text = L10n.string("overlay.preset_tab.merge_tab", language: model.language, fallback: "Merge Tab")
            tone = .info
        case .optionSwap:
            text = L10n.string("overlay.preset_tab.option_swap", language: model.language, fallback: "Option Swap")
            tone = .warning
        case .splitPane:
            text = L10n.string("overlay.preset_tab.split_pane", language: model.language, fallback: "Split Pane")
            tone = .success
        case .splitRejectedLocked:
            text = L10n.string("overlay.preset_tab.structure_locked", language: model.language, fallback: "Structure Locked")
            tone = .error
        }
        return GlassStatusBadge(text, tone: tone, compact: true)
    }

    private var highlightBorderColor: Color {
        switch model.dropHighlight {
        case .mergeTab: return ObsidianTheme.primaryAccent(for: colorScheme)
        case .optionSwap: return ObsidianTheme.warning(for: colorScheme)
        case .splitPane: return ObsidianTheme.primaryAccent(for: colorScheme)
        case .splitRejectedLocked: return ObsidianTheme.destructive(for: colorScheme)
        case .none: return .clear
        }
    }

    @MainActor
    private static let maxIconCacheEntries = 64
    @MainActor
    private static let maxMissingIconEntries = 128
    @MainActor
    private static var iconCache: [String: NSImage] = [:]
    @MainActor
    private static var iconCacheOrder: [String] = []
    @MainActor
    private static var missingBundleIDs: Set<String> = []

    @MainActor
    fileprivate static func appIcon(for bundleID: String?, pid: pid_t? = nil) -> NSImage? {
        let normalizedBundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey: String? = (normalizedBundleID?.isEmpty == false) ? "bid:\(normalizedBundleID!)" : nil
        if let cacheKey, let cached = iconCache[cacheKey] {
            return cached
        }

        func preparedIcon(_ raw: NSImage?, storeInCache: Bool = true) -> NSImage? {
            guard let raw else { return nil }
            let sized = (raw.copy() as? NSImage) ?? raw
            sized.size = NSSize(width: 32, height: 32)
            if storeInCache, let cacheKey {
                if iconCache[cacheKey] == nil {
                    if iconCache.count >= maxIconCacheEntries, !iconCacheOrder.isEmpty {
                        let evicted = iconCacheOrder.removeFirst()
                        iconCache.removeValue(forKey: evicted)
                    }
                    iconCacheOrder.append(cacheKey)
                }
                iconCache[cacheKey] = sized
                if let normalizedBundleID {
                    missingBundleIDs.remove(normalizedBundleID)
                }
            }
            return sized
        }

        // 1. Live running process icon by PID (never cached by pid to avoid PID-reuse poisoning)
        if let pid, pid > 0, let runningApp = NSRunningApplication(processIdentifier: pid),
           let icon = preparedIcon(runningApp.icon, storeInCache: cacheKey != nil) {
            return icon
        }

        if let normalizedBundleID, !normalizedBundleID.isEmpty {
            if missingBundleIDs.contains(normalizedBundleID) {
                return nil
            }
            // 2. Running application matching bundle identifier
            if let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: normalizedBundleID).first,
               let icon = preparedIcon(runningApp.icon) {
                return icon
            }

            // 3. Standard LaunchServices lookup
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: normalizedBundleID) {
                return preparedIcon(NSWorkspace.shared.icon(forFile: appURL.path))
            }

            // 4. Fallback to already-loaded InstalledApplicationCatalog without blocking view body
            if InstalledApplicationCatalog.shared.isLoaded,
               let entry = InstalledApplicationCatalog.shared.applications.first(where: {
                   $0.bundleIdentifier.caseInsensitiveCompare(normalizedBundleID) == .orderedSame
               }) {
                return preparedIcon(NSWorkspace.shared.icon(forFile: entry.bundleURL.path))
            }

            if InstalledApplicationCatalog.shared.isLoaded {
                if missingBundleIDs.count >= maxMissingIconEntries {
                    missingBundleIDs.removeAll(keepingCapacity: true)
                }
                missingBundleIDs.insert(normalizedBundleID)
            }
        }

        return nil
    }

    private static func shortAppName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}

private struct DetachTabButtonView: View {
    let helpText: String
    let tooltipPlacement: CompactTooltipPlacement
    let action: @MainActor () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .medium))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(helpText)
        .onHover { hovering in
            isHovering = hovering
        }
        .compactHoverTooltip(helpText, placement: tooltipPlacement)
    }
}

/// Native-style green-button hover menu ("Move & Resize", "Fill & Arrange", "Full Screen")
/// presented in a floating `LiquidGlassPanel` anchored under a pane's green traffic-light button.
private struct PaneZoomHoverMenuView: View {
    let model: PresetPaneTabOverlayModel
    let canZoomPane: Bool
    let canSplitPane: Bool
    let canToggleNativeFullscreen: Bool
    let onSelectSnapZone: @MainActor (UUID, SnapZone) -> Void
    let onSplitPane: @MainActor (UUID, BentoSplitAxisRecord) -> Void
    let onToggleZoomPane: @MainActor (UUID) -> Void
    let onToggleNativeFullscreen: @MainActor (WindowID) -> Void
    let onMenuHoverChanged: @MainActor (Bool) -> Void

    private var activeTab: PresetPaneTabItemModel? {
        model.tabs.first(where: \.isActive) ?? model.tabs.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(L10n.string("overlay.preset_tab.move_and_resize", language: model.language, fallback: "Move & Resize"))

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    snapTile(zone: .leftHalf, rects: [CGRect(x: 0.06, y: 0.08, width: 0.41, height: 0.84)])
                    snapTile(zone: .rightHalf, rects: [CGRect(x: 0.53, y: 0.08, width: 0.41, height: 0.84)])
                    snapTile(zone: .topHalf, rects: [CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.39)])
                    snapTile(zone: .bottomHalf, rects: [CGRect(x: 0.06, y: 0.53, width: 0.88, height: 0.39)])
                }
                HStack(spacing: 6) {
                    snapTile(zone: .leftTwoThirds, rects: [CGRect(x: 0.06, y: 0.08, width: 0.58, height: 0.84)])
                    snapTile(zone: .centerTwoThirds, rects: [CGRect(x: 0.20, y: 0.16, width: 0.60, height: 0.68)])
                    snapTile(zone: .rightTwoThirds, rects: [CGRect(x: 0.36, y: 0.08, width: 0.58, height: 0.84)])
                }
            }

            Divider()

            sectionHeader(L10n.string("overlay.preset_tab.fill_and_arrange", language: model.language, fallback: "Fill & Arrange"))

            HStack(spacing: 6) {
                tileButton(
                    caption: L10n.string("overlay.preset_tab.fill", language: model.language, fallback: "Fill"),
                    rects: [CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.84)],
                    isEnabled: true
                ) {
                    onSelectSnapZone(model.paneID, .maximize)
                }

                tileButton(
                    caption: L10n.localizedTitle(for: .center, language: model.language),
                    rects: [CGRect(x: 0.20, y: 0.16, width: 0.60, height: 0.68)],
                    isEnabled: true
                ) {
                    onSelectSnapZone(model.paneID, .center)
                }

                tileButton(
                    caption: L10n.string("overlay.preset_tab.arrange_left_right", language: model.language, fallback: "Left & Right"),
                    rects: [
                        CGRect(x: 0.06, y: 0.08, width: 0.41, height: 0.84),
                        CGRect(x: 0.53, y: 0.08, width: 0.41, height: 0.84)
                    ],
                    isEnabled: canSplitPane
                ) {
                    onSplitPane(model.paneID, .horizontal)
                }

                tileButton(
                    caption: L10n.string("overlay.preset_tab.arrange_top_bottom", language: model.language, fallback: "Top & Bottom"),
                    rects: [
                        CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.39),
                        CGRect(x: 0.06, y: 0.53, width: 0.88, height: 0.39)
                    ],
                    isEnabled: canSplitPane
                ) {
                    onSplitPane(model.paneID, .vertical)
                }
            }

            Divider()

            sectionHeader(L10n.string("overlay.preset_tab.full_screen", language: model.language, fallback: "Full Screen"))

            VStack(spacing: 3) {
                actionRow(
                    title: L10n.string(
                        model.isZoomed ? "snapwheel.action.restore_pane" : "snapwheel.action.zoom_pane",
                        language: model.language,
                        fallback: model.isZoomed ? "Restore Tab Group" : "Fullscreen Tab Group"
                    ),
                    systemImage: model.isZoomed
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right",
                    isEnabled: canZoomPane
                ) {
                    onToggleZoomPane(model.paneID)
                }

                actionRow(
                    title: L10n.string(
                        "overlay.preset_tab.native_fullscreen_app",
                        language: model.language,
                        fallback: "App macOS Full Screen"
                    ),
                    systemImage: "macwindow.on.rectangle",
                    isEnabled: canToggleNativeFullscreen && activeTab != nil
                ) {
                    if let activeTab {
                        onToggleNativeFullscreen(activeTab.windowID)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 244, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering in
            onMenuHoverChanged(hovering)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func snapTile(zone: SnapZone, rects: [CGRect]) -> some View {
        ZoomMenuTileButton(
            caption: nil,
            helpText: L10n.localizedTitle(for: zone, language: model.language),
            normalizedRects: rects,
            isEnabled: true
        ) {
            onSelectSnapZone(model.paneID, zone)
        }
    }

    private func tileButton(
        caption: String,
        rects: [CGRect],
        isEnabled: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        ZoomMenuTileButton(
            caption: caption,
            helpText: caption,
            normalizedRects: rects,
            isEnabled: isEnabled,
            action: action
        )
    }

    private func actionRow(
        title: String,
        systemImage: String,
        isEnabled: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        ZoomMenuActionRowButton(
            title: title,
            systemImage: systemImage,
            isEnabled: isEnabled,
            action: action
        )
    }
}

private struct ZoomMenuTileButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let caption: String?
    let helpText: String
    let normalizedRects: [CGRect]
    let isEnabled: Bool
    let action: @MainActor () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        Button(action: action) {
            VStack(spacing: 3) {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(isHovered ? 0.10 : 0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .strokeBorder(
                                        isHovered ? accent.opacity(0.65) : Color.primary.opacity(0.22),
                                        lineWidth: 0.9
                                    )
                            )
                        ForEach(Array(normalizedRects.enumerated()), id: \.offset) { _, norm in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(isHovered ? accent : Color.primary.opacity(0.45))
                                .frame(
                                    width: max(4, proxy.size.width * norm.width),
                                    height: max(4, proxy.size.height * norm.height)
                                )
                                .offset(
                                    x: proxy.size.width * norm.minX,
                                    y: proxy.size.height * norm.minY
                                )
                        }
                    }
                }
                .frame(width: 44, height: 28)

                if let caption {
                    Text(caption)
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .medium))
                        .foregroundStyle(isEnabled ? .primary : .tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(3)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .fill(isHovered ? accent.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.45)
        .accessibilityLabel(helpText)
        .compactHoverTooltip(helpText, placement: .bottom)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ZoomMenuActionRowButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: @MainActor () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isEnabled ? (isHovered ? accent : Color.secondary) : Color.secondary.opacity(0.45))
                    .frame(width: 14)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .fill(isHovered && isEnabled ? accent.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct AutoHideEdgeHandleView: View {
    let placement: PresetTabBarPlacement

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.primary.opacity(0.32))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.75)
            )
            .padding(placement == .top || placement == .bottom ? .vertical : .horizontal, 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
internal final class ContainerDragRegionNSView: NSView {
    var onDragChanged: (@MainActor (CGSize) -> Void)?
    var onDragEnded: (@MainActor (CGSize) -> Void)?
    var onDragAtPointChanged: (@MainActor (CGSize, CGPoint, Bool) -> Void)?
    var onDragAtPointEnded: (@MainActor (CGSize, CGPoint, Bool) -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    var onBlankClick: (@MainActor () -> Void)?

    private var dragStartScreenAppKit: CGPoint?
    private var didStartDrag: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityIdentifier("OpenStage.PresetPaneTabBar.ContainerDragRegion")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func screenAppKitPoint(for event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dragStartScreenAppKit = nil
            didStartDrag = false
            onDoubleClick?()
            return
        }
        dragStartScreenAppKit = screenAppKitPoint(for: event)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let current = screenAppKitPoint(for: event)
        guard let start = dragStartScreenAppKit else {
            dragStartScreenAppKit = current
            didStartDrag = false
            return
        }
        let dx = current.x - start.x
        let dyCG = start.y - current.y
        if !didStartDrag {
            guard hypot(dx, dyCG) >= 5.0 else { return }
            didStartDrag = true
            CompactHoverTooltipController.shared.dismiss()
        }
        let translation = CGSize(width: dx, height: dyCG)
        let optionPressed = event.modifierFlags.contains(.option)
        if let onDragAtPointChanged {
            onDragAtPointChanged(translation, current, optionPressed)
        } else {
            onDragChanged?(translation)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStartScreenAppKit = nil
            didStartDrag = false
        }
        guard let start = dragStartScreenAppKit else { return }
        guard didStartDrag else {
            onBlankClick?()
            return
        }
        let current = screenAppKitPoint(for: event)
        let dx = current.x - start.x
        let dyCG = start.y - current.y
        let translation = CGSize(width: dx, height: dyCG)
        let optionPressed = event.modifierFlags.contains(.option)
        if let onDragAtPointEnded {
            onDragAtPointEnded(translation, current, optionPressed)
        } else {
            onDragEnded?(translation)
        }
    }
}

private struct ContainerDragRegionRepresentable: NSViewRepresentable {
    let onDragChanged: (@MainActor (CGSize) -> Void)?
    let onDragEnded: (@MainActor (CGSize) -> Void)?
    let onDragAtPointChanged: (@MainActor (CGSize, CGPoint, Bool) -> Void)?
    let onDragAtPointEnded: (@MainActor (CGSize, CGPoint, Bool) -> Void)?
    let onDoubleClick: (@MainActor () -> Void)?
    let onBlankClick: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> ContainerDragRegionNSView {
        let view = ContainerDragRegionNSView()
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.onDragAtPointChanged = onDragAtPointChanged
        view.onDragAtPointEnded = onDragAtPointEnded
        view.onDoubleClick = onDoubleClick
        view.onBlankClick = onBlankClick
        return view
    }

    func updateNSView(_ nsView: ContainerDragRegionNSView, context: Context) {
        nsView.onDragChanged = onDragChanged
        nsView.onDragEnded = onDragEnded
        nsView.onDragAtPointChanged = onDragAtPointChanged
        nsView.onDragAtPointEnded = onDragAtPointEnded
        nsView.onDoubleClick = onDoubleClick
        nsView.onBlankClick = onBlankClick
    }
}

/// Native AppKit first-mouse click & drag surface for tab chips inside non-activating floating panels.
/// Eliminates SwiftUI `Button` + `DragGesture` first-mouse swallowing so unfocused/inactive tabs and
/// multi-selected tab groups can be clicked (`⌘`/`⇧`) or dragged immediately without focusing first.
@MainActor
internal final class TabChipInteractionNSView: NSView {
    static let dragStartThreshold: CGFloat = 4.0

    var onClick: (@MainActor (Bool, Bool) -> Void)?
    var onDragChanged: (@MainActor (CGSize, CGPoint, Bool) -> Void)?
    var onDragEnded: (@MainActor (CGSize, CGPoint, Bool) -> Void)?

    private var dragStartScreenAppKit: CGPoint?
    private var mouseDownModifiers: NSEvent.ModifierFlags = []
    private var didStartDrag: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let current = NSApp?.currentEvent {
            switch current.type {
            case .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                 .scrollWheel, .mouseMoved, .mouseEntered, .mouseExited:
                return nil
            case .leftMouseDown where current.modifierFlags.contains(.control):
                return nil
            default:
                break
            }
        }
        return self
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(false, false)
        return true
    }

    private func screenAppKitPoint(for event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        simulatePointerDown(screenAppKitPoint: screenAppKitPoint(for: event), modifiers: event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        simulatePointerDragged(screenAppKitPoint: screenAppKitPoint(for: event), modifiers: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        simulatePointerUp(
            screenAppKitPoint: screenAppKitPoint(for: event),
            localPoint: local,
            modifiers: event.modifierFlags
        )
    }

    func simulatePointerDown(screenAppKitPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        dragStartScreenAppKit = screenAppKitPoint
        mouseDownModifiers = modifiers
        didStartDrag = false
    }

    func simulatePointerDragged(screenAppKitPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let start = dragStartScreenAppKit else {
            dragStartScreenAppKit = screenAppKitPoint
            mouseDownModifiers = modifiers
            didStartDrag = false
            return
        }
        let dx = screenAppKitPoint.x - start.x
        let dyCG = start.y - screenAppKitPoint.y
        if !didStartDrag {
            guard hypot(dx, dyCG) >= Self.dragStartThreshold else { return }
            didStartDrag = true
            CompactHoverTooltipController.shared.dismiss()
        }
        onDragChanged?(
            CGSize(width: dx, height: dyCG),
            screenAppKitPoint,
            modifiers.contains(.option)
        )
    }

    func simulatePointerUp(screenAppKitPoint: CGPoint, localPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        defer {
            dragStartScreenAppKit = nil
            mouseDownModifiers = []
            didStartDrag = false
        }
        guard let start = dragStartScreenAppKit else { return }
        if didStartDrag {
            let dx = screenAppKitPoint.x - start.x
            let dyCG = start.y - screenAppKitPoint.y
            onDragEnded?(
                CGSize(width: dx, height: dyCG),
                screenAppKitPoint,
                modifiers.contains(.option)
            )
            return
        }
        guard bounds.insetBy(dx: -8, dy: -8).contains(localPoint) else { return }
        let combined = modifiers.union(mouseDownModifiers.intersection([.command, .shift]))
        onClick?(combined.contains(.command), combined.contains(.shift))
    }
}

private struct TabChipInteractionRepresentable: NSViewRepresentable {
    let accessibilityTitle: String
    let onClick: @MainActor (Bool, Bool) -> Void
    let onDragChanged: @MainActor (CGSize, CGPoint, Bool) -> Void
    let onDragEnded: @MainActor (CGSize, CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> TabChipInteractionNSView {
        let view = TabChipInteractionNSView()
        view.setAccessibilityLabel(accessibilityTitle)
        view.onClick = onClick
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: TabChipInteractionNSView, context: Context) {
        nsView.setAccessibilityLabel(accessibilityTitle)
        nsView.onClick = onClick
        nsView.onDragChanged = onDragChanged
        nsView.onDragEnded = onDragEnded
    }
}

private struct TabDragGhostBadgeModel: Equatable {
    struct Entry: Identifiable, Equatable {
        let id: WindowID
        let bundleIdentifier: String?
        let pid: pid_t?
    }
    let entries: [Entry]
    let totalCount: Int
    let leadTitle: String?
}

private struct TabDragGhostBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: TabDragGhostBadgeModel

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: -6) {
                ForEach(model.entries.prefix(3)) { entry in
                    Group {
                        if let icon = PresetPaneTabOverlayView.appIcon(for: entry.bundleIdentifier, pid: entry.pid) {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                        } else {
                            Image(systemName: "macwindow")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.92))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 0.75)
                    )
                }
            }
            if model.totalCount > 1 {
                Text("\(model.totalCount)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(ObsidianTheme.primaryAccent(for: colorScheme))
                    )
            } else if let leadTitle = model.leadTitle, !leadTitle.isEmpty {
                Text(leadTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 110, alignment: .leading)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.94))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.75), lineWidth: 1.2)
        )
    }
}

@MainActor
private final class PresetPaneTabPanel: LiquidGlassPanel {
    var allowsKeyFocus: Bool = false

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

private struct PaneTabPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private struct PaneTabMonitorBox: @unchecked Sendable {
    let token: Any
}

private final class PresetPaneTabTeardownResources: @unchecked Sendable {
    private struct State {
        var panels: [PaneTabPanelBox] = []
        var zoomHoverOpenTask: Task<Void, Never>?
        var zoomHoverCloseTask: Task<Void, Never>?
        var fileDragHoverTask: Task<Void, Never>?
        var dragWatchdogTask: Task<Void, Never>?
        var dragMonitors: [PaneTabMonitorBox] = []
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    func setPanels(_ panels: [LiquidGlassPanel]) {
        lock.withLock { $0.panels = panels.map(PaneTabPanelBox.init(panel:)) }
    }

    func setZoomHoverOpenTask(_ task: Task<Void, Never>?) {
        lock.withLock { $0.zoomHoverOpenTask = task }
    }

    func setZoomHoverCloseTask(_ task: Task<Void, Never>?) {
        lock.withLock { $0.zoomHoverCloseTask = task }
    }

    func setFileDragHoverTask(_ task: Task<Void, Never>?) {
        lock.withLock { $0.fileDragHoverTask = task }
    }

    func setDragWatchdogTask(_ task: Task<Void, Never>?) {
        lock.withLock { $0.dragWatchdogTask = task }
    }

    func setDragMonitors(_ tokens: [Any]) {
        let wrapped = tokens.map(PaneTabMonitorBox.init(token:))
        lock.withLock { $0.dragMonitors = wrapped }
    }

    func takeAll() -> (
        panels: [PaneTabPanelBox],
        openTask: Task<Void, Never>?,
        closeTask: Task<Void, Never>?,
        fileDragTask: Task<Void, Never>?,
        dragWatchdogTask: Task<Void, Never>?,
        dragMonitors: [PaneTabMonitorBox]
    ) {
        lock.withLock { current in
            let panels = current.panels
            let openTask = current.zoomHoverOpenTask
            let closeTask = current.zoomHoverCloseTask
            let fileDragTask = current.fileDragHoverTask
            let dragWatchdogTask = current.dragWatchdogTask
            let dragMonitors = current.dragMonitors
            current.panels.removeAll()
            current.zoomHoverOpenTask = nil
            current.zoomHoverCloseTask = nil
            current.fileDragHoverTask = nil
            current.dragWatchdogTask = nil
            current.dragMonitors.removeAll()
            return (panels, openTask, closeTask, fileDragTask, dragWatchdogTask, dragMonitors)
        }
    }
}

/// Coordinates floating `LiquidGlassPanel` tab strips pinned to an edge of every
/// `BentoSolvedPane` in AppKit coordinates (`SafeAreaCalculator.toAppKitCoordinates`).
@MainActor
@Observable
public final class PresetPaneTabOverlayController {
    public private(set) var activePanels: [UUID: LiquidGlassPanel] = [:]
    public private(set) var activeModels: [UUID: PresetPaneTabOverlayModel] = [:]
    public private(set) var emptyPlaceholderPanels: [UUID: LiquidGlassPanel] = [:]
    public private(set) var emptyPlaceholderModels: [UUID: EmptyPanePlaceholderModel] = [:]
    public private(set) var autoHideHandlePanels: [UUID: LiquidGlassPanel] = [:]
    public private(set) var revealedAutoHidePaneID: UUID?
    public private(set) var pinnedOpenAutoHidePaneIDs: Set<UUID> = []
    @ObservationIgnored
    public private(set) var activeFileDragHoverTarget: (paneID: UUID, index: Int, windowID: WindowID)?
    public private(set) var dropHighlights: [UUID: PresetPaneDropHighlight] = [:]
    public private(set) var selectedWindowIDsByPaneID: [UUID: Set<WindowID>] = [:]
    public private(set) var activeZoomMenuPaneID: UUID?
    public private(set) var zoomHoverMenuPanel: LiquidGlassPanel?

    public var isShowing: Bool {
        !activePanels.isEmpty || !emptyPlaceholderPanels.isEmpty || !autoHideHandlePanels.isEmpty
    }

    public var onSelectTab: (@MainActor (UUID, Int) -> Void)?
    public var onTearOffTab: (@MainActor (UUID, WindowID) -> Void)?
    public var onTearOffTabs: (@MainActor (UUID, [WindowID]) -> Void)?
    public var onMergeDrop: (@MainActor (WindowID, UUID?, UUID) -> Void)?
    public var onMergeTabsDrop: (@MainActor ([WindowID], WindowID, UUID?, UUID) -> Void)?
    public var onOptionSwap: (@MainActor (UUID, UUID) -> Void)?
    public var onReorderTab: (@MainActor (UUID, WindowID, Int) -> Void)?
    public var onReorderTabs: (@MainActor (UUID, [WindowID], WindowID, Int) -> Void)?
    public var onSplitPane: (@MainActor (UUID, BentoSplitAxisRecord) -> Void)?
    public var onRemovePane: (@MainActor (UUID) -> Void)?
    public var onLaunchAppInEmptyPane: (@MainActor (UUID, String) -> Void)?
    public var onToggleZoomPane: (@MainActor (UUID) -> Void)?
    public var onCloseWindow: (@MainActor (WindowID) -> Void)?
    public var onClosePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)?
    public var onMinimizeWindow: (@MainActor (WindowID) -> Void)?
    public var onMinimizePaneAllWindows: (@MainActor (UUID, [WindowID]) -> Void)?
    public var onSelectSnapZone: (@MainActor (UUID, SnapZone) -> Void)?
    public var onToggleNativeFullscreen: (@MainActor (WindowID) -> Void)?
    public var onSelectPreset: (@MainActor (UUID) -> Void)?
    public var onSelectCanvasBounds: (@MainActor (UUID, PersistedRect) -> Void)?
    public var onContainerDragChanged: (@MainActor (UUID, CGSize) -> Void)?
    public var onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)?
    public var onContainerDragAtPointChanged: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)?
    public var onContainerDragAtPointEnded: (@MainActor (UUID, CGSize, CGPoint, Bool) -> Void)?
    public var onContainerDoubleClick: (@MainActor (UUID) -> Void)?
    public var onQuitApp: (@MainActor (WindowID, Bool) -> Void)?
    public var onReflowAsGrid: (@MainActor () -> Void)?
    public var onRaiseFloats: (@MainActor () -> Void)?
    public var onWindowBehavior: (@MainActor (WindowID) -> Void)?
    public var onShowInStages: (@MainActor (WindowID) -> Void)?
    public var onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)?
    public var onToggleVerticalTabs: (@MainActor (UUID) -> Void)?
    public var onSetTabBarPlacement: (@MainActor (PresetTabBarPlacement) -> Void)?
    public var onToggleVerticalRailCompact: (@MainActor (UUID) -> Void)?
    public var onTabDualDragChanged: (@MainActor (UUID, WindowID, CGPoint, Bool) -> Void)?
    public var onTabDualDragEnded: (@MainActor (UUID, WindowID, Int, CGSize, CGPoint, Bool) -> Void)?
    public var onTabsDualDragChanged: (@MainActor (UUID, [WindowID], WindowID, CGPoint, Bool) -> Void)?
    public var onTabsDualDragEnded: (@MainActor (UUID, [WindowID], WindowID, Int, CGSize, CGPoint, Bool) -> Void)?
    public var onTabDualDragCancel: (@MainActor () -> Void)?

    public var tabBarPlacement: PresetTabBarPlacement = .top
    public var tabBarDisplayMode: BentoTabBarDisplayMode = .iconAndTitle
    public var hideSingleWindowTabBar: Bool = false
    public var autoHideTabBar: Bool = false
    public var forceRevealTabBarsForDrag: Bool = false
    public var showEmptyPaneCloseButton: Bool = true
    public var visualStyle: BentoTabBarVisualStyle = .default
    public var language: AppLanguage = .english
    public var fileDragHoverDelayNanoseconds: UInt64 = 350_000_000
    public var availablePresets: [PresetQuickChoice] = []
    public var zoomedPaneID: UUID?
    public private(set) var paneFramesCGByID: [UUID: CGRect] = [:]

    @ObservationIgnored
    private var primaryDisplayHeight: CGFloat = 1080
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let resources = PresetPaneTabTeardownResources()
    @ObservationIgnored
    private var activeHostingViews: [UUID: NSHostingView<PresetPaneTabOverlayView>] = [:]
    @ObservationIgnored
    private var recycledTabPanels: [RecycledTabPanel] = []
    private static let maxRecycledTabPanels = 8
    public private(set) var reusedPanelCount: Int = 0
    public var recycledPanelCount: Int { recycledTabPanels.count }
    @ObservationIgnored
    private var emptyPlaceholderHostingViews: [UUID: NSHostingView<EmptyPanePlaceholderView>] = [:]
    @ObservationIgnored
    private var autoHideHandleHostingViews: [UUID: NSHostingView<AutoHideEdgeHandleView>] = [:]
    @ObservationIgnored
    private weak var zoomHoverHostingView: NSHostingView<PaneZoomHoverMenuView>?
    @ObservationIgnored
    private var solvedPanesByID: [UUID: BentoSolvedPane] = [:]
    @ObservationIgnored
    private var lastLayout: BentoSolvedLayout?
    @ObservationIgnored
    private var lastWindowTitles: [WindowID: String] = [:]
    @ObservationIgnored
    private var lastWindowBundleIDs: [WindowID: String] = [:]
    @ObservationIgnored
    private var lastWindowPIDs: [WindowID: pid_t] = [:]
    @ObservationIgnored
    private var lastWindowSharedStageCounts: [WindowID: Int] = [:]
    @ObservationIgnored
    private var lastWindowNotificationBadges: [WindowID: String] = [:]
    @ObservationIgnored
    private var lastPlacementByPaneID: [UUID: PresetTabBarPlacement] = [:]
    @ObservationIgnored
    private var lastSinglePaneIDs: Set<UUID> = []
    @ObservationIgnored
    private var activeLauncherPopoverPaneIDs: Set<UUID> = []
    @ObservationIgnored
    private var isHoveringZoomButtonPaneID: UUID?
    @ObservationIgnored
    private var isPointerInZoomMenu: Bool = false
    @ObservationIgnored
    private var zoomHoverOpenTask: Task<Void, Never>?
    @ObservationIgnored
    private var zoomHoverCloseTask: Task<Void, Never>?
    @ObservationIgnored
    private var fileDragHoverTask: Task<Void, Never>?
    @ObservationIgnored
    private var liveTabChipSnapshotsByPaneID: [UUID: LiveTabChipSnapshot] = [:]
    @ObservationIgnored
    private var activeDraggingPaneIDs: Set<UUID> = []
    @ObservationIgnored
    private var activeDragBaselineChipFramesByPaneID: [UUID: [WindowID: CGRect]] = [:]
    @ObservationIgnored
    private var dragSafetyMonitors: [Any] = []
    @ObservationIgnored
    private var dragWatchdogTask: Task<Void, Never>?
    @ObservationIgnored
    private var selectionAnchorWindowIDByPaneID: [UUID: WindowID] = [:]
    @ObservationIgnored
    private var dragGhostPanel: LiquidGlassPanel?
    public var hasActiveDragGhost: Bool { dragGhostPanel != nil }
    @ObservationIgnored
    private weak var dragGhostHostingView: NSHostingView<TabDragGhostBadgeView>?
    @ObservationIgnored
    private var lastDragGhostModel: TabDragGhostBadgeModel?

    private struct RecycledTabPanel {
        let paneID: UUID
        let panel: LiquidGlassPanel
        let hostingView: NSHostingView<PresetPaneTabOverlayView>
    }

    private struct LiveTabChipSnapshot {
        let tabIDs: [WindowID]
        let tabTitles: [String]
        let barSize: CGSize
        let placement: PresetTabBarPlacement
        let displayMode: BentoTabBarDisplayMode
        let visualStyle: BentoTabBarVisualStyle
        let frames: [WindowID: CGRect]
    }

    public init(
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        let taken = resources.takeAll()
        taken.openTask?.cancel()
        taken.closeTask?.cancel()
        taken.fileDragTask?.cancel()
        taken.dragWatchdogTask?.cancel()
        let panels = taken.panels
        let dragMonitors = taken.dragMonitors
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for boxed in dragMonitors {
                    NSEvent.removeMonitor(boxed.token)
                }
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
                activePanels.removeAll()
                activeHostingViews.removeAll()
                recycledTabPanels.removeAll()
                emptyPlaceholderPanels.removeAll()
                emptyPlaceholderHostingViews.removeAll()
                autoHideHandlePanels.removeAll()
                autoHideHandleHostingViews.removeAll()
                zoomHoverMenuPanel = nil
                zoomHoverHostingView = nil
            }
        } else if !panels.isEmpty || !dragMonitors.isEmpty {
            Task { @MainActor in
                for boxed in dragMonitors {
                    NSEvent.removeMonitor(boxed.token)
                }
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    /// Renders floating tab strips and empty-pane placeholders for all panes in `layout`,
    /// converting CG/AX frames into AppKit bottom-left coordinates (`SafeAreaCalculator.toAppKitCoordinates`).
    public func show(
        layout: BentoSolvedLayout,
        windowTitles: [WindowID: String] = [:],
        windowBundleIDs: [WindowID: String] = [:],
        windowPIDs: [WindowID: pid_t] = [:],
        windowSharedStageCounts: [WindowID: Int] = [:],
        windowNotificationBadges: [WindowID: String] = [:],
        primaryDisplayHeight: CGFloat,
        placementByPaneID: [UUID: PresetTabBarPlacement] = [:],
        singlePaneIDs: Set<UUID> = []
    ) {
        self.primaryDisplayHeight = primaryDisplayHeight
        self.lastLayout = layout
        self.lastWindowTitles = windowTitles
        self.lastWindowBundleIDs = windowBundleIDs
        self.lastWindowPIDs = windowPIDs
        self.lastWindowSharedStageCounts = windowSharedStageCounts
        self.lastWindowNotificationBadges = windowNotificationBadges
        self.lastPlacementByPaneID = placementByPaneID
        self.lastSinglePaneIDs = singlePaneIDs
        self.solvedPanesByID = Dictionary(uniqueKeysWithValues: layout.panes.map { ($0.id, $0) })
        paneFramesCGByID = Dictionary(uniqueKeysWithValues: layout.panes.map { ($0.id, $0.frame) })

        // Prune multi-selection entries for panes or windows that no longer exist in `layout`.
        for paneID in Array(selectedWindowIDsByPaneID.keys) {
            guard let pane = solvedPanesByID[paneID] else {
                selectedWindowIDsByPaneID.removeValue(forKey: paneID)
                selectionAnchorWindowIDByPaneID.removeValue(forKey: paneID)
                continue
            }
            let validIDs = Set(pane.runtime.windowIDs)
            let pruned = selectedWindowIDsByPaneID[paneID]?.intersection(validIDs) ?? []
            if pruned.isEmpty {
                selectedWindowIDsByPaneID.removeValue(forKey: paneID)
                selectionAnchorWindowIDByPaneID.removeValue(forKey: paneID)
            } else {
                selectedWindowIDsByPaneID[paneID] = pruned
                if let anchor = selectionAnchorWindowIDByPaneID[paneID], !validIDs.contains(anchor) {
                    selectionAnchorWindowIDByPaneID.removeValue(forKey: paneID)
                }
            }
        }

        let canRemovePane = layout.panes.count > 1 && !layout.isLockedStructure

        // 1. Sync full-size empty-pane placeholders (#1) before tab strips so strips stay above placeholders.
        let emptyPaneIDs = Set(layout.panes.filter { $0.runtime.windowIDs.isEmpty && $0.contentFrame.width >= 40 && $0.contentFrame.height >= 40 }.map(\.id))
        for (paneID, panel) in emptyPlaceholderPanels where !emptyPaneIDs.contains(paneID) {
            panel.detachContentAndClose()
            emptyPlaceholderPanels.removeValue(forKey: paneID)
            emptyPlaceholderHostingViews.removeValue(forKey: paneID)
            emptyPlaceholderModels.removeValue(forKey: paneID)
            activeLauncherPopoverPaneIDs.remove(paneID)
        }
        for pane in layout.panes where emptyPaneIDs.contains(pane.id) {
            let appKitContent = SafeAreaCalculator.toAppKitCoordinates(
                pane.contentFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let placeholderModel = EmptyPanePlaceholderModel(
                paneID: pane.id,
                paneTitle: pane.runtime.title,
                cgContentFrame: pane.contentFrame,
                appKitContentFrame: appKitContent,
                launcherState: pane.runtime.launcherState,
                isLockedStructure: layout.isLockedStructure,
                canRemovePane: canRemovePane,
                showCloseButton: showEmptyPaneCloseButton,
                dropHighlight: dropHighlights[pane.id],
                visualStyle: visualStyle,
                language: language
            )
            upsertEmptyPlaceholderPanel(for: placeholderModel)
        }

        // 2. Determine which panes should show their floating tab strip vs auto-hide edge handle (#9).
        let candidatePanes = layout.panes.filter { pane in
            if !forceRevealTabBarsForDrag
                && hideSingleWindowTabBar
                && pane.runtime.windowIDs.count == 1
                && dropHighlights[pane.id] == nil
                && !activeDraggingPaneIDs.contains(pane.id) {
                return false
            }
            return true
        }

        var visibleBarPanes: [BentoSolvedPane] = []
        var handleOnlyPanes: [BentoSolvedPane] = []
        for pane in candidatePanes {
            if autoHideTabBar && !forceRevealTabBarsForDrag {
                let isRevealed = revealedAutoHidePaneID == pane.id
                    || pinnedOpenAutoHidePaneIDs.contains(pane.id)
                    || activeDraggingPaneIDs.contains(pane.id)
                    || activeLauncherPopoverPaneIDs.contains(pane.id)
                    || activeZoomMenuPaneID == pane.id
                    || dropHighlights[pane.id] != nil
                if isRevealed {
                    visibleBarPanes.append(pane)
                } else {
                    handleOnlyPanes.append(pane)
                }
            } else {
                visibleBarPanes.append(pane)
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let targetPaneIDs = Set(visibleBarPanes.map(\.id))
        if let activeZoomMenuPaneID, !targetPaneIDs.contains(activeZoomMenuPaneID) {
            dismissZoomMenu()
        }
        var samePassRecyclePool: [RecycledTabPanel] = []
        let outgoingPaneIDs = activePanels.keys.filter { !targetPaneIDs.contains($0) && !activeDraggingPaneIDs.contains($0) }
        for paneID in outgoingPaneIDs {
            if let panel = activePanels.removeValue(forKey: paneID) {
                if let hostingView = activeHostingViews.removeValue(forKey: paneID) {
                    samePassRecyclePool.append(RecycledTabPanel(paneID: paneID, panel: panel, hostingView: hostingView))
                } else {
                    panel.detachContentAndClose()
                }
            } else {
                activeHostingViews.removeValue(forKey: paneID)
            }
            activeModels.removeValue(forKey: paneID)
            liveTabChipSnapshotsByPaneID.removeValue(forKey: paneID)
            if solvedPanesByID[paneID] == nil {
                dropHighlights.removeValue(forKey: paneID)
            }
        }

        let handlePaneIDs = Set(handleOnlyPanes.map(\.id))
        for (paneID, panel) in autoHideHandlePanels where !handlePaneIDs.contains(paneID) {
            panel.detachContentAndClose()
            autoHideHandlePanels.removeValue(forKey: paneID)
            autoHideHandleHostingViews.removeValue(forKey: paneID)
        }
        for pane in handleOnlyPanes {
            let panePlacement = placementByPaneID[pane.id] ?? tabBarPlacement
            upsertAutoHideHandlePanel(for: pane, placement: panePlacement)
        }

        for pane in visibleBarPanes {
            let panePlacement = placementByPaneID[pane.id] ?? tabBarPlacement
            let paneIsSingle = singlePaneIDs.contains(pane.id)
                || (singlePaneIDs.isEmpty && layout.panes.count == 1)
            let cgStripFrame = Self.resolveStripFrame(
                for: pane,
                placement: panePlacement,
                displayMode: tabBarDisplayMode,
                visualStyle: visualStyle
            )
            let appKitStripFrame = SafeAreaCalculator.toAppKitCoordinates(
                cgStripFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )

            let selectedInPane = selectedWindowIDsByPaneID[pane.id] ?? []
            let tabs = pane.runtime.windowIDs.map { windowID in
                let badgeLabel = windowNotificationBadges[windowID]
                return PresetPaneTabItemModel(
                    windowID: windowID,
                    title: windowTitles[windowID]
                        ?? String(format: L10n.string("common.window_number", language: language), windowID.rawValue),
                    bundleIdentifier: windowBundleIDs[windowID],
                    pid: windowPIDs[windowID],
                    isActive: windowID == pane.activeWindowID,
                    isSelected: selectedInPane.contains(windowID),
                    sharedStageCount: windowSharedStageCounts[windowID] ?? 1,
                    hasNotificationBadge: !(badgeLabel?.isEmpty ?? true),
                    notificationBadgeLabel: badgeLabel
                )
            }

            let model = PresetPaneTabOverlayModel(
                paneID: pane.id,
                paneTitle: pane.runtime.title,
                cgTabBarFrame: cgStripFrame,
                appKitTabBarFrame: appKitStripFrame,
                tabs: tabs,
                launcherState: pane.runtime.launcherState,
                isLockedStructure: layout.isLockedStructure,
                isZoomed: zoomedPaneID == pane.id,
                canRemovePane: canRemovePane,
                placement: panePlacement,
                displayMode: tabBarDisplayMode,
                showEmptyPaneCloseButton: showEmptyPaneCloseButton,
                isAutoHideRevealed: autoHideTabBar,
                visualStyle: visualStyle,
                language: language,
                dropHighlight: dropHighlights[pane.id],
                availablePresets: availablePresets,
                isSinglePane: paneIsSingle
            )
            upsertPanel(for: model, samePassRecyclePool: &samePassRecyclePool)
        }

        // Order out and stash any unused panels from this pass into the bounded idle pool.
        for leftover in samePassRecyclePool {
            if recycledTabPanels.count < Self.maxRecycledTabPanels {
                if orderPanelsOnScreen && leftover.panel.isVisible {
                    leftover.panel.orderOut(nil)
                }
                recycledTabPanels.append(leftover)
            } else {
                leftover.panel.detachContentAndClose()
            }
        }

        if let activeZoomMenuPaneID, targetPaneIDs.contains(activeZoomMenuPaneID) {
            showZoomMenu(forPane: activeZoomMenuPaneID)
        }

        syncTeardownResources()
    }

    public func paneID(containingCGPoint point: CGPoint) -> UUID? {
        for (paneID, rect) in paneFramesCGByID where rect.contains(point) {
            return paneID
        }
        return nil
    }

    /// Resolves the solved pane ID containing `windowID` regardless of whether its tab bar is auto-hidden or single-window-hidden.
    public func contentFrame(forWindowID windowID: WindowID) -> CGRect? {
        solvedPanesByID.values.first { $0.runtime.windowIDs.contains(windowID) }?.contentFrame
    }

    public func paneID(containingWindowID windowID: WindowID) -> UUID? {
        solvedPanesByID.values.first { $0.runtime.windowIDs.contains(windowID) }?.id
    }

    public func clearDropHighlights(except retainedPaneID: UUID? = nil) {
        let keysToClear = dropHighlights.keys.filter { $0 != retainedPaneID }
        guard !keysToClear.isEmpty else { return }
        var shouldRefresh = false
        for key in keysToClear {
            dropHighlights.removeValue(forKey: key)
            updateDropHighlightModels(nil, forPane: key)
            if (autoHideTabBar || hideSingleWindowTabBar),
               activePanels[key] != nil,
               solvedPanesByID[key] != nil {
                shouldRefresh = true
            }
        }
        if shouldRefresh {
            refreshLastLayoutIfNeeded()
        }
    }

    public func clearAllDropHighlights() {
        let wasForcedReveal = forceRevealTabBarsForDrag
        forceRevealTabBarsForDrag = false
        let hadHighlights = !dropHighlights.isEmpty
        clearDropHighlights(except: nil)
        if wasForcedReveal && !hadHighlights {
            refreshLastLayoutIfNeeded()
        }
    }

    public static func resolveStripFrame(
        for pane: BentoSolvedPane,
        placement: PresetTabBarPlacement,
        displayMode: BentoTabBarDisplayMode = .iconAndTitle,
        visualStyle: BentoTabBarVisualStyle = .default
    ) -> CGRect {
        if !pane.tabBarFrame.isEmpty && pane.tabBarFrame.width > 0 && pane.tabBarFrame.height > 0 {
            return pane.tabBarFrame
        }
        let stripThickness: CGFloat = min(visualStyle.tabHeight, max(0, pane.frame.height))
        let pad = min(visualStyle.tabBarPadding, min(pane.frame.width, pane.frame.height) * 0.15)
        switch placement {
        case .top:
            return CGRect(
                x: pane.frame.minX + pad,
                y: pane.frame.minY + pad,
                width: max(0, pane.frame.width - pad * 2.0),
                height: stripThickness
            )
        case .bottom:
            return CGRect(
                x: pane.frame.minX + pad,
                y: max(pane.frame.minY, pane.frame.maxY - stripThickness - pad),
                width: max(0, pane.frame.width - pad * 2.0),
                height: stripThickness
            )
        case .left:
            let desired = displayMode == .iconsOnly ? visualStyle.iconRailWidth : visualStyle.verticalBarWidth
            let w = min(desired, pane.frame.width * 0.45)
            return CGRect(
                x: pane.frame.minX + pad,
                y: pane.frame.minY + pad,
                width: max(0, w),
                height: max(0, pane.frame.height - pad * 2.0)
            )
        case .right:
            let desired = displayMode == .iconsOnly ? visualStyle.iconRailWidth : visualStyle.verticalBarWidth
            let w = min(desired, pane.frame.width * 0.45)
            return CGRect(
                x: max(pane.frame.minX, pane.frame.maxX - w - pad),
                y: pane.frame.minY + pad,
                width: max(0, w),
                height: max(0, pane.frame.height - pad * 2.0)
            )
        }
    }

    /// Computes the slim edge hover handle CG frame for `autoHideTabBar` (#9),
    /// offset past top-left traffic lights (`minX + 76`) on `.top` and inset >= 12pt from corners.
    public static func autoHideHandleCGFrame(
        for pane: BentoSolvedPane,
        placement: PresetTabBarPlacement
    ) -> CGRect {
        let cornerGuard: CGFloat = 12.0
        let thickness: CGFloat = 5.0
        switch placement {
        case .top:
            let startMinX = pane.frame.minX + max(cornerGuard, 76.0)
            let maxPossibleX = pane.frame.maxX - cornerGuard
            let avail = max(0, maxPossibleX - startMinX)
            let w = min(140.0, avail)
            let x = startMinX + max(0, (avail - w) * 0.5)
            return CGRect(x: x, y: pane.frame.minY, width: w, height: min(thickness, pane.frame.height))
        case .bottom:
            let avail = max(0, pane.frame.width - cornerGuard * 2.0)
            let w = min(140.0, avail)
            let x = pane.frame.minX + cornerGuard + max(0, (avail - w) * 0.5)
            return CGRect(
                x: x,
                y: max(pane.frame.minY, pane.frame.maxY - thickness),
                width: w,
                height: min(thickness, pane.frame.height)
            )
        case .left:
            let avail = max(0, pane.frame.height - cornerGuard * 2.0)
            let h = min(120.0, avail)
            let y = pane.frame.minY + cornerGuard + max(0, (avail - h) * 0.5)
            return CGRect(x: pane.frame.minX, y: y, width: min(thickness, pane.frame.width), height: h)
        case .right:
            let avail = max(0, pane.frame.height - cornerGuard * 2.0)
            let h = min(120.0, avail)
            let y = pane.frame.minY + cornerGuard + max(0, (avail - h) * 0.5)
            return CGRect(
                x: max(pane.frame.minX, pane.frame.maxX - thickness),
                y: y,
                width: min(thickness, pane.frame.width),
                height: h
            )
        }
    }

    public func setAutoHidePinnedOpen(_ pinned: Bool, forPane paneID: UUID) {
        let changed: Bool
        if pinned {
            changed = pinnedOpenAutoHidePaneIDs.insert(paneID).inserted
        } else {
            changed = pinnedOpenAutoHidePaneIDs.remove(paneID) != nil
        }
        guard changed, autoHideTabBar else { return }
        refreshLastLayoutIfNeeded()
    }

    /// Updates auto-hide tab bar hover reveal (#9), ignoring 12pt corners and yielding to BSP resize dividers.
    public func handleCursorMoved(
        toAppKitPoint appKitPoint: CGPoint,
        isResizingDivider: Bool = false,
        dividerFramesCG: [CGRect] = []
    ) {
        guard autoHideTabBar else { return }
        if isResizingDivider {
            if revealedAutoHidePaneID != nil {
                revealedAutoHidePaneID = nil
                refreshLastLayoutIfNeeded()
            }
            return
        }

        if let zoomPanel = zoomHoverMenuPanel,
           zoomPanel.frame.insetBy(dx: -4, dy: -4).contains(appKitPoint) {
            return
        }

        let cgPt = cgPoint(fromAppKitPoint: appKitPoint)
        if dividerFramesCG.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(cgPt) }) {
            if revealedAutoHidePaneID != nil {
                revealedAutoHidePaneID = nil
                refreshLastLayoutIfNeeded()
            }
            return
        }

        // Keep open while pointer remains over the expanded bar or the continuous bridge from its edge handle (#9).
        if let revealed = revealedAutoHidePaneID,
           let model = activeModels[revealed],
           Self.isPoint(
               cgPt,
               inAutoHideKeepOpenRegionFor: solvedPanesByID[revealed],
               stripFrameCG: model.cgTabBarFrame,
               placement: lastPlacementByPaneID[revealed] ?? tabBarPlacement
           ) {
            return
        }

        var nextRevealed: UUID?
        for pane in solvedPanesByID.values {
            let inCorner = (abs(cgPt.x - pane.frame.minX) < 12 || abs(cgPt.x - pane.frame.maxX) < 12)
                && (abs(cgPt.y - pane.frame.minY) < 12 || abs(cgPt.y - pane.frame.maxY) < 12)
            if inCorner { continue }
            let panePlacement = lastPlacementByPaneID[pane.id] ?? tabBarPlacement
            let handle = Self.autoHideHandleCGFrame(for: pane, placement: panePlacement)
            let hoverBand = Self.autoHideHandleHitRect(for: handle, placement: panePlacement)
            if hoverBand.contains(cgPt) {
                nextRevealed = pane.id
                break
            }
        }

        if nextRevealed != revealedAutoHidePaneID {
            revealedAutoHidePaneID = nextRevealed
            refreshLastLayoutIfNeeded()
        }
    }

    public static func autoHideKeepOpenTransitCGFrame(
        for pane: BentoSolvedPane,
        stripFrameCG: CGRect,
        placement: PresetTabBarPlacement
    ) -> CGRect? {
        let handle = autoHideHandleCGFrame(for: pane, placement: placement)
        let expandedBar = stripFrameCG.insetBy(dx: -4, dy: -4)
        let minX: CGFloat
        let maxX: CGFloat
        let minY: CGFloat
        let maxY: CGFloat
        switch placement {
        case .top:
            minX = max(expandedBar.minX, handle.minX - 4)
            maxX = min(expandedBar.maxX, handle.maxX + 4)
            minY = min(handle.minY - 6, expandedBar.minY)
            maxY = max(handle.maxY + 6, expandedBar.minY)
        case .bottom:
            minX = max(expandedBar.minX, handle.minX - 4)
            maxX = min(expandedBar.maxX, handle.maxX + 4)
            minY = min(handle.minY - 6, expandedBar.maxY)
            maxY = max(handle.maxY + 6, expandedBar.maxY)
        case .left:
            minX = min(handle.minX - 2, expandedBar.minX)
            maxX = max(handle.maxX + 2, expandedBar.minX)
            minY = max(expandedBar.minY, handle.minY - 6)
            maxY = min(expandedBar.maxY, handle.maxY + 6)
        case .right:
            minX = min(handle.minX - 2, expandedBar.maxX)
            maxX = max(handle.maxX + 2, expandedBar.maxX)
            minY = max(expandedBar.minY, handle.minY - 6)
            maxY = min(expandedBar.maxY, handle.maxY + 6)
        }
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static func autoHideHandleHitRect(
        for handle: CGRect,
        placement: PresetTabBarPlacement
    ) -> CGRect {
        switch placement {
        case .top, .bottom:
            return handle.insetBy(dx: -2, dy: -6)
        case .left, .right:
            return handle.insetBy(dx: -6, dy: -2)
        }
    }

    private static func isPoint(
        _ cgPt: CGPoint,
        inAutoHideKeepOpenRegionFor pane: BentoSolvedPane?,
        stripFrameCG: CGRect,
        placement: PresetTabBarPlacement
    ) -> Bool {
        let expandedBar = stripFrameCG.insetBy(dx: -4, dy: -4)
        if expandedBar.contains(cgPt) {
            return true
        }
        guard let pane else { return false }
        let handle = autoHideHandleCGFrame(for: pane, placement: placement)
        if autoHideHandleHitRect(for: handle, placement: placement).contains(cgPt) {
            return true
        }
        if let transit = autoHideKeepOpenTransitCGFrame(
            for: pane,
            stripFrameCG: stripFrameCG,
            placement: placement
        ), transit.contains(cgPt) {
            return true
        }
        return false
    }

    /// Returns outer rounded corner mask (leaving the edge touching the app window flush at 0pt radius, #11).
    public static func panelCornerMask(for placement: PresetTabBarPlacement) -> CACornerMask {
        // AppKit layer coordinates are non-flipped (minY = bottom, maxY = top).
        switch placement {
        case .top:
            return [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .bottom:
            return [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        case .left:
            return [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .right:
            return [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        }
    }

    /// Chrome-style non-scrolling horizontal tab layout metrics (#4):
    /// keeps natural widths when space permits, compresses titles first, then drops titles and scales icons.
    public static func horizontalTabMetrics(
        for model: PresetPaneTabOverlayModel,
        availableWidth: CGFloat
    ) -> HorizontalTabLayoutMetrics {
        let count = model.tabs.count
        let labelScale = max(0.85, min(1.35, model.visualStyle.tabHeight / 28.0))
        let baseIconSize = 18.0 * labelScale
        guard count > 0 else {
            return HorizontalTabLayoutMetrics(
                chipWidths: [],
                isCompressed: false,
                showsTitles: true,
                iconSize: baseIconSize,
                horizontalPadding: 8.0,
                spacing: 4.0,
                showsDetachButton: []
            )
        }

        let maxLabelWidth: CGFloat? = model.visualStyle.tabWidthStyle == .narrow ? 136.0 : nil
        let naturalWidths = model.tabs.map { tab in
            estimatedHorizontalTabChipWidth(
                for: tab,
                labelScale: labelScale,
                maxLabelWidth: maxLabelWidth
            )
        }
        let baseSpacing: CGFloat = 4.0
        let totalNaturalWidth = naturalWidths.reduce(0, +) + baseSpacing * CGFloat(max(0, count - 1))

        if availableWidth <= 0 || totalNaturalWidth <= availableWidth {
            return HorizontalTabLayoutMetrics(
                chipWidths: naturalWidths,
                isCompressed: false,
                showsTitles: true,
                iconSize: baseIconSize,
                horizontalPadding: 8.0,
                spacing: baseSpacing,
                showsDetachButton: Array(repeating: true, count: count)
            )
        }

        let totalBaseSpacing = baseSpacing * CGFloat(max(0, count - 1))
        let contentBudget = max(12.0 * CGFloat(count), availableWidth - totalBaseSpacing)
        let equalShare = contentBudget / CGFloat(count)

        if equalShare >= 56.0 {
            var widths = naturalWidths
            var remainingBudget = contentBudget
            let sortedIndices = naturalWidths.indices.sorted { naturalWidths[$0] < naturalWidths[$1] }
            var remainingCount = count
            for idx in sortedIndices {
                let fairCap = remainingBudget / CGFloat(remainingCount)
                let allocated: CGFloat
                if naturalWidths[idx] <= fairCap {
                    allocated = naturalWidths[idx]
                } else {
                    allocated = max(48.0, floor(fairCap))
                }
                widths[idx] = allocated
                remainingBudget = max(0, remainingBudget - allocated)
                remainingCount -= 1
            }

            let showsDetach = zip(model.tabs, widths).map { tab, width in
                tab.isActive ? (width >= 66.0) : (width >= 88.0)
            }
            return HorizontalTabLayoutMetrics(
                chipWidths: widths,
                isCompressed: true,
                showsTitles: true,
                iconSize: baseIconSize,
                horizontalPadding: equalShare < 84.0 ? 6.0 : 8.0,
                spacing: baseSpacing,
                showsDetachButton: showsDetach
            )
        }

        // Many tabs: hide titles and compress icon pills uniformly without overflow.
        let perTabRaw = availableWidth / CGFloat(count)
        let compactSpacing: CGFloat = perTabRaw < 24.0 ? 1.0 : (perTabRaw < 32.0 ? 2.0 : 3.0)
        let iconBudget = max(12.0 * CGFloat(count), availableWidth - compactSpacing * CGFloat(max(0, count - 1)))
        let chipWidth = max(12.0, floor(iconBudget / CGFloat(count)))
        let horizontalPad: CGFloat = chipWidth < 26.0 ? 2.0 : 4.0
        let iconSize = max(9.0, min(baseIconSize, chipWidth - horizontalPad * 2.0))
        return HorizontalTabLayoutMetrics(
            chipWidths: Array(repeating: chipWidth, count: count),
            isCompressed: true,
            showsTitles: false,
            iconSize: iconSize,
            horizontalPadding: horizontalPad,
            spacing: compactSpacing,
            showsDetachButton: Array(repeating: false, count: count)
        )
    }

    /// Deterministic hit-test frames for tab chips inside `model.cgTabBarFrame` (#13).
    public static func tabChipCGFrames(
        for model: PresetPaneTabOverlayModel
    ) -> [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] {
        guard !model.tabs.isEmpty, model.cgTabBarFrame.width > 0, model.cgTabBarFrame.height > 0 else {
            return []
        }
        let bar = model.cgTabBarFrame
        let count = CGFloat(model.tabs.count)
        let clampedPad = min(model.visualStyle.tabBarPadding, 24.0)
        if model.placement == .left || model.placement == .right {
            let iconsOnly = (model.displayMode == .iconsOnly)
            let verticalInset = 6.0 + clampedPad
            let horizontalInset = (iconsOnly ? 4.0 : 8.0) + (iconsOnly ? 0.0 : min(model.visualStyle.tabBarPadding * 0.5, 12.0))
            let innerHeight = max(0, bar.height - verticalInset * 2.0)
            if iconsOnly {
                // Matches verticalRailBody compact header: 9pt traffic lights + 5pt gap +
                // 3 stacked 24pt action buttons (vertical toggle, expand, split menu) with 3pt gaps +
                // 6pt gap + 1pt divider + 6pt gap = 105pt.
                let headerReserve: CGFloat = min(105.0, innerHeight * 0.42)
                let usableHeight = max(0, innerHeight - headerReserve)
                guard usableHeight > 0 else { return [] }
                let slotStep: CGFloat = 32.0
                let chipHeight: CGFloat = 28.0
                let chipWidth = min(28.0, max(0, bar.width - horizontalInset * 2.0))
                guard chipWidth >= 1.0 else { return [] }
                let chipX = bar.minX + max(horizontalInset, (bar.width - chipWidth) * 0.5)
                let contentMinY = bar.minY + verticalInset + headerReserve
                let visibleViewport = CGRect(
                    x: bar.minX,
                    y: contentMinY,
                    width: bar.width,
                    height: usableHeight
                ).intersection(bar)
                guard !visibleViewport.isNull, visibleViewport.height >= 1.0 else { return [] }
                var frames: [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] = []
                for (idx, tab) in model.tabs.enumerated() {
                    let y = contentMinY + CGFloat(idx) * slotStep
                    let rawRect = CGRect(x: chipX, y: y, width: chipWidth, height: chipHeight)
                    let clipped = rawRect.intersection(visibleViewport)
                    if !clipped.isNull && clipped.width >= 1.0 && clipped.height >= 1.0 {
                        frames.append((idx, tab.windowID, clipped, tab.isActive))
                    }
                }
                return frames
            } else {
                let headerReserve: CGFloat = min(34.0, innerHeight * 0.25)
                let usableHeight = max(0, innerHeight - headerReserve)
                guard usableHeight > 0 else { return [] }
                let slotHeight = max(18.0, min(32.0, usableHeight / count))
                let chipWidth = max(0, bar.width - horizontalInset * 2.0)
                guard chipWidth >= 1.0 else { return [] }
                let contentMinY = bar.minY + verticalInset + headerReserve
                let visibleViewport = CGRect(
                    x: bar.minX,
                    y: contentMinY,
                    width: bar.width,
                    height: usableHeight
                ).intersection(bar)
                guard !visibleViewport.isNull, visibleViewport.height >= 1.0 else { return [] }
                var frames: [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] = []
                for (idx, tab) in model.tabs.enumerated() {
                    let y = contentMinY + CGFloat(idx) * slotHeight
                    let rawRect = CGRect(
                        x: bar.minX + horizontalInset,
                        y: y,
                        width: chipWidth,
                        height: max(0, slotHeight - 2.0)
                    )
                    let clipped = rawRect.intersection(visibleViewport)
                    if !clipped.isNull && clipped.width >= 1.0 && clipped.height >= 1.0 {
                        frames.append((idx, tab.windowID, clipped, tab.isActive))
                    }
                }
                return frames
            }
        } else {
            let horizontalInset = 8.0 + clampedPad
            let verticalInset = min(3.0, bar.height * 0.2)
            let innerWidth = max(0, bar.width - horizontalInset * 2.0)
            let headerReserve: CGFloat = min(92.0, innerWidth * 0.35)
            let usableWidth = max(0, innerWidth - headerReserve)
            let chipHeight = max(0, bar.height - verticalInset * 2.0)
            guard usableWidth >= 1.0, chipHeight >= 1.0 else { return [] }

            let chipStartX = bar.minX + horizontalInset + headerReserve
            let chipMaxX = min(bar.maxX - horizontalInset, chipStartX + usableWidth)
            let chipY = bar.minY + verticalInset
            let metrics = horizontalTabMetrics(for: model, availableWidth: usableWidth)

            var cursorX = chipStartX
            var frames: [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] = []
            for (idx, tab) in model.tabs.enumerated() {
                guard cursorX < chipMaxX, metrics.chipWidths.indices.contains(idx) else { break }
                let chipWidth = metrics.chipWidths[idx]
                let clippedWidth = min(chipWidth, chipMaxX - cursorX)
                if clippedWidth >= 1.0 {
                    let rect = CGRect(
                        x: cursorX,
                        y: chipY,
                        width: clippedWidth,
                        height: chipHeight
                    )
                    frames.append((idx, tab.windowID, rect, tab.isActive))
                }
                cursorX += chipWidth + metrics.spacing
            }
            return frames
        }
    }

    private static func estimatedHorizontalTabChipWidth(
        for tab: PresetPaneTabItemModel,
        labelScale: CGFloat,
        maxLabelWidth: CGFloat?
    ) -> CGFloat {
        let fontSize = 12.0 * labelScale
        let fontWeight: NSFont.Weight = tab.isActive ? .semibold : .regular
        let font = NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
        // +6pt buffer prevents SwiftUI Text truncation mismatch on CJK glyphs.
        let textWidth = ceil((tab.title as NSString).size(withAttributes: [.font: font]).width) + 6.0
        let iconAndSpacingWidth: CGFloat = 18.0 * labelScale + 4.0
        var mainButtonWidth = iconAndSpacingWidth + textWidth
        if let maxLabelWidth {
            mainButtonWidth = min(mainButtonWidth, maxLabelWidth)
        }
        let sharedBadgeWidth: CGFloat = tab.sharedStageCount > 1 ? (4.0 + 28.0) : 0.0
        // Matches tabChip: 8pt horizontal padding on each side + 4pt HStack spacing + ~16pt detach icon
        return max(28.0, 16.0 + mainButtonWidth + sharedBadgeWidth + 4.0 + 16.0)
    }

    public var hasLiveTabChipFramesPaneIDs: Set<UUID> {
        Set(liveTabChipSnapshotsByPaneID.keys)
    }

    /// Returns live rendered SwiftUI chip frames (when reported and current) or falls back to `tabChipCGFrames(for:)`.
    public func resolvedTabChipCGFrames(
        for model: PresetPaneTabOverlayModel
    ) -> [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] {
        guard !model.tabs.isEmpty else { return [] }
        if let snapshot = liveTabChipSnapshotsByPaneID[model.paneID],
           snapshot.tabIDs == model.tabs.map(\.windowID),
           snapshot.tabTitles == model.tabs.map(\.title),
           snapshot.barSize == model.cgTabBarFrame.size,
           snapshot.placement == model.placement,
           snapshot.displayMode == model.displayMode,
           snapshot.visualStyle == model.visualStyle {
            var liveFrames: [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] = []
            for (idx, tab) in model.tabs.enumerated() {
                guard let localRect = snapshot.frames[tab.windowID] else { continue }
                let screenRect = localRect
                    .offsetBy(dx: model.cgTabBarFrame.minX, dy: model.cgTabBarFrame.minY)
                    .intersection(model.cgTabBarFrame)
                if !screenRect.isNull && screenRect.width >= 1.0 && screenRect.height >= 1.0 {
                    liveFrames.append((idx, tab.windowID, screenRect, tab.isActive))
                }
            }
            if !liveFrames.isEmpty {
                return liveFrames
            }
        }
        return Self.tabChipCGFrames(for: model)
    }

    /// Handles file-drag hover over inactive TabStack tab chips, dwelling ~350ms before activating (#13).
    public func handleFileDragHover(atAppKitPoint appKitPoint: CGPoint?, hasFileDragPayload: Bool) {
        guard hasFileDragPayload, let appKitPoint else {
            cancelFileDragHover()
            return
        }
        let cgPt = cgPoint(fromAppKitPoint: appKitPoint)
        var hit: (paneID: UUID, index: Int, windowID: WindowID, isActive: Bool)?
        for model in activeModels.values where model.cgTabBarFrame.insetBy(dx: -2, dy: -2).contains(cgPt) {
            for chip in resolvedTabChipCGFrames(for: model) where chip.frame.contains(cgPt) {
                hit = (model.paneID, chip.index, chip.windowID, chip.isActive)
                break
            }
            if hit != nil { break }
        }

        guard let hit, !hit.isActive else {
            cancelFileDragHover()
            return
        }
        if let activeTarget = activeFileDragHoverTarget,
           activeTarget.paneID == hit.paneID && activeTarget.windowID == hit.windowID {
            return
        }

        cancelFileDragHover()
        activeFileDragHoverTarget = (hit.paneID, hit.index, hit.windowID)
        let delayNS = fileDragHoverDelayNanoseconds
        let paneID = hit.paneID
        let index = hit.index
        let windowID = hit.windowID
        fileDragHoverTask = Task { @MainActor [weak self] in
            if delayNS > 0 {
                try? await Task.sleep(nanoseconds: delayNS)
            }
            guard let self,
                  !Task.isCancelled,
                  let current = self.activeFileDragHoverTarget,
                  current.paneID == paneID,
                  current.windowID == windowID else {
                return
            }
            self.activeFileDragHoverTarget = nil
            self.fileDragHoverTask = nil
            self.resources.setFileDragHoverTask(nil)
            self.triggerSelectTab(paneID: paneID, index: index)
        }
        resources.setFileDragHoverTask(fileDragHoverTask)
    }

    public func cancelFileDragHover() {
        guard activeFileDragHoverTarget != nil || fileDragHoverTask != nil else { return }
        activeFileDragHoverTarget = nil
        fileDragHoverTask?.cancel()
        fileDragHoverTask = nil
        resources.setFileDragHoverTask(nil)
    }

    /// Updates notification badges across all active tab strips without re-running layout computation.
    public func updateNotificationBadges(_ badges: [WindowID: String]) {
        guard badges != lastWindowNotificationBadges else { return }
        lastWindowNotificationBadges = badges
        if lastLayout != nil {
            refreshLastLayoutIfNeeded()
        }
    }

    private func refreshLastLayoutIfNeeded() {
        guard let lastLayout else { return }
        show(
            layout: lastLayout,
            windowTitles: lastWindowTitles,
            windowBundleIDs: lastWindowBundleIDs,
            windowPIDs: lastWindowPIDs,
            windowSharedStageCounts: lastWindowSharedStageCounts,
            windowNotificationBadges: lastWindowNotificationBadges,
            primaryDisplayHeight: primaryDisplayHeight,
            placementByPaneID: lastPlacementByPaneID,
            singlePaneIDs: lastSinglePaneIDs
        )
    }

    /// Sets or clears drag-drop visual feedback on a specific pane (mergeTab / optionSwap / splitRejectedLocked).
    public func setDropHighlight(_ highlight: PresetPaneDropHighlight?, forPane paneID: UUID) {
        if highlight != nil && activeDraggingPaneIDs.contains(paneID) {
            return
        }
        let previous = dropHighlights[paneID]
        guard previous != highlight else { return }
        if let highlight {
            dropHighlights[paneID] = highlight
        } else {
            dropHighlights.removeValue(forKey: paneID)
        }
        if !activeDraggingPaneIDs.contains(paneID) {
            updateDropHighlightModels(highlight, forPane: paneID)
        }
        if (autoHideTabBar || hideSingleWindowTabBar),
           solvedPanesByID[paneID] != nil,
           !activeDraggingPaneIDs.contains(paneID) {
            let needsReveal = (highlight != nil && activePanels[paneID] == nil)
            let needsCollapse = (highlight == nil && activePanels[paneID] != nil)
            if needsReveal || needsCollapse {
                refreshLastLayoutIfNeeded()
            }
        }
    }

    private func updateDropHighlightModels(_ highlight: PresetPaneDropHighlight?, forPane paneID: UUID) {
        if let existing = activeModels[paneID] {
            let updated = PresetPaneTabOverlayModel(
                paneID: existing.paneID,
                paneTitle: existing.paneTitle,
                cgTabBarFrame: existing.cgTabBarFrame,
                appKitTabBarFrame: existing.appKitTabBarFrame,
                tabs: existing.tabs,
                launcherState: existing.launcherState,
                isLockedStructure: existing.isLockedStructure,
                isZoomed: existing.isZoomed,
                canRemovePane: existing.canRemovePane,
                placement: existing.placement,
                displayMode: existing.displayMode,
                showEmptyPaneCloseButton: existing.showEmptyPaneCloseButton,
                isAutoHideRevealed: existing.isAutoHideRevealed,
                visualStyle: existing.visualStyle,
                language: existing.language,
                dropHighlight: highlight,
                availablePresets: existing.availablePresets,
                isSinglePane: existing.isSinglePane
            )
            upsertPanel(for: updated)
        }
        if let existingPlaceholder = emptyPlaceholderModels[paneID] {
            let updatedPlaceholder = EmptyPanePlaceholderModel(
                paneID: existingPlaceholder.paneID,
                paneTitle: existingPlaceholder.paneTitle,
                cgContentFrame: existingPlaceholder.cgContentFrame,
                appKitContentFrame: existingPlaceholder.appKitContentFrame,
                launcherState: existingPlaceholder.launcherState,
                isLockedStructure: existingPlaceholder.isLockedStructure,
                canRemovePane: existingPlaceholder.canRemovePane,
                showCloseButton: existingPlaceholder.showCloseButton,
                dropHighlight: highlight,
                visualStyle: existingPlaceholder.visualStyle,
                language: existingPlaceholder.language
            )
            upsertEmptyPlaceholderPanel(for: updatedPlaceholder)
        }
    }

    public func triggerSelectTab(paneID: UUID, index: Int) {
        onSelectTab?(paneID, index)
    }

    public func triggerTearOffTab(paneID: UUID, windowID: WindowID) {
        onTearOffTab?(paneID, windowID)
    }

    public func triggerMergeDrop(windowID: WindowID, fromPane sourcePaneID: UUID?, ontoPane targetPaneID: UUID) {
        onMergeDrop?(windowID, sourcePaneID, targetPaneID)
    }

    public func triggerOptionSwap(sourcePaneID: UUID, targetPaneID: UUID) {
        onOptionSwap?(sourcePaneID, targetPaneID)
    }

    public func triggerReorderTab(paneID: UUID, windowID: WindowID, toIndex: Int) {
        onReorderTab?(paneID, windowID, toIndex)
    }

    public func triggerSplitPane(paneID: UUID, axis: BentoSplitAxisRecord) {
        dismissZoomMenu()
        onSplitPane?(paneID, axis)
    }

    public func triggerRemovePane(paneID: UUID) {
        dismissZoomMenu()
        onRemovePane?(paneID)
    }

    public func triggerLaunchApp(paneID: UUID, bundleID: String) {
        onLaunchAppInEmptyPane?(paneID, bundleID)
    }

    public func triggerCloseWindow(_ windowID: WindowID) {
        dismissZoomMenu()
        onCloseWindow?(windowID)
    }

    public func triggerClosePaneAllWindows(paneID: UUID, windowIDs: [WindowID]) {
        dismissZoomMenu()
        onClosePaneAllWindows?(paneID, windowIDs)
    }

    public func triggerMinimizeWindow(_ windowID: WindowID) {
        dismissZoomMenu()
        onMinimizeWindow?(windowID)
    }

    public func triggerMinimizePaneAllWindows(paneID: UUID, windowIDs: [WindowID]) {
        dismissZoomMenu()
        onMinimizePaneAllWindows?(paneID, windowIDs)
    }

    public func triggerToggleZoomPane(paneID: UUID) {
        dismissZoomMenu()
        onToggleZoomPane?(paneID)
    }

    public func triggerSnapZone(paneID: UUID, zone: SnapZone) {
        dismissZoomMenu()
        onSelectSnapZone?(paneID, zone)
    }

    public func triggerToggleNativeFullscreen(_ windowID: WindowID) {
        dismissZoomMenu()
        onToggleNativeFullscreen?(windowID)
    }

    public func triggerQuitApp(_ windowID: WindowID, relaunch: Bool) {
        dismissZoomMenu()
        onQuitApp?(windowID, relaunch)
    }

    public func triggerReflowAsGrid() {
        dismissZoomMenu()
        onReflowAsGrid?()
    }

    public func triggerRaiseFloats() {
        dismissZoomMenu()
        onRaiseFloats?()
    }

    /// Presents the native-style green-button hover menu ("Move & Resize", "Fill & Arrange", "Full Screen")
    /// in a floating `LiquidGlassPanel` anchored near the pane's top-left traffic light cluster.
    public func showZoomMenu(forPane paneID: UUID) {
        guard let model = activeModels[paneID] else { return }
        let menuView = makeZoomHoverMenuView(for: model)
        let hostingView: NSHostingView<PaneZoomHoverMenuView>
        if let existingHostingView = zoomHoverHostingView {
            existingHostingView.rootView = menuView
            hostingView = existingHostingView
        } else {
            let createdHostingView = FirstMouseHostingView(rootView: menuView)
            createdHostingView.sizingOptions = []
            zoomHoverHostingView = createdHostingView
            hostingView = createdHostingView
        }

        let fitting = hostingView.fittingSize
        let menuSize = CGSize(width: max(240, fitting.width), height: max(220, fitting.height))
        let anchorFrame = resolvedZoomMenuFrame(
            for: model.appKitTabBarFrame,
            placement: model.placement,
            menuSize: menuSize
        )

        let panel: LiquidGlassPanel
        if let existing = zoomHoverMenuPanel {
            panel = existing
            panel.setFrame(anchorFrame, display: true)
        } else {
            let created = LiquidGlassPanel(
                contentRect: anchorFrame,
                cornerRadius: ObsidianTheme.panelCornerRadius,
                glassStyle: .hud,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = false
            created.level = .popUpMenu
            created.collectionBehavior = [.ignoresCycle, .transient]
            created.setGlassContent(hostingView)
            zoomHoverMenuPanel = created
            panel = created
        }

        activeZoomMenuPaneID = paneID
        syncTeardownResources()

        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }

    public func dismissZoomMenu() {
        zoomHoverOpenTask?.cancel()
        zoomHoverOpenTask = nil
        zoomHoverCloseTask?.cancel()
        zoomHoverCloseTask = nil
        isPointerInZoomMenu = false
        activeZoomMenuPaneID = nil

        if let panel = zoomHoverMenuPanel {
            panel.detachContentAndClose()
            zoomHoverMenuPanel = nil
        }
        zoomHoverHostingView = nil
        syncTeardownResources()
    }

    public func cgPoint(fromAppKitPoint appKitPoint: CGPoint) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: primaryDisplayHeight - appKitPoint.y)
    }

    /// Computes the Chrome-style intra-strip destination index using measured tab chip midpoints
    /// when available, falling back to fixed stride steps when headless frames are unavailable.
    public static func computeReorderTargetIndex(
        sourceIndex: Int,
        tabs: [PresetPaneTabItemModel],
        chipFrames: [WindowID: CGRect],
        delta: CGFloat,
        isVertical: Bool
    ) -> Int {
        guard tabs.count > 1, tabs.indices.contains(sourceIndex) else {
            return sourceIndex
        }
        let axisMin: (CGRect) -> CGFloat = { rect in isVertical ? rect.minY : rect.minX }
        let axisMax: (CGRect) -> CGFloat = { rect in isVertical ? rect.maxY : rect.maxX }
        let axisMid: (CGRect) -> CGFloat = { rect in isVertical ? rect.midY : rect.midX }
        let sourceID = tabs[sourceIndex].windowID
        let measuredOthers = tabs.indices.filter { $0 != sourceIndex && chipFrames[tabs[$0].windowID] != nil }
        if let sourceRect = chipFrames[sourceID], !measuredOthers.isEmpty {
            if delta < 0 {
                let draggedLeading = axisMin(sourceRect) + delta
                if let earlier = measuredOthers.first(where: { idx in
                    idx < sourceIndex && draggedLeading < axisMid(chipFrames[tabs[idx].windowID]!)
                }) {
                    return earlier
                }
            }
            if delta > 0 {
                let draggedTrailing = axisMax(sourceRect) + delta
                if let later = measuredOthers.last(where: { idx in
                    idx > sourceIndex && draggedTrailing > axisMid(chipFrames[tabs[idx].windowID]!)
                }) {
                    return later
                }
            }
            return sourceIndex
        }
        guard abs(delta) >= 28 else {
            return sourceIndex
        }
        let rawSteps = Int((delta / 72.0).rounded())
        let nonZeroSteps = rawSteps != 0 ? rawSteps : (delta > 0 ? 1 : -1)
        return min(max(0, sourceIndex + nonZeroSteps), tabs.count - 1)
    }

    private func isPointInsideTabReorderStrip(_ cgPoint: CGPoint, forPane paneID: UUID) -> Bool {
        guard let model = activeModels[paneID], !model.tabs.isEmpty else {
            return false
        }
        // Align strip tolerance with `perpDrift <= 28` in `PresetPaneTabOverlayView` so
        // intra-strip Chrome-style dragging never flashes frosted drop overlays prematurely.
        let isVertical = (model.placement == .left || model.placement == .right)
        return model.cgTabBarFrame
            .insetBy(dx: isVertical ? -28 : -16, dy: isVertical ? -16 : -28)
            .contains(cgPoint)
    }

    /// Returns the currently multi-selected window IDs inside `paneID`, strictly ordered to match
    /// the visual tab strip order.
    public func selectedWindowIDs(inPane paneID: UUID) -> [WindowID] {
        guard let selected = selectedWindowIDsByPaneID[paneID], !selected.isEmpty else {
            return []
        }
        if let tabs = activeModels[paneID]?.tabs {
            return tabs.map(\.windowID).filter { selected.contains($0) }
        }
        if let solved = solvedPanesByID[paneID] {
            return solved.runtime.windowIDs.filter { selected.contains($0) }
        }
        return Array(selected)
    }

    /// Resolves the ordered list of window IDs moved when dragging `leadWindowID` from `paneID`.
    /// When `leadWindowID` belongs to the current multi-selection, the entire ordered selection moves;
    /// otherwise only `[leadWindowID]` moves (working identically for focused and unfocused tabs).
    public func resolvedDraggedWindowIDs(forPane paneID: UUID, leadWindowID: WindowID) -> [WindowID] {
        if selectedWindowIDsByPaneID[paneID]?.contains(leadWindowID) == true {
            let ordered = selectedWindowIDs(inPane: paneID)
            if !ordered.isEmpty {
                return ordered
            }
        }
        return [leadWindowID]
    }

    /// Handles a left-click on tab `index` inside `paneID`:
    /// - `⌘`-click toggles the tab in multi-selection without focusing/activating it.
    /// - `⇧`-click selects a contiguous range anchored at the last anchor or active tab without focusing.
    /// - Plain click clears multi-selection and activates the clicked tab.
    public func handleTabClick(
        paneID: UUID,
        index: Int,
        commandPressed: Bool,
        shiftPressed: Bool
    ) {
        guard let tabs = activeModels[paneID]?.tabs, tabs.indices.contains(index) else {
            if !commandPressed && !shiftPressed {
                clearTabSelection()
                triggerSelectTab(paneID: paneID, index: index)
            }
            return
        }
        let clickedID = tabs[index].windowID
        if shiftPressed {
            var affected = Set(selectedWindowIDsByPaneID.keys)
            for otherPaneID in Array(selectedWindowIDsByPaneID.keys) where otherPaneID != paneID {
                selectedWindowIDsByPaneID.removeValue(forKey: otherPaneID)
                selectionAnchorWindowIDByPaneID.removeValue(forKey: otherPaneID)
            }
            let anchorID: WindowID = {
                if let saved = selectionAnchorWindowIDByPaneID[paneID],
                   tabs.contains(where: { $0.windowID == saved }) {
                    return saved
                }
                if let activeID = tabs.first(where: \.isActive)?.windowID {
                    return activeID
                }
                return clickedID
            }()
            let anchorIdx = tabs.firstIndex(where: { $0.windowID == anchorID }) ?? index
            let lo = min(anchorIdx, index)
            let hi = max(anchorIdx, index)
            let rangeIDs = Set(tabs[lo...hi].map(\.windowID))
            if commandPressed {
                selectedWindowIDsByPaneID[paneID, default: []].formUnion(rangeIDs)
            } else {
                selectedWindowIDsByPaneID[paneID] = rangeIDs
            }
            selectionAnchorWindowIDByPaneID[paneID] = anchorID
            affected.insert(paneID)
            refreshSelectionModels(forPanes: affected)
            return
        }
        if commandPressed {
            var affected = Set(selectedWindowIDsByPaneID.keys)
            for otherPaneID in Array(selectedWindowIDsByPaneID.keys) where otherPaneID != paneID {
                selectedWindowIDsByPaneID.removeValue(forKey: otherPaneID)
                selectionAnchorWindowIDByPaneID.removeValue(forKey: otherPaneID)
            }
            var current = selectedWindowIDsByPaneID[paneID] ?? []
            if current.contains(clickedID) {
                current.remove(clickedID)
            } else {
                current.insert(clickedID)
                selectionAnchorWindowIDByPaneID[paneID] = clickedID
            }
            if current.isEmpty {
                selectedWindowIDsByPaneID.removeValue(forKey: paneID)
                selectionAnchorWindowIDByPaneID.removeValue(forKey: paneID)
            } else {
                selectedWindowIDsByPaneID[paneID] = current
            }
            affected.insert(paneID)
            refreshSelectionModels(forPanes: affected)
            return
        }
        clearTabSelection()
        triggerSelectTab(paneID: paneID, index: index)
    }

    /// Clears tab multi-selection for `paneID` (or across all panes when `nil`).
    public func clearTabSelection(forPane paneID: UUID? = nil) {
        let affected: Set<UUID>
        if let paneID {
            guard selectedWindowIDsByPaneID.removeValue(forKey: paneID) != nil
                || selectionAnchorWindowIDByPaneID.removeValue(forKey: paneID) != nil else {
                return
            }
            affected = [paneID]
        } else {
            guard !selectedWindowIDsByPaneID.isEmpty || !selectionAnchorWindowIDByPaneID.isEmpty else {
                return
            }
            affected = Set(selectedWindowIDsByPaneID.keys)
            selectedWindowIDsByPaneID.removeAll()
            selectionAnchorWindowIDByPaneID.removeAll()
        }
        refreshSelectionModels(forPanes: affected)
    }

    private func refreshSelectionModels(forPanes paneIDs: Set<UUID>) {
        guard !paneIDs.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for paneID in paneIDs {
            guard let existing = activeModels[paneID] else { continue }
            let selected = selectedWindowIDsByPaneID[paneID] ?? []
            let updatedTabs = existing.tabs.map { tab in
                PresetPaneTabItemModel(
                    windowID: tab.windowID,
                    title: tab.title,
                    bundleIdentifier: tab.bundleIdentifier,
                    pid: tab.pid,
                    isActive: tab.isActive,
                    isSelected: selected.contains(tab.windowID),
                    sharedStageCount: tab.sharedStageCount,
                    hasNotificationBadge: tab.hasNotificationBadge,
                    notificationBadgeLabel: tab.notificationBadgeLabel
                )
            }
            guard updatedTabs != existing.tabs else { continue }
            let updated = PresetPaneTabOverlayModel(
                paneID: existing.paneID,
                paneTitle: existing.paneTitle,
                cgTabBarFrame: existing.cgTabBarFrame,
                appKitTabBarFrame: existing.appKitTabBarFrame,
                tabs: updatedTabs,
                launcherState: existing.launcherState,
                isLockedStructure: existing.isLockedStructure,
                isZoomed: existing.isZoomed,
                canRemovePane: existing.canRemovePane,
                placement: existing.placement,
                displayMode: existing.displayMode,
                showEmptyPaneCloseButton: existing.showEmptyPaneCloseButton,
                isAutoHideRevealed: existing.isAutoHideRevealed,
                visualStyle: existing.visualStyle,
                language: existing.language,
                dropHighlight: existing.dropHighlight,
                availablePresets: existing.availablePresets,
                isSinglePane: existing.isSinglePane
            )
            upsertPanel(for: updated)
        }
    }

    /// Shows or repositions a click-through floating drag ghost pill near `appKitPoint` while
    /// dragging single unfocused tabs, multi-selected tab groups, or a whole pane tab box.
    public func showTabDragGhost(
        windowIDs: [WindowID],
        leadWindowID: WindowID? = nil,
        inPane paneID: UUID,
        atAppKitPoint appKitPoint: CGPoint
    ) {
        guard orderPanelsOnScreen, !windowIDs.isEmpty else { return }
        let tabsByID = Dictionary(
            uniqueKeysWithValues: (activeModels[paneID]?.tabs ?? []).map { ($0.windowID, $0) }
        )
        var orderedIDs = windowIDs
        if let leadWindowID, let idx = orderedIDs.firstIndex(of: leadWindowID), idx != 0 {
            orderedIDs.remove(at: idx)
            orderedIDs.insert(leadWindowID, at: 0)
        }
        let entries: [TabDragGhostBadgeModel.Entry] = orderedIDs.prefix(3).map { wid in
            let tab = tabsByID[wid]
            return TabDragGhostBadgeModel.Entry(
                id: wid,
                bundleIdentifier: tab?.bundleIdentifier ?? lastWindowBundleIDs[wid],
                pid: tab?.pid ?? lastWindowPIDs[wid]
            )
        }
        let leadTitle = orderedIDs.first.flatMap { tabsByID[$0]?.title ?? lastWindowTitles[$0] }
        let badgeModel = TabDragGhostBadgeModel(
            entries: entries,
            totalCount: windowIDs.count,
            leadTitle: leadTitle
        )
        let iconClusterWidth = CGFloat(20 + max(0, entries.count - 1) * 14)
        let width: CGFloat = windowIDs.count > 1
            ? (iconClusterWidth + 52)
            : min(164, iconClusterWidth + 102)
        let height: CGFloat = 32
        let panelFrame = CGRect(
            x: appKitPoint.x + 14,
            y: appKitPoint.y - height - 10,
            width: width,
            height: height
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let existing = dragGhostPanel {
            if lastDragGhostModel != badgeModel {
                lastDragGhostModel = badgeModel
                dragGhostHostingView?.rootView = TabDragGhostBadgeView(model: badgeModel)
            }
            existing.setFrame(panelFrame, display: false)
            if !existing.isVisible {
                existing.orderFrontRegardless()
            }
            return
        }
        let created = LiquidGlassPanel(
            contentRect: panelFrame,
            cornerRadius: 16,
            glassStyle: .clear,
            forceVisualEffectFallback: true
        )
        created.animationBehavior = .none
        created.ignoresMouseEvents = true
        created.isFloatingPanel = true
        created.level = .popUpMenu
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        created.hasShadow = true
        let hosting = NSHostingView(rootView: TabDragGhostBadgeView(model: badgeModel))
        hosting.sizingOptions = []
        created.contentView = hosting
        dragGhostPanel = created
        dragGhostHostingView = hosting
        lastDragGhostModel = badgeModel
        created.orderFrontRegardless()
        syncTeardownResources()
    }

    public func dismissTabDragGhost() {
        lastDragGhostModel = nil
        guard let panel = dragGhostPanel else { return }
        if orderPanelsOnScreen {
            panel.orderOut(nil)
        }
        panel.detachContentAndClose()
        dragGhostPanel = nil
        dragGhostHostingView = nil
        syncTeardownResources()
    }

    public func handleTabDragChanged(
        sourcePaneID: UUID,
        windowID: WindowID,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        let isNewDragPane = activeDraggingPaneIDs.insert(sourcePaneID).inserted
        if isNewDragPane || activeDragBaselineChipFramesByPaneID[sourcePaneID] == nil,
           let frames = liveTabChipSnapshotsByPaneID[sourcePaneID]?.frames,
           !frames.isEmpty {
            activeDragBaselineChipFramesByPaneID[sourcePaneID] = frames
        }
        beginOverlayDragSafetyWatchdog()
        let draggedIDs = resolvedDraggedWindowIDs(forPane: sourcePaneID, leadWindowID: windowID)
        if draggedIDs.count == 1,
           !(selectedWindowIDsByPaneID[sourcePaneID]?.isEmpty ?? true),
           selectedWindowIDsByPaneID[sourcePaneID]?.contains(windowID) != true {
            clearTabSelection(forPane: sourcePaneID)
        }
        setAutoHidePinnedOpen(true, forPane: sourcePaneID)
        let cgPoint = cgPoint(fromAppKitPoint: globalAppKitPoint)
        if isPointInsideTabReorderStrip(cgPoint, forPane: sourcePaneID) {
            dismissTabDragGhost()
            clearAllDropHighlights()
            onTabDualDragCancel?()
            return
        }
        showTabDragGhost(
            windowIDs: draggedIDs,
            leadWindowID: windowID,
            inPane: sourcePaneID,
            atAppKitPoint: globalAppKitPoint
        )
        if let onTabsDualDragChanged {
            onTabsDualDragChanged(sourcePaneID, draggedIDs, windowID, globalAppKitPoint, optionPressed)
            return
        }
        if let onTabDualDragChanged {
            onTabDualDragChanged(sourcePaneID, windowID, globalAppKitPoint, optionPressed)
            return
        }
        let targetPaneID = paneID(containingCGPoint: cgPoint)
        for existingPaneID in Array(dropHighlights.keys) where existingPaneID != targetPaneID {
            setDropHighlight(nil, forPane: existingPaneID)
        }
        if let targetPaneID, targetPaneID != sourcePaneID {
            setDropHighlight(optionPressed ? .optionSwap : .mergeTab, forPane: targetPaneID)
        }
    }

    public func handleTabDragEnded(
        sourcePaneID: UUID,
        windowID: WindowID,
        sourceIndex: Int,
        translation: CGSize,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        let draggedIDs = resolvedDraggedWindowIDs(forPane: sourcePaneID, leadWindowID: windowID)
        let baselineChipFrames = activeDragBaselineChipFramesByPaneID.removeValue(forKey: sourcePaneID)
        activeDraggingPaneIDs.remove(sourcePaneID)
        if activeDraggingPaneIDs.isEmpty {
            endOverlayDragSafetyWatchdog()
        }
        dismissTabDragGhost()
        setAutoHidePinnedOpen(false, forPane: sourcePaneID)
        clearAllDropHighlights()
        clearTabSelection()
        let cgPoint = cgPoint(fromAppKitPoint: globalAppKitPoint)
        let sourcePlacement = lastPlacementByPaneID[sourcePaneID] ?? tabBarPlacement
        let isVertical = (sourcePlacement == .left || sourcePlacement == .right)
        let delta = isVertical ? translation.height : translation.width
        let chipFrames = baselineChipFrames ?? liveTabChipSnapshotsByPaneID[sourcePaneID]?.frames ?? [:]
        if isPointInsideTabReorderStrip(cgPoint, forPane: sourcePaneID),
           let tabs = activeModels[sourcePaneID]?.tabs {
            onTabDualDragCancel?()
            if tabs.count > 1 {
                let targetIndex = Self.computeReorderTargetIndex(
                    sourceIndex: sourceIndex,
                    tabs: tabs,
                    chipFrames: chipFrames,
                    delta: delta,
                    isVertical: isVertical
                )
                if targetIndex != sourceIndex || draggedIDs.count > 1 {
                    if let onReorderTabs, draggedIDs.count > 1 {
                        onReorderTabs(sourcePaneID, draggedIDs, windowID, targetIndex)
                    } else if targetIndex != sourceIndex {
                        triggerReorderTab(paneID: sourcePaneID, windowID: windowID, toIndex: targetIndex)
                    }
                }
            }
            return
        }
        if let onTabsDualDragEnded {
            onTabsDualDragEnded(sourcePaneID, draggedIDs, windowID, sourceIndex, translation, globalAppKitPoint, optionPressed)
            return
        }
        if let onTabDualDragEnded {
            onTabDualDragEnded(sourcePaneID, windowID, sourceIndex, translation, globalAppKitPoint, optionPressed)
            return
        }
        guard let targetPaneID = paneID(containingCGPoint: cgPoint) else {
            if let onTearOffTabs, draggedIDs.count > 1 {
                onTearOffTabs(sourcePaneID, draggedIDs)
            } else {
                triggerTearOffTab(paneID: sourcePaneID, windowID: windowID)
            }
            return
        }
        if targetPaneID == sourcePaneID, let tabs = activeModels[sourcePaneID]?.tabs, tabs.count > 1 {
            let targetIndex = Self.computeReorderTargetIndex(
                sourceIndex: sourceIndex,
                tabs: tabs,
                chipFrames: chipFrames,
                delta: delta,
                isVertical: isVertical
            )
            if let onReorderTabs, draggedIDs.count > 1 {
                onReorderTabs(sourcePaneID, draggedIDs, windowID, targetIndex)
            } else if targetIndex != sourceIndex {
                triggerReorderTab(paneID: sourcePaneID, windowID: windowID, toIndex: targetIndex)
            }
        } else if targetPaneID != sourcePaneID {
            if optionPressed {
                triggerOptionSwap(sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)
            } else if let onMergeTabsDrop, draggedIDs.count > 1 {
                onMergeTabsDrop(draggedIDs, windowID, sourcePaneID, targetPaneID)
            } else {
                triggerMergeDrop(windowID: windowID, fromPane: sourcePaneID, ontoPane: targetPaneID)
            }
        }
    }

    /// Immediately tears down any active drag ghost, drop highlights, and drop preview overlays
    /// if a mouseUp event was missed mid-drag or the user pressed Escape.
    public func cancelActiveOverlayDragSession() {
        let hadPinned = !pinnedOpenAutoHidePaneIDs.isEmpty
        activeDraggingPaneIDs.removeAll()
        activeDragBaselineChipFramesByPaneID.removeAll()
        pinnedOpenAutoHidePaneIDs.removeAll()
        endOverlayDragSafetyWatchdog()
        dismissTabDragGhost()
        clearAllDropHighlights()
        onTabDualDragCancel?()
        if hadPinned && autoHideTabBar && lastLayout != nil {
            refreshLastLayoutIfNeeded()
        }
    }

    /// Fail-safe reconciler invoked on global `leftMouseUp` or watchdog poll when the physical
    /// primary mouse button is no longer held down.
    public func reconcileStuckDragIfMouseReleased(isLeftMouseButtonPressed: Bool) {
        guard !isLeftMouseButtonPressed else { return }
        guard !activeDraggingPaneIDs.isEmpty
            || dragGhostPanel != nil
            || !dropHighlights.isEmpty else {
            endOverlayDragSafetyWatchdog()
            return
        }
        cancelActiveOverlayDragSession()
    }

    private func beginOverlayDragSafetyWatchdog() {
        guard orderPanelsOnScreen, NSApp != nil else { return }
        if dragSafetyMonitors.isEmpty {
            let localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
                if event.type == .keyDown && event.keyCode == 53 {
                    self?.cancelActiveOverlayDragSession()
                    return nil
                }
                if event.type == .leftMouseUp {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.reconcileStuckDragIfMouseReleased(
                                isLeftMouseButtonPressed: (NSEvent.pressedMouseButtons & 1) != 0
                            )
                        }
                    }
                }
                return event
            }
            let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
                let isEscape = (event.type == .keyDown && event.keyCode == 53)
                let isMouseUp = (event.type == .leftMouseUp)
                guard isEscape || isMouseUp else { return }
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        if isEscape {
                            self?.cancelActiveOverlayDragSession()
                        } else {
                            self?.reconcileStuckDragIfMouseReleased(
                                isLeftMouseButtonPressed: (NSEvent.pressedMouseButtons & 1) != 0
                            )
                        }
                    }
                }
            }
            if let localMonitor {
                dragSafetyMonitors.append(localMonitor)
            }
            if let globalMonitor {
                dragSafetyMonitors.append(globalMonitor)
            }
            resources.setDragMonitors(dragSafetyMonitors)
        }
        if dragWatchdogTask == nil {
            dragWatchdogTask = Task { @MainActor [weak self] in
                var consecutiveReleasedTicks = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let self, !Task.isCancelled else { break }
                    guard !self.activeDraggingPaneIDs.isEmpty
                        || self.dragGhostPanel != nil
                        || !self.dropHighlights.isEmpty else {
                        self.endOverlayDragSafetyWatchdog()
                        break
                    }
                    if (NSEvent.pressedMouseButtons & 1) == 0 {
                        consecutiveReleasedTicks += 1
                        if consecutiveReleasedTicks >= 2 {
                            self.cancelActiveOverlayDragSession()
                            break
                        }
                    } else {
                        consecutiveReleasedTicks = 0
                    }
                }
            }
            resources.setDragWatchdogTask(dragWatchdogTask)
        }
    }

    private func endOverlayDragSafetyWatchdog() {
        dragWatchdogTask?.cancel()
        dragWatchdogTask = nil
        resources.setDragWatchdogTask(nil)
        for token in dragSafetyMonitors {
            NSEvent.removeMonitor(token)
        }
        dragSafetyMonitors.removeAll()
        resources.setDragMonitors([])
    }

    /// Prepares Desktop-Space tab overlays when entering or swiping across a native fullscreen Space:
    /// dismisses transient popovers, hover tooltips, and drag ghosts while keeping Desktop-Space-scoped
    /// tab panels (`collectionBehavior = [.ignoresCycle, .transient]`, `level = .normal`) warm in place
    /// so macOS WindowServer composites them at 0.0ms / 120Hz when swiping back to Desktop.
    /// Evicts only any panel whose window ID is explicitly detected on a native fullscreen Space.
    public func prepareForNativeFullscreenSpace(evictPanelIDsOnFullscreenSpace: Set<WindowID> = []) {
        isHoveringZoomButtonPaneID = nil
        revealedAutoHidePaneID = nil
        activeLauncherPopoverPaneIDs.removeAll()
        activeDraggingPaneIDs.removeAll()
        activeDragBaselineChipFramesByPaneID.removeAll()
        endOverlayDragSafetyWatchdog()
        cancelFileDragHover()
        dismissZoomMenu()
        dismissTabDragGhost()
        dropHighlights.removeAll()
        selectedWindowIDsByPaneID.removeAll()
        selectionAnchorWindowIDByPaneID.removeAll()

        guard !evictPanelIDsOnFullscreenSpace.isEmpty else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var evictedAny = false
        for (paneID, panel) in activePanels {
            let winNum = panel.windowNumber
            guard winNum > 0, evictPanelIDsOnFullscreenSpace.contains(WindowID(UInt32(winNum))) else {
                continue
            }
            evictedAny = true
            activePanels.removeValue(forKey: paneID)
            activeModels.removeValue(forKey: paneID)
            liveTabChipSnapshotsByPaneID.removeValue(forKey: paneID)
            if let hostingView = activeHostingViews.removeValue(forKey: paneID),
               recycledTabPanels.count < Self.maxRecycledTabPanels {
                if orderPanelsOnScreen {
                    panel.orderOut(nil)
                }
                recycledTabPanels.append(RecycledTabPanel(paneID: paneID, panel: panel, hostingView: hostingView))
            } else {
                panel.detachContentAndClose()
            }
        }
        for (paneID, panel) in emptyPlaceholderPanels {
            let winNum = panel.windowNumber
            guard winNum > 0, evictPanelIDsOnFullscreenSpace.contains(WindowID(UInt32(winNum))) else {
                continue
            }
            evictedAny = true
            emptyPlaceholderPanels.removeValue(forKey: paneID)
            emptyPlaceholderHostingViews.removeValue(forKey: paneID)
            emptyPlaceholderModels.removeValue(forKey: paneID)
            panel.detachContentAndClose()
        }
        for (paneID, panel) in autoHideHandlePanels {
            let winNum = panel.windowNumber
            guard winNum > 0, evictPanelIDsOnFullscreenSpace.contains(WindowID(UInt32(winNum))) else {
                continue
            }
            evictedAny = true
            autoHideHandlePanels.removeValue(forKey: paneID)
            autoHideHandleHostingViews.removeValue(forKey: paneID)
            panel.detachContentAndClose()
        }
        if evictedAny {
            lastLayout = nil
            syncTeardownResources()
        }
    }

    /// Synchronously orders out all active tab panels during a Stage transition without tearing down
    /// pooled `LiquidGlassPanel` + `NSHostingView` instances, preventing outgoing tab bars from
    /// lingering over the incoming Stage while keeping panel reuse zero-allocation.
    public func hideForStageTransition() {
        isHoveringZoomButtonPaneID = nil
        revealedAutoHidePaneID = nil
        activeLauncherPopoverPaneIDs.removeAll()
        activeDraggingPaneIDs.removeAll()
        activeDragBaselineChipFramesByPaneID.removeAll()
        endOverlayDragSafetyWatchdog()
        cancelFileDragHover()
        dismissZoomMenu()
        dismissTabDragGhost()
        dropHighlights.removeAll()
        selectedWindowIDsByPaneID.removeAll()
        selectionAnchorWindowIDByPaneID.removeAll()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for (paneID, panel) in activePanels {
            if let hostingView = activeHostingViews.removeValue(forKey: paneID),
               recycledTabPanels.count < Self.maxRecycledTabPanels {
                if orderPanelsOnScreen {
                    panel.orderOut(nil)
                }
                recycledTabPanels.append(RecycledTabPanel(paneID: paneID, panel: panel, hostingView: hostingView))
            } else {
                panel.detachContentAndClose()
            }
        }
        activePanels.removeAll()
        activeHostingViews.removeAll()
        activeModels.removeAll()
        liveTabChipSnapshotsByPaneID.removeAll()

        for panel in emptyPlaceholderPanels.values {
            panel.detachContentAndClose()
        }
        emptyPlaceholderPanels.removeAll()
        emptyPlaceholderHostingViews.removeAll()
        emptyPlaceholderModels.removeAll()

        for panel in autoHideHandlePanels.values {
            panel.detachContentAndClose()
        }
        autoHideHandlePanels.removeAll()
        autoHideHandleHostingViews.removeAll()

        solvedPanesByID.removeAll()
        paneFramesCGByID.removeAll()
        lastLayout = nil
        syncTeardownResources()
    }

    public func dismiss() {
        isHoveringZoomButtonPaneID = nil
        revealedAutoHidePaneID = nil
        pinnedOpenAutoHidePaneIDs.removeAll()
        activeLauncherPopoverPaneIDs.removeAll()
        activeDraggingPaneIDs.removeAll()
        activeDragBaselineChipFramesByPaneID.removeAll()
        endOverlayDragSafetyWatchdog()
        cancelFileDragHover()
        dismissZoomMenu()
        for panel in activePanels.values {
            panel.detachContentAndClose()
        }
        activePanels.removeAll()
        activeHostingViews.removeAll()
        for recycled in recycledTabPanels {
            recycled.panel.detachContentAndClose()
        }
        recycledTabPanels.removeAll()
        activeModels.removeAll()
        liveTabChipSnapshotsByPaneID.removeAll()
        for panel in emptyPlaceholderPanels.values {
            panel.detachContentAndClose()
        }
        emptyPlaceholderPanels.removeAll()
        emptyPlaceholderHostingViews.removeAll()
        emptyPlaceholderModels.removeAll()
        for panel in autoHideHandlePanels.values {
            panel.detachContentAndClose()
        }
        autoHideHandlePanels.removeAll()
        autoHideHandleHostingViews.removeAll()
        dropHighlights.removeAll()
        selectedWindowIDsByPaneID.removeAll()
        selectionAnchorWindowIDByPaneID.removeAll()
        dismissTabDragGhost()
        lastWindowNotificationBadges.removeAll()
        solvedPanesByID.removeAll()
        lastLayout = nil
        syncTeardownResources()
    }

    public func teardown() {
        dismiss()
    }

    private func handleZoomButtonHoverChanged(paneID: UUID, hovering: Bool) {
        if hovering {
            isHoveringZoomButtonPaneID = paneID
            zoomHoverCloseTask?.cancel()
            zoomHoverCloseTask = nil
            resources.setZoomHoverCloseTask(nil)
            guard activeZoomMenuPaneID != paneID else { return }
            zoomHoverOpenTask?.cancel()
            zoomHoverOpenTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard let self,
                      !Task.isCancelled,
                      self.isHoveringZoomButtonPaneID == paneID else {
                    return
                }
                self.showZoomMenu(forPane: paneID)
            }
            resources.setZoomHoverOpenTask(zoomHoverOpenTask)
        } else {
            if isHoveringZoomButtonPaneID == paneID {
                isHoveringZoomButtonPaneID = nil
            }
            zoomHoverOpenTask?.cancel()
            zoomHoverOpenTask = nil
            resources.setZoomHoverOpenTask(nil)
            scheduleZoomMenuDismissIfNeeded()
        }
    }

    private func handleZoomMenuHoverChanged(_ hovering: Bool) {
        isPointerInZoomMenu = hovering
        if hovering {
            zoomHoverCloseTask?.cancel()
            zoomHoverCloseTask = nil
            resources.setZoomHoverCloseTask(nil)
        } else {
            scheduleZoomMenuDismissIfNeeded()
        }
    }

    private func scheduleZoomMenuDismissIfNeeded() {
        zoomHoverCloseTask?.cancel()
        zoomHoverCloseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled else { return }
            if !self.isPointerInZoomMenu && self.isHoveringZoomButtonPaneID == nil {
                self.dismissZoomMenu()
            }
        }
        resources.setZoomHoverCloseTask(zoomHoverCloseTask)
    }

    private func resolvedZoomMenuFrame(
        for stripFrame: CGRect,
        placement: PresetTabBarPlacement = .top,
        menuSize: CGSize
    ) -> CGRect {
        let anchorScreen = NSScreen.screens.first(where: { $0.frame.intersects(stripFrame) }) ?? NSScreen.main
        let visibleBounds = anchorScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let minX = visibleBounds.minX + 8
        let maxX = max(minX, visibleBounds.maxX - menuSize.width - 8)
        let minY = visibleBounds.minY + 8
        let maxY = max(minY, visibleBounds.maxY - menuSize.height - 8)

        let rawX: CGFloat
        let rawY: CGFloat
        switch placement {
        case .left:
            let rightX = stripFrame.maxX + 6
            rawX = rightX <= maxX ? rightX : (stripFrame.minX - menuSize.width - 6)
            rawY = stripFrame.maxY - menuSize.height
        case .right:
            let leftX = stripFrame.minX - menuSize.width - 6
            rawX = leftX >= minX ? leftX : (stripFrame.maxX + 6)
            rawY = stripFrame.maxY - menuSize.height
        case .top, .bottom:
            rawX = stripFrame.minX + 6
            let belowY = stripFrame.minY - menuSize.height - 4
            rawY = belowY < minY ? (stripFrame.maxY + 4) : belowY
        }

        let x = min(max(rawX, minX), maxX)
        let y = min(max(rawY, minY), maxY)
        return CGRect(x: x, y: y, width: menuSize.width, height: menuSize.height)
    }

    private func makeZoomHoverMenuView(for model: PresetPaneTabOverlayModel) -> PaneZoomHoverMenuView {
        PaneZoomHoverMenuView(
            model: model,
            canZoomPane: onToggleZoomPane != nil,
            canSplitPane: !model.isLockedStructure && onSplitPane != nil,
            canToggleNativeFullscreen: onToggleNativeFullscreen != nil,
            onSelectSnapZone: { [weak self] paneID, zone in
                self?.triggerSnapZone(paneID: paneID, zone: zone)
            },
            onSplitPane: { [weak self] paneID, axis in
                self?.triggerSplitPane(paneID: paneID, axis: axis)
            },
            onToggleZoomPane: { [weak self] paneID in
                self?.triggerToggleZoomPane(paneID: paneID)
            },
            onToggleNativeFullscreen: { [weak self] windowID in
                self?.triggerToggleNativeFullscreen(windowID)
            },
            onMenuHoverChanged: { [weak self] hovering in
                self?.handleZoomMenuHoverChanged(hovering)
            }
        )
    }

    private func syncTeardownResources() {
        var all = Array(activePanels.values)
        all.append(contentsOf: recycledTabPanels.map(\.panel))
        all.append(contentsOf: emptyPlaceholderPanels.values)
        all.append(contentsOf: autoHideHandlePanels.values)
        if let zoomHoverMenuPanel {
            all.append(zoomHoverMenuPanel)
        }
        if let dragGhostPanel {
            all.append(dragGhostPanel)
        }
        resources.setPanels(all)
        resources.setZoomHoverOpenTask(zoomHoverOpenTask)
        resources.setZoomHoverCloseTask(zoomHoverCloseTask)
        resources.setFileDragHoverTask(fileDragHoverTask)
    }

    private func makeTabOverlayView(for model: PresetPaneTabOverlayModel) -> PresetPaneTabOverlayView {
        PresetPaneTabOverlayView(
            model: model,
            onSelectTab: { [weak self] paneID, index in
                self?.triggerSelectTab(paneID: paneID, index: index)
            },
            onTabClicked: { [weak self] paneID, index, commandPressed, shiftPressed in
                self?.handleTabClick(
                    paneID: paneID,
                    index: index,
                    commandPressed: commandPressed,
                    shiftPressed: shiftPressed
                )
            },
            onTearOffTab: { [weak self] paneID, windowID in
                self?.triggerTearOffTab(paneID: paneID, windowID: windowID)
            },
            onTearOffTabs: { [weak self] paneID, windowIDs in
                guard let self else { return }
                self.clearTabSelection()
                if let onTearOffTabs = self.onTearOffTabs {
                    onTearOffTabs(paneID, windowIDs)
                } else if let first = windowIDs.first {
                    self.triggerTearOffTab(paneID: paneID, windowID: first)
                }
            },
            onClearTabSelection: { [weak self] paneID in
                self?.clearTabSelection(forPane: paneID)
            },
            onLaunchApp: { [weak self] paneID, bundleID in
                self?.triggerLaunchApp(paneID: paneID, bundleID: bundleID)
            },
            onToggleZoomPane: { [weak self] paneID in
                self?.triggerToggleZoomPane(paneID: paneID)
            },
            onCloseWindow: { [weak self] windowID in
                self?.triggerCloseWindow(windowID)
            },
            onClosePaneAllWindows: { [weak self] paneID, windowIDs in
                self?.triggerClosePaneAllWindows(paneID: paneID, windowIDs: windowIDs)
            },
            onMinimizeWindow: { [weak self] windowID in
                self?.triggerMinimizeWindow(windowID)
            },
            onMinimizePaneAllWindows: { [weak self] paneID, windowIDs in
                self?.triggerMinimizePaneAllWindows(paneID: paneID, windowIDs: windowIDs)
            },
            onReorderTab: { [weak self] paneID, windowID, index in
                self?.triggerReorderTab(paneID: paneID, windowID: windowID, toIndex: index)
            },
            onSplitPane: { [weak self] paneID, axis in
                self?.triggerSplitPane(paneID: paneID, axis: axis)
            },
            onRemovePane: { [weak self] paneID in
                self?.triggerRemovePane(paneID: paneID)
            },
            onSelectSnapZone: { [weak self] paneID, zone in
                self?.triggerSnapZone(paneID: paneID, zone: zone)
            },
            onToggleNativeFullscreen: { [weak self] windowID in
                self?.triggerToggleNativeFullscreen(windowID)
            },
            onZoomButtonHoverChanged: { [weak self] paneID, hovering in
                self?.handleZoomButtonHoverChanged(paneID: paneID, hovering: hovering)
            },
            onTabDragChanged: { [weak self] sourcePaneID, windowID, globalPoint, optionPressed in
                self?.handleTabDragChanged(
                    sourcePaneID: sourcePaneID,
                    windowID: windowID,
                    globalAppKitPoint: globalPoint,
                    optionPressed: optionPressed
                )
            },
            onTabDragEnded: { [weak self] sourcePaneID, windowID, sourceIndex, translation, globalPoint, optionPressed in
                self?.handleTabDragEnded(
                    sourcePaneID: sourcePaneID,
                    windowID: windowID,
                    sourceIndex: sourceIndex,
                    translation: translation,
                    globalAppKitPoint: globalPoint,
                    optionPressed: optionPressed
                )
            },
            onSelectPreset: { [weak self] presetID in
                self?.onSelectPreset?(presetID)
            },
            onSelectCanvasBounds: { [weak self] paneID, bounds in
                self?.onSelectCanvasBounds?(paneID, bounds)
            },
            onContainerDragChanged: { [weak self] paneID, translation in
                guard let self else { return }
                self.activeDraggingPaneIDs.insert(paneID)
                self.beginOverlayDragSafetyWatchdog()
                self.onContainerDragChanged?(paneID, translation)
            },
            onContainerDragEnded: { [weak self] paneID, translation in
                guard let self else { return }
                self.activeDraggingPaneIDs.remove(paneID)
                if self.activeDraggingPaneIDs.isEmpty {
                    self.endOverlayDragSafetyWatchdog()
                }
                self.onContainerDragEnded?(paneID, translation)
            },
            onContainerDragAtPointChanged: { [weak self] paneID, translation, screenPoint, optionPressed in
                guard let self else { return }
                self.activeDraggingPaneIDs.insert(paneID)
                self.beginOverlayDragSafetyWatchdog()
                if let handler = self.onContainerDragAtPointChanged {
                    handler(paneID, translation, screenPoint, optionPressed)
                } else {
                    self.onContainerDragChanged?(paneID, translation)
                }
            },
            onContainerDragAtPointEnded: { [weak self] paneID, translation, screenPoint, optionPressed in
                guard let self else { return }
                self.activeDraggingPaneIDs.remove(paneID)
                if self.activeDraggingPaneIDs.isEmpty {
                    self.endOverlayDragSafetyWatchdog()
                }
                if let handler = self.onContainerDragAtPointEnded {
                    handler(paneID, translation, screenPoint, optionPressed)
                } else {
                    self.onContainerDragEnded?(paneID, translation)
                }
            },
            onContainerDoubleClick: { [weak self] paneID in
                self?.onContainerDoubleClick?(paneID)
            },
            onQuitApp: { [weak self] windowID, relaunch in
                self?.triggerQuitApp(windowID, relaunch: relaunch)
            },
            onReflowAsGrid: { [weak self] in
                self?.triggerReflowAsGrid()
            },
            onRaiseFloats: { [weak self] in
                self?.triggerRaiseFloats()
            },
            onWindowBehavior: { [weak self] windowID in
                self?.onWindowBehavior?(windowID)
            },
            onShowInStages: { [weak self] windowID in
                self?.onShowInStages?(windowID)
            },
            onRemoveFromCurrentStage: { [weak self] windowID in
                self?.onRemoveFromCurrentStage?(windowID)
            },
            onToggleVerticalTabs: { [weak self] paneID in
                self?.onToggleVerticalTabs?(paneID)
            },
            onSetTabBarPlacement: { [weak self] placement in
                self?.onSetTabBarPlacement?(placement)
            },
            onToggleVerticalRailCompact: { [weak self] paneID in
                self?.onToggleVerticalRailCompact?(paneID)
            },
            onLiveTabChipFramesChanged: { [weak self] paneID, frames in
                self?.updateLiveTabChipFrames(frames, forPane: paneID, sourceModel: model)
            },
            onRequestEmptyPaneFocus: { [weak self] paneID in
                self?.focusEmptyPaneSearch(paneID: paneID)
            }
        )
    }

    public func focusEmptyPaneSearch(paneID: UUID) {
        guard let panel = activePanels[paneID] as? PresetPaneTabPanel,
              activeModels[paneID]?.tabs.isEmpty == true else {
            return
        }
        panel.allowsKeyFocus = true
        panel.becomesKeyOnlyIfNeeded = true
        if orderPanelsOnScreen {
            panel.styleMask.remove(.nonactivatingPanel)
            NSApp?.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func updateLiveTabChipFrames(
        _ frames: [WindowID: CGRect],
        forPane paneID: UUID,
        sourceModel: PresetPaneTabOverlayModel
    ) {
        guard !activeDraggingPaneIDs.contains(paneID) else {
            return
        }
        guard let model = activeModels[paneID], !model.tabs.isEmpty else {
            liveTabChipSnapshotsByPaneID.removeValue(forKey: paneID)
            return
        }
        guard sourceModel.paneID == model.paneID,
              sourceModel.placement == model.placement,
              sourceModel.displayMode == model.displayMode,
              sourceModel.visualStyle == model.visualStyle,
              sourceModel.cgTabBarFrame.size == model.cgTabBarFrame.size,
              sourceModel.tabs.map(\.windowID) == model.tabs.map(\.windowID),
              sourceModel.tabs.map(\.title) == model.tabs.map(\.title) else {
            return
        }
        let validIDs = Set(model.tabs.map(\.windowID))
        let filtered = frames.filter { validIDs.contains($0.key) }
        guard !filtered.isEmpty else { return }
        liveTabChipSnapshotsByPaneID[paneID] = LiveTabChipSnapshot(
            tabIDs: model.tabs.map(\.windowID),
            tabTitles: model.tabs.map(\.title),
            barSize: model.cgTabBarFrame.size,
            placement: model.placement,
            displayMode: model.displayMode,
            visualStyle: model.visualStyle,
            frames: filtered
        )
    }

    private static func isOriginOnlyUpdate(
        from previous: PresetPaneTabOverlayModel?,
        to next: PresetPaneTabOverlayModel
    ) -> Bool {
        guard let previous else { return false }
        return previous.paneID == next.paneID
            && previous.paneTitle == next.paneTitle
            && previous.cgTabBarFrame.size == next.cgTabBarFrame.size
            && previous.appKitTabBarFrame.size == next.appKitTabBarFrame.size
            && previous.tabs == next.tabs
            && previous.launcherState == next.launcherState
            && previous.isLockedStructure == next.isLockedStructure
            && previous.isZoomed == next.isZoomed
            && previous.canRemovePane == next.canRemovePane
            && previous.placement == next.placement
            && previous.displayMode == next.displayMode
            && previous.showEmptyPaneCloseButton == next.showEmptyPaneCloseButton
            && previous.isAutoHideRevealed == next.isAutoHideRevealed
            && previous.visualStyle == next.visualStyle
            && previous.language == next.language
            && previous.dropHighlight == next.dropHighlight
            && previous.availablePresets == next.availablePresets
            && previous.isSinglePane == next.isSinglePane
    }

    private func popRecycledPanel(
        forPaneID paneID: UUID,
        from pool: inout [RecycledTabPanel]
    ) -> RecycledTabPanel? {
        if let idx = pool.lastIndex(where: { $0.paneID == paneID }) {
            return pool.remove(at: idx)
        }
        return pool.popLast()
    }

    private func upsertPanel(for model: PresetPaneTabOverlayModel) {
        var emptyPool: [RecycledTabPanel] = []
        upsertPanel(for: model, samePassRecyclePool: &emptyPool)
    }

    private func upsertPanel(
        for model: PresetPaneTabOverlayModel,
        samePassRecyclePool: inout [RecycledTabPanel]
    ) {
        let previousModel = activeModels[model.paneID]
        if let existing = activePanels[model.paneID], previousModel == model {
            if orderPanelsOnScreen && !existing.isVisible {
                orderTabPanel(existing, for: model)
            }
            return
        }
        activeModels[model.paneID] = model
        if model.tabs.isEmpty {
            liveTabChipSnapshotsByPaneID.removeValue(forKey: model.paneID)
        } else if let snapshot = liveTabChipSnapshotsByPaneID[model.paneID],
                  snapshot.tabIDs != model.tabs.map(\.windowID)
                    || snapshot.tabTitles != model.tabs.map(\.title)
                    || snapshot.barSize != model.cgTabBarFrame.size
                    || snapshot.placement != model.placement
                    || snapshot.displayMode != model.displayMode
                    || snapshot.visualStyle != model.visualStyle {
            liveTabChipSnapshotsByPaneID.removeValue(forKey: model.paneID)
        }

        let originOnlyUpdate = Self.isOriginOnlyUpdate(from: previousModel, to: model)
        let targetLevel: NSWindow.Level = model.tabs.isEmpty
            ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            : .normal
        let targetCorners = Self.panelCornerMask(for: model.placement)
        let targetBehavior: NSWindow.CollectionBehavior = [.ignoresCycle, .transient]
        let allowKeyFocus = model.tabs.isEmpty
        let panel: LiquidGlassPanel
        if let existing = activePanels[model.paneID] {
            panel = existing
            if originOnlyUpdate, activeHostingViews[model.paneID] != nil {
                if panel.frame != model.appKitTabBarFrame {
                    panel.setFrame(model.appKitTabBarFrame, display: false)
                }
            } else {
                let tabView = makeTabOverlayView(for: model)
                if let existingHostingView = activeHostingViews[model.paneID] {
                    existingHostingView.rootView = tabView
                } else {
                    let hostingView = FirstMouseHostingView(rootView: tabView)
                    hostingView.sizingOptions = []
                    configureFileDragCallbacks(on: hostingView)
                    panel.setGlassContent(hostingView)
                    activeHostingViews[model.paneID] = hostingView
                }
                applyPanelChromeIfChanged(
                    panel,
                    frame: model.appKitTabBarFrame,
                    level: targetLevel,
                    corners: targetCorners,
                    collectionBehavior: targetBehavior,
                    allowKeyFocus: allowKeyFocus
                )
            }
        } else if let recycled = popRecycledPanel(forPaneID: model.paneID, from: &samePassRecyclePool)
                    ?? popRecycledPanel(forPaneID: model.paneID, from: &recycledTabPanels) {
            let tabView = makeTabOverlayView(for: model)
            panel = recycled.panel
            liveTabChipSnapshotsByPaneID.removeValue(forKey: model.paneID)
            recycled.hostingView.rootView = tabView
            applyPanelChromeIfChanged(
                panel,
                frame: model.appKitTabBarFrame,
                level: targetLevel,
                corners: targetCorners,
                collectionBehavior: targetBehavior,
                allowKeyFocus: allowKeyFocus
            )
            if orderPanelsOnScreen {
                // Flush the updated SwiftUI strip into the recycled backing store before ordering
                // on-screen so WindowServer never flashes the outgoing Stage's stale tab pixels.
                recycled.hostingView.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
            }
            activePanels[model.paneID] = panel
            activeHostingViews[model.paneID] = recycled.hostingView
            reusedPanelCount += 1
        } else {
            let tabView = makeTabOverlayView(for: model)
            let created = PresetPaneTabPanel(
                contentRect: model.appKitTabBarFrame,
                cornerRadius: ObsidianTheme.cardCornerRadius,
                glassStyle: .hud,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.animationBehavior = .none
            created.allowsKeyFocus = allowKeyFocus
            created.becomesKeyOnlyIfNeeded = true
            created.ignoresMouseEvents = false
            created.isFloatingPanel = false
            created.level = targetLevel
            // Stay scoped to the current desktop Space; never leak onto native fullscreen Spaces or other Spaces.
            created.collectionBehavior = targetBehavior
            created.glassView.maskedCorners = targetCorners
            let hostingView = FirstMouseHostingView(rootView: tabView)
            hostingView.sizingOptions = []
            configureFileDragCallbacks(on: hostingView)
            created.setGlassContent(hostingView)
            activePanels[model.paneID] = created
            activeHostingViews[model.paneID] = hostingView
            panel = created
        }

        if orderPanelsOnScreen {
            orderTabPanel(panel, for: model)
        }
    }

    private func applyPanelChromeIfChanged(
        _ panel: LiquidGlassPanel,
        frame: CGRect,
        level: NSWindow.Level,
        corners: CACornerMask,
        collectionBehavior: NSWindow.CollectionBehavior,
        allowKeyFocus: Bool
    ) {
        if let tabPanel = panel as? PresetPaneTabPanel, tabPanel.allowsKeyFocus != allowKeyFocus {
            tabPanel.allowsKeyFocus = allowKeyFocus
        }
        if !panel.becomesKeyOnlyIfNeeded {
            panel.becomesKeyOnlyIfNeeded = true
        }
        if !allowKeyFocus && !panel.styleMask.contains(.nonactivatingPanel) {
            panel.styleMask.insert(.nonactivatingPanel)
        }
        if panel.animationBehavior != .none {
            panel.animationBehavior = .none
        }
        if panel.isFloatingPanel {
            panel.isFloatingPanel = false
        }
        if panel.level != level {
            panel.level = level
        }
        if panel.collectionBehavior != collectionBehavior {
            panel.collectionBehavior = collectionBehavior
        }
        if panel.glassView.cornerRadius != ObsidianTheme.cardCornerRadius {
            panel.glassView.cornerRadius = ObsidianTheme.cardCornerRadius
        }
        if panel.glassView.maskedCorners != corners {
            panel.glassView.maskedCorners = corners
        }
        if panel.frame != frame {
            panel.setFrame(frame, display: false)
        }
    }

    private func orderTabPanel(_ panel: LiquidGlassPanel, for model: PresetPaneTabOverlayModel) {
        if !model.tabs.isEmpty,
           let targetWID = (model.tabs.first(where: \.isActive) ?? model.tabs.first)?.windowID {
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            panel.order(.above, relativeTo: Int(targetWID.rawValue))
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        } else if let placeholder = emptyPlaceholderPanels[model.paneID] {
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            panel.order(.above, relativeTo: placeholder.windowNumber)
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Re-asserts tab strip Z-order relative to active tabbed windows so tab bars remain flush above
    /// their own pane's window without covering independent floating apps (#10).
    public func syncPanelZOrderRelativeToActiveWindows() {
        guard orderPanelsOnScreen else { return }
        for (paneID, panel) in activePanels {
            guard let model = activeModels[paneID] else { continue }
            orderTabPanel(panel, for: model)
        }
        for (paneID, handlePanel) in autoHideHandlePanels {
            if let pane = solvedPanesByID[paneID], let activeWID = pane.activeWindowID {
                if !handlePanel.isVisible {
                    handlePanel.orderFrontRegardless()
                }
                handlePanel.order(.above, relativeTo: Int(activeWID.rawValue))
                if !handlePanel.isVisible {
                    handlePanel.orderFrontRegardless()
                }
            } else {
                handlePanel.orderFrontRegardless()
            }
        }
    }

    /// Re-asserts tab strip Z-order for the pane currently displaying `windowID`.
    public func syncPanelZOrder(forWindowID windowID: WindowID) {
        guard orderPanelsOnScreen else { return }
        for (paneID, model) in activeModels {
            guard model.tabs.contains(where: { $0.windowID == windowID }),
                  let panel = activePanels[paneID] else {
                continue
            }
            orderTabPanel(panel, for: model)
            return
        }
        for (paneID, handlePanel) in autoHideHandlePanels {
            guard let pane = solvedPanesByID[paneID], pane.activeWindowID == windowID else { continue }
            if !handlePanel.isVisible {
                handlePanel.orderFrontRegardless()
            }
            handlePanel.order(.above, relativeTo: Int(windowID.rawValue))
            if !handlePanel.isVisible {
                handlePanel.orderFrontRegardless()
            }
            return
        }
    }

    private func configureFileDragCallbacks(on hostingView: NSHostingView<PresetPaneTabOverlayView>) {
        guard let firstMouse = hostingView as? FirstMouseHostingView<PresetPaneTabOverlayView> else { return }
        firstMouse.enableFileDragHoverTracking()
        firstMouse.onFileDraggingUpdated = { [weak self] appKitPoint in
            self?.handleFileDragHover(atAppKitPoint: appKitPoint, hasFileDragPayload: true)
        }
        firstMouse.onFileDraggingExited = { [weak self] in
            self?.cancelFileDragHover()
        }
    }

    private func upsertEmptyPlaceholderPanel(for model: EmptyPanePlaceholderModel) {
        if let existing = emptyPlaceholderPanels[model.paneID], emptyPlaceholderModels[model.paneID] == model {
            if orderPanelsOnScreen && !existing.isVisible {
                existing.orderFrontRegardless()
            }
            return
        }
        let placeholderView = EmptyPanePlaceholderView(
            model: model,
            onLaunchApp: { [weak self] paneID, bundleID in
                self?.triggerLaunchApp(paneID: paneID, bundleID: bundleID)
            },
            onRemovePane: { [weak self] paneID in
                self?.triggerRemovePane(paneID: paneID)
            },
            onLauncherPopoverChanged: { [weak self] paneID, isOpen in
                guard let self else { return }
                if isOpen {
                    self.activeLauncherPopoverPaneIDs.insert(paneID)
                } else {
                    self.activeLauncherPopoverPaneIDs.remove(paneID)
                }
                if self.autoHideTabBar {
                    self.refreshLastLayoutIfNeeded()
                }
            }
        )
        let panel: LiquidGlassPanel
        let behindNormalWindowsLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        if let existing = emptyPlaceholderPanels[model.paneID] {
            panel = existing
            panel.isFloatingPanel = false
            panel.level = behindNormalWindowsLevel
            if panel.frame != model.appKitContentFrame {
                panel.setFrame(model.appKitContentFrame, display: false)
            }
            if let existingHosting = emptyPlaceholderHostingViews[model.paneID] {
                existingHosting.rootView = placeholderView
            } else {
                let hosting = FirstMouseHostingView(rootView: placeholderView)
                hosting.sizingOptions = []
                panel.setGlassContent(hosting)
                emptyPlaceholderHostingViews[model.paneID] = hosting
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitContentFrame,
                cornerRadius: 12,
                glassStyle: .regular,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.animationBehavior = .none
            created.ignoresMouseEvents = false
            // Keep empty placeholders strictly behind normal/detached app windows and tab strips.
            created.isFloatingPanel = false
            created.level = behindNormalWindowsLevel
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hosting = FirstMouseHostingView(rootView: placeholderView)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            emptyPlaceholderPanels[model.paneID] = created
            emptyPlaceholderHostingViews[model.paneID] = hosting
            panel = created
        }
        emptyPlaceholderModels[model.paneID] = model
        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }

    private func upsertAutoHideHandlePanel(
        for pane: BentoSolvedPane,
        placement overridePlacement: PresetTabBarPlacement? = nil
    ) {
        let resolvedPlacement = overridePlacement ?? tabBarPlacement
        let handleCG = Self.autoHideHandleCGFrame(for: pane, placement: resolvedPlacement)
        guard handleCG.width >= 2, handleCG.height >= 2, max(handleCG.width, handleCG.height) >= 8 else {
            if let stale = autoHideHandlePanels.removeValue(forKey: pane.id) {
                stale.detachContentAndClose()
            }
            autoHideHandleHostingViews.removeValue(forKey: pane.id)
            return
        }
        let handleAppKit = SafeAreaCalculator.toAppKitCoordinates(
            handleCG,
            primaryDisplayHeight: primaryDisplayHeight
        )
        let handleView = AutoHideEdgeHandleView(placement: resolvedPlacement)
        if let existing = autoHideHandlePanels[pane.id] {
            existing.isFloatingPanel = false
            existing.level = .normal
            existing.setFrame(handleAppKit, display: true)
            if let hosting = autoHideHandleHostingViews[pane.id] {
                hosting.rootView = handleView
            } else {
                let hosting = FirstMouseHostingView(rootView: handleView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                autoHideHandleHostingViews[pane.id] = hosting
            }
            if orderPanelsOnScreen {
                if let activeWID = pane.activeWindowID {
                    existing.order(.above, relativeTo: Int(activeWID.rawValue))
                } else {
                    existing.orderFrontRegardless()
                }
            }
            return
        }
        let created = LiquidGlassPanel(
            contentRect: handleAppKit,
            cornerRadius: min(3, min(handleCG.width, handleCG.height) * 0.5),
            glassStyle: .regular,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        created.animationBehavior = .none
        created.ignoresMouseEvents = true
        created.isFloatingPanel = false
        created.level = .normal
        created.collectionBehavior = [.ignoresCycle, .transient]
        let hosting = FirstMouseHostingView(rootView: handleView)
        hosting.sizingOptions = []
        created.setGlassContent(hosting)
        autoHideHandlePanels[pane.id] = created
        autoHideHandleHostingViews[pane.id] = hosting
        if orderPanelsOnScreen {
            if let activeWID = pane.activeWindowID {
                created.order(.above, relativeTo: Int(activeWID.rawValue))
            } else {
                created.orderFrontRegardless()
            }
        }
    }
}
