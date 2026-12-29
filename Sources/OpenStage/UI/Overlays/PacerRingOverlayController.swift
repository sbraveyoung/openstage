import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import os
import SwiftUI

public struct CursorWindowLayout: Sendable, Equatable {
    public let windowFrame: CGRect
    public let pillOnLeft: Bool

    public init(windowFrame: CGRect, pillOnLeft: Bool) {
        self.windowFrame = windowFrame
        self.pillOnLeft = pillOnLeft
    }
}

@MainActor
@Observable
public final class PacerRingViewModel {
    public var payload: SurfacePacerPayload?
    public var language: AppLanguage = .simplifiedChinese
    public var currentCycle: Int = 1
    public var currentPhaseIndex: Int = 0
    public var remainingInPhaseSeconds: Int = 0
    public var currentPhaseTotalSeconds: Int = 1
    public var pillOnLeft: Bool = false
    public var isPaused: Bool = false
    public var isCompleted: Bool = false

    public var currentPhase: PacerPhaseStepRecord? {
        guard let phases = payload?.phases, phases.indices.contains(currentPhaseIndex) else { return nil }
        return phases[currentPhaseIndex]
    }

    public init() {}
}

/// Non-activating floating multi-phase cadence ring supporting both screen-center interactive
/// cards and click-through cursor-following discreet halo animations.
@MainActor
public final class PacerRingOverlayController {
    public static let cursorCanvasSize = CGSize(width: 228, height: 104)
    public static let cursorRingRegionWidth: CGFloat = 104
    public static let cursorRingCenterOffset: CGFloat = 52
    private static let cursorCoalesceIntervalSeconds: TimeInterval = 0.008

    private struct EventMonitorTokenBox: @unchecked Sendable {
        let token: Any
    }

    private struct TeardownBox: @unchecked Sendable {
        var panel: KeyableLiquidGlassPanel?
        var cursorWindow: NSWindow?
        var tickTask: Task<Void, Never>?
        var cursorCoalesceTask: Task<Void, Never>?
        var autoCompleteTask: Task<Void, Never>?
        var cursorEventMonitors: [EventMonitorTokenBox] = []
    }

    public let viewModel = PacerRingViewModel()
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private let pointerLocationProvider: @MainActor () -> NSPoint
    private let screenFrameProvider: @MainActor (NSPoint) -> CGRect
    private let cursorAutoCompleteDelay: Duration
    private var lastCursorUpdateUptime: TimeInterval = 0

    internal var isUsingPollingCursorLoop: Bool { false }
    internal var activeCursorEventMonitorCount: Int { cursorEventMonitors.count }

    private var panel: KeyableLiquidGlassPanel? {
        didSet {
            let value = panel
            teardown.withLock { $0.panel = value }
        }
    }
    private var cursorWindow: NSWindow? {
        didSet {
            let value = cursorWindow
            teardown.withLock { $0.cursorWindow = value }
        }
    }
    private var tickTask: Task<Void, Never>? {
        didSet {
            let value = tickTask
            teardown.withLock { $0.tickTask = value }
        }
    }
    private var cursorCoalesceTask: Task<Void, Never>? {
        didSet {
            let value = cursorCoalesceTask
            teardown.withLock { $0.cursorCoalesceTask = value }
        }
    }
    private var autoCompleteTask: Task<Void, Never>? {
        didSet {
            let value = autoCompleteTask
            teardown.withLock { $0.autoCompleteTask = value }
        }
    }
    private var cursorEventMonitors: [EventMonitorTokenBox] = [] {
        didSet {
            let value = cursorEventMonitors
            teardown.withLock { $0.cursorEventMonitors = value }
        }
    }
    private let teardown = OSAllocatedUnfairLock<TeardownBox>(initialState: TeardownBox())
    private var audioGuide: (any SleepAudioGuiding)?
    private var audioStarted: Bool = false

    deinit {
        let taken = teardown.withLock { state -> TeardownBox in
            let prev = state
            state = TeardownBox()
            return prev
        }
        taken.tickTask?.cancel()
        taken.cursorCoalesceTask?.cancel()
        taken.autoCompleteTask?.cancel()
        if !taken.cursorEventMonitors.isEmpty || taken.panel != nil || taken.cursorWindow != nil {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    for boxed in taken.cursorEventMonitors { NSEvent.removeMonitor(boxed.token) }
                    taken.panel?.orderOut(nil)
                    taken.panel?.close()
                    taken.cursorWindow?.orderOut(nil)
                    taken.cursorWindow?.close()
                }
            } else {
                Task { @MainActor in
                    for boxed in taken.cursorEventMonitors { NSEvent.removeMonitor(boxed.token) }
                    taken.panel?.orderOut(nil)
                    taken.panel?.close()
                    taken.cursorWindow?.orderOut(nil)
                    taken.cursorWindow?.close()
                }
            }
        }
    }

    public var onComplete: (() -> Void)?
    public var onSnooze: ((Int) -> Void)?
    public var onDismiss: (() -> Void)?

    public var isVisible: Bool {
        (panel != nil || cursorWindow != nil) && viewModel.payload != nil
    }

    public var activePlacement: RitualPacerPlacement? {
        guard viewModel.payload != nil else { return nil }
        if cursorWindow != nil { return .followCursor }
        if panel != nil { return .screenCenter }
        return nil
    }

    public var isClickThrough: Bool {
        if let cursorWindow { return cursorWindow.ignoresMouseEvents }
        if let panel { return panel.ignoresMouseEvents }
        return false
    }

    public var currentWindowFrame: CGRect? {
        cursorWindow?.frame ?? panel?.frame
    }

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        pointerLocationProvider: (@MainActor () -> NSPoint)? = nil,
        screenFrameProvider: (@MainActor (NSPoint) -> CGRect)? = nil,
        cursorAutoCompleteDelay: Duration = .milliseconds(1200)
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.pointerLocationProvider = pointerLocationProvider ?? { NSEvent.mouseLocation }
        self.screenFrameProvider = screenFrameProvider ?? { point in
            if let screen = NSScreen.screens.first(where: {
                let f = $0.frame
                return point.x >= f.minX && point.x <= f.maxX && point.y >= f.minY && point.y <= f.maxY
            }) ?? NSScreen.main ?? NSScreen.screens.first {
                return screen.visibleFrame
            }
            return CGRect(x: 0, y: 0, width: 1280, height: 800)
        }
        self.cursorAutoCompleteDelay = cursorAutoCompleteDelay
    }

    public static func computeCursorWindowLayout(pointer: NSPoint, screenFrame: CGRect) -> CursorWindowLayout {
        let size = cursorCanvasSize
        let ringOffset = cursorRingCenterOffset
        let rightSpan = size.width - ringOffset
        let rightOverflow = (pointer.x + rightSpan) - (screenFrame.maxX - 8)
        let leftOverflow = (screenFrame.minX + 8) - (pointer.x - rightSpan)
        let pillOnLeft = rightOverflow > 0 && leftOverflow < rightOverflow

        let rawOriginX = pillOnLeft
            ? pointer.x - rightSpan
            : pointer.x - ringOffset
        let rawOriginY = pointer.y - size.height / 2

        let minX = screenFrame.minX + 4
        let maxX = max(minX, screenFrame.maxX - size.width - 4)
        let minY = screenFrame.minY + 4
        let maxY = max(minY, screenFrame.maxY - size.height - 4)

        let clampedX = min(max(rawOriginX, minX), maxX)
        let clampedY = min(max(rawOriginY, minY), maxY)
        return CursorWindowLayout(
            windowFrame: CGRect(x: clampedX, y: clampedY, width: size.width, height: size.height),
            pillOnLeft: pillOnLeft
        )
    }

    public func present(
        payload: SurfacePacerPayload?,
        language: AppLanguage,
        audioGuide: (any SleepAudioGuiding)?
    ) {
        guard let payload, !payload.phases.isEmpty else {
            dismiss()
            return
        }

        let isSamePayload = (viewModel.payload?.id == payload.id)
        let previousPlacement = activePlacement
        viewModel.language = language
        self.audioGuide = audioGuide

        if previousPlacement != nil && previousPlacement != payload.placement {
            autoCompleteTask?.cancel()
            autoCompleteTask = nil
            closeCenterPanel()
            closeCursorWindow()
        }

        if !isSamePayload {
            stopTickLoopAndAudio()
            autoCompleteTask?.cancel()
            autoCompleteTask = nil
            viewModel.payload = payload
            viewModel.currentCycle = 1
            viewModel.currentPhaseIndex = 0
            viewModel.remainingInPhaseSeconds = payload.phases[0].durationSeconds
            viewModel.currentPhaseTotalSeconds = max(1, payload.phases[0].durationSeconds)
            viewModel.isPaused = false
            viewModel.isCompleted = false
            ensureSurface(for: payload.placement)
            if orderPanelsOnScreen {
                startAudioIfNeeded(payload: payload)
                startTickLoop()
            }
        } else {
            ensureSurface(for: payload.placement)
        }

        if payload.placement == .followCursor {
            lastCursorUpdateUptime = ProcessInfo.processInfo.systemUptime
            updateCursorPositionNow()
            if orderPanelsOnScreen {
                cursorWindow?.orderFrontRegardless()
                installCursorEventMonitorsIfNeeded()
            }
        } else if let panel {
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let vf = screen.visibleFrame
                let size = NSSize(width: 316, height: 368)
                let origin = NSPoint(
                    x: vf.midX - size.width / 2,
                    y: vf.midY - size.height / 2 + 24
                )
                panel.setFrame(NSRect(origin: origin, size: size), display: true)
            }
            if orderPanelsOnScreen {
                panel.orderFrontRegardless()
            }
        }
    }

    public func updateCursorPositionNow() {
        guard let cursorWindow else { return }
        let pointer = pointerLocationProvider()
        let screenFrame = screenFrameProvider(pointer)
        let layout = Self.computeCursorWindowLayout(pointer: pointer, screenFrame: screenFrame)
        let currentOrigin = cursorWindow.frame.origin
        let moved = abs(currentOrigin.x - layout.windowFrame.origin.x) >= 0.5
            || abs(currentOrigin.y - layout.windowFrame.origin.y) >= 0.5
        if viewModel.pillOnLeft != layout.pillOnLeft {
            viewModel.pillOnLeft = layout.pillOnLeft
        }
        if moved {
            cursorWindow.setFrameOrigin(layout.windowFrame.origin)
        }
    }

    internal func handlePointerEventMoved(forceImmediate: Bool = false) {
        guard cursorWindow != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if forceImmediate {
            cursorCoalesceTask?.cancel()
            cursorCoalesceTask = nil
            lastCursorUpdateUptime = now
            updateCursorPositionNow()
            return
        }
        if now - lastCursorUpdateUptime >= Self.cursorCoalesceIntervalSeconds {
            cursorCoalesceTask?.cancel()
            cursorCoalesceTask = nil
            lastCursorUpdateUptime = now
            updateCursorPositionNow()
            return
        }
        guard cursorCoalesceTask == nil else { return }
        cursorCoalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard let self, !Task.isCancelled, self.cursorWindow != nil else { return }
            self.cursorCoalesceTask = nil
            self.lastCursorUpdateUptime = ProcessInfo.processInfo.systemUptime
            self.updateCursorPositionNow()
        }
    }

    public func togglePause() {
        guard !viewModel.isCompleted else { return }
        viewModel.isPaused.toggle()
        if viewModel.isPaused {
            tickTask?.cancel()
            tickTask = nil
            stopAudioIfNeeded()
        } else if orderPanelsOnScreen, let payload = viewModel.payload {
            startAudioIfNeeded(payload: payload)
            startTickLoop()
        }
    }

    public func dismiss() {
        stopTickLoopAndAudio()
        removeCursorEventMonitors()
        cursorCoalesceTask?.cancel()
        cursorCoalesceTask = nil
        autoCompleteTask?.cancel()
        autoCompleteTask = nil
        viewModel.payload = nil
        closeCenterPanel()
        closeCursorWindow()
    }

    private func ensureSurface(for placement: RitualPacerPlacement) {
        switch placement {
        case .followCursor:
            closeCenterPanel()
            ensureCursorWindow()
        case .screenCenter:
            closeCursorWindow()
            ensureCenterPanel()
        }
    }

    private func ensureCenterPanel() {
        guard panel == nil else { return }
        let p = KeyableLiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 316, height: 368),
            styleMask: [.borderless],
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.onEscapePressed = { [weak self] in
            self?.onDismiss?()
        }
        p.setSwiftUIContent(
            PacerRingView(
                viewModel: viewModel,
                onTogglePause: { [weak self] in self?.togglePause() },
                onComplete: { [weak self] in self?.onComplete?() },
                onSnooze: { [weak self] mins in self?.onSnooze?(mins) },
                onDismiss: { [weak self] in self?.onDismiss?() }
            )
            .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
        )
        panel = p
    }

    private func ensureCursorWindow() {
        guard cursorWindow == nil else { return }
        let initialFrame = NSRect(origin: .zero, size: Self.cursorCanvasSize)
        let window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: CursorPacerRingView(viewModel: viewModel)
        )
        cursorWindow = window
    }

    private func closeCenterPanel() {
        if let panel {
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
    }

    private func closeCursorWindow() {
        removeCursorEventMonitors()
        cursorCoalesceTask?.cancel()
        cursorCoalesceTask = nil
        if let cursorWindow {
            cursorWindow.orderOut(nil)
            cursorWindow.close()
        }
        cursorWindow = nil
    }

    private func installCursorEventMonitorsIfNeeded() {
        guard cursorEventMonitors.isEmpty, orderPanelsOnScreen, cursorWindow != nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        var monitors: [EventMonitorTokenBox] = []
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePointerEventMoved()
            }
        }) {
            monitors.append(EventMonitorTokenBox(token: global))
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEventMoved()
            }
            return event
        }) {
            monitors.append(EventMonitorTokenBox(token: local))
        }
        cursorEventMonitors = monitors
    }

    private func removeCursorEventMonitors() {
        let existing = cursorEventMonitors
        cursorEventMonitors = []
        for boxed in existing {
            NSEvent.removeMonitor(boxed.token)
        }
    }

    private func startAudioIfNeeded(payload: SurfacePacerPayload) {
        guard payload.enableAudioCue, let audioGuide else { return }
        audioGuide.startPacer(pattern: .resonant46, volume: 0.25)
        audioStarted = true
        if let phase = viewModel.currentPhase {
            audioGuide.updatePacerPhase(Self.mapAudioPhase(phase.kind))
        }
    }

    private func stopAudioIfNeeded() {
        guard audioStarted else { return }
        audioStarted = false
        audioGuide?.stopPacer()
    }

    private func stopTickLoopAndAudio() {
        tickTask?.cancel()
        tickTask = nil
        stopAudioIfNeeded()
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.advanceOneSecond()
            }
        }
    }

    public func advanceOneSecond() {
        guard !viewModel.isPaused,
              !viewModel.isCompleted,
              let payload = viewModel.payload,
              !payload.phases.isEmpty else {
            return
        }

        if viewModel.remainingInPhaseSeconds > 1 {
            viewModel.remainingInPhaseSeconds -= 1
            return
        }

        let nextPhaseIdx = viewModel.currentPhaseIndex + 1
        if nextPhaseIdx < payload.phases.count {
            viewModel.currentPhaseIndex = nextPhaseIdx
            let duration = payload.phases[nextPhaseIdx].durationSeconds
            viewModel.remainingInPhaseSeconds = duration
            viewModel.currentPhaseTotalSeconds = max(1, duration)
            if audioStarted {
                audioGuide?.updatePacerPhase(Self.mapAudioPhase(payload.phases[nextPhaseIdx].kind))
            }
            return
        }

        if viewModel.currentCycle < payload.cycles {
            viewModel.currentCycle += 1
            viewModel.currentPhaseIndex = 0
            let duration = payload.phases[0].durationSeconds
            viewModel.remainingInPhaseSeconds = duration
            viewModel.currentPhaseTotalSeconds = max(1, duration)
            if audioStarted {
                audioGuide?.updatePacerPhase(Self.mapAudioPhase(payload.phases[0].kind))
            }
            return
        }

        // All cycles completed
        viewModel.isCompleted = true
        viewModel.remainingInPhaseSeconds = 0
        stopTickLoopAndAudio()
        if payload.placement == .followCursor {
            let delay = cursorAutoCompleteDelay
            autoCompleteTask?.cancel()
            autoCompleteTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, self.viewModel.payload?.id == payload.id else { return }
                self.onComplete?()
            }
        }
    }

    private static func mapAudioPhase(_ kind: PacerPhaseKind) -> BreathingPhaseKind {
        switch kind {
        case .contract, .inhale:
            return .inhale
        case .hold, .move:
            return .topUpInhale
        case .relax, .exhale:
            return .exhale
        }
    }
}

private struct CursorPacerRingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: PacerRingViewModel

    private var ringColor: Color {
        if viewModel.isCompleted {
            return ObsidianTheme.primaryAccent(for: colorScheme)
        }
        guard let kind = viewModel.currentPhase?.kind else {
            return ObsidianTheme.primaryAccent(for: colorScheme)
        }
        switch kind {
        case .contract, .inhale:
            return ObsidianTheme.primaryAccent(for: colorScheme)
        case .hold, .move:
            return ObsidianTheme.warning(for: colorScheme)
        case .relax, .exhale:
            return ObsidianTheme.secondaryAccent(for: colorScheme)
        }
    }

    private var haloScale: CGFloat {
        guard !reduceMotion, !viewModel.isCompleted, let kind = viewModel.currentPhase?.kind else {
            return 1.0
        }
        switch kind {
        case .contract:
            return 0.80
        case .hold, .exhale:
            return 0.84
        case .move:
            return 1.06
        case .relax, .inhale:
            return 1.12
        }
    }

    private var phaseProgress: CGFloat {
        if viewModel.isCompleted { return 1.0 }
        let total = max(1, viewModel.currentPhaseTotalSeconds)
        let elapsed = max(0, total - viewModel.remainingInPhaseSeconds)
        return min(1.0, max(0.08, CGFloat(elapsed + 1) / CGFloat(total)))
    }

    private var ringView: some View {
        ZStack {
            Circle()
                .stroke(ObsidianTheme.border(for: colorScheme).opacity(0.65), lineWidth: 2.5)
                .frame(width: 66, height: 66)

            Circle()
                .stroke(ringColor.opacity(0.28), lineWidth: 6)
                .frame(width: 66, height: 66)

            Circle()
                .trim(from: 0, to: phaseProgress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 66, height: 66)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: phaseProgress)
        }
        .scaleEffect(haloScale)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.85), value: viewModel.currentPhaseIndex)
        .frame(width: PacerRingOverlayController.cursorRingRegionWidth, height: PacerRingOverlayController.cursorCanvasSize.height)
    }

    private var pillView: some View {
        let language = viewModel.language
        return Group {
            if viewModel.isCompleted {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ringColor)
                    Text(L10n.string("extensions.pacer.completed", language: language))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 5) {
                    Circle()
                        .fill(ringColor)
                        .frame(width: 6, height: 6)
                    Text(viewModel.currentPhase?.label ?? "")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                    Text("\(viewModel.remainingInPhaseSeconds)s")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(ringColor)
                    if let payload = viewModel.payload {
                        Text("\(viewModel.currentCycle)/\(payload.cycles)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    }
                }
            }
        }
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.90))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(ringColor.opacity(0.55), lineWidth: 1)
                )
        )
        .frame(
            width: PacerRingOverlayController.cursorCanvasSize.width - PacerRingOverlayController.cursorRingRegionWidth,
            height: PacerRingOverlayController.cursorCanvasSize.height,
            alignment: viewModel.pillOnLeft ? .trailing : .leading
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            if viewModel.pillOnLeft {
                pillView
                ringView
            } else {
                ringView
                pillView
            }
        }
        .frame(
            width: PacerRingOverlayController.cursorCanvasSize.width,
            height: PacerRingOverlayController.cursorCanvasSize.height
        )
        .allowsHitTesting(false)
    }
}

private struct PacerRingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: PacerRingViewModel
    let onTogglePause: () -> Void
    let onComplete: () -> Void
    let onSnooze: (Int) -> Void
    let onDismiss: () -> Void

    private var ringColor: Color {
        guard let kind = viewModel.currentPhase?.kind else {
            return ObsidianTheme.primaryAccent(for: colorScheme)
        }
        switch kind {
        case .contract, .inhale:
            return ObsidianTheme.primaryAccent(for: colorScheme)
        case .hold, .move:
            return ObsidianTheme.warning(for: colorScheme)
        case .relax, .exhale:
            return ObsidianTheme.secondaryAccent(for: colorScheme)
        }
    }

    private var ringScale: CGFloat {
        guard !reduceMotion, let kind = viewModel.currentPhase?.kind, !viewModel.isPaused, !viewModel.isCompleted else {
            return 1.0
        }
        switch kind {
        case .contract, .inhale, .hold:
            return 1.12
        case .move:
            return 1.05
        case .relax, .exhale:
            return 0.86
        }
    }

    var body: some View {
        let language = viewModel.language
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: viewModel.payload?.symbolName ?? "circle.dotted.circle")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(ringColor)
                Text(viewModel.payload?.title ?? "")
                    .font(.headline)
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    .lineLimit(1)
                Spacer()
                if let count = viewModel.payload?.todayCount {
                    Text(String(format: L10n.string("extensions.badge.today_fmt", language: language), count))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(ObsidianTheme.elevatedBackground(for: colorScheme))
                        )
                }
            }

            ZStack {
                Circle()
                    .stroke(ObsidianTheme.border(for: colorScheme), lineWidth: 10)
                    .frame(width: 152, height: 152)

                Circle()
                    .fill(ringColor.opacity(0.14))
                    .frame(width: 126, height: 126)
                    .scaleEffect(ringScale)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: viewModel.currentPhaseIndex)

                Circle()
                    .strokeBorder(ringColor, lineWidth: 4)
                    .frame(width: 152, height: 152)
                    .scaleEffect(ringScale)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: viewModel.currentPhaseIndex)

                VStack(spacing: 4) {
                    if viewModel.isCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                        Text(L10n.string("extensions.pacer.completed", language: language))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    } else {
                        Text(viewModel.currentPhase?.label ?? "")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                        Text("\(viewModel.remainingInPhaseSeconds)s")
                            .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(ringColor)
                    }
                }
            }
            .padding(.vertical, 6)

            if let payload = viewModel.payload {
                Text(String(
                    format: L10n.string("extensions.pacer.cycle_fmt", language: language),
                    viewModel.currentCycle,
                    payload.cycles
                ))
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }

            HStack(spacing: 10) {
                if !viewModel.isCompleted {
                    Button {
                        onTogglePause()
                    } label: {
                        Text(viewModel.isPaused
                             ? L10n.string("extensions.pacer.resume", language: language)
                             : L10n.string("extensions.pacer.pause", language: language))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    onComplete()
                } label: {
                    Text(L10n.string("extensions.action.done", language: language))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 16) {
                if let payload = viewModel.payload, !payload.isExternal {
                    Button(String(format: L10n.string("extensions.action.snooze_fmt", language: language), payload.snoozeMinutes)) {
                        onSnooze(payload.snoozeMinutes)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                }
                Spacer()
                Button(L10n.string("common.close", language: language)) {
                    onDismiss()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
        }
        .padding(18)
        .frame(width: 316)
    }
}
