@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 2 Core Visibility & Stash Isolation E2E Tests (Features #3-#4)", .serialized)
@MainActor
struct Phase2CoreVisibilityAndStashE2ETests {

    private static func makeAXSnapshot(
        id: UInt32,
        pid: pid_t,
        title: String,
        frame: CGRect = CGRect(x: 100, y: 120, width: 800, height: 600),
        isFocused: Bool = false
    ) -> AXWindowSnapshot {
        AXWindowSnapshot(
            windowID: WindowID(id),
            pid: pid,
            title: title,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: frame,
            isFocused: isFocused
        )
    }

    // MARK: - Tier 1: Functional (P2-F03-01..03, P2-F04-01..02)

    @Test("T1-F03-01 (P2-F03-01): Intra-app cross-stage isolation minimizes siblings without app.hide() or stage leakage")
    func intraAppCrossStageIsolationViaLiveVisibilityController() async throws {
        let workspace = E2ETempWorkspace(prefix: "p2f0301")
        defer { workspace.cleanup() }

        let sharedPID: pid_t = 601
        let w1 = WindowID(60101)
        let w2 = WindowID(60102)
        let t1 = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: sharedPID, title: "StageA Doc", isFocused: true)
        let t2 = E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: sharedPID, title: "StageB Doc")

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            Self.makeAXSnapshot(id: w1.rawValue, pid: sharedPID, title: "StageA Doc", isFocused: true),
            Self.makeAXSnapshot(id: w2.rawValue, pid: sharedPID, title: "StageB Doc")
        ], for: sharedPID)
        let appVisibility = E2EFakeAppVisibilityDriver()
        let visController = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVisibility)

        let monitor = E2ELayoutFixtures.makeMonitor()
        let spaceBridge = WindowSpaceBridge(
            bridge: E2EFakeSkyLightBridge(
                capabilities: .unavailable,
                managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
            )
        )
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            miniaturizer: visController
        )
        let tracker = E2EFakeWindowTracker(windows: [t1, t2], focusedWindowID: w1)
        let applier = E2EGatedWindowFrameApplier()

        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stageA = try #require(stageManager.stages.first)
        let stageB = try await stageManager.createStage(name: "Stage B", switchToNewStage: false)
        try await stageManager.assignWindow(w1, toStageID: stageA.id)
        try await stageManager.assignWindow(w2, toStageID: stageB.id)

        // Switch A -> B: sharedPID owns w2 in incoming Stage B -> must NOT call app.hide(); must AX-minimize w1.
        _ = try await stageManager.switchToStage(stageB.id, reason: .userAction)
        #expect(appVisibility.hideCalls.isEmpty)
        let minimizedW1 = axClient.minimizeHistory.contains { $0.minimized == true && $0.pid == sharedPID && $0.windowID == w1 }
        #expect(minimizedW1)

        // Switch B -> A: sharedPID owns w1 in incoming Stage A -> w2 minimized via AX and w1 unminimized without leaking w2.
        _ = try await stageManager.switchToStage(stageA.id, reason: .userAction)
        #expect(appVisibility.hideCalls.isEmpty)
        let minimizedW2 = axClient.minimizeHistory.contains { $0.minimized == true && $0.pid == sharedPID && $0.windowID == w2 }
        let unminimizedW1 = axClient.minimizeHistory.contains { $0.minimized == false && $0.pid == sharedPID && $0.windowID == w1 }
        #expect(minimizedW2)
        #expect(unminimizedW1)

        // Also verify sibling isolation directly when app was hidden as a whole and unhidden for a single incoming window.
        let pidSole: pid_t = 602
        let wSoleA = WindowID(60201)
        let wSoleB = WindowID(60202)
        axClient.setWindows([
            Self.makeAXSnapshot(id: wSoleA.rawValue, pid: pidSole, title: "SoleA"),
            Self.makeAXSnapshot(id: wSoleB.rawValue, pid: pidSole, title: "SoleB")
        ], for: pidSole)
        visController.prepareTransition(incomingWindowIDs: [], windowPIDs: [wSoleA: pidSole, wSoleB: pidSole])
        #expect(visController.miniaturize(windowID: wSoleA) == true)
        #expect(visController.miniaturize(windowID: wSoleB) == true)
        #expect(appVisibility.hideCalls.contains(pidSole))

        visController.prepareTransition(incomingWindowIDs: [wSoleA], windowPIDs: [wSoleA: pidSole, wSoleB: pidSole])
        #expect(visController.unminiaturize(windowID: wSoleA) == true)
        #expect(appVisibility.unhideCalls.contains(pidSole))
        let minimizedSoleB = axClient.minimizeHistory.contains { $0.minimized == true && $0.pid == pidSole && $0.windowID == wSoleB }
        #expect(minimizedSoleB)
    }

    @Test("T1-F03-02 (P2-F03-02): Declined app.hide() falls back without RunLoop spin and empty-stage switch avoids focus theft")
    func declinedHideNoRunLoopSpinAndEmptyStageSwitch() async throws {
        let workspace = E2ETempWorkspace(prefix: "p2f0302")
        defer { workspace.cleanup() }

        let pid: pid_t = 610
        let w1 = WindowID(61001)
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([Self.makeAXSnapshot(id: w1.rawValue, pid: pid, title: "Declining App", isFocused: true)], for: pid)
        let appVisibility = E2EFakeAppVisibilityDriver()
        appVisibility.setDeclineHide(true, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVisibility)

        visController.prepareTransition(incomingWindowIDs: [], windowPIDs: [w1: pid])
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            let ok = visController.miniaturize(windowID: w1)
            #expect(ok == true)
        }
        // Regression guard: eliminated 20ms RunLoop.run spin when app.hide() returns false.
        #expect(elapsed < .milliseconds(15))
        #expect(appVisibility.hideCalls == [pid])
        let declinedMinimizedW1 = axClient.minimizeHistory.contains { $0.minimized == true && $0.pid == pid && $0.windowID == w1 }
        #expect(declinedMinimizedW1)

        // Empty-stage switch must yield zero focusWindow / raiseWindow calls (no focus theft onto OpenStage).
        let monitor = E2ELayoutFixtures.makeMonitor()
        let tracker = E2EFakeWindowTracker(
            windows: [E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: pid, title: "Declining App", isFocused: true)],
            focusedWindowID: w1
        )
        let applier = E2EGatedWindowFrameApplier()
        let spaceBridge = WindowSpaceBridge(
            bridge: E2EFakeSkyLightBridge(
                capabilities: .unavailable,
                managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
            )
        )
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, miniaturizer: visController),
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stageA = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(w1, toStageID: stageA.id)
        let emptyStage = try await stageManager.createStage(name: "Empty Stage", switchToNewStage: false)

        applier.clear()
        let result = try await stageManager.switchToStage(emptyStage.id, reason: .userAction)
        if case let .switched(summary) = result {
            #expect(summary.focusedWindowID == nil)
        } else {
            Issue.record("Expected .switched result, got \(result)")
        }
        #expect(applier.raisedWindows.isEmpty)
        #expect(applier.focusedWindows.isEmpty)
    }

    @Test("T1-F03-03 (P2-F03-03): WindowAccessibility raiseWindow & focusWindow execute via AppAXThread and preserve Z-order")
    func windowAccessibilityFocusAndRaiseOrder() async throws {
        let workspace = E2ETempWorkspace(prefix: "p2f0303")
        defer { workspace.cleanup() }

        let pid1: pid_t = 621
        let pid2: pid_t = 622
        let wBack = WindowID(62101)
        let wFront = WindowID(62201)

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([Self.makeAXSnapshot(id: wBack.rawValue, pid: pid1, title: "Back")], for: pid1)
        axClient.setWindows([Self.makeAXSnapshot(id: wFront.rawValue, pid: pid2, title: "Front", isFocused: true)], for: pid2)

        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }
        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: scheduler)
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: scheduler,
            enhancedUICoordinator: coordinator,
            pidLookup: { wid in
                wid == wBack ? pid1 : (wid == wFront ? pid2 : nil)
            }
        )

        let tBack = E2ELayoutFixtures.makeTrackedWindow(id: wBack.rawValue, pid: pid1, title: "Back")
        let tFront = E2ELayoutFixtures.makeTrackedWindow(id: wFront.rawValue, pid: pid2, title: "Front", isFocused: true)
        let monitor = E2ELayoutFixtures.makeMonitor()
        let spaceBridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])))
        let stashJournal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal),
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(windows: [tBack, tFront], focusedWindowID: wFront),
            windowAccessibility: accessibility,
            stashJournal: stashJournal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stage1 = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(wBack, toStageID: stage1.id)
        try await stageManager.assignWindow(wFront, toStageID: stage1.id)
        let stage2 = try await stageManager.createStage(name: "Stage 2", switchToNewStage: true)
        #expect(stageManager.activeStageID == stage2.id)

        _ = try await stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(axClient.raisedWindows.contains(wBack))
        #expect(axClient.raisedWindows.contains(wFront))
        #expect(axClient.focusedWindows.last == wFront)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T1-F04-01 (P2-F04-01): pruneDeadStageWindows preserves alpha-0 stashed windows & WindowStashJournal until restore")
    func pruneDeadStageWindowsPreservesAlphaStashedWindows() async throws {
        let workspace = E2ETempWorkspace(prefix: "p2f0401")
        defer { workspace.cleanup() }

        let wStashed = WindowID(6401)
        let wActive = WindowID(6402)
        let wGhostZeroAlpha = WindowID(6403)
        let monitor = E2ELayoutFixtures.makeMonitor()
        let tStashed = E2ELayoutFixtures.makeTrackedWindow(id: wStashed.rawValue, pid: 641, title: "Stashed Alpha0")
        let tActive = E2ELayoutFixtures.makeTrackedWindow(id: wActive.rawValue, pid: 642, title: "Active Visible", isFocused: true)

        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: .alphaOnly,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(paths: workspace.paths, durableFile: workspace.durableFile, fileLock: E2EInMemoryFileLock())
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
        let stageManager = StageManager(
            stageStore: StageStore(paths: workspace.paths, durableFile: workspace.durableFile),
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: E2EFakeWindowTracker(windows: [tStashed, tActive], focusedWindowID: wActive),
            windowAccessibility: E2EGatedWindowFrameApplier(),
            stashJournal: stashJournal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let stage1 = try #require(stageManager.stages.first)
        try await stageManager.assignWindow(wStashed, toStageID: stage1.id)
        let stage2 = try await stageManager.createStage(name: "Stage 2", switchToNewStage: true)
        try await stageManager.assignWindow(wActive, toStageID: stage2.id)

        // Stage 1's window is stashed at alpha 0.0 and recorded in WindowStashJournal.
        #expect(fakeBridge.snapshot().windowAlphas[wStashed] == 0.0)
        let pendingBeforePrune = Set((try stashJournal.pendingRescueEntries()).map(\.windowID))
        #expect(pendingBeforePrune.contains(wStashed))

        let windowInfoList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wStashed.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.0),
                kCGWindowBounds as String: CGRect(x: 1918, y: 1078, width: 800, height: 600).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: wActive.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 100, y: 100, width: 800, height: 600).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: wGhostZeroAlpha.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.0),
                kCGWindowBounds as String: CGRect(x: 100, y: 100, width: 800, height: 600).dictionaryRepresentation as NSDictionary
            ]
        ]

        let liveIDs = AppContainer.liveWindowIDs(from: windowInfoList, stashedWindowIDs: pendingBeforePrune)
        #expect(liveIDs.contains(wStashed))
        #expect(liveIDs.contains(wActive))
        #expect(!liveIDs.contains(wGhostZeroAlpha))

        let prunedCount = try stageManager.pruneWindows(notIn: liveIDs)
        #expect(prunedCount == 0)
        #expect(stageManager.stage(for: stage1.id)?.windows.contains(wStashed) == true)
        #expect((try stashJournal.pendingRescueEntries()).contains { $0.windowID == wStashed })

        // Restoring Stage 1 clears the stash entry and restores alpha 1.0.
        _ = try await stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(fakeBridge.snapshot().windowAlphas[wStashed] == 1.0)
        #expect((try stashJournal.pendingRescueEntries()).contains { $0.windowID == wStashed } == false)
    }

    @Test("T1-F04-02 (P2-F04-02): AppContainer wires frameParker when orderPanelsOnScreen is true and alphaOffscreenHide restores exact pre-stash frame")
    func appContainerWiresFrameParkerAndAlphaOffscreenHideRoundTrip() async throws {
        // 1. Verify AppContainer wires LiveWindowFrameParker when orderPanelsOnScreen is true.
        let harness = E2EM8AppHarness(prefix: "p2f0402", orderPanelsOnScreen: true)
        defer { harness.cleanup() }
        #expect(harness.container.windowSpaceStash.frameParker != nil)
        #expect(harness.container.windowSpaceStash.frameParker is LiveWindowFrameParker)
        #expect(harness.container.windowSpaceStash.miniaturizer != nil)

        // 2. Verify full .alphaOffscreenHide park & restore cycle via LiveWindowFrameParker + E2EFakeAXClient.
        let pid: pid_t = 645
        let wid = WindowID(64501)
        let originalFrame = CGRect(x: 160, y: 180, width: 820, height: 540)
        let displayBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([Self.makeAXSnapshot(id: wid.rawValue, pid: pid, title: "Parkable", frame: originalFrame)], for: pid)
        let frameParker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in nil },
            displaysProvider: { [displayBounds] }
        )

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .alphaOnly, managedDisplays: [])
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(
            paths: harness.paths,
            durableFile: harness.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let stash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            frameParker: frameParker
        )

        let stashRequest = StashWindowRequest(
            windowID: wid,
            pid: pid,
            bundleIdentifier: "com.openstage.e2e.parker",
            stageID: StageID(),
            displayUUID: "DISPLAY-PRIMARY-UUID"
        )
        let stashResult = try stash.stashWindows([stashRequest])
        #expect(stashResult.methodUsed == .alphaOffscreenHide)
        #expect(fakeBridge.snapshot().windowAlphas[wid] == 0.0)
        let parkedFrame = try #require(axClient.setFrameHistory.last?.frame)
        #expect(parkedFrame.origin == CGPoint(x: displayBounds.maxX - 2, y: displayBounds.maxY - 2))
        #expect(parkedFrame.size == originalFrame.size)

        let restoreResult = try stash.restoreWindows([wid])
        #expect(restoreResult.restoredWindowIDs == [wid])
        #expect(fakeBridge.snapshot().windowAlphas[wid] == 1.0)
        #expect(axClient.setFrameHistory.last?.frame == originalFrame)
    }

    // MARK: - Tier 2: Boundary & Negative Paths

    @Test("T2-F03-01: LiveWindowVisibilityController handles untrusted AX and failing setMinimized; LiveAXClient rejects invalid target")
    func visibilityControllerAndLiveAXClientErrorBoundaries() throws {
        let pid: pid_t = 691
        let wid = WindowID(69101)
        let axClient = E2EFakeAXClient(trusted: false)
        let appVisibility = E2EFakeAppVisibilityDriver()
        appVisibility.setDeclineHide(true, for: pid)
        let visController = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVisibility)

        // When sharesAppWithIncomingStage == true and AX is untrusted, miniaturize must return false cleanly.
        visController.prepareTransition(incomingWindowIDs: [WindowID(69102)], windowPIDs: [wid: pid, WindowID(69102): pid])
        #expect(visController.miniaturize(windowID: wid) == false)

        // When trusted but setMinimized throws, sharesAppWithIncomingStage == true returns false cleanly.
        axClient.setTrusted(true)
        axClient.setFailingMinimize(true, for: wid)
        #expect(visController.miniaturize(windowID: wid) == false)

        // LiveAXClient rejects non-existent PID/window cleanly with typed AXClientError.
        let liveClient = LiveAXClient()
        #expect(throws: AXClientError.self) {
            try liveClient.raiseWindow(pid: 999_999, windowID: WindowID(999_999))
        }
        #expect(throws: AXClientError.self) {
            try liveClient.focusWindow(pid: 999_999, windowID: WindowID(999_999))
        }
    }

    @Test("T2-F04-01: AppContainer.liveWindowIDs filters non-layer-0, zero-ID, tiny, and non-stashed alpha-0 ghosts")
    func liveWindowIDsBoundaryFilteringAndPrune() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0401")
        defer { workspace.cleanup() }

        let stashedID = WindowID(7101)
        let tinyStashedID = WindowID(7102)
        let ghostAlphaID = WindowID(7103)
        let tinyNonStashedID = WindowID(7104)
        let overlayLayerID = WindowID(7105)
        let validVisibleID = WindowID(7106)

        let infoList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: UInt32(0)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0)
            ],
            [
                kCGWindowNumber as String: NSNumber(value: stashedID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: tinyStashedID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 20, height: 20).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: ghostAlphaID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.01),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: tinyNonStashedID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 79, height: 59).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: overlayLayerID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 25),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 500, height: 400).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: validVisibleID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 80, height: 60).dictionaryRepresentation as NSDictionary
            ]
        ]

        let live = AppContainer.liveWindowIDs(from: infoList, stashedWindowIDs: [stashedID, tinyStashedID])
        #expect(live == Set([stashedID, tinyStashedID, validVisibleID]))
    }

    @Test("T2-F04-02: Headless AppContainer omits frameParker and LiveWindowFrameParker handles missing displays or untrusted AX")
    func headlessFrameParkerNilAndParkBoundaryFailures() {
        let headless = E2EM8AppHarness(prefix: "t2f0402", orderPanelsOnScreen: false)
        defer { headless.cleanup() }
        #expect(headless.container.windowSpaceStash.frameParker == nil)

        let wid = WindowID(7201)
        let axClient = E2EFakeAXClient(trusted: false)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { _ in 720 },
            frameLookup: { _ in nil },
            displaysProvider: { [] }
        )
        #expect(parker.readFrame(of: wid) == nil)
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: PersistedRect(x: 0, y: 0, width: 400, height: 300)) == false)

        axClient.setTrusted(true)
        // Empty displays list -> cannot select park display -> returns false cleanly.
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: PersistedRect(x: 0, y: 0, width: 400, height: 300)) == false)
    }
}
