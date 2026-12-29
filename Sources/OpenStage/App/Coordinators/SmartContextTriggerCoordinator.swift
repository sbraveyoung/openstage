import AppKit
import Combine
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

// MARK: - Injectable Providers for Deterministic Testing & Privacy-First Telemetry

/// Detects whether any monitored meeting/call application is currently active/frontmost.
public protocol ActiveMeetingDetecting: Sendable {
    @MainActor
    func activeMeetingBundleID(monitoring monitoredBundleIDs: [String]) -> String?
}

/// Live `NSWorkspace`-backed detector checking the frontmost application bundle identifier.
public struct LiveActiveMeetingDetector: ActiveMeetingDetecting, Sendable {
    public init() {}

    @MainActor
    public func activeMeetingBundleID(monitoring monitoredBundleIDs: [String]) -> String? {
        let normalized = Set(monitoredBundleIDs.map { $0.lowercased() })
        guard !normalized.isEmpty else { return nil }
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            return nil
        }
        return normalized.contains(bundleID.lowercased()) ? bundleID : nil
    }
}

/// Privacy-first zero-keylogging idle time provider backed by `CGEventSource`.
public protocol SystemIdleTimeProviding: Sendable {
    func secondsSinceLastUserActivity() -> TimeInterval
}

/// Live idle-time reader using `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: ...)`
/// without installing event taps or inspecting keystrokes.
public struct LiveSystemIdleTimeProvider: SystemIdleTimeProviding, Sendable {
    public init() {}

    public func secondsSinceLastUserActivity() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .keyDown,
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .scrollWheel,
            .flagsChanged
        ]
        var minElapsed = TimeInterval.greatestFiniteMagnitude
        for eventType in eventTypes {
            let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: eventType)
            if elapsed.isFinite && elapsed >= 0 {
                minElapsed = min(minElapsed, elapsed)
            }
        }
        return minElapsed.isFinite ? minElapsed : 0
    }
}

// MARK: - Lock-Protected Teardown Resources (Safe for nonisolated `deinit`)

private struct WorkspaceObserverBox: @unchecked Sendable {
    let token: NSObjectProtocol
}

private final class SmartContextTriggerTeardownResources: @unchecked Sendable {
    private struct TrackedTask: Sendable {
        let generation: UInt64
        let task: Task<Void, Never>
    }

    private struct State: Sendable {
        var topologyGeneration: UInt64 = 0
        var topologyDebounce: TrackedTask?
        var ultradianGeneration: UInt64 = 0
        var ultradianTimer: TrackedTask?
        var workspaceObservers: [WorkspaceObserverBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var hasUltradianTimer: Bool {
        lock.withLock { $0.ultradianTimer != nil }
    }

    var hasTopologyDebounce: Bool {
        lock.withLock { $0.topologyDebounce != nil }
    }

    func nextTopologyDebounceGeneration() -> UInt64 {
        lock.withLock { state in
            state.topologyGeneration &+= 1
            return state.topologyGeneration
        }
    }

    func setTopologyDebounceTask(_ task: Task<Void, Never>, generation: UInt64) {
        let toCancel = lock.withLock { state -> Task<Void, Never>? in
            guard state.topologyGeneration == generation else {
                return task
            }
            let prev = state.topologyDebounce?.task
            state.topologyDebounce = TrackedTask(generation: generation, task: task)
            return prev
        }
        toCancel?.cancel()
    }

    /// Non-cancelling cleanup called from `defer` at the end of a settled topology task.
    func clearTopologyDebounceTaskIfMatches(generation: UInt64) {
        lock.withLock { state in
            if state.topologyDebounce?.generation == generation {
                state.topologyDebounce = nil
            }
        }
    }

    func cancelTopologyDebounceTask() {
        let old = lock.withLock { state -> Task<Void, Never>? in
            state.topologyGeneration &+= 1
            let prev = state.topologyDebounce?.task
            state.topologyDebounce = nil
            return prev
        }
        old?.cancel()
    }

    func nextUltradianTimerGeneration() -> UInt64 {
        lock.withLock { state in
            state.ultradianGeneration &+= 1
            return state.ultradianGeneration
        }
    }

    func setUltradianTimerTask(_ task: Task<Void, Never>, generation: UInt64) {
        let toCancel = lock.withLock { state -> Task<Void, Never>? in
            guard state.ultradianGeneration == generation else {
                return task
            }
            let prev = state.ultradianTimer?.task
            state.ultradianTimer = TrackedTask(generation: generation, task: task)
            return prev
        }
        toCancel?.cancel()
    }

    /// Non-cancelling cleanup called from `defer` when an ultradian loop exits.
    func clearUltradianTimerTaskIfMatches(generation: UInt64) {
        lock.withLock { state in
            if state.ultradianTimer?.generation == generation {
                state.ultradianTimer = nil
            }
        }
    }

    func cancelUltradianTimerTask() {
        let old = lock.withLock { state -> Task<Void, Never>? in
            state.ultradianGeneration &+= 1
            let prev = state.ultradianTimer?.task
            state.ultradianTimer = nil
            return prev
        }
        old?.cancel()
    }

    func replaceWorkspaceObservers(_ observers: [NSObjectProtocol]) -> [NSObjectProtocol] {
        let boxed = observers.map(WorkspaceObserverBox.init(token:))
        let previousBoxed: [WorkspaceObserverBox] = lock.withLock { state in
            let previous = state.workspaceObservers
            state.workspaceObservers = boxed
            return previous
        }
        return previousBoxed.map(\.token)
    }

    func takeAllForTeardown() -> (
        topologyDebounceTask: Task<Void, Never>?,
        ultradianTimerTask: Task<Void, Never>?,
        workspaceObservers: [WorkspaceObserverBox]
    ) {
        lock.withLock { state in
            let taken = (state.topologyDebounce?.task, state.ultradianTimer?.task, state.workspaceObservers)
            state.topologyGeneration &+= 1
            state.ultradianGeneration &+= 1
            state.topologyDebounce = nil
            state.ultradianTimer = nil
            state.workspaceObservers = []
            return taken
        }
    }
}

// MARK: - SmartContextTriggerCoordinator

/// Coordinates opt-in Smart Context Triggers & the 90-Minute Ultradian Cadence Coach:
/// 1. External monitor dock/undock warm-preset & optional layout rebalance (500ms settle debounce).
/// 2. Meeting/call shield auto-pausing ambient soundscape & warm tint during active calls (honoring Sleep Curfew)
///    and restoring cleanly on call end.
/// 3. Zero-keylogging 90-minute continuous-work Ultradian stretch coach with idle reset, lock/sleep pause,
///    meeting/curfew suppression, and single-click break/dismiss controls.
@MainActor
public final class SmartContextTriggerCoordinator {
    private struct SuspendedMeetingState: Equatable {
        let wasSoundscapePlaying: Bool
        let soundscapeKind: AmbientSoundscapeKind
        let soundscapeVolume: Double
        let soundscapeFadeInSeconds: Double
        let priorWarmPresetsByDisplayKey: [String: DisplayWarmPreset]
    }

    public let store: any ContextTriggerStoring
    public let topologyProvider: any DisplayTopologyProviding
    public let soundscapeEngine: any AmbientSoundscapeSynthesizing
    public let meetingDetector: any ActiveMeetingDetecting
    public let idleTimeProvider: any SystemIdleTimeProviding

    public private(set) var configuration: ContextTriggerConfigurationRecord = .default
    public private(set) var lastLoadWarning: String?
    public private(set) var isMeetingShieldActive: Bool = false
    public private(set) var activeMeetingBundleID: String?
    public private(set) var continuousWorkSeconds: TimeInterval = 0
    public private(set) var activeUltradianNudge: UltradianStretchNudgePayload?
    public private(set) var activeBreakEndsAt: Date?

    public var hasActiveUltradianTimer: Bool {
        resources.hasUltradianTimer
    }

    public var hasPendingTopologyDebounce: Bool {
        resources.hasTopologyDebounce
    }

    // Injectable callbacks wired to AppContainer (or fakes in unit tests)
    public var currentWarmPresetsProvider: (() -> [String: DisplayWarmPreset])?
    public var currentSoundscapeConfigProvider: (() -> AmbientSoundscapeConfigRecord)?
    public var onApplyWarmPreset: ((DisplayWarmPreset, String) -> Void)?
    public var onRebalanceWorkspace: (() async -> Void)?
    public var isSleepCurfewActiveProvider: (() -> Bool)?
    public var shouldRestoreSoundscapeAfterMeetingProvider: (() -> Bool)?
    public var onDidRestoreSoundscape: (() -> Void)?
    public var isInBreakOrCurfewProvider: (() -> Bool)?
    public var onStartUltradianBreak: ((Int) -> Void)?
    public var onStateChanged: (() -> Void)?

    private let topologyDebounceNanoseconds: UInt64
    private let ultradianSampleIntervalSeconds: TimeInterval
    private let observeWorkspaceNotifications: Bool
    private let shouldRunUltradianTimer: Bool
    private let nowProvider: @Sendable () -> Date

    private let resources = SmartContextTriggerTeardownResources()
    private var cancellables: Set<AnyCancellable> = []
    private var knownExternalDisplayKeys: Set<String> = []
    private var suspendedMeetingState: SuspendedMeetingState?
    private var lastUltradianSampleDate: Date?
    private var pausedForSleepOrLockAt: Date?
    private var hasNudgedForCurrentCycle: Bool = false
    private var isStarted: Bool = false

    public init(
        store: any ContextTriggerStoring,
        topologyProvider: any DisplayTopologyProviding,
        soundscapeEngine: any AmbientSoundscapeSynthesizing,
        meetingDetector: any ActiveMeetingDetecting = LiveActiveMeetingDetector(),
        idleTimeProvider: any SystemIdleTimeProviding = LiveSystemIdleTimeProvider(),
        topologyDebounceNanoseconds: UInt64 = 500_000_000,
        ultradianSampleIntervalSeconds: TimeInterval = 60.0,
        observeWorkspaceNotifications: Bool = true,
        startUltradianTimer: Bool = true,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.topologyProvider = topologyProvider
        self.soundscapeEngine = soundscapeEngine
        self.meetingDetector = meetingDetector
        self.idleTimeProvider = idleTimeProvider
        self.topologyDebounceNanoseconds = topologyDebounceNanoseconds
        self.ultradianSampleIntervalSeconds = max(1.0, ultradianSampleIntervalSeconds)
        self.observeWorkspaceNotifications = observeWorkspaceNotifications
        self.shouldRunUltradianTimer = startUltradianTimer
        self.nowProvider = nowProvider
    }

    deinit {
        let taken = resources.takeAllForTeardown()
        taken.topologyDebounceTask?.cancel()
        taken.ultradianTimerTask?.cancel()
        if !taken.workspaceObservers.isEmpty {
            let tokens = taken.workspaceObservers
            if Thread.isMainThread {
                let center = NSWorkspace.shared.notificationCenter
                for boxed in tokens {
                    center.removeObserver(boxed.token)
                }
            } else {
                Task { @MainActor in
                    let center = NSWorkspace.shared.notificationCenter
                    for boxed in tokens {
                        center.removeObserver(boxed.token)
                    }
                }
            }
        }
    }

    // MARK: - Lifecycle

    public func start() {
        let loaded = store.loadConfiguration()
        configuration = loaded.value
        lastLoadWarning = loaded.warning
        isStarted = true

        // Seed connected external displays so initial launch never triggers a spurious "newly plugged" event.
        knownExternalDisplayKeys = Self.externalDisplayKeys(from: topologyProvider.connectedMonitors())

        subscribeTopologyChanges()
        if observeWorkspaceNotifications {
            installWorkspaceObservers()
        }
        evaluateMeetingShield()
        reconcileUltradianTimer()
        onStateChanged?()
    }

    public func updateConfiguration(_ mutate: (inout ContextTriggerConfigurationRecord) -> Void) {
        mutate(&configuration)
        persistConfigurationFailSoft()
        if isStarted {
            evaluateMeetingShield()
            reconcileUltradianTimer()
        }
        onStateChanged?()
    }

    public func applyConfiguration(_ next: ContextTriggerConfigurationRecord) {
        configuration = next
        persistConfigurationFailSoft()
        if isStarted {
            evaluateMeetingShield()
            reconcileUltradianTimer()
        }
        onStateChanged?()
    }

    public func handleSystemLifecycleEvent(
        _ event: SleepWakeLifecycleEvent,
        isCurrentlyLocked: Bool = false
    ) {
        let now = nowProvider()
        switch event {
        case .screenLocked, .willSleep, .screensDidSleep:
            // Preserve the earliest lock/sleep start so lock -> sleep does not undercount away time.
            if pausedForSleepOrLockAt == nil {
                pausedForSleepOrLockAt = now
            }
            lastUltradianSampleDate = nil
        case .screenUnlocked, .didWake, .screensDidWake:
            guard !isCurrentlyLocked else { return }
            if let pausedAt = pausedForSleepOrLockAt {
                let awaySeconds = max(0, now.timeIntervalSince(pausedAt))
                let resetThreshold = TimeInterval(configuration.idleResetMinutes * 60)
                if awaySeconds >= resetThreshold {
                    continuousWorkSeconds = 0
                    hasNudgedForCurrentCycle = false
                    activeUltradianNudge = nil
                }
            }
            pausedForSleepOrLockAt = nil
            lastUltradianSampleDate = now
            onStateChanged?()
        }
    }

    /// Stops all active timers/tasks, restores any suspended meeting-shield state, and clears
    /// active ultradian nudges cleanly without respawning background timers.
    public func performSafeRecovery() {
        resources.cancelTopologyDebounceTask()
        resources.cancelUltradianTimerTask()

        if isMeetingShieldActive {
            restoreMeetingShieldState(forceWarmRestore: true)
        }
        activeUltradianNudge = nil
        activeBreakEndsAt = nil
        continuousWorkSeconds = 0
        hasNudgedForCurrentCycle = false
        lastUltradianSampleDate = nil
        pausedForSleepOrLockAt = nil
        onStateChanged?()
    }

    public func shutdown() {
        isStarted = false
        resources.cancelTopologyDebounceTask()
        resources.cancelUltradianTimerTask()
        cancellables.removeAll()
        removeWorkspaceObservers()

        if isMeetingShieldActive {
            restoreMeetingShieldState(forceWarmRestore: true)
        }
        activeUltradianNudge = nil
        activeBreakEndsAt = nil
        continuousWorkSeconds = 0
        hasNudgedForCurrentCycle = false
        lastUltradianSampleDate = nil
        pausedForSleepOrLockAt = nil
    }

    // MARK: - 1. External Monitor Dock / Undock Trigger

    private func subscribeTopologyChanges() {
        cancellables.removeAll()
        topologyProvider.topologyPublisher
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                self?.scheduleTopologyChangeEvaluation(change)
            }
            .store(in: &cancellables)
    }

    private func scheduleTopologyChangeEvaluation(_ change: DisplayTopologyChange) {
        let generation = resources.nextTopologyDebounceGeneration()
        let debounceNS = topologyDebounceNanoseconds
        let task = Task { @MainActor [weak self] in
            defer {
                self?.resources.clearTopologyDebounceTaskIfMatches(generation: generation)
            }
            if debounceNS > 0 {
                try? await Task.sleep(nanoseconds: debounceNS)
            }
            guard let self, !Task.isCancelled else { return }
            await self.handleSettledTopologyChange(change)
        }
        resources.setTopologyDebounceTask(task, generation: generation)
    }

    public func handleSettledTopologyChange(_ change: DisplayTopologyChange) async {
        let currentMonitors = topologyProvider.connectedMonitors()
        let effectiveMonitors = currentMonitors.isEmpty ? change.monitors : currentMonitors
        let currentExternalKeys = Self.externalDisplayKeys(from: effectiveMonitors)
        let newlyConnectedExternalKeys = currentExternalKeys.subtracting(knownExternalDisplayKeys)
        let topologyChanged = (currentExternalKeys != knownExternalDisplayKeys) || !change.events.isEmpty
        knownExternalDisplayKeys = currentExternalKeys

        let sleepCurfewActive = isSleepCurfewActiveProvider?() ?? false
        if !newlyConnectedExternalKeys.isEmpty,
           let warmPreset = configuration.applyWarmPresetOnExternalConnect,
           !isMeetingShieldActive,
           !sleepCurfewActive {
            for displayKey in newlyConnectedExternalKeys.sorted() {
                onApplyWarmPreset?(warmPreset, displayKey)
            }
        }

        if configuration.autoRebalanceOnTopologyChange && topologyChanged {
            await onRebalanceWorkspace?()
        }
    }

    private static func externalDisplayKeys(from monitors: [MonitorSnapshot]) -> Set<String> {
        Set(monitors.filter { !$0.isBuiltIn && !$0.isMirrored }.map(\.stableKey))
    }

    // MARK: - 2. Meeting / Call Shield

    public func evaluateMeetingShield() {
        guard configuration.meetingShieldEnabled else {
            if isMeetingShieldActive {
                restoreMeetingShieldState(forceWarmRestore: false)
                onStateChanged?()
            }
            return
        }

        let detected = meetingDetector.activeMeetingBundleID(monitoring: configuration.meetingAppBundleIDs)
        if let bundleID = detected {
            if !isMeetingShieldActive {
                activateMeetingShield(bundleID: bundleID)
            } else if activeMeetingBundleID != bundleID {
                activeMeetingBundleID = bundleID
                onStateChanged?()
            }
        } else if isMeetingShieldActive {
            restoreMeetingShieldState(forceWarmRestore: false)
            onStateChanged?()
        }
    }

    private func activateMeetingShield(bundleID: String) {
        isMeetingShieldActive = true
        activeMeetingBundleID = bundleID

        let soundCfg = currentSoundscapeConfigProvider?() ?? AmbientSoundscapeConfigRecord()
        let wasPlaying = soundscapeEngine.isPlaying
        let activeKind = soundscapeEngine.activeKind ?? soundCfg.selectedKind
        if wasPlaying {
            soundscapeEngine.fadeOutAndStop(fadeOutSeconds: min(0.8, soundCfg.fadeOutSeconds))
        }

        // Never strip Sleep Curfew / Wind-Down warm dimming to .daylight.
        var suspendedWarmPresets: [String: DisplayWarmPreset] = [:]
        if isSleepCurfewActiveProvider?() != true {
            let currentPresets = currentWarmPresetsProvider?() ?? [:]
            for displayKey in currentPresets.keys.sorted() {
                if let preset = currentPresets[displayKey], preset != .daylight {
                    suspendedWarmPresets[displayKey] = preset
                    onApplyWarmPreset?(.daylight, displayKey)
                }
            }
        }

        suspendedMeetingState = SuspendedMeetingState(
            wasSoundscapePlaying: wasPlaying,
            soundscapeKind: activeKind,
            soundscapeVolume: soundCfg.volume,
            soundscapeFadeInSeconds: soundCfg.fadeInSeconds,
            priorWarmPresetsByDisplayKey: suspendedWarmPresets
        )

        if activeUltradianNudge != nil {
            activeUltradianNudge = nil
        }

        OpenStageLog.app.info("Meeting Shield activated for \(bundleID, privacy: .public).")
        onStateChanged?()
    }

    private func restoreMeetingShieldState(forceWarmRestore: Bool) {
        let saved = suspendedMeetingState
        suspendedMeetingState = nil
        isMeetingShieldActive = false
        activeMeetingBundleID = nil

        guard let saved else { return }

        // Always restore any non-daylight warm presets captured before the call so ending a call
        // during Sleep Curfew never leaves displays permanently stuck on .daylight.
        for displayKey in saved.priorWarmPresetsByDisplayKey.keys.sorted() {
            if let preset = saved.priorWarmPresetsByDisplayKey[displayKey] {
                onApplyWarmPreset?(preset, displayKey)
            }
        }

        // Block soundscape restoration during Sleep Curfew, Wind-Down, full-screen break, or safe recovery.
        let sleepCurfewActive = isSleepCurfewActiveProvider?() ?? false
        let shouldRestoreSound = !forceWarmRestore
            && !sleepCurfewActive
            && saved.wasSoundscapePlaying
            && (shouldRestoreSoundscapeAfterMeetingProvider?() ?? true)
        if shouldRestoreSound {
            soundscapeEngine.play(
                kind: saved.soundscapeKind,
                volume: saved.soundscapeVolume,
                fadeInSeconds: saved.soundscapeFadeInSeconds
            )
            onDidRestoreSoundscape?()
        }

        OpenStageLog.app.info("Meeting Shield deactivated and prior workspace state restored.")
    }

    // MARK: - 3. 90-Minute Ultradian Rhythm Coach

    public func evaluateUltradianTick(at referenceDate: Date? = nil) {
        let now = referenceDate ?? nowProvider()
        guard configuration.ultradianCoachEnabled else {
            lastUltradianSampleDate = nil
            if activeUltradianNudge != nil {
                activeUltradianNudge = nil
                onStateChanged?()
            }
            return
        }

        // Do not accumulate work time or fire stretch nudges while the Mac is locked or asleep.
        if pausedForSleepOrLockAt != nil {
            return
        }

        // If user accepted a 5m break, hold continuous work at zero until the break finishes.
        if let breakEndsAt = activeBreakEndsAt {
            if now < breakEndsAt {
                continuousWorkSeconds = 0
                hasNudgedForCurrentCycle = false
                lastUltradianSampleDate = now
                return
            } else {
                activeBreakEndsAt = nil
            }
        }

        let idleSeconds = max(0, idleTimeProvider.secondsSinceLastUserActivity())
        let idleResetSeconds = TimeInterval(configuration.idleResetMinutes * 60)

        if idleSeconds >= idleResetSeconds {
            let hadNudge = (activeUltradianNudge != nil)
            continuousWorkSeconds = 0
            hasNudgedForCurrentCycle = false
            activeUltradianNudge = nil
            lastUltradianSampleDate = now
            if hadNudge {
                onStateChanged?()
            }
            return
        }

        if let previous = lastUltradianSampleDate {
            let delta = max(0, now.timeIntervalSince(previous))
            if delta <= 8.0 * 3600.0 {
                continuousWorkSeconds += delta
            }
        }
        lastUltradianSampleDate = now

        // Suppress nudges during active calls or Daily Rhythm breaks/curfews.
        let inMeeting = isMeetingShieldActive
            || (configuration.meetingShieldEnabled
                && meetingDetector.activeMeetingBundleID(monitoring: configuration.meetingAppBundleIDs) != nil)
        let inBreakOrCurfew = isInBreakOrCurfewProvider?() ?? false
        if inMeeting || inBreakOrCurfew {
            if activeUltradianNudge != nil {
                activeUltradianNudge = nil
                onStateChanged?()
            }
            return
        }

        let thresholdSeconds = TimeInterval(configuration.continuousWorkThresholdMinutes * 60)
        if !hasNudgedForCurrentCycle && continuousWorkSeconds >= thresholdSeconds {
            hasNudgedForCurrentCycle = true
            let elapsedMinutes = max(
                configuration.continuousWorkThresholdMinutes,
                Int((continuousWorkSeconds / 60.0).rounded(.down))
            )
            activeUltradianNudge = UltradianStretchNudgePayload(
                continuousWorkMinutes: elapsedMinutes,
                thresholdMinutes: configuration.continuousWorkThresholdMinutes,
                suggestedBreakMinutes: 5,
                triggeredAt: now
            )
            onStateChanged?()
        }
    }

    public func dismissUltradianNudge() {
        activeUltradianNudge = nil
        continuousWorkSeconds = 0
        hasNudgedForCurrentCycle = false
        lastUltradianSampleDate = nowProvider()
        onStateChanged?()
    }

    public func startUltradianBreak(minutes: Int = 5) {
        let clampedMinutes = max(1, minutes)
        let now = nowProvider()
        activeUltradianNudge = nil
        continuousWorkSeconds = 0
        hasNudgedForCurrentCycle = false
        lastUltradianSampleDate = now
        activeBreakEndsAt = now.addingTimeInterval(TimeInterval(clampedMinutes * 60))
        onStartUltradianBreak?(clampedMinutes)
        onStateChanged?()
    }

    private func reconcileUltradianTimer() {
        resources.cancelUltradianTimerTask()

        guard configuration.ultradianCoachEnabled else {
            continuousWorkSeconds = 0
            hasNudgedForCurrentCycle = false
            activeUltradianNudge = nil
            lastUltradianSampleDate = nil
            return
        }

        guard shouldRunUltradianTimer else { return }
        if lastUltradianSampleDate == nil {
            lastUltradianSampleDate = nowProvider()
        }
        let generation = resources.nextUltradianTimerGeneration()
        let interval = ultradianSampleIntervalSeconds
        let task = Task { @MainActor [weak self] in
            defer {
                self?.resources.clearUltradianTimerTaskIfMatches(generation: generation)
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                self.evaluateUltradianTick()
            }
        }
        resources.setUltradianTimerTask(task, generation: generation)
    }

    // MARK: - Workspace Observers & Persistence

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]
        var nextTokens: [NSObjectProtocol] = []
        nextTokens.reserveCapacity(names.count)
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateMeetingShield()
                }
            }
            nextTokens.append(token)
        }
        let previousTokens = resources.replaceWorkspaceObservers(nextTokens)
        for old in previousTokens {
            center.removeObserver(old)
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let oldTokens = resources.replaceWorkspaceObservers([])
        for token in oldTokens {
            center.removeObserver(token)
        }
    }

    private func persistConfigurationFailSoft() {
        do {
            try store.saveConfiguration(configuration)
        } catch {
            OpenStageLog.app.warning("ContextTriggerStore save failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Minimal AppContainer Wiring Extension

extension SmartContextTriggerCoordinator {
    public func wire(to container: AppContainer) {
        currentWarmPresetsProvider = { [weak container] in
            guard let container else { return [:] }
            let monitors = container.monitorManager.connectedMonitors().filter { !$0.isMirrored }
            var map: [String: DisplayWarmPreset] = [:]
            for monitor in monitors {
                map[monitor.stableKey] = container.displayControlCoordinator.configuration
                    .preference(forDisplayKey: monitor.stableKey)
                    .warmPreset
            }
            return map
        }

        currentSoundscapeConfigProvider = { [weak container] in
            container?.focusIntelligenceCoordinator.focusTracker.configuration.soundscape
                ?? AmbientSoundscapeConfigRecord()
        }

        onApplyWarmPreset = { [weak container] preset, displayKey in
            container?.displayControlCoordinator.setWarmPreset(preset, forDisplayKey: displayKey)
        }

        onRebalanceWorkspace = { [weak container] in
            await container?.retileActiveStage(recordUndo: false)
        }

        isSleepCurfewActiveProvider = { [weak container] in
            guard let dm = container?.dailyRhythmManager else { return false }
            return !dm.isDryRunActive
                && dm.activeBlock?.category == .sleep
                && (dm.currentPhase == .active || dm.currentPhase == .windDown)
        }

        shouldRestoreSoundscapeAfterMeetingProvider = { [weak container] in
            guard let container else { return false }
            let dm = container.dailyRhythmManager
            let isFormalSleepActive = !dm.isDryRunActive
                && dm.activeBlock?.category == .sleep
                && dm.currentPhase == .active
            if isFormalSleepActive || dm.shouldShowFullScreenOverlay {
                return false
            }
            let soundCfg = container.focusIntelligenceCoordinator.focusTracker.configuration.soundscape
            if soundCfg.autoPlayWithDeepWork {
                return dm.isDeepWorkActive
            }
            return true
        }

        onDidRestoreSoundscape = { [weak container] in
            container?.focusIntelligenceCoordinator.markSoundscapeAutoStartedIfDeepWorkActive()
        }

        isInBreakOrCurfewProvider = { [weak container] in
            guard let container else { return false }
            let dm = container.dailyRhythmManager
            return dm.currentPhase == .active
                || dm.currentPhase == .windDown
                || dm.shouldShowFullScreenOverlay
                || dm.isEyeCareBorderActive
                || dm.deepWorkCompletionPromptActive
        }

        onStartUltradianBreak = { [weak container] _ in
            guard let container else { return }
            if container.dailyRhythmManager.isDeepWorkActive {
                Task { @MainActor [weak container] in
                    await container?.dailyRhythmManager.stopDeepWorkShield(completedNaturally: false)
                }
            }
            container.syncDailyRhythmPresentation()
        }

        onStateChanged = { [weak self, weak container] in
            guard let self, let container else { return }
            container.settingsViewModel.syncContextTriggerState(
                config: self.configuration,
                isMeetingShieldActive: self.isMeetingShieldActive,
                activeMeetingBundleID: self.activeMeetingBundleID,
                ultradianContinuousMinutes: Int((self.continuousWorkSeconds / 60.0).rounded(.down))
            )
            container.syncDailyRhythmPresentation()
            container.extensionsCoordinator.notifyMeetingShieldChanged(
                isActive: self.isMeetingShieldActive,
                bundleID: self.activeMeetingBundleID
            )
        }

        container.settingsViewModel.onContextTriggerConfigChanged = { [weak self] updated in
            self?.applyConfiguration(updated)
        }
        let previousFocusSafeRecovery = container.settingsViewModel.onPerformFocusSafeRecovery
        container.settingsViewModel.onPerformFocusSafeRecovery = { [weak self] in
            self?.performSafeRecovery()
            previousFocusSafeRecovery?()
        }

        container.morningHandoffController.onStartUltradianBreak = { [weak self] minutes in
            self?.startUltradianBreak(minutes: minutes)
        }
        container.morningHandoffController.onDismissUltradianNudge = { [weak self] in
            self?.dismissUltradianNudge()
        }
    }
}
