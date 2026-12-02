import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

private final class RestoreHUDPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
    init(_ panel: LiquidGlassPanel) { self.panel = panel }
}

private final class WorkspaceRestoreHUDResources: @unchecked Sendable {
    private struct State {
        var panel: RestoreHUDPanelBox?
        var autoDismissTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.panel = panel.map(RestoreHUDPanelBox.init) }
    }

    func setAutoDismissTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.autoDismissTask
            state.autoDismissTask = task
            return prev
        }
        old?.cancel()
    }

    func cleanup() {
        let state = lock.withLock { s -> State in
            let current = s
            s = State()
            return current
        }
        state.autoDismissTask?.cancel()
        if let panel = state.panel?.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    panel.detachContentAndClose()
                }
            } else {
                Task { @MainActor in
                    panel.detachContentAndClose()
                }
            }
        }
    }
}

private final class WorkspaceRestoreHUDPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseRestoreHUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Interactive bottom-center Liquid Glass HUD for Saved Workspace restore progress, clickable `Undo`,
/// and Guided Browser Automation TCC Denial (`-1743`) recovery (#24).
@MainActor
@Observable
public final class WorkspaceRestoreHUDController {
    public private(set) var isShowing: Bool = false
    public private(set) var setupName: String = ""
    public private(set) var progress: WorkspaceRestoreProgress?
    public private(set) var lastResult: WorkspaceRestoreResult?
    public private(set) var deniedBrowserBundleIDs: [String] = []
    public private(set) var canUndo: Bool = false
    public private(set) var isUndoing: Bool = false
    public private(set) var isRetryingBrowserTabs: Bool = false
    public private(set) var didCompleteUndo: Bool = false
    public var language: AppLanguage = L10n.activeLanguageOverride

    @ObservationIgnored
    public var onUndo: (@MainActor () async -> Void)?
    @ObservationIgnored
    public var onOpenAutomationSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRetryBrowserTabs: (@MainActor (_ bundleIDs: [String]) async -> [BrowserRestoreOutcome])?

    @ObservationIgnored
    public var autoDismissDelay: Duration = .seconds(6)
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let resources = WorkspaceRestoreHUDResources()
    @ObservationIgnored
    private weak var panel: WorkspaceRestoreHUDPanel?
    @ObservationIgnored
    private weak var hostingView: FirstMouseRestoreHUDHostingView<WorkspaceRestoreHUDView>?

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    deinit {
        resources.cleanup()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                panel = nil
                hostingView = nil
            }
        }
    }

    public func updateProgress(_ progress: WorkspaceRestoreProgress, language: AppLanguage? = nil) {
        if let language {
            self.language = language
        }
        resources.setAutoDismissTask(nil)
        self.setupName = progress.setupName
        self.progress = progress
        if progress.phase != .completed && progress.phase != .deferred {
            self.lastResult = nil
            self.deniedBrowserBundleIDs = []
            self.canUndo = false
            self.didCompleteUndo = false
        }
        self.isShowing = true
        presentOrUpdatePanel()
    }

    public func showResult(
        _ result: WorkspaceRestoreResult,
        canUndo: Bool,
        language: AppLanguage? = nil
    ) {
        if let language {
            self.language = language
        }
        self.setupName = result.setupName
        self.lastResult = result
        self.canUndo = canUndo
        self.didCompleteUndo = false
        self.isUndoing = false
        self.isRetryingBrowserTabs = false
        self.deniedBrowserBundleIDs = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: result.browserRestoreOutcomes)
        self.progress = WorkspaceRestoreProgress(
            setupID: result.setupID,
            setupName: result.setupName,
            phase: result.wasFrameApplyPaused ? .deferred : .completed,
            fractionCompleted: 1.0
        )
        self.isShowing = true
        presentOrUpdatePanel()
        scheduleAutoDismissIfEligible()
    }

    public func triggerUndo() async {
        guard canUndo, !isUndoing else { return }
        resources.setAutoDismissTask(nil)
        isUndoing = true
        presentOrUpdatePanel()
        await onUndo?()
        isUndoing = false
        canUndo = false
        didCompleteUndo = true
        deniedBrowserBundleIDs = []
        presentOrUpdatePanel()
        scheduleAutoDismiss(after: .seconds(2))
    }

    public func triggerOpenAutomationSettings() {
        onOpenAutomationSettings?()
    }

    public func triggerRetryDeniedBrowsers() async {
        let targets = deniedBrowserBundleIDs
        guard !targets.isEmpty, !isRetryingBrowserTabs else { return }
        resources.setAutoDismissTask(nil)
        isRetryingBrowserTabs = true
        presentOrUpdatePanel()
        let outcomes = await onRetryBrowserTabs?(targets) ?? []
        isRetryingBrowserTabs = false
        deniedBrowserBundleIDs = WorkspaceRestoreEngine.deniedAutomationBundleIDs(from: outcomes)
        presentOrUpdatePanel()
        scheduleAutoDismissIfEligible()
    }

    public func skipDeniedAutomation() {
        deniedBrowserBundleIDs = []
        presentOrUpdatePanel()
        scheduleAutoDismissIfEligible()
    }

    public func dismiss() {
        resources.setAutoDismissTask(nil)
        isShowing = false
        progress = nil
        if let active = panel {
            panel = nil
            hostingView = nil
            resources.setPanel(nil)
            active.detachContentAndClose()
        }
    }

    public func teardown() {
        dismiss()
    }

    public static func browserDisplayName(forBundleID bundleID: String) -> String {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let file = url.deletingPathExtension().lastPathComponent
            if !file.isEmpty {
                return file
            }
        }
        if let supported = SupportedBrowser.match(bundleIdentifier: bundleID) {
            switch supported {
            case .safari: return "Safari"
            case .chrome: return "Google Chrome"
            case .arc: return "Arc"
            case .brave: return "Brave"
            case .edge: return "Microsoft Edge"
            case .vivaldi: return "Vivaldi"
            case .zenFirefox: return "Zen / Firefox"
            }
        }
        return bundleID
    }

    private func scheduleAutoDismissIfEligible() {
        guard deniedBrowserBundleIDs.isEmpty else {
            resources.setAutoDismissTask(nil)
            return
        }
        scheduleAutoDismiss(after: autoDismissDelay)
    }

    private func scheduleAutoDismiss(after delay: Duration) {
        let task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard self.deniedBrowserBundleIDs.isEmpty, !self.isUndoing, !self.isRetryingBrowserTabs else { return }
            self.dismiss()
        }
        resources.setAutoDismissTask(task)
    }

    private func presentOrUpdatePanel() {
        guard isShowing else { return }
        let rootView = WorkspaceRestoreHUDView(
            setupName: setupName,
            progress: progress,
            lastResult: lastResult,
            deniedBrowserBundleIDs: deniedBrowserBundleIDs,
            canUndo: canUndo,
            isUndoing: isUndoing,
            isRetryingBrowserTabs: isRetryingBrowserTabs,
            didCompleteUndo: didCompleteUndo,
            language: language,
            onUndo: { [weak self] in
                Task { @MainActor in
                    await self?.triggerUndo()
                }
            },
            onOpenAutomationSettings: { [weak self] in
                self?.triggerOpenAutomationSettings()
            },
            onRetryBrowserTabs: { [weak self] in
                Task { @MainActor in
                    await self?.triggerRetryDeniedBrowsers()
                }
            },
            onSkipAutomation: { [weak self] in
                self?.skipDeniedAutomation()
            },
            onDismiss: { [weak self] in
                self?.dismiss()
            }
        )

        let width: CGFloat = deniedBrowserBundleIDs.isEmpty ? 390 : 440
        let height: CGFloat = deniedBrowserBundleIDs.isEmpty ? 104 : 184
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = CGRect(
            x: screenFrame.midX - width / 2.0,
            y: screenFrame.minY + 36,
            width: width,
            height: height
        )

        if let existing = panel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            if let hostingView {
                hostingView.rootView = rootView
            } else {
                let hosting = FirstMouseRestoreHUDHostingView(rootView: rootView)
                hosting.sizingOptions = []
                existing.setGlassContent(hosting)
                self.hostingView = hosting
            }
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let created = WorkspaceRestoreHUDPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                cornerRadius: 16,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.level = .popUpMenu
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = FirstMouseRestoreHUDHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            self.panel = created
            self.hostingView = hosting
            resources.setPanel(created)
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }
    }
}

private struct WorkspaceRestoreHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    let setupName: String
    let progress: WorkspaceRestoreProgress?
    let lastResult: WorkspaceRestoreResult?
    let deniedBrowserBundleIDs: [String]
    let canUndo: Bool
    let isUndoing: Bool
    let isRetryingBrowserTabs: Bool
    let didCompleteUndo: Bool
    let language: AppLanguage
    let onUndo: () -> Void
    let onOpenAutomationSettings: () -> Void
    let onRetryBrowserTabs: () -> Void
    let onSkipAutomation: () -> Void
    let onDismiss: () -> Void

    private var phaseText: String {
        if didCompleteUndo {
            return L10n.string("workspace_restore.hud.undone", language: language)
        }
        guard let progress else { return "" }
        switch progress.phase {
        case .preparing:
            return L10n.string("workspace_restore.hud.phase.preparing", language: language)
        case .launchingApps:
            return L10n.string("workspace_restore.hud.phase.launching_apps", language: language)
        case .restoringBrowserTabs:
            return L10n.string("workspace_restore.hud.phase.restoring_tabs", language: language)
        case .applyingWindowLayouts:
            return L10n.string("workspace_restore.hud.phase.applying_layouts", language: language)
        case .deferred:
            return L10n.string("workspace_restore.hud.phase.deferred", language: language)
        case .completed:
            if let lastResult {
                return String(
                    format: L10n.string("workspace_restore.hud.summary_format", language: language),
                    lastResult.restoredStageIDs.count,
                    lastResult.matchedWindowCount
                )
            }
            return L10n.string("workspace_restore.hud.phase.completed", language: language)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: deniedBrowserBundleIDs.isEmpty ? "rectangle.3.group.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(
                        deniedBrowserBundleIDs.isEmpty
                            ? ObsidianTheme.primaryAccent(for: colorScheme)
                            : ObsidianTheme.warning(for: colorScheme)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(setupName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(phaseText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if canUndo {
                    Button(L10n.string("workspace_restore.hud.undo", language: language)) {
                        onUndo()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isUndoing)
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("common.close", language: language))
                .compactHoverTooltip(L10n.string("common.close", language: language), placement: .bottom)
            }

            if let progress, progress.phase != .completed && progress.phase != .deferred {
                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)
            }

            if !deniedBrowserBundleIDs.isEmpty {
                let browserNames = deniedBrowserBundleIDs
                    .map(WorkspaceRestoreHUDController.browserDisplayName(forBundleID:))
                    .joined(separator: ", ")
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        String(
                            format: L10n.string("workspace_restore.automation.denied_format", language: language),
                            browserNames
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button(L10n.string("workspace_restore.automation.open_settings", language: language)) {
                            onOpenAutomationSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(L10n.string("workspace_restore.automation.retry", language: language)) {
                            onRetryBrowserTabs()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isRetryingBrowserTabs)

                        Button(L10n.string("workspace_restore.automation.skip", language: language)) {
                            onSkipAutomation()
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)

                        Spacer(minLength: 0)
                    }
                }
                .padding(8)
                .background(
                    ObsidianTheme.warning(for: colorScheme).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
