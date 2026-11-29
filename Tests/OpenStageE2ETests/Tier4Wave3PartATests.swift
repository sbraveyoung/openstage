import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 4 Real-World Application Scenarios (Wave 3 Part A: T4-SC-03, T4-SC-04, T4-SC-05)")
struct Tier4Wave3PartATests {

    // MARK: - T4-SC-03: High-Tempo Input Flow (SnapWheel, 16-Zone Drag, Switcher & Mission Control Gating)

    @Test("T4-SC-03: High-Tempo Input Flow exercises SnapWheel outer-ring .leftTwoThirds, TitleBarDrag + TipTap suppression, DesktopExposureMonitor RL4 gating, and Switcher fuzzy search/layout/grouping/quick-close")
    @MainActor
    func highTempoInputFlowWithSnapWheelDragExposureGatingAndSwitcher() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4sc03")
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let wheelUptimeBox = SC03LockedBox<TimeInterval>(100.0)
        let cursorPointBox = SC03LockedBox<CGPoint>(CGPoint(x: 960, y: 540))
        let modifiersBox = SC03LockedBox<ShortcutModifiers>([])

        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-SC03-UUID",
            hardwareSerial: "SN-SC03",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let w1Frame = CGRect(x: 60, y: 80, width: 900, height: 640)
        let w2Frame = CGRect(x: 220, y: 120, width: 780, height: 560)
        let w3Frame = CGRect(x: 100, y: 100, width: 960, height: 600)
        let w4Frame = CGRect(x: 300, y: 140, width: 640, height: 480)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 3001,
            pid: 8301,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Architecture Spec",
            frame: w1Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 3002,
            pid: 8302,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Scratch Notes",
            frame: w2Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 3003,
            pid: 8303,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "zsh — swift test",
            frame: w3Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: 3004,
            pid: 8304,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Midterm Stale Backlog",
            frame: w4Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )

        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        fakeBridge.configure { state in
            for wid in [w1.windowID, w2.windowID, w3.windowID, w4.windowID] {
                state.windowSpaces[wid] = [1]
                state.windowAlphas[wid] = 1.0
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9503,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { clock.now })
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver(),
            now: { clock.now }
        )

        // Real DesktopExposureMonitor (RL4 gatekeeper) shared across StageManager, Drag, Hotkeys, Trackpad, SnapWheel, Switcher.
        let exposureSampler = E2EFakeDesktopExposureSampler(initialState: .none)
        let exposureMonitor = DesktopExposureMonitor(
            sampler: exposureSampler,
            spaceTransitionSettleDuration: 0.45,
            now: { clock.now }
        )
        let exposureTransitions = SC03LockedBox<[Bool]>([])
        let exposureObserverToken = exposureMonitor.addObserver { isActive in
            exposureTransitions.withValue { $0.append(isActive) }
        }
        defer { exposureMonitor.removeObserver(exposureObserverToken) }

        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        let windowTracker = E2EFakeWindowTracker(
            windows: [w1, w2, w3, w4],
            focusedWindowID: w1.windowID
        )
        let applier = E2EGatedWindowFrameApplier()
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: exposureMonitor,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        defer { stageManager.shutdownCleanly() }

        try await stageManager.bootstrap()
        let focusStage = try #require(stageManager.stages.first)
        try stageManager.renameStage(id: focusStage.id, name: "Focus")
        let opsStage = try await stageManager.createStage(
            name: "Ops",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(w1.windowID, toStageID: focusStage.id, atZIndex: 0)
        try await stageManager.assignWindow(w2.windowID, toStageID: focusStage.id, atZIndex: 1)
        try await stageManager.assignWindow(w3.windowID, toStageID: opsStage.id, atZIndex: 0)
        try await stageManager.assignWindow(w4.windowID, toStageID: opsStage.id, atZIndex: 1)

        // Wire SnapEngine, SnapOverlayController, SnapWheelController, and SwitcherController (headless safe flags).
        let snapEngine = SnapEngine()
        let snapOverlay = SnapOverlayController(
            snapEngine: snapEngine,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { snapOverlay.dismiss() }

        let presetStore = TabbedLayoutPresetStore(
            fileURL: workspace.paths.tabbedPresetsURL,
            durableFile: workspace.durableFile,
            now: { clock.now }
        )
        let snapWheelConfigStore = SnapWheelConfigStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            initialConfiguration: .defaultPreset,
            now: { clock.now }
        )
        let hapticPerformer = E2EFakeHapticFeedbackPerformer()
        let hapticTicker = SnapWheelHapticTicker(
            performer: hapticPerformer,
            enableHaptics: true,
            debounceInterval: 0.025,
            now: { wheelUptimeBox.value }
        )
        let actionRecorder = E2ERecordingActionDispatcher()
        let snapWheelActionExecutor = LiveSnapWheelActionExecutor(
            snapEngine: snapEngine,
            windowAccessibility: applier,
            actionDispatcher: actionRecorder,
            presetStore: presetStore
        )
        let snapWheelController = SnapWheelController(
            configStore: snapWheelConfigStore,
            snapEngine: snapEngine,
            snapOverlayController: snapOverlay,
            topologyProvider: topologyProvider,
            desktopExposure: exposureMonitor,
            hapticTicker: hapticTicker,
            actionExecutor: snapWheelActionExecutor,
            windowTracker: windowTracker,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { wheelUptimeBox.value },
            cursorLocationProvider: { cursorPointBox.value }
        )
        defer { snapWheelController.teardown() }

        let screenCaptureProvider = E2EFakeScreenCaptureProvider()
        let thumbnailProvider = WindowThumbnailProvider(
            captureProvider: screenCaptureProvider,
            permissionCheck: { true },
            configuration: WindowThumbnailConfiguration(),
            now: { clock.now }
        )
        let switcherInputMonitor = E2EFakeSwitcherInputMonitor()
        let switcherController = SwitcherController(
            stageManager: stageManager,
            windowTracker: windowTracker,
            windowAccessibility: applier,
            thumbnailProvider: thumbnailProvider,
            topologyProvider: topologyProvider,
            desktopExposure: exposureMonitor,
            inputMonitor: switcherInputMonitor,
            currentModifiers: { modifiersBox.value },
            permissionCheck: { true },
            thumbnailMaxSize: CGSize(width: 320, height: 200),
            gridColumns: 4,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { switcherController.teardown() }

        // Wire TitleBarDragDetector + DragInteractionCoordinator -> SnapOverlayController.
        let hitTester = E2EFakeWindowHitTester(
            windows: [DraggedWindowCandidate(windowID: w2.windowID.rawValue, frame: w2Frame, titleBarHeight: 38)]
        )
        let dragDetector = TitleBarDragDetector(hitTester: hitTester)
        let dragCoordinator = DragInteractionCoordinator(
            detector: dragDetector,
            desktopExposure: exposureMonitor,
            screenBoundsProvider: E2EFakeScreenBoundsProvider(frames: [monitor.frame])
        )
        let dragOverlayBridge = SC03DragOverlayBridge(
            snapEngine: snapEngine,
            snapOverlay: snapOverlay,
            monitor: monitor
        )
        let dragListenerToken = dragCoordinator.addListener { event in
            dragOverlayBridge.handle(event)
        }
        defer { dragCoordinator.removeListener(dragListenerToken) }

        // Wire HotkeyRouter & RawTrackpadGestureMonitor with RL4 exposure + drag suppression.
        let bridgeDispatcher = SC03BridgeDispatcher(
            switcherController: switcherController,
            setCommandModifier: { active in
                modifiersBox.value = active ? [.command] : []
            },
            recorder: actionRecorder
        )
        let exposureGatedDispatcher = E2EDesktopExposureGatedDispatcher(
            exposureProvider: exposureMonitor,
            inner: bridgeDispatcher
        )
        let dragAndExposureGatedDispatcher = SC03DragGatedActionDispatcher(
            isDragging: { dragCoordinator.isDragging },
            inner: exposureGatedDispatcher
        )

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: exposureGatedDispatcher
        )
        let maximizeCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_F), modifiers: [.control, .option])
        router.bind(maximizeCombo, to: .snapMaximize)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        let trackpadProvider = E2EFakeMultitouchFrameProvider()
        let gestureMonitor = RawTrackpadGestureMonitor(
            frameProvider: trackpadProvider,
            actionDispatcher: dragAndExposureGatedDispatcher,
            thresholds: TrackpadRecognitionThresholds(gestureCooldown: 0.25),
            bindings: [
                TrackpadGestureBinding(gesture: .threeFingerSwipeRight, action: .nextStage),
                TrackpadGestureBinding(gesture: .tipTapLeft, action: .snapLeftHalf),
                TrackpadGestureBinding(gesture: .tipTapRight, action: .snapRightHalf),
            ]
        )
        let recognizedGestures = SC03LockedBox<[TrackpadGesture]>([])
        gestureMonitor.setGestureObserver { gesture in
            recognizedGestures.withValue { $0.append(gesture) }
        }
        try gestureMonitor.start()
        defer { gestureMonitor.stop() }

        // -----------------------------------------------------------------
        // Step 1: SnapWheel outer-ring .leftTwoThirds with diagonal-cut anti-misfire & haptics
        // -----------------------------------------------------------------
        #expect(
            snapWheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                monitor: monitor,
                targetWindowID: w1.windowID
            ) == true
        )
        #expect(snapWheelController.isShowing == true)

        // Enter Sector 5 ("Bottom Left"), then perform a fast diagonal sweep across into Sector 6 outer ring -> anti-misfire rejects locking outer submenu.
        let sector5Center = SnapWheelGeometry.sectorCenterAngle(index: 5, totalSectors: 8)
        let sector6Center = SnapWheelGeometry.sectorCenterAngle(index: 6, totalSectors: 8)
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 50, angleRadians: sector5Center))
        #expect(snapWheelController.selectionState.activeInnerIndex == 5)

        wheelUptimeBox.value += 0.015
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 110, angleRadians: sector6Center))
        #expect(snapWheelController.selectionState.activeInnerIndex == 6)
        #expect(snapWheelController.selectionState.activeSubIndex == nil)
        if case let .innerSector(idx, _, armed) = snapWheelController.selectionState {
            #expect(idx == 6)
            #expect(armed == false)
        } else {
            Issue.record("Expected anti-misfire to keep state in .innerSector(6, armed: false), got \(snapWheelController.selectionState)")
        }

        // Retract to inner sector 6 ("Left"), settle (>0.25s clears velocity EMA and satisfies >90ms dwell), then extend cleanly into outer submenu.
        wheelUptimeBox.value += 0.30
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 50, angleRadians: sector6Center))
        wheelUptimeBox.value += 0.12
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 52, angleRadians: sector6Center))
        if case let .innerSector(idx, _, armed) = snapWheelController.selectionState {
            #expect(idx == 6)
            #expect(armed == true)
        } else {
            Issue.record("Expected armed .innerSector(6), got \(snapWheelController.selectionState)")
        }

        wheelUptimeBox.value += 0.05
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 110, angleRadians: sector6Center))
        #expect(snapWheelController.selectionState.activeInnerIndex == 6)

        wheelUptimeBox.value += 0.05
        let leftTwoThirdsAngle = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: 6,
            parentCount: 8,
            subIndex: 2,
            subCount: 3
        ).midAngle
        snapWheelController.handlePointerMoved(localAppKitPoint: localWheelPoint(radius: 110, angleRadians: leftTwoThirdsAngle))
        #expect(snapWheelController.selectionState.activeInnerIndex == 6)
        #expect(snapWheelController.selectionState.activeSubIndex == 2)
        #expect(snapOverlay.isShowing == true)
        #expect(snapOverlay.activeModel?.zone == .leftTwoThirds)

        let wheelOutcome = await snapWheelController.commitSelection()
        #expect(wheelOutcome == .execute(.snapZone(.leftTwoThirds), sectorLabel: "Left 2/3"))
        #expect(snapWheelController.isShowing == false)
        #expect(snapOverlay.isShowing == false)

        let expectedLeftTwoThirds = snapEngine.targetFrame(for: .leftTwoThirds, in: monitor)
        #expect(applier.latestFramesByWindow[w1.windowID] == expectedLeftTwoThirds)
        #expect(hapticPerformer.patterns.contains(.levelChange))
        #expect(hapticPerformer.patterns.last == .generic)

        // -----------------------------------------------------------------
        // Step 2: TitleBarDrag w2 to right-third SnapOverlay zone + TipTap touch noise suppression
        // -----------------------------------------------------------------
        let downEvent = dragCoordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 420, y: 136))
        #expect(downEvent == nil)
        #expect(dragCoordinator.isDragging == false)

        let beganEvent = dragCoordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 680, y: 136))
        #expect(beganEvent?.kind == .began)
        #expect(dragCoordinator.isDragging == true)

        let rightEdgePoint = CGPoint(x: 1910, y: 540)
        let movedEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseDragged,
            location: rightEdgePoint,
            modifiers: [.shift]
        )
        #expect(movedEvent?.kind == .moved)
        #expect(movedEvent?.edgeProximity == .right)
        await dragOverlayBridge.waitForUpdates()
        #expect(snapOverlay.isShowing == true)
        #expect(snapOverlay.activeModel?.zone == .rightThird)

        // Inject TipTap touch noise mid-drag -> must produce zero dispatched TipTap actions.
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 1.00,
                contacts: [MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.94, y: 0.10), size: 1.7)]
            )
        )
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 1.03,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.94, y: 0.10), size: 1.7),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.80, y: 0.50), size: 0.7),
                ]
            )
        )
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 1.06,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.94, y: 0.10), size: 1.7),
                    MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.80, y: 0.50), size: 0.7),
                ]
            )
        )
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 1.09,
                contacts: [MultitouchContact(id: 1, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.94, y: 0.10), size: 1.7)]
            )
        )
        #expect(recognizedGestures.value.isEmpty)
        #expect(actionRecorder.dispatchedActions.isEmpty)

        let endedEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseUp,
            location: rightEdgePoint,
            modifiers: [.shift]
        )
        #expect(endedEvent?.kind == .ended)
        #expect(dragCoordinator.isDragging == false)
        await dragOverlayBridge.waitForUpdates()
        #expect(snapOverlay.isShowing == false)

        let expectedRightThird = snapEngine.targetFrame(for: .rightThird, in: monitor)
        let committedDragFrame = try #require(dragOverlayBridge.committedFrame)
        #expect(committedDragFrame == expectedRightThird)
        _ = try await applier.applyFrame(committedDragFrame, to: w2.windowID, animated: false)
        #expect(applier.latestFramesByWindow[w2.windowID] == expectedRightThird)

        // -----------------------------------------------------------------
        // Step 3: Enter Mission Control (RL4) -> gate trackpad swipes, hotkeys, SnapWheel, Switcher, and drag
        // -----------------------------------------------------------------
        exposureSampler.setState(.missionControl)
        #expect(exposureMonitor.evaluateNow() == true)
        #expect(exposureMonitor.isExposureActive == true)
        #expect(exposureMonitor.activeState == .missionControl)

        let framesAppliedBeforeExposure = applier.appliedFrames.count

        // Attempt 3-finger swipe right + maximize hotkey + SnapWheel + Switcher + drag while Mission Control is active.
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 2.00,
                contacts: [
                    MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.30, y: 0.50)),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
                    MultitouchContact(id: 3, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.50, y: 0.50)),
                ]
            )
        )
        trackpadProvider.emit(
            MultitouchFrame(
                timestamp: 2.05,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.50, y: 0.50)),
                    MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.60, y: 0.50)),
                    MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.70, y: 0.50)),
                ]
            )
        )
        trackpadProvider.emit(MultitouchFrame(timestamp: 2.08, contacts: []))

        #expect(carbonManager.trigger(combo: maximizeCombo) == true)
        #expect(snapWheelController.show(atAppKitPoint: CGPoint(x: 960, y: 540), monitor: monitor, targetWindowID: w1.windowID) == false)
        #expect(snapWheelController.isShowing == false)
        #expect(switcherController.show() == false)
        #expect(switcherController.isShowing == false)
        #expect(dragCoordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 420, y: 136)) == nil)
        #expect(dragCoordinator.isDragging == false)

        #expect(recognizedGestures.value == [.threeFingerSwipeRight])
        #expect(actionRecorder.dispatchedActions.isEmpty)
        #expect(exposureGatedDispatcher.blockedCount == 2)
        #expect(applier.appliedFrames.count == framesAppliedBeforeExposure)

        // -----------------------------------------------------------------
        // Step 4: Exit Mission Control -> ⌘Tab opens Switcher -> thumbnails, fuzzy search "term", grid/list, grouping, quick-close
        // -----------------------------------------------------------------
        exposureSampler.setState(.none)
        #expect(exposureMonitor.evaluateNow() == false)
        #expect(exposureMonitor.isExposureActive == false)
        #expect(exposureTransitions.value == [true, false])

        // Populate ScreenCaptureKit thumbnails for w1, w2, w3; omit w4 so fallback icon path is also exercised.
        screenCaptureProvider.setImage(E2ETestImages.makeSolidCGImage(red: 30, green: 120, blue: 220), for: w1.windowID)
        screenCaptureProvider.setImage(E2ETestImages.makeSolidCGImage(red: 90, green: 190, blue: 80), for: w2.windowID)
        screenCaptureProvider.setImage(E2ETestImages.makeSolidCGImage(red: 220, green: 140, blue: 40), for: w3.windowID)

        let tabDisposition = eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])
        )
        #expect(tabDisposition == .consume)
        await bridgeDispatcher.waitForAllDispatches()

        #expect(actionRecorder.dispatchedActions == [.showSwitcher])
        #expect(switcherController.isShowing == true)
        #expect(switcherController.flattenedItems.count == 4)
        #expect(switcherController.groups.count == 2)

        await switcherController.waitForPendingThumbnails()
        #expect(switcherController.thumbnails[w1.windowID] != nil)
        #expect(switcherController.thumbnails[w2.windowID] != nil)
        #expect(switcherController.thumbnails[w3.windowID] != nil)
        #expect(switcherController.thumbnails[w4.windowID] == nil)

        // Fuzzy search "term": ranks "Terminal" (w3) first ahead of Notes ("Midterm Stale Backlog", w4).
        switcherController.setSearchQuery("term")
        #expect(switcherController.flattenedItems.count == 2)
        #expect(switcherController.flattenedItems.first?.windowID == w3.windowID)
        #expect(switcherController.flattenedItems.last?.windowID == w4.windowID)

        // Toggle Grid <-> List and ByStage <-> Ungrouped.
        #expect(switcherController.layoutMode == .grid)
        switcherController.setLayoutMode(.list)
        #expect(switcherController.layoutMode == .list)
        switcherController.setLayoutMode(.grid)
        #expect(switcherController.layoutMode == .grid)

        #expect(switcherController.groupingMode == .byStage)
        switcherController.setGroupingMode(.ungrouped)
        #expect(switcherController.groupingMode == .ungrouped)
        #expect(switcherController.groups.count == 1)
        switcherController.setGroupingMode(.byStage)
        #expect(switcherController.groupingMode == .byStage)

        // Clear search, select stale w4, and quick-close it cleanly.
        switcherController.setSearchQuery("")
        #expect(switcherController.flattenedItems.count == 4)
        switcherController.selectWindow(w4.windowID, interactive: true)
        #expect(switcherController.selectedWindowID == w4.windowID)

        await switcherController.closeSelectedWindow()
        #expect(applier.closedWindowIDs == [w4.windowID])
        #expect(switcherController.flattenedItems.count == 3)
        #expect(!switcherController.flattenedItems.contains(where: { $0.windowID == w4.windowID }))

        #expect(switcherController.handleKeyEvent(.escape) == true)
        #expect(switcherController.isShowing == false)
    }

    // MARK: - T4-SC-04: Dual-Monitor Office Undock, Sleep/Wake & Re-Dock Continuity

    @Test("T4-SC-04: Dual-Monitor Office Undock across PreSleepTransitionGate holds D2 (SN-OFFICE) in DisplayHoldingStage, restores on new CGDirectDisplayID, and supports WakeRestoreUndoTransaction")
    @MainActor
    func dualMonitorOfficeUndockSleepWakeAndRedockContinuity() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4sc04", useFullFsync: true, prettyPrinted: true)
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let sleepController = E2EDeterministicSleepController()
        defer { sleepController.cancelAll() }

        let rawD1 = RawDisplayInfo(
            displayID: 1,
            localizedName: "Built-in Retina Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let rawD2Port1 = RawDisplayInfo(
            displayID: 2,
            localizedName: "Office Studio Display",
            appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )
        let rawD2Port2 = RawDisplayInfo(
            displayID: 88,
            localizedName: "Office Studio Display",
            appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )

        let screenReader = E2EFakeDisplayScreenReader(displays: [rawD1, rawD2Port1])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(displayUUID: "UUID-BUILTIN", hardwareSerial: "SN-BUILTIN", vendorID: 0x0610, modelID: 0x1001),
            2: DisplayFingerprint(displayUUID: "UUID-OFFICE-PORT1", hardwareSerial: "SN-OFFICE", vendorID: 0x10AC, modelID: 0x2723),
            88: DisplayFingerprint(displayUUID: "UUID-OFFICE-PORT2", hardwareSerial: "SN-OFFICE", vendorID: 0x10AC, modelID: 0x2723),
        ])
        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        let monitorManager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()

        let d1 = try #require(monitorManager.monitor(for: CGDirectDisplayID(1)))
        let d2Initial = try #require(monitorManager.monitor(for: CGDirectDisplayID(2)))
        #expect(d2Initial.fingerprint.hardwareSerial == "SN-OFFICE")

        let pid1: pid_t = 9401
        let pid2: pid_t = 9402
        let pid3: pid_t = 9403
        let w1ID = WindowID(4001)
        let w2ID = WindowID(4002)
        let w3ID = WindowID(4003)
        let pidMap: [WindowID: pid_t] = [w1ID: pid1, w2ID: pid2, w3ID: pid3]

        let origW1Frame = CGRect(x: 40, y: 60, width: 920, height: 680)
        let origW2Frame = CGRect(x: 1960, y: 40, width: 1200, height: 900)
        let origW3Frame = CGRect(x: 3180, y: 40, width: 1200, height: 900)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1ID.rawValue,
            pid: pid1,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Laptop Shell",
            frame: origW1Frame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2ID.rawValue,
            pid: pid2,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Office IDE",
            frame: origW2Frame,
            displayStableKey: d2Initial.stableKey,
            displayID: d2Initial.displayID
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3ID.rawValue,
            pid: pid3,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Office Docs",
            frame: origW3Frame,
            displayStableKey: d2Initial.stableKey,
            displayID: d2Initial.displayID
        )

        // Wire real per-PID AX threads + EnhancedUITransactionCoordinator + WindowAccessibility (RL1, RL2).
        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }

        let axClient = E2EFakeAXClient(trusted: true)
        for pid in [pid1, pid2, pid3] {
            axClient.setEnhancedUI(true, for: pid)
        }
        let snap1 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w1ID.rawValue, pid: pid1, title: w1.title, frame: origW1Frame, isMain: true, isFocused: true)
        let snap2 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w2ID.rawValue, pid: pid2, title: w2.title, frame: origW2Frame, isMain: true)
        let snap3 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w3ID.rawValue, pid: pid3, title: w3.title, frame: origW3Frame, isMain: true)
        axClient.setWindows([snap1], for: pid1)
        axClient.setWindows([snap2], for: pid2)
        axClient.setWindows([snap3], for: pid3)

        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [d1, d2Initial])
        )
        fakeBridge.configure { state in
            state.windowSpaces[w1ID] = [1]
            state.windowSpaces[w2ID] = [11]
            state.windowSpaces[w3ID] = [11]
            state.windowAlphas[w1ID] = 1.0
            state.windowAlphas[w2ID] = 1.0
            state.windowAlphas[w3ID] = 1.0
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let compositorFreezer = E2EBridgeCompositorFreezer(spaceBridge: spaceBridge)
        let enhancedUICoordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            compositorFreezer: compositorFreezer
        )
        let windowAccessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: scheduler,
            enhancedUICoordinator: enhancedUICoordinator,
            readBudget: AXReadBudget(now: { clock.now }),
            pidLookup: { pidMap[$0] }
        )
        windowAccessibility.registerWindows([snap1, snap2, snap3])

        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9504,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { clock.now })
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver(),
            now: { clock.now }
        )
        let desktopExposure = E2EFakeDesktopExposureProvider(initialState: .none)
        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        let windowTracker = E2EFakeWindowTracker(windows: [w1, w2, w3], focusedWindowID: w1ID)

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: monitorManager,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        defer { stageManager.shutdownCleanly() }

        let notificationObserver = E2EFakeWorkspaceNotificationObserver()
        let sleepWakeGate = PreSleepTransitionGate(
            observer: notificationObserver,
            wakeSettleDuration: 0.75,
            treatScreenSleepAsSleep: true,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        defer { sleepWakeGate.stop() }

        let topologyResolver = ContinuityTopologyResolver()
        let holdingStage = DisplayHoldingStage(now: { clock.now })
        let continuity = WorkspaceContinuityCoordinator(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            topologyProvider: monitorManager,
            windowTracker: windowTracker,
            stageCoordinator: stageManager,
            stageStore: stageStore,
            frameApplier: windowAccessibility,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: WindowBehaviorRules(),
            sleepWakeGate: sleepWakeGate,
            topologyResolver: topologyResolver,
            holdingStage: holdingStage,
            layoutUndoStack: LayoutUndoStack(),
            now: { clock.now }
        )
        defer { continuity.stop() }

        try await stageManager.bootstrap()
        let laptopStage = try #require(stageManager.stages.first)
        try stageManager.renameStage(id: laptopStage.id, name: "Laptop")
        let officeStage = try await stageManager.createStage(
            name: "Office Monitor",
            mode: .native,
            primaryDisplayKey: d2Initial.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(w1ID, toStageID: laptopStage.id, atZIndex: 0)
        try await stageManager.assignWindow(w2ID, toStageID: officeStage.id, atZIndex: 0)
        try await stageManager.assignWindow(w3ID, toStageID: officeStage.id, atZIndex: 1)

        sleepWakeGate.start()
        continuity.start()

        // 1. Trigger .willSleep -> PreSleepTransitionGate emits sleeping transition and writes workspace-checkpoint.json.
        notificationObserver.emit(.willSleep)
        await continuity.waitForGateTransitions(1)

        #expect(sleepWakeGate.isRelayoutGated == true)
        #expect(sleepWakeGate.currentPhase == .sleeping)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.workspaceCheckpointURL.path))

        let checkpointRead = try workspace.durableFile.readMigratableOrQuarantineWithOutcome(
            WorkspaceCheckpointRecord.self,
            from: workspace.paths.workspaceCheckpointURL
        )
        guard case let .loaded(preSleepCheckpoint) = checkpointRead else {
            Issue.record("Expected readable workspace-checkpoint.json, got \(checkpointRead)")
            return
        }
        #expect(preSleepCheckpoint.reason == .preSleep)
        #expect(preSleepCheckpoint.connectedDisplays.count == 2)
        #expect(preSleepCheckpoint.stages.count == 2)

        // 2. Disconnect D2 ("SN-OFFICE") while asleep -> D2 stage & windows held in DisplayHoldingStage with zero relayout mutations while gated.
        screenReader.setDisplays([rawD1])
        let disconnectChange = await monitorManager.refresh()
        #expect(disconnectChange.monitors.count == 1)
        await continuity.waitForPendingTasks()

        #expect(axClient.setFrameHistory.isEmpty)
        #expect(holdingStage.isEmpty == false)
        #expect(holdingStage.entries.count == 1)
        let heldEntry = try #require(holdingStage.entry(forDisplayKey: d2Initial.stableKey))
        #expect(heldEntry.displayFingerprint.hardwareSerial == "SN-OFFICE")
        #expect(heldEntry.stages.map(\.id) == [officeStage.id])
        #expect(Set(heldEntry.activeHeldWindows.map(\.record.windowID)) == Set([w2ID, w3ID]))

        // 3. Emit .didWake and complete wake settle deterministically -> D2 still absent, so w2/w3 are safely clamped inside D1's safe area while DisplayHoldingStage keeps holding D2.
        notificationObserver.emit(.didWake)
        await continuity.waitForGateTransitions(2)
        #expect(sleepWakeGate.isRelayoutGated == true)
        #expect(axClient.setFrameHistory.isEmpty)

        await sleepController.waitUntilSleepCount(1)
        clock.advance(by: 0.80)
        #expect(sleepController.resumeNext() == true)
        await continuity.waitForGateTransitions(3)

        #expect(sleepWakeGate.isRelayoutGated == false)
        #expect(holdingStage.entries.count == 1)

        let w2WakeFrame = try #require(axClient.setFrameHistory.last(where: { $0.windowID == w2ID })?.frame)
        let w3WakeFrame = try #require(axClient.setFrameHistory.last(where: { $0.windowID == w3ID })?.frame)
        #expect(d1.safeAreaFrame.contains(w2WakeFrame))
        #expect(d1.safeAreaFrame.contains(w3WakeFrame))

        // Update WindowTracker to reflect w2 & w3 residing on D1 at their fallback frames before re-dock.
        let w2OnD1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2ID.rawValue,
            pid: pid2,
            bundleIdentifier: w2.bundleIdentifier,
            appName: w2.appName,
            title: w2.title,
            frame: w2WakeFrame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID
        )
        let w3OnD1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3ID.rawValue,
            pid: pid3,
            bundleIdentifier: w3.bundleIdentifier,
            appName: w3.appName,
            title: w3.title,
            frame: w3WakeFrame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID
        )
        windowTracker.setWindows([w1, w2OnD1, w3OnD1], focusedWindowID: w1ID, emitSnapshot: false)

        // 4. Reconnect "SN-OFFICE" on a new port (CGDirectDisplayID 2 -> 88, rotated UUID) -> ContinuityTopologyResolver restores Office stage & frames onto D2.
        screenReader.setDisplays([rawD1, rawD2Port2])
        let reconnectChange = await monitorManager.refresh()
        #expect(reconnectChange.monitors.count == 2)
        await continuity.waitForPendingTasks()

        let d2Reconnected = try #require(monitorManager.monitor(for: CGDirectDisplayID(88)))
        #expect(d2Reconnected.displayID == 88)
        #expect(d2Reconnected.fingerprint.hardwareSerial == "SN-OFFICE")
        #expect(d2Reconnected.stableKey == d2Initial.stableKey)

        #expect(holdingStage.isEmpty == true)
        #expect(continuity.heldEntries.isEmpty == true)
        #expect(continuity.lastRestoreSummary?.status == .restored)
        #expect(continuity.lastRestoreSummary?.reclaimedDisplayKeys == [d2Initial.stableKey])
        #expect(continuity.lastRestoreSummary?.restoredWindowCount == 2)

        #expect(axClient.setFrameHistory.last(where: { $0.windowID == w2ID })?.frame == origW2Frame)
        #expect(axClient.setFrameHistory.last(where: { $0.windowID == w3ID })?.frame == origW3Frame)
        #expect(stageManager.stage(for: officeStage.id)?.primaryDisplayKey == d2Reconnected.stableKey)
        #expect(stageManager.stageContaining(windowID: w2ID)?.id == officeStage.id)
        #expect(stageManager.stageContaining(windowID: w3ID)?.id == officeStage.id)

        // 5. Verify RL1 & RL2: zero main-thread AX calls and all PIDs restored EnhancedUI == true.
        #expect(axClient.mainThreadCallCount == 0)
        for pid in [pid1, pid2, pid3] {
            #expect(axClient.currentEnhancedUI(for: pid) == true)
        }

        // 6. Invoke WakeRestoreUndoTransaction rollback -> reverts w2/w3 back to D1 wake frames & restores holding entry.
        let rollback = try #require(try await continuity.undoLastRestore())
        #expect(rollback.wasAlreadyRolledBack == false)
        #expect(rollback.deferredForRedLine4 == false)
        #expect(rollback.restoredFrameCount == 2)
        #expect(axClient.setFrameHistory.last(where: { $0.windowID == w2ID })?.frame == w2WakeFrame)
        #expect(axClient.setFrameHistory.last(where: { $0.windowID == w3ID })?.frame == w3WakeFrame)
        #expect(holdingStage.entries.count == 1)
    }

    // MARK: - T4-SC-05: Saved Workspace Restoration & 7-Browser Tab Recovery

    @Test("T4-SC-05: Capture live setup with all 7 SupportedBrowsers, disconnect D2, dispatch openstage://workspace/restore?id=<uuid> via URLSchemeRouter with MissingDisplayPolicy.moveToPrimary, verify 7/7 browser commands & SavedSetupUndoTransaction rollback")
    @MainActor
    func savedWorkspaceCaptureUrlRestoreWithSevenBrowsersAndUndo() async throws {
        let (d1, d2) = E2ELayoutFixtures.makeDualMonitorPair()

        // Define 7 live browser windows covering all 7 SupportedBrowser.allCases across D1 & D2.
        // D1 safe area: (0, 25, 1920, 1015). D2 safe area: (1920, 205, 1440, 875).
        let browserSpecs: [(browser: SupportedBrowser, id: UInt32, pid: pid_t, appName: String, title: String, frame: CGRect, monitor: MonitorSnapshot, url: String)] = [
            (.safari, 5001, 9501, "Safari", "Safari Docs", CGRect(x: 10, y: 35, width: 940, height: 490), d1, "https://developer.apple.com"),
            (.chrome, 5002, 9502, "Google Chrome", "Chrome Repo", CGRect(x: 970, y: 35, width: 940, height: 490), d1, "https://github.com/swiftlang"),
            (.arc, 5003, 9503, "Arc", "Arc Board", CGRect(x: 10, y: 540, width: 940, height: 490), d1, "https://linear.app"),
            (.brave, 5004, 9504, "Brave Browser", "Brave Research", CGRect(x: 970, y: 540, width: 940, height: 490), d1, "https://arxiv.org"),
            (.edge, 5005, 9505, "Microsoft Edge", "Edge Portal", CGRect(x: 1928, y: 213, width: 700, height: 859), d2, "https://learn.microsoft.com"),
            (.vivaldi, 5006, 9506, "Vivaldi", "Vivaldi Feed", CGRect(x: 2636, y: 213, width: 716, height: 420), d2, "https://vivaldi.com"),
            (.zenFirefox, 5007, 9507, "Zen Browser", "Zen Reader", CGRect(x: 2636, y: 641, width: 716, height: 431), d2, "https://zen-browser.app"),
        ]
        #expect(Set(browserSpecs.map(\.browser)) == Set(SupportedBrowser.allCases))

        let liveBrowsers: [TrackedWindow] = browserSpecs.enumerated().map { idx, spec in
            E2ELayoutFixtures.makeTrackedWindow(
                id: spec.id,
                pid: spec.pid,
                bundleIdentifier: spec.browser.primaryBundleID,
                appName: spec.appName,
                title: spec.title,
                frame: spec.frame,
                displayStableKey: spec.monitor.stableKey,
                displayID: spec.monitor.displayID,
                isFocused: idx == 0
            )
        }

        let harness = E2EM6Harness(
            prefix: "t4sc05",
            monitors: [d1, d2],
            initialWindows: liveBrowsers,
            focusedWindowID: liveBrowsers.first?.windowID,
            initiallyRunningBundleIDs: browserSpecs.map(\.browser.primaryBundleID)
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.managedDisplays = E2ELayoutFixtures.makeDisplaySpaces(for: [d1, d2])
            for win in liveBrowsers {
                state.windowSpaces[win.windowID] = [win.displayID == d1.displayID ? 1 : 11]
                state.windowAlphas[win.windowID] = 1.0
            }
        }

        try await harness.stageManager.bootstrap()
        let primaryStage = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: primaryStage.id, name: "Browsing Primary")
        let secondaryStage = try await harness.stageManager.createStage(
            name: "Browsing Secondary",
            mode: .bentoBox,
            primaryDisplayKey: d2.stableKey,
            switchToNewStage: false
        )

        for spec in browserSpecs {
            let wid = WindowID(spec.id)
            let targetStageID = spec.monitor.displayID == d1.displayID ? primaryStage.id : secondaryStage.id
            try await harness.stageManager.assignWindow(wid, toStageID: targetStageID, atZIndex: nil)
        }

        // Enqueue order-independent AppleScript capture responses for all 7 SupportedBrowsers.
        for _ in 0..<7 {
            harness.scriptExecutor.enqueueHandler { script, _ in
                if let matched = browserSpecs.first(where: { script.contains("tell application id \"\($0.browser.primaryBundleID)\"") }) {
                    if matched.browser.dialect == .gecko {
                        return AppleScriptExecutionResult(
                            stdout: "BS_WIN\t1\t\(matched.title)\n",
                            stderr: "",
                            terminationStatus: 0
                        )
                    }
                    return AppleScriptExecutionResult(
                        stdout: "BS_WIN\t1\t\(matched.title)\nBS_TAB\t1\t1\t\(matched.url)\t\(matched.title)\n",
                        stderr: "",
                        terminationStatus: 0
                    )
                }
                return AppleScriptExecutionResult(stdout: "", stderr: "Unknown browser", terminationStatus: 1)
            }
        }

        // 1. Capture live workspace setup across all 7 browsers and verify atomic saved-setups/<UUID>.json persistence.
        let captured = try await harness.savedSetupLibrary.captureCurrentSetup(
            name: "7-Browser Studio",
            stageCoordinator: harness.stageManager,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            browserScripting: harness.browserScripting,
            missingDisplayPolicy: .moveToPrimary,
            includeBrowserTabs: true
        )

        #expect(captured.stages.count == 2)
        let capturedBundles = Set(captured.stages.flatMap(\.windows).map(\.bundleIdentifier))
        #expect(capturedBundles == Set(SupportedBrowser.allCases.map(\.primaryBundleID)))

        let captureCalls = harness.scriptExecutor.recordedCalls
        #expect(captureCalls.count == 7)
        for spec in browserSpecs {
            #expect(captureCalls.contains { $0.script.contains("tell application id \"\(spec.browser.primaryBundleID)\"") })
        }

        let setupFileURL = harness.workspace.paths.savedSetupURL(id: captured.id)
        #expect(FileManager.default.fileExists(atPath: setupFileURL.path))
        let reloaded = try harness.savedSetupLibrary.loadAll()
        #expect(reloaded.quarantined.isEmpty)
        #expect(reloaded.setups.contains(where: { $0.id == captured.id }))

        // 2. Close all 7 browsers, reset active session to a single baseline stage ("Daily") with wScratch, and disconnect D2.
        let scratchFrame = CGRect(x: 60, y: 80, width: 640, height: 480)
        let wScratch = E2ELayoutFixtures.makeTrackedWindow(
            id: 5099,
            pid: 9599,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Daily Scratch",
            frame: scratchFrame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID,
            isFocused: true
        )
        let dailyStage = try await harness.stageManager.createStage(
            name: "Daily",
            mode: .native,
            primaryDisplayKey: d1.stableKey,
            switchToNewStage: true
        )
        try await harness.stageManager.assignWindow(wScratch.windowID, toStageID: dailyStage.id, atZIndex: 0)
        try await harness.stageManager.deleteStage(id: primaryStage.id)
        try await harness.stageManager.deleteStage(id: secondaryStage.id)
        #expect(harness.stageManager.stages.map(\.id) == [dailyStage.id])

        for spec in browserSpecs {
            harness.appLauncher.setRunning(false, bundleIdentifier: spec.browser.primaryBundleID)
        }
        harness.windowTracker.setWindows([wScratch], focusedWindowID: wScratch.windowID, emitSnapshot: false)
        harness.fakeBridge.configure { state in
            state.managedDisplays = E2ELayoutFixtures.makeDisplaySpaces(for: [d1])
            state.windowSpaces = [wScratch.windowID: [1]]
            state.windowAlphas = [wScratch.windowID: 1.0]
        }
        harness.topologyProvider.setMonitors([d1], events: [.disconnected(d2)])
        harness.scriptExecutor.clearCalls()

        // Spawn closed browser windows deterministically as WorkspaceRestoreEngine launches them.
        harness.appLauncher.setOnLaunch { request in
            guard let spec = browserSpecs.first(where: {
                $0.browser.primaryBundleID.caseInsensitiveCompare(request.bundleIdentifier) == .orderedSame
            }) else { return }
            await MainActor.run {
                var current = harness.windowTracker.windows
                let wid = WindowID(spec.id)
                let spawned = E2ELayoutFixtures.makeTrackedWindow(
                    id: spec.id,
                    pid: spec.pid,
                    bundleIdentifier: spec.browser.primaryBundleID,
                    appName: spec.appName,
                    title: spec.title,
                    frame: CGRect(x: 40, y: 40, width: 600, height: 420),
                    displayStableKey: d1.stableKey,
                    displayID: d1.displayID
                )
                current.append(spawned)
                harness.fakeBridge.configure { state in
                    state.windowSpaces[wid] = [1]
                    state.windowAlphas[wid] = 1.0
                }
                harness.windowTracker.setWindows(current, focusedWindowID: wScratch.windowID, emitSnapshot: false)
            }
        }

        // Enqueue AppleScript restore responses for the 6 tab-scriptable browsers (Zen's captured tabs are [] for .gecko).
        for _ in 0..<6 {
            harness.scriptExecutor.enqueueResult(AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0))
        }

        // 3. Parse and dispatch openstage://workspace/restore?id=<uuid> via URLSchemeRouter -> WorkspaceRestoreEngine (.moveToPrimary).
        let restoreURL = try #require(URL(string: "openstage://workspace/restore?id=\(captured.id.uuidString)"))
        let router = URLSchemeRouter()
        let urlHandler = SC05WorkspaceURLHandler(
            setupLibrary: harness.savedSetupLibrary,
            restoreEngine: harness.restoreEngine,
            missingDisplayPolicyOverride: .moveToPrimary
        )
        let parsedRoute = try router.route(restoreURL, using: urlHandler)
        #expect(parsedRoute == .restoreWorkspace(id: captured.id, name: nil))
        #expect(urlHandler.handledRoutes == [.restoreWorkspace(id: captured.id, name: nil)])

        let restoreResult = try #require(try await urlHandler.waitForRestore())

        // 4. Verify all 7 browsers launched, browser scripts & .moveToPrimary consolidation onto D1 without overlap.
        #expect(Set(restoreResult.launchedBundleIDs) == Set(SupportedBrowser.allCases.map(\.primaryBundleID)))
        #expect(restoreResult.failedLaunchBundleIDs.isEmpty)
        #expect(restoreResult.timedOutLaunchBundleIDs.isEmpty)
        #expect(restoreResult.heldStageIDs.isEmpty)
        #expect(restoreResult.skippedStageIDs.isEmpty)
        #expect(restoreResult.createdStageIDs.count == 2)
        #expect(restoreResult.matchedWindowCount == 7)
        #expect(restoreResult.appliedFrameCount == 7)

        // Verify all 7 browser restore outcomes (6 .restored + 1 .skippedEmpty for .gecko) and 7/7 BrowserTabScripting script generation.
        #expect(restoreResult.browserRestoreOutcomes.count == 7)
        let restoredBundleIDs = Set(
            restoreResult.browserRestoreOutcomes.compactMap { outcome -> String? in
                if case let .restored(bundleID, _, _) = outcome { return bundleID }
                return nil
            }
        )
        #expect(restoredBundleIDs.count == 6)
        #expect(
            restoreResult.browserRestoreOutcomes.contains(
                .skippedEmpty(bundleID: SupportedBrowser.zenFirefox.primaryBundleID)
            )
        )

        let restoreCalls = harness.scriptExecutor.recordedCalls
        #expect(restoreCalls.count == 6)
        for spec in browserSpecs where spec.browser != .zenFirefox {
            #expect(restoreCalls.contains {
                $0.script.contains("tell application id \"\(spec.browser.primaryBundleID)\"")
                    && $0.script.contains(spec.url)
            })
        }

        // Explicitly confirm all 7/7 SupportedBrowser cases generate valid save and restore AppleScript commands.
        for spec in browserSpecs {
            let saveScript = harness.browserScripting.buildSaveScript(
                bundleIdentifier: spec.browser.primaryBundleID,
                dialect: spec.browser.dialect
            )
            let restoreScript = harness.browserScripting.buildRestoreScript(
                group: SavedBrowserTabGroupRecord(
                    browserBundleID: spec.browser.primaryBundleID,
                    windowTitle: spec.title,
                    tabs: [SavedBrowserTabRecord(urlString: spec.url, title: spec.title, isActive: true)]
                ),
                dialect: spec.browser.dialect,
                activate: true
            )
            #expect(saveScript.contains("tell application id \"\(spec.browser.primaryBundleID)\""))
            #expect(restoreScript.contains("tell application id \"\(spec.browser.primaryBundleID)\""))
            #expect(restoreScript.contains(spec.url))
            if spec.browser == .zenFirefox {
                #expect(restoreScript.contains("open location \"\(spec.url)\""))
            }
        }

        // Verify D2 stage "Browsing Secondary" consolidated onto D1 without overlapping its own windows.
        let restoredSecondaryStage = try #require(
            harness.stageManager.stages.first(where: { $0.name == "Browsing Secondary" })
        )
        #expect(restoredSecondaryStage.primaryDisplayKey == d1.stableKey)
        #expect(restoredSecondaryStage.mode == .bentoBox)

        let d2Specs = browserSpecs.filter { $0.monitor.displayID == d2.displayID }
        let consolidatedFrames: [CGRect] = try d2Specs.map { spec in
            let frame = try #require(harness.applier.latestFramesByWindow[WindowID(spec.id)])
            #expect(d1.safeAreaFrame.contains(frame))
            return frame
        }
        for i in 0..<consolidatedFrames.count {
            for j in (i + 1)..<consolidatedFrames.count {
                #expect(consolidatedFrames[i].intersection(consolidatedFrames[j]).isEmpty)
            }
        }

        // 5. SavedSetupUndoTransaction rollback removes both restored stages and restores Daily + wScratch.
        let undoResult = try #require(try await harness.restoreEngine.undoLastRestore())
        #expect(undoResult.deferredForRedLine4 == false)
        #expect(undoResult.removedCreatedStageCount == 2)
        #expect(undoResult.restoredActiveStageID == dailyStage.id)
        #expect(harness.stageManager.activeStageID == dailyStage.id)
        #expect(harness.stageManager.stages.map(\.id) == [dailyStage.id])
        #expect(harness.applier.latestFramesByWindow[wScratch.windowID] == scratchFrame)
        #expect(harness.restoreEngine.lastUndoTransaction?.hasRolledBack == true)
    }

    // MARK: - Helpers

    private func localWheelPoint(radius: CGFloat, angleRadians: Double) -> CGPoint {
        CGPoint(
            x: radius * CGFloat(sin(angleRadians)),
            y: radius * CGFloat(cos(angleRadians))
        )
    }
}

// MARK: - Test-Local Concurrency & Route Adapters (No Core Domain Engine Mocking)

private final class SC03LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ initialValue: Value) {
        self.lock = OSAllocatedUnfairLock(initialState: initialValue)
    }

    var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    @discardableResult
    func withValue<R: Sendable>(_ body: @Sendable (inout Value) -> R) -> R {
        lock.withLock(body)
    }
}

private final class SC03DragOverlayBridge: @unchecked Sendable {
    private let snapEngine: SnapEngine
    private let snapOverlay: SnapOverlayController
    private let monitor: MonitorSnapshot
    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    private struct State: Sendable {
        var committedFrame: CGRect?
        var tasks: [Task<Void, Never>] = []
    }

    init(
        snapEngine: SnapEngine,
        snapOverlay: SnapOverlayController,
        monitor: MonitorSnapshot
    ) {
        self.snapEngine = snapEngine
        self.snapOverlay = snapOverlay
        self.monitor = monitor
    }

    var committedFrame: CGRect? {
        lock.withLock { $0.committedFrame }
    }

    func handle(_ event: DragInteractionEvent) {
        let hitMods = SnapHitModifiers(shortcutModifiers: event.modifiers)
        let resolvedZone = snapEngine.resolveZone(atCGPoint: event.location, in: monitor, modifiers: hitMods)
        let task = Task { @MainActor [snapEngine, snapOverlay, monitor, lock] in
            switch event.kind {
            case .began, .moved:
                if let resolvedZone {
                    snapOverlay.showPreview(
                        zone: resolvedZone,
                        on: monitor,
                        primaryDisplayHeight: monitor.frame.height
                    )
                } else {
                    snapOverlay.dismiss()
                }
            case .ended:
                snapOverlay.dismiss()
                if let resolvedZone {
                    let rect = snapEngine.targetFrame(for: resolvedZone, in: monitor)
                    lock.withLock { $0.committedFrame = rect }
                }
            case .cancelled:
                snapOverlay.dismiss()
            }
        }
        lock.withLock { $0.tasks.append(task) }
    }

    func waitForUpdates() async {
        while true {
            let pending = lock.withLock { state -> [Task<Void, Never>] in
                let copy = state.tasks
                state.tasks.removeAll()
                return copy
            }
            if pending.isEmpty {
                break
            }
            for task in pending {
                await task.value
            }
        }
    }
}

private final class SC03DragGatedActionDispatcher: ActionDispatching, @unchecked Sendable {
    private let isDragging: @Sendable () -> Bool
    private let inner: any ActionDispatching

    init(
        isDragging: @escaping @Sendable () -> Bool,
        inner: any ActionDispatching
    ) {
        self.isDragging = isDragging
        self.inner = inner
    }

    func dispatch(_ action: ShortcutAction) {
        guard !isDragging() else { return }
        inner.dispatch(action)
    }
}

private final class SC03BridgeDispatcher: ActionDispatching, @unchecked Sendable {
    private let switcherController: SwitcherController
    private let setCommandModifier: @MainActor (Bool) -> Void
    private let recorder: E2ERecordingActionDispatcher
    private let lock = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

    init(
        switcherController: SwitcherController,
        setCommandModifier: @escaping @MainActor (Bool) -> Void,
        recorder: E2ERecordingActionDispatcher
    ) {
        self.switcherController = switcherController
        self.setCommandModifier = setCommandModifier
        self.recorder = recorder
    }

    func dispatch(_ action: ShortcutAction) {
        recorder.dispatch(action)
        let task = Task { @MainActor [switcherController, setCommandModifier] in
            switch action {
            case .showSwitcher, .showAppWindowsSwitcher:
                setCommandModifier(true)
                _ = switcherController.handleShortcutAction(action)
            default:
                break
            }
        }
        lock.withLock { $0.append(task) }
    }

    func waitForAllDispatches() async {
        while true {
            let pending = lock.withLock { tasks -> [Task<Void, Never>] in
                let copy = tasks
                tasks.removeAll()
                return copy
            }
            if pending.isEmpty {
                break
            }
            for task in pending {
                await task.value
            }
        }
    }
}

@MainActor
private final class SC05WorkspaceURLHandler: URLRouteHandling {
    private let setupLibrary: SavedSetupLibrary
    private let restoreEngine: WorkspaceRestoreEngine
    private let missingDisplayPolicyOverride: MissingDisplayPolicy?

    private(set) var handledRoutes: [OpenStageRoute] = []
    private var pendingRestoreTask: Task<WorkspaceRestoreResult, Error>?

    init(
        setupLibrary: SavedSetupLibrary,
        restoreEngine: WorkspaceRestoreEngine,
        missingDisplayPolicyOverride: MissingDisplayPolicy? = nil
    ) {
        self.setupLibrary = setupLibrary
        self.restoreEngine = restoreEngine
        self.missingDisplayPolicyOverride = missingDisplayPolicyOverride
    }

    func handle(_ route: OpenStageRoute) {
        handledRoutes.append(route)
        guard case let .restoreWorkspace(id, name) = route else { return }
        pendingRestoreTask = Task { @MainActor [setupLibrary, restoreEngine, missingDisplayPolicyOverride] in
            let setup: SavedSetupRecord?
            if let id {
                setup = setupLibrary.setup(id: id)
            } else if let name {
                setup = setupLibrary.setup(named: name)
            } else {
                setup = nil
            }
            guard let resolvedSetup = setup else {
                throw SavedSetupLibraryError.setupNotFound(id ?? UUID())
            }
            return try await restoreEngine.restore(
                resolvedSetup,
                missingDisplayPolicyOverride: missingDisplayPolicyOverride
            )
        }
    }

    func waitForRestore() async throws -> WorkspaceRestoreResult? {
        guard let task = pendingRestoreTask else { return nil }
        defer { pendingRestoreTask = nil }
        return try await task.value
    }
}
