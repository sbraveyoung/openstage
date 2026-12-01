import ApplicationServices
import OpenStagePersistence
import CoreGraphics
import Darwin
import Foundation

/// Live `dlopen`/`dlsym` bridge to macOS `SkyLight.framework` C SPIs.
///
/// Verified macOS arm64 ABI invariants:
/// - `SLSBridgedSpace*Operation` are Objective-C classes, NOT C functions — never `dlsym` them.
/// - `CGSSetWindowAlpha` / `CGSGetWindowAlpha` take 32-bit `Float` (`Float32`), NEVER `Double`/`CGFloat`.
/// - `SLSSpaceAddWindowsAndRemoveFromSpaces` takes 4 args `(cid, spaceID, cfWinArray, mask)` and returns `Void`.
/// - `SLSMoveWindowsToManagedSpace` takes 3 args `(cid, cfWinArray, spaceID)` and returns `Void`.
public final class SkyLightBridge: SkyLightBridging, @unchecked Sendable {
    public static let defaultFrameworkPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias DisableUpdateFn = @convention(c) (Int32) -> Int32
    private typealias ReenableUpdateFn = @convention(c) (Int32) -> Int32
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SetWindowAlphaFn = @convention(c) (Int32, UInt32, Float) -> Int32
    private typealias GetWindowAlphaFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SetActiveMenuBarDisplayFn = @convention(c) (Int32, CFString) -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SpaceDestroyFn = @convention(c) (Int32, UInt64) -> Int32
    private typealias SpaceSetAbsoluteLevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias SpaceGetTypeFn = @convention(c) (Int32, UInt64) -> Int32
    private typealias SpaceAddWindowsAndRemoveFromSpacesFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias MoveWindowsToManagedSpaceFn = @convention(c) (Int32, CFArray, UInt64) -> Void

    private struct ResolvedSymbols {
        let handle: UnsafeMutableRawPointer?
        let mainConnectionID: MainConnectionIDFn?
        let disableUpdate: DisableUpdateFn?
        let reenableUpdate: ReenableUpdateFn?
        let copySpacesForWindows: CopySpacesForWindowsFn?
        let setWindowAlpha: SetWindowAlphaFn?
        let getWindowAlpha: GetWindowAlphaFn?
        let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
        let setActiveMenuBarDisplayIdentifier: SetActiveMenuBarDisplayFn?
        let spaceCreate: SpaceCreateFn?
        let spaceDestroy: SpaceDestroyFn?
        let spaceSetAbsoluteLevel: SpaceSetAbsoluteLevelFn?
        let spaceGetType: SpaceGetTypeFn?
        let spaceAddWindowsAndRemoveFromSpaces: SpaceAddWindowsAndRemoveFromSpacesFn?
        let moveWindowsToManagedSpace: MoveWindowsToManagedSpaceFn?
    }

    public let frameworkPath: String
    public let capabilities: SkyLightCapabilities
    private let symbols: ResolvedSymbols

    public init(frameworkPath: String = SkyLightBridge.defaultFrameworkPath) {
        self.frameworkPath = frameworkPath

        guard let handle = dlopen(frameworkPath, RTLD_LAZY | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            OpenStageLog.skylight.error("Failed to dlopen SkyLight at \(frameworkPath): \(reason)")
            self.symbols = ResolvedSymbols(
                handle: nil,
                mainConnectionID: nil,
                disableUpdate: nil,
                reenableUpdate: nil,
                copySpacesForWindows: nil,
                setWindowAlpha: nil,
                getWindowAlpha: nil,
                copyManagedDisplaySpaces: nil,
                setActiveMenuBarDisplayIdentifier: nil,
                spaceCreate: nil,
                spaceDestroy: nil,
                spaceSetAbsoluteLevel: nil,
                spaceGetType: nil,
                spaceAddWindowsAndRemoveFromSpaces: nil,
                moveWindowsToManagedSpace: nil
            )
            self.capabilities = .unavailable
            return
        }

        let mainConnectionID: MainConnectionIDFn? = Self.resolve(handle, names: ["CGSMainConnectionID", "SLSMainConnectionID"])
        let disableUpdate: DisableUpdateFn? = Self.resolve(handle, names: ["CGSDisableUpdate", "SLSDisableUpdate"])
        let reenableUpdate: ReenableUpdateFn? = Self.resolve(handle, names: ["CGSReenableUpdate", "SLSReenableUpdate"])
        let copySpacesForWindows: CopySpacesForWindowsFn? = Self.resolve(
            handle,
            names: ["CGSCopySpacesForWindows", "SLSCopySpacesForWindows"]
        )
        let setWindowAlpha: SetWindowAlphaFn? = Self.resolve(handle, names: ["CGSSetWindowAlpha", "SLSSetWindowAlpha"])
        let getWindowAlpha: GetWindowAlphaFn? = Self.resolve(handle, names: ["CGSGetWindowAlpha", "SLSGetWindowAlpha"])
        let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn? = Self.resolve(
            handle,
            names: ["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"]
        )
        let setActiveMenuBarDisplay: SetActiveMenuBarDisplayFn? = Self.resolve(
            handle,
            names: ["SLSSetActiveMenuBarDisplayIdentifier"]
        )
        let spaceCreate: SpaceCreateFn? = Self.resolve(handle, names: ["SLSSpaceCreate"])
        let spaceDestroy: SpaceDestroyFn? = Self.resolve(handle, names: ["SLSSpaceDestroy"])
        let spaceSetAbsoluteLevel: SpaceSetAbsoluteLevelFn? = Self.resolve(handle, names: ["SLSSpaceSetAbsoluteLevel"])
        let spaceGetType: SpaceGetTypeFn? = Self.resolve(handle, names: ["SLSSpaceGetType"])
        let spaceAddWindows: SpaceAddWindowsAndRemoveFromSpacesFn? = Self.resolve(
            handle,
            names: ["SLSSpaceAddWindowsAndRemoveFromSpaces"]
        )
        let moveWindows: MoveWindowsToManagedSpaceFn? = Self.resolve(handle, names: ["SLSMoveWindowsToManagedSpace"])

        self.symbols = ResolvedSymbols(
            handle: handle,
            mainConnectionID: mainConnectionID,
            disableUpdate: disableUpdate,
            reenableUpdate: reenableUpdate,
            copySpacesForWindows: copySpacesForWindows,
            setWindowAlpha: setWindowAlpha,
            getWindowAlpha: getWindowAlpha,
            copyManagedDisplaySpaces: copyManagedDisplaySpaces,
            setActiveMenuBarDisplayIdentifier: setActiveMenuBarDisplay,
            spaceCreate: spaceCreate,
            spaceDestroy: spaceDestroy,
            spaceSetAbsoluteLevel: spaceSetAbsoluteLevel,
            spaceGetType: spaceGetType,
            spaceAddWindowsAndRemoveFromSpaces: spaceAddWindows,
            moveWindowsToManagedSpace: moveWindows
        )

        self.capabilities = SkyLightCapabilities(
            frameworkLoaded: true,
            connection: mainConnectionID != nil,
            updateFreeze: disableUpdate != nil && reenableUpdate != nil,
            windowSpaces: copySpacesForWindows != nil,
            windowAlpha: setWindowAlpha != nil,
            managedDisplaySpaces: copyManagedDisplaySpaces != nil,
            privateSpaceLifecycle: spaceCreate != nil
                && spaceDestroy != nil
                && spaceAddWindows != nil
                && moveWindows != nil,
            menuBarDisplaySwitch: setActiveMenuBarDisplay != nil,
            displayUUIDBridge: true
        )
    }

    public var isAvailable: Bool {
        capabilities.frameworkLoaded && capabilities.connection
    }

    public func mainConnectionID() -> CGSConnectionID? {
        guard let fn = symbols.mainConnectionID else { return nil }
        let cid = fn()
        return cid != 0 ? cid : nil
    }

    public func disableUpdate(connectionID: CGSConnectionID) -> Int32 {
        guard let fn = symbols.disableUpdate else { return -1 }
        return fn(connectionID)
    }

    public func reenableUpdate(connectionID: CGSConnectionID) -> Int32 {
        guard let fn = symbols.reenableUpdate else { return -1 }
        return fn(connectionID)
    }

    public func copySpacesForWindows(
        connectionID: CGSConnectionID,
        mask: CGSSpaceMask,
        windowIDs: [WindowID]
    ) -> [CGSSpaceID] {
        guard !windowIDs.isEmpty, let fn = symbols.copySpacesForWindows else { return [] }
        let cfWindows = windowIDs.map { NSNumber(value: $0.rawValue) } as CFArray
        guard let unmanaged = fn(connectionID, mask.rawValue, cfWindows) else { return [] }
        let rawArray = unmanaged.takeRetainedValue() as NSArray
        return rawArray.compactMap { ($0 as? NSNumber)?.uint64Value }
    }

    public func setWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID, alpha: Float) -> Int32 {
        guard let fn = symbols.setWindowAlpha else { return -1 }
        let status = fn(connectionID, windowID.rawValue, alpha)
        if status == 0 && alpha < 0.05 {
            // Under SIP on modern macOS, WindowServer ignores cross-process alpha hides or blocks readback.
            guard let readBack = getWindowAlpha(connectionID: connectionID, windowID: windowID),
                  readBack <= 0.5 else {
                return -1
            }
        }
        return status
    }

    public func getWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID) -> Float? {
        guard let fn = symbols.getWindowAlpha else { return nil }
        var alpha: Float = 1.0
        let status = fn(connectionID, windowID.rawValue, &alpha)
        return status == 0 ? alpha : nil
    }

    public func copyManagedDisplaySpaces(connectionID: CGSConnectionID) -> [ManagedDisplaySpacesSnapshot] {
        guard let fn = symbols.copyManagedDisplaySpaces else { return [] }
        guard let unmanaged = fn(connectionID) else { return [] }
        let rawDisplays = unmanaged.takeRetainedValue() as NSArray
        var result: [ManagedDisplaySpacesSnapshot] = []
        result.reserveCapacity(rawDisplays.count)

        for item in rawDisplays {
            guard let dict = item as? [String: Any],
                  let displayIdentifier = dict["Display Identifier"] as? String else {
                continue
            }

            let currentSpaceDict = dict["Current Space"] as? [String: Any]
            let currentSpaceID = currentSpaceDict.flatMap(Self.extractSpaceID(from:))

            let rawSpaces = dict["Spaces"] as? [[String: Any]] ?? []
            let descriptors: [SkyLightSpaceDescriptor] = rawSpaces.compactMap { spaceDict in
                guard let spaceID = Self.extractSpaceID(from: spaceDict) else { return nil }
                let rawType = (spaceDict["type"] as? NSNumber)?.int32Value ?? 0
                let uuid = spaceDict["uuid"] as? String
                return SkyLightSpaceDescriptor(
                    spaceID: spaceID,
                    type: SkyLightSpaceType(rawType: rawType),
                    rawType: rawType,
                    uuid: uuid
                )
            }

            result.append(
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: displayIdentifier,
                    currentSpaceID: currentSpaceID,
                    spaces: descriptors
                )
            )
        }

        return result
    }

    public func setActiveMenuBarDisplayIdentifier(connectionID: CGSConnectionID, identifier: String) -> Int32 {
        guard let fn = symbols.setActiveMenuBarDisplayIdentifier else { return -1 }
        return fn(connectionID, identifier as CFString)
    }

    public func spaceCreate(connectionID: CGSConnectionID, type: Int32 = 1) -> CGSSpaceID? {
        guard let fn = symbols.spaceCreate else { return nil }
        let sid = fn(connectionID, type, nil)
        return sid != 0 ? sid : nil
    }

    public func spaceDestroy(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> Int32 {
        guard spaceID != 0, let fn = symbols.spaceDestroy else { return -1 }
        return fn(connectionID, spaceID)
    }

    public func spaceSetAbsoluteLevel(
        connectionID: CGSConnectionID,
        spaceID: CGSSpaceID,
        level: Int32
    ) -> Int32 {
        guard spaceID != 0, let fn = symbols.spaceSetAbsoluteLevel else { return -1 }
        return fn(connectionID, spaceID, level)
    }

    public func spaceGetType(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> SkyLightSpaceType {
        guard spaceID != 0, let fn = symbols.spaceGetType else { return .unknown }
        return SkyLightSpaceType(rawType: fn(connectionID, spaceID))
    }

    public func spaceAddWindowsAndRemoveFromSpaces(
        connectionID: CGSConnectionID,
        spaceID: CGSSpaceID,
        windowIDs: [WindowID],
        mask: CGSSpaceMask
    ) -> Bool {
        guard spaceID != 0, !windowIDs.isEmpty, let fn = symbols.spaceAddWindowsAndRemoveFromSpaces else {
            return false
        }
        if windowIDs.count == 1 {
            let beforeUserSpaces = Set(copySpacesForWindows(connectionID: connectionID, mask: .userAndManaged, windowIDs: windowIDs))
            let cfWindows = windowIDs.map { NSNumber(value: $0.rawValue) } as CFArray
            fn(connectionID, spaceID, cfWindows, mask.rawValue)
            let afterAllSpaces = Set(copySpacesForWindows(connectionID: connectionID, mask: .allSpaces, windowIDs: windowIDs))
            if afterAllSpaces.contains(spaceID) {
                return true
            }
            // On macOS Tahoe 26, SLSCopySpacesForWindows can omit private spaces once removed from user spaces.
            let afterUserSpaces = Set(copySpacesForWindows(connectionID: connectionID, mask: .userAndManaged, windowIDs: windowIDs))
            return !beforeUserSpaces.isEmpty && afterUserSpaces.isDisjoint(with: beforeUserSpaces)
        }

        let beforeUserSpacesByWID = Dictionary(
            uniqueKeysWithValues: windowIDs.map { wid in
                (wid, Set(copySpacesForWindows(connectionID: connectionID, mask: .userAndManaged, windowIDs: [wid])))
            }
        )
        let cfWindows = windowIDs.map { NSNumber(value: $0.rawValue) } as CFArray
        fn(connectionID, spaceID, cfWindows, mask.rawValue)
        return windowIDs.allSatisfy { wid in
            let afterAllSpaces = Set(copySpacesForWindows(connectionID: connectionID, mask: .allSpaces, windowIDs: [wid]))
            if afterAllSpaces.contains(spaceID) {
                return true
            }
            let beforeUserSpaces = beforeUserSpacesByWID[wid] ?? []
            let afterUserSpaces = Set(copySpacesForWindows(connectionID: connectionID, mask: .userAndManaged, windowIDs: [wid]))
            return !beforeUserSpaces.isEmpty && afterUserSpaces.isDisjoint(with: beforeUserSpaces)
        }
    }

    public func moveWindowsToManagedSpace(
        connectionID: CGSConnectionID,
        windowIDs: [WindowID],
        spaceID: CGSSpaceID
    ) -> Bool {
        guard spaceID != 0, !windowIDs.isEmpty, let fn = symbols.moveWindowsToManagedSpace else {
            return false
        }
        let cfWindows = windowIDs.map { NSNumber(value: $0.rawValue) } as CFArray
        fn(connectionID, cfWindows, spaceID)
        return true
    }

    public func displayIdentifier(for displayID: CGDirectDisplayID) -> String? {
        guard let unmanagedUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else {
            return nil
        }
        let uuid = unmanagedUUID.takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private static func resolve<Fn>(_ handle: UnsafeMutableRawPointer, names: [String]) -> Fn? {
        for name in names {
            if let sym = dlsym(handle, name) {
                return unsafeBitCast(sym, to: Fn.self)
            }
        }
        return nil
    }

    private static func extractSpaceID(from dict: [String: Any]) -> CGSSpaceID? {
        if let id64 = (dict["id64"] as? NSNumber)?.uint64Value, id64 != 0 {
            return id64
        }
        if let managedID = (dict["ManagedSpaceID"] as? NSNumber)?.uint64Value, managedID != 0 {
            return managedID
        }
        return nil
    }
}

public typealias LiveSkyLightBridge = SkyLightBridge
