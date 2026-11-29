@testable import OpenStageSystem
@preconcurrency import Carbon.HIToolbox
import Foundation
import Testing

@Suite("M4 Shortcut Actions, Presets & Router")
struct M4ShortcutActionAndRouterTests {
    @Test("ShortcutAction defines exactly 65 unique cases across all 7 categories")
    func shortcutActionHas65UniqueCases() {
        let all = ShortcutAction.allCases
        #expect(all.count == 68)
        #expect(Set(all.map(\.rawValue)).count == 68)

        let coveredCategories = Set(all.map(\.category))
        #expect(coveredCategories == Set(ShortcutActionCategory.allCases))
        for action in all {
            #expect(!action.displayTitle.isEmpty)
        }
    }

    @Test("ShortcutModifiers conversions align with Carbon and CGEventFlags")
    func modifierBitmaskConversions() {
        let mods: ShortcutModifiers = [.command, .option, .control, .shift]
        #expect(mods.symbolString == "⌃⌥⇧⌘")
        #expect(ShortcutModifiers(carbonModifiers: mods.carbonModifiers) == mods)
        #expect(ShortcutModifiers(cgEventFlags: mods.cgEventFlags) == mods)
    }

    @Test("All 65 ShortcutActions route through HotkeyRouter to ActionDispatching")
    func all65ActionsRouteThroughHotkeyRouter() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardMock = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let bindings: [ShortcutBinding] = ShortcutAction.allCases.enumerated().map { idx, action in
            ShortcutBinding(
                action: action,
                combo: ShortcutKeyCombo(keyCode: UInt16(100 + idx), modifiers: [.command, .option]),
                isEnabled: true
            )
        }
        let preset = ShortcutPreset(id: "all65", name: "All 65", bindings: bindings)
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardMock,
            actionDispatcher: dispatcher
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        for binding in bindings {
            if let combo = binding.combo {
                if !carbon.trigger(combo: combo) {
                    _ = tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: combo.keyCode, modifiers: combo.modifiers))
                }
            }
        }

        #expect(dispatcher.dispatchedActions.count == 68)
        #expect(Set(dispatcher.dispatchedActions) == Set(ShortcutAction.allCases))
        router.stop()
    }

    @Test("isRecordingShortcut suppresses hotkey and switcher routing until cleared")
    func recordingModeSuppressesDispatch() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let hotKeyGuard = SymbolicHotKeyGuard(driver: guardDriver, observeAppTermination: false)

        let router = HotkeyRouter(
            preset: .builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)

        router.isRecordingShortcut = true
        let blockedDisposition = tap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])
        )
        #expect(blockedDisposition == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)

        router.isRecordingShortcut = false
        let consumedDisposition = tap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])
        )
        #expect(consumedDisposition == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher])

        router.stop()
        #expect(guardDriver.currentState(.commandTabForward) == true)
        #expect(guardDriver.currentState(.commandBacktick) == true)
    }

    @Test("ShortcutPresetStore persists and reloads active & custom presets with schemaVersion in isolated UserDefaults")
    func presetStoreRoundtrip() throws {
        let suiteName = "com.openstage.tests.presets.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ShortcutPresetStore(userDefaults: defaults)
        let rectangle = ShortcutPreset.builtIn(.rectangleCompatible)
        try store.saveActivePreset(rectangle)

        let loaded = store.loadActivePreset()
        #expect(loaded.id == BuiltInShortcutPresetKind.rectangleCompatible.rawValue)
        #expect(loaded.schemaVersion == ShortcutPreset.currentSchemaVersion)
        #expect(loaded.binding(for: .snapLeftHalf)?.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option]))

        var custom = rectangle
        custom.id = "custom-1"
        custom.name = "My Custom"
        try store.saveCustomPreset(custom)
        #expect(store.loadCustomPresets().map(\.id) == ["custom-1"])
    }

    @Test("ShortcutSuperkey supports chord combination and tap-alone fallback without false triggers")
    func superkeyChordAndTapFallback() {
        let superkey = ShortcutSuperkey(
            config: ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .controlOption,
                tapFallbackAction: .showSnapWheel
            )
        )

        // Tap-alone triggers fallback on release
        #expect(superkey.handleFlagsChanged([.control, .option]) == nil)
        #expect(superkey.isActive == true)
        #expect(superkey.handleFlagsChanged([]) == .showSnapWheel)
        #expect(superkey.isActive == false)

        // Chord with key suppresses tap-alone fallback
        #expect(superkey.handleFlagsChanged([.control, .option]) == nil)
        let combo = superkey.handleKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: [.control, .option])
        #expect(combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_C), modifiers: [.control, .option]))
        #expect(superkey.handleFlagsChanged([]) == nil)
    }

    @Test("MagicKeyManager detects modifier double-tap and cancels on intervening key press")
    func magicKeyDoubleTapAndCancellation() {
        let magic = MagicKeyManager(
            configuration: MagicKeyConfiguration(
                isEnabled: true,
                superkeyModifiers: [.control, .option],
                doubleTapModifiers: .command,
                doubleTapWindow: 0.30,
                hyperKeyCode: UInt16(kVK_F18)
            )
        )

        // Clean Command double-tap
        _ = magic.handleFlagsChanged(modifiers: [.command], timestamp: 1.00)
        _ = magic.handleFlagsChanged(modifiers: [], timestamp: 1.05)
        _ = magic.handleFlagsChanged(modifiers: [.command], timestamp: 1.15)
        let events = magic.handleFlagsChanged(modifiers: [], timestamp: 1.20)
        #expect(events.contains(.modifierDoubleTap(modifiers: .command)))

        // Intervening key between taps cancels double-tap
        _ = magic.handleFlagsChanged(modifiers: [.command], timestamp: 2.00)
        _ = magic.handleFlagsChanged(modifiers: [], timestamp: 2.05)
        _ = magic.handleKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: [], isRepeat: false)
        _ = magic.handleFlagsChanged(modifiers: [.command], timestamp: 2.15)
        let cancelledEvents = magic.handleFlagsChanged(modifiers: [], timestamp: 2.20)
        #expect(!cancelledEvents.contains(.modifierDoubleTap(modifiers: .command)))

        // Hyper key injects [.command, .option, .control, .shift] while held
        let hyperPress = magic.handleKeyDown(keyCode: UInt16(kVK_F18), modifiers: [], isRepeat: false)
        #expect(hyperPress.consumedByHyperKey == true)
        let chord = magic.handleKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: [], isRepeat: false)
        #expect(chord.consumedByHyperKey == false)
        #expect(chord.effectiveModifiers == .hyper)
        let hyperUp = magic.handleKeyUp(keyCode: UInt16(kVK_F18))
        #expect(hyperUp.consumedByHyperKey == true)
        #expect(hyperUp.tappedWithoutChord == false)
    }

    @Test("All built-in presets including yabaiVimStyle have zero duplicate enabled key combos")
    func builtInPresetsHaveZeroComboCollisions() {
        for kind in BuiltInShortcutPresetKind.allCases {
            let preset = ShortcutPreset.builtIn(kind)
            let enabledCombos = preset.bindings.compactMap { $0.isEnabled ? $0.combo : nil }
            let uniqueCombos = Set(enabledCombos)
            #expect(enabledCombos.count == uniqueCombos.count, "Collision in preset \(kind.rawValue)")
        }

        let yabai = ShortcutPreset.builtIn(.yabaiVimStyle)
        #expect(yabai.binding(for: .focusTileDown)?.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_J), modifiers: [.control, .option]))
        #expect(yabai.binding(for: .focusTileUp)?.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option]))
        #expect(yabai.binding(for: .snapBottomLeftQuarter)?.isEnabled == false)
        #expect(yabai.binding(for: .snapBottomRightQuarter)?.isEnabled == false)
    }

    @Test("ShortcutPresetStore.saveCustomPreset preserves all presets under concurrent saves")
    func shortcutPresetStoreConcurrentCustomSaves() throws {
        let suiteName = "com.openstage.tests.concurrent.presets.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ShortcutPresetStore(userDefaults: defaults)
        let base = ShortcutPreset.builtIn(.minimal)
        let count = 16

        DispatchQueue.concurrentPerform(iterations: count) { idx in
            var custom = base
            custom.id = "custom-\(idx)"
            custom.name = "Custom \(idx)"
            try? store.saveCustomPreset(custom)
        }

        let loadedIDs = Set(store.loadCustomPresets().map(\.id))
        let expectedIDs = Set((0..<count).map { "custom-\($0)" })
        #expect(loadedIDs == expectedIDs)
    }

    @Test("HotkeyRouter rolls back isStarted, Carbon registrations, and SymbolicHotKeyGuard when EventTap start throws")
    func hotkeyRouterRollsBackOnEventTapStartFailure() {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager(shouldFailOnStart: true)
        let guardDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: false,
            .commandBacktick: true
        ])
        let hotKeyGuard = SymbolicHotKeyGuard(driver: guardDriver, observeAppTermination: false)

        let router = HotkeyRouter(
            preset: .builtIn(.minimal),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )

        do {
            try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
            Issue.record("Expected HotkeyRouter.start to throw when EventTapManaging.start fails")
        } catch let error as EventTapError {
            #expect(error == .tapCreationFailed)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(router.isStarted == false)
        #expect(router.isSwitcherInterceptionEnabled == false)
        #expect(carbon.registrations.isEmpty)
        #expect(hotKeyGuard.suppressedIDs.isEmpty)
        #expect(guardDriver.currentState(.commandTabForward) == true)
        #expect(guardDriver.currentState(.commandTabBackward) == false)
        #expect(guardDriver.currentState(.commandBacktick) == true)
    }

    @Test("HotkeyRouter suspends Carbon registrations during recording and dispatches configured modifier double-tap")
    func hotkeyRouterRecordingSuspensionAndDoubleTapDispatch() throws {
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

        let router = HotkeyRouter(
            preset: .builtIn(.minimal),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            magicKeyManager: magic,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        #expect(!carbon.registrations.isEmpty)

        // Recording suspends Carbon hotkeys so KeyRecorderNSView receives conflicting strokes
        router.isRecordingShortcut = true
        #expect(carbon.registrations.isEmpty)

        // Ending recording restores Carbon hotkeys
        router.isRecordingShortcut = false
        #expect(!carbon.registrations.isEmpty)

        // Command double-tap via EventTap flagsChanged dispatches doubleTapAction
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1.00))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1.05))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [.command], timestamp: 1.15))
        _ = tap.emit(EventTapEventSnapshot(kind: .flagsChanged, modifiers: [], timestamp: 1.20))
        #expect(dispatcher.dispatchedActions == [.showSnapWheel])

        router.stop()
    }

    @Test("HotkeyRouter returns .passThrough on Cmd+Tab and Cmd+Backtick when interceptSwitcherHotKeys is false")
    func hotkeyRouterPassesThroughSwitcherHotKeysWhenInterceptionDisabled() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let guardDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let hotKeyGuard = SymbolicHotKeyGuard(driver: guardDriver, observeAppTermination: false)

        let router = HotkeyRouter(
            preset: .builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        let cmdTab = EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])
        let cmdShiftTab = EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command, .shift])
        let cmdGrave = EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command])
        let cmdShiftGrave = EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command, .shift])

        #expect(tap.emit(cmdTab) == .passThrough)
        #expect(tap.emit(cmdShiftTab) == .passThrough)
        #expect(tap.emit(cmdGrave) == .passThrough)
        #expect(tap.emit(cmdShiftGrave) == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)

        // Enabling switcher interception dynamically starts consuming and dispatching
        router.setSwitcherInterceptionEnabled(true)
        #expect(tap.emit(cmdTab) == .consume)
        #expect(tap.emit(cmdGrave) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showAppWindowsSwitcher])

        // Disabling again restores pass-through
        router.setSwitcherInterceptionEnabled(false)
        #expect(tap.emit(cmdTab) == .passThrough)
        #expect(tap.emit(cmdShiftGrave) == .passThrough)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showAppWindowsSwitcher])

        router.stop()
    }

    @Test("ShortcutPreset.builtIn has zero combo collisions across all preset kinds, superkey presets, and custom superkey modifier sets")
    func allBuiltInPresetsAcrossAllSuperkeysHaveZeroCollisions() {
        for kind in BuiltInShortcutPresetKind.allCases {
            for superkeyPreset in ShortcutSuperkeyPreset.allCases {
                let superkeyConfig = ShortcutSuperkeyConfig(preset: superkeyPreset)
                let preset = ShortcutPreset.builtIn(kind, superkey: superkeyConfig)
                let enabledCombos = preset.bindings.compactMap { $0.isEnabled ? $0.combo : nil }
                let uniqueCombos = Set(enabledCombos)
                #expect(
                    enabledCombos.count == uniqueCombos.count,
                    "Collision in preset \(kind.rawValue) with superkey \(superkeyPreset.rawValue)"
                )
            }
        }

        // Verify all custom superkey modifier sets (single, dual, triple, and hyper) across all 4 built-in presets
        let customModifierSets: [ShortcutModifiers] = [
            [.option],
            [.shift],
            [.command],
            [.control],
            [.option, .shift],
            [.command, .control],
            [.command, .option],
            [.command, .shift],
            [.control, .option],
            [.control, .shift],
            [.control, .option, .shift],
            [.command, .option, .shift],
            [.command, .control, .shift],
            [.command, .control, .option],
            .hyper
        ]
        for kind in BuiltInShortcutPresetKind.allCases {
            for customMods in customModifierSets {
                let superkeyConfig = ShortcutSuperkeyConfig(preset: .custom, customModifiers: customMods)
                let preset = ShortcutPreset.builtIn(kind, superkey: superkeyConfig)
                let enabledCombos = preset.bindings.compactMap { $0.isEnabled ? $0.combo : nil }
                let uniqueCombos = Set(enabledCombos)
                #expect(
                    enabledCombos.count == uniqueCombos.count,
                    "Collision in preset \(kind.rawValue) with custom superkey \(customMods.symbolString)"
                )
            }
        }

        // Verify base vs secondary tier remain distinct even for .hyper and .controlShift
        for superkeyPreset in [ShortcutSuperkeyPreset.hyper, .controlShift] {
            let preset = ShortcutPreset.builtIn(.openStageDefault, superkey: ShortcutSuperkeyConfig(preset: superkeyPreset))
            let nextStage = preset.binding(for: .nextStage)?.combo
            let moveNextStage = preset.binding(for: .moveFocusedWindowToNextStage)?.combo
            #expect(nextStage != nil)
            #expect(moveNextStage != nil)
            #expect(nextStage != moveNextStage)
            #expect(nextStage?.carbonModifiers != moveNextStage?.carbonModifiers)
        }
    }

    @Test("HotkeyRouter concurrent applyPreset vs bind has zero lookup-table skew across 5000 rounds")
    func hotkeyRouterConcurrentApplyPresetVsBindHasZeroLookupSkew() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let basePreset = ShortcutPreset.builtIn(.openStageDefault)
        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option, .shift])
        let router = HotkeyRouter(
            preset: basePreset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)

        var skewCount = 0
        for _ in 0..<5000 {
            DispatchQueue.concurrentPerform(iterations: 2) { idx in
                if idx == 0 {
                    router.applyPreset(basePreset)
                } else {
                    router.bind(customCombo, to: .nextStage)
                }
            }
            let presetHasCustom = router.currentPreset.binding(for: .nextStage)?.combo == customCombo
            let routedToNextStage = router.routeCombo(customCombo) == .nextStage
            if presetHasCustom != routedToNextStage {
                skewCount += 1
            }
        }

        #expect(skewCount == 0)
        router.stop()
    }

    @Test("HotkeyRouter concurrent isRecordingShortcut vs bind/applyPreset never leaves active Carbon registrations while recording")
    func hotkeyRouterConcurrentRecordingVsBindSafety() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let router = HotkeyRouter(
            preset: .builtIn(.minimal),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)

        let altPreset = ShortcutPreset.builtIn(.openStageDefault)
        for round in 0..<20 {
            router.isRecordingShortcut = false
            DispatchQueue.concurrentPerform(iterations: 8) { idx in
                if idx.isMultiple(of: 2) {
                    router.isRecordingShortcut = true
                } else if idx % 4 == 1 {
                    router.bind(
                        ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_A + (round % 10)), modifiers: [.command, .option]),
                        to: .openAIStaging
                    )
                } else {
                    router.applyPreset(altPreset)
                }
            }
            if router.isRecordingShortcut {
                #expect(carbon.registrations.isEmpty)
            }
        }

        router.isRecordingShortcut = false
        #expect(!carbon.registrations.isEmpty)
        router.stop()
    }

    @Test("HotkeyRouter serializes Carbon mutations so older registerCarbonBindings never clears newer bind or applyPreset")
    func hotkeyRouterConcurrentBindAndApplyPresetPreservesCarbonRegistrations() throws {
        final class SlowCarbonHotKeyRegister: CarbonHotKeyRegistering, @unchecked Sendable {
            private let inner = FakeCarbonHotKeyRegister()

            var registrations: [UInt32: ShortcutKeyCombo] {
                inner.registrations
            }

            func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
                inner.setHandler(handler)
            }

            @discardableResult
            func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
                Thread.sleep(forTimeInterval: 0.000_03)
                return try inner.register(id: id, combo: combo)
            }

            func unregister(id: UInt32) {
                inner.unregister(id: id)
            }

            func unregisterAll() {
                Thread.sleep(forTimeInterval: 0.000_03)
                inner.unregisterAll()
            }
        }

        let dispatcher = RecordingActionDispatcher()
        let carbon = SlowCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let minimal = ShortcutPreset.builtIn(.minimal)
        let router = HotkeyRouter(
            preset: minimal,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)

        let expectedMinimalCarbonCount = minimal.bindings.filter {
            guard $0.isEnabled, let combo = $0.combo else { return false }
            let mods = combo.modifiers.intersection([.command, .option, .control])
            return !(mods == [.command] && (combo.keyCode == UInt16(kVK_Tab) || combo.keyCode == UInt16(kVK_ANSI_Grave)))
        }.count

        for round in 0..<25 {
            DispatchQueue.concurrentPerform(iterations: 6) { idx in
                if idx.isMultiple(of: 2) {
                    router.applyPreset(minimal)
                } else {
                    router.bind(
                        ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_A + (round % 10)), modifiers: [.command, .option]),
                        to: .openAIStaging
                    )
                }
            }
            let activeCombos = Set(carbon.registrations.values)
            let expectedBound = router.currentPreset.binding(for: .openAIStaging)?.combo
            if let expectedBound {
                #expect(activeCombos.contains(expectedBound))
            } else {
                #expect(carbon.registrations.count == expectedMinimalCarbonCount)
            }
        }

        router.stop()
        #expect(carbon.registrations.isEmpty)
    }

    @Test("HotkeyRouter concurrent unbind during start/applyPreset/bind unregisterAll and in-flight register keeps remaining Carbon bindings")
    func hotkeyRouterConcurrentUnbindDuringRegistrationPreservesRemainingBindings() throws {
        final class BarrierCarbonHotKeyRegister: CarbonHotKeyRegistering, @unchecked Sendable {
            private let inner = FakeCarbonHotKeyRegister()
            private let lock = NSLock()
            private var pauseOnUnregisterAll = false
            private var pauseOnCombo: ShortcutKeyCombo?
            private var enteredSemaphore: DispatchSemaphore?
            private var releaseSemaphore: DispatchSemaphore?

            var registrations: [UInt32: ShortcutKeyCombo] {
                inner.registrations
            }

            func armUnregisterAllBarrier(
                entered: DispatchSemaphore,
                release: DispatchSemaphore
            ) {
                lock.lock()
                pauseOnUnregisterAll = true
                pauseOnCombo = nil
                enteredSemaphore = entered
                releaseSemaphore = release
                lock.unlock()
            }

            func armRegisterComboBarrier(
                combo: ShortcutKeyCombo,
                entered: DispatchSemaphore,
                release: DispatchSemaphore
            ) {
                lock.lock()
                pauseOnUnregisterAll = false
                pauseOnCombo = combo
                enteredSemaphore = entered
                releaseSemaphore = release
                lock.unlock()
            }

            func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
                inner.setHandler(handler)
            }

            @discardableResult
            func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
                let token = try inner.register(id: id, combo: combo)
                lock.lock()
                let shouldPause = (pauseOnCombo == combo)
                let entered = enteredSemaphore
                let release = releaseSemaphore
                if shouldPause {
                    pauseOnCombo = nil
                }
                lock.unlock()

                if shouldPause {
                    entered?.signal()
                    release?.wait()
                }
                return token
            }

            func unregister(id: UInt32) {
                inner.unregister(id: id)
            }

            func unregisterAll() {
                inner.unregisterAll()
                lock.lock()
                let shouldPause = pauseOnUnregisterAll
                let entered = enteredSemaphore
                let release = releaseSemaphore
                if shouldPause {
                    pauseOnUnregisterAll = false
                }
                lock.unlock()

                if shouldPause {
                    entered?.signal()
                    release?.wait()
                }
            }
        }

        func expectedCarbonCombos(for preset: ShortcutPreset) -> Set<ShortcutKeyCombo> {
            Set(preset.bindings.compactMap { binding -> ShortcutKeyCombo? in
                guard binding.isEnabled, let combo = binding.combo else { return nil }
                let mods = combo.modifiers.intersection([.command, .option, .control])
                if mods == [.command] && (combo.keyCode == UInt16(kVK_Tab) || combo.keyCode == UInt16(kVK_ANSI_Grave)) {
                    return nil
                }
                return combo
            })
        }

        let minimal = ShortcutPreset.builtIn(.minimal)
        let openSettingsCombo = try #require(minimal.binding(for: .openSettings)?.combo)
        let expectedRemainingAfterUnbind = expectedCarbonCombos(for: minimal).subtracting([openSettingsCombo])
        #expect(expectedRemainingAfterUnbind.count == 7)

        // 1. Barrier inside unregisterAll() during start(), applyPreset(), and bind()
        for phase in 0..<3 {
            let dispatcher = RecordingActionDispatcher()
            let carbon = BarrierCarbonHotKeyRegister()
            let tap = FakeEventTapManager()
            let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
            let router = HotkeyRouter(
                preset: minimal,
                carbonManager: carbon,
                eventTapManager: tap,
                symbolicHotKeyGuard: hotKeyGuard,
                actionDispatcher: dispatcher
            )

            if phase > 0 {
                try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
            }

            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let group = DispatchGroup()
            carbon.armUnregisterAllBarrier(entered: entered, release: release)

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                switch phase {
                case 0:
                    try? router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
                case 1:
                    router.applyPreset(minimal)
                default:
                    let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option, .shift])
                    router.bind(customCombo, to: .createStage)
                }
            }

            #expect(entered.wait(timeout: .now() + 2.0) == .success)

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                router.unbind(.openSettings)
            }

            // Deterministically wait until unbind has updated state.preset before releasing unregisterAll()
            let deadline = Date().addingTimeInterval(2.0)
            while router.currentPreset.binding(for: .openSettings)?.isEnabled == true && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.000_5)
            }
            #expect(router.currentPreset.binding(for: .openSettings)?.isEnabled == false)

            release.signal()
            #expect(group.wait(timeout: .now() + 2.0) == .success)

            #expect(router.isStarted == true)
            let actualCombos = Set(carbon.registrations.values)
            #expect(!actualCombos.contains(openSettingsCombo))
            if phase == 2 {
                let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option, .shift])
                #expect(actualCombos == expectedRemainingAfterUnbind.union([customCombo]))
                #expect(carbon.registrations.count == 8)
            } else {
                #expect(actualCombos == expectedRemainingAfterUnbind)
                #expect(carbon.registrations.count == 7)
            }

            router.stop()
        }

        // 2. Barrier inside register(id:combo:) while registering .openSettings
        do {
            let dispatcher = RecordingActionDispatcher()
            let carbon = BarrierCarbonHotKeyRegister()
            let tap = FakeEventTapManager()
            let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
            let router = HotkeyRouter(
                preset: minimal,
                carbonManager: carbon,
                eventTapManager: tap,
                symbolicHotKeyGuard: hotKeyGuard,
                actionDispatcher: dispatcher
            )

            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let group = DispatchGroup()
            carbon.armRegisterComboBarrier(combo: openSettingsCombo, entered: entered, release: release)

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                try? router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
            }

            #expect(entered.wait(timeout: .now() + 2.0) == .success)

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                router.unbind(.openSettings)
            }

            let deadline = Date().addingTimeInterval(2.0)
            while router.currentPreset.binding(for: .openSettings)?.isEnabled == true && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.000_5)
            }
            #expect(router.currentPreset.binding(for: .openSettings)?.isEnabled == false)

            release.signal()
            #expect(group.wait(timeout: .now() + 2.0) == .success)

            #expect(router.isStarted == true)
            #expect(carbon.registrations.count == 7)
            #expect(Set(carbon.registrations.values) == expectedRemainingAfterUnbind)
            router.stop()
        }
    }

    @Test("HotkeyRouter concurrent bind vs unbind maintains exact Carbon registration parity across 100 rounds")
    func hotkeyRouterConcurrentBindVsUnbindPreservesCarbonParity() throws {
        final class JitterCarbonHotKeyRegister: CarbonHotKeyRegistering, @unchecked Sendable {
            private let inner = FakeCarbonHotKeyRegister()

            var registrations: [UInt32: ShortcutKeyCombo] {
                inner.registrations
            }

            func setHandler(_ handler: @escaping @Sendable (UInt32) -> Void) {
                inner.setHandler(handler)
            }

            @discardableResult
            func register(id: UInt32, combo: ShortcutKeyCombo) throws -> RegisteredHotKeyToken {
                Thread.sleep(forTimeInterval: 0.000_03)
                return try inner.register(id: id, combo: combo)
            }

            func unregister(id: UInt32) {
                Thread.sleep(forTimeInterval: 0.000_02)
                inner.unregister(id: id)
            }

            func unregisterAll() {
                Thread.sleep(forTimeInterval: 0.000_03)
                inner.unregisterAll()
            }
        }

        let dispatcher = RecordingActionDispatcher()
        let carbon = JitterCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let minimal = ShortcutPreset.builtIn(.minimal)

        let router = HotkeyRouter(
            preset: minimal,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)

        let openSettingsCombo = try #require(minimal.binding(for: .openSettings)?.combo)
        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option, .shift])

        for round in 0..<100 {
            DispatchQueue.concurrentPerform(iterations: 2) { idx in
                if round.isMultiple(of: 2) {
                    if idx == 0 {
                        router.bind(customCombo, to: .openAIStaging)
                    } else {
                        router.unbind(.openSettings)
                    }
                } else {
                    if idx == 0 {
                        router.bind(openSettingsCombo, to: .openSettings)
                    } else {
                        router.unbind(.openAIStaging)
                    }
                }
            }

            let expectedCombos = Set(router.currentPreset.bindings.compactMap { binding -> ShortcutKeyCombo? in
                guard binding.isEnabled, let combo = binding.combo else { return nil }
                let mods = combo.modifiers.intersection([.command, .option, .control])
                if mods == [.command] && (combo.keyCode == UInt16(kVK_Tab) || combo.keyCode == UInt16(kVK_ANSI_Grave)) {
                    return nil
                }
                return combo
            })
            let actualCombos = Set(carbon.registrations.values)
            #expect(actualCombos == expectedCombos)
            #expect(carbon.registrations.count == expectedCombos.count)
        }

        router.stop()
        #expect(carbon.registrations.isEmpty)
    }

    @Test("HotkeyRouter concurrent applyPreset keeps superkey.config synchronized with currentPreset.superkey across 2500 rounds")
    func hotkeyRouterConcurrentApplyPresetKeepsSuperkeyConfigSynchronized() throws {
        let p1 = ShortcutPreset.builtIn(
            .openStageDefault,
            superkey: ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .controlOption,
                tapFallbackAction: .showSnapWheel
            )
        )
        let p2 = ShortcutPreset.builtIn(
            .minimal,
            superkey: ShortcutSuperkeyConfig(
                isEnabled: true,
                preset: .hyper,
                tapFallbackAction: .nextStage
            )
        )

        let superkey = ShortcutSuperkey(config: p1.superkey)
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)

        let router = HotkeyRouter(
            preset: p1,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            superkey: superkey,
            actionDispatcher: dispatcher
        )
        #expect(superkey.config == router.currentPreset.superkey)

        var skewCount = 0
        for _ in 0..<2500 {
            DispatchQueue.concurrentPerform(iterations: 2) { idx in
                if idx == 0 {
                    router.applyPreset(p1)
                } else {
                    router.applyPreset(p2)
                }
            }
            if superkey.config != router.currentPreset.superkey {
                skewCount += 1
            }
        }

        #expect(skewCount == 0)
    }
}
