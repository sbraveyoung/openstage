import Combine
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Visual appearance preset for the SnapWheel disc and ring segments.
public enum SnapWheelStylePreset: String, Codable, Sendable, CaseIterable, Equatable {
    case glass
    case classic
}

/// Force Touch trackpad haptic feedback strength for SnapWheel crossings and commits (#15).
public enum SnapWheelHapticStrength: String, Codable, Sendable, CaseIterable, Equatable {
    case off
    case subtle
    case medium
    case strong
}

/// Action payload bound to an inner sector or outer submenu item on `SnapWheel`.
public enum SnapWheelActionTarget: Codable, Sendable, Equatable, Hashable {
    case snapZone(SnapZone)
    case shortcut(ShortcutAction)
    case bentoPreset(presetID: UUID, label: String?)
    case moveToStage(stageID: StageID, label: String?)
    case switchStage(stageID: StageID, label: String?)
    case userAction(actionID: UUID, label: String?)
    case moveToPane(direction: TabStackDirection)
    case togglePaneZoom
    case toggleNativeFullscreen
    case moveToDisplay(displayKey: String, label: String?)
    case openWindowBehaviorPopover
    case openWindowStagesPicker
    case submenuOnly

    private static let displayKeyAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func normalizedLabel(_ label: String?) -> String? {
        guard let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public var actionIdentifier: String {
        switch self {
        case let .snapZone(zone):
            return "snap:\(zone.rawValue)"
        case let .shortcut(action):
            return "shortcut:\(action.rawValue)"
        case let .bentoPreset(presetID, label):
            if let label = Self.normalizedLabel(label) {
                return "bento:\(presetID.uuidString):\(label)"
            }
            return "bento:\(presetID.uuidString)"
        case let .moveToStage(stageID, label):
            if let label = Self.normalizedLabel(label) {
                return "move-stage:\(stageID.rawValue.uuidString):\(label)"
            }
            return "move-stage:\(stageID.rawValue.uuidString)"
        case let .switchStage(stageID, label):
            if let label = Self.normalizedLabel(label) {
                return "switch-stage:\(stageID.rawValue.uuidString):\(label)"
            }
            return "switch-stage:\(stageID.rawValue.uuidString)"
        case let .userAction(actionID, label):
            if let label = Self.normalizedLabel(label) {
                return "user-action:\(actionID.uuidString):\(label)"
            }
            return "user-action:\(actionID.uuidString)"
        case let .moveToPane(direction):
            return "move-pane:\(direction.rawValue)"
        case .togglePaneZoom:
            return "toggle-pane-zoom"
        case .toggleNativeFullscreen:
            return "toggle-native-fullscreen"
        case let .moveToDisplay(displayKey, label):
            let encodedKey = displayKey.addingPercentEncoding(withAllowedCharacters: Self.displayKeyAllowedCharacters) ?? displayKey
            if let label = Self.normalizedLabel(label) {
                return "move-display:\(encodedKey):\(label)"
            }
            return "move-display:\(encodedKey)"
        case .openWindowBehaviorPopover:
            return "window-behavior"
        case .openWindowStagesPicker:
            return "show-in-stages"
        case .submenuOnly:
            return "submenu"
        }
    }

    public init?(actionIdentifier: String) {
        let trimmed = actionIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.caseInsensitiveCompare("submenu") == .orderedSame {
            self = .submenuOnly
            return
        }

        if trimmed.caseInsensitiveCompare("toggle-pane-zoom") == .orderedSame {
            self = .togglePaneZoom
            return
        }

        if trimmed.caseInsensitiveCompare("toggle-native-fullscreen") == .orderedSame {
            self = .toggleNativeFullscreen
            return
        }

        if trimmed.caseInsensitiveCompare("window-behavior") == .orderedSame {
            self = .openWindowBehaviorPopover
            return
        }

        if trimmed.caseInsensitiveCompare("show-in-stages") == .orderedSame {
            self = .openWindowStagesPicker
            return
        }

        if trimmed.hasPrefix("snap:") {
            let raw = String(trimmed.dropFirst("snap:".count))
            guard let zone = SnapZone(rawValue: raw) else { return nil }
            self = .snapZone(zone)
            return
        }

        if trimmed.hasPrefix("shortcut:") {
            let raw = String(trimmed.dropFirst("shortcut:".count))
            guard let action = ShortcutAction(rawValue: raw) else { return nil }
            self = .shortcut(action)
            return
        }

        if trimmed.hasPrefix("move-pane:") {
            let raw = String(trimmed.dropFirst("move-pane:".count))
            guard let direction = TabStackDirection(rawValue: raw) else { return nil }
            self = .moveToPane(direction: direction)
            return
        }

        if trimmed.hasPrefix("move-display:") {
            let remainder = String(trimmed.dropFirst("move-display:".count))
            let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawEncodedKey = parts.first,
                  !rawEncodedKey.isEmpty,
                  let decodedKey = String(rawEncodedKey).removingPercentEncoding,
                  !decodedKey.isEmpty else {
                return nil
            }
            let rawLabel = parts.count > 1 ? String(parts[1]) : nil
            self = .moveToDisplay(displayKey: decodedKey, label: Self.normalizedLabel(rawLabel))
            return
        }

        if trimmed.hasPrefix("bento:") {
            let remainder = String(trimmed.dropFirst("bento:".count))
            let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let uuidString = parts.first,
                  let uuid = UUID(uuidString: String(uuidString)) else {
                return nil
            }
            let rawLabel = parts.count > 1 ? String(parts[1]) : nil
            self = .bentoPreset(presetID: uuid, label: Self.normalizedLabel(rawLabel))
            return
        }

        if trimmed.hasPrefix("move-stage:") {
            let remainder = String(trimmed.dropFirst("move-stage:".count))
            let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let uuidString = parts.first,
                  let uuid = UUID(uuidString: String(uuidString)) else {
                return nil
            }
            let rawLabel = parts.count > 1 ? String(parts[1]) : nil
            self = .moveToStage(stageID: StageID(uuid), label: Self.normalizedLabel(rawLabel))
            return
        }

        if trimmed.hasPrefix("switch-stage:") {
            let remainder = String(trimmed.dropFirst("switch-stage:".count))
            let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let uuidString = parts.first,
                  let uuid = UUID(uuidString: String(uuidString)) else {
                return nil
            }
            let rawLabel = parts.count > 1 ? String(parts[1]) : nil
            self = .switchStage(stageID: StageID(uuid), label: Self.normalizedLabel(rawLabel))
            return
        }

        if trimmed.hasPrefix("user-action:") {
            let remainder = String(trimmed.dropFirst("user-action:".count))
            let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let uuidString = parts.first,
                  let uuid = UUID(uuidString: String(uuidString)) else {
                return nil
            }
            let rawLabel = parts.count > 1 ? String(parts[1]) : nil
            self = .userAction(actionID: uuid, label: Self.normalizedLabel(rawLabel))
            return
        }

        if let zone = SnapZone(rawValue: trimmed) {
            self = .snapZone(zone)
            return
        }

        if let action = ShortcutAction(rawValue: trimmed) {
            self = .shortcut(action)
            return
        }

        return nil
    }

    public var displayTitle: String {
        switch self {
        case let .snapZone(zone):
            return zone.displayTitle
        case let .shortcut(action):
            return action.displayTitle
        case let .bentoPreset(_, label):
            return Self.normalizedLabel(label) ?? "Grid Preset"
        case let .moveToStage(_, label):
            return Self.normalizedLabel(label) ?? "Move to Stage"
        case let .switchStage(_, label):
            return Self.normalizedLabel(label) ?? "Switch Stage"
        case let .userAction(_, label):
            return Self.normalizedLabel(label) ?? "User Action"
        case let .moveToPane(direction):
            switch direction {
            case .north: return "Move Up"
            case .northEast: return "Move Up-Right"
            case .east: return "Move Right"
            case .southEast: return "Move Down-Right"
            case .south: return "Move Down"
            case .southWest: return "Move Down-Left"
            case .west: return "Move Left"
            case .northWest: return "Move Up-Left"
            }
        case .togglePaneZoom:
            return "Zoom Pane"
        case .toggleNativeFullscreen:
            return "macOS Full Screen"
        case let .moveToDisplay(_, label):
            return Self.normalizedLabel(label) ?? "Move to Display"
        case .openWindowBehaviorPopover:
            return "Window Behavior…"
        case .openWindowStagesPicker:
            return "Show in Stages…"
        case .submenuOnly:
            return "Submenu"
        }
    }

    public var defaultSymbolName: String {
        switch self {
        case let .snapZone(zone):
            return zone.symbolName
        case .shortcut:
            return "command"
        case .bentoPreset:
            return "square.grid.2x2"
        case .moveToStage:
            return "arrow.right.square"
        case .switchStage:
            return "square.stack.3d.up"
        case .userAction:
            return "bolt.circle"
        case let .moveToPane(direction):
            switch direction {
            case .north: return "arrow.up"
            case .northEast: return "arrow.up.right"
            case .east: return "arrow.right"
            case .southEast: return "arrow.down.right"
            case .south: return "arrow.down"
            case .southWest: return "arrow.down.left"
            case .west: return "arrow.left"
            case .northWest: return "arrow.up.left"
            }
        case .togglePaneZoom:
            return "arrow.up.left.and.arrow.down.right"
        case .toggleNativeFullscreen:
            return "macwindow.on.rectangle"
        case .moveToDisplay:
            return "display"
        case .openWindowBehaviorPopover:
            return "slider.horizontal.3"
        case .openWindowStagesPicker:
            return "square.on.square"
        case .submenuOnly:
            return "ellipsis.circle"
        }
    }
}

/// A single radial sector (inner ring) or submenu wedge (outer ring) of `SnapWheelConfiguration`.
public struct SnapWheelSector: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var orderIndex: Int
    public var label: String
    public var iconName: String?
    public var action: SnapWheelActionTarget
    public var subItems: [SnapWheelSector]
    public var isEnabled: Bool
    public var disabledReason: String?
    public var localizationKeyOverride: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case orderIndex
        case label
        case iconName
        case action
        case subItems
        case isEnabled
        case disabledReason
        case localizationKeyOverride
    }

    public init(
        id: UUID = UUID(),
        orderIndex: Int = 0,
        label: String,
        iconName: String? = nil,
        action: SnapWheelActionTarget,
        subItems: [SnapWheelSector] = [],
        isEnabled: Bool = true,
        disabledReason: String? = nil,
        localizationKeyOverride: String? = nil
    ) {
        self.id = id
        self.orderIndex = orderIndex
        self.label = label
        self.iconName = iconName
        self.action = action
        self.subItems = subItems
        self.isEnabled = isEnabled
        self.disabledReason = disabledReason
        self.localizationKeyOverride = localizationKeyOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.orderIndex = try c.decode(Int.self, forKey: .orderIndex)
        self.label = try c.decode(String.self, forKey: .label)
        self.iconName = try c.decodeIfPresent(String.self, forKey: .iconName)
        self.action = try c.decode(SnapWheelActionTarget.self, forKey: .action)
        self.subItems = try c.decodeIfPresent([SnapWheelSector].self, forKey: .subItems) ?? []
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.disabledReason = try c.decodeIfPresent(String.self, forKey: .disabledReason)
        self.localizationKeyOverride = try c.decodeIfPresent(String.self, forKey: .localizationKeyOverride)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(orderIndex, forKey: .orderIndex)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(iconName, forKey: .iconName)
        try c.encode(action, forKey: .action)
        try c.encode(subItems, forKey: .subItems)
        if !isEnabled {
            try c.encode(isEnabled, forKey: .isEnabled)
        }
        try c.encodeIfPresent(disabledReason, forKey: .disabledReason)
        try c.encodeIfPresent(localizationKeyOverride, forKey: .localizationKeyOverride)
    }

    public init(record: SnapWheelSectorRecord) {
        let parsedAction = SnapWheelActionTarget(actionIdentifier: record.actionIdentifier) ?? .submenuOnly
        let sortedSubs = record.subItems
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(SnapWheelSector.init(record:))
        self.init(
            id: record.id,
            orderIndex: record.orderIndex,
            label: record.label,
            iconName: record.iconName,
            action: parsedAction,
            subItems: sortedSubs,
            localizationKeyOverride: record.localizationKeyOverride
        )
    }

    public var record: SnapWheelSectorRecord {
        let mappedSubs = subItems.enumerated().map { idx, item -> SnapWheelSectorRecord in
            var subRecord = item.record
            subRecord.orderIndex = idx
            return subRecord
        }
        return SnapWheelSectorRecord(
            id: id,
            orderIndex: orderIndex,
            label: label,
            iconName: iconName,
            actionIdentifier: action.actionIdentifier,
            subItems: mappedSubs,
            localizationKeyOverride: localizationKeyOverride
        )
    }

    public var effectiveSymbolName: String {
        if let iconName, !iconName.isEmpty {
            return iconName
        }
        return action.defaultSymbolName
    }

    public func localizedLabel(language: AppLanguage? = nil) -> String {
        if let overrideKey = localizationKeyOverride, !overrideKey.isEmpty {
            if overrideKey.hasPrefix("compound:") {
                let parts = overrideKey.dropFirst("compound:".count).split(separator: "|", maxSplits: 1)
                if parts.count == 2 {
                    let parentTitle = L10n.string(String(parts[0]), language: language)
                    let modeTitle = L10n.string(String(parts[1]), language: language)
                    return "\(parentTitle) (\(modeTitle))"
                }
            }
            return L10n.string(overrideKey, language: language, fallback: label)
        }
        if case let .bentoPreset(presetID, presetLabel) = action {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("• ") {
                let rawName = String(trimmed.dropFirst(2))
                let localized = L10n.localizedPresetName(id: presetID, fallbackName: rawName, language: language)
                if localized != rawName {
                    return "• \(localized)"
                }
            } else {
                let candidateName = presetLabel ?? trimmed
                let localized = L10n.localizedPresetName(id: presetID, fallbackName: candidateName, language: language)
                if localized != candidateName {
                    return localized
                }
            }
        }
        if localizationKeyOverride == nil,
           let key = Self.builtInLocalizationKeys[id],
           Self.builtInDefaultLabels[id] == label || Self.builtInLegacyLabels[id]?.contains(label) == true {
            return L10n.string(key, language: language, fallback: label)
        }
        return label
    }

    private static let builtInLegacyLabels: [UUID: Set<String>] = [
        UUID(uuidString: "51000000-0000-4000-8000-000000001073")!: ["Stages Bar"],
        UUID(uuidString: "51000000-0000-4000-8000-000000001082")!: ["Bento Box"],
        UUID(uuidString: "50000000-0000-4000-8000-000000000402")!: ["Bento Trio"]
    ]

    private static let builtInLocalizationSpecs: [UUID: (key: String, defaultLabel: String)] = {
        func uuid(_ suffix: String, prefix: String = "51000000-0000-4000-8000-") -> UUID {
            UUID(uuidString: prefix + suffix)!
        }
        return [
            // twoRingPreset inner sectors
            uuid("000000000001"): ("snap_zone.topHalf", "Top Half"),
            uuid("000000000002"): ("snapwheel.sector.top_right", "Top Right"),
            uuid("000000000003"): ("snap_zone.rightHalf", "Right Half"),
            uuid("000000000004"): ("snapwheel.sector.bottom_right", "Bottom Right"),
            uuid("000000000005"): ("snap_zone.bottomHalf", "Bottom Half"),
            uuid("000000000006"): ("snapwheel.sector.bottom_left", "Bottom Left"),
            uuid("000000000007"): ("snap_zone.leftHalf", "Left Half"),
            uuid("000000000008"): ("snapwheel.sector.top_left", "Top Left"),
            // twoRingPreset outer sectors & sub-items
            uuid("000000000101"): ("snap_zone.maximize", "Maximize"),
            uuid("000000000102"): ("snapwheel.sector.proportions_menu", "Proportions…"),
            uuid("000000001021"): ("snap_zone.leftThird", "Left Third"),
            uuid("000000001022"): ("snap_zone.centerThird", "Center Third"),
            uuid("000000001023"): ("snap_zone.rightThird", "Right Third"),
            uuid("000000001024"): ("snapwheel.sector.left_two_thirds", "Left 2/3"),
            uuid("000000001025"): ("snapwheel.sector.right_two_thirds", "Right 2/3"),
            uuid("000000001026"): ("snapwheel.sector.almost_max", "Almost Max"),
            uuid("000000001027"): ("snap_zone.center", "Center"),
            uuid("000000001028"): ("snapwheel.sector.toggle_float", "Toggle Float"),
            uuid("000000001029"): ("shortcut.action.undoLayout", "Undo Layout"),
            uuid("000000001030"): ("snapwheel.sector.next_display", "Next Display"),
            uuid("000000001031"): ("snapwheel.sector.prev_display", "Prev Display"),
            uuid("000000001032"): ("snapwheel.sector.minimize", "Minimize"),
            uuid("000000001033"): ("snapwheel.sector.close_window", "Close Window"),
            uuid("000000001034"): ("window_behavior.menu_item", "Window Behavior…"),
            uuid("000000000103"): ("snapwheel.sector.window_menu", "Window…"),
            uuid("000000000104"): ("snapwheel.sector.move_to_stage_menu", "Move to Stage…"),
            uuid("000000001041"): ("snapwheel.sector.next_stage", "Next Stage"),
            uuid("000000001042"): ("snapwheel.sector.prev_stage", "Previous Stage"),
            uuid("000000001043"): ("snapwheel.sector.stage_1", "Stage 1"),
            uuid("000000001044"): ("snapwheel.sector.stage_2", "Stage 2"),
            uuid("000000001045"): ("snapwheel.sector.stage_3", "Stage 3"),
            uuid("000000001046"): ("snapwheel.sector.new_stage", "New Stage"),
            uuid("000000000105"): ("snapwheel.sector.switch_stage_menu", "Switch Stage…"),
            uuid("000000001051"): ("snapwheel.sector.stage_1", "Stage 1"),
            uuid("000000001052"): ("snapwheel.sector.stage_2", "Stage 2"),
            uuid("000000001053"): ("snapwheel.sector.stage_3", "Stage 3"),
            uuid("000000001054"): ("snapwheel.sector.stage_4", "Stage 4"),
            uuid("000000001055"): ("snapwheel.sector.stage_5", "Stage 5"),
            uuid("000000001056"): ("snapwheel.sector.next_stage", "Next Stage"),
            uuid("000000001057"): ("snapwheel.sector.prev_stage", "Previous Stage"),
            uuid("000000001058"): ("snapwheel.sector.new_stage", "New Stage"),
            uuid("000000000106"): ("shortcut.action.openSettings", "Open Settings"),
            uuid("000000000107"): ("snapwheel.sector.workspaces_ai_menu", "Workspaces & AI…"),
            uuid("000000001071"): ("aistaging.title", "AI Staging"),
            uuid("000000001072"): ("snapwheel.sector.save_workspace", "Save Workspace"),
            uuid("000000001073"): ("snapwheel.sector.stages_bar", "StageStrip"),
            uuid("000000001074"): ("snapwheel.sector.switcher", "Switcher"),
            uuid("000000000108"): ("snapwheel.sector.layout_presets_menu", "Layout & Presets…"),
            uuid("000000001081"): ("mode.native", "macOS Native"),
            uuid("000000001082"): ("mode.bento_box", "TileGrid"),
            uuid("000000001083"): ("mode.tabstack", "TabStack"),
            uuid("000000001084"): ("snapwheel.sector.cycle_mode", "Cycle Mode"),
            uuid("000000001085"): ("snapwheel.sector.retile", "Retile"),
            // defaultPreset sectors & sub-items
            uuid("000000000001", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.top_max", "Top / Max"),
            uuid("000000000101", prefix: "50000000-0000-4000-8000-"): ("snap_zone.maximize", "Maximize"),
            uuid("000000000102", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.almost_max", "Almost Max"),
            uuid("000000000103", prefix: "50000000-0000-4000-8000-"): ("snap_zone.topHalf", "Top Half"),
            uuid("000000000002", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.top_right", "Top Right"),
            uuid("000000000201", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.top_right", "Top Right"),
            uuid("000000000202", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.next_stage", "Next Stage"),
            uuid("000000000003", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.right", "Right"),
            uuid("000000000301", prefix: "50000000-0000-4000-8000-"): ("snap_zone.rightHalf", "Right Half"),
            uuid("000000000302", prefix: "50000000-0000-4000-8000-"): ("snap_zone.rightThird", "Right Third"),
            uuid("000000000303", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.right_two_thirds", "Right 2/3"),
            uuid("000000000004", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bottom_right", "Bottom Right"),
            uuid("000000000401", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bottom_right", "Bottom Right"),
            uuid("000000000402", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bento_trio", "Grid Trio"),
            uuid("000000000403", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.retile", "Retile"),
            uuid("000000000005", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bottom_center", "Bottom / Center"),
            uuid("000000000501", prefix: "50000000-0000-4000-8000-"): ("snap_zone.center", "Center"),
            uuid("000000000502", prefix: "50000000-0000-4000-8000-"): ("snap_zone.centerThird", "Center Third"),
            uuid("000000000503", prefix: "50000000-0000-4000-8000-"): ("snap_zone.bottomHalf", "Bottom Half"),
            uuid("000000000006", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bottom_left", "Bottom Left"),
            uuid("000000000601", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.bottom_left", "Bottom Left"),
            uuid("000000000602", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.dual_split", "Dual Split"),
            uuid("000000000603", prefix: "50000000-0000-4000-8000-"): ("shortcut.action.undoLayout", "Undo Layout"),
            uuid("000000000007", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.left", "Left"),
            uuid("000000000701", prefix: "50000000-0000-4000-8000-"): ("snap_zone.leftHalf", "Left Half"),
            uuid("000000000702", prefix: "50000000-0000-4000-8000-"): ("snap_zone.leftThird", "Left Third"),
            uuid("000000000703", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.left_two_thirds", "Left 2/3"),
            uuid("000000000008", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.top_left", "Top Left"),
            uuid("000000000801", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.top_left", "Top Left"),
            uuid("000000000802", prefix: "50000000-0000-4000-8000-"): ("snapwheel.sector.toggle_float", "Toggle Float"),
            // AppContainer dynamic stage action entries
            uuid("000000000001", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.next_stage", "Next Stage"),
            uuid("000000000002", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.prev_stage", "Previous Stage"),
            uuid("000000000003", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.new_stage", "New Stage"),
            uuid("000000000004", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.next_stage", "Next Stage"),
            uuid("000000000005", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.prev_stage", "Previous Stage"),
            uuid("000000000006", prefix: "52000000-0000-4000-8000-"): ("snapwheel.sector.new_stage", "New Stage")
        ]
    }()

    private static let builtInLocalizationKeys: [UUID: String] = builtInLocalizationSpecs.mapValues(\.key)
    private static let builtInDefaultLabels: [UUID: String] = builtInLocalizationSpecs.mapValues(\.defaultLabel)
}

/// Validation constraints enforced by `SnapWheelConfiguration`, `SnapWheelConfigStore`, and `SnapWheelLayoutEditor`.
public enum SnapWheelValidationError: Error, Sendable, Equatable, LocalizedError {
    case invalidSectorCount(Int)
    case invalidRadiiOrdering(deadZone: Double, inner: Double, outer: Double)
    case negativeDwellMilliseconds(Int)
    case emptyLabel(sectorID: UUID)
    case tooManySubItems(sectorID: UUID, count: Int)
    case submenuOnlyWithoutSubItems(sectorID: UUID)
    case nestedSubmenuOnlyNotAllowed(sectorID: UUID)

    public var errorDescription: String? {
        switch self {
        case let .invalidSectorCount(count):
            return String(
                format: L10n.string(
                    "snapwheel.error.invalid_sector_count",
                    fallback: "SnapDeck requires between 2 and 12 primary tiles (found %d)."
                ),
                count
            )
        case let .invalidRadiiOrdering(deadZone, inner, outer):
            return String(
                format: L10n.string(
                    "snapwheel.error.invalid_radii_ordering",
                    fallback: "Radii must satisfy 0 < dead zone (%.0f) < inner (%.0f) < outer (%.0f)."
                ),
                deadZone,
                inner,
                outer
            )
        case let .negativeDwellMilliseconds(ms):
            return String(
                format: L10n.string(
                    "snapwheel.error.negative_dwell",
                    fallback: "Anti-misfire dwell must be >= 0 ms (found %d)."
                ),
                ms
            )
        case let .emptyLabel(sectorID):
            return String(
                format: L10n.string(
                    "snapwheel.error.empty_label",
                    fallback: "Sector %@ must have a non-empty label."
                ),
                sectorID.uuidString
            )
        case let .tooManySubItems(sectorID, count):
            return String(
                format: L10n.string(
                    "snapwheel.error.too_many_subitems",
                    fallback: "Sector %@ exceeds maximum of %d outer sub-items (found %d)."
                ),
                sectorID.uuidString,
                SnapWheelConfiguration.maxSubItemCount,
                count
            )
        case let .submenuOnlyWithoutSubItems(sectorID):
            return String(
                format: L10n.string(
                    "snapwheel.error.submenu_empty",
                    fallback: "Submenu-only sector %@ must contain at least one outer sub-item."
                ),
                sectorID.uuidString
            )
        case let .nestedSubmenuOnlyNotAllowed(sectorID):
            return String(
                format: L10n.string(
                    "snapwheel.error.nested_submenu",
                    fallback: "Outer sub-item %@ cannot use submenu-only action."
                ),
                sectorID.uuidString
            )
        }
    }
}

/// Interaction trigger behavior for `SnapWheel`: release-to-commit (`hold`) vs click-to-commit (`toggle`).
public enum SnapWheelTriggerMode: String, Codable, Sendable, CaseIterable, Equatable {
    case hold
    case toggle
}

/// Complete runtime configuration for `SnapWheel`, mapping cleanly to/from `SnapWheelConfigRecord`.
public struct SnapWheelConfiguration: Codable, Sendable, Equatable {
    public static let minSectorCount = 2
    public static let maxSectorCount = 12
    public static let maxSubItemCount = 16

    public var triggerShortcut: String?
    public var enableHaptics: Bool {
        didSet {
            if enableHaptics && hapticStrength == .off {
                hapticStrength = .medium
            } else if !enableHaptics && hapticStrength != .off {
                hapticStrength = .off
            }
        }
    }
    public var hapticStrength: SnapWheelHapticStrength {
        didSet {
            let shouldEnable = hapticStrength != .off
            if enableHaptics != shouldEnable {
                enableHaptics = shouldEnable
            }
        }
    }
    public var stylePreset: SnapWheelStylePreset
    public var middleClickTriggerEnabled: Bool
    public var ctrlOptRightClickTriggerEnabled: Bool
    public var triggerMode: SnapWheelTriggerMode
    public var deadZoneRadius: CGFloat
    public var innerRingRadius: CGFloat
    public var outerRingRadius: CGFloat
    public var antiMisfireDwellMilliseconds: Int
    public var maxAngularSweepVelocityRadPerSec: Double
    public var radialIntentRatio: Double
    public var ringHysteresisWidth: CGFloat
    public var sectors: [SnapWheelSector]
    /// Optional second concentric ring (between `innerRingRadius` and `outerRingRadius`). Empty = legacy single ring.
    public var outerSectors: [SnapWheelSector]
    /// Radial thickness of the submenu fan drawn beyond `outerRingRadius` when `outerSectors` is non-empty.
    public var submenuBandWidth: CGFloat
    /// Optional custom HEX palette for inner/outer rings and specular accent highlight (P2-2).
    public var customPalette: SnapWheelCustomPalette?
    /// Additional multi-trigger recorder specs (P2-2).
    public var triggers: [SnapWheelTriggerSpec]

    /// Radius of the core wheel before any dynamic outer submenu fan expands.
    public var baseRingRadius: CGFloat {
        outerSectors.isEmpty ? innerRingRadius : outerRingRadius
    }

    /// Radius of the full interactive wheel (including the submenu fan for two-ring configurations).
    public var wheelExtentRadius: CGFloat {
        outerSectors.isEmpty ? outerRingRadius : outerRingRadius + submenuBandWidth
    }

    public init(
        triggerShortcut: String? = "⌥Space",
        enableHaptics: Bool = true,
        hapticStrength: SnapWheelHapticStrength? = nil,
        stylePreset: SnapWheelStylePreset = .glass,
        middleClickTriggerEnabled: Bool = true,
        ctrlOptRightClickTriggerEnabled: Bool = true,
        deadZoneRadius: CGFloat = 28.0,
        innerRingRadius: CGFloat = 72.0,
        outerRingRadius: CGFloat = 160.0,
        antiMisfireDwellMilliseconds: Int = 90,
        maxAngularSweepVelocityRadPerSec: Double = 4.5,
        radialIntentRatio: Double = 1.15,
        ringHysteresisWidth: CGFloat = 6.0,
        sectors: [SnapWheelSector] = SnapWheelConfiguration.defaultPreset.sectors,
        outerSectors: [SnapWheelSector] = [],
        submenuBandWidth: CGFloat = 64.0,
        triggerMode: SnapWheelTriggerMode = .toggle,
        customPalette: SnapWheelCustomPalette? = nil,
        triggers: [SnapWheelTriggerSpec] = []
    ) {
        let resolvedStrength = hapticStrength ?? (enableHaptics ? .medium : .off)
        self.triggerShortcut = triggerShortcut
        self.enableHaptics = resolvedStrength != .off
        self.hapticStrength = resolvedStrength
        self.stylePreset = stylePreset
        self.middleClickTriggerEnabled = middleClickTriggerEnabled
        self.ctrlOptRightClickTriggerEnabled = ctrlOptRightClickTriggerEnabled
        self.triggerMode = triggerMode
        self.deadZoneRadius = deadZoneRadius
        self.innerRingRadius = innerRingRadius
        self.outerRingRadius = outerRingRadius
        self.antiMisfireDwellMilliseconds = antiMisfireDwellMilliseconds
        self.maxAngularSweepVelocityRadPerSec = maxAngularSweepVelocityRadPerSec
        self.radialIntentRatio = radialIntentRatio
        self.ringHysteresisWidth = ringHysteresisWidth
        self.sectors = sectors
        self.outerSectors = outerSectors
        self.submenuBandWidth = submenuBandWidth
        self.customPalette = customPalette
        self.triggers = triggers
    }

    private enum CodingKeys: String, CodingKey {
        case triggerShortcut
        case enableHaptics
        case hapticStrength
        case stylePreset
        case middleClickTriggerEnabled
        case ctrlOptRightClickTriggerEnabled
        case triggerMode
        case deadZoneRadius
        case innerRingRadius
        case outerRingRadius
        case antiMisfireDwellMilliseconds
        case maxAngularSweepVelocityRadPerSec
        case radialIntentRatio
        case ringHysteresisWidth
        case sectors
        case outerSectors
        case submenuBandWidth
        case customPalette
        case triggers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let triggerShortcut = try container.decodeIfPresent(String.self, forKey: .triggerShortcut)
        let enableHaptics = try container.decode(Bool.self, forKey: .enableHaptics)
        let hapticStrength = try container.decodeIfPresent(SnapWheelHapticStrength.self, forKey: .hapticStrength)
        let stylePreset = try container.decode(SnapWheelStylePreset.self, forKey: .stylePreset)
        let middleClickTriggerEnabled = try container.decode(Bool.self, forKey: .middleClickTriggerEnabled)
        let ctrlOptRightClickTriggerEnabled = try container.decode(Bool.self, forKey: .ctrlOptRightClickTriggerEnabled)
        let triggerMode = try container.decodeIfPresent(SnapWheelTriggerMode.self, forKey: .triggerMode) ?? .toggle
        let deadZoneRadius = try container.decode(CGFloat.self, forKey: .deadZoneRadius)
        let innerRingRadius = try container.decode(CGFloat.self, forKey: .innerRingRadius)
        let outerRingRadius = try container.decode(CGFloat.self, forKey: .outerRingRadius)
        let antiMisfireDwellMilliseconds = try container.decode(Int.self, forKey: .antiMisfireDwellMilliseconds)
        let maxAngularSweepVelocityRadPerSec = try container.decode(Double.self, forKey: .maxAngularSweepVelocityRadPerSec)
        let radialIntentRatio = try container.decode(Double.self, forKey: .radialIntentRatio)
        let ringHysteresisWidth = try container.decode(CGFloat.self, forKey: .ringHysteresisWidth)
        let sectors = try container.decode([SnapWheelSector].self, forKey: .sectors)
        let outerSectors = try container.decodeIfPresent([SnapWheelSector].self, forKey: .outerSectors) ?? []
        let submenuBandWidth = try container.decodeIfPresent(CGFloat.self, forKey: .submenuBandWidth) ?? 64.0
        let customPalette = try container.decodeIfPresent(SnapWheelCustomPalette.self, forKey: .customPalette)
        let triggers = try container.decodeIfPresent([SnapWheelTriggerSpec].self, forKey: .triggers) ?? []
        self.init(
            triggerShortcut: triggerShortcut,
            enableHaptics: enableHaptics,
            hapticStrength: hapticStrength,
            stylePreset: stylePreset,
            middleClickTriggerEnabled: middleClickTriggerEnabled,
            ctrlOptRightClickTriggerEnabled: ctrlOptRightClickTriggerEnabled,
            deadZoneRadius: deadZoneRadius,
            innerRingRadius: innerRingRadius,
            outerRingRadius: outerRingRadius,
            antiMisfireDwellMilliseconds: antiMisfireDwellMilliseconds,
            maxAngularSweepVelocityRadPerSec: maxAngularSweepVelocityRadPerSec,
            radialIntentRatio: radialIntentRatio,
            ringHysteresisWidth: ringHysteresisWidth,
            sectors: sectors,
            outerSectors: outerSectors,
            submenuBandWidth: submenuBandWidth,
            triggerMode: triggerMode,
            customPalette: customPalette,
            triggers: triggers
        )
    }

    public init(record: SnapWheelConfigRecord) {
        let mappedSectors = record.sectors
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(SnapWheelSector.init(record:))
        let palette: SnapWheelCustomPalette?
        if let innerHex = record.customInnerRingHex,
           let outerHex = record.customOuterRingHex,
           let accentHex = record.customAccentHex {
            palette = SnapWheelCustomPalette(
                innerRingHex: innerHex,
                outerRingHex: outerHex,
                accentHighlightHex: accentHex
            )
        } else {
            palette = nil
        }
        let parsedStrength = record.hapticStrengthRawValue.flatMap(SnapWheelHapticStrength.init(rawValue:))
        self.init(
            triggerShortcut: record.triggerShortcut,
            enableHaptics: record.enableHaptics,
            hapticStrength: parsedStrength,
            stylePreset: SnapWheelStylePreset(rawValue: record.stylePresetRawValue) ?? .glass,
            middleClickTriggerEnabled: record.middleClickTriggerEnabled,
            ctrlOptRightClickTriggerEnabled: record.ctrlOptRightClickTriggerEnabled,
            deadZoneRadius: CGFloat(record.deadZoneRadius),
            innerRingRadius: CGFloat(record.innerRingRadius),
            outerRingRadius: CGFloat(record.outerRingRadius),
            antiMisfireDwellMilliseconds: record.antiMisfireDwellMilliseconds,
            sectors: mappedSectors.isEmpty ? Self.defaultPreset.sectors : mappedSectors,
            outerSectors: record.outerSectors
                .sorted { $0.orderIndex < $1.orderIndex }
                .map(SnapWheelSector.init(record:)),
            submenuBandWidth: CGFloat(record.submenuBandWidth),
            triggerMode: SnapWheelTriggerMode(rawValue: record.triggerModeRawValue) ?? .toggle,
            customPalette: palette
        )
    }

    public func toRecord(updatedAt: Date = Date()) -> SnapWheelConfigRecord {
        let indexedSectors = sectors.enumerated().map { idx, sector -> SnapWheelSectorRecord in
            var rec = sector.record
            rec.orderIndex = idx
            return rec
        }
        let indexedOuterSectors = outerSectors.enumerated().map { idx, sector -> SnapWheelSectorRecord in
            var rec = sector.record
            rec.orderIndex = idx
            return rec
        }
        return SnapWheelConfigRecord(
            schemaVersion: SnapWheelConfigRecord.currentSchemaVersion,
            updatedAt: updatedAt,
            triggerShortcut: triggerShortcut,
            enableHaptics: enableHaptics,
            innerRingRadius: Double(innerRingRadius),
            outerRingRadius: Double(outerRingRadius),
            antiMisfireDwellMilliseconds: antiMisfireDwellMilliseconds,
            sectors: indexedSectors,
            outerSectors: indexedOuterSectors,
            stylePresetRawValue: stylePreset.rawValue,
            middleClickTriggerEnabled: middleClickTriggerEnabled,
            ctrlOptRightClickTriggerEnabled: ctrlOptRightClickTriggerEnabled,
            triggerModeRawValue: triggerMode.rawValue,
            deadZoneRadius: Double(deadZoneRadius),
            submenuBandWidth: Double(submenuBandWidth),
            customInnerRingHex: customPalette?.innerRingHex,
            customOuterRingHex: customPalette?.outerRingHex,
            customAccentHex: customPalette?.accentHighlightHex,
            hapticStrengthRawValue: hapticStrength.rawValue
        )
    }

    public func validate() -> [SnapWheelValidationError] {
        var errors: [SnapWheelValidationError] = []

        if sectors.count < Self.minSectorCount || sectors.count > Self.maxSectorCount {
            errors.append(.invalidSectorCount(sectors.count))
        }

        let radiiFinite = deadZoneRadius.isFinite && innerRingRadius.isFinite && outerRingRadius.isFinite
        if !radiiFinite || !(deadZoneRadius > 0 && deadZoneRadius < innerRingRadius && innerRingRadius < outerRingRadius) {
            errors.append(.invalidRadiiOrdering(
                deadZone: Double(deadZoneRadius),
                inner: Double(innerRingRadius),
                outer: Double(outerRingRadius)
            ))
        }

        if antiMisfireDwellMilliseconds < 0 {
            errors.append(.negativeDwellMilliseconds(antiMisfireDwellMilliseconds))
        }

        for sector in sectors {
            if sector.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append(.emptyLabel(sectorID: sector.id))
            }
            if sector.subItems.count > Self.maxSubItemCount {
                errors.append(.tooManySubItems(sectorID: sector.id, count: sector.subItems.count))
            }
            if sector.action == .submenuOnly && sector.subItems.isEmpty {
                errors.append(.submenuOnlyWithoutSubItems(sectorID: sector.id))
            }
            for sub in sector.subItems {
                if sub.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append(.emptyLabel(sectorID: sub.id))
                }
                if sub.action == .submenuOnly {
                    errors.append(.nestedSubmenuOnlyNotAllowed(sectorID: sub.id))
                }
            }
        }

        if outerSectors.count > Self.maxSectorCount {
            errors.append(.invalidSectorCount(outerSectors.count))
        }
        for sector in outerSectors {
            if sector.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append(.emptyLabel(sectorID: sector.id))
            }
            if sector.subItems.count > Self.maxSubItemCount {
                errors.append(.tooManySubItems(sectorID: sector.id, count: sector.subItems.count))
            }
            if sector.action == .submenuOnly && sector.subItems.isEmpty {
                errors.append(.submenuOnlyWithoutSubItems(sectorID: sector.id))
            }
            for sub in sector.subItems {
                if sub.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append(.emptyLabel(sectorID: sub.id))
                }
                if sub.action == .submenuOnly {
                    errors.append(.nestedSubmenuOnlyNotAllowed(sectorID: sub.id))
                }
            }
        }

        return errors
    }

    /// Labels of the legacy single-ring default preset; used to upgrade untouched stored configs to `twoRingPreset`.
    public static let legacyDefaultInnerLabels: [String] = [
        "Top / Max", "Top Right", "Right", "Bottom Right", "Bottom / Center", "Bottom Left", "Left", "Top Left"
    ]

    public static let moveToStageSubmenuSectorID = UUID(uuidString: "51000000-0000-4000-8000-000000000104")!
    public static let switchStageSubmenuSectorID = UUID(uuidString: "51000000-0000-4000-8000-000000000105")!

    fileprivate static let legacyPre234OuterLabels = [
        "Maximize", "Almost Maximize", "Thirds", "Move to Stage",
        "Center", "Window Mode", "More Actions", "AI Staging"
    ]
    fileprivate static let legacyV234OuterLabels = [
        "Maximize", "More Actions…", "Retile", "Move to Stage…",
        "Switch Stage…", "Open Settings", "Workspaces & AI…", "Window Modes…"
    ]

    /// Two orthogonal decks: inner 8-way geometric snap zones and
    /// 8 non-overlapping outer action tiles (Maximize, Proportions…, Window…, Move to Stage…,
    /// Switch Stage…, Layout & Presets…, Workspaces & AI…, Open Settings). Index 0 is top-left / 12 o'clock.
    public static var twoRingPreset: SnapWheelConfiguration {
        func leaf(_ n: Int, _ label: String, _ icon: String?, _ action: SnapWheelActionTarget, order: Int, l10nKey: String? = nil) -> SnapWheelSector {
            SnapWheelSector(
                id: UUID(uuidString: String(format: "51000000-0000-4000-8000-%012d", n))!,
                orderIndex: order,
                label: label,
                iconName: icon,
                action: action,
                localizationKeyOverride: l10nKey
            )
        }
        func snapLeaf(_ n: Int, _ label: String, _ zone: SnapZone, order: Int) -> SnapWheelSector {
            leaf(n, label, zone.symbolName, .snapZone(zone), order: order)
        }

        let inner: [SnapWheelSector] = [
            snapLeaf(1, "Top Half", .topHalf, order: 0),
            snapLeaf(2, "Top Right", .topRightQuarter, order: 1),
            snapLeaf(3, "Right Half", .rightHalf, order: 2),
            snapLeaf(4, "Bottom Right", .bottomRightQuarter, order: 3),
            snapLeaf(5, "Bottom Half", .bottomHalf, order: 4),
            snapLeaf(6, "Bottom Left", .bottomLeftQuarter, order: 5),
            snapLeaf(7, "Left Half", .leftHalf, order: 6),
            snapLeaf(8, "Top Left", .topLeftQuarter, order: 7)
        ]

        let outer: [SnapWheelSector] = [
            snapLeaf(101, "Maximize", .maximize, order: 0),
            SnapWheelSector(
                id: UUID(uuidString: "51000000-0000-4000-8000-000000000102")!,
                orderIndex: 1,
                label: "Proportions…",
                iconName: "rectangle.split.3x1",
                action: .submenuOnly,
                subItems: [
                    snapLeaf(1021, "Left Third", .leftThird, order: 0),
                    snapLeaf(1022, "Center Third", .centerThird, order: 1),
                    snapLeaf(1023, "Right Third", .rightThird, order: 2),
                    snapLeaf(1024, "Left 2/3", .leftTwoThirds, order: 3),
                    snapLeaf(1025, "Right 2/3", .rightTwoThirds, order: 4)
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "51000000-0000-4000-8000-000000000103")!,
                orderIndex: 2,
                label: "Window…",
                iconName: "macwindow",
                action: .submenuOnly,
                subItems: [
                    leaf(1028, "Toggle Float", "macwindow.on.rectangle", .shortcut(.toggleWindowFloat), order: 0),
                    leaf(1034, "Window Behavior…", "slider.horizontal.3", .openWindowBehaviorPopover, order: 1, l10nKey: "window_behavior.menu_item"),
                    leaf(1030, "Next Display", "display", .shortcut(.moveWindowToNextDisplay), order: 2),
                    leaf(1031, "Prev Display", "display.trianglebadge.exclamationmark", .shortcut(.moveWindowToPreviousDisplay), order: 3),
                    leaf(1029, "Undo Layout", "arrow.uturn.backward", .shortcut(.undoLayout), order: 4),
                    leaf(1032, "Minimize", "minus.circle", .shortcut(.minimizeFocusedWindow), order: 5),
                    leaf(1033, "Close Window", "xmark.circle", .shortcut(.closeFocusedWindow), order: 6)
                ]
            ),
            SnapWheelSector(
                id: moveToStageSubmenuSectorID,
                orderIndex: 3,
                label: "Move to Stage…",
                iconName: "arrow.right.square",
                action: .submenuOnly,
                subItems: [
                    leaf(1041, "Next Stage", "arrow.right.circle", .shortcut(.moveFocusedWindowToNextStage), order: 0),
                    leaf(1042, "Previous Stage", "arrow.left.circle", .shortcut(.moveFocusedWindowToPreviousStage), order: 1),
                    leaf(1043, "Stage 1", "1.circle", .shortcut(.moveFocusedWindowToStage1), order: 2),
                    leaf(1044, "Stage 2", "2.circle", .shortcut(.moveFocusedWindowToStage2), order: 3),
                    leaf(1045, "Stage 3", "3.circle", .shortcut(.moveFocusedWindowToStage3), order: 4),
                    leaf(1046, "New Stage", "plus.circle", .shortcut(.moveFocusedWindowToNewStage), order: 5)
                ]
            ),
            SnapWheelSector(
                id: switchStageSubmenuSectorID,
                orderIndex: 4,
                label: "Switch Stage…",
                iconName: "square.stack.3d.up",
                action: .submenuOnly,
                subItems: [
                    leaf(1051, "Stage 1", "1.circle", .shortcut(.switchToStage1), order: 0),
                    leaf(1052, "Stage 2", "2.circle", .shortcut(.switchToStage2), order: 1),
                    leaf(1053, "Stage 3", "3.circle", .shortcut(.switchToStage3), order: 2),
                    leaf(1054, "Stage 4", "4.circle", .shortcut(.switchToStage4), order: 3),
                    leaf(1055, "Stage 5", "5.circle", .shortcut(.switchToStage5), order: 4),
                    leaf(1056, "Next Stage", "arrow.right.circle", .shortcut(.nextStage), order: 5),
                    leaf(1057, "Previous Stage", "arrow.left.circle", .shortcut(.previousStage), order: 6),
                    leaf(1058, "New Stage", "plus.circle", .shortcut(.createStage), order: 7)
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "51000000-0000-4000-8000-000000000108")!,
                orderIndex: 5,
                label: "Layout & Presets…",
                iconName: "rectangle.3.group",
                action: .submenuOnly,
                subItems: [
                    leaf(1081, "macOS Native", "macwindow", .shortcut(.setModeNative), order: 0),
                    leaf(1082, "TileGrid", "rectangle.grid.2x2", .shortcut(.setModeBentoBox), order: 1),
                    leaf(1083, "TabStack", "rectangle.topthird.inset.filled", .shortcut(.setModeTabbedLayout), order: 2),
                    leaf(1085, "Retile", "arrow.triangle.2.circlepath", .shortcut(.retileStage), order: 3),
                    leaf(1084, "Cycle Mode", "arrow.2.circlepath", .shortcut(.cycleWindowMode), order: 4)
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "51000000-0000-4000-8000-000000000107")!,
                orderIndex: 6,
                label: "Workspaces & AI…",
                iconName: "sparkles",
                action: .submenuOnly,
                subItems: [
                    leaf(1071, "AI Staging", "sparkles", .shortcut(.openAIStaging), order: 0),
                    leaf(1072, "Save Workspace", "bookmark.circle", .shortcut(.saveCurrentWorkspace), order: 1),
                    leaf(1073, "StageStrip", "sidebar.left", .shortcut(.toggleStagesBar), order: 2),
                    leaf(1074, "Switcher", "rectangle.on.rectangle", .shortcut(.showSwitcher), order: 3)
                ]
            ),
            leaf(106, "Open Settings", "gearshape", .shortcut(.openSettings), order: 7)
        ]

        return SnapWheelConfiguration(
            triggerShortcut: "⌃⌥;",
            enableHaptics: true,
            stylePreset: .glass,
            middleClickTriggerEnabled: true,
            ctrlOptRightClickTriggerEnabled: true,
            deadZoneRadius: 28.0,
            innerRingRadius: 96.0,
            outerRingRadius: 170.0,
            antiMisfireDwellMilliseconds: 90,
            maxAngularSweepVelocityRadPerSec: 4.5,
            radialIntentRatio: 1.15,
            ringHysteresisWidth: 6.0,
            sectors: inner,
            outerSectors: outer,
            submenuBandWidth: 64.0
        )
    }

    /// Built-in 8-sector preset covering all 16 `SnapZone`s, key `ShortcutAction`s, and `BentoPreset`s.
    public static var defaultPreset: SnapWheelConfiguration {
        let sectors: [SnapWheelSector] = [
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000001")!,
                orderIndex: 0,
                label: "Top / Max",
                iconName: SnapZone.topHalf.symbolName,
                action: .snapZone(.topHalf),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000101")!,
                        orderIndex: 0,
                        label: "Maximize",
                        iconName: SnapZone.maximize.symbolName,
                        action: .snapZone(.maximize)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000102")!,
                        orderIndex: 1,
                        label: "Almost Max",
                        iconName: SnapZone.almostMaximize.symbolName,
                        action: .snapZone(.almostMaximize)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000103")!,
                        orderIndex: 2,
                        label: "Top Half",
                        iconName: SnapZone.topHalf.symbolName,
                        action: .snapZone(.topHalf)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000002")!,
                orderIndex: 1,
                label: "Top Right",
                iconName: SnapZone.topRightQuarter.symbolName,
                action: .snapZone(.topRightQuarter),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000201")!,
                        orderIndex: 0,
                        label: "Top Right",
                        iconName: SnapZone.topRightQuarter.symbolName,
                        action: .snapZone(.topRightQuarter)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000202")!,
                        orderIndex: 1,
                        label: "Next Stage",
                        iconName: "arrow.right.circle",
                        action: .shortcut(.nextStage)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000003")!,
                orderIndex: 2,
                label: "Right",
                iconName: SnapZone.rightHalf.symbolName,
                action: .snapZone(.rightHalf),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000301")!,
                        orderIndex: 0,
                        label: "Right Half",
                        iconName: SnapZone.rightHalf.symbolName,
                        action: .snapZone(.rightHalf)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000302")!,
                        orderIndex: 1,
                        label: "Right Third",
                        iconName: "third_right",
                        action: .snapZone(.rightThird)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000303")!,
                        orderIndex: 2,
                        label: "Right 2/3",
                        iconName: "two_thirds_right",
                        action: .snapZone(.rightTwoThirds)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000004")!,
                orderIndex: 3,
                label: "Bottom Right",
                iconName: SnapZone.bottomRightQuarter.symbolName,
                action: .snapZone(.bottomRightQuarter),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000401")!,
                        orderIndex: 0,
                        label: "Bottom Right",
                        iconName: SnapZone.bottomRightQuarter.symbolName,
                        action: .snapZone(.bottomRightQuarter)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000402")!,
                        orderIndex: 1,
                        label: "Grid Trio",
                        iconName: "rectangle.3.group",
                        action: .bentoPreset(
                            presetID: TabbedLayoutPresetStore.bentoTrioPresetID,
                            label: "Grid Trio (1+2)"
                        )
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000403")!,
                        orderIndex: 2,
                        label: "Retile",
                        iconName: "square.grid.2x2",
                        action: .shortcut(.retileStage)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000005")!,
                orderIndex: 4,
                label: "Bottom / Center",
                iconName: SnapZone.bottomHalf.symbolName,
                action: .snapZone(.bottomHalf),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000501")!,
                        orderIndex: 0,
                        label: "Center",
                        iconName: SnapZone.center.symbolName,
                        action: .snapZone(.center)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000502")!,
                        orderIndex: 1,
                        label: "Center Third",
                        iconName: "third_center",
                        action: .snapZone(.centerThird)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000503")!,
                        orderIndex: 2,
                        label: "Bottom Half",
                        iconName: SnapZone.bottomHalf.symbolName,
                        action: .snapZone(.bottomHalf)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000006")!,
                orderIndex: 5,
                label: "Bottom Left",
                iconName: SnapZone.bottomLeftQuarter.symbolName,
                action: .snapZone(.bottomLeftQuarter),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000601")!,
                        orderIndex: 0,
                        label: "Bottom Left",
                        iconName: SnapZone.bottomLeftQuarter.symbolName,
                        action: .snapZone(.bottomLeftQuarter)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000602")!,
                        orderIndex: 1,
                        label: "Dual Split",
                        iconName: "rectangle.split.2x1",
                        action: .bentoPreset(
                            presetID: TabbedLayoutPresetStore.dualSplitPresetID,
                            label: "Dual Split (50/50)"
                        )
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000603")!,
                        orderIndex: 2,
                        label: "Undo Layout",
                        iconName: "arrow.uturn.backward",
                        action: .shortcut(.undoLayout)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000007")!,
                orderIndex: 6,
                label: "Left",
                iconName: SnapZone.leftHalf.symbolName,
                action: .snapZone(.leftHalf),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000701")!,
                        orderIndex: 0,
                        label: "Left Half",
                        iconName: SnapZone.leftHalf.symbolName,
                        action: .snapZone(.leftHalf)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000702")!,
                        orderIndex: 1,
                        label: "Left Third",
                        iconName: "third_left",
                        action: .snapZone(.leftThird)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000703")!,
                        orderIndex: 2,
                        label: "Left 2/3",
                        iconName: "two_thirds_left",
                        action: .snapZone(.leftTwoThirds)
                    )
                ]
            ),
            SnapWheelSector(
                id: UUID(uuidString: "50000000-0000-4000-8000-000000000008")!,
                orderIndex: 7,
                label: "Top Left",
                iconName: SnapZone.topLeftQuarter.symbolName,
                action: .snapZone(.topLeftQuarter),
                subItems: [
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000801")!,
                        orderIndex: 0,
                        label: "Top Left",
                        iconName: SnapZone.topLeftQuarter.symbolName,
                        action: .snapZone(.topLeftQuarter)
                    ),
                    SnapWheelSector(
                        id: UUID(uuidString: "50000000-0000-4000-8000-000000000802")!,
                        orderIndex: 1,
                        label: "Toggle Float",
                        iconName: "macwindow.on.rectangle",
                        action: .shortcut(.toggleWindowFloat)
                    )
                ]
            )
        ]

        return SnapWheelConfiguration(
            triggerShortcut: "⌥Space",
            enableHaptics: true,
            deadZoneRadius: 28.0,
            innerRingRadius: 72.0,
            outerRingRadius: 160.0,
            antiMisfireDwellMilliseconds: 90,
            maxAngularSweepVelocityRadPerSec: 4.5,
            radialIntentRatio: 1.15,
            ringHysteresisWidth: 6.0,
            sectors: sectors
        )
    }
}

/// Errors thrown when saving invalid SnapWheel configurations.
public enum SnapWheelStoreError: Error, Sendable, Equatable, LocalizedError {
    case validationFailed([SnapWheelValidationError])

    public var errorDescription: String? {
        switch self {
        case let .validationFailed(errors):
            return errors.compactMap(\.errorDescription).joined(separator: " ")
        }
    }
}

/// Thread-safe persistent store for `snap-wheel.json` backed by `DurableFile` + `SnapWheelConfigRecord`.
public final class SnapWheelConfigStore: @unchecked Sendable {
    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let lock: OSAllocatedUnfairLock<SnapWheelConfiguration>
    private let configurationSubject = PassthroughSubject<SnapWheelConfiguration, Never>()
    /// Configuration used when no/invalid file exists and for `resetToDefaults`.
    private let fallbackConfiguration: SnapWheelConfiguration
    /// When set, stored single-ring configs (no `outerSectors`) are upgraded to this two-ring layout on load.
    private let legacyUpgradeTarget: SnapWheelConfiguration?

    public var configurationPublisher: AnyPublisher<SnapWheelConfiguration, Never> {
        configurationSubject.eraseToAnyPublisher()
    }

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        initialConfiguration: SnapWheelConfiguration = .defaultPreset,
        fallbackConfiguration: SnapWheelConfiguration = .defaultPreset,
        legacyUpgradeTarget: SnapWheelConfiguration? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.now = now
        self.fallbackConfiguration = fallbackConfiguration
        self.legacyUpgradeTarget = legacyUpgradeTarget
        self.lock = OSAllocatedUnfairLock(initialState: initialConfiguration)
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        initialConfiguration: SnapWheelConfiguration = .defaultPreset,
        fallbackConfiguration: SnapWheelConfiguration = .defaultPreset,
        legacyUpgradeTarget: SnapWheelConfiguration? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            fileURL: paths.snapWheelConfigURL,
            durableFile: durableFile,
            initialConfiguration: initialConfiguration,
            fallbackConfiguration: fallbackConfiguration,
            legacyUpgradeTarget: legacyUpgradeTarget,
            now: now
        )
    }

    public var configuration: SnapWheelConfiguration {
        lock.withLock { $0 }
    }

    @discardableResult
    public func load() throws -> DurableReadOutcome<SnapWheelConfigRecord> {
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            SnapWheelConfigRecord.self,
            from: fileURL
        )
        switch outcome {
        case let .loaded(record):
            var loaded = SnapWheelConfiguration(record: record)
            if let target = legacyUpgradeTarget, record.outerSectors.isEmpty {
                let innerLabels = loaded.sectors.map(\.label)
                if innerLabels == SnapWheelConfiguration.legacyDefaultInnerLabels {
                    var upgraded = target
                    upgraded.enableHaptics = loaded.enableHaptics
                    upgraded.hapticStrength = loaded.hapticStrength
                    upgraded.stylePreset = loaded.stylePreset
                    upgraded.middleClickTriggerEnabled = loaded.middleClickTriggerEnabled
                    upgraded.ctrlOptRightClickTriggerEnabled = loaded.ctrlOptRightClickTriggerEnabled
                    upgraded.antiMisfireDwellMilliseconds = loaded.antiMisfireDwellMilliseconds
                    upgraded.triggerMode = loaded.triggerMode
                    loaded = upgraded
                } else {
                    loaded.outerSectors = target.outerSectors
                    loaded.submenuBandWidth = target.submenuBandWidth
                    if loaded.outerRingRadius - loaded.innerRingRadius < 40 {
                        loaded.outerRingRadius = loaded.innerRingRadius + 74
                    }
                }
            } else if let target = legacyUpgradeTarget,
                      loaded.outerSectors.map(\.label) == SnapWheelConfiguration.legacyPre234OuterLabels
                          || loaded.outerSectors.map(\.label) == SnapWheelConfiguration.legacyV234OuterLabels {
                loaded.outerSectors = target.outerSectors
                loaded.submenuBandWidth = target.submenuBandWidth
            }
            let finalConfig = loaded
            let validationErrors = finalConfig.validate()
            if validationErrors.isEmpty {
                lock.withLock { $0 = finalConfig }
                configurationSubject.send(finalConfig)
                return outcome
            }
            let reason = validationErrors.compactMap(\.errorDescription).joined(separator: " ")
            let quarantineURL = try quarantineInvalidConfig(reason: reason)
            OpenStageLog.ui.warning(
                "Quarantined invalid snap-wheel.json to \(quarantineURL.path): \(reason)"
            )
            lock.withLock { $0 = fallbackConfiguration }
            configurationSubject.send(fallbackConfiguration)
            return .quarantined(quarantineURL: quarantineURL, reason: reason)
        case .missing:
            lock.withLock { $0 = fallbackConfiguration }
            configurationSubject.send(fallbackConfiguration)
            return outcome
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.ui.warning(
                "Quarantined corrupt snap-wheel.json to \(quarantineURL.path): \(reason)"
            )
            lock.withLock { $0 = fallbackConfiguration }
            configurationSubject.send(fallbackConfiguration)
            return outcome
        }
    }

    private func quarantineInvalidConfig(reason: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = formatter.string(from: now())
        let shortID = String(UUID().uuidString.prefix(8))
        let quarantineURL = fileURL.deletingLastPathComponent().appendingPathComponent(
            "\(fileURL.lastPathComponent).\(timestamp)-\(shortID).corrupt",
            isDirectory: false
        )
        do {
            try FileManager.default.moveItem(at: fileURL, to: quarantineURL)
            return quarantineURL
        } catch {
            throw DurableFileError.quarantineFailed(
                from: fileURL.path,
                to: quarantineURL.path,
                underlying: error.localizedDescription
            )
        }
    }

    public func save() throws {
        let current = lock.withLock { $0 }
        let errors = current.validate()
        guard errors.isEmpty else {
            throw SnapWheelStoreError.validationFailed(errors)
        }
        let record = current.toRecord(updatedAt: now())
        try durableFile.writeAtomically(record, to: fileURL)
    }

    public func update(_ newConfiguration: SnapWheelConfiguration, persist: Bool = true) throws {
        let errors = newConfiguration.validate()
        guard errors.isEmpty else {
            throw SnapWheelStoreError.validationFailed(errors)
        }
        lock.withLock { $0 = newConfiguration }
        if persist {
            try save()
        }
        configurationSubject.send(newConfiguration)
    }

    public func resetToDefaults(persist: Bool = true) throws {
        try update(fallbackConfiguration, persist: persist)
    }
}

// MARK: - Polar Geometry (12-o'clock clockwise)

/// Pure polar math for SnapWheel inner sectors and outer submenu arcs.
public enum SnapWheelGeometry: Sendable {
    public static let twoPi: Double = 2.0 * .pi

    /// Normalizes an angle in radians to `[0, 2π)`.
    public static func normalizeAngle(_ radians: Double) -> Double {
        guard radians.isFinite else { return 0 }
        let mod = radians.truncatingRemainder(dividingBy: twoPi)
        guard mod.isFinite else { return 0 }
        return mod >= 0 ? mod : mod + twoPi
    }

    /// Normalizes an angle difference in radians to `(-π, π]`.
    public static func normalizeSignedAngle(_ radians: Double) -> Double {
        var angle = normalizeAngle(radians)
        if angle > .pi {
            angle -= twoPi
        }
        return angle
    }

    /// Converts an AppKit offset (`+Y` up) relative to `center` into `(radius, angle)` where 12 o'clock = `0` increasing clockwise.
    public static func polarCoordinates(
        forLocalAppKitPoint point: CGPoint,
        center: CGPoint = .zero
    ) -> (radius: CGFloat, angleRadians: Double) {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let radius = CGFloat(hypot(dx, dy))
        let angle = normalizeAngle(atan2(dx, dy))
        return (radius, angle)
    }

    /// Converts a CG/AX offset (`+Y` down) relative to `center` into `(radius, angle)` where 12 o'clock = `0` increasing clockwise.
    public static func polarCoordinates(
        forLocalCGPoint point: CGPoint,
        center: CGPoint = .zero
    ) -> (radius: CGFloat, angleRadians: Double) {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let radius = CGFloat(hypot(dx, dy))
        let angle = normalizeAngle(atan2(dx, -dy))
        return (radius, angle)
    }

    public static func sectorAngularWidth(totalSectors: Int) -> Double {
        guard totalSectors > 0 else { return twoPi }
        return twoPi / Double(totalSectors)
    }

    public static func sectorCenterAngle(index: Int, totalSectors: Int) -> Double {
        guard totalSectors > 0 else { return 0 }
        let clamped = ((index % totalSectors) + totalSectors) % totalSectors
        return normalizeAngle(Double(clamped) * sectorAngularWidth(totalSectors: totalSectors))
    }

    public static func sectorAngleRange(index: Int, totalSectors: Int) -> (startAngle: Double, endAngle: Double) {
        let width = sectorAngularWidth(totalSectors: totalSectors)
        let center = sectorCenterAngle(index: index, totalSectors: totalSectors)
        return (center - width / 2.0, center + width / 2.0)
    }

    /// Maps an angle `[0, 2π)` (12 o'clock clockwise) to an inner sector index `0..<sectorCount`.
    public static func innerSectorIndex(angleRadians: Double, sectorCount: Int) -> Int {
        guard sectorCount > 1, angleRadians.isFinite else { return 0 }
        let width = sectorAngularWidth(totalSectors: sectorCount)
        let shifted = normalizeAngle(angleRadians + width / 2.0)
        guard shifted.isFinite, width > 0 else { return 0 }
        return min(sectorCount - 1, max(0, Int(floor(shifted / width))))
    }

    /// Total angular span for an outer submenu fan-out centered on a parent sector bisector.
    public static func outerSubmenuArcSpan(parentSectorCount: Int, subItemCount: Int) -> Double {
        guard subItemCount > 0 else { return 0 }
        let minSubAngle = twoPi / 12.0 // 30 degrees minimum per sub-wedge
        let parentWidth = sectorAngularWidth(totalSectors: max(1, parentSectorCount))
        return min(twoPi, max(parentWidth, Double(subItemCount) * minSubAngle))
    }

    public static func outerSubItemAngleRange(
        parentIndex: Int,
        parentCount: Int,
        subIndex: Int,
        subCount: Int
    ) -> (startAngle: Double, endAngle: Double, midAngle: Double) {
        guard subCount > 0 else { return (0, 0, 0) }
        let parentCenter = sectorCenterAngle(index: parentIndex, totalSectors: parentCount)
        let totalArc = outerSubmenuArcSpan(parentSectorCount: parentCount, subItemCount: subCount)
        let subWidth = totalArc / Double(subCount)
        let arcStart = parentCenter - totalArc / 2.0
        let start = arcStart + Double(subIndex) * subWidth
        let end = start + subWidth
        return (start, end, (start + end) / 2.0)
    }

    /// Resolves which outer sub-item index is targeted around `parentIndex`'s bisector.
    public static func outerSubItemIndex(
        angleRadians: Double,
        parentIndex: Int,
        parentCount: Int,
        subCount: Int,
        clampToNearestEdge: Bool = true
    ) -> Int? {
        guard subCount > 0, angleRadians.isFinite else { return nil }
        if subCount == 1 { return 0 }

        let parentCenter = sectorCenterAngle(index: parentIndex, totalSectors: parentCount)
        let totalArc = outerSubmenuArcSpan(parentSectorCount: parentCount, subItemCount: subCount)
        let halfArc = totalArc / 2.0
        let delta = normalizeSignedAngle(angleRadians - parentCenter)

        if abs(delta) <= halfArc {
            let normalized = (delta + halfArc) / totalArc
            guard normalized.isFinite else { return 0 }
            return min(subCount - 1, max(0, Int(floor(normalized * Double(subCount)))))
        }

        guard clampToNearestEdge else { return nil }
        return delta < 0 ? 0 : (subCount - 1)
    }
}

// MARK: - Anti-Misfire Trajectory State Machine

/// Current selection ring & sector state produced by `SnapWheelTrajectoryGuard`.
public enum SnapWheelSelectionState: Sendable, Equatable {
    case deadZone
    case innerSector(index: Int, enteredAt: TimeInterval, submenuArmed: Bool)
    case outerSubmenu(parentIndex: Int, subIndex: Int?, lockedAt: TimeInterval)
    /// Two-ring configurations: pointer is over the second (outer) ring sector.
    case outerRing(index: Int, enteredAt: TimeInterval, submenuArmed: Bool)
    /// Two-ring configurations: submenu fan of an outer-ring sector is locked.
    case outerRingSubmenu(parentIndex: Int, subIndex: Int?, lockedAt: TimeInterval)

    public var isDeadZone: Bool {
        if case .deadZone = self { return true }
        return false
    }

    public var activeInnerIndex: Int? {
        switch self {
        case .deadZone: return nil
        case let .innerSector(index, _, _): return index
        case let .outerSubmenu(parentIndex, _, _): return parentIndex
        case .outerRing, .outerRingSubmenu: return nil
        }
    }

    /// Index into `SnapWheelConfiguration.outerSectors` when the second ring is active.
    public var activeOuterRingIndex: Int? {
        switch self {
        case let .outerRing(index, _, _): return index
        case let .outerRingSubmenu(parentIndex, _, _): return parentIndex
        default: return nil
        }
    }

    public var activeSubIndex: Int? {
        switch self {
        case let .outerSubmenu(_, subIndex, _): return subIndex
        case let .outerRingSubmenu(_, subIndex, _): return subIndex
        default: return nil
        }
    }

    public func isSubmenuExpanded(for configuration: SnapWheelConfiguration) -> Bool {
        switch self {
        case .deadZone:
            return false
        case let .innerSector(index, _, armed):
            guard armed,
                  configuration.outerSectors.isEmpty,
                  configuration.sectors.indices.contains(index),
                  !configuration.sectors[index].subItems.isEmpty else {
                return false
            }
            return true
        case let .outerSubmenu(parentIndex, _, _):
            return configuration.sectors.indices.contains(parentIndex)
                && !configuration.sectors[parentIndex].subItems.isEmpty
        case let .outerRing(index, _, armed):
            guard armed,
                  configuration.outerSectors.indices.contains(index),
                  !configuration.outerSectors[index].subItems.isEmpty else {
                return false
            }
            return true
        case let .outerRingSubmenu(parentIndex, _, _):
            return configuration.outerSectors.indices.contains(parentIndex)
                && !configuration.outerSectors[parentIndex].subItems.isEmpty
        }
    }

    /// Compares ring, sector, sub-item, and submenu-armed status while ignoring entry timestamps.
    public func matchesSelectionIgnoringTimestamp(_ other: SnapWheelSelectionState) -> Bool {
        switch (self, other) {
        case (.deadZone, .deadZone):
            return true
        case let (.innerSector(lhsIdx, _, lhsArmed), .innerSector(rhsIdx, _, rhsArmed)):
            return lhsIdx == rhsIdx && lhsArmed == rhsArmed
        case let (.outerSubmenu(lhsParent, lhsSub, _), .outerSubmenu(rhsParent, rhsSub, _)):
            return lhsParent == rhsParent && lhsSub == rhsSub
        case let (.outerRing(lhsIdx, _, lhsArmed), .outerRing(rhsIdx, _, rhsArmed)):
            return lhsIdx == rhsIdx && lhsArmed == rhsArmed
        case let (.outerRingSubmenu(lhsParent, lhsSub, _), .outerRingSubmenu(rhsParent, rhsSub, _)):
            return lhsParent == rhsParent && lhsSub == rhsSub
        default:
            return false
        }
    }
}

/// Result produced when releasing / confirming the SnapWheel.
public enum SnapWheelCommitOutcome: Sendable, Equatable {
    case execute(SnapWheelActionTarget, sectorLabel: String)
    case cancelled
}

/// Pure trajectory & dwell anti-misfire state machine preventing accidental outer-ring submenu locking
/// during rapid tangential sweeps across inner sectors.
public struct SnapWheelTrajectoryGuard: Sendable {
    public private(set) var state: SnapWheelSelectionState = .deadZone
    public private(set) var smoothedAngularVelocity: Double = 0

    private var previousRadius: CGFloat?
    private var previousAngle: Double?
    private var previousTimestamp: TimeInterval?

    public init() {}

    public mutating func setState(_ newState: SnapWheelSelectionState) {
        state = newState
    }

    public mutating func reset() {
        state = .deadZone
        smoothedAngularVelocity = 0
        previousRadius = nil
        previousAngle = nil
        previousTimestamp = nil
    }

    @discardableResult
    public mutating func update(
        localAppKitPoint: CGPoint,
        timestamp: TimeInterval,
        configuration: SnapWheelConfiguration
    ) -> SnapWheelSelectionState {
        let sectors = configuration.sectors
        guard !sectors.isEmpty,
              localAppKitPoint.x.isFinite,
              localAppKitPoint.y.isFinite,
              timestamp.isFinite else {
            state = .deadZone
            return state
        }

        let (radius, angle) = SnapWheelGeometry.polarCoordinates(forLocalAppKitPoint: localAppKitPoint)
        guard radius.isFinite, angle.isFinite else {
            state = .deadZone
            return state
        }

        let prevR = previousRadius ?? radius
        let deltaTheta: Double
        if let prevA = previousAngle, let prevT = previousTimestamp {
            let rawDt = timestamp - prevT
            deltaTheta = SnapWheelGeometry.normalizeSignedAngle(angle - prevA)
            if rawDt > 0 {
                let dt = max(1e-4, rawDt)
                let instantOmega = abs(deltaTheta) / dt
                if dt <= 0.25 {
                    smoothedAngularVelocity = 0.45 * instantOmega + 0.55 * smoothedAngularVelocity
                } else {
                    smoothedAngularVelocity = instantOmega
                }
            }
        } else {
            deltaTheta = 0
            smoothedAngularVelocity = 0
        }

        defer {
            previousRadius = radius
            previousAngle = angle
            previousTimestamp = timestamp
        }

        // 1. Center cancel dead-zone unconditionally resets selection.
        if radius < configuration.deadZoneRadius {
            state = .deadZone
            return state
        }

        if !configuration.outerSectors.isEmpty {
            return updateTwoRing(
                radius: radius,
                angle: angle,
                timestamp: timestamp,
                previousRadius: prevR,
                deltaTheta: deltaTheta,
                configuration: configuration
            )
        }

        let sectorIdx = SnapWheelGeometry.innerSectorIndex(angleRadians: angle, sectorCount: sectors.count)
        let dwellSeconds = Double(max(0, configuration.antiMisfireDwellMilliseconds)) / 1000.0
        let retractThreshold = max(
            configuration.deadZoneRadius,
            configuration.innerRingRadius - configuration.ringHysteresisWidth
        )

        // 2. Outer submenu parent lock + radial hysteresis band.
        if case let .outerSubmenu(parentIndex, _, lockedAt) = state,
           parentIndex < sectors.count,
           !sectors[parentIndex].subItems.isEmpty,
           radius >= retractThreshold {
            let subIdx = SnapWheelGeometry.outerSubItemIndex(
                angleRadians: angle,
                parentIndex: parentIndex,
                parentCount: sectors.count,
                subCount: sectors[parentIndex].subItems.count,
                clampToNearestEdge: true
            )
            state = .outerSubmenu(parentIndex: parentIndex, subIndex: subIdx, lockedAt: lockedAt)
            return state
        }

        // 3. Inner ring (or retracted from outer ring below hysteresis threshold).
        if radius < configuration.innerRingRadius {
            switch state {
            case let .innerSector(currentIdx, enteredAt, _) where currentIdx == sectorIdx:
                let elapsed = max(0, timestamp - enteredAt)
                let armed = !sectors[sectorIdx].subItems.isEmpty
                    && elapsed >= dwellSeconds
                    && smoothedAngularVelocity <= configuration.maxAngularSweepVelocityRadPerSec
                state = .innerSector(index: sectorIdx, enteredAt: enteredAt, submenuArmed: armed)
            default:
                state = .innerSector(index: sectorIdx, enteredAt: timestamp, submenuArmed: false)
            }
            return state
        }

        // 4. Crossing into or dwelling in outer ring (`radius >= innerRingRadius`) without parent lock.
        switch state {
        case let .innerSector(currentIdx, enteredAt, submenuArmed):
            let radialGain = max(0, Double(radius - prevR))
            let tangentialTravel = Double(prevR) * abs(deltaTheta)
            let hasRadialIntent = radialGain > 0
                && radialGain >= configuration.radialIntentRatio * tangentialTravel

            let sameSector = (currentIdx == sectorIdx)
            let effectiveEnteredAt = sameSector ? enteredAt : timestamp
            let dwellMet = max(0, timestamp - effectiveEnteredAt) >= dwellSeconds
            let hasSubItems = !sectors[sectorIdx].subItems.isEmpty

            let velocityAcceptable = smoothedAngularVelocity <= configuration.maxAngularSweepVelocityRadPerSec
            let canLockOuter = sameSector && hasSubItems && (
                submenuArmed || (velocityAcceptable && (hasRadialIntent || dwellMet))
            )

            if canLockOuter {
                let subIdx = SnapWheelGeometry.outerSubItemIndex(
                    angleRadians: angle,
                    parentIndex: sectorIdx,
                    parentCount: sectors.count,
                    subCount: sectors[sectorIdx].subItems.count,
                    clampToNearestEdge: true
                )
                state = .outerSubmenu(parentIndex: sectorIdx, subIndex: subIdx, lockedAt: timestamp)
            } else {
                // Reject transient sweep misfire; track sector until velocity settles & dwells.
                state = .innerSector(index: sectorIdx, enteredAt: effectiveEnteredAt, submenuArmed: false)
            }

        case .deadZone, .outerSubmenu, .outerRing, .outerRingSubmenu:
            // Direct entry from deadZone (or stale outer state) enters inner sector first so dwell/intent must settle.
            state = .innerSector(index: sectorIdx, enteredAt: timestamp, submenuArmed: false)
        }

        return state
    }

    private mutating func updateTwoRing(
        radius: CGFloat,
        angle: Double,
        timestamp: TimeInterval,
        previousRadius: CGFloat,
        deltaTheta: Double,
        configuration: SnapWheelConfiguration
    ) -> SnapWheelSelectionState {
        let inner = configuration.sectors
        let outer = configuration.outerSectors
        let dwellSeconds = Double(max(0, configuration.antiMisfireDwellMilliseconds)) / 1000.0
        let ringStart = configuration.innerRingRadius
        let ringEnd = configuration.outerRingRadius

        // Submenu fan stays locked while the pointer remains beyond the outer ring (minus hysteresis).
        if case let .outerRingSubmenu(parentIndex, _, lockedAt) = state,
           outer.indices.contains(parentIndex),
           !outer[parentIndex].subItems.isEmpty,
           radius >= ringEnd - configuration.ringHysteresisWidth {
            let subIdx = SnapWheelGeometry.outerSubItemIndex(
                angleRadians: angle,
                parentIndex: parentIndex,
                parentCount: outer.count,
                subCount: outer[parentIndex].subItems.count,
                clampToNearestEdge: true
            )
            state = .outerRingSubmenu(parentIndex: parentIndex, subIndex: subIdx, lockedAt: lockedAt)
            return state
        }

        if radius < ringStart, !inner.isEmpty {
            let idx = SnapWheelGeometry.innerSectorIndex(angleRadians: angle, sectorCount: inner.count)
            if case let .innerSector(current, enteredAt, _) = state, current == idx {
                state = .innerSector(index: idx, enteredAt: enteredAt, submenuArmed: false)
            } else {
                state = .innerSector(index: idx, enteredAt: timestamp, submenuArmed: false)
            }
            return state
        }

        let idx = SnapWheelGeometry.innerSectorIndex(angleRadians: angle, sectorCount: outer.count)
        let hasSubItems = !outer[idx].subItems.isEmpty
        var enteredAt = timestamp
        var sameSector = false
        switch state {
        case let .outerRing(current, entered, _) where current == idx:
            enteredAt = entered
            sameSector = true
        case let .outerRingSubmenu(current, _, lockedAt) where current == idx:
            enteredAt = lockedAt
            sameSector = true
        default:
            break
        }

        let elapsed = max(0, timestamp - enteredAt)
        let velocityOK = smoothedAngularVelocity <= configuration.maxAngularSweepVelocityRadPerSec
        let armed = sameSector && hasSubItems && elapsed >= dwellSeconds && velocityOK

        if radius >= ringEnd, hasSubItems, sameSector, velocityOK {
            let radialGain = max(0, Double(radius - previousRadius))
            let tangentialTravel = Double(previousRadius) * abs(deltaTheta)
            let hasRadialIntent = radialGain > 0 && radialGain >= configuration.radialIntentRatio * tangentialTravel
            if armed || hasRadialIntent {
                let subIdx = SnapWheelGeometry.outerSubItemIndex(
                    angleRadians: angle,
                    parentIndex: idx,
                    parentCount: outer.count,
                    subCount: outer[idx].subItems.count,
                    clampToNearestEdge: true
                )
                state = .outerRingSubmenu(parentIndex: idx, subIndex: subIdx, lockedAt: timestamp)
                return state
            }
        }

        state = .outerRing(index: idx, enteredAt: enteredAt, submenuArmed: armed)
        return state
    }

    public func resolveCommit(configuration: SnapWheelConfiguration) -> SnapWheelCommitOutcome {
        Self.resolveCommit(for: state, configuration: configuration)
    }

    public static func resolveCommit(
        for selectionState: SnapWheelSelectionState,
        configuration: SnapWheelConfiguration
    ) -> SnapWheelCommitOutcome {
        let sectors = configuration.sectors
        switch selectionState {
        case .deadZone:
            return .cancelled

        case let .outerRing(index, _, _):
            let outer = configuration.outerSectors
            guard outer.indices.contains(index) else { return .cancelled }
            let sector = outer[index]
            if sector.action == .submenuOnly {
                return .cancelled
            }
            return .execute(sector.action, sectorLabel: sector.label)

        case let .outerRingSubmenu(parentIndex, subIndex, _):
            let outer = configuration.outerSectors
            guard outer.indices.contains(parentIndex) else { return .cancelled }
            let parent = outer[parentIndex]
            guard let subIndex, parent.subItems.indices.contains(subIndex) else {
                if parent.action == .submenuOnly {
                    return .cancelled
                }
                return .execute(parent.action, sectorLabel: parent.label)
            }
            let sub = parent.subItems[subIndex]
            return .execute(sub.action, sectorLabel: sub.label)

        case let .innerSector(index, _, _):
            guard sectors.indices.contains(index) else { return .cancelled }
            let sector = sectors[index]
            if sector.action == .submenuOnly {
                return .cancelled
            }
            return .execute(sector.action, sectorLabel: sector.label)

        case let .outerSubmenu(parentIndex, subIndex, _):
            guard sectors.indices.contains(parentIndex) else { return .cancelled }
            let parent = sectors[parentIndex]
            guard let subIndex, parent.subItems.indices.contains(subIndex) else {
                if parent.action == .submenuOnly {
                    return .cancelled
                }
                return .execute(parent.action, sectorLabel: parent.label)
            }
            let sub = parent.subItems[subIndex]
            return .execute(sub.action, sectorLabel: sub.label)
        }
    }
}
