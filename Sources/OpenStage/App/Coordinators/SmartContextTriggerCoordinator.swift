import AppKit
import Combine
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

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

// MARK: - SmartContextTriggerCoordinator

/// Coordinates opt-in Smart Context Triggers & the 90-Minute Ultradian Cadence Coach:
/// 1. External monitor dock/undock warm-preset & optional layout rebalance (500ms settle debounce).
/// 2. Meeting/call shield auto-pausing ambient soundscape & warm tint during active calls and restoring cleanly.
/// 3. Zero-keylogging 90-minute continuous-work Ultradian stretch coach with idle reset, meeting/curfew suppression,
///    and single-click break/dismiss controls.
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

    // Injectable callbacks wired to AppContainer (or fakes in unit tests)
    public var currentWarmPresetsProvider: (() -> [String: DisplayWarmPreset])?
    public var currentSoundscapeConfigProvider: (() -> AmbientSoundscapeConfigRecord)?
    public var onApplyWarmPreset: ((DisplayWarmPreset, String) -> Void)?
    public var onRebalanceWorkspace: (() async -> Void)?
    public var shouldRestoreSoundscapeAfterMeetingProvider: (() -> Bool)?
    public var shouldRestoreWarmPresetAfterMeetingProvider: (() -> Bool)?
    public var isInBreakOrCurfewProvider: (() -> Bool)?
    public var onStartUltradianBreak: ((Int) -> Void)?
    public var onStateChanged: (() -> Void)?

    private let topologyDebounceNanoseconds: UInt64
    private let ultradianSampleIntervalSeconds: TimeInterval
    private let observeWorkspaceNotifications: Bool
    private let shouldRunUltradianTimer: Bool
    private let nowProvider: @Sendable () -> Date

    private var cancellables: Set<AnyCancellable> = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var topologyDebounceTask: Task<Void, Never>?
    private var ultradianTimerTask: Task<Void, Never>?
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
            pausedForSleepOrLockAt = now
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

    public func performSafeRecovery() {
        topologyDebounceTask?.cancel()
        topologyDebounceTask = nil
        ultradianTimerTask?.cancel()
        ultradianTimerTask = nil

        if isMeetingShieldActive {
            restoreMeetingShieldState(forceWarmRestore: true)
        }
        activeUltradianNudge = nil
        activeBreakEndsAt = nil
        continuousWorkSeconds = 0
        hasNudgedForCurrentCycle = false
        lastUltradianSampleDate = nil
        pausedForSleepOrLockAt = nil

        if isStarted {
            reconcileUltradianTimer()
        }
        onStateChanged?()
    }

    public func shutdown() {
        isStarted = false
        topologyDebounceTask?.cancel()
        topologyDebounceTask = nil
        ultradianTimerTask?.cancel()
        ultradianTimerTask = nil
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
        topologyDebounceTask?.cancel()
        let debounceNS = topologyDebounceNanoseconds
        topologyDebounceTask = Task { @MainActor [weak self] in
            if debounceNS > 0 {
                try? await Task.sleep(nanoseconds: debounceNS)
            }
            guard let self, !Task.isCancelled else { return }
            await self.handleSettledTopologyChange(change)
        }
    }

    public func handleSettledTopologyChange(_ change: DisplayTopologyChange) async {
        let currentMonitors = topologyProvider.connectedMonitors()
        let effectiveMonitors = currentMonitors.isEmpty ? change.monitors : currentMonitors
        let currentExternalKeys = Self.externalDisplayKeys(from: effectiveMonitors)
        let newlyConnectedExternalKeys = currentExternalKeys.subtracting(knownExternalDisplayKeys)
        let topologyChanged = (currentExternalKeys != knownExternalDisplayKeys) || !change.events.isEmpty
        knownExternalDisplayKeys = currentExternalKeys

        if !newlyConnectedExternalKeys.isEmpty,
           let warmPreset = configuration.applyWarmPresetOnExternalConnect,
           !isMeetingShieldActive {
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

        let currentPresets = currentWarmPresetsProvider?() ?? [:]
        var suspendedWarmPresets: [String: DisplayWarmPreset] = [:]
        for displayKey in currentPresets.keys.sorted() {
            if let preset = currentPresets[displayKey], preset != .daylight {
                suspendedWarmPresets[displayKey] = preset
                onApplyWarmPreset?(.daylight, displayKey)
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

        let shouldRestoreSound = !forceWarmRestore
            && saved.wasSoundscapePlaying
            && (shouldRestoreSoundscapeAfterMeetingProvider?() ?? true)
        if shouldRestoreSound {
            soundscapeEngine.play(
                kind: saved.soundscapeKind,
                volume: saved.soundscapeVolume,
                fadeInSeconds: saved.soundscapeFadeInSeconds
            )
        }

        let shouldRestoreWarm = forceWarmRestore
            || (shouldRestoreWarmPresetAfterMeetingProvider?() ?? true)
        if shouldRestoreWarm {
            for displayKey in saved.priorWarmPresetsByDisplayKey.keys.sorted() {
                if let preset = saved.priorWarmPresetsByDisplayKey[displayKey] {
                    onApplyWarmPreset?(preset, displayKey)
                }
            }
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
        ultradianTimerTask?.cancel()
        ultradianTimerTask = nil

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
        let interval = ultradianSampleIntervalSeconds
        ultradianTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                self.evaluateUltradianTick()
            }
        }
    }

    // MARK: - Workspace Observers & Persistence

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateMeetingShield()
                }
            }
            workspaceObservers.append(token)
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            center.removeObserver(token)
        }
        workspaceObservers.removeAll()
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

        shouldRestoreSoundscapeAfterMeetingProvider = { [weak container] in
            guard let container else { return false }
            let soundCfg = container.focusIntelligenceCoordinator.focusTracker.configuration.soundscape
            if soundCfg.autoPlayWithDeepWork {
                return container.dailyRhythmManager.isDeepWorkActive
            }
            return true
        }

        shouldRestoreWarmPresetAfterMeetingProvider = { [weak container] in
            guard let container else { return false }
            return !container.dailyRhythmManager.shouldShowFullScreenOverlay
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
