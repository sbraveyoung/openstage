import AppKit
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

/// Click-through (`ignoresMouseEvents = true`) Visual Spotlight scrim placed directly `.below`
/// the focused window `CGWindowID` during active Deep Work sessions so background windows softly recede
/// while the active window remains crisp and fully interactive.
@MainActor
public final class VisualSpotlightOverlayController {
    private let orderPanelsOnScreen: Bool
    private var windows: [NSWindow] = []
    private var fadeOutTask: Task<Void, Never>?

    public private(set) var isActive: Bool = false
    public private(set) var currentOpacity: Double = 0.0
    public private(set) var lastRelativeWindowNumber: Int?
    public private(set) var lastOrderingMode: NSWindow.OrderingMode?
    public private(set) var lastUsedReducedMotion: Bool = false

    public var activeWindowCount: Int { windows.count }
    public var allWindowsIgnoreMouseEvents: Bool {
        windows.allSatisfy(\.ignoresMouseEvents)
    }

    public init(orderPanelsOnScreen: Bool = true) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    public func update(
        isActive: Bool,
        opacity: Double,
        focusedWindowID: UInt32?,
        focusedWindowFrame: CGRect?,
        displayFrames: [CGRect],
        reduceMotion: Bool? = nil
    ) {
        let shouldReduceMotion = reduceMotion ?? OpenStageMotionPreferences.shouldReduceMotion
        lastUsedReducedMotion = shouldReduceMotion

        guard isActive,
              let focusedWindowID,
              focusedWindowID > 0,
              !displayFrames.isEmpty else {
            hide(reduceMotion: shouldReduceMotion)
            return
        }

        fadeOutTask?.cancel()
        fadeOutTask = nil

        let clampedOpacity = FocusIntelligenceConfigurationRecord.clampSpotlightOpacity(opacity)
        let targetRelativeNumber = Int(focusedWindowID)

        while windows.count > displayFrames.count {
            let extra = windows.removeLast()
            extra.orderOut(nil)
            extra.close()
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
            window.level = .normal
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            window.alphaValue = shouldReduceMotion ? 1.0 : 0.0
            windows.append(window)
        }

        let scrimColor = ObsidianTheme.visualSpotlightScrimNSColor.withAlphaComponent(clampedOpacity)
        let focusedCenter = focusedWindowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }

        for (window, frame) in zip(windows, displayFrames) {
            window.setFrame(frame, display: true)
            let fillView: NSView
            if let existing = window.contentView {
                fillView = existing
            } else {
                fillView = NSView(frame: NSRect(origin: .zero, size: frame.size))
                window.contentView = fillView
            }
            fillView.frame = NSRect(origin: .zero, size: frame.size)
            fillView.wantsLayer = true
            fillView.layer?.backgroundColor = scrimColor.cgColor
            window.ignoresMouseEvents = true
            window.level = .normal

            let displayContainsFocus: Bool = {
                if let center = focusedCenter {
                    return frame.contains(center)
                }
                return true
            }()

            if orderPanelsOnScreen {
                if displayContainsFocus {
                    window.order(.below, relativeTo: targetRelativeNumber)
                } else {
                    window.orderFrontRegardless()
                }
                if shouldReduceMotion {
                    window.alphaValue = 1.0
                } else {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.18
                        ctx.allowsImplicitAnimation = true
                        window.animator().alphaValue = 1.0
                    }
                }
            } else {
                window.alphaValue = 1.0
            }
        }

        self.isActive = true
        self.currentOpacity = clampedOpacity
        self.lastRelativeWindowNumber = targetRelativeNumber
        self.lastOrderingMode = .below
    }

    public func hide(reduceMotion: Bool? = nil) {
        let shouldReduceMotion = reduceMotion ?? OpenStageMotionPreferences.shouldReduceMotion
        lastUsedReducedMotion = shouldReduceMotion
        fadeOutTask?.cancel()
        fadeOutTask = nil

        guard !windows.isEmpty || isActive else { return }
        isActive = false
        currentOpacity = 0.0
        lastRelativeWindowNumber = nil
        lastOrderingMode = nil

        if !orderPanelsOnScreen || shouldReduceMotion {
            closeAllWindowsImmediately()
            return
        }

        let snapshot = windows
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.allowsImplicitAnimation = true
            for window in snapshot {
                window.animator().alphaValue = 0.0
            }
        }
        fadeOutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, !self.isActive else { return }
            self.closeAllWindowsImmediately()
        }
    }

    public func teardown() {
        fadeOutTask?.cancel()
        fadeOutTask = nil
        isActive = false
        currentOpacity = 0.0
        lastRelativeWindowNumber = nil
        lastOrderingMode = nil
        closeAllWindowsImmediately()
    }

    private func closeAllWindowsImmediately() {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }
}
