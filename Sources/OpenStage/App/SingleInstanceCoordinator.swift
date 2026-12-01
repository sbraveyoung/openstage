import OpenStageSystem
import Darwin
import Foundation
import os

public protocol SingleInstanceLocking: Sendable {
    func tryAcquire() -> Bool
    func breakStaleLock() throws
    func release()
}

public protocol SingleInstanceTransporting: Sendable {
    func startListening(onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply) throws
    func stopListening()
    func send(_ message: SingleInstanceMessage) throws -> SingleInstanceReply
}

public enum SingleInstanceMessage: Codable, Sendable, Equatable {
    case ping
    case activate
    case openURL(URL)
}

public struct SingleInstanceReply: Codable, Sendable, Equatable {
    public let pid: Int32

    public init(pid: Int32) {
        self.pid = pid
    }
}

public enum SingleInstanceAcquisitionResult: Sendable, Equatable {
    case primary
    case secondaryHandledByExistingInstance
}

public enum SingleInstanceError: Error, Sendable, Equatable, LocalizedError {
    case socketPathExceedsMaxLength(path: String, byteCount: Int, maxBytes: Int)
    case socketBindFailed(errno: Int32)
    case socketListenFailed(errno: Int32)
    case transportUnavailable(errno: Int32)
    case invalidReply
    case staleLockUnrecoverable

    public var errorDescription: String? {
        switch self {
        case let .socketPathExceedsMaxLength(path, byteCount, maxBytes):
            return "Unix socket path '\(path)' is \(byteCount) UTF-8 bytes, exceeding sun_path limit of \(maxBytes) bytes."
        case let .socketBindFailed(code):
            return "Failed to bind single-instance Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .socketListenFailed(code):
            return "Failed to listen on single-instance Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .transportUnavailable(code):
            return "Single-instance transport unavailable (errno \(code): \(String(cString: strerror(code))))."
        case .invalidReply:
            return "Received malformed reply from existing OpenStage instance."
        case .staleLockUnrecoverable:
            return "Failed to recover stale single-instance lock."
        }
    }
}

/// `NSDistributedLock` wrapper ensuring safe `unlock()` tracking and parent directory creation.
public final class DistributedSingleInstanceLock: SingleInstanceLocking, @unchecked Sendable {
    public let lockURL: URL
    private let stateLock = OSAllocatedUnfairLock(initialState: false)
    private let distributedLock: NSDistributedLock?

    public init(lockURL: URL) {
        self.lockURL = lockURL
        let parentDir = lockURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        self.distributedLock = NSDistributedLock(path: lockURL.path)
    }

    public func tryAcquire() -> Bool {
        guard let distributedLock else { return false }
        let acquired = distributedLock.try()
        if acquired {
            stateLock.withLock { held in
                held = true
            }
        }
        return acquired
    }

    public func breakStaleLock() throws {
        distributedLock?.break()
        stateLock.withLock { held in
            held = false
        }
    }

    public func release() {
        let shouldUnlock = stateLock.withLock { held -> Bool in
            guard held else { return false }
            held = false
            return true
        }
        if shouldUnlock {
            distributedLock?.unlock()
        }
    }
}

/// `AF_UNIX` `SOCK_STREAM` IPC transport with explicit 103-byte `sun_path` enforcement.
public final class UnixSocketSingleInstanceTransport: SingleInstanceTransporting, @unchecked Sendable {
    public static let maxSunPathBytes = 103

    public let socketURL: URL
    private let acceptQueue = DispatchQueue(label: "com.openstage.ipc.accept", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock<ListenerState>(initialState: ListenerState())

    private struct ListenerState {
        var listeningFD: Int32 = -1
        var readSource: DispatchSourceRead?
        var didBindSocket: Bool = false
    }

    public init(socketURL: URL) {
        self.socketURL = socketURL
    }

    /// Returns `preferred` when within `sun_path` limits, otherwise deterministically shortens into `tempDirectory`
    /// (falling back to per-user `/tmp/os-<uid>` if `tempDirectory` itself would exceed `maxSunPathBytes`).
    public static func resolvedSocketURL(
        preferred: URL,
        tempDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        if preferred.path.utf8.count <= maxSunPathBytes {
            return preferred
        }
        let filename = "os-\(fnv1a64Hex(preferred.path)).sock"
        let candidate = tempDirectory.appendingPathComponent(filename, isDirectory: false)
        if candidate.path.utf8.count <= maxSunPathBytes {
            return candidate
        }
        return URL(fileURLWithPath: "/tmp/os-\(Darwin.geteuid())", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    public static func validateSocketPath(_ url: URL) throws {
        let byteCount = url.path.utf8.count
        if byteCount > maxSunPathBytes {
            throw SingleInstanceError.socketPathExceedsMaxLength(
                path: url.path,
                byteCount: byteCount,
                maxBytes: maxSunPathBytes
            )
        }
    }

    public func startListening(
        onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply
    ) throws {
        try Self.validateSocketPath(socketURL)
        stopListening()

        let parentDir = socketURL.deletingLastPathComponent()
        let perUserFallbackName = "os-\(Darwin.geteuid())"
        if parentDir.lastPathComponent == perUserFallbackName {
            try FileManager.default.createDirectory(
                at: parentDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            var dirStat = Darwin.stat()
            guard Darwin.lstat(parentDir.path, &dirStat) == 0,
                  (dirStat.st_mode & S_IFMT) == S_IFDIR,
                  dirStat.st_uid == Darwin.geteuid() else {
                throw SingleInstanceError.socketBindFailed(errno: EACCES)
            }
            _ = Darwin.chmod(parentDir.path, 0o700)
        } else {
            try FileManager.default.createDirectory(
                at: parentDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        _ = Darwin.unlink(socketURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw SingleInstanceError.socketBindFailed(errno: Darwin.errno)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = try Self.makeSockAddr(path: socketURL.path)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bindResult != 0 {
            let code = Darwin.errno
            _ = Darwin.close(fd)
            throw SingleInstanceError.socketBindFailed(errno: code)
        }
        _ = Darwin.chmod(socketURL.path, 0o600)

        if Darwin.listen(fd, 16) != 0 {
            let code = Darwin.errno
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketURL.path)
            throw SingleInstanceError.socketListenFailed(errno: code)
        }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listeningFD: fd, onMessage: onMessage)
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }

        stateLock.withLock { state in
            state.listeningFD = fd
            state.readSource = source
            state.didBindSocket = true
        }
        source.resume()
    }

    public func stopListening() {
        let (source, shouldUnlink) = stateLock.withLock { state -> (DispatchSourceRead?, Bool) in
            let existing = state.readSource
            let ownedSocket = state.didBindSocket || state.listeningFD >= 0 || existing != nil
            state.readSource = nil
            state.listeningFD = -1
            state.didBindSocket = false
            return (existing, ownedSocket)
        }
        source?.cancel()
        if shouldUnlink {
            _ = Darwin.unlink(socketURL.path)
        }
    }

    public func send(_ message: SingleInstanceMessage) throws -> SingleInstanceReply {
        try Self.validateSocketPath(socketURL)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
        }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = try Self.makeSockAddr(path: socketURL.path)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
        }

        return try Self.exchange(message, over: fd)
    }

    internal static func exchange(_ message: SingleInstanceMessage, over fd: Int32) throws -> SingleInstanceReply {
        var payload = try JSONEncoder().encode(message)
        payload.append(0x0A)
        try writeAll(payload, to: fd)

        let replyData = try readLine(from: fd)
        guard let reply = try? JSONDecoder().decode(SingleInstanceReply.self, from: replyData) else {
            throw SingleInstanceError.invalidReply
        }
        return reply
    }

    private func acceptPendingConnections(
        listeningFD: Int32,
        onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply
    ) {
        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listeningFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if Darwin.errno == EAGAIN || Darwin.errno == EWOULDBLOCK {
                    break
                }
                break
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFD)
                    return
                }
                self.handleClient(clientFD, onMessage: onMessage)
            }
        }
    }

    internal func handleClient(
        _ clientFD: Int32,
        onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply
    ) {
        defer { _ = Darwin.close(clientFD) }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0,
              peerUID == Darwin.geteuid() else {
            OpenStageLog.app.warning("Rejected single-instance IPC connection from unauthorized peer UID \(peerUID).")
            return
        }

        // On macOS/BSD, accepted sockets inherit O_NONBLOCK from the listening socket.
        let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        guard let requestData = try? Self.readLine(from: clientFD),
              let message = try? JSONDecoder().decode(SingleInstanceMessage.self, from: requestData) else {
            return
        }

        let reply = onMessage(message)
        if var replyData = try? JSONEncoder().encode(reply) {
            replyData.append(0x0A)
            try? Self.writeAll(replyData, to: clientFD)
        }
    }

    private static func makeSockAddr(path: String) throws -> sockaddr_un {
        let utf8 = Array(path.utf8)
        guard utf8.count <= maxSunPathBytes else {
            throw SingleInstanceError.socketPathExceedsMaxLength(
                path: path,
                byteCount: utf8.count,
                maxBytes: maxSunPathBytes
            )
        }

        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        return addr
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var total = 0
            while total < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: total), rawBuffer.count - total)
                if written < 0 {
                    if Darwin.errno == EINTR {
                        continue
                    }
                    throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
                }
                total += written
            }
        }
    }

    private static func readLine(from fd: Int32, maxBytes: Int = 65_536) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while result.count < maxBytes {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if Darwin.errno == EINTR {
                    continue
                }
                throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
            }
            if count == 0 {
                break
            }
            if let newlineIndex = buffer[0..<count].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[0..<newlineIndex])
                break
            }
            result.append(contentsOf: buffer[0..<count])
        }
        return result
    }

    private static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

/// Coordinates single-instance app ownership, stale lock recovery, and URL/activation forwarding.
public final class SingleInstanceCoordinator: @unchecked Sendable {
    private let lock: any SingleInstanceLocking
    private let transport: any SingleInstanceTransporting
    private let currentPID: @Sendable () -> Int32
    private let maxPingRetries: Int
    private let pingRetryPause: @Sendable () -> Void
    private let pingHealthCheck: (@Sendable () -> Bool)?
    private let staleRecoveryLock = OSAllocatedUnfairLock(initialState: false)

    public var didRecoverFromStaleLock: Bool {
        staleRecoveryLock.withLock { $0 }
    }

    public init(
        lock: any SingleInstanceLocking,
        transport: any SingleInstanceTransporting,
        currentPID: @escaping @Sendable () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        maxPingRetries: Int = 5,
        pingRetryPause: @escaping @Sendable () -> Void = { Thread.sleep(forTimeInterval: 0.02) },
        pingHealthCheck: (@Sendable () -> Bool)? = nil
    ) {
        self.lock = lock
        self.transport = transport
        self.currentPID = currentPID
        self.maxPingRetries = max(0, maxPingRetries)
        self.pingRetryPause = pingRetryPause
        self.pingHealthCheck = pingHealthCheck
    }

    public func acquireOrForward(
        launchURL: URL? = nil,
        onIncomingMessage: (@Sendable (SingleInstanceMessage) -> Void)? = nil
    ) throws -> SingleInstanceAcquisitionResult {
        try acquireOrForward(
            launchURLs: launchURL.map { [$0] } ?? [],
            onIncomingMessage: onIncomingMessage
        )
    }

    public func acquireOrForward(
        launchURLs: [URL],
        onIncomingMessage: (@Sendable (SingleInstanceMessage) -> Void)? = nil
    ) throws -> SingleInstanceAcquisitionResult {
        staleRecoveryLock.withLock { $0 = false }
        let handler: @Sendable (SingleInstanceMessage) -> SingleInstanceReply = { [currentPID, pingHealthCheck] message in
            if case .ping = message, let pingHealthCheck, !pingHealthCheck() {
                return SingleInstanceReply(pid: -1)
            }
            onIncomingMessage?(message)
            return SingleInstanceReply(pid: currentPID())
        }

        if lock.tryAcquire() {
            do {
                try transport.startListening(onMessage: handler)
                return .primary
            } catch {
                lock.release()
                throw error
            }
        }

        if pingPrimaryWithRetries() {
            do {
                _ = try transport.send(.activate)
                for url in launchURLs {
                    _ = try transport.send(.openURL(url))
                }
                return .secondaryHandledByExistingInstance
            } catch {
                // Existing primary stopped responding after ping; fall through to stale lock recovery.
            }
        }

        OpenStageLog.app.warning("Detected unresponsive/stale single-instance lock; attempting recovery.")
        staleRecoveryLock.withLock { $0 = true }
        try lock.breakStaleLock()
        guard lock.tryAcquire() else {
            throw SingleInstanceError.staleLockUnrecoverable
        }
        do {
            try transport.startListening(onMessage: handler)
            return .primary
        } catch {
            lock.release()
            throw error
        }
    }

    private func pingPrimaryWithRetries() -> Bool {
        for attempt in 0...maxPingRetries {
            do {
                let reply = try transport.send(.ping)
                if reply.pid > 0 {
                    return true
                }
            } catch {
                // Retry or break stale lock when unresponsive
            }
            if attempt < maxPingRetries {
                pingRetryPause()
            }
        }
        return false
    }

    public func release() {
        transport.stopListening()
        lock.release()
    }
}
