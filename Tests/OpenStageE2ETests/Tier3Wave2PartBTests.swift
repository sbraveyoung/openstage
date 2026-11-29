import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 3 Cross-Feature Pairwise Tests (Wave 2 Part B: T3-PW-10, 11, 12, 14, 15)")
struct Tier3Wave2PartBTests {

    // MARK: - T3-PW-10: F12 × F13 (DefaultWindowMode / SnapEngine × WindowBehaviorRules & BentoLayoutSolver)

    @Test("T3-PW-10: F12×F13 .bentoBox stage skips .float window during auto-layout while explicit SnapEngine.targetFrame applies cleanly")
    func bentoAutoLayoutSkipsFloatWindowWhileManualSnapApplies() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW10-UUID",
            hardwareSerial: "SN-PW10",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true
        )
        let stageID = StageID()

        let w1 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 101,
            pid: 5101,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Floating Terminal",
            frame: CGRect(x: 200, y: 180, width: 640, height: 420),
            displayStableKey: monitor.stableKey
        )
        let w2 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 102,
            pid: 5102,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Browser",
            frame: CGRect(x: 40, y: 60, width: 800, height: 600),
            displayStableKey: monitor.stableKey
        )
        let w3 = E2ELayoutFixtures.makeLayoutCandidate(
            id: 103,
            pid: 5103,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Notes",
            frame: CGRect(x: 900, y: 60, width: 700, height: 500),
            displayStableKey: monitor.stableKey
        )

        let rules = WindowBehaviorRules(defaultMode: .bentoBox)
        rules.setWindowFloating(true, windowID: w1.windowID)

        let d1 = rules.evaluate(w1, stageMode: .bentoBox, displayStableKey: monitor.stableKey)
        let d2 = rules.evaluate(w2, stageMode: .bentoBox, displayStableKey: monitor.stableKey)
        let d3 = rules.evaluate(w3, stageMode: .bentoBox, displayStableKey: monitor.stableKey)

        #expect(d1.disposition == .float)
        #expect(d1.isTileEligible == false)
        #expect(d1.isSnapEligible == true)
        #expect(d2.disposition == .tile && d2.isTileEligible == true)
        #expect(d3.disposition == .tile && d3.isTileEligible == true)

        let eligibleWindows: [(windowID: WindowID, bundleID: String?)] = [w1, w2, w3]
            .filter { rules.evaluate($0, stageMode: .bentoBox, displayStableKey: monitor.stableKey).isTileEligible }
            .map { ($0.windowID, $0.bundleIdentifier) }
        #expect(eligibleWindows.map(\.windowID) == [w2.windowID, w3.windowID])

        // Verify BentoLayoutSolver lays out only eligible windows (w2, w3) and excludes floating w1.
        let dualPreset = try #require(
            TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.dualSplitPresetID })
        )
        let solver = BentoLayoutSolver()
        var paneStates = solver.initialPaneStates(for: dualPreset)
        solver.reconcileWindows(eligibleWindows, preset: dualPreset, paneStates: &paneStates)
        let solvedBento = solver.solve(
            preset: dualPreset,
            in: monitor.safeAreaFrame,
            gap: 8.0,
            paneStates: paneStates
        )

        let bentoWindowIDs = Set(solvedBento.windowMutations.map(\.windowID))
        #expect(bentoWindowIDs == Set([w2.windowID, w3.windowID]))
        #expect(!bentoWindowIDs.contains(w1.windowID))

        // Verify AutoBSPPlanner with WindowBehaviorRules also excludes w1.
        let planner = AutoBSPPlanner()
        let emptyTree = TileTreeRoot(stageID: stageID, displayStableKey: monitor.stableKey, root: nil)
        let reconciledTree = planner.reconcile(
            existing: emptyTree,
            candidates: [w1, w2, w3],
            eligibility: rules,
            stageMode: .bentoBox,
            safeArea: monitor.safeAreaFrame,
            gap: 8.0
        )
        let bspIDs = Set(reconciledTree.root?.allWindowIDs ?? [])
        #expect(bspIDs == Set([w2.windowID, w3.windowID]))
        #expect(!bspIDs.contains(w1.windowID))

        // Explicit manual 16-zone SnapEngine snap still computes and applies cleanly to floating w1.
        let snapEngine = SnapEngine()
        let leftHalfFrame = snapEngine.targetFrame(for: .leftHalf, in: monitor)
        #expect(leftHalfFrame == CGRect(x: 0, y: 25, width: 960, height: 1015))

        let applier = E2EGatedWindowFrameApplier()
        _ = try await applier.applyBatchFrames(solvedBento.windowMutations)
        let snapResult = try await applier.applyFrame(leftHalfFrame, to: w1.windowID, animated: false)

        #expect(snapResult.succeeded == true)
        #expect(applier.latestFramesByWindow[w1.windowID] == leftHalfFrame)
        #expect(applier.latestFramesByWindow[w2.windowID] != nil)
        #expect(applier.latestFramesByWindow[w3.windowID] != nil)
    }

    // MARK: - T3-PW-11: F11 × F12 (StageManager × NativeTabGroupController & DefaultWindowMode)

    @Test("T3-PW-11: F11×F12 NativeTabGroup state & active tab Z-order survive switch from .native Stage A to .tabbedLayout Stage B and back")
    @MainActor
    func stageSwitchPreservesNativeTabGroupAndRestoresActiveTab() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw11")
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_010_000)
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW11-UUID",
            hardwareSerial: "SN-PW11",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 201,
            pid: 6201,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Tab 1",
            frame: CGRect(x: 120, y: 100, width: 900, height: 640),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 202,
            pid: 6202,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Tab 2",
            frame: CGRect(x: 120, y: 100, width: 900, height: 640),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 203,
            pid: 6203,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Stage B Doc",
            frame: CGRect(x: 80, y: 80, width: 1000, height: 700),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        fakeSkyLight.configure { state in
            state.windowSpaces[w1.windowID] = [1]
            state.windowSpaces[w2.windowID] = [1]
            state.windowSpaces[w3.windowID] = [1]
        }

        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        let stashLock = E2EInMemoryFileLock()
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: stashLock,
            now: { fixedDate }
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { fixedDate })
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver(),
            now: { fixedDate }
        )
        let desktopExposure = E2EFakeDesktopExposureProvider(initialState: .none)
        let windowTracker = E2EFakeWindowTracker(windows: [w1, w2, w3], focusedWindowID: w2.windowID)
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
            now: { fixedDate }
        )
        try await stageManager.bootstrap()

        let stageA = try #require(stageManager.stages.first)
        try stageManager.renameStage(id: stageA.id, name: "Stage A")
        try stageManager.setStageMode(id: stageA.id, mode: .native)
        let stageB = try await stageManager.createStage(
            name: "Stage B",
            mode: .tabbedLayout,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )

        try await stageManager.assignWindow(w1.windowID, toStageID: stageA.id, atZIndex: 0)
        try await stageManager.assignWindow(w2.windowID, toStageID: stageA.id, atZIndex: 1)
        try await stageManager.assignWindow(w3.windowID, toStageID: stageB.id, atZIndex: 0)

        // Build floating NativeTabGroup in Stage A (.native) with w2 as active tab.
        let groupFrame = CGRect(x: 120, y: 100, width: 900, height: 640)
        let tabController = NativeTabGroupController()
        let createdGroup = try tabController.createGroup(
            windowIDs: [w1.windowID, w2.windowID],
            frame: groupFrame,
            displayStableKey: monitor.stableKey,
            activeWindowID: w2.windowID
        )
        let initialSync = try await tabController.applyGroupFrame(
            createdGroup.id,
            to: groupFrame,
            displayStableKey: monitor.stableKey,
            animated: false,
            using: applier
        )
        #expect(initialSync.activeWindowID == w2.windowID)
        #expect(initialSync.inactiveWindowIDs == [w1.windowID])
        #expect(applier.focusedWindows.last == w2.windowID)

        // Switch to Stage B (.tabbedLayout): Stage A tab group windows are stashed off user space.
        let toBResult = try await stageManager.switchToStage(stageB.id, reason: .userAction)
        guard case .switched = toBResult else {
            Issue.record("Expected .switched to Stage B, got \(toBResult)")
            return
        }
        #expect(stageManager.activeStageID == stageB.id)
        #expect(stageManager.activeStage?.mode == .tabbedLayout)

        let skyLightDuringB = fakeSkyLight.snapshot()
        #expect(skyLightDuringB.windowSpaces[w1.windowID] != [1])
        #expect(skyLightDuringB.windowSpaces[w2.windowID] != [1])
        #expect(skyLightDuringB.windowSpaces[w3.windowID] == [1])

        // NativeTabGroupController retains Stage A group metadata while Stage A is stashed.
        let persistedGroupDuringB = try #require(tabController.group(id: createdGroup.id))
        #expect(persistedGroupDuringB.windowIDs == [w1.windowID, w2.windowID])
        #expect(persistedGroupDuringB.activeWindowID == w2.windowID)
        #expect(persistedGroupDuringB.frame == groupFrame)

        // Switch back to Stage A (.native): w1 & w2 return to user space and w2 is restored as active tab + focus.
        applier.clear()
        windowTracker.setWindows([w1, w2, w3], focusedWindowID: w3.windowID, emitSnapshot: false)

        let backToAResult = try await stageManager.switchToStage(stageA.id, reason: .userAction)
        guard case let .switched(summary) = backToAResult else {
            Issue.record("Expected .switched back to Stage A, got \(backToAResult)")
            return
        }
        #expect(stageManager.activeStageID == stageA.id)
        #expect(stageManager.activeStage?.mode == .native)
        #expect(summary.restoredWindowCount == 2)
        #expect(summary.focusedWindowID == w2.windowID)

        let skyLightBackInA = fakeSkyLight.snapshot()
        #expect(skyLightBackInA.windowSpaces[w1.windowID] == [1])
        #expect(skyLightBackInA.windowSpaces[w2.windowID] == [1])
        #expect(skyLightBackInA.windowSpaces[w3.windowID] != [1])

        // Verify restoration Z-order places w1 behind w2 (active tab frontmost) and re-sync tab group.
        let restoredGroup = try #require(tabController.group(id: createdGroup.id))
        let activeTabID = try #require(restoredGroup.activeWindowID)
        #expect(activeTabID == w2.windowID)
        #expect(applier.raisedWindows == [w1.windowID, w2.windowID])
        #expect(applier.focusedWindows.last == w2.windowID)

        let resync = try await tabController.applyGroupFrame(
            restoredGroup.id,
            to: restoredGroup.frame,
            displayStableKey: monitor.stableKey,
            animated: false,
            using: applier
        )
        #expect(resync.activeWindowID == w2.windowID)
        #expect(applier.latestFramesByWindow[w1.windowID] == groupFrame)
        #expect(applier.latestFramesByWindow[w2.windowID] == groupFrame)
    }

    // MARK: - T3-PW-12: F05 × F13 (MonitorManager / DisplaySpacingConfiguration × BentoLayoutSolver & PresetPaneTabOverlayController)

    @Test("T3-PW-12: F05×F13 DisplaySpacingConfiguration (40px menu + 60px Dock + 12px gaps) produces exact safeArea Bento frames and aligned PresetPaneTabOverlay models")
    @MainActor
    func displaySpacingConfigAlignsBentoPanesAndTabOverlay() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw12")
        defer { workspace.cleanup() }

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        try spacingConfig.setDefaultRule(
            DisplaySpacingRule(outerInsets: .uniform(12), innerGap: 12)
        )

        // 1920x1080 display with 40px top menu bar (1080 - (60 + 980)) and 60px bottom Dock (visibleFrame.minY = 60).
        let rawDisplay = RawDisplayInfo(
            displayID: 1,
            localizedName: "Studio Primary",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 1920, height: 980),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let screenReader = E2EFakeDisplayScreenReader(displays: [rawDisplay])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(displayUUID: "D1-PW12-UUID", hardwareSerial: "SN-D1-PW12", vendorID: 0x0610, modelID: 0x1001)
        ])

        let monitorManager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()

        let monitor = try #require(monitorManager.monitor(for: CGDirectDisplayID(1)))
        // CG visibleFrame = (x: 0, y: 40, w: 1920, h: 980); minus 12px outerInsets => (x: 12, y: 52, w: 1896, h: 956).
        let expectedSafeArea = CGRect(x: 12, y: 52, width: 1896, height: 956)
        #expect(monitor.safeAreaFrame == expectedSafeArea)
        #expect(monitor.spacingRule.innerGap == 12)

        let presetStore = TabbedLayoutPresetStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            seedBuiltIns: true
        )
        let trioPreset = try #require(presetStore.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID))
        #expect(trioPreset.isLockedStructure == false)
        #expect(trioPreset.rootNode.paneCount == 3)

        let solver = BentoLayoutSolver(defaultTabBarHeight: 28.0)
        var paneStates = solver.initialPaneStates(for: trioPreset)
        solver.reconcileWindows(
            [
                (WindowID(301), "com.apple.Terminal"),
                (WindowID(302), "com.apple.Safari"),
                (WindowID(303), "com.apple.TextEdit"),
            ],
            preset: trioPreset,
            paneStates: &paneStates
        )

        let (effectiveSafeArea, innerGap) = LayoutGeometry.effectiveSafeArea(for: monitor)
        #expect(effectiveSafeArea == expectedSafeArea)
        #expect(innerGap == 12)

        let solved = solver.solve(
            preset: trioPreset,
            in: effectiveSafeArea,
            gap: innerGap,
            paneStates: paneStates
        )
        #expect(solved.panes.count == 3)
        #expect(solved.isLockedStructure == false)

        for pane in solved.panes {
            #expect(pane.frame.minX >= effectiveSafeArea.minX - 0.001)
            #expect(pane.frame.minY >= effectiveSafeArea.minY - 0.001)
            #expect(pane.frame.maxX <= effectiveSafeArea.maxX + 0.001)
            #expect(pane.frame.maxY <= effectiveSafeArea.maxY + 0.001)
        }

        let leftPane = solved.panes[0]
        let topRightPane = solved.panes[1]
        let bottomRightPane = solved.panes[2]

        // Exact 12px horizontal gap between left pane and right column panes, and 12px vertical gap between right panes.
        #expect(abs((topRightPane.frame.minX - leftPane.frame.maxX) - 12.0) < 0.001)
        #expect(abs((bottomRightPane.frame.minX - leftPane.frame.maxX) - 12.0) < 0.001)
        #expect(abs((bottomRightPane.frame.minY - topRightPane.frame.maxY) - 12.0) < 0.001)

        // PresetPaneTabOverlayController aligns floating glass tab strips to each pane's top edge in AppKit coordinates.
        let overlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }

        overlay.show(
            layout: solved,
            windowTitles: [
                WindowID(301): "Workspace",
                WindowID(302): "Reference",
                WindowID(303): "Terminal",
            ],
            primaryDisplayHeight: monitor.frame.height
        )

        #expect(overlay.isShowing == true)
        #expect(overlay.activePanels.count == 3)
        #expect(overlay.activeModels.count == 3)

        for pane in solved.panes {
            let model = try #require(overlay.activeModels[pane.id])
            let panel = try #require(overlay.activePanels[pane.id])
            #expect(model.cgTabBarFrame.minX == pane.frame.minX)
            #expect(model.cgTabBarFrame.minY == pane.frame.minY)
            #expect(model.cgTabBarFrame.width == pane.frame.width)
            #expect(model.isLockedStructure == false)
            let expectedAppKitRect = SafeAreaCalculator.toAppKitCoordinates(
                model.cgTabBarFrame,
                primaryDisplayHeight: monitor.frame.height
            )
            #expect(model.appKitTabBarFrame == expectedAppKitRect)
            #expect(panel.frame == expectedAppKitRect)
        }
    }

    // MARK: - T3-PW-14: F10 × F12 (TitleBarDragDetector / DragInteractionCoordinator × SnapEngine & SnapOverlayController)

    @Test("T3-PW-14: F10×F12 Titlebar drag into .topRightQuarter updates SnapOverlayController, suppresses TipTap noise, and commits exact quarter frame")
    @MainActor
    func titlebarDragSnapZoneSuppressesTipTapNoiseAndCommitsQuarterFrame() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW14-UUID",
            hardwareSerial: "SN-PW14",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 900,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true
        )

        let windowID = WindowID(701)
        let candidate = DraggedWindowCandidate(
            windowID: windowID.rawValue,
            frame: CGRect(x: 200, y: 120, width: 700, height: 500),
            titleBarHeight: 38
        )

        let hitTester = E2EFakeWindowHitTester(windows: [candidate])
        let dragDetector = TitleBarDragDetector(hitTester: hitTester)
        let desktopExposure = E2EFakeDesktopExposureProvider(initialState: .none)
        let screenBounds = E2EFakeScreenBoundsProvider(frames: [monitor.frame])
        let dragCoordinator = DragInteractionCoordinator(
            detector: dragDetector,
            desktopExposure: desktopExposure,
            screenBoundsProvider: screenBounds
        )

        let snapEngine = SnapEngine()
        let snapOverlay = SnapOverlayController(
            snapEngine: snapEngine,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { snapOverlay.dismiss() }

        let applier = E2EGatedWindowFrameApplier()
        let recordedEvents = OSAllocatedUnfairLock<[DragInteractionEvent]>(initialState: [])
        let committedTargetLock = OSAllocatedUnfairLock<CGRect?>(initialState: nil)

        let listenerToken = dragCoordinator.addListener { event in
            recordedEvents.withLock { $0.append(event) }
            let resolvedZone = snapEngine.resolveZone(
                atCGPoint: event.location,
                in: monitor,
                modifiers: SnapHitModifiers(shortcutModifiers: event.modifiers)
            )
            MainActor.assumeIsolated {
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
                        let frame = snapEngine.targetFrame(for: resolvedZone, in: monitor)
                        committedTargetLock.withLock { $0 = frame }
                    }
                case .cancelled:
                    snapOverlay.dismiss()
                }
            }
        }
        defer { dragCoordinator.removeListener(listenerToken) }

        // Wire RawTrackpadGestureMonitor gated by active drag state so TipTap noise during drag never fires.
        let frameProvider = E2EFakeMultitouchFrameProvider()
        let rawActionSink = E2ERecordingActionDispatcher()
        let dragGatedSink = DragGatedActionDispatcher(
            isDragging: { dragCoordinator.isDragging },
            inner: rawActionSink
        )
        let gestureMonitor = RawTrackpadGestureMonitor(
            frameProvider: frameProvider,
            actionDispatcher: dragGatedSink,
            thresholds: TrackpadRecognitionThresholds(),
            bindings: [
                TrackpadGestureBinding(gesture: .tipTapLeft, action: .snapLeftHalf),
                TrackpadGestureBinding(gesture: .tipTapRight, action: .snapRightHalf),
            ]
        )
        let recognizedGestures = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])
        gestureMonitor.setGestureObserver { gesture in
            recognizedGestures.withLock { $0.append(gesture) }
        }
        try gestureMonitor.start()
        defer { gestureMonitor.stop() }

        // 1. Begin titlebar drag and move into top-right quarter SnapZone.
        let downEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseDown,
            location: CGPoint(x: 450, y: 136)
        )
        #expect(downEvent == nil)
        #expect(dragCoordinator.isDragging == false)

        let beganEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseDragged,
            location: CGPoint(x: 720, y: 120)
        )
        #expect(beganEvent?.kind == .began)
        #expect(dragCoordinator.isDragging == true)

        let topRightPoint = CGPoint(x: 1425, y: 15)
        let movedEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseDragged,
            location: topRightPoint
        )
        #expect(movedEvent?.kind == .moved)
        #expect(movedEvent?.edgeProximity == .topRight)
        #expect(snapOverlay.isShowing == true)
        #expect(snapOverlay.activeModel?.zone == .topRightQuarter)

        // 2. Inject TipTap edge touch noise + corner palm contact mid-drag -> must be suppressed with 0 misfires.
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.00,
                contacts: [
                    MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.96, y: 0.05), size: 1.8),
                ]
            )
        )
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.03, // < tipTapMinBaseDwell (0.09s)
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.96, y: 0.05), size: 1.8),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.85, y: 0.50), size: 0.7),
                ]
            )
        )
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.06,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.96, y: 0.05), size: 1.8),
                    MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.85, y: 0.50), size: 0.7),
                ]
            )
        )
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.09,
                contacts: [
                    MultitouchContact(id: 1, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.96, y: 0.05), size: 1.8),
                ]
            )
        )

        #expect(recognizedGestures.withLock { $0.isEmpty } == true)
        #expect(rawActionSink.dispatchedActions.isEmpty == true)
        #expect(dragCoordinator.isDragging == true)
        #expect(snapOverlay.activeModel?.zone == .topRightQuarter)

        // 3. Release mouse to commit exact top-right quarter frame.
        let endedEvent = dragCoordinator.processPointerEvent(
            kind: .leftMouseUp,
            location: topRightPoint
        )
        #expect(endedEvent?.kind == .ended)
        #expect(dragCoordinator.isDragging == false)
        #expect(snapOverlay.isShowing == false)

        let expectedQuarter = snapEngine.targetFrame(for: .topRightQuarter, in: monitor)
        #expect(expectedQuarter == CGRect(x: 720, y: 25, width: 720, height: 437.5))

        let targetFrame = try #require(committedTargetLock.withLock { $0 })
        #expect(targetFrame == expectedQuarter)

        _ = try await applier.applyFrame(targetFrame, to: windowID, animated: false)
        #expect(applier.latestFramesByWindow[windowID] == expectedQuarter)
        #expect(rawActionSink.dispatchedActions.isEmpty == true)
    }

    // MARK: - T3-PW-15: F09 × F11 (ShortcutSuperkey / HotkeyRouter × StageManager & StagesBarController)

    @Test("T3-PW-15: F09×F11 HotkeyRouter superkey chords dispatch .nextStage & .moveFocusedWindowToNextStage, updating StageManager and StagesBarController viewModel")
    @MainActor
    func hotkeyRouterSuperkeyDrivesStageManagerAndStagesBarViewModel() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw15")
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_020_000)
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW15-UUID",
            hardwareSerial: "SN-PW15",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 401,
            pid: 7401,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 402,
            pid: 7402,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 403,
            pid: 7403,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Notes",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        fakeSkyLight.configure { state in
            state.windowSpaces[w1.windowID] = [1]
            state.windowSpaces[w2.windowID] = [1]
            state.windowSpaces[w3.windowID] = [1]
        }

        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        let stashLock = E2EInMemoryFileLock()
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: stashLock,
            now: { fixedDate }
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { fixedDate })
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: E2EFakeNativeSpaceObserver(),
            now: { fixedDate }
        )
        let desktopExposure = E2EFakeDesktopExposureProvider(initialState: .none)
        let windowTracker = E2EFakeWindowTracker(windows: [w1, w2, w3], focusedWindowID: w1.windowID)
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
            now: { fixedDate }
        )
        try await stageManager.bootstrap()

        let stage1 = try #require(stageManager.stages.first)
        try stageManager.renameStage(id: stage1.id, name: "Work")
        let stage2 = try await stageManager.createStage(
            name: "Chat",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(w1.windowID, toStageID: stage1.id, atZIndex: 0)
        try await stageManager.assignWindow(w2.windowID, toStageID: stage1.id, atZIndex: 1)
        try await stageManager.assignWindow(w3.windowID, toStageID: stage2.id, atZIndex: 0)

        let stagesBar = StagesBarController(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            desktopExposure: desktopExposure,
            thumbnailProvider: E2EFakeStagesBarThumbnailProvider(),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { stagesBar.teardown() }
        stagesBar.rebuildCards()

        #expect(stagesBar.viewModel.cards.count == 2)
        #expect(stagesBar.viewModel.cards[0].id == stage1.id)
        #expect(stagesBar.viewModel.cards[0].isActive == true)
        #expect(stagesBar.viewModel.cards[0].windows.count == 2)
        #expect(stagesBar.viewModel.cards[1].id == stage2.id)
        #expect(stagesBar.viewModel.cards[1].isActive == false)
        #expect(stagesBar.viewModel.cards[1].windows.count == 1)

        // Wire HotkeyRouter + ShortcutSuperkey -> StageManager actions.
        let bridgeDispatcher = StageHotkeyBridgeDispatcher(
            stageManager: stageManager,
            windowTracker: windowTracker
        )
        let superkey = ShortcutSuperkey(
            config: ShortcutSuperkeyConfig(isEnabled: true, preset: .controlOption)
        )
        let nextStageCombo = superkey.combo(keyCode: UInt16(kVK_RightArrow))
        let moveNextCombo = superkey.combo(keyCode: UInt16(kVK_ANSI_M))

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault, superkey: superkey.config),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            superkey: superkey,
            actionDispatcher: bridgeDispatcher
        )
        router.bind(nextStageCombo, to: .nextStage)
        router.bind(moveNextCombo, to: .moveFocusedWindowToNextStage)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // 1. Trigger .nextStage via superkey chord on EventTap -> active stage becomes stage2 ("Chat").
        #expect(
            eventTapManager.emit(
                EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.control, .option])
            ) == .passThrough
        )
        #expect(superkey.isActive == true)
        #expect(
            eventTapManager.emit(
                EventTapEventSnapshot(
                    kind: .keyDown,
                    keyCode: UInt16(kVK_RightArrow),
                    modifiers: [.control, .option]
                )
            ) == .consume
        )
        _ = eventTapManager.emit(
            EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [])
        )

        await bridgeDispatcher.waitForAllDispatches()
        try await waitUntil(timeout: .seconds(2)) {
            stagesBar.viewModel.cards.first(where: { $0.id == stage2.id })?.isActive == true
        }

        #expect(bridgeDispatcher.dispatchedActions == [.nextStage])
        #expect(stageManager.activeStageID == stage2.id)
        #expect(stagesBar.viewModel.cards[0].isActive == false)
        #expect(stagesBar.viewModel.cards[0].windows.count == 2)
        #expect(stagesBar.viewModel.cards[1].isActive == true)
        #expect(stagesBar.viewModel.cards[1].windows.count == 1)

        // 2. Focus w3 in stage2 and trigger .moveFocusedWindowToNextStage -> moves w3 to stage1 ("Work").
        windowTracker.setWindows([w1, w2, w3], focusedWindowID: w3.windowID, emitSnapshot: false)
        #expect(
            eventTapManager.emit(
                EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.control, .option])
            ) == .passThrough
        )
        #expect(
            eventTapManager.emit(
                EventTapEventSnapshot(
                    kind: .keyDown,
                    keyCode: UInt16(kVK_ANSI_M),
                    modifiers: [.control, .option]
                )
            ) == .consume
        )
        _ = eventTapManager.emit(
            EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [])
        )

        await bridgeDispatcher.waitForAllDispatches()
        try await waitUntil(timeout: .seconds(2)) {
            stagesBar.viewModel.cards.first(where: { $0.id == stage1.id })?.windows.count == 3
                && stagesBar.viewModel.cards.first(where: { $0.id == stage2.id })?.windows.count == 0
        }

        #expect(bridgeDispatcher.dispatchedActions == [.nextStage, .moveFocusedWindowToNextStage])
        #expect(stageManager.activeStageID == stage2.id)
        #expect(stageManager.stageContaining(windowID: w3.windowID)?.id == stage1.id)
        #expect(stagesBar.viewModel.cards[0].windows.count == 3)
        #expect(stagesBar.viewModel.cards[1].windows.count == 0)
        #expect(stagesBar.viewModel.cards[1].isActive == true)
    }

    // MARK: - Helpers

    @MainActor
    private func waitUntil(
        timeout: Duration,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class DragGatedActionDispatcher: ActionDispatching, @unchecked Sendable {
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
        if isDragging() {
            return
        }
        inner.dispatch(action)
    }
}

private final class StageHotkeyBridgeDispatcher: ActionDispatching, @unchecked Sendable {
    private let stageManager: StageManager
    private let windowTracker: E2EFakeWindowTracker
    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    private struct State {
        var dispatched: [ShortcutAction] = []
        var tasks: [Task<Void, Never>] = []
    }

    init(stageManager: StageManager, windowTracker: E2EFakeWindowTracker) {
        self.stageManager = stageManager
        self.windowTracker = windowTracker
    }

    var dispatchedActions: [ShortcutAction] {
        lock.withLock { $0.dispatched }
    }

    func dispatch(_ action: ShortcutAction) {
        let task = Task { @MainActor [stageManager, windowTracker] in
            switch action {
            case .nextStage:
                _ = try? await stageManager.switchToNextStage(reason: .shortcut)
            case .previousStage:
                _ = try? await stageManager.switchToPreviousStage(reason: .shortcut)
            case .moveFocusedWindowToNextStage:
                let stages = stageManager.stages
                guard let activeID = stageManager.activeStageID,
                      let activeIdx = stages.firstIndex(where: { $0.id == activeID }),
                      stages.count > 1,
                      let focusedWID = windowTracker.focusedWindowID
                        ?? stages[activeIdx].focusedWindowID
                        ?? stages[activeIdx].windows.last else {
                    return
                }
                let nextStageID = stages[(activeIdx + 1) % stages.count].id
                try? await stageManager.moveWindow(focusedWID, toStageID: nextStageID)
            default:
                break
            }
        }
        lock.withLock { state in
            state.dispatched.append(action)
            state.tasks.append(task)
        }
    }

    func waitForAllDispatches() async {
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
