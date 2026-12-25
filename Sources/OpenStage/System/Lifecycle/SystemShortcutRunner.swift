import Foundation
import OpenStagePersistence

public enum ShortcutRunnerError: Error, Sendable, Equatable, LocalizedError {
    case invalidName(String)
    case commandFailed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case let .invalidName(reason):
            return "Invalid shortcut name: \(reason)"
        case let .commandFailed(message):
            return message
        case .timedOut:
            return "Shortcut execution timed out."
        }
    }
}

public enum ShortcutNameValidator: Sendable {
    public static func validate(_ rawName: String) -> Result<String, ShortcutRunnerError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidName("empty"))
        }
        guard !trimmed.contains("\0") else {
            return .failure(.invalidName("contains NUL character"))
        }
        guard !trimmed.hasPrefix("-") else {
            return .failure(.invalidName("must not start with '-'"))
        }
        return .success(trimmed)
    }
}

public enum ShortcutListParser: Sendable {
    public static func parse(_ stdout: String) -> [String] {
        var seen = Set<String>()
        var results: [String] = []
        for line in stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            results.append(trimmed)
        }
        return results
    }
}

public struct ShortcutCommandOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol SystemShortcutRunning: Sendable {
    func listShortcuts() async -> Result<[String], ShortcutRunnerError>
    func runShortcut(named name: String, timeout: Duration) async -> ShortcutExecutionRecord
}

public struct NoOpSystemShortcutRunner: SystemShortcutRunning {
    public let shortcuts: [String]

    public init(shortcuts: [String] = []) {
        self.shortcuts = shortcuts
    }

    public func listShortcuts() async -> Result<[String], ShortcutRunnerError> {
        .success(shortcuts)
    }

    public func runShortcut(named name: String, timeout: Duration) async -> ShortcutExecutionRecord {
        ShortcutExecutionRecord(
            hookKey: "noop",
            shortcutName: name,
            succeeded: true,
            message: "No-op headless runner",
            executedAt: Date()
        )
    }
}

/// Runs `/usr/bin/shortcuts list` and `/usr/bin/shortcuts run <name>` strictly via discrete
/// argument arrays (never shell interpolation) with bounded timeouts.
public struct CommandBackedSystemShortcutRunner: SystemShortcutRunning, Sendable {
    public typealias CommandExecutor = @Sendable (String, [String], Duration) async -> ShortcutCommandOutput
    public static let shortcutsExecutablePath = "/usr/bin/shortcuts"

    private let executor: CommandExecutor

    public init(executor: @escaping CommandExecutor) {
        self.executor = executor
    }

    public init(
        tupleExecutor: @escaping @Sendable (String, [String], Duration) async -> (Int32, String, String, Bool)
    ) {
        self.executor = { exec, args, timeout in
            let res = await tupleExecutor(exec, args, timeout)
            return ShortcutCommandOutput(exitCode: res.0, stdout: res.1, stderr: res.2, timedOut: res.3)
        }
    }

    public static func liveDefault() -> CommandBackedSystemShortcutRunner {
        CommandBackedSystemShortcutRunner { executable, arguments, timeout in
            await runBoundedProcess(executable: executable, arguments: arguments, timeout: timeout)
        }
    }

    public func listShortcuts() async -> Result<[String], ShortcutRunnerError> {
        let output = await executor(Self.shortcutsExecutablePath, ["list"], .seconds(8))
        if output.timedOut {
            return .failure(.timedOut)
        }
        guard output.exitCode == 0 else {
            let msg = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.commandFailed(msg.isEmpty ? "exit \(output.exitCode)" : msg))
        }
        return .success(ShortcutListParser.parse(output.stdout))
    }

    public func runShortcut(named name: String, timeout: Duration = .seconds(10)) async -> ShortcutExecutionRecord {
        let now = Date()
        let validated: String
        switch ShortcutNameValidator.validate(name) {
        case let .success(clean):
            validated = clean
        case let .failure(error):
            return ShortcutExecutionRecord(
                hookKey: "shortcut",
                shortcutName: name,
                succeeded: false,
                message: error.localizedDescription,
                executedAt: now
            )
        }

        let output = await executor(Self.shortcutsExecutablePath, ["run", validated], timeout)
        if output.timedOut {
            return ShortcutExecutionRecord(
                hookKey: "shortcut",
                shortcutName: validated,
                succeeded: false,
                message: "Shortcut execution timed out.",
                executedAt: now
            )
        }
        if output.exitCode == 0 {
            let stdoutMsg = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return ShortcutExecutionRecord(
                hookKey: "shortcut",
                shortcutName: validated,
                succeeded: true,
                message: stdoutMsg.isEmpty ? "OK" : String(stdoutMsg.prefix(200)),
                executedAt: now
            )
        }
        let stderrMsg = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutExecutionRecord(
            hookKey: "shortcut",
            shortcutName: validated,
            succeeded: false,
            message: stderrMsg.isEmpty ? "exit \(output.exitCode)" : String(stderrMsg.prefix(240)),
            executedAt: now
        )
    }

    private static func runBoundedProcess(
        executable: String,
        arguments: [String],
        timeout: Duration
    ) async -> ShortcutCommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return ShortcutCommandOutput(exitCode: 127, stdout: "", stderr: "Executable missing: \(executable)", timedOut: false)
        }

        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let box = ResumeOnceBox()
            let outBox = PipeDataBox()
            let errBox = PipeDataBox()
            let drainGroup = DispatchGroup()
            let timeoutSeconds = max(0.5, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                if process.isRunning {
                    process.terminate()
                }
                if box.claim() {
                    continuation.resume(returning: ShortcutCommandOutput(exitCode: 124, stdout: "", stderr: "timed out", timedOut: true))
                }
            }

            process.terminationHandler = { finished in
                timer.cancel()
                drainGroup.wait()
                guard box.claim() else { return }
                continuation.resume(
                    returning: ShortcutCommandOutput(
                        exitCode: finished.terminationStatus,
                        stdout: String(data: outBox.data(), encoding: .utf8) ?? "",
                        stderr: String(data: errBox.data(), encoding: .utf8) ?? "",
                        timedOut: false
                    )
                )
            }

            do {
                try process.run()
                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    drainGroup.leave()
                }
                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    drainGroup.leave()
                }
                timer.resume()
            } catch {
                timer.cancel()
                if box.claim() {
                    continuation.resume(returning: ShortcutCommandOutput(exitCode: 126, stdout: "", stderr: error.localizedDescription, timedOut: false))
                }
            }
        }
    }
}

private final class PipeDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    func set(_ value: Data) {
        lock.lock()
        storage = value
        lock.unlock()
    }
    func data() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class ResumeOnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}
