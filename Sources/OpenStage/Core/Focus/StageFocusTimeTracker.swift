import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem

/// Event-driven per-Stage daily focus duration tracker and persisted Focus Intelligence manager.
/// Accumulates active Stage seconds without polling timers, pauses on OS screen lock/sleep,
/// prunes ledger entries older than 30 days, and triggers a once-per-day soft budget callback.
@MainActor
@Observable
public final class StageFocusTimeTracker {
    public static let ledgerRetentionDays: Int = 30

    public private(set) var configuration: FocusIntelligenceConfigurationRecord
    public private(set) var lastLoadWarning: String?
    public private(set) var activeStageID: UUID?
    public private(set) var isPaused: Bool = false
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored
    public let store: any FocusIntelligenceStoring
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private let calendar: Calendar
    @ObservationIgnored
    private var segmentStartedAt: Date?
    @ObservationIgnored
    private var firedSoftBudgetKeys: Set<String> = []

    /// Fired at most once per Stage per cycle-day when accumulated minutes reach or exceed `softDailyBudgetMinutes`.
    @ObservationIgnored
    public var onSoftBudgetExceeded: (@MainActor (_ stageID: UUID, _ elapsedMinutes: Int, _ budgetMinutes: Int) -> Void)?
    @ObservationIgnored
    public var onConfigurationChanged: (@MainActor () -> Void)?

    public init(
        store: any FocusIntelligenceStoring,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.store = store
        self.nowProvider = now
        self.calendar = calendar

        let loaded = store.loadConfiguration()
        self.configuration = loaded.value
        self.lastLoadWarning = loaded.warning
    }

    // MARK: - Event-Driven Focus Time Accumulation

    public func recordStageSwitch(to stageID: UUID?, at date: Date? = nil) {
        let timestamp = date ?? nowProvider()
        let prevStageID = activeStageID
        let mutated = commitElapsedSegment(upTo: timestamp)
        let pruned = pruneLedger(referenceDate: timestamp)

        activeStageID = stageID
        if !isPaused, stageID != nil {
            segmentStartedAt = timestamp
        } else {
            segmentStartedAt = nil
        }

        if mutated || pruned {
            persistConfiguration()
        }
        if let prevStageID {
            checkSoftBudgetIfNeeded(for: prevStageID, at: timestamp)
        }
        if let stageID, stageID != prevStageID {
            checkSoftBudgetIfNeeded(for: stageID, at: timestamp)
        }
        revision &+= 1
        if mutated || pruned {
            onConfigurationChanged?()
        }
    }

    public func handleSystemLifecycleEvent(_ event: SleepWakeLifecycleEvent, at date: Date? = nil) {
        let timestamp = date ?? nowProvider()
        switch event {
        case .screenLocked, .willSleep, .screensDidSleep:
            guard !isPaused else { return }
            let mutated = commitElapsedSegment(upTo: timestamp)
            let pruned = pruneLedger(referenceDate: timestamp)
            isPaused = true
            segmentStartedAt = nil
            if mutated || pruned {
                persistConfiguration()
            }
            if let stageID = activeStageID {
                checkSoftBudgetIfNeeded(for: stageID, at: timestamp)
            }
            revision &+= 1

        case .screenUnlocked, .didWake, .screensDidWake:
            guard isPaused else { return }
            isPaused = false
            segmentStartedAt = (activeStageID != nil) ? timestamp : nil
            revision &+= 1
        }
    }

    public func flushElapsed(at date: Date? = nil) {
        let timestamp = date ?? nowProvider()
        let mutated = commitElapsedSegment(upTo: timestamp)
        let pruned = pruneLedger(referenceDate: timestamp)
        if !isPaused, activeStageID != nil {
            segmentStartedAt = timestamp
        }
        if mutated || pruned {
            persistConfiguration()
            onConfigurationChanged?()
        }
        if let stageID = activeStageID {
            checkSoftBudgetIfNeeded(for: stageID, at: timestamp)
        }
        revision &+= 1
    }

    public func totalSecondsToday(for stageID: UUID, at date: Date? = nil) -> Int {
        let timestamp = date ?? nowProvider()
        let todayKey = DailyRhythmScheduler.cycleKey(for: timestamp, calendar: calendar)
        var total = configuration.dailyStageFocusLedger
            .first(where: { $0.cycleKey == todayKey })?
            .secondsByStageID[stageID] ?? 0
        if !isPaused, activeStageID == stageID, let start = segmentStartedAt, timestamp > start {
            total += liveSecondsOnCycleDay(start: start, end: timestamp, targetCycleKey: todayKey)
        }
        return max(0, total)
    }

    public func todayMinutesByStage(at date: Date? = nil) -> [UUID: Int] {
        let timestamp = date ?? nowProvider()
        let todayKey = DailyRhythmScheduler.cycleKey(for: timestamp, calendar: calendar)
        var secondsMap = configuration.dailyStageFocusLedger
            .first(where: { $0.cycleKey == todayKey })?
            .secondsByStageID ?? [:]
        if !isPaused, let stageID = activeStageID, let start = segmentStartedAt, timestamp > start {
            let live = liveSecondsOnCycleDay(start: start, end: timestamp, targetCycleKey: todayKey)
            if live > 0 {
                secondsMap[stageID, default: 0] += live
            }
        }
        return secondsMap.mapValues { max(0, $0 / 60) }
    }

    public func softBudgetStatus(for stageID: UUID, at date: Date? = nil) -> (elapsedMinutes: Int, budgetMinutes: Int, isExceeded: Bool)? {
        guard let budget = configuration.intentionRulesByStageID[stageID]?.softDailyBudgetMinutes else {
            return nil
        }
        let elapsedSeconds = totalSecondsToday(for: stageID, at: date)
        let elapsedMinutes = elapsedSeconds / 60
        return (elapsedMinutes, budget, elapsedSeconds >= budget * 60)
    }

    // MARK: - Persisted Configuration Mutators

    public func setVisualSpotlight(enabled: Bool, opacity: Double? = nil) {
        configuration.visualSpotlightEnabled = enabled
        if let opacity {
            configuration.visualSpotlightOpacity = opacity
        }
        persistAndNotify()
    }

    public func updateSoundscapeConfig(_ update: (inout AmbientSoundscapeConfigRecord) -> Void) {
        var next = configuration.soundscape
        update(&next)
        configuration.soundscape = AmbientSoundscapeConfigRecord(
            selectedKind: next.selectedKind,
            volume: next.volume,
            autoPlayWithDeepWork: next.autoPlayWithDeepWork,
            fadeInSeconds: next.fadeInSeconds,
            fadeOutSeconds: next.fadeOutSeconds
        )
        persistAndNotify()
    }

    public func setSelectedCurtainTheme(_ theme: CurtainThemeID) {
        configuration.selectedCurtainTheme = theme
        persistAndNotify()
    }

    public func breadcrumb(for stageID: UUID) -> StageBreadcrumbNoteRecord? {
        configuration.breadcrumbsByStageID[stageID]
    }

    public func setBreadcrumb(stageID: UUID, text: String, at date: Date? = nil) {
        let sanitized = StageBreadcrumbNoteRecord.sanitizeNoteText(text)
        if sanitized.isEmpty {
            configuration.breadcrumbsByStageID.removeValue(forKey: stageID)
        } else {
            configuration.breadcrumbsByStageID[stageID] = StageBreadcrumbNoteRecord(
                stageID: stageID,
                noteText: sanitized,
                updatedAt: date ?? nowProvider()
            )
        }
        persistAndNotify()
    }

    public func clearBreadcrumb(stageID: UUID) {
        guard configuration.breadcrumbsByStageID.removeValue(forKey: stageID) != nil else { return }
        persistAndNotify()
    }

    public func intentionRule(for stageID: UUID) -> StageIntentionRuleRecord? {
        configuration.intentionRulesByStageID[stageID]
    }

    public func setIntentionRule(_ rule: StageIntentionRuleRecord) {
        let sanitized = StageIntentionRuleRecord(
            stageID: rule.stageID,
            principles: rule.principles,
            softDailyBudgetMinutes: rule.softDailyBudgetMinutes,
            showOnEntry: rule.showOnEntry
        )
        if sanitized.principles.isEmpty && sanitized.softDailyBudgetMinutes == nil {
            configuration.intentionRulesByStageID.removeValue(forKey: sanitized.stageID)
        } else {
            configuration.intentionRulesByStageID[sanitized.stageID] = sanitized
        }
        persistAndNotify()
    }

    public func clearIntentionRule(stageID: UUID) {
        guard configuration.intentionRulesByStageID.removeValue(forKey: stageID) != nil else { return }
        persistAndNotify()
    }

    public func performSafeRecovery() {
        flushElapsed()
        configuration.visualSpotlightEnabled = false
        persistAndNotify()
    }

    // MARK: - Private Ledger Helpers

    @discardableResult
    private func commitElapsedSegment(upTo endDate: Date) -> Bool {
        guard !isPaused,
              let stageID = activeStageID,
              let start = segmentStartedAt,
              endDate > start else {
            return false
        }
        var cursor = start
        var didMutate = false
        while cursor < endDate {
            let dayStart = calendar.startOfDay(for: cursor)
            let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? endDate
            let sliceEnd = min(endDate, nextDayStart)
            let seconds = Int(sliceEnd.timeIntervalSince(cursor).rounded(.down))
            if seconds > 0 {
                let key = DailyRhythmScheduler.cycleKey(for: cursor, calendar: calendar)
                addSeconds(seconds, for: stageID, cycleKey: key)
                didMutate = true
            }
            if sliceEnd <= cursor { break }
            cursor = sliceEnd
        }
        return didMutate
    }

    private func liveSecondsOnCycleDay(start: Date, end: Date, targetCycleKey: String) -> Int {
        guard end > start else { return 0 }
        var cursor = start
        var total = 0
        while cursor < end {
            let dayStart = calendar.startOfDay(for: cursor)
            let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? end
            let sliceEnd = min(end, nextDayStart)
            let key = DailyRhythmScheduler.cycleKey(for: cursor, calendar: calendar)
            if key == targetCycleKey {
                total += max(0, Int(sliceEnd.timeIntervalSince(cursor).rounded(.down)))
            }
            if sliceEnd <= cursor { break }
            cursor = sliceEnd
        }
        return total
    }

    private func addSeconds(_ seconds: Int, for stageID: UUID, cycleKey: String) {
        guard seconds > 0 else { return }
        if let idx = configuration.dailyStageFocusLedger.firstIndex(where: { $0.cycleKey == cycleKey }) {
            configuration.dailyStageFocusLedger[idx].secondsByStageID[stageID, default: 0] += seconds
        } else {
            configuration.dailyStageFocusLedger.append(
                StageDailyFocusRecord(cycleKey: cycleKey, secondsByStageID: [stageID: seconds])
            )
            configuration.dailyStageFocusLedger.sort { $0.cycleKey < $1.cycleKey }
        }
    }

    @discardableResult
    private func pruneLedger(referenceDate: Date) -> Bool {
        let refDay = calendar.startOfDay(for: referenceDate)
        let cutoffDate = calendar.date(byAdding: .day, value: -(Self.ledgerRetentionDays - 1), to: refDay) ?? refDay
        let cutoffKey = DailyRhythmScheduler.cycleKey(for: cutoffDate, calendar: calendar)
        let beforeCount = configuration.dailyStageFocusLedger.count
        configuration.dailyStageFocusLedger.removeAll { $0.cycleKey < cutoffKey }
        return configuration.dailyStageFocusLedger.count != beforeCount
    }

    private func checkSoftBudgetIfNeeded(for stageID: UUID, at timestamp: Date) {
        guard let budget = configuration.intentionRulesByStageID[stageID]?.softDailyBudgetMinutes else {
            return
        }
        let elapsedSeconds = totalSecondsToday(for: stageID, at: timestamp)
        guard elapsedSeconds >= budget * 60 else { return }
        let todayKey = DailyRhythmScheduler.cycleKey(for: timestamp, calendar: calendar)
        let dedupeKey = "\(todayKey):\(stageID.uuidString)"
        guard firedSoftBudgetKeys.insert(dedupeKey).inserted else { return }
        onSoftBudgetExceeded?(stageID, elapsedSeconds / 60, budget)
    }

    private func persistConfiguration() {
        try? store.saveConfiguration(configuration)
    }

    private func persistAndNotify() {
        persistConfiguration()
        revision &+= 1
        onConfigurationChanged?()
    }
}
