import OpenStagePersistence
import ColorSync
import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics

/// Reads hardware vendor/model/serial metadata for a `CGDirectDisplayID`.
public protocol DisplayHardwareSerialReading: Sendable {
    func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint
}

/// Reads display hardware identifiers using CoreGraphics and IOKit (`kIOMainPortDefault`),
/// avoiding deprecated `CGDisplayIOServicePort` and `kIOMasterPortDefault`.
public struct LiveDisplayHardwareSerialReader: DisplayHardwareSerialReading, Sendable {
    public init() {}

    public func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
        let uuidString: String
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            uuidString = (CFUUIDCreateString(nil, cfUUID) as String?) ?? "display-\(displayID)"
        } else {
            uuidString = "display-\(displayID)"
        }

        let rawVendor = CGDisplayVendorNumber(displayID)
        let vendorID: UInt32? = (rawVendor == 0 || rawVendor == UInt32(kDisplayVendorIDUnknown)) ? nil : rawVendor

        let rawModel = CGDisplayModelNumber(displayID)
        let modelID: UInt32? = rawModel == 0 ? nil : rawModel

        let rawSerial = CGDisplaySerialNumber(displayID)
        let numericSerial: UInt32? = rawSerial == 0 ? nil : rawSerial

        let hardwareSerial = Self.readIOKitSerial(
            vendorID: vendorID,
            modelID: modelID,
            numericSerial: numericSerial
        ) ?? numericSerial.map(String.init)

        return DisplayFingerprint(
            displayUUID: uuidString,
            hardwareSerial: hardwareSerial,
            vendorID: vendorID,
            modelID: modelID
        )
    }

    private static func readIOKitSerial(
        vendorID: UInt32?,
        modelID: UInt32?,
        numericSerial: UInt32?
    ) -> String? {
        if let serial = readFromIODisplayConnect(
            targetVendor: vendorID,
            targetModel: modelID,
            targetNumericSerial: numericSerial
        ) {
            return serial
        }

        for serviceClass in ["AppleCLCD2", "IOMobileFramebuffer", "DCPAVServiceProxy"] {
            if let serial = readFromAppleSiliconService(
                serviceClass: serviceClass,
                targetVendor: vendorID,
                targetModel: modelID,
                targetNumericSerial: numericSerial
            ) {
                return serial
            }
        }

        return nil
    }

    private static func readFromIODisplayConnect(
        targetVendor: UInt32?,
        targetModel: UInt32?,
        targetNumericSerial: UInt32?
    ) -> String? {
        guard let matching = IOServiceMatching("IODisplayConnect") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let info = IODisplayCreateInfoDictionary(
                service,
                IOOptionBits(kIODisplayOnlyPreferredName)
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            if let serial = extractSerial(
                fromIODisplayInfo: info,
                targetVendor: targetVendor,
                targetModel: targetModel,
                targetNumericSerial: targetNumericSerial
            ) {
                return serial
            }
        }
        return nil
    }

    private static func readFromAppleSiliconService(
        serviceClass: String,
        targetVendor: UInt32?,
        targetModel: UInt32?,
        targetNumericSerial: UInt32?
    ) -> String? {
        guard let matching = IOServiceMatching(serviceClass) else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var cfProperties: Unmanaged<CFMutableDictionary>?
            let kr = IORegistryEntryCreateCFProperties(service, &cfProperties, kCFAllocatorDefault, 0)
            guard kr == KERN_SUCCESS, let props = cfProperties?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            if let serial = extractSerial(
                fromAppleSiliconProperties: props,
                targetVendor: targetVendor,
                targetModel: targetModel,
                targetNumericSerial: targetNumericSerial
            ) {
                return serial
            }
        }
        return nil
    }

    /// Pure parser for `IODisplayCreateInfoDictionary` payloads, exposed for deterministic unit tests.
    public static func extractSerial(
        fromIODisplayInfo info: [String: Any],
        targetVendor: UInt32?,
        targetModel: UInt32?,
        targetNumericSerial: UInt32?
    ) -> String? {
        let vendor = unsignedUInt32(info[kDisplayVendorID])
        let model = unsignedUInt32(info[kDisplayProductID])
        let numeric = unsignedUInt32(info[kDisplaySerialNumber])

        if let targetVendor, let vendor, vendor != targetVendor {
            return nil
        }
        if let targetModel, let model, model != targetModel {
            return nil
        }
        if let targetNumericSerial, let numeric, numeric != 0, numeric != targetNumericSerial {
            return nil
        }

        if let serialString = info[kDisplaySerialString] as? String {
            let trimmed = serialString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let numeric, numeric != 0 {
            return String(numeric)
        }
        return nil
    }

    /// Pure parser for Apple Silicon `DisplayAttributes` registry dictionaries, exposed for unit tests.
    public static func extractSerial(
        fromAppleSiliconProperties properties: [String: Any],
        targetVendor: UInt32?,
        targetModel: UInt32?,
        targetNumericSerial: UInt32? = nil
    ) -> String? {
        guard let displayAttributes = properties["DisplayAttributes"] as? [String: Any],
              let productAttributes = displayAttributes["ProductAttributes"] as? [String: Any] else {
            return nil
        }

        let vendor = unsignedUInt32(productAttributes["LegacyManufacturerID"])
        let model = unsignedUInt32(productAttributes["ProductID"])
        let numeric = unsignedUInt32(productAttributes["SerialNumber"])

        if let targetVendor, let vendor, vendor != targetVendor {
            return nil
        }
        if let targetModel, let model, model != targetModel {
            return nil
        }
        if let targetNumericSerial, let numeric, numeric != 0, numeric != targetNumericSerial {
            return nil
        }

        if let alphanumeric = productAttributes["AlphanumericSerialNumber"] as? String {
            let trimmed = alphanumeric.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let numeric, numeric != 0 {
            return String(numeric)
        }
        return nil
    }

    private static func unsignedUInt32(_ value: Any?) -> UInt32? {
        switch value {
        case let number as UInt32:
            return number
        case let number as Int:
            return number >= 0 ? UInt32(exactly: number) : nil
        case let number as NSNumber:
            return number.int64Value >= 0 ? UInt32(exactly: number.int64Value) : nil
        default:
            return nil
        }
    }
}
