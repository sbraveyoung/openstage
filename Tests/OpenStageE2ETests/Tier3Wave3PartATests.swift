import AppKit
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

@Suite("Tier 3 Cross-Feature Pairwise Tests (Wave 3 Part A: T3-PW-16..20)")
struct Tier3Wave3PartATests {

    // MARK: - T3-PW-16: F11 × F15 (StageManager × SnapWheelController & SwitcherController)

    @Test("T3-PW-16: F11×F15 SwitcherController activates inactive Stage B & focuses w4, then SnapWheel .moveFocusedWindowToNextStage moves w4 to Stage C")
    @MainActor
    func switcherStageSwitchThenSnapWheelMovesFocusedWindowToNextStage() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW16-UUID",
            hardwareSerial: "SN-PW16",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1601,
            pid: 8601,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Stage A Shell",
            frame: CGRect(x: 40, y: 60, width: 820, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1602,
            pid: 8602,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Stage A Browser",
            frame: CGRect(x: 880, y: 60, width: 820, height: 600),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1603,
            pid: 8603,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Stage B Notes",
            frame: CGRect(x: 80, y: 80, width: 760, height: 540),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1604,
            pid: 8604,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "Target Workspace Window",
            frame: CGRect(x: 160, y: 100, width: 1120, height: 740),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w5 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1605,
            pid: 8605,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Stage C Scratchpad",
            frame: CGRect(x: 220, y: 120, width: 700, height: 500),
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )

        let harness = E2EM5Harness(
            prefix: "t3pw16",
            monitors: [monitor],
            initialWindows: [w1, w2, w3, w4, w5],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            for wid in [w1.windowID, w2.windowID, w3.windowID, w4.windowID, w5.windowID] {
                state.windowSpaces[wid] = [1]
            }
        }

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: stageA.id, name: "Stage A")
        let stageB = try await harness.stageManager.createStage(
            name: "Stage B",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        let stageC = try await harness.stageManager.createStage(
            name: "Stage C",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )

        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stageA.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stageA.id, atZIndex: 1)
        try await harness.stageManager.assignWindow(w3.windowID, toStageID: stageB.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w4.windowID, toStageID: stageB.id, atZIndex: 1)
        try await harness.stageManager.assignWindow(w5.windowID, toStageID: stageC.id, atZIndex: 0)

        #expect(harness.stageManager.activeStageID == stageA.id)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w4.windowID] != [1])

        // 1. Open SwitcherController (⌘Tab, grouped by Stage), select w4 in inactive Stage B, and commit.
        let w4Thumb = E2ETestImages.makeSolidCGImage(width: 8, height: 6, red: 40, green: 140, blue: 220)
        harness.screenCaptureProvider.setImage(w4Thumb, for: w4.windowID)
        harness.setCurrentModifiers([.command])

        #expect(harness.switcherController.groupingMode == .byStage)
        #expect(harness.switcherController.handleShortcutAction(.showSwitcher) == true)
        #expect(harness.switcherController.isShowing == true)
        #expect(harness.switcherController.groups.count == 3)

        let stageBGroup = try #require(
            harness.switcherController.groups.first(where: { $0.stageID == stageB.id })
        )
        #expect(stageBGroup.isActiveStage == false)
        #expect(stageBGroup.items.contains(where: { $0.windowID == w4.windowID }))

        await harness.switcherController.waitForPendingThumbnails()
        #expect(harness.switcherController.thumbnails[w4.windowID] != nil)

        harness.switcherController.selectWindow(w4.windowID, interactive: true)
        #expect(harness.switcherController.selectedWindowID == w4.windowID)

        let committedWindowID = await harness.switcherController.commitSelection()
        #expect(committedWindowID == w4.windowID)
        #expect(harness.switcherController.isShowing == false)

        // StageManager switched to Stage B, un-stashed w3/w4, stashed Stage A, and focused w4.
        #expect(harness.stageManager.activeStageID == stageB.id)
        #expect(harness.applier.focusedWindows.last == w4.windowID)
        let skyLightAfterSwitch = harness.fakeBridge.snapshot()
        #expect(skyLightAfterSwitch.windowSpaces[w4.windowID] == [1])
        #expect(skyLightAfterSwitch.windowSpaces[w3.windowID] == [1])
        #expect(skyLightAfterSwitch.windowSpaces[w1.windowID] != [1])

        harness.windowTracker.setWindows(
            [w1, w2, w3, w4, w5],
            focusedWindowID: w4.windowID,
            emitSnapshot: false
        )

        // 2. Customize SnapWheel sector 0 to .shortcut(.moveFocusedWindowToNextStage) via SnapWheelEditorViewModel.
        let sector0 = try #require(harness.snapWheelEditorViewModel.draft.sectors.first)
        harness.snapWheelEditorViewModel.updateSector(
            id: sector0.id,
            label: "Move to Next Stage",
            action: .shortcut(.moveFocusedWindowToNextStage)
        )
        #expect(harness.snapWheelEditorViewModel.validate() == true)
        try harness.snapWheelEditorViewModel.save()

        let stageBridgeDispatcher = PW16StageBridgeDispatcher(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            recorder: harness.actionDispatcher
        )
        let executor = LiveSnapWheelActionExecutor(
            snapEngine: harness.snapEngine,
            windowAccessibility: harness.applier,
            actionDispatcher: stageBridgeDispatcher,
            presetStore: harness.presetStore
        )
        let wheelController = SnapWheelController(
            configStore: harness.snapWheelConfigStore,
            snapEngine: harness.snapEngine,
            snapOverlayController: harness.snapOverlayController,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            hapticTicker: harness.hapticTicker,
            actionExecutor: executor,
            windowTracker: harness.windowTracker,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { harness.wheelUptime }
        )
        defer { wheelController.teardown() }

        #expect(
            wheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                monitor: monitor,
                targetWindowID: w4.windowID
            ) == true
        )
        #expect(wheelController.isShowing == true)
        #expect(wheelController.targetWindowID == w4.windowID)

        // Move into inner sector 0 (12 o'clock: dx = 0, dy = +50 inside deadZone=28..innerRing=72) and commit.
        wheelController.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 50))
        #expect(wheelController.selectionState.activeInnerIndex == 0)

        let wheelOutcome = await wheelController.commitSelection()
        #expect(
            wheelOutcome == .execute(
                .shortcut(.moveFocusedWindowToNextStage),
                sectorLabel: "Move to Next Stage"
            )
        )
        #expect(wheelController.isShowing == false)

        await stageBridgeDispatcher.waitForAllDispatches()

        // w4 moved from active Stage B to Stage C and was stashed off the active user space.
        #expect(harness.actionDispatcher.dispatchedActions == [.moveFocusedWindowToNextStage])
        #expect(harness.stageManager.activeStageID == stageB.id)
        #expect(harness.stageManager.stageContaining(windowID: w4.windowID)?.id == stageC.id)
        #expect(harness.stageManager.stage(for: stageB.id)?.windows == [w3.windowID])
        #expect(harness.stageManager.stage(for: stageC.id)?.windows.contains(w4.windowID) == true)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w4.windowID] != [1])
    }

    // MARK: - T3-PW-17: F09 × F15 (EventTapThread / HotkeyRouter × SwitcherController & SnapWheelController)

    @Test("T3-PW-17: F09×F15 HotkeyRouter intercepts ⌘Tab for Switcher, modal keys stay consumed without app leak, Esc dismisses, and normal hotkeys resume")
    @MainActor
    func hotkeyRouterModalSwitcherInterceptionAndImmediateResume() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW17-UUID",
            hardwareSerial: "SN-PW17",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1701,
            pid: 8701,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "API Reference",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1702,
            pid: 8702,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build Server",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1703,
            pid: 8703,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Release Notes",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )

        let harness = E2EM5Harness(
            prefix: "t3pw17",
            monitors: [monitor],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces[w1.windowID] = [1]
            state.windowSpaces[w2.windowID] = [1]
            state.windowSpaces[w3.windowID] = [1]
        }
        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage1.id, atZIndex: 1)
        try await harness.stageManager.assignWindow(w3.windowID, toStageID: stage1.id, atZIndex: 2)

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true,
        ])
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: symbolicDriver,
            observeAppTermination: false
        )

        let routerBridge = PW17RouterBridgeDispatcher(
            switcherController: harness.switcherController,
            snapWheelController: harness.snapWheelController,
            monitor: monitor,
            focusedWindowProvider: { harness.windowTracker.focusedWindowID },
            setCommandModifier: { isCmd in
                harness.setCurrentModifiers(isCmd ? [.command] : [])
            },
            recorder: harness.actionDispatcher
        )

        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: routerBridge
        )
        let snapLeftCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.control, .option])
        let showWheelCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_Space), modifiers: [.option])
        router.bind(snapLeftCombo, to: .snapLeftHalf)
        router.bind(showWheelCombo, to: .showSnapWheel)

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        #expect(router.isStarted == true)
        #expect(router.isSwitcherInterceptionEnabled == true)
        #expect(eventTapManager.isRunning == true)
        #expect(symbolicDriver.currentState(.commandTabForward) == false)
        #expect(symbolicDriver.currentState(.commandBacktick) == false)

        // 1. Press ⌘Tab -> EventTap intercepts and opens SwitcherController without leaking to system/app.
        let cmdTabDisposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_Tab),
                modifiers: [.command]
            )
        )
        #expect(cmdTabDisposition == .consume)

        await routerBridge.waitForAllDispatches()
        #expect(harness.actionDispatcher.dispatchedActions == [.showSwitcher])
        #expect(harness.switcherController.isShowing == true)
        #expect(harness.switcherInputMonitor.isRunning == true)

        // 2. While Switcher is open, modal navigation and fuzzy search keys go to Switcher (0 passthrough).
        var leakedToUnderlyingAppCount = 0

        if !harness.switcherInputMonitor.emitKeyDown(.right) {
            leakedToUnderlyingAppCount += 1
        }
        #expect(harness.switcherController.isInteractiveMode == true)

        for ch in ["t", "e", "r", "m"] {
            if !harness.switcherInputMonitor.emitKeyDown(.character(ch)) {
                leakedToUnderlyingAppCount += 1
            }
        }
        #expect(leakedToUnderlyingAppCount == 0)
        #expect(harness.switcherController.searchQuery == "term")
        #expect(harness.switcherController.flattenedItems.first?.windowID == w2.windowID)
        #expect(harness.switcherController.selectedWindowID == w2.windowID)

        // 3. Press Esc -> Switcher dismisses cleanly and stops modal input monitor.
        let escConsumed = harness.switcherInputMonitor.emitKeyDown(.escape)
        #expect(escConsumed == true)
        #expect(harness.switcherController.isShowing == false)
        #expect(harness.switcherInputMonitor.isRunning == false)

        // 4. Normal HotkeyRouter routing & ordinary app key passthrough resume immediately.
        let plainKeyDisposition = eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_A), modifiers: [])
        )
        #expect(plainKeyDisposition == .passThrough)

        let snapDisposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_L),
                modifiers: [.control, .option]
            )
        )
        #expect(snapDisposition == .consume)

        let wheelDisposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_Space),
                modifiers: [.option]
            )
        )
        #expect(wheelDisposition == .consume)

        await routerBridge.waitForAllDispatches()
        #expect(harness.actionDispatcher.dispatchedActions == [.showSwitcher, .snapLeftHalf, .showSnapWheel])
        #expect(harness.snapWheelController.isShowing == true)

        harness.snapWheelController.dismiss()
        #expect(harness.snapWheelController.isShowing == false)

        router.stop()
        #expect(symbolicDriver.currentState(.commandTabForward) == true)
        #expect(symbolicDriver.currentState(.commandBacktick) == true)
    }

    // MARK: - T3-PW-18: F13 × F15 (TileEngine / SnapEngine × SnapWheelController outer-ring submenu)

    @Test("T3-PW-18: F13×F15 SnapWheel outer-ring submenu triggers HapticTicker, applies .leftTwoThirds & .retileStage to SnapEngine/TileEngine, and pushes LayoutUndoStack")
    @MainActor
    func snapWheelOuterRingSubmenuDrivesSnapAndTileEnginesWithHapticsAndUndo() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW18-UUID",
            hardwareSerial: "SN-PW18",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: .zero,
            isMain: true
        )
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1801,
            pid: 8801,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Main Pane",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1802,
            pid: 8802,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Side Pane",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )

        let harness = E2EM5Harness(
            prefix: "t3pw18",
            monitors: [monitor],
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces[w1.windowID] = [1]
            state.windowSpaces[w2.windowID] = [1]
        }
        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(w1.windowID, toStageID: stage1.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w2.windowID, toStageID: stage1.id, atZIndex: 1)

        // Seed BSP TileTreeRoot with w1 and w2 via TileEngine.
        let tileEngine = TileEngine()
        var tree = TileTreeRoot(stageID: stage1.id, displayStableKey: monitor.stableKey, root: nil)
        #expect(tileEngine.insertWindow(w1.windowID, into: &tree) == true)
        #expect(tileEngine.insertWindow(w2.windowID, into: &tree, targetWindowID: w1.windowID, placement: .split(axis: .horizontal, slot: .second), ratio: 0.5) == true)

        let initialBSPFrames = tileEngine.resolveFrames(tree: tree, in: monitor.safeAreaFrame, gap: 8.0)
        #expect(initialBSPFrames.count == 2)
        _ = try await harness.applier.applyBatchFrames([
            WindowFrameMutation(windowID: w1.windowID, pid: w1.pid, frame: try #require(initialBSPFrames[w1.windowID]), animated: false),
            WindowFrameMutation(windowID: w2.windowID, pid: w2.pid, frame: try #require(initialBSPFrames[w2.windowID]), animated: false),
        ])

        let undoStack = LayoutUndoStack()
        let layoutCoordinator = PW18UndoAndTileCoordinator(
            stageID: stage1.id,
            monitor: monitor,
            tileEngine: tileEngine,
            tileTree: tree,
            initialFrames: initialBSPFrames,
            undoStack: undoStack,
            applier: harness.applier,
            recorder: harness.actionDispatcher
        )

        let executor = LiveSnapWheelActionExecutor(
            snapEngine: harness.snapEngine,
            windowAccessibility: layoutCoordinator.frameApplier,
            actionDispatcher: layoutCoordinator.actionDispatcher,
            presetStore: harness.presetStore
        )
        let wheelController = SnapWheelController(
            configStore: harness.snapWheelConfigStore,
            snapEngine: harness.snapEngine,
            snapOverlayController: harness.snapOverlayController,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            hapticTicker: harness.hapticTicker,
            actionExecutor: executor,
            windowTracker: harness.windowTracker,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { harness.wheelUptime }
        )
        defer { wheelController.teardown() }

        // 1. Open SnapWheel and navigate inner Sector 6 ("Left", 9 o'clock) -> outer-ring subItems[2] (.leftTwoThirds).
        #expect(
            wheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                monitor: monitor,
                targetWindowID: w1.windowID
            ) == true
        )

        // Sector 6 center angle = 3π/2 (9 o'clock). Move into inner ring (r = 50).
        let sector6Center = SnapWheelGeometry.sectorCenterAngle(index: 6, totalSectors: 8)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 50, angleRadians: sector6Center)
        )
        #expect(wheelController.selectionState.activeInnerIndex == 6)

        // Dwell > 90ms (antiMisfireDwellMilliseconds) and > 25ms haptic debounce to arm submenu.
        harness.advanceWheelUptime(by: 0.12)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 52, angleRadians: sector6Center)
        )
        if case let .innerSector(idx, _, armed) = wheelController.selectionState {
            #expect(idx == 6)
            #expect(armed == true)
        } else {
            Issue.record("Expected armed innerSector(6), got \(wheelController.selectionState)")
        }

        // Cross radially into outer ring (r = 110 >= innerRingRadius 72).
        harness.advanceWheelUptime(by: 0.05)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 110, angleRadians: sector6Center)
        )
        #expect(wheelController.selectionState.activeInnerIndex == 6)
        #expect(wheelController.selectionState.activeSubIndex == 1)

        // Sweep within outer-ring submenu arc to subItems[2] ("Left 2/3" -> .snapZone(.leftTwoThirds)).
        harness.advanceWheelUptime(by: 0.05)
        let leftTwoThirdsMidAngle = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: 6,
            parentCount: 8,
            subIndex: 2,
            subCount: 3
        ).midAngle
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 110, angleRadians: leftTwoThirdsMidAngle)
        )
        #expect(wheelController.selectionState.activeInnerIndex == 6)
        #expect(wheelController.selectionState.activeSubIndex == 2)
        #expect(harness.snapOverlayController.isShowing == true)
        #expect(harness.snapOverlayController.activeModel?.zone == .leftTwoThirds)

        let snapOutcome = await wheelController.commitSelection()
        #expect(snapOutcome == .execute(.snapZone(.leftTwoThirds), sectorLabel: "Left 2/3"))
        #expect(wheelController.isShowing == false)
        #expect(harness.snapOverlayController.isShowing == false)

        let expectedLeftTwoThirds = harness.snapEngine.targetFrame(for: .leftTwoThirds, in: monitor)
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == expectedLeftTwoThirds)
        #expect(undoStack.undoCount == 1)
        #expect(harness.hapticPerformer.patterns == [.alignment, .levelChange, .alignment, .generic])

        // 2. Second outer-ring gesture: Sector 3 ("Bottom Right") -> subItems[2] (.shortcut(.retileStage)) drives TileEngine.
        harness.hapticPerformer.clear()
        harness.advanceWheelUptime(by: 0.10)
        #expect(
            wheelController.show(
                atAppKitPoint: CGPoint(x: 960, y: 540),
                monitor: monitor,
                targetWindowID: w1.windowID
            ) == true
        )

        let sector3Center = SnapWheelGeometry.sectorCenterAngle(index: 3, totalSectors: 8)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 50, angleRadians: sector3Center)
        )
        harness.advanceWheelUptime(by: 0.12)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 52, angleRadians: sector3Center)
        )
        harness.advanceWheelUptime(by: 0.05)
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 110, angleRadians: sector3Center)
        )
        harness.advanceWheelUptime(by: 0.05)
        let retileMidAngle = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: 3,
            parentCount: 8,
            subIndex: 2,
            subCount: 3
        ).midAngle
        wheelController.handlePointerMoved(
            localAppKitPoint: localWheelPoint(radius: 110, angleRadians: retileMidAngle)
        )
        #expect(wheelController.selectionState.activeInnerIndex == 3)
        #expect(wheelController.selectionState.activeSubIndex == 2)

        let retileOutcome = await wheelController.commitSelection()
        #expect(retileOutcome == .execute(.shortcut(.retileStage), sectorLabel: "Retile"))
        await layoutCoordinator.waitForAllDispatches()

        #expect(harness.actionDispatcher.dispatchedActions == [.retileStage])
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == initialBSPFrames[w1.windowID])
        #expect(harness.applier.latestFramesByWindow[w2.windowID] == initialBSPFrames[w2.windowID])
        #expect(undoStack.undoCount == 2)

        // 3. Pop LayoutUndoStack twice: reverts back to .leftTwoThirds, then back to initial BSP frames.
        try await layoutCoordinator.undo()
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == expectedLeftTwoThirds)
        #expect(undoStack.undoCount == 1)

        try await layoutCoordinator.undo()
        #expect(harness.applier.latestFramesByWindow[w1.windowID] == initialBSPFrames[w1.windowID])
        #expect(harness.applier.latestFramesByWindow[w2.windowID] == initialBSPFrames[w2.windowID])
        #expect(undoStack.undoCount == 0)
    }

    // MARK: - T3-PW-19: F05 × F16 (DisplayHardwareSerialReader × ContinuityTopologyResolver & DisplayHoldingStage)

    @Test("T3-PW-19: F05×F16 Display 2 (SN-D2) disconnect moves stages to DisplayHoldingStage; reconnect on new CGDirectDisplayID restores stages")
    @MainActor
    func displayDisconnectHoldsStagesAndSerialMatchedNewPortReconnectRestoresThem() async throws {
        let harness = E2EM6Harness(prefix: "t3pw19")
        defer { harness.teardown() }

        let rawD1 = RawDisplayInfo(
            displayID: 1,
            localizedName: "Built-in Retina",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let rawD2Port1 = RawDisplayInfo(
            displayID: 2,
            localizedName: "Studio Display",
            appKitFrame: CGRect(x: 1920, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )
        let rawD2Port2 = RawDisplayInfo(
            displayID: 77,
            localizedName: "Studio Display",
            appKitFrame: CGRect(x: 1920, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )

        let screenReader = E2EFakeDisplayScreenReader(displays: [rawD1, rawD2Port1])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(
                displayUUID: "UUID-D1",
                hardwareSerial: "SN-D1",
                vendorID: 0x0610,
                modelID: 0x1001
            ),
            2: DisplayFingerprint(
                displayUUID: "UUID-D2-PORT1",
                hardwareSerial: "SN-D2",
                vendorID: 0x10AC,
                modelID: 0xD202
            ),
            77: DisplayFingerprint(
                displayUUID: "UUID-D2-PORT2",
                hardwareSerial: "SN-D2",
                vendorID: 0x10AC,
                modelID: 0xD202
            ),
        ])

        let nicknameStore = MonitorNicknameStore(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
        let spacingConfig = DisplaySpacingConfiguration(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile
        )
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
        #expect(d2Initial.fingerprint.hardwareSerial == "SN-D2")

        let originalW1Frame = CGRect(x: 40, y: 60, width: 880, height: 640)
        let originalW2Frame = CGRect(x: 1960, y: 230, width: 960, height: 620)
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1901,
            pid: 8901,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "D1 Shell",
            frame: originalW1Frame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 1902,
            pid: 8902,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "D2 Reference",
            frame: originalW2Frame,
            displayStableKey: d2Initial.stableKey,
            displayID: d2Initial.displayID,
            isFocused: false
        )

        harness.windowTracker.setWindows([w1, w2], focusedWindowID: w1.windowID, emitSnapshot: false)
        harness.fakeBridge.configure { state in
            state.managedDisplays = E2ELayoutFixtures.makeDisplaySpaces(for: [d1, d2Initial])
            state.windowSpaces[w1.windowID] = [1]
            state.windowSpaces[w2.windowID] = [11]
        }

        let stageManager = StageManager(
            stageStore: harness.stageStore,
            windowStash: harness.windowStash,
            spaceBridge: harness.spaceBridge,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            desktopExposure: harness.desktopExposure,
            topologyProvider: monitorManager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.applier,
            stashJournal: harness.stashJournal,
            now: { harness.clock.now }
        )
        defer { stageManager.shutdownCleanly() }

        let continuity = WorkspaceContinuityCoordinator(
            paths: harness.workspace.paths,
            durableFile: harness.workspace.durableFile,
            topologyProvider: monitorManager,
            windowTracker: harness.windowTracker,
            stageCoordinator: stageManager,
            stageStore: harness.stageStore,
            frameApplier: harness.applier,
            desktopExposure: harness.desktopExposure,
            nativeSpaceCoordinator: harness.nativeSpaceCoordinator,
            eligibility: harness.behaviorRules,
            sleepWakeGate: harness.sleepWakeGate,
            topologyResolver: harness.topologyResolver,
            holdingStage: harness.holdingStage,
            layoutUndoStack: harness.layoutUndoStack,
            now: { harness.clock.now }
        )
        defer { continuity.stop() }

        try await stageManager.bootstrap()
        let stage1 = try #require(stageManager.stages.first)
        try stageManager.renameStage(id: stage1.id, name: "Built-in")
        let stage2 = try await stageManager.createStage(
            name: "External Docs",
            mode: .native,
            primaryDisplayKey: d2Initial.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(w1.windowID, toStageID: stage1.id, atZIndex: 0)
        try await stageManager.assignWindow(w2.windowID, toStageID: stage2.id, atZIndex: 0)

        continuity.start()
        _ = try continuity.captureCheckpoint(reason: .manual)

        // 1. Disconnect Display 2 ("SN-D2"): D2 stage & w2 enter DisplayHoldingStage, w2 relocated safely to D1.
        screenReader.setDisplays([rawD1])
        let disconnectChange = await monitorManager.refresh()
        #expect(disconnectChange.monitors.count == 1)
        await continuity.waitForPendingTasks()

        #expect(harness.holdingStage.isEmpty == false)
        #expect(harness.holdingStage.entries.count == 1)
        let heldEntry = try #require(harness.holdingStage.entry(forDisplayKey: d2Initial.stableKey))
        #expect(heldEntry.displayFingerprint.hardwareSerial == "SN-D2")
        #expect(heldEntry.stages.map(\.id) == [stage2.id])
        #expect(heldEntry.heldWindows[w2.windowID]?.originalStageID == stage2.id)

        let relocatedFrame = try #require(harness.applier.latestFramesByWindow[w2.windowID])
        #expect(d1.safeAreaFrame.contains(relocatedFrame))

        // Reflect OS relocation of w2 onto D1 in WindowTracker before reconnect.
        let w2OnD1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.windowID.rawValue,
            pid: w2.pid,
            bundleIdentifier: w2.bundleIdentifier,
            appName: w2.appName,
            title: w2.title,
            frame: relocatedFrame,
            displayStableKey: d1.stableKey,
            displayID: d1.displayID,
            isFocused: false
        )
        harness.windowTracker.setWindows([w1, w2OnD1], focusedWindowID: w1.windowID, emitSnapshot: false)

        // 2. Reconnect Display 2 on a new port with new CGDirectDisplayID (77) & rotated UUID, same serial "SN-D2".
        let readsBeforeReconnect = serialReader.readCount
        screenReader.setDisplays([rawD1, rawD2Port2])
        let reconnectChange = await monitorManager.refresh()
        #expect(serialReader.readCount > readsBeforeReconnect)
        #expect(reconnectChange.monitors.count == 2)

        let d2Reconnected = try #require(monitorManager.monitor(for: CGDirectDisplayID(77)))
        #expect(d2Reconnected.displayID == 77)
        #expect(d2Reconnected.fingerprint.displayUUID == "UUID-D2-PORT2")
        #expect(d2Reconnected.fingerprint.hardwareSerial == "SN-D2")
        #expect(d2Reconnected.stableKey == d2Initial.stableKey)

        // Also confirm ContinuityTopologyResolver matches by stableKey across ID/UUID rotation.
        let resolved = harness.topologyResolver.resolveDisplay(
            forKey: heldEntry.missingDisplayKey,
            fingerprint: heldEntry.displayFingerprint,
            expectedBounds: heldEntry.displayTopology?.bounds.cgRect,
            sourceTopology: heldEntry.displayTopology,
            in: reconnectChange.monitors,
            allowFallbackToPrimary: false
        )
        #expect(resolved.confidence == .exactStableKey)
        #expect(resolved.matchedMonitor?.displayID == 77)

        await continuity.waitForPendingTasks()

        // Holding stage is emptied and w2 + Stage 2 are restored back onto Display 2.
        #expect(harness.holdingStage.isEmpty == true)
        #expect(continuity.heldEntries.isEmpty == true)
        #expect(continuity.lastRestoreSummary?.status == .restored)
        #expect(continuity.lastRestoreSummary?.restoredWindowCount == 1)
        #expect(continuity.lastRestoreSummary?.reclaimedDisplayKeys == [d2Initial.stableKey])
        #expect(harness.applier.latestFramesByWindow[w2.windowID] == originalW2Frame)
        #expect(stageManager.stageContaining(windowID: w2.windowID)?.id == stage2.id)
        #expect(stageManager.stage(for: stage2.id)?.primaryDisplayKey == d2Reconnected.stableKey)
    }

    // MARK: - T3-PW-20: F13 × F16 (BentoLayoutSolver / TileEngine × PreSleepTransitionGate & WakeRestoreUndoTransaction)

    @Test("T3-PW-20: F13×F16 PreSleep checkpoint preserves BSP split ratio & Bento pane tabs across wake re-enumeration, with WakeRestoreUndoTransaction rollback")
    @MainActor
    func preSleepCheckpointRestoresBspAndBentoAcrossWakeReEnumerationAndSupportsUndo() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-PW20-UUID",
            hardwareSerial: "SN-PW20",
            vendorID: 0x0610,
            modelID: 0x2020,
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: .zero,
            isMain: true
        )
        let reEnumeratedMonitor = E2ELayoutFixtures.makeMonitor(
            displayID: 42,
            index: 1,
            uuid: "DISPLAY-PW20-UUID",
            hardwareSerial: "SN-PW20",
            vendorID: 0x0610,
            modelID: 0x2020,
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            spacingRule: .zero,
            isMain: true
        )

        let harness = E2EM6Harness(
            prefix: "t3pw20",
            monitors: [monitor],
            wakeSettleDuration: 0.75
        )
        defer { harness.teardown() }

        let bspStageID = StageID()
        let tileEngine = TileEngine()
        let splitID = UUID()
        let w1ID = WindowID(2001)
        let w2ID = WindowID(2002)
        let bspTree = TileTreeRoot(
            stageID: bspStageID,
            displayStableKey: monitor.stableKey,
            root: .split(
                SplitNode(
                    id: splitID,
                    axis: .horizontal,
                    ratio: 0.65,
                    first: .leaf(WindowLeaf(windowID: w1ID)),
                    second: .leaf(WindowLeaf(windowID: w2ID))
                )
            ),
            focusedWindowID: w1ID
        )
        let bspFrames = tileEngine.resolveFrames(tree: bspTree, in: monitor.safeAreaFrame, gap: 8.0)
        let expectedW1Frame = try #require(bspFrames[w1ID])
        let expectedW2Frame = try #require(bspFrames[w2ID])

        // Solve 3-pane Bento preset for w3, w4, w5.
        let trioPreset = try #require(
            TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.bentoTrioPresetID })
        )
        let bentoSolver = BentoLayoutSolver()
        var paneStates = bentoSolver.initialPaneStates(for: trioPreset)
        let w3ID = WindowID(2003)
        let w4ID = WindowID(2004)
        let w5ID = WindowID(2005)
        bentoSolver.reconcileWindows(
            [
                (w3ID, "com.apple.Safari"),
                (w4ID, "com.apple.Notes"),
                (w5ID, "com.apple.Preview"),
            ],
            preset: trioPreset,
            paneStates: &paneStates
        )
        let solvedBento = bentoSolver.solve(
            preset: trioPreset,
            in: monitor.safeAreaFrame,
            gap: 8.0,
            paneStates: paneStates
        )
        let bentoFrames = Dictionary(uniqueKeysWithValues: solvedBento.windowMutations.map { ($0.windowID, $0.frame) })
        let expectedW3Frame = try #require(bentoFrames[w3ID])
        let expectedW4Frame = try #require(bentoFrames[w4ID])
        let expectedW5Frame = try #require(bentoFrames[w5ID])

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1ID.rawValue,
            pid: 9001,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "BSP Left 65%",
            frame: expectedW1Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2ID.rawValue,
            pid: 9002,
            bundleIdentifier: "com.apple.dt.Xcode",
            appName: "Xcode",
            title: "BSP Right 35%",
            frame: expectedW2Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3ID.rawValue,
            pid: 9003,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Bento Pane 1",
            frame: expectedW3Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w4 = E2ELayoutFixtures.makeTrackedWindow(
            id: w4ID.rawValue,
            pid: 9004,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Bento Pane 2",
            frame: expectedW4Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let w5 = E2ELayoutFixtures.makeTrackedWindow(
            id: w5ID.rawValue,
            pid: 9005,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "Bento Pane 3",
            frame: expectedW5Frame,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )

        let preSleepWindows = [w1, w2, w3, w4, w5]
        harness.windowTracker.setWindows(preSleepWindows, focusedWindowID: w1ID, emitSnapshot: false)
        harness.fakeBridge.configure { state in
            for win in preSleepWindows {
                state.windowSpaces[win.windowID] = [1]
            }
        }

        try await harness.stageManager.bootstrap()
        let bspStage = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: bspStage.id, name: "BSP Tiling")
        try harness.stageManager.setStageMode(id: bspStage.id, mode: .tabbedLayout)
        let bentoStage = try await harness.stageManager.createStage(
            name: "Bento Box",
            mode: .bentoBox,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )

        try await harness.stageManager.assignWindow(w1ID, toStageID: bspStage.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w2ID, toStageID: bspStage.id, atZIndex: 1)
        try await harness.stageManager.assignWindow(w3ID, toStageID: bentoStage.id, atZIndex: 0)
        try await harness.stageManager.assignWindow(w4ID, toStageID: bentoStage.id, atZIndex: 1)
        try await harness.stageManager.assignWindow(w5ID, toStageID: bentoStage.id, atZIndex: 2)

        harness.sleepWakeGate.start()
        harness.continuityCoordinator.start()

        // 1. Trigger .willSleep -> PreSleepTransitionGate emits sleeping transition and captures workspace-checkpoint.json.
        harness.notificationObserver.emit(.willSleep)
        await harness.continuityCoordinator.waitForGateTransitions(1)

        #expect(harness.sleepWakeGate.isRelayoutGated == true)
        #expect(harness.continuityCoordinator.lastCheckpoint?.reason == .preSleep)
        #expect(FileManager.default.fileExists(atPath: harness.workspace.paths.workspaceCheckpointURL.path))

        let diskOutcome = try harness.workspace.durableFile.readMigratableOrQuarantineWithOutcome(
            WorkspaceCheckpointRecord.self,
            from: harness.workspace.paths.workspaceCheckpointURL
        )
        guard case let .loaded(diskCheckpoint) = diskOutcome else {
            Issue.record("Expected readable workspace-checkpoint.json on disk, got \(diskOutcome)")
            return
        }
        #expect(diskCheckpoint.reason == .preSleep)
        #expect(diskCheckpoint.stages.count == 2)
        let diskBspStage = try #require(diskCheckpoint.stages.first(where: { $0.id == bspStage.id }))
        let diskBentoStage = try #require(diskCheckpoint.stages.first(where: { $0.id == bentoStage.id }))
        #expect(diskBspStage.mode == .tabbedLayout)
        #expect(diskBentoStage.mode == .bentoBox)
        #expect(diskBspStage.windows.first(where: { $0.windowID == w1ID })?.lastKnownFrame == PersistedRect(expectedW1Frame))
        #expect(diskBentoStage.windows.first(where: { $0.windowID == w3ID })?.lastKnownFrame == PersistedRect(expectedW3Frame))

        // 2. Simulate display re-enumeration across sleep (CGDirectDisplayID 1 -> 42, same serial SN-PW20) while gated.
        harness.topologyProvider.setMonitors([], events: [.disconnected(monitor)])
        await harness.continuityCoordinator.waitForPendingTasks()
        harness.topologyProvider.setMonitors([reEnumeratedMonitor], events: [.connected(reEnumeratedMonitor)])
        await harness.continuityCoordinator.waitForPendingTasks()

        #expect(harness.continuityCoordinator.pendingDeferredRestoreReason == .topologyChange)
        #expect(harness.applier.appliedFrames.isEmpty == true)

        // 3. Scramble live window frames to simulate macOS drift during wake before settle completes.
        let driftedFrame = CGRect(x: 40, y: 60, width: 440, height: 340)
        let driftedWindows = preSleepWindows.map { win in
            E2ELayoutFixtures.makeTrackedWindow(
                id: win.windowID.rawValue,
                pid: win.pid,
                bundleIdentifier: win.bundleIdentifier,
                appName: win.appName,
                title: win.title,
                frame: driftedFrame,
                displayStableKey: reEnumeratedMonitor.stableKey,
                displayID: reEnumeratedMonitor.displayID,
                isFocused: win.isFocused
            )
        }
        harness.windowTracker.setWindows(driftedWindows, focusedWindowID: w1ID, emitSnapshot: false)

        // 4. Emit .didWake -> gate enters .settlingAfterWake (still gated until settle finishes).
        harness.notificationObserver.emit(.didWake)
        await harness.continuityCoordinator.waitForGateTransitions(2)
        #expect(harness.sleepWakeGate.isRelayoutGated == true)
        #expect(harness.applier.appliedFrames.isEmpty == true)

        // 5. Complete wake settle deterministically via E2EDeterministicSleepController.
        await harness.sleepController.waitUntilSleepCount(1)
        harness.clock.advance(by: 0.80)
        #expect(harness.sleepController.resumeNext() == true)
        await harness.continuityCoordinator.waitForGateTransitions(3)

        #expect(harness.sleepWakeGate.isRelayoutGated == false)
        #expect(harness.continuityCoordinator.lastRestoreSummary?.status == .restored)
        #expect(harness.continuityCoordinator.lastRestoreSummary?.restoredWindowCount == 5)

        // Verify exact BSP split ratio (65/35) and all 3 Bento pane assignments were restored.
        let restoredW1 = try #require(harness.applier.latestFramesByWindow[w1ID])
        let restoredW2 = try #require(harness.applier.latestFramesByWindow[w2ID])
        let restoredW3 = try #require(harness.applier.latestFramesByWindow[w3ID])
        let restoredW4 = try #require(harness.applier.latestFramesByWindow[w4ID])
        let restoredW5 = try #require(harness.applier.latestFramesByWindow[w5ID])

        #expect(restoredW1 == expectedW1Frame)
        #expect(restoredW2 == expectedW2Frame)
        let restoredRatio = restoredW1.width / (restoredW1.width + restoredW2.width)
        #expect(abs(restoredRatio - 0.65) < 0.001)

        #expect(restoredW3 == expectedW3Frame)
        #expect(restoredW4 == expectedW4Frame)
        #expect(restoredW5 == expectedW5Frame)

        // 6. Trigger WakeRestoreUndoTransaction rollback -> all 5 windows revert to pre-restore drifted frames.
        let rollback = try #require(try await harness.continuityCoordinator.undoLastRestore())
        #expect(rollback.wasAlreadyRolledBack == false)
        #expect(rollback.deferredForRedLine4 == false)
        #expect(rollback.restoredFrameCount == 5)

        for winID in [w1ID, w2ID, w3ID, w4ID, w5ID] {
            #expect(harness.applier.latestFramesByWindow[winID] == driftedFrame)
        }

        // Verify rollback is idempotent on repeat invocation.
        let repeatRollback = try #require(try await harness.continuityCoordinator.undoLastRestore())
        #expect(repeatRollback.wasAlreadyRolledBack == true)
        #expect(repeatRollback.restoredFrameCount == 0)
    }

    // MARK: - Helpers

    private func localWheelPoint(radius: CGFloat, angleRadians: Double) -> CGPoint {
        CGPoint(
            x: radius * CGFloat(sin(angleRadians)),
            y: radius * CGFloat(cos(angleRadians))
        )
    }
}

// MARK: - Test-Local Action & Undo Bridges (No Core Domain Engine Mocking)

private final class PW16StageBridgeDispatcher: ActionDispatching, @unchecked Sendable {
    private let stageManager: StageManager
    private let windowTracker: E2EFakeWindowTracker
    private let recorder: E2ERecordingActionDispatcher
    private let lock = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

    init(
        stageManager: StageManager,
        windowTracker: E2EFakeWindowTracker,
        recorder: E2ERecordingActionDispatcher
    ) {
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.recorder = recorder
    }

    func dispatch(_ action: ShortcutAction) {
        recorder.dispatch(action)
        let task = Task { @MainActor [stageManager, windowTracker] in
            guard action == .moveFocusedWindowToNextStage else { return }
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

private final class PW17RouterBridgeDispatcher: ActionDispatching, @unchecked Sendable {
    private let switcherController: SwitcherController
    private let snapWheelController: SnapWheelController
    private let monitor: MonitorSnapshot
    private let focusedWindowProvider: @MainActor () -> WindowID?
    private let setCommandModifier: @MainActor (Bool) -> Void
    private let recorder: E2ERecordingActionDispatcher
    private let lock = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

    init(
        switcherController: SwitcherController,
        snapWheelController: SnapWheelController,
        monitor: MonitorSnapshot,
        focusedWindowProvider: @escaping @MainActor () -> WindowID?,
        setCommandModifier: @escaping @MainActor (Bool) -> Void,
        recorder: E2ERecordingActionDispatcher
    ) {
        self.switcherController = switcherController
        self.snapWheelController = snapWheelController
        self.monitor = monitor
        self.focusedWindowProvider = focusedWindowProvider
        self.setCommandModifier = setCommandModifier
        self.recorder = recorder
    }

    func dispatch(_ action: ShortcutAction) {
        recorder.dispatch(action)
        let task = Task { @MainActor [switcherController, snapWheelController, monitor, focusedWindowProvider, setCommandModifier] in
            switch action {
            case .showSwitcher, .showAppWindowsSwitcher:
                setCommandModifier(true)
                _ = switcherController.handleShortcutAction(action)
            case .showSnapWheel:
                _ = snapWheelController.show(
                    atAppKitPoint: CGPoint(x: monitor.appKitVisibleFrame.midX, y: monitor.appKitVisibleFrame.midY),
                    monitor: monitor,
                    targetWindowID: focusedWindowProvider()
                )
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
private final class PW18UndoAndTileCoordinator {
    private let stageID: StageID
    private let monitor: MonitorSnapshot
    private let tileEngine: TileEngine
    private let tileTree: TileTreeRoot
    private let undoStack: LayoutUndoStack
    private let applier: E2EGatedWindowFrameApplier
    private let recorder: E2ERecordingActionDispatcher

    private var currentFrames: [WindowID: CGRect]

    private(set) lazy var frameApplier: any WindowFrameApplying = PW18UndoFrameApplier(
        coordinator: self,
        applier: applier
    )
    private lazy var actionDispatcherImpl = PW18ActionDispatcher(
        coordinator: self,
        recorder: recorder
    )
    var actionDispatcher: any ActionDispatching {
        actionDispatcherImpl
    }

    init(
        stageID: StageID,
        monitor: MonitorSnapshot,
        tileEngine: TileEngine,
        tileTree: TileTreeRoot,
        initialFrames: [WindowID: CGRect],
        undoStack: LayoutUndoStack,
        applier: E2EGatedWindowFrameApplier,
        recorder: E2ERecordingActionDispatcher
    ) {
        self.stageID = stageID
        self.monitor = monitor
        self.tileEngine = tileEngine
        self.tileTree = tileTree
        self.currentFrames = initialFrames
        self.undoStack = undoStack
        self.applier = applier
        self.recorder = recorder
    }

    func applySingleFrameWithUndo(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        undoStack.push(
            LayoutSnapshot(
                stageID: stageID,
                mode: .native,
                reason: "SnapWheel Single Frame",
                windowFrames: currentFrames,
                tileTree: tileTree
            )
        )
        let result = try await applier.applyFrame(frame, to: windowID, animated: animated)
        currentFrames[windowID] = result.appliedFrame
        return result
    }

    func applyBatchWithUndo(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        undoStack.push(
            LayoutSnapshot(
                stageID: stageID,
                mode: .native,
                reason: "Batch Frame",
                windowFrames: currentFrames,
                tileTree: tileTree
            )
        )
        let results = try await applier.applyBatchFrames(mutations)
        for result in results where result.succeeded {
            currentFrames[result.windowID] = result.appliedFrame
        }
        return results
    }

    func handleAction(_ action: ShortcutAction) async {
        if action == .retileStage {
            undoStack.push(
                LayoutSnapshot(
                    stageID: stageID,
                    mode: .native,
                    reason: "SnapWheel Retile Stage",
                    windowFrames: currentFrames,
                    tileTree: tileTree
                )
            )
            let retiled = tileEngine.resolveFrames(
                tree: tileTree,
                in: monitor.safeAreaFrame,
                gap: 8.0
            )
            let mutations = retiled.map { wid, rect in
                WindowFrameMutation(windowID: wid, frame: rect, animated: false)
            }
            _ = try? await applier.applyBatchFrames(mutations)
            currentFrames = retiled
        }
    }

    func waitForAllDispatches() async {
        await actionDispatcherImpl.waitForAllDispatches()
    }

    func undo() async throws {
        let current = LayoutSnapshot(
            stageID: stageID,
            mode: .native,
            reason: "Current",
            windowFrames: currentFrames,
            tileTree: tileTree
        )
        guard let previous = undoStack.popUndo(current: current) else { return }
        let mutations = previous.windowFrames.map { wid, rect in
            WindowFrameMutation(windowID: wid, frame: rect, animated: false)
        }
        _ = try await applier.applyBatchFrames(mutations)
        currentFrames = previous.windowFrames
    }

    private final class PW18UndoFrameApplier: WindowFrameApplying, @unchecked Sendable {
        private let coordinator: PW18UndoAndTileCoordinator
        private let applier: E2EGatedWindowFrameApplier

        init(coordinator: PW18UndoAndTileCoordinator, applier: E2EGatedWindowFrameApplier) {
            self.coordinator = coordinator
            self.applier = applier
        }

        func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
            try await coordinator.applySingleFrameWithUndo(frame, to: windowID, animated: animated)
        }

        func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
            try await coordinator.applyBatchWithUndo(mutations)
        }

        func raiseWindow(_ windowID: WindowID) async throws {
            try await applier.raiseWindow(windowID)
        }

        func focusWindow(_ windowID: WindowID) async throws {
            try await applier.focusWindow(windowID)
        }

        func closeWindow(_ windowID: WindowID) async throws {
            try await applier.closeWindow(windowID)
        }
    }

    private final class PW18ActionDispatcher: ActionDispatching, @unchecked Sendable {
        private let coordinator: PW18UndoAndTileCoordinator
        private let recorder: E2ERecordingActionDispatcher
        private let lock = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

        init(coordinator: PW18UndoAndTileCoordinator, recorder: E2ERecordingActionDispatcher) {
            self.coordinator = coordinator
            self.recorder = recorder
        }

        func dispatch(_ action: ShortcutAction) {
            recorder.dispatch(action)
            let task = Task { @MainActor [weak coordinator] in
                if let coordinator {
                    await coordinator.handleAction(action)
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
}
