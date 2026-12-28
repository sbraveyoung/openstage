import AppKit
import Foundation
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import os
import SwiftUI
import Testing

@Suite("Feature 005 Wave 3: Focus Intelligence, Offline Soundscapes, Habit Radar, Curtain Themes & Daily Wrap-Up", .serialized)
@MainActor
struct FocusIntelligenceAndHabitTests {
    private static func makeTempPaths(prefix: String = "f005-w3") throws -> (paths: AppSupportPaths, rootURL: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (AppSupportPaths(rootURL: root), root)
    }

    private static func makeUTCDate(year: Int, month: Int, day: Int, hour: Int = 12, minute: Int = 0, second: Int = 0) -> (date: Date, calendar: Calendar) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return (cal.date(from: comps)!, cal)
    }

    private static func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(15),
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }

    // MARK: - 1. Persistence DTO Validation, Corrupt Quarantine & Backward Compatibility

    @Test("DTO clamping enforces breadcrumb <=160 chars, <=3 principles <=120 chars, budget 10...720, soundscape bounds, and spotlight opacity 0.08...0.45")
    func dtoConstraintClampingAndSanitization() throws {
        let stageID = UUID()
        let longText = "   " + String(repeating: "a", count: 220) + "  \n"
        let note = StageBreadcrumbNoteRecord(stageID: stageID, noteText: longText, updatedAt: Date())
        #expect(note.noteText.count == 160)
        #expect(!note.noteText.hasPrefix(" "))
        #expect(!note.noteText.hasSuffix(" "))

        let longPrinciple = String(repeating: "p", count: 180)
        let rule = StageIntentionRuleRecord(
            stageID: stageID,
            principles: ["  ", "Rule 1", longPrinciple, "Rule 3", "Rule 4 should drop"],
            softDailyBudgetMinutes: 9999,
            showOnEntry: true
        )
        #expect(rule.principles.count == 3)
        #expect(rule.principles[0] == "Rule 1")
        #expect(rule.principles[1].count == 120)
        #expect(rule.principles[2] == "Rule 3")
        #expect(rule.softDailyBudgetMinutes == 720)

        let lowBudgetRule = StageIntentionRuleRecord(
            stageID: stageID,
            principles: ["Focus"],
            softDailyBudgetMinutes: 2
        )
        #expect(lowBudgetRule.softDailyBudgetMinutes == 10)

        let soundscape = AmbientSoundscapeConfigRecord(
            selectedKind: .gentleRain,
            volume: 2.5,
            autoPlayWithDeepWork: true,
            fadeInSeconds: 0.1,
            fadeOutSeconds: 18.0
        )
        #expect(soundscape.volume == 1.0)
        #expect(soundscape.fadeInSeconds == 0.5)
        #expect(soundscape.fadeOutSeconds == 6.0)

        let lowSoundscape = AmbientSoundscapeConfigRecord(
            selectedKind: .pinkNoise,
            volume: -0.5,
            fadeInSeconds: 99.0,
            fadeOutSeconds: -1.0
        )
        #expect(lowSoundscape.volume == 0.0)
        #expect(lowSoundscape.fadeInSeconds == 6.0)
        #expect(lowSoundscape.fadeOutSeconds == 0.5)

        var config = FocusIntelligenceConfigurationRecord(
            visualSpotlightEnabled: true,
            visualSpotlightOpacity: 0.99,
            soundscape: soundscape,
            selectedCurtainTheme: .alpineAurora,
            breadcrumbsByStageID: [stageID: note],
            intentionRulesByStageID: [stageID: rule]
        )
        #expect(config.visualSpotlightOpacity == 0.45)
        config.visualSpotlightOpacity = 0.01
        #expect(config.visualSpotlightOpacity == 0.08)

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(FocusIntelligenceConfigurationRecord.self, from: encoded)
        #expect(decoded == config)
    }

    @Test("FocusIntelligenceStore persists atomically and quarantines corrupt JSON fail-open")
    func focusIntelligenceStoreRoundtripAndCorruptQuarantine() throws {
        let (paths, root) = try Self.makeTempPaths(prefix: "f005-store")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FocusIntelligenceStore(paths: paths)
        let initial = store.loadConfiguration()
        #expect(initial.value == .default)
        #expect(initial.quarantinedURL == nil)

        let stageID = UUID()
        let saved = FocusIntelligenceConfigurationRecord(
            visualSpotlightEnabled: true,
            visualSpotlightOpacity: 0.25,
            soundscape: AmbientSoundscapeConfigRecord(selectedKind: .pinkNoise, volume: 0.6, autoPlayWithDeepWork: true),
            selectedCurtainTheme: .frostMist,
            breadcrumbsByStageID: [stageID: StageBreadcrumbNoteRecord(stageID: stageID, noteText: "Line 42 checkout fix", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))],
            intentionRulesByStageID: [stageID: StageIntentionRuleRecord(stageID: stageID, principles: ["No impulse edits"], softDailyBudgetMinutes: 90)],
            dailyStageFocusLedger: [StageDailyFocusRecord(cycleKey: "2026-12-25", secondsByStageID: [stageID: 1800])]
        )
        try store.saveConfiguration(saved)

        let loaded = store.loadConfiguration()
        #expect(loaded.value == saved)
        #expect(loaded.quarantinedURL == nil)

        // Overwrite with corrupt JSON -> must fail-open to default and quarantine .corrupt file
        try Data("{ invalid json !!!".utf8).write(to: paths.focusIntelligenceConfigURL)
        let recovered = store.loadConfiguration()
        #expect(recovered.value == .default)
        #expect(recovered.quarantinedURL != nil)
        #expect(recovered.warning != nil)
        if let qURL = recovered.quarantinedURL {
            #expect(qURL.lastPathComponent.contains(".corrupt"))
            #expect(FileManager.default.fileExists(atPath: qURL.path))
        }
    }

    @Test("DailyRhythmJournalRecord decodes legacy Feature 004 JSON without deepWorkSessionLogs or eyeCareBreakLogs")
    func dailyRhythmJournalBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "shutdownNotes": [],
          "brainDumpEntries": [],
          "emergencyPasses": [],
          "morningCheckIns": [],
          "complianceHistory": [],
          "exerciseSnackLogs": []
        }
        """
        let decoded = try JSONDecoder().decode(DailyRhythmJournalRecord.self, from: Data(legacyJSON.utf8))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.deepWorkSessionLogs.isEmpty)
        #expect(decoded.eyeCareBreakLogs.isEmpty)
    }

    // MARK: - 2. Offline Ambient Soundscape Synthesis & Sleep-Audio Mutex

    @Test("AmbientSoundscapeDSP synthesizes finite, bounded [-1, 1], non-zero audio for Pink, Brown, and Gentle Rain with smooth fade envelopes")
    func ambientSoundscapeSynthesisAndFadeEnvelopes() {
        for kind in AmbientSoundscapeKind.allCases {
            let dsp = AmbientSoundscapeDSP(kind: kind, volume: 0.75, fadeInSeconds: 0.5, sampleRate: 48_000)
            let totalFrames = 48_000 // 1 full second
            var samples = [Float](repeating: 0, count: totalFrames)
            samples.withUnsafeMutableBufferPointer { buf in
                dsp.render(into: buf.baseAddress!, frameCount: totalFrames, sampleRate: 48_000)
            }

            var sumSquares: Double = 0
            var maxAbs: Float = 0
            for s in samples {
                #expect(s.isFinite, "Non-finite sample in \(kind.rawValue)")
                #expect(s >= -1.0 && s <= 1.0, "Out-of-bounds sample \(s) in \(kind.rawValue)")
                let absVal = abs(s)
                if absVal > maxAbs { maxAbs = absVal }
                sumSquares += Double(s) * Double(s)
            }
            let rms = sqrt(sumSquares / Double(totalFrames))
            #expect(rms > 0.005, "Expected audible RMS energy for \(kind.rawValue), got \(rms)")
            #expect(maxAbs <= 1.0)

            // Verify fade-in envelope ramps up (second half RMS > early ramp RMS)
            let earlyRMS = sqrt(samples[0..<2_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 2_000.0)
            let steadyRMS = sqrt(samples[36_000..<48_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 12_000.0)
            #expect(steadyRMS > earlyRMS * 2.0, "Expected fade-in ramp for \(kind.rawValue): early=\(earlyRMS) steady=\(steadyRMS)")

            // Verify fade-out envelope decays smoothly to silence
            dsp.beginFadeOut(seconds: 0.5)
            var fadeOutSamples = [Float](repeating: 0, count: 36_000)
            fadeOutSamples.withUnsafeMutableBufferPointer { buf in
                dsp.render(into: buf.baseAddress!, frameCount: 36_000, sampleRate: 48_000)
            }
            let tailRMS = sqrt(fadeOutSamples[30_000..<36_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 6_000.0)
            #expect(tailRMS < 0.001, "Expected silence after fade-out for \(kind.rawValue), got \(tailRMS)")
            #expect(dsp.isSilentAfterFadeOut == true)
        }
    }

    @Test("Starting Sleep breathing pacer or local sleep audio automatically fades out active Deep Work ambient soundscape")
    func sleepAudioMutexFadesOutAmbientSoundscape() throws {
        let soundscape = NoOpAmbientSoundscapeSynthesizer()
        let innerAudio = NoOpSleepAudioGuide()
        let mutexGuide = SleepAudioMutexGuide(wrapped: innerAudio, soundscape: soundscape, fadeOutSeconds: 1.2)

        soundscape.play(kind: .brownNoise, volume: 0.5, fadeInSeconds: 2.0)
        #expect(soundscape.isPlaying == true)
        #expect(soundscape.activeKind == .brownNoise)

        // Starting Sleep breathing pacer must fade out soundscape
        mutexGuide.startPacer(pattern: .physiologicalSigh, volume: 0.35)
        #expect(innerAudio.isPacerPlaying == true)
        #expect(soundscape.isPlaying == false)
        #expect(soundscape.fadeOutCallCount == 1)

        // Starting local Sleep track must also fade out soundscape
        soundscape.play(kind: .gentleRain, volume: 0.4, fadeInSeconds: 1.5)
        #expect(soundscape.isPlaying == true)
        try mutexGuide.playLocalTrack(url: URL(fileURLWithPath: "/tmp/nsdr.m4a"), volume: 0.35)
        #expect(innerAudio.isLocalTrackPlaying == true)
        #expect(soundscape.isPlaying == false)
        #expect(soundscape.fadeOutCallCount == 2)
    }

    // MARK: - 3. StageFocusTimeTracker Accumulation, Lock/Sleep Pause, 30-Day Pruning & Soft Budget

    @Test("StageFocusTimeTracker accumulates per-Stage daily seconds, pauses on lock/sleep, prunes >30 days, and fires soft budget once per day")
    func stageFocusTimeTrackerLifecycleAndSoftBudget() throws {
        let (paths, root) = try Self.makeTempPaths(prefix: "f005-tracker")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FocusIntelligenceStore(paths: paths)
        let stageA = UUID()
        let stageB = UUID()
        let (day0, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 10, minute: 0)
        let nowBox = OSAllocatedUnfairLock<Date>(initialState: day0)

        // Seed stale 35-day-old ledger entry to verify pruning
        let staleDate = cal.date(byAdding: .day, value: -35, to: day0)!
        let staleKey = DailyRhythmScheduler.cycleKey(for: staleDate, calendar: cal)
        var seed = FocusIntelligenceConfigurationRecord.default
        seed.dailyStageFocusLedger = [StageDailyFocusRecord(cycleKey: staleKey, secondsByStageID: [stageA: 600])]
        seed.intentionRulesByStageID[stageA] = StageIntentionRuleRecord(
            stageID: stageA,
            principles: ["Stay on single branch"],
            softDailyBudgetMinutes: 15
        )
        try store.saveConfiguration(seed)

        let tracker = StageFocusTimeTracker(store: store, now: { nowBox.withLock { $0 } }, calendar: cal)
        var budgetNotifications: [(stageID: UUID, elapsedMinutes: Int, budgetMinutes: Int)] = []
        tracker.onSoftBudgetExceeded = { stageID, elapsed, budget in
            budgetNotifications.append((stageID, elapsed, budget))
        }

        // Start tracking stageA at 10:00
        tracker.recordStageSwitch(to: stageA)
        // Advance 10 minutes -> 600s on stageA
        nowBox.withLock { $0 = day0.addingTimeInterval(600) }
        // Lock screen -> pauses accumulation
        tracker.handleSystemLifecycleEvent(.screenLocked)
        #expect(tracker.isPaused == true)
        #expect(tracker.totalSecondsToday(for: stageA) == 600)

        // 20 minutes pass while screen is locked -> must NOT accumulate!
        nowBox.withLock { $0 = day0.addingTimeInterval(1800) }
        tracker.handleSystemLifecycleEvent(.screenUnlocked)
        #expect(tracker.isPaused == false)
        #expect(tracker.totalSecondsToday(for: stageA) == 600)

        // Advance another 10 minutes (total 20m = 1200s >= 15m soft budget!) -> switch to stageB
        nowBox.withLock { $0 = day0.addingTimeInterval(2400) }
        tracker.recordStageSwitch(to: stageB)
        #expect(tracker.totalSecondsToday(for: stageA) == 1200)
        #expect(budgetNotifications.count == 1)
        #expect(budgetNotifications[0].stageID == stageA)
        #expect(budgetNotifications[0].elapsedMinutes == 20)
        #expect(budgetNotifications[0].budgetMinutes == 15)

        // Switching back to stageA and accumulating more minutes on the same day must NOT fire soft budget twice
        nowBox.withLock { $0 = day0.addingTimeInterval(2700) } // 5m on stageB
        tracker.recordStageSwitch(to: stageA)
        nowBox.withLock { $0 = day0.addingTimeInterval(3300) } // +10m on stageA
        tracker.flushElapsed()
        #expect(tracker.totalSecondsToday(for: stageA) == 1800)
        #expect(tracker.totalSecondsToday(for: stageB) == 300)
        #expect(budgetNotifications.count == 1)

        // Verify stale 35-day-old ledger entry was pruned
        #expect(!tracker.configuration.dailyStageFocusLedger.contains { $0.cycleKey == staleKey })
    }

    // MARK: - 4. HabitRadarCalculator 4-Axis Normalization, Streaks & Theme Unlocks

    @Test("HabitRadarCalculator handles day-1 empty state, 7-day 4-axis normalization, midnight streaks, and 0/3/7/14 theme unlocks")
    func habitRadarScoringStreaksAndUnlocks() {
        let calc = HabitRadarCalculator()
        let (today, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 21, minute: 0)

        // Day-1 empty state
        let empty = calc.compute(journal: .empty, referenceDate: today, calendar: cal)
        #expect(empty.isEmptyHistory == true)
        #expect(empty.bodyScore == 0)
        #expect(empty.focusScore == 0)
        #expect(empty.visionScore == 0)
        #expect(empty.rhythmScore == 0)
        #expect(empty.activeDaysStreak == 0)
        #expect(empty.longestStreak == 0)
        #expect(empty.unlockedThemes == [.nocturnalAmber])
        #expect(empty.nextUnlockTheme == .alpineAurora)
        #expect(empty.daysToNextUnlock == 3)

        // Build 14 consecutive active days ending today
        var journal = DailyRhythmJournalRecord.empty
        let blockID = UUID()
        let snackID = UUID()
        for offset in stride(from: -13, through: 0, by: 1) {
            let day = cal.date(byAdding: .day, value: offset, to: today)!
            let key = DailyRhythmScheduler.cycleKey(for: day, calendar: cal)
            journal.complianceHistory.append(
                DailyComplianceRecord(
                    cycleKey: key,
                    blockID: blockID,
                    completedWithoutExcessOverride: true,
                    emergencyPassesUsed: 0,
                    phoneParked: true,
                    recordedAt: day
                )
            )
            // Populate last 7 days with full Body (2/day = 14), Focus (45m/day = 315m), Vision (3/day = 21)
            if offset >= -6 {
                for _ in 0..<2 {
                    journal.exerciseSnackLogs.append(
                        ExerciseSnackLogRecord(cycleKey: key, snackID: snackID, snackName: "Push-ups", repCount: 15, unit: "reps", completedAt: day)
                    )
                }
                journal.deepWorkSessionLogs.append(
                    DeepWorkSessionLogRecord(
                        cycleKey: key,
                        startedAt: day.addingTimeInterval(-2700),
                        endedAt: day,
                        durationMinutes: 45,
                        completedNaturally: true,
                        focusLabel: "Deep Coding"
                    )
                )
                for _ in 0..<3 {
                    journal.eyeCareBreakLogs.append(
                        EyeCareBreakLogRecord(cycleKey: key, completedAt: day)
                    )
                }
            }
        }

        let full14 = calc.compute(journal: journal, referenceDate: today, calendar: cal)
        #expect(full14.isEmptyHistory == false)
        #expect(full14.bodyScore == 100)
        #expect(full14.focusScore == 100)
        #expect(full14.visionScore == 100)
        #expect(full14.rhythmScore == 100)
        #expect(full14.activeDaysStreak == 14)
        #expect(full14.longestStreak == 14)
        #expect(full14.unlockedThemes == CurtainThemeID.allCases)
        #expect(full14.nextUnlockTheme == nil)
        #expect(full14.daysToNextUnlock == nil)

        // Crossing midnight into Dec 26 00:05 AM preserves the 14-day streak until a full calendar day is missed
        let (justAfterMidnight, _) = Self.makeUTCDate(year: 2026, month: 12, day: 26, hour: 0, minute: 5)
        let afterMidnightSummary = calc.compute(journal: journal, referenceDate: justAfterMidnight, calendar: cal)
        #expect(afterMidnightSummary.activeDaysStreak == 14)

        // Missing a full day (Dec 27) resets current streak to 0 while longestStreak stays 14
        let (missedDay, _) = Self.makeUTCDate(year: 2026, month: 12, day: 27, hour: 12, minute: 0)
        let afterMiss = calc.compute(journal: journal, referenceDate: missedDay, calendar: cal)
        #expect(afterMiss.activeDaysStreak == 0)
        #expect(afterMiss.longestStreak == 14)

        // Check intermediate unlock thresholds: 3 active days -> alpineAurora; 7 -> frostMist
        var threeDayJournal = DailyRhythmJournalRecord.empty
        for offset in [-2, -1, 0] {
            let day = cal.date(byAdding: .day, value: offset, to: today)!
            let key = DailyRhythmScheduler.cycleKey(for: day, calendar: cal)
            threeDayJournal.eyeCareBreakLogs.append(EyeCareBreakLogRecord(cycleKey: key, completedAt: day))
        }
        let threeSummary = calc.compute(journal: threeDayJournal, referenceDate: today, calendar: cal)
        #expect(threeSummary.unlockedThemes == [.nocturnalAmber, .alpineAurora])
        #expect(threeSummary.nextUnlockTheme == .frostMist)
        #expect(threeSummary.daysToNextUnlock == 4)

        var sevenDayJournal = DailyRhythmJournalRecord.empty
        for offset in -6...0 {
            let day = cal.date(byAdding: .day, value: offset, to: today)!
            let key = DailyRhythmScheduler.cycleKey(for: day, calendar: cal)
            sevenDayJournal.eyeCareBreakLogs.append(EyeCareBreakLogRecord(cycleKey: key, completedAt: day))
        }
        let sevenSummary = calc.compute(journal: sevenDayJournal, referenceDate: today, calendar: cal)
        #expect(sevenSummary.unlockedThemes == [.nocturnalAmber, .alpineAurora, .frostMist])
        #expect(sevenSummary.nextUnlockTheme == .deepIndigo)
        #expect(sevenSummary.daysToNextUnlock == 7)
    }

    // MARK: - 5. Hard WCAG >= 4.5:1 Contrast Gate Across All 4 Curtain Themes × Dark & Light

    @Test("All 4 CurtainThemeID palettes pass WCAG >= 4.5:1 in BOTH dark and light appearances across primaryText, secondaryText, onAccent, and accentText on glow peak")
    func allCurtainThemePalettesMeetWCAGAA() {
        let tones: [ObsidianTheme.CurtainAtmosphereTone] = [.sleep, .exercise, .warmBreak]
        for theme in CurtainThemeID.allCases {
            for scheme in [ColorScheme.dark, ColorScheme.light] {
                let audit = ObsidianTheme.curtainThemeContrastAudit(for: scheme, theme: theme)
                #expect(
                    audit.primaryOnDeepBase >= 4.5,
                    "\(theme.rawValue) (\(scheme)) primaryOnDeepBase \(audit.primaryOnDeepBase) < 4.5"
                )
                #expect(
                    audit.secondaryOnDeepBase >= 4.5,
                    "\(theme.rawValue) (\(scheme)) secondaryOnDeepBase \(audit.secondaryOnDeepBase) < 4.5"
                )
                #expect(
                    audit.onAccentOnAccent >= 4.5,
                    "\(theme.rawValue) (\(scheme)) onAccentOnAccent \(audit.onAccentOnAccent) < 4.5"
                )
                for tone in tones {
                    let accentOnPeak = ObsidianTheme.curtainAccentTextOnGlowPeakContrast(
                        for: scheme,
                        theme: theme,
                        tone: tone
                    )
                    #expect(
                        accentOnPeak >= 4.5,
                        "\(theme.rawValue) (\(scheme), \(tone)) accentTextOnGlowPeak \(accentOnPeak) < 4.5"
                    )
                    // Touch every contract Color factory to verify runtime availability
                    _ = ObsidianTheme.curtainDeepBase(for: scheme, theme: theme)
                    _ = ObsidianTheme.curtainAtmosphereTop(for: scheme, theme: theme, tone: tone)
                    _ = ObsidianTheme.curtainHorizonGlow(for: scheme, theme: theme, tone: tone)
                    _ = ObsidianTheme.curtainPrimaryText(for: scheme, theme: theme)
                    _ = ObsidianTheme.curtainSecondaryText(for: scheme, theme: theme)
                    _ = ObsidianTheme.curtainAccent(for: scheme, theme: theme)
                    _ = ObsidianTheme.curtainOnAccent(for: scheme, theme: theme)
                    _ = ObsidianTheme.curtainAccentText(for: scheme, theme: theme)
                }
            }
        }
    }

    // MARK: - 6. DailyWrapUpBuilder Aggregation

    @Test("DailyWrapUpBuilder aggregates Deep Work minutes, top Stage durations, exercise reps summary, eye-care breaks, and today's one win")
    func dailyWrapUpBuilderAggregation() {
        let builder = DailyWrapUpBuilder()
        let (today, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 22, minute: 30)
        let todayKey = DailyRhythmScheduler.cycleKey(for: today, calendar: cal)
        let yesterdayKey = DailyRhythmScheduler.cycleKey(for: cal.date(byAdding: .day, value: -1, to: today)!, calendar: cal)

        let stageCode = UUID()
        let stageDesign = UUID()
        let stageResearch = UUID()
        var journal = DailyRhythmJournalRecord.empty
        journal.deepWorkSessionLogs = [
            DeepWorkSessionLogRecord(cycleKey: todayKey, startedAt: today.addingTimeInterval(-5400), endedAt: today.addingTimeInterval(-2700), durationMinutes: 45, completedNaturally: true, focusLabel: "Core Engine"),
            DeepWorkSessionLogRecord(cycleKey: todayKey, startedAt: today.addingTimeInterval(-3600), endedAt: today, durationMinutes: 60, completedNaturally: true, focusLabel: "UI Polish"),
            DeepWorkSessionLogRecord(cycleKey: yesterdayKey, startedAt: today.addingTimeInterval(-90000), endedAt: today.addingTimeInterval(-86400), durationMinutes: 90, completedNaturally: true, focusLabel: "Yesterday")
        ]
        journal.exerciseSnackLogs = [
            ExerciseSnackLogRecord(cycleKey: todayKey, snackID: UUID(), snackName: "Push-ups", repCount: 15, unit: "reps", completedAt: today),
            ExerciseSnackLogRecord(cycleKey: todayKey, snackID: UUID(), snackName: "Push-ups", repCount: 15, unit: "reps", completedAt: today),
            ExerciseSnackLogRecord(cycleKey: todayKey, snackID: UUID(), snackName: "Wall Sit", repCount: 45, unit: "sec", completedAt: today)
        ]
        journal.eyeCareBreakLogs = [
            EyeCareBreakLogRecord(cycleKey: todayKey, completedAt: today),
            EyeCareBreakLogRecord(cycleKey: todayKey, completedAt: today)
        ]
        journal.shutdownNotes = [
            ShutdownNoteRecord(cycleKey: todayKey, createdAt: today, stoppedAt: "Tests green", tomorrowFirstStep: "Ship Wave 3", todayOneWin: "Shipped offline soundscapes")
        ]

        let summary = builder.build(
            journal: journal,
            stageFocusMinutesByID: [stageCode: 125, stageDesign: 45, stageResearch: 0],
            stageNamesByID: [stageCode: "Engineering", stageDesign: "Design", stageResearch: "Research"],
            referenceDate: today,
            calendar: cal
        )
        #expect(summary.cycleKey == todayKey)
        #expect(summary.totalDeepWorkMinutes == 105)
        #expect(summary.deepWorkSessionCount == 2)
        #expect(summary.topStageDurations.count == 2)
        #expect(summary.topStageDurations[0].stageName == "Engineering")
        #expect(summary.topStageDurations[0].minutes == 125)
        #expect(summary.topStageDurations[1].stageName == "Design")
        #expect(summary.topStageDurations[1].minutes == 45)
        #expect(summary.exerciseSets == 3)
        #expect(summary.exerciseRepsSummary == "Push-ups 30× · Wall Sit 45s")
        #expect(summary.eyeCareBreaksCount == 2)
        #expect(summary.todayOneWin == "Shipped offline soundscapes")
        #expect(summary.hasAnyActivity == true)

        // Empty day check
        let emptySummary = builder.build(
            journal: .empty,
            stageFocusMinutesByID: [:],
            stageNamesByID: [:],
            referenceDate: today,
            calendar: cal
        )
        #expect(emptySummary.totalDeepWorkMinutes == 0)
        #expect(emptySummary.topStageDurations.isEmpty)
        #expect(emptySummary.exerciseSets == 0)
        #expect(emptySummary.todayOneWin.isEmpty)
        #expect(emptySummary.hasAnyActivity == false)
    }

    // MARK: - 7. VisualSpotlightOverlayController Click-Through & `.below` Ordering

    @Test("VisualSpotlightOverlayController stays click-through, orders .below focused window CGWindowID, honors reduceMotion, and clears cleanly")
    func visualSpotlightOverlayControllerLifecycle() {
        let controller = VisualSpotlightOverlayController(orderPanelsOnScreen: false)
        defer { controller.teardown() }

        let frames = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: 1440, y: 0, width: 2560, height: 1440)
        ]
        controller.update(
            isActive: true,
            opacity: 0.22,
            focusedWindowID: 4242,
            focusedWindowFrame: CGRect(x: 100, y: 100, width: 900, height: 700),
            displayFrames: frames,
            reduceMotion: true
        )
        #expect(controller.isActive == true)
        #expect(controller.activeWindowCount == 2)
        #expect(controller.allWindowsIgnoreMouseEvents == true)
        #expect(controller.lastRelativeWindowNumber == 4242)
        #expect(controller.lastOrderingMode == .below)
        #expect(controller.lastUsedReducedMotion == true)

        // Clear when toggled off / Deep Work ends
        controller.update(
            isActive: false,
            opacity: 0.22,
            focusedWindowID: 4242,
            focusedWindowFrame: nil,
            displayFrames: frames,
            reduceMotion: true
        )
        #expect(controller.isActive == false)
        #expect(controller.activeWindowCount == 0)
    }

    // MARK: - 8. Headless UI Controllers (Themed Curtain, MorningHandoff Principles/Wrap-Up & Breadcrumb Store)

    @Test("DailyRhythmOverlayController applies CurtainThemeID and MorningHandoffController renders Stage Principles & Daily Wrap-Up cards cleanly")
    func themedCurtainAndMorningHandoffCardsRenderCleanly() {
        let overlay = DailyRhythmOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { overlay.dismiss() }

        for theme in CurtainThemeID.allCases {
            overlay.present(
                block: .sleepTemplate(),
                endsAt: Date().addingTimeInterval(3600),
                remainingPasses: 1,
                language: .simplifiedChinese,
                curtainTheme: theme,
                audioGuide: NoOpSleepAudioGuide(),
                localAudioPath: nil,
                isDryRunPreview: true,
                displayFrames: [CGRect(x: 0, y: 0, width: 1280, height: 800)]
            )
            #expect(overlay.viewModel.curtainTheme == theme)
            #expect(overlay.activeWindowCount == 1)
        }

        let morning = MorningHandoffController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { morning.dismiss() }

        var dismissedIntention = false
        var dismissedWrapUp = false
        morning.onDismissStageIntentionCard = { dismissedIntention = true }
        morning.onDismissDailyWrapUp = { dismissedWrapUp = true }

        let stageID = UUID()
        let intention = StageIntentionCardPayload(
            stageID: stageID,
            stageName: "Engineering",
            principles: ["Ship small batches", "Verify tests"],
            elapsedMinutesToday: 65,
            softDailyBudgetMinutes: 60,
            isSoftBudgetExceeded: true
        )
        let wrapUp = DailyWrapUpSummary(
            cycleKey: "2026-12-25",
            totalDeepWorkMinutes: 90,
            deepWorkSessionCount: 2,
            topStageDurations: [DailyWrapUpStageDuration(stageID: stageID, stageName: "Engineering", minutes: 90)],
            exerciseSets: 3,
            exerciseRepsSummary: "Push-ups 45×",
            eyeCareBreaksCount: 4,
            todayOneWin: "Closed Wave 3 cleanly"
        )
        morning.update(
            note: nil,
            showCheckIn: false,
            activeNudge: nil,
            stageIntentionCard: intention,
            dailyWrapUpSummary: wrapUp,
            isDailyWrapUpPreview: true,
            language: .english
        )
        #expect(morning.viewModel.stageIntentionCard == intention)
        #expect(morning.viewModel.dailyWrapUpSummary == wrapUp)

        // Escape dismisses wrap-up first, then stage intention card
        morning.triggerPanelCancelOperationForTesting()
        #expect(dismissedWrapUp == true)
        morning.update(
            note: nil,
            showCheckIn: false,
            activeNudge: nil,
            stageIntentionCard: intention,
            dailyWrapUpSummary: nil,
            language: .english
        )
        morning.triggerPanelCancelOperationForTesting()
        #expect(dismissedIntention == true)

        // StagesBarBreadcrumbStore sanitizes & caps to 160 chars and clears in one click
        let breadcrumbStore = StagesBarBreadcrumbStore()
        var savedCallbackText: String?
        var clearedStageID: UUID?
        breadcrumbStore.onSaveBreadcrumb = { _, text in savedCallbackText = text }
        breadcrumbStore.onClearBreadcrumb = { id in clearedStageID = id }
        let sid = StageID(stageID)
        breadcrumbStore.save(stageID: sid, text: "  " + String(repeating: "x", count: 200) + "\n")
        #expect(breadcrumbStore.noteText(for: sid)?.count == 160)
        #expect(savedCallbackText?.count == 160)
        breadcrumbStore.clear(stageID: sid)
        #expect(breadcrumbStore.noteText(for: sid) == nil)
        #expect(clearedStageID == stageID)
    }

    @Test("StageFocusTimeTracker splits midnight-crossing segments across cycle-days and resets soft budget eligibility on the new day")
    func stageFocusTimeTrackerMidnightSplitAndDailyBudgetReset() throws {
        let (paths, root) = try Self.makeTempPaths(prefix: "f005-midnight")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FocusIntelligenceStore(paths: paths)
        let stageID = UUID()
        let (lateNight, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 23, minute: 50)
        let nowBox = OSAllocatedUnfairLock<Date>(initialState: lateNight)

        let tracker = StageFocusTimeTracker(store: store, now: { nowBox.withLock { $0 } }, calendar: cal)
        tracker.setIntentionRule(
            StageIntentionRuleRecord(stageID: stageID, principles: ["Wrap up"], softDailyBudgetMinutes: 10)
        )
        var budgetFireCount = 0
        tracker.onSoftBudgetExceeded = { _, _, _ in budgetFireCount += 1 }

        // 23:50 on Dec 25 -> 00:15 on Dec 26 (10m on Dec 25 + 15m on Dec 26)
        tracker.recordStageSwitch(to: stageID)
        let afterMidnight = lateNight.addingTimeInterval(25 * 60)
        nowBox.withLock { $0 = afterMidnight }
        tracker.flushElapsed()

        let day1 = tracker.configuration.dailyStageFocusLedger.first { $0.cycleKey == "2026-12-25" }
        let day2 = tracker.configuration.dailyStageFocusLedger.first { $0.cycleKey == "2026-12-26" }
        #expect(day1?.secondsByStageID[stageID] == 600)
        #expect(day2?.secondsByStageID[stageID] == 900)
        #expect(budgetFireCount == 1)
    }

    @Test("DailyRhythmSettingsPanel renders Wave 3 sections cleanly in both EN and ZH without nested SystemGlassView")
    func dailyRhythmSettingsPanelWave3HeadlessRender() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        #expect(vm.focusTracker != nil)
        #expect(vm.ambientSoundscape != nil)

        for lang in [AppLanguage.english, .simplifiedChinese] {
            vm.setLanguageOverride(lang)
            let host = NSHostingView(
                rootView: DailyRhythmSettingsPanel(viewModel: vm)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            host.frame = NSRect(x: 0, y: 0, width: 720, height: 960)
            host.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - 9. Review Remediation Regression Tests (P1-1 through P3-3)

    @Test("P1-1 & P1-2 & P2-5: AmbientSoundscapeDSP resets envelope on cold start (zero pop), crossfades live kind switches smoothly, and uses non-blocking RT parameter refresh")
    func ambientSoundscapeColdStartCrossfadeAndNonBlockingRT() {
        let dsp = AmbientSoundscapeDSP(kind: .brownNoise, volume: 0.8, fadeInSeconds: 0.5, sampleRate: 48_000)

        // 1. Warm up to steady-state amplitude
        var warmup = [Float](repeating: 0, count: 48_000)
        warmup.withUnsafeMutableBufferPointer { buf in
            dsp.render(into: buf.baseAddress!, frameCount: 48_000, sampleRate: 48_000)
        }
        let steadyBefore = sqrt(warmup[36_000..<48_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 12_000.0)
        #expect(steadyBefore > 0.01)

        // 2. P1-2a: Simulate stopImmediately() -> play() cold start: envelope MUST restart from 0.0 (no startup pop!)
        dsp.resetForColdStart()
        dsp.configure(kind: .brownNoise, volume: 0.8, fadeInSeconds: 0.5)
        var coldRestart = [Float](repeating: 0, count: 48_000)
        coldRestart.withUnsafeMutableBufferPointer { buf in
            dsp.render(into: buf.baseAddress!, frameCount: 48_000, sampleRate: 48_000)
        }
        #expect(abs(coldRestart[0]) < 0.005, "Cold restart sample[0] popped at \(coldRestart[0])")
        let earlyRestartRMS = sqrt(coldRestart[0..<1_500].reduce(0.0) { $0 + Double($1) * Double($1) } / 1_500.0)
        let steadyRestartRMS = sqrt(coldRestart[36_000..<48_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 12_000.0)
        #expect(steadyRestartRMS > earlyRestartRMS * 2.5, "Cold restart did not fade in smoothly: early=\(earlyRestartRMS) steady=\(steadyRestartRMS)")

        // 3. P1-2b: Live kind switch while playing must crossfade smoothly (no full-scale step click)
        let lastBeforeSwitch = coldRestart[coldRestart.count - 1]
        dsp.configure(kind: .pinkNoise, volume: 0.8, fadeInSeconds: 0.5)
        var afterSwitch = [Float](repeating: 0, count: 4_800)
        afterSwitch.withUnsafeMutableBufferPointer { buf in
            dsp.render(into: buf.baseAddress!, frameCount: 4_800, sampleRate: 48_000)
        }
        let boundaryJump = abs(afterSwitch[0] - lastBeforeSwitch)
        #expect(boundaryJump < 0.15, "Live kind switch produced harsh discontinuity jump: \(boundaryJump)")
        #expect(dsp.didPerformCrossfadeForTesting == true)

        // 4. P2-5: Explicit standard non-interleaved Float32 format builder
        let fmt = LiveAmbientSoundscapeEngine.makeStandardRenderFormat(sampleRate: 48_000, channelCount: 2)
        #expect(fmt != nil)
        #expect(fmt?.commonFormat == .pcmFormatFloat32)
        #expect(fmt?.isInterleaved == false)
        #expect(fmt?.channelCount == 2)
    }

    @Test("P1-3: AmbientSoundscapeSynthesizing fires onPlaybackStateChanged when device disconnect stops playback")
    func ambientSoundscapeDeviceDisconnectNotifiesPlaybackState() {
        let synth = NoOpAmbientSoundscapeSynthesizer()
        let states = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        synth.setOnPlaybackStateChanged { playing in
            states.withLock { $0.append(playing) }
        }
        synth.play(kind: .gentleRain, volume: 0.5, fadeInSeconds: 1.0)
        synth.simulateExternalStopForTesting()
        #expect(synth.isPlaying == false)
        #expect(states.withLock { $0 } == [true, false])
    }

    @Test("P1-4 & P2-1: VisualSpotlight filters mirrored displays, converts CG top-left frames to AppKit bottom-left, and keeps hide() fade-out idempotent")
    func visualSpotlightCoordinatesMirroredFilterAndHideIdempotency() async throws {
        let primaryFP = DisplayFingerprint(displayUUID: "p1", hardwareSerial: "P1", vendorID: 1, modelID: 1)
        let extFP = DisplayFingerprint(displayUUID: "e1", hardwareSerial: "E1", vendorID: 2, modelID: 2)
        let mirrorFP = DisplayFingerprint(displayUUID: "m1", hardwareSerial: "M1", vendorID: 3, modelID: 3)

        // Primary 1440x900 (AppKit y=0..900), External 2560x1440 stacked above in CG (CG y=-1440..0 -> AppKit y=900..2340)
        let primary = MonitorSnapshot(
            displayID: 1,
            fingerprint: primaryFP,
            index: 1,
            localizedName: "Built-in",
            nickname: nil,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            safeAreaFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            appKitSafeAreaFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil,
            isExcluded: false,
            isPinned: false
        )
        let external = MonitorSnapshot(
            displayID: 2,
            fingerprint: extFP,
            index: 2,
            localizedName: "External",
            nickname: nil,
            frame: CGRect(x: 0, y: -1440, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: -1415, width: 2560, height: 1415),
            safeAreaFrame: CGRect(x: 0, y: -1415, width: 2560, height: 1415),
            appKitFrame: CGRect(x: 0, y: 900, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 900, width: 2560, height: 1415),
            appKitSafeAreaFrame: CGRect(x: 0, y: 900, width: 2560, height: 1415),
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil,
            isExcluded: false,
            isPinned: false
        )
        let mirrored = MonitorSnapshot(
            displayID: 3,
            fingerprint: mirrorFP,
            index: 3,
            localizedName: "Mirror",
            nickname: nil,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            safeAreaFrame: CGRect(x: 0, y: 25, width: 1440, height: 875),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            appKitSafeAreaFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: 1,
            isExcluded: false,
            isPinned: false
        )

        // Focused window on external monitor in CG coords: x=100, y=-1200, w=800, h=600 -> AppKit y = 900 - (-1200 + 600) = 1500
        let resolved = VisualSpotlightOverlayController.resolveAppKitTargets(
            monitors: [primary, external, mirrored],
            focusedWindowCGFrame: CGRect(x: 100, y: -1200, width: 800, height: 600)
        )
        #expect(resolved.appKitFrames.count == 2) // mirrored filtered out
        #expect(resolved.appKitFrames[0] == CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(resolved.appKitFrames[1] == CGRect(x: 0, y: 900, width: 2560, height: 1440))
        #expect(resolved.focusedAppKitFrame == CGRect(x: 100, y: 1500, width: 800, height: 600))

        let controller = VisualSpotlightOverlayController(orderPanelsOnScreen: false, allowAnimatedFadeInHeadless: true)
        defer { controller.teardown() }
        controller.update(
            isActive: true,
            opacity: 0.20,
            focusedWindowID: 777,
            focusedWindowFrame: resolved.focusedAppKitFrame,
            displayFrames: resolved.appKitFrames,
            reduceMotion: false
        )
        #expect(controller.lastAppliedWindowFrames == resolved.appKitFrames)
        #expect(controller.lastFocusedDisplayIndex == 1)

        // P2-1: Rapid repeated hide() calls must NOT cancel/restart the in-flight 180ms fade-out task
        controller.hide(reduceMotion: false)
        controller.hide(reduceMotion: false)
        controller.hide(reduceMotion: false)
        #expect(controller.fadeOutScheduleCount == 1)
        await Self.waitUntil { controller.activeWindowCount == 0 }
        #expect(controller.activeWindowCount == 0)
    }

    @Test("P1-6 & P1-7 & P1-8: StageFocusTimeTracker enforces theme unlocks, ignores wake while still locked, and fires one-shot soft budget deadline while staying in Stage")
    func stageFocusTimeTrackerUnlockGatingLockedWakeAndOneShotBudgetTimer() async throws {
        let (paths, root) = try Self.makeTempPaths(prefix: "f005-p1-fixes")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FocusIntelligenceStore(paths: paths)
        let stageID = UUID()
        let (startDay, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 14, minute: 0)
        let nowBox = OSAllocatedUnfairLock<Date>(initialState: startDay)

        let tracker = StageFocusTimeTracker(
            store: store,
            now: { nowBox.withLock { $0 } },
            calendar: cal,
            softBudgetDelayOverrideSeconds: 0.05
        )
        defer { tracker.shutdown() }

        // P1-6: Reject locked theme selection and fall back to .nocturnalAmber
        let rejected = tracker.setSelectedCurtainTheme(.alpineAurora, unlockedThemes: [.nocturnalAmber])
        #expect(rejected == false)
        #expect(tracker.configuration.selectedCurtainTheme == .nocturnalAmber)
        #expect(tracker.resolvedCurtainTheme(unlockedThemes: [.nocturnalAmber]) == .nocturnalAmber)

        let accepted = tracker.setSelectedCurtainTheme(.alpineAurora, unlockedThemes: [.nocturnalAmber, .alpineAurora])
        #expect(accepted == true)
        #expect(tracker.resolvedCurtainTheme(unlockedThemes: [.nocturnalAmber, .alpineAurora]) == .alpineAurora)
        #expect(tracker.resolvedCurtainTheme(unlockedThemes: [.nocturnalAmber]) == .nocturnalAmber)

        // P1-7: .screenLocked -> .screensDidWake(isCurrentlyLocked: true) MUST stay paused until .screenUnlocked
        tracker.recordStageSwitch(to: stageID)
        nowBox.withLock { $0 = startDay.addingTimeInterval(120) }
        tracker.handleSystemLifecycleEvent(.screenLocked, isCurrentlyLocked: true)
        #expect(tracker.isPaused == true)
        #expect(tracker.totalSecondsToday(for: stageID) == 120)

        nowBox.withLock { $0 = startDay.addingTimeInterval(420) }
        tracker.handleSystemLifecycleEvent(.screensDidWake, isCurrentlyLocked: true)
        #expect(tracker.isPaused == true)

        nowBox.withLock { $0 = startDay.addingTimeInterval(720) }
        tracker.handleSystemLifecycleEvent(.screenUnlocked, isCurrentlyLocked: false)
        #expect(tracker.isPaused == false)
        #expect(tracker.totalSecondsToday(for: stageID) == 120)

        // P1-8: Soft daily budget fires automatically via one-shot deadline Task while staying inside Stage
        var fired: (UUID, Int, Int)?
        tracker.onSoftBudgetExceeded = { id, elapsed, budget in
            fired = (id, elapsed, budget)
        }
        tracker.setIntentionRule(
            StageIntentionRuleRecord(stageID: stageID, principles: ["Stay focused"], softDailyBudgetMinutes: 10)
        )
        // Advance clock past the 10-minute budget (already have 2m + 9m = 11m) while remaining in stageID
        nowBox.withLock { $0 = startDay.addingTimeInterval(720 + 540) }
        await Self.waitUntil { fired != nil }
        #expect(fired?.0 == stageID)
        #expect(fired?.2 == 10)
    }

    @Test("P2-4, P3-2 & P3-3: IMEMarkedTextSubmitGate Escape protection, 0-minute aborted Deep Work exclusion, and bare \\r principle normalization")
    func imeEscapeProtectionZeroMinuteDeepWorkAndCarriageReturnSanitization() async throws {
        // P2-4: IME Escape cancel gate blocks cancel when marked text is active and fires when clear
        var cancelled = false
        let gate = IMEMarkedTextSubmitGate(onSubmit: {}, onCancel: { cancelled = true })
        #expect(gate.shouldCancelOnEscape(hasMarkedText: true) == false)
        #expect(cancelled == false)
        #expect(gate.shouldCancelOnEscape(hasMarkedText: false) == true)
        #expect(cancelled == true)

        // P3-3: Bare \r normalized to space in StageIntentionRuleRecord.sanitizePrinciples
        let rule = StageIntentionRuleRecord(
            stageID: UUID(),
            principles: ["Line A\rLine B\r\nLine C\nLine D"]
        )
        #expect(rule.principles == ["Line A Line B Line C Line D"])

        // P3-2: Aborted 0-minute Deep Work stop is NOT logged or counted in DailyWrapUpSummary
        let (paths, root) = try Self.makeTempPaths(prefix: "f005-p3-2")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DailyRhythmStore(paths: paths)
        let (now, cal) = Self.makeUTCDate(year: 2026, month: 12, day: 25, hour: 15, minute: 0)
        let manager = DailyRhythmManager(store: store, stageManager: nil, now: { now }, calendar: cal)
        await manager.startDeepWorkShield(durationMinutes: 45, shieldedStageIDs: [], focusLabel: "Aborted")
        await manager.stopDeepWorkShield(completedNaturally: false)
        #expect(manager.journal.deepWorkSessionLogs.isEmpty)

        // Also ensure DailyWrapUpBuilder ignores any legacy 0-min aborted record
        var legacyJournal = DailyRhythmJournalRecord.empty
        let key = DailyRhythmScheduler.cycleKey(for: now, calendar: cal)
        legacyJournal.deepWorkSessionLogs = [
            DeepWorkSessionLogRecord(cycleKey: key, startedAt: now, endedAt: now, durationMinutes: 0, completedNaturally: false, focusLabel: "Aborted")
        ]
        let wrapUp = DailyWrapUpBuilder().build(
            journal: legacyJournal,
            stageFocusMinutesByID: [:],
            stageNamesByID: [:],
            referenceDate: now,
            calendar: cal
        )
        #expect(wrapUp.deepWorkSessionCount == 0)
        #expect(wrapUp.totalDeepWorkMinutes == 0)
        #expect(wrapUp.hasAnyActivity == false)
    }
}
