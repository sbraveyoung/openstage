import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// High-level coordinator over `SkyLightBridging` providing balanced compositor freeze/thaw
/// (`CGSDisableUpdate` / `CGSReenableUpdate`) and private/managed space operations.
public final class WindowSpaceBridge: @unchecked Sendable {
    private struct SpaceState {
        var cachedStashSpaceID: CGSSpaceID?
    }

    private struct FreezeState {
        var freezeDepth: Int = 0
        var freezeConnectionID: CGSConnectionID?
        var watchdogGeneration: UInt64 = 0
        var watchdogTimer: DispatchSourceTimer?
        /// Bumped on every 0 -> 1 freeze acquisition and on every watchdog forced thaw so stale
        /// token-based thaws issued after a watchdog trip never decrement a newer freeze.
        var freezeEpoch: UInt64 = 0
    }

    public let bridge: any SkyLightBridging
    private let maxFreezeDuration: TimeInterval
    private let stateLock = OSAllocatedUnfairLock<SpaceState>(initialState: SpaceState())
    private let stashSpaceLifecycleLock = NSLock()
    private let freezeLock = NSLock()
    private let freezeWatchdogQueue = DispatchQueue(
        label: "com.openstage.skylight.freeze-watchdog",
        qos: .userInteractive
    )
    private var freezeState = FreezeState()

    public init(
        bridge: any SkyLightBridging = SkyLightBridge(),
        maxFreezeDuration: TimeInterval = 0.08
    ) {
        self.bridge = bridge
        self.maxFreezeDuration = max(0, maxFreezeDuration)
    }

    deinit {
        forceThawIfNeeded()
    }

    public var capabilities: SkyLightCapabilities {
        bridge.capabilities
    }

    public var isCompositorFrozen: Bool {
        freezeLock.withLock { freezeState.freezeDepth > 0 }
    }

    public var currentFreezeDepth: Int {
        freezeLock.withLock { freezeState.freezeDepth }
    }

    public var ownedStashSpaceID: CGSSpaceID? {
        stateLock.withLock { $0.cachedStashSpaceID }
    }

    @discardableResult
    public func freezeCompositor() -> Bool {
        freezeLock.withLock { acquireFreezeLocked(maxDuration: nil) }
    }

    /// Token-based freeze: returns the freeze epoch on success. Pass it to `thawCompositor(token:)` so a
    /// thaw that arrives after a watchdog forced thaw is a no-op instead of unbalancing a newer freeze.
    /// `maxDuration` (if given) only applies when this call starts a new 0 -> 1 freeze.
    public func freezeCompositorToken(maxDuration: TimeInterval? = nil) -> UInt64? {
        freezeLock.withLock {
            acquireFreezeLocked(maxDuration: maxDuration) ? freezeState.freezeEpoch : nil
        }
    }

    @discardableResult
    public func thawCompositor(token: UInt64) -> Bool {
        freezeLock.withLock {
            guard freezeState.freezeDepth > 0, freezeState.freezeEpoch == token else { return true }
            return releaseFreezeLocked()
        }
    }

    private func acquireFreezeLocked(maxDuration: TimeInterval?) -> Bool {
        if freezeState.freezeDepth == 0 {
            guard let cid = bridge.mainConnectionID() else { return false }
            let status = bridge.disableUpdate(connectionID: cid)
            if status != 0 {
                OpenStageLog.skylight.warning("CGSDisableUpdate returned non-zero status \(status)")
                return false
            }
            freezeState.freezeConnectionID = cid
            freezeState.freezeDepth = 1
            freezeState.freezeEpoch &+= 1
            freezeState.watchdogGeneration &+= 1
            armFreezeWatchdogLocked(
                generation: freezeState.watchdogGeneration,
                duration: maxDuration.map { max(0, $0) } ?? maxFreezeDuration
            )
            return true
        }
        freezeState.freezeDepth += 1
        return true
    }

    private func releaseFreezeLocked() -> Bool {
        guard freezeState.freezeDepth > 0 else { return true }
        freezeState.freezeDepth -= 1
        if freezeState.freezeDepth == 0 {
            disarmFreezeWatchdogLocked()
            let cid = freezeState.freezeConnectionID
            freezeState.freezeConnectionID = nil
            if let cid {
                let status = bridge.reenableUpdate(connectionID: cid)
                if status != 0 {
                    OpenStageLog.skylight.error("CGSReenableUpdate returned non-zero status \(status)")
                }
                return status == 0
            }
        }
        return true
    }

    @discardableResult
    public func thawCompositor() -> Bool {
        freezeLock.withLock { releaseFreezeLocked() }
    }

    /// Executes `body` under a balanced compositor freeze, guaranteeing `thawCompositor()` even on throw.
    @TaskLocal
    private static var isFreezeSuppressedInCurrentTask: Bool = false

    /// Runs `body` with `withCompositorFrozen` / `withCompositorFrozenAsync` suppressed on the current task
    /// (used while a full-screen GPU transition curtain already masks intermediate window mutations).
    public static func withCompositorFreezeSuppressed<T>(_ body: () throws -> T) rethrows -> T {
        try $isFreezeSuppressedInCurrentTask.withValue(true) {
            try body()
        }
    }

    public func withCompositorFrozen<T>(_ body: () throws -> T) rethrows -> T {
        if Self.isFreezeSuppressedInCurrentTask {
            return try body()
        }
        let acquired = freezeCompositor()
        defer {
            if acquired {
                _ = thawCompositor()
            }
        }
        return try body()
    }

    public func withCompositorFrozenAsync<T>(_ body: () async throws -> T) async rethrows -> T {
        if Self.isFreezeSuppressedInCurrentTask {
            return try await body()
        }
        let acquired = freezeCompositor()
        defer {
            if acquired {
                _ = thawCompositor()
            }
        }
        return try await body()
    }

    public func forceThawIfNeeded() {
        freezeLock.withLock {
            disarmFreezeWatchdogLocked()
            guard freezeState.freezeDepth > 0 else { return }
            freezeState.freezeDepth = 0
            freezeState.freezeEpoch &+= 1
            let cid = freezeState.freezeConnectionID
            freezeState.freezeConnectionID = nil
            if let cid {
                _ = bridge.reenableUpdate(connectionID: cid)
            }
        }
    }

    private func armFreezeWatchdogLocked(generation: UInt64, duration: TimeInterval) {
        freezeState.watchdogTimer?.cancel()
        freezeState.watchdogTimer = nil
        guard duration > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: freezeWatchdogQueue)
        timer.schedule(
            deadline: .now() + duration,
            repeating: .never,
            leeway: .milliseconds(5)
        )
        timer.setEventHandler { [weak self] in
            self?.handleFreezeWatchdogTimeout(expectedGeneration: generation, duration: duration)
        }
        freezeState.watchdogTimer = timer
        timer.resume()
    }

    private func disarmFreezeWatchdogLocked() {
        freezeState.watchdogGeneration &+= 1
        freezeState.watchdogTimer?.cancel()
        freezeState.watchdogTimer = nil
    }

    private func handleFreezeWatchdogTimeout(expectedGeneration: UInt64, duration: TimeInterval) {
        freezeLock.withLock {
            guard freezeState.freezeDepth > 0,
                  freezeState.watchdogGeneration == expectedGeneration else {
                return
            }
            freezeState.watchdogTimer?.cancel()
            freezeState.watchdogTimer = nil
            freezeState.watchdogGeneration &+= 1
            freezeState.freezeEpoch &+= 1
            freezeState.freezeDepth = 0
            let cid = freezeState.freezeConnectionID
            freezeState.freezeConnectionID = nil
            if let cid {
                OpenStageLog.skylight.warning(
                    "Compositor freeze watchdog triggered after \(Int(duration * 1000))ms; forcing CGSReenableUpdate."
                )
                _ = bridge.reenableUpdate(connectionID: cid)
            }
        }
    }

    public func managedDisplaySpaces() -> [ManagedDisplaySpacesSnapshot] {
        guard let cid = bridge.mainConnectionID() else { return [] }
        return bridge.copyManagedDisplaySpaces(connectionID: cid)
    }

    public static func resolveActiveUserSpaceID(
        forDisplayUUID displayUUID: String? = nil,
        in displays: [ManagedDisplaySpacesSnapshot]
    ) -> CGSSpaceID? {
        if let displayUUID,
           let matched = displays.first(where: { $0.displayIdentifier == displayUUID }) {
            if let current = matched.currentSpaceID,
               matched.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
            if let firstUser = matched.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }
        for display in displays {
            if let current = display.currentSpaceID,
               display.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
            if let firstUser = display.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }
        return nil
    }

    public func activeUserSpaceID(forDisplayUUID displayUUID: String? = nil) -> CGSSpaceID? {
        Self.resolveActiveUserSpaceID(forDisplayUUID: displayUUID, in: managedDisplaySpaces())
    }

    public func isValidManagedUserSpace(_ spaceID: CGSSpaceID) -> Bool {
        let displays = managedDisplaySpaces()
        for display in displays {
            if let space = display.spaces.first(where: { $0.spaceID == spaceID }) {
                return space.type == .user
            }
        }
        return false
    }

    public func spacesForWindows(
        _ windowIDs: [WindowID],
        mask: CGSSpaceMask = .userAndManaged
    ) -> [CGSSpaceID] {
        guard let cid = bridge.mainConnectionID(), !windowIDs.isEmpty else { return [] }
        return bridge.copySpacesForWindows(connectionID: cid, mask: mask, windowIDs: windowIDs)
    }

    /// Filters `candidateIDs` down to windows belonging to any display's currently active Space.
    /// Returns `nil` when SkyLight space queries are unavailable so callers can fail-open.
    public func visibleSpaceWindowIDs(from candidateIDs: [WindowID]) -> Set<WindowID>? {
        guard capabilities.hasSpaceQueries else { return nil }
        let displays = managedDisplaySpaces()
        let activeSpaceIDs = Set(displays.compactMap(\.currentSpaceID))
        guard !activeSpaceIDs.isEmpty else { return nil }
        guard !candidateIDs.isEmpty else { return [] }

        var visible = Set<WindowID>()
        for wid in candidateIDs {
            let winSpaces = spacesForWindows([wid], mask: .allSpaces)
            if !Set(winSpaces).isDisjoint(with: activeSpaceIDs) {
                visible.insert(wid)
            }
        }
        return visible
    }

    public func ensurePrivateStashSpace(level: Int32 = 100) -> CGSSpaceID? {
        stashSpaceLifecycleLock.lock()
        defer { stashSpaceLifecycleLock.unlock() }
        guard let cid = bridge.mainConnectionID() else { return nil }
        if let existing = stateLock.withLock({ $0.cachedStashSpaceID }),
           bridge.spaceGetType(connectionID: cid, spaceID: existing) == .privateSpace {
            return existing
        }

        guard let created = bridge.spaceCreate(connectionID: cid, type: 1) else {
            return nil
        }
        _ = bridge.spaceSetAbsoluteLevel(connectionID: cid, spaceID: created, level: level)
        stateLock.withLock { $0.cachedStashSpaceID = created }
        return created
    }

    @discardableResult
    public func destroyPrivateStashSpaceIfOwned() -> Bool {
        stashSpaceLifecycleLock.lock()
        defer { stashSpaceLifecycleLock.unlock() }
        let spaceID = stateLock.withLock { state -> CGSSpaceID? in
            let sid = state.cachedStashSpaceID
            state.cachedStashSpaceID = nil
            return sid
        }
        guard let spaceID, let cid = bridge.mainConnectionID() else { return false }
        return bridge.spaceDestroy(connectionID: cid, spaceID: spaceID) == 0
    }

    @discardableResult
    public func destroySpace(_ spaceID: CGSSpaceID) -> Bool {
        guard spaceID != 0, let cid = bridge.mainConnectionID() else { return false }
        stateLock.withLock { state in
            if state.cachedStashSpaceID == spaceID {
                state.cachedStashSpaceID = nil
            }
        }
        return bridge.spaceDestroy(connectionID: cid, spaceID: spaceID) == 0
    }

    @discardableResult
    public func moveWindowsToPrivateSpace(_ windowIDs: [WindowID], spaceID: CGSSpaceID) -> Bool {
        guard let cid = bridge.mainConnectionID(), !windowIDs.isEmpty, spaceID != 0 else { return false }
        return bridge.spaceAddWindowsAndRemoveFromSpaces(
            connectionID: cid,
            spaceID: spaceID,
            windowIDs: windowIDs,
            mask: .userAndManaged
        )
    }

    @discardableResult
    public func moveWindows(_ windowIDs: [WindowID], toManagedSpace spaceID: CGSSpaceID) -> Bool {
        guard let cid = bridge.mainConnectionID(), !windowIDs.isEmpty, spaceID != 0 else { return false }
        return bridge.moveWindowsToManagedSpace(
            connectionID: cid,
            windowIDs: windowIDs,
            spaceID: spaceID
        )
    }

    @discardableResult
    public func setWindowAlpha(_ alpha: Float, for windowID: WindowID) -> Bool {
        guard let cid = bridge.mainConnectionID() else { return false }
        return bridge.setWindowAlpha(connectionID: cid, windowID: windowID, alpha: alpha) == 0
    }

    public func getWindowAlpha(for windowID: WindowID) -> Float? {
        guard let cid = bridge.mainConnectionID() else { return nil }
        return bridge.getWindowAlpha(connectionID: cid, windowID: windowID)
    }

    @discardableResult
    public func setActiveMenuBarDisplay(identifier: String) -> Bool {
        guard let cid = bridge.mainConnectionID() else { return false }
        return bridge.setActiveMenuBarDisplayIdentifier(connectionID: cid, identifier: identifier) == 0
    }

    public func displayIdentifier(for displayID: CGDirectDisplayID) -> String? {
        bridge.displayIdentifier(for: displayID)
    }
}
