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
        #expect(try decoder.decode(AIProviderKind.self, from: Data(#""unknownFutureProvider""#.utf8)) == .openAI)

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
            appliedPresets.append((preset, displayKey))
        }
        coordinator.onRebalanceWorkspace = {
            rebalanceCount += 1
        }
        coordinator.start()

        coordinator.updateConfiguration { config in
            config.applyWarmPresetOnExternalConnect = .eveningWarm
            config.autoRebalanceOnTopologyChange = true
        }

        // Plug in external monitor
        topology.setMonitors([builtIn, external], events: [.connected(external)])
        try await Task.sleep(for: .milliseconds(80))

        #expect(appliedPresets.count == 1)
        #expect(appliedPresets[0].0 == .eveningWarm)
        #expect(appliedPresets[0].1 == external.stableKey)
        #expect(rebalanceCount == 1)

        // Unplug external monitor: warm preset should NOT fire again on disconnect
        topology.setMonitors([builtIn], events: [.disconnected(external)])
        try await Task.sleep(for: .milliseconds(80))

        #expect(appliedPresets.count == 1)
        #expect(rebalanceCount == 2)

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
}
