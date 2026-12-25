import Foundation

// MARK: - Daily Rhythm Enums (Zero Upper-Layer Dependencies)

public enum RhythmBlockCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case sleep
    case exercise
    case meal
    case custom

    public var id: String { rawValue }
}

public enum RhythmEnforcementLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case gentleReminder
    case focusedBreak
    case strictCurfew

    public var id: String { rawValue }
}

public enum DesktopInterceptionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case reminderCard
    case lockWorkStagesOnly
    case fullScreenOverlay

    public var id: String { rawValue }
}

public enum GradualAdvanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case calendarDays
    case compliantNights

    public var id: String { rawValue }
}

public enum GradualEndTimeStrategy: String, Codable, Sendable, CaseIterable, Identifiable {
    case fixedWakeAnchor
    case shiftWithStart

    public var id: String { rawValue }
}

public enum RemoteEntrypointKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case interactiveApp
    case userService

    public var id: String { rawValue }
}

public enum CurfewPhase: String, Codable, Sendable, Equatable {
    case idle
    case preWindDownCue
    case windDown
    case active
    case temporaryPass
    case ended
}

public enum EmergencyPassKind: String, Codable, Sendable, Equatable {
    case temporaryPass
    case quitOverride
}

public enum CircadianNudgeKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case morningSunlight
    case caffeineCutoff
    case warmBath
    case noNewBigTask

    public var id: String { rawValue }
}

// MARK: - Configuration DTOs (`daily-rhythm-config.json`)

public struct GradualBedtimePlanRecord: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var paused: Bool
    public var initialStartMinutes: Int
    public var targetStartMinutes: Int
    public var stepMinutes: Int
    public var advanceMode: GradualAdvanceMode
    public var advanceThreshold: Int
    public var endTimeStrategy: GradualEndTimeStrategy
    public var targetEndMinutes: Int
    public var currentEffectiveStartMinutes: Int
    public var currentEffectiveEndMinutes: Int
    public var lastAdvancedCycleKey: String?
    public var compliantStreak: Int
    public var calendarDayProgress: Int

    public init(
        enabled: Bool = true,
        paused: Bool = false,
        initialStartMinutes: Int = 120,
        targetStartMinutes: Int = 1380,
        stepMinutes: Int = 15,
        advanceMode: GradualAdvanceMode = .calendarDays,
        advanceThreshold: Int = 4,
        endTimeStrategy: GradualEndTimeStrategy = .fixedWakeAnchor,
        targetEndMinutes: Int = 420,
        currentEffectiveStartMinutes: Int = 120,
        currentEffectiveEndMinutes: Int = 480,
        lastAdvancedCycleKey: String? = nil,
        compliantStreak: Int = 0,
        calendarDayProgress: Int = 0
    ) {
        self.enabled = enabled
        self.paused = paused
        self.initialStartMinutes = initialStartMinutes
        self.targetStartMinutes = targetStartMinutes
        self.stepMinutes = stepMinutes
        self.advanceMode = advanceMode
        self.advanceThreshold = advanceThreshold
        self.endTimeStrategy = endTimeStrategy
        self.targetEndMinutes = targetEndMinutes
        self.currentEffectiveStartMinutes = currentEffectiveStartMinutes
        self.currentEffectiveEndMinutes = currentEffectiveEndMinutes
        self.lastAdvancedCycleKey = lastAdvancedCycleKey
        self.compliantStreak = compliantStreak
        self.calendarDayProgress = calendarDayProgress
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        self.initialStartMinutes = try c.decodeIfPresent(Int.self, forKey: .initialStartMinutes) ?? 120
        self.targetStartMinutes = try c.decodeIfPresent(Int.self, forKey: .targetStartMinutes) ?? 1380
        self.stepMinutes = try c.decodeIfPresent(Int.self, forKey: .stepMinutes) ?? 15
        self.advanceMode = try c.decodeIfPresent(GradualAdvanceMode.self, forKey: .advanceMode) ?? .calendarDays
        self.advanceThreshold = try c.decodeIfPresent(Int.self, forKey: .advanceThreshold) ?? 4
        self.endTimeStrategy = try c.decodeIfPresent(GradualEndTimeStrategy.self, forKey: .endTimeStrategy) ?? .fixedWakeAnchor
        self.targetEndMinutes = try c.decodeIfPresent(Int.self, forKey: .targetEndMinutes) ?? 420
        self.currentEffectiveStartMinutes = try c.decodeIfPresent(Int.self, forKey: .currentEffectiveStartMinutes) ?? 120
        self.currentEffectiveEndMinutes = try c.decodeIfPresent(Int.self, forKey: .currentEffectiveEndMinutes) ?? 480
        self.lastAdvancedCycleKey = try c.decodeIfPresent(String.self, forKey: .lastAdvancedCycleKey)
        self.compliantStreak = try c.decodeIfPresent(Int.self, forKey: .compliantStreak) ?? 0
        self.calendarDayProgress = try c.decodeIfPresent(Int.self, forKey: .calendarDayProgress) ?? 0
    }

    public static func defaultSleepPlan() -> GradualBedtimePlanRecord {
        GradualBedtimePlanRecord(
            enabled: true,
            paused: false,
            initialStartMinutes: 120,   // 02:00
            targetStartMinutes: 1380,   // 23:00
            stepMinutes: 15,
            advanceMode: .calendarDays,
            advanceThreshold: 4,
            endTimeStrategy: .shiftWithStart,
            targetEndMinutes: 420,      // 07:00
            currentEffectiveStartMinutes: 120,
            currentEffectiveEndMinutes: 480, // 08:00
            lastAdvancedCycleKey: nil,
            compliantStreak: 0
        )
    }
}

public struct RemoteEntrypointTargetRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: RemoteEntrypointKind
    public var identifier: String
    public var displayName: String
    public var autoRestoreOnEnd: Bool

    public init(
        id: UUID = UUID(),
        kind: RemoteEntrypointKind,
        identifier: String,
        displayName: String,
        autoRestoreOnEnd: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.identifier = identifier
        self.displayName = displayName
        self.autoRestoreOnEnd = autoRestoreOnEnd
    }
}

public struct RhythmBlockRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var category: RhythmBlockCategory
    public var templateKey: String?
    public var customSymbolName: String?
    public var enabled: Bool
    public var startMinutes: Int
    public var endMinutes: Int
    public var activeWeekdays: Set<Int>
    public var windDownMinutes: Int
    public var enforcementLevel: RhythmEnforcementLevel
    public var allowEarlyDismiss: Bool
    public var earlyDismissWaitSeconds: Int
    public var allowSnooze: Bool
    public var snoozeDurationMinutes: Int
    public var lockWorkStages: Bool
    public var lockedStageIDs: [UUID]
    public var fallbackRestStageID: UUID?
    public var showFullScreenOverlay: Bool
    public var disconnectRemoteEntrypoints: Bool
    public var remoteTargetIDs: [UUID]
    public var preDisconnectWarningMinutes: Int
    public var maxEmergencyPassesPerBlock: Int
    public var emergencyPassDurationMinutes: Int
    public var onWindDownStartShortcutName: String?
    public var onStartShortcutName: String?
    public var onEndShortcutName: String?
    public var gradualPlan: GradualBedtimePlanRecord?

    public var desktopInterceptionMode: DesktopInterceptionMode {
        get {
            if showFullScreenOverlay { return .fullScreenOverlay }
            if lockWorkStages { return .lockWorkStagesOnly }
            return .reminderCard
        }
        set {
            switch newValue {
            case .reminderCard:
                lockWorkStages = false
                showFullScreenOverlay = false
            case .lockWorkStagesOnly:
                lockWorkStages = true
                showFullScreenOverlay = false
            case .fullScreenOverlay:
                lockWorkStages = true
                showFullScreenOverlay = true
            }
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        category: RhythmBlockCategory,
        templateKey: String? = nil,
        customSymbolName: String? = nil,
        enabled: Bool = true,
        startMinutes: Int,
        endMinutes: Int,
        activeWeekdays: Set<Int> = Set(1...7),
        windDownMinutes: Int = 5,
        enforcementLevel: RhythmEnforcementLevel? = nil,
        allowEarlyDismiss: Bool? = nil,
        earlyDismissWaitSeconds: Int? = nil,
        allowSnooze: Bool? = nil,
        snoozeDurationMinutes: Int = 5,
        lockWorkStages: Bool? = nil,
        lockedStageIDs: [UUID] = [],
        fallbackRestStageID: UUID? = nil,
        showFullScreenOverlay: Bool? = nil,
        disconnectRemoteEntrypoints: Bool = false,
        remoteTargetIDs: [UUID] = [],
        preDisconnectWarningMinutes: Int = 5,
        maxEmergencyPassesPerBlock: Int = 1,
        emergencyPassDurationMinutes: Int = 15,
        onWindDownStartShortcutName: String? = nil,
        onStartShortcutName: String? = nil,
        onEndShortcutName: String? = nil,
        gradualPlan: GradualBedtimePlanRecord? = nil
    ) {
        let resolvedLevel: RhythmEnforcementLevel = enforcementLevel ?? {
            switch category {
            case .sleep: return .strictCurfew
            case .exercise: return .focusedBreak
            case .meal, .custom: return .gentleReminder
            }
        }()
        self.id = id
        self.name = name
        self.category = category
        self.templateKey = templateKey
        self.customSymbolName = customSymbolName
        self.enabled = enabled
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.activeWeekdays = activeWeekdays
        self.windDownMinutes = windDownMinutes
        self.enforcementLevel = resolvedLevel
        self.allowEarlyDismiss = allowEarlyDismiss ?? (resolvedLevel != .strictCurfew)
        let defaultWait: Int = {
            switch resolvedLevel {
            case .strictCurfew: return 60
            case .focusedBreak: return 10
            case .gentleReminder: return 0
            }
        }()
        self.earlyDismissWaitSeconds = min(max(0, earlyDismissWaitSeconds ?? defaultWait), 60)
        self.allowSnooze = allowSnooze ?? (resolvedLevel != .strictCurfew)
        self.snoozeDurationMinutes = min(max(1, snoozeDurationMinutes), 30)
        self.lockWorkStages = lockWorkStages ?? (resolvedLevel != .gentleReminder)
        self.lockedStageIDs = lockedStageIDs
        self.fallbackRestStageID = fallbackRestStageID
        self.showFullScreenOverlay = showFullScreenOverlay ?? (resolvedLevel != .gentleReminder)
        self.disconnectRemoteEntrypoints = disconnectRemoteEntrypoints
        self.remoteTargetIDs = remoteTargetIDs
        self.preDisconnectWarningMinutes = preDisconnectWarningMinutes
        self.maxEmergencyPassesPerBlock = maxEmergencyPassesPerBlock
        self.emergencyPassDurationMinutes = emergencyPassDurationMinutes
        self.onWindDownStartShortcutName = onWindDownStartShortcutName
        self.onStartShortcutName = onStartShortcutName
        self.onEndShortcutName = onEndShortcutName
        self.gradualPlan = gradualPlan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let category = try c.decodeIfPresent(RhythmBlockCategory.self, forKey: .category) ?? .custom
        let defaultLevel: RhythmEnforcementLevel = {
            switch category {
            case .sleep: return .strictCurfew
            case .exercise: return .focusedBreak
            case .meal, .custom: return .gentleReminder
            }
        }()
        let level = try c.decodeIfPresent(RhythmEnforcementLevel.self, forKey: .enforcementLevel) ?? defaultLevel
        let defaultWait: Int = {
            switch level {
            case .strictCurfew: return 60
            case .focusedBreak: return 10
            case .gentleReminder: return 0
            }
        }()
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.category = category
        self.templateKey = try c.decodeIfPresent(String.self, forKey: .templateKey)
        self.customSymbolName = try c.decodeIfPresent(String.self, forKey: .customSymbolName)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.startMinutes = try c.decode(Int.self, forKey: .startMinutes)
        self.endMinutes = try c.decode(Int.self, forKey: .endMinutes)
        self.activeWeekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .activeWeekdays) ?? Set(1...7)
        self.windDownMinutes = try c.decodeIfPresent(Int.self, forKey: .windDownMinutes) ?? 5
        self.enforcementLevel = level
        self.allowEarlyDismiss = try c.decodeIfPresent(Bool.self, forKey: .allowEarlyDismiss) ?? (level != .strictCurfew)
        self.earlyDismissWaitSeconds = min(max(0, try c.decodeIfPresent(Int.self, forKey: .earlyDismissWaitSeconds) ?? defaultWait), 60)
        self.allowSnooze = try c.decodeIfPresent(Bool.self, forKey: .allowSnooze) ?? (level != .strictCurfew)
        self.snoozeDurationMinutes = min(max(1, try c.decodeIfPresent(Int.self, forKey: .snoozeDurationMinutes) ?? 5), 30)
        self.lockWorkStages = try c.decodeIfPresent(Bool.self, forKey: .lockWorkStages) ?? (level != .gentleReminder)
        self.lockedStageIDs = try c.decodeIfPresent([UUID].self, forKey: .lockedStageIDs) ?? []
        self.fallbackRestStageID = try c.decodeIfPresent(UUID.self, forKey: .fallbackRestStageID)
        self.showFullScreenOverlay = try c.decodeIfPresent(Bool.self, forKey: .showFullScreenOverlay) ?? (level != .gentleReminder)
        self.disconnectRemoteEntrypoints = try c.decodeIfPresent(Bool.self, forKey: .disconnectRemoteEntrypoints) ?? false
        self.remoteTargetIDs = try c.decodeIfPresent([UUID].self, forKey: .remoteTargetIDs) ?? []
        self.preDisconnectWarningMinutes = try c.decodeIfPresent(Int.self, forKey: .preDisconnectWarningMinutes) ?? 5
        self.maxEmergencyPassesPerBlock = try c.decodeIfPresent(Int.self, forKey: .maxEmergencyPassesPerBlock) ?? 1
        self.emergencyPassDurationMinutes = try c.decodeIfPresent(Int.self, forKey: .emergencyPassDurationMinutes) ?? 15
        self.onWindDownStartShortcutName = try c.decodeIfPresent(String.self, forKey: .onWindDownStartShortcutName)
        self.onStartShortcutName = try c.decodeIfPresent(String.self, forKey: .onStartShortcutName)
        self.onEndShortcutName = try c.decodeIfPresent(String.self, forKey: .onEndShortcutName)
        self.gradualPlan = try c.decodeIfPresent(GradualBedtimePlanRecord.self, forKey: .gradualPlan)
    }

    public var effectiveStartMinutes: Int {
        guard let plan = gradualPlan, plan.enabled else { return startMinutes }
        return plan.currentEffectiveStartMinutes
    }

    public var effectiveEndMinutes: Int {
        guard let plan = gradualPlan, plan.enabled else { return endMinutes }
        return plan.currentEffectiveEndMinutes
    }

    public static func sleepTemplate(
        id: UUID = UUID(),
        name: String = "Sleep",
        lockedStageIDs: [UUID] = []
    ) -> RhythmBlockRecord {
        RhythmBlockRecord(
            id: id,
            name: name,
            category: .sleep,
            templateKey: "sleep",
            enabled: true,
            startMinutes: 120,  // 02:00
            endMinutes: 480,    // 08:00
            activeWeekdays: Set(1...7),
            windDownMinutes: 25,
            enforcementLevel: .strictCurfew,
            allowEarlyDismiss: false,
            earlyDismissWaitSeconds: 60,
            allowSnooze: false,
            lockWorkStages: true,
            lockedStageIDs: lockedStageIDs,
            fallbackRestStageID: nil,
            showFullScreenOverlay: true,
            disconnectRemoteEntrypoints: true,
            remoteTargetIDs: [],
            preDisconnectWarningMinutes: 5,
            maxEmergencyPassesPerBlock: 1,
            emergencyPassDurationMinutes: 15,
            gradualPlan: .defaultSleepPlan()
        )
    }

    public static func lunchTemplate(
        id: UUID = UUID(),
        name: String = "Lunch",
        lockedStageIDs: [UUID] = []
    ) -> RhythmBlockRecord {
        RhythmBlockRecord(
            id: id,
            name: name,
            category: .meal,
            templateKey: "lunch",
            enabled: true,
            startMinutes: 720,  // 12:00
            endMinutes: 780,    // 13:00
            activeWeekdays: Set(1...7),
            windDownMinutes: 5,
            enforcementLevel: .gentleReminder,
            allowEarlyDismiss: true,
            earlyDismissWaitSeconds: 0,
            allowSnooze: true,
            snoozeDurationMinutes: 5,
            lockWorkStages: false,
            lockedStageIDs: lockedStageIDs,
            showFullScreenOverlay: false,
            disconnectRemoteEntrypoints: false
        )
    }

    public static func afternoonExerciseTemplate(
        id: UUID = UUID(),
        name: String = "Afternoon Exercise",
        lockedStageIDs: [UUID] = []
    ) -> RhythmBlockRecord {
        RhythmBlockRecord(
            id: id,
            name: name,
            category: .exercise,
            templateKey: "exercise",
            enabled: true,
            startMinutes: 990,  // 16:30
            endMinutes: 1050,   // 17:30
            activeWeekdays: Set(1...7),
            windDownMinutes: 5,
            enforcementLevel: .focusedBreak,
            allowEarlyDismiss: true,
            earlyDismissWaitSeconds: 10,
            allowSnooze: true,
            snoozeDurationMinutes: 5,
            lockWorkStages: true,
            lockedStageIDs: lockedStageIDs,
            showFullScreenOverlay: true,
            disconnectRemoteEntrypoints: false // Keeps phone remote control online during exercise
        )
    }

    public static func dinnerTemplate(
        id: UUID = UUID(),
        name: String = "Dinner",
        lockedStageIDs: [UUID] = []
    ) -> RhythmBlockRecord {
        RhythmBlockRecord(
            id: id,
            name: name,
            category: .meal,
            templateKey: "dinner",
            enabled: true,
            startMinutes: 1110, // 18:30
            endMinutes: 1170,   // 19:30
            activeWeekdays: Set(1...7),
            windDownMinutes: 5,
            enforcementLevel: .gentleReminder,
            allowEarlyDismiss: true,
            earlyDismissWaitSeconds: 0,
            allowSnooze: true,
            snoozeDurationMinutes: 5,
            lockWorkStages: false,
            lockedStageIDs: lockedStageIDs,
            showFullScreenOverlay: false,
            disconnectRemoteEntrypoints: false
        )
    }

    public static func hydrationTemplate(
        name: String = "Hydration",
        startMinutes: Int = 600,
        durationMinutes: Int = 3
    ) -> RhythmBlockRecord {
        customBlockTemplate(
            name: name,
            startMinutes: startMinutes,
            durationMinutes: durationMinutes,
            enforcementLevel: .gentleReminder,
            symbolName: "drop.fill"
        )
    }

    public static func bioBreakTemplate(
        name: String = "Stand & Bio Break",
        startMinutes: Int = 660,
        durationMinutes: Int = 5
    ) -> RhythmBlockRecord {
        customBlockTemplate(
            name: name,
            startMinutes: startMinutes,
            durationMinutes: durationMinutes,
            enforcementLevel: .gentleReminder,
            symbolName: "figure.stand"
        )
    }

    public static func eyeRestTemplate(
        name: String = "Eye Rest",
        startMinutes: Int = 900,
        durationMinutes: Int = 1
    ) -> RhythmBlockRecord {
        customBlockTemplate(
            name: name,
            startMinutes: startMinutes,
            durationMinutes: durationMinutes,
            enforcementLevel: .focusedBreak,
            symbolName: "eye.fill"
        )
    }

    public static func leisureTemplate(
        name: String = "Recharge Break",
        startMinutes: Int = 1230,
        durationMinutes: Int = 30
    ) -> RhythmBlockRecord {
        customBlockTemplate(
            name: name,
            startMinutes: startMinutes,
            durationMinutes: durationMinutes,
            enforcementLevel: .focusedBreak,
            symbolName: "gamecontroller.fill"
        )
    }

    public static func customBlockTemplate(
        id: UUID = UUID(),
        name: String = "Custom Break",
        startMinutes: Int = 630,
        durationMinutes: Int = 10,
        enforcementLevel: RhythmEnforcementLevel = .gentleReminder,
        symbolName: String? = "clock.fill",
        lockedStageIDs: [UUID] = []
    ) -> RhythmBlockRecord {
        let clampedDuration = min(max(1, durationMinutes), 720)
        let normStart = ((startMinutes % 1440) + 1440) % 1440
        let normEnd = (normStart + clampedDuration) % 1440
        let useOverlay = (enforcementLevel != .gentleReminder)
        return RhythmBlockRecord(
            id: id,
            name: name,
            category: .custom,
            templateKey: nil,
            customSymbolName: symbolName,
            enabled: true,
            startMinutes: normStart,
            endMinutes: normEnd,
            activeWeekdays: Set(1...7),
            windDownMinutes: clampedDuration >= 10 ? 2 : 0,
            enforcementLevel: enforcementLevel,
            allowEarlyDismiss: enforcementLevel != .strictCurfew,
            earlyDismissWaitSeconds: enforcementLevel == .focusedBreak ? 10 : (enforcementLevel == .strictCurfew ? 60 : 0),
            allowSnooze: enforcementLevel != .strictCurfew,
            snoozeDurationMinutes: 5,
            lockWorkStages: useOverlay,
            lockedStageIDs: lockedStageIDs,
            showFullScreenOverlay: useOverlay,
            disconnectRemoteEntrypoints: false
        )
    }
}

public struct CircadianDisplayConfigRecord: Codable, Sendable, Equatable {
    public var ddcDimmingEnabled: Bool
    public var targetBrightnessPercent: Int
    public var warmOverlayEnabled: Bool
    public var warmOverlayMaxOpacity: Double

    public init(
        ddcDimmingEnabled: Bool = true,
        targetBrightnessPercent: Int = 15,
        warmOverlayEnabled: Bool = true,
        warmOverlayMaxOpacity: Double = 0.28
    ) {
        self.ddcDimmingEnabled = ddcDimmingEnabled
        self.targetBrightnessPercent = min(max(5, targetBrightnessPercent), 50)
        self.warmOverlayEnabled = warmOverlayEnabled
        self.warmOverlayMaxOpacity = min(max(0.05, warmOverlayMaxOpacity), 0.55)
    }
}

public struct SleepAudioConfigRecord: Codable, Sendable, Equatable {
    public var pacerSoundEnabled: Bool
    public var pacerVolume: Double
    public var localAudioFilePath: String?

    public init(
        pacerSoundEnabled: Bool = true,
        pacerVolume: Double = 0.35,
        localAudioFilePath: String? = nil
    ) {
        self.pacerSoundEnabled = pacerSoundEnabled
        self.pacerVolume = min(max(0.0, pacerVolume), 1.0)
        self.localAudioFilePath = localAudioFilePath
    }
}

public struct CircadianNudgeConfigRecord: Codable, Sendable, Equatable {
    public var morningSunlightEnabled: Bool
    public var caffeineCutoffEnabled: Bool
    public var caffeineLeadMinutes: Int
    public var warmBathEnabled: Bool
    public var warmBathLeadMinutes: Int
    public var noNewBigTaskEnabled: Bool
    public var noNewBigTaskLeadMinutes: Int

    public init(
        morningSunlightEnabled: Bool = true,
        caffeineCutoffEnabled: Bool = true,
        caffeineLeadMinutes: Int = 540,
        warmBathEnabled: Bool = true,
        warmBathLeadMinutes: Int = 90,
        noNewBigTaskEnabled: Bool = true,
        noNewBigTaskLeadMinutes: Int = 45
    ) {
        self.morningSunlightEnabled = morningSunlightEnabled
        self.caffeineCutoffEnabled = caffeineCutoffEnabled
        self.caffeineLeadMinutes = min(max(360, caffeineLeadMinutes), 720)
        self.warmBathEnabled = warmBathEnabled
        self.warmBathLeadMinutes = min(max(45, warmBathLeadMinutes), 180)
        self.noNewBigTaskEnabled = noNewBigTaskEnabled
        self.noNewBigTaskLeadMinutes = min(max(15, noNewBigTaskLeadMinutes), 120)
    }
}

public struct BedsidePhoneChecklistRecord: Codable, Sendable, Equatable {
    public var iCloudFocusShared: Bool
    public var sleepFocusGrayscaleConfigured: Bool
    public var screenTimeLimitsConfigured: Bool
    public var chargerOutsideBedReach: Bool
    public var morningAutoReverseConfigured: Bool

    public init(
        iCloudFocusShared: Bool = false,
        sleepFocusGrayscaleConfigured: Bool = false,
        screenTimeLimitsConfigured: Bool = false,
        chargerOutsideBedReach: Bool = false,
        morningAutoReverseConfigured: Bool = false
    ) {
        self.iCloudFocusShared = iCloudFocusShared
        self.sleepFocusGrayscaleConfigured = sleepFocusGrayscaleConfigured
        self.screenTimeLimitsConfigured = screenTimeLimitsConfigured
        self.chargerOutsideBedReach = chargerOutsideBedReach
        self.morningAutoReverseConfigured = morningAutoReverseConfigured
    }

    public var completedCount: Int {
        [
            iCloudFocusShared,
            sleepFocusGrayscaleConfigured,
            screenTimeLimitsConfigured,
            chargerOutsideBedReach,
            morningAutoReverseConfigured
        ].filter { $0 }.count
    }

    public var isComplete: Bool {
        completedCount == 5
    }
}

public enum PendingEditTarget: Codable, Sendable, Equatable {
    case masterSwitchDisabled
    case blockUpdate(RhythmBlockRecord)
    case blockDelete(UUID)
}

public struct PendingNextDayRuleEditRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var target: PendingEditTarget
    public var effectiveCycleKey: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        target: PendingEditTarget,
        effectiveCycleKey: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.target = target
        self.effectiveCycleKey = effectiveCycleKey
        self.createdAt = createdAt
    }
}

public struct ExerciseSnackRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var builtinKey: String?
    public var name: String
    public var repCount: Int
    public var unit: String
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        builtinKey: String? = nil,
        name: String,
        repCount: Int,
        unit: String = "reps",
        enabled: Bool = true
    ) {
        self.id = id
        self.builtinKey = builtinKey
        self.name = name
        self.repCount = max(1, repCount)
        self.unit = unit
        self.enabled = enabled
    }

    public static func defaults() -> [ExerciseSnackRecord] {
        [
            ExerciseSnackRecord(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                builtinKey: "pushups",
                name: "Push-ups",
                repCount: 15,
                unit: "reps"
            ),
            ExerciseSnackRecord(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
                builtinKey: "squats",
                name: "Squats",
                repCount: 20,
                unit: "reps"
            ),
            ExerciseSnackRecord(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
                builtinKey: "wall_sit",
                name: "Wall Sit",
                repCount: 45,
                unit: "sec"
            ),
            ExerciseSnackRecord(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000104")!,
                builtinKey: "chin_tucks",
                name: "Chin Tucks",
                repCount: 10,
                unit: "reps"
            ),
            ExerciseSnackRecord(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000105")!,
                builtinKey: "scapular_squeezes",
                name: "Scapular Squeezes",
                repCount: 15,
                unit: "reps"
            )
        ]
    }
}

public struct EyeCare202020ConfigRecord: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var intervalMinutes: Int
    public var breakSeconds: Int

    public init(enabled: Bool = false, intervalMinutes: Int = 20, breakSeconds: Int = 20) {
        self.enabled = enabled
        self.intervalMinutes = min(max(10, intervalMinutes), 90)
        self.breakSeconds = min(max(10, breakSeconds), 60)
    }
}

public struct DeepWorkShieldConfigRecord: Codable, Sendable, Equatable {
    public var defaultDurationMinutes: Int
    public var shieldedStageIDs: [UUID]
    public var offerBreakOnComplete: Bool

    public init(
        defaultDurationMinutes: Int = 45,
        shieldedStageIDs: [UUID] = [],
        offerBreakOnComplete: Bool = true
    ) {
        self.defaultDurationMinutes = min(max(15, defaultDurationMinutes), 180)
        self.shieldedStageIDs = shieldedStageIDs
        self.offerBreakOnComplete = offerBreakOnComplete
    }
}

public struct DeepWorkSessionRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var startedAt: Date
    public var endsAt: Date
    public var shieldedStageIDs: [UUID]
    public var focusLabel: String

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        endsAt: Date,
        shieldedStageIDs: [UUID],
        focusLabel: String = ""
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.shieldedStageIDs = shieldedStageIDs
        self.focusLabel = focusLabel
    }
}

public struct ExerciseSnackLogRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var snackID: UUID
    public var snackName: String
    public var repCount: Int
    public var unit: String
    public var completedAt: Date

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        snackID: UUID,
        snackName: String,
        repCount: Int,
        unit: String,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.snackID = snackID
        self.snackName = snackName
        self.repCount = repCount
        self.unit = unit
        self.completedAt = completedAt
    }
}

public enum SleepSettleAutoAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case displaySleep
    case lockScreen

    public var id: String { rawValue }
}

public struct CurtainLockPolicyRecord: Codable, Sendable, Equatable {
    public var keepAwakeDuringBreak: Bool
    public var autoActionOnSleepSettle: SleepSettleAutoAction
    public var settleDelayMinutes: Int
    public var reCoverOnUnlock: Bool

    public init(
        keepAwakeDuringBreak: Bool = true,
        autoActionOnSleepSettle: SleepSettleAutoAction = .none,
        settleDelayMinutes: Int = 3,
        reCoverOnUnlock: Bool = true
    ) {
        self.keepAwakeDuringBreak = keepAwakeDuringBreak
        self.autoActionOnSleepSettle = autoActionOnSleepSettle
        self.settleDelayMinutes = min(max(1, settleDelayMinutes), 15)
        self.reCoverOnUnlock = reCoverOnUnlock
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.keepAwakeDuringBreak = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeDuringBreak) ?? true
        self.autoActionOnSleepSettle = try c.decodeIfPresent(SleepSettleAutoAction.self, forKey: .autoActionOnSleepSettle) ?? .none
        let rawMinutes = try c.decodeIfPresent(Int.self, forKey: .settleDelayMinutes) ?? 3
        self.settleDelayMinutes = min(max(1, rawMinutes), 15)
        self.reCoverOnUnlock = try c.decodeIfPresent(Bool.self, forKey: .reCoverOnUnlock) ?? true
    }
}

public struct PhoneStatusBridgeConfigRecord: Codable, Sendable, Equatable {
    public static let defaultPort: UInt16 = 18421
    public static let minPort: UInt16 = 1024
    public static let maxPort: UInt16 = 65500
    public static let defaultServiceName: String = "rhythm"

    public var enabled: Bool
    public var preferredPort: UInt16
    public var registerWithDevgate: Bool
    public var serviceName: String

    public init(
        enabled: Bool = false,
        preferredPort: UInt16 = Self.defaultPort,
        registerWithDevgate: Bool = true,
        serviceName: String = Self.defaultServiceName
    ) {
        self.enabled = enabled
        self.preferredPort = min(max(Self.minPort, preferredPort), Self.maxPort)
        self.registerWithDevgate = registerWithDevgate
        self.serviceName = Self.sanitizeServiceName(serviceName)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawPort = try c.decodeIfPresent(UInt16.self, forKey: .preferredPort) ?? Self.defaultPort
        self.preferredPort = min(max(Self.minPort, rawPort), Self.maxPort)
        self.registerWithDevgate = try c.decodeIfPresent(Bool.self, forKey: .registerWithDevgate) ?? true
        let rawName = try c.decodeIfPresent(String.self, forKey: .serviceName) ?? Self.defaultServiceName
        self.serviceName = Self.sanitizeServiceName(rawName)
    }

    public static func isValidServiceName(_ candidate: String) -> Bool {
        let lowered = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (1...24).contains(lowered.count), let first = lowered.first else { return false }
        let firstIsAlphaNum = (first >= "a" && first <= "z") || (first >= "0" && first <= "9")
        guard firstIsAlphaNum else { return false }
        return lowered.allSatisfy { ch in
            (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "_"
        }
    }

    public static func sanitizeServiceName(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isValidServiceName(lowered) ? lowered : defaultServiceName
    }
}

/// Strictly read-only, privacy-safe status snapshot projected for the private mobile companion.
public struct PhoneStatusSnapshot: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var phase: CurfewPhase
    public var phaseLabelZH: String
    public var phaseLabelEN: String
    public var blockName: String?
    public var isDryRun: Bool
    public var isDeepWorkActive: Bool
    public var endsAtISO8601: String?
    public var remainingSeconds: Int?
    public var nextBlockName: String?
    public var nextBlockStartISO8601: String?
    public var todayExerciseSets: Int
    public var updatedAtISO8601: String

    public init(
        schemaVersion: Int = 1,
        phase: CurfewPhase = .idle,
        phaseLabelZH: String = "空闲",
        phaseLabelEN: String = "Idle",
        blockName: String? = nil,
        isDryRun: Bool = false,
        isDeepWorkActive: Bool = false,
        endsAtISO8601: String? = nil,
        remainingSeconds: Int? = nil,
        nextBlockName: String? = nil,
        nextBlockStartISO8601: String? = nil,
        todayExerciseSets: Int = 0,
        updatedAtISO8601: String = ""
    ) {
        self.schemaVersion = schemaVersion
        self.phase = phase
        self.phaseLabelZH = phaseLabelZH
        self.phaseLabelEN = phaseLabelEN
        self.blockName = blockName
        self.isDryRun = isDryRun
        self.isDeepWorkActive = isDeepWorkActive
        self.endsAtISO8601 = endsAtISO8601
        self.remainingSeconds = remainingSeconds
        self.nextBlockName = nextBlockName
        self.nextBlockStartISO8601 = nextBlockStartISO8601
        self.todayExerciseSets = max(0, todayExerciseSets)
        self.updatedAtISO8601 = updatedAtISO8601
    }

    public static let idle = PhoneStatusSnapshot()
}

public struct DailyRhythmConfigurationRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var masterEnabled: Bool
    public var dryRunModeEnabled: Bool
    public var dryRunStartedAt: Date?
    public var blocks: [RhythmBlockRecord]
    public var remoteTargets: [RemoteEntrypointTargetRecord]
    public var circadianDisplay: CircadianDisplayConfigRecord
    public var audioGuide: SleepAudioConfigRecord
    public var circadianNudges: CircadianNudgeConfigRecord
    public var bedsidePhoneChecklist: BedsidePhoneChecklistRecord
    public var exerciseSnacks: [ExerciseSnackRecord]
    public var eyeCare202020: EyeCare202020ConfigRecord
    public var deepWorkDefaults: DeepWorkShieldConfigRecord
    public var curtainLockPolicy: CurtainLockPolicyRecord
    public var phoneStatusBridge: PhoneStatusBridgeConfigRecord
    public var pendingEdits: [PendingNextDayRuleEditRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        masterEnabled: Bool = false,
        dryRunModeEnabled: Bool = true,
        dryRunStartedAt: Date? = nil,
        blocks: [RhythmBlockRecord] = [],
        remoteTargets: [RemoteEntrypointTargetRecord] = [],
        circadianDisplay: CircadianDisplayConfigRecord = CircadianDisplayConfigRecord(),
        audioGuide: SleepAudioConfigRecord = SleepAudioConfigRecord(),
        circadianNudges: CircadianNudgeConfigRecord = CircadianNudgeConfigRecord(),
        bedsidePhoneChecklist: BedsidePhoneChecklistRecord = BedsidePhoneChecklistRecord(),
        exerciseSnacks: [ExerciseSnackRecord] = ExerciseSnackRecord.defaults(),
        eyeCare202020: EyeCare202020ConfigRecord = EyeCare202020ConfigRecord(),
        deepWorkDefaults: DeepWorkShieldConfigRecord = DeepWorkShieldConfigRecord(),
        curtainLockPolicy: CurtainLockPolicyRecord = CurtainLockPolicyRecord(),
        phoneStatusBridge: PhoneStatusBridgeConfigRecord = PhoneStatusBridgeConfigRecord(),
        pendingEdits: [PendingNextDayRuleEditRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.masterEnabled = masterEnabled
        self.dryRunModeEnabled = dryRunModeEnabled
        self.dryRunStartedAt = dryRunStartedAt
        self.blocks = blocks
        self.remoteTargets = remoteTargets
        self.circadianDisplay = circadianDisplay
        self.audioGuide = audioGuide
        self.circadianNudges = circadianNudges
        self.bedsidePhoneChecklist = bedsidePhoneChecklist
        self.exerciseSnacks = exerciseSnacks
        self.eyeCare202020 = eyeCare202020
        self.deepWorkDefaults = deepWorkDefaults
        self.curtainLockPolicy = curtainLockPolicy
        self.phoneStatusBridge = phoneStatusBridge
        self.pendingEdits = pendingEdits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.masterEnabled = try c.decodeIfPresent(Bool.self, forKey: .masterEnabled) ?? false
        self.dryRunModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .dryRunModeEnabled) ?? true
        self.dryRunStartedAt = try c.decodeIfPresent(Date.self, forKey: .dryRunStartedAt)
        self.blocks = try c.decodeIfPresent([RhythmBlockRecord].self, forKey: .blocks) ?? []
        self.remoteTargets = try c.decodeIfPresent([RemoteEntrypointTargetRecord].self, forKey: .remoteTargets) ?? []
        self.circadianDisplay = try c.decodeIfPresent(CircadianDisplayConfigRecord.self, forKey: .circadianDisplay) ?? CircadianDisplayConfigRecord()
        self.audioGuide = try c.decodeIfPresent(SleepAudioConfigRecord.self, forKey: .audioGuide) ?? SleepAudioConfigRecord()
        self.circadianNudges = try c.decodeIfPresent(CircadianNudgeConfigRecord.self, forKey: .circadianNudges) ?? CircadianNudgeConfigRecord()
        self.bedsidePhoneChecklist = try c.decodeIfPresent(BedsidePhoneChecklistRecord.self, forKey: .bedsidePhoneChecklist) ?? BedsidePhoneChecklistRecord()
        self.exerciseSnacks = try c.decodeIfPresent([ExerciseSnackRecord].self, forKey: .exerciseSnacks) ?? ExerciseSnackRecord.defaults()
        self.eyeCare202020 = try c.decodeIfPresent(EyeCare202020ConfigRecord.self, forKey: .eyeCare202020) ?? EyeCare202020ConfigRecord()
        self.deepWorkDefaults = try c.decodeIfPresent(DeepWorkShieldConfigRecord.self, forKey: .deepWorkDefaults) ?? DeepWorkShieldConfigRecord()
        self.curtainLockPolicy = try c.decodeIfPresent(CurtainLockPolicyRecord.self, forKey: .curtainLockPolicy) ?? CurtainLockPolicyRecord()
        self.phoneStatusBridge = try c.decodeIfPresent(PhoneStatusBridgeConfigRecord.self, forKey: .phoneStatusBridge) ?? PhoneStatusBridgeConfigRecord()
        self.pendingEdits = try c.decodeIfPresent([PendingNextDayRuleEditRecord].self, forKey: .pendingEdits) ?? []
    }

    public static let `default` = DailyRhythmConfigurationRecord()
}

// MARK: - Runtime State DTOs (`daily-rhythm-runtime.json`)

public struct DisplayBrightnessRestoreEntry: Codable, Sendable, Equatable {
    public var displayKey: String
    public var originalBrightness: Int
    public var maxBrightness: Int
    public var capturedAt: Date

    public init(
        displayKey: String,
        originalBrightness: Int,
        maxBrightness: Int,
        capturedAt: Date = Date()
    ) {
        self.displayKey = displayKey
        self.originalBrightness = originalBrightness
        self.maxBrightness = max(1, maxBrightness)
        self.capturedAt = capturedAt
    }
}

public struct ShortcutExecutionRecord: Codable, Sendable, Equatable {
    public var hookKey: String
    public var shortcutName: String
    public var succeeded: Bool
    public var message: String
    public var executedAt: Date

    public init(
        hookKey: String,
        shortcutName: String,
        succeeded: Bool,
        message: String,
        executedAt: Date = Date()
    ) {
        self.hookKey = hookKey
        self.shortcutName = shortcutName
        self.succeeded = succeeded
        self.message = message
        self.executedAt = executedAt
    }
}

public struct DailyRhythmRuntimeStateRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var activeBlockID: UUID?
    public var cycleKey: String?
    public var phase: CurfewPhase
    public var phaseEndsAt: Date?
    public var preDisconnectWarningShownForCycle: Bool
    public var passesUsedInCycle: Int
    public var activePassEndsAt: Date?
    public var closedAppIdentifiers: [String]
    public var pausedServiceIdentifiers: [String]
    public var savedDisplayBrightnessEntries: [DisplayBrightnessRestoreEntry]
    public var deliveredNudgeKeys: Set<String>
    public var lastShortcutStatuses: [String: ShortcutExecutionRecord]
    public var lastMorningUnlockAt: Date?
    public var lastReconciledAt: Date
    public var snoozedUntilByBlockID: [UUID: Date]
    public var dismissedCycleKeysByBlockID: [UUID: String]
    public var activeDeepWorkSession: DeepWorkSessionRecord?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        activeBlockID: UUID? = nil,
        cycleKey: String? = nil,
        phase: CurfewPhase = .idle,
        phaseEndsAt: Date? = nil,
        preDisconnectWarningShownForCycle: Bool = false,
        passesUsedInCycle: Int = 0,
        activePassEndsAt: Date? = nil,
        closedAppIdentifiers: [String] = [],
        pausedServiceIdentifiers: [String] = [],
        savedDisplayBrightnessEntries: [DisplayBrightnessRestoreEntry] = [],
        deliveredNudgeKeys: Set<String> = [],
        lastShortcutStatuses: [String: ShortcutExecutionRecord] = [:],
        lastMorningUnlockAt: Date? = nil,
        lastReconciledAt: Date = Date(timeIntervalSince1970: 0),
        snoozedUntilByBlockID: [UUID: Date] = [:],
        dismissedCycleKeysByBlockID: [UUID: String] = [:],
        activeDeepWorkSession: DeepWorkSessionRecord? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.activeBlockID = activeBlockID
        self.cycleKey = cycleKey
        self.phase = phase
        self.phaseEndsAt = phaseEndsAt
        self.preDisconnectWarningShownForCycle = preDisconnectWarningShownForCycle
        self.passesUsedInCycle = passesUsedInCycle
        self.activePassEndsAt = activePassEndsAt
        self.closedAppIdentifiers = closedAppIdentifiers
        self.pausedServiceIdentifiers = pausedServiceIdentifiers
        self.savedDisplayBrightnessEntries = savedDisplayBrightnessEntries
        self.deliveredNudgeKeys = deliveredNudgeKeys
        self.lastShortcutStatuses = lastShortcutStatuses
        self.lastMorningUnlockAt = lastMorningUnlockAt
        self.lastReconciledAt = lastReconciledAt
        self.snoozedUntilByBlockID = snoozedUntilByBlockID
        self.dismissedCycleKeysByBlockID = dismissedCycleKeysByBlockID
        self.activeDeepWorkSession = activeDeepWorkSession
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.activeBlockID = try c.decodeIfPresent(UUID.self, forKey: .activeBlockID)
        self.cycleKey = try c.decodeIfPresent(String.self, forKey: .cycleKey)
        self.phase = try c.decodeIfPresent(CurfewPhase.self, forKey: .phase) ?? .idle
        self.phaseEndsAt = try c.decodeIfPresent(Date.self, forKey: .phaseEndsAt)
        self.preDisconnectWarningShownForCycle = try c.decodeIfPresent(Bool.self, forKey: .preDisconnectWarningShownForCycle) ?? false
        self.passesUsedInCycle = try c.decodeIfPresent(Int.self, forKey: .passesUsedInCycle) ?? 0
        self.activePassEndsAt = try c.decodeIfPresent(Date.self, forKey: .activePassEndsAt)
        self.closedAppIdentifiers = try c.decodeIfPresent([String].self, forKey: .closedAppIdentifiers) ?? []
        self.pausedServiceIdentifiers = try c.decodeIfPresent([String].self, forKey: .pausedServiceIdentifiers) ?? []
        self.savedDisplayBrightnessEntries = try c.decodeIfPresent([DisplayBrightnessRestoreEntry].self, forKey: .savedDisplayBrightnessEntries) ?? []
        self.deliveredNudgeKeys = try c.decodeIfPresent(Set<String>.self, forKey: .deliveredNudgeKeys) ?? []
        self.lastShortcutStatuses = try c.decodeIfPresent([String: ShortcutExecutionRecord].self, forKey: .lastShortcutStatuses) ?? [:]
        self.lastMorningUnlockAt = try c.decodeIfPresent(Date.self, forKey: .lastMorningUnlockAt)
        self.lastReconciledAt = try c.decodeIfPresent(Date.self, forKey: .lastReconciledAt) ?? Date(timeIntervalSince1970: 0)
        self.snoozedUntilByBlockID = try c.decodeIfPresent([UUID: Date].self, forKey: .snoozedUntilByBlockID) ?? [:]
        self.dismissedCycleKeysByBlockID = try c.decodeIfPresent([UUID: String].self, forKey: .dismissedCycleKeysByBlockID) ?? [:]
        self.activeDeepWorkSession = try c.decodeIfPresent(DeepWorkSessionRecord.self, forKey: .activeDeepWorkSession)
    }

    public static let idle = DailyRhythmRuntimeStateRecord()
}

// MARK: - Journal DTOs (`daily-rhythm-journal.json`)

public struct ShutdownNoteRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var createdAt: Date
    public var stoppedAt: String
    public var tomorrowFirstStep: String
    public var todayOneWin: String
    public var strayThoughts: String
    public var phoneParkedConfirmed: Bool
    public var manualLampDimmedConfirmed: Bool
    public var surfacedMorningAt: Date?

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        createdAt: Date = Date(),
        stoppedAt: String,
        tomorrowFirstStep: String,
        todayOneWin: String = "",
        strayThoughts: String = "",
        phoneParkedConfirmed: Bool = false,
        manualLampDimmedConfirmed: Bool = false,
        surfacedMorningAt: Date? = nil
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.createdAt = createdAt
        self.stoppedAt = stoppedAt
        self.tomorrowFirstStep = tomorrowFirstStep
        self.todayOneWin = todayOneWin
        self.strayThoughts = strayThoughts
        self.phoneParkedConfirmed = phoneParkedConfirmed
        self.manualLampDimmedConfirmed = manualLampDimmedConfirmed
        self.surfacedMorningAt = surfacedMorningAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.cycleKey = try c.decode(String.self, forKey: .cycleKey)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.stoppedAt = try c.decode(String.self, forKey: .stoppedAt)
        self.tomorrowFirstStep = try c.decode(String.self, forKey: .tomorrowFirstStep)
        self.todayOneWin = try c.decodeIfPresent(String.self, forKey: .todayOneWin) ?? ""
        self.strayThoughts = try c.decodeIfPresent(String.self, forKey: .strayThoughts) ?? ""
        self.phoneParkedConfirmed = try c.decodeIfPresent(Bool.self, forKey: .phoneParkedConfirmed) ?? false
        self.manualLampDimmedConfirmed = try c.decodeIfPresent(Bool.self, forKey: .manualLampDimmedConfirmed) ?? false
        self.surfacedMorningAt = try c.decodeIfPresent(Date.self, forKey: .surfacedMorningAt)
    }
}

public struct NightBrainDumpEntryRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var createdAt: Date
    public var text: String

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        createdAt: Date = Date(),
        text: String
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.createdAt = createdAt
        self.text = text
    }
}

public struct EmergencyPassRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var blockID: UUID
    public var cycleKey: String
    public var grantedAt: Date
    public var expiresAt: Date
    public var reason: String
    public var kind: EmergencyPassKind

    public init(
        id: UUID = UUID(),
        blockID: UUID,
        cycleKey: String,
        grantedAt: Date = Date(),
        expiresAt: Date,
        reason: String,
        kind: EmergencyPassKind
    ) {
        self.id = id
        self.blockID = blockID
        self.cycleKey = cycleKey
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.reason = reason
        self.kind = kind
    }
}

public struct MorningCheckInRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var recordedAt: Date
    public var sleepOnsetEase: Int
    public var morningEnergy: Int
    public var phoneFreeInBed: Bool?
    public var todayTopPriority: String
    public var morningSunlightDone: Bool
    public var morningHydrationDone: Bool

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        recordedAt: Date = Date(),
        sleepOnsetEase: Int,
        morningEnergy: Int,
        phoneFreeInBed: Bool? = nil,
        todayTopPriority: String = "",
        morningSunlightDone: Bool = false,
        morningHydrationDone: Bool = false
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.recordedAt = recordedAt
        self.sleepOnsetEase = min(max(1, sleepOnsetEase), 5)
        self.morningEnergy = min(max(1, morningEnergy), 5)
        self.phoneFreeInBed = phoneFreeInBed
        self.todayTopPriority = todayTopPriority
        self.morningSunlightDone = morningSunlightDone
        self.morningHydrationDone = morningHydrationDone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.cycleKey = try c.decode(String.self, forKey: .cycleKey)
        self.recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        self.sleepOnsetEase = min(max(1, try c.decodeIfPresent(Int.self, forKey: .sleepOnsetEase) ?? 3), 5)
        self.morningEnergy = min(max(1, try c.decodeIfPresent(Int.self, forKey: .morningEnergy) ?? 3), 5)
        self.phoneFreeInBed = try c.decodeIfPresent(Bool.self, forKey: .phoneFreeInBed)
        self.todayTopPriority = try c.decodeIfPresent(String.self, forKey: .todayTopPriority) ?? ""
        self.morningSunlightDone = try c.decodeIfPresent(Bool.self, forKey: .morningSunlightDone) ?? false
        self.morningHydrationDone = try c.decodeIfPresent(Bool.self, forKey: .morningHydrationDone) ?? false
    }
}

public struct DailyComplianceRecord: Codable, Sendable, Equatable {
    public var cycleKey: String
    public var blockID: UUID
    public var completedWithoutExcessOverride: Bool
    public var emergencyPassesUsed: Int
    public var phoneParked: Bool
    public var phoneFreeInBed: Bool?
    public var recordedAt: Date

    public init(
        cycleKey: String,
        blockID: UUID,
        completedWithoutExcessOverride: Bool,
        emergencyPassesUsed: Int,
        phoneParked: Bool,
        phoneFreeInBed: Bool? = nil,
        recordedAt: Date = Date()
    ) {
        self.cycleKey = cycleKey
        self.blockID = blockID
        self.completedWithoutExcessOverride = completedWithoutExcessOverride
        self.emergencyPassesUsed = emergencyPassesUsed
        self.phoneParked = phoneParked
        self.phoneFreeInBed = phoneFreeInBed
        self.recordedAt = recordedAt
    }
}

public struct DeepWorkSessionLogRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var startedAt: Date
    public var endedAt: Date
    public var durationMinutes: Int
    public var completedNaturally: Bool
    public var focusLabel: String

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        startedAt: Date,
        endedAt: Date,
        durationMinutes: Int,
        completedNaturally: Bool,
        focusLabel: String = ""
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMinutes = max(0, durationMinutes)
        self.completedNaturally = completedNaturally
        self.focusLabel = focusLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.cycleKey = try c.decode(String.self, forKey: .cycleKey)
        self.startedAt = try c.decode(Date.self, forKey: .startedAt)
        self.endedAt = try c.decode(Date.self, forKey: .endedAt)
        self.durationMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0)
        self.completedNaturally = try c.decodeIfPresent(Bool.self, forKey: .completedNaturally) ?? false
        self.focusLabel = (try c.decodeIfPresent(String.self, forKey: .focusLabel) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct EyeCareBreakLogRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var cycleKey: String
    public var completedAt: Date

    public init(
        id: UUID = UUID(),
        cycleKey: String,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.cycleKey = cycleKey
        self.completedAt = completedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.cycleKey = try c.decode(String.self, forKey: .cycleKey)
        self.completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt) ?? Date()
    }
}

public struct DailyRhythmJournalRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var shutdownNotes: [ShutdownNoteRecord]
    public var brainDumpEntries: [NightBrainDumpEntryRecord]
    public var emergencyPasses: [EmergencyPassRecord]
    public var morningCheckIns: [MorningCheckInRecord]
    public var complianceHistory: [DailyComplianceRecord]
    public var exerciseSnackLogs: [ExerciseSnackLogRecord]
    public var deepWorkSessionLogs: [DeepWorkSessionLogRecord]
    public var eyeCareBreakLogs: [EyeCareBreakLogRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        shutdownNotes: [ShutdownNoteRecord] = [],
        brainDumpEntries: [NightBrainDumpEntryRecord] = [],
        emergencyPasses: [EmergencyPassRecord] = [],
        morningCheckIns: [MorningCheckInRecord] = [],
        complianceHistory: [DailyComplianceRecord] = [],
        exerciseSnackLogs: [ExerciseSnackLogRecord] = [],
        deepWorkSessionLogs: [DeepWorkSessionLogRecord] = [],
        eyeCareBreakLogs: [EyeCareBreakLogRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.shutdownNotes = shutdownNotes
        self.brainDumpEntries = brainDumpEntries
        self.emergencyPasses = emergencyPasses
        self.morningCheckIns = morningCheckIns
        self.complianceHistory = complianceHistory
        self.exerciseSnackLogs = exerciseSnackLogs
        self.deepWorkSessionLogs = deepWorkSessionLogs
        self.eyeCareBreakLogs = eyeCareBreakLogs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.shutdownNotes = try c.decodeIfPresent([ShutdownNoteRecord].self, forKey: .shutdownNotes) ?? []
        self.brainDumpEntries = try c.decodeIfPresent([NightBrainDumpEntryRecord].self, forKey: .brainDumpEntries) ?? []
        self.emergencyPasses = try c.decodeIfPresent([EmergencyPassRecord].self, forKey: .emergencyPasses) ?? []
        self.morningCheckIns = try c.decodeIfPresent([MorningCheckInRecord].self, forKey: .morningCheckIns) ?? []
        self.complianceHistory = try c.decodeIfPresent([DailyComplianceRecord].self, forKey: .complianceHistory) ?? []
        self.exerciseSnackLogs = try c.decodeIfPresent([ExerciseSnackLogRecord].self, forKey: .exerciseSnackLogs) ?? []
        self.deepWorkSessionLogs = try c.decodeIfPresent([DeepWorkSessionLogRecord].self, forKey: .deepWorkSessionLogs) ?? []
        self.eyeCareBreakLogs = try c.decodeIfPresent([EyeCareBreakLogRecord].self, forKey: .eyeCareBreakLogs) ?? []
    }

    public static let empty = DailyRhythmJournalRecord()
}
