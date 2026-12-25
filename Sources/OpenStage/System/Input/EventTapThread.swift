import AppKit
import CoreGraphics
import Foundation
import os

/// Disposition returned by an `EventTapCallback` to either forward or consume the intercepted CGEvent.
public enum EventTapDisposition: Sendable, Equatable {
    case passThrough
    case consume
}

/// Normalized event type reported by `EventTapManaging`.
public enum EventTapEventKind: String, Sendable, Equatable {
    case keyDown
    case keyUp
    case flagsChanged
    case leftMouseDown
    case leftMouseDragged
    case leftMouseUp
    case rightMouseDown
    case rightMouseDragged
    case rightMouseUp
    case otherMouseDown
    case otherMouseDragged
    case otherMouseUp
    case mouseMoved
    case other
}

/// Hardware media/brightness key types transmitted inside macOS `NX_SYSDEFINED` (`subtype == 8`) events.
public enum SystemMediaKeyKind: Int, Sendable, Equatable, CaseIterable {
    case soundUp = 0          // NX_KEYTYPE_SOUND_UP
    case soundDown = 1        // NX_KEYTYPE_SOUND_DOWN
    case brightnessUp = 2     // NX_KEYTYPE_BRIGHTNESS_UP
    case brightnessDown = 3   // NX_KEYTYPE_BRIGHTNESS_DOWN
    case soundMute = 7        // NX_KEYTYPE_MUTE
}

/// Decoded `NX_SYSDEFINED` auxiliary media/brightness key event snapshot.
public struct SystemDefinedKeyEvent: Sendable, Equatable {
    public let key: SystemMediaKeyKind
    public let isKeyDown: Bool
    public let isAutoRepeat: Bool
    public let modifiers: ShortcutModifiers
    public let mouseLocation: CGPoint

    public init(
        key: SystemMediaKeyKind,
        isKeyDown: Bool,
        isAutoRepeat: Bool = false,
        modifiers: ShortcutModifiers = [],
        mouseLocation: CGPoint = .zero
    ) {
        self.key = key
        self.isKeyDown = isKeyDown
        self.isAutoRepeat = isAutoRepeat
        self.modifiers = modifiers.canonicalized
        self.mouseLocation = mouseLocation
    }
}

/// Immutable Sendable snapshot of an intercepted `CGEvent`.
public struct EventTapEventSnapshot: Sendable, Equatable {
    public let kind: EventTapEventKind
    public let keyCode: UInt16
    public let modifiers: ShortcutModifiers
    public let isAutoRepeat: Bool
    public let mouseLocation: CGPoint
    public let timestamp: TimeInterval
    public let buttonNumber: Int

    public init(
        kind: EventTapEventKind,
        keyCode: UInt16 = 0,
        modifiers: ShortcutModifiers = [],
        isAutoRepeat: Bool = false,
        mouseLocation: CGPoint = .zero,
        timestamp: TimeInterval = 0,
        buttonNumber: Int = 0
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers.canonicalized
        self.isAutoRepeat = isAutoRepeat
        self.mouseLocation = mouseLocation
        self.timestamp = timestamp
        self.buttonNumber = buttonNumber
    }
}

public typealias EventTapCallback = @Sendable (EventTapEventSnapshot) -> EventTapDisposition

public enum EventTapError: Error, Sendable, Equatable, LocalizedError {
    case alreadyRunning
    case tapCreationFailed
    case runLoopStartFailed

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "EventTapThread is already running."
        case .tapCreationFailed:
            return "Failed to create CGEventTap (Accessibility or Input Monitoring permission may be missing)."
        case .runLoopStartFailed:
            return "Failed to start CFRunLoop for EventTapThread."
        }
    }
}

/// Protocol abstracting global `CGEventTap` lifecycle and timeout self-healing for deterministic tests.
public protocol EventTapManaging: AnyObject, Sendable {
    var isRunning: Bool { get }
    var timeoutRecoveryCount: Int { get }
    func start(eventMask: CGEventMask, handler: @escaping EventTapCallback) throws
    func stop()
}

private struct SendableThreadBox: @unchecked Sendable {
    let thread: Thread
}

private struct EventTapHandleBox: @unchecked Sendable {
    var machPort: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var runLoop: CFRunLoop?
    var thread: Thread?

    init(
        machPort: CFMachPort? = nil,
        runLoopSource: CFRunLoopSource? = nil,
        runLoop: CFRunLoop? = nil,
        thread: Thread? = nil
    ) {
        self.machPort = machPort
        self.runLoopSource = runLoopSource
        self.runLoop = runLoop
        self.thread = thread
    }
}

private final class TapCallbackContext: @unchecked Sendable {
    weak var owner: EventTapThread?

    init(owner: EventTapThread) {
        self.owner = owner
    }
}

/// Tracks main-thread `RunLoop` responsiveness so `EventTapThread` can fail open instead of
/// swallowing global keyboard/mouse events if the main thread ever stalls.
public final class MainThreadHeartbeat: @unchecked Sendable {
    private struct SleepObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private struct State: Sendable {
        var isActive: Bool = false
        var isPausedForSleep: Bool = false
        var lastBeatUptimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds
        var sleepObservers: [SleepObserverBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let observeSleepWakeNotifications: Bool
    @MainActor private var timer: Timer?

    public init(observeSleepWakeNotifications: Bool = true) {
        self.observeSleepWakeNotifications = observeSleepWakeNotifications
    }

    deinit {
        let observers = lock.withLock { state -> [SleepObserverBox] in
            state.isActive = false
            let existing = state.sleepObservers
            state.sleepObservers = []
            return existing
        }
        for box in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(box.token)
        }
    }

    @MainActor
    public func start(intervalSeconds: TimeInterval = 0.35) {
        stop()
        let interval = max(0.05, intervalSeconds)
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let registeredObservers: [SleepObserverBox]
        if observeSleepWakeNotifications {
            let center = NSWorkspace.shared.notificationCenter
            registeredObservers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.handleSystemSleep()
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.handleSystemWake()
                }
            ].map(SleepObserverBox.init(token:))
        } else {
            registeredObservers = []
        }
        lock.withLock { state in
            state.isActive = true
            state.isPausedForSleep = false
            state.lastBeatUptimeNs = nowNs
            state.sleepObservers = registeredObservers
        }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.beat()
        }
        timer.tolerance = max(0.05, interval * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @MainActor
    public func stop() {
        timer?.invalidate()
        timer = nil
        let observers = lock.withLock { state -> [SleepObserverBox] in
            state.isActive = false
            state.isPausedForSleep = false
            let existing = state.sleepObservers
            state.sleepObservers = []
            return existing
        }
        for box in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(box.token)
        }
    }

    public func handleSystemSleep() {
        lock.withLock { state in
            state.isPausedForSleep = true
        }
    }

    public func handleSystemWake() {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        lock.withLock { state in
            state.isPausedForSleep = false
            state.lastBeatUptimeNs = nowNs
        }
    }

    public func beat() {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        lock.withLock { state in
            state.isPausedForSleep = false
            state.lastBeatUptimeNs = nowNs
        }
    }

    public func isResponsive(maxStallSeconds: Double = 1.5) -> Bool {
        lock.withLock { state in
            guard state.isActive, !state.isPausedForSleep else { return true }
            let nowNs = DispatchTime.now().uptimeNanoseconds
            let budgetNs = UInt64(max(0.1, maxStallSeconds) * 1_000_000_000)
            return nowNs >= state.lastBeatUptimeNs ? (nowNs - state.lastBeatUptimeNs) <= budgetNs : true
        }
    }
}

/// Hosts a `CGEventTap` on a dedicated high-priority `Thread` + `CFRunLoop`,
/// automatically re-enabling the tap when macOS disables it via `.tapDisabledByTimeout`
/// or `.tapDisabledByUserInput`.
public final class EventTapThread: EventTapManaging, @unchecked Sendable {
    private struct State {
        var isStarting: Bool = false
        var isRunning: Bool = false
        var timeoutRecoveryCount: Int = 0
        var handler: EventTapCallback?
        var livenessCheck: (@Sendable () -> Bool)?
        var exposureTriggerHintHandler: (@Sendable () -> Void)?
        var displayCornerBoundsProvider: (@Sendable () -> [CGRect])?
        var wasPointerInHotCorner: Bool = false
        var lastExposureHintUptime: TimeInterval = -.infinity
        var nativeKeyTakeoverEnabled: Bool = false
        var systemMediaKeyHandler: (@Sendable (SystemDefinedKeyEvent) -> EventTapDisposition)?
        var handles = EventTapHandleBox()
    }

    public static let systemDefinedEventTypeRawValue: UInt32 = 14

    public static var defaultEventMask: CGEventMask {
        let types: [CGEventType] = [
            .keyDown,
            .keyUp,
            .flagsChanged,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseDragged,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseDragged,
            .otherMouseUp
        ]
        let baseMask = types.reduce(CGEventMask(0)) { mask, type in
            mask | (CGEventMask(1) << type.rawValue)
        }
        return baseMask | (CGEventMask(1) << systemDefinedEventTypeRawValue)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.withLock { $0.isRunning }
    }

    public var timeoutRecoveryCount: Int {
        lock.withLock { $0.timeoutRecoveryCount }
    }

    public var isNativeKeyTakeoverEnabled: Bool {
        lock.withLock { $0.nativeKeyTakeoverEnabled }
    }

    public func setNativeKeyTakeoverEnabled(_ enabled: Bool) {
        lock.withLock { $0.nativeKeyTakeoverEnabled = enabled }
    }

    public func setSystemMediaKeyHandler(_ handler: (@Sendable (SystemDefinedKeyEvent) -> EventTapDisposition)?) {
        lock.withLock { $0.systemMediaKeyHandler = handler }
    }

    /// Pure decoder for macOS `NX_SYSDEFINED` (`subtype == 8`) media and brightness keys.
    public static func decodeSystemDefinedKeyEvent(
        subtype: Int16,
        data1: Int,
        modifiers: ShortcutModifiers = [],
        mouseLocation: CGPoint = .zero
    ) -> SystemDefinedKeyEvent? {
        guard subtype == 8 else { return nil }
        let rawKeyCode = (data1 & 0xFFFF_0000) >> 16
        guard let key = SystemMediaKeyKind(rawValue: rawKeyCode) else { return nil }
        let keyFlags = data1 & 0x0000_FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        guard keyState == 0x0A || keyState == 0x0B else { return nil }
        return SystemDefinedKeyEvent(
            key: key,
            isKeyDown: keyState == 0x0A,
            isAutoRepeat: (keyFlags & 0x01) != 0,
            modifiers: modifiers,
            mouseLocation: mouseLocation
        )
    }

    /// Routes an `NX_SYSDEFINED` event payload when opt-in native key takeover is enabled;
    /// returns `.passThrough` immediately when disabled or unrecognised.
    public func routeSystemDefinedEvent(
        subtype: Int16,
        data1: Int,
        modifiers: ShortcutModifiers = [],
        mouseLocation: CGPoint = .zero
    ) -> EventTapDisposition {
        let (enabled, mediaHandler) = lock.withLock {
            ($0.nativeKeyTakeoverEnabled, $0.systemMediaKeyHandler)
        }
        guard enabled,
              let mediaHandler,
              let decoded = Self.decodeSystemDefinedKeyEvent(
                  subtype: subtype,
                  data1: data1,
                  modifiers: modifiers,
                  mouseLocation: mouseLocation
              ) else {
            return .passThrough
        }
        return mediaHandler(decoded)
    }

    public func setLivenessCheck(_ check: (@Sendable () -> Bool)?) {
        lock.withLock { $0.livenessCheck = check }
    }

    /// Registers a read-only bypass callback invoked when Mission Control / Exposé shortcut keys
    /// (`F3`, `F11`, `Ctrl+Up`, `Ctrl+Down`) or 4pt display hot-corner entries occur.
    public func setExposureTriggerHintHandler(
        displayBoundsProvider: (@Sendable () -> [CGRect])? = nil,
        _ handler: (@Sendable () -> Void)?
    ) {
        lock.withLock { state in
            state.exposureTriggerHintHandler = handler
            state.displayCornerBoundsProvider = displayBoundsProvider
            state.wasPointerInHotCorner = false
        }
    }

    /// Pure classifier for Mission Control / Exposé key triggers (`F3`=160, `F11`=103, `Ctrl+Up`=126, `Ctrl+Down`=125)
    /// and 4pt display hot-corner entries, exposed for deterministic testing.
    public static func isMissionControlTriggerKey(keyCode: UInt16, modifiers: ShortcutModifiers) -> Bool {
        if keyCode == 160 || keyCode == 103 {
            return true
        }
        if modifiers.contains(.control) && (keyCode == 126 || keyCode == 125) {
            return true
        }
        return false
    }

    public static func isPointInDisplayHotCorner(
        _ point: CGPoint,
        displays: [CGRect],
        cornerSize: CGFloat = 4.0
    ) -> Bool {
        let threshold = max(1.0, cornerSize)
        for display in displays where !display.isNull && !display.isEmpty {
            let nearLeft = point.x >= display.minX && point.x <= display.minX + threshold
            let nearRight = point.x <= display.maxX && point.x >= display.maxX - threshold
            let nearTop = point.y >= display.minY && point.y <= display.minY + threshold
            let nearBottom = point.y <= display.maxY && point.y >= display.maxY - threshold
            if (nearLeft || nearRight) && (nearTop || nearBottom) {
                return true
            }
        }
        return false
    }

    public func start(
        eventMask: CGEventMask = EventTapThread.defaultEventMask,
        handler: @escaping EventTapCallback
    ) throws {
        let alreadyActive = lock.withLock { state -> Bool in
            if state.isRunning || state.isStarting { return true }
            state.isStarting = true
            state.handler = handler
            return false
        }
        if alreadyActive {
            throw EventTapError.alreadyRunning
        }

        let startupSemaphore = DispatchSemaphore(value: 0)
        final class StartupBox: @unchecked Sendable {
            var error: EventTapError?
        }
        let startupBox = StartupBox()

        let thread = Thread { [weak self] in
            guard let self else {
                startupBox.error = .runLoopStartFailed
                startupSemaphore.signal()
                return
            }

            let callbackContext = TapCallbackContext(owner: self)
            let refcon = Unmanaged.passRetained(callbackContext).toOpaque()
            guard let machPort = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: eventMask,
                callback: eventTapCEntry,
                userInfo: refcon
            ) else {
                Unmanaged<TapCallbackContext>.fromOpaque(refcon).release()
                self.lock.withLock { state in
                    state.isStarting = false
                    state.isRunning = false
                    state.handler = nil
                }
                startupBox.error = .tapCreationFailed
                startupSemaphore.signal()
                return
            }

            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0),
                  let currentRunLoop = CFRunLoopGetCurrent() else {
                CFMachPortInvalidate(machPort)
                Unmanaged<TapCallbackContext>.fromOpaque(refcon).release()
                self.lock.withLock { state in
                    state.isStarting = false
                    state.isRunning = false
                    state.handler = nil
                }
                startupBox.error = .runLoopStartFailed
                startupSemaphore.signal()
                return
            }

            let activeHandles = EventTapHandleBox(
                machPort: machPort,
                runLoopSource: source,
                runLoop: currentRunLoop,
                thread: Thread.current
            )

            let shouldRun = self.lock.withLock { state -> Bool in
                guard state.isStarting else {
                    return false
                }
                state.isStarting = false
                state.isRunning = true
                state.handles = activeHandles
                return true
            }

            guard shouldRun else {
                CFMachPortInvalidate(machPort)
                Unmanaged<TapCallbackContext>.fromOpaque(refcon).release()
                startupSemaphore.signal()
                return
            }

            CFRunLoopAddSource(currentRunLoop, source, .commonModes)
            CGEvent.tapEnable(tap: machPort, enable: true)

            OpenStageLog.input.info("EventTapThread started dedicated CFRunLoop.")
            startupSemaphore.signal()

            CFRunLoopRun()

            // Cleanup on loop exit using local non-shared references
            CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
            CGEvent.tapEnable(tap: machPort, enable: false)
            CFMachPortInvalidate(machPort)
            Unmanaged<TapCallbackContext>.fromOpaque(refcon).release()

            self.lock.withLock { state in
                state.handles = EventTapHandleBox()
                state.isRunning = false
                state.isStarting = false
            }
            OpenStageLog.input.info("EventTapThread stopped.")
        }

        thread.name = "com.openstage.eventtap"
        thread.qualityOfService = .userInteractive

        let threadBox = SendableThreadBox(thread: thread)
        let shouldStartThread = lock.withLock { state -> Bool in
            guard state.isStarting else { return false }
            state.handles.thread = threadBox.thread
            return true
        }
        guard shouldStartThread else {
            throw EventTapError.runLoopStartFailed
        }
        thread.start()
        startupSemaphore.wait()

        if let error = startupBox.error {
            lock.withLock {
                $0.handles = EventTapHandleBox()
                $0.handler = nil
                $0.isRunning = false
                $0.isStarting = false
            }
            throw error
        }
    }

    public func stop() {
        let handles = lock.withLock { state -> EventTapHandleBox in
            let existing = state.handles
            state.handler = nil
            state.isRunning = false
            state.isStarting = false
            return existing
        }

        if let machPort = handles.machPort {
            CGEvent.tapEnable(tap: machPort, enable: false)
            CFMachPortInvalidate(machPort)
        }
        if let runLoop = handles.runLoop {
            CFRunLoopStop(runLoop)
        }

        if let thread = handles.thread, thread != Thread.current {
            let deadline = Date().addingTimeInterval(0.5)
            while !thread.isFinished && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }

    fileprivate func handleCGEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let (handles, recoveryCount) = lock.withLock { state -> (EventTapHandleBox, Int) in
                state.timeoutRecoveryCount += 1
                return (state.handles, state.timeoutRecoveryCount)
            }
            if let machPort = handles.machPort {
                CGEvent.tapEnable(tap: machPort, enable: true)
            }
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "userInput"
            OpenStageLog.input.warning("CGEventTap disabled (\(reason)); re-enabled automatically (count=\(recoveryCount)).")
            return Unmanaged.passUnretained(event)
        }

        let (handler, livenessCheck, exposureHintHandler, boundsProvider, takeoverEnabled, hasMediaHandler) = lock.withLock {
            (
                $0.handler,
                $0.livenessCheck,
                $0.exposureTriggerHintHandler,
                $0.displayCornerBoundsProvider,
                $0.nativeKeyTakeoverEnabled,
                $0.systemMediaKeyHandler != nil
            )
        }
        if let livenessCheck, !livenessCheck() {
            return Unmanaged.passUnretained(event)
        }

        if type.rawValue == Self.systemDefinedEventTypeRawValue {
            guard takeoverEnabled, hasMediaHandler else {
                return Unmanaged.passUnretained(event)
            }
            let extracted: (subtype: Int16, data1: Int)? = autoreleasepool {
                guard let nsEvent = NSEvent(cgEvent: event) else { return nil }
                return (nsEvent.subtype.rawValue, nsEvent.data1)
            }
            guard let extracted else {
                return Unmanaged.passUnretained(event)
            }
            let disposition = routeSystemDefinedEvent(
                subtype: extracted.subtype,
                data1: extracted.data1,
                modifiers: ShortcutModifiers(cgEventFlags: event.flags),
                mouseLocation: event.location
            )
            return disposition == .consume ? nil : Unmanaged.passUnretained(event)
        }

        let snapshot = Self.makeSnapshot(type: type, event: event)
        if let exposureHintHandler {
            var shouldFireExposureHint = false
            if snapshot.kind == .keyDown,
               Self.isMissionControlTriggerKey(keyCode: snapshot.keyCode, modifiers: snapshot.modifiers) {
                shouldFireExposureHint = true
            } else if snapshot.kind == .mouseMoved, let displays = boundsProvider?(), !displays.isEmpty {
                let inCorner = Self.isPointInDisplayHotCorner(snapshot.mouseLocation, displays: displays)
                let nowUptime = ProcessInfo.processInfo.systemUptime
                shouldFireExposureHint = lock.withLock { state -> Bool in
                    let enteredCorner = inCorner && !state.wasPointerInHotCorner
                    state.wasPointerInHotCorner = inCorner
                    guard enteredCorner, nowUptime - state.lastExposureHintUptime >= 0.2 else {
                        return false
                    }
                    state.lastExposureHintUptime = nowUptime
                    return true
                }
            }
            if shouldFireExposureHint {
                exposureHintHandler()
            }
        }

        guard let handler else {
            return Unmanaged.passUnretained(event)
        }

        let disposition = handler(snapshot)
        switch disposition {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        }
    }

    /// Re-entrantly exposed for deterministic testing of tap-timeout self-healing counter logic.
    public func recordSyntheticTimeoutRecovery() -> Int {
        lock.withLock { state in
            state.timeoutRecoveryCount += 1
            return state.timeoutRecoveryCount
        }
    }

    private static func makeSnapshot(type: CGEventType, event: CGEvent) -> EventTapEventSnapshot {
        let kind: EventTapEventKind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .flagsChanged
        case .leftMouseDown: kind = .leftMouseDown
        case .leftMouseDragged: kind = .leftMouseDragged
        case .leftMouseUp: kind = .leftMouseUp
        case .rightMouseDown: kind = .rightMouseDown
        case .rightMouseDragged: kind = .rightMouseDragged
        case .rightMouseUp: kind = .rightMouseUp
        case .otherMouseDown: kind = .otherMouseDown
        case .otherMouseDragged: kind = .otherMouseDragged
        case .otherMouseUp: kind = .otherMouseUp
        case .mouseMoved: kind = .mouseMoved
        default: kind = .other
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let modifiers = ShortcutModifiers(cgEventFlags: event.flags)
        let timestampSeconds = TimeInterval(event.timestamp) / 1_000_000_000.0
        let buttonNumber = Int(event.getIntegerValueField(.mouseEventButtonNumber))

        return EventTapEventSnapshot(
            kind: kind,
            keyCode: keyCode,
            modifiers: modifiers,
            isAutoRepeat: isRepeat,
            mouseLocation: event.location,
            timestamp: timestampSeconds,
            buttonNumber: buttonNumber
        )
    }
}

private func eventTapCEntry(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let context = Unmanaged<TapCallbackContext>.fromOpaque(userInfo).takeUnretainedValue()
    guard let tapThread = context.owner else {
        return Unmanaged.passUnretained(event)
    }
    return tapThread.handleCGEvent(proxy: proxy, type: type, event: event)
}
