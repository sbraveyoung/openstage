import AppKit
import Combine
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

/// App-layer coordinator owning all Feature 005 Wave 3 wiring (Visual Spotlight, Offline Ambient Soundscape,
/// 3-Second Stage Breadcrumbs, Per-Stage Principles & Soft Daily Time Budgets, 4-Axis Habit Radar,
/// Calm Curtain Themes, and 15-Second Daily Wrap-Up card) so `AppContainer.swift` stays minimal and conflict-free.
@MainActor
public final class FocusIntelligenceCoordinator {
    public let store: FocusIntelligenceStore
    public let focusTracker: StageFocusTimeTracker
    public let soundscapeEngine: any AmbientSoundscapeSynthesizing
    public let spotlightOverlayController: VisualSpotlightOverlayController
    public let habitRadarCalculator: HabitRadarCalculator
    public let wrapUpBuilder: DailyWrapUpBuilder

    public private(set) var activeStageIntentionCard: StageIntentionCardPayload?
    public private(set) var activeDailyWrapUp: DailyWrapUpSummary?
    public private(set) var isDailyWrapUpPreview: Bool = false

    private var cancellables: Set<AnyCancellable> = []
    private var shownEntryStagesThisSession: Set<UUID> = []
    private var shownWrapUpCycleKeys: Set<String> = []
    private var soundscapeAutoStartedByDeepWork: Bool = false
    private weak var container: AppContainer?

    /// Resolves the active Curtain Theme strictly against currently unlocked local habit milestones,
    /// falling back to `.nocturnalAmber` if the persisted selection is locked.
    public var selectedCurtainTheme: CurtainThemeID {
        let unlocked = computeHabitRadarSummary().unlockedThemes
        return focusTracker.resolvedCurtainTheme(unlockedThemes: unlocked)
    }

    public init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        orderPanelsOnScreen: Bool
    ) {
        let store = FocusIntelligenceStore(paths: paths, durableFile: durableFile)
        self.store = store
        self.focusTracker = StageFocusTimeTracker(store: store)
        self.soundscapeEngine = orderPanelsOnScreen
            ? LiveAmbientSoundscapeEngine()
            : NoOpAmbientSoundscapeSynthesizer()
        self.spotlightOverlayController = VisualSpotlightOverlayController(
            orderPanelsOnScreen: orderPanelsOnScreen
        )
        self.habitRadarCalculator = HabitRadarCalculator()
        self.wrapUpBuilder = DailyWrapUpBuilder()
    }

    public func wire(to container: AppContainer) {
        self.container = container

        // 1. Expose Focus Intelligence subsystem to SettingsViewModel
        let settingsVM = container.settingsViewModel
        settingsVM.focusTracker = focusTracker
        settingsVM.ambientSoundscape = soundscapeEngine
        settingsVM.isAmbientSoundscapePlaying = soundscapeEngine.isPlaying
        settingsVM.onFocusIntelligenceChanged = { [weak self] in
            self?.handleConfigurationMutated()
        }
        settingsVM.onPreviewDailyWrapUp = { [weak self] in
            self?.presentDailyWrapUp(isPreview: true)
        }
        settingsVM.onPreviewStagePrinciples = { [weak self] stageID in
            self?.presentStagePrinciplesCard(stageID: stageID, forceBudgetWarning: false)
        }
        settingsVM.onPerformFocusSafeRecovery = { [weak self] in
            self?.performSafeRecovery()
            self?.container?.displayControlCoordinator.performSafeRecovery()
        }

        // 2. Keep Settings Play/Stop UI in sync on hardware unplug or async soundscape teardown
        soundscapeEngine.setOnPlaybackStateChanged { [weak self] isPlaying in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let livePlaying = self.soundscapeEngine.isPlaying
                if !isPlaying && !livePlaying {
                    self.soundscapeAutoStartedByDeepWork = false
                }
                self.container?.settingsViewModel.isAmbientSoundscapePlaying = livePlaying
            }
        }

        // 3. Wire StagesBar 3-second breadcrumb store
        syncStagesBarBreadcrumbs()
        StagesBarBreadcrumbStore.shared.onSaveBreadcrumb = { [weak self] stageID, text in
            self?.focusTracker.setBreadcrumb(stageID: stageID, text: text)
        }
        StagesBarBreadcrumbStore.shared.onClearBreadcrumb = { [weak self] stageID in
            self?.focusTracker.clearBreadcrumb(stageID: stageID)
        }

        // 4. Hook soft daily time-budget notification (once per Stage per cycle-day)
        focusTracker.onSoftBudgetExceeded = { [weak self] stageID, _, _ in
            self?.presentStagePrinciplesCard(stageID: stageID, forceBudgetWarning: true)
        }
        focusTracker.onConfigurationChanged = { [weak self] in
            self?.syncStagesBarBreadcrumbs()
        }

        // 5. Hook DailyRhythmManager Deep Work start/stop for Visual Spotlight + Soundscape auto-play
        container.dailyRhythmManager.onDeepWorkStateChanged = { [weak self] isActive in
            self?.handleDeepWorkStateChanged(isActive: isActive)
        }

        // 6. Hook MorningHandoffController card dismissals
        container.morningHandoffController.onDismissStageIntentionCard = { [weak self] in
            self?.dismissStageIntentionCard()
        }
        container.morningHandoffController.onDismissDailyWrapUp = { [weak self] in
            self?.dismissDailyWrapUp()
        }

        // 7. Observe Stage switches (focus time tracking + first-entry principles card + spotlight sync)
        container.stageManager.switchPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] summary in
                guard let self else { return }
                let stageUUID = summary.toStageID.rawValue
                self.focusTracker.recordStageSwitch(to: stageUUID)
                self.maybeShowFirstEntryPrinciplesCard(stageID: stageUUID)
                self.syncVisualSpotlight()
            }
            .store(in: &cancellables)

        // 8. Observe focused window changes so Visual Spotlight always orders `.below` the live active window
        container.windowTracker.eventsPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case .focusedWindowChanged, .windowUpdated, .windowClosed, .snapshotUpdated:
                    self.syncVisualSpotlight()
                case .windowAdded:
                    break
                }
            }
            .store(in: &cancellables)
    }

    public func start(container: AppContainer) {
        self.container = container
        if let activeID = container.stageManager.activeStageID?.rawValue {
            focusTracker.recordStageSwitch(to: activeID)
        }
        syncStagesBarBreadcrumbs()
        syncVisualSpotlight()
    }

    public func handleSystemLifecycleEvent(
        _ event: SleepWakeLifecycleEvent,
        isCurrentlyLocked: Bool = false
    ) {
        focusTracker.handleSystemLifecycleEvent(event, isCurrentlyLocked: isCurrentlyLocked)
        switch event {
        case .screenLocked, .willSleep, .screensDidSleep:
            spotlightOverlayController.hide()
        case .screenUnlocked:
            syncVisualSpotlight()
        case .didWake, .screensDidWake:
            if isCurrentlyLocked || focusTracker.isPaused {
                spotlightOverlayController.hide()
            } else {
                syncVisualSpotlight()
            }
        }
    }

    /// Runs BEFORE `morningHandoffController.update(...)` inside `syncDailyRhythmPresentation()`
    /// so the 15-second Daily Wrap-Up card surfaces automatically on Sleep `.windDown` entry and
    /// clears cleanly once Sleep wind-down finishes.
    public func preparePresentationState(container: AppContainer) {
        self.container = container
        let manager = container.dailyRhythmManager
        let isSleepWindDown = (manager.currentPhase == .windDown)
            && (manager.activeBlock?.category == .sleep)

        if isSleepWindDown {
            let cycleKey = manager.runtimeState.cycleKey ?? DailyRhythmScheduler.cycleKey(for: Date())
            if shownWrapUpCycleKeys.insert(cycleKey).inserted {
                presentDailyWrapUp(isPreview: false, triggerResync: false)
            }
        } else if !isDailyWrapUpPreview && activeDailyWrapUp != nil {
            activeDailyWrapUp = nil
        }
    }

    public func syncForDailyRhythmChange(container: AppContainer) {
        self.container = container
        container.settingsViewModel.isAmbientSoundscapePlaying = soundscapeEngine.isPlaying
        syncVisualSpotlight()
    }

    @discardableResult
    public func selectCurtainTheme(_ theme: CurtainThemeID) -> Bool {
        let unlocked = computeHabitRadarSummary().unlockedThemes
        guard focusTracker.setSelectedCurtainTheme(theme, unlockedThemes: unlocked) else {
            return false
        }
        container?.syncDailyRhythmPresentation()
        return true
    }

    public func presentDailyWrapUp(isPreview: Bool, triggerResync: Bool = true) {
        guard let container else { return }
        focusTracker.flushElapsed()
        let stageNames = Dictionary(
            uniqueKeysWithValues: container.stageManager.stages.map { ($0.id.rawValue, $0.name) }
        )
        let summary = wrapUpBuilder.build(
            journal: container.dailyRhythmManager.journal,
            stageFocusMinutesByID: focusTracker.todayMinutesByStage(),
            stageNamesByID: stageNames,
            referenceDate: Date()
        )
        activeDailyWrapUp = summary
        isDailyWrapUpPreview = isPreview
        if triggerResync {
            container.syncDailyRhythmPresentation()
        }
    }

    public func dismissDailyWrapUp() {
        activeDailyWrapUp = nil
        isDailyWrapUpPreview = false
        container?.syncDailyRhythmPresentation()
    }

    public func presentStagePrinciplesCard(stageID: UUID, forceBudgetWarning: Bool) {
        guard let container else { return }
        let rule = focusTracker.intentionRule(for: stageID)
        let budgetStatus = focusTracker.softBudgetStatus(for: stageID)
        let principles = rule?.principles ?? []
        guard !principles.isEmpty || budgetStatus != nil || forceBudgetWarning else { return }

        let stageName = container.stageManager.stages
            .first(where: { $0.id.rawValue == stageID })?
            .name ?? stageID.uuidString.prefix(8).description

        activeStageIntentionCard = StageIntentionCardPayload(
            stageID: stageID,
            stageName: stageName,
            principles: principles,
            elapsedMinutesToday: budgetStatus?.elapsedMinutes ?? (focusTracker.totalSecondsToday(for: stageID) / 60),
            softDailyBudgetMinutes: budgetStatus?.budgetMinutes,
            isSoftBudgetExceeded: forceBudgetWarning || (budgetStatus?.isExceeded ?? false)
        )
        container.syncDailyRhythmPresentation()
    }

    public func dismissStageIntentionCard() {
        activeStageIntentionCard = nil
        container?.syncDailyRhythmPresentation()
    }

    public func computeHabitRadarSummary() -> HabitRadarSummary {
        guard let container else {
            return habitRadarCalculator.compute(journal: .empty, referenceDate: Date())
        }
        return habitRadarCalculator.compute(
            journal: container.dailyRhythmManager.journal,
            referenceDate: Date()
        )
    }

    public func markSoundscapeAutoStartedIfDeepWorkActive() {
        guard let container,
              focusTracker.configuration.soundscape.autoPlayWithDeepWork,
              container.dailyRhythmManager.isDeepWorkActive,
              soundscapeEngine.isPlaying else {
            return
        }
        soundscapeAutoStartedByDeepWork = true
    }

    public func performSafeRecovery() {
        soundscapeAutoStartedByDeepWork = false
        soundscapeEngine.stopImmediately()
        spotlightOverlayController.teardown()
        focusTracker.performSafeRecovery()
        activeStageIntentionCard = nil
        activeDailyWrapUp = nil
        isDailyWrapUpPreview = false
        container?.settingsViewModel.isAmbientSoundscapePlaying = false
        container?.syncDailyRhythmPresentation()
    }

    public func syncAfterBackupRestore() {
        handleConfigurationMutated()
    }

    public func shutdown() {
        focusTracker.shutdown()
        cancellables.removeAll()
        soundscapeEngine.setOnPlaybackStateChanged(nil)
        soundscapeAutoStartedByDeepWork = false
        soundscapeEngine.stopImmediately()
        spotlightOverlayController.teardown()
    }

    // MARK: - Private Coordination

    private func handleConfigurationMutated() {
        syncStagesBarBreadcrumbs()
        if soundscapeEngine.isPlaying {
            soundscapeEngine.setVolume(focusTracker.configuration.soundscape.volume)
        }
        container?.settingsViewModel.isAmbientSoundscapePlaying = soundscapeEngine.isPlaying
        syncVisualSpotlight()
        container?.syncDailyRhythmPresentation()
    }

    private func handleDeepWorkStateChanged(isActive: Bool) {
        let soundCfg = focusTracker.configuration.soundscape
        if isActive {
            if soundCfg.autoPlayWithDeepWork {
                soundscapeEngine.play(
                    kind: soundCfg.selectedKind,
                    volume: soundCfg.volume,
                    fadeInSeconds: soundCfg.fadeInSeconds
                )
                soundscapeAutoStartedByDeepWork = true
            }
        } else {
            if soundscapeAutoStartedByDeepWork && soundscapeEngine.isPlaying {
                soundscapeEngine.fadeOutAndStop(fadeOutSeconds: soundCfg.fadeOutSeconds)
            }
            soundscapeAutoStartedByDeepWork = false
        }
        container?.settingsViewModel.isAmbientSoundscapePlaying = soundscapeEngine.isPlaying
        syncVisualSpotlight()
    }

    private func maybeShowFirstEntryPrinciplesCard(stageID: UUID) {
        guard let rule = focusTracker.intentionRule(for: stageID),
              rule.showOnEntry,
              !rule.principles.isEmpty else {
            return
        }
        guard shownEntryStagesThisSession.insert(stageID).inserted else { return }
        presentStagePrinciplesCard(stageID: stageID, forceBudgetWarning: false)
    }

    private func syncStagesBarBreadcrumbs() {
        StagesBarBreadcrumbStore.shared.breadcrumbsByStageID = focusTracker.configuration.breadcrumbsByStageID
    }

    private func syncVisualSpotlight() {
        guard let container else { return }
        let manager = container.dailyRhythmManager
        let shouldSpotlight = focusTracker.configuration.visualSpotlightEnabled
            && manager.isDeepWorkActive
            && !manager.shouldShowFullScreenOverlay
            && !focusTracker.isPaused

        guard shouldSpotlight else {
            spotlightOverlayController.hide()
            return
        }

        let focusedWID = container.windowTracker.focusedWindowID
            ?? container.windowTracker.windows.first(where: \.isFocused)?.windowID
        let focusedTracked = focusedWID.flatMap { container.windowTracker.window(for: $0) }
        let monitors = container.monitorManager.connectedMonitors()

        let appKitFrames: [CGRect]
        let focusedAppKitFrame: CGRect?
        if !monitors.isEmpty {
            let resolved = VisualSpotlightOverlayController.resolveAppKitTargets(
                monitors: monitors,
                focusedWindowCGFrame: focusedTracked?.frame
            )
            appKitFrames = resolved.appKitFrames
            focusedAppKitFrame = resolved.focusedAppKitFrame
        } else {
            appKitFrames = NSScreen.screens.map(\.frame)
            if let cgFrame = focusedTracked?.frame, let primaryHeight = appKitFrames.first?.height, primaryHeight > 0 {
                focusedAppKitFrame = SafeAreaCalculator.toAppKitCoordinates(cgFrame, primaryDisplayHeight: primaryHeight)
            } else {
                focusedAppKitFrame = nil
            }
        }

        spotlightOverlayController.update(
            isActive: true,
            opacity: focusTracker.configuration.visualSpotlightOpacity,
            focusedWindowID: focusedWID?.rawValue,
            focusedWindowFrame: focusedAppKitFrame,
            displayFrames: appKitFrames
        )
    }
}
