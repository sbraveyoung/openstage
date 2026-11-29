import Darwin
import Foundation
import os

struct E2EProcessResult: Sendable {
    let terminationStatus: Int32
    let terminationReason: Process.TerminationReason
    let stdout: String
    let stderr: String
}

enum E2EProcessError: Error, CustomStringConvertible {
    case processTimedOut(command: String, detail: String)
    case terminationTimedOut(command: String, pid: Int32, detail: String)

    var description: String {
        switch self {
        case let .processTimedOut(command, detail):
            return "Subprocess timed out: \(command)\(detail.isEmpty ? "" : " (\(detail))")"
        case let .terminationTimedOut(command, pid, detail):
            return "Subprocess pid=\(pid) ignored/stalled on SIGTERM: \(command)\(detail.isEmpty ? "" : " (\(detail))")"
        }
    }
}

/// Hardened `Foundation.Process` runner and managed child wrapper for E2E tests.
///
/// Key invariants:
/// - Always sets `standardInput = FileHandle.nullDevice` so children never inherit runner stdin.
/// - Captures `stdout` / `stderr` via temporary files (closing parent write handles immediately
///   after `process.run()`) instead of `Pipe()`, eliminating >64KB pipe deadlocks and grandchild FD hangs.
/// - Never calls unbounded synchronous `Process.waitUntilExit()`, which can stall inside
///   `swiftpm-testing-helper` cooperative tasks / RunLoop switching.
/// - Uses `terminationHandler` + lock-protected bounded waiting (`DispatchSemaphore` for sync,
///   `CheckedContinuation` + `DispatchWorkItem` timer for async) and only escalates to `SIGKILL`
///   after recording an explicit `SIGTERM` timeout failure.
enum E2EProcessRunner {

    static func runSync(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeoutSeconds: Double = 45.0
    ) throws -> E2EProcessResult {
        let capture = try CaptureFiles.create(prefix: "os-proc")
        defer { capture.cleanup() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = mergedEnvironment(with: environment)
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture.stdoutWriteHandle
        process.standardError = capture.stderrWriteHandle

        struct ExitBox: Sendable {
            var reason: Process.TerminationReason = .exit
            var status: Int32 = -1
            var didExit = false
        }

        let exitLock = OSAllocatedUnfairLock(initialState: ExitBox())
        let semaphore = DispatchSemaphore(value: 0)

        process.terminationHandler = { terminated in
            exitLock.withLock { box in
                box.reason = terminated.terminationReason
                box.status = terminated.terminationStatus
                box.didExit = true
            }
            semaphore.signal()
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            capture.closeWriteHandles()
            throw error
        }
        capture.closeWriteHandles()

        let commandLabel = "\(executable) \(arguments.joined(separator: " "))"
        let waitResult = semaphore.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            let pid = process.processIdentifier
            if process.isRunning {
                process.terminate()
            }
            if semaphore.wait(timeout: .now() + 2.0) == .timedOut {
                if pid > 0 && (process.isRunning || Darwin.kill(pid, 0) == 0) {
                    _ = Darwin.kill(pid, SIGKILL)
                }
                _ = semaphore.wait(timeout: .now() + 2.0)
            }
            let output = capture.readOutput()
            throw E2EProcessError.processTimedOut(
                command: commandLabel,
                detail: "after \(timeoutSeconds)s; stdout=\(output.stdout.prefix(400)); stderr=\(output.stderr.prefix(400))"
            )
        }

        let box = exitLock.withLock { $0 }
        let output = capture.readOutput()
        return E2EProcessResult(
            terminationStatus: box.status,
            terminationReason: box.reason,
            stdout: output.stdout,
            stderr: output.stderr
        )
    }

    static func mergedEnvironment(with overrides: [String: String]) -> [String: String] {
        var merged = ProcessInfo.processInfo.environment
        for (key, value) in overrides {
            merged[key] = value
        }
        return merged
    }

    static func isSIGTERMBlockedInCurrentThread() -> Bool {
        var currentMask = sigset_t()
        sigemptyset(&currentMask)
        if pthread_sigmask(SIG_SETMASK, nil, &currentMask) == 0 {
            return sigismember(&currentMask, SIGTERM) == 1
        }
        return false
    }

    fileprivate struct CaptureFiles {
        let directory: URL
        let stdoutURL: URL
        let stderrURL: URL
        let stdoutWriteHandle: FileHandle
        let stderrWriteHandle: FileHandle

        static func create(prefix: String) throws -> CaptureFiles {
            let shortID = String(UUID().uuidString.prefix(8)).lowercased()
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(prefix)-\(shortID)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let stdoutURL = dir.appendingPathComponent("stdout.log", isDirectory: false)
            let stderrURL = dir.appendingPathComponent("stderr.log", isDirectory: false)
            FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
            FileManager.default.createFile(atPath: stderrURL.path, contents: nil)

            let stdoutWriteHandle = try FileHandle(forWritingTo: stdoutURL)
            let stderrWriteHandle = try FileHandle(forWritingTo: stderrURL)
            return CaptureFiles(
                directory: dir,
                stdoutURL: stdoutURL,
                stderrURL: stderrURL,
                stdoutWriteHandle: stdoutWriteHandle,
                stderrWriteHandle: stderrWriteHandle
            )
        }

        func closeWriteHandles() {
            try? stdoutWriteHandle.close()
            try? stderrWriteHandle.close()
        }

        func readOutput() -> (stdout: String, stderr: String) {
            let outData = (try? Data(contentsOf: stdoutURL)) ?? Data()
            let errData = (try? Data(contentsOf: stderrURL)) ?? Data()
            return (
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self)
            )
        }

        func cleanup() {
            closeWriteHandles()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// Long-lived managed subprocess for async E2E smoke & `--watchdog` tests.
///
/// Tracks termination asynchronously via `terminationHandler` + `CheckedContinuation`,
/// never blocks cooperative threads with `Process.waitUntilExit()`, and records exact
/// exit reason/status or `SIGTERM` timeout diagnostics before cleanup `SIGKILL`.
final class E2EManagedProcess: @unchecked Sendable {
    struct ExitOutcome: Sendable, Equatable {
        let terminationStatus: Int32
        let terminationReason: Process.TerminationReason

        var exitedZero: Bool {
            terminationReason == .exit && terminationStatus == 0
        }

        var exitedCleanlyOnSIGTERM: Bool {
            exitedZero || (terminationReason == .uncaughtSignal && terminationStatus == SIGTERM)
        }
    }

    private struct WorkItemBox: @unchecked Sendable {
        let item: DispatchWorkItem
    }

    private struct State: Sendable {
        var outcome: ExitOutcome?
        var continuation: CheckedContinuation<ExitOutcome?, Never>?
        var timeoutItem: WorkItemBox?
        var waiterToken: UUID?
    }

    let process: Process
    let commandLabel: String
    private let capture: E2EProcessRunner.CaptureFiles?
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private var didStart = false

    init(
        executableURL: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        captureOutput: Bool = true
    ) throws {
        let capture = captureOutput ? try E2EProcessRunner.CaptureFiles.create(prefix: "os-managed") : nil
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        if let environment {
            process.environment = E2EProcessRunner.mergedEnvironment(with: environment)
        }
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture?.stdoutWriteHandle ?? FileHandle.nullDevice
        process.standardError = capture?.stderrWriteHandle ?? FileHandle.nullDevice

        self.process = process
        self.commandLabel = "\(executableURL.path) \(arguments.joined(separator: " "))"
        self.capture = capture

        process.terminationHandler = { [weak self] terminated in
            self?.recordExit(
                ExitOutcome(
                    terminationStatus: terminated.terminationStatus,
                    terminationReason: terminated.terminationReason
                )
            )
        }
    }

    deinit {
        cleanup()
    }

    var pid: Int32 {
        process.processIdentifier
    }

    var isRunning: Bool {
        if lock.withLock({ $0.outcome != nil }) {
            return false
        }
        return process.isRunning
    }

    var exitOutcome: ExitOutcome? {
        lock.withLock { $0.outcome }
    }

    func launch() throws {
        do {
            try process.run()
            didStart = true
        } catch {
            process.terminationHandler = nil
            capture?.closeWriteHandles()
            throw error
        }
        capture?.closeWriteHandles()
    }

    func waitForExit(timeoutSeconds: Double) async -> ExitOutcome? {
        if let existing = lock.withLock({ $0.outcome }) {
            return existing
        }

        let token = UUID()
        return await withCheckedContinuation { continuation in
            let timeoutItem = DispatchWorkItem { [weak self] in
                self?.resolveTimeout(for: token)
            }
            let timeoutBox = WorkItemBox(item: timeoutItem)

            let immediateOutcome = lock.withLock { state -> ExitOutcome? in
                if let existing = state.outcome {
                    return existing
                }
                state.waiterToken = token
                state.continuation = continuation
                state.timeoutItem = timeoutBox
                return nil
            }

            if let immediateOutcome {
                continuation.resume(returning: immediateOutcome)
                return
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + timeoutSeconds,
                execute: timeoutBox.item
            )
        }
    }

    /// Sends `SIGTERM` and awaits clean termination up to `timeoutSeconds`.
    /// Never masks a `SIGTERM` hang with `SIGKILL`: throws `E2EProcessError.terminationTimedOut`
    /// after escalating to `SIGKILL` solely to prevent orphan process leaks.
    func terminateAndAwaitExit(timeoutSeconds: Double = 5.0) async throws -> ExitOutcome {
        if let existing = lock.withLock({ $0.outcome }) {
            return existing
        }

        let targetPID = process.processIdentifier
        let sigtermMasked = E2EProcessRunner.isSIGTERMBlockedInCurrentThread()

        if process.isRunning {
            process.terminate()
        }

        if let outcome = await waitForExit(timeoutSeconds: timeoutSeconds) {
            return outcome
        }

        // SIGTERM timed out: gather diagnostics before sending cleanup SIGKILL so the real failure is never masked.
        let stillRunningProp = process.isRunning
        let killProbeResult = targetPID > 0 ? Darwin.kill(targetPID, 0) : -1
        let killProbeErrno = Darwin.errno
        let output = readCapturedOutput()

        if targetPID > 0 && (stillRunningProp || killProbeResult == 0) {
            _ = Darwin.kill(targetPID, SIGKILL)
            _ = await waitForExit(timeoutSeconds: 2.0)
        }

        throw E2EProcessError.terminationTimedOut(
            command: commandLabel,
            pid: targetPID,
            detail: "timeout=\(timeoutSeconds)s, isRunning=\(stillRunningProp), kill0=\(killProbeResult)(errno=\(killProbeErrno)), sigtermMaskedInRunner=\(sigtermMasked), stdout='\(output.stdout.prefix(300))', stderr='\(output.stderr.prefix(300))'"
        )
    }

    /// Best-effort synchronous cleanup for `defer` blocks (e.g. if test exits early due to assertion failure).
    func terminateIfRunningForCleanup(timeoutSeconds: Double = 2.0) {
        guard didStart else {
            cleanup()
            return
        }
        if lock.withLock({ $0.outcome == nil }) && process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while lock.withLock({ $0.outcome == nil }) && process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            let pid = process.processIdentifier
            if lock.withLock({ $0.outcome == nil }) && pid > 0 && (process.isRunning || Darwin.kill(pid, 0) == 0) {
                _ = Darwin.kill(pid, SIGKILL)
                let killDeadline = Date().addingTimeInterval(1.0)
                while lock.withLock({ $0.outcome == nil }) && process.isRunning && Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
        }
        cleanup()
    }

    func readCapturedOutput() -> (stdout: String, stderr: String) {
        capture?.readOutput() ?? ("", "")
    }

    func cleanup() {
        capture?.cleanup()
    }

    private func recordExit(_ outcome: ExitOutcome) {
        let resolution = lock.withLock { state -> (CheckedContinuation<ExitOutcome?, Never>?, WorkItemBox?) in
            state.outcome = outcome
            let item = state.timeoutItem
            state.timeoutItem = nil
            state.waiterToken = nil
            let cont = state.continuation
            state.continuation = nil
            return (cont, item)
        }
        resolution.1?.item.cancel()
        resolution.0?.resume(returning: outcome)
    }

    private func resolveTimeout(for token: UUID) {
        let resolution = lock.withLock { state -> (CheckedContinuation<ExitOutcome?, Never>?, ExitOutcome?) in
            guard state.waiterToken == token else {
                return (nil, nil)
            }
            state.timeoutItem = nil
            state.waiterToken = nil
            let cont = state.continuation
            state.continuation = nil
            return (cont, state.outcome)
        }
        resolution.0?.resume(returning: resolution.1)
    }
}
