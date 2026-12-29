@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os

public final class FakeSkyLightBridge: SkyLightBridging, @unchecked Sendable {
    public struct State: Sendable {
        public var capabilities: SkyLightCapabilities
        public var connectionID: CGSConnectionID = 1001
        public var failMainConnection: Bool = false
        public var failDisableUpdate: Bool = false
        public var failReenableUpdate: Bool = false
        public var failSpaceCreate: Bool = false
        public var failSpaceMove: Bool = false
        public var failMoveToManagedSpace: Bool = false
        public var failSetWindowAlpha: Bool = false
        public var failingAlphaWindowIDs: Set<WindowID> = []
        public var failSpaceDestroy: Bool = false

        public var disableUpdateCount: Int = 0
        public var reenableUpdateCount: Int = 0
        public var freezeHistory: [String] = []
        public var getWindowAlphaCallCount: Int = 0
        public var copyManagedDisplaySpacesCallCount: Int = 0
        public var copySpacesForWindowsCallCount: Int = 0

        public var nextPrivateSpaceID: CGSSpaceID = 9000
        public var privateSpaces: Set<CGSSpaceID> = []
        public var destroyedSpaces: [CGSSpaceID] = []
        public var spaceLevels: [CGSSpaceID: Int32] = [:]
        public var managedDisplays: [ManagedDisplaySpacesSnapshot] = []
        public var windowSpaces: [WindowID: Set<CGSSpaceID>] = [:]
        public var windowAlphas: [WindowID: Float] = [:]
        public var activeMenuBarDisplay: String?
        public var displayUUIDByID: [CGDirectDisplayID: String] = [:]

        public init(capabilities: SkyLightCapabilities) {
            self.capabilities = capabilities
        }
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(
        capabilities: SkyLightCapabilities = .full,
        managedDisplays: [ManagedDisplaySpacesSnapshot] = [
            ManagedDisplaySpacesSnapshot(
                displayIdentifier: "DISPLAY-PRIMARY-UUID",
                currentSpaceID: 1,
                spaces: [
                    SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1"),
                    SkyLightSpaceDescriptor(spaceID: 2, type: .user, uuid: "SPACE-2")
                ]
            )
        ]
    ) {
        var initial = State(capabilities: capabilities)
        initial.managedDisplays = managedDisplays
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    public func configure(_ body: @Sendable (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    public func snapshot() -> State {
        lock.withLock { $0 }
    }

    public func resetCallCounts() {
        lock.withLock { state in
            state.copySpacesForWindowsCallCount = 0
            state.copyManagedDisplaySpacesCallCount = 0
            state.getWindowAlphaCallCount = 0
        }
    }

    public var isAvailable: Bool {
        lock.withLock { $0.capabilities.frameworkLoaded && $0.capabilities.connection }
    }

    public var capabilities: SkyLightCapabilities {
        lock.withLock { $0.capabilities }
    }

    public func mainConnectionID() -> CGSConnectionID? {
        lock.withLock { state in
            guard state.capabilities.frameworkLoaded,
                  state.capabilities.connection,
                  !state.failMainConnection else {
                return nil
            }
            return state.connectionID
        }
    }

    public func disableUpdate(connectionID: CGSConnectionID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.updateFreeze, !state.failDisableUpdate else { return -1 }
            state.disableUpdateCount += 1
            state.freezeHistory.append("disable")
            return 0
        }
    }

    public func reenableUpdate(connectionID: CGSConnectionID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.updateFreeze, !state.failReenableUpdate else { return -1 }
            state.reenableUpdateCount += 1
            state.freezeHistory.append("reenable")
            return 0
        }
    }

    public func copySpacesForWindows(
        connectionID: CGSConnectionID,
        mask: CGSSpaceMask,
        windowIDs: [WindowID]
    ) -> [CGSSpaceID] {
        lock.withLock { state in
            state.copySpacesForWindowsCallCount += 1
            guard state.capabilities.windowSpaces else { return [] }
            var result: [CGSSpaceID] = []
            for wid in windowIDs {
                let sids = state.windowSpaces[wid] ?? []
                for sid in sids.sorted() {
                    if mask == .allSpaces || !state.privateSpaces.contains(sid) {
                        result.append(sid)
                    }
                }
            }
            return result
        }
    }

    public func setWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID, alpha: Float) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.windowAlpha,
                  !state.failSetWindowAlpha,
                  !state.failingAlphaWindowIDs.contains(windowID) else {
                return -1
            }
            state.windowAlphas[windowID] = alpha
            return 0
        }
    }

    public func getWindowAlpha(connectionID: CGSConnectionID, windowID: WindowID) -> Float? {
        lock.withLock { state in
            state.getWindowAlphaCallCount += 1
            guard state.capabilities.windowAlpha else { return nil }
            return state.windowAlphas[windowID] ?? 1.0
        }
    }

    public func copyManagedDisplaySpaces(connectionID: CGSConnectionID) -> [ManagedDisplaySpacesSnapshot] {
        lock.withLock { state in
            state.copyManagedDisplaySpacesCallCount += 1
            guard state.capabilities.managedDisplaySpaces else { return [] }
            return state.managedDisplays
        }
    }

    public func setActiveMenuBarDisplayIdentifier(connectionID: CGSConnectionID, identifier: String) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.menuBarDisplaySwitch else { return -1 }
            state.activeMenuBarDisplay = identifier
            return 0
        }
    }

    public func spaceCreate(connectionID: CGSConnectionID, type: Int32) -> CGSSpaceID? {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle, !state.failSpaceCreate else { return nil }
            let sid = state.nextPrivateSpaceID
            state.nextPrivateSpaceID += 1
            state.privateSpaces.insert(sid)
            return sid
        }
    }

    public func spaceDestroy(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failSpaceDestroy,
                  state.privateSpaces.remove(spaceID) != nil else {
                return -1
            }
            state.destroyedSpaces.append(spaceID)
            return 0
        }
    }

    public func spaceSetAbsoluteLevel(connectionID: CGSConnectionID, spaceID: CGSSpaceID, level: Int32) -> Int32 {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle else { return -1 }
            state.spaceLevels[spaceID] = level
            return 0
        }
    }

    public func spaceGetType(connectionID: CGSConnectionID, spaceID: CGSSpaceID) -> SkyLightSpaceType {
        lock.withLock { state in
            if state.privateSpaces.contains(spaceID) {
                return .privateSpace
            }
            for display in state.managedDisplays {
                if let match = display.spaces.first(where: { $0.spaceID == spaceID }) {
                    return match.type
                }
            }
            return .unknown
        }
    }

    public func spaceAddWindowsAndRemoveFromSpaces(
        connectionID: CGSConnectionID,
        spaceID: CGSSpaceID,
        windowIDs: [WindowID],
        mask: CGSSpaceMask
    ) -> Bool {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failSpaceMove,
                  spaceID != 0,
                  !windowIDs.isEmpty else {
                return false
            }
            for wid in windowIDs {
                state.windowSpaces[wid] = [spaceID]
            }
            return true
        }
    }

    public func moveWindowsToManagedSpace(
        connectionID: CGSConnectionID,
        windowIDs: [WindowID],
        spaceID: CGSSpaceID
    ) -> Bool {
        lock.withLock { state in
            guard state.capabilities.privateSpaceLifecycle,
                  !state.failMoveToManagedSpace,
                  spaceID != 0,
                  !windowIDs.isEmpty else {
                return false
            }
            for wid in windowIDs {
                state.windowSpaces[wid] = [spaceID]
            }
            return true
        }
    }

    public func displayIdentifier(for displayID: CGDirectDisplayID) -> String? {
        lock.withLock { $0.displayUUIDByID[displayID] }
    }
}

public final class FakeWindowMiniaturizer: WindowMiniaturizing, @unchecked Sendable {
    public struct State: Sendable {
        public var miniaturizedWindows: Set<WindowID> = []
        public var unminiaturizedHistory: [WindowID] = []
        public var failMiniaturize: Bool = false
        public var failUnminiaturize: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func configure(_ body: @Sendable (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    public func snapshot() -> State {
        lock.withLock { $0 }
    }

    public func miniaturize(windowID: WindowID) -> Bool {
        lock.withLock { state in
            guard !state.failMiniaturize else { return false }
            state.miniaturizedWindows.insert(windowID)
            return true
        }
    }

    public func unminiaturize(windowID: WindowID) -> Bool {
        lock.withLock { state in
            guard !state.failUnminiaturize else { return false }
            state.miniaturizedWindows.remove(windowID)
            state.unminiaturizedHistory.append(windowID)
            return true
        }
    }
}

public final class FakeWindowFrameParker: WindowFrameParking, @unchecked Sendable {
    public struct State: Sendable {
        public var frames: [WindowID: PersistedRect] = [:]
        public var parkedWindows: Set<WindowID> = []
        public var restoredFrames: [WindowID: PersistedRect] = [:]
        public var failPark: Bool = false
        public var failRestore: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func configure(_ body: @Sendable (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    public func snapshot() -> State {
        lock.withLock { $0 }
    }

    public func readFrame(of windowID: WindowID) -> PersistedRect? {
        lock.withLock { $0.frames[windowID] }
    }

    public func parkOffscreen(windowID: WindowID, originalFrame: PersistedRect?) -> Bool {
        lock.withLock { state in
            guard !state.failPark else { return false }
            if let originalFrame {
                state.frames[windowID] = originalFrame
            }
            state.parkedWindows.insert(windowID)
            return true
        }
    }

    public func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        lock.withLock { state in
            guard !state.failRestore else { return false }
            state.parkedWindows.remove(windowID)
            state.frames[windowID] = originalFrame
            state.restoredFrames[windowID] = originalFrame
            return true
        }
    }
}

public final class FakeWatchdogProcessSpawner: WatchdogProcessSpawning, @unchecked Sendable {
    public struct SpawnCall: Sendable, Equatable {
        public let executablePath: String
        public let arguments: [String]
        public let assignedPID: Int32
    }

    private struct State {
        var nextPID: Int32 = 42000
        var spawnCalls: [SpawnCall] = []
        var alivePIDs: Set<Int32> = []
        var terminatedPIDs: [Int32] = []
        var failSpawn: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func setFailSpawn(_ fail: Bool) {
        lock.withLock { $0.failSpawn = fail }
    }

    public func setAlive(_ alive: Bool, pid: Int32) {
        lock.withLock { state in
            if alive {
                state.alivePIDs.insert(pid)
            } else {
                state.alivePIDs.remove(pid)
            }
        }
    }

    public var spawnCalls: [SpawnCall] {
        lock.withLock { $0.spawnCalls }
    }

    public var terminatedPIDs: [Int32] {
        lock.withLock { $0.terminatedPIDs }
    }

    public func spawnWatchdog(executablePath: String, arguments: [String]) throws -> Int32 {
        try lock.withLock { state in
            if state.failSpawn {
                throw WatchdogSpawnError.spawnFailed(errno: EAGAIN)
            }
            let pid = state.nextPID
            state.nextPID += 1
            state.alivePIDs.insert(pid)
            state.spawnCalls.append(
                SpawnCall(executablePath: executablePath, arguments: arguments, assignedPID: pid)
            )
            return pid
        }
    }

    public func isProcessAlive(pid: Int32) -> Bool {
        lock.withLock { $0.alivePIDs.contains(pid) }
    }

    public func terminateProcess(pid: Int32) {
        lock.withLock { state in
            state.alivePIDs.remove(pid)
            state.terminatedPIDs.append(pid)
        }
    }
}

public final class FakeNativeSpaceObserver: NativeSpaceObserving, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public init() {}

    public func startObserving(onActiveSpaceDidChange: @escaping @Sendable () -> Void) {
        lock.withLock { $0 = onActiveSpaceDidChange }
    }

    public func stopObserving() {
        lock.withLock { $0 = nil }
    }

    public func triggerSpaceChange() {
        let handler = lock.withLock { $0 }
        handler?()
    }
}
