@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private final class Batch3CountingExposureSampler: DesktopExposureSampling, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)

    var sampleCount: Int {
        lock.withLock { $0 }
    }

    func sampleExposureState() -> DesktopExposureState {
        lock.withLock { $0 += 1 }
        return .none
    }
}

@Suite("Batch 3 Power, Micro-Optimizations, Reduce Motion & SPI Layering", .serialized)
@MainActor
struct Batch3PowerAccessibilityAndSPITests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStage-\(prefix)-\(String(UUID().uuidString.prefix(8)))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("P2.1a: WorkspaceLayoutPersistence and WorkspaceContinuityCoordinator skip identical periodic disk writes and flush when dirty")
    func idleDirtyCheckSkipsUnchangedPeriodicWrites() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 701, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(7011), pid: 701, title: "Docs", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 701)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let baselineLayoutWrites = harness.container.workspaceLayoutDiskWriteCount
        let baselineCheckpointWrites = harness.container.continuityCoordinator.checkpointDiskWriteCount

        // First periodic save establishes digest on disk; immediate repeat with identical state does 0 writes.
        #expect(harness.container.saveWorkspaceLayoutNow(reason: .periodic) == true)
        let afterFirstLayout = harness.container.workspaceLayoutDiskWriteCount
        let afterFirstCheckpoint = harness.container.continuityCoordinator.checkpointDiskWriteCount

        #expect(harness.container.saveWorkspaceLayoutNow(reason: .periodic) == true)
        _ = try harness.container.continuityCoordinator.captureCheckpoint(reason: .periodic)
        #expect(harness.container.workspaceLayoutDiskWriteCount == afterFirstLayout)
        #expect(harness.container.continuityCoordinator.checkpointDiskWriteCount == afterFirstCheckpoint)

        // Mutating live window frame + switching/updating stage state triggers a new layout + checkpoint write even in .periodic mode.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(7011), pid: 701, title: "Docs Updated", frame: CGRect(x: 120, y: 120, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: 701)
        _ = await harness.container.windowTracker.refreshAll()
        #expect(harness.container.saveWorkspaceLayoutNow(reason: .periodic) == true)
        #expect(harness.container.workspaceLayoutDiskWriteCount == afterFirstLayout + 1)
        #expect(harness.container.continuityCoordinator.checkpointDiskWriteCount == afterFirstCheckpoint + 1)
        #expect(afterFirstLayout >= baselineLayoutWrites)
        #expect(afterFirstCheckpoint >= baselineCheckpointWrites)

        // Manual save writes reliably when requested.
        #expect(harness.container.saveWorkspaceLayoutNow(reason: .manual) == true)
        #expect(harness.container.workspaceLayoutDiskWriteCount == afterFirstLayout + 2)
    }

    @Test("P2.1b: PermissionsManager suspends idle polling when healthy, resumes on revocation, and DesktopExposure/Badge monitors pause during sleep")
    func idleMonitorsSuspendWhenHealthyOrAsleep() async throws {
        let checker = FakeTCCChecker(
            accessibilityTrusted: true,
            screenRecordingGranted: true,
            automationStatus: .granted
        )
        let permissions = PermissionsManager(
            checker: checker,
            fastPollingInterval: .milliseconds(20),
            normalPollingInterval: .milliseconds(40),
            observeSystemNotifications: false,
            pausePollingWhenHealthy: true
        )
        defer { permissions.stopMonitoring() }

        permissions.startMonitoring()
        #expect(permissions.isIdlePollingSuspended == true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(permissions.monitoringTickCount == 0)

        // Revoking Accessibility resumes hot-recovery polling.
        checker.setAccessibilityTrusted(false)
        _ = await permissions.refreshAll(includeAutomation: false)
        #expect(permissions.accessibilityLostDuringSession == true)
        #expect(permissions.isIdlePollingSuspended == false)
        try await Task.sleep(for: .milliseconds(55))
        #expect(permissions.monitoringTickCount >= 1)

        // Re-granting Accessibility returns to recovered state and suspends polling again.
        checker.setAccessibilityTrusted(true)
        _ = await permissions.refreshAll(includeAutomation: false)
        #expect(permissions.isIdlePollingSuspended == true)
        let settledTickCount = permissions.monitoringTickCount
        try await Task.sleep(for: .milliseconds(60))
        #expect(permissions.monitoringTickCount == settledTickCount)

        // DesktopExposureMonitor skips sampling while paused for sleep.
        let sampler = Batch3CountingExposureSampler()
        let exposureMonitor = DesktopExposureMonitor(sampler: sampler)
        defer { exposureMonitor.stopMonitoring() }
        exposureMonitor.setPausedForSleep(true)
        #expect(exposureMonitor.isPausedForSleep == true)
        _ = exposureMonitor.evaluateNow()
        #expect(sampler.sampleCount == 0)
        exposureMonitor.setPausedForSleep(false)
        _ = exposureMonitor.evaluateNow()
        #expect(sampler.sampleCount >= 1)

        // AppNotificationBadgeMonitor pauses during sleep and refreshes on wake.
        let badgeProvider = FakeAppNotificationBadgeProvider(initialBadges: ["com.apple.mail": "3"])
        let badgeMonitor = AppNotificationBadgeMonitor(
            provider: badgeProvider,
            pollInterval: .milliseconds(200),
            observeSleepNotifications: false
        )
        defer { badgeMonitor.stop() }
        badgeMonitor.pauseForSleep()
        #expect(badgeMonitor.isPausedForSleep == true)
        badgeMonitor.resumeAfterWake()
        #expect(badgeMonitor.isPausedForSleep == false)
        _ = await badgeMonitor.refreshNowAsync()
        #expect(badgeMonitor.badgeLabel(forBundleIdentifier: "com.apple.mail") == "3")
    }

    @Test("P2.1c: WindowTracker O(1) lookup index, WindowBehaviorRules compiled regex cache, and RollingDiagnosticFileLogger FileHandle reuse/reopen")
    func microOptimizationsIndexRegexAndLogger() async throws {
        // 1. WindowTracker O(1) lookup updates & prunes
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let w1 = WindowID(7101)
        let w2 = WindowID(7102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 711, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 710, title: "Initial One", frame: CGRect(x: 0, y: 0, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: 710)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 711, title: "Initial Two", frame: CGRect(x: 50, y: 50, width: 600, height: 400))
        ], for: 711)
        await harness.container.start()
        _ = await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.window(for: w1)?.title == "Initial One")
        #expect(harness.container.windowTracker.window(for: w2)?.title == "Initial Two")

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 710, title: "Updated One", frame: CGRect(x: 10, y: 10, width: 620, height: 420), isMain: true, isFocused: true)
        ], for: 710)
        harness.axClient.setWindows([], for: 711)
        _ = await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.window(for: w1)?.title == "Updated One")
        #expect(harness.container.windowTracker.window(for: w2) == nil)

        // 2. WindowBehaviorRules compiled regex & invalid regex safety
        let validRegexRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.Safari",
            titleMatchKind: .regex,
            titlePattern: "^Downloads.*$",
            behavior: .keepFloating
        )
        let invalidRegexRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.TextEdit",
            titleMatchKind: .regex,
            titlePattern: "[unclosed",
            behavior: .keepFloating
        )
        let rules = WindowBehaviorRules(
            rulesRecord: AppRoutingRulesRecord(windowBehaviorRules: [validRegexRule, invalidRegexRule])
        )
        let safariDownloads = WindowLayoutCandidate(
            windowID: w1,
            pid: 710,
            bundleIdentifier: "com.apple.Safari",
            title: "Downloads - Archive"
        )
        #expect(rules.evaluate(safariDownloads, stageMode: .tabbedLayout).disposition == .float)
        #expect(rules.evaluate(safariDownloads, stageMode: .tabbedLayout).disposition == .float)
        let textEditCandidate = WindowLayoutCandidate(
            windowID: WindowID(7199),
            pid: 719,
            bundleIdentifier: "com.apple.TextEdit",
            title: "[unclosed"
        )
        #expect(rules.evaluate(textEditCandidate, stageMode: .tabbedLayout).disposition == .tile)

        // 3. RollingDiagnosticFileLogger redacts, reuses handle across rotation, and recovers if active file is deleted
        let logDir = try makeTempDir("b3-log")
        defer { try? FileManager.default.removeItem(at: logDir) }
        let fileLogger = RollingDiagnosticFileLogger(
            directoryURL: logDir,
            fileName: "OpenStage.log",
            maxTotalBytes: 1024
        )
        let logger = OpenStageLogger(subsystem: "com.openstage.macos", category: "test", fileLogger: fileLogger)
        logger.info("Header token: Bearer secret-token-123")
        fileLogger.flush()
        let firstText = try String(contentsOf: fileLogger.activeFileURL, encoding: .utf8)
        #expect(firstText.contains("Bearer [REDACTED]"))
        #expect(!firstText.contains("secret-token-123"))

        // Delete active log file underneath cached FileHandle -> next log cleanly reopens new inode.
        try FileManager.default.removeItem(at: fileLogger.activeFileURL)
        logger.warning("Recovered line after unlink with x-api-key=sk-1234567890abcdef")
        fileLogger.flush()
        let recoveredText = try String(contentsOf: fileLogger.activeFileURL, encoding: .utf8)
        #expect(recoveredText.contains("Recovered line after unlink"))
        #expect(!recoveredText.contains("sk-1234567890abcdef"))

        // Trigger rotation across maxActiveBytes (512 bytes)
        let payload = String(repeating: "A", count: 180)
        for idx in 0..<5 {
            logger.notice("entry-\(idx) \(payload)")
        }
        fileLogger.flush()
        #expect(FileManager.default.fileExists(atPath: fileLogger.rotatedFileURL.path))
    }

    @Test("P2.2a/P2.3: Reduce Motion bypasses TileAnimator springs and dlopen stays strictly inside Sources/OpenStage/System")
    func reduceMotionAndSPILayering() throws {
        OpenStageMotionPreferences.setOverrideForTesting(true)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(mailbox: mailbox, enableDisplayLink: false)
        let wid = WindowID(7201)
        let target = CGRect(x: 200, y: 120, width: 640, height: 480)
        let accepted = animator.setTargets(
            [wid: target],
            currentFrames: [wid: CGRect(x: 0, y: 0, width: 400, height: 300)],
            animated: true
        )
        #expect(accepted == true)
        #expect(animator.isAnimating == false)
        #expect(animator.isDisplayLinkRunning == false)
        let batch = try #require(mailbox.pendingBatchSnapshot())
        #expect(batch.mutations.count == 1)
        #expect(batch.mutations[0].windowID == wid)
        #expect(batch.mutations[0].frame == target)
        #expect(batch.mutations[0].animated == false)

        // Verify zero dlopen( outside Sources/OpenStage/System/
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for layer in ["App", "Core", "Layout", "Persistence", "UI"] {
            let layerDir = repoRoot.appendingPathComponent("Sources/OpenStage/\(layer)", isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: layerDir, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                #expect(!source.contains("dlopen("), "Unexpected dlopen( outside System layer in \(fileURL.path)")
            }
        }
    }

    @Test("P2.2b/P2.4/P3: URLSchemeRouter aliases, Info.plist release metadata, and VoiceOver accessibilityLabel coverage")
    func urlAliasesInfoPlistAndAccessibilityLabels() throws {
        let router = URLSchemeRouter()
        // Canonical new aliases
        #expect(try router.parse(URL(string: "openstage://snapdeck/show")!) == .showSnapWheel)
        #expect(try router.parse(URL(string: "openstage://stagestrip/toggle")!) == .toggleStagesBar)
        #expect(try router.parse(URL(string: "openstage://tilegrid/retile")!) == .tileAction(.retile))
        #expect(try router.parse(URL(string: "openstage://layout/mode?mode=tabstack")!) == .setLayoutMode(.tabbedLayout))
        #expect(try router.parse(URL(string: "openstage://layout/mode?mode=tilegrid")!) == .setLayoutMode(.bentoBox))
        #expect(try router.parse(URL(string: "openstage://settings/snapdeck")!) == .openSettings(panel: .snapWheel))
        #expect(try router.parse(URL(string: "openstage://settings/tabstack")!) == .openSettings(panel: .bentoBox))
        #expect(try router.parse(URL(string: "openstage://settings/tilegrid")!) == .openSettings(panel: .tiling))
        #expect(try router.parse(URL(string: "openstage://settings/stagestrip")!) == .openSettings(panel: .stages))

        // Backward-compatible legacy aliases
        #expect(try router.parse(URL(string: "openstage://snapwheel/show")!) == .showSnapWheel)
        #expect(try router.parse(URL(string: "openstage://stagesbar/toggle")!) == .toggleStagesBar)
        #expect(try router.parse(URL(string: "openstage://layout/mode?mode=bento")!) == .setLayoutMode(.bentoBox))
        #expect(try router.parse(URL(string: "openstage://layout/mode?mode=tabbed")!) == .setLayoutMode(.tabbedLayout))

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // Info.plist release keys & StageStrip wording
        let infoURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let infoData = try Data(contentsOf: infoURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        )
        let copyright = try #require(plist["NSHumanReadableCopyright"] as? String)
        #expect(!copyright.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect((plist["LSApplicationCategoryType"] as? String) == "public.app-category.productivity")
        let screenCaptureDesc = try #require(plist["NSScreenCaptureUsageDescription"] as? String)
        #expect(screenCaptureDesc.contains("StageStrip"))
        #expect(!screenCaptureDesc.contains("Stages Bar"))

        // VoiceOver accessibilityLabel coverage in CompactHoverTooltip & UI icon controls
        let tooltipSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/OpenStage/UI/Shared/CompactHoverTooltip.swift"),
            encoding: .utf8
        )
        #expect(tooltipSource.contains(".accessibilityLabel("))

        let uiDir = repoRoot.appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: uiDir, includingPropertiesForKeys: nil)
        var labeledFiles = 0
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let src = try String(contentsOf: fileURL, encoding: .utf8)
            if src.contains(".accessibilityLabel(") {
                labeledFiles += 1
            }
        }
        #expect(labeledFiles >= 4)
    }
}
