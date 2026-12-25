import AppKit
import SwiftUI

/// Non-activating floating glass panel base used across StagesBar, SnapWheel, Switcher, and overlays.
@MainActor
open class LiquidGlassPanel: NSPanel {
    public let glassView: SystemGlassView

    public init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
        backing: NSWindow.BackingStoreType = .buffered,
        defer flag: Bool = false,
        cornerRadius: CGFloat = ObsidianTheme.panelCornerRadius,
        glassStyle: SystemGlassStyle = .regular,
        tintColor: NSColor? = nil,
        forceVisualEffectFallback: Bool = false
    ) {
        self.glassView = SystemGlassView(
            frame: NSRect(origin: .zero, size: contentRect.size),
            style: glassStyle,
            cornerRadius: cornerRadius,
            tintColor: tintColor,
            forceVisualEffectFallback: forceVisualEffectFallback
        )

        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)

        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        worksWhenModal = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false

        contentView = glassView
    }

    public func setGlassContent(_ view: NSView) {
        glassView.setContentView(view)
    }

    public func setSwiftUIContent<Content: View>(_ rootView: Content) {
        let hostingView = FirstMouseHostingView(rootView: rootView)
        glassView.setContentView(hostingView)
    }

    public func detachContentAndClose() {
        orderOut(nil)
        glassView.clearContentView()
        contentView = nil
        close()
    }
}

/// Key-window-capable variant of `LiquidGlassPanel` for floating cards containing editable text inputs
/// (such as Wind-Down Shutdown Notes), without altering the non-activating behavior of StagesBar/SnapWheel/Switcher.
@MainActor
public final class KeyableLiquidGlassPanel: LiquidGlassPanel {
    public var onEscapePressed: (() -> Void)?
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func cancelOperation(_ sender: Any?) {
        if let onEscapePressed {
            onEscapePressed()
        } else {
            super.cancelOperation(sender)
        }
    }
}
