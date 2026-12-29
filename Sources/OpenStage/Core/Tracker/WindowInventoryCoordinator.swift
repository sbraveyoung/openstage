import AppKit
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os

/// Lightweight `Sendable` descriptor of a running application from `NSWorkspace`.
public struct RunningApplicationDescriptor: Sendable, Equatable {
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let localizedName: String?
    public let isRegularActivationPolicy: Bool
    public let isHidden: Bool
    public let isActive: Bool
    public let launchDate: Date?

    public init(
        pid: pid_t,
        bundleIdentifier: String?,
        localizedName: String?,
        isRegularActivationPolicy: Bool = true,
        isHidden: Bool = false,
        isActive: Bool = false,
        launchDate: Date? = nil
    ) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.isRegularActivationPolicy = isRegularActivationPolicy
        self.isHidden = isHidden
        self.isActive = isActive
        self.launchDate = launchDate
    }
}

/// Abstracts running application discovery (`NSWorkspace.shared.runningApplications`).
public protocol RunningApplicationProviding: Sendable {
    func runningApplications() -> [RunningApplicationDescriptor]
    func application(for pid: pid_t) -> RunningApplicationDescriptor?
    func activeRegularApplicationPIDs() -> Set<pid_t>
    func regularRunningApplications() -> [RunningApplicationDescriptor]
}

public extension RunningApplicationProviding {
    func activeRegularApplicationPIDs() -> Set<pid_t> {
        Set(
            runningApplications()
                .filter { $0.isRegularActivationPolicy && $0.isActive }
                .map(\.pid)
        )
    }

    func regularRunningApplications() -> [RunningApplicationDescriptor] {
        runningApplications().filter(\.isRegularActivationPolicy)
    }
}

/// Live `NSWorkspace` implementation of `RunningApplicationProviding`.
public struct LiveRunningApplicationProvider: RunningApplicationProviding, Sendable {
    public init() {}

    private struct CachedStaticMetadata: Sendable {
        let bundleIdentifier: String?
        let localizedName: String?
        let launchDate: Date?
    }

    private static let staticMetadataCache = OSAllocatedUnfairLock<[pid_t: CachedStaticMetadata]>(initialState: [:])

    public static func evictCachedMetadata(forPID pid: pid_t) {
        guard pid > 0 else { return }
        staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
    }

    public static func cachedBundleIdentifier(forPID pid: pid_t) -> String? {
        guard pid > 0, (kill(pid, 0) == 0 || errno == EPERM) else {
            if pid > 0 {
                staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
            }
            return nil
        }
        if let cached = staticMetadataCache.withLock({ $0[pid] }) {
            return cached.bundleIdentifier
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else {
            staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
            return nil
        }
        let fresh = CachedStaticMetadata(
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName,
            launchDate: app.launchDate
        )
        if !app.isTerminated {
            staticMetadataCache.withLock { $0[pid] = fresh }
        } else {
            staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
            return nil
        }
        return fresh.bundleIdentifier
    }

    public func activeRegularApplicationPIDs() -> Set<pid_t> {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              !Self.isSelfApplication(app) else {
            return []
        }
        return [app.processIdentifier]
    }

    public func regularRunningApplications() -> [RunningApplicationDescriptor] {
        let running = NSWorkspace.shared.runningApplications
        var livePIDs = Set<pid_t>()
        livePIDs.reserveCapacity(running.count)
        var descriptors: [RunningApplicationDescriptor] = []
        for app in running {
            let pid = app.processIdentifier
            livePIDs.insert(pid)
            guard app.activationPolicy == .regular else { continue }
            guard !Self.isSelfApplication(app) else { continue }
            descriptors.append(Self.describe(app))
        }
        let livePIDSet = livePIDs
        Self.staticMetadataCache.withLock { cache in
            cache = cache.filter { livePIDSet.contains($0.key) }
        }
        return descriptors
    }

    public func runningApplications() -> [RunningApplicationDescriptor] {
        let running = NSWorkspace.shared.runningApplications
        var livePIDs = Set<pid_t>()
        livePIDs.reserveCapacity(running.count)
        var descriptors: [RunningApplicationDescriptor] = []
        descriptors.reserveCapacity(running.count)
        for app in running {
            let pid = app.processIdentifier
            livePIDs.insert(pid)
            guard !Self.isSelfApplication(app) else { continue }
            descriptors.append(Self.describe(app))
        }
        let livePIDSet = livePIDs
        Self.staticMetadataCache.withLock { cache in
            cache = cache.filter { livePIDSet.contains($0.key) }
        }
        return descriptors
    }

    public func application(for pid: pid_t) -> RunningApplicationDescriptor? {
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated,
              !Self.isSelfApplication(app) else {
            Self.staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
            return nil
        }
        return Self.describe(app)
    }

    private static func cachedMetadata(for app: NSRunningApplication) -> CachedStaticMetadata {
        let pid = app.processIdentifier
        if let cached = staticMetadataCache.withLock({ $0[pid] }) {
            return cached
        }
        let fresh = CachedStaticMetadata(
            bundleIdentifier: app.bundleIdentifier,
            localizedName: app.localizedName,
            launchDate: app.launchDate
        )
        if !app.isTerminated {
            staticMetadataCache.withLock { $0[pid] = fresh }
        } else {
            staticMetadataCache.withLock { _ = $0.removeValue(forKey: pid) }
        }
        return fresh
    }

    private static func isSelfApplication(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return true
        }
        return cachedMetadata(for: app).bundleIdentifier?.lowercased() == "com.openstage.macos"
    }

    private static func describe(_ app: NSRunningApplication) -> RunningApplicationDescriptor {
        let metadata = cachedMetadata(for: app)
        return RunningApplicationDescriptor(
            pid: app.processIdentifier,
            bundleIdentifier: metadata.bundleIdentifier,
            localizedName: metadata.localizedName,
            isRegularActivationPolicy: app.activationPolicy == .regular,
            isHidden: app.isHidden,
            isActive: app.isActive,
            launchDate: metadata.launchDate
        )
    }
}

/// Abstracts CoreGraphics WindowServer window existence checks for close confirmation.
public protocol WindowCloseVerifying: Sendable {
    func isWindowPresentInWindowServer(windowID: WindowID, pid: pid_t) -> Bool
}

/// Live WindowServer existence verifier backed by `CGWindowListCopyWindowInfo`.
public struct LiveWindowCloseVerifier: WindowCloseVerifying, Sendable {
    private let stashedWindowIDsProvider: @Sendable () -> Set<WindowID>

    public init(stashedWindowIDsProvider: @escaping @Sendable () -> Set<WindowID> = { [] }) {
        self.stashedWindowIDsProvider = stashedWindowIDsProvider
    }

    public func isWindowPresentInWindowServer(windowID: WindowID, pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo(
            [.optionAll],
            kCGNullWindowID
        ) as? [[String: Any]]
        let stashed = stashedWindowIDsProvider()
        return Self.isWindowPresent(
            windowID: windowID,
            pid: pid,
            inOptionalWindowInfoList: list,
            stashedWindowIDs: stashed
        )
    }

    /// Fails open (`true`) when `CGWindowListCopyWindowInfo` transiently returns `nil` so missing
    /// WindowServer telemetry never causes a false `.windowClosed` on a live window.
    public static func isWindowPresent(
        windowID: WindowID,
        pid: pid_t,
        inOptionalWindowInfoList windowInfoList: [[String: Any]]?,
        stashedWindowIDs: Set<WindowID> = []
    ) -> Bool {
        guard let windowInfoList else {
            return true
        }
        return isWindowPresent(
            windowID: windowID,
            pid: pid,
            in: windowInfoList,
            stashedWindowIDs: stashedWindowIDs
        )
    }

    public static func isWindowPresent(
        windowID: WindowID,
        pid: pid_t,
        in windowInfoList: [[String: Any]],
        stashedWindowIDs: Set<WindowID> = []
    ) -> Bool {
        for info in windowInfoList {
            guard let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num == windowID.rawValue else {
                continue
            }
            if let ownerPID = info[kCGWindowOwnerPID as String] as? NSNumber,
               pid_t(ownerPID.int32Value) != pid {
                return false
            }
            let isStashed = stashedWindowIDs.contains(windowID)
            if !isStashed {
                let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
                if layer != 0 {
                    return false
                }
                if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                   alpha < 0.02 {
                    return false
                }
                if let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                   let rect = CGRect(dictionaryRepresentation: bounds),
                   rect.width < 80 || rect.height < 60 {
                    return false
                }
            }
            return true
        }
        return false
    }
}

/// Tracked window domain model produced by `WindowInventoryCoordinator` and published by `WindowTracker`.
public struct TrackedWindow: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let appName: String?
    public let title: String
    public let frame: CGRect
    public let displayStableKey: String?
    public let displayID: CGDirectDisplayID?
    public let isMinimized: Bool
    public let isFocused: Bool
    public let isMain: Bool
    public let isFullscreen: Bool
    public let isHiddenByApp: Bool
    public let fingerprint: WindowFingerprint
    public let lastSeenAt: Date
    public let documentURL: String?
    public let processLaunchDate: Date?

    public init(
        windowID: WindowID,
        pid: pid_t,
        bundleIdentifier: String?,
        appName: String?,
        title: String,
        frame: CGRect,
        displayStableKey: String?,
        displayID: CGDirectDisplayID?,
        isMinimized: Bool,
        isFocused: Bool,
        isMain: Bool,
        isFullscreen: Bool,
        isHiddenByApp: Bool,
        fingerprint: WindowFingerprint,
        lastSeenAt: Date,
        documentURL: String? = nil,
        processLaunchDate: Date? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.frame = frame
        self.displayStableKey = displayStableKey
        self.displayID = displayID
        self.isMinimized = isMinimized
        self.isFocused = isFocused
        self.isMain = isMain
        self.isFullscreen = isFullscreen
        self.isHiddenByApp = isHiddenByApp
        self.fingerprint = fingerprint
        self.lastSeenAt = lastSeenAt
        self.documentURL = documentURL
        self.processLaunchDate = processLaunchDate
    }
}

/// Delta and snapshot events emitted by `WindowInventoryCoordinator`.
public enum WindowInventoryEvent: Sendable, Equatable {
    case snapshotUpdated([TrackedWindow])
    case windowAdded(TrackedWindow)
    case windowUpdated(TrackedWindow)
    case windowClosed(TrackedWindow)
    case focusedWindowChanged(WindowID?)
}

/// Actor coordinating window inventory discovery, AX event coalescing, read-budget awareness,
/// display mapping, and two-step close confirmation (AX + WindowServer).
public actor WindowInventoryCoordinator {
    private let axClient: any AXClientProviding
    private let scheduler: any AppAXThreadScheduling
    private let readBudget: AXReadBudget
    private let topologyProvider: any DisplayTopologyProviding
    private let appProvider: any RunningApplicationProviding
    private let closeVerifier: any WindowCloseVerifying
    private let coalesceInterval: Duration
    private let closeConfirmationDelay: Duration
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    private var windowsByID: [WindowID: TrackedWindow] = [:]
    private var focusedWindowIDValue: WindowID?
    private var dirtyPIDs: Set<pid_t> = []
    private var pendingCloses: [WindowID: TrackedWindow] = [:]
    private var recentlyUnhiddenUptimeByPID: [pid_t: TimeInterval] = [:]
    private var lastTitleNotificationUptimeByWindowID: [WindowID: TimeInterval] = [:]
    private let postUnhideCloseGraceSeconds: TimeInterval = 2.5
    private var coalesceTask: Task<Void, Never>?
    private var closeConfirmationTask: Task<Void, Never>?
    private var eventSequence: UInt64 = 0
    private var continuations: [UUID: AsyncStream<WindowInventoryEvent>.Continuation] = [:]
    private var sequencedContinuations: [UUID: AsyncStream<(UInt64, WindowInventoryEvent)>.Continuation] = [:]

    public init(
        axClient: any AXClientProviding,
        scheduler: any AppAXThreadScheduling,
        readBudget: AXReadBudget = AXReadBudget(),
        topologyProvider: any DisplayTopologyProviding,
        appProvider: any RunningApplicationProviding = LiveRunningApplicationProvider(),
        closeVerifier: any WindowCloseVerifying = LiveWindowCloseVerifier(),
        coalesceInterval: Duration = .milliseconds(40),
        closeConfirmationDelay: Duration = .milliseconds(120),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.axClient = axClient
        self.scheduler = scheduler
        self.readBudget = readBudget
        self.topologyProvider = topologyProvider
        self.appProvider = appProvider
        self.closeVerifier = closeVerifier
        self.coalesceInterval = coalesceInterval
        self.closeConfirmationDelay = closeConfirmationDelay
        self.now = now
        self.sleep = sleep
    }

    deinit {
        coalesceTask?.cancel()
        closeConfirmationTask?.cancel()
        for continuation in continuations.values {
            continuation.finish()
        }
        for continuation in sequencedContinuations.values {
            continuation.finish()
        }
    }

    public func subscribeEvents() -> AsyncStream<WindowInventoryEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
        }
    }

    internal func subscribeSequencedEvents() -> AsyncStream<(UInt64, WindowInventoryEvent)> {
        let id = UUID()
        return AsyncStream { continuation in
            self.sequencedContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSequencedContinuation(id: id) }
            }
        }
    }

    internal func refreshAllWithSequence() async -> (windows: [TrackedWindow], sequence: UInt64) {
        let snapshot = await refreshAll()
        return (snapshot, eventSequence)
    }

    internal func refreshWithSequence(pid: pid_t) async -> (windows: [TrackedWindow], sequence: UInt64) {
        await refresh(pid: pid)
        return (currentWindows(), eventSequence)
    }

    internal func refreshDisplayAssignmentsWithSequence() async -> (windows: [TrackedWindow], sequence: UInt64) {
        await refreshDisplayAssignments()
        return (currentWindows(), eventSequence)
    }

    public func currentWindows() -> [TrackedWindow] {
        Self.sortedWindows(Array(windowsByID.values))
    }

    public func focusedWindowID() -> WindowID? {
        focusedWindowIDValue
    }

    public func pendingCloseWindowIDs() -> Set<WindowID> {
        Set(pendingCloses.keys)
    }

    @discardableResult
    public func refreshAll() async -> [TrackedWindow] {
        let apps = appProvider.runningApplications().filter(\.isRegularActivationPolicy)
        let runningPIDs = Set(apps.map(\.pid))

        // Immediately close any windows whose owning process exited.
        let terminatedWindows = windowsByID.values.filter { !runningPIDs.contains($0.pid) }
        for window in terminatedWindows {
            pendingCloses.removeValue(forKey: window.windowID)
            windowsByID.removeValue(forKey: window.windowID)
            lastTitleNotificationUptimeByWindowID.removeValue(forKey: window.windowID)
            OpenStageLog.accessibility.info(
                "Emitting windowClosed for wid=\(window.windowID.rawValue) pid=\(window.pid) bundle=\(window.bundleIdentifier ?? "") reason=refreshAllNotRegularOrExited."
            )
            emit(.windowClosed(window))
        }

        let cgMetadataByPID: [pid_t: [UInt32: LiveAXClient.CGWindowMeta]]? =
            (axClient is LiveAXClient) ? LiveAXClient.captureCGWindowMetadataByPID() : nil

        for app in apps {
            await refreshPIDInternal(
                app: app,
                enforceBudget: false,
                precomputedCGMetadata: cgMetadataByPID?[app.pid]
            )
        }

        recomputeFocusedWindow()
        let snapshot = currentWindows()
        emit(.snapshotUpdated(snapshot))
        return snapshot
    }

    public func refresh(pid: pid_t) async {
        guard let app = appProvider.application(for: pid),
              app.isRegularActivationPolicy else {
            let stale = Self.sortedWindows(windowsByID.values.filter { $0.pid == pid })
            for window in stale {
                pendingCloses.removeValue(forKey: window.windowID)
                windowsByID.removeValue(forKey: window.windowID)
                lastTitleNotificationUptimeByWindowID.removeValue(forKey: window.windowID)
                OpenStageLog.accessibility.info(
                    "Emitting windowClosed for wid=\(window.windowID.rawValue) pid=\(window.pid) bundle=\(window.bundleIdentifier ?? "") reason=refreshPIDNotRegularOrExited."
                )
                emit(.windowClosed(window))
            }
            let didChangeFocus = recomputeFocusedWindow()
            if !stale.isEmpty || didChangeFocus {
                emit(.snapshotUpdated(currentWindows()))
            }
            return
        }

        let didChangeWindows = await refreshPIDInternal(app: app, enforceBudget: false)
        let didChangeFocus = recomputeFocusedWindow()
        if didChangeWindows || didChangeFocus {
            emit(.snapshotUpdated(currentWindows()))
        }
    }

    public func refreshDisplayAssignments() async {
        var didChange = false
        for (windowID, window) in windowsByID {
            let monitor = topologyProvider.monitor(containingCGRect: window.frame)
            if monitor?.displayID != window.displayID || monitor?.stableKey != window.displayStableKey {
                windowsByID[windowID] = TrackedWindow(
                    windowID: window.windowID,
                    pid: window.pid,
                    bundleIdentifier: window.bundleIdentifier,
                    appName: window.appName,
                    title: window.title,
                    frame: window.frame,
                    displayStableKey: monitor?.stableKey,
                    displayID: monitor?.displayID,
                    isMinimized: window.isMinimized,
                    isFocused: window.isFocused,
                    isMain: window.isMain,
                    isFullscreen: window.isFullscreen,
                    isHiddenByApp: window.isHiddenByApp,
                    fingerprint: window.fingerprint,
                    lastSeenAt: window.lastSeenAt,
                    documentURL: window.documentURL,
                    processLaunchDate: window.processLaunchDate
                )
                didChange = true
            }
        }
        if didChange {
            emit(.snapshotUpdated(currentWindows()))
        }
    }

    public func handleAXEvent(_ event: AXObserverNotificationEvent) {
        switch event.kind {
        case .windowDestroyed:
            if let windowID = event.windowID, let existing = windowsByID[windowID] {
                scheduleCloseConfirmation(for: existing)
            } else {
                dirtyPIDs.insert(event.pid)
                scheduleCoalesceFlush(delay: coalesceInterval)
            }

        case .focusedWindowChanged:
            if let windowID = event.windowID,
               pendingCloses[windowID] == nil,
               let tracked = windowsByID[windowID],
               tracked.pid == event.pid,
               let app = appProvider.application(for: event.pid),
               app.isRegularActivationPolicy && app.isActive {
                updateFocusSelection(to: windowID)
            }
            dirtyPIDs.insert(event.pid)
            scheduleCoalesceFlush(delay: coalesceInterval)

        case .titleChanged:
            if let windowID = event.windowID {
                lastTitleNotificationUptimeByWindowID[windowID] = ProcessInfo.processInfo.systemUptime
            }
            dirtyPIDs.insert(event.pid)
            scheduleCoalesceFlush(delay: min(coalesceInterval, .milliseconds(40)))

        case .windowCreated, .windowMoved, .windowResized, .windowMiniaturized,
             .windowDeminiaturized, .mainWindowChanged,
             .applicationActivated, .applicationDeactivated,
             .applicationHidden, .applicationShown:
            dirtyPIDs.insert(event.pid)
            scheduleCoalesceFlush(delay: coalesceInterval)
        }
    }

    public func flushCoalescedEventsNow() async {
        let pidsToFlush = Array(dirtyPIDs).sorted()
        dirtyPIDs.removeAll()
        guard !pidsToFlush.isEmpty else { return }

        var deferredRetryDelay: TimeInterval?
        var anyUpdated = false

        for pid in pidsToFlush {
            guard let app = appProvider.application(for: pid),
                  app.isRegularActivationPolicy else {
                let stale = Self.sortedWindows(windowsByID.values.filter { $0.pid == pid })
                for window in stale {
                    pendingCloses.removeValue(forKey: window.windowID)
                    windowsByID.removeValue(forKey: window.windowID)
                    lastTitleNotificationUptimeByWindowID.removeValue(forKey: window.windowID)
                    OpenStageLog.accessibility.info(
                        "Emitting windowClosed for wid=\(window.windowID.rawValue) pid=\(window.pid) bundle=\(window.bundleIdentifier ?? "") reason=flushNotRegularOrExited."
                    )
                    emit(.windowClosed(window))
                    anyUpdated = true
                }
                continue
            }

            switch readBudget.tryConsume(pid: pid) {
            case .allowed:
                await refreshPIDInternal(app: app, enforceBudget: false)
                anyUpdated = true
            case let .exhausted(retryAfter):
                dirtyPIDs.insert(pid)
                deferredRetryDelay = min(deferredRetryDelay ?? retryAfter, retryAfter)
            }
        }

        if anyUpdated {
            recomputeFocusedWindow()
            emit(.snapshotUpdated(currentWindows()))
        }

        if let retryDelay = deferredRetryDelay, !dirtyPIDs.isEmpty {
            let millis = max(1, Int((retryDelay * 1000.0).rounded(.up)))
            scheduleCoalesceFlush(delay: .milliseconds(millis))
        }
    }

    public func processPendingCloseConfirmationsNow() async {
        let ids = Set(pendingCloses.keys)
        await confirmPendingCloses(ids: ids)
    }

    public func resetForPermissionLoss() {
        coalesceTask?.cancel()
        coalesceTask = nil
        closeConfirmationTask?.cancel()
        closeConfirmationTask = nil
        dirtyPIDs.removeAll()
        pendingCloses.removeAll()
        lastTitleNotificationUptimeByWindowID.removeAll()
    }

    private func scheduleCoalesceFlush(delay: Duration) {
        guard coalesceTask == nil else { return }
        let sleepFn = self.sleep
        coalesceTask = Task { [weak self] in
            do {
                try await sleepFn(delay)
            } catch {
                await self?.clearCoalesceTask()
                return
            }
            guard !Task.isCancelled else {
                await self?.clearCoalesceTask()
                return
            }
            await self?.runCoalesceTaskBody()
        }
    }

    private func clearCoalesceTask() {
        coalesceTask = nil
    }

    private func runCoalesceTaskBody() async {
        coalesceTask = nil
        await flushCoalescedEventsNow()
    }

    private func scheduleCloseConfirmation(for window: TrackedWindow) {
        if appProvider.application(for: window.pid) == nil {
            pendingCloses.removeValue(forKey: window.windowID)
            windowsByID.removeValue(forKey: window.windowID)
            lastTitleNotificationUptimeByWindowID.removeValue(forKey: window.windowID)
            recomputeFocusedWindow()
            OpenStageLog.accessibility.info(
                "Emitting windowClosed for wid=\(window.windowID.rawValue) pid=\(window.pid) bundle=\(window.bundleIdentifier ?? "") reason=scheduleProcessMissing."
            )
            emit(.windowClosed(window))
            emit(.snapshotUpdated(currentWindows()))
            return
        }

        pendingCloses[window.windowID] = window
        if focusedWindowIDValue == window.windowID {
            recomputeFocusedWindow()
        }
        guard closeConfirmationTask == nil else { return }

        let delay = closeConfirmationDelay
        let sleepFn = self.sleep
        closeConfirmationTask = Task { [weak self] in
            await self?.runCloseConfirmationLoop(delay: delay, sleepFn: sleepFn)
        }
    }

    private func runCloseConfirmationLoop(
        delay: Duration,
        sleepFn: @escaping @Sendable (Duration) async throws -> Void
    ) async {
        while !Task.isCancelled && !pendingCloses.isEmpty {
            let batchIDs = Set(pendingCloses.keys)
            do {
                try await sleepFn(delay)
            } catch {
                break
            }
            guard !Task.isCancelled else { break }
            await confirmPendingCloses(ids: batchIDs)
        }
        closeConfirmationTask = nil
    }

    private func confirmPendingCloses(ids: Set<WindowID>) async {
        guard !ids.isEmpty else { return }
        var didModifyInventory = false

        for windowID in ids.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let candidate = pendingCloses.removeValue(forKey: windowID) else {
                continue
            }

            // If process terminated or is no longer regular policy, confirm close immediately.
            guard let app = appProvider.application(for: candidate.pid),
                  app.isRegularActivationPolicy else {
                windowsByID.removeValue(forKey: windowID)
                lastTitleNotificationUptimeByWindowID.removeValue(forKey: windowID)
                OpenStageLog.accessibility.info(
                    "Emitting windowClosed for wid=\(windowID.rawValue) pid=\(candidate.pid) bundle=\(candidate.bundleIdentifier ?? "") reason=confirmNotRegularOrExited."
                )
                emit(.windowClosed(candidate))
                didModifyInventory = true
                continue
            }

            // Step 1: Re-check via AX on the PID's dedicated thread.
            // Never treat transient AX IPC errors (cooldown/timeout/budget) as evidence the window closed.
            let client = self.axClient
            let axSnapshot: AXWindowSnapshot?
            do {
                axSnapshot = try await scheduler.schedule(for: candidate.pid) {
                    try client.readWindowSnapshot(pid: candidate.pid, windowID: windowID)
                }
            } catch {
                if Self.isTransientAXCloseCheckError(error) {
                    OpenStageLog.accessibility.debug(
                        "Deferring close confirmation for window \(windowID.rawValue) (pid=\(candidate.pid)) after transient AX error: \(error.localizedDescription)"
                    )
                    continue
                }
                axSnapshot = nil
            }

            if let axSnapshot {
                let tracked = makeTrackedWindow(from: axSnapshot, app: app)
                let previous = windowsByID[windowID]
                windowsByID[windowID] = tracked
                if previous != tracked {
                    emit(.windowUpdated(tracked))
                    didModifyInventory = true
                }
                continue
            }

            // Step 2: Double-check WindowServer before confirming close.
            if closeVerifier.isWindowPresentInWindowServer(windowID: windowID, pid: candidate.pid) {
                if !app.isHidden,
                   let existing = windowsByID[windowID],
                   existing.isHiddenByApp {
                    let updated = Self.copyWindow(existing, isHiddenByApp: false)
                    windowsByID[windowID] = updated
                    emit(.windowUpdated(updated))
                    didModifyInventory = true
                }
                OpenStageLog.accessibility.debug(
                    "Window \(windowID.rawValue) absent in AX but still present in WindowServer; suppressing close."
                )
                continue
            }

            // Step 3: Suppress transient post-unhide close races (e.g. WeChat/Qt main window
            // re-exposing in kAXWindowsAttribute 100-600ms after app.unhide() on Stage switch-in).
            if let unhiddenAt = recentlyUnhiddenUptimeByPID[candidate.pid] {
                let elapsed = ProcessInfo.processInfo.systemUptime - unhiddenAt
                if elapsed >= 0 && elapsed < postUnhideCloseGraceSeconds {
                    let remainingMs = max(120, Int(((postUnhideCloseGraceSeconds - elapsed) * 1000.0).rounded(.up)) + 60)
                    dirtyPIDs.insert(candidate.pid)
                    scheduleCoalesceFlush(delay: .milliseconds(remainingMs))
                    OpenStageLog.accessibility.debug(
                        "Deferring close confirmation for window \(windowID.rawValue) (pid=\(candidate.pid)) within post-unhide grace."
                    )
                    continue
                }
                recentlyUnhiddenUptimeByPID.removeValue(forKey: candidate.pid)
            }

            windowsByID.removeValue(forKey: windowID)
            lastTitleNotificationUptimeByWindowID.removeValue(forKey: windowID)
            OpenStageLog.accessibility.info(
                "Emitting windowClosed for wid=\(windowID.rawValue) pid=\(candidate.pid) bundle=\(candidate.bundleIdentifier ?? "") reason=confirmedAbsentAXAndWindowServer."
            )
            emit(.windowClosed(candidate))
            didModifyInventory = true
        }

        if didModifyInventory {
            recomputeFocusedWindow()
            emit(.snapshotUpdated(currentWindows()))
        }
    }

    /// Lightweight focused-tab title fallback: performs a single-attribute `kAXTitleAttribute`
    /// read ONLY if `staleThresholdSeconds` have elapsed since the last AX title notification,
    /// avoiding periodic full-PID window re-enumeration.
    public func refreshFocusedWindowTitleIfStale(
        windowID: WindowID,
        pid: pid_t,
        staleThresholdSeconds: TimeInterval = 3.0
    ) async -> TrackedWindow? {
        guard let existing = windowsByID[windowID], existing.pid == pid else {
            return nil
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if let lastNotice = lastTitleNotificationUptimeByWindowID[windowID],
           nowUptime - lastNotice < staleThresholdSeconds {
            return nil
        }
        if case .exhausted = readBudget.tryConsume(pid: pid) {
            return nil
        }
        let client = self.axClient
        guard let latestTitle = try? await scheduler.schedule(for: pid, operation: {
            try client.readWindowTitle(pid: pid, windowID: windowID)
        }) else {
            return nil
        }
        lastTitleNotificationUptimeByWindowID[windowID] = nowUptime
        let normalizedTitle = latestTitle
        guard normalizedTitle != existing.title else {
            return nil
        }
        let updated = TrackedWindow(
            windowID: existing.windowID,
            pid: existing.pid,
            bundleIdentifier: existing.bundleIdentifier,
            appName: existing.appName,
            title: normalizedTitle,
            frame: existing.frame,
            displayStableKey: existing.displayStableKey,
            displayID: existing.displayID,
            isMinimized: existing.isMinimized,
            isFocused: existing.isFocused,
            isMain: existing.isMain,
            isFullscreen: existing.isFullscreen,
            isHiddenByApp: existing.isHiddenByApp,
            fingerprint: existing.fingerprint,
            lastSeenAt: now(),
            documentURL: existing.documentURL,
            processLaunchDate: existing.processLaunchDate
        )
        windowsByID[windowID] = updated
        emit(.windowUpdated(updated))
        return updated
    }

    @discardableResult
    private func refreshPIDInternal(
        app: RunningApplicationDescriptor,
        enforceBudget: Bool,
        precomputedCGMetadata: [UInt32: LiveAXClient.CGWindowMeta]? = nil
    ) async -> Bool {
        guard app.isRegularActivationPolicy else { return false }
        if enforceBudget {
            if case .exhausted = readBudget.tryConsume(pid: app.pid) {
                dirtyPIDs.insert(app.pid)
                return false
            }
        }

        let client = self.axClient
        let snapshots: [AXWindowSnapshot]
        do {
            snapshots = try await scheduler.schedule(for: app.pid) {
                if let liveAX = client as? LiveAXClient {
                    return try liveAX.enumerateWindows(pid: app.pid, precomputedCGMetadata: precomputedCGMetadata)
                }
                return try client.enumerateWindows(pid: app.pid)
            }
        } catch {
            OpenStageLog.accessibility.debug(
                "AX enumerateWindows failed for PID \(app.pid): \(error.localizedDescription)"
            )
            return false
        }

        var didChange = false
        let manageableSnapshots = snapshots.filter { snapshot in
            !LiveAXClient.isSmallTransientDialogOrBubble(
                subrole: snapshot.subrole,
                bundleIdentifier: app.bundleIdentifier,
                frame: snapshot.frame,
                isMain: snapshot.isMain,
                isMinimized: snapshot.isMinimized,
                isFullscreen: snapshot.isFullscreen,
                isResizable: snapshot.isResizable
            )
        }
        let seenIDs = Set(manageableSnapshots.map(\.windowID))
        if !manageableSnapshots.isEmpty {
            recentlyUnhiddenUptimeByPID.removeValue(forKey: app.pid)
        }
        for snapshot in manageableSnapshots {
            pendingCloses.removeValue(forKey: snapshot.windowID)
            let tracked = makeTrackedWindow(from: snapshot, app: app)
            let previous = windowsByID[snapshot.windowID]
            windowsByID[snapshot.windowID] = tracked

            if previous == nil {
                emit(.windowAdded(tracked))
                didChange = true
            } else if previous != tracked {
                emit(.windowUpdated(tracked))
                didChange = true
            }
        }

        // Hidden macOS apps (Electron/Chrome/WeChat) frequently return [] from kAXWindowsAttribute while hidden,
        // or expose only a partial window subset (e.g., an active voice/video call window or transient permission
        // bubble); preserve all unseen tracked windows for this PID and mark them hidden.
        if app.isHidden {
            for (wid, existing) in windowsByID where existing.pid == app.pid && !seenIDs.contains(wid) {
                pendingCloses.removeValue(forKey: wid)
                if !existing.isHiddenByApp {
                    let updated = Self.copyWindow(existing, isHiddenByApp: true)
                    windowsByID[wid] = updated
                    emit(.windowUpdated(updated))
                    didChange = true
                }
            }
            return didChange
        }

        // Any previously tracked window for this PID not in `snapshots` enters close confirmation.
        // Clear any stale `isHiddenByApp` flag first because the owning process is no longer hidden.
        let disappeared = windowsByID.values.filter { $0.pid == app.pid && !seenIDs.contains($0.windowID) }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        for window in disappeared {
            if window.isHiddenByApp {
                if manageableSnapshots.isEmpty && recentlyUnhiddenUptimeByPID[app.pid] == nil {
                    recentlyUnhiddenUptimeByPID[app.pid] = nowUptime
                }
                let updated = Self.copyWindow(window, isHiddenByApp: false)
                windowsByID[window.windowID] = updated
                emit(.windowUpdated(updated))
                scheduleCloseConfirmation(for: updated)
                didChange = true
            } else {
                scheduleCloseConfirmation(for: window)
                didChange = true
            }
        }
        return didChange
    }

    public func markApplicationsUnhidden(pids: Set<pid_t>) {
        guard !pids.isEmpty else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        var unhiddenTransitionPIDs = Set<pid_t>()
        for pid in pids where pid > 0 {
            if appProvider.application(for: pid)?.isHidden == true {
                unhiddenTransitionPIDs.insert(pid)
            }
        }
        var didChange = false
        for (wid, existing) in windowsByID where pids.contains(existing.pid) && existing.isHiddenByApp {
            unhiddenTransitionPIDs.insert(existing.pid)
            let updated = Self.copyWindow(existing, isHiddenByApp: false)
            windowsByID[wid] = updated
            emit(.windowUpdated(updated))
            didChange = true
        }
        for pid in unhiddenTransitionPIDs {
            recentlyUnhiddenUptimeByPID[pid] = nowUptime
        }
        if didChange {
            emit(.snapshotUpdated(Self.sortedWindows(Array(windowsByID.values))))
        }
    }

    public func recordAppliedFrame(_ frame: CGRect, for windowID: WindowID) {
        guard let existing = windowsByID[windowID], existing.frame != frame else { return }
        let updated = Self.copyWindow(existing, frame: frame)
        windowsByID[windowID] = updated
        emit(.windowUpdated(updated))
        emit(.snapshotUpdated(Self.sortedWindows(Array(windowsByID.values))))
    }

    private func makeTrackedWindow(
        from snapshot: AXWindowSnapshot,
        app: RunningApplicationDescriptor
    ) -> TrackedWindow {
        let monitor = topologyProvider.monitor(containingCGRect: snapshot.frame)
        let fingerprint = WindowFingerprint(
            snapshot: snapshot,
            bundleIdentifier: app.bundleIdentifier,
            processName: app.localizedName
        )
        return TrackedWindow(
            windowID: snapshot.windowID,
            pid: snapshot.pid,
            bundleIdentifier: app.bundleIdentifier,
            appName: app.localizedName,
            title: snapshot.title ?? "",
            frame: snapshot.frame,
            displayStableKey: monitor?.stableKey,
            displayID: monitor?.displayID,
            isMinimized: snapshot.isMinimized,
            isFocused: app.isActive && snapshot.isFocused,
            isMain: snapshot.isMain,
            isFullscreen: snapshot.isFullscreen,
            isHiddenByApp: app.isHidden,
            fingerprint: fingerprint,
            lastSeenAt: now(),
            documentURL: snapshot.documentURL,
            processLaunchDate: app.launchDate
        )
    }

    private func updateFocusSelection(to windowID: WindowID) {
        if focusedWindowIDValue != windowID {
            focusedWindowIDValue = windowID
            for (id, win) in windowsByID {
                let shouldBeFocused = (id == windowID)
                if win.isFocused != shouldBeFocused {
                    windowsByID[id] = Self.copyWindow(win, isFocused: shouldBeFocused)
                }
            }
            emit(.focusedWindowChanged(windowID))
        }
    }

    @discardableResult
    private func recomputeFocusedWindow() -> Bool {
        let activePIDs = appProvider.activeRegularApplicationPIDs()
        var didChange = false

        var focusedCandidates: [TrackedWindow] = []
        for (id, win) in windowsByID {
            let effectiveFocused = activePIDs.contains(win.pid)
                && pendingCloses[id] == nil
                && win.isFocused
            if win.isFocused != effectiveFocused {
                let updated = Self.copyWindow(win, isFocused: effectiveFocused)
                windowsByID[id] = updated
                emit(.windowUpdated(updated))
                didChange = true
            }
            if effectiveFocused, let current = windowsByID[id] {
                focusedCandidates.append(current)
            }
        }

        let chosen = Self.sortedWindows(focusedCandidates).first
        if let chosen {
            for win in focusedCandidates where win.windowID != chosen.windowID {
                let updated = Self.copyWindow(win, isFocused: false)
                windowsByID[win.windowID] = updated
                emit(.windowUpdated(updated))
                didChange = true
            }
        }

        let nextFocused = chosen?.windowID
        if nextFocused != focusedWindowIDValue {
            focusedWindowIDValue = nextFocused
            emit(.focusedWindowChanged(nextFocused))
            didChange = true
        }
        return didChange
    }

    private static func copyWindow(
        _ win: TrackedWindow,
        frame: CGRect? = nil,
        isFocused: Bool? = nil,
        isHiddenByApp: Bool? = nil
    ) -> TrackedWindow {
        TrackedWindow(
            windowID: win.windowID,
            pid: win.pid,
            bundleIdentifier: win.bundleIdentifier,
            appName: win.appName,
            title: win.title,
            frame: frame ?? win.frame,
            displayStableKey: win.displayStableKey,
            displayID: win.displayID,
            isMinimized: win.isMinimized,
            isFocused: isFocused ?? win.isFocused,
            isMain: win.isMain,
            isFullscreen: win.isFullscreen,
            isHiddenByApp: isHiddenByApp ?? win.isHiddenByApp,
            fingerprint: win.fingerprint,
            lastSeenAt: win.lastSeenAt,
            documentURL: win.documentURL,
            processLaunchDate: win.processLaunchDate
        )
    }

    private func emit(_ event: WindowInventoryEvent) {
        eventSequence &+= 1
        let seq = eventSequence
        for continuation in continuations.values {
            continuation.yield(event)
        }
        for continuation in sequencedContinuations.values {
            continuation.yield((seq, event))
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func removeSequencedContinuation(id: UUID) {
        sequencedContinuations.removeValue(forKey: id)
    }

    private static func isTransientAXCloseCheckError(_ error: Error) -> Bool {
        guard let axError = error as? AXClientError else {
            return true
        }
        switch axError {
        case .invalidWindowID, .invalidElement, .processNotFound:
            return false
        case .cannotComplete, .processInCooldown, .readBudgetExhausted,
             .accessibilityNotTrusted, .apiDisabled, .threadStopped,
             .axError, .symbolUnavailable, .attributeUnsupported, .actionUnsupported:
            return true
        }
    }

    private static func sortedWindows(_ windows: [TrackedWindow]) -> [TrackedWindow] {
        windows.sorted { lhs, rhs in
            if lhs.pid != rhs.pid {
                return lhs.pid < rhs.pid
            }
            return lhs.windowID.rawValue < rhs.windowID.rawValue
        }
    }
}
