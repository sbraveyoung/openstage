import Foundation
import OpenStagePersistence
import OpenStageSystem
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - On-Device Apple Intelligence Availability & Generator Abstraction

public enum OnDeviceModelUnavailableReason: Sendable, Equatable {
    case unsupportedOS
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case custom(String)

    public var localizationKey: String {
        switch self {
        case .unsupportedOS:
            return "ai_v2.on_device.unavailable_os"
        case .deviceNotEligible:
            return "ai_v2.on_device.unavailable_device"
        case .appleIntelligenceNotEnabled:
            return "ai_v2.on_device.unavailable_disabled"
        case .modelNotReady:
            return "ai_v2.on_device.unavailable_not_ready"
        case .custom:
            return "ai_v2.on_device.unavailable_generic"
        }
    }

    public var defaultDescription: String {
        switch self {
        case .unsupportedOS:
            return "On-device Apple Intelligence requires macOS 26.0 or newer."
        case .deviceNotEligible:
            return "This Mac cannot run on-device Apple Intelligence."
        case .appleIntelligenceNotEnabled:
            return "Enable Apple Intelligence in System Settings."
        case .modelNotReady:
            return "Apple Intelligence model is preparing."
        case let .custom(message):
            return message
        }
    }
}

public enum OnDeviceModelAvailability: Sendable, Equatable {
    case available
    case unavailable(OnDeviceModelUnavailableReason)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var unavailableReason: OnDeviceModelUnavailableReason? {
        if case let .unavailable(reason) = self { return reason }
        return nil
    }
}

/// Injectable abstraction over Apple's on-device `FoundationModels` runtime so tests
/// can deterministically exercise prompt composition, JSON plan decoding, and unavailable
/// hardware/OS handling on any macOS 14.0+ machine.
public protocol OnDeviceLanguageModelGenerating: Sendable {
    func checkAvailability() -> OnDeviceModelAvailability
    func generateJSONResponse(
        instructions: String,
        prompt: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String
}

/// Live on-device generator backed by `FoundationModels` (`SystemLanguageModel.default` /
/// `LanguageModelSession`) when compiled with the macOS 26.0+ SDK and executed on macOS 26.0+.
public struct LiveAppleFoundationModelsGenerator: OnDeviceLanguageModelGenerating, Sendable {
    public init() {}

    public func checkAvailability() -> OnDeviceModelAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return Self.checkFoundationModelsAvailability()
        }
        #endif
        return .unavailable(.unsupportedOS)
    }

    public func generateJSONResponse(
        instructions: String,
        prompt: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await Self.generateWithFoundationModels(
                instructions: instructions,
                prompt: prompt,
                temperature: temperature,
                maxTokens: maxTokens
            )
        }
        #endif
        throw AIStagingTransportError.onDeviceModelUnavailable(.unsupportedOS)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func checkFoundationModelsAvailability() -> OnDeviceModelAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case let .unavailable(reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(.deviceNotEligible)
            case .appleIntelligenceNotEnabled:
                return .unavailable(.appleIntelligenceNotEnabled)
            case .modelNotReady:
                return .unavailable(.modelNotReady)
            @unknown default:
                return .unavailable(.custom("On-device Apple Intelligence is unavailable."))
            }
        }
    }

    @available(macOS 26.0, *)
    private static func generateWithFoundationModels(
        instructions: String,
        prompt: String,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        let availability = checkFoundationModelsAvailability()
        if case let .unavailable(reason) = availability {
            throw AIStagingTransportError.onDeviceModelUnavailable(reason)
        }

        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            instructions: Instructions(instructions)
        )
        let options = GenerationOptions(
            temperature: min(max(0.0, temperature), 2.0),
            maximumResponseTokens: max(64, maxTokens)
        )
        let response = try await session.respond(to: Prompt(prompt), options: options)
        return response.content
    }
    #endif
}

/// Zero-key, completely offline `AIStagingTransporting` powered by on-device Apple Intelligence
/// (`FoundationModels`). Never reads Keychain secrets and never makes network requests.
public final class AppleFoundationModelsTransport: AIStagingTransporting, Sendable {
    public let generator: any OnDeviceLanguageModelGenerating

    public init(generator: any OnDeviceLanguageModelGenerating = LiveAppleFoundationModelsGenerator()) {
        self.generator = generator
    }

    public func checkAvailability() -> OnDeviceModelAvailability {
        generator.checkAvailability()
    }

    public func sendStagingRequest(_ request: AIStagingTransportRequest) async throws -> AIStagingTransportResponse {
        let availability = generator.checkAvailability()
        if case let .unavailable(reason) = availability {
            throw AIStagingTransportError.onDeviceModelUnavailable(reason)
        }

        let composedSystem = BYOAIStagingTransport.buildComposedSystemPrompt(
            systemPrompt: request.systemPrompt
        )
        let composedUser = try BYOAIStagingTransport.buildComposedUserPrompt(
            userPrompt: request.userPrompt,
            snapshot: request.snapshot,
            resolvedMentions: request.resolvedMentions,
            conversationHistory: request.conversationHistory
        )

        OpenStageLog.ai.info("Sending AI staging request to on-device Apple Intelligence.")

        let rawText: String
        do {
            rawText = try await generator.generateJSONResponse(
                instructions: composedSystem,
                prompt: composedUser,
                temperature: request.temperature,
                maxTokens: request.maxTokens
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let transportError as AIStagingTransportError {
            throw transportError
        } catch {
            throw AIStagingTransportError.invalidResponseFormat(error.localizedDescription)
        }

        let plan = try BYOAIStagingTransport.decodePlanPayload(fromRawText: rawText)
        let trimmedModel = request.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = trimmedModel.isEmpty
            ? AIProviderMetadata.defaultModel(for: .appleIntelligence)
            : trimmedModel

        return AIStagingTransportResponse(
            rawText: rawText,
            plan: plan,
            provider: .appleIntelligence,
            modelIdentifier: resolvedModel,
            usage: nil
        )
    }
}
