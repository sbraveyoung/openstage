@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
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

    @Test("StagesBarStageReorderLogic prevents ping-pong oscillation across variable card sizes and handles non-adjacent jumps")
    func stageReorderLogicPreventsOscillationAcrossVariableCardHeights() {
        let s1 = StageID()
        let s2 = StageID()
        let s3 = StageID()
        let pairs: [(source: CGFloat, target: CGFloat, spacing: CGFloat)] = [
            (60, 300, 10),
            (300, 60, 10),
            (120, 120, 10),
            (20, 400, 10),
            (80, 260, 10),
            (248, 248, 10)
        ]

        for pair in pairs {
            let threshold = StagesBarStageReorderLogic.swapThreshold(
                sourceExtent: pair.source,
                targetExtent: pair.target,
                spacing: pair.spacing
            )
            // Forward drag: [s1(0..source), s2(source+spacing .. source+spacing+target)]
            let preTrigger = StagesBarStageReorderLogic.evaluateHover(
                currentOrder: [s1, s2],
                draggedID: s1,
                targetID: s2,
                axisPosition: max(0, threshold - 2),
                targetExtent: pair.target,
                sourceExtent: pair.source,
                spacing: pair.spacing
            )
            #expect(preTrigger.updatedOrder == nil)
            #expect(preTrigger.edgeHint == .leading)

            let triggerLocalY = threshold + 0.5
            let forward = StagesBarStageReorderLogic.evaluateHover(
                currentOrder: [s1, s2],
                draggedID: s1,
                targetID: s2,
                axisPosition: triggerLocalY,
                targetExtent: pair.target,
                sourceExtent: pair.source,
                spacing: pair.spacing
            )
            #expect(forward.updatedOrder == [s2, s1])
            #expect(forward.edgeHint == nil)

            // Same physical pointer coordinate after swap: s2 moved backward by (source + spacing)
            let postSwapLocalInS2 = triggerLocalY + pair.source + pair.spacing
            if postSwapLocalInS2 <= pair.target {
                let recheck = StagesBarStageReorderLogic.evaluateHover(
                    currentOrder: [s2, s1],
                    draggedID: s1,
                    targetID: s2,
                    axisPosition: postSwapLocalInS2,
                    targetExtent: pair.target,
                    sourceExtent: pair.source,
                    spacing: pair.spacing
                )
                #expect(recheck.updatedOrder == nil, "Oscillated forward->back for \(pair)")
            }

            // Backward drag: [s2(0..target), s1(target+spacing .. target+spacing+source)]
            let backTriggerLocalY = pair.target - threshold - 0.5
            let backward = StagesBarStageReorderLogic.evaluateHover(
                currentOrder: [s2, s1],
                draggedID: s1,
                targetID: s2,
                axisPosition: backTriggerLocalY,
                targetExtent: pair.target,
                sourceExtent: pair.source,
                spacing: pair.spacing
            )
            #expect(backward.updatedOrder == [s1, s2])
            #expect(backward.edgeHint == nil)

            let postBackLocalInS2 = backTriggerLocalY - (pair.source + pair.spacing)
            if postBackLocalInS2 >= 0 {
                let recheckBack = StagesBarStageReorderLogic.evaluateHover(
                    currentOrder: [s1, s2],
                    draggedID: s1,
                    targetID: s2,
                    axisPosition: postBackLocalInS2,
                    targetExtent: pair.target,
                    sourceExtent: pair.source,
                    spacing: pair.spacing
                )
                #expect(recheckBack.updatedOrder == nil, "Oscillated back->forward for \(pair)")
            }
        }

        // Non-adjacent fast jump: dragging s1 into upper zone of s3 inserts before s3 ([s2, s1, s3]).
        let jumpBefore = StagesBarStageReorderLogic.evaluateHover(
            currentOrder: [s1, s2, s3],
            draggedID: s1,
            targetID: s3,
            axisPosition: 10,
            targetExtent: 120,
            sourceExtent: 120,
            spacing: 10
        )
        #expect(jumpBefore.updatedOrder == [s2, s1, s3])

        // Non-adjacent fast jump past threshold of s3 moves to end ([s2, s3, s1]).
        let jumpAfter = StagesBarStageReorderLogic.evaluateHover(
            currentOrder: [s1, s2, s3],
            draggedID: s1,
            targetID: s3,
            axisPosition: 80,
            targetExtent: 120,
            sourceExtent: 120,
            spacing: 10
        )
        #expect(jumpAfter.updatedOrder == [s2, s3, s1])

        // Symmetric backward non-adjacent jump: dragging s3 into lower zone of s1 inserts after s1 ([s1, s3, s2]).
        let backJumpAfter = StagesBarStageReorderLogic.evaluateHover(
            currentOrder: [s1, s2, s3],
            draggedID: s3,
            targetID: s1,
            axisPosition: 110,
            targetExtent: 120,
            sourceExtent: 120,
            spacing: 10
        )
        #expect(backJumpAfter.updatedOrder == [s1, s3, s2])

        // moveToEnd moves non-last stage and returns nil when already trailing.
        #expect(StagesBarStageReorderLogic.moveToEnd(currentOrder: [s1, s2, s3], draggedID: s1) == [s2, s3, s1])
        #expect(StagesBarStageReorderLogic.moveToEnd(currentOrder: [s1, s2, s3], draggedID: s3) == nil)

        // orderedCards preserves preview order across concurrent stage additions/deletions.
        let s4 = StageID()
        let cards = [s1, s3, s4].enumerated().map { idx, id in
            StageCardViewModel(id: id, name: "S\(idx)", mode: .native, orderIndex: idx, isActive: idx == 0, isPinned: false, windows: [])
        }
        let projected = StagesBarStageReorderLogic.orderedCards(cards, previewOrder: [s3, s2, s1])
        #expect(projected.map(\.id) == [s3, s1, s4])
    }

    @Test("Live stage drag preview survives rebuildCards, commits on placeholder/gap drop, and reverts cleanly on cancel")
    @MainActor
    func liveStageDragPreviewSurvivesRebuildCommitsOnPlaceholderAndRevertsOnCancel() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()
        let s1 = harness.manager.stages[0].id
        let s2 = try await harness.manager.createStage(name: "Work", mode: .bentoBox, switchToNewStage: false).id
        let s3 = try await harness.manager.createStage(name: "Docs", mode: .tabbedLayout, switchToNewStage: false).id

        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        #expect(ObsidianTheme.reorderAnimation(reduceMotion: true) == nil)
        #expect(ObsidianTheme.reorderAnimation(reduceMotion: false) != nil)

        // 1. Live preview hover, rebuild survival, and cancel reversion.
        let token1 = controller.viewModel.beginStageDrag(stageID: s1)
        #expect(controller.viewModel.isDraggingStage == true)
        #expect(controller.viewModel.draggingStageID == s1)
        #expect(controller.viewModel.displayedCards.map(\.id) == [s1, s2, s3])

        let shiftedBeforeThreshold = controller.viewModel.updateStageReorderHover(
            targetStageID: s2,
            axisPosition: 8,
            targetExtent: 120,
            sourceExtent: 120
        )
        #expect(shiftedBeforeThreshold == false)
        #expect(controller.viewModel.reorderEdgeHint == StagesBarReorderEdgeHint(stageID: s2, edge: .leading))
        #expect(controller.viewModel.displayedCards.map(\.id) == [s1, s2, s3])

        let shiftedPastThreshold = controller.viewModel.updateStageReorderHover(
            targetStageID: s2,
            axisPosition: 48,
            targetExtent: 120,
            sourceExtent: 120
        )
        #expect(shiftedPastThreshold == true)
        #expect(controller.viewModel.reorderEdgeHint == nil)
        #expect(controller.viewModel.displayedCards.map(\.id) == [s2, s1, s3])
        // Persistence stays untouched until drop commits.
        #expect(harness.manager.stages.map(\.id) == [s1, s2, s3])

        // Concurrent rebuildCards must keep the live preview order intact.
        controller.rebuildCards()
        #expect(controller.viewModel.displayedCards.map(\.id) == [s2, s1, s3])

        // Cancelling reverts cleanly back to canonical order.
        controller.viewModel.endStageDrag(token: token1)
        #expect(controller.viewModel.isDraggingStage == false)
        #expect(controller.viewModel.draggingStageID == nil)
        #expect(controller.viewModel.previewStageOrder == nil)
        #expect(controller.viewModel.reorderEdgeHint == nil)
        #expect(controller.viewModel.displayedCards.map(\.id) == [s1, s2, s3])
        #expect(harness.manager.stages.map(\.id) == [s1, s2, s3])

        // 2. Dropping directly onto the dragged card's own placeholder slot commits the preview order.
        _ = controller.viewModel.beginStageDrag(stageID: s1)
        _ = controller.viewModel.updateStageReorderHover(
            targetStageID: s2,
            axisPosition: 48,
            targetExtent: 120,
            sourceExtent: 120
        )
        let committedPlaceholder = controller.viewModel.commitStageReorderPreview(
            draggedStageID: s1,
            fallbackTargetID: s1
        )
        #expect(committedPlaceholder == true)
        #expect(harness.manager.stages.map(\.id) == [s2, s1, s3])
        #expect(controller.cards.map(\.id) == [s2, s1, s3])
        #expect(controller.viewModel.displayedCards.map(\.id) == [s2, s1, s3])
        #expect(controller.viewModel.isDraggingStage == false)
        #expect(controller.viewModel.draggingStageID == nil)

        // 3. Hovering + New Stage moves dragged stage to end and dropping in a gap (nil target) commits it.
        _ = controller.viewModel.beginStageDrag(stageID: s2)
        #expect(controller.viewModel.previewMoveDraggedStageToEnd() == true)
        #expect(controller.viewModel.displayedCards.map(\.id) == [s1, s3, s2])
        #expect(controller.viewModel.commitStageReorderPreview(fallbackTargetID: nil) == true)
        #expect(harness.manager.stages.map(\.id) == [s1, s3, s2])

        // 4. WYSIWYG: releasing before crossing threshold keeps original order without surprise jump.
        _ = controller.viewModel.beginStageDrag(stageID: s1)
        _ = controller.viewModel.updateStageReorderHover(
            targetStageID: s3,
            axisPosition: 8,
            targetExtent: 120,
            sourceExtent: 120
        )
        #expect(controller.viewModel.commitStageReorderPreview(draggedStageID: s1, fallbackTargetID: s3) == false)
        #expect(harness.manager.stages.map(\.id) == [s1, s3, s2])

        // 5. Fallback direct drop with zero prior hover evaluations still reorders cleanly.
        _ = controller.viewModel.beginStageDrag(stageID: s2)
        #expect(controller.viewModel.commitStageReorderPreview(draggedStageID: s2, fallbackTargetID: s1) == true)
        #expect(harness.manager.stages.map(\.id) == [s2, s1, s3])
    }

    @Test("Option B pure App Icon grid never auto-fetches window thumbnails and renders cleanly vertically and horizontally")
    @MainActor
    func optionBIconGridNeverAutoFetchesThumbnails() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let appSpecs: [(UInt32, pid_t, String, String)] = [
            (501, 501, "com.apple.Finder", "Finder"),
            (502, 502, "com.apple.Safari", "Safari"),
            (503, 503, "com.apple.Terminal", "Terminal"),
            (504, 504, "com.apple.Notes", "Notes"),
            (505, 505, "com.apple.Mail", "Mail"),
            (506, 506, "com.apple.Calendar", "Calendar")
        ]
        let windows = appSpecs.map { id, pid, bundle, name in
            M2StageTestFixtures.makeTrackedWindow(
                id: id,
                pid: pid,
                bundleIdentifier: bundle,
                appName: name,
                title: name,
                displayStableKey: monitor.stableKey,
                displayID: monitor.displayID
            )
        }
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: windows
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

        controller.show(pinned: true)
        controller.setPreviewStyle(.thumbnails)
        controller.setPreviewStyle(.collage)
        controller.setPreviewStyle(.list)
        try await Task.sleep(for: .milliseconds(60))

        #expect(thumbProvider.requestedWindowIDs.isEmpty)
        #expect(controller.thumbnails.isEmpty)
        let card = try #require(controller.cards.first)
        #expect(card.appGroups.count == 6)
        let partition = StagesBarPreviewStyle.collagePartition(groups: card.appGroups)
        #expect(partition.visible.count == 3)
        #expect(partition.overflow.count == 3)

        // Render pure icon grid cleanly in vertical and horizontal orientations.
        let verticalHost = NSHostingView(
            rootView: StagesBarView(viewModel: controller.viewModel)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        verticalHost.frame = NSRect(x: 0, y: 0, width: 228, height: 600)
        verticalHost.layoutSubtreeIfNeeded()

        let horizontalController = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            thumbnailProvider: thumbProvider,
            configuration: StagesBarConfiguration(edge: .bottom),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { horizontalController.teardown() }
        horizontalController.show(pinned: true)
        let horizontalHost = NSHostingView(
            rootView: StagesBarView(viewModel: horizontalController.viewModel)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        horizontalHost.frame = NSRect(x: 0, y: 0, width: 640, height: 212)
        horizontalHost.layoutSubtreeIfNeeded()
        #expect(thumbProvider.requestedWindowIDs.isEmpty)
    }
}
