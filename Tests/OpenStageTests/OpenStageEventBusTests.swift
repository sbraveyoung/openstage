import Darwin
import Foundation
import os
@testable import OpenStageSystem
import Testing

@Suite("OpenStageEventBus Real-Time IPC Streaming")
struct OpenStageEventBusTests {
    private func makeSocketURL() -> URL {
        let shortID = String(UUID().uuidString.prefix(8))
        return URL(fileURLWithPath: "/tmp/os-ev-\(shortID).sock", isDirectory: false)
    }

    @Test("Ring buffer retains at most 100 events and in-process observers fire synchronously")
    func ringBufferAndObserver() {
        let socketURL = makeSocketURL()
        let bus = OpenStageEventBus(socketURL: socketURL)
        defer { bus.stopListening() }

        let observed = OSAllocatedUnfairLock<[String]>(initialState: [])
        let token = bus.addObserver { ev in
            observed.withLock { $0.append(ev.type) }
        }
        defer { bus.removeObserver(token) }

        for i in 1...120 {
            bus.publish(type: "test.ev", summary: "item \(i)")
        }

        let recent = bus.recentEvents()
        #expect(recent.count == OpenStageEventBus.maxRecentEvents)
        #expect(recent.first?.seq == 21)
        #expect(recent.last?.seq == 120)
        #expect(observed.withLock { $0.count } == 120)

        bus.clearRecentEvents()
        #expect(bus.recentEvents().isEmpty)
    }

    @Test("AF_UNIX NDJSON streaming delivers filtered events and cleans up disconnected subscribers")
    func socketStreamingAndFiltering() async throws {
        let socketURL = makeSocketURL()
        let bus = OpenStageEventBus(socketURL: socketURL)
        defer {
            bus.stopListening()
            _ = Darwin.unlink(socketURL.path)
        }

        try bus.startListening()
        #expect(bus.isListening == true)

        let connectedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let client = OpenStageEventStreamClient(socketURL: socketURL)

        let streamTask = Task.detached(priority: .userInitiated) { () -> (lines: [String], error: String?) in
            let linesLock = OSAllocatedUnfairLock<[String]>(initialState: [])
            do {
                try client.stream(
                    prefixes: ["pack."],
                    maxEvents: 2,
                    timeoutSeconds: 3,
                    onConnected: { connectedFlag.withLock { $0 = true } },
                    onLine: { line in
                        linesLock.withLock { $0.append(line) }
                    }
                )
                return (linesLock.withLock { $0 }, nil)
            } catch {
                return (linesLock.withLock { $0 }, error.localizedDescription)
            }
        }

        for _ in 0..<40 where !connectedFlag.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(connectedFlag.withLock { $0 } == true)
        // Wait briefly for server acceptQueue to finish handshake read.
        try await Task.sleep(for: .milliseconds(250))

        bus.publish(type: "stage.switched", summary: "Ignored by prefix filter")
        bus.publish(type: "pack.triggered", summary: "Kegel triggered", payload: ["slug": "kegel-pacer"])
        bus.publish(type: "pack.completed", summary: "Kegel done", payload: ["slug": "kegel-pacer"])

        let result = await streamTask.value
        #expect(result.error == nil)
        #expect(result.lines.count == 2)
        let decoded = try result.lines.map { try JSONDecoder().decode(OpenStageEvent.self, from: Data($0.utf8)) }
        #expect(decoded.map(\.type) == ["pack.triggered", "pack.completed"])
        #expect(decoded[0].payload["slug"] == "kegel-pacer")

        // Next publish should prune closed client fd without error.
        bus.publish(type: "pack.dismissed", summary: "After disconnect")
        try await Task.sleep(for: .milliseconds(100))
        #expect(bus.activeSubscriberCount == 0)
    }

    @Test("Stream client rejects insecure 0644 socket permissions")
    func clientRejectsInsecurePermissions() throws {
        let socketURL = makeSocketURL()
        let bus = OpenStageEventBus(socketURL: socketURL)
        defer {
            bus.stopListening()
            _ = Darwin.unlink(socketURL.path)
        }

        try bus.startListening()
        _ = Darwin.chmod(socketURL.path, 0o644)

        let client = OpenStageEventStreamClient(socketURL: socketURL)
        #expect(throws: OpenStageEventBusError.self) {
            try client.stream(maxEvents: 1, timeoutSeconds: 1, onLine: { _ in })
        }
    }
}
