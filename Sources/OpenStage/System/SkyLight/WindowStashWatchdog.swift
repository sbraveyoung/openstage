import Darwin
import Foundation
import os

public enum WatchdogSpawnError: Error, Sendable, Equatable, LocalizedError {
    case missingExecutablePath
    case spawnFailed(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .missingExecutablePath:
            return "Unable to resolve current executable path for WindowStashWatchdog."
        case let .spawnFailed(code):
            return "posix_spawn failed for WindowStashWatchdog (errno \(code): \(String(cString: strerror(code))))."
        }
    }
}

/// Abstraction over spawning and monitoring the `--watchdog` rescue child process.
public protocol WatchdogProcessSpawning: Sendable {
    func spawnWatchdog(executablePath: String, arguments: [String]) throws -> Int32
    func isProcessAlive(pid: Int32) -> Bool
    func terminateProcess(pid: Int32)
}

/// `posix_spawn` implementation setting `POSIX_SPAWN_CLOEXEC_DEFAULT` so unintended file descriptors
/// (including `O_CLOEXEC` `flock` descriptors) are never inherited by the watchdog child.
public struct POSIXWatchdogSpawner: WatchdogProcessSpawning {
    public init() {}

    public func spawnWatchdog(executablePath: String, arguments: [String]) throws -> Int32 {
        guard !executablePath.isEmpty else {
            throw WatchdogSpawnError.missingExecutablePath
        }

        var attr: posix_spawnattr_t?
        let initStatus = posix_spawnattr_init(&attr)
        guard initStatus == 0 else {
            throw WatchdogSpawnError.spawnFailed(errno: initStatus)
        }
        defer { _ = posix_spawnattr_destroy(&attr) }

        let flagsStatus = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        guard flagsStatus == 0 else {
            throw WatchdogSpawnError.spawnFailed(errno: flagsStatus)
        }

        let argvStrings = [executablePath] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }

        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        var cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer {
            for ptr in cEnv where ptr != nil {
                free(ptr)
            }
        }

        var childPID: pid_t = 0
        let spawnStatus = cArgs.withUnsafeMutableBufferPointer { argvBuffer in
            cEnv.withUnsafeMutableBufferPointer { envBuffer in
                executablePath.withCString { execPtr in
                    Darwin.posix_spawn(
                        &childPID,
                        execPtr,
                        nil,
                        &attr,
                        argvBuffer.baseAddress,
                        envBuffer.baseAddress
                    )
                }
            }
        }

        if spawnStatus != 0 {
            throw WatchdogSpawnError.spawnFailed(errno: spawnStatus)
        }
        return childPID
    }

    public func isProcessAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var status: Int32 = 0
        _ = Darwin.waitpid(pid, &status, WNOHANG)
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return Darwin.errno == EPERM
    }

    public func terminateProcess(pid: Int32) {
        guard pid > 0 else { return }
        _ = Darwin.kill(pid, SIGTERM)
        var status: Int32 = 0
        _ = Darwin.waitpid(pid, &status, WNOHANG)
    }
}

/// Manages the lifecycle of the `--watchdog` rescue child process.
public final class WindowStashWatchdog: @unchecked Sendable {
    private let spawner: any WatchdogProcessSpawning
    private let executablePathProvider: @Sendable () -> String?
    private let stateLock = OSAllocatedUnfairLock<Int32?>(initialState: nil)

    public init(
        spawner: any WatchdogProcessSpawning = POSIXWatchdogSpawner(),
        executablePathProvider: @escaping @Sendable () -> String? = { Bundle.main.executablePath }
    ) {
        self.spawner = spawner
        self.executablePathProvider = executablePathProvider
    }

    public var activeWatchdogPID: Int32? {
        stateLock.withLock { $0 }
    }

    /// Spawns a `--watchdog` child process if no live watchdog is currently attached.
    @discardableResult
    public func armIfNeeded(
        parentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        journalURL: URL,
        lockURL: URL
    ) throws -> Int32? {
        if let existingPID = stateLock.withLock({ $0 }), spawner.isProcessAlive(pid: existingPID) {
            return existingPID
        }

        guard let executablePath = executablePathProvider(), !executablePath.isEmpty else {
            throw WatchdogSpawnError.missingExecutablePath
        }

        let arguments = [
            "--watchdog",
            "--parent-pid", String(parentPID),
            "--journal", journalURL.path,
            "--lock", lockURL.path
        ]

        let childPID = try spawner.spawnWatchdog(executablePath: executablePath, arguments: arguments)
        stateLock.withLock { $0 = childPID }
        OpenStageLog.skylight.info("Armed WindowStashWatchdog pid=\(childPID) for parent=\(parentPID).")
        return childPID
    }

    public func disarm() {
        let pid = stateLock.withLock { current -> Int32? in
            let captured = current
            current = nil
            return captured
        }
        if let pid, spawner.isProcessAlive(pid: pid) {
            spawner.terminateProcess(pid: pid)
        }
    }
}
