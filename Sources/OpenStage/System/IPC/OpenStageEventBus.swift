import Darwin
import Foundation
import os

// MARK: - Real-Time Event Models

public struct OpenStageEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let seq: UInt64
    public let timestampISO8601: String
    public let type: String
    public let summary: String
    public let payload: [String: String]

    public init(
        id: UUID = UUID(),
        seq: UInt64,
        timestampISO8601: String,
        type: String,
        summary: String,
        payload: [String: String] = [:]
    ) {
        self.id = id
        self.seq = seq
        self.timestampISO8601 = timestampISO8601
        self.type = type
        self.summary = summary
        self.payload = payload
    }

    public func matches(prefixes: [String]) -> Bool {
        guard !prefixes.isEmpty else { return true }
        return prefixes.contains { prefix in
            prefix.isEmpty || type.hasPrefix(prefix) || type == prefix
        }
    }
}

public enum OpenStageEventBusError: Error, Sendable, Equatable, LocalizedError {
    case socketPathExceedsMaxLength(path: String, byteCount: Int, maxBytes: Int)
    case socketBindFailed(errno: Int32)
    case socketListenFailed(errno: Int32)
    case transportUnavailable(errno: Int32)
    case insecureSocket(reason: String)

    public var errorDescription: String? {
        switch self {
        case let .socketPathExceedsMaxLength(path, byteCount, maxBytes):
            return "Events Unix socket path '\(path)' is \(byteCount) UTF-8 bytes, exceeding sun_path limit of \(maxBytes) bytes."
        case let .socketBindFailed(code):
            return "Failed to bind events Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .socketListenFailed(code):
            return "Failed to listen on events Unix socket (errno \(code): \(String(cString: strerror(code))))."
        case let .transportUnavailable(code):
            return "OpenStage events stream unavailable (errno \(code): \(String(cString: strerror(code))))."
        case let .insecureSocket(reason):
            return "Events Unix socket security verification failed: \(reason)"
        }
    }
}

private struct EventSubscribeHandshake: Codable, Sendable {
    let prefixes: [String]?
}

// MARK: - OpenStageEventBus (0600 AF_UNIX NDJSON Fan-Out + Ring Buffer)

public final class OpenStageEventBus: @unchecked Sendable {
    public static let maxSunPathBytes = 103
    public static let maxSubscribers = 16
    public static let maxRecentEvents = 100
    private static let maxHandshakeBytes = 4_096

    public static func resolvedSocketURL(
        preferred: URL,
        tempDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        if preferred.path.utf8.count <= maxSunPathBytes {
            return preferred
        }
        let filename = "os-ev-\(fnv1a64Hex(preferred.path)).sock"
        let candidate = tempDirectory.appendingPathComponent(filename, isDirectory: false)
        if candidate.path.utf8.count <= maxSunPathBytes {
            return candidate
        }
        return URL(fileURLWithPath: "/tmp/os-\(Darwin.geteuid())", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    private static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    public let socketURL: URL

    private struct Subscriber {
        let id: UUID
        let fd: Int32
        let prefixes: [String]
    }

    private struct State {
        var nextSeq: UInt64 = 0
        var recentEvents: [OpenStageEvent] = []
        var observers: [UUID: @Sendable (OpenStageEvent) -> Void] = [:]
        var subscribers: [Subscriber] = []
        var listeningFD: Int32 = -1
        var readSource: DispatchSourceRead?
        var didBindSocket = false
    }

    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())
    private let acceptQueue = DispatchQueue(label: "com.openstage.events.accept", qos: .utility)
    private let fanOutQueue = DispatchQueue(label: "com.openstage.events.fanout", qos: .utility)

    public init(socketURL: URL) {
        self.socketURL = Self.resolvedSocketURL(preferred: socketURL)
    }

    deinit {
        stopListening()
    }

    public var isListening: Bool {
        stateLock.withLock { $0.readSource != nil && $0.listeningFD >= 0 }
    }

    public var activeSubscriberCount: Int {
        stateLock.withLock { $0.subscribers.count }
    }

    public func recentEvents() -> [OpenStageEvent] {
        stateLock.withLock { $0.recentEvents }
    }

    public func clearRecentEvents() {
        stateLock.withLock { $0.recentEvents.removeAll() }
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @Sendable (OpenStageEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock { $0.observers[id] = handler }
        return id
    }

    public func removeObserver(_ id: UUID) {
        stateLock.withLock { _ = $0.observers.removeValue(forKey: id) }
    }

    public func startListening() throws {
        try Self.validateSocketPath(socketURL)
        stopListening()

        let parentDir = socketURL.deletingLastPathComponent()
        let perUserFallbackName = "os-\(Darwin.geteuid())"
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var dirStat = Darwin.stat()
        if Darwin.lstat(parentDir.path, &dirStat) == 0,
           (dirStat.st_mode & S_IFMT) == S_IFDIR,
           dirStat.st_uid == Darwin.geteuid() {
            _ = Darwin.chmod(parentDir.path, 0o700)
        } else if parentDir.lastPathComponent == perUserFallbackName {
            throw OpenStageEventBusError.socketBindFailed(errno: EACCES)
        }
        _ = Darwin.unlink(socketURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw OpenStageEventBusError.socketBindFailed(errno: Darwin.errno)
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
            throw OpenStageEventBusError.socketBindFailed(errno: code)
        }
        _ = Darwin.chmod(socketURL.path, 0o600)

        if Darwin.listen(fd, 16) != 0 {
            let code = Darwin.errno
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketURL.path)
            throw OpenStageEventBusError.socketListenFailed(errno: code)
        }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingSubscribers(listeningFD: fd)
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
        let (source, shouldUnlink, subscriberFDs) = stateLock.withLock { state -> (DispatchSourceRead?, Bool, [Int32]) in
            let existing = state.readSource
            let owned = state.didBindSocket || state.listeningFD >= 0 || existing != nil
            let fds = state.subscribers.map(\.fd)
            state.subscribers.removeAll()
            state.readSource = nil
            state.listeningFD = -1
            state.didBindSocket = false
            return (existing, owned, fds)
        }
        for subFD in subscriberFDs {
            _ = Darwin.close(subFD)
        }
        source?.cancel()
        if shouldUnlink {
            _ = Darwin.unlink(socketURL.path)
        }
    }

    @discardableResult
    public func publish(
        type: String,
        summary: String,
        payload: [String: String] = [:],
        at date: Date = Date()
    ) -> OpenStageEvent {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = fmt.string(from: date)
        let (event, observers, hasSubscribers) = stateLock.withLock { state -> (OpenStageEvent, [@Sendable (OpenStageEvent) -> Void], Bool) in
            state.nextSeq &+= 1
            let ev = OpenStageEvent(
                seq: state.nextSeq,
                timestampISO8601: timestamp,
                type: type,
                summary: summary,
                payload: payload
            )
            state.recentEvents.append(ev)
            if state.recentEvents.count > Self.maxRecentEvents {
                state.recentEvents.removeFirst(state.recentEvents.count - Self.maxRecentEvents)
            }
            return (ev, Array(state.observers.values), !state.subscribers.isEmpty)
        }

        for observer in observers {
            observer(event)
        }

        if hasSubscribers {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if var line = try? encoder.encode(event) {
                line.append(0x0A)
                let payloadLine = line
                fanOutQueue.async { [weak self] in
                    self?.broadcastLine(payloadLine, event: event)
                }
            }
        }

        return event
    }

    // MARK: - Internal Socket Handling

    private func acceptPendingSubscribers(listeningFD: Int32) {
        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listeningFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                break
            }

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0,
                  peerUID == Darwin.geteuid() else {
                _ = Darwin.close(clientFD)
                continue
            }

            var noSigPipe: Int32 = 1
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let canAccept = stateLock.withLock { $0.subscribers.count < Self.maxSubscribers }
            guard canAccept else {
                _ = Darwin.close(clientFD)
                continue
            }

            // Accepted sockets on Darwin inherit O_NONBLOCK from the listening socket;
            // clear it briefly so the 150ms SO_RCVTIMEO handshake read works reliably.
            let initialFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
            if initialFlags >= 0, (initialFlags & O_NONBLOCK) != 0 {
                _ = Darwin.fcntl(clientFD, F_SETFL, initialFlags & ~O_NONBLOCK)
            }

            // Read optional handshake line with short 150ms timeout on acceptQueue.
            var handshakeTimeout = timeval(tv_sec: 0, tv_usec: 150_000)
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &handshakeTimeout, socklen_t(MemoryLayout<timeval>.size))

            let prefixes = Self.readHandshakePrefixes(from: clientFD)

            // Switch subscriber FD to non-blocking so fan-out can never stall OpenStage.
            let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = Darwin.fcntl(clientFD, F_SETFL, flags | O_NONBLOCK)
            }

            let added = stateLock.withLock { state -> Bool in
                guard state.readSource != nil, state.subscribers.count < Self.maxSubscribers else {
                    return false
                }
                state.subscribers.append(Subscriber(id: UUID(), fd: clientFD, prefixes: prefixes))
                return true
            }
            if !added {
                _ = Darwin.close(clientFD)
            }
        }
    }

    private func broadcastLine(_ data: Data, event: OpenStageEvent) {
        let targets = stateLock.withLock { state in
            state.subscribers.filter { event.matches(prefixes: $0.prefixes) }
        }
        guard !targets.isEmpty else { return }

        var deadIDs: [UUID] = []
        for subscriber in targets {
            let ok = data.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return true }
                var writtenTotal = 0
                while writtenTotal < raw.count {
                    let n = Darwin.write(subscriber.fd, base.advanced(by: writtenTotal), raw.count - writtenTotal)
                    if n < 0 {
                        if Darwin.errno == EINTR { continue }
                        return false
                    }
                    if n == 0 {
                        return false
                    }
                    writtenTotal += n
                }
                return true
            }
            if !ok {
                deadIDs.append(subscriber.id)
            }
        }

        if !deadIDs.isEmpty {
            let deadSet = Set(deadIDs)
            let fdsToClose = stateLock.withLock { state -> [Int32] in
                var fds: [Int32] = []
                state.subscribers.removeAll { sub in
                    if deadSet.contains(sub.id) {
                        fds.append(sub.fd)
                        return true
                    }
                    return false
                }
                return fds
            }
            for fd in fdsToClose {
                _ = Darwin.close(fd)
            }
        }
    }

    private static func readHandshakePrefixes(from fd: Int32) -> [String] {
        var buffer = [UInt8](repeating: 0, count: 512)
        var collected = Data()
        while collected.count < maxHandshakeBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n <= 0 {
                break
            }
            if let newlineIdx = buffer[0..<n].firstIndex(of: 0x0A) {
                collected.append(contentsOf: buffer[0..<newlineIdx])
                break
            }
            collected.append(contentsOf: buffer[0..<n])
        }
        guard !collected.isEmpty,
              let decoded = try? JSONDecoder().decode(EventSubscribeHandshake.self, from: collected),
              let rawPrefixes = decoded.prefixes else {
            return []
        }
        return rawPrefixes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    internal static func validateSocketPath(_ url: URL) throws {
        let byteCount = url.path.utf8.count
        if byteCount > maxSunPathBytes {
            throw OpenStageEventBusError.socketPathExceedsMaxLength(
                path: url.path,
                byteCount: byteCount,
                maxBytes: maxSunPathBytes
            )
        }
    }

    internal static func makeSockAddr(path: String) throws -> sockaddr_un {
        let utf8 = Array(path.utf8)
        guard utf8.count <= maxSunPathBytes else {
            throw OpenStageEventBusError.socketPathExceedsMaxLength(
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
}

// MARK: - Same-UID Unix Socket NDJSON Event Stream Client

public struct OpenStageEventStreamClient: Sendable {
    public let socketURL: URL

    public init(socketURL: URL) {
        self.socketURL = OpenStageEventBus.resolvedSocketURL(preferred: socketURL)
    }

    public func stream(
        prefixes: [String] = [],
        maxEvents: Int? = nil,
        timeoutSeconds: Int? = nil,
        onConnected: (() -> Void)? = nil,
        onLine: (String) -> Void
    ) throws {
        try OpenStageEventBus.validateSocketPath(socketURL)

        var socketStat = Darwin.stat()
        guard Darwin.lstat(socketURL.path, &socketStat) == 0 else {
            throw OpenStageEventBusError.transportUnavailable(errno: Darwin.errno)
        }
        guard (socketStat.st_mode & S_IFMT) == S_IFSOCK else {
            throw OpenStageEventBusError.insecureSocket(reason: "Path '\(socketURL.path)' is not a Unix domain socket.")
        }
        guard socketStat.st_uid == Darwin.geteuid() else {
            throw OpenStageEventBusError.insecureSocket(reason: "Socket '\(socketURL.path)' is not owned by the current user.")
        }
        guard (socketStat.st_mode & 0o077) == 0 else {
            throw OpenStageEventBusError.insecureSocket(reason: "Socket '\(socketURL.path)' must have 0600 permissions.")
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 {
            throw OpenStageEventBusError.transportUnavailable(errno: Darwin.errno)
        }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        if let timeoutSeconds, timeoutSeconds > 0 {
            var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }

        var addr = try OpenStageEventBus.makeSockAddr(path: socketURL.path)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            throw OpenStageEventBusError.transportUnavailable(errno: Darwin.errno)
        }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(fd, &peerUID, &peerGID) == 0,
              peerUID == Darwin.geteuid() else {
            throw OpenStageEventBusError.insecureSocket(reason: "Connected peer UID (\(peerUID)) does not match current user.")
        }

        var handshake = try JSONEncoder().encode(EventSubscribeHandshake(prefixes: prefixes))
        handshake.append(0x0A)
        _ = handshake.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.write(fd, base, raw.count)
        }

        onConnected?()

        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var receivedCount = 0

        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if Darwin.errno == EINTR { continue }
                break
            }
            if n == 0 {
                break
            }
            pending.append(contentsOf: buffer[0..<n])
            while let newlineIdx = pending.firstIndex(of: 0x0A) {
                let lineData = pending.subdata(in: 0..<newlineIdx)
                pending.removeSubrange(0...newlineIdx)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    onLine(line)
                    receivedCount += 1
                    if let maxEvents, receivedCount >= maxEvents {
                        return
                    }
                }
            }
        }
    }
}
