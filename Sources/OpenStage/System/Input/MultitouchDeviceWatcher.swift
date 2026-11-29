import Foundation
import IOKit
import os

/// Protocol abstracting trackpad hardware hotplug monitoring.
public protocol MultitouchDeviceWatching: Sendable {
    var connectedDeviceCount: Int { get }
    var isTrackpadConnected: Bool { get }
    func start(onChange: @escaping @Sendable (Int) -> Void)
    func stop()
}

private struct IOKitWatcherHandles: @unchecked Sendable {
    var notifyPort: IONotificationPortRef?
    var matchedIterator: io_iterator_t = 0
    var terminatedIterator: io_iterator_t = 0
    var contextRefcon: UnsafeMutableRawPointer?
}

private final class WatcherCallbackContext: @unchecked Sendable {
    weak var owner: MultitouchDeviceWatcher?

    init(owner: MultitouchDeviceWatcher) {
        self.owner = owner
    }
}

private struct SendableRefconBox: @unchecked Sendable {
    let rawValue: UnsafeMutableRawPointer
}

private struct SendableWorkItemBox: @unchecked Sendable {
    let item: DispatchWorkItem
}

/// Observes `AppleMultitouchDevice` attach/detach notifications via IOKit and debounces
/// hardware refresh notifications for `MultitouchFrameProviding`.
public final class MultitouchDeviceWatcher: MultitouchDeviceWatching, @unchecked Sendable {
    private struct State: Sendable {
        var isStarted: Bool = false
        var connectedDeviceCount: Int = 0
        var onChange: (@Sendable (Int) -> Void)?
        var handles = IOKitWatcherHandles()
        var pendingDebounce: SendableWorkItemBox?
    }

    private let frameProvider: any MultitouchFrameProviding
    private let debounceInterval: TimeInterval
    private let queue: DispatchQueue
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        frameProvider: any MultitouchFrameProviding,
        debounceInterval: TimeInterval = 0.15,
        queue: DispatchQueue = DispatchQueue(label: "com.openstage.multitouch.watcher", qos: .utility)
    ) {
        self.frameProvider = frameProvider
        self.debounceInterval = max(0, debounceInterval)
        self.queue = queue
    }

    deinit {
        stop()
    }

    public var connectedDeviceCount: Int {
        lock.withLock { $0.connectedDeviceCount }
    }

    public var isTrackpadConnected: Bool {
        connectedDeviceCount > 0
    }

    public func start(onChange: @escaping @Sendable (Int) -> Void) {
        let alreadyStarted = lock.withLock { state -> Bool in
            if state.isStarted { return true }
            state.isStarted = true
            state.onChange = onChange
            return false
        }
        guard !alreadyStarted else { return }

        let initialCount = frameProvider.activeDeviceCount()
        lock.withLock { $0.connectedDeviceCount = initialCount }

        setupIOKitNotifications()
    }

    public func stop() {
        let (handles, workItemBox) = lock.withLock { state -> (IOKitWatcherHandles, SendableWorkItemBox?) in
            state.isStarted = false
            state.onChange = nil
            let h = state.handles
            state.handles = IOKitWatcherHandles()
            let item = state.pendingDebounce
            state.pendingDebounce = nil
            return (h, item)
        }

        workItemBox?.item.cancel()
        Self.cleanupHandles(handles, queue: queue)
    }

    private static func cleanupHandles(_ handles: IOKitWatcherHandles, queue: DispatchQueue) {
        if handles.matchedIterator != 0 {
            IOObjectRelease(handles.matchedIterator)
        }
        if handles.terminatedIterator != 0 {
            IOObjectRelease(handles.terminatedIterator)
        }
        if let port = handles.notifyPort {
            IONotificationPortDestroy(port)
        }
        if let rawRefcon = handles.contextRefcon {
            let refconBox = SendableRefconBox(rawValue: rawRefcon)
            queue.async(flags: .barrier) {
                Unmanaged<WatcherCallbackContext>.fromOpaque(refconBox.rawValue).release()
            }
        }
    }

    /// Manually schedules a debounced refresh (useful for both IOKit callbacks and deterministic tests).
    public func scheduleRefresh() {
        let isStarted = lock.withLock { $0.isStarted }
        guard isStarted else { return }

        let item = DispatchWorkItem { [weak self] in
            self?.performRefreshNow()
        }
        let boxed = SendableWorkItemBox(item: item)

        let previous = lock.withLock { state -> SendableWorkItemBox? in
            let prev = state.pendingDebounce
            state.pendingDebounce = boxed
            return prev
        }
        previous?.item.cancel()

        if debounceInterval == 0 {
            queue.async(execute: item)
        } else {
            queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
        }
    }

    /// Immediately refreshes `frameProvider` and notifies observer if device count or topology changed.
    @discardableResult
    public func performRefreshNow() -> Int {
        let count = frameProvider.refreshDevices()
        let callback = lock.withLock { state -> (@Sendable (Int) -> Void)? in
            guard state.isStarted else { return nil }
            state.connectedDeviceCount = count
            return state.onChange
        }
        callback?(count)
        return count
    }

    private func setupIOKitNotifications() {
        guard lock.withLock({ $0.isStarted }) else { return }

        guard let notifyPort = IONotificationPortCreate(kIOMainPortDefault) else {
            OpenStageLog.input.warning("MultitouchDeviceWatcher failed to create IONotificationPort.")
            return
        }
        IONotificationPortSetDispatchQueue(notifyPort, queue)

        let context = WatcherCallbackContext(owner: self)
        let refcon = Unmanaged.passRetained(context).toOpaque()
        var matchedIter: io_iterator_t = 0
        var terminatedIter: io_iterator_t = 0

        if let matchingMatched = IOServiceMatching("AppleMultitouchDevice") {
            let kr = IOServiceAddMatchingNotification(
                notifyPort,
                kIOMatchedNotification,
                matchingMatched,
                multitouchIOKitHotplugCallback,
                refcon,
                &matchedIter
            )
            if kr == KERN_SUCCESS {
                Self.drainIterator(matchedIter)
            }
        }

        if let matchingTerminated = IOServiceMatching("AppleMultitouchDevice") {
            let kr = IOServiceAddMatchingNotification(
                notifyPort,
                kIOTerminatedNotification,
                matchingTerminated,
                multitouchIOKitHotplugCallback,
                refcon,
                &terminatedIter
            )
            if kr == KERN_SUCCESS {
                Self.drainIterator(terminatedIter)
            }
        }

        let newHandles = IOKitWatcherHandles(
            notifyPort: notifyPort,
            matchedIterator: matchedIter,
            terminatedIterator: terminatedIter,
            contextRefcon: refcon
        )
        let cancelled = lock.withLock { state -> IOKitWatcherHandles? in
            guard state.isStarted else { return newHandles }
            state.handles = newHandles
            return nil
        }
        if let cancelled {
            Self.cleanupHandles(cancelled, queue: queue)
        }
    }

    fileprivate func handleIOKitIterator(_ iterator: io_iterator_t) {
        let count = Self.drainIterator(iterator)
        if count > 0 {
            scheduleRefresh()
        }
    }

    @discardableResult
    fileprivate static func drainIterator(_ iterator: io_iterator_t) -> Int {
        var drained = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            drained += 1
        }
        return drained
    }
}

private func multitouchIOKitHotplugCallback(
    refcon: UnsafeMutableRawPointer?,
    iterator: io_iterator_t
) {
    guard let refcon else { return }
    let context = Unmanaged<WatcherCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
    guard let watcher = context.owner else {
        MultitouchDeviceWatcher.drainIterator(iterator)
        return
    }
    watcher.handleIOKitIterator(iterator)
}
