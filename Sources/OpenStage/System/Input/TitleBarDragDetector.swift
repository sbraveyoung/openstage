import CoreGraphics
import Foundation
import os

/// Candidate window returned by `WindowHitTesting` for title-bar drag detection.
public struct DraggedWindowCandidate: Sendable, Equatable {
    public let windowID: UInt32
    public let frame: CGRect
    public let titleBarHeight: CGFloat

    public init(windowID: UInt32, frame: CGRect, titleBarHeight: CGFloat = 38) {
        self.windowID = windowID
        self.frame = frame
        self.titleBarHeight = titleBarHeight
    }
}

/// Protocol abstracting hit-testing a global screen coordinate to a draggable window candidate.
public protocol WindowHitTesting: Sendable {
    func windowCandidate(at point: CGPoint) -> DraggedWindowCandidate?
}

/// Current state of `TitleBarDragDetector`.
public enum DragDetectionPhase: Sendable, Equatable {
    case idle
    case candidate(startLocation: CGPoint, window: DraggedWindowCandidate)
    case dragging(startLocation: CGPoint, currentLocation: CGPoint, window: DraggedWindowCandidate)
}

/// Configuration parameters for title-bar hit region, border exclusion, and drag hysteresis.
public struct TitleBarDragConfiguration: Sendable, Equatable {
    public var defaultTitleBarHeight: CGFloat
    public var resizeBorderExclusion: CGFloat
    public var dragHysteresisThreshold: CGFloat

    public init(
        defaultTitleBarHeight: CGFloat = 64,
        resizeBorderExclusion: CGFloat = 6,
        dragHysteresisThreshold: CGFloat = 6
    ) {
        self.defaultTitleBarHeight = max(12, defaultTitleBarHeight)
        self.resizeBorderExclusion = max(0, resizeBorderExclusion)
        self.dragHysteresisThreshold = max(1, dragHysteresisThreshold)
    }
}

/// Detects genuine window title-bar drags using top-edge hit-testing, resize-border exclusion,
/// and movement hysteresis before transitioning to `.dragging`.
public final class TitleBarDragDetector: @unchecked Sendable {
    private struct State {
        var phase: DragDetectionPhase = .idle
        var configuration: TitleBarDragConfiguration
    }

    private let hitTester: any WindowHitTesting
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        hitTester: any WindowHitTesting,
        configuration: TitleBarDragConfiguration = TitleBarDragConfiguration()
    ) {
        self.hitTester = hitTester
        self.lock = OSAllocatedUnfairLock(initialState: State(configuration: configuration))
    }

    public var currentPhase: DragDetectionPhase {
        lock.withLock { $0.phase }
    }

    public func reset() {
        lock.withLock { $0.phase = .idle }
    }

    /// Evaluates whether `point` lies inside the draggable title-bar strip (excluding resize borders)
    /// in CG global screen coordinates (top-left origin).
    public func isPointInDraggableTitleBar(_ point: CGPoint, window: DraggedWindowCandidate) -> Bool {
        let config = lock.withLock { $0.configuration }
        let border = config.resizeBorderExclusion
        let effectiveTitleBarHeight = max(config.defaultTitleBarHeight, window.titleBarHeight)

        let minX = window.frame.minX + border
        let maxX = window.frame.maxX - border
        let minY = window.frame.minY + border
        let maxY = min(window.frame.maxY - border, window.frame.minY + effectiveTitleBarHeight)

        guard minX < maxX, minY < maxY else { return false }
        return point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    /// Detects a real OS window drag from actual window frame movement (supporting custom-chrome,
    /// borderless, or tall-tabbar apps such as Kitty, Chrome, and Electron where clicking outside
    /// a fixed 38pt band still drags the window).
    @discardableResult
    public func processObservedWindowMove(
        window: DraggedWindowCandidate,
        previousFrame: CGRect,
        currentFrame: CGRect,
        pointerLocation: CGPoint
    ) -> DragDetectionPhase {
        let originDelta = hypot(
            currentFrame.origin.x - previousFrame.origin.x,
            currentFrame.origin.y - previousFrame.origin.y
        )
        let sizeDelta = abs(currentFrame.width - previousFrame.width) + abs(currentFrame.height - previousFrame.height)
        let threshold = lock.withLock { $0.configuration.dragHysteresisThreshold }
        // Ignore pure window resizes (origin fixed or size changing significantly).
        guard originDelta >= threshold, sizeDelta <= 2.0 else {
            return currentPhase
        }
        return lock.withLock { state in
            let startLoc: CGPoint
            switch state.phase {
            case let .candidate(start, _), let .dragging(start, _, _):
                startLoc = start
            case .idle:
                startLoc = pointerLocation
            }
            let next: DragDetectionPhase = .dragging(
                startLocation: startLoc,
                currentLocation: pointerLocation,
                window: window
            )
            state.phase = next
            return next
        }
    }

    /// Processes a mouse pointer event and returns the resulting `DragDetectionPhase`.
    @discardableResult
    public func processPointerEvent(kind: EventTapEventKind, location: CGPoint) -> DragDetectionPhase {
        switch kind {
        case .leftMouseDown:
            guard let candidate = hitTester.windowCandidate(at: location),
                  isPointInDraggableTitleBar(location, window: candidate) else {
                lock.withLock { $0.phase = .idle }
                return .idle
            }
            let next: DragDetectionPhase = .candidate(startLocation: location, window: candidate)
            lock.withLock { $0.phase = next }
            return next

        case .leftMouseDragged:
            return lock.withLock { state in
                switch state.phase {
                case .idle:
                    return .idle

                case let .candidate(startLocation, window):
                    let distance = hypot(location.x - startLocation.x, location.y - startLocation.y)
                    if distance >= state.configuration.dragHysteresisThreshold {
                        let next: DragDetectionPhase = .dragging(
                            startLocation: startLocation,
                            currentLocation: location,
                            window: window
                        )
                        state.phase = next
                        return next
                    }
                    return state.phase

                case let .dragging(startLocation, _, window):
                    let next: DragDetectionPhase = .dragging(
                        startLocation: startLocation,
                        currentLocation: location,
                        window: window
                    )
                    state.phase = next
                    return next
                }
            }

        case .leftMouseUp:
            lock.withLock { $0.phase = .idle }
            return .idle

        case .keyDown, .keyUp, .flagsChanged,
             .rightMouseDown, .rightMouseDragged, .rightMouseUp,
             .otherMouseDown, .otherMouseDragged, .otherMouseUp,
             .mouseMoved, .other:
            return currentPhase
        }
    }
}
