import AppKit
@testable import OpenStageSystem
@testable import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import Foundation
import Testing

@Suite("M4 KeyRecorderView & UCKeyTranslate")
@MainActor
struct M4KeyRecorderViewTests {
    @Test("LiveUCKeyTranslator translates printable and special key codes via UCKeyTranslate")
    func liveUCKeyTranslatorOutputsExpectedLabels() {
        let translator = LiveUCKeyTranslator()

        // Special keys
        #expect(translator.keyLabel(for: UInt16(kVK_Return), modifiers: [.command]) == "↩")
        #expect(translator.keyLabel(for: UInt16(kVK_Tab), modifiers: [.command]) == "⇥")
        #expect(translator.keyLabel(for: UInt16(kVK_Space), modifiers: [.control, .option]) == "Space")
        #expect(translator.keyLabel(for: UInt16(kVK_Escape), modifiers: []) == "⎋")
        #expect(translator.keyLabel(for: UInt16(kVK_LeftArrow), modifiers: [.command]) == "←")
        #expect(translator.keyLabel(for: UInt16(kVK_F5), modifiers: []) == "F5")

        // Printable ANSI A via UCKeyTranslate (or ANSI fallback)
        let labelA = translator.keyLabel(for: UInt16(kVK_ANSI_A), modifiers: [.command])
        #expect(!labelA.isEmpty)
        let display = translator.displayString(for: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command, .shift]))
        #expect(display.hasPrefix("⇧⌘"))
    }

    @Test("KeyRecorderNSView supports start, modifier preview, Escape cancel, Delete clear, conflict rejection, and commit")
    func keyRecorderLifecycle() {
        let translator = FakeKeyCodeTranslator(overrides: [
            UInt16(kVK_ANSI_K): "K",
            UInt16(kVK_ANSI_C): "C"
        ])
        let initialCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_C), modifiers: [.control, .option])
        let view = KeyRecorderNSView(
            combo: initialCombo,
            placeholder: "Record Shortcut",
            translator: translator,
            forceVisualEffectFallback: true
        )

        var recordingChanges: [Bool] = []
        var committedValues: [ShortcutKeyCombo?] = []
        view.onRecordingStateChanged = { recordingChanges.append($0) }
        view.onCommit = { committedValues.append($0) }

        #expect(view.displayedText == "⌃⌥C")

        // Begin recording and preview modifiers
        view.beginRecording()
        #expect(view.isRecording == true)
        #expect(view.processModifierFlagsChange([.command, .shift]) == .previewModifiers([.command, .shift]))
        #expect(view.displayedText == "⇧⌘…")

        // Escape cancels without changing combo
        #expect(view.processKeyInput(keyCode: UInt16(kVK_Escape), modifiers: []) == .cancelled)
        #expect(view.isRecording == false)
        #expect(view.combo == initialCombo)

        // Conflict check rejects conflicting combo without committing
        view.onConflictCheck = { candidate in
            candidate.keyCode == UInt16(kVK_ANSI_K) ? "Conflicts with Switcher" : nil
        }
        view.beginRecording()
        let conflictOutcome = view.processKeyInput(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command])
        #expect(conflictOutcome == .rejectedConflict("Conflicts with Switcher"))
        #expect(view.isRecording == true)
        #expect(view.combo == initialCombo)

        // Valid combo commits and exits recording
        view.onConflictCheck = nil
        let expectedNew = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .option])
        let commitOutcome = view.processKeyInput(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .option])
        #expect(commitOutcome == .committed(expectedNew))
        #expect(view.isRecording == false)
        #expect(view.combo == expectedNew)
        #expect(view.displayedText == "⌥⌘K")

        // Delete clears binding
        view.beginRecording()
        let clearOutcome = view.processKeyInput(keyCode: UInt16(kVK_Delete), modifiers: [])
        #expect(clearOutcome == .cleared)
        #expect(view.combo == nil)
        #expect(view.displayedText == "Record Shortcut")
        #expect(committedValues.count == 2)
        #expect(committedValues[0] == expectedNew)
        #expect(committedValues[1] == nil)
        #expect(recordingChanges == [true, false, true, false, true, false])
    }
}
