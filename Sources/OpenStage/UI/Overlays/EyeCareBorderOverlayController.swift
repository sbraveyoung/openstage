import AppKit
import Observation
import OpenStagePersistence
import SwiftUI

@MainActor
@Observable
public final class EyeCareBorderViewModel {
    public var remainingSeconds: Int = 20
    public var language: AppLanguage = .simplifiedChinese
    public init() {}
}

/// Non-activating click-through border rim reminding the user to look 6m away during 20-20-20 breaks.
@MainActor
public final class EyeCareBorderOverlayController {
    public let viewModel = EyeCareBorderViewModel()
    private let orderPanelsOnScreen: Bool
    private var windows: [NSWindow] = []

    public private(set) var isVisible: Bool = false
    public var activeWindowCount: Int { windows.count }
    public var allWindowsIgnoreMouseEvents: Bool { windows.allSatisfy(\.ignoresMouseEvents) }

    public init(orderPanelsOnScreen: Bool = true) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    public func update(
        isActive: Bool,
        remainingSeconds: Int,
        language: AppLanguage,
        displayFrames: [CGRect]
    ) {
        guard isActive, remainingSeconds > 0 else {
            hide()
            return
        }
        viewModel.remainingSeconds = remainingSeconds
        viewModel.language = language
        isVisible = true

        let safeFrames = displayFrames.isEmpty ? [CGRect(x: 0, y: 0, width: 1280, height: 800)] : displayFrames
        while windows.count > safeFrames.count {
            let extra = windows.removeLast()
            extra.orderOut(nil)
            extra.close()
        }

        for (idx, frame) in safeFrames.enumerated() {
            let window: NSWindow
            if idx < windows.count {
                window = windows[idx]
            } else {
                window = NSWindow(
                    contentRect: frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isOpaque = false
                window.backgroundColor = .clear
                window.hasShadow = false
                window.ignoresMouseEvents = true
                window.level = .statusBar
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                window.isReleasedWhenClosed = false
                window.contentViewController = NSHostingController(
                    rootView: EyeCareBorderView(viewModel: viewModel, showPill: idx == 0)
                )
                windows.append(window)
            }
            window.setFrame(frame, display: true)
            if orderPanelsOnScreen {
                window.orderFrontRegardless()
            }
        }
    }

    public func hide() {
        isVisible = false
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }
}

private struct EyeCareBorderView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: EyeCareBorderViewModel
    let showPill: Bool

    @State private var pulseExpanded: Bool = false

    var body: some View {
        let borderColor = ObsidianTheme.eyeCareBorderColor(for: colorScheme)
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 0)
                .strokeBorder(
                    borderColor.opacity(reduceMotion ? 0.55 : (pulseExpanded ? 0.72 : 0.30)),
                    lineWidth: reduceMotion ? 4 : (pulseExpanded ? 5 : 3)
                )
                .ignoresSafeArea()
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 2.2).repeatForever(autoreverses: true),
                    value: pulseExpanded
                )

            if showPill {
                HStack(spacing: 8) {
                    Image(systemName: "eye.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(borderColor)
                    Text(String(
                        format: L10n.string("daily_rhythm.eyecare.pill_fmt", language: viewModel.language),
                        viewModel.remainingSeconds
                    ))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.92))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(borderColor.opacity(0.65), lineWidth: 1)
                        )
                )
                .padding(.top, 26)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if !reduceMotion {
                pulseExpanded = true
            }
        }
    }
}
