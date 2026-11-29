import OpenStageSystem
import Darwin
import Foundation
import os

/// Request describing a supervised subprocess execution.
public struct SupervisedProcessRequest: Sendable, Equatable {
    public let executionID: UUID
    public let executablePath: String
    public let arguments: [String]
    public let workingDirectory: String?
    public let environment: [String: String]?
    public let timeout: Duration
    public let maxOutputBytes: Int
    public let terminationGracePeriod: Duration

    public init(
        executionID: UUID = UUID(),
        executablePath: String,
        arguments: [String] = [],
        workingDirectory: String? = nil,
        environment: [String: String]? = nil,
        timeout: Duration = .seconds(30),
        maxOutputBytes: Int = 65_536,
        terminationGracePeriod: Duration = .milliseconds(250)
    ) {
        self.executionID = executionID
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.timeout = timeout
        self.maxOutputBytes = max(256, maxOutputBytes)
        self.terminationGracePeriod = max(.milliseconds(20), terminationGracePeriod)
    }
}

/// Captured bounded result from a supervised subprocess run.
public struct ProcessExecutionResult: Sendable, Equatable {
    public let executionID: UUID
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let duration: Duration

    public var succeeded: Bool {
        exitCode == 0
    }

    public init(
        executionID: UUID,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        stdoutTruncated: Bool,
        stderrTruncated: Bool,
        duration: Duration
    ) {
        self.executionID = executionID
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
        self.duration = duration
    }
}

/// Errors produced by `UserActionProcessSupervisor`.
public enum UserActionProcessError: Error, Sendable, Equatable, LocalizedError {
    case invalidExecutable(String)
    case invalidWorkingDirectory(String)
    case concurrencyLimitExceeded(limit: Int)
    case spawnFailed(reason: String)
    case timedOut(partialResult: ProcessExecutionResult)
    case cancelled(partialResult: ProcessExecutionResult)

    public var errorDescription: String? {
        switch self {
        case let .invalidExecutable(path):
            return "Executable '\(path)' does not exist or is not executable."
        case let .invalidWorkingDirectory(path):
            return "Working directory '\(path)' does not exist or is not a directory."
        case let .concurrencyLimitExceeded(limit):
            return "Process supervisor concurrency limit (\(limit)) exceeded."
        case let .spawnFailed(reason):
            return "Failed to spawn user action process: \(reason)"
        case let .timedOut(partial):
            return "User action process timed out (exit \(partial.exitCode))."
        case let .cancelled(partial):
            return "User action process was cancelled (exit \(partial.exitCode))."
        }
    }
}

/// Protocol abstracting supervised subprocess execution for headless tests.
public protocol UserActionProcessSupervising: Sendable {
    var activeExecutionCount: Int { get }
    func runCommand(_ request: SupervisedProcessRequest) async throws -> ProcessExecutionResult
    func cancel(executionID: UUID)
    func cancelAll()
}

/// Supervises external command processes with process-group isolation (`POSIX_SPAWN_SETPGROUP`),
/// non-blocking bounded pipe capture (>64KB safe without pipe deadlock), timeout `SIGTERM -> SIGKILL`
/// escalation, Swift `Task` cancellation cleanup, concurrency cap, and `deinit` cleanup.
public final class UserActionProcessSupervisor: UserActionProcessSupervising, @unchecked Sendable {
    private enum TerminationCause: Sendable {
        case normal
        case timedOut
        case cancelled
    }

    private final class PipeCaptureBox: Sendable {
        private struct BoxState: Sendable {
            var buffer = Data()
            var truncated = false
            let maxBytes: Int
            var eofReached = false
            var source: DispatchSourceRead?
        }

        private let lock: OSAllocatedUnfairLock<BoxState>

        init(maxBytes: Int) {
            self.lock = OSAllocatedUnfairLock(initialState: BoxState(maxBytes: maxBytes))
        }

        func attach(source: DispatchSourceRead) {
            lock.withLock { state in
                state.source = source
            }
        }

        func append(_ chunk: ArraySlice<UInt8>) {
            lock.withLock { state in
                guard !chunk.isEmpty, !state.eofReached else { return }
                let remaining = state.maxBytes - state.buffer.count
                if remaining > 0 {
                    let toCopy = min(remaining, chunk.count)
                    state.buffer.append(contentsOf: chunk.prefix(toCopy))
                    if toCopy < chunk.count {
                        state.truncated = true
                    }
                } else {
                    state.truncated = true
                }
            }
        }

        func markEOF() -> DispatchSourceRead? {
            lock.withLock { state in
                state.eofReached = true
                let s = state.source
                state.source = nil
                return s
            }
        }

        func takeSourceForCancellation() -> DispatchSourceRead? {
            lock.withLock { state in
                state.eofReached = true
                let s = state.source
                state.source = nil
                return s
            }
        }

        var isEOF: Bool {
            lock.withLock { $0.eofReached }
        }

        func snapshot() -> (text: String, truncated: Bool) {
            lock.withLock { state in
                (String(decoding: state.buffer, as: UTF8.self), state.truncated)
            }
        }
    }

    private final class ExecutionHandle: @unchecked Sendable {
        private struct State: Sendable {
            var pid: pid_t = 0
            var processExited = false
            var exitCode: Int32 = -1
            var terminationCause: TerminationCause = .normal
            var didRequestTermination = false
            var continuationResumed = false
            var continuation: CheckedContinuation<ProcessExecutionResult, Error>?
            var processSource: DispatchSourceProcess?
            var killTimer: DispatchSourceTimer?
            var drainTimer: DispatchSourceTimer?
            var reapTimer: DispatchSourceTimer?
            var timeoutTask: Task<Void, Never>?
        }

        let executionID: UUID
        let startInstant: ContinuousClock.Instant
        let gracePeriod: Duration
        let ioQueue: DispatchQueue
        let stdoutBox: PipeCaptureBox
        let stderrBox: PipeCaptureBox
        let onFinish: @Sendable (UUID) -> Void
        private let lock = OSAllocatedUnfairLock(initialState: State())
        private let reapLock = OSAllocatedUnfairLock<Bool>(initialState: false)

        init(
            executionID: UUID,
            startInstant: ContinuousClock.Instant,
            gracePeriod: Duration,
            maxOutputBytes: Int,
            ioQueue: DispatchQueue,
            onFinish: @escaping @Sendable (UUID) -> Void
        ) {
            self.executionID = executionID
            self.startInstant = startInstant
            self.gracePeriod = gracePeriod
            self.ioQueue = ioQueue
            self.stdoutBox = PipeCaptureBox(maxBytes: maxOutputBytes)
            self.stderrBox = PipeCaptureBox(maxBytes: maxOutputBytes)
            self.onFinish = onFinish
        }

        func start(
            pid: pid_t,
            continuation: CheckedContinuation<ProcessExecutionResult, Error>,
            timeoutTask: Task<Void, Never>,
            processSource: DispatchSourceProcess
        ) {
            let earlyCause = lock.withLock { state -> TerminationCause? in
                state.pid = pid
                state.continuation = continuation
                state.timeoutTask = timeoutTask
                state.processSource = processSource
                return state.terminationCause != .normal ? state.terminationCause : nil
            }
            if let earlyCause {
                requestTermination(cause: earlyCause)
            }
        }

        func reapProcessIfNeeded(pid: pid_t, treatECHILDAsExit: Bool) {
            let exitCode: Int32? = reapLock.withLock { alreadyReaped in
                guard !alreadyReaped else { return nil }
                var status: Int32 = 0
                var waited: pid_t
                repeat {
                    waited = Darwin.waitpid(pid, &status, WNOHANG)
                } while waited == -1 && errno == EINTR

                if waited == pid {
                    alreadyReaped = true
                    return UserActionProcessSupervisor.decodeWaitStatus(status)
                }
                if waited == -1 && errno == ECHILD && treatECHILDAsExit {
                    alreadyReaped = true
                    return -1
                }
                return nil
            }
            if let exitCode {
                handleProcessExit(exitCode: exitCode)
            }
        }

        func requestTermination(cause: TerminationCause) {
            let pidToSignal: pid_t? = lock.withLock { state in
                if state.processExited || state.continuationResumed {
                    return nil
                }
                if state.terminationCause == .normal {
                    state.terminationCause = cause
                } else if cause == .cancelled {
                    state.terminationCause = .cancelled
                }
                guard state.pid > 0 else {
                    return nil
                }
                if state.didRequestTermination {
                    return nil
                }
                state.didRequestTermination = true
                return state.pid
            }

            guard let pid = pidToSignal else { return }
            Self.sendSignal(SIGTERM, toProcessOrGroup: pid)
            reapProcessIfNeeded(pid: pid, treatECHILDAsExit: false)
            ensureFallbackReapTimer(pid: pid)

            let graceNs = Self.nanoseconds(for: gracePeriod)
            lock.withLock { state in
                guard !state.processExited, !state.continuationResumed, state.killTimer == nil else {
                    return
                }
                let timer = DispatchSource.makeTimerSource(queue: ioQueue)
                timer.schedule(deadline: .now() + .nanoseconds(graceNs))
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    let killPID = self.lock.withLock { state -> pid_t? in
                        state.killTimer = nil
                        guard !state.processExited, state.pid > 0 else { return nil }
                        return state.pid
                    }
                    if let killPID {
                        Self.sendSignal(SIGKILL, toProcessOrGroup: killPID)
                        self.reapProcessIfNeeded(pid: killPID, treatECHILDAsExit: false)
                        self.ensureFallbackReapTimer(pid: killPID)
                    }
                }
                state.killTimer = timer
                timer.resume()
            }
        }

        private func ensureFallbackReapTimer(pid: pid_t) {
            lock.withLock { state in
                guard pid > 0, !state.processExited, !state.continuationResumed, state.reapTimer == nil else {
                    return
                }
                let timer = DispatchSource.makeTimerSource(queue: ioQueue)
                timer.schedule(
                    deadline: .now() + .milliseconds(10),
                    repeating: .milliseconds(20),
                    leeway: .milliseconds(5)
                )
                timer.setEventHandler { [weak self] in
                    self?.reapProcessIfNeeded(pid: pid, treatECHILDAsExit: false)
                }
                state.reapTimer = timer
                timer.resume()
            }
        }

        func handleProcessExit(exitCode: Int32) {
            let (procSource, killTimer, reapTimer) = lock.withLock { state -> (DispatchSourceProcess?, DispatchSourceTimer?, DispatchSourceTimer?) in
                guard !state.processExited else {
                    return (nil, nil, nil)
                }
                state.processExited = true
                state.exitCode = exitCode
                let ps = state.processSource
                state.processSource = nil
                let kt = state.killTimer
                state.killTimer = nil
                let rt = state.reapTimer
                state.reapTimer = nil

                let bothEOF = stdoutBox.isEOF && stderrBox.isEOF
                if !bothEOF && state.drainTimer == nil && !state.continuationResumed {
                    let drain = DispatchSource.makeTimerSource(queue: ioQueue)
                    drain.schedule(deadline: .now() + .milliseconds(150))
                    drain.setEventHandler { [weak self] in
                        guard let self else { return }
                        let sources = self.lock.withLock { state -> [DispatchSourceRead] in
                            state.drainTimer = nil
                            var list: [DispatchSourceRead] = []
                            if let s = self.stdoutBox.takeSourceForCancellation() { list.append(s) }
                            if let s = self.stderrBox.takeSourceForCancellation() { list.append(s) }
                            return list
                        }
                        for source in sources {
                            source.cancel()
                        }
                        self.tryCompleteIfReady()
                    }
                    state.drainTimer = drain
                    drain.resume()
                }
                return (ps, kt, rt)
            }
            procSource?.cancel()
            killTimer?.cancel()
            reapTimer?.cancel()
            tryCompleteIfReady()
        }

        func handlePipeEOF(isStdout: Bool) {
            let (sourceToCancel, pidToReap) = lock.withLock { state -> (DispatchSourceRead?, pid_t?) in
                let source = isStdout ? stdoutBox.markEOF() : stderrBox.markEOF()
                let bothEOF = stdoutBox.isEOF && stderrBox.isEOF
                let pid: pid_t? = (bothEOF && !state.processExited && state.pid > 0) ? state.pid : nil
                return (source, pid)
            }
            sourceToCancel?.cancel()
            if let pidToReap {
                reapProcessIfNeeded(pid: pidToReap, treatECHILDAsExit: false)
                ensureFallbackReapTimer(pid: pidToReap)
            }
            tryCompleteIfReady()
        }

        func failBeforeStart(error: Error) {
            let tuple = lock.withLock { state -> (CheckedContinuation<ProcessExecutionResult, Error>?, Task<Void, Never>?, DispatchSourceProcess?, DispatchSourceTimer?, DispatchSourceTimer?, DispatchSourceTimer?) in
                state.continuationResumed = true
                let cont = state.continuation
                state.continuation = nil
                let tt = state.timeoutTask
                state.timeoutTask = nil
                let ps = state.processSource
                state.processSource = nil
                let kt = state.killTimer
                state.killTimer = nil
                let dt = state.drainTimer
                state.drainTimer = nil
                let rt = state.reapTimer
                state.reapTimer = nil
                return (cont, tt, ps, kt, dt, rt)
            }
            tuple.1?.cancel()
            tuple.2?.cancel()
            tuple.3?.cancel()
            tuple.4?.cancel()
            tuple.5?.cancel()
            onFinish(executionID)
            tuple.0?.resume(throwing: error)
        }

        func tryCompleteIfReady() {
            let ready = lock.withLock { state -> (
                continuation: CheckedContinuation<ProcessExecutionResult, Error>,
                exitCode: Int32,
                cause: TerminationCause,
                timeoutTask: Task<Void, Never>?,
                killTimer: DispatchSourceTimer?,
                drainTimer: DispatchSourceTimer?,
                reapTimer: DispatchSourceTimer?,
                stdoutSnap: (text: String, truncated: Bool),
                stderrSnap: (text: String, truncated: Bool)
            )? in
                guard state.processExited,
                      stdoutBox.isEOF,
                      stderrBox.isEOF,
                      !state.continuationResumed,
                      let cont = state.continuation else {
                    return nil
                }
                state.continuationResumed = true
                state.continuation = nil
                let tt = state.timeoutTask
                state.timeoutTask = nil
                let kt = state.killTimer
                state.killTimer = nil
                let dt = state.drainTimer
                state.drainTimer = nil
                let rt = state.reapTimer
                state.reapTimer = nil
                return (
                    cont,
                    state.exitCode,
                    state.terminationCause,
                    tt,
                    kt,
                    dt,
                    rt,
                    stdoutBox.snapshot(),
                    stderrBox.snapshot()
                )
            }

            guard let ready else { return }
            ready.timeoutTask?.cancel()
            ready.killTimer?.cancel()
            ready.drainTimer?.cancel()
            ready.reapTimer?.cancel()
            onFinish(executionID)

            let elapsed = ContinuousClock.now - startInstant
            let result = ProcessExecutionResult(
                executionID: executionID,
                exitCode: ready.exitCode,
                stdout: ready.stdoutSnap.text,
                stderr: ready.stderrSnap.text,
                stdoutTruncated: ready.stdoutSnap.truncated,
                stderrTruncated: ready.stderrSnap.truncated,
                duration: elapsed
            )

            switch ready.cause {
            case .normal:
                ready.continuation.resume(returning: result)
            case .timedOut:
                ready.continuation.resume(throwing: UserActionProcessError.timedOut(partialResult: result))
            case .cancelled:
                ready.continuation.resume(throwing: UserActionProcessError.cancelled(partialResult: result))
            }
        }

        private static func sendSignal(_ signal: Int32, toProcessOrGroup pid: pid_t) {
            let pgid = Darwin.getpgid(pid)
            if pgid == pid && pid > 0 {
                _ = Darwin.kill(-pid, signal)
            } else if pid > 0 {
                _ = Darwin.kill(pid, signal)
            }
        }

        private static func nanoseconds(for duration: Duration) -> Int {
            let components = duration.components
            let secondsNs = Int64(components.seconds) * 1_000_000_000
            let attoNs = components.attoseconds / 1_000_000_000
            let total = secondsNs + attoNs
            return Int(max(1_000_000, min(total, Int64(Int.max))))
        }
    }

    private struct SupervisorState: Sendable {
        var activeHandles: [UUID: ExecutionHandle] = [:]
    }

    public let maxConcurrentProcesses: Int
    private let ioQueue = DispatchQueue(label: "com.openstage.useraction.process", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = OSAllocatedUnfairLock(initialState: SupervisorState())

    public init(maxConcurrentProcesses: Int = 16) {
        self.maxConcurrentProcesses = max(1, maxConcurrentProcesses)
    }

    deinit {
        cancelAll()
    }

    public var activeExecutionCount: Int {
        stateLock.withLock { $0.activeHandles.count }
    }

    public func cancel(executionID: UUID) {
        let handle = stateLock.withLock { $0.activeHandles[executionID] }
        handle?.requestTermination(cause: .cancelled)
    }

    public func cancelAll() {
        let handles = stateLock.withLock { Array($0.activeHandles.values) }
        for handle in handles {
            handle.requestTermination(cause: .cancelled)
        }
    }

    public func runCommand(_ request: SupervisedProcessRequest) async throws -> ProcessExecutionResult {
        try validateRequest(request)
        if Task.isCancelled {
            throw CancellationError()
        }

        let startInstant = ContinuousClock.now
        let handle = ExecutionHandle(
            executionID: request.executionID,
            startInstant: startInstant,
            gracePeriod: request.terminationGracePeriod,
            maxOutputBytes: request.maxOutputBytes,
            ioQueue: ioQueue,
            onFinish: { [weak self] id in
                _ = self?.stateLock.withLock { $0.activeHandles.removeValue(forKey: id) }
            }
        )

        let reserved = stateLock.withLock { state -> Bool in
            guard state.activeHandles.count < maxConcurrentProcesses else {
                return false
            }
            state.activeHandles[request.executionID] = handle
            return true
        }
        guard reserved else {
            throw UserActionProcessError.concurrencyLimitExceeded(limit: maxConcurrentProcesses)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try spawnAndAttach(request: request, handle: handle, continuation: continuation)
                } catch {
                    handle.failBeforeStart(error: error)
                }
            }
        } onCancel: {
            handle.requestTermination(cause: .cancelled)
        }
    }

    // MARK: - Validation & POSIX Spawn

    private func validateRequest(_ request: SupervisedProcessRequest) throws {
        let expandedExe = NSString(string: request.executablePath).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedExe, isDirectory: &isDir),
              !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: expandedExe) else {
            throw UserActionProcessError.invalidExecutable(request.executablePath)
        }

        if let workingDir = request.workingDirectory {
            let expandedDir = NSString(string: workingDir).expandingTildeInPath
            var dirFlag: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expandedDir, isDirectory: &dirFlag),
                  dirFlag.boolValue else {
                throw UserActionProcessError.invalidWorkingDirectory(workingDir)
            }
        }
    }

    private func spawnAndAttach(
        request: SupervisedProcessRequest,
        handle: ExecutionHandle,
        continuation: CheckedContinuation<ProcessExecutionResult, Error>
    ) throws {
        let executablePath = NSString(string: request.executablePath).expandingTildeInPath
        let workingDirectory = request.workingDirectory.map { NSString(string: $0).expandingTildeInPath }

        var outFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&outFDs) == 0 else {
            throw UserActionProcessError.spawnFailed(reason: "stdout pipe() failed: \(String(cString: strerror(errno)))")
        }
        var errFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&errFDs) == 0 else {
            Darwin.close(outFDs[0])
            Darwin.close(outFDs[1])
            throw UserActionProcessError.spawnFailed(reason: "stderr pipe() failed: \(String(cString: strerror(errno)))")
        }

        let stdoutReadFD = outFDs[0]
        let stdoutWriteFD = outFDs[1]
        let stderrReadFD = errFDs[0]
        let stderrWriteFD = errFDs[1]

        _ = Darwin.fcntl(stdoutReadFD, F_SETFL, O_NONBLOCK)
        _ = Darwin.fcntl(stderrReadFD, F_SETFL, O_NONBLOCK)
        _ = Darwin.fcntl(stdoutReadFD, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(stderrReadFD, F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutWriteFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrWriteFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdoutReadFD)
        posix_spawn_file_actions_addclose(&fileActions, stdoutWriteFD)
        posix_spawn_file_actions_addclose(&fileActions, stderrReadFD)
        posix_spawn_file_actions_addclose(&fileActions, stderrWriteFD)
        if let workingDirectory {
            _ = workingDirectory.withCString { dirPtr in
                posix_spawn_file_actions_addchdir_np(&fileActions, dirPtr)
            }
        }

        var spawnAttr: posix_spawnattr_t?
        posix_spawnattr_init(&spawnAttr)
        defer { posix_spawnattr_destroy(&spawnAttr) }

        let spawnFlags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&spawnAttr, spawnFlags)
        posix_spawnattr_setpgroup(&spawnAttr, 0)

        let argvStrings = [executablePath] + request.arguments
        let cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv {
                if let ptr { free(ptr) }
            }
        }

        var mergedEnv = ProcessInfo.processInfo.environment
        if let customEnv = request.environment {
            for (k, v) in customEnv {
                mergedEnv[k] = v
            }
        }
        let envStrings = mergedEnv.map { "\($0.key)=\($0.value)" }
        let cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cEnvp {
                if let ptr { free(ptr) }
            }
        }

        var childPID: pid_t = 0
        let spawnStatus = posix_spawn(
            &childPID,
            executablePath,
            &fileActions,
            &spawnAttr,
            cArgv,
            cEnvp
        )

        // Parent closes write ends unconditionally after spawn attempt.
        Darwin.close(stdoutWriteFD)
        Darwin.close(stderrWriteFD)

        guard spawnStatus == 0, childPID > 0 else {
            Darwin.close(stdoutReadFD)
            Darwin.close(stderrReadFD)
            let message = String(cString: strerror(spawnStatus))
            throw UserActionProcessError.spawnFailed(reason: "posix_spawn error \(spawnStatus): \(message)")
        }

        let spawnedPID = childPID

        // Attach non-blocking read sources for stdout & stderr.
        let stdoutSource = makePipeReadSource(fd: stdoutReadFD, isStdout: true, handle: handle)
        let stderrSource = makePipeReadSource(fd: stderrReadFD, isStdout: false, handle: handle)
        handle.stdoutBox.attach(source: stdoutSource)
        handle.stderrBox.attach(source: stderrSource)

        // Attach process exit monitor BEFORE resuming pipe sources / timeout.
        let processSource = DispatchSource.makeProcessSource(identifier: spawnedPID, eventMask: .exit, queue: ioQueue)
        processSource.setRegistrationHandler { [weak handle] in
            handle?.reapProcessIfNeeded(pid: spawnedPID, treatECHILDAsExit: false)
        }
        processSource.setEventHandler { [weak handle] in
            handle?.reapProcessIfNeeded(pid: spawnedPID, treatECHILDAsExit: true)
        }

        let timeoutTask = Task.detached(priority: .utility) { [weak handle] in
            do {
                try await Task.sleep(for: request.timeout)
                handle?.requestTermination(cause: .timedOut)
            } catch {
                // Task cancelled on normal exit or parent cancellation.
            }
        }

        handle.start(
            pid: spawnedPID,
            continuation: continuation,
            timeoutTask: timeoutTask,
            processSource: processSource
        )

        stdoutSource.resume()
        stderrSource.resume()
        processSource.resume()

        // Race guard: if the child exited before `processSource.resume()`, check waitpid once immediately.
        ioQueue.async { [weak handle] in
            handle?.reapProcessIfNeeded(pid: spawnedPID, treatECHILDAsExit: false)
        }
    }

    private func makePipeReadSource(
        fd: Int32,
        isStdout: Bool,
        handle: ExecutionHandle
    ) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak handle] in
            guard let handle else { return }
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    let slice = buffer[..<count]
                    if isStdout {
                        handle.stdoutBox.append(slice)
                    } else {
                        handle.stderrBox.append(slice)
                    }
                    continue
                }
                if count == 0 {
                    handle.handlePipeEOF(isStdout: isStdout)
                    return
                }
                if errno == EINTR {
                    continue
                }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                handle.handlePipeEOF(isStdout: isStdout)
                return
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        return source
    }

    private static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let signalBits = status & 0x7f
        if signalBits == 0 {
            return (status >> 8) & 0xff
        }
        if signalBits != 0x7f {
            return 128 + signalBits
        }
        return -1
    }
}
