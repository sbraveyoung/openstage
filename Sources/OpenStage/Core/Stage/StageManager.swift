import AppKit
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Observation
import os

private struct StageCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct ExposureProviderBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private struct NativeSpaceCoordinatorBox: @unchecked Sendable {
    let coordinator: any NativeSpaceCoordinating
}

final class StageManagerResources: @unchecked Sendable {
    private struct State: Sendable {
        var trackerCancellable: StageCancellableBox?
        var exposureObserverToken: UUID?
        var exposureProvider: ExposureProviderBox?
        var nativeSpaceObserverToken: UUID?
        var nativeSpaceCoordinator: NativeSpaceCoordinatorBox?
        var exposureObserverTask: Task<Void, Never>?
        var nativeSpaceObserverTask: Task<Void, Never>?
        var exposureResumeTask: Task<Void, Never>?
        var trackerEventTask: Task<Void, Never>?
        var postSwitchVerificationTask: Task<Void, Never>?
        var postSwitchRevealTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTrackerCancellable(_ cancellable: AnyCancellable?) {
        let wrapped = cancellable.map(StageCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> StageCancellableBox? in
            let prev = state.trackerCancellable
            state.trackerCancellable = wrapped
            return prev
        }
        old?.rawValue.cancel()
    }

    func setExposureSubscription(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let wrappedProvider = provider.map(ExposureProviderBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, ExposureProviderBox?) in
            let prev = (state.exposureObserverToken, state.exposureProvider)
            state.exposureObserverToken = token
            state.exposureProvider = wrappedProvider
            return prev
        }
        if let oldToken = old.0 {
            old.1?.provider.removeObserver(oldToken)
        }
    }

    func setNativeSpaceSubscription(token: UUID?, coordinator: (any NativeSpaceCoordinating)?) {
        let wrapped = coordinator.map(NativeSpaceCoordinatorBox.init(coordinator:))
        let old = lock.withLock { state -> (UUID?, NativeSpaceCoordinatorBox?) in
            let prev = (state.nativeSpaceObserverToken, state.nativeSpaceCoordinator)
            state.nativeSpaceObserverToken = token
            state.nativeSpaceCoordinator = wrapped
            return prev
        }
        if let oldToken = old.0 {
            old.1?.coordinator.removeTransitionStateObserver(oldToken)
        }
    }

    func setExposureObserverTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureObserverTask
            state.exposureObserverTask = task
            return prev
        }
        old?.cancel()
    }

    func setNativeSpaceObserverTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.nativeSpaceObserverTask
            state.nativeSpaceObserverTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureObserverTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureObserverTask }
    }

    func setExposureResumeTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureResumeTask
            state.exposureResumeTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureResumeTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureResumeTask }
    }

    func setTrackerEventTask(_ task: Task<Void, Never>?) {
        lock.withLock { state in
            state.trackerEventTask = task
        }
    }

    func currentTrackerEventTask() -> Task<Void, Never>? {
        lock.withLock { $0.trackerEventTask }
    }

    func setPostSwitchVerificationTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.postSwitchVerificationTask
            state.postSwitchVerificationTask = task
            return prev
        }
        old?.cancel()
    }

    func setPostSwitchRevealTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.postSwitchRevealTask
            state.postSwitchRevealTask = task
            return prev
        }
        old?.cancel()
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let current = state
            state = State()
            return current
        }
        snapshot.trackerCancellable?.rawValue.cancel()
        snapshot.exposureObserverTask?.cancel()
        snapshot.nativeSpaceObserverTask?.cancel()
        snapshot.exposureResumeTask?.cancel()
        snapshot.trackerEventTask?.cancel()
        snapshot.postSwitchVerificationTask?.cancel()
        snapshot.postSwitchRevealTask?.cancel()
        if let token = snapshot.exposureObserverToken {
            snapshot.exposureProvider?.provider.removeObserver(token)
        }
        if let token = snapshot.nativeSpaceObserverToken {
            snapshot.nativeSpaceCoordinator?.coordinator.removeTransitionStateObserver(token)
        }
    }
}

/// Completion payload handed to the transition curtain controller once `StageManager` finishes switching.
public struct StageSwitchCurtainCompletionContext: Sendable, Equatable {
    public let expectedVisibleWindowIDs: Set<WindowID>
    public let expectedHiddenOrParkedWindowIDs: Set<WindowID>
    public let hasInFlightReopen: Bool
    public let usedEdgePark: Bool
    public let dismissImmediately: Bool

    public init(
        expectedVisibleWindowIDs: Set<WindowID>,
        expectedHiddenOrParkedWindowIDs: Set<WindowID> = [],
        hasInFlightReopen: Bool,
        usedEdgePark: Bool,
        dismissImmediately: Bool
    ) {
        self.expectedVisibleWindowIDs = expectedVisibleWindowIDs
        self.expectedHiddenOrParkedWindowIDs = expectedHiddenOrParkedWindowIDs
        self.hasInFlightReopen = hasInFlightReopen
        self.usedEdgePark = usedEdgePark
        self.dismissImmediately = dismissImmediately
    }
}

/// Coordinates Stage lifecycle, serialized stage switching (`StageSwitchRequestArbiter`),
/// Red Line 3 SkyLight stashing + compositor freeze + crash recovery, Red Line 4 desktop
/// exposure / native fullscreen gating, focus/Z-order restoration, and `StageStore` sync.
@MainActor
@Observable
public final class StageManager {
    public private(set) var stages: [Stage] = []
    public private(set) var activeStageID: StageID?
    public private(set) var previousStageID: StageID?
    public private(set) var activeStageIDByDisplay: [String: StageID] = [:]
    public private(set) var previousStageIDByDisplay: [String: StageID] = [:]
    public private(set) var isSwitching: Bool = false
    /// Structured deferred stage switches preserving original `scope` (global vs per-display).
    @ObservationIgnored
    private var pendingGlobalDeferredRequest: StageSwitchRequest?
    @ObservationIgnored
    private var pendingDisplayDeferredRequests: [String: StageSwitchRequest] = [:]
    /// Compatibility summary exposing a currently pending deferred target Stage ID (global or per-display).
    public private(set) var pendingDeferredStageID: StageID?
    public private(set) var lastDegradationMode: StashMethod?
    public private(set) var lastDegradationReason: StashDegradationReason?
    public private(set) var isBootstrapped: Bool = false
    public private(set) var lastSwitchCompletedUptime: TimeInterval = 0
    /// Window IDs toggled as "Show in All Stages" so newly created Stages auto-include them (#22).
    public private(set) var showInAllStagesWindowIDs: Set<WindowID> = []
    /// PIDs detected repeatedly hiding themselves shortly after OpenStage unhides them (#7).
    public internal(set) var selfHidingSuppressedPIDs: Set<pid_t> = []
    /// When `true`, newly created windows routed to an inactive Stage trigger an automatic switch to that Stage.
    public var followOnRuleRoute: Bool = false
    /// When `true`, focused popups/activations from PIDs owned exclusively by inactive Stages are isolated back instead of polluting the active Stage.
    public var isolateInactiveAppFocusSteals: Bool = false
    /// Optional predicate returning `true` when the user recently clicked macOS system chrome
    /// (menu bar, status item, tray popup, or Dock), temporarily allowing activation of inactive-Stage apps.
    @ObservationIgnored
    public var hasRecentUserSystemChromeClickProvider: (@MainActor () -> Bool)?
    /// Grace window after `switchToStage` completes before passive tracker leak-recapture re-stashes an escaped inactive window.
    @ObservationIgnored
    public var inactiveLeakGuardGraceSeconds: TimeInterval = 0.25
    @ObservationIgnored
    public var isPIDHiddenByOpenStageOverride: ((pid_t) -> Bool)?
    /// Optional predicate consulted during Stage switch to decide whether a Stage's `lastKnownFrame` should be applied on switch-in (defaults to `stage.mode == .native`).
    @ObservationIgnored
    public var shouldRestoreFrameOnSwitch: ((Stage, WindowID) -> Bool)?
    /// Optional provider returning the preferred onscreen target frame (e.g. active Bento pane frame)
    /// when revealing corner-parked or pre-parked incoming Stage windows so they skip stale `lastKnownFrame`.
    @ObservationIgnored
    public var preferredRevealFrameProvider: (@MainActor (Stage, WindowID) -> CGRect?)?
    /// Invoked after Stage-switch reveal frames are written (or verified in-place) so the layout coordinator
    /// can synchronize `lastRequestedFrameByWindowID` / drift expectations and skip redundant retile writes.
    @ObservationIgnored
    public var onDidApplySwitchRevealFrames: (@MainActor ([WindowID: CGRect]) -> Void)?
    /// Optional provider returning inactive sibling tab window IDs currently hidden by TabStack so `switchToStage` skips raising them.
    @ObservationIgnored
    public var tabStackInactiveWindowIDsProvider: (@MainActor () -> Set<WindowID>)?
    /// Optional stage-scoped provider returning inactive sibling tab window IDs for a target stage before TabStack sync runs.
    @ObservationIgnored
    public var tabStackInactiveWindowIDsForStageProvider: (@MainActor (StageID) -> Set<WindowID>)?
    /// Optional callback invoked synchronously when already app-hidden inactive TabStack windows are handed off
    /// directly from stage stash into TabStack hidden tracking without waking their process during a Stage switch.
    @ObservationIgnored
    public var onHandOffHiddenInactiveTabs: (@MainActor (Set<WindowID>, Set<pid_t>) -> Void)?
    public var onHandOffHiddenInactiveTabFrames: (@MainActor ([WindowID: PersistedRect]) -> Void)?
    /// Optional test seam overriding `WindowServer` on-screen lookup inside `ensureWindowVisible`.
    @ObservationIgnored
    public var isWindowOnScreenInWindowServerOverride: (@MainActor (WindowID) -> Bool)?
    /// Optional test seam overriding `NSWorkspace.shared.openApplication` reopen rescue inside `ensureWindowVisible`.
    @ObservationIgnored
    public var openApplicationReopenOverride: (@MainActor (WindowID, pid_t) async -> Void)?
    /// Optional test seam overriding whether post-switch settle and reopen run asynchronously off the switch critical path.
    @ObservationIgnored
    internal var deferPostSwitchReopenToBackgroundOverride: Bool?
    /// Optional test seam overriding the post-switch sweep reopen cooldown (`nil` uses `postStashSweepReopenCooldownSeconds`).
    @ObservationIgnored
    internal var postStashSweepReopenCooldownOverride: TimeInterval?
    /// Injectable monotonic clock seam used for post-stash materialization TTL verification in tests.
    @ObservationIgnored
    public var uptimeProvider: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Optional provider returning the preferred active-tab window ID for a `.tabbedLayout` stage + display.
    @ObservationIgnored
    public var tabStackPreferredFocusWindowIDProvider: (@MainActor (StageID, String?) -> WindowID?)?
    /// Delay before running a post-switch leak & clamped-frame verification sweep (`nil` disables automatic switch-end scheduling).
    @ObservationIgnored
    public var postSwitchVerificationDelay: Duration? = (NSApp != nil ? .milliseconds(280) : nil)
    /// Optional callback invoked synchronously when a Stage switch is requested, allowing active animations/timers to cancel immediately.
    @ObservationIgnored
    public var onWillBeginSwitch: (@MainActor () -> Void)?
    /// Optional async hook invoked right before a real Stage switch mutates window visibility;
    /// returning `true` indicates a GPU snapshot curtain is covering participating displays so
    /// `StageManager` can skip `CGSDisableUpdate` compositor freezes.
    @ObservationIgnored
    public var onWillPrepareSwitchTransition: (@MainActor (StageID, StageSwitchScope) async -> Bool)?
    /// Optional completion hook invoked once a Stage switch finishes (or aborts via `defer`).
    @ObservationIgnored
    public var onDidCompleteSwitchTransition: (@MainActor (StageSwitchCurtainCompletionContext) -> Void)?
    /// Optional callback invoked synchronously inside the compositor freeze immediately before
    /// `stashWindows`/`restoreWindows` execute for an actual Stage transition (skipped for no-op
    /// `.alreadyActive` and `.deferred` switches), so outgoing tab overlays disappear in the same frame.
    @ObservationIgnored
    public var onWillCommitSwitchVisibility: (@MainActor () -> Void)?
    /// Optional callback invoked synchronously after a failed Stage switch finishes rolling back
    /// window visibility so previously hidden outgoing overlays can be restored.
    @ObservationIgnored
    public var onDidAbortSwitchVisibility: (@MainActor () -> Void)?
    /// Optional callback invoked synchronously right after `activeStageID` commits (before post-thaw
    /// async AX unhide/raise/focus settling) so cached incoming tab overlays swap in immediately.
    @ObservationIgnored
    public var onDidCommitSwitchState: (@MainActor (StageID) -> Void)?
    /// Optional callback invoked after a post-switch verification sweep rescues and confirms
    /// a delayed/reopened window back on screen so layout coordinators can refresh & resnap it.
    @ObservationIgnored
    public var onDidMaterializeRescuedStageWindow: (@MainActor (StageID, WindowID) -> Void)?
    /// Optional provider returning whether `pid` currently owns an elevated transient UI overlay
    /// (such as a screenshot crosshair/toolbar) so background re-isolation pauses until it closes.
    @ObservationIgnored
    public var pidHasActiveOverlayWindowProvider: (@Sendable (pid_t) -> Bool)?
    /// Optional provider returning `true` when any display or focused window is currently in native macOS fullscreen
    /// so background leak stashing never focuses a desktop Stage window and yanks macOS out of fullscreen Space.
    @ObservationIgnored
    public var isNativeFullscreenActiveProvider: (@MainActor () -> Bool)?
    /// Optional per-window concealment hook used during active transient overlay sessions (e.g. cross-stage WeChat screenshot)
    /// to conceal the inactive Stage's `layer == 0` main window without calling `NSRunningApplication.hide()`.
    @ObservationIgnored
    public var onConcealInactiveWindowDuringOverlaySession: (@MainActor (WindowID, pid_t) -> Void)?
    /// Optional hook to schedule deferred re-isolation once a transient overlay session finishes.
    @ObservationIgnored
    public var onScheduleDeferredOverlayReisolation: (@MainActor (pid_t) -> Void)?
    /// Short grace interval preserving overlay protection across multi-phase transitions (crosshair -> annotation toolbar).
    @ObservationIgnored
    public var overlayTransitionGraceSeconds: TimeInterval = 0.45
    /// Reference-counted protection for windows undergoing cross-display Stage transfer (ownership updated before AX frame + tracker refresh settle).
    @ObservationIgnored
    private var crossDisplayTransferDepthByWindowID: [WindowID: Int] = [:]
    @ObservationIgnored
    private var crossDisplayTransferGraceUntilByWindowID: [WindowID: TimeInterval] = [:]

    public func beginCrossDisplayTransferProtection(for windowIDs: Set<WindowID>) {
        for wid in windowIDs {
            crossDisplayTransferDepthByWindowID[wid, default: 0] += 1
        }
    }

    public func endCrossDisplayTransferProtection(
        for windowIDs: Set<WindowID>,
        settleGraceSeconds: TimeInterval = 0.35
    ) {
        let graceUntil = ProcessInfo.processInfo.systemUptime + max(0, settleGraceSeconds)
        for wid in windowIDs {
            guard let depth = crossDisplayTransferDepthByWindowID[wid] else { continue }
            if depth <= 1 {
                crossDisplayTransferDepthByWindowID.removeValue(forKey: wid)
                if settleGraceSeconds > 0 {
                    crossDisplayTransferGraceUntilByWindowID[wid] = graceUntil
                }
            } else {
                crossDisplayTransferDepthByWindowID[wid] = depth - 1
            }
        }
    }

    func isWindowProtectedByCrossDisplayTransfer(_ windowID: WindowID, nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if (crossDisplayTransferDepthByWindowID[windowID] ?? 0) > 0 {
            return true
        }
        if let until = crossDisplayTransferGraceUntilByWindowID[windowID] {
            if nowUptime < until {
                return true
            }
            crossDisplayTransferGraceUntilByWindowID.removeValue(forKey: windowID)
        }
        return false
    }

    struct PendingSwitchFrameRestoration {
        let stageID: StageID
        let expectedFrame: CGRect
        let switchSequence: UInt64
        let expiresAtUptime: TimeInterval
        var repairAttemptedCount: Int
    }

    private struct SwitchReopenCandidate {
        let windowID: WindowID
        let pid: pid_t
        let isPrimaryFocused: Bool
        let liveApp: NSRunningApplication?
    }

    private struct RecentClosedAppOrigin {
        let stageID: StageID
        let closedAtDate: Date
        var isBatchClose: Bool
    }

    private struct HistoricalAppOrigin {
        var stageID: StageID
        var lastPID: pid_t
        var updatedAt: Date
    }

    private struct RecentAutoAssignedProcessLaunch {
        let windowID: WindowID
        let pid: pid_t
        let bundleID: String
        let launchDate: Date
        let observedAt: Date
        var autoAssignedStageID: StageID?
        let previousHistoricalStageID: StageID?
        let previousHistoricalLastPID: pid_t
        let previousHistoricalUpdatedAt: Date?
    }

    private static let recentClosedRelaunchWindowSeconds: TimeInterval = 300.0
    private static let recentClosedFocusedRelaunchWindowSeconds: TimeInterval = 180.0
    private static let recentClosedBatchFocusedRelaunchWindowSeconds: TimeInterval = 60.0
    private static let recentClosedDiscoveryRetentionSeconds: TimeInterval = 86_400.0
    private static let recentClosedBatchClusterWindowSeconds: TimeInterval = 5.0
    private static let recentClosedPreCloseLaunchSlackSeconds: TimeInterval = 10.0
    private static let recentClosedMaxOriginCount = 256
    private static let historicalOriginRetentionSeconds: TimeInterval = 90.0 * 86_400.0
    private static let historicalOriginMaxCount = 512
    private static let unsolicitedBatchLaunchClusterWindowSeconds: TimeInterval = 15.0
    private static let unsolicitedChromeHostRelaunchWindowSeconds: TimeInterval = 35.0
    private static let unsolicitedPreStageSwitchSlackSeconds: TimeInterval = 1.5
    private static let unsolicitedDelayedDiscoveryMinAgeSeconds: TimeInterval = 2.0

    public func currentTime() -> Date {
        now()
    }

    public func consumeHistoricalRestoreFlag(for windowID: WindowID) -> Bool {
        historicalRestoredWindowIDs.remove(windowID) != nil
    }

    public func snapshotHistoricalStageOrigins() -> [PersistedHistoricalStageOrigin] {
        let currentDate = now()
        pruneExpiredHistoricalStageOrigins(relativeTo: currentDate)
        return historicalStageByBundleID
            .compactMap { bundleID, origin in
                guard stages.isEmpty || stages.contains(where: { $0.id == origin.stageID }) else {
                    return nil
                }
                return PersistedHistoricalStageOrigin(
                    bundleIdentifier: bundleID,
                    stageID: origin.stageID,
                    lastPID: origin.lastPID > 0 ? origin.lastPID : nil,
                    updatedAt: origin.updatedAt
                )
            }
            .sorted {
                if $0.bundleIdentifier != $1.bundleIdentifier {
                    return $0.bundleIdentifier < $1.bundleIdentifier
                }
                return $0.stageID.rawValue.uuidString < $1.stageID.rawValue.uuidString
            }
    }

    public func restorePersistedHistoricalStageOrigins(
        _ origins: [PersistedHistoricalStageOrigin],
        replaceExisting: Bool = false
    ) {
        if replaceExisting {
            historicalStageByBundleID.removeAll()
        }
        let currentDate = now()
        for entry in origins {
            guard let normalized = normalizedOriginBundleID(entry.bundleIdentifier) else { continue }
            let elapsed = max(0, currentDate.timeIntervalSince(entry.updatedAt))
            guard elapsed <= Self.historicalOriginRetentionSeconds else { continue }
            if !stages.isEmpty {
                guard stages.contains(where: { $0.id == entry.stageID }) else { continue }
            }
            if !replaceExisting,
               let existing = historicalStageByBundleID[normalized],
               existing.updatedAt > entry.updatedAt {
                continue
            }
            historicalStageByBundleID[normalized] = HistoricalAppOrigin(
                stageID: entry.stageID,
                lastPID: entry.lastPID ?? 0,
                updatedAt: entry.updatedAt
            )
        }
        pruneExpiredHistoricalStageOrigins(relativeTo: currentDate)
    }

    private func pruneExpiredHistoricalStageOrigins(relativeTo currentDate: Date) {
        historicalStageByBundleID = historicalStageByBundleID.filter { _, origin in
            let elapsed = max(0, currentDate.timeIntervalSince(origin.updatedAt))
            guard elapsed <= Self.historicalOriginRetentionSeconds else { return false }
            if !stages.isEmpty {
                return stages.contains(where: { $0.id == origin.stageID })
            }
            return true
        }
        if historicalStageByBundleID.count > Self.historicalOriginMaxCount {
            let overflow = historicalStageByBundleID.count - Self.historicalOriginMaxCount
            let oldestKeys = historicalStageByBundleID
                .sorted { $0.value.updatedAt < $1.value.updatedAt }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                historicalStageByBundleID.removeValue(forKey: key)
            }
        }
    }

    private func syncHistoricalStageAffinitiesFromStages(
        forBundleID targetBundleID: String? = nil,
        at timestamp: Date,
        overwriteExistingSameTarget: Bool
    ) {
        var stageIDsByBundle: [String: Set<StageID>] = [:]
        var latestPIDByBundle: [String: pid_t] = [:]
        var sharedBundles = Set<String>()

        for stage in stages {
            for wid in stage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                guard let bundleID = normalizedOriginBundleID(tracked?.bundleIdentifier ?? record?.bundleIdentifier) else {
                    continue
                }
                if let targetBundleID, bundleID != targetBundleID {
                    continue
                }
                if showInAllStagesWindowIDs.contains(wid)
                    || (tracked.map { policy.isWindowSharedAcrossStages($0) } ?? false) {
                    sharedBundles.insert(bundleID)
                    continue
                }
                stageIDsByBundle[bundleID, default: []].insert(stage.id)
                let pid = max(tracked?.pid ?? 0, record?.pid ?? 0)
                if pid > latestPIDByBundle[bundleID, default: 0] {
                    latestPIDByBundle[bundleID] = pid
                }
            }
        }

        for sharedBundle in sharedBundles {
            historicalStageByBundleID.removeValue(forKey: sharedBundle)
        }
        for (bundleID, owningStageIDs) in stageIDsByBundle where !sharedBundles.contains(bundleID) {
            if owningStageIDs.count == 1, let onlyStageID = owningStageIDs.first {
                let resolvedPID = latestPIDByBundle[bundleID] ?? 0
                if !overwriteExistingSameTarget,
                   let existing = historicalStageByBundleID[bundleID],
                   existing.stageID == onlyStageID,
                   (existing.lastPID == resolvedPID || resolvedPID == 0) {
                    continue
                }
                historicalStageByBundleID[bundleID] = HistoricalAppOrigin(
                    stageID: onlyStageID,
                    lastPID: resolvedPID > 0 ? resolvedPID : (historicalStageByBundleID[bundleID]?.lastPID ?? 0),
                    updatedAt: timestamp
                )
            } else {
                historicalStageByBundleID.removeValue(forKey: bundleID)
            }
        }
        pruneExpiredHistoricalStageOrigins(relativeTo: timestamp)
    }

    public func snapshotRecentClosedOrigins() -> [PersistedRecentClosedStageOrigin] {
        let currentDate = now()
        pruneExpiredRecentClosedOrigins(relativeTo: currentDate)
        return recentClosedStageByBundleID
            .compactMap { bundleID, origin in
                guard stages.isEmpty || stages.contains(where: { $0.id == origin.stageID }) else {
                    return nil
                }
                return PersistedRecentClosedStageOrigin(
                    bundleIdentifier: bundleID,
                    stageID: origin.stageID,
                    closedAt: origin.closedAtDate,
                    isBatchClose: origin.isBatchClose
                )
            }
            .sorted {
                if $0.bundleIdentifier != $1.bundleIdentifier {
                    return $0.bundleIdentifier < $1.bundleIdentifier
                }
                return $0.stageID.rawValue.uuidString < $1.stageID.rawValue.uuidString
            }
    }

    public func restorePersistedRecentClosedOrigins(
        _ origins: [PersistedRecentClosedStageOrigin],
        replaceExisting: Bool = false
    ) {
        if replaceExisting {
            recentClosedStageByBundleID.removeAll()
        }
        let currentDate = now()
        for entry in origins {
            guard let normalized = normalizedOriginBundleID(entry.bundleIdentifier) else { continue }
            let elapsed = max(0, currentDate.timeIntervalSince(entry.closedAt))
            guard elapsed <= Self.recentClosedDiscoveryRetentionSeconds else { continue }
            if !stages.isEmpty {
                guard stages.contains(where: { $0.id == entry.stageID }) else { continue }
                let stillOwnedAnywhere = stages.contains { stage in
                    stage.windows.contains { wid in
                        normalizedOriginBundleID(stage.windowRecords[wid]?.bundleIdentifier) == normalized
                    }
                }
                guard !stillOwnedAnywhere else { continue }
            }
            if let existing = recentClosedStageByBundleID[normalized], existing.closedAtDate > entry.closedAt {
                continue
            }
            recentClosedStageByBundleID[normalized] = RecentClosedAppOrigin(
                stageID: entry.stageID,
                closedAtDate: entry.closedAt,
                isBatchClose: entry.isBatchClose
            )
        }
        pruneExpiredRecentClosedOrigins(relativeTo: currentDate)
    }

    private func pruneExpiredRecentClosedOrigins(relativeTo currentDate: Date) {
        recentClosedStageByBundleID = recentClosedStageByBundleID.filter { _, origin in
            let elapsed = max(0, currentDate.timeIntervalSince(origin.closedAtDate))
            guard elapsed <= Self.recentClosedDiscoveryRetentionSeconds else { return false }
            if !stages.isEmpty {
                return stages.contains(where: { $0.id == origin.stageID })
            }
            return true
        }
        if recentClosedStageByBundleID.count > Self.recentClosedMaxOriginCount {
            let overflow = recentClosedStageByBundleID.count - Self.recentClosedMaxOriginCount
            let oldestKeys = recentClosedStageByBundleID
                .sorted { $0.value.closedAtDate < $1.value.closedAtDate }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                recentClosedStageByBundleID.removeValue(forKey: key)
            }
        }
    }

    @ObservationIgnored
    var lastOpenStageUnhideUptimeByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    var lastObservedOverlayUptimeByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    var overlaySessionGraceUntilByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    var recentUserInitiatedOpenExpiryByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    var lastSwitchCompletedUptimeByStageID: [StageID: TimeInterval] = [:]
    @ObservationIgnored
    var recentlyHiddenUptimeByPID: [pid_t: TimeInterval] = [:]
    @ObservationIgnored
    private var recentClosedStageByBundleID: [String: RecentClosedAppOrigin] = [:]
    @ObservationIgnored
    private var historicalStageByBundleID: [String: HistoricalAppOrigin] = [:]
    @ObservationIgnored
    private var stageLastSwitchedInAtByStageID: [StageID: Date] = [:]
    @ObservationIgnored
    private var recentAutoAssignedLaunches: [RecentAutoAssignedProcessLaunch] = []
    @ObservationIgnored
    private var historicalRestoredWindowIDs: Set<WindowID> = []
    @ObservationIgnored
    public var sleepWakeGate: (any SleepWakeGating)?
    @ObservationIgnored
    public var runningProcessLaunchInfoProvider: (@MainActor () -> [(pid: pid_t, bundleIdentifier: String?, launchDate: Date?)])?
    @ObservationIgnored
    var switchRequestSequence: UInt64 = 0
    @ObservationIgnored
    var consecutiveSelfHideCountByPID: [pid_t: Int] = [:]
    @ObservationIgnored
    var isReStashingLeakedWindows: Bool = false
    @ObservationIgnored
    public var isSystemPoweringOff: Bool = false
    @ObservationIgnored
    public var stageSwitchGuard: (@MainActor (StageID, StageSwitchReason) -> Bool)?
    @ObservationIgnored
    public var onStageSwitchBlockedByGuard: (@MainActor (StageID, StageSwitchReason) -> Void)?
    @ObservationIgnored
    private var isBypassingStageSwitchGuard: Bool = false
    @ObservationIgnored
    private var curfewStashedWindowIDs: [WindowID] = []
    @ObservationIgnored
    var pendingSwitchFrameRestorationByWindowID: [WindowID: PendingSwitchFrameRestoration] = [:]

    public func hasPendingSwitchFrameRestoration(for windowID: WindowID) -> Bool {
        activePendingSwitchFrameRestoration(for: windowID) != nil
    }

    func activePendingSwitchFrameRestoration(for windowID: WindowID) -> PendingSwitchFrameRestoration? {
        guard let pending = pendingSwitchFrameRestorationByWindowID[windowID] else {
            return nil
        }
        if ProcessInfo.processInfo.systemUptime > pending.expiresAtUptime {
            pendingSwitchFrameRestorationByWindowID.removeValue(forKey: windowID)
            return nil
        }
        return pending
    }

    @ObservationIgnored
    public let stageStore: any StageStoring
    @ObservationIgnored
    public let windowStash: any WindowSpaceStashing
    @ObservationIgnored
    public let spaceBridge: WindowSpaceBridge
    @ObservationIgnored
    public let nativeSpaceCoordinator: any NativeSpaceCoordinating
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let windowAccessibility: any WindowFrameApplying
    @ObservationIgnored
    public let policy: any StageWindowPolicyProviding
    @ObservationIgnored
    let stashJournal: WindowStashJournal?
    @ObservationIgnored
    private let arbiter = StageSwitchRequestArbiter()
    @ObservationIgnored
    private let now: @Sendable () -> Date
    @ObservationIgnored
    let resources = StageManagerResources()
    @ObservationIgnored
    var stagesNeedingDeferredRestore: Set<StageID> = []
    @ObservationIgnored
    var deferredRestoreDisplaysByStage: [StageID: Set<String>] = [:]
    private struct DetachedWindowOrigin {
        let stageIDs: [StageID]
        let showInAllStages: Bool
        let pid: pid_t
        let detachedAtUptime: TimeInterval
    }

    static let maxPostStashReopenAttempts = 4
    static let postStashRestoreTTLSeconds: TimeInterval = 30.0
    static let postStashSweepReopenCooldownSeconds: TimeInterval = 0.45

    struct PendingPostStashMaterialization {
        var pid: pid_t
        var stageID: StageID?
        var stashedAtUptime: TimeInterval
        var restoreStartedAtUptime: TimeInterval?
        var lastReopenAttemptUptime: TimeInterval
        var reopenAttemptCount: Int
    }

    @ObservationIgnored
    var inFlightPostSwitchReopenSequence: UInt64?

    var isPostSwitchReopenInFlightForCurrentSwitch: Bool {
        inFlightPostSwitchReopenSequence == switchRequestSequence
    }

    var effectivePostStashSweepReopenCooldownSeconds: TimeInterval {
        postStashSweepReopenCooldownOverride ?? Self.postStashSweepReopenCooldownSeconds
    }

    @ObservationIgnored
    private var fullscreenDetachedOriginStageByWindowID: [WindowID: (stageIDs: [StageID], showInAllStages: Bool)] = [:]
    @ObservationIgnored
    private var detachedWindowOriginByID: [WindowID: DetachedWindowOrigin] = [:]
    @ObservationIgnored
    var pendingPostStashMaterializationByWindowID: [WindowID: PendingPostStashMaterialization] = [:]
    @ObservationIgnored
    private var liveSubmittedSwitchRequestsByScope: [StageSwitchScope: [(id: UUID, targetID: StageID)]] = [:]
    @ObservationIgnored
    private var appRoutingBypassByBundleID: [String: (stageID: StageID, expiresAt: Date)] = [:]
    @ObservationIgnored
    private var activeSwitchCount: Int = 0
    @ObservationIgnored
    private let eventsSubject = PassthroughSubject<StageManagerEvent, Never>()
    @ObservationIgnored
    private let switchSubject = PassthroughSubject<StageSwitchSummary, Never>()

    public var eventsPublisher: AnyPublisher<StageManagerEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    public var switchPublisher: AnyPublisher<StageSwitchSummary, Never> {
        switchSubject.eraseToAnyPublisher()
    }

    public var activeStage: Stage? {
        guard let activeStageID else { return nil }
        return stages.first { $0.id == activeStageID }
    }

    /// Returns whether `pid` was hidden/stashed by an OpenStage switch within `windowSeconds`.
    public func wasPIDRecentlyHiddenBySwitch(_ pid: pid_t, within windowSeconds: TimeInterval = 1.0) -> Bool {
        guard pid > 0, let ts = recentlyHiddenUptimeByPID[pid] else { return false }
        return (ProcessInfo.processInfo.systemUptime - ts) <= windowSeconds
    }

    public func activeStageID(forDisplayKey displayKey: String) -> StageID? {
        activeStageIDByDisplay[displayKey] ?? activeStageID
    }

    public func activeStage(forDisplayKey displayKey: String) -> Stage? {
        guard let id = activeStageID(forDisplayKey: displayKey) else { return nil }
        return stage(for: id)
    }

    public func isStageVisibleOnAnyDisplay(_ stageID: StageID) -> Bool {
        if activeStageID == stageID {
            return true
        }
        let activeKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        if activeKeys.isEmpty {
            return activeStageIDByDisplay.values.contains(stageID)
        }
        return activeStageIDByDisplay.contains { key, sid in
            activeKeys.contains(key) && sid == stageID
        }
    }

    public func isWindowStashedOrHidden(_ windowID: WindowID) -> Bool {
        if windowTracker.window(for: windowID)?.isHiddenByApp == true {
            return true
        }
        if let entries = try? stashJournal?.pendingRescueEntries(),
           entries.contains(where: { $0.windowID == windowID && $0.stashMethod != .privateSpace }) {
            return true
        }
        let concreteStash = windowStash as? WindowSpaceStash
        if let liveVisibilityController = concreteStash?.visibilityContextUpdater as? LiveWindowVisibilityController,
           liveVisibilityController.isWindowHiddenParkedOrMinimized(windowID) {
            return true
        }
        if let tracked = windowTracker.window(for: windowID),
           let parker = concreteStash?.frameParker as? LiveWindowFrameParker {
            let bounds = topologyProvider.connectedMonitors().map(\.frame)
            if !bounds.isEmpty && parker.isWindowCornerParked(windowID: windowID, frame: tracked.frame, in: bounds) {
                return true
            }
        }
        return false
    }

    public func isWindowCurrentlyVisibleInStage(_ windowID: WindowID, stageID: StageID) -> Bool {
        guard let targetStage = stage(for: stageID), targetStage.windows.contains(windowID) else {
            return false
        }
        let tracked = windowTracker.window(for: windowID)
        let record = targetStage.windowRecords[windowID]
        if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: targetStage) {
            return activeStageID(forDisplayKey: displayKey) == stageID
        }
        return isStageVisibleOnAnyDisplay(stageID)
    }

    public func recommendedWindowFocusSwitchScope(
        forWindowID windowID: WindowID,
        inStageID stageID: StageID
    ) -> StageSwitchScope {
        let nonPinnedMonitors = activeNonMirroredMonitors().filter { !$0.isPinned }
        guard nonPinnedMonitors.count > 1 else {
            return .global
        }
        let activeStageSet = Set(nonPinnedMonitors.compactMap { activeStageID(forDisplayKey: $0.stableKey) })
        guard activeStageSet.count > 1,
              let targetStage = stage(for: stageID) else {
            return .global
        }
        let tracked = windowTracker.window(for: windowID)
        let record = targetStage.windowRecords[windowID]
        if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: targetStage),
           nonPinnedMonitors.contains(where: { $0.stableKey == displayKey }) {
            return .display(displayKey)
        }
        return .global
    }

    public init(
        stageStore: any StageStoring,
        windowStash: any WindowSpaceStashing,
        spaceBridge: WindowSpaceBridge,
        nativeSpaceCoordinator: any NativeSpaceCoordinating,
        desktopExposure: any DesktopExposureProviding,
        topologyProvider: any DisplayTopologyProviding,
        windowTracker: any WindowTrackingProviding,
        windowAccessibility: any WindowFrameApplying,
        policy: any StageWindowPolicyProviding = DefaultStageWindowPolicy(),
        stashJournal: WindowStashJournal? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.stageStore = stageStore
        self.windowStash = windowStash
        self.spaceBridge = spaceBridge
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.desktopExposure = desktopExposure
        self.topologyProvider = topologyProvider
        self.windowTracker = windowTracker
        self.windowAccessibility = windowAccessibility
        self.policy = policy
        self.stashJournal = stashJournal ?? (windowStash as? WindowSpaceStash)?.journal
        self.now = now
    }

    deinit {
        resources.cleanup()
    }

    // MARK: - Bootstrap & Shutdown

    /// Restores active Stage mappings per display (and optional global fallback) during launch recovery.
    public func restoreActiveStagesByDisplay(
        _ displayMap: [String: StageID],
        fallbackGlobalActiveID: StageID?
    ) {
        let validIDs = Set(stages.map(\.id))
        for (displayKey, stageID) in displayMap where validIDs.contains(stageID) {
            activeStageIDByDisplay[displayKey] = stageID
        }
        if let fallbackGlobalActiveID, validIDs.contains(fallbackGlobalActiveID) {
            activeStageID = fallbackGlobalActiveID
            try? stageStore.setActiveStage(id: fallbackGlobalActiveID, previousID: previousStageID)
        }
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func bootstrap(clearStaleWindowMembershipsForReboot: Bool = false) async throws {
        let loadResult = try stageStore.load()
        var loadedStages = loadResult.materializedSnapshot.stages
            .sorted { $0.orderIndex < $1.orderIndex }
            .map(Stage.init(from:))

        if loadedStages.isEmpty {
            let defaultRecord = try stageStore.createStage(
                id: StageID(),
                name: "Stage 1",
                mode: .native,
                primaryDisplayKey: primaryDisplayStableKey(),
                isPinned: false
            )
            try stageStore.setActiveStage(id: defaultRecord.id, previousID: nil)
            loadedStages = [Stage(from: defaultRecord)]
            activeStageID = defaultRecord.id
            previousStageID = nil
        } else {
            let candidateActive = loadResult.materializedSnapshot.activeStageID
            let resolvedActive: StageID
            if let candidateActive, loadedStages.contains(where: { $0.id == candidateActive }) {
                resolvedActive = candidateActive
            } else {
                resolvedActive = loadedStages[0].id
                try stageStore.setActiveStage(id: resolvedActive, previousID: nil)
            }
            activeStageID = resolvedActive

            if let prev = loadResult.materializedSnapshot.previousStageID,
               prev != resolvedActive,
               loadedStages.contains(where: { $0.id == prev }) {
                previousStageID = prev
            } else {
                previousStageID = nil
            }
        }

        stages = loadedStages
        showInAllStagesWindowIDs = Set(loadResult.materializedSnapshot.showInAllStagesWindowIDs)
        fullscreenDetachedOriginStageByWindowID = Dictionary(
            uniqueKeysWithValues: loadResult.materializedSnapshot.fullscreenDetachedOriginsByWindowID.compactMap { rawKey, origin -> (WindowID, (stageIDs: [StageID], showInAllStages: Bool))? in
                guard let rawID = UInt32(rawKey) else { return nil }
                return (WindowID(rawID), (stageIDs: origin.stageIDs, showInAllStages: origin.showInAllStages))
            }
        )
        if clearStaleWindowMembershipsForReboot {
            let timestamp = now()
            var clearedCount = 0
            for idx in stages.indices {
                let staleIDs = stages[idx].windows
                guard !staleIDs.isEmpty else { continue }
                let sid = stages[idx].id
                for wid in staleIDs {
                    if stages[idx].removeWindow(wid, timestamp: timestamp) {
                        try? stageStore.removeWindow(windowID: wid, fromStageID: sid)
                        clearedCount += 1
                    }
                }
                stages[idx].focusedWindowID = nil
                stages[idx].focusedWindowByDisplay.removeAll()
                stages[idx].zOrderWindowIDs.removeAll()
                try? stageStore.updateFocusAndZOrder(
                    stageID: sid,
                    focusedWindowID: nil,
                    zOrderWindowIDs: []
                )
            }
            showInAllStagesWindowIDs.removeAll()
            if clearedCount > 0 {
                OpenStageLog.stage.info("Cleared \(clearedCount) pre-reboot WindowID membership(s) prior to launch remapping.")
            }
        }
        if let activeID = activeStageID {
            for monitor in activeNonMirroredMonitors() {
                activeStageIDByDisplay[monitor.stableKey] = activeID
            }
        }
        lastDegradationMode = windowStash.activeDegradationMode
        lastDegradationReason = windowStash.lastDegradationReason

        installSubscriptions()
        _ = try? pruneUnmanageablePersistedWindows()
        let bootstrapNow = now()
        pruneExpiredRecentClosedOrigins(relativeTo: bootstrapNow)
        pruneExpiredHistoricalStageOrigins(relativeTo: bootstrapNow)
        recentClosedStageByBundleID = recentClosedStageByBundleID.filter { bundleID, _ in
            !stages.contains { stage in
                stage.windows.contains { wid in
                    normalizedOriginBundleID(stage.windowRecords[wid]?.bundleIdentifier) == bundleID
                }
            }
        }
        if !clearStaleWindowMembershipsForReboot {
            seedInactiveStashedVisibilityEntries()
            try recoverPendingStashedWindowsForActiveStage()
        }
        try reconcileTrackedWindows(windowTracker.windows, focusedWindowID: windowTracker.focusedWindowID)
        syncHistoricalStageAffinitiesFromStages(at: bootstrapNow, overwriteExistingSameTarget: false)

        isBootstrapped = true
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func shutdownCleanly() {
        resources.cleanup()
        if let concreteStash = windowStash as? WindowSpaceStash {
            concreteStash.shutdownCleanly()
        } else {
            let targetSpace = spaceBridge.activeUserSpaceID(
                forDisplayUUID: resolveDisplayUUID(for: nil, fallbackDisplayKey: activeStage?.primaryDisplayKey)
            )
            _ = try? windowStash.restoreAllStashedWindows(fallbackTargetSpaceID: targetSpace)
        }
    }

    /// Stops subscriptions cleanly without restoring stashed windows (used for `.keepCurrentLayout` quit behavior).
    public func suspendWithoutRestoring(restorePreParkedFrames: Bool = true) {
        resources.cleanup()
        if let concreteStash = windowStash as? WindowSpaceStash {
            concreteStash.suspendWithoutRestoring(restorePreParkedFrames: restorePreParkedFrames)
        }
    }

    /// Reassigns `tracked` explicitly into `targetStageID`, removing it from any other Stage first.
    public func reassignWindow(_ tracked: TrackedWindow, toStageID targetStageID: StageID) throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        let timestamp = now()
        let record = Stage.identityRecord(from: tracked)
        for idx in stages.indices where idx != targetIdx && stages[idx].windows.contains(tracked.windowID) {
            if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: stages[idx].id)
                try stageStore.updateFocusAndZOrder(
                    stageID: stages[idx].id,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
            }
        }
        stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
        detachedWindowOriginByID.removeValue(forKey: tracked.windowID)
        if let bid = normalizedOriginBundleID(record.bundleIdentifier) {
            recentClosedStageByBundleID.removeValue(forKey: bid)
        }
        if let pending = pendingSwitchFrameRestorationByWindowID[tracked.windowID],
           pending.stageID != targetStageID {
            pendingSwitchFrameRestorationByWindowID.removeValue(forKey: tracked.windowID)
        }
        try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: nil)
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )
        syncHistoricalStageAffinitiesFromStages(
            forBundleID: normalizedOriginBundleID(record.bundleIdentifier),
            at: timestamp,
            overwriteExistingSameTarget: true
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Re-stashes live windows belonging to inactive Stages after launch/relaunch so they do not
    /// remain stacked on the desktop alongside the active Stage.
    @discardableResult
    public func enforceInactiveStageIsolationAfterLaunch() -> Int {
        guard isBootstrapped, !stages.isEmpty else { return 0 }

        var activeIDs = Set<StageID>()
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        for displayStageID in activeStageIDByDisplay.values {
            activeIDs.insert(displayStageID)
        }

        let connectedMonitors = topologyProvider.connectedMonitors()
        let monitorBounds = connectedMonitors.map(\.frame)
        let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
        let wsSnapshot: [WindowID: WindowServerSnapshotEntry] = (NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true))
            ? Self.captureWindowServerSnapshot()
            : [:]
        let alreadyStashedIDs = Set(((try? stashJournal?.pendingRescueEntries()) ?? []).map(\.windowID))
        let activeVisibleSet = activeVisibleWindowIDsAcrossDisplays()

        var inactiveStashRequests: [StashWindowRequest] = []
        for stage in stages {
            for wid in stage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: stage)
                if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: connectedMonitors) {
                    continue
                }
                if let tracked, policy.isWindowSharedAcrossStages(tracked) {
                    continue
                }

                let resolvedDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage)
                let activeOnWindowDisplay = resolvedDisplayKey.flatMap { activeStageIDByDisplay[$0] } ?? activeStageID
                guard stage.id != activeOnWindowDisplay else {
                    continue
                }
                let isAlreadyStashed = alreadyStashedIDs.contains(wid)
                let isLeakedDespiteJournal: Bool = {
                    guard let wsEntry = wsSnapshot[wid],
                          wsEntry.isOnscreen,
                          wsEntry.alpha >= 0.05,
                          wsEntry.frame.width >= 80,
                          wsEntry.frame.height >= 60 else {
                        return false
                    }
                    if let parker, !monitorBounds.isEmpty, parker.isFrameCornerParked(wsEntry.frame, in: monitorBounds) {
                        return false
                    }
                    return monitorBounds.isEmpty || monitorBounds.contains(where: { $0.intersects(wsEntry.frame) })
                }()
                guard !activeVisibleSet.contains(wid),
                      (!isAlreadyStashed || isLeakedDespiteJournal),
                      (tracked != nil || isLeakedDespiteJournal),
                      isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                    continue
                }
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: resolvedDisplayKey ?? identity.displayKey ?? stage.primaryDisplayKey
                )
                let resolvedPID = identity.pid > 0 ? identity.pid : (wsSnapshot[wid]?.pid ?? 0)
                let safeOriginalFrame = nonParkedPersistedFrame(record?.lastKnownFrame)
                    ?? nonParkedPersistedFrame(tracked.map { PersistedRect($0.frame) })
                    ?? wsSnapshot[wid].flatMap { nonParkedPersistedFrame(PersistedRect($0.frame)) }
                    ?? record?.lastKnownFrame
                    ?? tracked.map { PersistedRect($0.frame) }
                    ?? wsSnapshot[wid].map { PersistedRect($0.frame) }
                    ?? identity.lastKnownFrame
                inactiveStashRequests.append(
                    StashWindowRequest(
                        windowID: wid,
                        pid: resolvedPID,
                        bundleIdentifier: identity.bundleIdentifier,
                        stageID: stage.id,
                        displayUUID: displayUUID,
                        originalFrame: safeOriginalFrame
                    )
                )
            }
        }

        guard !inactiveStashRequests.isEmpty else { return 0 }
        let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: inactiveStashRequests)
        syncVisibilityContext(incomingWindowIDs: activeVisibleSet)
        do {
            let result = try windowStash.stashWindows(inactiveStashRequests)
            recordPostStashMaterializations(from: result.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
            lastDegradationMode = result.methodUsed
            lastDegradationReason = result.degradationReason
            return result.records.count
        } catch {
            OpenStageLog.stage.error("Failed to re-stash inactive Stage windows after launch: \(error.localizedDescription)")
            return 0
        }
    }

    // MARK: - Stage Queries & Switching

    public func stage(for id: StageID) -> Stage? {
        stages.first { $0.id == id }
    }

    public func stagesContaining(windowID: WindowID) -> [Stage] {
        stages.filter { $0.windows.contains(windowID) }
    }

    public func updateWindowFrameRecord(
        _ windowID: WindowID,
        inStageID stageID: StageID,
        frame: PersistedRect,
        displayKey: String? = nil
    ) {
        pendingSwitchFrameRestorationByWindowID.removeValue(forKey: windowID)
        guard let idx = stages.firstIndex(where: { $0.id == stageID }),
              var record = stages[idx].windowRecords[windowID] else {
            return
        }
        record.lastKnownFrame = frame
        if let displayKey {
            record.displayKey = displayKey
        }
        stages[idx].windowRecords[windowID] = record
        try? stageStore.updateWindowFrame(
            windowID: windowID,
            inStageID: stageID,
            frame: frame,
            displayKey: record.displayKey
        )
        if !isStageVisibleOnAnyDisplay(stageID) {
            let displayUUID = resolveDisplayUUID(for: nil, fallbackDisplayKey: record.displayKey ?? stages[idx].primaryDisplayKey)
            try? stashJournal?.updateOriginalFrameIfStashed(
                windowID: windowID,
                stageID: stageID,
                originalFrame: frame,
                displayUUID: displayUUID
            )
        }
    }

    public func recordFocusedWindow(
        _ windowID: WindowID,
        inStageID stageID: StageID,
        displayKey: String?
    ) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }),
              stages[idx].windows.contains(windowID) else {
            return
        }
        if let displayKey, !displayKey.isEmpty {
            for (existingKey, existingFocusedID) in stages[idx].focusedWindowByDisplay
            where existingFocusedID == windowID && existingKey != displayKey {
                stages[idx].focusedWindowByDisplay.removeValue(forKey: existingKey)
            }
        }
        stages[idx].recordFocus(windowID, displayKey: displayKey, timestamp: now())
        try? stageStore.updateFocusAndZOrder(
            stageID: stageID,
            focusedWindowID: stages[idx].focusedWindowID,
            zOrderWindowIDs: stages[idx].zOrderWindowIDs
        )
    }

    public func isWindowShownInAllStages(_ windowID: WindowID) -> Bool {
        showInAllStagesWindowIDs.contains(windowID)
    }

    public func stageSharingIneligibility(for windowID: WindowID) -> WindowStageSharingIneligibility? {
        let tracked = windowTracker.window(for: windowID)
        let cached = stagesContaining(windowID: windowID).first?.windowRecords[windowID]
        guard tracked != nil || cached != nil else {
            return .unsupportedWindow
        }
        if tracked?.isFullscreen == true || cached?.isNativeFullScreen == true || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID) {
            return .unsupportedWindow
        }
        let bundleID = tracked?.bundleIdentifier ?? cached?.bundleIdentifier
        if policy.isStageExcluded(bundleIdentifier: bundleID) {
            return .stageExcludedApp
        }
        let monitors = topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = monitors.first(where: { $0.displayID == displayID }),
           matched.isPinned {
            return .pinnedDisplay
        }
        if let displayKey = tracked?.displayStableKey ?? cached?.displayKey,
           let matched = monitors.first(where: { $0.stableKey == displayKey }),
           matched.isPinned {
            return .pinnedDisplay
        }
        return nil
    }

    public func stageContaining(windowID: WindowID) -> Stage? {
        if let tracked = windowTracker.window(for: windowID),
           let displayKey = tracked.displayStableKey,
           let displayActiveID = activeStageIDByDisplay[displayKey],
           let stage = stage(for: displayActiveID),
           stage.windows.contains(windowID) {
            return stage
        }
        if let active = activeStage, active.windows.contains(windowID) {
            return active
        }
        return stages.first { $0.windows.contains(windowID) }
    }

    @discardableResult
    public func switchToStage(
        _ targetID: StageID,
        reason: StageSwitchReason = .userAction
    ) async throws -> StageSwitchResult {
        try await switchToStage(targetID, scope: .global, reason: reason)
    }

    @discardableResult
    public func switchToStage(
        _ targetID: StageID,
        scope: StageSwitchScope,
        reason: StageSwitchReason = .userAction
    ) async throws -> StageSwitchResult {
        guard stages.contains(where: { $0.id == targetID }) else {
            throw StageManagerError.stageNotFound(targetID)
        }
        if let stageSwitchGuard, !isBypassingStageSwitchGuard, !stageSwitchGuard(targetID, reason) {
            onStageSwitchBlockedByGuard?(targetID, reason)
            return .cancelled
        }

        let request = StageSwitchRequest(
            targetStageID: targetID,
            scope: scope,
            reason: reason,
            requestedAt: now()
        )
        let hasAnyLiveSubmission = liveSubmittedSwitchRequestsByScope.values.contains { !$0.isEmpty }
        let isAlreadySatisfiedIdle = !hasAnyLiveSubmission
            && !isSwitching
            && isTargetAlreadySatisfiedWithoutDeferredRestore(targetID, scope: scope)
        if isAlreadySatisfiedIdle {
            if stagesNeedingDeferredRestore.isEmpty && deferredRestoreDisplaysByStage.isEmpty {
                clearDeferredRequest(for: scope)
            }
            if hasUnmaterializedPostStashWindows(forStageID: targetID, scope: scope) {
                resources.setPostSwitchRevealTask(nil)
                inFlightPostSwitchReopenSequence = nil
                await rescueUnmaterializedActiveStageWindows(forStageID: targetID, scope: scope)
            }
            return .alreadyActive(targetID)
        }
        let isDuplicateSameScopeTarget = (liveSubmittedSwitchRequestsByScope[scope]?.last?.targetID == targetID)
            && liveSubmittedSwitchRequestsByScope.allSatisfy { existingScope, entries in
                existingScope == scope || entries.allSatisfy { $0.targetID == targetID }
            }
        liveSubmittedSwitchRequestsByScope[scope, default: []].append((id: request.id, targetID: targetID))
        defer {
            if var entries = liveSubmittedSwitchRequestsByScope[scope] {
                entries.removeAll { $0.id == request.id }
                if entries.isEmpty {
                    liveSubmittedSwitchRequestsByScope.removeValue(forKey: scope)
                } else {
                    liveSubmittedSwitchRequestsByScope[scope] = entries
                }
            }
        }
        if !isDuplicateSameScopeTarget {
            switchRequestSequence &+= 1
            inFlightPostSwitchReopenSequence = nil
            onWillBeginSwitch?()
        }

        return try await arbiter.submit(request) { [weak self] queuedRequest in
            guard let self else { return .cancelled }
            return try await self.executeSerializedSwitch(queuedRequest)
        }
    }

    @discardableResult
    public func switchToNextStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard !stages.isEmpty else {
            throw StageManagerError.stageNotFound(StageID())
        }
        guard let currentID = activeStageID,
              let idx = stages.firstIndex(where: { $0.id == currentID }) else {
            return try await switchToStage(stages[0].id, reason: reason)
        }
        let nextIndex = (idx + 1) % stages.count
        return try await switchToStage(stages[nextIndex].id, reason: reason)
    }

    @discardableResult
    public func switchToPreviousStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard !stages.isEmpty else {
            throw StageManagerError.stageNotFound(StageID())
        }
        guard let currentID = activeStageID,
              let idx = stages.firstIndex(where: { $0.id == currentID }) else {
            return try await switchToStage(stages[0].id, reason: reason)
        }
        let prevIndex = (idx - 1 + stages.count) % stages.count
        return try await switchToStage(stages[prevIndex].id, reason: reason)
    }

    @discardableResult
    public func switchToLastStage(reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        if let previousStageID, stages.contains(where: { $0.id == previousStageID }) {
            return try await switchToStage(previousStageID, reason: reason)
        }
        if let current = activeStageID {
            return .alreadyActive(current)
        }
        guard let first = stages.first else {
            throw StageManagerError.stageNotFound(StageID())
        }
        return try await switchToStage(first.id, reason: reason)
    }

    @discardableResult
    public func switchToStage(atIndex index: Int, reason: StageSwitchReason = .shortcut) async throws -> StageSwitchResult {
        guard stages.indices.contains(index) else {
            throw StageManagerError.stageNotFound(StageID())
        }
        return try await switchToStage(stages[index].id, reason: reason)
    }

    /// Switches to a designated Rest Stage from an enforced curfew without triggering `stageSwitchGuard`.
    @discardableResult
    public func switchToStageBypassingGuard(
        _ targetID: StageID,
        reason: StageSwitchReason = .continuity
    ) async throws -> StageSwitchResult {
        let previous = isBypassingStageSwitchGuard
        isBypassingStageSwitchGuard = true
        defer { isBypassingStageSwitchGuard = previous }
        return try await switchToStage(targetID, scope: .global, reason: reason)
    }

    /// Stashes windows belonging to the currently active Stage when curfew starts with no fallback Rest Stage.
    public func stashActiveStageForCurfew() async {
        guard let activeID = activeStageID,
              let stage = stages.first(where: { $0.id == activeID }),
              !stage.windows.isEmpty else {
            return
        }
        let targetWindowIDs = stage.windows.filter { wid in
            guard let tracked = windowTracker.window(for: wid) else { return true }
            return !tracked.isMinimized && !tracked.isHiddenByApp
        }
        guard !targetWindowIDs.isEmpty else { return }
        let requests = targetWindowIDs.compactMap { wid -> StashWindowRequest? in
            let tracked = windowTracker.window(for: wid)
            let record = stage.windowRecords[wid]
            let pid = tracked?.pid ?? record?.pid ?? 0
            guard pid > 0 else { return nil }
            let frame = tracked.map {
                PersistedRect(
                    x: Double($0.frame.origin.x),
                    y: Double($0.frame.origin.y),
                    width: Double($0.frame.size.width),
                    height: Double($0.frame.size.height)
                )
            }
            return StashWindowRequest(
                windowID: wid,
                pid: pid,
                bundleIdentifier: tracked?.bundleIdentifier ?? record?.bundleIdentifier,
                stageID: activeID,
                displayUUID: resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage),
                originalFrame: frame
            )
        }
        guard !requests.isEmpty else { return }
        if let result = try? windowStash.stashWindows(requests) {
            curfewStashedWindowIDs = Array(Set(curfewStashedWindowIDs + result.records.map { $0.windowID }))
        }
    }

    /// Restores any windows stashed when a curfew activated without a fallback Rest Stage.
    public func restoreCurfewStashedWindows() {
        guard !curfewStashedWindowIDs.isEmpty else { return }
        let ids = curfewStashedWindowIDs
        curfewStashedWindowIDs.removeAll()
        _ = try? windowStash.restoreWindows(ids, fallbackTargetSpaceID: nil)
    }

    public func waitForPendingExposureResume() async {
        await resources.currentExposureObserverTask()?.value
        await resources.currentExposureResumeTask()?.value
    }

    public func waitForPendingTrackerEvents() async {
        await resources.currentTrackerEventTask()?.value
    }

    public func reconcileTrackedWindowsNow() {
        try? reconcileTrackedWindows(
            windowTracker.windows,
            focusedWindowID: windowTracker.focusedWindowID
        )
    }

    internal func hasPendingSwitch(for scope: StageSwitchScope = .global) async -> Bool {
        await arbiter.hasPendingRequest(for: scope)
    }

    // MARK: - Stage CRUD

    @discardableResult
    public func createStage(
        name: String,
        mode: DefaultWindowMode = .native,
        primaryDisplayKey: String? = nil,
        isPinned: Bool = false,
        switchToNewStage: Bool = false
    ) async throws -> Stage {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageManagerError.invalidStageName
        }

        let resolvedDisplayKey = primaryDisplayKey ?? primaryDisplayStableKey()
        let record = try stageStore.createStage(
            id: StageID(),
            name: trimmed,
            mode: mode,
            primaryDisplayKey: resolvedDisplayKey,
            isPinned: isPinned
        )
        var created = Stage(from: record)
        let timestamp = now()
        for wid in showInAllStagesWindowIDs where !created.windows.contains(wid) {
            let tracked = windowTracker.window(for: wid)
            let existingRecord = stageContaining(windowID: wid)?.windowRecords[wid]
            let sharedRecord = buildIdentityRecord(windowID: wid, tracked: tracked, cached: existingRecord, stage: created)
            created.upsertWindow(wid, record: sharedRecord, timestamp: timestamp)
            try? stageStore.shareWindow(sharedRecord, toStageID: created.id, zIndex: nil)
        }
        stages.append(created)

        if activeStageID == nil {
            activeStageID = created.id
            for monitor in activeNonMirroredMonitors() {
                activeStageIDByDisplay[monitor.stableKey] = created.id
            }
            try stageStore.setActiveStage(id: created.id, previousID: nil)
        }

        eventsSubject.send(.stagesUpdated(stages))

        if switchToNewStage && activeStageID != created.id {
            _ = try await switchToStage(created.id, reason: .userAction)
        }

        return stage(for: created.id) ?? created
    }

    public func renameStage(id: StageID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageManagerError.invalidStageName
        }
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }

        try stageStore.renameStage(id: id, name: trimmed)
        stages[idx].name = trimmed
        stages[idx].updatedAt = now()
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func setStageMode(id: StageID, mode: DefaultWindowMode) throws {
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }

        try stageStore.setStageMode(id: id, mode: mode)
        stages[idx].mode = mode
        stages[idx].updatedAt = now()
        eventsSubject.send(.stageModeChanged(stageID: id, mode: mode))
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func reorderStages(_ orderedIDs: [StageID]) throws {
        let existingIDs = stages.map(\.id)
        guard orderedIDs.count == existingIDs.count,
              Set(orderedIDs) == Set(existingIDs) else {
            throw StageStoreError.invalidStageOrder
        }

        try stageStore.reorderStages(orderedIDs)
        var byID = Dictionary(uniqueKeysWithValues: stages.map { ($0.id, $0) })
        var reordered: [Stage] = []
        reordered.reserveCapacity(orderedIDs.count)
        for (index, id) in orderedIDs.enumerated() {
            if var item = byID.removeValue(forKey: id) {
                item.orderIndex = index
                reordered.append(item)
            }
        }
        stages = reordered
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func deleteStage(id: StageID, moveWindowsTo destinationStageID: StageID? = nil) async throws {
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }
        guard stages.count > 1 else {
            throw StageManagerError.cannotDeleteLastStage
        }

        let resolvedDestinationID: StageID
        if let destinationStageID {
            guard destinationStageID != id,
                  stages.contains(where: { $0.id == destinationStageID }) else {
                throw StageManagerError.invalidDestinationStage(destinationStageID)
            }
            resolvedDestinationID = destinationStageID
        } else {
            resolvedDestinationID = stages.first(where: { $0.id != id })!.id
        }

        let orderedWindowsToMove = stages[idx].restorationZOrderBackToFront(forActiveDisplayKey: nil).ordered
        let sourceFocusedID = stages[idx].focusedWindowID
        let deletingGlobalActiveStage = (activeStageID == id)
        let activeMonitorKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        let allDisplayKeysShowingDeleted = activeStageIDByDisplay
            .filter { $0.value == id }
            .map(\.key)
            .sorted()
        let affectedDisplayKeys = allDisplayKeysShowingDeleted.filter {
            activeMonitorKeys.isEmpty || activeMonitorKeys.contains($0)
        }
        let isVisibleOnAnyDisplay = deletingGlobalActiveStage || !affectedDisplayKeys.isEmpty
        let hasOtherDisplayWithDistinctStage = activeStageIDByDisplay.contains { key, sid in
            (activeMonitorKeys.isEmpty || activeMonitorKeys.contains(key))
                && sid != id
                && sid != resolvedDestinationID
        }

        let deleteTimestamp = now()
        var removedSharedWindowIDs: [WindowID] = []
        for wid in orderedWindowsToMove {
            let otherContainingCount = stages.filter { $0.id != id && $0.windows.contains(wid) }.count
            if otherContainingCount > 0 {
                if stages[idx].removeWindow(wid, timestamp: deleteTimestamp) {
                    removedSharedWindowIDs.append(wid)
                    try stageStore.removeWindow(windowID: wid, fromStageID: id)
                    try stageStore.updateFocusAndZOrder(
                        stageID: id,
                        focusedWindowID: stages[idx].focusedWindowID,
                        zOrderWindowIDs: stages[idx].zOrderWindowIDs
                    )
                }
            } else {
                try await moveWindow(
                    wid,
                    toStageID: resolvedDestinationID,
                    atZIndex: nil,
                    performVisibilityTransition: !isVisibleOnAnyDisplay
                )
            }
        }

        if isVisibleOnAnyDisplay,
           let destIdx = stages.firstIndex(where: { $0.id == resolvedDestinationID }),
           stages[destIdx].focusedWindowID == nil,
           let sourceFocusedID,
           stages[destIdx].windows.contains(sourceFocusedID) {
            let focusDisplayKey = stages[destIdx].windowRecords[sourceFocusedID]?.displayKey
                ?? primaryDisplayStableKey()
            stages[destIdx].recordFocus(sourceFocusedID, displayKey: focusDisplayKey, timestamp: now())
            try stageStore.updateFocusAndZOrder(
                stageID: resolvedDestinationID,
                focusedWindowID: stages[destIdx].focusedWindowID,
                zOrderWindowIDs: stages[destIdx].zOrderWindowIDs
            )
        }

        if deletingGlobalActiveStage {
            // Adopt destination as active and mark it for deferred restore BEFORE deleting `id`
            // or suspending on `switchToStage`, so any superseding switch sees `resolvedDestinationID`
            // as the true outgoing owner of the transferred visible windows.
            try stageStore.setActiveStage(id: resolvedDestinationID, previousID: nil)
        }

        try stageStore.deleteStage(id: id)

        let shouldUseGlobalRestoreSwitch = deletingGlobalActiveStage && !hasOtherDisplayWithDistinctStage
        if deletingGlobalActiveStage {
            activeStageID = resolvedDestinationID
            previousStageID = nil
        }
        if shouldUseGlobalRestoreSwitch {
            stagesNeedingDeferredRestore.insert(resolvedDestinationID)
        } else if !affectedDisplayKeys.isEmpty {
            deferredRestoreDisplaysByStage[resolvedDestinationID, default: []].formUnion(affectedDisplayKeys)
        }

        stages.removeAll { $0.id == id }
        for index in stages.indices {
            stages[index].orderIndex = index
        }
        if previousStageID == id {
            previousStageID = nil
        }
        for displayKey in allDisplayKeysShowingDeleted {
            activeStageIDByDisplay[displayKey] = resolvedDestinationID
        }
        for (displayKey, sid) in previousStageIDByDisplay where sid == id {
            previousStageIDByDisplay.removeValue(forKey: displayKey)
        }
        clearDeferredRequests(forStageID: id)
        stagesNeedingDeferredRestore.remove(id)
        deferredRestoreDisplaysByStage.removeValue(forKey: id)
        recentClosedStageByBundleID = recentClosedStageByBundleID.filter { $0.value.stageID != id }
        historicalStageByBundleID = historicalStageByBundleID.filter { $0.value.stageID != id }
        stageLastSwitchedInAtByStageID.removeValue(forKey: id)
        recentAutoAssignedLaunches.removeAll { $0.autoAssignedStageID == id || $0.previousHistoricalStageID == id }
        pruneDeletedStageFromDetachedOrigins(id)

        eventsSubject.send(.stagesUpdated(stages))
        for wid in removedSharedWindowIDs {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: wid,
                removedFromStageIDs: [id],
                addedToStageIDs: []
            ))
        }

        if shouldUseGlobalRestoreSwitch {
            _ = try await switchToStage(resolvedDestinationID, reason: .userAction)
        } else if !affectedDisplayKeys.isEmpty {
            for displayKey in affectedDisplayKeys {
                _ = try await switchToStage(
                    resolvedDestinationID,
                    scope: .display(displayKey),
                    reason: .userAction
                )
            }
        }
    }

    // MARK: - Window Membership & Moves

    @discardableResult
    public func assignWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws -> Stage {
        try await moveWindow(windowID, toStageID: targetStageID, atZIndex: zIndex)
        guard let target = stage(for: targetStageID) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        return target
    }

    public func moveWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws {
        try await moveWindow(
            windowID,
            toStageID: targetStageID,
            atZIndex: zIndex,
            performVisibilityTransition: true
        )
    }

    /// Shares `windowID` into `targetStageID` while preserving all existing Stage memberships (#22).
    public func shareWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int? = nil
    ) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        let tracked = windowTracker.window(for: windowID)
        let existingStage = stageContaining(windowID: windowID)
        guard tracked != nil || existingStage != nil else {
            throw StageManagerError.windowNotManaged(windowID)
        }
        if let ineligibility = stageSharingIneligibility(for: windowID) {
            throw StageManagerError.windowIneligibleForSharing(windowID, ineligibility)
        }

        let wasVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let timestamp = now()
        let existingInTarget = stages[targetIdx].windowRecords[windowID]
        let baseRecord = existingInTarget
            ?? tracked.map(Stage.identityRecord(from:))
            ?? existingStage?.windowRecords[windowID]
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages[targetIdx].primaryDisplayKey
            )

        let didAdd = !stages[targetIdx].windows.contains(windowID)
        if didAdd {
            stages[targetIdx].upsertWindow(windowID, record: baseRecord, atZIndex: zIndex, timestamp: timestamp)
        } else if let zIndex {
            stages[targetIdx].upsertWindow(windowID, record: baseRecord, atZIndex: zIndex, timestamp: timestamp)
        }
        try stageStore.shareWindow(baseRecord, toStageID: targetStageID, zIndex: zIndex)

        let targetDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: baseRecord, stage: stages[targetIdx])
        let targetIsVisible = targetDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == targetStageID }
            ?? (targetStageID == activeStageID)
        if targetIsVisible {
            stages[targetIdx].recordFocus(
                windowID,
                displayKey: targetDisplayKey ?? baseRecord.displayKey ?? primaryDisplayStableKey(),
                timestamp: timestamp
            )
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )

        let willBeVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        if isEligibleForVisibilityTransition(tracked: tracked, record: baseRecord) {
            try await applyShareMembershipVisibilityTransition(
                windowID: windowID,
                tracked: tracked,
                record: baseRecord,
                wasVisible: wasVisible,
                willBeVisible: willBeVisible,
                fallbackStage: stages[targetIdx]
            )
        }

        if didAdd {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: windowID,
                removedFromStageIDs: [],
                addedToStageIDs: [targetStageID]
            ))
        }
        syncHistoricalStageAffinitiesFromStages(
            forBundleID: normalizedOriginBundleID(baseRecord.bundleIdentifier),
            at: timestamp,
            overwriteExistingSameTarget: true
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Replaces `windowID`'s full multi-stage membership and `showInAllStages` flag (#22).
    public func setWindowStages(
        _ windowID: WindowID,
        stageIDs: [StageID],
        showInAllStages: Bool
    ) async throws {
        let tracked = windowTracker.window(for: windowID)
        let existingStage = stageContaining(windowID: windowID)
        guard tracked != nil || existingStage != nil else {
            throw StageManagerError.windowNotManaged(windowID)
        }

        let knownStageIDs = Set(stages.map(\.id))
        for sid in stageIDs where !knownStageIDs.contains(sid) {
            throw StageManagerError.stageNotFound(sid)
        }

        var deduplicatedStageIDs: [StageID] = []
        var seen = Set<StageID>()
        for sid in stageIDs where seen.insert(sid).inserted {
            deduplicatedStageIDs.append(sid)
        }

        let resolvedTargetIDs = showInAllStages ? stages.map(\.id) : deduplicatedStageIDs
        guard !resolvedTargetIDs.isEmpty else {
            throw StageManagerError.cannotRemoveWindowFromOnlyStage(windowID)
        }
        if showInAllStages || resolvedTargetIDs.count > 1,
           let ineligibility = stageSharingIneligibility(for: windowID) {
            throw StageManagerError.windowIneligibleForSharing(windowID, ineligibility)
        }

        let wasVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let timestamp = now()
        let baseRecord = tracked.map(Stage.identityRecord(from:))
            ?? existingStage?.windowRecords[windowID]
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages.first(where: { $0.id == resolvedTargetIDs[0] })?.primaryDisplayKey
            )

        let targetSet = Set(resolvedTargetIDs)
        var touchedStageIndices: [Int] = []
        var addedStageIDs: [StageID] = []
        var removedStageIDs: [StageID] = []
        for idx in stages.indices {
            if targetSet.contains(stages[idx].id) {
                if !stages[idx].windows.contains(windowID) {
                    stages[idx].upsertWindow(windowID, record: baseRecord, timestamp: timestamp)
                    touchedStageIndices.append(idx)
                    addedStageIDs.append(stages[idx].id)
                }
            } else {
                if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                    touchedStageIndices.append(idx)
                    removedStageIDs.append(stages[idx].id)
                }
            }
        }

        if showInAllStages {
            showInAllStagesWindowIDs.insert(windowID)
        } else {
            showInAllStagesWindowIDs.remove(windowID)
        }

        try stageStore.setWindowStages(baseRecord, stageIDs: resolvedTargetIDs, showInAllStages: showInAllStages)
        detachedWindowOriginByID.removeValue(forKey: windowID)
        if let pending = pendingSwitchFrameRestorationByWindowID[windowID],
           !targetSet.contains(pending.stageID) {
            pendingSwitchFrameRestorationByWindowID.removeValue(forKey: windowID)
        }
        for idx in touchedStageIndices {
            try stageStore.updateFocusAndZOrder(
                stageID: stages[idx].id,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }

        let willBeVisible = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        let destinationStage = stages.first(where: { targetSet.contains($0.id) })
        if isEligibleForVisibilityTransition(tracked: tracked, record: baseRecord) {
            try await applyShareMembershipVisibilityTransition(
                windowID: windowID,
                tracked: tracked,
                record: baseRecord,
                wasVisible: wasVisible,
                willBeVisible: willBeVisible,
                fallbackStage: destinationStage ?? existingStage
            )
        }

        if !removedStageIDs.isEmpty || !addedStageIDs.isEmpty {
            eventsSubject.send(.windowStageAssignmentsChanged(
                windowID: windowID,
                removedFromStageIDs: removedStageIDs,
                addedToStageIDs: addedStageIDs
            ))
        }
        syncHistoricalStageAffinitiesFromStages(
            forBundleID: normalizedOriginBundleID(baseRecord.bundleIdentifier),
            at: timestamp,
            overwriteExistingSameTarget: true
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    /// Removes `windowID` from `stageID` when it belongs to at least two Stages without closing the OS window (#22).
    public func removeWindow(_ windowID: WindowID, fromStageID stageID: StageID) async throws {
        guard stages.contains(where: { $0.id == stageID }) else {
            throw StageManagerError.stageNotFound(stageID)
        }
        let containing = stagesContaining(windowID: windowID)
        guard containing.contains(where: { $0.id == stageID }) else {
            return
        }
        guard containing.count >= 2 else {
            throw StageManagerError.cannotRemoveWindowFromOnlyStage(windowID)
        }
        let remainingIDs = containing.map(\.id).filter { $0 != stageID }
        try await setWindowStages(windowID, stageIDs: remainingIDs, showInAllStages: false)
    }

    private func applyShareMembershipVisibilityTransition(
        windowID: WindowID,
        tracked: TrackedWindow?,
        record: WindowIdentityRecord,
        wasVisible: Bool,
        willBeVisible: Bool,
        fallbackStage: Stage?
    ) async throws {
        if wasVisible && !willBeVisible {
            guard !isWindowOnPinnedDisplay(tracked: tracked, record: record) else {
                syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
                return
            }
            let displayUUID = resolveDisplayUUID(
                for: tracked,
                fallbackDisplayKey: record.displayKey ?? fallbackStage?.primaryDisplayKey
            )
            let stashReq = StashWindowRequest(
                windowID: windowID,
                pid: record.pid,
                bundleIdentifier: record.bundleIdentifier,
                stageID: activeStageID ?? fallbackStage?.id,
                displayUUID: displayUUID,
                originalFrame: safeStashOriginalFrame(tracked: tracked, fallback: record.lastKnownFrame)
            )
            let freezeAcquired = spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }
            let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: [stashReq])
            syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
            let result = try windowStash.stashWindows([stashReq])
            recordPostStashMaterializations(from: result.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
            lastDegradationMode = result.methodUsed
            lastDegradationReason = result.degradationReason
        } else if !wasVisible && willBeVisible {
            let resolvedDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: fallbackStage)
            let displayActiveStage = resolvedDisplayKey
                .flatMap { activeStageIDByDisplay[$0] }
                .flatMap { stage(for: $0) }
            let activeDestStage = displayActiveStage ?? activeStage ?? fallbackStage
            let displayUUID = resolveDisplayUUID(
                for: tracked,
                fallbackDisplayKey: record.displayKey ?? activeDestStage?.primaryDisplayKey
            )
            let targetSpace = spaceBridge.activeUserSpaceID(forDisplayUUID: displayUUID)
            let freezeAcquired = spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }
            var visibleWindows = activeVisibleWindowIDsAcrossDisplays()
            visibleWindows.insert(windowID)
            syncVisibilityContext(incomingWindowIDs: visibleWindows)
            _ = try windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpace)
            if let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker,
               let savedFrame = activeDestStage?.windowRecords[windowID]?.lastKnownFrame?.cgRect,
               let liveFrame = windowTracker.window(for: windowID)?.frame ?? LiveWindowFrameParker.liveWindowServerFrameLookup(windowID) {
                let monitorBounds = topologyProvider.connectedMonitors().map(\.frame)
                if isFrameParkedOrClamped(liveFrame, savedFrame: savedFrame, parker: parker, monitorBounds: monitorBounds),
                   !parker.isFrameCornerParked(savedFrame, in: monitorBounds.isEmpty ? nil : monitorBounds) {
                    _ = try? await windowAccessibility.applyFrame(savedFrame, to: windowID, animated: false)
                }
            }
            try? await windowAccessibility.raiseWindow(windowID)
            try? await windowAccessibility.focusWindow(windowID)
            handleDirectWindowRestorePostStashMaterialization(windowID)
        } else {
            syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDsAcrossDisplays())
        }
    }

    public func moveWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int?,
        performVisibilityTransition: Bool
    ) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }

        let preferredSourceStage = stageContaining(windowID: windowID)
        let sourceIdx = preferredSourceStage.flatMap { source in stages.firstIndex(where: { $0.id == source.id }) }
        let sourceStageID = sourceIdx.map { stages[$0].id }
        let timestamp = now()

        let tracked = windowTracker.window(for: windowID)
        let existingRecord = sourceIdx.flatMap { stages[$0].windowRecords[windowID] }
        let record = tracked.map(Stage.identityRecord(from:))
            ?? existingRecord
            ?? WindowIdentityRecord(
                windowID: windowID,
                pid: 0,
                bundleIdentifier: "",
                displayKey: stages[targetIdx].primaryDisplayKey
            )

        let wasVisibleBeforeMove = activeVisibleWindowIDsAcrossDisplays().contains(windowID)
        showInAllStagesWindowIDs.remove(windowID)

        let otherStageCount = stages.filter { $0.id != targetStageID && $0.windows.contains(windowID) }.count
        if sourceStageID == targetStageID && otherStageCount == 0 {
            stages[targetIdx].upsertWindow(windowID, record: record, atZIndex: zIndex, timestamp: timestamp)
            try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: zIndex)
            try stageStore.updateFocusAndZOrder(
                stageID: targetStageID,
                focusedWindowID: stages[targetIdx].focusedWindowID,
                zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
            )
            syncHistoricalStageAffinitiesFromStages(
                forBundleID: normalizedOriginBundleID(record.bundleIdentifier),
                at: timestamp,
                overwriteExistingSameTarget: true
            )
            eventsSubject.send(.stagesUpdated(stages))
            return
        }

        for idx in stages.indices where stages[idx].id != targetStageID {
            let sid = stages[idx].id
            if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                try stageStore.removeWindow(windowID: windowID, fromStageID: sid)
                // Keep StageStore focusedWindowID aligned with back-to-front `.last` convention.
                try stageStore.updateFocusAndZOrder(
                    stageID: sid,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
            }
        }

        stages[targetIdx].upsertWindow(windowID, record: record, atZIndex: zIndex, timestamp: timestamp)
        detachedWindowOriginByID.removeValue(forKey: windowID)
        if let bid = normalizedOriginBundleID(record.bundleIdentifier) {
            recentClosedStageByBundleID.removeValue(forKey: bid)
        }
        if let pending = pendingSwitchFrameRestorationByWindowID[windowID],
           pending.stageID != targetStageID {
            pendingSwitchFrameRestorationByWindowID.removeValue(forKey: windowID)
        }
        try stageStore.assignWindow(record, toStageID: targetStageID, zIndex: zIndex)

        let sourceDisplayKey = sourceIdx.flatMap {
            resolvedWindowDisplayKey(tracked: tracked, record: existingRecord ?? record, stage: stages[$0])
        }
        let targetDisplayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stages[targetIdx])
        let sourceIsVisible: Bool = wasVisibleBeforeMove || (sourceStageID.map { sid in
            sourceDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == sid }
                ?? (sid == activeStageID)
        } ?? false)
        let targetIsVisible: Bool = targetDisplayKey.flatMap { activeStageID(forDisplayKey: $0) }.map { $0 == targetStageID }
            ?? (targetStageID == activeStageID)

        if targetIsVisible {
            stages[targetIdx].recordFocus(
                windowID,
                displayKey: targetDisplayKey ?? record.displayKey ?? primaryDisplayStableKey(),
                timestamp: timestamp
            )
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )

        // Visibility transition when moving across active <-> inactive boundary on the window's display.
        let eligible = isEligibleForVisibilityTransition(tracked: tracked, record: record)
            && !isWindowOnPinnedDisplay(tracked: tracked, record: record)
        if eligible && performVisibilityTransition {
            if sourceIsVisible && !targetIsVisible {
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: sourceDisplayKey ?? record.displayKey ?? sourceIdx.flatMap { stages[$0].primaryDisplayKey }
                )
                let stashReq = StashWindowRequest(
                    windowID: windowID,
                    pid: record.pid,
                    bundleIdentifier: record.bundleIdentifier,
                    stageID: targetStageID,
                    displayUUID: displayUUID,
                    originalFrame: safeStashOriginalFrame(tracked: tracked, fallback: record.lastKnownFrame)
                )
                let freezeAcquired = spaceBridge.freezeCompositor()
                defer {
                    if freezeAcquired {
                        _ = spaceBridge.thawCompositor()
                    }
                }
                let visibleWindows = activeVisibleWindowIDsAcrossDisplays()
                let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: [stashReq])
                syncVisibilityContext(incomingWindowIDs: visibleWindows)
                let result = try windowStash.stashWindows([stashReq])
                recordPostStashMaterializations(from: result.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
                lastDegradationMode = result.methodUsed
                lastDegradationReason = result.degradationReason
                if record.pid > 0 {
                    let stashUptime = ProcessInfo.processInfo.systemUptime
                    recentlyHiddenUptimeByPID[record.pid] = stashUptime
                    lastOpenStageUnhideUptimeByPID.removeValue(forKey: record.pid)
                    recentlyHiddenUptimeByPID = recentlyHiddenUptimeByPID.filter { (stashUptime - $0.value) <= 5.0 }
                }
            } else if !sourceIsVisible && targetIsVisible {
                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: targetDisplayKey ?? record.displayKey ?? stages[targetIdx].primaryDisplayKey
                )
                let targetSpace = spaceBridge.activeUserSpaceID(forDisplayUUID: displayUUID)
                let freezeAcquired = spaceBridge.freezeCompositor()
                defer {
                    if freezeAcquired {
                        _ = spaceBridge.thawCompositor()
                    }
                }
                var visibleWindows = activeVisibleWindowIDsAcrossDisplays()
                visibleWindows.insert(windowID)
                syncVisibilityContext(incomingWindowIDs: visibleWindows)
                _ = try windowStash.restoreWindows([windowID], fallbackTargetSpaceID: targetSpace)
                try? await windowAccessibility.raiseWindow(windowID)
                try? await windowAccessibility.focusWindow(windowID)
                handleDirectWindowRestorePostStashMaterialization(windowID)
            }
        }

        syncHistoricalStageAffinitiesFromStages(
            forBundleID: normalizedOriginBundleID(record.bundleIdentifier),
            at: timestamp,
            overwriteExistingSameTarget: true
        )
        eventsSubject.send(.windowMoved(windowID: windowID, from: sourceStageID, to: targetStageID))
        eventsSubject.send(.stagesUpdated(stages))
    }

    public func handleExposureChanged(isActive: Bool) {
        guard !isActive else { return }
        drainDeferredStageSwitchesIfReady()
    }

    public func handleNativeSpaceTransitionChanged(isActive: Bool) {
        guard !isActive else { return }
        drainDeferredStageSwitchesIfReady()
    }

    private func recordDeferredSwitchRequest(_ request: StageSwitchRequest) {
        switch request.scope {
        case .global:
            pendingGlobalDeferredRequest = request
        case let .display(displayKey):
            pendingDisplayDeferredRequests[displayKey] = request
        }
        syncPendingDeferredStageIDSummary()
    }

    private func clearDeferredRequest(for scope: StageSwitchScope) {
        switch scope {
        case .global:
            pendingGlobalDeferredRequest = nil
        case let .display(displayKey):
            pendingDisplayDeferredRequests.removeValue(forKey: displayKey)
        }
        syncPendingDeferredStageIDSummary()
    }

    private func clearDeferredRequests(forStageID stageID: StageID) {
        if pendingGlobalDeferredRequest?.targetStageID == stageID {
            pendingGlobalDeferredRequest = nil
        }
        pendingDisplayDeferredRequests = pendingDisplayDeferredRequests.filter { $0.value.targetStageID != stageID }
        syncPendingDeferredStageIDSummary()
    }

    private func syncPendingDeferredStageIDSummary() {
        pendingDeferredStageID = pendingGlobalDeferredRequest?.targetStageID
            ?? pendingDisplayDeferredRequests
                .sorted(by: { $0.key < $1.key })
                .first?.value.targetStageID
    }

    public func drainDeferredStageSwitchesIfReady() {
        guard !desktopExposure.isExposureActive,
              !nativeSpaceCoordinator.isSpaceTransitionActive else {
            return
        }

        var requestsToReplay: [StageSwitchRequest] = []
        if let globalReq = pendingGlobalDeferredRequest {
            pendingGlobalDeferredRequest = nil
            if stages.contains(where: { $0.id == globalReq.targetStageID }) {
                requestsToReplay.append(globalReq)
            }
        }
        if !pendingDisplayDeferredRequests.isEmpty {
            let sortedDisplayReqs = pendingDisplayDeferredRequests
                .sorted(by: { $0.key < $1.key })
                .map(\.value)
            pendingDisplayDeferredRequests.removeAll()
            for req in sortedDisplayReqs where stages.contains(where: { $0.id == req.targetStageID }) {
                requestsToReplay.append(req)
            }
        }
        syncPendingDeferredStageIDSummary()

        guard !requestsToReplay.isEmpty else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            for req in requestsToReplay {
                guard !Task.isCancelled else { break }
                _ = try? await self.switchToStage(
                    req.targetStageID,
                    scope: req.scope,
                    reason: .deferredExposureResume
                )
            }
        }
        resources.setExposureResumeTask(task)
    }

    // MARK: - Private Switch Pipeline

    private func executeSerializedSwitch(_ request: StageSwitchRequest) async throws -> StageSwitchResult {
        let targetID = request.targetStageID
        guard var targetIdx = stages.firstIndex(where: { $0.id == targetID }) else {
            throw StageManagerError.stageNotFound(targetID)
        }

        let scopedDisplayKey: String?
        switch request.scope {
        case .global:
            scopedDisplayKey = nil
        case let .display(displayKey):
            scopedDisplayKey = displayKey
        }

        let connectedMonitors = topologyProvider.connectedMonitors()
        let activeMonitors = activeNonMirroredMonitors()
        let pinnedDisplayKeys = Set(connectedMonitors.filter(\.isPinned).map(\.stableKey))
        let activeMonitorKeys = Set(activeMonitors.map(\.stableKey))

        let outgoingID: StageID? = scopedDisplayKey.map { activeStageID(forDisplayKey: $0) } ?? activeStageID
        let needsDeferredRestore: Bool
        if let scopedDisplayKey {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || (deferredRestoreDisplaysByStage[targetID]?.contains(scopedDisplayKey) == true)
        } else {
            needsDeferredRestore = stagesNeedingDeferredRestore.contains(targetID)
                || !(deferredRestoreDisplaysByStage[targetID]?.isEmpty ?? true)
        }
        let allNonPinnedDisplaysMatchTarget: Bool
        if scopedDisplayKey != nil {
            allNonPinnedDisplaysMatchTarget = true
        } else {
            allNonPinnedDisplaysMatchTarget = activeStageIDByDisplay.allSatisfy { key, sid in
                if pinnedDisplayKeys.contains(key) { return true }
                if !activeMonitorKeys.isEmpty && !activeMonitorKeys.contains(key) { return true }
                return sid == targetID
            }
        }
        if outgoingID == targetID && allNonPinnedDisplaysMatchTarget && !needsDeferredRestore {
            if stagesNeedingDeferredRestore.isEmpty && deferredRestoreDisplaysByStage.isEmpty {
                clearDeferredRequest(for: request.scope)
            }
            if hasUnmaterializedPostStashWindows(forStageID: targetID, scope: request.scope) {
                await rescueUnmaterializedActiveStageWindows(forStageID: targetID, scope: request.scope)
            }
            return .alreadyActive(targetID)
        }

        // Red Line 4 Gate: Mission Control / Show Desktop / native Space transition.
        if desktopExposure.isExposureActive {
            let reason = StageSwitchDeferralReason.desktopExposureActive(desktopExposure.activeState)
            recordDeferredSwitchRequest(request)
            eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
            return .deferred(reason)
        }
        if nativeSpaceCoordinator.isSpaceTransitionActive {
            let reason = StageSwitchDeferralReason.nativeSpaceTransition
            recordDeferredSwitchRequest(request)
            eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
            return .deferred(reason)
        }

        clearDeferredRequest(for: request.scope)
        resources.setPostSwitchVerificationTask(nil)
        resources.setPostSwitchRevealTask(nil)
        inFlightPostSwitchReopenSequence = nil
        activeSwitchCount += 1
        isSwitching = true
        let expectedSwitchSequence = switchRequestSequence
        defer {
            activeSwitchCount = max(0, activeSwitchCount - 1)
            isSwitching = activeSwitchCount > 0
        }

        var deferredFrameOperations: [StageJournalOperation] = []
        let useBatchStore = (stageStore is StageStore)

        let outgoingStageIDs: [StageID]
        if scopedDisplayKey != nil {
            if let outgoingID, outgoingID != targetID {
                outgoingStageIDs = [outgoingID]
            } else {
                outgoingStageIDs = []
            }
        } else {
            var collected: [StageID] = []
            var seen = Set<StageID>()
            if let activeStageID, activeStageID != targetID, seen.insert(activeStageID).inserted {
                collected.append(activeStageID)
            }
            for monitor in activeMonitors where !monitor.isPinned {
                if let sid = activeStageIDByDisplay[monitor.stableKey],
                   sid != targetID,
                   seen.insert(sid).inserted {
                    collected.append(sid)
                }
            }
            if activeMonitors.isEmpty {
                for (key, sid) in activeStageIDByDisplay.sorted(by: { $0.key < $1.key })
                where !pinnedDisplayKeys.contains(key) && sid != targetID && seen.insert(sid).inserted {
                    collected.append(sid)
                }
            }
            outgoingStageIDs = collected
        }
        var outgoingIndices = outgoingStageIDs.compactMap { oid in stages.firstIndex(where: { $0.id == oid }) }
        var outgoingIdx = outgoingID.flatMap { oid in stages.firstIndex(where: { $0.id == oid }) }
        let isSameStageDeferredRestore = outgoingStageIDs.isEmpty && (outgoingID == targetID)
        let hasActiveTransitionCurtain: Bool
        if !isSameStageDeferredRestore, let onWillPrepareSwitchTransition {
            hasActiveTransitionCurtain = await onWillPrepareSwitchTransition(targetID, request.scope)
        } else {
            hasActiveTransitionCurtain = false
        }
        var didSignalCurtainCompletion = false
        defer {
            if hasActiveTransitionCurtain && !didSignalCurtainCompletion {
                onDidCompleteSwitchTransition?(
                    StageSwitchCurtainCompletionContext(
                        expectedVisibleWindowIDs: [],
                        hasInFlightReopen: false,
                        usedEdgePark: false,
                        dismissImmediately: true
                    )
                )
            }
        }
        if !isSameStageDeferredRestore && onWillPrepareSwitchTransition != nil {
            if desktopExposure.isExposureActive {
                let reason = StageSwitchDeferralReason.desktopExposureActive(desktopExposure.activeState)
                recordDeferredSwitchRequest(request)
                eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
                return .deferred(reason)
            }
            if nativeSpaceCoordinator.isSpaceTransitionActive {
                let reason = StageSwitchDeferralReason.nativeSpaceTransition
                recordDeferredSwitchRequest(request)
                eventsSubject.send(.switchDeferred(targetStageID: targetID, reason: reason))
                return .deferred(reason)
            }
            guard let refreshedTargetIdx = stages.firstIndex(where: { $0.id == targetID }) else {
                throw StageManagerError.stageNotFound(targetID)
            }
            targetIdx = refreshedTargetIdx
            outgoingIndices = outgoingStageIDs.compactMap { oid in stages.firstIndex(where: { $0.id == oid }) }
            outgoingIdx = outgoingID.flatMap { oid in stages.firstIndex(where: { $0.id == oid }) }
        }
        let timestamp = now()

        let wsSnapshot: [WindowID: WindowServerSnapshotEntry]
        if NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true) {
            var switchQueryWIDs = Set<WindowID>(stages[targetIdx].windows)
            for outIdx in outgoingIndices {
                switchQueryWIDs.formUnion(stages[outIdx].windows)
            }
            if let focused = windowTracker.focusedWindowID {
                switchQueryWIDs.insert(focused)
            }
            wsSnapshot = Self.captureWindowServerSnapshot(forWindowIDs: switchQueryWIDs)
        } else {
            wsSnapshot = [:]
        }

        if !isSameStageDeferredRestore,
           let liveFocused = windowTracker.focusedWindowID {
            for outIdx in outgoingIndices where stages[outIdx].windows.contains(liveFocused) {
                let liveTracked = windowTracker.window(for: liveFocused)
                let liveRecord = stages[outIdx].windowRecords[liveFocused]
                let displayKey = resolvedWindowDisplayKey(
                    tracked: liveTracked,
                    record: liveRecord,
                    stage: stages[outIdx]
                )
                let matchesScope: Bool
                if let scopedDisplayKey {
                    matchesScope = (displayKey == scopedDisplayKey)
                } else {
                    let activeOnWindowDisplay = displayKey.flatMap { activeStageIDByDisplay[$0] } ?? activeStageID
                    matchesScope = (activeOnWindowDisplay == stages[outIdx].id)
                }
                if matchesScope {
                    stages[outIdx].recordFocus(liveFocused, displayKey: displayKey, timestamp: timestamp)
                }
            }
        }

        if !isSameStageDeferredRestore, !outgoingIndices.isEmpty {
            let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            let monitorBounds = connectedMonitors.map(\.frame)
            let alreadyStashedIDsSnapshot = stashJournal?.cachedStashedWindowIDs() ?? []
            for outIdx in outgoingIndices {
                for wid in stages[outIdx].windows where !alreadyStashedIDsSnapshot.contains(wid) {
                    let tracked = windowTracker.window(for: wid)
                    let liveFrame: CGRect? = tracked?.frame ?? wsSnapshot[wid]?.frame
                    guard let liveFrame, liveFrame.width >= 1, liveFrame.height >= 1 else {
                        continue
                    }
                    let monitorBoundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
                    let isLiveCornerParked = parker?.isFrameCornerParked(liveFrame, in: monitorBoundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: monitorBounds)
                    if isLiveCornerParked {
                        continue
                    }
                    if !monitorBounds.isEmpty,
                       let existingSaved = stages[outIdx].windowRecords[wid]?.lastKnownFrame?.cgRect {
                        let isLiveClamped = parker?.isFrameClampedToBottomRightCorner(liveFrame, in: monitorBounds)
                            ?? LiveWindowFrameParker.isFrameClampedToBottomRightCorner(liveFrame, in: monitorBounds)
                        let isSavedClamped = parker?.isFrameClampedToBottomRightCorner(existingSaved, in: monitorBounds)
                            ?? LiveWindowFrameParker.isFrameClampedToBottomRightCorner(existingSaved, in: monitorBounds)
                        let withinRecentSwitch = isStageWithinPostSwitchSettle(stages[outIdx].id, window: 2.5)
                        if isLiveClamped && !isSavedClamped && (hasPendingSwitchFrameRestoration(for: wid) || withinRecentSwitch) {
                            continue
                        }
                    }
                    let resolvedKey = resolvedWindowDisplayKey(
                        tracked: tracked,
                        record: stages[outIdx].windowRecords[wid],
                        stage: stages[outIdx]
                    )
                    if let scopedDisplayKey {
                        if resolvedKey != scopedDisplayKey {
                            continue
                        }
                    } else if let resolvedKey,
                              let activeOnDisplay = activeStageIDByDisplay[resolvedKey],
                              activeOnDisplay != stages[outIdx].id {
                        continue
                    }
                    let persistedFrame = PersistedRect(liveFrame)
                    var updatedRecord = stages[outIdx].windowRecords[wid]
                        ?? buildIdentityRecord(windowID: wid, tracked: tracked, cached: nil, stage: stages[outIdx])
                    if updatedRecord.lastKnownFrame != persistedFrame || updatedRecord.displayKey != resolvedKey {
                        updatedRecord.lastKnownFrame = persistedFrame
                        updatedRecord.displayKey = resolvedKey
                        stages[outIdx].windowRecords[wid] = updatedRecord
                        if useBatchStore {
                            deferredFrameOperations.append(
                                .updateWindowFrameInStage(
                                    windowID: wid,
                                    stageID: stages[outIdx].id,
                                    frame: persistedFrame,
                                    displayKey: resolvedKey
                                )
                            )
                        } else {
                            try? stageStore.updateWindowFrame(
                                windowID: wid,
                                inStageID: stages[outIdx].id,
                                frame: persistedFrame,
                                displayKey: resolvedKey
                            )
                        }
                    }
                }
            }
        }

        let incomingStage = stages[targetIdx]
        let incomingWindowSet = Set(incomingStage.windows)

        // Partition outgoing windows to stash, AND sweep all other inactive Stages for escaped windows
        // left visible by earlier interrupted rapid switches or self-unhiding apps.
        var outgoingStashRequests: [StashWindowRequest] = []
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        let pendingEntriesByID = Dictionary(
            pendingEntries.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let postSwitchActiveDisplayIDs: Set<StageID> = {
            if let scopedDisplayKey {
                var ids = Set(activeStageIDByDisplay.values)
                if let outgoingID {
                    let stillUsedElsewhere = activeStageIDByDisplay.contains { $0.key != scopedDisplayKey && $0.value == outgoingID }
                    if !stillUsedElsewhere {
                        ids.remove(outgoingID)
                    }
                }
                ids.insert(targetID)
                return ids
            }
            var ids = Set<StageID>([targetID])
            for monitor in connectedMonitors where monitor.isPinned {
                if let pinnedSID = activeStageIDByDisplay[monitor.stableKey] {
                    ids.insert(pinnedSID)
                }
            }
            return ids
        }()
        let activeDisplayWindowUnion: Set<WindowID> = Set(
            stages.filter { postSwitchActiveDisplayIDs.contains($0.id) }.flatMap(\.windows)
        ).union(incomingWindowSet)

        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController
        if !isSameStageDeferredRestore {
            var seenStashWindowIDs = Set<WindowID>()
            let monitorBounds = connectedMonitors.map(\.frame)
            let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            let usesMiniaturizeHide = (windowStash.activeDegradationMode == .miniaturizeHide)

            for outIdx in outgoingIndices {
                let outgoingStage = stages[outIdx]
                for wid in outgoingStage.windows where !incomingWindowSet.contains(wid) {
                    let tracked = windowTracker.window(for: wid)
                    let pendingEntry = pendingEntriesByID[wid]
                    if let pendingEntry {
                        let leaked = tracked.map {
                            isInactiveTrackedWindowLeakedOnScreen($0, pendingEntry: pendingEntry)
                        } ?? false
                        if !leaked {
                            continue
                        }
                    }
                    let record = outgoingStage.windowRecords[wid]
                    if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: connectedMonitors) {
                        continue
                    }
                    if let tracked, policy.isWindowSharedAcrossStages(tracked) {
                        continue
                    }
                    let resolvedKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: outgoingStage)
                    if let scopedDisplayKey {
                        if resolvedKey != scopedDisplayKey {
                            continue
                        }
                    } else if let resolvedKey,
                              let activeOnDisplay = activeStageIDByDisplay[resolvedKey],
                              activeOnDisplay != outgoingStage.id {
                        continue
                    }
                    guard seenStashWindowIDs.insert(wid).inserted else {
                        continue
                    }
                    let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: outgoingStage)
                    guard isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                        continue
                    }
                    let isPreExistingHiddenApp: Bool = {
                        if NSApp != nil, let liveApp = NSRunningApplication(processIdentifier: identity.pid) {
                            return liveApp.isHidden
                        }
                        return tracked?.isHiddenByApp == true
                    }()
                    if usesMiniaturizeHide,
                       identity.pid > 0,
                       pendingEntry == nil,
                       pendingPostStashMaterializationByWindowID[wid] == nil,
                       liveVisibilityController?.isPIDHiddenByOpenStage(identity.pid) != true,
                       isPIDHiddenByOpenStageOverride?(identity.pid) != true,
                       isPreExistingHiddenApp {
                        continue
                    }
                    let displayUUID = resolveDisplayUUID(
                        for: tracked,
                        fallbackDisplayKey: scopedDisplayKey ?? identity.displayKey ?? outgoingStage.primaryDisplayKey
                    )
                    let originalFrame = safePendingOrTrackedOriginalFrame(
                        pendingOriginal: pendingEntry?.originalFrame,
                        savedRecord: record?.lastKnownFrame,
                        tracked: tracked,
                        identityFallback: identity.lastKnownFrame
                    )
                    outgoingStashRequests.append(
                        StashWindowRequest(
                            windowID: wid,
                            pid: identity.pid,
                            bundleIdentifier: identity.bundleIdentifier,
                            stageID: outgoingStage.id,
                            displayUUID: displayUUID,
                            originalFrame: originalFrame
                        )
                    )
                }
            }

            // Full non-active Stage leak sweep (catches windows from earlier stages that leaked or declined app.hide()).
            for otherIdx in stages.indices where !outgoingIndices.contains(otherIdx) && !postSwitchActiveDisplayIDs.contains(stages[otherIdx].id) {
                let inactiveStage = stages[otherIdx]
                for wid in inactiveStage.windows where !activeDisplayWindowUnion.contains(wid) && !seenStashWindowIDs.contains(wid) {
                    let tracked = windowTracker.window(for: wid)
                    let record = inactiveStage.windowRecords[wid]
                    if isWindowOnPinnedDisplay(tracked: tracked, record: record, monitors: connectedMonitors) {
                        continue
                    }
                    if let tracked, policy.isWindowSharedAcrossStages(tracked) {
                        continue
                    }
                    let resolvedKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: inactiveStage)
                    if let scopedDisplayKey, resolvedKey != scopedDisplayKey {
                        continue
                    }
                    let pendingEntry = pendingEntriesByID[wid]
                    let isLeakedViaTracker = tracked.map {
                        isInactiveTrackedWindowLeakedOnScreen($0, pendingEntry: pendingEntry, wsSnapshot: wsSnapshot)
                    } ?? false
                    let isLeakedViaWS: Bool = {
                        guard let wsEntry = wsSnapshot[wid],
                              wsEntry.isOnscreen,
                              wsEntry.alpha >= 0.05,
                              wsEntry.frame.width >= 80,
                              wsEntry.frame.height >= 60 else {
                            return false
                        }
                        if let parker, !monitorBounds.isEmpty, parker.isFrameCornerParked(wsEntry.frame, in: monitorBounds) {
                            return false
                        }
                        return monitorBounds.isEmpty || monitorBounds.contains(where: { $0.intersects(wsEntry.frame) })
                    }()
                    guard isLeakedViaTracker || isLeakedViaWS else { continue }
                    let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: inactiveStage)
                    guard isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                        continue
                    }
                    seenStashWindowIDs.insert(wid)
                    let displayUUID = resolveDisplayUUID(
                        for: tracked,
                        fallbackDisplayKey: scopedDisplayKey ?? identity.displayKey ?? inactiveStage.primaryDisplayKey
                    )
                    let originalFrame = safePendingOrTrackedOriginalFrame(
                        pendingOriginal: pendingEntry?.originalFrame,
                        savedRecord: record?.lastKnownFrame,
                        tracked: tracked,
                        alternateFrame: wsSnapshot[wid].map { PersistedRect($0.frame) },
                        identityFallback: identity.lastKnownFrame
                    )
                    outgoingStashRequests.append(
                        StashWindowRequest(
                            windowID: wid,
                            pid: identity.pid,
                            bundleIdentifier: identity.bundleIdentifier,
                            stageID: inactiveStage.id,
                            displayUUID: displayUUID,
                            originalFrame: originalFrame
                        )
                    )
                }
            }
        }

        // Partition incoming windows eligible for restore & Z-order/focus restoration.
        let pendingStashedIDs = stashJournal?.cachedStashedWindowIDs() ?? []
        var incomingRestoreIDs: [WindowID] = []
        var eligibleVisibleSet = Set<WindowID>()
        for wid in incomingStage.windows {
            let tracked = windowTracker.window(for: wid)
            let record = incomingStage.windowRecords[wid]
            if let scopedDisplayKey,
               resolvedWindowDisplayKey(tracked: tracked, record: record, stage: incomingStage) != scopedDisplayKey {
                continue
            }
            let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: incomingStage)
            guard pendingStashedIDs.contains(wid) || isEligibleForVisibilityTransition(tracked: tracked, record: identity) else {
                continue
            }
            incomingRestoreIDs.append(wid)
            eligibleVisibleSet.insert(wid)
        }

        // Build incoming visible window set for LiveWindowVisibilityController, including windows remaining
        // visible on other displays during a per-display switch so shared-app processes aren't hidden.
        var incomingVisibleForTransition: Set<WindowID>
        if let scopedDisplayKey {
            incomingVisibleForTransition = Set(incomingRestoreIDs)
            for wid in incomingStage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = incomingStage.windowRecords[wid]
                if resolvedWindowDisplayKey(tracked: tracked, record: record, stage: incomingStage) == scopedDisplayKey {
                    incomingVisibleForTransition.insert(wid)
                }
            }
            for (otherDisplayKey, otherStageID) in activeStageIDByDisplay where otherDisplayKey != scopedDisplayKey {
                if let otherStage = stage(for: otherStageID) {
                    for wid in otherStage.windows {
                        let tracked = windowTracker.window(for: wid)
                        let record = otherStage.windowRecords[wid]
                        if resolvedWindowDisplayKey(tracked: tracked, record: record, stage: otherStage) == otherDisplayKey {
                            incomingVisibleForTransition.insert(wid)
                        }
                    }
                }
            }
        } else {
            incomingVisibleForTransition = incomingWindowSet
        }
        for win in windowTracker.windows where isWindowOnPinnedDisplay(tracked: win, record: nil, monitors: connectedMonitors) {
            incomingVisibleForTransition.insert(win.windowID)
        }
        syncVisibilityContext(incomingWindowIDs: incomingVisibleForTransition)

        let incomingDisplayUUID = resolveDisplayUUID(
            for: nil,
            fallbackDisplayKey: scopedDisplayKey ?? incomingStage.primaryDisplayKey
        )
        let targetUserSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: incomingDisplayUUID)

        var openStageHiddenPIDs = Set<pid_t>()

        // Resolve inactive TabStack sibling windows on the incoming Stage upfront so multi-tab Stages
        // avoid unhiding, AX-polling, and frame-restoring purely-inactive background tab processes only
        // for `syncTabStackInactiveVisibility` to immediately re-hide them.
        let rawIncomingInactiveTabIDs = (tabStackInactiveWindowIDsForStageProvider?(targetID) ?? [])
            .intersection(eligibleVisibleSet)
        let incomingVisibleActiveOrFloatIDs = eligibleVisibleSet.subtracting(rawIncomingInactiveTabIDs)
        let targetInactiveTabIDs: Set<WindowID> = incomingVisibleActiveOrFloatIDs.isEmpty ? [] : rawIncomingInactiveTabIDs
        var visibleIncomingPIDs = Set<pid_t>()
        for wid in eligibleVisibleSet where !targetInactiveTabIDs.contains(wid) {
            if let pid = windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? wsSnapshot[wid]?.pid,
               pid > 0 {
                visibleIncomingPIDs.insert(pid)
            }
        }
        var purelyInactiveTabWIDs = Set<WindowID>()
        if !targetInactiveTabIDs.isEmpty {
            for wid in targetInactiveTabIDs {
                let pid = windowTracker.window(for: wid)?.pid
                    ?? incomingStage.windowRecords[wid]?.pid
                    ?? wsSnapshot[wid]?.pid
                if let pid, pid > 0, !visibleIncomingPIDs.contains(pid) {
                    purelyInactiveTabWIDs.insert(wid)
                }
            }
        }
        let unhideCandidateWIDs = eligibleVisibleSet.subtracting(purelyInactiveTabWIDs)

        let preRestoreMonitors = topologyProvider.connectedMonitors()
        let preRestoreBounds = preRestoreMonitors.map(\.frame)
        let preRestoreBoundsOrNil: [CGRect]? = preRestoreBounds.isEmpty ? nil : preRestoreBounds
        let preRestoreParker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
        var preferredRevealCGFrames: [WindowID: CGRect] = [:]
        var revealFrameOverrides: [WindowID: PersistedRect] = [:]
        if let preferredRevealFrameProvider {
            for wid in unhideCandidateWIDs {
                guard let candidate = preferredRevealFrameProvider(incomingStage, wid),
                      !candidate.isNull,
                      !candidate.isInfinite,
                      candidate.origin.x.isFinite,
                      candidate.origin.y.isFinite,
                      candidate.width >= 1,
                      candidate.height >= 1 else {
                    continue
                }
                let isParked = preRestoreParker?.isFrameCornerParked(candidate, in: preRestoreBoundsOrNil)
                    ?? LiveWindowFrameParker.isFrameCornerParked(candidate, in: preRestoreBounds)
                if !isParked {
                    preferredRevealCGFrames[wid] = candidate
                    revealFrameOverrides[wid] = PersistedRect(candidate)
                }
            }
        }

        // Red Line 3: On non-`.privateSpace` degradation, hold ONE unbroken compositor freeze from
        // pre-park restore -> overlay hide -> unhide -> activate -> stash -> restore -> store commit ->
        // readiness poll -> Phase 1–4 reveal & raise so no intermediate frame can flash on screen.
        // Keep bare `freezeCompositor()` on `.privateSpace` so single balanced `["disable", "reenable"]` stays intact.
        let usesNonPrivateSpaceUnifiedFreeze = !hasActiveTransitionCurtain && (windowStash.activeDegradationMode != .privateSpace)
        var unifiedFreezeToken: UInt64? = usesNonPrivateSpaceUnifiedFreeze
            ? spaceBridge.freezeCompositorToken(maxDuration: 0.35)
            : nil
        defer {
            if let token = unifiedFreezeToken {
                _ = spaceBridge.thawCompositor(token: token)
                unifiedFreezeToken = nil
            }
        }

        if !revealFrameOverrides.isEmpty {
            liveVisibilityController?.setIncomingRevealFrameOverrides(revealFrameOverrides)
        }
        liveVisibilityController?.restorePreParkedIncomingWindowsBatch(
            unhideCandidateWIDs,
            targetFrameOverrides: revealFrameOverrides,
            totalTimeout: liveVisibilityController?.preferEdgeParkOverAppHide == true
                ? .milliseconds(120)
                : .milliseconds(65)
        )

        var incomingPIDs = Set<pid_t>()
        var wasHiddenIncomingPIDs = Set<pid_t>()

        let signpostToken = Signpost.begin(.stageSwitch, name: "StageSwitch")
        defer { Signpost.end(signpostToken) }

        let originalLastDegradationMode = lastDegradationMode
        let originalLastDegradationReason = lastDegradationReason
        var newlyStashedWindowIDs: [WindowID] = []
        var newlyRestoredWindowIDs: [WindowID] = []

        var stashMethodUsed: StashMethod?
        var degradationReason: StashDegradationReason?
        var stashedCount = 0
        var restoredCount = 0
        let shouldUpdateGlobalActive = (scopedDisplayKey == nil || scopedDisplayKey == primaryDisplayStableKey() || activeStageID == nil)

        var didNotifyWillCommitVisibility = false
        do {
            let freezeAcquired = (usesNonPrivateSpaceUnifiedFreeze || hasActiveTransitionCurtain) ? false : spaceBridge.freezeCompositor()
            defer {
                if freezeAcquired {
                    _ = spaceBridge.thawCompositor()
                }
            }

            if !isSameStageDeferredRestore {
                didNotifyWillCommitVisibility = true
                onWillCommitSwitchVisibility?()
            }

            for wid in unhideCandidateWIDs {
                let pid = windowTracker.window(for: wid)?.pid
                    ?? incomingStage.windowRecords[wid]?.pid
                    ?? wsSnapshot[wid]?.pid
                    ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
                if let pid, pid > 0 {
                    let isManagedHidden = pendingStashedIDs.contains(wid)
                        || pendingPostStashMaterializationByWindowID[wid] != nil
                        || (liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true)
                        || (isPIDHiddenByOpenStageOverride?(pid) == true)
                    if isManagedHidden {
                        openStageHiddenPIDs.insert(pid)
                    }
                    guard isManagedHidden && !selfHidingSuppressedPIDs.contains(pid) else {
                        continue
                    }
                    incomingPIDs.insert(pid)
                    if NSApp != nil,
                       let app = NSRunningApplication(processIdentifier: pid),
                       !app.isTerminated,
                       app.isHidden {
                        wasHiddenIncomingPIDs.insert(pid)
                        recordOpenStageUnhide(pid: pid)
                        _ = app.unhide()
                    }
                }
            }

            // Reveal-Before-Hide micro-wait: let unhidden incoming apps begin mapping before hiding outgoing apps.
            if NSApp != nil,
               (windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true,
               !wasHiddenIncomingPIDs.isEmpty,
               !outgoingStashRequests.isEmpty,
               liveVisibilityController?.preferEdgeParkOverAppHide != true {
                var expectedRevealWIDsByPID: [pid_t: Set<WindowID>] = [:]
                for wid in unhideCandidateWIDs {
                    if let pid = resolvedWindowPID(for: wid, in: incomingStage, wsSnapshot: wsSnapshot), pid > 0 {
                        expectedRevealWIDsByPID[pid, default: []].insert(wid)
                    }
                }
                for attempt in 0..<2 {
                    guard switchRequestSequence == expectedSwitchSequence else { break }
                    let snapshot = Self.captureWindowServerSnapshot(forWindowIDs: unhideCandidateWIDs)
                    let readyPIDs = Self.readyPIDsFromOnscreenWindowIDs(
                        candidatePIDs: Array(wasHiddenIncomingPIDs),
                        expectedWIDsByPID: expectedRevealWIDsByPID,
                        onscreenWindowIDs: Self.onscreenWindowIDs(from: snapshot)
                    )
                    if readyPIDs.isSuperset(of: wasHiddenIncomingPIDs) {
                        break
                    }
                    if attempt == 0 {
                        try? await Task.sleep(for: .milliseconds(15))
                    }
                }
            }

            // Pre-activate the incoming stage's primary app before stashing outgoing apps so macOS
            // relinquishes frontmost ownership from outgoing apps (e.g., WeChat) and `app.hide()` succeeds.
            if NSApp != nil, !outgoingStashRequests.isEmpty {
                let (_, preOrderedEligible, preFocused) = resolvedRestorationOrderAndFocus(
                    for: incomingStage,
                    scopedDisplayKey: scopedDisplayKey,
                    eligibleVisibleSet: unhideCandidateWIDs.isEmpty ? eligibleVisibleSet : unhideCandidateWIDs
                )
                if let preCandidateWID = preFocused ?? preOrderedEligible.last,
                   let prePID = resolvedWindowPID(for: preCandidateWID, in: incomingStage, wsSnapshot: wsSnapshot),
                   !selfHidingSuppressedPIDs.contains(prePID),
                   let preApp = NSRunningApplication(processIdentifier: prePID),
                   !preApp.isTerminated {
                    NSApp?.yieldActivation(to: preApp)
                    _ = preApp.activate()
                }
            }

            if !outgoingStashRequests.isEmpty {
                let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: outgoingStashRequests)
                let stashResult: StashExecutionResult
                if hasActiveTransitionCurtain {
                    stashResult = try WindowSpaceBridge.withCompositorFreezeSuppressed {
                        try windowStash.stashWindows(outgoingStashRequests)
                    }
                } else {
                    stashResult = try windowStash.stashWindows(outgoingStashRequests)
                }
                recordPostStashMaterializations(from: stashResult.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
                newlyStashedWindowIDs = stashResult.records.map(\.windowID)
                stashMethodUsed = stashResult.methodUsed
                degradationReason = stashResult.degradationReason
                stashedCount = stashResult.records.count
                lastDegradationMode = stashResult.methodUsed
                lastDegradationReason = stashResult.degradationReason
                let stashUptime = ProcessInfo.processInfo.systemUptime
                for req in outgoingStashRequests where req.pid > 0 {
                    recentlyHiddenUptimeByPID[req.pid] = stashUptime
                    lastOpenStageUnhideUptimeByPID.removeValue(forKey: req.pid)
                }
                recentlyHiddenUptimeByPID = recentlyHiddenUptimeByPID.filter { (stashUptime - $0.value) <= 5.0 }
            }

            if !incomingRestoreIDs.isEmpty {
                if let spaceStash = windowStash as? WindowSpaceStash,
                   !purelyInactiveTabWIDs.isEmpty,
                   onHandOffHiddenInactiveTabs != nil {
                    var handedOffParkedFrames: [WindowID: PersistedRect] = [:]
                    let handoff: (result: RestoreExecutionResult, handedOffHiddenWindowIDs: Set<WindowID>, handedOffHiddenPIDs: Set<pid_t>)
                    if hasActiveTransitionCurtain {
                        handoff = try WindowSpaceBridge.withCompositorFreezeSuppressed {
                            try spaceStash.restoreWindows(
                                incomingRestoreIDs,
                                fallbackTargetSpaceID: targetUserSpaceID,
                                keepHiddenInactiveTabWindowIDs: purelyInactiveTabWIDs,
                                onHandOffParkedOriginalFrames: { handedOffParkedFrames = $0 }
                            )
                        }
                    } else {
                        handoff = try spaceStash.restoreWindows(
                            incomingRestoreIDs,
                            fallbackTargetSpaceID: targetUserSpaceID,
                            keepHiddenInactiveTabWindowIDs: purelyInactiveTabWIDs,
                            onHandOffParkedOriginalFrames: { handedOffParkedFrames = $0 }
                        )
                    }
                    newlyRestoredWindowIDs = handoff.result.restoredWindowIDs
                    restoredCount = handoff.result.restoredWindowIDs.count
                    if !handedOffParkedFrames.isEmpty {
                        onHandOffHiddenInactiveTabFrames?(handedOffParkedFrames)
                    }
                    if !handoff.handedOffHiddenWindowIDs.isEmpty {
                        onHandOffHiddenInactiveTabs?(handoff.handedOffHiddenWindowIDs, handoff.handedOffHiddenPIDs)
                    }
                } else {
                    let restoreResult: RestoreExecutionResult
                    if hasActiveTransitionCurtain {
                        restoreResult = try WindowSpaceBridge.withCompositorFreezeSuppressed {
                            try windowStash.restoreWindows(
                                incomingRestoreIDs,
                                fallbackTargetSpaceID: targetUserSpaceID
                            )
                        }
                    } else {
                        restoreResult = try windowStash.restoreWindows(
                            incomingRestoreIDs,
                            fallbackTargetSpaceID: targetUserSpaceID
                        )
                    }
                    newlyRestoredWindowIDs = restoreResult.restoredWindowIDs
                    restoredCount = restoreResult.restoredWindowIDs.count
                }
            }

            // Persist outgoing frame updates, Z-order/focus & active Stage BEFORE mutating in-memory state.
            if !isSameStageDeferredRestore {
                for outIdx in outgoingIndices {
                    let outgoing = stages[outIdx]
                    if useBatchStore {
                        deferredFrameOperations.append(
                            .updateFocusAndZOrder(
                                stageID: outgoing.id,
                                focusedWindowID: outgoing.focusedWindowID,
                                zOrderWindowIDs: outgoing.zOrderWindowIDs
                            )
                        )
                    } else {
                        try stageStore.updateFocusAndZOrder(
                            stageID: outgoing.id,
                            focusedWindowID: outgoing.focusedWindowID,
                            zOrderWindowIDs: outgoing.zOrderWindowIDs
                        )
                    }
                }
            }

            let resolvedGlobalPreviousID = (outgoingID != targetID) ? outgoingID : previousStageID
            if !isSameStageDeferredRestore && shouldUpdateGlobalActive {
                if useBatchStore {
                    deferredFrameOperations.append(
                        .setActiveStage(stageID: targetID, previousStageID: resolvedGlobalPreviousID)
                    )
                } else {
                    try stageStore.setActiveStage(id: targetID, previousID: resolvedGlobalPreviousID)
                }
            }

            if useBatchStore, !deferredFrameOperations.isEmpty, let realStore = stageStore as? StageStore {
                try realStore.applyBatch(deferredFrameOperations)
            }
        } catch {
            if !newlyRestoredWindowIDs.isEmpty && !isSameStageDeferredRestore {
                let rollbackStashRequests: [StashWindowRequest] = newlyRestoredWindowIDs.map { wid in
                    let tracked = windowTracker.window(for: wid)
                    let record = incomingStage.windowRecords[wid]
                    let identity = buildIdentityRecord(windowID: wid, tracked: tracked, cached: record, stage: incomingStage)
                    let displayUUID = resolveDisplayUUID(
                        for: tracked,
                        fallbackDisplayKey: scopedDisplayKey ?? identity.displayKey ?? incomingStage.primaryDisplayKey
                    )
                    let originalFrame = safeStashOriginalFrame(tracked: tracked, fallback: identity.lastKnownFrame)
                    return StashWindowRequest(
                        windowID: wid,
                        pid: identity.pid,
                        bundleIdentifier: identity.bundleIdentifier,
                        stageID: incomingStage.id,
                        displayUUID: displayUUID,
                        originalFrame: originalFrame
                    )
                }
                let rollbackPreExistingHiddenPIDs = computePreExistingUserHiddenPIDs(for: rollbackStashRequests)
                if let rollbackStashResult = try? windowStash.stashWindows(rollbackStashRequests) {
                    recordPostStashMaterializations(
                        from: rollbackStashResult.records,
                        preExistingUserHiddenPIDs: rollbackPreExistingHiddenPIDs
                    )
                }
            }

            if !newlyStashedWindowIDs.isEmpty {
                let outgoingDisplayUUID = resolveDisplayUUID(
                    for: nil,
                    fallbackDisplayKey: scopedDisplayKey ?? outgoingIdx.flatMap { stages[$0].primaryDisplayKey }
                )
                let outgoingUserSpaceID = spaceBridge.activeUserSpaceID(forDisplayUUID: outgoingDisplayUUID)
                _ = try? windowStash.restoreWindows(
                    newlyStashedWindowIDs,
                    fallbackTargetSpaceID: outgoingUserSpaceID
                )
                for wid in newlyStashedWindowIDs {
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                }
            }

            lastDegradationMode = originalLastDegradationMode
            lastDegradationReason = originalLastDegradationReason
            if didNotifyWillCommitVisibility {
                onDidAbortSwitchVisibility?()
            }
            throw error
        }

        if !isSameStageDeferredRestore {
            stageLastSwitchedInAtByStageID[targetID] = timestamp
            if let scopedDisplayKey {
                previousStageIDByDisplay[scopedDisplayKey] = outgoingID
                activeStageIDByDisplay[scopedDisplayKey] = targetID
                if shouldUpdateGlobalActive {
                    previousStageID = (outgoingID != targetID) ? outgoingID : previousStageID
                    activeStageID = targetID
                }
            } else {
                previousStageID = (outgoingID != targetID) ? outgoingID : previousStageID
                activeStageID = targetID
                for monitor in activeMonitors where !monitor.isPinned {
                    previousStageIDByDisplay[monitor.stableKey] = activeStageIDByDisplay[monitor.stableKey] ?? outgoingID
                    activeStageIDByDisplay[monitor.stableKey] = targetID
                }
            }
        }
        stages[targetIdx].lastActiveAt = timestamp
        stages[targetIdx].updatedAt = timestamp
        if scopedDisplayKey == nil {
            stagesNeedingDeferredRestore.remove(targetID)
            deferredRestoreDisplaysByStage.removeValue(forKey: targetID)
            for oid in outgoingStageIDs {
                stagesNeedingDeferredRestore.remove(oid)
                deferredRestoreDisplaysByStage.removeValue(forKey: oid)
            }
        } else if let scopedDisplayKey {
            deferredRestoreDisplaysByStage[targetID]?.remove(scopedDisplayKey)
            if deferredRestoreDisplaysByStage[targetID]?.isEmpty == true {
                deferredRestoreDisplaysByStage.removeValue(forKey: targetID)
            }
            if activeStageID == targetID {
                stagesNeedingDeferredRestore.remove(targetID)
            }
        }

        if !isSameStageDeferredRestore {
            onDidCommitSwitchState?(targetID)
        }

        // Restore Z-order strictly back-to-front, ending with focusWindow(focusedTarget).
        let (focusDisplayKey, orderedEligible, resolvedFocused) = resolvedRestorationOrderAndFocus(
            for: stages[targetIdx],
            scopedDisplayKey: scopedDisplayKey,
            eligibleVisibleSet: eligibleVisibleSet
        )
        if let resolvedFocused, stages[targetIdx].focusedWindowID != resolvedFocused {
            let resolvedFocusDisplayKey = resolvedWindowDisplayKey(
                tracked: windowTracker.window(for: resolvedFocused),
                record: stages[targetIdx].windowRecords[resolvedFocused],
                stage: stages[targetIdx]
            ) ?? focusDisplayKey
            stages[targetIdx].recordFocus(
                resolvedFocused,
                displayKey: resolvedFocusDisplayKey,
                timestamp: timestamp
            )
            try? stageStore.updateFocusAndZOrder(
                stageID: stages[targetIdx].id,
                focusedWindowID: stages[targetIdx].focusedWindowID,
                zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
            )
        }

        // Unhide only incoming-stage application processes that OpenStage itself hid/stashed, that are not
        // purely-inactive TabStack sibling tabs, and that are not self-hiding tray/background apps (#7),
        // then sync `WindowTracker` so retile sees `isHiddenByApp == false`.
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        for wid in unhideCandidateWIDs {
            let pid = windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? wsSnapshot[wid]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
            if let pid, pid > 0 {
                let isManagedHidden = pendingStashedIDs.contains(wid)
                    || pendingPostStashMaterializationByWindowID[wid] != nil
                    || openStageHiddenPIDs.contains(pid)
                    || (liveVisibilityController?.isPIDHiddenByOpenStage(pid) == true)
                    || (isPIDHiddenByOpenStageOverride?(pid) == true)
                guard isManagedHidden && !selfHidingSuppressedPIDs.contains(pid) else {
                    continue
                }
                incomingPIDs.insert(pid)
                if NSApp != nil,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isTerminated,
                   app.isHidden {
                    wasHiddenIncomingPIDs.insert(pid)
                    recordOpenStageUnhide(pid: pid)
                    _ = app.unhide()
                }
            }
        }
        if NSApp != nil, let liveAccessibility, !wasHiddenIncomingPIDs.isEmpty {
            let targetHiddenIncomingPIDs = wasHiddenIncomingPIDs
            let liveVisController = liveVisibilityController
            let isStillCurrentSwitch: @MainActor @Sendable () -> Bool = { [weak self] in
                self?.switchRequestSequence == expectedSwitchSequence
            }
            await withTaskGroup(of: Void.self) { group in
                for pid in targetHiddenIncomingPIDs {
                    group.addTask {
                        guard !Task.isCancelled,
                              liveVisController?.isPIDHiddenByOpenStage(pid) != true else {
                            return
                        }
                        let stillCurrentSequence = await isStillCurrentSwitch()
                        guard stillCurrentSequence,
                              liveVisController?.isPIDHiddenByOpenStage(pid) != true else {
                            return
                        }
                        await liveAccessibility.setApplicationHidden(false, pid: pid)
                    }
                }
            }
        }
        if !incomingPIDs.isEmpty {
            let unhideUptime = ProcessInfo.processInfo.systemUptime
            for pid in incomingPIDs {
                recordOpenStageUnhide(pid: pid, uptime: unhideUptime)
            }
            (windowTracker as? WindowTracker)?.markApplicationsUnhidden(pids: incomingPIDs)
        }

        var focusPID: pid_t? = resolvedFocused.flatMap { wid in
            windowTracker.window(for: wid)?.pid
                ?? incomingStage.windowRecords[wid]?.pid
                ?? wsSnapshot[wid]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(wid)
        }

        if NSApp != nil && !wasHiddenIncomingPIDs.isEmpty {
            var expectedWIDsByPID: [pid_t: Set<WindowID>] = [:]
            for wid in unhideCandidateWIDs {
                if let pid = windowTracker.window(for: wid)?.pid ?? incomingStage.windowRecords[wid]?.pid,
                   pid > 0 {
                    expectedWIDsByPID[pid, default: []].insert(wid)
                }
            }
            var readyPIDs = Set<pid_t>()
            let useLiveWSReadiness = liveAccessibility?.usesLiveAXClient == true
            let isCompositorFrozen = unifiedFreezeToken != nil
            let maxReadinessAttempts = StageSwitchRevealPlanner.maxReadinessPollAttempts(
                isCompositorFrozen: isCompositorFrozen,
                usesLiveWindowServerReadiness: useLiveWSReadiness
            )
            let shouldEnumerateAX = StageSwitchRevealPlanner.shouldRunAXReadinessEnumeration(
                isCompositorFrozen: isCompositorFrozen,
                usesLiveWindowServerReadiness: useLiveWSReadiness
            )
            let readinessSleepDuration: Duration = isCompositorFrozen ? .milliseconds(15) : .milliseconds(20)
            for attempt in 0..<maxReadinessAttempts {
                if switchRequestSequence != expectedSwitchSequence {
                    break
                }
                var anyStillHidden = false
                var candidatePIDs: [pid_t] = []
                var unhiddenCandidatePIDs: [pid_t] = []
                for pid in wasHiddenIncomingPIDs
                where !readyPIDs.contains(pid) && !selfHidingSuppressedPIDs.contains(pid) {
                    if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                        if app.isHidden {
                            _ = app.unhide()
                            anyStillHidden = true
                        } else {
                            unhiddenCandidatePIDs.append(pid)
                        }
                        candidatePIDs.append(pid)
                    } else {
                        readyPIDs.insert(pid)
                    }
                }
                if candidatePIDs.isEmpty && !anyStillHidden {
                    break
                }
                var pidsNeedingEnum = candidatePIDs
                if useLiveWSReadiness && !unhiddenCandidatePIDs.isEmpty {
                    let wsSnapshotForReadiness = Self.captureWindowServerSnapshot(forWindowIDs: unhideCandidateWIDs)
                    let wsReady = Self.readyPIDsFromOnscreenWindowIDs(
                        candidatePIDs: unhiddenCandidatePIDs,
                        expectedWIDsByPID: expectedWIDsByPID,
                        onscreenWindowIDs: Self.onscreenWindowIDs(from: wsSnapshotForReadiness)
                    )
                    if !wsReady.isEmpty {
                        readyPIDs.formUnion(wsReady)
                        pidsNeedingEnum = candidatePIDs.filter { !readyPIDs.contains($0) }
                    }
                }
                if shouldEnumerateAX, let liveAccessibility, !pidsNeedingEnum.isEmpty {
                    let expectedByPIDSnapshot = expectedWIDsByPID
                    let newlyReady = await withTaskGroup(of: (pid_t, Bool).self) { group in
                        for pid in pidsNeedingEnum {
                            let expectedForPID = expectedByPIDSnapshot[pid] ?? []
                            group.addTask {
                                do {
                                    let wins = try await liveAccessibility.enumerateWindows(pid: pid)
                                    if wins.isEmpty {
                                        return (pid, false)
                                    }
                                    if !expectedForPID.isEmpty {
                                        let enumeratedIDs = Set(wins.map(\.windowID))
                                        return (pid, !expectedForPID.isDisjoint(with: enumeratedIDs))
                                    }
                                    return (pid, true)
                                } catch AXClientError.processInCooldown, AXClientError.threadStopped, AXClientError.accessibilityNotTrusted {
                                    return (pid, true)
                                } catch {
                                    return (pid, false)
                                }
                            }
                        }
                        var readySet = Set<pid_t>()
                        for await (pid, ready) in group where ready {
                            readySet.insert(pid)
                        }
                        return readySet
                    }
                    readyPIDs.formUnion(newlyReady)
                }
                let remainingUnready = wasHiddenIncomingPIDs.contains {
                    !readyPIDs.contains($0) && !selfHidingSuppressedPIDs.contains($0)
                }
                if (!anyStillHidden && !remainingUnready)
                    || Self.shouldExitReadinessPollEarly(
                        focusPID: focusPID,
                        wasHiddenIncomingPIDs: wasHiddenIncomingPIDs,
                        readyPIDs: readyPIDs,
                        attemptIndex: attempt
                    )
                    || switchRequestSequence != expectedSwitchSequence {
                    break
                }
                try? await Task.sleep(for: readinessSleepDuration)
            }
        }

        let switchEpochNow = ProcessInfo.processInfo.systemUptime
        struct FrameRestoreAction {
            let wid: WindowID
            let targetFrame: CGRect
            let isRescue: Bool
            let healSavedRecord: Bool
            let savedFrame: CGRect?
            let shouldRestorePerStageFrame: Bool
            let positionOnly: Bool
        }
        enum FrameRestoreDecision {
            case none
            case registerPendingOnly(savedFrame: CGRect, shouldRestorePerStageFrame: Bool)
            case apply(
                targetFrame: CGRect,
                isRescue: Bool,
                healSavedRecord: Bool,
                savedFrame: CGRect?,
                shouldRestorePerStageFrame: Bool
            )
        }

        var primaryAction: FrameRestoreAction?
        var secondaryActions: [FrameRestoreAction] = []
        var restoreBookkeeping: ((FrameRestoreAction, AXMutationResult?) -> Void)?
        var liveOneShotBookkeeping: ((FrameRestoreAction, AXMutationResult?) -> Void)?
        var appliedRevealFrames: [WindowID: CGRect] = [:]

        if switchRequestSequence == expectedSwitchSequence {
            let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
            let monitors = topologyProvider.connectedMonitors()
            let monitorBounds = monitors.map(\.frame)
            let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
            let outgoingWindowSet: Set<WindowID> = !isSameStageDeferredRestore
                ? Set(outgoingIndices.flatMap { stages[$0].windows })
                : []
            let postUnhideWSSnapshot: [WindowID: WindowServerSnapshotEntry] = (
                NSApp != nil
                    && liveAccessibility?.usesLiveAXClient == true
                    && !eligibleVisibleSet.isEmpty
            ) ? Self.captureWindowServerSnapshot(forWindowIDs: eligibleVisibleSet) : [:]

            let registerPendingRestoration: (WindowID, CGRect, Bool) -> Void = { wid, savedFrame, shouldRestorePerStageFrame in
                guard self.switchRequestSequence == expectedSwitchSequence else { return }
                if shouldRestorePerStageFrame {
                    self.pendingSwitchFrameRestorationByWindowID[wid] = PendingSwitchFrameRestoration(
                        stageID: incomingStage.id,
                        expectedFrame: savedFrame,
                        switchSequence: expectedSwitchSequence,
                        expiresAtUptime: switchEpochNow + 4.0,
                        repairAttemptedCount: 0
                    )
                } else {
                    self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                }
            }

            let isResultSettled: (CGRect?, CGRect) -> Bool = { applied, savedFrame in
                guard let applied,
                      Self.framesWithinTolerance(applied, savedFrame, tolerance: 4.0) else {
                    return false
                }
                if let parker {
                    if parker.isFrameCornerParked(applied, in: boundsOrNil) {
                        return false
                    }
                    if !monitorBounds.isEmpty,
                       parker.isFrameClampedToBottomRightCorner(applied, in: monitorBounds),
                       !parker.isFrameClampedToBottomRightCorner(savedFrame, in: monitorBounds) {
                        return false
                    }
                }
                return true
            }

            let applyBookkeeping: (FrameRestoreAction, AXMutationResult?) -> Void = { action, result in
                if action.isRescue {
                    if let result, result.succeeded {
                        let applied = result.appliedFrame ?? action.targetFrame
                        (self.windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: action.wid, emitSnapshotEvent: false)
                        if action.healSavedRecord,
                           !(parker?.isFrameCornerParked(applied, in: boundsOrNil)
                               ?? LiveWindowFrameParker.isFrameCornerParked(applied, in: monitorBounds)) {
                            self.updateWindowFrameRecord(action.wid, inStageID: incomingStage.id, frame: PersistedRect(applied))
                        }
                    }
                    if self.switchRequestSequence == expectedSwitchSequence {
                        self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: action.wid)
                    }
                    return
                }
                guard let savedFrame = action.savedFrame else {
                    if self.switchRequestSequence == expectedSwitchSequence {
                        self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: action.wid)
                    }
                    return
                }
                if let result, result.succeeded {
                    let applied = result.appliedFrame ?? action.targetFrame
                    (self.windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: action.wid, emitSnapshotEvent: false)
                    let appliedIsParked = parker?.isFrameCornerParked(applied, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(applied, in: monitorBounds)
                    if !appliedIsParked {
                        appliedRevealFrames[action.wid] = applied
                        if action.healSavedRecord {
                            self.updateWindowFrameRecord(action.wid, inStageID: incomingStage.id, frame: PersistedRect(applied))
                        }
                    }
                    if isResultSettled(applied, savedFrame) {
                        if self.switchRequestSequence == expectedSwitchSequence {
                            self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: action.wid)
                        }
                    } else {
                        registerPendingRestoration(action.wid, savedFrame, action.shouldRestorePerStageFrame)
                    }
                } else {
                    registerPendingRestoration(action.wid, savedFrame, action.shouldRestorePerStageFrame)
                }
            }
            restoreBookkeeping = applyBookkeeping
            liveOneShotBookkeeping = { action, result in
                if action.isRescue {
                    applyBookkeeping(action, result)
                    return
                }
                if let result, result.succeeded {
                    let applied = result.appliedFrame ?? action.targetFrame
                    (self.windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: action.wid, emitSnapshotEvent: false)
                    let appliedIsParked = parker?.isFrameCornerParked(applied, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(applied, in: monitorBounds)
                    if !appliedIsParked {
                        appliedRevealFrames[action.wid] = applied
                        if action.healSavedRecord {
                            self.updateWindowFrameRecord(action.wid, inStageID: incomingStage.id, frame: PersistedRect(applied))
                        }
                    }
                }
                if action.shouldRestorePerStageFrame, let savedFrame = action.savedFrame {
                    registerPendingRestoration(action.wid, savedFrame, true)
                } else if self.switchRequestSequence == expectedSwitchSequence {
                    self.pendingSwitchFrameRestorationByWindowID.removeValue(forKey: action.wid)
                }
            }

            for wid in eligibleVisibleSet.sorted(by: { $0.rawValue < $1.rawValue }) where !targetInactiveTabIDs.contains(wid) {
                if spaceBridge.capabilities.windowAlpha {
                    _ = spaceBridge.setWindowAlpha(1.0, for: wid)
                }
                let rawSavedFrame = incomingStage.windowRecords[wid]?.lastKnownFrame?.cgRect
                let preferredRevealFrame: CGRect? = preferredRevealCGFrames[wid] ?? {
                    guard let candidate = preferredRevealFrameProvider?(incomingStage, wid),
                          !candidate.isNull,
                          !candidate.isInfinite,
                          candidate.origin.x.isFinite,
                          candidate.origin.y.isFinite,
                          candidate.width >= 1,
                          candidate.height >= 1 else {
                        return nil
                    }
                    let isParked = parker?.isFrameCornerParked(candidate, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(candidate, in: monitorBounds)
                    return isParked ? nil : candidate
                }()
                let liveServerFrame: CGRect? = (postUnhideWSSnapshot[wid]?.isOnscreen == true ? postUnhideWSSnapshot[wid]?.frame : nil)
                    ?? (wsSnapshot[wid]?.isOnscreen == true ? wsSnapshot[wid]?.frame : nil)
                    ?? ((liveAccessibility?.usesLiveAXClient == true) ? LiveWindowFrameParker.liveWindowServerFrameLookup(wid) : nil)
                let liveFrame: CGRect? = liveServerFrame ?? windowTracker.window(for: wid)?.frame
                let isLiveCornerParked = (liveFrame != nil)
                    && (parker?.isFrameCornerParked(liveFrame!, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(liveFrame!, in: monitorBounds))
                let savedIsInvalidOrParked: Bool = {
                    guard let rawSavedFrame, rawSavedFrame.width >= 1, rawSavedFrame.height >= 1 else {
                        return true
                    }
                    return parker?.isFrameCornerParked(rawSavedFrame, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(rawSavedFrame, in: monitorBounds)
                }()

                let decision: FrameRestoreDecision
                if savedIsInvalidOrParked {
                    if isLiveCornerParked, let preferredRevealFrame {
                        decision = .apply(
                            targetFrame: preferredRevealFrame,
                            isRescue: false,
                            healSavedRecord: false,
                            savedFrame: preferredRevealFrame,
                            shouldRestorePerStageFrame: shouldRestoreFrameOnSwitch?(incomingStage, wid)
                                ?? (incomingStage.mode == .native)
                        )
                    } else if isLiveCornerParked,
                       let liveFrame,
                       let rescue = resolveOnscreenRescueTarget(
                           liveFrame: liveFrame,
                           savedFrame: rawSavedFrame,
                           parker: parker,
                           monitors: monitors
                       ) {
                        decision = .apply(
                            targetFrame: rescue.frame,
                            isRescue: true,
                            healSavedRecord: rescue.healSavedRecord,
                            savedFrame: nil,
                            shouldRestorePerStageFrame: false
                        )
                    } else {
                        decision = .none
                    }
                } else if let savedFrame = rawSavedFrame {
                    let effectiveTargetFrame = preferredRevealFrame ?? savedFrame
                    let isCornerParked = isLiveCornerParked
                    let isSharedAcrossStages = outgoingWindowSet.contains(wid)
                        || stages.lazy.filter { $0.windows.contains(wid) }.count >= 2
                    let shouldRestorePerStageFrame = shouldRestoreFrameOnSwitch?(incomingStage, wid)
                        ?? (incomingStage.mode == .native)
                    let wasJustRestored = newlyRestoredWindowIDs.contains(wid) || pendingStashedIDs.contains(wid)
                    let isClampedBottomRight: Bool = {
                        guard let parker, let liveFrame, !monitorBounds.isEmpty else { return false }
                        return parker.isFrameClampedToBottomRightCorner(liveFrame, in: monitorBounds)
                            && !parker.isFrameClampedToBottomRightCorner(effectiveTargetFrame, in: monitorBounds)
                    }()

                    if let preferredRevealFrame {
                        let alreadyAtPreferred = liveFrame.map {
                            Self.framesWithinTolerance($0, preferredRevealFrame, tolerance: 2.0)
                        } ?? false
                        if isCornerParked || isClampedBottomRight || !alreadyAtPreferred {
                            decision = .apply(
                                targetFrame: preferredRevealFrame,
                                isRescue: false,
                                healSavedRecord: true,
                                savedFrame: preferredRevealFrame,
                                shouldRestorePerStageFrame: true
                            )
                        } else {
                            let observedFrame = liveFrame ?? preferredRevealFrame
                            (windowTracker as? WindowTracker)?.recordAppliedFrame(observedFrame, for: wid, emitSnapshotEvent: false)
                            appliedRevealFrames[wid] = observedFrame
                            if !Self.framesWithinTolerance(savedFrame, preferredRevealFrame, tolerance: 2.0) {
                                updateWindowFrameRecord(wid, inStageID: incomingStage.id, frame: PersistedRect(preferredRevealFrame))
                            }
                            decision = .none
                        }
                    } else if isCornerParked || isClampedBottomRight {
                        decision = .apply(
                            targetFrame: effectiveTargetFrame,
                            isRescue: false,
                            healSavedRecord: false,
                            savedFrame: effectiveTargetFrame,
                            shouldRestorePerStageFrame: shouldRestorePerStageFrame
                        )
                    } else if (isSharedAcrossStages || (wasJustRestored && (liveFrame != nil || shouldRestorePerStageFrame))) && shouldRestorePerStageFrame {
                        let alreadyAtSavedFrame = liveFrame.map {
                            Self.framesWithinTolerance($0, savedFrame, tolerance: 2.0)
                        } ?? false
                        if !alreadyAtSavedFrame {
                            decision = .apply(
                                targetFrame: savedFrame,
                                isRescue: false,
                                healSavedRecord: false,
                                savedFrame: savedFrame,
                                shouldRestorePerStageFrame: shouldRestorePerStageFrame
                            )
                        } else if wasJustRestored && liveServerFrame == nil && (liveAccessibility?.usesLiveAXClient == true) {
                            decision = .registerPendingOnly(
                                savedFrame: savedFrame,
                                shouldRestorePerStageFrame: shouldRestorePerStageFrame
                            )
                        } else {
                            decision = .none
                        }
                    } else if wasJustRestored && shouldRestorePerStageFrame {
                        decision = .registerPendingOnly(
                            savedFrame: savedFrame,
                            shouldRestorePerStageFrame: shouldRestorePerStageFrame
                        )
                    } else {
                        decision = .none
                    }
                } else {
                    decision = .none
                }

                switch decision {
                case .none:
                    pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                case let .registerPendingOnly(savedFrame, shouldRestorePerStageFrame):
                    registerPendingRestoration(wid, savedFrame, shouldRestorePerStageFrame)
                case let .apply(targetFrame, isRescue, healSavedRecord, savedFrame, shouldRestorePerStageFrame):
                    let positionOnly = StageSwitchRevealPlanner.frameWriteMode(
                        liveFrame: liveFrame,
                        targetFrame: targetFrame
                    ) == .positionOnly
                    let action = FrameRestoreAction(
                        wid: wid,
                        targetFrame: targetFrame,
                        isRescue: isRescue,
                        healSavedRecord: healSavedRecord,
                        savedFrame: savedFrame,
                        shouldRestorePerStageFrame: shouldRestorePerStageFrame,
                        positionOnly: positionOnly
                    )
                    if wid == resolvedFocused {
                        primaryAction = action
                    } else {
                        secondaryActions.append(action)
                    }
                }
            }
        }

        if focusPID == nil, let resolvedFocused {
            focusPID = windowTracker.window(for: resolvedFocused)?.pid
                ?? incomingStage.windowRecords[resolvedFocused]?.pid
                ?? wsSnapshot[resolvedFocused]?.pid
                ?? WindowAccessibility.liveWindowServerPIDLookup(resolvedFocused)
        }
        var inactiveTabWindowIDs = tabStackInactiveWindowIDsProvider?() ?? []
        if let stageInactiveTabWindowIDs = tabStackInactiveWindowIDsForStageProvider?(targetID) {
            inactiveTabWindowIDs.formUnion(stageInactiveTabWindowIDs)
        }

        let usesLiveAXClient = liveAccessibility?.usesLiveAXClient == true
        let needsNonPrivateSpaceRevealFreeze = (stashMethodUsed != nil && stashMethodUsed != .privateSpace)
            || (stashMethodUsed == nil && !wasHiddenIncomingPIDs.isEmpty)
        let shouldAcquireRevealFreeze = !hasActiveTransitionCurtain
            && unifiedFreezeToken == nil
            && switchRequestSequence == expectedSwitchSequence
            && (primaryAction != nil
                || !secondaryActions.isEmpty
                || (resolvedFocused != nil && needsNonPrivateSpaceRevealFreeze))
        var didFocusPrimary = false
        var focusedDirectlyInFreeze = false
        do {
            let revealFreezeToken = shouldAcquireRevealFreeze
                ? spaceBridge.freezeCompositorToken(maxDuration: 0.10)
                : nil
            defer {
                if let revealFreezeToken {
                    _ = spaceBridge.thawCompositor(token: revealFreezeToken)
                }
            }

            // Phase 1: primaryAction frame restoration
            if let primary = primaryAction,
               let restoreBookkeeping,
               let liveOneShotBookkeeping,
               switchRequestSequence == expectedSwitchSequence {
                if usesLiveAXClient, let liveAccessibility, !primary.isRescue {
                    let result = try? await liveAccessibility.applyFrameOneShot(
                        primary.targetFrame,
                        positionOnly: primary.positionOnly,
                        to: primary.wid
                    )
                    liveOneShotBookkeeping(primary, result)
                } else {
                    let result = try? await windowAccessibility.applyFrame(
                        primary.targetFrame,
                        to: primary.wid,
                        animated: false
                    )
                    restoreBookkeeping(primary, result)
                }
            }

            // Phase 2: secondaryActions frame restoration (complete all frame writes inside the freeze before focusing)
            if switchRequestSequence == expectedSwitchSequence,
               let restoreBookkeeping,
               let liveOneShotBookkeeping {
                if secondaryActions.count == 1 {
                    let secondary = secondaryActions[0]
                    if usesLiveAXClient, let liveAccessibility, !secondary.isRescue {
                        let result = try? await liveAccessibility.applyFrameOneShot(
                            secondary.targetFrame,
                            positionOnly: secondary.positionOnly,
                            to: secondary.wid
                        )
                        liveOneShotBookkeeping(secondary, result)
                    } else {
                        let result = try? await windowAccessibility.applyFrame(
                            secondary.targetFrame,
                            to: secondary.wid,
                            animated: false
                        )
                        restoreBookkeeping(secondary, result)
                    }
                } else if secondaryActions.count > 1 {
                    let mutations: [WindowFrameMutation] = secondaryActions.map { action in
                        let pid = windowTracker.window(for: action.wid)?.pid
                            ?? incomingStage.windowRecords[action.wid]?.pid
                            ?? wsSnapshot[action.wid]?.pid
                        let useOneShot = usesLiveAXClient && !action.isRescue
                        return WindowFrameMutation(
                            windowID: action.wid,
                            pid: pid,
                            frame: action.targetFrame,
                            animated: false,
                            oneShotUnchecked: useOneShot,
                            positionOnly: useOneShot ? action.positionOnly : false
                        )
                    }
                    let batchResults = (try? await windowAccessibility.applyBatchFrames(
                        mutations,
                        freezeCompositor: false
                    )) ?? []
                    var resultsByWindowID: [WindowID: AXMutationResult] = [:]
                    resultsByWindowID.reserveCapacity(batchResults.count)
                    for result in batchResults {
                        resultsByWindowID[result.windowID] = result
                    }
                    for secondary in secondaryActions {
                        let result = resultsByWindowID[secondary.wid]
                        if usesLiveAXClient {
                            liveOneShotBookkeeping(secondary, result)
                        } else {
                            restoreBookkeeping(secondary, result)
                        }
                    }
                }
            }

            // Phase 3: fast WindowServer frontmost activation (<1ms, zero AX IPC, zero synthetic clicks)
            if switchRequestSequence == expectedSwitchSequence,
               let focusPID, focusPID > 0, NSApp != nil,
               let focusApp = NSRunningApplication(processIdentifier: focusPID),
               !focusApp.isTerminated,
               (!focusApp.isHidden || openStageHiddenPIDs.contains(focusPID)) && !selfHidingSuppressedPIDs.contains(focusPID) {
                var focusedDirectly = false
                if usesLiveAXClient, let resolvedFocused {
                    focusedDirectly = LiveWindowServerFocus.shared.focusWindow(pid: focusPID, windowID: resolvedFocused)
                    if focusedDirectly {
                        liveAccessibility?.invalidateLayerZeroEntriesCache()
                        focusedDirectlyInFreeze = true
                    }
                }
                if !focusedDirectly {
                    NSApp?.yieldActivation(to: focusApp)
                    _ = focusApp.activate()
                    await liveAccessibility?.setApplicationFrontmost(pid: focusPID)
                }
                liveVisibilityController?.retryDeclinedHidesAfterIncomingActivation()
            }
        }

        // Thaw the unified compositor freeze BEFORE serial cross-process AX raise/focus IPC so
        // un-hiding Electron apps cannot stall the compositor until the 350ms watchdog fires.
        if let token = unifiedFreezeToken {
            _ = spaceBridge.thawCompositor(token: token)
            unifiedFreezeToken = nil
        }

        // Phase 4 (unfrozen): raise non-primary visible windows back-to-front, then focus primary only when needed.
        if switchRequestSequence == expectedSwitchSequence {
            var raisedAnyOtherAfterFreeze = false
            var countedVisibleWIDsForFocusPID = Set<WindowID>()
            for wid in orderedEligible {
                if switchRequestSequence != expectedSwitchSequence {
                    break
                }
                if inactiveTabWindowIDs.contains(wid) && wid != resolvedFocused {
                    continue
                }
                let widPID = windowTracker.window(for: wid)?.pid
                    ?? incomingStage.windowRecords[wid]?.pid
                    ?? wsSnapshot[wid]?.pid
                if let widPID, selfHidingSuppressedPIDs.contains(widPID) {
                    continue
                }
                if let focusPID, widPID == focusPID {
                    countedVisibleWIDsForFocusPID.insert(wid)
                }
                if focusedDirectlyInFreeze && wid == resolvedFocused {
                    continue
                }
                try? await windowAccessibility.raiseWindow(wid)
                raisedAnyOtherAfterFreeze = true
            }
            if let focusPID, countedVisibleWIDsForFocusPID.count <= 1 {
                // Also account for same-PID visible windows on other displays (e.g. pinned display)
                // or unmanaged floating windows so multi-window apps still receive AX key-window promotion.
                let activeVisibleAcrossDisplays = activeVisibleWindowIDsAcrossDisplays()
                for tracked in windowTracker.windows
                where tracked.pid == focusPID
                    && !tracked.isMinimized
                    && !tracked.isHiddenByApp
                    && activeVisibleAcrossDisplays.contains(tracked.windowID)
                    && (!inactiveTabWindowIDs.contains(tracked.windowID) || tracked.windowID == resolvedFocused) {
                    countedVisibleWIDsForFocusPID.insert(tracked.windowID)
                    if countedVisibleWIDsForFocusPID.count > 1 {
                        break
                    }
                }
            }
            if switchRequestSequence == expectedSwitchSequence, let resolvedFocused {
                let needsAXKeyWindowPromotion = !focusedDirectlyInFreeze
                    || raisedAnyOtherAfterFreeze
                    || countedVisibleWIDsForFocusPID.count > 1
                if !needsAXKeyWindowPromotion {
                    if let focusPID, let liveAccessibility {
                        await liveAccessibility.healInvertedCompanionOverlaysIfNeeded(
                            pid: focusPID,
                            windowID: resolvedFocused
                        )
                    }
                    didFocusPrimary = true
                } else {
                    let canFocus = focusPID.map { !selfHidingSuppressedPIDs.contains($0) } ?? true
                    if canFocus {
                        do {
                            try await windowAccessibility.focusWindow(resolvedFocused)
                            didFocusPrimary = true
                        } catch {
                            didFocusPrimary = false
                        }
                    }
                }
            }
        }
        if !appliedRevealFrames.isEmpty, switchRequestSequence == expectedSwitchSequence {
            onDidApplySwitchRevealFrames?(appliedRevealFrames)
        }

        // Only reopen stashed/OpenStage-hidden apps that failed initial AX focus or remained off-screen
        // after unhide (e.g., WeChat/Qt main windows); never rescue self-hiding or user-hidden background tray apps (#7).
        let candidateReopenOrder: [WindowID] = {
            var order = orderedEligible.filter { unhideCandidateWIDs.contains($0) && $0 != resolvedFocused }
            for wid in unhideCandidateWIDs.sorted(by: { $0.rawValue < $1.rawValue })
            where wid != resolvedFocused && !order.contains(wid) {
                order.append(wid)
            }
            if let resolvedFocused, unhideCandidateWIDs.contains(resolvedFocused) {
                order.append(resolvedFocused)
            }
            return order
        }()
        if switchRequestSequence == expectedSwitchSequence {
            let nowUptime = uptimeProvider()
            for wid in unhideCandidateWIDs where pendingPostStashMaterializationByWindowID[wid] != nil {
                if var pendingMat = pendingPostStashMaterializationByWindowID[wid] {
                    pendingMat.restoreStartedAtUptime = nowUptime
                    pendingPostStashMaterializationByWindowID[wid] = pendingMat
                }
            }

            let needsVisibilityCheck = hasLiveWindowServerVisibilityCheck
            var preCheckSettleCandidates: [SwitchReopenCandidate] = []
            var reopenQueue: [SwitchReopenCandidate] = []

            for wid in candidateReopenOrder {
                guard switchRequestSequence == expectedSwitchSequence else { break }
                guard let pid = resolvedWindowPID(for: wid, in: incomingStage, wsSnapshot: wsSnapshot),
                      pid > 0 else {
                    continue
                }
                let isManagedTarget = openStageHiddenPIDs.contains(pid)
                    || pendingPostStashMaterializationByWindowID[wid] != nil
                guard isManagedTarget,
                      !selfHidingSuppressedPIDs.contains(pid),
                      windowTracker.window(for: wid)?.isMinimized != true,
                      windowTracker.window(for: wid)?.isFullscreen != true else {
                    continue
                }
                let liveApp: NSRunningApplication? = (NSApp != nil) ? NSRunningApplication(processIdentifier: pid) : nil
                if let liveApp, liveApp.isTerminated {
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                    continue
                }
                if let pendingMat = pendingPostStashMaterializationByWindowID[wid] {
                    if pendingMat.reopenAttemptCount >= Self.maxPostStashReopenAttempts {
                        pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                        continue
                    }
                    if let restoreStarted = pendingMat.restoreStartedAtUptime,
                       (nowUptime - restoreStarted) > Self.postStashRestoreTTLSeconds {
                        pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                        continue
                    }
                }
                let isPrimaryFocused = (wid == resolvedFocused)
                let appCurrentlyHidden = liveApp?.isHidden ?? false
                if needsVisibilityCheck {
                    if !appCurrentlyHidden && isWindowConfirmedOnScreen(wid) && (!isPrimaryFocused || didFocusPrimary) {
                        pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                        continue
                    }
                    if !appCurrentlyHidden && (!isPrimaryFocused || didFocusPrimary) {
                        preCheckSettleCandidates.append(
                            SwitchReopenCandidate(windowID: wid, pid: pid, isPrimaryFocused: isPrimaryFocused, liveApp: liveApp)
                        )
                    } else {
                        reopenQueue.append(
                            SwitchReopenCandidate(windowID: wid, pid: pid, isPrimaryFocused: isPrimaryFocused, liveApp: liveApp)
                        )
                    }
                } else {
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                    if isPrimaryFocused && NSApp != nil && (!didFocusPrimary || appCurrentlyHidden) {
                        reopenQueue.append(
                            SwitchReopenCandidate(windowID: wid, pid: pid, isPrimaryFocused: isPrimaryFocused, liveApp: liveApp)
                        )
                    }
                }
            }

            if !preCheckSettleCandidates.isEmpty || !reopenQueue.isEmpty {
                let shouldDefer = StageSwitchRevealPlanner.shouldDeferReopenToBackground(
                    usesLiveAXClient: usesLiveAXClient,
                    hasOnScreenOverride: isWindowOnScreenInWindowServerOverride != nil,
                    hasReopenOverride: openApplicationReopenOverride != nil,
                    overrideFlag: deferPostSwitchReopenToBackgroundOverride
                )
                if shouldDefer {
                    let capturedPreCheck = preCheckSettleCandidates
                    let capturedReopenQueue = reopenQueue
                    let capturedNewlyRestored = Set(newlyRestoredWindowIDs)
                    inFlightPostSwitchReopenSequence = expectedSwitchSequence
                    let revealTask = Task { @MainActor [weak self] in
                        defer {
                            if let self, self.inFlightPostSwitchReopenSequence == expectedSwitchSequence {
                                self.inFlightPostSwitchReopenSequence = nil
                            }
                        }
                        guard let self,
                              !Task.isCancelled,
                              self.switchRequestSequence == expectedSwitchSequence else {
                            return
                        }
                        await self.executePostSwitchSettleAndReopen(
                            preCheckSettleCandidates: capturedPreCheck,
                            initialReopenQueue: capturedReopenQueue,
                            incomingStage: incomingStage,
                            eligibleVisibleSet: eligibleVisibleSet,
                            unhideCandidateWIDs: unhideCandidateWIDs,
                            newlyRestoredWindowIDs: capturedNewlyRestored,
                            resolvedFocused: resolvedFocused,
                            wsSnapshot: wsSnapshot,
                            expectedSwitchSequence: expectedSwitchSequence
                        )
                    }
                    resources.setPostSwitchRevealTask(revealTask)
                } else {
                    await executePostSwitchSettleAndReopen(
                        preCheckSettleCandidates: preCheckSettleCandidates,
                        initialReopenQueue: reopenQueue,
                        incomingStage: incomingStage,
                        eligibleVisibleSet: eligibleVisibleSet,
                        unhideCandidateWIDs: unhideCandidateWIDs,
                        newlyRestoredWindowIDs: Set(newlyRestoredWindowIDs),
                        resolvedFocused: resolvedFocused,
                        wsSnapshot: wsSnapshot,
                        expectedSwitchSequence: expectedSwitchSequence
                    )
                }
            }
        }

        let isLayoutPaused = desktopExposure.isExposureActive
            || nativeSpaceCoordinator.shouldPauseRelayout(forDisplayIdentifier: incomingDisplayUUID)

        let summary = StageSwitchSummary(
            fromStageID: outgoingID,
            toStageID: targetID,
            reason: request.reason,
            stashedWindowCount: stashedCount,
            restoredWindowCount: restoredCount,
            focusedWindowID: resolvedFocused,
            stashMethodUsed: stashMethodUsed,
            degradationReason: degradationReason,
            isLayoutPaused: isLayoutPaused,
            completedAt: now()
        )

        let completedUptime = ProcessInfo.processInfo.systemUptime
        lastSwitchCompletedUptime = completedUptime
        lastSwitchCompletedUptimeByStageID[targetID] = completedUptime
        let hasUnmaterializedIncoming = hasLiveWindowServerVisibilityCheck && unhideCandidateWIDs.contains {
            pendingPostStashMaterializationByWindowID[$0] != nil
        }
        let sweepDelay = hasUnmaterializedIncoming
            ? (postSwitchVerificationDelay ?? .milliseconds(120))
            : postSwitchVerificationDelay
        schedulePostSwitchVerificationSweep(delay: sweepDelay)
        eventsSubject.send(.stageSwitched(summary))
        eventsSubject.send(.stagesUpdated(stages))
        switchSubject.send(summary)
        if hasActiveTransitionCurtain {
            let expectedVisibleWIDs = Set(unhideCandidateWIDs.filter { wid in
                guard windowTracker.window(for: wid)?.isMinimized != true,
                      windowTracker.window(for: wid)?.isFullscreen != true else {
                    return false
                }
                if let pid = resolvedWindowPID(for: wid, in: incomingStage, wsSnapshot: wsSnapshot),
                   selfHidingSuppressedPIDs.contains(pid) {
                    return false
                }
                return true
            })
            let expectedHiddenOrParkedWIDs = Set(newlyStashedWindowIDs).subtracting(eligibleVisibleSet)
            didSignalCurtainCompletion = true
            onDidCompleteSwitchTransition?(
                StageSwitchCurtainCompletionContext(
                    expectedVisibleWindowIDs: expectedVisibleWIDs,
                    expectedHiddenOrParkedWindowIDs: expectedHiddenOrParkedWIDs,
                    hasInFlightReopen: isPostSwitchReopenInFlightForCurrentSwitch,
                    usedEdgePark: liveVisibilityController?.preferEdgeParkOverAppHide == true,
                    dismissImmediately: false
                )
            )
        }
        return .switched(summary)
    }

    private func executePostSwitchSettleAndReopen(
        preCheckSettleCandidates: [SwitchReopenCandidate],
        initialReopenQueue: [SwitchReopenCandidate],
        incomingStage: Stage,
        eligibleVisibleSet: Set<WindowID>,
        unhideCandidateWIDs: Set<WindowID>,
        newlyRestoredWindowIDs: Set<WindowID>,
        resolvedFocused: WindowID?,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry],
        expectedSwitchSequence: UInt64
    ) async {
        guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
        let needsVisibilityCheck = hasLiveWindowServerVisibilityCheck
        let liveAccessibility = windowAccessibility as? WindowAccessibility
        let liveVisibilityController = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater as? LiveWindowVisibilityController
        var reopenQueue = initialReopenQueue

        if !preCheckSettleCandidates.isEmpty {
            let usesLiveAXClient = liveAccessibility?.usesLiveAXClient == true
            let settleDelayMs = (usesLiveAXClient && openApplicationReopenOverride == nil) ? 15 : 45
            try? await Task.sleep(for: .milliseconds(settleDelayMs))
            guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            for candidate in preCheckSettleCandidates {
                if isWindowConfirmedOnScreen(candidate.windowID) {
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: candidate.windowID)
                } else {
                    reopenQueue.append(candidate)
                }
            }
        }

        guard !reopenQueue.isEmpty,
              !Task.isCancelled,
              switchRequestSequence == expectedSwitchSequence else {
            return
        }

        var reopenSentByPID: [pid_t: Bool] = [:]
        for candidate in reopenQueue {
            guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            let reopenSent: Bool
            if let alreadySent = reopenSentByPID[candidate.pid] {
                reopenSent = alreadySent
            } else {
                let sent = await reopenApplicationForOffscreenWindow(candidate.windowID, pid: candidate.pid)
                reopenSentByPID[candidate.pid] = sent
                reopenSent = sent
            }
            guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            if reopenSent, var pendingMat = pendingPostStashMaterializationByWindowID[candidate.windowID] {
                pendingMat.reopenAttemptCount += 1
                pendingMat.lastReopenAttemptUptime = uptimeProvider()
                pendingPostStashMaterializationByWindowID[candidate.windowID] = pendingMat
            }
        }

        if needsVisibilityCheck {
            let anyStillOffscreen = reopenQueue.contains { !isWindowConfirmedOnScreen($0.windowID) }
            if anyStillOffscreen {
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                    if reopenQueue.allSatisfy({ isWindowConfirmedOnScreen($0.windowID) }) {
                        break
                    }
                }
            }
        }

        guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
        let primaryPID = reopenQueue.first(where: \.isPrimaryFocused)?.pid
        var handledPIDs = Set<pid_t>()
        for candidate in reopenQueue where handledPIDs.insert(candidate.pid).inserted {
            guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            if let liveApp = candidate.liveApp {
                if liveApp.isHidden {
                    _ = liveApp.unhide()
                }
                if candidate.pid == primaryPID {
                    NSApp?.yieldActivation(to: liveApp)
                    _ = liveApp.activate()
                    await liveAccessibility?.setApplicationFrontmost(pid: candidate.pid)
                    guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                    liveVisibilityController?.retryDeclinedHidesAfterIncomingActivation()
                }
            }
            let shouldRefreshPID = !needsVisibilityCheck
                || reopenQueue.contains(where: {
                    $0.pid == candidate.pid && isWindowConfirmedOnScreen($0.windowID)
                })
            if shouldRefreshPID {
                await (windowTracker as? WindowTracker)?.refresh(pid: candidate.pid)
                guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            }
        }

        var didReopenNonPrimary = false
        var focusedPrimaryLast = false

        for candidate in reopenQueue {
            guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
            let wid = candidate.windowID
            let becameOnScreen = !needsVisibilityCheck || isWindowConfirmedOnScreen(wid)
            if becameOnScreen {
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
            } else if let pendingMat = pendingPostStashMaterializationByWindowID[wid],
                      pendingMat.reopenAttemptCount >= Self.maxPostStashReopenAttempts {
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
            }

            if pendingSwitchFrameRestorationByWindowID[wid] != nil || newlyRestoredWindowIDs.contains(wid) {
                let shouldRestoreTargetFrame = shouldRestoreFrameOnSwitch?(incomingStage, wid)
                    ?? (incomingStage.mode == .native)
                if shouldRestoreTargetFrame,
                   let savedTargetFrame = preferredRevealFrameProvider?(incomingStage, wid)
                       ?? incomingStage.windowRecords[wid]?.lastKnownFrame?.cgRect,
                   savedTargetFrame.width >= 1,
                   savedTargetFrame.height >= 1 {
                    let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker
                    let monitorBounds = topologyProvider.connectedMonitors().map(\.frame)
                    let boundsOrNil: [CGRect]? = monitorBounds.isEmpty ? nil : monitorBounds
                    let isSavedParked = parker?.isFrameCornerParked(savedTargetFrame, in: boundsOrNil)
                        ?? LiveWindowFrameParker.isFrameCornerParked(savedTargetFrame, in: monitorBounds)
                    if !isSavedParked,
                       let result = try? await windowAccessibility.applyFrame(savedTargetFrame, to: wid, animated: false),
                       result.succeeded {
                        guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                        let applied = result.appliedFrame ?? savedTargetFrame
                        (windowTracker as? WindowTracker)?.recordAppliedFrame(applied, for: wid, emitSnapshotEvent: false)
                        if Self.framesWithinTolerance(applied, savedTargetFrame, tolerance: 4.0),
                           !isFrameParkedOrClamped(applied, savedFrame: savedTargetFrame, parker: parker, monitorBounds: monitorBounds) {
                            pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                        }
                    }
                    guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                }
            }

            if candidate.isPrimaryFocused {
                var focusedAfterReopen = false
                do {
                    try await windowAccessibility.raiseWindow(wid)
                    guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                    try await windowAccessibility.focusWindow(wid)
                    focusedAfterReopen = true
                    focusedPrimaryLast = true
                } catch {
                    focusedAfterReopen = false
                }
                guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                if !focusedAfterReopen {
                    let siblingCandidates = eligibleVisibleSet.filter { otherWID in
                        guard otherWID != wid else { return false }
                        let sibPID = windowTracker.window(for: otherWID)?.pid ?? incomingStage.windowRecords[otherWID]?.pid
                        return sibPID == candidate.pid
                    }
                    if let bestSibling = siblingCandidates.max(by: { lhs, rhs in
                        let lArea = (windowTracker.window(for: lhs)?.frame ?? incomingStage.windowRecords[lhs]?.lastKnownFrame?.cgRect ?? .zero)
                        let rArea = (windowTracker.window(for: rhs)?.frame ?? incomingStage.windowRecords[rhs]?.lastKnownFrame?.cgRect ?? .zero)
                        return (lArea.width * lArea.height) < (rArea.width * rArea.height)
                    }) {
                        try? await windowAccessibility.raiseWindow(bestSibling)
                        guard !Task.isCancelled, switchRequestSequence == expectedSwitchSequence else { return }
                        try? await windowAccessibility.focusWindow(bestSibling)
                        focusedPrimaryLast = true
                    }
                }
            } else {
                didReopenNonPrimary = true
                focusedPrimaryLast = false
                try? await windowAccessibility.raiseWindow(wid)
            }
        }

        if !Task.isCancelled,
           switchRequestSequence == expectedSwitchSequence,
           didReopenNonPrimary,
           !focusedPrimaryLast {
            await reassertPrimaryWindowFocusAfterNonPrimaryReopen(
                primaryWindowID: resolvedFocused,
                in: incomingStage,
                eligibleWindowIDs: unhideCandidateWIDs,
                wsSnapshot: wsSnapshot
            )
        }
    }

    // MARK: - WindowTracker & Exposure Reconciliation

    private func installSubscriptions() {
        let cancellable = Self.subscribeTracker(
            publisher: windowTracker.eventsPublisher,
            resources: resources,
            manager: self
        )
        resources.setTrackerCancellable(cancellable)

        let token = Self.subscribeExposure(
            provider: desktopExposure,
            resources: resources,
            manager: self
        )
        resources.setExposureSubscription(token: token, provider: desktopExposure)

        let spaceToken = Self.subscribeNativeSpace(
            coordinator: nativeSpaceCoordinator,
            resources: resources,
            manager: self
        )
        resources.setNativeSpaceSubscription(token: spaceToken, coordinator: nativeSpaceCoordinator)
    }

    private nonisolated static func subscribeNativeSpace(
        coordinator: any NativeSpaceCoordinating,
        resources: StageManagerResources,
        manager: StageManager
    ) -> UUID {
        coordinator.addTransitionStateObserver { [weak manager, resources] isActive in
            let task = Task { @MainActor [weak manager] in
                guard !Task.isCancelled else { return }
                manager?.handleNativeSpaceTransitionChanged(isActive: isActive)
            }
            resources.setNativeSpaceObserverTask(task)
        }
    }

    private nonisolated static func subscribeTracker(
        publisher: AnyPublisher<WindowInventoryEvent, Never>,
        resources: StageManagerResources,
        manager: StageManager
    ) -> AnyCancellable {
        publisher
            .sink { [weak manager, resources] event in
                let task = Task { @MainActor [weak manager] in
                    guard !Task.isCancelled else { return }
                    manager?.handleTrackerEvent(event)
                }
                resources.setTrackerEventTask(task)
            }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: StageManagerResources,
        manager: StageManager
    ) -> UUID {
        provider.addObserver { [weak manager, resources] isActive in
            let task = Task { @MainActor [weak manager] in
                guard !Task.isCancelled else { return }
                manager?.handleExposureChanged(isActive: isActive)
            }
            resources.setExposureObserverTask(task)
        }
    }

    private func recoverPendingStashedWindowsForActiveStage() throws {
        guard let stashJournal, let activeID = activeStageID else { return }
        let pending = try stashJournal.pendingRescueEntries()
        guard !pending.isEmpty else { return }

        let activeWindows = Set(stage(for: activeID)?.windows ?? [])
        let rescueIDs = pending.compactMap { entry -> WindowID? in
            if entry.stageID == activeID || (entry.stageID == nil && activeWindows.contains(entry.windowID)) {
                return entry.windowID
            }
            return nil
        }

        guard !rescueIDs.isEmpty else { return }
        let nowUptime = uptimeProvider()
        let pendingToRecover = pending.filter { entry in
            rescueIDs.contains(entry.windowID)
                && entry.stashMethod == .miniaturizeHide
                && windowTracker.window(for: entry.windowID)?.isMinimized != true
                && windowTracker.window(for: entry.windowID)?.isFullscreen != true
                && (NSApp == nil || NSRunningApplication(processIdentifier: entry.pid)?.isHidden == true)
        }
        recordPostStashMaterializations(from: pendingToRecover, preExistingUserHiddenPIDs: [])
        for entry in pendingToRecover {
            if var pendingMat = pendingPostStashMaterializationByWindowID[entry.windowID] {
                pendingMat.restoreStartedAtUptime = nowUptime
                pendingPostStashMaterializationByWindowID[entry.windowID] = pendingMat
            }
        }
        syncVisibilityContext(incomingWindowIDs: activeWindows)
        let targetSpace = spaceBridge.activeUserSpaceID(
            forDisplayUUID: resolveDisplayUUID(for: nil, fallbackDisplayKey: activeStage?.primaryDisplayKey)
        )
        _ = try windowStash.restoreWindows(rescueIDs, fallbackTargetSpaceID: targetSpace)
    }

    private func seedInactiveStashedVisibilityEntries() {
        guard let stashJournal,
              let visibilityUpdater = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater,
              let pending = try? stashJournal.pendingRescueEntries() else {
            return
        }
        let pendingIDs = Set(pending.map(\.windowID))
        let activeWindows = Set(activeStage?.windows ?? []).union(activeVisibleWindowIDsAcrossDisplays())
        var activeVisiblePIDs = Set<pid_t>()
        for wid in activeWindows where !pendingIDs.contains(wid) {
            if let pid = windowTracker.window(for: wid)?.pid, pid > 0 {
                activeVisiblePIDs.insert(pid)
                continue
            }
            for stage in stages {
                if let pid = stage.windowRecords[wid]?.pid, pid > 0 {
                    activeVisiblePIDs.insert(pid)
                    break
                }
            }
        }
        var pids: [WindowID: pid_t] = [:]
        var minimizedIDs = Set<WindowID>()
        var seedRecords: [StashedWindowRecord] = []
        for entry in pending where entry.stashMethod == .miniaturizeHide && entry.pid > 0 {
            if let activeID = activeStageID,
               entry.stageID == activeID || (entry.stageID == nil && activeWindows.contains(entry.windowID)) {
                continue
            }
            pids[entry.windowID] = entry.pid
            let isMinimized = activeVisiblePIDs.contains(entry.pid)
                || windowTracker.window(for: entry.windowID)?.isMinimized == true
            if isMinimized {
                minimizedIDs.insert(entry.windowID)
            } else {
                seedRecords.append(entry)
            }
        }
        let filteredSeedRecords = seedRecords.filter { entry in
            windowTracker.window(for: entry.windowID)?.isFullscreen != true
                && (NSApp == nil || NSRunningApplication(processIdentifier: entry.pid)?.isHidden == true)
        }
        if !pids.isEmpty {
            if !filteredSeedRecords.isEmpty {
                recordPostStashMaterializations(from: filteredSeedRecords, preExistingUserHiddenPIDs: [])
            }
            visibilityUpdater.seedStashedWindows(pids, minimizedWindowIDs: minimizedIDs)
        }
    }

    func activeVisibleWindowIDsAcrossDisplays(monitors: [MonitorSnapshot]? = nil) -> Set<WindowID> {
        let connectedMonitors = monitors ?? topologyProvider.connectedMonitors()
        var visible = Set<WindowID>()
        for (displayKey, stageID) in activeStageIDByDisplay {
            guard let stage = stage(for: stageID) else { continue }
            for wid in stage.windows {
                let tracked = windowTracker.window(for: wid)
                let record = stage.windowRecords[wid]
                let resolvedKey: String? = isWindowProtectedByCrossDisplayTransfer(wid)
                    ? (record?.displayKey ?? resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage, monitors: connectedMonitors))
                    : resolvedWindowDisplayKey(tracked: tracked, record: record, stage: stage, monitors: connectedMonitors)
                if resolvedKey == displayKey {
                    visible.insert(wid)
                }
            }
        }
        if let active = activeStage {
            for wid in active.windows {
                let tracked = windowTracker.window(for: wid)
                let record = active.windowRecords[wid]
                if let displayKey = resolvedWindowDisplayKey(tracked: tracked, record: record, stage: active, monitors: connectedMonitors) {
                    if activeStageIDByDisplay[displayKey] == nil {
                        visible.insert(wid)
                    }
                } else {
                    visible.insert(wid)
                }
            }
        }
        for win in windowTracker.windows where isWindowOnPinnedDisplay(tracked: win, record: nil, monitors: connectedMonitors) {
            visible.insert(win.windowID)
        }
        return visible
    }

    func syncVisibilityContext(incomingWindowIDs: Set<WindowID>) {
        guard let visibilityUpdater = (windowStash as? WindowSpaceStash)?.visibilityContextUpdater else {
            return
        }
        var resolvedIncoming = incomingWindowIDs
        var pidMap: [WindowID: pid_t] = [:]
        for win in windowTracker.windows {
            if win.pid > 0 {
                pidMap[win.windowID] = win.pid
            }
            if policy.isWindowSharedAcrossStages(win) {
                resolvedIncoming.insert(win.windowID)
            }
        }
        for stage in stages {
            for (wid, rec) in stage.windowRecords where rec.pid > 0 && pidMap[wid] == nil {
                pidMap[wid] = rec.pid
            }
        }
        visibilityUpdater.prepareTransition(incomingWindowIDs: resolvedIncoming, windowPIDs: pidMap)
    }

    private func handleTrackerEvent(_ event: WindowInventoryEvent) {
        switch event {
        case let .snapshotUpdated(trackedWindows):
            try? reconcileTrackedWindows(trackedWindows, focusedWindowID: windowTracker.focusedWindowID)
        case let .windowAdded(tracked):
            try? handleWindowAddedOrUpdated(tracked)
        case let .windowUpdated(tracked):
            try? handleWindowAddedOrUpdated(tracked)
        case let .windowClosed(tracked):
            try? handleWindowClosed(tracked.windowID)
        case let .focusedWindowChanged(windowID):
            try? handleFocusedWindowChanged(windowID)
        }
    }

    private func activeOwnerStageIndex(for tracked: TrackedWindow) -> Int? {
        if let displayKey = resolvedDisplayKey(for: tracked),
           let displayActiveID = activeStageIDByDisplay[displayKey],
           let idx = stages.firstIndex(where: { $0.id == displayActiveID && $0.windows.contains(tracked.windowID) }) {
            return idx
        }
        if let activeID = activeStageID,
           let idx = stages.firstIndex(where: { $0.id == activeID && $0.windows.contains(tracked.windowID) }) {
            return idx
        }
        return stages.firstIndex(where: { $0.windows.contains(tracked.windowID) })
    }

    private func resolvedDisplayKeyFromDisplayID(_ tracked: TrackedWindow) -> String? {
        guard let displayID = tracked.displayID else { return nil }
        return topologyProvider.connectedMonitors().first(where: { $0.displayID == displayID })?.stableKey
    }

    private func resolvedDisplayKey(for tracked: TrackedWindow) -> String? {
        if let key = tracked.displayStableKey, !key.isEmpty {
            return key
        }
        return resolvedDisplayKeyFromDisplayID(tracked)
    }

    private func isStageVisibleForWindow(_ stage: Stage, tracked: TrackedWindow) -> Bool {
        if let displayKey = resolvedDisplayKey(for: tracked),
           let displayActiveID = activeStageIDByDisplay[displayKey] {
            return stage.id == displayActiveID
        }
        return stage.id == activeStageID
    }

    private func visibleActiveStageIndex(for windowID: WindowID, tracked: TrackedWindow?) -> Int? {
        let displayKey = tracked.flatMap { resolvedDisplayKey(for: $0) }
        if let candidateID = displayKey.flatMap({ activeStageID(forDisplayKey: $0) }) ?? activeStageID,
           let idx = stages.firstIndex(where: { $0.id == candidateID && $0.windows.contains(windowID) }),
           tracked.map({ isStageVisibleForWindow(stages[idx], tracked: $0) }) ?? true {
            return idx
        }
        for displayActiveID in activeStageIDByDisplay.values {
            guard let idx = stages.firstIndex(where: { $0.id == displayActiveID && $0.windows.contains(windowID) }) else {
                continue
            }
            if let tracked {
                if isStageVisibleForWindow(stages[idx], tracked: tracked) {
                    return idx
                }
            } else {
                let recKey = stages[idx].windowRecords[windowID]?.displayKey ?? stages[idx].primaryDisplayKey
                if let recKey, activeStageID(forDisplayKey: recKey) == displayActiveID {
                    return idx
                }
            }
        }
        return nil
    }

    private func reconcileTrackedWindows(
        _ trackedWindows: [TrackedWindow],
        focusedWindowID: WindowID?
    ) throws {
        let timestamp = now()
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        let pendingEntriesByID = Dictionary(
            pendingEntries.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let stashedIDs = Set(pendingEntriesByID.keys)
        var leakedInactivePairs: [(tracked: TrackedWindow, stage: Stage, stashedEntry: StashedWindowRecord?, forceAllowFocused: Bool, bypassSwitchGrace: Bool)] = []
        let manageableWindows = trackedWindows.filter { policy.shouldManageWindow($0) }
        let didCheckNativeFS = !nativeSpaceCoordinator.isSpaceTransitionActive
        let nativeFSIDs: Set<WindowID>
        if !didCheckNativeFS {
            nativeFSIDs = []
        } else {
            let nonAXFullscreenIDs = manageableWindows.filter { !$0.isFullscreen }.map(\.windowID)
            nativeFSIDs = nonAXFullscreenIDs.isEmpty
                ? []
                : nativeSpaceCoordinator.nativeFullScreenWindowIDs(in: nonAXFullscreenIDs)
        }
        var cachedPeerProcessInfos: [(pid: pid_t, bundleID: String, launchDate: Date)]?
        let connectedMonitors = topologyProvider.connectedMonitors()
        var cachedActiveVisible = activeVisibleWindowIDsAcrossDisplays(monitors: connectedMonitors)
        var didMutate = false

        for tracked in manageableWindows {
            if tracked.isFullscreen || nativeFSIDs.contains(tracked.windowID) {
                let containingIDs = stagesContaining(windowID: tracked.windowID).map(\.id)
                if !containingIDs.isEmpty {
                    let wasAllStages = showInAllStagesWindowIDs.contains(tracked.windowID)
                    fullscreenDetachedOriginStageByWindowID[tracked.windowID] = (containingIDs, wasAllStages)
                    try? stageStore.setFullscreenDetachedOrigin(
                        windowID: tracked.windowID,
                        origin: FullscreenDetachedOriginRecord(stageIDs: containingIDs, showInAllStages: wasAllStages)
                    )
                    detachedWindowOriginByID.removeValue(forKey: tracked.windowID)
                    showInAllStagesWindowIDs.remove(tracked.windowID)
                    for idx in stages.indices where stages[idx].windows.contains(tracked.windowID) {
                        let ownerID = stages[idx].id
                        if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                            try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: ownerID)
                            try stageStore.updateFocusAndZOrder(
                                stageID: ownerID,
                                focusedWindowID: stages[idx].focusedWindowID,
                                zOrderWindowIDs: stages[idx].zOrderWindowIDs
                            )
                            didMutate = true
                        }
                    }
                    OpenStageLog.stage.info(
                        "Detached window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) from \(containingIDs.count) stage(s) as native fullscreen during reconcile (axFS=\(tracked.isFullscreen))."
                    )
                }
                continue
            }
            var record = Stage.identityRecord(from: tracked)
            if let ownerIdx = activeOwnerStageIndex(for: tracked) {
                if fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID) != nil {
                    try? stageStore.setFullscreenDetachedOrigin(windowID: tracked.windowID, origin: nil)
                }
                detachedWindowOriginByID.removeValue(forKey: tracked.windowID)
                let ownerIsVisible = isStageVisibleForWindow(stages[ownerIdx], tracked: tracked)
                let oldOwnerRecord = stages[ownerIdx].windowRecords[tracked.windowID]
                record = preservedSafeRecordFrame(
                    newRecord: record,
                    oldRecord: oldOwnerRecord,
                    ownerStageID: stages[ownerIdx].id,
                    isStashedOrHiddenOwner: stashedIDs.contains(tracked.windowID) || !ownerIsVisible
                )
                if oldOwnerRecord != record {
                    stages[ownerIdx].windowRecords[tracked.windowID] = record
                    stages[ownerIdx].updatedAt = timestamp
                    didMutate = true
                    if let persistFrame = record.lastKnownFrame,
                       oldOwnerRecord?.lastKnownFrame != persistFrame || oldOwnerRecord?.displayKey != record.displayKey {
                        try? stageStore.updateWindowFrame(
                            windowID: tracked.windowID,
                            inStageID: stages[ownerIdx].id,
                            frame: persistFrame,
                            displayKey: record.displayKey
                        )
                    }
                }
                for otherIdx in stages.indices where otherIdx != ownerIdx && stages[otherIdx].windows.contains(tracked.windowID) {
                    if let existingOther = stages[otherIdx].windowRecords[tracked.windowID] {
                        var refreshed = record
                        refreshed.lastKnownFrame = existingOther.lastKnownFrame
                        refreshed.displayKey = existingOther.displayKey ?? record.displayKey
                        if existingOther != refreshed {
                            stages[otherIdx].windowRecords[tracked.windowID] = refreshed
                            stages[otherIdx].updatedAt = timestamp
                            didMutate = true
                            if let persistFrame = refreshed.lastKnownFrame,
                               existingOther.lastKnownFrame != persistFrame || existingOther.displayKey != refreshed.displayKey {
                                try? stageStore.updateWindowFrame(
                                    windowID: tracked.windowID,
                                    inStageID: stages[otherIdx].id,
                                    frame: persistFrame,
                                    displayKey: refreshed.displayKey
                                )
                            }
                        }
                    }
                }
                if ownerIsVisible {
                    handleActiveOwnerFrameSettlementIfNeeded(tracked: tracked, owningStage: stages[ownerIdx])
                }
                let canForceFocusedLeakRecapture = shouldForceRecaptureFocusedLeak(
                    tracked: tracked,
                    stashedEntry: pendingEntriesByID[tracked.windowID],
                    precomputedActiveVisible: cachedActiveVisible
                )
                if !ownerIsVisible && ((!tracked.isFocused && focusedWindowID != tracked.windowID) || canForceFocusedLeakRecapture) {
                    leakedInactivePairs.append((tracked, stages[ownerIdx], pendingEntriesByID[tracked.windowID], false, false))
                }
            } else {
                let remembered = fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID)
                if remembered != nil {
                    try? stageStore.setFullscreenDetachedOrigin(windowID: tracked.windowID, origin: nil)
                }
                let bypassTarget = consumeAppRoutingBypassStageID(for: tracked, at: timestamp)
                let routedTarget = (bypassTarget == nil) ? policy.preferredStageTarget(for: tracked, stages: stages) : nil
                let detachedOrigin = consumeDetachedWindowOrigin(
                    for: tracked,
                    allowRestore: bypassTarget == nil && routedTarget == nil && remembered == nil
                )
                let multiStageOrigin = remembered ?? detachedOrigin
                if let multiStageOrigin,
                   (multiStageOrigin.showInAllStages || multiStageOrigin.stageIDs.count > 1) {
                    let validRemembered = multiStageOrigin.stageIDs.filter { sid in stages.contains { $0.id == sid } }
                    let targetIDs = multiStageOrigin.showInAllStages ? stages.map(\.id) : validRemembered
                    if !targetIDs.isEmpty {
                        if multiStageOrigin.showInAllStages {
                            showInAllStagesWindowIDs.insert(tracked.windowID)
                        }
                        for tid in targetIDs {
                            if let idx = stages.firstIndex(where: { $0.id == tid }) {
                                stages[idx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                            }
                        }
                        try stageStore.setWindowStages(record, stageIDs: targetIDs, showInAllStages: multiStageOrigin.showInAllStages)
                        for tid in targetIDs {
                            if let idx = stages.firstIndex(where: { $0.id == tid }) {
                                try stageStore.updateFocusAndZOrder(
                                    stageID: tid,
                                    focusedWindowID: stages[idx].focusedWindowID,
                                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                                )
                            }
                        }
                        didMutate = true
                        continue
                    }
                }
                let displayActiveID = resolvedDisplayKey(for: tracked).flatMap { activeStageID(forDisplayKey: $0) } ?? activeStageID
                let validRememberedTarget = remembered?.stageIDs.first.flatMap { sid in
                    stages.contains(where: { $0.id == sid }) ? sid : nil
                }
                let validDetachedTarget = (validRememberedTarget == nil)
                    ? detachedOrigin?.stageIDs.first
                    : nil
                let siblingTargetID = (bypassTarget == nil && routedTarget == nil && validRememberedTarget == nil && validDetachedTarget == nil)
                    ? inactiveSiblingOwnerStageID(for: tracked, focusedWindowID: focusedWindowID)
                    : nil
                let recentClosedTargetID = (bypassTarget == nil && routedTarget == nil && validRememberedTarget == nil && validDetachedTarget == nil && siblingTargetID == nil)
                    ? recentClosedOriginStageID(for: tracked, focusedWindowID: focusedWindowID)
                    : nil
                let historicalResolution: (stageID: StageID, signal: String, isBatchCluster: Bool)?
                if bypassTarget == nil
                    && routedTarget == nil
                    && validRememberedTarget == nil
                    && validDetachedTarget == nil
                    && siblingTargetID == nil
                    && recentClosedTargetID == nil {
                    let peers: [(pid: pid_t, bundleID: String, launchDate: Date)]
                    if let existing = cachedPeerProcessInfos {
                        peers = existing
                    } else {
                        let collected = collectPeerProcessLaunchInfos(candidateWindows: trackedWindows, nowDate: timestamp)
                        cachedPeerProcessInfos = collected
                        peers = collected
                    }
                    historicalResolution = historicalUnsolicitedRelaunchStageID(
                        for: tracked,
                        peerProcessInfos: peers,
                        nowDate: timestamp
                    )
                } else {
                    historicalResolution = nil
                }
                let historicalTargetID = historicalResolution?.stageID
                let priorHistoricalBeforeAssign = normalizedOriginBundleID(tracked.bundleIdentifier).flatMap { historicalStageByBundleID[$0] }
                if let targetID = bypassTarget
                    ?? routedTarget
                    ?? validRememberedTarget
                    ?? validDetachedTarget
                    ?? siblingTargetID
                    ?? recentClosedTargetID
                    ?? historicalTargetID
                    ?? displayActiveID,
                   let targetIdx = stages.firstIndex(where: { $0.id == targetID }) {
                    stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                    try stageStore.assignWindow(record, toStageID: targetID, zIndex: nil)
                    let targetIsVisible = isStageVisibleForWindow(stages[targetIdx], tracked: tracked)
                    let isFocusedWindow = tracked.isFocused || focusedWindowID == tracked.windowID
                    if targetIsVisible && isFocusedWindow {
                        stages[targetIdx].recordFocus(
                            tracked.windowID,
                            displayKey: tracked.displayStableKey,
                            timestamp: timestamp
                        )
                    }
                    try stageStore.updateFocusAndZOrder(
                        stageID: targetID,
                        focusedWindowID: stages[targetIdx].focusedWindowID,
                        zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
                    )
                    didMutate = true
                    if let historicalResolution, targetID == historicalTargetID {
                        finalizeHistoricalUnsolicitedRoute(
                            tracked: tracked,
                            resolution: historicalResolution,
                            targetIdx: targetIdx,
                            pendingEntriesByID: pendingEntriesByID,
                            nowDate: timestamp,
                            leakedInactivePairs: &leakedInactivePairs,
                            didMutate: &didMutate
                        )
                    } else if targetID == displayActiveID,
                              bypassTarget == nil,
                              routedTarget == nil,
                              validRememberedTarget == nil,
                              validDetachedTarget == nil,
                              siblingTargetID == nil,
                              recentClosedTargetID == nil {
                        recordFallbackAutoAssignedLaunch(
                            tracked: tracked,
                            targetStageID: targetID,
                            priorHistorical: priorHistoricalBeforeAssign,
                            nowDate: timestamp
                        )
                    } else if let bid = normalizedOriginBundleID(tracked.bundleIdentifier) {
                        syncHistoricalStageAffinitiesFromStages(forBundleID: bid, at: timestamp, overwriteExistingSameTarget: false)
                    }
                    if targetID == validRememberedTarget || targetID == validDetachedTarget {
                        let source = (targetID == validRememberedTarget) ? "fullscreenOrigin" : "detachedWindowOrigin"
                        OpenStageLog.stage.info(
                            "Restored window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) to stage \(targetID.rawValue.uuidString.prefix(8)) via \(source) during reconcile."
                        )
                        if !targetIsVisible && (!isFocusedWindow || isInactiveFocusStealIsolationActive) {
                            leakedInactivePairs.append((tracked, stages[targetIdx], pendingEntriesByID[tracked.windowID], false, false))
                        }
                    } else if !targetIsVisible && (siblingTargetID == targetID || recentClosedTargetID == targetID || historicalTargetID == targetID) {
                        let immediateRoute = (recentClosedTargetID == targetID || historicalTargetID == targetID)
                        leakedInactivePairs.append((tracked, stages[targetIdx], pendingEntriesByID[tracked.windowID], immediateRoute, immediateRoute))
                    }
                }
            }
        }

        if let focusedWindowID {
            let trackedFocused = trackedWindows.first(where: { $0.windowID == focusedWindowID })
                ?? windowTracker.window(for: focusedWindowID)
            if let activeIdx = visibleActiveStageIndex(for: focusedWindowID, tracked: trackedFocused),
               stages[activeIdx].focusedWindowID != focusedWindowID,
               !shouldSuppressPassiveFocusRecord(
                   for: focusedWindowID,
                   inStageIndex: activeIdx,
                   tracked: trackedFocused
               ) {
                let targetStageID = stages[activeIdx].id
                let displayKey = trackedFocused?.displayStableKey
                    ?? stages[activeIdx].windowRecords[focusedWindowID]?.displayKey
                stages[activeIdx].recordFocus(focusedWindowID, displayKey: displayKey, timestamp: timestamp)
                try stageStore.updateFocusAndZOrder(
                    stageID: targetStageID,
                    focusedWindowID: stages[activeIdx].focusedWindowID,
                    zOrderWindowIDs: stages[activeIdx].zOrderWindowIDs
                )
                didMutate = true
            }
        }

        if didMutate {
            eventsSubject.send(.stagesUpdated(stages))
        }
        guard !leakedInactivePairs.isEmpty else { return }
        if didMutate {
            cachedActiveVisible = activeVisibleWindowIDsAcrossDisplays(monitors: connectedMonitors)
        }
        let usesLiveHostServices = NSApp != nil && ((windowAccessibility as? WindowAccessibility)?.usesLiveAXClient == true)
        let onScreenSnapshot: OnScreenWindowServerSnapshot? = usesLiveHostServices
            ? Self.captureOnScreenWindowServerSnapshot()
            : nil
        var overlayByPID: [pid_t: Bool] = [:]
        for leaked in leakedInactivePairs {
            let hasOverlay: Bool
            if let cached = overlayByPID[leaked.tracked.pid] {
                hasOverlay = cached
            } else {
                let val = hasActiveOrRecentOverlayWindow(
                    forPID: leaked.tracked.pid,
                    precomputedElevatedEntries: onScreenSnapshot?.elevatedEntries
                )
                overlayByPID[leaked.tracked.pid] = val
                hasOverlay = val
            }
            stashLeakedInactiveWindowIfNeeded(
                leaked.tracked,
                owningStage: leaked.stage,
                stashedEntry: leaked.stashedEntry,
                forceAllowFocused: leaked.forceAllowFocused,
                bypassSwitchGrace: leaked.bypassSwitchGrace,
                wsSnapshot: onScreenSnapshot?.layerZeroByWindowID,
                precomputedElevatedEntries: onScreenSnapshot?.elevatedEntries,
                precomputedHasOverlay: hasOverlay,
                precomputedMonitors: connectedMonitors,
                precomputedActiveVisible: cachedActiveVisible,
                knownNotNativeFullscreen: didCheckNativeFS
            )
        }
    }

    private func handleWindowAddedOrUpdated(_ tracked: TrackedWindow) throws {
        guard policy.shouldManageWindow(tracked) else { return }
        let timestamp = now()
        if shouldDetachAsNativeFullscreen(tracked) {
            // Native fullscreen apps occupy their own macOS Space and must stay Stage-independent
            // (never belonging exclusively to one Stage or pulling focus back to an inactive Stage).
            let containingIDs = stagesContaining(windowID: tracked.windowID).map(\.id)
            if !containingIDs.isEmpty {
                let wasAllStages = showInAllStagesWindowIDs.contains(tracked.windowID)
                fullscreenDetachedOriginStageByWindowID[tracked.windowID] = (containingIDs, wasAllStages)
                try? stageStore.setFullscreenDetachedOrigin(
                    windowID: tracked.windowID,
                    origin: FullscreenDetachedOriginRecord(stageIDs: containingIDs, showInAllStages: wasAllStages)
                )
                detachedWindowOriginByID.removeValue(forKey: tracked.windowID)
                showInAllStagesWindowIDs.remove(tracked.windowID)
                var didDetach = false
                for idx in stages.indices where stages[idx].windows.contains(tracked.windowID) {
                    let ownerID = stages[idx].id
                    if stages[idx].removeWindow(tracked.windowID, timestamp: timestamp) {
                        try stageStore.removeWindow(windowID: tracked.windowID, fromStageID: ownerID)
                        try stageStore.updateFocusAndZOrder(
                            stageID: ownerID,
                            focusedWindowID: stages[idx].focusedWindowID,
                            zOrderWindowIDs: stages[idx].zOrderWindowIDs
                        )
                        didDetach = true
                    }
                }
                if didDetach {
                    OpenStageLog.stage.info(
                        "Detached window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) from \(containingIDs.count) stage(s) as native fullscreen (axFS=\(tracked.isFullscreen))."
                    )
                    eventsSubject.send(.stagesUpdated(stages))
                }
            }
            return
        }
        let remembered = fullscreenDetachedOriginStageByWindowID.removeValue(forKey: tracked.windowID)
        if remembered != nil {
            try? stageStore.setFullscreenDetachedOrigin(windowID: tracked.windowID, origin: nil)
        }
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        let pendingEntriesByID = Dictionary(
            pendingEntries.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let stashedIDs = Set(pendingEntriesByID.keys)
        var record = Stage.identityRecord(from: tracked)

        if let ownerIdx = activeOwnerStageIndex(for: tracked) {
            detachedWindowOriginByID.removeValue(forKey: tracked.windowID)
            let ownerID = stages[ownerIdx].id
            let oldRecord = stages[ownerIdx].windowRecords[tracked.windowID]
            let isCurrentlyStashed = stashedIDs.contains(tracked.windowID)
            let ownerIsVisible = isStageVisibleForWindow(stages[ownerIdx], tracked: tracked)
            record = preservedSafeRecordFrame(
                newRecord: record,
                oldRecord: oldRecord,
                ownerStageID: ownerID,
                isStashedOrHiddenOwner: isCurrentlyStashed || !ownerIsVisible
            )
            stages[ownerIdx].windowRecords[tracked.windowID] = record
            stages[ownerIdx].updatedAt = timestamp
            if !isCurrentlyStashed && ownerIsVisible,
               let rect = record.lastKnownFrame,
               oldRecord?.lastKnownFrame != rect || oldRecord?.displayKey != record.displayKey {
                try stageStore.updateWindowFrame(
                    windowID: tracked.windowID,
                    inStageID: ownerID,
                    frame: rect,
                    displayKey: record.displayKey
                )
            }
            for otherIdx in stages.indices where otherIdx != ownerIdx && stages[otherIdx].windows.contains(tracked.windowID) {
                if let existingOther = stages[otherIdx].windowRecords[tracked.windowID] {
                    var refreshed = record
                    refreshed.lastKnownFrame = existingOther.lastKnownFrame
                    refreshed.displayKey = existingOther.displayKey ?? record.displayKey
                    if existingOther != refreshed {
                        stages[otherIdx].windowRecords[tracked.windowID] = refreshed
                        stages[otherIdx].updatedAt = timestamp
                    }
                }
            }
            if tracked.isFocused
                && ownerIsVisible
                && stages[ownerIdx].focusedWindowID != tracked.windowID
                && !shouldSuppressPassiveFocusRecord(
                    for: tracked.windowID,
                    inStageIndex: ownerIdx,
                    tracked: tracked
                ) {
                stages[ownerIdx].recordFocus(tracked.windowID, displayKey: tracked.displayStableKey, timestamp: timestamp)
                try stageStore.updateFocusAndZOrder(
                    stageID: ownerID,
                    focusedWindowID: stages[ownerIdx].focusedWindowID,
                    zOrderWindowIDs: stages[ownerIdx].zOrderWindowIDs
                )
            }
            eventsSubject.send(.stagesUpdated(stages))
            if ownerIsVisible {
                handleActiveOwnerFrameSettlementIfNeeded(tracked: tracked, owningStage: stages[ownerIdx])
            }
            let canForceFocusedLeakRecapture = shouldForceRecaptureFocusedLeak(
                tracked: tracked,
                stashedEntry: pendingEntriesByID[tracked.windowID]
            )
            if !ownerIsVisible && ((!tracked.isFocused && windowTracker.focusedWindowID != tracked.windowID) || canForceFocusedLeakRecapture) {
                stashLeakedInactiveWindowIfNeeded(
                    tracked,
                    owningStage: stages[ownerIdx],
                    stashedEntry: pendingEntriesByID[tracked.windowID]
                )
            }
            return
        }

        let bypassTargetID = consumeAppRoutingBypassStageID(for: tracked, at: timestamp)
        let routedTargetID = (bypassTargetID == nil)
            ? policy.preferredStageTarget(for: tracked, stages: stages)
            : nil
        let detachedOrigin = consumeDetachedWindowOrigin(
            for: tracked,
            allowRestore: bypassTargetID == nil && routedTargetID == nil && remembered == nil
        )
        let multiStageOrigin = remembered ?? detachedOrigin
        if let multiStageOrigin, (multiStageOrigin.showInAllStages || multiStageOrigin.stageIDs.count > 1) {
            let validRemembered = multiStageOrigin.stageIDs.filter { sid in stages.contains { $0.id == sid } }
            let targetIDs = multiStageOrigin.showInAllStages ? stages.map(\.id) : validRemembered
            if !targetIDs.isEmpty {
                if multiStageOrigin.showInAllStages {
                    showInAllStagesWindowIDs.insert(tracked.windowID)
                }
                for tid in targetIDs {
                    if let idx = stages.firstIndex(where: { $0.id == tid }) {
                        stages[idx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
                    }
                }
                try stageStore.setWindowStages(record, stageIDs: targetIDs, showInAllStages: multiStageOrigin.showInAllStages)
                for tid in targetIDs {
                    if let idx = stages.firstIndex(where: { $0.id == tid }) {
                        try stageStore.updateFocusAndZOrder(
                            stageID: tid,
                            focusedWindowID: stages[idx].focusedWindowID,
                            zOrderWindowIDs: stages[idx].zOrderWindowIDs
                        )
                    }
                }
                eventsSubject.send(.stagesUpdated(stages))
                return
            }
        }

        let validRememberedTargetID = remembered?.stageIDs.first.flatMap { sid in
            stages.contains(where: { $0.id == sid }) ? sid : nil
        }
        let validDetachedTargetID = (validRememberedTargetID == nil)
            ? detachedOrigin?.stageIDs.first
            : nil
        let siblingTargetID = (bypassTargetID == nil && routedTargetID == nil && validRememberedTargetID == nil && validDetachedTargetID == nil)
            ? inactiveSiblingOwnerStageID(for: tracked, focusedWindowID: windowTracker.focusedWindowID)
            : nil
        let recentClosedTargetID = (bypassTargetID == nil && routedTargetID == nil && validRememberedTargetID == nil && validDetachedTargetID == nil && siblingTargetID == nil)
            ? recentClosedOriginStageID(for: tracked, focusedWindowID: windowTracker.focusedWindowID)
            : nil
        let peerProcessInfos = (bypassTargetID == nil && routedTargetID == nil && validRememberedTargetID == nil && validDetachedTargetID == nil && siblingTargetID == nil && recentClosedTargetID == nil)
            ? collectPeerProcessLaunchInfos(candidateWindows: windowTracker.windows + [tracked], nowDate: timestamp)
            : []
        let historicalResolution = (bypassTargetID == nil && routedTargetID == nil && validRememberedTargetID == nil && validDetachedTargetID == nil && siblingTargetID == nil && recentClosedTargetID == nil)
            ? historicalUnsolicitedRelaunchStageID(for: tracked, peerProcessInfos: peerProcessInfos, nowDate: timestamp)
            : nil
        let historicalTargetID = historicalResolution?.stageID
        let priorHistoricalBeforeAssign = normalizedOriginBundleID(tracked.bundleIdentifier).flatMap { historicalStageByBundleID[$0] }
        let displayActiveID = resolvedDisplayKey(for: tracked).flatMap { activeStageID(forDisplayKey: $0) } ?? activeStageID
        guard let targetID = bypassTargetID
                ?? routedTargetID
                ?? validRememberedTargetID
                ?? validDetachedTargetID
                ?? siblingTargetID
                ?? recentClosedTargetID
                ?? historicalTargetID
                ?? displayActiveID,
              let targetIdx = stages.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        stages[targetIdx].upsertWindow(tracked.windowID, record: record, timestamp: timestamp)
        try stageStore.assignWindow(record, toStageID: targetID, zIndex: nil)
        let isTargetVisibleOnWindowDisplay = (targetID == displayActiveID)
            || (activeStageIDByDisplay.values.contains(targetID) && isStageVisibleForWindow(stages[targetIdx], tracked: tracked))
        if tracked.isFocused && isTargetVisibleOnWindowDisplay {
            stages[targetIdx].recordFocus(tracked.windowID, displayKey: tracked.displayStableKey, timestamp: timestamp)
        }
        try stageStore.updateFocusAndZOrder(
            stageID: targetID,
            focusedWindowID: stages[targetIdx].focusedWindowID,
            zOrderWindowIDs: stages[targetIdx].zOrderWindowIDs
        )
        var retroactiveLeaks: [(tracked: TrackedWindow, stage: Stage, stashedEntry: StashedWindowRecord?, forceAllowFocused: Bool, bypassSwitchGrace: Bool)] = []
        var retroactiveMoved = false
        if let historicalResolution, targetID == historicalTargetID {
            finalizeHistoricalUnsolicitedRoute(
                tracked: tracked,
                resolution: historicalResolution,
                targetIdx: targetIdx,
                pendingEntriesByID: pendingEntriesByID,
                nowDate: timestamp,
                leakedInactivePairs: &retroactiveLeaks,
                didMutate: &retroactiveMoved
            )
        } else if targetID == displayActiveID,
                  bypassTargetID == nil,
                  routedTargetID == nil,
                  validRememberedTargetID == nil,
                  validDetachedTargetID == nil,
                  siblingTargetID == nil,
                  recentClosedTargetID == nil {
            recordFallbackAutoAssignedLaunch(
                tracked: tracked,
                targetStageID: targetID,
                priorHistorical: priorHistoricalBeforeAssign,
                nowDate: timestamp
            )
        } else if let bid = normalizedOriginBundleID(tracked.bundleIdentifier) {
            syncHistoricalStageAffinitiesFromStages(forBundleID: bid, at: timestamp, overwriteExistingSameTarget: false)
        }
        eventsSubject.send(.stagesUpdated(stages))

        // Real App Routing execution (P1-6): when a routing rule directs a newly created window
        // to an inactive Stage, either follow to that Stage or stash the window out of the active Stage.
        if let routedTargetID, !isTargetVisibleOnWindowDisplay {
            if followOnRuleRoute {
                let routedWID = tracked.windowID
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let scope = self.recommendedWindowFocusSwitchScope(forWindowID: routedWID, inStageID: routedTargetID)
                    _ = try? await self.switchToStage(routedTargetID, scope: scope, reason: .userAction)
                }
            } else {
                // Ensure LiveWindowVisibilityController knows which windows remain visible on active Stage(s)
                // plus the routed window's PID so apps sharing windows across stages are minimized per-window
                // instead of hiding the entire active application.
                var activeVisibleWindowIDs = activeVisibleWindowIDsAcrossDisplays()
                activeVisibleWindowIDs.remove(tracked.windowID)
                syncVisibilityContext(incomingWindowIDs: activeVisibleWindowIDs)

                let displayUUID = resolveDisplayUUID(
                    for: tracked,
                    fallbackDisplayKey: tracked.displayStableKey ?? stages[targetIdx].primaryDisplayKey
                )
                let req = StashWindowRequest(
                    windowID: tracked.windowID,
                    pid: tracked.pid,
                    bundleIdentifier: tracked.bundleIdentifier,
                    stageID: routedTargetID,
                    displayUUID: displayUUID,
                    originalFrame: PersistedRect(tracked.frame)
                )
                let preExistingUserHiddenPIDs = computePreExistingUserHiddenPIDs(for: [req])
                if let stashResult = try? windowStash.stashWindows([req]) {
                    recordPostStashMaterializations(from: stashResult.records, preExistingUserHiddenPIDs: preExistingUserHiddenPIDs)
                }
            }
        } else if (targetID == validRememberedTargetID || targetID == validDetachedTargetID) {
            let source = (targetID == validRememberedTargetID) ? "fullscreenOrigin" : "detachedWindowOrigin"
            OpenStageLog.stage.info(
                "Restored window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) to stage \(targetID.rawValue.uuidString.prefix(8)) via \(source)."
            )
            let isFocusedWindow = tracked.isFocused || windowTracker.focusedWindowID == tracked.windowID
            if !isTargetVisibleOnWindowDisplay && (!isFocusedWindow || isInactiveFocusStealIsolationActive) {
                stashLeakedInactiveWindowIfNeeded(
                    tracked,
                    owningStage: stages[targetIdx],
                    stashedEntry: pendingEntriesByID[tracked.windowID]
                )
            }
        } else if (siblingTargetID != nil || recentClosedTargetID != nil || historicalTargetID != nil) && !isTargetVisibleOnWindowDisplay {
            let immediateRoute = (recentClosedTargetID == targetID || historicalTargetID == targetID)
            stashLeakedInactiveWindowIfNeeded(
                tracked,
                owningStage: stages[targetIdx],
                stashedEntry: pendingEntriesByID[tracked.windowID],
                forceAllowFocused: immediateRoute,
                bypassSwitchGrace: immediateRoute
            )
        }
        for leaked in retroactiveLeaks {
            stashLeakedInactiveWindowIfNeeded(
                leaked.tracked,
                owningStage: leaked.stage,
                stashedEntry: leaked.stashedEntry,
                forceAllowFocused: leaked.forceAllowFocused,
                bypassSwitchGrace: leaked.bypassSwitchGrace
            )
        }
    }

    var isInactiveFocusStealIsolationActive: Bool {
        isolateInactiveAppFocusSteals && !(hasRecentUserSystemChromeClickProvider?() ?? false)
    }

    private func isUserOpenedNewDocumentWindow(_ tracked: TrackedWindow, focusedWindowID: WindowID?) -> Bool {
        let subrole = tracked.fingerprint.subrole
        let isStandardWindow = (subrole == nil || subrole == kAXStandardWindowSubrole)
            && !tracked.isMinimized
            && tracked.frame.width >= 120
            && tracked.frame.height >= 80
        if hasRecentUserInitiatedOpen(forPID: tracked.pid), isStandardWindow {
            return true
        }
        guard tracked.isFocused || focusedWindowID == tracked.windowID else {
            return false
        }
        if hasRecentUserInitiatedOpen(forPID: tracked.pid) {
            return true
        }
        if let docURL = tracked.documentURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !docURL.isEmpty {
            return subrole == nil || subrole == kAXStandardWindowSubrole
        }
        return false
    }

    /// Routes a secondary/background window (e.g. background modal, auxiliary sheet, or isolated inactive-app focus steal)
    /// back to an inactive Stage already owning its PID so it cannot pollute the active Stage.
    private func inactiveSiblingOwnerStageID(for tracked: TrackedWindow, focusedWindowID: WindowID?) -> StageID? {
        guard tracked.pid > 0 else {
            return nil
        }
        if isUserOpenedNewDocumentWindow(tracked, focusedWindowID: focusedWindowID) {
            return nil
        }
        let allowFocusedInactiveRoute = isInactiveFocusStealIsolationActive
            && !wasPIDRecentlyUnhiddenByOpenStage(tracked.pid, within: 1.5)
        if !allowFocusedInactiveRoute {
            guard !tracked.isFocused,
                  focusedWindowID != tracked.windowID else {
                return nil
            }
        }
        guard !policy.isWindowSharedAcrossStages(tracked) else {
            return nil
        }
        var activeIDs = Set(activeStageIDByDisplay.values)
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        var inactiveOwnerIDs: [StageID] = []
        for stage in stages {
            let ownsPID = stage.windows.contains { stage.windowRecords[$0]?.pid == tracked.pid }
            guard ownsPID else { continue }
            if activeIDs.contains(stage.id) {
                return nil
            }
            inactiveOwnerIDs.append(stage.id)
        }
        if inactiveOwnerIDs.count == 1 {
            return inactiveOwnerIDs[0]
        }
        if allowFocusedInactiveRoute, !inactiveOwnerIDs.isEmpty {
            return stages
                .filter { inactiveOwnerIDs.contains($0.id) }
                .max(by: { ($0.lastActiveAt ?? .distantPast) < ($1.lastActiveAt ?? .distantPast) })?
                .id ?? inactiveOwnerIDs[0]
        }
        return nil
    }

    private func normalizedOriginBundleID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty,
              trimmed != "com.openstage.macos" else {
            return nil
        }
        return trimmed
    }

    private func recordRecentClosedOriginIfLastInStage(
        bundleIdentifier: String?,
        removedFrom stageID: StageID,
        wasSharedAcrossMultipleStages: Bool,
        closedPID: pid_t = 0
    ) {
        guard !wasSharedAcrossMultipleStages,
              let normalized = normalizedOriginBundleID(bundleIdentifier) else {
            return
        }
        let stillOwnedAnywhere = stages.contains { stage in
            stage.windows.contains { wid in
                normalizedOriginBundleID(stage.windowRecords[wid]?.bundleIdentifier) == normalized
            }
        }
        guard !stillOwnedAnywhere else { return }
        let closedAt = now()
        var isBatchClose = false
        for (otherBundle, var otherOrigin) in recentClosedStageByBundleID
        where otherBundle != normalized && otherOrigin.stageID == stageID {
            if abs(closedAt.timeIntervalSince(otherOrigin.closedAtDate)) <= Self.recentClosedBatchClusterWindowSeconds {
                isBatchClose = true
                if !otherOrigin.isBatchClose {
                    otherOrigin.isBatchClose = true
                    recentClosedStageByBundleID[otherBundle] = otherOrigin
                }
            }
        }
        recentClosedStageByBundleID[normalized] = RecentClosedAppOrigin(
            stageID: stageID,
            closedAtDate: closedAt,
            isBatchClose: isBatchClose
        )
        historicalStageByBundleID[normalized] = HistoricalAppOrigin(
            stageID: stageID,
            lastPID: closedPID > 0 ? closedPID : (historicalStageByBundleID[normalized]?.lastPID ?? 0),
            updatedAt: closedAt
        )
        pruneExpiredRecentClosedOrigins(relativeTo: closedAt)
        pruneExpiredHistoricalStageOrigins(relativeTo: closedAt)
    }

    private func collectPeerProcessLaunchInfos(
        candidateWindows: [TrackedWindow],
        nowDate: Date
    ) -> [(pid: pid_t, bundleID: String, launchDate: Date)] {
        recentAutoAssignedLaunches.removeAll {
            nowDate.timeIntervalSince($0.observedAt) > 60.0 || nowDate.timeIntervalSince($0.observedAt) < -5.0
        }
        var resultByKey: [String: (pid: pid_t, bundleID: String, launchDate: Date)] = [:]
        func addPeer(pid: pid_t, bundleID: String, launchDate: Date) {
            let key = "\(pid)|\(bundleID)"
            if let existing = resultByKey[key], existing.launchDate >= launchDate {
                return
            }
            resultByKey[key] = (pid, bundleID, launchDate)
        }
        for win in candidateWindows {
            if let bid = normalizedOriginBundleID(win.bundleIdentifier), let launch = win.processLaunchDate {
                addPeer(pid: win.pid, bundleID: bid, launchDate: launch)
            }
        }
        if let procs = runningProcessLaunchInfoProvider?() {
            for proc in procs {
                if let bid = normalizedOriginBundleID(proc.bundleIdentifier), let launch = proc.launchDate {
                    addPeer(pid: proc.pid, bundleID: bid, launchDate: launch)
                }
            }
        }
        for entry in recentAutoAssignedLaunches {
            addPeer(pid: entry.pid, bundleID: entry.bundleID, launchDate: entry.launchDate)
        }
        return Array(resultByKey.values)
    }

    private func historicalUnsolicitedRelaunchStageID(
        for tracked: TrackedWindow,
        peerProcessInfos: [(pid: pid_t, bundleID: String, launchDate: Date)],
        nowDate: Date
    ) -> (stageID: StageID, signal: String, isBatchCluster: Bool)? {
        guard let normalized = normalizedOriginBundleID(tracked.bundleIdentifier),
              !policy.isWindowSharedAcrossStages(tracked),
              let historical = historicalStageByBundleID[normalized] else {
            return nil
        }
        let elapsed = max(0, nowDate.timeIntervalSince(historical.updatedAt))
        guard elapsed <= Self.historicalOriginRetentionSeconds,
              stages.contains(where: { $0.id == historical.stageID }) else {
            historicalStageByBundleID.removeValue(forKey: normalized)
            return nil
        }
        var activeIDs = Set(activeStageIDByDisplay.values)
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        if activeIDs.contains(historical.stageID) {
            return nil
        }
        let activeOwnsBundle = stages.contains { stage in
            guard activeIDs.contains(stage.id) else { return false }
            return stage.windows.contains { wid in
                normalizedOriginBundleID(stage.windowRecords[wid]?.bundleIdentifier) == normalized
            }
        }
        if activeOwnsBundle {
            return nil
        }
        if (hasRecentUserSystemChromeClickProvider?() ?? false) || hasRecentUserInitiatedOpen(forPID: tracked.pid) {
            return nil
        }
        guard let launchDate = tracked.processLaunchDate else {
            return nil
        }
        // Resident pre-existing process opening another window (e.g. after Cmd+W + Stage switch)
        // must never be misclassified as an unsolicited background relaunch.
        if historical.lastPID > 0 && tracked.pid == historical.lastPID {
            return nil
        }
        if historical.lastPID == 0 && launchDate <= historical.updatedAt.addingTimeInterval(0.5) {
            return nil
        }

        let signalSleepLock = sleepWakeGate?.wasDateDuringOrBeforeRecentSleepOrLock(launchDate, postUnlockGraceSeconds: 1.5) == true
        let displayActiveID = resolvedDisplayKey(for: tracked).flatMap { activeStageID(forDisplayKey: $0) } ?? activeStageID
        let signalPreSwitchDelayedAX: Bool = {
            guard let displayActiveID,
                  let switchedInAt = stageLastSwitchedInAtByStageID[displayActiveID] else {
                return false
            }
            let processAge = nowDate.timeIntervalSince(launchDate)
            return launchDate <= switchedInAt.addingTimeInterval(-Self.unsolicitedPreStageSwitchSlackSeconds)
                && processAge >= Self.unsolicitedDelayedDiscoveryMinAgeSeconds
                && processAge <= 86_400.0
        }()
        let signalChromeHost = normalized.hasPrefix("com.google.chrome.app.")
            && peerProcessInfos.contains { peer in
                peer.bundleID == "com.google.chrome"
                    && launchDate.timeIntervalSince(peer.launchDate) >= -2.0
                    && launchDate.timeIntervalSince(peer.launchDate) <= Self.unsolicitedChromeHostRelaunchWindowSeconds
            }
        let signalBatchCluster = peerProcessInfos.contains { peer in
            peer.pid != tracked.pid
                && peer.bundleID != normalized
                && peer.bundleID != "com.google.chrome"
                && abs(peer.launchDate.timeIntervalSince(launchDate)) <= Self.unsolicitedBatchLaunchClusterWindowSeconds
        }

        var matchedSignals: [String] = []
        if signalSleepLock { matchedSignals.append("sleepLock") }
        if signalPreSwitchDelayedAX { matchedSignals.append("preSwitchDelayedAX") }
        if signalChromeHost { matchedSignals.append("chromeHost") }
        if signalBatchCluster { matchedSignals.append("batchCluster") }
        guard !matchedSignals.isEmpty else {
            return nil
        }
        return (historical.stageID, matchedSignals.joined(separator: "+"), signalBatchCluster)
    }

    private func recordFallbackAutoAssignedLaunch(
        tracked: TrackedWindow,
        targetStageID: StageID,
        priorHistorical: HistoricalAppOrigin?,
        nowDate: Date
    ) {
        guard let normalized = normalizedOriginBundleID(tracked.bundleIdentifier) else { return }
        if let launchDate = tracked.processLaunchDate {
            recentAutoAssignedLaunches.removeAll { $0.windowID == tracked.windowID }
            recentAutoAssignedLaunches.append(
                RecentAutoAssignedProcessLaunch(
                    windowID: tracked.windowID,
                    pid: tracked.pid,
                    bundleID: normalized,
                    launchDate: launchDate,
                    observedAt: nowDate,
                    autoAssignedStageID: targetStageID,
                    previousHistoricalStageID: priorHistorical?.stageID,
                    previousHistoricalLastPID: priorHistorical?.lastPID ?? 0,
                    previousHistoricalUpdatedAt: priorHistorical?.updatedAt
                )
            )
        }
        syncHistoricalStageAffinitiesFromStages(forBundleID: normalized, at: nowDate, overwriteExistingSameTarget: false)
    }

    private func finalizeHistoricalUnsolicitedRoute(
        tracked: TrackedWindow,
        resolution: (stageID: StageID, signal: String, isBatchCluster: Bool),
        targetIdx: Int,
        pendingEntriesByID: [WindowID: StashedWindowRecord],
        nowDate: Date,
        leakedInactivePairs: inout [(tracked: TrackedWindow, stage: Stage, stashedEntry: StashedWindowRecord?, forceAllowFocused: Bool, bypassSwitchGrace: Bool)],
        didMutate: inout Bool
    ) {
        let targetID = resolution.stageID
        historicalRestoredWindowIDs.insert(tracked.windowID)
        recentClosedStageByBundleID.removeValue(forKey: normalizedOriginBundleID(tracked.bundleIdentifier) ?? "")
        if let normalized = normalizedOriginBundleID(tracked.bundleIdentifier) {
            historicalStageByBundleID[normalized] = HistoricalAppOrigin(
                stageID: targetID,
                lastPID: tracked.pid,
                updatedAt: nowDate
            )
            OpenStageLog.stage.info(
                "Restored window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) to historical stage \(targetID.rawValue.uuidString.prefix(8)) via \(resolution.signal)."
            )
            if resolution.isBatchCluster, let launchDate = tracked.processLaunchDate {
                pullBackRecentBurstPeers(
                    matchingLaunchDate: launchDate,
                    excludingBundleID: normalized,
                    pendingEntriesByID: pendingEntriesByID,
                    nowDate: nowDate,
                    leakedInactivePairs: &leakedInactivePairs,
                    didMutate: &didMutate
                )
            }
        }
        if tracked.windowID != WindowID(0) && stages.indices.contains(targetIdx) {
            recentAutoAssignedLaunches.removeAll { $0.windowID == tracked.windowID }
        }
    }

    private func pullBackRecentBurstPeers(
        matchingLaunchDate: Date,
        excludingBundleID: String,
        pendingEntriesByID: [WindowID: StashedWindowRecord],
        nowDate: Date,
        leakedInactivePairs: inout [(tracked: TrackedWindow, stage: Stage, stashedEntry: StashedWindowRecord?, forceAllowFocused: Bool, bypassSwitchGrace: Bool)],
        didMutate: inout Bool
    ) {
        var activeIDs = Set(activeStageIDByDisplay.values)
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        for idx in recentAutoAssignedLaunches.indices {
            let entry = recentAutoAssignedLaunches[idx]
            guard let assignedStageID = entry.autoAssignedStageID,
                  let priorStageID = entry.previousHistoricalStageID,
                  priorStageID != assignedStageID,
                  entry.bundleID != excludingBundleID,
                  abs(entry.launchDate.timeIntervalSince(matchingLaunchDate)) <= Self.unsolicitedBatchLaunchClusterWindowSeconds,
                  !activeIDs.contains(priorStageID),
                  entry.previousHistoricalLastPID == 0 || entry.pid != entry.previousHistoricalLastPID,
                  !showInAllStagesWindowIDs.contains(entry.windowID),
                  let assignedIdx = stages.firstIndex(where: { $0.id == assignedStageID }),
                  let priorIdx = stages.firstIndex(where: { $0.id == priorStageID }),
                  stages[assignedIdx].windows.contains(entry.windowID) else {
                continue
            }
            let peerTracked = windowTracker.window(for: entry.windowID)
            let record = peerTracked.map(Stage.identityRecord(from:))
                ?? stages[assignedIdx].windowRecords[entry.windowID]
                ?? WindowIdentityRecord(windowID: entry.windowID, pid: entry.pid, bundleIdentifier: entry.bundleID)
            if stages[assignedIdx].removeWindow(entry.windowID, timestamp: nowDate) {
                try? stageStore.removeWindow(windowID: entry.windowID, fromStageID: assignedStageID)
                try? stageStore.updateFocusAndZOrder(
                    stageID: assignedStageID,
                    focusedWindowID: stages[assignedIdx].focusedWindowID,
                    zOrderWindowIDs: stages[assignedIdx].zOrderWindowIDs
                )
            }
            stages[priorIdx].upsertWindow(entry.windowID, record: record, timestamp: nowDate)
            try? stageStore.assignWindow(record, toStageID: priorStageID, zIndex: nil)
            try? stageStore.updateFocusAndZOrder(
                stageID: priorStageID,
                focusedWindowID: stages[priorIdx].focusedWindowID,
                zOrderWindowIDs: stages[priorIdx].zOrderWindowIDs
            )
            historicalRestoredWindowIDs.insert(entry.windowID)
            historicalStageByBundleID[entry.bundleID] = HistoricalAppOrigin(
                stageID: priorStageID,
                lastPID: entry.pid,
                updatedAt: nowDate
            )
            recentAutoAssignedLaunches[idx].autoAssignedStageID = nil
            didMutate = true
            eventsSubject.send(.windowMoved(windowID: entry.windowID, from: assignedStageID, to: priorStageID))
            eventsSubject.send(.stagesUpdated(stages))
            OpenStageLog.stage.info(
                "Retroactively pulled burst-launched window \(entry.windowID.rawValue) (pid=\(entry.pid), bundle=\(entry.bundleID)) back to historical stage \(priorStageID.rawValue.uuidString.prefix(8))."
            )
            if let peerTracked {
                leakedInactivePairs.append((peerTracked, stages[priorIdx], pendingEntriesByID[entry.windowID], true, true))
            }
        }
    }

    /// Remembers an app's home Stage across auto-update restarts or temporary window recreation
    /// so relaunched apps return to their original Stage instead of falling into whichever Stage is active.
    /// When `processLaunchDate` is available, measures relaunch gap against the real process launch time
    /// so apps relaunched promptly while the user was in a native fullscreen Space still return home
    /// even if Accessibility discovers them more than 5 minutes later.
    private func recentClosedOriginStageID(for tracked: TrackedWindow, focusedWindowID: WindowID?) -> StageID? {
        guard let normalized = normalizedOriginBundleID(tracked.bundleIdentifier),
              !policy.isWindowSharedAcrossStages(tracked),
              let origin = recentClosedStageByBundleID[normalized] else {
            return nil
        }
        let currentDate = now()
        let discoveryElapsed = max(0, currentDate.timeIntervalSince(origin.closedAtDate))
        guard discoveryElapsed <= Self.recentClosedDiscoveryRetentionSeconds,
              stages.contains(where: { $0.id == origin.stageID }) else {
            recentClosedStageByBundleID.removeValue(forKey: normalized)
            return nil
        }

        let effectiveElapsed: TimeInterval
        let isDelayedDiscoveryAutoRelaunch: Bool
        if let launchDate = tracked.processLaunchDate {
            let relaunchGap = launchDate.timeIntervalSince(origin.closedAtDate)
            if relaunchGap >= -Self.recentClosedPreCloseLaunchSlackSeconds
                && relaunchGap <= Self.recentClosedRelaunchWindowSeconds {
                effectiveElapsed = max(0, relaunchGap)
                let processAge = max(0, currentDate.timeIntervalSince(launchDate))
                isDelayedDiscoveryAutoRelaunch = discoveryElapsed > 3.0
                    && processAge >= 3.0
                    && effectiveElapsed <= Self.recentClosedFocusedRelaunchWindowSeconds
            } else if relaunchGap > Self.recentClosedRelaunchWindowSeconds {
                recentClosedStageByBundleID.removeValue(forKey: normalized)
                return nil
            } else {
                effectiveElapsed = discoveryElapsed
                isDelayedDiscoveryAutoRelaunch = false
            }
        } else {
            effectiveElapsed = discoveryElapsed
            isDelayedDiscoveryAutoRelaunch = false
        }

        guard effectiveElapsed <= Self.recentClosedRelaunchWindowSeconds else {
            recentClosedStageByBundleID.removeValue(forKey: normalized)
            return nil
        }

        var activeIDs = Set(activeStageIDByDisplay.values)
        if let activeStageID {
            activeIDs.insert(activeStageID)
        }
        if activeIDs.contains(origin.stageID) {
            recentClosedStageByBundleID.removeValue(forKey: normalized)
            return nil
        }
        let activeOwnsBundle = stages.contains { stage in
            guard activeIDs.contains(stage.id) else { return false }
            return stage.windows.contains { wid in
                normalizedOriginBundleID(stage.windowRecords[wid]?.bundleIdentifier) == normalized
            }
        }
        if activeOwnsBundle {
            recentClosedStageByBundleID.removeValue(forKey: normalized)
            return nil
        }
        let isFocusedWindow = tracked.isFocused || focusedWindowID == tracked.windowID
        if isFocusedWindow {
            if isUserOpenedNewDocumentWindow(tracked, focusedWindowID: focusedWindowID) {
                return nil
            }
            let hasRecentChromeClick = hasRecentUserSystemChromeClickProvider?() ?? false
            let allowFocusedByIsolation = isInactiveFocusStealIsolationActive
                && effectiveElapsed <= Self.recentClosedFocusedRelaunchWindowSeconds
            let allowFocusedDelayedAutoRelaunch = isDelayedDiscoveryAutoRelaunch && !hasRecentChromeClick
            let allowFocusedBatchRelaunch = isolateInactiveAppFocusSteals
                && origin.isBatchClose
                && effectiveElapsed <= Self.recentClosedBatchFocusedRelaunchWindowSeconds
            guard allowFocusedByIsolation || allowFocusedDelayedAutoRelaunch || allowFocusedBatchRelaunch else {
                return nil
            }
        }
        recentClosedStageByBundleID.removeValue(forKey: normalized)
        OpenStageLog.stage.info(
            "Restored window \(tracked.windowID.rawValue) (pid=\(tracked.pid), bundle=\(tracked.bundleIdentifier ?? "")) to stage \(origin.stageID.rawValue.uuidString.prefix(8)) via recentClosedOrigin (discoveryElapsed=\(Int(discoveryElapsed.rounded()))s, effectiveElapsed=\(Int(effectiveElapsed.rounded()))s, batch=\(origin.isBatchClose))."
        )
        return origin.stageID
    }

    public func recentClosedOriginStageID(forBundleIdentifier bundleIdentifier: String) -> StageID? {
        guard let normalized = normalizedOriginBundleID(bundleIdentifier),
              let origin = recentClosedStageByBundleID[normalized],
              max(0, now().timeIntervalSince(origin.closedAtDate)) <= Self.recentClosedDiscoveryRetentionSeconds,
              stages.contains(where: { $0.id == origin.stageID }) else {
            return nil
        }
        return origin.stageID
    }

    /// Drops window IDs that no longer exist in WindowServer (closed apps, helper windows, stale journal entries).
    /// `liveWindowIDs` must include windows of hidden apps / other Spaces so stashed windows are never pruned.
    @discardableResult
    public func pruneWindows(notIn liveWindowIDs: Set<WindowID>) throws -> Int {
        guard !isSystemPoweringOff, !liveWindowIDs.isEmpty else { return 0 }
        let timestamp = now()
        var removed = 0
        var originCandidates: [(stageID: StageID, bundleID: String?, wasShared: Bool, pid: pid_t)] = []
        var detachedByWID: [WindowID: (stageIDs: [StageID], wasShared: Bool, pid: pid_t)] = [:]
        let sharedCountByWID: [WindowID: Int] = {
            var counts: [WindowID: Int] = [:]
            for stage in stages {
                for wid in stage.windows where !liveWindowIDs.contains(wid) {
                    counts[wid, default: 0] += 1
                }
            }
            return counts
        }()
        for idx in stages.indices {
            let stale = stages[idx].windows.filter { !liveWindowIDs.contains($0) }
            guard !stale.isEmpty else { continue }
            let sid = stages[idx].id
            for wid in stale {
                let record = stages[idx].windowRecords[wid]
                let recordBundleID = record?.bundleIdentifier
                let recordPID = record?.pid ?? 0
                let wasAllStages = showInAllStagesWindowIDs.contains(wid)
                let wasShared = (sharedCountByWID[wid] ?? 0) > 1 || wasAllStages
                if stages[idx].removeWindow(wid, timestamp: timestamp) {
                    showInAllStagesWindowIDs.remove(wid)
                    fullscreenDetachedOriginStageByWindowID.removeValue(forKey: wid)
                    pendingSwitchFrameRestorationByWindowID.removeValue(forKey: wid)
                    pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                    try stageStore.removeWindow(windowID: wid, fromStageID: sid)
                    originCandidates.append((sid, recordBundleID, wasShared, recordPID))
                    var entry = detachedByWID[wid] ?? (stageIDs: [], wasShared: wasAllStages, pid: 0)
                    entry.stageIDs.append(sid)
                    entry.wasShared = entry.wasShared || wasAllStages
                    if entry.pid == 0 && recordPID > 0 {
                        entry.pid = recordPID
                    }
                    detachedByWID[wid] = entry
                    removed += 1
                }
            }
            try stageStore.updateFocusAndZOrder(
                stageID: sid,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }
        for (wid, entry) in detachedByWID where entry.pid > 0 {
            recordDetachedWindowOrigin(
                windowID: wid,
                stageIDs: entry.stageIDs,
                showInAllStages: entry.wasShared,
                pid: entry.pid
            )
        }
        for candidate in originCandidates {
            recordRecentClosedOriginIfLastInStage(
                bundleIdentifier: candidate.bundleID,
                removedFrom: candidate.stageID,
                wasSharedAcrossMultipleStages: candidate.wasShared,
                closedPID: candidate.pid
            )
        }
        if removed > 0 {
            eventsSubject.send(.stagesUpdated(stages))
        }
        return removed
    }

    /// Prunes persisted or stashed compact transient popups/dialogs (e.g. Chromium PWA permission
    /// bubbles) even when their owning application is currently hidden (`isHidden == true`).
    @discardableResult
    public func pruneUnmanageablePersistedWindows() throws -> (removedFromStages: Int, removedFromStash: [WindowID]) {
        func isUnmanageable(
            windowID: WindowID,
            subrole: String?,
            bundleIdentifier: String?,
            frame: CGRect?,
            isMinimized: Bool,
            isFullscreen: Bool
        ) -> Bool {
            let tracked = windowTracker.window(for: windowID)
            guard let effectiveFrame = tracked?.frame ?? frame else { return false }
            let isMain = tracked.map { $0.isMain || $0.isFocused } ?? false
            return LiveAXClient.isSmallTransientDialogOrBubble(
                subrole: tracked?.fingerprint.subrole ?? subrole,
                bundleIdentifier: tracked?.bundleIdentifier ?? bundleIdentifier,
                frame: effectiveFrame,
                isMain: isMain,
                isMinimized: tracked?.isMinimized ?? isMinimized,
                isFullscreen: tracked?.isFullscreen ?? isFullscreen
            )
        }

        let timestamp = now()
        var removedFromStages = 0
        var prunedWindowIDs = Set<WindowID>()

        for idx in stages.indices {
            let stale = stages[idx].windows.filter { wid in
                let record = stages[idx].windowRecords[wid]
                return isUnmanageable(
                    windowID: wid,
                    subrole: record?.subrole,
                    bundleIdentifier: record?.bundleIdentifier,
                    frame: record?.lastKnownFrame?.cgRect,
                    isMinimized: record?.isMinimized ?? false,
                    isFullscreen: record?.isNativeFullScreen ?? false
                )
            }
            guard !stale.isEmpty else { continue }
            let sid = stages[idx].id
            for wid in stale where stages[idx].removeWindow(wid, timestamp: timestamp) {
                showInAllStagesWindowIDs.remove(wid)
                fullscreenDetachedOriginStageByWindowID.removeValue(forKey: wid)
                detachedWindowOriginByID.removeValue(forKey: wid)
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                try stageStore.removeWindow(windowID: wid, fromStageID: sid)
                prunedWindowIDs.insert(wid)
                removedFromStages += 1
            }
            try stageStore.updateFocusAndZOrder(
                stageID: sid,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }

        var stashIDsToPrune = prunedWindowIDs
        let pendingEntries = (try? stashJournal?.pendingRescueEntries()) ?? []
        for entry in pendingEntries where !stashIDsToPrune.contains(entry.windowID) {
            if isUnmanageable(
                windowID: entry.windowID,
                subrole: nil,
                bundleIdentifier: entry.bundleIdentifier,
                frame: entry.originalFrame?.cgRect,
                isMinimized: false,
                isFullscreen: false
            ) {
                stashIDsToPrune.insert(entry.windowID)
            }
        }

        var removedFromStash: [WindowID] = []
        if !stashIDsToPrune.isEmpty {
            let ids = Array(stashIDsToPrune)
            if let concreteStash = windowStash as? WindowSpaceStash {
                removedFromStash = (try? concreteStash.pruneStashedWindows(ids)) ?? []
            } else if let stashJournal {
                let pendingBefore = Set(((try? stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
                let matched = ids.filter { pendingBefore.contains($0) }
                if !matched.isEmpty {
                    try? stashJournal.removeRestoredWindows(matched)
                    removedFromStash = matched
                }
            }
        }

        if removedFromStages > 0 {
            eventsSubject.send(.stagesUpdated(stages))
        }
        return (removedFromStages, removedFromStash)
    }

    @discardableResult
    public func purgeSelfApplicationWindows() throws -> Int {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let timestamp = now()
        var removed = 0
        for idx in stages.indices {
            let selfOwned = stages[idx].windows.filter { wid in
                guard let rec = stages[idx].windowRecords[wid] else { return false }
                return rec.pid == selfPID || rec.bundleIdentifier.lowercased() == "com.openstage.macos"
            }
            guard !selfOwned.isEmpty else { continue }
            let sid = stages[idx].id
            for wid in selfOwned where stages[idx].removeWindow(wid, timestamp: timestamp) {
                detachedWindowOriginByID.removeValue(forKey: wid)
                pendingPostStashMaterializationByWindowID.removeValue(forKey: wid)
                try stageStore.removeWindow(windowID: wid, fromStageID: sid)
                removed += 1
            }
            try stageStore.updateFocusAndZOrder(
                stageID: sid,
                focusedWindowID: stages[idx].focusedWindowID,
                zOrderWindowIDs: stages[idx].zOrderWindowIDs
            )
        }
        if removed > 0 {
            eventsSubject.send(.stagesUpdated(stages))
        }
        return removed
    }

    private func handleWindowClosed(_ windowID: WindowID) throws {
        guard !isSystemPoweringOff else { return }
        let timestamp = now()
        let wasShared = showInAllStagesWindowIDs.contains(windowID)
        showInAllStagesWindowIDs.remove(windowID)
        fullscreenDetachedOriginStageByWindowID.removeValue(forKey: windowID)
        pendingSwitchFrameRestorationByWindowID.removeValue(forKey: windowID)
        pendingPostStashMaterializationByWindowID.removeValue(forKey: windowID)
        var removedAny = false
        var removedFrom: [(stageID: StageID, bundleID: String?, pid: pid_t)] = []

        for idx in stages.indices {
            let record = stages[idx].windowRecords[windowID]
            let recordBundleID = record?.bundleIdentifier
            let recordPID = record?.pid ?? 0
            if stages[idx].removeWindow(windowID, timestamp: timestamp) {
                let sid = stages[idx].id
                try stageStore.removeWindow(windowID: windowID, fromStageID: sid)
                try stageStore.updateFocusAndZOrder(
                    stageID: sid,
                    focusedWindowID: stages[idx].focusedWindowID,
                    zOrderWindowIDs: stages[idx].zOrderWindowIDs
                )
                removedFrom.append((sid, recordBundleID, recordPID))
                removedAny = true
            }
        }

        if let recordedPID = removedFrom.first(where: { $0.pid > 0 })?.pid {
            recordDetachedWindowOrigin(
                windowID: windowID,
                stageIDs: removedFrom.map(\.stageID),
                showInAllStages: wasShared,
                pid: recordedPID
            )
        }
        if removedAny {
            let logPID = removedFrom.first(where: { $0.pid > 0 })?.pid ?? 0
            let logBundle = removedFrom.compactMap(\.bundleID).first(where: { !$0.isEmpty }) ?? ""
            OpenStageLog.stage.info(
                "Removed window \(windowID.rawValue) (pid=\(logPID), bundle=\(logBundle)) from \(removedFrom.count) stage(s) on windowClosed."
            )
        }

        if !wasShared && removedFrom.count == 1 {
            recordRecentClosedOriginIfLastInStage(
                bundleIdentifier: removedFrom[0].bundleID,
                removedFrom: removedFrom[0].stageID,
                wasSharedAcrossMultipleStages: false,
                closedPID: removedFrom[0].pid
            )
        }

        if removedAny {
            eventsSubject.send(.stagesUpdated(stages))
        }
    }

    private func shouldDetachAsNativeFullscreen(_ tracked: TrackedWindow) -> Bool {
        if tracked.isFullscreen {
            return true
        }
        if nativeSpaceCoordinator.isSpaceTransitionActive {
            return false
        }
        return nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID)
    }

    private func recordDetachedWindowOrigin(
        windowID: WindowID,
        stageIDs: [StageID],
        showInAllStages: Bool,
        pid: pid_t
    ) {
        guard pid > 0, (showInAllStages || !stageIDs.isEmpty) else { return }
        detachedWindowOriginByID[windowID] = DetachedWindowOrigin(
            stageIDs: stageIDs,
            showInAllStages: showInAllStages,
            pid: pid,
            detachedAtUptime: ProcessInfo.processInfo.systemUptime
        )
        if detachedWindowOriginByID.count > 512 {
            let overflow = detachedWindowOriginByID.count - 512
            let oldestKeys = detachedWindowOriginByID
                .sorted { $0.value.detachedAtUptime < $1.value.detachedAtUptime }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                detachedWindowOriginByID.removeValue(forKey: key)
            }
        }
    }

    private func consumeDetachedWindowOrigin(
        for tracked: TrackedWindow,
        allowRestore: Bool
    ) -> (stageIDs: [StageID], showInAllStages: Bool)? {
        guard let origin = detachedWindowOriginByID.removeValue(forKey: tracked.windowID) else {
            return nil
        }
        guard allowRestore,
              tracked.pid > 0,
              origin.pid == tracked.pid,
              !policy.isWindowSharedAcrossStages(tracked) else {
            return nil
        }
        let validStageIDs = origin.stageIDs.filter { sid in stages.contains { $0.id == sid } }
        guard origin.showInAllStages || !validStageIDs.isEmpty else {
            return nil
        }
        if let normalized = normalizedOriginBundleID(tracked.bundleIdentifier) {
            recentClosedStageByBundleID.removeValue(forKey: normalized)
        }
        return (validStageIDs, origin.showInAllStages)
    }

    private func pruneDeletedStageFromDetachedOrigins(_ deletedStageID: StageID) {
        for wid in Array(detachedWindowOriginByID.keys) {
            guard let origin = detachedWindowOriginByID[wid] else { continue }
            let remaining = origin.stageIDs.filter { $0 != deletedStageID }
            if !origin.showInAllStages && remaining.isEmpty {
                detachedWindowOriginByID.removeValue(forKey: wid)
            } else if remaining.count != origin.stageIDs.count {
                detachedWindowOriginByID[wid] = DetachedWindowOrigin(
                    stageIDs: remaining,
                    showInAllStages: origin.showInAllStages,
                    pid: origin.pid,
                    detachedAtUptime: origin.detachedAtUptime
                )
            }
        }
        for wid in Array(fullscreenDetachedOriginStageByWindowID.keys) {
            guard let origin = fullscreenDetachedOriginStageByWindowID[wid] else { continue }
            let remaining = origin.stageIDs.filter { $0 != deletedStageID }
            if !origin.showInAllStages && remaining.isEmpty {
                fullscreenDetachedOriginStageByWindowID.removeValue(forKey: wid)
            } else if remaining.count != origin.stageIDs.count {
                fullscreenDetachedOriginStageByWindowID[wid] = (remaining, origin.showInAllStages)
            }
        }
    }

    private func shouldSuppressPassiveFocusRecord(
        for windowID: WindowID,
        inStageIndex stageIdx: Int,
        tracked: TrackedWindow?
    ) -> Bool {
        if hasRecentUserSystemChromeClickProvider?() ?? false {
            return false
        }
        let inactiveTabs = tabStackInactiveWindowIDsProvider?() ?? []
        let ownerPID = tracked?.pid ?? stages[stageIdx].windowRecords[windowID]?.pid ?? 0
        if ownerPID > 0, hasActiveOrRecentOverlayWindow(forPID: ownerPID) {
            if inactiveTabs.contains(windowID)
                || (stages[stageIdx].focusedWindowID != nil && stages[stageIdx].focusedWindowID != windowID) {
                return true
            }
        }
        if inactiveTabs.contains(windowID),
           (tracked?.isHiddenByApp == true
            || (ownerPID > 0 && (isPIDHiddenByOpenStageOverride?(ownerPID) ?? false))) {
            return true
        }
        return false
    }

    private func handleFocusedWindowChanged(_ windowID: WindowID?) throws {
        guard let windowID else { return }
        let tracked = windowTracker.window(for: windowID)
        guard let activeIdx = visibleActiveStageIndex(for: windowID, tracked: tracked),
              !shouldSuppressPassiveFocusRecord(
                  for: windowID,
                  inStageIndex: activeIdx,
                  tracked: tracked
              ) else {
            return
        }

        let targetStageID = stages[activeIdx].id
        let displayKey = tracked?.displayStableKey
            ?? stages[activeIdx].windowRecords[windowID]?.displayKey
        stages[activeIdx].recordFocus(windowID, displayKey: displayKey, timestamp: now())
        try stageStore.updateFocusAndZOrder(
            stageID: targetStageID,
            focusedWindowID: stages[activeIdx].focusedWindowID,
            zOrderWindowIDs: stages[activeIdx].zOrderWindowIDs
        )
        eventsSubject.send(.stagesUpdated(stages))
    }

    // MARK: - App Routing Bypass (Switcher Open in Stage)

    /// Temporarily bypasses App Routing rules for the next newly opened window of `bundleIdentifier`
    /// so apps launched or reopened via Switcher `Open in <Stage>` land in `targetStageID`.
    public func suppressAppRouting(
        forBundleIdentifier bundleIdentifier: String,
        targetStageID: StageID,
        duration: TimeInterval = 12.0
    ) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        appRoutingBypassByBundleID[normalized] = (
            stageID: targetStageID,
            expiresAt: now().addingTimeInterval(max(0.5, duration))
        )
    }

    private func consumeAppRoutingBypassStageID(for tracked: TrackedWindow, at timestamp: Date) -> StageID? {
        guard let bundleID = tracked.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !bundleID.isEmpty,
              let entry = appRoutingBypassByBundleID[bundleID] else {
            return nil
        }
        appRoutingBypassByBundleID.removeValue(forKey: bundleID)
        guard timestamp <= entry.expiresAt,
              stages.contains(where: { $0.id == entry.stageID }) else {
            return nil
        }
        return entry.stageID
    }

    // MARK: - Helpers

    func buildIdentityRecord(
        windowID: WindowID,
        tracked: TrackedWindow?,
        cached: WindowIdentityRecord?,
        stage: Stage
    ) -> WindowIdentityRecord {
        if let tracked {
            return Stage.identityRecord(from: tracked)
        }
        if let cached {
            return cached
        }
        return WindowIdentityRecord(
            windowID: windowID,
            pid: 0,
            bundleIdentifier: "",
            displayKey: stage.primaryDisplayKey
        )
    }

    func isWindowOnPinnedDisplay(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord?,
        monitors: [MonitorSnapshot]? = nil
    ) -> Bool {
        let resolvedMonitors = monitors ?? topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = resolvedMonitors.first(where: { $0.displayID == displayID }),
           matched.isPinned {
            return true
        }
        if let displayKey = tracked?.displayStableKey ?? record?.displayKey,
           let matched = resolvedMonitors.first(where: { $0.stableKey == displayKey }),
           matched.isPinned {
            return true
        }
        return false
    }

    func isEligibleForVisibilityTransition(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord
    ) -> Bool {
        if tracked?.isFullscreen == true || record.isNativeFullScreen {
            return false
        }
        if (tracked?.isMinimized ?? record.isMinimized) {
            return false
        }
        return nativeSpaceCoordinator.isWindowEligibleForStageStash(record)
    }

    func activeNonMirroredMonitors() -> [MonitorSnapshot] {
        let monitors = topologyProvider.connectedMonitors()
        let nonMirrored = monitors.filter { !$0.isMirrored }
        return nonMirrored.isEmpty ? monitors : nonMirrored
    }

    func resolvedWindowDisplayKey(
        tracked: TrackedWindow?,
        record: WindowIdentityRecord?,
        stage: Stage?,
        monitors: [MonitorSnapshot]? = nil
    ) -> String? {
        if let key = tracked?.displayStableKey, !key.isEmpty {
            return key
        }
        let resolvedMonitors = monitors ?? topologyProvider.connectedMonitors()
        if let did = tracked?.displayID,
           let matched = resolvedMonitors.first(where: { $0.displayID == did }) {
            return matched.stableKey
        }
        if let key = record?.displayKey, !key.isEmpty {
            return key
        }
        return stage?.primaryDisplayKey ?? (resolvedMonitors.first(where: { $0.isMain }) ?? resolvedMonitors.first)?.stableKey
    }

    func primaryDisplayStableKey() -> String? {
        let monitors = topologyProvider.connectedMonitors()
        return (monitors.first(where: { $0.isMain }) ?? monitors.first)?.stableKey
    }

    func resolveDisplayUUID(
        for tracked: TrackedWindow?,
        fallbackDisplayKey: String?
    ) -> String? {
        let monitors = topologyProvider.connectedMonitors()
        if let displayID = tracked?.displayID,
           let matched = monitors.first(where: { $0.displayID == displayID }) {
            return matched.fingerprint.displayUUID
        }
        if let stableKey = tracked?.displayStableKey ?? fallbackDisplayKey,
           let matched = monitors.first(where: { $0.stableKey == stableKey }) {
            return matched.fingerprint.displayUUID
        }
        if let displayID = tracked?.displayID,
           let bridged = spaceBridge.displayIdentifier(for: displayID) {
            return bridged
        }
        return (monitors.first(where: { $0.isMain }) ?? monitors.first)?.fingerprint.displayUUID
    }

    func nonParkedPersistedFrame(_ persisted: PersistedRect?) -> PersistedRect? {
        guard let persisted else { return nil }
        let monitorBounds = activeNonMirroredMonitors().map(\.frame)
        if !monitorBounds.isEmpty,
           let parker = (windowStash as? WindowSpaceStash)?.frameParker as? LiveWindowFrameParker,
           parker.isFrameCornerParked(persisted.cgRect, in: monitorBounds) {
            return nil
        }
        return persisted
    }

    func resolvedWindowPID(
        for windowID: WindowID,
        in stage: Stage?,
        wsSnapshot: [WindowID: WindowServerSnapshotEntry]
    ) -> pid_t? {
        if let pid = windowTracker.window(for: windowID)?.pid, pid > 0 {
            return pid
        }
        if let pid = stage?.windowRecords[windowID]?.pid, pid > 0 {
            return pid
        }
        if let pid = wsSnapshot[windowID]?.pid, pid > 0 {
            return pid
        }
        if let livePID = WindowAccessibility.liveWindowServerPIDLookup(windowID), livePID > 0 {
            return livePID
        }
        return nil
    }

    private func resolvedRestorationOrderAndFocus(
        for incomingStage: Stage,
        scopedDisplayKey: String?,
        eligibleVisibleSet: Set<WindowID>
    ) -> (focusDisplayKey: String?, orderedEligible: [WindowID], resolvedFocused: WindowID?) {
        let preferredTabWID = tabStackPreferredFocusWindowIDProvider?(
            incomingStage.id,
            scopedDisplayKey ?? incomingStage.primaryDisplayKey
        )
        let validPreferredTabWID: WindowID? = preferredTabWID.flatMap {
            eligibleVisibleSet.contains($0) ? $0 : nil
        }

        let focusDisplayKey: String?
        if let scopedDisplayKey {
            focusDisplayKey = scopedDisplayKey
        } else if let validPreferredTabWID {
            focusDisplayKey = incomingStage.windowRecords[validPreferredTabWID]?.displayKey
                ?? incomingStage.primaryDisplayKey
        } else if let focused = incomingStage.focusedWindowID, eligibleVisibleSet.contains(focused) {
            focusDisplayKey = nil
        } else {
            focusDisplayKey = incomingStage.primaryDisplayKey
        }

        let (rawOrdered, rawFocused) = incomingStage.restorationZOrderBackToFront(
            forActiveDisplayKey: focusDisplayKey
        )
        var orderedEligible = rawOrdered.filter { eligibleVisibleSet.contains($0) }
        let resolvedFocused: WindowID?
        if let validPreferredTabWID {
            resolvedFocused = validPreferredTabWID
            orderedEligible.removeAll { $0 == validPreferredTabWID }
            orderedEligible.append(validPreferredTabWID)
        } else if let rawFocused, eligibleVisibleSet.contains(rawFocused) {
            resolvedFocused = rawFocused
        } else if scopedDisplayKey != nil,
                  let fallbackFocused = incomingStage.focusedWindowID,
                  eligibleVisibleSet.contains(fallbackFocused) {
            resolvedFocused = fallbackFocused
            orderedEligible.removeAll { $0 == fallbackFocused }
            orderedEligible.append(fallbackFocused)
        } else {
            resolvedFocused = orderedEligible.last
        }
        return (focusDisplayKey, orderedEligible, resolvedFocused)
    }

    private func preservedSafeRecordFrame(
        newRecord: WindowIdentityRecord,
        oldRecord: WindowIdentityRecord?,
        ownerStageID: StageID,
        isStashedOrHiddenOwner: Bool
    ) -> WindowIdentityRecord {
        guard let oldRecord, let oldFrame = oldRecord.lastKnownFrame else {
            return newRecord
        }
        var result = newRecord
        let isNewlyParked = newRecord.lastKnownFrame.map { nonParkedPersistedFrame($0) == nil } ?? false
        let withinPostSwitchSettle = isStageWithinPostSwitchSettle(ownerStageID, window: 2.5)
        let pending = activePendingSwitchFrameRestoration(for: newRecord.windowID)
        let hasActivePendingRestoration = pending != nil
        let isSuspiciousPostSwitchClamp: Bool = {
            guard withinPostSwitchSettle || hasActivePendingRestoration,
                  let newFrame = newRecord.lastKnownFrame else {
                return false
            }
            let monitorBounds = activeNonMirroredMonitors().map(\.frame)
            guard !monitorBounds.isEmpty else { return false }
            return LiveWindowFrameParker.isFrameClampedToBottomRightCorner(newFrame.cgRect, in: monitorBounds)
                && !LiveWindowFrameParker.isFrameClampedToBottomRightCorner(oldFrame.cgRect, in: monitorBounds)
        }()
        let isOffTargetDuringPendingRestore: Bool = {
            guard let pending, let newFrame = newRecord.lastKnownFrame else {
                return false
            }
            return !Self.framesWithinTolerance(newFrame.cgRect, pending.expectedFrame, tolerance: 4.0)
        }()
        if isStashedOrHiddenOwner || isNewlyParked || isSuspiciousPostSwitchClamp || isOffTargetDuringPendingRestore {
            result.lastKnownFrame = oldFrame
            result.displayKey = oldRecord.displayKey ?? newRecord.displayKey
        }
        return result
    }

    /// Returns the subset of `candidatePIDs` whose expected incoming window is already reported
    /// onscreen by WindowServer, letting Stage-switch readiness skip redundant AX enumeration.
    public nonisolated static func readyPIDsFromOnscreenWindowIDs(
        candidatePIDs: [pid_t],
        expectedWIDsByPID: [pid_t: Set<WindowID>],
        onscreenWindowIDs: Set<WindowID>
    ) -> Set<pid_t> {
        guard !candidatePIDs.isEmpty, !onscreenWindowIDs.isEmpty else { return [] }
        var ready = Set<pid_t>()
        for pid in candidatePIDs {
            guard let expected = expectedWIDsByPID[pid], !expected.isEmpty else {
                continue
            }
            if !expected.isDisjoint(with: onscreenWindowIDs) {
                ready.insert(pid)
            }
        }
        return ready
    }

    /// Exits the multi-app post-unhide readiness poll once the primary focus target is ready
    /// (after giving secondary apps at least one poll pass), preventing slow background apps
    /// from stalling incoming stage focus.
    internal nonisolated static func shouldExitReadinessPollEarly(
        focusPID: pid_t?,
        wasHiddenIncomingPIDs: Set<pid_t>,
        readyPIDs: Set<pid_t>,
        attemptIndex: Int
    ) -> Bool {
        guard attemptIndex >= 1, wasHiddenIncomingPIDs.count > 1 else {
            return false
        }
        guard let focusPID else {
            return true
        }
        return !wasHiddenIncomingPIDs.contains(focusPID) || readyPIDs.contains(focusPID)
    }

}

public struct PersistedRecentClosedStageOrigin: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var stageID: StageID
    public var closedAt: Date
    public var isBatchClose: Bool

    public init(
        bundleIdentifier: String,
        stageID: StageID,
        closedAt: Date,
        isBatchClose: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.stageID = stageID
        self.closedAt = closedAt
        self.isBatchClose = isBatchClose
    }
}

public struct PersistedHistoricalStageOrigin: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var stageID: StageID
    public var lastPID: pid_t?
    public var updatedAt: Date

    public init(
        bundleIdentifier: String,
        stageID: StageID,
        lastPID: pid_t? = nil,
        updatedAt: Date
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.stageID = stageID
        self.lastPID = lastPID
        self.updatedAt = updatedAt
    }
}
