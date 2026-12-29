import Foundation

/// Resolves persistent storage locations under `~/Library/Application Support/OpenStage/`
/// or an injected root directory for isolated testing.
public struct AppSupportPaths: Sendable, Equatable {
    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    public static func live(fileManager: FileManager = .default) -> AppSupportPaths {
        let baseDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return AppSupportPaths(rootURL: baseDirectory.appendingPathComponent("OpenStage", isDirectory: true))
    }

    public var savedSetupsDirectory: URL {
        rootURL.appendingPathComponent("saved-setups", isDirectory: true)
    }

    public func savedSetupURL(id: UUID) -> URL {
        savedSetupsDirectory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    public var stageStoreJournalURL: URL {
        rootURL.appendingPathComponent("stage-store.journal.json", isDirectory: false)
    }

    public var windowStashJournalURL: URL {
        rootURL.appendingPathComponent("window-stash.journal.json", isDirectory: false)
    }

    public var windowStashLockURL: URL {
        rootURL.appendingPathComponent("window-stash.journal.json.lock", isDirectory: false)
    }

    public var workspaceCheckpointURL: URL {
        rootURL.appendingPathComponent("workspace-checkpoint.json", isDirectory: false)
    }

    public var workspaceLayoutURL: URL {
        rootURL.appendingPathComponent("workspace-layout.json", isDirectory: false)
    }

    public var tabbedPresetsURL: URL {
        rootURL.appendingPathComponent("tabbed-presets.json", isDirectory: false)
    }

    public var snapWheelConfigURL: URL {
        rootURL.appendingPathComponent("snap-wheel.json", isDirectory: false)
    }

    public var appRoutingRulesURL: URL {
        rootURL.appendingPathComponent("app-routing-rules.json", isDirectory: false)
    }

    public var userActionsURL: URL {
        rootURL.appendingPathComponent("user-actions.json", isDirectory: false)
    }

    public var aiPromptsURL: URL {
        rootURL.appendingPathComponent("ai-prompts.json", isDirectory: false)
    }

    public var monitorNicknamesURL: URL {
        rootURL.appendingPathComponent("monitor-nicknames.json", isDirectory: false)
    }

    public var displaySpacingURL: URL {
        rootURL.appendingPathComponent("display-spacing.json", isDirectory: false)
    }

    public var knownDisplaysURL: URL {
        rootURL.appendingPathComponent("known-displays.json", isDirectory: false)
    }

    public var singleInstanceLockURL: URL {
        rootURL.appendingPathComponent("openstage.lock", isDirectory: false)
    }

    public var singleInstanceSocketURL: URL {
        rootURL.appendingPathComponent("ipc.sock", isDirectory: false)
    }

    public var cliSocketURL: URL {
        rootURL.appendingPathComponent("cli.sock", isDirectory: false)
    }

    public var eventsSocketURL: URL {
        rootURL.appendingPathComponent("events.sock", isDirectory: false)
    }

    public var ritualPacksConfigURL: URL {
        rootURL.appendingPathComponent("ritual-packs.json", isDirectory: false)
    }

    public var ritualPacksJournalURL: URL {
        rootURL.appendingPathComponent("ritual-packs-journal.json", isDirectory: false)
    }

    public var dailyRhythmDirectory: URL {
        rootURL.appendingPathComponent("daily-rhythm", isDirectory: true)
    }

    public var dailyRhythmConfigURL: URL {
        rootURL.appendingPathComponent("daily-rhythm-config.json", isDirectory: false)
    }

    public var dailyRhythmRuntimeURL: URL {
        rootURL.appendingPathComponent("daily-rhythm-runtime.json", isDirectory: false)
    }

    public var dailyRhythmJournalURL: URL {
        rootURL.appendingPathComponent("daily-rhythm-journal.json", isDirectory: false)
    }

    public var dailyRhythmShutdownNotesMarkdownURL: URL {
        dailyRhythmDirectory.appendingPathComponent("shutdown-notes.md", isDirectory: false)
    }

    public var dailyRhythmBrainDumpMarkdownURL: URL {
        dailyRhythmDirectory.appendingPathComponent("night-brain-dump.md", isDirectory: false)
    }

    public var remoteWindowControlConfigFile: URL {
        rootURL.appendingPathComponent("remote-window-control.json", isDirectory: false)
    }

    public var displayControlConfigURL: URL {
        rootURL.appendingPathComponent("display-control-config.json", isDirectory: false)
    }

    public var focusIntelligenceConfigURL: URL {
        rootURL.appendingPathComponent("focus-intelligence.json", isDirectory: false)
    }

    public var contextTriggersConfigURL: URL {
        rootURL.appendingPathComponent("context-triggers.json", isDirectory: false)
    }

    public func ensureRootDirectoryExists(fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    public func ensureDailyRhythmDirectoryExists(fileManager: FileManager = .default) throws {
        try ensureRootDirectoryExists(fileManager: fileManager)
        try fileManager.createDirectory(at: dailyRhythmDirectory, withIntermediateDirectories: true)
    }

    public func ensureDirectoriesExist(fileManager: FileManager = .default) throws {
        try ensureRootDirectoryExists(fileManager: fileManager)
        try fileManager.createDirectory(at: savedSetupsDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: dailyRhythmDirectory, withIntermediateDirectories: true)
    }
}
