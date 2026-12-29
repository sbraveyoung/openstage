import Foundation

public struct RitualPackLoadResult<T: Sendable>: Sendable {
    public let value: T
    public let quarantinedURL: URL?
    public let warning: String?

    public init(
        value: T,
        quarantinedURL: URL? = nil,
        warning: String? = nil
    ) {
        self.value = value
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol RitualPackStoring: Sendable {
    func loadLibrary() -> RitualPackLoadResult<RitualPackLibraryRecord>
    func saveLibrary(_ library: RitualPackLibraryRecord) throws
    func loadJournal() -> RitualPackLoadResult<RitualPackJournalRecord>
    func saveJournal(_ journal: RitualPackJournalRecord) throws
}

/// Atomic local-only persistence store for `ritual-packs.json` and `ritual-packs-journal.json`.
public struct RitualPackStore: RitualPackStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadLibrary() -> RitualPackLoadResult<RitualPackLibraryRecord> {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                RitualPackLibraryRecord.self,
                from: paths.ritualPacksConfigURL
            ) {
            case let .loaded(value):
                return RitualPackLoadResult(value: value)
            case .missing:
                return RitualPackLoadResult(value: .default)
            case let .quarantined(quarantineURL, reason):
                return RitualPackLoadResult(
                    value: .default,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt ritual packs config quarantined: \(reason)"
                )
            }
        } catch {
            return RitualPackLoadResult(
                value: .default,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveLibrary(_ library: RitualPackLibraryRecord) throws {
        let parent = paths.ritualPacksConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try durableFile.writeAtomically(library, to: paths.ritualPacksConfigURL)
    }

    public func loadJournal() -> RitualPackLoadResult<RitualPackJournalRecord> {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                RitualPackJournalRecord.self,
                from: paths.ritualPacksJournalURL
            ) {
            case let .loaded(value):
                return RitualPackLoadResult(value: value)
            case .missing:
                return RitualPackLoadResult(value: .empty)
            case let .quarantined(quarantineURL, reason):
                return RitualPackLoadResult(
                    value: .empty,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt ritual packs journal quarantined: \(reason)"
                )
            }
        } catch {
            return RitualPackLoadResult(
                value: .empty,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveJournal(_ journal: RitualPackJournalRecord) throws {
        let parent = paths.ritualPacksJournalURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try durableFile.writeAtomically(journal, to: paths.ritualPacksJournalURL)
    }
}
