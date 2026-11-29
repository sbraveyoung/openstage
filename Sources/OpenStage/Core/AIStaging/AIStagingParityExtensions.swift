import Foundation
import OpenStagePersistence
import os

// MARK: - 28-Provider ModelsDevCatalog & Regional Endpoint Presets (P3-1 / M5)

public enum AIEndpointRegionPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case domestic
    case international
}

public struct ModelsDevProviderDescriptor: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let apiBaseURL: String
    public let domesticBaseURL: String?
    public let internationalBaseURL: String?
    public let defaultModel: String
    public let availableModels: [String]
    public let requiresAPIKey: Bool
    public let isLocal: Bool

    public init(
        id: String,
        displayName: String,
        apiBaseURL: String,
        domesticBaseURL: String? = nil,
        internationalBaseURL: String? = nil,
        defaultModel: String,
        availableModels: [String],
        requiresAPIKey: Bool = true,
        isLocal: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.apiBaseURL = apiBaseURL
        self.domesticBaseURL = domesticBaseURL
        self.internationalBaseURL = internationalBaseURL
        self.defaultModel = defaultModel
        self.availableModels = availableModels
        self.requiresAPIKey = requiresAPIKey
        self.isLocal = isLocal
    }

    public func baseURL(for region: AIEndpointRegionPreset) -> String {
        switch region {
        case .domestic:
            return domesticBaseURL ?? apiBaseURL
        case .international:
            return internationalBaseURL ?? apiBaseURL
        }
    }

    public var hasDistinctRegionalEndpoints: Bool {
        guard let domesticBaseURL, let internationalBaseURL else { return false }
        return domesticBaseURL != internationalBaseURL
    }
}

/// Curated 28-provider model catalog aligned with `ModelsDevCatalog` for BYO AI Staging (P3-1 / M5).
public enum ModelsDevCatalog: Sendable {
    public static let providers: [ModelsDevProviderDescriptor] = [
        ModelsDevProviderDescriptor(
            id: "openai",
            displayName: "OpenAI",
            apiBaseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            availableModels: ["gpt-4o", "gpt-4o-mini", "gpt-4.1", "o3-mini"]
        ),
        ModelsDevProviderDescriptor(
            id: "anthropic",
            displayName: "Anthropic",
            apiBaseURL: "https://api.anthropic.com/v1",
            defaultModel: "claude-3-5-sonnet-latest",
            availableModels: ["claude-3-7-sonnet-latest", "claude-3-5-sonnet-latest", "claude-3-5-haiku-latest"]
        ),
        ModelsDevProviderDescriptor(
            id: "google",
            displayName: "Google Gemini",
            apiBaseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            defaultModel: "gemini-2.5-flash",
            availableModels: ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.0-flash"]
        ),
        ModelsDevProviderDescriptor(
            id: "openrouter",
            displayName: "OpenRouter",
            apiBaseURL: "https://openrouter.ai/api/v1",
            defaultModel: "openai/gpt-4o-mini",
            availableModels: ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "google/gemini-2.5-flash"]
        ),
        ModelsDevProviderDescriptor(
            id: "groq",
            displayName: "Groq",
            apiBaseURL: "https://api.groq.com/openai/v1",
            defaultModel: "llama-3.3-70b-versatile",
            availableModels: ["llama-3.3-70b-versatile", "mixtral-8x7b-32768"]
        ),
        ModelsDevProviderDescriptor(
            id: "deepseek",
            displayName: "DeepSeek",
            apiBaseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            availableModels: ["deepseek-chat", "deepseek-reasoner"]
        ),
        ModelsDevProviderDescriptor(
            id: "mistral",
            displayName: "Mistral AI",
            apiBaseURL: "https://api.mistral.ai/v1",
            defaultModel: "mistral-small-latest",
            availableModels: ["mistral-large-latest", "mistral-small-latest", "codestral-latest"]
        ),
        ModelsDevProviderDescriptor(
            id: "xai",
            displayName: "xAI",
            apiBaseURL: "https://api.x.ai/v1",
            defaultModel: "grok-2-latest",
            availableModels: ["grok-2-latest", "grok-3-mini"]
        ),
        ModelsDevProviderDescriptor(
            id: "ollama",
            displayName: "Ollama (Local)",
            apiBaseURL: "http://127.0.0.1:11434/v1",
            defaultModel: "qwen2.5:7b",
            availableModels: ["qwen2.5:7b", "llama3.2", "mistral"],
            requiresAPIKey: false,
            isLocal: true
        ),
        ModelsDevProviderDescriptor(
            id: "lmstudio",
            displayName: "LM Studio (Local)",
            apiBaseURL: "http://127.0.0.1:1234/v1",
            defaultModel: "local-model",
            availableModels: ["local-model"],
            requiresAPIKey: false,
            isLocal: true
        ),
        ModelsDevProviderDescriptor(
            id: "together",
            displayName: "Together AI",
            apiBaseURL: "https://api.together.xyz/v1",
            defaultModel: "meta-llama/Llama-3.3-70B-Instruct-Turbo",
            availableModels: ["meta-llama/Llama-3.3-70B-Instruct-Turbo", "Qwen/Qwen2.5-72B-Instruct-Turbo"]
        ),
        ModelsDevProviderDescriptor(
            id: "fireworks",
            displayName: "Fireworks AI",
            apiBaseURL: "https://api.fireworks.ai/inference/v1",
            defaultModel: "accounts/fireworks/models/llama-v3p3-70b-instruct",
            availableModels: ["accounts/fireworks/models/llama-v3p3-70b-instruct"]
        ),
        ModelsDevProviderDescriptor(
            id: "perplexity",
            displayName: "Perplexity",
            apiBaseURL: "https://api.perplexity.ai",
            defaultModel: "sonar",
            availableModels: ["sonar", "sonar-pro"]
        ),
        ModelsDevProviderDescriptor(
            id: "cohere",
            displayName: "Cohere",
            apiBaseURL: "https://api.cohere.ai/compatibility/v1",
            defaultModel: "command-r-plus",
            availableModels: ["command-r-plus", "command-r"]
        ),
        ModelsDevProviderDescriptor(
            id: "cerebras",
            displayName: "Cerebras",
            apiBaseURL: "https://api.cerebras.ai/v1",
            defaultModel: "llama-3.3-70b",
            availableModels: ["llama-3.3-70b", "llama3.1-8b"]
        ),
        ModelsDevProviderDescriptor(
            id: "sambanova",
            displayName: "SambaNova",
            apiBaseURL: "https://api.sambanova.ai/v1",
            defaultModel: "Meta-Llama-3.3-70B-Instruct",
            availableModels: ["Meta-Llama-3.3-70B-Instruct"]
        ),
        ModelsDevProviderDescriptor(
            id: "azure-openai",
            displayName: "Azure OpenAI",
            apiBaseURL: "https://YOUR-RESOURCE.openai.azure.com/openai/v1",
            defaultModel: "gpt-4o",
            availableModels: ["gpt-4o", "gpt-4o-mini"]
        ),
        ModelsDevProviderDescriptor(
            id: "aws-bedrock",
            displayName: "AWS Bedrock",
            apiBaseURL: "https://bedrock-runtime.us-east-1.amazonaws.com",
            defaultModel: "anthropic.claude-3-5-sonnet-20241022-v2:0",
            availableModels: ["anthropic.claude-3-5-sonnet-20241022-v2:0"]
        ),
        ModelsDevProviderDescriptor(
            id: "vertex-ai",
            displayName: "Google Vertex AI",
            apiBaseURL: "https://us-central1-aiplatform.googleapis.com/v1beta1/openai",
            defaultModel: "google/gemini-2.5-flash",
            availableModels: ["google/gemini-2.5-flash", "google/gemini-2.5-pro"]
        ),
        ModelsDevProviderDescriptor(
            id: "deepinfra",
            displayName: "DeepInfra",
            apiBaseURL: "https://api.deepinfra.com/v1/openai",
            defaultModel: "meta-llama/Llama-3.3-70B-Instruct",
            availableModels: ["meta-llama/Llama-3.3-70B-Instruct"]
        ),
        ModelsDevProviderDescriptor(
            id: "hyperbolic",
            displayName: "Hyperbolic",
            apiBaseURL: "https://api.hyperbolic.xyz/v1",
            defaultModel: "meta-llama/Llama-3.3-70B-Instruct",
            availableModels: ["meta-llama/Llama-3.3-70B-Instruct"]
        ),
        ModelsDevProviderDescriptor(
            id: "novita",
            displayName: "Novita AI",
            apiBaseURL: "https://api.novita.ai/v3/openai",
            defaultModel: "deepseek/deepseek_v3",
            availableModels: ["deepseek/deepseek_v3"]
        ),
        ModelsDevProviderDescriptor(
            id: "moonshot",
            displayName: "Moonshot (Kimi)",
            apiBaseURL: "https://api.moonshot.cn/v1",
            domesticBaseURL: "https://api.moonshot.cn/v1",
            internationalBaseURL: "https://api.moonshot.ai/v1",
            defaultModel: "moonshot-v1-32k",
            availableModels: ["moonshot-v1-8k", "moonshot-v1-32k", "moonshot-v1-128k"]
        ),
        ModelsDevProviderDescriptor(
            id: "zhipu",
            displayName: "Zhipu AI (GLM)",
            apiBaseURL: "https://open.bigmodel.cn/api/paas/v4",
            domesticBaseURL: "https://open.bigmodel.cn/api/paas/v4",
            internationalBaseURL: "https://api.z.ai/api/paas/v4",
            defaultModel: "glm-4-plus",
            availableModels: ["glm-4-plus", "glm-4-flash"]
        ),
        ModelsDevProviderDescriptor(
            id: "dashscope",
            displayName: "Qwen (DashScope)",
            apiBaseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            domesticBaseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            internationalBaseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
            defaultModel: "qwen-plus",
            availableModels: ["qwen-max", "qwen-plus", "qwen-turbo"]
        ),
        ModelsDevProviderDescriptor(
            id: "minimax",
            displayName: "MiniMax",
            apiBaseURL: "https://api.minimaxi.com/v1",
            domesticBaseURL: "https://api.minimaxi.com/v1",
            internationalBaseURL: "https://api.minimax.io/v1",
            defaultModel: "MiniMax-Text-01",
            availableModels: ["MiniMax-Text-01", "MiniMax-M1"]
        ),
        ModelsDevProviderDescriptor(
            id: "siliconflow",
            displayName: "SiliconFlow",
            apiBaseURL: "https://api.siliconflow.cn/v1",
            domesticBaseURL: "https://api.siliconflow.cn/v1",
            internationalBaseURL: "https://api.siliconflow.com/v1",
            defaultModel: "Qwen/Qwen2.5-72B-Instruct",
            availableModels: ["Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"]
        ),
        ModelsDevProviderDescriptor(
            id: "custom",
            displayName: "Custom OpenAI-Compatible",
            apiBaseURL: "http://127.0.0.1:8080/v1",
            defaultModel: "default",
            availableModels: ["default"],
            requiresAPIKey: false
        )
    ]

    public static func providers(prioritizing region: AIEndpointRegionPreset) -> [ModelsDevProviderDescriptor] {
        switch region {
        case .domestic:
            let domesticIDs = ["dashscope", "moonshot", "zhipu", "minimax", "siliconflow", "deepseek"]
            let preferred = domesticIDs.compactMap { id in providers.first { $0.id == id } }
            let rest = providers.filter { !domesticIDs.contains($0.id) }
            return preferred + rest
        case .international:
            return providers
        }
    }

    public static func descriptorMatchingEndpoint(_ endpointURLString: String) -> ModelsDevProviderDescriptor? {
        let normalized = endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty else { return nil }
        return providers.first { desc in
            [desc.apiBaseURL, desc.domesticBaseURL, desc.internationalBaseURL]
                .compactMap { $0?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                .contains { candidate in
                    normalized == candidate || normalized.hasPrefix(candidate + "/")
                }
        }
    }

    public static func provider(id: String) -> ModelsDevProviderDescriptor? {
        providers.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    public static func search(_ query: String) -> [ModelsDevProviderDescriptor] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return providers }
        return providers.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.id.localizedCaseInsensitiveContains(trimmed)
                || $0.availableModels.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
        }
    }
}

// MARK: - Multi-Turn Streaming AIStagingChatSession (P3-1)

public enum AIStagingChatRole: String, Codable, Sendable, Equatable {
    case system
    case user
    case assistant
}

public struct AIStagingChatMessage: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let role: AIStagingChatRole
    public var content: String
    public var isStreaming: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        role: AIStagingChatRole,
        content: String,
        isStreaming: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.isStreaming = isStreaming
        self.createdAt = createdAt
    }
}

/// Multi-turn streaming conversation session for iterative AI Staging refinement (P3-1).
public final class AIStagingChatSession: @unchecked Sendable {
    private struct State: Sendable {
        var messages: [AIStagingChatMessage] = []
        var activeStreamingMessageID: UUID?
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    public init(systemPrompt: String? = nil) {
        if let systemPrompt, !systemPrompt.isEmpty {
            lock.withLock { state in
                state.messages.append(AIStagingChatMessage(role: .system, content: systemPrompt))
            }
        }
    }

    public var messages: [AIStagingChatMessage] {
        lock.withLock { $0.messages }
    }

    @discardableResult
    public func appendUserMessage(_ text: String) -> AIStagingChatMessage {
        let msg = AIStagingChatMessage(role: .user, content: text)
        lock.withLock { $0.messages.append(msg) }
        return msg
    }

    @discardableResult
    public func beginAssistantStream(initialText: String = "") -> UUID {
        let msg = AIStagingChatMessage(role: .assistant, content: initialText, isStreaming: true)
        lock.withLock { state in
            state.messages.append(msg)
            state.activeStreamingMessageID = msg.id
        }
        return msg.id
    }

    public func appendStreamDelta(_ delta: String, messageID: UUID? = nil) {
        guard !delta.isEmpty else { return }
        lock.withLock { state in
            let targetID = messageID ?? state.activeStreamingMessageID
            guard let targetID,
                  let idx = state.messages.firstIndex(where: { $0.id == targetID }) else {
                return
            }
            state.messages[idx].content += delta
        }
    }

    public func finishAssistantStream(messageID: UUID? = nil) {
        lock.withLock { state in
            let targetID = messageID ?? state.activeStreamingMessageID
            if let targetID,
               let idx = state.messages.firstIndex(where: { $0.id == targetID }) {
                state.messages[idx].isStreaming = false
            }
            if state.activeStreamingMessageID == targetID {
                state.activeStreamingMessageID = nil
            }
        }
    }

    public func reset(preservingSystemPrompt: Bool = true) {
        lock.withLock { state in
            if preservingSystemPrompt {
                state.messages = state.messages.filter { $0.role == .system }
            } else {
                state.messages.removeAll()
            }
            state.activeStreamingMessageID = nil
        }
    }
}

// MARK: - AppGroupStore (P3-1)

public struct AppGroupRecord: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var bundleIdentifiers: [String]
    public var preferredMode: DefaultWindowMode?

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifiers: [String],
        preferredMode: DefaultWindowMode? = nil
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifiers = bundleIdentifiers
        self.preferredMode = preferredMode
    }
}

/// Reusable named app groups referenced by AI Staging instructions and routing workflows (P3-1).
public final class AppGroupStore: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[AppGroupRecord]>(initialState: AppGroupStore.defaultGroups)

    public static let defaultGroups: [AppGroupRecord] = [
        AppGroupRecord(
            name: "Coding",
            bundleIdentifiers: ["com.apple.dt.Xcode", "com.microsoft.VSCode", "net.kovidgoyal.kitty", "com.apple.Terminal"],
            preferredMode: .bentoBox
        ),
        AppGroupRecord(
            name: "Research",
            bundleIdentifiers: ["com.apple.Safari", "com.google.Chrome", "md.obsidian", "com.apple.Preview"],
            preferredMode: .tabbedLayout
        ),
        AppGroupRecord(
            name: "Communication",
            bundleIdentifiers: ["com.apple.mail", "com.tinyspeck.slackmacgap", "com.apple.MobileSMS"],
            preferredMode: .native
        )
    ]

    public init(initialGroups: [AppGroupRecord]? = nil) {
        if let initialGroups {
            lock.withLock { $0 = initialGroups }
        }
    }

    public func allGroups() -> [AppGroupRecord] {
        lock.withLock { $0 }
    }

    public func upsert(_ group: AppGroupRecord) {
        lock.withLock { groups in
            if let idx = groups.firstIndex(where: { $0.id == group.id }) {
                groups[idx] = group
            } else {
                groups.append(group)
            }
        }
    }

    public func delete(id: UUID) {
        lock.withLock { groups in
            groups.removeAll { $0.id == id }
        }
    }

    public func groups(containingBundleIdentifier bundleID: String) -> [AppGroupRecord] {
        let lower = bundleID.lowercased()
        return lock.withLock { groups in
            groups.filter { $0.bundleIdentifiers.contains(where: { $0.lowercased() == lower }) }
        }
    }
}
