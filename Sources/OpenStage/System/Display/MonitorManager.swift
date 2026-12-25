import AppKit
import OpenStagePersistence
import Combine
import CoreGraphics
import Foundation
import os

/// Live `NSScreen` + CoreGraphics display reader hopping to `@MainActor` for `NSScreen.screens`.
public struct LiveDisplayScreenReader: DisplayScreenReading, Sendable {
    public init() {}

    public func readDisplays() async -> [RawDisplayInfo] {
        await MainActor.run {
            let screens = NSScreen.screens
            let screenPairs: [(screen: NSScreen, displayID: CGDirectDisplayID)] = screens.compactMap { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (screen, CGDirectDisplayID(number.uint32Value))
            }
            let cgMainID = CGMainDisplayID()
            let resolvedMainDisplayID: CGDirectDisplayID? =
                screenPairs.first(where: { $0.displayID == cgMainID })?.displayID
                ?? screenPairs.first(where: { $0.screen.frame.origin == .zero })?.displayID
                ?? screenPairs.first?.displayID
            let primaryHeight = screenPairs.first(where: { $0.displayID == resolvedMainDisplayID })?.screen.frame.height
                ?? screens.first(where: { $0.frame.origin == .zero })?.frame.height
                ?? screens.first?.frame.height
                ?? 0

            var results: [RawDisplayInfo] = []
            var seenDisplayIDs = Set<CGDirectDisplayID>()

            for (screen, displayID) in screenPairs {
                seenDisplayIDs.insert(displayID)

                let mirrorMasterRaw = CGDisplayMirrorsDisplay(displayID)
                let isInMirrorSet = CGDisplayIsInMirrorSet(displayID) != 0
                let mirroredMaster: CGDirectDisplayID? = (isInMirrorSet && mirrorMasterRaw != kCGNullDirectDisplay && mirrorMasterRaw != displayID)
                    ? mirrorMasterRaw
                    : nil

                results.append(
                    RawDisplayInfo(
                        displayID: displayID,
                        localizedName: screen.localizedName,
                        appKitFrame: screen.frame,
                        appKitVisibleFrame: screen.visibleFrame,
                        primaryDisplayHeight: primaryHeight,
                        backingScaleFactor: screen.backingScaleFactor,
                        isMain: displayID == resolvedMainDisplayID,
                        isBuiltIn: CGDisplayIsBuiltin(displayID) != 0,
                        mirroredMasterDisplayID: mirroredMaster
                    )
                )
            }

            // Supplement any online secondary displays hidden in mirror sets.
            var onlineCount: UInt32 = 0
            if CGGetOnlineDisplayList(0, nil, &onlineCount) == .success, onlineCount > 0 {
                var onlineIDs = [CGDirectDisplayID](repeating: 0, count: Int(onlineCount))
                if CGGetOnlineDisplayList(onlineCount, &onlineIDs, &onlineCount) == .success {
                    for displayID in onlineIDs.prefix(Int(onlineCount)) where !seenDisplayIDs.contains(displayID) {
                        let mirrorMasterRaw = CGDisplayMirrorsDisplay(displayID)
                        let isInMirrorSet = CGDisplayIsInMirrorSet(displayID) != 0
                        guard isInMirrorSet, mirrorMasterRaw != kCGNullDirectDisplay, mirrorMasterRaw != displayID else {
                            continue
                        }
                        let masterRawInfo = results.first(where: { $0.displayID == mirrorMasterRaw })
                        let fallbackFrame = masterRawInfo?.appKitFrame ?? CGRect(
                            x: 0,
                            y: 0,
                            width: CGFloat(CGDisplayPixelsWide(displayID)),
                            height: CGFloat(CGDisplayPixelsHigh(displayID))
                        )
                        results.append(
                            RawDisplayInfo(
                                displayID: displayID,
                                localizedName: masterRawInfo?.localizedName ?? "Mirrored Display \(displayID)",
                                appKitFrame: fallbackFrame,
                                appKitVisibleFrame: masterRawInfo?.appKitVisibleFrame ?? fallbackFrame,
                                primaryDisplayHeight: primaryHeight,
                                backingScaleFactor: masterRawInfo?.backingScaleFactor ?? 1.0,
                                isMain: false,
                                isBuiltIn: CGDisplayIsBuiltin(displayID) != 0,
                                mirroredMasterDisplayID: mirrorMasterRaw
                            )
                        )
                    }
                }
            }

            return results
        }
    }
}

private final class DisplayReconfigCallbackBox: @unchecked Sendable {
    weak var manager: MonitorManager?

    init(manager: MonitorManager) {
        self.manager = manager
    }
}

private struct NotificationTokenBox: @unchecked Sendable {
    let token: NSObjectProtocol
}

private struct CallbackBoxPointer: @unchecked Sendable {
    let rawValue: UnsafeMutableRawPointer
}

private let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
    guard let userInfo else { return }
    if flags.contains(.beginConfigurationFlag) {
        return
    }
    let box = Unmanaged<DisplayReconfigCallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
    box.manager?.scheduleReconfigurationRefresh()
}

/// Manages connected display snapshots, hardware fingerprints, safe areas, and topology change streams.
public final class MonitorManager: DisplayTopologyProviding, @unchecked Sendable {
    private struct State: Sendable {
        var monitors: [MonitorSnapshot] = []
        var monitorsByID: [CGDirectDisplayID: MonitorSnapshot] = [:]
        var excludedDisplayKeys: Set<String> = []
        var pinnedDisplayKeys: Set<String> = []
        var continuations: [UUID: AsyncStream<DisplayTopologyChange>.Continuation] = [:]
        var coalesceTask: Task<Void, Never>?
        var callbackBoxPtr: CallbackBoxPointer?
        var callbackRegistered = false
        var screenObserver: NotificationTokenBox?
        var isRefreshing = false
        var refreshWaiters: [CheckedContinuation<Void, Never>] = []
        var restoreLayoutOnReconnect: Bool = true
        var reconnectModeController: (any DisplayModeControlling)?
        var savedArrangementsProvider: (@Sendable () -> [SavedDisplayArrangementRecord])?
        var reconnectRestoreCooldownSeconds: TimeInterval = 2.0
        var lastReconnectRestoreUptime: TimeInterval = -.infinity
        var reconnectArrangementRestoreCount: Int = 0
    }

    private let screenReader: any DisplayScreenReading
    private let serialReader: any DisplayHardwareSerialReading
    private let nicknameStore: MonitorNicknameStore
    private let spacingConfig: DisplaySpacingConfiguration
    private let reconfigurationDebounce: Duration

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let topologySubject = CurrentValueSubject<DisplayTopologyChange, Never>(
        DisplayTopologyChange(monitors: [], events: [])
    )

    public var topologyPublisher: AnyPublisher<DisplayTopologyChange, Never> {
        topologySubject.eraseToAnyPublisher()
    }

    public var excludedDisplayKeys: Set<String> {
        lock.withLock { $0.excludedDisplayKeys }
    }

    public var pinnedDisplayKeys: Set<String> {
        lock.withLock { $0.pinnedDisplayKeys }
    }

    public var restoreLayoutOnReconnect: Bool {
        lock.withLock { $0.restoreLayoutOnReconnect }
    }

    public var reconnectArrangementRestoreCount: Int {
        lock.withLock { $0.reconnectArrangementRestoreCount }
    }

    public func configureReconnectArrangementRestoration(
        modeController: (any DisplayModeControlling)?,
        savedArrangementsProvider: (@Sendable () -> [SavedDisplayArrangementRecord])?,
        restoreEnabled: Bool = true,
        cooldownSeconds: TimeInterval = 2.0
    ) {
        lock.withLock { state in
            state.reconnectModeController = modeController
            state.savedArrangementsProvider = savedArrangementsProvider
            state.restoreLayoutOnReconnect = restoreEnabled
            state.reconnectRestoreCooldownSeconds = max(0.0, cooldownSeconds)
        }
    }

    public func setRestoreLayoutOnReconnect(_ enabled: Bool) {
        lock.withLock { state in
            state.restoreLayoutOnReconnect = enabled
        }
    }

    public func setExcluded(_ excluded: Bool, forDisplayKey stableKey: String) {
        lock.withLock { state in
            if excluded {
                state.excludedDisplayKeys.insert(stableKey)
            } else {
                state.excludedDisplayKeys.remove(stableKey)
            }
        }
        Task { _ = await refresh() }
    }

    public func setPinned(_ pinned: Bool, forDisplayKey stableKey: String) {
        lock.withLock { state in
            if pinned {
                state.pinnedDisplayKeys.insert(stableKey)
            } else {
                state.pinnedDisplayKeys.remove(stableKey)
            }
        }
        Task { _ = await refresh() }
    }

    public func setExcludedAndPinnedKeys(excluded: Set<String>, pinned: Set<String>) {
        lock.withLock { state in
            state.excludedDisplayKeys = excluded
            state.pinnedDisplayKeys = pinned
        }
        Task { _ = await refresh() }
    }

    public init(
        screenReader: any DisplayScreenReading = LiveDisplayScreenReader(),
        serialReader: any DisplayHardwareSerialReading = LiveDisplayHardwareSerialReader(),
        nicknameStore: MonitorNicknameStore,
        spacingConfig: DisplaySpacingConfiguration,
        observeSystemEvents: Bool = true,
        reconfigurationDebounce: Duration = .milliseconds(50)
    ) {
        self.screenReader = screenReader
        self.serialReader = serialReader
        self.nicknameStore = nicknameStore
        self.spacingConfig = spacingConfig
        self.reconfigurationDebounce = reconfigurationDebounce

        if observeSystemEvents {
            installSystemObservers()
        }
    }

    deinit {
        let resources = lock.withLock { state -> (
            CallbackBoxPointer?,
            Bool,
            NotificationTokenBox?,
            Task<Void, Never>?,
            [AsyncStream<DisplayTopologyChange>.Continuation]
        ) in
            let ptr = state.callbackBoxPtr
            let registered = state.callbackRegistered
            let observer = state.screenObserver
            let task = state.coalesceTask
            let continuations = Array(state.continuations.values)
            state.callbackBoxPtr = nil
            state.callbackRegistered = false
            state.screenObserver = nil
            state.coalesceTask = nil
            state.continuations.removeAll()
            return (ptr, registered, observer, task, continuations)
        }

        resources.3?.cancel()
        if let ptr = resources.0 {
            if resources.1 {
                CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, ptr.rawValue)
            }
            Unmanaged<DisplayReconfigCallbackBox>.fromOpaque(ptr.rawValue).release()
        }
        if let observer = resources.2 {
            NotificationCenter.default.removeObserver(observer.token)
        }
        for continuation in resources.4 {
            continuation.finish()
        }
    }

    private func installSystemObservers() {
        let box = DisplayReconfigCallbackBox(manager: self)
        let unmanaged = Unmanaged.passRetained(box)
        let ptr = unmanaged.toOpaque()

        let registerErr = CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, ptr)
        if registerErr != .success {
            OpenStageLog.display.warning(
                "CGDisplayRegisterReconfigurationCallback failed with status \(registerErr.rawValue)"
            )
            unmanaged.release()
        } else {
            let boxedPtr = CallbackBoxPointer(rawValue: ptr)
            lock.withLock { state in
                state.callbackBoxPtr = boxedPtr
                state.callbackRegistered = true
            }
        }

        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleReconfigurationRefresh()
        }
        let boxedToken = NotificationTokenBox(token: token)
        lock.withLock { state in
            state.screenObserver = boxedToken
        }
    }

    fileprivate func scheduleReconfigurationRefresh() {
        let debounce = reconfigurationDebounce
        let previousTask = lock.withLock { state -> Task<Void, Never>? in
            let old = state.coalesceTask
            let task = Task { [weak self] in
                do {
                    try await Task.sleep(for: debounce)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                _ = await self?.refresh()
            }
            state.coalesceTask = task
            return old
        }
        previousTask?.cancel()
    }

    @discardableResult
    public func refresh() async -> DisplayTopologyChange {
        await acquireRefreshGate()
        defer { releaseRefreshGate() }
        let rawDisplays = await screenReader.readDisplays()
        return applyRawDisplays(rawDisplays, forceBroadcast: false)
    }

    /// Recomputes monitor snapshots using already-known geometry after nickname or spacing rule edits.
    @discardableResult
    public func notifyMetadataChanged() async -> DisplayTopologyChange {
        await acquireRefreshGate()
        defer { releaseRefreshGate() }
        let rawDisplays = await screenReader.readDisplays()
        return applyRawDisplays(rawDisplays, forceBroadcast: true)
    }

    private func acquireRefreshGate() async {
        await withCheckedContinuation { continuation in
            let enteredImmediately = lock.withLock { state -> Bool in
                if !state.isRefreshing {
                    state.isRefreshing = true
                    return true
                }
                state.refreshWaiters.append(continuation)
                return false
            }
            if enteredImmediately {
                continuation.resume()
            }
        }
    }

    private func releaseRefreshGate() {
        let nextWaiter: CheckedContinuation<Void, Never>? = lock.withLock { state in
            if !state.refreshWaiters.isEmpty {
                return state.refreshWaiters.removeFirst()
            }
            state.isRefreshing = false
            return nil
        }
        nextWaiter?.resume()
    }

    private func applyRawDisplays(_ rawDisplays: [RawDisplayInfo], forceBroadcast: Bool) -> DisplayTopologyChange {
        struct UnindexedEntry {
            let raw: RawDisplayInfo
            let fingerprint: DisplayFingerprint
            let nickname: String?
            let spacingRule: DisplaySpacingRule
            let safeArea: DisplaySafeArea
        }

        let unindexed: [UnindexedEntry] = rawDisplays.map { raw in
            let fingerprint = serialReader.readFingerprint(for: raw.displayID)
            let nickname = nicknameStore.nickname(for: fingerprint)
            let spacingRule = spacingConfig.effectiveRule(for: fingerprint)
            let safeArea = SafeAreaCalculator.compute(
                appKitFrame: raw.appKitFrame,
                appKitVisibleFrame: raw.appKitVisibleFrame,
                primaryDisplayHeight: raw.primaryDisplayHeight,
                spacing: spacingRule
            )
            return UnindexedEntry(
                raw: raw,
                fingerprint: fingerprint,
                nickname: nickname,
                spacingRule: spacingRule,
                safeArea: safeArea
            )
        }

        let sorted = unindexed.sorted { lhs, rhs in
            if lhs.raw.isMain != rhs.raw.isMain {
                return lhs.raw.isMain && !rhs.raw.isMain
            }
            if lhs.safeArea.cgFrame.minX != rhs.safeArea.cgFrame.minX {
                return lhs.safeArea.cgFrame.minX < rhs.safeArea.cgFrame.minX
            }
            if lhs.safeArea.cgFrame.minY != rhs.safeArea.cgFrame.minY {
                return lhs.safeArea.cgFrame.minY < rhs.safeArea.cgFrame.minY
            }
            return lhs.raw.displayID < rhs.raw.displayID
        }

        let nextMonitors: [MonitorSnapshot] = sorted.enumerated().map { offset, entry in
            MonitorSnapshot(
                displayID: entry.raw.displayID,
                fingerprint: entry.fingerprint,
                index: offset + 1,
                localizedName: entry.raw.localizedName,
                nickname: entry.nickname,
                frame: entry.safeArea.cgFrame,
                visibleFrame: entry.safeArea.cgVisibleFrame,
                safeAreaFrame: entry.safeArea.cgSafeArea,
                appKitFrame: entry.safeArea.appKitFrame,
                appKitVisibleFrame: entry.safeArea.appKitVisibleFrame,
                appKitSafeAreaFrame: entry.safeArea.appKitSafeArea,
                spacingRule: entry.spacingRule,
                backingScaleFactor: entry.raw.backingScaleFactor,
                isMain: entry.raw.isMain,
                isBuiltIn: entry.raw.isBuiltIn,
                mirroredMasterDisplayID: entry.raw.mirroredMasterDisplayID,
                isExcluded: lock.withLock { $0.excludedDisplayKeys.contains(entry.fingerprint.stableKey) },
                isPinned: lock.withLock { $0.pinnedDisplayKeys.contains(entry.fingerprint.stableKey) }
            )
        }

        let (change, continuations, shouldEmit, reconnectRestorePlan) = lock.withLock {
            state -> (
                DisplayTopologyChange,
                [AsyncStream<DisplayTopologyChange>.Continuation],
                Bool,
                (any DisplayModeControlling, [SavedDisplayArrangementRecord], [String: UInt32])?
            ) in
            let previousMonitors = state.monitors
            let events = Self.diff(previous: previousMonitors, current: nextMonitors)
            state.monitors = nextMonitors
            state.monitorsByID = Dictionary(uniqueKeysWithValues: nextMonitors.map { ($0.displayID, $0) })

            let change = DisplayTopologyChange(monitors: nextMonitors, events: events)
            let changed = !events.isEmpty || previousMonitors != nextMonitors || forceBroadcast

            var restorePlan: (any DisplayModeControlling, [SavedDisplayArrangementRecord], [String: UInt32])?
            let activeMonitors = nextMonitors.filter { !$0.isMirrored }
            let connectedSnapshots: [MonitorSnapshot] = events.compactMap { event in
                if case let .connected(snapshot) = event, !snapshot.isMirrored {
                    return snapshot
                }
                return nil
            }
            let nowUptime = ProcessInfo.processInfo.systemUptime
            if state.restoreLayoutOnReconnect,
               !previousMonitors.isEmpty,
               !connectedSnapshots.isEmpty,
               (nowUptime - state.lastReconnectRestoreUptime) >= state.reconnectRestoreCooldownSeconds,
               let controller = state.reconnectModeController,
               let saved = state.savedArrangementsProvider?(),
               !saved.isEmpty {
                let connectedByKey = Dictionary(
                    activeMonitors.map { ($0.stableKey, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let reconnectedKeys = Set(connectedSnapshots.map(\.stableKey))
                let matchingSaved = saved.filter { connectedByKey[$0.displayKey] != nil }
                let hasDriftedReconnect = matchingSaved.contains { record in
                    guard reconnectedKeys.contains(record.displayKey),
                          let live = connectedByKey[record.displayKey] else {
                        return false
                    }
                    let originDrifted = Int(live.frame.origin.x.rounded()) != record.originX
                        || Int(live.frame.origin.y.rounded()) != record.originY
                    let resolutionDrifted: Bool = {
                        guard let preferred = record.preferredResolution else { return false }
                        return Int(live.frame.width.rounded()) != preferred.logicalWidth
                            || Int(live.frame.height.rounded()) != preferred.logicalHeight
                            || (live.backingScaleFactor > 1.0) != preferred.isHiDPI
                    }()
                    return originDrifted || resolutionDrifted
                }
                if hasDriftedReconnect {
                    let displayIDByKey = Dictionary(
                        activeMonitors.map { ($0.stableKey, $0.displayID) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    state.lastReconnectRestoreUptime = nowUptime
                    restorePlan = (controller, matchingSaved, displayIDByKey)
                }
            }

            return (change, Array(state.continuations.values), changed, restorePlan)
        }

        if let (controller, arrangements, displayIDByKey) = reconnectRestorePlan {
            if controller.applyArrangement(arrangements, displayIDByKey: displayIDByKey) {
                lock.withLock { $0.reconnectArrangementRestoreCount += 1 }
                OpenStageLog.display.info("Restored saved monitor arrangement on reconnect (\(arrangements.count) display(s)).")
            }
        }

        if shouldEmit {
            topologySubject.send(change)
            for continuation in continuations {
                continuation.yield(change)
            }
        }
        return change
    }

    public func connectedMonitors() -> [MonitorSnapshot] {
        lock.withLock { $0.monitors }
    }

    public func monitor(for displayID: CGDirectDisplayID) -> MonitorSnapshot? {
        lock.withLock { $0.monitorsByID[displayID] }
    }

    public func monitor(for fingerprint: DisplayFingerprint) -> MonitorSnapshot? {
        let targetKey = fingerprint.stableKey
        return lock.withLock { state in
            state.monitors.first(where: { $0.stableKey == targetKey })
                ?? state.monitors.first(where: { $0.fingerprint.displayUUID == fingerprint.displayUUID })
        }
    }

    public func monitor(containingCGPoint point: CGPoint) -> MonitorSnapshot? {
        lock.withLock { state in
            let active = state.monitors.filter { !$0.isMirrored }
            let pool = active.isEmpty ? state.monitors : active
            return pool.first(where: { $0.frame.contains(point) })
        }
    }

    public func monitor(containingCGRect rect: CGRect) -> MonitorSnapshot? {
        lock.withLock { state in
            let active = state.monitors.filter { !$0.isMirrored }
            let pool = active.isEmpty ? state.monitors : active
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
            if let containingCenter = pool.first(where: { $0.frame.contains(center) }) {
                return containingCenter
            }
            return pool.first(where: { $0.isMain }) ?? pool.first
        }
    }

    public func monitorStrictlyIntersecting(_ rect: CGRect) -> MonitorSnapshot? {
        lock.withLock { state in
            let active = state.monitors.filter { !$0.isMirrored }
            let pool = active.isEmpty ? state.monitors : active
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

    public func safeArea(for displayID: CGDirectDisplayID) -> CGRect? {
        monitor(for: displayID)?.safeAreaFrame
    }

    public func subscribeTopologyChanges() -> AsyncStream<DisplayTopologyChange> {
        let id = UUID()
        return AsyncStream { continuation in
            let currentSnapshot = lock.withLock { state -> DisplayTopologyChange in
                state.continuations[id] = continuation
                return DisplayTopologyChange(monitors: state.monitors, events: [])
            }
            if !currentSnapshot.monitors.isEmpty {
                continuation.yield(currentSnapshot)
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id: id)
            }
        }
    }

    private func removeContinuation(id: UUID) {
        lock.withLock { _ = $0.continuations.removeValue(forKey: id) }
    }

    private static func diff(previous: [MonitorSnapshot], current: [MonitorSnapshot]) -> [DisplayTopologyEvent] {
        let prevByID = Dictionary(uniqueKeysWithValues: previous.map { ($0.displayID, $0) })
        let currByID = Dictionary(uniqueKeysWithValues: current.map { ($0.displayID, $0) })

        var events: [DisplayTopologyEvent] = []

        for prev in previous where currByID[prev.displayID] == nil {
            events.append(.disconnected(prev))
        }

        for curr in current {
            guard let prev = prevByID[curr.displayID] else {
                events.append(.connected(curr))
                continue
            }

            if prev.mirroredMasterDisplayID == nil, let masterID = curr.mirroredMasterDisplayID {
                events.append(.mirrored(displayID: curr.displayID, masterDisplayID: masterID))
            } else if prev.mirroredMasterDisplayID != nil, curr.mirroredMasterDisplayID == nil {
                events.append(.unmirrored(curr))
            } else if prev != curr {
                events.append(.reconfigured(curr))
            }
        }

        return events
    }
}
