import Foundation
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

@Suite("Feature 005 Wave 1 End-to-End Integration Tests")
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
}
