import Foundation
import os

public struct RemoteWindowControlLoadResult: Sendable, Equatable {
    public let value: RemoteWindowControlConfigRecord
    public let quarantinedURL: URL?
    public let warning: String?

    public init(
        value: RemoteWindowControlConfigRecord,
        quarantinedURL: URL? = nil,
        warning: String? = nil
    ) {
        self.value = value
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol RemoteWindowControlStoring: Sendable {
    func loadConfiguration() -> RemoteWindowControlLoadResult
    func saveConfiguration(_ config: RemoteWindowControlConfigRecord) throws
}

/// Atomic local-only persistence store for non-secret single-window remote settings.
/// Fails closed (`enabled = false`) on missing, corrupt, or unreadable files.
public struct RemoteWindowControlStore: RemoteWindowControlStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadConfiguration() -> RemoteWindowControlLoadResult {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                RemoteWindowControlConfigRecord.self,
                from: paths.remoteWindowControlConfigFile
            ) {
            case let .loaded(value):
                return RemoteWindowControlLoadResult(value: value)
            case .missing:
                return RemoteWindowControlLoadResult(value: .default)
            case let .quarantined(quarantineURL, reason):
                return RemoteWindowControlLoadResult(
                    value: .default,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt remote-window-control.json quarantined: \(reason)"
                )
            }
        } catch {
            // Fail closed (enabled == false) so malformed or future schemas never open a listener.
            return RemoteWindowControlLoadResult(
                value: .default,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveConfiguration(_ config: RemoteWindowControlConfigRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(config, to: paths.remoteWindowControlConfigFile)
    }
}

/// In-memory store for isolated unit tests and headless harnesses.
public final class InMemoryRemoteWindowControlStore: RemoteWindowControlStoring, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<RemoteWindowControlConfigRecord>

    public init(initial: RemoteWindowControlConfigRecord = .default) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    public func loadConfiguration() -> RemoteWindowControlLoadResult {
        RemoteWindowControlLoadResult(value: lock.withLock { $0 })
    }

    public func saveConfiguration(_ config: RemoteWindowControlConfigRecord) throws {
        lock.withLock { $0 = config }
    }
}
