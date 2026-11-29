import OpenStageSystem
import CoreGraphics
import Foundation
import os

public final class RecordingActionDispatcher: ActionDispatching, @unchecked Sendable {
    private struct State {
        var dispatchedActions: [ShortcutAction] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var dispatchedActions: [ShortcutAction] {
        lock.withLock { $0.dispatchedActions }
    }

    public func dispatch(_ action: ShortcutAction) {
        lock.withLock { $0.dispatchedActions.append(action) }
    }

    public func clear() {
        lock.withLock { $0.dispatchedActions.removeAll() }
    }
}

public final class FakeEventTapManager: EventTapManaging, @unchecked Sendable {
    private struct State {
        var isRunning: Bool = false
        var timeoutRecoveryCount: Int = 0
        var handler: EventTapCallback?
        var startCount: Int = 0
        var stopCount: Int = 0
        var shouldFailOnStart: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(shouldFailOnStart: Bool = false) {
        self.lock = OSAllocatedUnfairLock(initialState: State(shouldFailOnStart: shouldFailOnStart))
    }

    public var isRunning: Bool { lock.withLock { $0.isRunning } }
    public var timeoutRecoveryCount: Int { lock.withLock { $0.timeoutRecoveryCount } }
    public var startCount: Int { lock.withLock { $0.startCount } }
    public var stopCount: Int { lock.withLock { $0.stopCount } }

    public func start(eventMask: CGEventMask, handler: @escaping EventTapCallback) throws {
        try lock.withLock { state in
            if state.shouldFailOnStart {
                throw EventTapError.tapCreationFailed
            }
            if state.isRunning {
                throw EventTapError.alreadyRunning
            }
            state.isRunning = true
            state.handler = handler
            state.startCount += 1
        }
    }

    public func stop() {
        lock.withLock { state in
            state.isRunning = false
            state.handler = nil
            state.stopCount += 1
        }
    }

    @discardableResult
    public func emit(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        let handler = lock.withLock { state -> EventTapCallback? in
            guard state.isRunning else { return nil }
            return state.handler
        }
        return handler?(snapshot) ?? .passThrough
    }

    public func simulateTimeoutReenable() {
        lock.withLock { state in
            guard state.isRunning else { return }
            state.timeoutRecoveryCount += 1
        }
    }
}

public final class FakeCarbonHotKeyRegister: CarbonHotKeyRegistering, @unchecked Sendable {
    private struct State {
        var handler: (@Sendable (UInt32) -> Void)?
        var registrations: [UInt32: ShortcutKeyCombo] = [:]
        var unregisterAllCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var registrations: [UInt32: ShortcutKeyCombo] {
        lock.withLock { $0.registrations }
    }

    public var unregisterAllCount: Int {
        lock.withLock { $0.unregisterAllCount }
    }

    public func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
        lock.withLock { $0.handler = handler }
    }

    @discardableResult
    public func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
        try lock.withLock { state in
            if state.registrations[id] != nil {
                throw CarbonHotKeyError.duplicateHotKeyID(id)
            }
            state.registrations[id] = combo
            return RegisteredHotKeyToken(id: id)
        }
    }

    public func unregister(id: UInt32) {
        lock.withLock { _ = $0.registrations.removeValue(forKey: id) }
    }

    public func unregisterAll() {
        lock.withLock { state in
            state.registrations.removeAll()
            state.unregisterAllCount += 1
        }
    }

    public func trigger(id: UInt32) {
        let handler = lock.withLock { $0.handler }
        handler?(id)
    }

    @discardableResult
    public func trigger(combo: ShortcutKeyCombo) -> Bool {
        let match = lock.withLock { state -> (UInt32, (@Sendable (UInt32) -> Void)?)? in
            guard let id = state.registrations.first(where: { $0.value == combo })?.key else {
                return nil
            }
            return (id, state.handler)
        }
        guard let (id, handler) = match else { return false }
        handler?(id)
        return true
    }
}

public final class FakeSymbolicHotKeyDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private struct State {
        var states: [SymbolicHotKeyID: Bool]
        var bindings: [SymbolicHotKeyID: SymbolicHotKeyBinding] = [:]
        var setCalls: [(id: SymbolicHotKeyID, enabled: Bool)] = []
        var failMutations: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(
        initialStates: [SymbolicHotKeyID: Bool] = [:],
        initialBindings: [SymbolicHotKeyID: SymbolicHotKeyBinding] = [:]
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(states: initialStates, bindings: initialBindings))
    }

    public func setBinding(_ binding: SymbolicHotKeyBinding?, for id: SymbolicHotKeyID) {
        lock.withLock { state in
            state.bindings[id] = binding
        }
    }

    public func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        lock.withLock { (state: inout State) -> SymbolicHotKeyBinding? in
            guard let binding = state.bindings[id] else { return nil }
            return SymbolicHotKeyBinding(
                combo: binding.combo,
                isEnabled: state.states[id] ?? binding.isEnabled
            )
        }
    }

    public var setCalls: [(id: SymbolicHotKeyID, enabled: Bool)] {
        lock.withLock { $0.setCalls }
    }

    public func setFailMutations(_ fail: Bool) {
        lock.withLock { $0.failMutations = fail }
    }

    public func currentState(_ id: SymbolicHotKeyID) -> Bool? {
        lock.withLock { $0.states[id] }
    }

    public func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        lock.withLock { $0.states[id] }
    }

    @discardableResult
    public func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        lock.withLock { state in
            state.setCalls.append((id: id, enabled: enabled))
            if state.failMutations {
                return false
            }
            state.states[id] = enabled
            return true
        }
    }
}

public final class FakeMultitouchFrameProvider: MultitouchFrameProviding, @unchecked Sendable {
    private struct State {
        var isFrameworkAvailable: Bool
        var deviceCount: Int
        var isMonitoring: Bool = false
        var handler: MultitouchFrameHandler?
        var refreshCount: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(isFrameworkAvailable: Bool = true, deviceCount: Int = 1) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(isFrameworkAvailable: isFrameworkAvailable, deviceCount: deviceCount)
        )
    }

    public var isFrameworkAvailable: Bool {
        lock.withLock { $0.isFrameworkAvailable }
    }

    public var isMonitoring: Bool {
        lock.withLock { $0.isMonitoring }
    }

    public var refreshCount: Int {
        lock.withLock { $0.refreshCount }
    }

    public func setDeviceCount(_ count: Int) {
        lock.withLock { $0.deviceCount = count }
    }

    @discardableResult
    public func startMonitoring(handler: @escaping MultitouchFrameHandler) throws -> Int {
        try lock.withLock { state in
            guard state.isFrameworkAvailable else {
                throw MultitouchBridgeError.frameworkUnavailable
            }
            state.isMonitoring = true
            state.handler = handler
            return state.deviceCount
        }
    }

    public func stopMonitoring() {
        lock.withLock { state in
            state.isMonitoring = false
            state.handler = nil
        }
    }

    public func activeDeviceCount() -> Int {
        lock.withLock { $0.deviceCount }
    }

    @discardableResult
    public func refreshDevices() -> Int {
        lock.withLock { state in
            state.refreshCount += 1
            return state.deviceCount
        }
    }

    public func emit(_ frame: MultitouchFrame) {
        let handler = lock.withLock { state -> MultitouchFrameHandler? in
            guard state.isMonitoring else { return nil }
            return state.handler
        }
        handler?(frame)
    }
}

public final class FakeDesktopExposureSampler: DesktopExposureSampling, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<DesktopExposureState>

    public init(initialState: DesktopExposureState = .none) {
        self.lock = OSAllocatedUnfairLock(initialState: initialState)
    }

    public func setState(_ state: DesktopExposureState) {
        lock.withLock { $0 = state }
    }

    public func sampleExposureState() -> DesktopExposureState {
        lock.withLock { $0 }
    }
}

public final class FakeDesktopExposureProvider: DesktopExposureProviding, @unchecked Sendable {
    private struct State {
        var activeState: DesktopExposureState
        var observers: [UUID: @Sendable (Bool) -> Void] = [:]
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(initialState: DesktopExposureState = .none) {
        self.lock = OSAllocatedUnfairLock(initialState: State(activeState: initialState))
    }

    public var isExposureActive: Bool {
        lock.withLock { $0.activeState != .none }
    }

    public var activeState: DesktopExposureState {
        lock.withLock { $0.activeState }
    }

    public func setActiveState(_ newState: DesktopExposureState) {
        let (changedToActive, observers) = lock.withLock { state -> (Bool?, [@Sendable (Bool) -> Void]) in
            let wasActive = state.activeState != .none
            state.activeState = newState
            let isNowActive = newState != .none
            if wasActive != isNowActive {
                return (isNowActive, Array(state.observers.values))
            }
            return (nil, [])
        }
        if let changedToActive {
            for observer in observers {
                observer(changedToActive)
            }
        }
    }

    @discardableResult
    public func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let token = UUID()
        lock.withLock { $0.observers[token] = observer }
        return token
    }

    public func removeObserver(_ token: UUID) {
        lock.withLock { _ = $0.observers.removeValue(forKey: token) }
    }
}

public final class FakeWindowHitTester: WindowHitTesting, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[DraggedWindowCandidate]>

    public init(windows: [DraggedWindowCandidate] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: windows)
    }

    public func setWindows(_ windows: [DraggedWindowCandidate]) {
        lock.withLock { $0 = windows }
    }

    public func windowCandidate(at point: CGPoint) -> DraggedWindowCandidate? {
        lock.withLock { windows in
            windows.first { $0.frame.contains(point) }
        }
    }
}

public struct FakeScreenBoundsProvider: ScreenBoundsProviding, Sendable {
    public let frames: [CGRect]

    public init(frames: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 900)]) {
        self.frames = frames
    }

    public func screenFrames() -> [CGRect] {
        frames
    }
}

public struct FakeKeyCodeTranslator: KeyCodeTranslating, Sendable {
    private let overrides: [UInt16: String]

    public init(overrides: [UInt16: String] = [:]) {
        self.overrides = overrides
    }

    public func keyLabel(for keyCode: UInt16, modifiers: ShortcutModifiers) -> String {
        if let custom = overrides[keyCode] {
            return custom
        }
        return LiveUCKeyTranslator.specialKeyName(for: keyCode) ?? "K\(keyCode)"
    }
}
