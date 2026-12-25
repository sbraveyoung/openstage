import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import SwiftUI

public struct StageIntentionCardPayload: Sendable, Equatable {
    public let stageID: UUID
    public let stageName: String
    public let principles: [String]
    public let elapsedMinutesToday: Int
    public let softDailyBudgetMinutes: Int?
    public let isSoftBudgetExceeded: Bool

    public init(
        stageID: UUID,
        stageName: String,
        principles: [String],
        elapsedMinutesToday: Int,
        softDailyBudgetMinutes: Int?,
        isSoftBudgetExceeded: Bool
    ) {
        self.stageID = stageID
        self.stageName = stageName
        self.principles = principles
        self.elapsedMinutesToday = max(0, elapsedMinutesToday)
        self.softDailyBudgetMinutes = softDailyBudgetMinutes
        self.isSoftBudgetExceeded = isSoftBudgetExceeded
    }
}

public struct UltradianStretchNudgePayload: Sendable, Equatable {
    public let continuousWorkMinutes: Int
    public let thresholdMinutes: Int
    public let suggestedBreakMinutes: Int
    public let triggeredAt: Date

    public init(
        continuousWorkMinutes: Int,
        thresholdMinutes: Int,
        suggestedBreakMinutes: Int = 5,
        triggeredAt: Date = Date()
    ) {
        self.continuousWorkMinutes = max(1, continuousWorkMinutes)
        self.thresholdMinutes = max(1, thresholdMinutes)
        self.suggestedBreakMinutes = max(1, suggestedBreakMinutes)
        self.triggeredAt = triggeredAt
    }
}

@MainActor
@Observable
public final class MorningHandoffViewModel {
    public var note: ShutdownNoteRecord?
    public var showCheckIn: Bool = false
    public var activeNudge: ScheduledCircadianNudge?
    public var gentleReminderBlock: RhythmBlockRecord?
    public var gentleReminderEndsAt: Date?
    public var isGentleReminderPreview: Bool = false
    public var isDryRunSession: Bool = false
    public var lockStagesBannerBlock: RhythmBlockRecord?
    public var lockStagesBannerEndsAt: Date?
    public var lockedStageNames: [String] = []
    public var restStageDisplayName: String = ""
    public var isLockStagesPreview: Bool = false
    public var upcomingBreakBlock: RhythmBlockRecord?
    public var upcomingBreakEndsAt: Date?
    public var showDeepWorkBreakPrompt: Bool = false
    public var currentSnack: ExerciseSnackRecord?
    public var snackLoggedFlash: Bool = false
    public var stageIntentionCard: StageIntentionCardPayload?
    public var dailyWrapUpSummary: DailyWrapUpSummary?
    public var isDailyWrapUpPreview: Bool = false
    public var ultradianStretchNudge: UltradianStretchNudgePayload?

    public var sleepOnsetEase: Int = 3
    public var morningEnergy: Int = 3
    public var phoneFreeInBed: Bool?
    public var todayTopPriority: String = ""
    public var morningSunlightDone: Bool = false
    public var morningHydrationDone: Bool = false
    public var language: AppLanguage = .simplifiedChinese
    public init() {}
}

@MainActor
public final class MorningHandoffController {
    public let viewModel = MorningHandoffViewModel()
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private var panel: KeyableLiquidGlassPanel?
    private var snackFlashTask: Task<Void, Never>?

    public var onDismissNote: (() -> Void)?
    public var onSubmitCheckIn: ((Int, Int, Bool?, String, Bool, Bool) -> Void)?
    public var onDismissCheckIn: (() -> Void)?
    public var onDismissNudge: (() -> Void)?
    public var onRevealJournals: (() -> Void)?
    public var onDismissEarly: (() -> Void)?
    public var onSnooze: ((Int) -> Void)?
    public var onClosePreview: (() -> Void)?
    public var onDismissUpcomingBreak: (() -> Void)?
    public var onDismissDeepWorkBreak: (() -> Void)?
    public var onCompleteExerciseSnack: ((ExerciseSnackRecord?) -> Void)?
    public var onShuffleExerciseSnack: (() -> Void)?
    public var onDismissStageIntentionCard: (() -> Void)?
    public var onDismissDailyWrapUp: (() -> Void)?
    public var onStartUltradianBreak: ((Int) -> Void)?
    public var onDismissUltradianNudge: (() -> Void)?

    public var panelCanBecomeKey: Bool { panel?.canBecomeKey ?? false }

    public init(orderPanelsOnScreen: Bool = true, forceVisualEffectFallback: Bool = false) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func update(
        note: ShutdownNoteRecord?,
        showCheckIn: Bool,
        activeNudge: ScheduledCircadianNudge?,
        gentleReminderBlock: RhythmBlockRecord? = nil,
        gentleReminderEndsAt: Date? = nil,
        isGentleReminderPreview: Bool = false,
        lockStagesBannerBlock: RhythmBlockRecord? = nil,
        lockStagesBannerEndsAt: Date? = nil,
        lockedStageNames: [String] = [],
        restStageDisplayName: String = "",
        isLockStagesPreview: Bool = false,
        isDryRunSession: Bool = false,
        upcomingBreakBlock: RhythmBlockRecord? = nil,
        upcomingBreakEndsAt: Date? = nil,
        showDeepWorkBreakPrompt: Bool = false,
        currentSnack: ExerciseSnackRecord? = nil,
        stageIntentionCard: StageIntentionCardPayload? = nil,
        dailyWrapUpSummary: DailyWrapUpSummary? = nil,
        isDailyWrapUpPreview: Bool = false,
        ultradianStretchNudge: UltradianStretchNudgePayload? = nil,
        language: AppLanguage
    ) {
        viewModel.note = note
        viewModel.showCheckIn = showCheckIn
        viewModel.activeNudge = activeNudge
        viewModel.gentleReminderBlock = gentleReminderBlock
        viewModel.gentleReminderEndsAt = gentleReminderEndsAt
        viewModel.isGentleReminderPreview = isGentleReminderPreview
        viewModel.lockStagesBannerBlock = lockStagesBannerBlock
        viewModel.lockStagesBannerEndsAt = lockStagesBannerEndsAt
        viewModel.lockedStageNames = lockedStageNames
        viewModel.restStageDisplayName = restStageDisplayName
        viewModel.isLockStagesPreview = isLockStagesPreview
        viewModel.isDryRunSession = isDryRunSession
        viewModel.upcomingBreakBlock = upcomingBreakBlock
        viewModel.upcomingBreakEndsAt = upcomingBreakEndsAt
        viewModel.showDeepWorkBreakPrompt = showDeepWorkBreakPrompt
        viewModel.currentSnack = currentSnack
        viewModel.stageIntentionCard = stageIntentionCard
        viewModel.dailyWrapUpSummary = dailyWrapUpSummary
        viewModel.isDailyWrapUpPreview = isDailyWrapUpPreview
        viewModel.ultradianStretchNudge = ultradianStretchNudge
        viewModel.language = language

        let hasAnyContent = note != nil
            || showCheckIn
            || activeNudge != nil
            || gentleReminderBlock != nil
            || lockStagesBannerBlock != nil
            || upcomingBreakBlock != nil
            || showDeepWorkBreakPrompt
            || stageIntentionCard != nil
            || dailyWrapUpSummary != nil
            || ultradianStretchNudge != nil

        guard hasAnyContent else {
            dismiss()
            return
        }

        if panel == nil {
            let p = KeyableLiquidGlassPanel(
                contentRect: NSRect(x: 0, y: 0, width: 392, height: 340),
                styleMask: [.borderless],
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.onEscapePressed = { [weak self] in
                guard let self else { return }
                if self.viewModel.isGentleReminderPreview || self.viewModel.isLockStagesPreview {
                    self.onClosePreview?()
                } else if self.viewModel.dailyWrapUpSummary != nil {
                    self.onDismissDailyWrapUp?()
                } else if self.viewModel.ultradianStretchNudge != nil {
                    self.onDismissUltradianNudge?()
                } else if self.viewModel.stageIntentionCard != nil {
                    self.onDismissStageIntentionCard?()
                } else if self.viewModel.isDryRunSession
                    && (self.viewModel.gentleReminderBlock != nil || self.viewModel.lockStagesBannerBlock != nil) {
                    self.onDismissEarly?()
                }
            }
            let root = MorningHandoffView(
                viewModel: viewModel,
                onDismissNote: { [weak self] in self?.onDismissNote?() },
                onSubmitCheckIn: { [weak self] in
                    guard let self else { return }
                    self.onSubmitCheckIn?(
                        self.viewModel.sleepOnsetEase,
                        self.viewModel.morningEnergy,
                        self.viewModel.phoneFreeInBed,
                        self.viewModel.todayTopPriority,
                        self.viewModel.morningSunlightDone,
                        self.viewModel.morningHydrationDone
                    )
                    self.viewModel.todayTopPriority = ""
                },
                onDismissCheckIn: { [weak self] in self?.onDismissCheckIn?() },
                onDismissNudge: { [weak self] in self?.onDismissNudge?() },
                onRevealJournals: { [weak self] in self?.onRevealJournals?() },
                onDismissEarly: { [weak self] in self?.onDismissEarly?() },
                onSnooze: { [weak self] mins in self?.onSnooze?(mins) },
                onClosePreview: { [weak self] in self?.onClosePreview?() },
                onDismissUpcomingBreak: { [weak self] in self?.onDismissUpcomingBreak?() },
                onDismissDeepWorkBreak: { [weak self] in self?.onDismissDeepWorkBreak?() },
                onCompleteSnack: { [weak self] in
                    self?.handleCompleteSnack()
                },
                onShuffleSnack: { [weak self] in self?.onShuffleExerciseSnack?() },
                onDismissStageIntention: { [weak self] in self?.onDismissStageIntentionCard?() },
                onDismissDailyWrapUp: { [weak self] in self?.onDismissDailyWrapUp?() },
                onStartUltradianBreak: { [weak self] minutes in self?.onStartUltradianBreak?(minutes) },
                onDismissUltradianNudge: { [weak self] in self?.onDismissUltradianNudge?() }
            )
            p.setSwiftUIContent(root)
            panel = p
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first, let panel {
            let vf = screen.visibleFrame
            let wasVisible = panel.isVisible
            let estimatedHeight: CGFloat = {
                var h: CGFloat = 28
                if gentleReminderBlock != nil { h += 195 }
                if lockStagesBannerBlock != nil { h += 175 }
                if upcomingBreakBlock != nil { h += 100 }
                if showDeepWorkBreakPrompt { h += 165 }
                if stageIntentionCard != nil { h += 165 }
                if dailyWrapUpSummary != nil { h += 260 }
                if ultradianStretchNudge != nil { h += 160 }
                if activeNudge != nil { h += 115 }
                if note != nil { h += 175 }
                if showCheckIn { h += 315 }
                return min(max(160, h), max(240, vf.height - 64))
            }()
            panel.setFrame(
                NSRect(
                    x: vf.maxX - 416,
                    y: vf.maxY - estimatedHeight - 24,
                    width: 392,
                    height: estimatedHeight
                ),
                display: true
            )
            if orderPanelsOnScreen {
                if showCheckIn && !wasVisible {
                    panel.makeKeyAndOrderFront(nil)
                } else {
                    panel.orderFrontRegardless()
                }
            }
        }
    }

    public func dismiss() {
        snackFlashTask?.cancel()
        snackFlashTask = nil
        panel?.orderOut(nil)
    }

    internal func triggerPanelCancelOperationForTesting() {
        panel?.cancelOperation(nil)
    }

    internal func triggerCompleteSnackForTesting() {
        handleCompleteSnack()
    }

    private func handleCompleteSnack() {
        if !viewModel.isGentleReminderPreview && !viewModel.isDryRunSession {
            onCompleteExerciseSnack?(viewModel.currentSnack)
        }
        viewModel.snackLoggedFlash = true
        snackFlashTask?.cancel()
        snackFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard let self, !Task.isCancelled else { return }
            self.viewModel.snackLoggedFlash = false
        }
    }
}

private struct MorningHandoffView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: MorningHandoffViewModel
    let onDismissNote: () -> Void
    let onSubmitCheckIn: () -> Void
    let onDismissCheckIn: () -> Void
    let onDismissNudge: () -> Void
    let onRevealJournals: () -> Void
    let onDismissEarly: () -> Void
    let onSnooze: (Int) -> Void
    let onClosePreview: () -> Void
    let onDismissUpcomingBreak: () -> Void
    let onDismissDeepWorkBreak: () -> Void
    let onCompleteSnack: () -> Void
    let onShuffleSnack: () -> Void
    let onDismissStageIntention: () -> Void
    let onDismissDailyWrapUp: () -> Void
    let onStartUltradianBreak: (Int) -> Void
    let onDismissUltradianNudge: () -> Void

    private var language: AppLanguage { viewModel.language }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let block = viewModel.gentleReminderBlock {
                    gentleReminderCard(block)
                }
                if let block = viewModel.lockStagesBannerBlock {
                    lockStagesOnlyCard(block)
                }
                if let block = viewModel.upcomingBreakBlock {
                    upcomingBreakCard(block)
                }
                if viewModel.showDeepWorkBreakPrompt {
                    deepWorkBreakCard
                }
                if let ultradian = viewModel.ultradianStretchNudge {
                    ultradianStretchNudgeCard(ultradian)
                }
                if let intention = viewModel.stageIntentionCard {
                    stageIntentionCard(intention)
                }
                if let wrapUp = viewModel.dailyWrapUpSummary {
                    dailyWrapUpCard(wrapUp)
                }
                if let nudge = viewModel.activeNudge {
                    nudgeCard(nudge)
                }
                if let note = viewModel.note {
                    morningNoteCard(note)
                }
                if viewModel.showCheckIn {
                    morningCheckInCard
                }
            }
            .padding(14)
        }
        .frame(width: 392)
    }

    private func gentleReminderCard(_ block: RhythmBlockRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(block.name, systemImage: block.customSymbolName ?? "bell.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                if viewModel.isGentleReminderPreview {
                    GlassStatusBadge(
                        L10n.string("daily_rhythm.dry_run.preview_badge", language: language),
                        tone: .info,
                        compact: true
                    )
                } else if viewModel.isDryRunSession {
                    GlassStatusBadge(
                        L10n.string("daily_rhythm.dry_run.active_badge", language: language),
                        tone: .info,
                        compact: true
                    )
                }
                Spacer()
                if let endsAt = viewModel.gentleReminderEndsAt {
                    Text(endsAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
            }
            Text(L10n.string("daily_rhythm.gentle.subtitle", language: language))
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            if let snack = viewModel.currentSnack {
                HStack {
                    Text("\(localizedSnackName(snack)) · \(snack.unit == "sec" ? "\(snack.repCount)s" : "\(snack.repCount)×")")
                        .font(.caption.weight(.medium))
                    Spacer()
                    actionSecondaryButton(viewModel.snackLoggedFlash
                        ? L10n.string("daily_rhythm.snack.logged", language: language)
                        : L10n.string("daily_rhythm.snack.plus_one", language: language)) {
                        onCompleteSnack()
                    }
                }
            }
            HStack(spacing: 8) {
                if !viewModel.isGentleReminderPreview && block.allowSnooze {
                    actionSecondaryButton(String(format: L10n.string("daily_rhythm.action.snooze_fmt", language: language), block.snoozeDurationMinutes)) {
                        onSnooze(block.snoozeDurationMinutes)
                    }
                }
                Spacer()
                actionPrimaryButton(L10n.string(
                    viewModel.isGentleReminderPreview
                        ? "daily_rhythm.dry_run.close_preview"
                        : (viewModel.isDryRunSession ? "daily_rhythm.dry_run.exit_curtain" : "daily_rhythm.action.done"),
                    language: language
                )) {
                    if viewModel.isGentleReminderPreview {
                        onClosePreview()
                    } else {
                        onDismissEarly()
                    }
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private func lockStagesOnlyCard(_ block: RhythmBlockRecord) -> some View {
        let lockedText = viewModel.lockedStageNames.isEmpty
            ? L10n.string("daily_rhythm.lock_banner.none_locked", language: language)
            : viewModel.lockedStageNames.joined(separator: " / ")
        let restText = viewModel.restStageDisplayName.isEmpty
            ? L10n.string("daily_rhythm.editor.clean_desktop", language: language)
            : viewModel.restStageDisplayName

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(block.name, systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                GlassStatusBadge(
                    L10n.string("daily_rhythm.mode.lock_stages_only", language: language),
                    tone: .warning,
                    compact: true
                )
                .fixedSize(horizontal: true, vertical: false)
                if viewModel.isLockStagesPreview {
                    GlassStatusBadge(
                        L10n.string("daily_rhythm.dry_run.preview_badge", language: language),
                        tone: .info,
                        compact: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                } else if viewModel.isDryRunSession {
                    GlassStatusBadge(
                        L10n.string("daily_rhythm.dry_run.active_badge", language: language),
                        tone: .info,
                        compact: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 4)
                if let endsAt = viewModel.lockStagesBannerEndsAt {
                    Text(endsAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            Text(String(format: L10n.string("daily_rhythm.lock_banner.locked_fmt", language: language), lockedText))
                .font(.caption.weight(.medium))
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))

            Text(String(format: L10n.string("daily_rhythm.lock_banner.usable_fmt", language: language), restText))
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

            HStack(spacing: 8) {
                if viewModel.isLockStagesPreview {
                    Spacer()
                    actionPrimaryButton(L10n.string("daily_rhythm.dry_run.close_preview", language: language)) {
                        onClosePreview()
                    }
                } else {
                    if block.allowSnooze && (viewModel.isDryRunSession || block.enforcementLevel != .strictCurfew) {
                        actionSecondaryButton(String(format: L10n.string("daily_rhythm.action.snooze_fmt", language: language), block.snoozeDurationMinutes)) {
                            onSnooze(block.snoozeDurationMinutes)
                        }
                    }
                    Spacer()
                    if viewModel.isDryRunSession || (block.allowEarlyDismiss && block.enforcementLevel != .strictCurfew) {
                        actionPrimaryButton(L10n.string(
                            viewModel.isDryRunSession ? "daily_rhythm.dry_run.exit_curtain" : "daily_rhythm.action.done",
                            language: language
                        )) {
                            onDismissEarly()
                        }
                    }
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12, tint: ObsidianTheme.warning(for: colorScheme))
    }

    private func upcomingBreakCard(_ block: RhythmBlockRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(block.name, systemImage: block.customSymbolName ?? "clock.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.sleepCalmAccent(for: colorScheme))
                Spacer()
                if let endsAt = viewModel.upcomingBreakEndsAt {
                    Text(endsAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
            }
            HStack {
                Text(L10n.string("daily_rhythm.upcoming.non_sleep_hint", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                Spacer()
                actionSecondaryButton(L10n.string("common.close", language: language)) {
                    onDismissUpcomingBreak()
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private var deepWorkBreakCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                L10n.string("daily_rhythm.deep_work.done_title", language: language),
                systemImage: "checkmark.seal.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
            if let snack = viewModel.currentSnack {
                Text("\(localizedSnackName(snack)) · \(snack.unit == "sec" ? "\(snack.repCount)s" : "\(snack.repCount)×")")
                    .font(.callout.weight(.medium))
            }
            HStack(spacing: 8) {
                actionPrimaryButton(viewModel.snackLoggedFlash
                    ? L10n.string("daily_rhythm.snack.logged", language: language)
                    : L10n.string("daily_rhythm.snack.plus_one", language: language)) {
                    onCompleteSnack()
                }
                actionSecondaryButton(L10n.string("daily_rhythm.snack.shuffle", language: language)) {
                    onShuffleSnack()
                }
                Spacer()
                actionSecondaryButton(L10n.string("common.close", language: language)) {
                    onDismissDeepWorkBreak()
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private func ultradianStretchNudgeCard(_ payload: UltradianStretchNudgePayload) -> some View {
        let startLabel = String(
            format: L10n.string("context_trigger.ultradian.start_break_fmt", language: language),
            payload.suggestedBreakMinutes
        )
        let dismissLabel = L10n.string("context_trigger.ultradian.dismiss", language: language)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(
                    L10n.string("context_trigger.ultradian.nudge_title", language: language),
                    systemImage: "figure.walk"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)

                Spacer(minLength: 4)

                GlassStatusBadge(
                    String(
                        format: L10n.string("context_trigger.ultradian.elapsed_fmt", language: language),
                        payload.continuousWorkMinutes
                    ),
                    tone: .info,
                    compact: true
                )
                .fixedSize(horizontal: true, vertical: false)
            }

            Text(L10n.string("context_trigger.ultradian.nudge_body", language: language))
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                actionPrimaryButton(startLabel) {
                    withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                        onStartUltradianBreak(payload.suggestedBreakMinutes)
                    }
                }
                .accessibilityLabel(startLabel)

                Spacer()

                actionSecondaryButton(dismissLabel) {
                    withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                        onDismissUltradianNudge()
                    }
                }
                .accessibilityLabel(dismissLabel)
            }
        }
        .glassCard(cornerRadius: 8, padding: 12, tint: ObsidianTheme.primaryAccent(for: colorScheme))
    }

    private func stageIntentionCard(_ payload: StageIntentionCardPayload) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(
                    String(
                        format: L10n.string("focus_intel.principles.card_title_fmt", language: language),
                        payload.stageName
                    ),
                    systemImage: payload.isSoftBudgetExceeded ? "hourglass.bottomhalf.filled" : "checklist"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    payload.isSoftBudgetExceeded
                        ? ObsidianTheme.warning(for: colorScheme)
                        : ObsidianTheme.primaryAccent(for: colorScheme)
                )
                .lineLimit(1)
                .truncationMode(.tail)

                Spacer(minLength: 4)

                if let budget = payload.softDailyBudgetMinutes {
                    GlassStatusBadge(
                        String(
                            format: L10n.string("focus_intel.principles.budget_usage_fmt", language: language),
                            payload.elapsedMinutesToday,
                            budget
                        ),
                        tone: payload.isSoftBudgetExceeded ? .warning : .info,
                        compact: true
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
            }

            if payload.isSoftBudgetExceeded {
                Text(L10n.string("focus_intel.principles.budget_reached", language: language))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ObsidianTheme.warningBadgeText(for: colorScheme))
            }

            if !payload.principles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(payload.principles.enumerated()), id: \.offset) { idx, rule in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            Text(rule)
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                actionSecondaryButton(L10n.string("common.close", language: language)) {
                    onDismissStageIntention()
                }
                .accessibilityLabel(L10n.string("common.close", language: language))
            }
        }
        .glassCard(
            cornerRadius: 8,
            padding: 12,
            tint: payload.isSoftBudgetExceeded ? ObsidianTheme.warning(for: colorScheme) : nil
        )
    }

    private func dailyWrapUpCard(_ summary: DailyWrapUpSummary) -> some View {
        let maxMinutes = max(1, summary.topStageDurations.map(\.minutes).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(
                    L10n.string("focus_intel.wrapup.title", language: language),
                    systemImage: "sparkles"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ObsidianTheme.sleepCalmAccent(for: colorScheme))

                if viewModel.isDailyWrapUpPreview {
                    GlassStatusBadge(
                        L10n.string("daily_rhythm.dry_run.preview_badge", language: language),
                        tone: .info,
                        compact: true
                    )
                }
                Spacer()
                Text(summary.cycleKey)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }

            if !summary.hasAnyActivity {
                Text(L10n.string("focus_intel.wrapup.empty", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            } else {
                HStack(spacing: 8) {
                    GlassStatusBadge(
                        String(format: L10n.string("focus_intel.wrapup.deep_work_fmt", language: language), summary.totalDeepWorkMinutes),
                        tone: .info,
                        compact: true
                    )
                    GlassStatusBadge(
                        String(format: L10n.string("focus_intel.wrapup.exercise_fmt", language: language), summary.exerciseSets),
                        tone: .success,
                        compact: true
                    )
                    if summary.eyeCareBreaksCount > 0 {
                        GlassStatusBadge(
                            String(format: L10n.string("focus_intel.wrapup.eyecare_fmt", language: language), summary.eyeCareBreaksCount),
                            tone: .neutral,
                            compact: true
                        )
                    }
                }

                if !summary.topStageDurations.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.string("focus_intel.wrapup.stages_title", language: language))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        ForEach(summary.topStageDurations) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.stageName)
                                        .font(.caption)
                                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(String(format: L10n.string("focus_intel.wrapup.stage_minutes_fmt", language: language), item.minutes))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                }
                                GeometryReader { geo in
                                    let ratio = min(1.0, max(0.08, Double(item.minutes) / Double(maxMinutes)))
                                    ZStack(alignment: .leading) {
                                        Capsule(style: .continuous)
                                            .fill(ObsidianTheme.wellBackground(for: colorScheme))
                                        Capsule(style: .continuous)
                                            .fill(ObsidianTheme.primaryAccent(for: colorScheme))
                                            .frame(width: geo.size.width * ratio)
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                    }
                }

                if !summary.exerciseRepsSummary.isEmpty {
                    Text(summary.exerciseRepsSummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }

                if !summary.todayOneWin.isEmpty {
                    Text("\(L10n.string("focus_intel.wrapup.win_prefix", language: language)) \(summary.todayOneWin)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                actionPrimaryButton(L10n.string("focus_intel.wrapup.done", language: language)) {
                    onDismissDailyWrapUp()
                }
                .accessibilityLabel(L10n.string("focus_intel.wrapup.done", language: language))
            }
        }
        .glassCard(cornerRadius: 8, padding: 12, tint: ObsidianTheme.sleepCalmAccent(for: colorScheme))
    }

    private func nudgeCard(_ nudge: ScheduledCircadianNudge) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(nudgeTitle(nudge.kind), systemImage: nudgeIcon(nudge.kind))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                Spacer()
                actionPlainButton(L10n.string("common.close", language: language)) {
                    onDismissNudge()
                }
            }
            Text(nudgeBody(nudge.kind))
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private func morningNoteCard(_ note: ShutdownNoteRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("daily_rhythm.morning.note_title", language: language))
                .font(.subheadline.weight(.semibold))
            Text(note.tomorrowFirstStep)
                .font(.callout.weight(.medium))
            if !note.todayOneWin.isEmpty {
                Text("\(L10n.string("daily_rhythm.morning.last_win_prefix", language: language)) \(note.todayOneWin)")
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
            }
            if !note.stoppedAt.isEmpty {
                Text(note.stoppedAt)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
            HStack {
                actionSecondaryButton(L10n.string("daily_rhythm.morning.open_journals", language: language)) {
                    onRevealJournals()
                }
                Spacer()
                actionPrimaryButton(L10n.string("common.close", language: language)) {
                    onDismissNote()
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private var morningCheckInCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("daily_rhythm.checkin.title", language: language))
                .font(.subheadline.weight(.semibold))

            IMEMarkedTextSafeField(
                text: $viewModel.todayTopPriority,
                placeholder: L10n.string("daily_rhythm.morning.top_priority_placeholder", language: language),
                isDarkAppearance: colorScheme == .dark
            )
            .frame(height: 30)

            HStack(spacing: 10) {
                Toggle(L10n.string("daily_rhythm.morning.sunlight_done", language: language), isOn: $viewModel.morningSunlightDone)
                    .font(.caption)
                Toggle(L10n.string("daily_rhythm.morning.hydration_done", language: language), isOn: $viewModel.morningHydrationDone)
                    .font(.caption)
            }

            HStack {
                Text(L10n.string("daily_rhythm.checkin.onset", language: language))
                    .font(.caption)
                Spacer()
                Picker("", selection: $viewModel.sleepOnsetEase) {
                    ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .frame(width: 80)
            }

            HStack {
                Text(L10n.string("daily_rhythm.checkin.energy", language: language))
                    .font(.caption)
                Spacer()
                Picker("", selection: $viewModel.morningEnergy) {
                    ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .frame(width: 80)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("daily_rhythm.checkin.phone_in_bed_q", language: language))
                    .font(.caption)
                HStack(spacing: 8) {
                    selectableChip(
                        L10n.string("daily_rhythm.checkin.phone_free_yes", language: language),
                        selected: viewModel.phoneFreeInBed == true,
                        accent: ObsidianTheme.primaryAccent(for: colorScheme)
                    ) {
                        viewModel.phoneFreeInBed = true
                    }
                    selectableChip(
                        L10n.string("daily_rhythm.checkin.phone_free_no", language: language),
                        selected: viewModel.phoneFreeInBed == false,
                        accent: ObsidianTheme.warning(for: colorScheme)
                    ) {
                        viewModel.phoneFreeInBed = false
                    }
                }
            }

            HStack {
                actionPrimaryButton(L10n.string("daily_rhythm.checkin.submit", language: language)) {
                    onSubmitCheckIn()
                }
                Spacer()
                actionPlainButton(L10n.string("daily_rhythm.checkin.skip", language: language)) {
                    onDismissCheckIn()
                }
            }
        }
        .glassCard(cornerRadius: 8, padding: 12)
    }

    private func actionPrimaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                        .fill(ObsidianTheme.primaryAccent(for: colorScheme))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionSecondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                        .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionPlainButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectableChip(_ title: String, selected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                        .strokeBorder(selected ? accent : ObsidianTheme.border(for: colorScheme), lineWidth: selected ? 1.5 : 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func localizedSnackName(_ snack: ExerciseSnackRecord) -> String {
        guard let key = snack.builtinKey else { return snack.name }
        switch key {
        case "pushups": return L10n.string("daily_rhythm.snack.pushups", language: language)
        case "squats": return L10n.string("daily_rhythm.snack.squats", language: language)
        case "wall_sit": return L10n.string("daily_rhythm.snack.wall_sit", language: language)
        case "chin_tucks": return L10n.string("daily_rhythm.snack.chin_tucks", language: language)
        case "scapular_squeezes": return L10n.string("daily_rhythm.snack.scapular_squeezes", language: language)
        default: return snack.name
        }
    }

    private func nudgeIcon(_ kind: CircadianNudgeKind) -> String {
        switch kind {
        case .morningSunlight: return "sun.max.fill"
        case .caffeineCutoff: return "cup.and.saucer.fill"
        case .warmBath: return "drop.fill"
        case .noNewBigTask: return "hand.raised.fill"
        }
    }

    private func nudgeTitle(_ kind: CircadianNudgeKind) -> String {
        switch kind {
        case .morningSunlight:
            return L10n.string("daily_rhythm.nudge.morningSunlight.title", language: language)
        case .caffeineCutoff:
            return L10n.string("daily_rhythm.nudge.caffeineCutoff.title", language: language)
        case .warmBath:
            return L10n.string("daily_rhythm.nudge.warmBath.title", language: language)
        case .noNewBigTask:
            return L10n.string("daily_rhythm.nudge.noNewBigTask.title", language: language)
        }
    }

    private func nudgeBody(_ kind: CircadianNudgeKind) -> String {
        switch kind {
        case .morningSunlight:
            return L10n.string("daily_rhythm.nudge.morningSunlight.body", language: language)
        case .caffeineCutoff:
            return L10n.string("daily_rhythm.nudge.caffeineCutoff.body", language: language)
        case .warmBath:
            return L10n.string("daily_rhythm.nudge.warmBath.body", language: language)
        case .noNewBigTask:
            return L10n.string("daily_rhythm.nudge.noNewBigTask.body", language: language)
        }
    }
}
