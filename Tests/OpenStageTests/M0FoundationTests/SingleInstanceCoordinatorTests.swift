@testable import OpenStage
import Darwin
import Foundation
import os
import Testing

@Suite("M0 SingleInstanceCoordinator & Unix Socket IPC")
struct SingleInstanceCoordinatorTests {
    private func makeShortSocketURL() -> (url: URL, cleanup: () -> Void)? {
        let shortID = String(UUID().uuidString.prefix(8))
        let candidates = [
            FileManager.default.temporaryDirectory.appendingPathComponent("os-\(shortID).sock"),
            FileManager.default.temporaryDirectory.deletingLastPathComponent().appendingPathComponent("os-\(shortID).sock")
        ]
        for candidate in candidates where candidate.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes {
            return (candidate, { try? FileManager.default.removeItem(at: candidate) })
        }
        return nil
    }

    @Test("Primary acquires lock and starts listening")
    func primaryAcquiresLock() throws {
        let lock = FakeSingleInstanceLock(initiallyLocked: false)
        let transport = InMemorySingleInstanceTransport()
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport, currentPID: { 101 })

        let result = try coordinator.acquireOrForward()
        #expect(result == .primary)
        #expect(lock.isLocked)
        #expect(transport.isListening)

        coordinator.release()
        #expect(!lock.isLocked)
        #expect(!transport.isListening)
    }

    @Test("Secondary forwards ping, activate, and openURL to live primary")
    func secondaryForwardsURLToLivePrimary() throws {
        let lock = FakeSingleInstanceLock(initiallyLocked: true)
        let transport = InMemorySingleInstanceTransport(simulateTransportUnavailable: false, remotePID: 777)
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport, currentPID: { 888 })

        let deepLink = URL(string: "openstage://settings/snap-wheel")!
        let result = try coordinator.acquireOrForward(launchURL: deepLink)

        #expect(result == .secondaryHandledByExistingInstance)
        #expect(lock.breakCount == 0)
        #expect(transport.sentMessages == [.ping, .activate, .openURL(deepLink)])
    }

    @Test("Secondary retries transient ping failure during primary startup without breaking lock")
    func secondaryRetriesTransientPingFailureWithoutBreakingLock() throws {
        let lock = FakeSingleInstanceLock(initiallyLocked: true)
        let transport = InMemorySingleInstanceTransport(remainingPingFailures: 1, remotePID: 777)
        let pauseCount = OSAllocatedUnfairLock(initialState: 0)
        let coordinator = SingleInstanceCoordinator(
            lock: lock,
            transport: transport,
            currentPID: { 888 },
            maxPingRetries: 5,
            pingRetryPause: { pauseCount.withLock { $0 += 1 } }
        )

        let url1 = URL(string: "openstage://settings/general")!
        let url2 = URL(string: "openstage://stage/next")!
        let result = try coordinator.acquireOrForward(launchURLs: [url1, url2])

        #expect(result == .secondaryHandledByExistingInstance)
        #expect(lock.breakCount == 0)
        #expect(pauseCount.withLock { $0 } == 1)
        #expect(transport.sentMessages == [.ping, .activate, .openURL(url1), .openURL(url2)])
    }

    @Test("Secondary recovers stale lock when existing socket is dead")
    func staleLockRecovery() throws {
        let lock = FakeSingleInstanceLock(initiallyLocked: true)
        let transport = InMemorySingleInstanceTransport(simulateTransportUnavailable: true)
        let pauseCount = OSAllocatedUnfairLock(initialState: 0)
        let coordinator = SingleInstanceCoordinator(
            lock: lock,
            transport: transport,
            currentPID: { 999 },
            maxPingRetries: 3,
            pingRetryPause: { pauseCount.withLock { $0 += 1 } }
        )

        let result = try coordinator.acquireOrForward()
        #expect(result == .primary)
        #expect(lock.breakCount == 1)
        #expect(pauseCount.withLock { $0 } == 3)
        #expect(lock.isLocked)
        #expect(transport.isListening)

        coordinator.release()
    }

    @Test("Unrecoverable stale lock throws staleLockUnrecoverable")
    func unrecoverableStaleLockThrows() {
        let lock = FakeSingleInstanceLock(initiallyLocked: true, failAfterBreak: true)
        let transport = InMemorySingleInstanceTransport(simulateTransportUnavailable: true)
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport)

        #expect(throws: SingleInstanceError.staleLockUnrecoverable) {
            _ = try coordinator.acquireOrForward()
        }
    }

    @Test("UnixSocketSingleInstanceTransport enforces 103-byte sun_path limit and resolves long paths")
    func sunPathValidationAndResolution() {
        let longPath = String(repeating: "/a", count: 70) + "/ipc.sock"
        let longURL = URL(fileURLWithPath: longPath)
        let transport = UnixSocketSingleInstanceTransport(socketURL: longURL)

        #expect(throws: SingleInstanceError.socketPathExceedsMaxLength(
            path: longURL.path,
            byteCount: longURL.path.utf8.count,
            maxBytes: 103
        )) {
            try transport.startListening { _ in SingleInstanceReply(pid: 1) }
        }

        let resolved = UnixSocketSingleInstanceTransport.resolvedSocketURL(
            preferred: longURL,
            tempDirectory: URL(fileURLWithPath: "/var/tmp")
        )
        #expect(resolved.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes)
        #expect(resolved.lastPathComponent.hasPrefix("os-"))
        #expect(resolved.lastPathComponent.hasSuffix(".sock"))

        let longTempDir = URL(fileURLWithPath: "/tmp/" + String(repeating: "a", count: 86), isDirectory: true)
        #expect(longTempDir.path.utf8.count >= 90)
        let boundedFallback = UnixSocketSingleInstanceTransport.resolvedSocketURL(
            preferred: longURL,
            tempDirectory: longTempDir
        )
        #expect(boundedFallback.path.utf8.count <= UnixSocketSingleInstanceTransport.maxSunPathBytes)
        #expect(boundedFallback.deletingLastPathComponent().path == "/tmp/os-\(Darwin.geteuid())")
        #expect(throws: Never.self) {
            try UnixSocketSingleInstanceTransport.validateSocketPath(boundedFallback)
        }
    }

    @Test("DistributedSingleInstanceLock enforces exclusion, breaks stale locks, and releases")
    func distributedLockExclusionAndBreak() throws {
        let lockURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("os-lock-\(UUID().uuidString.prefix(8)).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let primaryLock = DistributedSingleInstanceLock(lockURL: lockURL)
        let secondaryLock = DistributedSingleInstanceLock(lockURL: lockURL)

        #expect(primaryLock.tryAcquire())
        #expect(!secondaryLock.tryAcquire())

        try secondaryLock.breakStaleLock()
        #expect(secondaryLock.tryAcquire())
        secondaryLock.release()
    }

    @Test("UnixSocketSingleInstanceTransport binds AF_UNIX socket, frames messages over SOCK_STREAM, and cleans up")
    func unixSocketBindAndStreamFraming() throws {
        if let (socketURL, cleanup) = makeShortSocketURL() {
            defer { cleanup() }
            let transport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
            try transport.startListening { _ in SingleInstanceReply(pid: 5150) }
            #expect(FileManager.default.fileExists(atPath: socketURL.path))

            // Exercise live connect when OS/sandbox permits; Seatbelt sandboxes block AF_UNIX connect with EPERM.
            do {
                let reply = try transport.send(.ping)
                #expect(reply == SingleInstanceReply(pid: 5150))
            } catch SingleInstanceError.transportUnavailable(errno: EPERM) {
                // Expected inside nested Seatbelt sandbox; wire framing is verified directly below via socketpair.
            }

            transport.stopListening()
            #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        }

        let received = OSAllocatedUnfairLock<[SingleInstanceMessage]>(initialState: [])
        let expectedURL = URL(string: "openstage://stage/next")!
        let transport = UnixSocketSingleInstanceTransport(
            socketURL: FileManager.default.temporaryDirectory.appendingPathComponent("unused-socketpair.sock")
        )

        for message in [SingleInstanceMessage.ping, .activate, .openURL(expectedURL)] {
            var fds: [Int32] = [-1, -1]
            #expect(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
            let serverFD = fds[0]
            let clientFD = fds[1]

            let queue = DispatchQueue(label: "com.openstage.test.socketpair")
            queue.async {
                transport.handleClient(serverFD) { incoming in
                    received.withLock { $0.append(incoming) }
                    return SingleInstanceReply(pid: 5150)
                }
            }

            let reply = try UnixSocketSingleInstanceTransport.exchange(message, over: clientFD)
            _ = Darwin.close(clientFD)
            #expect(reply == SingleInstanceReply(pid: 5150))
        }

        #expect(received.withLock { $0 } == [.ping, .activate, .openURL(expectedURL)])
    }
}
