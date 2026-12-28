import Foundation
import Network
import os
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

@Suite("Feature 005 Wave 1 — Phone Live Status & 3-Layer Lock-Screen Synergy Tests")
@MainActor
struct PhoneStatusAndLockSynergyTests {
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
        sleepSettleDelayOverrideSeconds: TimeInterval? = 0.08
    ) async throws -> (
        root: URL,
        manager: DailyRhythmManager,
        clock: ClockBox,
        calendar: Calendar,
        lock: NoOpSystemLockAndWakeController,
        phoneServer: NoOpPhoneStatusServer,
        store: DailyRhythmStore,
        stageManager: StageManager,
        workStage: Stage,
        restStage: Stage
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-w1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppSupportPaths(rootURL: root)
        let store = DailyRhythmStore(paths: paths)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let initialNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 0))!
        let clock = ClockBox(initialNow)

        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, watchdog: nil)
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: stash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: []),
            windowTracker: FakeWindowTracker(),
            windowAccessibility: FakeWindowFrameApplier(),
            stashJournal: stashJournal
        )
        let workStage = try await stageManager.createStage(name: "SECRET_WORK_STAGE", switchToNewStage: true)
        let restStage = try await stageManager.createStage(name: "Rest", switchToNewStage: false)

        let lock = NoOpSystemLockAndWakeController()
        let phoneServer = NoOpPhoneStatusServer()
        let manager = DailyRhythmManager(
            store: store,
            stageManager: stageManager,
            ddcController: NoOpDisplayBrightnessController(),
            shortcutRunner: NoOpSystemShortcutRunner(),
            remoteController: NoOpRemoteEntrypointController(),
            audioGuide: NoOpSleepAudioGuide(),
            lockController: lock,
            phoneStatusServer: phoneServer,
            sleepSettleDelayOverrideSeconds: sleepSettleDelayOverrideSeconds,
            scheduler: DailyRhythmScheduler(),
            now: { clock.now },
            calendar: calendar
        )
        return (root, manager, clock, calendar, lock, phoneServer, store, stageManager, workStage, restStage)
    }

    @Test("Backward-compatible Feature 004 JSON decodes Wave 1 policy & phone bridge defaults and clamps constrained fields")
    func backwardCompatibleDecodingAndClamping() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "masterEnabled": true,
          "dryRunModeEnabled": true,
          "blocks": []
        }
        """
        let decoded = try JSONDecoder().decode(DailyRhythmConfigurationRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.curtainLockPolicy.keepAwakeDuringBreak == true)
        #expect(decoded.curtainLockPolicy.autoActionOnSleepSettle == .none)
        #expect(decoded.curtainLockPolicy.settleDelayMinutes == 3)
        #expect(decoded.curtainLockPolicy.reCoverOnUnlock == true)
        #expect(decoded.phoneStatusBridge.enabled == false)
        #expect(decoded.phoneStatusBridge.preferredPort == 18421)
        #expect(decoded.phoneStatusBridge.registerWithDevgate == true)
        #expect(decoded.phoneStatusBridge.serviceName == "rhythm")

        // Constrained field clamping per data-model.md
        let highPolicy = CurtainLockPolicyRecord(settleDelayMinutes: 99)
        #expect(highPolicy.settleDelayMinutes == 15)
        let lowPolicy = CurtainLockPolicyRecord(settleDelayMinutes: 0)
        #expect(lowPolicy.settleDelayMinutes == 1)

        let badBridge = PhoneStatusBridgeConfigRecord(
            enabled: true,
            preferredPort: 80,
            registerWithDevgate: true,
            serviceName: "../bad;rm -rf /"
        )
        #expect(badBridge.preferredPort == 1024)
        #expect(badBridge.serviceName == "rhythm")

        let overPortBridge = PhoneStatusBridgeConfigRecord(preferredPort: 65535, serviceName: "OpenStage_01")
        #expect(overPortBridge.preferredPort == 65500)
        #expect(overPortBridge.serviceName == "openstage_01")

        // Leading dash or underscore must be rejected to prevent CLI option injection into devgate
        #expect(PhoneStatusBridgeConfigRecord.isValidServiceName("--help") == false)
        #expect(PhoneStatusBridgeConfigRecord.isValidServiceName("-foo") == false)
        #expect(PhoneStatusBridgeConfigRecord.isValidServiceName("_bar") == false)
        #expect(PhoneStatusBridgeConfigRecord.sanitizeServiceName("--help") == "rhythm")
        #expect(PhoneStatusBridgeConfigRecord.sanitizeServiceName("_bar") == "rhythm")
    }

    @Test("PhoneStatusHTTPCodec enforces GET/HEAD read-only routes, 405, 404, 400, security headers, relative links, and zero secret leaks")
    func httpCodecSecurityAndPrivacyContract() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        try fx.manager.saveShutdownNote(
            stoppedAt: "SECRET_STOP",
            tomorrowFirstStep: "SECRET_STEP",
            todayOneWin: "SECRET_WIN",
            strayThoughts: "SECRET_STRAY",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )
        try fx.manager.appendNightBrainDump("SECRET_BRAIN_DUMP")
        let snapshot = fx.manager.buildPhoneStatusSnapshot()

        let statusResp = PhoneStatusHTTPCodec.handle(rawRequest: Data("GET /status.json HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
        #expect(statusResp.statusCode == 200)
        #expect(statusResp.headers["Cache-Control"] == "no-store")
        #expect(statusResp.headers["X-Content-Type-Options"] == "nosniff")
        #expect(statusResp.headers["Referrer-Policy"] == "no-referrer")
        #expect(statusResp.headers["Content-Type"] == "application/json; charset=utf-8")
        let statusBodyString = String(data: statusResp.body, encoding: .utf8) ?? ""
        for secret in ["SECRET_STOP", "SECRET_STEP", "SECRET_WIN", "SECRET_STRAY", "SECRET_BRAIN_DUMP", "SECRET_WORK_STAGE"] {
            #expect(!statusBodyString.contains(secret), "Leaked secret \(secret) in /status.json")
        }

        let headResp = PhoneStatusHTTPCodec.handle(rawRequest: Data("HEAD /status.json HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
        #expect(headResp.statusCode == 200)
        #expect(headResp.body.isEmpty)
        #expect(Int(headResp.headers["Content-Length"] ?? "0") ?? 0 > 0)

        let htmlResp = PhoneStatusHTTPCodec.handle(rawRequest: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
        #expect(htmlResp.statusCode == 200)
        let html = String(data: htmlResp.body, encoding: .utf8) ?? ""
        #expect(html.contains("./status.json"))
        #expect(html.contains("./manifest.json"))
        #expect(!html.localizedCaseInsensitiveContains("<script src=\"http"))
        #expect(!html.localizedCaseInsensitiveContains("SECRET_"))

        let manifestResp = PhoneStatusHTTPCodec.handle(rawRequest: Data("GET /manifest.json HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
        #expect(manifestResp.statusCode == 200)
        let manifest = String(data: manifestResp.body, encoding: .utf8) ?? ""
        #expect(manifest.contains("\"start_url\":\"./\"") || manifest.contains("\"start_url\": \"./\""))

        for verb in ["POST", "PUT", "DELETE", "PATCH", "OPTIONS"] {
            let denied = PhoneStatusHTTPCodec.handle(rawRequest: Data("\(verb) /status.json HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
            #expect(denied.statusCode == 405, "\(verb) must return 405")
            #expect(denied.headers["Allow"] == "GET, HEAD")
        }

        let notFound = PhoneStatusHTTPCodec.handle(rawRequest: Data("GET /unlock HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), snapshot: snapshot)
        #expect(notFound.statusCode == 404)

        let oversized = Data(repeating: 0x41, count: PhoneStatusHTTPCodec.maxRequestBytes + 1)
        let badReq = PhoneStatusHTTPCodec.handle(rawRequest: oversized, snapshot: snapshot)
        #expect(badReq.statusCode == 400)

        // LF-only request line, CSP header, header terminator helper, and bilingual PWA copy
        let lfOnly = PhoneStatusHTTPCodec.handle(rawRequest: Data("GET /status.json\nHost: localhost\n\n".utf8), snapshot: snapshot)
        #expect(lfOnly.statusCode == 200)
        #expect(htmlResp.headers["Content-Security-Policy"]?.contains("connect-src 'self'") == true)
        #expect(html.contains("navigator.language"))
        #expect(html.contains("phaseLabelEN"))
        #expect(PhoneStatusHTTPCodec.containsHeaderTerminator(Data("GET /\n\n".utf8)) == true)
        #expect(PhoneStatusHTTPCodec.containsHeaderTerminator(Data("GET / HTTP/1.1\r\n".utf8)) == false)
    }

    @Test("LivePhoneStatusHTTPServer serves loopback GET/405 and falls back to adjacent port on collision")
    func liveLoopbackServerAndPortCollisionFallback() async throws {
        let server1 = LivePhoneStatusHTTPServer(registrar: NoOpDevgateRouteRegistrar())
        let server2 = LivePhoneStatusHTTPServer(registrar: NoOpDevgateRouteRegistrar())
        defer {
            Task {
                await server1.stop()
                await server2.stop()
            }
        }

        let snapshot = PhoneStatusSnapshot(
            phase: .active,
            phaseLabelZH: "运动休息中",
            phaseLabelEN: "Exercise Break",
            blockName: "下午运动",
            isDryRun: false,
            isDeepWorkActive: false,
            endsAtISO8601: "2026-12-21T09:30:00Z",
            remainingSeconds: 1200,
            nextBlockName: "晚饭",
            nextBlockStartISO8601: "2026-12-21T10:30:00Z",
            todayExerciseSets: 4,
            updatedAtISO8601: "2026-12-21T09:10:00Z"
        )
        server1.updateSnapshot(snapshot)
        server2.updateSnapshot(snapshot)

        let basePort: UInt16 = 18432
        let state1 = await server1.start(preferredPort: basePort, registerWithDevgate: false, serviceName: "rhythm")
        guard case let .running(port1, localURL1, _, _) = state1 else {
            Issue.record("Expected server1 running, got \(state1)")
            return
        }
        #expect(localURL1.host == "127.0.0.1")

        let (data, response) = try await URLSession.shared.data(from: localURL1.appendingPathComponent("status.json"))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let fetched = try JSONDecoder().decode(PhoneStatusSnapshot.self, from: data)
        #expect(fetched.phase == .active)
        #expect(fetched.todayExerciseSets == 4)

        var postReq = URLRequest(url: localURL1.appendingPathComponent("status.json"))
        postReq.httpMethod = "POST"
        let (_, postResp) = try await URLSession.shared.data(for: postReq)
        #expect((postResp as? HTTPURLResponse)?.statusCode == 405)

        // Live fragmented TCP request regression test (review item #3)
        let fragResponse = try await Self.sendFragmentedHTTPRequest(
            port: port1,
            chunks: [
                Data("GET /sta".utf8),
                Data("tus.json HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
            ]
        )
        let fragText = String(data: fragResponse, encoding: .utf8) ?? ""
        #expect(fragText.hasPrefix("HTTP/1.1 200 OK"))
        #expect(fragText.contains("\"todayExerciseSets\":4"))

        // Start second server on same preferredPort -> must auto-fallback to adjacent free port
        let state2 = await server2.start(preferredPort: port1, registerWithDevgate: false, serviceName: "rhythm")
        guard case let .running(port2, _, _, _) = state2 else {
            Issue.record("Expected server2 fallback running, got \(state2)")
            return
        }
        #expect(port2 != port1)

        await server1.stop()
        #expect(server1.currentState == .stopped)
        await server2.stop()
        #expect(server2.currentState == .stopped)
    }

    @Test("DailyRhythmScheduler.nextUpcomingBlock handles same-day, skipped weekdays, and midnight rollover")
    func schedulerNextUpcomingBlock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let scheduler = DailyRhythmScheduler()

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = false
        var exercise = RhythmBlockRecord.afternoonExerciseTemplate(name: "Exercise")
        exercise.startMinutes = 990 // 16:30
        exercise.endMinutes = 1050  // 17:30
        exercise.activeWeekdays = [2, 4] // Monday, Wednesday
        var sleep = RhythmBlockRecord.sleepTemplate(name: "Sleep")
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.activeWeekdays = Set(1...7)
        cfg.blocks = [exercise, sleep]

        // Monday 2026-12-21 16:00
        let mon1600 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 0))!
        #expect(scheduler.nextUpcomingBlock(config: cfg, at: mon1600, calendar: calendar) == nil)

        cfg.masterEnabled = true
        let next1 = scheduler.nextUpcomingBlock(config: cfg, at: mon1600, calendar: calendar)
        #expect(next1?.block.name == "Exercise")

        // Tuesday 2026-12-22 16:00 -> Exercise disabled on Tuesday -> picks Sleep 23:00
        let tue1600 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 16, minute: 0))!
        let next2 = scheduler.nextUpcomingBlock(config: cfg, at: tue1600, calendar: calendar)
        #expect(next2?.block.name == "Sleep")
    }

    @Test("3-Layer Lock-Screen Synergy: break keep-awake, Sleep settle-delay auto-action (suppressed in Dry-Run), interaction reset, pass-modal pause, and 0s unlock re-cover vs morning expiry")
    func threeLayerLockScreenSynergyLifecycle() async throws {
        let fx = try await makeFixture(sleepSettleDelayOverrideSeconds: 0.08)
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        exercise.fallbackRestStageID = fx.restStage.id.rawValue
        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [exercise, sleep]
        cfg.curtainLockPolicy = CurtainLockPolicyRecord(
            keepAwakeDuringBreak: true,
            autoActionOnSleepSettle: .displaySleep,
            settleDelayMinutes: 3,
            reCoverOnUnlock: true
        )
        try fx.manager.applyConfiguration(cfg)

        // Layer 1: Formal Exercise curtain acquires keep-awake assertion; Sleep does not.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 35))!
        await fx.manager.reconcileNow()
        #expect(fx.lock.isDisplayAwakeAssertionHeld == true)

        await fx.manager.snoozeActiveBlock(minutes: 5)
        #expect(fx.lock.isDisplayAwakeAssertionHeld == false)

        // Layer 2 (Dry-Run suppression): Sleep settle timer MUST NOT fire while Dry-Run is active.
        try fx.manager.applyConfiguration({
            var d = cfg
            d.dryRunModeEnabled = true
            return d
        }())
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 10))!
        await fx.manager.reconcileNow()
        try await Task.sleep(for: .milliseconds(160))
        #expect(fx.lock.displaySleepCalls == 0)
        #expect(fx.lock.lockScreenCalls == 0)

        // Layer 2 (Formal Sleep): displaySleep fires after settle delay; pass modal pauses it; screenLocked cancels it.
        try fx.manager.applyConfiguration(cfg)
        fx.manager.setCurtainPassModalOpen(true)
        await fx.manager.reconcileNow()
        try await Task.sleep(for: .milliseconds(150))
        #expect(fx.lock.displaySleepCalls == 0)

        fx.manager.setCurtainPassModalOpen(false)
        fx.manager.notifyCurtainUserInteraction()
        await waitUntil { fx.lock.displaySleepCalls == 1 }
        #expect(fx.lock.displaySleepCalls == 1)
        #expect(fx.lock.isDisplayAwakeAssertionHeld == false)

        // Switch autoAction to .lockScreen
        try fx.manager.updateCurtainLockPolicy { $0.autoActionOnSleepSettle = .lockScreen }
        fx.manager.notifyCurtainUserInteraction()
        await waitUntil { fx.lock.lockScreenCalls == 1 }
        #expect(fx.lock.lockScreenCalls == 1)

        // Wake while still on OS lock screen MUST keep isSystemScreenLocked == true and skip premature re-cover
        var reCoverCount = 0
        fx.manager.onForceReCoverCurtain = { reCoverCount += 1 }
        await fx.manager.handleSystemLifecycleEvent(.screenLocked)
        #expect(fx.manager.isSystemScreenLocked == true)
        await fx.manager.handleSystemLifecycleEvent(.screensDidWake, isCurrentlyLocked: true)
        #expect(fx.manager.isSystemScreenLocked == true)
        #expect(reCoverCount == 0)
        await fx.manager.handleSystemLifecycleEvent(.screenUnlocked)
        #expect(fx.manager.isSystemScreenLocked == false)
        #expect(reCoverCount == 1)

        // Live updateCurtainLockPolicy restarts active Sleep settle timer immediately with new action
        let lockCallsBefore = fx.lock.lockScreenCalls
        try fx.manager.updateCurtainLockPolicy { $0.autoActionOnSleepSettle = .displaySleep }
        try fx.manager.updateCurtainLockPolicy { $0.autoActionOnSleepSettle = .lockScreen }
        await waitUntil { fx.lock.lockScreenCalls == lockCallsBefore + 1 }
        #expect(fx.lock.lockScreenCalls == lockCallsBefore + 1)

        // Advance past morning end while locked -> unlock reconciles into Morning Handoff WITHOUT re-cover.
        await fx.manager.handleSystemLifecycleEvent(.screenLocked)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 5))!
        await fx.manager.handleSystemLifecycleEvent(.screenUnlocked)
        #expect(reCoverCount == 1)
        #expect(fx.manager.currentPhase == .idle)
        #expect(fx.manager.shouldShowMorningCheckIn == true)

        // Safe recovery releases assertion cleanly.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 16, minute: 35))!
        try fx.manager.applyConfiguration(cfg)
        await fx.manager.reconcileNow()
        #expect(fx.lock.isDisplayAwakeAssertionHeld == true)
        await fx.manager.performSafeRecovery()
        #expect(fx.lock.isDisplayAwakeAssertionHeld == false)
    }

    @Test("performSafeRecovery during in-flight PhoneStatusServer.start stops the late-bound server and leaves state stopped")
    func safeRecoveryDuringInFlightPhoneBridgeStartStopsLateServer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-w1-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        let store = DailyRhythmStore(paths: paths)
        let skyLight = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, watchdog: nil)
        let stageManager = StageManager(
            stageStore: StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            windowStash: stash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: []),
            windowTracker: FakeWindowTracker(),
            windowAccessibility: FakeWindowFrameApplier(),
            stashJournal: stashJournal
        )

        let slowServer = ControlledSlowPhoneStatusServer()
        let manager = DailyRhythmManager(
            store: store,
            stageManager: stageManager,
            ddcController: NoOpDisplayBrightnessController(),
            shortcutRunner: NoOpSystemShortcutRunner(),
            remoteController: NoOpRemoteEntrypointController(),
            audioGuide: NoOpSleepAudioGuide(),
            lockController: NoOpSystemLockAndWakeController(),
            phoneStatusServer: slowServer,
            scheduler: DailyRhythmScheduler()
        )
        await manager.start()

        let startTask = Task { @MainActor in
            try await manager.updatePhoneStatusBridgeConfig { $0.enabled = true }
        }
        await slowServer.waitUntilStartEntered()

        await manager.performSafeRecovery()
        let stopsAfterRecovery = slowServer.stopCount
        #expect(stopsAfterRecovery == 1)
        #expect(manager.phoneStatusState == .stopped)

        // Release the in-flight start() AFTER performSafeRecovery() already completed.
        slowServer.resumeStart(port: 18445)
        try await startTask.value

        #expect(slowServer.stopCount >= stopsAfterRecovery + 1)
        #expect(slowServer.currentState == .stopped)
        #expect(manager.phoneStatusState == .stopped)
    }

    private final class ControlledSlowPhoneStatusServer: PhoneStatusServing, @unchecked Sendable {
        private struct State: Sendable {
            var serverState: PhoneStatusServerState = .stopped
            var startEntered = false
            var stopCount = 0
            var enteredWaiters: [CheckedContinuation<Void, Never>] = []
            var startGate: CheckedContinuation<UInt16, Never>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var currentState: PhoneStatusServerState {
            state.withLock { $0.serverState }
        }

        var stopCount: Int {
            state.withLock { $0.stopCount }
        }

        func updateSnapshot(_ snapshot: PhoneStatusSnapshot) {}

        func waitUntilStartEntered() async {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { s -> Bool in
                    if s.startEntered { return true }
                    s.enteredWaiters.append(continuation)
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        }

        func resumeStart(port: UInt16) {
            let cont = state.withLock { s -> CheckedContinuation<UInt16, Never>? in
                let c = s.startGate
                s.startGate = nil
                return c
            }
            cont?.resume(returning: port)
        }

        func start(
            preferredPort: UInt16,
            registerWithDevgate: Bool,
            serviceName: String
        ) async -> PhoneStatusServerState {
            let port = await withCheckedContinuation { (continuation: CheckedContinuation<UInt16, Never>) in
                let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                    s.startEntered = true
                    s.startGate = continuation
                    let w = s.enteredWaiters
                    s.enteredWaiters.removeAll()
                    return w
                }
                for waiter in waiters { waiter.resume() }
            }
            let running = PhoneStatusServerState.running(
                port: port,
                localURL: URL(string: "http://127.0.0.1:\(port)/")!,
                privateURL: nil,
                warning: nil
            )
            state.withLock { $0.serverState = running }
            return running
        }

        func stop() async {
            state.withLock { s in
                s.stopCount += 1
                s.serverState = .stopped
            }
        }
    }

    private static func sendFragmentedHTTPRequest(port: UInt16, chunks: [Data]) async throws -> Data {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "PhoneStatusTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port"])
        }
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "com.openstage.phone-status-frag-test")
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.stateUpdateHandler = nil
                    cont.resume()
                case .failed(let error):
                    connection.stateUpdateHandler = nil
                    cont.resume(throwing: error)
                case .cancelled:
                    connection.stateUpdateHandler = nil
                    cont.resume(throwing: NSError(domain: "PhoneStatusTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cancelled"]))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        for (index, chunk) in chunks.enumerated() {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                connection.send(content: chunk, completion: .contentProcessed { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                })
            }
            if index + 1 < chunks.count {
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        var response = Data()
        while true {
            let (data, isComplete, error) = await withCheckedContinuation { (cont: CheckedContinuation<(Data, Bool, Error?), Never>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { content, _, complete, err in
                    cont.resume(returning: (content ?? Data(), complete, err))
                }
            }
            response.append(data)
            if isComplete || error != nil {
                break
            }
        }
        return response
    }
}
