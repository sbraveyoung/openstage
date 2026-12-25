import Darwin
import Foundation
import IOKit

// MARK: - Public DDC/CI Models & Protocol

public struct DisplayBrightnessReading: Sendable, Equatable {
    public let displayKey: String
    public let displayName: String
    public let current: Int
    public let maximum: Int

    public init(displayKey: String, displayName: String, current: Int, maximum: Int) {
        self.displayKey = displayKey
        self.displayName = displayName
        self.maximum = max(1, maximum)
        self.current = min(max(0, current), self.maximum)
    }
}

public enum DisplayDDCStatus: Sendable, Equatable {
    case supported(displays: [DisplayBrightnessReading])
    case unavailableFallbackToSoftware(reason: String)
}

public protocol DisplayBrightnessControlling: Sendable {
    func probeExternalDisplays() async -> DisplayDDCStatus
    func readBrightness(displayKey: String) async -> DisplayBrightnessReading?
    func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool
}

public struct NoOpDisplayBrightnessController: DisplayBrightnessControlling {
    public let status: DisplayDDCStatus

    public init(status: DisplayDDCStatus = .unavailableFallbackToSoftware(reason: "headless")) {
        self.status = status
    }

    public func probeExternalDisplays() async -> DisplayDDCStatus {
        status
    }

    public func readBrightness(displayKey: String) async -> DisplayBrightnessReading? {
        if case let .supported(displays) = status {
            return displays.first { $0.displayKey == displayKey }
        }
        return nil
    }

    public func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool {
        false
    }
}

// MARK: - Pure VESA MCCS DDC/CI Packet Codec (Testable)

public enum DisplayDDCPacketCodec: Sendable {
    public static let i2cSlaveAddress: UInt32 = 0x37
    public static let ddcDataAddress: UInt32 = 0x51
    public static let hostWriteChecksumSeed: UInt8 = 0x6E
    public static let hostReadChecksumSeed: UInt8 = 0x50
    public static let vcpBrightness: UInt8 = 0x10

    public static func buildGetVCPPacket(vcpCode: UInt8) -> [UInt8] {
        let payload: [UInt8] = [0x82, 0x01, vcpCode]
        let checksum = xorChecksum(seed: hostWriteChecksumSeed ^ UInt8(ddcDataAddress), bytes: payload)
        return payload + [checksum]
    }

    public static func buildSetVCPPacket(vcpCode: UInt8, value: Int, maximum: Int) -> [UInt8] {
        let safeMax = max(1, min(65_535, maximum))
        let clamped = min(max(0, value), safeMax)
        let hi = UInt8((clamped >> 8) & 0xFF)
        let lo = UInt8(clamped & 0xFF)
        let payload: [UInt8] = [0x84, 0x03, vcpCode, hi, lo]
        let checksum = xorChecksum(seed: hostWriteChecksumSeed ^ UInt8(ddcDataAddress), bytes: payload)
        return payload + [checksum]
    }

    public static func decodeVCPReply(_ bytes: [UInt8], expectedCode: UInt8) -> (current: Int, maximum: Int)? {
        guard bytes.count >= 11 else { return nil }
        guard bytes[0] == 0x6E, bytes[2] == 0x02, bytes[3] == 0x00, bytes[4] == expectedCode else {
            return nil
        }
        let expectedChecksum = xorChecksum(seed: hostReadChecksumSeed, bytes: Array(bytes[0..<10]))
        guard bytes[10] == expectedChecksum else { return nil }
        let maxValue = (Int(bytes[6]) << 8) | Int(bytes[7])
        let curValue = (Int(bytes[8]) << 8) | Int(bytes[9])
        guard maxValue > 0 else { return nil }
        return (current: min(max(0, curValue), maxValue), maximum: maxValue)
    }

    private static func xorChecksum(seed: UInt8, bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed, ^)
    }
}

// MARK: - Live Apple Silicon IOAVService DDC/CI Bridge (Isolated SPI)

/// Dynamically binds Apple Silicon `IOAVService` DDC/CI symbols via `dlsym` inside `OpenStageSystem`
/// so external displays (e.g., `DELL U2725QE`) can smoothly dim and restore hardware brightness
/// without any third-party SwiftPM dependencies or Homebrew binaries.
public final class LiveDisplayDDCBridge: DisplayBrightnessControlling, @unchecked Sendable {
    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    private typealias IOAVServiceWriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafePointer<UInt8>, UInt32) -> IOReturn
    private typealias IOAVServiceReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn

    private struct ResolvedSymbols: @unchecked Sendable {
        let createWithService: IOAVServiceCreateWithServiceFn?
        let writeI2C: IOAVServiceWriteI2CFn?
        let readI2C: IOAVServiceReadI2CFn?

        var isAvailable: Bool {
            createWithService != nil && writeI2C != nil && readI2C != nil
        }
    }

    private struct ExternalServiceDescriptor: Sendable {
        let key: String
        let name: String
        let registryEntryID: UInt64
    }

    private let queue = DispatchQueue(label: "com.openstage.display-ddc", qos: .utility)
    private let symbols: ResolvedSymbols
    private let interPacketDelayMs: UInt32
    private let maxRetries: Int

    public init(interPacketDelayMs: UInt32 = 45, maxRetries: Int = 3) {
        self.interPacketDelayMs = max(40, interPacketDelayMs)
        self.maxRetries = max(1, min(5, maxRetries))
        self.symbols = Self.resolveSymbols()
    }

    public func probeExternalDisplays() async -> DisplayDDCStatus {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard symbols.isAvailable else {
                    continuation.resume(returning: .unavailableFallbackToSoftware(reason: "IOAVService symbols unavailable"))
                    return
                }
                let descriptors = Self.enumerateExternalAVServices()
                guard !descriptors.isEmpty else {
                    continuation.resume(returning: .unavailableFallbackToSoftware(reason: "No external DCPAVServiceProxy found"))
                    return
                }
                var readings: [DisplayBrightnessReading] = []
                for descriptor in descriptors {
                    if let reading = self.readBrightnessSync(descriptor: descriptor) {
                        readings.append(reading)
                    }
                }
                if readings.isEmpty {
                    continuation.resume(returning: .unavailableFallbackToSoftware(reason: "External display did not answer DDC/CI (check OSD: Others -> DDC/CI = On)"))
                } else {
                    continuation.resume(returning: .supported(displays: readings))
                }
            }
        }
    }

    public func readBrightness(displayKey: String) async -> DisplayBrightnessReading? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard symbols.isAvailable else {
                    continuation.resume(returning: nil)
                    return
                }
                let descriptors = Self.enumerateExternalAVServices()
                guard let descriptor = descriptors.first(where: { $0.key == displayKey }) ?? (displayKey == "external-primary" ? descriptors.first : nil) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: self.readBrightnessSync(descriptor: descriptor))
            }
        }
    }

    public func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard symbols.isAvailable else {
                    continuation.resume(returning: false)
                    return
                }
                let descriptors = Self.enumerateExternalAVServices()
                guard let descriptor = descriptors.first(where: { $0.key == displayKey }) ?? (displayKey == "external-primary" ? descriptors.first : nil) else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: self.setBrightnessSync(descriptor: descriptor, value: value, maximum: maximum))
            }
        }
    }

    // MARK: - Private I2C Execution (Background Serial Queue Only)

    private func readBrightnessSync(descriptor: ExternalServiceDescriptor) -> DisplayBrightnessReading? {
        guard let createWithService = symbols.createWithService,
              let writeI2C = symbols.writeI2C,
              let readI2C = symbols.readI2C,
              let ioService = Self.matchingService(registryEntryID: descriptor.registryEntryID) else {
            return nil
        }
        defer { IOObjectRelease(ioService) }
        guard let avService = createWithService(kCFAllocatorDefault, ioService) else {
            return nil
        }
        defer { Unmanaged<AnyObject>.fromOpaque(avService).release() }

        let packet = DisplayDDCPacketCodec.buildGetVCPPacket(vcpCode: DisplayDDCPacketCodec.vcpBrightness)
        for _ in 0..<maxRetries {
            let writeResult = packet.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return writeI2C(
                    avService,
                    DisplayDDCPacketCodec.i2cSlaveAddress,
                    DisplayDDCPacketCodec.ddcDataAddress,
                    base,
                    UInt32(ptr.count)
                )
            }
            guard writeResult == kIOReturnSuccess else {
                usleep(interPacketDelayMs * 1_000)
                continue
            }
            usleep(interPacketDelayMs * 1_000)

            var reply = [UInt8](repeating: 0, count: 11)
            let readResult = reply.withUnsafeMutableBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return readI2C(
                    avService,
                    DisplayDDCPacketCodec.i2cSlaveAddress,
                    0x00,
                    base,
                    UInt32(ptr.count)
                )
            }
            if readResult == kIOReturnSuccess,
               let decoded = DisplayDDCPacketCodec.decodeVCPReply(reply, expectedCode: DisplayDDCPacketCodec.vcpBrightness) {
                return DisplayBrightnessReading(
                    displayKey: descriptor.key,
                    displayName: descriptor.name,
                    current: decoded.current,
                    maximum: decoded.maximum
                )
            }
            usleep(interPacketDelayMs * 1_000)
        }
        return nil
    }

    private func setBrightnessSync(descriptor: ExternalServiceDescriptor, value: Int, maximum: Int) -> Bool {
        guard let createWithService = symbols.createWithService,
              let writeI2C = symbols.writeI2C,
              let ioService = Self.matchingService(registryEntryID: descriptor.registryEntryID) else {
            return false
        }
        defer { IOObjectRelease(ioService) }
        guard let avService = createWithService(kCFAllocatorDefault, ioService) else {
            return false
        }
        defer { Unmanaged<AnyObject>.fromOpaque(avService).release() }

        let packet = DisplayDDCPacketCodec.buildSetVCPPacket(
            vcpCode: DisplayDDCPacketCodec.vcpBrightness,
            value: value,
            maximum: maximum
        )
        for _ in 0..<maxRetries {
            let writeResult = packet.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return writeI2C(
                    avService,
                    DisplayDDCPacketCodec.i2cSlaveAddress,
                    DisplayDDCPacketCodec.ddcDataAddress,
                    base,
                    UInt32(ptr.count)
                )
            }
            usleep(interPacketDelayMs * 1_000)
            if writeResult == kIOReturnSuccess {
                // Confirm via readback when supported; tolerate monitors that take slightly longer to settle.
                if let verified = readBrightnessSync(descriptor: descriptor) {
                    let clamped = min(max(0, value), max(1, maximum))
                    if abs(verified.current - clamped) <= 2 {
                        return true
                    }
                    continue
                }
                return true
            }
        }
        return false
    }

    // MARK: - Dynamic Symbol & IORegistry Discovery

    private static func resolveSymbols() -> ResolvedSymbols {
        let searchHandles: [UnsafeMutableRawPointer?] = [
            UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
            dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL),
            dlopen("/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_LOCAL)
        ]

        func lookup<T>(_ name: String) -> T? {
            for handle in searchHandles {
                guard let handle else { continue }
                if let ptr = dlsym(handle, name) {
                    return unsafeBitCast(ptr, to: T.self)
                }
            }
            return nil
        }

        return ResolvedSymbols(
            createWithService: lookup("IOAVServiceCreateWithService"),
            writeI2C: lookup("IOAVServiceWriteI2C"),
            readI2C: lookup("IOAVServiceReadI2C")
        )
    }

    private static func enumerateExternalAVServices() -> [ExternalServiceDescriptor] {
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [ExternalServiceDescriptor] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let location = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                  location == "External" else {
                continue
            }
            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &entryID)
            let displayAttrs = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            let productAttrs = displayAttrs?["ProductAttributes"] as? [String: Any]
            let productName = (productAttrs?["ProductName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (productName?.isEmpty == false ? productName! : "External Display")
            results.append(
                ExternalServiceDescriptor(
                    key: "dcp-\(entryID)",
                    name: name,
                    registryEntryID: entryID
                )
            )
        }
        return results
    }

    private static func matchingService(registryEntryID: UInt64) -> io_service_t? {
        guard let matching = IORegistryEntryIDMatching(registryEntryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        return service == 0 ? nil : service
    }
}
