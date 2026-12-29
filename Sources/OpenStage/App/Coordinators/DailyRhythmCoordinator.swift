import AppKit
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI

extension AppContainer {
    public func syncDailyRhythmPresentation() {
        let language = preferencesStore.languageOverride
        let displayFrames = activeDailyRhythmDisplayFrames()

        // 1. Click-through warm amber veil
        circadianWarmTintOverlayController.update(
            opacity: dailyRhythmManager.warmTintOpacity,
            displayFrames: displayFrames
        )

        // 2. Click-through 20-20-20 eye-care border rim
        eyeCareBorderOverlayController.update(
            isActive: dailyRhythmManager.isEyeCareBorderActive && !dailyRhythmManager.shouldShowFullScreenOverlay,
            remainingSeconds: dailyRhythmManager.eyeCareRemainingSeconds,
            language: language,
            displayFrames: displayFrames
        )

        // 3. Sleep-only Wind-Down Shutdown Note card
        if dailyRhythmManager.shouldShowWindDownCard,
           let block = dailyRhythmManager.activeBlock {
            windDownCardController.present(
                block: block,
                endsAt: dailyRhythmManager.currentPhaseEndsAt,
                isInPreDisconnectWarning: dailyRhythmManager.isInPreDisconnectWarning,
                language: language
            )
        } else {
            windDownCardController.dismiss()
        }

        // 4. Full-screen desk-away overlay (formal focused/strict or explicit safe preview)
        let trend = dailyRhythmManager.sevenDayTrend()
        if dailyRhythmManager.shouldShowFullScreenOverlay,
           let block = dailyRhythmManager.overlayDisplayBlock {
            let isPreview = dailyRhythmManager.isDryRunOverlayPreviewActive
            dailyRhythmOverlayController.present(
                block: block,
                endsAt: isPreview ? dailyRhythmManager.previewEndsAt : dailyRhythmManager.currentPhaseEndsAt,
                remainingPasses: isPreview ? 1 : dailyRhythmManager.remainingEmergencyPassesInCycle,
                language: language,
                curtainTheme: focusIntelligenceCoordinator.selectedCurtainTheme,
                audioGuide: dailyRhythmManager.audioGuide,
                localAudioPath: dailyRhythmManager.configuration.audioGuide.localAudioFilePath,
                audioConfig: dailyRhythmManager.configuration.audioGuide,
                isDryRunPreview: isPreview,
                isDryRunSession: !isPreview && dailyRhythmManager.isDryRunActive,
                currentSnack: dailyRhythmManager.currentExerciseSnack,
                todayExerciseSets: trend.todayExerciseSets,
                todayExerciseSummary: trend.todayExerciseSummary,
                displayFrames: displayFrames,
                autoOpenPassModalKind: dailyRhythmManager.activePreviewMode == .strictCurfewPassModal ? .temporaryPass : nil
            )
        } else {
            dailyRhythmOverlayController.dismiss()
        }

        // 5. Prepare Wave 3 presentation state (auto-surface or auto-clear 15s Daily Wrap-Up) BEFORE updating floating cards
        focusIntelligenceCoordinator.preparePresentationState(container: self)

        // Floating card host: Dry-Run notice, gentle reminder, lock-stages-only banner, upcoming break, Deep Work break, nudge, morning momentum, principles & wrap-up
        let isGentlePreview = dailyRhythmManager.isGentleReminderPreviewActive
        let gentleBlock: RhythmBlockRecord? = isGentlePreview
            ? dailyRhythmManager.previewOverlayBlock
            : (dailyRhythmManager.shouldShowGentleReminderCard ? dailyRhythmManager.activeBlock : nil)
        let gentleEndsAt: Date? = isGentlePreview
            ? dailyRhythmManager.previewEndsAt
            : (gentleBlock != nil ? dailyRhythmManager.currentPhaseEndsAt : nil)

        let isLockPreview = dailyRhythmManager.isLockStagesOnlyPreviewActive
        let lockStagesBlock: RhythmBlockRecord? = isLockPreview
            ? dailyRhythmManager.previewOverlayBlock
            : (dailyRhythmManager.shouldShowLockStagesOnlyBanner ? dailyRhythmManager.activeBlock : nil)
        let lockStagesEndsAt: Date? = isLockPreview
            ? dailyRhythmManager.previewEndsAt
            : (lockStagesBlock != nil ? dailyRhythmManager.currentPhaseEndsAt : nil)
        let lockedStageNames: [String] = {
            guard let block = lockStagesBlock else { return [] }
            let matched = stageManager.stages
                .filter { block.lockedStageIDs.contains($0.id.rawValue) }
                .map(\.name)
            if !matched.isEmpty { return matched }
            guard isLockPreview else { return [] }
            if let first = stageManager.stages.first?.name { return [first] }
            return [L10n.string("daily_rhythm.lock_banner.default_work_stage", language: language)]
        }()
        let restStageDisplayName: String = {
            if let restID = lockStagesBlock?.fallbackRestStageID,
               let stage = stageManager.stages.first(where: { $0.id.rawValue == restID }) {
                return stage.name
            }
            return L10n.string("daily_rhythm.editor.clean_desktop", language: language)
        }()

        let upcomingBlock = dailyRhythmManager.shouldShowUpcomingBreakBanner ? dailyRhythmManager.activeBlock : nil
        morningHandoffController.update(
            note: dailyRhythmManager.pendingMorningShutdownNote,
            showCheckIn: dailyRhythmManager.shouldShowMorningCheckIn,
            activeNudge: dailyRhythmManager.activeCircadianNudge,
            gentleReminderBlock: gentleBlock,
            gentleReminderEndsAt: gentleEndsAt,
            isGentleReminderPreview: isGentlePreview,
            lockStagesBannerBlock: lockStagesBlock,
            lockStagesBannerEndsAt: lockStagesEndsAt,
            lockedStageNames: lockedStageNames,
            restStageDisplayName: restStageDisplayName,
            isLockStagesPreview: isLockPreview,
            isDryRunSession: dailyRhythmManager.isDryRunActive,
            upcomingBreakBlock: upcomingBlock,
            upcomingBreakEndsAt: upcomingBlock != nil ? dailyRhythmManager.currentPhaseEndsAt : nil,
            showDeepWorkBreakPrompt: dailyRhythmManager.deepWorkCompletionPromptActive,
            currentSnack: dailyRhythmManager.currentExerciseSnack,
            stageIntentionCard: focusIntelligenceCoordinator.activeStageIntentionCard,
            dailyWrapUpSummary: focusIntelligenceCoordinator.activeDailyWrapUp,
            isDailyWrapUpPreview: focusIntelligenceCoordinator.isDailyWrapUpPreview,
            ultradianStretchNudge: smartContextTriggerCoordinator.activeUltradianNudge,
            language: language
        )

        // 6. MenuBar status summary & quick actions
        if let block = dailyRhythmManager.activeBlock, dailyRhythmManager.currentPhase != .idle {
            let phaseText = Self.dailyRhythmPhaseTitle(dailyRhythmManager.currentPhase, language: language)
            let dryRunPrefix = dailyRhythmManager.isDryRunActive
                ? "\(L10n.string("menubar.daily_rhythm.dry_run_tag", language: language)) "
                : ""
            menuBarManager.dailyRhythmStatusSummary = "\(dryRunPrefix)\(block.name) · \(phaseText)"
            menuBarManager.showDailyRhythmWindDownAction = dailyRhythmManager.shouldShowWindDownCard
            menuBarManager.showDailyRhythmEmergencyPassAction = (!dailyRhythmManager.isDryRunActive
                && dailyRhythmManager.currentPhase == .active
                && block.enforcementLevel == .strictCurfew)
        } else {
            menuBarManager.dailyRhythmStatusSummary = nil
            menuBarManager.showDailyRhythmWindDownAction = false
            menuBarManager.showDailyRhythmEmergencyPassAction = false
        }
        menuBarManager.isDeepWorkActive = dailyRhythmManager.isDeepWorkActive
        menuBarManager.deepWorkDurationMinutes = dailyRhythmManager.configuration.deepWorkDefaults.defaultDurationMinutes

        // 7. Push privacy-safe read-only snapshot to private Phone Live Status server & Single-Window Remote companion
        let phoneSnapshot = dailyRhythmManager.buildPhoneStatusSnapshot()
        dailyRhythmManager.pushPhoneStatusSnapshot()
        singleWindowRemoteManager.updateRhythmSnapshot(phoneSnapshot)

        // 8. Enforce Sleep Strict Curfew & locked-Stage filter on Single-Window Phone Remote
        let isoFormatter = ISO8601DateFormatter()
        let isFormalSleepCurfew = !dailyRhythmManager.isDryRunActive
            && dailyRhythmManager.currentPhase == .active
            && dailyRhythmManager.activeBlock?.category == .sleep
            && dailyRhythmManager.activeBlock?.enforcementLevel == .strictCurfew
        let lockedStages: Set<UUID> = {
            guard !dailyRhythmManager.isDryRunActive,
                  dailyRhythmManager.currentPhase == .active,
                  let block = dailyRhythmManager.activeBlock,
                  block.lockWorkStages else {
                return []
            }
            return Set(block.lockedStageIDs)
        }()
        let remoteLockState = RemoteCurfewLockState(
            isLocked: isFormalSleepCurfew,
            phaseLabelZH: isFormalSleepCurfew ? Self.dailyRhythmPhaseTitle(.active, language: .simplifiedChinese) : "",
            phaseLabelEN: isFormalSleepCurfew ? Self.dailyRhythmPhaseTitle(.active, language: .english) : "",
            endsAtISO8601: isFormalSleepCurfew ? dailyRhythmManager.currentPhaseEndsAt.map { isoFormatter.string(from: $0) } : nil,
            lockedStageIDs: lockedStages
        )
        singleWindowRemoteManager.syncCurfewPolicy(remoteLockState)

        // 9. Synchronize Feature 005 Wave 3 Focus Intelligence (Visual Spotlight, Daily Wrap-Up, Soundscape status)
        focusIntelligenceCoordinator.syncForDailyRhythmChange(container: self)

        // 10. Synchronize Feature 007 Extensions (curfew clear + rhythm.phase_changed event)
        extensionsCoordinator.notifyDailyRhythmChanged()
    }

    public static func dailyRhythmPhaseTitle(_ phase: CurfewPhase, language: AppLanguage) -> String {
        switch phase {
        case .idle:
            return L10n.string("daily_rhythm.phase.idle", language: language)
        case .preWindDownCue:
            return L10n.string("daily_rhythm.phase.preWindDownCue", language: language)
        case .windDown:
            return L10n.string("daily_rhythm.phase.windDown", language: language)
        case .active:
            return L10n.string("daily_rhythm.phase.active", language: language)
        case .temporaryPass:
            return L10n.string("daily_rhythm.phase.temporaryPass", language: language)
        case .ended:
            return L10n.string("daily_rhythm.phase.ended", language: language)
        }
    }

    public func presentDailyRhythmWindDownUI() {
        guard let block = dailyRhythmManager.activeBlock, block.category == .sleep else { return }
        dailyRhythmManager.clearWindDownDismissal()
        windDownCardController.present(
            block: block,
            endsAt: dailyRhythmManager.currentPhaseEndsAt,
            isInPreDisconnectWarning: dailyRhythmManager.isInPreDisconnectWarning,
            language: preferencesStore.languageOverride
        )
    }

    public func presentDailyRhythmEmergencyPassUI() {
        let block = dailyRhythmManager.activeBlock ?? .sleepTemplate()
        let trend = dailyRhythmManager.sevenDayTrend()
        dailyRhythmOverlayController.present(
            block: block,
            endsAt: dailyRhythmManager.currentPhaseEndsAt,
            remainingPasses: dailyRhythmManager.remainingEmergencyPassesInCycle,
            language: preferencesStore.languageOverride,
            curtainTheme: focusIntelligenceCoordinator.selectedCurtainTheme,
            audioGuide: dailyRhythmManager.audioGuide,
            localAudioPath: dailyRhythmManager.configuration.audioGuide.localAudioFilePath,
            audioConfig: dailyRhythmManager.configuration.audioGuide,
            currentSnack: dailyRhythmManager.currentExerciseSnack,
            todayExerciseSets: trend.todayExerciseSets,
            todayExerciseSummary: trend.todayExerciseSummary,
            displayFrames: activeDailyRhythmDisplayFrames()
        )
        dailyRhythmOverlayController.openPassModal(kind: .temporaryPass)
    }

    public func presentDailyRhythmQuitGuardUI() {
        let block = dailyRhythmManager.activeBlock ?? .sleepTemplate()
        let trend = dailyRhythmManager.sevenDayTrend()
        dailyRhythmOverlayController.present(
            block: block,
            endsAt: dailyRhythmManager.currentPhaseEndsAt,
            remainingPasses: dailyRhythmManager.remainingEmergencyPassesInCycle,
            language: preferencesStore.languageOverride,
            curtainTheme: focusIntelligenceCoordinator.selectedCurtainTheme,
            audioGuide: dailyRhythmManager.audioGuide,
            localAudioPath: dailyRhythmManager.configuration.audioGuide.localAudioFilePath,
            audioConfig: dailyRhythmManager.configuration.audioGuide,
            currentSnack: dailyRhythmManager.currentExerciseSnack,
            todayExerciseSets: trend.todayExerciseSets,
            todayExerciseSummary: trend.todayExerciseSummary,
            displayFrames: activeDailyRhythmDisplayFrames(),
            openQuitGuardImmediately: true
        )
    }

    private func activeDailyRhythmDisplayFrames() -> [CGRect] {
        let frames = monitorManager.connectedMonitors().map(\.frame)
        if !frames.isEmpty {
            return frames
        }
        return NSScreen.screens.map(\.frame)
    }
}

