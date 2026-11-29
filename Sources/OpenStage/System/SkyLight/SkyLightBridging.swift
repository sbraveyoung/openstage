import OpenStagePersistence
import CoreGraphics
import Foundation

public typealias CGSConnectionID = Int32
public typealias CGSSpaceID = UInt64

/// Bitmask passed to `CGSCopySpacesForWindows` and `SLSSpaceAddWindowsAndRemoveFromSpaces`.
public struct CGSSpaceMask: RawRepresentable, Sendable, Hashable {
    public let rawValue: Int32

    public init(rawValue: Int32) {
        self.rawValue = rawValue
    }

    public static let userAndManaged = CGSSpaceMask(rawValue: 0x7)
    public static let allSpaces = CGSSpaceMask(rawValue: 0xFF)
}

/// Space classifications returned by `SLSSpaceGetType` and `SLSCopyManagedDisplaySpaces`.
public enum SkyLightSpaceType: Int32, Codable, Sendable, Equatable {
    case user = 0
    case system = 2
    case privateSpace = 3
    case fullscreen = 4
    case unknown = -1

    public init(rawType: Int32) {
        self = SkyLightSpaceType(rawValue: rawType) ?? .unknown
    }
}

/// Pure Swift descriptor of a managed Space from `SLSCopyManagedDisplaySpaces`.
public struct SkyLightSpaceDescriptor: Sendable, Equatable {
    public let spaceID: CGSSpaceID
    public let type: SkyLightSpaceType
    public let rawType: Int32
    public let uuid: String?

    public init(
        spaceID: CGSSpaceID,
        type: SkyLightSpaceType,
        rawType: Int32? = nil,
        uuid: String? = nil
    ) {
        self.spaceID = spaceID
        self.type = type
        self.rawType = rawType ?? type.rawValue
        self.uuid = uuid
    }

    public var isFullscreen: Bool {
        type == .fullscreen || rawType == SkyLightSpaceType.fullscreen.rawValue
    }
}

/// Pure Swift snapshot of one display's managed spaces from `SLSCopyManagedDisplaySpaces`.
public struct ManagedDisplaySpacesSnapshot: Sendable, Equatable {
    public let displayIdentifier: String
    public let currentSpaceID: CGSSpaceID?
    public let spaces: [SkyLightSpaceDescriptor]

    public init(
        displayIdentifier: String,
        currentSpaceID: CGSSpaceID?,
        spaces: [SkyLightSpaceDescriptor]
    ) {
        self.displayIdentifier = displayIdentifier
        self.currentSpaceID = currentSpaceID
        self.spaces = spaces
    }
}

public typealias ManagedDisplaySpaceSnapshot = ManagedDisplaySpacesSnapshot

/// Runtime capability matrix probed via `dlopen`/`dlsym` for `SkyLight.framework`.
public struct SkyLightCapabilities: Sendable, Equatable {
    public let frameworkLoaded: Bool
    public let connection: Bool
    public let updateFreeze: Bool
    public let windowSpaces: Bool
    public let windowAlpha: Bool
    public let managedDisplaySpaces: Bool
    public let privateSpaceLifecycle: Bool
    public let menuBarDisplaySwitch: Bool
    public let displayUUIDBridge: Bool

    public init(
        frameworkLoaded: Bool,
        connection: Bool,
        updateFreeze: Bool,
        windowSpaces: Bool,
        windowAlpha: Bool,
        managedDisplaySpaces: Bool,
        privateSpaceLifecycle: Bool,
        menuBarDisplaySwitch: Bool,
        displayUUIDBridge: Bool
    ) {
        self.frameworkLoaded = frameworkLoaded
        self.connection = connection
        self.updateFreeze = updateFreeze
        self.windowSpaces = windowSpaces
        self.windowAlpha = windowAlpha
        self.managedDisplaySpaces = managedDisplaySpaces
        self.privateSpaceLifecycle = privateSpaceLifecycle
        self.menuBarDisplaySwitch = menuBarDisplaySwitch
        self.displayUUIDBridge = displayUUIDBridge
    }

    public var hasPrivateSpaceStash: Bool {
        frameworkLoaded && connection && privateSpaceLifecycle && windowSpaces
    }

    public var hasAlphaHide: Bool {
        frameworkLoaded && connection && windowAlpha
    }

    public var hasSpaceQueries: Bool {
        frameworkLoaded && connection && windowSpaces && managedDisplaySpaces
    }

    public static let full = SkyLightCapabilities(
        frameworkLoaded: true,
        connection: true,
        updateFreeze: true,
        windowSpaces: true,
        windowAlpha: true,
        managedDisplaySpaces: true,
        privateSpaceLifecycle: true,
        menuBarDisplaySwitch: true,
        displayUUIDBridge: true
    )

    public static let alphaOnly = SkyLightCapabilities(
        frameworkLoaded: true,
        connection: true,
        updateFreeze: true,
        windowSpaces: false,
        windowAlpha: true,
        managedDisplaySpaces: false,
        privateSpaceLifecycle: false,
        menuBarDisplaySwitch: false,
        displayUUIDBridge: true
    )

    public static let unavailable = SkyLightCapabilities(
        frameworkLoaded: false,
        connection: false,
        updateFreeze: false,
        windowSpaces: false,
        windowAlpha: false,
        managedDisplaySpaces: false,
        privateSpaceLifecycle: false,
        menuBarDisplaySwitch: false,
        displayUUIDBridge: false
    )
}

/// Pure Swift, `Sendable` abstraction over `SkyLight.framework` C SPI functions.
/// Zero `CF*` or `Unmanaged` types cross this protocol boundary.
public protocol SkyLightBridging: Sendable {
    var isAvailable: Bool { get }
    var capabilities: SkyLightCapabilities { get }

    func mainConnectionID() -> CGSConnectionID?
    func disableUpdate(connectionID: CGSConnectionID) -> Int32
    func reenableUpdate(connectionID: CGSConnectionID) -> Int32
    func copySpacesForWindows(connectionID: CGSConnectionID, mask: CGSSpaceMask, windowIDs: [WindowID]) -> [CGSSpaceID]
    func setWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID, alpha: Float) -> Int32
    func getWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID) -> Float?
    func copyManagedDisplaySpaces(connectionID: CGSConnectionID) -> [ManagedDisplaySpacesSnapshot]
    func setActiveMenuBarDisplayIdentifier(connectionID: CGSConnectionID, identifier: String) -> Int32
    func spaceCreate(connectionID: CGSConnectionID, type: Int32) -> CGSSpaceID?
    func spaceDestroy(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> Int32
    func spaceSetAbsoluteLevel(connectionID: CGSConnectionID, spaceID: CGSSpaceID, level: Int32) -> Int32
    func spaceGetType(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> SkyLightSpaceType
    func spaceAddWindowsAndRemoveFromSpaces(
        connectionID: CGSConnectionID,
        spaceID: CGSSpaceID,
        windowIDs: [WindowID],
        mask: CGSSpaceMask
    ) -> Bool
    func moveWindowsToManagedSpace(
        connectionID: CGSConnectionID,
        windowIDs: [WindowID],
        spaceID: CGSSpaceID
    ) -> Bool
    func displayIdentifier(for displayID: CGDirectDisplayID) -> String?
}

/// Optional fallback delegate for miniaturize/unminiaturize without coupling `System/SkyLight` to `AXUIElement`.
public protocol WindowMiniaturizing: Sendable {
    func miniaturize(windowID: WindowID) -> Bool
    func unminiaturize(windowID: WindowID) -> Bool
}

/// Optional transition context hook allowing `StageManager` to tell `LiveWindowVisibilityController`
/// which windows belong to the incoming stage (so owning apps with windows in both stages minimize individually instead of hiding app-wide).
public protocol WindowVisibilityContextUpdating: WindowMiniaturizing {
    func prepareTransition(incomingWindowIDs: Set<WindowID>, windowPIDs: [WindowID: pid_t])
    func seedStashedWindows(_ windowPIDs: [WindowID: pid_t])
    func seedStashedWindows(_ windowPIDs: [WindowID: pid_t], minimizedWindowIDs: Set<WindowID>)
    func pruneTrackedWindows(_ windowIDs: [WindowID])
}

public extension WindowVisibilityContextUpdating {
    func seedStashedWindows(_ windowPIDs: [WindowID: pid_t]) {}
    func seedStashedWindows(_ windowPIDs: [WindowID: pid_t], minimizedWindowIDs: Set<WindowID>) {
        seedStashedWindows(windowPIDs)
    }
    func pruneTrackedWindows(_ windowIDs: [WindowID]) {}
}

/// Optional fallback delegate for offscreen frame parking/restoring without coupling `System/SkyLight` to `AXUIElement`.
public protocol WindowFrameParking: Sendable {
    func readFrame(of windowID: WindowID) -> PersistedRect?
    func parkOffscreen(windowID: WindowID, originalFrame: PersistedRect?) -> Bool
    func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool
}
