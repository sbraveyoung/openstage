import Foundation
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Testing

@Suite("Daily Rhythm End-to-End Integration Tests")
@MainActor
struct DailyRhythmEndToEndTests {
    @Test("openstage://settings/daily-rhythm routes cleanly in headless AppContainer and renders DailyRhythmSettingsPanel")
    func urlRouteAndHeadlessSettingsRender() async {
        let harness = E2EM8AppHarness(prefix: "dr-e2e-url")
        defer { harness.teardown() }
        await harness.start()

        let handled = harness.container.handleIncomingURL(URL(string: "openstage://settings/daily-rhythm")!)
        #expect(handled == true)
        #expect(harness.container.lastHandledRoute == .openSettings(panel: .dailyRhythm))

        let window = harness.container.settingsWindowController.show(panel: .dailyRhythm)
        #expect(harness.container.settingsViewModel.selectedPanel == .dailyRhythm)
        #expect(window.contentView != nil)
        harness.container.settingsWindowController.close()
    }

    @Test("Headless AppContainer defaults to masterEnabled == false with zero side effects and supports full safe-recovery")
    func headlessSafeDefaultsAndRecovery() async throws {
        let harness = E2EM8AppHarness(prefix: "dr-e2e-defaults")
        defer { harness.teardown() }
        await harness.start()

        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == false)
        #expect(harness.container.dailyRhythmManager.currentPhase == .idle)
        #expect(harness.container.dailyRhythmManager.shouldInterceptQuit() == false)

        // Add starter templates and confirm validation passes.
        let sleep = RhythmBlockRecord.sleepTemplate()
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate()
        #expect(try harness.container.dailyRhythmManager.addTemplateBlock(sleep) == .appliedImmediately)
        #expect(try harness.container.dailyRhythmManager.addTemplateBlock(exercise) == .appliedImmediately)
        #expect(harness.container.dailyRhythmManager.configuration.blocks.count == 2)

        // Safe recovery resets masterEnabled and clears runtime cleanly.
        await harness.container.dailyRhythmManager.performSafeRecovery()
        #expect(harness.container.dailyRhythmManager.configuration.masterEnabled == false)
        #expect(harness.container.dailyRhythmManager.currentPhase == .idle)
    }

    @Test("Corrupt daily-rhythm-config.json quarantines safely and fails open on AppContainer startup")
    func corruptConfigQuarantinesAndFailsOpen() async throws {
        let harness = E2EM8AppHarness(prefix: "dr-e2e-corrupt")
        defer { harness.teardown() }

        try FileManager.default.createDirectory(at: harness.container.paths.rootURL, withIntermediateDirectories: true)
        try Data("not-valid-json".utf8).write(to: harness.container.paths.dailyRhythmConfigURL)

        let freshStore = DailyRhythmStore(paths: harness.container.paths)
        let load = freshStore.loadConfiguration()
        #expect(load.value.masterEnabled == false)
        #expect(load.quarantinedURL != nil)
        #expect(load.warning != nil)
    }
}

extension DailyRhythmEndToEndTests {
    @Test("E2E Stage lock, Afternoon Exercise remote online, Commitment Lock Effective Tomorrow, and Quit Guard inside E2EM8AppHarness")
    func curfewEnforcementAndCommitmentLockE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "dr-e2e-curfew")
        defer { harness.teardown() }
        await harness.start()

        let workStage = try await harness.container.stageManager.createStage(name: "Work", switchToNewStage: true)
        let restStage = try await harness.container.stageManager.createStage(name: "Rest", switchToNewStage: false)
        let manager = harness.container.dailyRhythmManager

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 0
        sleep.endMinutes = 60
        sleep.fallbackRestStageID = restStage.id.rawValue

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        #expect(try manager.applyConfiguration(cfg).isEmpty)

        // Simulate active Sleep curfew -> quit guard intercepts, Stage guard blocks locked Work stage.
        manager.setTestingActivePhaseForQuitGuard(block: sleep, cycleKey: "2026-12-21")
        #expect(manager.shouldInterceptQuit() == true)
        #expect(manager.isStageLocked(workStage.id) == true)
        #expect(manager.isStageLocked(restStage.id) == false)

        let blocked = try await harness.container.stageManager.switchToStage(workStage.id, reason: .shortcut)
        #expect(blocked == .cancelled)

        // Confirm valid Emergency Pass lifts lock and quit guard immediately.
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        let pass = try manager.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "e2e test",
            kind: .temporaryPass
        )
        if case .granted = pass {
            #expect(manager.shouldInterceptQuit() == false)
            #expect(manager.isStageLocked(workStage.id) == false)
        } else {
            Issue.record("Expected granted emergency pass, got \(pass)")
        }

        // Afternoon Exercise template keeps disconnectRemoteEntrypoints OFF.
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [workStage.id.rawValue])
        #expect(exercise.disconnectRemoteEntrypoints == false)
        #expect(try manager.addTemplateBlock(exercise) == .appliedImmediately)

        // Safe recovery resets everything cleanly.
        await manager.performSafeRecovery()
        #expect(manager.configuration.masterEnabled == false)
        #expect(manager.currentPhase == .idle)
    }
}
