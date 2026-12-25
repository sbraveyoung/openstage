import Foundation

public struct DisplayControlLoadResult: Sendable, Equatable {
    public let configuration: DisplayControlConfigurationRecord
    public let quarantinedURL: URL?
    public let warning: String?

    public init(
        configuration: DisplayControlConfigurationRecord,
        quarantinedURL: URL? = nil,
        warning: String? = nil
    ) {
        self.configuration = configuration
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol DisplayControlStoring: Sendable {
    func loadConfiguration() -> DisplayControlLoadResult
    func saveConfiguration(_ config: DisplayControlConfigurationRecord) throws
}

/// Atomic local persistence store for `display-control-config.json` with `.corrupt` quarantine fail-open.
public struct DisplayControlStore: DisplayControlStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadConfiguration() -> DisplayControlLoadResult {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                DisplayControlConfigurationRecord.self,
                from: paths.displayControlConfigURL
            ) {
            case let .loaded(config):
                return DisplayControlLoadResult(configuration: config)
            case .missing:
                return DisplayControlLoadResult(configuration: .default)
            case let .quarantined(quarantineURL, reason):
                return DisplayControlLoadResult(
                    configuration: .default,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt display control configuration quarantined: \(reason)"
                )
            }
        } catch {
            return DisplayControlLoadResult(
                configuration: .default,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveConfiguration(_ config: DisplayControlConfigurationRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(config, to: paths.displayControlConfigURL)
    }
}
