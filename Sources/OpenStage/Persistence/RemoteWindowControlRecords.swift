import Foundation

/// Quality preset for single-window phone remote streaming (`data-model.md`).
public enum RemoteVideoQualityPreset: String, Codable, Sendable, CaseIterable, Identifiable, Equatable {
    case auto
    case crisp
    case dataSaver

    public var id: String { rawValue }

    public var maxEdgePx: Int {
        switch self {
        case .auto: return 1280
        case .crisp: return 1600
        case .dataSaver: return 960
        }
    }

    public var targetFPS: Int {
        switch self {
        case .auto: return 30
        case .crisp: return 30
        case .dataSaver: return 15
        }
    }

    public var targetBitrateKbps: Int {
        switch self {
        case .auto: return 2500
        case .crisp: return 4000
        case .dataSaver: return 800
        }
    }

    public var jpegFallbackFPS: Int {
        switch self {
        case .auto: return 3
        case .crisp: return 4
        case .dataSaver: return 2
        }
    }
}

/// Dynamic quality tier used by `.auto` adaptive backoff (`data-model.md`).
public enum RemoteAdaptiveQualityTier: String, Codable, Sendable, CaseIterable, Equatable {
    case high
    case medium
    case low

    public func resolvedMaxEdgePx(for preset: RemoteVideoQualityPreset) -> Int {
        guard preset == .auto else { return preset.maxEdgePx }
        switch self {
        case .high: return 1280
        case .medium: return 960
        case .low: return 720
        }
    }

    public func resolvedTargetFPS(for preset: RemoteVideoQualityPreset) -> Int {
        guard preset == .auto else { return preset.targetFPS }
        switch self {
        case .high: return 30
        case .medium: return 15
        case .low: return 10
        }
    }

    public func resolvedBitrateKbps(for preset: RemoteVideoQualityPreset) -> Int {
        guard preset == .auto else { return preset.targetBitrateKbps }
        switch self {
        case .high: return 2500
        case .medium: return 1200
        case .low: return 600
        }
    }

    public var steppedDown: RemoteAdaptiveQualityTier {
        switch self {
        case .high: return .medium
        case .medium, .low: return .low
        }
    }

    public var steppedUp: RemoteAdaptiveQualityTier {
        switch self {
        case .high, .medium: return .high
        case .low: return .medium
        }
    }
}

/// Persisted non-secret configuration for single-window phone remote control.
/// Strictly excludes PINs, hashes, signing keys, and session cookies.
public struct RemoteWindowControlConfigRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1
    public static let defaultPort: UInt16 = 18451
    public static let minPort: UInt16 = 1024
    public static let maxPort: UInt16 = 65500
    public static let defaultServiceName: String = "winremote"
    public static let minIdleTimeoutMinutes: Int = 1
    public static let maxIdleTimeoutMinutes: Int = 60
    public static let maxExcludedBundleIDs: Int = 100

    public var schemaVersion: Int
    public var enabled: Bool
    public var preferredPort: UInt16
    public var registerWithDevgate: Bool
    public var serviceName: String
    public var idleTimeoutMinutes: Int
    public var qualityPreset: RemoteVideoQualityPreset
    public var allowInputControl: Bool
    public var excludedBundleIDs: [String]

    public static let `default` = RemoteWindowControlConfigRecord()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case enabled
        case preferredPort
        case registerWithDevgate
        case serviceName
        case idleTimeoutMinutes
        case qualityPreset
        case allowInputControl
        case excludedBundleIDs
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        enabled: Bool = false,
        preferredPort: UInt16 = Self.defaultPort,
        registerWithDevgate: Bool = true,
        serviceName: String = Self.defaultServiceName,
        idleTimeoutMinutes: Int = 15,
        qualityPreset: RemoteVideoQualityPreset = .auto,
        allowInputControl: Bool = true,
        excludedBundleIDs: [String] = []
    ) {
        self.schemaVersion = max(1, schemaVersion)
        self.enabled = enabled
        self.preferredPort = min(max(Self.minPort, preferredPort), Self.maxPort)
        self.registerWithDevgate = registerWithDevgate
        self.serviceName = Self.sanitizeServiceName(serviceName)
        self.idleTimeoutMinutes = min(max(Self.minIdleTimeoutMinutes, idleTimeoutMinutes), Self.maxIdleTimeoutMinutes)
        self.qualityPreset = qualityPreset
        self.allowInputControl = allowInputControl
        self.excludedBundleIDs = Self.sanitizeExcludedBundleIDs(excludedBundleIDs)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.schemaVersion = max(1, rawVersion)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawPort = try c.decodeIfPresent(UInt16.self, forKey: .preferredPort) ?? Self.defaultPort
        self.preferredPort = min(max(Self.minPort, rawPort), Self.maxPort)
        self.registerWithDevgate = try c.decodeIfPresent(Bool.self, forKey: .registerWithDevgate) ?? true
        let rawServiceName = try c.decodeIfPresent(String.self, forKey: .serviceName) ?? Self.defaultServiceName
        self.serviceName = Self.sanitizeServiceName(rawServiceName)
        let rawIdle = try c.decodeIfPresent(Int.self, forKey: .idleTimeoutMinutes) ?? 15
        self.idleTimeoutMinutes = min(max(Self.minIdleTimeoutMinutes, rawIdle), Self.maxIdleTimeoutMinutes)
        let rawPreset = try c.decodeIfPresent(String.self, forKey: .qualityPreset)
        self.qualityPreset = rawPreset.flatMap(RemoteVideoQualityPreset.init(rawValue:)) ?? .auto
        self.allowInputControl = try c.decodeIfPresent(Bool.self, forKey: .allowInputControl) ?? true
        let rawExcluded = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        self.excludedBundleIDs = Self.sanitizeExcludedBundleIDs(rawExcluded)
    }

    /// Validates `^[a-z0-9][a-z0-9_-]{0,23}$` strictly (rejects leading `-`/`_`, uppercase, spaces, slashes).
    public static func isValidServiceName(_ candidate: String) -> Bool {
        guard (1...24).contains(candidate.count), let first = candidate.first else {
            return false
        }
        let firstIsAlphaNum = (first >= "a" && first <= "z") || (first >= "0" && first <= "9")
        guard firstIsAlphaNum else { return false }
        return candidate.allSatisfy { ch in
            (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "_"
        }
    }

    public static func sanitizeServiceName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidServiceName(trimmed) ? trimmed : defaultServiceName
    }

    public static func sanitizeExcludedBundleIDs(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(raw.count, maxExcludedBundleIDs))
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(trimmed)
            if result.count >= maxExcludedBundleIDs {
                break
            }
        }
        return result
    }
}

public enum RemoteTransportMode: String, Codable, Sendable, Equatable {
    case none
    case h264WebCodecs
    case jpegFallback
}

public enum RemoteSessionPhase: Sendable, Equatable {
    case disabled
    case ready
    case streaming
    case viewOnly
    case paused(reason: String)
    case curfewLocked
    case failed(reason: String)
}

public struct RemoteSessionStatus: Sendable, Equatable {
    public var phase: RemoteSessionPhase
    public var listeningPort: UInt16?
    public var localURL: URL?
    public var privateURL: URL?
    public var warning: String?
    public var activeWindowID: UInt32?
    public var activeAppName: String?
    public var isInteractive: Bool
    public var isPhoneFitActive: Bool
    public var transportMode: RemoteTransportMode
    public var connectedSince: Date?
    public var lastHeartbeatAt: Date?

    public init(
        phase: RemoteSessionPhase = .disabled,
        listeningPort: UInt16? = nil,
        localURL: URL? = nil,
        privateURL: URL? = nil,
        warning: String? = nil,
        activeWindowID: UInt32? = nil,
        activeAppName: String? = nil,
        isInteractive: Bool = false,
        isPhoneFitActive: Bool = false,
        transportMode: RemoteTransportMode = .none,
        connectedSince: Date? = nil,
        lastHeartbeatAt: Date? = nil
    ) {
        self.phase = phase
        self.listeningPort = listeningPort
        self.localURL = localURL
        self.privateURL = privateURL
        self.warning = warning
        self.activeWindowID = activeWindowID
        self.activeAppName = activeAppName
        self.isInteractive = isInteractive
        self.isPhoneFitActive = isPhoneFitActive
        self.transportMode = transportMode
        self.connectedSince = connectedSince
        self.lastHeartbeatAt = lastHeartbeatAt
    }

    public static let disabled = RemoteSessionStatus()
}

/// Minimal privacy-scoped window metadata exposed exclusively to authenticated sessions.
public struct EligibleWindowDescriptor: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32 { windowID }
    public let windowID: UInt32
    public let appName: String
    public let title: String
    public let width: Int
    public let height: Int
    public let aspectRatio: Double
    public let isFrontmost: Bool

    public init(
        windowID: UInt32,
        appName: String,
        title: String,
        width: Int,
        height: Int,
        isFrontmost: Bool = false
    ) {
        self.windowID = windowID
        self.appName = String(appName.prefix(64))
        self.title = String(title.prefix(80))
        let safeW = max(1, width)
        let safeH = max(1, height)
        self.width = safeW
        self.height = safeH
        self.aspectRatio = Double(safeW) / Double(safeH)
        self.isFrontmost = isFrontmost
    }
}

/// Curfew & Stage lock policy projected from `DailyRhythmManager` to the remote server.
public struct RemoteCurfewLockState: Codable, Sendable, Equatable {
    public var isLocked: Bool
    public var phaseLabelZH: String
    public var phaseLabelEN: String
    public var endsAtISO8601: String?
    public var lockedStageIDs: Set<UUID>

    public init(
        isLocked: Bool = false,
        phaseLabelZH: String = "",
        phaseLabelEN: String = "",
        endsAtISO8601: String? = nil,
        lockedStageIDs: Set<UUID> = []
    ) {
        self.isLocked = isLocked
        self.phaseLabelZH = phaseLabelZH
        self.phaseLabelEN = phaseLabelEN
        self.endsAtISO8601 = endsAtISO8601
        self.lockedStageIDs = lockedStageIDs
    }

    public static let unlocked = RemoteCurfewLockState()
}

/// Outcome of a one-way Phone -> Mac clipboard image push (`Wave C`).
public enum RemoteClipboardImagePushOutcome: Sendable, Equatable {
    case accepted
    case curfewLocked(RemoteCurfewLockState)
    case forbidden(reason: String)
    case invalidImage
    case payloadTooLarge
}
