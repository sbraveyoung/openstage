@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageUI
import AppKit
import Foundation
import SwiftUI
import Testing

@Suite("M7 Feature #36D — AIStagingPanelController, AIStagingViewModel & Glass View")
struct AIStagingPanelAndViewTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-ai-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AIStagingPanelController creates key-capable glass panel, honors fallback flag, and tears down without retain cycles")
    @MainActor
    func panelLifecycleAndZeroRetainCycle() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 801, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        _ = try await harness.stageHarness.manager.createStage(name: "Work", mode: .native)

        weak var weakController: AIStagingPanelController?
        weak var weakPanel: AIStagingGlassPanel?

        do {
            let controller = AIStagingPanelController(
                manager: harness.aiManager,
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true
            )
            weakController = controller

            let panel = controller.show(initialPrompt: "Arrange @stage:Work")
            weakPanel = panel

            #expect(controller.isVisible == true)
            #expect(panel.canBecomeKey == true)
            #expect(panel.canBecomeMain == false)
            #expect(panel.glassView.activeBackend == .visualEffect)
            #expect(controller.viewModel.promptText == "Arrange @stage:Work")

            controller.toggle()
            #expect(controller.isVisible == false)
            controller.toggle()
            #expect(controller.isVisible == true)

            // Hosting AIStagingView layout check
            let hosting = NSHostingView(rootView: AIStagingView(viewModel: controller.viewModel))
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
            hosting.layoutSubtreeIfNeeded()

            controller.teardown()
            #expect(controller.activePanel == nil)
            #expect(controller.isVisible == false)
        }

        // Allow main runloop / autorelease cleanup
        await Task.yield()
        #expect(weakController == nil)
        #expect(weakPanel == nil)
    }

    @Test("AIStagingViewModel manages @ autocomplete, prompt templates, Keychain API key, and Confirm/Undo flow")
    @MainActor
    func viewModelWorkflows() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 901, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Guide")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Reading", mode: .native)

        let http = FakeHTTPTransport()
        let byoTransport = BYOAIStagingTransport(secretStore: harness.secretStore, httpTransport: http)
        let managerWithBYO = AIStagingManager(
            stageManager: harness.stageHarness.manager,
            windowTracker: harness.stageHarness.windowTracker,
            topologyProvider: harness.stageHarness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules,
            promptLibrary: harness.promptLibrary,
            transport: byoTransport,
            appLauncher: harness.fakeAppLauncher,
            windowMiniaturizer: harness.stageHarness.miniaturizer
        )

        let controller = AIStagingPanelController(
            manager: managerWithBYO,
            byoTransport: byoTransport,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let vm = controller.viewModel
        #expect(vm.prompts.count == 4)
        #expect(vm.hasStoredAPIKey == false)

        // Keychain API key save & delete via ViewModel
        vm.selectProvider(.openAI)
        vm.saveAPIKey("sk-viewmodel-secret")
        #expect(vm.hasStoredAPIKey == true)
        #expect(try byoTransport.loadAPIKey(for: .openAI) == "sk-viewmodel-secret")

        // Prompt template selection & custom save
        vm.selectPromptTemplate(vm.prompts[0])
        #expect(vm.promptText == vm.prompts[0].userPrompt)
        vm.saveCustomPrompt(name: "My Custom Flow")
        #expect(vm.prompts.count == 5)

        // @ Mention autocomplete and insertion
        vm.updatePromptText("Move @app:Saf", cursorUTF16Offset: "Move @app:Saf".utf16.count)
        #expect(vm.mentionSuggestions.count == 1)
        if let first = vm.mentionSuggestions.first {
            vm.insertMentionSuggestion(first)
        }
        #expect(vm.promptText.contains("@app:Safari"))

        // Submit -> Review -> Confirm -> Undo via ViewModel
        try http.enqueueResponse(
            jsonObject: [
                "choices": [
                    ["message": ["content": "{\"summary\":\"Rename stage\",\"actions\":[{\"type\":\"renameStage\",\"stageID\":\"\(s1.id.rawValue.uuidString)\",\"newName\":\"Docs\"}]}"]]
                ]
            ]
        )
        let plan = await vm.submitPrompt()
        #expect(plan?.steps.count == 1)
        #expect(vm.pendingPlan != nil)

        let execResult = await vm.confirmPlan()
        #expect(execResult?.executedSteps.count == 1)
        #expect(vm.canUndo == true)
        #expect(harness.stageHarness.manager.stage(for: s1.id)?.name == "Docs")

        let undoResult = await vm.undoLastExecution()
        #expect(undoResult?.restoredStageCount == 1)
        #expect(vm.canUndo == false)
        #expect(harness.stageHarness.manager.stage(for: s1.id)?.name == "Reading")

        vm.deleteAPIKey()
        #expect(vm.hasStoredAPIKey == false)
    }

    @Test("Rapid re-submit cancels superseded request without clobbering newer generating or reviewing state")
    @MainActor
    func rapidResubmitCancellationDoesNotOverwriteNewerRequest() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 951, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)

        let controller = AIStagingPanelController(
            manager: harness.aiManager,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let plan1 = AIStagingPlanPayload(
            summary: "Stale Plan 1",
            actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "WrongName")]
        )
        let plan2 = AIStagingPlanPayload(
            summary: "Fresh Plan 2",
            actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "RightName")]
        )
        harness.fakeTransport.setGateEnabled(true)
        harness.fakeTransport.enqueuePlan(plan1)
        harness.fakeTransport.enqueuePlan(plan2)

        controller.viewModel.updatePromptText("First prompt")
        controller.launchSubmitTask()
        await harness.fakeTransport.waitUntilRequestCount(1)
        #expect(harness.aiManager.phase == .generating)
        #expect(controller.viewModel.isGenerating == true)

        controller.viewModel.updatePromptText("Second prompt")
        controller.launchSubmitTask()
        await harness.fakeTransport.waitUntilRequestCount(2)

        // Release cancelled Request 1 first; Request 2 must stay in .generating with zero errorMessage.
        harness.fakeTransport.releaseGate(at: 0)
        await Task.yield()
        #expect(harness.aiManager.phase == .generating)
        #expect(controller.viewModel.isGenerating == true)
        #expect(controller.viewModel.errorMessage == nil)

        // Release Request 2; plan2 must become the active review plan cleanly.
        harness.fakeTransport.releaseGate(at: 1)
        await controller.waitForPendingTasks()

        if case let .reviewing(review) = harness.aiManager.phase {
            #expect(review.summary == "Fresh Plan 2")
        } else {
            Issue.record("Expected .reviewing(plan2), got \(harness.aiManager.phase)")
        }
        #expect(controller.viewModel.pendingPlan?.summary == "Fresh Plan 2")
        #expect(controller.viewModel.isGenerating == false)
        #expect(controller.viewModel.errorMessage == nil)
    }

    @Test("Out-of-order late preparePlan response never overwrites newer reviewing plan")
    @MainActor
    func outOfOrderStalePreparePlanResponseIgnored() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 961, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)

        let plan1 = AIStagingPlanPayload(
            summary: "Stale Plan 1",
            actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "Stale")]
        )
        let plan2 = AIStagingPlanPayload(
            summary: "Latest Plan 2",
            actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "Latest")]
        )
        harness.fakeTransport.setGateEnabled(true)
        harness.fakeTransport.enqueuePlan(plan1)
        harness.fakeTransport.enqueuePlan(plan2)

        let task1 = Task { @MainActor in
            try await harness.aiManager.preparePlan(prompt: "First")
        }
        await harness.fakeTransport.waitUntilRequestCount(1)

        let task2 = Task { @MainActor in
            try await harness.aiManager.preparePlan(prompt: "Second")
        }
        await harness.fakeTransport.waitUntilRequestCount(2)

        // Complete Request 2 first.
        harness.fakeTransport.releaseGate(at: 1)
        let result2 = try await task2.value
        #expect(result2.summary == "Latest Plan 2")
        #expect(harness.aiManager.pendingPlan?.summary == "Latest Plan 2")

        // Now Request 1 arrives late (even without Task cancellation). It must NOT overwrite plan2.
        harness.fakeTransport.releaseGate(at: 0)
        do {
            _ = try await task1.value
            Issue.record("Expected superseded preparePlan to throw CancellationError")
        } catch {
            #expect(error is CancellationError)
        }

        if case let .reviewing(activeReview) = harness.aiManager.phase {
            #expect(activeReview.summary == "Latest Plan 2")
        } else {
            Issue.record("Expected .reviewing(plan2), got \(harness.aiManager.phase)")
        }
        #expect(harness.aiManager.pendingPlan?.summary == "Latest Plan 2")
    }

    @Test("Synchronous cancelPlan immediately after launchSubmitTask cancels queued submit task before execution")
    @MainActor
    func synchronousCancelPlanCancelsQueuedSubmitTask() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 971, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)

        let controller = AIStagingPanelController(
            manager: harness.aiManager,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let plan = AIStagingPlanPayload(
            summary: "ShouldBeCancelled",
            actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "ShouldNotApply")]
        )
        harness.fakeTransport.enqueuePlan(plan)

        controller.viewModel.updatePromptText("Rename @stage:Main")
        controller.launchSubmitTask()
        controller.viewModel.cancelPlan()

        await controller.waitForPendingTasks()
        await Task.yield()

        #expect(harness.fakeTransport.recordedRequests.isEmpty)
        #expect(harness.aiManager.phase == .idle)
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(controller.viewModel.pendingPlan == nil)
        #expect(controller.viewModel.isGenerating == false)
        #expect(controller.viewModel.errorMessage == nil)
    }
}
