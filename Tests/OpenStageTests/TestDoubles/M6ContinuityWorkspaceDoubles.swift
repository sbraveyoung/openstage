@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os

// NOTE: Reuses `MutableClock`, `DeterministicSleepController`, `FakeDisplayTopologyProvider`,
// `FakeRunningApplicationProvider`, `FakeWindowTracker`, `FakeWindowFrameApplier`,
// `FakeNativeSpaceCoordinator`, `FakeDesktopExposureProvider`, `FakeWindowLayoutEligibility`,
// `M2StageTestFixtures`, and `StageTestHarness` from M0–M4 TestDoubles without redefinition.

// MARK: - M6 Continuity Doubles

public final class FakeWorkspaceNotificationObserver: WorkspaceNotificationObserving, @unchecked Sendable {
    private struct State: Sendable {
        var startCount: Int = 0
        var stopCount: Int = 0
        var handler: (@Sendable (SleepWakeLifecycleEvent) -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var startCount: Int {
        lock.withLock { $0.startCount }
    }

    public var stopCount: Int {
        lock.withLock { $0.stopCount }
    }

    public func startObserving(handler: @escaping @Sendable (SleepWakeLifecycleEvent) -> Void) {
        lock.withLock { state in
            state.startCount += 1
            state.handler = handler
        }
    }

    public func stopObserving() {
        lock.withLock { state in
            state.stopCount += 1
            state.handler = nil
        }
    }

    public func emit(_ event: SleepWakeLifecycleEvent) {
        let handler = lock.withLock { $0.handler }
        handler?(event)
    }
}

public final class FakeSleepWakeGate: SleepWakeGating, @unchecked Sendable {
    private struct State: Sendable {
        var currentPhase: PreSleepTransitionPhase = .awake
        var isRelayoutGated: Bool = false
        var hasPendingWakeRestore: Bool = false
        var handledEvents: [SleepWakeLifecycleEvent] = []
        var continuations: [UUID: AsyncStream<SleepWakeGateTransition>.Continuation] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_700_000_000) }) {
        self.now = now
    }

    public var currentPhase: PreSleepTransitionPhase {
        lock.withLock { $0.currentPhase }
    }

    public var isRelayoutGated: Bool {
        lock.withLock { $0.isRelayoutGated }
    }

    public var hasPendingWakeRestore: Bool {
        lock.withLock { $0.hasPendingWakeRestore }
    }

    public var handledEvents: [SleepWakeLifecycleEvent] {
        lock.withLock { $0.handledEvents }
    }

    public func subscribeTransitions() -> AsyncStream<SleepWakeGateTransition> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { state in
                state.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { state in
                    _ = state.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func handleEvent(_ event: SleepWakeLifecycleEvent) {
        lock.withLock { $0.handledEvents.append(event) }
    }

    public func emitTransition(
        event: SleepWakeLifecycleEvent?,
        phase: PreSleepTransitionPhase,
        isRelayoutGated: Bool,
        hasPendingWakeRestore: Bool = false,
        didCompleteWakeSettle: Bool = false
    ) {
        let timestamp = now()
        let transition = SleepWakeGateTransition(
            event: event,
            phase: phase,
            isRelayoutGated: isRelayoutGated,
            didCompleteWakeSettle: didCompleteWakeSettle,
            timestamp: timestamp
        )
        let continuations = lock.withLock { state -> [AsyncStream<SleepWakeGateTransition>.Continuation] in
            state.currentPhase = phase
            state.isRelayoutGated = isRelayoutGated
            state.hasPendingWakeRestore = hasPendingWakeRestore
            return Array(state.continuations.values)
        }
        for continuation in continuations {
            continuation.yield(transition)
        }
    }
}

@MainActor
public final class FakeContinuityStageCoordinator: WorkspaceStageCoordinating {
    public private(set) var stages: [Stage]
    public private(set) var activeStageID: StageID?
    public private(set) var showInAllStagesWindowIDs: Set<WindowID> = []
    public let stageStore: any StageStoring

    public private(set) var switchCalls: [(targetID: StageID, reason: StageSwitchReason)] = []
    public var stashedWindowIDs: Set<WindowID> = []
    public private(set) var moveCalls: [(windowID: WindowID, targetStageID: StageID, zIndex: Int?)] = []
    public private(set) var createdStageIDs: [StageID] = []
    public private(set) var deletedStageIDs: [StageID] = []

    public init(
        stages: [Stage] = [],
        activeStageID: StageID? = nil,
        stageStore: any StageStoring
    ) {
        self.stages = stages
        self.activeStageID = activeStageID ?? stages.first?.id
        self.stageStore = stageStore
    }

    public func isWindowShownInAllStages(_ windowID: WindowID) -> Bool {
        showInAllStagesWindowIDs.contains(windowID)
    }

    public func isStageVisibleOnAnyDisplay(_ stageID: StageID) -> Bool {
        activeStageID == stageID
    }

    public func isWindowStashedOrHidden(_ windowID: WindowID) -> Bool {
        stashedWindowIDs.contains(windowID)
    }

    public func updateWindowFrameRecord(
        _ windowID: WindowID,
        inStageID stageID: StageID,
        frame: PersistedRect,
        displayKey: String?
    ) {
        guard let idx = stages.firstIndex(where: { $0.id == stageID }),
              var record = stages[idx].windowRecords[windowID] else {
            return
        }
        record.lastKnownFrame = frame
        if let displayKey {
            record.displayKey = displayKey
        }
        stages[idx].windowRecords[windowID] = record
        try? stageStore.updateWindowFrame(windowID: windowID, inStageID: stageID, frame: frame, displayKey: record.displayKey)
    }

    public func shareWindow(_ windowID: WindowID, toStageID targetStageID: StageID, atZIndex zIndex: Int?) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        let preservedRecord = stages.compactMap { $0.windowRecords[windowID] }.first
            ?? WindowIdentityRecord(windowID: windowID, pid: 0, bundleIdentifier: "", displayKey: stages[targetIdx].primaryDisplayKey)
        stages[targetIdx].upsertWindow(windowID, record: preservedRecord, atZIndex: zIndex)
        try? stageStore.shareWindow(preservedRecord, toStageID: targetStageID, zIndex: zIndex)
    }

    public func setWindowStages(_ windowID: WindowID, stageIDs: [StageID], showInAllStages: Bool) async throws {
        if showInAllStages {
            showInAllStagesWindowIDs.insert(windowID)
        } else {
            showInAllStagesWindowIDs.remove(windowID)
        }
        let targetIDs = showInAllStages ? stages.map(\.id) : stageIDs
        let targetSet = Set(targetIDs)
        let preservedRecord = stages.compactMap { $0.windowRecords[windowID] }.first
            ?? WindowIdentityRecord(windowID: windowID, pid: 0, bundleIdentifier: "", displayKey: stages.first?.primaryDisplayKey)
        for idx in stages.indices {
            if targetSet.contains(stages[idx].id) {
                if !stages[idx].windows.contains(windowID) {
                    stages[idx].upsertWindow(windowID, record: preservedRecord)
                }
            } else {
                stages[idx].removeWindow(windowID)
            }
        }
        try? stageStore.setWindowStages(preservedRecord, stageIDs: targetIDs, showInAllStages: showInAllStages)
    }

    public func seedStages(_ newStages: [Stage], activeStageID: StageID?) throws {
        self.stages = newStages
        self.activeStageID = activeStageID ?? newStages.first?.id
        let snapshot = StageStoreSnapshot(
            activeStageID: self.activeStageID,
            previousStageID: nil,
            stages: newStages.map { $0.toSnapshotRecord() },
            displayModeOverrides: [:]
        )
        try stageStore.commitAtomicSnapshot(snapshot)
    }

    public func stage(for id: StageID) -> Stage? {
        stages.first { $0.id == id }
    }

    public func stageContaining(windowID: WindowID) -> Stage? {
        stages.first { $0.windows.contains(windowID) }
    }

    @discardableResult
    public func switchToStage(_ targetID: StageID, reason: StageSwitchReason) async throws -> StageSwitchResult {
        guard stages.contains(where: { $0.id == targetID }) else {
            throw StageManagerError.stageNotFound(targetID)
        }
        switchCalls.append((targetID: targetID, reason: reason))
        if activeStageID == targetID {
            return .alreadyActive(targetID)
        }
        let previous = activeStageID
        activeStageID = targetID
        try? stageStore.setActiveStage(id: targetID, previousID: previous)
        let summary = StageSwitchSummary(
            fromStageID: previous,
            toStageID: targetID,
            reason: reason,
            stashedWindowCount: 0,
            restoredWindowCount: stage(for: targetID)?.windows.count ?? 0,
            focusedWindowID: stage(for: targetID)?.focusedWindowID,
            stashMethodUsed: nil,
            degradationReason: nil,
            isLayoutPaused: false
        )
        return .switched(summary)
    }

    public func moveWindow(_ windowID: WindowID, toStageID targetStageID: StageID, atZIndex zIndex: Int?) async throws {
        guard let targetIdx = stages.firstIndex(where: { $0.id == targetStageID }) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        moveCalls.append((windowID: windowID, targetStageID: targetStageID, zIndex: zIndex))

        var preservedRecord: WindowIdentityRecord?
        for idx in stages.indices {
            if let existing = stages[idx].windowRecords[windowID] {
                preservedRecord = existing
            }
            if stages[idx].id != targetStageID && stages[idx].removeWindow(windowID) {
                try? stageStore.removeWindow(windowID: windowID, fromStageID: stages[idx].id)
            }
        }
        let record = preservedRecord ?? WindowIdentityRecord(
            windowID: windowID,
            pid: 0,
            bundleIdentifier: "",
            displayKey: stages[targetIdx].primaryDisplayKey
        )
        stages[targetIdx].upsertWindow(windowID, record: record, atZIndex: zIndex)
        try? stageStore.assignWindow(record, toStageID: targetStageID, zIndex: zIndex)
    }

    @discardableResult
    public func createStage(
        name: String,
        mode: DefaultWindowMode,
        primaryDisplayKey: String?,
        isPinned: Bool,
        switchToNewStage: Bool
    ) async throws -> Stage {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageManagerError.invalidStageName
        }
        let record = try stageStore.createStage(
            id: StageID(),
            name: trimmed,
            mode: mode,
            primaryDisplayKey: primaryDisplayKey,
            isPinned: isPinned
        )
        let created = Stage(from: record)
        stages.append(created)
        createdStageIDs.append(created.id)
        if activeStageID == nil || switchToNewStage {
            _ = try await switchToStage(created.id, reason: .userAction)
        }
        return created
    }

    public func deleteStage(id: StageID, moveWindowsTo destinationStageID: StageID?) async throws {
        guard let idx = stages.firstIndex(where: { $0.id == id }) else {
            throw StageManagerError.stageNotFound(id)
        }
        guard stages.count > 1 else {
            throw StageManagerError.cannotDeleteLastStage
        }
        let destID = destinationStageID ?? stages.first(where: { $0.id != id })!.id
        for wid in stages[idx].windows {
            try await moveWindow(wid, toStageID: destID, atZIndex: nil)
        }
        if activeStageID == id {
            _ = try await switchToStage(destID, reason: .userAction)
        }
        try? stageStore.deleteStage(id: id)
        stages.removeAll { $0.id == id }
        deletedStageIDs.append(id)
    }

    @discardableResult
    public func assignWindow(_ windowID: WindowID, toStageID targetStageID: StageID, atZIndex zIndex: Int?) async throws -> Stage {
        try await moveWindow(windowID, toStageID: targetStageID, atZIndex: zIndex)
        guard let stage = stage(for: targetStageID) else {
            throw StageManagerError.stageNotFound(targetStageID)
        }
        return stage
    }
}

// MARK: - M6 Workspace & Browser Doubles

public final class FakeAppleScriptExecutor: AppleScriptExecuting, @unchecked Sendable {
    public struct RecordedCall: Sendable, Equatable {
        public let script: String
        public let timeout: Duration
    }

    private struct State: Sendable {
        var recordedCalls: [RecordedCall] = []
        var handlers: [@Sendable (String, Duration) throws -> AppleScriptExecutionResult] = []
        var defaultResult = AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0)
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var recordedCalls: [RecordedCall] {
        lock.withLock { $0.recordedCalls }
    }

    public func setDefaultResult(_ result: AppleScriptExecutionResult) {
        lock.withLock { $0.defaultResult = result }
    }

    public func enqueueResult(_ result: AppleScriptExecutionResult) {
        enqueueHandler { _, _ in result }
    }

    public func enqueueHandler(_ handler: @escaping @Sendable (String, Duration) throws -> AppleScriptExecutionResult) {
        lock.withLock { $0.handlers.append(handler) }
    }

    public func execute(script: String, timeout: Duration) async throws -> AppleScriptExecutionResult {
        let handler = lock.withLock { state -> (@Sendable (String, Duration) throws -> AppleScriptExecutionResult)? in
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

public final class FakeWorkspaceAppLauncher: WorkspaceAppLaunching, @unchecked Sendable {
    private struct State: Sendable {
        var runningBundleIDs: Set<String> = []
        var launchRequests: [WorkspaceAppLaunchRequest] = []
        var failingBundleIDs: Set<String> = []
        var onLaunch: (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(initiallyRunning: [String] = []) {
        let normalized = Set(initiallyRunning.map { $0.lowercased() })
        lock.withLock { $0.runningBundleIDs = normalized }
    }

    public var launchRequests: [WorkspaceAppLaunchRequest] {
        lock.withLock { $0.launchRequests }
    }

    public func setRunning(_ running: Bool, bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        lock.withLock { state in
            if running {
                state.runningBundleIDs.insert(key)
            } else {
                state.runningBundleIDs.remove(key)
            }
        }
    }

    public func setFailing(_ failing: Bool, bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        lock.withLock { state in
            if failing {
                state.failingBundleIDs.insert(key)
            } else {
                state.failingBundleIDs.remove(key)
            }
        }
    }

    public func setOnLaunch(_ hook: (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?) {
        lock.withLock { $0.onLaunch = hook }
    }

    public func isApplicationRunning(bundleIdentifier: String) -> Bool {
        let key = bundleIdentifier.lowercased()
        return lock.withLock { $0.runningBundleIDs.contains(key) }
    }

    public func launchApplication(_ request: WorkspaceAppLaunchRequest) async throws {
        let key = request.bundleIdentifier.lowercased()
        let (shouldFail, hook) = lock.withLock { state -> (Bool, (@Sendable (WorkspaceAppLaunchRequest) async -> Void)?) in
            state.launchRequests.append(request)
            return (state.failingBundleIDs.contains(key), state.onLaunch)
        }
        if shouldFail {
            throw WorkspaceRestoreEngineError.launchFailed(bundleID: request.bundleIdentifier, reason: "Injected launch failure")
        }
        _ = lock.withLock { $0.runningBundleIDs.insert(key) }
        if let hook {
            await hook(request)
        }
    }
}

public final class FakeWorkspaceDisplayHolder: WorkspaceDisplayHolding, @unchecked Sendable {
    public struct HeldCall: Sendable, Equatable {
        public let stage: SavedSetupStageRecord
        public let missingDisplayKey: String
        public let displayFingerprint: DisplayFingerprint?
        public let sourceTopology: DisplayTopologyRecord?
    }

    private let lock = OSAllocatedUnfairLock<[HeldCall]>(initialState: [])

    public init() {}

    public var heldCalls: [HeldCall] {
        lock.withLock { $0 }
    }

    public func holdSavedStage(
        _ stage: SavedSetupStageRecord,
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint?,
        sourceTopology: DisplayTopologyRecord? = nil
    ) async {
        let call = HeldCall(
            stage: stage,
            missingDisplayKey: missingDisplayKey,
            displayFingerprint: displayFingerprint,
            sourceTopology: sourceTopology
        )
        lock.withLock { $0.append(call) }
    }
}

// MARK: - M6 Fixtures & Harnesses

public struct ContinuityTestHarness {
    public let paths: AppSupportPaths
    public let durableFile: DurableFile
    public let clock: MutableClock
    public let sleepController: DeterministicSleepController
    public let notificationObserver: FakeWorkspaceNotificationObserver
    public let gate: PreSleepTransitionGate
    public let topologyProvider: FakeDisplayTopologyProvider
    public let windowTracker: FakeWindowTracker
    public let frameApplier: FakeWindowFrameApplier
    public let desktopExposure: FakeDesktopExposureProvider
    public let nativeSpaceCoordinator: FakeNativeSpaceCoordinator
    public let eligibility: FakeWindowLayoutEligibility
    public let stageStore: StageStore
    public let stageCoordinator: FakeContinuityStageCoordinator
    public let holdingStage: DisplayHoldingStage
    public let coordinator: WorkspaceContinuityCoordinator
}

public struct WorkspaceTestHarness {
    public let paths: AppSupportPaths
    public let durableFile: DurableFile
    public let clock: MutableClock
    public let sleepController: DeterministicSleepController
    public let topologyProvider: FakeDisplayTopologyProvider
    public let windowTracker: FakeWindowTracker
    public let frameApplier: FakeWindowFrameApplier
    public let desktopExposure: FakeDesktopExposureProvider
    public let nativeSpaceCoordinator: FakeNativeSpaceCoordinator
    public let eligibility: FakeWindowLayoutEligibility
    public let sleepWakeGate: FakeSleepWakeGate
    public let stageStore: StageStore
    public let stageCoordinator: FakeContinuityStageCoordinator
    public let appLauncher: FakeWorkspaceAppLauncher
    public let holdingStage: DisplayHoldingStage
    public let scriptExecutor: FakeAppleScriptExecutor
    public let browserScripting: BrowserTabScripting
    public let library: SavedSetupLibrary
    public let restoreEngine: WorkspaceRestoreEngine
}

public enum M6ContinuityFixtures {
    public static func makeTempDirectory(prefix: String = "openstage-m6-tests") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public static func makeMonitor(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        hardwareSerial: String?,
        vendorID: UInt32 = 0x0610,
        modelID: UInt32 = 0xA001,
        index: Int,
        frame: CGRect,
        safeAreaFrame: CGRect? = nil,
        backingScaleFactor: CGFloat = 2.0,
        isMain: Bool,
        isMirrored: Bool = false
    ) -> MonitorSnapshot {
        let resolvedSafeArea = safeAreaFrame ?? CGRect(
            x: frame.minX,
            y: frame.minY + 24,
            width: frame.width,
            height: max(100, frame.height - 24)
        )
        let fingerprint = DisplayFingerprint(
            displayUUID: displayUUID,
            hardwareSerial: hardwareSerial,
            vendorID: vendorID,
            modelID: modelID
        )
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: fingerprint,
            index: index,
            localizedName: "Display \(index)",
            nickname: nil,
            frame: frame,
            visibleFrame: resolvedSafeArea,
            safeAreaFrame: resolvedSafeArea,
            appKitFrame: frame,
            appKitVisibleFrame: resolvedSafeArea,
            appKitSafeAreaFrame: resolvedSafeArea,
            spacingRule: .zero,
            backingScaleFactor: backingScaleFactor,
            isMain: isMain,
            isBuiltIn: isMain,
            mirroredMasterDisplayID: isMirrored ? 1 : nil
        )
    }

    public static func makeTrackedWindow(
        id: UInt32,
        pid: pid_t = 500,
        bundleIdentifier: String = "com.apple.Terminal",
        appName: String = "Terminal",
        title: String = "Window",
        axIdentifier: String? = nil,
        frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        displayStableKey: String? = nil,
        displayID: CGDirectDisplayID? = 1,
        isMinimized: Bool = false,
        isFocused: Bool = false,
        isFullscreen: Bool = false,
        isHiddenByApp: Bool = false
    ) -> TrackedWindow {
        let wid = WindowID(id)
        let snapshot = AXWindowSnapshot(
            windowID: wid,
            pid: pid,
            title: title,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: axIdentifier,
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
            isHiddenByApp: isHiddenByApp,
            fingerprint: fp,
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @MainActor
    public static func makeContinuityHarness(
        tempDir: URL,
        monitors: [MonitorSnapshot],
        initialWindows: [TrackedWindow] = [],
        stages: [Stage]? = nil,
        activeStageID: StageID? = nil,
        wakeSettleDuration: TimeInterval = 0.75
    ) throws -> ContinuityTestHarness {
        let paths = AppSupportPaths(rootURL: tempDir)
        let durableFile = DurableFile(useFullFsync: false)
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let observer = FakeWorkspaceNotificationObserver()
        let gate = PreSleepTransitionGate(
            observer: observer,
            wakeSettleDuration: wakeSettleDuration,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )

        let stageStore = StageStore(paths: paths, durableFile: durableFile, now: { clock.now })
        let defaultStage = Stage(
            id: StageID(),
            name: "Main Stage",
            mode: .native,
            windows: initialWindows.map(\.windowID),
            windowRecords: Dictionary(uniqueKeysWithValues: initialWindows.map { ($0.windowID, Stage.identityRecord(from: $0)) }),
            primaryDisplayKey: monitors.first(where: \.isMain)?.stableKey ?? monitors.first?.stableKey
        )
        let resolvedStages = stages ?? [defaultStage]
        let coordinator = FakeContinuityStageCoordinator(
            stages: resolvedStages,
            activeStageID: activeStageID ?? resolvedStages.first?.id,
            stageStore: stageStore
        )
        try coordinator.seedStages(resolvedStages, activeStageID: activeStageID ?? resolvedStages.first?.id)

        let topologyProvider = FakeDisplayTopologyProvider(monitors: monitors)
        let windowTracker = FakeWindowTracker(windows: initialWindows)
        let frameApplier = FakeWindowFrameApplier()
        let desktopExposure = FakeDesktopExposureProvider()
        let nativeSpaceCoordinator = FakeNativeSpaceCoordinator()
        let eligibility = FakeWindowLayoutEligibility()
        let holdingStage = DisplayHoldingStage(now: { clock.now })

        let continuity = WorkspaceContinuityCoordinator(
            paths: paths,
            durableFile: durableFile,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            stageCoordinator: coordinator,
            stageStore: stageStore,
            frameApplier: frameApplier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: eligibility,
            sleepWakeGate: gate,
            holdingStage: holdingStage,
            now: { clock.now }
        )

        return ContinuityTestHarness(
            paths: paths,
            durableFile: durableFile,
            clock: clock,
            sleepController: sleepController,
            notificationObserver: observer,
            gate: gate,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            frameApplier: frameApplier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: eligibility,
            stageStore: stageStore,
            stageCoordinator: coordinator,
            holdingStage: holdingStage,
            coordinator: continuity
        )
    }

    @MainActor
    public static func makeWorkspaceHarness(
        tempDir: URL,
        monitors: [MonitorSnapshot],
        initialWindows: [TrackedWindow] = [],
        stages: [Stage]? = nil,
        activeStageID: StageID? = nil,
        configuration: WorkspaceRestoreConfiguration = WorkspaceRestoreConfiguration(
            appReadinessTimeoutSeconds: 5.0,
            readinessPollInterval: .milliseconds(50),
            restoreBrowserTabs: true,
            respectRedLine4Gates: true
        )
    ) throws -> WorkspaceTestHarness {
        let paths = AppSupportPaths(rootURL: tempDir)
        let durableFile = DurableFile(useFullFsync: false)
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let topologyProvider = FakeDisplayTopologyProvider(monitors: monitors)
        let windowTracker = FakeWindowTracker(windows: initialWindows)
        let frameApplier = FakeWindowFrameApplier()
        let desktopExposure = FakeDesktopExposureProvider()
        let nativeSpaceCoordinator = FakeNativeSpaceCoordinator()
        let eligibility = FakeWindowLayoutEligibility()
        let sleepWakeGate = FakeSleepWakeGate(now: { clock.now })

        let stageStore = StageStore(paths: paths, durableFile: durableFile, now: { clock.now })
        let defaultStage = Stage(
            id: StageID(),
            name: "Default Stage",
            mode: .native,
            windows: initialWindows.map(\.windowID),
            windowRecords: Dictionary(uniqueKeysWithValues: initialWindows.map { ($0.windowID, Stage.identityRecord(from: $0)) }),
            primaryDisplayKey: monitors.first(where: \.isMain)?.stableKey ?? monitors.first?.stableKey
        )
        let resolvedStages = stages ?? [defaultStage]
        let coordinator = FakeContinuityStageCoordinator(
            stages: resolvedStages,
            activeStageID: activeStageID ?? resolvedStages.first?.id,
            stageStore: stageStore
        )
        try coordinator.seedStages(resolvedStages, activeStageID: activeStageID ?? resolvedStages.first?.id)

        let appLauncher = FakeWorkspaceAppLauncher()
        let holdingStage = DisplayHoldingStage(now: { clock.now })
        let scriptExecutor = FakeAppleScriptExecutor()
        let browserScripting = BrowserTabScripting(executor: scriptExecutor, defaultTimeout: .seconds(3))
        let library = SavedSetupLibrary(paths: paths, durableFile: durableFile, now: { clock.now })

        let restoreEngine = WorkspaceRestoreEngine(
            stageCoordinator: coordinator,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: frameApplier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: eligibility,
            sleepWakeGate: sleepWakeGate,
            appLauncher: appLauncher,
            displayHolder: holdingStage,
            browserScripting: browserScripting,
            configuration: configuration,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )

        return WorkspaceTestHarness(
            paths: paths,
            durableFile: durableFile,
            clock: clock,
            sleepController: sleepController,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            frameApplier: frameApplier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: eligibility,
            sleepWakeGate: sleepWakeGate,
            stageStore: stageStore,
            stageCoordinator: coordinator,
            appLauncher: appLauncher,
            holdingStage: holdingStage,
            scriptExecutor: scriptExecutor,
            browserScripting: browserScripting,
            library: library,
            restoreEngine: restoreEngine
        )
    }
}
