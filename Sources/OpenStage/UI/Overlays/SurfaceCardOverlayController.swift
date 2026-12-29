import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import os
import SwiftUI

@MainActor
@Observable
public final class SurfaceCardViewModel {
    public var payload: SurfaceCardPayload?
    public var language: AppLanguage = .simplifiedChinese
    public init() {}
}

/// Non-blocking top-right floating action card for ritual packs and external control plane notifications.
@MainActor
public final class SurfaceCardOverlayController {
    private struct TeardownBox: @unchecked Sendable {
        var panel: KeyableLiquidGlassPanel?
        var autoDismissTask: Task<Void, Never>?
    }

    public let viewModel = SurfaceCardViewModel()
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private var panel: KeyableLiquidGlassPanel? {
        didSet {
            let value = panel
            teardown.withLock { $0.panel = value }
        }
    }
    private var autoDismissTask: Task<Void, Never>? {
        didSet {
            let value = autoDismissTask
            teardown.withLock { $0.autoDismissTask = value }
        }
    }
    private let teardown = OSAllocatedUnfairLock<TeardownBox>(initialState: TeardownBox())

    deinit {
        let taken = teardown.withLock { state -> TeardownBox in
            let prev = state
            state = TeardownBox()
            return prev
        }
        taken.autoDismissTask?.cancel()
        if taken.panel != nil {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    taken.panel?.orderOut(nil)
                    taken.panel?.close()
                }
            } else {
                Task { @MainActor in
                    taken.panel?.orderOut(nil)
                    taken.panel?.close()
                }
            }
        }
    }

    public var onComplete: (() -> Void)?
    public var onStartPacer: (() -> Void)?
    public var onSnooze: ((Int) -> Void)?
    public var onDismiss: (() -> Void)?

    public var isVisible: Bool { panel != nil && viewModel.payload != nil }

    public init(orderPanelsOnScreen: Bool = true, forceVisualEffectFallback: Bool = false) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func present(payload: SurfaceCardPayload?, language: AppLanguage) {
        guard let payload else {
            dismiss()
            return
        }

        let isNew = (viewModel.payload?.id != payload.id)
        viewModel.payload = payload
        viewModel.language = language

        if panel == nil {
            let p = KeyableLiquidGlassPanel(
                contentRect: NSRect(x: 0, y: 0, width: 348, height: 152),
                styleMask: [.borderless],
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.onEscapePressed = { [weak self] in
                self?.onDismiss?()
            }
            p.setSwiftUIContent(
                SurfaceCardView(
                    viewModel: viewModel,
                    onComplete: { [weak self] in self?.onComplete?() },
                    onStartPacer: { [weak self] in self?.onStartPacer?() },
                    onSnooze: { [weak self] mins in self?.onSnooze?(mins) },
                    onDismiss: { [weak self] in self?.onDismiss?() }
                )
                .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
            )
            panel = p
        }

        if let panel, let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let size = NSSize(width: 348, height: 152)
            let origin = NSPoint(
                x: vf.maxX - size.width - 18,
                y: vf.maxY - size.height - 18
            )
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }

        if isNew {
            autoDismissTask?.cancel()
            autoDismissTask = nil
            if orderPanelsOnScreen, let seconds = payload.autoDismissSeconds, seconds > 0 {
                autoDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard let self, !Task.isCancelled else { return }
                    self.onDismiss?()
                }
            }
        }
    }

    public func dismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        viewModel.payload = nil
        if let panel {
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
    }
}

private struct SurfaceCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: SurfaceCardViewModel
    let onComplete: () -> Void
    let onStartPacer: () -> Void
    let onSnooze: (Int) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let language = viewModel.language
        let payload = viewModel.payload
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: payload?.symbolName ?? "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(payload?.title ?? "")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                        if let count = payload?.todayCount {
                            Text(String(format: L10n.string("extensions.badge.today_fmt", language: language), count))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(ObsidianTheme.elevatedBackground(for: colorScheme))
                                )
                        }
                        Spacer()
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.string("common.close", language: language))
                    }

                    if let body = payload?.body, !body.isEmpty {
                        Text(body)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            .lineLimit(2)
                    }
                }
            }

            HStack(spacing: 8) {
                if let source = payload?.sourceLabel, !source.isEmpty {
                    Text(source)
                        .font(.caption2)
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .lineLimit(1)
                }
                Spacer()
                if payload?.hasPacer == true {
                    Button(L10n.string("extensions.action.start_pacer", language: language)) {
                        onStartPacer()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let payload, !payload.isExternal {
                    Button(String(format: L10n.string("extensions.action.snooze_fmt", language: language), payload.snoozeMinutes)) {
                        onSnooze(payload.snoozeMinutes)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button(L10n.string("extensions.action.done", language: language)) {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 348, alignment: .leading)
    }
}
