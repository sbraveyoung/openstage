import CoreGraphics
import Darwin
import Foundation
import os

/// Raw `MTPoint` struct matching `MultitouchSupport.framework` (`{ float x; float y; }`).
@frozen
public struct MTPointRaw: Sendable, Equatable {
    public var x: Float
    public var y: Float

    public init(x: Float = 0, y: Float = 0) {
        self.x = x
        self.y = y
    }
}

/// Raw `MTVector` struct matching `MultitouchSupport.framework` (`{ MTPoint pos; MTPoint vel; }`).
@frozen
public struct MTVectorRaw: Sendable, Equatable {
    public var position: MTPointRaw
    public var velocity: MTPointRaw

    public init(position: MTPointRaw = MTPointRaw(), velocity: MTPointRaw = MTPointRaw()) {
        self.position = position
        self.velocity = velocity
    }
}

/// Verified 96-byte `arm64` `MTTouch` C struct layout from `MultitouchSupport.framework`.
/// Fields are read directly from callback memory to avoid Swift `SIMD2<Float>` HFA ABI mismatches.
@frozen
public struct MTTouchRaw: Sendable, Equatable {
    public var frame: Int32              // offset 0
    public var timestamp: Double         // offset 8
    public var identifier: Int32         // offset 16
    public var state: Int32              // offset 20
    public var fingerID: Int32           // offset 24
    public var handID: Int32             // offset 28
    public var normalized: MTVectorRaw   // offset 32
    public var size: Float               // offset 48
    public var zero1: Int32              // offset 52
    public var angle: Float              // offset 56
    public var majorAxis: Float          // offset 60
    public var minorAxis: Float          // offset 64
    public var absolute: MTVectorRaw     // offset 68
    public var zero2: Int32              // offset 84
    public var zero3: Int32              // offset 88
    public var zDensity: Float           // offset 92

    public init(
        frame: Int32 = 0,
        timestamp: Double = 0,
        identifier: Int32 = 0,
        state: Int32 = 0,
        fingerID: Int32 = 0,
        handID: Int32 = 0,
        normalized: MTVectorRaw = MTVectorRaw(),
        size: Float = 0,
        zero1: Int32 = 0,
        angle: Float = 0,
        majorAxis: Float = 0,
        minorAxis: Float = 0,
        absolute: MTVectorRaw = MTVectorRaw(),
        zero2: Int32 = 0,
        zero3: Int32 = 0,
        zDensity: Float = 0
    ) {
        self.frame = frame
        self.timestamp = timestamp
        self.identifier = identifier
        self.state = state
        self.fingerID = fingerID
        self.handID = handID
        self.normalized = normalized
        self.size = size
        self.zero1 = zero1
        self.angle = angle
        self.majorAxis = majorAxis
        self.minorAxis = minorAxis
        self.absolute = absolute
        self.zero2 = zero2
        self.zero3 = zero3
        self.zDensity = zDensity
    }
}

/// Touch lifecycle phase mapped from `MTTouch.state`.
public enum MultitouchContactPhase: Int32, Codable, Sendable, Equatable {
    case notTracking = 0
    case startInRange = 1
    case hoverInRange = 2
    case makeTouch = 3
    case touching = 4
    case breakTouch = 5
    case lingerInRange = 6
    case outOfRange = 7

    public var isTouchingSurface: Bool {
        self == .makeTouch || self == .touching
    }

    public var isRelease: Bool {
        self == .breakTouch || self == .outOfRange || self == .notTracking
    }
}

/// Pure Swift representation of a single trackpad finger contact.
public struct MultitouchContact: Sendable, Equatable {
    public let id: Int32
    public let phase: MultitouchContactPhase
    public let normalizedPosition: CGPoint
    public let velocity: CGPoint
    public let size: Float
    public let angle: Float
    public let majorAxis: Float
    public let minorAxis: Float

    public init(
        id: Int32,
        phase: MultitouchContactPhase,
        normalizedPosition: CGPoint,
        velocity: CGPoint = .zero,
        size: Float = 1.0,
        angle: Float = 0,
        majorAxis: Float = 8.0,
        minorAxis: Float = 6.0
    ) {
        self.id = id
        self.phase = phase
        self.normalizedPosition = normalizedPosition
        self.velocity = velocity
        self.size = size
        self.angle = angle
        self.majorAxis = majorAxis
        self.minorAxis = minorAxis
    }

    public init(raw: MTTouchRaw) {
        self.id = raw.identifier
        self.phase = MultitouchContactPhase(rawValue: raw.state) ?? .notTracking
        self.normalizedPosition = CGPoint(
            x: CGFloat(raw.normalized.position.x),
            y: CGFloat(raw.normalized.position.y)
        )
        self.velocity = CGPoint(
            x: CGFloat(raw.normalized.velocity.x),
            y: CGFloat(raw.normalized.velocity.y)
        )
        self.size = raw.size
        self.angle = raw.angle
        self.majorAxis = raw.majorAxis
        self.minorAxis = raw.minorAxis
    }
}

/// Pure Swift frame snapshot emitted by `MultitouchFrameProviding`.
public struct MultitouchFrame: Sendable, Equatable {
    public let deviceID: UInt64
    public let timestamp: TimeInterval
    public let contacts: [MultitouchContact]
    public let isForceClick: Bool

    public init(
        deviceID: UInt64 = 0,
        timestamp: TimeInterval,
        contacts: [MultitouchContact],
        isForceClick: Bool = false
    ) {
        self.deviceID = deviceID
        self.timestamp = timestamp
        self.contacts = contacts
        self.isForceClick = isForceClick
    }
}

public typealias MultitouchFrameHandler = @Sendable (MultitouchFrame) -> Void

public enum MultitouchBridgeError: Error, Sendable, Equatable, LocalizedError {
    case frameworkUnavailable
    case missingRequiredSymbols

    public var errorDescription: String? {
        switch self {
        case .frameworkUnavailable:
            return "MultitouchSupport.framework could not be loaded."
        case .missingRequiredSymbols:
            return "Required MultitouchSupport.framework symbols were not found."
        }
    }
}

/// Protocol abstracting `MultitouchSupport.framework` contact frame delivery for deterministic testing.
public protocol MultitouchFrameProviding: Sendable {
    var isFrameworkAvailable: Bool { get }
    @discardableResult
    func startMonitoring(handler: @escaping MultitouchFrameHandler) throws -> Int
    func stopMonitoring()
    func activeDeviceCount() -> Int
    @discardableResult
    func refreshDevices() -> Int
}

private struct SendableMTDeviceRef: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let deviceID: UInt64
}

/// Dynamic `dlopen`/`dlsym` bridge to Apple's `MultitouchSupport.framework`.
public final class LiveMultitouchSupportBridge: MultitouchFrameProviding, @unchecked Sendable {
    public static let frameworkPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias MTDeviceCreateDefaultFn = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias MTContactFrameCallbackWithRefconFn = @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeRawPointer?,
        Int32,
        Double,
        Int32,
        UnsafeMutableRawPointer?
    ) -> Int32
    private typealias MTContactFrameCallbackFn = @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeRawPointer?,
        Int32,
        Double,
        Int32
    ) -> Int32
    private typealias MTRegisterWithRefconFn = @convention(c) (
        UnsafeMutableRawPointer?,
        MTContactFrameCallbackWithRefconFn,
        UnsafeMutableRawPointer?
    ) -> Void
    private typealias MTRegisterFn = @convention(c) (
        UnsafeMutableRawPointer?,
        MTContactFrameCallbackFn
    ) -> Void
    private typealias MTUnregisterFn = @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeMutableRawPointer?
    ) -> Void
    private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias MTDeviceGetDeviceIDFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt64>?) -> Int32

    private struct ResolvedSymbols: @unchecked Sendable {
        let handle: UnsafeMutableRawPointer?
        let createList: MTDeviceCreateListFn?
        let createDefault: MTDeviceCreateDefaultFn?
        let registerWithRefcon: MTRegisterWithRefconFn?
        let registerLegacy: MTRegisterFn?
        let unregister: MTUnregisterFn?
        let deviceStart: MTDeviceStartFn?
        let deviceStop: MTDeviceStopFn?
        let getDeviceID: MTDeviceGetDeviceIDFn?

        var hasRequiredFunctions: Bool {
            handle != nil
                && (createList != nil || createDefault != nil)
                && (registerWithRefcon != nil || registerLegacy != nil)
                && unregister != nil
                && deviceStart != nil
                && deviceStop != nil
        }
    }

    private struct State {
        var handler: MultitouchFrameHandler?
        var attachedDevices: [SendableMTDeviceRef] = []
        var isMonitoring: Bool = false
    }

    private let symbols: ResolvedSymbols
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let lifecycleLock = NSLock()
    private let callbackToken: UInt

    public init(frameworkPath: String = LiveMultitouchSupportBridge.frameworkPath) {
        let handle = dlopen(frameworkPath, RTLD_LAZY)
        func resolve<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle, let sym = dlsym(handle, name) else { return nil }
            return unsafeBitCast(sym, to: type)
        }

        self.symbols = ResolvedSymbols(
            handle: handle,
            createList: resolve("MTDeviceCreateList", as: MTDeviceCreateListFn.self),
            createDefault: resolve("MTDeviceCreateDefault", as: MTDeviceCreateDefaultFn.self),
            registerWithRefcon: resolve("MTRegisterContactFrameCallbackWithRefcon", as: MTRegisterWithRefconFn.self),
            registerLegacy: resolve("MTRegisterContactFrameCallback", as: MTRegisterFn.self),
            unregister: resolve("MTUnregisterContactFrameCallback", as: MTUnregisterFn.self),
            deviceStart: resolve("MTDeviceStart", as: MTDeviceStartFn.self),
            deviceStop: resolve("MTDeviceStop", as: MTDeviceStopFn.self),
            getDeviceID: resolve("MTDeviceGetDeviceID", as: MTDeviceGetDeviceIDFn.self)
        )
        self.callbackToken = MultitouchBridgeCallbackRegistry.allocateToken()
        MultitouchBridgeCallbackRegistry.bind(self, to: self.callbackToken)
    }

    deinit {
        MultitouchBridgeCallbackRegistry.unregister(callbackToken)
        stopMonitoring()
    }

    public var isFrameworkAvailable: Bool {
        symbols.hasRequiredFunctions
    }

    @discardableResult
    public func startMonitoring(handler: @escaping MultitouchFrameHandler) throws -> Int {
        guard symbols.handle != nil else {
            throw MultitouchBridgeError.frameworkUnavailable
        }
        guard symbols.hasRequiredFunctions else {
            throw MultitouchBridgeError.missingRequiredSymbols
        }

        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        stopMonitoringLocked()
        lock.withLock { state in
            state.handler = handler
            state.isMonitoring = true
        }

        let count = attachCurrentDevices()
        OpenStageLog.input.info("MultitouchSupportBridge started monitoring (devices=\(count)).")
        return count
    }

    public func stopMonitoring() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stopMonitoringLocked()
    }

    private func stopMonitoringLocked() {
        let devicesToDetach = lock.withLock { state -> [SendableMTDeviceRef] in
            let existing = state.attachedDevices
            state.attachedDevices.removeAll()
            state.handler = nil
            state.isMonitoring = false
            return existing
        }
        detachDevices(devicesToDetach)
    }

    public func activeDeviceCount() -> Int {
        lock.withLock { $0.attachedDevices.count }
    }

    @discardableResult
    public func refreshDevices() -> Int {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        let shouldReattach = lock.withLock { $0.isMonitoring }
        guard shouldReattach else { return 0 }

        let oldDevices = lock.withLock { state -> [SendableMTDeviceRef] in
            let existing = state.attachedDevices
            state.attachedDevices.removeAll()
            return existing
        }
        detachDevices(oldDevices)
        return attachCurrentDevices()
    }

    private func attachCurrentDevices() -> Int {
        let discovered = discoverDevices()
        guard !discovered.isEmpty else { return 0 }

        let refcon = UnsafeMutableRawPointer(bitPattern: callbackToken)
        var attached: [SendableMTDeviceRef] = []

        for device in discovered {
            if let registerWithRefcon = symbols.registerWithRefcon {
                registerWithRefcon(device.pointer, multitouchContactFrameCallbackWithRefcon, refcon)
            } else if let registerLegacy = symbols.registerLegacy {
                LegacyMultitouchBridgeRegistry.setFallbackTarget(self)
                registerLegacy(device.pointer, multitouchLegacyContactFrameCallback)
            }
            let status = symbols.deviceStart?(device.pointer, 0) ?? -1
            if status == 0 {
                attached.append(device)
            } else {
                let cbPtr = symbols.registerWithRefcon != nil
                    ? unsafeBitCast(multitouchContactFrameCallbackWithRefcon as MTContactFrameCallbackWithRefconFn, to: UnsafeMutableRawPointer.self)
                    : unsafeBitCast(multitouchLegacyContactFrameCallback as MTContactFrameCallbackFn, to: UnsafeMutableRawPointer.self)
                symbols.unregister?(device.pointer, cbPtr)
                Unmanaged<AnyObject>.fromOpaque(device.pointer).release()
            }
        }

        let finalAttached = attached
        let stillMonitoring = lock.withLock { state -> Bool in
            guard state.isMonitoring else { return false }
            state.attachedDevices = finalAttached
            return true
        }
        if !stillMonitoring {
            detachDevices(finalAttached)
            return 0
        }
        return finalAttached.count
    }

    private func detachDevices(_ devices: [SendableMTDeviceRef]) {
        guard !devices.isEmpty else { return }
        let cbPtr = symbols.registerWithRefcon != nil
            ? unsafeBitCast(multitouchContactFrameCallbackWithRefcon as MTContactFrameCallbackWithRefconFn, to: UnsafeMutableRawPointer.self)
            : unsafeBitCast(multitouchLegacyContactFrameCallback as MTContactFrameCallbackFn, to: UnsafeMutableRawPointer.self)

        for device in devices {
            // Unregister callback BEFORE stopping device to avoid in-flight use-after-free.
            symbols.unregister?(device.pointer, cbPtr)
            _ = symbols.deviceStop?(device.pointer)
            Unmanaged<AnyObject>.fromOpaque(device.pointer).release()
        }
    }

    private func discoverDevices() -> [SendableMTDeviceRef] {
        var result: [SendableMTDeviceRef] = []

        if let createList = symbols.createList, let unmanagedArray = createList() {
            let array = unmanagedArray.takeRetainedValue()
            let count = CFArrayGetCount(array)
            for idx in 0..<count {
                if let rawPtr = CFArrayGetValueAtIndex(array, idx) {
                    let mutablePtr = UnsafeMutableRawPointer(mutating: rawPtr)
                    _ = Unmanaged<AnyObject>.fromOpaque(mutablePtr).retain()
                    let deviceID = resolveDeviceID(mutablePtr)
                    result.append(SendableMTDeviceRef(pointer: mutablePtr, deviceID: deviceID))
                }
            }
        } else if let createDefault = symbols.createDefault, let rawPtr = createDefault() {
            let deviceID = resolveDeviceID(rawPtr)
            result.append(SendableMTDeviceRef(pointer: rawPtr, deviceID: deviceID))
        }

        return result
    }

    private func resolveDeviceID(_ devicePtr: UnsafeMutableRawPointer) -> UInt64 {
        var deviceID: UInt64 = 0
        if let getID = symbols.getDeviceID, getID(devicePtr, &deviceID) == 0 {
            return deviceID
        }
        return UInt64(UInt(bitPattern: devicePtr))
    }

    fileprivate func handleRawFrame(
        devicePtr: UnsafeMutableRawPointer?,
        touchesPtr: UnsafeRawPointer?,
        touchCount: Int32,
        timestamp: Double,
        frameNumber: Int32
    ) {
        let handler = lock.withLock { $0.handler }
        guard let handler else { return }

        let count = max(0, Int(touchCount))
        var contacts: [MultitouchContact] = []
        if count > 0, let touchesPtr {
            contacts.reserveCapacity(count)
            let stride = MemoryLayout<MTTouchRaw>.stride
            for index in 0..<count {
                let rawTouch = touchesPtr.loadUnaligned(fromByteOffset: index * stride, as: MTTouchRaw.self)
                contacts.append(MultitouchContact(raw: rawTouch))
            }
        }

        let deviceID = devicePtr.map { resolveDeviceID($0) } ?? UInt64(frameNumber)
        let frame = MultitouchFrame(
            deviceID: deviceID,
            timestamp: timestamp,
            contacts: contacts,
            isForceClick: false
        )
        handler(frame)
    }
}

private final class WeakMultitouchBridgeBox: @unchecked Sendable {
    weak var target: LiveMultitouchSupportBridge?
    init(_ target: LiveMultitouchSupportBridge? = nil) {
        self.target = target
    }
}

private enum MultitouchBridgeCallbackRegistry {
    private struct State {
        var nextToken: UInt = 1
        var bridges: [UInt: WeakMultitouchBridgeBox] = [:]
    }

    private static let lock = OSAllocatedUnfairLock(initialState: State())

    static func allocateToken() -> UInt {
        lock.withLock { state in
            let token = state.nextToken
            state.nextToken &+= 1
            if state.nextToken == 0 { state.nextToken = 1 }
            return token
        }
    }

    static func bind(_ bridge: LiveMultitouchSupportBridge, to token: UInt) {
        let box = WeakMultitouchBridgeBox(bridge)
        lock.withLock { $0.bridges[token] = box }
    }

    static func unregister(_ token: UInt) {
        lock.withLock { _ = $0.bridges.removeValue(forKey: token) }
    }

    static func bridge(for token: UInt) -> LiveMultitouchSupportBridge? {
        lock.withLock { $0.bridges[token]?.target }
    }
}

private enum LegacyMultitouchBridgeRegistry {
    private static let lock = OSAllocatedUnfairLock<WeakMultitouchBridgeBox>(initialState: WeakMultitouchBridgeBox())

    static func setFallbackTarget(_ bridge: LiveMultitouchSupportBridge) {
        lock.withLock { $0.target = bridge }
    }

    static func currentTarget() -> LiveMultitouchSupportBridge? {
        lock.withLock { $0.target }
    }
}

private func multitouchContactFrameCallbackWithRefcon(
    device: UnsafeMutableRawPointer?,
    touches: UnsafeRawPointer?,
    numTouches: Int32,
    timestamp: Double,
    frame: Int32,
    refcon: UnsafeMutableRawPointer?
) -> Int32 {
    guard let refcon else { return 0 }
    let token = UInt(bitPattern: refcon)
    guard let bridge = MultitouchBridgeCallbackRegistry.bridge(for: token) else { return 0 }
    bridge.handleRawFrame(
        devicePtr: device,
        touchesPtr: touches,
        touchCount: numTouches,
        timestamp: timestamp,
        frameNumber: frame
    )
    return 0
}

private func multitouchLegacyContactFrameCallback(
    device: UnsafeMutableRawPointer?,
    touches: UnsafeRawPointer?,
    numTouches: Int32,
    timestamp: Double,
    frame: Int32
) -> Int32 {
    LegacyMultitouchBridgeRegistry.currentTarget()?.handleRawFrame(
        devicePtr: device,
        touchesPtr: touches,
        touchCount: numTouches,
        timestamp: timestamp,
        frameNumber: frame
    )
    return 0
}
