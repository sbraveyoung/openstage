import CoreGraphics
import Foundation

/// High-level functional grouping for all 68 OpenStage keyboard shortcut actions.
public enum ShortcutActionCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case stages
    case moveToStage
    case snap
    case tilingAndModes
    case tileSizingAndRules
    case windowLifecycle
    case overlaysAndWorkspace
}

/// Complete enumeration of all 68 dispatchable OpenStage shortcut actions.
public enum ShortcutAction: String, Codable, Sendable, CaseIterable, Hashable {
    // MARK: - Stages (12)
    case nextStage
    case previousStage
    case lastStage
    case createStage
    case closeStage
    case renameStage
    case toggleStagesBar
    case switchToStage1
    case switchToStage2
    case switchToStage3
    case switchToStage4
    case switchToStage5

    // MARK: - Move Window to Stage (6)
    case moveFocusedWindowToNextStage
    case moveFocusedWindowToPreviousStage
    case moveFocusedWindowToNewStage
    case moveFocusedWindowToStage1
    case moveFocusedWindowToStage2
    case moveFocusedWindowToStage3

    // MARK: - 16-Zone Snap (16)
    case snapLeftHalf
    case snapRightHalf
    case snapTopHalf
    case snapBottomHalf
    case snapTopLeftQuarter
    case snapTopRightQuarter
    case snapBottomLeftQuarter
    case snapBottomRightQuarter
    case snapLeftThird
    case snapCenterThird
    case snapRightThird
    case snapLeftTwoThirds
    case snapCenterTwoThirds
    case snapRightTwoThirds
    case snapMaximize
    case snapCenter
    case snapAlmostMaximize

    // MARK: - Tiling / BSP & Layout Modes (16)
    case setModeNative
    case setModeBentoBox
    case setModeTabbedLayout
    case cycleWindowMode
    case retileStage
    case reflowAsGrid
    case raiseFloats
    case toggleAutoTile
    case focusTileLeft
    case focusTileRight
    case focusTileUp
    case focusTileDown
    case swapTileLeft
    case swapTileRight
    case swapTileUp
    case swapTileDown

    // MARK: - Tile Sizing, Undo, Rules & Display Move (7)
    case growFocusedTile
    case shrinkFocusedTile
    case undoLayout
    case toggleWindowFloat
    case toggleWindowTileIgnore
    case moveWindowToNextDisplay
    case moveWindowToPreviousDisplay

    // MARK: - Window Lifecycle & Tabs (4)
    case minimizeFocusedWindow
    case closeFocusedWindow
    case nextTabInPane
    case previousTabInPane

    // MARK: - Overlays, Switcher, Workspace, AI & Settings (6)
    case showSwitcher
    case showAppWindowsSwitcher
    case showSnapWheel
    case openAIStaging
    case saveCurrentWorkspace
    case openSettings

    public var category: ShortcutActionCategory {
        switch self {
        case .nextStage, .previousStage, .lastStage, .createStage, .closeStage,
             .renameStage, .toggleStagesBar, .switchToStage1, .switchToStage2,
             .switchToStage3, .switchToStage4, .switchToStage5:
            return .stages
        case .moveFocusedWindowToNextStage, .moveFocusedWindowToPreviousStage,
             .moveFocusedWindowToNewStage, .moveFocusedWindowToStage1,
             .moveFocusedWindowToStage2, .moveFocusedWindowToStage3:
            return .moveToStage
        case .snapLeftHalf, .snapRightHalf, .snapTopHalf, .snapBottomHalf,
             .snapTopLeftQuarter, .snapTopRightQuarter, .snapBottomLeftQuarter,
             .snapBottomRightQuarter, .snapLeftThird, .snapCenterThird,
             .snapRightThird, .snapLeftTwoThirds, .snapCenterTwoThirds, .snapRightTwoThirds,
             .snapMaximize, .snapCenter, .snapAlmostMaximize:
            return .snap
        case .setModeNative, .setModeBentoBox, .setModeTabbedLayout, .cycleWindowMode,
             .retileStage, .reflowAsGrid, .raiseFloats, .toggleAutoTile, .focusTileLeft, .focusTileRight,
             .focusTileUp, .focusTileDown, .swapTileLeft, .swapTileRight,
             .swapTileUp, .swapTileDown:
            return .tilingAndModes
        case .growFocusedTile, .shrinkFocusedTile, .undoLayout, .toggleWindowFloat,
             .toggleWindowTileIgnore, .moveWindowToNextDisplay, .moveWindowToPreviousDisplay:
            return .tileSizingAndRules
        case .minimizeFocusedWindow, .closeFocusedWindow, .nextTabInPane, .previousTabInPane:
            return .windowLifecycle
        case .showSwitcher, .showAppWindowsSwitcher, .showSnapWheel,
             .openAIStaging, .saveCurrentWorkspace, .openSettings:
            return .overlaysAndWorkspace
        }
    }

    public var displayTitle: String {
        switch self {
        case .nextStage: return "Next Stage"
        case .previousStage: return "Previous Stage"
        case .lastStage: return "Last Active Stage"
        case .createStage: return "Create New Stage"
        case .closeStage: return "Close Current Stage"
        case .renameStage: return "Rename Current Stage"
        case .toggleStagesBar: return "Toggle Stages Bar"
        case .switchToStage1: return "Switch to Stage 1"
        case .switchToStage2: return "Switch to Stage 2"
        case .switchToStage3: return "Switch to Stage 3"
        case .switchToStage4: return "Switch to Stage 4"
        case .switchToStage5: return "Switch to Stage 5"
        case .moveFocusedWindowToNextStage: return "Move Window to Next Stage"
        case .moveFocusedWindowToPreviousStage: return "Move Window to Previous Stage"
        case .moveFocusedWindowToNewStage: return "Move Window to New Stage"
        case .moveFocusedWindowToStage1: return "Move Window to Stage 1"
        case .moveFocusedWindowToStage2: return "Move Window to Stage 2"
        case .moveFocusedWindowToStage3: return "Move Window to Stage 3"
        case .snapLeftHalf: return "Snap Left Half"
        case .snapRightHalf: return "Snap Right Half"
        case .snapTopHalf: return "Snap Top Half"
        case .snapBottomHalf: return "Snap Bottom Half"
        case .snapTopLeftQuarter: return "Snap Top Left Quarter"
        case .snapTopRightQuarter: return "Snap Top Right Quarter"
        case .snapBottomLeftQuarter: return "Snap Bottom Left Quarter"
        case .snapBottomRightQuarter: return "Snap Bottom Right Quarter"
        case .snapLeftThird: return "Snap Left Third"
        case .snapCenterThird: return "Snap Center Third"
        case .snapRightThird: return "Snap Right Third"
        case .snapLeftTwoThirds: return "Snap Left Two-Thirds"
        case .snapCenterTwoThirds: return "Snap Center Two-Thirds"
        case .snapRightTwoThirds: return "Snap Right Two-Thirds"
        case .snapMaximize: return "Snap Maximize"
        case .snapCenter: return "Snap Center"
        case .snapAlmostMaximize: return "Snap Almost Maximize"
        case .setModeNative: return "Set Mode: Native"
        case .setModeBentoBox: return "Set Mode: Bento Box"
        case .setModeTabbedLayout: return "Set Mode: Tabbed Layout"
        case .cycleWindowMode: return "Cycle Window Mode"
        case .retileStage: return "Retile Stage"
        case .reflowAsGrid: return "Reflow as Grid"
        case .raiseFloats: return "Raise Floats"
        case .toggleAutoTile: return "Toggle Auto Tile"
        case .focusTileLeft: return "Focus Tile Left"
        case .focusTileRight: return "Focus Tile Right"
        case .focusTileUp: return "Focus Tile Up"
        case .focusTileDown: return "Focus Tile Down"
        case .swapTileLeft: return "Swap Tile Left"
        case .swapTileRight: return "Swap Tile Right"
        case .swapTileUp: return "Swap Tile Up"
        case .swapTileDown: return "Swap Tile Down"
        case .growFocusedTile: return "Grow Focused Tile"
        case .shrinkFocusedTile: return "Shrink Focused Tile"
        case .undoLayout: return "Undo Layout"
        case .toggleWindowFloat: return "Toggle Window Float"
        case .toggleWindowTileIgnore: return "Toggle Tile Ignore"
        case .moveWindowToNextDisplay: return "Move Window to Next Display"
        case .moveWindowToPreviousDisplay: return "Move Window to Previous Display"
        case .minimizeFocusedWindow: return "Minimize Focused Window"
        case .closeFocusedWindow: return "Close Focused Window"
        case .nextTabInPane: return "Next Tab in Pane"
        case .previousTabInPane: return "Previous Tab in Pane"
        case .showSwitcher: return "Show Window Switcher"
        case .showAppWindowsSwitcher: return "Show App Windows Switcher"
        case .showSnapWheel: return "Show SnapWheel"
        case .openAIStaging: return "Open AI Staging"
        case .saveCurrentWorkspace: return "Save Current Workspace"
        case .openSettings: return "Open Settings"
        }
    }
}

/// Canonical modifier flags shared across Carbon hotkeys, CGEventTap, and SwiftUI `KeyRecorderView`.
public struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift = ShortcutModifiers(rawValue: 1 << 3)
    public static let function = ShortcutModifiers(rawValue: 1 << 4)

    public static let hyper: ShortcutModifiers = [.command, .option, .control, .shift]
    public static let primaryMask: ShortcutModifiers = [.command, .option, .control, .shift, .function]

    public var canonicalized: ShortcutModifiers {
        intersection(.primaryMask)
    }

    public init(cgEventFlags: CGEventFlags) {
        var result: ShortcutModifiers = []
        if cgEventFlags.contains(.maskCommand) { result.insert(.command) }
        if cgEventFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgEventFlags.contains(.maskControl) { result.insert(.control) }
        if cgEventFlags.contains(.maskShift) { result.insert(.shift) }
        if cgEventFlags.contains(.maskSecondaryFn) { result.insert(.function) }
        self = result
    }

    public var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    /// Carbon `RegisterEventHotKey` modifier bitmask (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`).
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if contains(.command) { mask |= 0x0100 } // cmdKey
        if contains(.shift) { mask |= 0x0200 }   // shiftKey
        if contains(.option) { mask |= 0x0800 }  // optionKey
        if contains(.control) { mask |= 0x1000 } // controlKey
        return mask
    }

    public init(carbonModifiers: UInt32) {
        var result: ShortcutModifiers = []
        if (carbonModifiers & 0x0100) != 0 { result.insert(.command) }
        if (carbonModifiers & 0x0200) != 0 { result.insert(.shift) }
        if (carbonModifiers & 0x0800) != 0 { result.insert(.option) }
        if (carbonModifiers & 0x1000) != 0 { result.insert(.control) }
        self = result
    }

    /// Standard macOS menu glyph order: `fn ⌃ ⌥ ⇧ ⌘`.
    public var symbolString: String {
        var result = ""
        if contains(.function) { result += "fn " }
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }

    public var hasPrimaryModifier: Bool {
        !intersection([.command, .option, .control, .function]).isEmpty
    }
}

/// Virtual key code + modifier combination used across shortcuts, hotkeys, and UI recording.
public struct ShortcutKeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    public var modifiers: ShortcutModifiers

    public init(keyCode: UInt16, modifiers: ShortcutModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.canonicalized
    }

    /// Key codes for which macOS implicitly attaches `.maskSecondaryFn` (bit 16) in live `CGEvent`/`NSEvent` flags.
    public static func isHardwareFunctionFlagKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case 123, 124, 125, 126,                 // Left, Right, Down, Up arrows
             115, 116, 117, 119, 121,            // Home, PageUp, ForwardDelete, End, PageDown
             122, 120, 99, 118, 96, 97, 98, 100, // F1–F8
             101, 109, 103, 111, 105, 107, 113, 106, // F9–F16
             64, 79, 80, 90:                     // F17–F20
            return true
        default:
            return false
        }
    }

    /// Strips implicit macOS hardware `.function` modifier on arrow/navigation/F-keys when another
    /// primary modifier is held so preset bindings match live `CGEventTap` and Carbon combos uniformly.
    public var normalizedForMatching: ShortcutKeyCombo {
        if Self.isHardwareFunctionFlagKeyCode(keyCode) {
            let stripped = modifiers.subtracting([.function])
            if !stripped.isEmpty {
                return ShortcutKeyCombo(keyCode: keyCode, modifiers: stripped)
            }
        }
        return self
    }

    public var carbonModifiers: UInt32 {
        modifiers.carbonModifiers
    }

    public func displayString(using translator: any KeyCodeTranslating = LiveUCKeyTranslator()) -> String {
        translator.displayString(for: self)
    }
}

/// Interface boundary decoupling `System/Input` (`HotkeyRouter`, `RawTrackpadGestureMonitor`) from `Core` & `UI`.
public protocol ActionDispatching: Sendable {
    func dispatch(_ action: ShortcutAction)
}

/// Closure-backed `ActionDispatching` adapter for `AppContainer` composition.
public struct ClosureActionDispatcher: ActionDispatching, Sendable {
    private let handler: @Sendable (ShortcutAction) -> Void

    public init(_ handler: @escaping @Sendable (ShortcutAction) -> Void) {
        self.handler = handler
    }

    public func dispatch(_ action: ShortcutAction) {
        handler(action)
    }
}
