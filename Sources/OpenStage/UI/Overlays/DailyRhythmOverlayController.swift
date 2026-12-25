import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

@MainActor
@Observable
public final class DailyRhythmOverlayViewModel {
    public var block: RhythmBlockRecord = .sleepTemplate()
    public var endsAt: Date?
    public var startedAt: Date?
    public var remainingPasses: Int = 1
    public var language: AppLanguage = .simplifiedChinese
    public var localAudioFilePath: String?
    public var isDryRunPreview: Bool = false
    public var isDryRunSession: Bool = false
    public var isDryRunDismissible: Bool { isDryRunPreview || isDryRunSession }

    // Exercise Snack integration for non-Sleep break overlays
    public var currentSnack: ExerciseSnackRecord?
    public var todayExerciseSets: Int = 0
    public var todayExerciseSummary: String = ""
    public var snackCompletedFlash: Bool = false

    // Focused-break early dismiss calm countdown
    public var earlyDismissElapsedSeconds: Int = 0

    // Breathing guide
    public var selectedPattern: BreathingPattern = .physiologicalSigh
    public var isBreathingActive: Bool = false
    public var isAudioPacerEnabled: Bool = true
    public var pacerVolume: Double = 0.35
    public var isLocalTrackPlaying: Bool = false
    public var activeBreathingPhase: BreathingPhaseKind = .inhale
    public var breathingElapsedSeconds: Int = 0
    public var breathingTargetSeconds: Int = 60

    // Progressive-disclosure one-way Brain-Dump capsule
    public var isBrainDumpExpanded: Bool = false
    public var brainDumpInput: String = ""
    public var brainDumpSavedFeedback: Bool = false
    public var brainDumpFocusToken: Int = 0

    // CBT-I "Can't Sleep?" 3-step rescue card (ZERO work unlock paths)
    public var isCBTICardPresented: Bool = false

    // High-friction Emergency Pass / Quit Guard
    public var isPassModalPresented: Bool = false
    public var isPreviewPassModalMode: Bool = false
    public var passModalKind: EmergencyPassKind = .temporaryPass
    public var elapsedPassCountdownSeconds: Int = 0
    public var expectedConfirmationPhrase: String = ""
    public var typedConfirmationPhrase: String = ""
    public var overrideReason: String = ""
    public var passFeedbackMessage: String?

    public var canConfirmEmergencyPass: Bool {
        guard passModalKind == .quitOverride || remainingPasses > 0 else { return false }
        let trimmedTyped = typedConfirmationPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExpected = expectedConfirmationPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return elapsedPassCountdownSeconds >= DailyRhythmManager.requiredEmergencyCountdownSeconds
            && !trimmedExpected.isEmpty
            && trimmedTyped == trimmedExpected
    }

    public var remainingEarlyDismissWaitSeconds: Int {
        if isDryRunDismissible {
            return 0
        }
        return max(0, block.earlyDismissWaitSeconds - earlyDismissElapsedSeconds)
    }

    public var canDismissEarlyNow: Bool {
        isDryRunDismissible || (block.allowEarlyDismiss && remainingEarlyDismissWaitSeconds == 0)
    }

    public init() {}
}

/// Key-window-capable borderless window so curfew overlay text fields receive keyboard and IME input.
/// Escape only closes safe previews; formal curfew cannot be dismissed via Escape.
@MainActor
private final class KeyableCurfewOverlayWindow: NSWindow {
    var onEscapePressed: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        if let onEscapePressed {
            onEscapePressed()
        }
    }
}

@MainActor
public final class DailyRhythmOverlayController {
    public let viewModel = DailyRhythmOverlayViewModel()
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private var windows: [NSWindow] = []
    private var audioGuide: any SleepAudioGuiding = NoOpSleepAudioGuide()
    private var lastConfiguredPacerEnabled: Bool?
    private var breathingTask: Task<Void, Never>?
    private var passCountdownTask: Task<Void, Never>?
    private var earlyDismissTask: Task<Void, Never>?
    private var snackFlashTask: Task<Void, Never>?
    private var brainDumpFlashTask: Task<Void, Never>?

    public var onSubmitBrainDump: ((String) -> Void)?
    public var onConfirmEmergencyPass: ((Int, String, String, String, EmergencyPassKind) -> EmergencyPassOutcome)?
    public var onOpenSafeRecovery: (() -> Void)?
    public var onDismissEarly: (() -> Void)?
    public var onSnooze: ((Int) -> Void)?
    public var onCloseDryRunPreview: (() -> Void)?
    public var onPreviewPassModalDismissed: (() -> Void)?
    public var onUserInteraction: (() -> Void)?
    public var onPassModalVisibilityChanged: ((Bool) -> Void)?
    public var onCompleteExerciseSnack: ((ExerciseSnackRecord?) -> Void)?
    public var onShuffleExerciseSnack: (() -> Void)?

    public private(set) var isPresented: Bool = false
    public var activeWindowCount: Int { windows.count }
    public var primaryWindowCanBecomeKey: Bool { windows.first?.canBecomeKey ?? false }
    func windowIsPrimaryOnlyKeyTarget(secondaryIndex: Int) -> Bool {
        guard secondaryIndex < windows.count else { return false }
        return !windows[secondaryIndex].canBecomeKey
    }
    var primaryContentViewControllerIdentity: ObjectIdentifier? {
        windows.first?.contentViewController.map(ObjectIdentifier.init)
    }

    public init(orderPanelsOnScreen: Bool = true, forceVisualEffectFallback: Bool = false) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func present(
        block: RhythmBlockRecord,
        endsAt: Date?,
        remainingPasses: Int,
        language: AppLanguage,
        audioGuide: any SleepAudioGuiding,
        localAudioPath: String?,
        audioConfig: SleepAudioConfigRecord = SleepAudioConfigRecord(),
        isDryRunPreview: Bool = false,
        isDryRunSession: Bool = false,
        currentSnack: ExerciseSnackRecord? = nil,
        todayExerciseSets: Int = 0,
        todayExerciseSummary: String = "",
        displayFrames: [CGRect],
        openQuitGuardImmediately: Bool = false,
        autoOpenPassModalKind: EmergencyPassKind? = nil
    ) {
        let wasPresented = isPresented
        let blockChanged = !wasPresented
            || viewModel.block.id != block.id
            || viewModel.block.category != block.category
            || viewModel.isDryRunPreview != isDryRunPreview
            || viewModel.isDryRunSession != isDryRunSession
        self.audioGuide = audioGuide
        if blockChanged {
            viewModel.startedAt = Date()
            viewModel.earlyDismissElapsedSeconds = 0
            viewModel.isBrainDumpExpanded = false
            viewModel.isCBTICardPresented = false
            startEarlyDismissCountdownIfNeeded(block: block)
        }
        viewModel.block = block
        viewModel.endsAt = endsAt
        viewModel.remainingPasses = remainingPasses
        viewModel.language = language
        viewModel.localAudioFilePath = localAudioPath
        viewModel.isDryRunPreview = isDryRunPreview
        viewModel.isDryRunSession = isDryRunSession
        viewModel.currentSnack = currentSnack
        viewModel.todayExerciseSets = todayExerciseSets
        viewModel.todayExerciseSummary = todayExerciseSummary
        viewModel.pacerVolume = min(max(0.0, audioConfig.pacerVolume), 1.0)
        if !wasPresented || lastConfiguredPacerEnabled != audioConfig.pacerSoundEnabled {
            viewModel.isAudioPacerEnabled = audioConfig.pacerSoundEnabled
            lastConfiguredPacerEnabled = audioConfig.pacerSoundEnabled
        }
        viewModel.expectedConfirmationPhrase = DailyRhythmManager.emergencyPassConfirmationPhrase(
            language: language.resolvedCode()
        )
        let requestedPassKind: EmergencyPassKind? = openQuitGuardImmediately ? .quitOverride : autoOpenPassModalKind
        if let requestedPassKind {
            if !viewModel.isPassModalPresented || viewModel.passModalKind != requestedPassKind {
                openPassModal(kind: requestedPassKind)
            }
            viewModel.isPreviewPassModalMode = isDryRunPreview
        } else if viewModel.isPreviewPassModalMode {
            closePassModal(notifyManager: false)
        }
        isPresented = true
        updateDisplayFrames(displayFrames)
    }

    public func openPassModal(kind: EmergencyPassKind) {
        viewModel.passModalKind = kind
        viewModel.isPassModalPresented = true
        viewModel.elapsedPassCountdownSeconds = 0
        viewModel.typedConfirmationPhrase = ""
        viewModel.overrideReason = ""
        viewModel.passFeedbackMessage = nil
        onPassModalVisibilityChanged?(true)
        startPassCountdown()
    }

    public func closePassModal(notifyManager: Bool = true) {
        let wasPreviewModal = viewModel.isPreviewPassModalMode
        passCountdownTask?.cancel()
        passCountdownTask = nil
        viewModel.isPassModalPresented = false
        viewModel.isPreviewPassModalMode = false
        viewModel.elapsedPassCountdownSeconds = 0
        viewModel.typedConfirmationPhrase = ""
        onPassModalVisibilityChanged?(false)
        if notifyManager && wasPreviewModal {
            onPreviewPassModalDismissed?()
        }
    }

    public func reAssertOverlayWindows(displayFrames: [CGRect]) {
        guard isPresented else { return }
        updateDisplayFrames(displayFrames)
    }

    internal func triggerPrimaryWindowCancelOperationForTesting() {
        (windows.first as? KeyableCurfewOverlayWindow)?.cancelOperation(nil)
    }

    internal func triggerCompleteSnackForTesting() {
        handleCompleteSnack()
    }

    internal func triggerSubmitBrainDumpForTesting() {
        submitBrainDump()
    }

    public func updateDisplayFrames(_ frames: [CGRect]) {
        guard isPresented else { return }
        let safeFrames = frames.isEmpty ? [CGRect(x: 0, y: 0, width: 1280, height: 800)] : frames

        while windows.count > safeFrames.count {
            let extra = windows.removeLast()
            extra.orderOut(nil)
            extra.close()
        }

        for (idx, frame) in safeFrames.enumerated() {
            let isPrimary = (idx == 0)
            let window: NSWindow
            if idx < windows.count {
                window = windows[idx]
            } else {
                // Only the primary display needs key-window capability for text/IME fields.
                if isPrimary {
                    let keyable = KeyableCurfewOverlayWindow(
                        contentRect: frame,
                        styleMask: [.borderless],
                        backing: .buffered,
                        defer: false
                    )
                    keyable.onEscapePressed = { [weak self] in
                        guard let self else { return }
                        if self.viewModel.isDryRunPreview {
                            self.onCloseDryRunPreview?()
                        } else if self.viewModel.isDryRunSession {
                            self.onDismissEarly?()
                        }
                    }
                    window = keyable
                } else {
                    window = NSWindow(
                        contentRect: frame,
                        styleMask: [.borderless],
                        backing: .buffered,
                        defer: false
                    )
                }
                window.isOpaque = true
                window.hasShadow = false
                window.level = .popUpMenu
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                window.isReleasedWhenClosed = false
                let root = DailyRhythmOverlayView(
                    viewModel: viewModel,
                    isPrimaryDisplay: isPrimary,
                    forceVisualEffectFallback: forceVisualEffectFallback,
                    onToggleBreathing: { [weak self] durationSeconds in
                        self?.toggleBreathing(durationSeconds: durationSeconds)
                    },
                    onToggleAudioPacer: { [weak self] in
                        self?.toggleAudioPacer()
                    },
                    onToggleLocalTrack: { [weak self] in
                        self?.toggleLocalTrack()
                    },
                    onSubmitBrainDump: { [weak self] in
                        self?.submitBrainDump()
                    },
                    onOpenPassModal: { [weak self] in
                        guard let self else { return }
                        self.viewModel.isPreviewPassModalMode = self.viewModel.isDryRunPreview
                        self.openPassModal(kind: .temporaryPass)
                    },
                    onClosePassModal: { [weak self] in
                        self?.closePassModal()
                    },
                    onConfirmPass: { [weak self] in
                        self?.confirmPass()
                    },
                    onDismissEarly: { [weak self] in
                        guard let self else { return }
                        if self.viewModel.isDryRunPreview {
                            self.onCloseDryRunPreview?()
                        } else {
                            self.onDismissEarly?()
                        }
                    },
                    onSnooze: { [weak self] minutes in
                        guard let self else { return }
                        if self.viewModel.isDryRunPreview {
                            self.onCloseDryRunPreview?()
                        } else {
                            self.onSnooze?(minutes)
                        }
                    },
                    onCloseDryRunPreview: { [weak self] in
                        self?.onCloseDryRunPreview?()
                    },
                    onCompleteSnack: { [weak self] in
                        self?.handleCompleteSnack()
                    },
                    onShuffleSnack: { [weak self] in
                        self?.onShuffleExerciseSnack?()
                    },
                    onUserInteraction: { [weak self] in
                        self?.onUserInteraction?()
                    }
                )
                window.contentViewController = NSHostingController(rootView: root)
                windows.append(window)
            }
            window.setFrame(frame, display: true)
            if orderPanelsOnScreen {
                if isPrimary {
                    window.makeKeyAndOrderFront(nil)
                    NSApp?.activate(ignoringOtherApps: true)
                } else {
                    window.orderFrontRegardless()
                }
            }
        }
    }

    public func dismiss() {
        isPresented = false
        stopBreathing()
        audioGuide.stopAll()
        viewModel.isLocalTrackPlaying = false
        passCountdownTask?.cancel()
        passCountdownTask = nil
        earlyDismissTask?.cancel()
        earlyDismissTask = nil
        snackFlashTask?.cancel()
        snackFlashTask = nil
        brainDumpFlashTask?.cancel()
        brainDumpFlashTask = nil
        viewModel.earlyDismissElapsedSeconds = 0
        viewModel.isPassModalPresented = false
        viewModel.isPreviewPassModalMode = false
        viewModel.isCBTICardPresented = false
        viewModel.isBrainDumpExpanded = false
        onPassModalVisibilityChanged?(false)
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }

    private func startEarlyDismissCountdownIfNeeded(block: RhythmBlockRecord) {
        earlyDismissTask?.cancel()
        earlyDismissTask = nil
        guard block.category != .sleep, block.allowEarlyDismiss, block.earlyDismissWaitSeconds > 0 else {
            return
        }
        let target = block.earlyDismissWaitSeconds
        earlyDismissTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard (self?.viewModel.earlyDismissElapsedSeconds ?? target) < target else { return }
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.viewModel.earlyDismissElapsedSeconds += 1
            }
        }
    }

    private func toggleBreathing(durationSeconds: Int) {
        onUserInteraction?()
        if viewModel.isBreathingActive && viewModel.breathingTargetSeconds == durationSeconds {
            stopBreathing()
            return
        }
        stopBreathing()
        viewModel.breathingTargetSeconds = durationSeconds
        viewModel.breathingElapsedSeconds = 0
        viewModel.isBreathingActive = true
        if viewModel.isAudioPacerEnabled {
            audioGuide.startPacer(pattern: viewModel.selectedPattern, volume: viewModel.pacerVolume)
        }
        let pattern = viewModel.selectedPattern
        breathingTask = Task { @MainActor [weak self] in
            var stepIdx = 0
            var elapsed = 0.0
            while !Task.isCancelled && elapsed < Double(durationSeconds) {
                let step = pattern.steps[stepIdx % pattern.steps.count]
                if let self {
                    self.viewModel.activeBreathingPhase = step.kind
                    if self.viewModel.isAudioPacerEnabled {
                        self.audioGuide.updatePacerPhase(step.kind)
                    }
                } else {
                    return
                }
                try? await Task.sleep(for: .milliseconds(Int(step.durationSeconds * 1000)))
                guard let self, !Task.isCancelled else { return }
                elapsed += step.durationSeconds
                self.viewModel.breathingElapsedSeconds = min(durationSeconds, Int(elapsed))
                stepIdx += 1
            }
            self?.stopBreathing()
        }
    }

    private func stopBreathing() {
        breathingTask?.cancel()
        breathingTask = nil
        viewModel.isBreathingActive = false
        audioGuide.stopPacer()
    }

    private func toggleAudioPacer() {
        onUserInteraction?()
        viewModel.isAudioPacerEnabled.toggle()
        if !viewModel.isAudioPacerEnabled {
            audioGuide.stopPacer()
        } else if viewModel.isBreathingActive {
            audioGuide.startPacer(pattern: viewModel.selectedPattern, volume: viewModel.pacerVolume)
            audioGuide.updatePacerPhase(viewModel.activeBreathingPhase)
        }
    }

    private func toggleLocalTrack() {
        onUserInteraction?()
        if viewModel.isLocalTrackPlaying {
            audioGuide.stopLocalTrack()
            viewModel.isLocalTrackPlaying = false
            return
        }
        guard let url = LocalSleepAudioValidator.isPlayableLocalFile(viewModel.localAudioFilePath) else {
            return
        }
        do {
            try audioGuide.playLocalTrack(url: url, volume: viewModel.pacerVolume)
            viewModel.isLocalTrackPlaying = true
        } catch {
            viewModel.isLocalTrackPlaying = false
        }
    }

    private func handleCompleteSnack() {
        if !viewModel.isDryRunDismissible {
            onCompleteExerciseSnack?(viewModel.currentSnack)
        }
        viewModel.snackCompletedFlash = true
        snackFlashTask?.cancel()
        snackFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard let self, !Task.isCancelled else { return }
            self.viewModel.snackCompletedFlash = false
        }
    }

    private func submitBrainDump() {
        onUserInteraction?()
        let trimmed = viewModel.brainDumpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !viewModel.isDryRunDismissible {
            onSubmitBrainDump?(trimmed)
        }
        viewModel.brainDumpInput = ""
        viewModel.brainDumpSavedFeedback = true
        brainDumpFlashTask?.cancel()
        brainDumpFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.viewModel.brainDumpSavedFeedback = false
        }
    }

    private func startPassCountdown() {
        passCountdownTask?.cancel()
        passCountdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard (self?.viewModel.elapsedPassCountdownSeconds ?? DailyRhythmManager.requiredEmergencyCountdownSeconds) < DailyRhythmManager.requiredEmergencyCountdownSeconds else { return }
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.viewModel.elapsedPassCountdownSeconds += 1
            }
        }
    }

    private func confirmPass() {
        if viewModel.isDryRunPreview {
            onCloseDryRunPreview?()
            return
        }
        if viewModel.isDryRunSession {
            onDismissEarly?()
            return
        }
        guard let outcome = onConfirmEmergencyPass?(
            viewModel.elapsedPassCountdownSeconds,
            viewModel.typedConfirmationPhrase,
            viewModel.expectedConfirmationPhrase,
            viewModel.overrideReason,
            viewModel.passModalKind
        ) else { return }

        switch outcome {
        case .granted:
            closePassModal()
            if viewModel.passModalKind == .quitOverride {
                NSApp?.terminate(nil)
            }
        case let .countdownIncomplete(remaining):
            viewModel.passFeedbackMessage = String(format: L10n.string("daily_rhythm.pass.wait_fmt", language: viewModel.language), remaining)
        case .phraseMismatch:
            viewModel.passFeedbackMessage = L10n.string("daily_rhythm.pass.phrase_mismatch", language: viewModel.language)
        case .quotaExhausted:
            viewModel.passFeedbackMessage = L10n.string("daily_rhythm.pass.quota_exhausted", language: viewModel.language)
        case .noActiveBlock:
            closePassModal()
        }
    }
}

// MARK: - Editorial 3-Zone Sanctuary View (V2.1)

private struct DailyRhythmOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: DailyRhythmOverlayViewModel
    let isPrimaryDisplay: Bool
    let forceVisualEffectFallback: Bool
    let onToggleBreathing: (Int) -> Void
    let onToggleAudioPacer: () -> Void
    let onToggleLocalTrack: () -> Void
    let onSubmitBrainDump: () -> Void
    let onOpenPassModal: () -> Void
    let onClosePassModal: () -> Void
    let onConfirmPass: () -> Void
    let onDismissEarly: () -> Void
    let onSnooze: (Int) -> Void
    let onCloseDryRunPreview: () -> Void
    let onCompleteSnack: () -> Void
    let onShuffleSnack: () -> Void
    let onUserInteraction: () -> Void

    private var language: AppLanguage { viewModel.language }

    private var atmosphereTone: ObsidianTheme.CurtainAtmosphereTone {
        switch viewModel.block.category {
        case .sleep: return .sleep
        case .exercise: return .exercise
        case .meal, .custom: return .warmBreak
        }
    }

    private var accentColor: Color {
        switch viewModel.block.category {
        case .sleep: return ObsidianTheme.sleepCalmAccent(for: colorScheme)
        case .exercise: return ObsidianTheme.primaryAccent(for: colorScheme)
        case .meal, .custom: return ObsidianTheme.sleepCalmAccent(for: colorScheme)
        }
    }

    private var onAccentColor: Color {
        switch viewModel.block.category {
        case .sleep, .meal, .custom: return ObsidianTheme.onSleepCalmAccent(for: colorScheme)
        case .exercise: return ObsidianTheme.onPrimary(for: colorScheme)
        }
    }

    private var accentTextColor: Color {
        switch viewModel.block.category {
        case .sleep, .meal, .custom:
            return colorScheme == .dark
                ? ObsidianTheme.sleepCalmAccent(for: .dark)
                : ObsidianTheme.cbtiAmberAccent(for: .light)
        case .exercise:
            return ObsidianTheme.accentText(for: colorScheme)
        }
    }

    private var symbolName: String {
        if let custom = viewModel.block.customSymbolName, !custom.isEmpty {
            return custom
        }
        switch viewModel.block.category {
        case .sleep: return "moon.stars.fill"
        case .exercise: return "figure.run"
        case .meal: return "fork.knife"
        case .custom: return "sparkles"
        }
    }

    private var modeBadgeText: String {
        if viewModel.isDryRunPreview {
            return L10n.string("daily_rhythm.dry_run.preview_badge", language: language)
        }
        if viewModel.isDryRunSession {
            return L10n.string("daily_rhythm.dry_run.active_badge", language: language)
        }
        if viewModel.block.category == .sleep {
            return L10n.string("daily_rhythm.overlay.badge_sleep", language: language)
        }
        if viewModel.block.category == .exercise && !viewModel.block.disconnectRemoteEntrypoints {
            return L10n.string("daily_rhythm.overlay.badge_exercise_remote", language: language)
        }
        return L10n.string("daily_rhythm.overlay.badge_break", language: language)
    }

    var body: some View {
        ZStack {
            atmosphericBackdrop

            if isPrimaryDisplay {
                GeometryReader { geo in
                    if geo.size.height >= 620 {
                        VStack(spacing: 0) {
                            topBar
                            Spacer(minLength: 24)
                            heroContent
                                .padding(.horizontal, 40)
                            Spacer(minLength: 24)
                            bottomDock
                                .padding(.bottom, 34)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        ScrollView {
                            VStack(spacing: 24) {
                                topBar
                                heroContent
                                bottomDock
                                    .padding(.bottom, 24)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 28)
                        }
                    }
                }
            } else {
                secondaryDisplayContent
            }

            if viewModel.isCBTICardPresented {
                cbtiRescueModal
            }
            if viewModel.isPassModalPresented {
                emergencyPassModal
            }
        }
        .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
    }

    // MARK: - Backdrop

    private var atmosphericBackdrop: some View {
        ZStack {
            ObsidianTheme.curtainDeepBase(for: colorScheme)
                .ignoresSafeArea()
            LinearGradient(
                colors: [
                    ObsidianTheme.curtainAtmosphereTop(for: colorScheme, tone: atmosphereTone),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: .center
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [
                    ObsidianTheme.curtainHorizonGlow(for: colorScheme, tone: atmosphereTone),
                    Color.clear
                ],
                center: .center,
                startRadius: 24,
                endRadius: 560
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Zone 1: Whisper-Quiet Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 7, height: 7)
                Text("\(modeBadgeText) · \(viewModel.block.name)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                    )
            )

            Spacer()

            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                Text(ctx.date, style: .time)
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
            }

            if viewModel.isDryRunDismissible {
                let exitTitle = L10n.string(
                    viewModel.isDryRunPreview
                        ? "daily_rhythm.dry_run.close_preview"
                        : "daily_rhythm.dry_run.exit_curtain",
                    language: language
                )
                Button {
                    if viewModel.isDryRunPreview {
                        onCloseDryRunPreview()
                    } else {
                        onDismissEarly()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                        Text(exitTitle)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(
                        Capsule(style: .continuous)
                            .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                            )
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(exitTitle)
            }
        }
        .padding(.horizontal, 44)
        .padding(.top, 28)
    }

    // MARK: - Zone 2: Hero Centerpiece

    @ViewBuilder
    private var heroContent: some View {
        if viewModel.block.category == .sleep {
            sleepHeroSection
        } else {
            breakHeroSection
        }
    }

    private var sleepHeroSection: some View {
        let phaseScale: CGFloat = {
            guard viewModel.isBreathingActive, !reduceMotion else { return 1.0 }
            switch viewModel.activeBreathingPhase {
            case .inhale: return 1.12
            case .topUpInhale: return 1.22
            case .exhale: return 0.88
            }
        }()

        return VStack(spacing: 24) {
            ZStack {
                Circle()
                    .stroke(ObsidianTheme.curtainHairlineTrack(for: colorScheme), lineWidth: 1)
                    .frame(width: 280, height: 280)
                    .scaleEffect(phaseScale)
                Circle()
                    .stroke(accentColor.opacity(viewModel.isBreathingActive ? 0.42 : 0.20), lineWidth: 1.5)
                    .frame(width: 228, height: 228)
                    .scaleEffect(phaseScale)
                Circle()
                    .fill(accentColor.opacity(viewModel.isBreathingActive ? 0.14 : 0.05))
                    .frame(width: 212, height: 212)
                    .scaleEffect(phaseScale)

                VStack(spacing: 12) {
                    Image(systemName: symbolName)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(accentColor)

                    if let endsAt = viewModel.endsAt {
                        Text(endsAt, style: .timer)
                            .font(.system(size: 84, weight: .ultraLight, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                    } else {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            Text(ctx.date, style: .time)
                                .font(.system(size: 84, weight: .ultraLight, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                        }
                    }

                    Text(L10n.string("daily_rhythm.overlay.sleep_subtitle", language: language))
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.4), value: viewModel.activeBreathingPhase)
            .accessibilityLabel(L10n.string("daily_rhythm.breathing.title", language: language))

            if viewModel.isBreathingActive {
                VStack(spacing: 14) {
                    Text(phaseLabel)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(accentTextColor)
                    breathingPatternPills
                }
            } else {
                liveProgressBar
            }

            if viewModel.isBrainDumpExpanded {
                brainDumpFloatingCapsule
            }
        }
    }

    private var breakHeroSection: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                        .overlay(
                            Circle()
                                .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                        )
                        .frame(width: 54, height: 54)
                    Image(systemName: symbolName)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(accentColor)
                }

                Text(viewModel.block.name)
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))

                Text(L10n.string("daily_rhythm.overlay.break_subtitle", language: language))
                    .font(.system(size: 14))
                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            if let endsAt = viewModel.endsAt {
                Text(endsAt, style: .timer)
                    .font(.system(size: 80, weight: .ultraLight, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }

            liveProgressBar

            exerciseSnackSpotlight
        }
    }

    private var liveProgressBar: some View {
        let blockSpanSeconds = Double(max(60, DailyRhythmScheduler.spanDurationMinutes(
            start: viewModel.block.effectiveStartMinutes,
            end: viewModel.block.effectiveEndMinutes
        ) * 60))

        return TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let fraction: Double = {
                guard let endsAt = viewModel.endsAt else { return 0.08 }
                let totalSpanSeconds: Double = {
                    if viewModel.isDryRunPreview, let startedAt = viewModel.startedAt {
                        return max(60.0, endsAt.timeIntervalSince(startedAt))
                    }
                    return blockSpanSeconds
                }()
                let remaining = endsAt.timeIntervalSince(ctx.date)
                let elapsed = max(0, totalSpanSeconds - remaining)
                return min(1.0, max(0.03, elapsed / totalSpanSeconds))
            }()

            VStack(spacing: 8) {
                GeometryReader { barGeo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(ObsidianTheme.curtainHairlineTrack(for: colorScheme))
                        Capsule(style: .continuous)
                            .fill(accentColor.opacity(0.85))
                            .frame(width: max(8, barGeo.size.width * fraction))
                    }
                }
                .frame(width: 240, height: 3)

                if let endsAt = viewModel.endsAt {
                    Text(String(
                        format: L10n.string("daily_rhythm.overlay.ends_at_fmt", language: language),
                        Self.formattedTime(endsAt)
                    ))
                    .font(.system(size: 12, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                }
            }
        }
    }

    private var breathingPatternPills: some View {
        HStack(spacing: 8) {
            patternPill(
                title: L10n.string("daily_rhythm.breathing.physiological_sigh", language: language),
                pattern: .physiologicalSigh
            )
            patternPill(
                title: L10n.string("daily_rhythm.breathing.resonant46", language: language),
                pattern: .resonant46
            )
        }
    }

    private func patternPill(title: String, pattern: BreathingPattern) -> some View {
        let selected = (viewModel.selectedPattern == pattern)
        return Button {
            onUserInteraction()
            viewModel.selectedPattern = pattern
        } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(
                    selected
                        ? onAccentColor
                        : ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme)
                )
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? accentColor : ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    selected ? Color.clear : ObsidianTheme.curtainGlassDockBorder(for: colorScheme),
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var brainDumpFloatingCapsule: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("daily_rhythm.brain_dump.title", language: language))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))

            HStack(spacing: 10) {
                IMEMarkedTextSafeField(
                    text: $viewModel.brainDumpInput,
                    placeholder: L10n.string("daily_rhythm.brain_dump.placeholder", language: language),
                    isDarkAppearance: colorScheme == .dark,
                    isBorderless: true,
                    fontSize: 14,
                    customTextColor: ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: colorScheme == .dark),
                    focusRequestToken: viewModel.brainDumpFocusToken,
                    onSubmit: onSubmitBrainDump
                )
                .frame(height: 24)
                .padding(.leading, 4)
                .onChange(of: viewModel.brainDumpInput) { _, newValue in
                    if !newValue.isEmpty {
                        onUserInteraction()
                    }
                }

                Button {
                    onSubmitBrainDump()
                } label: {
                    Text(L10n.string("daily_rhythm.brain_dump.save", language: language))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(onAccentColor)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(
                            Capsule(style: .continuous)
                                .fill(accentColor)
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if viewModel.brainDumpSavedFeedback {
                Text(L10n.string("daily_rhythm.brain_dump.saved", language: language))
                    .font(.caption)
                    .foregroundStyle(accentTextColor)
            }
        }
        .padding(14)
        .frame(maxWidth: 480)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ObsidianTheme.curtainInputCapsuleFill(for: colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                )
        )
    }

    private var exerciseSnackSpotlight: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        L10n.string("daily_rhythm.snack.title", language: language),
                        systemImage: "figure.strengthtraining.functional"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentTextColor)

                    if let snack = viewModel.currentSnack {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(localizedSnackName(snack))
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                                .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                            Text(snack.unit == "sec" ? "\(snack.repCount) s" : "\(snack.repCount) ×")
                                .font(.system(size: 15, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                        }
                    }

                    Text(String(
                        format: L10n.string("daily_rhythm.snack.today_sets_fmt", language: language),
                        viewModel.todayExerciseSets
                    ))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(ObsidianTheme.curtainInputCapsuleFill(for: colorScheme))
                    )
                }

                Spacer(minLength: 12)

                HStack(spacing: 10) {
                    Button {
                        onCompleteSnack()
                    } label: {
                        Label(
                            viewModel.snackCompletedFlash
                                ? L10n.string("daily_rhythm.snack.logged", language: language)
                                : L10n.string("daily_rhythm.snack.complete_set", language: language),
                            systemImage: viewModel.snackCompletedFlash ? "checkmark.circle.fill" : "plus.circle.fill"
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(onAccentColor)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(
                            Capsule(style: .continuous)
                                .fill(accentColor)
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        onShuffleSnack()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                            .frame(width: 44, height: 44)
                            .background(
                                Circle()
                                    .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                                    .overlay(
                                        Circle()
                                            .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                                    )
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("daily_rhythm.snack.shuffle", language: language))
                }
            }

            if !viewModel.todayExerciseSummary.isEmpty {
                Text(viewModel.todayExerciseSummary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                    .lineLimit(1)
            }
        }
        .padding(20)
        .frame(maxWidth: 540)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                )
        )
    }

    // MARK: - Zone 3: Floating Translucent Bottom Dock

    private var bottomDock: some View {
        ViewThatFits(in: .horizontal) {
            bottomDockRow
            ScrollView(.horizontal, showsIndicators: false) {
                bottomDockRow
            }
            .padding(.horizontal, 20)
        }
    }

    private var bottomDockRow: some View {
        HStack(spacing: 8) {
            if viewModel.block.category == .sleep {
                dockAccentButton(
                    title: viewModel.isBreathingActive
                        ? L10n.string("daily_rhythm.breathing.stop", language: language)
                        : L10n.string("daily_rhythm.breathing.start_60s", language: language)
                ) {
                    onToggleBreathing(60)
                }

                dockGhostButton(
                    icon: viewModel.isAudioPacerEnabled ? "waveform" : "speaker.slash",
                    title: viewModel.isAudioPacerEnabled
                        ? L10n.string("daily_rhythm.audio.pacer_on", language: language)
                        : L10n.string("daily_rhythm.audio.pacer_muted", language: language),
                    highlighted: false,
                    action: onToggleAudioPacer
                )

                if viewModel.localAudioFilePath != nil {
                    dockGhostButton(
                        icon: viewModel.isLocalTrackPlaying ? "stop.fill" : "play.fill",
                        title: viewModel.isLocalTrackPlaying
                            ? L10n.string("daily_rhythm.audio.nsdr_stop", language: language)
                            : L10n.string("daily_rhythm.audio.nsdr_play", language: language),
                        highlighted: viewModel.isLocalTrackPlaying,
                        action: onToggleLocalTrack
                    )
                }

                dockGhostButton(
                    icon: "pencil.line",
                    title: L10n.string("daily_rhythm.brain_dump.dock_button", language: language),
                    highlighted: viewModel.isBrainDumpExpanded
                ) {
                    onUserInteraction()
                    viewModel.isBrainDumpExpanded.toggle()
                    if viewModel.isBrainDumpExpanded {
                        viewModel.brainDumpFocusToken &+= 1
                    }
                }

                Rectangle()
                    .fill(ObsidianTheme.curtainGlassDockBorder(for: colorScheme))
                    .frame(width: 1, height: 20)
                    .padding(.horizontal, 4)

                Button {
                    onUserInteraction()
                    viewModel.isCBTICardPresented = true
                } label: {
                    Label(
                        L10n.string("daily_rhythm.cbti.button", language: language),
                        systemImage: "bed.double.fill"
                    )
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ObsidianTheme.cbtiAmberAccent(for: colorScheme))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(
                        Capsule(style: .continuous)
                            .strokeBorder(ObsidianTheme.cbtiAmberAccent(for: colorScheme).opacity(0.38), lineWidth: 1)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    onOpenPassModal()
                } label: {
                    Text(L10n.string("daily_rhythm.pass.open_button", language: language))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                let isStrictFormal = !viewModel.isDryRunDismissible && viewModel.block.enforcementLevel == .strictCurfew
                if viewModel.block.allowSnooze && !isStrictFormal {
                    dockGhostButton(
                        icon: "clock.arrow.circlepath",
                        title: String(
                            format: L10n.string("daily_rhythm.action.snooze_fmt", language: language),
                            viewModel.block.snoozeDurationMinutes
                        ),
                        highlighted: false
                    ) {
                        onSnooze(viewModel.block.snoozeDurationMinutes)
                    }
                }

                if viewModel.block.allowEarlyDismiss && !isStrictFormal {
                    let wait = viewModel.remainingEarlyDismissWaitSeconds
                    Button {
                        onDismissEarly()
                    } label: {
                        Text(wait > 0
                            ? String(format: L10n.string("daily_rhythm.action.end_early_wait_fmt", language: language), wait)
                            : L10n.string("daily_rhythm.action.end_early", language: language))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(
                                wait == 0
                                    ? ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme)
                                    : ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme)
                            )
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(ObsidianTheme.curtainInputCapsuleFill(for: colorScheme))
                            )
                            .contentShape(Capsule(style: .continuous))
                    }
                    .disabled(wait > 0)
                    .buttonStyle(.plain)
                } else {
                    Button {
                        onOpenPassModal()
                    } label: {
                        Text(L10n.string("daily_rhythm.pass.open_button", language: language))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                )
        )
    }

    private func dockAccentButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(onAccentColor)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(accentColor)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func dockGhostButton(
        icon: String,
        title: String,
        highlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            highlighted ? accentColor.opacity(0.65) : ObsidianTheme.curtainGlassDockBorder(for: colorScheme),
                            lineWidth: 1
                        )
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Secondary Displays

    private var secondaryDisplayContent: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 7, height: 7)
                Text(modeBadgeText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(ObsidianTheme.curtainGlassDockFill(for: colorScheme))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                    )
            )

            if let endsAt = viewModel.endsAt {
                Text(endsAt, style: .timer)
                    .font(.system(size: 64, weight: .ultraLight, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
            }
            Text(viewModel.block.name)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
        }
    }

    // MARK: - CBT-I Modal

    private var cbtiRescueModal: some View {
        ZStack {
            ObsidianTheme.curtainDeepBase(for: colorScheme).opacity(0.86).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.string("daily_rhythm.cbti.title", language: language))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.cbtiAmberAccent(for: colorScheme))
                Text(L10n.string("daily_rhythm.cbti.step1", language: language))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                Text(L10n.string("daily_rhythm.cbti.step2", language: language))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                Text(L10n.string("daily_rhythm.cbti.step3", language: language))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Button {
                            viewModel.selectedPattern = .physiologicalSigh
                            viewModel.isCBTICardPresented = false
                            onToggleBreathing(120)
                        } label: {
                            Text(L10n.string("daily_rhythm.cbti.start_2m_sigh", language: language))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(ObsidianTheme.onCBTIAmberAccent(for: colorScheme))
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(ObsidianTheme.cbtiAmberAccent(for: colorScheme))
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.isCBTICardPresented = false
                        } label: {
                            Text(L10n.string("common.close", language: language))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule(style: .continuous)
                                        .strokeBorder(ObsidianTheme.cbtiAmberAccent(for: colorScheme).opacity(0.45), lineWidth: 1)
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 12) {
                        if viewModel.localAudioFilePath != nil {
                            Button {
                                onToggleLocalTrack()
                            } label: {
                                Text(viewModel.isLocalTrackPlaying
                                    ? L10n.string("daily_rhythm.audio.nsdr_stop", language: language)
                                    : L10n.string("daily_rhythm.audio.nsdr_play", language: language))
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(ObsidianTheme.cbtiAmberAccent(for: colorScheme))
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(
                                        Capsule(style: .continuous)
                                            .strokeBorder(ObsidianTheme.cbtiAmberAccent(for: colorScheme).opacity(0.4), lineWidth: 1)
                                    )
                                    .contentShape(Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            onUserInteraction()
                            viewModel.isCBTICardPresented = false
                            viewModel.isBrainDumpExpanded = true
                            viewModel.brainDumpFocusToken &+= 1
                        } label: {
                            Text(L10n.string("daily_rhythm.cbti.jump_brain_dump", language: language))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(ObsidianTheme.cbtiAmberAccent(for: colorScheme))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule(style: .continuous)
                                        .strokeBorder(ObsidianTheme.cbtiAmberAccent(for: colorScheme).opacity(0.4), lineWidth: 1)
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 460)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(ObsidianTheme.cbtiSurfaceBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(ObsidianTheme.cbtiAmberAccent(for: colorScheme).opacity(0.45), lineWidth: 1)
                    )
            )
        }
    }

    // MARK: - Emergency Pass / Quit Guard Modal

    private var emergencyPassModal: some View {
        let remainingWait = max(0, DailyRhythmManager.requiredEmergencyCountdownSeconds - viewModel.elapsedPassCountdownSeconds)
        return ZStack {
            ObsidianTheme.curtainDeepBase(for: colorScheme).opacity(0.86).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L10n.string(
                        viewModel.passModalKind == .quitOverride
                            ? "daily_rhythm.quit_guard.title"
                            : "daily_rhythm.pass.modal_title",
                        language: language
                    ))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                    Spacer()
                    if viewModel.isDryRunDismissible {
                        Text(L10n.string(
                            viewModel.isDryRunPreview
                                ? "daily_rhythm.dry_run.preview_badge"
                                : "daily_rhythm.dry_run.active_badge",
                            language: language
                        ))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accentTextColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(ObsidianTheme.curtainInputCapsuleFill(for: colorScheme))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(accentColor.opacity(0.45), lineWidth: 1)
                                    )
                            )
                    }
                }

                if viewModel.passModalKind == .temporaryPass && viewModel.remainingPasses <= 0 && !viewModel.isDryRunDismissible {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("daily_rhythm.pass.quota_exhausted", language: language))
                            .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                        if let endsAt = viewModel.endsAt {
                            HStack(spacing: 6) {
                                Text(L10n.string("daily_rhythm.pass.remaining_until_end", language: language))
                                    .font(.callout)
                                    .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))
                                Text(endsAt, style: .timer)
                                    .font(.callout.monospacedDigit().weight(.medium))
                                    .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                            }
                        }
                    }
                } else {
                    Text(String(format: L10n.string("daily_rhythm.pass.countdown_fmt", language: language), remainingWait))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme))

                    Text(String(format: L10n.string("daily_rhythm.pass.type_phrase_fmt", language: language), viewModel.expectedConfirmationPhrase))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))

                    recessedInputCapsule {
                        IMEMarkedTextSafeField(
                            text: $viewModel.typedConfirmationPhrase,
                            placeholder: viewModel.expectedConfirmationPhrase,
                            isDarkAppearance: colorScheme == .dark,
                            isBorderless: true,
                            fontSize: 13,
                            customTextColor: ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: colorScheme == .dark),
                            onSubmit: {
                                if viewModel.canConfirmEmergencyPass { onConfirmPass() }
                            }
                        )
                        .frame(height: 22)
                    }

                    recessedInputCapsule {
                        IMEMarkedTextSafeField(
                            text: $viewModel.overrideReason,
                            placeholder: L10n.string("daily_rhythm.pass.reason_placeholder", language: language),
                            isDarkAppearance: colorScheme == .dark,
                            isBorderless: true,
                            fontSize: 13,
                            customTextColor: ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: colorScheme == .dark)
                        )
                        .frame(height: 22)
                    }
                }

                if let msg = viewModel.passFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                }

                HStack(spacing: 12) {
                    if viewModel.isDryRunDismissible {
                        Button {
                            if viewModel.isDryRunPreview {
                                onCloseDryRunPreview()
                            } else {
                                onDismissEarly()
                            }
                        } label: {
                            Text(L10n.string(
                                viewModel.isDryRunPreview
                                    ? "daily_rhythm.dry_run.close_preview"
                                    : "daily_rhythm.dry_run.exit_curtain",
                                language: language
                            ))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(ObsidianTheme.onSleepCalmAccent(for: colorScheme))
                                .padding(.horizontal, 18)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(ObsidianTheme.sleepCalmAccent(for: colorScheme))
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            onConfirmPass()
                        } label: {
                            Text(L10n.string("daily_rhythm.pass.confirm", language: language))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(
                                    viewModel.canConfirmEmergencyPass
                                        ? ObsidianTheme.onSleepCalmAccent(for: colorScheme)
                                        : ObsidianTheme.sleepCurtainSecondaryText(for: colorScheme)
                                )
                                .padding(.horizontal, 18)
                                .frame(minHeight: 44)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            viewModel.canConfirmEmergencyPass
                                                ? ObsidianTheme.sleepCalmAccent(for: colorScheme)
                                                : ObsidianTheme.curtainInputCapsuleFill(for: colorScheme)
                                        )
                                )
                                .contentShape(Capsule(style: .continuous))
                        }
                        .disabled(!viewModel.canConfirmEmergencyPass)
                        .buttonStyle(.plain)
                    }

                    Button {
                        onClosePassModal()
                    } label: {
                        Text(L10n.string("daily_rhythm.pass.return_to_rest", language: language))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(ObsidianTheme.sleepCurtainPrimaryText(for: colorScheme))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(
                                Capsule(style: .continuous)
                                    .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                            )
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
            .frame(maxWidth: 480)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(ObsidianTheme.sleepCurtainCardBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                    )
            )
        }
    }

    private func recessedInputCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ObsidianTheme.curtainInputCapsuleFill(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ObsidianTheme.curtainGlassDockBorder(for: colorScheme), lineWidth: 1)
                    )
            )
    }

    private var phaseLabel: String {
        guard viewModel.isBreathingActive else {
            return L10n.string("daily_rhythm.breathing.ready", language: language)
        }
        switch viewModel.activeBreathingPhase {
        case .inhale: return L10n.string("daily_rhythm.breathing.inhale", language: language)
        case .topUpInhale: return L10n.string("daily_rhythm.breathing.top_up", language: language)
        case .exhale: return L10n.string("daily_rhythm.breathing.exhale", language: language)
        }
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

    private static let endTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func formattedTime(_ date: Date) -> String {
        endTimeFormatter.string(from: date)
    }
}

private extension AppLanguage {
    func resolvedCode() -> String {
        switch self {
        case .simplifiedChinese: return "zh-Hans"
        case .english: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("zh") ? "zh-Hans" : "en"
        }
    }
}
