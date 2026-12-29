@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Stage Transition Curtain & Hide Strategy Regressions")
struct StageTransitionCurtainAndHideStrategyTests {
    private final class MockDisplaySnapshotCapturer: DisplaySnapshotCapturing, @unchecked Sendable {
        struct State: Sendable {
            var hasPermission: Bool
            var captureCalls: [CGRect] = []
            var shouldFail: Bool = false
            var failRects: Set<CGFloat> = []
        }

        private let lock: OSAllocatedUnfairLock<State>
        private let stubImage: CGImage

        init(hasPermission: Bool = true) {
            self.lock = OSAllocatedUnfairLock(initialState: State(hasPermission: hasPermission))
            self.stubImage = Self.make1x1Image()
        }

        var captureCalls: [CGRect] { lock.withLock { $0.captureCalls } }
        var hasPermission: Bool { lock.withLock { $0.hasPermission } }

        func setPermission(_ value: Bool) {
            lock.withLock { $0.hasPermission = value }
        }

        func setFailOrigins(_ xs: Set<CGFloat>) {
            lock.withLock { $0.failRects = xs }
        }

        func captureRect(_ cgRect: CGRect) async -> CGImage? {
            let state = lock.withLock { s -> State in
                s.captureCalls.append(cgRect)
                return s
            }
            guard state.hasPermission, !state.shouldFail, !state.failRects.contains(cgRect.minX) else { return nil }
            return stubImage
        }

        private static func make1x1Image() -> CGImage {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            var pixel: [UInt8] = [18, 22, 28, 255]
            let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }
    }

    private final class SpyVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
        private struct State: Sendable {
            var hiddenPIDs: Set<pid_t> = []
            var hideCalls: [pid_t] = []
            var unhideCalls: [pid_t] = []
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
        var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }

        @MainActor func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
            lock.withLock { $0.hiddenPIDs.contains(pid) ? .hidden : .visible }
        }

        @MainActor func hideApplication(pid: pid_t) -> Bool {
            lock.withLock {
                $0.hideCalls.append(pid)
                $0.hiddenPIDs.insert(pid)
            }
            return true
        }

        @MainActor func unhideApplication(pid: pid_t) -> Bool {
            lock.withLock {
                $0.unhideCalls.append(pid)
                $0.hiddenPIDs.remove(pid)
            }
            return true
        }
    }

    private func makeMonitor(displayID: CGDirectDisplayID = 101, frame: CGRect = CGRect(x: 0, y: 0, width: 2560, height: 1440), extraTopSafeInset: CGFloat = 0) -> MonitorSnapshot {
        let visible = CGRect(x: frame.minX, y: frame.minY + 30, width: frame.width, height: frame.height - 30)
        let safeArea = CGRect(x: visible.minX, y: visible.minY + extraTopSafeInset, width: visible.width, height: visible.height - extraTopSafeInset)
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(displayUUID: "UUID-\(displayID)"),
            index: 0,
            localizedName: "Display \(displayID)",
            nickname: nil,
            frame: frame,
            visibleFrame: visible,
            safeAreaFrame: safeArea,
            appKitFrame: frame,
            appKitVisibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 30),
            appKitSafeAreaFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 30),
            spacingRule: DisplaySpacingRule(),
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil,
            isExcluded: false,
            isPinned: false
        )
    }

    // MARK: - Test 1: Curtain captures once, reuses on rapid switch, waits for non-parked readiness, respects Reduce Motion

    @Test("StageTransitionCurtainController captures once, reuses frame on rapid switch, waits for non-parked onscreen readiness, and respects Reduce Motion")
    @MainActor
    func curtainControllerCapturesPresentsReusesOnRapidSwitchAndReleasesWhenWindowsReady() async {
        let capturer = MockDisplaySnapshotCapturer(hasPermission: true)
        let monitor = makeMonitor()
        let wid = WindowID(40001)
        let outgoingWID = WindowID(40002)
        let parkedFrame = CGRect(x: 2558, y: 1438, width: 900, height: 600)
        let settledFrame = CGRect(x: 100, y: 100, width: 900, height: 600)
        let frameBox = OSAllocatedUnfairLock<CGRect>(initialState: parkedFrame)
        let outgoingFrameBox = OSAllocatedUnfairLock<CGRect>(initialState: settledFrame)
        struct PollCounters: Sendable {
            var total = 0
            var settledIncomingOnly = 0
            var bothReady = 0
        }
        let countersBox = OSAllocatedUnfairLock<PollCounters>(initialState: PollCounters())

        let controller = StageTransitionCurtainController(
            capturer: capturer,
            orderPanelsOnScreen: false,
            reduceMotionProvider: { true },
            windowInfosLookup: { ids in
                let widFrame = frameBox.withLock { $0 }
                let outgoingFrame = outgoingFrameBox.withLock { $0 }
                countersBox.withLock { c in
                    c.total += 1
                    if widFrame == settledFrame && outgoingFrame == settledFrame {
                        c.settledIncomingOnly += 1
                    } else if widFrame == settledFrame && outgoingFrame == parkedFrame {
                        c.bothReady += 1
                    }
                }
                var result: [WindowID: WindowServerWindowInfo] = [:]
                if ids.contains(wid) {
                    result[wid] = WindowServerWindowInfo(
                        windowID: wid,
                        pid: 4001,
                        frame: widFrame,
                        layer: 0,
                        isOnscreen: true,
                        alpha: 1.0
                    )
                }
                if ids.contains(outgoingWID) {
                    result[outgoingWID] = WindowServerWindowInfo(
                        windowID: outgoingWID,
                        pid: 4002,
                        frame: outgoingFrame,
                        layer: 0,
                        isOnscreen: true,
                        alpha: 1.0
                    )
                }
                return result
            },
            maxLifetime: 1.5,
            fadeDuration: 0.05
        )

        let firstPresented = await controller.captureAndPresent(
            monitors: [monitor],
            primaryDisplayHeight: 1440
        )
        #expect(firstPresented == true)
        #expect(controller.isPresented == true)
        #expect(capturer.captureCalls.count == 1)
        // Captures strictly below Menu Bar (`safeArea.minY == 30`).
        #expect(capturer.captureCalls.first == CGRect(x: 0, y: 30, width: 2560, height: 1410))

        // Rapid back-to-back switch reuses existing curtain frame without re-capturing.
        let secondPresented = await controller.captureAndPresent(
            monitors: [monitor],
            primaryDisplayHeight: 1440
        )
        #expect(secondPresented == true)
        #expect(controller.isPresented == true)
        #expect(capturer.captureCalls.count == 1)

        // Release while incoming is edge-parked AND outgoing is still onscreen must keep curtain up.
        // Use hasInFlightReopen: true (maxWaitMs = 320ms) + maxLifetime = 1.5s so readiness dismissal
        // is proven via PollCounters rather than timeout/watchdog expiry.
        controller.releaseWhenReady(
            expectedVisibleWindowIDs: [wid],
            expectedHiddenOrParkedWindowIDs: [outgoingWID],
            hasInFlightReopen: true,
            usedEdgePark: true,
            monitorBounds: [monitor.frame]
        )
        for _ in 0..<100 {
            if countersBox.withLock({ $0.total }) >= 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(countersBox.withLock({ $0.total }) >= 2)
        #expect(controller.isPresented == true)

        // Unparking incoming alone still keeps curtain up while outgoing remains onscreen non-parked.
        frameBox.withLock { $0 = settledFrame }
        for _ in 0..<100 {
            if countersBox.withLock({ $0.settledIncomingOnly }) >= 3 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(countersBox.withLock({ $0.settledIncomingOnly }) >= 3)
        #expect(controller.isPresented == true)

        // Once outgoing moves to corner-parked, readiness breaks on the first ready lookup and dismisses (Reduce Motion = true).
        outgoingFrameBox.withLock { $0 = parkedFrame }
        for _ in 0..<100 {
            if !controller.isPresented { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isPresented == false)
        #expect(countersBox.withLock({ $0.bothReady }) == 1)

        // Rapid scope-widening ([D1] -> [D1, D2]) uses visibleFrame.minY (ignoring extra outer safeArea inset),
        // captures ONLY D2, and partial failure dismisses D1 so no display is ever left orphaned behind a curtain.
        let d1WithInset = makeMonitor(displayID: 101, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), extraTopSafeInset: 24)
        let d2 = makeMonitor(displayID: 202, frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080))
        let widenedCapturer = MockDisplaySnapshotCapturer(hasPermission: true)
        let widenedController = StageTransitionCurtainController(
            capturer: widenedCapturer,
            orderPanelsOnScreen: false,
            reduceMotionProvider: { true },
            windowInfosLookup: { _ in [:] },
            maxLifetime: 0.45,
            fadeDuration: 0.05
        )
        #expect(await widenedController.captureAndPresent(monitors: [d1WithInset], primaryDisplayHeight: 1440) == true)
        #expect(widenedCapturer.captureCalls == [CGRect(x: 0, y: 30, width: 2560, height: 1410)])
        #expect(await widenedController.captureAndPresent(monitors: [d1WithInset, d2], primaryDisplayHeight: 1440) == true)
        #expect(widenedCapturer.captureCalls.count == 2)
        #expect(widenedCapturer.captureCalls[1] == CGRect(x: 2560, y: 30, width: 1920, height: 1050))
        widenedController.dismissImmediately()

        let failD2Capturer = MockDisplaySnapshotCapturer(hasPermission: true)
        let failD2Controller = StageTransitionCurtainController(
            capturer: failD2Capturer,
            orderPanelsOnScreen: false,
            reduceMotionProvider: { true },
            windowInfosLookup: { _ in [:] },
            maxLifetime: 0.45,
            fadeDuration: 0.05
        )
        #expect(await failD2Controller.captureAndPresent(monitors: [d1WithInset], primaryDisplayHeight: 1440) == true)
        failD2Capturer.setFailOrigins([2560])
        #expect(await failD2Controller.captureAndPresent(monitors: [d1WithInset, d2], primaryDisplayHeight: 1440) == false)
        #expect(failD2Controller.isPresented == false)
    }

    // MARK: - Test 2: Permission denied fallback & maxLifetime safety watchdog

    @Test("StageTransitionCurtainController skips capture without permission and auto-dismisses on safety watchdog")
    @MainActor
    func curtainControllerFallsBackWhenPermissionDeniedAndEnforcesSafetyWatchdog() async {
        let capturer = MockDisplaySnapshotCapturer(hasPermission: false)
        let monitor = makeMonitor()
        let controller = StageTransitionCurtainController(
            capturer: capturer,
            orderPanelsOnScreen: false,
            reduceMotionProvider: { true },
            windowInfosLookup: { _ in [:] },
            maxLifetime: 0.08,
            fadeDuration: 0.05
        )

        let deniedResult = await controller.captureAndPresent(
            monitors: [monitor],
            primaryDisplayHeight: 1440
        )
        #expect(deniedResult == false)
        #expect(controller.isPresented == false)
        #expect(capturer.captureCalls.isEmpty)

        // With permission granted, a stuck curtain auto-dismisses via maxLifetime watchdog.
        capturer.setPermission(true)
        let okResult = await controller.captureAndPresent(
            monitors: [monitor],
            primaryDisplayHeight: 1440
        )
        #expect(okResult == true)
        #expect(controller.isPresented == true)
        for _ in 0..<60 {
            if !controller.isPresented { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isPresented == false)
    }

    // MARK: - Test 3: Edge-park mode skips app.hide(), falls back only on clamp reject, honors reveal overrides

    @Test("LiveWindowVisibilityController edge-park mode skips app.hide(), falls back on clamp reject, and restores preferred reveal override")
    @MainActor
    func visibilityControllerEdgeParkModeSkipsAppHideAndRestoresPreferredRevealFrame() {
        let axClient = FakeAXClient(trusted: true)
        let driver = SpyVisibilityDriver()
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)

        let pidNormal: pid_t = 5101
        let widNormal = WindowID(51011)
        let normalFrame = CGRect(x: 100, y: 100, width: 900, height: 600)
        let overrideFrame = CGRect(x: 904, y: 60, width: 1656, height: 1380)

        let pidClamp: pid_t = 5102
        let widClamp = WindowID(51021)
        let clampFrame = CGRect(x: 200, y: 150, width: 800, height: 600)

        axClient.setWindows([
            AXWindowSnapshot(windowID: widNormal, pid: pidNormal, title: "Normal", frame: normalFrame, isMain: true, isFocused: true)
        ], for: pidNormal)
        axClient.setWindows([
            AXWindowSnapshot(windowID: widClamp, pid: pidClamp, title: "Stubborn", frame: clampFrame, isMain: true, isFocused: false)
        ], for: pidClamp)
        axClient.setFrameOverride { requested, pid, _ in
            if pid == pidClamp {
                // Simulate macOS clamping stubborn window onscreen instead of letting it park.
                return clampFrame
            }
            return requested
        }

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { wid in
                if wid == widNormal { return pidNormal }
                if wid == widClamp { return pidClamp }
                return nil
            },
            frameLookup: { wid in
                if wid == widNormal { return (try? axClient.readWindowSnapshot(pid: pidNormal, windowID: widNormal))?.frame }
                if wid == widClamp { return (try? axClient.readWindowSnapshot(pid: pidClamp, windowID: widClamp))?.frame }
                return nil
            },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker
        )
        controller.setPreferEdgeParkOverAppHide(true)
        controller.setSynchronousRestoreMode(true)
        controller.registerWindows([widNormal: pidNormal, widClamp: pidClamp])

        #expect(controller.miniaturize(windowID: widNormal, fallbackOriginalFrame: PersistedRect(normalFrame)) == true)
        #expect(driver.hideCalls.isEmpty)
        #expect(controller.parkedOriginalFrame(for: widNormal) == PersistedRect(normalFrame))

        // Clamp-rejected window falls back cleanly to app.hide().
        _ = controller.miniaturize(windowID: widClamp, fallbackOriginalFrame: PersistedRect(clampFrame))
        #expect(driver.hideCalls.contains(pidClamp))

        // Batch restore prefers incomingRevealFrameOverridesByWindowID over old parked frame.
        controller.setIncomingRevealFrameOverrides([widNormal: PersistedRect(overrideFrame)])
        let results = controller.unminiaturizeBatchSynchronously([
            (windowID: widNormal, fallbackOriginalFrame: PersistedRect(normalFrame))
        ])
        #expect(results[widNormal] == true)
        let restoredFrame = try? axClient.readWindowSnapshot(pid: pidNormal, windowID: widNormal)?.frame
        #expect(restoredFrame == overrideFrame)
    }

    // MARK: - Test 4: StageManager skips compositor freeze while curtain is active and signals completion / abort

    @Test("StageManager skips CGSDisableUpdate when curtain is active and always signals curtain completion including throw")
    @MainActor
    func stageManagerSkipsCompositorFreezeWhenCurtainActiveAndAlwaysSignalsCurtainCompletion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("os-curtain-sm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 61001, pid: 6101, bundleIdentifier: "com.test.a", appName: "A", title: "A", displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 61002, pid: 6102, bundleIdentifier: "com.test.b", appName: "B", title: "B", displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        let faultStash = FaultInjectingWindowStash(underlying: harness.windowStash)
        let manager = StageManager(
            stageStore: harness.stageStore,
            windowStash: faultStash,
            spaceBridge: harness.spaceBridge,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            desktopExposure: harness.desktopExposure,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            policy: harness.policy,
            stashJournal: harness.stashJournal
        )
        try await manager.bootstrap()
        let s1 = manager.stages[0].id
        let s2 = try await manager.createStage(name: "S2", switchToNewStage: false).id
        try await manager.moveWindow(w2.windowID, toStageID: s2)

        var completions: [StageSwitchCurtainCompletionContext] = []
        manager.onWillPrepareSwitchTransition = { _, _ in true }
        manager.onDidCompleteSwitchTransition = { ctx in completions.append(ctx) }

        // Normal switch skips compositor freeze and signals expectedVisibleWindowIDs & expectedHiddenOrParkedWindowIDs.
        let freezeCountBeforeSwitch = harness.skyLight.snapshot().freezeHistory.count
        _ = try await manager.switchToStage(s2)
        #expect(harness.skyLight.snapshot().freezeHistory.count == freezeCountBeforeSwitch)
        #expect(completions.count == 1)
        #expect(completions[0].dismissImmediately == false)
        #expect(completions[0].expectedVisibleWindowIDs.contains(w2.windowID))
        #expect(completions[0].expectedHiddenOrParkedWindowIDs.contains(w1.windowID))

        // Failing stash signals dismissImmediately: true via defer so curtain can never stay stuck.
        completions.removeAll()
        faultStash.setStashError(WindowSpaceStashError.leaseAcquisitionFailed, oneShot: true)
        do {
            _ = try await manager.switchToStage(s1)
            Issue.record("Expected stash failure")
        } catch {
            // expected
        }
        #expect(completions.count == 1)
        #expect(completions[0].dismissImmediately == true)
    }

    // MARK: - Test 5: Mission Control takeover covers .native Stages under .edgePark only

    @Test("Mission Control takeover skips .native Stages under .appHide and covers active-only windows under .edgePark")
    @MainActor
    func missionControlTakeoverCoversNativeStagesUnderEdgeParkStrategy() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        let w1 = WindowID(71001)
        let w2 = WindowID(71002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7101, bundleIdentifier: "com.test.active", localizedName: "ActiveApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 7102, bundleIdentifier: "com.test.parked", localizedName: "ParkedApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 7101, title: "Active", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 7101)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 7102, title: "Parked", frame: CGRect(x: 200, y: 120, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: 7102)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let s1 = try #require(container.stageManager.activeStageID)
        let s2 = try await container.stageManager.createStage(name: "Other", mode: .native, switchToNewStage: false).id
        try await container.stageManager.moveWindow(w2, toStageID: s2)
        _ = try container.stageManager.setStageMode(id: s1, mode: .native)

        // Under .appHide, Mission Control auto-takeover remains suppressed on .native Stages.
        container.preferencesStore.stageWindowHideStrategy = .appHide
        container.presentTabStackOverview(openedByMissionControl: true)
        #expect(container.tabStackOverviewController.isShowing == false)

        // Under .edgePark, Mission Control auto-takeover covers .native Stages and excludes inactive-stage w2.
        container.preferencesStore.stageWindowHideStrategy = .edgePark
        container.presentTabStackOverview(openedByMissionControl: true)
        #expect(container.tabStackOverviewController.isShowing == true)
        let snap = try #require(container.tabStackOverviewController.viewModel.selectedSnapshot)
        let displayedIDs = Set(snap.floatingWindows.map(\.windowID))
        #expect(displayedIDs.contains(w1))
        #expect(!displayedIDs.contains(w2))
    }

    // MARK: - Test 6: Preferences persistence & backward-compatible defaults

    @Test("SettingsPreferencesStore persists hide strategy and transition curtain with backward-compatible defaults")
    @MainActor
    func preferencesStorePersistsHideStrategyAndTransitionCurtain() throws {
        let suiteName = "com.openstage.tests.curtain-prefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsPreferencesStore(userDefaults: defaults)
        #expect(store.stageWindowHideStrategy == .appHide)
        #expect(store.stageSwitchTransitionCurtainEnabled == true)

        store.stageWindowHideStrategy = .edgePark
        store.stageSwitchTransitionCurtainEnabled = false

        let reloaded = SettingsPreferencesStore(userDefaults: defaults)
        #expect(reloaded.stageWindowHideStrategy == .edgePark)
        #expect(reloaded.stageSwitchTransitionCurtainEnabled == false)

        reloaded.resetToDefaults()
        #expect(reloaded.stageWindowHideStrategy == .appHide)
        #expect(reloaded.stageSwitchTransitionCurtainEnabled == true)

        // Legacy payload missing new keys decodes to safe defaults (.appHide, true).
        let legacyJSON = Data("{\"stageOptionScrollEnabled\":true}".utf8)
        let decoded = try JSONDecoder().decode(SettingsPreferencesStore.ExtendedPreferencesPayload.self, from: legacyJSON)
        #expect(decoded.stageWindowHideStrategyRaw == StageWindowHideStrategy.appHide.rawValue)
        #expect(decoded.stageSwitchTransitionCurtainEnabled == true)
    }
}
