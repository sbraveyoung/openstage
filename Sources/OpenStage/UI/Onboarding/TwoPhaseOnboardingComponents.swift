import AppKit
import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

// MARK: - macOS Stage Manager Conflict Check (P2-6)

public enum StageManagerConflictDetector: Sendable {
    /// Checks macOS `com.apple.WindowManager GloballyEnabled` to detect if Apple Stage Manager is active.
    public static func isAppleStageManagerEnabled() -> Bool {
        guard let domain = UserDefaults.standard.persistentDomain(forName: "com.apple.WindowManager") else {
            return false
        }
        if let flag = domain["GloballyEnabled"] as? Bool {
            return flag
        }
        if let number = domain["GloballyEnabled"] as? NSNumber {
            return number.boolValue
        }
        return false
    }

    /// Disables Apple's built-in Stage Manager via `defaults write com.apple.WindowManager GloballyEnabled -bool false`.
    @discardableResult
    public static func disableAppleStageManager() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", "false"]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - AccessibilityPermissionFlowController Docked Drag-App Helper Panel (P2-6)

private final class FirstMouseHelperHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Floating helper panel docked alongside System Settings -> Privacy & Security -> Accessibility
/// offering a draggable OpenStage app icon and live permission detection.
@MainActor
@Observable
public final class AccessibilityPermissionFlowController {
    public private(set) var isShowing: Bool = false

    @ObservationIgnored
    private var panel: LiquidGlassPanel?
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool

    public init(
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    public func show(
        language: AppLanguage = L10n.activeLanguageOverride,
        onOpenSystemSettings: @escaping () -> Void,
        onResetTCC: @escaping () -> Void
    ) {
        isShowing = true
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 300
        let height: CGFloat = 220
        let rect = CGRect(
            x: screen.maxX - width - 24,
            y: screen.midY - height / 2.0,
            width: width,
            height: height
        )

        let content = VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(nsImage: NSApp?.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 36, height: 36)
                    .onDrag {
                        NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("onboarding.accessibility_helper.title", language: language, fallback: "Enable Accessibility"))
                        .font(.headline)
                    Text(L10n.string("onboarding.accessibility_helper.subtitle", language: language, fallback: "Drag OpenStage into the Accessibility list"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { [weak self] in
                    self?.dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Text(L10n.string("onboarding.accessibility_helper.instructions", language: language, fallback: "1. Open System Settings -> Accessibility.\n2. Drag the OpenStage icon above into the list and toggle it ON.\n3. OpenStage will detect the grant automatically."))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(L10n.string("onboarding.permissions.open_settings", language: language, fallback: "Open Settings"), action: onOpenSystemSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button(L10n.string("onboarding.permissions.reset_tcc", language: language, fallback: "Reset TCC"), action: onResetTCC)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(14)

        if let existing = panel {
            existing.setFrame(rect, display: orderPanelsOnScreen)
            let hosting = FirstMouseHelperHostingView(rootView: content)
            hosting.sizingOptions = []
            existing.setGlassContent(hosting)
            if orderPanelsOnScreen {
                existing.orderFrontRegardless()
            }
        } else {
            let created = LiquidGlassPanel(
                contentRect: rect,
                cornerRadius: 16,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.level = .floating
            let hosting = FirstMouseHelperHostingView(rootView: content)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            panel = created
            if orderPanelsOnScreen {
                created.orderFrontRegardless()
            }
        }
    }

    public func dismiss() {
        isShowing = false
        panel?.orderOut(nil)
    }

    public func teardown() {
        dismiss()
        if let active = panel {
            active.detachContentAndClose()
            panel = nil
        }
    }
}

// MARK: - PostStartOnboardingView 5-Step Interactive Walkthrough (P2-6)

public enum PostStartWalkthroughStep: Int, CaseIterable, Sendable, Identifiable {
    case stagesOverview = 0
    case layoutModes = 1
    case snapWheel = 2
    case windowSwitcher = 3
    case readyToWork = 4

    public var id: Int { rawValue }
}

public struct PostStartOnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let language: AppLanguage
    public let initialKeyboardFlavor: ShortcutKeyboardFlavor
    public let onTryStagesBar: () -> Void
    public let onTrySnapWheel: () -> Void
    public let onTrySwitcher: () -> Void
    public let onSelectMode: (DefaultWindowMode) -> Void
    public let onSelectKeyboardFlavor: ((ShortcutKeyboardFlavor) -> Void)?
    public let onFinish: () -> Void

    @State private var currentStep: PostStartWalkthroughStep = .stagesOverview
    @State private var sandbox: OnboardingSandboxState

    public init(
        language: AppLanguage = L10n.activeLanguageOverride,
        initialKeyboardFlavor: ShortcutKeyboardFlavor = .standard,
        onTryStagesBar: @escaping () -> Void,
        onTrySnapWheel: @escaping () -> Void,
        onTrySwitcher: @escaping () -> Void,
        onSelectMode: @escaping (DefaultWindowMode) -> Void,
        onSelectKeyboardFlavor: ((ShortcutKeyboardFlavor) -> Void)? = nil,
        onFinish: @escaping () -> Void
    ) {
        self.language = language
        self.initialKeyboardFlavor = initialKeyboardFlavor
        self.onTryStagesBar = onTryStagesBar
        self.onTrySnapWheel = onTrySnapWheel
        self.onTrySwitcher = onTrySwitcher
        self.onSelectMode = onSelectMode
        self.onSelectKeyboardFlavor = onSelectKeyboardFlavor
        self.onFinish = onFinish
        self._sandbox = State(initialValue: OnboardingSandboxState(keyboardFlavor: initialKeyboardFlavor))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.string("onboarding.walkthrough.title", language: language, fallback: "Interactive Tour"))
                    .font(.title2.weight(.semibold))
                Spacer()
                Text("\(sandbox.completedTasks.count)/\(OnboardingSandboxTaskKind.allCases.count) · \(currentStep.rawValue + 1)/\(PostStartWalkthroughStep.allCases.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: Double(currentStep.rawValue + 1), total: Double(PostStartWalkthroughStep.allCases.count))

            sandboxTaskChips

            ScrollView {
                Group {
                    switch currentStep {
                    case .stagesOverview:
                        stagesSandboxStep
                    case .layoutModes:
                        layoutModesSandboxStep
                    case .snapWheel:
                        snapWheelSandboxStep
                    case .windowSwitcher:
                        switcherAndPresetSandboxStep
                    case .readyToWork:
                        readySandboxStep
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            HStack {
                if currentStep.rawValue > 0 {
                    Button(L10n.string("onboarding.back", language: language, fallback: "Back")) {
                        if let prev = PostStartWalkthroughStep(rawValue: currentStep.rawValue - 1) {
                            currentStep = prev
                        }
                    }
                }
                Spacer()
                if let next = PostStartWalkthroughStep(rawValue: currentStep.rawValue + 1) {
                    Button(L10n.string("onboarding.continue", language: language, fallback: "Continue")) {
                        currentStep = next
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(L10n.string("onboarding.finish", language: language, fallback: "Get Started"), action: onFinish)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 500)
    }

    private var sandboxTaskChips: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingSandboxTaskKind.allCases) { task in
                let done = sandbox.completedTasks.contains(task)
                let label = taskLabel(task)
                Button {
                    withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                        currentStep = mappedStep(for: task)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? ObsidianTheme.accentText(for: colorScheme) : .secondary)
                        Text(label)
                            .lineLimit(1)
                    }
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(done ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.14) : Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
            }
        }
    }

    private func mappedStep(for task: OnboardingSandboxTaskKind) -> PostStartWalkthroughStep {
        switch task {
        case .exploreStages: return .stagesOverview
        case .arrangeLayout: return .layoutModes
        case .trySnapWheel: return .snapWheel
        case .chooseKeyboardPreset, .previewSwitcher: return .windowSwitcher
        }
    }

    private func taskLabel(_ task: OnboardingSandboxTaskKind) -> String {
        switch task {
        case .exploreStages:
            return L10n.string("onboarding.sandbox.task.stages", language: language, fallback: "Stages")
        case .arrangeLayout:
            return L10n.string("onboarding.sandbox.task.layout", language: language, fallback: "Layout")
        case .trySnapWheel:
            return L10n.string("onboarding.sandbox.task.snap_wheel", language: language, fallback: "SnapDeck")
        case .chooseKeyboardPreset:
            return L10n.string("onboarding.sandbox.task.preset", language: language, fallback: "Preset")
        case .previewSwitcher:
            return L10n.string("onboarding.sandbox.task.switcher", language: language, fallback: "Switcher")
        }
    }

    private var stagesSandboxStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            walkthroughCard(
                icon: "sidebar.left",
                title: L10n.string("onboarding.walkthrough.step1_title", language: language, fallback: "Switch Stages Effortlessly"),
                detail: L10n.string("onboarding.walkthrough.step1_detail", language: language, fallback: "Move your cursor to the screen edge or press ⌥1–⌥5 to switch between isolated workspaces."),
                actionTitle: L10n.string("menubar.toggle_stages_bar", language: language, fallback: "Show StageStrip"),
                action: {
                    sandbox.switchStage(sandbox.activeStageIndex)
                    onTryStagesBar()
                }
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(1...sandbox.stageCount, id: \.self) { idx in
                        let isActive = sandbox.activeStageIndex == idx
                        Button(
                            String(
                                format: L10n.string("stage.numbered_format", language: language, fallback: "Stage %d"),
                                idx
                            )
                        ) {
                            sandbox.switchStage(idx)
                        }
                        .buttonStyle(.bordered)
                        .tint(isActive ? ObsidianTheme.primaryAccent(for: colorScheme) : .secondary)
                    }
                    Button {
                        sandbox.addStage()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(L10n.string("stagesbar.new_stage", language: language, fallback: "New Stage"))
                }

                HStack(spacing: 8) {
                    ForEach(sandbox.mockCards) { card in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(card.appName, systemImage: card.symbolName)
                                .font(.caption.weight(.semibold))
                            Text(card.windowTitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 4) {
                                Text(
                                    String(
                                        format: L10n.string("stage.numbered_format", language: language, fallback: "Stage %d"),
                                        card.stageIndex
                                    )
                                )
                                .font(.caption2.monospacedDigit())
                                Spacer()
                                Button {
                                    let next = (card.stageIndex % sandbox.stageCount) + 1
                                    sandbox.moveCard(card.id, toStage: next)
                                } label: {
                                    Image(systemName: "arrow.right.circle")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(card.appName)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .fill(card.stageIndex == sandbox.activeStageIndex ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.14) : Color.primary.opacity(0.05))
                        )
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var layoutModesSandboxStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    L10n.string("onboarding.walkthrough.step2_title", language: language, fallback: "Choose Your Window Layout Mode"),
                    systemImage: "rectangle.grid.2x2"
                )
                .font(.headline)
                Text(L10n.string("onboarding.walkthrough.step2_detail", language: language, fallback: "Pick macOS Native, TileGrid Auto-BSP tiling, or TabStack preset grids per Stage."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(L10n.string("mode.native", language: language, fallback: "Native")) {
                        sandbox.selectLayoutMode(.native)
                        onSelectMode(.native)
                    }
                    Button(L10n.string("mode.bento_box", language: language, fallback: "TileGrid")) {
                        sandbox.selectLayoutMode(.bentoBox)
                        onSelectMode(.bentoBox)
                    }
                    Button(L10n.string("mode.tabstack", language: language, fallback: "TabStack")) {
                        sandbox.selectLayoutMode(.tabbedLayout)
                        onSelectMode(.tabbedLayout)
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))

            HStack(spacing: 8) {
                ForEach(sandbox.mockCards) { card in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(card.appName, systemImage: card.symbolName)
                            .font(.caption.weight(.semibold))
                        Text(modeLabel(sandbox.selectedLayoutMode))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: sandbox.selectedLayoutMode == .bentoBox ? 84 : 60, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.primaryAccent(for: colorScheme).opacity(sandbox.selectedLayoutMode == .native ? 0.08 : 0.16))
                    )
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var snapWheelSandboxStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            walkthroughCard(
                icon: "rectangle.grid.3x2",
                title: L10n.string("onboarding.walkthrough.step3_title", language: language, fallback: "Snap Windows with SnapDeck"),
                detail: L10n.string("onboarding.walkthrough.step3_detail", language: language, fallback: "Middle-click or press ⌃⌥+Right-Click to summon the rectangular SnapDeck anywhere."),
                actionTitle: L10n.string("menubar.open_snap_wheel", language: language, fallback: "Try SnapDeck"),
                action: {
                    sandbox.triggerSnapSector("center")
                    onTrySnapWheel()
                }
            )

            HStack(spacing: 8) {
                ForEach(["left", "right", "maximize", "center"], id: \.self) { sector in
                    Button(snapSectorLabel(sector)) {
                        sandbox.triggerSnapSector(sector)
                    }
                    .buttonStyle(.bordered)
                    .tint(sandbox.activeSnapSector == sector ? ObsidianTheme.primaryAccent(for: colorScheme) : .secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var switcherAndPresetSandboxStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            walkthroughCard(
                icon: "macwindow.on.rectangle",
                title: L10n.string("onboarding.walkthrough.step4_title", language: language, fallback: "Instant Stage-Aware Window Switcher"),
                detail: L10n.string("onboarding.walkthrough.step4_detail", language: language, fallback: "Press ⌘Tab to browse live thumbnails across all Stages, search with fuzzy matching, or jump with ⌘1–⌘9."),
                actionTitle: L10n.string("menubar.open_switcher", language: language, fallback: "Try Switcher"),
                action: {
                    sandbox.markSwitcherPreviewed()
                    onTrySwitcher()
                }
            )

            VStack(alignment: .leading, spacing: 10) {
                LabeledContent(L10n.string("onboarding.keyboard_flavor_label", language: language, fallback: "Keyboard Layout")) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { sandbox.selectedKeyboardFlavor },
                            set: {
                                sandbox.selectKeyboardFlavor($0)
                                onSelectKeyboardFlavor?($0)
                            }
                        )
                    ) {
                        Text(L10n.string("settings.shortcuts.flavor.standard", language: language, fallback: "Standard (ANSI)"))
                            .tag(ShortcutKeyboardFlavor.standard)
                        Text(L10n.string("settings.shortcuts.flavor.european", language: language, fallback: "European (ISO)"))
                            .tag(ShortcutKeyboardFlavor.european)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                TextField(
                    L10n.string("onboarding.sandbox.switcher_search_placeholder", language: language, fallback: "Filter mock windows (type Safari, Xcode, or Notes)…"),
                    text: Binding(
                        get: { sandbox.switcherQuery },
                        set: { sandbox.updateSwitcherQuery($0) }
                    )
                )
                .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    ForEach(sandbox.filteredSwitcherCards) { card in
                        Label(card.appName, systemImage: card.symbolName)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var readySandboxStep: some View {
        walkthroughCard(
            icon: "checkmark.seal.fill",
            title: L10n.string("onboarding.walkthrough.step5_title", language: language, fallback: "You're All Set!"),
            detail: L10n.string("onboarding.walkthrough.step5_detail", language: language, fallback: "OpenStage is ready in your menu bar. Customize presets, routing rules, and AI Staging anytime in Settings."),
            actionTitle: nil,
            action: nil
        )
    }

    private func modeLabel(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native: return L10n.string("mode.native", language: language, fallback: "Native")
        case .bentoBox: return L10n.string("mode.bento_box", language: language, fallback: "TileGrid")
        case .tabbedLayout: return L10n.string("mode.tabstack", language: language, fallback: "TabStack")
        }
    }

    private func snapSectorLabel(_ sector: String) -> String {
        switch sector {
        case "left": return L10n.string("onboarding.sandbox.snap.left", language: language, fallback: "Left Half")
        case "right": return L10n.string("onboarding.sandbox.snap.right", language: language, fallback: "Right Half")
        case "maximize": return L10n.string("onboarding.sandbox.snap.maximize", language: language, fallback: "Maximize")
        default: return L10n.string("onboarding.sandbox.snap.center", language: language, fallback: "Center")
        }
    }

    @ViewBuilder
    private func walkthroughCard(
        icon: String,
        title: String,
        detail: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}
