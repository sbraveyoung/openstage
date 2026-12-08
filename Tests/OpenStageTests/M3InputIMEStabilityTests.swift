@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import SwiftUI
import Testing

@Suite("M3 Input, Shortcuts, SnapWheel & CJK IME Stability")
struct M3InputIMEStabilityTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage_m3_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let matched = root as? T {
            return matched
        }
        for child in root.subviews {
            if let found = findSubview(ofType: type, in: child) {
                return found
            }
        }
        return nil
    }

    // MARK: - Part 1: StagesBar Focusable Inline Rename & CJK IME Safety

    @Test("StagesBarPanel toggles canBecomeKey during inline rename and suppresses auto-hide")
    @MainActor
    func stagesBarPanelKeyFocusLifecycleAndAutoHideSuppression() async throws {
        let dir = try makeTempDir("stagesbar_focus")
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
            configuration: StagesBarConfiguration(edge: .left, isAutoHideEnabled: true),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.teardown() }

        controller.show(onDisplayID: 1, pinned: false)
        let panel = try #require(controller.activePanel)
        #expect(panel.allowsKeyFocus == false)
        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)
        #expect(controller.isInlineRenameActive == false)

        // Moving cursor outside schedules auto-hide.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 450))
        #expect(controller.visibilityState == .hideScheduled(displayID: 1))
        await sleepController.waitUntilSleepCount(1)

        // Entering inline rename cancels scheduled hide, promotes to .visible, and enables key focus.
        controller.viewModel.beginInlineRename()
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))
        #expect(controller.isInlineRenameActive == true)
        #expect(controller.viewModel.isInlineRenameActive == true)
        #expect(panel.allowsKeyFocus == true)
        #expect(panel.canBecomeKey == true)
        #expect(panel.canBecomeMain == false)

        // Let the cancelled sleep complete cleanly; panel must stay visible.
        sleepController.resumeNext()
        await Task.yield()
        #expect(controller.isVisible == true)

        // Moving cursor outside while inline rename is active must NOT schedule auto-hide.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 450))
        #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))

        // Ending inline rename restores non-key status and re-enables auto-hide.
        controller.viewModel.endInlineRename()
        #expect(controller.isInlineRenameActive == false)
        #expect(panel.allowsKeyFocus == false)
        #expect(panel.canBecomeKey == false)

        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 450))
        #expect(controller.visibilityState == .hideScheduled(displayID: 1))
        await sleepController.waitUntilSleepCount(2)
        sleepController.resumeNext()
        await controller.waitForPendingTransition()
        #expect(controller.visibilityState == .hidden)
    }

    @Test("StagesBarController protects active CJK IME marked text and deallocates without retain cycles")
    @MainActor
    func stagesBarPanelMarkedTextIMEProtectionAndDealloc() async throws {
        final class WeakRefs {
            weak var controller: StagesBarController?
            weak var panel: StagesBarPanel?
        }

        let dir = try makeTempDir("stagesbar_ime")
        defer { try? FileManager.default.removeItem(at: dir) }

        let refs = WeakRefs()

        @MainActor
        func runLifecycle() async throws {
            let monitor = M2StageTestFixtures.makeMonitor(
                displayID: 1,
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
            )
            let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
            try await harness.manager.bootstrap()

            let controller = StagesBarController(
                stageManager: harness.manager,
                windowTracker: harness.windowTracker,
                topologyProvider: harness.topologyProvider,
                desktopExposure: harness.desktopExposure,
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true
            )
            refs.controller = controller
            controller.show(onDisplayID: 1, pinned: false)
            let panel = try #require(controller.activePanel)
            refs.panel = panel

            controller.beginInlineRename()
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
            panel.contentView?.addSubview(textView)
            #expect(panel.makeFirstResponder(textView) == true)

            textView.setMarkedText(
                "nihao",
                selectedRange: NSRange(location: 5, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            #expect(textView.hasMarkedText() == true)
            #expect(controller.hasActiveMarkedText == true)
            #expect(controller.viewModel.hasActiveMarkedText == true)

            // Non-forced endInlineRename and cursor exit must respect active CJK IME marked text.
            controller.endInlineRename(force: false)
            #expect(controller.isInlineRenameActive == true)
            #expect(panel.allowsKeyFocus == true)
            controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 1100, y: 400))
            #expect(controller.visibilityState == .visible(displayID: 1, pinned: false))

            // Once IME composition commits/unmarks, endInlineRename completes cleanly.
            textView.unmarkText()
            #expect(controller.hasActiveMarkedText == false)
            controller.endInlineRename(force: false)
            #expect(controller.isInlineRenameActive == false)
            #expect(panel.allowsKeyFocus == false)

            // Re-enter inline rename and drop scope without teardown() to verify zero retain cycles.
            controller.beginInlineRename()
        }

        try await runLifecycle()
        for _ in 0..<4 {
            await Task.yield()
        }
        #expect(refs.controller == nil)
        #expect(refs.panel == nil)
    }

    @Test("StagesBarPanel.sendEvent activates key focus on editable NSTextField click and ends rename on didEndEditing")
    @MainActor
    func stagesBarPanelSendEventEditableClickAndDidEndEditingNotification() async throws {
        let dir = try makeTempDir("stagesbar_sendevent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1)
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()

        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        controller.show(onDisplayID: 1, pinned: false)
        let panel = try #require(controller.activePanel)
        let editableField = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
        editableField.isEditable = true
        panel.contentView?.addSubview(editableField)

        let clickPoint = editableField.convert(NSPoint(x: 10, y: 12), to: nil)
        if let clickEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        ) {
            panel.sendEvent(clickEvent)
        }
        #expect(controller.isInlineRenameActive == true)
        #expect(panel.allowsKeyFocus == true)

        NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: editableField)
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.isInlineRenameActive == false)
        #expect(panel.allowsKeyFocus == false)
    }

    // MARK: - Part 2: SnapWheel Input Stability, Hold vs Toggle & UserAction

    @Test("SnapWheel hold mode commits on middle/right/keyboard release without 220ms anti-bounce")
    @MainActor
    func snapWheelHoldModeOtherMouseUpRightMouseUpAndKeyboardRelease() async throws {
        let dir = try makeTempDir("snapwheel_hold")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let exposure = TrackingDesktopExposureProvider(initialState: .none)
        let ax = FakeWindowFrameApplier()
        let dispatcher = RecordingActionDispatcher()
        let executor = LiveSnapWheelActionExecutor(
            snapEngine: SnapEngine(),
            windowAccessibility: ax,
            actionDispatcher: dispatcher
        )
        let store = SnapWheelConfigStore(
            paths: AppSupportPaths(rootURL: dir),
            durableFile: DurableFile(useFullFsync: false)
        )
        let clock = OSAllocatedUnfairLock<TimeInterval>(initialState: 10.0)
        let mouseButtons = OSAllocatedUnfairLock<Int>(initialState: 1 << 2)
        let modifiers = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: [])

        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: topology,
            desktopExposure: exposure,
            actionExecutor: executor,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { clock.withLock { $0 } },
            pressedMouseButtonsProvider: { mouseButtons.withLock { $0 } },
            modifierFlagsProvider: { modifiers.withLock { $0 } }
        )
        defer { controller.teardown() }

        // 1. Middle-click hold in deadZone: side button (button 3) ignored; middle button (2) cancels immediately (<220ms).
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450), triggerMode: .hold) == true)
        #expect(controller.activeTriggerMode == .hold)
        #expect(controller.activeHoldSource == .middleMouse)

        #expect(await controller.handleOtherMouseUp(buttonNumber: 3) == nil)
        #expect(controller.isShowing == true)

        let deadZoneCancel = await controller.handleOtherMouseUp(buttonNumber: 2)
        #expect(deadZoneCancel == .cancelled)
        #expect(controller.isShowing == false)

        // 2. Middle-click hold moved to Right Half sector commits immediately on .otherMouseUp(2).
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450), triggerMode: .hold) == true)
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        let middleCommit = await controller.handleOtherMouseUp(buttonNumber: 2)
        #expect(middleCommit == .execute(.snapZone(.rightHalf), sectorLabel: "Right"))
        #expect(controller.isShowing == false)
        #expect(dispatcher.dispatchedActions == [.snapRightHalf])

        // 3. Right-click hold commits on .rightMouseUp.
        dispatcher.clear()
        mouseButtons.withLock { $0 = 1 << 1 }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450), triggerMode: .hold) == true)
        #expect(controller.activeHoldSource == .rightMouse)
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: -50, y: 0))
        let rightCommit = await controller.handleRightMouseUp()
        #expect(rightCommit == .execute(.snapZone(.leftHalf), sectorLabel: "Left"))
        #expect(controller.isShowing == false)
        #expect(dispatcher.dispatchedActions == [.snapLeftHalf])

        // 4. Keyboard hold commits on modifier release (.flagsChanged).
        dispatcher.clear()
        mouseButtons.withLock { $0 = 0 }
        modifiers.withLock { $0 = [.option] }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450), triggerMode: .hold) == true)
        #expect(controller.activeHoldSource == .keyboard(modifiers: [.option]))
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: 50))
        // Still holding .option -> stays open
        #expect(await controller.handleModifierFlagsChanged([.option]) == nil)
        #expect(controller.isShowing == true)
        // Releasing .option -> commits Top / Max
        let keyCommit = await controller.handleModifierFlagsChanged([])
        #expect(keyCommit == .execute(.snapZone(.topHalf), sectorLabel: "Top / Max"))
        #expect(controller.isShowing == false)
        #expect(dispatcher.dispatchedActions == [.snapTopHalf])
    }

    @Test("SnapWheel toggle mode stays open on trigger release and enforces 220ms leftMouseUp anti-bounce")
    @MainActor
    func snapWheelToggleModeKeepsOpenOnTriggerReleaseAndEnforcesLeftUpAntiBounce() async throws {
        let dir = try makeTempDir("snapwheel_toggle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1)
        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let clock = OSAllocatedUnfairLock<TimeInterval>(initialState: 50.0)
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: TrackingDesktopExposureProvider(initialState: .none),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: FakeWindowFrameApplier(),
                actionDispatcher: RecordingActionDispatcher()
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { clock.withLock { $0 } }
        )
        defer { controller.teardown() }

        #expect(controller.show(atAppKitPoint: CGPoint(x: 500, y: 500), triggerMode: .toggle) == true)
        #expect(controller.activeTriggerMode == .toggle)
        #expect(controller.activeHoldSource == .none)

        // Trigger releases do NOT close the wheel in toggle mode.
        #expect(await controller.handleOtherMouseUp(buttonNumber: 2) == nil)
        #expect(await controller.handleRightMouseUp() == nil)
        #expect(controller.isShowing == true)

        // Left mouse up within <220ms in deadZone is ignored (anti-bounce).
        clock.withLock { $0 += 0.10 }
        #expect(await controller.handleLeftMouseUp() == nil)
        #expect(controller.isShowing == true)

        // Left mouse up after >=220ms in deadZone dismisses cleanly.
        clock.withLock { $0 += 0.15 }
        #expect(await controller.handleLeftMouseUp() == .cancelled)
        #expect(controller.isShowing == false)
    }

    @Test("SnapWheelView suppresses duplicate SwiftUI hover when bound to live SnapWheelController")
    @MainActor
    func snapWheelViewSuppressesDuplicateHoverWhenControllerAttached() throws {
        let dir = try makeTempDir("snapwheel_view")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1)
        let store = SnapWheelConfigStore(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: TrackingDesktopExposureProvider(initialState: .none),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: FakeWindowFrameApplier(),
                actionDispatcher: RecordingActionDispatcher()
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        let liveView = SnapWheelView(viewModel: controller.viewModel)
        #expect(liveView.onHoverLocalPoint == nil)
        #expect(liveView.onSelectSector == nil)

        var hoveredPoint: CGPoint?
        let standaloneView = SnapWheelView(
            configuration: .defaultPreset,
            selectionState: .deadZone,
            onHoverLocalPoint: { hoveredPoint = $0 }
        )
        #expect(standaloneView.onHoverLocalPoint != nil)
        standaloneView.onHoverLocalPoint?(CGPoint(x: 42, y: 12))
        #expect(hoveredPoint == CGPoint(x: 42, y: 12))
    }

    @Test("SnapWheelActionTarget.userAction and SnapWheelTriggerMode Codable round-trip and execute")
    @MainActor
    func snapWheelUserActionTargetRoundTripAndExecution() async throws {
        let dir = try makeTempDir("snapwheel_useraction")
        defer { try? FileManager.default.removeItem(at: dir) }

        let actionID = UUID()
        let target = SnapWheelActionTarget.userAction(actionID: actionID, label: "Tile Dev")
        #expect(target.displayTitle == "Tile Dev")
        #expect(target.defaultSymbolName == "bolt.circle")
        #expect(SnapWheelActionTarget(actionIdentifier: target.actionIdentifier) == target)

        let noLabelTarget = SnapWheelActionTarget.userAction(actionID: actionID, label: nil)
        #expect(noLabelTarget.displayTitle == "User Action")
        #expect(SnapWheelActionTarget(actionIdentifier: noLabelTarget.actionIdentifier) == noLabelTarget)

        // Codable backward compatibility when triggerMode key is missing, plus explicit .hold encoding
        var config = SnapWheelConfiguration.defaultPreset
        #expect(config.triggerMode == .toggle)
        config.triggerMode = .hold
        let encoded = try JSONEncoder().encode(config)
        let decodedHold = try JSONDecoder().decode(SnapWheelConfiguration.self, from: encoded)
        #expect(decodedHold.triggerMode == .hold)

        var legacyJSON = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacyJSON.removeValue(forKey: "triggerMode")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let decodedLegacy = try JSONDecoder().decode(SnapWheelConfiguration.self, from: legacyData)
        #expect(decodedLegacy.triggerMode == .toggle)

        // LiveSnapWheelActionExecutor + SnapWheelController.onExecuteUserAction execution
        let executedIDs = OSAllocatedUnfairLock<[UUID]>(initialState: [])
        let directExecutor = LiveSnapWheelActionExecutor(
            windowAccessibility: FakeWindowFrameApplier(),
            actionDispatcher: RecordingActionDispatcher(),
            onRunUserAction: { id in
                executedIDs.withLock { $0.append(id) }
                return true
            }
        )
        #expect(await directExecutor.execute(target, targetWindowID: nil, monitor: nil) == true)
        #expect(executedIDs.withLock { $0 } == [actionID])

        // Controller fallback onExecuteUserAction when actionExecutor returns false
        let fallbackIDs = OSAllocatedUnfairLock<[UUID]>(initialState: [])
        var customConfig = SnapWheelConfiguration.defaultPreset
        customConfig.sectors[2].action = target
        let store = SnapWheelConfigStore(
            paths: AppSupportPaths(rootURL: dir),
            durableFile: DurableFile(useFullFsync: false),
            initialConfiguration: customConfig
        )
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [M2StageTestFixtures.makeMonitor(displayID: 1)]),
            desktopExposure: TrackingDesktopExposureProvider(initialState: .none),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: FakeWindowFrameApplier(),
                actionDispatcher: RecordingActionDispatcher()
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }
        controller.onExecuteUserAction = { id in
            fallbackIDs.withLock { $0.append(id) }
            return true
        }
        #expect(controller.show(atAppKitPoint: CGPoint(x: 500, y: 500)) == true)
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        let outcome = await controller.commitSelection()
        #expect(outcome == .execute(target, sectorLabel: customConfig.sectors[2].label))
        #expect(fallbackIDs.withLock { $0 } == [actionID])
    }

    @Test("SnapWheel hold mode supports explicit unmodified keyboard holdSource and handleKeyUp")
    @MainActor
    func snapWheelHoldModeExplicitUnmodifiedKeyboardHoldSourceAndKeyUp() async throws {
        let dir = try makeTempDir("snapwheel_unmodified_keyhold")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let dispatcher = RecordingActionDispatcher()
        let store = SnapWheelConfigStore(
            paths: AppSupportPaths(rootURL: dir),
            durableFile: DurableFile(useFullFsync: false)
        )
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: TrackingDesktopExposureProvider(initialState: .none),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: FakeWindowFrameApplier(),
                actionDispatcher: dispatcher
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            pressedMouseButtonsProvider: { 0 },
            modifierFlagsProvider: { [] }
        )
        defer { controller.teardown() }

        // 1. Explicit unmodified keyboard hold commits on keyUp (e.g. F13 keyCode 105) while ignoring Escape/Return keyUp
        #expect(
            controller.show(
                atAppKitPoint: CGPoint(x: 720, y: 450),
                triggerMode: .hold,
                holdSource: .keyboard(modifiers: [])
            ) == true
        )
        #expect(controller.activeTriggerMode == .hold)
        #expect(controller.activeHoldSource == .keyboard(modifiers: []))

        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        #expect(await controller.handleKeyUp(keyCode: 53) == nil)
        #expect(await controller.handleKeyUp(keyCode: 36) == nil)
        #expect(await controller.handleKeyUp(keyCode: 76) == nil)
        #expect(controller.isShowing == true)

        let keyUpCommit = await controller.handleKeyUp(keyCode: 105)
        #expect(keyUpCommit == .execute(.snapZone(.rightHalf), sectorLabel: "Right"))
        #expect(controller.isShowing == false)
        #expect(dispatcher.dispatchedActions == [.snapRightHalf])

        // 2. Releasing unmodified key inside deadZone cancels cleanly
        dispatcher.clear()
        #expect(
            controller.show(
                atAppKitPoint: CGPoint(x: 720, y: 450),
                triggerMode: .hold,
                holdSource: .keyboard(modifiers: [])
            ) == true
        )
        let deadZoneCancel = await controller.handleKeyUp(keyCode: 105)
        #expect(deadZoneCancel == .cancelled)
        #expect(controller.isShowing == false)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("SnapWheelActionTarget normalizes empty and whitespace-padded labels across all labeled variants")
    func snapWheelActionTargetWhitespaceLabelNormalization() throws {
        let uuid = UUID()
        let stageID = StageID(uuid)

        let cases: [(
            empty: SnapWheelActionTarget,
            whitespace: SnapWheelActionTarget,
            padded: SnapWheelActionTarget,
            canonicalNil: SnapWheelActionTarget,
            canonicalPadded: SnapWheelActionTarget,
            prefix: String,
            fallbackTitle: String
        )] = [
            (
                .bentoPreset(presetID: uuid, label: ""),
                .bentoPreset(presetID: uuid, label: "   \n "),
                .bentoPreset(presetID: uuid, label: "  padded  "),
                .bentoPreset(presetID: uuid, label: nil),
                .bentoPreset(presetID: uuid, label: "padded"),
                "bento:\(uuid.uuidString)",
                "Grid Preset"
            ),
            (
                .moveToStage(stageID: stageID, label: ""),
                .moveToStage(stageID: stageID, label: " \t "),
                .moveToStage(stageID: stageID, label: "  padded  "),
                .moveToStage(stageID: stageID, label: nil),
                .moveToStage(stageID: stageID, label: "padded"),
                "move-stage:\(uuid.uuidString)",
                "Move to Stage"
            ),
            (
                .switchStage(stageID: stageID, label: ""),
                .switchStage(stageID: stageID, label: "   "),
                .switchStage(stageID: stageID, label: "  padded  "),
                .switchStage(stageID: stageID, label: nil),
                .switchStage(stageID: stageID, label: "padded"),
                "switch-stage:\(uuid.uuidString)",
                "Switch Stage"
            ),
            (
                .userAction(actionID: uuid, label: ""),
                .userAction(actionID: uuid, label: "   "),
                .userAction(actionID: uuid, label: "  padded  "),
                .userAction(actionID: uuid, label: nil),
                .userAction(actionID: uuid, label: "padded"),
                "user-action:\(uuid.uuidString)",
                "User Action"
            )
        ]

        for entry in cases {
            #expect(entry.empty.actionIdentifier == entry.prefix)
            #expect(entry.whitespace.actionIdentifier == entry.prefix)
            #expect(entry.padded.actionIdentifier == "\(entry.prefix):padded")

            #expect(entry.empty.displayTitle == entry.fallbackTitle)
            #expect(entry.whitespace.displayTitle == entry.fallbackTitle)
            #expect(entry.padded.displayTitle == "padded")

            #expect(SnapWheelActionTarget(actionIdentifier: entry.empty.actionIdentifier) == entry.canonicalNil)
            #expect(SnapWheelActionTarget(actionIdentifier: "\(entry.prefix):   ") == entry.canonicalNil)
            #expect(SnapWheelActionTarget(actionIdentifier: "\(entry.prefix):  padded  ") == entry.canonicalPadded)
            #expect(SnapWheelActionTarget(actionIdentifier: entry.padded.actionIdentifier) == entry.canonicalPadded)
        }
    }

    // MARK: - Part 3: Switcher Focus / App Launch & AIStaging NSTextView IME

    @Test("Switcher ⌘F / typing activates interactive search and bumps searchFocusGeneration")
    @MainActor
    func switcherFocusSearchEventAndTypingFocusGeneration() async throws {
        let dir = try makeTempDir("switcher_focus")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Home", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isInteractiveMode == false)
        #expect(controller.searchFocusGeneration == 0)

        // Verify LiveSwitcherInputMonitor.translateKeyEvent maps real ⌘F NSEvent to .focusSearch
        let cmdFEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "f",
                charactersIgnoringModifiers: "f",
                isARepeat: false,
                keyCode: 3
            )
        )
        #expect(LiveSwitcherInputMonitor.translateKeyEvent(cmdFEvent, modifiers: [.command]) == .focusSearch)

        // ⌘F (.focusSearch) activates interactive mode & increments searchFocusGeneration
        #expect(inputMonitor.emitKeyDown(.focusSearch, modifiers: [.command]) == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.searchFocusGeneration == 1)
        #expect(controller.viewModel.searchFocusGeneration == 1)

        // Typing from non-interactive mode also activates interactive search & increments searchFocusGeneration
        controller.dismiss()
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        let genBeforeType = controller.searchFocusGeneration
        #expect(inputMonitor.emitKeyDown(.character("s")) == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.searchFocusGeneration == genBeforeType + 1)
        #expect(controller.searchQuery == "s")
    }

    @Test("SwitcherController with orderPanelsOnScreen: true preserves quick-switch and collapses select-all on first typed character")
    @MainActor
    func switcherOnScreenQuickSwitchPreservedAndTypingCollapsesSelectAll() async throws {
        let dir = try makeTempDir("switcher_onscreen_quickswitch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Home", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: true
        )
        defer { controller.teardown() }

        // 1. Non-interactive quick-switch on screen must NOT auto-focus TextField or flip isInteractiveMode.
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isInteractiveMode == false)
        #expect(controller.searchFocusGeneration == 0)

        try await Task.sleep(for: .milliseconds(120))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                continuation.resume()
            }
        }

        #expect(controller.isInteractiveMode == false)
        #expect(controller.searchFocusGeneration == 0)
        #expect(controller.activePanel?.canBecomeKey == false)
        #expect(!(controller.activePanel?.firstResponder is NSTextView))

        controller.handleModifierFlagsChanged([])
        for _ in 0..<6 {
            await Task.yield()
        }
        #expect(controller.isShowing == false)
        #expect(harness.windowAccessibility.operations.contains(.raise(w2.windowID)))

        // 2. Typing first character transitions to interactive mode, mounts TextField, and places caret at end without select-all.
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(inputMonitor.emitKeyDown(.character("t")) == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.searchFocusGeneration == 1)
        #expect(controller.searchQuery == "t")

        var focusedTextView: NSTextView?
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(25))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    continuation.resume()
                }
            }
            if let textView = controller.activePanel?.firstResponder as? NSTextView,
               textView.selectedRange() == NSRange(location: 1, length: 0) {
                focusedTextView = textView
                break
            }
        }

        #expect(controller.activePanel?.canBecomeKey == true)
        #expect(focusedTextView != nil)
        let textView = try #require(focusedTextView ?? (controller.activePanel?.firstResponder as? NSTextView))
        #expect(textView.selectedRange() == NSRange(location: 1, length: 0))
    }

    @Test("SwitcherController.ensureSearchTextFieldFirstResponder respects interactive mode, collapses select-all, and protects IME marked text")
    @MainActor
    func switcherEnsureSearchTextFieldFirstResponderAndIMEGuard() async throws {
        let dir = try makeTempDir("switcher_appkit_fallback")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Home", isFocused: true)
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: FakeSwitcherInputMonitor(),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: true
        )
        defer { controller.teardown() }

        // Non-interactive quick-switch refuses AppKit search focus fallback.
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.ensureSearchTextFieldFirstResponder() == false)
        #expect(controller.activePanel?.canBecomeKey == false)
        #expect(!(controller.activePanel?.firstResponder is NSTextView))

        // Transitioning to interactive search enables AppKit fallback and attaches NSTextView.
        controller.activateInteractiveSearch()
        controller.setSearchQuery("ab")
        var attachedTextView: NSTextView?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(25))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    continuation.resume()
                }
            }
            _ = controller.ensureSearchTextFieldFirstResponder()
            if let tv = controller.activePanel?.firstResponder as? NSTextView,
               (tv.string as NSString).length == 2 {
                attachedTextView = tv
                break
            }
        }
        let textView = try #require(attachedTextView)
        #expect(textView.window === controller.activePanel)

        // Collapse select-all when no marked text is active, and preserve active IME marked text.
        textView.setSelectedRange(NSRange(location: 0, length: 2))
        SwitcherController.collapseSelectAllIfNeeded(in: textView, moveAnyCaretToEnd: false)
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))

        textView.setMarkedText(
            "ni",
            selectedRange: NSRange(location: 1, length: 1),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText() == true)
        let markedSelectionBefore = textView.selectedRange()
        SwitcherController.collapseSelectAllIfNeeded(in: textView, moveAnyCaretToEnd: true)
        #expect(textView.hasMarkedText() == true)
        #expect(textView.selectedRange() == markedSelectionBefore)
    }

    @Test("LiveSwitcherInputMonitor ignores background NSWindow NSTextView and enforces SwitcherPanel.allowsKeyFocus")
    @MainActor
    func liveSwitcherInputMonitorCrossWindowGuard() throws {
        // 1. Non-SwitcherPanel NSWindow with active NSTextView (even with marked text) must NOT intercept Switcher keys.
        let otherWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        defer { otherWindow.close() }
        let otherTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        otherWindow.contentView?.addSubview(otherTextView)
        #expect(otherWindow.makeFirstResponder(otherTextView) == true)
        otherTextView.setMarkedText(
            "nihao",
            selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(LiveSwitcherInputMonitor.activeSwitcherSearchTextView(in: otherWindow) == nil)

        // 2. SwitcherPanel with allowsKeyFocus == false must also NOT route to NSTextView bypass.
        let switcherPanel = SwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
            cornerRadius: 16,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        switcherPanel.isReleasedWhenClosed = false
        defer { switcherPanel.close() }
        let searchTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        switcherPanel.setGlassContent(searchTextView)
        #expect(switcherPanel.makeFirstResponder(searchTextView) == true)
        switcherPanel.allowsKeyFocus = false
        #expect(LiveSwitcherInputMonitor.activeSwitcherSearchTextView(in: switcherPanel) == nil)

        let charEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "a",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: 0
            )
        )
        let leftEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 123
            )
        )
        let escEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            )
        )

        var receivedEvents: [SwitcherKeyEvent] = []
        let onKeyDown: @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool = { keyEvent, _ in
            receivedEvents.append(keyEvent)
            return true
        }

        // Background NSWindow with marked text: character + left + escape still go to Switcher onKeyDown and are consumed.
        #expect(LiveSwitcherInputMonitor.processLocalEvent(charEvent, keyWindow: otherWindow, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(leftEvent, keyWindow: otherWindow, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(escEvent, keyWindow: otherWindow, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(receivedEvents == [.character("a"), .left, .escape])

        // SwitcherPanel with allowsKeyFocus == false: character goes to onKeyDown.
        receivedEvents.removeAll()
        #expect(LiveSwitcherInputMonitor.processLocalEvent(charEvent, keyWindow: switcherPanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(receivedEvents == [.character("a")])

        // 3. SwitcherPanel with allowsKeyFocus == true: activeSwitcherSearchTextView resolves,
        // character/left pass through to NSTextView, escape is intercepted unless marked text is active.
        switcherPanel.allowsKeyFocus = true
        #expect(LiveSwitcherInputMonitor.activeSwitcherSearchTextView(in: switcherPanel) === searchTextView)

        receivedEvents.removeAll()
        #expect(LiveSwitcherInputMonitor.processLocalEvent(charEvent, keyWindow: switcherPanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) != nil)
        #expect(LiveSwitcherInputMonitor.processLocalEvent(leftEvent, keyWindow: switcherPanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) != nil)
        #expect(receivedEvents.isEmpty)

        #expect(LiveSwitcherInputMonitor.processLocalEvent(escEvent, keyWindow: switcherPanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) == nil)
        #expect(receivedEvents == [.escape])

        searchTextView.setMarkedText(
            "zhongwen",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        receivedEvents.removeAll()
        #expect(LiveSwitcherInputMonitor.processLocalEvent(escEvent, keyWindow: switcherPanel, onFlagsChanged: { _ in }, onKeyDown: onKeyDown) != nil)
        #expect(receivedEvents.isEmpty)
    }

    @Test("Switcher installedAppProvider searches non-running apps in .allWindows and launches on commit")
    @MainActor
    func switcherNonRunningAppLaunchInAllWindowsWithNonEmptyQuery() async throws {
        struct FakeInstalledAppProvider: InstalledApplicationProviding {
            let apps: [InstalledApplicationDescriptor]
            func installedApplications() -> [InstalledApplicationDescriptor] { apps }
        }

        let dir = try makeTempDir("switcher_apps")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 1,
            pid: 10,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()
        let activeStageID = harness.manager.activeStageID

        let provider = FakeInstalledAppProvider(apps: [
            InstalledApplicationDescriptor(
                bundleIdentifier: "com.apple.Safari",
                name: "Safari",
                bundleURL: URL(fileURLWithPath: "/Applications/Safari.app")
            ),
            InstalledApplicationDescriptor(
                bundleIdentifier: "com.apple.calculator",
                name: "Calculator",
                bundleURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
            ),
            InstalledApplicationDescriptor(
                bundleIdentifier: "com.apple.Notes",
                name: "Notes",
                bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app")
            )
        ])

        let launchedApps = OSAllocatedUnfairLock<[(bundleID: String, stageID: StageID?)]>(initialState: [])
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            installedAppProvider: provider,
            onLaunchInstalledApp: { app, stageID in
                launchedApps.withLock { $0.append((app.bundleIdentifier, stageID)) }
                return true
            }
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        #expect(controller.appResults.isEmpty)
        #expect(controller.flattenedItems.map(\.windowID) == [w1.windowID])

        // Query matching running Safari must NOT include Safari in appResults; query matching Calculator does.
        controller.setSearchQuery("Saf")
        #expect(controller.flattenedItems.map(\.windowID) == [w1.windowID])
        #expect(controller.appResults.isEmpty)

        controller.setSearchQuery("Calc")
        #expect(controller.flattenedItems.isEmpty)
        #expect(controller.appResults.map(\.bundleIdentifier) == ["com.apple.calculator"])
        #expect(controller.selectedAppBundleID == "com.apple.calculator")

        // Arrow navigation & commit launches Calculator into activeStageID
        let committedWindow = await controller.commitSelection()
        #expect(committedWindow == nil)
        #expect(controller.isShowing == false)
        let launched = launchedApps.withLock { $0 }
        #expect(launched.count == 1)
        #expect(launched.first?.bundleID == "com.apple.calculator")
        #expect(launched.first?.stageID == activeStageID)

        // App-windows scope suppresses installed app results
        #expect(controller.show(scope: .appWindows(bundleIdentifier: "com.apple.Safari", pid: 10), interactive: true) == true)
        controller.setSearchQuery("Calc")
        #expect(controller.appResults.isEmpty)
    }

    @Test("AIStagingView NSTextView tracks mid-string UTF-16 cursor and guards CJK IME marked text")
    @MainActor
    func aiStagingNSTextViewTracksMidStringCursorAndGuardsMarkedText() async throws {
        let dir = try makeTempDir("aistaging_ime")
        defer { try? FileManager.default.removeItem(at: dir) }

        let safariWindow = M7TestFixtures.makeTrackedWindow(
            id: 401,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs"
        )
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: dir, initialWindows: [safariWindow])
        let panelController = AIStagingPanelController(
            manager: harness.aiManager,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { panelController.teardown() }

        let vm = panelController.viewModel
        let hosting = NSHostingView(rootView: AIStagingView(viewModel: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        hosting.layoutSubtreeIfNeeded()

        let textView = try #require(findSubview(ofType: AIStagingPromptNSTextView.self, in: hosting))

        // 1. Mid-sentence edit at UTF-16 offset 13 ("Move @app:Saf" | " to Work")
        textView.string = "Move @app:Saf to Work"
        textView.setSelectedRange(NSRange(location: 13, length: 0))
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))

        #expect(vm.promptText == "Move @app:Saf to Work")
        #expect(vm.mentionSuggestions.count == 1)
        #expect(vm.mentionSuggestions.first?.insertText == "@app:Safari")

        // Moving caret away from @mention clears autocomplete suggestions via textViewDidChangeSelection
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        textView.delegate?.textViewDidChangeSelection?(Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
        #expect(vm.mentionSuggestions.isEmpty)

        // Move back to offset 13 and insert mention -> caret lands right after "@app:Safari ", not end of string
        textView.setSelectedRange(NSRange(location: 13, length: 0))
        textView.delegate?.textViewDidChangeSelection?(Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
        let suggestion = try #require(vm.mentionSuggestions.first)
        vm.insertMentionSuggestion(suggestion)
        try await Task.sleep(for: .milliseconds(20))
        hosting.layoutSubtreeIfNeeded()

        #expect(vm.promptText == "Move @app:Safari  to Work")
        #expect(textView.string == "Move @app:Safari  to Work")
        #expect(textView.selectedRange().location == ("Move @app:Safari " as NSString).length)

        // 2. Active CJK IME composition (hasMarkedText() == true) prevents clobbering and suppresses premature updates
        let baselinePrompt = vm.promptText
        textView.setMarkedText(
            "nihao",
            selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText() == true)
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))
        #expect(vm.promptText == baselinePrompt)

        // External prompt change while marked text is active must NOT clobber in-flight IME composition
        vm.updatePromptText("External change ignored while composing", cursorUTF16Offset: 0)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.hasMarkedText() == true)

        // Committing IME composition unmarks and syncs cleanly
        textView.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText() == false)
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))
        #expect(vm.promptText.contains("你好"))
    }

    // MARK: - Part 4: Unified HotkeyRouter Deduplication & Non-Repeat Guards

    @Test("HotkeyRouter deduplicates MagicKey double-tap + Superkey tap fallback + Carbon within 80ms")
    func hotkeyRouterDeduplicatesMagicKeySuperkeyAndCarbon() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let magic = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                superkeyModifiers: [.control, .option],
                doubleTapModifiers: .command,
                doubleTapWindow: 0.30,
                doubleTapAction: .showSnapWheel
            )
        )
        let superkeyConfig = ShortcutSuperkeyConfig(
            isEnabled: true,
            preset: .custom,
            customModifiers: [.command],
            tapFallbackAction: .showSnapWheel
        )
        let preset = ShortcutPreset.builtIn(.minimal, superkey: superkeyConfig)
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            magicKeyManager: magic,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // Double-tap Command fires BOTH MagicKey double-tap and Superkey tap fallback on final release -> deduplicated to 1
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.00))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.05))
        dispatcher.clear() // Ignore first single-tap Superkey release; test simultaneous MagicKey + Superkey on 2nd release
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.15))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.20))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel])
        router.stop()

        // MagicKey double-tap vs Carbon for the same action within <80ms -> deduplicated
        let dispatcher2 = RecordingActionDispatcher()
        let carbon2 = FakeCarbonHotKeyRegister()
        let tap2 = FakeEventTapManager()
        let toggleCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.control, .option])
        let togglePreset = ShortcutPreset(
            id: "toggle-dedup",
            name: "Toggle Dedup",
            bindings: [ShortcutBinding(action: .toggleStagesBar, combo: toggleCombo, isEnabled: true)]
        )
        let magicStages = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                doubleTapModifiers: .option,
                doubleTapWindow: 0.30,
                doubleTapAction: .toggleStagesBar
            )
        )
        let router2 = HotkeyRouter(
            preset: togglePreset,
            carbonManager: carbon2,
            eventTapManager: tap2,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false),
            magicKeyManager: magicStages,
            actionDispatcher: dispatcher2
        )
        try router2.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router2.stop() }

        #expect(carbon2.trigger(combo: toggleCombo) == true)
        _ = tap2.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.option], timestamp: 1_000_000_002.00))
        _ = tap2.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_002.05))
        _ = tap2.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.option], timestamp: 1_000_000_002.15))
        _ = tap2.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_002.20))
        #expect(dispatcher2.dispatchedActions == [.toggleStagesBar])
        router2.stop()

        // Superkey tap fallback vs Carbon for the same action within <80ms -> deduplicated
        let dispatcher3 = RecordingActionDispatcher()
        let carbon3 = FakeCarbonHotKeyRegister()
        let tap3 = FakeEventTapManager()
        let superkeyPreset = ShortcutPreset(
            id: "superkey-carbon-dedup",
            name: "Superkey Carbon Dedup",
            superkey: ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .custom,
                customModifiers: [.command],
                tapFallbackAction: .showSnapWheel
            ),
            bindings: [ShortcutBinding(action: .showSnapWheel, combo: toggleCombo, isEnabled: true)]
        )
        let router3 = HotkeyRouter(
            preset: superkeyPreset,
            carbonManager: carbon3,
            eventTapManager: tap3,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: dispatcher3
        )
        try router3.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router3.stop() }

        #expect(carbon3.trigger(combo: toggleCombo) == true)
        _ = tap3.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_004.00))
        _ = tap3.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_004.05))
        #expect(dispatcher3.dispatchedActions == [.showSnapWheel])
    }

    @Test("HotkeyRouter enforces non-repeating toggle guard while allowing Switcher hold-repeat")
    func hotkeyRouterNonRepeatingToggleGuardAndSwitcherRepeatAllowed() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let snapCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_Space), modifiers: [.option])
        let stagesCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.control, .option])
        var preset = ShortcutPreset.builtIn(.minimal)
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        preset.id = "m3-nonrepeat"
        router.applyPreset(preset)
        router.bind(snapCombo, to: .showSnapWheel)
        router.bind(stagesCombo, to: .toggleStagesBar)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // Initial press dispatches; auto-repeat is consumed without re-dispatching
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: snapCombo.keyCode, modifiers: snapCombo.modifiers, isAutoRepeat: false)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: snapCombo.keyCode, modifiers: snapCombo.modifiers, isAutoRepeat: true)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: stagesCombo.keyCode, modifiers: stagesCombo.modifiers, isAutoRepeat: false)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: stagesCombo.keyCode, modifiers: stagesCombo.modifiers, isAutoRepeat: true)) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSnapWheel, .toggleStagesBar])

        // ⌘Tab holding repeat MUST still dispatch so Switcher steps forward
        dispatcher.clear()
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command], isAutoRepeat: false)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command], isAutoRepeat: true)) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showSwitcher])
    }

    @Test("HotkeyRouter deduplicates optionStageDigitHandler against Carbon, blocks auto-repeat, and honors isRecordingShortcut")
    func hotkeyRouterOptionStageDigitDedupRepeatAndRecording() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let stage1Combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.option])
        let preset = ShortcutPreset(
            id: "opt-stage-test",
            name: "Option Stage Test",
            bindings: [ShortcutBinding(action: .switchToStage1, combo: stage1Combo, isEnabled: true)]
        )
        let magic = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                doubleTapModifiers: .command,
                doubleTapWindow: 0.30,
                doubleTapAction: .showSnapWheel
            )
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            magicKeyManager: magic,
            actionDispatcher: dispatcher
        )
        let digitEvents = OSAllocatedUnfairLock<[(stageIndex: Int, move: Bool)]>(initialState: [])
        router.setOptionStageDigitHandler { idx, move in
            digitEvents.withLock { $0.append((idx, move)) }
        }
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // 1. Extended ⌥6 invokes handler once; auto-repeat is consumed without invoking handler
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_6), modifiers: [.option], isAutoRepeat: false, timestamp: 1_000_000_000.0)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_6), modifiers: [.option], isAutoRepeat: true, timestamp: 1_000_000_000.1)) == .consume)
        #expect(digitEvents.withLock { $0.count } == 1)
        #expect(digitEvents.withLock { $0.first?.stageIndex } == 5)
        #expect(digitEvents.withLock { $0.first?.move } == false)

        // 2. Unbind .switchToStage1 from comboToAction while triggering Carbon .switchToStage1 -> live EventTap ⌥1 (timestamp > 0) within <80ms is deduplicated!
        digitEvents.withLock { $0.removeAll() }
        dispatcher.clear()
        let carbon2 = FakeCarbonHotKeyRegister()
        let tap2 = FakeEventTapManager()
        let uncoupledRouter = HotkeyRouter(
            preset: ShortcutPreset(
                id: "opt-carbon-dedup",
                name: "Option Carbon Dedup",
                bindings: [ShortcutBinding(action: .switchToStage1, combo: ShortcutKeyCombo(keyCode: UInt16(kVK_F19), modifiers: [.control, .option]), isEnabled: true)]
            ),
            carbonManager: carbon2,
            eventTapManager: tap2,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: dispatcher
        )
        uncoupledRouter.setOptionStageDigitHandler { idx, move in
            digitEvents.withLock { $0.append((idx, move)) }
        }
        try uncoupledRouter.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { uncoupledRouter.stop() }

        let f19Stage1 = ShortcutKeyCombo(keyCode: UInt16(kVK_F19), modifiers: [.control, .option])
        #expect(carbon2.trigger(combo: f19Stage1) == true)
        #expect(dispatcher.dispatchedActions == [.switchToStage1])
        #expect(tap2.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_1), modifiers: [.option], timestamp: 1_000_000_000.0)) == .consume)
        #expect(digitEvents.withLock { $0.isEmpty })

        // 3. isRecordingShortcut suppresses optionStageDigitHandler, MagicKey, and Superkey
        uncoupledRouter.isRecordingShortcut = true
        #expect(tap2.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_7), modifiers: [.option], timestamp: 1_000_000_001.0)) == .passThrough)
        #expect(digitEvents.withLock { $0.isEmpty })

        router.isRecordingShortcut = true
        dispatcher.clear()
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_005.00))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_005.05))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_005.15))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_005.20))
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("HotkeyRouter preserves synthetic timestamp == 0 non-dedup behavior while enforcing recording and auto-repeat guards")
    func hotkeyRouterSyntheticTimestampZeroPreservesNonDedupAndGuards() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let tileCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.control, .option])
        let toggleCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.control, .option])
        let preset = ShortcutPreset(
            id: "synthetic-vs-live",
            name: "Synthetic vs Live",
            bindings: [
                ShortcutBinding(action: .snapLeftHalf, combo: tileCombo, isEnabled: true),
                ShortcutBinding(action: .toggleStagesBar, combo: toggleCombo, isEnabled: true)
            ]
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // 1. Synthetic timestamp == 0 after Carbon within <80ms preserves non-dedup (T3-PW-13 semantics).
        #expect(carbon.trigger(combo: tileCombo) == true)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: tileCombo.keyCode, modifiers: tileCombo.modifiers, timestamp: 0)) == .consume)
        #expect(dispatcher.dispatchedActions == [.snapLeftHalf, .snapLeftHalf])

        // 2. Live timestamp > 0 after Carbon within <80ms deduplicates across channels.
        dispatcher.clear()
        #expect(carbon.trigger(combo: tileCombo) == true)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: tileCombo.keyCode, modifiers: tileCombo.modifiers, timestamp: 1_000_000_000.0)) == .consume)
        #expect(dispatcher.dispatchedActions == [.snapLeftHalf])

        // 3. Synthetic timestamp == 0 still enforces non-repeating toggle guard and isRecordingShortcut.
        dispatcher.clear()
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: toggleCombo.keyCode, modifiers: toggleCombo.modifiers, isAutoRepeat: false, timestamp: 0)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: toggleCombo.keyCode, modifiers: toggleCombo.modifiers, isAutoRepeat: true, timestamp: 0)) == .consume)
        #expect(dispatcher.dispatchedActions == [.toggleStagesBar])

        dispatcher.clear()
        router.isRecordingShortcut = true
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: tileCombo.keyCode, modifiers: tileCombo.modifiers, timestamp: 0)) == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }
}
