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
import Testing

@Suite("Phase 1 Input Dedup, Switcher, SnapWheel & AIStaging Baseline E2E Tests (Features #7-#10)", .serialized)
@MainActor
struct InputDedupAndIMEBaselineE2ETests {

    // MARK: - Tier 1: Functional Baseline (T1-INPUT-01..06)

    @Test("T1-INPUT-01: HotkeyRouter.isRecordingShortcut suspends Carbon registrations, pauses dispatch/MagicKey/Option+digit, and restores cleanly")
    func hotkeyRouterRecordingSuspendsAndRestoresCarbon() throws {
        let fakeCarbon = E2EFakeCarbonHotKeyRegister()
        let fakeTap = E2EFakeEventTapManager()
        let guardObj = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let magicKeyManager = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                superkeyModifiers: [.control, .option],
                doubleTapModifiers: .command,
                doubleTapWindow: 0.35,
                doubleTapAction: .showSnapWheel,
                hyperKeyCode: UInt16(kVK_F18)
            )
        )
        let spy = E2ERecordingActionDispatcher()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .option])
        let preset = ShortcutPreset(
            id: "t1-input-01",
            name: "T1-INPUT-01",
            bindings: [ShortcutBinding(action: .toggleStagesBar, combo: combo, isEnabled: true)]
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: fakeCarbon,
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: guardObj,
            magicKeyManager: magicKeyManager,
            actionDispatcher: spy
        )

        let optionDigits = OSAllocatedUnfairLock<[(Int, Bool)]>(initialState: [])
        router.setOptionStageDigitHandler { stageIndex, moveFocused in
            optionDigits.withLock { $0.append((stageIndex, moveFocused)) }
        }

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        #expect(fakeCarbon.registrations.values.contains(combo))
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions == [.toggleStagesBar])

        // Enter shortcut recording mode -> Carbon bindings suspended, EventTap passes through
        // (including Option+digit and MagicKey double-tap / hyper-key events).
        router.isRecordingShortcut = true
        #expect(router.isRecordingShortcut == true)
        #expect(fakeCarbon.registrations.isEmpty)
        #expect(fakeCarbon.trigger(combo: combo) == false)
        #expect(router.routeCombo(combo) == nil)
        let tapWhileRecording = fakeTap.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: combo.keyCode,
                modifiers: combo.modifiers,
                timestamp: 1.0
            )
        )
        #expect(tapWhileRecording == .passThrough)

        let optionDigitWhileRecording = fakeTap.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_1),
                modifiers: [.option],
                timestamp: 1.1
            )
        )
        #expect(optionDigitWhileRecording == .passThrough)
        #expect(optionDigits.withLock { $0 }.isEmpty)

        // MagicKey double-tap Command and F18 hyper key are bypassed during recording.
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 1.20)) == .passThrough)
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 1.25)) == .passThrough)
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 1.30)) == .passThrough)
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 1.35)) == .passThrough)
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_F18), modifiers: [], timestamp: 1.40)) == .passThrough)
        #expect(magicKeyManager.isHyperKeyHeld == false)
        #expect(spy.dispatchedActions == [.toggleStagesBar])

        // Exit shortcut recording mode -> Carbon bindings, Option+digit, and MagicKey resume.
        router.isRecordingShortcut = false
        #expect(router.isRecordingShortcut == false)
        #expect(fakeCarbon.registrations.values.contains(combo))
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_1), modifiers: [.option], timestamp: 2.0)) == .consume)
        #expect(optionDigits.withLock { $0 }.count == 1)
        #expect(optionDigits.withLock { $0 }.first?.0 == 0 && optionDigits.withLock { $0 }.first?.1 == false)

        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 2.10))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 2.15))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 2.20))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 2.25))
        #expect(spy.dispatchedActions == [.toggleStagesBar, .toggleStagesBar, .showSnapWheel])
    }

    @Test("T1-INPUT-02: HotkeyRouter.setOptionStageDigitHandler routes Option+1..9 and Option+Shift+1..9 cleanly")
    func optionStageDigitHandlerRouting() throws {
        let fakeTap = E2EFakeEventTapManager()
        let router = HotkeyRouter(
            preset: ShortcutPreset(id: "t1-input-02", name: "Empty", bindings: []),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: E2ERecordingActionDispatcher()
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let captured = OSAllocatedUnfairLock<[(Int, Bool)]>(initialState: [])
        router.setOptionStageDigitHandler { stageIndex, moveFocused in
            captured.withLock { $0.append((stageIndex, moveFocused)) }
        }

        let digitKeyCodes: [UInt16] = [
            UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3),
            UInt16(kVK_ANSI_4), UInt16(kVK_ANSI_5), UInt16(kVK_ANSI_6),
            UInt16(kVK_ANSI_7), UInt16(kVK_ANSI_8), UInt16(kVK_ANSI_9)
        ]

        for (index, keyCode) in digitKeyCodes.enumerated() {
            let switchDisp = fakeTap.emit(
                EventTapEventSnapshot(kind: .keyDown, keyCode: keyCode, modifiers: [.option], timestamp: Double(index + 1))
            )
            #expect(switchDisp == .consume)

            let moveDisp = fakeTap.emit(
                EventTapEventSnapshot(
                    kind: .keyDown,
                    keyCode: keyCode,
                    modifiers: [.option, .shift],
                    timestamp: Double(index + 20)
                )
            )
            #expect(moveDisp == .consume)
        }

        // Auto-repeat on Option+1 must be consumed without re-invoking the handler.
        let repeatDisp = fakeTap.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_1),
                modifiers: [.option],
                isAutoRepeat: true,
                timestamp: 50.0
            )
        )
        #expect(repeatDisp == .consume)

        let events = captured.withLock { $0 }
        #expect(events.count == 18)
        for index in 0..<9 {
            #expect(events[index * 2].0 == index && events[index * 2].1 == false)
            #expect(events[index * 2 + 1].0 == index && events[index * 2 + 1].1 == true)
        }
    }

    @Test("T1-INPUT-03: MagicKeyManager modifier double-tap and hyper-key chord route through HotkeyRouter")
    func magicKeyDoubleTapAndHyperKeyRouting() throws {
        let hyperCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_H), modifiers: [.hyper])
        let preset = ShortcutPreset(
            id: "t1-input-03",
            name: "MagicKey",
            bindings: [ShortcutBinding(action: .showSnapWheel, combo: hyperCombo, isEnabled: true)]
        )
        let magicConfig = MagicKeyConfiguration(
            isEnabled: true,
            superkeyModifiers: [.control, .option],
            doubleTapModifiers: .command,
            doubleTapWindow: 0.35,
            doubleTapAction: .toggleStagesBar,
            hyperKeyCode: UInt16(kVK_F18)
        )
        let magicKeyManager = MagicKeyManager(configuration: magicConfig)
        let fakeTap = E2EFakeEventTapManager()
        let spy = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            magicKeyManager: magicKeyManager,
            actionDispatcher: spy
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // 1. Double-tap Command within 350ms -> dispatches .toggleStagesBar
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 1.00))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 1.05))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [.command], timestamp: 1.15))
        _ = fakeTap.emit(EventTapEventSnapshot(kind: .flagsChanged, keyCode: 0, modifiers: [], timestamp: 1.20))
        #expect(spy.dispatchedActions == [.toggleStagesBar])

        // 2. Hold hyper key (F18) + press H -> injects .hyper modifier and dispatches .showSnapWheel
        let hyperDown = fakeTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_F18), modifiers: [], timestamp: 2.00))
        #expect(hyperDown == .consume)
        #expect(magicKeyManager.isHyperKeyHeld == true)

        let chordDown = fakeTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_H), modifiers: [], timestamp: 2.05))
        #expect(chordDown == .consume)

        let hyperUp = fakeTap.emit(EventTapEventSnapshot(kind: .keyUp, keyCode: UInt16(kVK_F18), modifiers: [], timestamp: 2.10))
        #expect(hyperUp == .consume)
        #expect(magicKeyManager.isHyperKeyHeld == false)
        #expect(spy.dispatchedActions == [.toggleStagesBar, .showSnapWheel])
    }

    @Test("T1-INPUT-04: SwitcherController sorts by all 4 SwitcherSortOrder modes and toggles SwitcherPanel.allowsKeyFocus")
    func switcherSortOrdersAndPanelAllowsKeyFocus() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let wAlpha = E2ELayoutFixtures.makeTrackedWindow(
            id: 4001, pid: 701, appName: "Terminal", title: "Alpha Shell", displayStableKey: monitor.stableKey, isFocused: true
        )
        let wZebra = E2ELayoutFixtures.makeTrackedWindow(
            id: 4002, pid: 702, appName: "Arc", title: "Zebra Spec", displayStableKey: monitor.stableKey
        )
        let wBeta = E2ELayoutFixtures.makeTrackedWindow(
            id: 4003, pid: 703, appName: "Notes", title: "Beta Plan", displayStableKey: monitor.stableKey
        )

        let harness = E2EM5Harness(
            prefix: "t1input04",
            monitors: [monitor],
            initialWindows: [wAlpha, wZebra, wBeta],
            focusedWindowID: wAlpha.windowID
        )
        defer { harness.teardown() }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        let stage2 = try await harness.stageManager.createStage(name: "Docs", switchToNewStage: false)
        try await harness.stageManager.assignWindow(wAlpha.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(wBeta.windowID, toStageID: stage1.id)
        try await harness.stageManager.assignWindow(wZebra.windowID, toStageID: stage2.id)

        // Non-interactive quick-switch -> allowsKeyFocus == false
        #expect(harness.switcherController.show(scope: .allWindows, interactive: false) == true)
        #expect(harness.switcherController.activePanel?.allowsKeyFocus == false)
        #expect(harness.switcherController.activePanel?.canBecomeKey == false)

        // Interactive search -> allowsKeyFocus == true
        harness.switcherController.activateInteractiveSearch()
        #expect(harness.switcherController.isInteractiveMode == true)
        #expect(harness.switcherController.activePanel?.allowsKeyFocus == true)
        #expect(harness.switcherController.activePanel?.canBecomeKey == true)

        // Promote wBeta -> wAlpha -> wZebra so MRU order [wZebra, wAlpha, wBeta] differs strictly from stageOrder [wAlpha, wBeta, wZebra].
        harness.switcherController.selectWindow(wBeta.windowID, interactive: true)
        _ = await harness.switcherController.commitSelection()
        #expect(harness.switcherController.show(scope: .allWindows, interactive: true) == true)
        harness.switcherController.selectWindow(wAlpha.windowID, interactive: true)
        _ = await harness.switcherController.commitSelection()
        #expect(harness.switcherController.show(scope: .allWindows, interactive: true) == true)
        harness.switcherController.selectWindow(wZebra.windowID, interactive: true)
        _ = await harness.switcherController.commitSelection()
        #expect(harness.switcherController.show(scope: .allWindows, interactive: true) == true)

        // Test ungrouped sort orders across .appName, .windowTitle, .stageOrder, .mru
        harness.switcherController.setGroupingMode(.ungrouped)
        harness.switcherController.setSortOrder(.appName)
        #expect(harness.switcherController.flattenedItems.map(\.appName) == ["Arc", "Notes", "Terminal"])

        harness.switcherController.setSortOrder(.windowTitle)
        #expect(harness.switcherController.flattenedItems.map(\.title) == ["Alpha Shell", "Beta Plan", "Zebra Spec"])

        harness.switcherController.setSortOrder(.stageOrder)
        #expect(harness.switcherController.flattenedItems.map(\.windowID) == [wAlpha.windowID, wBeta.windowID, wZebra.windowID])

        harness.switcherController.setSortOrder(.mru)
        #expect(harness.switcherController.flattenedItems.map(\.windowID) == [wZebra.windowID, wAlpha.windowID, wBeta.windowID])
    }

    @Test("T1-INPUT-05: AIStagingViewModel mid-string cursorUTF16Offset @mention + AIStagingPanelController show/toggle/undo")
    func aiStagingMidStringMentionAndPanelControllerLifecycle() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 4101,
            pid: 710,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let harness = E2EM7Harness(
            prefix: "t1input05",
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try harness.stageManager.renameStage(id: stage1.id, name: "Work")

        let controller = harness.panelController
        let vm = controller.viewModel
        let panel = controller.show(initialPrompt: "Organize  windows cleanly")
        #expect(controller.isVisible == true)
        #expect(panel.canBecomeKey == true)
        #expect(vm.promptText == "Organize  windows cleanly")

        // Insert "@Sa" at mid-string cursor offset (right after "Organize ")
        let midText = "Organize @Sa windows cleanly"
        let cursorOffset = "Organize @Sa".utf16.count
        vm.updatePromptText(midText, cursorUTF16Offset: cursorOffset)
        #expect(!vm.mentionSuggestions.isEmpty)
        let safariSuggestion = try #require(vm.mentionSuggestions.first { $0.insertText.contains("Safari") })
        vm.insertMentionSuggestion(safariSuggestion)
        #expect(vm.promptText.contains("@app:Safari"))
        #expect(vm.promptText.contains("windows cleanly"))

        // Submit, execute, and undo via AIStagingPanelController tasks
        try harness.byoTransport.saveAPIKey("sk-midstring-test", for: .openAI)
        let planBody: [String: Any] = [
            "id": "chatcmpl-t1input05",
            "choices": [
                [
                    "message": [
                        "role": "assistant",
                        "content": #"{"summary":"Rename stage","actions":[{"type":"renameStage","stageName":"Work","newName":"AI Work"}],"warnings":[]}"#
                    ]
                ]
            ]
        ]
        try harness.httpTransport.enqueueResponse(statusCode: 200, jsonObject: planBody)

        controller.launchSubmitTask()
        await controller.waitForPendingTasks()
        #expect(vm.pendingPlan?.steps.count == 1)

        controller.launchExecuteTask()
        await controller.waitForPendingTasks()
        #expect(harness.stageManager.stage(for: stage1.id)?.name == "AI Work")
        #expect(vm.canUndo == true)

        controller.launchUndoTask()
        await controller.waitForPendingTasks()
        #expect(harness.stageManager.stage(for: stage1.id)?.name == "Work")
        #expect(vm.canUndo == false)

        controller.toggle()
        #expect(controller.isVisible == false)
        controller.toggle(initialPrompt: "Reopened")
        #expect(controller.isVisible == true)
        #expect(vm.promptText == "Reopened")
    }

    @Test("T1-INPUT-06: SnapWheelActionTarget round-trips Codable and actionIdentifier across bentoPreset, moveToStage, switchStage, and snapZone")
    func snapWheelActionTargetSerializationRoundTrip() throws {
        let presetID = UUID()
        let stageID = StageID()
        let targets: [SnapWheelActionTarget] = [
            .snapZone(.centerThird),
            .shortcut(.retileStage),
            .bentoPreset(presetID: presetID, label: "Focus Split"),
            .moveToStage(stageID: stageID, label: "Research"),
            .switchStage(stageID: stageID, label: "Coding"),
            .submenuOnly
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for target in targets {
            let parsedFromIdentifier = SnapWheelActionTarget(actionIdentifier: target.actionIdentifier)
            #expect(parsedFromIdentifier == target, "Identifier round-trip failed for \(target.actionIdentifier)")

            let data = try encoder.encode(target)
            let decoded = try decoder.decode(SnapWheelActionTarget.self, from: data)
            #expect(decoded == target)
        }
    }

    // MARK: - Tier 2: Boundary & Negative Input Cases (T2-INPUT-01..06)

    @Test("T2-INPUT-01: HotkeyRouter deduplicates Carbon + EventTap within 80ms and dispatches both beyond 80ms")
    func hotkeyRouterDualChannel80msDeduplication() async throws {
        let fakeCarbon = E2EFakeCarbonHotKeyRegister()
        let fakeTap = E2EFakeEventTapManager()
        let spy = E2ERecordingActionDispatcher()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_D), modifiers: [.command, .option])
        let router = HotkeyRouter(
            preset: ShortcutPreset(
                id: "t2-input-01",
                name: "Dedup",
                bindings: [ShortcutBinding(action: .retileStage, combo: combo, isEnabled: true)]
            ),
            carbonManager: fakeCarbon,
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: spy
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        // 1. EventTap live press followed immediately (<80ms) by Carbon -> fires ONCE.
        let disp = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: combo.keyCode, modifiers: combo.modifiers, timestamp: 10.0)
        )
        #expect(disp == .consume)
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions.count == 1)

        // 2. Wait past 80ms dedup window -> reverse order (Carbon -> EventTap live within <80ms) also fires ONCE.
        try await Task.sleep(for: .milliseconds(110))
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions.count == 2)
        let reverseDisp = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: combo.keyCode, modifiers: combo.modifiers, timestamp: 10.5)
        )
        #expect(reverseDisp == .consume)
        #expect(spy.dispatchedActions.count == 2)

        // 3. Wait past 80ms -> non-live synthetic events (timestamp == 0, isLiveEvent == false) do NOT deduplicate against Carbon.
        try await Task.sleep(for: .milliseconds(110))
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions.count == 3)
        let syntheticTapDisp = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: combo.keyCode, modifiers: combo.modifiers, timestamp: 0)
        )
        #expect(syntheticTapDisp == .consume)
        #expect(spy.dispatchedActions.count == 4)

        try await Task.sleep(for: .milliseconds(110))
        #expect(fakeTap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: combo.keyCode, modifiers: combo.modifiers, timestamp: 0)) == .consume)
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions.count == 6)
    }

    @Test("T2-INPUT-02: HotkeyRouter suppresses auto-repeat on all 9 toggle actions while allowing non-toggle repeats")
    func hotkeyRouterNonRepeatingToggleGuard() throws {
        let nonRepeatingToggles: [ShortcutAction] = [
            .toggleStagesBar,
            .toggleAutoTile,
            .toggleWindowFloat,
            .toggleWindowTileIgnore,
            .showSnapWheel,
            .openAIStaging,
            .openSettings,
            .createStage,
            .closeStage
        ]
        #expect(nonRepeatingToggles.count == 9)

        var bindings: [ShortcutBinding] = nonRepeatingToggles.enumerated().map { idx, action in
            ShortcutBinding(
                action: action,
                combo: ShortcutKeyCombo(keyCode: UInt16(idx + 1), modifiers: [.command, .control]),
                isEnabled: true
            )
        }
        let repeatAllowedCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command, .control])
        bindings.append(ShortcutBinding(action: .snapLeftHalf, combo: repeatAllowedCombo, isEnabled: true))

        let fakeTap = E2EFakeEventTapManager()
        let spy = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: ShortcutPreset(id: "t2-input-02", name: "RepeatGuard", bindings: bindings),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: spy
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        for (idx, action) in nonRepeatingToggles.enumerated() {
            let keyCode = UInt16(idx + 1)
            _ = fakeTap.emit(
                EventTapEventSnapshot(
                    kind: .keyDown, keyCode: keyCode, modifiers: [.command, .control], isAutoRepeat: false, timestamp: Double(idx + 1)
                )
            )
            _ = fakeTap.emit(
                EventTapEventSnapshot(
                    kind: .keyDown, keyCode: keyCode, modifiers: [.command, .control], isAutoRepeat: true, timestamp: Double(idx + 10)
                )
            )
            let countForAction = spy.dispatchedActions.filter { $0 == action }.count
            #expect(countForAction == 1, "Auto-repeat should be suppressed for \(action.rawValue)")
        }

        // Non-toggle action .snapLeftHalf still dispatches on repeat.
        _ = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: repeatAllowedCombo.keyCode, modifiers: repeatAllowedCombo.modifiers, isAutoRepeat: false, timestamp: 30.0)
        )
        _ = fakeTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: repeatAllowedCombo.keyCode, modifiers: repeatAllowedCombo.modifiers, isAutoRepeat: true, timestamp: 30.1)
        )
        #expect(spy.dispatchedActions.filter { $0 == .snapLeftHalf }.count == 2)
    }

    @Test("T2-INPUT-03: KeyRecorderNSView rejects macOS Spotlight Cmd+Space conflict, cancels on Escape, and clears on Delete")
    func keyRecorderConflictEscapeAndDeleteBoundaries() {
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: E2EFakeEventTapManager(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: E2ERecordingActionDispatcher()
        )

        let existingCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .shift])
        let recorder = KeyRecorderNSView(combo: existingCombo, forceVisualEffectFallback: true)
        recorder.onConflictCheck = { candidate in
            router.conflictDescription(for: candidate)
        }

        recorder.beginRecording()
        #expect(recorder.isRecording == true)

        let spotlightCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_Space), modifiers: [.command])
        let spotlightOutcome = recorder.processKeyInput(keyCode: spotlightCombo.keyCode, modifiers: spotlightCombo.modifiers)
        if case let .rejectedConflict(message) = spotlightOutcome {
            #expect(message.localizedCaseInsensitiveContains("Spotlight"))
        } else {
            Issue.record("Expected .rejectedConflict for Cmd+Space, got \(spotlightOutcome)")
        }
        #expect(recorder.isRecording == true)
        #expect(recorder.combo == existingCombo)

        // Escape cancels without changing existing combo
        let escOutcome = recorder.processKeyInput(keyCode: UInt16(kVK_Escape), modifiers: [])
        #expect(escOutcome == .cancelled)
        #expect(recorder.isRecording == false)
        #expect(recorder.combo == existingCombo)

        // Delete clears binding
        recorder.beginRecording()
        let delOutcome = recorder.processKeyInput(keyCode: UInt16(kVK_Delete), modifiers: [])
        #expect(delOutcome == .cleared)
        #expect(recorder.combo == nil)
    }

    @Test("T2-INPUT-04: Switcher FuzzyMatcher handles CJK UTF-8 queries and SwitcherController clamps gridColumns to 1...8")
    func switcherCJKFuzzyMatchingAndGridColumnsClamping() async throws {
        let cjkMatch = FuzzyMatcher.bestMatch(
            query: "笔记",
            appName: "备忘录",
            title: "每日工作笔记整理",
            stageName: "工作区"
        )
        #expect(cjkMatch != nil)
        #expect((cjkMatch?.score ?? 0) > 0)
        #expect((cjkMatch?.titleMatchedIndices.count ?? 0) == 2)

        let noMatch = FuzzyMatcher.bestMatch(
            query: "不存在的标题XYZ",
            appName: "备忘录",
            title: "每日工作笔记整理",
            stageName: "工作区"
        )
        #expect(noMatch == nil)

        let harness = E2EM5Harness(prefix: "t2input04", gridColumns: 0)
        defer { harness.teardown() }
        #expect(harness.switcherController.gridColumns == 1)

        harness.switcherController.setGridColumns(-5)
        #expect(harness.switcherController.gridColumns == 1)

        harness.switcherController.setGridColumns(99)
        #expect(harness.switcherController.gridColumns == 8)

        harness.switcherController.setGridColumns(3)
        #expect(harness.switcherController.gridColumns == 3)
        #expect(harness.switcherController.viewModel.gridColumns == 3)
    }

    @Test("T2-INPUT-05: AIStagingViewModel safely handles empty, index-0, and unresolved @mention queries")
    func aiStagingEmptyAndUnresolvedMentions() async throws {
        let harness = E2EM7Harness(prefix: "t2input05")
        defer { harness.teardown() }
        try await harness.bootstrap()

        let vm = harness.panelController.viewModel
        vm.updatePromptText("", cursorUTF16Offset: 0)
        #expect(vm.mentionSuggestions.isEmpty)

        vm.updatePromptText("@", cursorUTF16Offset: 1)
        #expect(!vm.mentionSuggestions.isEmpty)

        vm.updatePromptText("Arrange @UnknownAppXYZ123 into @Stage:NonexistentStage999", cursorUTF16Offset: 12)
        let report = try #require(vm.mentionResolution)
        #expect(!report.unresolvedMentions.isEmpty)
        #expect(report.resolvedEntities.isEmpty)

        let fallbackSuggestion = AIMentionSuggestion(
            kind: .stage,
            title: "Stage 1",
            subtitle: "Stage",
            insertText: "@Stage:\"Stage 1\"",
            entity: AIResolvedEntity(
                id: "stage:fallback",
                kind: .stage,
                mentionText: "@Stage:\"Stage 1\"",
                displayLabel: "Stage 1",
                stageID: harness.stageManager.stages.first?.id
            )
        )
        vm.insertMentionSuggestion(fallbackSuggestion)
        #expect(vm.promptText.contains("@Stage:\"Stage 1\""))
    }

    @Test("T2-INPUT-06: SnapWheelController clamps frame at monitor corners and SnapWheelConfiguration.validate catches invalid configs")
    func snapWheelEdgeClampingAndConfigValidation() throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            primaryDisplayHeight: 800
        )
        let harness = E2EM5Harness(prefix: "t2input06", monitors: [monitor])
        defer { harness.teardown() }

        // Top-left corner anchor must clamp strictly inside appKitVisibleFrame
        #expect(harness.snapWheelController.show(atAppKitPoint: CGPoint(x: 5, y: 795), monitor: monitor) == true)
        #expect(monitor.appKitVisibleFrame.contains(harness.snapWheelController.wheelFrame))
        harness.snapWheelController.dismiss()

        // Bottom-right corner anchor must clamp strictly inside appKitVisibleFrame
        #expect(harness.snapWheelController.show(atAppKitPoint: CGPoint(x: 1278, y: 2), monitor: monitor) == true)
        #expect(monitor.appKitVisibleFrame.contains(harness.snapWheelController.wheelFrame))
        harness.snapWheelController.dismiss()

        // Invalid radii ordering: deadZone >= inner, inner >= outer, negative dwell, empty label, submenuOnly w/ 0 subitems, >12 sectors
        var badRadii = SnapWheelConfiguration.defaultPreset
        badRadii.deadZoneRadius = 100
        badRadii.innerRingRadius = 80
        badRadii.outerRingRadius = 70
        badRadii.antiMisfireDwellMilliseconds = -10
        let radiiErrors = badRadii.validate()
        #expect(radiiErrors.contains {
            if case .invalidRadiiOrdering = $0 { return true }
            return false
        })
        #expect(radiiErrors.contains(.negativeDwellMilliseconds(-10)))

        var badSubmenu = SnapWheelConfiguration.defaultPreset
        badSubmenu.sectors[0].label = "   "
        badSubmenu.sectors[0].action = .submenuOnly
        badSubmenu.sectors[0].subItems = []
        let subErrors = badSubmenu.validate()
        #expect(subErrors.contains(.emptyLabel(sectorID: badSubmenu.sectors[0].id)))
        #expect(subErrors.contains(.submenuOnlyWithoutSubItems(sectorID: badSubmenu.sectors[0].id)))

        var tooMany = SnapWheelConfiguration.defaultPreset
        tooMany.sectors = (0..<13).map { idx in
            SnapWheelSector(orderIndex: idx, label: "S\(idx)", action: .snapZone(.center))
        }
        #expect(tooMany.validate().contains(.invalidSectorCount(13)))
    }
}
