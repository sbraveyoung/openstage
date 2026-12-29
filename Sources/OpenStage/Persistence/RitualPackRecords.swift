import Foundation

// MARK: - Declarative Ritual & Habit Pack DTOs (Foundation-Only)

public enum RitualPackCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case health
    case meal
    case exercise
    case eyeCare
    case focus
    case custom

    public var id: String { rawValue }
}

public enum RitualPresentationKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case floatingCard
    case rimGlow
    case pacerRing

    public var id: String { rawValue }
}

public enum RitualRimTone: String, Codable, Sendable, CaseIterable, Identifiable {
    case accent
    case warm
    case calm
    case warning

    public var id: String { rawValue }
}

public enum PacerPhaseKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case contract
    case hold
    case relax
    case inhale
    case exhale
    case move

    public var id: String { rawValue }
}

public enum RitualActionHookKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case switchStage
    case runShortcut
    case runUserAction

    public var id: String { rawValue }
}

public enum RitualTriggerRecord: Codable, Sendable, Equatable {
    case dailyTime(minutesFromMidnight: Int)
    case interval(minutes: Int)
    case continuousWork(minutes: Int)
    case stageTransition
    case manual

    private enum CodingKeys: String, CodingKey {
        case kind
        case minutesFromMidnight
        case minutes
    }

    private enum Kind: String, Codable {
        case dailyTime
        case interval
        case continuousWork
        case stageTransition
        case manual
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .dailyTime:
            let mins = try container.decode(Int.self, forKey: .minutesFromMidnight)
            self = .dailyTime(minutesFromMidnight: mins)
        case .interval:
            let mins = try container.decode(Int.self, forKey: .minutes)
            self = .interval(minutes: mins)
        case .continuousWork:
            let mins = try container.decode(Int.self, forKey: .minutes)
            self = .continuousWork(minutes: mins)
        case .stageTransition:
            self = .stageTransition
        case .manual:
            self = .manual
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .dailyTime(minutesFromMidnight):
            try container.encode(Kind.dailyTime, forKey: .kind)
            try container.encode(minutesFromMidnight, forKey: .minutesFromMidnight)
        case let .interval(minutes):
            try container.encode(Kind.interval, forKey: .kind)
            try container.encode(minutes, forKey: .minutes)
        case let .continuousWork(minutes):
            try container.encode(Kind.continuousWork, forKey: .kind)
            try container.encode(minutes, forKey: .minutes)
        case .stageTransition:
            try container.encode(Kind.stageTransition, forKey: .kind)
        case .manual:
            try container.encode(Kind.manual, forKey: .kind)
        }
    }
}

public struct PacerPhaseStepRecord: Codable, Sendable, Equatable, Identifiable {
    public static let minDurationSeconds = 1
    public static let maxDurationSeconds = 120

    public var id: UUID
    public var label: String
    public var kind: PacerPhaseKind
    public var durationSeconds: Int

    public init(
        id: UUID = UUID(),
        label: String,
        kind: PacerPhaseKind,
        durationSeconds: Int
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.durationSeconds = Self.clampDuration(durationSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.label = try c.decode(String.self, forKey: .label)
        self.kind = try c.decodeIfPresent(PacerPhaseKind.self, forKey: .kind) ?? .relax
        let rawDuration = try c.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? 5
        self.durationSeconds = Self.clampDuration(rawDuration)
    }

    public static func clampDuration(_ seconds: Int) -> Int {
        min(max(minDurationSeconds, seconds), maxDurationSeconds)
    }
}

public enum RitualPacerPlacement: String, Codable, Sendable, Equatable, CaseIterable {
    case followCursor
    case screenCenter
}

public struct RitualPacerConfigRecord: Codable, Sendable, Equatable {
    public static let maxPhases = 12
    public static let minCycles = 1
    public static let maxCycles = 60

    public var phases: [PacerPhaseStepRecord]
    public var cycles: Int
    public var enableAudioCue: Bool
    public var placement: RitualPacerPlacement

    public init(
        phases: [PacerPhaseStepRecord],
        cycles: Int = 6,
        enableAudioCue: Bool = false,
        placement: RitualPacerPlacement = .screenCenter
    ) {
        self.phases = phases
        self.cycles = Self.clampCycles(cycles)
        self.enableAudioCue = enableAudioCue
        self.placement = placement
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.phases = try c.decodeIfPresent([PacerPhaseStepRecord].self, forKey: .phases) ?? []
        let rawCycles = try c.decodeIfPresent(Int.self, forKey: .cycles) ?? 6
        self.cycles = Self.clampCycles(rawCycles)
        self.enableAudioCue = try c.decodeIfPresent(Bool.self, forKey: .enableAudioCue) ?? false
        self.placement = try c.decodeIfPresent(RitualPacerPlacement.self, forKey: .placement) ?? .screenCenter
    }

    public static func clampCycles(_ cycles: Int) -> Int {
        min(max(minCycles, cycles), maxCycles)
    }
}

public struct RitualContextGuardRecord: Codable, Sendable, Equatable {
    public var deferDuringMeeting: Bool
    public var deferUntilStageTransition: Bool
    public var scopedStageIDs: [UUID]
    public var respectSleepCurfew: Bool

    public static let `default` = RitualContextGuardRecord()

    public init(
        deferDuringMeeting: Bool = true,
        deferUntilStageTransition: Bool = false,
        scopedStageIDs: [UUID] = [],
        respectSleepCurfew: Bool = true
    ) {
        self.deferDuringMeeting = deferDuringMeeting
        self.deferUntilStageTransition = deferUntilStageTransition
        self.scopedStageIDs = scopedStageIDs
        self.respectSleepCurfew = respectSleepCurfew
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deferDuringMeeting = try c.decodeIfPresent(Bool.self, forKey: .deferDuringMeeting) ?? true
        self.deferUntilStageTransition = try c.decodeIfPresent(Bool.self, forKey: .deferUntilStageTransition) ?? false
        self.scopedStageIDs = try c.decodeIfPresent([UUID].self, forKey: .scopedStageIDs) ?? []
        self.respectSleepCurfew = try c.decodeIfPresent(Bool.self, forKey: .respectSleepCurfew) ?? true
    }
}

public struct RitualActionHookRecord: Codable, Sendable, Equatable {
    public var kind: RitualActionHookKind
    public var stageID: UUID?
    public var shortcutName: String?
    public var userActionID: UUID?

    public static let none = RitualActionHookRecord()

    public init(
        kind: RitualActionHookKind = .none,
        stageID: UUID? = nil,
        shortcutName: String? = nil,
        userActionID: UUID? = nil
    ) {
        self.kind = kind
        self.stageID = stageID
        self.shortcutName = shortcutName
        self.userActionID = userActionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decodeIfPresent(RitualActionHookKind.self, forKey: .kind) ?? .none
        self.stageID = try c.decodeIfPresent(UUID.self, forKey: .stageID)
        self.shortcutName = try c.decodeIfPresent(String.self, forKey: .shortcutName)
        self.userActionID = try c.decodeIfPresent(UUID.self, forKey: .userActionID)
    }
}

public enum RitualPackValidationError: Error, Sendable, Equatable, LocalizedError {
    case emptyName
    case emptySlug
    case invalidDailyTime(Int)
    case invalidInterval(Int)
    case invalidContinuousWork(Int)
    case invalidActiveWindow(start: Int, end: Int)
    case emptyWeekdays
    case invalidWeekday(Int)
    case pacerRequiresPhases
    case tooManyPacerPhases(Int)
    case emptyPacerPhaseLabel
    case invalidPacerDuration(Int)
    case payloadTooLarge(maxBytes: Int)
    case emptyImportList

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Ritual pack name cannot be empty."
        case .emptySlug:
            return "Ritual pack slug cannot be empty."
        case let .invalidDailyTime(minutes):
            return "Daily time must be between 0 and 1439 minutes (got \(minutes))."
        case let .invalidInterval(minutes):
            return "Interval trigger must be between 5 and 720 minutes (got \(minutes))."
        case let .invalidContinuousWork(minutes):
            return "Continuous work trigger must be between 5 and 240 minutes (got \(minutes))."
        case let .invalidActiveWindow(start, end):
            return "Active window minutes must be within 0...1439 (got \(start)...\(end))."
        case .emptyWeekdays:
            return "At least one active weekday is required."
        case let .invalidWeekday(day):
            return "Weekday values must be between 1 and 7 (got \(day))."
        case .pacerRequiresPhases:
            return "Pacer ring presentation requires at least one phase step."
        case let .tooManyPacerPhases(count):
            return "Pacer ring supports at most \(RitualPacerConfigRecord.maxPhases) phases (got \(count))."
        case .emptyPacerPhaseLabel:
            return "Pacer phase label cannot be empty."
        case let .invalidPacerDuration(seconds):
            return "Pacer phase duration must be between 1 and 120 seconds (got \(seconds))."
        case let .payloadTooLarge(maxBytes):
            return "Ritual pack import exceeded maximum size of \(maxBytes) bytes."
        case .emptyImportList:
            return "No ritual packs found in import payload."
        }
    }
}

public struct RitualPackRecord: Codable, Sendable, Equatable, Identifiable {
    public static let maxTitleLength = 80
    public static let maxDetailLength = 240
    public static let maxImportBytes = 262_144

    // Deterministic UUIDs for built-in declarative packs
    public static let kegelPacerID = UUID(uuidString: "00700001-0000-4000-8000-000000000001")!
    public static let lunchBreakID = UUID(uuidString: "00700001-0000-4000-8000-000000000002")!
    public static let dinnerBreakID = UUID(uuidString: "00700001-0000-4000-8000-000000000003")!
    public static let microStretchID = UUID(uuidString: "00700001-0000-4000-8000-000000000004")!
    public static let hydrationPulseID = UUID(uuidString: "00700001-0000-4000-8000-000000000005")!
    public static let eyeCare2020ID = UUID(uuidString: "00700001-0000-4000-8000-000000000006")!

    public var id: UUID
    public var slug: String
    public var name: String
    public var detail: String
    public var symbolName: String
    public var category: RitualPackCategory
    public var isBuiltIn: Bool
    public var enabled: Bool
    public var trigger: RitualTriggerRecord
    public var activeWindowStartMinutes: Int
    public var activeWindowEndMinutes: Int
    public var activeWeekdays: Set<Int>
    public var presentation: RitualPresentationKind
    public var rimTone: RitualRimTone
    public var rimDurationSeconds: Int
    public var pacer: RitualPacerConfigRecord?
    public var contextGuard: RitualContextGuardRecord
    public var actionHook: RitualActionHookRecord
    public var snoozeMinutes: Int

    public init(
        id: UUID = UUID(),
        slug: String,
        name: String,
        detail: String = "",
        symbolName: String = "sparkles",
        category: RitualPackCategory = .custom,
        isBuiltIn: Bool = false,
        enabled: Bool = false,
        trigger: RitualTriggerRecord = .interval(minutes: 45),
        activeWindowStartMinutes: Int = 9 * 60,
        activeWindowEndMinutes: Int = 21 * 60,
        activeWeekdays: Set<Int> = Set(1...7),
        presentation: RitualPresentationKind = .floatingCard,
        rimTone: RitualRimTone = .accent,
        rimDurationSeconds: Int = 15,
        pacer: RitualPacerConfigRecord? = nil,
        contextGuard: RitualContextGuardRecord = .default,
        actionHook: RitualActionHookRecord = .none,
        snoozeMinutes: Int = 5
    ) {
        self.id = id
        self.slug = Self.sanitizeSlug(slug)
        self.name = name
        self.detail = detail
        self.symbolName = symbolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : symbolName
        self.category = category
        self.isBuiltIn = isBuiltIn
        self.enabled = enabled
        self.trigger = trigger
        self.activeWindowStartMinutes = activeWindowStartMinutes
        self.activeWindowEndMinutes = activeWindowEndMinutes
        self.activeWeekdays = activeWeekdays
        self.presentation = presentation
        self.rimTone = rimTone
        self.rimDurationSeconds = min(max(3, rimDurationSeconds), 120)
        self.pacer = pacer
        self.contextGuard = contextGuard
        self.actionHook = actionHook
        self.snoozeMinutes = min(max(1, snoozeMinutes), 60)
    }

    private enum PacerPlacementProbeKey: String, CodingKey {
        case placement
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try c.decode(String.self, forKey: .name)
        let rawSlug = try c.decodeIfPresent(String.self, forKey: .slug) ?? decodedName
        let resolvedID = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let resolvedSlug = Self.sanitizeSlug(rawSlug)
        self.id = resolvedID
        self.slug = resolvedSlug
        self.name = decodedName
        self.detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        let rawSymbol = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "sparkles"
        self.symbolName = rawSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : rawSymbol
        self.category = try c.decodeIfPresent(RitualPackCategory.self, forKey: .category) ?? .custom
        self.isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.trigger = try c.decodeIfPresent(RitualTriggerRecord.self, forKey: .trigger) ?? .interval(minutes: 45)
        self.activeWindowStartMinutes = try c.decodeIfPresent(Int.self, forKey: .activeWindowStartMinutes) ?? (9 * 60)
        self.activeWindowEndMinutes = try c.decodeIfPresent(Int.self, forKey: .activeWindowEndMinutes) ?? (21 * 60)
        self.activeWeekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .activeWeekdays) ?? Set(1...7)
        self.presentation = try c.decodeIfPresent(RitualPresentationKind.self, forKey: .presentation) ?? .floatingCard
        self.rimTone = try c.decodeIfPresent(RitualRimTone.self, forKey: .rimTone) ?? .accent
        self.rimDurationSeconds = min(max(3, try c.decodeIfPresent(Int.self, forKey: .rimDurationSeconds) ?? 15), 120)
        var decodedPacer = try c.decodeIfPresent(RitualPacerConfigRecord.self, forKey: .pacer)
        if var pacerConfig = decodedPacer {
            let pacerProbe = try? c.nestedContainer(keyedBy: PacerPlacementProbeKey.self, forKey: .pacer)
            let isExplicitNull = (try? pacerProbe?.decodeNil(forKey: .placement)) ?? false
            let hasExplicitPlacement = (pacerProbe?.contains(.placement) ?? false) && !isExplicitNull
            if !hasExplicitPlacement && (resolvedID == Self.kegelPacerID || resolvedSlug == "kegel-pacer") {
                pacerConfig.placement = .followCursor
                decodedPacer = pacerConfig
            }
        }
        self.pacer = decodedPacer
        self.contextGuard = try c.decodeIfPresent(RitualContextGuardRecord.self, forKey: .contextGuard) ?? .default
        self.actionHook = try c.decodeIfPresent(RitualActionHookRecord.self, forKey: .actionHook) ?? .none
        self.snoozeMinutes = min(max(1, try c.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? 5), 60)
    }

    public static func sanitizeSlug(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var scalars: [UnicodeScalar] = []
        var lastWasHyphen = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                scalars.append(scalar)
                lastWasHyphen = false
            } else if !lastWasHyphen && !scalars.isEmpty {
                scalars.append("-")
                lastWasHyphen = true
            }
        }
        while scalars.last == "-" {
            scalars.removeLast()
        }
        let result = String(String.UnicodeScalarView(scalars))
        return String(result.prefix(48))
    }

    public func validated() throws -> RitualPackRecord {
        let trimmedName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxTitleLength))
        guard !trimmedName.isEmpty else {
            throw RitualPackValidationError.emptyName
        }

        let normalizedSlug = Self.sanitizeSlug(slug.isEmpty ? trimmedName : slug)
        guard !normalizedSlug.isEmpty else {
            throw RitualPackValidationError.emptySlug
        }

        switch trigger {
        case let .dailyTime(minutes):
            guard (0...1439).contains(minutes) else {
                throw RitualPackValidationError.invalidDailyTime(minutes)
            }
        case let .interval(minutes):
            guard (5...720).contains(minutes) else {
                throw RitualPackValidationError.invalidInterval(minutes)
            }
        case let .continuousWork(minutes):
            guard (5...240).contains(minutes) else {
                throw RitualPackValidationError.invalidContinuousWork(minutes)
            }
        case .stageTransition, .manual:
            break
        }

        guard (0...1439).contains(activeWindowStartMinutes),
              (0...1439).contains(activeWindowEndMinutes) else {
            throw RitualPackValidationError.invalidActiveWindow(
                start: activeWindowStartMinutes,
                end: activeWindowEndMinutes
            )
        }

        guard !activeWeekdays.isEmpty else {
            throw RitualPackValidationError.emptyWeekdays
        }
        for day in activeWeekdays where !(1...7).contains(day) {
            throw RitualPackValidationError.invalidWeekday(day)
        }

        var normalizedPacer = pacer
        if presentation == .pacerRing {
            guard let config = pacer, !config.phases.isEmpty else {
                throw RitualPackValidationError.pacerRequiresPhases
            }
            normalizedPacer = try Self.validatePacerConfig(config)
        } else if let config = pacer {
            normalizedPacer = config.phases.isEmpty ? nil : try Self.validatePacerConfig(config)
        }

        let trimmedDetail = String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxDetailLength))
        let trimmedSymbol = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        var sanitizedHook = actionHook
        if let shortcut = sanitizedHook.shortcutName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            sanitizedHook.shortcutName = shortcut.isEmpty ? nil : shortcut
        }

        return RitualPackRecord(
            id: id,
            slug: normalizedSlug,
            name: trimmedName,
            detail: trimmedDetail,
            symbolName: trimmedSymbol.isEmpty ? "sparkles" : trimmedSymbol,
            category: category,
            isBuiltIn: isBuiltIn,
            enabled: enabled,
            trigger: trigger,
            activeWindowStartMinutes: activeWindowStartMinutes,
            activeWindowEndMinutes: activeWindowEndMinutes,
            activeWeekdays: activeWeekdays,
            presentation: presentation,
            rimTone: rimTone,
            rimDurationSeconds: min(max(3, rimDurationSeconds), 120),
            pacer: normalizedPacer,
            contextGuard: contextGuard,
            actionHook: sanitizedHook,
            snoozeMinutes: min(max(1, snoozeMinutes), 60)
        )
    }

    private static func validatePacerConfig(_ config: RitualPacerConfigRecord) throws -> RitualPacerConfigRecord {
        guard config.phases.count <= RitualPacerConfigRecord.maxPhases else {
            throw RitualPackValidationError.tooManyPacerPhases(config.phases.count)
        }
        var sanitizedPhases: [PacerPhaseStepRecord] = []
        for phase in config.phases {
            let label = String(phase.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !label.isEmpty else {
                throw RitualPackValidationError.emptyPacerPhaseLabel
            }
            guard (PacerPhaseStepRecord.minDurationSeconds...PacerPhaseStepRecord.maxDurationSeconds)
                .contains(phase.durationSeconds) else {
                throw RitualPackValidationError.invalidPacerDuration(phase.durationSeconds)
            }
            sanitizedPhases.append(
                PacerPhaseStepRecord(
                    id: phase.id,
                    label: label,
                    kind: phase.kind,
                    durationSeconds: phase.durationSeconds
                )
            )
        }
        return RitualPacerConfigRecord(
            phases: sanitizedPhases,
            cycles: RitualPacerConfigRecord.clampCycles(config.cycles),
            enableAudioCue: config.enableAudioCue,
            placement: config.placement
        )
    }

    public static func builtInDefaults() -> [RitualPackRecord] {
        [
            RitualPackRecord(
                id: kegelPacerID,
                slug: "kegel-pacer",
                name: "定时提肛",
                detail: "收缩 5 秒、放松 5 秒，共 8 组节拍引导",
                symbolName: "figure.core.training",
                category: .health,
                isBuiltIn: true,
                enabled: false,
                trigger: .interval(minutes: 45),
                activeWindowStartMinutes: 9 * 60 + 30,
                activeWindowEndMinutes: 21 * 60 + 30,
                activeWeekdays: Set(1...7),
                presentation: .pacerRing,
                rimTone: .accent,
                rimDurationSeconds: 15,
                pacer: RitualPacerConfigRecord(
                    phases: [
                        PacerPhaseStepRecord(
                            id: UUID(uuidString: "00700011-0000-4000-8000-000000000001")!,
                            label: "收缩",
                            kind: .contract,
                            durationSeconds: 5
                        ),
                        PacerPhaseStepRecord(
                            id: UUID(uuidString: "00700011-0000-4000-8000-000000000002")!,
                            label: "放松",
                            kind: .relax,
                            durationSeconds: 5
                        )
                    ],
                    cycles: 8,
                    enableAudioCue: true,
                    placement: .followCursor
                ),
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: true,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 5
            ),
            RitualPackRecord(
                id: lunchBreakID,
                slug: "lunch-break",
                name: "午饭提醒",
                detail: "放下工作去吃午饭并起身活动 15 分钟",
                symbolName: "fork.knife",
                category: .meal,
                isBuiltIn: true,
                enabled: false,
                trigger: .dailyTime(minutesFromMidnight: 12 * 60),
                activeWindowStartMinutes: 11 * 60,
                activeWindowEndMinutes: 14 * 60,
                activeWeekdays: Set(1...7),
                presentation: .floatingCard,
                rimTone: .warm,
                rimDurationSeconds: 15,
                pacer: nil,
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: false,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 10
            ),
            RitualPackRecord(
                id: dinnerBreakID,
                slug: "dinner-break",
                name: "晚饭提醒",
                detail: "按时用餐，避免晚间空腹久坐",
                symbolName: "takeoutbag.and.cup.and.straw",
                category: .meal,
                isBuiltIn: true,
                enabled: false,
                trigger: .dailyTime(minutesFromMidnight: 18 * 60 + 30),
                activeWindowStartMinutes: 17 * 60 + 30,
                activeWindowEndMinutes: 21 * 60,
                activeWeekdays: Set(1...7),
                presentation: .floatingCard,
                rimTone: .warm,
                rimDurationSeconds: 15,
                pacer: nil,
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: false,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 10
            ),
            RitualPackRecord(
                id: microStretchID,
                slug: "micro-stretch",
                name: "工间微运动",
                detail: "连续工作 60 分钟后肩颈伸展 4 组",
                symbolName: "figure.flexibility",
                category: .exercise,
                isBuiltIn: true,
                enabled: false,
                trigger: .continuousWork(minutes: 60),
                activeWindowStartMinutes: 9 * 60,
                activeWindowEndMinutes: 22 * 60,
                activeWeekdays: Set(1...7),
                presentation: .pacerRing,
                rimTone: .accent,
                rimDurationSeconds: 20,
                pacer: RitualPacerConfigRecord(
                    phases: [
                        PacerPhaseStepRecord(
                            id: UUID(uuidString: "00700014-0000-4000-8000-000000000001")!,
                            label: "伸展",
                            kind: .move,
                            durationSeconds: 15
                        ),
                        PacerPhaseStepRecord(
                            id: UUID(uuidString: "00700014-0000-4000-8000-000000000002")!,
                            label: "放松",
                            kind: .relax,
                            durationSeconds: 10
                        )
                    ],
                    cycles: 4,
                    enableAudioCue: false,
                    placement: .screenCenter
                ),
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: true,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 10
            ),
            RitualPackRecord(
                id: hydrationPulseID,
                slug: "hydration-pulse",
                name: "定时喝水",
                detail: "柔和边缘光环提醒补充水分",
                symbolName: "drop.fill",
                category: .health,
                isBuiltIn: true,
                enabled: false,
                trigger: .interval(minutes: 50),
                activeWindowStartMinutes: 9 * 60,
                activeWindowEndMinutes: 21 * 60,
                activeWeekdays: Set(1...7),
                presentation: .rimGlow,
                rimTone: .calm,
                rimDurationSeconds: 12,
                pacer: nil,
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: false,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 5
            ),
            RitualPackRecord(
                id: eyeCare2020ID,
                slug: "eye-care-2020",
                name: "20-20-20 护眼",
                detail: "每连续工作 20 分钟远眺 6 米放松 20 秒",
                symbolName: "eye.fill",
                category: .eyeCare,
                isBuiltIn: true,
                enabled: false,
                trigger: .continuousWork(minutes: 20),
                activeWindowStartMinutes: 8 * 60,
                activeWindowEndMinutes: 23 * 60,
                activeWeekdays: Set(1...7),
                presentation: .rimGlow,
                rimTone: .accent,
                rimDurationSeconds: 20,
                pacer: nil,
                contextGuard: RitualContextGuardRecord(
                    deferDuringMeeting: true,
                    deferUntilStageTransition: false,
                    scopedStageIDs: [],
                    respectSleepCurfew: true
                ),
                actionHook: .none,
                snoozeMinutes: 5
            )
        ]
    }
}

public struct RitualPackLibraryRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var packs: [RitualPackRecord]
    public var controlPlaneEnabled: Bool
    public var externalUISurfacesEnabled: Bool

    public static let `default` = RitualPackLibraryRecord()

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        packs: [RitualPackRecord] = RitualPackRecord.builtInDefaults(),
        controlPlaneEnabled: Bool = true,
        externalUISurfacesEnabled: Bool = true
    ) {
        self.schemaVersion = schemaVersion
        self.packs = Self.mergingMissingBuiltIns(into: packs)
        self.controlPlaneEnabled = controlPlaneEnabled
        self.externalUISurfacesEnabled = externalUISurfacesEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        let decodedPacks = try c.decodeIfPresent([RitualPackRecord].self, forKey: .packs) ?? RitualPackRecord.builtInDefaults()
        let controlPlaneEnabled = try c.decodeIfPresent(Bool.self, forKey: .controlPlaneEnabled) ?? true
        let externalUISurfacesEnabled = try c.decodeIfPresent(Bool.self, forKey: .externalUISurfacesEnabled) ?? true
        self.init(
            schemaVersion: schemaVersion,
            packs: decodedPacks,
            controlPlaneEnabled: controlPlaneEnabled,
            externalUISurfacesEnabled: externalUISurfacesEnabled
        )
    }

    public static func mergingMissingBuiltIns(into existing: [RitualPackRecord]) -> [RitualPackRecord] {
        var result = existing
        let existingIDs = Set(existing.map(\.id))
        let existingSlugs = Set(existing.map(\.slug))
        for defaultPack in RitualPackRecord.builtInDefaults() {
            if !existingIDs.contains(defaultPack.id) && !existingSlugs.contains(defaultPack.slug) {
                result.append(defaultPack)
            }
        }
        return result
    }
}

public struct RitualPackCompletionEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var packID: UUID
    public var packSlug: String
    public var completedAt: Date
    public var source: String

    public init(
        id: UUID = UUID(),
        packID: UUID,
        packSlug: String,
        completedAt: Date = Date(),
        source: String = "manual"
    ) {
        self.id = id
        self.packID = packID
        self.packSlug = packSlug
        self.completedAt = completedAt
        self.source = source
    }
}

public struct RitualPackJournalRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1
    public static let maxEntries: Int = 2_000
    public static let retentionDays: Int = 30

    public var schemaVersion: Int
    public var entries: [RitualPackCompletionEntry]

    public static let empty = RitualPackJournalRecord()

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        entries: [RitualPackCompletionEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.entries = try c.decodeIfPresent([RitualPackCompletionEntry].self, forKey: .entries) ?? []
    }

    public mutating func append(_ entry: RitualPackCompletionEntry, now: Date = Date()) {
        entries.append(entry)
        prune(now: now)
    }

    public mutating func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-TimeInterval(Self.retentionDays * 86_400))
        entries.removeAll { $0.completedAt < cutoff }
        if entries.count > Self.maxEntries {
            entries = Array(entries.suffix(Self.maxEntries))
        }
    }
}

public struct RitualPackExportEnvelope: Codable, Sendable, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var exportedAt: Date
    public var packs: [RitualPackRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        packs: [RitualPackRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.packs = packs
    }
}
