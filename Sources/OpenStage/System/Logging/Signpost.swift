import Foundation
import os

/// Signpost performance tracing categories aligned with hot paths across OpenStage.
public enum SignpostCategory: String, CaseIterable, Sendable {
    case stageSwitch
    case windowDiscovery
    case axRead
    case animationFrame
    case persistence
    case continuity
    case thumbnail
    case aiStaging
}

/// Active interval handle returned by `Signpost.begin`.
public struct SignpostToken: @unchecked Sendable {
    fileprivate let signposter: OSSignposter
    fileprivate let state: OSSignpostIntervalState
    fileprivate let name: StaticString

    fileprivate init(signposter: OSSignposter, state: OSSignpostIntervalState, name: StaticString) {
        self.signposter = signposter
        self.state = state
        self.name = name
    }
}

/// Lightweight wrapper around `OSSignposter` for zero-allocation latency instrumentation.
public enum Signpost {
    public static func signposter(for category: SignpostCategory) -> OSSignposter {
        OSSignposter(subsystem: OpenStageLog.subsystem, category: category.rawValue)
    }

    public static func begin(_ category: SignpostCategory, name: StaticString) -> SignpostToken {
        let poster = signposter(for: category)
        let id = poster.makeSignpostID()
        let state = poster.beginInterval(name, id: id)
        return SignpostToken(signposter: poster, state: state, name: name)
    }

    public static func end(_ token: SignpostToken) {
        token.signposter.endInterval(token.name, token.state)
    }

    public static func event(_ category: SignpostCategory, name: StaticString) {
        let poster = signposter(for: category)
        let id = poster.makeSignpostID()
        poster.emitEvent(name, id: id)
    }

    public static func measure<T>(
        _ category: SignpostCategory,
        name: StaticString,
        operation: () throws -> T
    ) rethrows -> T {
        let token = begin(category, name: name)
        defer { end(token) }
        return try operation()
    }

    public static func measureAsync<T>(
        _ category: SignpostCategory,
        name: StaticString,
        operation: () async throws -> T
    ) async rethrows -> T {
        let token = begin(category, name: name)
        defer { end(token) }
        return try await operation()
    }
}
