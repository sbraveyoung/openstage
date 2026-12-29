import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import os
import SwiftUI

@MainActor
@Observable
public final class SurfaceRimGlowViewModel {
    public var text: String = ""
    public var tone: RitualRimTone = .accent
    public var remainingSeconds: Int = 0
    public var language: AppLanguage = .simplifiedChinese
    public init() {}
}

/// Non-activating click-through multi-display rim glow for ritual packs and external control plane signals.
@MainActor
public final class SurfaceRimGlowOverlayController {
    private struct TeardownBox: @unchecked Sendable {
        var windows: [NSWindow] = []
        var countdownTask: Task<Void, Never>?
    }

    public let viewModel = SurfaceRimGlowViewModel()
    private let orderPanelsOnScreen: Bool
    private var windows: [NSWindow] = [] {
        didSet {
            let value = windows
            teardown.withLock { $0.windows = value }
        }
    }
    private var countdownTask: Task<Void, Never>? {
        didSet {
            let value = countdownTask
            teardown.withLock { $0.countdownTask = value }
        }
    }
    private let teardown = OSAllocatedUnfairLock<TeardownBox>(initialState: TeardownBox())
    private var endsAt: Date?

    deinit {
        let taken = teardown.withLock { state -> TeardownBox in
            let prev = state
            state = TeardownBox()
            return prev
        }
        taken.countdownTask?.cancel()
        if !taken.windows.isEmpty {
            let list = taken.windows
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    for w in list { w.orderOut(nil); w.close() }
                }
            } else {
                Task { @MainActor in
                    for w in list { w.orderOut(nil); w.close() }
                }
            }
        }
    }

    public private(set) var isVisible: Bool = false
    public var activeWindowCount: Int { windows.count }
    public var allWindowsIgnoreMouseEvents: Bool { windows.allSatisfy(\.ignoresMouseEvents) }

    public var onExpired: (() -> Void)?

    public init(orderPanelsOnScreen: Bool = true) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    public func present(
        payload: SurfaceRimPayload?,
        language: AppLanguage,
        displayFrames: [CGRect],
        now: Date = Date()
    ) {
        guard let payload, payload.endsAt > now else {
            hide()
            return
        }
        viewModel.text = payload.text
        viewModel.tone = payload.tone
        viewModel.language = language
        viewModel.remainingSeconds = max(1, Int(ceil(payload.endsAt.timeIntervalSince(now))))
        endsAt = payload.endsAt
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
                    rootView: SurfaceRimGlowView(viewModel: viewModel, showPill: idx == 0)
                )
                windows.append(window)
            }
            window.setFrame(frame, display: true)
            if orderPanelsOnScreen {
                window.orderFrontRegardless()
            }
        }

        if orderPanelsOnScreen {
            startCountdown()
        }
    }

    public func hide() {
        countdownTask?.cancel()
        countdownTask = nil
        endsAt = nil
        isVisible = false
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }

    private func startCountdown() {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, let endsAt = self.endsAt else { return }
                let remaining = Int(ceil(endsAt.timeIntervalSince(Date())))
                if remaining <= 0 {
                    self.hide()
                    self.onExpired?()
                    return
                }
                self.viewModel.remainingSeconds = remaining
            }
        }
    }
}

private struct SurfaceRimGlowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: SurfaceRimGlowViewModel
    let showPill: Bool

    @State private var pulseExpanded: Bool = false

    private var rimColor: Color {
        switch viewModel.tone {
        case .accent:
            return ObsidianTheme.primaryAccent(for: colorScheme)
        case .warm:
            return ObsidianTheme.warning(for: colorScheme)
        case .calm:
            return ObsidianTheme.secondaryAccent(for: colorScheme)
        case .warning:
            return ObsidianTheme.destructive(for: colorScheme)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 0)
                .strokeBorder(
                    rimColor.opacity(reduceMotion ? 0.58 : (pulseExpanded ? 0.78 : 0.34)),
                    lineWidth: reduceMotion ? 4 : (pulseExpanded ? 6 : 3)
                )
                .ignoresSafeArea()
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 1.8).repeatForever(autoreverses: true),
                    value: pulseExpanded
                )

            if showPill {
                HStack(spacing: 8) {
                    Circle()
                        .fill(rimColor)
                        .frame(width: 8, height: 8)
                    Text(viewModel.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                    Text("\(viewModel.remainingSeconds)s")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.92))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(rimColor.opacity(0.65), lineWidth: 1)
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
