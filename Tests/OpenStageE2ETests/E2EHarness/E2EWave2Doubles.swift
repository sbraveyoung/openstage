import AppKit
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import Combine
import CoreGraphics
import Foundation
import os

// MARK: - 1. MenuBar Status Item Boundary Double

/// Headless `StatusItemProviding` double for `MenuBarManager` that avoids mutating `NSStatusBar.system`.
@MainActor
final class E2EFakeStatusItem: StatusItemProviding {
    var buttonTitle: String = "" {
        didSet { titleHistory.append(buttonTitle) }
    }

    var buttonImage: NSImage? {
        didSet {
            imageHistory.append(buttonImage)
            symbolNameHistory.append(buttonImage?.name())
        }
    }

    var toolTip: String? {
        didSet { toolTipHistory.append(toolTip) }
    }

    var menu: NSMenu?
    var isVisible: Bool = true

    private(set) var isRemoved: Bool = false
    private(set) var removeCallCount: Int = 0
    private(set) var titleHistory: [String] = []
    private(set) var imageHistory: [NSImage?] = []
    private(set) var symbolNameHistory: [String?] = []
    private(set) var toolTipHistory: [String?] = []
    private(set) var performedActions: [(title: String, tag: Int)] = []

    init(isVisible: Bool = true) {
        self.isVisible = isVisible
    }

    var menuItems: [NSMenuItem] {
        menu?.items ?? []
    }

    func menuItem(withTag tag: Int) -> NSMenuItem? {
        menuItems.first(where: { $0.tag == tag })
    }

    func menuItems(withTag tag: Int) -> [NSMenuItem] {
        menuItems.filter { $0.tag == tag }
    }

    func menuItem(withTitle title: String) -> NSMenuItem? {
        menuItems.first(where: { $0.title == title })
    }

    /// Triggers `NSMenuDelegate.menuNeedsUpdate(_:)` as AppKit does when the status menu opens.
    func simulateMenuOpen() {
        guard let menu else { return }
        menu.delegate?.menuNeedsUpdate?(menu)
    }

    /// Invokes a menu item's target/action directly without running an interactive `NSMenu` tracking loop.
    @discardableResult
    func performAction(on item: NSMenuItem) -> Bool {
        guard item.isEnabled,
              let action = item.action,
              let target = item.target as? NSObject else {
            return false
        }
        performedActions.append((title: item.title, tag: item.tag))
        _ = target.perform(action, with: item)
        return true
    }

    @discardableResult
    func clickMenuItem(withTag tag: Int) -> Bool {
        guard let item = menuItem(withTag: tag) else { return false }
        return performAction(on: item)
    }

    @discardableResult
    func clickMenuItem(withTitle title: String) -> Bool {
        guard let item = menuItem(withTitle: title) else { return false }
        return performAction(on: item)
    }

    func removeFromStatusBar() {
        isRemoved = true
        isVisible = false
        removeCallCount += 1
    }
}

// MARK: - 2. StagesBar Thumbnail Boundary Double

/// Deterministic `StagesBarThumbnailProviding` double returning synthetic `CGImage` fixtures or `nil`.
final class E2EFakeStagesBarThumbnailProvider: StagesBarThumbnailProviding, @unchecked Sendable {
    private struct State: Sendable {
        var returnNil: Bool
        var customImages: [WindowID: CGImage]
        var requestedWindowIDs: [WindowID] = []
        var requestedMaxSizes: [CGSize] = []
        var defaultSize: (width: Int, height: Int)
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        returnNil: Bool = false,
        customImages: [WindowID: CGImage] = [:],
        defaultWidth: Int = 2,
        defaultHeight: Int = 2
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                returnNil: returnNil,
                customImages: customImages,
                defaultSize: (max(1, defaultWidth), max(1, defaultHeight))
            )
        )
    }

    var requestedWindowIDs: [WindowID] {
        lock.withLock { $0.requestedWindowIDs }
    }

    var requestedMaxSizes: [CGSize] {
        lock.withLock { $0.requestedMaxSizes }
    }

    var requestCount: Int {
        lock.withLock { $0.requestedWindowIDs.count }
    }

    func requestCount(for windowID: WindowID) -> Int {
        lock.withLock { state in
            state.requestedWindowIDs.reduce(into: 0) { count, id in
                if id == windowID { count += 1 }
            }
        }
    }

    func setReturnNil(_ value: Bool) {
        lock.withLock { $0.returnNil = value }
    }

    func setThumbnail(_ image: CGImage?, for windowID: WindowID) {
        lock.withLock { $0.customImages[windowID] = image }
    }

    func resetTracking() {
        lock.withLock { state in
            state.requestedWindowIDs.removeAll()
            state.requestedMaxSizes.removeAll()
        }
    }

    static func makeSolidCGImage(width: Int = 2, height: Int = 2) -> CGImage? {
        let w = max(1, width)
        let h = max(1, height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        return context.makeImage()
    }

    func thumbnail(for windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        let (shouldReturnNil, custom, defaultSize) = lock.withLock {
            state -> (Bool, CGImage?, (width: Int, height: Int)) in
            state.requestedWindowIDs.append(windowID)
            state.requestedMaxSizes.append(maxSize)
            return (state.returnNil, state.customImages[windowID], state.defaultSize)
        }
        guard !shouldReturnNil else { return nil }
        if let custom { return custom }
        return Self.makeSolidCGImage(width: defaultSize.width, height: defaultSize.height)
    }
}

// MARK: - 3. Deterministic Clock & Sleep Controller

/// Thread-safe mutable clock for deterministic timestamp assertions in E2E tests.
final class E2EMutableClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(initialDate: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.lock = OSAllocatedUnfairLock(initialState: initialDate)
    }

    var now: Date {
        lock.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func set(_ date: Date) {
        lock.withLock { $0 = date }
    }
}

/// Deterministic async sleep controller for `StagesBarController` dwell/auto-hide timers without `Task.sleep`.
final class E2EDeterministicSleepController: @unchecked Sendable {
    private struct State: Sendable {
        var recordedDurations: [Duration] = []
        var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
        var cancelledIDs: Set<UUID> = []
        var countWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var recordedDurations: [Duration] {
        lock.withLock { $0.recordedDurations }
    }

    var pendingWaiterCount: Int {
        lock.withLock { $0.waiters.count }
    }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let (alreadyCancelled, satisfied) = lock.withLock {
                    state -> (Bool, [CheckedContinuation<Void, Never>]) in
                    if state.cancelledIDs.remove(waiterID) != nil {
                        return (true, [])
                    }
                    state.recordedDurations.append(duration)
                    state.waiters.append((id: waiterID, continuation: continuation))
                    let currentCount = state.recordedDurations.count
                    var ready: [CheckedContinuation<Void, Never>] = []
                    state.countWaiters.removeAll { item in
                        if currentCount >= item.target {
                            ready.append(item.continuation)
                            return true
                        }
                        return false
                    }
                    return (false, ready)
                }
                if alreadyCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                for item in satisfied {
                    item.resume()
                }
            }
        } onCancel: {
            self.cancelWaiter(id: waiterID)
        }
    }

    func waitUntilSleepCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let alreadySatisfied = lock.withLock { state -> Bool in
                if state.recordedDurations.count >= target {
                    return true
                }
                state.countWaiters.append((target: target, continuation: continuation))
                return false
            }
            if alreadySatisfied {
                continuation.resume()
            }
        }
    }

    @discardableResult
    func resumeNext() -> Bool {
        let waiter = lock.withLock { state -> CheckedContinuation<Void, Error>? in
            guard !state.waiters.isEmpty else { return nil }
            return state.waiters.removeFirst().continuation
        }
        guard let waiter else { return false }
        waiter.resume()
        return true
    }

    func resumeAll() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, Error>] in
            let current = state.waiters.map(\.continuation)
            state.waiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func cancelAll() {
        let (waiters, countWaiters) = lock.withLock {
            state -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<Void, Never>]) in
            let current = state.waiters.map(\.continuation)
            let counters = state.countWaiters.map(\.continuation)
            state.waiters.removeAll()
            state.countWaiters.removeAll()
            return (current, counters)
        }
        for waiter in waiters {
            waiter.resume(throwing: CancellationError())
        }
        for counter in countWaiters {
            counter.resume()
        }
    }

    private func cancelWaiter(id: UUID) {
        let waiter = lock.withLock { state -> CheckedContinuation<Void, Error>? in
            if let index = state.waiters.firstIndex(where: { $0.id == id }) {
                return state.waiters.remove(at: index).continuation
            }
            state.cancelledIDs.insert(id)
            return nil
        }
        waiter?.resume(throwing: CancellationError())
    }
}

// MARK: - 4. WindowSpaceBridge Compositor Freezer Adapter

/// Bridges `EnhancedUITransactionCoordinator` compositor freezes onto a shared `WindowSpaceBridge`
/// so `StageManager` and `WindowAccessibility` share the exact `CGSDisableUpdate`/`CGSReenableUpdate` depth.
final class E2EBridgeCompositorFreezer: CompositorUpdateFreezing, @unchecked Sendable {
    private struct State: Sendable {
        var activeTokens: Set<CompositorFreezeToken> = []
        var disableCallCount: Int = 0
        var reenableCallCount: Int = 0
    }

    let spaceBridge: WindowSpaceBridge
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(spaceBridge: WindowSpaceBridge) {
        self.spaceBridge = spaceBridge
    }

    var disableCallCount: Int { lock.withLock { $0.disableCallCount } }
    var reenableCallCount: Int { lock.withLock { $0.reenableCallCount } }
    var activeTokenCount: Int { lock.withLock { $0.activeTokens.count } }

    func disableUpdates() -> CompositorFreezeToken? {
        guard spaceBridge.freezeCompositor() else {
            return nil
        }
        let token = CompositorFreezeToken()
        lock.withLock { state in
            state.activeTokens.insert(token)
            state.disableCallCount += 1
        }
        return token
    }

    func reenableUpdates(_ token: CompositorFreezeToken) {
        let shouldThaw = lock.withLock { state -> Bool in
            state.reenableCallCount += 1
            return state.activeTokens.remove(token) != nil
        }
        if shouldThaw {
            _ = spaceBridge.thawCompositor()
        }
    }
}

// MARK: - 5. Gated WindowFrameApplying Boundary Double

/// Unified `WindowFrameApplying` boundary double supporting async hooks (`onApplyFrame`, `onApplyBatch`,
/// `onRaiseWindow`, `onFocusWindow`), RL5 batch backpressure gating, ordered operation logs, and fault injection.
final class E2EGatedWindowFrameApplier: WindowFrameApplying, @unchecked Sendable {
    enum RecordedOperation: Sendable, Equatable {
        case applyFrame(WindowID, CGRect, Bool)
        case raise(WindowID)
        case focus(WindowID)
        case close(WindowID)

        var label: String {
            switch self {
            case let .applyFrame(wid, _, _): return "frame:\(wid.rawValue)"
            case let .raise(wid): return "raise:\(wid.rawValue)"
            case let .focus(wid): return "focus:\(wid.rawValue)"
            case let .close(wid): return "close:\(wid.rawValue)"
            }
        }
    }

    private struct State: Sendable {
        var operations: [RecordedOperation] = []
        var appliedFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] = []
        var appliedSingleFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] = []
        var appliedBatches: [[WindowFrameMutation]] = []
        var latestFramesByWindow: [WindowID: CGRect] = [:]
        var raisedWindowIDs: [WindowID] = []
        var focusedWindowIDs: [WindowID] = []
        var closedWindowIDs: [WindowID] = []

        var shouldFailWrites: Bool = false
        var failingFrameWindowIDs: Set<WindowID> = []
        var failingRaiseWindowIDs: Set<WindowID> = []
        var failingFocusWindowIDs: Set<WindowID> = []
        var failingCloseWindowIDs: Set<WindowID> = []
        var injectedWriteError: AXClientError = .cannotComplete(1)

        var onApplyFrame: (@Sendable (WindowID, CGRect, Bool) async -> Void)?
        var onApplyBatch: (@Sendable ([WindowFrameMutation]) async -> Void)?
        var onRaiseWindow: (@Sendable (WindowID) async -> Void)?
        var onFocusWindow: (@Sendable (WindowID) async -> Void)?

        var gateEnabled: Bool = false
        var waitingForBatchEntry: CheckedContinuation<Void, Never>?
        var pendingBatchGate: CheckedContinuation<Void, Never>?
        var inFlightBatchCount: Int = 0
        var maxInFlightBatchCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var operations: [RecordedOperation] { lock.withLock { $0.operations } }
    var operationLabels: [String] { lock.withLock { $0.operations.map(\.label) } }
    var appliedFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] { lock.withLock { $0.appliedFrames } }
    var appliedSingleFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] { lock.withLock { $0.appliedSingleFrames } }
    var appliedBatches: [[WindowFrameMutation]] { lock.withLock { $0.appliedBatches } }
    var latestFramesByWindow: [WindowID: CGRect] { lock.withLock { $0.latestFramesByWindow } }
    var raisedWindowIDs: [WindowID] { lock.withLock { $0.raisedWindowIDs } }
    var raisedWindows: [WindowID] { lock.withLock { $0.raisedWindowIDs } }
    var focusedWindowIDs: [WindowID] { lock.withLock { $0.focusedWindowIDs } }
    var focusedWindows: [WindowID] { lock.withLock { $0.focusedWindowIDs } }
    var closedWindowIDs: [WindowID] { lock.withLock { $0.closedWindowIDs } }
    var closedWindows: [WindowID] { lock.withLock { $0.closedWindowIDs } }
    var inFlightBatchCount: Int { lock.withLock { $0.inFlightBatchCount } }
    var maxInFlightBatchCount: Int { lock.withLock { $0.maxInFlightBatchCount } }

    func setShouldFailWrites(_ fail: Bool) {
        lock.withLock { $0.shouldFailWrites = fail }
    }

    func setInjectedWriteError(_ error: AXClientError) {
        lock.withLock { $0.injectedWriteError = error }
    }

    func setFailingFrameWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingFrameWindowIDs = ids }
    }

    func setFailingRaiseWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingRaiseWindowIDs = ids }
    }

    func setFailingFocusWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingFocusWindowIDs = ids }
    }

    func setFailingCloseWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingCloseWindowIDs = ids }
    }

    func setOnApplyFrame(_ hook: (@Sendable (WindowID, CGRect, Bool) async -> Void)?) {
        lock.withLock { $0.onApplyFrame = hook }
    }

    func setOnApplyBatch(_ hook: (@Sendable ([WindowFrameMutation]) async -> Void)?) {
        lock.withLock { $0.onApplyBatch = hook }
    }

    func setOnRaiseWindow(_ hook: (@Sendable (WindowID) async -> Void)?) {
        lock.withLock { $0.onRaiseWindow = hook }
    }

    func setOnFocusWindow(_ hook: (@Sendable (WindowID) async -> Void)?) {
        lock.withLock { $0.onFocusWindow = hook }
    }

    /// Enables or disables holding inside `applyBatchFrames` until `releaseNextBatchGate()` is called.
    func setBatchGateEnabled(_ enabled: Bool) {
        let gateToRelease = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            state.gateEnabled = enabled
            if !enabled {
                let pending = state.pendingBatchGate
                state.pendingBatchGate = nil
                return pending
            }
            return nil
        }
        gateToRelease?.resume()
    }

    /// Waits until a caller enters `applyBatchFrames` while the batch gate is enabled.
    func waitUntilBatchEntered() async {
        let alreadyEntered = lock.withLock { $0.pendingBatchGate != nil }
        if alreadyEntered { return }

        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = lock.withLock { state -> Bool in
                if state.pendingBatchGate != nil {
                    return true
                }
                state.waitingForBatchEntry = continuation
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    /// Releases the currently gated `applyBatchFrames` call.
    func releaseNextBatchGate() {
        let gate = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            let current = state.pendingBatchGate
            state.pendingBatchGate = nil
            return current
        }
        gate?.resume()
    }

    func clear() {
        lock.withLock { state in
            state.operations.removeAll()
            state.appliedFrames.removeAll()
            state.appliedSingleFrames.removeAll()
            state.appliedBatches.removeAll()
            state.latestFramesByWindow.removeAll()
            state.raisedWindowIDs.removeAll()
            state.focusedWindowIDs.removeAll()
            state.closedWindowIDs.removeAll()
            state.maxInFlightBatchCount = 0
        }
    }

    func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        let hook = lock.withLock { $0.onApplyFrame }
        if let hook {
            await hook(windowID, frame, animated)
        }

        let failure = lock.withLock { state -> AXClientError? in
            if state.shouldFailWrites || state.failingFrameWindowIDs.contains(windowID) {
                return state.injectedWriteError
            }
            state.operations.append(.applyFrame(windowID, frame, animated))
            state.appliedSingleFrames.append((windowID, frame, animated))
            state.appliedFrames.append((windowID, frame, animated))
            state.latestFramesByWindow[windowID] = frame
            return nil
        }
        if let failure {
            throw failure
        }

        return AXMutationResult(
            windowID: windowID,
            pid: 1,
            requestedFrame: frame,
            appliedFrame: frame,
            succeeded: true,
            durationNanoseconds: 500
        )
    }

    func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        let (shouldGate, hook) = lock.withLock {
            state -> (Bool, (@Sendable ([WindowFrameMutation]) async -> Void)?) in
            state.inFlightBatchCount += 1
            state.maxInFlightBatchCount = max(state.maxInFlightBatchCount, state.inFlightBatchCount)
            return (state.gateEnabled, state.onApplyBatch)
        }

        if let hook {
            await hook(mutations)
        }

        if shouldGate {
            await withCheckedContinuation { continuation in
                let entryWaiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.pendingBatchGate = continuation
                    let waiter = state.waitingForBatchEntry
                    state.waitingForBatchEntry = nil
                    return waiter
                }
                entryWaiter?.resume()
            }
        }

        let failure = lock.withLock { state -> AXClientError? in
            state.inFlightBatchCount = max(0, state.inFlightBatchCount - 1)
            if state.shouldFailWrites || mutations.contains(where: { state.failingFrameWindowIDs.contains($0.windowID) }) {
                return state.injectedWriteError
            }
            state.appliedBatches.append(mutations)
            for mutation in mutations {
                state.operations.append(.applyFrame(mutation.windowID, mutation.frame, mutation.animated))
                state.appliedFrames.append((mutation.windowID, mutation.frame, mutation.animated))
                state.latestFramesByWindow[mutation.windowID] = mutation.frame
            }
            return nil
        }

        if let failure {
            throw failure
        }

        return mutations.map { mutation in
            AXMutationResult(
                windowID: mutation.windowID,
                pid: mutation.pid ?? 1,
                requestedFrame: mutation.frame,
                appliedFrame: mutation.frame,
                succeeded: true,
                durationNanoseconds: 500
            )
        }
    }

    func raiseWindow(_ windowID: WindowID) async throws {
        let (shouldFail, hook) = lock.withLock { state -> (Bool, (@Sendable (WindowID) async -> Void)?) in
            state.operations.append(.raise(windowID))
            state.raisedWindowIDs.append(windowID)
            return (state.failingRaiseWindowIDs.contains(windowID), state.onRaiseWindow)
        }
        if let hook {
            await hook(windowID)
        }
        if shouldFail {
            throw AXClientError.invalidWindowID(windowID)
        }
    }

    func focusWindow(_ windowID: WindowID) async throws {
        let (shouldFail, hook) = lock.withLock { state -> (Bool, (@Sendable (WindowID) async -> Void)?) in
            state.operations.append(.focus(windowID))
            state.focusedWindowIDs.append(windowID)
            return (state.failingFocusWindowIDs.contains(windowID), state.onFocusWindow)
        }
        if let hook {
            await hook(windowID)
        }
        if shouldFail {
            throw AXClientError.invalidWindowID(windowID)
        }
    }

    func closeWindow(_ windowID: WindowID) async throws {
        let shouldFail = lock.withLock { state -> Bool in
            state.operations.append(.close(windowID))
            state.closedWindowIDs.append(windowID)
            return state.failingCloseWindowIDs.contains(windowID)
        }
        if shouldFail {
            throw AXClientError.invalidWindowID(windowID)
        }
    }
}

// MARK: - 6. WindowTrackingProviding Double (Strictly for Isolated F11 Tests)

/// Lightweight `@MainActor` `WindowTrackingProviding` double for isolated `F11` tests that do not test `WindowTracker` itself.
@MainActor
final class E2EFakeWindowTracker: WindowTrackingProviding {
    private(set) var windows: [TrackedWindow]
    private(set) var focusedWindowID: WindowID?

    private let windowsSubject: CurrentValueSubject<[TrackedWindow], Never>
    private let eventsSubject = PassthroughSubject<WindowInventoryEvent, Never>()

    var windowsPublisher: AnyPublisher<[TrackedWindow], Never> {
        windowsSubject.eraseToAnyPublisher()
    }

    var eventsPublisher: AnyPublisher<WindowInventoryEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    init(windows: [TrackedWindow] = [], focusedWindowID: WindowID? = nil) {
        self.windows = windows
        self.focusedWindowID = focusedWindowID ?? windows.first(where: \.isFocused)?.windowID
        self.windowsSubject = CurrentValueSubject(windows)
    }

    func window(for id: WindowID) -> TrackedWindow? {
        windows.first(where: { $0.windowID == id })
    }

    func setWindows(
        _ newWindows: [TrackedWindow],
        focusedWindowID: WindowID? = nil,
        emitSnapshot: Bool = true
    ) {
        self.windows = newWindows
        self.focusedWindowID = focusedWindowID ?? newWindows.first(where: \.isFocused)?.windowID
        windowsSubject.send(newWindows)
        if emitSnapshot {
            eventsSubject.send(.snapshotUpdated(newWindows))
        }
    }

    func emit(_ event: WindowInventoryEvent) {
        switch event {
        case let .snapshotUpdated(updated):
            windows = updated
            focusedWindowID = updated.first(where: \.isFocused)?.windowID
            windowsSubject.send(updated)
        case let .windowAdded(added):
            if let idx = windows.firstIndex(where: { $0.windowID == added.windowID }) {
                windows[idx] = added
            } else {
                windows.append(added)
            }
            if added.isFocused {
                focusedWindowID = added.windowID
            }
            windowsSubject.send(windows)
        case let .windowUpdated(updated):
            if let idx = windows.firstIndex(where: { $0.windowID == updated.windowID }) {
                windows[idx] = updated
            } else {
                windows.append(updated)
            }
            if updated.isFocused {
                focusedWindowID = updated.windowID
            }
            windowsSubject.send(windows)
        case let .windowClosed(closed):
            windows.removeAll { $0.windowID == closed.windowID }
            if focusedWindowID == closed.windowID {
                focusedWindowID = windows.first(where: \.isFocused)?.windowID
            }
            windowsSubject.send(windows)
        case let .focusedWindowChanged(wid):
            focusedWindowID = wid
        }
        eventsSubject.send(event)
    }
}

// MARK: - 7. Wave 2 Layout & Stage Fixtures

/// Deterministic fixture builders for `MonitorSnapshot` (via `SafeAreaCalculator.compute`),
/// `TrackedWindow`, `WindowLayoutCandidate`, `AXWindowSnapshot`, and `Stage`.
enum E2ELayoutFixtures: Sendable {
    static func makeMonitor(
        displayID: CGDirectDisplayID = 1,
        index: Int = 1,
        uuid: String = "DISPLAY-PRIMARY-UUID",
        hardwareSerial: String? = "SN-PRIMARY",
        vendorID: UInt32 = 0x10AC,
        modelID: UInt32 = 0xA001,
        localizedName: String? = nil,
        nickname: String? = nil,
        appKitFrame: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
        appKitVisibleFrame: CGRect = CGRect(x: 0, y: 40, width: 1920, height: 1015),
        primaryDisplayHeight: CGFloat? = nil,
        spacingRule: DisplaySpacingRule = .zero,
        backingScaleFactor: CGFloat = 2.0,
        isMain: Bool = true,
        isBuiltIn: Bool? = nil,
        mirroredMasterDisplayID: CGDirectDisplayID? = nil
    ) -> MonitorSnapshot {
        let resolvedPrimaryHeight = primaryDisplayHeight ?? appKitFrame.height
        let safeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            primaryDisplayHeight: resolvedPrimaryHeight,
            spacing: spacingRule
        )
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(
                displayUUID: uuid,
                hardwareSerial: hardwareSerial,
                vendorID: vendorID,
                modelID: modelID
            ),
            index: index,
            localizedName: localizedName ?? "Display \(index)",
            nickname: nickname,
            frame: safeArea.cgFrame,
            visibleFrame: safeArea.cgVisibleFrame,
            safeAreaFrame: safeArea.cgSafeArea,
            appKitFrame: safeArea.appKitFrame,
            appKitVisibleFrame: safeArea.appKitVisibleFrame,
            appKitSafeAreaFrame: safeArea.appKitSafeArea,
            spacingRule: spacingRule,
            backingScaleFactor: backingScaleFactor,
            isMain: isMain,
            isBuiltIn: isBuiltIn ?? isMain,
            mirroredMasterDisplayID: mirroredMasterDisplayID
        )
    }

    static func makeDualMonitorPair(
        primarySpacing: DisplaySpacingRule = .zero,
        secondarySpacing: DisplaySpacingRule = .zero
    ) -> (primary: MonitorSnapshot, secondary: MonitorSnapshot) {
        let primary = makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PRIMARY-UUID",
            hardwareSerial: "SN-PRIMARY",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: primarySpacing,
            isMain: true
        )
        let secondary = makeMonitor(
            displayID: 2,
            index: 2,
            uuid: "DISPLAY-SECONDARY-UUID",
            hardwareSerial: "SN-SECONDARY",
            modelID: 0xA002,
            appKitFrame: CGRect(x: 1920, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 1080,
            spacingRule: secondarySpacing,
            isMain: false
        )
        return (primary, secondary)
    }

    static func makeDisplaySpaces(for monitors: [MonitorSnapshot]) -> [ManagedDisplaySpacesSnapshot] {
        monitors.enumerated().map { idx, mon in
            let spaceID = CGSSpaceID(idx * 10 + 1)
            return ManagedDisplaySpacesSnapshot(
                displayIdentifier: mon.fingerprint.displayUUID,
                currentSpaceID: spaceID,
                spaces: [
                    SkyLightSpaceDescriptor(
                        spaceID: spaceID,
                        type: .user,
                        uuid: "SPACE-\(idx + 1)"
                    )
                ]
            )
        }
    }

    static func makeAXWindowSnapshot(
        id: UInt32,
        pid: pid_t = 500,
        title: String? = "Window",
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        identifier: String? = nil,
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        isMinimized: Bool = false,
        isMain: Bool? = nil,
        isFocused: Bool = false,
        isFullscreen: Bool = false,
        isResizable: Bool = true,
        isMovable: Bool = true
    ) -> AXWindowSnapshot {
        AXWindowSnapshot(
            windowID: WindowID(id),
            pid: pid,
            title: title,
            role: role,
            subrole: subrole,
            identifier: identifier,
            frame: frame,
            isMinimized: isMinimized,
            isMain: isMain ?? isFocused,
            isFocused: isFocused,
            isFullscreen: isFullscreen,
            isResizable: isResizable,
            isMovable: isMovable
        )
    }

    static func makeTrackedWindow(
        id: UInt32,
        pid: pid_t = 500,
        bundleIdentifier: String? = "com.apple.Terminal",
        appName: String? = "Terminal",
        title: String = "Window",
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        displayStableKey: String? = nil,
        displayID: CGDirectDisplayID? = 1,
        isMinimized: Bool = false,
        isFocused: Bool = false,
        isMain: Bool? = nil,
        isFullscreen: Bool = false,
        isHiddenByApp: Bool = false,
        lastSeenAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> TrackedWindow {
        let wid = WindowID(id)
        let snapshot = AXWindowSnapshot(
            windowID: wid,
            pid: pid,
            title: title,
            role: role,
            subrole: subrole,
            frame: frame,
            isMinimized: isMinimized,
            isMain: isMain ?? isFocused,
            isFocused: isFocused,
            isFullscreen: isFullscreen
        )
        let fingerprint = WindowFingerprint(
            snapshot: snapshot,
            bundleIdentifier: bundleIdentifier,
            processName: appName
        )
        return TrackedWindow(
            windowID: wid,
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            title: title,
            frame: frame,
            displayStableKey: displayStableKey,
            displayID: displayID,
            isMinimized: isMinimized,
            isFocused: isFocused,
            isMain: isMain ?? isFocused,
            isFullscreen: isFullscreen,
            isHiddenByApp: isHiddenByApp,
            fingerprint: fingerprint,
            lastSeenAt: lastSeenAt
        )
    }

    static func makeLayoutCandidate(
        id: UInt32,
        pid: pid_t = 500,
        bundleIdentifier: String? = "com.apple.Terminal",
        appName: String? = "Terminal",
        title: String = "Window",
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        displayStableKey: String? = nil,
        isMinimized: Bool = false,
        isFullscreen: Bool = false,
        isHiddenByApp: Bool = false,
        isResizable: Bool = true,
        isMovable: Bool = true
    ) -> WindowLayoutCandidate {
        WindowLayoutCandidate(
            windowID: WindowID(id),
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            title: title,
            role: role,
            subrole: subrole,
            frame: frame,
            displayStableKey: displayStableKey,
            isMinimized: isMinimized,
            isFullscreen: isFullscreen,
            isHiddenByApp: isHiddenByApp,
            isResizable: isResizable,
            isMovable: isMovable
        )
    }

    static func makeStage(
        id: StageID = StageID(),
        name: String = "Stage 1",
        mode: DefaultWindowMode = .native,
        trackedWindows: [TrackedWindow] = [],
        orderIndex: Int = 0,
        isPinned: Bool = false,
        primaryDisplayKey: String? = nil,
        focusedWindowID: WindowID? = nil,
        focusedWindowByDisplay: [String: WindowID] = [:],
        zOrderWindowIDs: [WindowID]? = nil,
        nativeSpaceID: CGSSpaceID? = nil,
        lastActiveAt: Date? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> Stage {
        let windowIDs = trackedWindows.map(\.windowID)
        var records: [WindowID: WindowIdentityRecord] = [:]
        for tracked in trackedWindows {
            records[tracked.windowID] = Stage.identityRecord(from: tracked)
        }
        let resolvedFocused = focusedWindowID
            ?? trackedWindows.first(where: \.isFocused)?.windowID
            ?? windowIDs.last
        return Stage(
            id: id,
            name: name,
            mode: mode,
            windows: windowIDs,
            windowRecords: records,
            orderIndex: orderIndex,
            isPinned: isPinned,
            primaryDisplayKey: primaryDisplayKey,
            focusedWindowID: resolvedFocused,
            focusedWindowByDisplay: focusedWindowByDisplay,
            zOrderWindowIDs: zOrderWindowIDs ?? windowIDs,
            nativeSpaceID: nativeSpaceID,
            lastActiveAt: lastActiveAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
