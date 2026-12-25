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
        try await Task.sleep(for: .milliseconds(60))
        #expect(manager.isSystemScreenLocked == true)
        harness.container.stageSleepWakeGate.handleEvent(.screenUnlocked)
        try await Task.sleep(for: .milliseconds(60))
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
        try await Task.sleep(for: .milliseconds(50))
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

        // 6. Curtain Theme selection flows into DailyRhythmOverlayController preview
        focus.focusTracker.setSelectedCurtainTheme(.alpineAurora)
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

        // 8. Lock/sleep pauses StageFocusTimeTracker via stageSleepWakeGate
        container.stageSleepWakeGate.handleEvent(.screenLocked)
        try await Task.sleep(for: .milliseconds(50))
        #expect(focus.focusTracker.isPaused == true)
        container.stageSleepWakeGate.handleEvent(.screenUnlocked)
        try await Task.sleep(for: .milliseconds(50))
        #expect(focus.focusTracker.isPaused == false)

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
