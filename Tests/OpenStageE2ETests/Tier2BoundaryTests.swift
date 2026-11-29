@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import Testing

private struct BoundaryVersionedRecord: SchemaVersioned, Equatable {
    static let currentSchemaVersion = 2
    let schemaVersion: Int
    let label: String
}

@Suite("Tier 2 Boundary & Negative Tests (M0 Scope)")
struct Tier2BoundaryTests {

    // MARK: - F02: App Lifecycle, Single-Instance, LaunchAtLogin, Logging & Glass UI

    @Test("T2-F02-01: SingleInstanceCoordinator recovers stale distributed lock with dead/missing listener")
    func staleLockRecovery() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0201")
        defer { workspace.cleanup() }

        // Simulate a crashed prior instance that left the NSDistributedLock directory behind without a live socket.
        try FileManager.default.createDirectory(at: workspace.paths.singleInstanceLockURL, withIntermediateDirectories: true)

        let lock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let socketURL = workspace.resolvedSingleInstanceSocketURL()
        let transport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        let coordinator = SingleInstanceCoordinator(
            lock: lock,
            transport: transport,
            maxPingRetries: 1,
            pingRetryPause: {}
        )
        defer { coordinator.release() }

        let result = try coordinator.acquireOrForward()
        #expect(result == .primary)
    }

    @Test("T2-F02-02: LaunchAtLoginManager propagates service error and preserves prior state")
    @MainActor
    func launchAtLoginErrorPreservesState() {
        let service = FakeLaunchAtLoginService(initialStatus: .notRegistered)
        let expectedError = NSError(domain: "com.openstage.e2e", code: 403, userInfo: [NSLocalizedDescriptionKey: "Registration denied"])
        service.setRegisterError(expectedError)

        let manager = LaunchAtLoginManager(service: service)
        #expect(manager.isEnabled == false)

        #expect(throws: NSError.self) {
            try manager.setEnabled(true)
        }
        #expect(manager.isEnabled == false)
        #expect(manager.status == .notRegistered)

        // Verify unregister failure preserves enabled state too.
        service.setRegisterError(nil)
        service.setStatus(.enabled)
        _ = manager.refresh()
        #expect(manager.isEnabled == true)

        service.setUnregisterError(expectedError)
        #expect(throws: NSError.self) {
            try manager.setEnabled(false)
        }
        #expect(manager.isEnabled == true)
        #expect(manager.status == .enabled)
    }

    @Test("T2-F02-03: SystemGlassView handles zero and negative cornerRadius without crashing")
    @MainActor
    func systemGlassViewCornerRadiusBoundaries() {
        for fallback in [false, true] {
            let zeroView = SystemGlassView(
                frame: NSRect(x: 0, y: 0, width: 100, height: 100),
                cornerRadius: 0,
                forceVisualEffectFallback: fallback
            )
            #expect(zeroView.cornerRadius == 0)

            let negativeView = SystemGlassView(
                frame: NSRect(x: 0, y: 0, width: 100, height: 100),
                cornerRadius: -10,
                forceVisualEffectFallback: fallback
            )
            #expect(negativeView.cornerRadius == -10)
            negativeView.cornerRadius = 8
            #expect(negativeView.cornerRadius == 8)
        }
    }

    @Test("T2-F02-04: CustomSymbolLoader handles missing asset gracefully and supports SF Symbol fallback")
    func customSymbolLoaderMissingAsset() {
        let workspace = E2ETempWorkspace(prefix: "t2f0204")
        defer { workspace.cleanup() }

        let loader = CustomSymbolLoader(bundle: .main, searchDirectories: [workspace.rootURL])
        #expect(loader.resolveSVGURL(named: "nonexistent_symbol_xyz") == nil)
        #expect(loader.loadSymbol(named: "nonexistent_symbol_xyz") == nil)

        let fallback = loader.loadSymbol(
            named: "nonexistent_symbol_xyz",
            fallbackSystemSymbol: "rectangle.split.2x1"
        )
        #expect(fallback != nil)
    }

    @Test("T2-F02-05: URLSchemeRouter rejects unsupported scheme, empty host, and unknown host cleanly")
    @MainActor
    func urlSchemeRouterRejections() throws {
        let router = URLSchemeRouter()
        let handler = FakeURLRouteHandler()

        let wrongSchemeURL = try #require(URL(string: "https://example.com/settings"))
        #expect(throws: URLRouteError.unsupportedScheme("https")) {
            try router.route(wrongSchemeURL, using: handler)
        }

        let emptyHostURL = try #require(URL(string: "openstage://"))
        #expect(throws: URLRouteError.unknownHost("")) {
            try router.route(emptyHostURL, using: handler)
        }

        let unknownHostURL = try #require(URL(string: "openstage://nonexistent"))
        #expect(throws: URLRouteError.unknownHost("nonexistent")) {
            try router.route(unknownHostURL, using: handler)
        }

        #expect(handler.handledRoutes.isEmpty)
    }

    // MARK: - F03: TCC Permissions State Machine & AX Loss Hot-Recovery

    @Test("T2-F03-01: PermissionsManager handles all TCC permissions denied without prompt loops")
    @MainActor
    func allPermissionsDeniedNoPromptLoop() async {
        let checker = FakeTCCChecker(axGranted: false, screenRecordingGranted: false, automationStatus: .denied)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        _ = await manager.refreshAll()
        _ = await manager.refreshAll()

        #expect(manager.snapshot.accessibility == .notDetermined)
        #expect(manager.snapshot.screenRecording == .notDetermined)
        #expect(manager.snapshot.automation == .denied)
        #expect(manager.snapshot.isAllRequiredGranted == false)
        #expect(manager.accessibilityRecoveryState == .awaitingInitialGrant)
        #expect(checker.state.axPromptCount == 0)
    }

    @Test("T2-F03-02: PermissionsManager converges deterministically under rapid AX flapping")
    @MainActor
    func rapidAccessibilityFlapping() {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        for granted in [true, false, true, false] {
            checker.setAXGranted(granted)
            _ = manager.refreshSyncAccessibilityAndScreenRecording()
        }

        #expect(manager.snapshot.accessibility == .denied)
        if case .lostAwaitingRecovery = manager.accessibilityRecoveryState {
            // Expected state
        } else {
            Issue.record("Expected .lostAwaitingRecovery after ending flap sequence with AX=false, got \(manager.accessibilityRecoveryState)")
        }
        #expect(manager.currentPollingInterval == manager.fastPollingInterval)
    }

    @Test("T2-F03-03: PermissionsManager handles concurrent refreshAll calls without races")
    @MainActor
    func concurrentRefreshAllConvergence() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        await withTaskGroup(of: TCCPermissionSnapshot.self) { group in
            for idx in 0..<10 {
                group.addTask {
                    if idx == 5 {
                        checker.setAXGranted(false)
                    }
                    return await manager.refreshAll()
                }
            }
            for await _ in group {}
        }

        checker.setAXGranted(true)
        let finalSnapshot = await manager.refreshAll()
        #expect(finalSnapshot.accessibility == .granted)
        #expect(manager.snapshot == finalSnapshot)
    }

    @Test("T2-F03-04: Background refresh never triggers AX prompts; explicit prompt passes prompt=true")
    @MainActor
    func promptBehaviorWhenAlreadyGranted() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        _ = await manager.refreshAll()
        _ = manager.refreshSyncAccessibilityAndScreenRecording()
        #expect(checker.state.axPromptCount == 0)

        let granted = manager.requestAccessibilityPrompt()
        #expect(granted == true)
        #expect(checker.state.axPromptCount == 1)
    }

    @Test("T2-F03-05: Automation OSStatus error codes map cleanly without hanging")
    @MainActor
    func automationOSStatusMappingAndChecks() async {
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(noErr) == .granted)
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(-1743)) == .denied) // errAEEventNotPermitted
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(-1744)) == .notDetermined) // errAEEventWouldRequireUserConsent
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(-600)) == .targetNotRunning) // procNotFound

        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .denied)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        let status = await manager.requestAutomation(bundleIdentifier: "com.apple.Terminal")
        #expect(status == .denied)
        #expect(manager.snapshot.automation == .denied)
        #expect(checker.state.checkedAutomationBundleIDs == ["com.apple.Terminal"])
    }

    // MARK: - F04: Atomic Persistence, Schema Versioning, Quarantine & Keychain

    @Test("T2-F04-01: DurableFile quarantines corrupt JSON to .corrupt and clears target path")
    func corruptJSONQuarantine() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0401")
        defer { workspace.cleanup() }

        let targetURL = workspace.paths.stageStoreJournalURL
        let corruptPayload = Data("{corrupt_json".utf8)
        try workspace.writeRawData(corruptPayload, to: targetURL)

        let loaded = try workspace.durableFile.readOrQuarantineCorrupt(BoundaryVersionedRecord.self, from: targetURL)
        #expect(loaded == nil)
        #expect(FileManager.default.fileExists(atPath: targetURL.path) == false)

        let quarantined = try workspace.corruptFiles(
            in: targetURL.deletingLastPathComponent(),
            matchingFileNamePrefix: targetURL.lastPathComponent
        )
        #expect(quarantined.count == 1)
        let quarantinedData = try workspace.readRawData(at: quarantined[0])
        #expect(quarantinedData == corruptPayload)
    }

    @Test("T2-F04-02: DurableFile quarantines empty 0-byte file as corrupt")
    func emptyFileQuarantine() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0402")
        defer { workspace.cleanup() }

        let targetURL = workspace.paths.windowStashJournalURL
        try workspace.writeRawData(Data(), to: targetURL)

        let outcome = try workspace.durableFile.readOrQuarantineCorruptWithOutcome(
            BoundaryVersionedRecord.self,
            from: targetURL
        )

        switch outcome {
        case let .quarantined(quarantineURL, _):
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(FileManager.default.fileExists(atPath: targetURL.path) == false)
            #expect(try workspace.readRawData(at: quarantineURL).isEmpty)
        case .loaded, .missing:
            Issue.record("Expected .quarantined for 0-byte file")
        }
    }

    @Test("T2-F04-03: DurableFile throws SchemaError on future/unmigrated schemaVersion without data corruption")
    func unsupportedAndLegacySchemaVersions() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0403")
        defer { workspace.cleanup() }

        let futureURL = workspace.paths.workspaceCheckpointURL
        let futureJSON = Data(#"{"schemaVersion":9999,"label":"future"}"#.utf8)
        try workspace.writeRawData(futureJSON, to: futureURL)

        #expect(throws: SchemaError.unsupportedFutureVersion(found: 9999, maxSupported: BoundaryVersionedRecord.currentSchemaVersion)) {
            _ = try workspace.durableFile.readVersionedOrQuarantine(BoundaryVersionedRecord.self, from: futureURL)
        }
        #expect(FileManager.default.fileExists(atPath: futureURL.path))
        #expect(try workspace.corruptFiles(in: futureURL.deletingLastPathComponent()).isEmpty)

        let legacyURL = workspace.paths.appRoutingRulesURL
        let legacyJSON = Data(#"{"schemaVersion":0,"label":"legacy"}"#.utf8)
        try workspace.writeRawData(legacyJSON, to: legacyURL)

        #expect(throws: SchemaError.legacyVersionRequiresMigration(found: 0, current: BoundaryVersionedRecord.currentSchemaVersion)) {
            _ = try workspace.durableFile.readVersionedOrQuarantine(BoundaryVersionedRecord.self, from: legacyURL)
        }
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    @Test("T2-F04-04: DurableFile returns nil without error or quarantine for missing file")
    func missingFileRead() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0404")
        defer { workspace.cleanup() }

        let missingURL = workspace.paths.savedSetupURL(id: UUID())
        let loaded = try workspace.durableFile.readOrQuarantineCorrupt(BoundaryVersionedRecord.self, from: missingURL)
        #expect(loaded == nil)
        #expect(try workspace.corruptFiles(in: missingURL.deletingLastPathComponent()).isEmpty)
    }

    @Test("T2-F04-05: DurableFile write failure in read-only directory preserves existing v1 file intact")
    func atomicWriteFailurePreservesV1() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0405")
        defer { workspace.cleanup() }

        let protectedDir = workspace.rootURL.appendingPathComponent("protected", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedDir, withIntermediateDirectories: true)
        let targetURL = protectedDir.appendingPathComponent("record.json", isDirectory: false)

        let v1 = BoundaryVersionedRecord(schemaVersion: 2, label: "v1-intact")
        let v2 = BoundaryVersionedRecord(schemaVersion: 2, label: "v2-should-fail")
        try workspace.durableFile.writeAtomically(v1, to: targetURL)

        try workspace.makeDirectoryReadOnly(protectedDir)
        defer { workspace.restoreWritablePermissions(under: protectedDir) }

        #expect(throws: DurableFileError.self) {
            try workspace.durableFile.writeAtomically(v2, to: targetURL)
        }

        workspace.restoreWritablePermissions(under: protectedDir)
        let readBack = try workspace.durableFile.readVersionedOrQuarantine(BoundaryVersionedRecord.self, from: targetURL)
        #expect(readBack == v1)
    }

    // MARK: - F20 (M0 Subset): AppContainer URL Rejection Resilience

    @Test("T2-F20-04: AppContainer rejects malformed openstage:// URL safely and stays responsive")
    @MainActor
    func appContainerMalformedURLResilience() async {
        let runner = E2ERunnerApp()
        defer { runner.shutdown() }

        await runner.start()
        let rejected = runner.handleIncomingURL("openstage://invalid/action?bad=%ZZ")
        #expect(rejected == false)
        #expect(runner.container.lastHandledRoute == nil)
        #expect(runner.container.isStarted == true)

        // Confirm subsequent valid route still works cleanly.
        let accepted = runner.handleIncomingURL("openstage://onboarding")
        #expect(accepted == true)
        #expect(runner.container.lastHandledRoute == .openOnboarding)
    }
}
