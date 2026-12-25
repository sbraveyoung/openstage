import Foundation

// MARK: - Feature 005 Wave 3 Focus Intelligence & Habit Radar DTOs (`focus-intelligence.json`)

public enum AmbientSoundscapeKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case pinkNoise
    case brownNoise
    case gentleRain

    public var id: String { rawValue }
}

public enum CurtainThemeID: String, Codable, Sendable, CaseIterable, Identifiable {
    case nocturnalAmber
    case alpineAurora
    case frostMist
    case deepIndigo

    public var id: String { rawValue }

    public var unlockActiveDays: Int {
        switch self {
        case .nocturnalAmber: return 0
        case .alpineAurora: return 3
        case .frostMist: return 7
        case .deepIndigo: return 14
        }
    }

    public var localizationKey: String {
        switch self {
        case .nocturnalAmber: return "focus_intel.theme.nocturnal_amber"
        case .alpineAurora: return "focus_intel.theme.alpine_aurora"
        case .frostMist: return "focus_intel.theme.frost_mist"
        case .deepIndigo: return "focus_intel.theme.deep_indigo"
        }
    }
}

public struct AmbientSoundscapeConfigRecord: Codable, Sendable, Equatable {
    public static let minVolume: Double = 0.0
    public static let maxVolume: Double = 1.0
    public static let minFadeSeconds: Double = 0.5
    public static let maxFadeSeconds: Double = 6.0

    public var selectedKind: AmbientSoundscapeKind
    public var volume: Double {
        didSet { volume = Self.clampVolume(volume) }
    }
    public var autoPlayWithDeepWork: Bool
    public var fadeInSeconds: Double {
        didSet { fadeInSeconds = Self.clampFadeSeconds(fadeInSeconds) }
    }
    public var fadeOutSeconds: Double {
        didSet { fadeOutSeconds = Self.clampFadeSeconds(fadeOutSeconds) }
    }

    public init(
        selectedKind: AmbientSoundscapeKind = .brownNoise,
        volume: Double = 0.35,
        autoPlayWithDeepWork: Bool = false,
        fadeInSeconds: Double = 2.0,
        fadeOutSeconds: Double = 1.5
    ) {
        self.selectedKind = selectedKind
        self.volume = Self.clampVolume(volume)
        self.autoPlayWithDeepWork = autoPlayWithDeepWork
        self.fadeInSeconds = Self.clampFadeSeconds(fadeInSeconds)
        self.fadeOutSeconds = Self.clampFadeSeconds(fadeOutSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.selectedKind = try c.decodeIfPresent(AmbientSoundscapeKind.self, forKey: .selectedKind) ?? .brownNoise
        self.volume = Self.clampVolume(try c.decodeIfPresent(Double.self, forKey: .volume) ?? 0.35)
        self.autoPlayWithDeepWork = try c.decodeIfPresent(Bool.self, forKey: .autoPlayWithDeepWork) ?? false
        self.fadeInSeconds = Self.clampFadeSeconds(try c.decodeIfPresent(Double.self, forKey: .fadeInSeconds) ?? 2.0)
        self.fadeOutSeconds = Self.clampFadeSeconds(try c.decodeIfPresent(Double.self, forKey: .fadeOutSeconds) ?? 1.5)
    }

    public static func clampVolume(_ raw: Double) -> Double {
        guard raw.isFinite else { return 0.35 }
        return min(max(minVolume, raw), maxVolume)
    }

    public static func clampFadeSeconds(_ raw: Double) -> Double {
        guard raw.isFinite else { return 1.5 }
        return min(max(minFadeSeconds, raw), maxFadeSeconds)
    }
}

public struct StageBreadcrumbNoteRecord: Codable, Sendable, Equatable {
    public static let maxLength: Int = 160

    public var stageID: UUID
    public var noteText: String {
        didSet { noteText = Self.sanitizeNoteText(noteText) }
    }
    public var updatedAt: Date

    public init(
        stageID: UUID,
        noteText: String,
        updatedAt: Date = Date()
    ) {
        self.stageID = stageID
        self.noteText = Self.sanitizeNoteText(noteText)
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.stageID = try c.decode(UUID.self, forKey: .stageID)
        self.noteText = Self.sanitizeNoteText(try c.decodeIfPresent(String.self, forKey: .noteText) ?? "")
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public static func sanitizeNoteText(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLine.count > maxLength else { return singleLine }
        return String(singleLine.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct StageIntentionRuleRecord: Codable, Sendable, Equatable {
    public static let maxPrinciples: Int = 3
    public static let maxPrincipleLength: Int = 120
    public static let minBudgetMinutes: Int = 10
    public static let maxBudgetMinutes: Int = 720

    public var stageID: UUID
    public var principles: [String] {
        didSet { principles = Self.sanitizePrinciples(principles) }
    }
    public var softDailyBudgetMinutes: Int? {
        didSet { softDailyBudgetMinutes = Self.clampBudgetMinutes(softDailyBudgetMinutes) }
    }
    public var showOnEntry: Bool

    public init(
        stageID: UUID,
        principles: [String] = [],
        softDailyBudgetMinutes: Int? = nil,
        showOnEntry: Bool = true
    ) {
        self.stageID = stageID
        self.principles = Self.sanitizePrinciples(principles)
        self.softDailyBudgetMinutes = Self.clampBudgetMinutes(softDailyBudgetMinutes)
        self.showOnEntry = showOnEntry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.stageID = try c.decode(UUID.self, forKey: .stageID)
        let rawPrinciples = try c.decodeIfPresent([String].self, forKey: .principles) ?? []
        self.principles = Self.sanitizePrinciples(rawPrinciples)
        let rawBudget = try c.decodeIfPresent(Int.self, forKey: .softDailyBudgetMinutes)
        self.softDailyBudgetMinutes = Self.clampBudgetMinutes(rawBudget)
        self.showOnEntry = try c.decodeIfPresent(Bool.self, forKey: .showOnEntry) ?? true
    }

    public static func sanitizePrinciples(_ raw: [String]) -> [String] {
        var cleaned: [String] = []
        cleaned.reserveCapacity(maxPrinciples)
        for item in raw {
            let trimmed = item
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !trimmed.isEmpty else { continue }
            let capped = trimmed.count > maxPrincipleLength
                ? String(trimmed.prefix(maxPrincipleLength)).trimmingCharacters(in: .whitespacesAndNewlines)
                : trimmed
            if !capped.isEmpty {
                cleaned.append(capped)
                if cleaned.count >= maxPrinciples {
                    break
                }
            }
        }
        return cleaned
    }

    public static func clampBudgetMinutes(_ raw: Int?) -> Int? {
        guard let raw else { return nil }
        return min(max(minBudgetMinutes, raw), maxBudgetMinutes)
    }
}

public struct StageDailyFocusRecord: Codable, Sendable, Equatable {
    public var cycleKey: String
    public var secondsByStageID: [UUID: Int]

    public init(cycleKey: String, secondsByStageID: [UUID: Int] = [:]) {
        self.cycleKey = cycleKey
        self.secondsByStageID = secondsByStageID.mapValues { max(0, $0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cycleKey = try c.decode(String.self, forKey: .cycleKey)
        let raw = try c.decodeIfPresent([UUID: Int].self, forKey: .secondsByStageID) ?? [:]
        self.secondsByStageID = raw.mapValues { max(0, $0) }
    }
}

public struct FocusIntelligenceConfigurationRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1
    public static let minSpotlightOpacity: Double = 0.08
    public static let maxSpotlightOpacity: Double = 0.45
    public static let defaultSpotlightOpacity: Double = 0.20

    public var schemaVersion: Int
    public var visualSpotlightEnabled: Bool
    public var visualSpotlightOpacity: Double {
        didSet { visualSpotlightOpacity = Self.clampSpotlightOpacity(visualSpotlightOpacity) }
    }
    public var soundscape: AmbientSoundscapeConfigRecord
    public var selectedCurtainTheme: CurtainThemeID
    public var breadcrumbsByStageID: [UUID: StageBreadcrumbNoteRecord]
    public var intentionRulesByStageID: [UUID: StageIntentionRuleRecord]
    public var dailyStageFocusLedger: [StageDailyFocusRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        visualSpotlightEnabled: Bool = false,
        visualSpotlightOpacity: Double = Self.defaultSpotlightOpacity,
        soundscape: AmbientSoundscapeConfigRecord = AmbientSoundscapeConfigRecord(),
        selectedCurtainTheme: CurtainThemeID = .nocturnalAmber,
        breadcrumbsByStageID: [UUID: StageBreadcrumbNoteRecord] = [:],
        intentionRulesByStageID: [UUID: StageIntentionRuleRecord] = [:],
        dailyStageFocusLedger: [StageDailyFocusRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.visualSpotlightEnabled = visualSpotlightEnabled
        self.visualSpotlightOpacity = Self.clampSpotlightOpacity(visualSpotlightOpacity)
        self.soundscape = soundscape
        self.selectedCurtainTheme = selectedCurtainTheme
        self.breadcrumbsByStageID = breadcrumbsByStageID
        self.intentionRulesByStageID = intentionRulesByStageID
        self.dailyStageFocusLedger = dailyStageFocusLedger
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.visualSpotlightEnabled = try c.decodeIfPresent(Bool.self, forKey: .visualSpotlightEnabled) ?? false
        let rawOpacity = try c.decodeIfPresent(Double.self, forKey: .visualSpotlightOpacity) ?? Self.defaultSpotlightOpacity
        self.visualSpotlightOpacity = Self.clampSpotlightOpacity(rawOpacity)
        self.soundscape = try c.decodeIfPresent(AmbientSoundscapeConfigRecord.self, forKey: .soundscape) ?? AmbientSoundscapeConfigRecord()
        self.selectedCurtainTheme = try c.decodeIfPresent(CurtainThemeID.self, forKey: .selectedCurtainTheme) ?? .nocturnalAmber
        self.breadcrumbsByStageID = try c.decodeIfPresent([UUID: StageBreadcrumbNoteRecord].self, forKey: .breadcrumbsByStageID) ?? [:]
        self.intentionRulesByStageID = try c.decodeIfPresent([UUID: StageIntentionRuleRecord].self, forKey: .intentionRulesByStageID) ?? [:]
        self.dailyStageFocusLedger = try c.decodeIfPresent([StageDailyFocusRecord].self, forKey: .dailyStageFocusLedger) ?? []
    }

    public static func clampSpotlightOpacity(_ raw: Double) -> Double {
        guard raw.isFinite else { return defaultSpotlightOpacity }
        return min(max(minSpotlightOpacity, raw), maxSpotlightOpacity)
    }

    public static let `default` = FocusIntelligenceConfigurationRecord()
}
