import Foundation
@testable import OpenStageCore
@testable import OpenStagePersistence
import Testing

@Suite("Daily Rhythm Persistence & Pure Scheduler Tests")
struct DailyRhythmPersistenceAndSchedulerTests {
    private func makeTempRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-dr-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        calendar: Calendar
    ) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        )!
    }

    @Test("AppSupportPaths exposes all 6 daily-rhythm storage paths")
    func appSupportPathsContainDailyRhythmFiles() throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        try paths.ensureDirectoriesExist()

        #expect(FileManager.default.fileExists(atPath: paths.dailyRhythmDirectory.path))
        #expect(paths.dailyRhythmConfigURL.lastPathComponent == "daily-rhythm-config.json")
        #expect(paths.dailyRhythmRuntimeURL.lastPathComponent == "daily-rhythm-runtime.json")
        #expect(paths.dailyRhythmJournalURL.lastPathComponent == "daily-rhythm-journal.json")
        #expect(paths.dailyRhythmShutdownNotesMarkdownURL.lastPathComponent == "shutdown-notes.md")
        #expect(paths.dailyRhythmBrainDumpMarkdownURL.lastPathComponent == "night-brain-dump.md")
    }

    @Test("DailyRhythmStore saves/loads atomically, appends Markdown journals, and quarantines corrupt JSON fail-open")
    func storeRoundTripMarkdownAndCorruptQuarantine() throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        let store = DailyRhythmStore(paths: paths)

        // Missing files load safe defaults.
        let initialConfig = store.loadConfiguration()
        #expect(initialConfig.value.masterEnabled == false)
        #expect(initialConfig.quarantinedURL == nil)

        var config = DailyRhythmConfigurationRecord.default
        config.masterEnabled = true
        config.blocks = [.sleepTemplate(), .afternoonExerciseTemplate()]
        config.bedsidePhoneChecklist.iCloudFocusShared = true
        config.bedsidePhoneChecklist.chargerOutsideBedReach = true
        #expect(config.bedsidePhoneChecklist.completedCount == 2)
        #expect(config.bedsidePhoneChecklist.isComplete == false)
        try store.saveConfiguration(config)

        let loadedConfig = store.loadConfiguration()
        #expect(loadedConfig.value == config)
        #expect(loadedConfig.quarantinedURL == nil)

        // Runtime round-trip.
        var runtime = DailyRhythmRuntimeStateRecord.idle
        runtime.phase = .windDown
        runtime.closedAppIdentifiers = ["com.example.remote"]
        runtime.savedDisplayBrightnessEntries = [
            DisplayBrightnessRestoreEntry(
                displayKey: "DELL-U2725QE",
                originalBrightness: 70,
                maxBrightness: 100,
                capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        ]
        try store.saveRuntimeState(runtime)
        #expect(store.loadRuntimeState().value == runtime)

        // Journal & Markdown mirrors.
        let note = ShutdownNoteRecord(
            id: UUID(),
            cycleKey: "2026-12-21",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            stoppedAt: "DailyRhythmStore tests",
            tomorrowFirstStep: "Verify DDC/CI dimming",
            strayThoughts: "Remember sunlight walk",
            phoneParkedConfirmed: true,
            manualLampDimmedConfirmed: true
        )
        let dump = NightBrainDumpEntryRecord(
            id: UUID(),
            cycleKey: "2026-12-21",
            createdAt: Date(timeIntervalSince1970: 1_700_000_500),
            text: "Check typography contrast tomorrow"
        )
        try store.appendShutdownNoteMarkdown(note)
        try store.appendBrainDumpMarkdown(dump)

        let notesMD = try String(contentsOf: paths.dailyRhythmShutdownNotesMarkdownURL, encoding: .utf8)
        let dumpMD = try String(contentsOf: paths.dailyRhythmBrainDumpMarkdownURL, encoding: .utf8)
        #expect(notesMD.contains("Verify DDC/CI dimming"))
        #expect(notesMD.contains("phone-parked"))
        #expect(notesMD.contains("lamp-dimmed"))
        #expect(dumpMD.contains("Check typography contrast tomorrow"))

        // Corrupt JSON triggers .corrupt quarantine and fails open (masterEnabled == false).
        try Data("{corrupt-json".utf8).write(to: paths.dailyRhythmConfigURL)
        let quarantined = store.loadConfiguration()
        #expect(quarantined.value.masterEnabled == false)
        #expect(quarantined.quarantinedURL != nil)
        #expect(quarantined.warning != nil)
        #expect(FileManager.default.fileExists(atPath: quarantined.quarantinedURL!.path))
    }

    @Test("Starter templates match user-confirmed defaults including Exercise keeping remote online")
    func starterTemplatesMatchConfirmedDefaults() {
        let sleep = RhythmBlockRecord.sleepTemplate()
        let lunch = RhythmBlockRecord.lunchTemplate()
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate()
        let dinner = RhythmBlockRecord.dinnerTemplate()

        #expect(sleep.category == .sleep)
        #expect(sleep.templateKey == "sleep")
        #expect(sleep.enforcementLevel == .strictCurfew)
        #expect(sleep.desktopInterceptionMode == .fullScreenOverlay)
        #expect(sleep.startMinutes == 120)
        #expect(sleep.endMinutes == 480)
        #expect(sleep.windDownMinutes == 25)
        #expect(sleep.lockWorkStages == true)
        #expect(sleep.showFullScreenOverlay == true)
        #expect(sleep.disconnectRemoteEntrypoints == true)
        #expect(sleep.gradualPlan?.enabled == true)
        #expect(sleep.gradualPlan?.initialStartMinutes == 120)
        #expect(sleep.gradualPlan?.targetStartMinutes == 1380)
        #expect(sleep.gradualPlan?.stepMinutes == 15)
        #expect(sleep.gradualPlan?.advanceThreshold == 4)
        #expect(sleep.gradualPlan?.targetEndMinutes == 420)

        #expect(lunch.templateKey == "lunch")
        #expect(lunch.enforcementLevel == .gentleReminder)
        #expect(lunch.desktopInterceptionMode == .reminderCard)
        #expect(lunch.startMinutes == 720)
        #expect(lunch.endMinutes == 780)
        #expect(lunch.windDownMinutes == 5)
        #expect(lunch.disconnectRemoteEntrypoints == false)

        #expect(exercise.templateKey == "exercise")
        #expect(exercise.enforcementLevel == .focusedBreak)
        #expect(exercise.desktopInterceptionMode == .fullScreenOverlay)
        #expect(exercise.allowEarlyDismiss == true)
        #expect(exercise.earlyDismissWaitSeconds == 10)
        #expect(exercise.startMinutes == 990)
        #expect(exercise.endMinutes == 1050)
        #expect(exercise.windDownMinutes == 5)
        #expect(exercise.lockWorkStages == true)
        #expect(exercise.showFullScreenOverlay == true)
        #expect(exercise.disconnectRemoteEntrypoints == false)

        #expect(dinner.templateKey == "dinner")
        #expect(dinner.enforcementLevel == .gentleReminder)
        #expect(dinner.desktopInterceptionMode == .reminderCard)
        #expect(dinner.startMinutes == 1110)
        #expect(dinner.endMinutes == 1170)
        #expect(dinner.windDownMinutes == 5)
    }

    @Test("Scheduler rejects zero-duration, 24h, >14h rolling overlay overlap, invalid weekdays/gradual/shortcuts, and protected targets")
    func schedulerValidationCatchesInvalidConfigurations() {
        let scheduler = DailyRhythmScheduler()

        var zeroDuration = DailyRhythmConfigurationRecord.default
        var badBlock = RhythmBlockRecord.lunchTemplate()
        badBlock.startMinutes = 600
        badBlock.endMinutes = 600
        zeroDuration.blocks = [badBlock]
        #expect(scheduler.validateConfiguration(zeroDuration).contains(.zeroDuration(blockID: badBlock.id)))

        var emptyDays = DailyRhythmConfigurationRecord.default
        var noDays = RhythmBlockRecord.dinnerTemplate()
        noDays.activeWeekdays = []
        emptyDays.blocks = [noDays]
        #expect(scheduler.validateConfiguration(emptyDays).contains(.invalidWeekdays(blockID: noDays.id)))

        var badWindDown = DailyRhythmConfigurationRecord.default
        var ww = RhythmBlockRecord.dinnerTemplate()
        ww.windDownMinutes = 90
        badWindDown.blocks = [ww]
        #expect(scheduler.validateConfiguration(badWindDown).contains(.invalidWindDownMinutes(blockID: ww.id)))

        var badShortcut = DailyRhythmConfigurationRecord.default
        var sc = RhythmBlockRecord.dinnerTemplate()
        sc.onStartShortcutName = "-rf"
        badShortcut.blocks = [sc]
        #expect(scheduler.validateConfiguration(badShortcut).contains(.invalidShortcutName(blockID: sc.id, name: "-rf")))

        var badGradual = DailyRhythmConfigurationRecord.default
        var gr = RhythmBlockRecord.sleepTemplate()
        gr.gradualPlan?.stepMinutes = 3
        badGradual.blocks = [gr]
        #expect(scheduler.validateConfiguration(badGradual).contains(.invalidGradualPlan(blockID: gr.id)))

        var over14h = DailyRhythmConfigurationRecord.default
        var blockA = RhythmBlockRecord.sleepTemplate()
        blockA.gradualPlan = nil
        blockA.startMinutes = 0
        blockA.endMinutes = 480 // 8h
        var blockB = RhythmBlockRecord.afternoonExerciseTemplate()
        blockB.startMinutes = 480
        blockB.endMinutes = 900 // +7h = 15h
        over14h.blocks = [blockA, blockB]
        let overErrors = scheduler.validateConfiguration(over14h)
        #expect(overErrors.contains { error in
            if case let .exceedsMaxDailyOverlayDuration(total) = error {
                return total == 900
            }
            return false
        })

        var protectedCfg = DailyRhythmConfigurationRecord.default
        protectedCfg.remoteTargets = [
            RemoteEntrypointTargetRecord(
                id: UUID(),
                kind: .interactiveApp,
                identifier: "com.apple.finder",
                displayName: "Finder",
                autoRestoreOnEnd: true
            )
        ]
        #expect(
            scheduler.validateConfiguration(protectedCfg, protectedIdentifiers: ["com.apple.finder"])
                .contains(.protectedRemoteTarget(identifier: "com.apple.finder"))
        )
    }

    @Test("Gradual phase-advance steps from 02:00 toward 23:00, supports compliantNights hold, fixed vs shift end, and pause")
    func gradualPhaseAdvanceMultiWeekProgression() {
        let scheduler = DailyRhythmScheduler()
        var plan = GradualBedtimePlanRecord.defaultSleepPlan()
        // 02:00 (120) -> 23:00 (1380), step 15m, every 4 calendar days.
        #expect(plan.currentEffectiveStartMinutes == 120)

        // Day 1..3 hold, Day 4 advances to 01:45 (105).
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-01", wasCompliant: true)
        #expect(plan.currentEffectiveStartMinutes == 120)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-02", wasCompliant: true)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-03", wasCompliant: true)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-04", wasCompliant: true)
        #expect(plan.currentEffectiveStartMinutes == 105)

        // Pausing preserves progress without resetting.
        plan.paused = true
        for day in 5...12 {
            plan = scheduler.advanceGradualPlanIfEligible(
                plan,
                completedCycleKey: String(format: "2026-12-%02d", day),
                wasCompliant: true
            )
        }
        #expect(plan.currentEffectiveStartMinutes == 105)

        // Unpause and test compliantNights mode holds on non-compliant night.
        plan.paused = false
        plan.advanceMode = .compliantNights
        plan.advanceThreshold = 2
        plan.compliantStreak = 0
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-13", wasCompliant: true)
        #expect(plan.compliantStreak == 1)
        #expect(plan.currentEffectiveStartMinutes == 105)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-14", wasCompliant: false)
        #expect(plan.compliantStreak == 0)
        #expect(plan.currentEffectiveStartMinutes == 105)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-15", wasCompliant: true)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-16", wasCompliant: true)
        #expect(plan.currentEffectiveStartMinutes == 90) // 01:30

        // Drive to target 23:00 (1380) and confirm it stops permanently without overshooting.
        plan.advanceMode = .calendarDays
        plan.advanceThreshold = 1
        plan.endTimeStrategy = .shiftWithStart
        for idx in 0..<25 {
            plan = scheduler.advanceGradualPlanIfEligible(
                plan,
                completedCycleKey: "2027-01-\(String(format: "%02d", (idx % 28) + 1))-\(idx)",
                wasCompliant: true
            )
        }
        #expect(plan.currentEffectiveStartMinutes == 1380)
        #expect(plan.currentEffectiveEndMinutes == 420)
    }

    @Test("Phase evaluation handles midnight-crossing Sleep, preWindDownCue, temporaryPass, dynamic nudges, and 7-day trend")
    func phaseEvaluationNudgesAndSevenDayTrend() {
        let calendar = makeCalendar()
        let scheduler = DailyRhythmScheduler()

        var sleep = RhythmBlockRecord.sleepTemplate()
        sleep.gradualPlan?.currentEffectiveStartMinutes = 1380 // 23:00
        sleep.gradualPlan?.currentEffectiveEndMinutes = 420    // 07:00
        sleep.windDownMinutes = 25

        var config = DailyRhythmConfigurationRecord.default
        config.masterEnabled = true
        config.blocks = [sleep]
        config.circadianNudges.noNewBigTaskLeadMinutes = 45

        let runtime = DailyRhythmRuntimeStateRecord.idle

        // 22:00 -> preWindDownCue (windDown starts 22:35, pre-cue starts 21:50).
        let at2200 = makeDate(year: 2026, month: 12, day: 21, hour: 22, minute: 0, calendar: calendar)
        let evalCue = scheduler.evaluatePhase(config: config, runtime: runtime, at: at2200, calendar: calendar)
        #expect(evalCue.phase == .preWindDownCue)
        #expect(evalCue.activeBlock?.id == sleep.id)

        // 22:40 -> windDown.
        let at2240 = makeDate(year: 2026, month: 12, day: 21, hour: 22, minute: 40, calendar: calendar)
        let evalWind = scheduler.evaluatePhase(config: config, runtime: runtime, at: at2240, calendar: calendar)
        #expect(evalWind.phase == .windDown)

        // 01:30 next morning -> still active, attributed to cycleKey "2026-12-21".
        let at0130 = makeDate(year: 2026, month: 12, day: 22, hour: 1, minute: 30, calendar: calendar)
        let evalActive = scheduler.evaluatePhase(config: config, runtime: runtime, at: at0130, calendar: calendar)
        #expect(evalActive.phase == .active)
        #expect(evalActive.cycleKey == "2026-12-21")

        // Temporary pass overrides active until expiry.
        var passRuntime = DailyRhythmRuntimeStateRecord.idle
        passRuntime.activeBlockID = sleep.id
        passRuntime.cycleKey = "2026-12-21"
        passRuntime.activePassEndsAt = makeDate(year: 2026, month: 12, day: 22, hour: 1, minute: 45, calendar: calendar)
        let evalPass = scheduler.evaluatePhase(config: config, runtime: passRuntime, at: at0130, calendar: calendar)
        #expect(evalPass.phase == .temporaryPass)

        // Dynamic circadian nudges anchored to 23:00 bedtime.
        let window = scheduler.effectiveSchedule(for: sleep, on: at2200, calendar: calendar)!
        let unlock = makeDate(year: 2026, month: 12, day: 21, hour: 7, minute: 0, calendar: calendar)
        let nudges = scheduler.computeCircadianNudges(
            for: window,
            settings: config.circadianNudges,
            lastMorningUnlockAt: unlock,
            calendar: calendar
        )
        #expect(nudges.count == 4)
        let byKind = Dictionary(uniqueKeysWithValues: nudges.map { ($0.kind, $0.triggerAt) })
        #expect(byKind[.morningSunlight] == makeDate(year: 2026, month: 12, day: 21, hour: 7, minute: 15, calendar: calendar))
        #expect(byKind[.caffeineCutoff] == makeDate(year: 2026, month: 12, day: 21, hour: 14, minute: 0, calendar: calendar))
        #expect(byKind[.warmBath] == makeDate(year: 2026, month: 12, day: 21, hour: 21, minute: 30, calendar: calendar))
        #expect(byKind[.noNewBigTask] == makeDate(year: 2026, month: 12, day: 21, hour: 21, minute: 50, calendar: calendar))

        // 7-day trend & phoneFreeBedStreak.
        var journal = DailyRhythmJournalRecord.empty
        journal.morningCheckIns = [
            MorningCheckInRecord(id: UUID(), cycleKey: "2026-12-19", recordedAt: at2200, sleepOnsetEase: 3, morningEnergy: 3, phoneFreeInBed: false),
            MorningCheckInRecord(id: UUID(), cycleKey: "2026-12-20", recordedAt: at2200, sleepOnsetEase: 4, morningEnergy: 4, phoneFreeInBed: true),
            MorningCheckInRecord(id: UUID(), cycleKey: "2026-12-21", recordedAt: at2200, sleepOnsetEase: 5, morningEnergy: 4, phoneFreeInBed: true)
        ]
        journal.complianceHistory = [
            DailyComplianceRecord(cycleKey: "2026-12-20", blockID: sleep.id, completedWithoutExcessOverride: true, emergencyPassesUsed: 0, phoneParked: true, phoneFreeInBed: true, recordedAt: at2200),
            DailyComplianceRecord(cycleKey: "2026-12-21", blockID: sleep.id, completedWithoutExcessOverride: true, emergencyPassesUsed: 1, phoneParked: true, phoneFreeInBed: true, recordedAt: at2200)
        ]
        let trend = scheduler.computeSevenDayTrend(journal: journal, referenceDate: at2200, calendar: calendar)
        #expect(trend.days.count == 7)
        #expect(trend.phoneFreeBedStreak == 2)
        #expect(trend.totalEmergencyPasses == 1)
        #expect(trend.averageSleepOnsetEase == 4.0)
    }

    @Test("Cross-weekday rolling 24h overlay cap, reachable fullDayLockout, effective zeroDuration, and separate calendar/compliant counters")
    func crossWeekdayCapFullDayLockoutAndSeparateCounters() {
        let scheduler = DailyRhythmScheduler()

        // Fri (6) 22:00-06:00 (8h) + Sat (7) 00:00-14:00 (14h) -> 20h unique inside rolling 24h window.
        var friNight = RhythmBlockRecord.sleepTemplate()
        friNight.gradualPlan = nil
        friNight.activeWeekdays = [6]
        friNight.startMinutes = 1320 // 22:00
        friNight.endMinutes = 360    // 06:00
        var satDay = RhythmBlockRecord.afternoonExerciseTemplate()
        satDay.activeWeekdays = [7]
        satDay.startMinutes = 0
        satDay.endMinutes = 840      // 14:00
        var spilloverCfg = DailyRhythmConfigurationRecord.default
        spilloverCfg.blocks = [friNight, satDay]
        let spilloverErrors = scheduler.validateConfiguration(spilloverCfg)
        #expect(spilloverErrors.contains { error in
            if case let .exceedsMaxDailyOverlayDuration(total) = error {
                return total > DailyRhythmScheduler.maxDailyOverlayMinutes
            }
            return false
        })

        // 23:00 -> 22:55 (1435 min) triggers fullDayLockout.
        var fullDay = RhythmBlockRecord.sleepTemplate()
        fullDay.gradualPlan = nil
        fullDay.startMinutes = 1380
        fullDay.endMinutes = 1375
        var fullDayCfg = DailyRhythmConfigurationRecord.default
        fullDayCfg.blocks = [fullDay]
        #expect(scheduler.validateConfiguration(fullDayCfg).contains(.fullDayLockout(blockID: fullDay.id)))

        // Effective times checked for zeroDuration even when raw start/end differ.
        var effectiveZero = RhythmBlockRecord.sleepTemplate()
        effectiveZero.startMinutes = 120
        effectiveZero.endMinutes = 480
        effectiveZero.gradualPlan?.currentEffectiveStartMinutes = 300
        effectiveZero.gradualPlan?.currentEffectiveEndMinutes = 300
        var effZeroCfg = DailyRhythmConfigurationRecord.default
        effZeroCfg.blocks = [effectiveZero]
        #expect(scheduler.validateConfiguration(effZeroCfg).contains(.zeroDuration(blockID: effectiveZero.id)))

        // calendarDayProgress is tracked independently of compliantStreak.
        var plan = GradualBedtimePlanRecord.defaultSleepPlan()
        plan.advanceMode = .calendarDays
        plan.advanceThreshold = 4
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-01", wasCompliant: true)
        plan = scheduler.advanceGradualPlanIfEligible(plan, completedCycleKey: "2026-12-02", wasCompliant: true)
        #expect(plan.calendarDayProgress == 2)
        #expect(plan.compliantStreak == 0)
    }

    @Test("V2 validation rejects duplicate built-in templates and identical blocks, respects Dry-Run/gentle Commitment Lock bypass, snooze/dismiss, and backward-compatible JSON")
    func v2DuplicateValidationDryRunLockAndBackwardCompat() throws {
        let scheduler = DailyRhythmScheduler()
        let calendar = makeCalendar()

        var dupCfg = DailyRhythmConfigurationRecord.default
        dupCfg.blocks = [.sleepTemplate(), .sleepTemplate()]
        let dupErrors = scheduler.validateConfiguration(dupCfg)
        #expect(dupErrors.contains { error in
            if case .duplicateBlock = error { return true }
            return false
        })

        // Custom hydration blocks with different times are allowed.
        var multiHydration = DailyRhythmConfigurationRecord.default
        multiHydration.blocks = [
            .hydrationTemplate(name: "Hydration", startMinutes: 600, durationMinutes: 3),
            .hydrationTemplate(name: "Hydration", startMinutes: 720, durationMinutes: 3)
        ]
        #expect(scheduler.validateConfiguration(multiHydration).isEmpty)

        // Commitment lock MUST return false during Dry-Run, when masterEnabled == false, or for gentle/focused blocks.
        let now = makeDate(year: 2026, month: 12, day: 21, hour: 23, minute: 30, calendar: calendar)
        var sleep = RhythmBlockRecord.sleepTemplate()
        sleep.gradualPlan = nil
        sleep.startMinutes = 1380
        sleep.endMinutes = 420
        var dryCfg = DailyRhythmConfigurationRecord.default
        dryCfg.masterEnabled = true
        dryCfg.dryRunModeEnabled = true
        dryCfg.blocks = [sleep]
        #expect(scheduler.isInCommitmentLock(block: sleep, config: dryCfg, at: now, calendar: calendar) == false)

        dryCfg.dryRunModeEnabled = false
        dryCfg.masterEnabled = false
        #expect(scheduler.isInCommitmentLock(block: sleep, config: dryCfg, at: now, calendar: calendar) == false)

        dryCfg.masterEnabled = true
        #expect(scheduler.isInCommitmentLock(block: sleep, config: dryCfg, at: now, calendar: calendar) == true)

        var exercise = RhythmBlockRecord.afternoonExerciseTemplate()
        exercise.startMinutes = 1380
        exercise.endMinutes = 420
        #expect(scheduler.isInCommitmentLock(block: exercise, config: dryCfg, at: now, calendar: calendar) == false)

        // Snooze and dismissed cycle hide the block from evaluation.
        var rt = DailyRhythmRuntimeStateRecord.idle
        rt.snoozedUntilByBlockID[sleep.id] = now.addingTimeInterval(300)
        #expect(scheduler.evaluatePhase(config: dryCfg, runtime: rt, at: now, calendar: calendar).phase == .idle)

        rt.snoozedUntilByBlockID = [:]
        rt.dismissedCycleKeysByBlockID[sleep.id] = "2026-12-21"
        #expect(scheduler.evaluatePhase(config: dryCfg, runtime: rt, at: now, calendar: calendar).phase == .idle)

        // Minimal legacy V1 JSON decodes cleanly with V2 safe defaults (dryRunModeEnabled == true).
        let legacyJSON = #"{"schemaVersion":1,"masterEnabled":false,"blocks":[]}"#
        let decoded = try JSONDecoder().decode(DailyRhythmConfigurationRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.dryRunModeEnabled == true)
        #expect(decoded.exerciseSnacks.count == 5)
        #expect(decoded.eyeCare202020.enabled == false)

        // Full round-trip of non-empty V2 runtime & journal fields.
        let snackID = UUID()
        let blockID = UUID()
        let stageID = UUID()
        var runtime = DailyRhythmRuntimeStateRecord.idle
        runtime.snoozedUntilByBlockID = [blockID: now.addingTimeInterval(300)]
        runtime.dismissedCycleKeysByBlockID = [blockID: "2026-12-21"]
        runtime.activeDeepWorkSession = DeepWorkSessionRecord(
            startedAt: now,
            endsAt: now.addingTimeInterval(2700),
            shieldedStageIDs: [stageID],
            focusLabel: "Deep V2"
        )
        let rtEncoded = try JSONEncoder().encode(runtime)
        let rtDecoded = try JSONDecoder().decode(DailyRhythmRuntimeStateRecord.self, from: rtEncoded)
        #expect(rtDecoded.snoozedUntilByBlockID[blockID] == runtime.snoozedUntilByBlockID[blockID])
        #expect(rtDecoded.dismissedCycleKeysByBlockID[blockID] == "2026-12-21")
        #expect(rtDecoded.activeDeepWorkSession?.focusLabel == "Deep V2")

        var journal = DailyRhythmJournalRecord.empty
        journal.exerciseSnackLogs = [
            ExerciseSnackLogRecord(cycleKey: "2026-12-21", snackID: snackID, snackName: "Squats", repCount: 20, unit: "reps", completedAt: now)
        ]
        let jEncoded = try JSONEncoder().encode(journal)
        let jDecoded = try JSONDecoder().decode(DailyRhythmJournalRecord.self, from: jEncoded)
        #expect(jDecoded.exerciseSnackLogs.count == 1)
        #expect(jDecoded.exerciseSnackLogs.first?.repCount == 20)
    }
}
