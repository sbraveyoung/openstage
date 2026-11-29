@testable import OpenStageCore
@testable import OpenStagePersistence
import Foundation
import Testing

@Suite("M7 Feature #36B — BYOAIStagingTransport & AIPromptLibrary")
struct BYOAIStagingTransportAndPromptLibraryTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-ai-transport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AIPromptLibrary seeds 4 built-ins, protects them from deletion, persists custom prompts, and never writes API keys to JSON")
    func promptLibraryPersistenceAndNoKeyLeakage() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = AppSupportPaths(rootURL: tempDir)
        let library = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        #expect(library.allPrompts().count == 4)

        // Built-in prompt cannot be deleted.
        #expect(throws: AIPromptLibraryError.cannotDeleteBuiltInPrompt(AIPromptLibrary.focusCodingPromptID)) {
            try library.deletePrompt(id: AIPromptLibrary.focusCodingPromptID)
        }

        // Custom prompt CRUD + provider config
        let custom = AIPromptTemplateRecord(name: "Sprint Review", systemPrompt: "Keep Slides & Browser", userPrompt: "Put Keynote left and Safari right")
        try library.upsertPrompt(custom)
        try library.updateProviderSettings(provider: .anthropic, endpointURLString: nil, modelIdentifier: "claude-3-7-sonnet-latest")

        // Store sensitive API key in Keychain (SecretStoring) and verify JSON file never contains it.
        let secretStore = InMemorySecretStore()
        let transport = BYOAIStagingTransport(secretStore: secretStore, httpTransport: FakeHTTPTransport())
        try transport.saveAPIKey("sk-ant-super-secret-value-12345", for: .anthropic)

        let rawJSON = try String(contentsOf: paths.aiPromptsURL, encoding: .utf8)
        #expect(!rawJSON.contains("sk-ant-super-secret-value-12345"))

        // Reload library and verify custom prompt + provider settings survived.
        let reloaded = AIPromptLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        guard case .loaded = try reloaded.load() else {
            Issue.record("Expected .loaded outcome")
            return
        }
        #expect(reloaded.allPrompts().count == 5)
        #expect(reloaded.prompt(id: custom.id)?.name == "Sprint Review")
        #expect(reloaded.providerSettings().provider == .anthropic)

        try reloaded.deletePrompt(id: custom.id)
        #expect(reloaded.allPrompts().count == 4)

        // Corrupt JSON quarantine
        try Data("{corrupt".utf8).write(to: paths.aiPromptsURL)
        guard case .quarantined = try reloaded.load() else {
            Issue.record("Expected .quarantined outcome")
            return
        }
        #expect(reloaded.allPrompts().count == 4)
    }

    @Test("BYOAIStagingTransport builds OpenAI Chat Completions & Responses payloads and parses fenced JSON")
    @MainActor
    func openAIChatAndResponsesPayloads() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir)
        _ = try await harness.stageHarness.manager.createStage(name: "Main")
        let snapshot = harness.aiManager.captureSnapshot()

        let http = FakeHTTPTransport()
        let secretStore = InMemorySecretStore()
        let transport = BYOAIStagingTransport(secretStore: secretStore, httpTransport: http)

        // Missing key error before save
        await #expect(throws: AIStagingTransportError.missingAPIKey(.openAI)) {
            _ = try await transport.sendStagingRequest(
                AIStagingTransportRequest(provider: .openAI, modelIdentifier: "gpt-4o", userPrompt: "Tidy up", snapshot: snapshot)
            )
        }

        try transport.saveAPIKey("sk-openai-test-key", for: .openAI)
        #expect(transport.hasAPIKey(for: .openAI))

        // 1. OpenAI Chat Completions with markdown-fenced JSON response
        try http.enqueueResponse(
            jsonObject: [
                "choices": [
                    ["message": ["content": "```json\n{\"summary\":\"Balance stage\",\"actions\":[{\"type\":\"tileBalance\",\"stageName\":\"Main\"}]}\n```"]]
                ],
                "usage": ["prompt_tokens": 200, "completion_tokens": 35]
            ]
        )

        let chatResp = try await transport.sendStagingRequest(
            AIStagingTransportRequest(provider: .openAI, modelIdentifier: "gpt-4o", userPrompt: "Balance Main", snapshot: snapshot)
        )
        #expect(chatResp.plan.summary == "Balance stage")
        #expect(chatResp.plan.actions == [.tileBalance(stageID: nil, stageName: "Main", displayKey: nil)])
        #expect(chatResp.usage == AITokenUsage(inputTokens: 200, outputTokens: 35))

        let chatReq = http.recordedRequests[0]
        #expect(chatReq.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(chatReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai-test-key")

        // 2. OpenAI Responses API
        try http.enqueueResponse(
            jsonObject: [
                "output_text": "{\"summary\":\"Create coding stage\",\"actions\":[{\"type\":\"createStage\",\"name\":\"Coding\",\"mode\":\"bentoBox\"}]}",
                "usage": ["input_tokens": 180, "output_tokens": 40]
            ]
        )
        let responsesResp = try await transport.sendStagingRequest(
            AIStagingTransportRequest(
                provider: .openAI,
                modelIdentifier: "gpt-4.1",
                userPrompt: "Create Coding stage",
                snapshot: snapshot,
                useOpenAIResponsesAPI: true
            )
        )
        #expect(responsesResp.plan.actions.count == 1)
        #expect(http.recordedRequests[1].url?.absoluteString == "https://api.openai.com/v1/responses")
    }

    @Test("BYOAIStagingTransport supports Anthropic Claude Messages, OpenAI-compatible local endpoints, and HTTP errors")
    @MainActor
    func anthropicAndCompatibleTransport() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir)
        _ = try await harness.stageHarness.manager.createStage(name: "Main")
        let snapshot = harness.aiManager.captureSnapshot()

        let http = FakeHTTPTransport()
        let secretStore = InMemorySecretStore()
        let transport = BYOAIStagingTransport(secretStore: secretStore, httpTransport: http)

        try transport.saveAPIKey("sk-ant-key", for: .anthropic)
        try http.enqueueResponse(
            jsonObject: [
                "content": [
                    ["type": "text", "text": "{\"summary\":\"Rename\",\"actions\":[{\"action\":\"renameStage\",\"stageName\":\"Main\",\"newName\":\"Work\"}]}"]
                ],
                "usage": ["input_tokens": 90, "output_tokens": 22]
            ]
        )

        let claudeResp = try await transport.sendStagingRequest(
            AIStagingTransportRequest(provider: .anthropic, modelIdentifier: "claude-3-7-sonnet-latest", userPrompt: "Rename", snapshot: snapshot)
        )
        #expect(claudeResp.plan.actions == [.renameStage(stageID: nil, stageName: "Main", newName: "Work")])
        let claudeReq = http.recordedRequests[0]
        #expect(claudeReq.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(claudeReq.value(forHTTPHeaderField: "x-api-key") == "sk-ant-key")
        #expect(claudeReq.value(forHTTPHeaderField: "anthropic-version") == BYOAIStagingTransport.defaultAnthropicVersion)

        // Local OpenAI-compatible endpoint without API key (loopback allowed) + URL normalization
        try http.enqueueResponse(
            jsonObject: [
                "choices": [
                    ["message": ["content": "{\"summary\":\"Local plan\",\"actions\":[]}"]]
                ]
            ]
        )
        let localResp = try await transport.sendStagingRequest(
            AIStagingTransportRequest(
                provider: .openAICompatible,
                endpointURLString: "http://127.0.0.1:11434/v1",
                modelIdentifier: "qwen2.5-coder",
                userPrompt: "Test",
                snapshot: snapshot
            )
        )
        #expect(localResp.plan.summary == "Local plan")
        #expect(http.recordedRequests[1].url?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")

        // Non-2xx HTTP error maps cleanly
        try http.enqueueResponse(statusCode: 429, jsonObject: ["error": ["message": "Rate limit exceeded"]])
        await #expect(throws: AIStagingTransportError.httpError(statusCode: 429, message: "Rate limit exceeded")) {
            _ = try await transport.sendStagingRequest(
                AIStagingTransportRequest(
                    provider: .openAICompatible,
                    endpointURLString: "http://127.0.0.1:11434/v1",
                    modelIdentifier: "qwen2.5-coder",
                    userPrompt: "Test",
                    snapshot: snapshot
                )
            )
        }
    }

    @Test("BYOAIStagingTransport decodes fenced JSON preceded by prose and followed by trailing {ignored} braces")
    func decodePlanPayloadProseFenceAndBalancedBraces() throws {
        let proseAndFence = """
        Here is the layout plan for your workspace:
        ```json
        {"summary":"Balance Main","actions":[{"type":"tileBalance","stageName":"Main"}]}
        ```
        Note: {ignored}
        """
        let decodedFenced = try BYOAIStagingTransport.decodePlanPayload(fromRawText: proseAndFence)
        #expect(decodedFenced.summary == "Balance Main")
        #expect(decodedFenced.actions == [.tileBalance(stageID: nil, stageName: "Main", displayKey: nil)])

        let unfencedWithTrailing = """
        Context {ignored1}
        {"summary":"Unfenced {braces} inside string","actions":[{"type":"createStage","name":"Focus"}]}
        Footnote {ignored2}
        """
        let decodedUnfenced = try BYOAIStagingTransport.decodePlanPayload(fromRawText: unfencedWithTrailing)
        #expect(decodedUnfenced.summary == "Unfenced {braces} inside string")
        #expect(decodedUnfenced.actions == [.createStage(name: "Focus", mode: nil, displayKey: nil, switchToStage: nil)])
    }
}
