import AppKit
import OpenStageSystem
@preconcurrency import Carbon.HIToolbox
import os
import SwiftUI

/// Result of processing a key input inside `KeyRecorderNSView`.
public enum KeyRecorderOutcome: Equatable, Sendable {
    case ignored
    case cancelled
    case cleared
    case previewModifiers(ShortcutModifiers)
    case rejectedConflict(String)
    case committed(ShortcutKeyCombo)
}

private final class LocalEventMonitorBox: @unchecked Sendable {
    private struct MonitorRef: @unchecked Sendable {
        let token: Any?
    }

    private let lock = OSAllocatedUnfairLock<MonitorRef>(initialState: MonitorRef(token: nil))

    func replace(with newToken: Any?) {
        let next = MonitorRef(token: newToken)
        let old = lock.withLock { state -> MonitorRef in
            let prev = state
            state = next
            return prev
        }
        if let oldToken = old.token {
            NSEvent.removeMonitor(oldToken)
        }
    }

    func clear() {
        replace(with: nil)
    }
}

private final class NotificationObserverBox: @unchecked Sendable {
    private struct ObserversRef: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []
    }

    private let lock = OSAllocatedUnfairLock<ObserversRef>(initialState: ObserversRef())

    func replace(with newTokens: [NSObjectProtocol]) {
        let next = ObserversRef(tokens: newTokens)
        let old = lock.withLock { state -> ObserversRef in
            let prev = state
            state = next
            return prev
        }
        for token in old.tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func clear() {
        replace(with: [])
    }
}

/// AppKit key-combo recorder control styled with `SystemGlassView` and backed by `KeyCodeTranslating` (`UCKeyTranslate`).
@MainActor
public final class KeyRecorderNSView: NSView {
    public var combo: ShortcutKeyCombo? {
        didSet { refreshDisplay() }
    }
    public var placeholder: String {
        didSet { refreshDisplay() }
    }
    public var recordingPrompt: String {
        didSet { refreshDisplay() }
    }
    public var allowUnmodifiedFunctionKeys: Bool = true
    public var allowSingleKeyShortcuts: Bool = false
    public var translator: any KeyCodeTranslating
    public var onCommit: ((ShortcutKeyCombo?) -> Void)?
    public var onConflictCheck: ((ShortcutKeyCombo) -> String?)?
    public var onRecordingStateChanged: ((Bool) -> Void)?

    public private(set) var isRecording: Bool = false
    public private(set) var liveModifierPreview: ShortcutModifiers = []
    public private(set) var conflictMessage: String?

    public let glassContainer: SystemGlassView?
    public let useGlassBackground: Bool
    private let labelField: NSTextField
    private let clearButton: NSButton
    private let monitorBox = LocalEventMonitorBox()
    private let observerBox = NotificationObserverBox()

    public init(
        frame frameRect: NSRect = NSRect(x: 0, y: 0, width: 180, height: 30),
        combo: ShortcutKeyCombo? = nil,
        placeholder: String = L10n.string("common.record_shortcut", fallback: "Record Shortcut"),
        recordingPrompt: String = L10n.string("common.type_shortcut", fallback: "Type Shortcut…"),
        translator: any KeyCodeTranslating = LiveUCKeyTranslator(),
        forceVisualEffectFallback: Bool = false,
        useGlassBackground: Bool = true
    ) {
        self.combo = combo
        self.placeholder = placeholder
        self.recordingPrompt = recordingPrompt
        self.translator = translator
        self.useGlassBackground = useGlassBackground
        self.glassContainer = useGlassBackground
            ? SystemGlassView(
                frame: frameRect,
                style: .clear,
                cornerRadius: 8,
                tintColor: nil,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            : nil
        self.labelField = NSTextField(labelWithString: placeholder)
        let clearTitle = L10n.string("common.clear_shortcut", fallback: "Clear Shortcut")
        if let symbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: clearTitle) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            self.clearButton = NSButton(image: symbol.withSymbolConfiguration(config) ?? symbol, target: nil, action: nil)
        } else {
            self.clearButton = NSButton(frame: .zero)
        }
        self.clearButton.title = ""
        self.clearButton.setAccessibilityLabel(clearTitle)

        super.init(frame: frameRect)
        setAccessibilityRole(.button)
        setAccessibilityLabel(placeholder)
        setupHierarchy()
        refreshDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        monitorBox.clear()
        observerBox.clear()
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isRecording {
            stopRecording(cancelled: true)
        }
        if newWindow == nil {
            removeWindowLifecycleObservers()
        }
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginRecording()
    }

    public override func resignFirstResponder() -> Bool {
        if isRecording {
            stopRecording(cancelled: true)
        }
        return super.resignFirstResponder()
    }

    public override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        _ = processKeyInput(keyCode: event.keyCode, modifiers: mods)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        let outcome = processKeyInput(keyCode: event.keyCode, modifiers: mods)
        return outcome != .ignored
    }

    public override func flagsChanged(with event: NSEvent) {
        guard isRecording else {
            super.flagsChanged(with: event)
            return
        }
        let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
        _ = processModifierFlagsChange(mods)
    }

    public func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        liveModifierPreview = []
        conflictMessage = nil
        installLocalMonitorIfInWindow()
        installWindowLifecycleObservers()
        refreshDisplay()
        onRecordingStateChanged?(true)
    }

    public func stopRecording(cancelled: Bool = true) {
        guard isRecording else { return }
        isRecording = false
        liveModifierPreview = []
        if cancelled {
            conflictMessage = nil
        }
        monitorBox.clear()
        removeWindowLifecycleObservers()
        refreshDisplay()
        onRecordingStateChanged?(false)
    }

    private func installWindowLifecycleObservers() {
        removeWindowLifecycleObservers()
        let center = NotificationCenter.default
        var observers: [NSObjectProtocol] = []
        if let targetWindow = window {
            let resignKey = center.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: targetWindow,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.stopRecording(cancelled: true)
                }
            }
            let willClose = center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: targetWindow,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.stopRecording(cancelled: true)
                }
            }
            observers.append(contentsOf: [resignKey, willClose])
        }
        let resignActive = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopRecording(cancelled: true)
            }
        }
        observers.append(resignActive)
        observerBox.replace(with: observers)
    }

    private func removeWindowLifecycleObservers() {
        observerBox.clear()
    }

    @discardableResult
    public func processModifierFlagsChange(_ modifiers: ShortcutModifiers) -> KeyRecorderOutcome {
        guard isRecording else { return .ignored }
        let normalized = modifiers.canonicalized
        liveModifierPreview = normalized
        refreshDisplay()
        return .previewModifiers(normalized)
    }

    /// Processes a discrete key press (`keyCode` + `modifiers`) while recording.
    /// Exposed publicly for deterministic `@MainActor` testing without window-server events.
    @discardableResult
    public func processKeyInput(keyCode: UInt16, modifiers: ShortcutModifiers) -> KeyRecorderOutcome {
        guard isRecording else { return .ignored }
        let normalized = modifiers.canonicalized

        // Escape without primary modifiers cancels recording without altering existing combo
        if Int(keyCode) == kVK_Escape && normalized.isEmpty {
            stopRecording(cancelled: true)
            return .cancelled
        }

        // Delete / ForwardDelete without primary modifiers clears existing binding
        if (Int(keyCode) == kVK_Delete || Int(keyCode) == kVK_ForwardDelete) && normalized.isEmpty {
            combo = nil
            conflictMessage = nil
            stopRecording(cancelled: false)
            onCommit?(nil)
            return .cleared
        }

        // Ignore standalone modifier key presses
        if LiveUCKeyTranslator.isModifierOnlyKeyCode(keyCode) {
            liveModifierPreview = normalized
            refreshDisplay()
            return .previewModifiers(normalized)
        }

        let allowSingleKey = allowSingleKeyShortcuts
            && Int(keyCode) != kVK_Return
            && Int(keyCode) != kVK_ANSI_KeypadEnter
            && Int(keyCode) != kVK_Tab
        let valid = normalized.hasPrimaryModifier
            || (allowUnmodifiedFunctionKeys && LiveUCKeyTranslator.isFunctionKeyCode(keyCode))
            || allowSingleKey
        guard valid else {
            return .ignored
        }

        let candidate = ShortcutKeyCombo(keyCode: keyCode, modifiers: normalized).normalizedForMatching
        if let conflict = onConflictCheck?(candidate), !conflict.isEmpty {
            conflictMessage = conflict
            refreshDisplay()
            return .rejectedConflict(conflict)
        }

        combo = candidate
        conflictMessage = nil
        stopRecording(cancelled: false)
        onCommit?(candidate)
        return .committed(candidate)
    }

    public var displayedText: String {
        labelField.stringValue
    }

    @objc private func clearButtonClicked() {
        combo = nil
        conflictMessage = nil
        if isRecording {
            stopRecording(cancelled: false)
        } else {
            refreshDisplay()
        }
        onCommit?(nil)
    }

    private func installLocalMonitorIfInWindow() {
        guard window != nil else { return }
        let token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isRecording else { return event }
            let mods = ShortcutModifiers(nsEventFlags: event.modifierFlags)
            if event.type == .flagsChanged {
                _ = self.processModifierFlagsChange(mods)
                return nil
            }
            let outcome = self.processKeyInput(keyCode: event.keyCode, modifiers: mods)
            return outcome == .ignored ? event : nil
        }
        monitorBox.replace(with: token)
    }

    private func setupHierarchy() {
        wantsLayer = true
        let contentStack = NSView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.alignment = .center
        labelField.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        labelField.lineBreakMode = .byTruncatingTail

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isBordered = false
        clearButton.font = .systemFont(ofSize: 11, weight: .semibold)
        clearButton.target = self
        clearButton.action = #selector(clearButtonClicked)

        contentStack.addSubview(labelField)
        contentStack.addSubview(clearButton)

        NSLayoutConstraint.activate([
            labelField.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor, constant: 10),
            labelField.centerYAnchor.constraint(equalTo: contentStack.centerYAnchor),
            labelField.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.leadingAnchor, constant: -4),

            clearButton.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor, constant: -8),
            clearButton.centerYAnchor.constraint(equalTo: contentStack.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 18),
            clearButton.heightAnchor.constraint(equalToConstant: 18)
        ])

        if let glassContainer {
            glassContainer.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glassContainer)
            NSLayoutConstraint.activate([
                glassContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                glassContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                glassContainer.topAnchor.constraint(equalTo: topAnchor),
                glassContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            glassContainer.setContentView(contentStack)
        } else {
            addSubview(contentStack)
            NSLayoutConstraint.activate([
                contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentStack.topAnchor.constraint(equalTo: topAnchor),
                contentStack.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }

    private func applySurfaceTint(_ tint: NSColor?) {
        if let glassContainer {
            glassContainer.tintColor = tint
        } else {
            let resolved = tint ?? NSColor.controlBackgroundColor.withAlphaComponent(0.65)
            layer?.backgroundColor = resolved.cgColor
        }
    }

    private func refreshDisplay() {
        if isRecording {
            if let conflictMessage {
                labelField.stringValue = conflictMessage
                labelField.textColor = .systemRed
                applySurfaceTint(NSColor.systemRed.withAlphaComponent(0.25))
            } else if !liveModifierPreview.isEmpty {
                labelField.stringValue = liveModifierPreview.symbolString + "…"
                labelField.textColor = .controlAccentColor
                applySurfaceTint(NSColor.controlAccentColor.withAlphaComponent(0.20))
            } else {
                labelField.stringValue = recordingPrompt
                labelField.textColor = .controlAccentColor
                applySurfaceTint(NSColor.controlAccentColor.withAlphaComponent(0.20))
            }
            clearButton.isHidden = true
            layer?.borderWidth = 1.5
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.cornerRadius = 8
            return
        }

        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.cornerRadius = 8
        applySurfaceTint(nil)

        if let combo {
            let display = translator.displayString(for: combo)
            labelField.stringValue = display
            labelField.textColor = .labelColor
            clearButton.isHidden = false
            setAccessibilityLabel("\(placeholder): \(display)")
        } else {
            labelField.stringValue = placeholder
            labelField.textColor = .secondaryLabelColor
            clearButton.isHidden = true
            setAccessibilityLabel(placeholder)
        }
    }
}

/// SwiftUI `NSViewRepresentable` wrapper around `KeyRecorderNSView`.
@MainActor
public struct KeyRecorderView: NSViewRepresentable {
    @Environment(\.openStageForceVisualEffectFallback) private var envForceVisualEffectFallback

    @Binding public var combo: ShortcutKeyCombo?
    public var placeholder: String?
    public var language: AppLanguage?
    public var translator: any KeyCodeTranslating
    public var forceVisualEffectFallback: Bool?
    public var useGlassBackground: Bool
    public var allowSingleKeyShortcuts: Bool
    public var onConflictCheck: ((ShortcutKeyCombo) -> String?)?
    public var onRecordingStateChanged: ((Bool) -> Void)?

    public init(
        combo: Binding<ShortcutKeyCombo?>,
        placeholder: String? = nil,
        language: AppLanguage? = nil,
        translator: any KeyCodeTranslating = LiveUCKeyTranslator(),
        forceVisualEffectFallback: Bool? = nil,
        useGlassBackground: Bool = true,
        allowSingleKeyShortcuts: Bool = false,
        onConflictCheck: ((ShortcutKeyCombo) -> String?)? = nil,
        onRecordingStateChanged: ((Bool) -> Void)? = nil
    ) {
        self._combo = combo
        self.placeholder = placeholder
        self.language = language
        self.translator = translator
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.useGlassBackground = useGlassBackground
        self.allowSingleKeyShortcuts = allowSingleKeyShortcuts
        self.onConflictCheck = onConflictCheck
        self.onRecordingStateChanged = onRecordingStateChanged
    }

    private var resolvedPlaceholder: String {
        placeholder ?? L10n.string("common.record_shortcut", language: language, fallback: "Record Shortcut")
    }

    private var resolvedRecordingPrompt: String {
        L10n.string("common.type_shortcut", language: language, fallback: "Type Shortcut…")
    }

    public func makeNSView(context: Context) -> KeyRecorderNSView {
        let view = KeyRecorderNSView(
            combo: combo,
            placeholder: resolvedPlaceholder,
            recordingPrompt: resolvedRecordingPrompt,
            translator: translator,
            forceVisualEffectFallback: forceVisualEffectFallback ?? envForceVisualEffectFallback,
            useGlassBackground: useGlassBackground
        )
        view.allowSingleKeyShortcuts = allowSingleKeyShortcuts
        view.onCommit = { newCombo in
            combo = newCombo
        }
        view.onConflictCheck = onConflictCheck
        view.onRecordingStateChanged = onRecordingStateChanged
        return view
    }

    public func updateNSView(_ nsView: KeyRecorderNSView, context: Context) {
        if nsView.combo != combo && !nsView.isRecording {
            nsView.combo = combo
        }
        let nextPlaceholder = resolvedPlaceholder
        if nsView.placeholder != nextPlaceholder {
            nsView.placeholder = nextPlaceholder
        }
        let nextPrompt = resolvedRecordingPrompt
        if nsView.recordingPrompt != nextPrompt {
            nsView.recordingPrompt = nextPrompt
        }
        nsView.allowSingleKeyShortcuts = allowSingleKeyShortcuts
        nsView.translator = translator
        nsView.onConflictCheck = onConflictCheck
        nsView.onRecordingStateChanged = onRecordingStateChanged
        nsView.onCommit = { newCombo in
            combo = newCombo
        }
    }
}
