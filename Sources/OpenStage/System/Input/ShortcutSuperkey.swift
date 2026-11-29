import Foundation
import os

/// Standard superkey chord presets supported by OpenStage.
public enum ShortcutSuperkeyPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case controlOption
    case hyper
    case commandOption
    case controlShift
    case custom

    public var defaultModifiers: ShortcutModifiers {
        switch self {
        case .controlOption: return [.control, .option]
        case .hyper: return .hyper
        case .commandOption: return [.command, .option]
        case .controlShift: return [.control, .shift]
        case .custom: return [.control, .option]
        }
    }
}

/// Configuration for the OpenStage Superkey modifier chord and optional tap-alone fallback action.
public struct ShortcutSuperkeyConfig: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    public var preset: ShortcutSuperkeyPreset
    public var customModifiers: ShortcutModifiers
    public var tapFallbackAction: ShortcutAction?

    public init(
        isEnabled: Bool = true,
        preset: ShortcutSuperkeyPreset = .controlOption,
        customModifiers: ShortcutModifiers = [.control, .option],
        tapFallbackAction: ShortcutAction? = nil
    ) {
        self.isEnabled = isEnabled
        self.preset = preset
        self.customModifiers = customModifiers.canonicalized
        self.tapFallbackAction = tapFallbackAction
    }

    public var effectiveModifiers: ShortcutModifiers {
        switch preset {
        case .custom:
            return customModifiers.canonicalized
        default:
            return preset.defaultModifiers
        }
    }
}

/// Stateful processor tracking superkey hold/chord/tap-alone transitions.
public final class ShortcutSuperkey: @unchecked Sendable {
    private struct State {
        var config: ShortcutSuperkeyConfig
        var isActive: Bool = false
        var didChordWithKey: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(config: ShortcutSuperkeyConfig = ShortcutSuperkeyConfig()) {
        self.lock = OSAllocatedUnfairLock(initialState: State(config: config))
    }

    public var config: ShortcutSuperkeyConfig {
        get { lock.withLock { $0.config } }
        set {
            lock.withLock { state in
                state.config = newValue
                state.isActive = false
                state.didChordWithKey = false
            }
        }
    }

    public var isActive: Bool {
        lock.withLock { $0.isActive }
    }

    /// Updates superkey active state from current modifier flags.
    /// Returns a tap-fallback `ShortcutAction` if the superkey was released after a clean tap without pressing any key.
    @discardableResult
    public func handleFlagsChanged(_ modifiers: ShortcutModifiers) -> ShortcutAction? {
        lock.withLock { state in
            guard state.config.isEnabled else {
                state.isActive = false
                state.didChordWithKey = false
                return nil
            }

            let required = state.config.effectiveModifiers
            guard !required.isEmpty else { return nil }

            let normalized = modifiers.canonicalized
            let matchesNow = normalized.isSuperset(of: required)

            if matchesNow && !state.isActive {
                state.isActive = true
                state.didChordWithKey = false
                return nil
            }

            if !matchesNow && state.isActive {
                let shouldEmitTapFallback = !state.didChordWithKey && normalized.isEmpty
                state.isActive = false
                state.didChordWithKey = false
                return shouldEmitTapFallback ? state.config.tapFallbackAction : nil
            }

            return nil
        }
    }

    /// Marks an intervening key press while the superkey is held and returns a normalized `ShortcutKeyCombo`
    /// combining `effectiveModifiers` with `keyCode` when the superkey chord is active.
    public func handleKeyDown(keyCode: UInt16, modifiers: ShortcutModifiers) -> ShortcutKeyCombo? {
        lock.withLock { state in
            guard state.config.isEnabled else { return nil }
            let required = state.config.effectiveModifiers
            guard !required.isEmpty else { return nil }

            let normalized = modifiers.canonicalized
            if state.isActive || normalized.isSuperset(of: required) {
                state.isActive = true
                state.didChordWithKey = true
                let combinedModifiers = normalized.union(required)
                return ShortcutKeyCombo(keyCode: keyCode, modifiers: combinedModifiers)
            }
            return nil
        }
    }

    /// Builds a `ShortcutKeyCombo` using the configured superkey modifiers plus any extra modifiers.
    public func combo(keyCode: UInt16, extraModifiers: ShortcutModifiers = []) -> ShortcutKeyCombo {
        let base = lock.withLock { $0.config.effectiveModifiers }
        return ShortcutKeyCombo(keyCode: keyCode, modifiers: base.union(extraModifiers))
    }
}
