import AppKit
import SwiftUI

/// Pure testable gate protecting CJK IME composition (`NSTextView.hasMarkedText()`) from premature Return submits or Escape cancels.
@MainActor
public final class IMEMarkedTextSubmitGate {
    public var onSubmit: @MainActor () -> Void
    public var onCancel: (@MainActor () -> Void)?

    public init(
        onSubmit: @escaping @MainActor () -> Void,
        onCancel: (@MainActor () -> Void)? = nil
    ) {
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    @discardableResult
    public func shouldSubmitOnReturn(hasMarkedText: Bool) -> Bool {
        guard !hasMarkedText else { return false }
        onSubmit()
        return true
    }

    @discardableResult
    public func shouldCancelOnEscape(hasMarkedText: Bool) -> Bool {
        guard !hasMarkedText, let onCancel else { return false }
        onCancel()
        return true
    }
}

/// AppKit-backed single-line text input that never swallows or submits during Chinese/Japanese/Korean IME marked text.
public struct IMEMarkedTextSafeField: NSViewRepresentable {
    @Binding public var text: String
    public var placeholder: String
    public var isDarkAppearance: Bool
    public var isBorderless: Bool
    public var fontSize: CGFloat
    public var customTextColor: NSColor?
    public var focusRequestToken: Int
    public var onSubmit: (() -> Void)?
    public var onCancel: (() -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String,
        isDarkAppearance: Bool = true,
        isBorderless: Bool = false,
        fontSize: CGFloat = 13,
        customTextColor: NSColor? = nil,
        focusRequestToken: Int = 0,
        onSubmit: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self._text = text
        self.placeholder = placeholder
        self.isDarkAppearance = isDarkAppearance
        self.isBorderless = isBorderless
        self.fontSize = fontSize
        self.customTextColor = customTextColor
        self.focusRequestToken = focusRequestToken
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    @MainActor
    public static func applyAppearance(
        to field: NSTextField,
        placeholder: String,
        isDarkAppearance: Bool,
        isBorderless: Bool,
        fontSize: CGFloat,
        customTextColor: NSColor?
    ) {
        field.appearance = NSAppearance(named: isDarkAppearance ? .darkAqua : .aqua)
        if isBorderless {
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
            let fg = customTextColor ?? (isDarkAppearance ? NSColor.white : NSColor.labelColor)
            let placeholderAlpha: CGFloat = isDarkAppearance ? 0.58 : 0.68
            field.textColor = fg
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .foregroundColor: fg.withAlphaComponent(placeholderAlpha),
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .regular)
                ]
            )
        } else {
            field.isBezeled = true
            field.isBordered = true
            field.bezelStyle = .roundedBezel
            field.drawsBackground = true
            field.focusRingType = .default
            field.font = NSFont.systemFont(ofSize: fontSize)
            field.textColor = customTextColor ?? .labelColor
            field.placeholderAttributedString = nil
            field.placeholderString = placeholder
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel(placeholder)
        Self.applyAppearance(
            to: field,
            placeholder: placeholder,
            isDarkAppearance: isDarkAppearance,
            isBorderless: isBorderless,
            fontSize: fontSize,
            customTextColor: customTextColor
        )
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text,
           let editor = nsView.currentEditor() as? NSTextView,
           !editor.hasMarkedText() {
            nsView.stringValue = text
        } else if nsView.currentEditor() == nil && nsView.stringValue != text {
            nsView.stringValue = text
        }
        Self.applyAppearance(
            to: nsView,
            placeholder: placeholder,
            isDarkAppearance: isDarkAppearance,
            isBorderless: isBorderless,
            fontSize: fontSize,
            customTextColor: customTextColor
        )
        if context.coordinator.consumeFocusRequest(token: focusRequestToken) {
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView else { return }
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: IMEMarkedTextSafeField
        var lastHandledFocusToken: Int = 0

        init(_ parent: IMEMarkedTextSafeField) {
            self.parent = parent
        }

        func consumeFocusRequest(token: Int) -> Bool {
            guard token > 0, token != lastHandledFocusToken else { return false }
            lastHandledFocusToken = token
            return true
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return
            }
            parent.text = field.stringValue
        }

        public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let gate = IMEMarkedTextSubmitGate { [weak self] in
                    guard let self else { return }
                    self.parent.text = textView.string
                    self.parent.onSubmit?()
                }
                if gate.shouldSubmitOnReturn(hasMarkedText: textView.hasMarkedText()) {
                    return true
                }
                return false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)),
               parent.onCancel != nil {
                let gate = IMEMarkedTextSubmitGate(onSubmit: {}, onCancel: { [weak self] in
                    self?.parent.onCancel?()
                })
                if gate.shouldCancelOnEscape(hasMarkedText: textView.hasMarkedText()) {
                    return true
                }
                return false
            }
            return false
        }
    }
}
