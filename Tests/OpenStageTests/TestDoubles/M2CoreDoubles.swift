@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Combine
import CoreGraphics
import Foundation
import os

// NOTE: Reuses `FakeSkyLightBridge`, `FakeWindowMiniaturizer`, `FakeWindowFrameParker`,
// `FakeNativeSpaceObserver`, `FakeDisplayTopologyProvider`, `FakeDesktopExposureProvider`,
// `DeterministicSleepController`, and `MutableClock` from M0/M1/M2/M4 TestDoubles.

@MainActor
public final class FakeWindowTracker: WindowTrackingProviding {
    public private(set) var windows: [TrackedWindow]
    public private(set) var focusedWindowID: WindowID?

    private let windowsSubject: CurrentValueSubject<[TrackedWindow], Never>
    private let eventsSubject = PassthroughSubject<WindowInventoryEvent, Never>()

    public var windowsPublisher: AnyPublisher<[TrackedWindow], Never> {
        windowsSubject.eraseToAnyPublisher()
    }

    public var eventsPublisher: AnyPublisher<WindowInventoryEvent, Never> {
        eventsSubject.eraseToAnyPublisher()
    }

    public init(windows: [TrackedWindow] = [], focusedWindowID: WindowID? = nil) {
        self.windows = windows
        self.focusedWindowID = focusedWindowID ?? windows.first(where: \.isFocused)?.windowID
        self.windowsSubject = CurrentValueSubject(windows)
    }

    public func window(for id: WindowID) -> TrackedWindow? {
        windows.first(where: { $0.windowID == id })
    }

    public func setWindows(_ newWindows: [TrackedWindow], focusedWindowID: WindowID? = nil, emitSnapshot: Bool = true) {
        self.windows = newWindows
        self.focusedWindowID = focusedWindowID ?? newWindows.first(where: \.isFocused)?.windowID
        windowsSubject.send(newWindows)
        if emitSnapshot {
            eventsSubject.send(.snapshotUpdated(newWindows))
        }
    }

    public func emit(_ event: WindowInventoryEvent) {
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

public final class FakeWindowFrameApplier: WindowFrameApplying, @unchecked Sendable {
    public enum RecordedOperation: Sendable, Equatable {
        case applyFrame(WindowID, CGRect, Bool)
        case raise(WindowID)
        case focus(WindowID)
        case close(WindowID)

        public var label: String {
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
        var failingRaiseWindowIDs: Set<WindowID> = []
        var failingFocusWindowIDs: Set<WindowID> = []
        var onRaiseWindow: (@Sendable (WindowID) async -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var operations: [RecordedOperation] {
        lock.withLock { $0.operations }
    }

    public var operationLabels: [String] {
        lock.withLock { $0.operations.map(\.label) }
    }

    public func setFailingRaiseWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingRaiseWindowIDs = ids }
    }

    public func setFailingFocusWindowIDs(_ ids: Set<WindowID>) {
        lock.withLock { $0.failingFocusWindowIDs = ids }
    }

    public func setOnRaiseWindow(_ hook: (@Sendable (WindowID) async -> Void)?) {
        lock.withLock { $0.onRaiseWindow = hook }
    }

    public func clear() {
        lock.withLock { $0.operations.removeAll() }
    }

    public func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        lock.withLock { $0.operations.append(.applyFrame(windowID, frame, animated)) }
        return AXMutationResult(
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

    public func raiseWindow(_ windowID: WindowID) async throws {
        let (shouldFail, hook) = lock.withLock { state -> (Bool, (@Sendable (WindowID) async -> Void)?) in
            state.operations.append(.raise(windowID))
            return (state.failingRaiseWindowIDs.contains(windowID), state.onRaiseWindow)
        }
        if shouldFail {
            throw AXClientError.invalidWindowID(windowID)
        }
        if let hook {
            await hook(windowID)
        }
    }

    public func focusWindow(_ windowID: WindowID) async throws {
        let shouldFail = lock.withLock { state -> Bool in
            state.operations.append(.focus(windowID))
            return state.failingFocusWindowIDs.contains(windowID)
        }
        if shouldFail {
            throw AXClientError.invalidWindowID(windowID)
        }
    }

    public func closeWindow(_ windowID: WindowID) async throws {
        lock.withLock { $0.operations.append(.close(windowID)) }
    }
}

public final class FakeNativeSpaceCoordinator: NativeSpaceCoordinating, @unchecked Sendable {
    public struct State: Sendable {
        public var isSpaceTransitionActive: Bool = false
        public var fullscreenWindowIDs: Set<WindowID> = []
        public var fullscreenDisplayIDs: Set<String> = []
        public var pausedDisplayIDs: Set<String> = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func configure(_ body: @Sendable (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    public var isSpaceTransitionActive: Bool {
        lock.withLock { $0.isSpaceTransitionActive }
    }

    public func isWindowInNativeFullScreen(windowID: WindowID) -> Bool {
        lock.withLock { $0.fullscreenWindowIDs.contains(windowID) }
    }

    public func isDisplayInNativeFullScreen(displayIdentifier: String) -> Bool {
        lock.withLock { $0.fullscreenDisplayIDs.contains(displayIdentifier) }
    }

    public func shouldPauseRelayout(forDisplayIdentifier displayIdentifier: String?) -> Bool {
        lock.withLock { state in
            if state.isSpaceTransitionActive {
                return true
            }
            if let displayIdentifier {
                return state.pausedDisplayIDs.contains(displayIdentifier)
                    || state.fullscreenDisplayIDs.contains(displayIdentifier)
            }
            return !state.pausedDisplayIDs.isEmpty || !state.fullscreenDisplayIDs.isEmpty
        }
    }

    public func isWindowEligibleForStageStash(_ window: WindowIdentityRecord) -> Bool {
        if window.isNativeFullScreen {
            return false
        }
        return !isWindowInNativeFullScreen(windowID: window.windowID)
    }
}

public final class FakeStageWindowPolicy: StageWindowPolicyProviding, @unchecked Sendable {
    public struct State: Sendable {
        public var unmanagedWindowIDs: Set<WindowID> = []
        public var sharedWindowIDs: Set<WindowID> = []
        public var stageExcludedBundleIDs: Set<String> = []
        public var preferredTargets: [String: StageID] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func configure(_ body: @Sendable (inout State) -> Void) {
        lock.withLock { body(&$0) }
    }

    public func shouldManageWindow(_ tracked: TrackedWindow) -> Bool {
        lock.withLock { !$0.unmanagedWindowIDs.contains(tracked.windowID) }
    }

    public func isWindowSharedAcrossStages(_ tracked: TrackedWindow) -> Bool {
        lock.withLock { $0.sharedWindowIDs.contains(tracked.windowID) }
    }

    public func isStageExcluded(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return lock.withLock { $0.stageExcludedBundleIDs.contains(bundleIdentifier.lowercased()) }
    }

    public func preferredStageTarget(for tracked: TrackedWindow, stages: [Stage]) -> StageID? {
        guard let bundle = tracked.bundleIdentifier else { return nil }
        return lock.withLock { $0.preferredTargets[bundle] }
    }
}

@MainActor
public final class FakeStatusItem: StatusItemProviding {
    public var buttonTitle: String = ""
    public var buttonImage: NSImage?
    public var toolTip: String?
    public var menu: NSMenu?
    public var isVisible: Bool = true
    public private(set) var isRemoved: Bool = false

    public init() {}

    public func removeFromStatusBar() {
        isRemoved = true
        isVisible = false
    }
}

public final class FakeStagesBarThumbnailProvider: StagesBarThumbnailProviding, @unchecked Sendable {
    private struct State: Sendable {
        var requestedWindowIDs: [WindowID] = []
        var returnNil: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var requestedWindowIDs: [WindowID] {
        lock.withLock { $0.requestedWindowIDs }
    }

    public func setReturnNil(_ value: Bool) {
        lock.withLock { $0.returnNil = value }
    }

    public func thumbnail(for windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        let shouldReturnNil = lock.withLock { state -> Bool in
            state.requestedWindowIDs.append(windowID)
            return state.returnNil
        }
        guard !shouldReturnNil else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        return ctx.makeImage()
    }
}

public enum M2StageTestFixtures {
    public static func makeMonitor(
        displayID: CGDirectDisplayID = 1,
        displayUUID: String = "DISPLAY-PRIMARY-UUID",
        hardwareSerial: String = "SN-PRIMARY",
        index: Int = 1,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
        appKitFrame: CGRect? = nil,
        appKitVisibleFrame: CGRect? = nil,
        isMain: Bool = true
    ) -> MonitorSnapshot {
        let resolvedAppKitFrame = appKitFrame ?? frame
        let resolvedAppKitVisible = appKitVisibleFrame ?? CGRect(
            x: resolvedAppKitFrame.minX,
            y: resolvedAppKitFrame.minY,
            width: resolvedAppKitFrame.width,
            height: max(100, resolvedAppKitFrame.height - 24)
        )
        let fingerprint = DisplayFingerprint(
            displayUUID: displayUUID,
            hardwareSerial: hardwareSerial,
            vendorID: 0x0610,
            modelID: UInt32(displayID)
        )
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: fingerprint,
            index: index,
            localizedName: "Display \(index)",
            nickname: nil,
            frame: frame,
            visibleFrame: resolvedAppKitVisible,
            safeAreaFrame: resolvedAppKitVisible,
            appKitFrame: resolvedAppKitFrame,
            appKitVisibleFrame: resolvedAppKitVisible,
            appKitSafeAreaFrame: resolvedAppKitVisible,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: isMain,
            mirroredMasterDisplayID: nil
        )
    }

    public static func makeTrackedWindow(
        id: UInt32,
        pid: pid_t = 500,
        bundleIdentifier: String = "com.apple.Terminal",
        appName: String = "Terminal",
        title: String = "Window",
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        displayStableKey: String? = nil,
        displayID: CGDirectDisplayID? = 1,
        isMinimized: Bool = false,
        isFocused: Bool = false,
        isFullscreen: Bool = false
    ) -> TrackedWindow {
        let wid = WindowID(id)
        let snapshot = AXWindowSnapshot(
            windowID: wid,
            pid: pid,
            title: title,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: frame,
            isMinimized: isMinimized,
            isMain: isFocused,
            isFocused: isFocused,
            isFullscreen: isFullscreen
        )
        let fp = WindowFingerprint(snapshot: snapshot, bundleIdentifier: bundleIdentifier, processName: appName)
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
            isMain: isFocused,
            isFullscreen: isFullscreen,
            isHiddenByApp: false,
            fingerprint: fp,
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @MainActor
    public static func makeStageHarness(
        tempDir: URL,
        monitors: [MonitorSnapshot]? = nil,
        initialWindows: [TrackedWindow] = [],
        focusedWindowID: WindowID? = nil,
        skyLightCapabilities: SkyLightCapabilities = .full
    ) -> StageTestHarness {
        let resolvedMonitors = monitors ?? [makeMonitor()]
        let paths = AppSupportPaths(rootURL: tempDir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let displaySpaces = resolvedMonitors.enumerated().map { idx, mon in
            ManagedDisplaySpacesSnapshot(
                displayIdentifier: mon.fingerprint.displayUUID,
                currentSpaceID: CGSSpaceID(idx * 10 + 1),
                spaces: [
                    SkyLightSpaceDescriptor(spaceID: CGSSpaceID(idx * 10 + 1), type: .user, uuid: "SPACE-\(idx + 1)")
                ]
            )
        }
        let skyLight = FakeSkyLightBridge(capabilities: skyLightCapabilities, managedDisplays: displaySpaces)
        skyLight.configure { state in
            for mon in resolvedMonitors {
                state.displayUUIDByID[mon.displayID] = mon.fingerprint.displayUUID
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let miniaturizer = FakeWindowMiniaturizer()
        let frameParker = FakeWindowFrameParker()
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            watchdog: nil,
            miniaturizer: miniaturizer,
            frameParker: frameParker
        )
        let nativeSpaceCoordinator = FakeNativeSpaceCoordinator()
        let desktopExposure = FakeDesktopExposureProvider()
        let topologyProvider = FakeDisplayTopologyProvider(monitors: resolvedMonitors)
        let windowTracker = FakeWindowTracker(windows: initialWindows, focusedWindowID: focusedWindowID)
        let windowAccessibility = FakeWindowFrameApplier()
        let policy = FakeStageWindowPolicy()
        let clock = MutableClock()

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            policy: policy,
            stashJournal: stashJournal,
            now: { clock.now }
        )

        return StageTestHarness(
            paths: paths,
            stageStore: stageStore,
            skyLight: skyLight,
            spaceBridge: spaceBridge,
            stashJournal: stashJournal,
            miniaturizer: miniaturizer,
            frameParker: frameParker,
            windowStash: windowStash,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            policy: policy,
            clock: clock,
            manager: manager
        )
    }
}

public struct StageTestHarness {
    public let paths: AppSupportPaths
    public let stageStore: StageStore
    public let skyLight: FakeSkyLightBridge
    public let spaceBridge: WindowSpaceBridge
    public let stashJournal: WindowStashJournal
    public let miniaturizer: FakeWindowMiniaturizer
    public let frameParker: FakeWindowFrameParker
    public let windowStash: WindowSpaceStash
    public let nativeSpaceCoordinator: FakeNativeSpaceCoordinator
    public let desktopExposure: FakeDesktopExposureProvider
    public let topologyProvider: FakeDisplayTopologyProvider
    public let windowTracker: FakeWindowTracker
    public let windowAccessibility: FakeWindowFrameApplier
    public let policy: FakeStageWindowPolicy
    public let clock: MutableClock
    public let manager: StageManager
}

public final class TrackingDesktopExposureProvider: DesktopExposureProviding, @unchecked Sendable {
    private let base: FakeDesktopExposureProvider
    private let lock = OSAllocatedUnfairLock(initialState: Set<UUID>())

    public init(initialState: DesktopExposureState = .none) {
        self.base = FakeDesktopExposureProvider(initialState: initialState)
    }

    public var isExposureActive: Bool {
        base.isExposureActive
    }

    public var activeState: DesktopExposureState {
        base.activeState
    }

    public var observerCount: Int {
        lock.withLock { $0.count }
    }

    public func setActiveState(_ newState: DesktopExposureState) {
        base.setActiveState(newState)
    }

    @discardableResult
    public func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let token = base.addObserver(observer)
        _ = lock.withLock { $0.insert(token) }
        return token
    }

    public func removeObserver(_ token: UUID) {
        _ = lock.withLock { $0.remove(token) }
        base.removeObserver(token)
    }
}

public final class FaultInjectingWindowStash: WindowSpaceStashing, @unchecked Sendable {
    private struct FaultConfig: Sendable {
        var stashError: (error: any Error & Sendable, oneShot: Bool)?
        var restoreError: (error: any Error & Sendable, oneShot: Bool)?
        var restoreAllError: (error: any Error & Sendable, oneShot: Bool)?
        var stashCallHistory: [[WindowID]] = []
        var restoreCallHistory: [[WindowID]] = []
    }

    public let underlying: any WindowSpaceStashing
    private let lock = OSAllocatedUnfairLock(initialState: FaultConfig())

    public init(underlying: any WindowSpaceStashing) {
        self.underlying = underlying
    }

    public var activeDegradationMode: StashMethod {
        underlying.activeDegradationMode
    }

    public var lastDegradationReason: StashDegradationReason? {
        underlying.lastDegradationReason
    }

    public var stashCallHistory: [[WindowID]] {
        lock.withLock { $0.stashCallHistory }
    }

    public var restoreCallHistory: [[WindowID]] {
        lock.withLock { $0.restoreCallHistory }
    }

    public func clearCallHistory() {
        lock.withLock {
            $0.stashCallHistory.removeAll()
            $0.restoreCallHistory.removeAll()
        }
    }

    public func setStashError(_ error: (any Error & Sendable)?, oneShot: Bool = true) {
        lock.withLock { $0.stashError = error.map { ($0, oneShot) } }
    }

    public func setRestoreError(_ error: (any Error & Sendable)?, oneShot: Bool = true) {
        lock.withLock { $0.restoreError = error.map { ($0, oneShot) } }
    }

    public func setRestoreAllError(_ error: (any Error & Sendable)?, oneShot: Bool = true) {
        lock.withLock { $0.restoreAllError = error.map { ($0, oneShot) } }
    }

    public func stashWindows(_ requests: [StashWindowRequest]) throws -> StashExecutionResult {
        let injected = lock.withLock { config -> (any Error & Sendable)? in
            config.stashCallHistory.append(requests.map(\.windowID))
            guard let entry = config.stashError else { return nil }
            if entry.oneShot {
                config.stashError = nil
            }
            return entry.error
        }
        if let injected {
            throw injected
        }
        return try underlying.stashWindows(requests)
    }

    public func restoreWindows(
        _ windowIDs: [WindowID],
        fallbackTargetSpaceID: CGSSpaceID?
    ) throws -> RestoreExecutionResult {
        let injected = lock.withLock { config -> (any Error & Sendable)? in
            config.restoreCallHistory.append(windowIDs)
            guard let entry = config.restoreError else { return nil }
            if entry.oneShot {
                config.restoreError = nil
            }
            return entry.error
        }
        if let injected {
            throw injected
        }
        return try underlying.restoreWindows(windowIDs, fallbackTargetSpaceID: fallbackTargetSpaceID)
    }

    public func restoreAllStashedWindows(fallbackTargetSpaceID: CGSSpaceID?) throws -> RestoreExecutionResult {
        let injected = lock.withLock { config -> (any Error & Sendable)? in
            guard let entry = config.restoreAllError else { return nil }
            if entry.oneShot {
                config.restoreAllError = nil
            }
            return entry.error
        }
        if let injected {
            throw injected
        }
        return try underlying.restoreAllStashedWindows(fallbackTargetSpaceID: fallbackTargetSpaceID)
    }
}

public final class FaultInjectingStageStore: StageStoring, @unchecked Sendable {
    private struct FaultConfig: Sendable {
        var setActiveStageError: (error: any Error & Sendable, oneShot: Bool)?
        var updateFocusAndZOrderError: (error: any Error & Sendable, oneShot: Bool)?
    }

    public let underlying: StageStore
    private let lock = OSAllocatedUnfairLock(initialState: FaultConfig())

    public init(underlying: StageStore) {
        self.underlying = underlying
    }

    public func setSetActiveStageError(_ error: (any Error & Sendable)?, oneShot: Bool = true) {
        lock.withLock { $0.setActiveStageError = error.map { ($0, oneShot) } }
    }

    public func setUpdateFocusAndZOrderError(_ error: (any Error & Sendable)?, oneShot: Bool = true) {
        lock.withLock { $0.updateFocusAndZOrderError = error.map { ($0, oneShot) } }
    }

    public func load() throws -> StageStoreLoadResult {
        try underlying.load()
    }

    public func currentSnapshot() -> StageStoreSnapshot {
        underlying.currentSnapshot()
    }

    public func stage(id: StageID) -> StageSnapshotRecord? {
        underlying.stage(id: id)
    }

    @discardableResult
    public func createStage(
        id: StageID,
        name: String,
        mode: DefaultWindowMode,
        primaryDisplayKey: String?,
        isPinned: Bool
    ) throws -> StageSnapshotRecord {
        try underlying.createStage(
            id: id,
            name: name,
            mode: mode,
            primaryDisplayKey: primaryDisplayKey,
            isPinned: isPinned
        )
    }

    public func renameStage(id: StageID, name: String) throws {
        try underlying.renameStage(id: id, name: name)
    }

    public func setStageMode(id: StageID, mode: DefaultWindowMode) throws {
        try underlying.setStageMode(id: id, mode: mode)
    }

    public func deleteStage(id: StageID) throws {
        try underlying.deleteStage(id: id)
    }

    public func reorderStages(_ orderedIDs: [StageID]) throws {
        try underlying.reorderStages(orderedIDs)
    }

    public func setActiveStage(id: StageID?, previousID: StageID?) throws {
        let injected = lock.withLock { config -> (any Error & Sendable)? in
            guard let entry = config.setActiveStageError else { return nil }
            if entry.oneShot {
                config.setActiveStageError = nil
            }
            return entry.error
        }
        if let injected {
            throw injected
        }
        try underlying.setActiveStage(id: id, previousID: previousID)
    }

    public func assignWindow(_ window: WindowIdentityRecord, toStageID stageID: StageID, zIndex: Int?) throws {
        try underlying.assignWindow(window, toStageID: stageID, zIndex: zIndex)
    }

    public func shareWindow(_ window: WindowIdentityRecord, toStageID stageID: StageID, zIndex: Int?) throws {
        try underlying.shareWindow(window, toStageID: stageID, zIndex: zIndex)
    }

    public func setWindowStages(_ window: WindowIdentityRecord, stageIDs: [StageID], showInAllStages: Bool) throws {
        try underlying.setWindowStages(window, stageIDs: stageIDs, showInAllStages: showInAllStages)
    }

    public func removeWindow(windowID: WindowID, fromStageID stageID: StageID) throws {
        try underlying.removeWindow(windowID: windowID, fromStageID: stageID)
    }

    public func updateWindowFrame(windowID: WindowID, frame: PersistedRect, displayKey: String?) throws {
        try underlying.updateWindowFrame(windowID: windowID, frame: frame, displayKey: displayKey)
    }

    public func updateWindowFrame(windowID: WindowID, inStageID stageID: StageID, frame: PersistedRect, displayKey: String?) throws {
        try underlying.updateWindowFrame(windowID: windowID, inStageID: stageID, frame: frame, displayKey: displayKey)
    }

    public func updateFocusAndZOrder(
        stageID: StageID,
        focusedWindowID: WindowID?,
        zOrderWindowIDs: [WindowID]
    ) throws {
        let injected = lock.withLock { config -> (any Error & Sendable)? in
            guard let entry = config.updateFocusAndZOrderError else { return nil }
            if entry.oneShot {
                config.updateFocusAndZOrderError = nil
            }
            return entry.error
        }
        if let injected {
            throw injected
        }
        try underlying.updateFocusAndZOrder(
            stageID: stageID,
            focusedWindowID: focusedWindowID,
            zOrderWindowIDs: zOrderWindowIDs
        )
    }

    public func setDisplayModeOverride(displayKey: String, mode: DefaultWindowMode?) throws {
        try underlying.setDisplayModeOverride(displayKey: displayKey, mode: mode)
    }

    public func commitAtomicSnapshot(_ snapshot: StageStoreSnapshot) throws {
        try underlying.commitAtomicSnapshot(snapshot)
    }

    public func compact() throws {
        try underlying.compact()
    }
}
