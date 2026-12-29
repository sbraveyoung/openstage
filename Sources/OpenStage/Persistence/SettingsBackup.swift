import Foundation

// MARK: - Persistence DTOs for SettingsBackup (Zero non-Foundation dependencies)

public struct DisplayEdgeInsetsRecord: Codable, Sendable, Equatable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = max(0, top)
        self.left = max(0, left)
        self.bottom = max(0, bottom)
        self.right = max(0, right)
    }

    public static let zero = DisplayEdgeInsetsRecord()
}

public struct DisplaySpacingRuleRecord: Codable, Sendable, Equatable {
    public var outerInsets: DisplayEdgeInsetsRecord
    public var innerGap: Double

    public init(outerInsets: DisplayEdgeInsetsRecord = .zero, innerGap: Double = 0) {
        self.outerInsets = outerInsets
        self.innerGap = max(0, innerGap)
    }

    public static let zero = DisplaySpacingRuleRecord()
}

public struct ShortcutBindingRecord: Codable, Sendable, Equatable, Hashable {
    public var actionRawValue: String
    public var keyCode: UInt16?
    public var modifiersRawValue: UInt32?
    public var isEnabled: Bool

    public init(
        actionRawValue: String,
        keyCode: UInt16? = nil,
        modifiersRawValue: UInt32? = nil,
        isEnabled: Bool = true
    ) {
        self.actionRawValue = actionRawValue
        self.keyCode = keyCode
        self.modifiersRawValue = modifiersRawValue
        self.isEnabled = isEnabled
    }
}

public struct TrackpadGestureBindingRecord: Codable, Sendable, Equatable, Hashable {
    public var gestureRawValue: String
    public var actionRawValue: String
    public var isEnabled: Bool

    public init(
        gestureRawValue: String,
        actionRawValue: String,
        isEnabled: Bool = true
    ) {
        self.gestureRawValue = gestureRawValue
        self.actionRawValue = actionRawValue
        self.isEnabled = isEnabled
    }
}

public struct MouseButtonBindingRecord: Codable, Sendable, Equatable, Hashable {
    public var buttonNumber: Int
    public var modifiersRawValue: UInt32
    public var actionRawValue: String
    public var isEnabled: Bool

    public init(
        buttonNumber: Int,
        modifiersRawValue: UInt32 = 0,
        actionRawValue: String,
        isEnabled: Bool = true
    ) {
        self.buttonNumber = buttonNumber
        self.modifiersRawValue = modifiersRawValue
        self.actionRawValue = actionRawValue
        self.isEnabled = isEnabled
    }
}

public struct MenuBarDisplayConfigRecord: Codable, Sendable, Equatable, Hashable {
    public var orderedModules: [String]
    public var enabledModules: [String]
    public var stageIndexStyleRawValue: String

    public init(
        orderedModules: [String] = ["logo", "stageIndex", "windowCount", "stageName", "windowModes"],
        enabledModules: [String] = ["logo", "stageIndex"],
        stageIndexStyleRawValue: String = "currentOfTotal"
    ) {
        self.orderedModules = orderedModules
        self.enabledModules = enabledModules
        self.stageIndexStyleRawValue = stageIndexStyleRawValue
    }
}

public struct ShortcutPresetBackupRecord: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var superkeyEnabled: Bool
    public var superkeyPreset: String
    public var superkeyCustomModifiersRaw: UInt32
    public var superkeyTapFallbackActionRawValue: String?
    public var bindings: [ShortcutBindingRecord]
    public var gestureBindings: [TrackpadGestureBindingRecord]
    public var mouseBindings: [MouseButtonBindingRecord]?
    public var keyboardFlavorRawValue: String?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, superkeyEnabled, superkeyPreset
        case superkeyCustomModifiersRaw, superkeyTapFallbackActionRawValue
        case bindings, gestureBindings, mouseBindings, keyboardFlavorRawValue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.superkeyEnabled = try c.decode(Bool.self, forKey: .superkeyEnabled)
        self.superkeyPreset = try c.decode(String.self, forKey: .superkeyPreset)
        self.superkeyCustomModifiersRaw = try c.decode(UInt32.self, forKey: .superkeyCustomModifiersRaw)
        self.superkeyTapFallbackActionRawValue = try c.decodeIfPresent(String.self, forKey: .superkeyTapFallbackActionRawValue)
        self.bindings = try c.decode([ShortcutBindingRecord].self, forKey: .bindings)
        self.gestureBindings = try c.decode([TrackpadGestureBindingRecord].self, forKey: .gestureBindings)
        self.mouseBindings = try c.decodeIfPresent([MouseButtonBindingRecord].self, forKey: .mouseBindings)
        self.keyboardFlavorRawValue = try c.decodeIfPresent(String.self, forKey: .keyboardFlavorRawValue)
    }

    public init(
        schemaVersion: Int = 1,
        id: String,
        name: String,
        superkeyEnabled: Bool = true,
        superkeyPreset: String = "controlOption",
        superkeyCustomModifiersRaw: UInt32 = 0,
        superkeyTapFallbackActionRawValue: String? = nil,
        bindings: [ShortcutBindingRecord] = [],
        gestureBindings: [TrackpadGestureBindingRecord] = [],
        mouseBindings: [MouseButtonBindingRecord]? = nil,
        keyboardFlavorRawValue: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.superkeyEnabled = superkeyEnabled
        self.superkeyPreset = superkeyPreset
        self.superkeyCustomModifiersRaw = superkeyCustomModifiersRaw
        self.superkeyTapFallbackActionRawValue = superkeyTapFallbackActionRawValue
        self.bindings = bindings
        self.gestureBindings = gestureBindings
        self.mouseBindings = mouseBindings
        self.keyboardFlavorRawValue = keyboardFlavorRawValue
    }
}

public struct StagesBarConfigRecord: Codable, Sendable, Equatable {
    public var edgeRawValue: String
    public var hotEdgeThickness: Double
    public var autoShowDwellMs: Int
    public var autoHideDelayMs: Int
    public var panelWidth: Double
    public var panelHeightRatio: Double
    public var margin: Double
    public var isAutoHideEnabled: Bool

    public init(
        edgeRawValue: String = "left",
        hotEdgeThickness: Double = 6,
        autoShowDwellMs: Int = 180,
        autoHideDelayMs: Int = 450,
        panelWidth: Double = 228,
        panelHeightRatio: Double = 0.78,
        margin: Double = 12,
        isAutoHideEnabled: Bool = true
    ) {
        self.edgeRawValue = edgeRawValue
        self.hotEdgeThickness = max(1, hotEdgeThickness)
        self.autoShowDwellMs = max(0, autoShowDwellMs)
        self.autoHideDelayMs = max(0, autoHideDelayMs)
        self.panelWidth = max(140, panelWidth)
        self.panelHeightRatio = min(max(0.25, panelHeightRatio), 0.96)
        self.margin = max(0, margin)
        self.isAutoHideEnabled = isAutoHideEnabled
    }
}

public struct SwitcherConfigRecord: Codable, Sendable, Equatable {
    public var layoutModeRawValue: String
    public var groupingModeRawValue: String
    public var sortOrderRawValue: String
    public var gridColumns: Int
    public var scopeRawValue: String
    public var enableLiveThumbnails: Bool
    public var interceptSystemSwitcherHotKeys: Bool
    public var includeMinimizedWindows: Bool
    public var currentDisplayOnly: Bool
    public var visibleSpacesOnly: Bool
    public var backgroundTint: Double
    public var keepOpenAfterRelease: Bool

    private enum CodingKeys: String, CodingKey {
        case layoutModeRawValue
        case groupingModeRawValue
        case sortOrderRawValue
        case gridColumns
        case scopeRawValue
        case enableLiveThumbnails
        case interceptSystemSwitcherHotKeys
        case includeMinimizedWindows
        case currentDisplayOnly
        case visibleSpacesOnly
        case backgroundTint
        case keepOpenAfterRelease
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            layoutModeRawValue: try c.decodeIfPresent(String.self, forKey: .layoutModeRawValue) ?? "grid",
            groupingModeRawValue: try c.decodeIfPresent(String.self, forKey: .groupingModeRawValue) ?? "byStage",
            sortOrderRawValue: try c.decodeIfPresent(String.self, forKey: .sortOrderRawValue) ?? "mru",
            gridColumns: try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? 4,
            scopeRawValue: try c.decodeIfPresent(String.self, forKey: .scopeRawValue) ?? "allWindows",
            enableLiveThumbnails: try c.decodeIfPresent(Bool.self, forKey: .enableLiveThumbnails) ?? true,
            interceptSystemSwitcherHotKeys: try c.decodeIfPresent(Bool.self, forKey: .interceptSystemSwitcherHotKeys) ?? true,
            includeMinimizedWindows: try c.decodeIfPresent(Bool.self, forKey: .includeMinimizedWindows) ?? true,
            currentDisplayOnly: try c.decodeIfPresent(Bool.self, forKey: .currentDisplayOnly) ?? false,
            visibleSpacesOnly: try c.decodeIfPresent(Bool.self, forKey: .visibleSpacesOnly) ?? false,
            backgroundTint: try c.decodeIfPresent(Double.self, forKey: .backgroundTint) ?? 0.45,
            keepOpenAfterRelease: try c.decodeIfPresent(Bool.self, forKey: .keepOpenAfterRelease) ?? false
        )
    }

    public init(
        layoutModeRawValue: String = "grid",
        groupingModeRawValue: String = "byStage",
        sortOrderRawValue: String = "mru",
        gridColumns: Int = 4,
        scopeRawValue: String = "allWindows",
        enableLiveThumbnails: Bool = true,
        interceptSystemSwitcherHotKeys: Bool = true,
        includeMinimizedWindows: Bool = true,
        currentDisplayOnly: Bool = false,
        visibleSpacesOnly: Bool = false,
        backgroundTint: Double = 0.45,
        keepOpenAfterRelease: Bool = false
    ) {
        self.layoutModeRawValue = layoutModeRawValue
        self.groupingModeRawValue = groupingModeRawValue
        self.sortOrderRawValue = sortOrderRawValue
        self.gridColumns = max(1, gridColumns)
        self.scopeRawValue = scopeRawValue
        self.enableLiveThumbnails = enableLiveThumbnails
        self.interceptSystemSwitcherHotKeys = interceptSystemSwitcherHotKeys
        self.includeMinimizedWindows = includeMinimizedWindows
        self.currentDisplayOnly = currentDisplayOnly
        self.visibleSpacesOnly = visibleSpacesOnly
        self.backgroundTint = backgroundTint.isFinite ? min(max(0.0, backgroundTint), 1.0) : 0.45
        self.keepOpenAfterRelease = keepOpenAfterRelease
    }
}

public struct TilingConfigRecord: Codable, Sendable, Equatable {
    public var resizeDelta: Double
    public var minLeafSize: Double
    public var dividerThickness: Double
    public var autoBSPEnabled: Bool
    public var preferFocusedLeaf: Bool
    public var dragToSnapEnabled: Bool
    public var dragToTileEnabled: Bool
    public var snapGap: Double
    public var bentoTabBarHeight: Double
    public var bentoReserveTabBarSpace: Bool
    public var ghostFramePreviewEnabled: Bool
    public var bentoSplitDropZoneFraction: Double
    public var bentoSwapDropZoneEnabled: Bool
    public var bentoKeepEmptyPaneOnLastClose: Bool
    public var bentoShowEmptyPaneCloseButton: Bool
    public var bentoAppearanceStyleRaw: String
    public var bentoPanePadding: Double
    public var bentoTabBarPadding: Double
    public var bentoPaneOpacity: Double
    public var bentoTabBarOpacity: Double
    public var bentoTabBarWidth: Double
    public var bentoIconRailWidth: Double
    public var bentoTabBarDisplayModeRaw: String
    public var bentoTabBarPlacementRaw: String
    public var bentoAutoHideTabBar: Bool
    public var bentoHideSingleWindowTabBar: Bool
    public var bentoSinglePaneVerticalTabs: Bool
    public var bentoTabWidthStyleRaw: String
    public var bentoTabTintModeRaw: String
    public var bentoActiveTabTextColorRaw: String
    public var bentoInactiveTabTextColorRaw: String
    public var tabStackNewWindowPlacementRaw: String
    public var tabStackAdjacentDirectionRaw: String
    public var nativeStackEnabled: Bool
    public var nativeStackModifierRaw: String
    public var nativeStackHoverEnabled: Bool
    public var nativeStackHoverDelay: Double

    private enum CodingKeys: String, CodingKey {
        case resizeDelta, minLeafSize, dividerThickness, autoBSPEnabled, preferFocusedLeaf
        case dragToSnapEnabled, dragToTileEnabled, snapGap, bentoTabBarHeight, bentoReserveTabBarSpace
        case ghostFramePreviewEnabled, bentoSplitDropZoneFraction, bentoSwapDropZoneEnabled
        case bentoKeepEmptyPaneOnLastClose, bentoShowEmptyPaneCloseButton
        case bentoAppearanceStyleRaw, bentoPanePadding, bentoTabBarPadding
        case bentoPaneOpacity, bentoTabBarOpacity, bentoTabBarWidth, bentoIconRailWidth
        case bentoTabBarDisplayModeRaw, bentoTabBarPlacementRaw, bentoAutoHideTabBar, bentoHideSingleWindowTabBar
        case bentoSinglePaneVerticalTabs
        case bentoTabWidthStyleRaw, bentoTabTintModeRaw
        case bentoActiveTabTextColorRaw, bentoInactiveTabTextColorRaw
        case tabStackNewWindowPlacementRaw, tabStackAdjacentDirectionRaw
        case nativeStackEnabled, nativeStackModifierRaw, nativeStackHoverEnabled, nativeStackHoverDelay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let resizeDelta = try c.decodeIfPresent(Double.self, forKey: .resizeDelta) ?? 0.05
        let minLeafSize = try c.decodeIfPresent(Double.self, forKey: .minLeafSize) ?? 120
        let dividerThickness = try c.decodeIfPresent(Double.self, forKey: .dividerThickness) ?? 10
        let autoBSPEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoBSPEnabled) ?? false
        let preferFocusedLeaf = try c.decodeIfPresent(Bool.self, forKey: .preferFocusedLeaf) ?? false
        let dragToSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .dragToSnapEnabled) ?? true
        let dragToTileEnabled = try c.decodeIfPresent(Bool.self, forKey: .dragToTileEnabled) ?? true
        let snapGap = try c.decodeIfPresent(Double.self, forKey: .snapGap) ?? 0
        let bentoTabBarHeight = try c.decodeIfPresent(Double.self, forKey: .bentoTabBarHeight) ?? 28
        let bentoReserveTabBarSpace = try c.decodeIfPresent(Bool.self, forKey: .bentoReserveTabBarSpace) ?? true
        let ghostFramePreviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .ghostFramePreviewEnabled) ?? true
        let bentoSplitDropZoneFraction = try c.decodeIfPresent(Double.self, forKey: .bentoSplitDropZoneFraction) ?? 0.22
        let bentoSwapDropZoneEnabled = try c.decodeIfPresent(Bool.self, forKey: .bentoSwapDropZoneEnabled) ?? true
        let bentoKeepEmptyPaneOnLastClose = try c.decodeIfPresent(Bool.self, forKey: .bentoKeepEmptyPaneOnLastClose) ?? true
        let bentoShowEmptyPaneCloseButton = try c.decodeIfPresent(Bool.self, forKey: .bentoShowEmptyPaneCloseButton) ?? true
        let bentoAppearanceStyleRaw = try c.decodeIfPresent(String.self, forKey: .bentoAppearanceStyleRaw) ?? "compact"
        let bentoPanePadding = try c.decodeIfPresent(Double.self, forKey: .bentoPanePadding) ?? 0
        let bentoTabBarPadding = try c.decodeIfPresent(Double.self, forKey: .bentoTabBarPadding) ?? 0
        let bentoPaneOpacity = try c.decodeIfPresent(Double.self, forKey: .bentoPaneOpacity) ?? 1.0
        let bentoTabBarOpacity = try c.decodeIfPresent(Double.self, forKey: .bentoTabBarOpacity) ?? 0.85
        let bentoTabBarWidth = try c.decodeIfPresent(Double.self, forKey: .bentoTabBarWidth) ?? 180
        let bentoIconRailWidth = try c.decodeIfPresent(Double.self, forKey: .bentoIconRailWidth) ?? 40
        let bentoTabBarDisplayModeRaw = try c.decodeIfPresent(String.self, forKey: .bentoTabBarDisplayModeRaw) ?? "iconAndTitle"
        let bentoTabBarPlacementRaw = try c.decodeIfPresent(String.self, forKey: .bentoTabBarPlacementRaw) ?? "top"
        let bentoAutoHideTabBar = try c.decodeIfPresent(Bool.self, forKey: .bentoAutoHideTabBar) ?? false
        let bentoHideSingleWindowTabBar = try c.decodeIfPresent(Bool.self, forKey: .bentoHideSingleWindowTabBar) ?? false
        let bentoSinglePaneVerticalTabs = try c.decodeIfPresent(Bool.self, forKey: .bentoSinglePaneVerticalTabs) ?? false
        let bentoTabWidthStyleRaw = try c.decodeIfPresent(String.self, forKey: .bentoTabWidthStyleRaw) ?? "wide"
        let bentoTabTintModeRaw = try c.decodeIfPresent(String.self, forKey: .bentoTabTintModeRaw) ?? "accent"
        let bentoActiveTabTextColorRaw = try c.decodeIfPresent(String.self, forKey: .bentoActiveTabTextColorRaw) ?? "primary"
        let bentoInactiveTabTextColorRaw = try c.decodeIfPresent(String.self, forKey: .bentoInactiveTabTextColorRaw) ?? "secondary"
        let tabStackNewWindowPlacementRaw = try c.decodeIfPresent(String.self, forKey: .tabStackNewWindowPlacementRaw) ?? "automatic"
        let tabStackAdjacentDirectionRaw = try c.decodeIfPresent(String.self, forKey: .tabStackAdjacentDirectionRaw) ?? "right"
        let nativeStackEnabled = try c.decodeIfPresent(Bool.self, forKey: .nativeStackEnabled) ?? false
        let nativeStackModifierRaw = try c.decodeIfPresent(String.self, forKey: .nativeStackModifierRaw) ?? "option"
        let nativeStackHoverEnabled = try c.decodeIfPresent(Bool.self, forKey: .nativeStackHoverEnabled) ?? false
        let nativeStackHoverDelay = try c.decodeIfPresent(Double.self, forKey: .nativeStackHoverDelay) ?? 0.8

        self.init(
            resizeDelta: resizeDelta,
            minLeafSize: minLeafSize,
            dividerThickness: dividerThickness,
            autoBSPEnabled: autoBSPEnabled,
            preferFocusedLeaf: preferFocusedLeaf,
            dragToSnapEnabled: dragToSnapEnabled,
            dragToTileEnabled: dragToTileEnabled,
            snapGap: snapGap,
            bentoTabBarHeight: bentoTabBarHeight,
            bentoReserveTabBarSpace: bentoReserveTabBarSpace,
            ghostFramePreviewEnabled: ghostFramePreviewEnabled,
            bentoSplitDropZoneFraction: bentoSplitDropZoneFraction,
            bentoSwapDropZoneEnabled: bentoSwapDropZoneEnabled,
            bentoKeepEmptyPaneOnLastClose: bentoKeepEmptyPaneOnLastClose,
            bentoShowEmptyPaneCloseButton: bentoShowEmptyPaneCloseButton,
            bentoAppearanceStyleRaw: bentoAppearanceStyleRaw,
            bentoPanePadding: bentoPanePadding,
            bentoTabBarPadding: bentoTabBarPadding,
            bentoPaneOpacity: bentoPaneOpacity,
            bentoTabBarOpacity: bentoTabBarOpacity,
            bentoTabBarWidth: bentoTabBarWidth,
            bentoIconRailWidth: bentoIconRailWidth,
            bentoTabBarDisplayModeRaw: bentoTabBarDisplayModeRaw,
            bentoTabBarPlacementRaw: bentoTabBarPlacementRaw,
            bentoAutoHideTabBar: bentoAutoHideTabBar,
            bentoHideSingleWindowTabBar: bentoHideSingleWindowTabBar,
            bentoSinglePaneVerticalTabs: bentoSinglePaneVerticalTabs,
            bentoTabWidthStyleRaw: bentoTabWidthStyleRaw,
            bentoTabTintModeRaw: bentoTabTintModeRaw,
            bentoActiveTabTextColorRaw: bentoActiveTabTextColorRaw,
            bentoInactiveTabTextColorRaw: bentoInactiveTabTextColorRaw,
            tabStackNewWindowPlacementRaw: tabStackNewWindowPlacementRaw,
            tabStackAdjacentDirectionRaw: tabStackAdjacentDirectionRaw,
            nativeStackEnabled: nativeStackEnabled,
            nativeStackModifierRaw: nativeStackModifierRaw,
            nativeStackHoverEnabled: nativeStackHoverEnabled,
            nativeStackHoverDelay: nativeStackHoverDelay
        )
    }

    public init(
        resizeDelta: Double = 0.05,
        minLeafSize: Double = 120,
        dividerThickness: Double = 10,
        autoBSPEnabled: Bool = false,
        preferFocusedLeaf: Bool = false,
        dragToSnapEnabled: Bool = true,
        dragToTileEnabled: Bool = true,
        snapGap: Double = 0,
        bentoTabBarHeight: Double = 28,
        bentoReserveTabBarSpace: Bool = true,
        ghostFramePreviewEnabled: Bool = true,
        bentoSplitDropZoneFraction: Double = 0.22,
        bentoSwapDropZoneEnabled: Bool = true,
        bentoKeepEmptyPaneOnLastClose: Bool = true,
        bentoShowEmptyPaneCloseButton: Bool = true,
        bentoAppearanceStyleRaw: String = "compact",
        bentoPanePadding: Double = 0,
        bentoTabBarPadding: Double = 0,
        bentoPaneOpacity: Double = 1.0,
        bentoTabBarOpacity: Double = 0.85,
        bentoTabBarWidth: Double = 180,
        bentoIconRailWidth: Double = 40,
        bentoTabBarDisplayModeRaw: String = "iconAndTitle",
        bentoTabBarPlacementRaw: String = "top",
        bentoAutoHideTabBar: Bool = false,
        bentoHideSingleWindowTabBar: Bool = false,
        bentoSinglePaneVerticalTabs: Bool = false,
        bentoTabWidthStyleRaw: String = "wide",
        bentoTabTintModeRaw: String = "accent",
        bentoActiveTabTextColorRaw: String = "primary",
        bentoInactiveTabTextColorRaw: String = "secondary",
        tabStackNewWindowPlacementRaw: String = "automatic",
        tabStackAdjacentDirectionRaw: String = "right",
        nativeStackEnabled: Bool = false,
        nativeStackModifierRaw: String = "option",
        nativeStackHoverEnabled: Bool = false,
        nativeStackHoverDelay: Double = 0.8
    ) {
        self.resizeDelta = resizeDelta.isFinite ? min(max(0.01, resizeDelta), 0.25) : 0.05
        self.minLeafSize = minLeafSize.isFinite ? max(0, minLeafSize) : 120
        self.dividerThickness = dividerThickness.isFinite ? max(4, dividerThickness) : 10
        self.autoBSPEnabled = autoBSPEnabled
        self.preferFocusedLeaf = preferFocusedLeaf
        self.dragToSnapEnabled = dragToSnapEnabled
        self.dragToTileEnabled = dragToTileEnabled
        self.snapGap = snapGap.isFinite ? max(0, snapGap) : 0
        self.bentoTabBarHeight = bentoTabBarHeight.isFinite ? max(18, bentoTabBarHeight) : 28
        self.bentoReserveTabBarSpace = bentoReserveTabBarSpace
        self.ghostFramePreviewEnabled = ghostFramePreviewEnabled
        self.bentoSplitDropZoneFraction = bentoSplitDropZoneFraction.isFinite ? min(max(0.0, bentoSplitDropZoneFraction), 0.40) : 0.22
        self.bentoSwapDropZoneEnabled = bentoSwapDropZoneEnabled
        self.bentoKeepEmptyPaneOnLastClose = bentoKeepEmptyPaneOnLastClose
        self.bentoShowEmptyPaneCloseButton = bentoShowEmptyPaneCloseButton
        self.bentoAppearanceStyleRaw = bentoAppearanceStyleRaw
        self.bentoPanePadding = bentoPanePadding.isFinite ? max(0, bentoPanePadding) : 0
        self.bentoTabBarPadding = bentoTabBarPadding.isFinite ? max(0, bentoTabBarPadding) : 0
        self.bentoPaneOpacity = bentoPaneOpacity.isFinite ? min(max(0.1, bentoPaneOpacity), 1.0) : 1.0
        self.bentoTabBarOpacity = bentoTabBarOpacity.isFinite ? min(max(0.1, bentoTabBarOpacity), 1.0) : 0.85
        self.bentoTabBarWidth = bentoTabBarWidth.isFinite ? min(max(140, bentoTabBarWidth), 320) : 180
        self.bentoIconRailWidth = bentoIconRailWidth.isFinite ? min(max(32, bentoIconRailWidth), 48) : 40
        self.bentoTabBarDisplayModeRaw = bentoTabBarDisplayModeRaw
        self.bentoTabBarPlacementRaw = bentoTabBarPlacementRaw
        self.bentoAutoHideTabBar = bentoAutoHideTabBar
        self.bentoHideSingleWindowTabBar = bentoHideSingleWindowTabBar
        self.bentoSinglePaneVerticalTabs = bentoSinglePaneVerticalTabs
        self.bentoTabWidthStyleRaw = bentoTabWidthStyleRaw
        self.bentoTabTintModeRaw = bentoTabTintModeRaw
        self.bentoActiveTabTextColorRaw = bentoActiveTabTextColorRaw
        self.bentoInactiveTabTextColorRaw = bentoInactiveTabTextColorRaw
        self.tabStackNewWindowPlacementRaw = tabStackNewWindowPlacementRaw
        self.tabStackAdjacentDirectionRaw = tabStackAdjacentDirectionRaw
        self.nativeStackEnabled = nativeStackEnabled
        self.nativeStackModifierRaw = nativeStackModifierRaw
        self.nativeStackHoverEnabled = nativeStackHoverEnabled
        self.nativeStackHoverDelay = nativeStackHoverDelay.isFinite ? min(max(0.3, nativeStackHoverDelay), 3.0) : 0.8
    }
}

public struct SpringConfigRecord: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var stiffness: Double
    public var dampingRatio: Double
    public var convergenceThreshold: Double

    public init(
        enabled: Bool = true,
        stiffness: Double = 320.0,
        dampingRatio: Double = 0.88,
        convergenceThreshold: Double = 0.75
    ) {
        self.enabled = enabled
        self.stiffness = max(10.0, stiffness)
        self.dampingRatio = max(0.1, dampingRatio)
        self.convergenceThreshold = max(0.1, convergenceThreshold)
    }
}

public struct WorkspaceRestoreConfigRecord: Codable, Sendable, Equatable {
    public var restoreBrowserTabs: Bool
    public var launchMissingApps: Bool
    public var defaultMissingDisplayPolicy: MissingDisplayPolicy

    public init(
        restoreBrowserTabs: Bool = true,
        launchMissingApps: Bool = true,
        defaultMissingDisplayPolicy: MissingDisplayPolicy = .moveToPrimary
    ) {
        self.restoreBrowserTabs = restoreBrowserTabs
        self.launchMissingApps = launchMissingApps
        self.defaultMissingDisplayPolicy = defaultMissingDisplayPolicy
    }
}

public struct AIPrivacyConfigRecord: Codable, Sendable, Equatable {
    public var redactWindowTitles: Bool
    public var maxWindows: Int
    public var maxTitleLength: Int
    public var includeMinimizedWindows: Bool
    public var excludeHiddenWindows: Bool
    public var onlyActiveStage: Bool

    private enum CodingKeys: String, CodingKey {
        case redactWindowTitles
        case maxWindows
        case maxTitleLength
        case includeMinimizedWindows
        case excludeHiddenWindows
        case onlyActiveStage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.redactWindowTitles = try container.decode(Bool.self, forKey: .redactWindowTitles)
        self.maxWindows = try container.decode(Int.self, forKey: .maxWindows)
        self.maxTitleLength = try container.decode(Int.self, forKey: .maxTitleLength)
        self.includeMinimizedWindows = try container.decode(Bool.self, forKey: .includeMinimizedWindows)
        self.excludeHiddenWindows = try container.decodeIfPresent(Bool.self, forKey: .excludeHiddenWindows) ?? false
        self.onlyActiveStage = try container.decodeIfPresent(Bool.self, forKey: .onlyActiveStage) ?? false
    }

    public init(
        redactWindowTitles: Bool = false,
        maxWindows: Int = 80,
        maxTitleLength: Int = 120,
        includeMinimizedWindows: Bool = true,
        excludeHiddenWindows: Bool = false,
        onlyActiveStage: Bool = false
    ) {
        self.redactWindowTitles = redactWindowTitles
        self.maxWindows = max(1, maxWindows)
        self.maxTitleLength = max(8, maxTitleLength)
        self.includeMinimizedWindows = includeMinimizedWindows
        self.excludeHiddenWindows = excludeHiddenWindows
        self.onlyActiveStage = onlyActiveStage
    }
}

public struct GeneralPreferencesRecord: Codable, Sendable, Equatable {
    public var defaultWindowMode: DefaultWindowMode
    public var launchAtLogin: Bool
    public var languageOverride: String?
    public var showMenuBarIcon: Bool
    public var autoCheckUpdates: Bool
    public var trackpadGesturesEnabled: Bool
    public var stagesBarConfig: StagesBarConfigRecord
    public var switcherConfig: SwitcherConfigRecord
    public var tilingConfig: TilingConfigRecord
    public var springConfig: SpringConfigRecord
    public var workspaceRestoreConfig: WorkspaceRestoreConfigRecord
    public var aiPrivacyConfig: AIPrivacyConfigRecord
    public var displayModeOverrides: [String: DefaultWindowMode]
    public var sharedStageBundleIDs: [String]

    public init(
        defaultWindowMode: DefaultWindowMode = .native,
        launchAtLogin: Bool = false,
        languageOverride: String? = nil,
        showMenuBarIcon: Bool = true,
        autoCheckUpdates: Bool = true,
        trackpadGesturesEnabled: Bool = true,
        stagesBarConfig: StagesBarConfigRecord = StagesBarConfigRecord(),
        switcherConfig: SwitcherConfigRecord = SwitcherConfigRecord(),
        tilingConfig: TilingConfigRecord = TilingConfigRecord(),
        springConfig: SpringConfigRecord = SpringConfigRecord(),
        workspaceRestoreConfig: WorkspaceRestoreConfigRecord = WorkspaceRestoreConfigRecord(),
        aiPrivacyConfig: AIPrivacyConfigRecord = AIPrivacyConfigRecord(),
        displayModeOverrides: [String: DefaultWindowMode] = [:],
        sharedStageBundleIDs: [String] = []
    ) {
        self.defaultWindowMode = defaultWindowMode
        self.launchAtLogin = launchAtLogin
        self.languageOverride = languageOverride
        self.showMenuBarIcon = showMenuBarIcon
        self.autoCheckUpdates = autoCheckUpdates
        self.trackpadGesturesEnabled = trackpadGesturesEnabled
        self.stagesBarConfig = stagesBarConfig
        self.switcherConfig = switcherConfig
        self.tilingConfig = tilingConfig
        self.springConfig = springConfig
        self.workspaceRestoreConfig = workspaceRestoreConfig
        self.aiPrivacyConfig = aiPrivacyConfig
        self.displayModeOverrides = displayModeOverrides
        self.sharedStageBundleIDs = sharedStageBundleIDs
    }
}

public struct AppRoutingRuleExtraRecord: Codable, Sendable, Equatable {
    public var ruleID: UUID
    public var priority: Int
    public var role: String?
    public var subrole: String?

    public init(
        ruleID: UUID,
        priority: Int = 0,
        role: String? = nil,
        subrole: String? = nil
    ) {
        self.ruleID = ruleID
        self.priority = priority
        self.role = role
        self.subrole = subrole
    }
}

// MARK: - SettingsBackupDocument

/// Schema-versioned configuration export/import envelope (`SettingsBackupDocument`).
/// Strictly excludes Keychain secrets (BYOAI API keys) and ephemeral runtime journals/locks.
public struct SettingsBackupDocument: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var generalPreferences: GeneralPreferencesRecord
    public var monitorNicknames: [String: String]
    public var displaySpacingDefault: DisplaySpacingRuleRecord
    public var displaySpacingOverrides: [String: DisplaySpacingRuleRecord]
    public var shortcutPresetID: String
    public var shortcutBindings: [ShortcutBindingRecord]
    public var gestureBindings: [TrackpadGestureBindingRecord]
    public var superkeyPreset: String
    public var superkeyCustomModifiersRaw: UInt32
    public var superkeyEnabled: Bool
    public var superkeyTapFallbackActionRawValue: String?
    public var customShortcutPresets: [ShortcutPresetBackupRecord]
    public var tabbedPresets: TabbedPresetStoreRecord?
    public var snapWheelConfig: SnapWheelConfigRecord?
    public var appRoutingRules: AppRoutingRulesRecord?
    public var appRoutingRuleExtras: [AppRoutingRuleExtraRecord]?
    public var userActions: UserActionsRecord?
    public var aiPrompts: AIPromptsRecord?
    public var savedSetups: [SavedSetupRecord]
    public var mouseBindings: [MouseButtonBindingRecord]?
    public var shortcutKeyboardFlavorRawValue: String?
    public var menuBarConfig: MenuBarDisplayConfigRecord?
    public var aiEndpointRegionRawValue: String?
    public var updateChannelRawValue: String?
    public var skippedUpdateIdentifier: String?
    public var presetApplyTargetModeRawValue: String?
    public var dailyRhythmConfig: DailyRhythmConfigurationRecord?
    public var remoteWindowControlConfig: RemoteWindowControlConfigRecord?
    public var displayControlConfig: DisplayControlConfigurationRecord?
    public var focusIntelligenceConfig: FocusIntelligenceConfigurationRecord?
    public var ritualPacks: RitualPackLibraryRecord?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, appVersion, generalPreferences
        case monitorNicknames, displaySpacingDefault, displaySpacingOverrides
        case shortcutPresetID, shortcutBindings, gestureBindings
        case superkeyPreset, superkeyCustomModifiersRaw, superkeyEnabled, superkeyTapFallbackActionRawValue
        case customShortcutPresets, tabbedPresets, snapWheelConfig
        case appRoutingRules, appRoutingRuleExtras, userActions, aiPrompts, savedSetups
        case mouseBindings, shortcutKeyboardFlavorRawValue, menuBarConfig, aiEndpointRegionRawValue
        case updateChannelRawValue, skippedUpdateIdentifier, presetApplyTargetModeRawValue
        case dailyRhythmConfig, remoteWindowControlConfig, displayControlConfig, focusIntelligenceConfig
        case ritualPacks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        self.appVersion = try c.decode(String.self, forKey: .appVersion)
        self.generalPreferences = try c.decode(GeneralPreferencesRecord.self, forKey: .generalPreferences)
        self.monitorNicknames = try c.decode([String: String].self, forKey: .monitorNicknames)
        self.displaySpacingDefault = try c.decode(DisplaySpacingRuleRecord.self, forKey: .displaySpacingDefault)
        self.displaySpacingOverrides = try c.decode([String: DisplaySpacingRuleRecord].self, forKey: .displaySpacingOverrides)
        self.shortcutPresetID = try c.decode(String.self, forKey: .shortcutPresetID)
        self.shortcutBindings = try c.decode([ShortcutBindingRecord].self, forKey: .shortcutBindings)
        self.gestureBindings = try c.decode([TrackpadGestureBindingRecord].self, forKey: .gestureBindings)
        self.superkeyPreset = try c.decode(String.self, forKey: .superkeyPreset)
        self.superkeyCustomModifiersRaw = try c.decode(UInt32.self, forKey: .superkeyCustomModifiersRaw)
        self.superkeyEnabled = try c.decode(Bool.self, forKey: .superkeyEnabled)
        self.superkeyTapFallbackActionRawValue = try c.decodeIfPresent(String.self, forKey: .superkeyTapFallbackActionRawValue)
        self.customShortcutPresets = try c.decode([ShortcutPresetBackupRecord].self, forKey: .customShortcutPresets)
        self.tabbedPresets = try c.decodeIfPresent(TabbedPresetStoreRecord.self, forKey: .tabbedPresets)
        self.snapWheelConfig = try c.decodeIfPresent(SnapWheelConfigRecord.self, forKey: .snapWheelConfig)
        self.appRoutingRules = try c.decodeIfPresent(AppRoutingRulesRecord.self, forKey: .appRoutingRules)
        self.appRoutingRuleExtras = try c.decodeIfPresent([AppRoutingRuleExtraRecord].self, forKey: .appRoutingRuleExtras)
        self.userActions = try c.decodeIfPresent(UserActionsRecord.self, forKey: .userActions)
        self.aiPrompts = try c.decodeIfPresent(AIPromptsRecord.self, forKey: .aiPrompts)
        self.savedSetups = try c.decode([SavedSetupRecord].self, forKey: .savedSetups)
        self.mouseBindings = try c.decodeIfPresent([MouseButtonBindingRecord].self, forKey: .mouseBindings)
        self.shortcutKeyboardFlavorRawValue = try c.decodeIfPresent(String.self, forKey: .shortcutKeyboardFlavorRawValue)
        self.menuBarConfig = try c.decodeIfPresent(MenuBarDisplayConfigRecord.self, forKey: .menuBarConfig)
        self.aiEndpointRegionRawValue = try c.decodeIfPresent(String.self, forKey: .aiEndpointRegionRawValue)
        self.updateChannelRawValue = try c.decodeIfPresent(String.self, forKey: .updateChannelRawValue)
        self.skippedUpdateIdentifier = try c.decodeIfPresent(String.self, forKey: .skippedUpdateIdentifier)
        self.presetApplyTargetModeRawValue = try c.decodeIfPresent(String.self, forKey: .presetApplyTargetModeRawValue)
        self.dailyRhythmConfig = try c.decodeIfPresent(DailyRhythmConfigurationRecord.self, forKey: .dailyRhythmConfig)
        self.remoteWindowControlConfig = try c.decodeIfPresent(RemoteWindowControlConfigRecord.self, forKey: .remoteWindowControlConfig)
        self.displayControlConfig = try c.decodeIfPresent(DisplayControlConfigurationRecord.self, forKey: .displayControlConfig)
        self.focusIntelligenceConfig = try c.decodeIfPresent(FocusIntelligenceConfigurationRecord.self, forKey: .focusIntelligenceConfig)
        self.ritualPacks = try c.decodeIfPresent(RitualPackLibraryRecord.self, forKey: .ritualPacks)
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String = "0.0.1",
        generalPreferences: GeneralPreferencesRecord = GeneralPreferencesRecord(),
        monitorNicknames: [String: String] = [:],
        displaySpacingDefault: DisplaySpacingRuleRecord = .zero,
        displaySpacingOverrides: [String: DisplaySpacingRuleRecord] = [:],
        shortcutPresetID: String = "openStageDefault",
        shortcutBindings: [ShortcutBindingRecord] = [],
        gestureBindings: [TrackpadGestureBindingRecord] = [],
        superkeyPreset: String = "controlOption",
        superkeyCustomModifiersRaw: UInt32 = 0,
        superkeyEnabled: Bool = true,
        superkeyTapFallbackActionRawValue: String? = nil,
        customShortcutPresets: [ShortcutPresetBackupRecord] = [],
        tabbedPresets: TabbedPresetStoreRecord? = nil,
        snapWheelConfig: SnapWheelConfigRecord? = nil,
        appRoutingRules: AppRoutingRulesRecord? = nil,
        appRoutingRuleExtras: [AppRoutingRuleExtraRecord]? = nil,
        userActions: UserActionsRecord? = nil,
        aiPrompts: AIPromptsRecord? = nil,
        savedSetups: [SavedSetupRecord] = [],
        mouseBindings: [MouseButtonBindingRecord]? = nil,
        shortcutKeyboardFlavorRawValue: String? = nil,
        menuBarConfig: MenuBarDisplayConfigRecord? = nil,
        aiEndpointRegionRawValue: String? = nil,
        updateChannelRawValue: String? = nil,
        skippedUpdateIdentifier: String? = nil,
        presetApplyTargetModeRawValue: String? = nil,
        dailyRhythmConfig: DailyRhythmConfigurationRecord? = nil,
        remoteWindowControlConfig: RemoteWindowControlConfigRecord? = nil,
        displayControlConfig: DisplayControlConfigurationRecord? = nil,
        focusIntelligenceConfig: FocusIntelligenceConfigurationRecord? = nil,
        ritualPacks: RitualPackLibraryRecord? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.generalPreferences = generalPreferences
        self.monitorNicknames = monitorNicknames
        self.displaySpacingDefault = displaySpacingDefault
        self.displaySpacingOverrides = displaySpacingOverrides
        self.shortcutPresetID = shortcutPresetID
        self.shortcutBindings = shortcutBindings
        self.gestureBindings = gestureBindings
        self.superkeyPreset = superkeyPreset
        self.superkeyCustomModifiersRaw = superkeyCustomModifiersRaw
        self.superkeyEnabled = superkeyEnabled
        self.superkeyTapFallbackActionRawValue = superkeyTapFallbackActionRawValue
        self.customShortcutPresets = customShortcutPresets
        self.tabbedPresets = tabbedPresets
        self.snapWheelConfig = snapWheelConfig
        self.appRoutingRules = appRoutingRules
        self.appRoutingRuleExtras = appRoutingRuleExtras
        self.userActions = userActions
        self.aiPrompts = aiPrompts
        self.savedSetups = savedSetups
        self.mouseBindings = mouseBindings
        self.shortcutKeyboardFlavorRawValue = shortcutKeyboardFlavorRawValue
        self.menuBarConfig = menuBarConfig
        self.aiEndpointRegionRawValue = aiEndpointRegionRawValue
        self.updateChannelRawValue = updateChannelRawValue
        self.skippedUpdateIdentifier = skippedUpdateIdentifier
        self.presetApplyTargetModeRawValue = presetApplyTargetModeRawValue
        self.dailyRhythmConfig = dailyRhythmConfig
        self.remoteWindowControlConfig = remoteWindowControlConfig
        self.displayControlConfig = displayControlConfig
        self.focusIntelligenceConfig = focusIntelligenceConfig
        self.ritualPacks = ritualPacks
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == 1 || version == currentSchemaVersion {
            var decoded = try decoder.decode(Self.self, from: data)
            decoded.schemaVersion = currentSchemaVersion
            return decoded
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - SettingsBackupError & SettingsBackupService

public enum SettingsBackupError: Error, Sendable, Equatable, LocalizedError {
    case fileNotFound(path: String)
    case unreadableFile(path: String, reason: String)
    case corruptBackup(reason: String)
    case unsupportedSchemaVersion(found: Int, maxSupported: Int)
    case invalidDocument(reason: String)
    case secretLeakageDetected(field: String)
    case ephemeralRuntimeFileRejected(filename: String)

    public var errorDescription: String? {
        switch self {
        case let .fileNotFound(path):
            return "Backup file not found at '\(path)'."
        case let .unreadableFile(path, reason):
            return "Unable to read backup file '\(path)': \(reason)"
        case let .corruptBackup(reason):
            return "Backup file is corrupt or invalid JSON: \(reason)"
        case let .unsupportedSchemaVersion(found, maxSupported):
            return "Backup schema version \(found) is newer than supported version \(maxSupported)."
        case let .invalidDocument(reason):
            return "Backup document validation failed: \(reason)"
        case let .secretLeakageDetected(field):
            return "Security policy rejected backup containing sensitive credential field '\(field)'."
        case let .ephemeralRuntimeFileRejected(filename):
            return "Ephemeral runtime file '\(filename)' cannot be exported or imported as settings backup."
        }
    }
}

/// Pure Persistence-layer backup validator and atomic JSON exporter/importer backed by `DurableFile`.
public struct SettingsBackupService: Sendable {
    public static let ephemeralRuntimeFilenames: Set<String> = [
        "openstage.lock",
        "ipc.sock",
        "cli.sock",
        "events.sock",
        "window-stash.journal.json",
        "window-stash.journal.json.lock",
        "stage-store.journal.json",
        "workspace-checkpoint.json",
        "daily-rhythm-runtime.json",
        "daily-rhythm-journal.json",
        "ritual-packs-journal.json",
        "shutdown-notes.md",
        "night-brain-dump.md"
    ]

    public static let forbiddenSecretKeys: Set<String> = [
        "apikey",
        "api_key",
        "openaiapikey",
        "anthropicapikey",
        "secretkey",
        "secret_key",
        "accesstoken",
        "access_token",
        "refreshtoken",
        "refresh_token",
        "bearertoken",
        "bearer_token",
        "privatekey",
        "private_key",
        "clientsecret",
        "client_secret",
        "password",
        "authorization",
        "pinhash",
        "pin_hash",
        "pinsalt",
        "pin_salt",
        "signingkey",
        "signing_key",
        "pairingpin",
        "pairing_pin",
        "sessiontoken",
        "session_token",
        "hmackey",
        "hmac_key"
    ]

    private static let forbiddenSecretKeyTokens: [String] = [
        "apikey",
        "secretkey",
        "accesstoken",
        "refreshtoken",
        "bearertoken",
        "privatekey",
        "password",
        "clientsecret",
        "authorization",
        "pinhash",
        "pinsalt",
        "signingkey",
        "pairingpin",
        "sessiontoken",
        "hmackey"
    ]

    private static let secretTokenValuePattern = #"(?<![A-Za-z0-9_-])sk-(?:ant-)?[A-Za-z0-9_-]{16,}"#

    public let durableFile: DurableFile

    public init(durableFile: DurableFile = DurableFile()) {
        self.durableFile = durableFile
    }

    public func export(document: SettingsBackupDocument, to url: URL) throws {
        try validateNotEphemeralURL(url)
        let sanitized = try validateAndSanitize(document)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(sanitized)
        try ensureNoSecretFieldsInJSON(encoded)

        try durableFile.writeDataAtomically(encoded, to: url)
    }

    public func importDocument(from url: URL) throws -> SettingsBackupDocument {
        try validateNotEphemeralURL(url)

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SettingsBackupError.fileNotFound(path: url.path)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SettingsBackupError.unreadableFile(path: url.path, reason: error.localizedDescription)
        }

        try ensureNoSecretFieldsInJSON(data)

        let decoder = DurableFile.makeISO8601Decoder()
        let envelope: SchemaEnvelope
        do {
            envelope = try decoder.decode(SchemaEnvelope.self, from: data)
        } catch {
            throw SettingsBackupError.corruptBackup(reason: error.localizedDescription)
        }

        guard envelope.schemaVersion > 0 else {
            throw SettingsBackupError.corruptBackup(reason: "schemaVersion must be positive.")
        }

        if envelope.schemaVersion > SettingsBackupDocument.currentSchemaVersion {
            throw SettingsBackupError.unsupportedSchemaVersion(
                found: envelope.schemaVersion,
                maxSupported: SettingsBackupDocument.currentSchemaVersion
            )
        }

        let decoded: SettingsBackupDocument
        do {
            decoded = try SettingsBackupDocument.migrate(
                from: envelope.schemaVersion,
                data: data,
                decoder: decoder
            )
        } catch let schemaError as SchemaError {
            switch schemaError {
            case let .unsupportedFutureVersion(found, maxSupported):
                throw SettingsBackupError.unsupportedSchemaVersion(found: found, maxSupported: maxSupported)
            case let .legacyVersionRequiresMigration(found, current):
                throw SettingsBackupError.unsupportedSchemaVersion(found: found, maxSupported: current)
            }
        } catch {
            throw SettingsBackupError.corruptBackup(reason: error.localizedDescription)
        }

        return try validateAndSanitize(decoded)
    }

    public func importOrQuarantine(from url: URL) throws -> DurableReadOutcome<SettingsBackupDocument> {
        try validateNotEphemeralURL(url)
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url),
           (try? JSONSerialization.jsonObject(with: data, options: [])) != nil {
            try ensureNoSecretFieldsInJSON(data)
        }
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            SettingsBackupDocument.self,
            from: url
        )
        switch outcome {
        case let .loaded(document):
            return .loaded(try validateAndSanitize(document))
        case .missing, .quarantined:
            return outcome
        }
    }

    private func validateNotEphemeralURL(_ url: URL) throws {
        let filename = url.lastPathComponent.lowercased()
        if Self.ephemeralRuntimeFilenames.contains(filename) {
            throw SettingsBackupError.ephemeralRuntimeFileRejected(filename: url.lastPathComponent)
        }
    }

    public func validateAndSanitize(_ document: SettingsBackupDocument) throws -> SettingsBackupDocument {
        guard document.schemaVersion > 0 else {
            throw SettingsBackupError.invalidDocument(reason: "schemaVersion must be >= 1.")
        }
        guard document.schemaVersion <= SettingsBackupDocument.currentSchemaVersion else {
            throw SettingsBackupError.unsupportedSchemaVersion(
                found: document.schemaVersion,
                maxSupported: SettingsBackupDocument.currentSchemaVersion
            )
        }
        let trimmedVersion = document.appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVersion.isEmpty else {
            throw SettingsBackupError.invalidDocument(reason: "appVersion cannot be empty.")
        }

        try Self.validateGeneralPreferences(document.generalPreferences)
        try Self.validateSpacingRule(document.displaySpacingDefault, context: "displaySpacingDefault")

        var copy = document
        copy.appVersion = trimmedVersion

        var cleanNicknames: [String: String] = [:]
        for (rawKey, rawValue) in document.monitorNicknames {
            let k = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty, !v.isEmpty {
                cleanNicknames[k] = v
            }
        }
        copy.monitorNicknames = cleanNicknames

        var cleanOverrides: [String: DisplaySpacingRuleRecord] = [:]
        for (rawKey, rule) in document.displaySpacingOverrides {
            try Self.validateSpacingRule(rule, context: "displaySpacingOverrides['\(rawKey)']")
            let k = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty {
                cleanOverrides[k] = rule
            }
        }
        copy.displaySpacingOverrides = cleanOverrides

        if copy.shortcutPresetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.shortcutPresetID = "openStageDefault"
        }
        if let rawChannel = copy.updateChannelRawValue?.trimmingCharacters(in: .whitespacesAndNewlines) {
            copy.updateChannelRawValue = rawChannel.isEmpty ? nil : rawChannel
        }
        if let skipped = copy.skippedUpdateIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) {
            copy.skippedUpdateIdentifier = skipped.isEmpty ? nil : skipped
        }

        if let tabbed = document.tabbedPresets {
            try Self.validateTabbedPresets(tabbed)
        }
        if let snapWheel = document.snapWheelConfig {
            try Self.validateSnapWheelConfig(snapWheel)
        }
        if let routing = document.appRoutingRules {
            try Self.validateAppRoutingRules(routing)
        }
        if let actions = document.userActions {
            try Self.validateUserActions(actions)
        }
        if let aiPrompts = document.aiPrompts {
            try Self.validateAIPrompts(aiPrompts)
        }
        try Self.validateSavedSetups(document.savedSetups)

        if let dailyRhythm = document.dailyRhythmConfig {
            copy.dailyRhythmConfig = try Self.validateAndSanitizeDailyRhythm(dailyRhythm)
        }
        if let remoteConfig = document.remoteWindowControlConfig {
            copy.remoteWindowControlConfig = try Self.validateAndSanitizeRemoteWindowControl(remoteConfig)
        }
        if let displayControl = document.displayControlConfig {
            copy.displayControlConfig = try Self.validateAndSanitizeDisplayControl(displayControl)
        }
        if let focusConfig = document.focusIntelligenceConfig {
            copy.focusIntelligenceConfig = try Self.validateAndSanitizeFocusIntelligence(focusConfig)
        }
        if let packsLibrary = document.ritualPacks {
            let validatedPacks = try packsLibrary.packs.map { try $0.validated() }
            copy.ritualPacks = RitualPackLibraryRecord(
                schemaVersion: packsLibrary.schemaVersion,
                packs: validatedPacks,
                controlPlaneEnabled: packsLibrary.controlPlaneEnabled,
                externalUISurfacesEnabled: packsLibrary.externalUISurfacesEnabled
            )
        }

        return copy
    }

    private static func validateAndSanitizeDailyRhythm(
        _ record: DailyRhythmConfigurationRecord
    ) throws -> DailyRhythmConfigurationRecord {
        guard record.schemaVersion >= 1 && record.schemaVersion <= DailyRhythmConfigurationRecord.currentSchemaVersion else {
            throw SettingsBackupError.invalidDocument(
                reason: "dailyRhythmConfig.schemaVersion \(record.schemaVersion) is unsupported."
            )
        }
        guard record.circadianDisplay.warmOverlayMaxOpacity.isFinite,
              record.audioGuide.pacerVolume.isFinite else {
            throw SettingsBackupError.invalidDocument(
                reason: "dailyRhythmConfig contains non-finite numeric values."
            )
        }
        for block in record.blocks {
            guard !block.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "dailyRhythmConfig block \(block.id.uuidString) has empty name."
                )
            }
            guard block.effectiveStartMinutes != block.effectiveEndMinutes else {
                throw SettingsBackupError.invalidDocument(
                    reason: "dailyRhythmConfig block '\(block.name)' cannot have zero duration."
                )
            }
            guard !block.activeWeekdays.isEmpty,
                  block.activeWeekdays.allSatisfy({ (1...7).contains($0) }) else {
                throw SettingsBackupError.invalidDocument(
                    reason: "dailyRhythmConfig block '\(block.name)' has invalid activeWeekdays."
                )
            }
            guard (0...60).contains(block.windDownMinutes) else {
                throw SettingsBackupError.invalidDocument(
                    reason: "dailyRhythmConfig block '\(block.name)' has out-of-range windDownMinutes."
                )
            }
            if let plan = block.gradualPlan, plan.enabled {
                guard (5...60).contains(plan.stepMinutes), plan.advanceThreshold >= 1 else {
                    throw SettingsBackupError.invalidDocument(
                        reason: "dailyRhythmConfig block '\(block.name)' has invalid gradualPlan."
                    )
                }
            }
            for rawShortcut in [block.onWindDownStartShortcutName, block.onStartShortcutName, block.onEndShortcutName] {
                if let trimmed = rawShortcut?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !trimmed.isEmpty,
                   (trimmed.hasPrefix("-") || trimmed.contains("\0")) {
                    throw SettingsBackupError.invalidDocument(
                        reason: "dailyRhythmConfig block '\(block.name)' has unsafe shortcut name '\(trimmed)'."
                    )
                }
            }
        }
        var sanitized = record
        sanitized.circadianDisplay = CircadianDisplayConfigRecord(
            ddcDimmingEnabled: record.circadianDisplay.ddcDimmingEnabled,
            targetBrightnessPercent: record.circadianDisplay.targetBrightnessPercent,
            warmOverlayEnabled: record.circadianDisplay.warmOverlayEnabled,
            warmOverlayMaxOpacity: record.circadianDisplay.warmOverlayMaxOpacity
        )
        sanitized.audioGuide = SleepAudioConfigRecord(
            pacerSoundEnabled: record.audioGuide.pacerSoundEnabled,
            pacerVolume: record.audioGuide.pacerVolume,
            localAudioFilePath: record.audioGuide.localAudioFilePath
        )
        sanitized.circadianNudges = CircadianNudgeConfigRecord(
            morningSunlightEnabled: record.circadianNudges.morningSunlightEnabled,
            caffeineCutoffEnabled: record.circadianNudges.caffeineCutoffEnabled,
            caffeineLeadMinutes: record.circadianNudges.caffeineLeadMinutes,
            warmBathEnabled: record.circadianNudges.warmBathEnabled,
            warmBathLeadMinutes: record.circadianNudges.warmBathLeadMinutes,
            noNewBigTaskEnabled: record.circadianNudges.noNewBigTaskEnabled,
            noNewBigTaskLeadMinutes: record.circadianNudges.noNewBigTaskLeadMinutes
        )
        sanitized.eyeCare202020 = EyeCare202020ConfigRecord(
            enabled: record.eyeCare202020.enabled,
            intervalMinutes: record.eyeCare202020.intervalMinutes,
            breakSeconds: record.eyeCare202020.breakSeconds
        )
        sanitized.deepWorkDefaults = DeepWorkShieldConfigRecord(
            defaultDurationMinutes: record.deepWorkDefaults.defaultDurationMinutes,
            shieldedStageIDs: record.deepWorkDefaults.shieldedStageIDs,
            offerBreakOnComplete: record.deepWorkDefaults.offerBreakOnComplete
        )
        sanitized.curtainLockPolicy = CurtainLockPolicyRecord(
            keepAwakeDuringBreak: record.curtainLockPolicy.keepAwakeDuringBreak,
            autoActionOnSleepSettle: record.curtainLockPolicy.autoActionOnSleepSettle,
            settleDelayMinutes: record.curtainLockPolicy.settleDelayMinutes,
            reCoverOnUnlock: record.curtainLockPolicy.reCoverOnUnlock
        )
        sanitized.phoneStatusBridge = PhoneStatusBridgeConfigRecord(
            enabled: record.phoneStatusBridge.enabled,
            preferredPort: record.phoneStatusBridge.preferredPort,
            registerWithDevgate: record.phoneStatusBridge.registerWithDevgate,
            serviceName: record.phoneStatusBridge.serviceName
        )
        return sanitized
    }

    private static func validateAndSanitizeRemoteWindowControl(
        _ record: RemoteWindowControlConfigRecord
    ) throws -> RemoteWindowControlConfigRecord {
        guard record.schemaVersion >= 1 && record.schemaVersion <= RemoteWindowControlConfigRecord.currentSchemaVersion else {
            throw SettingsBackupError.invalidDocument(
                reason: "remoteWindowControlConfig.schemaVersion \(record.schemaVersion) is unsupported."
            )
        }
        return RemoteWindowControlConfigRecord(
            schemaVersion: record.schemaVersion,
            enabled: record.enabled,
            preferredPort: record.preferredPort,
            registerWithDevgate: record.registerWithDevgate,
            serviceName: record.serviceName,
            idleTimeoutMinutes: record.idleTimeoutMinutes,
            qualityPreset: record.qualityPreset,
            allowInputControl: record.allowInputControl,
            excludedBundleIDs: record.excludedBundleIDs
        )
    }

    private static func validateAndSanitizeDisplayControl(
        _ record: DisplayControlConfigurationRecord
    ) throws -> DisplayControlConfigurationRecord {
        guard record.schemaVersion >= 1 && record.schemaVersion <= DisplayControlConfigurationRecord.currentSchemaVersion else {
            throw SettingsBackupError.invalidDocument(
                reason: "displayControlConfig.schemaVersion \(record.schemaVersion) is unsupported."
            )
        }
        var cleanPrefs: [String: PerDisplayControlPreferenceRecord] = [:]
        for (rawKey, pref) in record.perDisplayPreferences {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            guard pref.softwareDimOpacity.isFinite, pref.warmTintOpacity.isFinite else {
                throw SettingsBackupError.invalidDocument(
                    reason: "displayControlConfig.perDisplayPreferences['\(key)'] contains non-finite opacity."
                )
            }
            cleanPrefs[key] = PerDisplayControlPreferenceRecord(
                displayKey: key,
                softwareDimOpacity: pref.softwareDimOpacity,
                warmPreset: pref.warmPreset,
                warmTintOpacity: pref.warmTintOpacity,
                lastKnownContrast: pref.lastKnownContrast,
                lastKnownVolume: pref.lastKnownVolume,
                lastInputSourceCode: pref.lastInputSourceCode
            )
        }
        var cleanArrangements: [String: SavedDisplayArrangementRecord] = [:]
        for (rawKey, arrangement) in record.savedArrangements {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let res = arrangement.preferredResolution, !res.refreshRateHz.isFinite {
                throw SettingsBackupError.invalidDocument(
                    reason: "displayControlConfig.savedArrangements['\(key)'] has non-finite refreshRateHz."
                )
            }
            cleanArrangements[key] = SavedDisplayArrangementRecord(
                displayKey: key,
                originX: arrangement.originX,
                originY: arrangement.originY,
                preferredResolution: arrangement.preferredResolution,
                updatedAt: arrangement.updatedAt
            )
        }
        return DisplayControlConfigurationRecord(
            schemaVersion: record.schemaVersion,
            nativeKeyTakeoverEnabled: record.nativeKeyTakeoverEnabled,
            restoreLayoutOnReconnect: record.restoreLayoutOnReconnect,
            perDisplayPreferences: cleanPrefs,
            savedArrangements: cleanArrangements
        )
    }

    private static func validateAndSanitizeFocusIntelligence(
        _ record: FocusIntelligenceConfigurationRecord
    ) throws -> FocusIntelligenceConfigurationRecord {
        guard record.schemaVersion >= 1 && record.schemaVersion <= FocusIntelligenceConfigurationRecord.currentSchemaVersion else {
            throw SettingsBackupError.invalidDocument(
                reason: "focusIntelligenceConfig.schemaVersion \(record.schemaVersion) is unsupported."
            )
        }
        guard record.visualSpotlightOpacity.isFinite,
              record.soundscape.volume.isFinite,
              record.soundscape.fadeInSeconds.isFinite,
              record.soundscape.fadeOutSeconds.isFinite else {
            throw SettingsBackupError.invalidDocument(
                reason: "focusIntelligenceConfig contains non-finite numeric values."
            )
        }
        let sanitizedSoundscape = AmbientSoundscapeConfigRecord(
            selectedKind: record.soundscape.selectedKind,
            volume: record.soundscape.volume,
            autoPlayWithDeepWork: record.soundscape.autoPlayWithDeepWork,
            fadeInSeconds: record.soundscape.fadeInSeconds,
            fadeOutSeconds: record.soundscape.fadeOutSeconds
        )
        let sanitizedBreadcrumbs = record.breadcrumbsByStageID.mapValues { note in
            StageBreadcrumbNoteRecord(
                stageID: note.stageID,
                noteText: note.noteText,
                updatedAt: note.updatedAt
            )
        }
        let sanitizedRules = record.intentionRulesByStageID.mapValues { rule in
            StageIntentionRuleRecord(
                stageID: rule.stageID,
                principles: rule.principles,
                softDailyBudgetMinutes: rule.softDailyBudgetMinutes,
                showOnEntry: rule.showOnEntry
            )
        }
        let sanitizedLedger = record.dailyStageFocusLedger.map { entry in
            StageDailyFocusRecord(
                cycleKey: entry.cycleKey,
                secondsByStageID: entry.secondsByStageID
            )
        }
        return FocusIntelligenceConfigurationRecord(
            schemaVersion: record.schemaVersion,
            visualSpotlightEnabled: record.visualSpotlightEnabled,
            visualSpotlightOpacity: record.visualSpotlightOpacity,
            soundscape: sanitizedSoundscape,
            selectedCurtainTheme: record.selectedCurtainTheme,
            breadcrumbsByStageID: sanitizedBreadcrumbs,
            intentionRulesByStageID: sanitizedRules,
            dailyStageFocusLedger: sanitizedLedger
        )
    }

    private static func validateGeneralPreferences(_ prefs: GeneralPreferencesRecord) throws {
        let sb = prefs.stagesBarConfig
        guard sb.hotEdgeThickness.isFinite && sb.hotEdgeThickness > 0,
              sb.panelWidth.isFinite && sb.panelWidth > 0,
              sb.panelHeightRatio.isFinite && sb.panelHeightRatio > 0 && sb.panelHeightRatio <= 1.0,
              sb.margin.isFinite && sb.margin >= 0,
              sb.autoShowDwellMs >= 0,
              sb.autoHideDelayMs >= 0 else {
            throw SettingsBackupError.invalidDocument(reason: "generalPreferences.stagesBarConfig contains out-of-range values.")
        }

        guard prefs.switcherConfig.gridColumns >= 1,
              prefs.switcherConfig.backgroundTint.isFinite,
              prefs.switcherConfig.backgroundTint >= 0.0,
              prefs.switcherConfig.backgroundTint <= 1.0 else {
            throw SettingsBackupError.invalidDocument(reason: "generalPreferences.switcherConfig contains out-of-range values.")
        }

        let tc = prefs.tilingConfig
        guard tc.resizeDelta.isFinite && tc.resizeDelta > 0 && tc.resizeDelta < 1.0,
              tc.minLeafSize.isFinite && tc.minLeafSize >= 0,
              tc.dividerThickness.isFinite && tc.dividerThickness > 0,
              tc.snapGap.isFinite && tc.snapGap >= 0,
              tc.bentoTabBarHeight.isFinite && tc.bentoTabBarHeight > 0,
              tc.bentoSplitDropZoneFraction.isFinite && tc.bentoSplitDropZoneFraction >= 0 && tc.bentoSplitDropZoneFraction <= 0.45,
              tc.bentoPanePadding.isFinite && tc.bentoPanePadding >= 0,
              tc.bentoTabBarPadding.isFinite && tc.bentoTabBarPadding >= 0,
              tc.bentoPaneOpacity.isFinite && tc.bentoPaneOpacity > 0 && tc.bentoPaneOpacity <= 1.0,
              tc.bentoTabBarOpacity.isFinite && tc.bentoTabBarOpacity > 0 && tc.bentoTabBarOpacity <= 1.0,
              tc.bentoTabBarWidth.isFinite && tc.bentoTabBarWidth >= 100 && tc.bentoTabBarWidth <= 400,
              tc.bentoIconRailWidth.isFinite && tc.bentoIconRailWidth >= 24 && tc.bentoIconRailWidth <= 80,
              tc.nativeStackHoverDelay.isFinite && tc.nativeStackHoverDelay >= 0.1 && tc.nativeStackHoverDelay <= 10.0 else {
            throw SettingsBackupError.invalidDocument(reason: "generalPreferences.tilingConfig contains out-of-range values.")
        }

        let sc = prefs.springConfig
        guard sc.stiffness.isFinite && sc.stiffness > 0,
              sc.dampingRatio.isFinite && sc.dampingRatio > 0,
              sc.convergenceThreshold.isFinite && sc.convergenceThreshold > 0 else {
            throw SettingsBackupError.invalidDocument(reason: "generalPreferences.springConfig contains out-of-range values.")
        }

        let ai = prefs.aiPrivacyConfig
        guard ai.maxWindows >= 1 && ai.maxTitleLength >= 1 else {
            throw SettingsBackupError.invalidDocument(reason: "generalPreferences.aiPrivacyConfig bounds must be >= 1.")
        }
    }

    private static func validateSpacingRule(_ rule: DisplaySpacingRuleRecord, context: String) throws {
        let values = [
            rule.outerInsets.top,
            rule.outerInsets.left,
            rule.outerInsets.bottom,
            rule.outerInsets.right,
            rule.innerGap
        ]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw SettingsBackupError.invalidDocument(reason: "\(context) must contain finite non-negative numbers.")
        }
    }

    private static func validateTabbedPresets(_ record: TabbedPresetStoreRecord) throws {
        for preset in record.presets {
            guard !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(reason: "tabbedPresets contains a preset with empty name.")
            }
            try validateBentoNode(preset.rootNode, presetName: preset.name)
        }
    }

    private static func validateBentoNode(_ node: BentoPresetNodeRecord, presetName: String) throws {
        switch node {
        case let .split(_, ratio, first, second):
            guard ratio.isFinite && ratio > 0.0 && ratio < 1.0 else {
                throw SettingsBackupError.invalidDocument(
                    reason: "tabbedPresets '\(presetName)' has invalid split ratio \(ratio)."
                )
            }
            try validateBentoNode(first, presetName: presetName)
            try validateBentoNode(second, presetName: presetName)
        case let .pane(_, _, _, activeTabIndex):
            guard activeTabIndex >= 0 else {
                throw SettingsBackupError.invalidDocument(
                    reason: "tabbedPresets '\(presetName)' has negative activeTabIndex \(activeTabIndex)."
                )
            }
        }
    }

    private static func validateSnapWheelConfig(_ record: SnapWheelConfigRecord) throws {
        guard record.deadZoneRadius.isFinite,
              record.innerRingRadius.isFinite,
              record.outerRingRadius.isFinite,
              record.submenuBandWidth.isFinite,
              record.deadZoneRadius > 0,
              record.deadZoneRadius < record.innerRingRadius,
              record.innerRingRadius < record.outerRingRadius,
              record.submenuBandWidth > 0 else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig radii/bandWidth invalid: deadZoneRadius=\(record.deadZoneRadius), innerRingRadius=\(record.innerRingRadius), outerRingRadius=\(record.outerRingRadius), submenuBandWidth=\(record.submenuBandWidth)."
            )
        }
        guard record.antiMisfireDwellMilliseconds >= 0 else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.antiMisfireDwellMilliseconds must be >= 0."
            )
        }
        guard record.triggerModeRawValue == "toggle" || record.triggerModeRawValue == "hold" else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.triggerModeRawValue must be 'toggle' or 'hold' (found '\(record.triggerModeRawValue)')."
            )
        }
        if let rawHaptic = record.hapticStrengthRawValue {
            let allowed = Set(["off", "subtle", "medium", "strong"])
            guard allowed.contains(rawHaptic) else {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig.hapticStrengthRawValue is invalid ('\(rawHaptic)')."
                )
            }
        }

        if !record.sectors.isEmpty {
            guard (2...12).contains(record.sectors.count) else {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig requires between 2 and 12 sectors (found \(record.sectors.count))."
                )
            }
            for sector in record.sectors {
                try validateSnapWheelSector(sector, maxSubItems: 16, sectionName: "sectors")
            }
        }

        if !record.outerSectors.isEmpty {
            guard record.outerSectors.count <= 12 else {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig outerSectors exceeds maximum of 12 (found \(record.outerSectors.count))."
                )
            }
            for sector in record.outerSectors {
                try validateSnapWheelSector(sector, maxSubItems: 16, sectionName: "outerSectors")
            }
        }
    }

    private static func validateSnapWheelSector(
        _ sector: SnapWheelSectorRecord,
        maxSubItems: Int,
        sectionName: String
    ) throws {
        guard !sector.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.\(sectionName) sector \(sector.id.uuidString) has empty label."
            )
        }
        let actionID = sector.actionIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !actionID.isEmpty else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.\(sectionName) sector \(sector.id.uuidString) has empty actionIdentifier."
            )
        }
        guard sector.subItems.count <= maxSubItems else {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.\(sectionName) sector \(sector.id.uuidString) exceeds \(maxSubItems) sub-items."
            )
        }
        if actionID.caseInsensitiveCompare("submenu") == .orderedSame && sector.subItems.isEmpty {
            throw SettingsBackupError.invalidDocument(
                reason: "snapWheelConfig.\(sectionName) submenu-only sector \(sector.id.uuidString) has no sub-items."
            )
        }
        for sub in sector.subItems {
            guard !sub.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig.\(sectionName) sub-item \(sub.id.uuidString) has empty label."
                )
            }
            let subActionID = sub.actionIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subActionID.isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig.\(sectionName) sub-item \(sub.id.uuidString) has empty actionIdentifier."
                )
            }
            if subActionID.caseInsensitiveCompare("submenu") == .orderedSame {
                throw SettingsBackupError.invalidDocument(
                    reason: "snapWheelConfig.\(sectionName) sub-item \(sub.id.uuidString) cannot nest submenu action."
                )
            }
        }
    }

    private static func validateAppRoutingRules(_ record: AppRoutingRulesRecord) throws {
        for rule in record.routingRules {
            let trimmedBundle = rule.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBundle.isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "appRoutingRules rule \(rule.id.uuidString) has empty bundleIdentifier."
                )
            }
            if let pattern = rule.titleRegex?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pattern.isEmpty {
                do {
                    _ = try NSRegularExpression(pattern: pattern, options: [])
                } catch {
                    throw SettingsBackupError.invalidDocument(
                        reason: "appRoutingRules rule \(rule.id.uuidString) has invalid titleRegex '\(pattern)': \(error.localizedDescription)"
                    )
                }
            }
        }
        for bRule in record.windowBehaviorRules {
            let trimmedBundle = bRule.appBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBundle.isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "windowBehaviorRules rule \(bRule.id.uuidString) has empty appBundleID."
                )
            }
            if bRule.titleMatchKind == .regex {
                let pattern = bRule.titlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !pattern.isEmpty else {
                    throw SettingsBackupError.invalidDocument(
                        reason: "windowBehaviorRules rule \(bRule.id.uuidString) has empty regex titlePattern."
                    )
                }
                do {
                    _ = try NSRegularExpression(pattern: pattern, options: [])
                } catch {
                    throw SettingsBackupError.invalidDocument(
                        reason: "windowBehaviorRules rule \(bRule.id.uuidString) has invalid regex '\(pattern)': \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    private static func validateUserActions(_ record: UserActionsRecord) throws {
        for action in record.actions {
            guard !action.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "userActions action \(action.id.uuidString) has empty name."
                )
            }
            guard action.timeoutSeconds.isFinite && action.timeoutSeconds > 0 else {
                throw SettingsBackupError.invalidDocument(
                    reason: "userActions action '\(action.name)' has invalid timeoutSeconds \(action.timeoutSeconds)."
                )
            }
            let trimmedTarget = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedShortcut = action.shortcutIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if action.kind == .shortcut {
                guard !trimmedShortcut.isEmpty || !trimmedTarget.isEmpty else {
                    throw SettingsBackupError.invalidDocument(
                        reason: "userActions shortcut action '\(action.name)' must specify a shortcut target."
                    )
                }
            } else {
                guard !trimmedTarget.isEmpty else {
                    throw SettingsBackupError.invalidDocument(
                        reason: "userActions action '\(action.name)' has empty target."
                    )
                }
            }
        }
    }

    private static func validateAIPrompts(_ record: AIPromptsRecord) throws {
        if let rawEndpoint = record.endpointURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawEndpoint.isEmpty {
            guard isValidHTTPURLString(rawEndpoint) else {
                throw SettingsBackupError.invalidDocument(
                    reason: "aiPrompts.endpointURLString '\(rawEndpoint)' is not a valid http/https URL."
                )
            }
        }
        for prompt in record.prompts {
            guard !prompt.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "aiPrompts prompt \(prompt.id.uuidString) has empty name."
                )
            }
            guard !prompt.userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "aiPrompts prompt '\(prompt.name)' has empty userPrompt."
                )
            }
        }
    }

    private static func validateSavedSetups(_ setups: [SavedSetupRecord]) throws {
        for setup in setups {
            guard !setup.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SettingsBackupError.invalidDocument(
                    reason: "savedSetups contains setup \(setup.id.uuidString) with empty name."
                )
            }
            for topo in setup.displayTopology {
                try validateRect(topo.bounds, context: "savedSetups['\(setup.name)'].displayTopology.bounds")
                try validateRect(topo.safeArea, context: "savedSetups['\(setup.name)'].displayTopology.safeArea")
            }
            for stage in setup.stages {
                guard !stage.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SettingsBackupError.invalidDocument(
                        reason: "savedSetups['\(setup.name)'] contains stage with empty name."
                    )
                }
                for win in stage.windows {
                    guard !win.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw SettingsBackupError.invalidDocument(
                            reason: "savedSetups['\(setup.name)'] contains window with empty bundleIdentifier."
                        )
                    }
                    try validateRect(win.frame, context: "savedSetups['\(setup.name)'].window.frame")
                }
            }
        }
    }

    private static func validateRect(_ rect: PersistedRect, context: String) throws {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width >= 0, rect.height >= 0 else {
            throw SettingsBackupError.invalidDocument(
                reason: "\(context) must have finite coordinates and non-negative width/height."
            )
        }
    }

    private static func isValidHTTPURLString(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              let url = components.url,
              url.host != nil else {
            return false
        }
        return true
    }

    private func ensureNoSecretFieldsInJSON(_ data: Data) throws {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SettingsBackupError.corruptBackup(reason: error.localizedDescription)
        }
        if let leakedKey = Self.findForbiddenSecretKey(in: jsonObject, currentKey: nil) {
            throw SettingsBackupError.secretLeakageDetected(field: leakedKey)
        }
    }

    private static func isForbiddenSecretKey(_ key: String) -> Bool {
        let normalized = key.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        guard !normalized.isEmpty else { return false }
        if forbiddenSecretKeys.contains(normalized) {
            return true
        }
        return forbiddenSecretKeyTokens.contains { normalized == $0 || normalized.hasSuffix($0) }
    }

    private static func findForbiddenSecretKey(in value: Any, currentKey: String?) -> String? {
        if let dict = value as? [String: Any] {
            for (key, child) in dict {
                if isForbiddenSecretKey(key) {
                    return key
                }
                if let nested = findForbiddenSecretKey(in: child, currentKey: key) {
                    return nested
                }
            }
        } else if let array = value as? [Any] {
            for element in array {
                if let nested = findForbiddenSecretKey(in: element, currentKey: currentKey) {
                    return nested
                }
            }
        } else if let text = value as? String {
            if text.range(of: secretTokenValuePattern, options: .regularExpression) != nil {
                return currentKey ?? "<string>"
            }
        }
        return nil
    }
}
