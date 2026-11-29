import Foundation

/// The three primary window management modes supported per stage.
public enum DefaultWindowMode: String, Codable, Sendable, CaseIterable, Hashable {
    case native
    case bentoBox
    case tabbedLayout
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

    public init(
        displayUUID: String,
        hardwareSerial: String? = nil,
        vendorID: UInt32? = nil,
        modelID: UInt32? = nil
    ) {
        self.displayUUID = displayUUID
        let trimmedSerial = hardwareSerial?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hardwareSerial = (trimmedSerial?.isEmpty == false) ? trimmedSerial : nil
        self.vendorID = vendorID
        self.modelID = modelID
    }

    /// Stable key preferring vendor:model:serial when a hardware serial is available, falling back to `displayUUID`.
    public var stableKey: String {
        if let hardwareSerial, !hardwareSerial.isEmpty {
            let vendor = vendorID.map { String(format: "%04x", $0) } ?? "0000"
            let model = modelID.map { String(format: "%04x", $0) } ?? "0000"
            return "\(vendor):\(model):\(hardwareSerial)"
        }
        return displayUUID
    }
}
