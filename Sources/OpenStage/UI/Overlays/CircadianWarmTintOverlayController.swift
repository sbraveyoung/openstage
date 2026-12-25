import AppKit
import SwiftUI

/// Click-through warm amber low-blue-light screen veil displayed across all connected displays
/// during Sleep Wind-Down and active Sleep curfew (or as automatic fallback when DDC/CI is unavailable).
@MainActor
public final class CircadianWarmTintOverlayController {
    private let orderPanelsOnScreen: Bool
    private var windows: [NSWindow] = []
    private var lastOpacity: Double = 0

    public var activeWindowCount: Int { windows.count }
    public var allWindowsIgnoreMouseEvents: Bool {
        windows.allSatisfy(\.ignoresMouseEvents)
    }

    public init(orderPanelsOnScreen: Bool = true) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    public func update(opacity: Double, displayFrames: [CGRect]) {
        let clamped = min(max(0.0, opacity), 0.55)
        lastOpacity = clamped
        guard clamped > 0.005, !displayFrames.isEmpty else {
            hide()
            return
        }

        while windows.count > displayFrames.count {
            let removed = windows.removeLast()
            removed.orderOut(nil)
            removed.close()
        }

        while windows.count < displayFrames.count {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            windows.append(window)
        }

        let tintColor = ObsidianTheme.circadianWarmTintNSColor.withAlphaComponent(clamped)
        for (window, frame) in zip(windows, displayFrames) {
            window.setFrame(frame, display: true)
            let fill = NSView(frame: NSRect(origin: .zero, size: frame.size))
            fill.wantsLayer = true
            fill.layer?.backgroundColor = tintColor.cgColor
            window.contentView = fill
            window.ignoresMouseEvents = true
            if orderPanelsOnScreen {
                window.orderFrontRegardless()
            }
        }
    }

    public func hide() {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        lastOpacity = 0
    }

    public func currentOpacity() -> Double {
        lastOpacity
    }
}
