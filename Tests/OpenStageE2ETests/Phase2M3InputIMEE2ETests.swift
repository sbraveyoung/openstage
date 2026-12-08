@testable import OpenStage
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

@Suite("Phase 2 M3 Input, Shortcuts, SnapWheel & CJK IME E2E Tests (Features #7-#10)", .serialized)
@MainActor
struct Phase2M3InputIMEE2ETests {

    private static func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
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

    private static func ensureTestAppActive() {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
    }

    // MARK: - Tier 1: Functional (P2-M3-01..05)

    @Test("T1-M3-01 (P2-M3-01): StagesBarPanel toggles canBecomeKey during inline rename and protects CJK IME marked text")
    func stagesBarPanelKeyFocusAndMarkedTextProtection() async throws {
        let harness = E2EM6Harness(prefix: "p2m301")
        defer { harness.teardown() }
        try await harness.stageManager.bootstrap()

        let controller = StagesBarController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            configuration: StagesBarConfiguration(edge: .left, isAutoHideEnabled: true),
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await harness.sleepController.sleep($0) }
        )
        defer { controller.teardown() }

        let monitorID = try #require(harness.topologyProvider.connectedMonitors().first?.displayID)
        controller.show(onDisplayID: monitorID, pinned: false)
        let panel = try #require(controller.activePanel)
        #expect(panel.allowsKeyFocus == false)
        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)

        // Entering inline rename cancels hide, sets allowsKeyFocus, and suppresses cursor-outside auto-hide.
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 900, y: 450))
        #expect(controller.visibilityState == .hideScheduled(displayID: monitorID))
        await harness.sleepController.waitUntilSleepCount(1)

        controller.viewModel.beginInlineRename()
        #expect(controller.isInlineRenameActive == true)
        #expect(panel.allowsKeyFocus == true)
        #expect(panel.canBecomeKey == true)
        harness.sleepController.resumeNext()
        await Task.yield()

        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 950, y: 450))
        #expect(controller.visibilityState == .visible(displayID: monitorID, pinned: false))

        // Attach NSTextView with active CJK IME marked text -> non-forced endInlineRename preserves rename.
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        panel.contentView?.addSubview(textView)
        #expect(panel.makeFirstResponder(textView) == true)
        textView.setMarkedText(
            "nihao",
            selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(controller.hasActiveMarkedText == true)

        controller.endInlineRename(force: false)
        #expect(controller.isInlineRenameActive == true)
        #expect(panel.allowsKeyFocus == true)

        textView.unmarkText()
        #expect(controller.hasActiveMarkedText == false)
        controller.endInlineRename(force: false)
        #expect(controller.isInlineRenameActive == false)
        #expect(panel.allowsKeyFocus == false)
        #expect(panel.canBecomeKey == false)
    }

    @Test("T1-M3-02 (P2-M3-02): SnapWheel supports .otherMouseUp hold commit, toggle anti-bounce, single hover, and .userAction execution")
    func snapWheelOtherMouseUpHoldToggleSingleHoverAndUserAction() async throws {
        let workspace = E2ETempWorkspace(prefix: "p2m302")
        defer { workspace.cleanup() }

        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 101,
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876)
        )
        let dispatcher = E2ERecordingActionDispatcher()
        let actionID = UUID()
        var customConfig = SnapWheelConfiguration.defaultPreset
        customConfig.sectors[2].action = .userAction(actionID: actionID, label: "Dev Tile")

        let store = SnapWheelConfigStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            initialConfiguration: customConfig
        )
        let clockBox = OSAllocatedUnfairLock<TimeInterval>(initialState: 100.0)
        let executedActions = OSAllocatedUnfairLock<[UUID]>(initialState: [])

        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: E2EGatedWindowFrameApplier(),
                actionDispatcher: dispatcher,
                onRunUserAction: { id in
                    executedActions.withLock { $0.append(id) }
                    return true
                }
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { clockBox.withLock { $0 } }
        )
        defer { controller.teardown() }

        // 1. Single hover path check: SnapWheelView bound to live controller disables SwiftUI hover callbacks.
        let boundView = SnapWheelView(viewModel: controller.viewModel)
        #expect(boundView.onHoverLocalPoint == nil)
        #expect(boundView.onSelectSector == nil)

        // 2. Hold + middle mouse commits immediately via handleOtherMouseUp(buttonNumber: 2) executing .userAction.
        #expect(
            controller.show(
                atAppKitPoint: CGPoint(x: 720, y: 450),
                triggerMode: .hold,
                holdSource: .middleMouse
            ) == true
        )
        #expect(controller.activeTriggerMode == .hold)
        #expect(controller.activeHoldSource == .middleMouse)

        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        let middleCommit = await controller.handleOtherMouseUp(buttonNumber: 2)
        #expect(middleCommit == .execute(.userAction(actionID: actionID, label: "Dev Tile"), sectorLabel: customConfig.sectors[2].label))
        #expect(controller.isShowing == false)
        #expect(executedActions.withLock { $0 } == [actionID])

        // 3. Toggle mode ignores trigger release and <220ms anti-bounce leftMouseUp; commits/cancels >=220ms.
        #expect(controller.show(atAppKitPoint: CGPoint(x: 720, y: 450), triggerMode: .toggle) == true)
        #expect(controller.activeTriggerMode == .toggle)
        #expect(await controller.handleOtherMouseUp(buttonNumber: 2) == nil)
        clockBox.withLock { $0 += 0.10 }
        #expect(await controller.handleLeftMouseUp() == nil)
        #expect(controller.isShowing == true)

        clockBox.withLock { $0 += 0.15 }
        #expect(await controller.handleLeftMouseUp() == .cancelled)
        #expect(controller.isShowing == false)
    }

    @Test("T1-M3-03 (P2-M3-03): Switcher auto-IME focuses search on typing/⌘F without clobbering marked text and launches non-running apps")
    func switcherAutoIMEFocusAndNonRunningAppLaunch() async throws {
        Self.ensureTestAppActive()
        let harness = E2EM6Harness(
            prefix: "p2m303",
            initialWindows: [
                E2ELayoutFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Home", isFocused: true),
                E2ELayoutFixtures.makeTrackedWindow(id: 2, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")
            ],
            focusedWindowID: WindowID(1)
        )
        defer { harness.teardown() }
        try await harness.stageManager.bootstrap()
        let activeStageID = harness.stageManager.activeStageID

        let installedProvider = E2EFakeInstalledApplicationProvider(applications: [
            InstalledApplicationDescriptor(
                bundleIdentifier: "com.apple.Safari",
                name: "Safari",
                bundleURL: URL(fileURLWithPath: "/Applications/Safari.app")
            ),
            InstalledApplicationDescriptor(
                bundleIdentifier: "com.apple.calculator",
                name: "Calculator",
                bundleURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
            )
        ])
        let launchedApps = OSAllocatedUnfairLock<[(bundleID: String, stageID: StageID?)]>(initialState: [])
        let inputMonitor = E2EFakeSwitcherInputMonitor()

        let controller = SwitcherController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.applier,
            thumbnailProvider: E2EFakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: true,
            installedAppProvider: installedProvider,
            onLaunchInstalledApp: { app, stageID in
                launchedApps.withLock { $0.append((app.bundleIdentifier, stageID)) }
                return true
            }
        )
        defer { controller.teardown() }

        // 1. Non-interactive quick-switch does NOT steal key focus.
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isInteractiveMode == false)
        #expect(controller.activePanel?.canBecomeKey == false)

        // 2. Typing transitions to interactive mode, focuses NSTextView without select-all, and protects CJK marked text.
        #expect(inputMonitor.emitKeyDown(.character("C")) == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.searchFocusGeneration == 1)
        #expect(controller.searchQuery == "C")

        var focusedTextView: NSTextView?
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(25))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    continuation.resume()
                }
            }
            if let tv = controller.activePanel?.firstResponder as? NSTextView,
               tv.selectedRange() == NSRange(location: 1, length: 0) {
                focusedTextView = tv
                break
            }
        }
        let textView = try #require(focusedTextView)
        textView.setMarkedText(
            "jisuanqi",
            selectedRange: NSRange(location: 8, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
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
        var forwardedToController = false
        let passthrough = LiveSwitcherInputMonitor.processLocalEvent(
            escEvent,
            keyWindow: controller.activePanel,
            onFlagsChanged: { _ in },
            onKeyDown: { _, _ in
                forwardedToController = true
                return true
            }
        )
        #expect(passthrough != nil)
        #expect(forwardedToController == false)
        textView.unmarkText()

        // 3. Query matching non-running Calculator launches into activeStageID on commit.
        controller.setSearchQuery("Calc")
        #expect(controller.appResults.map(\.bundleIdentifier) == ["com.apple.calculator"])
        let committed = await controller.commitSelection()
        #expect(committed == nil)
        #expect(controller.isShowing == false)
        #expect(launchedApps.withLock { $0.first?.bundleID } == "com.apple.calculator")
        #expect(launchedApps.withLock { $0.first?.stageID } == activeStageID)
    }

    @Test("T1-M3-04 (P2-M3-04): AIStagingView NSTextView tracks mid-string UTF-16 selectedRange and protects CJK IME composition")
    func aiStagingNSTextViewMidStringCursorAndIMEProtection() async throws {
        let harness = E2EM7Harness(
            prefix: "p2m304",
            initialWindows: [
                E2ELayoutFixtures.makeTrackedWindow(id: 401, pid: 40, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
            ]
        )
        defer { harness.teardown() }
        try await harness.bootstrap()

        let vm = harness.panelController.viewModel
        let hosting = NSHostingView(rootView: AIStagingView(viewModel: vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        hosting.layoutSubtreeIfNeeded()

        let textView = try #require(Self.findSubview(ofType: AIStagingPromptNSTextView.self, in: hosting))
        textView.string = "Move @app:Saf to Work"
        textView.setSelectedRange(NSRange(location: 13, length: 0))
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))

        #expect(vm.promptText == "Move @app:Saf to Work")
        #expect(vm.mentionSuggestions.first?.insertText == "@app:Safari")

        let suggestion = try #require(vm.mentionSuggestions.first)
        vm.insertMentionSuggestion(suggestion)
        try await Task.sleep(for: .milliseconds(20))
        hosting.layoutSubtreeIfNeeded()
        #expect(vm.promptText == "Move @app:Safari  to Work")
        #expect(textView.selectedRange().location == ("Move @app:Safari " as NSString).length)

        // Active IME marked text blocks external prompt overwrite until composition commits.
        let baseline = vm.promptText
        textView.setMarkedText(
            "gongzuo",
            selectedRange: NSRange(location: 7, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText() == true)
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))
        #expect(vm.promptText == baseline)

        vm.updatePromptText("Should not clobber", cursorUTF16Offset: 0)
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.hasMarkedText() == true)

        textView.insertText("工作", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText() == false)
        textView.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: textView))
        #expect(vm.promptText.contains("工作"))
    }

    @Test("T1-M3-05 (P2-M3-05): Unified HotkeyRouter deduplicates MagicKey, Superkey, optionStageDigit & Carbon and enforces non-repeat toggle guard")
    func unifiedHotkeyRouterDeduplicationAndNonRepeatGuard() throws {
        let dispatcher = E2ERecordingActionDispatcher()
        let carbon = E2EFakeCarbonHotKeyRegister()
        let tap = E2EFakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let stage1Combo = ShortcutKeyCombo(keyCode: UInt16(kVK_F19), modifiers: [.control, .option])
        let toggleCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_B), modifiers: [.control, .option])
        let preset = ShortcutPreset(
            id: "p2-m3-05",
            name: "P2 M3 05",
            superkey: ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .custom,
                customModifiers: [.command],
                tapFallbackAction: .showSnapWheel
            ),
            bindings: [
                ShortcutBinding(action: .switchToStage1, combo: stage1Combo, isEnabled: true),
                ShortcutBinding(action: .toggleStagesBar, combo: toggleCombo, isEnabled: true)
            ]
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
        let digitEvents = OSAllocatedUnfairLock<[(Int, Bool)]>(initialState: [])
        router.setOptionStageDigitHandler { idx, move in
            digitEvents.withLock { $0.append((idx, move)) }
        }
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // 1. Double-tap Command fires MagicKey + Superkey together -> deduplicated to 1 action.
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.00))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.05))
        dispatcher.clear()
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_000.15))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_000.20))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel])

        // 2. Carbon .switchToStage1 followed immediately by EventTap ⌥1 -> deduplicated optionStageDigitHandler.
        dispatcher.clear()
        #expect(carbon.trigger(combo: stage1Combo) == true)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_1), modifiers: [.option], timestamp: 1_000_000_002.0)) == .consume)
        #expect(dispatcher.dispatchedActions == [.switchToStage1])
        #expect(digitEvents.withLock { $0.isEmpty })

        // 3. Auto-repeat on toggleStagesBar & optionStageDigit is suppressed, while ⌘Tab Switcher hold-repeat passes through.
        dispatcher.clear()
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: toggleCombo.keyCode, modifiers: toggleCombo.modifiers, isAutoRepeat: false)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: toggleCombo.keyCode, modifiers: toggleCombo.modifiers, isAutoRepeat: true)) == .consume)
        #expect(dispatcher.dispatchedActions == [.toggleStagesBar])

        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_6), modifiers: [.option], isAutoRepeat: false, timestamp: 1_000_000_004.0)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_6), modifiers: [.option], isAutoRepeat: true, timestamp: 1_000_000_004.1)) == .consume)
        #expect(digitEvents.withLock { $0.count } == 1)

        dispatcher.clear()
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command], isAutoRepeat: false)) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command], isAutoRepeat: true)) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showSwitcher])
    }

    // MARK: - Tier 2: Boundary & Negative Paths

    @Test("T2-M3-01: SnapWheel ignores wrong mouse button, cancels inside deadZone, and normalizes .userAction whitespace labels")
    func snapWheelNegativeButtonDeadZoneAndLabelNormalization() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2m301")
        defer { workspace.cleanup() }

        let monitor = E2ELayoutFixtures.makeMonitor(displayID: 101)
        let store = SnapWheelConfigStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: E2EFakeDisplayTopologyProvider(monitors: [monitor]),
            desktopExposure: E2EFakeDesktopExposureProvider(),
            actionExecutor: LiveSnapWheelActionExecutor(
                windowAccessibility: E2EGatedWindowFrameApplier(),
                actionDispatcher: E2ERecordingActionDispatcher()
            ),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(atAppKitPoint: CGPoint(x: 600, y: 450), triggerMode: .hold, holdSource: .middleMouse) == true)
        controller.handlePointerMoved(localAppKitPoint: CGPoint(x: 50, y: 0))
        // Side button 3 must not dismiss middle-mouse hold.
        #expect(await controller.handleOtherMouseUp(buttonNumber: 3) == nil)
        #expect(controller.isShowing == true)

        // Move back to deadZone and release middle mouse -> cancelled.
        controller.handlePointerMoved(localAppKitPoint: .zero)
        #expect(await controller.handleOtherMouseUp(buttonNumber: 2) == .cancelled)
        #expect(controller.isShowing == false)

        // .userAction target whitespace/empty label normalization + legacy Codable decode without triggerMode.
        let id = UUID()
        let emptyTarget = SnapWheelActionTarget.userAction(actionID: id, label: "   \n ")
        #expect(emptyTarget.displayTitle == "User Action")
        #expect(SnapWheelActionTarget(actionIdentifier: emptyTarget.actionIdentifier) == .userAction(actionID: id, label: nil))

        var cfg = SnapWheelConfiguration.defaultPreset
        cfg.triggerMode = .hold
        let encoded = try JSONEncoder().encode(cfg)
        var dict = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        dict.removeValue(forKey: "triggerMode")
        let legacyData = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(SnapWheelConfiguration.self, from: legacyData)
        #expect(decoded.triggerMode == .toggle)
    }

    @Test("T2-M3-02: Switcher suppresses installed appResults for running apps, empty queries, and .appWindows scope")
    func switcherInstalledAppFilterBoundaries() async throws {
        let harness = E2EM6Harness(
            prefix: "t2m302",
            initialWindows: [
                E2ELayoutFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs", isFocused: true)
            ],
            focusedWindowID: WindowID(1)
        )
        defer { harness.teardown() }
        try await harness.stageManager.bootstrap()

        let provider = E2EFakeInstalledApplicationProvider(applications: [
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.Safari", name: "Safari", bundleURL: URL(fileURLWithPath: "/Applications/Safari.app")),
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.calculator", name: "Calculator", bundleURL: URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        ])
        let controller = SwitcherController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.applier,
            thumbnailProvider: E2EFakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            installedAppProvider: provider
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        #expect(controller.appResults.isEmpty)

        controller.setSearchQuery("Saf")
        #expect(controller.appResults.isEmpty)

        #expect(controller.show(scope: .appWindows(bundleIdentifier: "com.apple.Safari", pid: 10), interactive: true) == true)
        controller.setSearchQuery("Calc")
        #expect(controller.appResults.isEmpty)
    }

    @Test("T2-M3-03: HotkeyRouter isRecordingShortcut suppresses all trigger channels and StagesBar force-end exits during IME")
    func hotkeyRecordingSuppressionAndStagesBarForceEndDuringIME() async throws {
        let dispatcher = E2ERecordingActionDispatcher()
        let carbon = E2EFakeCarbonHotKeyRegister()
        let tap = E2EFakeEventTapManager()
        let magic = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                doubleTapModifiers: .command,
                doubleTapWindow: 0.30,
                doubleTapAction: .showSnapWheel
            )
        )
        let router = HotkeyRouter(
            preset: .builtIn(.minimal),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: E2EFakeSymbolicHotKeyDriver(), observeAppTermination: false),
            magicKeyManager: magic,
            actionDispatcher: dispatcher
        )
        let digitFired = OSAllocatedUnfairLock<Bool>(initialState: false)
        router.setOptionStageDigitHandler { _, _ in digitFired.withLock { $0 = true } }
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        router.isRecordingShortcut = true
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_7), modifiers: [.option], timestamp: 1_000_000_000.0)) == .passThrough)
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_001.00))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_001.05))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1_000_000_001.15))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1_000_000_001.20))
        #expect(dispatcher.dispatchedActions.isEmpty)
        #expect(digitFired.withLock { $0 } == false)

        // StagesBar endInlineRename(force: true) exits cleanly even with active marked text.
        let harness = E2EM6Harness(prefix: "t2m303")
        defer { harness.teardown() }
        try await harness.stageManager.bootstrap()
        let stagesBar = StagesBarController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { stagesBar.teardown() }
        stagesBar.show(onDisplayID: 101, pinned: false)
        let panel = try #require(stagesBar.activePanel)
        stagesBar.beginInlineRename()
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 140, height: 24))
        panel.contentView?.addSubview(tv)
        #expect(panel.makeFirstResponder(tv) == true)
        tv.setMarkedText("ceshi", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(stagesBar.hasActiveMarkedText == true)

        stagesBar.endInlineRename(force: true)
        #expect(stagesBar.isInlineRenameActive == false)
        #expect(panel.allowsKeyFocus == false)
    }
}
