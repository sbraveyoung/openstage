import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Normalized window attributes evaluated by `WindowLayoutEligibility` without coupling
/// `OpenStageLayout` to `OpenStageCore` tracker internals.
public struct WindowLayoutCandidate: Sendable, Equatable, Hashable {
    public let windowID: WindowID
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let appName: String?
    public let title: String
    public let role: String?
    public let subrole: String?
    public let frame: CGRect
    public let displayStableKey: String?
    public let isMinimized: Bool
    public let isFullscreen: Bool
    public let isHiddenByApp: Bool
    public let isResizable: Bool
    public let isMovable: Bool

    public init(
        windowID: WindowID,
        pid: pid_t,
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        title: String = "",
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        frame: CGRect = .zero,
        displayStableKey: String? = nil,
        isMinimized: Bool = false,
        isFullscreen: Bool = false,
        isHiddenByApp: Bool = false,
        isResizable: Bool = true,
        isMovable: Bool = true
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.displayStableKey = displayStableKey
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
        self.isHiddenByApp = isHiddenByApp
        self.isResizable = isResizable
        self.isMovable = isMovable
    }

    public init(
        axSnapshot: AXWindowSnapshot,
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        displayStableKey: String? = nil,
        isHiddenByApp: Bool = false
    ) {
        self.init(
            windowID: axSnapshot.windowID,
            pid: axSnapshot.pid,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            title: axSnapshot.title ?? "",
            role: axSnapshot.role,
            subrole: axSnapshot.subrole,
            frame: axSnapshot.frame,
            displayStableKey: displayStableKey,
            isMinimized: axSnapshot.isMinimized,
            isFullscreen: axSnapshot.isFullscreen,
            isHiddenByApp: isHiddenByApp,
            isResizable: axSnapshot.isResizable,
            isMovable: axSnapshot.isMovable
        )
    }

    public init(identityRecord: WindowIdentityRecord) {
        self.init(
            windowID: identityRecord.windowID,
            pid: identityRecord.pid,
            bundleIdentifier: identityRecord.bundleIdentifier,
            appName: identityRecord.appName,
            title: identityRecord.title ?? "",
            role: identityRecord.role ?? "AXWindow",
            subrole: identityRecord.subrole ?? "AXStandardWindow",
            frame: identityRecord.lastKnownFrame?.cgRect ?? .zero,
            displayStableKey: identityRecord.displayKey,
            isMinimized: identityRecord.isMinimized,
            isFullscreen: identityRecord.isNativeFullScreen,
            isHiddenByApp: false,
            isResizable: true,
            isMovable: true
        )
    }
}

/// Disposition computed for a window under layout eligibility & behavior rules.
public enum WindowLayoutDisposition: String, Codable, Sendable, Equatable, Hashable {
    /// Eligible for automatic BSP tiling, Bento, or Tabbed placement.
    case tile
    /// Remains floating above tiled panes.
    case float
    /// Excluded from automatic tiling, but still eligible for manual snap.
    case ignoreTile
    /// Placed centered inside the display safe area instead of tiled.
    case center
    /// Excluded from all layout management (popup, minimized, fullscreen, non-standard role).
    case exclude
}

/// Complete layout decision produced by `WindowLayoutEligibility`.
public struct WindowLayoutDecision: Sendable, Equatable, Hashable {
    public let disposition: WindowLayoutDisposition
    public let reason: String
    public let effectiveMode: DefaultWindowMode
    public let targetDisplayStableKey: String?

    public init(
        disposition: WindowLayoutDisposition,
        reason: String,
        effectiveMode: DefaultWindowMode,
        targetDisplayStableKey: String? = nil
    ) {
        self.disposition = disposition
        self.reason = reason
        self.effectiveMode = effectiveMode
        self.targetDisplayStableKey = targetDisplayStableKey
    }

    public var isTileEligible: Bool {
        disposition == .tile
    }

    public var isSnapEligible: Bool {
        disposition != .exclude
    }
}

/// Boundary protocol defined in `OpenStageLayout` and implemented in `OpenStageCore/Rules`.
public protocol WindowLayoutEligibility: Sendable {
    func evaluate(
        _ candidate: WindowLayoutCandidate,
        stageMode: DefaultWindowMode,
        displayStableKey: String?
    ) -> WindowLayoutDecision
}

// MARK: - DefaultWindowMode Helpers & Cross-Display Mode Policy

public extension DefaultWindowMode {
    /// Cycles deterministically through `native -> bentoBox -> tabbedLayout -> native`.
    var nextMode: DefaultWindowMode {
        switch self {
        case .native:
            return .bentoBox
        case .bentoBox:
            return .tabbedLayout
        case .tabbedLayout:
            return .native
        }
    }

    var displayTitle: String {
        switch self {
        case .native:
            return "Native"
        case .bentoBox:
            return "Bento Box"
        case .tabbedLayout:
            return "Tabbed Layout"
        }
    }

    /// Maps mode-switching `ShortcutAction` cases to target window mode when applicable.
    init?(shortcutAction: ShortcutAction) {
        switch shortcutAction {
        case .setModeNative:
            self = .native
        case .setModeBentoBox:
            self = .bentoBox
        case .setModeTabbedLayout:
            self = .tabbedLayout
        default:
            return nil
        }
    }
}

/// Resolves effective `DefaultWindowMode` with precedence: display override > stage mode > default mode.
public struct LayoutModePolicy: Codable, Sendable, Equatable {
    public var defaultMode: DefaultWindowMode
    public var displayModeOverrides: [String: DefaultWindowMode]

    public init(
        defaultMode: DefaultWindowMode = .native,
        displayModeOverrides: [String: DefaultWindowMode] = [:]
    ) {
        self.defaultMode = defaultMode
        self.displayModeOverrides = displayModeOverrides
    }

    public func resolveMode(
        stageMode: DefaultWindowMode?,
        displayStableKey: String?
    ) -> DefaultWindowMode {
        if let displayStableKey,
           !displayStableKey.isEmpty,
           let override = displayModeOverrides[displayStableKey] {
            return override
        }
        return stageMode ?? defaultMode
    }

    public func cycleMode(from current: DefaultWindowMode) -> DefaultWindowMode {
        current.nextMode
    }
}
