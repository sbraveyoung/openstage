import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import os

// MARK: - Coordinator Result Types

public enum RuleMutationOutcome: Sendable, Equatable {
    case appliedImmediately
    case stagedForTomorrow
    case rejected([DailyRhythmValidationError])
}

public enum EmergencyPassOutcome: Sendable, Equatable {
    case granted(expiresAt: Date)
    case countdownIncomplete(remaining: Int)
    case phraseMismatch
    case quotaExhausted
    case noActiveBlock
}

public enum DailyRhythmPreviewMode: String, Sendable, Equatable, CaseIterable, Identifiable {
    case gentleReminder
    case focusedBreakOverlay
    case strictCurfewPassModal
    case lockStagesOnlyBanner
    case fullScreenSleepOverlay

    public var id: String { rawValue }
}

public struct DisplayDimmingTestResult: Sendable, Equatable {
    public let succeeded: Bool
    public let usedHardwareDDC: Bool
    public let message: String

    public init(succeeded: Bool, usedHardwareDDC: Bool, message: String) {
        self.succeeded = succeeded
        self.usedHardwareDDC = usedHardwareDDC
        self.message = message
    }
}

/// Bridges `UserActionProcessSupervisor` to `CommandBackedSystemShortcutRunner` inside `OpenStageCore`
/// so Shortcuts run with process-group isolation, bounded pipe capture, and timeout escalation.
public func makeSupervisedShortcutRunner(
    supervisor: any UserActionProcessSupervising = UserActionProcessSupervisor()
) -> CommandBackedSystemShortcutRunner {
    CommandBackedSystemShortcutRunner { executable, arguments, timeout in
        let request = SupervisedProcessRequest(
            executablePath: executable,
            arguments: arguments,
            timeout: timeout
        )
        do {
            let result = try await supervisor.runCommand(request)
            return ShortcutCommandOutput(
                exitCode: result.exitCode,
                stdout: result.stdout,
                stderr: result.stderr,
                timedOut: false
            )
        } catch let UserActionProcessError.timedOut(partial) {
            return ShortcutCommandOutput(
                exitCode: partial.exitCode,
                stdout: partial.stdout,
                stderr: partial.stderr,
                timedOut: true
            )
        } catch {
            return ShortcutCommandOutput(
                exitCode: 126,
                stdout: "",
                stderr: error.localizedDescription,
                timedOut: false
            )
        }
    }
}

// MARK: - DailyRhythmManager Coordinator

@MainActor
@Observable
public final class DailyRhythmManager {
    public static let requiredEmergencyCountdownSeconds: Int = 60

    public private(set) var configuration: DailyRhythmConfigurationRecord
    public private(set) var runtimeState: DailyRhythmRuntimeStateRecord
    public private(set) var journal: DailyRhythmJournalRecord
    public private(set) var currentPhase: CurfewPhase = .idle
    public private(set) var activeBlock: RhythmBlockRecord?
    public private(set) var currentPhaseEndsAt: Date?
    public private(set) var isInPreDisconnectWarning: Bool = false
    public private(set) var warmTintOpacity: Double = 0.0
    public private(set) var ddcStatusMessage: String?
    public private(set) var ddcHardwareAvailable: Bool?
    public private(set) var availableShortcuts: [String] = []
    public private(set) var lastLoadWarning: String?
    public private(set) var activeCircadianNudge: ScheduledCircadianNudge?
    public private(set) var pendingMorningShutdownNote: ShutdownNoteRecord?
    public private(set) var shouldShowMorningCheckIn: Bool = false
    public private(set) var lastInterceptedRelaunchBundleID: String?
    public private(set) var activePreviewMode: DailyRhythmPreviewMode?
    public private(set) var previewOverlayBlock: RhythmBlockRecord?
    public private(set) var previewEndsAt: Date?
    public var isDryRunOverlayPreviewActive: Bool {
        switch activePreviewMode {
        case .focusedBreakOverlay, .strictCurfewPassModal, .fullScreenSleepOverlay:
            return true
        case .gentleReminder, .lockStagesOnlyBanner, .none:
            return false
        }
    }
    public var isGentleReminderPreviewActive: Bool {
        activePreviewMode == .gentleReminder
    }
    public var isLockStagesOnlyPreviewActive: Bool {
        activePreviewMode == .lockStagesOnlyBanner
    }
    public var isDryRunScheduledPopupActive: Bool {
        isDryRunActive && currentPhase == .active && activeBlock != nil && !isDryRunOverlayPreviewActive
    }
    public var shouldShowLockStagesOnlyBanner: Bool {
        if isLockStagesOnlyPreviewActive {
            return true
        }
        guard currentPhase == .active,
              let block = activeBlock else {
            return false
        }
        return block.desktopInterceptionMode == .lockWorkStagesOnly
    }
    public private(set) var currentExerciseSnack: ExerciseSnackRecord?
    public private(set) var isEyeCareBorderActive: Bool = false
    public private(set) var eyeCareRemainingSeconds: Int = 0
    public private(set) var deepWorkCompletionPromptActive: Bool = false
    public private(set) var phoneStatusState: PhoneStatusServerState = .stopped
    public private(set) var isSystemScreenLocked: Bool = false
    public private(set) var lastSleepSettleActionAt: Date?
    public var isDisplayAwakeAssertionHeld: Bool { lockController.isDisplayAwakeAssertionHeld }
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored
    public let store: any DailyRhythmStoring
    @ObservationIgnored
    public let scheduler: DailyRhythmScheduler
    @ObservationIgnored
    public let ddcController: any DisplayBrightnessControlling
    @ObservationIgnored
    public let shortcutRunner: any SystemShortcutRunning
    @ObservationIgnored
    public let remoteController: any RemoteEntrypointControlling
    @ObservationIgnored
    public let audioGuide: any SleepAudioGuiding
    @ObservationIgnored
    public let ambientSoundscape: (any AmbientSoundscapeSynthesizing)?
    @ObservationIgnored
    public let lockController: any SystemLockAndWakeControlling
    @ObservationIgnored
    public let phoneStatusServer: any PhoneStatusServing
    @ObservationIgnored
    private let sleepSettleDelayOverrideSeconds: TimeInterval?
    @ObservationIgnored
    public weak var stageManager: StageManager?
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private let calendar: Calendar
    @ObservationIgnored
    private var scheduledTimerTask: Task<Void, Never>?
    @ObservationIgnored
    private var eyeCareTask: Task<Void, Never>?
    @ObservationIgnored
    private var eyeCareCountdownTask: Task<Void, Never>?
    @ObservationIgnored
    private var deepWorkTimerTask: Task<Void, Never>?
    @ObservationIgnored
    private var dryRunRestoreTask: Task<Void, Never>?
    @ObservationIgnored
    private var sleepSettleTask: Task<Void, Never>?
    @ObservationIgnored
    private var phoneBridgeGeneration: UInt64 = 0
    @ObservationIgnored
    private var phoneBridgeStoppedGeneration: UInt64 = 0
    @ObservationIgnored
    private var isCurtainPassModalOpen: Bool = false
    @ObservationIgnored
    private var confirmedQuitOverrideForCycleKey: String?
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var hasEnforcedCurrentActiveCycle: Bool = false
    @ObservationIgnored
    private var lastFiredStartKey: String?
    @ObservationIgnored
    private var dismissedWindDownCycleKey: String?
    @ObservationIgnored
    private var blockedBundleIDsBox = BlockedBundleIDsBox()

    @ObservationIgnored
    public var onPresentationStateChanged: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRequestQuitGuardUI: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onStageSwitchBlocked: (@MainActor (StageID, RhythmBlockRecord?) -> Void)?
    @ObservationIgnored
    public var onForceReCoverCurtain: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onDeepWorkStateChanged: (@MainActor (Bool) -> Void)?

    public var isDryRunActive: Bool {
        configuration.dryRunModeEnabled
    }

    public var dryRunElapsedDays: Int {
        guard let start = configuration.dryRunStartedAt else { return 1 }
        let startDay = calendar.startOfDay(for: start)
        let today = calendar.startOfDay(for: nowProvider())
        let days = calendar.dateComponents([.day], from: startDay, to: today).day ?? 0
        return max(1, days + 1)
    }

    public var isDeepWorkActive: Bool {
        guard let session = runtimeState.activeDeepWorkSession else { return false }
        return session.endsAt > nowProvider()
    }

    public var deepWorkEndsAt: Date? {
        guard isDeepWorkActive else { return nil }
        return runtimeState.activeDeepWorkSession?.endsAt
    }

    public var deepWorkFocusLabel: String {
        guard isDeepWorkActive else { return "" }
        return runtimeState.activeDeepWorkSession?.focusLabel ?? ""
    }

    public var shouldShowFullScreenOverlay: Bool {
        if isDryRunOverlayPreviewActive {
            return true
        }
        guard currentPhase == .active,
              let block = activeBlock else {
            return false
        }
        return block.showFullScreenOverlay && block.enforcementLevel != .gentleReminder
    }

    public var overlayDisplayBlock: RhythmBlockRecord? {
        if isDryRunOverlayPreviewActive {
            return previewOverlayBlock ?? activeBlock ?? configuration.blocks.first ?? .afternoonExerciseTemplate()
        }
        return activeBlock
    }

    public var shouldShowGentleReminderCard: Bool {
        guard currentPhase == .active,
              let block = activeBlock else {
            return false
        }
        return block.enforcementLevel == .gentleReminder || (!block.showFullScreenOverlay && !block.lockWorkStages)
    }

    public var shouldShowWindDownCard: Bool {
        guard currentPhase == .windDown,
              let block = activeBlock,
              block.category == .sleep else {
            return false
        }
        let key = currentWindDownDismissKey()
        return key == nil || dismissedWindDownCycleKey != key
    }

    public var shouldShowUpcomingBreakBanner: Bool {
        guard currentPhase == .windDown,
              let block = activeBlock,
              block.category != .sleep else {
            return false
        }
        let key = currentWindDownDismissKey()
        return key == nil || dismissedWindDownCycleKey != key
    }

    public func dismissWindDownCardForCurrentCycle() {
        dismissedWindDownCycleKey = currentWindDownDismissKey()
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func clearWindDownDismissal() {
        dismissedWindDownCycleKey = nil
    }

    private func currentWindDownDismissKey() -> String? {
        guard let block = activeBlock else { return nil }
        return "\(block.id.uuidString):\(runtimeState.cycleKey ?? "")"
    }

    public var remainingEmergencyPassesInCycle: Int {
        guard let block = activeBlock else { return 0 }
        return max(0, block.maxEmergencyPassesPerBlock - runtimeState.passesUsedInCycle)
    }

    public init(
        store: any DailyRhythmStoring,
        stageManager: StageManager?,
        ddcController: any DisplayBrightnessControlling = NoOpDisplayBrightnessController(),
        shortcutRunner: any SystemShortcutRunning = NoOpSystemShortcutRunner(),
        remoteController: any RemoteEntrypointControlling = NoOpRemoteEntrypointController(),
        audioGuide: any SleepAudioGuiding = NoOpSleepAudioGuide(),
        ambientSoundscape: (any AmbientSoundscapeSynthesizing)? = nil,
        lockController: any SystemLockAndWakeControlling = NoOpSystemLockAndWakeController(),
        phoneStatusServer: any PhoneStatusServing = NoOpPhoneStatusServer(),
        sleepSettleDelayOverrideSeconds: TimeInterval? = nil,
        scheduler: DailyRhythmScheduler = DailyRhythmScheduler(),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.store = store
        self.stageManager = stageManager
        self.ddcController = ddcController
        self.shortcutRunner = shortcutRunner
        self.remoteController = remoteController
        self.ambientSoundscape = ambientSoundscape
        if let ambientSoundscape {
            self.audioGuide = SleepAudioMutexGuide(wrapped: audioGuide, soundscape: ambientSoundscape)
        } else {
            self.audioGuide = audioGuide
        }
        self.lockController = lockController
        self.phoneStatusServer = phoneStatusServer
        self.sleepSettleDelayOverrideSeconds = sleepSettleDelayOverrideSeconds
        self.scheduler = scheduler
        self.nowProvider = now
        self.calendar = calendar

        let configResult = store.loadConfiguration()
        let runtimeResult = store.loadRuntimeState()
        let journalResult = store.loadJournal()
        self.configuration = configResult.value
        self.runtimeState = runtimeResult.value
        self.journal = journalResult.value
        self.lastLoadWarning = [configResult.warning, runtimeResult.warning, journalResult.warning]
            .compactMap { $0 }
            .joined(separator: " | ")
            .nilIfEmpty
        self.currentPhase = runtimeResult.value.phase
        self.currentExerciseSnack = configResult.value.exerciseSnacks.first(where: \.enabled)
        if let mutexGuide = self.audioGuide as? SleepAudioMutexGuide {
            mutexGuide.setOnDidFadeOutSoundscape { [weak self] in
                Task { @MainActor [weak self] in
                    self?.revision &+= 1
                    self?.onPresentationStateChanged?()
                }
            }
        }
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        if configuration.dryRunModeEnabled && configuration.dryRunStartedAt == nil {
            configuration.dryRunStartedAt = nowProvider()
            try? store.saveConfiguration(configuration)
        }
        attachStageSwitchGuard()
        await reconcileNow()
        restartEyeCareSchedulerIfNeeded()
        scheduleDeepWorkTimerIfNeeded()
        if configuration.phoneStatusBridge.enabled {
            let bridge = configuration.phoneStatusBridge
            phoneBridgeGeneration &+= 1
            let gen = phoneBridgeGeneration
            pushPhoneStatusSnapshot()
            let result = await phoneStatusServer.start(
                preferredPort: bridge.preferredPort,
                registerWithDevgate: bridge.registerWithDevgate,
                serviceName: bridge.serviceName
            )
            if phoneBridgeGeneration == gen && isStarted && configuration.phoneStatusBridge.enabled {
                phoneStatusState = result
                pushPhoneStatusSnapshot()
            } else if !isStarted
                || !configuration.phoneStatusBridge.enabled
                || (phoneBridgeStoppedGeneration > gen && phoneBridgeGeneration == phoneBridgeStoppedGeneration) {
                await phoneStatusServer.stop()
                if phoneBridgeGeneration == gen || phoneBridgeGeneration == phoneBridgeStoppedGeneration {
                    phoneStatusState = .stopped
                }
            }
        }
        await refreshInstalledShortcuts()
    }

    /// Synchronous teardown; `phoneStatusServer.stop()` runs best-effort in a detached task.
    /// Call `shutdownAndAwaitCleanup()` from async contexts needing guaranteed route removal.
    public func shutdown() {
        isStarted = false
        scheduledTimerTask?.cancel()
        scheduledTimerTask = nil
        eyeCareTask?.cancel()
        eyeCareTask = nil
        eyeCareCountdownTask?.cancel()
        eyeCareCountdownTask = nil
        deepWorkTimerTask?.cancel()
        deepWorkTimerTask = nil
        dryRunRestoreTask?.cancel()
        dryRunRestoreTask = nil
        sleepSettleTask?.cancel()
        sleepSettleTask = nil
        phoneBridgeGeneration &+= 1
        phoneBridgeStoppedGeneration = phoneBridgeGeneration
        lockController.releaseDisplayAwakeAssertion()
        let server = phoneStatusServer
        Task {
            await server.stop()
        }
        phoneStatusState = .stopped
        remoteController.stopRelaunchObserver()
        audioGuide.stopAll()
        ambientSoundscape?.stopImmediately()
        flushRuntimeState()
    }

    public func shutdownAndAwaitCleanup() async {
        isStarted = false
        scheduledTimerTask?.cancel()
        scheduledTimerTask = nil
        eyeCareTask?.cancel()
        eyeCareTask = nil
        eyeCareCountdownTask?.cancel()
        eyeCareCountdownTask = nil
        deepWorkTimerTask?.cancel()
        deepWorkTimerTask = nil
        dryRunRestoreTask?.cancel()
        dryRunRestoreTask = nil
        sleepSettleTask?.cancel()
        sleepSettleTask = nil
        phoneBridgeGeneration &+= 1
        phoneBridgeStoppedGeneration = phoneBridgeGeneration
        lockController.releaseDisplayAwakeAssertion()
        await phoneStatusServer.stop()
        phoneStatusState = .stopped
        remoteController.stopRelaunchObserver()
        audioGuide.stopAll()
        ambientSoundscape?.stopImmediately()
        flushRuntimeState()
    }

    public func flushRuntimeState() {
        try? store.saveRuntimeState(runtimeState)
    }

    #if DEBUG
    var hasActiveEyeCareTaskForTesting: Bool {
        eyeCareTask != nil
    }

    func setTestingActivePhaseForQuitGuard(block: RhythmBlockRecord, cycleKey: String) {
        activeBlock = block
        currentPhase = .active
        runtimeState.activeBlockID = block.id
        runtimeState.cycleKey = cycleKey
        runtimeState.phase = .active
        confirmedQuitOverrideForCycleKey = nil
        hasEnforcedCurrentActiveCycle = true
    }
    #endif

    public func attachStageSwitchGuard() {
        guard let stageManager else { return }
        stageManager.stageSwitchGuard = { [weak self] targetStageID, _ in
            guard let self else { return true }
            return !self.isStageLocked(targetStageID)
        }
        stageManager.onStageSwitchBlockedByGuard = { [weak self] targetStageID, _ in
            guard let self else { return }
            self.onStageSwitchBlocked?(targetStageID, self.activeBlock)
        }
    }

    public func isStageLocked(_ stageID: StageID) -> Bool {
        if let session = runtimeState.activeDeepWorkSession,
           session.endsAt > nowProvider(),
           session.shieldedStageIDs.contains(stageID.rawValue) {
            return true
        }
        guard !isDryRunActive,
              currentPhase == .active,
              let block = activeBlock,
              block.enforcementLevel != .gentleReminder,
              block.lockWorkStages else {
            return false
        }
        return block.lockedStageIDs.contains(stageID.rawValue)
    }

    public func shouldInterceptQuit(at date: Date? = nil) -> Bool {
        _ = date
        guard !isDryRunActive,
              currentPhase == .active,
              let block = activeBlock,
              block.enabled,
              block.enforcementLevel == .strictCurfew,
              (block.showFullScreenOverlay || block.lockWorkStages) else {
            return false
        }
        if let cycle = runtimeState.cycleKey, confirmedQuitOverrideForCycleKey == cycle {
            return false
        }
        return true
    }

    // MARK: - Core Wall-Clock Reconciliation

    public func reconcileNow() async {
        let now = nowProvider()
        let currentCycle = DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)

        // Apply any pending tomorrow edits whose effective date has arrived and no block is locked.
        await applyEligiblePendingEditsIfSafe(currentCycleKey: currentCycle, at: now)

        let eval = scheduler.evaluatePhase(config: configuration, runtime: runtimeState, at: now, calendar: calendar)
        let previousPhase = currentPhase
        let previousCycle = runtimeState.cycleKey
        let previousBlockID = runtimeState.activeBlockID

        let transitionedOutOfEnforcement = (previousPhase == .active || previousPhase == .temporaryPass || previousPhase == .windDown)
            && (eval.phase == .idle || eval.phase == .preWindDownCue || eval.cycleKey != previousCycle)

        if transitionedOutOfEnforcement {
            await handleCycleEnded(
                endedBlockID: previousBlockID,
                endedCycleKey: previousCycle,
                at: now
            )
        } else if eval.phase == .idle {
            // Post-crash/reboot recovery when prior run exited mid-curfew past block end.
            if !runtimeState.closedAppIdentifiers.isEmpty
                || !runtimeState.pausedServiceIdentifiers.isEmpty
                || !runtimeState.savedDisplayBrightnessEntries.isEmpty {
                await restoreClosedTargetsAndBrightness(reason: "startupRecovery")
            }
        }

        // Update state fields.
        currentPhase = eval.phase
        activeBlock = eval.activeBlock
        currentPhaseEndsAt = eval.phaseEndsAt
        isInPreDisconnectWarning = eval.isInPreDisconnectWarning

        let cycleChanged = (eval.cycleKey != previousCycle) || (eval.activeBlock?.id != previousBlockID)
        if cycleChanged {
            runtimeState.activeBlockID = eval.activeBlock?.id
            runtimeState.cycleKey = eval.cycleKey
            if eval.phase != .temporaryPass {
                runtimeState.passesUsedInCycle = 0
                runtimeState.activePassEndsAt = nil
            }
            runtimeState.preDisconnectWarningShownForCycle = false
        }
        runtimeState.phase = eval.phase
        runtimeState.phaseEndsAt = eval.phaseEndsAt
        runtimeState.lastReconciledAt = now
        if eval.isInPreDisconnectWarning {
            runtimeState.preDisconnectWarningShownForCycle = true
        }

        // Phase entry side effects.
        switch eval.phase {
        case .idle:
            warmTintOpacity = 0.0
            updateBlockedBundleIDs([])
            remoteController.stopRelaunchObserver()

        case .preWindDownCue:
            warmTintOpacity = 0.0
            if let window = eval.window, configuration.circadianNudges.noNewBigTaskEnabled {
                deliverNudgeOnce(kind: .noNewBigTask, cycleKey: window.cycleKey, triggerAt: window.preWindDownStart)
            }

        case .windDown:
            if !isDryRunActive && configuration.circadianDisplay.warmOverlayEnabled && eval.activeBlock?.category == .sleep {
                warmTintOpacity = configuration.circadianDisplay.warmOverlayMaxOpacity * 0.65
            } else {
                warmTintOpacity = 0.0
            }
            if !isDryRunActive && previousPhase != .windDown, let block = eval.activeBlock {
                if block.category == .sleep, configuration.circadianDisplay.ddcDimmingEnabled {
                    await captureAndDimExternalDisplays()
                }
                fireShortcutAsync(named: block.onWindDownStartShortcutName, hookKey: "\(block.id.uuidString).windDownStart")
            }

        case .active:
            if let block = eval.activeBlock {
                _ = block
                if isDryRunActive {
                    warmTintOpacity = 0.0
                    hasEnforcedCurrentActiveCycle = false
                    updateBlockedBundleIDs([])
                    remoteController.stopRelaunchObserver()
                    // Scheduled Dry-Run blocks present their real popups/curtains (dismissible) instead of a simulation card.
                } else {
                    if configuration.circadianDisplay.warmOverlayEnabled && block.category == .sleep {
                        warmTintOpacity = configuration.circadianDisplay.warmOverlayMaxOpacity
                    } else {
                        warmTintOpacity = 0.0
                    }
                    if previousPhase != .active || cycleChanged || !hasEnforcedCurrentActiveCycle {
                        if block.category == .sleep, ambientSoundscape?.isPlaying == true {
                            ambientSoundscape?.fadeOutAndStop(fadeOutSeconds: 1.5)
                        }
                        if block.category == .sleep, configuration.circadianDisplay.ddcDimmingEnabled {
                            await captureAndDimExternalDisplays()
                        }
                        if block.enforcementLevel != .gentleReminder {
                            await enforceStageLock(for: block)
                        }
                        if block.disconnectRemoteEntrypoints && block.enforcementLevel == .strictCurfew {
                            await disconnectSelectedRemoteTargets(for: block)
                        } else {
                            updateBlockedBundleIDs([])
                            remoteController.stopRelaunchObserver()
                        }
                        hasEnforcedCurrentActiveCycle = true
                        let startKey = "\(block.id.uuidString):\(eval.cycleKey ?? "")"
                        if lastFiredStartKey != startKey {
                            lastFiredStartKey = startKey
                            fireShortcutAsync(named: block.onStartShortcutName, hookKey: "\(block.id.uuidString).start")
                        }
                    }
                }
            }

        case .temporaryPass:
            warmTintOpacity = 0.0
            hasEnforcedCurrentActiveCycle = false
            updateBlockedBundleIDs([])
            remoteController.stopRelaunchObserver()
            audioGuide.stopAll()
            if previousPhase == .active {
                _ = await restoreExternalDisplayBrightnessEntries()
            }

        case .ended:
            warmTintOpacity = 0.0
        }

        if let session = runtimeState.activeDeepWorkSession, session.endsAt <= now {
            await stopDeepWorkShield(completedNaturally: true)
        }

        evaluateScheduledCircadianNudges(at: now)
        trimDeliveredNudgeKeys(referenceDate: now)
        pruneStaleSnoozeAndDismissals(at: now)
        try? store.saveRuntimeState(runtimeState)
        syncDisplayAwakeAssertion()
        syncSleepSettleTimer()
        pushPhoneStatusSnapshot()
        revision &+= 1
        onPresentationStateChanged?()
        scheduleNextBoundaryTimer(nextAt: eval.nextTransitionAt, now: now)
    }

    // MARK: - Rules, Templates & Same-Day Commitment Lock

    @discardableResult
    public func applyConfiguration(_ newConfig: DailyRhythmConfigurationRecord) throws -> [DailyRhythmValidationError] {
        let protected = RemoteEntrypointSafetyDenylist.protectedIdentifiers()
        let errors = scheduler.validateConfiguration(newConfig, protectedIdentifiers: protected)
        guard errors.isEmpty else { return errors }
        configuration = newConfig
        try store.saveConfiguration(configuration)
        syncDisplayAwakeAssertion()
        syncSleepSettleTimer()
        pushPhoneStatusSnapshot()
        revision &+= 1
        return []
    }

    /// Reconciles live `eyeCare202020` scheduler/border, `phoneStatusServer`, and wall-clock phase
    /// after a committed SettingsBackup import or `resetAllSettingsToDefaults()`.
    public func reconcileLiveSubsystemsAfterBackupCommit(
        previousConfig: DailyRhythmConfigurationRecord
    ) async {
        if !configuration.eyeCare202020.enabled {
            dismissEyeCareBorder()
        }
        let eyeCareChanged = (configuration.eyeCare202020 != previousConfig.eyeCare202020)
        let eyeCareTaskMismatch = (configuration.eyeCare202020.enabled && isStarted && eyeCareTask == nil)
            || (!configuration.eyeCare202020.enabled && eyeCareTask != nil)
        if eyeCareChanged || eyeCareTaskMismatch {
            restartEyeCareSchedulerIfNeeded()
        }

        let nextBridge = configuration.phoneStatusBridge
        let prevBridge = previousConfig.phoneStatusBridge
        let bridgeChanged = (nextBridge != prevBridge)
        let runningMismatch: Bool = {
            switch phoneStatusState {
            case .stopped:
                return nextBridge.enabled && isStarted
            case .running, .failed:
                return !nextBridge.enabled
            }
        }()

        if bridgeChanged || runningMismatch {
            phoneBridgeGeneration &+= 1
            let gen = phoneBridgeGeneration
            if nextBridge.enabled && isStarted {
                pushPhoneStatusSnapshot()
                let started = await phoneStatusServer.start(
                    preferredPort: nextBridge.preferredPort,
                    registerWithDevgate: nextBridge.registerWithDevgate,
                    serviceName: nextBridge.serviceName
                )
                if phoneBridgeGeneration == gen && isStarted && configuration.phoneStatusBridge.enabled {
                    phoneStatusState = started
                    pushPhoneStatusSnapshot()
                } else if !isStarted
                    || !configuration.phoneStatusBridge.enabled
                    || (phoneBridgeStoppedGeneration > gen && phoneBridgeGeneration == phoneBridgeStoppedGeneration) {
                    await phoneStatusServer.stop()
                    if phoneBridgeGeneration == gen || phoneBridgeGeneration == phoneBridgeStoppedGeneration {
                        phoneStatusState = .stopped
                    }
                }
            } else {
                phoneBridgeStoppedGeneration = gen
                await phoneStatusServer.stop()
                if phoneBridgeGeneration == gen {
                    phoneStatusState = .stopped
                }
            }
            revision &+= 1
            onPresentationStateChanged?()
        }

        await reconcileNow()
    }

    @discardableResult
    public func addTemplateBlock(_ template: RhythmBlockRecord) throws -> RuleMutationOutcome {
        var next = configuration
        next.blocks.append(template)
        let errors = scheduler.validateConfiguration(next, protectedIdentifiers: RemoteEntrypointSafetyDenylist.protectedIdentifiers())
        guard errors.isEmpty else { return .rejected(errors) }
        configuration = next
        try store.saveConfiguration(configuration)
        awaitReconcileInBackground()
        revision &+= 1
        return .appliedImmediately
    }

    /// Resolves an existing built-in template block, including legacy V1 records whose `templateKey` is `nil`.
    public func existingBlock(matchingTemplateKey key: String) -> RhythmBlockRecord? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        if let exact = configuration.blocks.first(where: { $0.templateKey?.lowercased() == normalized }) {
            return exact
        }
        let legacyBlocks = configuration.blocks.filter { $0.templateKey == nil }
        switch normalized {
        case "sleep":
            return legacyBlocks.first { $0.category == .sleep }
        case "exercise":
            return legacyBlocks.first { $0.category == .exercise }
        case "lunch":
            if let byName = legacyBlocks.first(where: {
                let lower = $0.name.lowercased()
                return $0.category == .meal && (lower.contains("lunch") || $0.name.contains("午饭") || $0.name.contains("午餐"))
            }) {
                return byName
            }
            return legacyBlocks.first {
                let lower = $0.name.lowercased()
                return $0.category == .meal
                    && !lower.contains("dinner")
                    && !$0.name.contains("晚饭")
                    && !$0.name.contains("晚餐")
                    && !lower.contains("breakfast")
                    && !$0.name.contains("早饭")
                    && !$0.name.contains("早餐")
                    && $0.startMinutes >= 600
                    && $0.startMinutes < 960
            }
        case "dinner":
            if let byName = legacyBlocks.first(where: {
                let lower = $0.name.lowercased()
                return $0.category == .meal && (lower.contains("dinner") || $0.name.contains("晚饭") || $0.name.contains("晚餐"))
            }) {
                return byName
            }
            return legacyBlocks.first {
                let lower = $0.name.lowercased()
                return $0.category == .meal
                    && !lower.contains("lunch")
                    && !$0.name.contains("午饭")
                    && !$0.name.contains("午餐")
                    && !lower.contains("breakfast")
                    && !$0.name.contains("早饭")
                    && !$0.name.contains("早餐")
                    && $0.startMinutes >= 960
            }
        default:
            return nil
        }
    }

    /// Idempotently selects an existing built-in template block instead of duplicating it.
    @discardableResult
    public func addOrSelectTemplateBlock(_ template: RhythmBlockRecord) throws -> (outcome: RuleMutationOutcome, blockID: UUID) {
        if let key = template.templateKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !key.isEmpty,
           let existing = existingBlock(matchingTemplateKey: key) {
            return (.appliedImmediately, existing.id)
        }
        let outcome = try addTemplateBlock(template)
        let id = (outcome == .appliedImmediately) ? template.id : (configuration.blocks.first?.id ?? template.id)
        return (outcome, id)
    }

    @discardableResult
    public func setDryRunMode(_ enabled: Bool) throws -> RuleMutationOutcome {
        let now = nowProvider()
        if enabled {
            let locked = configuration.blocks.contains {
                scheduler.isInCommitmentLock(block: $0, config: configuration, at: now, calendar: calendar)
            }
            if locked {
                return .rejected([.cannotEnableDryRunDuringLock])
            }
        }
        dryRunRestoreTask?.cancel()
        dryRunRestoreTask = nil
        configuration.dryRunModeEnabled = enabled
        if enabled && configuration.dryRunStartedAt == nil {
            configuration.dryRunStartedAt = now
        }
        activePreviewMode = nil
        previewOverlayBlock = nil
        previewEndsAt = nil
        try store.saveConfiguration(configuration)
        if enabled {
            warmTintOpacity = 0.0
            hasEnforcedCurrentActiveCycle = false
            updateBlockedBundleIDs([])
            remoteController.stopRelaunchObserver()
            stageManager?.restoreCurfewStashedWindows()
            dryRunRestoreTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.restoreClosedTargetsAndBrightness(reason: "dryRunEnabled")
                guard !Task.isCancelled else { return }
                await self.reconcileNow()
            }
        } else {
            awaitReconcileInBackground()
        }
        revision &+= 1
        onPresentationStateChanged?()
        return .appliedImmediately
    }

    public func approveFormalMode() throws {
        _ = try setDryRunMode(false)
    }

    public func openPreview(_ mode: DailyRhythmPreviewMode, for block: RhythmBlockRecord? = nil) {
        let now = nowProvider()
        var copy: RhythmBlockRecord
        switch mode {
        case .gentleReminder:
            let base = (block?.enforcementLevel == .gentleReminder ? block : nil)
                ?? configuration.blocks.first(where: { $0.enforcementLevel == .gentleReminder })
                ?? configuration.blocks.first(where: { $0.category == .meal })
                ?? .lunchTemplate()
            copy = base
            copy.enforcementLevel = .gentleReminder
            copy.desktopInterceptionMode = .reminderCard
            copy.allowSnooze = true
            copy.allowEarlyDismiss = true
            if currentExerciseSnack == nil {
                currentExerciseSnack = configuration.exerciseSnacks.first(where: \.enabled) ?? ExerciseSnackRecord.defaults().first
            }
            previewEndsAt = now.addingTimeInterval(30 * 60)

        case .focusedBreakOverlay:
            let base = (block?.category != .sleep ? block : nil)
                ?? configuration.blocks.first(where: { $0.category == .exercise })
                ?? .afternoonExerciseTemplate()
            copy = base
            if copy.category == .sleep { copy.category = .exercise }
            copy.enforcementLevel = .focusedBreak
            copy.desktopInterceptionMode = .fullScreenOverlay
            copy.allowSnooze = true
            copy.allowEarlyDismiss = true
            copy.earlyDismissWaitSeconds = max(5, copy.earlyDismissWaitSeconds)
            if currentExerciseSnack == nil {
                currentExerciseSnack = configuration.exerciseSnacks.first(where: \.enabled) ?? ExerciseSnackRecord.defaults().first
            }
            previewEndsAt = now.addingTimeInterval(45 * 60)

        case .strictCurfewPassModal:
            let base = (block?.category == .sleep ? block : nil)
                ?? configuration.blocks.first(where: { $0.category == .sleep })
                ?? .sleepTemplate()
            copy = base
            copy.category = .sleep
            copy.enforcementLevel = .strictCurfew
            copy.desktopInterceptionMode = .fullScreenOverlay
            copy.disconnectRemoteEntrypoints = true
            previewEndsAt = now.addingTimeInterval(6 * 3600)

        case .lockStagesOnlyBanner:
            let base = block
                ?? configuration.blocks.first(where: { $0.category == .exercise })
                ?? .afternoonExerciseTemplate()
            copy = base
            copy.desktopInterceptionMode = .lockWorkStagesOnly
            if copy.enforcementLevel == .gentleReminder {
                copy.enforcementLevel = .focusedBreak
            }
            previewEndsAt = now.addingTimeInterval(45 * 60)

        case .fullScreenSleepOverlay:
            let base = (block?.category == .sleep ? block : nil)
                ?? configuration.blocks.first(where: { $0.category == .sleep })
                ?? .sleepTemplate()
            copy = base
            copy.category = .sleep
            copy.enforcementLevel = .strictCurfew
            copy.desktopInterceptionMode = .fullScreenOverlay
            previewEndsAt = now.addingTimeInterval(7 * 3600)
        }
        activePreviewMode = mode
        previewOverlayBlock = copy
        pushPhoneStatusSnapshot()
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func closeAllPreviews() {
        activePreviewMode = nil
        previewOverlayBlock = nil
        previewEndsAt = nil
        pushPhoneStatusSnapshot()
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func downgradePreviewPassModalToSleepCurtain() {
        guard activePreviewMode == .strictCurfewPassModal else { return }
        activePreviewMode = .fullScreenSleepOverlay
        pushPhoneStatusSnapshot()
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func openDryRunOverlayPreview(for block: RhythmBlockRecord? = nil) {
        let target = block ?? activeBlock ?? configuration.blocks.first ?? .afternoonExerciseTemplate()
        let mode: DailyRhythmPreviewMode = (target.category == .sleep) ? .fullScreenSleepOverlay : .focusedBreakOverlay
        openPreview(mode, for: target)
    }

    public func closeDryRunOverlayPreview() {
        closeAllPreviews()
    }

    public func snoozeActiveBlock(minutes: Int? = nil) async {
        guard let block = activeBlock else { return }
        guard isDryRunActive || (block.allowSnooze && block.enforcementLevel != .strictCurfew) else {
            return
        }
        let durationMinutes = max(1, min(minutes ?? block.snoozeDurationMinutes, 30))
        runtimeState.snoozedUntilByBlockID[block.id] = nowProvider().addingTimeInterval(TimeInterval(durationMinutes * 60))
        activePreviewMode = nil
        previewOverlayBlock = nil
        previewEndsAt = nil
        try? store.saveRuntimeState(runtimeState)
        await reconcileNow()
    }

    public func dismissActiveBlockEarly() async {
        guard let block = activeBlock else { return }
        guard isDryRunActive || (block.allowEarlyDismiss && block.enforcementLevel != .strictCurfew) else {
            return
        }
        let cycle = runtimeState.cycleKey ?? DailyRhythmScheduler.cycleKey(for: nowProvider(), calendar: calendar)
        runtimeState.dismissedCycleKeysByBlockID[block.id] = cycle
        activePreviewMode = nil
        previewOverlayBlock = nil
        previewEndsAt = nil
        try? store.saveRuntimeState(runtimeState)
        await reconcileNow()
    }

    public func requestSetMasterEnabled(_ enabled: Bool) throws -> RuleMutationOutcome {
        if enabled {
            configuration.masterEnabled = true
            try store.saveConfiguration(configuration)
            awaitReconcileInBackground()
            revision &+= 1
            return .appliedImmediately
        }
        let now = nowProvider()
        let anyLocked = configuration.blocks.contains {
            scheduler.isInCommitmentLock(block: $0, config: configuration, at: now, calendar: calendar)
        }
        if anyLocked {
            let edit = PendingNextDayRuleEditRecord(
                target: .masterSwitchDisabled,
                effectiveCycleKey: DailyRhythmScheduler.nextCycleKey(after: now, calendar: calendar),
                createdAt: now
            )
            configuration.pendingEdits.append(edit)
            try store.saveConfiguration(configuration)
            revision &+= 1
            return .stagedForTomorrow
        }
        configuration.masterEnabled = false
        try store.saveConfiguration(configuration)
        awaitReconcileInBackground()
        revision &+= 1
        return .appliedImmediately
    }

    public func requestUpdateBlock(_ updated: RhythmBlockRecord) throws -> RuleMutationOutcome {
        guard let idx = configuration.blocks.firstIndex(where: { $0.id == updated.id }) else {
            return try addTemplateBlock(updated)
        }
        let existing = configuration.blocks[idx]
        var candidate = configuration
        candidate.blocks[idx] = updated
        let errors = scheduler.validateConfiguration(
            candidate,
            protectedIdentifiers: RemoteEntrypointSafetyDenylist.protectedIdentifiers()
        )
        guard errors.isEmpty else { return .rejected(errors) }

        let now = nowProvider()
        if scheduler.isInCommitmentLock(block: existing, config: configuration, at: now, calendar: calendar),
           isWeakeningChange(from: existing, to: updated) {
            let edit = PendingNextDayRuleEditRecord(
                target: .blockUpdate(updated),
                effectiveCycleKey: DailyRhythmScheduler.nextCycleKey(after: now, calendar: calendar),
                createdAt: now
            )
            configuration.pendingEdits.append(edit)
            try store.saveConfiguration(configuration)
            revision &+= 1
            return .stagedForTomorrow
        }

        configuration = candidate
        try store.saveConfiguration(configuration)
        awaitReconcileInBackground()
        revision &+= 1
        return .appliedImmediately
    }

    public func requestDeleteBlock(id: UUID) throws -> RuleMutationOutcome {
        guard let existing = configuration.blocks.first(where: { $0.id == id }) else {
            return .appliedImmediately
        }
        let now = nowProvider()
        if scheduler.isInCommitmentLock(block: existing, config: configuration, at: now, calendar: calendar) {
            let edit = PendingNextDayRuleEditRecord(
                target: .blockDelete(id),
                effectiveCycleKey: DailyRhythmScheduler.nextCycleKey(after: now, calendar: calendar),
                createdAt: now
            )
            configuration.pendingEdits.append(edit)
            try store.saveConfiguration(configuration)
            revision &+= 1
            return .stagedForTomorrow
        }
        configuration.blocks.removeAll { $0.id == id }
        try store.saveConfiguration(configuration)
        awaitReconcileInBackground()
        revision &+= 1
        return .appliedImmediately
    }

    public func cancelPendingEdit(id: UUID) throws {
        configuration.pendingEdits.removeAll { $0.id == id }
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func setRemoteTarget(_ target: RemoteEntrypointTargetRecord, add: Bool) throws -> RuleMutationOutcome {
        if add {
            if remoteController.isTargetProtected(kind: target.kind, identifier: target.identifier) {
                return .rejected([.protectedRemoteTarget(identifier: target.identifier)])
            }
            if !configuration.remoteTargets.contains(where: { $0.identifier.lowercased() == target.identifier.lowercased() && $0.kind == target.kind }) {
                configuration.remoteTargets.append(target)
                // Auto-link newly added remote targets to Sleep blocks enforcing remote disconnection.
                for idx in configuration.blocks.indices
                where configuration.blocks[idx].category == .sleep
                    && configuration.blocks[idx].disconnectRemoteEntrypoints
                    && !configuration.blocks[idx].remoteTargetIDs.contains(target.id) {
                    configuration.blocks[idx].remoteTargetIDs.append(target.id)
                }
                try store.saveConfiguration(configuration)
                revision &+= 1
            }
            return .appliedImmediately
        }
        let now = nowProvider()
        let lockedUsingTarget = configuration.blocks.contains { block in
            block.disconnectRemoteEntrypoints
                && block.remoteTargetIDs.contains(target.id)
                && scheduler.isInCommitmentLock(block: block, config: configuration, at: now, calendar: calendar)
        }
        if lockedUsingTarget {
            let effectiveCycle = DailyRhythmScheduler.nextCycleKey(after: now, calendar: calendar)
            for block in configuration.blocks where block.disconnectRemoteEntrypoints
                && block.remoteTargetIDs.contains(target.id)
                && scheduler.isInCommitmentLock(block: block, config: configuration, at: now, calendar: calendar) {
                var updatedBlock = block
                updatedBlock.remoteTargetIDs.removeAll { $0 == target.id }
                configuration.pendingEdits.append(
                    PendingNextDayRuleEditRecord(
                        target: .blockUpdate(updatedBlock),
                        effectiveCycleKey: effectiveCycle,
                        createdAt: now
                    )
                )
            }
            try store.saveConfiguration(configuration)
            revision &+= 1
            return .stagedForTomorrow
        }
        configuration.remoteTargets.removeAll { $0.id == target.id }
        for idx in configuration.blocks.indices {
            configuration.blocks[idx].remoteTargetIDs.removeAll { $0 == target.id }
        }
        try store.saveConfiguration(configuration)
        revision &+= 1
        return .appliedImmediately
    }

    public func updateRemoteTargetAutoRestore(id: UUID, enabled: Bool) throws {
        guard let idx = configuration.remoteTargets.firstIndex(where: { $0.id == id }) else { return }
        configuration.remoteTargets[idx].autoRestoreOnEnd = enabled
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func updateCircadianDisplay(_ update: (inout CircadianDisplayConfigRecord) -> Void) throws {
        update(&configuration.circadianDisplay)
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func updateSleepAudio(_ update: (inout SleepAudioConfigRecord) -> Void) throws {
        update(&configuration.audioGuide)
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func updateCircadianNudges(_ update: (inout CircadianNudgeConfigRecord) -> Void) throws {
        update(&configuration.circadianNudges)
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func updateBedsidePhoneChecklist(_ update: (inout BedsidePhoneChecklistRecord) -> Void) throws {
        update(&configuration.bedsidePhoneChecklist)
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    // MARK: - Positive Health Expansion (Exercise Snacks, 20-20-20 Eye Care & Deep Work Shield)

    public func shuffleExerciseSnack() {
        let enabled = configuration.exerciseSnacks.filter(\.enabled)
        guard !enabled.isEmpty else {
            currentExerciseSnack = nil
            return
        }
        if enabled.count == 1 {
            currentExerciseSnack = enabled[0]
        } else {
            let pool = enabled.filter { $0.id != currentExerciseSnack?.id }
            currentExerciseSnack = pool.randomElement() ?? enabled.first
        }
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func completeExerciseSnack(_ snack: ExerciseSnackRecord? = nil) throws {
        let chosen = snack ?? currentExerciseSnack ?? configuration.exerciseSnacks.first(where: \.enabled)
        guard let chosen else { return }
        let now = nowProvider()
        let cycleKey = DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
        journal.exerciseSnackLogs.append(
            ExerciseSnackLogRecord(
                cycleKey: cycleKey,
                snackID: chosen.id,
                snackName: chosen.name,
                repCount: chosen.repCount,
                unit: chosen.unit,
                completedAt: now
            )
        )
        if journal.exerciseSnackLogs.count > 400 {
            journal.exerciseSnackLogs.removeFirst(journal.exerciseSnackLogs.count - 400)
        }
        try store.saveJournal(journal)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func addExerciseSnack(name: String, repCount: Int, unit: String = "reps") throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let snack = ExerciseSnackRecord(name: trimmed, repCount: max(1, repCount), unit: unit)
        configuration.exerciseSnacks.append(snack)
        if currentExerciseSnack == nil {
            currentExerciseSnack = snack
        }
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func removeExerciseSnack(id: UUID) throws {
        configuration.exerciseSnacks.removeAll { $0.id == id }
        if currentExerciseSnack?.id == id {
            currentExerciseSnack = configuration.exerciseSnacks.first(where: \.enabled)
        }
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func toggleExerciseSnack(id: UUID, enabled: Bool) throws {
        guard let idx = configuration.exerciseSnacks.firstIndex(where: { $0.id == id }) else { return }
        configuration.exerciseSnacks[idx].enabled = enabled
        if currentExerciseSnack?.id == id && !enabled {
            currentExerciseSnack = configuration.exerciseSnacks.first(where: \.enabled)
        } else if currentExerciseSnack == nil && enabled {
            currentExerciseSnack = configuration.exerciseSnacks[idx]
        }
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func updateEyeCareConfig(_ update: (inout EyeCare202020ConfigRecord) -> Void) throws {
        update(&configuration.eyeCare202020)
        try store.saveConfiguration(configuration)
        if !configuration.eyeCare202020.enabled {
            dismissEyeCareBorder()
        }
        restartEyeCareSchedulerIfNeeded()
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func triggerEyeCareBreakPreview() {
        startEyeCareBreakWindow(isPreview: true)
    }

    public func recordEyeCareBreakCompleted(at date: Date? = nil) throws {
        let now = date ?? nowProvider()
        let cycleKey = DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
        journal.eyeCareBreakLogs.append(
            EyeCareBreakLogRecord(cycleKey: cycleKey, completedAt: now)
        )
        if journal.eyeCareBreakLogs.count > 400 {
            journal.eyeCareBreakLogs.removeFirst(journal.eyeCareBreakLogs.count - 400)
        }
        try store.saveJournal(journal)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func dismissEyeCareBorder() {
        eyeCareCountdownTask?.cancel()
        eyeCareCountdownTask = nil
        isEyeCareBorderActive = false
        eyeCareRemainingSeconds = 0
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func updateDeepWorkDefaults(_ update: (inout DeepWorkShieldConfigRecord) -> Void) throws {
        update(&configuration.deepWorkDefaults)
        try store.saveConfiguration(configuration)
        revision &+= 1
    }

    public func startDeepWorkShield(
        durationMinutes: Int,
        shieldedStageIDs: [UUID],
        focusLabel: String = ""
    ) async {
        let now = nowProvider()
        let clamped = min(max(15, durationMinutes), 180)
        let endsAt = now.addingTimeInterval(TimeInterval(clamped * 60))
        runtimeState.activeDeepWorkSession = DeepWorkSessionRecord(
            startedAt: now,
            endsAt: endsAt,
            shieldedStageIDs: shieldedStageIDs,
            focusLabel: focusLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        deepWorkCompletionPromptActive = false
        try? store.saveRuntimeState(runtimeState)
        if let stageManager,
           let activeID = stageManager.activeStageID,
           shieldedStageIDs.contains(activeID.rawValue),
           let safeStage = stageManager.stages.first(where: { !shieldedStageIDs.contains($0.id.rawValue) }) {
            _ = try? await stageManager.switchToStageBypassingGuard(safeStage.id, reason: .continuity)
        }
        scheduleDeepWorkTimerIfNeeded()
        onDeepWorkStateChanged?(true)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func stopDeepWorkShield(completedNaturally: Bool = false) async {
        deepWorkTimerTask?.cancel()
        deepWorkTimerTask = nil
        let previousSession = runtimeState.activeDeepWorkSession
        let hadSession = (previousSession != nil)
        runtimeState.activeDeepWorkSession = nil
        if let session = previousSession {
            let now = nowProvider()
            let endedAt = completedNaturally ? session.endsAt : now
            let rawMinutes = Int((endedAt.timeIntervalSince(session.startedAt) / 60.0).rounded())
            let loggedMinutes = completedNaturally ? max(1, rawMinutes) : max(0, rawMinutes)
            if completedNaturally || loggedMinutes >= 1 {
                let cycleKey = DailyRhythmScheduler.cycleKey(for: endedAt, calendar: calendar)
                journal.deepWorkSessionLogs.append(
                    DeepWorkSessionLogRecord(
                        cycleKey: cycleKey,
                        startedAt: session.startedAt,
                        endedAt: endedAt,
                        durationMinutes: loggedMinutes,
                        completedNaturally: completedNaturally,
                        focusLabel: session.focusLabel
                    )
                )
                if journal.deepWorkSessionLogs.count > 200 {
                    journal.deepWorkSessionLogs.removeFirst(journal.deepWorkSessionLogs.count - 200)
                }
                try? store.saveJournal(journal)
            }
        }
        if hadSession && completedNaturally && configuration.deepWorkDefaults.offerBreakOnComplete {
            shuffleExerciseSnack()
            deepWorkCompletionPromptActive = true
        }
        try? store.saveRuntimeState(runtimeState)
        if hadSession {
            onDeepWorkStateChanged?(false)
        }
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func dismissDeepWorkCompletionPrompt() {
        deepWorkCompletionPromptActive = false
        revision &+= 1
        onPresentationStateChanged?()
    }

    // MARK: - Wind-Down, Night Brain-Dump & Morning Continuity

    public func saveShutdownNote(
        stoppedAt: String,
        tomorrowFirstStep: String,
        todayOneWin: String = "",
        strayThoughts: String,
        phoneParkedConfirmed: Bool,
        manualLampDimmedConfirmed: Bool
    ) throws {
        let now = nowProvider()
        let cycleKey = runtimeState.cycleKey ?? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
        let note = ShutdownNoteRecord(
            cycleKey: cycleKey,
            createdAt: now,
            stoppedAt: stoppedAt.trimmingCharacters(in: .whitespacesAndNewlines),
            tomorrowFirstStep: tomorrowFirstStep.trimmingCharacters(in: .whitespacesAndNewlines),
            todayOneWin: todayOneWin.trimmingCharacters(in: .whitespacesAndNewlines),
            strayThoughts: strayThoughts.trimmingCharacters(in: .whitespacesAndNewlines),
            phoneParkedConfirmed: phoneParkedConfirmed,
            manualLampDimmedConfirmed: manualLampDimmedConfirmed
        )
        journal.shutdownNotes.append(note)
        try store.saveJournal(journal)
        try store.appendShutdownNoteMarkdown(note)
        revision &+= 1
    }

    public func appendNightBrainDump(_ rawText: String) throws {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = nowProvider()
        let cycleKey = runtimeState.cycleKey ?? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
        let entry = NightBrainDumpEntryRecord(cycleKey: cycleKey, createdAt: now, text: trimmed)
        journal.brainDumpEntries.append(entry)
        try store.saveJournal(journal)
        try store.appendBrainDumpMarkdown(entry)
        revision &+= 1
    }

    public func dismissMorningShutdownNote() throws {
        guard let note = pendingMorningShutdownNote,
              let idx = journal.shutdownNotes.firstIndex(where: { $0.id == note.id }) else {
            pendingMorningShutdownNote = nil
            return
        }
        journal.shutdownNotes[idx].surfacedMorningAt = nowProvider()
        pendingMorningShutdownNote = nil
        try store.saveJournal(journal)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func submitMorningCheckIn(
        sleepOnsetEase: Int,
        morningEnergy: Int,
        phoneFreeInBed: Bool?,
        todayTopPriority: String = "",
        morningSunlightDone: Bool = false,
        morningHydrationDone: Bool = false
    ) throws {
        let now = nowProvider()
        let cycleKey = journal.morningCheckIns.last?.cycleKey == pendingMorningShutdownNote?.cycleKey
            ? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
            : (pendingMorningShutdownNote?.cycleKey ?? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar))
        let record = MorningCheckInRecord(
            cycleKey: cycleKey,
            recordedAt: now,
            sleepOnsetEase: sleepOnsetEase,
            morningEnergy: morningEnergy,
            phoneFreeInBed: phoneFreeInBed,
            todayTopPriority: todayTopPriority.trimmingCharacters(in: .whitespacesAndNewlines),
            morningSunlightDone: morningSunlightDone,
            morningHydrationDone: morningHydrationDone
        )
        journal.morningCheckIns.append(record)
        let sleepBlockIDs = Set(configuration.blocks.filter { $0.category == .sleep }.map(\.id))
        if let sleepIdx = journal.complianceHistory.indices.last(where: {
            journal.complianceHistory[$0].cycleKey == cycleKey
                && sleepBlockIDs.contains(journal.complianceHistory[$0].blockID)
        }) {
            journal.complianceHistory[sleepIdx].phoneFreeInBed = phoneFreeInBed
        } else if let sameCycleIdx = journal.complianceHistory.indices.last(where: {
            journal.complianceHistory[$0].cycleKey == cycleKey && sleepBlockIDs.isEmpty
        }) {
            journal.complianceHistory[sameCycleIdx].phoneFreeInBed = phoneFreeInBed
        }
        shouldShowMorningCheckIn = false
        try store.saveJournal(journal)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func dismissMorningCheckIn() {
        shouldShowMorningCheckIn = false
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func previewMorningMomentum() {
        if pendingMorningShutdownNote == nil {
            pendingMorningShutdownNote = journal.shutdownNotes.last
        }
        shouldShowMorningCheckIn = true
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func dismissActiveCircadianNudge() {
        activeCircadianNudge = nil
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func sevenDayTrend() -> SevenDayRhythmTrend {
        scheduler.computeSevenDayTrend(journal: journal, referenceDate: nowProvider(), calendar: calendar)
    }

    // MARK: - High-Friction Emergency Pass & Safe Recovery

    public static func emergencyPassConfirmationPhrase(language: String) -> String {
        if language.lowercased().hasPrefix("zh") {
            return "我确认中断本次休息"
        }
        return "I choose to break my rest"
    }

    public func confirmEmergencyPass(
        elapsedSeconds: Int,
        typedPhrase: String,
        expectedPhrase: String,
        reason: String,
        kind: EmergencyPassKind
    ) throws -> EmergencyPassOutcome {
        guard let block = activeBlock, currentPhase == .active else {
            return .noActiveBlock
        }
        if elapsedSeconds < Self.requiredEmergencyCountdownSeconds {
            return .countdownIncomplete(remaining: Self.requiredEmergencyCountdownSeconds - max(0, elapsedSeconds))
        }
        let normalizedTyped = typedPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExpected = expectedPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedTyped == normalizedExpected, !normalizedExpected.isEmpty else {
            return .phraseMismatch
        }

        let now = nowProvider()
        let cycleKey = runtimeState.cycleKey ?? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)

        if kind == .temporaryPass {
            guard runtimeState.passesUsedInCycle < block.maxEmergencyPassesPerBlock else {
                return .quotaExhausted
            }
            let expiresAt = now.addingTimeInterval(TimeInterval(max(5, block.emergencyPassDurationMinutes) * 60))
            runtimeState.passesUsedInCycle += 1
            runtimeState.activePassEndsAt = expiresAt
            runtimeState.phase = .temporaryPass
            currentPhase = .temporaryPass
            currentPhaseEndsAt = expiresAt
            hasEnforcedCurrentActiveCycle = false
            warmTintOpacity = 0.0
            updateBlockedBundleIDs([])
            remoteController.stopRelaunchObserver()
            audioGuide.stopAll()
            stageManager?.restoreCurfewStashedWindows()
            journal.emergencyPasses.append(
                EmergencyPassRecord(
                    blockID: block.id,
                    cycleKey: cycleKey,
                    grantedAt: now,
                    expiresAt: expiresAt,
                    reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                    kind: .temporaryPass
                )
            )
            try store.saveRuntimeState(runtimeState)
            try store.saveJournal(journal)
            scheduleNextBoundaryTimer(nextAt: expiresAt, now: now)
            Task { @MainActor [weak self] in
                _ = await self?.restoreExternalDisplayBrightnessEntries()
            }
            revision &+= 1
            onPresentationStateChanged?()
            return .granted(expiresAt: expiresAt)
        } else {
            confirmedQuitOverrideForCycleKey = cycleKey
            journal.emergencyPasses.append(
                EmergencyPassRecord(
                    blockID: block.id,
                    cycleKey: cycleKey,
                    grantedAt: now,
                    expiresAt: now,
                    reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                    kind: .quitOverride
                )
            )
            try store.saveJournal(journal)
            revision &+= 1
            return .granted(expiresAt: now)
        }
    }

    public func performSafeRecovery() async {
        scheduledTimerTask?.cancel()
        scheduledTimerTask = nil
        eyeCareTask?.cancel()
        eyeCareTask = nil
        eyeCareCountdownTask?.cancel()
        eyeCareCountdownTask = nil
        deepWorkTimerTask?.cancel()
        deepWorkTimerTask = nil
        dryRunRestoreTask?.cancel()
        dryRunRestoreTask = nil
        sleepSettleTask?.cancel()
        sleepSettleTask = nil
        phoneBridgeGeneration &+= 1
        phoneBridgeStoppedGeneration = phoneBridgeGeneration
        isCurtainPassModalOpen = false
        lockController.releaseDisplayAwakeAssertion()
        await phoneStatusServer.stop()
        phoneStatusState = .stopped
        audioGuide.stopAll()
        ambientSoundscape?.stopImmediately()
        remoteController.stopRelaunchObserver()
        updateBlockedBundleIDs([])
        stageManager?.restoreCurfewStashedWindows()
        await restoreClosedTargetsAndBrightness(reason: "safeRecovery")

        configuration.masterEnabled = false
        try? store.saveConfiguration(configuration)
        runtimeState = .idle
        runtimeState.lastReconciledAt = nowProvider()
        try? store.saveRuntimeState(runtimeState)

        currentPhase = .idle
        activeBlock = nil
        currentPhaseEndsAt = nil
        isInPreDisconnectWarning = false
        warmTintOpacity = 0.0
        confirmedQuitOverrideForCycleKey = nil
        hasEnforcedCurrentActiveCycle = false
        lastFiredStartKey = nil
        dismissedWindDownCycleKey = nil
        activePreviewMode = nil
        previewOverlayBlock = nil
        previewEndsAt = nil
        isEyeCareBorderActive = false
        eyeCareRemainingSeconds = 0
        deepWorkCompletionPromptActive = false
        pushPhoneStatusSnapshot()
        revision &+= 1
        onPresentationStateChanged?()
    }

    // MARK: - Feature 005 Wave 1: Phone Live Status & 3-Layer Lock-Screen Synergy

    public func buildPhoneStatusSnapshot() -> PhoneStatusSnapshot {
        let now = nowProvider()
        let next = scheduler.nextUpcomingBlock(config: configuration, at: now, calendar: calendar)
        let trend = sevenDayTrend()
        let updatedISO = Self.formatISO8601(now)
        let nextStartISO = next.map { Self.formatISO8601($0.start) }

        if let mode = activePreviewMode, let pBlock = previewOverlayBlock {
            let (zh, en) = Self.previewPhaseLabels(mode: mode, block: pBlock)
            let rem = previewEndsAt.map { max(0, Int($0.timeIntervalSince(now))) }
            return PhoneStatusSnapshot(
                phase: .active,
                phaseLabelZH: zh,
                phaseLabelEN: en,
                blockName: pBlock.name,
                isDryRun: true,
                isDeepWorkActive: false,
                endsAtISO8601: previewEndsAt.map(Self.formatISO8601),
                remainingSeconds: rem,
                nextBlockName: next?.block.name,
                nextBlockStartISO8601: nextStartISO,
                todayExerciseSets: trend.todayExerciseSets,
                updatedAtISO8601: updatedISO
            )
        }

        if isDeepWorkActive, let dwEnd = deepWorkEndsAt {
            let rem = max(0, Int(dwEnd.timeIntervalSince(now)))
            return PhoneStatusSnapshot(
                phase: currentPhase == .idle ? .active : currentPhase,
                phaseLabelZH: "心流专注中",
                phaseLabelEN: "Deep Work",
                blockName: activeBlock?.name,
                isDryRun: isDryRunActive,
                isDeepWorkActive: true,
                endsAtISO8601: Self.formatISO8601(dwEnd),
                remainingSeconds: rem,
                nextBlockName: next?.block.name,
                nextBlockStartISO8601: nextStartISO,
                todayExerciseSets: trend.todayExerciseSets,
                updatedAtISO8601: updatedISO
            )
        }

        let (zh, en) = Self.livePhaseLabels(phase: currentPhase, block: activeBlock)
        let rem = currentPhaseEndsAt.map { max(0, Int($0.timeIntervalSince(now))) }
        return PhoneStatusSnapshot(
            phase: currentPhase,
            phaseLabelZH: zh,
            phaseLabelEN: en,
            blockName: activeBlock?.name,
            isDryRun: isDryRunActive,
            isDeepWorkActive: false,
            endsAtISO8601: currentPhaseEndsAt.map(Self.formatISO8601),
            remainingSeconds: rem,
            nextBlockName: next?.block.name,
            nextBlockStartISO8601: nextStartISO,
            todayExerciseSets: trend.todayExerciseSets,
            updatedAtISO8601: updatedISO
        )
    }

    public func pushPhoneStatusSnapshot() {
        phoneStatusServer.updateSnapshot(buildPhoneStatusSnapshot())
    }

    public func updatePhoneStatusBridgeConfig(_ update: (inout PhoneStatusBridgeConfigRecord) -> Void) async throws {
        var next = configuration.phoneStatusBridge
        update(&next)
        next = PhoneStatusBridgeConfigRecord(
            enabled: next.enabled,
            preferredPort: next.preferredPort,
            registerWithDevgate: next.registerWithDevgate,
            serviceName: next.serviceName
        )
        configuration.phoneStatusBridge = next
        try store.saveConfiguration(configuration)
        phoneBridgeGeneration &+= 1
        let gen = phoneBridgeGeneration
        if next.enabled {
            let wasStarted = isStarted
            pushPhoneStatusSnapshot()
            let started = await phoneStatusServer.start(
                preferredPort: next.preferredPort,
                registerWithDevgate: next.registerWithDevgate,
                serviceName: next.serviceName
            )
            if phoneBridgeGeneration == gen && configuration.phoneStatusBridge.enabled && (!wasStarted || isStarted) {
                phoneStatusState = started
                pushPhoneStatusSnapshot()
            } else if !configuration.phoneStatusBridge.enabled
                || (wasStarted && !isStarted)
                || (phoneBridgeStoppedGeneration > gen && phoneBridgeGeneration == phoneBridgeStoppedGeneration) {
                await phoneStatusServer.stop()
                if phoneBridgeGeneration == gen || phoneBridgeGeneration == phoneBridgeStoppedGeneration {
                    phoneStatusState = .stopped
                }
            }
        } else {
            phoneBridgeStoppedGeneration = gen
            await phoneStatusServer.stop()
            if phoneBridgeGeneration == gen {
                phoneStatusState = .stopped
            }
        }
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func updateCurtainLockPolicy(_ update: (inout CurtainLockPolicyRecord) -> Void) throws {
        var next = configuration.curtainLockPolicy
        update(&next)
        next = CurtainLockPolicyRecord(
            keepAwakeDuringBreak: next.keepAwakeDuringBreak,
            autoActionOnSleepSettle: next.autoActionOnSleepSettle,
            settleDelayMinutes: next.settleDelayMinutes,
            reCoverOnUnlock: next.reCoverOnUnlock
        )
        configuration.curtainLockPolicy = next
        try store.saveConfiguration(configuration)
        syncDisplayAwakeAssertion()
        syncSleepSettleTimer(forceRestart: true)
        revision &+= 1
        onPresentationStateChanged?()
    }

    public func notifyCurtainUserInteraction() {
        guard isSleepSettleTimerEligible else { return }
        syncSleepSettleTimer(forceRestart: true)
    }

    public func setCurtainPassModalOpen(_ open: Bool) {
        isCurtainPassModalOpen = open
        syncSleepSettleTimer()
    }

    public func handleSystemLifecycleEvent(_ event: SleepWakeLifecycleEvent, isCurrentlyLocked: Bool? = nil) async {
        switch event {
        case .screenLocked:
            isSystemScreenLocked = true
            sleepSettleTask?.cancel()
            sleepSettleTask = nil

        case .willSleep, .screensDidSleep:
            sleepSettleTask?.cancel()
            sleepSettleTask = nil

        case .screenUnlocked:
            isSystemScreenLocked = false
            await reconcileNow()
            if !isDryRunActive && configuration.curtainLockPolicy.reCoverOnUnlock && shouldShowFullScreenOverlay {
                onForceReCoverCurtain?()
            }

        case .screensDidWake, .didWake:
            let stillLocked = isCurrentlyLocked ?? isSystemScreenLocked
            if stillLocked {
                isSystemScreenLocked = true
                await reconcileNow()
                return
            }
            isSystemScreenLocked = false
            await reconcileNow()
            if !isDryRunActive && configuration.curtainLockPolicy.reCoverOnUnlock && shouldShowFullScreenOverlay {
                onForceReCoverCurtain?()
            }
        }
    }

    private var isSleepSettleTimerEligible: Bool {
        guard !isDryRunActive,
              !isSystemScreenLocked,
              !isCurtainPassModalOpen,
              currentPhase == .active,
              let block = activeBlock,
              block.category == .sleep,
              configuration.curtainLockPolicy.autoActionOnSleepSettle != .none else {
            return false
        }
        return true
    }

    private func syncDisplayAwakeAssertion() {
        let shouldHoldAwake: Bool = {
            guard configuration.curtainLockPolicy.keepAwakeDuringBreak,
                  !isDryRunActive,
                  currentPhase == .active,
                  let block = activeBlock,
                  block.category != .sleep,
                  block.showFullScreenOverlay,
                  block.enforcementLevel != .gentleReminder else {
                return false
            }
            return true
        }()
        if shouldHoldAwake {
            _ = lockController.acquireDisplayAwakeAssertion(reason: "OpenStage Break Curtain")
        } else {
            lockController.releaseDisplayAwakeAssertion()
        }
    }

    private func syncSleepSettleTimer(forceRestart: Bool = false) {
        guard isSleepSettleTimerEligible else {
            sleepSettleTask?.cancel()
            sleepSettleTask = nil
            return
        }
        if !forceRestart && sleepSettleTask != nil {
            return
        }
        sleepSettleTask?.cancel()
        let action = configuration.curtainLockPolicy.autoActionOnSleepSettle
        let delaySeconds = sleepSettleDelayOverrideSeconds
            ?? TimeInterval(configuration.curtainLockPolicy.settleDelayMinutes * 60)
        sleepSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.02, delaySeconds)))
            guard let self, !Task.isCancelled, self.isSleepSettleTimerEligible else { return }
            self.sleepSettleTask = nil
            let executed: Bool
            switch action {
            case .none:
                executed = false
            case .displaySleep:
                executed = await self.lockController.putDisplaysToSleep()
            case .lockScreen:
                executed = await self.lockController.lockScreenImmediately()
            }
            if executed {
                self.lastSleepSettleActionAt = self.nowProvider()
            }
        }
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func previewPhaseLabels(mode: DailyRhythmPreviewMode, block: RhythmBlockRecord) -> (zh: String, en: String) {
        switch mode {
        case .gentleReminder: return ("轻提醒预览", "Gentle Reminder Preview")
        case .focusedBreakOverlay: return (block.category == .exercise ? "运动休息预览" : "专注休息预览", "Focused Break Preview")
        case .strictCurfewPassModal: return ("强门禁弹窗预览", "Strict Curfew Modal Preview")
        case .lockStagesOnlyBanner: return ("仅锁工作台预览", "Lock Stages Only Preview")
        case .fullScreenSleepOverlay: return ("睡眠守护预览", "Sleep Sanctuary Preview")
        }
    }

    private static func livePhaseLabels(phase: CurfewPhase, block: RhythmBlockRecord?) -> (zh: String, en: String) {
        switch phase {
        case .idle:
            return ("空闲", "Idle")
        case .preWindDownCue:
            return ("收尾提醒", "Pre-Wind-Down")
        case .windDown:
            return (block?.category == .sleep ? "睡前收尾中" : "即将休息", "Wind-Down")
        case .active:
            switch block?.category {
            case .sleep: return ("夜间睡眠守护", "Sleep Sanctuary")
            case .exercise: return ("运动休息中", "Exercise Break")
            case .meal: return ("用餐休息中", "Meal Break")
            case .custom, .none: return ("专注休息中", "Focused Break")
            }
        case .temporaryPass:
            return ("临时通行中", "Temporary Pass")
        case .ended:
            return ("已结束", "Ended")
        }
    }

    // MARK: - Diagnostics Actions (Settings)

    public func refreshInstalledShortcuts() async {
        switch await shortcutRunner.listShortcuts() {
        case let .success(list):
            availableShortcuts = list
        case .failure:
            break
        }
        revision &+= 1
    }

    @discardableResult
    public func testShortcut(named name: String) async -> ShortcutExecutionRecord {
        var result = await shortcutRunner.runShortcut(named: name, timeout: .seconds(10))
        result.hookKey = "manualTest"
        runtimeState.lastShortcutStatuses["manualTest"] = result
        try? store.saveRuntimeState(runtimeState)
        revision &+= 1
        return result
    }

    public func testDisplayDimming() async -> DisplayDimmingTestResult {
        switch await ddcController.probeExternalDisplays() {
        case let .supported(displays):
            guard let first = displays.first else {
                ddcHardwareAvailable = false
                let msg = "No external display responded; using warm-dim software fallback."
                ddcStatusMessage = msg
                return DisplayDimmingTestResult(succeeded: false, usedHardwareDDC: false, message: msg)
            }
            ddcHardwareAvailable = true
            let configured = max(5, Int(Double(first.maximum) * Double(configuration.circadianDisplay.targetBrightnessPercent) / 100.0))
            if first.current <= 5 {
                let msg = "\(first.displayName): already at minimum brightness (\(first.current)%)."
                ddcStatusMessage = msg
                revision &+= 1
                return DisplayDimmingTestResult(succeeded: true, usedHardwareDDC: true, message: msg)
            }
            let testTarget = configured < first.current ? configured : max(5, first.current - 10)
            let alreadySaved = runtimeState.savedDisplayBrightnessEntries.contains(where: { $0.displayKey == first.displayKey })
            if !alreadySaved {
                runtimeState.savedDisplayBrightnessEntries.append(
                    DisplayBrightnessRestoreEntry(
                        displayKey: first.displayKey,
                        originalBrightness: first.current,
                        maxBrightness: first.maximum,
                        capturedAt: nowProvider()
                    )
                )
                try? store.saveRuntimeState(runtimeState)
            }
            let dimmed = await ddcController.setBrightness(displayKey: first.displayKey, value: testTarget, maximum: first.maximum)
            try? await Task.sleep(for: .milliseconds(350))
            let restored = await ddcController.setBrightness(displayKey: first.displayKey, value: first.current, maximum: first.maximum)
            if restored && !alreadySaved {
                runtimeState.savedDisplayBrightnessEntries.removeAll { $0.displayKey == first.displayKey }
                try? store.saveRuntimeState(runtimeState)
            }
            let ok = dimmed && restored
            let msg = ok
                ? "\(first.displayName): \(first.current)% → \(testTarget)% → \(first.current)%"
                : "\(first.displayName): DDC/CI write failed; check OSD (Others -> DDC/CI = On)."
            ddcStatusMessage = msg
            revision &+= 1
            return DisplayDimmingTestResult(succeeded: ok, usedHardwareDDC: true, message: msg)

        case let .unavailableFallbackToSoftware(reason):
            ddcHardwareAvailable = false
            let msg = "\(reason). Using warm-amber software overlay fallback."
            ddcStatusMessage = msg
            revision &+= 1
            return DisplayDimmingTestResult(succeeded: false, usedHardwareDDC: false, message: msg)
        }
    }

    // MARK: - Private Side-Effect Orchestration

    private func handleCycleEnded(endedBlockID: UUID?, endedCycleKey: String?, at now: Date) async {
        audioGuide.stopAll()
        updateBlockedBundleIDs([])
        remoteController.stopRelaunchObserver()
        stageManager?.restoreCurfewStashedWindows()
        await restoreClosedTargetsAndBrightness(reason: "blockEnded")

        let wasSnoozed: Bool = {
            guard let blockID = endedBlockID,
                  let snoozeUntil = runtimeState.snoozedUntilByBlockID[blockID] else {
                return false
            }
            return snoozeUntil > now
        }()

        let cycle = endedCycleKey ?? DailyRhythmScheduler.cycleKey(for: now, calendar: calendar)
        let wasDismissedEarly: Bool = {
            guard let blockID = endedBlockID else { return false }
            return runtimeState.dismissedCycleKeysByBlockID[blockID] == cycle
        }()

        // Suppress end-of-cycle shortcuts, compliance records, gradual advance, and morning handoff
        // during Dry-Run mode or temporary snoozes.
        if !isDryRunActive && !wasSnoozed,
           let blockID = endedBlockID,
           let idx = configuration.blocks.firstIndex(where: { $0.id == blockID }) {
            let block = configuration.blocks[idx]
            if !wasDismissedEarly {
                fireShortcutAsync(named: block.onEndShortcutName, hookKey: "\(block.id.uuidString).end")
            }

            let passesUsed = runtimeState.passesUsedInCycle
            let wasCompliant = !wasDismissedEarly && (passesUsed == 0)
            let matchingNote = journal.shutdownNotes.last { $0.cycleKey == cycle }

            journal.complianceHistory.append(
                DailyComplianceRecord(
                    cycleKey: cycle,
                    blockID: block.id,
                    completedWithoutExcessOverride: wasCompliant,
                    emergencyPassesUsed: passesUsed,
                    phoneParked: matchingNote?.phoneParkedConfirmed ?? false,
                    phoneFreeInBed: nil,
                    recordedAt: now
                )
            )
            if journal.complianceHistory.count > 60 {
                journal.complianceHistory.removeFirst(journal.complianceHistory.count - 60)
            }

            if block.category == .sleep && !wasDismissedEarly {
                if let plan = block.gradualPlan {
                    configuration.blocks[idx].gradualPlan = scheduler.advanceGradualPlanIfEligible(
                        plan,
                        completedCycleKey: cycle,
                        wasCompliant: wasCompliant
                    )
                    try? store.saveConfiguration(configuration)
                }
                runtimeState.lastMorningUnlockAt = now
                if let unsurfaced = journal.shutdownNotes.last(where: { $0.surfacedMorningAt == nil }) {
                    pendingMorningShutdownNote = unsurfaced
                }
                shouldShowMorningCheckIn = true
            }
            try? store.saveJournal(journal)
        }

        if !wasSnoozed {
            runtimeState.passesUsedInCycle = 0
            runtimeState.activePassEndsAt = nil
            runtimeState.preDisconnectWarningShownForCycle = false
            confirmedQuitOverrideForCycleKey = nil
            lastFiredStartKey = nil
            dismissedWindDownCycleKey = nil
        }
        hasEnforcedCurrentActiveCycle = false
    }

    private func enforceStageLock(for block: RhythmBlockRecord) async {
        guard block.lockWorkStages, let stageManager else { return }
        guard let currentID = stageManager.activeStageID,
              block.lockedStageIDs.contains(currentID.rawValue) else {
            return
        }
        if let restRaw = block.fallbackRestStageID,
           stageManager.stages.contains(where: { $0.id.rawValue == restRaw }) {
            _ = try? await stageManager.switchToStageBypassingGuard(StageID(restRaw), reason: .continuity)
        } else {
            await stageManager.stashActiveStageForCurfew()
        }
    }

    private func disconnectSelectedRemoteTargets(for block: RhythmBlockRecord) async {
        let targets = configuration.remoteTargets.filter { block.remoteTargetIDs.contains($0.id) }
        let appTargets = targets.filter { $0.kind == .interactiveApp }
        let appIDs = Set(appTargets.map(\.identifier))
        let targetByLowerID = Dictionary(
            appTargets.map { ($0.identifier.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let runningApps = remoteController.runningInteractiveAppIdentifiers(matching: appIDs)
        for bid in runningApps {
            let shouldAutoRestore = targetByLowerID[bid.lowercased()]?.autoRestoreOnEnd ?? true
            if shouldAutoRestore && !runtimeState.closedAppIdentifiers.contains(bid) {
                runtimeState.closedAppIdentifiers.append(bid)
                // Write-ahead persist before terminating so a crash never drops recovery state.
                try? store.saveRuntimeState(runtimeState)
            }
            if !remoteController.terminateInteractiveApp(bundleIdentifier: bid) && shouldAutoRestore {
                runtimeState.closedAppIdentifiers.removeAll { $0 == bid }
                try? store.saveRuntimeState(runtimeState)
            }
        }
        for svc in targets where svc.kind == .userService {
            guard await remoteController.isUserServiceRunning(label: svc.identifier) else { continue }
            let shouldAutoRestore = svc.autoRestoreOnEnd
            if shouldAutoRestore && !runtimeState.pausedServiceIdentifiers.contains(svc.identifier) {
                runtimeState.pausedServiceIdentifiers.append(svc.identifier)
                try? store.saveRuntimeState(runtimeState)
            }
            if !(await remoteController.pauseUserService(label: svc.identifier)) && shouldAutoRestore {
                runtimeState.pausedServiceIdentifiers.removeAll { $0 == svc.identifier }
                try? store.saveRuntimeState(runtimeState)
            }
        }
        updateBlockedBundleIDs(appIDs)
        let box = blockedBundleIDsBox
        remoteController.startRelaunchObserver(
            blockedBundleIDsProvider: { box.current() },
            onRelaunchIntercepted: { [weak self] bid in
                self?.lastInterceptedRelaunchBundleID = bid
            }
        )
    }

    private func captureAndDimExternalDisplays() async {
        guard case let .supported(displays) = await ddcController.probeExternalDisplays() else {
            ddcHardwareAvailable = false
            return
        }
        ddcHardwareAvailable = true
        let targetPct = Double(configuration.circadianDisplay.targetBrightnessPercent) / 100.0
        for display in displays {
            if !runtimeState.savedDisplayBrightnessEntries.contains(where: { $0.displayKey == display.displayKey }) {
                runtimeState.savedDisplayBrightnessEntries.append(
                    DisplayBrightnessRestoreEntry(
                        displayKey: display.displayKey,
                        originalBrightness: display.current,
                        maxBrightness: display.maximum,
                        capturedAt: nowProvider()
                    )
                )
            }
            try? store.saveRuntimeState(runtimeState)
            let dimmedValue = max(5, Int((Double(display.maximum) * targetPct).rounded()))
            if dimmedValue < display.current {
                _ = await ddcController.setBrightness(
                    displayKey: display.displayKey,
                    value: dimmedValue,
                    maximum: display.maximum
                )
            }
        }
    }

    private func restoreExternalDisplayBrightnessEntries() async -> [DisplayBrightnessRestoreEntry] {
        var failed: [DisplayBrightnessRestoreEntry] = []
        for entry in runtimeState.savedDisplayBrightnessEntries {
            let restored = await ddcController.setBrightness(
                displayKey: entry.displayKey,
                value: entry.originalBrightness,
                maximum: entry.maxBrightness
            )
            if !restored {
                failed.append(entry)
            }
        }
        return failed
    }

    private func restoreClosedTargetsAndBrightness(reason: String) async {
        let forceClear = (reason == "safeRecovery")

        var failedApps: [String] = []
        for bid in runtimeState.closedAppIdentifiers {
            let relaunched = await remoteController.relaunchInteractiveApp(bundleIdentifier: bid)
            if !relaunched && !forceClear {
                failedApps.append(bid)
            }
        }
        runtimeState.closedAppIdentifiers = failedApps

        var failedServices: [String] = []
        for label in runtimeState.pausedServiceIdentifiers {
            let resumed = await remoteController.resumeUserService(label: label)
            if !resumed && !forceClear {
                failedServices.append(label)
            }
        }
        runtimeState.pausedServiceIdentifiers = failedServices

        let failedDisplays = await restoreExternalDisplayBrightnessEntries()
        runtimeState.savedDisplayBrightnessEntries = forceClear ? [] : failedDisplays
        try? store.saveRuntimeState(runtimeState)
    }

    private func applyEligiblePendingEditsIfSafe(currentCycleKey: String, at now: Date) async {
        guard !configuration.pendingEdits.isEmpty else { return }
        var remaining: [PendingNextDayRuleEditRecord] = []
        var mutated = false
        for edit in configuration.pendingEdits {
            guard currentCycleKey >= edit.effectiveCycleKey else {
                remaining.append(edit)
                continue
            }
            switch edit.target {
            case .masterSwitchDisabled:
                let locked = configuration.blocks.contains {
                    scheduler.isInCommitmentLock(block: $0, config: configuration, at: now, calendar: calendar)
                }
                if locked {
                    remaining.append(edit)
                } else {
                    configuration.masterEnabled = false
                    mutated = true
                }
            case let .blockUpdate(updated):
                if let idx = configuration.blocks.firstIndex(where: { $0.id == updated.id }) {
                    if scheduler.isInCommitmentLock(block: configuration.blocks[idx], config: configuration, at: now, calendar: calendar) {
                        remaining.append(edit)
                    } else {
                        configuration.blocks[idx] = updated
                        mutated = true
                    }
                }
            case let .blockDelete(id):
                if let existing = configuration.blocks.first(where: { $0.id == id }),
                   scheduler.isInCommitmentLock(block: existing, config: configuration, at: now, calendar: calendar) {
                    remaining.append(edit)
                } else {
                    configuration.blocks.removeAll { $0.id == id }
                    mutated = true
                }
            }
        }
        if mutated || remaining.count != configuration.pendingEdits.count {
            configuration.pendingEdits = remaining
            try? store.saveConfiguration(configuration)
        }
    }

    private func evaluateScheduledCircadianNudges(at now: Date) {
        guard configuration.masterEnabled,
              let sleepBlock = configuration.blocks.first(where: { $0.enabled && $0.category == .sleep }),
              let window = scheduler.effectiveSchedule(
                  for: sleepBlock,
                  on: now,
                  calendar: calendar,
                  noNewBigTaskLeadMinutes: configuration.circadianNudges.noNewBigTaskLeadMinutes
              ) else {
            return
        }
        let nudges = scheduler.computeCircadianNudges(
            for: window,
            settings: configuration.circadianNudges,
            lastMorningUnlockAt: runtimeState.lastMorningUnlockAt,
            calendar: calendar
        )
        for nudge in nudges {
            let delta = now.timeIntervalSince(nudge.triggerAt)
            if delta >= 0 && delta < 30 * 60 {
                deliverNudgeOnce(kind: nudge.kind, cycleKey: nudge.cycleKey, triggerAt: nudge.triggerAt)
            }
        }
    }

    private func deliverNudgeOnce(kind: CircadianNudgeKind, cycleKey: String, triggerAt: Date) {
        let key = "\(cycleKey):\(kind.rawValue)"
        guard runtimeState.deliveredNudgeKeys.insert(key).inserted else { return }
        activeCircadianNudge = ScheduledCircadianNudge(kind: kind, cycleKey: cycleKey, triggerAt: triggerAt)
    }

    private func trimDeliveredNudgeKeys(referenceDate: Date) {
        guard runtimeState.deliveredNudgeKeys.count > 120 else { return }
        let cutoff = calendar.date(byAdding: .day, value: -14, to: referenceDate) ?? referenceDate
        let cutoffKey = DailyRhythmScheduler.cycleKey(for: cutoff, calendar: calendar)
        runtimeState.deliveredNudgeKeys = runtimeState.deliveredNudgeKeys.filter { key in
            String(key.prefix(10)) >= cutoffKey
        }
    }

    private func pruneStaleSnoozeAndDismissals(at now: Date) {
        let validBlockIDs = Set(configuration.blocks.map(\.id))
        runtimeState.snoozedUntilByBlockID = runtimeState.snoozedUntilByBlockID.filter { blockID, until in
            validBlockIDs.contains(blockID) && until > now
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
        let yesterdayKey = DailyRhythmScheduler.cycleKey(for: yesterday, calendar: calendar)
        runtimeState.dismissedCycleKeysByBlockID = runtimeState.dismissedCycleKeysByBlockID.filter { blockID, cycleKey in
            validBlockIDs.contains(blockID) && cycleKey >= yesterdayKey
        }
    }

    private func isWeakeningChange(from old: RhythmBlockRecord, to new: RhythmBlockRecord) -> Bool {
        if old.enabled && !new.enabled { return true }
        if old.category == .sleep && new.category != .sleep { return true }
        if enforcementRank(new.enforcementLevel) < enforcementRank(old.enforcementLevel) { return true }
        if !old.allowEarlyDismiss && new.allowEarlyDismiss { return true }
        if new.earlyDismissWaitSeconds < old.earlyDismissWaitSeconds { return true }
        if !old.allowSnooze && new.allowSnooze { return true }
        if new.snoozeDurationMinutes > old.snoozeDurationMinutes { return true }
        if !Set(old.activeWeekdays).isSubset(of: Set(new.activeWeekdays)) { return true }
        if new.windDownMinutes < old.windDownMinutes { return true }
        if old.lockWorkStages && !new.lockWorkStages { return true }
        if old.showFullScreenOverlay && !new.showFullScreenOverlay { return true }
        if old.disconnectRemoteEntrypoints && !new.disconnectRemoteEntrypoints { return true }
        if !Set(old.lockedStageIDs).isSubset(of: Set(new.lockedStageIDs)) { return true }
        if !Set(old.remoteTargetIDs).isSubset(of: Set(new.remoteTargetIDs)) { return true }
        if new.maxEmergencyPassesPerBlock > old.maxEmergencyPassesPerBlock { return true }
        if new.emergencyPassDurationMinutes > old.emergencyPassDurationMinutes { return true }
        if let oldPlan = old.gradualPlan, oldPlan.enabled {
            guard let newPlan = new.gradualPlan, newPlan.enabled else { return true }
            if !oldPlan.paused && newPlan.paused { return true }
        }
        let oldEffStart = old.effectiveStartMinutes
        let oldEffEnd = old.effectiveEndMinutes
        let newEffStart = new.effectiveStartMinutes
        let newEffEnd = new.effectiveEndMinutes
        let useUnfolded = old.category == .sleep
            || new.category == .sleep
            || oldEffEnd <= oldEffStart
            || newEffEnd <= newEffStart
        let oldStart = useUnfolded ? DailyRhythmScheduler.unfoldEveningMinutes(oldEffStart) : oldEffStart
        let newStart = useUnfolded ? DailyRhythmScheduler.unfoldEveningMinutes(newEffStart) : newEffStart
        let oldDuration = DailyRhythmScheduler.spanDurationMinutes(start: oldEffStart, end: oldEffEnd)
        let newDuration = DailyRhythmScheduler.spanDurationMinutes(start: newEffStart, end: newEffEnd)
        if newStart > oldStart { return true }
        if newDuration < oldDuration { return true }
        if (newStart + newDuration) < (oldStart + oldDuration) { return true }
        return false
    }

    private func fireShortcutAsync(named rawName: String?, hookKey: String) {
        guard let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return
        }
        let runner = shortcutRunner
        Task { @MainActor [weak self] in
            var result = await runner.runShortcut(named: name, timeout: .seconds(10))
            result.hookKey = hookKey
            guard let self else { return }
            self.runtimeState.lastShortcutStatuses[hookKey] = result
            try? self.store.saveRuntimeState(self.runtimeState)
            self.revision &+= 1
        }
    }

    private func updateBlockedBundleIDs(_ ids: Set<String>) {
        blockedBundleIDsBox.set(ids)
    }

    private func scheduleNextBoundaryTimer(nextAt: Date?, now: Date) {
        scheduledTimerTask?.cancel()
        guard isStarted, let nextAt else { return }
        let interval = max(1.0, min(nextAt.timeIntervalSince(now) + 0.5, 1800.0))
        scheduledTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard let self, !Task.isCancelled else { return }
            await self.reconcileNow()
        }
    }

    private func enforcementRank(_ level: RhythmEnforcementLevel) -> Int {
        switch level {
        case .gentleReminder: return 0
        case .focusedBreak: return 1
        case .strictCurfew: return 2
        }
    }

    private func restartEyeCareSchedulerIfNeeded() {
        eyeCareTask?.cancel()
        eyeCareTask = nil
        guard isStarted, configuration.eyeCare202020.enabled else { return }
        let intervalSeconds = max(600, configuration.eyeCare202020.intervalMinutes * 60)
        eyeCareTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard let self, !Task.isCancelled, self.configuration.eyeCare202020.enabled else { return }
                if !self.shouldShowFullScreenOverlay && !self.isEyeCareBorderActive {
                    self.startEyeCareBreakWindow(isPreview: false)
                }
            }
        }
    }

    private func startEyeCareBreakWindow(isPreview: Bool = false) {
        eyeCareCountdownTask?.cancel()
        let seconds = max(10, configuration.eyeCare202020.breakSeconds)
        isEyeCareBorderActive = true
        eyeCareRemainingSeconds = seconds
        revision &+= 1
        onPresentationStateChanged?()
        eyeCareCountdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard (self?.eyeCareRemainingSeconds ?? 0) > 0 else { break }
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.eyeCareRemainingSeconds -= 1
                self.revision &+= 1
                self.onPresentationStateChanged?()
            }
            guard let self, !Task.isCancelled else { return }
            if !isPreview {
                try? self.recordEyeCareBreakCompleted()
            }
            self.dismissEyeCareBorder()
        }
    }

    private func scheduleDeepWorkTimerIfNeeded() {
        deepWorkTimerTask?.cancel()
        deepWorkTimerTask = nil
        guard let session = runtimeState.activeDeepWorkSession else { return }
        let remaining = session.endsAt.timeIntervalSince(nowProvider())
        guard remaining > 0 else {
            let expiredRecently = remaining >= -900
            Task { @MainActor [weak self] in
                await self?.stopDeepWorkShield(completedNaturally: expiredRecently)
            }
            return
        }
        deepWorkTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remaining + 0.2))
            guard let self, !Task.isCancelled else { return }
            await self.stopDeepWorkShield(completedNaturally: true)
        }
    }

    private func awaitReconcileInBackground() {
        Task { @MainActor [weak self] in
            await self?.reconcileNow()
        }
    }
}

private final class BlockedBundleIDsBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    func set(_ ids: Set<String>) { lock.withLock { $0 = ids } }
    func current() -> Set<String> { lock.withLock { $0 } }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
