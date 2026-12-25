import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Tier 1 Wave 3 Tests (M7: F17 & F18)")
struct Tier1Wave3F17F18Tests {

    // MARK: - Helpers

    private static func makeOpenAICompletionResponseJSON(
        summary: String,
        actions: [AIStagingAction],
        warnings: [String] = [],
        promptTokens: Int = 120,
        completionTokens: Int = 45
    ) throws -> [String: Any] {
        let payload = AIStagingPlanPayload(summary: summary, actions: actions, warnings: warnings)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payloadData = try encoder.encode(payload)
        let payloadText = String(decoding: payloadData, as: UTF8.self)
        return [
            "id": "chatcmpl-e2e-test",
            "choices": [
                [
                    "index": 0,
                    "message": [
                        "role": "assistant",
                        "content": payloadText
                    ]
                ]
            ],
            "usage": [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens
            ]
        ]
    }

    // MARK: - F17: App Routing Rules, Exclusion Stores & Custom User Actions (5 Tests)

    @Test("T1-F17-01: AppRoutingRuleStore matches bundle + title regex, routes in StageManager, and persists via DurableFile")
    @MainActor
    func appRoutingRuleStorePersistenceAndMatch() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()
        let harness = E2EM7Harness(prefix: "t1f1701", monitors: [primary, secondary])
        defer { harness.teardown() }

        try await harness.bootstrap()
        let opsStage = try await harness.stageManager.createStage(
            name: "Ops",
            mode: .bentoBox,
            primaryDisplayKey: secondary.stableKey,
            switchToNewStage: false
        )

        let rule = AppRoutingRule(
            bundleIdentifier: "com.apple.Terminal",
            titleRegex: ".*Logs.*",
            targetStageID: opsStage.id,
            targetStageName: "Ops",
            preferredMode: .bentoBox,
            preferredDisplayKey: secondary.stableKey,
            isEnabled: true
        )
        try harness.ruleStore.upsertRule(rule, persist: true)

        #expect(FileManager.default.fileExists(atPath: harness.workspace.paths.appRoutingRulesURL.path))
        #expect(try harness.workspace.tempFiles(in: harness.workspace.paths.rootURL).isEmpty)

        let rawJSON = try String(
            data: harness.workspace.readRawData(at: harness.workspace.paths.appRoutingRulesURL),
            encoding: .utf8
        ) ?? ""
        #expect(rawJSON.contains("\"schemaVersion\""))
        #expect(rawJSON.contains("com.apple.terminal"))
        #expect(rawJSON.contains(".*Logs.*"))
        #expect(rawJSON.contains("Ops"))
        #expect(rawJSON.contains("bentoBox"))

        let reloadedStore = AppRoutingRuleStore(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let loadOutcome = try reloadedStore.load()
        if case .loaded = loadOutcome {
            // Expected.
        } else {
            Issue.record("Expected .loaded outcome from app-routing-rules.json, got \(loadOutcome)")
        }

        let reloadedRule = try #require(reloadedStore.rule(id: rule.id))
        #expect(reloadedRule == harness.ruleStore.rule(id: rule.id))

        let matchingCandidate = AppRoutingMatchCandidate(
            bundleIdentifier: "com.apple.Terminal",
            title: "Production Server Logs - Tail"
        )
        let decision = try #require(reloadedStore.match(candidate: matchingCandidate, stages: harness.stageManager.stages))
        #expect(decision.rule.id == rule.id)
        #expect(decision.resolvedStageID == opsStage.id)
        #expect(decision.preferredMode == .bentoBox)
        #expect(decision.preferredDisplayKey == secondary.stableKey)

        let nonMatchingCandidate = AppRoutingMatchCandidate(
            bundleIdentifier: "com.apple.Terminal",
            title: "Interactive Zsh Shell"
        )
        #expect(reloadedStore.match(candidate: nonMatchingCandidate, stages: harness.stageManager.stages) == nil)

        // Verify live routing through RuleBackedStageWindowPolicy into StageManager.
        let matchingWindow = E2ELayoutFixtures.makeTrackedWindow(
            id: 1701,
            pid: 701,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "API Error Logs",
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.emit(.windowAdded(matchingWindow))
        await harness.stageManager.waitForPendingTrackerEvents()

        #expect(harness.stageManager.stageContaining(windowID: matchingWindow.windowID)?.id == opsStage.id)
    }

    @Test("T1-F17-02: PopupApps, StageExcludedApps, and TileIgnoredApps enforce stage, stash, and TileEngine eligibility")
    @MainActor
    func exclusionStoresAndEligibility() async throws {
        let harness = E2EM7Harness(prefix: "t1f1702")
        defer { harness.teardown() }

        try await harness.bootstrap()
        let monitor = harness.monitors[0]

        try harness.popupApps.add(bundleIdentifier: "com.example.PopupLauncher", persist: true)
        try harness.stageExcludedApps.add(bundleIdentifier: "com.example.MenuOverlay", persist: true)
        try harness.tileIgnoredApps.add(bundleIdentifier: "com.example.StickyNotes", persist: true)

        #expect(harness.popupApps.contains(bundleIdentifier: "com.example.PopupLauncher"))
        #expect(harness.stageExcludedApps.contains(bundleIdentifier: "com.example.MenuOverlay"))
        #expect(harness.tileIgnoredApps.contains(bundleIdentifier: "com.example.StickyNotes"))

        let wPopup = E2ELayoutFixtures.makeTrackedWindow(
            id: 1711,
            pid: 711,
            bundleIdentifier: "com.example.PopupLauncher",
            appName: "PopupLauncher",
            title: "Quick Search",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wExcluded = E2ELayoutFixtures.makeTrackedWindow(
            id: 1712,
            pid: 712,
            bundleIdentifier: "com.example.MenuOverlay",
            appName: "MenuOverlay",
            title: "Status Panel",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wTileIgnored = E2ELayoutFixtures.makeTrackedWindow(
            id: 1713,
            pid: 713,
            bundleIdentifier: "com.example.StickyNotes",
            appName: "StickyNotes",
            title: "Scratchpad",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wNormal = E2ELayoutFixtures.makeTrackedWindow(
            id: 1714,
            pid: 714,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Notes.txt",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )

        #expect(harness.stagePolicy.shouldManageWindow(wPopup) == false)
        #expect(harness.stagePolicy.shouldManageWindow(wExcluded) == false)
        #expect(harness.stagePolicy.shouldManageWindow(wTileIgnored) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wNormal) == true)

        harness.windowTracker.setWindows(
            [wPopup, wExcluded, wTileIgnored, wNormal],
            focusedWindowID: wNormal.windowID,
            emitSnapshot: true
        )
        await harness.stageManager.waitForPendingTrackerEvents()

        #expect(harness.stageManager.stageContaining(windowID: wPopup.windowID) == nil)
        #expect(harness.stageManager.stageContaining(windowID: wExcluded.windowID) == nil)
        #expect(harness.stageManager.stageContaining(windowID: wTileIgnored.windowID) != nil)
        #expect(harness.stageManager.stageContaining(windowID: wNormal.windowID) != nil)

        // Switching to another Stage stashes wTileIgnored and wNormal, while Popup & StageExcluded are never stashed.
        _ = try await harness.stageManager.createStage(
            name: "Second Stage",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: true
        )
        let stashedIDs = Set(try harness.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(stashedIDs == Set([wTileIgnored.windowID, wNormal.windowID]))
        #expect(!stashedIDs.contains(wPopup.windowID))
        #expect(!stashedIDs.contains(wExcluded.windowID))

        // WindowBehaviorRules & TileEngine skip TileIgnoredApps while keeping it Snap-eligible.
        let popupDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wPopup),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )
        let excludedDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wExcluded),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )
        let tileIgnoredDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wTileIgnored),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )
        let normalDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wNormal),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )

        #expect(popupDecision.disposition == .exclude)
        #expect(!popupDecision.isTileEligible)
        #expect(excludedDecision.disposition == .exclude)
        #expect(!excludedDecision.isTileEligible)
        #expect(tileIgnoredDecision.disposition == .ignoreTile)
        #expect(!tileIgnoredDecision.isTileEligible)
        #expect(tileIgnoredDecision.isSnapEligible)
        #expect(normalDecision.disposition == .tile)
        #expect(normalDecision.isTileEligible)

        let tileEngine = TileEngine()
        let planner = AutoBSPPlanner(engine: tileEngine)
        let candidates = [wPopup, wExcluded, wTileIgnored, wNormal].map { WindowLayoutCandidate(trackedWindow: $0) }
        let tree = planner.reconcile(
            existing: TileTreeRoot(stageID: StageID(), displayStableKey: monitor.stableKey),
            candidates: candidates,
            eligibility: harness.behaviorRules,
            stageMode: .bentoBox,
            safeArea: monitor.safeAreaFrame,
            gap: 8
        )
        #expect(tree.allWindowIDs == [wNormal.windowID])
    }

    @Test("T1-F17-03: UserActionLibrary CRUD persists UserActionRecords atomically with schemaVersion")
    @MainActor
    func userActionLibraryCRUDRoundTrip() throws {
        let harness = E2EM7Harness(prefix: "t1f1703")
        defer { harness.teardown() }

        let cmdAction = UserActionRecord(
            name: "Show Date",
            kind: .command,
            target: "/bin/date",
            arguments: ["+%Y"],
            timeoutSeconds: 10.0,
            isEnabled: true
        )
        let shortcutAction = UserActionRecord(
            name: "Maximize Window",
            kind: .shortcut,
            target: ShortcutAction.snapMaximize.rawValue,
            shortcutIdentifier: ShortcutAction.snapMaximize.rawValue,
            timeoutSeconds: 5.0,
            isEnabled: true
        )

        try harness.userActionLibrary.upsertAction(cmdAction, persist: true)
        try harness.userActionLibrary.upsertAction(shortcutAction, persist: true)

        #expect(FileManager.default.fileExists(atPath: harness.workspace.paths.userActionsURL.path))
        #expect(try harness.workspace.tempFiles(in: harness.workspace.paths.rootURL).isEmpty)

        let rawJSON = try String(
            data: harness.workspace.readRawData(at: harness.workspace.paths.userActionsURL),
            encoding: .utf8
        ) ?? ""
        #expect(rawJSON.contains("\"schemaVersion\""))

        let reloaded = UserActionLibrary(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let loadOutcome = try reloaded.load()
        guard case let .loaded(loadedRecord) = loadOutcome else {
            Issue.record("Expected .loaded outcome from user-actions.json, got \(loadOutcome)")
            return
        }
        #expect(loadedRecord.schemaVersion == UserActionsRecord.currentSchemaVersion)
        #expect(reloaded.allActions() == [cmdAction, shortcutAction])

        let updatedCmd = UserActionRecord(
            id: cmdAction.id,
            name: "Show UTC Date",
            kind: .command,
            target: "/bin/date",
            arguments: ["-u"],
            timeoutSeconds: 15.0,
            isEnabled: true
        )
        try reloaded.upsertAction(updatedCmd, persist: true)
        try reloaded.setEnabled(false, forActionID: updatedCmd.id, persist: true)
        #expect(try reloaded.deleteAction(id: shortcutAction.id, persist: true) == true)

        let reloadedAfterUpdate = UserActionLibrary(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        _ = try reloadedAfterUpdate.load()
        #expect(reloadedAfterUpdate.allActions().count == 1)
        let persistedUpdated = try #require(reloadedAfterUpdate.action(id: cmdAction.id))
        #expect(persistedUpdated.name == "Show UTC Date")
        #expect(persistedUpdated.arguments == ["-u"])
        #expect(persistedUpdated.timeoutSeconds == 15.0)
        #expect(persistedUpdated.isEnabled == false)
        #expect(reloadedAfterUpdate.action(id: shortcutAction.id) == nil)
    }

    @Test("T1-F17-04: UserActionRunner routes all 4 UserActionKindRecord types cleanly")
    @MainActor
    func userActionRunnerAllFourKinds() async throws {
        let harness = E2EM7Harness(prefix: "t1f1704")
        defer { harness.teardown() }

        let openAppAction = UserActionRecord(
            name: "Open Safari",
            kind: .openApplication,
            target: "com.apple.Safari",
            arguments: ["--private"]
        )
        let openFileAction = UserActionRecord(
            name: "Open Notes",
            kind: .openFile,
            target: "/tmp/openstage-notes.md"
        )
        let commandAction = UserActionRecord(
            name: "Echo OK",
            kind: .command,
            target: "/bin/echo",
            arguments: ["ok"]
        )
        let shortcutAction = UserActionRecord(
            name: "Snap Maximize",
            kind: .shortcut,
            target: ShortcutAction.snapMaximize.rawValue,
            shortcutIdentifier: ShortcutAction.snapMaximize.rawValue
        )

        for action in [openAppAction, openFileAction, commandAction, shortcutAction] {
            try harness.userActionLibrary.upsertAction(action, persist: true)
        }

        let appResult = try await harness.userActionRunner.run(id: openAppAction.id)
        let fileResult = try await harness.userActionRunner.run(named: "Open Notes")
        let cmdResult = try await harness.userActionRunner.run(id: commandAction.id)
        let shortcutResult = try await harness.userActionRunner.run(id: shortcutAction.id)

        #expect(appResult.kind == .openApplication)
        #expect(harness.workspaceActionLauncher.openAppCalls == [
            E2EFakeWorkspaceActionLauncher.AppCall(target: "com.apple.Safari", arguments: ["--private"])
        ])

        #expect(fileResult.kind == .openFile)
        #expect(harness.workspaceActionLauncher.openFileCalls == ["/tmp/openstage-notes.md"])

        #expect(cmdResult.kind == .command)
        #expect(cmdResult.processResult?.exitCode == 0)
        #expect(cmdResult.processResult?.succeeded == true)
        #expect(cmdResult.processResult?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "ok")

        #expect(shortcutResult.kind == .shortcut)
        #expect(shortcutResult.dispatchedShortcut == .snapMaximize)
        #expect(harness.actionDispatcher.dispatchedActions == [.snapMaximize])
    }

    @Test("T1-F17-05: Real UserActionProcessSupervisor tracks active execution handle and completes with exit 0")
    @MainActor
    func userActionProcessSupervisorLiveExecution() async throws {
        let harness = E2EM7Harness(prefix: "t1f1705")
        defer { harness.teardown() }

        let readyMarker = harness.workspace.rootURL.appendingPathComponent("proc-ready")
        let proceedMarker = harness.workspace.rootURL.appendingPathComponent("proc-proceed")

        let script = """
        /usr/bin/touch "$1"
        while [ ! -f "$2" ]; do
            /bin/sleep 0.02
        done
        /bin/echo "supervisor-ok"
        """
        let action = UserActionRecord(
            name: "Supervised Gate Command",
            kind: .command,
            target: "/bin/zsh",
            arguments: ["-c", script, "--", readyMarker.path, proceedMarker.path],
            timeoutSeconds: 10.0
        )
        try harness.userActionLibrary.upsertAction(action, persist: true)

        #expect(harness.processSupervisor.activeExecutionCount == 0)

        let runner = harness.userActionRunner
        let executionTask = Task {
            try await runner.run(id: action.id)
        }

        // Deterministically wait until the real child process has started and written its ready marker.
        var readyObserved = false
        for _ in 0..<250 {
            if FileManager.default.fileExists(atPath: readyMarker.path) {
                readyObserved = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(readyObserved)
        #expect(harness.processSupervisor.activeExecutionCount == 1)

        // Release the child process and await clean exit 0.
        try Data().write(to: proceedMarker)
        let executionResult = try await executionTask.value

        #expect(executionResult.kind == .command)
        let procResult = try #require(executionResult.processResult)
        #expect(procResult.exitCode == 0)
        #expect(procResult.succeeded == true)
        #expect(procResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "supervisor-ok")
        #expect(harness.processSupervisor.activeExecutionCount == 0)
    }

    // MARK: - F18: AI Staging Orchestration, BYO Transport, Prompts & 15 AI Actions (6 Tests)

    @Test("T1-F18-01: AIStagingSnapshot captures 2 displays, 2 stages, and 4 windows without leaking Keychain secrets")
    @MainActor
    func aiStagingSnapshotCaptureAndSecretIsolation() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1801,
            pid: 801,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "OpenStage.swift",
            frame: CGRect(x: 20, y: 40, width: 900, height: 700),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1802,
            pid: 802,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "swift test",
            frame: CGRect(x: 940, y: 40, width: 800, height: 700),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1803,
            pid: 803,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Apple Developer Docs",
            frame: CGRect(x: 1940, y: 40, width: 700, height: 800),
            displayStableKey: secondary.stableKey,
            displayID: secondary.displayID
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1804,
            pid: 804,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Architecture Spec",
            frame: CGRect(x: 2660, y: 40, width: 650, height: 800),
            displayStableKey: secondary.stableKey,
            displayID: secondary.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t1f1801",
            monitors: [primary, secondary],
            initialWindows: [w1, w2, w3, w4],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        let openAISecret = "sk-super-secret-openai-token-999"
        let claudeSecret = "sk-ant-super-secret-claude-token-888"
        try harness.byoTransport.saveAPIKey(openAISecret, for: .openAI)
        try harness.byoTransport.saveAPIKey(claudeSecret, for: .anthropic)

        try await harness.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: stage1.id, name: "Coding")

        let stage2 = try await harness.stageManager.createStage(
            name: "Research",
            mode: .bentoBox,
            primaryDisplayKey: secondary.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.moveWindow(w3.windowID, toStageID: stage2.id)
        try await harness.stageManager.moveWindow(w4.windowID, toStageID: stage2.id)

        let snapshot = harness.aiManager.captureSnapshot()

        #expect(snapshot.displays.count == 2)
        #expect(snapshot.display(forKey: primary.stableKey)?.frame == PersistedRect(primary.frame))
        #expect(snapshot.display(forKey: primary.stableKey)?.safeArea == PersistedRect(primary.safeAreaFrame))
        #expect(snapshot.display(forKey: secondary.stableKey)?.frame == PersistedRect(secondary.frame))
        #expect(snapshot.display(forKey: secondary.stableKey)?.safeArea == PersistedRect(secondary.safeAreaFrame))

        #expect(snapshot.stages.count == 2)
        #expect(snapshot.activeStageID == stage1.id)
        #expect(snapshot.stage(named: "Coding")?.windowIDs == [w1.windowID, w2.windowID])
        #expect(snapshot.stage(named: "Research")?.windowIDs == [w3.windowID, w4.windowID])

        #expect(snapshot.windows.count == 4)
        let snapW1 = try #require(snapshot.window(for: w1.windowID))
        #expect(snapW1.bundleIdentifier == "com.apple.dt.Xcode")
        #expect(snapW1.title == "OpenStage.swift")
        #expect(snapW1.stageID == stage1.id)
        #expect(snapW1.isFocused == true)

        let snapW3 = try #require(snapshot.window(for: w3.windowID))
        #expect(snapW3.bundleIdentifier == "com.apple.Safari")
        #expect(snapW3.stageID == stage2.id)
        #expect(snapW3.displayKey == secondary.stableKey)

        #expect(Set(snapshot.runningAppBundleIDs) == Set([
            "com.apple.dt.Xcode",
            "com.apple.Terminal",
            "com.apple.Safari",
            "com.apple.Notes"
        ]))

        let encodedSnapshot = try snapshot.encodedJSONString(prettyPrinted: true)
        #expect(!encodedSnapshot.contains(openAISecret))
        #expect(!encodedSnapshot.contains(claudeSecret))
    }

    @Test("T1-F18-02: Real BYOAIStagingTransport sends exact OpenAI and Claude headers and parses AIStagingPlanPayload")
    @MainActor
    func byoTransportOpenAIAndClaudePayloads() async throws {
        let harness = E2EM7Harness(prefix: "t1f1802")
        defer { harness.teardown() }

        try await harness.bootstrap()
        let snapshot = harness.aiManager.captureSnapshot()

        try harness.byoTransport.saveAPIKey("sk-openai-live-key", for: .openAI)
        try harness.byoTransport.saveAPIKey("sk-anthropic-live-key", for: .anthropic)

        // 1. OpenAI Chat Completions payload + Authorization: Bearer header
        let openAIExpectedAction = AIStagingAction.createStage(
            name: "Focus",
            mode: .bentoBox,
            displayKey: nil,
            switchToStage: true
        )
        let openAIBody = try Self.makeOpenAICompletionResponseJSON(
            summary: "Create Focus Stage",
            actions: [openAIExpectedAction],
            warnings: [],
            promptTokens: 150,
            completionTokens: 42
        )
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: openAIBody)

        let openAIRequest = AIStagingTransportRequest(
            provider: .openAI,
            modelIdentifier: "gpt-4o",
            userPrompt: "Create a Focus stage",
            snapshot: snapshot
        )
        let openAIResponse = try await harness.byoTransport.sendStagingRequest(openAIRequest)

        #expect(openAIResponse.provider == .openAI)
        #expect(openAIResponse.modelIdentifier == "gpt-4o")
        #expect(openAIResponse.plan.summary == "Create Focus Stage")
        #expect(openAIResponse.plan.actions == [openAIExpectedAction])
        #expect(openAIResponse.usage == AITokenUsage(inputTokens: 150, outputTokens: 42))

        // 2. Anthropic Claude Messages API payload + x-api-key + anthropic-version headers
        let claudePlanJSON = """
        ```json
        {
          "summary": "Rename Stage 1",
          "actions": [
            {
              "type": "renameStage",
              "stageName": "Stage 1",
              "newName": "Deep Work"
            }
          ],
          "warnings": ["Check active apps"]
        }
        ```
        """
        let claudeBody: [String: Any] = [
            "id": "msg-e2e-claude",
            "content": [
                [
                    "type": "text",
                    "text": claudePlanJSON
                ]
            ],
            "usage": [
                "input_tokens": 210,
                "output_tokens": 35
            ]
        ]
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: claudeBody)

        let claudeRequest = AIStagingTransportRequest(
            provider: .anthropic,
            modelIdentifier: "claude-3-7-sonnet-latest",
            userPrompt: "Rename Stage 1 to Deep Work",
            snapshot: snapshot
        )
        let claudeResponse = try await harness.byoTransport.sendStagingRequest(claudeRequest)

        #expect(claudeResponse.provider == .anthropic)
        #expect(claudeResponse.modelIdentifier == "claude-3-7-sonnet-latest")
        #expect(claudeResponse.plan.summary == "Rename Stage 1")
        #expect(claudeResponse.plan.actions == [
            .renameStage(stageID: nil, stageName: "Stage 1", newName: "Deep Work")
        ])
        #expect(claudeResponse.plan.warnings == ["Check active apps"])
        #expect(claudeResponse.usage == AITokenUsage(inputTokens: 210, outputTokens: 35))

        // Inspect recorded HTTP requests from E2EFakeHTTPTransport
        let requests = harness.httpTransport.recordedRequests
        #expect(requests.count == 2)

        let reqOpenAI = requests[0]
        #expect(reqOpenAI.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(reqOpenAI.httpMethod == "POST")
        #expect(reqOpenAI.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai-live-key")
        #expect(reqOpenAI.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let openAIReqBody = try JSONSerialization.jsonObject(with: try #require(reqOpenAI.httpBody)) as? [String: Any]
        #expect(openAIReqBody?["model"] as? String == "gpt-4o")

        let reqClaude = requests[1]
        #expect(reqClaude.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(reqClaude.httpMethod == "POST")
        #expect(reqClaude.value(forHTTPHeaderField: "x-api-key") == "sk-anthropic-live-key")
        #expect(reqClaude.value(forHTTPHeaderField: "anthropic-version") == BYOAIStagingTransport.defaultAnthropicVersion)
        #expect(reqClaude.value(forHTTPHeaderField: "Authorization") == nil)
        let claudeReqBody = try JSONSerialization.jsonObject(with: try #require(reqClaude.httpBody)) as? [String: Any]
        #expect(claudeReqBody?["model"] as? String == "claude-3-7-sonnet-latest")
        #expect((claudeReqBody?["system"] as? String)?.isEmpty == false)
    }

    @Test("T1-F18-03: AIPromptLibrary persists ai-prompts.json atomically and AIMentionResolver binds @Safari, @Stage:Work, and @Display:\"Display 1\"")
    @MainActor
    func aiPromptLibraryAndEntityMentions() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()
        let safariWindow = E2ELayoutFixtures.makeTrackedWindow(
            id: 1821,
            pid: 821,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Start Page",
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )
        let terminalWindow = E2ELayoutFixtures.makeTrackedWindow(
            id: 1822,
            pid: 822,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build Logs",
            displayStableKey: secondary.stableKey,
            displayID: secondary.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t1f1803",
            monitors: [primary, secondary],
            initialWindows: [safariWindow, terminalWindow],
            focusedWindowID: safariWindow.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let workStage = try await harness.stageManager.createStage(
            name: "Work",
            mode: .bentoBox,
            primaryDisplayKey: primary.stableKey,
            switchToNewStage: false
        )

        let customPrompt = AIPromptTemplateRecord(
            name: "Organize Work Display",
            systemPrompt: "Keep browser windows on primary display.",
            userPrompt: "Move @Safari to @Stage:Work on @Display:\"Display 1\"",
            isBuiltIn: false
        )
        try harness.promptLibrary.upsertPrompt(customPrompt, persist: true)
        try harness.promptLibrary.updateProviderSettings(
            provider: .anthropic,
            endpointURLString: nil,
            modelIdentifier: "claude-3-7-sonnet-latest",
            persist: true
        )

        #expect(FileManager.default.fileExists(atPath: harness.workspace.paths.aiPromptsURL.path))
        #expect(try harness.workspace.tempFiles(in: harness.workspace.paths.rootURL).isEmpty)

        let rawJSON = try String(
            data: harness.workspace.readRawData(at: harness.workspace.paths.aiPromptsURL),
            encoding: .utf8
        ) ?? ""
        #expect(rawJSON.contains("\"schemaVersion\""))
        #expect(rawJSON.contains("Organize Work Display"))

        let reloadedLibrary = AIPromptLibrary(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let loadOutcome = try reloadedLibrary.load()
        if case .loaded = loadOutcome {
            // Expected.
        } else {
            Issue.record("Expected .loaded outcome from ai-prompts.json, got \(loadOutcome)")
        }

        let reloadedPrompt = try #require(reloadedLibrary.prompt(id: customPrompt.id))
        #expect(reloadedPrompt.name == customPrompt.name)
        #expect(reloadedPrompt.userPrompt == customPrompt.userPrompt)
        #expect(reloadedLibrary.prompt(id: AIPromptLibrary.focusCodingPromptID) != nil)
        let providerCfg = reloadedLibrary.providerSettings()
        #expect(providerCfg.provider == .anthropic)
        #expect(providerCfg.modelIdentifier == "claude-3-7-sonnet-latest")

        // Verify @ entity mention resolution via AIStagingManager & AIStagingViewModel.
        let report = harness.aiManager.resolveMentions(in: "Move @Safari to @Stage:Work on @Display:\"Display 1\"")
        #expect(report.unresolvedMentions.isEmpty)
        #expect(report.ambiguousMentions.isEmpty)
        #expect(report.resolvedEntities.count == 3)

        let hasSafariEntity = report.resolvedEntities.contains {
            $0.kind == .app && $0.bundleIdentifier == "com.apple.Safari"
        }
        let hasWorkStageEntity = report.resolvedEntities.contains {
            $0.kind == .stage && $0.stageID == workStage.id
        }
        let hasPrimaryDisplayEntity = report.resolvedEntities.contains {
            $0.kind == .display && $0.displayKey == primary.stableKey
        }
        #expect(hasSafariEntity)
        #expect(hasWorkStageEntity)
        #expect(hasPrimaryDisplayEntity)

        let viewModel = AIStagingViewModel(
            controller: harness.panelController,
            manager: harness.aiManager,
            byoTransport: harness.byoTransport
        )
        viewModel.updatePromptText(customPrompt.userPrompt)
        #expect(viewModel.mentionResolution?.resolvedEntities.count == 3)
    }

    @Test("T1-F18-04: AIStagingManager executes all 15 AIStagingAction cases cleanly")
    @MainActor
    func allFifteenAIStagingActionsExecution() async throws {
        let (primary, secondary) = E2ELayoutFixtures.makeDualMonitorPair()

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1841,
            pid: 841,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Main.swift",
            frame: CGRect(x: 20, y: 40, width: 700, height: 600),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1842,
            pid: 842,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Shell",
            frame: CGRect(x: 740, y: 40, width: 700, height: 600),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1843,
            pid: 843,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 100, y: 120, width: 600, height: 500),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1844,
            pid: 844,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Scratchpad",
            frame: CGRect(x: 200, y: 160, width: 500, height: 420),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let w5 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1845,
            pid: 845,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "Diagram.pdf",
            frame: CGRect(x: 300, y: 200, width: 500, height: 420),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t1f1804",
            monitors: [primary, secondary],
            initialWindows: [w1, w2, w3, w4, w5],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: stage1.id, name: "Coding")
        let stage2 = try await harness.stageManager.createStage(
            name: "Scratch",
            mode: .native,
            primaryDisplayKey: primary.stableKey,
            switchToNewStage: false
        )

        let all15Actions: [AIStagingAction] = [
            .createStage(name: "Review", mode: .native, displayKey: primary.stableKey, switchToStage: false),
            .renameStage(stageID: stage1.id, stageName: nil, newName: "Engineering"),
            .moveWindow(
                windowID: w3.windowID,
                appBundleID: nil,
                windowTitle: nil,
                targetStageID: nil,
                targetStageName: "Review",
                targetDisplayKey: secondary.stableKey
            ),
            .setStageMode(stageID: stage1.id, stageName: nil, mode: .bentoBox),
            .applyBentoPreset(
                stageID: stage1.id,
                stageName: nil,
                presetID: TabbedLayoutPresetStore.dualSplitPresetID,
                presetName: nil
            ),
            .tileSplit(
                primaryWindowID: w1.windowID,
                secondaryWindowID: w2.windowID,
                axis: .horizontal,
                ratio: 0.6,
                stageID: stage1.id
            ),
            .tileBalance(stageID: stage1.id, stageName: nil, displayKey: primary.stableKey),
            .gatherFloatingWindows(stageID: stage1.id, stageName: nil),
            .snapWindow(
                windowID: w1.windowID,
                appBundleID: nil,
                windowTitle: nil,
                zone: .leftHalf,
                displayKey: primary.stableKey
            ),
            .focusWindow(windowID: w2.windowID, appBundleID: nil, windowTitle: nil),
            .toggleTileIgnore(windowID: w2.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
            .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
            .applyDisplayWarmPreset(preset: .eveningWarm, displayKey: primary.stableKey),
            .startDeepWork(durationMinutes: 45, focusLabel: "E2E Focus"),
            .stopDeepWork,
            .minimizeWindow(windowID: w4.windowID, appBundleID: nil, windowTitle: nil),
            .closeWindow(windowID: w5.windowID, appBundleID: nil, windowTitle: nil),
            .launchApp(bundleIdentifier: "com.apple.Music", targetStageID: stage1.id, targetStageName: nil),
            .closeStage(stageID: stage2.id, stageName: nil, moveWindowsToStageID: stage1.id)
        ]

        #expect(Set(all15Actions.map(\.kind)) == Set(AIStagingActionKind.allCases))
        #expect(AIStagingActionKind.allCases.count == 19)

        try harness.byoTransport.saveAPIKey("sk-openai-all15-key", for: .openAI)
        let responseBody = try Self.makeOpenAICompletionResponseJSON(
            summary: "Execute all 19 AI staging actions",
            actions: all15Actions
        )
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: responseBody)

        let reviewPlan = try await harness.aiManager.preparePlan(prompt: "Execute full 19-action organization plan")
        #expect(reviewPlan.steps.count == 19)
        #expect(reviewPlan.steps.allSatisfy { $0.validation.isValid })
        #expect(reviewPlan.selectedValidStepCount == 19)

        let execResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(execResult.executedSteps.count == 19)
        #expect(execResult.skippedStepCount == 0)
        #expect(execResult.executedSteps.allSatisfy { $0.applied })
        #expect(Set(execResult.executedSteps.map(\.kind)) == Set(AIStagingActionKind.allCases))

        // Verify observable post-execution outcomes across StageManager, Layout, Rules, and doubles.
        #expect(harness.stageManager.stages.contains(where: { $0.name == "Review" }))
        #expect(harness.stageManager.stage(for: stage1.id)?.name == "Engineering")
        #expect(harness.stageManager.stage(for: stage1.id)?.mode == .bentoBox)
        #expect(harness.stageManager.stage(for: stage2.id) == nil)
        #expect(harness.stageManager.stageContaining(windowID: w3.windowID)?.name == "Review")
        #expect(harness.presetStore.assignedPresetID(for: stage1.id) == TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(harness.frameApplier.appliedBatches.count >= 2)
        #expect(harness.frameApplier.latestFramesByWindow[w1.windowID] == SnapEngine().targetFrame(for: .leftHalf, in: primary))
        #expect(harness.frameApplier.focusedWindowIDs.contains(w2.windowID))
        #expect(harness.miniaturizer.snapshot().miniaturizedWindows.contains(w4.windowID))
        #expect(harness.frameApplier.closedWindowIDs.contains(w5.windowID))
        #expect(harness.appLauncher.launchedBundleIDs == ["com.apple.Music"])

        let w2Decision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w2),
            stageMode: .bentoBox,
            displayStableKey: primary.stableKey
        )
        #expect(w2Decision.disposition == .ignoreTile)

        let w1Decision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w1),
            stageMode: .bentoBox,
            displayStableKey: primary.stableKey
        )
        #expect(w1Decision.disposition == .float)
    }

    @Test("T1-F18-05: Review confirmation gate executes zero actions until explicit user confirmation")
    @MainActor
    func reviewConfirmationGateDefersExecution() async throws {
        let primary = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1851,
            pid: 851,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 40, y: 60, width: 700, height: 500),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )

        let harness = E2EM7Harness(
            prefix: "t1f1805",
            monitors: [primary],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)

        try harness.byoTransport.saveAPIKey("sk-openai-review-key", for: .openAI)
        let proposedActions: [AIStagingAction] = [
            .createStage(name: "AI Workspace", mode: .bentoBox, displayKey: primary.stableKey, switchToStage: false),
            .renameStage(stageID: stage1.id, stageName: nil, newName: "Main Stage"),
            .snapWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, zone: .rightHalf, displayKey: primary.stableKey),
            .launchApp(bundleIdentifier: "com.apple.Calculator", targetStageID: stage1.id, targetStageName: nil)
        ]
        let responseBody = try Self.makeOpenAICompletionResponseJSON(
            summary: "Prepare AI Workspace",
            actions: proposedActions
        )
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: responseBody)

        let viewModel = AIStagingViewModel(
            controller: harness.panelController,
            manager: harness.aiManager,
            byoTransport: harness.byoTransport
        )
        let preStages = harness.stageManager.stages
        let preOperationCount = harness.frameApplier.operations.count

        viewModel.updatePromptText("Prepare an AI Workspace and snap Safari right")
        let reviewPlan = try #require(await viewModel.submitPrompt())

        // Zero mutations before explicit confirmPlan() / confirmAndExecutePendingPlan().
        #expect(reviewPlan.steps.count == 4)
        #expect(harness.aiManager.pendingPlan == reviewPlan)
        if case .reviewing = harness.aiManager.phase {
            // Expected.
        } else {
            Issue.record("Expected AIStagingManager phase .reviewing, got \(harness.aiManager.phase)")
        }
        #expect(harness.stageManager.stages == preStages)
        #expect(harness.frameApplier.operations.count == preOperationCount)
        #expect(harness.appLauncher.launchedBundleIDs.isEmpty)
        #expect(harness.aiManager.canUndo == false)

        // Toggling a step in review UI model updates selection without executing anything.
        let firstStepID = try #require(reviewPlan.steps.first?.id)
        viewModel.toggleStep(firstStepID)
        #expect(viewModel.pendingPlan?.steps.first?.isSelected == false)
        #expect(harness.stageManager.stages == preStages)
        viewModel.toggleStep(firstStepID)
        #expect(viewModel.pendingPlan?.steps.first?.isSelected == true)

        // Explicit confirmation executes all 4 steps.
        let execResult = try #require(await viewModel.confirmPlan())
        #expect(execResult.executedSteps.count == 4)
        #expect(viewModel.pendingPlan == nil)
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.stageManager.stages.contains(where: { $0.name == "AI Workspace" }))
        #expect(harness.stageManager.stage(for: stage1.id)?.name == "Main Stage")
        #expect(harness.frameApplier.latestFramesByWindow[w1.windowID] == SnapEngine().targetFrame(for: .rightHalf, in: primary))
        #expect(harness.appLauncher.launchedBundleIDs == ["com.apple.Calculator"])
        #expect(viewModel.canUndo == true)
    }

    @Test("T1-F18-06: AIStagingUndoTransaction atomically reverts a 5-step AI plan back to pre-plan state")
    @MainActor
    func aiStagingUndoTransactionRevertsFiveStepPlan() async throws {
        let primary = E2ELayoutFixtures.makeMonitor()
        let initialFrame1 = CGRect(x: 40, y: 60, width: 700, height: 500)
        let initialFrame2 = CGRect(x: 800, y: 60, width: 700, height: 500)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1861,
            pid: 861,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Editor",
            frame: initialFrame1,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1862,
            pid: 862,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Shell",
            frame: initialFrame2,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t1f1806",
            monitors: [primary],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let originalStage = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: originalStage.id, name: "Workspace")
        let preActiveStageID = harness.stageManager.activeStageID
        let preWindows = try #require(harness.stageManager.stage(for: originalStage.id)?.windows)

        try harness.byoTransport.saveAPIKey("sk-openai-undo-key", for: .openAI)
        let fiveStepActions: [AIStagingAction] = [
            .createStage(name: "AI Temp Stage", mode: .bentoBox, displayKey: primary.stableKey, switchToStage: true),
            .moveWindow(
                windowID: w2.windowID,
                appBundleID: nil,
                windowTitle: nil,
                targetStageID: nil,
                targetStageName: "AI Temp Stage",
                targetDisplayKey: nil
            ),
            .setStageMode(stageID: originalStage.id, stageName: nil, mode: .bentoBox),
            .snapWindow(
                windowID: w1.windowID,
                appBundleID: nil,
                windowTitle: nil,
                zone: .leftHalf,
                displayKey: primary.stableKey
            ),
            .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true)
        ]

        let responseBody = try Self.makeOpenAICompletionResponseJSON(
            summary: "5-step workspace reorganization",
            actions: fiveStepActions
        )
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: responseBody)

        _ = try await harness.aiManager.preparePlan(prompt: "Reorganize into two stages")
        let execResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(execResult.executedSteps.count == 5)
        #expect(harness.aiManager.canUndo == true)
        #expect(harness.stageManager.stages.count == 2)
        #expect(harness.stageManager.activeStageID != preActiveStageID)
        #expect(harness.stageManager.stageContaining(windowID: w2.windowID)?.name == "AI Temp Stage")
        #expect(harness.stageManager.stage(for: originalStage.id)?.mode == .bentoBox)
        #expect(harness.frameApplier.latestFramesByWindow[w1.windowID] == SnapEngine().targetFrame(for: .leftHalf, in: primary))

        // Invoke Undo and verify atomic restoration to pre-plan state.
        let undoResult = try await harness.aiManager.undoLastExecution()
        #expect(undoResult.restoredStageCount == 1)
        #expect(undoResult.restoredWindowFrameCount == 2)
        #expect(harness.aiManager.canUndo == false)

        #expect(harness.stageManager.stages.count == 1)
        #expect(harness.stageManager.activeStageID == preActiveStageID)
        let restoredStage = try #require(harness.stageManager.stage(for: originalStage.id))
        #expect(restoredStage.name == "Workspace")
        #expect(restoredStage.mode == .native)
        #expect(Set(restoredStage.windows) == Set(preWindows))
        #expect(harness.presetStore.assignedPresetID(for: originalStage.id) == nil)
        #expect(harness.frameApplier.latestFramesByWindow[w1.windowID] == initialFrame1)
        #expect(harness.frameApplier.latestFramesByWindow[w2.windowID] == initialFrame2)

        let postUndoDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w1),
            stageMode: .native,
            displayStableKey: primary.stableKey
        )
        #expect(postUndoDecision.disposition == .tile)
    }
}
