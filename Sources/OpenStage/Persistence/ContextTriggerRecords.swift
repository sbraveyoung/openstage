import Foundation

// MARK: - Smart Context Triggers & 90-Minute Ultradian Coach Persistence (`context-triggers.json`)

/// Local configuration for opt-in external monitor triggers, Meeting Shield, and the
/// 90-minute Ultradian Rhythm Coach.
public struct ContextTriggerConfigurationRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public static let minUltradianThresholdMinutes: Int = 30
    public static let maxUltradianThresholdMinutes: Int = 180
    public static let defaultUltradianThresholdMinutes: Int = 90

    public static let minIdleResetMinutes: Int = 5
    public static let maxIdleResetMinutes: Int = 30
    public static let defaultIdleResetMinutes: Int = 12

    public static let defaultMeetingBundleIDs: [String] = [
        "us.zoom.xos",
        "com.tencent.meeting",
        "com.apple.FaceTime",
        "com.microsoft.teams2",
        "com.electron.lark"
    ]

    public var schemaVersion: Int
    public var applyWarmPresetOnExternalConnect: DisplayWarmPreset?
    public var autoRebalanceOnTopologyChange: Bool
    public var meetingShieldEnabled: Bool
    public var meetingAppBundleIDs: [String] {
        didSet { meetingAppBundleIDs = Self.sanitizeBundleIDs(meetingAppBundleIDs) }
    }
    public var ultradianCoachEnabled: Bool
    public var continuousWorkThresholdMinutes: Int {
        didSet { continuousWorkThresholdMinutes = Self.clampUltradianThreshold(continuousWorkThresholdMinutes) }
    }
    public var idleResetMinutes: Int {
        didSet { idleResetMinutes = Self.clampIdleResetMinutes(idleResetMinutes) }
    }

    public static let `default` = ContextTriggerConfigurationRecord()

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        applyWarmPresetOnExternalConnect: DisplayWarmPreset? = nil,
        autoRebalanceOnTopologyChange: Bool = false,
        meetingShieldEnabled: Bool = false,
        meetingAppBundleIDs: [String] = Self.defaultMeetingBundleIDs,
        ultradianCoachEnabled: Bool = false,
        continuousWorkThresholdMinutes: Int = Self.defaultUltradianThresholdMinutes,
        idleResetMinutes: Int = Self.defaultIdleResetMinutes
    ) {
        self.schemaVersion = schemaVersion
        self.applyWarmPresetOnExternalConnect = applyWarmPresetOnExternalConnect
        self.autoRebalanceOnTopologyChange = autoRebalanceOnTopologyChange
        self.meetingShieldEnabled = meetingShieldEnabled
        self.meetingAppBundleIDs = Self.sanitizeBundleIDs(meetingAppBundleIDs)
        self.ultradianCoachEnabled = ultradianCoachEnabled
        self.continuousWorkThresholdMinutes = Self.clampUltradianThreshold(continuousWorkThresholdMinutes)
        self.idleResetMinutes = Self.clampIdleResetMinutes(idleResetMinutes)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case applyWarmPresetOnExternalConnect
        case autoRebalanceOnTopologyChange
        case meetingShieldEnabled
        case meetingAppBundleIDs
        case ultradianCoachEnabled
        case continuousWorkThresholdMinutes
        case idleResetMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        let applyWarmPreset = try c.decodeIfPresent(DisplayWarmPreset.self, forKey: .applyWarmPresetOnExternalConnect)
        let autoRebalance = try c.decodeIfPresent(Bool.self, forKey: .autoRebalanceOnTopologyChange) ?? false
        let meetingShieldEnabled = try c.decodeIfPresent(Bool.self, forKey: .meetingShieldEnabled) ?? false
        let meetingAppBundleIDs = try c.decodeIfPresent([String].self, forKey: .meetingAppBundleIDs) ?? Self.defaultMeetingBundleIDs
        let ultradianCoachEnabled = try c.decodeIfPresent(Bool.self, forKey: .ultradianCoachEnabled) ?? false
        let thresholdMinutes = try c.decodeIfPresent(Int.self, forKey: .continuousWorkThresholdMinutes) ?? Self.defaultUltradianThresholdMinutes
        let idleResetMinutes = try c.decodeIfPresent(Int.self, forKey: .idleResetMinutes) ?? Self.defaultIdleResetMinutes

        self.init(
            schemaVersion: schemaVersion,
            applyWarmPresetOnExternalConnect: applyWarmPreset,
            autoRebalanceOnTopologyChange: autoRebalance,
            meetingShieldEnabled: meetingShieldEnabled,
            meetingAppBundleIDs: meetingAppBundleIDs,
            ultradianCoachEnabled: ultradianCoachEnabled,
            continuousWorkThresholdMinutes: thresholdMinutes,
            idleResetMinutes: idleResetMinutes
        )
    }

    public static func clampUltradianThreshold(_ minutes: Int) -> Int {
        min(max(minUltradianThresholdMinutes, minutes), maxUltradianThresholdMinutes)
    }

    public static func clampIdleResetMinutes(_ minutes: Int) -> Int {
        min(max(minIdleResetMinutes, minutes), maxIdleResetMinutes)
    }

    public static func sanitizeBundleIDs(_ raw: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if seen.insert(lower).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

public struct ContextTriggerLoadResult: Sendable {
    public let value: ContextTriggerConfigurationRecord
    public let quarantinedURL: URL?
    public let warning: String?

    public init(
        value: ContextTriggerConfigurationRecord,
        quarantinedURL: URL? = nil,
        warning: String? = nil
    ) {
        self.value = value
        self.quarantinedURL = quarantinedURL
        self.warning = warning
    }
}

public protocol ContextTriggerStoring: Sendable {
    func loadConfiguration() -> ContextTriggerLoadResult
    func saveConfiguration(_ config: ContextTriggerConfigurationRecord) throws
}

/// Atomic local-only persistence store for `context-triggers.json`.
public struct ContextTriggerStore: ContextTriggerStoring, Sendable {
    public let paths: AppSupportPaths
    private let durableFile: DurableFile

    public init(paths: AppSupportPaths, durableFile: DurableFile = DurableFile()) {
        self.paths = paths
        self.durableFile = durableFile
    }

    public func loadConfiguration() -> ContextTriggerLoadResult {
        do {
            switch try durableFile.readVersionedOrQuarantineWithOutcome(
                ContextTriggerConfigurationRecord.self,
                from: paths.contextTriggersConfigURL
            ) {
            case let .loaded(value):
                return ContextTriggerLoadResult(value: value)
            case .missing:
                return ContextTriggerLoadResult(value: .default)
            case let .quarantined(quarantineURL, reason):
                return ContextTriggerLoadResult(
                    value: .default,
                    quarantinedURL: quarantineURL,
                    warning: "Corrupt context triggers config quarantined: \(reason)"
                )
            }
        } catch {
            return ContextTriggerLoadResult(
                value: .default,
                quarantinedURL: nil,
                warning: error.localizedDescription
            )
        }
    }

    public func saveConfiguration(_ config: ContextTriggerConfigurationRecord) throws {
        try paths.ensureRootDirectoryExists()
        try durableFile.writeAtomically(config, to: paths.contextTriggersConfigURL)
    }
}
