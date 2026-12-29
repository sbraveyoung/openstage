import Foundation

/// The three primary window management modes supported per stage.
public enum DefaultWindowMode: String, Codable, Sendable, CaseIterable, Hashable {
    case native
    case bentoBox
    case tabbedLayout
}

/// Strategy used to hide outgoing Stage windows when private SkyLight Spaces are blocked.
public enum StageWindowHideStrategy: String, Codable, Sendable, CaseIterable, Hashable {
    case appHide
    case edgePark
}

/// Strongly-typed identifier for a Stage.
public struct StageID: Hashable, Codable, Sendable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public init(_ uuid: UUID) {
        self.rawValue = uuid
    }

    public var description: String {
        rawValue.uuidString
    }
}

/// Strongly-typed identifier matching macOS `CGWindowID` (`UInt32`).
public struct WindowID: Hashable, Codable, Sendable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ id: UInt32) {
        self.rawValue = id
    }

    public var description: String {
        String(rawValue)
    }
}

/// Hardware-backed display fingerprint used to maintain stable monitor identity across sleep/wake and ports.
public struct DisplayFingerprint: Hashable, Codable, Sendable {
    public let displayUUID: String
    public let hardwareSerial: String?
    public let vendorID: UInt32?
    public let modelID: UInt32?
    /// Stable key preferring vendor:model:serial when a hardware serial is available, falling back to `displayUUID`.
    public let stableKey: String

    private enum CodingKeys: String, CodingKey {
        case displayUUID
        case hardwareSerial
        case vendorID
        case modelID
    }

    public init(
        displayUUID: String,
        hardwareSerial: String? = nil,
        vendorID: UInt32? = nil,
        modelID: UInt32? = nil
    ) {
        self.displayUUID = displayUUID
        let trimmedSerial = hardwareSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSerial = (trimmedSerial?.isEmpty == false) ? trimmedSerial : nil
        self.hardwareSerial = normalizedSerial
        self.vendorID = vendorID
        self.modelID = modelID
        if let normalizedSerial {
            self.stableKey = "\(Self.hex4(vendorID)):\(Self.hex4(modelID)):\(normalizedSerial)"
        } else {
            self.stableKey = displayUUID
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let displayUUID = try container.decode(String.self, forKey: .displayUUID)
        let hardwareSerial = try container.decodeIfPresent(String.self, forKey: .hardwareSerial)
        let vendorID = try container.decodeIfPresent(UInt32.self, forKey: .vendorID)
        let modelID = try container.decodeIfPresent(UInt32.self, forKey: .modelID)
        self.init(
            displayUUID: displayUUID,
            hardwareSerial: hardwareSerial,
            vendorID: vendorID,
            modelID: modelID
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displayUUID, forKey: .displayUUID)
        try container.encodeIfPresent(hardwareSerial, forKey: .hardwareSerial)
        try container.encodeIfPresent(vendorID, forKey: .vendorID)
        try container.encodeIfPresent(modelID, forKey: .modelID)
    }

    private static func hex4(_ value: UInt32?) -> String {
        guard let value else { return "0000" }
        let raw = String(value, radix: 16, uppercase: false)
        if raw.count >= 4 {
            return raw
        }
        return String(repeating: "0", count: 4 - raw.count) + raw
    }
}
