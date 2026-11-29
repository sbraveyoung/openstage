import AppKit
import SwiftUI

public enum SystemGlassStyle: String, Sendable, CaseIterable {
    case regular
    case clear
    case hud
}

public enum SystemGlassBackend: String, Sendable, Equatable {
    case liquidGlass
    case visualEffect
}

/// Hosts native `NSGlassEffectView` on macOS 26.0+ (routing subviews into `glassView.contentView`)
/// and falls back cleanly to `NSVisualEffectView` on macOS 14.0–15.x.
@MainActor
public final class SystemGlassView: NSView {
    public let activeBackend: SystemGlassBackend
    public var glassStyle: SystemGlassStyle {
        didSet { applyConfiguration() }
    }
    public var cornerRadius: CGFloat {
        didSet { applyConfiguration() }
    }
    public var tintColor: NSColor? {
        didSet { applyConfiguration() }
    }

    private let backingView: NSView
    private var hostedContentView: NSView?

    public init(
        frame frameRect: NSRect = .zero,
        style: SystemGlassStyle = .regular,
        cornerRadius: CGFloat = 16,
        tintColor: NSColor? = nil,
        forceVisualEffectFallback: Bool = false
    ) {
        self.glassStyle = style
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor

        if !forceVisualEffectFallback, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frameRect)
            self.backingView = glass
            self.activeBackend = .liquidGlass
        } else {
            let effect = NSVisualEffectView(frame: frameRect)
            self.backingView = effect
            self.activeBackend = .visualEffect
        }

        super.init(frame: frameRect)
        wantsLayer = true
        embedBackingView()
        applyConfiguration()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Returns the actual view into which glass content is hosted:
    /// `NSGlassEffectView.contentView` on macOS 26+ (after `setContentView`), or the `NSVisualEffectView` on fallback.
    public var glassContentContainer: NSView? {
        if activeBackend == .liquidGlass, #available(macOS 26.0, *), let glass = backingView as? NSGlassEffectView {
            return glass.contentView
        }
        return backingView
    }

    /// Exposes the underlying `NSGlassEffectView` or `NSVisualEffectView` for layout/testing inspection.
    public var underlyingEffectView: NSView {
        backingView
    }

    public func setContentView(_ view: NSView) {
        hostedContentView = view

        if activeBackend == .liquidGlass, #available(macOS 26.0, *), let glass = backingView as? NSGlassEffectView {
            glass.contentView = view
            return
        }

        for existing in backingView.subviews {
            existing.removeFromSuperview()
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        backingView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: backingView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: backingView.trailingAnchor),
            view.topAnchor.constraint(equalTo: backingView.topAnchor),
            view.bottomAnchor.constraint(equalTo: backingView.bottomAnchor)
        ])
    }

    public func clearContentView() {
        if activeBackend == .liquidGlass, #available(macOS 26.0, *), let glass = backingView as? NSGlassEffectView {
            glass.contentView = nil
        }
        hostedContentView?.removeFromSuperview()
        hostedContentView = nil
        for existing in backingView.subviews {
            existing.removeFromSuperview()
        }
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func embedBackingView() {
        backingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backingView)
        NSLayoutConstraint.activate([
            backingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backingView.topAnchor.constraint(equalTo: topAnchor),
            backingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func applyConfiguration() {
        if activeBackend == .liquidGlass, #available(macOS 26.0, *), let glass = backingView as? NSGlassEffectView {
            switch glassStyle {
            case .regular, .hud:
                glass.style = .regular
            case .clear:
                glass.style = .clear
            }
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
        } else if let effect = backingView as? NSVisualEffectView {
            switch glassStyle {
            case .regular:
                effect.material = .popover
                effect.blendingMode = .behindWindow
            case .clear:
                effect.material = .underWindowBackground
                effect.blendingMode = .behindWindow
            case .hud:
                effect.material = .hudWindow
                effect.blendingMode = .behindWindow
            }
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            if let tintColor {
                effect.layer?.backgroundColor = tintColor.withAlphaComponent(0.12).cgColor
            } else {
                effect.layer?.backgroundColor = nil
            }
        }
    }
}

/// SwiftUI bridge for `SystemGlassView`.
@MainActor
public struct SystemGlassBackground: NSViewRepresentable {
    public var style: SystemGlassStyle
    public var cornerRadius: CGFloat
    public var tintColor: NSColor?
    public var forceVisualEffectFallback: Bool

    public init(
        style: SystemGlassStyle = .regular,
        cornerRadius: CGFloat = 16,
        tintColor: NSColor? = nil,
        forceVisualEffectFallback: Bool = false
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func makeNSView(context: Context) -> SystemGlassView {
        SystemGlassView(
            style: style,
            cornerRadius: cornerRadius,
            tintColor: tintColor,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
    }

    public func updateNSView(_ nsView: SystemGlassView, context: Context) {
        nsView.glassStyle = style
        nsView.cornerRadius = cornerRadius
        nsView.tintColor = tintColor
    }
}

/// `NSHostingView` subclass that accepts first-mouse clicks while hosted inside non-activating floating panels.
@MainActor
public final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    public var onFileDraggingUpdated: ((CGPoint) -> Void)?
    public var onFileDraggingExited: (() -> Void)?

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public func enableFileDragHoverTracking() {
        registerForDraggedTypes([.fileURL])
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleFileDrag(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleFileDrag(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onFileDraggingExited?()
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onFileDraggingExited?()
        return false
    }

    private func handleFileDrag(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let hasFiles = sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
        guard hasFiles else {
            onFileDraggingExited?()
            return []
        }
        if let window {
            let screenPoint = window.convertPoint(toScreen: sender.draggingLocation)
            onFileDraggingUpdated?(screenPoint)
        }
        return .generic
    }
}
