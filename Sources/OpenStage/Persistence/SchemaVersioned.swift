import Foundation

/// Protocol adopted by persisted JSON documents carrying an explicit `schemaVersion`.
public protocol SchemaVersioned: Codable, Sendable {
    static var currentSchemaVersion: Int { get }
    var schemaVersion: Int { get }
}

/// Minimal header decoded prior to full payload deserialization to protect future/legacy schemas.
public struct SchemaEnvelope: Codable, Sendable, Equatable {
    public let schemaVersion: Int

    public init(schemaVersion: Int) {
        self.schemaVersion = schemaVersion
    }
}

public enum SchemaError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedFutureVersion(found: Int, maxSupported: Int)
    case legacyVersionRequiresMigration(found: Int, current: Int)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFutureVersion(found, maxSupported):
            return "Document schema version \(found) is newer than supported version \(maxSupported)."
        case let .legacyVersionRequiresMigration(found, current):
            return "Document schema version \(found) is older than current version \(current) and requires migration."
        }
    }
}
