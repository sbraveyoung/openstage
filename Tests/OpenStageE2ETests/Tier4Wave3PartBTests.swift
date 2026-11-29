import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 4 Real-World Application Scenarios (Wave 3 Part B: T4-SC-06..07)")
struct Tier4Wave3PartBTests {

    // MARK: - T4-SC-06: Automated App Routing, Exclusions & Custom User Action Pipeline

    @Test("T4-SC-06: AppRoutingRuleStore regex routing, PopupApps/StageExcludedApps/TileIgnoredApps exclusions, BSP tiling, and 4-type UserAction pipeline via HotkeyRouter & URLSchemeRouter")
    @MainActor
    func automatedAppRoutingExclusionsAndUserActionPipeline() async throws {
        let harness = E2EM7Harness(prefix: "t4sc06")
        defer { harness.teardown() }

        let monitor = try #require(harness.monitors.first)
        try await harness.bootstrap()

        let initialStage = try #require(harness.stageManager.activeStage)
        let opsStage = try await harness.stageManager.createStage(
            name: "Ops",
            mode: .bentoBox,
            primaryDisplayKey: monitor.stableKey,
            isPinned: false,
            switchToNewStage: false
        )

        // 1. Configure AppRoutingRuleStore (Terminal ".*Logs.*" -> "Ops", .bentoBox),
        //    PopupApps (1Password), StageExcludedApps (Finder), and TileIgnoredApps (Calculator).
        try harness.ruleStore.upsertRule(
            AppRoutingRule(
                bundleIdentifier: "com.apple.Terminal",
                titleRegex: ".*Logs.*",
                targetStageName: "Ops",
                preferredMode: .bentoBox
            )
        )
        try harness.popupApps.add(bundleIdentifier: "com.1password.1password")
        try harness.stageExcludedApps.add(bundleIdentifier: "com.apple.finder")
        try harness.tileIgnoredApps.add(bundleIdentifier: "com.apple.calculator")

        let wSafari = E2ELayoutFixtures.makeTrackedWindow(
            id: 4601,
            pid: 8601,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Ops Runbook",
            frame: CGRect(x: 40, y: 60, width: 640, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wTerminalLogs = E2ELayoutFixtures.makeTrackedWindow(
            id: 4602,
            pid: 8602,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Production Logs - tail -f",
            frame: CGRect(x: 80, y: 80, width: 720, height: 520),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wTerminalShell = E2ELayoutFixtures.makeTrackedWindow(
            id: 4603,
            pid: 8603,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Local Zsh",
            frame: CGRect(x: 160, y: 120, width: 680, height: 480),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let w1Password = E2ELayoutFixtures.makeTrackedWindow(
            id: 4604,
            pid: 8604,
            bundleIdentifier: "com.1password.1password",
            appName: "1Password",
            title: "1Password Mini",
            frame: CGRect(x: 740, y: 200, width: 420, height: 320),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wFinder = E2ELayoutFixtures.makeTrackedWindow(
            id: 4605,
            pid: 8605,
            bundleIdentifier: "com.apple.finder",
            appName: "Finder",
            title: "Macintosh HD",
            frame: CGRect(x: 240, y: 180, width: 760, height: 520),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wCalculator = E2ELayoutFixtures.makeTrackedWindow(
            id: 4606,
            pid: 8606,
            bundleIdentifier: "com.apple.calculator",
            appName: "Calculator",
            title: "Calculator",
            frame: CGRect(x: 1120, y: 200, width: 260, height: 380),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        let allWindows = [wSafari, wTerminalLogs, wTerminalShell, w1Password, wFinder, wCalculator]
        harness.fakeBridge.configure { state in
            for win in allWindows {
                state.windowSpaces[win.windowID] = [1]
                state.windowAlphas[win.windowID] = 1.0
            }
        }

        // Verify Stage policy vs layout rules before tracker reconciliation.
        #expect(harness.stagePolicy.shouldManageWindow(wSafari) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wTerminalLogs) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wTerminalShell) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wCalculator) == true)
        #expect(harness.stagePolicy.shouldManageWindow(w1Password) == false)
        #expect(harness.stagePolicy.shouldManageWindow(wFinder) == false)

        harness.windowTracker.setWindows(allWindows, focusedWindowID: wSafari.windowID)
        await harness.stageManager.waitForPendingTrackerEvents()

        // Verify regex routing: matching Terminal routes to "Ops" (.bentoBox); non-matching Terminal stays in Stage 1.
        #expect(harness.stageManager.stageContaining(windowID: wTerminalLogs.windowID)?.id == opsStage.id)
        let routingDecision = harness.ruleStore.match(trackedWindow: wTerminalLogs, stages: harness.stageManager.stages)
        #expect(routingDecision?.resolvedStageID == opsStage.id)
        #expect(routingDecision?.preferredMode == .bentoBox)
        #expect(harness.ruleStore.match(trackedWindow: wTerminalShell, stages: harness.stageManager.stages) == nil)

        #expect(harness.stageManager.stageContaining(windowID: wSafari.windowID)?.id == initialStage.id)
        #expect(harness.stageManager.stageContaining(windowID: wTerminalShell.windowID)?.id == initialStage.id)
        #expect(harness.stageManager.stageContaining(windowID: wCalculator.windowID)?.id == initialStage.id)
        #expect(harness.stageManager.stageContaining(windowID: w1Password.windowID) == nil)
        #expect(harness.stageManager.stageContaining(windowID: wFinder.windowID) == nil)

        // Verify WindowBehaviorRules classifications for 1Password (Popup), Finder (StageExcluded), and Calculator (TileIgnored).
        let popupDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w1Password),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )
        #expect(popupDecision.disposition == .exclude)
        #expect(popupDecision.isTileEligible == false)

        let calcDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wCalculator),
            stageMode: .native,
            displayStableKey: monitor.stableKey
        )
        #expect(calcDecision.disposition == .ignoreTile)
        #expect(calcDecision.isTileEligible == false)

        // 2. Run BSP tile while all apps are active: Calculator must be ignored by BSP while Safari & Local Zsh tile cleanly.
        let stage1Candidates = [wSafari, wTerminalShell, wCalculator, w1Password, wFinder].map {
            WindowLayoutCandidate(trackedWindow: $0)
        }
        let tileEngine = TileEngine()
        let bspPlanner = AutoBSPPlanner(engine: tileEngine)
        let bspTree = bspPlanner.reconcile(
            existing: TileTreeRoot(stageID: initialStage.id, displayStableKey: monitor.stableKey),
            candidates: stage1Candidates,
            eligibility: harness.behaviorRules,
            stageMode: .native,
            safeArea: monitor.safeAreaFrame
        )
        #expect(Set(bspTree.allWindowIDs) == Set([wSafari.windowID, wTerminalShell.windowID]))
        #expect(bspTree.allWindowIDs.contains(wCalculator.windowID) == false)
        #expect(bspTree.allWindowIDs.contains(w1Password.windowID) == false)
        #expect(bspTree.allWindowIDs.contains(wFinder.windowID) == false)

        let bspFrames = tileEngine.resolveFrames(tree: bspTree, in: monitor.safeAreaFrame)
        let bspMutations = bspFrames.keys
            .sorted { $0.rawValue < $1.rawValue }
            .compactMap { wid in bspFrames[wid].map { WindowFrameMutation(windowID: wid, frame: $0, animated: false) } }
        _ = try await harness.frameApplier.applyBatchFrames(bspMutations)

        let tiledSafariFrame = try #require(harness.frameApplier.latestFramesByWindow[wSafari.windowID])
        let tiledShellFrame = try #require(harness.frameApplier.latestFramesByWindow[wTerminalShell.windowID])
        #expect(monitor.safeAreaFrame.contains(tiledSafariFrame))
        #expect(monitor.safeAreaFrame.contains(tiledShellFrame))
        #expect(tiledSafariFrame.intersects(tiledShellFrame) == false)
        #expect(harness.frameApplier.latestFramesByWindow[wCalculator.windowID] == nil)

        // 3. Switch stages while all apps are active: Stage 1 -> Ops -> Stage 1.
        //    Calculator is Stage-managed (stashed with Stage 1); 1Password & Finder are never stashed.
        let switchToOps = try await harness.stageManager.switchToStage(opsStage.id, reason: .userAction)
        if case let .switched(summary) = switchToOps {
            #expect(summary.stashedWindowCount == 3)
        } else {
            Issue.record("Expected .switched to Ops, got \(switchToOps)")
        }
        #expect(harness.stageManager.activeStageID == opsStage.id)

        let stashedOnOps = Set(try harness.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(stashedOnOps == Set([wSafari.windowID, wTerminalShell.windowID, wCalculator.windowID]))

        let skyLightOnOps = harness.fakeBridge.snapshot()
        #expect(skyLightOnOps.windowSpaces[w1Password.windowID] == [1])
        #expect(skyLightOnOps.windowSpaces[wFinder.windowID] == [1])
        #expect(skyLightOnOps.windowAlphas[w1Password.windowID] == 1.0)
        #expect(skyLightOnOps.windowAlphas[wFinder.windowID] == 1.0)

        _ = try await harness.stageManager.switchToStage(initialStage.id, reason: .userAction)
        #expect(harness.stageManager.activeStageID == initialStage.id)
        let stashedBackOnStage1 = try harness.stashJournal.pendingRescueEntries().map(\.windowID)
        #expect(stashedBackOnStage1 == [wTerminalLogs.windowID])

        let skyLightBackOnStage1 = harness.fakeBridge.snapshot()
        #expect(skyLightBackOnStage1.windowSpaces[wSafari.windowID] == [1])
        #expect(skyLightBackOnStage1.windowSpaces[wCalculator.windowID] == [1])
        #expect(skyLightBackOnStage1.windowSpaces[w1Password.windowID] == [1])
        #expect(skyLightBackOnStage1.windowSpaces[wFinder.windowID] == [1])

        // 4. Define 4-type UserActionLibrary pipeline (openApplication, openFile, command, shortcut)
        //    and persist/reload from user-actions.json.
        let runbookURL = harness.workspace.rootURL.appendingPathComponent("ops-runbook.md", isDirectory: false)
        try harness.workspace.writeRawData(Data("# Ops Runbook\n".utf8), to: runbookURL)

        let openAppAction = UserActionRecord(
            name: "Open Console",
            kind: .openApplication,
            target: "/System/Applications/Utilities/Console.app",
            arguments: ["--tail"]
        )
        let openFileAction = UserActionRecord(
            name: "Open Ops Runbook",
            kind: .openFile,
            target: runbookURL.path
        )
        let commandAction = UserActionRecord(
            name: "Run Health Echo",
            kind: .command,
            target: "/bin/echo",
            arguments: ["ops-pipeline-ok"],
            timeoutSeconds: 10.0
        )
        let shortcutAction = UserActionRecord(
            name: "Auto Tile Pipeline",
            kind: .shortcut,
            target: ShortcutAction.toggleAutoTile.rawValue,
            shortcutIdentifier: ShortcutAction.toggleAutoTile.rawValue
        )

        for action in [openAppAction, openFileAction, commandAction, shortcutAction] {
            try harness.userActionLibrary.upsertAction(action, persist: true)
        }

        let reloadedActions = UserActionLibrary(paths: harness.workspace.paths, durableFile: harness.workspace.durableFile)
        _ = try reloadedActions.load()
        #expect(reloadedActions.allActions().count == 4)
        #expect(Set(reloadedActions.allActions().map(\.kind)) == Set([.openApplication, .openFile, .command, .shortcut]))

        // 5. Trigger pipeline via HotkeyRouter AND URLSchemeRouter ("openstage://action/run?...").
        let (hotkeyStream, hotkeyContinuation) = AsyncStream<ShortcutAction>.makeStream()
        let pipelineBridge = ReentryGuardedPipelineBridge(
            triggerAction: .saveCurrentWorkspace,
            downstream: harness.actionDispatcher,
            onTrigger: { hotkeyContinuation.yield($0) }
        )
        let runner = UserActionRunner(
            library: harness.userActionLibrary,
            workspaceLauncher: harness.workspaceActionLauncher,
            processSupervisor: harness.processSupervisor,
            actionDispatcher: pipelineBridge,
            now: { harness.clock.now }
        )

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: pipelineBridge
        )
        defer { router.stop() }

        let pipelineCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_P), modifiers: [.control, .option])
        router.bind(pipelineCombo, to: .saveCurrentWorkspace)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        let disposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_P),
                modifiers: [.control, .option]
            )
        )
        #expect(disposition == .consume)

        var hotkeyIterator = hotkeyStream.makeAsyncIterator()
        let firedHotkey = await hotkeyIterator.next()
        #expect(firedHotkey == .saveCurrentWorkspace)

        let appResult = try await runner.run(id: openAppAction.id)
        #expect(appResult.kind == .openApplication)
        let fileResult = try await runner.run(id: openFileAction.id)
        #expect(fileResult.kind == .openFile)
        let cmdResult = try await runner.run(id: commandAction.id)
        #expect(cmdResult.kind == .command)

        let procResult = try #require(cmdResult.processResult)
        #expect(procResult.exitCode == 0)
        #expect(procResult.succeeded == true)
        #expect(procResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "ops-pipeline-ok")
        // Verify real UserActionProcessSupervisor reaped child PID with zero zombies / active processes.
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        // Trigger the 4th action (.shortcut) via URLSchemeRouter parsing openstage://action/run?id=...
        let urlRouter = URLSchemeRouter()
        let actionURL = try #require(URL(string: "openstage://action/run?id=\(shortcutAction.id.uuidString)"))
        let parsedRoute = try urlRouter.parse(actionURL)
        guard case let .runUserAction(id: parsedActionID, name: parsedActionName) = parsedRoute else {
            Issue.record("Expected .runUserAction route, got \(parsedRoute)")
            return
        }
        #expect(parsedActionID == shortcutAction.id)
        #expect(parsedActionName == nil)

        let namedURL = try #require(URL(string: "openstage://action/run?name=Auto%20Tile%20Pipeline"))
        #expect(try urlRouter.parse(namedURL) == .runUserAction(id: nil, name: "Auto Tile Pipeline"))

        let shortcutResult = try await runner.run(id: try #require(parsedActionID))
        #expect(shortcutResult.kind == .shortcut)
        #expect(shortcutResult.dispatchedShortcut == .toggleAutoTile)

        #expect(harness.workspaceActionLauncher.openAppCalls == [
            .init(target: "/System/Applications/Utilities/Console.app", arguments: ["--tail"])
        ])
        #expect(harness.workspaceActionLauncher.openFileCalls == [runbookURL.path])
        #expect(harness.actionDispatcher.dispatchedActions == [.toggleAutoTile])
        #expect(pipelineBridge.triggerInvocationCount == 1)

        // Confirm app-routing-rules.json persisted all routing + exclusion lists cleanly.
        let reloadedRules = AppRoutingRuleStore(paths: harness.workspace.paths, durableFile: harness.workspace.durableFile)
        _ = try reloadedRules.load()
        #expect(reloadedRules.allRules().count == 1)
        #expect(reloadedRules.popupBundleIDs() == ["com.1password.1password"])
        #expect(reloadedRules.stageExcludedBundleIDs() == ["com.apple.finder"])
        #expect(reloadedRules.tileIgnoredBundleIDs() == ["com.apple.calculator"])
    }

    // MARK: - T4-SC-07: AI-Assisted Workspace Reorganization with Review Gate & Atomic Undo

    @Test("T4-SC-07: AIStagingManager with 2-display 5-window snapshot, @-mentions, OpenAI & Claude payload modes, zero-mutation review gate, execution, and atomic undo")
    @MainActor
    func aiAssistedWorkspaceReorganizationWithReviewGateAndUndo() async throws {
        let (primaryMonitor, secondaryMonitor) = E2ELayoutFixtures.makeDualMonitorPair()

        let wXcodeFrame = CGRect(x: 30, y: 50, width: 820, height: 600)
        let wTerminalFrame = CGRect(x: 880, y: 50, width: 700, height: 480)
        let wSafariFrame = CGRect(x: 60, y: 120, width: 760, height: 540)
        let wNotesFrame = CGRect(x: 840, y: 120, width: 640, height: 500)
        let wPreviewFrame = CGRect(x: 1960, y: 50, width: 900, height: 700)

        let wXcode = E2ELayoutFixtures.makeTrackedWindow(
            id: 4701,
            pid: 8701,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "OpenStage.xcodeproj",
            frame: wXcodeFrame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID,
            isFocused: true
        )
        let wTerminal = E2ELayoutFixtures.makeTrackedWindow(
            id: 4702,
            pid: 8702,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build Logs",
            frame: wTerminalFrame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID
        )
        let wSafari = E2ELayoutFixtures.makeTrackedWindow(
            id: 4703,
            pid: 8703,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Swift Forums",
            frame: wSafariFrame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID
        )
        let wNotes = E2ELayoutFixtures.makeTrackedWindow(
            id: 4704,
            pid: 8704,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Architecture",
            frame: wNotesFrame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID
        )
        let wPreview = E2ELayoutFixtures.makeTrackedWindow(
            id: 4705,
            pid: 8705,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "Spec.pdf",
            frame: wPreviewFrame,
            displayStableKey: secondaryMonitor.stableKey,
            displayID: secondaryMonitor.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t4sc07",
            monitors: [primaryMonitor, secondaryMonitor],
            initialWindows: [wXcode, wTerminal, wSafari, wNotes, wPreview],
            focusedWindowID: wXcode.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            for win in [wXcode, wTerminal, wSafari, wNotes] {
                state.windowSpaces[win.windowID] = [1]
                state.windowAlphas[win.windowID] = 1.0
            }
            state.windowSpaces[wPreview.windowID] = [11]
            state.windowAlphas[wPreview.windowID] = 1.0
        }

        try await harness.bootstrap()
        let workStage = try #require(harness.stageManager.activeStage)
        try harness.stageManager.renameStage(id: workStage.id, name: "Work")
        let inboxStage = try await harness.stageManager.createStage(
            name: "Inbox",
            mode: .native,
            primaryDisplayKey: primaryMonitor.stableKey,
            isPinned: false,
            switchToNewStage: false
        )
        try await harness.stageManager.moveWindow(wSafari.windowID, toStageID: inboxStage.id)
        try await harness.stageManager.moveWindow(wNotes.windowID, toStageID: inboxStage.id)
        try await harness.stageManager.moveWindow(wPreview.windowID, toStageID: inboxStage.id)

        #expect(harness.stageManager.stage(for: workStage.id)?.windows == [wXcode.windowID, wTerminal.windowID])
        #expect(Set(harness.stageManager.stage(for: inboxStage.id)?.windows ?? []) == Set([wSafari.windowID, wNotes.windowID, wPreview.windowID]))

        // 1. Store OpenAI and Claude API keys in InMemorySecretStore and save custom @-mention prompt in ai-prompts.json.
        let openAIKey = "sk-t4sc07-openai-secret"
        let claudeKey = "sk-ant-t4sc07-claude-secret"
        try harness.byoTransport.saveAPIKey(openAIKey, for: .openAI)
        try harness.byoTransport.saveAPIKey(claudeKey, for: .anthropic)

        let customPrompt = AIPromptTemplateRecord(
            name: "Group Safari into Work",
            systemPrompt: "Organize across displays without dropping active windows.",
            userPrompt: "Group @Safari and @Stage:Work"
        )
        try harness.promptLibrary.upsertPrompt(customPrompt, persist: true)

        let persistedPromptsData = try harness.workspace.readRawData(at: harness.workspace.paths.aiPromptsURL)
        let persistedPromptsText = String(decoding: persistedPromptsData, as: UTF8.self)
        #expect(persistedPromptsText.contains("Group @Safari and @Stage:Work"))
        #expect(persistedPromptsText.contains(openAIKey) == false)
        #expect(persistedPromptsText.contains(claudeKey) == false)

        // 2. Capture 2-display, 5-window AIStagingSnapshot and verify @-mentions + zero secret leakage.
        let snapshot = AIStagingSnapshotCollector.capture(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules
        )
        #expect(snapshot.displays.count == 2)
        #expect(snapshot.windows.count == 5)
        #expect(snapshot.stages.count == 2)

        let snapshotJSON = try snapshot.encodedJSONString(prettyPrinted: false)
        #expect(snapshotJSON.contains(openAIKey) == false)
        #expect(snapshotJSON.contains(claudeKey) == false)

        let mentionReport = harness.aiManager.resolveMentions(in: customPrompt.userPrompt)
        #expect(mentionReport.unresolvedMentions.isEmpty)
        #expect(mentionReport.ambiguousMentions.isEmpty)
        #expect(mentionReport.resolvedEntities.contains(where: { $0.bundleIdentifier == "com.apple.Safari" }))
        #expect(mentionReport.resolvedEntities.contains(where: { $0.kind == .stage && $0.stageID == workStage.id }))

        // Exercise headless AIStagingPanelController (orderPanelsOnScreen: false, forceVisualEffectFallback: true).
        let panel = harness.panelController.show(initialPrompt: customPrompt.userPrompt)
        #expect(panel.isVisible == false)
        #expect(harness.panelController.viewModel.promptText == customPrompt.userPrompt)
        #expect(harness.panelController.viewModel.hasStoredAPIKey == true)

        // 3a. OpenAI payload mode -> verify Authorization header, JSON payload, review gate, then cancel.
        let openAIPlanPayload = AIStagingPlanPayload(
            summary: "Focus Safari in Work",
            actions: [.focusWindow(windowID: wSafari.windowID, appBundleID: nil, windowTitle: nil)],
            warnings: []
        )
        let openAIPlanText = String(decoding: try JSONEncoder().encode(openAIPlanPayload), as: UTF8.self)
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "id": "chatcmpl-t4sc07",
                "choices": [
                    [
                        "index": 0,
                        "message": [
                            "role": "assistant",
                            "content": openAIPlanText
                        ]
                    ]
                ]
            ]
        )

        let openAIReview = try await harness.aiManager.preparePlan(
            prompt: customPrompt.userPrompt,
            systemPrompt: customPrompt.systemPrompt,
            providerOverride: .openAI,
            modelOverride: "gpt-4o"
        )
        #expect(openAIReview.steps.count == 1)

        let openAIRequest = try #require(harness.httpTransport.recordedRequests.first)
        #expect(openAIRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(openAIKey)")
        #expect(openAIRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let openAIBody = String(decoding: try #require(openAIRequest.httpBody), as: UTF8.self)
        #expect(openAIBody.contains("gpt-4o"))
        #expect(openAIBody.contains("Group @Safari and @Stage:Work"))
        #expect(openAIBody.contains(openAIKey) == false)

        // Cancel pending OpenAI plan and verify zero mutations occurred.
        harness.aiManager.cancelPendingPlan()
        #expect(harness.aiManager.phase == .idle)
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.frameApplier.appliedFrames.isEmpty)

        // 3b. Claude (Anthropic) payload mode -> multi-step plan covering createStage, moveWindow,
        //     tileBalance, toggleWindowFloat, and focusWindow.
        let claudePlanPayload = AIStagingPlanPayload(
            summary: "Create Focus stage, move Safari & Notes, tileBalance Focus, float Terminal, focus Safari",
            actions: [
                .createStage(name: "Focus", mode: .bentoBox, displayKey: primaryMonitor.stableKey, switchToStage: false),
                .moveWindow(windowID: wSafari.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Focus", targetDisplayKey: nil),
                .moveWindow(windowID: wNotes.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Focus", targetDisplayKey: nil),
                .tileBalance(stageID: nil, stageName: "Focus", displayKey: primaryMonitor.stableKey),
                .toggleWindowFloat(windowID: wTerminal.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
                .focusWindow(windowID: wSafari.windowID, appBundleID: nil, windowTitle: nil)
            ],
            warnings: []
        )
        let claudePlanText = String(decoding: try JSONEncoder().encode(claudePlanPayload), as: UTF8.self)
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "id": "msg_t4sc07",
                "type": "message",
                "role": "assistant",
                "content": [
                    ["type": "text", "text": claudePlanText]
                ],
                "usage": [
                    "input_tokens": 210,
                    "output_tokens": 88
                ]
            ]
        )

        let claudeReview = try await harness.aiManager.preparePlan(
            prompt: customPrompt.userPrompt,
            systemPrompt: customPrompt.systemPrompt,
            providerOverride: .anthropic,
            modelOverride: "claude-sonnet-4-20250514"
        )
        #expect(claudeReview.steps.count == 6)
        #expect(claudeReview.steps.allSatisfy { $0.isExecutable })

        let requests = harness.httpTransport.recordedRequests
        #expect(requests.count == 2)
        let claudeRequest = requests[1]
        #expect(claudeRequest.value(forHTTPHeaderField: "x-api-key") == claudeKey)
        #expect(claudeRequest.value(forHTTPHeaderField: "anthropic-version") == BYOAIStagingTransport.defaultAnthropicVersion)
        let claudeBody = String(decoding: try #require(claudeRequest.httpBody), as: UTF8.self)
        #expect(claudeBody.contains("claude-sonnet-4-20250514"))
        #expect(claudeBody.contains(claudeKey) == false)

        // 4. Verify Review Gate: strictly ZERO mutations before confirmAndExecutePendingPlan().
        if case let .reviewing(plan) = harness.aiManager.phase {
            #expect(plan.id == claudeReview.id)
        } else {
            Issue.record("Expected AIStagingPhase.reviewing, got \(harness.aiManager.phase)")
        }
        #expect(harness.stageManager.stages.map(\.id) == [workStage.id, inboxStage.id])
        #expect(harness.stageManager.activeStageID == workStage.id)
        #expect(harness.stageManager.stage(for: workStage.id)?.windows == [wXcode.windowID, wTerminal.windowID])
        #expect(Set(harness.stageManager.stage(for: inboxStage.id)?.windows ?? []) == Set([wSafari.windowID, wNotes.windowID, wPreview.windowID]))
        #expect(harness.frameApplier.appliedFrames.isEmpty)
        #expect(harness.frameApplier.raisedWindowIDs.isEmpty)
        #expect(harness.frameApplier.focusedWindowIDs.isEmpty)
        #expect(
            harness.behaviorRules.evaluate(
                WindowLayoutCandidate(trackedWindow: wTerminal),
                stageMode: .native,
                displayStableKey: primaryMonitor.stableKey
            ).disposition == .tile
        )

        // 5. Approve & execute plan.
        let executionResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(executionResult.executedSteps.count == 6)
        #expect(executionResult.executedSteps.allSatisfy { $0.applied })
        #expect(harness.aiManager.canUndo == true)
        #expect(harness.aiManager.undoCount == 1)

        let focusStage = try #require(harness.stageManager.stages.first(where: { $0.name == "Focus" }))
        #expect(focusStage.mode == .bentoBox)
        #expect(Set(focusStage.windows) == Set([wSafari.windowID, wNotes.windowID]))
        #expect(harness.stageManager.stage(for: inboxStage.id)?.windows == [wPreview.windowID])
        #expect(harness.stageManager.activeStageID == focusStage.id)
        #expect(harness.frameApplier.raisedWindowIDs.contains(wSafari.windowID))
        #expect(harness.frameApplier.focusedWindowIDs.contains(wSafari.windowID))

        let tiledSafari = try #require(harness.frameApplier.latestFramesByWindow[wSafari.windowID])
        let tiledNotes = try #require(harness.frameApplier.latestFramesByWindow[wNotes.windowID])
        #expect(primaryMonitor.safeAreaFrame.contains(tiledSafari))
        #expect(primaryMonitor.safeAreaFrame.contains(tiledNotes))
        #expect(tiledSafari.intersects(tiledNotes) == false)

        let terminalAfterExec = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wTerminal),
            stageMode: .native,
            displayStableKey: primaryMonitor.stableKey
        )
        #expect(terminalAfterExec.disposition == .float)

        // 6. Invoke undoLastExecution() -> exact pre-plan stages, rules, active stage, and window frames restored.
        let undoResult = try await harness.aiManager.undoLastExecution()
        #expect(undoResult.restoredStageCount == 2)
        #expect(undoResult.restoredWindowFrameCount == 5)
        #expect(harness.aiManager.canUndo == false)
        #expect(harness.aiManager.undoCount == 0)

        #expect(harness.stageManager.stages.map(\.id) == [workStage.id, inboxStage.id])
        #expect(harness.stageManager.activeStageID == workStage.id)
        #expect(harness.stageManager.stage(for: workStage.id)?.windows == [wXcode.windowID, wTerminal.windowID])
        #expect(Set(harness.stageManager.stage(for: inboxStage.id)?.windows ?? []) == Set([wSafari.windowID, wNotes.windowID, wPreview.windowID]))

        #expect(harness.frameApplier.latestFramesByWindow[wXcode.windowID] == wXcodeFrame)
        #expect(harness.frameApplier.latestFramesByWindow[wTerminal.windowID] == wTerminalFrame)
        #expect(harness.frameApplier.latestFramesByWindow[wSafari.windowID] == wSafariFrame)
        #expect(harness.frameApplier.latestFramesByWindow[wNotes.windowID] == wNotesFrame)
        #expect(harness.frameApplier.latestFramesByWindow[wPreview.windowID] == wPreviewFrame)

        let terminalAfterUndo = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wTerminal),
            stageMode: .native,
            displayStableKey: primaryMonitor.stableKey
        )
        #expect(terminalAfterUndo.disposition == .tile)
    }
}

// MARK: - Local Re-Entry Guarded Pipeline Bridge (T4-SC-06)

private final class ReentryGuardedPipelineBridge: ActionDispatching, @unchecked Sendable {
    private struct State {
        var triggerInvocationCount: Int = 0
    }

    private let triggerAction: ShortcutAction
    private let downstream: any ActionDispatching
    private let onTrigger: @Sendable (ShortcutAction) -> Void
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(
        triggerAction: ShortcutAction,
        downstream: any ActionDispatching,
        onTrigger: @escaping @Sendable (ShortcutAction) -> Void
    ) {
        self.triggerAction = triggerAction
        self.downstream = downstream
        self.onTrigger = onTrigger
    }

    var triggerInvocationCount: Int {
        lock.withLock { $0.triggerInvocationCount }
    }

    func dispatch(_ action: ShortcutAction) {
        if action == triggerAction {
            let shouldInvoke = lock.withLock { state -> Bool in
                guard state.triggerInvocationCount == 0 else { return false }
                state.triggerInvocationCount += 1
                return true
            }
            if shouldInvoke {
                onTrigger(action)
            }
            return
        }
        downstream.dispatch(action)
    }
}
