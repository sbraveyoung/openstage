import OpenStagePersistence
import Foundation

public enum StageSwitchScope: Hashable, Codable, Sendable {
    case global
    case display(String)
}

public struct StageSwitchRequest: Sendable, Equatable {
    public let id: UUID
    public let targetStageID: StageID
    public let scope: StageSwitchScope
    public let reason: StageSwitchReason
    public let requestedAt: Date

    public init(
        id: UUID = UUID(),
        targetStageID: StageID,
        scope: StageSwitchScope = .global,
        reason: StageSwitchReason = .userAction,
        requestedAt: Date = Date()
    ) {
        self.id = id
        self.targetStageID = targetStageID
        self.scope = scope
        self.reason = reason
        self.requestedAt = requestedAt
    }
}

/// Serializes Stage switch execution per scope while coalescing rapid bursts (latest-wins).
///
/// Once an execution begins, it runs atomically to completion so `WindowSpaceStash` never
/// leaves windows partially stashed. Newer requests submitted mid-flight replace any queued
/// pending request (resuming the superseded caller with `.coalesced(supersededBy:)`).
public actor StageSwitchRequestArbiter {
    private struct PendingEntry {
        let request: StageSwitchRequest
        let executor: @Sendable (StageSwitchRequest) async throws -> StageSwitchResult
        let continuation: CheckedContinuation<StageSwitchResult, Error>
    }

    private struct ScopeState {
        var activeRequestID: UUID?
        var pending: PendingEntry?
    }

    private var scopes: [StageSwitchScope: ScopeState] = [:]
    public private(set) var submissionGeneration: UInt64 = 0

    public init() {}

    public var isSwitching: Bool {
        scopes.values.contains { $0.activeRequestID != nil }
    }

    public func isSwitching(scope: StageSwitchScope) -> Bool {
        scopes[scope]?.activeRequestID != nil
    }

    public func hasPendingRequest(for scope: StageSwitchScope = .global) -> Bool {
        scopes[scope]?.pending != nil
    }

    public var hasAnyPendingRequest: Bool {
        scopes.values.contains { $0.pending != nil }
    }

    public func submit(
        _ request: StageSwitchRequest,
        executor: @escaping @Sendable (StageSwitchRequest) async throws -> StageSwitchResult
    ) async throws -> StageSwitchResult {
        if Task.isCancelled {
            return .cancelled
        }
        submissionGeneration &+= 1

        let scope = request.scope
        if scopes[scope]?.activeRequestID == nil {
            return try await executeSerialLoop(initialRequest: request, executor: executor)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var state = scopes[scope] ?? ScopeState()
                if let previous = state.pending {
                    previous.continuation.resume(
                        returning: .coalesced(supersededBy: request.targetStageID)
                    )
                }
                state.pending = PendingEntry(
                    request: request,
                    executor: executor,
                    continuation: continuation
                )
                scopes[scope] = state
            }
        } onCancel: {
            Task {
                await self.cancelPending(requestID: request.id, scope: scope)
            }
        }
    }

    private func executeSerialLoop(
        initialRequest: StageSwitchRequest,
        executor: @escaping @Sendable (StageSwitchRequest) async throws -> StageSwitchResult
    ) async throws -> StageSwitchResult {
        let scope = initialRequest.scope
        var state = scopes[scope] ?? ScopeState()
        state.activeRequestID = initialRequest.id
        scopes[scope] = state

        do {
            let initialResult = try await executor(initialRequest)
            await drainScope(scope)
            return initialResult
        } catch {
            await drainScope(scope)
            throw error
        }
    }

    private func drainScope(_ scope: StageSwitchScope) async {
        while true {
            guard var state = scopes[scope], let next = state.pending else {
                scopes[scope]?.activeRequestID = nil
                if scopes[scope]?.pending == nil {
                    scopes.removeValue(forKey: scope)
                }
                return
            }

            state.pending = nil
            state.activeRequestID = next.request.id
            scopes[scope] = state

            do {
                let executor = next.executor
                let request = next.request
                let result = try await Task {
                    try await executor(request)
                }.value
                next.continuation.resume(returning: result)
            } catch {
                next.continuation.resume(throwing: error)
            }
        }
    }

    private func cancelPending(requestID: UUID, scope: StageSwitchScope) {
        guard var state = scopes[scope],
              let pending = state.pending,
              pending.request.id == requestID else {
            return
        }
        state.pending = nil
        scopes[scope] = state
        pending.continuation.resume(returning: .cancelled)
    }
}
