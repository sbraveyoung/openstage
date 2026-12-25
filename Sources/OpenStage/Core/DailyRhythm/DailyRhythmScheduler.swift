import Foundation
import OpenStagePersistence

// MARK: - Validation Errors & Evaluation Models

public enum DailyRhythmValidationError: Error, Sendable, Equatable {
    case emptyName(blockID: UUID)
    case zeroDuration(blockID: UUID)
    case fullDayLockout(blockID: UUID)
    case exceedsMaxDailyOverlayDuration(totalMinutes: Int)
    case invalidWeekdays(blockID: UUID)
    case invalidWindDownMinutes(blockID: UUID)
    case invalidGradualPlan(blockID: UUID)
    case invalidShortcutName(blockID: UUID, name: String)
    case protectedRemoteTarget(identifier: String)
    case duplicateBlock(blockID: UUID, existingName: String)
    case cannotEnableDryRunDuringLock
}

public struct EffectiveBlockWindow: Sendable, Equatable {
    public let block: RhythmBlockRecord
    public let cycleKey: String
    public let preWindDownStart: Date
    public let windDownStart: Date
    public let blockStart: Date
    public let blockEnd: Date

    public init(
        block: RhythmBlockRecord,
        cycleKey: String,
        preWindDownStart: Date,
        windDownStart: Date,
        blockStart: Date,
        blockEnd: Date
    ) {
        self.block = block
        self.cycleKey = cycleKey
        self.preWindDownStart = preWindDownStart
        self.windDownStart = windDownStart
        self.blockStart = blockStart
        self.blockEnd = blockEnd
    }
}

public struct DailyRhythmEvaluation: Sendable, Equatable {
    public let phase: CurfewPhase
    public let activeBlock: RhythmBlockRecord?
    public let window: EffectiveBlockWindow?
    public let cycleKey: String?
    public let phaseEndsAt: Date?
    public let nextTransitionAt: Date?
    public let isInPreDisconnectWarning: Bool

    public init(
        phase: CurfewPhase,
        activeBlock: RhythmBlockRecord? = nil,
        window: EffectiveBlockWindow? = nil,
        cycleKey: String? = nil,
        phaseEndsAt: Date? = nil,
        nextTransitionAt: Date? = nil,
        isInPreDisconnectWarning: Bool = false
    ) {
        self.phase = phase
        self.activeBlock = activeBlock
        self.window = window
        self.cycleKey = cycleKey
        self.phaseEndsAt = phaseEndsAt
        self.nextTransitionAt = nextTransitionAt
        self.isInPreDisconnectWarning = isInPreDisconnectWarning
    }
}

public struct ScheduledCircadianNudge: Sendable, Equatable, Identifiable {
    public var id: String { "\(cycleKey):\(kind.rawValue)" }
    public let kind: CircadianNudgeKind
    public let cycleKey: String
    public let triggerAt: Date

    public init(kind: CircadianNudgeKind, cycleKey: String, triggerAt: Date) {
        self.kind = kind
        self.cycleKey = cycleKey
        self.triggerAt = triggerAt
    }
}

public struct SevenDayTrendDay: Sendable, Equatable, Identifiable {
    public var id: String { cycleKey }
    public let cycleKey: String
    public let completedCompliant: Bool
    public let emergencyPassesUsed: Int
    public let phoneParked: Bool
    public let phoneFreeInBed: Bool?
    public let sleepOnsetEase: Int?
    public let morningEnergy: Int?

    public init(
        cycleKey: String,
        completedCompliant: Bool,
        emergencyPassesUsed: Int,
        phoneParked: Bool,
        phoneFreeInBed: Bool?,
        sleepOnsetEase: Int?,
        morningEnergy: Int?
    ) {
        self.cycleKey = cycleKey
        self.completedCompliant = completedCompliant
        self.emergencyPassesUsed = emergencyPassesUsed
        self.phoneParked = phoneParked
        self.phoneFreeInBed = phoneFreeInBed
        self.sleepOnsetEase = sleepOnsetEase
        self.morningEnergy = morningEnergy
    }
}

public struct SevenDayRhythmTrend: Sendable, Equatable {
    public let days: [SevenDayTrendDay]
    public let compliantDays: Int
    public let totalEmergencyPasses: Int
    public let phoneFreeBedStreak: Int
    public let averageSleepOnsetEase: Double?
    public let averageMorningEnergy: Double?
    public let todayExerciseSets: Int
    public let sevenDayExerciseSets: Int
    public let todayExerciseSummary: String

    public init(
        days: [SevenDayTrendDay],
        compliantDays: Int,
        totalEmergencyPasses: Int,
        phoneFreeBedStreak: Int,
        averageSleepOnsetEase: Double?,
        averageMorningEnergy: Double?,
        todayExerciseSets: Int = 0,
        sevenDayExerciseSets: Int = 0,
        todayExerciseSummary: String = ""
    ) {
        self.days = days
        self.compliantDays = compliantDays
        self.totalEmergencyPasses = totalEmergencyPasses
        self.phoneFreeBedStreak = phoneFreeBedStreak
        self.averageSleepOnsetEase = averageSleepOnsetEase
        self.averageMorningEnergy = averageMorningEnergy
        self.todayExerciseSets = todayExerciseSets
        self.sevenDayExerciseSets = sevenDayExerciseSets
        self.todayExerciseSummary = todayExerciseSummary
    }
}

// MARK: - Pure Deterministic Scheduler

public struct DailyRhythmScheduler: Sendable {
    public static let maxDailyOverlayMinutes = 840 // 14 hours
    public static let commitmentLockLeadSeconds: TimeInterval = 30 * 60

    public init() {}

    // MARK: Validation

    public func validateConfiguration(
        _ config: DailyRhythmConfigurationRecord,
        protectedIdentifiers: Set<String> = []
    ) -> [DailyRhythmValidationError] {
        var errors: [DailyRhythmValidationError] = []
        let normalizedProtected = Set(protectedIdentifiers.map { $0.lowercased() })

        for target in config.remoteTargets {
            if normalizedProtected.contains(target.identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                errors.append(.protectedRemoteTarget(identifier: target.identifier))
            }
        }

        for block in config.blocks {
            if block.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append(.emptyName(blockID: block.id))
            }
            if block.effectiveStartMinutes == block.effectiveEndMinutes {
                errors.append(.zeroDuration(blockID: block.id))
            }
            let duration = Self.spanDurationMinutes(start: block.effectiveStartMinutes, end: block.effectiveEndMinutes)
            if duration >= 1435 {
                errors.append(.fullDayLockout(blockID: block.id))
            }
            if block.activeWeekdays.isEmpty || block.activeWeekdays.contains(where: { $0 < 1 || $0 > 7 }) {
                errors.append(.invalidWeekdays(blockID: block.id))
            }
            if block.windDownMinutes < 0 || block.windDownMinutes > 60 {
                errors.append(.invalidWindDownMinutes(blockID: block.id))
            }
            if let plan = block.gradualPlan, plan.enabled {
                if plan.stepMinutes < 5 || plan.stepMinutes > 60 || plan.advanceThreshold < 1 {
                    errors.append(.invalidGradualPlan(blockID: block.id))
                }
            }
            for rawShortcut in [block.onWindDownStartShortcutName, block.onStartShortcutName, block.onEndShortcutName] {
                guard let raw = rawShortcut?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    continue
                }
                if raw.hasPrefix("-") || raw.contains("\0") {
                    errors.append(.invalidShortcutName(blockID: block.id, name: raw))
                }
            }
        }

        // Reject duplicate built-in templates and identical name + effective window + overlapping weekdays.
        var seenTemplateKeys: [String: RhythmBlockRecord] = [:]
        var seenSignatures: [RhythmBlockRecord] = []
        for block in config.blocks {
            if let tKey = block.templateKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !tKey.isEmpty {
                if let existing = seenTemplateKeys[tKey] {
                    errors.append(.duplicateBlock(blockID: block.id, existingName: existing.name))
                    continue
                }
                seenTemplateKeys[tKey] = block
            }
            let normalizedName = block.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let duplicate = seenSignatures.first(where: { other in
                other.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedName
                    && other.effectiveStartMinutes == block.effectiveStartMinutes
                    && other.effectiveEndMinutes == block.effectiveEndMinutes
                    && !other.activeWeekdays.isDisjoint(with: block.activeWeekdays)
            }) {
                errors.append(.duplicateBlock(blockID: block.id, existingName: duplicate.name))
            } else {
                seenSignatures.append(block)
            }
        }

        // Check rolling 24h union of enabled full-screen desk-away overlay blocks per weekday.
        let maxOverlayMinutes = maxRollingDailyOverlayMinutes(
            blocks: config.blocks.filter { $0.enabled && $0.showFullScreenOverlay && $0.enforcementLevel != .gentleReminder }
        )
        if maxOverlayMinutes > Self.maxDailyOverlayMinutes {
            errors.append(.exceedsMaxDailyOverlayDuration(totalMinutes: maxOverlayMinutes))
        }

        return errors
    }

    public func maxRollingDailyOverlayMinutes(blocks: [RhythmBlockRecord]) -> Int {
        guard !blocks.isEmpty else { return 0 }
        // Project all enabled blocks onto a wraparound 7-day timeline (10,080 minutes)
        // so cross-weekday midnight spillover is counted accurately in any rolling 24h window.
        let weekMinutes = 7 * 1440
        var occupied = [Int](repeating: 0, count: weekMinutes)
        for block in blocks {
            let start = max(0, min(1439, block.effectiveStartMinutes))
            let end = max(0, min(1439, block.effectiveEndMinutes))
            let duration = Self.spanDurationMinutes(start: start, end: end)
            guard duration > 0 else { continue }
            for weekday in block.activeWeekdays where (1...7).contains(weekday) {
                let dayOffset = (weekday - 1) * 1440
                for minuteOffset in 0..<duration {
                    occupied[(dayOffset + start + minuteOffset) % weekMinutes] = 1
                }
            }
        }
        var windowSum = 0
        for idx in 0..<1440 {
            windowSum += occupied[idx]
        }
        var worst = windowSum
        for startIdx in 1..<weekMinutes {
            windowSum -= occupied[startIdx - 1]
            windowSum += occupied[(startIdx + 1439) % weekMinutes]
            if windowSum > worst { worst = windowSum }
        }
        return worst
    }

    // MARK: Gradual Phase-Advance

    /// Advances a gradual sleep plan toward `targetStartMinutes` in circular evening-to-night coordinates
    /// (pivot at 12:00 noon so 23:00 [1380] precedes 02:00 [1560]).
    public func advanceGradualPlanIfEligible(
        _ plan: GradualBedtimePlanRecord,
        completedCycleKey: String,
        wasCompliant: Bool
    ) -> GradualBedtimePlanRecord {
        var updated = plan
        guard updated.enabled, !updated.paused else { return updated }
        guard updated.lastAdvancedCycleKey != completedCycleKey else { return updated }
        updated.lastAdvancedCycleKey = completedCycleKey

        let step = max(5, min(60, updated.stepMinutes))
        let threshold = max(1, updated.advanceThreshold)

        switch updated.advanceMode {
        case .calendarDays:
            updated.calendarDayProgress += 1
            guard updated.calendarDayProgress >= threshold else { return updated }
            updated.calendarDayProgress = 0
        case .compliantNights:
            if wasCompliant {
                updated.compliantStreak += 1
            } else {
                updated.compliantStreak = 0
                return updated
            }
            guard updated.compliantStreak >= threshold else { return updated }
            updated.compliantStreak = 0
        }

        let unfoldedCurrent = Self.unfoldEveningMinutes(updated.currentEffectiveStartMinutes)
        let unfoldedTarget = Self.unfoldEveningMinutes(updated.targetStartMinutes)
        guard unfoldedCurrent > unfoldedTarget else {
            updated.currentEffectiveStartMinutes = updated.targetStartMinutes
            if updated.endTimeStrategy == .shiftWithStart {
                updated.currentEffectiveEndMinutes = max(updated.targetEndMinutes, min(updated.currentEffectiveEndMinutes, updated.targetEndMinutes))
            }
            return updated
        }

        let newUnfolded = max(unfoldedTarget, unfoldedCurrent - step)
        let actualShift = unfoldedCurrent - newUnfolded
        updated.currentEffectiveStartMinutes = newUnfolded % 1440

        if updated.endTimeStrategy == .shiftWithStart {
            let shiftedEnd = updated.currentEffectiveEndMinutes - actualShift
            updated.currentEffectiveEndMinutes = max(updated.targetEndMinutes, shiftedEnd)
        }

        // Enforce 14h cap on resulting span.
        let duration = Self.spanDurationMinutes(
            start: updated.currentEffectiveStartMinutes,
            end: updated.currentEffectiveEndMinutes
        )
        if duration > Self.maxDailyOverlayMinutes {
            updated.currentEffectiveEndMinutes = (updated.currentEffectiveStartMinutes + Self.maxDailyOverlayMinutes) % 1440
        }

        return updated
    }

    public func previewGradualSchedule(
        for plan: GradualBedtimePlanRecord,
        days: Int = 28
    ) -> [(dayOffset: Int, startMinutes: Int, endMinutes: Int)] {
        guard days > 0 else { return [] }
        var sim = plan
        var results: [(dayOffset: Int, startMinutes: Int, endMinutes: Int)] = []
        for day in 1...days {
            results.append((day, sim.currentEffectiveStartMinutes, sim.currentEffectiveEndMinutes))
            sim = advanceGradualPlanIfEligible(sim, completedCycleKey: "preview-\(day)", wasCompliant: true)
        }
        return results
    }

    // MARK: Effective Window & Phase Evaluation

    public func effectiveSchedule(
        for block: RhythmBlockRecord,
        on cycleDate: Date,
        calendar: Calendar = .current,
        noNewBigTaskLeadMinutes: Int = 45
    ) -> EffectiveBlockWindow? {
        let dayStart = calendar.startOfDay(for: cycleDate)
        let weekday = calendar.component(.weekday, from: dayStart)
        guard block.activeWeekdays.contains(weekday) else { return nil }

        let startMin = block.effectiveStartMinutes
        let endMin = block.effectiveEndMinutes
        guard startMin != endMin else { return nil }

        guard let blockStart = calendar.date(byAdding: .minute, value: startMin, to: dayStart) else {
            return nil
        }
        let endDayOffset = endMin > startMin ? 0 : 1
        guard let endBase = calendar.date(byAdding: .day, value: endDayOffset, to: dayStart),
              let blockEnd = calendar.date(byAdding: .minute, value: endMin, to: endBase) else {
            return nil
        }

        let windDownLead = max(0, min(60, block.windDownMinutes))
        let windDownStart = calendar.date(byAdding: .minute, value: -windDownLead, to: blockStart) ?? blockStart
        let cueLead = block.category == .sleep ? max(0, noNewBigTaskLeadMinutes) : 0
        let preWindDownStart = calendar.date(byAdding: .minute, value: -cueLead, to: windDownStart) ?? windDownStart

        let cycleKey = Self.cycleKey(for: dayStart, calendar: calendar)
        return EffectiveBlockWindow(
            block: block,
            cycleKey: cycleKey,
            preWindDownStart: preWindDownStart,
            windDownStart: windDownStart,
            blockStart: blockStart,
            blockEnd: blockEnd
        )
    }

    public func evaluatePhase(
        config: DailyRhythmConfigurationRecord,
        runtime: DailyRhythmRuntimeStateRecord,
        at now: Date,
        calendar: Calendar = .current
    ) -> DailyRhythmEvaluation {
        guard config.masterEnabled else {
            return DailyRhythmEvaluation(phase: .idle)
        }

        let enabledBlocks = config.blocks.filter(\.enabled)
        guard !enabledBlocks.isEmpty else {
            return DailyRhythmEvaluation(phase: .idle)
        }

        // Gather candidate windows anchored to yesterday, today, and tomorrow to handle midnight-crossing cleanly.
        let todayStart = calendar.startOfDay(for: now)
        let candidateDates = [-1, 0, 1].compactMap { calendar.date(byAdding: .day, value: $0, to: todayStart) }
        let cueLead = config.circadianNudges.noNewBigTaskEnabled ? config.circadianNudges.noNewBigTaskLeadMinutes : 0

        var windows: [EffectiveBlockWindow] = []
        var snoozeBoundaries: [Date] = []
        for date in candidateDates {
            for block in enabledBlocks {
                if let snoozeUntil = runtime.snoozedUntilByBlockID[block.id], now < snoozeUntil {
                    snoozeBoundaries.append(snoozeUntil)
                    continue
                }
                if let win = effectiveSchedule(
                    for: block,
                    on: date,
                    calendar: calendar,
                    noNewBigTaskLeadMinutes: cueLead
                ) {
                    if runtime.dismissedCycleKeysByBlockID[block.id] == win.cycleKey {
                        continue
                    }
                    windows.append(win)
                }
            }
        }

        // Priority: active > windDown > preWindDownCue (sleep blocks break ties first).
        let activeCandidates = windows
            .filter { now >= $0.blockStart && now < $0.blockEnd }
            .sorted { lhs, rhs in
                if lhs.block.category == .sleep && rhs.block.category != .sleep { return true }
                if rhs.block.category == .sleep && lhs.block.category != .sleep { return false }
                return lhs.blockStart > rhs.blockStart
            }
        if let active = activeCandidates.first {
            if let passEnd = runtime.activePassEndsAt,
               runtime.activeBlockID == active.block.id,
               runtime.cycleKey == active.cycleKey,
               now < passEnd {
                return DailyRhythmEvaluation(
                    phase: .temporaryPass,
                    activeBlock: active.block,
                    window: active,
                    cycleKey: active.cycleKey,
                    phaseEndsAt: min(passEnd, active.blockEnd),
                    nextTransitionAt: min(passEnd, active.blockEnd),
                    isInPreDisconnectWarning: false
                )
            }
            return DailyRhythmEvaluation(
                phase: .active,
                activeBlock: active.block,
                window: active,
                cycleKey: active.cycleKey,
                phaseEndsAt: active.blockEnd,
                nextTransitionAt: active.blockEnd,
                isInPreDisconnectWarning: false
            )
        }

        let windDownCandidates = windows
            .filter { $0.block.windDownMinutes > 0 && now >= $0.windDownStart && now < $0.blockStart }
            .sorted { $0.blockStart < $1.blockStart }
        if let wd = windDownCandidates.first {
            let warningLeadSeconds = TimeInterval(max(0, wd.block.preDisconnectWarningMinutes) * 60)
            let warningStart = wd.blockStart.addingTimeInterval(-warningLeadSeconds)
            let inWarning = wd.block.disconnectRemoteEntrypoints && now >= warningStart
            let nextBoundary = (!inWarning && wd.block.disconnectRemoteEntrypoints && warningStart > now)
                ? warningStart
                : wd.blockStart
            return DailyRhythmEvaluation(
                phase: .windDown,
                activeBlock: wd.block,
                window: wd,
                cycleKey: wd.cycleKey,
                phaseEndsAt: wd.blockStart,
                nextTransitionAt: nextBoundary,
                isInPreDisconnectWarning: inWarning
            )
        }

        if config.circadianNudges.noNewBigTaskEnabled {
            let cueCandidates = windows
                .filter { $0.block.category == .sleep && now >= $0.preWindDownStart && now < $0.windDownStart }
                .sorted { $0.windDownStart < $1.windDownStart }
            if let cue = cueCandidates.first {
                return DailyRhythmEvaluation(
                    phase: .preWindDownCue,
                    activeBlock: cue.block,
                    window: cue,
                    cycleKey: cue.cycleKey,
                    phaseEndsAt: cue.windDownStart,
                    nextTransitionAt: cue.windDownStart,
                    isInPreDisconnectWarning: false
                )
            }
        }

        let upcomingBoundaries = (windows.flatMap { win -> [Date] in
            var dates: [Date] = [win.blockStart]
            if win.block.windDownMinutes > 0 { dates.append(win.windDownStart) }
            if win.block.category == .sleep && cueLead > 0 { dates.append(win.preWindDownStart) }
            return dates
        } + snoozeBoundaries).filter { $0 > now }.sorted()

        return DailyRhythmEvaluation(
            phase: .idle,
            activeBlock: nil,
            window: nil,
            cycleKey: nil,
            phaseEndsAt: nil,
            nextTransitionAt: upcomingBoundaries.first,
            isInPreDisconnectWarning: false
        )
    }

    public func isInCommitmentLock(
        block: RhythmBlockRecord,
        config: DailyRhythmConfigurationRecord,
        at now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard config.masterEnabled, !config.dryRunModeEnabled else { return false }
        return isInCommitmentLock(block: block, at: now, calendar: calendar)
    }

    public func isInCommitmentLock(
        block: RhythmBlockRecord,
        at now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard block.enabled, block.enforcementLevel == .strictCurfew else { return false }
        let todayStart = calendar.startOfDay(for: now)
        let candidateDates = [-1, 0, 1].compactMap { calendar.date(byAdding: .day, value: $0, to: todayStart) }
        for date in candidateDates {
            guard let window = effectiveSchedule(for: block, on: date, calendar: calendar) else { continue }
            let lockStart = window.blockStart.addingTimeInterval(-Self.commitmentLockLeadSeconds)
            if now >= lockStart && now < window.blockEnd {
                return true
            }
        }
        return false
    }

    // MARK: Dynamic Circadian Nudges

    public func computeCircadianNudges(
        for sleepWindow: EffectiveBlockWindow,
        settings: CircadianNudgeConfigRecord,
        lastMorningUnlockAt: Date?,
        calendar: Calendar = .current
    ) -> [ScheduledCircadianNudge] {
        var result: [ScheduledCircadianNudge] = []

        if settings.morningSunlightEnabled, let unlock = lastMorningUnlockAt {
            let trigger = calendar.date(byAdding: .minute, value: 15, to: unlock) ?? unlock
            result.append(ScheduledCircadianNudge(kind: .morningSunlight, cycleKey: sleepWindow.cycleKey, triggerAt: trigger))
        }
        if settings.caffeineCutoffEnabled {
            let trigger = calendar.date(byAdding: .minute, value: -settings.caffeineLeadMinutes, to: sleepWindow.blockStart)
                ?? sleepWindow.blockStart
            result.append(ScheduledCircadianNudge(kind: .caffeineCutoff, cycleKey: sleepWindow.cycleKey, triggerAt: trigger))
        }
        if settings.warmBathEnabled {
            let trigger = calendar.date(byAdding: .minute, value: -settings.warmBathLeadMinutes, to: sleepWindow.blockStart)
                ?? sleepWindow.blockStart
            result.append(ScheduledCircadianNudge(kind: .warmBath, cycleKey: sleepWindow.cycleKey, triggerAt: trigger))
        }
        if settings.noNewBigTaskEnabled {
            let trigger = calendar.date(byAdding: .minute, value: -settings.noNewBigTaskLeadMinutes, to: sleepWindow.windDownStart)
                ?? sleepWindow.windDownStart
            result.append(ScheduledCircadianNudge(kind: .noNewBigTask, cycleKey: sleepWindow.cycleKey, triggerAt: trigger))
        }

        return result.sorted { $0.triggerAt < $1.triggerAt }
    }

    // MARK: 7-Day Trend & Phone-Free Bed Streak

    public func computeSevenDayTrend(
        journal: DailyRhythmJournalRecord,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> SevenDayRhythmTrend {
        let refDay = calendar.startOfDay(for: referenceDate)
        var days: [SevenDayTrendDay] = []
        var compliantCount = 0
        var totalPasses = 0
        var onsetValues: [Int] = []
        var energyValues: [Int] = []

        for offset in stride(from: -6, through: 0, by: 1) {
            let dayDate = calendar.date(byAdding: .day, value: offset, to: refDay) ?? refDay
            let key = Self.cycleKey(for: dayDate, calendar: calendar)
            let dayCompliance = journal.complianceHistory.filter { $0.cycleKey == key }
            let dayCheckIn = journal.morningCheckIns.last { $0.cycleKey == key }

            let compliant = !dayCompliance.isEmpty && dayCompliance.allSatisfy(\.completedWithoutExcessOverride)
            let passes = dayCompliance.reduce(0) { $0 + $1.emergencyPassesUsed }
            let phoneParked = dayCompliance.contains(where: \.phoneParked)
            let phoneFree = dayCheckIn?.phoneFreeInBed ?? dayCompliance.compactMap(\.phoneFreeInBed).last

            if compliant { compliantCount += 1 }
            totalPasses += passes
            if let onset = dayCheckIn?.sleepOnsetEase { onsetValues.append(onset) }
            if let energy = dayCheckIn?.morningEnergy { energyValues.append(energy) }

            days.append(
                SevenDayTrendDay(
                    cycleKey: key,
                    completedCompliant: compliant,
                    emergencyPassesUsed: passes,
                    phoneParked: phoneParked,
                    phoneFreeInBed: phoneFree,
                    sleepOnsetEase: dayCheckIn?.sleepOnsetEase,
                    morningEnergy: dayCheckIn?.morningEnergy
                )
            )
        }

        // Compute contiguous phone-free bed streak walking backwards from today.
        var streak = 0
        for day in days.reversed() {
            if day.phoneFreeInBed == true {
                streak += 1
            } else if day.phoneFreeInBed == false {
                break
            } else if streak > 0 {
                break
            }
        }

        let avgOnset = onsetValues.isEmpty ? nil : Double(onsetValues.reduce(0, +)) / Double(onsetValues.count)
        let avgEnergy = energyValues.isEmpty ? nil : Double(energyValues.reduce(0, +)) / Double(energyValues.count)

        let dayKeys = Set(days.map(\.cycleKey))
        let todayKey = Self.cycleKey(for: refDay, calendar: calendar)
        let sevenDayLogs = journal.exerciseSnackLogs.filter { dayKeys.contains($0.cycleKey) }
        let todayLogs = sevenDayLogs.filter { $0.cycleKey == todayKey }
        var totalsByName: [String: (count: Int, unit: String)] = [:]
        var orderedNames: [String] = []
        for entry in todayLogs {
            if let existing = totalsByName[entry.snackName] {
                totalsByName[entry.snackName] = (existing.count + entry.repCount, existing.unit)
            } else {
                orderedNames.append(entry.snackName)
                totalsByName[entry.snackName] = (entry.repCount, entry.unit)
            }
        }
        let todaySummary = orderedNames.compactMap { name -> String? in
            guard let val = totalsByName[name] else { return nil }
            let unitSuffix = val.unit == "sec" ? "s" : "×"
            return "\(name) \(val.count)\(unitSuffix)"
        }.joined(separator: " · ")

        return SevenDayRhythmTrend(
            days: days,
            compliantDays: compliantCount,
            totalEmergencyPasses: totalPasses,
            phoneFreeBedStreak: streak,
            averageSleepOnsetEase: avgOnset,
            averageMorningEnergy: avgEnergy,
            todayExerciseSets: todayLogs.count,
            sevenDayExerciseSets: sevenDayLogs.count,
            todayExerciseSummary: todaySummary
        )
    }

    // MARK: Formatting & Date Helpers

    public static func spanDurationMinutes(start: Int, end: Int) -> Int {
        if start == end { return 0 }
        if end > start { return end - start }
        return (1440 - start) + end
    }

    public static func unfoldEveningMinutes(_ minutes: Int) -> Int {
        let clamped = ((minutes % 1440) + 1440) % 1440
        return clamped < 720 ? clamped + 1440 : clamped
    }

    public static func cycleKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1
        )
    }

    public static func nextCycleKey(after date: Date, calendar: Calendar = .current) -> String {
        let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
        return cycleKey(for: next, calendar: calendar)
    }

    public static func formatMinutes(_ minutes: Int) -> String {
        let normalized = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }

    /// Returns the earliest enabled block whose scheduled start time is strictly after `now`.
    public func nextUpcomingBlock(
        config: DailyRhythmConfigurationRecord,
        at now: Date,
        calendar: Calendar = .current
    ) -> (block: RhythmBlockRecord, start: Date)? {
        guard config.masterEnabled else { return nil }
        let enabledBlocks = config.blocks.filter(\.enabled)
        guard !enabledBlocks.isEmpty else { return nil }
        let todayStart = calendar.startOfDay(for: now)
        var best: (block: RhythmBlockRecord, start: Date)?
        for dayOffset in 0...7 {
            guard let date = calendar.date(byAdding: .day, value: dayOffset, to: todayStart) else {
                continue
            }
            for block in enabledBlocks {
                guard let win = effectiveSchedule(for: block, on: date, calendar: calendar),
                      win.blockStart > now else {
                    continue
                }
                if let currentBest = best {
                    if win.blockStart < currentBest.start {
                        best = (block, win.blockStart)
                    }
                } else {
                    best = (block, win.blockStart)
                }
            }
        }
        return best
    }
}
