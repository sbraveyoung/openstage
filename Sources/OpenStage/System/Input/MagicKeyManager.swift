import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// Protocol for translating virtual key codes and modifiers into human-readable key labels.
public protocol KeyCodeTranslating: Sendable {
    func keyLabel(for keyCode: UInt16, modifiers: ShortcutModifiers) -> String
    func displayString(for combo: ShortcutKeyCombo) -> String
}

public extension KeyCodeTranslating {
    func displayString(for combo: ShortcutKeyCombo) -> String {
        let label = keyLabel(for: combo.keyCode, modifiers: combo.modifiers)
        return combo.modifiers.symbolString + label
    }
}

/// Thread-safe cache for the active `UCKeyboardLayout` data so background `CGEventTap` callbacks
/// never block on `DispatchQueue.main.sync` (which risks tap timeouts or desktop input deadlocks).
private final class KeyboardLayoutCache: @unchecked Sendable {
    static let shared = KeyboardLayoutCache()
    private let lock = OSAllocatedUnfairLock<(Data, UInt32)?>(initialState: nil)

    func cached() -> (Data, UInt32)? {
        lock.withLock { $0 }
    }

    func store(_ value: (Data, UInt32)?) {
        lock.withLock { $0 = value }
    }

    func invalidate() {
        lock.withLock { $0 = nil }
    }
}

/// Translates virtual key codes using `UCKeyTranslate` against the active keyboard layout,
/// falling back to `TISCopyCurrentASCIICapableKeyboardLayoutInputSource` when an IME is active.
public struct LiveUCKeyTranslator: KeyCodeTranslating, Sendable {
    public init() {}

    /// Clears the cached keyboard layout data so subsequent translations re-resolve the active source.
    public static func invalidateKeyboardLayoutCache() {
        KeyboardLayoutCache.shared.invalidate()
    }

    /// Refreshes the cached keyboard layout data on the main thread so off-main-thread
    /// `CGEventTap` callers can translate keys without blocking.
    public static func warmKeyboardLayoutCache() {
        let refresh: @Sendable () -> Void = {
            if let data = Self.resolveKeyboardLayoutData() {
                KeyboardLayoutCache.shared.store((data, UInt32(LMGetKbdType())))
            }
        }
        if Thread.isMainThread {
            refresh()
        } else {
            DispatchQueue.main.async(execute: refresh)
        }
    }

    public func keyLabel(for keyCode: UInt16, modifiers: ShortcutModifiers) -> String {
        if let special = Self.specialKeyName(for: keyCode) {
            return special
        }

        if let translated = translateWithUCKey(keyCode: keyCode, modifiers: modifiers), !translated.isEmpty {
            return translated.uppercased()
        }

        return Self.ansiFallbackKeyName(for: keyCode) ?? "Key(\(keyCode))"
    }

    private func translateWithUCKey(keyCode: UInt16, modifiers: ShortcutModifiers) -> String? {
        let layoutAndKbdType: (Data, UInt32)?
        if let cached = KeyboardLayoutCache.shared.cached() {
            layoutAndKbdType = cached
        } else if Thread.isMainThread {
            if let data = Self.resolveKeyboardLayoutData() {
                let entry = (data, UInt32(LMGetKbdType()))
                KeyboardLayoutCache.shared.store(entry)
                layoutAndKbdType = entry
            } else {
                layoutAndKbdType = nil
            }
        } else {
            // Warm asynchronously for future calls; return nil now so ansiFallbackKeyName handles
            // this keystroke immediately without blocking EventTapThread on DispatchQueue.main.sync.
            Self.warmKeyboardLayoutCache()
            layoutAndKbdType = nil
        }
        guard let (layoutData, kbdType) = layoutAndKbdType else {
            return nil
        }

        let carbonShiftMask: UInt32 = modifiers.contains(.shift) ? UInt32(shiftKey >> 8) : 0
        var deadKeyState: UInt32 = 0
        let maxStringLength = 4
        var actualLength: Int = 0
        var chars = [UniChar](repeating: 0, count: maxStringLength)

        let status: OSStatus = layoutData.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return OSStatus(paramErr) }
            let layoutPointer = baseAddress.assumingMemoryBound(to: UCKeyboardLayout.self)
            return UCKeyTranslate(
                layoutPointer,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                carbonShiftMask,
                kbdType,
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                maxStringLength,
                &actualLength,
                &chars
            )
        }

        guard status == noErr, actualLength > 0 else {
            return nil
        }

        let scalarString = String(utf16CodeUnits: chars, count: min(actualLength, maxStringLength))
        let trimmed = scalarString.trimmingCharacters(in: .controlCharacters)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func resolveKeyboardLayoutData() -> Data? {
        if let currentSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(currentSource, kTISPropertyUnicodeKeyLayoutData) {
            let cfData = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
            return cfData as Data
        }

        if let asciiLayout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(asciiLayout, kTISPropertyUnicodeKeyLayoutData) {
            let cfData = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
            return cfData as Data
        }

        if let fallbackLayout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(fallbackLayout, kTISPropertyUnicodeKeyLayoutData) {
            let cfData = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
            return cfData as Data
        }

        return nil
    }

    public static func specialKeyName(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_Return: return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_Help: return "?⃝"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return nil
        }
    }

    public static func isFunctionKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
             kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
             kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20:
            return true
        default:
            return false
        }
    }

    public static func isModifierOnlyKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand,
             kVK_Shift, kVK_RightShift,
             kVK_CapsLock,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_Function:
            return true
        default:
            return false
        }
    }

    private static func ansiFallbackKeyName(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        default: return nil
        }
    }
}

/// Configuration for `MagicKeyManager` superkey hold, modifier double-tap, and hyper-key behaviors.
public struct MagicKeyConfiguration: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var superkeyModifiers: ShortcutModifiers
    public var doubleTapModifiers: ShortcutModifiers?
    public var doubleTapWindow: TimeInterval
    public var doubleTapAction: ShortcutAction?
    public var hyperKeyCode: UInt16?

    public init(
        isEnabled: Bool = true,
        superkeyModifiers: ShortcutModifiers = [.control, .option],
        doubleTapModifiers: ShortcutModifiers? = .command,
        doubleTapWindow: TimeInterval = 0.32,
        doubleTapAction: ShortcutAction? = nil,
        hyperKeyCode: UInt16? = nil
    ) {
        self.isEnabled = isEnabled
        self.superkeyModifiers = superkeyModifiers.canonicalized
        self.doubleTapModifiers = doubleTapModifiers?.canonicalized
        self.doubleTapWindow = max(0.05, doubleTapWindow)
        self.doubleTapAction = doubleTapAction
        self.hyperKeyCode = hyperKeyCode
    }
}

/// Events emitted by `MagicKeyManager` during modifier and hyper-key state transitions.
public enum MagicKeyEvent: Sendable, Equatable {
    case superkeyActivated(modifiers: ShortcutModifiers)
    case superkeyDeactivated(modifiers: ShortcutModifiers, wasTappedWithoutOtherKey: Bool)
    case modifierDoubleTap(modifiers: ShortcutModifiers)
}

/// Tracks modifier state, superkey hold/tap chords, modifier double-taps, and optional hyper-key remapping.
public final class MagicKeyManager: @unchecked Sendable {
    private struct State {
        var config: MagicKeyConfiguration
        var currentModifiers: ShortcutModifiers = []
        var superkeyHeld: Bool = false
        var interveningKeyDuringSuperkey: Bool = false
        var hyperKeyHeld: Bool = false
        var interveningKeyDuringHyper: Bool = false

        // Double-tap state machine
        var pendingDoubleTapPhase: DoubleTapPhase = .idle
        var lastTapReleaseTimestamp: TimeInterval?
        var interveningKeyBetweenTaps: Bool = false
    }

    private enum DoubleTapPhase {
        case idle
        case firstDown
        case firstUp
        case secondDown
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let translator: any KeyCodeTranslating

    public init(
        configuration: MagicKeyConfiguration = MagicKeyConfiguration(),
        translator: any KeyCodeTranslating = LiveUCKeyTranslator()
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(config: configuration))
        self.translator = translator
    }

    public var configuration: MagicKeyConfiguration {
        get { lock.withLock { $0.config } }
        set {
            lock.withLock { state in
                state.config = newValue
                state.superkeyHeld = false
                state.hyperKeyHeld = false
                state.pendingDoubleTapPhase = .idle
            }
        }
    }

    public var currentModifiers: ShortcutModifiers {
        lock.withLock { $0.currentModifiers }
    }

    public var isSuperkeyHeld: Bool {
        lock.withLock { $0.superkeyHeld }
    }

    public var isHyperKeyHeld: Bool {
        lock.withLock { $0.hyperKeyHeld }
    }

    /// Processes a `.flagsChanged` event and returns any resulting magic-key events.
    public func handleFlagsChanged(modifiers rawModifiers: ShortcutModifiers, timestamp: TimeInterval) -> [MagicKeyEvent] {
        handleFlagsChanged(modifiers: rawModifiers, keyCode: 0, timestamp: timestamp).events
    }

    /// Processes a `.flagsChanged` event including Caps Lock hyper-key transitions (`kVK_CapsLock` emits
    /// `.flagsChanged` rather than `.keyDown`/`.keyUp` through macOS `CGEventTap`).
    public func handleFlagsChanged(
        modifiers rawModifiers: ShortcutModifiers,
        keyCode: UInt16,
        timestamp: TimeInterval
    ) -> (events: [MagicKeyEvent], consumedByHyperKey: Bool) {
        lock.withLock { state -> (events: [MagicKeyEvent], consumedByHyperKey: Bool) in
            let normalized = rawModifiers.canonicalized
            let previous = state.currentModifiers
            state.currentModifiers = normalized

            guard state.config.isEnabled else {
                return ([], false)
            }

            if let hyperCode = state.config.hyperKeyCode,
               hyperCode == UInt16(kVK_CapsLock),
               keyCode == UInt16(kVK_CapsLock) {
                if !state.hyperKeyHeld {
                    state.hyperKeyHeld = true
                    state.interveningKeyDuringHyper = false
                } else {
                    state.hyperKeyHeld = false
                    state.interveningKeyDuringHyper = false
                }
                return ([], true)
            }

            var events: [MagicKeyEvent] = []

            // 1. Superkey hold/release tracking
            let superMods = state.config.superkeyModifiers
            if !superMods.isEmpty {
                let isNowHeld = normalized.isSuperset(of: superMods)
                if isNowHeld && !state.superkeyHeld {
                    state.superkeyHeld = true
                    state.interveningKeyDuringSuperkey = false
                    events.append(.superkeyActivated(modifiers: superMods))
                } else if !isNowHeld && state.superkeyHeld {
                    let tappedAlone = !state.interveningKeyDuringSuperkey
                    state.superkeyHeld = false
                    state.interveningKeyDuringSuperkey = false
                    events.append(.superkeyDeactivated(modifiers: superMods, wasTappedWithoutOtherKey: tappedAlone))
                }
            }

            // 2. Modifier double-tap tracking
            if let targetDoubleTap = state.config.doubleTapModifiers, !targetDoubleTap.isEmpty {
                let exactMatch = normalized == targetDoubleTap
                let wasExact = previous == targetDoubleTap

                switch state.pendingDoubleTapPhase {
                case .idle:
                    if exactMatch && previous.isEmpty {
                        state.pendingDoubleTapPhase = .firstDown
                        state.interveningKeyBetweenTaps = false
                    }

                case .firstDown:
                    if normalized.isEmpty && wasExact {
                        if state.interveningKeyBetweenTaps {
                            state.pendingDoubleTapPhase = .idle
                        } else {
                            state.pendingDoubleTapPhase = .firstUp
                            state.lastTapReleaseTimestamp = timestamp
                        }
                    } else if !exactMatch {
                        state.pendingDoubleTapPhase = .idle
                    }

                case .firstUp:
                    if exactMatch && previous.isEmpty {
                        if let releaseTime = state.lastTapReleaseTimestamp,
                           !state.interveningKeyBetweenTaps,
                           (timestamp - releaseTime) <= state.config.doubleTapWindow {
                            state.pendingDoubleTapPhase = .secondDown
                        } else {
                            // Expired or interrupted; treat as fresh firstDown
                            state.pendingDoubleTapPhase = .firstDown
                            state.interveningKeyBetweenTaps = false
                        }
                    } else if !normalized.isEmpty {
                        state.pendingDoubleTapPhase = .idle
                    }

                case .secondDown:
                    if normalized.isEmpty && wasExact {
                        let valid = !state.interveningKeyBetweenTaps
                            && (state.lastTapReleaseTimestamp.map { (timestamp - $0) <= state.config.doubleTapWindow * 1.5 } ?? false)
                        state.pendingDoubleTapPhase = .idle
                        state.lastTapReleaseTimestamp = nil
                        if valid {
                            events.append(.modifierDoubleTap(modifiers: targetDoubleTap))
                        }
                    } else if !exactMatch {
                        state.pendingDoubleTapPhase = .idle
                    }
                }
            }

            return (events, false)
        }
    }

    /// Processes a `.keyDown` event and returns effective modifiers (injecting `.hyper` if hyper key is held)
    /// plus whether the event itself was the hyper-key trigger press (`true` means caller may consume it).
    public func handleKeyDown(
        keyCode: UInt16,
        modifiers rawModifiers: ShortcutModifiers,
        isRepeat: Bool
    ) -> (effectiveModifiers: ShortcutModifiers, consumedByHyperKey: Bool) {
        lock.withLock { state in
            let normalized = rawModifiers.canonicalized

            if state.config.isEnabled, let hyperCode = state.config.hyperKeyCode, keyCode == hyperCode {
                if !isRepeat {
                    state.hyperKeyHeld = true
                    state.interveningKeyDuringHyper = false
                }
                return (normalized.union(.hyper), true)
            }

            if state.superkeyHeld {
                state.interveningKeyDuringSuperkey = true
            }
            if state.hyperKeyHeld {
                state.interveningKeyDuringHyper = true
            }
            if state.pendingDoubleTapPhase != .idle {
                state.interveningKeyBetweenTaps = true
                state.pendingDoubleTapPhase = .idle
            }

            var effective = normalized
            if state.hyperKeyHeld {
                effective.formUnion(.hyper)
            }
            return (effective, false)
        }
    }

    /// Processes a `.keyUp` event and returns whether it belonged to a held hyper key.
    public func handleKeyUp(keyCode: UInt16) -> (consumedByHyperKey: Bool, tappedWithoutChord: Bool) {
        lock.withLock { state in
            guard state.config.isEnabled, let hyperCode = state.config.hyperKeyCode, keyCode == hyperCode else {
                return (false, false)
            }
            let wasTappedAlone = state.hyperKeyHeld && !state.interveningKeyDuringHyper
            state.hyperKeyHeld = false
            state.interveningKeyDuringHyper = false
            return (true, wasTappedAlone)
        }
    }

    /// Converts an AppKit `NSEvent` into a `ShortcutKeyCombo` when it represents a key-down shortcut.
    @MainActor
    public func keyCombo(from event: NSEvent, allowUnmodifiedFunctionKeys: Bool = true) -> ShortcutKeyCombo? {
        guard event.type == .keyDown else { return nil }
        let keyCode = event.keyCode
        guard !LiveUCKeyTranslator.isModifierOnlyKeyCode(keyCode) else { return nil }

        let modifiers = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        let isValid = modifiers.hasPrimaryModifier || (allowUnmodifiedFunctionKeys && LiveUCKeyTranslator.isFunctionKeyCode(keyCode))
        guard isValid else { return nil }

        return ShortcutKeyCombo(keyCode: keyCode, modifiers: modifiers)
    }

    public func format(_ combo: ShortcutKeyCombo) -> String {
        translator.displayString(for: combo)
    }
}

public extension ShortcutModifiers {
    init(nsEventFlags: NSEvent.ModifierFlags) {
        var result: ShortcutModifiers = []
        if nsEventFlags.contains(.command) { result.insert(.command) }
        if nsEventFlags.contains(.option) { result.insert(.option) }
        if nsEventFlags.contains(.control) { result.insert(.control) }
        if nsEventFlags.contains(.shift) { result.insert(.shift) }
        if nsEventFlags.contains(.function) { result.insert(.function) }
        self = result
    }

    var nsEventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.option) { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.function) { flags.insert(.function) }
        return flags
    }
}
