import AppKit
import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// Observes macOS native Space transitions (`NSWorkspace.activeSpaceDidChangeNotification`)
/// without requiring live AppKit notifications during deterministic unit tests.
public protocol NativeSpaceObserving: Sendable {
    func startObserving(onActiveSpaceDidChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

/// Live `NSWorkspace.shared.notificationCenter` observer for active Space changes.
public final class WorkspaceNativeSpaceObserver: NativeSpaceObserving, @unchecked Sendable {
    private final class NotificationTokenBox: @unchecked Sendable {
        let rawToken: any NSObjectProtocol

        init(_ rawToken: any NSObjectProtocol) {
            self.rawToken = rawToken
        }
    }

    private let stateLock = OSAllocatedUnfairLock<NotificationTokenBox?>(initialState: nil)

    public init() {}

    deinit {
        stopObserving()
    }

    public func startObserving(onActiveSpaceDidChange: @escaping @Sendable () -> Void) {
        stopObserving()
        let rawToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            onActiveSpaceDidChange()
        }
        let boxed = NotificationTokenBox(rawToken)
        stateLock.withLock { $0 = boxed }
    }

    public func stopObserving() {
        let boxed = stateLock.withLock { current -> NotificationTokenBox? in
            let existing = current
            current = nil
            return existing
        }
        if let boxed {
            NSWorkspace.shared.notificationCenter.removeObserver(boxed.rawToken)
        }
    }
}

/// Character-grid quantization tolerance policy preventing infinite relayout loops for
/// terminal emulators and monospaced grid editors (e.g., `Terminal`, `iTerm2`, `kitty`, `Ghostty`, `Alacritty`).
public struct TerminalGridQuantizationPolicy: Sendable, Equatable {
    public static let defaultTerminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "dev.warp.Warp-Stable",
        "co.zeit.hyper",
        "org.gnu.Emacs",
        "org.vim.MacVim"
    ]

    public let terminalBundleIDs: Set<String>
    public let standardOriginTolerance: CGFloat
    public let standardSizeTolerance: CGFloat
    public let gridOriginTolerance: CGFloat
    public let defaultGridCellSize: CGSize

    public init(
        terminalBundleIDs: Set<String> = Self.defaultTerminalBundleIDs,
        standardOriginTolerance: CGFloat = 2.0,
        standardSizeTolerance: CGFloat = 2.0,
        gridOriginTolerance: CGFloat = 4.0,
        defaultGridCellSize: CGSize = CGSize(width: 24.0, height: 32.0)
    ) {
        self.terminalBundleIDs = Set(terminalBundleIDs.map { $0.lowercased() })
        self.standardOriginTolerance = max(0, standardOriginTolerance)
        self.standardSizeTolerance = max(0, standardSizeTolerance)
        self.gridOriginTolerance = max(0, gridOriginTolerance)
        self.defaultGridCellSize = CGSize(
            width: max(1.0, defaultGridCellSize.width),
            height: max(1.0, defaultGridCellSize.height)
        )
    }

    public func isCharacterGridApp(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return terminalBundleIDs.contains(bundleIdentifier.lowercased())
    }

    public func framesMatchWithinTolerance(
        _ actual: CGRect,
        expected: CGRect,
        bundleIdentifier: String?,
        customCellSize: CGSize? = nil
    ) -> Bool {
        let dx = abs(actual.origin.x - expected.origin.x)
        let dy = abs(actual.origin.y - expected.origin.y)

        if isCharacterGridApp(bundleIdentifier: bundleIdentifier) {
            guard dx <= gridOriginTolerance && dy <= gridOriginTolerance else {
                return false
            }
            let cellWidth = max(1.0, customCellSize?.width ?? defaultGridCellSize.width)
            let cellHeight = max(1.0, customCellSize?.height ?? defaultGridCellSize.height)

            let dw = abs(actual.size.width - expected.size.width)
            let dh = abs(actual.size.height - expected.size.height)
            return dw <= cellWidth && dh <= cellHeight
        }

        let dw = abs(actual.size.width - expected.size.width)
        let dh = abs(actual.size.height - expected.size.height)
        return dx <= standardOriginTolerance
            && dy <= standardOriginTolerance
            && dw <= standardSizeTolerance
            && dh <= standardSizeTolerance
    }
}

/// Red Line 4 coordinator enforcing native Space & native fullscreen (`type == 4`) isolation,
/// active-space transition cooldown relayout gating, and terminal character-grid quantization convergence.
public final class NativeSpaceCoordinator: @unchecked Sendable {
    private struct ConvergencePair {
        let target: CGRect
        let observed: CGRect
        let isCharacterGrid: Bool
        let effectiveCellSize: CGSize
    }

    private static let managedDisplaysCacheTTL: TimeInterval = 0.25

    private struct State {
        var explicitTransitionDepth: Int = 0
        var lastSpaceChangeAt: Date?
        var convergedFramesByWindowID: [WindowID: ConvergencePair] = [:]
        /// Per-Stage multi-macOS-Space membership map (`stageID -> displayKey -> ordered CGSSpaceIDs`) (P3-3).
        var spacesByStageDisplay: [StageID: [String: [CGSSpaceID]]] = [:]
        var transitionObservers: [UUID: @Sendable (Bool) -> Void] = [:]
        var cooldownTimer: DispatchSourceTimer?
        var cooldownGeneration: UInt64 = 0
        var cachedManagedDisplays: [ManagedDisplaySpacesSnapshot]? = nil
        var cachedManagedDisplaysUptime: TimeInterval = -.infinity
        var managedDisplaysCacheGeneration: UInt64 = 0
    }

    public let spaceBridge: WindowSpaceBridge
    public let quantizationPolicy: TerminalGridQuantizationPolicy
    public let transitionCooldownSeconds: TimeInterval
    private let observer: (any NativeSpaceObserving)?
    private let now: @Sendable () -> Date
    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())
    private let cooldownQueue = DispatchQueue(label: "com.openstage.skylight.space-cooldown", qos: .utility)

    public init(
        spaceBridge: WindowSpaceBridge,
        quantizationPolicy: TerminalGridQuantizationPolicy = TerminalGridQuantizationPolicy(),
        transitionCooldownSeconds: TimeInterval = 0.35,
        observer: (any NativeSpaceObserving)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.spaceBridge = spaceBridge
        self.quantizationPolicy = quantizationPolicy
        self.transitionCooldownSeconds = max(0, transitionCooldownSeconds)
        self.observer = observer
        self.now = now
    }

    deinit {
        cancelCooldownTimer()
    }

    @discardableResult
    public func addTransitionStateObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let token = UUID()
        stateLock.withLock { $0.transitionObservers[token] = observer }
        return token
    }

    public func removeTransitionStateObserver(_ token: UUID) {
        stateLock.withLock { _ = $0.transitionObservers.removeValue(forKey: token) }
    }

    public func startObserving() {
        observer?.startObserving { [weak self] in
            self?.handleActiveSpaceDidChange()
        }
    }

    public func stopObserving() {
        observer?.stopObserving()
        cancelCooldownTimer()
    }

    public func beginNativeSpaceTransition() {
        invalidateManagedDisplaySpacesCache()
        let observers = stateLock.withLock { state -> [@Sendable (Bool) -> Void] in
            state.explicitTransitionDepth += 1
            state.lastSpaceChangeAt = now()
            state.cooldownGeneration &+= 1
            state.cooldownTimer?.cancel()
            state.cooldownTimer = nil
            return Array(state.transitionObservers.values)
        }
        for cb in observers {
            cb(true)
        }
    }

    public func endNativeSpaceTransition() {
        invalidateManagedDisplaySpacesCache()
        let (observers, isNowActive, shouldScheduleCooldown) = stateLock.withLock {
            state -> ([@Sendable (Bool) -> Void], Bool, Bool) in
            if state.explicitTransitionDepth > 0 {
                state.explicitTransitionDepth -= 1
            }
            let current = now()
            state.lastSpaceChangeAt = current
            let activeNow = state.explicitTransitionDepth > 0 || transitionCooldownSeconds > 0
            return (Array(state.transitionObservers.values), activeNow, state.explicitTransitionDepth == 0)
        }
        if shouldScheduleCooldown {
            if transitionCooldownSeconds > 0 {
                scheduleCooldownExpiryTimer()
            } else {
                for cb in observers {
                    cb(false)
                }
            }
        } else if !isNowActive {
            for cb in observers {
                cb(false)
            }
        }
    }

    public func handleActiveSpaceDidChange() {
        invalidateManagedDisplaySpacesCache()
        let displays = spaceBridge.managedDisplaySpaces()
        if !displays.isEmpty {
            let liveSpaceIDs = Set(displays.flatMap { $0.spaces.map(\.spaceID) })
            if !liveSpaceIDs.isEmpty {
                pruneDestroyedSpaces(keeping: liveSpaceIDs)
            }
        }
        let (observers, shouldScheduleCooldown) = stateLock.withLock {
            state -> ([@Sendable (Bool) -> Void], Bool) in
            state.lastSpaceChangeAt = now()
            return (Array(state.transitionObservers.values), state.explicitTransitionDepth == 0)
        }
        if transitionCooldownSeconds > 0 {
            for cb in observers {
                cb(true)
            }
            if shouldScheduleCooldown {
                scheduleCooldownExpiryTimer()
            }
        } else if shouldScheduleCooldown {
            for cb in observers {
                cb(false)
            }
        }
    }

    /// Manually notifies transition observers when a virtual test clock advances past `transitionCooldownSeconds`.
    public func evaluateTransitionCooldownNow() {
        guard !isSpaceTransitionActive else { return }
        let observers = stateLock.withLock { state -> [@Sendable (Bool) -> Void] in
            state.cooldownTimer?.cancel()
            state.cooldownTimer = nil
            return Array(state.transitionObservers.values)
        }
        for cb in observers {
            cb(false)
        }
    }

    private func cancelCooldownTimer() {
        stateLock.withLock { state in
            state.cooldownGeneration &+= 1
            state.cooldownTimer?.cancel()
            state.cooldownTimer = nil
        }
    }

    private func scheduleCooldownExpiryTimer() {
        guard transitionCooldownSeconds > 0 else { return }
        let generation = stateLock.withLock { state -> UInt64 in
            state.cooldownGeneration &+= 1
            state.cooldownTimer?.cancel()
            state.cooldownTimer = nil
            return state.cooldownGeneration
        }
        let timer = DispatchSource.makeTimerSource(queue: cooldownQueue)
        // Schedule slightly past transitionCooldownSeconds so `isSpaceTransitionActive` is guaranteed false.
        timer.schedule(
            deadline: .now() + transitionCooldownSeconds + 0.015,
            repeating: .never,
            leeway: .milliseconds(10)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let observers = self.stateLock.withLock { state -> [@Sendable (Bool) -> Void]? in
                guard state.cooldownGeneration == generation else { return nil }
                state.cooldownTimer?.cancel()
                state.cooldownTimer = nil
                guard state.explicitTransitionDepth == 0 else { return nil }
                return Array(state.transitionObservers.values)
            }
            guard let observers, !self.isSpaceTransitionActive else { return }
            for cb in observers {
                cb(false)
            }
        }
        stateLock.withLock { state in
            if state.cooldownGeneration == generation {
                state.cooldownTimer = timer
                timer.resume()
            } else {
                timer.cancel()
            }
        }
    }

    public var isSpaceTransitionActive: Bool {
        let currentTime = now()
        return stateLock.withLock { state in
            if state.explicitTransitionDepth > 0 {
                return true
            }
            guard let lastChange = state.lastSpaceChangeAt else {
                return false
            }
            return currentTime.timeIntervalSince(lastChange) < transitionCooldownSeconds
        }
    }

    private func cachedOrLiveManagedDisplaySpaces() -> [ManagedDisplaySpacesSnapshot] {
        guard spaceBridge.bridge is SkyLightBridge else {
            return spaceBridge.managedDisplaySpaces()
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let cacheLookup = stateLock.withLock { state -> ([ManagedDisplaySpacesSnapshot]?, UInt64) in
            if let cached = state.cachedManagedDisplays,
               uptime - state.cachedManagedDisplaysUptime < Self.managedDisplaysCacheTTL {
                return (cached, state.managedDisplaysCacheGeneration)
            }
            return (nil, state.managedDisplaysCacheGeneration)
        }
        if let cached = cacheLookup.0 {
            return cached
        }
        let live = spaceBridge.managedDisplaySpaces()
        let capturedUptime = ProcessInfo.processInfo.systemUptime
        stateLock.withLock { state in
            guard state.managedDisplaysCacheGeneration == cacheLookup.1 else { return }
            state.cachedManagedDisplays = live
            state.cachedManagedDisplaysUptime = capturedUptime
        }
        return live
    }

    private func invalidateManagedDisplaySpacesCache() {
        stateLock.withLock { state in
            state.managedDisplaysCacheGeneration &+= 1
            state.cachedManagedDisplays = nil
            state.cachedManagedDisplaysUptime = -.infinity
        }
    }

    public func isNativeFullScreenSpace(_ spaceID: CGSSpaceID) -> Bool {
        let displays = cachedOrLiveManagedDisplaySpaces()
        for display in displays {
            if let match = display.spaces.first(where: { $0.spaceID == spaceID }) {
                return match.isFullscreen
            }
        }
        return spaceBridge.bridge.mainConnectionID().map { cid in
            spaceBridge.bridge.spaceGetType(connectionID: cid, spaceID: spaceID) == .fullscreen
        } ?? false
    }

    public func isWindowInNativeFullScreen(windowID: WindowID) -> Bool {
        let windowSpaceIDs = Set(spaceBridge.spacesForWindows([windowID], mask: .userAndManaged))
        guard !windowSpaceIDs.isEmpty else { return false }

        let displays = cachedOrLiveManagedDisplaySpaces()
        for display in displays {
            for space in display.spaces where windowSpaceIDs.contains(space.spaceID) && space.isFullscreen {
                return true
            }
        }
        if let cid = spaceBridge.bridge.mainConnectionID() {
            for sid in windowSpaceIDs where spaceBridge.bridge.spaceGetType(connectionID: cid, spaceID: sid) == .fullscreen {
                return true
            }
        }
        return false
    }

    public func nativeFullScreenWindowIDs(in windowIDs: [WindowID]) -> Set<WindowID> {
        guard !windowIDs.isEmpty else { return [] }
        let uniqueIDs = Array(Set(windowIDs)).sorted { $0.rawValue < $1.rawValue }
        let displays = cachedOrLiveManagedDisplaySpaces()
        var knownSpaceTypes: [CGSSpaceID: SkyLightSpaceType] = [:]
        for display in displays {
            for space in display.spaces {
                knownSpaceTypes[space.spaceID] = space.isFullscreen ? .fullscreen : space.type
            }
        }

        let allSpaces = spaceBridge.spacesForWindows(uniqueIDs, mask: .userAndManaged)
        let uniqueSpaceIDs = Set(allSpaces)
        let cid: CGSConnectionID? = uniqueSpaceIDs.contains(where: { knownSpaceTypes[$0] == nil })
            ? spaceBridge.bridge.mainConnectionID()
            : nil
        var fullscreenSpaceIDs = Set<CGSSpaceID>()
        for sid in uniqueSpaceIDs {
            if let knownType = knownSpaceTypes[sid] {
                if knownType == .fullscreen {
                    fullscreenSpaceIDs.insert(sid)
                }
            } else if let cid, spaceBridge.bridge.spaceGetType(connectionID: cid, spaceID: sid) == .fullscreen {
                fullscreenSpaceIDs.insert(sid)
            }
        }

        guard !fullscreenSpaceIDs.isEmpty else { return [] }
        if uniqueIDs.count == 1 {
            return [uniqueIDs[0]]
        }

        func resolve(_ slice: ArraySlice<WindowID>, knownContaining: Bool) -> Set<WindowID> {
            if slice.isEmpty {
                return []
            }
            if !knownContaining {
                let sids = spaceBridge.spacesForWindows(Array(slice), mask: .userAndManaged)
                guard sids.contains(where: { fullscreenSpaceIDs.contains($0) }) else {
                    return []
                }
            }
            if slice.count == 1 {
                return [slice[slice.startIndex]]
            }
            let mid = slice.startIndex + slice.count / 2
            return resolve(slice[slice.startIndex..<mid], knownContaining: false)
                .union(resolve(slice[mid..<slice.endIndex], knownContaining: false))
        }

        return resolve(uniqueIDs[...], knownContaining: true)
    }

    public func isDisplayInNativeFullScreen(displayIdentifier: String) -> Bool {
        let displays = cachedOrLiveManagedDisplaySpaces()
        guard let display = displays.first(where: { $0.displayIdentifier == displayIdentifier }),
              let currentSpaceID = display.currentSpaceID else {
            return false
        }
        return display.spaces.first(where: { $0.spaceID == currentSpaceID })?.isFullscreen ?? false
    }

    public func isAnyDisplayInNativeFullScreen() -> Bool {
        let displays = cachedOrLiveManagedDisplaySpaces()
        for display in displays {
            if let currentSpaceID = display.currentSpaceID,
               display.spaces.first(where: { $0.spaceID == currentSpaceID })?.isFullscreen == true {
                return true
            }
        }
        return false
    }

    public func activeSpaceID(forDisplayUUID displayIdentifier: String) -> CGSSpaceID? {
        cachedOrLiveManagedDisplaySpaces()
            .first(where: { $0.displayIdentifier == displayIdentifier })?
            .currentSpaceID
    }

    public var isRelayoutPaused: Bool {
        shouldPauseRelayout(forDisplayIdentifier: nil)
    }

    public func shouldPauseRelayout(forDisplayIdentifier displayIdentifier: String?) -> Bool {
        if isSpaceTransitionActive {
            return true
        }
        if let displayIdentifier {
            return isDisplayInNativeFullScreen(displayIdentifier: displayIdentifier)
        }
        return isAnyDisplayInNativeFullScreen()
    }

    public func isWindowEligibleForStageStash(_ window: WindowIdentityRecord) -> Bool {
        if window.isNativeFullScreen {
            return false
        }
        return !isWindowInNativeFullScreen(windowID: window.windowID)
    }

    public func filterStageEligibleWindows(_ windows: [WindowIdentityRecord]) -> [WindowIdentityRecord] {
        windows.filter { isWindowEligibleForStageStash($0) }
    }

    /// Evaluates whether `actual` has converged to `expected`, accounting for terminal character-grid
    /// quantization and memoizing converged `(target, observed)` pairs to stop relayout oscillation.
    public func isFrameConverged(
        actual: CGRect,
        expected: CGRect,
        bundleIdentifier: String?,
        windowID: WindowID? = nil,
        cellSize: CGSize? = nil
    ) -> Bool {
        let isCharacterGrid = quantizationPolicy.isCharacterGridApp(bundleIdentifier: bundleIdentifier)
        let effectiveCellSize = CGSize(
            width: max(1.0, cellSize?.width ?? quantizationPolicy.defaultGridCellSize.width),
            height: max(1.0, cellSize?.height ?? quantizationPolicy.defaultGridCellSize.height)
        )
        let originTolerance = isCharacterGrid
            ? min(quantizationPolicy.standardOriginTolerance, quantizationPolicy.gridOriginTolerance)
            : quantizationPolicy.standardOriginTolerance
        let expectedOriginLimit = isCharacterGrid
            ? quantizationPolicy.gridOriginTolerance
            : quantizationPolicy.standardOriginTolerance
        let sizeLimit = isCharacterGrid
            ? effectiveCellSize
            : CGSize(
                width: quantizationPolicy.standardSizeTolerance,
                height: quantizationPolicy.standardSizeTolerance
            )

        if let windowID,
           let cached = stateLock.withLock({ $0.convergedFramesByWindowID[windowID] }),
           cached.isCharacterGrid == isCharacterGrid,
           (!isCharacterGrid || (effectiveCellSize.width >= cached.effectiveCellSize.width && effectiveCellSize.height >= cached.effectiveCellSize.height)),
           framesClose(
               cached.target,
               expected,
               originTolerance: originTolerance,
               sizeTolerance: quantizationPolicy.standardSizeTolerance
           ),
           framesClose(
               cached.observed,
               actual,
               originTolerance: originTolerance,
               sizeTolerance: quantizationPolicy.standardSizeTolerance
           ),
           abs(actual.origin.x - expected.origin.x) <= expectedOriginLimit,
           abs(actual.origin.y - expected.origin.y) <= expectedOriginLimit,
           abs(actual.size.width - expected.size.width) <= sizeLimit.width,
           abs(actual.size.height - expected.size.height) <= sizeLimit.height {
            return true
        }

        let matched = quantizationPolicy.framesMatchWithinTolerance(
            actual,
            expected: expected,
            bundleIdentifier: bundleIdentifier,
            customCellSize: cellSize
        )

        if matched, let windowID {
            stateLock.withLock { state in
                state.convergedFramesByWindowID[windowID] = ConvergencePair(
                    target: expected,
                    observed: actual,
                    isCharacterGrid: isCharacterGrid,
                    effectiveCellSize: effectiveCellSize
                )
            }
        }
        return matched
    }

    public func quantizeIfTerminal(frame: CGRect, bundleIdentifier: String?) -> CGRect {
        guard quantizationPolicy.isCharacterGridApp(bundleIdentifier: bundleIdentifier) else {
            return frame
        }
        return CGRect(
            x: frame.origin.x.rounded(),
            y: frame.origin.y.rounded(),
            width: max(80, frame.size.width.rounded()),
            height: max(60, frame.size.height.rounded())
        )
    }

    public func clearConvergenceCache(for windowID: WindowID? = nil) {
        stateLock.withLock { state in
            if let windowID {
                state.convergedFramesByWindowID.removeValue(forKey: windowID)
            } else {
                state.convergedFramesByWindowID.removeAll()
            }
        }
    }

    // MARK: - Per-Stage Multi-macOS-Space Tracking (P3-3)

    public func recordSpace(_ spaceID: CGSSpaceID, forDisplayKey displayKey: String, stageID: StageID) {
        stateLock.withLock { state in
            var perDisplay = state.spacesByStageDisplay[stageID] ?? [:]
            var spaces = perDisplay[displayKey] ?? []
            if !spaces.contains(spaceID) {
                spaces.append(spaceID)
            }
            perDisplay[displayKey] = spaces
            state.spacesByStageDisplay[stageID] = perDisplay
        }
    }

    public func spaces(forStage stageID: StageID, displayKey: String? = nil) -> [CGSSpaceID] {
        stateLock.withLock { state in
            guard let perDisplay = state.spacesByStageDisplay[stageID] else { return [] }
            if let displayKey {
                return perDisplay[displayKey] ?? []
            }
            var seen = Set<CGSSpaceID>()
            var all: [CGSSpaceID] = []
            for list in perDisplay.values {
                for sid in list where seen.insert(sid).inserted {
                    all.append(sid)
                }
            }
            return all
        }
    }

    public func clearSpaces(forStage stageID: StageID) {
        stateLock.withLock { state in
            _ = state.spacesByStageDisplay.removeValue(forKey: stageID)
        }
    }

    /// Removes forgotten display keys from `spacesByStageDisplay` and prunes empty stage buckets.
    public func pruneDisplays(keys: Set<String>) {
        guard !keys.isEmpty else { return }
        stateLock.withLock { state in
            for stageID in Array(state.spacesByStageDisplay.keys) {
                guard var perDisplay = state.spacesByStageDisplay[stageID] else { continue }
                for key in keys {
                    perDisplay.removeValue(forKey: key)
                }
                if perDisplay.isEmpty {
                    state.spacesByStageDisplay.removeValue(forKey: stageID)
                } else {
                    state.spacesByStageDisplay[stageID] = perDisplay
                }
            }
        }
    }

    /// Prunes destroyed macOS Space IDs from `spacesByStageDisplay`.
    public func pruneDestroyedSpaces(keeping validSpaceIDs: Set<CGSSpaceID>) {
        stateLock.withLock { state in
            for stageID in Array(state.spacesByStageDisplay.keys) {
                guard var perDisplay = state.spacesByStageDisplay[stageID] else { continue }
                for displayKey in Array(perDisplay.keys) {
                    let filtered = (perDisplay[displayKey] ?? []).filter { validSpaceIDs.contains($0) }
                    if filtered.isEmpty {
                        perDisplay.removeValue(forKey: displayKey)
                    } else {
                        perDisplay[displayKey] = filtered
                    }
                }
                if perDisplay.isEmpty {
                    state.spacesByStageDisplay.removeValue(forKey: stageID)
                } else {
                    state.spacesByStageDisplay[stageID] = perDisplay
                }
            }
        }
    }

    private func framesClose(
        _ lhs: CGRect,
        _ rhs: CGRect,
        originTolerance: CGFloat,
        sizeTolerance: CGFloat
    ) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= originTolerance
            && abs(lhs.origin.y - rhs.origin.y) <= originTolerance
            && abs(lhs.size.width - rhs.size.width) <= sizeTolerance
            && abs(lhs.size.height - rhs.size.height) <= sizeTolerance
    }
}
