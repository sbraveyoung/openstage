import OpenStagePersistence
import CoreGraphics
import Foundation

/// Typed errors surfaced by the isolated Accessibility perception and mutation subsystem.
public enum AXClientError: Error, Sendable, Equatable, LocalizedError {
    case accessibilityNotTrusted
    case invalidElement
    case invalidWindowID(WindowID)
    case processNotFound(pid_t)
    case cannotComplete(pid_t)
    case attributeUnsupported(String)
    case actionUnsupported(String)
    case apiDisabled
    case symbolUnavailable(String)
    case processInCooldown(pid: pid_t, retryAfter: TimeInterval)
    case readBudgetExhausted(pid: pid_t, retryAfter: TimeInterval)
    case threadStopped(pid_t)
    case axError(Int32, context: String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityNotTrusted:
            return "Accessibility permission is not granted."
        case .invalidElement:
            return "The target AXUIElement is invalid or no longer exists."
        case let .invalidWindowID(windowID):
            return "No accessible window was found for WindowID \(windowID.rawValue)."
        case let .processNotFound(pid):
            return "No running process found for PID \(pid)."
        case let .cannotComplete(pid):
            return "Accessibility IPC could not complete for PID \(pid)."
        case let .attributeUnsupported(attribute):
            return "Accessibility attribute '\(attribute)' is unsupported."
        case let .actionUnsupported(action):
            return "Accessibility action '\(action)' is unsupported."
        case .apiDisabled:
            return "macOS Accessibility API is disabled."
        case let .symbolUnavailable(symbol):
            return "Required Accessibility private symbol '\(symbol)' is unavailable."
        case let .processInCooldown(pid, retryAfter):
            return String(format: "PID %d is in unresponsive AX cooldown (retry in %.2fs).", pid, retryAfter)
        case let .readBudgetExhausted(pid, retryAfter):
            return String(format: "AX read budget exhausted for PID %d (retry in %.2fs).", pid, retryAfter)
        case let .threadStopped(pid):
            return "Dedicated AppAXThread for PID \(pid) has stopped."
        case let .axError(code, context):
            return "Accessibility error \(code) during \(context)."
        }
    }
}

/// Immutable, `Sendable` snapshot of a macOS window read via `AXUIElement`.
public struct AXWindowSnapshot: Sendable, Equatable, Codable {
    public let windowID: WindowID
    public let pid: pid_t
    public let title: String?
    public let role: String?
    public let subrole: String?
    public let identifier: String?
    public let frame: CGRect
    public let isMinimized: Bool
    public let isMain: Bool
    public let isFocused: Bool
    public let isFullscreen: Bool
    public let isResizable: Bool
    public let isMovable: Bool
    public let documentURL: String?

    public init(
        windowID: WindowID,
        pid: pid_t,
        title: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        identifier: String? = nil,
        frame: CGRect,
        isMinimized: Bool = false,
        isMain: Bool = false,
        isFocused: Bool = false,
        isFullscreen: Bool = false,
        isResizable: Bool = true,
        isMovable: Bool = true,
        documentURL: String? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.title = title
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.frame = frame
        self.isMinimized = isMinimized
        self.isMain = isMain
        self.isFocused = isFocused
        self.isFullscreen = isFullscreen
        self.isResizable = isResizable
        self.isMovable = isMovable
        self.documentURL = documentURL
    }
}

/// Result of a single window frame mutation performed through `WindowFrameApplying`.
public struct AXMutationResult: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: pid_t
    public let requestedFrame: CGRect
    public let appliedFrame: CGRect?
    public let succeeded: Bool
    public let durationNanoseconds: UInt64
    public let error: AXClientError?

    public init(
        windowID: WindowID,
        pid: pid_t,
        requestedFrame: CGRect,
        appliedFrame: CGRect?,
        succeeded: Bool,
        durationNanoseconds: UInt64,
        error: AXClientError? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.requestedFrame = requestedFrame
        self.appliedFrame = appliedFrame
        self.succeeded = succeeded
        self.durationNanoseconds = durationNanoseconds
        self.error = error
    }
}

/// Desired frame update request for batch window layout operations.
public struct WindowFrameMutation: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: pid_t?
    public let frame: CGRect
    public let animated: Bool
    public let oneShotUnchecked: Bool
    public let positionOnly: Bool

    public init(
        windowID: WindowID,
        pid: pid_t? = nil,
        frame: CGRect,
        animated: Bool = false,
        oneShotUnchecked: Bool = false,
        positionOnly: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.frame = frame
        self.animated = animated
        self.oneShotUnchecked = oneShotUnchecked
        self.positionOnly = positionOnly
    }
}

/// Normalized AX observer notification categories produced by `AXClientProviding`.
public enum AXObserverEventKind: String, Sendable, Codable, CaseIterable {
    case windowCreated
    case windowDestroyed
    case windowMoved
    case windowResized
    case windowMiniaturized
    case windowDeminiaturized
    case titleChanged
    case focusedWindowChanged
    case mainWindowChanged
    case applicationActivated
    case applicationDeactivated
    case applicationHidden
    case applicationShown
}

/// `Sendable` event payload emitted by `AXObserver` callbacks without leaking `AXUIElement`.
public struct AXObserverNotificationEvent: Sendable, Equatable {
    public let pid: pid_t
    public let windowID: WindowID?
    public let kind: AXObserverEventKind
    public let timestamp: Date

    public init(
        pid: pid_t,
        windowID: WindowID?,
        kind: AXObserverEventKind,
        timestamp: Date = Date()
    ) {
        self.pid = pid
        self.windowID = windowID
        self.kind = kind
        self.timestamp = timestamp
    }
}

/// Boundary protocol bridging `OpenStageLayout` / `OpenStageCore` to `OpenStageSystem` AX frame writes.
public protocol WindowFrameApplying: Sendable {
    func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult
    func applyFrameOneShot(_ frame: CGRect, positionOnly: Bool, to windowID: WindowID) async throws -> AXMutationResult
    func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult]
    func applyBatchFrames(_ mutations: [WindowFrameMutation], freezeCompositor: Bool) async throws -> [AXMutationResult]
    func applyBatchFrames(_ mutations: [WindowFrameMutation], freezeCompositor: Bool, isIntermediateAnimationFrame: Bool) async throws -> [AXMutationResult]
    func acquireAnimationSessionLeases(for mutations: [WindowFrameMutation], excludingPIDs: Set<pid_t>) async -> Set<pid_t>
    func releaseAnimationSessionLeases(for pids: Set<pid_t>) async
    func raiseWindow(_ windowID: WindowID) async throws
    func focusWindow(_ windowID: WindowID) async throws
    func closeWindow(_ windowID: WindowID) async throws
}

public extension WindowFrameApplying {
    func applyFrameOneShot(
        _ frame: CGRect,
        positionOnly: Bool,
        to windowID: WindowID
    ) async throws -> AXMutationResult {
        try await applyFrame(frame, to: windowID, animated: false)
    }

    func applyBatchFrames(_ mutations: [WindowFrameMutation], freezeCompositor: Bool) async throws -> [AXMutationResult] {
        try await applyBatchFrames(mutations)
    }

    func applyBatchFrames(_ mutations: [WindowFrameMutation], freezeCompositor: Bool, isIntermediateAnimationFrame: Bool) async throws -> [AXMutationResult] {
        try await applyBatchFrames(mutations, freezeCompositor: freezeCompositor)
    }

    func acquireAnimationSessionLeases(for mutations: [WindowFrameMutation], excludingPIDs: Set<pid_t>) async -> Set<pid_t> {
        []
    }

    func releaseAnimationSessionLeases(for pids: Set<pid_t>) async {}
}
