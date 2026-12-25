import Foundation
import OpenStagePersistence

/// Computed strictly-local 7-day 4-axis habit radar summary (never persisted or transmitted).
public struct HabitRadarSummary: Sendable, Equatable {
    public let bodyScore: Int
    public let focusScore: Int
    public let visionScore: Int
    public let rhythmScore: Int
    public let activeDaysStreak: Int
    public let longestStreak: Int
    public let totalActiveDays: Int
    public let isEmptyHistory: Bool
    public let unlockedThemes: [CurtainThemeID]
    public let nextUnlockTheme: CurtainThemeID?
    public let daysToNextUnlock: Int?

    public init(
        bodyScore: Int,
        focusScore: Int,
        visionScore: Int,
        rhythmScore: Int,
        activeDaysStreak: Int,
        longestStreak: Int,
        totalActiveDays: Int,
        isEmptyHistory: Bool,
        unlockedThemes: [CurtainThemeID],
        nextUnlockTheme: CurtainThemeID?,
        daysToNextUnlock: Int?
    ) {
        self.bodyScore = min(max(0, bodyScore), 100)
        self.focusScore = min(max(0, focusScore), 100)
        self.visionScore = min(max(0, visionScore), 100)
        self.rhythmScore = min(max(0, rhythmScore), 100)
        self.activeDaysStreak = max(0, activeDaysStreak)
        self.longestStreak = max(0, longestStreak)
        self.totalActiveDays = max(0, totalActiveDays)
        self.isEmptyHistory = isEmptyHistory
        self.unlockedThemes = unlockedThemes
        self.nextUnlockTheme = nextUnlockTheme
        self.daysToNextUnlock = daysToNextUnlock
    }
}

/// Deterministic local evaluator for the 7-day rolling 4-axis Habit Radar (Body, Focus, Vision, Rhythm),
/// midnight-safe active-day streaks, and calm Curtain Theme palette unlocks.
public struct HabitRadarCalculator: Sendable {
    public static let bodyWeeklyTargetSets: Double = 14.0        // 2 sets / day
    public static let focusWeeklyTargetMinutes: Double = 315.0   // 45 min / day
    public static let visionWeeklyTargetBreaks: Double = 21.0    // 3 breaks / day
    public static let rhythmWeeklyTargetDays: Double = 7.0       // 7 compliant days

    public init() {}

    public func compute(
        journal: DailyRhythmJournalRecord,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> HabitRadarSummary {
        let refDay = calendar.startOfDay(for: referenceDate)
        let windowKeys: Set<String> = Set(
            stride(from: -6, through: 0, by: 1).compactMap { offset -> String? in
                guard let day = calendar.date(byAdding: .day, value: offset, to: refDay) else { return nil }
                return DailyRhythmScheduler.cycleKey(for: day, calendar: calendar)
            }
        )

        // 1. Body pillar (7-day Exercise Snacks sets)
        let bodySets = journal.exerciseSnackLogs.filter { windowKeys.contains($0.cycleKey) }.count
        let bodyScore = Self.normalizedPercent(Double(bodySets), target: Self.bodyWeeklyTargetSets)

        // 2. Focus pillar (7-day Deep Work minutes)
        let focusMinutes = journal.deepWorkSessionLogs
            .filter { windowKeys.contains($0.cycleKey) }
            .reduce(0) { $0 + max(0, $1.durationMinutes) }
        let focusScore = Self.normalizedPercent(Double(focusMinutes), target: Self.focusWeeklyTargetMinutes)

        // 3. Vision pillar (7-day 20-20-20 Eye Care breaks)
        let visionBreaks = journal.eyeCareBreakLogs.filter { windowKeys.contains($0.cycleKey) }.count
        let visionScore = Self.normalizedPercent(Double(visionBreaks), target: Self.visionWeeklyTargetBreaks)

        // 4. Rhythm pillar (7-day compliant Sleep/Break days)
        var compliantDays = 0
        for key in windowKeys {
            let entries = journal.complianceHistory.filter { $0.cycleKey == key }
            if !entries.isEmpty && entries.allSatisfy(\.completedWithoutExcessOverride) {
                compliantDays += 1
            }
        }
        let rhythmScore = Self.normalizedPercent(Double(compliantDays), target: Self.rhythmWeeklyTargetDays)

        // 5. Distinct active days across entire local history for streaks & theme milestones
        var activeKeys = Set<String>()
        for entry in journal.exerciseSnackLogs { activeKeys.insert(entry.cycleKey) }
        for entry in journal.deepWorkSessionLogs where entry.durationMinutes > 0 || entry.completedNaturally {
            activeKeys.insert(entry.cycleKey)
        }
        for entry in journal.eyeCareBreakLogs { activeKeys.insert(entry.cycleKey) }
        for entry in journal.complianceHistory where entry.completedWithoutExcessOverride {
            activeKeys.insert(entry.cycleKey)
        }
        for entry in journal.morningCheckIns { activeKeys.insert(entry.cycleKey) }
        for entry in journal.shutdownNotes { activeKeys.insert(entry.cycleKey) }

        let todayKey = DailyRhythmScheduler.cycleKey(for: refDay, calendar: calendar)
        let activeDates = activeKeys
            .compactMap { Self.parseCycleKey($0, calendar: calendar) }
            .filter { $0 <= refDay }
            .sorted()

        let longestStreak = Self.computeLongestStreak(sortedDays: activeDates, calendar: calendar)
        let activeDaysStreak = Self.computeCurrentStreak(
            activeKeys: activeKeys,
            referenceDay: refDay,
            todayKey: todayKey,
            calendar: calendar
        )
        let totalActiveDays = activeDates.count
        let isEmptyHistory = totalActiveDays == 0

        let unlockedThemes = CurtainThemeID.allCases.filter { totalActiveDays >= $0.unlockActiveDays }
        let nextLocked = CurtainThemeID.allCases.first { totalActiveDays < $0.unlockActiveDays }
        let daysToNext = nextLocked.map { max(1, $0.unlockActiveDays - totalActiveDays) }

        return HabitRadarSummary(
            bodyScore: bodyScore,
            focusScore: focusScore,
            visionScore: visionScore,
            rhythmScore: rhythmScore,
            activeDaysStreak: activeDaysStreak,
            longestStreak: longestStreak,
            totalActiveDays: totalActiveDays,
            isEmptyHistory: isEmptyHistory,
            unlockedThemes: unlockedThemes,
            nextUnlockTheme: nextLocked,
            daysToNextUnlock: daysToNext
        )
    }

    public func isThemeUnlocked(_ theme: CurtainThemeID, summary: HabitRadarSummary) -> Bool {
        summary.unlockedThemes.contains(theme)
    }

    private static func normalizedPercent(_ value: Double, target: Double) -> Int {
        guard value > 0, target > 0 else { return 0 }
        return min(100, Int(((value / target) * 100.0).rounded()))
    }

    private static func parseCycleKey(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func computeLongestStreak(sortedDays: [Date], calendar: Calendar) -> Int {
        guard !sortedDays.isEmpty else { return 0 }
        var best = 1
        var current = 1
        for idx in 1..<sortedDays.count {
            let prev = sortedDays[idx - 1]
            let curr = sortedDays[idx]
            if let expectedNext = calendar.date(byAdding: .day, value: 1, to: prev),
               calendar.isDate(expectedNext, inSameDayAs: curr) {
                current += 1
                if current > best { best = current }
            } else if !calendar.isDate(prev, inSameDayAs: curr) {
                current = 1
            }
        }
        return best
    }

    private static func computeCurrentStreak(
        activeKeys: Set<String>,
        referenceDay: Date,
        todayKey: String,
        calendar: Calendar
    ) -> Int {
        var cursor: Date
        if activeKeys.contains(todayKey) {
            cursor = referenceDay
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDay),
                  activeKeys.contains(DailyRhythmScheduler.cycleKey(for: yesterday, calendar: calendar)) {
            cursor = yesterday
        } else {
            return 0
        }

        var streak = 0
        while activeKeys.contains(DailyRhythmScheduler.cycleKey(for: cursor, calendar: calendar)) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }
}
