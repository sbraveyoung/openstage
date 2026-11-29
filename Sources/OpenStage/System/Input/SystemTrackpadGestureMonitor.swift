import AppKit
import Foundation
import os

/// AppKit-backed fallback/companion monitor for system-level trackpad magnify/rotate/smartMagnify gestures
/// when private `MultitouchSupport.framework` is unavailable or disabled.
public final class SystemTrackpadGestureMonitor: @unchecked Sendable {
    private struct MonitorTokenBox: @unchecked Sendable {
        let token: Any
    }

    private struct State: Sendable {
        var isRunning: Bool = false
        var accumulatedMagnification: CGFloat = 0
        var accumulatedRotation: CGFloat = 0
        var bindings: [TrackpadGesture: ShortcutAction] = [:]
        var monitorToken: MonitorTokenBox?
        var observer: (@Sendable (TrackpadGesture) -> Void)?
    }

    private let actionDispatcher: any ActionDispatching
    private let lock: OSAllocatedUnfairLock<State>
    private let magnifyThreshold: CGFloat
    private let rotateThresholdDegrees: CGFloat

    public init(
        actionDispatcher: any ActionDispatching,
        bindings: [TrackpadGestureBinding] = [],
        magnifyThreshold: CGFloat = 0.25,
        rotateThresholdDegrees: CGFloat = 22.0
    ) {
        self.actionDispatcher = actionDispatcher
        self.magnifyThreshold = max(0.05, magnifyThreshold)
        self.rotateThresholdDegrees = max(5.0, rotateThresholdDegrees)
        var initial = State()
        for binding in bindings where binding.isEnabled {
            initial.bindings[binding.gesture] = binding.action
        }
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.withLock { $0.isRunning }
    }

    public func setGestureObserver(_ observer: (@Sendable (TrackpadGesture) -> Void)?) {
        lock.withLock { $0.observer = observer }
    }

    public func applyBindings(_ bindings: [TrackpadGestureBinding]) {
        lock.withLock { state in
            state.bindings.removeAll()
            for binding in bindings where binding.isEnabled {
                state.bindings[binding.gesture] = binding.action
            }
        }
    }

    @MainActor
    public func start() {
        let already = lock.withLock { state -> Bool in
            if state.isRunning { return true }
            state.isRunning = true
            return false
        }
        guard !already else { return }

        if let token = NSEvent.addGlobalMonitorForEvents(
            matching: [.magnify, .rotate, .smartMagnify],
            handler: { [weak self] event in
                self?.processAppKitGestureEvent(
                    type: event.type,
                    phase: event.phase,
                    magnification: event.magnification,
                    rotation: CGFloat(event.rotation)
                )
            }
        ) {
            let boxed = MonitorTokenBox(token: token)
            lock.withLock { $0.monitorToken = boxed }
        }
    }

    public func stop() {
        let tokenBox = lock.withLock { state -> MonitorTokenBox? in
            state.isRunning = false
            state.accumulatedMagnification = 0
            state.accumulatedRotation = 0
            let prev = state.monitorToken
            state.monitorToken = nil
            return prev
        }
        if let tokenBox {
            if Thread.isMainThread {
                NSEvent.removeMonitor(tokenBox.token)
            } else {
                DispatchQueue.main.async {
                    NSEvent.removeMonitor(tokenBox.token)
                }
            }
        }
    }

    /// Deterministic testable entry point for AppKit gesture events.
    @discardableResult
    public func processAppKitGestureEvent(
        type: NSEvent.EventType,
        phase: NSEvent.Phase,
        magnification: CGFloat = 0,
        rotation: CGFloat = 0
    ) -> TrackpadGesture? {
        let outcome = lock.withLock { state -> (gesture: TrackpadGesture?, action: ShortcutAction?, observer: (@Sendable (TrackpadGesture) -> Void)?) in
            guard state.isRunning else { return (nil, nil, nil) }

            switch type {
            case .magnify:
                if phase == .began {
                    state.accumulatedMagnification = 0
                }
                state.accumulatedMagnification += magnification
                if abs(state.accumulatedMagnification) >= magnifyThreshold {
                    let gesture: TrackpadGesture = state.accumulatedMagnification > 0 ? .threeFingerPinchOut : .threeFingerPinchIn
                    state.accumulatedMagnification = 0
                    return (gesture, state.bindings[gesture], state.observer)
                }
                if phase == .ended || phase == .cancelled {
                    state.accumulatedMagnification = 0
                }
                return (nil, nil, nil)

            case .rotate:
                if phase == .began {
                    state.accumulatedRotation = 0
                }
                state.accumulatedRotation += rotation
                if abs(state.accumulatedRotation) >= rotateThresholdDegrees {
                    let gesture: TrackpadGesture = state.accumulatedRotation > 0 ? .rotateLeft : .rotateRight
                    state.accumulatedRotation = 0
                    return (gesture, state.bindings[gesture], state.observer)
                }
                if phase == .ended || phase == .cancelled {
                    state.accumulatedRotation = 0
                }
                return (nil, nil, nil)

            case .smartMagnify:
                let gesture: TrackpadGesture = .twoFingerTap
                return (gesture, state.bindings[gesture], state.observer)

            default:
                return (nil, nil, nil)
            }
        }

        if let gesture = outcome.gesture {
            outcome.observer?(gesture)
            if let action = outcome.action {
                actionDispatcher.dispatch(action)
            }
        }
        return outcome.gesture
    }
}
