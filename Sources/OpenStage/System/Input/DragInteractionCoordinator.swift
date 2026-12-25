import CoreGraphics
import Foundation
import os

/// Screen edge / corner proximity detected during a title-bar window drag.
public enum DragScreenEdge: String, Codable, Sendable, Equatable {
    case left
    case right
    case top
    case bottom
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// High-level drag interaction event emitted by `DragInteractionCoordinator` for `Layout` & `UI` overlays.
public struct DragInteractionEvent: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case began
        case moved
        case ended
        case cancelled
    }

    public let kind: Kind
    public let location: CGPoint
    public let startLocation: CGPoint
    public let window: DraggedWindowCandidate
    public let modifiers: ShortcutModifiers
    public let edgeProximity: DragScreenEdge?

    public init(
        kind: Kind,
        location: CGPoint,
        startLocation: CGPoint,
        window: DraggedWindowCandidate,
        modifiers: ShortcutModifiers,
        edgeProximity: DragScreenEdge?
    ) {
        self.kind = kind
        self.location = location
        self.startLocation = startLocation
        self.window = window
        self.modifiers = modifiers
        self.edgeProximity = edgeProximity
    }
}

/// Protocol supplying active display frames in global CG coordinates.
public protocol ScreenBoundsProviding: Sendable {
    func screenFrames() -> [CGRect]
}

/// Thread-safe `CGGetActiveDisplayList` implementation of `ScreenBoundsProviding`.
public struct LiveScreenBoundsProvider: ScreenBoundsProviding, Sendable {
    public init() {}

    public func screenFrames() -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displayIDs, &displayCount) == .success else {
            return []
        }
        return displayIDs.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
    }
}

/// Coordinates title-bar drags across `TitleBarDragDetector` and screen-edge proximity detection,
/// gated by `DesktopExposureProviding` (Red Line 4: cancels/suppresses drag interactions during
/// Mission Control, App Exposé, Show Desktop, or Space transitions).
public final class DragInteractionCoordinator: @unchecked Sendable {
    private struct ActiveDrag {
        let startLocation: CGPoint
        var currentLocation: CGPoint
        let window: DraggedWindowCandidate
        var modifiers: ShortcutModifiers
        var edgeProximity: DragScreenEdge?
    }

    private struct State {
        var activeDrag: ActiveDrag?
        var listeners: [UUID: @Sendable (DragInteractionEvent) -> Void] = [:]
        var exposureObserverToken: UUID?
        var cancellationEpoch: UInt64 = 0
    }

    private let detector: TitleBarDragDetector
    private let desktopExposure: any DesktopExposureProviding
    private let screenBoundsProvider: any ScreenBoundsProviding
    private let edgeTriggerMargin: CGFloat
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        detector: TitleBarDragDetector,
        desktopExposure: any DesktopExposureProviding,
        screenBoundsProvider: any ScreenBoundsProviding = LiveScreenBoundsProvider(),
        edgeTriggerMargin: CGFloat = 18
    ) {
        self.detector = detector
        self.desktopExposure = desktopExposure
        self.screenBoundsProvider = screenBoundsProvider
        self.edgeTriggerMargin = max(2, edgeTriggerMargin)

        let token = desktopExposure.addObserver { [weak self] isExposureActive in
            if isExposureActive {
                self?.cancelActiveDragIfNeeded()
            }
        }
        lock.withLock { $0.exposureObserverToken = token }
    }

    deinit {
        let token = lock.withLock { state -> UUID? in
            let t = state.exposureObserverToken
            state.exposureObserverToken = nil
            state.listeners.removeAll()
            return t
        }
        if let token {
            desktopExposure.removeObserver(token)
        }
    }

    public var isDragging: Bool {
        lock.withLock { $0.activeDrag != nil }
    }

    public var activeDraggedWindowID: UInt32? {
        lock.withLock { $0.activeDrag?.window.windowID }
    }

    @discardableResult
    public func addListener(_ listener: @escaping @Sendable (DragInteractionEvent) -> Void) -> UUID {
        let token = UUID()
        lock.withLock { $0.listeners[token] = listener }
        return token
    }

    public func removeListener(_ token: UUID) {
        lock.withLock { _ = $0.listeners.removeValue(forKey: token) }
    }

    /// Cancels any active drag interaction (e.g. when Mission Control or Show Desktop activates mid-drag).
    @discardableResult
    public func cancelActiveDragIfNeeded() -> DragInteractionEvent? {
        let (cancelledEvent, listeners) = lock.withLock { state -> (DragInteractionEvent?, [@Sendable (DragInteractionEvent) -> Void]) in
            state.cancellationEpoch &+= 1
            detector.reset()
            guard let active = state.activeDrag else {
                return (nil, [])
            }
            state.activeDrag = nil
            let event = DragInteractionEvent(
                kind: .cancelled,
                location: active.currentLocation,
                startLocation: active.startLocation,
                window: active.window,
                modifiers: active.modifiers,
                edgeProximity: nil
            )
            return (event, Array(state.listeners.values))
        }

        if let cancelledEvent {
            for listener in listeners {
                listener(cancelledEvent)
            }
        }
        return cancelledEvent
    }

    /// Processes an incoming pointer event and emits `DragInteractionEvent` updates when permitted.
    @discardableResult
    public func processPointerEvent(
        kind: EventTapEventKind,
        location: CGPoint,
        modifiers: ShortcutModifiers = []
    ) -> DragInteractionEvent? {
        if desktopExposure.isExposureActive {
            return cancelActiveDragIfNeeded()
        }

        let startEpoch = lock.withLock { $0.cancellationEpoch }
        let phase = detector.processPointerEvent(kind: kind, location: location)
        return emitPhase(
            phase,
            kindForIdle: kind,
            location: location,
            modifiers: modifiers,
            startEpoch: startEpoch
        )
    }

    @discardableResult
    public func processObservedWindowMove(
        window: DraggedWindowCandidate,
        previousFrame: CGRect,
        currentFrame: CGRect,
        location: CGPoint,
        modifiers: ShortcutModifiers = []
    ) -> DragInteractionEvent? {
        if desktopExposure.isExposureActive {
            return cancelActiveDragIfNeeded()
        }

        let startEpoch = lock.withLock { $0.cancellationEpoch }
        let phase = detector.processObservedWindowMove(
            window: window,
            previousFrame: previousFrame,
            currentFrame: currentFrame,
            pointerLocation: location
        )
        return emitPhase(
            phase,
            kindForIdle: nil,
            location: location,
            modifiers: modifiers,
            startEpoch: startEpoch
        )
    }

    private func emitPhase(
        _ phase: DragDetectionPhase,
        kindForIdle: EventTapEventKind?,
        location: CGPoint,
        modifiers: ShortcutModifiers,
        startEpoch: UInt64
    ) -> DragInteractionEvent? {
        let edge = computeEdgeProximity(for: location)

        let (emittedEvent, listeners) = lock.withLock { state -> (DragInteractionEvent?, [@Sendable (DragInteractionEvent) -> Void]) in
            // Re-verify Red Line 4 inside the atomic critical section so concurrent exposure transitions
            // between screenFrames() and lock acquisition never leak a stale `.began`/`.moved` drag.
            if desktopExposure.isExposureActive || state.cancellationEpoch != startEpoch {
                state.cancellationEpoch &+= 1
                detector.reset()
                if let active = state.activeDrag {
                    state.activeDrag = nil
                    let cancelled = DragInteractionEvent(
                        kind: .cancelled,
                        location: active.currentLocation,
                        startLocation: active.startLocation,
                        window: active.window,
                        modifiers: active.modifiers,
                        edgeProximity: nil
                    )
                    return (cancelled, Array(state.listeners.values))
                }
                return (nil, [])
            }

            switch phase {
            case .idle:
                guard let kind = kindForIdle else {
                    return (nil, [])
                }
                if let previous = state.activeDrag {
                    state.activeDrag = nil
                    let endKind: DragInteractionEvent.Kind = (kind == .leftMouseUp) ? .ended : .cancelled
                    let event = DragInteractionEvent(
                        kind: endKind,
                        location: location,
                        startLocation: previous.startLocation,
                        window: previous.window,
                        modifiers: modifiers.canonicalized,
                        edgeProximity: edge
                    )
                    return (event, Array(state.listeners.values))
                }
                return (nil, [])

            case .candidate:
                return (nil, [])

            case let .dragging(startLocation, currentLocation, window):
                let wasDragging = state.activeDrag != nil
                state.activeDrag = ActiveDrag(
                    startLocation: startLocation,
                    currentLocation: currentLocation,
                    window: window,
                    modifiers: modifiers.canonicalized,
                    edgeProximity: edge
                )
                let event = DragInteractionEvent(
                    kind: wasDragging ? .moved : .began,
                    location: currentLocation,
                    startLocation: startLocation,
                    window: window,
                    modifiers: modifiers.canonicalized,
                    edgeProximity: edge
                )
                return (event, Array(state.listeners.values))
            }
        }

        if let emittedEvent {
            for listener in listeners {
                listener(emittedEvent)
            }
        }
        return emittedEvent
    }

    public func computeEdgeProximity(for point: CGPoint) -> DragScreenEdge? {
        let frames = screenBoundsProvider.screenFrames()
        guard let screen = frames.first(where: { $0.contains(point) }) else {
            return nil
        }

        let nearLeft = (point.x - screen.minX) <= edgeTriggerMargin
        let nearRight = (screen.maxX - point.x) <= edgeTriggerMargin
        let nearTop = (point.y - screen.minY) <= edgeTriggerMargin
        let nearBottom = (screen.maxY - point.y) <= edgeTriggerMargin

        switch (nearLeft, nearRight, nearTop, nearBottom) {
        case (true, false, true, false): return .topLeft
        case (false, true, true, false): return .topRight
        case (true, false, false, true): return .bottomLeft
        case (false, true, false, true): return .bottomRight
        case (true, false, false, false): return .left
        case (false, true, false, false): return .right
        case (false, false, true, false): return .top
        case (false, false, false, true): return .bottom
        default: return nil
        }
    }
}
