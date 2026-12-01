import AppKit
import OpenStagePersistence
import OpenStageSystem
import Foundation

/// Abstraction over `NSWorkspace` launches for `.openApplication` and `.openFile` user actions.
public protocol WorkspaceActionLaunching: Sendable {
    func openApplication(target: String, arguments: [String]) async throws
    func openFile(target: String) async throws
}

/// Errors produced during execution of any `UserActionRecord`.
public enum UserActionExecutionError: Error, Sendable, Equatable, LocalizedError {
    case actionNotFoundByID(UUID)
    case actionNotFoundByName(String)
    case actionDisabled(id: UUID, name: String)
    case applicationNotFound(String)
    case fileNotFound(String)
    case invalidShortcut(String)
    case commandFailed(exitCode: Int32, stderr: String)
    case launchFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case let .actionNotFoundByID(id):
            return "User action \(id.uuidString) was not found."
        case let .actionNotFoundByName(name):
            return "User action '\(name)' was not found."
        case let .actionDisabled(_, name):
            return "User action '\(name)' is disabled."
        case let .applicationNotFound(target):
            return "Application '\(target)' could not be located."
        case let .fileNotFound(path):
            return "File or URL '\(path)' could not be opened."
        case let .invalidShortcut(identifier):
            return "Shortcut action '\(identifier)' is invalid."
        case let .commandFailed(exitCode, stderr):
            return "Command exited with status \(exitCode): \(stderr)"
        case let .launchFailed(reason):
            return "Workspace launch failed: \(reason)"
        }
    }
}

/// Outcome of executing a `UserActionRecord`.
public struct UserActionExecutionResult: Sendable, Equatable {
    public let actionID: UUID
    public let actionName: String
    public let kind: UserActionKindRecord
    public let processResult: ProcessExecutionResult?
    public let dispatchedShortcut: ShortcutAction?
    public let completedAt: Date

    public init(
        actionID: UUID,
        actionName: String,
        kind: UserActionKindRecord,
        processResult: ProcessExecutionResult? = nil,
        dispatchedShortcut: ShortcutAction? = nil,
        completedAt: Date = Date()
    ) {
        self.actionID = actionID
        self.actionName = actionName
        self.kind = kind
        self.processResult = processResult
        self.dispatchedShortcut = dispatchedShortcut
        self.completedAt = completedAt
    }
}

/// Live `NSWorkspace`-backed launcher for `.openApplication` and `.openFile` actions.
public struct LiveWorkspaceActionLauncher: WorkspaceActionLaunching, Sendable {
    public init() {}

    public func openApplication(target: String, arguments: [String]) async throws {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw UserActionExecutionError.applicationNotFound(target)
        }

        let appURL: URL?
        if trimmed.hasPrefix("file://"), let parsed = URL(string: trimmed) {
            appURL = parsed
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.hasSuffix(".app") {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            appURL = FileManager.default.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        } else {
            appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed)
                ?? Self.findApplicationByName(trimmed)
        }

        guard let resolvedURL = appURL else {
            throw UserActionExecutionError.applicationNotFound(trimmed)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = true

        do {
            _ = try await NSWorkspace.shared.openApplication(at: resolvedURL, configuration: configuration)
        } catch {
            throw UserActionExecutionError.launchFailed(reason: error.localizedDescription)
        }
    }

    public func openFile(target: String) async throws {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw UserActionExecutionError.fileNotFound(target)
        }

        let urlToOpen: URL
        if let parsed = URL(string: trimmed),
           let scheme = parsed.scheme?.lowercased(),
           !scheme.isEmpty,
           scheme != "file" {
            urlToOpen = parsed
        } else if trimmed.hasPrefix("file://"), let parsed = URL(string: trimmed) {
            guard FileManager.default.fileExists(atPath: parsed.path) else {
                throw UserActionExecutionError.fileNotFound(parsed.path)
            }
            urlToOpen = parsed
        } else {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else {
                throw UserActionExecutionError.fileNotFound(expanded)
            }
            urlToOpen = URL(fileURLWithPath: expanded)
        }

        let opened = await MainActor.run {
            NSWorkspace.shared.open(urlToOpen)
        }
        guard opened else {
            throw UserActionExecutionError.launchFailed(reason: "NSWorkspace refused to open '\(urlToOpen.absoluteString)'.")
        }
    }

    private static func findApplicationByName(_ name: String) -> URL? {
        let normalized = name.hasSuffix(".app") ? name : "\(name).app"
        let searchRoots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSString(string: "~/Applications").expandingTildeInPath
        ]
        for root in searchRoots {
            let candidate = URL(fileURLWithPath: root).appendingPathComponent(normalized, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

/// Executes all four `UserActionKindRecord` types (`.openApplication`, `.openFile`, `.command`, `.shortcut`)
/// with supervised subprocess handling and shortcut dispatch integration.
public final class UserActionRunner: @unchecked Sendable {
    public let library: UserActionLibrary
    public let workspaceLauncher: any WorkspaceActionLaunching
    public let processSupervisor: any UserActionProcessSupervising
    public let actionDispatcher: any ActionDispatching
    private let now: @Sendable () -> Date

    public init(
        library: UserActionLibrary,
        workspaceLauncher: any WorkspaceActionLaunching = LiveWorkspaceActionLauncher(),
        processSupervisor: any UserActionProcessSupervising = UserActionProcessSupervisor(),
        actionDispatcher: any ActionDispatching,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.workspaceLauncher = workspaceLauncher
        self.processSupervisor = processSupervisor
        self.actionDispatcher = actionDispatcher
        self.now = now
    }

    @discardableResult
    public func run(id: UUID) async throws -> UserActionExecutionResult {
        guard let action = library.action(id: id) else {
            throw UserActionExecutionError.actionNotFoundByID(id)
        }
        return try await run(action)
    }

    @discardableResult
    public func run(named name: String) async throws -> UserActionExecutionResult {
        guard let action = library.action(named: name) else {
            throw UserActionExecutionError.actionNotFoundByName(name)
        }
        return try await run(action)
    }

    @discardableResult
    public func run(_ action: UserActionRecord) async throws -> UserActionExecutionResult {
        guard action.isEnabled else {
            throw UserActionExecutionError.actionDisabled(id: action.id, name: action.name)
        }

        switch action.kind {
        case .openApplication:
            try await workspaceLauncher.openApplication(target: action.target, arguments: action.arguments)
            OpenStageLog.actions.info("Executed openApplication action '\(action.name)'")
            return UserActionExecutionResult(
                actionID: action.id,
                actionName: action.name,
                kind: .openApplication,
                completedAt: now()
            )

        case .openFile:
            try await workspaceLauncher.openFile(target: action.target)
            OpenStageLog.actions.info("Executed openFile action '\(action.name)'")
            return UserActionExecutionResult(
                actionID: action.id,
                actionName: action.name,
                kind: .openFile,
                completedAt: now()
            )

        case .shortcut:
            let rawIdentifier = action.shortcutIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = (rawIdentifier?.isEmpty == false)
                ? rawIdentifier!
                : action.target.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.lowercased().hasPrefix("shortcuts:") {
                let shortcutName = String(candidate.dropFirst("shortcuts:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !shortcutName.isEmpty else {
                    throw UserActionExecutionError.invalidShortcut(candidate)
                }
                return try await runMacOSShortcut(
                    actionID: action.id,
                    actionName: action.name,
                    shortcutName: shortcutName,
                    arguments: action.arguments,
                    timeoutSeconds: action.timeoutSeconds
                )
            }
            guard let shortcutAction = UserActionLibrary.resolveShortcutAction(rawIdentifier: candidate) else {
                throw UserActionExecutionError.invalidShortcut(candidate)
            }
            actionDispatcher.dispatch(shortcutAction)
            OpenStageLog.actions.info("Dispatched shortcut action '\(action.name)' -> \(shortcutAction.rawValue)")
            return UserActionExecutionResult(
                actionID: action.id,
                actionName: action.name,
                kind: .shortcut,
                dispatchedShortcut: shortcutAction,
                completedAt: now()
            )

        case .command:
            let request = makeProcessRequest(from: action)
            let result = try await processSupervisor.runCommand(request)
            if !result.succeeded {
                throw UserActionExecutionError.commandFailed(exitCode: result.exitCode, stderr: result.stderr)
            }
            OpenStageLog.actions.info("Executed command action '\(action.name)' (exit 0)")
            return UserActionExecutionResult(
                actionID: action.id,
                actionName: action.name,
                kind: .command,
                processResult: result,
                completedAt: now()
            )
        }
    }

    /// Executes a macOS `Shortcuts.app` shortcut via `/usr/bin/shortcuts run <name>` under the process supervisor (P2-5).
    public func runMacOSShortcut(
        actionID: UUID = UUID(),
        actionName: String,
        shortcutName: String,
        arguments: [String] = [],
        timeoutSeconds: TimeInterval = 30
    ) async throws -> UserActionExecutionResult {
        let trimmedName = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw UserActionExecutionError.invalidShortcut(shortcutName)
        }
        let timeoutDuration: Duration = .milliseconds(Int64(max(10, timeoutSeconds * 1000)))
        let request = SupervisedProcessRequest(
            executablePath: "/usr/bin/shortcuts",
            arguments: ["run", trimmedName] + arguments,
            timeout: timeoutDuration
        )
        let result = try await processSupervisor.runCommand(request)
        if !result.succeeded {
            throw UserActionExecutionError.commandFailed(exitCode: result.exitCode, stderr: result.stderr)
        }
        OpenStageLog.actions.info("Executed macOS Shortcuts.app shortcut '\(trimmedName)'")
        return UserActionExecutionResult(
            actionID: actionID,
            actionName: actionName,
            kind: .shortcut,
            processResult: result,
            completedAt: now()
        )
    }

    public func cancelAllRunningCommands() {
        processSupervisor.cancelAll()
    }

    public func makeProcessRequest(from action: UserActionRecord) -> SupervisedProcessRequest {
        let trimmedTarget = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedTarget = trimmedTarget.hasPrefix("~/")
            ? NSString(string: trimmedTarget).expandingTildeInPath
            : trimmedTarget

        let resolvedWorkingDir = action.workingDirectory.map {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasPrefix("~/") ? NSString(string: trimmed).expandingTildeInPath : trimmed
        }

        let executablePath: String
        let arguments: [String]
        var isDirectory: ObjCBool = false
        let isExistingExecutable = expandedTarget.hasPrefix("/")
            && FileManager.default.fileExists(atPath: expandedTarget, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: expandedTarget)
        if isExistingExecutable || (expandedTarget.hasPrefix("/") && !expandedTarget.contains(" ")) {
            executablePath = expandedTarget
            arguments = action.arguments
        } else {
            executablePath = "/bin/zsh"
            if action.arguments.isEmpty {
                arguments = ["-c", trimmedTarget]
            } else {
                arguments = ["-c", trimmedTarget, "--"] + action.arguments
            }
        }

        let timeoutDuration: Duration = .milliseconds(Int64(max(10, action.timeoutSeconds * 1000)))
        return SupervisedProcessRequest(
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: resolvedWorkingDir,
            timeout: timeoutDuration
        )
    }
}
