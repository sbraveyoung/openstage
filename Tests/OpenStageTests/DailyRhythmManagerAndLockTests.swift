import Foundation
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

@Suite("Daily Rhythm Manager, Stage Guard, Commitment Lock & Emergency Pass Tests")
@MainActor
struct DailyRhythmManagerAndLockTests {
    private final class MockDDC: DisplayBrightnessControlling, @unchecked Sendable {
        var status: DisplayDDCStatus = .supported(displays: [
            DisplayBrightnessReading(displayKey: "dcp-dell", displayName: "DELL U2725QE", current: 70, maximum: 100)
        ])
        private let lock = NSLock()
        private var currentBrightness = 70
        var setCalls: [(displayKey: String, value: Int, maximum: Int)] = []
        var shouldFailSet = false

        func probeExternalDisplays() async -> DisplayDDCStatus { status }

        func readBrightness(displayKey: String) async -> DisplayBrightnessReading? {
            let cur = lock.withLock { currentBrightness }
            return DisplayBrightnessReading(displayKey: displayKey, displayName: "DELL U2725QE", current: cur, maximum: 100)
        }

        func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool {
            lock.withLock {
                if shouldFailSet { return false }
                currentBrightness = value
                setCalls.append((displayKey, value, maximum))
                return true
            }
        }
    }

    private final class MockShortcutRunner: SystemShortcutRunning, @unchecked Sendable {
        var available: [String] = ["睡眠", "起床恢复"]
        var executed: [String] = []
        var shouldFail = false

        func listShortcuts() async -> Result<[String], ShortcutRunnerError> {
            .success(available)
        }

        func runShortcut(named name: String, timeout: Duration) async -> ShortcutExecutionRecord {
            executed.append(name)
            return ShortcutExecutionRecord(
                hookKey: "test",
                shortcutName: name,
                succeeded: !shouldFail,
                message: shouldFail ? "missing shortcut" : "OK",
                executedAt: Date()
            )
        }
    }

    private final class MockRemoteController: RemoteEntrypointControlling, @unchecked Sendable {
        var runningApps: Set<String> = ["com.example.orca-ui"]
        var terminated: [String] = []
        var relaunched: [String] = []
        var shouldFailTerminate = false
        var shouldFailRelaunch = false
        var observerActive = false
        var interceptedHandler: (@MainActor (String) -> Void)?
        var blockedProvider: (@Sendable () -> Set<String>)?

        func isTargetProtected(kind: RemoteEntrypointKind, identifier: String) -> Bool {
            RemoteEntrypointSafetyDenylist.isProtected(kind: kind, identifier: identifier)
        }

        func runningInteractiveAppIdentifiers(matching targetBundleIDs: Set<String>) -> [String] {
            runningApps.intersection(targetBundleIDs).sorted()
        }

        func terminateInteractiveApp(bundleIdentifier: String) -> Bool {
            guard !shouldFailTerminate else { return false }
            guard !isTargetProtected(kind: .interactiveApp, identifier: bundleIdentifier) else { return false }
            guard runningApps.contains(bundleIdentifier) else { return false }
            runningApps.remove(bundleIdentifier)
            terminated.append(bundleIdentifier)
            return true
        }

        func relaunchInteractiveApp(bundleIdentifier: String) async -> Bool {
            guard !shouldFailRelaunch else { return false }
            runningApps.insert(bundleIdentifier)
            relaunched.append(bundleIdentifier)
            return true
        }

        func isUserServiceRunning(label: String) async -> Bool { false }
        func pauseUserService(label: String) async -> Bool { false }
        func resumeUserService(label: String) async -> Bool { false }

        func startRelaunchObserver(
            blockedBundleIDsProvider: @escaping @Sendable () -> Set<String>,
            onRelaunchIntercepted: @escaping @MainActor (String) -> Void
        ) {
            observerActive = true
            blockedProvider = blockedBundleIDsProvider
            interceptedHandler = onRelaunchIntercepted
        }

        func stopRelaunchObserver() {
            observerActive = false
            blockedProvider = nil
            interceptedHandler = nil
        }
    }

    private final class ClockBox: @unchecked Sendable {
        var now: Date
        init(_ date: Date) { self.now = date }
    }

    private func makeFixture() async throws -> (
        root: URL,
        manager: DailyRhythmManager,
        clock: ClockBox,
        calendar: Calendar,
        ddc: MockDDC,
        shortcuts: MockShortcutRunner,
        remote: MockRemoteController,
        audio: NoOpSleepAudioGuide,
        store: DailyRhythmStore,
        stageManager: StageManager,
        workStage: Stage,
        restStage: Stage
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-drm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppSupportPaths(rootURL: root)
        let store = DailyRhythmStore(paths: paths)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let initialNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 21, minute: 0))!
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
        let workStage = try await stageManager.createStage(name: "工作", switchToNewStage: true)
        let restStage = try await stageManager.createStage(name: "休息", switchToNewStage: false)

        let ddc = MockDDC()
        let shortcuts = MockShortcutRunner()
        let remote = MockRemoteController()
        let audio = NoOpSleepAudioGuide()

        let manager = DailyRhythmManager(
            store: store,
            stageManager: stageManager,
            ddcController: ddc,
            shortcutRunner: shortcuts,
            remoteController: remote,
            audioGuide: audio,
            now: { clock.now },
            calendar: calendar
        )
        return (root, manager, clock, calendar, ddc, shortcuts, remote, audio, store, stageManager, workStage, restStage)
    }

    @Test("Full Sleep lifecycle handles DDC capture/restore, Stage lock, selective remote quit/relaunch, morning handoff & check-in")
    func fullSleepLifecycle() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let target = RemoteEntrypointTargetRecord(
            kind: .interactiveApp,
            identifier: "com.example.orca-ui",
            displayName: "Orca UI"
        )
        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan?.currentEffectiveStartMinutes = 1380 // 23:00
        sleep.gradualPlan?.currentEffectiveEndMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue
        sleep.remoteTargetIDs = [target.id]
        sleep.onWindDownStartShortcutName = "睡眠"
        sleep.onStartShortcutName = "睡眠"
        sleep.onEndShortcutName = "起床恢复"

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        cfg.remoteTargets = [target]
        try fx.manager.applyConfiguration(cfg)
        fx.manager.attachStageSwitchGuard()

        // 22:00 -> preWindDownCue ("No New Big Task" nudge once)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 0))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .preWindDownCue)
        #expect(fx.manager.activeCircadianNudge?.kind == .noNewBigTask)

        // 22:40 -> windDown (shortcut fired, DDC captured before dim, warm tint active)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 40))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .windDown)
        #expect(fx.manager.warmTintOpacity > 0)
        #expect(fx.ddc.setCalls.last?.value == 15)
        #expect(fx.manager.runtimeState.savedDisplayBrightnessEntries.first?.originalBrightness == 70)
        for _ in 0..<20 where !fx.shortcuts.executed.contains("睡眠") {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(fx.shortcuts.executed.contains("睡眠"))

        // Save Shutdown Note with phone parked & manual lamp dimmed
        try fx.manager.saveShutdownNote(
            stoppedAt: "Batch 3",
            tomorrowFirstStep: "Verify DDC live",
            strayThoughts: "Drink water",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )

        // 22:57 -> pre-disconnect warning active
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 57))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.isInPreDisconnectWarning == true)

        // 23:05 -> active Sleep (switch to Rest Stage, block Work Stage, quit Orca UI, overlay on)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 5))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .active)
        #expect(fx.stageManager.activeStageID == fx.restStage.id)
        let blockedSwitch = try await fx.stageManager.switchToStage(fx.workStage.id, reason: .shortcut)
        #expect(blockedSwitch == .cancelled)
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(fx.remote.terminated == ["com.example.orca-ui"])
        #expect(fx.remote.observerActive == true)
        #expect(fx.manager.shouldInterceptQuit() == true)

        // Brain dump append
        try fx.manager.appendNightBrainDump("Test idea at night")
        #expect(fx.manager.journal.brainDumpEntries.count == 1)

        // 07:05 next morning -> ended (relaunch Orca UI, restore DDC to 70, morning handoff queued)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 5))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .idle)
        #expect(fx.manager.journal.complianceHistory.last?.completedWithoutExcessOverride == true)
        #expect(fx.remote.relaunched == ["com.example.orca-ui"])
        #expect(fx.remote.observerActive == false)
        #expect(fx.ddc.setCalls.last?.value == 70)
        #expect(fx.manager.pendingMorningShutdownNote?.tomorrowFirstStep == "Verify DDC live")
        #expect(fx.manager.shouldShowMorningCheckIn == true)
        #expect(fx.manager.shouldInterceptQuit() == false)

        // Submit Morning Check-In with phone-free bed == true
        try fx.manager.submitMorningCheckIn(sleepOnsetEase: 4, morningEnergy: 5, phoneFreeInBed: true)
        #expect(fx.manager.shouldShowMorningCheckIn == false)
        #expect(fx.manager.sevenDayTrend().phoneFreeBedStreak >= 1)
    }

    @Test("Afternoon Exercise locks Work Stage and shows overlay while keeping remote interactive apps online")
    func afternoonExerciseKeepsRemoteOnline() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let target = RemoteEntrypointTargetRecord(
            kind: .interactiveApp,
            identifier: "com.example.orca-ui",
            displayName: "Orca UI"
        )
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [exercise]
        cfg.remoteTargets = [target]
        try fx.manager.applyConfiguration(cfg)
        fx.manager.attachStageSwitchGuard()

        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 40))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .active)
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(fx.remote.terminated.isEmpty)
        #expect(fx.remote.runningApps.contains("com.example.orca-ui"))
    }

    @Test("Commitment Lock stages weakening edits to Effective Tomorrow and Emergency Pass enforces 60s, phrase, 15m pass, and quota")
    func commitmentLockAndEmergencyPass() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue
        sleep.maxEmergencyPassesPerBlock = 1
        sleep.emergencyPassDurationMinutes = 15

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        try fx.manager.applyConfiguration(cfg)
        fx.manager.attachStageSwitchGuard()

        // 22:35 (25m before 23:00 -> within 30m Commitment Lock window).
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 35))!
        await fx.manager.reconcileNow()

        var weakened = sleep
        weakened.enabled = false
        let outcome = try fx.manager.requestUpdateBlock(weakened)
        #expect(outcome == .stagedForTomorrow)
        #expect(fx.manager.configuration.blocks.first?.enabled == true)
        #expect(fx.manager.configuration.pendingEdits.count == 1)

        // Disabling master switch during lock also stages.
        let masterOutcome = try fx.manager.requestSetMasterEnabled(false)
        #expect(masterOutcome == .stagedForTomorrow)
        #expect(fx.manager.configuration.masterEnabled == true)

        // Cancel pending edits.
        if let pendingID = fx.manager.configuration.pendingEdits.first?.id {
            try fx.manager.cancelPendingEdit(id: pendingID)
        }
        #expect(fx.manager.configuration.pendingEdits.count == 1)

        // Enter active curfew at 23:10.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 10))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .active)

        // Reject early (<60s) or wrong phrase Emergency Pass.
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        let tooEarly = try fx.manager.confirmEmergencyPass(
            elapsedSeconds: 30,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "check",
            kind: .temporaryPass
        )
        #expect(tooEarly == .countdownIncomplete(remaining: 30))

        let wrongPhrase = try fx.manager.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: "wrong",
            expectedPhrase: phrase,
            reason: "check",
            kind: .temporaryPass
        )
        #expect(wrongPhrase == .phraseMismatch)

        // Valid pass lifts overlay/guard for 15 min.
        let granted = try fx.manager.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "urgent deploy",
            kind: .temporaryPass
        )
        #expect(granted == .granted(expiresAt: fx.clock.now.addingTimeInterval(15 * 60)))
        #expect(fx.manager.currentPhase == .temporaryPass)
        #expect(fx.manager.shouldShowFullScreenOverlay == false)
        #expect(fx.manager.shouldInterceptQuit() == false)

        // After 15 min -> automatically re-enforces.
        fx.clock.now = fx.clock.now.addingTimeInterval(16 * 60)
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .active)
        #expect(fx.manager.shouldShowFullScreenOverlay == true)

        // 2nd pass denied under quota == 1.
        let exhausted = try fx.manager.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "again",
            kind: .temporaryPass
        )
        #expect(exhausted == .quotaExhausted)

        // Safe recovery restores everything cleanly.
        await fx.manager.performSafeRecovery()
        #expect(fx.manager.currentPhase == .idle)
        #expect(fx.manager.configuration.masterEnabled == false)
    }

    @Test("Startup reconciliation restores closed remote apps & DDC brightness after crash past block expiry")
    func crashRecoveryRestoresClosedTargetsAndBrightness() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var runtime = DailyRhythmRuntimeStateRecord.idle
        runtime.phase = .active
        runtime.cycleKey = "2026-12-20"
        runtime.closedAppIdentifiers = ["com.example.orca-ui"]
        runtime.savedDisplayBrightnessEntries = [
            DisplayBrightnessRestoreEntry(displayKey: "dcp-dell", originalBrightness: 68, maxBrightness: 100)
        ]
        try fx.store.saveRuntimeState(runtime)
        fx.remote.runningApps.remove("com.example.orca-ui")

        let reloaded = DailyRhythmManager(
            store: fx.store,
            stageManager: fx.stageManager,
            ddcController: fx.ddc,
            shortcutRunner: fx.shortcuts,
            remoteController: fx.remote,
            audioGuide: fx.audio,
            now: { fx.clock.now },
            calendar: fx.calendar
        )
        await reloaded.reconcileNow()
        #expect(fx.remote.relaunched == ["com.example.orca-ui"])
        #expect(fx.ddc.setCalls.last?.value == 68)
        #expect(reloaded.runtimeState.closedAppIdentifiers.isEmpty)
        #expect(reloaded.runtimeState.savedDisplayBrightnessEntries.isEmpty)
    }

    @Test("Bedside Phone 5-step checklist, Test Display Dimming, and Test Shortcut persist cleanly")
    func checklistAndDiagnosticsActions() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        try fx.manager.updateBedsidePhoneChecklist { checklist in
            checklist.iCloudFocusShared = true
            checklist.sleepFocusGrayscaleConfigured = true
            checklist.screenTimeLimitsConfigured = true
            checklist.chargerOutsideBedReach = true
            checklist.morningAutoReverseConfigured = true
        }
        #expect(fx.manager.configuration.bedsidePhoneChecklist.isComplete == true)

        let dimResult = await fx.manager.testDisplayDimming()
        #expect(dimResult.succeeded == true)
        #expect(fx.ddc.setCalls.count == 2) // dim then restore

        let scResult = await fx.manager.testShortcut(named: "睡眠")
        #expect(scResult.succeeded == true)
        #expect(fx.shortcuts.executed.contains("睡眠"))
    }

    @Test("Commitment Lock blocks weekday removal, category downgrade, gradual disable/pause, cross-midnight shortening, and 00:00:01 pending edit application")
    func commitmentLockHardenedAgainstBypasses() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan?.currentEffectiveStartMinutes = 1380 // 23:00
        sleep.gradualPlan?.currentEffectiveEndMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        try fx.manager.applyConfiguration(cfg)

        // 23:30 inside active Sleep curfew (cycleKey 2026-12-21).
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 30))!
        await fx.manager.reconcileNow()

        var dropWeekday = sleep
        dropWeekday.activeWeekdays.remove(2) // Monday 2026-12-21
        #expect(try fx.manager.requestUpdateBlock(dropWeekday) == .stagedForTomorrow)

        var downgradeCategory = sleep
        downgradeCategory.category = .custom
        #expect(try fx.manager.requestUpdateBlock(downgradeCategory) == .stagedForTomorrow)

        var disableGradual = sleep
        disableGradual.gradualPlan?.enabled = false
        #expect(try fx.manager.requestUpdateBlock(disableGradual) == .stagedForTomorrow)

        var pauseGradual = sleep
        pauseGradual.gradualPlan?.paused = true
        #expect(try fx.manager.requestUpdateBlock(pauseGradual) == .stagedForTomorrow)

        var shortenCrossMidnight = sleep
        shortenCrossMidnight.gradualPlan = nil
        shortenCrossMidnight.startMinutes = 1380 // 23:00
        shortenCrossMidnight.endMinutes = 1385   // 23:05 (was 07:00 -> raw endMinutes > old endMinutes)
        #expect(try fx.manager.requestUpdateBlock(shortenCrossMidnight) == .stagedForTomorrow)

        // 00:00:01 next calendar day while Sleep block is still locked -> staged edits MUST remain deferred!
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 0, minute: 0, second: 1))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.currentPhase == .active)
        #expect(fx.manager.configuration.blocks.first?.enabled == true)
        #expect(fx.manager.configuration.pendingEdits.isEmpty == false)
    }

    @Test("Mid-block restart re-enforces Stage lock and relaunch observer without re-firing onStart, honors autoRestoreOnEnd, and retains failed restore entries")
    func midBlockRestartPartialRestoreAndAutoRestoreFlag() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        let autoRestoreTarget = RemoteEntrypointTargetRecord(
            kind: .interactiveApp,
            identifier: "com.example.orca-ui",
            displayName: "Orca UI",
            autoRestoreOnEnd: true
        )
        let stayClosedTarget = RemoteEntrypointTargetRecord(
            kind: .interactiveApp,
            identifier: "com.example.stay-closed",
            displayName: "Stay Closed",
            autoRestoreOnEnd: false
        )
        fx.remote.runningApps.insert("com.example.stay-closed")

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue
        sleep.remoteTargetIDs = [autoRestoreTarget.id, stayClosedTarget.id]
        sleep.onStartShortcutName = "睡眠"

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        cfg.remoteTargets = [autoRestoreTarget, stayClosedTarget]
        try fx.manager.applyConfiguration(cfg)

        // Simulate crash persisted as already .active, then fresh manager instance starts mid-block at 23:30.
        var crashedRuntime = DailyRhythmRuntimeStateRecord.idle
        crashedRuntime.phase = .active
        crashedRuntime.activeBlockID = sleep.id
        crashedRuntime.cycleKey = "2026-12-21"
        try fx.store.saveRuntimeState(crashedRuntime)

        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 30))!
        let restarted = DailyRhythmManager(
            store: fx.store,
            stageManager: fx.stageManager,
            ddcController: fx.ddc,
            shortcutRunner: fx.shortcuts,
            remoteController: fx.remote,
            audioGuide: fx.audio,
            now: { fx.clock.now },
            calendar: fx.calendar
        )
        await restarted.reconcileNow()
        #expect(fx.stageManager.activeStageID == fx.restStage.id)
        #expect(fx.remote.observerActive == true)
        #expect(restarted.runtimeState.closedAppIdentifiers == ["com.example.orca-ui"])
        #expect(!restarted.runtimeState.closedAppIdentifiers.contains("com.example.stay-closed"))

        // When terminate fails, write-ahead entry is rolled back cleanly.
        let failTarget = RemoteEntrypointTargetRecord(
            kind: .interactiveApp,
            identifier: "com.example.fail-close",
            displayName: "Fail Close",
            autoRestoreOnEnd: true
        )
        fx.remote.shouldFailTerminate = true
        fx.remote.runningApps.insert("com.example.fail-close")
        var cfgWithFail = restarted.configuration
        cfgWithFail.remoteTargets.append(failTarget)
        cfgWithFail.blocks[0].remoteTargetIDs.append(failTarget.id)
        try restarted.applyConfiguration(cfgWithFail)
        // Wait for the initial async onStart shortcut before recording baseline count.
        for _ in 0..<20 where !fx.shortcuts.executed.contains("睡眠") {
            try? await Task.sleep(for: .milliseconds(5))
        }
        // Force a temporary pass round-trip to re-enter .active without re-firing onStart shortcut.
        let startCountBeforePass = fx.shortcuts.executed.filter { $0 == "睡眠" }.count
        #expect(startCountBeforePass == 1)
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        _ = try restarted.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "check no duplicate onStart",
            kind: .temporaryPass
        )
        fx.clock.now = fx.clock.now.addingTimeInterval(16 * 60)
        await restarted.reconcileNow()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!restarted.runtimeState.closedAppIdentifiers.contains("com.example.fail-close"))
        #expect(fx.shortcuts.executed.filter { $0 == "睡眠" }.count == startCountBeforePass)

        // Partial restore failure at 07:05 retains failed app and failed display entries.
        fx.remote.shouldFailTerminate = false
        fx.remote.shouldFailRelaunch = true
        fx.ddc.shouldFailSet = true
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 5))!
        await restarted.reconcileNow()
        #expect(restarted.runtimeState.closedAppIdentifiers == ["com.example.orca-ui"])
        #expect(restarted.runtimeState.savedDisplayBrightnessEntries.count == 1)

        // Subsequent recovery succeeds and clears ledgers.
        fx.remote.shouldFailRelaunch = false
        fx.ddc.shouldFailSet = false
        await restarted.reconcileNow()
        #expect(restarted.runtimeState.closedAppIdentifiers.isEmpty)
        #expect(restarted.runtimeState.savedDisplayBrightnessEntries.isEmpty)

        // Compliance check: a temporary pass was used during this cycle -> false.
        #expect(restarted.journal.complianceHistory.last?.completedWithoutExcessOverride == false)
    }

    @Test("Emergency Pass marks Sleep night non-compliant, Wind-Down dismissal suppresses re-show, and testDisplayDimming never brightens dim displays")
    func passNonComplianceWindDownDismissAndDimClamp() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.windDownMinutes = 25
        sleep.maxEmergencyPassesPerBlock = 2
        sleep.fallbackRestStageID = fx.restStage.id.rawValue

        var exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        exercise.startMinutes = 435 // 07:15
        exercise.endMinutes = 445   // 07:25
        exercise.windDownMinutes = 0

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep, exercise]
        cfg.circadianDisplay.targetBrightnessPercent = 30
        try fx.manager.applyConfiguration(cfg)

        // Dim display already below target (20% < 30%) -> must dim down to 10%, never brighten to 30%.
        fx.ddc.status = .supported(displays: [
            DisplayBrightnessReading(displayKey: "dcp-dell", displayName: "DELL U2725QE", current: 20, maximum: 100)
        ])
        let dimResult = await fx.manager.testDisplayDimming()
        #expect(dimResult.succeeded == true)
        #expect(fx.ddc.setCalls.first?.value == 10)
        #expect(fx.ddc.setCalls.last?.value == 20)

        // Wind-Down dismissal holds during current cycle until explicitly cleared.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 40))!
        await fx.manager.reconcileNow()
        try fx.manager.saveShutdownNote(
            stoppedAt: "Tests",
            tomorrowFirstStep: "Verify check-in",
            strayThoughts: "",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )
        #expect(fx.manager.shouldShowWindDownCard == true)
        fx.manager.dismissWindDownCardForCurrentCycle()
        #expect(fx.manager.shouldShowWindDownCard == false)
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowWindDownCard == false)
        fx.manager.clearWindDownDismissal()
        #expect(fx.manager.shouldShowWindDownCard == true)

        // Active Sleep -> take 1 emergency pass -> end cycle -> wasCompliant must be false.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 10))!
        await fx.manager.reconcileNow()
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        let passOutcome = try fx.manager.confirmEmergencyPass(
            elapsedSeconds: 60,
            typedPhrase: phrase,
            expectedPhrase: phrase,
            reason: "test",
            kind: .temporaryPass
        )
        if case .granted = passOutcome {} else { Issue.record("Expected granted pass") }

        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 5))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.journal.complianceHistory.last?.completedWithoutExcessOverride == false)

        // Run & finish an Exercise block afterward so complianceHistory.last is Exercise, not Sleep.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 16))!
        await fx.manager.reconcileNow()
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 30))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.journal.complianceHistory.last?.blockID == exercise.id)

        try fx.manager.submitMorningCheckIn(sleepOnsetEase: 4, morningEnergy: 4, phoneFreeInBed: true)
        let sleepEntry = fx.manager.journal.complianceHistory.first { $0.blockID == sleep.id }
        let exerciseEntry = fx.manager.journal.complianceHistory.first { $0.blockID == exercise.id }
        #expect(sleepEntry?.phoneFreeInBed == true)
        #expect(exerciseEntry?.phoneFreeInBed == nil)
    }

    @Test("V2 Dry-Run mode never locks or disconnects, allows immediate edits/deletes, supports idempotent templates, Sleep-only Shutdown Note, Snooze, Exercise Snacks, Eye Care, and Deep Work Shield")
    func v2DryRunTemplatesHealthAndDeepWork() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        #expect(fx.manager.isDryRunActive == true)

        // Idempotent built-in template selection never duplicates.
        let sleepA = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        let first = try fx.manager.addOrSelectTemplateBlock(sleepA)
        #expect(first.outcome == .appliedImmediately)
        let second = try fx.manager.addOrSelectTemplateBlock(.sleepTemplate())
        #expect(second.blockID == first.blockID)
        #expect(fx.manager.configuration.blocks.count == 1)

        // Exercise wind-down shows upcoming break banner, NOT Shutdown Note.
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        _ = try fx.manager.addOrSelectTemplateBlock(exercise)
        _ = try fx.manager.requestSetMasterEnabled(true)

        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 27))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowWindDownCard == false)
        #expect(fx.manager.shouldShowUpcomingBreakBanner == true)

        // During Dry-Run active Exercise: shows real popup/curtain with zero lock, zero quit block, and allows instant exit!
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 35))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.isStageLocked(fx.workStage.id) == false)
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(fx.manager.isDryRunScheduledPopupActive == true)
        #expect(fx.manager.shouldInterceptQuit() == false)
        #expect(try fx.manager.requestDeleteBlock(id: exercise.id) == .appliedImmediately)

        // Exercise Snacks logging updates 7-day trend.
        try fx.manager.addExerciseSnack(name: "Pull-ups", repCount: 8, unit: "reps")
        if let pullup = fx.manager.configuration.exerciseSnacks.last {
            try fx.manager.completeExerciseSnack(pullup)
        }
        #expect(fx.manager.sevenDayTrend().todayExerciseSets == 1)
        #expect(fx.manager.sevenDayTrend().todayExerciseSummary.contains("Pull-ups"))

        // 20-20-20 Eye Care preview toggles rim cleanly.
        fx.manager.triggerEyeCareBreakPreview()
        #expect(fx.manager.isEyeCareBorderActive == true)
        fx.manager.dismissEyeCareBorder()
        #expect(fx.manager.isEyeCareBorderActive == false)

        // Daytime Deep Work Shield locks specified stage and triggers micro-break card upon natural completion.
        try fx.manager.updateDeepWorkDefaults { $0.offerBreakOnComplete = true }
        await fx.manager.startDeepWorkShield(durationMinutes: 45, shieldedStageIDs: [fx.restStage.id.rawValue], focusLabel: "Ship V2")
        #expect(fx.manager.isDeepWorkActive == true)
        #expect(fx.manager.isStageLocked(fx.restStage.id) == true)
        await fx.manager.stopDeepWorkShield(completedNaturally: true)
        #expect(fx.manager.isDeepWorkActive == false)
        #expect(fx.manager.deepWorkCompletionPromptActive == true)
    }

    @Test("V2 review fixes: Dry-Run/snooze suppress handleCycleEnded, strict curfew guards snooze/earlyDismiss/setDryRunMode, eye-care disable cancels rim, and safe recovery resets V2 state")
    func v2ReviewSecurityAndLifecycleGuards() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        var sleep = RhythmBlockRecord.sleepTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380 // 23:00
        sleep.endMinutes = 420    // 07:00
        sleep.fallbackRestStageID = fx.restStage.id.rawValue
        sleep.onStartShortcutName = "睡眠"
        sleep.onEndShortcutName = "起床恢复"

        var exercise = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        exercise.allowEarlyDismiss = false
        exercise.allowSnooze = true
        exercise.snoozeDurationMinutes = 5
        exercise.onStartShortcutName = "睡眠"
        exercise.onEndShortcutName = "起床恢复"

        // 1. Dry-Run scheduled Sleep strict curfew shows real curtain, allows instant exit without compliance/morning check-in.
        var dryCfg = DailyRhythmConfigurationRecord.default
        dryCfg.masterEnabled = true
        dryCfg.dryRunModeEnabled = true
        dryCfg.blocks = [sleep]
        try fx.manager.applyConfiguration(dryCfg)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 10))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(fx.manager.isDryRunScheduledPopupActive == true)
        #expect(fx.manager.isStageLocked(fx.workStage.id) == false)
        #expect(fx.manager.shouldInterceptQuit() == false)
        await fx.manager.dismissActiveBlockEarly()
        #expect(fx.manager.currentPhase == .idle)
        #expect(fx.manager.shouldShowFullScreenOverlay == false)
        #expect(fx.manager.isDryRunScheduledPopupActive == false)
        // Re-check next cycle still completes cleanly without recording Dry-Run compliance or Morning Check-In.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 10))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.journal.complianceHistory.isEmpty)
        #expect(fx.manager.shouldShowMorningCheckIn == false)

        // 1b. Dry-Run gentle reminder and lock-stages-only banner show cleanly and dismiss immediately.
        var gentle = RhythmBlockRecord.lunchTemplate()
        gentle.startMinutes = 720 // 12:00
        gentle.endMinutes = 765   // 12:45
        gentle.enforcementLevel = .gentleReminder
        gentle.desktopInterceptionMode = .reminderCard
        var lockOnly = RhythmBlockRecord.afternoonExerciseTemplate(lockedStageIDs: [fx.workStage.id.rawValue])
        lockOnly.desktopInterceptionMode = .lockWorkStagesOnly
        var dryMultiCfg = dryCfg
        dryMultiCfg.blocks = [gentle, lockOnly]
        try fx.manager.applyConfiguration(dryMultiCfg)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 12, minute: 10))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowGentleReminderCard == true)
        #expect(fx.manager.shouldShowFullScreenOverlay == false)
        await fx.manager.dismissActiveBlockEarly()
        #expect(fx.manager.shouldShowGentleReminderCard == false)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 16, minute: 40))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowLockStagesOnlyBanner == true)
        #expect(fx.manager.isStageLocked(fx.workStage.id) == false)
        await fx.manager.dismissActiveBlockEarly()
        #expect(fx.manager.shouldShowLockStagesOnlyBanner == false)

        // 2. Formal Strict Curfew blocks snooze, early dismiss, quit, and setDryRunMode(true).
        var formalCfg = dryCfg
        formalCfg.dryRunModeEnabled = false
        formalCfg.blocks = [sleep, exercise]
        try fx.manager.applyConfiguration(formalCfg)
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 23, minute: 10))!
        await fx.manager.reconcileNow()
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(fx.manager.isDryRunScheduledPopupActive == false)
        #expect(fx.manager.shouldInterceptQuit() == true)
        await fx.manager.snoozeActiveBlock(minutes: 10)
        #expect(fx.manager.currentPhase == .active)
        await fx.manager.dismissActiveBlockEarly()
        #expect(fx.manager.currentPhase == .active)
        #expect(fx.manager.shouldShowFullScreenOverlay == true)
        #expect(try fx.manager.setDryRunMode(true) == .rejected([.cannotEnableDryRunDuringLock]))
        #expect(fx.manager.isDryRunActive == false)

        // 3. Focused Break with allowEarlyDismiss == false blocks early dismiss, and snooze suppresses handleCycleEnded.
        fx.clock.now = fx.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 16, minute: 40))!
        await fx.manager.reconcileNow()
        await fx.manager.dismissActiveBlockEarly()
        #expect(fx.manager.currentPhase == .active)
        let complianceBeforeSnooze = fx.manager.journal.complianceHistory.count
        await fx.manager.snoozeActiveBlock(minutes: 5)
        #expect(fx.manager.currentPhase == .idle)
        #expect(fx.manager.journal.complianceHistory.count == complianceBeforeSnooze)

        // 4. Disabling eye care cancels active rim, and performSafeRecovery resets V2 preview/prompt states.
        fx.manager.triggerEyeCareBreakPreview()
        #expect(fx.manager.isEyeCareBorderActive == true)
        try fx.manager.updateEyeCareConfig { $0.enabled = false }
        #expect(fx.manager.isEyeCareBorderActive == false)

        fx.manager.openDryRunOverlayPreview(for: sleep)
        fx.manager.triggerEyeCareBreakPreview()
        await fx.manager.performSafeRecovery()
        #expect(fx.manager.isDryRunOverlayPreviewActive == false)
        #expect(fx.manager.isEyeCareBorderActive == false)
        #expect(fx.manager.deepWorkCompletionPromptActive == false)
    }

    @Test("V2.1: All 5 preview modes stay safe, non-destructive, and clear cleanly; legacy V1 blocks match template keys")
    func fivePreviewModesAndLegacyTemplateMatching() async throws {
        let fx = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        // Legacy V1 blocks created before templateKey existed (templateKey == nil)
        var legacySleep = RhythmBlockRecord.sleepTemplate(name: "睡眠")
        legacySleep.templateKey = nil
        var legacyLunch = RhythmBlockRecord.lunchTemplate(name: "午饭")
        legacyLunch.templateKey = nil
        var legacyExercise = RhythmBlockRecord.afternoonExerciseTemplate(name: "下午运动")
        legacyExercise.templateKey = nil
        var legacyDinner = RhythmBlockRecord.dinnerTemplate(name: "晚饭")
        legacyDinner.templateKey = nil

        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = true
        cfg.blocks = [legacySleep, legacyLunch, legacyExercise, legacyDinner]
        try fx.manager.applyConfiguration(cfg)

        // Legacy lookup must match without creating duplicates
        #expect(fx.manager.existingBlock(matchingTemplateKey: "sleep")?.id == legacySleep.id)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "lunch")?.id == legacyLunch.id)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "exercise")?.id == legacyExercise.id)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "dinner")?.id == legacyDinner.id)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "unknown") == nil)

        let selectSleep = try fx.manager.addOrSelectTemplateBlock(RhythmBlockRecord.sleepTemplate(name: "睡眠"))
        #expect(selectSleep.outcome == .appliedImmediately)
        #expect(selectSleep.blockID == legacySleep.id)
        #expect(fx.manager.configuration.blocks.count == 4)

        let selectDinner = try fx.manager.addOrSelectTemplateBlock(RhythmBlockRecord.dinnerTemplate(name: "晚饭"))
        #expect(selectDinner.outcome == .appliedImmediately)
        #expect(selectDinner.blockID == legacyDinner.id)
        #expect(fx.manager.configuration.blocks.count == 4)

        // Test all 5 safe preview modes
        let cases: [(DailyRhythmPreviewMode, Bool, Bool, Bool)] = [
            (.gentleReminder, false, true, false),
            (.focusedBreakOverlay, true, false, false),
            (.strictCurfewPassModal, true, false, false),
            (.lockStagesOnlyBanner, false, false, true),
            (.fullScreenSleepOverlay, true, false, false)
        ]

        for (mode, expectsOverlayPreview, expectsGentlePreview, expectsLockBannerPreview) in cases {
            fx.manager.openPreview(mode, for: nil)
            #expect(fx.manager.activePreviewMode == mode)
            #expect(fx.manager.previewOverlayBlock != nil)
            #expect(fx.manager.previewEndsAt != nil)
            #expect(fx.manager.isDryRunOverlayPreviewActive == expectsOverlayPreview)
            #expect(fx.manager.isGentleReminderPreviewActive == expectsGentlePreview)
            #expect(fx.manager.isLockStagesOnlyPreviewActive == expectsLockBannerPreview)
            #expect(fx.manager.shouldShowLockStagesOnlyBanner == expectsLockBannerPreview)
            #expect(fx.manager.isStageLocked(fx.workStage.id) == false)
            #expect(fx.manager.shouldInterceptQuit() == false)
            #expect(fx.remote.terminated.isEmpty)
            #expect(fx.ddc.setCalls.isEmpty)
        }

        // closeAllPreviews clears all preview state
        fx.manager.closeAllPreviews()
        #expect(fx.manager.activePreviewMode == nil)
        #expect(fx.manager.previewOverlayBlock == nil)
        #expect(fx.manager.previewEndsAt == nil)
        #expect(fx.manager.isDryRunOverlayPreviewActive == false)
        #expect(fx.manager.isGentleReminderPreviewActive == false)
        #expect(fx.manager.isLockStagesOnlyPreviewActive == false)

        // performSafeRecovery also clears preview state
        fx.manager.openPreview(.strictCurfewPassModal, for: legacySleep)
        await fx.manager.performSafeRecovery()
        #expect(fx.manager.activePreviewMode == nil)
        #expect(fx.manager.previewOverlayBlock == nil)
        #expect(fx.manager.previewEndsAt == nil)

        // Review fix checks: breakfast excluded from lunch match, 午餐/晚餐 aliases matched, downgrade pass modal -> sleep curtain
        var legacyBreakfast = RhythmBlockRecord.customBlockTemplate(name: "早餐", startMinutes: 480, durationMinutes: 30)
        legacyBreakfast.category = .meal
        legacyBreakfast.templateKey = nil
        var legacyLunchAlt = RhythmBlockRecord.lunchTemplate(name: "午餐")
        legacyLunchAlt.templateKey = nil
        legacyLunchAlt.startMinutes = 750
        var legacyDinnerAlt = RhythmBlockRecord.dinnerTemplate(name: "晚餐")
        legacyDinnerAlt.templateKey = nil
        legacyDinnerAlt.startMinutes = 1140
        var aliasCfg = DailyRhythmConfigurationRecord.default
        aliasCfg.blocks = [legacyBreakfast, legacyLunchAlt, legacyDinnerAlt]
        try fx.manager.applyConfiguration(aliasCfg)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "lunch")?.id == legacyLunchAlt.id)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "dinner")?.id == legacyDinnerAlt.id)

        // Breakfast alone must not match "lunch"
        aliasCfg.blocks = [legacyBreakfast]
        try fx.manager.applyConfiguration(aliasCfg)
        #expect(fx.manager.existingBlock(matchingTemplateKey: "lunch") == nil)

        // Downgrading strict pass modal preview transitions to fullScreenSleepOverlay without affecting other modes
        fx.manager.openPreview(.strictCurfewPassModal, for: legacySleep)
        fx.manager.downgradePreviewPassModalToSleepCurtain()
        #expect(fx.manager.activePreviewMode == .fullScreenSleepOverlay)
        fx.manager.openPreview(.gentleReminder, for: legacyLunchAlt)
        fx.manager.downgradePreviewPassModalToSleepCurtain()
        #expect(fx.manager.activePreviewMode == .gentleReminder)
    }
}
