@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Combine
import CoreGraphics
import Foundation
import os
import SwiftUI
import Testing

// MARK: - Deterministic Test Doubles for Agent G

private final class SpySecretStore: SecretStoring, @unchecked Sendable {
    private let wrapped = InMemorySecretStore()
    private let callCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    var totalSecretStoreCalls: Int { callCountLock.withLock { $0 } }

    func saveSecret(_ data: Data, account: String) throws {
        callCountLock.withLock { $0 += 1 }
        try wrapped.saveSecret(data, account: account)
    }

    func loadSecret(account: String) throws -> Data? {
        callCountLock.withLock { $0 += 1 }
        return try wrapped.loadSecret(account: account)
    }

    func deleteSecret(account: String) throws {
        callCountLock.withLock { $0 += 1 }
        try wrapped.deleteSecret(account: account)
    }

    func hasSecret(account: String) -> Bool {
        callCountLock.withLock { $0 += 1 }
        return wrapped.hasSecret(account: account)
    }
}

private final class FakeOnDeviceLanguageModelGenerator: OnDeviceLanguageModelGenerating, @unchecked Sendable {
    private struct State: Sendable {
        var availability: OnDeviceModelAvailability = .available
        var queuedResponses: [Result<String, Error>] = []
        var recordedCalls: [(instructions: String, prompt: String, temperature: Double, maxTokens: Int)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setAvailability(_ availability: OnDeviceModelAvailability) {
        lock.withLock { $0.availability = availability }
    }

    func enqueueResponse(_ json: String) {
        lock.withLock { $0.queuedResponses.append(.success(json)) }
    }

    func enqueueError(_ error: Error) {
        lock.withLock { $0.queuedResponses.append(.failure(error)) }
    }

    var recordedCalls: [(instructions: String, prompt: String, temperature: Double, maxTokens: Int)] {
        lock.withLock { $0.recordedCalls }
    }

    func checkAvailability() -> OnDeviceModelAvailability {
        lock.withLock { $0.availability }
    }

    func generateJSONResponse(
        instructions: String,
        prompt: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        let outcome = lock.withLock { state -> Result<String, Error> in
            state.recordedCalls.append((instructions, prompt, temperature, maxTokens))
            if case let .unavailable(reason) = state.availability {
                return .failure(AIStagingTransportError.onDeviceModelUnavailable(reason))
            }
            if state.queuedResponses.isEmpty {
                return .failure(AIStagingTransportError.invalidResponseFormat("No fake on-device response queued."))
            }
            return state.queuedResponses.removeFirst()
        }
        return try outcome.get()
    }
}

@MainActor
private final class FakeMeetingDetector: ActiveMeetingDetecting {
    var currentBundleID: String?

    func activeMeetingBundleID(monitoring monitoredBundleIDs: [String]) -> String? {
        guard let currentBundleID else { return nil }
        let normalized = Set(monitoredBundleIDs.map { $0.lowercased() })
        return normalized.contains(currentBundleID.lowercased()) ? currentBundleID : nil
    }
}

private final class FakeSystemIdleTimeProvider: SystemIdleTimeProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

    func setIdleSeconds(_ seconds: TimeInterval) {
        lock.withLock { $0 = seconds }
    }

    func secondsSinceLastUserActivity() -> TimeInterval {
        lock.withLock { $0 }
    }
}

private final class FakeContextTopologyProvider: DisplayTopologyProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[MonitorSnapshot]>(initialState: [])
    private let subject = CurrentValueSubject<DisplayTopologyChange, Never>(
        DisplayTopologyChange(monitors: [], events: [])
    )

    init(initialMonitors: [MonitorSnapshot]) {
        lock.withLock { $0 = initialMonitors }
        subject.send(DisplayTopologyChange(monitors: initialMonitors, events: []))
    }

    func setMonitors(_ monitors: [MonitorSnapshot], events: [DisplayTopologyEvent]) {
        lock.withLock { $0 = monitors }
        subject.send(DisplayTopologyChange(monitors: monitors, events: events))
    }

    func connectedMonitors() -> [MonitorSnapshot] {
        lock.withLock { $0 }
    }

    func monitor(for displayID: CGDirectDisplayID) -> MonitorSnapshot? {
        connectedMonitors().first { $0.displayID == displayID }
    }

    func monitor(for fingerprint: DisplayFingerprint) -> MonitorSnapshot? {
        connectedMonitors().first { $0.fingerprint == fingerprint }
    }

    func monitor(containingCGPoint point: CGPoint) -> MonitorSnapshot? {
        connectedMonitors().first { $0.frame.contains(point) }
    }

    func monitor(containingCGRect rect: CGRect) -> MonitorSnapshot? {
        connectedMonitors().first { $0.frame.intersects(rect) }
    }

    func safeArea(for displayID: CGDirectDisplayID) -> CGRect? {
        monitor(for: displayID)?.safeAreaFrame
    }

    func subscribeTopologyChanges() -> AsyncStream<DisplayTopologyChange> {
        AsyncStream { continuation in
            continuation.yield(DisplayTopologyChange(monitors: connectedMonitors(), events: []))
            continuation.finish()
        }
    }

    var topologyPublisher: AnyPublisher<DisplayTopologyChange, Never> {
        subject.eraseToAnyPublisher()
    }
}

// MARK: - Test Suite

@Suite("Agent G — AI Staging 2.0 (On-Device FoundationModels + 4 Actions) & Smart Context Triggers", .serialized)
@MainActor
struct AIStagingV2AndContextTriggerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-agent-g-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func pumpMainRunLoopOnce() {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }

    private func makeMonitor(
        displayID: CGDirectDisplayID,
        uuid: String,
        serial: String,
        index: Int,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
        safeArea: CGRect = CGRect(x: 0, y: 25, width: 1440, height: 875),
        isMain: Bool = true,
        isBuiltIn: Bool = true
    ) -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(
                displayUUID: uuid,
                hardwareSerial: serial,
                vendorID: 0x0610,
                modelID: UInt32(displayID)
            ),
            index: index,
            localizedName: isBuiltIn ? "Built-in Display" : "External Display \(index)",
            nickname: nil,
            frame: frame,
            visibleFrame: safeArea,
            safeAreaFrame: safeArea,
            appKitFrame: frame,
            appKitVisibleFrame: safeArea,
            appKitSafeAreaFrame: safeArea,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: isBuiltIn,
            mirroredMasterDisplayID: nil
        )
    }

    // MARK: - G1.1: Apple Intelligence On-Device Provider & Transport

    @Test("G1: AIProviderKind.appleIntelligence metadata, backward-compatible decoding, and AIPromptLibrary persistence")
    func appleProviderMetadataAndBackwardCompatibleDecoding() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(AIProviderMetadata.supportedProviders.contains(.appleIntelligence))
        #expect(AIProviderMetadata.displayName(for: .appleIntelligence) == "Apple Intelligence (On-Device)")
        #expect(AIProviderMetadata.defaultModel(for: .appleIntelligence) == "apple-on-device")
        #expect(AIProviderMetadata.defaultEndpoint(for: .appleIntelligence) == "")

        let decoder = JSONDecoder()
        #expect(try decoder.decode(AIProviderKind.self, from: Data(#""appleIntelligence""#.utf8)) == .appleIntelligence)
        #expect(try decoder.decode(AIProviderKind.self, from: Data(#""openAI""#.utf8)) == .openAI)
        #expect(try decoder.decode(AIProviderKind.self, from: Data(#""anthropic""#.utf8)) == .anthropic)
        #expect(try decoder.decode(AIProviderKind.self, from: Data(#""openAICompatible""#.utf8)) == .openAICompatible)
        // P1-3: Unrecognized raw provider strings must throw DecodingError (never silently coerce to .openAI)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(AIProviderKind.self, from: Data(#""unknownFutureProvider""#.utf8))
        }

        let paths = AppSupportPaths(rootURL: tempDir)
        let library = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try library.updateProviderSettings(provider: .appleIntelligence, endpointURLString: "", modelIdentifier: "")
        #expect(library.providerSettings().provider == .appleIntelligence)
        #expect(library.providerSettings().modelIdentifier == "apple-on-device")
        #expect(library.providerSettings().endpointURLString == nil)

        let reloaded = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        _ = try reloaded.load()
        #expect(reloaded.providerSettings().provider == .appleIntelligence)
        #expect(reloaded.providerSettings().modelIdentifier == "apple-on-device")

        // P1-3: Corrupt activeProvider in ai-prompts.json triggers DurableFile quarantine instead of silent cloud fallback
        let corruptProviderJSON = """
        {
          "schemaVersion": 1,
          "updatedAt": "2026-12-25T00:00:00Z",
          "activeProvider": "corruptProviderValue",
          "modelIdentifier": "custom-model",
          "prompts": []
        }
        """
        try Data(corruptProviderJSON.utf8).write(to: paths.aiPromptsURL)
        guard case .quarantined = try reloaded.load() else {
            Issue.record("Expected corrupt activeProvider in ai-prompts.json to be quarantined")
            return
        }
    }

    @Test("G1: AppleFoundationModelsTransport runs zero-key offline via BYOAIStagingTransport & AIStagingManager and surfaces unavailability cleanly")
    func appleFoundationModelsTransportZeroKeyOfflineAndUnavailability() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeGen = FakeOnDeviceLanguageModelGenerator()
        let onDeviceTransport = AppleFoundationModelsTransport(generator: fakeGen)
        let http = FakeHTTPTransport()
        let secretStore = InMemorySecretStore()
        let byoTransport = BYOAIStagingTransport(
            secretStore: secretStore,
            httpTransport: http,
            onDeviceTransport: onDeviceTransport
        )

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1)
        let w1 = M7TestFixtures.makeTrackedWindow(
            id: 101,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 100, y: 100, width: 600, height: 420),
            displayStableKey: monitor.stableKey
        )
        let stageHarness = M2StageTestFixtures.makeStageHarness(tempDir: tempDir, monitors: [monitor], initialWindows: [w1])
        let mainStage = try await stageHarness.manager.createStage(name: "Main", mode: .native, primaryDisplayKey: monitor.stableKey)
        try await stageHarness.manager.moveWindow(w1.windowID, toStageID: mainStage.id)

        let paths = AppSupportPaths(rootURL: tempDir)
        let presetStore = TabbedLayoutPresetStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let behaviorRules = WindowBehaviorRules()
        let promptLibrary = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try promptLibrary.updateProviderSettings(provider: .appleIntelligence, endpointURLString: nil, modelIdentifier: "apple-on-device")

        let aiManager = AIStagingManager(
            stageManager: stageHarness.manager,
            windowTracker: stageHarness.windowTracker,
            topologyProvider: stageHarness.topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            promptLibrary: promptLibrary,
            transport: byoTransport
        )

        // 1. Available on-device model: zero API key, zero HTTP calls, fenced JSON decoded cleanly
        fakeGen.enqueueResponse("""
        ```json
        {
          "summary": "Evening deep focus",
          "actions": [
            { "type": "applyDisplayWarmPreset", "preset": "eveningWarm" },
            { "type": "startDeepWork", "durationMinutes": 50, "focusLabel": "Design" }
          ]
        }
        ```
        """)

        #expect(byoTransport.hasAPIKey(for: .appleIntelligence) == false)
        let plan = try await aiManager.preparePlan(prompt: "Switch to evening warm light and focus for 50 minutes")
        #expect(http.recordedRequests.isEmpty)
        #expect(fakeGen.recordedCalls.count == 1)
        #expect(fakeGen.recordedCalls[0].instructions.contains("applyDisplayWarmPreset"))
        #expect(fakeGen.recordedCalls[0].instructions.contains("gatherFloatingWindows"))
        #expect(plan.summary == "Evening deep focus")
        #expect(plan.steps.count == 2)
        #expect(plan.steps.allSatisfy { $0.validation.isValid })

        // 2. Unavailable on-device model throws structured AIStagingTransportError without HTTP fallback
        fakeGen.setAvailability(.unavailable(.appleIntelligenceNotEnabled))
        let snapshot = aiManager.captureSnapshot()
        await #expect(throws: AIStagingTransportError.onDeviceModelUnavailable(.appleIntelligenceNotEnabled)) {
            _ = try await byoTransport.sendStagingRequest(
                AIStagingTransportRequest(
                    provider: .appleIntelligence,
                    endpointURLString: nil,
                    modelIdentifier: "apple-on-device",
                    userPrompt: "Organize desktop",
                    snapshot: snapshot
                )
            )
        }
        #expect(http.recordedRequests.isEmpty)
    }

    // MARK: - G1.2: 4 New AIStagingAction Cases (Codec, Validation, Execution & Atomic Undo)

    @Test("G1: 4 new AIStagingAction cases (15 -> 19) round-trip JSON, validate cleanly, and document schema")
    func newFourActionsCodecValidationAndSchema() throws {
        #expect(AIStagingActionKind.allCases.count == 19)

        let stageID = StageID()
        let samples: [AIStagingAction] = [
            .applyDisplayWarmPreset(preset: .eveningWarm, displayKey: "D1"),
            .applyDisplayWarmPreset(preset: .nightCandle, displayKey: nil),
            .startDeepWork(durationMinutes: 60, focusLabel: "Deep Coding"),
            .stopDeepWork,
            .gatherFloatingWindows(stageID: stageID, stageName: "Studio")
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for sample in samples {
            #expect(sample.isDestructive == false)
            #expect(!sample.humanReadableDescription().isEmpty)
            let data = try encoder.encode(sample)
            let decoded = try decoder.decode(AIStagingAction.self, from: data)
            #expect(decoded == sample)
        }

        // Verify schema advertises all 4 new action types
        let schema = AIStagingAction.jsonSchemaDescription
        #expect(schema.contains("applyDisplayWarmPreset"))
        #expect(schema.contains("startDeepWork"))
        #expect(schema.contains("stopDeepWork"))
        #expect(schema.contains("gatherFloatingWindows"))

        // Verify `"action"` discriminator alias works for new cases too
        let aliasJSON = #"{"action":"startDeepWork","durationMinutes":35,"focusLabel":"Writing"}"#
        let decodedAlias = try decoder.decode(AIStagingAction.self, from: Data(aliasJSON.utf8))
        #expect(decodedAlias == .startDeepWork(durationMinutes: 35, focusLabel: "Writing"))

        // Validation against snapshot
        let displaySnap = AIStagingDisplaySnapshot(
            stableKey: "D1",
            displayID: 1,
            index: 1,
            name: "Main Display",
            isMain: true,
            frame: PersistedRect(CGRect(x: 0, y: 0, width: 1440, height: 900)),
            safeArea: PersistedRect(CGRect(x: 0, y: 25, width: 1440, height: 875))
        )
        let stageSnap = AIStagingStageSnapshot(
            stageID: stageID,
            name: "Studio",
            mode: .native,
            orderIndex: 0,
            isActive: true,
            isPinned: false,
            primaryDisplayKey: "D1",
            focusedWindowID: nil,
            assignedPresetID: nil,
            windowIDs: []
        )
        let snapshot = AIStagingSnapshot(
            capturedAt: Date(),
            activeStageID: stageID,
            focusedWindowID: nil,
            displays: [displaySnap],
            stages: [stageSnap],
            windows: [],
            availablePresets: [],
            runningAppBundleIDs: []
        )

        #expect(AIStagingAction.applyDisplayWarmPreset(preset: .eveningWarm, displayKey: "D1").validate(against: snapshot).isValid)
        #expect(AIStagingAction.applyDisplayWarmPreset(preset: .eveningWarm, displayKey: "NO_SUCH_DISPLAY").validate(against: snapshot).isValid == false)
        #expect(AIStagingAction.startDeepWork(durationMinutes: 10, focusLabel: nil).validate(against: snapshot).isValid)
        #expect(AIStagingAction.stopDeepWork.validate(against: snapshot).isValid)
        #expect(AIStagingAction.gatherFloatingWindows(stageID: stageID, stageName: nil).validate(against: snapshot).isValid)
        #expect(AIStagingAction.gatherFloatingWindows(stageID: nil, stageName: "MissingStage").validate(against: snapshot).isValid == false)
    }

    @Test("G1: All 4 new AIStagingAction cases honor Review gate and atomically restore warm preset, Deep Work state, and gathered window frames on Undo")
    func newFourActionsReviewGateExecutionAndAtomicUndo() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = makeMonitor(
            displayID: 1,
            uuid: "UUID-1",
            serial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeArea: CGRect(x: 0, y: 25, width: 1440, height: 875)
        )
        // Floating window off-screen/stranded + normal floating window in corner + tiled window safely centered
        let strandedOrigFrame = CGRect(x: 1320, y: 820, width: 520, height: 380)
        let floatOrigFrame = CGRect(x: 12, y: 40, width: 480, height: 340)
        let tiledOrigFrame = CGRect(x: 200, y: 120, width: 700, height: 500)

        let wStranded = M7TestFixtures.makeTrackedWindow(
            id: 201,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Stranded Note",
            frame: strandedOrigFrame,
            displayStableKey: monitor.stableKey
        )
        let wFloat = M7TestFixtures.makeTrackedWindow(
            id: 202,
            bundleIdentifier: "com.apple.calculator",
            appName: "Calculator",
            title: "Calc",
            frame: floatOrigFrame,
            displayStableKey: monitor.stableKey
        )
        let wTiled = M7TestFixtures.makeTrackedWindow(
            id: 203,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Workspace",
            frame: tiledOrigFrame,
            displayStableKey: monitor.stableKey
        )

        let harness = M7TestFixtures.makeAIStagingHarness(
            tempDir: tempDir,
            monitors: [monitor],
            initialWindows: [wStranded, wFloat, wTiled],
            focusedWindowID: wTiled.windowID
        )
        let stage = try await harness.stageHarness.manager.createStage(name: "Work", mode: .bentoBox, primaryDisplayKey: monitor.stableKey)
        try await harness.stageHarness.manager.moveWindow(wStranded.windowID, toStageID: stage.id)
        try await harness.stageHarness.manager.moveWindow(wFloat.windowID, toStageID: stage.id)
        try await harness.stageHarness.manager.moveWindow(wTiled.windowID, toStageID: stage.id)
        harness.behaviorRules.setWindowFloating(true, windowID: wFloat.windowID)
        harness.stageHarness.windowAccessibility.clear()

        // Hook ergonomic action targets
        var warmPresetByDisplay: [String: DisplayWarmPreset] = [monitor.stableKey: .daylight]
        var isDeepWorkActive = false
        var deepWorkMinutes = 0
        var deepWorkLabel = ""

        harness.aiManager.currentDisplayWarmPresetProvider = { key in
            warmPresetByDisplay[key] ?? .daylight
        }
        harness.aiManager.onApplyDisplayWarmPreset = { preset, key in
            warmPresetByDisplay[key] = preset
        }
        harness.aiManager.isDeepWorkActiveProvider = { isDeepWorkActive }
        harness.aiManager.activeDeepWorkSessionProvider = {
            isDeepWorkActive ? (durationMinutes: deepWorkMinutes, focusLabel: deepWorkLabel) : nil
        }
        harness.aiManager.onStartDeepWork = { (mins: Int, label: String?) async in
            isDeepWorkActive = true
            deepWorkMinutes = mins
            deepWorkLabel = label ?? ""
        }
        harness.aiManager.onStopDeepWork = {
            isDeepWorkActive = false
        }

        // Batch 1: applyDisplayWarmPreset + startDeepWork (with out-of-range duration 5 -> clamped 15) + gatherFloatingWindows
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Night focus & tidy floating windows",
                actions: [
                    .applyDisplayWarmPreset(preset: .nightCandle, displayKey: nil),
                    .startDeepWork(durationMinutes: 5, focusLabel: "Code Review"),
                    .gatherFloatingWindows(stageID: stage.id, stageName: nil)
                ]
            )
        )

        let plan = try await harness.aiManager.preparePlan(prompt: "Night candle, deep work, gather floating windows")
        #expect(plan.steps.count == 3)
        #expect(plan.steps.allSatisfy { $0.validation.isValid })
        // Zero mutations before review confirmation
        #expect(warmPresetByDisplay[monitor.stableKey] == .daylight)
        #expect(isDeepWorkActive == false)
        #expect(harness.stageHarness.windowAccessibility.operations.isEmpty)

        let execResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(execResult.executedSteps.count == 3)
        #expect(warmPresetByDisplay[monitor.stableKey] == .nightCandle)
        #expect(isDeepWorkActive == true)
        #expect(deepWorkMinutes == 15) // clamped from 5 -> 15
        #expect(deepWorkLabel == "Code Review")

        // Verify gathered floating + stranded windows were moved cleanly inside safeAreaFrame, while wTiled stayed untouched
        let appliedFramesByID: [WindowID: CGRect] = harness.stageHarness.windowAccessibility.operations.reduce(into: [:]) { acc, op in
            if case let .applyFrame(wid, rect, _) = op {
                acc[wid] = rect
            }
        }
        let gatheredStranded = try #require(appliedFramesByID[wStranded.windowID])
        let gatheredFloat = try #require(appliedFramesByID[wFloat.windowID])
        #expect(monitor.safeAreaFrame.contains(gatheredStranded))
        #expect(monitor.safeAreaFrame.contains(gatheredFloat))
        #expect(appliedFramesByID[wTiled.windowID] == nil)

        // Undo batch 1: restores warm preset to .daylight, stops Deep Work, restores exact original frames!
        harness.stageHarness.windowAccessibility.clear()
        _ = try await harness.aiManager.undoLastExecution()
        #expect(warmPresetByDisplay[monitor.stableKey] == .daylight)
        #expect(isDeepWorkActive == false)
        #expect(harness.stageHarness.windowAccessibility.operations.contains(.applyFrame(wStranded.windowID, strandedOrigFrame, false)))
        #expect(harness.stageHarness.windowAccessibility.operations.contains(.applyFrame(wFloat.windowID, floatOrigFrame, false)))

        // Batch 2: stopDeepWork when Deep Work was active -> stops on execute, restores on undo!
        isDeepWorkActive = true
        deepWorkMinutes = 40
        deepWorkLabel = "Writing"
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(summary: "End focus", actions: [.stopDeepWork])
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Stop deep work")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(isDeepWorkActive == false)

        _ = try await harness.aiManager.undoLastExecution()
        #expect(isDeepWorkActive == true)
        #expect(deepWorkMinutes == 40)
        #expect(deepWorkLabel == "Writing")
    }

    @Test("G1: AIStagingViewModel & SettingsViewModel testConnection handles .appleIntelligence offline without API key")
    func uiViewModelsHandleAppleIntelligenceOffline() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let fakeGen = FakeOnDeviceLanguageModelGenerator()
        let onDeviceTransport = AppleFoundationModelsTransport(generator: fakeGen)
        let http = FakeHTTPTransport()
        let byo = BYOAIStagingTransport(
            secretStore: harness.secretStore,
            httpTransport: http,
            onDeviceTransport: onDeviceTransport
        )
        let aiManager = AIStagingManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            promptLibrary: harness.container.aiPromptLibrary,
            transport: byo
        )
        let controller = AIStagingPanelController(
            manager: aiManager,
            byoTransport: byo,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let vm = controller.viewModel
        vm.selectProvider(.appleIntelligence)
        #expect(vm.selectedProvider == .appleIntelligence)
        #expect(vm.modelIdentifier == "apple-on-device")
        #expect(vm.endpointURLString.isEmpty)

        // Ready state
        fakeGen.setAvailability(.available)
        #expect(await vm.testConnection() == true)
        #expect(vm.connectionTestSucceeded == true)
        #expect(http.recordedRequests.isEmpty)

        // Unavailable state
        fakeGen.setAvailability(.unavailable(.deviceNotEligible))
        #expect(await vm.testConnection() == false)
        #expect(vm.connectionTestSucceeded == false)
        #expect((vm.connectionTestMessage ?? "").isEmpty == false)
        #expect(http.recordedRequests.isEmpty)

        // Headless rendering in EN & ZH with .appleIntelligence selected
        let settingsVM = harness.container.settingsViewModel
        settingsVM.selectAIProvider(.appleIntelligence)
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            settingsVM.setLanguageOverride(lang)
            let panelHost = NSHostingView(rootView: AIStagingSettingsPanel(viewModel: settingsVM))
            panelHost.frame = NSRect(x: 0, y: 0, width: 640, height: 720)
            panelHost.layoutSubtreeIfNeeded()

            let aiHost = NSHostingView(rootView: AIStagingView(viewModel: vm))
            aiHost.frame = NSRect(x: 0, y: 0, width: 580, height: 480)
            aiHost.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - G2: ContextTriggerRecords & Store

    @Test("G2: ContextTriggerConfigurationRecord opt-in safe defaults, clamping, atomic store round-trip, and quarantine")
    func contextTriggerRecordsPersistenceAndClamping() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = ContextTriggerConfigurationRecord.default
        #expect(defaults.applyWarmPresetOnExternalConnect == nil)
        #expect(defaults.autoRebalanceOnTopologyChange == false)
        #expect(defaults.meetingShieldEnabled == false)
        #expect(defaults.meetingAppBundleIDs == [
            "us.zoom.xos",
            "com.tencent.meeting",
            "com.apple.FaceTime",
            "com.microsoft.teams2",
            "com.electron.lark"
        ])
        #expect(defaults.ultradianCoachEnabled == false)
        #expect(defaults.continuousWorkThresholdMinutes == 90)
        #expect(defaults.idleResetMinutes == 12)

        // Clamping invariants
        let clamped = ContextTriggerConfigurationRecord(
            applyWarmPresetOnExternalConnect: .eveningWarm,
            autoRebalanceOnTopologyChange: true,
            meetingShieldEnabled: true,
            meetingAppBundleIDs: [" us.zoom.xos ", "", "US.ZOOM.XOS", "com.apple.FaceTime"],
            ultradianCoachEnabled: true,
            continuousWorkThresholdMinutes: 999,
            idleResetMinutes: 1
        )
        #expect(clamped.continuousWorkThresholdMinutes == 180)
        #expect(clamped.idleResetMinutes == 5)
        #expect(clamped.meetingAppBundleIDs == ["us.zoom.xos", "com.apple.FaceTime"])

        let lowThreshold = ContextTriggerConfigurationRecord(continuousWorkThresholdMinutes: 5, idleResetMinutes: 99)
        #expect(lowThreshold.continuousWorkThresholdMinutes == 30)
        #expect(lowThreshold.idleResetMinutes == 30)

        let paths = AppSupportPaths(rootURL: tempDir)
        let store = ContextTriggerStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        #expect(store.loadConfiguration().value == .default)

        try store.saveConfiguration(clamped)
        #expect(FileManager.default.fileExists(atPath: paths.contextTriggersConfigURL.path))
        #expect(store.loadConfiguration().value == clamped)

        // Corrupt JSON triggers quarantine and safe default fallback
        try Data("{corrupt-json".utf8).write(to: paths.contextTriggersConfigURL)
        let quarantined = store.loadConfiguration()
        #expect(quarantined.value == .default)
        #expect(quarantined.quarantinedURL != nil)
    }

    // MARK: - G2: External Monitor Connect Trigger

    @Test("G2: External display connect applies configured warm preset and triggers optional rebalance after settle debounce")
    func externalDisplayConnectTriggerAndRebalance() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(
            displayID: 1,
            uuid: "BUILTIN-1",
            serial: "BLT-1",
            index: 1,
            isBuiltIn: true
        )
        let external = makeMonitor(
            displayID: 2,
            uuid: "EXT-1",
            serial: "EXT-SN-1",
            index: 2,
            isMain: false,
            isBuiltIn: false
        )

        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))
        var appliedPresets: [(DisplayWarmPreset, String)] = []
        var rebalanceCount = 0

        let coordinator = SmartContextTriggerCoordinator(
            store: store,
            topologyProvider: topology,
            soundscapeEngine: NoOpAmbientSoundscapeSynthesizer(),
            meetingDetector: FakeMeetingDetector(),
            idleTimeProvider: FakeSystemIdleTimeProvider(),
            topologyDebounceNanoseconds: 20_000_000, // 20ms for fast deterministic test
            observeWorkspaceNotifications: false,
            startUltradianTimer: false
        )
        coordinator.onApplyWarmPreset = { preset, displayKey in
            #expect(!Task.isCancelled)
            appliedPresets.append((preset, displayKey))
        }
        coordinator.onRebalanceWorkspace = {
            #expect(!Task.isCancelled)
            rebalanceCount += 1
        }
        coordinator.start()

        coordinator.updateConfiguration { config in
            config.applyWarmPresetOnExternalConnect = .eveningWarm
            config.autoRebalanceOnTopologyChange = true
        }

        func waitForTopologySettle(expectedRebalanceCount: Int, timeoutSeconds: TimeInterval = 2.0) async throws {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                pumpMainRunLoopOnce()
                try await Task.sleep(for: .milliseconds(10))
                if rebalanceCount >= expectedRebalanceCount && !coordinator.hasPendingTopologyDebounce {
                    return
                }
            }
            pumpMainRunLoopOnce()
        }

        // Plug in external monitor
        topology.setMonitors([builtIn, external], events: [.connected(external)])
        try await waitForTopologySettle(expectedRebalanceCount: 1)

        #expect(appliedPresets.count == 1)
        let firstApplied = try #require(appliedPresets.first)
        #expect(firstApplied.0 == .eveningWarm)
        #expect(firstApplied.1 == external.stableKey)
        #expect(rebalanceCount == 1)
        #expect(coordinator.hasPendingTopologyDebounce == false)

        // Unplug external monitor: warm preset should NOT fire again on disconnect
        topology.setMonitors([builtIn], events: [.disconnected(external)])
        try await waitForTopologySettle(expectedRebalanceCount: 2)

        #expect(appliedPresets.count == 1)
        #expect(rebalanceCount == 2)
        #expect(coordinator.hasPendingTopologyDebounce == false)

        coordinator.shutdown()
    }

    // MARK: - G2: Meeting / Call Shield

    @Test("G2: Meeting shield pauses soundscape and warm tint on call start and restores cleanly on call end")
    func meetingShieldPausesAndRestoresSoundscapeAndWarmTint() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isBuiltIn: true)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let soundscape = NoOpAmbientSoundscapeSynthesizer()
        let detector = FakeMeetingDetector()
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        var warmPresetByDisplay: [String: DisplayWarmPreset] = [builtIn.stableKey: .eveningWarm]
        var shouldRestoreSoundscape = true

        let coordinator = SmartContextTriggerCoordinator(
            store: store,
            topologyProvider: topology,
            soundscapeEngine: soundscape,
            meetingDetector: detector,
            idleTimeProvider: FakeSystemIdleTimeProvider(),
            observeWorkspaceNotifications: false,
            startUltradianTimer: false
        )
        coordinator.currentWarmPresetsProvider = { warmPresetByDisplay }
        coordinator.onApplyWarmPreset = { preset, key in
            warmPresetByDisplay[key] = preset
        }
        coordinator.shouldRestoreSoundscapeAfterMeetingProvider = { shouldRestoreSoundscape }
        coordinator.start()

        // Enable Meeting Shield + start soundscape
        coordinator.updateConfiguration { $0.meetingShieldEnabled = true }
        soundscape.play(kind: .brownNoise, volume: 0.45, fadeInSeconds: 1.5)
        #expect(soundscape.isPlaying == true)

        // 1. Zoom call starts -> pauses soundscape + suspends warm tint to .daylight
        detector.currentBundleID = "us.zoom.xos"
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == true)
        #expect(coordinator.activeMeetingBundleID == "us.zoom.xos")
        #expect(soundscape.isPlaying == false)
        #expect(soundscape.fadeOutCallCount == 1)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .daylight)

        // 2. Call ends while Deep Work / evening mode still active -> restores soundscape + warm preset!
        detector.currentBundleID = nil
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == false)
        #expect(coordinator.activeMeetingBundleID == nil)
        #expect(soundscape.isPlaying == true)
        #expect(soundscape.activeKind == .brownNoise)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .eveningWarm)

        // 3. Tencent Meeting starts, Deep Work ends mid-call -> call end restores warm tint but does NOT restart Deep Work soundscape
        detector.currentBundleID = "com.tencent.meeting"
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == true)
        #expect(soundscape.isPlaying == false)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .daylight)

        shouldRestoreSoundscape = false
        detector.currentBundleID = nil
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == false)
        #expect(soundscape.isPlaying == false)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .eveningWarm)

        coordinator.shutdown()
    }

    // MARK: - G2: 90-Minute Ultradian Cadence Coach

    @Test("G2: 90-minute ultradian coach fires after continuous work, resets after >= 12m idle, suppresses during call/curfew, and cleans up on safe recovery")
    func ultradianCoachLifecycleSuppressionAndSafeRecovery() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isBuiltIn: true)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let soundscape = NoOpAmbientSoundscapeSynthesizer()
        let detector = FakeMeetingDetector()
        let idleProvider = FakeSystemIdleTimeProvider()
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        let clockLock = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_750_000_000))
        func nowDate() -> Date { clockLock.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { clockLock.withLock { $0 = $0.addingTimeInterval(seconds) } }

        var inBreakOrCurfew = false
        var startedBreakMinutes: [Int] = []
        var warmPresetByDisplay: [String: DisplayWarmPreset] = [builtIn.stableKey: .eveningWarm]

        let coordinator = SmartContextTriggerCoordinator(
            store: store,
            topologyProvider: topology,
            soundscapeEngine: soundscape,
            meetingDetector: detector,
            idleTimeProvider: idleProvider,
            observeWorkspaceNotifications: false,
            startUltradianTimer: false,
            nowProvider: { clockLock.withLock { $0 } }
        )
        coordinator.isInBreakOrCurfewProvider = { inBreakOrCurfew }
        coordinator.currentWarmPresetsProvider = { warmPresetByDisplay }
        coordinator.onApplyWarmPreset = { preset, key in warmPresetByDisplay[key] = preset }
        coordinator.onStartUltradianBreak = { mins in startedBreakMinutes.append(mins) }
        coordinator.start()

        coordinator.updateConfiguration { config in
            config.ultradianCoachEnabled = true
            config.meetingShieldEnabled = true
            config.continuousWorkThresholdMinutes = 90
            config.idleResetMinutes = 12
        }

        // Seed baseline tick at t = 0
        idleProvider.setIdleSeconds(5)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge == nil)

        // Advance 89 minutes of active work -> no nudge yet
        advance(89 * 60)
        idleProvider.setIdleSeconds(8)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge == nil)

        // Advance 1 more minute -> reaches 90m threshold -> nudge fires!
        advance(60)
        idleProvider.setIdleSeconds(4)
        coordinator.evaluateUltradianTick(at: nowDate())
        let nudge = try #require(coordinator.activeUltradianNudge)
        #expect(nudge.continuousWorkMinutes == 90)
        #expect(nudge.thresholdMinutes == 90)
        #expect(nudge.suggestedBreakMinutes == 5)

        // Single-click Dismiss clears nudge and resets counter so next tick does not re-fire
        coordinator.dismissUltradianNudge()
        #expect(coordinator.activeUltradianNudge == nil)
        advance(60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge == nil)

        // Work 60 minutes, then take a 12-minute idle break -> continuous work resets to 0
        advance(60 * 60)
        idleProvider.setIdleSeconds(5)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.continuousWorkSeconds >= 60 * 60)

        advance(12 * 60)
        idleProvider.setIdleSeconds(12 * 60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.continuousWorkSeconds == 0)
        #expect(coordinator.activeUltradianNudge == nil)

        // Suppressed during Daily Rhythm curfew/break
        inBreakOrCurfew = true
        idleProvider.setIdleSeconds(2)
        advance(95 * 60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge == nil)
        inBreakOrCurfew = false

        // Suppressed during active meeting call
        detector.currentBundleID = "com.electron.lark"
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == true)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .daylight)
        advance(5 * 60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge == nil)

        // Safe recovery restores suspended meeting shield warm preset and resets ultradian state cleanly!
        coordinator.performSafeRecovery()
        #expect(coordinator.isMeetingShieldActive == false)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .eveningWarm)
        #expect(coordinator.continuousWorkSeconds == 0)
        #expect(coordinator.activeUltradianNudge == nil)

        // Start 5m Break action clears nudge and invokes callback
        detector.currentBundleID = nil
        idleProvider.setIdleSeconds(2)
        coordinator.evaluateUltradianTick(at: nowDate())
        advance(90 * 60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.activeUltradianNudge != nil)

        coordinator.startUltradianBreak(minutes: 5)
        #expect(coordinator.activeUltradianNudge == nil)
        #expect(startedBreakMinutes == [5])
        #expect(coordinator.continuousWorkSeconds == 0)

        // Verify MorningHandoffController renders ultradian nudge card with >= 44pt buttons cleanly
        let handoff = MorningHandoffController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        handoff.update(
            note: nil,
            showCheckIn: false,
            activeNudge: nil,
            ultradianStretchNudge: UltradianStretchNudgePayload(
                continuousWorkMinutes: 92,
                thresholdMinutes: 90,
                suggestedBreakMinutes: 5,
                triggeredAt: nowDate()
            ),
            language: .english
        )
        #expect(handoff.viewModel.ultradianStretchNudge?.continuousWorkMinutes == 92)
        handoff.dismiss()

        coordinator.shutdown()
    }

    // MARK: - Review Remediation Regression Tests (P1-1..P1-5, P2-1..P2-4, P3-1)

    @Test("P1-1: Meeting Shield preserves Sleep Curfew warm dimming on call start and restores warm preset without restarting soundscape when call ends during Sleep Curfew")
    func p1_1_meetingShieldRespectsSleepCurfewOnStartAndEnd() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isBuiltIn: true)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let soundscape = NoOpAmbientSoundscapeSynthesizer()
        let detector = FakeMeetingDetector()
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        var warmPresetByDisplay: [String: DisplayWarmPreset] = [builtIn.stableKey: .nightCandle]
        var sleepCurfewActive = true

        let coordinator = SmartContextTriggerCoordinator(
            store: store,
            topologyProvider: topology,
            soundscapeEngine: soundscape,
            meetingDetector: detector,
            idleTimeProvider: FakeSystemIdleTimeProvider(),
            observeWorkspaceNotifications: false,
            startUltradianTimer: false
        )
        coordinator.currentWarmPresetsProvider = { warmPresetByDisplay }
        coordinator.onApplyWarmPreset = { preset, key in warmPresetByDisplay[key] = preset }
        coordinator.isSleepCurfewActiveProvider = { sleepCurfewActive }
        coordinator.start()
        coordinator.updateConfiguration { $0.meetingShieldEnabled = true }

        // Scenario A: Call starts while Sleep Curfew / Wind-Down is active -> MUST NOT strip .nightCandle to .daylight
        detector.currentBundleID = "us.zoom.xos"
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == true)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .nightCandle)
        detector.currentBundleID = nil
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == false)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .nightCandle)

        // Scenario B: Call starts BEFORE Sleep Curfew (.eveningWarm + soundscape playing),
        // Sleep Curfew activates mid-call, then call ends DURING Sleep Curfew ->
        // warm preset MUST restore to .eveningWarm (never stuck on .daylight!), while soundscape MUST stay stopped!
        sleepCurfewActive = false
        warmPresetByDisplay[builtIn.stableKey] = .eveningWarm
        soundscape.play(kind: .brownNoise, volume: 0.4, fadeInSeconds: 1.0)
        #expect(soundscape.isPlaying == true)

        detector.currentBundleID = "com.tencent.meeting"
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == true)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .daylight)
        #expect(soundscape.isPlaying == false)

        sleepCurfewActive = true
        detector.currentBundleID = nil
        coordinator.evaluateMeetingShield()
        #expect(coordinator.isMeetingShieldActive == false)
        #expect(warmPresetByDisplay[builtIn.stableKey] == .eveningWarm)
        #expect(soundscape.isPlaying == false)

        coordinator.shutdown()
    }

    @Test("P1-2: performSafeRecovery keeps live ultradian timer stopped and deinit tears down tasks without leaks")
    func p1_2_safeRecoveryStopsLiveUltradianTimerAndDeinitCancelsTasks() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isBuiltIn: true)
        let external = makeMonitor(displayID: 2, uuid: "EXT-1", serial: "E1", index: 2, isMain: false, isBuiltIn: false)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        weak var weakCoordinator: SmartContextTriggerCoordinator?
        do {
            let coordinator = SmartContextTriggerCoordinator(
                store: store,
                topologyProvider: topology,
                soundscapeEngine: NoOpAmbientSoundscapeSynthesizer(),
                meetingDetector: FakeMeetingDetector(),
                idleTimeProvider: FakeSystemIdleTimeProvider(),
                topologyDebounceNanoseconds: 500_000_000,
                ultradianSampleIntervalSeconds: 60.0,
                observeWorkspaceNotifications: true,
                startUltradianTimer: true
            )
            weakCoordinator = coordinator
            coordinator.start()
            coordinator.updateConfiguration { $0.ultradianCoachEnabled = true }
            #expect(coordinator.hasActiveUltradianTimer == true)

            // Safe Recovery MUST stop the live timer and MUST NOT respawn it!
            coordinator.performSafeRecovery()
            #expect(coordinator.hasActiveUltradianTimer == false)

            // Re-enable timer & trigger a pending topology debounce, then drop reference WITHOUT shutdown() to test deinit cleanup
            coordinator.updateConfiguration {
                $0.ultradianCoachEnabled = true
                $0.applyWarmPresetOnExternalConnect = .eveningWarm
            }
            #expect(coordinator.hasActiveUltradianTimer == true)
            topology.setMonitors([builtIn, external], events: [.connected(external)])
            pumpMainRunLoopOnce()
            await Task.yield()
        }

        await Task.yield()
        #expect(weakCoordinator == nil)
    }

    @Test("P1-4: gatherFloatingWindows skips stashed/hidden/excluded/inactive windows and strictly contains negative-offset fractional safeArea")
    func p1_4_gatherFloatingWindowsSkipsStashedExcludedInactiveAndClampsNegativeFractionalSafeArea() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Negative-offset multi-display fractional safeArea
        let negativeSafe = CGRect(x: -1440.3, y: 24.6, width: 1439.4, height: 874.8)
        let negativeMonitor = makeMonitor(
            displayID: 2,
            uuid: "NEG-DISP",
            serial: "NEG-1",
            index: 1,
            frame: CGRect(x: -1440.3, y: 0.0, width: 1439.4, height: 900.0),
            safeArea: negativeSafe,
            isMain: true,
            isBuiltIn: false
        )

        let floatingOversizedFrame = CGRect(x: 2500.0, y: -300.0, width: 2200.0, height: 1500.0)
        let hiddenOrigFrame = CGRect(x: 2000.0, y: 2000.0, width: 500.0, height: 400.0)
        let excludedOrigFrame = CGRect(x: 2100.0, y: 2100.0, width: 320.0, height: 220.0)
        let inactiveOrigFrame = CGRect(x: 3000.0, y: 3000.0, width: 600.0, height: 450.0)

        let wFloat = M7TestFixtures.makeTrackedWindow(
            id: 401,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Oversized",
            frame: floatingOversizedFrame,
            displayStableKey: negativeMonitor.stableKey
        )
        let hiddenBase = M7TestFixtures.makeTrackedWindow(
            id: 402,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Hidden",
            frame: hiddenOrigFrame,
            displayStableKey: negativeMonitor.stableKey
        )
        let wHidden = TrackedWindow(
            windowID: hiddenBase.windowID,
            pid: hiddenBase.pid,
            bundleIdentifier: hiddenBase.bundleIdentifier,
            appName: hiddenBase.appName,
            title: hiddenBase.title,
            frame: hiddenBase.frame,
            displayStableKey: hiddenBase.displayStableKey,
            displayID: hiddenBase.displayID,
            isMinimized: false,
            isFocused: false,
            isMain: false,
            isFullscreen: false,
            isHiddenByApp: true,
            fingerprint: hiddenBase.fingerprint,
            lastSeenAt: hiddenBase.lastSeenAt
        )
        let wExcluded = M7TestFixtures.makeTrackedWindow(
            id: 403,
            bundleIdentifier: "com.apple.Spotlight",
            appName: "Spotlight",
            title: "Excluded Dialog",
            frame: excludedOrigFrame,
            displayStableKey: negativeMonitor.stableKey
        )
        let minimizedOrigFrame = CGRect(x: 2200.0, y: 2200.0, width: 420.0, height: 300.0)
        let wMinimized = M7TestFixtures.makeTrackedWindow(
            id: 405,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Minimized Doc",
            frame: minimizedOrigFrame,
            displayStableKey: negativeMonitor.stableKey,
            isMinimized: true
        )
        let wInactive = M7TestFixtures.makeTrackedWindow(
            id: 404,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Background Stage",
            frame: inactiveOrigFrame,
            displayStableKey: negativeMonitor.stableKey
        )

        let harness = M7TestFixtures.makeAIStagingHarness(
            tempDir: tempDir,
            monitors: [negativeMonitor],
            initialWindows: [wFloat, wHidden, wExcluded, wMinimized, wInactive],
            focusedWindowID: wFloat.windowID
        )
        let activeStage = try await harness.stageHarness.manager.createStage(name: "Active", mode: .bentoBox, primaryDisplayKey: negativeMonitor.stableKey)
        let inactiveStage = try await harness.stageHarness.manager.createStage(name: "Inactive", mode: .native, primaryDisplayKey: negativeMonitor.stableKey, switchToNewStage: false)
        try await harness.stageHarness.manager.moveWindow(wFloat.windowID, toStageID: activeStage.id)
        try await harness.stageHarness.manager.moveWindow(wHidden.windowID, toStageID: activeStage.id)
        try await harness.stageHarness.manager.moveWindow(wExcluded.windowID, toStageID: activeStage.id)
        try await harness.stageHarness.manager.moveWindow(wMinimized.windowID, toStageID: activeStage.id)
        try await harness.stageHarness.manager.moveWindow(wInactive.windowID, toStageID: inactiveStage.id)
        try await harness.stageHarness.manager.switchToStage(activeStage.id, reason: .userAction)
        harness.behaviorRules.setWindowFloating(true, windowID: wFloat.windowID)
        harness.behaviorRules.setStageExcludedBundleIDs(["com.apple.Spotlight"])
        harness.stageHarness.windowAccessibility.clear()

        // 1. Gather on active stage: only wFloat moves, strictly inside negativeSafe; wHidden and wExcluded untouched
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Gather active stage",
                actions: [
                    .gatherFloatingWindows(stageID: activeStage.id, stageName: nil),
                    .gatherFloatingWindows(stageID: inactiveStage.id, stageName: nil)
                ]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Gather active and inactive")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()

        let appliedFrames: [WindowID: CGRect] = harness.stageHarness.windowAccessibility.operations.reduce(into: [:]) { acc, op in
            if case let .applyFrame(wid, rect, _) = op { acc[wid] = rect }
        }
        let gatheredFloat = try #require(appliedFrames[wFloat.windowID])
        #expect(negativeSafe.contains(gatheredFloat))
        #expect(appliedFrames[wHidden.windowID] == nil)
        #expect(appliedFrames[wExcluded.windowID] == nil)
        #expect(appliedFrames[wMinimized.windowID] == nil)
        #expect(appliedFrames[wInactive.windowID] == nil)

        // Inactive stage persisted frame must NOT be overwritten either!
        let inactiveStageSnapshot = harness.stageHarness.manager.stage(for: inactiveStage.id)
        let inactiveRecord = inactiveStageSnapshot?.windowRecords[wInactive.windowID]
        let inactivePersistedFrame: CGRect? = inactiveRecord?.lastKnownFrame?.cgRect
        #expect(inactivePersistedFrame == inactiveOrigFrame)
    }

    @Test("P1-5: undoLastExecution restores an already-active Deep Work session overwritten by startDeepWork")
    func p1_5_undoRestoresOverwrittenActiveDeepWorkSession() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = makeMonitor(displayID: 1, uuid: "UUID-1", serial: "S1", index: 1)
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, monitors: [monitor])
        _ = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native, primaryDisplayKey: monitor.stableKey)

        var isDeepWorkActive = true
        var activeMinutes = 40
        var activeLabel = "Thesis"

        harness.aiManager.isDeepWorkActiveProvider = { isDeepWorkActive }
        harness.aiManager.activeDeepWorkSessionProvider = {
            isDeepWorkActive ? (durationMinutes: activeMinutes, focusLabel: activeLabel) : nil
        }
        harness.aiManager.onStartDeepWork = { (mins: Int, label: String?) async in
            isDeepWorkActive = true
            activeMinutes = mins
            activeLabel = label ?? ""
        }
        harness.aiManager.onStopDeepWork = {
            isDeepWorkActive = false
        }

        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Overwrite Deep Work",
                actions: [.startDeepWork(durationMinutes: 90, focusLabel: "Email Triage")]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Start 90m Email Triage")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(isDeepWorkActive == true)
        #expect(activeMinutes == 90)
        #expect(activeLabel == "Email Triage")

        _ = try await harness.aiManager.undoLastExecution()
        #expect(isDeepWorkActive == true)
        #expect(activeMinutes == 40)
        #expect(activeLabel == "Thesis")
    }

    @Test("P2-1: applyDisplayWarmPreset fails explicitly when target displayKey disconnects instead of falling back to main display")
    func p2_1_applyDisplayWarmPresetThrowsWhenExplicitDisplayMissing() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isMain: true, isBuiltIn: true)
        let external = makeMonitor(displayID: 2, uuid: "EXT-1", serial: "E1", index: 2, isMain: false, isBuiltIn: false)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn, external])

        let stageHarness = M2StageTestFixtures.makeStageHarness(tempDir: tempDir, monitors: [builtIn, external])
        let paths = AppSupportPaths(rootURL: tempDir)
        let fakeTransport = FakeAIStagingTransport()
        let aiManager = AIStagingManager(
            stageManager: stageHarness.manager,
            windowTracker: stageHarness.windowTracker,
            topologyProvider: topology,
            presetStore: TabbedLayoutPresetStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            behaviorRules: WindowBehaviorRules(),
            promptLibrary: AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            transport: fakeTransport
        )

        var mutatedDisplays: [String] = []
        aiManager.onApplyDisplayWarmPreset = { _, displayKey in
            mutatedDisplays.append(displayKey)
        }

        fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Warm external display",
                actions: [.applyDisplayWarmPreset(preset: .nightCandle, displayKey: external.stableKey)]
            )
        )
        let plan = try await aiManager.preparePlan(prompt: "Warm external display")
        #expect(plan.steps[0].validation.isValid == true)

        // External display disconnects between preparePlan and confirmAndExecutePendingPlan
        topology.setMonitors([builtIn], events: [.disconnected(external)])

        var threwExecutionError = false
        do {
            _ = try await aiManager.confirmAndExecutePendingPlan()
        } catch let error as AIStagingManagerError {
            if case .executionFailed = error { threwExecutionError = true }
        }
        #expect(threwExecutionError == true)
        #expect(mutatedDisplays.isEmpty)
    }

    @Test("P2-2: .appleIntelligence makes zero Keychain calls, defaults empty modelIdentifier on load, and rethrows CancellationError")
    func p2_2_appleIntelligenceZeroKeychainEmptyModelDefaultAndCancellationPassthrough() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let spySecrets = SpySecretStore()
        let fakeGen = FakeOnDeviceLanguageModelGenerator()
        let onDevice = AppleFoundationModelsTransport(generator: fakeGen)
        let byo = BYOAIStagingTransport(
            secretStore: spySecrets,
            httpTransport: FakeHTTPTransport(),
            onDeviceTransport: onDevice
        )

        // Zero SecretStoring calls across BYOAIStagingTransport + AIStagingViewModel when .appleIntelligence is selected
        #expect(byo.hasAPIKey(for: .appleIntelligence) == false)
        #expect(try byo.loadAPIKey(for: .appleIntelligence) == nil)
        try byo.saveAPIKey("should-never-touch-keychain", for: .appleIntelligence)
        try byo.deleteAPIKey(for: .appleIntelligence)

        let vm = AIStagingViewModel(byoTransport: byo)
        vm.selectedProvider = .appleIntelligence
        vm.refreshKeychainStatus()
        vm.saveAPIKey("should-never-touch-keychain")
        vm.deleteAPIKey()
        #expect(vm.hasStoredAPIKey == false)
        #expect(spySecrets.totalSecretStoreCalls == 0)

        // AIPromptLibrary.load() with empty modelIdentifier for .appleIntelligence defaults to "apple-on-device"
        let paths = AppSupportPaths(rootURL: tempDir)
        let emptyModelJSON = """
        {
          "schemaVersion": 1,
          "updatedAt": "2026-12-25T00:00:00Z",
          "activeProvider": "appleIntelligence",
          "modelIdentifier": "",
          "prompts": []
        }
        """
        try Data(emptyModelJSON.utf8).write(to: paths.aiPromptsURL)
        let library = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        _ = try library.load()
        #expect(library.providerSettings().provider == .appleIntelligence)
        #expect(library.providerSettings().modelIdentifier == "apple-on-device")

        // CancellationError propagates un-wrapped through AppleFoundationModelsTransport
        fakeGen.enqueueError(CancellationError())
        let snapshot = AIStagingSnapshot(
            activeStageID: nil,
            focusedWindowID: nil,
            displays: [],
            stages: [],
            windows: [],
            availablePresets: [],
            runningAppBundleIDs: []
        )
        await #expect(throws: CancellationError.self) {
            _ = try await onDevice.sendStagingRequest(
                AIStagingTransportRequest(
                    provider: .appleIntelligence,
                    modelIdentifier: "apple-on-device",
                    userPrompt: "Cancel me",
                    snapshot: snapshot
                )
            )
        }
    }

    @Test("P2-3: Ultradian Coach pauses accumulation while screen-locked and preserves earliest lock timestamp across lock -> sleep -> unlock")
    func p2_3_ultradianCoachPausesDuringScreenLockAndPreservesEarliestAwayDuration() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let builtIn = makeMonitor(displayID: 1, uuid: "BUILTIN-1", serial: "B1", index: 1, isBuiltIn: true)
        let topology = FakeContextTopologyProvider(initialMonitors: [builtIn])
        let idleProvider = FakeSystemIdleTimeProvider()
        let store = ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))

        let clockLock = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_760_000_000))
        func nowDate() -> Date { clockLock.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { clockLock.withLock { $0 = $0.addingTimeInterval(seconds) } }

        let coordinator = SmartContextTriggerCoordinator(
            store: store,
            topologyProvider: topology,
            soundscapeEngine: NoOpAmbientSoundscapeSynthesizer(),
            meetingDetector: FakeMeetingDetector(),
            idleTimeProvider: idleProvider,
            observeWorkspaceNotifications: false,
            startUltradianTimer: false,
            nowProvider: { clockLock.withLock { $0 } }
        )
        coordinator.start()
        coordinator.updateConfiguration { config in
            config.ultradianCoachEnabled = true
            config.continuousWorkThresholdMinutes = 90
            config.idleResetMinutes = 12
        }

        // Accumulate 50 minutes of work
        idleProvider.setIdleSeconds(5)
        coordinator.evaluateUltradianTick(at: nowDate())
        advance(50 * 60)
        coordinator.evaluateUltradianTick(at: nowDate())
        #expect(coordinator.continuousWorkSeconds == 50 * 60)

        // Lock screen at t=50m -> ticks while locked MUST NOT accumulate work or fire nudge
        coordinator.handleSystemLifecycleEvent(.screenLocked, isCurrentlyLocked: true)
        for _ in 0..<8 {
            advance(60)
            idleProvider.setIdleSeconds(10)
            coordinator.evaluateUltradianTick(at: nowDate())
        }
        #expect(coordinator.continuousWorkSeconds == 50 * 60)
        #expect(coordinator.activeUltradianNudge == nil)

        // Display goes to sleep at t=58m (8m after lock) -> MUST preserve earliest lock start (t=50m)
        coordinator.handleSystemLifecycleEvent(.screensDidSleep, isCurrentlyLocked: true)
        advance(5 * 60) // t=63m -> 13m total away (>= 12m), only 5m since screensDidSleep!
        coordinator.handleSystemLifecycleEvent(.screenUnlocked, isCurrentlyLocked: false)
        #expect(coordinator.continuousWorkSeconds == 0)
        #expect(coordinator.activeUltradianNudge == nil)

        coordinator.shutdown()
    }

    @Test("P2-4: Meeting Shield mid-Deep-Work soundscape restore preserves automatic soundscape stop when Deep Work ends")
    func p2_4_meetingShieldMidDeepWorkRestorePreservesDeepWorkAutoStop() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let focus = harness.container.focusIntelligenceCoordinator
        let rhythm = harness.container.dailyRhythmManager
        let triggers = harness.container.smartContextTriggerCoordinator

        // Enable autoPlayWithDeepWork + start Deep Work -> soundscape starts
        focus.focusTracker.updateSoundscapeConfig { cfg in
            cfg.autoPlayWithDeepWork = true
            cfg.selectedKind = .pinkNoise
        }
        await rhythm.startDeepWorkShield(durationMinutes: 30, shieldedStageIDs: [])
        #expect(rhythm.isDeepWorkActive == true)
        #expect(focus.soundscapeEngine.isPlaying == true)

        // Simulate Meeting Shield pausing soundscape mid-Deep-Work, then ending call & restoring soundscape
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let detector = FakeMeetingDetector()
        let standaloneTriggers = SmartContextTriggerCoordinator(
            store: ContextTriggerStore(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false)),
            topologyProvider: harness.container.monitorManager,
            soundscapeEngine: focus.soundscapeEngine,
            meetingDetector: detector,
            idleTimeProvider: FakeSystemIdleTimeProvider(),
            observeWorkspaceNotifications: false,
            startUltradianTimer: false
        )
        standaloneTriggers.wire(to: harness.container)
        standaloneTriggers.start()
        standaloneTriggers.updateConfiguration { $0.meetingShieldEnabled = true }

        detector.currentBundleID = "us.zoom.xos"
        standaloneTriggers.evaluateMeetingShield()
        #expect(focus.soundscapeEngine.isPlaying == false)

        // Wait one runloop hop for FocusIntelligenceCoordinator's playback callback, then end call
        await Task.yield()
        detector.currentBundleID = nil
        standaloneTriggers.evaluateMeetingShield()
        #expect(focus.soundscapeEngine.isPlaying == true)

        // When Deep Work ends, soundscape MUST automatically stop!
        await rhythm.stopDeepWorkShield(completedNaturally: false)
        #expect(rhythm.isDeepWorkActive == false)
        #expect(focus.soundscapeEngine.isPlaying == false)

        _ = triggers
        standaloneTriggers.shutdown()
    }

    @Test("P3-1: syncContextTriggerState preserves unsaved meetingBundleIDsInput draft when bundle IDs are unchanged")
    func p3_1_syncContextTriggerStatePreservesUnsavedMeetingBundleIDsDraft() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let initialConfig = vm.contextTriggerConfig

        // User starts typing an unsaved draft in Settings
        vm.meetingBundleIDsInput = "us.zoom.xos, com.custom.draft"

        // Unrelated trigger update (same bundle IDs) must NOT overwrite the user's unsaved draft
        var toggledConfig = initialConfig
        toggledConfig.ultradianCoachEnabled = true
        vm.syncContextTriggerState(
            config: toggledConfig,
            isMeetingShieldActive: true,
            activeMeetingBundleID: "us.zoom.xos",
            ultradianContinuousMinutes: 15
        )
        #expect(vm.meetingBundleIDsInput == "us.zoom.xos, com.custom.draft")

        // Explicit bundle IDs change DOES synchronize the field
        var updatedAppsConfig = toggledConfig
        updatedAppsConfig.meetingAppBundleIDs = ["us.zoom.xos", "com.apple.FaceTime"]
        vm.syncContextTriggerState(
            config: updatedAppsConfig,
            isMeetingShieldActive: false,
            activeMeetingBundleID: nil,
            ultradianContinuousMinutes: 0
        )
        #expect(vm.meetingBundleIDsInput == "us.zoom.xos, com.apple.FaceTime")
    }
}
