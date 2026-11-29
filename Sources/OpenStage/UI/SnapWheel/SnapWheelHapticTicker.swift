import AppKit
import Foundation

/// Abstraction over `NSHapticFeedbackManager.NSHapticFeedbackPerformer` for deterministic tests.
public protocol HapticFeedbackPerforming: Sendable {
    @MainActor
    func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        performanceTime: NSHapticFeedbackManager.PerformanceTime
    )
}

/// Live performer backed by `NSHapticFeedbackManager.defaultPerformer`.
public struct LiveHapticFeedbackPerformer: HapticFeedbackPerforming, Sendable {
    public init() {}

    @MainActor
    public func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        performanceTime: NSHapticFeedbackManager.PerformanceTime
    ) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: performanceTime)
    }
}

/// Debounced haptic feedback ticker emitting distinct patterns for sector alignment,
/// outer-ring submenu locking, and action commit.
@MainActor
public final class SnapWheelHapticTicker {
    private enum TargetToken: Equatable {
        case deadZone
        case inner(Int)
        case outer(parent: Int, sub: Int?)
    }

    public var enableHaptics: Bool {
        didSet {
            if enableHaptics && strength == .off {
                strength = .medium
            } else if !enableHaptics && strength != .off {
                strength = .off
            }
        }
    }
    public var strength: SnapWheelHapticStrength {
        didSet {
            let shouldEnable = strength != .off
            if enableHaptics != shouldEnable {
                enableHaptics = shouldEnable
            }
        }
    }
    public let debounceInterval: TimeInterval

    private let performer: any HapticFeedbackPerforming
    private let now: @Sendable () -> TimeInterval
    private var lastToken: TargetToken?
    private var lastFeedbackTimestamp: TimeInterval = -.infinity

    public init(
        performer: any HapticFeedbackPerforming = LiveHapticFeedbackPerformer(),
        enableHaptics: Bool = true,
        strength: SnapWheelHapticStrength? = nil,
        debounceInterval: TimeInterval = 0.025,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        let resolvedStrength = strength ?? (enableHaptics ? .medium : .off)
        self.performer = performer
        self.enableHaptics = resolvedStrength != .off
        self.strength = resolvedStrength
        self.debounceInterval = max(0, debounceInterval)
        self.now = now
    }

    public func reset() {
        lastToken = nil
        lastFeedbackTimestamp = -.infinity
    }

    /// Evaluates selection changes and triggers debounced alignment/levelChange feedback when enabled.
    @discardableResult
    public func update(
        selection: SnapWheelSelectionState,
        enabledOverride: Bool? = nil,
        strengthOverride: SnapWheelHapticStrength? = nil
    ) -> NSHapticFeedbackManager.FeedbackPattern? {
        let effectiveStrength: SnapWheelHapticStrength = {
            if let strengthOverride { return strengthOverride }
            if let enabledOverride {
                return enabledOverride ? (strength == .off ? .medium : strength) : .off
            }
            return enableHaptics ? strength : .off
        }()
        let nextToken = token(for: selection)

        defer { lastToken = nextToken }

        guard effectiveStrength != .off else { return nil }
        guard nextToken != lastToken else { return nil }

        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch effectiveStrength {
        case .off:
            return nil
        case .subtle:
            if case (_, .deadZone) = (lastToken, nextToken) {
                return nil
            }
            pattern = .alignment
        case .medium:
            switch (lastToken, nextToken) {
            case (_, .deadZone):
                // Only tick when leaving active ring back to dead-zone, never on initial dead-zone entry.
                guard let previous = lastToken, previous != .deadZone else {
                    return nil
                }
                pattern = .alignment

            case let (.outer(oldParent, _), .outer(newParent, _)) where oldParent == newParent:
                pattern = .alignment

            case (_, .outer):
                pattern = .levelChange

            case (_, .inner):
                pattern = .alignment
            }
        case .strong:
            if case (_, .deadZone) = (lastToken, nextToken) {
                guard let previous = lastToken, previous != .deadZone else {
                    return nil
                }
                pattern = .alignment
            } else {
                pattern = .levelChange
            }
        }

        let currentTime = now()
        if currentTime - lastFeedbackTimestamp < debounceInterval {
            return nil
        }

        lastFeedbackTimestamp = currentTime
        performer.perform(pattern, performanceTime: .now)
        return pattern
    }

    /// Triggers commit confirmation feedback bypassing boundary-crossing debounce.
    @discardableResult
    public func triggerCommit(
        enabledOverride: Bool? = nil,
        strengthOverride: SnapWheelHapticStrength? = nil
    ) -> NSHapticFeedbackManager.FeedbackPattern? {
        let effectiveStrength: SnapWheelHapticStrength = {
            if let strengthOverride { return strengthOverride }
            if let enabledOverride {
                return enabledOverride ? (strength == .off ? .medium : strength) : .off
            }
            return enableHaptics ? strength : .off
        }()
        guard effectiveStrength != .off else { return nil }
        lastFeedbackTimestamp = now()
        switch effectiveStrength {
        case .off:
            return nil
        case .subtle:
            performer.perform(.alignment, performanceTime: .now)
            return .alignment
        case .medium:
            performer.perform(.generic, performanceTime: .now)
            return .generic
        case .strong:
            performer.perform(.levelChange, performanceTime: .now)
            performer.perform(.generic, performanceTime: .now)
            return .levelChange
        }
    }

    private func token(for selection: SnapWheelSelectionState) -> TargetToken {
        switch selection {
        case .deadZone:
            return .deadZone
        case let .innerSector(index, _, _):
            return .inner(index)
        case let .outerSubmenu(parentIndex, subIndex, _):
            return .outer(parent: parentIndex, sub: subIndex)
        case let .outerRing(index, _, _):
            return .inner(1000 + index)
        case let .outerRingSubmenu(parentIndex, subIndex, _):
            return .outer(parent: 1000 + parentIndex, sub: subIndex)
        }
    }
}
