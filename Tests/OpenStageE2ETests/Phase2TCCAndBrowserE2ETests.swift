@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import AppKit
import Foundation
import os
import Testing

@Suite("Phase 2 TCC Permission Reliability & Browser Automation E2E Tests (Feature #6)", .serialized)
@MainActor
struct Phase2TCCAndBrowserE2ETests {

    // MARK: - Tier 1: Functional (P2-F06-01..02)

    @Test("T1-F06-01 (P2-F06-01): LiveTCCPermissionChecker probes com.microsoft.edgemac with zero edgemdc typo in Sources")
    func edgeBundleIdentifierFixAndSourceAudit() throws {
        #expect(LiveTCCPermissionChecker.candidateBrowserBundleIDs.contains("com.microsoft.edgemac"))
        #expect(!LiveTCCPermissionChecker.candidateBrowserBundleIDs.contains("com.microsoft.edgemdc"))
        #expect(SupportedBrowser.edge.primaryBundleID == "com.microsoft.edgemac")
        #expect(SupportedBrowser.edge.recognizedBundleIDs.contains("com.microsoft.edgemac"))

        let permissionsDir = E2EM8AppHarness.repositoryRootURL()
            .appendingPathComponent("Sources/OpenStage/System/Permissions", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: permissionsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for fileURL in files {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!source.contains("com.microsoft.edgemdc"), "Found typo com.microsoft.edgemdc in \(fileURL.lastPathComponent)")
        }
    }

    @Test("T1-F06-02 (P2-F06-02): PermissionsManager coalesces triple didBecomeActiveNotification bursts into a single TCC probe")
    func didBecomeActiveNotificationTripleBurstCoalescing() async {
        let checker = E2EBurstCoalescingTCCChecker()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            now: { baseDate },
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        manager.startMonitoring()
        defer { manager.stopMonitoring() }

        // Post 3 rapid didBecomeActiveNotification bursts while the first checkAutomation call is in flight.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        await checker.waitUntilAutomationCallCount(1)
        #expect(checker.automationCallCount == 1)

        // Concurrent refreshAll(includeAutomation: true) during the active burst also shares the in-flight task.
        let refreshTask = Task { @MainActor in
            await manager.refreshAll(includeAutomation: true)
        }
        await Task.yield()
        #expect(checker.automationCallCount == 1)

        checker.resumeAll(with: .granted)
        let snapshot = await refreshTask.value
        #expect(snapshot.automation == .granted)
        #expect(manager.snapshot.automation == .granted)
        #expect(checker.automationCallCount == 1)
    }

    // MARK: - Tier 2: Boundary & Negative Paths

    @Test("T2-F06-01: PermissionsManager debounces rapid repeat activation within 0.35s and allows refresh after window expires")
    func didBecomeActiveBurstWindowBoundaryAndExpiry() async {
        let checker = E2EBurstCoalescingTCCChecker()
        let clockBox = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_750_000_100))
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            now: { clockBox.withLock { $0 } },
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        manager.startMonitoring()
        defer { manager.stopMonitoring() }

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(1)
        checker.resumeAll(with: .granted)
        await Task.yield()
        #expect(checker.automationCallCount == 1)

        // Still inside 0.35s window (+0.20s) -> cached result reused, zero new automation probe.
        clockBox.withLock { $0 = $0.addingTimeInterval(0.20) }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        let cachedSnap = await manager.refreshAll(includeAutomation: true)
        #expect(cachedSnap.automation == .granted)
        #expect(checker.automationCallCount == 1)

        // Past 0.35s window (+0.50s total) -> new activation triggers fresh automation check.
        clockBox.withLock { $0 = $0.addingTimeInterval(0.30) }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(2)
        checker.resumeAll(with: .denied)
        let refreshedSnap = await manager.refreshAll(includeAutomation: true)
        #expect(refreshedSnap.automation == .denied)
        #expect(checker.automationCallCount == 2)
    }

    @Test("T2-F06-02: stopMonitoring cancels in-flight didBecomeActive refresh and stops further notification triggers")
    func stopMonitoringCancelsInFlightAndIgnoresLaterNotifications() async {
        let checker = E2EBurstCoalescingTCCChecker()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        manager.startMonitoring()

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(1)
        #expect(checker.automationCallCount == 1)

        manager.stopMonitoring()
        checker.resumeAll(with: .granted)
        await Task.yield()

        // Subsequent notifications after stopMonitoring must not increment automation checks.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        #expect(checker.automationCallCount == 1)
    }
}
