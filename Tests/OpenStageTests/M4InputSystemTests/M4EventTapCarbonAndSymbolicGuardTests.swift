import AppKit
@testable import OpenStageSystem
@preconcurrency import Carbon.HIToolbox
import Foundation
import Testing

@Suite("M4 EventTap, CarbonHotKey & SymbolicHotKeyGuard")
struct M4EventTapCarbonAndSymbolicGuardTests {
    @Test("FakeEventTapManager tracks start/stop, timeout recovery count, and event consumption")
    func eventTapLifecycleAndTimeoutRecovery() throws {
        let tap = FakeEventTapManager()
        #expect(tap.isRunning == false)

        try tap.start(eventMask: EventTapThread.defaultEventMask) { snapshot in
            snapshot.keyCode == UInt16(kVK_Tab) && snapshot.modifiers == [.command] ? .consume : .passThrough
        }
        #expect(tap.isRunning == true)

        tap.simulateTimeoutReenable()
        tap.simulateTimeoutReenable()
        #expect(tap.timeoutRecoveryCount == 2)

        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])) == .consume)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_A), modifiers: [])) == .passThrough)

        tap.stop()
        #expect(tap.isRunning == false)
    }

    @Test("Live EventTapThread starts cleanly or reports tapCreationFailed without crashing, and increments timeout recovery")
    func liveEventTapThreadSafety() {
        let thread = EventTapThread()
        #expect(thread.isRunning == false)
        #expect(thread.recordSyntheticTimeoutRecovery() == 1)
        #expect(thread.timeoutRecoveryCount == 1)

        do {
            try thread.start(eventMask: EventTapThread.defaultEventMask) { _ in .passThrough }
            #expect(thread.isRunning == true)
            thread.stop()
            #expect(thread.isRunning == false)
        } catch let error as EventTapError {
            // In unprivileged/headless test environments without Accessibility TCC, tapCreationFailed is expected
            #expect(error == .tapCreationFailed)
            #expect(thread.isRunning == false)
        } catch {
            Issue.record("Unexpected error from EventTapThread.start: \(error)")
        }
    }

    @Test("SymbolicHotKeyGuard preserves pre-existing disabled states, deduplicates suppress, and restores on restore/restoreAll")
    func symbolicHotKeyGuardRestoreSemantics() {
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: false,
            .commandBacktick: true,
            .missionControl: true
        ])

        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)

        // First suppress
        let suppressed = guardObj.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(suppressed == [.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(driver.currentState(.commandTabForward) == false)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == false)

        // Duplicate suppress must be a no-op and must not overwrite original true with false
        let duplicateSuppressed = guardObj.suppress([.commandTabForward, .commandTabBackward])
        #expect(duplicateSuppressed.isEmpty)

        // Restore single ID
        guardObj.restore([.commandTabForward])
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(guardObj.suppressedIDs == [.commandTabBackward, .commandBacktick])

        // Restore remaining IDs: commandTabBackward MUST remain false (its original state!)
        guardObj.restoreAll()
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == true)
        #expect(driver.currentState(.missionControl) == true)
        #expect(guardObj.suppressedIDs.isEmpty)
    }

    @Test("SymbolicHotKeyGuard unconditionally restores suppressed hotkeys on deinit and willTerminateNotification")
    func symbolicHotKeyGuardRestoresOnDeinitAndAppTermination() {
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandBacktick: true
        ])

        // Scope-exit deinit restore
        do {
            let scopedGuard = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
            _ = scopedGuard.suppress([.commandTabForward, .commandBacktick])
            #expect(driver.currentState(.commandTabForward) == false)
            #expect(driver.currentState(.commandBacktick) == false)
        }
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandBacktick) == true)

        // NSApplication.willTerminateNotification restore
        let appGuard = SymbolicHotKeyGuard(driver: driver, observeAppTermination: true)
        _ = appGuard.suppress([.commandTabForward])
        #expect(driver.currentState(.commandTabForward) == false)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(driver.currentState(.commandTabForward) == true)
    }

    @Test("HotkeyRouter conflict detection and unbinding manage Carbon registrations cleanly")
    func hotkeyRouterBindUnbindAndConflictCheck() throws {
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
        try router.start(enableEventTap: false)

        let customCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .option])
        router.bind(customCombo, to: .openAIStaging)
        #expect(carbon.trigger(combo: customCombo) == true)
        #expect(dispatcher.dispatchedActions == [.openAIStaging])

        #expect(router.conflictingActions(for: customCombo, excluding: .openSettings) == [.openAIStaging])
        #expect(router.conflictDescription(for: customCombo, excluding: .openSettings) != nil)

        router.unbind(.openAIStaging)
        #expect(carbon.trigger(combo: customCombo) == false)
        router.stop()
    }

    @Test("SymbolicHotKeyGuard concurrent suppress and restoreAll leaves zero corrupted or leaked states")
    func symbolicHotKeyGuardConcurrentSuppressAndRestoreAllIsRaceFree() {
        for _ in 0..<25 {
            let driver = FakeSymbolicHotKeyDriver(initialStates: [
                .commandTabForward: true,
                .commandTabBackward: false,
                .commandBacktick: true
            ])
            let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)

            DispatchQueue.concurrentPerform(iterations: 16) { idx in
                if idx.isMultiple(of: 2) {
                    _ = guardObj.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
                } else {
                    guardObj.restoreAll()
                }
            }

            guardObj.restoreAll()
            #expect(guardObj.suppressedIDs.isEmpty)
            #expect(driver.currentState(.commandTabForward) == true)
            #expect(driver.currentState(.commandTabBackward) == false)
            #expect(driver.currentState(.commandBacktick) == true)
        }
    }
}
