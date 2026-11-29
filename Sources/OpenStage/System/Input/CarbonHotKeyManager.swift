@preconcurrency import Carbon.HIToolbox
import Foundation
import os

/// Opaque token identifying a registered Carbon global hotkey.
public struct RegisteredHotKeyToken: Hashable, Codable, Sendable {
    public let id: UInt32

    public init(id: UInt32) {
        self.id = id
    }
}

public enum CarbonHotKeyError: Error, Sendable, Equatable, LocalizedError {
    case duplicateHotKeyID(UInt32)
    case installEventHandlerFailed(OSStatus)
    case registerHotKeyFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .duplicateHotKeyID(id):
            return "Carbon hotkey ID \(id) is already registered."
        case let .installEventHandlerFailed(status):
            return "InstallEventHandler failed with OSStatus \(status)."
        case let .registerHotKeyFailed(status):
            return "RegisterEventHotKey failed with OSStatus \(status)."
        }
    }
}

/// Protocol abstracting Carbon `RegisterEventHotKey` / `UnregisterEventHotKey` for deterministic testing.
public protocol CarbonHotKeyRegistering: Sendable {
    func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void)
    @discardableResult
    func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken
    func unregister(id: UInt32)
    func unregisterAll()
}

private struct SendableHotKeyRef: @unchecked Sendable {
    let rawValue: EventHotKeyRef
}

private struct SendableHandlerBox: @unchecked Sendable {
    let handlerRef: EventHandlerRef
    let contextRefcon: UnsafeMutableRawPointer
}

private final class CarbonCallbackContext: @unchecked Sendable {
    weak var owner: CarbonHotKeyManager?

    init(owner: CarbonHotKeyManager) {
        self.owner = owner
    }
}

/// Carbon global hotkey registration manager using `'OSTG'` signature and main-thread HIToolbox safety.
public final class CarbonHotKeyManager: CarbonHotKeyRegistering, @unchecked Sendable {
    /// FourCC `'OSTG'` (`0x4F535447`)
    public static let signature: OSType = 0x4F53_5447

    private struct State {
        var handler: (@Sendable (UInt32) -> Void)?
        var registeredRefs: [UInt32: SendableHotKeyRef] = [:]
        var pendingIDs: Set<UInt32> = []
        var eventHandlerBox: SendableHandlerBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    deinit {
        let (refs, handlerBox) = lock.withLock { state -> ([SendableHotKeyRef], SendableHandlerBox?) in
            let r = Array(state.registeredRefs.values)
            let h = state.eventHandlerBox
            state.registeredRefs.removeAll()
            state.pendingIDs.removeAll()
            state.eventHandlerBox = nil
            state.handler = nil
            return (r, h)
        }
        Self.teardownOnMain(refs: refs, handlerBox: handlerBox)
    }

    public func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
        lock.withLock { $0.handler = handler }
    }

    @discardableResult
    public func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
        let reserved = lock.withLock { state -> Bool in
            if state.registeredRefs[id] != nil || state.pendingIDs.contains(id) {
                return false
            }
            state.pendingIDs.insert(id)
            return true
        }
        guard reserved else {
            throw CarbonHotKeyError.duplicateHotKeyID(id)
        }

        let hotKeyRef: SendableHotKeyRef
        do {
            hotKeyRef = try performOnMainSync {
                try self.ensureEventHandlerInstalledOnMain()
                var ref: EventHotKeyRef?
                let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
                let status = RegisterEventHotKey(
                    UInt32(combo.keyCode),
                    combo.carbonModifiers,
                    hotKeyID,
                    GetApplicationEventTarget(),
                    0,
                    &ref
                )
                guard status == noErr, let ref else {
                    throw CarbonHotKeyError.registerHotKeyFailed(status)
                }
                return SendableHotKeyRef(rawValue: ref)
            }
        } catch {
            lock.withLock { _ = $0.pendingIDs.remove(id) }
            throw error
        }

        let committed = lock.withLock { state -> Bool in
            guard state.pendingIDs.remove(id) != nil, state.registeredRefs[id] == nil else {
                return false
            }
            state.registeredRefs[id] = hotKeyRef
            return true
        }
        if !committed {
            unregisterHotKeyRef(hotKeyRef)
        }
        return RegisteredHotKeyToken(id: id)
    }

    public func unregister(id: UInt32) {
        let removed = lock.withLock { state -> SendableHotKeyRef? in
            state.pendingIDs.remove(id)
            return state.registeredRefs.removeValue(forKey: id)
        }
        guard let removed else { return }
        unregisterHotKeyRef(removed)
    }

    public func unregisterAll() {
        let (refs, handlerBox) = lock.withLock { state -> ([SendableHotKeyRef], SendableHandlerBox?) in
            let r = Array(state.registeredRefs.values)
            let h = state.eventHandlerBox
            state.registeredRefs.removeAll()
            state.pendingIDs.removeAll()
            state.eventHandlerBox = nil
            return (r, h)
        }
        Self.teardownOnMain(refs: refs, handlerBox: handlerBox)
    }

    private static func teardownOnMain(refs: [SendableHotKeyRef], handlerBox: SendableHandlerBox?) {
        guard !refs.isEmpty || handlerBox != nil else { return }
        let teardown: @Sendable () -> Void = {
            for ref in refs {
                UnregisterEventHotKey(ref.rawValue)
            }
            if let handlerBox {
                RemoveEventHandler(handlerBox.handlerRef)
                Unmanaged<CarbonCallbackContext>.fromOpaque(handlerBox.contextRefcon).release()
            }
        }
        if Thread.isMainThread {
            teardown()
        } else {
            DispatchQueue.main.async(execute: teardown)
        }
    }

    private func unregisterHotKeyRef(_ ref: SendableHotKeyRef) {
        if Thread.isMainThread {
            UnregisterEventHotKey(ref.rawValue)
        } else {
            DispatchQueue.main.async {
                UnregisterEventHotKey(ref.rawValue)
            }
        }
    }

    private func ensureEventHandlerInstalledOnMain() throws {
        let alreadyInstalled = lock.withLock { $0.eventHandlerBox != nil }
        guard !alreadyInstalled else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var installedRef: EventHandlerRef?
        let context = CarbonCallbackContext(owner: self)
        let refcon = Unmanaged.passRetained(context).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyEventHandler,
            1,
            &eventSpec,
            refcon,
            &installedRef
        )
        guard status == noErr, let installedRef else {
            Unmanaged<CarbonCallbackContext>.fromOpaque(refcon).release()
            throw CarbonHotKeyError.installEventHandlerFailed(status)
        }
        let wrappedHandlerBox = SendableHandlerBox(handlerRef: installedRef, contextRefcon: refcon)
        lock.withLock { $0.eventHandlerBox = wrappedHandlerBox }
    }

    fileprivate func handleCarbonEvent(_ event: EventRef?) -> OSStatus {
        guard let event else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == Self.signature else {
            return OSStatus(eventNotHandledErr)
        }

        let handler = lock.withLock { $0.handler }
        handler?(hotKeyID.id)
        return noErr
    }

    private func performOnMainSync<T: Sendable>(_ work: @escaping @Sendable () throws -> T) throws -> T {
        if Thread.isMainThread {
            return try work()
        }
        return try DispatchQueue.main.sync(execute: work)
    }
}

private func carbonHotKeyEventHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let context = Unmanaged<CarbonCallbackContext>.fromOpaque(userData).takeUnretainedValue()
    guard let manager = context.owner else {
        return OSStatus(eventNotHandledErr)
    }
    return manager.handleCarbonEvent(event)
}
