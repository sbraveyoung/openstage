import Darwin
import Foundation
import os

public enum FileLockError: Error, Sendable, Equatable, LocalizedError {
    case openFailed(path: String, errno: Int32)
    case lockFailed(path: String, errno: Int32)
    case unlockFailed(path: String, errno: Int32)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code):
            return "Failed to open lock file \(path) (errno \(code): \(String(cString: strerror(code))))."
        case let .lockFailed(path, code):
            return "Failed to acquire flock on \(path) (errno \(code): \(String(cString: strerror(code))))."
        case let .unlockFailed(path, code):
            return "Failed to release flock on \(path) (errno \(code): \(String(cString: strerror(code))))."
        }
    }
}

/// Abstract exclusive file-lock lease used by `WindowStashJournal` and `WatchdogEntryHandler`.
public protocol FileLocking: Sendable {
    var isHeld: Bool { get }
    func tryAcquireExclusive() throws -> Bool
    func acquireExclusive() throws
    func isLockedByAnotherProcess() throws -> Bool
    func release()
}

/// POSIX `flock(2)` lease opened with `O_CLOEXEC` and `FD_CLOEXEC` so spawned `--watchdog`
/// children NEVER inherit the parent's exclusive file descriptor.
public final class POSIXFileLock: FileLocking, @unchecked Sendable {
    private struct State {
        var fd: Int32 = -1
        var isLocked: Bool = false
    }

    public let lockURL: URL
    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())

    public init(lockURL: URL) {
        self.lockURL = lockURL
    }

    deinit {
        release()
    }

    public var isHeld: Bool {
        stateLock.withLock { $0.isLocked }
    }

    private typealias FlockFn = @convention(c) (Int32, Int32) -> Int32

    /// Resolves `flock(2)` via `dlsym(RTLD_DEFAULT, "flock")` because Darwin's `struct flock`
    /// shadows the `flock(Int32, Int32)` C function in Swift.
    private static func callFlock(_ fd: Int32, _ operation: Int32) -> Int32 {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "flock") else {
            Darwin.errno = ENOSYS
            return -1
        }
        let fn = unsafeBitCast(sym, to: FlockFn.self)
        return fn(fd, operation)
    }

    public func tryAcquireExclusive() throws -> Bool {
        try stateLock.withLock { state in
            if state.isLocked {
                return true
            }
            let fd = try openLockDescriptorIfNeeded(&state)
            while true {
                if Self.callFlock(fd, LOCK_EX | LOCK_NB) == 0 {
                    state.isLocked = true
                    return true
                }
                let code = Darwin.errno
                if code == EINTR {
                    continue
                }
                if code == EWOULDBLOCK || code == EAGAIN {
                    return false
                }
                throw FileLockError.lockFailed(path: lockURL.path, errno: code)
            }
        }
    }

    public func acquireExclusive() throws {
        // Open FD under lock, then block on `flock` WITHOUT holding `stateLock` so callers
        // can inspect/release from another thread if needed.
        let fd = try stateLock.withLock { state -> Int32 in
            if state.isLocked {
                return -2 // sentinel: already held by self
            }
            return try openLockDescriptorIfNeeded(&state)
        }
        if fd == -2 {
            return
        }

        while true {
            if Self.callFlock(fd, LOCK_EX) == 0 {
                stateLock.withLock { state in
                    if state.fd == fd {
                        state.isLocked = true
                    }
                }
                return
            }
            let code = Darwin.errno
            if code == EINTR {
                continue
            }
            throw FileLockError.lockFailed(path: lockURL.path, errno: code)
        }
    }

    public func isLockedByAnotherProcess() throws -> Bool {
        let alreadyHeldLocally = stateLock.withLock { $0.isLocked }
        if alreadyHeldLocally {
            return false
        }
        guard FileManager.default.fileExists(atPath: lockURL.path) else {
            return false
        }

        let probeFD = Darwin.open(lockURL.path, O_RDONLY | O_CLOEXEC)
        if probeFD < 0 {
            let code = Darwin.errno
            if code == ENOENT {
                return false
            }
            throw FileLockError.openFailed(path: lockURL.path, errno: code)
        }
        defer { _ = Darwin.close(probeFD) }

        let flags = Darwin.fcntl(probeFD, F_GETFD)
        if flags >= 0 {
            _ = Darwin.fcntl(probeFD, F_SETFD, flags | FD_CLOEXEC)
        }

        while true {
            if Self.callFlock(probeFD, LOCK_EX | LOCK_NB) == 0 {
                _ = Self.callFlock(probeFD, LOCK_UN)
                return false
            }
            let code = Darwin.errno
            if code == EINTR {
                continue
            }
            if code == EWOULDBLOCK || code == EAGAIN {
                return true
            }
            throw FileLockError.lockFailed(path: lockURL.path, errno: code)
        }
    }

    public func release() {
        stateLock.withLock { state in
            guard state.fd >= 0 else {
                state.isLocked = false
                return
            }
            if state.isLocked {
                _ = Self.callFlock(state.fd, LOCK_UN)
            }
            _ = Darwin.close(state.fd)
            state.fd = -1
            state.isLocked = false
        }
    }

    private func openLockDescriptorIfNeeded(_ state: inout State) throws -> Int32 {
        if state.fd >= 0 {
            return state.fd
        }
        let parentDir = lockURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        if fd < 0 {
            throw FileLockError.openFailed(path: lockURL.path, errno: Darwin.errno)
        }
        // Explicitly set FD_CLOEXEC in addition to O_CLOEXEC.
        let currentFlags = Darwin.fcntl(fd, F_GETFD)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFD, currentFlags | FD_CLOEXEC)
        }
        state.fd = fd
        return fd
    }
}

/// Write-ahead crash-recovery journal for stashed windows, coordinated with a `FileLocking` lease.
public final class WindowStashJournal: @unchecked Sendable {
    public let journalURL: URL
    public let lockURL: URL
    public let durableFile: DurableFile
    public let fileLock: any FileLocking
    public let ownerPID: Int32
    public let sessionID: UUID
    private let now: @Sendable () -> Date
    private let ioLock = OSAllocatedUnfairLock<Void>(initialState: ())

    public init(
        journalURL: URL,
        lockURL: URL,
        durableFile: DurableFile = DurableFile(),
        fileLock: (any FileLocking)? = nil,
        ownerPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        sessionID: UUID = UUID(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.journalURL = journalURL
        self.lockURL = lockURL
        self.durableFile = durableFile
        self.fileLock = fileLock ?? POSIXFileLock(lockURL: lockURL)
        self.ownerPID = ownerPID
        self.sessionID = sessionID
        self.now = now
    }

    public convenience init(
        paths: AppSupportPaths = .live(),
        durableFile: DurableFile = DurableFile(),
        fileLock: (any FileLocking)? = nil,
        ownerPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        sessionID: UUID = UUID(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL,
            durableFile: durableFile,
            fileLock: fileLock,
            ownerPID: ownerPID,
            sessionID: sessionID,
            now: now
        )
    }

    public var isLeaseHeld: Bool {
        fileLock.isHeld
    }

    public func acquireLease() throws -> Bool {
        try fileLock.tryAcquireExclusive()
    }

    public func acquireLeaseBlocking() throws {
        try fileLock.acquireExclusive()
    }

    public func releaseLease() {
        fileLock.release()
    }

    public func isLeaseHeldByAnotherProcess() throws -> Bool {
        try fileLock.isLockedByAnotherProcess()
    }

    public func readJournalWithOutcome() throws -> DurableReadOutcome<WindowStashJournalRecord> {
        try ioLock.withLock { _ in
            try durableFile.readMigratableOrQuarantineWithOutcome(
                WindowStashJournalRecord.self,
                from: journalURL
            )
        }
    }

    public func readJournal() throws -> WindowStashJournalRecord? {
        switch try readJournalWithOutcome() {
        case let .loaded(record):
            return record
        case .missing, .quarantined:
            return nil
        }
    }

    /// Write-ahead upserts stashed window records to disk before window hide operations run.
    public func recordStashedWindows(
        _ entries: [StashedWindowRecord],
        stashSpaceID: UInt64?,
        method: StashMethod
    ) throws {
        try ioLock.withLock { _ in
            var record = try readRecordUnlocked() ?? WindowStashJournalRecord(
                ownerPID: ownerPID,
                sessionID: sessionID,
                updatedAt: now(),
                stashSpaceID: stashSpaceID,
                stashMethod: method,
                entries: []
            )

            var entriesByWindowID: [WindowID: StashedWindowRecord] = [:]
            for existing in record.entries {
                entriesByWindowID[existing.windowID] = existing
            }
            for incoming in entries {
                entriesByWindowID[incoming.windowID] = incoming
            }

            record.ownerPID = ownerPID
            record.sessionID = sessionID
            record.updatedAt = now()
            record.stashSpaceID = stashSpaceID ?? record.stashSpaceID
            record.stashMethod = method
            record.entries = entriesByWindowID.values.sorted { $0.windowID.rawValue < $1.windowID.rawValue }

            try durableFile.writeAtomically(record, to: journalURL)
        }
    }

    public func removeRestoredWindows(_ windowIDs: [WindowID]) throws {
        guard !windowIDs.isEmpty else { return }
        try ioLock.withLock { _ in
            guard var record = try readRecordUnlocked() else { return }
            let removeSet = Set(windowIDs)
            record.entries.removeAll { removeSet.contains($0.windowID) }
            record.updatedAt = now()
            if record.entries.isEmpty {
                record.stashSpaceID = nil
            }
            try durableFile.writeAtomically(record, to: journalURL)
        }
    }

    public func pendingRescueEntries() throws -> [StashedWindowRecord] {
        try readJournal()?.entries ?? []
    }

    public func updateOriginalFrameIfStashed(
        windowID: WindowID,
        stageID: StageID,
        originalFrame: PersistedRect,
        displayUUID: String? = nil
    ) throws {
        try ioLock.withLock { _ in
            guard var record = try readRecordUnlocked(),
                  let idx = record.entries.firstIndex(where: { $0.windowID == windowID && $0.stageID == stageID }) else {
                return
            }
            record.entries[idx].originalFrame = originalFrame
            if let displayUUID, !displayUUID.isEmpty {
                record.entries[idx].displayUUID = displayUUID
            }
            record.updatedAt = now()
            try durableFile.writeAtomically(record, to: journalURL)
        }
    }

    public func clearAll() throws {
        try ioLock.withLock { _ in
            let cleared = WindowStashJournalRecord(
                ownerPID: ownerPID,
                sessionID: sessionID,
                updatedAt: now(),
                stashSpaceID: nil,
                stashMethod: .privateSpace,
                entries: []
            )
            try durableFile.writeAtomically(cleared, to: journalURL)
        }
    }

    private func readRecordUnlocked() throws -> WindowStashJournalRecord? {
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            WindowStashJournalRecord.self,
            from: journalURL
        )
        switch outcome {
        case let .loaded(record):
            return record
        case .missing, .quarantined:
            return nil
        }
    }
}
