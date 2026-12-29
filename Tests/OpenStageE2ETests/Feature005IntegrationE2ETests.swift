import Foundation
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Testing

@Suite("Feature 005 Wave 1 & Wave 3 End-to-End Integration Tests")
@MainActor
struct Feature005IntegrationE2ETests {
    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(15),
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }

    @Test("E2EM8AppHarness wires Phone Live Status toggle/snapshots, stageSleepWakeGate lock/unlock routing, and Safe Recovery teardown")
    func wave1EndToEndWiringAndRecovery() async throws {
        let harness = E2EM8AppHarness(prefix: "f005-w1-e2e")
        defer { harness.teardown() }
        await harness.start()

        let manager = harness.container.dailyRhythmManager
        #expect(manager.phoneStatusState == .stopped)
        #expect(manager.isDisplayAwakeAssertionHeld == false)

        // Enable Phone Live Status via manager config helper (uses NoOpPhoneStatusServer in headless harness)
        try await manager.updatePhoneStatusBridgeConfig {
            $0.enabled = true
            $0.registerWithDevgate = false
        }
        if case .running = manager.phoneStatusState {
            // Expected
        } else {
            Issue.record("Expected phoneStatusState .running, got \(manager.phoneStatusState)")
        }

        // Open preview -> live snapshot updates to reflect preview
        manager.openPreview(.focusedBreakOverlay, for: nil)
        let previewSnap = manager.buildPhoneStatusSnapshot()
        #expect(previewSnap.isDryRun == true)
        #expect(previewSnap.phase == .active)
        manager.closeAllPreviews()

        // Route screenLocked -> screenUnlocked through stageSleepWakeGate
        harness.container.stageSleepWakeGate.handleEvent(.screenLocked)
        await waitUntil { manager.isSystemScreenLocked == true }
        #expect(manager.isSystemScreenLocked == true)
        harness.container.stageSleepWakeGate.handleEvent(.screenUnlocked)
        await waitUntil { manager.isSystemScreenLocked == false }
        #expect(manager.isSystemScreenLocked == false)

        // Safe Recovery stops phone status listener and releases any awake assertion
        await manager.performSafeRecovery()
        #expect(manager.isDisplayAwakeAssertionHeld == false)
        #expect(manager.phoneStatusState == .stopped)
    }

    @Test("E2EM8AppHarness Wave 3: Deep Work spotlight + offline soundscape auto-play + Sleep audio mutex + breadcrumbs + principles + curtain themes + 15s Daily Wrap-Up + Safe Recovery")
    func wave3EndToEndFocusIntelligenceAndHabitJourney() async throws {
        let harness = E2EM8AppHarness(prefix: "f005-w3-e2e")
        defer { harness.teardown() }
        await harness.start()

        let container = harness.container
        let focus = container.focusIntelligenceCoordinator
        let rhythm = container.dailyRhythmManager
        let stage1 = try #require(container.stageManager.stages.first)

        // Create a second Stage to exercise Stage switch breadcrumbs, principles card & tracking
        let stage2 = try await container.stageManager.createStage(name: "Deep Coding", mode: .native, switchToNewStage: false)

        // 1. Breadcrumb persistence + StagesBarBreadcrumbStore sync
        StagesBarBreadcrumbStore.shared.save(stageID: stage1.id, text: "Verify checkout edge case line 42")
        #expect(focus.focusTracker.breadcrumb(for: stage1.id.rawValue)?.noteText == "Verify checkout edge case line 42")
        #expect(StagesBarBreadcrumbStore.shared.noteText(for: stage1.id) == "Verify checkout edge case line 42")

        // 2. Stage principles + soft daily budget card surfaces on first switch to stage2
        focus.focusTracker.setIntentionRule(
            StageIntentionRuleRecord(
                stageID: stage2.id.rawValue,
                principles: ["Write tests first", "Zero scope creep"],
                softDailyBudgetMinutes: 90,
                showOnEntry: true
            )
        )
        _ = try await container.stageManager.switchToStage(stage2.id, reason: .userAction)
        await waitUntil { focus.activeStageIntentionCard?.stageID == stage2.id.rawValue }
        #expect(focus.activeStageIntentionCard?.stageID == stage2.id.rawValue)
        #expect(focus.activeStageIntentionCard?.principles == ["Write tests first", "Zero scope creep"])
        #expect(container.morningHandoffController.viewModel.stageIntentionCard?.stageID == stage2.id.rawValue)
        focus.dismissStageIntentionCard()
        #expect(focus.activeStageIntentionCard == nil)

        // 3. Configure Visual Spotlight + Auto-Play Ambient Soundscape + Start Deep Work
        focus.focusTracker.setVisualSpotlight(enabled: true, opacity: 0.24)
        focus.focusTracker.updateSoundscapeConfig {
            $0.selectedKind = .brownNoise
            $0.volume = 0.55
            $0.autoPlayWithDeepWork = true
            $0.fadeInSeconds = 1.5
            $0.fadeOutSeconds = 1.0
        }
        await rhythm.startDeepWorkShield(
            durationMinutes: 45,
            shieldedStageIDs: [stage1.id.rawValue],
            focusLabel: "Wave 3 Sprint"
        )
        #expect(rhythm.isDeepWorkActive == true)
        #expect(focus.soundscapeEngine.isPlaying == true)
        #expect(focus.soundscapeEngine.activeKind == .brownNoise)

        // 4. Starting Sleep breathing pacer enforces Sleep-audio mutex -> fades out active soundscape
        rhythm.audioGuide.startPacer(pattern: .physiologicalSigh, volume: 0.35)
        #expect(rhythm.audioGuide.isPacerPlaying == true)
        #expect(focus.soundscapeEngine.isPlaying == false)

        // 5. Completing Deep Work + Eye Care + Exercise Snack populates Journal, Habit Radar & 15s Daily Wrap-Up
        await rhythm.stopDeepWorkShield(completedNaturally: true)
        try rhythm.recordEyeCareBreakCompleted()
        try rhythm.completeExerciseSnack()
        try rhythm.saveShutdownNote(
            stoppedAt: "Wave 3 E2E green",
            tomorrowFirstStep: "Tag release",
            todayOneWin: "Completed Wave 3 end-to-end",
            strayThoughts: "",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )

        #expect(rhythm.journal.deepWorkSessionLogs.count == 1)
        #expect(rhythm.journal.eyeCareBreakLogs.count == 1)
        let radar = focus.computeHabitRadarSummary()
        #expect(radar.isEmptyHistory == false)
        #expect(radar.bodyScore > 0)
        #expect(radar.focusScore > 0)
        #expect(radar.visionScore > 0)
        #expect(radar.activeDaysStreak >= 1)

        // 6. P1-6: Curtain Theme unlock enforcement: day-1 (1 active day) MUST reject/fall back from .alpineAurora (3-day threshold) to .nocturnalAmber
        #expect(focus.selectCurtainTheme(.alpineAurora) == false)
        #expect(focus.selectedCurtainTheme == .nocturnalAmber)
        rhythm.openPreview(.fullScreenSleepOverlay, for: nil)
        #expect(container.dailyRhythmOverlayController.viewModel.curtainTheme == .nocturnalAmber)
        rhythm.closeAllPreviews()

        // Seed 2 prior active days (total 3 active days) -> .alpineAurora unlocks and applies to curtain preview!
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let twoDaysAgo = Calendar.current.date(byAdding: .day, value: -2, to: Date())!
        try rhythm.recordEyeCareBreakCompleted(at: yesterday)
        try rhythm.recordEyeCareBreakCompleted(at: twoDaysAgo)
        #expect(focus.selectCurtainTheme(.alpineAurora) == true)
        #expect(focus.selectedCurtainTheme == .alpineAurora)
        rhythm.openPreview(.fullScreenSleepOverlay, for: nil)
        #expect(container.dailyRhythmOverlayController.viewModel.curtainTheme == .alpineAurora)
        rhythm.closeAllPreviews()

        // 7. 15-Second Daily Wrap-Up preview card renders with aggregated activity
        focus.presentDailyWrapUp(isPreview: true)
        #expect(focus.activeDailyWrapUp?.totalDeepWorkMinutes == 45)
        #expect(focus.activeDailyWrapUp?.exerciseSets == 1)
        #expect(focus.activeDailyWrapUp?.eyeCareBreaksCount == 1)
        #expect(focus.activeDailyWrapUp?.todayOneWin == "Completed Wave 3 end-to-end")
        #expect(container.morningHandoffController.viewModel.dailyWrapUpSummary?.totalDeepWorkMinutes == 45)
        focus.dismissDailyWrapUp()

        // 7b. P1-5: Entering Sleep .windDown automatically surfaces the 15s Daily Wrap-Up in MorningHandoffController on the same sync pass, and clears stale wrap-up after leaving wind-down
        let now = Date()
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let sleepStartMin = (nowMin + 10) % 1440
        let sleepEndMin = (sleepStartMin + 360) % 1440
        var sleepBlock = RhythmBlockRecord.sleepTemplate(name: "Sleep WindDown Test")
        sleepBlock.startMinutes = sleepStartMin
        sleepBlock.endMinutes = sleepEndMin
        sleepBlock.windDownMinutes = 25
        sleepBlock.gradualPlan = nil
        var windDownCfg = rhythm.configuration
        windDownCfg.masterEnabled = true
        windDownCfg.dryRunModeEnabled = true
        windDownCfg.blocks = [sleepBlock]
        _ = try rhythm.applyConfiguration(windDownCfg)
        await rhythm.reconcileNow()
        #expect(rhythm.currentPhase == .windDown)
        #expect(focus.activeDailyWrapUp != nil)
        #expect(container.morningHandoffController.viewModel.dailyWrapUpSummary != nil)
        #expect(container.morningHandoffController.viewModel.isDailyWrapUpPreview == false)

        // Turning off master transitions to .idle -> non-preview activeDailyWrapUp auto-clears
        _ = try rhythm.requestSetMasterEnabled(false)
        await rhythm.reconcileNow()
        #expect(rhythm.currentPhase == .idle)
        #expect(focus.activeDailyWrapUp == nil)
        #expect(container.morningHandoffController.viewModel.dailyWrapUpSummary == nil)

        // 8. P1-7: Lock/sleep pauses StageFocusTimeTracker via stageSleepWakeGate, and wake-while-locked MUST keep it paused until screenUnlocked
        container.stageSleepWakeGate.handleEvent(.screenLocked)
        await waitUntil { focus.focusTracker.isPaused == true }
        #expect(focus.focusTracker.isPaused == true)
        container.stageSleepWakeGate.handleEvent(.screensDidWake)
        try await Task.sleep(for: .milliseconds(50))
        #expect(focus.focusTracker.isPaused == true)
        container.stageSleepWakeGate.handleEvent(.screenUnlocked)
        await waitUntil { focus.focusTracker.isPaused == false }
        #expect(focus.focusTracker.isPaused == false)

        // 8b. P1-3: Soundscape external stop (device disconnect) updates SettingsViewModel.isAmbientSoundscapePlaying immediately
        focus.soundscapeEngine.play(kind: .pinkNoise, volume: 0.4, fadeInSeconds: 1.0)
        await waitUntil { container.settingsViewModel.isAmbientSoundscapePlaying == true }
        #expect(container.settingsViewModel.isAmbientSoundscapePlaying == true)
        (focus.soundscapeEngine as? NoOpAmbientSoundscapeSynthesizer)?.simulateExternalStopForTesting()
        await waitUntil { container.settingsViewModel.isAmbientSoundscapePlaying == false }
        #expect(container.settingsViewModel.isAmbientSoundscapePlaying == false)

        // 9. Safe Recovery clears spotlight, stops soundscape, and dismisses wrap-up cleanly without wiping history
        focus.soundscapeEngine.play(kind: .gentleRain, volume: 0.4, fadeInSeconds: 1.0)
        focus.performSafeRecovery()
        await rhythm.performSafeRecovery()
        #expect(focus.soundscapeEngine.isPlaying == false)
        #expect(focus.spotlightOverlayController.isActive == false)
        #expect(focus.focusTracker.configuration.visualSpotlightEnabled == false)
        #expect(focus.activeDailyWrapUp == nil)
        #expect(focus.focusTracker.breadcrumb(for: stage1.id.rawValue)?.noteText == "Verify checkout edge case line 42")
    }
}
