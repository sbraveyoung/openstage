@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Combine
import CoreGraphics
import Foundation
import os

public enum M5TestImages {
    public static func makeSolidCGImage(
        width: Int = 4,
        height: Int = 4,
        red: UInt8 = 210,
        green: UInt8 = 110,
        blue: UInt8 = 40
    ) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = max(4, width * 4)
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = red
                pixels[offset + 1] = green
                pixels[offset + 2] = blue
                pixels[offset + 3] = 255
            }
        }
        let ctx = pixels.withUnsafeMutableBytes { ptr in
            CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        return ctx!.makeImage()!
    }
}

public final class FakeScreenCaptureProvider: ScreenCaptureProviding, @unchecked Sendable {
    public struct CaptureCall: Sendable, Equatable {
        public let windowID: WindowID
        public let pixelSize: CGSize
    }

    private struct State {
        var imagesByWindowID: [WindowID: CGImage] = [:]
        var errorsByWindowID: [WindowID: ScreenCaptureError] = [:]
        var globalError: ScreenCaptureError?
        var captureCalls: [CaptureCall] = []
        var holdCaptures: Bool = false
        var countWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var resumeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var captureCalls: [CaptureCall] {
        lock.withLock { $0.captureCalls }
    }

    public func captureCount(for windowID: WindowID) -> Int {
        lock.withLock { state in
            state.captureCalls.filter { $0.windowID == windowID }.count
        }
    }

    public func setImage(_ image: CGImage?, for windowID: WindowID) {
        lock.withLock { $0.imagesByWindowID[windowID] = image }
    }

    public func setError(_ error: ScreenCaptureError?, for windowID: WindowID) {
        lock.withLock { $0.errorsByWindowID[windowID] = error }
    }

    public func setGlobalError(_ error: ScreenCaptureError?) {
        lock.withLock { $0.globalError = error }
    }

    public func setHoldCaptures(_ hold: Bool) {
        lock.withLock { $0.holdCaptures = hold }
    }

    public func clearCalls() {
        lock.withLock { $0.captureCalls.removeAll() }
    }

    public func waitUntilCaptureCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { state -> Bool in
                if state.captureCalls.count >= target {
                    return true
                }
                state.countWaiters.append((target: target, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    public func releaseAllCaptures() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Error>] in
            state.holdCaptures = false
            let current = state.resumeWaiters.map(\.continuation)
            state.resumeWaiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        let (shouldHold, countWaitersToResume) = lock.withLock {
            state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.captureCalls.append(CaptureCall(windowID: windowID, pixelSize: pixelSize))
            let total = state.captureCalls.count
            var satisfied: [CheckedContinuation<Void, Never>] = []
            state.countWaiters.removeAll { item in
                if total >= item.target {
                    satisfied.append(item.continuation)
                    return true
                }
                return false
            }
            return (state.holdCaptures, satisfied)
        }

        for waiter in countWaitersToResume {
            waiter.resume()
        }

        if shouldHold {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let shouldResumeImmediately = lock.withLock { state -> Bool in
                        if !state.holdCaptures {
                            return true
                        }
                        state.resumeWaiters.append((id: waiterID, continuation: continuation))
                        return false
                    }
                    if shouldResumeImmediately {
                        continuation.resume()
                    }
                }
            } onCancel: {
                let cancelledWaiter = self.lock.withLock { state -> CheckedContinuation<Void, Error>? in
                    guard let idx = state.resumeWaiters.firstIndex(where: { $0.id == waiterID }) else {
                        return nil
                    }
                    return state.resumeWaiters.remove(at: idx).continuation
                }
                cancelledWaiter?.resume(throwing: CancellationError())
            }
        }

        let outcome: Result<CGImage, ScreenCaptureError> = lock.withLock { state in
            if let globalError = state.globalError {
                return .failure(globalError)
            }
            if let specificError = state.errorsByWindowID[windowID] {
                return .failure(specificError)
            }
            guard let image = state.imagesByWindowID[windowID] else {
                return .failure(.windowNotFound(windowID))
            }
            return .success(image)
        }

        return try outcome.get()
    }
}

public final class FakeWindowThumbnailProvider: WindowThumbnailProviding, @unchecked Sendable {
    public struct RequestedCapture: Sendable, Equatable {
        public let windowID: WindowID
        public let maxSize: CGSize
    }

    private struct State {
        var thumbnails: [WindowID: CGImage] = [:]
        var defaultImage: CGImage?
        var requestedCaptures: [RequestedCapture] = []
        var invalidatedWindowIDs: [WindowID] = []
        var invalidateAllCount: Int = 0
        var simulatePermissionDenied: Bool = false
        var holdCaptures: Bool = false
        var requestWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var resumeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(defaultImage: CGImage? = nil, simulatePermissionDenied: Bool = false) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                defaultImage: defaultImage,
                simulatePermissionDenied: simulatePermissionDenied
            )
        )
    }

    public var requestedCaptures: [RequestedCapture] {
        lock.withLock { $0.requestedCaptures }
    }

    public var invalidatedWindowIDs: [WindowID] {
        lock.withLock { $0.invalidatedWindowIDs }
    }

    public var invalidateAllCount: Int {
        lock.withLock { $0.invalidateAllCount }
    }

    public func setThumbnail(_ image: CGImage?, for windowID: WindowID) {
        lock.withLock { $0.thumbnails[windowID] = image }
    }

    public func setDefaultImage(_ image: CGImage?) {
        lock.withLock { $0.defaultImage = image }
    }

    public func setSimulatePermissionDenied(_ denied: Bool) {
        lock.withLock { $0.simulatePermissionDenied = denied }
    }

    public func setHoldCaptures(_ hold: Bool) {
        lock.withLock { $0.holdCaptures = hold }
    }

    public func waitUntilRequestCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { state -> Bool in
                if state.requestedCaptures.count >= target {
                    return true
                }
                state.requestWaiters.append((target: target, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    public func releaseAllCaptures() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Error>] in
            state.holdCaptures = false
            let all = state.resumeWaiters.map(\.continuation)
            state.resumeWaiters.removeAll()
            return all
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func cachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        lock.withLock { state in
            guard !state.simulatePermissionDenied else { return nil }
            return state.thumbnails[windowID] ?? state.defaultImage
        }
    }

    public func captureThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        let (shouldHold, waitersToNotify) = lock.withLock {
            state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.requestedCaptures.append(RequestedCapture(windowID: windowID, maxSize: maxSize))
            let total = state.requestedCaptures.count
            var ready: [CheckedContinuation<Void, Never>] = []
            state.requestWaiters.removeAll { item in
                if total >= item.target {
                    ready.append(item.continuation)
                    return true
                }
                return false
            }
            return (state.holdCaptures, ready)
        }

        for waiter in waitersToNotify {
            waiter.resume()
        }

        if shouldHold {
            let waiterID = UUID()
            do {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        let immediate = lock.withLock { state -> Bool in
                            if !state.holdCaptures {
                                return true
                            }
                            state.resumeWaiters.append((id: waiterID, continuation: continuation))
                            return false
                        }
                        if immediate {
                            continuation.resume()
                        }
                    }
                } onCancel: {
                    let cancelled = self.lock.withLock { state -> CheckedContinuation<Void, Error>? in
                        guard let idx = state.resumeWaiters.firstIndex(where: { $0.id == waiterID }) else {
                            return nil
                        }
                        return state.resumeWaiters.remove(at: idx).continuation
                    }
                    cancelled?.resume(throwing: CancellationError())
                }
            } catch {
                return nil
            }
        }

        return lock.withLock { state in
            guard !state.simulatePermissionDenied else { return nil }
            return state.thumbnails[windowID] ?? state.defaultImage
        }
    }

    public func invalidate(windowID: WindowID) async {
        lock.withLock { $0.invalidatedWindowIDs.append(windowID) }
    }

    public func invalidate(windowIDs: [WindowID]) async {
        lock.withLock { $0.invalidatedWindowIDs.append(contentsOf: windowIDs) }
    }

    public func invalidateAll() async {
        lock.withLock { $0.invalidateAllCount += 1 }
    }
}

public final class FakeHapticFeedbackPerformer: HapticFeedbackPerforming, @unchecked Sendable {
    public struct RecordedEvent: Sendable, Equatable {
        public let pattern: NSHapticFeedbackManager.FeedbackPattern
        public let performanceTime: NSHapticFeedbackManager.PerformanceTime
    }

    private let lock = OSAllocatedUnfairLock<[RecordedEvent]>(initialState: [])

    public init() {}

    public var events: [RecordedEvent] {
        lock.withLock { $0 }
    }

    public var patterns: [NSHapticFeedbackManager.FeedbackPattern] {
        lock.withLock { $0.map(\.pattern) }
    }

    public func clear() {
        lock.withLock { $0.removeAll() }
    }

    @MainActor
    public func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        performanceTime: NSHapticFeedbackManager.PerformanceTime
    ) {
        lock.withLock {
            $0.append(RecordedEvent(pattern: pattern, performanceTime: performanceTime))
        }
    }
}

public final class FakeSnapWheelActionExecutor: SnapWheelActionExecuting, @unchecked Sendable {
    public struct RecordedExecution: Sendable, Equatable {
        public let target: SnapWheelActionTarget
        public let targetWindowID: WindowID?
        public let monitorDisplayID: CGDirectDisplayID?
    }

    private struct State {
        var executions: [RecordedExecution] = []
        var returnValue: Bool = true
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(returnValue: Bool = true) {
        self.lock = OSAllocatedUnfairLock(initialState: State(returnValue: returnValue))
    }

    public var executions: [RecordedExecution] {
        lock.withLock { $0.executions }
    }

    public func clear() {
        lock.withLock { $0.executions.removeAll() }
    }

    public func execute(
        _ target: SnapWheelActionTarget,
        targetWindowID: WindowID?,
        monitor: MonitorSnapshot?
    ) async -> Bool {
        lock.withLock { state in
            state.executions.append(
                RecordedExecution(
                    target: target,
                    targetWindowID: targetWindowID,
                    monitorDisplayID: monitor?.displayID
                )
            )
            return state.returnValue
        }
    }
}

public final class FakeSwitcherInputMonitor: SwitcherInputMonitoring, @unchecked Sendable {
    private struct State {
        var isRunning: Bool = false
        var startCount: Int = 0
        var stopCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    @MainActor
    private var flagsHandler: (@MainActor (ShortcutModifiers) -> Void)?
    @MainActor
    private var keyDownHandler: (@MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool)?

    public init() {}

    public var isRunning: Bool { lock.withLock { $0.isRunning } }
    public var startCount: Int { lock.withLock { $0.startCount } }
    public var stopCount: Int { lock.withLock { $0.stopCount } }

    @MainActor
    public func start(
        onFlagsChanged: @escaping @MainActor (ShortcutModifiers) -> Void,
        onKeyDown: @escaping @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool
    ) {
        flagsHandler = onFlagsChanged
        keyDownHandler = onKeyDown
        lock.withLock { state in
            state.isRunning = true
            state.startCount += 1
        }
    }

    @MainActor
    public func stop() {
        flagsHandler = nil
        keyDownHandler = nil
        lock.withLock { state in
            state.isRunning = false
            state.stopCount += 1
        }
    }

    @MainActor
    public func emitFlagsChanged(_ modifiers: ShortcutModifiers) {
        flagsHandler?(modifiers)
    }

    @MainActor
    @discardableResult
    public func emitKeyDown(_ event: SwitcherKeyEvent, modifiers: ShortcutModifiers = []) -> Bool {
        keyDownHandler?(event, modifiers) ?? false
    }
}

public final class FailableCloseWindowFrameApplier: WindowFrameApplying, @unchecked Sendable {
    private struct State: Sendable {
        var failingCloseWindowIDs: Set<WindowID>
        var closedAttemptIDs: [WindowID] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(failingCloseWindowIDs: Set<WindowID> = []) {
        self.lock = OSAllocatedUnfairLock(initialState: State(failingCloseWindowIDs: failingCloseWindowIDs))
    }

    public var closedAttemptIDs: [WindowID] {
        lock.withLock { $0.closedAttemptIDs }
    }

    public func setFailingCloseWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingCloseWindowIDs = ids }
    }

    public func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        AXMutationResult(
            windowID: windowID,
            pid: 100,
            requestedFrame: frame,
            appliedFrame: frame,
            succeeded: true,
            durationNanoseconds: 1
        )
    }

    public func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        var results: [AXMutationResult] = []
        for mutation in mutations {
            results.append(try await applyFrame(mutation.frame, to: mutation.windowID, animated: mutation.animated))
        }
        return results
    }

    public func raiseWindow(_ windowID: WindowID) async throws {}

    public func focusWindow(_ windowID: WindowID) async throws {}

    public func closeWindow(_ windowID: WindowID) async throws {
        let shouldFail = lock.withLock { state -> Bool in
            state.closedAttemptIDs.append(windowID)
            return state.failingCloseWindowIDs.contains(windowID)
        }
        if shouldFail {
            throw AXClientError.attributeUnsupported("AXCloseButton")
        }
    }
}

private struct WindowsSubjectBox: @unchecked Sendable {
    let rawValue: CurrentValueSubject<[TrackedWindow], Never>
}

private struct EventsSubjectBox: @unchecked Sendable {
    let rawValue: PassthroughSubject<WindowInventoryEvent, Never>
}

public final class OffMainThreadWindowTracker: WindowTrackingProviding, @unchecked Sendable {
    private struct State: Sendable {
        var windows: [TrackedWindow]
        var focusedWindowID: WindowID?
    }

    private nonisolated let lock: OSAllocatedUnfairLock<State>
    private nonisolated let windowsSubjectBox: WindowsSubjectBox
    private nonisolated let eventsSubjectBox = EventsSubjectBox(rawValue: PassthroughSubject<WindowInventoryEvent, Never>())

    public init(windows: [TrackedWindow] = [], focusedWindowID: WindowID? = nil) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                windows: windows,
                focusedWindowID: focusedWindowID ?? windows.first(where: \.isFocused)?.windowID
            )
        )
        self.windowsSubjectBox = WindowsSubjectBox(rawValue: CurrentValueSubject(windows))
    }

    public var windows: [TrackedWindow] {
        lock.withLock { $0.windows }
    }

    public var focusedWindowID: WindowID? {
        lock.withLock { $0.focusedWindowID }
    }

    public var windowsPublisher: AnyPublisher<[TrackedWindow], Never> {
        windowsSubjectBox.rawValue.eraseToAnyPublisher()
    }

    public var eventsPublisher: AnyPublisher<WindowInventoryEvent, Never> {
        eventsSubjectBox.rawValue.eraseToAnyPublisher()
    }

    public func window(for id: WindowID) -> TrackedWindow? {
        lock.withLock { state in
            state.windows.first(where: { $0.windowID == id })
        }
    }

    nonisolated public func emitOffMainThread(_ event: WindowInventoryEvent) {
        let snapshot: [TrackedWindow] = lock.withLock { state in
            switch event {
            case let .focusedWindowChanged(wid):
                state.focusedWindowID = wid
            case let .windowAdded(added):
                if let idx = state.windows.firstIndex(where: { $0.windowID == added.windowID }) {
                    state.windows[idx] = added
                } else {
                    state.windows.append(added)
                }
                if added.isFocused { state.focusedWindowID = added.windowID }
            case let .windowUpdated(updated):
                if let idx = state.windows.firstIndex(where: { $0.windowID == updated.windowID }) {
                    state.windows[idx] = updated
                }
                if updated.isFocused { state.focusedWindowID = updated.windowID }
            case let .windowClosed(closed):
                state.windows.removeAll { $0.windowID == closed.windowID }
            case let .snapshotUpdated(updated):
                state.windows = updated
                state.focusedWindowID = updated.first(where: \.isFocused)?.windowID
            }
            return state.windows
        }
        windowsSubjectBox.rawValue.send(snapshot)
        eventsSubjectBox.rawValue.send(event)
    }
}

public final class NonCancellableHeldCaptureProvider: ScreenCaptureProviding, @unchecked Sendable {
    private struct State {
        var image: CGImage
        var callCount: Int = 0
        var startedWaiters: [CheckedContinuation<Void, Never>] = []
        var releaseWaiters: [CheckedContinuation<Void, Never>] = []
        var released: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(image: CGImage) {
        self.lock = OSAllocatedUnfairLock(initialState: State(image: image))
    }

    public func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted = lock.withLock { state -> Bool in
                if state.callCount > 0 { return true }
                state.startedWaiters.append(continuation)
                return false
            }
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    public func releaseAll() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            let all = state.releaseWaiters
            state.releaseWaiters.removeAll()
            return all
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        let startedWaiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.callCount += 1
            let waiters = state.startedWaiters
            state.startedWaiters.removeAll()
            return waiters
        }
        for waiter in startedWaiters {
            waiter.resume()
        }

        await withCheckedContinuation { continuation in
            let immediate = lock.withLock { state -> Bool in
                if state.released { return true }
                state.releaseWaiters.append(continuation)
                return false
            }
            if immediate {
                continuation.resume()
            }
        }
        return lock.withLock { $0.image }
    }
}

public final class CancellationTrackingCaptureProvider: ScreenCaptureProviding, @unchecked Sendable {
    private struct State {
        var image: CGImage
        var startedCount: Int = 0
        var cancelledCount: Int = 0
        var activeCount: Int = 0
        var released: Bool = false
        var countedCancelledWaiterIDs: Set<UUID> = []
        var cancelledWaiterIDs: Set<UUID> = []
        var resumeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
        var idleWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(image: CGImage) {
        self.lock = OSAllocatedUnfairLock(initialState: State(image: image))
    }

    public var startedCount: Int {
        lock.withLock { $0.startedCount }
    }

    public var cancelledCount: Int {
        lock.withLock { $0.cancelledCount }
    }

    public var countsSnapshot: (started: Int, cancelled: Int, active: Int) {
        lock.withLock { ($0.startedCount, $0.cancelledCount, $0.activeCount) }
    }

    public func releaseAll() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Error>] in
            state.released = true
            let all = state.resumeWaiters.map(\.continuation)
            state.resumeWaiters.removeAll()
            return all
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func waitUntilAllCapturesFinish() async {
        await withCheckedContinuation { continuation in
            let isIdle = lock.withLock { state -> Bool in
                if state.activeCount == 0 {
                    return true
                }
                state.idleWaiters.append(continuation)
                return false
            }
            if isIdle {
                continuation.resume()
            }
        }
    }

    public func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        lock.withLock { state in
            state.startedCount += 1
            state.activeCount += 1
        }
        defer {
            let idleWaiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.activeCount = max(0, state.activeCount - 1)
                guard state.activeCount == 0 else { return [] }
                let waiters = state.idleWaiters
                state.idleWaiters.removeAll()
                return waiters
            }
            for waiter in idleWaiters {
                waiter.resume()
            }
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let (shouldResume, alreadyCancelled) = lock.withLock { state -> (Bool, Bool) in
                    if state.cancelledWaiterIDs.remove(waiterID) != nil {
                        return (false, true)
                    }
                    if state.released {
                        return (true, false)
                    }
                    state.resumeWaiters.append((id: waiterID, continuation: continuation))
                    return (false, false)
                }
                if alreadyCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if shouldResume {
                    continuation.resume()
                }
            }
        } onCancel: {
            let cancelledContinuation = self.lock.withLock { state -> CheckedContinuation<Void, Error>? in
                guard state.countedCancelledWaiterIDs.insert(waiterID).inserted else {
                    return nil
                }
                state.cancelledCount += 1
                guard let idx = state.resumeWaiters.firstIndex(where: { $0.id == waiterID }) else {
                    state.cancelledWaiterIDs.insert(waiterID)
                    return nil
                }
                return state.resumeWaiters.remove(at: idx).continuation
            }
            cancelledContinuation?.resume(throwing: CancellationError())
        }

        return lock.withLock { $0.image }
    }
}
