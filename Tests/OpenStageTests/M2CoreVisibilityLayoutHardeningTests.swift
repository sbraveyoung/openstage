@testable import OpenStage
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
import Testing

// MARK: - M2 Local Test Doubles

private final class FakeAppVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    struct State: Sendable {
        var statuses: [pid_t: AppVisibilityStatus] = [:]
        var declineHidePIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setStatus(_ status: AppVisibilityStatus, for pid: pid_t) {
        lock.withLock { $0.statuses[pid] = status }
    }

    func setDeclineHide(_ decline: Bool, for pid: pid_t) {
        lock.withLock { state in
            if decline {
                state.declineHidePIDs.insert(pid)
            } else {
                state.declineHidePIDs.remove(pid)
            }
        }
    }

    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { $0.statuses[pid] ?? .visible }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCalls.append(pid)
            if state.declineHidePIDs.contains(pid) {
                return false
            }
            state.statuses[pid] = .hidden
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCalls.append(pid)
            state.statuses[pid] = .visible
            return true
        }
    }
}

private final class SpyMinimizeAXClient: AXClientProviding, @unchecked Sendable {
    struct MinimizeCall: Sendable, Equatable {
        let minimized: Bool
        let pid: pid_t
        let windowID: WindowID
    }

    private struct State: Sendable {
        var trusted: Bool = true
        var minimizeCalls: [MinimizeCall] = []
        var failMinimizeForWindowIDs: Set<WindowID> = []
        var framesByWindowID: [WindowID: CGRect] = [:]
        var setFrameCalls: [(pid: pid_t, windowID: WindowID, frame: CGRect)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setTrusted(_ trusted: Bool) {
        lock.withLock { $0.trusted = trusted }
    }

    func setWindowFrameSnapshot(_ frame: CGRect, for windowID: WindowID) {
        lock.withLock { $0.framesByWindowID[windowID] = frame }
    }

    var minimizeCalls: [MinimizeCall] { lock.withLock { $0.minimizeCalls } }
    var setFrameCalls: [(pid: pid_t, windowID: WindowID, frame: CGRect)] { lock.withLock { $0.setFrameCalls } }

    func isProcessTrusted() -> Bool {
        lock.withLock { $0.trusted }
    }

    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] { [] }

    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        guard isProcessTrusted() else { throw AXClientError.accessibilityNotTrusted }
        let frame = lock.withLock { $0.framesByWindowID[windowID] }
        guard let frame else { return nil }
        return AXWindowSnapshot(
            windowID: windowID,
            pid: pid,
            title: "Win",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: frame
        )
    }

    func readFocusedWindowID(pid: pid_t) throws -> WindowID? { nil }

    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        guard isProcessTrusted() else { throw AXClientError.accessibilityNotTrusted }
        lock.withLock { state in
            state.framesByWindowID[windowID] = frame
            state.setFrameCalls.append((pid: pid, windowID: windowID, frame: frame))
        }
        return frame
    }

    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}

    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        try lock.withLock { state in
            guard state.trusted else { throw AXClientError.accessibilityNotTrusted }
            if state.failMinimizeForWindowIDs.contains(windowID) {
                throw AXClientError.cannotComplete(pid)
            }
            state.minimizeCalls.append(MinimizeCall(minimized: minimized, pid: pid, windowID: windowID))
        }
    }

    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {}
    func detachObserver(pid: pid_t) throws {}
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

private final class BurstCoalescingTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    private struct State {
        var automationCalls: Int = 0
        var pendingContinuations: [CheckedContinuation<TCCPermissionStatus, Never>] = []
        var callWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var automationCallCount: Int { lock.withLock { $0.automationCalls } }

    func checkAccessibility(prompt: Bool) -> Bool { true }
    func checkScreenRecording() -> Bool { true }
    func requestScreenRecording() -> Bool { true }
    func openSystemSettings(for kind: TCCPermissionKind) {}

    func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.automationCalls += 1
                state.pendingContinuations.append(continuation)
                var satisfied: [CheckedContinuation<Void, Never>] = []
                var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
                for item in state.callWaiters {
                    if state.automationCalls >= item.target {
                        satisfied.append(item.continuation)
                    } else {
                        remaining.append(item)
                    }
                }
                state.callWaiters = remaining
                return satisfied
            }
            for item in ready { item.resume() }
        }
    }

    func waitUntilAutomationCallCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { state -> Bool in
                if state.automationCalls >= target { return true }
                state.callWaiters.append((target: target, continuation: continuation))
                return false
            }
            if done { continuation.resume() }
        }
    }

    func resumeAll(with status: TCCPermissionStatus) {
        let continuations = lock.withLock { state -> [CheckedContinuation<TCCPermissionStatus, Never>] in
            let copy = state.pendingContinuations
            state.pendingContinuations.removeAll()
            return copy
        }
        for item in continuations {
            item.resume(returning: status)
        }
    }

    @discardableResult
    func resumeNext(with status: TCCPermissionStatus) -> Bool {
        let continuation = lock.withLock { state -> CheckedContinuation<TCCPermissionStatus, Never>? in
            guard !state.pendingContinuations.isEmpty else { return nil }
            return state.pendingContinuations.removeFirst()
        }
        guard let continuation else { return false }
        continuation.resume(returning: status)
        return true
    }
}

// MARK: - M2 Core Visibility, SkyLight, TCC & Multi-Display Layout Hardening Tests

@Suite("M2 Core Visibility, SkyLight, TCC & Multi-Display Layout Hardening")
@MainActor
struct M2CoreVisibilityLayoutHardeningTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m2-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Visibility Controller & StageManager Sync

    @Test("LiveWindowVisibilityController: hide decline falls back to AX minimize without RunLoop spin or focus theft")
    func miniaturizeDeclineFallsBackToAXMinimizeWithoutRunLoopSpin() {
        let axClient = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        let controller = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: driver)

        let pid: pid_t = 5001
        let wid = WindowID(50010)
        driver.setStatus(.visible, for: pid)
        driver.setDeclineHide(true, for: pid)
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])

        let start = ContinuousClock.now
        let result = controller.miniaturize(windowID: wid)
        let elapsed = start.duration(to: ContinuousClock.now)

        #expect(result == true)
        #expect(driver.hideCalls == [pid])
        #expect(axClient.minimizeCalls == [SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: wid)])
        // No 20ms RunLoop spin or activation stall.
        #expect(elapsed < .milliseconds(15))
    }

    @Test("LiveWindowVisibilityController: unminiaturize isolates inactive-stage siblings of same PID")
    func unminiaturizeIsolatesInactiveStageSiblings() {
        let axClient = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        let controller = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: driver)

        let pid: pid_t = 6001
        let w1 = WindowID(60011)
        let w2 = WindowID(60012)
        driver.setStatus(.visible, for: pid)

        // Stage 1 -> Empty Stage 2: hides PID 6001 (both w1 and w2 recorded in hiddenWindowsByPID, even though w2 sees app.isHidden == true).
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [w1: pid, w2: pid])
        #expect(controller.miniaturize(windowID: w1) == true)
        #expect(controller.miniaturize(windowID: w2) == true)
        #expect(driver.hideCalls == [pid])

        // Move/restore ONLY w1 into active stage while w2 stays in inactive stage.
        controller.prepareTransition(incomingWindowIDs: [w1], windowPIDs: [w1: pid, w2: pid])
        #expect(controller.unminiaturize(windowID: w1) == true)

        // App was unhidden, and inactive-stage sibling w2 was minimized to prevent cross-stage leakage!
        #expect(driver.unhideCalls == [pid])
        #expect(axClient.minimizeCalls == [SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: w2)])

        // Now switch to Stage containing w2 (outgoing w1 shares PID with incoming w2).
        controller.prepareTransition(incomingWindowIDs: [w2], windowPIDs: [w1: pid, w2: pid])
        #expect(controller.miniaturize(windowID: w1) == true)
        #expect(controller.unminiaturize(windowID: w2) == true)

        #expect(axClient.minimizeCalls == [
            SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: w2),
            SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: w1),
            SpyMinimizeAXClient.MinimizeCall(minimized: false, pid: pid, windowID: w2)
        ])
    }

    @Test("LiveWindowVisibilityController: shared app across stages forces per-window AX minimize")
    func sharedAppAcrossStagesForcesPerWindowMinimize() {
        let axClient = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        let controller = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: driver)

        let pid: pid_t = 6501
        let wOut = WindowID(65011)
        let wIn = WindowID(65012)
        driver.setStatus(.visible, for: pid)

        controller.prepareTransition(incomingWindowIDs: [wIn], windowPIDs: [wOut: pid, wIn: pid])
        #expect(controller.miniaturize(windowID: wOut) == true)
        #expect(driver.hideCalls.isEmpty)
        #expect(axClient.minimizeCalls == [SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: wOut)])
    }

    @Test("StageManager.moveWindow (inactive -> active) updates visibility context and isolates inactive siblings")
    func stageManagerMoveWindowInactiveToActiveIsolatesSibling() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let pid: pid_t = 7001
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 70011, pid: pid, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 70012, pid: pid, displayStableKey: monitor.stableKey, displayID: monitor.displayID)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: .unavailable,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
        )
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let axSpy = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        driver.setStatus(.visible, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axSpy, appVisibilityDriver: driver)
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            watchdog: nil,
            miniaturizer: visController,
            frameParker: nil
        )
        let tracker = FakeWindowTracker(windows: [w1, w2], focusedWindowID: w1.windowID)
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: FakeWindowFrameApplier(),
            policy: DefaultStageWindowPolicy(),
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        let emptyStage = try await manager.createStage(name: "Empty", switchToNewStage: false)
        _ = try await manager.switchToStage(emptyStage.id, reason: .userAction)
        #expect(driver.hideCalls == [pid])

        // Move w1 from inactive Stage 1 to active Empty Stage -> must sync visibility context before restoreWindows
        // so w2 (remaining on Stage 1) is minimized instead of leaking!
        try await manager.moveWindow(w1.windowID, toStageID: emptyStage.id)
        #expect(driver.unhideCalls == [pid])
        #expect(axSpy.minimizeCalls.contains(SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: w2.windowID)))
    }

    @Test("StageManager.bootstrap seeds inactive .miniaturizeHide stash entries to prevent sibling leakage across relaunch")
    func stageManagerBootstrapSeedsInactiveMiniaturizeEntries() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let pid: pid_t = 7101
        let w1 = WindowID(71011)
        let w2 = WindowID(71012)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let s1 = try stageStore.createStage(id: StageID(), name: "Active", mode: .native, primaryDisplayKey: monitor.stableKey, isPinned: false)
        let s2 = try stageStore.createStage(id: StageID(), name: "Hidden", mode: .native, primaryDisplayKey: monitor.stableKey, isPinned: false)
        try stageStore.setActiveStage(id: s1.id, previousID: nil)
        try stageStore.assignWindow(WindowIdentityRecord(windowID: w1, pid: pid, bundleIdentifier: "com.test.app", displayKey: monitor.stableKey), toStageID: s2.id)
        try stageStore.assignWindow(WindowIdentityRecord(windowID: w2, pid: pid, bundleIdentifier: "com.test.app", displayKey: monitor.stableKey), toStageID: s2.id)

        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        _ = try stashJournal.acquireLease()
        try stashJournal.recordStashedWindows([
            StashedWindowRecord(windowID: w1, pid: pid, bundleIdentifier: "com.test.app", stageID: s2.id, stashMethod: .miniaturizeHide, wasMiniaturized: true),
            StashedWindowRecord(windowID: w2, pid: pid, bundleIdentifier: "com.test.app", stageID: s2.id, stashMethod: .miniaturizeHide, wasMiniaturized: true)
        ], stashSpaceID: nil, method: .miniaturizeHide)

        let skyLight = FakeSkyLightBridge(capabilities: .unavailable)
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let axSpy = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        driver.setStatus(.hidden, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axSpy, appVisibilityDriver: driver)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, miniaturizer: visController)

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: FakeWindowTracker(),
            windowAccessibility: FakeWindowFrameApplier(),
            policy: DefaultStageWindowPolicy(),
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        // Move w1 from inactive s2 into active s1; seeded w2 must be minimized on unhide.
        try await manager.moveWindow(w1, toStageID: s1.id)
        #expect(driver.unhideCalls == [pid])
        #expect(axSpy.minimizeCalls.contains(SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: w2)))
    }

    // MARK: - 2. LiveWindowFrameParker & Prune Consistency

    @Test("LiveWindowFrameParker reads, parks at desktopUnion maxX-2/maxY-2 preserving size, and restores")
    func liveWindowFrameParkerReadsParksAndRestores() {
        let axSpy = SpyMinimizeAXClient()
        let pid: pid_t = 8001
        let wid = WindowID(80011)
        let original = CGRect(x: 120, y: 140, width: 820, height: 540)
        axSpy.setWindowFrameSnapshot(original, for: wid)

        let parker = LiveWindowFrameParker(
            axClient: axSpy,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { $0 == wid ? original : nil },
            desktopBoundsProvider: { CGRect(x: 0, y: 0, width: 3840, height: 1080) }
        )

        let read = parker.readFrame(of: wid)
        #expect(read == PersistedRect(original))

        #expect(parker.parkOffscreen(windowID: wid, originalFrame: read) == true)
        #expect(axSpy.setFrameCalls.last?.frame == CGRect(x: 3838, y: 1078, width: 820, height: 540))

        #expect(parker.restoreFrame(windowID: wid, originalFrame: PersistedRect(original)) == true)
        #expect(axSpy.setFrameCalls.last?.frame == original)
    }

    @Test("AppContainer.liveWindowIDs preserves alpha==0 stashed windows while filtering non-stashed ghost windows")
    func appContainerLiveWindowIDsPreservesStashedAlphaZeroWindows() {
        let stashedID = WindowID(9001)
        let ghostAlphaID = WindowID(9002)
        let normalID = WindowID(9003)
        let tinyGhostID = WindowID(9004)
        let nonZeroLayerID = WindowID(9005)

        let bounds800x600 = CGRect(x: 100, y: 100, width: 800, height: 600).dictionaryRepresentation as NSDictionary
        let bounds20x20 = CGRect(x: 0, y: 0, width: 20, height: 20).dictionaryRepresentation as NSDictionary

        let infoList: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: stashedID.rawValue), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 0.0, kCGWindowBounds as String: bounds800x600],
            [kCGWindowNumber as String: NSNumber(value: ghostAlphaID.rawValue), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 0.0, kCGWindowBounds as String: bounds800x600],
            [kCGWindowNumber as String: NSNumber(value: normalID.rawValue), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowBounds as String: bounds800x600],
            [kCGWindowNumber as String: NSNumber(value: tinyGhostID.rawValue), kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowBounds as String: bounds20x20],
            [kCGWindowNumber as String: NSNumber(value: nonZeroLayerID.rawValue), kCGWindowLayer as String: 3, kCGWindowAlpha as String: 1.0, kCGWindowBounds as String: bounds800x600]
        ]

        let live = AppContainer.liveWindowIDs(from: infoList, stashedWindowIDs: [stashedID])
        #expect(live == Set([stashedID, normalID]))
    }

    // MARK: - 3. TCC Edge Bundle ID & didBecomeActive Coalescing

    @Test("LiveTCCPermissionChecker.candidateBrowserBundleIDs includes com.microsoft.edgemac (not edgemdc)")
    func candidateBrowserBundleIDsUsesCorrectEdgeBundleID() {
        #expect(LiveTCCPermissionChecker.candidateBrowserBundleIDs.contains("com.microsoft.edgemac"))
        #expect(!LiveTCCPermissionChecker.candidateBrowserBundleIDs.contains("com.microsoft.edgemdc"))
    }

    @Test("PermissionsManager coalesces triple didBecomeActiveNotification refreshAll(includeAutomation: true) burst")
    func permissionsManagerCoalescesDidBecomeActiveBurst() async {
        let clock = MutableClock()
        let checker = BurstCoalescingTCCChecker()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            now: { clock.now }
        )
        manager.startMonitoring()
        defer { manager.stopMonitoring() }

        var observerTasks: [Task<TCCPermissionSnapshot, Never>] = []
        let sub1 = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { _ in
                observerTasks.append(Task { @MainActor in
                    await manager.refreshAll(includeAutomation: true)
                })
            }
        let sub2 = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { _ in
                observerTasks.append(Task { @MainActor in
                    await manager.refreshAll(includeAutomation: true)
                })
            }
        defer {
            sub1.cancel()
            sub2.cancel()
        }

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(1)

        // Yield so both simulated UI observer tasks enter refreshAll and await the in-flight burst task.
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(checker.automationCallCount == 1)

        checker.resumeAll(with: .granted)
        for task in observerTasks {
            let snap = await task.value
            #expect(snap.automation == .granted)
        }
        #expect(checker.automationCallCount == 1)
        #expect(manager.snapshot.automation == .granted)
    }

    // MARK: - 4. Multi-Display Retile, Overrides & Overlay Aggregation

    @Test("AppContainer.retileActiveStage partitions windows per monitor, honors displayModeOverrides, and aggregates overlays")
    func multiDisplayRetileLayoutsPerMonitorAndHonorsOverrides() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wMain1 = WindowID(11001)
        let wMain2 = WindowID(11002)
        let wExt1 = WindowID(11003)
        let wExt2 = WindowID(11004)
        let mainNativeFrame1 = CGRect(x: 40, y: 60, width: 700, height: 500)
        let mainNativeFrame2 = CGRect(x: 200, y: 120, width: 700, height: 500)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1100, bundleIdentifier: "com.multi.app", localizedName: "MultiApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain1, pid: 1100, title: "Main1", frame: mainNativeFrame1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMain2, pid: 1100, title: "Main2", frame: mainNativeFrame2),
            AXWindowSnapshot(windowID: wExt1, pid: 1100, title: "Ext1", frame: CGRect(x: 1960, y: 60, width: 900, height: 600)),
            AXWindowSnapshot(windowID: wExt2, pid: 1100, title: "Ext2", frame: CGRect(x: 2860, y: 60, width: 900, height: 600))
        ], for: 1100)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        for wid in [wMain1, wMain2, wExt1, wExt2] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)
        }

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        // Part 1: Stage is .native (Auto-BSP off), override secondary display to .tabbedLayout.
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: extMon.stableKey)
        await harness.container.dispatchShortcutAction(.retileStage)

        let extWrites = harness.axClient.setFrameHistory.filter { $0.windowID == wExt1 || $0.windowID == wExt2 }
        #expect(!extWrites.isEmpty)
        for write in extWrites {
            #expect(extMon.safeAreaFrame.contains(write.frame) || extMon.frame.intersects(write.frame))
            #expect(!mainMon.frame.intersects(write.frame))
        }

        // Part 2: Both displays in .tabbedLayout -> each display's windows stay inside its own safeAreaFrame and overlays have distinct IDs.
        harness.container.windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: extMon.stableKey)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let mainFinal1 = harness.axClient.setFrameHistory.last { $0.windowID == wMain1 }?.frame
        let mainFinal2 = harness.axClient.setFrameHistory.last { $0.windowID == wMain2 }?.frame
        let extFinal1 = harness.axClient.setFrameHistory.last { $0.windowID == wExt1 }?.frame
        let extFinal2 = harness.axClient.setFrameHistory.last { $0.windowID == wExt2 }?.frame

        #expect(mainFinal1.map { mainMon.safeAreaFrame.contains($0) } == true)
        #expect(mainFinal2.map { mainMon.safeAreaFrame.contains($0) } == true)
        #expect(extFinal1.map { extMon.safeAreaFrame.contains($0) } == true)
        #expect(extFinal2.map { extMon.safeAreaFrame.contains($0) } == true)
        // 2 panes per monitor * 2 monitors = 4 distinct overlay pane models!
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 4)
    }

    // MARK: - 5. Debounced Live Auto-Retile & Loop Safety

    @Test("Debounced auto-retile tiles new windows without pushing undo and ignores frame-only updates")
    func debouncedAutoRetileWithoutUndoPollutionOrLoops() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(12001)
        let w2 = WindowID(12002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1200, bundleIdentifier: "com.auto.app", localizedName: "AutoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 1200, title: "A1", frame: CGRect(x: 50, y: 60, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: 1200)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let undoCountBefore = harness.container.layoutUndoStack.undoCount

        // Add w2 dynamically via windowTracker.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 1200, title: "A1", frame: CGRect(x: 50, y: 60, width: 600, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 1200, title: "A2", frame: CGRect(x: 300, y: 120, width: 600, height: 400))
        ], for: 1200)
        await harness.container.windowTracker.refreshAll()

        // Wait for debounced auto-retile (100ms).
        for _ in 0..<30 where harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 }) == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.axClient.setFrameHistory.contains { $0.windowID == w2 })
        // Background auto-retile must NOT push to layoutUndoStack!
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBefore)

        // Frame-only update on the same monitor must NOT trigger recursive auto-retile.
        let countAfterRetile = harness.axClient.setFrameHistory.count
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 1200, title: "A1", frame: CGRect(x: 80, y: 80, width: 610, height: 410), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 1200, title: "A2", frame: CGRect(x: 310, y: 130, width: 610, height: 410))
        ], for: 1200)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.axClient.setFrameHistory.count == countAfterRetile)
    }

    // MARK: - 6. Inactive-Stage .native Frame Restoration

    @Test("Stage transitioning back to .native while inactive restores pre-Bento frames when re-activated")
    func inactiveStageTransitionBackToNativeRestoresFramesOnReactivation() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wid = WindowID(13001)
        let originalNativeFrame = CGRect(x: 150, y: 150, width: 700, height: 500)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1300, bundleIdentifier: "com.native.restore", localizedName: "RestoreApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 1300, title: "Doc", frame: originalNativeFrame, isMain: true, isFocused: true)
        ], for: 1300)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: true)
        _ = try await harness.container.stageManager.moveWindow(wid, toStageID: stage2.id)

        // Transition Stage 2 .native -> .bentoBox while active (captures originalNativeFrame).
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let tiledFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wid }?.frame)
        #expect(tiledFrame != originalNativeFrame)

        // Switch away to Stage 1, then set Stage 2 back to .native while inactive.
        _ = try await harness.container.stageManager.switchToStage(stage1ID, reason: .userAction)
        try harness.container.stageManager.setStageMode(id: stage2.id, mode: .native)

        // Switch back to Stage 2 -> originalNativeFrame must be restored!
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        for _ in 0..<20 where harness.axClient.setFrameHistory.last(where: { $0.windowID == wid })?.frame != originalNativeFrame {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.setFrameHistory.last { $0.windowID == wid }?.frame == originalNativeFrame)
    }

    // MARK: - 7. Bento Preset Switch Migration

    @Test("Bento preset switch clears obsolete pane IDs while re-assigning identical preset preserves tab selection")
    func bentoPresetSwitchClearsObsoletePaneIDs() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(14001)
        let w2 = WindowID(14002)
        let w3 = WindowID(14003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1400, bundleIdentifier: "com.bento.app", localizedName: "BentoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 1400, title: "B1", frame: CGRect(x: 40, y: 40, width: 600, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 1400, title: "B2", frame: CGRect(x: 140, y: 40, width: 600, height: 400)),
            AXWindowSnapshot(windowID: w3, pid: 1400, title: "B3", frame: CGRect(x: 240, y: 40, width: 600, height: 400))
        ], for: 1400)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        for wid in [w1, w2, w3] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)
        }

        // Assign Dual Split (2 panes) and activate Bento Box.
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stageID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let dualPaneIDs = Set(try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)?.rootNode.allPaneIDs))
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == dualPaneIDs)

        // Select tab index 1 in the pane that holds 2 windows, then re-assign the SAME Dual Split preset.
        if let multiPane = harness.container.presetPaneTabOverlayController.activeModels.values.first(where: { $0.tabs.count > 1 }) {
            harness.container.presetPaneTabOverlayController.onSelectTab?(multiPane.paneID, 1)
            for _ in 0..<20 where harness.container.presetPaneTabOverlayController.activeModels[multiPane.paneID]?.tabs.firstIndex(where: \.isActive) != 1 {
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(harness.container.presetPaneTabOverlayController.activeModels[multiPane.paneID]?.tabs.firstIndex(where: \.isActive) == 1)
            try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stageID, persist: true)
            try harness.container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
            try await Task.sleep(for: .milliseconds(50))
            #expect(harness.container.presetPaneTabOverlayController.activeModels[multiPane.paneID]?.tabs.firstIndex(where: \.isActive) == 1)
        }

        // Switch to Bento Trio (3 panes) and re-trigger setStageMode(.tabbedLayout) like SettingsViewModel does.
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.bentoTrioPresetID, to: stageID, persist: true)
        try harness.container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)

        let trioPaneIDs = Set(try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID)?.rootNode.allPaneIDs))
        for _ in 0..<25 where Set(harness.container.presetPaneTabOverlayController.activeModels.keys) != trioPaneIDs {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == trioPaneIDs)
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys).isDisjoint(with: dualPaneIDs))
    }

    // MARK: - 8. Post-Animation Z-Order Raise for Bento Box & Tabbed Layout

    @Test("Post-animation Z-order raise executes after spring convergence for both .bentoBox and .tabbedLayout")
    func postAnimationZOrderRaiseForBentoAndTabbed() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(15001)
        let w2 = WindowID(15002)
        let w3 = WindowID(15003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1500, bundleIdentifier: "com.raise.app", localizedName: "RaiseApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 1500, title: "R1", frame: CGRect(x: 40, y: 40, width: 600, height: 400)),
            AXWindowSnapshot(windowID: w2, pid: 1500, title: "R2", frame: CGRect(x: 140, y: 40, width: 600, height: 400)),
            AXWindowSnapshot(windowID: w3, pid: 1500, title: "R3", frame: CGRect(x: 240, y: 40, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: 1500)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = true
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        for wid in [w1, w2, w3] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)
        }

        // 1. Bento Box with spring animation enabled.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let raisesBeforeConverge = harness.axClient.raisedWindows.count
        #expect(harness.container.tileAnimator.isAnimating == true)

        for _ in 0..<240 where harness.container.tileAnimator.isAnimating {
            harness.container.tileAnimator.step(dt: 1.0 / 60.0)
            await Task.yield()
        }
        #expect(harness.container.tileAnimator.isAnimating == false)

        for _ in 0..<120 where harness.axClient.raisedWindows.count < raisesBeforeConverge + 2 || harness.axClient.raisedWindows.last != w3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.raisedWindows.count >= raisesBeforeConverge + 2)
        #expect(harness.axClient.raisedWindows.last == w3)

        // 2. Tabbed Layout with spring animation enabled.
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let tabbedRaisesBefore = harness.axClient.raisedWindows.count
        for _ in 0..<240 where harness.container.tileAnimator.isAnimating {
            harness.container.tileAnimator.step(dt: 1.0 / 60.0)
            await Task.yield()
        }
        #expect(harness.container.tileAnimator.isAnimating == false)
        for _ in 0..<120 where harness.axClient.raisedWindows.count < tabbedRaisesBefore + 2 || harness.axClient.raisedWindows.last != w3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.raisedWindows.count >= tabbedRaisesBefore + 2)
        #expect(harness.axClient.raisedWindows.last == w3)
    }

    // MARK: - 9. Per-Display StageManager Switch Scope

    @Test("StageManager per-display switch isolates stash and restore to the target display")
    func stageManagerPerDisplaySwitchIsolatesTargetDisplay() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let d1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-D1", hardwareSerial: "SN-1", index: 1, isMain: true)
        let d2 = M2StageTestFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-D2",
            hardwareSerial: "SN-2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )
        let wD1 = M2StageTestFixtures.makeTrackedWindow(id: 2101, pid: 210, displayStableKey: d1.stableKey, displayID: d1.displayID)
        let wD2Stage1 = M2StageTestFixtures.makeTrackedWindow(id: 2102, pid: 211, displayStableKey: d2.stableKey, displayID: d2.displayID)
        let wD2Stage2 = M2StageTestFixtures.makeTrackedWindow(id: 2103, pid: 212, displayStableKey: d2.stableKey, displayID: d2.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [d1, d2],
            initialWindows: [wD1, wD2Stage1, wD2Stage2]
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let stage2 = try await harness.manager.createStage(name: "S2", switchToNewStage: false).id
        try await harness.manager.moveWindow(wD2Stage2.windowID, toStageID: stage2)
        // Stash stage2 window initially via a global roundtrip or directly ensure it's stashed when moving to stage2.
        let result = try await harness.manager.switchToStage(stage2, scope: .display(d2.stableKey), reason: .userAction)
        guard case let .switched(summary) = result else {
            Issue.record("Expected switched result for display D2, got \(result)")
            return
        }

        #expect(summary.stashedWindowCount == 1)
        #expect(harness.manager.activeStageID(forDisplayKey: d2.stableKey) == stage2)
        #expect(harness.manager.previousStageIDByDisplay[d2.stableKey] == stage1)
        #expect(harness.manager.activeStageID(forDisplayKey: d1.stableKey) == stage1)

        // Only wD2Stage1 (on D2) was stashed; wD1 (on D1) remains unstashed and visible!
        let stashedIDs = try Set(harness.stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(stashedIDs == Set([wD2Stage1.windowID]))
    }

    // MARK: - 10. Iteration 2 Remediation Regression Tests

    @Test("T1B: StageManager.bootstrap seeds inactive .miniaturizeHide entries BEFORE recovering active-stage windows")
    func bootstrapSeedsInactiveMiniaturizeBeforeActiveRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let pid: pid_t = 32001
        let wActive = WindowID(32011)
        let wInactive = WindowID(32012)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let s1 = try stageStore.createStage(id: StageID(), name: "Active", mode: .native, primaryDisplayKey: monitor.stableKey, isPinned: false)
        let s2 = try stageStore.createStage(id: StageID(), name: "Inactive", mode: .native, primaryDisplayKey: monitor.stableKey, isPinned: false)
        try stageStore.setActiveStage(id: s1.id, previousID: nil)
        try stageStore.assignWindow(WindowIdentityRecord(windowID: wActive, pid: pid, bundleIdentifier: "com.test.crash", displayKey: monitor.stableKey), toStageID: s1.id)
        try stageStore.assignWindow(WindowIdentityRecord(windowID: wInactive, pid: pid, bundleIdentifier: "com.test.crash", displayKey: monitor.stableKey), toStageID: s2.id)

        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        _ = try stashJournal.acquireLease()
        try stashJournal.recordStashedWindows([
            StashedWindowRecord(windowID: wActive, pid: pid, bundleIdentifier: "com.test.crash", stageID: s1.id, stashMethod: .miniaturizeHide, wasMiniaturized: true),
            StashedWindowRecord(windowID: wInactive, pid: pid, bundleIdentifier: "com.test.crash", stageID: s2.id, stashMethod: .miniaturizeHide, wasMiniaturized: true)
        ], stashSpaceID: nil, method: .miniaturizeHide)

        let skyLight = FakeSkyLightBridge(capabilities: .unavailable)
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let axSpy = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        driver.setStatus(.hidden, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axSpy, appVisibilityDriver: driver)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, miniaturizer: visController)

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: FakeWindowTracker(),
            windowAccessibility: FakeWindowFrameApplier(),
            policy: DefaultStageWindowPolicy(),
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        // Active wActive was recovered on bootstrap, unhiding pid, and inactive sibling wInactive MUST be minimized immediately!
        #expect(driver.unhideCalls == [pid])
        #expect(axSpy.minimizeCalls.contains(SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: wInactive)))
        #expect(!axSpy.minimizeCalls.contains(SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: wActive)))
    }

    @Test("T1C: StageManager.moveWindow includes other displays' active stages so shared-PID windows on Display 2 are not hidden")
    func moveWindowMultiDisplayDoesNotHideSiblingOnOtherDisplay() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let d1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-D1", hardwareSerial: "SN-1", index: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let d2 = M2StageTestFixtures.makeMonitor(displayID: 2, displayUUID: "UUID-D2", hardwareSerial: "SN-2", index: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let pid: pid_t = 33001
        let wD1 = M2StageTestFixtures.makeTrackedWindow(id: 33011, pid: pid, displayStableKey: d1.stableKey, displayID: d1.displayID)
        let wD2 = M2StageTestFixtures.makeTrackedWindow(id: 33012, pid: pid, frame: CGRect(x: 1500, y: 100, width: 600, height: 400), displayStableKey: d2.stableKey, displayID: d2.displayID)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: .unavailable,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(displayIdentifier: d1.fingerprint.displayUUID, currentSpaceID: 1, spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "S1")]),
                ManagedDisplaySpacesSnapshot(displayIdentifier: d2.fingerprint.displayUUID, currentSpaceID: 2, spaces: [SkyLightSpaceDescriptor(spaceID: 2, type: .user, uuid: "S2")])
            ]
        )
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let axSpy = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        driver.setStatus(.visible, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axSpy, appVisibilityDriver: driver)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, miniaturizer: visController)
        let tracker = FakeWindowTracker(windows: [wD1, wD2], focusedWindowID: wD1.windowID)

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [d1, d2]),
            windowTracker: tracker,
            windowAccessibility: FakeWindowFrameApplier(),
            policy: DefaultStageWindowPolicy(),
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        let s1 = manager.stages[0].id
        let s2 = try await manager.createStage(name: "Inactive", switchToNewStage: false).id
        let s3 = try await manager.createStage(name: "Display2Active", primaryDisplayKey: d2.stableKey, switchToNewStage: false).id

        // Move wD2 to s3 and activate s3 ONLY on Display 2.
        try await manager.moveWindow(wD2.windowID, toStageID: s3)
        _ = try await manager.switchToStage(s3, scope: .display(d2.stableKey), reason: .userAction)
        #expect(manager.activeStageID(forDisplayKey: d1.stableKey) == s1)
        #expect(manager.activeStageID(forDisplayKey: d2.stableKey) == s3)

        // Move wD1 from active s1 (on D1) to inactive s2 -> must NOT call app.hide(pid) because wD2 is visible on D2!
        let hideCountBefore = driver.hideCalls.count
        try await manager.moveWindow(wD1.windowID, toStageID: s2)
        #expect(driver.hideCalls.count == hideCountBefore)
        #expect(axSpy.minimizeCalls.contains(SpyMinimizeAXClient.MinimizeCall(minimized: true, pid: pid, windowID: wD1.windowID)))

        // Move wD1 back from inactive s2 to active s1 -> must NOT minimize wD2 on D2!
        let minCallsBeforeRestore = axSpy.minimizeCalls.count
        try await manager.moveWindow(wD1.windowID, toStageID: s1)
        let newMinCalls = axSpy.minimizeCalls.dropFirst(minCallsBeforeRestore)
        let minimizedWD2 = newMinCalls.contains { $0.windowID == wD2.windowID && $0.minimized }
        #expect(!minimizedWD2)
    }

    @Test("T2B-4: LiveWindowFrameParker.readFrame returns nil on zero-sized AX snapshot without clobbering restore")
    func liveWindowFrameParkerRejectsZeroAXSnapshot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let axSpy = SpyMinimizeAXClient()
        let pid: pid_t = 8101
        let wid = WindowID(81011)
        axSpy.setWindowFrameSnapshot(.zero, for: wid)

        let parker = LiveWindowFrameParker(
            axClient: axSpy,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in nil },
            displaysProvider: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        #expect(parker.readFrame(of: wid) == nil)
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: nil) == false)

        // Verify WindowSpaceStash with alphaOnly never records PersistedRect.zero or calls setWindowFrame(.zero) on restore.
        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(capabilities: .alphaOnly)
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal, frameParker: parker)

        _ = try stash.stashWindows([
            StashWindowRequest(windowID: wid, pid: pid, bundleIdentifier: "com.zero.test", stageID: nil, displayUUID: "UUID-1", originalFrame: nil)
        ])
        let entries = try journal.pendingRescueEntries()
        #expect(entries.first?.originalFrame == nil)

        _ = try stash.restoreWindows([wid])
        #expect(axSpy.setFrameCalls.isEmpty)
    }

    @Test("T2B-3: LiveWindowFrameParker.parkOffscreen parks strictly inside an active display on L-shaped topologies")
    func liveWindowFrameParkerParksInsideActiveDisplayOnLShapedTopology() {
        let axSpy = SpyMinimizeAXClient()
        let pid: pid_t = 8201
        let wLeft = WindowID(82011)
        let wRight = WindowID(82012)
        let leftRect = CGRect(x: -1200, y: 200, width: 800, height: 600)
        let rightRect = CGRect(x: 100, y: 120, width: 700, height: 500)
        let lShapedDisplays = [
            CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            CGRect(x: 0, y: 0, width: 1440, height: 900)
        ]

        let parker = LiveWindowFrameParker(
            axClient: axSpy,
            pidLookup: { ($0 == wLeft || $0 == wRight) ? pid : nil },
            frameLookup: { wid in
                if wid == wLeft { return leftRect }
                if wid == wRight { return rightRect }
                return nil
            },
            displaysProvider: { lShapedDisplays }
        )

        #expect(parker.parkOffscreen(windowID: wLeft, originalFrame: PersistedRect(leftRect)) == true)
        let parkedLeft = axSpy.setFrameCalls.last?.frame
        #expect(parkedLeft?.size == leftRect.size)
        #expect(parkedLeft.map { frame in lShapedDisplays.contains { $0.contains(frame.origin) } } == true)
        #expect(parkedLeft?.origin != CGPoint(x: 1438, y: 1078))

        #expect(parker.parkOffscreen(windowID: wRight, originalFrame: PersistedRect(rightRect)) == true)
        let parkedRight = axSpy.setFrameCalls.last?.frame
        #expect(parkedRight?.size == rightRect.size)
        #expect(parkedRight.map { frame in lShapedDisplays.contains { $0.contains(frame.origin) } } == true)
        #expect(parkedRight?.origin == CGPoint(x: 1438, y: 898))

        #expect(parker.restoreFrame(windowID: wLeft, originalFrame: PersistedRect(leftRect)) == true)
        #expect(axSpy.setFrameCalls.last?.frame == leftRect)
    }

    @Test("T4-Mon2SplitDesync: Secondary-monitor Bento split resize updates windows and overlays on ALL monitors")
    func secondaryMonitorSplitResizeUpdatesAllMonitors() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wMon1 = WindowID(41001)
        let wMon2 = WindowID(41002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4100, bundleIdentifier: "com.split.app", localizedName: "SplitApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMon1, pid: 4100, title: "M1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMon2, pid: 4100, title: "M2", frame: CGRect(x: 1960, y: 60, width: 700, height: 500))
        ], for: 4100)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wMon1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(wMon2, toStageID: stageID)

        let unlockedPreset = BentoPreset(
            id: UUID(),
            name: "Unlocked Dual Split",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(unlockedPreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(unlockedPreset.id, to: stageID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let initialM1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame)
        let initialM2Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame)

        // Find the resize handle belonging to the secondary monitor and commit a 0.35 ratio resize.
        let extHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        harness.container.bspResizeOverlayController.onDragEnded?(extHandle.splitID, 0.35)

        for _ in 0..<150 {
            let curM1 = harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame
            let curM2 = harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame
            let curExtRatio = harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if curM1 != initialM1Frame && curM2 != initialM2Frame,
               let curExtRatio, abs(curExtRatio - 0.35) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let updatedM1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame)
        let updatedM2Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame)
        #expect(updatedM1Frame.width < initialM1Frame.width)
        #expect(updatedM2Frame.width < initialM2Frame.width)
        let resizedExtHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(resizedExtHandle.ratio - 0.35) < 0.001)

        // Verify updated window frames match the updated overlay pane tab-bar widths on BOTH monitors.
        let mainPane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wMon1 })
            }
        )
        let extPane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wMon2 })
            }
        )
        #expect(abs(updatedM1Frame.width - mainPane.cgTabBarFrame.width) < 1.0)
        #expect(abs(updatedM2Frame.width - extPane.cgTabBarFrame.width) < 1.0)
    }

    @Test("T4-StaleEmptyMonOverlay: Emptying Monitor 1 prunes stale pane state so tab clicks on Monitor 2 never resurrect Monitor 1 overlays")
    func staleEmptyMonitorOverlayNotResurrected() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wMon1 = WindowID(42001)
        let wMon2a = WindowID(42002)
        let wMon2b = WindowID(42003)
        let wMon2c = WindowID(42004)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4200, bundleIdentifier: "com.prune.app", localizedName: "PruneApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMon1, pid: 4200, title: "M1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMon2a, pid: 4200, title: "M2A", frame: CGRect(x: 1960, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: wMon2b, pid: 4200, title: "M2B", frame: CGRect(x: 2260, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: wMon2c, pid: 4200, title: "M2C", frame: CGRect(x: 2560, y: 60, width: 700, height: 500))
        ], for: 4200)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        for wid in [wMon1, wMon2a, wMon2b, wMon2c] {
            _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stage1ID)
        }

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 4)

        // Move wMon1 to an inactive stage so Monitor 1 has 0 windows in Stage 1 while Monitor 2 retains 2 windows.
        let stage2 = try await harness.container.stageManager.createStage(name: "Other", switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(wMon1, toStageID: stage2.id)

        for _ in 0..<30 where harness.container.presetPaneTabOverlayController.activeModels.count != 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 2)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        // Trigger refreshActiveOverlaysFromStoredState() via a tab click on Monitor 2.
        let extMultiPane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first { $0.tabs.count > 1 }
        )
        harness.container.presetPaneTabOverlayController.onSelectTab?(extMultiPane.paneID, 1)
        for _ in 0..<20 where harness.container.presetPaneTabOverlayController.activeModels[extMultiPane.paneID]?.tabs.firstIndex(where: \.isActive) != 1 {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Monitor 1 overlays MUST NOT resurrect!
        #expect(harness.container.presetPaneTabOverlayController.activeModels.count == 2)
        for model in harness.container.presetPaneTabOverlayController.activeModels.values {
            #expect(extMon.frame.intersects(model.cgTabBarFrame))
            #expect(!mainMon.frame.intersects(model.cgTabBarFrame))
        }
    }

    @Test("T6C: Cancelled inFlightAppActiveTask does not clobber lastAppActiveRefresh or newer burst task")
    func cancelledAppActiveTaskDoesNotClobberNewerBurstTask() async {
        let clock = MutableClock()
        let checker = BurstCoalescingTCCChecker()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .seconds(60),
            normalPollingInterval: .seconds(60),
            observeSystemNotifications: true,
            now: { clock.now }
        )
        manager.startMonitoring()
        defer { manager.stopMonitoring() }

        // 1. Start Task A via didBecomeActiveNotification.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(1)

        // 2. Reset & refresh cancels Task A and initiates reset's refresh (call #2).
        let resetTask = Task { @MainActor in
            await manager.resetAndRefreshPermission(.automation)
        }
        await checker.waitUntilAutomationCallCount(2)

        // 3. Start Task B via a new didBecomeActiveNotification (call #3).
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await checker.waitUntilAutomationCallCount(3)

        // 4. Resume Task A with stale pre-reset .granted -> must be ignored because Task A was cancelled/superseded.
        #expect(checker.resumeNext(with: .granted) == true)
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(manager.snapshot.automation != .granted)

        // 5. Resume resetTask's call (#2) with .notDetermined.
        #expect(checker.resumeNext(with: .notDetermined) == true)
        _ = await resetTask.value

        // 6. refreshAll(includeAutomation: true) during Task B's burst MUST await Task B (not return stale .granted)!
        let waiterTask = Task { @MainActor in
            await manager.refreshAll(includeAutomation: true)
        }
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(checker.automationCallCount == 3)

        // 7. Resume Task B with .denied -> waiterTask and manager.snapshot both see .denied.
        #expect(checker.resumeNext(with: .denied) == true)
        let waitedSnap = await waiterTask.value
        #expect(waitedSnap.automation == .denied)
        #expect(manager.snapshot.automation == .denied)
    }

    @Test("T1C-3 & T1C-4: StageManager.moveWindow stashes and restores windows moved out of or into a display-active non-primary stage")
    @MainActor
    func moveWindowDisplayScopedTransitionsOnNonPrimaryActiveStage() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let d1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-D1", hardwareSerial: "SN-1", index: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let d2 = M2StageTestFixtures.makeMonitor(displayID: 2, displayUUID: "UUID-D2", hardwareSerial: "SN-2", index: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let pidD1: pid_t = 34001
        let pidD2Out: pid_t = 34002
        let pidD2In: pid_t = 34003
        let wD1 = M2StageTestFixtures.makeTrackedWindow(id: 34011, pid: pidD1, displayStableKey: d1.stableKey, displayID: d1.displayID, isFocused: true)
        let wD2Active = M2StageTestFixtures.makeTrackedWindow(id: 34012, pid: pidD2Out, frame: CGRect(x: 1500, y: 100, width: 600, height: 400), displayStableKey: d2.stableKey, displayID: d2.displayID)
        let wD2Stashed = M2StageTestFixtures.makeTrackedWindow(id: 34013, pid: pidD2In, frame: CGRect(x: 1560, y: 140, width: 600, height: 400), displayStableKey: d2.stableKey, displayID: d2.displayID)

        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: .unavailable,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(displayIdentifier: d1.fingerprint.displayUUID, currentSpaceID: 1, spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "S1")]),
                ManagedDisplaySpacesSnapshot(displayIdentifier: d2.fingerprint.displayUUID, currentSpaceID: 2, spaces: [SkyLightSpaceDescriptor(spaceID: 2, type: .user, uuid: "S2")])
            ]
        )
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let axSpy = SpyMinimizeAXClient()
        let driver = FakeAppVisibilityDriver()
        driver.setStatus(.visible, for: pidD1)
        driver.setStatus(.visible, for: pidD2Out)
        driver.setStatus(.visible, for: pidD2In)
        let visController = LiveWindowVisibilityController(axClient: axSpy, appVisibilityDriver: driver)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, miniaturizer: visController)
        let tracker = FakeWindowTracker(windows: [wD1, wD2Active, wD2Stashed], focusedWindowID: wD1.windowID)
        let frameApplier = FakeWindowFrameApplier()

        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [d1, d2]),
            windowTracker: tracker,
            windowAccessibility: frameApplier,
            policy: DefaultStageWindowPolicy(),
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        let s1 = manager.stages[0].id
        let s2 = try await manager.createStage(name: "Inactive", switchToNewStage: false).id
        let s3 = try await manager.createStage(name: "Display2Active", primaryDisplayKey: d2.stableKey, switchToNewStage: false).id

        try await manager.moveWindow(wD2Active.windowID, toStageID: s3)
        try await manager.moveWindow(wD2Stashed.windowID, toStageID: s2)
        _ = try await manager.switchToStage(s3, scope: .display(d2.stableKey), reason: .userAction)

        #expect(manager.activeStageID == s1)
        #expect(manager.activeStageID(forDisplayKey: d1.stableKey) == s1)
        #expect(manager.activeStageID(forDisplayKey: d2.stableKey) == s3)
        #expect(try stashJournal.pendingRescueEntries().map(\.windowID) == [wD2Stashed.windowID])

        // T1C-3: Move wD2Active out of display-active non-primary stage s3 -> inactive s2.
        // Even though s3 != activeStageID (s1), wD2Active is visible on Display 2 and MUST be stashed.
        let hideCountBefore = driver.hideCalls.count
        try await manager.moveWindow(wD2Active.windowID, toStageID: s2)
        let pendingAfterT1C3 = Set(try stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(pendingAfterT1C3 == Set([wD2Stashed.windowID, wD2Active.windowID]))
        #expect(driver.hideCalls.count > hideCountBefore)
        #expect(driver.hideCalls.contains(pidD2Out))
        #expect(!driver.hideCalls.contains(pidD1))

        // T1C-4: Move stashed wD2Stashed from inactive s2 -> display-active non-primary stage s3.
        // Even though s3 != activeStageID (s1), wD2Stashed MUST be restored, raised, and focused on Display 2.
        let unhideCountBefore = driver.unhideCalls.count
        frameApplier.clear()
        try await manager.moveWindow(wD2Stashed.windowID, toStageID: s3)
        let pendingAfterT1C4 = Set(try stashJournal.pendingRescueEntries().map(\.windowID))
        #expect(pendingAfterT1C4 == Set([wD2Active.windowID]))
        #expect(driver.unhideCalls.count > unhideCountBefore)
        #expect(driver.unhideCalls.contains(pidD2In))
        #expect(frameApplier.operationLabels.contains("raise:\(wD2Stashed.windowID.rawValue)"))
        #expect(frameApplier.operationLabels.contains("focus:\(wD2Stashed.windowID.rawValue)"))
        #expect(manager.stage(for: s3)?.focusedWindowByDisplay[d2.stableKey] == wD2Stashed.windowID)
    }

    @Test("T4-Mon2SplitDesync-2: undoLayout after Bento split resize reverts BOTH window frames and BentoPreset overlays across all monitors")
    @MainActor
    func secondaryMonitorSplitResizeUndoRestoresPresetAndOverlays() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wMon1 = WindowID(41101)
        let wMon2 = WindowID(41102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4110, bundleIdentifier: "com.splitundo.app", localizedName: "SplitUndoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMon1, pid: 4110, title: "M1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMon2, pid: 4110, title: "M2", frame: CGRect(x: 1960, y: 60, width: 700, height: 500))
        ], for: 4110)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wMon1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(wMon2, toStageID: stageID)

        let unlockedPreset = BentoPreset(
            id: UUID(),
            name: "Unlocked Dual Split Undo",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(unlockedPreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(unlockedPreset.id, to: stageID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let initialM1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame)
        let initialM2Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame)

        // Resize via secondary monitor handle to ratio 0.35.
        let extHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        harness.container.bspResizeOverlayController.onDragEnded?(extHandle.splitID, 0.35)

        for _ in 0..<150 {
            let curM1 = harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame
            let curM2 = harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame
            let curExtRatio = harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if curM1 != initialM1Frame && curM2 != initialM2Frame,
               let curExtRatio, abs(curExtRatio - 0.35) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let resizedM1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame)
        let resizedM2Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame)
        #expect(resizedM1Frame.width < initialM1Frame.width)
        #expect(resizedM2Frame.width < initialM2Frame.width)
        let resizedExtHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(resizedExtHandle.ratio - 0.35) < 0.001)

        // Undo layout -> MUST revert stored BentoPreset ratio, window frames, tab-bar overlays, and resize handles on BOTH monitors.
        await harness.container.dispatchShortcutAction(.undoLayout)

        let restoredPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stageID))
        if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredPreset.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node on restored BentoPreset")
        }

        let undoneM1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon1 }?.frame)
        let undoneM2Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wMon2 }?.frame)
        #expect(abs(undoneM1Frame.width - initialM1Frame.width) < 1.0)
        #expect(abs(undoneM2Frame.width - initialM2Frame.width) < 1.0)

        let mainPane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wMon1 })
            }
        )
        let extPane = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wMon2 })
            }
        )
        #expect(abs(undoneM1Frame.width - mainPane.cgTabBarFrame.width) < 1.0)
        #expect(abs(undoneM2Frame.width - extPane.cgTabBarFrame.width) < 1.0)

        let restoredExtHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(restoredExtHandle.ratio - 0.5) < 0.001)
    }

    @Test("T1C-4-AutoRetile-A/B: Moving a window into a display-active non-primary .tabbedLayout stage auto-retiles that display whether primary stage is .native or .tabbedLayout")
    @MainActor
    func displayActiveNonPrimaryStageAutoRetilesOnWindowMove() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(43001)
        let wD2Active = WindowID(43002)
        let wD2MovedInA = WindowID(43003)
        let wD2MovedInB = WindowID(43004)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4301, bundleIdentifier: "com.d1.app", localizedName: "D1App", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 4302, bundleIdentifier: "com.d2a.app", localizedName: "D2AppA", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 4303, bundleIdentifier: "com.d2b.app", localizedName: "D2AppB", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 4304, bundleIdentifier: "com.d2c.app", localizedName: "D2AppC", isRegularActivationPolicy: true, isActive: false)
        ])
        let wD1InitialFrame = CGRect(x: 60, y: 80, width: 700, height: 500)
        let wD2MovedInAInitial = CGRect(x: 1980, y: 80, width: 640, height: 420)
        let wD2MovedInBInitial = CGRect(x: 2040, y: 120, width: 640, height: 420)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 4301, title: "D1", frame: wD1InitialFrame, isMain: true, isFocused: true)
        ], for: 4301)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2Active, pid: 4302, title: "D2Active", frame: CGRect(x: 1960, y: 60, width: 700, height: 500), isMain: true)
        ], for: 4302)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2MovedInA, pid: 4303, title: "D2InA", frame: wD2MovedInAInitial, isMain: true)
        ], for: 4303)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2MovedInB, pid: 4304, title: "D2InB", frame: wD2MovedInBInitial, isMain: true)
        ], for: 4304)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "Inactive", mode: .native, switchToNewStage: false).id
        let s3 = try await harness.container.stageManager.createStage(name: "D2Bento", mode: .tabbedLayout, primaryDisplayKey: extMon.stableKey, switchToNewStage: false).id

        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2Active, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2MovedInA, toStageID: s2)
        try await harness.container.stageManager.moveWindow(wD2MovedInB, toStageID: s2)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: mainMon.stableKey) == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: extMon.stableKey) == s3)

        // Wait for any initial switch-retile on D2 to settle.
        for _ in 0..<150 where harness.axClient.setFrameHistory.last(where: { $0.windowID == wD2Active }) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Case A: s1 on D1 is .native (auto-BSP off), s3 on D2 is .tabbedLayout. Moving wD2MovedInA -> s3 MUST auto-retile s3 on D2!
        let historyCountBeforeA = harness.axClient.setFrameHistory.count
        let undoCountBeforeA = harness.container.layoutUndoStack.undoCount
        try await harness.container.stageManager.moveWindow(wD2MovedInA, toStageID: s3)
        for _ in 0..<150 {
            let hasTiledMoveA = harness.axClient.setFrameHistory[historyCountBeforeA...].contains { $0.windowID == wD2MovedInA }
            let overlayHasMoveA = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2MovedInA })
            }
            if hasTiledMoveA && overlayHasMoveA {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let tiledFrameA = try #require(harness.axClient.setFrameHistory[historyCountBeforeA...].last { $0.windowID == wD2MovedInA }?.frame)
        #expect(extMon.frame.intersects(tiledFrameA))
        #expect(tiledFrameA != wD2MovedInAInitial)
        #expect(!harness.axClient.setFrameHistory[historyCountBeforeA...].contains { $0.windowID == wD1 })
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBeforeA)

        // Case B: s1 on D1 is ALSO .tabbedLayout. Moving wD2MovedInB -> s3 MUST retile s3 on D2 (not only s1 on D1)!
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let historyCountBeforeB = harness.axClient.setFrameHistory.count
        try await harness.container.stageManager.moveWindow(wD2MovedInB, toStageID: s3)
        for _ in 0..<150 {
            let hasTiledMoveB = harness.axClient.setFrameHistory[historyCountBeforeB...].contains { $0.windowID == wD2MovedInB }
            let overlayHasMoveB = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2MovedInB })
            }
            if hasTiledMoveB && overlayHasMoveB {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let tiledFrameB = try #require(harness.axClient.setFrameHistory[historyCountBeforeB...].last { $0.windowID == wD2MovedInB }?.frame)
        #expect(extMon.frame.intersects(tiledFrameB))
        #expect(tiledFrameB != wD2MovedInBInitial)
        let d1OverlayExists = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
            mainMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD1 })
        }
        let d2OverlayExists = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
            extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2MovedInB })
        }
        #expect(d1OverlayExists == true)
        #expect(d2OverlayExists == true)
    }

    @Test("T4-AssignPresetUndo: undoLayout after SettingsViewModel.assignBentoPresetToActiveStage restores previous BentoPreset, pane states, overlays, and frames")
    @MainActor
    func assignBentoPresetToActiveStageUndoRestoresPreviousPresetAndPaneStates() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(44001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4400, bundleIdentifier: "com.presetundo.app", localizedName: "PresetUndoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 4400, title: "Main", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 4400)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)

        let pA = BentoPreset(
            id: UUID(),
            name: "Preset A 50-50",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right A", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let pB = BentoPreset(
            id: UUID(),
            name: "Preset B 70-30",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.7,
                first: .pane(id: UUID(), title: "Left B", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(pA, persist: true)
        try harness.container.tabbedPresetStore.upsertPreset(pB, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(pA.id, to: stageID, persist: true)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let frameA = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        let paneIDsA = Set(pA.rootNode.allPaneIDs)
        let paneIDsB = Set(pB.rootNode.allPaneIDs)
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == paneIDsA)

        // Assign pB via SettingsViewModel (mutates tabbedPresetStore before .stageModeChanged triggers retile).
        let historyBeforeAssignB = harness.axClient.setFrameHistory.count
        harness.container.settingsViewModel.assignBentoPresetToActiveStage(pB.id)
        for _ in 0..<150 {
            let hasBFrame = harness.axClient.setFrameHistory[historyBeforeAssignB...].contains { $0.windowID == w1 }
            let overlaysAreB = Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == paneIDsB
            if hasBFrame && overlaysAreB {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let frameB = try #require(harness.axClient.setFrameHistory[historyBeforeAssignB...].last { $0.windowID == w1 }?.frame)
        #expect(frameB.width > frameA.width)
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == paneIDsB)

        // Undo MUST restore preset pA, pA's pane IDs with w1 inside a pane, and frameA width!
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == pA.id)
        let restoredPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stageID))
        if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredPreset.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node on restored preset pA")
        }
        #expect(Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == paneIDsA)
        let panesWithWin = harness.container.presetPaneTabOverlayController.activeModels.values.filter {
            $0.tabs.contains(where: { $0.windowID == w1 })
        }
        #expect(panesWithWin.count == 1)
        let frameAfterUndo = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        #expect(abs(frameAfterUndo.width - frameA.width) < 1.0)
    }

    @Test("T4-UndoAcrossSetMode: undoLayout popping setModeBentoBox restores .native mode, dismisses overlays, restores pre-Bento frames, and reverses setModeNative")
    @MainActor
    func undoLayoutAcrossSetModeRestoresModeOverlaysAndFrames() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(45001)
        let w2 = WindowID(45002)
        let preBentoFrame1 = CGRect(x: 120, y: 120, width: 700, height: 500)
        let preBentoFrame2 = CGRect(x: 240, y: 160, width: 720, height: 520)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4500, bundleIdentifier: "com.modeundo.app", localizedName: "ModeUndoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 4500, title: "W1", frame: preBentoFrame1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 4500, title: "W2", frame: preBentoFrame2, isMain: false, isFocused: false)
        ], for: 4500)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stageID)

        let unlockedPreset = BentoPreset(
            id: UUID(),
            name: "Mode Undo Split",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(unlockedPreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(unlockedPreset.id, to: stageID, persist: true)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))

        // 1. Switch .native -> .tabbedLayout, then resize twice (0.5 -> 0.35 -> 0.25).
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(!harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        #expect(!harness.container.bspResizeOverlayController.activeModels.isEmpty)

        let handle1 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeResize1 = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(handle1.splitID, 0.35)
        for _ in 0..<150 {
            let ratio = harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if harness.axClient.setFrameHistory.count > countBeforeResize1,
               let ratio, abs(ratio - 0.35) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let handle2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(handle2.ratio - 0.35) < 0.001)

        let countBeforeResize2 = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(handle2.splitID, 0.25)
        for _ in 0..<150 {
            let ratio = harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if harness.axClient.setFrameHistory.count > countBeforeResize2,
               let ratio, abs(ratio - 0.25) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let handleAfterResize2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(handleAfterResize2.ratio - 0.25) < 0.001)

        // Undo #1 -> 0.35, .tabbedLayout, overlays present.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(abs((harness.container.bspResizeOverlayController.activeModels.values.first?.ratio ?? 0) - 0.35) < 0.001)

        // Undo #2 -> 0.5, .tabbedLayout, overlays present.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(abs((harness.container.bspResizeOverlayController.activeModels.values.first?.ratio ?? 0) - 0.5) < 0.001)

        // Undo #3 (popping setModeBentoBox's snapshot) -> MUST revert to .native, 0 overlays, and pre-Bento frames!
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        #expect(harness.container.bspResizeOverlayController.activeModels.isEmpty)
        #expect(harness.container.bspResizeOverlayController.isShowing == false)
        #expect(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame == preBentoFrame1)
        #expect(harness.axClient.setFrameHistory.last { $0.windowID == w2 }?.frame == preBentoFrame2)

        // 2. Also verify .tabbedLayout -> .setModeNative -> .undoLayout cleanly restores .tabbedLayout & overlays.
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(!harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .native)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: stageID)?.mode == .tabbedLayout)
        #expect(!harness.container.presetPaneTabOverlayController.activeModels.isEmpty)
        #expect(!harness.container.bspResizeOverlayController.activeModels.isEmpty)
    }

    @Test("T1C-4-D2LayoutUndo: split resize, tear-off tab, and option-swap on display-active non-primary .tabbedLayout stage s3 on D2 revert cleanly on undoLayout")
    @MainActor
    func displayActiveNonPrimaryStageLayoutUndoRevertsSplitTearOffAndOptionSwap() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(46001)
        let wD2a = WindowID(46002)
        let wD2b = WindowID(46003)
        let wD2c = WindowID(46004)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4601, bundleIdentifier: "com.d1undo.app", localizedName: "D1Undo", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 4602, bundleIdentifier: "com.d2undo.app", localizedName: "D2Undo", isRegularActivationPolicy: true, isActive: false)
        ])
        let wD1Frame = CGRect(x: 60, y: 80, width: 700, height: 500)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 4601, title: "D1Main", frame: wD1Frame, isMain: true, isFocused: true)
        ], for: 4601)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 4602, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 4602, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420)),
            AXWindowSnapshot(windowID: wD2c, pid: 4602, title: "D2C", frame: CGRect(x: 2120, y: 140, width: 640, height: 420))
        ], for: 4602)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2BentoUndo",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id

        let pD2 = BentoPreset(
            id: UUID(),
            name: "D2 Unlocked Split",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "D2 Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "D2 Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(pD2, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(pD2.id, to: s3, persist: true)

        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2c, toStageID: s3)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: mainMon.stableKey) == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: extMon.stableKey) == s3)

        // Wait for s3 on extMon to tile and publish resize + tab overlays.
        for _ in 0..<150 {
            let hasHandle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            let hasPaneA = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2a })
            }
            let hasFrameA = harness.axClient.setFrameHistory.contains { $0.windowID == wD2a }
            if hasHandle && hasPaneA && hasFrameA {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let initialD2aFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        let initialD2cFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2c }?.frame)
        let d2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )

        // 1. Split resize on D2 (0.5 -> 0.35), then undoLayout -> reverts s3 preset, overlay ratio, and frame.
        let historyBeforeResize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d2Handle.splitID, 0.35)
        for _ in 0..<150 {
            let curRatio = harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if harness.axClient.setFrameHistory.count > historyBeforeResize,
               let curRatio, abs(curRatio - 0.35) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let resizedFrameA = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(resizedFrameA.width < initialD2aFrame.width)

        await harness.container.dispatchShortcutAction(.undoLayout)
        let restoredPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s3))
        if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredPreset.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node on s3 after split resize undo")
        }
        let restoredHandle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(restoredHandle.ratio - 0.5) < 0.001)
        let undoneResizeFrameA = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(undoneResizeFrameA.width - initialD2aFrame.width) < 1.0)
        #expect(!harness.axClient.setFrameHistory.contains { $0.windowID == wD1 })

        // 2. Tear-off tab wD2c on D2, then undoLayout -> restores wD2c into its original pane and frame.
        let origPaneForC = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2c })
            }
        )
        let historyBeforeTearOff = harness.axClient.setFrameHistory.count
        harness.container.presetPaneTabOverlayController.onTearOffTab?(origPaneForC.paneID, wD2c)
        for _ in 0..<150 {
            let stillInPane = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2c })
            }
            if !stillInPane && harness.axClient.setFrameHistory[historyBeforeTearOff...].contains(where: { $0.windowID == wD2c }) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let stillPresentOnExtMon = harness.container.presetPaneTabOverlayController.activeModels.values.contains {
            extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains { $0.windowID == wD2c }
        }
        #expect(!stillPresentOnExtMon)

        await harness.container.dispatchShortcutAction(.undoLayout)
        let restoredPaneForC = try #require(
            harness.container.presetPaneTabOverlayController.activeModels[origPaneForC.paneID]
        )
        #expect(restoredPaneForC.tabs.contains(where: { $0.windowID == wD2c }))
        let undoneTearOffFrameC = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2c }?.frame)
        #expect(undoneTearOffFrameC == initialD2cFrame)

        // 3. Option-swap panes on D2, then undoLayout -> restores active tabs back into their original panes and frames.
        let origPaneForA = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2a })
            }
        )
        let origPaneForB = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2b })
            }
        )
        #expect(origPaneForA.paneID != origPaneForB.paneID)
        let activeWinInPaneA = try #require(origPaneForA.tabs.first(where: \.isActive)?.windowID)
        let activeWinInPaneB = try #require(origPaneForB.tabs.first(where: \.isActive)?.windowID)
        let preSwapFrameA = try #require(harness.axClient.setFrameHistory.last { $0.windowID == activeWinInPaneA }?.frame)

        let historyBeforeSwap = harness.axClient.setFrameHistory.count
        harness.container.presetPaneTabOverlayController.onOptionSwap?(origPaneForA.paneID, origPaneForB.paneID)
        for _ in 0..<150 {
            let swappedAInB = harness.container.presetPaneTabOverlayController.activeModels[origPaneForB.paneID]?.tabs.contains {
                $0.windowID == activeWinInPaneA
            } == true
            if swappedAInB && harness.axClient.setFrameHistory[historyBeforeSwap...].contains(where: { $0.windowID == activeWinInPaneA }) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.container.presetPaneTabOverlayController.activeModels[origPaneForB.paneID]?.tabs.contains {
            $0.windowID == activeWinInPaneA
        } == true)
        #expect(harness.container.presetPaneTabOverlayController.activeModels[origPaneForA.paneID]?.tabs.contains {
            $0.windowID == activeWinInPaneB
        } == true)

        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.presetPaneTabOverlayController.activeModels[origPaneForA.paneID]?.tabs.contains {
            $0.windowID == activeWinInPaneA
        } == true)
        #expect(harness.container.presetPaneTabOverlayController.activeModels[origPaneForB.paneID]?.tabs.contains {
            $0.windowID == activeWinInPaneB
        } == true)
        let undoneSwapFrameA = try #require(harness.axClient.setFrameHistory.last { $0.windowID == activeWinInPaneA }?.frame)
        #expect(undoneSwapFrameA == preSwapFrameA)
    }

    @Test("T4-AssignPresetEmptyS1WithD2Window: empty primary .tabbedLayout stage s1 (0 windows) with window on D2 restores previous preset pA on undoLayout")
    @MainActor
    func assignBentoPresetOnEmptyPrimaryStageWithD2WindowRestoresPreviousPresetOnUndo() async throws {
        for d2Mode in [DefaultWindowMode.tabbedLayout, DefaultWindowMode.native] {
            let harness = M8AppTestHarness()
            defer { harness.cleanup() }

            let wD2 = WindowID(47001)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: 4701, bundleIdentifier: "com.empty1.app", localizedName: "EmptyS1D2", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wD2, pid: 4701, title: "D2Only", frame: CGRect(x: 1960, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
            ], for: 4701)

            await harness.container.start()
            harness.container.preferencesStore.springAnimationEnabled = false
            harness.container.preferencesStore.tilingAutoBSPEnabled = false
            await harness.container.windowTracker.refreshAll()

            let monitors = harness.container.monitorManager.connectedMonitors()
            let extMon = try #require(monitors.first(where: { !$0.isMain }))
            let s1 = try #require(harness.container.stageManager.activeStageID)
            let s3 = try await harness.container.stageManager.createStage(
                name: "D2Stage-\(d2Mode.rawValue)",
                mode: d2Mode,
                primaryDisplayKey: extMon.stableKey,
                switchToNewStage: false
            ).id
            try await harness.container.stageManager.moveWindow(wD2, toStageID: s3)
            _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
            await harness.container.stageManager.waitForPendingTrackerEvents()

            #expect(harness.container.stageManager.stage(for: s1)?.windows.isEmpty == true)

            let pA = BentoPreset(
                id: UUID(),
                name: "Empty S1 Preset A",
                isBuiltIn: false,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .pane(id: UUID(), title: "A1", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: UUID(), title: "A2", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
            let pB = BentoPreset(
                id: UUID(),
                name: "Empty S1 Preset B",
                isBuiltIn: false,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.7,
                    first: .pane(id: UUID(), title: "B1", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: UUID(), title: "B2", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
            try harness.container.tabbedPresetStore.upsertPreset(pA, persist: true)
            try harness.container.tabbedPresetStore.upsertPreset(pB, persist: true)
            try harness.container.tabbedPresetStore.assignPreset(pA.id, to: s1, persist: true)

            try harness.container.stageManager.setStageMode(id: s1, mode: .tabbedLayout)
            await harness.container.stageModeTransitionTask?.value
            let undoCountAfterMode = harness.container.layoutUndoStack.undoCount

            harness.container.settingsViewModel.assignBentoPresetToActiveStage(pB.id)
            for _ in 0..<150 {
                if harness.container.layoutUndoStack.undoCount > undoCountAfterMode {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == pB.id)
            #expect(harness.container.layoutUndoStack.undoCount > undoCountAfterMode)

            await harness.container.dispatchShortcutAction(.undoLayout)
            #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == pA.id)
            let restoredPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: s1))
            if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredPreset.rootNode {
                #expect(abs(ratio - 0.5) < 0.001)
            } else {
                Issue.record("Expected split root node on restored preset pA")
            }
        }
    }

    @Test("T1C-4-D2LayoutUndo-SharedPresetD1Consistency: undoLayout after split resize reverts windows, overlays, and preset across BOTH D1 and D2 sharing a BentoPreset")
    @MainActor
    func sharedPresetAcrossDisplayActiveStagesRevertsBothMonitorsOnUndo() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(48001)
        let wD2a = WindowID(48002)
        let wD2b = WindowID(48003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4801, bundleIdentifier: "com.shared1.app", localizedName: "SharedD1", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 4802, bundleIdentifier: "com.shared2.app", localizedName: "SharedD2", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 4801, title: "D1Main", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 4801)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 4802, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 4802, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420))
        ], for: 4802)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let sharedPreset = BentoPreset(
            id: UUID(),
            name: "Shared Unlocked Split",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(sharedPreset, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2SharedBento",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id
        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s3, persist: true)

        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        #expect(harness.container.stageManager.activeStageID == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: mainMon.stableKey) == s1)
        #expect(harness.container.stageManager.activeStageID(forDisplayKey: extMon.stableKey) == s3)

        for _ in 0..<150 {
            let hasD1Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                mainMon.frame.intersects($0.containerCGFrame)
            }
            let hasD2Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            let hasD1Frame = harness.axClient.setFrameHistory.contains { $0.windowID == wD1 }
            let hasD2Frame = harness.axClient.setFrameHistory.contains { $0.windowID == wD2a }
            if hasD1Handle && hasD2Handle && hasD1Frame && hasD2Frame {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let initialD1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let initialD2aFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(initialD1Frame.width - 960.0) < 1.0)
        #expect(abs(initialD2aFrame.width - 1280.0) < 1.0)

        // 1. Resize via D2 (s3) handle to 0.35 -> both D2 (wD2a) and D1 (wD1) resize to 35%.
        let d2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeD2Resize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d2Handle.splitID, 0.35)
        for _ in 0..<150 {
            let hasD1Update = harness.axClient.setFrameHistory[countBeforeD2Resize...].contains { $0.windowID == wD1 }
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeD2Resize...].contains { $0.windowID == wD2a }
            let d2Ratio = harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if hasD1Update && hasD2Update, let d2Ratio, abs(d2Ratio - 0.35) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let resizedD1AfterD2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let resizedD2aAfterD2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(resizedD1AfterD2.width - 672.0) < 1.0)
        #expect(abs(resizedD2aAfterD2.width - 896.0) < 1.0)

        // Undo D2 resize -> BOTH wD2a on D2 AND wD1 on D1 MUST revert to 50% (960.0 / 1280.0) matching overlays and store!
        await harness.container.dispatchShortcutAction(.undoLayout)

        let undoneD1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let undoneD2aFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(undoneD1Frame.width - 960.0) < 1.0)
        #expect(abs(undoneD2aFrame.width - 1280.0) < 1.0)

        let d1HandleAfterUndo = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let d2HandleAfterUndo = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d1HandleAfterUndo.ratio - 0.5) < 0.001)
        #expect(abs(d2HandleAfterUndo.ratio - 0.5) < 0.001)

        let d1PaneAfterUndo = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD1 })
            }
        )
        let d2PaneAfterUndo = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.cgTabBarFrame) && $0.tabs.contains(where: { $0.windowID == wD2a })
            }
        )
        #expect(abs(undoneD1Frame.width - d1PaneAfterUndo.cgTabBarFrame.width) < 1.0)
        #expect(abs(undoneD2aFrame.width - d2PaneAfterUndo.cgTabBarFrame.width) < 1.0)

        let restoredAfterD2Undo = try #require(harness.container.tabbedPresetStore.preset(id: sharedPreset.id))
        if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredAfterD2Undo.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node after D2 undo")
        }

        // 2. Symmetric check: resize via D1 (s1) handle to 0.65 -> undoLayout -> BOTH D1 and D2 revert to 0.5.
        let countBeforeD1Resize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d1HandleAfterUndo.splitID, 0.65)
        for _ in 0..<150 {
            let hasD1Update = harness.axClient.setFrameHistory[countBeforeD1Resize...].contains { $0.windowID == wD1 }
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeD1Resize...].contains { $0.windowID == wD2a }
            let d1Ratio = harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }?.ratio
            if hasD1Update && hasD2Update, let d1Ratio, abs(d1Ratio - 0.65) < 0.001 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let resizedD1AfterD1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let resizedD2aAfterD1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(resizedD1AfterD1.width > 960.0)
        #expect(resizedD2aAfterD1.width > 1280.0)

        await harness.container.dispatchShortcutAction(.undoLayout)
        let symUndoneD1Frame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let symUndoneD2aFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(symUndoneD1Frame.width - 960.0) < 1.0)
        #expect(abs(symUndoneD2aFrame.width - 1280.0) < 1.0)
        let symD1Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let symD2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(symD1Handle.ratio - 0.5) < 0.001)
        #expect(abs(symD2Handle.ratio - 0.5) < 0.001)
    }

    @Test("Probe2-DisplayModeOverride-InactiveS1: undoLayout reverts display-active D2 sibling sharing preset when .native+override s1 is inactive without writing inactive D1 windows")
    @MainActor
    func displayModeOverrideInactiveS1UndoRevertsSiblingD2WithoutWritingInactiveD1() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(49001)
        let wD2a = WindowID(49002)
        let wD2b = WindowID(49003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 4901, bundleIdentifier: "com.probe2a.app", localizedName: "Probe2A", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 4902, bundleIdentifier: "com.probe2b.app", localizedName: "Probe2B", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 4901, title: "D1Override", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 4901)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 4902, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 4902, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420))
        ], for: 4902)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let sharedPreset = BentoPreset(
            id: UUID(),
            name: "Probe2 Shared",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(sharedPreset, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(
            name: "D1Other",
            mode: .native,
            primaryDisplayKey: mainMon.stableKey,
            switchToNewStage: false
        ).id
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2Shared",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id

        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s3, persist: true)
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: mainMon.stableKey)

        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()
        await harness.container.dispatchShortcutAction(.retileStage)

        for _ in 0..<150 {
            let hasD1Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                mainMon.frame.intersects($0.containerCGFrame)
            }
            let hasD2Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            if hasD1Handle && hasD2Handle {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // Resize via D1 (s1, which is .native globally + .tabbedLayout displayModeOverride) to 0.35.
        let d1Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeResize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d1Handle.splitID, 0.35)
        for _ in 0..<150 {
            let hasD1Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD1 }
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD2a }
            if hasD1Update && hasD2Update {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let d1Resized = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let d2Resized = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d1Resized.width - 672.0) < 1.0)
        #expect(abs(d2Resized.width - 896.0) < 1.0)

        // Switch D1 away to s2 (s1 is now inactive on all displays, while s3 remains active on D2).
        // Assign a distinct preset to s2 so s2 does not share sharedPreset with s3 even with D1 displayModeOverride.
        let s2OtherPreset = BentoPreset(
            id: UUID(),
            name: "S2 Other",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.6,
                first: .pane(id: UUID(), title: "O1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "O2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(s2OtherPreset, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(s2OtherPreset.id, to: s2, persist: true)

        _ = try await harness.container.stageManager.switchToStage(s2, scope: .display(mainMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let countBeforeUndo = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.undoLayout)

        let inactiveWD1Writes = harness.axClient.setFrameHistory[countBeforeUndo...].filter { $0.windowID == wD1 }.count
        #expect(inactiveWD1Writes == 0)

        let d2AfterUndo = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d2AfterUndo.width - 1280.0) < 1.0)

        let d2HandleAfterUndo = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d2HandleAfterUndo.ratio - 0.5) < 0.001)

        let restoredPreset = try #require(harness.container.tabbedPresetStore.preset(id: sharedPreset.id))
        if case let .split(id: _, axis: _, ratio: ratio, first: _, second: _) = restoredPreset.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node after Probe 2 undo")
        }
    }

    @Test("Probe3-InactiveS3-TargetFramesPollution: undoLayout when previous.stageID is inactive on all monitors never writes frames to inactive stashed windows")
    @MainActor
    func inactiveStageUndoDoesNotPolluteStashedWindowsAndRevertsSiblingD1() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(50001)
        let wD2a = WindowID(50002)
        let wD2b = WindowID(50003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 5001, bundleIdentifier: "com.probe3a.app", localizedName: "Probe3A", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 5002, bundleIdentifier: "com.probe3b.app", localizedName: "Probe3B", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 5001, title: "D1Main", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 5001)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 5002, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 5002, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420))
        ], for: 5002)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let sharedPreset = BentoPreset(
            id: UUID(),
            name: "Probe3 Shared",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(sharedPreset, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2Bento",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id
        let s4 = try await harness.container.stageManager.createStage(
            name: "D2OtherNative",
            mode: .native,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id

        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s3, persist: true)
        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        for _ in 0..<150 {
            let hasD2Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            let hasD1Frame = harness.axClient.setFrameHistory.contains { $0.windowID == wD1 }
            if hasD2Handle && hasD1Frame {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // Resize via D2 (s3) handle to 0.35 -> both D1 (672.0) and D2 (896.0) resize.
        let d2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeResize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d2Handle.splitID, 0.35)
        for _ in 0..<150 {
            let hasD1Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD1 }
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD2a }
            if hasD1Update && hasD2Update {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // Switch D2 away to s4 so s3 (and wD2a, wD2b) is inactive on all monitors.
        _ = try await harness.container.stageManager.switchToStage(s4, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        let countBeforeUndo = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.undoLayout)

        let inactiveWD2Writes = harness.axClient.setFrameHistory[countBeforeUndo...].filter {
            $0.windowID == wD2a || $0.windowID == wD2b
        }.count
        #expect(inactiveWD2Writes == 0)

        let wD1AfterUndo = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        #expect(abs(wD1AfterUndo.width - 960.0) < 1.0)
        let d1HandleAfterUndo = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d1HandleAfterUndo.ratio - 0.5) < 0.001)
    }

    @Test("Probe5-AssignOtherPresetThenUndoTwice: resizing shared pA on D2, assigning pB on D1, then undoing twice preserves pA@0.35 on u1 and reverts both D1 and D2 to 0.5 on u2")
    @MainActor
    func assignOtherPresetAfterSiblingResizeThenUndoTwicePreservesBothSplits() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(51001)
        let wD2a = WindowID(51002)
        let wD2b = WindowID(51003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 5101, bundleIdentifier: "com.probe5a.app", localizedName: "Probe5A", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 5102, bundleIdentifier: "com.probe5b.app", localizedName: "Probe5B", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 5101, title: "D1Main", frame: CGRect(x: 60, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 5101)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 5102, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 5102, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420))
        ], for: 5102)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let pA = BentoPreset(
            id: UUID(),
            name: "Preset A",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "A1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "A2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let pB = BentoPreset(
            id: UUID(),
            name: "Preset B",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.7,
                first: .pane(id: UUID(), title: "B1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "B2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(pA, persist: true)
        try harness.container.tabbedPresetStore.upsertPreset(pB, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2SharedA",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id

        try harness.container.tabbedPresetStore.assignPreset(pA.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(pA.id, to: s3, persist: true)
        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        for _ in 0..<150 {
            let hasD2Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            if hasD2Handle {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // 1. Resize pA via D2 (s3) to 0.35 -> wD1 = 672.0, wD2a = 896.0.
        let d2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeResize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d2Handle.splitID, 0.35)
        for _ in 0..<150 {
            let hasD1Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD1 }
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeResize...].contains { $0.windowID == wD2a }
            if hasD1Update && hasD2Update {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let undoCountAfterResize = harness.container.layoutUndoStack.undoCount

        // 2. Assign pB (0.7) to active stage s1 on D1 -> wD1 = 1344.0 while D2 stays 896.0.
        let countBeforeAssign = harness.axClient.setFrameHistory.count
        harness.container.settingsViewModel.assignBentoPresetToActiveStage(pB.id)
        for _ in 0..<150 {
            let hasD1Assign = harness.axClient.setFrameHistory[countBeforeAssign...].contains { $0.windowID == wD1 }
            if hasD1Assign && harness.container.layoutUndoStack.undoCount > undoCountAfterResize {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let d1AfterAssign = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        #expect(abs(d1AfterAssign.width - 1344.0) < 1.0)

        // 3. First undoLayout (u1): s1 reverts to pA@0.35 (672.0), D2 MUST stay at 0.35 (896.0)!
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: s1) == pA.id)
        let d1AfterU1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let d2AfterU1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d1AfterU1.width - 672.0) < 1.0)
        #expect(abs(d2AfterU1.width - 896.0) < 1.0)
        let d2HandleAfterU1 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d2HandleAfterU1.ratio - 0.35) < 0.001)
        let pAAfterU1 = try #require(harness.container.tabbedPresetStore.preset(id: pA.id))
        if case let .split(id: _, axis: _, ratio: ratioU1, first: _, second: _) = pAAfterU1.rootNode {
            #expect(abs(ratioU1 - 0.35) < 0.001)
        } else {
            Issue.record("Expected split root node for pA after u1")
        }

        // 4. Second undoLayout (u2): pA reverts from 0.35 to 0.5 across BOTH D1 (960.0) and D2 (1280.0)!
        await harness.container.dispatchShortcutAction(.undoLayout)
        let d1AfterU2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        let d2AfterU2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d1AfterU2.width - 960.0) < 1.0)
        #expect(abs(d2AfterU2.width - 1280.0) < 1.0)
        let d1HandleAfterU2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let d2HandleAfterU2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d1HandleAfterU2.ratio - 0.5) < 0.001)
        #expect(abs(d2HandleAfterU2.ratio - 0.5) < 0.001)
        let pAAfterU2 = try #require(harness.container.tabbedPresetStore.preset(id: pA.id))
        if case let .split(id: _, axis: _, ratio: ratioU2, first: _, second: _) = pAAfterU2.rootNode {
            #expect(abs(ratioU2 - 0.5) < 0.001)
        } else {
            Issue.record("Expected split root node for pA after u2")
        }
    }

    @Test("Probe9-SetModeNativeThenD2ResizeThenUndoTwice: setModeNative on s1 followed by D2 shared-preset resize and two undoLayouts cleanly restores D2 then s1")
    @MainActor
    func setModeNativeThenD2ResizeThenTwoUndosRestoresCleanly() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wD1 = WindowID(52001)
        let wD2a = WindowID(52002)
        let wD2b = WindowID(52003)
        let nativeD1Frame = CGRect(x: 60, y: 80, width: 700, height: 500)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 5201, bundleIdentifier: "com.probe9a.app", localizedName: "Probe9A", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 5202, bundleIdentifier: "com.probe9b.app", localizedName: "Probe9B", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: 5201, title: "D1Main", frame: nativeD1Frame, isMain: true, isFocused: true)
        ], for: 5201)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD2a, pid: 5202, title: "D2A", frame: CGRect(x: 1960, y: 60, width: 640, height: 420), isMain: true),
            AXWindowSnapshot(windowID: wD2b, pid: 5202, title: "D2B", frame: CGRect(x: 2040, y: 100, width: 640, height: 420))
        ], for: 5202)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainMon = try #require(monitors.first(where: { $0.isMain }))
        let extMon = try #require(monitors.first(where: { !$0.isMain }))

        let sharedPreset = BentoPreset(
            id: UUID(),
            name: "Probe9 Shared",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: UUID(), title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(), title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        try harness.container.tabbedPresetStore.upsertPreset(sharedPreset, persist: true)

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s3 = try await harness.container.stageManager.createStage(
            name: "D2Bento",
            mode: .tabbedLayout,
            primaryDisplayKey: extMon.stableKey,
            switchToNewStage: false
        ).id

        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s1, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(sharedPreset.id, to: s3, persist: true)
        try await harness.container.stageManager.moveWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.moveWindow(wD2a, toStageID: s3)
        try await harness.container.stageManager.moveWindow(wD2b, toStageID: s3)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        _ = try await harness.container.stageManager.switchToStage(s3, scope: .display(extMon.stableKey), reason: .userAction)
        await harness.container.stageManager.waitForPendingTrackerEvents()

        for _ in 0..<150 {
            let hasD1Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                mainMon.frame.intersects($0.containerCGFrame)
            }
            let hasD2Handle = harness.container.bspResizeOverlayController.activeModels.values.contains {
                extMon.frame.intersects($0.containerCGFrame)
            }
            if hasD1Handle && hasD2Handle {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // 1. Switch s1 to .native -> wD1 restores nativeD1Frame (700.0) while D2 stays in Bento (1280.0).
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.stageManager.stage(for: s1)?.mode == .native)
        let d1AfterSetNative = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        #expect(abs(d1AfterSetNative.width - nativeD1Frame.width) < 1.0)

        // 2. Resize D2 (s3) to 0.35 -> D2 updates to 896.0 while .native s1 on D1 gets zero writes.
        let d2Handle = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        let countBeforeD2Resize = harness.axClient.setFrameHistory.count
        harness.container.bspResizeOverlayController.onDragEnded?(d2Handle.splitID, 0.35)
        for _ in 0..<150 {
            let hasD2Update = harness.axClient.setFrameHistory[countBeforeD2Resize...].contains { $0.windowID == wD2a }
            if hasD2Update {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.axClient.setFrameHistory[countBeforeD2Resize...].filter { $0.windowID == wD1 }.isEmpty)
        let d2AfterResize = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d2AfterResize.width - 896.0) < 1.0)

        // 3. First undoLayout: D2 reverts to 0.5 (1280.0), s1 remains .native with zero writes to wD1.
        let countBeforeUndo1 = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: s1)?.mode == .native)
        #expect(harness.axClient.setFrameHistory[countBeforeUndo1...].filter { $0.windowID == wD1 }.isEmpty)
        let d2AfterU1 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD2a }?.frame)
        #expect(abs(d2AfterU1.width - 1280.0) < 1.0)

        // 4. Second undoLayout: s1 reverts to .tabbedLayout at 0.5 (960.0), both D1 and D2 overlays active at 0.5.
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.stageManager.stage(for: s1)?.mode == .tabbedLayout)
        let d1AfterU2 = try #require(harness.axClient.setFrameHistory.last { $0.windowID == wD1 }?.frame)
        #expect(abs(d1AfterU2.width - 960.0) < 1.0)
        let d1HandleAfterU2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                mainMon.frame.intersects($0.containerCGFrame)
            }
        )
        let d2HandleAfterU2 = try #require(
            harness.container.bspResizeOverlayController.activeModels.values.first {
                extMon.frame.intersects($0.containerCGFrame)
            }
        )
        #expect(abs(d1HandleAfterU2.ratio - 0.5) < 0.001)
        #expect(abs(d2HandleAfterU2.ratio - 0.5) < 0.001)
    }
}
