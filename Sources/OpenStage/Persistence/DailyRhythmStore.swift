import Foundation

public struct DailyRhythmLoadResult<T: Sendable>: Sendable {
    public let value: T
    public let quarantinedURL: URL?
    public let warning: String?

    public init(value: T, quarantinedURL: URL? = nil, warning: String? = nil) {
        self.value = value
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol DailyRhythmStoring: Sendable {
    func loadConfiguration() -> DailyRhythmLoadResult<DailyRhythmConfigurationRecord>
    func saveConfiguration(_ config: DailyRhythmConfigurationRecord) throws

    func loadRuntimeState() -> DailyRhythmLoadResult<DailyRhythmRuntimeStateRecord>
    func saveRuntimeState(_ state: DailyRhythmRuntimeStateRecord) throws

    func loadJournal() -> DailyRhythmLoadResult<DailyRhythmJournalRecord>
    func saveJournal(_ journal: DailyRhythmJournalRecord) throws

    func appendShutdownNoteMarkdown(_ note: ShutdownNoteRecord) throws
    func appendBrainDumpMarkdown(_ entry: NightBrainDumpEntryRecord) throws
}

/// Atomic local-only persistence store for Daily Rhythm configuration, crash-recovery ledgers,
/// and human-readable Markdown Shutdown Notes / Night Brain-Dump journals.
public struct DailyRhythmStore: DailyRhythmStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadConfiguration() -> DailyRhythmLoadResult<DailyRhythmConfigurationRecord> {
        loadVersioned(
            DailyRhythmConfigurationRecord.self,
            from: paths.dailyRhythmConfigURL,
            fallback: .default
        )
    }

    public func saveConfiguration(_ config: DailyRhythmConfigurationRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(config, to: paths.dailyRhythmConfigURL)
    }

    public func loadRuntimeState() -> DailyRhythmLoadResult<DailyRhythmRuntimeStateRecord> {
        loadVersioned(
            DailyRhythmRuntimeStateRecord.self,
            from: paths.dailyRhythmRuntimeURL,
            fallback: .idle
        )
    }

    public func saveRuntimeState(_ state: DailyRhythmRuntimeStateRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(state, to: paths.dailyRhythmRuntimeURL)
    }

    public func loadJournal() -> DailyRhythmLoadResult<DailyRhythmJournalRecord> {
        loadVersioned(
            DailyRhythmJournalRecord.self,
            from: paths.dailyRhythmJournalURL,
            fallback: .empty
        )
    }

    public func saveJournal(_ journal: DailyRhythmJournalRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(journal, to: paths.dailyRhythmJournalURL)
    }

    public func appendShutdownNoteMarkdown(_ note: ShutdownNoteRecord) throws {
        try paths.ensureDailyRhythmDirectoryExists()
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: note.createdAt)
        var tags: [String] = []
        if note.phoneParkedConfirmed { tags.append("phone-parked") }
        if note.manualLampDimmedConfirmed { tags.append("lamp-dimmed") }
        let tagSuffix = tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"

        var lines: [String] = [
            "## \(note.cycleKey) — \(stamp)\(tagSuffix)",
            "- Stopped at: \(note.stoppedAt)",
            "- Tomorrow's first step: \(note.tomorrowFirstStep)"
        ]
        if !note.todayOneWin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("- Today's win: \(note.todayOneWin)")
        }
        if !note.strayThoughts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("- Stray thoughts: \(note.strayThoughts)")
        }
        lines.append("")
        let addition = lines.joined(separator: "\n") + "\n"
        try appendUTF8(addition, to: paths.dailyRhythmShutdownNotesMarkdownURL, header: "# OpenStage Shutdown Notes\n\n")
    }

    public func appendBrainDumpMarkdown(_ entry: NightBrainDumpEntryRecord) throws {
        try paths.ensureDailyRhythmDirectoryExists()
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: entry.createdAt)
        let cleaned = entry.text.replacingOccurrences(of: "\n", with: " ")
        let addition = "- [\(entry.cycleKey) \(stamp)] \(cleaned)\n"
        try appendUTF8(addition, to: paths.dailyRhythmBrainDumpMarkdownURL, header: "# OpenStage Night Brain-Dump\n\n")
    }

    // MARK: - Helpers

    private func loadVersioned<T: SchemaVersioned>(
        _ type: T.Type,
        from url: URL,
        fallback: T
    ) -> DailyRhythmLoadResult<T> {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(type, from: url) {
            case let .loaded(value):
                return DailyRhythmLoadResult(value: value)
            case .missing:
                return DailyRhythmLoadResult(value: fallback)
            case let .quarantined(quarantineURL, reason):
                return DailyRhythmLoadResult(
                    value: fallback,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt file quarantined: \(reason)"
                )
            }
        } catch {
            // Fail open on unexpected future schema or transient I/O errors so the user is never locked out.
            return DailyRhythmLoadResult(
                value: fallback,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    private func appendUTF8(_ content: String, to url: URL, header: String) throws {
        let existing: String
        if FileManager.default.fileExists(atPath: url.path) {
            existing = (try? String(contentsOf: url, encoding: .utf8)) ?? header
        } else {
            existing = header
        }
        let updated = existing + content
        guard let data = updated.data(using: .utf8) else { return }
        try durableFile.writeDataAtomically(data, to: url)
    }
}
