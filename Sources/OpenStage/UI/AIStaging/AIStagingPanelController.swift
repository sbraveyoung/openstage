import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI

private struct AIStagingPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private final class AIStagingPanelTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: AIStagingPanelBox?
        var submitTask: Task<Void, Never>?
        var executeTask: Task<Void, Never>?
        var undoTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: LiquidGlassPanel?) {
        let wrapped = panel.map(AIStagingPanelBox.init(panel:))
        lock.withLock { $0.panel = wrapped }
    }

    func setSubmitTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.submitTask
            state.submitTask = task
            return prev
        }
        old?.cancel()
    }

    func setExecuteTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.executeTask
            state.executeTask = task
            return prev
        }
        old?.cancel()
    }

    func setUndoTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.undoTask
            state.undoTask = task
            return prev
        }
        old?.cancel()
    }

    func currentTasks() -> [Task<Void, Never>] {
        lock.withLock { state in
            [state.submitTask, state.executeTask, state.undoTask].compactMap { $0 }
        }
    }

    func takeAllForTeardown() -> (
        panel: AIStagingPanelBox?,
        submitTask: Task<Void, Never>?,
        executeTask: Task<Void, Never>?,
        undoTask: Task<Void, Never>?
    ) {
        lock.withLock { state in
            let captured = (state.panel, state.submitTask, state.executeTask, state.undoTask)
            state = State()
            return captured
        }
    }
}

/// Key-input capable, background-draggable subclass of `LiquidGlassPanel` so SwiftUI `TextField`
/// and `SecureField` inside the floating glass panel accept keyboard focus cleanly.
@MainActor
public final class AIStagingGlassPanel: LiquidGlassPanel {
    public override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
        backing: NSWindow.BackingStoreType = .buffered,
        defer flag: Bool = false,
        cornerRadius: CGFloat = ObsidianTheme.panelCornerRadius,
        glassStyle: SystemGlassStyle = .hud,
        tintColor: NSColor? = ObsidianTheme.panelTintNSColor,
        forceVisualEffectFallback: Bool = false
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: backing,
            defer: flag,
            cornerRadius: cornerRadius,
            glassStyle: glassStyle,
            tintColor: tintColor,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        isMovableByWindowBackground = true
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

/// View model bridging `AIStagingView` to `AIStagingPanelController` and `AIStagingManager`
/// using weak references so `LiquidGlassPanel -> NSHostingView -> AIStagingView` never creates a retain cycle.
@MainActor
@Observable
public final class AIStagingViewModel {
    public var promptText: String = ""
    public var changeRequestText: String = ""
    public var customSystemPrompt: String = ""
    public var selectedProvider: AIProviderKind = .openAI
    public var endpointRegion: AIEndpointRegionPreset = .international
    public var endpointURLString: String = ""
    public var modelIdentifier: String = "gpt-4o"
    public var apiKeyInput: String = ""
    public var hasStoredAPIKey: Bool = false
    public var isProviderDrawerExpanded: Bool = false

    public internal(set) var prompts: [AIPromptTemplateRecord] = []
    public internal(set) var mentionSuggestions: [AIMentionSuggestion] = []
    public internal(set) var activeMentionRange: Range<String.Index>?
    public internal(set) var mentionResolution: AIMentionResolutionReport?
    public internal(set) var pendingPlan: AIStagingReviewPlan?
    public internal(set) var latestPromptPreview: AIStagingPromptPreview?
    public internal(set) var lastExecutionResult: AIStagingExecutionResult?
    public internal(set) var lastUndoResult: AIStagingUndoResult?
    public internal(set) var canUndo: Bool = false
    public internal(set) var isGenerating: Bool = false
    public internal(set) var isExecuting: Bool = false
    public internal(set) var isTestingConnection: Bool = false
    public internal(set) var connectionTestSucceeded: Bool = false
    public internal(set) var connectionTestMessage: String?
    public internal(set) var statusMessage: String?
    public internal(set) var errorMessage: String?
    public private(set) var languageRevision: UInt64 = 0
    public private(set) var chatTurnCount: Int = 0

    @ObservationIgnored
    public let chatSession: AIStagingChatSession

    @ObservationIgnored
    public weak var controller: AIStagingPanelController?

    @ObservationIgnored
    public weak var manager: AIStagingManager?

    @ObservationIgnored
    public var onEndpointRegionChanged: ((AIEndpointRegionPreset) -> Void)?

    @ObservationIgnored
    private let byoTransport: BYOAIStagingTransport?

    @ObservationIgnored
    private var submitGeneration: UInt64 = 0
    @ObservationIgnored
    public var pendingCaretUTF16Offset: Int?

    public init(
        controller: AIStagingPanelController? = nil,
        manager: AIStagingManager? = nil,
        byoTransport: BYOAIStagingTransport? = nil,
        chatSession: AIStagingChatSession = AIStagingChatSession()
    ) {
        self.controller = controller
        self.manager = manager
        self.byoTransport = byoTransport ?? (manager?.transport as? BYOAIStagingTransport)
        self.chatSession = chatSession
        syncFromDependencies()
    }

    public func applyCatalogProvider(_ descriptor: ModelsDevProviderDescriptor) {
        switch descriptor.id {
        case "openai":
            selectedProvider = .openAI
        case "anthropic":
            selectedProvider = .anthropic
        default:
            selectedProvider = .openAICompatible
        }
        endpointURLString = descriptor.baseURL(for: endpointRegion)
        modelIdentifier = descriptor.defaultModel
        refreshKeychainStatus()
        saveProviderSettings()
    }

    public func selectEndpointRegion(_ region: AIEndpointRegionPreset) {
        endpointRegion = region
        if let match = ModelsDevCatalog.descriptorMatchingEndpoint(endpointURLString) {
            let updatedURL = match.baseURL(for: region)
            if updatedURL != endpointURLString {
                endpointURLString = updatedURL
                saveProviderSettings()
            }
        }
        onEndpointRegionChanged?(region)
    }

    @discardableResult
    public func buildPromptPreview() -> AIStagingPromptPreview? {
        guard let manager else { return nil }
        do {
            let preview = try manager.buildPromptPreview(
                prompt: promptText,
                systemPrompt: customSystemPrompt.isEmpty ? nil : customSystemPrompt,
                conversationHistory: chatSession.messages.filter { $0.role != .system }
            )
            latestPromptPreview = preview
            return preview
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func syncFromDependencies() {
        guard let manager else { return }
        let settings = manager.promptLibrary.providerSettings()
        selectedProvider = settings.provider
        endpointURLString = settings.endpointURLString ?? ""
        modelIdentifier = settings.modelIdentifier
        prompts = manager.promptLibrary.allPrompts()
        pendingPlan = manager.pendingPlan
        lastExecutionResult = manager.lastExecutionResult
        canUndo = manager.canUndo
        refreshKeychainStatus()
        refreshMentions(cursorUTF16Offset: nil)
    }

    public func refreshKeychainStatus() {
        if selectedProvider == .appleIntelligence {
            hasStoredAPIKey = false
        } else if let byoTransport {
            hasStoredAPIKey = byoTransport.hasAPIKey(for: selectedProvider)
        } else {
            hasStoredAPIKey = false
        }
    }

    public var isOnDeviceProviderSelected: Bool {
        AIProviderMetadata.isOnDevice(selectedProvider)
    }

    public var onDeviceModelAvailability: OnDeviceModelAvailability {
        byoTransport?.onDeviceTransport.checkAvailability()
            ?? AppleFoundationModelsTransport().checkAvailability()
    }

    public func updatePromptText(_ newText: String, cursorUTF16Offset: Int? = nil) {
        promptText = newText
        errorMessage = nil
        refreshMentions(cursorUTF16Offset: cursorUTF16Offset)
    }

    public func refreshMentions(cursorUTF16Offset: Int? = nil) {
        guard let manager else {
            mentionSuggestions = []
            activeMentionRange = nil
            mentionResolution = nil
            return
        }
        let snapshot = manager.lastSnapshot ?? manager.captureSnapshot()
        let auto = AIMentionResolver.autocompleteSuggestions(
            for: promptText,
            cursorUTF16Offset: cursorUTF16Offset,
            in: snapshot
        )
        activeMentionRange = auto.activeTokenRange
        mentionSuggestions = auto.suggestions
        mentionResolution = AIMentionResolver.resolveMentions(in: promptText, snapshot: snapshot)
    }

    public func insertMentionSuggestion(_ suggestion: AIMentionSuggestion) {
        let nextCaretUTF16: Int
        if let range = activeMentionRange, range.lowerBound >= promptText.startIndex, range.upperBound <= promptText.endIndex {
            let prefixUTF16Count = promptText[..<range.lowerBound].utf16.count
            let replacement = "\(suggestion.insertText) "
            promptText.replaceSubrange(range, with: replacement)
            nextCaretUTF16 = prefixUTF16Count + replacement.utf16.count
        } else if promptText.isEmpty || promptText.hasSuffix(" ") || promptText.hasSuffix("\n") {
            promptText.append("\(suggestion.insertText) ")
            nextCaretUTF16 = promptText.utf16.count
        } else {
            promptText.append(" \(suggestion.insertText) ")
            nextCaretUTF16 = promptText.utf16.count
        }
        pendingCaretUTF16Offset = nextCaretUTF16
        activeMentionRange = nil
        mentionSuggestions = []
        refreshMentions(cursorUTF16Offset: nextCaretUTF16)
    }

    public func selectPromptTemplate(_ template: AIPromptTemplateRecord) {
        promptText = template.userPrompt
        customSystemPrompt = template.systemPrompt ?? ""
        statusMessage = String(
            format: L10n.string("aistaging.status.loaded_template_format", fallback: "Loaded template “%@”."),
            template.name
        )
        errorMessage = nil
        refreshMentions(cursorUTF16Offset: promptText.utf16.count)
    }

    public func saveCustomPrompt(name: String) {
        guard let manager else { return }
        do {
            let record = AIPromptTemplateRecord(
                name: name,
                systemPrompt: customSystemPrompt.isEmpty ? nil : customSystemPrompt,
                userPrompt: promptText,
                isBuiltIn: false
            )
            try manager.promptLibrary.upsertPrompt(record, persist: true)
            prompts = manager.promptLibrary.allPrompts()
            statusMessage = String(
                format: L10n.string("aistaging.status.saved_prompt_format", fallback: "Saved prompt “%@”."),
                record.name
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deletePrompt(id: UUID) {
        guard let manager else { return }
        do {
            try manager.promptLibrary.deletePrompt(id: id, persist: true)
            prompts = manager.promptLibrary.allPrompts()
            statusMessage = L10n.string("aistaging.status.deleted_prompt", fallback: "Deleted custom prompt.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func selectProvider(_ provider: AIProviderKind) {
        selectedProvider = provider
        connectionTestMessage = nil
        connectionTestSucceeded = false
        if provider == .appleIntelligence {
            endpointURLString = ""
            modelIdentifier = AIProviderMetadata.defaultModel(for: .appleIntelligence)
        } else if modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || AIProviderMetadata.supportedProviders.contains(where: { AIProviderMetadata.defaultModel(for: $0) == modelIdentifier }) {
            modelIdentifier = AIProviderMetadata.defaultModel(for: provider)
        }
        refreshKeychainStatus()
        saveProviderSettings()
    }

    public func saveProviderSettings() {
        guard let manager else { return }
        do {
            try manager.promptLibrary.updateProviderSettings(
                provider: selectedProvider,
                endpointURLString: endpointURLString.isEmpty ? nil : endpointURLString,
                modelIdentifier: modelIdentifier,
                persist: true
            )
            statusMessage = String(
                format: L10n.string("aistaging.status.saved_provider_format", fallback: "Saved %@ configuration."),
                AIProviderMetadata.displayName(for: selectedProvider)
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func saveAPIKey(_ key: String) {
        guard selectedProvider != .appleIntelligence else {
            apiKeyInput = ""
            hasStoredAPIKey = false
            return
        }
        guard let byoTransport else {
            errorMessage = L10n.string(
                "aistaging.error.keychain_unavailable",
                fallback: "Keychain access is unavailable for this connection."
            )
            return
        }
        do {
            try byoTransport.saveAPIKey(key, for: selectedProvider)
            apiKeyInput = ""
            connectionTestMessage = nil
            connectionTestSucceeded = false
            refreshKeychainStatus()
            statusMessage = hasStoredAPIKey
                ? String(
                    format: L10n.string("aistaging.status.saved_key_format", fallback: "Saved API key in Keychain for %@."),
                    AIProviderMetadata.displayName(for: selectedProvider)
                )
                : L10n.string("aistaging.status.cleared_key", fallback: "Cleared API key from Keychain.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deleteAPIKey() {
        guard selectedProvider != .appleIntelligence else {
            apiKeyInput = ""
            hasStoredAPIKey = false
            return
        }
        guard let byoTransport else { return }
        do {
            try byoTransport.deleteAPIKey(for: selectedProvider)
            apiKeyInput = ""
            connectionTestMessage = nil
            connectionTestSucceeded = false
            refreshKeychainStatus()
            statusMessage = L10n.string("aistaging.status.removed_key", fallback: "Removed API key from Keychain.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func testConnection() async -> Bool {
        isTestingConnection = true
        connectionTestMessage = nil
        connectionTestSucceeded = false
        defer { isTestingConnection = false }

        if selectedProvider == .appleIntelligence {
            let availability = onDeviceModelAvailability
            switch availability {
            case .available:
                connectionTestSucceeded = true
                connectionTestMessage = L10n.string("ai_v2.on_device.ready")
                return true
            case let .unavailable(reason):
                connectionTestSucceeded = false
                connectionTestMessage = L10n.string(reason.localizationKey, fallback: reason.defaultDescription)
                return false
            }
        }

        let model = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            connectionTestMessage = L10n.string("settings.ai_staging.test_missing_model")
            return false
        }

        guard let byoTransport else {
            connectionTestMessage = L10n.string(
                "aistaging.error.keychain_unavailable",
                fallback: "Keychain access is unavailable for this connection."
            )
            return false
        }

        let endpointURL: URL
        do {
            endpointURL = try Self.resolveTestEndpointURL(
                provider: selectedProvider,
                endpointURLString: endpointURLString
            )
        } catch {
            connectionTestMessage = error.localizedDescription
            return false
        }

        let draftKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey: String?
        if !draftKey.isEmpty {
            apiKey = draftKey
        } else {
            do {
                apiKey = try byoTransport.loadAPIKey(for: selectedProvider)
            } catch {
                connectionTestMessage = error.localizedDescription
                return false
            }
        }

        if apiKey == nil {
            let isLoopbackLocal = selectedProvider == .openAICompatible
                && byoTransport.allowUnauthenticatedLocalEndpoint
                && BYOAIStagingTransport.isLoopbackHost(endpointURL.host)
            if !isLoopbackLocal {
                connectionTestMessage = L10n.string("settings.ai_staging.test_missing_key")
                return false
            }
        }

        do {
            let urlRequest = try BYOAIStagingTransport.makeConnectionTestURLRequest(
                provider: selectedProvider,
                endpointURL: endpointURL,
                model: model,
                apiKey: apiKey,
                timeoutSeconds: min(15.0, byoTransport.requestTimeoutSeconds)
            )
            let (_, response) = try await byoTransport.httpTransport.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                connectionTestMessage = L10n.string("settings.ai_staging.test_invalid_response")
                return false
            }
            if (200..<300).contains(httpResponse.statusCode) {
                connectionTestSucceeded = true
                connectionTestMessage = String(
                    format: L10n.string("settings.ai_staging.test_success"),
                    httpResponse.statusCode,
                    model
                )
                return true
            } else {
                connectionTestMessage = String(
                    format: L10n.string("settings.ai_staging.test_http_error"),
                    httpResponse.statusCode
                )
                return false
            }
        } catch {
            connectionTestMessage = error.localizedDescription
            return false
        }
    }

    internal static func resolveTestEndpointURL(
        provider: AIProviderKind,
        endpointURLString: String?
    ) throws -> URL {
        try BYOAIStagingTransport.resolveEndpointURL(
            provider: provider,
            endpointURLString: endpointURLString
        )
    }

    @discardableResult
    public func submitPrompt() async -> AIStagingReviewPlan? {
        guard let manager else { return nil }
        submitGeneration &+= 1
        let generation = submitGeneration
        isGenerating = true
        errorMessage = nil
        statusMessage = L10n.string("aistaging.status.generating", fallback: "Generating AI Staging plan…")
        defer {
            if submitGeneration == generation {
                isGenerating = false
            }
        }

        do {
            let submittedPrompt = promptText
            let plan = try await manager.preparePlan(
                prompt: submittedPrompt,
                systemPrompt: customSystemPrompt.isEmpty ? nil : customSystemPrompt,
                providerOverride: selectedProvider,
                endpointOverride: endpointURLString.isEmpty ? nil : endpointURLString,
                modelOverride: modelIdentifier.isEmpty ? nil : modelIdentifier,
                conversationHistory: []
            )
            guard submitGeneration == generation, !Task.isCancelled else {
                return nil
            }
            chatSession.reset()
            _ = chatSession.appendUserMessage(submittedPrompt)
            let streamID = chatSession.beginAssistantStream()
            chatSession.appendStreamDelta(plan.summary, messageID: streamID)
            chatSession.finishAssistantStream(messageID: streamID)
            chatTurnCount = chatSession.messages.filter { $0.role == .user }.count
            pendingPlan = plan
            mentionResolution = plan.mentionReport
            statusMessage = String(
                format: L10n.string("aistaging.status.review_steps_format", fallback: "Review %d proposed step(s) before applying."),
                plan.steps.count
            )
            return plan
        } catch {
            guard submitGeneration == generation else {
                return nil
            }
            if error is CancellationError || Task.isCancelled {
                pendingPlan = manager.pendingPlan
                statusMessage = nil
                return nil
            }
            pendingPlan = nil
            if let transportError = error as? AIStagingTransportError,
               case let .onDeviceModelUnavailable(reason) = transportError {
                errorMessage = L10n.string(reason.localizationKey, fallback: reason.defaultDescription)
            } else {
                errorMessage = error.localizedDescription
            }
            statusMessage = nil
            return nil
        }
    }

    @discardableResult
    public func submitChangeRequest() async -> AIStagingReviewPlan? {
        guard let manager else { return nil }
        let trimmed = changeRequestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, manager.pendingPlan != nil else { return nil }

        submitGeneration &+= 1
        let generation = submitGeneration
        isGenerating = true
        errorMessage = nil
        statusMessage = L10n.string("aistaging.status.refining", fallback: "Refining AI Staging plan…")
        defer {
            if submitGeneration == generation {
                isGenerating = false
            }
        }

        do {
            let priorHistory = chatSession.messages.filter { $0.role != .system }
            let plan = try await manager.refinePendingPlan(
                changeRequest: trimmed,
                systemPrompt: customSystemPrompt.isEmpty ? nil : customSystemPrompt,
                providerOverride: selectedProvider,
                endpointOverride: endpointURLString.isEmpty ? nil : endpointURLString,
                modelOverride: modelIdentifier.isEmpty ? nil : modelIdentifier,
                conversationHistory: priorHistory
            )
            guard submitGeneration == generation, !Task.isCancelled else {
                return nil
            }
            _ = chatSession.appendUserMessage(trimmed)
            let streamID = chatSession.beginAssistantStream()
            chatSession.appendStreamDelta(plan.summary, messageID: streamID)
            chatSession.finishAssistantStream(messageID: streamID)
            chatTurnCount = chatSession.messages.filter { $0.role == .user }.count
            changeRequestText = ""
            pendingPlan = plan
            mentionResolution = plan.mentionReport
            statusMessage = String(
                format: L10n.string("aistaging.status.review_steps_format", fallback: "Review %d proposed step(s) before applying."),
                plan.steps.count
            )
            return plan
        } catch {
            guard submitGeneration == generation else {
                return nil
            }
            if error is CancellationError || Task.isCancelled {
                pendingPlan = manager.pendingPlan
                statusMessage = nil
                return nil
            }
            pendingPlan = manager.pendingPlan
            if let transportError = error as? AIStagingTransportError,
               case let .onDeviceModelUnavailable(reason) = transportError {
                errorMessage = L10n.string(reason.localizationKey, fallback: reason.defaultDescription)
            } else {
                errorMessage = error.localizedDescription
            }
            statusMessage = nil
            return nil
        }
    }

    public func toggleStep(_ stepID: UUID) {
        guard let manager else { return }
        manager.toggleStepSelection(stepID: stepID)
        pendingPlan = manager.pendingPlan
    }

    public func setAllStepsSelected(_ selected: Bool) {
        guard let manager else { return }
        manager.setAllStepsSelected(selected)
        pendingPlan = manager.pendingPlan
    }

    @discardableResult
    public func confirmPlan() async -> AIStagingExecutionResult? {
        guard let manager else { return nil }
        isExecuting = true
        errorMessage = nil
        statusMessage = L10n.string("aistaging.status.applying", fallback: "Applying confirmed steps…")
        defer { isExecuting = false }

        do {
            let result = try await manager.confirmAndExecutePendingPlan()
            pendingPlan = nil
            lastExecutionResult = result
            canUndo = manager.canUndo
            statusMessage = String(
                format: L10n.string("aistaging.status.applied_format", fallback: "Applied %d step(s)."),
                result.executedSteps.count
            )
            return result
        } catch {
            pendingPlan = manager.pendingPlan
            canUndo = manager.canUndo
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    public func cancelPlan() {
        submitGeneration &+= 1
        isGenerating = false
        controller?.cancelActiveSubmitTask()
        manager?.cancelPendingPlan()
        pendingPlan = nil
        statusMessage = L10n.string("aistaging.status.cancelled", fallback: "Cancelled AI Staging plan without changes.")
        errorMessage = nil
    }

    @discardableResult
    public func undoLastExecution() async -> AIStagingUndoResult? {
        guard let manager else { return nil }
        errorMessage = nil
        do {
            let undo = try await manager.undoLastExecution()
            lastUndoResult = undo
            canUndo = manager.canUndo
            statusMessage = String(
                format: L10n.string("aistaging.status.undid_format", fallback: "Undid last AI Staging plan (%d stage(s) restored)."),
                undo.restoredStageCount
            )
            return undo
        } catch {
            canUndo = manager.canUndo
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func closePanel() {
        controller?.hide()
    }

    public func refreshLocalization() {
        languageRevision &+= 1
    }
}

/// Manages the floating Liquid Glass AI Staging composer & review panel lifecycle cleanly.
@MainActor
@Observable
public final class AIStagingPanelController {
    public let manager: AIStagingManager
    public let topologyProvider: any DisplayTopologyProviding
    public let viewModel: AIStagingViewModel
    public let orderPanelsOnScreen: Bool
    public let forceVisualEffectFallback: Bool

    public private(set) var isVisible: Bool = false
    public private(set) var activePanel: AIStagingGlassPanel?

    private let resources = AIStagingPanelTeardownResources()

    public init(
        manager: AIStagingManager,
        topologyProvider: (any DisplayTopologyProviding)? = nil,
        byoTransport: BYOAIStagingTransport? = nil,
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.manager = manager
        self.topologyProvider = topologyProvider ?? manager.topologyProvider
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.viewModel = AIStagingViewModel(
            controller: nil,
            manager: manager,
            byoTransport: byoTransport
        )
        self.viewModel.controller = self
    }

    deinit {
        let taken = resources.takeAllForTeardown()
        taken.submitTask?.cancel()
        taken.executeTask?.cancel()
        taken.undoTask?.cancel()
        if let panel = taken.panel?.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    panel.detachContentAndClose()
                    activePanel = nil
                }
            } else {
                Task { @MainActor in
                    panel.detachContentAndClose()
                }
            }
        }
    }

    public var onWillShow: (@MainActor () -> Void)?
    public var onDidDismiss: (@MainActor () -> Void)?

    @discardableResult
    public func show(initialPrompt: String? = nil, onDisplayID: CGDirectDisplayID? = nil) -> AIStagingGlassPanel {
        onWillShow?()
        if let initialPrompt {
            let trimmed = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                viewModel.updatePromptText(trimmed, cursorUTF16Offset: trimmed.utf16.count)
            }
        }
        viewModel.syncFromDependencies()
        viewModel.refreshLocalization()

        let panel = ensurePanel(onDisplayID: onDisplayID)
        isVisible = true
        if orderPanelsOnScreen {
            panel.level = .popUpMenu
            panel.styleMask.remove(.nonactivatingPanel)
            NSApp?.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        return panel
    }

    public func hide() {
        isVisible = false
        if orderPanelsOnScreen {
            activePanel?.orderOut(nil)
        }
        onDidDismiss?()
    }

    public func toggle(initialPrompt: String? = nil, onDisplayID: CGDirectDisplayID? = nil) {
        if isVisible {
            hide()
        } else {
            _ = show(initialPrompt: initialPrompt, onDisplayID: onDisplayID)
        }
    }

    public func teardown() {
        let taken = resources.takeAllForTeardown()
        taken.submitTask?.cancel()
        taken.executeTask?.cancel()
        taken.undoTask?.cancel()
        if let panel = taken.panel?.panel {
            panel.detachContentAndClose()
        }
        activePanel = nil
        isVisible = false
    }

    // MARK: - Task Tracking Helpers for UI Actions

    internal func cancelActiveSubmitTask() {
        resources.setSubmitTask(nil)
    }

    internal func launchSubmitTask() {
        resources.setSubmitTask(nil)
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.viewModel.submitPrompt()
        }
        resources.setSubmitTask(task)
    }

    internal func launchRefineTask() {
        resources.setSubmitTask(nil)
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.viewModel.submitChangeRequest()
        }
        resources.setSubmitTask(task)
    }

    internal func launchExecuteTask() {
        resources.setExecuteTask(nil)
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.viewModel.confirmPlan()
        }
        resources.setExecuteTask(task)
    }

    internal func launchUndoTask() {
        resources.setUndoTask(nil)
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.viewModel.undoLastExecution()
        }
        resources.setUndoTask(task)
    }

    internal func waitForPendingTasks() async {
        for task in resources.currentTasks() {
            await task.value
        }
    }

    // MARK: - Panel Construction

    private func ensurePanel(onDisplayID: CGDirectDisplayID?) -> AIStagingGlassPanel {
        if let existing = activePanel {
            if onDisplayID != nil {
                let targetFrame = centeredPanelFrame(onDisplayID: onDisplayID)
                existing.setFrame(targetFrame, display: orderPanelsOnScreen)
            }
            return existing
        }

        let targetFrame = centeredPanelFrame(onDisplayID: onDisplayID)
        let panel = AIStagingGlassPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            cornerRadius: ObsidianTheme.panelCornerRadius,
            glassStyle: .hud,
            tintColor: ObsidianTheme.panelTintNSColor,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        panel.setSwiftUIContent(
            AIStagingView(viewModel: viewModel)
                .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
        )
        activePanel = panel
        resources.setPanel(panel)
        return panel
    }

    private func centeredPanelFrame(onDisplayID: CGDirectDisplayID?) -> NSRect {
        let panelSize = NSSize(width: 640, height: 520)
        let monitors = topologyProvider.connectedMonitors()
        let pointerMonitor: MonitorSnapshot? = {
            guard onDisplayID == nil, orderPanelsOnScreen else { return nil }
            let point = NSEvent.mouseLocation
            return monitors.first(where: { $0.appKitFrame.contains(point) })
                ?? monitors.first(where: { $0.appKitVisibleFrame.contains(point) })
        }()
        let monitor = onDisplayID.flatMap { id in monitors.first(where: { $0.displayID == id }) }
            ?? pointerMonitor
            ?? monitors.first(where: \.isMain)
            ?? monitors.first

        let visible = monitor?.appKitVisibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(panelSize.width, max(360, visible.width - 40))
        let height = min(panelSize.height, max(360, visible.height - 40))
        return NSRect(
            x: visible.midX - width / 2.0,
            y: visible.midY - height / 2.0,
            width: width,
            height: height
        )
    }
}
