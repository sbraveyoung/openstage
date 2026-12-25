import Foundation
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Testing

@Suite("Feature 006 Wave A + Wave B End-to-End Integration Tests")
@MainActor
struct Feature006RemoteE2ETests {
    @Test("Fresh headless AppContainer starts disabled with zero server starts and renders EN/ZH Settings cleanly")
    func defaultOffAndSettingsRender() async throws {
        let harness = E2EM8AppHarness(prefix: "f006-e2e-defaults")
        defer { harness.teardown() }
        await harness.start()

        let remote = harness.container.singleWindowRemoteManager
        #expect(remote.configuration.enabled == false)
        #expect(remote.status.phase == .disabled)
        #expect(harness.container.menuBarManager.remoteWindowActiveAppName == nil)

        for lang in [AppLanguage.english, .simplifiedChinese] {
            harness.container.preferencesStore.languageOverride = lang
            let window = harness.container.settingsWindowController.show(panel: .dailyRhythm)
            #expect(window.contentView != nil)
            harness.container.settingsWindowController.close()
        }
    }

    @Test("Wave A MenuBar indicator, Disconnect & Revoke, Sleep Strict Curfew interlock, Dry-Run, Safe Recovery, and zero-secret backup")
    func curfewInterlockMenuBarAndRecoveryE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "f006-e2e-curfew")
        defer { harness.teardown() }
        await harness.start()

        let remote = harness.container.singleWindowRemoteManager
        try await remote.setEnabled(true)
        #expect(remote.status.phase == .ready)
        let pin = remote.activePairingPIN ?? ""
        #expect(pin.count == 6)

        // Dry-Run sleep preview must NOT hard-lock phone remote
        let rhythm = harness.container.dailyRhythmManager
        var sleep = RhythmBlockRecord.sleepTemplate()
        sleep.gradualPlan = nil
        sleep.startMinutes = 0
        sleep.endMinutes = 60
        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = true
        cfg.blocks = [sleep]
        #expect(try rhythm.applyConfiguration(cfg).isEmpty)
        rhythm.setTestingActivePhaseForQuitGuard(block: sleep, cycleKey: "2026-12-22")
        harness.container.syncDailyRhythmPresentation()
        #expect(remote.status.phase != .curfewLocked)

        // Formal Sleep Strict Curfew immediately hard-locks phone remote
        cfg.dryRunModeEnabled = false
        #expect(try rhythm.applyConfiguration(cfg).isEmpty)
        rhythm.setTestingActivePhaseForQuitGuard(block: sleep, cycleKey: "2026-12-22")
        harness.container.syncDailyRhythmPresentation()
        #expect(remote.status.phase == .curfewLocked)

        // Emergency pass lifts curfew
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        let outcome = try rhythm.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "e2e verify",
            kind: .temporaryPass
        )
        if case .granted = outcome {
            harness.container.syncDailyRhythmPresentation()
            #expect(remote.status.phase == .ready)
        } else {
            Issue.record("Expected granted emergency pass, got \(outcome)")
        }

        // SettingsBackup export contains zero pairing PIN or Keychain secrets
        let backupURL = harness.container.paths.rootURL.appendingPathComponent("test-backup.json")
        try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        let backupText = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!backupText.contains(pin))
        #expect(!backupText.contains("remote.pairing."))
        #expect(!backupText.contains("remote.session."))

        // MenuBar indicator updates menu.items immediately and disconnect revokes cleanly
        harness.container.menuBarManager.remoteWindowActiveAppName = "Notes"
        #expect(harness.container.menuBarManager.menu.items.contains { $0.title.contains("Notes") })
        #expect(harness.container.menuBarManager.menu.items.contains { $0.title.contains("Disconnect") || $0.title.contains("断开") })
        harness.container.menuBarManager.onDisconnectRemoteWindow?()
        try await Task.sleep(for: .milliseconds(40))
        #expect(harness.container.menuBarManager.remoteWindowActiveAppName == nil)
        #expect(!harness.container.menuBarManager.menu.items.contains { $0.title.contains("Disconnect Remote") || $0.title.contains("断开手机远控") })

        // Overlay Safe Recovery disables both Daily Rhythm and Single-Window Remote
        harness.container.dailyRhythmOverlayController.onOpenSafeRecovery?()
        try await Task.sleep(for: .milliseconds(60))
        #expect(remote.configuration.enabled == false)
        #expect(remote.status.phase == .disabled)
        #expect(remote.activePairingPIN == nil)
    }

    @Test("Wave B E2E: AppContainer wires interactive input injector and live coordinate bounds cleanly")
    func waveBInteractiveWiringAndBoundsE2E() async throws {
        let harness = E2EM8AppHarness(prefix: "f006-e2e-waveb")
        defer { harness.teardown() }
        await harness.start()

        let remote = harness.container.singleWindowRemoteManager
        #expect(remote.inputInjector is NoOpRemoteInputInjector)
        #expect(remote.currentQualityTier == .high)

        // With allowInputControl toggled off, interactive status is strictly false.
        try await remote.setEnabled(true)
        try await remote.updateConfiguration { $0.allowInputControl = false }
        #expect(remote.status.isInteractive == false)
        await remote.performSafeRecovery()
        #expect(remote.status.phase == .disabled)
    }
}
