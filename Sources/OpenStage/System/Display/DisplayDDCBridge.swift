import Darwin
import Foundation
import IOKit
import os

// MARK: - Public DDC/CI Models & Protocols

public enum DisplayVCPFeature: UInt8, Sendable, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case speakerVolume = 0x62
    case inputSource = 0x60
}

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

public protocol DisplayHardwareControlling: DisplayBrightnessControlling, Sendable {
    func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading?
    func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool
    func setInputSource(displayKey: String, code: UInt16) async -> Bool
}

public struct NoOpDisplayBrightnessController: DisplayHardwareControlling {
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

    public func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading? {
        guard feature == .brightness else { return nil }
        return await readBrightness(displayKey: displayKey)
    }

    public func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool {
        false
    }

    public func setInputSource(displayKey: String, code: UInt16) async -> Bool {
        false
    }
}

// MARK: - 120ms Trailing Write Debouncer (Serial Background Queue)

/// Coalesces rapid DDC/CI writes per `(displayKey, feature)` with a trailing debounce window
/// on a serial background queue so slider drags never flood I2C or block `@MainActor`.
public final class DisplayDDCWriteDebouncer: @unchecked Sendable {
    public struct WriteKey: Hashable, Sendable {
        public let displayKey: String
        public let feature: DisplayVCPFeature

        public init(displayKey: String, feature: DisplayVCPFeature) {
            self.displayKey = displayKey
            self.feature = feature
        }
    }

    private struct WorkItemBox: @unchecked Sendable {
        let item: DispatchWorkItem
    }

    private struct PendingEntry: @unchecked Sendable {
        var generation: UInt64 = 0
        var value: Int = 0
        var maximum: Int = 100
        var operation: (@Sendable (Int, Int) -> Bool)?
        var workItem: WorkItemBox?
        var continuations: [CheckedContinuation<Bool, Never>] = []
    }

    private let queue: DispatchQueue
    public let debounceMilliseconds: Int
    private let lock = OSAllocatedUnfairLock<[WriteKey: PendingEntry]>(initialState: [:])

    public init(
        queue: DispatchQueue = DispatchQueue(label: "com.openstage.display-ddc.debounce", qos: .utility),
        debounceMilliseconds: Int = 120
    ) {
        self.queue = queue
        self.debounceMilliseconds = max(0, debounceMilliseconds)
    }

    deinit {
        let orphaned = lock.withLock { state -> [PendingEntry] in
            let values = Array(state.values)
            state.removeAll()
            return values
        }
        for entry in orphaned {
            entry.workItem?.item.cancel()
            for continuation in entry.continuations {
                continuation.resume(returning: false)
            }
        }
    }

    public func enqueue(
        displayKey: String,
        feature: DisplayVCPFeature,
        value: Int,
        maximum: Int,
        operation: @escaping @Sendable (Int, Int) -> Bool
    ) async -> Bool {
        let key = WriteKey(displayKey: displayKey, feature: feature)
        let delayMs = debounceMilliseconds
        return await withCheckedContinuation { continuation in
            let (previousBox, nextBox) = lock.withLock { state -> (WorkItemBox?, WorkItemBox) in
                var entry = state[key] ?? PendingEntry()
                let oldWork = entry.workItem
                entry.generation &+= 1
                let expectedGeneration = entry.generation
                entry.value = value
                entry.maximum = maximum
                entry.operation = operation
                entry.continuations.append(continuation)

                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let batch = self.lock.withLock { inner -> (Int, Int, (@Sendable (Int, Int) -> Bool)?, [CheckedContinuation<Bool, Never>])? in
                        guard let current = inner[key], current.generation == expectedGeneration else {
                            return nil
                        }
                        inner.removeValue(forKey: key)
                        return (current.value, current.maximum, current.operation, current.continuations)
                    }
                    guard let batch else { return }
                    let result = batch.2?(batch.0, batch.1) ?? false
                    for waiter in batch.3 {
                        waiter.resume(returning: result)
                    }
                }
                let boxed = WorkItemBox(item: workItem)
                entry.workItem = boxed
                state[key] = entry
                return (oldWork, boxed)
            }
            previousBox?.item.cancel()
            if delayMs <= 0 {
                queue.async(execute: nextBox.item)
            } else {
                queue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: nextBox.item)
            }
        }
    }

    public func cancelAll() {
        let active = lock.withLock { state -> [PendingEntry] in
            let values = Array(state.values)
            state.removeAll()
            return values
        }
        for entry in active {
            entry.workItem?.item.cancel()
            for waiter in entry.continuations {
                waiter.resume(returning: false)
            }
        }
    }
}

// MARK: - Injectable Recording / Mock Hardware Controller for Deterministic Tests

public struct RecordedDisplayDDCWrite: Sendable, Equatable {
    public let displayKey: String
    public let feature: DisplayVCPFeature
    public let value: Int
    public let maximum: Int
    public let executedOnMainThread: Bool

    public init(
        displayKey: String,
        feature: DisplayVCPFeature,
        value: Int,
        maximum: Int,
        executedOnMainThread: Bool
    ) {
        self.displayKey = displayKey
        self.feature = feature
        self.value = value
        self.maximum = maximum
        self.executedOnMainThread = executedOnMainThread
    }
}

/// Thread-safe injectable `DisplayHardwareControlling` test double sharing the exact
/// `DisplayDDCWriteDebouncer` trailing-write semantics used by `LiveDisplayDDCBridge`.
public final class RecordingDisplayHardwareController: DisplayHardwareControlling, @unchecked Sendable {
    private struct State: Sendable {
        var displays: [String: DisplayBrightnessReading]
        var valuesByDisplayAndFeature: [String: [DisplayVCPFeature: (current: Int, maximum: Int)]]
        var writes: [RecordedDisplayDDCWrite] = []
        var writeShouldSucceed: Bool = true
        var unavailableReason: String?
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let debouncer: DisplayDDCWriteDebouncer

    public init(
        initialReadings: [String: DisplayBrightnessReading] = [:],
        initialFeatureValues: [String: [DisplayVCPFeature: (current: Int, maximum: Int)]] = [:],
        debounceMilliseconds: Int = 120,
        unavailableReason: String? = nil
    ) {
        var initialValues: [String: [DisplayVCPFeature: (current: Int, maximum: Int)]] = [:]
        for (key, reading) in initialReadings {
            var defaults: [DisplayVCPFeature: (current: Int, maximum: Int)] = [
                .brightness: (reading.current, reading.maximum),
                .contrast: (75, 100),
                .speakerVolume: (50, 100),
                .inputSource: (0x1B, 0xFFFF)
            ]
            if let overrides = initialFeatureValues[key] {
                for (feature, pair) in overrides {
                    defaults[feature] = pair
                }
            }
            initialValues[key] = defaults
        }
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                displays: initialReadings,
                valuesByDisplayAndFeature: initialValues,
                unavailableReason: unavailableReason
            )
        )
        self.debouncer = DisplayDDCWriteDebouncer(
            queue: DispatchQueue(label: "com.openstage.display-ddc.recording", qos: .utility),
            debounceMilliseconds: debounceMilliseconds
        )
    }

    public var recordedWrites: [RecordedDisplayDDCWrite] {
        lock.withLock { $0.writes }
    }

    public func setWriteShouldSucceed(_ succeed: Bool) {
        lock.withLock { $0.writeShouldSucceed = succeed }
    }

    public func probeExternalDisplays() async -> DisplayDDCStatus {
        lock.withLock { state in
            if let reason = state.unavailableReason {
                return .unavailableFallbackToSoftware(reason: reason)
            }
            let list = state.displays.values.sorted { $0.displayKey < $1.displayKey }
            guard !list.isEmpty else {
                return .unavailableFallbackToSoftware(reason: "no displays")
            }
            return .supported(displays: list)
        }
    }

    public func readBrightness(displayKey: String) async -> DisplayBrightnessReading? {
        await readFeature(.brightness, displayKey: displayKey)
    }

    public func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool {
        await setFeature(.brightness, displayKey: displayKey, value: value, maximum: maximum)
    }

    public func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading? {
        lock.withLock { state in
            guard state.unavailableReason == nil,
                  let base = state.displays[displayKey],
                  let pair = state.valuesByDisplayAndFeature[displayKey]?[feature] else {
                return nil
            }
            return DisplayBrightnessReading(
                displayKey: base.displayKey,
                displayName: base.displayName,
                current: pair.current,
                maximum: pair.maximum
            )
        }
    }

    public func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool {
        await debouncer.enqueue(
            displayKey: displayKey,
            feature: feature,
            value: value,
            maximum: maximum
        ) { [lock] latestValue, latestMax in
            let onMain = Thread.isMainThread
            return lock.withLock { state in
                guard state.unavailableReason == nil, state.writeShouldSucceed else {
                    return false
                }
                let safeMax = max(1, latestMax)
                let clamped = min(max(0, latestValue), safeMax)
                state.writes.append(
                    RecordedDisplayDDCWrite(
                        displayKey: displayKey,
                        feature: feature,
                        value: clamped,
                        maximum: safeMax,
                        executedOnMainThread: onMain
                    )
                )
                state.valuesByDisplayAndFeature[displayKey, default: [:]][feature] = (clamped, safeMax)
                if feature == .brightness, let existing = state.displays[displayKey] {
                    state.displays[displayKey] = DisplayBrightnessReading(
                        displayKey: existing.displayKey,
                        displayName: existing.displayName,
                        current: clamped,
                        maximum: safeMax
                    )
                }
                return true
            }
        }
    }

    public func setInputSource(displayKey: String, code: UInt16) async -> Bool {
        await setFeature(.inputSource, displayKey: displayKey, value: Int(code), maximum: 0xFFFF)
    }
}

// MARK: - Pure VESA MCCS DDC/CI Packet Codec (Testable)

public enum DisplayDDCPacketCodec: Sendable {
    public static let i2cSlaveAddress: UInt32 = 0x37
    public static let ddcDataAddress: UInt32 = 0x51
    public static let hostWriteChecksumSeed: UInt8 = 0x6E
    public static let hostReadChecksumSeed: UInt8 = 0x50
    public static let vcpBrightness: UInt8 = DisplayVCPFeature.brightness.rawValue
    public static let vcpContrast: UInt8 = DisplayVCPFeature.contrast.rawValue
    public static let vcpSpeakerVolume: UInt8 = DisplayVCPFeature.speakerVolume.rawValue
    public static let vcpInputSource: UInt8 = DisplayVCPFeature.inputSource.rawValue

    public static func buildGetVCPPacket(vcpCode: UInt8) -> [UInt8] {
        let payload: [UInt8] = [0x82, 0x01, vcpCode]
        let checksum = xorChecksum(seed: hostWriteChecksumSeed ^ UInt8(ddcDataAddress), bytes: payload)
        return payload + [checksum]
    }

    public static func buildGetVCPPacket(feature: DisplayVCPFeature) -> [UInt8] {
        buildGetVCPPacket(vcpCode: feature.rawValue)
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

    public static func buildSetVCPPacket(feature: DisplayVCPFeature, value: Int, maximum: Int = 100) -> [UInt8] {
        buildSetVCPPacket(vcpCode: feature.rawValue, value: value, maximum: maximum)
    }

    public static func buildSetInputSourcePacket(code: UInt16) -> [UInt8] {
        buildSetVCPPacket(vcpCode: vcpInputSource, value: Int(code), maximum: 0xFFFF)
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
        if expectedCode == vcpInputSource {
            // VCP 0x60 is Non-Continuous (NC): monitors may return MH/ML=0x0000 or flag bits in SH.
            let sl = curValue & 0xFF
            return (current: sl, maximum: max(maxValue, sl, 1))
        }
        guard maxValue > 0 else { return nil }
        return (current: min(max(0, curValue), maxValue), maximum: maxValue)
    }

    public static func decodeVCPInputSourceReply(_ bytes: [UInt8]) -> UInt16? {
        guard let decoded = decodeVCPReply(bytes, expectedCode: vcpInputSource) else { return nil }
        return UInt16(clamping: decoded.current)
    }

    public static func decodeVCPReply(_ bytes: [UInt8], expectedFeature: DisplayVCPFeature) -> (current: Int, maximum: Int)? {
        decodeVCPReply(bytes, expectedCode: expectedFeature.rawValue)
    }

    private static func xorChecksum(seed: UInt8, bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed, ^)
    }
}

// MARK: - Live Apple Silicon IOAVService DDC/CI Bridge (Isolated SPI)

/// Dynamically binds Apple Silicon `IOAVService` DDC/CI symbols via `dlsym` inside `OpenStageSystem`
/// so external displays (e.g., `DELL U2725QE`) can smoothly adjust hardware brightness, contrast,
/// speaker volume, and video input source without any third-party SwiftPM dependencies.
public final class LiveDisplayDDCBridge: DisplayHardwareControlling, @unchecked Sendable {
    public static let defaultWriteDebounceMilliseconds: Int = 120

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
    private let debouncer: DisplayDDCWriteDebouncer
    private let symbols: ResolvedSymbols
    private let interPacketDelayMs: UInt32
    private let maxRetries: Int

    public init(
        interPacketDelayMs: UInt32 = 45,
        maxRetries: Int = 3,
        writeDebounceMilliseconds: Int = LiveDisplayDDCBridge.defaultWriteDebounceMilliseconds
    ) {
        self.interPacketDelayMs = max(40, interPacketDelayMs)
        self.maxRetries = max(1, min(5, maxRetries))
        self.symbols = Self.resolveSymbols()
        self.debouncer = DisplayDDCWriteDebouncer(
            queue: queue,
            debounceMilliseconds: writeDebounceMilliseconds
        )
    }

    deinit {
        debouncer.cancelAll()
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
                    if let reading = self.readFeatureSync(descriptor: descriptor, feature: .brightness) {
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
        await readFeature(.brightness, displayKey: displayKey)
    }

    public func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool {
        await setFeature(.brightness, displayKey: displayKey, value: value, maximum: maximum)
    }

    public func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard symbols.isAvailable else {
                    continuation.resume(returning: nil)
                    return
                }
                let descriptors = Self.enumerateExternalAVServices()
                guard let descriptor = Self.resolveDescriptor(for: displayKey, in: descriptors) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: self.readFeatureSync(descriptor: descriptor, feature: feature))
            }
        }
    }

    public func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool {
        await debouncer.enqueue(
            displayKey: displayKey,
            feature: feature,
            value: value,
            maximum: maximum
        ) { [weak self] latestValue, latestMax in
            guard let self, self.symbols.isAvailable else { return false }
            let descriptors = Self.enumerateExternalAVServices()
            guard let descriptor = Self.resolveDescriptor(for: displayKey, in: descriptors) else {
                return false
            }
            return self.setFeatureSync(
                descriptor: descriptor,
                feature: feature,
                value: latestValue,
                maximum: latestMax
            )
        }
    }

    public func setInputSource(displayKey: String, code: UInt16) async -> Bool {
        await setFeature(.inputSource, displayKey: displayKey, value: Int(code), maximum: 0xFFFF)
    }

    // MARK: - Private I2C Execution (Background Serial Queue Only)

    private static func resolveDescriptor(
        for displayKey: String,
        in descriptors: [ExternalServiceDescriptor]
    ) -> ExternalServiceDescriptor? {
        if let exact = descriptors.first(where: { $0.key == displayKey }) {
            return exact
        }
        if displayKey == "external-primary" {
            return descriptors.first
        }
        return descriptors.first(where: { $0.name.caseInsensitiveCompare(displayKey) == .orderedSame })
    }

    private func readFeatureSync(
        descriptor: ExternalServiceDescriptor,
        feature: DisplayVCPFeature
    ) -> DisplayBrightnessReading? {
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

        let packet = DisplayDDCPacketCodec.buildGetVCPPacket(feature: feature)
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
               let decoded = DisplayDDCPacketCodec.decodeVCPReply(reply, expectedFeature: feature) {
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

    private func setFeatureSync(
        descriptor: ExternalServiceDescriptor,
        feature: DisplayVCPFeature,
        value: Int,
        maximum: Int
    ) -> Bool {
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
            feature: feature,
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
                if feature == .inputSource {
                    return true
                }
                if let verified = readFeatureSync(descriptor: descriptor, feature: feature) {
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
