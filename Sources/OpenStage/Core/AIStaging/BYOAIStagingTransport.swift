import OpenStagePersistence
import OpenStageSystem
import Foundation

/// HTTP transport abstraction enabling deterministic request/response tests without network calls.
public protocol HTTPTransporting: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

private final class EphemeralRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url ?? task.currentRequest?.url,
              let nextURL = request.url,
              Self.isSameOrigin(originalURL, nextURL) else {
            OpenStageLog.ai.warning("Blocked cross-origin HTTP redirect for AI Staging request.")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        let lScheme = lhs.scheme?.lowercased()
        let rScheme = rhs.scheme?.lowercased()
        let lHost = lhs.host?.lowercased()
        let rHost = rhs.host?.lowercased()
        let lPort = lhs.port ?? (lScheme == "https" ? 443 : 80)
        let rPort = rhs.port ?? (rScheme == "https" ? 443 : 80)
        return lScheme == rScheme && lHost == rHost && lPort == rPort
    }
}

/// Live `URLSession`-backed `HTTPTransporting` using an ephemeral zero-cache session that blocks cross-origin redirects.
public struct URLSessionHTTPTransport: HTTPTransporting, Sendable {
    private static let redirectGuardDelegate = EphemeralRedirectGuardDelegate()
    private static let sharedEphemeralSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: redirectGuardDelegate, delegateQueue: nil)
    }()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.sharedEphemeralSession
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

/// Request sent to an `AIStagingTransporting` provider.
public struct AIStagingTransportRequest: Sendable, Equatable {
    public let provider: AIProviderKind
    public let endpointURLString: String?
    public let modelIdentifier: String
    public let systemPrompt: String
    public let userPrompt: String
    public let snapshot: AIStagingSnapshot
    public let resolvedMentions: [AIResolvedEntity]
    public let conversationHistory: [AIStagingChatMessage]
    public let temperature: Double
    public let maxTokens: Int
    public let useOpenAIResponsesAPI: Bool

    public init(
        provider: AIProviderKind,
        endpointURLString: String? = nil,
        modelIdentifier: String,
        systemPrompt: String = "",
        userPrompt: String,
        snapshot: AIStagingSnapshot,
        resolvedMentions: [AIResolvedEntity] = [],
        conversationHistory: [AIStagingChatMessage] = [],
        temperature: Double = 0.1,
        maxTokens: Int = 2048,
        useOpenAIResponsesAPI: Bool = false
    ) {
        self.provider = provider
        self.endpointURLString = endpointURLString
        self.modelIdentifier = modelIdentifier
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.snapshot = snapshot
        self.resolvedMentions = resolvedMentions
        self.conversationHistory = conversationHistory
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.useOpenAIResponsesAPI = useOpenAIResponsesAPI
    }
}

/// Decoded AI Staging plan returned by an LLM provider.
public struct AIStagingPlanPayload: Codable, Sendable, Equatable {
    public let summary: String
    public let actions: [AIStagingAction]
    public let warnings: [String]

    public init(
        summary: String,
        actions: [AIStagingAction],
        warnings: [String] = []
    ) {
        self.summary = summary
        self.actions = actions
        self.warnings = warnings
    }

    private enum CodingKeys: String, CodingKey {
        case summary
        case actions
        case warnings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.actions = try container.decode([AIStagingAction].self, forKey: .actions)
        self.warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}

/// Optional token usage telemetry reported by AI providers.
public struct AITokenUsage: Codable, Sendable, Equatable {
    public let inputTokens: Int?
    public let outputTokens: Int?

    public init(inputTokens: Int?, outputTokens: Int?) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

/// Full response returned by `AIStagingTransporting`.
public struct AIStagingTransportResponse: Sendable, Equatable {
    public let rawText: String
    public let plan: AIStagingPlanPayload
    public let provider: AIProviderKind
    public let modelIdentifier: String
    public let usage: AITokenUsage?

    public init(
        rawText: String,
        plan: AIStagingPlanPayload,
        provider: AIProviderKind,
        modelIdentifier: String,
        usage: AITokenUsage? = nil
    ) {
        self.rawText = rawText
        self.plan = plan
        self.provider = provider
        self.modelIdentifier = modelIdentifier
        self.usage = usage
    }
}

/// Errors produced by `BYOAIStagingTransport` and `AppleFoundationModelsTransport`.
public enum AIStagingTransportError: Error, Sendable, Equatable, LocalizedError {
    case missingAPIKey(AIProviderKind)
    case invalidEndpoint(String)
    case emptyModelIdentifier
    case httpError(statusCode: Int, message: String)
    case invalidResponseFormat(String)
    case networkError(String)
    case onDeviceModelUnavailable(OnDeviceModelUnavailableReason)

    public var errorDescription: String? {
        switch self {
        case let .missingAPIKey(provider):
            return "API key for \(provider.rawValue) is missing from Keychain."
        case let .invalidEndpoint(url):
            return "Invalid AI provider endpoint URL '\(url)'."
        case .emptyModelIdentifier:
            return "AI model identifier cannot be empty."
        case let .httpError(statusCode, message):
            return "AI provider returned HTTP \(statusCode): \(message)"
        case let .invalidResponseFormat(reason):
            return "AI response could not be parsed as an AIStagingPlanPayload: \(reason)"
        case let .networkError(reason):
            return "AI network request failed: \(reason)"
        case let .onDeviceModelUnavailable(reason):
            return reason.defaultDescription
        }
    }
}

/// Protocol abstracting AI Staging LLM transport for deterministic testing.
public protocol AIStagingTransporting: Sendable {
    func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse
}

/// Provider metadata helpers without retroactive `CaseIterable` conformance on `AIProviderKind`.
public enum AIProviderMetadata {
    public static let supportedProviders: [AIProviderKind] = [.appleIntelligence, .openAI, .anthropic, .openAICompatible]

    public static func displayName(for provider: AIProviderKind) -> String {
        switch provider {
        case .appleIntelligence: return "Apple Intelligence (On-Device)"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .openAICompatible: return "OpenAI-Compatible"
        }
    }

    public static func defaultModel(for provider: AIProviderKind) -> String {
        switch provider {
        case .appleIntelligence: return "apple-on-device"
        case .openAI: return "gpt-4o"
        case .anthropic: return "claude-3-7-sonnet-latest"
        case .openAICompatible: return "local-model"
        }
    }

    public static func defaultEndpoint(for provider: AIProviderKind) -> String {
        switch provider {
        case .appleIntelligence: return ""
        case .openAI: return "https://api.openai.com/v1/chat/completions"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .openAICompatible: return "http://127.0.0.1:11434/v1/chat/completions"
        }
    }

    public static func isOnDevice(_ provider: AIProviderKind) -> Bool {
        provider == .appleIntelligence
    }
}

/// Bring-Your-Own-AI HTTP transport supporting OpenAI (Chat Completions & Responses API),
/// Anthropic Claude Messages API, and custom OpenAI-compatible endpoints.
/// API keys are stored/retrieved strictly via `SecretStoring` (Keychain) and never persisted to JSON or logged.
public final class BYOAIStagingTransport: AIStagingTransporting, @unchecked Sendable {
    public static let defaultAnthropicVersion = "2023-06-01"

    public let secretStore: any SecretStoring
    public let httpTransport: any HTTPTransporting
    public let onDeviceTransport: AppleFoundationModelsTransport
    public let requestTimeoutSeconds: TimeInterval
    public let allowUnauthenticatedLocalEndpoint: Bool

    public init(
        secretStore: any SecretStoring = KeychainSecretStore(),
        httpTransport: any HTTPTransporting = URLSessionHTTPTransport(),
        onDeviceTransport: AppleFoundationModelsTransport = AppleFoundationModelsTransport(),
        requestTimeoutSeconds: TimeInterval = 45.0,
        allowUnauthenticatedLocalEndpoint: Bool = true
    ) {
        self.secretStore = secretStore
        self.httpTransport = httpTransport
        self.onDeviceTransport = onDeviceTransport
        self.requestTimeoutSeconds = max(5.0, requestTimeoutSeconds)
        self.allowUnauthenticatedLocalEndpoint = allowUnauthenticatedLocalEndpoint
    }

    // MARK: - Keychain Secret Management

    public static func keychainAccount(for provider: AIProviderKind) -> String {
        "ai.apiKey.\(provider.rawValue)"
    }

    public func saveAPIKey(_ apiKey: String, for provider: AIProviderKind) throws {
        guard provider != .appleIntelligence else { return }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = Self.keychainAccount(for: provider)
        if trimmed.isEmpty {
            try secretStore.deleteSecret(account: account)
        } else {
            try secretStore.saveStringSecret(trimmed, account: account)
        }
    }

    public func loadAPIKey(for provider: AIProviderKind) throws -> String? {
        guard provider != .appleIntelligence else { return nil }
        guard let raw = try secretStore.loadStringSecret(account: Self.keychainAccount(for: provider)) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func deleteAPIKey(for provider: AIProviderKind) throws {
        guard provider != .appleIntelligence else { return }
        try secretStore.deleteSecret(account: Self.keychainAccount(for: provider))
    }

    public func hasAPIKey(for provider: AIProviderKind) -> Bool {
        guard provider != .appleIntelligence else { return false }
        return secretStore.hasSecret(account: Self.keychainAccount(for: provider))
    }

    public static func isReasoningModel(_ model: String) -> Bool {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return base == "o1" || base.hasPrefix("o1-")
            || base == "o3" || base.hasPrefix("o3-")
            || base == "o4" || base.hasPrefix("o4-")
            || base == "gpt-5" || base.hasPrefix("gpt-5-")
    }

    // MARK: - Request Execution

    public func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
        if request.provider == .appleIntelligence {
            return try await onDeviceTransport.sendStagingRequest(request)
        }

        let model = request.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw AIStagingTransportError.emptyModelIdentifier
        }

        let endpointURL = try resolveEndpointURL(for: request)
        let apiKey = try loadAPIKey(for: request.provider)

        if apiKey == nil {
            let isLoopbackLocal = request.provider == .openAICompatible
                && allowUnauthenticatedLocalEndpoint
                && Self.isLoopbackHost(endpointURL.host)
            if !isLoopbackLocal {
                throw AIStagingTransportError.missingAPIKey(request.provider)
            }
        }

        let urlRequest = try buildURLRequest(
            for: request,
            endpointURL: endpointURL,
            model: model,
            apiKey: apiKey
        )

        OpenStageLog.ai.info(
            "Sending AI staging request (provider: \(request.provider.rawValue, privacy: .public), model: \(model, privacy: .public))"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await httpTransport.data(for: urlRequest)
        } catch {
            throw AIStagingTransportError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIStagingTransportError.invalidResponseFormat("Response was not an HTTPURLResponse.")
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            let errorSnippet = Self.extractErrorMessage(from: data) ?? String(decoding: data, as: UTF8.self)
            throw AIStagingTransportError.httpError(
                statusCode: httpResponse.statusCode,
                message: String(errorSnippet.prefix(300))
            )
        }

        let extracted = try extractTextAndUsage(
            from: data,
            provider: request.provider,
            useOpenAIResponsesAPI: request.useOpenAIResponsesAPI,
            endpointURL: endpointURL
        )
        let plan = try Self.decodePlanPayload(fromRawText: extracted.text)

        return AIStagingTransportResponse(
            rawText: extracted.text,
            plan: plan,
            provider: request.provider,
            modelIdentifier: model,
            usage: extracted.usage
        )
    }

    // MARK: - URL & Payload Construction

    public static func normalizeEndpointURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        return components.url ?? url
    }

    public static func isResponsesEndpoint(_ url: URL) -> Bool {
        var path = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path).lowercased()
        while path.hasSuffix("/") {
            path.removeLast()
        }
        return path.hasSuffix("/responses")
    }

    public static func resolveEndpointURL(
        provider: AIProviderKind,
        endpointURLString: String?,
        useOpenAIResponsesAPI: Bool = false
    ) throws -> URL {
        let raw = endpointURLString?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .appleIntelligence:
            throw AIStagingTransportError.invalidEndpoint("appleIntelligence")

        case .openAI:
            if let raw, !raw.isEmpty {
                guard let url = URL(string: raw), isValidHTTPURL(url) else {
                    throw AIStagingTransportError.invalidEndpoint(raw)
                }
                return normalizeEndpointURL(url)
            }
            let defaultURL = useOpenAIResponsesAPI
                ? "https://api.openai.com/v1/responses"
                : "https://api.openai.com/v1/chat/completions"
            return URL(string: defaultURL)!

        case .anthropic:
            if let raw, !raw.isEmpty {
                guard let url = URL(string: raw), isValidHTTPURL(url) else {
                    throw AIStagingTransportError.invalidEndpoint(raw)
                }
                return normalizeEndpointURL(url)
            }
            return URL(string: "https://api.anthropic.com/v1/messages")!

        case .openAICompatible:
            guard let raw, !raw.isEmpty,
                  let parsed = URL(string: raw),
                  isValidHTTPURL(parsed) else {
                throw AIStagingTransportError.invalidEndpoint(raw ?? "")
            }
            var url = normalizeEndpointURL(parsed)
            let lowerPath = url.path.lowercased()
            if !lowerPath.hasSuffix("/chat/completions") && !lowerPath.hasSuffix("/responses") {
                if lowerPath.isEmpty || lowerPath == "/" {
                    url = url.appendingPathComponent("v1")
                }
                if useOpenAIResponsesAPI {
                    url = url.appendingPathComponent("responses")
                } else {
                    url = url.appendingPathComponent("chat").appendingPathComponent("completions")
                }
            }
            return url
        }
    }

    public static func makeConnectionTestURLRequest(
        provider: AIProviderKind,
        endpointURL: URL,
        model: String,
        apiKey: String?,
        timeoutSeconds: TimeInterval
    ) throws -> URLRequest {
        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any]
        switch provider {
        case .appleIntelligence:
            throw AIStagingTransportError.invalidEndpoint("appleIntelligence")

        case .openAI, .openAICompatible:
            if let apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            if isResponsesEndpoint(endpointURL) {
                payload = ["model": model, "input": "ping", "max_output_tokens": 16]
            } else if isReasoningModel(model) {
                payload = [
                    "model": model,
                    "max_completion_tokens": 16,
                    "messages": [["role": "user", "content": "ping"]]
                ]
            } else {
                payload = [
                    "model": model,
                    "max_tokens": 1,
                    "messages": [["role": "user", "content": "ping"]]
                ]
            }
        case .anthropic:
            if let apiKey {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            urlRequest.setValue(defaultAnthropicVersion, forHTTPHeaderField: "anthropic-version")
            payload = [
                "model": model,
                "max_tokens": 1,
                "messages": [["role": "user", "content": "ping"]]
            ]
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return urlRequest
    }

    func resolveEndpointURL(for request: AIStagingTransportRequest) throws -> URL {
        try Self.resolveEndpointURL(
            provider: request.provider,
            endpointURLString: request.endpointURLString,
            useOpenAIResponsesAPI: request.useOpenAIResponsesAPI
        )
    }

    private func buildURLRequest(
        for request: AIStagingTransportRequest,
        endpointURL: URL,
        model: String,
        apiKey: String?
    ) throws -> URLRequest {
        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = requestTimeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let composedSystem = Self.buildComposedSystemPrompt(systemPrompt: request.systemPrompt)
        let historyTurns: [[String: String]] = request.conversationHistory.compactMap { msg in
            let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, msg.role != .system else { return nil }
            return ["role": msg.role.rawValue, "content": trimmed]
        }

        let isReasoning = Self.isReasoningModel(model)
        let bodyObject: [String: Any]
        switch request.provider {
        case .appleIntelligence:
            throw AIStagingTransportError.invalidEndpoint("appleIntelligence")

        case .openAI:
            if let apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            let useResponses = request.useOpenAIResponsesAPI || Self.isResponsesEndpoint(endpointURL)
            if useResponses {
                let composedUser = try Self.buildComposedUserPrompt(
                    userPrompt: request.userPrompt,
                    snapshot: request.snapshot,
                    resolvedMentions: request.resolvedMentions,
                    conversationHistory: request.conversationHistory
                )
                var obj: [String: Any] = [
                    "model": model,
                    "instructions": composedSystem,
                    "input": composedUser,
                    "max_output_tokens": request.maxTokens
                ]
                if !isReasoning {
                    obj["temperature"] = request.temperature
                }
                bodyObject = obj
            } else {
                let composedUser = try Self.buildComposedUserPrompt(
                    userPrompt: request.userPrompt,
                    snapshot: request.snapshot,
                    resolvedMentions: request.resolvedMentions,
                    conversationHistory: []
                )
                var messages: [[String: String]] = [
                    ["role": "system", "content": composedSystem]
                ]
                messages.append(contentsOf: historyTurns)
                messages.append(["role": "user", "content": composedUser])
                var obj: [String: Any] = [
                    "model": model,
                    "response_format": ["type": "json_object"],
                    "messages": messages
                ]
                if isReasoning {
                    obj["max_completion_tokens"] = request.maxTokens
                } else {
                    obj["temperature"] = request.temperature
                    obj["max_tokens"] = request.maxTokens
                }
                bodyObject = obj
            }

        case .anthropic:
            if let apiKey {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            urlRequest.setValue(Self.defaultAnthropicVersion, forHTTPHeaderField: "anthropic-version")
            let composedUser = try Self.buildComposedUserPrompt(
                userPrompt: request.userPrompt,
                snapshot: request.snapshot,
                resolvedMentions: request.resolvedMentions,
                conversationHistory: []
            )
            var messages = historyTurns
            messages.append(["role": "user", "content": composedUser])
            bodyObject = [
                "model": model,
                "max_tokens": request.maxTokens,
                "temperature": request.temperature,
                "system": composedSystem,
                "messages": messages
            ]

        case .openAICompatible:
            if let apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            let useResponses = request.useOpenAIResponsesAPI || Self.isResponsesEndpoint(endpointURL)
            if useResponses {
                let composedUser = try Self.buildComposedUserPrompt(
                    userPrompt: request.userPrompt,
                    snapshot: request.snapshot,
                    resolvedMentions: request.resolvedMentions,
                    conversationHistory: request.conversationHistory
                )
                var obj: [String: Any] = [
                    "model": model,
                    "instructions": composedSystem,
                    "input": composedUser,
                    "max_output_tokens": request.maxTokens
                ]
                if !isReasoning {
                    obj["temperature"] = request.temperature
                }
                bodyObject = obj
            } else {
                let composedUser = try Self.buildComposedUserPrompt(
                    userPrompt: request.userPrompt,
                    snapshot: request.snapshot,
                    resolvedMentions: request.resolvedMentions,
                    conversationHistory: []
                )
                var messages: [[String: String]] = [
                    ["role": "system", "content": composedSystem]
                ]
                messages.append(contentsOf: historyTurns)
                messages.append(["role": "user", "content": composedUser])
                var obj: [String: Any] = [
                    "model": model,
                    "messages": messages
                ]
                if isReasoning {
                    obj["max_completion_tokens"] = request.maxTokens
                } else {
                    obj["temperature"] = request.temperature
                    obj["max_tokens"] = request.maxTokens
                }
                bodyObject = obj
            }
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: bodyObject, options: [.sortedKeys])
        return urlRequest
    }

    public static func buildComposedSystemPrompt(systemPrompt: String = "") -> String {
        var parts: [String] = [
            "You are OpenStage AI Staging planner. Propose precise macOS window and Stage operations.",
            AIStagingAction.jsonSchemaDescription
        ]
        let customSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customSystem.isEmpty {
            parts.append(customSystem)
        }
        return parts.joined(separator: "\n\n")
    }

    public static func buildComposedUserPrompt(
        userPrompt: String,
        snapshot: AIStagingSnapshot,
        resolvedMentions: [AIResolvedEntity] = [],
        conversationHistory: [AIStagingChatMessage] = [],
        prettyPrintedSnapshot: Bool = false
    ) throws -> String {
        let snapshotJSON = try snapshot.encodedJSONString(prettyPrinted: prettyPrintedSnapshot)
        var sections: [String] = []
        let historyLines: [String] = conversationHistory.compactMap { msg in
            let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, msg.role != .system else { return nil }
            return "[\(msg.role.rawValue)] \(trimmed)"
        }
        if !historyLines.isEmpty {
            sections.append("Conversation History:\n\(historyLines.joined(separator: "\n"))")
        }
        let trimmedPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        sections.append("User Request:\n\(trimmedPrompt.isEmpty ? "(Prompt Preview — no request text entered yet)" : trimmedPrompt)")
        if !resolvedMentions.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let mentionsData = try encoder.encode(resolvedMentions)
            let mentionsJSON = String(decoding: mentionsData, as: UTF8.self)
            sections.append("Resolved @ Mentions:\n\(mentionsJSON)")
        }
        sections.append("Current Workspace Snapshot:\n\(snapshotJSON)")
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Response Parsing

    private func extractTextAndUsage(
        from data: Data,
        provider: AIProviderKind,
        useOpenAIResponsesAPI: Bool,
        endpointURL: URL
    ) throws -> (text: String, usage: AITokenUsage?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIStagingTransportError.invalidResponseFormat("Top-level HTTP body is not a JSON object.")
        }

        switch provider {
        case .appleIntelligence:
            throw AIStagingTransportError.invalidResponseFormat("On-device requests do not use HTTP response extraction.")

        case .anthropic:
            guard let contentArray = root["content"] as? [[String: Any]] else {
                throw AIStagingTransportError.invalidResponseFormat("Anthropic response missing 'content' array.")
            }
            let textParts = contentArray.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }
            let joined = textParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                throw AIStagingTransportError.invalidResponseFormat("Anthropic response contained no text blocks.")
            }
            let usageDict = root["usage"] as? [String: Any]
            let usage = usageDict.map {
                AITokenUsage(
                    inputTokens: $0["input_tokens"] as? Int,
                    outputTokens: $0["output_tokens"] as? Int
                )
            }
            return (joined, usage)

        case .openAI, .openAICompatible:
            let usageDict = root["usage"] as? [String: Any]
            let usage = usageDict.map {
                AITokenUsage(
                    inputTokens: ($0["prompt_tokens"] as? Int) ?? ($0["input_tokens"] as? Int),
                    outputTokens: ($0["completion_tokens"] as? Int) ?? ($0["output_tokens"] as? Int)
                )
            }

            let isResponses = useOpenAIResponsesAPI || Self.isResponsesEndpoint(endpointURL)
            if isResponses || root["output_text"] != nil || root["output"] != nil {
                if let outputText = root["output_text"] as? String,
                   !outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (outputText, usage)
                }
                if let outputItems = root["output"] as? [[String: Any]] {
                    var texts: [String] = []
                    for item in outputItems {
                        if let content = item["content"] as? [[String: Any]] {
                            for chunk in content {
                                if let text = chunk["text"] as? String {
                                    texts.append(text)
                                }
                            }
                        }
                    }
                    let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty {
                        return (joined, usage)
                    }
                }
            }

            guard let choices = root["choices"] as? [[String: Any]],
                  let firstChoice = choices.first,
                  let message = firstChoice["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw AIStagingTransportError.invalidResponseFormat("OpenAI response missing choices[0].message.content.")
            }
            return (content, usage)
        }
    }

    /// Sends a lightweight single-turn JSON completion request reusing configured provider, endpoint, and Keychain credentials.
    public func completeRawJSON(
        systemPrompt: String,
        userPrompt: String,
        provider: AIProviderKind,
        endpointURLString: String?,
        modelIdentifier: String,
        useOpenAIResponsesAPI: Bool = false,
        maxTokens: Int = 1024,
        temperature: Double = 0.1
    ) async throws -> String {
        guard provider != .appleIntelligence else {
            throw AIStagingTransportError.invalidEndpoint("appleIntelligence")
        }
        let model = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw AIStagingTransportError.emptyModelIdentifier
        }
        let endpointURL = try Self.resolveEndpointURL(
            provider: provider,
            endpointURLString: endpointURLString,
            useOpenAIResponsesAPI: useOpenAIResponsesAPI
        )
        let apiKey = try loadAPIKey(for: provider)
        if apiKey == nil {
            let isLoopbackLocal = provider == .openAICompatible
                && allowUnauthenticatedLocalEndpoint
                && Self.isLoopbackHost(endpointURL.host)
            if !isLoopbackLocal {
                throw AIStagingTransportError.missingAPIKey(provider)
            }
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = requestTimeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let isReasoning = Self.isReasoningModel(model)
        let bodyObject: [String: Any]
        switch provider {
        case .appleIntelligence:
            throw AIStagingTransportError.invalidEndpoint("appleIntelligence")
        case .anthropic:
            if let apiKey {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            urlRequest.setValue(Self.defaultAnthropicVersion, forHTTPHeaderField: "anthropic-version")
            bodyObject = [
                "model": model,
                "max_tokens": maxTokens,
                "temperature": temperature,
                "system": systemPrompt,
                "messages": [["role": "user", "content": userPrompt]]
            ]
        case .openAI, .openAICompatible:
            if let apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            let useResponses = useOpenAIResponsesAPI || Self.isResponsesEndpoint(endpointURL)
            if useResponses {
                var obj: [String: Any] = [
                    "model": model,
                    "instructions": systemPrompt,
                    "input": userPrompt,
                    "max_output_tokens": maxTokens
                ]
                if !isReasoning {
                    obj["temperature"] = temperature
                }
                bodyObject = obj
            } else {
                var obj: [String: Any] = [
                    "model": model,
                    "response_format": ["type": "json_object"],
                    "messages": [
                        ["role": "system", "content": systemPrompt],
                        ["role": "user", "content": userPrompt]
                    ]
                ]
                if isReasoning {
                    obj["max_completion_tokens"] = maxTokens
                } else {
                    obj["temperature"] = temperature
                    obj["max_tokens"] = maxTokens
                }
                bodyObject = obj
            }
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: bodyObject, options: [.sortedKeys])
        let (data, response) = try await httpTransport.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIStagingTransportError.invalidResponseFormat("Response was not an HTTPURLResponse.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let errorSnippet = Self.extractErrorMessage(from: data) ?? String(decoding: data, as: UTF8.self)
            throw AIStagingTransportError.httpError(
                statusCode: httpResponse.statusCode,
                message: String(errorSnippet.prefix(300))
            )
        }
        let extracted = try extractTextAndUsage(
            from: data,
            provider: provider,
            useOpenAIResponsesAPI: useOpenAIResponsesAPI,
            endpointURL: endpointURL
        )
        return extracted.text
    }

    public static func extractJSONCandidates(fromRawText rawText: String) -> [String] {
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = stripMarkdownCodeFences(rawText)
        var candidates: [String] = []
        var seen = Set<String>()
        func appendCandidate(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                candidates.append(trimmed)
            }
        }
        let fencedBlocks = extractFencedBlocks(in: rawText)
        for block in fencedBlocks where block.language == "json" { appendCandidate(block.content) }
        for block in fencedBlocks where block.language != "json" { appendCandidate(block.content) }
        appendCandidate(cleaned)
        appendCandidate(trimmedRaw)
        for obj in extractBalancedJSONObjects(in: cleaned) { appendCandidate(obj) }
        for obj in extractBalancedJSONObjects(in: trimmedRaw) { appendCandidate(obj) }
        return candidates
    }

    public static func decodePlanPayload(fromRawText rawText: String) throws -> AIStagingPlanPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = stripMarkdownCodeFences(rawText)

        var candidates: [String] = []
        var seen = Set<String>()
        func appendCandidate(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                candidates.append(trimmed)
            }
        }

        let fencedBlocks = extractFencedBlocks(in: rawText)
        for block in fencedBlocks where block.language == "json" {
            appendCandidate(block.content)
        }
        for block in fencedBlocks where block.language != "json" {
            appendCandidate(block.content)
        }

        appendCandidate(cleaned)
        appendCandidate(trimmedRaw)

        for obj in extractBalancedJSONObjects(in: cleaned) {
            appendCandidate(obj)
        }
        for obj in extractBalancedJSONObjects(in: trimmedRaw) {
            appendCandidate(obj)
        }

        var lastError: Error?
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8) else { continue }
            do {
                return try decoder.decode(AIStagingPlanPayload.self, from: data)
            } catch {
                if lastError == nil {
                    lastError = error
                }
            }
        }

        let reason = lastError?.localizedDescription ?? "Response text did not contain a valid AIStagingPlanPayload JSON object."
        throw AIStagingTransportError.invalidResponseFormat(reason)
    }

    public static func stripMarkdownCodeFences(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let afterOpen = trimmed.index(trimmed.startIndex, offsetBy: 3)
            var body: String
            if let closeRange = trimmed.range(of: "```", range: afterOpen..<trimmed.endIndex) {
                let inner = trimmed[afterOpen..<closeRange.lowerBound]
                if let firstNewline = inner.firstIndex(of: "\n") {
                    body = String(inner[inner.index(after: firstNewline)...])
                } else {
                    body = stripSingleLineJSONTag(String(inner))
                }
            } else if let firstNewline = trimmed.firstIndex(of: "\n") {
                body = String(trimmed[trimmed.index(after: firstNewline)...])
            } else {
                body = stripSingleLineJSONTag(String(trimmed[afterOpen...]))
            }
            return body.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let blocks = extractFencedBlocks(in: trimmed)
        if let jsonBlock = blocks.first(where: { $0.language == "json" }) {
            return jsonBlock.content
        }
        if let firstBlock = blocks.first {
            return firstBlock.content
        }
        return trimmed
    }

    private static func stripSingleLineJSONTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("json") {
            let afterTag = trimmed.index(trimmed.startIndex, offsetBy: 4)
            if afterTag == trimmed.endIndex || trimmed[afterTag].isWhitespace || trimmed[afterTag] == "{" {
                return String(trimmed[afterTag...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    private static func extractFencedBlocks(in text: String) -> [(language: String, content: String)] {
        var blocks: [(language: String, content: String)] = []
        var searchStart = text.startIndex

        while searchStart < text.endIndex,
              let openRange = text.range(of: "```", range: searchStart..<text.endIndex) {
            let afterOpen = openRange.upperBound
            guard afterOpen < text.endIndex,
                  let closeRange = text.range(of: "```", range: afterOpen..<text.endIndex) else {
                break
            }

            let inner = text[afterOpen..<closeRange.lowerBound]
            let language: String
            let content: String
            if let newline = inner.firstIndex(of: "\n") {
                language = inner[..<newline].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                content = String(inner[inner.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let rawInner = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
                let stripped = stripSingleLineJSONTag(rawInner)
                language = (stripped.count != rawInner.count) ? "json" : ""
                content = stripped
            }

            if !content.isEmpty {
                blocks.append((language: language, content: content))
            }
            searchStart = closeRange.upperBound
        }

        return blocks
    }

    private static func extractBalancedJSONObjects(in text: String) -> [String] {
        var objects: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var objectStart: String.Index?

        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if depth == 0 {
                if ch == "{" {
                    objectStart = index
                    depth = 1
                    inString = false
                    escaped = false
                }
            } else if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0, let start = objectStart {
                        objects.append(String(text[start...index]))
                        objectStart = nil
                    }
                }
            }
            index = text.index(after: index)
        }

        return objects
    }

    public static func isValidHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return isLoopbackHost(host)
        }
        return false
    }

    public static func isLoopbackHost(_ host: String?) -> Bool {
        guard let lower = host?.lowercased() else { return false }
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1"
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let errObj = root["error"] as? [String: Any], let msg = errObj["message"] as? String {
            return msg
        }
        if let msg = root["message"] as? String {
            return msg
        }
        return nil
    }
}
