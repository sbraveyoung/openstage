import Foundation
import OpenStagePersistence

public struct DailyWrapUpStageDuration: Sendable, Equatable, Identifiable {
    public var id: UUID { stageID }
    public let stageID: UUID
    public let stageName: String
    public let minutes: Int

    public init(stageID: UUID, stageName: String, minutes: Int) {
        self.stageID = stageID
        self.stageName = stageName
        self.minutes = max(0, minutes)
    }
}

/// End-of-day cognitive closure summary surfaced in the 15-second Daily Wrap-Up card.
public struct DailyWrapUpSummary: Sendable, Equatable {
    public let cycleKey: String
    public let totalDeepWorkMinutes: Int
    public let deepWorkSessionCount: Int
    public let topStageDurations: [DailyWrapUpStageDuration]
    public let exerciseSets: Int
    public let exerciseRepsSummary: String
    public let eyeCareBreaksCount: Int
    public let todayOneWin: String

    public var hasAnyActivity: Bool {
        totalDeepWorkMinutes > 0
            || !topStageDurations.isEmpty
            || exerciseSets > 0
            || eyeCareBreaksCount > 0
            || !todayOneWin.isEmpty
    }

    public init(
        cycleKey: String,
        totalDeepWorkMinutes: Int,
        deepWorkSessionCount: Int,
        topStageDurations: [DailyWrapUpStageDuration],
        exerciseSets: Int,
        exerciseRepsSummary: String,
        eyeCareBreaksCount: Int,
        todayOneWin: String
    ) {
        self.cycleKey = cycleKey
        self.totalDeepWorkMinutes = max(0, totalDeepWorkMinutes)
        self.deepWorkSessionCount = max(0, deepWorkSessionCount)
        self.topStageDurations = topStageDurations
        self.exerciseSets = max(0, exerciseSets)
        self.exerciseRepsSummary = exerciseRepsSummary
        self.eyeCareBreaksCount = max(0, eyeCareBreaksCount)
        self.todayOneWin = todayOneWin
    }
}

public struct DailyWrapUpBuilder: Sendable {
    public static let maxTopStages: Int = 4

    public init() {}

    public func build(
        journal: DailyRhythmJournalRecord,
        stageFocusMinutesByID: [UUID: Int],
        stageNamesByID: [UUID: String],
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> DailyWrapUpSummary {
        let cycleKey = DailyRhythmScheduler.cycleKey(for: referenceDate, calendar: calendar)

        let todayDeepWork = journal.deepWorkSessionLogs.filter {
            $0.cycleKey == cycleKey && ($0.durationMinutes > 0 || $0.completedNaturally)
        }
        let totalDeepWorkMinutes = todayDeepWork.reduce(0) { $0 + max(0, $1.durationMinutes) }

        let topStageDurations = stageFocusMinutesByID
            .compactMap { stageID, minutes -> DailyWrapUpStageDuration? in
                guard minutes > 0 else { return nil }
                let resolvedName = stageNamesByID[stageID]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (resolvedName?.isEmpty == false) ? resolvedName! : stageID.uuidString.prefix(8).description
                return DailyWrapUpStageDuration(stageID: stageID, stageName: label, minutes: minutes)
            }
            .sorted { lhs, rhs in
                if lhs.minutes != rhs.minutes { return lhs.minutes > rhs.minutes }
                return lhs.stageName.localizedCaseInsensitiveCompare(rhs.stageName) == .orderedAscending
            }
            .prefix(Self.maxTopStages)

        let todayExercises = journal.exerciseSnackLogs.filter { $0.cycleKey == cycleKey }
        var repsByName: [String: (count: Int, unit: String)] = [:]
        var orderedNames: [String] = []
        for entry in todayExercises {
            if let existing = repsByName[entry.snackName] {
                repsByName[entry.snackName] = (existing.count + entry.repCount, existing.unit)
            } else {
                orderedNames.append(entry.snackName)
                repsByName[entry.snackName] = (entry.repCount, entry.unit)
            }
        }
        let exerciseRepsSummary = orderedNames.compactMap { name -> String? in
            guard let item = repsByName[name] else { return nil }
            let suffix = item.unit == "sec" ? "s" : "×"
            return "\(name) \(item.count)\(suffix)"
        }.joined(separator: " · ")

        let eyeCareCount = journal.eyeCareBreakLogs.filter { $0.cycleKey == cycleKey }.count

        let todayOneWin = journal.shutdownNotes
            .last(where: { $0.cycleKey == cycleKey && !$0.todayOneWin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .todayOneWin
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return DailyWrapUpSummary(
            cycleKey: cycleKey,
            totalDeepWorkMinutes: totalDeepWorkMinutes,
            deepWorkSessionCount: todayDeepWork.count,
            topStageDurations: Array(topStageDurations),
            exerciseSets: todayExercises.count,
            exerciseRepsSummary: exerciseRepsSummary,
            eyeCareBreaksCount: eyeCareCount,
            todayOneWin: todayOneWin
        )
    }
}
