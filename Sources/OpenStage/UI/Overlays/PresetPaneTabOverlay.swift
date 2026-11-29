import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Observation
import os
import SwiftUI

/// Visual representation of a single tab item inside a Bento/Tabbed pane strip.
public struct PresetPaneTabItemModel: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let title: String
    public let bundleIdentifier: String?
    public let isActive: Bool
    public let sharedStageCount: Int

    public init(
        windowID: WindowID,
        title: String,
        bundleIdentifier: String? = nil,
        isActive: Bool,
        sharedStageCount: Int = 1
    ) {
        self.windowID = windowID
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.isActive = isActive
        self.sharedStageCount = max(1, sharedStageCount)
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

    public static func swiftUIColor(for option: BentoTabTextColorOption) -> Color {
        switch option {
        case .primary: return .primary
        case .secondary: return .secondary
        case .white: return .white
        case .black: return .black
        case .accent: return .accentColor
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

/// Tracks Option modifier key state dynamically while context menus are displayed (#6).
@MainActor
@Observable
final class OptionModifierMonitor {
    var isOptionPressed: Bool = NSEvent.modifierFlags.contains(.option)

    @ObservationIgnored
    private var monitor: Any?

    func start() {
        isOptionPressed = NSEvent.modifierFlags.contains(.option)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                self?.isOptionPressed = event.modifierFlags.contains(.option)
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

/// Full-size frosted glass placeholder displayed over an empty Bento/TabStack pane's content frame (#1).
public struct EmptyPanePlaceholderView: View {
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
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05 * model.visualStyle.paneOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            model.dropHighlight != nil
                                ? Color.accentColor.opacity(0.75)
                                : Color.white.opacity(0.14),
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
                .help(L10n.string("overlay.preset_tab.remove_pane_help", language: model.language))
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
        availablePresets: [PresetQuickChoice] = []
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
    }
}

private enum PresetPaneTabOverlayCoordinateSpace {
    static let strip = "PresetPaneTabStripSpace"
}

private struct PresetPaneTabChipLayoutPreference: Equatable, Sendable {
    var chipFrames: [WindowID: CGRect] = [:]
    var viewportFrame: CGRect? = nil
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
    }
}

/// SwiftUI view for a single Bento/Tabbed pane's tab bar, macOS-style top-left traffic lights,
/// split/remove menu, hover window-tiling menu trigger, app icons, tear-off controls, and launcher.
public struct PresetPaneTabOverlayView: View {
    public let model: PresetPaneTabOverlayModel
    public let onSelectTab: @MainActor (UUID, Int) -> Void
    public let onTearOffTab: @MainActor (UUID, WindowID) -> Void
    public let onLaunchApp: @MainActor (UUID, String) -> Void
    public let onToggleZoomPane: (@MainActor (UUID) -> Void)?
    public let onCloseWindow: (@MainActor (WindowID) -> Void)?
    public let onMinimizeWindow: (@MainActor (WindowID) -> Void)?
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
    public let onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)?
    public let onQuitApp: (@MainActor (WindowID, Bool) -> Void)?
    public let onReflowAsGrid: (@MainActor () -> Void)?
    public let onRaiseFloats: (@MainActor () -> Void)?
    public let onWindowBehavior: (@MainActor (WindowID) -> Void)?
    public let onShowInStages: (@MainActor (WindowID) -> Void)?
    public let onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)?
    public let onLiveTabChipFramesChanged: (@MainActor @Sendable (UUID, [WindowID: CGRect]) -> Void)?
    @State private var launcherQuery: String = ""
    @State private var draggingWindowID: WindowID?
    @State private var dragTranslation: CGSize = .zero
    @State private var containerDragTranslation: CGSize = .zero
    @State private var isHoveringTrafficLights: Bool = false
    @State private var hoveredIconRailTabID: WindowID?
    @State private var optionMonitor = OptionModifierMonitor()

    public init(
        model: PresetPaneTabOverlayModel,
        onSelectTab: @escaping @MainActor (UUID, Int) -> Void,
        onTearOffTab: @escaping @MainActor (UUID, WindowID) -> Void,
        onLaunchApp: @escaping @MainActor (UUID, String) -> Void,
        onToggleZoomPane: (@MainActor (UUID) -> Void)? = nil,
        onCloseWindow: (@MainActor (WindowID) -> Void)? = nil,
        onMinimizeWindow: (@MainActor (WindowID) -> Void)? = nil,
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
        onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)? = nil,
        onQuitApp: (@MainActor (WindowID, Bool) -> Void)? = nil,
        onReflowAsGrid: (@MainActor () -> Void)? = nil,
        onRaiseFloats: (@MainActor () -> Void)? = nil,
        onWindowBehavior: (@MainActor (WindowID) -> Void)? = nil,
        onShowInStages: (@MainActor (WindowID) -> Void)? = nil,
        onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)? = nil,
        onLiveTabChipFramesChanged: (@MainActor @Sendable (UUID, [WindowID: CGRect]) -> Void)? = nil
    ) {
        self.model = model
        self.onSelectTab = onSelectTab
        self.onTearOffTab = onTearOffTab
        self.onLaunchApp = onLaunchApp
        self.onToggleZoomPane = onToggleZoomPane
        self.onCloseWindow = onCloseWindow
        self.onMinimizeWindow = onMinimizeWindow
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
        self.onContainerDragEnded = onContainerDragEnded
        self.onQuitApp = onQuitApp
        self.onReflowAsGrid = onReflowAsGrid
        self.onRaiseFloats = onRaiseFloats
        self.onWindowBehavior = onWindowBehavior
        self.onShowInStages = onShowInStages
        self.onRemoveFromCurrentStage = onRemoveFromCurrentStage
        self.onLiveTabChipFramesChanged = onLiveTabChipFramesChanged
    }

    private var activeTab: PresetPaneTabItemModel? {
        model.tabs.first(where: \.isActive) ?? model.tabs.first
    }

    private var isVerticalRail: Bool {
        model.placement == .left || model.placement == .right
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
            model.isAutoHideRevealed
                ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor).opacity(max(0.92, model.visualStyle.tabBarOpacity)))
                : AnyShapeStyle(Color.clear)
        )
        .opacity(model.isAutoHideRevealed ? 1.0 : model.visualStyle.tabBarOpacity)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(highlightBorderColor, lineWidth: model.dropHighlight == nil ? 0 : 1.5)
        )
        .onPreferenceChange(PresetPaneTabChipLayoutPreferenceKey.self) { preference in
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

    private var horizontalBarBody: some View {
        HStack(spacing: 6) {
            trafficLightCluster

            if hasSplitOrLayoutActions {
                paneActionMenuButton
            }

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 12)

            if model.tabs.isEmpty {
                emptyPaneLauncherStrip
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                            tabChip(tab, index: index)
                        }
                    }
                }
                .scrollIndicators(.never)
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

            Color.clear
                .frame(minWidth: 16, maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { value in
                            containerDragTranslation = value.translation
                        }
                        .onEnded { value in
                            let translation = value.translation
                            containerDragTranslation = .zero
                            onContainerDragEnded?(model.paneID, translation)
                        }
                )

            if let highlight = model.dropHighlight {
                dropBadge(for: highlight)
            }

            if model.isLockedStructure {
                Image(systemName: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .help(L10n.string("overlay.preset_tab.locked_help", language: model.language))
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
                VStack(spacing: 4) {
                    trafficLightCluster
                    if hasSplitOrLayoutActions {
                        paneActionMenuButton
                    }
                }
            } else {
                HStack(spacing: 6) {
                    trafficLightCluster
                    Spacer(minLength: 2)
                    if hasSplitOrLayoutActions {
                        paneActionMenuButton
                    }
                    if model.isLockedStructure {
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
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
                    .help(L10n.string("overlay.empty_pane.launch_app_here", language: model.language))
                } else {
                    emptyPaneLauncherStrip
                }
            } else {
                ScrollView(.vertical, showsIndicators: !iconsOnly) {
                    VStack(alignment: iconsOnly ? .center : .leading, spacing: 5) {
                        ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                            if iconsOnly {
                                iconOnlyTabChip(tab, index: index)
                            } else {
                                tabChip(tab, index: index)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: iconsOnly ? .center : .leading)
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

            Spacer(minLength: 4)
        }
        .padding(.horizontal, (iconsOnly ? 4 : 8) + (iconsOnly ? 0 : min(model.visualStyle.tabBarPadding * 0.5, 12)))
        .padding(.vertical, 6 + min(model.visualStyle.tabBarPadding, 24))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var paneActionMenuButton: some View {
        Menu {
            paneSplitContextMenuItems
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(3)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.string("overlay.preset_tab.split_menu_help", language: model.language))
    }

    private var trafficLightCluster: some View {
        let currentTab = activeTab
        let canCloseOrRemoveEmpty: Bool = if model.tabs.isEmpty {
            model.showEmptyPaneCloseButton && model.canRemovePane && !model.isLockedStructure && onRemovePane != nil
        } else {
            onCloseWindow != nil && currentTab != nil
        }
        let closeHelp = model.tabs.isEmpty
            ? L10n.string("overlay.preset_tab.remove_pane_help", fallback: "Remove Empty Pane")
            : L10n.string("overlay.preset_tab.close_help", fallback: "Close Window")
        let canMinimize = !model.tabs.isEmpty && onMinimizeWindow != nil && currentTab != nil
        let canZoomOrTile = onToggleZoomPane != nil || onSelectSnapZone != nil || onToggleNativeFullscreen != nil

        return HStack(spacing: 6) {
            trafficLightButton(
                color: Color(red: 1.0, green: 0.373, blue: 0.341),
                symbolName: "xmark",
                symbolSize: 7.5,
                isEnabled: canCloseOrRemoveEmpty,
                helpText: closeHelp
            ) {
                if model.tabs.isEmpty {
                    if model.canRemovePane && !model.isLockedStructure {
                        onRemovePane?(model.paneID)
                    }
                } else if let currentTab {
                    onCloseWindow?(currentTab.windowID)
                }
            }

            trafficLightButton(
                color: Color(red: 0.996, green: 0.737, blue: 0.180),
                symbolName: "minus",
                symbolSize: 7.5,
                isEnabled: canMinimize,
                helpText: L10n.string("overlay.preset_tab.minimize_help", fallback: "Minimize Window")
            ) {
                if let currentTab {
                    onMinimizeWindow?(currentTab.windowID)
                }
            }

            trafficLightButton(
                color: Color(red: 0.157, green: 0.784, blue: 0.251),
                symbolName: model.isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                symbolSize: 6.5,
                isEnabled: canZoomOrTile,
                helpText: L10n.string("overlay.preset_tab.zoom_help", fallback: "Toggle pane zoom")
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
            .frame(width: 12, height: 12)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(helpText)
    }

    @ViewBuilder
    private var paneSplitContextMenuItems: some View {
        if let onSplitPane, !model.isLockedStructure {
            Button {
                onSplitPane(model.paneID, .horizontal)
            } label: {
                Label(
                    L10n.string("settings.bento_box.split_horizontal", fallback: "Split Left / Right"),
                    systemImage: "rectangle.split.2x1"
                )
            }
            Button {
                onSplitPane(model.paneID, .vertical)
            } label: {
                Label(
                    L10n.string("settings.bento_box.split_vertical", fallback: "Split Top / Bottom"),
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
    }

    @ViewBuilder
    private func iconOnlyTabChip(_ tab: PresetPaneTabItemModel, index: Int) -> some View {
        Button {
            onSelectTab(model.paneID, index)
        } label: {
            Group {
                if let icon = Self.appIcon(for: tab.bundleIdentifier) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 14, weight: .medium))
                }
            }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tabPillFillColor(isActive: tab.isActive))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(tabPillBorderColor(isActive: tab.isActive), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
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
        .onHover { hovering in
            hoveredIconRailTabID = hovering ? tab.windowID : (hoveredIconRailTabID == tab.windowID ? nil : hoveredIconRailTabID)
        }
        .popover(
            isPresented: Binding(
                get: { hoveredIconRailTabID == tab.windowID },
                set: { open in
                    if !open && hoveredIconRailTabID == tab.windowID {
                        hoveredIconRailTabID = nil
                    }
                }
            ),
            arrowEdge: model.placement == .left ? .trailing : .leading
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let bid = tab.bundleIdentifier {
                    Text(Self.shortAppName(bid))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .contextMenu {
            tabContextMenuItems(tab, index: index)
        }
    }

    private func tabPillFillColor(isActive: Bool) -> Color {
        if !isActive {
            return Color.primary.opacity(0.08)
        }
        switch model.visualStyle.tabTintMode {
        case .neutral: return Color.primary.opacity(0.20)
        case .accent: return Color.accentColor.opacity(0.26)
        }
    }

    private func tabPillBorderColor(isActive: Bool) -> Color {
        if !isActive {
            return Color.white.opacity(0.14)
        }
        switch model.visualStyle.tabTintMode {
        case .neutral: return Color.primary.opacity(0.45)
        case .accent: return Color.accentColor.opacity(0.55)
        }
    }

    @ViewBuilder
    private func tabContextMenuItems(_ tab: PresetPaneTabItemModel, index: Int) -> some View {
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
    private func tabChip(_ tab: PresetPaneTabItemModel, index: Int) -> some View {
        let labelScale = max(0.85, min(1.35, model.visualStyle.tabHeight / 28.0))
        let maxChipWidth: CGFloat? = isVerticalRail
            ? nil
            : (model.visualStyle.tabWidthStyle == .narrow ? 124 : nil)
        let textColor = BentoTabBarVisualStyle.swiftUIColor(
            for: tab.isActive ? model.visualStyle.activeTextColor : model.visualStyle.inactiveTextColor
        )
        HStack(spacing: 4) {
            Button {
                onSelectTab(model.paneID, index)
            } label: {
                HStack(spacing: 4) {
                    if let icon = Self.appIcon(for: tab.bundleIdentifier) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 13 * labelScale, height: 13 * labelScale)
                    }
                    Text(tab.title)
                        .font(.system(size: 11 * labelScale, weight: tab.isActive ? .semibold : .regular))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
                .frame(maxWidth: maxChipWidth, alignment: .leading)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if tab.sharedStageCount > 1 {
                Button {
                    onShowInStages?(tab.windowID)
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "square.on.square")
                            .font(.system(size: 8, weight: .semibold))
                        Text("\(tab.sharedStageCount)")
                    }
                    .font(.system(size: 9 * labelScale, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.string("window_stages.shared_badge_tooltip", language: model.language))
            }

            if isVerticalRail {
                Spacer(minLength: 2)
            }

            Button {
                onTearOffTab(model.paneID, tab.windowID)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.string("overlay.preset_tab.detach_help", language: model.language))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3 * labelScale)
        .frame(maxWidth: isVerticalRail ? .infinity : nil, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(tabPillFillColor(isActive: tab.isActive))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            tabPillBorderColor(isActive: tab.isActive),
                            lineWidth: 0.75
                        )
                )
        )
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
        .offset(x: draggingWindowID == tab.windowID ? dragTranslation.width : 0)
        .opacity(draggingWindowID == tab.windowID ? 0.85 : 1.0)
        .zIndex(draggingWindowID == tab.windowID ? 10 : 0)
        .simultaneousGesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { value in
                    draggingWindowID = tab.windowID
                    dragTranslation = value.translation
                    onTabDragChanged?(
                        model.paneID,
                        tab.windowID,
                        NSEvent.mouseLocation,
                        NSEvent.modifierFlags.contains(.option)
                    )
                }
                .onEnded { value in
                    let translation = value.translation
                    draggingWindowID = nil
                    dragTranslation = .zero
                    onTabDragEnded?(
                        model.paneID,
                        tab.windowID,
                        index,
                        translation,
                        NSEvent.mouseLocation,
                        NSEvent.modifierFlags.contains(.option)
                    )
                }
        )
        .contextMenu {
            tabContextMenuItems(tab, index: index)
        }
    }

    @ViewBuilder
    private var emptyPaneLauncherStrip: some View {
        HStack(spacing: 4) {
            if let pending = model.launcherState.pendingLaunchBundleID {
                Label(
                    String(
                        format: L10n.string("overlay.preset_tab.launching_format", fallback: "Launching %@…"),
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
                Text(L10n.string("overlay.preset_tab.empty_pane", fallback: "Empty Pane"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TextField(L10n.string("overlay.preset_tab.search_apps", fallback: "Launch app…"), text: $launcherQuery)
                    .textFieldStyle(.plain)
                    .font(.caption2)
                    .frame(width: 82)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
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
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.09))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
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
            text = L10n.string("overlay.preset_tab.merge_tab", fallback: "Merge Tab")
            tone = .info
        case .optionSwap:
            text = L10n.string("overlay.preset_tab.option_swap", fallback: "Option Swap")
            tone = .warning
        case .splitPane:
            text = L10n.string("overlay.preset_tab.split_pane", fallback: "Split Pane")
            tone = .success
        case .splitRejectedLocked:
            text = L10n.string("overlay.preset_tab.structure_locked", fallback: "Structure Locked")
            tone = .error
        }
        return GlassStatusBadge(text, tone: tone, compact: true)
    }

    private var highlightBorderColor: Color {
        switch model.dropHighlight {
        case .mergeTab: return .accentColor
        case .optionSwap: return .orange
        case .splitPane: return .green
        case .splitRejectedLocked: return .red
        case .none: return .clear
        }
    }

    @MainActor
    private static var iconCache: [String: NSImage] = [:]

    @MainActor
    fileprivate static func appIcon(for bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let cached = iconCache[bundleID] {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let img = NSWorkspace.shared.icon(forFile: appURL.path)
        img.size = NSSize(width: 14, height: 14)
        iconCache[bundleID] = img
        return img
    }

    private static func shortAppName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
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
            sectionHeader(L10n.string("overlay.preset_tab.move_and_resize", fallback: "Move & Resize"))

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    snapTile(zone: .leftHalf, rects: [CGRect(x: 0.06, y: 0.08, width: 0.41, height: 0.84)])
                    snapTile(zone: .rightHalf, rects: [CGRect(x: 0.53, y: 0.08, width: 0.41, height: 0.84)])
                    snapTile(zone: .topHalf, rects: [CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.39)])
                    snapTile(zone: .bottomHalf, rects: [CGRect(x: 0.06, y: 0.53, width: 0.88, height: 0.39)])
                }
                HStack(spacing: 6) {
                    snapTile(zone: .leftTwoThirds, rects: [CGRect(x: 0.06, y: 0.08, width: 0.58, height: 0.84)])
                    snapTile(zone: .center, rects: [CGRect(x: 0.20, y: 0.16, width: 0.60, height: 0.68)])
                    snapTile(zone: .rightTwoThirds, rects: [CGRect(x: 0.36, y: 0.08, width: 0.58, height: 0.84)])
                }
            }

            Divider()

            sectionHeader(L10n.string("overlay.preset_tab.fill_and_arrange", fallback: "Fill & Arrange"))

            HStack(spacing: 6) {
                tileButton(
                    caption: L10n.string("overlay.preset_tab.fill", fallback: "Fill"),
                    rects: [CGRect(x: 0.06, y: 0.08, width: 0.88, height: 0.84)],
                    isEnabled: true
                ) {
                    onSelectSnapZone(model.paneID, .maximize)
                }

                tileButton(
                    caption: SnapZone.center.displayTitle,
                    rects: [CGRect(x: 0.20, y: 0.16, width: 0.60, height: 0.68)],
                    isEnabled: true
                ) {
                    onSelectSnapZone(model.paneID, .center)
                }

                tileButton(
                    caption: L10n.string("overlay.preset_tab.arrange_left_right", fallback: "Left & Right"),
                    rects: [
                        CGRect(x: 0.06, y: 0.08, width: 0.41, height: 0.84),
                        CGRect(x: 0.53, y: 0.08, width: 0.41, height: 0.84)
                    ],
                    isEnabled: canSplitPane
                ) {
                    onSplitPane(model.paneID, .horizontal)
                }

                tileButton(
                    caption: L10n.string("overlay.preset_tab.arrange_top_bottom", fallback: "Top & Bottom"),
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

            sectionHeader(L10n.string("overlay.preset_tab.full_screen", fallback: "Full Screen"))

            VStack(spacing: 3) {
                actionRow(
                    title: L10n.string("overlay.preset_tab.zoom_help", fallback: "Toggle pane zoom"),
                    systemImage: model.isZoomed
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right",
                    isEnabled: canZoomPane
                ) {
                    onToggleZoomPane(model.paneID)
                }

                actionRow(
                    title: L10n.string("overlay.preset_tab.enter_native_fullscreen", fallback: "Enter Full Screen"),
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
            helpText: zone.displayTitle,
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
    let caption: String?
    let helpText: String
    let normalizedRects: [CGRect]
    let isEnabled: Bool
    let action: @MainActor () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(isHovered ? 0.10 : 0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(
                                        isHovered ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.22),
                                        lineWidth: 0.9
                                    )
                            )
                        ForEach(Array(normalizedRects.enumerated()), id: \.offset) { _, norm in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(isHovered ? Color.accentColor : Color.primary.opacity(0.45))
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
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(isEnabled ? .primary : .tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(3)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.45)
        .help(helpText)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ZoomMenuActionRowButton: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: @MainActor () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isEnabled ? (isHovered ? Color.accentColor : Color.secondary) : Color.secondary.opacity(0.45))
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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered && isEnabled ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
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

private struct PaneTabPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class PresetPaneTabTeardownResources: @unchecked Sendable {
    private struct State {
        var panels: [PaneTabPanelBox] = []
        var zoomHoverOpenTask: Task<Void, Never>?
        var zoomHoverCloseTask: Task<Void, Never>?
        var fileDragHoverTask: Task<Void, Never>?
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

    func takeAll() -> (
        panels: [PaneTabPanelBox],
        openTask: Task<Void, Never>?,
        closeTask: Task<Void, Never>?,
        fileDragTask: Task<Void, Never>?
    ) {
        lock.withLock { current in
            let panels = current.panels
            let openTask = current.zoomHoverOpenTask
            let closeTask = current.zoomHoverCloseTask
            let fileDragTask = current.fileDragHoverTask
            current.panels.removeAll()
            current.zoomHoverOpenTask = nil
            current.zoomHoverCloseTask = nil
            current.fileDragHoverTask = nil
            return (panels, openTask, closeTask, fileDragTask)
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
    public private(set) var activeFileDragHoverTarget: (paneID: UUID, index: Int, windowID: WindowID)?
    public private(set) var dropHighlights: [UUID: PresetPaneDropHighlight] = [:]
    public private(set) var activeZoomMenuPaneID: UUID?
    public private(set) var zoomHoverMenuPanel: LiquidGlassPanel?

    public var isShowing: Bool {
        !activePanels.isEmpty || !emptyPlaceholderPanels.isEmpty || !autoHideHandlePanels.isEmpty
    }

    public var onSelectTab: (@MainActor (UUID, Int) -> Void)?
    public var onTearOffTab: (@MainActor (UUID, WindowID) -> Void)?
    public var onMergeDrop: (@MainActor (WindowID, UUID?, UUID) -> Void)?
    public var onOptionSwap: (@MainActor (UUID, UUID) -> Void)?
    public var onReorderTab: (@MainActor (UUID, WindowID, Int) -> Void)?
    public var onSplitPane: (@MainActor (UUID, BentoSplitAxisRecord) -> Void)?
    public var onRemovePane: (@MainActor (UUID) -> Void)?
    public var onLaunchAppInEmptyPane: (@MainActor (UUID, String) -> Void)?
    public var onToggleZoomPane: (@MainActor (UUID) -> Void)?
    public var onCloseWindow: (@MainActor (WindowID) -> Void)?
    public var onMinimizeWindow: (@MainActor (WindowID) -> Void)?
    public var onSelectSnapZone: (@MainActor (UUID, SnapZone) -> Void)?
    public var onToggleNativeFullscreen: (@MainActor (WindowID) -> Void)?
    public var onSelectPreset: (@MainActor (UUID) -> Void)?
    public var onSelectCanvasBounds: (@MainActor (UUID, PersistedRect) -> Void)?
    public var onContainerDragEnded: (@MainActor (UUID, CGSize) -> Void)?
    public var onQuitApp: (@MainActor (WindowID, Bool) -> Void)?
    public var onReflowAsGrid: (@MainActor () -> Void)?
    public var onRaiseFloats: (@MainActor () -> Void)?
    public var onWindowBehavior: (@MainActor (WindowID) -> Void)?
    public var onShowInStages: (@MainActor (WindowID) -> Void)?
    public var onRemoveFromCurrentStage: (@MainActor (WindowID) -> Void)?
    public var onTabDualDragChanged: (@MainActor (UUID, WindowID, CGPoint, Bool) -> Void)?
    public var onTabDualDragEnded: (@MainActor (UUID, WindowID, Int, CGSize, CGPoint, Bool) -> Void)?
    public var onTabDualDragCancel: (@MainActor () -> Void)?

    public var tabBarPlacement: PresetTabBarPlacement = .top
    public var tabBarDisplayMode: BentoTabBarDisplayMode = .iconAndTitle
    public var hideSingleWindowTabBar: Bool = false
    public var autoHideTabBar: Bool = false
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
    private var emptyPlaceholderHostingViews: [UUID: NSHostingView<EmptyPanePlaceholderView>] = [:]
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
    private var lastWindowSharedStageCounts: [WindowID: Int] = [:]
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
        let panels = taken.panels
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for boxed in panels {
                    boxed.panel.detachContentAndClose()
                }
                activePanels.removeAll()
                activeHostingViews.removeAll()
                emptyPlaceholderPanels.removeAll()
                emptyPlaceholderHostingViews.removeAll()
                autoHideHandlePanels.removeAll()
                zoomHoverMenuPanel = nil
                zoomHoverHostingView = nil
            }
        } else if !panels.isEmpty {
            Task { @MainActor in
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
        windowSharedStageCounts: [WindowID: Int] = [:],
        primaryDisplayHeight: CGFloat
    ) {
        self.primaryDisplayHeight = primaryDisplayHeight
        self.lastLayout = layout
        self.lastWindowTitles = windowTitles
        self.lastWindowBundleIDs = windowBundleIDs
        self.lastWindowSharedStageCounts = windowSharedStageCounts
        self.solvedPanesByID = Dictionary(uniqueKeysWithValues: layout.panes.map { ($0.id, $0) })
        paneFramesCGByID = Dictionary(uniqueKeysWithValues: layout.panes.map { ($0.id, $0.frame) })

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
            if hideSingleWindowTabBar && pane.runtime.windowIDs.count == 1 && dropHighlights[pane.id] == nil {
                return false
            }
            return true
        }

        var visibleBarPanes: [BentoSolvedPane] = []
        var handleOnlyPanes: [BentoSolvedPane] = []
        for pane in candidatePanes {
            if autoHideTabBar {
                let isRevealed = revealedAutoHidePaneID == pane.id
                    || pinnedOpenAutoHidePaneIDs.contains(pane.id)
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

        let targetPaneIDs = Set(visibleBarPanes.map(\.id))
        if let activeZoomMenuPaneID, !targetPaneIDs.contains(activeZoomMenuPaneID) {
            dismissZoomMenu()
        }
        for (paneID, panel) in activePanels where !targetPaneIDs.contains(paneID) {
            panel.detachContentAndClose()
            activePanels.removeValue(forKey: paneID)
            activeHostingViews.removeValue(forKey: paneID)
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
        }
        for pane in handleOnlyPanes {
            upsertAutoHideHandlePanel(for: pane)
        }

        for pane in visibleBarPanes {
            let cgStripFrame = Self.resolveStripFrame(
                for: pane,
                placement: tabBarPlacement,
                displayMode: tabBarDisplayMode,
                visualStyle: visualStyle
            )
            let appKitStripFrame = SafeAreaCalculator.toAppKitCoordinates(
                cgStripFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )

            let tabs = pane.runtime.windowIDs.map { windowID in
                PresetPaneTabItemModel(
                    windowID: windowID,
                    title: windowTitles[windowID]
                        ?? String(format: L10n.string("common.window_number", language: language), windowID.rawValue),
                    bundleIdentifier: windowBundleIDs[windowID],
                    isActive: windowID == pane.activeWindowID,
                    sharedStageCount: windowSharedStageCounts[windowID] ?? 1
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
                placement: tabBarPlacement,
                displayMode: tabBarDisplayMode,
                showEmptyPaneCloseButton: showEmptyPaneCloseButton,
                isAutoHideRevealed: autoHideTabBar,
                visualStyle: visualStyle,
                language: language,
                dropHighlight: dropHighlights[pane.id],
                availablePresets: availablePresets
            )
            upsertPanel(for: model)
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
        clearDropHighlights(except: nil)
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
        if pinned {
            pinnedOpenAutoHidePaneIDs.insert(paneID)
        } else {
            pinnedOpenAutoHidePaneIDs.remove(paneID)
        }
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
               placement: tabBarPlacement
           ) {
            return
        }

        var nextRevealed: UUID?
        for pane in solvedPanesByID.values {
            let inCorner = (abs(cgPt.x - pane.frame.minX) < 12 || abs(cgPt.x - pane.frame.maxX) < 12)
                && (abs(cgPt.y - pane.frame.minY) < 12 || abs(cgPt.y - pane.frame.maxY) < 12)
            if inCorner { continue }
            let handle = Self.autoHideHandleCGFrame(for: pane, placement: tabBarPlacement)
            let hoverBand = Self.autoHideHandleHitRect(for: handle, placement: tabBarPlacement)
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
                let headerReserve: CGFloat = min(52.0, innerHeight * 0.35)
                let usableHeight = max(0, innerHeight - headerReserve)
                guard usableHeight > 0 else { return [] }
                let slotStep: CGFloat = 33.0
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
            let labelScale = max(0.85, min(1.35, model.visualStyle.tabHeight / 28.0))
            let maxLabelWidth: CGFloat? = model.visualStyle.tabWidthStyle == .narrow ? 124.0 : nil
            let interChipSpacing: CGFloat = 4.0

            var cursorX = chipStartX
            var frames: [(index: Int, windowID: WindowID, frame: CGRect, isActive: Bool)] = []
            for (idx, tab) in model.tabs.enumerated() {
                guard cursorX < chipMaxX else { break }
                let estimatedWidth = estimatedHorizontalTabChipWidth(
                    for: tab,
                    labelScale: labelScale,
                    maxLabelWidth: maxLabelWidth
                )
                let clippedWidth = min(estimatedWidth, chipMaxX - cursorX)
                if clippedWidth >= 1.0 {
                    let rect = CGRect(
                        x: cursorX,
                        y: chipY,
                        width: clippedWidth,
                        height: chipHeight
                    )
                    frames.append((idx, tab.windowID, rect, tab.isActive))
                }
                cursorX += estimatedWidth + interChipSpacing
            }
            return frames
        }
    }

    private static func estimatedHorizontalTabChipWidth(
        for tab: PresetPaneTabItemModel,
        labelScale: CGFloat,
        maxLabelWidth: CGFloat?
    ) -> CGFloat {
        let fontSize = 11.0 * labelScale
        let fontWeight: NSFont.Weight = tab.isActive ? .semibold : .regular
        let font = NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
        let textWidth = ceil((tab.title as NSString).size(withAttributes: [.font: font]).width)
        let hasIcon = PresetPaneTabOverlayView.appIcon(for: tab.bundleIdentifier) != nil
        let iconAndSpacingWidth: CGFloat = hasIcon ? (13.0 * labelScale + 4.0) : 0.0
        var mainButtonWidth = iconAndSpacingWidth + textWidth
        if let maxLabelWidth {
            mainButtonWidth = min(mainButtonWidth, maxLabelWidth)
        }
        // Matches tabChip: 8pt horizontal padding on each side + 4pt HStack spacing + ~11pt detach icon
        return max(24.0, 16.0 + mainButtonWidth + 4.0 + 11.0)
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
        activeFileDragHoverTarget = nil
        fileDragHoverTask?.cancel()
        fileDragHoverTask = nil
        resources.setFileDragHoverTask(nil)
    }

    private func refreshLastLayoutIfNeeded() {
        guard let lastLayout else { return }
        show(
            layout: lastLayout,
            windowTitles: lastWindowTitles,
            windowBundleIDs: lastWindowBundleIDs,
            windowSharedStageCounts: lastWindowSharedStageCounts,
            primaryDisplayHeight: primaryDisplayHeight
        )
    }

    /// Sets or clears drag-drop visual feedback on a specific pane (mergeTab / optionSwap / splitRejectedLocked).
    public func setDropHighlight(_ highlight: PresetPaneDropHighlight?, forPane paneID: UUID) {
        if let highlight {
            dropHighlights[paneID] = highlight
        } else {
            dropHighlights.removeValue(forKey: paneID)
        }
        updateDropHighlightModels(highlight, forPane: paneID)
        if (autoHideTabBar || hideSingleWindowTabBar), solvedPanesByID[paneID] != nil {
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
                availablePresets: existing.availablePresets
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

    public func triggerMinimizeWindow(_ windowID: WindowID) {
        dismissZoomMenu()
        onMinimizeWindow?(windowID)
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
        let anchorFrame = resolvedZoomMenuFrame(for: model.appKitTabBarFrame, menuSize: menuSize)

        let panel: LiquidGlassPanel
        if let existing = zoomHoverMenuPanel {
            panel = existing
            panel.setFrame(anchorFrame, display: true)
        } else {
            let created = LiquidGlassPanel(
                contentRect: anchorFrame,
                cornerRadius: 12,
                glassStyle: .regular,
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

    public func handleTabDragChanged(
        sourcePaneID: UUID,
        windowID: WindowID,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        setAutoHidePinnedOpen(true, forPane: sourcePaneID)
        if let onTabDualDragChanged {
            onTabDualDragChanged(sourcePaneID, windowID, globalAppKitPoint, optionPressed)
            return
        }
        let cgPoint = cgPoint(fromAppKitPoint: globalAppKitPoint)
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
        setAutoHidePinnedOpen(false, forPane: sourcePaneID)
        clearAllDropHighlights()
        let cgPoint = cgPoint(fromAppKitPoint: globalAppKitPoint)
        let isInsideSourceStrip = activeModels[sourcePaneID]?.cgTabBarFrame.insetBy(dx: -8, dy: -8).contains(cgPoint) ?? false
        if isInsideSourceStrip, let tabs = activeModels[sourcePaneID]?.tabs, tabs.count > 1 {
            let delta = (tabBarPlacement == .left || tabBarPlacement == .right) ? translation.height : translation.width
            if abs(delta) >= 28 {
                let rawSteps = Int((delta / 72.0).rounded())
                let nonZeroSteps = rawSteps != 0 ? rawSteps : (delta > 0 ? 1 : -1)
                let targetIndex = min(max(0, sourceIndex + nonZeroSteps), tabs.count - 1)
                if targetIndex != sourceIndex {
                    onTabDualDragCancel?()
                    triggerReorderTab(paneID: sourcePaneID, windowID: windowID, toIndex: targetIndex)
                    return
                }
            }
        }
        if let onTabDualDragEnded {
            onTabDualDragEnded(sourcePaneID, windowID, sourceIndex, translation, globalAppKitPoint, optionPressed)
            return
        }
        guard let targetPaneID = paneID(containingCGPoint: cgPoint) else {
            triggerTearOffTab(paneID: sourcePaneID, windowID: windowID)
            return
        }
        if targetPaneID == sourcePaneID {
            let tabCount = activeModels[sourcePaneID]?.tabs.count ?? 0
            guard tabCount > 1, abs(translation.width) >= 28 else { return }
            let rawSteps = Int((translation.width / 72.0).rounded())
            let nonZeroSteps = rawSteps != 0 ? rawSteps : (translation.width > 0 ? 1 : -1)
            let targetIndex = min(max(0, sourceIndex + nonZeroSteps), tabCount - 1)
            if targetIndex != sourceIndex {
                triggerReorderTab(paneID: sourcePaneID, windowID: windowID, toIndex: targetIndex)
            }
        } else if optionPressed {
            triggerOptionSwap(sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)
        } else {
            triggerMergeDrop(windowID: windowID, fromPane: sourcePaneID, ontoPane: targetPaneID)
        }
    }

    public func dismiss() {
        isHoveringZoomButtonPaneID = nil
        revealedAutoHidePaneID = nil
        pinnedOpenAutoHidePaneIDs.removeAll()
        activeLauncherPopoverPaneIDs.removeAll()
        cancelFileDragHover()
        dismissZoomMenu()
        for panel in activePanels.values {
            panel.detachContentAndClose()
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
        dropHighlights.removeAll()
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

    private func resolvedZoomMenuFrame(for stripFrame: CGRect, menuSize: CGSize) -> CGRect {
        let anchorScreen = NSScreen.screens.first(where: { $0.frame.intersects(stripFrame) }) ?? NSScreen.main
        let visibleBounds = anchorScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        var x = stripFrame.minX + 6
        if x + menuSize.width > visibleBounds.maxX - 8 {
            x = max(visibleBounds.minX + 8, visibleBounds.maxX - menuSize.width - 8)
        }
        x = max(visibleBounds.minX + 8, x)

        var y = stripFrame.minY - menuSize.height - 4
        if y < visibleBounds.minY + 8 {
            y = min(visibleBounds.maxY - menuSize.height - 8, stripFrame.maxY + 4)
        }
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
        all.append(contentsOf: emptyPlaceholderPanels.values)
        all.append(contentsOf: autoHideHandlePanels.values)
        if let zoomHoverMenuPanel {
            all.append(zoomHoverMenuPanel)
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
            onTearOffTab: { [weak self] paneID, windowID in
                self?.triggerTearOffTab(paneID: paneID, windowID: windowID)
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
            onMinimizeWindow: { [weak self] windowID in
                self?.triggerMinimizeWindow(windowID)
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
            onContainerDragEnded: { [weak self] paneID, translation in
                self?.onContainerDragEnded?(paneID, translation)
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
            onLiveTabChipFramesChanged: { [weak self] paneID, frames in
                self?.updateLiveTabChipFrames(frames, forPane: paneID)
            }
        )
    }

    private func updateLiveTabChipFrames(_ frames: [WindowID: CGRect], forPane paneID: UUID) {
        guard let model = activeModels[paneID], !model.tabs.isEmpty else {
            liveTabChipSnapshotsByPaneID.removeValue(forKey: paneID)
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

    private func upsertPanel(for model: PresetPaneTabOverlayModel) {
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

        let tabView = makeTabOverlayView(for: model)
        let panel: LiquidGlassPanel
        if let existing = activePanels[model.paneID] {
            panel = existing
            panel.setFrame(model.appKitTabBarFrame, display: true)
            if let existingHostingView = activeHostingViews[model.paneID] {
                existingHostingView.rootView = tabView
                configureFileDragCallbacks(on: existingHostingView)
            } else {
                let hostingView = FirstMouseHostingView(rootView: tabView)
                hostingView.sizingOptions = []
                configureFileDragCallbacks(on: hostingView)
                panel.setGlassContent(hostingView)
                activeHostingViews[model.paneID] = hostingView
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: model.appKitTabBarFrame,
                cornerRadius: 10,
                glassStyle: .regular,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.ignoresMouseEvents = false
            created.level = .floating
            // Stay scoped to the current desktop Space; never leak onto native fullscreen Spaces or other Spaces.
            created.collectionBehavior = [.ignoresCycle, .transient]
            let hostingView = FirstMouseHostingView(rootView: tabView)
            hostingView.sizingOptions = []
            configureFileDragCallbacks(on: hostingView)
            created.setGlassContent(hostingView)
            activePanels[model.paneID] = created
            activeHostingViews[model.paneID] = hostingView
            panel = created
        }

        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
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
        if let existing = emptyPlaceholderPanels[model.paneID] {
            panel = existing
            panel.setFrame(model.appKitContentFrame, display: true)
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
            created.ignoresMouseEvents = false
            // Keep empty placeholders strictly above normal windows yet behind tab bars and auto-hide edge handles.
            created.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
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

    private func upsertAutoHideHandlePanel(for pane: BentoSolvedPane) {
        let handleCG = Self.autoHideHandleCGFrame(for: pane, placement: tabBarPlacement)
        guard handleCG.width >= 2, handleCG.height >= 2, max(handleCG.width, handleCG.height) >= 8 else {
            if let stale = autoHideHandlePanels.removeValue(forKey: pane.id) {
                stale.detachContentAndClose()
            }
            return
        }
        let handleAppKit = SafeAreaCalculator.toAppKitCoordinates(
            handleCG,
            primaryDisplayHeight: primaryDisplayHeight
        )
        let handleView = AutoHideEdgeHandleView(placement: tabBarPlacement)
        if let existing = autoHideHandlePanels[pane.id] {
            existing.setFrame(handleAppKit, display: true)
            if let hosting = existing.contentView as? NSHostingView<AutoHideEdgeHandleView> {
                hosting.rootView = handleView
            } else {
                let hosting = FirstMouseHostingView(rootView: handleView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
            return
        }
        let created = LiquidGlassPanel(
            contentRect: handleAppKit,
            cornerRadius: min(3, min(handleCG.width, handleCG.height) * 0.5),
            glassStyle: .regular,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        created.ignoresMouseEvents = true
        created.level = .floating
        created.collectionBehavior = [.ignoresCycle, .transient]
        let hosting = FirstMouseHostingView(rootView: handleView)
        hosting.sizingOptions = []
        created.setGlassContent(hosting)
        autoHideHandlePanels[pane.id] = created
        if orderPanelsOnScreen {
            created.orderFrontRegardless()
        }
    }
}
