import OpenStagePersistence
import Foundation
import os

/// Persisted schema-versioned document storing user-assigned display nicknames keyed by `DisplayFingerprint.stableKey`.
public struct MonitorNicknamesDocument: SchemaVersioned, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var nicknamesByStableKey: [String: String]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        nicknamesByStableKey: [String: String] = [:],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.nicknamesByStableKey = nicknamesByStableKey
        self.updatedAt = updatedAt
    }
}

/// Thread-safe persistent store for user-defined display nicknames backed by `DurableFile`.
public final class MonitorNicknameStore: @unchecked Sendable {
    private struct State: Sendable {
        var nicknamesByStableKey: [String: String] = [:]
    }

    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.now = now
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(fileURL: paths.monitorNicknamesURL, durableFile: durableFile, now: now)
    }

    public func load() throws {
        let outcome = try durableFile.readVersionedOrQuarantineWithOutcome(
            MonitorNicknamesDocument.self,
            from: fileURL
        )
        switch outcome {
        case let .loaded(document):
            let sanitized = Self.sanitizeMap(document.nicknamesByStableKey)
            lock.withLock { $0.nicknamesByStableKey = sanitized }
        case .missing:
            lock.withLock { $0.nicknamesByStableKey = [:] }
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.display.warning(
                "Quarantined corrupt monitor nicknames file to \(quarantineURL.path): \(reason)"
            )
            lock.withLock { $0.nicknamesByStableKey = [:] }
        }
    }

    public func nickname(for fingerprint: DisplayFingerprint) -> String? {
        nickname(forStableKey: fingerprint.stableKey)
    }

    public func nickname(forStableKey stableKey: String) -> String? {
        lock.withLock { $0.nicknamesByStableKey[stableKey] }
    }

    public func allNicknames() -> [String: String] {
        lock.withLock { $0.nicknamesByStableKey }
    }

    public func setNickname(_ nickname: String?, for fingerprint: DisplayFingerprint) throws {
        try setNickname(nickname, forStableKey: fingerprint.stableKey)
    }

    public func setNickname(_ nickname: String?, forStableKey stableKey: String) throws {
        let normalizedKey = stableKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }

        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = lock.withLock { state -> [String: String] in
            if let trimmed, !trimmed.isEmpty {
                state.nicknamesByStableKey[normalizedKey] = trimmed
            } else {
                state.nicknamesByStableKey.removeValue(forKey: normalizedKey)
            }
            return state.nicknamesByStableKey
        }

        let document = MonitorNicknamesDocument(
            nicknamesByStableKey: snapshot,
            updatedAt: now()
        )
        try durableFile.writeAtomically(document, to: fileURL)
    }

    private static func sanitizeMap(_ raw: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in raw {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty, !trimmedVal.isEmpty {
                result[trimmedKey] = trimmedVal
            }
        }
        return result
    }
}
