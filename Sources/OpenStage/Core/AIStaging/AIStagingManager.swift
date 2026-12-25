import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import Observation

/// Abstraction for launching applications by bundle identifier during AI Staging execution.
public protocol AppLaunching: Sendable {
    func launchApplication(bundleIdentifier: String) async throws
}

/// Live `NSWorkspace`-backed application launcher.
public struct LiveAppLauncher: AppLaunching, Sendable {
    public init() {}

    public func launchApplication(bundleIdentifier: String) async throws {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) else {
            throw AIStagingManagerError.executionFailed(
                stepIndex: -1,
                reason: "Application '\(bundleIdentifier)' could not be located."
            )
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }
}

/// Reviewable step inside an `AIStagingReviewPlan`.
public struct AIStagingPlanStep: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let index: Int
    public let action: AIStagingAction
    public let description: String
    public let isDestructive: Bool
    public let validation: AIStagingActionValidation
    public var isSelected: Bool

    public var isExecutable: Bool {
        isSelected && validation.isValid
    }

    public init(
        id: UUID = UUID(),
        index: Int,
        action: AIStagingAction,
        description: String,
        isDestructive: Bool,
        validation: AIStagingActionValidation,
        isSelected: Bool? = nil
    ) {
        self.id = id
        self.index = index
        self.action = action
        self.description = description
        self.isDestructive = isDestructive
        self.validation = validation
        self.isSelected = isSelected ?? validation.isValid
    }
}

/// Pending AI Staging plan awaiting explicit user confirmation in the Review gate.
public struct AIStagingReviewPlan: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let prompt: String
    public let summary: String
    public let warnings: [String]
    public let snapshot: AIStagingSnapshot
    public let mentionReport: AIMentionResolutionReport
    public var steps: [AIStagingPlanStep]
    public let createdAt: Date

    public var selectedValidStepCount: Int {
        steps.filter(\.isExecutable).count
    }

    public init(
        id: UUID = UUID(),
        prompt: String,
        summary: String,
        warnings: [String],
        snapshot: AIStagingSnapshot,
        mentionReport: AIMentionResolutionReport,
        steps: [AIStagingPlanStep],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.prompt = prompt
        self.summary = summary
        self.warnings = warnings
        self.snapshot = snapshot
        self.mentionReport = mentionReport
        self.steps = steps
        self.createdAt = createdAt
    }
}

/// Lifecycle phase of `AIStagingManager`.
public enum AIStagingPhase: Sendable, Equatable {
    case idle
    case generating
    case reviewing(AIStagingReviewPlan)
    case executing
    case completed(AIStagingExecutionResult)
    case failed(String)
}

/// Execution outcome of a single confirmed AI Staging step.
public struct AIStagingStepExecutionRecord: Sendable, Equatable {
    public let stepID: UUID
    public let kind: AIStagingActionKind
    public let description: String
    public let applied: Bool
    public let note: String?

    public init(
        stepID: UUID,
        kind: AIStagingActionKind,
        description: String,
        applied: Bool,
        note: String? = nil
    ) {
        self.stepID = stepID
        self.kind = kind
        self.description = description
        self.applied = applied
        self.note = note
    }
}

/// Result returned after confirming and applying an `AIStagingReviewPlan`.
public struct AIStagingExecutionResult: Sendable, Equatable {
    public let planID: UUID
    public let summary: String
    public let executedSteps: [AIStagingStepExecutionRecord]
    public let skippedStepCount: Int
    public let completedAt: Date

    public init(
        planID: UUID,
        summary: String,
        executedSteps: [AIStagingStepExecutionRecord],
        skippedStepCount: Int,
        completedAt: Date = Date()
    ) {
        self.planID = planID
        self.summary = summary
        self.executedSteps = executedSteps
        self.skippedStepCount = skippedStepCount
        self.completedAt = completedAt
    }
}

/// Result returned when reverting an executed AI Staging transaction via `undoLastExecution()`.
public struct AIStagingUndoResult: Sendable, Equatable {
    public let transactionID: UUID
    public let restoredStageCount: Int
    public let restoredWindowFrameCount: Int
    public let restoredPresetCount: Int
    public let unminiaturizedWindowCount: Int
    public let nonReversibleSteps: [String]
    public let recreatedStageIDMapping: [StageID: StageID]

    public init(
        transactionID: UUID,
        restoredStageCount: Int,
        restoredWindowFrameCount: Int,
        restoredPresetCount: Int,
        unminiaturizedWindowCount: Int,
        nonReversibleSteps: [String],
        recreatedStageIDMapping: [StageID: StageID]
    ) {
        self.transactionID = transactionID
        self.restoredStageCount = restoredStageCount
        self.restoredWindowFrameCount = restoredWindowFrameCount
        self.restoredPresetCount = restoredPresetCount
        self.unminiaturizedWindowCount = unminiaturizedWindowCount
        self.nonReversibleSteps = nonReversibleSteps
        self.recreatedStageIDMapping = recreatedStageIDMapping
    }
}

/// Atomic snapshot captured before executing an `AIStagingReviewPlan` to support rollback and Undo.
public struct AIStagingUndoTransaction: Sendable, Equatable {
    public struct CapturedStageState: Sendable, Equatable {
        public let id: StageID
        public let name: String
        public let mode: DefaultWindowMode
        public let orderIndex: Int
        public let isPinned: Bool
        public let primaryDisplayKey: String?
        public let windows: [WindowID]
        public let zOrderWindowIDs: [WindowID]
        public let focusedWindowID: WindowID?
        public let assignedPresetID: UUID?
    }

    public struct CapturedDeepWorkState: Sendable, Equatable {
        public let wasActive: Bool
        public let remainingMinutes: Int
        public let focusLabel: String

        public init(wasActive: Bool, remainingMinutes: Int = 45, focusLabel: String = "") {
            self.wasActive = wasActive
            self.remainingMinutes = min(max(15, remainingMinutes), 180)
            self.focusLabel = focusLabel
        }
    }

    public let id: UUID
    public let capturedAt: Date
    public let stages: [CapturedStageState]
    public let activeStageID: StageID?
    public let showInAllStagesWindowIDs: Set<WindowID>
    public let windowFrames: [WindowID: CGRect]
    public var runtimeFloatingOverrides: [WindowID: Bool]
    public var runtimeTileIgnoredOverrides: [WindowID: Bool]
    public var createdStageIDs: [StageID]
    public var minimizedWindowIDs: [WindowID]
    public var priorDisplayWarmPresetsByDisplayKey: [String: DisplayWarmPreset]
    public let initialDeepWorkState: CapturedDeepWorkState
    public var mutatedDeepWorkState: Bool
    public var nonReversibleNotes: [String]
}

/// Offline prompt serialization & privacy audit preview (usable without an API key).
public struct AIStagingPromptPreview: Sendable, Equatable {
    public let systemPrompt: String
    public let userPrompt: String
    public let snapshotJSON: String
    public let fullSerializedPayload: String
    public let redactedWindows: [AIStagingRedactedWindowEntry]
    public let estimatedCharacterCount: Int

    public init(
        systemPrompt: String,
        userPrompt: String,
        snapshotJSON: String,
        fullSerializedPayload: String,
        redactedWindows: [AIStagingRedactedWindowEntry]
    ) {
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.snapshotJSON = snapshotJSON
        self.fullSerializedPayload = fullSerializedPayload
        self.redactedWindows = redactedWindows
        self.estimatedCharacterCount = fullSerializedPayload.count
    }
}

/// Errors thrown by `AIStagingManager`.
public enum AIStagingManagerError: Error, Sendable, Equatable, LocalizedError {
    case emptyPrompt
    case noPendingPlan
    case noSelectedExecutableSteps
    case executionAlreadyInProgress
    case nothingToUndo
    case executionFailed(stepIndex: Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            return "AI Staging prompt cannot be empty."
        case .noPendingPlan:
            return "There is no pending AI Staging plan to confirm."
        case .noSelectedExecutableSteps:
            return "No valid steps are selected for execution."
        case .executionAlreadyInProgress:
            return "An AI Staging execution is already in progress."
        case .nothingToUndo:
            return "There is no executed AI Staging plan to undo."
        case let .executionFailed(stepIndex, reason):
            return "AI Staging execution failed at step \(stepIndex): \(reason)"
        }
    }
}

/// Main-actor orchestrator for Feature #36 (AI Staging):
/// 1. Captures deterministic `AIStagingSnapshot` + resolves `@` mentions.
/// 2. Queries `AIStagingTransporting` (BYOAI OpenAI / Claude / compatible) with zero workspace mutations.
/// 3. Presents an explicit Review checklist (`pendingPlan`) where steps can be toggled or cancelled.
/// 4. Executes confirmed steps across all 15 `AIStagingAction` cases, rolling back on mid-batch failure.
/// 5. Supports atomic Undo via `AIStagingUndoTransaction`.
@MainActor
@Observable
public final class AIStagingManager {
    public private(set) var phase: AIStagingPhase = .idle
    public private(set) var lastSnapshot: AIStagingSnapshot?
    public private(set) var pendingPlan: AIStagingReviewPlan?
    public private(set) var lastExecutionResult: AIStagingExecutionResult?

    public var canUndo: Bool {
        !undoHistory.isEmpty
    }

    public var undoCount: Int {
        undoHistory.count
    }

    public var isExecuting: Bool {
        if case .executing = phase { return true }
        return false
    }

    public let stageManager: StageManager
    public let windowTracker: any WindowTrackingProviding
    public let topologyProvider: any DisplayTopologyProviding
    public let presetStore: TabbedLayoutPresetStore
    public let behaviorRules: WindowBehaviorRules
    public let snapEngine: SnapEngine
    public let tileEngine: TileEngine
    public let autoBSPPlanner: AutoBSPPlanner
    public let bentoSolver: BentoLayoutSolver
    public let promptLibrary: AIPromptLibrary
    public let transport: any AIStagingTransporting
    public let appLauncher: any AppLaunching
    public let windowMiniaturizer: (any WindowMiniaturizing)?
    public var privacyOptions: AIStagingPrivacyOptions
    public var urlContextProvider: (@MainActor (TrackedWindow) -> (documentURL: String?, contentURL: String?))?
    public var excludedBundleIDsProvider: (@MainActor () -> (stageExcluded: Set<String>, popup: Set<String>))?
    public var onDidApplyBentoPreset: (@MainActor (_ stageID: StageID, _ displayKey: String, _ preset: BentoPreset, _ paneStates: [UUID: BentoPaneRuntimeState]) -> Void)?
    public var onDidApplyTileTree: (@MainActor (_ stageID: StageID, _ displayKey: String, _ tree: TileTreeRoot) -> Void)?
    public var onDidCompleteLayoutMutation: (@MainActor () -> Void)?
    public var currentDisplayWarmPresetProvider: (@MainActor (_ displayKey: String) -> DisplayWarmPreset)?
    public var onApplyDisplayWarmPreset: (@MainActor (_ preset: DisplayWarmPreset, _ displayKey: String) -> Void)?
    public var isDeepWorkActiveProvider: (@MainActor () -> Bool)?
    public var activeDeepWorkSessionProvider: (@MainActor () -> (durationMinutes: Int, focusLabel: String)?)?
    public var onStartDeepWork: (@MainActor (_ durationMinutes: Int, _ focusLabel: String?) async -> Void)?
    public var onStopDeepWork: (@MainActor () async -> Void)?

    private let maxUndoHistory: Int
    private let now: @Sendable () -> Date
    private var undoHistory: [AIStagingUndoTransaction] = []
    private var prepareGeneration: UInt64 = 0

    public init(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        topologyProvider: any DisplayTopologyProviding,
        presetStore: TabbedLayoutPresetStore,
        behaviorRules: WindowBehaviorRules,
        snapEngine: SnapEngine = SnapEngine(),
        tileEngine: TileEngine = TileEngine(),
        autoBSPPlanner: AutoBSPPlanner? = nil,
        bentoSolver: BentoLayoutSolver = BentoLayoutSolver(),
        promptLibrary: AIPromptLibrary,
        transport: any AIStagingTransporting,
        appLauncher: any AppLaunching = LiveAppLauncher(),
        windowMiniaturizer: (any WindowMiniaturizing)? = nil,
        privacyOptions: AIStagingPrivacyOptions = AIStagingPrivacyOptions(),
        maxUndoHistory: Int = 20,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.topologyProvider = topologyProvider
        self.presetStore = presetStore
        self.behaviorRules = behaviorRules
        self.snapEngine = snapEngine
        self.tileEngine = tileEngine
        self.autoBSPPlanner = autoBSPPlanner ?? AutoBSPPlanner(engine: tileEngine)
        self.bentoSolver = bentoSolver
        self.promptLibrary = promptLibrary
        self.transport = transport
        self.appLauncher = appLauncher
        self.windowMiniaturizer = windowMiniaturizer ?? (stageManager.windowStash as? WindowSpaceStash)?.miniaturizer
        self.privacyOptions = privacyOptions
        self.maxUndoHistory = max(1, maxUndoHistory)
        self.now = now
    }

    // MARK: - Snapshot, Audit & Prompt Preview

    public func captureSnapshotWithAudit() -> AIStagingSnapshotAuditResult {
        let excludedSets = excludedBundleIDsProvider?() ?? (stageExcluded: [], popup: [])
        let result = AIStagingSnapshotCollector.captureWithAudit(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            options: privacyOptions,
            excludedBundleIDs: excludedSets.stageExcluded,
            popupBundleIDs: excludedSets.popup,
            urlContextProvider: urlContextProvider,
            now: now()
        )
        lastSnapshot = result.snapshot
        return result
    }

    public func captureSnapshot() -> AIStagingSnapshot {
        captureSnapshotWithAudit().snapshot
    }

    public func buildPromptPreview(
        prompt: String,
        systemPrompt: String? = nil,
        conversationHistory: [AIStagingChatMessage] = []
    ) throws -> AIStagingPromptPreview {
        let audit = captureSnapshotWithAudit()
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let mentionReport = AIMentionResolver.resolveMentions(in: trimmedPrompt, snapshot: audit.snapshot)
        let composedSystem = BYOAIStagingTransport.buildComposedSystemPrompt(
            systemPrompt: systemPrompt ?? ""
        )
        let composedUser = try BYOAIStagingTransport.buildComposedUserPrompt(
            userPrompt: trimmedPrompt,
            snapshot: audit.snapshot,
            resolvedMentions: mentionReport.resolvedEntities,
            conversationHistory: conversationHistory,
            prettyPrintedSnapshot: true
        )
        let snapshotJSON = try audit.snapshot.encodedJSONString(prettyPrinted: true)
        let fullPayload = "=== SYSTEM PROMPT ===\n\(composedSystem)\n\n=== USER PROMPT ===\n\(composedUser)"
        return AIStagingPromptPreview(
            systemPrompt: composedSystem,
            userPrompt: composedUser,
            snapshotJSON: snapshotJSON,
            fullSerializedPayload: fullPayload,
            redactedWindows: audit.redactedWindows
        )
    }

    public func resolveMentions(in prompt: String) -> AIMentionResolutionReport {
        let snapshot = captureSnapshot()
        return AIMentionResolver.resolveMentions(in: prompt, snapshot: snapshot)
    }

    // MARK: - Step 1: Prepare & Refine Plan (Zero Workspace Mutation)

    @discardableResult
    public func preparePlan(
        prompt: String,
        systemPrompt: String? = nil,
        providerOverride: AIProviderKind? = nil,
        endpointOverride: String? = nil,
        modelOverride: String? = nil,
        conversationHistory: [AIStagingChatMessage] = [],
        useOpenAIResponsesAPI: Bool = false
    ) async throws -> AIStagingReviewPlan {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw AIStagingManagerError.emptyPrompt
        }
        try Task.checkCancellation()

        prepareGeneration &+= 1
        let generation = prepareGeneration

        let signpostToken = Signpost.begin(.aiStaging, name: "preparePlan")
        defer { Signpost.end(signpostToken) }

        phase = .generating
        pendingPlan = nil

        let snapshot = captureSnapshot()
        let mentionReport = AIMentionResolver.resolveMentions(in: trimmedPrompt, snapshot: snapshot)
        let settings = promptLibrary.providerSettings()

        let request = AIStagingTransportRequest(
            provider: providerOverride ?? settings.provider,
            endpointURLString: endpointOverride ?? settings.endpointURLString,
            modelIdentifier: modelOverride ?? settings.modelIdentifier,
            systemPrompt: systemPrompt ?? "",
            userPrompt: trimmedPrompt,
            snapshot: snapshot,
            resolvedMentions: mentionReport.resolvedEntities,
            conversationHistory: conversationHistory,
            useOpenAIResponsesAPI: useOpenAIResponsesAPI
        )

        do {
            let response = try await transport.sendStagingRequest(request)
            if Task.isCancelled || generation != prepareGeneration {
                if generation == prepareGeneration {
                    phase = .idle
                }
                throw CancellationError()
            }

            let validations = AIStagingAction.validateBatch(
                response.plan.actions,
                against: snapshot,
                presetStore: presetStore
            )

            var steps: [AIStagingPlanStep] = []
            steps.reserveCapacity(response.plan.actions.count)
            for (idx, action) in response.plan.actions.enumerated() {
                let validation = validations[idx]
                steps.append(
                    AIStagingPlanStep(
                        index: idx,
                        action: action,
                        description: action.humanReadableDescription(in: snapshot),
                        isDestructive: action.isDestructive,
                        validation: validation
                    )
                )
            }

            let reviewPlan = AIStagingReviewPlan(
                prompt: trimmedPrompt,
                summary: response.plan.summary,
                warnings: response.plan.warnings,
                snapshot: snapshot,
                mentionReport: mentionReport,
                steps: steps,
                createdAt: now()
            )
            pendingPlan = reviewPlan
            phase = .reviewing(reviewPlan)
            return reviewPlan
        } catch {
            if generation != prepareGeneration {
                throw error
            }
            if error is CancellationError || Task.isCancelled {
                phase = .idle
                throw CancellationError()
            }
            phase = .failed(error.localizedDescription)
            throw error
        }
    }

    @discardableResult
    public func refinePendingPlan(
        changeRequest: String,
        systemPrompt: String? = nil,
        providerOverride: AIProviderKind? = nil,
        endpointOverride: String? = nil,
        modelOverride: String? = nil,
        conversationHistory: [AIStagingChatMessage] = [],
        useOpenAIResponsesAPI: Bool = false
    ) async throws -> AIStagingReviewPlan {
        guard let previousPlan = pendingPlan else {
            throw AIStagingManagerError.noPendingPlan
        }
        let trimmedChange = changeRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChange.isEmpty else {
            throw AIStagingManagerError.emptyPrompt
        }
        try Task.checkCancellation()

        prepareGeneration &+= 1
        let generation = prepareGeneration

        let signpostToken = Signpost.begin(.aiStaging, name: "refinePendingPlan")
        defer { Signpost.end(signpostToken) }

        phase = .generating

        let snapshot = captureSnapshot()
        let mentionReport = AIMentionResolver.resolveMentions(in: trimmedChange, snapshot: snapshot)
        let settings = promptLibrary.providerSettings()

        var effectiveHistory = conversationHistory
        if effectiveHistory.isEmpty {
            effectiveHistory = [
                AIStagingChatMessage(role: .user, content: previousPlan.prompt),
                AIStagingChatMessage(role: .assistant, content: previousPlan.summary)
            ]
        }

        let request = AIStagingTransportRequest(
            provider: providerOverride ?? settings.provider,
            endpointURLString: endpointOverride ?? settings.endpointURLString,
            modelIdentifier: modelOverride ?? settings.modelIdentifier,
            systemPrompt: systemPrompt ?? "",
            userPrompt: trimmedChange,
            snapshot: snapshot,
            resolvedMentions: mentionReport.resolvedEntities,
            conversationHistory: effectiveHistory,
            useOpenAIResponsesAPI: useOpenAIResponsesAPI
        )

        do {
            let response = try await transport.sendStagingRequest(request)
            if Task.isCancelled || generation != prepareGeneration {
                if generation == prepareGeneration {
                    pendingPlan = previousPlan
                    phase = .reviewing(previousPlan)
                }
                throw CancellationError()
            }

            let validations = AIStagingAction.validateBatch(
                response.plan.actions,
                against: snapshot,
                presetStore: presetStore
            )
            var steps: [AIStagingPlanStep] = []
            steps.reserveCapacity(response.plan.actions.count)
            for (idx, action) in response.plan.actions.enumerated() {
                let validation = validations[idx]
                steps.append(
                    AIStagingPlanStep(
                        index: idx,
                        action: action,
                        description: action.humanReadableDescription(in: snapshot),
                        isDestructive: action.isDestructive,
                        validation: validation
                    )
                )
            }

            let refinedPlan = AIStagingReviewPlan(
                prompt: trimmedChange,
                summary: response.plan.summary,
                warnings: response.plan.warnings,
                snapshot: snapshot,
                mentionReport: mentionReport,
                steps: steps,
                createdAt: now()
            )
            pendingPlan = refinedPlan
            phase = .reviewing(refinedPlan)
            return refinedPlan
        } catch {
            if generation != prepareGeneration {
                throw error
            }
            pendingPlan = previousPlan
            phase = .reviewing(previousPlan)
            throw error
        }
    }

    // MARK: - Step 2: Review Gate Controls

    public func toggleStepSelection(stepID: UUID) {
        guard var plan = pendingPlan,
              let index = plan.steps.firstIndex(where: { $0.id == stepID }) else {
            return
        }
        guard plan.steps[index].validation.isValid else {
            plan.steps[index].isSelected = false
            pendingPlan = plan
            phase = .reviewing(plan)
            return
        }
        plan.steps[index].isSelected.toggle()
        pendingPlan = plan
        phase = .reviewing(plan)
    }

    public func setAllStepsSelected(_ selected: Bool) {
        guard var plan = pendingPlan else { return }
        for index in plan.steps.indices {
            plan.steps[index].isSelected = selected && plan.steps[index].validation.isValid
        }
        pendingPlan = plan
        phase = .reviewing(plan)
    }

    public func cancelPendingPlan() {
        prepareGeneration &+= 1
        pendingPlan = nil
        phase = .idle
    }

    // MARK: - Step 3: Confirmed Execution + Mid-Failure Rollback

    @discardableResult
    public func confirmAndExecutePendingPlan() async throws -> AIStagingExecutionResult {
        guard !isExecuting else {
            throw AIStagingManagerError.executionAlreadyInProgress
        }
        guard let plan = pendingPlan else {
            throw AIStagingManagerError.noPendingPlan
        }
        let executableSteps = plan.steps.filter(\.isExecutable)
        guard !executableSteps.isEmpty else {
            throw AIStagingManagerError.noSelectedExecutableSteps
        }

        let signpostToken = Signpost.begin(.aiStaging, name: "confirmAndExecute")
        defer { Signpost.end(signpostToken) }

        phase = .executing
        var transaction = captureUndoTransaction()
        var executedRecords: [AIStagingStepExecutionRecord] = []

        for step in executableSteps {
            do {
                let note = try await executeSingleAction(
                    step.action,
                    snapshot: plan.snapshot,
                    transaction: &transaction
                )
                executedRecords.append(
                    AIStagingStepExecutionRecord(
                        stepID: step.id,
                        kind: step.action.kind,
                        description: step.description,
                        applied: true,
                        note: note
                    )
                )
            } catch {
                OpenStageLog.ai.error(
                    "AIStaging execution failed at step \(step.index): \(error.localizedDescription). Rolling back."
                )
                _ = try? await applyUndoTransaction(transaction)
                pendingPlan = nil
                let failureMessage = "Step \(step.index + 1) (\(step.action.kind.rawValue)) failed: \(error.localizedDescription)"
                phase = .failed(failureMessage)
                throw AIStagingManagerError.executionFailed(stepIndex: step.index, reason: error.localizedDescription)
            }
        }

        undoHistory.append(transaction)
        if undoHistory.count > maxUndoHistory {
            undoHistory.removeFirst(undoHistory.count - maxUndoHistory)
        }

        let skipped = plan.steps.count - executableSteps.count
        let result = AIStagingExecutionResult(
            planID: plan.id,
            summary: plan.summary,
            executedSteps: executedRecords,
            skippedStepCount: skipped,
            completedAt: now()
        )
        pendingPlan = nil
        lastExecutionResult = result
        phase = .completed(result)
        onDidCompleteLayoutMutation?()
        return result
    }

    // MARK: - Step 4: Atomic Undo

    @discardableResult
    public func undoLastExecution() async throws -> AIStagingUndoResult {
        guard let transaction = undoHistory.popLast() else {
            throw AIStagingManagerError.nothingToUndo
        }
        let undoResult = try await applyUndoTransaction(transaction)
        phase = .idle
        onDidCompleteLayoutMutation?()
        return undoResult
    }

    // MARK: - Action Dispatch (All 15 Actions)

    private func executeSingleAction(
        _ action: AIStagingAction,
        snapshot: AIStagingSnapshot,
        transaction: inout AIStagingUndoTransaction
    ) async throws -> String? {
        switch action {
        case let .createStage(name, mode, displayKey, switchToStage):
            let created = try await stageManager.createStage(
                name: name,
                mode: mode ?? .native,
                primaryDisplayKey: displayKey,
                isPinned: false,
                switchToNewStage: switchToStage ?? false
            )
            transaction.createdStageIDs.append(created.id)
            return "Created Stage \(created.name)"

        case let .renameStage(stageID, stageName, newName):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            try stageManager.renameStage(id: stage.id, name: newName)
            return "Renamed Stage to \(newName)"

        case let .closeStage(stageID, stageName, moveWindowsToStageID):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            let destinationID: StageID?
            if let moveWindowsToStageID {
                destinationID = moveWindowsToStageID
            } else {
                destinationID = stageManager.stages.first(where: { $0.id != stage.id })?.id
            }
            try await stageManager.deleteStage(id: stage.id, moveWindowsTo: destinationID)
            return "Closed Stage \(stage.name)"

        case let .moveWindow(windowID, appBundleID, windowTitle, targetStageID, targetStageName, targetDisplayKey):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            guard let destStage = resolveLiveStage(stageID: targetStageID, stageName: targetStageName) else {
                throw StageManagerError.stageNotFound(targetStageID ?? StageID())
            }
            try await stageManager.moveWindow(window.windowID, toStageID: destStage.id)
            if let targetDisplayKey,
               let monitor = resolveMonitor(forKey: targetDisplayKey) {
                let targetRect = snapEngine.targetFrame(for: .center, in: monitor)
                if stageManager.isStageVisibleOnAnyDisplay(destStage.id) || !stageManager.isWindowStashedOrHidden(window.windowID) {
                    _ = try await stageManager.windowAccessibility.applyFrame(targetRect, to: window.windowID, animated: false)
                }
                stageManager.updateWindowFrameRecord(
                    window.windowID,
                    inStageID: destStage.id,
                    frame: PersistedRect(targetRect),
                    displayKey: monitor.stableKey
                )
            }
            return "Moved window #\(window.windowID.rawValue) to \(destStage.name)"

        case let .focusWindow(windowID, appBundleID, windowTitle):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            if let ownerStage = stageManager.stageContaining(windowID: window.windowID),
               ownerStage.id != stageManager.activeStageID {
                _ = try await stageManager.switchToStage(ownerStage.id, reason: .userAction)
            }
            try await stageManager.windowAccessibility.raiseWindow(window.windowID)
            try await stageManager.windowAccessibility.focusWindow(window.windowID)
            return "Focused window #\(window.windowID.rawValue)"

        case let .closeWindow(windowID, appBundleID, windowTitle):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            try await stageManager.windowAccessibility.closeWindow(window.windowID)
            transaction.nonReversibleNotes.append("closeWindow #\(window.windowID.rawValue) cannot be reopened on Undo")
            return "Closed window #\(window.windowID.rawValue)"

        case let .minimizeWindow(windowID, appBundleID, windowTitle):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            guard let miniaturizer = windowMiniaturizer else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "WindowMiniaturizing capability is unavailable.")
            }
            let ok = miniaturizer.miniaturize(windowID: window.windowID)
            guard ok else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "Failed to minimize window #\(window.windowID.rawValue).")
            }
            transaction.minimizedWindowIDs.append(window.windowID)
            return "Minimized window #\(window.windowID.rawValue)"

        case let .setStageMode(stageID, stageName, mode):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            try stageManager.setStageMode(id: stage.id, mode: mode)
            return "Set \(stage.name) mode to \(mode.rawValue)"

        case let .snapWindow(windowID, appBundleID, windowTitle, zone, displayKey):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            guard let monitor = resolveMonitor(forKey: displayKey ?? window.displayStableKey) else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "No target monitor found for snapWindow.")
            }
            let targetFrame = snapEngine.targetFrame(for: zone, in: monitor)
            let isVisibleOnActiveStage = stageManager.stages.contains {
                stageManager.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(window.windowID)
            } || !stageManager.isWindowStashedOrHidden(window.windowID)
            if isVisibleOnActiveStage {
                _ = try await stageManager.windowAccessibility.applyFrame(targetFrame, to: window.windowID, animated: false)
            }
            if let targetStage = stageManager.activeStage(forDisplayKey: monitor.stableKey)
                ?? stageManager.stages.first(where: { stageManager.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(window.windowID) })
                ?? stageManager.stageContaining(windowID: window.windowID) {
                stageManager.updateWindowFrameRecord(
                    window.windowID,
                    inStageID: targetStage.id,
                    frame: PersistedRect(targetFrame),
                    displayKey: monitor.stableKey
                )
            }
            return "Snapped window #\(window.windowID.rawValue) to \(zone.rawValue)"

        case let .applyBentoPreset(stageID, stageName, presetID, presetName):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            guard let preset = resolvePreset(presetID: presetID, presetName: presetName) else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "Requested Bento preset not found.")
            }
            try presetStore.assignPreset(preset.id, to: stage.id, persist: true)
            if stage.mode != .bentoBox && stage.mode != .tabbedLayout {
                try stageManager.setStageMode(id: stage.id, mode: .bentoBox)
            }
            if let monitor = resolveMonitor(forKey: stage.primaryDisplayKey) {
                var paneStates = bentoSolver.initialPaneStates(for: preset)
                let eligible = eligibleWindows(in: stage, stageMode: .bentoBox).map { ($0.windowID, $0.bundleIdentifier) }
                bentoSolver.reconcileWindows(eligible, preset: preset, paneStates: &paneStates)
                let solved = bentoSolver.solve(preset: preset, in: monitor.safeAreaFrame, paneStates: paneStates)
                if !solved.windowMutations.isEmpty {
                    let liveMutations = solved.windowMutations.filter {
                        stageManager.isStageVisibleOnAnyDisplay(stage.id) || !stageManager.isWindowStashedOrHidden($0.windowID)
                    }
                    if !liveMutations.isEmpty {
                        _ = try await stageManager.windowAccessibility.applyBatchFrames(liveMutations)
                    }
                    for mutation in solved.windowMutations {
                        stageManager.updateWindowFrameRecord(
                            mutation.windowID,
                            inStageID: stage.id,
                            frame: PersistedRect(mutation.frame),
                            displayKey: monitor.stableKey
                        )
                    }
                }
                onDidApplyBentoPreset?(stage.id, monitor.stableKey, preset, paneStates)
            }
            return "Applied Bento preset '\(preset.name)' to \(stage.name)"

        case let .tileSplit(primary, secondary, axis, ratio, stageID):
            let stage = stageID.flatMap { stageManager.stage(for: $0) }
                ?? stageManager.stageContaining(windowID: primary)
                ?? stageManager.activeStage
            guard let targetStage = stage,
                  let monitor = resolveMonitor(forKey: targetStage.primaryDisplayKey) else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "No Stage/monitor available for tileSplit.")
            }
            var tree = TileTreeRoot(stageID: targetStage.id, displayStableKey: monitor.stableKey)
            let splitOK = tileEngine.splitWindow(
                primary,
                with: secondary,
                axis: axis,
                slot: .second,
                ratio: CGFloat(ratio ?? 0.5),
                in: &tree
            )
            guard splitOK else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "tileSplit rejected duplicate/invalid windows.")
            }
            let frames = tileEngine.resolveFrames(tree: tree, in: monitor.safeAreaFrame)
            let mutations = frames.keys
                .sorted { $0.rawValue < $1.rawValue }
                .compactMap { wid in
                    frames[wid].map { WindowFrameMutation(windowID: wid, frame: $0, animated: false) }
                }
            if !mutations.isEmpty {
                let liveMutations = mutations.filter {
                    stageManager.isStageVisibleOnAnyDisplay(targetStage.id) || !stageManager.isWindowStashedOrHidden($0.windowID)
                }
                if !liveMutations.isEmpty {
                    _ = try await stageManager.windowAccessibility.applyBatchFrames(liveMutations)
                }
                for mutation in mutations {
                    stageManager.updateWindowFrameRecord(
                        mutation.windowID,
                        inStageID: targetStage.id,
                        frame: PersistedRect(mutation.frame),
                        displayKey: monitor.stableKey
                    )
                }
            }
            onDidApplyTileTree?(targetStage.id, monitor.stableKey, tree)
            return "Split windows #\(primary.rawValue) and #\(secondary.rawValue)"

        case let .tileBalance(stageID, stageName, displayKey):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            guard let monitor = resolveMonitor(forKey: displayKey ?? stage.primaryDisplayKey) else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "No target monitor found for tileBalance.")
            }
            let eligibleIDs = eligibleWindows(in: stage, stageMode: stage.mode).map(\.windowID)
            let tree = autoBSPPlanner.buildBalanced(
                windowIDs: eligibleIDs,
                stageID: stage.id,
                displayStableKey: monitor.stableKey,
                safeArea: monitor.safeAreaFrame
            )
            let frames = tileEngine.resolveFrames(tree: tree, in: monitor.safeAreaFrame)
            let mutations = frames.keys
                .sorted { $0.rawValue < $1.rawValue }
                .compactMap { wid in
                    frames[wid].map { WindowFrameMutation(windowID: wid, frame: $0, animated: false) }
                }
            if !mutations.isEmpty {
                let liveMutations = mutations.filter {
                    stageManager.isStageVisibleOnAnyDisplay(stage.id) || !stageManager.isWindowStashedOrHidden($0.windowID)
                }
                if !liveMutations.isEmpty {
                    _ = try await stageManager.windowAccessibility.applyBatchFrames(liveMutations)
                }
                for mutation in mutations {
                    stageManager.updateWindowFrameRecord(
                        mutation.windowID,
                        inStageID: stage.id,
                        frame: PersistedRect(mutation.frame),
                        displayKey: monitor.stableKey
                    )
                }
            }
            onDidApplyTileTree?(stage.id, monitor.stableKey, tree)
            return "Balanced \(mutations.count) windows in \(stage.name)"

        case let .launchApp(bundleIdentifier, targetStageID, targetStageName):
            if targetStageID != nil || targetStageName != nil,
               let targetStage = resolveLiveStage(stageID: targetStageID, stageName: targetStageName),
               targetStage.id != stageManager.activeStageID {
                _ = try await stageManager.switchToStage(targetStage.id, reason: .userAction)
            }
            try await appLauncher.launchApplication(bundleIdentifier: bundleIdentifier)
            transaction.nonReversibleNotes.append("launchApp '\(bundleIdentifier)' cannot be un-launched on Undo")
            return "Launched \(bundleIdentifier)"

        case let .toggleTileIgnore(windowID, appBundleID, windowTitle, enabled):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            if let enabled {
                if transaction.runtimeTileIgnoredOverrides[window.windowID] == nil {
                    let probe = Self.cleanOverrideProbeCandidate(for: window.windowID)
                    let probeDecision = behaviorRules.evaluate(probe, stageMode: .native, displayStableKey: nil)
                    if probeDecision.reason == "window has runtime float override" {
                        let toggled = behaviorRules.toggleWindowTileIgnore(window.windowID)
                        transaction.runtimeTileIgnoredOverrides[window.windowID] = !toggled
                        if toggled != enabled {
                            behaviorRules.setWindowTileIgnored(enabled, windowID: window.windowID)
                        }
                    } else {
                        transaction.runtimeTileIgnoredOverrides[window.windowID] = (probeDecision.reason == "window has runtime tile-ignore override")
                        behaviorRules.setWindowTileIgnored(enabled, windowID: window.windowID)
                    }
                } else {
                    behaviorRules.setWindowTileIgnored(enabled, windowID: window.windowID)
                }
            } else {
                let newState = behaviorRules.toggleWindowTileIgnore(window.windowID)
                if transaction.runtimeTileIgnoredOverrides[window.windowID] == nil {
                    transaction.runtimeTileIgnoredOverrides[window.windowID] = !newState
                }
            }
            return "Updated tile-ignore for #\(window.windowID.rawValue)"

        case let .toggleWindowFloat(windowID, appBundleID, windowTitle, enabled):
            guard let window = resolveLiveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, snapshot: snapshot) else {
                throw StageManagerError.windowNotManaged(windowID ?? WindowID(0))
            }
            if transaction.runtimeFloatingOverrides[window.windowID] == nil {
                transaction.runtimeFloatingOverrides[window.windowID] = hasRuntimeFloatOverride(window.windowID)
            }
            if let enabled {
                behaviorRules.setWindowFloating(enabled, windowID: window.windowID)
            } else {
                _ = behaviorRules.toggleWindowFloat(window.windowID)
            }
            return "Updated float for #\(window.windowID.rawValue)"

        case let .applyDisplayWarmPreset(preset, displayKey):
            let targetKeys: [String]
            if let rawDisplay = displayKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDisplay.isEmpty {
                guard let monitor = resolveExplicitMonitor(forKey: rawDisplay) else {
                    throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "Target display '\(rawDisplay)' not found.")
                }
                targetKeys = [monitor.stableKey]
            } else {
                let connected = topologyProvider.connectedMonitors()
                let nonMirrored = connected.filter { !$0.isMirrored }
                let resolved = nonMirrored.isEmpty ? connected : nonMirrored
                guard !resolved.isEmpty else {
                    throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "No connected display available for applyDisplayWarmPreset.")
                }
                targetKeys = resolved.map(\.stableKey)
            }
            for key in targetKeys {
                if transaction.priorDisplayWarmPresetsByDisplayKey[key] == nil {
                    transaction.priorDisplayWarmPresetsByDisplayKey[key] = currentDisplayWarmPresetProvider?(key) ?? .daylight
                }
                onApplyDisplayWarmPreset?(preset, key)
            }
            return "Applied warm preset '\(preset.rawValue)' to \(targetKeys.count) display(s)"

        case let .startDeepWork(durationMinutes, focusLabel):
            let clamped = min(max(15, durationMinutes ?? 45), 180)
            let cleanedLabel = focusLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            await onStartDeepWork?(clamped, (cleanedLabel?.isEmpty == false) ? cleanedLabel : nil)
            transaction.mutatedDeepWorkState = true
            return "Started Deep Work (\(clamped)m)"

        case .stopDeepWork:
            await onStopDeepWork?()
            transaction.mutatedDeepWorkState = true
            return "Stopped Deep Work session"

        case let .gatherFloatingWindows(stageID, stageName):
            guard let stage = resolveLiveStage(stageID: stageID, stageName: stageName) else {
                throw StageManagerError.stageNotFound(stageID ?? StageID())
            }
            guard stageManager.isStageVisibleOnAnyDisplay(stage.id) else {
                return "Skipped gathering floating windows in inactive Stage \(stage.name)"
            }
            guard let monitor = resolveMonitor(forKey: stage.primaryDisplayKey) else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "No target monitor found for gatherFloatingWindows.")
            }

            let safeArea = monitor.safeAreaFrame
            guard safeArea.origin.x.isFinite, safeArea.origin.y.isFinite,
                  safeArea.width.isFinite, safeArea.height.isFinite,
                  safeArea.width >= 1.0, safeArea.height >= 1.0 else {
                throw AIStagingManagerError.executionFailed(stepIndex: -1, reason: "Target display safeArea is invalid.")
            }

            let evaluatedCandidates: [(tracked: TrackedWindow, disposition: WindowLayoutDisposition)] = stage.windows.compactMap { wid in
                guard let tracked = windowTracker.window(for: wid),
                      !tracked.isMinimized,
                      !tracked.isFullscreen,
                      !tracked.isHiddenByApp,
                      !stageManager.isWindowStashedOrHidden(tracked.windowID) else {
                    return nil
                }
                let candidate = WindowLayoutCandidate(trackedWindow: tracked)
                let decision = behaviorRules.evaluate(candidate, stageMode: stage.mode, displayStableKey: tracked.displayStableKey)
                guard decision.disposition != .exclude else {
                    return nil
                }
                return (tracked, decision.disposition)
            }

            let floatingOrStranded = evaluatedCandidates.compactMap { entry -> TrackedWindow? in
                let isFloating = (entry.disposition == .float)
                let frame = entry.tracked.frame
                let frameIsFinite = !frame.isNull && !frame.isInfinite
                    && frame.origin.x.isFinite && frame.origin.y.isFinite
                    && frame.width.isFinite && frame.height.isFinite
                let isStranded = !frameIsFinite || !safeArea.contains(frame)
                return (isFloating || isStranded) ? entry.tracked : nil
            }
            let targets: [TrackedWindow]
            if !floatingOrStranded.isEmpty {
                targets = floatingOrStranded
            } else if stage.mode == .native {
                targets = evaluatedCandidates.map(\.tracked)
            } else {
                targets = []
            }

            guard !targets.isEmpty else {
                return "No floating or stranded windows to gather in \(stage.name)"
            }

            let minXBound = ceil(safeArea.minX)
            let minYBound = ceil(safeArea.minY)
            let maxXBound = floor(safeArea.maxX)
            let maxYBound = floor(safeArea.maxY)
            let useIntegerBounds = (maxXBound - minXBound >= 1.0) && (maxYBound - minYBound >= 1.0)
            let innerMinX = useIntegerBounds ? minXBound : safeArea.minX
            let innerMinY = useIntegerBounds ? minYBound : safeArea.minY
            let innerMaxX = useIntegerBounds ? maxXBound : safeArea.maxX
            let innerMaxY = useIntegerBounds ? maxYBound : safeArea.maxY
            let availWidth = max(1.0, innerMaxX - innerMinX)
            let availHeight = max(1.0, innerMaxY - innerMinY)

            let insetX = useIntegerBounds ? min(24.0, floor(availWidth * 0.08)) : 0.0
            let insetY = useIntegerBounds ? min(24.0, floor(availHeight * 0.08)) : 0.0
            let usableMinX = innerMinX + insetX
            let usableMinY = innerMinY + insetY
            let usableWidth = max(1.0, availWidth - insetX * 2.0)
            let usableHeight = max(1.0, availHeight - insetY * 2.0)

            let step: CGFloat = 28.0
            let count = targets.count
            let maxCascadeSpan = CGFloat(max(0, count - 1)) * step
            let minPreferredW = min(240.0, availWidth)
            let minPreferredH = min(180.0, availHeight)

            var mutations: [WindowFrameMutation] = []
            mutations.reserveCapacity(count)

            for (idx, tracked) in targets.enumerated() {
                let rawW = tracked.frame.width
                let rawH = tracked.frame.height
                let finiteW = (rawW.isFinite && rawW > 0) ? rawW : min(640.0, usableWidth)
                let finiteH = (rawH.isFinite && rawH > 0) ? rawH : min(440.0, usableHeight)

                let maxTargetW = max(minPreferredW, usableWidth - min(maxCascadeSpan, usableWidth * 0.25))
                let maxTargetH = max(minPreferredH, usableHeight - min(maxCascadeSpan, usableHeight * 0.25))
                let unclampedW = min(max(minPreferredW, finiteW), maxTargetW)
                let unclampedH = min(max(minPreferredH, finiteH), maxTargetH)
                let targetWidth = min(availWidth, useIntegerBounds ? max(1.0, floor(unclampedW)) : unclampedW)
                let targetHeight = min(availHeight, useIntegerBounds ? max(1.0, floor(unclampedH)) : unclampedH)

                let groupWidth = min(usableWidth, targetWidth + maxCascadeSpan)
                let groupHeight = min(usableHeight, targetHeight + maxCascadeSpan)
                let rawOriginX = usableMinX + max(0.0, (usableWidth - groupWidth) * 0.5) + CGFloat(idx) * step
                let rawOriginY = usableMinY + max(0.0, (usableHeight - groupHeight) * 0.5) + CGFloat(idx) * step
                let alignedX = useIntegerBounds ? floor(rawOriginX) : rawOriginX
                let alignedY = useIntegerBounds ? floor(rawOriginY) : rawOriginY

                let clampedX = min(max(innerMinX, alignedX), max(innerMinX, innerMaxX - targetWidth))
                let clampedY = min(max(innerMinY, alignedY), max(innerMinY, innerMaxY - targetHeight))
                let gatheredFrame = CGRect(x: clampedX, y: clampedY, width: targetWidth, height: targetHeight)
                mutations.append(WindowFrameMutation(windowID: tracked.windowID, frame: gatheredFrame, animated: false))
            }

            let liveMutations = mutations.filter {
                stageManager.isStageVisibleOnAnyDisplay(stage.id) && !stageManager.isWindowStashedOrHidden($0.windowID)
            }
            if !liveMutations.isEmpty {
                _ = try await stageManager.windowAccessibility.applyBatchFrames(liveMutations)
                for mutation in liveMutations {
                    stageManager.updateWindowFrameRecord(
                        mutation.windowID,
                        inStageID: stage.id,
                        frame: PersistedRect(mutation.frame),
                        displayKey: monitor.stableKey
                    )
                }
            }
            return "Gathered \(liveMutations.count) floating window(s) in \(stage.name)"
        }
    }

    // MARK: - Transaction Capture & Atomic Restoration

    private static func cleanOverrideProbeCandidate(for windowID: WindowID) -> WindowLayoutCandidate {
        WindowLayoutCandidate(
            windowID: windowID,
            pid: 0,
            bundleIdentifier: nil,
            appName: nil,
            title: "",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: .zero,
            displayStableKey: nil,
            isMinimized: false,
            isFullscreen: false,
            isHiddenByApp: false,
            isResizable: true,
            isMovable: true
        )
    }

    private func hasRuntimeFloatOverride(_ windowID: WindowID) -> Bool {
        let probe = Self.cleanOverrideProbeCandidate(for: windowID)
        let decision = behaviorRules.evaluate(probe, stageMode: .native, displayStableKey: nil)
        return decision.reason == "window has runtime float override"
    }

    private func captureUndoTransaction() -> AIStagingUndoTransaction {
        let sortedStages = stageManager.stages.sorted { $0.orderIndex < $1.orderIndex }
        let capturedStages = sortedStages.map { stage in
            AIStagingUndoTransaction.CapturedStageState(
                id: stage.id,
                name: stage.name,
                mode: stage.mode,
                orderIndex: stage.orderIndex,
                isPinned: stage.isPinned,
                primaryDisplayKey: stage.primaryDisplayKey,
                windows: stage.windows,
                zOrderWindowIDs: stage.zOrderWindowIDs,
                focusedWindowID: stage.focusedWindowID,
                assignedPresetID: presetStore.assignedPresetID(for: stage.id)
            )
        }

        let displayBounds = topologyProvider.connectedMonitors().map(\.frame)
        var frames: [WindowID: CGRect] = [:]
        for tracked in windowTracker.windows {
            let isStashedOrParked = stageManager.isWindowStashedOrHidden(tracked.windowID)
                || (!displayBounds.isEmpty && LiveWindowFrameParker.isFrameCornerParked(tracked.frame, in: displayBounds))
            if isStashedOrParked,
               let persisted = stageManager.stageContaining(windowID: tracked.windowID)?.windowRecords[tracked.windowID]?.lastKnownFrame {
                frames[tracked.windowID] = persisted.cgRect
            } else {
                frames[tracked.windowID] = tracked.frame
            }
        }
        let showInAllIDs = Set(
            windowTracker.windows.map(\.windowID).filter { stageManager.isWindowShownInAllStages($0) }
        )

        let activeDeepWork = activeDeepWorkSessionProvider?()
        let initialDeepWorkState = AIStagingUndoTransaction.CapturedDeepWorkState(
            wasActive: (isDeepWorkActiveProvider?() ?? false) || (activeDeepWork != nil),
            remainingMinutes: activeDeepWork?.durationMinutes ?? 45,
            focusLabel: activeDeepWork?.focusLabel ?? ""
        )

        return AIStagingUndoTransaction(
            id: UUID(),
            capturedAt: now(),
            stages: capturedStages,
            activeStageID: stageManager.activeStageID,
            showInAllStagesWindowIDs: showInAllIDs,
            windowFrames: frames,
            runtimeFloatingOverrides: [:],
            runtimeTileIgnoredOverrides: [:],
            createdStageIDs: [],
            minimizedWindowIDs: [],
            priorDisplayWarmPresetsByDisplayKey: [:],
            initialDeepWorkState: initialDeepWorkState,
            mutatedDeepWorkState: false,
            nonReversibleNotes: []
        )
    }

    private func applyUndoTransaction(_ transaction: AIStagingUndoTransaction) async throws -> AIStagingUndoResult {
        var recreatedMapping: [StageID: StageID] = [:]
        var nonReversible = transaction.nonReversibleNotes

        // 1. Recreate any stages that were closed during execution.
        for captured in transaction.stages where stageManager.stage(for: captured.id) == nil {
            let recreated = try await stageManager.createStage(
                name: captured.name,
                mode: captured.mode,
                primaryDisplayKey: captured.primaryDisplayKey,
                isPinned: captured.isPinned,
                switchToNewStage: false
            )
            recreatedMapping[captured.id] = recreated.id
            if recreated.id != captured.id {
                nonReversible.append(
                    "Recreated closed Stage '\(captured.name)' with new StageID \(recreated.id.rawValue.uuidString)"
                )
            }
        }

        func currentStageID(for originalID: StageID) -> StageID {
            recreatedMapping[originalID] ?? originalID
        }

        // 2. Restore window stage memberships and z-order (preserving shared & showInAllStages).
        let trackedSet = Set(windowTracker.windows.map(\.windowID))
        var targetStageIDsByWindow: [WindowID: [StageID]] = [:]
        var orderedWindowIDs: [WindowID] = []
        for captured in transaction.stages {
            let liveStageID = currentStageID(for: captured.id)
            guard stageManager.stage(for: liveStageID) != nil else { continue }
            for wid in captured.zOrderWindowIDs + captured.windows {
                guard trackedSet.contains(wid) || stageManager.stageContaining(windowID: wid) != nil else { continue }
                if targetStageIDsByWindow[wid] == nil {
                    orderedWindowIDs.append(wid)
                }
                if !(targetStageIDsByWindow[wid]?.contains(liveStageID) ?? false) {
                    targetStageIDsByWindow[wid, default: []].append(liveStageID)
                }
            }
        }
        for wid in orderedWindowIDs {
            let stageIDs = targetStageIDsByWindow[wid] ?? []
            let isShowInAll = transaction.showInAllStagesWindowIDs.contains(wid)
            if !stageIDs.isEmpty || isShowInAll {
                try? await stageManager.setWindowStages(wid, stageIDs: stageIDs, showInAllStages: isShowInAll)
            }
        }

        // 3. Delete any stages created by the AI plan (now emptied of original windows).
        let fallbackDest = transaction.activeStageID.map(currentStageID(for:))
            ?? transaction.stages.first.map { currentStageID(for: $0.id) }
        for createdID in transaction.createdStageIDs.reversed() where stageManager.stage(for: createdID) != nil {
            if stageManager.stages.count > 1 {
                let moveTarget = (fallbackDest != createdID) ? fallbackDest : nil
                try? await stageManager.deleteStage(id: createdID, moveWindowsTo: moveTarget)
            }
        }

        // 4. Restore stage names, modes, and order.
        for captured in transaction.stages {
            let liveStageID = currentStageID(for: captured.id)
            if let live = stageManager.stage(for: liveStageID) {
                if live.name != captured.name {
                    try? stageManager.renameStage(id: liveStageID, name: captured.name)
                }
                if live.mode != captured.mode {
                    try? stageManager.setStageMode(id: liveStageID, mode: captured.mode)
                }
            }
        }

        let desiredOrder = transaction.stages.map { currentStageID(for: $0.id) }
        if desiredOrder.count == stageManager.stages.count && Set(desiredOrder) == Set(stageManager.stages.map(\.id)) {
            try? stageManager.reorderStages(desiredOrder)
        }

        // 5. Restore active Stage.
        if let originalActive = transaction.activeStageID {
            let targetActive = currentStageID(for: originalActive)
            if stageManager.stage(for: targetActive) != nil && stageManager.activeStageID != targetActive {
                _ = try? await stageManager.switchToStage(targetActive, reason: .userAction)
            }
        }

        // 6. Restore Bento preset assignments.
        var restoredPresetCount = 0
        for captured in transaction.stages {
            let liveStageID = currentStageID(for: captured.id)
            if let presetID = captured.assignedPresetID {
                try? presetStore.assignPreset(presetID, to: liveStageID, persist: true)
                restoredPresetCount += 1
            } else {
                try? presetStore.clearAssignment(for: liveStageID, persist: true)
            }
        }

        // 7. Restore runtime WindowBehaviorRules overrides.
        for (wid, wasFloating) in transaction.runtimeFloatingOverrides {
            behaviorRules.setWindowFloating(wasFloating, windowID: wid)
        }
        for (wid, wasTileIgnored) in transaction.runtimeTileIgnoredOverrides {
            behaviorRules.setWindowTileIgnored(wasTileIgnored, windowID: wid)
        }

        // 8. Unminiaturize any windows minimized by the AI plan.
        var unminiaturizedCount = 0
        if let miniaturizer = windowMiniaturizer {
            for wid in transaction.minimizedWindowIDs {
                if miniaturizer.unminiaturize(windowID: wid) {
                    unminiaturizedCount += 1
                }
            }
        }

        // 8b. Restore display warm presets mutated by `applyDisplayWarmPreset`.
        for displayKey in transaction.priorDisplayWarmPresetsByDisplayKey.keys.sorted() {
            if let previousPreset = transaction.priorDisplayWarmPresetsByDisplayKey[displayKey] {
                onApplyDisplayWarmPreset?(previousPreset, displayKey)
            }
        }

        // 8c. Restore Deep Work state mutated by `startDeepWork` / `stopDeepWork`.
        if transaction.mutatedDeepWorkState {
            if transaction.initialDeepWorkState.wasActive {
                let restoredLabel = transaction.initialDeepWorkState.focusLabel
                await onStartDeepWork?(
                    transaction.initialDeepWorkState.remainingMinutes,
                    restoredLabel.isEmpty ? nil : restoredLabel
                )
            } else if isDeepWorkActiveProvider?() != false {
                await onStopDeepWork?()
            }
        }

        // 9. Batch restore window frames for active-stage or unstashed windows; update stashed inactive records in place.
        var frameMutations: [WindowFrameMutation] = []
        for wid in transaction.windowFrames.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let frame = transaction.windowFrames[wid] else { continue }
            let activeStages = stageManager.stages.filter {
                stageManager.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(wid)
            }
            if !activeStages.isEmpty || !stageManager.isWindowStashedOrHidden(wid) {
                frameMutations.append(WindowFrameMutation(windowID: wid, frame: frame, animated: false))
            } else {
                for owningStage in stageManager.stagesContaining(windowID: wid) {
                    stageManager.updateWindowFrameRecord(
                        wid,
                        inStageID: owningStage.id,
                        frame: PersistedRect(frame),
                        displayKey: owningStage.windowRecords[wid]?.displayKey
                    )
                }
            }
        }
        if !frameMutations.isEmpty {
            _ = try? await stageManager.windowAccessibility.applyBatchFrames(frameMutations)
            for mutation in frameMutations {
                let visibleStages = stageManager.stages.filter {
                    stageManager.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(mutation.windowID)
                }
                let targetStages = visibleStages.isEmpty
                    ? stageManager.stagesContaining(windowID: mutation.windowID)
                    : visibleStages
                for targetStage in targetStages {
                    stageManager.updateWindowFrameRecord(
                        mutation.windowID,
                        inStageID: targetStage.id,
                        frame: PersistedRect(mutation.frame),
                        displayKey: targetStage.windowRecords[mutation.windowID]?.displayKey
                    )
                }
            }
        }

        return AIStagingUndoResult(
            transactionID: transaction.id,
            restoredStageCount: transaction.stages.count,
            restoredWindowFrameCount: frameMutations.count,
            restoredPresetCount: restoredPresetCount,
            unminiaturizedWindowCount: unminiaturizedCount,
            nonReversibleSteps: nonReversible,
            recreatedStageIDMapping: recreatedMapping
        )
    }

    // MARK: - Live Resolution Helpers

    private func resolveLiveStage(stageID: StageID?, stageName: String?) -> Stage? {
        if let stageID, let exact = stageManager.stage(for: stageID) {
            return exact
        }
        if let rawName = stageName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            if let exactName = stageManager.stages.first(where: { $0.name == rawName }) {
                return exactName
            }
            if let insensitive = stageManager.stages.first(where: { $0.name.caseInsensitiveCompare(rawName) == .orderedSame }) {
                return insensitive
            }
        }
        if stageID == nil && stageName == nil {
            return stageManager.activeStage ?? stageManager.stages.first
        }
        return nil
    }

    private func resolveLiveWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        snapshot: AIStagingSnapshot
    ) -> TrackedWindow? {
        if let windowID, let direct = windowTracker.window(for: windowID) {
            return direct
        }
        if let snapWin = AIStagingAction.resolveWindow(
            windowID: windowID,
            appBundleID: appBundleID,
            windowTitle: windowTitle,
            in: snapshot
        ),
           let tracked = windowTracker.window(for: snapWin.windowID) {
            return tracked
        }

        let normalizedBundle = appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedTitle = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = windowTracker.windows.filter { win in
            let bundleOK: Bool
            if let normalizedBundle, !normalizedBundle.isEmpty {
                bundleOK = win.bundleIdentifier?.lowercased() == normalizedBundle
                    || win.appName?.lowercased() == normalizedBundle
            } else {
                bundleOK = true
            }
            let titleOK: Bool
            if let normalizedTitle, !normalizedTitle.isEmpty {
                titleOK = win.title.lowercased().contains(normalizedTitle)
            } else {
                titleOK = true
            }
            return bundleOK && titleOK
        }
        return matches.first(where: \.isFocused) ?? matches.first
    }

    private func resolveExplicitMonitor(forKey key: String) -> MonitorSnapshot? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let monitors = topologyProvider.connectedMonitors()
        if let exact = monitors.first(where: { $0.stableKey == trimmed }) {
            return exact
        }
        return monitors.first(where: {
            $0.stableKey.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame
        })
    }

    private func resolveMonitor(forKey key: String?) -> MonitorSnapshot? {
        let monitors = topologyProvider.connectedMonitors()
        if let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            if let exact = monitors.first(where: { $0.stableKey == trimmed }) {
                return exact
            }
            if let insensitive = monitors.first(where: {
                $0.stableKey.caseInsensitiveCompare(trimmed) == .orderedSame
                    || $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                return insensitive
            }
        }
        return monitors.first(where: \.isMain) ?? monitors.first
    }

    private func resolvePreset(presetID: UUID?, presetName: String?) -> BentoPreset? {
        if let presetID, let exact = presetStore.preset(id: presetID) {
            return exact
        }
        if let rawName = presetName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let all = presetStore.allPresets()
            if let exactName = all.first(where: { $0.name.caseInsensitiveCompare(rawName) == .orderedSame }) {
                return exactName
            }
            if let partial = all.first(where: { $0.name.localizedCaseInsensitiveContains(rawName) }) {
                return partial
            }
        }
        return nil
    }

    private func eligibleWindows(in stage: Stage, stageMode: DefaultWindowMode) -> [TrackedWindow] {
        stage.windows.compactMap { wid -> TrackedWindow? in
            guard let tracked = windowTracker.window(for: wid) else { return nil }
            let candidate = WindowLayoutCandidate(trackedWindow: tracked)
            let decision = behaviorRules.evaluate(candidate, stageMode: stageMode, displayStableKey: tracked.displayStableKey)
            return decision.isTileEligible ? tracked : nil
        }
    }
}
