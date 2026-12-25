import AppKit
import OpenStagePersistence
import SwiftUI

/// Per-display click-through dimming & warm eye-care overlay input specification.
public struct DisplayVeilOverlaySpec: Sendable, Equatable {
    public let displayKey: String
    public let frame: CGRect
    public let softwareDimOpacity: Double
    public let warmTintOpacity: Double

    public init(
        displayKey: String,
        frame: CGRect,
        softwareDimOpacity: Double = 0.0,
        warmTintOpacity: Double = 0.0
    ) {
        self.displayKey = displayKey
        self.frame = frame
        self.softwareDimOpacity = PerDisplayControlPreferenceRecord.clampOpacity(
            softwareDimOpacity,
            max: PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity
        )
        self.warmTintOpacity = PerDisplayControlPreferenceRecord.clampOpacity(
            warmTintOpacity,
            max: PerDisplayControlPreferenceRecord.maxWarmTintOpacity
        )
    }

    public init(preference: PerDisplayControlPreferenceRecord, frame: CGRect) {
        self.init(
            displayKey: preference.displayKey,
            frame: frame,
            softwareDimOpacity: preference.softwareDimOpacity,
            warmTintOpacity: preference.warmTintOpacity
        )
    }
}

/// Effective composited veil state rendered inside a single click-through `NSWindow` per display.
public struct DisplayVeilCompositeState: Sendable, Equatable {
    public let displayKey: String
    public let frame: CGRect
    public let softwareDimOpacity: Double
    public let warmTintOpacity: Double
}

private final class DisplayVeilCompositeView: NSView {
    private let dimLayer = CALayer()
    private let warmLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        dimLayer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        warmLayer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(dimLayer)
        layer?.addSublayer(warmLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        dimLayer.frame = bounds
        warmLayer.frame = bounds
    }

    func apply(softwareDimOpacity: Double, warmTintOpacity: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.frame = bounds
        warmLayer.frame = bounds
        dimLayer.backgroundColor = softwareDimOpacity > 0.005
            ? NSColor.black.withAlphaComponent(softwareDimOpacity).cgColor
            : NSColor.clear.cgColor
        warmLayer.backgroundColor = warmTintOpacity > 0.005
            ? ObsidianTheme.circadianWarmTintNSColor.withAlphaComponent(warmTintOpacity).cgColor
            : NSColor.clear.cgColor
        CATransaction.commit()
    }
}

/// Click-through low-blue-light warm amber & deep software dimming screen veil rendered inside
/// a single click-through `NSWindow` per display. Combines Daily Rhythm circadian warmth with
/// per-display eye-care presets and deep software dimming (`0...0.75`) without weakening Sleep wind-down warmth.
@MainActor
public final class CircadianWarmTintOverlayController {
    private let orderPanelsOnScreen: Bool
    private var windows: [NSWindow] = []
    private var dailyRhythmWarmOpacity: Double = 0
    private var dailyRhythmDisplayFrames: [CGRect] = []
    private var perDisplaySpecs: [DisplayVeilOverlaySpec] = []
    private var lastOpacity: Double = 0

    public private(set) var activeCompositeStates: [DisplayVeilCompositeState] = []

    public var activeWindowCount: Int { windows.count }
    public var allWindowsIgnoreMouseEvents: Bool {
        windows.allSatisfy(\.ignoresMouseEvents)
    }

    public init(orderPanelsOnScreen: Bool = true) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    /// Backward-compatible Daily Rhythm entry point updating global circadian warm tint opacity.
    public func update(opacity: Double, displayFrames: [CGRect]) {
        dailyRhythmWarmOpacity = PerDisplayControlPreferenceRecord.clampOpacity(
            opacity,
            max: PerDisplayControlPreferenceRecord.maxWarmTintOpacity
        )
        dailyRhythmDisplayFrames = displayFrames
        recomposite()
    }

    /// Updates per-display software dimming (`0...0.75`) and warm preset tint (`0...0.55`),
    /// taking `max` with any active Daily Rhythm circadian opacity so Sleep wind-down is never weakened.
    public func updatePerDisplay(_ specs: [DisplayVeilOverlaySpec]) {
        perDisplaySpecs = specs
        recomposite()
    }

    /// Clears per-display display-control veil overrides while keeping any active Daily Rhythm warmth intact.
    public func clearPerDisplayOverrides() {
        perDisplaySpecs.removeAll()
        recomposite()
    }

    public func hide() {
        closeAllWindows()
        dailyRhythmWarmOpacity = 0
        dailyRhythmDisplayFrames.removeAll()
        perDisplaySpecs.removeAll()
        activeCompositeStates.removeAll()
        lastOpacity = 0
    }

    public func currentOpacity() -> Double {
        lastOpacity
    }

    private func recomposite() {
        let resolved: [DisplayVeilCompositeState]
        if !perDisplaySpecs.isEmpty {
            var states: [DisplayVeilCompositeState] = perDisplaySpecs.compactMap { spec in
                let dim = PerDisplayControlPreferenceRecord.clampOpacity(
                    spec.softwareDimOpacity,
                    max: PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity
                )
                let warm = PerDisplayControlPreferenceRecord.clampOpacity(
                    max(spec.warmTintOpacity, dailyRhythmWarmOpacity),
                    max: PerDisplayControlPreferenceRecord.maxWarmTintOpacity
                )
                guard dim > 0.005 || warm > 0.005 else { return nil }
                return DisplayVeilCompositeState(
                    displayKey: spec.displayKey,
                    frame: spec.frame,
                    softwareDimOpacity: dim,
                    warmTintOpacity: warm
                )
            }
            if dailyRhythmWarmOpacity > 0.005 {
                for (index, frame) in dailyRhythmDisplayFrames.enumerated() {
                    let isCovered = perDisplaySpecs.contains { Self.framesRepresentSameDisplay($0.frame, frame) }
                    if !isCovered {
                        states.append(
                            DisplayVeilCompositeState(
                                displayKey: "daily-rhythm-\(index)",
                                frame: frame,
                                softwareDimOpacity: 0.0,
                                warmTintOpacity: dailyRhythmWarmOpacity
                            )
                        )
                    }
                }
            }
            resolved = states
        } else {
            guard dailyRhythmWarmOpacity > 0.005, !dailyRhythmDisplayFrames.isEmpty else {
                closeAllWindows()
                activeCompositeStates.removeAll()
                lastOpacity = 0
                return
            }
            resolved = dailyRhythmDisplayFrames.enumerated().map { index, frame in
                DisplayVeilCompositeState(
                    displayKey: "display-\(index)",
                    frame: frame,
                    softwareDimOpacity: 0.0,
                    warmTintOpacity: dailyRhythmWarmOpacity
                )
            }
        }

        activeCompositeStates = resolved
        lastOpacity = resolved.map(\.warmTintOpacity).max() ?? 0.0

        guard !resolved.isEmpty else {
            closeAllWindows()
            return
        }

        while windows.count > resolved.count {
            let removed = windows.removeLast()
            removed.orderOut(nil)
            removed.close()
        }

        while windows.count < resolved.count {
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
            window.contentView = DisplayVeilCompositeView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
            windows.append(window)
        }

        for (window, state) in zip(windows, resolved) {
            window.setFrame(state.frame, display: true)
            let compositeView: DisplayVeilCompositeView
            if let existing = window.contentView as? DisplayVeilCompositeView {
                compositeView = existing
                compositeView.frame = NSRect(origin: .zero, size: state.frame.size)
            } else {
                let created = DisplayVeilCompositeView(frame: NSRect(origin: .zero, size: state.frame.size))
                window.contentView = created
                compositeView = created
            }
            compositeView.apply(
                softwareDimOpacity: state.softwareDimOpacity,
                warmTintOpacity: state.warmTintOpacity
            )
            window.ignoresMouseEvents = true
            if orderPanelsOnScreen {
                window.orderFrontRegardless()
            }
        }
    }

    private static func framesRepresentSameDisplay(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        if abs(lhs.origin.x - rhs.origin.x) <= 2.0
            && abs(lhs.origin.y - rhs.origin.y) <= 2.0
            && abs(lhs.width - rhs.width) <= 2.0
            && abs(lhs.height - rhs.height) <= 2.0 {
            return true
        }
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return false }
        let rhsArea = rhs.width * rhs.height
        guard rhsArea > 0 else { return false }
        return (intersection.width * intersection.height) >= rhsArea * 0.5
    }

    private func closeAllWindows() {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }
}
