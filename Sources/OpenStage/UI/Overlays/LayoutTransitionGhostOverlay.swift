import AppKit
import CoreGraphics
import Foundation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import QuartzCore
import SwiftUI
import os

public struct TransitionGhostSpec: Sendable, Equatable {
    public let windowID: WindowID
    public let fromCGFrame: CGRect
    public let toCGFrame: CGRect

    public init(windowID: WindowID, fromCGFrame: CGRect, toCGFrame: CGRect) {
        self.windowID = windowID
        self.fromCGFrame = fromCGFrame
        self.toCGFrame = toCGFrame
    }
}

/// Renders GPU-accelerated CoreAnimation wireframe ghost transitions (`CAShapeLayer` + `CASpringAnimation`)
/// in a single transient click-through `NSWindow` without `NSHostingView` or `NSGlassEffectView`.
@MainActor
public final class LayoutTransitionGhostOverlayController {
    private struct TeardownBox: @unchecked Sendable {
        var overlayWindow: NSWindow?
        var cleanupTask: Task<Void, Never>?
    }

    public private(set) var isAnimating: Bool = false
    public private(set) var lastTransitionSpecs: [TransitionGhostSpec] = []

    private let orderPanelsOnScreen: Bool
    private let reduceMotionProvider: @MainActor () -> Bool
    private let teardown = OSAllocatedUnfairLock<TeardownBox>(initialState: TeardownBox())

    private var overlayWindow: NSWindow? {
        didSet {
            let value = overlayWindow
            teardown.withLock { $0.overlayWindow = value }
        }
    }

    private var cleanupTask: Task<Void, Never>? {
        didSet {
            let value = cleanupTask
            teardown.withLock { $0.cleanupTask = value }
        }
    }

    private var animationGeneration: UInt64 = 0

    public init(
        orderPanelsOnScreen: Bool = true,
        reduceMotionProvider: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.reduceMotionProvider = reduceMotionProvider
    }

    deinit {
        let taken = teardown.withLock { state -> TeardownBox in
            let prev = state
            state = TeardownBox()
            return prev
        }
        taken.cleanupTask?.cancel()
        if taken.overlayWindow != nil {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    taken.overlayWindow?.orderOut(nil)
                    taken.overlayWindow?.contentView = nil
                    taken.overlayWindow?.close()
                }
            } else {
                Task { @MainActor in
                    taken.overlayWindow?.orderOut(nil)
                    taken.overlayWindow?.contentView = nil
                    taken.overlayWindow?.close()
                }
            }
        }
    }

    public func animateTransitions(
        _ specs: [TransitionGhostSpec],
        primaryDisplayHeight: CGFloat,
        duration: TimeInterval = 0.22
    ) {
        let filtered = specs.filter(Self.isAnimatableTransition)
        guard !filtered.isEmpty, !reduceMotionProvider() else {
            cancel()
            return
        }

        cancel()
        lastTransitionSpecs = filtered

        guard orderPanelsOnScreen else {
            isAnimating = false
            return
        }

        var unionRect = CGRect.null
        var convertedPairs: [(from: CGRect, to: CGRect)] = []
        convertedPairs.reserveCapacity(filtered.count)

        for spec in filtered {
            let fromAppKit = SafeAreaCalculator.toAppKitCoordinates(
                spec.fromCGFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let toAppKit = SafeAreaCalculator.toAppKitCoordinates(
                spec.toCGFrame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            convertedPairs.append((from: fromAppKit, to: toAppKit))
            unionRect = unionRect.union(fromAppKit).union(toAppKit)
        }

        guard !unionRect.isNull, !unionRect.isEmpty else {
            cancel()
            return
        }

        let paddedUnion = unionRect.insetBy(dx: -16, dy: -16)
        guard paddedUnion.width > 1, paddedUnion.height > 1 else {
            cancel()
            return
        }

        let window = ensureOverlayWindow(frame: paddedUnion)
        window.setFrame(paddedUnion, display: false)

        let localBounds = NSRect(origin: .zero, size: paddedUnion.size)
        guard let contentView = window.contentView else {
            cancel()
            return
        }
        contentView.frame = localBounds
        contentView.wantsLayer = true
        guard let rootLayer = contentView.layer else {
            cancel()
            return
        }
        rootLayer.masksToBounds = false
        rootLayer.sublayers?.forEach { $0.removeFromSuperlayer() }

        let scheme: ColorScheme = (window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua) ? .light : .dark
        let baseAccent = NSColor(ObsidianTheme.primaryAccent(for: scheme))
        let resolvedAccent = baseAccent.usingColorSpace(.sRGB) ?? baseAccent
        let strokeCG = resolvedAccent.withAlphaComponent(0.92).cgColor
        let fillCG = resolvedAccent.withAlphaComponent(0.10).cgColor

        let effectiveDuration = max(0.16, duration)

        for pair in convertedPairs {
            let localFrom = CGRect(
                x: pair.from.minX - paddedUnion.minX,
                y: pair.from.minY - paddedUnion.minY,
                width: pair.from.width,
                height: pair.from.height
            )
            let localTo = CGRect(
                x: pair.to.minX - paddedUnion.minX,
                y: pair.to.minY - paddedUnion.minY,
                width: pair.to.width,
                height: pair.to.height
            )
            let fromRadius = min(12.0, min(localFrom.width, localFrom.height) * 0.5)
            let toRadius = min(12.0, min(localTo.width, localTo.height) * 0.5)
            let fromPath = CGPath(roundedRect: localFrom, cornerWidth: fromRadius, cornerHeight: fromRadius, transform: nil)
            let toPath = CGPath(roundedRect: localTo, cornerWidth: toRadius, cornerHeight: toRadius, transform: nil)

            let shapeLayer = CAShapeLayer()
            shapeLayer.frame = rootLayer.bounds
            shapeLayer.lineWidth = 2.0
            shapeLayer.strokeColor = strokeCG
            shapeLayer.fillColor = fillCG
            shapeLayer.path = toPath
            shapeLayer.opacity = 0.0

            let pathAnim = CASpringAnimation(keyPath: "path")
            pathAnim.fromValue = fromPath
            pathAnim.toValue = toPath
            pathAnim.damping = 42.0
            pathAnim.stiffness = 560.0
            pathAnim.mass = 0.9
            let resolvedDuration = min(0.36, max(effectiveDuration, pathAnim.settlingDuration))
            pathAnim.duration = resolvedDuration
            pathAnim.fillMode = .backwards
            pathAnim.isRemovedOnCompletion = true

            let fadeAnim = CABasicAnimation(keyPath: "opacity")
            fadeAnim.fromValue = 1.0
            fadeAnim.toValue = 0.0
            fadeAnim.duration = resolvedDuration
            fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fadeAnim.fillMode = .backwards
            fadeAnim.isRemovedOnCompletion = true

            shapeLayer.add(pathAnim, forKey: "ghostPath")
            shapeLayer.add(fadeAnim, forKey: "ghostOpacity")
            rootLayer.addSublayer(shapeLayer)
        }

        window.orderFrontRegardless()
        isAnimating = true

        animationGeneration &+= 1
        let expectedGeneration = animationGeneration
        let referenceSpring = CASpringAnimation(keyPath: "path")
        referenceSpring.damping = 42.0
        referenceSpring.stiffness = 560.0
        referenceSpring.mass = 0.9
        let cleanupDuration = min(0.36, max(effectiveDuration, referenceSpring.settlingDuration))
        let cleanupDelayMs = Int(((cleanupDuration + 0.04) * 1000.0).rounded(.up))
        cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(max(1, cleanupDelayMs)))
            guard let self, !Task.isCancelled, self.animationGeneration == expectedGeneration else { return }
            self.cancel()
        }
    }

    public func cancel() {
        animationGeneration &+= 1
        cleanupTask?.cancel()
        cleanupTask = nil
        isAnimating = false
        lastTransitionSpecs.removeAll()
        if let window = overlayWindow {
            window.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            overlayWindow = nil
        }
    }

    private func ensureOverlayWindow(frame: CGRect) -> NSWindow {
        if let existing = overlayWindow {
            return existing
        }
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.hidesOnDeactivate = false
        window.animationBehavior = .none

        let hostView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        hostView.wantsLayer = true
        hostView.layer?.masksToBounds = false
        window.contentView = hostView

        overlayWindow = window
        return window
    }

    private static func isAnimatableTransition(_ spec: TransitionGhostSpec) -> Bool {
        let from = spec.fromCGFrame
        let to = spec.toCGFrame
        guard isValidFrame(from), isValidFrame(to) else { return false }
        let dx = abs(to.origin.x - from.origin.x)
        let dy = abs(to.origin.y - from.origin.y)
        let dw = abs(to.size.width - from.size.width)
        let dh = abs(to.size.height - from.size.height)
        return dx >= 2.0 || dy >= 2.0 || dw >= 2.0 || dh >= 2.0
    }

    private static func isValidFrame(_ rect: CGRect) -> Bool {
        !rect.isNull
            && !rect.isInfinite
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 1.0
            && rect.size.height > 1.0
    }
}
