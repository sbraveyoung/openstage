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
    public var liveWindowMoveThreshold: CGFloat
    public var liveFrameProbeMinInterval: TimeInterval

    public init(
        defaultTitleBarHeight: CGFloat = 64,
        resizeBorderExclusion: CGFloat = 6,
        dragHysteresisThreshold: CGFloat = 6,
        liveWindowMoveThreshold: CGFloat = 2.0,
        liveFrameProbeMinInterval: TimeInterval = 0.012
    ) {
        self.defaultTitleBarHeight = max(12, defaultTitleBarHeight)
        self.resizeBorderExclusion = max(0, resizeBorderExclusion)
        self.dragHysteresisThreshold = max(1, dragHysteresisThreshold)
        self.liveWindowMoveThreshold = max(0.5, liveWindowMoveThreshold)
        self.liveFrameProbeMinInterval = max(0, liveFrameProbeMinInterval)
    }
}

/// Detects genuine window title-bar drags using top-edge hit-testing, resize-border exclusion,
/// and movement hysteresis before transitioning to `.dragging`.
public final class TitleBarDragDetector: @unchecked Sendable {
    private struct State {
        var phase: DragDetectionPhase = .idle
        var configuration: TitleBarDragConfiguration
        var candidateInitialFrame: CGRect? = nil
        var lastLiveFrameProbeUptime: TimeInterval = 0
        var candidateGeneration: UInt64 = 0
    }

    private struct LiveFrameProbe {
        let generation: UInt64
        let baseline: CGRect
        let moveThreshold: CGFloat
        let windowID: UInt32
    }

    private enum DragEvaluationResult {
        case resolved(DragDetectionPhase)
        case probeLiveFrame(LiveFrameProbe)
    }

    private let hitTester: any WindowHitTesting
    private let liveWindowFrameProvider: (@Sendable (UInt32) -> CGRect?)?
    private let uptimeProvider: @Sendable () -> TimeInterval
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        hitTester: any WindowHitTesting,
        configuration: TitleBarDragConfiguration = TitleBarDragConfiguration(),
        liveWindowFrameProvider: (@Sendable (UInt32) -> CGRect?)? = nil,
        uptimeProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.hitTester = hitTester
        self.liveWindowFrameProvider = liveWindowFrameProvider
        self.uptimeProvider = uptimeProvider
        self.lock = OSAllocatedUnfairLock(initialState: State(configuration: configuration))
    }

    public var currentPhase: DragDetectionPhase {
        lock.withLock { $0.phase }
    }

    public func reset() {
        lock.withLock {
            $0.phase = .idle
            $0.candidateInitialFrame = nil
            $0.lastLiveFrameProbeUptime = 0
            $0.candidateGeneration &+= 1
        }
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
            state.candidateInitialFrame = nil
            state.lastLiveFrameProbeUptime = 0
            state.candidateGeneration &+= 1
            return next
        }
    }

    /// Processes a mouse pointer event and returns the resulting `DragDetectionPhase`.
    @discardableResult
    public func processPointerEvent(kind: EventTapEventKind, location: CGPoint) -> DragDetectionPhase {
        switch kind {
        case .leftMouseDown:
            guard let rawCandidate = hitTester.windowCandidate(at: location) else {
                reset()
                return .idle
            }
            let candidate: DraggedWindowCandidate
            if let liveWindowFrameProvider {
                guard let liveFrame = liveWindowFrameProvider(rawCandidate.windowID) else {
                    reset()
                    return .idle
                }
                candidate = DraggedWindowCandidate(
                    windowID: rawCandidate.windowID,
                    frame: liveFrame,
                    titleBarHeight: rawCandidate.titleBarHeight
                )
            } else {
                candidate = rawCandidate
            }
            guard isPointInDraggableTitleBar(location, window: candidate) else {
                reset()
                return .idle
            }
            return lock.withLock { state in
                state.candidateGeneration &+= 1
                let next: DragDetectionPhase = .candidate(startLocation: location, window: candidate)
                state.phase = next
                state.candidateInitialFrame = (liveWindowFrameProvider != nil) ? candidate.frame : nil
                state.lastLiveFrameProbeUptime = 0
                return next
            }

        case .leftMouseDragged:
            let now = (liveWindowFrameProvider != nil) ? uptimeProvider() : 0
            let evaluation: DragEvaluationResult = lock.withLock { state in
                switch state.phase {
                case .idle:
                    return .resolved(.idle)

                case let .candidate(startLocation, window):
                    let distance = hypot(location.x - startLocation.x, location.y - startLocation.y)
                    guard distance >= state.configuration.dragHysteresisThreshold else {
                        return .resolved(state.phase)
                    }
                    guard liveWindowFrameProvider != nil else {
                        let next: DragDetectionPhase = .dragging(
                            startLocation: startLocation,
                            currentLocation: location,
                            window: window
                        )
                        state.phase = next
                        return .resolved(next)
                    }
                    if state.lastLiveFrameProbeUptime > 0,
                       (now - state.lastLiveFrameProbeUptime) < state.configuration.liveFrameProbeMinInterval {
                        return .resolved(state.phase)
                    }
                    state.lastLiveFrameProbeUptime = now
                    return .probeLiveFrame(
                        LiveFrameProbe(
                            generation: state.candidateGeneration,
                            baseline: state.candidateInitialFrame ?? window.frame,
                            moveThreshold: state.configuration.liveWindowMoveThreshold,
                            windowID: window.windowID
                        )
                    )

                case let .dragging(startLocation, _, window):
                    let next: DragDetectionPhase = .dragging(
                        startLocation: startLocation,
                        currentLocation: location,
                        window: window
                    )
                    state.phase = next
                    return .resolved(next)
                }
            }
            switch evaluation {
            case let .resolved(phase):
                return phase
            case let .probeLiveFrame(probe):
                let liveFrame = liveWindowFrameProvider?(probe.windowID)
                return lock.withLock { state in
                    guard state.candidateGeneration == probe.generation,
                          case let .candidate(startLocation, currentWindow) = state.phase else {
                        return state.phase
                    }
                    guard let liveFrame else {
                        state.phase = .idle
                        state.candidateInitialFrame = nil
                        state.lastLiveFrameProbeUptime = 0
                        state.candidateGeneration &+= 1
                        return .idle
                    }
                    let originDelta = hypot(
                        liveFrame.origin.x - probe.baseline.origin.x,
                        liveFrame.origin.y - probe.baseline.origin.y
                    )
                    let sizeDelta = abs(liveFrame.width - probe.baseline.width)
                        + abs(liveFrame.height - probe.baseline.height)
                    // Reject active window resizes (e.g. top-edge drag) and require genuine window move.
                    guard sizeDelta <= 2.0 else {
                        state.phase = .idle
                        state.candidateInitialFrame = nil
                        state.lastLiveFrameProbeUptime = 0
                        state.candidateGeneration &+= 1
                        return .idle
                    }
                    guard originDelta >= probe.moveThreshold else {
                        return state.phase
                    }
                    let movedWindow = DraggedWindowCandidate(
                        windowID: currentWindow.windowID,
                        frame: liveFrame,
                        titleBarHeight: currentWindow.titleBarHeight
                    )
                    let next: DragDetectionPhase = .dragging(
                        startLocation: startLocation,
                        currentLocation: location,
                        window: movedWindow
                    )
                    state.phase = next
                    state.candidateInitialFrame = nil
                    state.lastLiveFrameProbeUptime = 0
                    state.candidateGeneration &+= 1
                    return next
                }
            }

        case .leftMouseUp:
            reset()
            return .idle

        case .keyDown, .keyUp, .flagsChanged,
             .rightMouseDown, .rightMouseDragged, .rightMouseUp,
             .otherMouseDown, .otherMouseDragged, .otherMouseUp,
             .mouseMoved, .other:
            return currentPhase
        }
    }
}
