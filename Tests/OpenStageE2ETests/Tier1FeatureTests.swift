@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon.HIToolbox
import Foundation
import IOKit.graphics
import os
import SwiftUI
import Testing

private struct TestVersionedRecord: SchemaVersioned, Equatable {
    static let currentSchemaVersion = 2
    let schemaVersion: Int
    let name: String
    let count: Int
    let updatedAt: Date
}

@Suite("Tier 1 Feature Tests (M0 + Wave 1 Scope)")
struct Tier1FeatureTests {

    // MARK: - F02: App Lifecycle, Single-Instance, LaunchAtLogin, Logging & Glass UI

    @Test("T1-F02-01: SingleInstanceCoordinator acquires primary lock and forwards activation + URL from secondary")
    func singleInstancePrimaryAndSecondaryHandshake() throws {
        // 1. Deterministic SingleInstanceCoordinator handshake via boundary doubles.
        let sharedLock = FakeSingleInstanceLock()
        let sharedTransport = FakeSingleInstanceTransport(replyPID: 1001)
        let coordinatorA = SingleInstanceCoordinator(
            lock: sharedLock,
            transport: sharedTransport,
            currentPID: { 1001 }
        )
        let coordinatorB = SingleInstanceCoordinator(
            lock: sharedLock,
            transport: sharedTransport,
            currentPID: { 2002 }
        )

        defer {
            coordinatorB.release()
            coordinatorA.release()
        }

        let receivedMessages = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])

        let resultA = try coordinatorA.acquireOrForward { message in
            receivedMessages.withLock { $0.append(message) }
        }
        #expect(resultA == .primary)
        #expect(sharedLock.state.isHeld == true)
        #expect(sharedTransport.state.isListening == true)

        let forwardURL = try #require(URL(string: "openstage://settings/general"))
        let resultB = try coordinatorB.acquireOrForward(launchURL: forwardURL)
        #expect(resultB == .secondaryHandledByExistingInstance)
        #expect(sharedLock.state.breakCalls == 0)

        let messages = receivedMessages.withLock { $0 }
        #expect(messages == [.ping, .activate, .openURL(forwardURL)])

        // 2. Real DistributedSingleInstanceLock + UnixSocketSingleInstanceTransport path resolution & bind check.
        let workspace = E2ETempWorkspace(prefix: "t1f0201")
        defer { workspace.cleanup() }

        let realLock1 = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let realLock2 = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        #expect(realLock1.tryAcquire() == true)
        #expect(realLock2.tryAcquire() == false)
        realLock1.release()

        let socketURL = workspace.resolvedSingleInstanceSocketURL()
        #expect(socketURL.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes)
        let realTransport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        try realTransport.startListening { _ in SingleInstanceReply(pid: 1001) }
        defer { realTransport.stopListening() }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test("T1-F02-02: LaunchAtLoginManager toggles enabled true -> false via LaunchAtLoginServicing")
    @MainActor
    func launchAtLoginToggle() throws {
        let service = FakeLaunchAtLoginService(initialStatus: .notRegistered)
        let manager = LaunchAtLoginManager(service: service)

        #expect(manager.isEnabled == false)
        #expect(manager.status == .notRegistered)

        try manager.setEnabled(true)
        #expect(manager.isEnabled == true)
        #expect(manager.status == .enabled)
        #expect(service.snapshot.registerCalls == 1)
        #expect(service.snapshot.unregisterCalls == 0)

        try manager.setEnabled(false)
        #expect(manager.isEnabled == false)
        #expect(manager.status == .notRegistered)
        #expect(service.snapshot.registerCalls == 1)
        #expect(service.snapshot.unregisterCalls == 1)

        manager.openSystemSettings()
        #expect(service.snapshot.openSettingsCalls == 1)
    }

    @Test("T1-F02-03: OpenStageLog and Signpost emit structured logs and balanced intervals")
    func loggingAndSignpostExecution() async {
        #expect(OpenStageLog.subsystem == "com.openstage.macos")

        OpenStageLog.app.info("E2E M0 log verification")
        OpenStageLog.permissions.debug("E2E permissions logger check")
        OpenStageLog.persistence.info("E2E persistence logger check")
        OpenStageLog.ui.info("E2E UI logger check")
        let customLogger = OpenStageLog.logger(for: "e2e.test")
        customLogger.info("E2E custom category logger check")

        let token = Signpost.begin(.persistence, name: "e2e-manual-interval")
        Signpost.event(.windowDiscovery, name: "e2e-event")
        Signpost.end(token)

        let syncResult = Signpost.measure(.stageSwitch, name: "e2e-measure-sync") {
            40 + 2
        }
        #expect(syncResult == 42)

        let asyncResult = await Signpost.measureAsync(.continuity, name: "e2e-measure-async") {
            "measured"
        }
        #expect(asyncResult == "measured")
    }

    @Test("T1-F02-04: SystemGlassView and LiquidGlassPanel host content across LiquidGlass and fallback paths")
    @MainActor
    func systemGlassViewAndPanel() {
        let defaultGlass = SystemGlassView(frame: NSRect(x: 0, y: 0, width: 200, height: 120), style: .regular, cornerRadius: 14)
        let primaryChild = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
        defaultGlass.setContentView(primaryChild)

        if #available(macOS 26.0, *) {
            #expect(defaultGlass.activeBackend == .liquidGlass)
            #expect(defaultGlass.glassContentContainer === primaryChild)
            #expect(String(describing: type(of: defaultGlass.underlyingEffectView)) == "NSGlassEffectView")
        } else {
            #expect(defaultGlass.activeBackend == .visualEffect)
            #expect(defaultGlass.underlyingEffectView is NSVisualEffectView)
        }

        let fallbackGlass = SystemGlassView(
            frame: NSRect(x: 0, y: 0, width: 200, height: 120),
            style: .hud,
            cornerRadius: 12,
            forceVisualEffectFallback: true
        )
        let fallbackChild = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 40))
        fallbackGlass.setContentView(fallbackChild)
        #expect(fallbackGlass.activeBackend == .visualEffect)
        #expect(fallbackGlass.underlyingEffectView is NSVisualEffectView)
        #expect(fallbackGlass.glassContentContainer === fallbackGlass.underlyingEffectView)
        #expect(fallbackChild.superview === fallbackGlass.underlyingEffectView)

        let panel = LiquidGlassPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.isFloatingPanel == true)
        #expect(panel.becomesKeyOnlyIfNeeded == true)
        #expect(panel.level == .floating)

        let panelChild = NSView()
        panel.setGlassContent(panelChild)
        if #available(macOS 26.0, *) {
            #expect(panel.glassView.glassContentContainer === panelChild)
        }

        panel.setSwiftUIContent(Text("OpenStage"))
        if #available(macOS 26.0, *) {
            #expect(panel.glassView.glassContentContainer is NSHostingView<Text>)
        }
    }

    @Test("T1-F02-05: URLSchemeRouter parses settings/general and onboarding routes cleanly")
    @MainActor
    func urlSchemeRouterShellParsing() throws {
        let router = URLSchemeRouter()
        let handler = FakeURLRouteHandler()

        let settingsURL = try #require(URL(string: "openstage://settings/general"))
        let onboardingURL = try #require(URL(string: "openstage://onboarding"))

        let settingsRoute = try router.route(settingsURL, using: handler)
        let onboardingRoute = try router.route(onboardingURL, using: handler)

        #expect(settingsRoute == .openSettings(panel: .general))
        #expect(onboardingRoute == .openOnboarding)
        #expect(handler.handledRoutes == [.openSettings(panel: .general), .openOnboarding])
    }

    // MARK: - F03: TCC Permissions State Machine & AX Loss Hot-Recovery

    @Test("T1-F03-01: PermissionsManager reports all three permissions granted initially")
    @MainActor
    func initialAllPermissionsGranted() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        let snapshot = await manager.refreshAll()
        #expect(snapshot.accessibility == .granted)
        #expect(snapshot.screenRecording == .granted)
        #expect(snapshot.automation == .granted)
        #expect(snapshot.isAllRequiredGranted == true)
        #expect(snapshot.isAllGranted == true)
        #expect(manager.snapshot == snapshot)
        #expect(manager.accessibilityRecoveryState == .healthy)
    }

    @Test("T1-F03-02: PermissionsManager distinguishes partial permission grants accurately")
    @MainActor
    func partialPermissionGrant() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: false, automationStatus: .denied)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        let snapshot = await manager.refreshAll()
        #expect(snapshot.accessibility == .granted)
        #expect(snapshot.screenRecording == .notDetermined)
        #expect(snapshot.automation == .denied)
        #expect(snapshot.isAllRequiredGranted == false)
        #expect(snapshot.isAllGranted == false)
    }

    @Test("T1-F03-03: PermissionsManager.requestAccessibilityPrompt invokes prompt option exactly once")
    @MainActor
    func explicitAccessibilityPromptTrigger() {
        let checker = FakeTCCChecker(axGranted: false, screenRecordingGranted: false, automationStatus: .notDetermined)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        let initialPrompts = checker.state.axPromptCount
        #expect(initialPrompts == 0)

        let granted = manager.requestAccessibilityPrompt()
        #expect(granted == false)
        #expect(checker.state.axPromptCount == 1)
    }

    @Test("T1-F03-04: PermissionsManager detects AX loss and notifies listeners")
    @MainActor
    func accessibilityLossDetection() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_100)
        let manager = PermissionsManager(
            checker: checker,
            observeSystemNotifications: false,
            now: { fixedNow }
        )
        defer { manager.stopMonitoring() }

        var lostCount = 0
        manager.onAccessibilityLost = { lostCount += 1 }

        #expect(manager.accessibilityRecoveryState == .healthy)
        #expect(manager.currentPollingInterval == manager.normalPollingInterval)

        checker.setAXGranted(false)
        await manager.handleAccessibilityNotification()

        #expect(manager.snapshot.accessibility == .denied)
        #expect(manager.accessibilityRecoveryState == .lostAwaitingRecovery(since: fixedNow))
        #expect(manager.accessibilityLostDuringSession == true)
        #expect(manager.currentPollingInterval == manager.fastPollingInterval)
        #expect(lostCount == 1)
    }

    @Test("T1-F03-05: PermissionsManager performs AX loss hot-recovery when AX is re-granted")
    @MainActor
    func accessibilityHotRecovery() async {
        let checker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let timeLock = OSAllocatedUnfairLock<Date>(initialState: t1)
        let manager = PermissionsManager(
            checker: checker,
            observeSystemNotifications: false,
            now: { timeLock.withLock { $0 } }
        )
        defer { manager.stopMonitoring() }

        var lostCount = 0
        var recoveredCount = 0
        manager.onAccessibilityLost = { lostCount += 1 }
        manager.onAccessibilityRecovered = { recoveredCount += 1 }

        checker.setAXGranted(false)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()
        #expect(manager.snapshot.accessibility == .denied)
        #expect(lostCount == 1)
        #expect(recoveredCount == 0)

        timeLock.withLock { $0 = t2 }
        checker.setAXGranted(true)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()

        #expect(manager.snapshot.accessibility == .granted)
        #expect(manager.accessibilityRecoveryState == .recovered(at: t2))
        #expect(manager.currentPollingInterval == manager.normalPollingInterval)
        #expect(recoveredCount == 1)
    }

    // MARK: - F04: Atomic Persistence, Schema Versioning, Quarantine & Keychain

    @Test("T1-F04-01: AppSupportPaths resolves live default and isolated temp subpaths")
    func appSupportPathsResolution() throws {
        let live = AppSupportPaths.live()
        #expect(live.rootURL.path.hasSuffix("/Library/Application Support/OpenStage"))
        #expect(live.stageStoreJournalURL.lastPathComponent == "stage-store.journal.json")

        let workspace = E2ETempWorkspace(prefix: "t1f0401", createDirectories: false)
        defer { workspace.cleanup() }

        let paths = workspace.paths
        let rootPath = paths.rootURL.standardizedFileURL.path
        let subpaths = [
            paths.savedSetupsDirectory,
            paths.savedSetupURL(id: UUID()),
            paths.stageStoreJournalURL,
            paths.windowStashJournalURL,
            paths.windowStashLockURL,
            paths.workspaceCheckpointURL,
            paths.tabbedPresetsURL,
            paths.snapWheelConfigURL,
            paths.appRoutingRulesURL,
            paths.userActionsURL,
            paths.aiPromptsURL,
            paths.monitorNicknamesURL,
            paths.displaySpacingURL,
            paths.singleInstanceLockURL,
            paths.singleInstanceSocketURL,
        ]

        for url in subpaths {
            #expect(url.standardizedFileURL.path.hasPrefix(rootPath))
        }

        try paths.ensureDirectoriesExist()
        #expect(FileManager.default.fileExists(atPath: paths.rootURL.path))
        #expect(FileManager.default.fileExists(atPath: paths.savedSetupsDirectory.path))
    }

    @Test("T1-F04-02: DurableFile writes atomically without leftover temp files and decodes identically")
    func durableFileRoundTrip() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0402")
        defer { workspace.cleanup() }

        let targetURL = workspace.paths.stageStoreJournalURL
        let record = TestVersionedRecord(
            schemaVersion: TestVersionedRecord.currentSchemaVersion,
            name: "Primary Stage",
            count: 3,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try workspace.durableFile.writeAtomically(record, to: targetURL)
        #expect(FileManager.default.fileExists(atPath: targetURL.path))

        let leftoverTemps = try workspace.tempFiles(in: targetURL.deletingLastPathComponent())
        #expect(leftoverTemps.isEmpty)

        let raw = try workspace.readRawData(at: targetURL)
        let envelope = try JSONDecoder().decode(SchemaEnvelope.self, from: raw)
        #expect(envelope.schemaVersion == TestVersionedRecord.currentSchemaVersion)

        let decoded = try workspace.durableFile.readOrQuarantineCorrupt(TestVersionedRecord.self, from: targetURL)
        #expect(decoded == record)
    }

    @Test("T1-F04-03: DurableFile readVersionedOrQuarantineWithOutcome loads matching schemaVersion cleanly")
    func schemaVersionMatchOutcome() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0403")
        defer { workspace.cleanup() }

        let targetURL = workspace.paths.workspaceCheckpointURL
        let record = TestVersionedRecord(
            schemaVersion: TestVersionedRecord.currentSchemaVersion,
            name: "Work",
            count: 7,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_500)
        )

        try workspace.durableFile.writeAtomically(record, to: targetURL)
        let outcome = try workspace.durableFile.readVersionedOrQuarantineWithOutcome(
            TestVersionedRecord.self,
            from: targetURL
        )

        switch outcome {
        case let .loaded(loaded):
            #expect(loaded == record)
        case .missing, .quarantined:
            Issue.record("Expected .loaded outcome for matching schemaVersion, got \(outcome)")
        }
    }

    @Test("T1-F04-04: SecretStoring saves, loads, overwrites, and deletes secrets")
    func secretStoreLifecycle() throws {
        let store: any SecretStoring = InMemorySecretStore()

        #expect(try store.loadStringSecret(account: "openai") == nil)

        try store.saveStringSecret("sk-test-123", account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == "sk-test-123")

        try store.saveStringSecret("sk-test-456", account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == "sk-test-456")

        try store.deleteSecret(account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == nil)
    }

    @Test("T1-F04-05: Core IDs and DefaultWindowMode round-trip cleanly via JSON Codable")
    func coreTypesCodableAndHashable() throws {
        struct BundlePayload: Codable, Hashable, Sendable {
            let stageID: StageID
            let windowID: WindowID
            let display: DisplayFingerprint
            let modes: [DefaultWindowMode]
        }

        let payload = BundlePayload(
            stageID: StageID(UUID(uuidString: "11111111-2222-3333-4444-555555555555")!),
            windowID: WindowID(98765),
            display: DisplayFingerprint(
                displayUUID: "DISP-UUID-1",
                hardwareSerial: "  SN-ABC-01  ",
                vendorID: 0x0610,
                modelID: 0xA032
            ),
            modes: DefaultWindowMode.allCases
        )

        #expect(DefaultWindowMode.allCases == [.native, .bentoBox, .tabbedLayout])
        #expect(payload.display.hardwareSerial == "SN-ABC-01")
        #expect(payload.display.stableKey == "0610:a032:SN-ABC-01")

        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(BundlePayload.self, from: data)
        #expect(decoded == payload)
        #expect(Set([payload, decoded]).count == 1)
    }

    // MARK: - F20 (M0 Subset): AppContainer Composition Root

    @Test("T1-F20-01: AppContainer wires M0 subsystems, handles URLs, and shuts down cleanly")
    @MainActor
    func appContainerCompositionRoot() async {
        let runner = E2ERunnerApp()
        defer { runner.shutdown() }

        await runner.start()
        #expect(runner.container.isStarted == true)
        #expect(runner.container.permissionsManager.isMonitoring == true)
        #expect(FileManager.default.fileExists(atPath: runner.workspace.paths.rootURL.path))
        #expect(FileManager.default.fileExists(atPath: runner.workspace.paths.savedSetupsDirectory.path))

        let settingsAccepted = runner.handleIncomingURL("openstage://settings/general")
        #expect(settingsAccepted == true)
        #expect(runner.container.lastHandledRoute == .openSettings(panel: .general))

        let onboardingAccepted = runner.handleIncomingURL("openstage://onboarding")
        #expect(onboardingAccepted == true)
        #expect(runner.container.lastHandledRoute == .openOnboarding)

        runner.container.shutdown()
        #expect(runner.container.isStarted == false)
        #expect(runner.container.permissionsManager.isMonitoring == false)
    }
}
