import AppKit
import ApplicationServices
import Darwin
import Foundation
import os

@MainActor
private final class WorkspaceAppBadgeCache {
    static let shared = WorkspaceAppBadgeCache()

    private struct CachedAppBadgeIdentity: Sendable {
        let lowerTitle: String?
        let bundleID: String?
        let isProhibited: Bool
    }

    private var dockPID: pid_t?
    private var entriesByPID: [pid_t: CachedAppBadgeIdentity] = [:]
    private var didSeed: Bool = false
    private var launchObserver: (any NSObjectProtocol)?
    private var activateObserver: (any NSObjectProtocol)?
    private var terminateObserver: (any NSObjectProtocol)?

    private init() {}

    func snapshot() -> DockBadgeRuntimeSnapshot {
        seedIfNeeded()
        let resolvedDockPID: pid_t?
        if let cachedDockPID = dockPID, Self.isProcessAlive(cachedDockPID) {
            resolvedDockPID = cachedDockPID
        } else {
            let refreshedDockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { !$0.isTerminated })?.processIdentifier
            dockPID = refreshedDockPID
            resolvedDockPID = refreshedDockPID
        }

        var map: [String: String] = [:]
        map.reserveCapacity(entriesByPID.count)
        for identity in entriesByPID.values where !identity.isProhibited {
            if let name = identity.lowerTitle,
               let bid = identity.bundleID,
               map[name] == nil {
                map[name] = bid
            }
        }
        return DockBadgeRuntimeSnapshot(dockPID: resolvedDockPID, runningAppsByLowerTitle: map)
    }

    private func seedIfNeeded() {
        guard !didSeed else { return }
        didSeed = true
        let runningApps = NSWorkspace.shared.runningApplications
        entriesByPID.reserveCapacity(runningApps.count)
        for app in runningApps where !app.isTerminated {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            let trimmedName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let lowerTitle = (trimmedName?.isEmpty == false) ? trimmedName : nil
            let rawBundleID = app.bundleIdentifier
            let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil
            let isProhibited = (app.activationPolicy == .prohibited)
            record(pid: pid, lowerTitle: lowerTitle, bundleID: bundleID, isProhibited: isProhibited)
        }

        let center = NSWorkspace.shared.notificationCenter
        launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            guard pid > 0 else { return }
            let trimmedName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let lowerTitle = (trimmedName?.isEmpty == false) ? trimmedName : nil
            let rawBundleID = app.bundleIdentifier
            let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil
            let isProhibited = (app.activationPolicy == .prohibited)
            MainActor.assumeIsolated {
                self?.record(pid: pid, lowerTitle: lowerTitle, bundleID: bundleID, isProhibited: isProhibited)
            }
        }
        activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            guard pid > 0 else { return }
            let trimmedName = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let lowerTitle = (trimmedName?.isEmpty == false) ? trimmedName : nil
            let rawBundleID = app.bundleIdentifier
            let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil
            let isProhibited = (app.activationPolicy == .prohibited)
            MainActor.assumeIsolated {
                self?.recordIfIncomplete(pid: pid, lowerTitle: lowerTitle, bundleID: bundleID, isProhibited: isProhibited)
            }
        }
        terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            guard pid > 0 else { return }
            MainActor.assumeIsolated {
                self?.remove(pid: pid)
            }
        }
    }

    private func recordIfIncomplete(pid: pid_t, lowerTitle: String?, bundleID: String?, isProhibited: Bool) {
        if let existing = entriesByPID[pid],
           !existing.isProhibited,
           existing.lowerTitle != nil,
           existing.bundleID != nil {
            return
        }
        record(pid: pid, lowerTitle: lowerTitle, bundleID: bundleID, isProhibited: isProhibited)
    }

    private func record(pid: pid_t, lowerTitle: String?, bundleID: String?, isProhibited: Bool) {
        entriesByPID[pid] = CachedAppBadgeIdentity(
            lowerTitle: lowerTitle,
            bundleID: bundleID,
            isProhibited: isProhibited
        )
        if bundleID?.lowercased() == "com.apple.dock" {
            dockPID = pid
        }
    }

    private func remove(pid: pid_t) {
        entriesByPID.removeValue(forKey: pid)
        if dockPID == pid {
            dockPID = nil
        }
    }

    private static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}

/// Main-actor captured Dock & running app snapshot so background badge polling avoids AppKit calls off-main.
public struct DockBadgeRuntimeSnapshot: Sendable {
    public let dockPID: pid_t?
    public let runningAppsByLowerTitle: [String: String]

    public init(dockPID: pid_t?, runningAppsByLowerTitle: [String: String]) {
        self.dockPID = dockPID
        self.runningAppsByLowerTitle = runningAppsByLowerTitle
    }

    @MainActor
    public static func captureFromWorkspace() -> DockBadgeRuntimeSnapshot {
        WorkspaceAppBadgeCache.shared.snapshot()
    }
}

/// Abstraction over reading application notification badge labels (e.g. Dock `AXStatusLabel`).
public protocol AppNotificationBadgeProviding: Sendable {
    /// Returns `[lowercasedBundleIdentifier: nonEmptyBadgeLabel]` for running apps with active badges.
    func fetchBadgesByBundleID() -> [String: String]
    func fetchBadgesByBundleID(snapshot: DockBadgeRuntimeSnapshot?) -> [String: String]
}

public extension AppNotificationBadgeProviding {
    func fetchBadgesByBundleID(snapshot: DockBadgeRuntimeSnapshot?) -> [String: String] {
        fetchBadgesByBundleID()
    }
}

/// Live macOS Dock Accessibility reader extracting unread notification badge counts/labels off the main thread.
public final class LiveDockNotificationBadgeProvider: AppNotificationBadgeProviding, @unchecked Sendable {
    internal struct BadgedDockItemMetadata: Sendable, Equatable {
        let isRunning: Bool
        let url: URL?
        let title: String?
    }

    private struct CachedDockList: @unchecked Sendable {
        let dockPID: pid_t
        let listElement: AXUIElement
    }

    private struct CFArrayBox: @unchecked Sendable {
        let array: CFArray
    }

    private static let statusLabelAttributeName = "AXStatusLabel"
    private static let applicationRunningAttributeName = "AXIsApplicationRunning"
    private static let badgedItemAttributeNamesBox = CFArrayBox(
        array: [
            applicationRunningAttributeName as CFString,
            kAXURLAttribute as CFString,
            kAXTitleAttribute as CFString
        ] as CFArray
    )
    private static var badgedItemAttributeNames: CFArray { badgedItemAttributeNamesBox.array }

    private let bundleIDCache = OSAllocatedUnfairLock<[URL: String]>(initialState: [:])
    private let cachedDockList = OSAllocatedUnfairLock<CachedDockList?>(initialState: nil)

    public init() {}

    internal static func extractBadgedDockItemMetadata(fromValues values: [Any]?) -> BadgedDockItemMetadata {
        guard let values else {
            return BadgedDockItemMetadata(isRunning: true, url: nil, title: nil)
        }
        let isRunning: Bool
        if !values.isEmpty, let runningNumber = values[0] as? NSNumber {
            isRunning = runningNumber.boolValue
        } else {
            isRunning = true
        }
        let url = values.count > 1 ? (values[1] as? URL) : nil
        let title = values.count > 2 ? (values[2] as? String) : nil
        return BadgedDockItemMetadata(isRunning: isRunning, url: url, title: title)
    }

    public func fetchBadgesByBundleID() -> [String: String] {
        fetchBadgesByBundleID(snapshot: nil)
    }

    public func fetchBadgesByBundleID(snapshot: DockBadgeRuntimeSnapshot?) -> [String: String] {
        guard AXIsProcessTrusted() else { return [:] }
        let resolvedDockPID: pid_t? = snapshot?.dockPID
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { !$0.isTerminated })?.processIdentifier
        guard let dockPID = resolvedDockPID, dockPID > 0 else {
            cachedDockList.withLock { $0 = nil }
            return [:]
        }

        guard let dockItems = fetchDockItems(forDockPID: dockPID) else {
            return [:]
        }

        var result: [String: String] = [:]
        var runningAppsByLowerTitle: [String: String]? = snapshot?.runningAppsByLowerTitle
        let allowLiveWorkspaceLookup = (snapshot == nil)

        for item in dockItems {
            var statusRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, Self.statusLabelAttributeName as CFString, &statusRef) == .success,
                  let rawStatus = statusRef as? String else {
                continue
            }
            let badge = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !badge.isEmpty, badge != "0" else {
                continue
            }

            var valuesRef: CFArray?
            let bundleID: String?
            if AXUIElementCopyMultipleAttributeValues(item, Self.badgedItemAttributeNames, [], &valuesRef) == .success {
                let metadata = Self.extractBadgedDockItemMetadata(fromValues: valuesRef as? [Any])
                // Skip stale/non-running Dock tiles if macOS ever surfaces a status label while quit.
                guard metadata.isRunning else {
                    continue
                }
                bundleID = resolveBundleIdentifier(
                    url: metadata.url,
                    title: metadata.title,
                    runningAppsByLowerTitle: &runningAppsByLowerTitle,
                    allowLiveWorkspaceLookup: allowLiveWorkspaceLookup
                )
            } else {
                var runningRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, Self.applicationRunningAttributeName as CFString, &runningRef) == .success,
                   let isRunning = (runningRef as? NSNumber)?.boolValue,
                   !isRunning {
                    continue
                }
                bundleID = resolveBundleIdentifier(
                    forDockItem: item,
                    runningAppsByLowerTitle: &runningAppsByLowerTitle,
                    allowLiveWorkspaceLookup: allowLiveWorkspaceLookup
                )
            }

            if let bundleID {
                result[bundleID.lowercased()] = badge
            }
        }

        return result
    }

    private func fetchDockItems(forDockPID dockPID: pid_t) -> [AXUIElement]? {
        if let cached = cachedDockList.withLock({ $0 }), cached.dockPID == dockPID {
            var itemsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(cached.listElement, kAXChildrenAttribute as CFString, &itemsRef) == .success,
               let items = itemsRef as? [AXUIElement],
               !items.isEmpty {
                return items
            }
            cachedDockList.withLock { current in
                if current?.dockPID == dockPID {
                    current = nil
                }
            }
        }

        let dockElement = AXUIElementCreateApplication(dockPID)
        _ = AXUIElementSetMessagingTimeout(dockElement, 0.25)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dockElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let dockChildren = childrenRef as? [AXUIElement] else {
            cachedDockList.withLock { $0 = nil }
            return nil
        }

        var listElement: AXUIElement?
        for child in dockChildren {
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
               (roleRef as? String) == (kAXListRole as String) {
                listElement = child
                break
            }
        }
        guard let listElement else {
            cachedDockList.withLock { $0 = nil }
            return nil
        }

        _ = AXUIElementSetMessagingTimeout(listElement, 0.25)
        var itemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(listElement, kAXChildrenAttribute as CFString, &itemsRef) == .success,
              let dockItems = itemsRef as? [AXUIElement] else {
            cachedDockList.withLock { $0 = nil }
            return nil
        }

        let cachedEntry = CachedDockList(dockPID: dockPID, listElement: listElement)
        cachedDockList.withLock {
            $0 = cachedEntry
        }
        return dockItems
    }

    private func resolveBundleIdentifier(
        forDockItem item: AXUIElement,
        runningAppsByLowerTitle: inout [String: String]?,
        allowLiveWorkspaceLookup: Bool
    ) -> String? {
        var urlRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success,
           let url = urlRef as? URL,
           let resolved = resolveBundleIdentifier(forURL: url) {
            return resolved
        }

        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String else {
            return nil
        }
        return resolveBundleIdentifier(
            forTitle: title,
            runningAppsByLowerTitle: &runningAppsByLowerTitle,
            allowLiveWorkspaceLookup: allowLiveWorkspaceLookup
        )
    }

    private func resolveBundleIdentifier(
        url: URL?,
        title: String?,
        runningAppsByLowerTitle: inout [String: String]?,
        allowLiveWorkspaceLookup: Bool
    ) -> String? {
        if let url, let resolved = resolveBundleIdentifier(forURL: url) {
            return resolved
        }
        guard let title else { return nil }
        return resolveBundleIdentifier(
            forTitle: title,
            runningAppsByLowerTitle: &runningAppsByLowerTitle,
            allowLiveWorkspaceLookup: allowLiveWorkspaceLookup
        )
    }

    private func resolveBundleIdentifier(forURL url: URL) -> String? {
        if let cached = bundleIDCache.withLock({ $0[url] }) {
            return cached.isEmpty ? nil : cached
        }
        let resolved = Bundle(url: url)?.bundleIdentifier ?? ""
        bundleIDCache.withLock { cache in
            if cache.count > 256 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[url] = resolved
        }
        return resolved.isEmpty ? nil : resolved
    }

    private func resolveBundleIdentifier(
        forTitle title: String,
        runningAppsByLowerTitle: inout [String: String]?,
        allowLiveWorkspaceLookup: Bool
    ) -> String? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedTitle.isEmpty else { return nil }

        if runningAppsByLowerTitle == nil && allowLiveWorkspaceLookup {
            var map: [String: String] = [:]
            for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
                if let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !name.isEmpty,
                   let bid = app.bundleIdentifier,
                   !bid.isEmpty,
                   map[name] == nil {
                    map[name] = bid
                }
            }
            runningAppsByLowerTitle = map
        }
        return runningAppsByLowerTitle?[normalizedTitle]
    }
}

/// Polls running app Dock badges on a background utility queue (Red Line 1 compliant)
/// and notifies `@MainActor` observers only when badge state actually changes.
@MainActor
public final class AppNotificationBadgeMonitor {
    private struct ObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private final class TaskBox: @unchecked Sendable {
        private struct State: Sendable {
            var task: Task<Void, Never>?
            var fastRefreshTask: Task<Void, Never>?
            var sleepObservers: [ObserverBox] = []
        }

        private let lock = OSAllocatedUnfairLock<State>(initialState: State())

        func set(_ task: Task<Void, Never>?) {
            let previous = lock.withLock { state -> Task<Void, Never>? in
                let old = state.task
                state.task = task
                return old
            }
            previous?.cancel()
        }

        func setFastRefresh(_ task: Task<Void, Never>?) {
            let previous = lock.withLock { state -> Task<Void, Never>? in
                let old = state.fastRefreshTask
                state.fastRefreshTask = task
                return old
            }
            previous?.cancel()
        }

        func replaceSleepObservers(_ observers: [NSObjectProtocol]) {
            let boxed = observers.map(ObserverBox.init(token:))
            let previous = lock.withLock { state -> [ObserverBox] in
                let old = state.sleepObservers
                state.sleepObservers = boxed
                return old
            }
            for item in previous {
                NSWorkspace.shared.notificationCenter.removeObserver(item.token)
            }
        }

        func cleanup() {
            let (task, fastTask, observers) = lock.withLock { state -> (Task<Void, Never>?, Task<Void, Never>?, [ObserverBox]) in
                let t = state.task
                state.task = nil
                let f = state.fastRefreshTask
                state.fastRefreshTask = nil
                let obs = state.sleepObservers
                state.sleepObservers = []
                return (t, f, obs)
            }
            task?.cancel()
            fastTask?.cancel()
            for item in observers {
                NSWorkspace.shared.notificationCenter.removeObserver(item.token)
            }
        }
    }

    private struct ParsedBadgeCount: Sendable, Equatable {
        let value: Int
        let isOverflow: Bool
    }

    public private(set) var badgesByBundleID: [String: String] = [:]
    public private(set) var acknowledgedBadgesByBundleID: [String: String] = [:]
    public private(set) var isPausedForSleep: Bool = false
    public var onBadgesChanged: (@MainActor ([String: String]) -> Void)?

    public var visibleBadgesByBundleID: [String: String] {
        var visible: [String: String] = [:]
        visible.reserveCapacity(badgesByBundleID.count)
        for (key, value) in badgesByBundleID where acknowledgedBadgesByBundleID[key] != value {
            visible[key] = value
        }
        return visible
    }

    public var hasVisibleBadges: Bool {
        badgesByBundleID.contains { acknowledgedBadgesByBundleID[$0.key] != $0.value }
    }

    private let provider: any AppNotificationBadgeProviding
    private let pollInterval: Duration
    private let observeSleepNotifications: Bool
    private let fetchQueue = DispatchQueue(
        label: "com.openstage.accessibility.notification-badges",
        qos: .utility
    )
    private let taskBox = TaskBox()
    private var isMonitoring: Bool = false
    private var isFetchInFlight: Bool = false
    private var pendingRefreshRequested: Bool = false

    public init(
        provider: any AppNotificationBadgeProviding = LiveDockNotificationBadgeProvider(),
        pollInterval: Duration = .seconds(1.5),
        observeSleepNotifications: Bool = true
    ) {
        self.provider = provider
        self.pollInterval = max(.milliseconds(200), pollInterval)
        self.observeSleepNotifications = observeSleepNotifications
    }

    deinit {
        taskBox.cleanup()
    }

    public func badgeLabel(forBundleIdentifier bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        let key = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, let value = badgesByBundleID[key] else { return nil }
        if acknowledgedBadgesByBundleID[key] == value {
            return nil
        }
        return value
    }

    public func rawBadgeLabel(forBundleIdentifier bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        let key = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return badgesByBundleID[key]
    }

    @discardableResult
    public func acknowledgeBadge(forBundleIdentifier bundleIdentifier: String?) -> Bool {
        let key = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !key.isEmpty,
              let current = badgesByBundleID[key],
              !current.isEmpty else {
            return false
        }
        guard acknowledgedBadgesByBundleID[key] != current else {
            return false
        }
        acknowledgedBadgesByBundleID[key] = current
        onBadgesChanged?(visibleBadgesByBundleID)
        return true
    }

    public func scheduleFastRefreshBurst(followUpDelays: [Duration] = [.milliseconds(250), .milliseconds(900)]) {
        guard isMonitoring, !isPausedForSleep else { return }
        let task = Task { @MainActor [weak self] in
            guard let self, self.isMonitoring, !self.isPausedForSleep else { return }
            _ = await self.refreshNowAsync()
            for delay in followUpDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, self.isMonitoring, !self.isPausedForSleep else { return }
                _ = await self.refreshNowAsync()
            }
        }
        taskBox.setFastRefresh(task)
    }

    public func pauseForSleep() {
        isPausedForSleep = true
    }

    public func resumeAfterWake() {
        isPausedForSleep = false
        if isMonitoring {
            refreshNow()
        }
    }

    public func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        isPausedForSleep = false
        if observeSleepNotifications {
            let center = NSWorkspace.shared.notificationCenter
            let tokens: [NSObjectProtocol] = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.pauseForSleep() }
                },
                center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.pauseForSleep() }
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.resumeAfterWake() }
                },
                center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.resumeAfterWake() }
                }
            ]
            taskBox.replaceSleepObservers(tokens)
        }
        let interval = pollInterval
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let shouldContinue: Bool
                if let self, self.isMonitoring {
                    if !self.isPausedForSleep {
                        _ = await self.refreshNowAsync()
                    }
                    shouldContinue = self.isMonitoring
                } else {
                    shouldContinue = false
                }
                guard shouldContinue else { break }
                try? await Task.sleep(for: interval, tolerance: .milliseconds(350))
            }
        }
        taskBox.set(task)
    }

    public func stop() {
        isMonitoring = false
        isPausedForSleep = false
        pendingRefreshRequested = false
        acknowledgedBadgesByBundleID.removeAll()
        taskBox.cleanup()
    }

    public func refreshNow() {
        if isFetchInFlight {
            pendingRefreshRequested = true
            return
        }
        Task { @MainActor [weak self] in
            _ = await self?.refreshNowAsync()
        }
    }

    @discardableResult
    public func refreshNowAsync() async -> [String: String] {
        if isFetchInFlight {
            pendingRefreshRequested = true
            return badgesByBundleID
        }
        isFetchInFlight = true
        defer { isFetchInFlight = false }

        let provider = self.provider
        let queue = self.fetchQueue
        repeat {
            pendingRefreshRequested = false
            let snapshot: DockBadgeRuntimeSnapshot? = (provider is LiveDockNotificationBadgeProvider)
                ? DockBadgeRuntimeSnapshot.captureFromWorkspace()
                : nil
            let nextRaw = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: provider.fetchBadgesByBundleID(snapshot: snapshot))
                }
            }

            var normalized: [String: String] = [:]
            normalized.reserveCapacity(nextRaw.count)
            for (bundleID, label) in nextRaw {
                let trimmedKey = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedKey.isEmpty, !trimmedLabel.isEmpty, trimmedLabel != "0" {
                    normalized[trimmedKey] = trimmedLabel
                }
            }

            let oldRaw = badgesByBundleID
            let oldVisible = visibleBadgesByBundleID
            badgesByBundleID = normalized
            reconcileAcknowledgements(with: normalized)
            let newVisible = visibleBadgesByBundleID

            if normalized != oldRaw || newVisible != oldVisible {
                onBadgesChanged?(newVisible)
            }
        } while pendingRefreshRequested

        return badgesByBundleID
    }

    private func reconcileAcknowledgements(with nextBadges: [String: String]) {
        for key in Array(acknowledgedBadgesByBundleID.keys) {
            guard let nextLabel = nextBadges[key] else {
                acknowledgedBadgesByBundleID.removeValue(forKey: key)
                continue
            }
            guard let ackedLabel = acknowledgedBadgesByBundleID[key] else {
                continue
            }
            if nextLabel == ackedLabel {
                continue
            }
            if let nextCount = Self.parseBadgeCount(nextLabel),
               let ackedCount = Self.parseBadgeCount(ackedLabel) {
                if nextCount.value < ackedCount.value
                    || (nextCount.value == ackedCount.value && !nextCount.isOverflow && ackedCount.isOverflow) {
                    acknowledgedBadgesByBundleID[key] = nextLabel
                } else {
                    acknowledgedBadgesByBundleID.removeValue(forKey: key)
                }
            } else {
                acknowledgedBadgesByBundleID.removeValue(forKey: key)
            }
        }
    }

    private static func parseBadgeCount(_ label: String) -> ParsedBadgeCount? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isOverflow = trimmed.hasSuffix("+")
        let numericBody = isOverflow ? String(trimmed.dropLast()) : trimmed
        let stripped = numericBody
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        guard !stripped.isEmpty,
              stripped.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(stripped) else {
            return nil
        }
        return ParsedBadgeCount(value: value, isOverflow: isOverflow)
    }
}
