import OpenStagePersistence
import Combine
import CoreGraphics
import Foundation

/// Raw screen/display geometry and flags captured from AppKit (`NSScreen`) and CoreGraphics.
public struct RawDisplayInfo: Sendable, Equatable {
    public let displayID: CGDirectDisplayID
    public let localizedName: String
    public let appKitFrame: CGRect
    public let appKitVisibleFrame: CGRect
    public let primaryDisplayHeight: CGFloat
    public let backingScaleFactor: CGFloat
    public let isMain: Bool
    public let isBuiltIn: Bool
    public let mirroredMasterDisplayID: CGDirectDisplayID?

    public init(
        displayID: CGDirectDisplayID,
        localizedName: String,
        appKitFrame: CGRect,
        appKitVisibleFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        backingScaleFactor: CGFloat = 2.0,
        isMain: Bool,
        isBuiltIn: Bool = false,
        mirroredMasterDisplayID: CGDirectDisplayID? = nil
    ) {
        self.displayID = displayID
        self.localizedName = localizedName
        self.appKitFrame = appKitFrame
        self.appKitVisibleFrame = appKitVisibleFrame
        self.primaryDisplayHeight = primaryDisplayHeight
        self.backingScaleFactor = backingScaleFactor
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
        self.mirroredMasterDisplayID = mirroredMasterDisplayID
    }
}

/// Abstracts live `NSScreen` + CoreGraphics display enumeration for deterministic testing.
public protocol DisplayScreenReading: Sendable {
    func readDisplays() async -> [RawDisplayInfo]
}

/// Immutable snapshot describing a connected display, its hardware fingerprint, safe area, and user nickname.
public struct MonitorSnapshot: Sendable, Equatable, Identifiable {
    public var id: CGDirectDisplayID { displayID }

    public let displayID: CGDirectDisplayID
    public let fingerprint: DisplayFingerprint
    public var stableKey: String { fingerprint.stableKey }

    /// Deterministic 1-based monitor index (primary = 1, others ordered left-to-right, top-to-bottom).
    public let index: Int
    public let localizedName: String
    public let nickname: String?
    public var displayName: String { nickname ?? localizedName }

    /// Full frame in CoreGraphics/AX global top-left coordinates.
    public let frame: CGRect
    /// System visible frame (excluding Menu Bar and Dock) in CoreGraphics/AX global top-left coordinates.
    public let visibleFrame: CGRect
    /// Effective window layout safe area (visibleFrame inset by spacing rule) in CG/AX coordinates.
    public let safeAreaFrame: CGRect

    /// Full frame in AppKit global bottom-left coordinates.
    public let appKitFrame: CGRect
    /// Visible frame in AppKit global bottom-left coordinates.
    public let appKitVisibleFrame: CGRect
    /// Effective safe area in AppKit global bottom-left coordinates.
    public let appKitSafeAreaFrame: CGRect

    public let spacingRule: DisplaySpacingRule
    public let backingScaleFactor: CGFloat
    public let isMain: Bool
    public let isBuiltIn: Bool
    public let mirroredMasterDisplayID: CGDirectDisplayID?
    public var isMirrored: Bool { mirroredMasterDisplayID != nil }
    public let isExcluded: Bool
    public let isPinned: Bool

    public init(
        displayID: CGDirectDisplayID,
        fingerprint: DisplayFingerprint,
        index: Int,
        localizedName: String,
        nickname: String?,
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaFrame: CGRect,
        appKitFrame: CGRect,
        appKitVisibleFrame: CGRect,
        appKitSafeAreaFrame: CGRect,
        spacingRule: DisplaySpacingRule,
        backingScaleFactor: CGFloat,
        isMain: Bool,
        isBuiltIn: Bool,
        mirroredMasterDisplayID: CGDirectDisplayID?,
        isExcluded: Bool = false,
        isPinned: Bool = false
    ) {
        self.displayID = displayID
        self.fingerprint = fingerprint
        self.index = index
        self.localizedName = localizedName
        self.nickname = nickname
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaFrame = safeAreaFrame
        self.appKitFrame = appKitFrame
        self.appKitVisibleFrame = appKitVisibleFrame
        self.appKitSafeAreaFrame = appKitSafeAreaFrame
        self.spacingRule = spacingRule
        self.backingScaleFactor = backingScaleFactor
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
        self.mirroredMasterDisplayID = mirroredMasterDisplayID
        self.isExcluded = isExcluded
        self.isPinned = isPinned
    }
}

/// Topology diff events produced when monitors connect, disconnect, reconfigure, or enter/exit mirroring.
public enum DisplayTopologyEvent: Sendable, Equatable {
    case connected(MonitorSnapshot)
    case disconnected(MonitorSnapshot)
    case reconfigured(MonitorSnapshot)
    case mirrored(displayID: CGDirectDisplayID, masterDisplayID: CGDirectDisplayID)
    case unmirrored(MonitorSnapshot)
}

/// Snapshot + delta events emitted by `DisplayTopologyProviding`.
public struct DisplayTopologyChange: Sendable, Equatable {
    public let monitors: [MonitorSnapshot]
    public let events: [DisplayTopologyEvent]

    public init(monitors: [MonitorSnapshot], events: [DisplayTopologyEvent]) {
        self.monitors = monitors
        self.events = events
    }
}

/// Thread-safe display topology contract consumed by Layout, Core, and UI modules.
public protocol DisplayTopologyProviding: Sendable {
    func connectedMonitors() -> [MonitorSnapshot]
    func monitor(for displayID: CGDirectDisplayID) -> MonitorSnapshot?
    func monitor(for fingerprint: DisplayFingerprint) -> MonitorSnapshot?
    func monitor(containingCGPoint point: CGPoint) -> MonitorSnapshot?
    func monitor(containingCGRect rect: CGRect) -> MonitorSnapshot?
    func monitorStrictlyIntersecting(_ rect: CGRect) -> MonitorSnapshot?
    func safeArea(for displayID: CGDirectDisplayID) -> CGRect?
    func subscribeTopologyChanges() -> AsyncStream<DisplayTopologyChange>
    var topologyPublisher: AnyPublisher<DisplayTopologyChange, Never> { get }
}

public extension DisplayTopologyProviding {
    func monitorStrictlyIntersecting(_ rect: CGRect) -> MonitorSnapshot? {
        let monitors = connectedMonitors()
        let active = monitors.filter { !$0.isMirrored }
        let pool = active.isEmpty ? monitors : active
        guard !pool.isEmpty else { return nil }

        var bestMonitor: MonitorSnapshot?
        var bestArea: CGFloat = 0
        for monitor in pool {
            let intersection = monitor.frame.intersection(rect)
            if !intersection.isNull && !intersection.isEmpty {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestMonitor = monitor
                }
            }
        }
        if let bestMonitor {
            return bestMonitor
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return pool.first(where: { $0.frame.contains(center) })
    }
}
