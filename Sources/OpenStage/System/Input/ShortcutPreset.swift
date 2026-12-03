@preconcurrency import Carbon.HIToolbox
import Foundation
import os

/// Binding associating a `ShortcutAction` with an optional `ShortcutKeyCombo`.
public struct ShortcutBinding: Codable, Equatable, Hashable, Sendable {
    public var action: ShortcutAction
    public var combo: ShortcutKeyCombo?
    public var isEnabled: Bool

    public init(action: ShortcutAction, combo: ShortcutKeyCombo?, isEnabled: Bool = true) {
        self.action = action
        self.combo = combo
        self.isEnabled = isEnabled
    }
}

/// Binding associating a `TrackpadGesture` with a `ShortcutAction`.
public struct TrackpadGestureBinding: Codable, Equatable, Hashable, Sendable {
    public var gesture: TrackpadGesture
    public var action: ShortcutAction
    public var isEnabled: Bool

    public init(gesture: TrackpadGesture, action: ShortcutAction, isEnabled: Bool = true) {
        self.gesture = gesture
        self.action = action
        self.isEnabled = isEnabled
    }
}

/// Binding associating a mouse button + modifiers with a `ShortcutAction`.
public struct MouseButtonBinding: Codable, Equatable, Hashable, Sendable {
    public var buttonNumber: Int
    public var modifiers: ShortcutModifiers
    public var action: ShortcutAction
    public var isEnabled: Bool

    public init(
        buttonNumber: Int,
        modifiers: ShortcutModifiers = [],
        action: ShortcutAction,
        isEnabled: Bool = true
    ) {
        self.buttonNumber = buttonNumber
        self.modifiers = modifiers.canonicalized
        self.action = action
        self.isEnabled = isEnabled
    }

    public func displayTitle(languageSymbol: String = "") -> String {
        let base: String
        switch buttonNumber {
        case 1: base = "Right Click"
        case 2: base = "Middle Click"
        default: base = "Mouse \(buttonNumber + 1)"
        }
        let modStr = modifiers.symbolString
        return modStr.isEmpty ? base : "\(modStr)\(base)"
    }
}

/// Keyboard layout flavor for default stage/shortcut modifiers (`Standard` ANSI vs `European` ISO).
public enum ShortcutKeyboardFlavor: String, Codable, Sendable, CaseIterable, Hashable {
    case standard
    case european
}

/// Detects ANSI vs ISO / European keyboard layouts to select safe default Option modifiers.
public enum KeyboardLayoutClassifier: Sendable {
    private static let europeanLanguagePrefixes: Set<String> = [
        "de", "fr", "es", "it", "pt", "nl", "sv", "da", "nb", "nn", "fi",
        "pl", "cs", "sk", "hu", "ro", "tr", "uk", "ru", "el", "bg", "hr",
        "sr", "sl", "et", "lv", "lt", "is", "ga", "ca", "gl", "eu"
    ]

    public static func detectDefaultFlavor(
        inputSourceLanguages: [String]? = nil,
        keyboardLayoutType: Int? = nil
    ) -> ShortcutKeyboardFlavor {
        let resolvedLayoutType = keyboardLayoutType ?? Int(KBGetLayoutType(Int16(LMGetKbdType())))
        if resolvedLayoutType == Int(kKeyboardISO) {
            return .european
        }

        let languages: [String]
        if let inputSourceLanguages {
            languages = inputSourceLanguages
        } else if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                  let rawPtr = TISGetInputSourceProperty(current, kTISPropertyInputSourceLanguages) {
            let cfArray = Unmanaged<CFArray>.fromOpaque(rawPtr).takeUnretainedValue()
            languages = (cfArray as NSArray).compactMap { $0 as? String }
        } else {
            languages = []
        }

        for lang in languages {
            let normalized = lang.lowercased()
            if normalized == "en-gb" || normalized == "en_gb" {
                return .european
            }
            let prefix = normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? normalized
            if europeanLanguagePrefixes.contains(prefix) {
                return .european
            }
        }
        return .standard
    }
}

/// Resolves macOS system "Move focus to next window" (`SymbolicHotKeyID.commandBacktick`, ID 27)
/// across ANSI (`⌘\``), ISO/European (`⌘<`), custom user system bindings, or disabled state.
public enum SystemWindowCycleShortcutResolver: Sendable {
    public struct ResolvedBinding: Equatable, Sendable {
        public let combo: ShortcutKeyCombo?
        public let isEnabledInSystem: Bool
        public let isSystemDefaultISO: Bool

        public init(combo: ShortcutKeyCombo?, isEnabledInSystem: Bool, isSystemDefaultISO: Bool) {
            self.combo = combo
            self.isEnabledInSystem = isEnabledInSystem
            self.isSystemDefaultISO = isSystemDefaultISO
        }

        public func displayLabel(translator: any KeyCodeTranslating = LiveUCKeyTranslator()) -> String {
            guard let combo else {
                return isSystemDefaultISO ? "⌘<" : "⌘`"
            }
            if combo.keyCode == UInt16(kVK_ISO_Section) && combo.modifiers == [.command] {
                return "⌘<"
            }
            return translator.displayString(for: combo)
        }
    }

    public static func defaultSystemCombo(for flavor: ShortcutKeyboardFlavor? = nil) -> ShortcutKeyCombo {
        let resolvedFlavor = flavor ?? KeyboardLayoutClassifier.detectDefaultFlavor()
        let keyCode = resolvedFlavor == .european ? UInt16(kVK_ISO_Section) : UInt16(kVK_ANSI_Grave)
        return ShortcutKeyCombo(keyCode: keyCode, modifiers: [.command])
    }

    public static func isSystemDefaultWindowCycleCombo(_ combo: ShortcutKeyCombo?) -> Bool {
        guard let combo = combo?.normalizedForMatching else { return false }
        let mods = combo.modifiers.intersection([.command, .option, .control])
        guard mods == [.command] else { return false }
        return combo.keyCode == UInt16(kVK_ANSI_Grave) || combo.keyCode == UInt16(kVK_ISO_Section)
    }

    public static func resolve(
        using symbolicGuard: (any SymbolicHotKeyGuarding)?,
        fallbackFlavor: ShortcutKeyboardFlavor? = nil
    ) -> ResolvedBinding {
        let resolvedFlavor = fallbackFlavor ?? KeyboardLayoutClassifier.detectDefaultFlavor()
        if let systemBinding = symbolicGuard?.symbolicHotKeyBinding(.commandBacktick) {
            return ResolvedBinding(
                combo: systemBinding.combo.normalizedForMatching,
                isEnabledInSystem: systemBinding.isEnabled,
                isSystemDefaultISO: systemBinding.combo.keyCode == UInt16(kVK_ISO_Section)
            )
        }
        let fallbackCombo = defaultSystemCombo(for: resolvedFlavor)
        return ResolvedBinding(
            combo: fallbackCombo,
            isEnabledInSystem: true,
            isSystemDefaultISO: resolvedFlavor == .european
        )
    }
}

/// Built-in shortcut preset templates.
public enum BuiltInShortcutPresetKind: String, Codable, Sendable, CaseIterable, Hashable {
    case openStageDefault
    case rectangleCompatible
    case yabaiVimStyle
    case minimal

    public var displayName: String {
        switch self {
        case .openStageDefault: return "OpenStage Default"
        case .rectangleCompatible: return "Rectangle Compatible"
        case .yabaiVimStyle: return "Yabai / Vim Style"
        case .minimal: return "Minimal"
        }
    }
}

/// Versioned preset containing keyboard shortcut bindings, mouse button bindings, superkey configuration, and trackpad gesture bindings.
public struct ShortcutPreset: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var superkey: ShortcutSuperkeyConfig
    public var bindings: [ShortcutBinding]
    public var gestureBindings: [TrackpadGestureBinding]
    public var mouseBindings: [MouseButtonBinding]
    public var keyboardFlavor: ShortcutKeyboardFlavor

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, superkey, bindings, gestureBindings, mouseBindings, keyboardFlavor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.superkey = try c.decode(ShortcutSuperkeyConfig.self, forKey: .superkey)
        self.bindings = try c.decode([ShortcutBinding].self, forKey: .bindings)
        self.gestureBindings = try c.decodeIfPresent([TrackpadGestureBinding].self, forKey: .gestureBindings) ?? []
        self.mouseBindings = try c.decodeIfPresent([MouseButtonBinding].self, forKey: .mouseBindings) ?? []
        self.keyboardFlavor = try c.decodeIfPresent(ShortcutKeyboardFlavor.self, forKey: .keyboardFlavor) ?? .standard
    }

    public init(
        schemaVersion: Int = ShortcutPreset.currentSchemaVersion,
        id: String,
        name: String,
        superkey: ShortcutSuperkeyConfig = ShortcutSuperkeyConfig(),
        bindings: [ShortcutBinding],
        gestureBindings: [TrackpadGestureBinding] = ShortcutPreset.defaultGestureBindings(),
        mouseBindings: [MouseButtonBinding] = [],
        keyboardFlavor: ShortcutKeyboardFlavor = .standard
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.superkey = superkey
        self.bindings = bindings
        self.gestureBindings = gestureBindings
        self.mouseBindings = mouseBindings
        self.keyboardFlavor = keyboardFlavor
    }

    public func binding(for action: ShortcutAction) -> ShortcutBinding? {
        bindings.first { $0.action == action }
    }

    public func mouseBinding(for action: ShortcutAction) -> MouseButtonBinding? {
        mouseBindings.first { $0.action == action }
    }

    public static func builtIn(
        _ kind: BuiltInShortcutPresetKind,
        superkey: ShortcutSuperkeyConfig = ShortcutSuperkeyConfig(),
        keyboardFlavor: ShortcutKeyboardFlavor = .standard
    ) -> ShortcutPreset {
        let baseMods = superkey.effectiveModifiers
        let shiftedMods = secondaryModifiers(for: baseMods)
        let cmdShiftMods: ShortcutModifiers = [.command, .shift]

        switch kind {
        case .openStageDefault:
            let bindings = openStageDefaultBindings(base: baseMods, shifted: shiftedMods, keyboardFlavor: keyboardFlavor)
            return ShortcutPreset(
                id: kind.rawValue,
                name: kind.displayName,
                superkey: superkey,
                bindings: bindings,
                gestureBindings: defaultGestureBindings(),
                mouseBindings: [],
                keyboardFlavor: keyboardFlavor
            )

        case .rectangleCompatible:
            var map = Dictionary(
                uniqueKeysWithValues: openStageDefaultBindings(
                    base: baseMods,
                    shifted: shiftedMods,
                    reservedArrowModifiers: [[.control, .option]],
                    keyboardFlavor: keyboardFlavor
                ).map { ($0.action, $0) }
            )
            let rectangleOverrides: [(ShortcutAction, Int, ShortcutModifiers)] = [
                (.snapLeftHalf, kVK_LeftArrow, [.control, .option]),
                (.snapRightHalf, kVK_RightArrow, [.control, .option]),
                (.snapTopHalf, kVK_UpArrow, [.control, .option]),
                (.snapBottomHalf, kVK_DownArrow, [.control, .option]),
                (.snapTopLeftQuarter, kVK_ANSI_U, [.control, .option]),
                (.snapTopRightQuarter, kVK_ANSI_I, [.control, .option]),
                (.snapBottomLeftQuarter, kVK_ANSI_J, [.control, .option]),
                (.snapBottomRightQuarter, kVK_ANSI_K, [.control, .option]),
                (.snapLeftThird, kVK_ANSI_D, [.control, .option]),
                (.snapCenterThird, kVK_ANSI_F, [.control, .option]),
                (.snapRightThird, kVK_ANSI_G, [.control, .option]),
                (.snapLeftTwoThirds, kVK_ANSI_E, [.control, .option]),
                (.snapRightTwoThirds, kVK_ANSI_T, [.control, .option]),
                (.snapMaximize, kVK_Return, [.control, .option]),
                (.snapCenter, kVK_ANSI_C, [.control, .option]),
                (.snapAlmostMaximize, kVK_ANSI_M, [.control, .option])
            ]
            for (action, keyCode, mods) in rectangleOverrides {
                map[action] = ShortcutBinding(
                    action: action,
                    combo: ShortcutKeyCombo(keyCode: UInt16(keyCode), modifiers: mods)
                )
            }
            let ordered = ShortcutAction.allCases.compactMap { map[$0] }
            return ShortcutPreset(
                id: kind.rawValue,
                name: kind.displayName,
                superkey: superkey,
                bindings: ordered,
                gestureBindings: defaultGestureBindings(),
                mouseBindings: [],
                keyboardFlavor: keyboardFlavor
            )

        case .yabaiVimStyle:
            var map = Dictionary(
                uniqueKeysWithValues: openStageDefaultBindings(
                    base: baseMods,
                    shifted: shiftedMods,
                    keyboardFlavor: keyboardFlavor
                ).map { ($0.action, $0) }
            )
            let existingRenameMods = map[.renameStage]?.combo?.keyCode == UInt16(kVK_ANSI_R)
                ? map[.renameStage]?.combo?.modifiers
                : nil
            let existingAlmostMaxMods = map[.snapAlmostMaximize]?.combo?.keyCode == UInt16(kVK_ANSI_R)
                ? map[.snapAlmostMaximize]?.combo?.modifiers
                : nil
            let usedRModifiers = Set([existingRenameMods, existingAlmostMaxMods].compactMap { $0 })
            let retileMods = usedRModifiers.contains(shiftedMods.canonicalized)
                ? pickPreferredModifiers(
                    preferredOrder: [
                        [.command, .option, .shift],
                        [.command, .option],
                        [.control, .command, .shift],
                        [.control, .command],
                        .hyper
                    ],
                    avoiding: usedRModifiers
                )
                : shiftedMods
            let vimOverrides: [(ShortcutAction, Int, ShortcutModifiers)] = [
                (.focusTileLeft, kVK_ANSI_H, baseMods),
                (.focusTileDown, kVK_ANSI_J, baseMods),
                (.focusTileUp, kVK_ANSI_K, baseMods),
                (.focusTileRight, kVK_ANSI_L, baseMods),
                (.swapTileLeft, kVK_ANSI_H, shiftedMods),
                (.swapTileDown, kVK_ANSI_J, shiftedMods),
                (.swapTileUp, kVK_ANSI_K, shiftedMods),
                (.swapTileRight, kVK_ANSI_L, shiftedMods),
                (.growFocusedTile, kVK_ANSI_Equal, baseMods),
                (.shrinkFocusedTile, kVK_ANSI_Minus, baseMods),
                (.retileStage, kVK_ANSI_R, retileMods),
                (.toggleWindowFloat, kVK_Space, shiftedMods)
            ]
            for (action, keyCode, mods) in vimOverrides {
                map[action] = ShortcutBinding(
                    action: action,
                    combo: ShortcutKeyCombo(keyCode: UInt16(keyCode), modifiers: mods)
                )
            }
            // Clear quarter snaps that collided with Vim navigation J/K (`focusTileDown`/`focusTileUp`).
            map[.snapBottomLeftQuarter] = ShortcutBinding(action: .snapBottomLeftQuarter, combo: nil, isEnabled: false)
            map[.snapBottomRightQuarter] = ShortcutBinding(action: .snapBottomRightQuarter, combo: nil, isEnabled: false)
            let ordered = ShortcutAction.allCases.compactMap { map[$0] }
            return ShortcutPreset(
                id: kind.rawValue,
                name: kind.displayName,
                superkey: superkey,
                bindings: ordered,
                gestureBindings: defaultGestureBindings(),
                mouseBindings: [],
                keyboardFlavor: keyboardFlavor
            )

        case .minimal:
            let minimalMap: [ShortcutAction: ShortcutKeyCombo] = [
                .nextStage: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: baseMods),
                .previousStage: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: baseMods),
                .toggleStagesBar: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: baseMods),
                .snapLeftHalf: ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: baseMods),
                .snapRightHalf: ShortcutKeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: baseMods),
                .snapMaximize: ShortcutKeyCombo(keyCode: UInt16(kVK_Return), modifiers: baseMods),
                .showSwitcher: ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.command]),
                .showSnapWheel: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Semicolon), modifiers: cmdShiftMods),
                .openSettings: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Comma), modifiers: [.command, .option])
            ]
            let bindings = ShortcutAction.allCases.map { action in
                ShortcutBinding(
                    action: action,
                    combo: minimalMap[action],
                    isEnabled: minimalMap[action] != nil
                )
            }
            return ShortcutPreset(
                id: kind.rawValue,
                name: kind.displayName,
                superkey: superkey,
                bindings: bindings,
                gestureBindings: defaultGestureBindings(),
                mouseBindings: [],
                keyboardFlavor: keyboardFlavor
            )
        }
    }

    /// Non-destructively switches `keyboardFlavor` (`Standard` <-> `European`) while preserving
    /// any bindings the user customized away from the previous flavor's defaults.
    public func applyingKeyboardFlavor(_ targetFlavor: ShortcutKeyboardFlavor) -> ShortcutPreset {
        guard keyboardFlavor != targetFlavor else { return self }
        let kind = BuiltInShortcutPresetKind(rawValue: id) ?? .openStageDefault
        let previousBaseline = Self.builtIn(kind, superkey: superkey, keyboardFlavor: keyboardFlavor)
        let targetBaseline = Self.builtIn(kind, superkey: superkey, keyboardFlavor: targetFlavor)
        let prevMap = Dictionary(uniqueKeysWithValues: previousBaseline.bindings.map { ($0.action, $0) })
        let targetMap = Dictionary(uniqueKeysWithValues: targetBaseline.bindings.map { ($0.action, $0) })

        var updated = self
        updated.keyboardFlavor = targetFlavor
        let usedCustomCombos = Set(
            bindings.compactMap { current -> ShortcutKeyCombo? in
                guard current.isEnabled,
                      let currentCombo = current.combo?.normalizedForMatching else {
                    return nil
                }
                let prevDefault = prevMap[current.action]?.combo?.normalizedForMatching
                if currentCombo != prevDefault {
                    return currentCombo
                }
                return nil
            }
        )

        updated.bindings = bindings.map { current in
            guard let prevDefault = prevMap[current.action],
                  let targetDefault = targetMap[current.action] else {
                return current
            }
            let currentMatchesOldDefault = (current.isEnabled == prevDefault.isEnabled)
                && (current.combo?.normalizedForMatching == prevDefault.combo?.normalizedForMatching)
            guard currentMatchesOldDefault else {
                return current
            }
            if let candidateCombo = targetDefault.combo?.normalizedForMatching,
               usedCustomCombos.contains(candidateCombo) {
                return current
            }
            return targetDefault
        }
        return updated
    }

    public static func defaultGestureBindings() -> [TrackpadGestureBinding] {
        // Only a four-finger tap is bound by default so macOS system gestures
        // (three-finger swipe = Mission Control / Spaces, four-finger pinch = Launchpad) are never hijacked.
        [
            TrackpadGestureBinding(gesture: .fourFingerTap, action: .showSnapWheel)
        ]
    }

    private static func secondaryModifiers(for base: ShortcutModifiers) -> ShortcutModifiers {
        let normalized = base.canonicalized
        if !normalized.contains(.shift) {
            return normalized.union(.shift)
        }
        if !normalized.contains(.option) {
            return normalized.union(.option)
        }
        if !normalized.contains(.control) {
            return normalized.union(.control)
        }
        if !normalized.contains(.command) {
            return normalized.union(.command)
        }
        // All 4 primary Carbon modifiers are already present (e.g. `.hyper`);
        // drop `.shift` (`⌃⌥⌘`) so secondary bindings stay distinct and Carbon-registerable.
        return normalized.subtracting(.shift)
    }

    private static func pickPreferredModifiers(
        preferredOrder: [ShortcutModifiers],
        avoiding used: Set<ShortcutModifiers>
    ) -> ShortcutModifiers {
        let normalizedUsed = Set(used.map(\.canonicalized))
        for candidate in preferredOrder {
            let normalized = candidate.canonicalized
            if !normalizedUsed.contains(normalized) {
                return normalized
            }
        }
        return [.command, .control, .option, .shift]
    }

    private static func distinctArrowModifierPair(
        base: ShortcutModifiers,
        shifted: ShortcutModifiers,
        additionalReserved: Set<ShortcutModifiers> = []
    ) -> (focus: ShortcutModifiers, swap: ShortcutModifiers) {
        let optCmd = ShortcutModifiers([.option, .command]).canonicalized
        let optShiftCmd = ShortcutModifiers([.option, .shift, .command]).canonicalized
        let fallbacks: [ShortcutModifiers] = [
            [.option, .command],
            [.option, .shift, .command],
            [.control, .command],
            [.control, .option, .shift],
            [.command, .control, .shift],
            [.option, .shift],
            [.control, .shift],
            [.command, .shift],
            [.control, .option],
            [.command, .control, .option],
            .hyper
        ]

        var used: Set<ShortcutModifiers> = [base.canonicalized, shifted.canonicalized]
        used.formUnion(additionalReserved.map(\.canonicalized))

        let focus = pickPreferredModifiers(preferredOrder: [optCmd] + fallbacks, avoiding: used)
        used.insert(focus)
        let swap = pickPreferredModifiers(preferredOrder: [optShiftCmd] + fallbacks, avoiding: used)
        return (focus, swap)
    }

    private static func openStageDefaultBindings(
        base: ShortcutModifiers,
        shifted: ShortcutModifiers,
        reservedArrowModifiers: Set<ShortcutModifiers> = [],
        keyboardFlavor: ShortcutKeyboardFlavor = .standard
    ) -> [ShortcutBinding] {
        var stageReserved = Set<ShortcutModifiers>([base.canonicalized, shifted.canonicalized])
        stageReserved.formUnion(reservedArrowModifiers.map(\.canonicalized))

        let stagePreferred: [ShortcutModifiers] = keyboardFlavor == .european
            ? [
                [.control, .option],
                [.command, .option],
                [.control, .option, .shift],
                [.command, .control, .option],
                [.command, .option, .shift],
                [.option],
                .hyper
            ]
            : [
                [.option],
                [.control, .option],
                [.command, .option],
                [.option, .shift],
                [.control, .option, .shift],
                [.command, .control, .option],
                [.command, .option, .shift],
                .hyper
            ]
        let stageModifiers = pickPreferredModifiers(
            preferredOrder: stagePreferred,
            avoiding: stageReserved
        )
        let euroCharModifiers: ShortcutModifiers = keyboardFlavor == .european
            ? [.control, .option]
            : stageModifiers
        let euroRenameModifiers: ShortcutModifiers = keyboardFlavor == .european
            ? [.control, .option, .shift]
            : stageModifiers
        let sendPreferred: [ShortcutModifiers] = keyboardFlavor == .european
            ? [
                [.control, .option, .shift],
                [.command, .option, .shift],
                [.command, .shift],
                [.control, .shift],
                [.command, .control, .shift],
                .hyper
            ]
            : [
                [.option, .shift],
                [.control, .option, .shift],
                [.command, .option, .shift],
                [.command, .shift],
                [.control, .shift],
                [.command, .control, .shift],
                .hyper
            ]
        let sendModifiers = pickPreferredModifiers(
            preferredOrder: sendPreferred,
            avoiding: stageReserved.union([stageModifiers])
        )
        let euroSendModifiers: ShortcutModifiers = keyboardFlavor == .european
            ? [.control, .option, .shift]
            : sendModifiers
        let (focusTileMods, swapTileMods) = distinctArrowModifierPair(
            base: base,
            shifted: shifted,
            additionalReserved: reservedArrowModifiers.union([stageModifiers, sendModifiers])
        )
        let appWindowsCycleKeyCode = keyboardFlavor == .european ? kVK_ISO_Section : kVK_ANSI_Grave

        let pairs: [(ShortcutAction, Int, ShortcutModifiers)] = [
            // Stages (12) — OpenStage defaults (Standard: ⌥1–5/N/X/R/B/Z; European: ⌃⌥1–5/N/X/B/Z & ⌃⌥⇧R)
            (.nextStage, kVK_RightArrow, stageModifiers),
            (.previousStage, kVK_LeftArrow, stageModifiers),
            (.lastStage, kVK_ANSI_Backslash, euroCharModifiers),
            (.createStage, kVK_ANSI_N, euroCharModifiers),
            (.closeStage, kVK_ANSI_X, euroCharModifiers),
            (.renameStage, kVK_ANSI_R, euroRenameModifiers),
            (.toggleStagesBar, kVK_UpArrow, stageModifiers),
            (.switchToStage1, kVK_ANSI_1, euroCharModifiers),
            (.switchToStage2, kVK_ANSI_2, euroCharModifiers),
            (.switchToStage3, kVK_ANSI_3, euroCharModifiers),
            (.switchToStage4, kVK_ANSI_4, euroCharModifiers),
            (.switchToStage5, kVK_ANSI_5, euroCharModifiers),

            // Move Window to Stage (6)
            (.moveFocusedWindowToNextStage, kVK_ANSI_RightBracket, shifted),
            (.moveFocusedWindowToPreviousStage, kVK_ANSI_LeftBracket, shifted),
            (.moveFocusedWindowToNewStage, kVK_ANSI_N, shifted),
            (.moveFocusedWindowToStage1, kVK_ANSI_1, euroSendModifiers),
            (.moveFocusedWindowToStage2, kVK_ANSI_2, euroSendModifiers),
            (.moveFocusedWindowToStage3, kVK_ANSI_3, euroSendModifiers),

            // 16-Zone Snap (16)
            (.snapLeftHalf, kVK_LeftArrow, base),
            (.snapRightHalf, kVK_RightArrow, base),
            (.snapTopHalf, kVK_UpArrow, base),
            (.snapBottomHalf, kVK_DownArrow, base),
            (.snapTopLeftQuarter, kVK_ANSI_U, base),
            (.snapTopRightQuarter, kVK_ANSI_I, base),
            (.snapBottomLeftQuarter, kVK_ANSI_J, base),
            (.snapBottomRightQuarter, kVK_ANSI_K, base),
            (.snapLeftThird, kVK_ANSI_A, base),
            (.snapCenterThird, kVK_ANSI_S, base),
            (.snapRightThird, kVK_ANSI_D, base),
            (.snapLeftTwoThirds, kVK_ANSI_Q, base),
            (.snapCenterTwoThirds, kVK_ANSI_Y, base),
            (.snapRightTwoThirds, kVK_ANSI_W, base),
            (.snapMaximize, kVK_Return, base),
            (.snapCenter, kVK_ANSI_C, base),
            (.snapAlmostMaximize, kVK_ANSI_R, base),

            // Tiling / BSP & Layout Modes (16)
            (.setModeNative, kVK_ANSI_6, base),
            (.setModeBentoBox, kVK_ANSI_7, base),
            (.setModeTabbedLayout, kVK_ANSI_8, base),
            (.cycleWindowMode, kVK_ANSI_B, euroCharModifiers),
            (.retileStage, kVK_DownArrow, stageModifiers),
            (.reflowAsGrid, kVK_ANSI_G, [.command, .option]),
            (.toggleAutoTile, kVK_ANSI_A, shifted),
            (.focusTileLeft, kVK_ANSI_J, focusTileMods),
            (.focusTileRight, kVK_ANSI_L, focusTileMods),
            (.focusTileUp, kVK_ANSI_I, focusTileMods),
            (.focusTileDown, kVK_ANSI_K, focusTileMods),
            (.swapTileLeft, kVK_ANSI_J, swapTileMods),
            (.swapTileRight, kVK_ANSI_L, swapTileMods),
            (.swapTileUp, kVK_ANSI_I, swapTileMods),
            (.swapTileDown, kVK_ANSI_K, swapTileMods),

            // Tile Sizing, Undo, Rules & Display Move (7)
            (.growFocusedTile, kVK_ANSI_Equal, base),
            (.shrinkFocusedTile, kVK_ANSI_Minus, base),
            (.undoLayout, kVK_ANSI_Z, shifted),
            (.toggleWindowFloat, kVK_ANSI_P, base),
            (.toggleWindowTileIgnore, kVK_ANSI_P, shifted),
            (.moveWindowToNextDisplay, kVK_RightArrow, shifted),
            (.moveWindowToPreviousDisplay, kVK_LeftArrow, shifted),

            // Window Lifecycle & Pane Tabs (4)
            (.minimizeFocusedWindow, kVK_ANSI_M, shifted),
            (.closeFocusedWindow, kVK_ANSI_Q, shifted),
            (.nextTabInPane, kVK_ANSI_RightBracket, base),
            (.previousTabInPane, kVK_ANSI_LeftBracket, base),

            // Overlays, Switcher, Workspace, AI & Settings (6)
            (.showSwitcher, kVK_Tab, [.command]),
            (.showAppWindowsSwitcher, appWindowsCycleKeyCode, [.command]),
            (.showSnapWheel, kVK_ANSI_Semicolon, base),
            (.openAIStaging, kVK_ANSI_Z, euroCharModifiers),
            (.saveCurrentWorkspace, kVK_ANSI_S, shifted),
            (.openSettings, kVK_ANSI_Comma, base)
        ]

        var result = pairs.map { action, keyCode, mods in
            ShortcutBinding(
                action: action,
                combo: ShortcutKeyCombo(keyCode: UInt16(keyCode), modifiers: mods),
                isEnabled: true
            )
        }
        result.append(ShortcutBinding(action: .raiseFloats, combo: nil, isEnabled: false))
        return result
    }
}

/// Versioned `UserDefaults` persistence for active and custom `ShortcutPreset` configurations.
public final class ShortcutPresetStore: @unchecked Sendable {
    private struct StorageEnvelope: Codable {
        var schemaVersion: Int
        var preset: ShortcutPreset
    }

    private struct CustomListEnvelope: Codable {
        var schemaVersion: Int
        var presets: [ShortcutPreset]
    }

    public static let activePresetKey = "com.openstage.shortcuts.activePreset.v1"
    public static let customPresetsKey = "com.openstage.shortcuts.customPresets.v1"

    private let defaultsBox: UncheckedUserDefaultsBox
    private let lock = OSAllocatedUnfairLock()

    public init(userDefaults: UserDefaults = .standard) {
        self.defaultsBox = UncheckedUserDefaultsBox(userDefaults)
    }

    public func loadActivePreset() -> ShortcutPreset {
        lock.withLock {
            guard let data = defaultsBox.defaults.data(forKey: Self.activePresetKey),
                  let envelope = try? JSONDecoder().decode(StorageEnvelope.self, from: data),
                  envelope.schemaVersion == ShortcutPreset.currentSchemaVersion else {
                let flavor: ShortcutKeyboardFlavor = defaultsBox.defaults === UserDefaults.standard
                    ? KeyboardLayoutClassifier.detectDefaultFlavor()
                    : .standard
                return ShortcutPreset.builtIn(.openStageDefault, keyboardFlavor: flavor)
            }
            var preset = envelope.preset
            let migrationFlag = "openstage.migrated.snapWheelSemicolonV2"
            if defaultsBox.defaults === UserDefaults.standard,
               !defaultsBox.defaults.bool(forKey: migrationFlag) {
                defaultsBox.defaults.set(true, forKey: migrationFlag)
                if preset.id == BuiltInShortcutPresetKind.openStageDefault.rawValue,
                   let idx = preset.bindings.firstIndex(where: { $0.action == .showSnapWheel }),
                   preset.bindings[idx].combo?.keyCode == UInt16(kVK_Space),
                   preset.bindings[idx].combo?.modifiers == [.control, .option] {
                    preset.bindings[idx].combo = ShortcutKeyCombo(
                        keyCode: UInt16(kVK_ANSI_Semicolon),
                        modifiers: [.control, .option]
                    )
                    if let updatedData = try? JSONEncoder().encode(
                        StorageEnvelope(schemaVersion: ShortcutPreset.currentSchemaVersion, preset: preset)
                    ) {
                        defaultsBox.defaults.set(updatedData, forKey: Self.activePresetKey)
                    }
                }
            }
            Self.applyV3Migrations(to: &preset, defaults: defaultsBox.defaults, activePresetKey: Self.activePresetKey)
            return preset
        }
    }

    private static func applyV3Migrations(to preset: inout ShortcutPreset, defaults: UserDefaults, activePresetKey: String) {
        guard defaults === UserDefaults.standard else { return }
        var changed = false

        let gestureFlag = "openstage.migrated.gestureDefaultsV3"
        if !defaults.bool(forKey: gestureFlag) {
            defaults.set(true, forKey: gestureFlag)
            let before = preset.gestureBindings.count
            preset.gestureBindings.removeAll { binding in
                switch binding.gesture {
                case .threeFingerSwipeLeft, .threeFingerSwipeRight, .threeFingerSwipeUp, .threeFingerSwipeDown,
                     .fourFingerPinchIn, .fourFingerPinchOut:
                    return true
                default:
                    return false
                }
            }
            if !preset.gestureBindings.contains(where: { $0.gesture == .fourFingerTap }) {
                preset.gestureBindings.append(TrackpadGestureBinding(gesture: .fourFingerTap, action: .showSnapWheel))
                changed = true
            }
            if preset.gestureBindings.count != before { changed = true }
        }

        let digitFlag = "openstage.migrated.optionDigitStagesV3"
        if !defaults.bool(forKey: digitFlag) {
            defaults.set(true, forKey: digitFlag)
            if preset.id == BuiltInShortcutPresetKind.openStageDefault.rawValue {
                let base = preset.superkey.effectiveModifiers
                let digits: [(ShortcutAction, Int)] = [
                    (.switchToStage1, kVK_ANSI_1), (.switchToStage2, kVK_ANSI_2), (.switchToStage3, kVK_ANSI_3),
                    (.switchToStage4, kVK_ANSI_4), (.switchToStage5, kVK_ANSI_5)
                ]
                for (action, keyCode) in digits {
                    if let idx = preset.bindings.firstIndex(where: { $0.action == action }),
                       preset.bindings[idx].combo?.keyCode == UInt16(keyCode),
                       preset.bindings[idx].combo?.modifiers.canonicalized == base.canonicalized {
                        preset.bindings[idx].combo = ShortcutKeyCombo(keyCode: UInt16(keyCode), modifiers: [.option])
                        changed = true
                    }
                }
            }
        }

        let defaultShortcutsV4Flag = "openstage.migrated.defaultShortcutsV4"
        if !defaults.bool(forKey: defaultShortcutsV4Flag) {
            defaults.set(true, forKey: defaultShortcutsV4Flag)
            if !defaults.bool(forKey: "openstage.migrated.phase1ActionsV5"),
               preset.id == BuiltInShortcutPresetKind.openStageDefault.rawValue {
                let targetPreset = ShortcutPreset.builtIn(.openStageDefault, superkey: preset.superkey)
                let preservedGestures = preset.gestureBindings
                preset = targetPreset
                if !preservedGestures.isEmpty {
                    preset.gestureBindings = preservedGestures
                }
                changed = true
            }
        }

        let phase1V5Flag = "openstage.migrated.phase1ActionsV5"
        if !defaults.bool(forKey: phase1V5Flag) {
            defaults.set(true, forKey: phase1V5Flag)
            if !preset.bindings.contains(where: { $0.action == .reflowAsGrid }) {
                let isDefault = preset.id == BuiltInShortcutPresetKind.openStageDefault.rawValue
                let reflowCombo = isDefault
                    ? ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option])
                    : nil
                let hasConflict = reflowCombo.map { combo in
                    preset.bindings.contains { $0.isEnabled && $0.combo?.normalizedForMatching == combo.normalizedForMatching }
                } ?? false
                preset.bindings.append(
                    ShortcutBinding(
                        action: .reflowAsGrid,
                        combo: hasConflict ? nil : reflowCombo,
                        isEnabled: isDefault && !hasConflict
                    )
                )
                changed = true
            }
            if !preset.bindings.contains(where: { $0.action == .raiseFloats }) {
                preset.bindings.append(ShortcutBinding(action: .raiseFloats, combo: nil, isEnabled: false))
                changed = true
            }
        }

        if changed,
           let updatedData = try? JSONEncoder().encode(
               StorageEnvelope(schemaVersion: ShortcutPreset.currentSchemaVersion, preset: preset)
           ) {
            defaults.set(updatedData, forKey: activePresetKey)
        }
    }

    public func saveActivePreset(_ preset: ShortcutPreset) throws {
        var normalized = preset
        normalized.schemaVersion = ShortcutPreset.currentSchemaVersion
        let data = try JSONEncoder().encode(
            StorageEnvelope(schemaVersion: ShortcutPreset.currentSchemaVersion, preset: normalized)
        )
        lock.withLock {
            defaultsBox.defaults.set(data, forKey: Self.activePresetKey)
        }
    }

    @discardableResult
    public func resetToBuiltIn(
        _ kind: BuiltInShortcutPresetKind,
        superkey: ShortcutSuperkeyConfig = ShortcutSuperkeyConfig(),
        keyboardFlavor: ShortcutKeyboardFlavor? = nil
    ) throws -> ShortcutPreset {
        let resolvedFlavor = keyboardFlavor ?? loadActivePreset().keyboardFlavor
        let preset = ShortcutPreset.builtIn(kind, superkey: superkey, keyboardFlavor: resolvedFlavor)
        try saveActivePreset(preset)
        return preset
    }

    public func loadCustomPresets() -> [ShortcutPreset] {
        lock.withLock {
            loadCustomPresetsUnlocked()
        }
    }

    public func saveCustomPreset(_ preset: ShortcutPreset) throws {
        var mutable = preset
        mutable.schemaVersion = ShortcutPreset.currentSchemaVersion
        let normalized = mutable
        try lock.withLock {
            var existing = loadCustomPresetsUnlocked()
            if let idx = existing.firstIndex(where: { $0.id == normalized.id }) {
                existing[idx] = normalized
            } else {
                existing.append(normalized)
            }
            let data = try JSONEncoder().encode(
                CustomListEnvelope(schemaVersion: ShortcutPreset.currentSchemaVersion, presets: existing)
            )
            defaultsBox.defaults.set(data, forKey: Self.customPresetsKey)
        }
    }

    public func deleteCustomPreset(id: String) throws {
        try lock.withLock {
            var existing = loadCustomPresetsUnlocked()
            let beforeCount = existing.count
            existing.removeAll { $0.id == id }
            guard existing.count != beforeCount else { return }
            let data = try JSONEncoder().encode(
                CustomListEnvelope(schemaVersion: ShortcutPreset.currentSchemaVersion, presets: existing)
            )
            defaultsBox.defaults.set(data, forKey: Self.customPresetsKey)
        }
    }

    private func loadCustomPresetsUnlocked() -> [ShortcutPreset] {
        guard let data = defaultsBox.defaults.data(forKey: Self.customPresetsKey),
              let envelope = try? JSONDecoder().decode(CustomListEnvelope.self, from: data),
              envelope.schemaVersion == ShortcutPreset.currentSchemaVersion else {
            return []
        }
        return envelope.presets
    }
}

private struct UncheckedUserDefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }
}
