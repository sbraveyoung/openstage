import AppKit
import Observation
import OpenStagePersistence
import SwiftUI

@MainActor
@Observable
public final class WindDownCardViewModel {
    public var blockName: String = ""
    public var endsAt: Date?
    public var isInPreDisconnectWarning: Bool = false
    public var stoppedAt: String = ""
    public var tomorrowFirstStep: String = ""
    public var todayOneWin: String = ""
    public var strayThoughts: String = ""
    public var phoneParkedConfirmed: Bool = false
    public var manualLampDimmedConfirmed: Bool = false
    public var saved: Bool = false
    public var language: AppLanguage = .simplifiedChinese
    public init() {}
}

@MainActor
public final class WindDownCardController {
    public let viewModel = WindDownCardViewModel()
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private var panel: KeyableLiquidGlassPanel?
    public var onSaveNote: ((String, String, String, String, Bool, Bool) -> Void)?
    public var onDismissedByUser: (() -> Void)?

    public var panelCanBecomeKey: Bool { panel?.canBecomeKey ?? false }

    public init(orderPanelsOnScreen: Bool = true, forceVisualEffectFallback: Bool = false) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func present(
        block: RhythmBlockRecord,
        endsAt: Date?,
        isInPreDisconnectWarning: Bool,
        language: AppLanguage
    ) {
        viewModel.blockName = block.name
        viewModel.endsAt = endsAt
        viewModel.isInPreDisconnectWarning = isInPreDisconnectWarning
        viewModel.language = language

        if panel == nil {
            let p = KeyableLiquidGlassPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 486),
                styleMask: [.borderless],
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let root = WindDownCardView(
                viewModel: viewModel,
                onSave: { [weak self] in
                    guard let self else { return }
                    self.onSaveNote?(
                        self.viewModel.stoppedAt,
                        self.viewModel.tomorrowFirstStep,
                        self.viewModel.todayOneWin,
                        self.viewModel.strayThoughts,
                        self.viewModel.phoneParkedConfirmed,
                        self.viewModel.manualLampDimmedConfirmed
                    )
                    self.viewModel.saved = true
                },
                onDismiss: { [weak self] in
                    guard let self else { return }
                    self.dismiss()
                    self.onDismissedByUser?()
                }
            )
            p.setSwiftUIContent(root)
            panel = p
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first, let panel {
            let vf = screen.visibleFrame
            let wasVisible = panel.isVisible
            panel.setFrameOrigin(NSPoint(x: vf.maxX - 404, y: vf.maxY - 510))
            if orderPanelsOnScreen {
                if !wasVisible {
                    panel.makeKeyAndOrderFront(nil)
                } else {
                    panel.orderFrontRegardless()
                }
            }
        }
    }

    public func dismiss() {
        panel?.orderOut(nil)
    }
}

private struct WindDownCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: WindDownCardViewModel
    let onSave: () -> Void
    let onDismiss: () -> Void

    private var language: AppLanguage { viewModel.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(viewModel.blockName, systemImage: "sunset.fill")
                    .font(.headline)
                    .foregroundStyle(ObsidianTheme.sleepCalmAccent(for: colorScheme))
                Spacer()
                if let endsAt = viewModel.endsAt {
                    Text(endsAt, style: .timer)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
            }

            if viewModel.isInPreDisconnectWarning {
                GlassBanner(
                    tone: .warning,
                    iconName: "exclamationmark.triangle.fill",
                    message: L10n.string("daily_rhythm.wind_down.pre_disconnect_warning", language: language),
                    cornerRadius: 8
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("daily_rhythm.shutdown.title", language: language))
                    .font(.subheadline.weight(.semibold))
                IMEMarkedTextSafeField(
                    text: $viewModel.stoppedAt,
                    placeholder: L10n.string("daily_rhythm.shutdown.stopped_at", language: language),
                    isDarkAppearance: colorScheme == .dark
                )
                .frame(height: 30)
                IMEMarkedTextSafeField(
                    text: $viewModel.tomorrowFirstStep,
                    placeholder: L10n.string("daily_rhythm.shutdown.tomorrow_step", language: language),
                    isDarkAppearance: colorScheme == .dark,
                    onSubmit: onSave
                )
                .frame(height: 30)
                IMEMarkedTextSafeField(
                    text: $viewModel.todayOneWin,
                    placeholder: L10n.string("daily_rhythm.shutdown.today_win", language: language),
                    isDarkAppearance: colorScheme == .dark
                )
                .frame(height: 30)
                IMEMarkedTextSafeField(
                    text: $viewModel.strayThoughts,
                    placeholder: L10n.string("daily_rhythm.shutdown.stray_thoughts", language: language),
                    isDarkAppearance: colorScheme == .dark
                )
                .frame(height: 30)

                Toggle(
                    L10n.string("daily_rhythm.ritual.phone_parked", language: language),
                    isOn: $viewModel.phoneParkedConfirmed
                )
                .font(.caption)

                Toggle(
                    L10n.string("daily_rhythm.ritual.manual_lamp", language: language),
                    isOn: $viewModel.manualLampDimmedConfirmed
                )
                .font(.caption)
            }
            .glassCard(cornerRadius: 8, padding: 12)

            HStack {
                Button {
                    onSave()
                } label: {
                    Text(viewModel.saved
                        ? L10n.string("daily_rhythm.shutdown.saved", language: language)
                        : L10n.string("daily_rhythm.shutdown.save_button", language: language))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .fill(ObsidianTheme.primaryAccent(for: colorScheme))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    Text(L10n.string("common.close", language: language))
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
