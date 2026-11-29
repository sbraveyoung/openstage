@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("M2Core StagesBarController")
struct StagesBarControllerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2StagesBarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Hot-edge dwell and auto-hide state machine runs deterministically without Task.sleep")
    @MainActor
    func hotEdgeDwellAndAutoHideStateMachine() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()

        let sleepController = DeterministicSleepController()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            configuration: StagesBarConfiguration(
                edge: .left,
                hotEdgeThickness: 8,
                autoShowDwellDuration: .milliseconds(180),
                autoHideDelay: .milliseconds(450)
            ),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.hide() }

        #expect(controller.visibilityState == .hidden)

        // Move into left hot-edge -> enters hoverDwelling.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 2, y: 400))
        #expect(controller.visibilityState == .hoverDwelling(displayID: 1))
        await sleepController.waitUntilSleepCount(1)
        #expect(sleepController.recordedDurations == [.milliseconds(180)])

        // Complete dwell -> becomes visible with LiquidGlassPanel.
        sleepController.resumeNext()
        await controller.waitForPendingTransition()
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))
        #expect(controller.activePanel != nil)

        // Moving inside panel keeps bar visible without scheduling hide.
        let panelCenter = CGPoint(
            x: controller.activePanel!.frame.midX,
            y: controller.activePanel!.frame.midY
        )
        controller.handleCursorMoved(toAppKitPoint: panelCenter)
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))
        #expect(sleepController.recordedDurations.count == 1)

        // Moving outside panel schedules auto-hide.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(controller.visibilityState == .hideScheduled(displayID: 1))
        await sleepController.waitUntilSleepCount(2)
        #expect(sleepController.recordedDurations.last == .milliseconds(450))

        // Moving back inside panel cancels auto-hide.
        controller.handleCursorMoved(toAppKitPoint: panelCenter)
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))

        // Move outside again and complete auto-hide delay -> hidden.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        await sleepController.waitUntilSleepCount(3)
        sleepController.resumeNext()
        await controller.waitForPendingTransition()
        #expect(controller.visibilityState == .hidden)
        #expect(controller.activePanel == nil)
    }

    @Test("Desktop exposure suppresses hot-edge auto-show and hides unpinned StagesBar")
    @MainActor
    func exposureSuppressesAutoShowAndHidesUnpinnedBar() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()

        let sleepController = DeterministicSleepController()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.hide() }

        controller.show(onDisplayID: monitor.displayID, pinned: false)
        #expect(controller.isVisible)

        harness.desktopExposure.setActiveState(.missionControl)
        await controller.waitForPendingTransition()
        #expect(!controller.isVisible)

        // Hot-edge ignored while exposure is active.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 2, y: 400))
        #expect(controller.visibilityState == .hidden)
        #expect(sleepController.recordedDurations.isEmpty)
    }

    @Test("Panel framing clamps within appKitVisibleFrame across all four screen edges")
    func panelFrameClampingAcrossEdges() {
        let visible = CGRect(x: 1440, y: 0, width: 1920, height: 1055)

        for edge in StagesBarEdge.allCases {
            let config = StagesBarConfiguration(edge: edge, panelWidth: 240, panelHeightRatio: 0.8, margin: 16)
            let frame = StagesBarController.panelFrame(for: visible, configuration: config)
            #expect(visible.contains(frame))
            #expect(frame.width > 0 && frame.height > 0)

            switch edge {
            case .left:
                #expect(frame.minX == visible.minX + 16)
            case .right:
                #expect(frame.maxX == visible.maxX - 16)
            case .bottom:
                #expect(frame.minY == visible.minY + 16)
            case .top:
                #expect(frame.maxY == visible.maxY - 16)
            }
        }

        let bottomConfig = StagesBarConfiguration(edge: .bottom, panelWidth: 240, panelHeightRatio: 0.8, margin: 16)
        let compactFrame = StagesBarController.panelFrame(for: visible, configuration: bottomConfig, cardCount: 1)
        #expect(visible.contains(compactFrame))
        #expect(compactFrame.width < 500)
        #expect(abs(compactFrame.midX - visible.midX) < 1.0)
    }

    @Test("StagesBarDragPayload roundtrips wire representation and drag-drop moves windows across Stages")
    @MainActor
    func dragPayloadAndControllerCRUDActions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sSource = StageID()
        let payload = StagesBarDragPayload(windowID: WindowID(77), sourceStageID: sSource)
        let decoded = try StagesBarDragPayload.fromWireString(payload.wireString)
        #expect(decoded == payload)
        #expect(throws: StagesBarDragPayloadError.invalidWireRepresentation) {
            _ = try StagesBarDragPayload.fromWireString("invalid-payload")
        }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1001, appName: "Terminal", displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1]
        )
        try await harness.manager.bootstrap()

        let stage1 = harness.manager.stages[0].id
        let thumbProvider = FakeStagesBarThumbnailProvider()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            thumbnailProvider: thumbProvider,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.hide() }

        let stage2 = await controller.createStage(name: "Work", mode: .bentoBox)
        #expect(stage2 != nil)
        #expect(controller.cards.count == 2)
        // stage2 became active; w1 is currently in inactive stage1.
        #expect(harness.manager.activeStageID == stage2?.id)

        // Begin drag keeps StagesBar open and prevents auto-hide.
        controller.show(onDisplayID: monitor.displayID, pinned: false)
        controller.beginWindowDrag(StagesBarDragPayload(windowID: w1.windowID, sourceStageID: stage1))
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(controller.visibilityState == .visible(displayID: monitor.displayID, pinned: false))

        let dropped = await controller.handleDrop(
            StagesBarDragPayload(windowID: w1.windowID, sourceStageID: stage1),
            ontoStage: stage2!.id
        )
        #expect(dropped)
        #expect(!controller.isDraggingWindow)
        #expect(harness.manager.stage(for: stage1)?.windows.isEmpty == true)
        #expect(harness.manager.stage(for: stage2!.id)?.windows == [w1.windowID])

        controller.renameStage(stage2!.id, to: "Focus")
        controller.setStageMode(stage2!.id, mode: .tabbedLayout)
        #expect(controller.cards.first(where: { $0.id == stage2!.id })?.name == "Focus")
        #expect(controller.cards.first(where: { $0.id == stage2!.id })?.mode == .tabbedLayout)

        await controller.refreshThumbnails()
        #expect(thumbProvider.requestedWindowIDs.contains(w1.windowID))
        #expect(controller.thumbnails[w1.windowID] != nil)

        await controller.deleteStage(stage1)
        #expect(controller.cards.count == 1)
    }

    @Test("Multi-display CGPoint hot-edge activates panel on the hovered monitor and toggle pins/hides")
    @MainActor
    func multiDisplayCGPointAndTogglePin() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            isMain: true
        )
        let secondary = M2StageTestFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            appKitFrame: CGRect(x: 1440, y: -180, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 1440, y: -180, width: 1920, height: 1056),
            isMain: false
        )
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [primary, secondary])
        try await harness.manager.bootstrap()

        let sleepController = DeterministicSleepController()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            configuration: StagesBarConfiguration(edge: .left, hotEdgeThickness: 8),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.hide() }

        // CGPoint near left edge of secondary display (x: 1442, y: 400 -> appKit y: 900 - 400 = 500).
        controller.handleCursorMoved(toCGPoint: CGPoint(x: 1442, y: 400))
        #expect(controller.visibilityState == .hoverDwelling(displayID: 2))
        await sleepController.waitUntilSleepCount(1)
        sleepController.resumeNext()
        await controller.waitForPendingTransition()

        #expect(controller.visibilityState == .visible(displayID: 2, pinned: false))
        #expect(controller.activeDisplayID == 2)

        // Toggle hides; toggling again pins on display 1.
        controller.toggle()
        #expect(controller.visibilityState == .hidden)
        controller.toggle(onDisplayID: 1)
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: true))
    }

    @Test("Dropping StagesBarController without hide() or teardown() breaks retain cycle and cleans up panel & observers (V3)")
    @MainActor
    func deinitWithoutHideCleansUpPanelAndObservers() async throws {
        final class WeakRefs {
            weak var controller: StagesBarController?
            weak var manager: StageManager?
            weak var panel: LiquidGlassPanel?
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exposure = TrackingDesktopExposureProvider()
        let refs = WeakRefs()

        @MainActor
        func createPresentAndDrop() async throws {
            let monitor = M2StageTestFixtures.makeMonitor(
                displayID: 1,
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
            )
            let paths = AppSupportPaths(rootURL: dir)
            let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let displaySpaces = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-1")]
                )
            ]
            let skyLight = FakeSkyLightBridge(capabilities: .full, managedDisplays: displaySpaces)
            skyLight.configure { $0.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID }
            let spaceBridge = WindowSpaceBridge(bridge: skyLight)
            let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
            let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
            let nativeSpace = FakeNativeSpaceCoordinator()
            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let tracker = FakeWindowTracker()
            let ax = FakeWindowFrameApplier()
            let manager = StageManager(
                stageStore: stageStore,
                windowStash: windowStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: nativeSpace,
                desktopExposure: exposure,
                topologyProvider: topology,
                windowTracker: tracker,
                windowAccessibility: ax,
                stashJournal: stashJournal
            )
            try await manager.bootstrap()

            let sleepController = DeterministicSleepController()
            let controller = StagesBarController(
                stageManager: manager,
                windowTracker: tracker,
                topologyProvider: topology,
                desktopExposure: exposure,
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                sleep: { try await sleepController.sleep($0) }
            )

            // Present panel + start hide task, then drop scope without calling hide() or teardown().
            controller.show(onDisplayID: monitor.displayID, pinned: false)
            controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
            await sleepController.waitUntilSleepCount(1)

            refs.controller = controller
            refs.manager = manager
            refs.panel = controller.activePanel
            #expect(refs.panel != nil)
            #expect(exposure.observerCount == 2)
        }

        try await createPresentAndDrop()
        for _ in 0..<5 {
            await Task.yield()
        }

        #expect(refs.controller == nil)
        #expect(refs.manager == nil)
        #expect(refs.panel == nil)
        #expect(exposure.observerCount == 0)
    }

    @Test("Cancelled drag recovery, stale token isolation, hide/exposure reset, and mouse-button recovery")
    @MainActor
    func cancelledDragRecoveryAndStaleTokenIsolation() async throws {
        @MainActor
        final class MouseState: Sendable {
            var isDown: Bool = true
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 2101, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1]
        )
        try await harness.manager.bootstrap()
        let stage1 = harness.manager.stages[0].id

        let sleepController = DeterministicSleepController()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.teardown() }

        let payload1 = StagesBarDragPayload(windowID: w1.windowID, sourceStageID: stage1)
        let payload2 = StagesBarDragPayload(windowID: WindowID(9999), sourceStageID: stage1)

        // 1. Token-matched drag prevents auto-hide while active, then resumes auto-hide when cancelled.
        controller.show(onDisplayID: monitor.displayID, pinned: false)
        let token1 = controller.beginWindowDrag(payload1)
        #expect(controller.isDraggingWindow)
        #expect(controller.activeDragID == token1)
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))

        controller.endWindowDrag(token: token1)
        #expect(!controller.isDraggingWindow)
        #expect(controller.draggingPayload == nil)
        #expect(controller.activeDragID == nil)

        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(controller.visibilityState == .hideScheduled(displayID: 1))
        await sleepController.waitUntilSleepCount(1)
        sleepController.resumeNext()
        await controller.waitForPendingTransition()
        #expect(controller.visibilityState == .hidden)

        // 2. Stale token from drag #1 does not clear drag #2.
        controller.show(onDisplayID: monitor.displayID, pinned: false)
        let t1 = controller.beginWindowDrag(payload1)
        let t2 = controller.beginWindowDrag(payload2)
        controller.endWindowDrag(token: t1)
        #expect(controller.isDraggingWindow)
        #expect(controller.activeDragID == t2)
        controller.endWindowDrag(token: t2)
        #expect(!controller.isDraggingWindow)
        #expect(controller.activeDragID == nil)

        // 3. hide() clears isDraggingWindow.
        _ = controller.beginWindowDrag(payload1)
        controller.hide()
        #expect(!controller.isDraggingWindow)
        #expect(controller.activeDragID == nil)

        // 4. Desktop exposure clears isDraggingWindow even when pinned.
        controller.show(onDisplayID: monitor.displayID, pinned: true)
        _ = controller.beginWindowDrag(payload1)
        harness.desktopExposure.setActiveState(.missionControl)
        await controller.waitForPendingTransition()
        #expect(!controller.isDraggingWindow)
        #expect(controller.isVisible)
        harness.desktopExposure.setActiveState(.none)

        // 5. Injected mouse-button state recovers stuck drag when button releases outside panel.
        let mouseState = MouseState()
        let sleep2 = DeterministicSleepController()
        let controller2 = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleep2.sleep($0) },
            isPrimaryMouseButtonDown: { mouseState.isDown }
        )
        defer { controller2.teardown() }

        controller2.show(onDisplayID: monitor.displayID, pinned: false)
        _ = controller2.beginWindowDrag(payload1)
        controller2.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(controller2.isDraggingWindow)
        #expect(controller2.visibilityState == .visible(displayID: 1, pinned: false))

        mouseState.isDown = false
        controller2.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 500))
        #expect(!controller2.isDraggingWindow)
        #expect(controller2.visibilityState == .hideScheduled(displayID: 1))
    }

    @Test("Closed window IDs are pruned from StagesBarController.thumbnails")
    @MainActor
    func thumbnailsPrunedWhenWindowsClose() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 2201, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2202, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1, w2]
        )
        try await harness.manager.bootstrap()

        let thumbProvider = FakeStagesBarThumbnailProvider()
        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            thumbnailProvider: thumbProvider,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        await controller.refreshThumbnails()
        #expect(controller.thumbnails[w1.windowID] != nil)
        #expect(controller.thumbnails[w2.windowID] != nil)

        harness.windowTracker.emit(.windowClosed(w2))
        await harness.manager.waitForPendingTrackerEvents()
        controller.rebuildCards()
        #expect(controller.thumbnails[w2.windowID] == nil)
        #expect(controller.thumbnails[w1.windowID] != nil)

        harness.windowTracker.emit(.windowClosed(w1))
        await harness.manager.waitForPendingTrackerEvents()
        controller.rebuildCards()
        await controller.refreshThumbnails()
        #expect(controller.thumbnails.isEmpty)
    }
}
