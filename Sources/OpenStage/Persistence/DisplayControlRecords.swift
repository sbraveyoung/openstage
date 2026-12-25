import Foundation

// MARK: - Feature 005 Wave 2: External Display Control Persistence Records

/// Selectable warm eye-care tone presets composited via click-through overlay layers.
public enum DisplayWarmPreset: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case daylight
    case eveningWarm
    case nightCandle

    public var id: String { rawValue }

    /// Recommended software dimming opacity (`0.0...0.75`) paired with the preset.
    public var softwareDimOpacity: Double {
        switch self {
        case .daylight: return 0.0
        case .eveningWarm: return 0.12
        case .nightCandle: return 0.35
        }
    }

    /// Warm amber tint opacity (`0.0...0.55`) paired with the preset.
    public var warmTintOpacity: Double {
        switch self {
        case .daylight: return 0.0
        case .eveningWarm: return 0.22
        case .nightCandle: return 0.42
        }
    }

    public var localizationKey: String {
        switch self {
        case .daylight: return "display_control.warm_preset.daylight"
        case .eveningWarm: return "display_control.warm_preset.evening_warm"
        case .nightCandle: return "display_control.warm_preset.night_candle"
        }
    }
}

/// Standard VESA MCCS VCP `0x60` video input source preset codes.
public enum DisplayInputSourcePreset: UInt16, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case usbC = 0x1B

    public var id: UInt16 { rawValue }

    public var localizationKey: String {
        switch self {
        case .hdmi1: return "display_control.input.hdmi1"
        case .hdmi2: return "display_control.input.hdmi2"
        case .displayPort1: return "display_control.input.dp1"
        case .displayPort2: return "display_control.input.dp2"
        case .usbC: return "display_control.input.usbc"
        }
    }
}

/// Saved or enumerable logical display resolution & HiDPI scaling preset.
public struct DisplayResolutionPresetRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var displayKey: String
    public var label: String
    public var logicalWidth: Int
    public var logicalHeight: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRateHz: Double
    public var isHiDPI: Bool

    public var id: String {
        "\(displayKey)-\(logicalWidth)x\(logicalHeight)-\(pixelWidth)x\(pixelHeight)-\(Int(refreshRateHz.rounded()))-\(isHiDPI ? 1 : 0)"
    }

    /// Canonical mode identity matching logical/pixel geometry, HiDPI flag, and rounded refresh rate
    /// so fractional Hz variants (e.g. 59.94Hz vs 60Hz, 119.88Hz vs 120Hz) align cleanly in UI pickers.
    public func matchesModeIdentity(_ other: DisplayResolutionPresetRecord) -> Bool {
        id == other.id
    }

    public var scaleFactor: Double {
        guard logicalWidth > 0 else { return 1.0 }
        return Double(pixelWidth) / Double(logicalWidth)
    }

    public init(
        displayKey: String,
        label: String,
        logicalWidth: Int,
        logicalHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRateHz: Double,
        isHiDPI: Bool
    ) {
        let safeLogicalW = max(320, logicalWidth)
        let safeLogicalH = max(200, logicalHeight)
        let safePixelW = max(safeLogicalW, pixelWidth)
        let safePixelH = max(safeLogicalH, pixelHeight)
        let safeHz = refreshRateHz.isFinite ? max(0.0, refreshRateHz) : 0.0

        self.displayKey = displayKey
        self.label = label
        self.logicalWidth = safeLogicalW
        self.logicalHeight = safeLogicalH
        self.pixelWidth = safePixelW
        self.pixelHeight = safePixelH
        self.refreshRateHz = safeHz
        self.isHiDPI = isHiDPI
    }

    private enum CodingKeys: String, CodingKey {
        case displayKey
        case label
        case logicalWidth
        case logicalHeight
        case pixelWidth
        case pixelHeight
        case refreshRateHz
        case isHiDPI
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let displayKey = try c.decodeIfPresent(String.self, forKey: .displayKey) ?? ""
        let logicalWidth = try c.decodeIfPresent(Int.self, forKey: .logicalWidth) ?? 1920
        let logicalHeight = try c.decodeIfPresent(Int.self, forKey: .logicalHeight) ?? 1080
        let pixelWidth = try c.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? logicalWidth
        let pixelHeight = try c.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? logicalHeight
        let refreshRateHz = try c.decodeIfPresent(Double.self, forKey: .refreshRateHz) ?? 60.0
        let isHiDPI = try c.decodeIfPresent(Bool.self, forKey: .isHiDPI) ?? (pixelWidth > logicalWidth)
        let defaultLabel = Self.makeLabel(
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            refreshRateHz: refreshRateHz,
            isHiDPI: isHiDPI
        )
        let label = try c.decodeIfPresent(String.self, forKey: .label) ?? defaultLabel
        self.init(
            displayKey: displayKey,
            label: label,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            refreshRateHz: refreshRateHz,
            isHiDPI: isHiDPI
        )
    }

    public static func makeLabel(
        logicalWidth: Int,
        logicalHeight: Int,
        refreshRateHz: Double,
        isHiDPI: Bool
    ) -> String {
        var parts = ["\(logicalWidth)×\(logicalHeight)"]
        if isHiDPI {
            parts.append("HiDPI")
        }
        let roundedHz = Int(refreshRateHz.rounded())
        if roundedHz > 0 {
            parts.append("\(roundedHz)Hz")
        }
        return parts.joined(separator: " ")
    }
}

/// Saved relative display origin & preferred resolution preset restored on monitor reconnect.
public struct SavedDisplayArrangementRecord: Codable, Sendable, Equatable {
    public var displayKey: String
    public var originX: Int
    public var originY: Int
    public var preferredResolution: DisplayResolutionPresetRecord?
    public var updatedAt: Date

    public init(
        displayKey: String,
        originX: Int,
        originY: Int,
        preferredResolution: DisplayResolutionPresetRecord? = nil,
        updatedAt: Date = Date()
    ) {
        self.displayKey = displayKey
        self.originX = originX
        self.originY = originY
        self.preferredResolution = preferredResolution
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case displayKey
        case originX
        case originY
        case preferredResolution
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let displayKey = try c.decodeIfPresent(String.self, forKey: .displayKey) ?? ""
        let originX = try c.decodeIfPresent(Int.self, forKey: .originX) ?? 0
        let originY = try c.decodeIfPresent(Int.self, forKey: .originY) ?? 0
        let preferredResolution = try c.decodeIfPresent(DisplayResolutionPresetRecord.self, forKey: .preferredResolution)
        let updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.init(
            displayKey: displayKey,
            originX: originX,
            originY: originY,
            preferredResolution: preferredResolution,
            updatedAt: updatedAt
        )
    }
}

/// Per-display external hardware & software eye-care preferences with deterministic clamping.
public struct PerDisplayControlPreferenceRecord: Codable, Sendable, Equatable {
    public static let maxSoftwareDimOpacity: Double = 0.75
    public static let maxWarmTintOpacity: Double = 0.55

    public var displayKey: String
    public var softwareDimOpacity: Double {
        didSet {
            softwareDimOpacity = Self.clampOpacity(softwareDimOpacity, max: Self.maxSoftwareDimOpacity)
        }
    }
    public var warmPreset: DisplayWarmPreset
    public var warmTintOpacity: Double {
        didSet {
            warmTintOpacity = Self.clampOpacity(warmTintOpacity, max: Self.maxWarmTintOpacity)
        }
    }
    public var lastKnownContrast: Int? {
        didSet {
            lastKnownContrast = lastKnownContrast.map { min(max(0, $0), 100) }
        }
    }
    public var lastKnownVolume: Int? {
        didSet {
            lastKnownVolume = lastKnownVolume.map { min(max(0, $0), 100) }
        }
    }
    public var lastInputSourceCode: UInt16?

    public init(
        displayKey: String,
        softwareDimOpacity: Double = 0.0,
        warmPreset: DisplayWarmPreset = .daylight,
        warmTintOpacity: Double? = nil,
        lastKnownContrast: Int? = nil,
        lastKnownVolume: Int? = nil,
        lastInputSourceCode: UInt16? = nil
    ) {
        self.displayKey = displayKey
        self.softwareDimOpacity = Self.clampOpacity(softwareDimOpacity, max: Self.maxSoftwareDimOpacity)
        self.warmPreset = warmPreset
        self.warmTintOpacity = Self.clampOpacity(warmTintOpacity ?? warmPreset.warmTintOpacity, max: Self.maxWarmTintOpacity)
        self.lastKnownContrast = lastKnownContrast.map { min(max(0, $0), 100) }
        self.lastKnownVolume = lastKnownVolume.map { min(max(0, $0), 100) }
        self.lastInputSourceCode = lastInputSourceCode
    }

    private enum CodingKeys: String, CodingKey {
        case displayKey
        case softwareDimOpacity
        case warmPreset
        case warmTintOpacity
        case lastKnownContrast
        case lastKnownVolume
        case lastInputSourceCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let displayKey = try c.decodeIfPresent(String.self, forKey: .displayKey) ?? ""
        let warmPreset = try c.decodeIfPresent(DisplayWarmPreset.self, forKey: .warmPreset) ?? .daylight
        let softwareDimOpacity = try c.decodeIfPresent(Double.self, forKey: .softwareDimOpacity) ?? 0.0
        let warmTintOpacity = try c.decodeIfPresent(Double.self, forKey: .warmTintOpacity) ?? warmPreset.warmTintOpacity
        let lastKnownContrast = try c.decodeIfPresent(Int.self, forKey: .lastKnownContrast)
        let lastKnownVolume = try c.decodeIfPresent(Int.self, forKey: .lastKnownVolume)
        let lastInputSourceCode = try c.decodeIfPresent(UInt16.self, forKey: .lastInputSourceCode)
        self.init(
            displayKey: displayKey,
            softwareDimOpacity: softwareDimOpacity,
            warmPreset: warmPreset,
            warmTintOpacity: warmTintOpacity,
            lastKnownContrast: lastKnownContrast,
            lastKnownVolume: lastKnownVolume,
            lastInputSourceCode: lastInputSourceCode
        )
    }

    public mutating func applyWarmPreset(_ preset: DisplayWarmPreset) {
        warmPreset = preset
        warmTintOpacity = preset.warmTintOpacity
        softwareDimOpacity = preset.softwareDimOpacity
    }

    public static func clampOpacity(_ value: Double, max upperBound: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(0.0, value), upperBound)
    }
}

/// Root persisted configuration stored in `display-control-config.json`.
public struct DisplayControlConfigurationRecord: SchemaVersioned, Equatable {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var nativeKeyTakeoverEnabled: Bool
    public var restoreLayoutOnReconnect: Bool
    public var perDisplayPreferences: [String: PerDisplayControlPreferenceRecord]
    public var savedArrangements: [String: SavedDisplayArrangementRecord]

    public static let `default` = DisplayControlConfigurationRecord()

    public init(
        schemaVersion: Int = currentSchemaVersion,
        nativeKeyTakeoverEnabled: Bool = false,
        restoreLayoutOnReconnect: Bool = true,
        perDisplayPreferences: [String: PerDisplayControlPreferenceRecord] = [:],
        savedArrangements: [String: SavedDisplayArrangementRecord] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.nativeKeyTakeoverEnabled = nativeKeyTakeoverEnabled
        self.restoreLayoutOnReconnect = restoreLayoutOnReconnect
        self.perDisplayPreferences = perDisplayPreferences
        self.savedArrangements = savedArrangements
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case nativeKeyTakeoverEnabled
        case restoreLayoutOnReconnect
        case perDisplayPreferences
        case savedArrangements
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        let nativeKeyTakeoverEnabled = try c.decodeIfPresent(Bool.self, forKey: .nativeKeyTakeoverEnabled) ?? false
        let restoreLayoutOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .restoreLayoutOnReconnect) ?? true
        let perDisplayPreferences = try c.decodeIfPresent([String: PerDisplayControlPreferenceRecord].self, forKey: .perDisplayPreferences) ?? [:]
        let savedArrangements = try c.decodeIfPresent([String: SavedDisplayArrangementRecord].self, forKey: .savedArrangements) ?? [:]
        self.init(
            schemaVersion: schemaVersion,
            nativeKeyTakeoverEnabled: nativeKeyTakeoverEnabled,
            restoreLayoutOnReconnect: restoreLayoutOnReconnect,
            perDisplayPreferences: perDisplayPreferences,
            savedArrangements: savedArrangements
        )
    }

    public func preference(forDisplayKey displayKey: String) -> PerDisplayControlPreferenceRecord {
        perDisplayPreferences[displayKey] ?? PerDisplayControlPreferenceRecord(displayKey: displayKey)
    }
}
