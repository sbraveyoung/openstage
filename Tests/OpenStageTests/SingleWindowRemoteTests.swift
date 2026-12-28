import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import Network
import os
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

@Suite("Feature 006 Wave A + Wave B — Single-Window Phone Remote Tests")
@MainActor
struct SingleWindowRemoteTests {
    private final class ClockBox: @unchecked Sendable {
        var now: Date
        init(_ date: Date) { self.now = date }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(15),
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }

    private func makeFixture(
        initialConfig: RemoteWindowControlConfigRecord = .default,
        eligibleWindows: [EligibleWindowDescriptor] = [
            EligibleWindowDescriptor(windowID: 101, appName: "Notes", title: "Daily Plan", width: 900, height: 700, isFrontmost: true),
            EligibleWindowDescriptor(windowID: 202, appName: "TextEdit", title: "Scratch", width: 800, height: 600, isFrontmost: false)
        ],
        stageMap: [UInt32: Set<UUID>] = [:],
        bundleMap: [UInt32: String] = [101: "com.apple.Notes", 202: "com.apple.TextEdit"],
        screenRecording: Bool = true,
        accessibility: Bool = true,
        idleTimeoutOverrideSeconds: TimeInterval? = nil,
        webServer: (any RemoteWindowWebServing)? = nil,
        captureProvider: (any SingleWindowCaptureProviding)? = nil,
        inputInjector: (any RemoteInputInjecting)? = nil,
        windowContextMap: [UInt32: RemoteTargetWindowContext] = [
            101: RemoteTargetWindowContext(windowID: 101, pid: 1010, frame: CGRect(x: 100, y: 120, width: 900, height: 700)),
            202: RemoteTargetWindowContext(windowID: 202, pid: 2020, frame: CGRect(x: 1100, y: 140, width: 800, height: 600))
        ],
        windowContextProviderOverride: (@MainActor (UInt32) -> RemoteTargetWindowContext?)? = nil
    ) throws -> (
        manager: SingleWindowRemoteManager,
        store: InMemoryRemoteWindowControlStore,
        secrets: InMemorySecretStore,
        auth: RemotePairingAuthManager,
        capture: NoOpSingleWindowCaptureProvider,
        server: NoOpRemoteWindowWebServer,
        injector: NoOpRemoteInputInjector,
        clock: ClockBox
    ) {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_766_400_000))
        let store = InMemoryRemoteWindowControlStore(initial: initialConfig)
        let secrets = InMemorySecretStore()
        let auth = RemotePairingAuthManager(secretStore: secrets, now: { clock.now })
        let capture = (captureProvider as? NoOpSingleWindowCaptureProvider) ?? NoOpSingleWindowCaptureProvider()
        let server = (webServer as? NoOpRemoteWindowWebServer) ?? NoOpRemoteWindowWebServer()
        let injector = (inputInjector as? NoOpRemoteInputInjector) ?? NoOpRemoteInputInjector()
        let manager = SingleWindowRemoteManager(
            store: store,
            authManager: auth,
            captureProvider: captureProvider ?? capture,
            webServer: webServer ?? server,
            inputInjector: inputInjector ?? injector,
            eligibleWindowsProvider: { eligibleWindows },
            windowStageIDsProvider: { stageMap[$0] ?? [] },
            windowBundleIDProvider: { bundleMap[$0] },
            windowContextProvider: windowContextProviderOverride ?? { windowContextMap[$0] },
            screenRecordingPermissionProvider: { screenRecording },
            accessibilityPermissionProvider: { accessibility },
            idleTimeoutOverrideSeconds: idleTimeoutOverrideSeconds,
            now: { clock.now }
        )
        return (manager, store, secrets, auth, capture, server, injector, clock)
    }

    // MARK: - DTO Clamping & Store Quarantine

    @Test("DTO defaults are strictly disabled and constrained fields clamp/sanitize cleanly")
    func dtoDefaultsAndClamping() throws {
        let defaults = RemoteWindowControlConfigRecord.default
        #expect(defaults.schemaVersion == 1)
        #expect(defaults.enabled == false)
        #expect(defaults.preferredPort == 18451)
        #expect(defaults.registerWithDevgate == true)
        #expect(defaults.serviceName == "winremote")
        #expect(defaults.idleTimeoutMinutes == 15)
        #expect(defaults.qualityPreset == .auto)
        #expect(defaults.allowInputControl == true)
        #expect(defaults.excludedBundleIDs.isEmpty)

        // Clamp out-of-range fields and reject unsafe service names
        let clampedLow = RemoteWindowControlConfigRecord(
            enabled: true,
            preferredPort: 80,
            serviceName: "-bad",
            idleTimeoutMinutes: 0,
            excludedBundleIDs: (0..<120).map { "  com.example.app\($0)  " }
        )
        #expect(clampedLow.preferredPort == 1024)
        #expect(clampedLow.serviceName == "winremote")
        #expect(clampedLow.idleTimeoutMinutes == 1)
        #expect(clampedLow.excludedBundleIDs.count == 100)

        let clampedHigh = RemoteWindowControlConfigRecord(
            preferredPort: 65535,
            serviceName: "_leading_underscore",
            idleTimeoutMinutes: 999,
            excludedBundleIDs: ["", "  ", "com.a.one", "com.a.one", "com.b.two"]
        )
        #expect(clampedHigh.preferredPort == 65500)
        #expect(clampedHigh.serviceName == "winremote")
        #expect(clampedHigh.idleTimeoutMinutes == 60)
        #expect(clampedHigh.excludedBundleIDs == ["com.a.one", "com.b.two"])

        // Service name regex ^[a-z0-9][a-z0-9_-]{0,23}$
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("winremote") == true)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("a0_b-1") == true)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("") == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("-dash") == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("_under") == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("bad/path") == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName("a.b") == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName(String(repeating: "a", count: 25)) == false)
        #expect(RemoteWindowControlConfigRecord.isValidServiceName(String(repeating: "a", count: 24)) == true)

        // Quality presets
        #expect(RemoteVideoQualityPreset.auto.maxEdgePx == 1280)
        #expect(RemoteVideoQualityPreset.auto.targetFPS == 30)
        #expect(RemoteVideoQualityPreset.auto.targetBitrateKbps == 2500)
        #expect(RemoteVideoQualityPreset.auto.jpegFallbackFPS == 3)
        #expect(RemoteVideoQualityPreset.crisp.maxEdgePx == 1600)
        #expect(RemoteVideoQualityPreset.crisp.targetBitrateKbps == 4000)
        #expect(RemoteVideoQualityPreset.dataSaver.maxEdgePx == 960)
        #expect(RemoteVideoQualityPreset.dataSaver.targetFPS == 15)
        #expect(RemoteVideoQualityPreset.dataSaver.jpegFallbackFPS == 2)

        // Forward-compatible decoding with missing fields
        let decoded = try JSONDecoder().decode(RemoteWindowControlConfigRecord.self, from: Data("{}".utf8))
        #expect(decoded == .default)
    }

    @Test("Corrupt remote-window-control.json quarantines and fails closed to enabled == false")
    func storeQuarantinesCorruptConfig() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-f006-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppSupportPaths(rootURL: root)
        try Data("{corrupt-json".utf8).write(to: paths.remoteWindowControlConfigFile)

        let store = RemoteWindowControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let loaded = store.loadConfiguration()
        #expect(loaded.value.enabled == false)
        #expect(loaded.quarantinedURL != nil)
        #expect(loaded.warning != nil)

        var updated = RemoteWindowControlConfigRecord.default
        updated.enabled = true
        updated.idleTimeoutMinutes = 30
        try store.saveConfiguration(updated)
        let reloaded = store.loadConfiguration()
        #expect(reloaded.value.enabled == true)
        #expect(reloaded.value.idleTimeoutMinutes == 30)
        #expect(reloaded.quarantinedURL == nil)
    }

    // MARK: - Auth, Keychain & Escalating Rate Limiter

    @Test("RemotePairingAuthManager stores only hashed verifier/signing key/revocation gen, rate-limits, and revokes")
    func pairingAuthRateLimitAndRevocation() throws {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_766_400_000))
        let secrets = InMemorySecretStore()
        let auth = RemotePairingAuthManager(secretStore: secrets, sessionTTLSeconds: 3600, now: { clock.now })

        let pin = try auth.ensureInitialized()
        #expect(pin.count == 6)
        #expect(pin.allSatisfy { $0.isNumber })

        // Keychain holds salt, SHA-256 hash, signing key, revocation gen — never the raw PIN string
        #expect((try secrets.loadSecret(account: RemotePairingAuthManager.pinSaltAccount))?.count == 16)
        #expect((try secrets.loadSecret(account: RemotePairingAuthManager.pinHashAccount))?.count == 32)
        #expect((try secrets.loadSecret(account: RemotePairingAuthManager.signingKeyAccount))?.count == 32)
        #expect(secrets.hasSecret(account: RemotePairingAuthManager.revocationGenAccount))
        let storedHash = try secrets.loadSecret(account: RemotePairingAuthManager.pinHashAccount)
        #expect(storedHash?.count == 32)
        #expect(storedHash != Data(pin.utf8))

        // Wrong PINs 1...4 -> immediate invalidPIN
        let wrongPIN = pin == "000000" ? "111111" : "000000"
        for attempt in 1...4 {
            #expect(auth.verifyPINAndIssueSession(wrongPIN) == .invalidPIN)
            #expect(auth.rateLimiterState().consecutiveFailures == attempt)
        }
        // Failure 5 -> 30s lockout
        #expect(auth.verifyPINAndIssueSession(wrongPIN) == .rateLimited(retryAfterSeconds: 30))
        #expect(auth.verifyPINAndIssueSession(pin) == .rateLimited(retryAfterSeconds: 30))

        // Advance 31s -> failure 6 -> 60s lockout
        clock.now = clock.now.addingTimeInterval(31)
        #expect(auth.verifyPINAndIssueSession(wrongPIN) == .rateLimited(retryAfterSeconds: 60))

        // Advance 61s -> failure 7 -> 300s lockout
        clock.now = clock.now.addingTimeInterval(61)
        #expect(auth.verifyPINAndIssueSession(wrongPIN) == .rateLimited(retryAfterSeconds: 300))

        // Advance 301s -> valid PIN resets counter and issues valid HMAC token
        clock.now = clock.now.addingTimeInterval(301)
        guard case let .matched(token) = auth.verifyPINAndIssueSession(pin) else {
            Issue.record("Expected valid pairing token after cooldown")
            return
        }
        #expect(auth.rateLimiterState().consecutiveFailures == 0)
        #expect(auth.verifySessionToken(token) == true)

        // Tampered token or missing token rejected
        #expect(auth.verifySessionToken(nil) == false)
        #expect(auth.verifySessionToken(token + "x") == false)
        let midIdx = token.index(token.startIndex, offsetBy: token.count / 2)
        let replacementChar: Character = (token[midIdx] == "A") ? "B" : (token[midIdx] == "." ? "X" : "A")
        var tamperedChars = Array(token)
        tamperedChars[token.distance(from: token.startIndex, to: midIdx)] = replacementChar
        let tampered = String(tamperedChars)
        #expect(auth.verifySessionToken(tampered) == false)

        // Revocation invalidates prior valid token immediately
        try auth.revokeAllSessions()
        #expect(auth.verifySessionToken(token) == false)

        // Rotate PIN issues a new session cleanly and resets old token
        let newPIN = try auth.rotatePIN()
        #expect(newPIN.count == 6)
        guard case let .matched(token2) = auth.verifyPINAndIssueSession(newPIN) else {
            Issue.record("Expected token for rotated PIN")
            return
        }
        #expect(auth.verifySessionToken(token2) == true)

        // Safe recovery clears PIN verifier & invalidates token
        try auth.clearForSafeRecovery()
        #expect(auth.currentPairingPIN() == nil)
        #expect(auth.verifySessionToken(token2) == false)
        #expect(secrets.hasSecret(account: RemotePairingAuthManager.pinHashAccount) == false)
    }

    // MARK: - Wire Codecs (Binary 12B, RFC 6455 WS, HTTP Security Headers & PWA)

    @Test("RemoteBinaryFrameCodec round-trips 12-byte big-endian envelope for H.264 IDR/Delta/JPEG")
    func binaryFrameCodecRoundTrip() {
        let payload = Data([0x00, 0x00, 0x00, 0x05, 0x65, 0x88, 0x84, 0x21, 0xA0])
        for type in [RemoteBinaryFrameType.h264Keyframe, .h264Delta, .jpegFrame] {
            let frame = RemoteBinaryFrame(type: type, flags: 0, timestampUs: 0x0102_0304_0506_0708, payload: payload)
            let encoded = RemoteBinaryFrameCodec.encode(frame)
            #expect(encoded.count == 12 + payload.count)
            #expect(encoded[0] == type.rawValue)
            #expect(encoded[1] == 0)
            #expect(encoded[2] == 0 && encoded[3] == 0)
            let decoded = RemoteBinaryFrameCodec.decode(encoded)
            #expect(decoded == frame)
        }
        #expect(RemoteBinaryFrameCodec.decode(Data([0x01, 0x00])) == nil)
        #expect(RemoteBinaryFrameCodec.decode(Data(repeating: 0xFF, count: 16)) == nil)
    }

    @Test("RemoteWebSocketCodec verifies RFC 6455 accept vector, masking, size bounds, and close codes")
    func webSocketCodecRFC6455() {
        // RFC 6455 Section 1.3 canonical test vector
        let accept = RemoteWebSocketCodec.computeAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        #expect(accept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        // Masked client text frame decodes cleanly
        let msg = Data(#"{"type":"ping","ts":123}"#.utf8)
        let maskedFrame = RemoteWebSocketCodec.encodeClientMaskedFrame(
            opcode: .text,
            payload: msg,
            mask: [0x37, 0xFA, 0x21, 0x3D]
        )
        let decoded = RemoteWebSocketCodec.decodeClientFrame(from: maskedFrame)
        guard case let .frame(frame, consumed) = decoded else {
            Issue.record("Expected decoded frame, got \(decoded)")
            return
        }
        #expect(consumed == maskedFrame.count)
        #expect(frame.opcode == .text)
        #expect(frame.payload == msg)

        // Unmasked client frame rejected with 1002 protocol error
        let unmasked = RemoteWebSocketCodec.encodeServerFrame(opcode: .text, payload: msg)
        let unmaskedResult = RemoteWebSocketCodec.decodeClientFrame(from: unmasked)
        guard case let .error(code, _) = unmaskedResult else {
            Issue.record("Expected protocol error for unmasked client frame")
            return
        }
        #expect(code == .protocolError)

        // Oversized client payload > 8192B rejected with 1009 messageTooBig
        let oversized = RemoteWebSocketCodec.encodeClientMaskedFrame(
            opcode: .text,
            payload: Data(repeating: 0x41, count: RemoteWebSocketCodec.maxClientMessageBytes + 1),
            mask: [1, 2, 3, 4]
        )
        let bigResult = RemoteWebSocketCodec.decodeClientFrame(from: oversized)
        guard case let .error(bigCode, _) = bigResult else {
            Issue.record("Expected messageTooBig error")
            return
        }
        #expect(bigCode == .messageTooBig)

        // Custom close frames 4401 / 4403 / 4409 encode cleanly
        for closeCode in [RemoteWebSocketCloseCode.unauthorized, .curfewLocked, .replaced] {
            let closeBytes = RemoteWebSocketCodec.encodeCloseFrame(code: closeCode.rawValue, reason: "test")
            #expect(closeBytes[0] == 0x88)
            let decodedCode = (UInt16(closeBytes[2]) << 8) | UInt16(closeBytes[3])
            #expect(decodedCode == closeCode.rawValue)
        }

        // RFC 6455 §5.5: fragmented control frame (FIN=0) rejected with 1002
        var fragPing = Data([0x09, 0x80, 1, 2, 3, 4])
        if case let .error(code, _) = RemoteWebSocketCodec.decodeClientFrame(from: fragPing) {
            #expect(code == .protocolError)
        } else {
            Issue.record("Expected protocolError for fragmented ping")
        }
        fragPing.removeAll()

        // Oversized control frame (> 125B) rejected with 1002
        let bigPing = RemoteWebSocketCodec.encodeClientMaskedFrame(
            opcode: .ping,
            payload: Data(repeating: 0x01, count: 126),
            mask: [1, 2, 3, 4]
        )
        if case let .error(code, _) = RemoteWebSocketCodec.decodeClientFrame(from: bigPing) {
            #expect(code == .protocolError)
        } else {
            Issue.record("Expected protocolError for oversized ping")
        }

        // Fragmented data frame (FIN=0) and continuation frame rejected with 1002
        let fragText = Data([0x01, 0x81, 1, 2, 3, 4, UInt8(0x41) ^ 1])
        if case let .error(code, _) = RemoteWebSocketCodec.decodeClientFrame(from: fragText) {
            #expect(code == .protocolError)
        } else {
            Issue.record("Expected protocolError for fragmented text frame")
        }
        let contFrame = RemoteWebSocketCodec.encodeClientMaskedFrame(opcode: .continuation, payload: Data("x".utf8), mask: [1, 2, 3, 4])
        if case let .error(code, _) = RemoteWebSocketCodec.decodeClientFrame(from: contFrame) {
            #expect(code == .protocolError)
        } else {
            Issue.record("Expected protocolError for continuation frame")
        }
    }

    @Test("RemoteWindowHTTPCodec enforces security headers, zero XSS sinks, relative paths, auth, and curfew 403")
    func httpCodecSecurityAndCurfew() {
        let unlocked = RemoteCurfewLockState.unlocked
        let locked = RemoteCurfewLockState(
            isLocked: true,
            phaseLabelZH: "睡眠门禁",
            phaseLabelEN: "Sleep Curfew",
            endsAtISO8601: "2026-12-23T07:00:00Z",
            lockedStageIDs: []
        )

        func makeCtx(
            curfew: RemoteCurfewLockState = unlocked,
            authed: Bool = false,
            pairOutcome: RemoteWindowAuthOutcome = .paired(sessionToken: "tok123"),
            https: Bool = true,
            cookiePath: String = "/svc/winremote/"
        ) -> RemoteWindowHTTPContext {
            RemoteWindowHTTPContext(
                curfewState: curfew,
                isAuthenticated: authed,
                cooldownSeconds: 0,
                isHTTPSForwarded: https,
                cookiePath: cookiePath,
                onPair: { _ in pairOutcome },
                onLogout: {},
                onListWindows: {
                    ([EligibleWindowDescriptor(windowID: 1, appName: "Notes", title: "Hi", width: 800, height: 600, isFrontmost: true)], true)
                }
            )
        }

        // PWA HTML security check: zero XSS sinks, relative paths, zero CDN refs
        let getRoot = RemoteHTTPRequest(method: "GET", path: "/", query: nil, headers: [:], body: Data())
        let rootResp = RemoteWindowHTTPCodec.handle(request: getRoot, context: makeCtx())
        #expect(rootResp.statusCode == 200)
        #expect(rootResp.headers["Cache-Control"] == "no-store")
        #expect(rootResp.headers["X-Content-Type-Options"] == "nosniff")
        #expect(rootResp.headers["Referrer-Policy"] == "no-referrer")
        #expect(rootResp.headers["Content-Security-Policy"]?.contains("default-src 'none'") == true)
        let html = String(data: rootResp.body, encoding: .utf8) ?? ""
        #expect(!html.contains("innerHTML"))
        #expect(!html.contains("outerHTML"))
        #expect(!html.contains("document.write"))
        #expect(!html.contains("https://cdn"))
        #expect(html.contains("./api/"))
        #expect(html.contains("./manifest.json"))
        #expect(html.contains("document.visibilityState === 'visible'"))

        // Manifest relative start_url
        let manifestResp = RemoteWindowHTTPCodec.handle(
            request: RemoteHTTPRequest(method: "GET", path: "/manifest.json", query: nil, headers: [:], body: Data()),
            context: makeCtx()
        )
        #expect(manifestResp.statusCode == 200)
        #expect((String(data: manifestResp.body, encoding: .utf8) ?? "").contains("\"start_url\":\"./\""))

        // Oversized pairing body > 256B rejected
        let bigPair = RemoteHTTPRequest(
            method: "POST",
            path: "/api/pair",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data(repeating: 0x61, count: 257)
        )
        let bigPairResp = RemoteWindowHTTPCodec.handle(request: bigPair, context: makeCtx())
        #expect(bigPairResp.statusCode == 413)

        // Valid pairing sets RFC 6265 absolute Path=/svc/winremote/ (or Path=/) cookie with HttpOnly; Secure; SameSite=Strict
        let pairReq = RemoteHTTPRequest(
            method: "POST",
            path: "/api/pair",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data(#"{"pin":"123456"}"#.utf8)
        )
        let pairResp = RemoteWindowHTTPCodec.handle(request: pairReq, context: makeCtx())
        #expect(pairResp.statusCode == 200)
        let cookie = pairResp.headers["Set-Cookie"] ?? ""
        #expect(cookie.contains("HttpOnly"))
        #expect(cookie.contains("Secure"))
        #expect(cookie.contains("SameSite=Strict"))
        #expect(cookie.contains("Path=/svc/winremote/"))
        #expect(!cookie.contains("Path=./"))
        // Ensure unsafe cookie paths sanitize safely to "/"
        #expect(RemoteWindowHTTPCodec.sanitizeCookiePath("../bad;Inject=1") == "/")
        #expect(RemoteWindowHTTPCodec.sanitizeCookiePath("/svc/winremote") == "/svc/winremote/")

        // Early 413 error helper includes all required security headers
        let early413 = RemoteWindowHTTPCodec.makeErrorResponse(status: 413, reason: "Payload Too Large", errorCode: "body_too_large")
        #expect(early413.statusCode == 413)
        #expect(early413.headers["Cache-Control"] == "no-store")
        #expect(early413.headers["X-Content-Type-Options"] == "nosniff")
        #expect(early413.headers["Referrer-Policy"] == "no-referrer")
        #expect(early413.headers["Content-Security-Policy"]?.contains("default-src 'none'") == true)

        // Rate limited -> 429 + Retry-After
        let rateResp = RemoteWindowHTTPCodec.handle(
            request: pairReq,
            context: makeCtx(pairOutcome: .rateLimited(retryAfterSeconds: 30))
        )
        #expect(rateResp.statusCode == 429)
        #expect(rateResp.headers["Retry-After"] == "30")

        // Unauthenticated /api/windows -> 401
        let listReq = RemoteHTTPRequest(method: "GET", path: "/api/windows", query: nil, headers: [:], body: Data())
        #expect(RemoteWindowHTTPCodec.handle(request: listReq, context: makeCtx(authed: false)).statusCode == 401)
        #expect(RemoteWindowHTTPCodec.handle(request: listReq, context: makeCtx(authed: true)).statusCode == 200)

        // Unauthenticated POST /api/logout must NOT call onLogout (prevents DoS revocation)
        let logoutCalled = OSAllocatedUnfairLock(initialState: false)
        let logoutReq = RemoteHTTPRequest(method: "POST", path: "/api/logout", query: nil, headers: [:], body: Data())
        let unauthLogoutCtx = RemoteWindowHTTPContext(
            curfewState: unlocked,
            isAuthenticated: false,
            cooldownSeconds: 0,
            isHTTPSForwarded: true,
            onPair: { _ in .invalidPIN(cooldownSeconds: 0) },
            onLogout: { logoutCalled.withLock { $0 = true } },
            onListWindows: { ([], false) }
        )
        #expect(RemoteWindowHTTPCodec.handle(request: logoutReq, context: unauthLogoutCtx).statusCode == 200)
        #expect(logoutCalled.withLock { $0 } == false)

        let authLogoutCtx = RemoteWindowHTTPContext(
            curfewState: unlocked,
            isAuthenticated: true,
            cooldownSeconds: 0,
            isHTTPSForwarded: true,
            onPair: { _ in .invalidPIN(cooldownSeconds: 0) },
            onLogout: { logoutCalled.withLock { $0 = true } },
            onListWindows: { ([], false) }
        )
        #expect(RemoteWindowHTTPCodec.handle(request: logoutReq, context: authLogoutCtx).statusCode == 200)
        #expect(logoutCalled.withLock { $0 } == true)

        // Curfew locked -> 403 on /api/pair, /api/windows, and /ws
        #expect(RemoteWindowHTTPCodec.handle(request: pairReq, context: makeCtx(curfew: locked)).statusCode == 403)
        #expect(RemoteWindowHTTPCodec.handle(request: listReq, context: makeCtx(curfew: locked, authed: true)).statusCode == 403)
        let wsReq = RemoteHTTPRequest(
            method: "GET",
            path: "/ws",
            query: nil,
            headers: ["upgrade": "websocket", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ=="],
            body: Data()
        )
        #expect(RemoteWindowHTTPCodec.handle(request: wsReq, context: makeCtx(curfew: locked, authed: true)).statusCode == 403)
        #expect(RemoteWindowHTTPCodec.handle(request: wsReq, context: makeCtx(curfew: unlocked, authed: false)).statusCode == 401)
    }

    // MARK: - Live Loopback TCP HTTP + RFC 6455 WebSocket Integration

    @Test("LiveRemoteWindowWebServer binds loopback, pairs via cookie, upgrades WS, streams binary frame, and preempts prior client with 4409")
    func liveLoopbackServerAuthAndWebSocketPreemption() async throws {
        let server = LiveRemoteWindowWebServer(registrar: NoOpDevgateRouteRegistrar())
        let secrets = InMemorySecretStore()
        let auth = RemotePairingAuthManager(secretStore: secrets)
        let pin = try auth.ensureInitialized()
        let connectedCount = OSAllocatedUnfairLock(initialState: 0)

        let callbacks = RemoteWindowWebServerCallbacks(
            curfewState: { .unlocked },
            cooldownSeconds: { auth.currentCooldownSeconds() },
            verifySessionCookie: { auth.verifySessionToken($0) },
            pairWithPIN: { candidate in
                switch auth.verifyPINAndIssueSession(candidate) {
                case let .matched(tok): return .paired(sessionToken: tok)
                case .invalidPIN: return .invalidPIN(cooldownSeconds: auth.currentCooldownSeconds())
                case let .rateLimited(secs): return .rateLimited(retryAfterSeconds: secs)
                }
            },
            logout: { try? auth.revokeAllSessions() },
            listEligibleWindows: {
                ([EligibleWindowDescriptor(windowID: 7, appName: "Notes", title: "Live", width: 800, height: 600, isFrontmost: true)], true)
            },
            onClientConnected: { connectedCount.withLock { $0 += 1 } },
            onClientDisconnected: {},
            onClientTextMessage: { _ in }
        )

        let preferred: UInt16 = UInt16.random(in: 24000...32000)
        let startState = await server.start(
            preferredPort: preferred,
            registerWithDevgate: false,
            serviceName: "winremote",
            callbacks: callbacks
        )
        guard case let .running(port, _, _, _) = startState else {
            Issue.record("Expected live server running, got \(startState)")
            return
        }
        defer {
            Task { await server.stop() }
        }

        // 1. Pair via real HTTP POST over loopback
        let pairBody = Data("{\"pin\":\"\(pin)\"}".utf8)
        let pairRequest = [
            "POST /api/pair HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Content-Length: \(pairBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let pairResponseData = try await sendLoopbackTCP(port: port, payload: Data(pairRequest.utf8) + pairBody)
        let pairResponseText = String(data: pairResponseData, encoding: .utf8) ?? ""
        #expect(pairResponseText.contains("200 OK"))
        guard let cookieLine = pairResponseText
            .components(separatedBy: "\r\n")
            .first(where: { $0.lowercased().hasPrefix("set-cookie:") }),
              let cookiePair = cookieLine.dropFirst("set-cookie:".count).trimmingCharacters(in: .whitespaces).split(separator: ";").first else {
            Issue.record("Missing Set-Cookie header in \(pairResponseText)")
            return
        }
        #expect(cookieLine.contains("Path=/"))
        #expect(!cookieLine.contains("Path=./"))
        let cookieHeader = String(cookiePair)

        // 2. Open WebSocket #1 over loopback TCP
        let wsConn1 = try await openLoopbackConnection(port: port)
        defer { wsConn1.cancel() }
        let hs1 = [
            "GET /ws HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version: 13",
            "Cookie: \(cookieHeader)",
            "",
            ""
        ].joined(separator: "\r\n")
        try await sendAll(wsConn1, data: Data(hs1.utf8))
        let hs1Reply = try await receiveSome(wsConn1, maxLength: 4096)
        let hs1Text = String(data: hs1Reply, encoding: .utf8) ?? ""
        #expect(hs1Text.contains("101 Switching Protocols"))
        #expect(hs1Text.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))

        // Send a binary keyframe and confirm client receives it
        let sampleFrame = RemoteBinaryFrame(type: .h264Keyframe, flags: 0, timestampUs: 999, payload: Data([0xAA, 0xBB]))
        server.sendBinaryFrame(sampleFrame)
        let ws1Bin = try await receiveSome(wsConn1, maxLength: 1024)
        #expect(ws1Bin.first == 0x82) // FIN + binary opcode

        // 3. Open WebSocket #2 -> preempts WebSocket #1 with close code 4409
        let wsConn2 = try await openLoopbackConnection(port: port)
        defer { wsConn2.cancel() }
        try await sendAll(wsConn2, data: Data(hs1.utf8))
        let hs2Reply = try await receiveSome(wsConn2, maxLength: 4096)
        #expect((String(data: hs2Reply, encoding: .utf8) ?? "").contains("101 Switching Protocols"))

        let closeReply = try await receiveSome(wsConn1, maxLength: 256)
        #expect(closeReply.count >= 4)
        #expect(closeReply[0] == 0x88)
        let closeCode = (UInt16(closeReply[2]) << 8) | UInt16(closeReply[3])
        #expect(closeCode == RemoteWebSocketCloseCode.replaced.rawValue)
        #expect(connectedCount.withLock { $0 } == 2)

        await server.stop()
    }

    // MARK: - SingleWindowRemoteManager Lifecycle, Eligibility, Curfew & Recovery

    @Test("Default-off manager starts zero servers, handles enable/view/disconnect/revoke/curfew/Dry-Run/Exercise/permissions/idle")
    func managerLifecycleCurfewAndPermissions() async throws {
        let lockedStage = UUID()
        let freeStage = UUID()
        let fixture = try makeFixture(
            eligibleWindows: [
                EligibleWindowDescriptor(windowID: 1, appName: "WorkApp", title: "Secret", width: 900, height: 700, isFrontmost: false),
                EligibleWindowDescriptor(windowID: 2, appName: "Notes", title: "Rest", width: 800, height: 600, isFrontmost: true),
                EligibleWindowDescriptor(windowID: 3, appName: "OpenStage", title: "Curfew", width: 800, height: 600, isFrontmost: false),
                EligibleWindowDescriptor(windowID: 4, appName: "Tiny", title: "Bar", width: 40, height: 20, isFrontmost: false),
                EligibleWindowDescriptor(windowID: 5, appName: "Shared", title: "Both", width: 900, height: 700, isFrontmost: false)
            ],
            stageMap: [1: [lockedStage], 2: [freeStage], 5: [freeStage, lockedStage]],
            bundleMap: [1: "com.work.app", 2: "com.apple.Notes", 3: "com.openstage.macos", 4: "com.tiny.helper", 5: "com.shared.app"],
            idleTimeoutOverrideSeconds: 0.45
        )

        // Default-off
        await fixture.manager.start()
        #expect(fixture.manager.status.phase == .disabled)
        #expect(fixture.server.startCount == 0)
        #expect(fixture.capture.startCount == 0)

        // Enable -> ready, PIN created
        try await fixture.manager.setEnabled(true)
        #expect(fixture.manager.status.phase == .ready)
        #expect(fixture.server.startCount == 1)
        let pin = fixture.manager.activePairingPIN
        #expect(pin?.count == 6)

        // Exercise break locks only lockedStage windows; OpenStage self & tiny windows excluded always
        fixture.manager.syncCurfewPolicy(
            RemoteCurfewLockState(
                isLocked: false,
                phaseLabelZH: "下午运动",
                phaseLabelEN: "Exercise",
                endsAtISO8601: nil,
                lockedStageIDs: [lockedStage]
            )
        )
        let filtered = fixture.manager.eligibleWindows()
        #expect(filtered.map(\.windowID) == [2])

        // Client selects eligible window -> starts capture & transitions to streaming
        fixture.server.simulateClientConnected()
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        await waitUntil {
            fixture.manager.status.phase == .streaming
                && fixture.capture.activeWindowID == 2
        }
        #expect(fixture.capture.startCount == 1)
        #expect(fixture.capture.activeWindowID == 2)
        #expect(fixture.manager.status.phase == .streaming)
        #expect(fixture.manager.status.isInteractive == true)
        #expect(fixture.server.sentTextMessages.contains { $0.contains(#""type":"windowMeta""#) && $0.contains(#""windowID":2"#) })

        // requestKeyframe is rate-limited to <= 2 req/sec
        let kfBefore = fixture.capture.keyframeRequestCount
        fixture.manager.handleClientMessage(#"{"type":"requestKeyframe"}"#)
        fixture.manager.handleClientMessage(#"{"type":"requestKeyframe"}"#)
        fixture.manager.handleClientMessage(#"{"type":"requestKeyframe"}"#)
        #expect(fixture.capture.keyframeRequestCount == kfBefore + 1)

        // Attempting to select locked-stage window is ignored
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":1}"#)
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.capture.activeWindowID == 2)

        // Idle timeout stops capture cleanly
        await waitUntil(timeout: .seconds(3)) {
            fixture.capture.stopCount >= 1 && fixture.manager.status.phase == .ready
        }
        #expect(fixture.capture.stopCount >= 1)
        #expect(fixture.manager.status.phase == .ready)

        // Re-select window, then Sleep Strict Curfew -> immediate 4403 + stop capture + .curfewLocked
        fixture.server.simulateClientConnected()
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        await waitUntil { fixture.manager.status.phase == .streaming }
        let stopsBeforeCurfew = fixture.capture.stopCount
        fixture.manager.syncCurfewPolicy(
            RemoteCurfewLockState(
                isLocked: true,
                phaseLabelZH: "睡眠门禁",
                phaseLabelEN: "Sleep Curfew",
                endsAtISO8601: "2026-12-23T07:00:00Z",
                lockedStageIDs: []
            )
        )
        await waitUntil {
            fixture.manager.status.phase == .curfewLocked
                && fixture.capture.stopCount > stopsBeforeCurfew
        }
        #expect(fixture.manager.status.phase == .curfewLocked)
        #expect(fixture.capture.stopCount > stopsBeforeCurfew)
        #expect(fixture.server.lastCloseCode == RemoteWebSocketCloseCode.curfewLocked.rawValue)
        #expect(fixture.manager.eligibleWindows().isEmpty)

        // Curfew lifts -> back to .ready
        fixture.manager.syncCurfewPolicy(.unlocked)
        #expect(fixture.manager.status.phase == .ready)

        // Disconnect & Revoke closes 4401 and invalidates BOTH prior session token AND prior PIN
        guard case let .matched(tok) = fixture.auth.verifyPINAndIssueSession(pin!) else {
            Issue.record("Expected valid token")
            return
        }
        #expect(fixture.auth.verifySessionToken(tok) == true)
        await fixture.manager.disconnectAndRevoke()
        #expect(fixture.server.lastCloseCode == RemoteWebSocketCloseCode.unauthorized.rawValue)
        #expect(fixture.auth.verifySessionToken(tok) == false)
        if let rotatedPIN = fixture.manager.activePairingPIN, rotatedPIN != pin {
            #expect(fixture.auth.verifyPINAndIssueSession(pin!) == .invalidPIN)
        }

        // System lock pauses active stream, blocks selectWindow/setMode, and unlock resumes connected client to .ready
        fixture.server.simulateClientConnected()
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        await waitUntil {
            fixture.manager.status.phase == .streaming
                && fixture.manager.status.activeWindowID == 2
        }
        await fixture.manager.handleSystemLifecycleEvent(.screenLocked)
        #expect(fixture.manager.status.phase == .paused(reason: "screenLocked"))
        #expect(fixture.manager.status.activeWindowID == nil)
        #expect(fixture.manager.eligibleWindows().isEmpty)
        let startsWhileLocked = fixture.capture.startCount
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        fixture.manager.handleClientMessage(#"{"type":"setMode","mode":"jpeg"}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fixture.capture.startCount == startsWhileLocked)

        await fixture.manager.handleSystemLifecycleEvent(.screenUnlocked)
        #expect(fixture.manager.status.phase == .ready)
        // Curfew was lifted earlier to .unlocked, so 1, 2, and 5 are eligible while 3 (OpenStage) and 4 (tiny) stay excluded.
        #expect(fixture.manager.eligibleWindows().map(\.windowID) == [1, 2, 5])

        // JPEG mode preference resets cleanly after disconnect
        let startsBeforeJPEG = fixture.capture.startCount
        fixture.manager.handleClientMessage(#"{"type":"setMode","mode":"jpeg"}"#)
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        await waitUntil {
            fixture.capture.startCount > startsBeforeJPEG
                && fixture.manager.status.phase == .streaming
        }
        #expect(fixture.capture.lastPreferJPEG == true)
        fixture.server.simulateClientDisconnected()
        await waitUntil {
            fixture.manager.status.phase == .ready
                && fixture.manager.status.activeWindowID == nil
        }
        let startsBeforeReconnect = fixture.capture.startCount
        fixture.server.simulateClientConnected()
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":2}"#)
        await waitUntil {
            fixture.capture.startCount > startsBeforeReconnect
                && fixture.manager.status.phase == .streaming
        }
        #expect(fixture.capture.lastPreferJPEG == false)

        // Safe Recovery disables, clears PIN, stops server
        await fixture.manager.performSafeRecovery()
        #expect(fixture.manager.configuration.enabled == false)
        #expect(fixture.manager.status.phase == .disabled)
        #expect(fixture.manager.activePairingPIN == nil)
        #expect(fixture.server.stopCount >= 1)
    }

    @Test("Stale capture event from a previous window cannot wipe a newly selected window")
    func staleCaptureEventDoesNotClobberNewWindow() async throws {
        final class MultiEventCapture: SingleWindowCaptureProviding, @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[UInt32: @Sendable (RemoteCaptureEvent) -> Void]>(initialState: [:])
            func startCapture(
                windowID: UInt32,
                preset: RemoteVideoQualityPreset,
                preferJPEG: Bool,
                onEvent: @escaping @Sendable (RemoteCaptureEvent) -> Void
            ) async -> Result<Void, SingleWindowCaptureError> {
                lock.withLock { $0[windowID] = onEvent }
                return .success(())
            }
            func stopCapture() async {}
            func requestKeyframe() {}
            func applyAdaptiveQualityTier(_ tier: RemoteAdaptiveQualityTier) {}
            func emit(windowID: UInt32, event: RemoteCaptureEvent) {
                let handler = lock.withLock { $0[windowID] }
                handler?(event)
            }
        }

        let multiCapture = MultiEventCapture()
        let fixture = try makeFixture(captureProvider: multiCapture)
        try await fixture.manager.setEnabled(true)
        fixture.server.simulateClientConnected()
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fixture.manager.status.activeWindowID == 101)

        // Switch rapidly to window 202, then emit stale windowClosed from window 101
        fixture.manager.handleClientMessage(#"{"type":"selectWindow","windowID":202}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fixture.manager.status.activeWindowID == 202)
        multiCapture.emit(windowID: 101, event: .windowClosed)
        try await Task.sleep(for: .milliseconds(30))
        #expect(fixture.manager.status.activeWindowID == 202)
        #expect(fixture.manager.status.phase == .streaming)
    }

    @Test("Concurrent performSafeRecovery() during slow server start() leaves manager disabled and stops late server")
    func concurrentStartVsSafeRecoveryRaceSafety() async throws {
        final class SlowStartServer: RemoteWindowWebServing, @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock(initialState: (stopCount: 0, didStart: false))
            var currentState: RemoteWindowServerState { .stopped }
            var stopCount: Int { lock.withLock { $0.stopCount } }

            func start(
                preferredPort: UInt16,
                registerWithDevgate: Bool,
                serviceName: String,
                callbacks: RemoteWindowWebServerCallbacks
            ) async -> RemoteWindowServerState {
                lock.withLock { $0.didStart = true }
                try? await Task.sleep(for: .milliseconds(80))
                return .running(
                    port: preferredPort,
                    localURL: URL(string: "http://127.0.0.1:\(preferredPort)/")!,
                    privateURL: nil,
                    warning: nil
                )
            }

            func stop() async {
                lock.withLock { $0.stopCount += 1 }
            }

            func sendTextMessage(_ json: String) {}
            func sendBinaryFrame(_ frame: RemoteBinaryFrame) {}
            func closeActiveClient(code: UInt16, reason: String) {}
        }

        let slowServer = SlowStartServer()
        let fixture = try makeFixture(webServer: slowServer)
        let enableTask = Task { @MainActor in
            try? await fixture.manager.setEnabled(true)
        }
        try await Task.sleep(for: .milliseconds(20))
        await fixture.manager.performSafeRecovery()
        await enableTask.value

        #expect(fixture.manager.configuration.enabled == false)
        #expect(fixture.manager.status.phase == .disabled)
        #expect(fixture.manager.activePairingPIN == nil)
        #expect(slowServer.stopCount >= 2)
    }

    @Test("Missing Accessibility degrades to viewOnly and missing Screen Recording fails cleanly")
    func permissionGracefulDegradation() async throws {
        // Missing Accessibility -> viewOnly (capture still starts, isInteractive == false)
        let axMissing = try makeFixture(accessibility: false)
        try await axMissing.manager.setEnabled(true)
        axMissing.server.simulateClientConnected()
        axMissing.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(axMissing.manager.status.phase == .viewOnly)
        #expect(axMissing.manager.status.isInteractive == false)

        // Missing Screen Recording -> warning surfaced, capture never crashes
        let srMissing = try makeFixture(screenRecording: false)
        try await srMissing.manager.setEnabled(true)
        srMissing.server.simulateClientConnected()
        srMissing.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(srMissing.manager.status.warning != nil)
        #expect(srMissing.capture.startCount == 0)
    }

    // MARK: - Wave B (US2 + US4): Coordinate Mapping, Input Injection, Pasteboard Guard & PWA

    @Test("Wave B: RemoteCoordinateMapper clamps bounds, handles zoom/resize/rotation/multi-display within 1pt, and rejects non-finite input")
    func waveBCoordinateMapperAccuracy() {
        let canvas = CGRect(x: 20, y: 60, width: 350, height: 280)
        // Identity corners and center
        let p0 = RemoteCoordinateMapper.normalizeViewportPoint(clientX: 20, clientY: 60, canvasRect: canvas)
        #expect(p0 == RemotePointerPoint(nx: 0, ny: 0))
        let p1 = RemoteCoordinateMapper.normalizeViewportPoint(clientX: 370, clientY: 340, canvasRect: canvas)
        #expect(p1 == RemotePointerPoint(nx: 1, ny: 1))
        let pClamped = RemoteCoordinateMapper.normalizeViewportPoint(clientX: -50, clientY: 999, canvasRect: canvas)
        #expect(pClamped == RemotePointerPoint(nx: 0, ny: 1))

        // Pinch-zoom 2x with offset (-100, -80) -> clientX=20+100=120 maps to localX=(100+100)/2=100
        let zoomed = RemoteViewportTransform(scale: 2.0, offsetX: -100, offsetY: -80)
        let pZoom = RemoteCoordinateMapper.normalizeViewportPoint(clientX: 120, clientY: 160, canvasRect: canvas, viewport: zoomed)
        #expect(pZoom != nil)
        if let pZoom {
            #expect(abs(pZoom.nx - (100.0 / 350.0)) < 0.0001)
            #expect(abs(pZoom.ny - (90.0 / 280.0)) < 0.0001)
        }

        // Secondary display with negative Y offset & resize mid-session
        let winA = CGRect(x: 2560, y: -1200, width: 1200, height: 800)
        let ptA = RemoteCoordinateMapper.mapToQuartzPoint(nx: 0.5, ny: 0.25, windowFrame: winA)
        #expect(ptA != nil)
        if let ptA {
            #expect(abs(ptA.x - (2560 + 0.5 * 1199)) <= 1.0)
            #expect(abs(ptA.y - (-1200 + 0.25 * 799)) <= 1.0)
        }
        let maxPt = RemoteCoordinateMapper.mapToQuartzPoint(nx: 1.0, ny: 1.0, windowFrame: winA)
        #expect(maxPt == CGPoint(x: winA.maxX - 1, y: winA.maxY - 1))

        // Non-finite values rejected
        #expect(RemoteCoordinateMapper.normalizeViewportPoint(clientX: .nan, clientY: 100, canvasRect: canvas) == nil)
        #expect(RemoteCoordinateMapper.mapToQuartzPoint(nx: .infinity, ny: 0.5, windowFrame: winA) == nil)
        #expect(RemoteCoordinateMapper.clampScrollDelta(.nan) == nil)
        #expect(RemoteCoordinateMapper.clampScrollDelta(5000) == 1200)
        #expect(RemoteCoordinateMapper.clampScrollDelta(-5000) == -1200)
        #expect(RemoteCoordinateMapper.clampScrollDelta(-120) == -120)
    }

    @Test("Wave B: LiveRemoteInputInjector enforces live bounds, strict 11-key allowlist, CJK <=4096B UTF-8, and changeCount-guarded pasteboard restore")
    func waveBInputInjectorAndPasteboardGuard() async {
        let target = RemoteTargetWindowContext(windowID: 555, pid: 4321, frame: CGRect(x: 100, y: 200, width: 800, height: 600))
        final class Recorder: @unchecked Sendable {
            let lock = OSAllocatedUnfairLock<(keys: [(CGKeyCode, CGEventFlags)], mouse: [(CGEventType, CGPoint, CGMouseButton, Int)], scrolls: [(CGPoint, Int32, Int32)], activated: Int)>(
                initialState: ([], [], [], 0)
            )
        }
        let rec = Recorder()
        let initialItem = RemotePasteboardItemSnapshot(entries: [
            ("public.utf8-plain-text", Data("原剪贴板内容".utf8)),
            ("public.html", Data("<b>hi</b>".utf8))
        ])
        let pb = InMemoryRemotePasteboardAdapter(initialItems: [initialItem])
        let injector = LiveRemoteInputInjector(
            accessibilityTrustedProvider: { true },
            pasteboardFactory: { pb },
            activateTargetHandler: { _ in
                rec.lock.withLock { $0.activated += 1 }
                return true
            },
            postKeyHandler: { code, flags in
                rec.lock.withLock { $0.keys.append((code, flags)) }
                return true
            },
            postMouseHandler: { type, pt, btn, count in
                rec.lock.withLock { $0.mouse.append((type, pt, btn, count)) }
                return true
            },
            postScrollHandler: { pt, dx, dy in
                rec.lock.withLock { $0.scrolls.append((pt, dx, dy)) }
                return true
            },
            pasteRestoreDelayNanoseconds: 5_000_000
        )

        // Out-of-bounds click rejected; in-bounds double click accepted
        #expect(injector.injectPointerDown(at: CGPoint(x: 99, y: 200), button: .left, clickCount: 1, target: target) == false)
        #expect(injector.injectPointerDown(at: CGPoint(x: 900, y: 200), button: .left, clickCount: 1, target: target) == false)
        #expect(injector.injectPointerDown(at: CGPoint(x: 300, y: 400), button: .left, clickCount: 5, target: target) == true)
        #expect(injector.injectPointerMove(to: CGPoint(x: 350, y: 420), draggedButton: .left, target: target) == true)
        #expect(injector.injectPointerUp(at: CGPoint(x: 350, y: 420), button: .left, clickCount: 1, target: target) == true)
        #expect(injector.injectScroll(at: CGPoint(x: 350, y: 420), dx: 4000, dy: -200, target: target) == true)

        // Strict 11-key allowlist
        #expect(RemoteAllowedKey.allCases.count == 11)
        #expect(RemoteAllowedKey(rawValue: "power") == nil)
        #expect(RemoteAllowedKey(rawValue: "commandQ") == nil)
        #expect(injector.injectKey(.escape, target: target) == true)
        #expect(injector.injectKey(.copy, target: target) == true)
        #expect(injector.injectKey(.paste, target: target) == true)
        #expect(injector.injectKey(.undo, target: target) == true)

        let snap = rec.lock.withLock { $0 }
        #expect(snap.mouse.count == 3)
        #expect(snap.mouse[0].3 == 3) // clickCount clamped to 3
        #expect(snap.mouse[1].0 == .leftMouseDragged)
        #expect(snap.scrolls.first?.1 == 1200)
        #expect(snap.scrolls.first?.2 == -200)
        #expect(snap.keys.contains { $0.0 == RemoteAllowedKey.escape.keyCode && $0.1.isEmpty })
        #expect(snap.keys.contains { $0.0 == RemoteAllowedKey.copy.keyCode && $0.1 == .maskCommand })

        // CJK text <= 4096B pastes and restores exact multi-type snapshot
        let cjk = "你好 OpenStage 远控中文输入测试 🎉"
        #expect(await injector.injectText(cjk, target: target) == true)
        #expect(pb.items == [initialItem])

        // Empty and >4096B UTF-8 rejected
        #expect(await injector.injectText("", target: target) == false)
        let tooLong = String(repeating: "中", count: 1400) // 4200 UTF-8 bytes
        #expect(await injector.injectText(tooLong, target: target) == false)

        // Concurrent user copy during paste delay must NOT be clobbered
        pb.onWritePlainText = { _ in
            pb.simulateExternalCopy("用户新复制内容")
        }
        #expect(await injector.injectText("测试不覆盖", target: target) == true)
        let currentBytes = pb.items.first?.entries.first?.data
        #expect(currentBytes == Data("用户新复制内容".utf8))

        // Adaptive quality tier math matches data-model.md
        #expect(RemoteAdaptiveQualityTier.high.resolvedMaxEdgePx(for: .auto) == 1280)
        #expect(RemoteAdaptiveQualityTier.high.resolvedTargetFPS(for: .auto) == 30)
        #expect(RemoteAdaptiveQualityTier.high.resolvedBitrateKbps(for: .auto) == 2500)
        #expect(RemoteAdaptiveQualityTier.medium.resolvedMaxEdgePx(for: .auto) == 960)
        #expect(RemoteAdaptiveQualityTier.medium.resolvedTargetFPS(for: .auto) == 15)
        #expect(RemoteAdaptiveQualityTier.medium.resolvedBitrateKbps(for: .auto) == 1200)
        #expect(RemoteAdaptiveQualityTier.low.resolvedMaxEdgePx(for: .auto) == 720)
        #expect(RemoteAdaptiveQualityTier.low.resolvedTargetFPS(for: .auto) == 10)
        #expect(RemoteAdaptiveQualityTier.low.resolvedBitrateKbps(for: .auto) == 600)
        #expect(RemoteAdaptiveQualityTier.low.resolvedBitrateKbps(for: .crisp) == 4000)
        #expect(RemoteAdaptiveQualityTier.low.resolvedBitrateKbps(for: .dataSaver) == 800)

        // Failed target activation must abort click, key, and text injection (no leakage to foreground app).
        let unfocusableCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let blockedInjector = LiveRemoteInputInjector(
            accessibilityTrustedProvider: { true },
            pasteboardFactory: { pb },
            activateTargetHandler: { _ in false },
            postKeyHandler: { _, _ in unfocusableCount.withLock { $0 += 1 }; return true },
            postMouseHandler: { _, _, _, _ in unfocusableCount.withLock { $0 += 1 }; return true },
            postScrollHandler: { _, _, _ in unfocusableCount.withLock { $0 += 1 }; return true },
            pasteRestoreDelayNanoseconds: 5_000_000
        )
        #expect(blockedInjector.injectPointerDown(at: CGPoint(x: 300, y: 400), button: .left, clickCount: 1, target: target) == false)
        #expect(blockedInjector.injectKey(.copy, target: target) == false)
        #expect(await blockedInjector.injectText("must not paste", target: target) == false)
        #expect(unfocusableCount.withLock { $0 } == 0)
    }

    @Test("Wave B: mobilePWAHTML includes interactive controls, IME guards, quick switcher, and zero XSS/CDN/fluff sinks")
    func waveBMobilePWAStructureAndHygiene() {
        let html = RemoteWindowHTTPCodec.mobilePWAHTML
        #expect(!html.contains("innerHTML"))
        #expect(!html.contains("outerHTML"))
        #expect(!html.contains("document.write"))
        #expect(!html.contains("eval("))
        #expect(!html.contains("https://"))
        #expect(!html.contains("http://"))
        #expect(html.contains("compositionstart"))
        #expect(html.contains("compositionend"))
        #expect(html.contains("windowSwitchBtn"))
        #expect(html.contains("switcherSheet"))
        #expect(html.contains("scrollModeBtn"))
        #expect(html.contains("pointerDown"))
        #expect(html.contains("pointerMove"))
        #expect(html.contains("pointerUp"))
        #expect(html.contains("'scroll'") || html.contains("\"scroll\""))
        #expect(html.contains("textInput"))
        #expect(html.contains("keyStrip"))
        #expect(html.contains("zoomResetBtn"))
        #expect(html.contains("touchcancel"))
        #expect(html.contains("cancelActiveGesture"))
        #expect(html.contains("T.active"))
        #expect(html.contains("8192"))
        #expect(html.contains("min-height: 44px"))
    }

    @Test("Wave B: Manager dispatches bounded pointer/drag/scroll/CJK text/key, blocks viewOnly/curfew/pause/ineligible, switches windows, and runs adaptive backoff")
    func waveBManagerDispatchGuardsAndAdaptiveBackoff() async throws {
        let lockedStage = UUID()
        let f = try makeFixture(
            stageMap: [101: [], 202: [lockedStage]]
        )
        try await f.manager.setEnabled(true)
        f.server.simulateClientConnected()
        f.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(f.manager.status.phase == .streaming)
        #expect(f.manager.status.activeWindowID == 101)
        #expect(f.manager.currentQualityTier == .high)

        // Pointer down -> drag move -> pointer up -> scroll -> allowlisted key -> rejected key -> CJK text
        f.manager.handleClientMessage(#"{"type":"pointerDown","nx":0.5,"ny":0.5,"button":"left","clickCount":2}"#)
        f.manager.handleClientMessage(#"{"type":"pointerMove","nx":0.75,"ny":0.5}"#)
        f.manager.handleClientMessage(#"{"type":"pointerUp","nx":0.75,"ny":0.5,"button":"left","clickCount":1}"#)
        f.manager.handleClientMessage(#"{"type":"scroll","nx":0.25,"ny":0.25,"dx":2000,"dy":-150}"#)
        f.manager.handleClientMessage(#"{"type":"key","name":"escape"}"#)
        f.manager.handleClientMessage(#"{"type":"key","name":"commandQ"}"#)
        f.manager.handleClientMessage(#"{"type":"text","value":"你好世界，远控中文输入"}"#)
        f.manager.handleClientMessage(#"{"type":"text","value":""}"#)
        try await Task.sleep(for: .milliseconds(30))

        let events = f.injector.events
        #expect(events.count == 6)
        if case let .pointerDown(pt, btn, clicks, wid) = events[0] {
            #expect(wid == 101 && btn == .left && clicks == 2)
            #expect(abs(pt.x - (100 + 0.5 * 899)) <= 1.0)
            #expect(abs(pt.y - (120 + 0.5 * 699)) <= 1.0)
        } else { Issue.record("Expected pointerDown") }
        if case let .pointerMove(_, draggedBtn, _) = events[1] {
            #expect(draggedBtn == .left)
        } else { Issue.record("Expected dragged pointerMove") }
        if case let .scroll(_, dx, dy, _) = events[3] {
            #expect(dx == 1200 && dy == -150)
        } else { Issue.record("Expected clamped scroll") }
        if case let .key(k, _) = events[4] {
            #expect(k == .escape)
        } else { Issue.record("Expected escape key") }
        if case let .text(txt, _) = events[5] {
            #expect(txt == "你好世界，远控中文输入")
        } else { Issue.record("Expected CJK text event") }

        // Adaptive backoff: .auto steps .high -> .medium -> .low and recovers .low -> .medium -> .high
        f.server.simulateVideoBackpressure(droppedFrames: 3)
        try await Task.sleep(for: .milliseconds(25))
        #expect(f.manager.currentQualityTier == .medium)
        f.clock.now = f.clock.now.addingTimeInterval(3.5)
        f.server.simulateVideoBackpressure(droppedFrames: 3)
        try await Task.sleep(for: .milliseconds(25))
        #expect(f.manager.currentQualityTier == .low)
        #expect(f.capture.appliedQualityTiers == [.medium, .low])

        // Recovery after >=10s clean stream via ping
        f.clock.now = f.clock.now.addingTimeInterval(10.5)
        f.manager.handleClientMessage(#"{"type":"ping","ts":123}"#)
        #expect(f.manager.currentQualityTier == .medium)
        f.clock.now = f.clock.now.addingTimeInterval(10.5)
        f.manager.handleClientMessage(#"{"type":"ping","ts":124}"#)
        #expect(f.manager.currentQualityTier == .high)

        // Seamless selectWindow switches active window & resets quality state without closing WS
        let closeCodeBeforeSwitch = f.server.lastCloseCode
        f.manager.handleClientMessage(#"{"type":"selectWindow","windowID":202}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(f.manager.status.activeWindowID == 202)
        #expect(f.server.lastCloseCode == closeCodeBeforeSwitch)

        // Exercise locked Stage immediately blocks input and stops window 202
        f.manager.syncCurfewPolicy(RemoteCurfewLockState(isLocked: false, lockedStageIDs: [lockedStage]))
        let countBeforeBlock = f.injector.events.count
        f.manager.handleClientMessage(#"{"type":"key","name":"return"}"#)
        #expect(f.injector.events.count == countBeforeBlock)

        // Missing Accessibility (viewOnly) & allowInputControl=false both block all input
        let viewOnly = try makeFixture(accessibility: false)
        try await viewOnly.manager.setEnabled(true)
        viewOnly.server.simulateClientConnected()
        viewOnly.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        viewOnly.manager.handleClientMessage(#"{"type":"pointerDown","nx":0.5,"ny":0.5,"button":"left","clickCount":1}"#)
        viewOnly.manager.handleClientMessage(#"{"type":"key","name":"copy"}"#)
        viewOnly.manager.handleClientMessage(#"{"type":"text","value":"blocked"}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(viewOnly.injector.events.isEmpty)

        // Fixed preset (.crisp) never steps down on backpressure
        let crisp = try makeFixture(initialConfig: RemoteWindowControlConfigRecord(enabled: true, qualityPreset: .crisp))
        try await crisp.manager.setEnabled(true)
        crisp.server.simulateClientConnected()
        crisp.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        crisp.server.simulateVideoBackpressure(droppedFrames: 10)
        try await Task.sleep(for: .milliseconds(25))
        #expect(crisp.manager.currentQualityTier == .high)
        #expect(crisp.capture.appliedQualityTiers.isEmpty)

        // Review regressions: JSON booleans rejected, isolated drops decay, mid-drag revoke/disconnect emits synthetic pointerUp.
        let reg = try makeFixture()
        try await reg.manager.setEnabled(true)
        reg.server.simulateClientConnected()
        reg.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        reg.manager.handleClientMessage(#"{"type":"pointerDown","nx":true,"ny":0.5,"button":"left","clickCount":1}"#)
        reg.manager.handleClientMessage(#"{"type":"selectWindow","windowID":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(reg.injector.events.isEmpty)

        // Isolated drops separated by >=10s never accumulate to trigger step-down.
        reg.server.simulateVideoBackpressure(droppedFrames: 2)
        try await Task.sleep(for: .milliseconds(25))
        reg.clock.now = reg.clock.now.addingTimeInterval(11.0)
        reg.server.simulateVideoBackpressure(droppedFrames: 2)
        try await Task.sleep(for: .milliseconds(25))
        #expect(reg.manager.currentQualityTier == .high)

        // Synthetic pointerUp released even when allowInputControl flips off mid-drag.
        reg.manager.handleClientMessage(#"{"type":"pointerDown","nx":0.4,"ny":0.4,"button":"left","clickCount":1}"#)
        try await reg.manager.updateConfiguration { $0.allowInputControl = false }
        reg.manager.handleClientMessage(#"{"type":"pointerUp","nx":0.6,"ny":0.6,"button":"right","clickCount":1}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(reg.injector.events.contains {
            if case .pointerUp(_, .left, _, 101) = $0 { return true }
            return false
        })

        // Rapid selectWindow A -> B where A finishes late must NOT call stopCapture() on B.
        final class DelayedCapture: SingleWindowCaptureProviding, @unchecked Sendable {
            let lock = OSAllocatedUnfairLock<(stopCalls: Int, active: UInt32?)>(initialState: (0, nil))
            func startCapture(
                windowID: UInt32,
                preset: RemoteVideoQualityPreset,
                preferJPEG: Bool,
                onEvent: @escaping @Sendable (RemoteCaptureEvent) -> Void
            ) async -> Result<Void, SingleWindowCaptureError> {
                if windowID == 101 {
                    try? await Task.sleep(for: .milliseconds(50))
                } else {
                    lock.withLock { $0.active = windowID }
                }
                return .success(())
            }
            func stopCapture() async {
                lock.withLock {
                    $0.stopCalls += 1
                    $0.active = nil
                }
            }
            func requestKeyframe() {}
            func applyAdaptiveQualityTier(_ tier: RemoteAdaptiveQualityTier) {}
        }
        let delayed = DelayedCapture()
        let race = try makeFixture(captureProvider: delayed)
        try await race.manager.setEnabled(true)
        race.server.simulateClientConnected()
        race.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(10))
        race.manager.handleClientMessage(#"{"type":"selectWindow","windowID":202}"#)
        try await Task.sleep(for: .milliseconds(90))
        #expect(race.manager.status.activeWindowID == 202)
        #expect(delayed.lock.withLock { $0.active } == 202)
        #expect(delayed.lock.withLock { $0.stopCalls } == 0)
    }

    // MARK: - Wave C (D1-D5): Unified Rhythm Companion, Virtual Trackpad, Clipboard Image Push, Auto-Reconnect & Phone Fit

    private static func makeValidSamplePNGData(width: Int = 4, height: Int = 4) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SingleWindowRemoteTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to synthesize PNG"])
        }
        return png
    }

    @Test("Wave C D1: GET /api/rhythm serves privacy-safe PhoneStatusSnapshot and cross-links Rhythm <-> Window Remote companions")
    func waveCRhythmEndpointAndCompanionCrossLinkPrivacy() async throws {
        let rhythmSnap = PhoneStatusSnapshot(
            phase: .active,
            phaseLabelZH: "运动休息中",
            phaseLabelEN: "Exercise Break",
            blockName: "下午运动",
            isDryRun: false,
            isDeepWorkActive: false,
            endsAtISO8601: "2026-12-25T09:30:00Z",
            remainingSeconds: 760,
            nextBlockName: "晚间收尾",
            nextBlockStartISO8601: "2026-12-25T14:30:00Z",
            todayExerciseSets: 5,
            updatedAtISO8601: "2026-12-25T09:17:20Z"
        )
        let lockedCurfew = RemoteCurfewLockState(
            isLocked: true,
            phaseLabelZH: "夜间睡眠守护",
            phaseLabelEN: "Sleep Sanctuary",
            endsAtISO8601: "2026-12-25T23:00:00Z"
        )
        let ctx = RemoteWindowHTTPContext(
            curfewState: lockedCurfew,
            isAuthenticated: false,
            cooldownSeconds: 0,
            isHTTPSForwarded: true,
            onPair: { _ in .invalidPIN(cooldownSeconds: 0) },
            onLogout: {},
            onListWindows: { ([], false) },
            rhythmSnapshot: { rhythmSnap }
        )

        // Public read-only GET & HEAD /api/rhythm succeed even before pairing or during curfew
        let getResp = RemoteWindowHTTPCodec.handle(
            request: RemoteHTTPRequest(method: "GET", path: "/api/rhythm", query: nil, headers: [:], body: Data()),
            context: ctx
        )
        #expect(getResp.statusCode == 200)
        #expect(getResp.headers["Cache-Control"] == "no-store")
        #expect(getResp.headers["X-Content-Type-Options"] == "nosniff")
        #expect(getResp.headers["Referrer-Policy"] == "no-referrer")
        let decoded = try JSONDecoder().decode(PhoneStatusSnapshot.self, from: getResp.body)
        #expect(decoded == rhythmSnap)

        let headResp = RemoteWindowHTTPCodec.handle(
            request: RemoteHTTPRequest(method: "HEAD", path: "/api/rhythm", query: nil, headers: [:], body: Data()),
            context: ctx
        )
        #expect(headResp.statusCode == 200)
        #expect(headResp.body.isEmpty)
        #expect(headResp.headers["Content-Length"] == String(getResp.body.count))

        // Manager stores and updates rhythmSnapshot cleanly
        let fx = try makeFixture()
        fx.manager.updateRhythmSnapshot(rhythmSnap)
        #expect(fx.manager.rhythmSnapshot == rhythmSnap)

        // Cross-link on PhoneStatusHTTPCodec HTML (../winremote/, hidden during Sleep Strict Curfew)
        let phoneHTMLResp = PhoneStatusHTTPCodec.handle(
            rawRequest: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
            snapshot: rhythmSnap
        )
        let phoneHTML = String(data: phoneHTMLResp.body, encoding: .utf8) ?? ""
        #expect(phoneHTML.contains("../winremote/"))
        #expect(phoneHTML.contains("remoteLink"))
        #expect(phoneHTML.contains("打开单窗远控"))
        #expect(phoneHTML.contains("Window Remote"))

        // RemoteWindowHTTPCodec HTML contains rhythmPill, switcherRhythmPill, ../rhythm/, and 5s polling
        let remoteHTML = RemoteWindowHTTPCodec.mobilePWAHTML
        #expect(remoteHTML.contains("rhythmPill"))
        #expect(remoteHTML.contains("switcherRhythmPill"))
        #expect(remoteHTML.contains("./api/rhythm"))
        #expect(remoteHTML.contains("../rhythm/"))
        #expect(remoteHTML.contains("5000"))
    }

    @Test("Wave C D2 & D5 Math: advanceTrackpadCursor applies 1.35x gain with clamping and ergonomicPhoneFitFrame fits portrait width")
    func waveCTrackpadRelativeCursorAndErgonomicPhoneFitMath() {
        let start = RemotePointerPoint(nx: 0.5, ny: 0.5)!
        let canvas = CGSize(width: 400, height: 300)

        // Default 1.35x gain: dx=+40 on width 400 -> +0.135 -> 0.635; dy=-30 on height 300 -> -0.135 -> 0.365
        let moved = RemoteCoordinateMapper.advanceTrackpadCursor(
            current: start,
            deltaX: 40,
            deltaY: -30,
            canvasSize: canvas
        )
        #expect(moved != nil)
        if let moved {
            #expect(abs(moved.nx - 0.635) < 0.0001)
            #expect(abs(moved.ny - 0.365) < 0.0001)
        }

        // Clamps strictly into [0, 1]
        let clamped = RemoteCoordinateMapper.advanceTrackpadCursor(
            current: start,
            deltaX: 9000,
            deltaY: -9000,
            canvasSize: canvas
        )
        #expect(clamped == RemotePointerPoint(nx: 1.0, ny: 0.0))

        // Rejects non-finite deltas, non-positive gain, or zero-size canvas
        #expect(RemoteCoordinateMapper.advanceTrackpadCursor(current: start, deltaX: .nan, deltaY: 0, canvasSize: canvas) == nil)
        #expect(RemoteCoordinateMapper.advanceTrackpadCursor(current: start, deltaX: 10, deltaY: 10, canvasSize: .zero) == nil)
        #expect(RemoteCoordinateMapper.advanceTrackpadCursor(current: start, deltaX: 10, deltaY: 10, canvasSize: canvas, gain: 0) == nil)

        // Ergonomic portrait window fit math
        let wide = RemoteCoordinateMapper.ergonomicPhoneFitFrame(for: CGRect(x: 100, y: 120, width: 1200, height: 800))
        #expect(wide == CGRect(x: 100, y: 120, width: 460, height: 800))

        let tall = RemoteCoordinateMapper.ergonomicPhoneFitFrame(for: CGRect(x: 50, y: 80, width: 1440, height: 1000))
        #expect(tall == CGRect(x: 50, y: 80, width: 520, height: 1000))

        let narrow = RemoteCoordinateMapper.ergonomicPhoneFitFrame(for: CGRect(x: 20, y: 40, width: 400, height: 700))
        #expect(narrow == CGRect(x: 20, y: 40, width: 400, height: 700))

        #expect(RemoteCoordinateMapper.ergonomicPhoneFitFrame(for: CGRect(x: CGFloat.nan, y: 0, width: 800, height: 600)) == nil)
    }

    @Test("Wave C D3: One-way Phone -> Mac clipboard image push validates auth, curfew, real image headers, pastes Cmd+V, and restores Mac clipboard")
    func waveCClipboardImagePushSecurityValidationAndPasteRestore() async throws {
        let pngData = try Self.makeValidSamplePNGData(width: 12, height: 12)
        let pngB64 = pngData.base64EncodedString()
        let unlocked = RemoteCurfewLockState.unlocked
        let locked = RemoteCurfewLockState(isLocked: true, phaseLabelZH: "睡眠", phaseLabelEN: "Sleep")

        let acceptedBox = OSAllocatedUnfairLock<Data?>(initialState: nil)
        func makeCtx(
            curfew: RemoteCurfewLockState = unlocked,
            authed: Bool = true,
            outcome: RemoteClipboardImagePushOutcome = .accepted
        ) -> RemoteWindowHTTPContext {
            RemoteWindowHTTPContext(
                curfewState: curfew,
                isAuthenticated: authed,
                cooldownSeconds: 0,
                isHTTPSForwarded: true,
                onPair: { _ in .invalidPIN(cooldownSeconds: 0) },
                onLogout: {},
                onListWindows: { ([], true) },
                onPushClipboardImage: { bytes in
                    acceptedBox.withLock { $0 = bytes }
                    return outcome
                }
            )
        }

        // 1. Strictly one-way: zero GET clipboard read endpoints exist
        for getPath in ["/api/clipboard", "/api/clipboard-image"] {
            let getResp = RemoteWindowHTTPCodec.handle(
                request: RemoteHTTPRequest(method: "GET", path: getPath, query: nil, headers: [:], body: Data()),
                context: makeCtx()
            )
            #expect(getResp.statusCode == 404)
        }

        // 2. Unauthenticated -> 401; Curfew locked -> 403; Non-interactive -> 403
        let validBody = Data("{\"imageBase64\":\"\(pngB64)\"}".utf8)
        let validReq = RemoteHTTPRequest(
            method: "POST",
            path: "/api/clipboard-image",
            query: nil,
            headers: ["content-type": "application/json"],
            body: validBody
        )
        #expect(RemoteWindowHTTPCodec.handle(request: validReq, context: makeCtx(authed: false)).statusCode == 401)
        #expect(RemoteWindowHTTPCodec.handle(request: validReq, context: makeCtx(curfew: locked, authed: true)).statusCode == 403)
        #expect(RemoteWindowHTTPCodec.handle(request: validReq, context: makeCtx(outcome: .forbidden(reason: "not_interactive"))).statusCode == 403)

        // 3. Arbitrary non-image bytes or corrupt base64 rejected with 400
        let bogusB64 = Data("not-an-image-header-at-all".utf8).base64EncodedString()
        let bogusReq = RemoteHTTPRequest(
            method: "POST",
            path: "/api/clipboard-image",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data("{\"imageBase64\":\"\(bogusB64)\"}".utf8)
        )
        #expect(RemoteWindowHTTPCodec.handle(request: bogusReq, context: makeCtx()).statusCode == 400)

        let badB64Req = RemoteHTTPRequest(
            method: "POST",
            path: "/api/clipboard-image",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data(#"{"imageBase64":"%%%not_base64%%%"}"#.utf8)
        )
        #expect(RemoteWindowHTTPCodec.handle(request: badB64Req, context: makeCtx()).statusCode == 400)

        // 4. Oversized payload > 2_097_152B rejected with 413
        let hugeReq = RemoteHTTPRequest(
            method: "POST",
            path: "/api/clipboard-image",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data(repeating: 0x61, count: RemoteWindowHTTPCodec.maxClipboardImageBodyBytes + 1)
        )
        #expect(RemoteWindowHTTPCodec.handle(request: hugeReq, context: makeCtx()).statusCode == 413)

        // 5. Valid PNG (including data URL prefix) accepted with 200 and normalized PNG bytes delivered
        let dataURLReq = RemoteHTTPRequest(
            method: "POST",
            path: "/api/clipboard-image",
            query: nil,
            headers: ["content-type": "application/json"],
            body: Data("{\"imageBase64\":\"data:image/png;base64,\(pngB64)\"}".utf8)
        )
        let okResp = RemoteWindowHTTPCodec.handle(request: dataURLReq, context: makeCtx())
        #expect(okResp.statusCode == 200)
        #expect(acceptedBox.withLock { $0 } != nil)

        // 6. LiveRemoteInputInjector snapshots prior Mac clipboard, writes PNG, posts Cmd+V, and restores prior clipboard
        let target = RemoteTargetWindowContext(windowID: 101, pid: 1010, frame: CGRect(x: 100, y: 120, width: 900, height: 700))
        let priorClip = RemotePasteboardItemSnapshot(entries: [("public.utf8-plain-text", Data("Mac原有剪贴板".utf8))])
        let pb = InMemoryRemotePasteboardAdapter(initialItems: [priorClip])
        let postedKeys = OSAllocatedUnfairLock<[(CGKeyCode, CGEventFlags)]>(initialState: [])
        let writtenImageTypes = OSAllocatedUnfairLock<[String]>(initialState: [])
        pb.onWriteImageData = { _, utType in
            writtenImageTypes.withLock { $0.append(utType) }
        }
        let liveInjector = LiveRemoteInputInjector(
            accessibilityTrustedProvider: { true },
            pasteboardFactory: { pb },
            activateTargetHandler: { _ in true },
            postKeyHandler: { code, flags in
                postedKeys.withLock { $0.append((code, flags)) }
                return true
            },
            pasteRestoreDelayNanoseconds: 5_000_000
        )
        #expect(await liveInjector.injectClipboardImage(pngData, target: target) == true)
        #expect(writtenImageTypes.withLock { $0 } == ["public.png"])
        #expect(postedKeys.withLock { $0 }.contains { $0.0 == RemoteAllowedKey.paste.keyCode && $0.1 == .maskCommand })
        #expect(pb.items == [priorClip])

        // Concurrent user copy during image paste restore delay must NOT be overwritten
        pb.onWriteImageData = { _, _ in
            pb.simulateExternalCopy("用户刚刚复制的文本")
        }
        #expect(await liveInjector.injectClipboardImage(pngData, target: target) == true)
        #expect(pb.items.first?.entries.first?.data == Data("用户刚刚复制的文本".utf8))

        // 7. LiveRemoteWindowWebServer accepts >4KB /api/clipboard-image over TCP while keeping /api/pair capped at 256B
        let bigPNG = try Self.makeValidSamplePNGData(width: 180, height: 180)
        let paddedJSON = "{\"imageBase64\":\"\(bigPNG.base64EncodedString())\",\"pad\":\"\(String(repeating: "x", count: 6000))\"}"
        let fx = try makeFixture()
        let liveServer = LiveRemoteWindowWebServer(registrar: NoOpDevgateRouteRegistrar())
        let liveFX = try makeFixture(webServer: liveServer)
        try await liveFX.manager.setEnabled(true)
        guard let port = liveFX.manager.status.listeningPort,
              let pin = liveFX.manager.activePairingPIN else {
            Issue.record("Expected live server listeningPort and PIN")
            return
        }
        defer {
            Task { await liveFX.manager.shutdownAndAwaitCleanup() }
            _ = fx
        }

        // Oversized /api/pair (>256B) still rejected with 413 at socket layer
        let bigPairBody = Data(repeating: 0x61, count: 300)
        let bigPairHTTP = [
            "POST /api/pair HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Content-Length: \(bigPairBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let bigPairReply = String(data: try await sendLoopbackTCP(port: port, payload: Data(bigPairHTTP.utf8) + bigPairBody), encoding: .utf8) ?? ""
        #expect(bigPairReply.contains("413"))

        // Pair validly, open WS and select window 101 so target window is active & interactive
        let pairBody = Data("{\"pin\":\"\(pin)\"}".utf8)
        let pairHTTP = [
            "POST /api/pair HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Content-Length: \(pairBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let pairReply = String(data: try await sendLoopbackTCP(port: port, payload: Data(pairHTTP.utf8) + pairBody), encoding: .utf8) ?? ""
        let cookiePair = try #require(
            pairReply.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("set-cookie:") }?
                .dropFirst("set-cookie:".count)
                .trimmingCharacters(in: .whitespaces)
                .split(separator: ";")
                .first
                .map(String.init)
        )
        liveFX.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(35))

        let imgBody = Data(paddedJSON.utf8)
        #expect(imgBody.count > 6000)
        let imgHTTP = [
            "POST /api/clipboard-image HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Cookie: \(cookiePair)",
            "Content-Length: \(imgBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let imgReply = String(data: try await sendLoopbackTCP(port: port, payload: Data(imgHTTP.utf8) + imgBody), encoding: .utf8) ?? ""
        #expect(imgReply.contains("200 OK"))
        try await Task.sleep(for: .milliseconds(35))
        #expect(liveFX.injector.events.contains {
            if case .clipboardImage(_, 101) = $0 { return true }
            return false
        })
    }

    @Test("Wave C D5: togglePhoneFit resizes active window to portrait fit and guarantees original frame restore across all exit paths")
    func waveCPhoneFitToggleAndGuaranteedRestoreAcrossAllExits() async throws {
        let orig101 = CGRect(x: 100, y: 120, width: 900, height: 700)
        let fit101 = CGRect(x: 100, y: 120, width: 460, height: 700)
        let fx = try makeFixture()
        try await fx.manager.setEnabled(true)
        fx.server.simulateClientConnected()
        fx.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))

        // Non-boolean JSON rejected
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":1}"#)
        try await Task.sleep(for: .milliseconds(20))
        #expect(fx.manager.status.isPhoneFitActive == false)
        #expect(fx.injector.events.isEmpty)

        // Enable Phone Fit -> resizes to 460x700 and records original 900x700
        let kfBefore = fx.capture.keyframeRequestCount
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.status.isPhoneFitActive == true)
        #expect(fx.manager.prePhoneFitFrames[101] == orig101)
        #expect(fx.capture.keyframeRequestCount > kfBefore)
        #expect(fx.injector.events.last == .setWindowFrame(fit101, windowID: 101))

        // Explicit disable -> restores original 900x700
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":false}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.status.isPhoneFitActive == false)
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.last == .setWindowFrame(orig101, windowID: 101))

        // Guaranteed Restore #1: switching windows (101 -> 202) restores 101
        fx.injector.reset()
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        fx.manager.handleClientMessage(#"{"type":"selectWindow","windowID":202}"#)
        try await Task.sleep(for: .milliseconds(30))
        #expect(fx.manager.status.isPhoneFitActive == false)
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.contains(.setWindowFrame(orig101, windowID: 101)))

        // Guaranteed Restore #2: client disconnect restores 202
        let orig202 = CGRect(x: 1100, y: 140, width: 800, height: 600)
        fx.injector.reset()
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.prePhoneFitFrames[202] == orig202)
        fx.server.simulateClientDisconnected()
        try await Task.sleep(for: .milliseconds(30))
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.contains(.setWindowFrame(orig202, windowID: 202)))

        // Guaranteed Restore #3: Sleep Strict Curfew restores 101 even as curfew locks
        fx.server.simulateClientConnected()
        fx.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        fx.injector.reset()
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        fx.manager.syncCurfewPolicy(RemoteCurfewLockState(isLocked: true, phaseLabelZH: "睡眠", phaseLabelEN: "Sleep"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.contains(.setWindowFrame(orig101, windowID: 101)))

        // Guaranteed Restore #4: System screenLocked restores 101
        fx.manager.syncCurfewPolicy(.unlocked)
        fx.server.simulateClientConnected()
        fx.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        fx.injector.reset()
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        await fx.manager.handleSystemLifecycleEvent(.screenLocked)
        try await Task.sleep(for: .milliseconds(30))
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.contains(.setWindowFrame(orig101, windowID: 101)))

        // ViewOnly mode blocks togglePhoneFit
        let viewOnly = try makeFixture(accessibility: false)
        try await viewOnly.manager.setEnabled(true)
        viewOnly.server.simulateClientConnected()
        viewOnly.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))
        viewOnly.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(20))
        #expect(viewOnly.manager.status.isPhoneFitActive == false)
        #expect(viewOnly.injector.events.isEmpty)
    }

    @Test("Wave C PWA Hygiene: mobilePWAHTML includes virtual trackpad, image upload, exponential auto-reconnect, and phone-fit with zero XSS/CDN")
    func waveCMobilePWATrackpadImageAutoReconnectAndPhoneFitHygiene() {
        let html = RemoteWindowHTTPCodec.mobilePWAHTML
        #expect(!html.contains("innerHTML"))
        #expect(!html.contains("outerHTML"))
        #expect(!html.contains("document.write"))
        #expect(!html.contains("eval("))
        #expect(!html.contains("https://"))
        #expect(!html.contains("http://"))

        // D1 Rhythm pill
        #expect(html.contains("rhythmPill"))
        #expect(html.contains("./api/rhythm"))

        // D2 3-mode toggle & virtual cursor
        #expect(html.contains("scrollModeBtn"))
        #expect(html.contains("virtualCursor"))
        #expect(html.contains("触控板"))
        #expect(html.contains("Trackpad"))
        #expect(html.contains("1.35"))

        // D3 Image paste upload
        #expect(html.contains("sendImageBtn"))
        #expect(html.contains("imageUploadInput"))
        #expect(html.contains("./api/clipboard-image"))
        #expect(html.contains("1600"))
        #expect(html.contains("1500000"))

        // D4 Auto-reconnect backoff
        #expect(html.contains("reconnectTimer"))
        #expect(html.contains("15000"))
        #expect(html.contains("正在重连"))
        #expect(html.contains("Reconnecting"))

        // D5 Phone-fit toggle
        #expect(html.contains("phoneFitBtn"))
        #expect(html.contains("togglePhoneFit"))
    }

    private static func makeNoisyPhotographicJPEGData(
        width: Int = 1200,
        height: Int = 900,
        compressionFactor: Double = 0.65
    ) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 3,
            hasAlpha: false,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 3,
            bitsPerPixel: 24
        ), let ptr = rep.bitmapData else {
            throw NSError(domain: "SingleWindowRemoteTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let totalBytes = width * height * 3
        for idx in 0..<totalBytes {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            ptr[idx] = UInt8(truncatingIfNeeded: state >> 56)
        }
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: compressionFactor]) else {
            throw NSError(domain: "SingleWindowRemoteTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode JPEG"])
        }
        return jpeg
    }

    @Test("Wave C Remediation [P1-1, P2-2]: >75KB noisy JPEG whose normalized PNG exceeds 1.5MB uploads over loopback HTTP, pastes & restores clipboard, and validator fails closed on missing/oversized dimensions")
    func waveCClipboardImageNoisyJPEGOverLoopbackAndFailClosedValidator() async throws {
        let jpegData = try Self.makeNoisyPhotographicJPEGData(width: 1200, height: 900, compressionFactor: 0.65)
        #expect(jpegData.count > 75_000, "Expected realistic JPEG > 75 KB to exercise multi-chunk receiveHTTP")
        #expect(jpegData.count < RemoteClipboardImageValidator.maxInputBytes)

        let normalizedPNG = try #require(RemoteClipboardImageValidator.normalizeToPNGData(jpegData))
        #expect(normalizedPNG.count > RemoteClipboardImageValidator.maxInputBytes, "Expected normalized PNG > 1.5 MB")
        #expect(normalizedPNG.count <= RemoteClipboardImageValidator.maxNormalizedPNGBytes)

        let target = RemoteTargetWindowContext(windowID: 101, pid: 1010, frame: CGRect(x: 100, y: 120, width: 900, height: 700))

        // 1. NoOpRemoteInputInjector accepts normalized PNG > 1.5 MB and rejects > maxNormalizedPNGBytes
        let noopInjector = NoOpRemoteInputInjector()
        #expect(await noopInjector.injectClipboardImage(normalizedPNG, target: target) == true)
        #expect(noopInjector.events.contains(.clipboardImage(normalizedPNG, windowID: 101)))
        let overCapPNG = Data(repeating: 0x01, count: RemoteClipboardImageValidator.maxNormalizedPNGBytes + 1)
        #expect(await noopInjector.injectClipboardImage(overCapPNG, target: target) == false)

        // 2. LiveRemoteInputInjector accepts normalized PNG > 1.5 MB, pastes Cmd+V, and restores prior Mac clipboard
        let priorClip = RemotePasteboardItemSnapshot(entries: [("public.utf8-plain-text", Data("PriorMacClip".utf8))])
        let pb = InMemoryRemotePasteboardAdapter(initialItems: [priorClip])
        let postedKeys = OSAllocatedUnfairLock<[(CGKeyCode, CGEventFlags)]>(initialState: [])
        let writtenPayloadSizes = OSAllocatedUnfairLock<[Int]>(initialState: [])
        pb.onWriteImageData = { data, _ in
            writtenPayloadSizes.withLock { $0.append(data.count) }
        }
        let liveInjector = LiveRemoteInputInjector(
            accessibilityTrustedProvider: { true },
            pasteboardFactory: { pb },
            activateTargetHandler: { _ in true },
            postKeyHandler: { code, flags in
                postedKeys.withLock { $0.append((code, flags)) }
                return true
            },
            pasteRestoreDelayNanoseconds: 5_000_000
        )
        #expect(await liveInjector.injectClipboardImage(normalizedPNG, target: target) == true)
        #expect(writtenPayloadSizes.withLock { $0 } == [normalizedPNG.count])
        #expect(postedKeys.withLock { $0 }.contains { $0.0 == RemoteAllowedKey.paste.keyCode && $0.1 == .maskCommand })
        #expect(pb.items == [priorClip])
        #expect(await liveInjector.injectClipboardImage(overCapPNG, target: target) == false)

        // 3. Full loopback TCP multi-chunk HTTP POST /api/clipboard-image -> 200 OK AND actually injected via LiveRemoteInputInjector
        let loopPB = InMemoryRemotePasteboardAdapter(initialItems: [priorClip])
        let loopPasted = OSAllocatedUnfairLock<Int>(initialState: 0)
        let loopWritten = OSAllocatedUnfairLock<Int>(initialState: 0)
        loopPB.onWriteImageData = { data, _ in
            loopWritten.withLock { $0 = data.count }
        }
        let loopInjector = LiveRemoteInputInjector(
            accessibilityTrustedProvider: { true },
            pasteboardFactory: { loopPB },
            activateTargetHandler: { _ in true },
            postKeyHandler: { code, flags in
                if code == RemoteAllowedKey.paste.keyCode && flags == .maskCommand {
                    loopPasted.withLock { $0 += 1 }
                }
                return true
            },
            pasteRestoreDelayNanoseconds: 5_000_000
        )
        let liveServer = LiveRemoteWindowWebServer(registrar: NoOpDevgateRouteRegistrar())
        let liveFX = try makeFixture(webServer: liveServer, inputInjector: loopInjector)
        try await liveFX.manager.setEnabled(true)
        defer {
            Task { await liveFX.manager.shutdownAndAwaitCleanup() }
        }
        guard let port = liveFX.manager.status.listeningPort,
              let pin = liveFX.manager.activePairingPIN else {
            Issue.record("Expected live server listeningPort and PIN")
            return
        }

        let pairBody = Data("{\"pin\":\"\(pin)\"}".utf8)
        let pairHTTP = [
            "POST /api/pair HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Content-Length: \(pairBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let pairReply = String(data: try await sendLoopbackTCP(port: port, payload: Data(pairHTTP.utf8) + pairBody), encoding: .utf8) ?? ""
        let cookiePair = try #require(
            pairReply.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("set-cookie:") }?
                .dropFirst("set-cookie:".count)
                .trimmingCharacters(in: .whitespaces)
                .split(separator: ";")
                .first
                .map(String.init)
        )

        liveFX.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(35))

        let jpegB64 = jpegData.base64EncodedString()
        let uploadBody = Data("{\"imageBase64\":\"\(jpegB64)\"}".utf8)
        #expect(uploadBody.count > 100_000, "Expected JSON body > 100 KB to span multiple 64 KB receiveHTTP chunks")
        #expect(uploadBody.count <= RemoteWindowHTTPCodec.maxClipboardImageBodyBytes)
        let imgHTTP = [
            "POST /api/clipboard-image HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Cookie: \(cookiePair)",
            "Content-Length: \(uploadBody.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let imgReply = String(data: try await sendLoopbackTCP(port: port, payload: Data(imgHTTP.utf8) + uploadBody), encoding: .utf8) ?? ""
        #expect(imgReply.contains("200 OK"))

        // Wait up to 600ms for serialized background paste + restore to complete
        for _ in 0..<30 {
            if loopPasted.withLock({ $0 }) > 0 && loopPB.items == [priorClip] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(loopWritten.withLock { $0 } > RemoteClipboardImageValidator.maxInputBytes)
        #expect(loopPasted.withLock { $0 } == 1)
        #expect(loopPB.items == [priorClip])

        // 4. [P2-2] Fail-closed dimension validation rejects truncated PNG headers and oversized (>4096) dimensions
        let truncatedPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(RemoteClipboardImageValidator.normalizeToPNGData(truncatedPNG) == nil)
        // Minimal PNG signature + IHDR declaring 5000x5000 (exceeds maxPixelDimension 4096)
        var oversizedHeaderPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        oversizedHeaderPNG.append(contentsOf: [0x00, 0x00, 0x00, 0x0D]) // IHDR len 13
        oversizedHeaderPNG.append(contentsOf: [0x49, 0x48, 0x44, 0x52]) // "IHDR"
        oversizedHeaderPNG.append(contentsOf: [0x00, 0x00, 0x13, 0x88]) // width = 5000
        oversizedHeaderPNG.append(contentsOf: [0x00, 0x00, 0x13, 0x88]) // height = 5000
        oversizedHeaderPNG.append(contentsOf: [0x08, 0x02, 0x00, 0x00, 0x00]) // 8-bit RGB
        oversizedHeaderPNG.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // dummy CRC
        #expect(RemoteClipboardImageValidator.normalizeToPNGData(oversizedHeaderPNG) == nil)
    }

    @Test("Wave C Remediation [P3-2]: Double togglePhoneFit(true) preserves original pre-fit frame even after live frame narrows, and custom onApplyWindowFrame branches exclusively")
    func waveCPhoneFitDoubleEnableAndExclusiveCustomHook() async throws {
        let orig101 = CGRect(x: 100, y: 120, width: 900, height: 700)
        let fit101 = CGRect(x: 100, y: 120, width: 460, height: 700)

        let liveFrameBox = OSAllocatedUnfairLock<CGRect>(initialState: orig101)
        let fx = try makeFixture(windowContextProviderOverride: { wid in
            guard wid == 101 else { return nil }
            return RemoteTargetWindowContext(windowID: 101, pid: 1010, frame: liveFrameBox.withLock { $0 })
        })
        try await fx.manager.setEnabled(true)
        fx.server.simulateClientConnected()
        fx.manager.handleClientMessage(#"{"type":"selectWindow","windowID":101}"#)
        try await Task.sleep(for: .milliseconds(30))

        // First enable saves orig101 (900x700)
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.prePhoneFitFrames[101] == orig101)
        #expect(fx.injector.events.last == .setWindowFrame(fit101, windowID: 101))

        // Simulate macOS window actually having narrowed to fit101 (460x700), then receive duplicate togglePhoneFit(true)
        liveFrameBox.withLock { $0 = fit101 }
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.prePhoneFitFrames[101] == orig101, "Double enable must never overwrite pre-fit frame with narrowed frame")

        // Disable restores original 900x700
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":false}"#)
        try await Task.sleep(for: .milliseconds(25))
        #expect(fx.manager.prePhoneFitFrames.isEmpty)
        #expect(fx.injector.events.last == .setWindowFrame(orig101, windowID: 101))

        // Exclusive branching when onApplyWindowFrame hook is installed: injector must NOT be called concurrently
        liveFrameBox.withLock { $0 = orig101 }
        fx.injector.reset()
        var customAppliedFrames: [(UInt32, CGRect)] = []
        fx.manager.onApplyWindowFrame = { wid, frame in
            customAppliedFrames.append((wid, frame))
            liveFrameBox.withLock { $0 = frame }
            return true
        }

        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":true}"#)
        try await Task.sleep(for: .milliseconds(25))
        fx.manager.handleClientMessage(#"{"type":"togglePhoneFit","enabled":false}"#)
        try await Task.sleep(for: .milliseconds(25))

        #expect(customAppliedFrames.count == 2)
        #expect(customAppliedFrames.first?.0 == 101 && customAppliedFrames.first?.1 == fit101)
        #expect(customAppliedFrames.last?.0 == 101 && customAppliedFrames.last?.1 == orig101)
        let injectorFrameCalls = fx.injector.events.filter {
            if case .setWindowFrame = $0 { return true }
            return false
        }
        #expect(injectorFrameCalls.isEmpty, "Custom onApplyWindowFrame must branch exclusively instead of also invoking inputInjector.setTargetWindowFrame")
    }

    @Test("Wave C Remediation [P1-2, P2-1, P3-1, P3-2, P3-3]: PWA reconnect guards, narrow topbar wrapping, fail-closed remoteLink, phoneFit sendJSON guard, and trackpad flush")
    func waveCRemediationPWAHTMLAndPhoneStatusGuards() {
        let remoteHTML = RemoteWindowHTTPCodec.mobilePWAHTML

        // [P1-2] Reconnect guards: stale-socket guard, intentionalWSClose + cancelReconnect on 4401/4403/4409,
        // closeWS() before show('pairScreen') on HTTP 401, and viewerScreen active re-check inside reconnect timer
        #expect(remoteHTML.contains("if (ws !== null && ws !== sock) return;"))
        #expect(remoteHTML.contains("function cancelReconnect()"))
        #expect(remoteHTML.contains("ev.code === 4401 || ev.code === 4403 || ev.code === 4409"))
        #expect(remoteHTML.contains("document.getElementById('viewerScreen').classList.contains('active')"))
        #expect(!remoteHTML.contains("if (res.status === 401) { show('pairScreen'); return; }"))

        // [P2-1] Narrow viewport topbar wrapping & >= 44px link-pill hit width
        #expect(remoteHTML.contains(".topbar { display: flex; flex-wrap: wrap;"))
        #expect(remoteHTML.contains(".topbar-title { flex: 1 1"))
        #expect(remoteHTML.contains(".link-pill { min-height: 44px; min-width: 44px;"))

        // [P3-2] #phoneFitBtn only updates local UI toggle when sendJSON returns true
        #expect(remoteHTML.contains("if (sendJSON({ type: 'togglePhoneFit', enabled: nextEnabled }))"))

        // [P3-3] Final trackpad pointerMove flush on touchend and lastTrackpadTapAt reset in cancelActiveGesture & openWindow
        #expect(remoteHTML.contains("gState.trackpadMoved"))
        #expect(remoteHTML.contains("gState.trackpadMovePending"))
        let tapResetMatches = remoteHTML.components(separatedBy: "lastTrackpadTapAt = 0").count - 1
        #expect(tapResetMatches >= 4, "Expected lastTrackpadTapAt = 0 in cancelActiveGesture, openWindow, double-tap-hold, and double-tap")

        // [P3-1, P2-1] PhoneStatusHTTPServer #remoteLink fails closed (hidden by default + hidden in catch) and has min-width: 44px
        let phoneResp = PhoneStatusHTTPCodec.handle(
            rawRequest: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8),
            snapshot: .idle
        )
        let phoneHTML = String(data: phoneResp.body, encoding: .utf8) ?? ""
        #expect(phoneHTML.contains("min-width: 44px;"))
        #expect(phoneHTML.contains(".link-pill {\n      display: none;"))
        #expect(phoneHTML.contains("copy.subError;\n        document.getElementById('remoteLink').style.display = 'none';"))
    }

    // MARK: - Loopback TCP Helpers

    private func openLoopbackConnection(port: UInt16) async throws -> NWConnection {
        let conn = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        return try await withCheckedThrowingContinuation { cont in
            let done = OSAllocatedUnfairLock(initialState: false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if done.withLock({ f in let prev = f; f = true; return !prev }) {
                        cont.resume(returning: conn)
                    }
                case let .failed(err):
                    if done.withLock({ f in let prev = f; f = true; return !prev }) {
                        cont.resume(throwing: err)
                    }
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue(label: "com.openstage.test.loopback.\(UUID().uuidString)"))
        }
    }

    private func sendAll(_ conn: NWConnection, data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    private func receiveSome(_ conn: NWConnection, maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, _, err in
                if let err {
                    cont.resume(throwing: err)
                } else {
                    cont.resume(returning: data ?? Data())
                }
            }
        }
    }

    private func sendLoopbackTCP(port: UInt16, payload: Data) async throws -> Data {
        let conn = try await openLoopbackConnection(port: port)
        defer { conn.cancel() }
        try await sendAll(conn, data: payload)
        var collected = Data()
        while true {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, err in
                    if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete || err != nil {
                        cont.resume(returning: Data())
                    } else {
                        cont.resume(returning: Data())
                    }
                }
            }
            if chunk.isEmpty { break }
            collected.append(chunk)
        }
        return collected
    }
}
