import AppKit
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import os

// MARK: - 1. Deterministic CGImage Fixture Helper

enum E2ETestImages {
    static func makeSolidCGImage(
        width: Int = 4,
        height: Int = 4,
        red: UInt8 = 210,
        green: UInt8 = 110,
        blue: UInt8 = 40
    ) -> CGImage {
        let resolvedWidth = max(1, width)
        let resolvedHeight = max(1, height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = resolvedWidth * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * resolvedHeight)
        for y in 0..<resolvedHeight {
            for x in 0..<resolvedWidth {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = red
                pixels[offset + 1] = green
                pixels[offset + 2] = blue
                pixels[offset + 3] = 255
            }
        }
        let image: CGImage? = pixels.withUnsafeMutableBytes { ptr in
            guard let context = CGContext(
                data: ptr.baseAddress,
                width: resolvedWidth,
                height: resolvedHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            return context.makeImage()
        }
        precondition(image != nil, "E2ETestImages.makeSolidCGImage failed to create CGImage")
        return image!
    }
}

// MARK: - 2. M5 ScreenCaptureProviding Boundary Double

final class E2EFakeScreenCaptureProvider: ScreenCaptureProviding, @unchecked Sendable {
    struct CaptureCall: Sendable, Equatable {
        let windowID: WindowID
        let pixelSize: CGSize
        let options: ThumbnailCaptureOptions
    }

    private struct State: Sendable {
        var imagesByWindowID: [WindowID: CGImage] = [:]
        var errorsByWindowID: [WindowID: ScreenCaptureError] = [:]
        var globalError: ScreenCaptureError?
        var captureCalls: [CaptureCall] = []
        var holdCaptures: Bool = false
        var countWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var resumeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var captureCalls: [CaptureCall] {
        lock.withLock { $0.captureCalls }
    }

    func captureCount(for windowID: WindowID) -> Int {
        lock.withLock { state in
            state.captureCalls.reduce(into: 0) { count, call in
                if call.windowID == windowID {
                    count += 1
                }
            }
        }
    }

    func setImage(_ image: CGImage?, for windowID: WindowID) {
        lock.withLock { $0.imagesByWindowID[windowID] = image }
    }

    func setError(_ error: ScreenCaptureError?, for windowID: WindowID) {
        lock.withLock { $0.errorsByWindowID[windowID] = error }
    }

    func setGlobalError(_ error: ScreenCaptureError?) {
        lock.withLock { $0.globalError = error }
    }

    func setHoldCaptures(_ hold: Bool) {
        lock.withLock { $0.holdCaptures = hold }
    }

    func clearCalls() {
        lock.withLock { $0.captureCalls.removeAll() }
    }

    func waitUntilCaptureCount(_ target: Int) async {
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

    func releaseAllCaptures() {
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

    func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        let (shouldHold, countWaitersToResume) = lock.withLock {
            state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.captureCalls.append(
                CaptureCall(windowID: windowID, pixelSize: pixelSize, options: options)
            )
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

// MARK: - 3. M5 WindowThumbnailProviding Boundary Double

final class E2EFakeWindowThumbnailProvider: WindowThumbnailProviding, @unchecked Sendable {
    struct RequestedCapture: Sendable, Equatable {
        let windowID: WindowID
        let maxSize: CGSize
    }

    private struct State: Sendable {
        var thumbnails: [WindowID: CGImage] = [:]
        var defaultImage: CGImage?
        var requestedCaptures: [RequestedCapture] = []
        var invalidatedWindowIDs: [WindowID] = []
        var invalidateAllCount: Int = 0
        var simulatePermissionDenied: Bool
        var holdCaptures: Bool = false
        var requestWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var resumeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(defaultImage: CGImage? = nil, simulatePermissionDenied: Bool = false) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                defaultImage: defaultImage,
                simulatePermissionDenied: simulatePermissionDenied
            )
        )
    }

    var requestedCaptures: [RequestedCapture] {
        lock.withLock { $0.requestedCaptures }
    }

    var invalidatedWindowIDs: [WindowID] {
        lock.withLock { $0.invalidatedWindowIDs }
    }

    var invalidateAllCount: Int {
        lock.withLock { $0.invalidateAllCount }
    }

    func setThumbnail(_ image: CGImage?, for windowID: WindowID) {
        lock.withLock { $0.thumbnails[windowID] = image }
    }

    func setDefaultImage(_ image: CGImage?) {
        lock.withLock { $0.defaultImage = image }
    }

    func setSimulatePermissionDenied(_ denied: Bool) {
        lock.withLock { $0.simulatePermissionDenied = denied }
    }

    func setHoldCaptures(_ hold: Bool) {
        lock.withLock { $0.holdCaptures = hold }
    }

    func waitUntilRequestCount(_ target: Int) async {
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

    func releaseAllCaptures() {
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

    func cachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        lock.withLock { state in
            guard !state.simulatePermissionDenied else { return nil }
            return state.thumbnails[windowID] ?? state.defaultImage
        }
    }

    func captureThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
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

    func invalidate(windowID: WindowID) async {
        lock.withLock { $0.invalidatedWindowIDs.append(windowID) }
    }

    func invalidate(windowIDs: [WindowID]) async {
        lock.withLock { $0.invalidatedWindowIDs.append(contentsOf: windowIDs) }
    }

    func invalidateAll() async {
        lock.withLock { $0.invalidateAllCount += 1 }
    }
}

// MARK: - 4. M5 HapticFeedbackPerforming Boundary Double

final class E2EFakeHapticFeedbackPerformer: HapticFeedbackPerforming, @unchecked Sendable {
    struct RecordedEvent: Sendable, Equatable {
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        let performanceTime: NSHapticFeedbackManager.PerformanceTime
    }

    private let lock = OSAllocatedUnfairLock<[RecordedEvent]>(initialState: [])

    init() {}

    var events: [RecordedEvent] {
        lock.withLock { $0 }
    }

    var patterns: [NSHapticFeedbackManager.FeedbackPattern] {
        lock.withLock { $0.map(\.pattern) }
    }

    func clear() {
        lock.withLock { $0.removeAll() }
    }

    @MainActor
    func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        performanceTime: NSHapticFeedbackManager.PerformanceTime
    ) {
        lock.withLock {
            $0.append(RecordedEvent(pattern: pattern, performanceTime: performanceTime))
        }
    }
}

// MARK: - 5. M5 SwitcherInputMonitoring Boundary Double

final class E2EFakeSwitcherInputMonitor: SwitcherInputMonitoring, @unchecked Sendable {
    private struct State: Sendable {
        var isRunning: Bool = false
        var startCount: Int = 0
        var stopCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    @MainActor
    private var flagsHandler: (@MainActor (ShortcutModifiers) -> Void)?
    @MainActor
    private var keyDownHandler: (@MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool)?

    init() {}

    var isRunning: Bool { lock.withLock { $0.isRunning } }
    var startCount: Int { lock.withLock { $0.startCount } }
    var stopCount: Int { lock.withLock { $0.stopCount } }

    @MainActor
    func start(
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
    func stop() {
        flagsHandler = nil
        keyDownHandler = nil
        lock.withLock { state in
            state.isRunning = false
            state.stopCount += 1
        }
    }

    @MainActor
    func emitFlagsChanged(_ modifiers: ShortcutModifiers) {
        flagsHandler?(modifiers)
    }

    @MainActor
    @discardableResult
    func emitKeyDown(_ event: SwitcherKeyEvent, modifiers: ShortcutModifiers = []) -> Bool {
        keyDownHandler?(event, modifiers) ?? false
    }
}

// MARK: - 6. M6 WorkspaceNotificationObserving Boundary Double

final class E2EFakeWorkspaceNotificationObserver: WorkspaceNotificationObserving, @unchecked Sendable {
    private struct State: Sendable {
        var startCount: Int = 0
        var stopCount: Int = 0
        var handler: (@Sendable (SleepWakeLifecycleEvent) -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var startCount: Int {
        lock.withLock { $0.startCount }
    }

    var stopCount: Int {
        lock.withLock { $0.stopCount }
    }

    func startObserving(handler: @escaping @Sendable (SleepWakeLifecycleEvent) -> Void) {
        lock.withLock { state in
            state.startCount += 1
            state.handler = handler
        }
    }

    func stopObserving() {
        lock.withLock { state in
            state.stopCount += 1
            state.handler = nil
        }
    }

    func emit(_ event: SleepWakeLifecycleEvent) {
        let handler = lock.withLock { $0.handler }
        handler?(event)
    }
}

// MARK: - 7. M6 WorkspaceAppLaunching Boundary Double

final class E2EFakeWorkspaceAppLauncher: WorkspaceAppLaunching, @unchecked Sendable {
    private struct State: Sendable {
        var runningBundleIDs: Set<String>
        var launchRequests: [WorkspaceAppLaunchRequest] = []
        var failingBundleIDs: Set<String> = []
        var onLaunch: (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initiallyRunning: [String] = []) {
        let normalized = Set(initiallyRunning.map { $0.lowercased() })
        self.lock = OSAllocatedUnfairLock(initialState: State(runningBundleIDs: normalized))
    }

    var launchRequests: [WorkspaceAppLaunchRequest] {
        lock.withLock { $0.launchRequests }
    }

    func setRunning(_ running: Bool, bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        lock.withLock { state in
            if running {
                state.runningBundleIDs.insert(key)
            } else {
                state.runningBundleIDs.remove(key)
            }
        }
    }

    func setFailing(_ failing: Bool, bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        lock.withLock { state in
            if failing {
                state.failingBundleIDs.insert(key)
            } else {
                state.failingBundleIDs.remove(key)
            }
        }
    }

    func setOnLaunch(_ hook: (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?) {
        lock.withLock { $0.onLaunch = hook }
    }

    func isApplicationRunning(bundleIdentifier: String) -> Bool {
        let key = bundleIdentifier.lowercased()
        return lock.withLock { $0.runningBundleIDs.contains(key) }
    }

    func launchApplication(_ request: WorkspaceAppLaunchRequest) async throws {
        let key = request.bundleIdentifier.lowercased()
        let (shouldFail, hook) = lock.withLock {
            state -> (Bool, (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?) in
            state.launchRequests.append(request)
            return (state.failingBundleIDs.contains(key), state.onLaunch)
        }
        if shouldFail {
            throw WorkspaceRestoreEngineError.launchFailed(
                bundleID: request.bundleIdentifier,
                reason: "Injected launch failure"
            )
        }
        _ = lock.withLock { $0.runningBundleIDs.insert(key) }
        if let hook {
            await hook(request)
        }
    }
}

// MARK: - 8. M6 AppleScriptExecuting Boundary Double

final class E2EFakeAppleScriptExecutor: AppleScriptExecuting, @unchecked Sendable {
    struct RecordedCall: Sendable, Equatable {
        let script: String
        let timeout: Duration
    }

    private struct State: Sendable {
        var recordedCalls: [RecordedCall] = []
        var handlers: [@Sendable (String, Duration) throws -> AppleScriptExecutionResult] = []
        var defaultResult = AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var recordedCalls: [RecordedCall] {
        lock.withLock { $0.recordedCalls }
    }

    func clearCalls() {
        lock.withLock { $0.recordedCalls.removeAll() }
    }

    func setDefaultResult(_ result: AppleScriptExecutionResult) {
        lock.withLock { $0.defaultResult = result }
    }

    func enqueueResult(_ result: AppleScriptExecutionResult) {
        enqueueHandler { _, _ in result }
    }

    func enqueueHandler(
        _ handler: @escaping @Sendable (String, Duration) throws -> AppleScriptExecutionResult
    ) {
        lock.withLock { $0.handlers.append(handler) }
    }

    func execute(script: String, timeout: Duration) async throws -> AppleScriptExecutionResult {
        let handler = lock.withLock {
            state -> (@Sendable (String, Duration) throws -> AppleScriptExecutionResult)? in
            state.recordedCalls.append(RecordedCall(script: script, timeout: timeout))
            if !state.handlers.isEmpty {
                return state.handlers.removeFirst()
            }
            return nil
        }
        if let handler {
            return try handler(script, timeout)
        }
        return lock.withLock { $0.defaultResult }
    }
}

// MARK: - 9. M5 & M6 Real-Engine E2E Harnesses

@MainActor
final class E2EM5Harness {
    let workspace: E2ETempWorkspace
    let clock: E2EMutableClock
    let topologyProvider: E2EFakeDisplayTopologyProvider
    let fakeBridge: E2EFakeSkyLightBridge
    let spaceBridge: WindowSpaceBridge
    let stashJournal: WindowStashJournal
    let windowStash: WindowSpaceStash
    let nativeSpaceCoordinator: NativeSpaceCoordinator
    let desktopExposure: E2EFakeDesktopExposureProvider
    let stageStore: StageStore
    let windowTracker: E2EFakeWindowTracker
    let applier: E2EGatedWindowFrameApplier
    let stageManager: StageManager
    let actionDispatcher: E2ERecordingActionDispatcher
    let snapEngine: SnapEngine
    let snapOverlayController: SnapOverlayController
    let presetStore: TabbedLayoutPresetStore
    let snapWheelConfigStore: SnapWheelConfigStore
    let hapticPerformer: E2EFakeHapticFeedbackPerformer
    let hapticTicker: SnapWheelHapticTicker
    let snapWheelActionExecutor: LiveSnapWheelActionExecutor
    let snapWheelController: SnapWheelController
    let snapWheelEditorViewModel: SnapWheelEditorViewModel
    let snapWheelEditorPresenter: SnapWheelLayoutEditorPresenter
    let screenCaptureProvider: E2EFakeScreenCaptureProvider
    let realThumbnailProvider: WindowThumbnailProvider
    let switcherInputMonitor: E2EFakeSwitcherInputMonitor
    let switcherController: SwitcherController

    private let wheelUptimeLock: OSAllocatedUnfairLock<TimeInterval>
    private let cursorLocationBox: CursorLocationBox
    private let permissionFlagLock: OSAllocatedUnfairLock<Bool>
    private let modifiersFlagLock: OSAllocatedUnfairLock<ShortcutModifiers>

    private final class CursorLocationBox: @unchecked Sendable {
        private let lock: OSAllocatedUnfairLock<CGPoint>

        init(_ point: CGPoint) {
            self.lock = OSAllocatedUnfairLock(initialState: point)
        }

        var point: CGPoint {
            get { lock.withLock { $0 } }
            set { lock.withLock { $0 = newValue } }
        }
    }

    init(
        prefix: String = "e2e-m5",
        monitors: [MonitorSnapshot] = [E2ELayoutFixtures.makeMonitor()],
        initialWindows: [TrackedWindow] = [],
        focusedWindowID: WindowID? = nil,
        snapConfiguration: SnapConfiguration = SnapConfiguration(),
        thumbnailConfiguration: WindowThumbnailConfiguration = WindowThumbnailConfiguration(),
        initialSnapWheelConfig: SnapWheelConfiguration = .defaultPreset,
        hapticsEnabled: Bool = true,
        hapticDebounceInterval: TimeInterval = 0.025,
        initialWheelUptime: TimeInterval = 100.0,
        initialCursorLocation: CGPoint = CGPoint(x: 960, y: 540),
        initialScreenCapturePermission: Bool = true,
        initialModifiers: ShortcutModifiers = [],
        thumbnailMaxSize: CGSize = CGSize(width: 320, height: 200),
        gridColumns: Int = 4,
        thumbnailProviderOverride: (any WindowThumbnailProviding)? = nil,
        onApplyBentoPreset: (@Sendable (UUID, MonitorSnapshot?) async -> Bool)? = nil
    ) {
        let workspace = E2ETempWorkspace(prefix: prefix)
        let clock = E2EMutableClock()
        let wheelUptimeLock = OSAllocatedUnfairLock<TimeInterval>(initialState: initialWheelUptime)
        let cursorLocationBox = CursorLocationBox(initialCursorLocation)
        let permissionFlagLock = OSAllocatedUnfairLock<Bool>(initialState: initialScreenCapturePermission)
        let modifiersFlagLock = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: initialModifiers)

        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: monitors)
        let managedDisplays = E2ELayoutFixtures.makeDisplaySpaces(for: monitors)
        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full, managedDisplays: managedDisplays)
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9500,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            now: { clock.now }
        )
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            now: { clock.now }
        )
        let desktopExposure = E2EFakeDesktopExposureProvider()
        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let windowTracker = E2EFakeWindowTracker(
            windows: initialWindows,
            focusedWindowID: focusedWindowID ?? initialWindows.first(where: \.isFocused)?.windowID ?? initialWindows.first?.windowID
        )
        let applier = E2EGatedWindowFrameApplier()
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            stashJournal: stashJournal,
            now: { clock.now }
        )

        let actionDispatcher = E2ERecordingActionDispatcher()
        let snapEngine = SnapEngine(configuration: snapConfiguration)
        let snapOverlayController = SnapOverlayController(
            snapEngine: snapEngine,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        let presetStore = TabbedLayoutPresetStore(
            fileURL: workspace.paths.tabbedPresetsURL,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let snapWheelConfigStore = SnapWheelConfigStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            initialConfiguration: initialSnapWheelConfig,
            now: { clock.now }
        )
        let hapticPerformer = E2EFakeHapticFeedbackPerformer()
        let hapticTicker = SnapWheelHapticTicker(
            performer: hapticPerformer,
            enableHaptics: hapticsEnabled,
            debounceInterval: hapticDebounceInterval,
            now: { wheelUptimeLock.withLock { $0 } }
        )
        let snapWheelActionExecutor = LiveSnapWheelActionExecutor(
            snapEngine: snapEngine,
            windowAccessibility: applier,
            actionDispatcher: actionDispatcher,
            presetStore: presetStore,
            onApplyBentoPreset: onApplyBentoPreset
        )
        let snapWheelController = SnapWheelController(
            configStore: snapWheelConfigStore,
            snapEngine: snapEngine,
            snapOverlayController: snapOverlayController,
            topologyProvider: topologyProvider,
            desktopExposure: desktopExposure,
            hapticTicker: hapticTicker,
            actionExecutor: snapWheelActionExecutor,
            windowTracker: windowTracker,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { wheelUptimeLock.withLock { $0 } },
            cursorLocationProvider: { cursorLocationBox.point }
        )
        let snapWheelEditorViewModel = SnapWheelEditorViewModel(
            configStore: snapWheelConfigStore,
            presetStore: presetStore
        )
        let snapWheelEditorPresenter = SnapWheelLayoutEditorPresenter(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        let screenCaptureProvider = E2EFakeScreenCaptureProvider()
        let realThumbnailProvider = WindowThumbnailProvider(
            captureProvider: screenCaptureProvider,
            permissionCheck: { permissionFlagLock.withLock { $0 } },
            configuration: thumbnailConfiguration,
            now: { clock.now }
        )
        let switcherInputMonitor = E2EFakeSwitcherInputMonitor()
        let switcherController = SwitcherController(
            stageManager: stageManager,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            thumbnailProvider: thumbnailProviderOverride ?? realThumbnailProvider,
            topologyProvider: topologyProvider,
            desktopExposure: desktopExposure,
            inputMonitor: switcherInputMonitor,
            currentModifiers: { modifiersFlagLock.withLock { $0 } },
            permissionCheck: { permissionFlagLock.withLock { $0 } },
            thumbnailMaxSize: thumbnailMaxSize,
            gridColumns: gridColumns,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )

        self.workspace = workspace
        self.clock = clock
        self.topologyProvider = topologyProvider
        self.fakeBridge = fakeBridge
        self.spaceBridge = spaceBridge
        self.stashJournal = stashJournal
        self.windowStash = windowStash
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.desktopExposure = desktopExposure
        self.stageStore = stageStore
        self.windowTracker = windowTracker
        self.applier = applier
        self.stageManager = stageManager
        self.actionDispatcher = actionDispatcher
        self.snapEngine = snapEngine
        self.snapOverlayController = snapOverlayController
        self.presetStore = presetStore
        self.snapWheelConfigStore = snapWheelConfigStore
        self.hapticPerformer = hapticPerformer
        self.hapticTicker = hapticTicker
        self.snapWheelActionExecutor = snapWheelActionExecutor
        self.snapWheelController = snapWheelController
        self.snapWheelEditorViewModel = snapWheelEditorViewModel
        self.snapWheelEditorPresenter = snapWheelEditorPresenter
        self.screenCaptureProvider = screenCaptureProvider
        self.realThumbnailProvider = realThumbnailProvider
        self.switcherInputMonitor = switcherInputMonitor
        self.switcherController = switcherController
        self.wheelUptimeLock = wheelUptimeLock
        self.cursorLocationBox = cursorLocationBox
        self.permissionFlagLock = permissionFlagLock
        self.modifiersFlagLock = modifiersFlagLock
    }

    nonisolated var wheelUptime: TimeInterval {
        wheelUptimeLock.withLock { $0 }
    }

    func setWheelUptime(_ value: TimeInterval) {
        wheelUptimeLock.withLock { $0 = value }
    }

    func advanceWheelUptime(by seconds: TimeInterval) {
        wheelUptimeLock.withLock { $0 += seconds }
    }

    func setCursorLocation(_ point: CGPoint) {
        cursorLocationBox.point = point
    }

    func setScreenCapturePermission(_ granted: Bool) {
        permissionFlagLock.withLock { $0 = granted }
    }

    func setCurrentModifiers(_ modifiers: ShortcutModifiers) {
        modifiersFlagLock.withLock { $0 = modifiers }
    }

    func teardown() {
        snapWheelController.teardown()
        snapOverlayController.dismiss()
        snapWheelEditorPresenter.close()
        switcherController.teardown()
        stageManager.shutdownCleanly()
        workspace.cleanup()
    }
}

@MainActor
final class E2EM6Harness {
    let workspace: E2ETempWorkspace
    let clock: E2EMutableClock
    let sleepController: E2EDeterministicSleepController
    let topologyProvider: E2EFakeDisplayTopologyProvider
    let fakeBridge: E2EFakeSkyLightBridge
    let spaceBridge: WindowSpaceBridge
    let stashJournal: WindowStashJournal
    let windowStash: WindowSpaceStash
    let nativeSpaceCoordinator: NativeSpaceCoordinator
    let desktopExposure: E2EFakeDesktopExposureProvider
    let stageStore: StageStore
    let windowTracker: E2EFakeWindowTracker
    let applier: E2EGatedWindowFrameApplier
    let stageManager: StageManager
    let behaviorRules: WindowBehaviorRules
    let layoutUndoStack: LayoutUndoStack
    let notificationObserver: E2EFakeWorkspaceNotificationObserver
    let sleepWakeGate: PreSleepTransitionGate
    let topologyResolver: ContinuityTopologyResolver
    let holdingStage: DisplayHoldingStage
    let continuityCoordinator: WorkspaceContinuityCoordinator
    let appLauncher: E2EFakeWorkspaceAppLauncher
    let scriptExecutor: E2EFakeAppleScriptExecutor
    let browserScripting: BrowserTabScripting
    let savedSetupLibrary: SavedSetupLibrary
    let restoreEngine: WorkspaceRestoreEngine

    init(
        prefix: String = "e2e-m6",
        monitors: [MonitorSnapshot] = [E2ELayoutFixtures.makeMonitor()],
        initialWindows: [TrackedWindow] = [],
        focusedWindowID: WindowID? = nil,
        wakeSettleDuration: TimeInterval = 0.75,
        treatScreenSleepAsSleep: Bool = true,
        initiallyRunningBundleIDs: [String] = [],
        restoreConfiguration: WorkspaceRestoreConfiguration = WorkspaceRestoreConfiguration(
            appReadinessTimeoutSeconds: 5.0,
            readinessPollInterval: .milliseconds(50),
            restoreBrowserTabs: true,
            respectRedLine4Gates: true
        ),
        behaviorRules: WindowBehaviorRules = WindowBehaviorRules(),
        browserScriptTimeout: Duration = .seconds(5)
    ) {
        let workspace = E2ETempWorkspace(prefix: prefix)
        let clock = E2EMutableClock()
        let sleepController = E2EDeterministicSleepController()
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: monitors)
        let managedDisplays = E2ELayoutFixtures.makeDisplaySpaces(for: monitors)
        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full, managedDisplays: managedDisplays)
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9600,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            now: { clock.now }
        )
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            now: { clock.now }
        )
        let desktopExposure = E2EFakeDesktopExposureProvider()
        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let windowTracker = E2EFakeWindowTracker(
            windows: initialWindows,
            focusedWindowID: focusedWindowID ?? initialWindows.first(where: \.isFocused)?.windowID ?? initialWindows.first?.windowID
        )
        let applier = E2EGatedWindowFrameApplier()
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            stashJournal: stashJournal,
            now: { clock.now }
        )

        let layoutUndoStack = LayoutUndoStack()
        let notificationObserver = E2EFakeWorkspaceNotificationObserver()
        let sleepWakeGate = PreSleepTransitionGate(
            observer: notificationObserver,
            wakeSettleDuration: wakeSettleDuration,
            treatScreenSleepAsSleep: treatScreenSleepAsSleep,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        let topologyResolver = ContinuityTopologyResolver()
        let holdingStage = DisplayHoldingStage(now: { clock.now })
        let continuityCoordinator = WorkspaceContinuityCoordinator(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            stageCoordinator: stageManager,
            stageStore: stageStore,
            frameApplier: applier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: behaviorRules,
            sleepWakeGate: sleepWakeGate,
            topologyResolver: topologyResolver,
            holdingStage: holdingStage,
            layoutUndoStack: layoutUndoStack,
            now: { clock.now }
        )

        let appLauncher = E2EFakeWorkspaceAppLauncher(initiallyRunning: initiallyRunningBundleIDs)
        let scriptExecutor = E2EFakeAppleScriptExecutor()
        let browserScripting = BrowserTabScripting(
            executor: scriptExecutor,
            defaultTimeout: browserScriptTimeout
        )
        let savedSetupLibrary = SavedSetupLibrary(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let restoreEngine = WorkspaceRestoreEngine(
            stageCoordinator: stageManager,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: behaviorRules,
            sleepWakeGate: sleepWakeGate,
            appLauncher: appLauncher,
            displayHolder: holdingStage,
            browserScripting: browserScripting,
            topologyResolver: topologyResolver,
            configuration: restoreConfiguration,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )

        self.workspace = workspace
        self.clock = clock
        self.sleepController = sleepController
        self.topologyProvider = topologyProvider
        self.fakeBridge = fakeBridge
        self.spaceBridge = spaceBridge
        self.stashJournal = stashJournal
        self.windowStash = windowStash
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.desktopExposure = desktopExposure
        self.stageStore = stageStore
        self.windowTracker = windowTracker
        self.applier = applier
        self.stageManager = stageManager
        self.behaviorRules = behaviorRules
        self.layoutUndoStack = layoutUndoStack
        self.notificationObserver = notificationObserver
        self.sleepWakeGate = sleepWakeGate
        self.topologyResolver = topologyResolver
        self.holdingStage = holdingStage
        self.continuityCoordinator = continuityCoordinator
        self.appLauncher = appLauncher
        self.scriptExecutor = scriptExecutor
        self.browserScripting = browserScripting
        self.savedSetupLibrary = savedSetupLibrary
        self.restoreEngine = restoreEngine
    }

    func teardown() {
        continuityCoordinator.stop()
        sleepWakeGate.stop()
        sleepController.cancelAll()
        stageManager.shutdownCleanly()
        workspace.cleanup()
    }
}
