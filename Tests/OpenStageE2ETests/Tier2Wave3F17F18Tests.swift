import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Darwin
import Foundation
import Testing

@Suite("Tier 2 Boundary & Negative Tests (Wave 3: M7 F17 & F18)")
struct Tier2Wave3F17F18Tests {

    // MARK: - Local JSON Helpers

    private func encodeOpenAIChatCompletionContent(_ content: String) throws -> Data {
        let payload: [String: Any] = [
            "id": "chatcmpl-e2e-tier2",
            "object": "chat.completion",
            "choices": [
                [
                    "index": 0,
                    "message": [
                        "role": "assistant",
                        "content": content,
                    ],
                    "finish_reason": "stop",
                ]
            ],
            "usage": [
                "prompt_tokens": 110,
                "completion_tokens": 35,
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    private func encodeOpenAIChatCompletionPlan(_ planObject: [String: Any]) throws -> Data {
        let planData = try JSONSerialization.data(withJSONObject: planObject, options: [.sortedKeys])
        let planString = String(decoding: planData, as: UTF8.self)
        return try encodeOpenAIChatCompletionContent(planString)
    }

    // MARK: - F17: App Routing Rules, Exclusion Stores & Custom User Actions (5 Tests)

    @Test("T2-F17-01: Invalid regex pattern in AppRoutingRuleStore is rejected on upsert and skipped safely when loaded from disk")
    @MainActor
    func invalidRegexPatternRejectedAndSkippedSafely() async throws {
        let harness = E2EM7Harness(prefix: "t2f1701")
        defer { harness.teardown() }

        try await harness.bootstrap()
        let opsStage = try await harness.stageManager.createStage(name: "Ops", mode: .bentoBox)

        // 1. Live upsert rejects malformed regex with typed AppRoutingRuleError.invalidTitleRegex.
        let malformedRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Terminal",
            titleRegex: "[unclosed(",
            targetStageID: opsStage.id,
            targetStageName: "Ops"
        )
        do {
            try harness.ruleStore.upsertRule(malformedRule)
            Issue.record("Expected AppRoutingRuleError.invalidTitleRegex for malformed pattern '[unclosed('")
        } catch let error as AppRoutingRuleError {
            switch error {
            case let .invalidTitleRegex(pattern, reason):
                #expect(pattern == "[unclosed(")
                #expect(!reason.isEmpty)
            default:
                Issue.record("Expected .invalidTitleRegex, got \(error)")
            }
        }
        #expect(harness.ruleStore.allRules().isEmpty)
        #expect(
            harness.ruleStore.match(
                candidate: AppRoutingMatchCandidate(bundleIdentifier: "com.apple.Terminal", title: "[unclosed("),
                stages: harness.stageManager.stages
            ) == nil
        )

        // 2. Pre-persisted malformed regex in app-routing-rules.json loads cleanly, skips invalid rule at runtime,
        //    and continues evaluating valid rules without crashing.
        let badPersistedID = UUID()
        let validRuleID = UUID()
        let document = AppRoutingRulesDocument(
            routingRules: [
                AppRoutingRule(
                    id: badPersistedID,
                    bundleIdentifier: "com.apple.Terminal",
                    titleRegex: "[unclosed(",
                    targetStageID: opsStage.id,
                    targetStageName: "Ops"
                ),
                AppRoutingRule(
                    id: validRuleID,
                    bundleIdentifier: "com.apple.Safari",
                    titleRegex: ".*Docs.*",
                    targetStageID: opsStage.id,
                    targetStageName: "Ops"
                ),
            ]
        )
        try harness.workspace.durableFile.writeAtomically(document, to: harness.workspace.paths.appRoutingRulesURL)

        let loadOutcome = try harness.ruleStore.load()
        if case .loaded = loadOutcome {
            // Expected
        } else {
            Issue.record("Expected .loaded outcome when loading document with malformed regex rule, got \(loadOutcome)")
        }

        let terminalDecision = harness.ruleStore.match(
            candidate: AppRoutingMatchCandidate(bundleIdentifier: "com.apple.Terminal", title: "[unclosed("),
            stages: harness.stageManager.stages
        )
        #expect(terminalDecision == nil)

        let safariDecision = harness.ruleStore.match(
            candidate: AppRoutingMatchCandidate(bundleIdentifier: "com.apple.Safari", title: "Swift Docs"),
            stages: harness.stageManager.stages
        )
        #expect(safariDecision?.rule.id == validRuleID)
        #expect(safariDecision?.resolvedStageID == opsStage.id)
    }

    @Test("T2-F17-02: Conflicting priority rules for com.apple.Safari resolve deterministically without oscillation")
    @MainActor
    func conflictingPriorityRulesResolveDeterministically() async throws {
        let harness = E2EM7Harness(prefix: "t2f1702")
        defer { harness.teardown() }

        try await harness.bootstrap()
        let researchStage = try await harness.stageManager.createStage(name: "Research", mode: .native)
        let workStage = try await harness.stageManager.createStage(name: "Work", mode: .bentoBox)

        // Equal priority & equal specificity: deterministic tie-breaker chooses earliest rule consistently.
        let ruleA = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            priority: 0,
            targetStageID: researchStage.id,
            targetStageName: researchStage.name
        )
        let ruleB = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            priority: 0,
            targetStageID: workStage.id,
            targetStageName: workStage.name
        )
        try harness.ruleStore.upsertRule(ruleA)
        try harness.ruleStore.upsertRule(ruleB)

        let genericCandidate = AppRoutingMatchCandidate(bundleIdentifier: "com.apple.Safari", title: "Home")
        var observedEqualPriorityStageIDs: Set<StageID> = []
        for _ in 0..<20 {
            let decision = try #require(
                harness.ruleStore.match(candidate: genericCandidate, stages: harness.stageManager.stages)
            )
            observedEqualPriorityStageIDs.insert(try #require(decision.resolvedStageID))
            #expect(decision.rule.id == ruleA.id)
        }
        #expect(observedEqualPriorityStageIDs == [researchStage.id])

        // Higher specificity (bundle + titleRegex) beats generic equal-priority rule.
        let specificRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            titleRegex: ".*Sprint.*",
            priority: 0,
            targetStageID: workStage.id,
            targetStageName: workStage.name
        )
        try harness.ruleStore.upsertRule(specificRule)

        let sprintCandidate = AppRoutingMatchCandidate(bundleIdentifier: "com.apple.Safari", title: "Sprint Board")
        for _ in 0..<10 {
            let decision = try #require(
                harness.ruleStore.match(candidate: sprintCandidate, stages: harness.stageManager.stages)
            )
            #expect(decision.rule.id == specificRule.id)
            #expect(decision.resolvedStageID == workStage.id)
        }

        // Higher explicit priority beats earlier generic rules even without titleRegex.
        let highPriorityRule = AppRoutingRule(
            bundleIdentifier: "com.apple.Safari",
            priority: 100,
            targetStageID: workStage.id,
            targetStageName: workStage.name
        )
        try harness.ruleStore.upsertRule(highPriorityRule)

        for _ in 0..<20 {
            let decision = try #require(
                harness.ruleStore.match(candidate: genericCandidate, stages: harness.stageManager.stages)
            )
            #expect(decision.rule.id == highPriorityRule.id)
            #expect(decision.resolvedStageID == workStage.id)
        }
    }

    @Test("T2-F17-03: Real UserActionProcessSupervisor captures non-zero exit cleanly and terminates & reaps timed-out child processes")
    @MainActor
    func processSupervisorNonZeroExitAndTimeoutReaping() async throws {
        let harness = E2EM7Harness(prefix: "t2f1703")
        defer { harness.teardown() }

        // 1. Direct supervisor non-zero exit (/usr/bin/false -> exit code 1).
        let falseResult = try await harness.processSupervisor.runCommand(
            SupervisedProcessRequest(executablePath: "/usr/bin/false")
        )
        #expect(falseResult.exitCode == 1)
        #expect(falseResult.succeeded == false)
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        // 2. Runner surfaces typed UserActionExecutionError.commandFailed on non-zero exit.
        let falseAction = UserActionRecord(
            name: "Fail Fast",
            kind: .command,
            target: "/usr/bin/false"
        )
        try harness.userActionLibrary.upsertAction(falseAction)
        await #expect(throws: UserActionExecutionError.commandFailed(exitCode: 1, stderr: "")) {
            _ = try await harness.userActionRunner.run(id: falseAction.id)
        }
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        // 3. Direct supervisor timeout termination (/bin/sleep 30 with timeout = 0.2s).
        do {
            _ = try await harness.processSupervisor.runCommand(
                SupervisedProcessRequest(
                    executablePath: "/bin/sleep",
                    arguments: ["30"],
                    timeout: .milliseconds(200),
                    terminationGracePeriod: .milliseconds(50)
                )
            )
            Issue.record("Expected UserActionProcessError.timedOut for /bin/sleep 30 with 0.2s timeout")
        } catch let error as UserActionProcessError {
            switch error {
            case let .timedOut(partialResult):
                #expect(partialResult.exitCode != 0)
                #expect(partialResult.duration < .seconds(5))
            default:
                Issue.record("Expected .timedOut, got \(error)")
            }
        }
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        // 4. Verify child process spawned via UserActionRunner timeout is actually terminated & reaped (ESRCH).
        let slowSleepAction = UserActionRecord(
            name: "Sleep Timeout Reap Check",
            kind: .command,
            target: "/bin/sh",
            arguments: ["-c", "echo $$; exec /bin/sleep 30"],
            timeoutSeconds: 0.2
        )
        try harness.userActionLibrary.upsertAction(slowSleepAction)

        do {
            _ = try await harness.userActionRunner.run(id: slowSleepAction.id)
            Issue.record("Expected UserActionProcessError.timedOut from UserActionRunner")
        } catch let error as UserActionProcessError {
            switch error {
            case let .timedOut(partialResult):
                #expect(partialResult.exitCode != 0)
                #expect(partialResult.duration < .seconds(5))
                let trimmedPID = partialResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if let childPID = pid_t(trimmedPID), childPID > 0 {
                    // Child must already be terminated & reaped (no zombie/orphan leak).
                    let probe = Darwin.kill(childPID, 0)
                    #expect(probe == -1)
                    #expect(Darwin.errno == ESRCH)
                }
            default:
                Issue.record("Expected .timedOut, got \(error)")
            }
        }
        #expect(harness.processSupervisor.activeExecutionCount == 0)
    }

    @Test("T2-F17-04: Missing command executable and invalid file/app paths return typed execution errors without crashing")
    @MainActor
    func missingExecutableAndInvalidFilePathsReturnTypedErrors() async throws {
        let harness = E2EM7Harness(prefix: "t2f1704")
        defer { harness.teardown() }

        let missingBinaryPath = "/nonexistent/bin/foo-\(UUID().uuidString)"
        let missingFilePath = "/nonexistent/docs/missing-\(UUID().uuidString).txt"
        let missingAppPath = "/nonexistent/Applications/NoSuchApp-\(UUID().uuidString).app"

        // 1. Real UserActionProcessSupervisor rejects missing command executable with .invalidExecutable.
        let badCommand = UserActionRecord(
            name: "Missing Binary",
            kind: .command,
            target: missingBinaryPath
        )
        try harness.userActionLibrary.upsertAction(badCommand)
        await #expect(throws: UserActionProcessError.invalidExecutable(missingBinaryPath)) {
            _ = try await harness.userActionRunner.run(id: badCommand.id)
        }
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        // 2. Runner surfaces injected missing-file error cleanly via E2EFakeWorkspaceActionLauncher.
        harness.workspaceActionLauncher.setFileError(
            UserActionExecutionError.fileNotFound(missingFilePath),
            forTarget: missingFilePath
        )
        let badFileAction = UserActionRecord(
            name: "Missing File",
            kind: .openFile,
            target: missingFilePath
        )
        try harness.userActionLibrary.upsertAction(badFileAction)
        await #expect(throws: UserActionExecutionError.fileNotFound(missingFilePath)) {
            _ = try await harness.userActionRunner.run(id: badFileAction.id)
        }
        #expect(harness.workspaceActionLauncher.openFileCalls == [missingFilePath])

        // 3. LiveWorkspaceActionLauncher itself rejects nonexistent file/app paths before invoking NSWorkspace.
        let liveLauncher = LiveWorkspaceActionLauncher()
        await #expect(throws: UserActionExecutionError.fileNotFound(missingFilePath)) {
            try await liveLauncher.openFile(target: missingFilePath)
        }
        await #expect(throws: UserActionExecutionError.applicationNotFound(missingAppPath)) {
            try await liveLauncher.openApplication(target: missingAppPath, arguments: [])
        }
    }

    @Test("T2-F17-05: Corrupt app-routing-rules.json and user-actions.json are quarantined to .corrupt and reset to empty valid stores")
    @MainActor
    func corruptRulesAndUserActionsQuarantinedToCorruptAndResetEmpty() async throws {
        let harness = E2EM7Harness(prefix: "t2f1705")
        defer { harness.teardown() }

        let rulesURL = harness.workspace.paths.appRoutingRulesURL
        let actionsURL = harness.workspace.paths.userActionsURL

        try harness.workspace.writeRawData(Data("{corrupt-routing-rules".utf8), to: rulesURL)
        try harness.workspace.writeRawData(Data("not-valid-actions-json!!!".utf8), to: actionsURL)

        let rulesOutcome = try harness.ruleStore.load()
        let actionsOutcome = try harness.userActionLibrary.load()

        if case .quarantined = rulesOutcome {
            // Expected
        } else {
            Issue.record("Expected .quarantined outcome for corrupt app-routing-rules.json, got \(rulesOutcome)")
        }

        if case .quarantined = actionsOutcome {
            // Expected
        } else {
            Issue.record("Expected .quarantined outcome for corrupt user-actions.json, got \(actionsOutcome)")
        }

        #expect(!FileManager.default.fileExists(atPath: rulesURL.path))
        #expect(!FileManager.default.fileExists(atPath: actionsURL.path))

        let corruptRulesFiles = try harness.workspace.corruptFiles(matchingFileNamePrefix: "app-routing-rules.json")
        let corruptActionsFiles = try harness.workspace.corruptFiles(matchingFileNamePrefix: "user-actions.json")
        #expect(corruptRulesFiles.count == 1)
        #expect(corruptActionsFiles.count == 1)

        #expect(harness.ruleStore.allRules().isEmpty)
        #expect(harness.ruleStore.popupBundleIDs().isEmpty)
        #expect(harness.ruleStore.stageExcludedBundleIDs().isEmpty)
        #expect(harness.ruleStore.tileIgnoredBundleIDs().isEmpty)
        #expect(harness.userActionLibrary.allActions().isEmpty)

        // Stores remain writable after quarantine recovery.
        try harness.ruleStore.upsertRule(
            AppRoutingRule(bundleIdentifier: "com.apple.Terminal", targetStageName: "Ops")
        )
        try harness.userActionLibrary.upsertAction(
            UserActionRecord(name: "Echo OK", kind: .command, target: "/bin/echo", arguments: ["ok"])
        )
        #expect(harness.ruleStore.allRules().count == 1)
        #expect(harness.userActionLibrary.allActions().count == 1)
    }

    // MARK: - F18: AI Staging Orchestration, BYO Transport, Prompts & 15 AI Actions (6 Tests)

    @Test("T2-F18-01: Empty prompt and missing Keychain API keys (.openAI / .anthropic) reject locally with 0 HTTP calls")
    @MainActor
    func emptyPromptAndMissingAPIKeyRejectLocallyWithZeroHTTPCalls() async throws {
        let harness = E2EM7Harness(prefix: "t2f1801")
        defer { harness.teardown() }

        try await harness.bootstrap()

        // 1. Empty & whitespace-only prompts fail locally before touching transport.
        await #expect(throws: AIStagingManagerError.emptyPrompt) {
            _ = try await harness.aiManager.preparePlan(prompt: "")
        }
        await #expect(throws: AIStagingManagerError.emptyPrompt) {
            _ = try await harness.aiManager.preparePlan(prompt: "   \n\t  ")
        }
        #expect(harness.aiManager.phase == .idle)
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.httpTransport.recordedRequests.isEmpty)

        // 2. Missing Keychain API key for .openAI and .anthropic rejects locally with 0 HTTP calls.
        #expect(harness.byoTransport.hasAPIKey(for: .openAI) == false)
        #expect(harness.byoTransport.hasAPIKey(for: .anthropic) == false)

        await #expect(throws: AIStagingTransportError.missingAPIKey(.openAI)) {
            _ = try await harness.aiManager.preparePlan(
                prompt: "Organize my coding workspace",
                providerOverride: .openAI,
                modelOverride: "gpt-4o"
            )
        }
        #expect(harness.httpTransport.recordedRequests.isEmpty)
        #expect(harness.aiManager.pendingPlan == nil)
        if case .failed = harness.aiManager.phase {
            // Expected
        } else {
            Issue.record("Expected .failed phase after missing OpenAI key, got \(harness.aiManager.phase)")
        }

        await #expect(throws: AIStagingTransportError.missingAPIKey(.anthropic)) {
            _ = try await harness.aiManager.preparePlan(
                prompt: "Organize my coding workspace",
                providerOverride: .anthropic,
                modelOverride: "claude-3-7-sonnet-latest"
            )
        }
        #expect(harness.httpTransport.recordedRequests.isEmpty)
        #expect(harness.aiManager.pendingPlan == nil)

        // 3. Non-loopback .openAICompatible also rejects missing key locally (0 HTTP calls),
        //    whereas loopback .openAICompatible permits unauthenticated local endpoints when configured.
        await #expect(throws: AIStagingTransportError.missingAPIKey(.openAICompatible)) {
            _ = try await harness.aiManager.preparePlan(
                prompt: "Organize my coding workspace",
                providerOverride: .openAICompatible,
                endpointOverride: "https://remote-llm.example.com/v1/chat/completions",
                modelOverride: "llama-3.3-70b"
            )
        }
        #expect(harness.httpTransport.recordedRequests.isEmpty)

        let validLocalBody = try encodeOpenAIChatCompletionPlan([
            "summary": "No-op local plan",
            "actions": [],
            "warnings": [],
        ])
        harness.httpTransport.enqueueResponse(statusCode: 200, data: validLocalBody)
        let localPlan = try await harness.aiManager.preparePlan(
            prompt: "Organize locally",
            providerOverride: .openAICompatible,
            endpointOverride: "http://127.0.0.1:11434/v1/chat/completions",
            modelOverride: "local-model"
        )
        #expect(localPlan.steps.isEmpty)
        #expect(harness.httpTransport.recordedRequests.count == 1)
    }

    @Test("T2-F18-02: HTTP 401, 429, 500 and URLError(.timedOut) surface typed transport errors with zero stage mutations")
    @MainActor
    func httpStatusErrorsAndTimeoutLeaveStagesUnchanged() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1801, pid: 201, title: "Editor", isFocused: true)
        let w2 = E2ELayoutFixtures.makeTrackedWindow(id: 1802, pid: 202, title: "Docs")
        let harness = E2EM7Harness(
            prefix: "t2f1802",
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        try harness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)

        let baselineStages = harness.stageManager.stages
        let baselineActiveID = harness.stageManager.activeStageID
        let baselineOpCount = harness.frameApplier.operations.count

        // 1. HTTP 401 Unauthorized
        try harness.httpTransport.enqueueResponse(
            statusCode: 401,
            jsonObject: ["error": ["message": "Invalid API key"]]
        )
        await #expect(throws: AIStagingTransportError.httpError(statusCode: 401, message: "Invalid API key")) {
            _ = try await harness.aiManager.preparePlan(prompt: "Split windows", providerOverride: .openAI)
        }

        // 2. HTTP 429 Rate Limit
        try harness.httpTransport.enqueueResponse(
            statusCode: 429,
            jsonObject: ["error": ["message": "Rate limit exceeded"]]
        )
        await #expect(throws: AIStagingTransportError.httpError(statusCode: 429, message: "Rate limit exceeded")) {
            _ = try await harness.aiManager.preparePlan(prompt: "Split windows", providerOverride: .openAI)
        }

        // 3. HTTP 500 Server Error
        harness.httpTransport.enqueueResponse(statusCode: 500, string: "Internal Server Error")
        await #expect(throws: AIStagingTransportError.httpError(statusCode: 500, message: "Internal Server Error")) {
            _ = try await harness.aiManager.preparePlan(prompt: "Split windows", providerOverride: .openAI)
        }

        // 4. URLError(.timedOut)
        harness.httpTransport.enqueueError(URLError(.timedOut))
        do {
            _ = try await harness.aiManager.preparePlan(prompt: "Split windows", providerOverride: .openAI)
            Issue.record("Expected AIStagingTransportError.networkError for URLError(.timedOut)")
        } catch let error as AIStagingTransportError {
            switch error {
            case let .networkError(reason):
                #expect(!reason.isEmpty)
            default:
                Issue.record("Expected .networkError, got \(error)")
            }
        }

        #expect(harness.httpTransport.recordedRequests.count == 4)
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.aiManager.canUndo == false)
        if case .failed = harness.aiManager.phase {
            // Expected
        } else {
            Issue.record("Expected .failed phase after transport errors, got \(harness.aiManager.phase)")
        }
        #expect(harness.stageManager.stages == baselineStages)
        #expect(harness.stageManager.activeStageID == baselineActiveID)
        #expect(harness.frameApplier.operations.count == baselineOpCount)
    }

    @Test("T2-F18-03: Malformed, truncated, non-JSON, and hallucinated action responses reject cleanly with 0 actions executed")
    @MainActor
    func malformedAndHallucinatedAIResponsesRejectedSafely() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1811, pid: 211, title: "Terminal", isFocused: true)
        let harness = E2EM7Harness(
            prefix: "t2f1803",
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        try harness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)

        let baselineStages = harness.stageManager.stages
        let baselineOpCount = harness.frameApplier.operations.count

        // 1. Non-JSON top-level HTTP body
        harness.httpTransport.enqueueResponse(statusCode: 200, string: "<html>502 Bad Gateway</html>")
        // 2. Non-JSON prose inside OpenAI message content
        harness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionContent("Sure! Here is a summary without JSON.")
        )
        // 3. Truncated JSON inside OpenAI message content
        harness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionContent("{\"summary\":\"Truncated\",\"actions\":[{\"type\":\"createStage\",\"name\":")
        )
        // 4. Hallucinated unknown action type ("deleteHardDrive")
        harness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionPlan([
                "summary": "Hallucinated action",
                "actions": [
                    ["type": "deleteHardDrive", "path": "/"]
                ],
            ])
        )
        // 5. Non-HTTP URLResponse
        harness.httpTransport.enqueueNonHTTPResponse(data: Data("raw".utf8))

        for index in 1...5 {
            do {
                _ = try await harness.aiManager.preparePlan(
                    prompt: "Reorganize workspace attempt \(index)",
                    providerOverride: .openAI
                )
                Issue.record("Expected AIStagingTransportError.invalidResponseFormat for malformed payload #\(index)")
            } catch let error as AIStagingTransportError {
                switch error {
                case let .invalidResponseFormat(reason):
                    #expect(!reason.isEmpty)
                default:
                    Issue.record("Expected .invalidResponseFormat for case #\(index), got \(error)")
                }
            }

            #expect(harness.aiManager.pendingPlan == nil)
            if case .failed = harness.aiManager.phase {
                // Expected
            } else {
                Issue.record("Expected .failed phase for case #\(index), got \(harness.aiManager.phase)")
            }
        }

        #expect(harness.httpTransport.recordedRequests.count == 5)
        #expect(harness.stageManager.stages == baselineStages)
        #expect(harness.frameApplier.operations.count == baselineOpCount)
    }

    @Test("T2-F18-04: Invalid steps (unknown WindowID / closing sole Stage) refuse selection, and mid-batch failure rolls back atomically")
    @MainActor
    func invalidStepsRefusedAndMidBatchFailureRollsBack() async throws {
        // Part A: Validation + Review gate refusal for unknown WindowID and closing sole occupied Stage
        let w1 = E2ELayoutFixtures.makeTrackedWindow(id: 1821, pid: 221, title: "MainWin", isFocused: true)
        let harness = E2EM7Harness(
            prefix: "t2f1804a",
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        try harness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)

        let soleStage = try #require(harness.stageManager.activeStage)

        harness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionPlan([
                "summary": "Invalid plan with unknown window and closing sole stage",
                "actions": [
                    [
                        "type": "moveWindow",
                        "windowID": 999_999,
                        "targetStageID": soleStage.id.rawValue.uuidString,
                    ],
                    [
                        "type": "closeStage",
                        "stageID": soleStage.id.rawValue.uuidString,
                    ],
                ],
            ])
        )

        let invalidPlan = try await harness.aiManager.preparePlan(
            prompt: "Move nonexistent window and close sole stage",
            providerOverride: .openAI
        )
        #expect(invalidPlan.steps.count == 2)
        #expect(invalidPlan.steps[0].validation.isValid == false)
        #expect(invalidPlan.steps[1].validation.isValid == false)
        #expect(invalidPlan.steps[0].isSelected == false)
        #expect(invalidPlan.steps[1].isSelected == false)
        #expect(invalidPlan.selectedValidStepCount == 0)

        // toggleStepSelection and setAllStepsSelected refuse invalid steps.
        harness.aiManager.toggleStepSelection(stepID: invalidPlan.steps[0].id)
        harness.aiManager.toggleStepSelection(stepID: invalidPlan.steps[1].id)
        harness.aiManager.setAllStepsSelected(true)
        #expect(harness.aiManager.pendingPlan?.steps[0].isSelected == false)
        #expect(harness.aiManager.pendingPlan?.steps[1].isSelected == false)
        #expect(harness.aiManager.pendingPlan?.selectedValidStepCount == 0)

        await #expect(throws: AIStagingManagerError.noSelectedExecutableSteps) {
            _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        }
        #expect(harness.stageManager.stages.count == 1)
        #expect(harness.stageManager.stage(for: soleStage.id)?.windows == [w1.windowID])

        // Part B: Mid-batch execution failure (createStage succeeds, subsequent launchApp fails) triggers atomic rollback.
        let w2 = E2ELayoutFixtures.makeTrackedWindow(id: 1822, pid: 222, title: "Project", isFocused: true)
        let rollbackHarness = E2EM7Harness(
            prefix: "t2f1804b",
            initialWindows: [w2],
            focusedWindowID: w2.windowID
        )
        defer { rollbackHarness.teardown() }

        try await rollbackHarness.bootstrap()
        try rollbackHarness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)
        rollbackHarness.appLauncher.setFailingBundleIDs(["com.invalid.FailingApp"])

        let originalStage = try #require(rollbackHarness.stageManager.activeStage)

        rollbackHarness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionPlan([
                "summary": "Create temporary stage then fail launching app",
                "actions": [
                    [
                        "type": "createStage",
                        "name": "Temp AI Stage",
                        "mode": "bentoBox",
                        "switchToStage": true,
                    ],
                    [
                        "type": "launchApp",
                        "bundleIdentifier": "com.invalid.FailingApp",
                    ],
                ],
            ])
        )

        let rollbackPlan = try await rollbackHarness.aiManager.preparePlan(
            prompt: "Create Temp AI Stage and launch com.invalid.FailingApp",
            providerOverride: .openAI
        )
        #expect(rollbackPlan.steps.count == 2)
        #expect(rollbackPlan.steps.allSatisfy { $0.validation.isValid && $0.isSelected })

        do {
            _ = try await rollbackHarness.aiManager.confirmAndExecutePendingPlan()
            Issue.record("Expected AIStagingManagerError.executionFailed at step 1")
        } catch let error as AIStagingManagerError {
            switch error {
            case let .executionFailed(stepIndex, reason):
                #expect(stepIndex == 1)
                #expect(!reason.isEmpty)
            default:
                Issue.record("Expected .executionFailed, got \(error)")
            }
        }

        // Created stage was automatically deleted and active stage/window restored.
        #expect(rollbackHarness.stageManager.stages.count == 1)
        #expect(rollbackHarness.stageManager.activeStageID == originalStage.id)
        #expect(rollbackHarness.stageManager.activeStage?.name == originalStage.name)
        #expect(rollbackHarness.stageManager.activeStage?.windows == [w2.windowID])
        #expect(rollbackHarness.appLauncher.launchedBundleIDs == ["com.invalid.FailingApp"])
        #expect(rollbackHarness.aiManager.pendingPlan == nil)
        #expect(rollbackHarness.aiManager.canUndo == false)
        if case .failed = rollbackHarness.aiManager.phase {
            // Expected
        } else {
            Issue.record("Expected .failed phase after mid-batch rollback, got \(rollbackHarness.aiManager.phase)")
        }
    }

    @Test("T2-F18-05: Unresolved @ mention is flagged safely while leaving prompt literal, and corrupt ai-prompts.json is quarantined")
    @MainActor
    func unresolvedMentionAndCorruptAIPromptsHandledGracefully() async throws {
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1831,
            pid: 231,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Reference",
            isFocused: true
        )
        let harness = E2EM7Harness(
            prefix: "t2f1805",
            initialWindows: [w1],
            focusedWindowID: w1.windowID,
            seedBuiltInPrompts: false
        )
        defer { harness.teardown() }

        try await harness.bootstrap()

        // 1. Corrupt ai-prompts.json -> quarantined to .corrupt and built-ins restored cleanly.
        let promptsURL = harness.workspace.paths.aiPromptsURL
        try harness.workspace.writeRawData(Data("{corrupt-ai-prompts-json".utf8), to: promptsURL)

        let loadOutcome = try harness.promptLibrary.load(ensureBuiltInsPresent: true)
        if case .quarantined = loadOutcome {
            // Expected
        } else {
            Issue.record("Expected .quarantined outcome for corrupt ai-prompts.json, got \(loadOutcome)")
        }
        #expect(!FileManager.default.fileExists(atPath: promptsURL.path))
        let corruptPromptFiles = try harness.workspace.corruptFiles(matchingFileNamePrefix: "ai-prompts.json")
        #expect(corruptPromptFiles.count == 1)
        #expect(harness.promptLibrary.allPrompts().count == AIPromptLibrary.builtInPrompts.count)
        #expect(harness.promptLibrary.providerSettings().provider == .openAI)

        // 2. Unresolved @ mention is flagged in report and preserved literally in prompt.
        let promptWithMissingMention = "Organize @NonExistentApp"
        let report = harness.aiManager.resolveMentions(in: promptWithMissingMention)
        #expect(report.hasIssues == true)
        #expect(report.resolvedEntities.isEmpty)
        #expect(report.ambiguousMentions.isEmpty)
        #expect(report.unresolvedMentions.map(\.rawText) == ["@NonExistentApp"])

        try harness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)
        harness.httpTransport.enqueueResponse(
            statusCode: 200,
            data: try encodeOpenAIChatCompletionPlan([
                "summary": "Handled literal prompt safely",
                "actions": [],
                "warnings": [],
            ])
        )

        let plan = try await harness.aiManager.preparePlan(
            prompt: promptWithMissingMention,
            providerOverride: .openAI
        )
        #expect(plan.prompt == promptWithMissingMention)
        #expect(plan.mentionReport.unresolvedMentions.map(\.rawText) == ["@NonExistentApp"])
        #expect(harness.httpTransport.recordedRequests.count == 1)
        let sentBodyData = try #require(harness.httpTransport.recordedRequests.first?.httpBody)
        let sentBodyText = String(decoding: sentBodyData, as: UTF8.self)
        #expect(sentBodyText.contains("@NonExistentApp"))
    }

    @Test("T2-F18-06: Large 100-window snapshot bounds/serializes cleanly and invalid custom base URL is rejected before transport")
    @MainActor
    func large100WindowSnapshotAndInvalidCustomBaseURL() async throws {
        let windows100: [TrackedWindow] = (1...100).map { idx in
            let longTitle = idx == 1 ? String(repeating: "A", count: 180) : "Window \(idx)"
            return E2ELayoutFixtures.makeTrackedWindow(
                id: UInt32(5000 + idx),
                pid: pid_t(300 + idx),
                bundleIdentifier: "com.example.App\(idx % 10)",
                appName: "App\(idx % 10)",
                title: longTitle,
                frame: CGRect(x: Double(idx * 10), y: Double(idx * 5), width: 640, height: 480),
                isFocused: idx == 1
            )
        }

        let harness = E2EM7Harness(
            prefix: "t2f1806",
            initialWindows: windows100,
            focusedWindowID: windows100.first?.windowID,
            privacyOptions: AIStagingPrivacyOptions(maxWindows: 100)
        )
        defer { harness.teardown() }

        try await harness.bootstrap()

        // 1. 100-window snapshot captures & serializes/decodes cleanly, and truncates overly long titles.
        let fullSnapshot = harness.aiManager.captureSnapshot()
        #expect(fullSnapshot.windows.count == 100)
        let firstTitle = try #require(fullSnapshot.windows.first?.title)
        #expect(firstTitle.count == 120)
        #expect(firstTitle.hasSuffix("…"))

        let jsonString = try fullSnapshot.encodedJSONString(prettyPrinted: false)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedFull = try decoder.decode(AIStagingSnapshot.self, from: Data(jsonString.utf8))
        #expect(decodedFull.windows.count == 100)
        #expect(decodedFull.stages.count == fullSnapshot.stages.count)

        // Default maxWindows (80) bounds 100 windows safely.
        harness.aiManager.privacyOptions = AIStagingPrivacyOptions()
        let boundedSnapshot = harness.aiManager.captureSnapshot()
        #expect(boundedSnapshot.windows.count == 80)

        // 2. Invalid custom base URL is rejected locally before HTTP transport is ever invoked.
        try harness.byoTransport.saveAPIKey("sk-e2e-test-key", for: .openAI)
        try harness.byoTransport.saveAPIKey("sk-ant-test-key", for: .anthropic)
        try harness.byoTransport.saveAPIKey("sk-compat-test-key", for: .openAICompatible)

        try harness.promptLibrary.updateProviderSettings(
            provider: .openAICompatible,
            endpointURLString: "not a url",
            modelIdentifier: "local-model"
        )
        await #expect(throws: AIStagingTransportError.invalidEndpoint("not a url")) {
            _ = try await harness.aiManager.preparePlan(prompt: "Organize windows")
        }

        await #expect(throws: AIStagingTransportError.invalidEndpoint("not a url")) {
            _ = try await harness.aiManager.preparePlan(
                prompt: "Organize windows",
                providerOverride: .openAI,
                endpointOverride: "not a url",
                modelOverride: "gpt-4o"
            )
        }

        await #expect(throws: AIStagingTransportError.invalidEndpoint("ftp://invalid.example.com/v1/messages")) {
            _ = try await harness.aiManager.preparePlan(
                prompt: "Organize windows",
                providerOverride: .anthropic,
                endpointOverride: "ftp://invalid.example.com/v1/messages",
                modelOverride: "claude-3-7-sonnet-latest"
            )
        }

        #expect(harness.httpTransport.recordedRequests.isEmpty)
    }
}
