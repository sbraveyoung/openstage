import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import os

/// Event-driven per-Stage daily focus duration tracker and persisted Focus Intelligence manager.
/// Accumulates active Stage seconds without polling timers, pauses on OS screen lock/sleep,
/// honors `isCurrentlyLocked` across wake events, schedules a single one-shot deadline task for
/// the active Stage's soft daily time budget, and prunes ledger entries older than 30 days.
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
    private let softBudgetDelayOverrideSeconds: TimeInterval?
    @ObservationIgnored
    private var segmentStartedAt: Date?
    @ObservationIgnored
    private var isScreenLocked: Bool = false
    @ObservationIgnored
    private var firedSoftBudgetKeys: Set<String> = []
    @ObservationIgnored
    private let budgetTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    /// Fired at most once per Stage per cycle-day when accumulated minutes reach or exceed `softDailyBudgetMinutes`.
    @ObservationIgnored
    public var onSoftBudgetExceeded: (@MainActor (_ stageID: UUID, _ elapsedMinutes: Int, _ budgetMinutes: Int) -> Void)?
    @ObservationIgnored
    public var onConfigurationChanged: (@MainActor () -> Void)?

    public init(
        store: any FocusIntelligenceStoring,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current,
        softBudgetDelayOverrideSeconds: TimeInterval? = nil
    ) {
        self.store = store
        self.nowProvider = now
        self.calendar = calendar
        self.softBudgetDelayOverrideSeconds = softBudgetDelayOverrideSeconds

        let loaded = store.loadConfiguration()
        self.configuration = loaded.value
        self.lastLoadWarning = loaded.warning
    }

    deinit {
        let task = budgetTaskLock.withLock { current -> Task<Void, Never>? in
            let prev = current
            current = nil
            return prev
        }
        task?.cancel()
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
        rescheduleSoftBudgetDeadline(at: timestamp)
        revision &+= 1
        if mutated || pruned {
            onConfigurationChanged?()
        }
    }

    public func handleSystemLifecycleEvent(
        _ event: SleepWakeLifecycleEvent,
        isCurrentlyLocked: Bool = false,
        at date: Date? = nil
    ) {
        let timestamp = date ?? nowProvider()
        switch event {
        case .screenLocked:
            isScreenLocked = true
            pauseAccumulation(at: timestamp)

        case .willSleep, .screensDidSleep:
            if isCurrentlyLocked {
                isScreenLocked = true
            }
            pauseAccumulation(at: timestamp)

        case .screenUnlocked:
            isScreenLocked = false
            resumeAccumulation(at: timestamp)

        case .didWake, .screensDidWake:
            if isCurrentlyLocked || isScreenLocked {
                isScreenLocked = true
                return
            }
            resumeAccumulation(at: timestamp)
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
        rescheduleSoftBudgetDeadline(at: timestamp)
        revision &+= 1
    }

    public func shutdown() {
        cancelSoftBudgetDeadline()
        flushElapsed()
        cancelSoftBudgetDeadline()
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

    public func resolvedCurtainTheme(unlockedThemes: [CurtainThemeID]) -> CurtainThemeID {
        let configured = configuration.selectedCurtainTheme
        return unlockedThemes.contains(configured) ? configured : .nocturnalAmber
    }

    @discardableResult
    public func setSelectedCurtainTheme(
        _ theme: CurtainThemeID,
        unlockedThemes: [CurtainThemeID]? = nil
    ) -> Bool {
        if let unlockedThemes, !unlockedThemes.contains(theme) {
            return false
        }
        configuration.selectedCurtainTheme = theme
        persistAndNotify()
        return true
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
        rescheduleSoftBudgetDeadline(at: nowProvider())
    }

    public func clearIntentionRule(stageID: UUID) {
        guard configuration.intentionRulesByStageID.removeValue(forKey: stageID) != nil else { return }
        persistAndNotify()
        rescheduleSoftBudgetDeadline(at: nowProvider())
    }

    public func performSafeRecovery() {
        cancelSoftBudgetDeadline()
        flushElapsed()
        cancelSoftBudgetDeadline()
        configuration.visualSpotlightEnabled = false
        persistAndNotify()
    }

    /// Synchronously validates, persists, and replaces the full Focus Intelligence configuration
    /// (used by SettingsBackup import/rollback and reset-to-defaults).
    public func applyConfiguration(_ rawConfig: FocusIntelligenceConfigurationRecord) throws {
        let sanitized = FocusIntelligenceConfigurationRecord(
            schemaVersion: rawConfig.schemaVersion,
            visualSpotlightEnabled: rawConfig.visualSpotlightEnabled,
            visualSpotlightOpacity: rawConfig.visualSpotlightOpacity,
            soundscape: AmbientSoundscapeConfigRecord(
                selectedKind: rawConfig.soundscape.selectedKind,
                volume: rawConfig.soundscape.volume,
                autoPlayWithDeepWork: rawConfig.soundscape.autoPlayWithDeepWork,
                fadeInSeconds: rawConfig.soundscape.fadeInSeconds,
                fadeOutSeconds: rawConfig.soundscape.fadeOutSeconds
            ),
            selectedCurtainTheme: rawConfig.selectedCurtainTheme,
            breadcrumbsByStageID: rawConfig.breadcrumbsByStageID,
            intentionRulesByStageID: rawConfig.intentionRulesByStageID,
            dailyStageFocusLedger: rawConfig.dailyStageFocusLedger
        )
        try store.saveConfiguration(sanitized)
        cancelSoftBudgetDeadline()
        firedSoftBudgetKeys.removeAll()
        configuration = sanitized
        let now = nowProvider()
        if !isPaused, activeStageID != nil {
            segmentStartedAt = now
        }
        rescheduleSoftBudgetDeadline(at: now)
        revision &+= 1
        onConfigurationChanged?()
    }

    // MARK: - Private Ledger & One-Shot Budget Deadline Helpers

    private func pauseAccumulation(at timestamp: Date) {
        cancelSoftBudgetDeadline()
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
    }

    private func resumeAccumulation(at timestamp: Date) {
        guard isPaused else { return }
        isPaused = false
        segmentStartedAt = (activeStageID != nil) ? timestamp : nil
        rescheduleSoftBudgetDeadline(at: timestamp)
        revision &+= 1
    }

    private func cancelSoftBudgetDeadline() {
        let prev = budgetTaskLock.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        prev?.cancel()
    }

    private func rescheduleSoftBudgetDeadline(at referenceDate: Date) {
        cancelSoftBudgetDeadline()
        guard !isPaused,
              let stageID = activeStageID,
              let budgetMinutes = configuration.intentionRulesByStageID[stageID]?.softDailyBudgetMinutes else {
            return
        }
        let todayKey = DailyRhythmScheduler.cycleKey(for: referenceDate, calendar: calendar)
        let dedupeKey = "\(todayKey):\(stageID.uuidString)"
        guard !firedSoftBudgetKeys.contains(dedupeKey) else { return }

        let targetSeconds = budgetMinutes * 60
        let elapsedSeconds = totalSecondsToday(for: stageID, at: referenceDate)
        let remainingSeconds = targetSeconds - elapsedSeconds
        if remainingSeconds <= 0 {
            checkSoftBudgetIfNeeded(for: stageID, at: referenceDate)
            return
        }

        let delay = softBudgetDelayOverrideSeconds ?? TimeInterval(remainingSeconds)
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, delay)))
            guard let self, !Task.isCancelled, !self.isPaused, self.activeStageID == stageID else { return }
            self.budgetTaskLock.withLock { $0 = nil }
            self.flushElapsed()
        }
        let previous = budgetTaskLock.withLock { current -> Task<Void, Never>? in
            let old = current
            current = task
            return old
        }
        previous?.cancel()
    }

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
