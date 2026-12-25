import Foundation

public struct FocusIntelligenceLoadResult: Sendable {
    public let value: FocusIntelligenceConfigurationRecord
    public let quarantinedURL: URL?
    public let warning: String?

    public init(
        value: FocusIntelligenceConfigurationRecord,
        quarantinedURL: URL? = nil,
        warning: String? = nil
    ) {
        self.value = value
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol FocusIntelligenceStoring: Sendable {
    func loadConfiguration() -> FocusIntelligenceLoadResult
    func saveConfiguration(_ config: FocusIntelligenceConfigurationRecord) throws
}

/// Atomic local-only persistence store for Focus Intelligence breadcrumbs, principles,
/// per-Stage daily focus ledger, soundscape preferences, spotlight, and curtain theme.
public struct FocusIntelligenceStore: FocusIntelligenceStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadConfiguration() -> FocusIntelligenceLoadResult {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                FocusIntelligenceConfigurationRecord.self,
                from: paths.focusIntelligenceConfigURL
            ) {
            case let .loaded(value):
                return FocusIntelligenceLoadResult(value: value)
            case .missing:
                return FocusIntelligenceLoadResult(value: .default)
            case let .quarantined(quarantineURL, reason):
                return FocusIntelligenceLoadResult(
                    value: .default,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt focus intelligence config quarantined: \(reason)"
                )
            }
        } catch {
            return FocusIntelligenceLoadResult(
                value: .default,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveConfiguration(_ config: FocusIntelligenceConfigurationRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(config, to: paths.focusIntelligenceConfigURL)
    }
}
