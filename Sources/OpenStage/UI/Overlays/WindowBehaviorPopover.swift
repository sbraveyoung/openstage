import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

/// Scope choice inside the floating `Window Behavior` popover (#18).
public enum WindowBehaviorScopeOption: String, CaseIterable, Sendable, Equatable, Hashable {
    case thisWindow
    case allWindowsOfApp
    case matchingTitle
}

/// Immutable snapshot of the targeted window & current rule resolution passed to `WindowBehaviorPopoverController`.
public struct WindowBehaviorTargetContext: Sendable, Equatable {
    public let windowID: WindowID
    public let title: String
    public let bundleIdentifier: String?
    public let appName: String?
    public let inspection: WindowBehaviorInspection

    public init(
        windowID: WindowID,
        title: String,
        bundleIdentifier: String?,
        appName: String?,
        inspection: WindowBehaviorInspection
    ) {
        self.windowID = windowID
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.inspection = inspection
    }

    public var displayAppName: String {
        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return appName
        }
        if let bundleIdentifier, !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return bundleIdentifier.split(separator: ".").last.map(String.init) ?? bundleIdentifier
        }
        return L10n.string("window_behavior.unknown_app", fallback: "Application")
    }

    public var displayWindowTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return String(format: L10n.string("common.window_number", fallback: "Window #%u"), windowID.rawValue)
    }
}

/// Key-capable floating `LiquidGlassPanel` for `WindowBehaviorPopover` supporting CJK IME `TextField` input.
@MainActor
public final class WindowBehaviorPopoverPanel: LiquidGlassPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public var hasActiveMarkedText: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
}

private struct WindowBehaviorPanelBox: @unchecked Sendable {
    let panel: WindowBehaviorPopoverPanel
}

private struct WindowBehaviorMonitorBox: @unchecked Sendable {
    let monitor: Any
}

private final class WindowBehaviorTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: WindowBehaviorPanelBox?
        var monitors: [WindowBehaviorMonitorBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: WindowBehaviorPopoverPanel?) {
        lock.withLock { $0.panel = panel.map(WindowBehaviorPanelBox.init(panel:)) }
    }

    func setMonitors(_ monitors: [Any]) -> [WindowBehaviorMonitorBox] {
        let wrapped = monitors.map(WindowBehaviorMonitorBox.init(monitor:))
        return lock.withLock { state in
            let prev = state.monitors
            state.monitors = wrapped
            return prev
        }
    }

    func takeAll() -> (panel: WindowBehaviorPanelBox?, monitors: [WindowBehaviorMonitorBox]) {
        lock.withLock { state in
            let res = (state.panel, state.monitors)
            state = State()
            return res
        }
    }

    static func removeMonitors(_ boxes: [WindowBehaviorMonitorBox]) {
        guard !boxes.isEmpty else { return }
        if Thread.isMainThread {
            for box in boxes {
                NSEvent.removeMonitor(box.monitor)
            }
        } else {
            Task { @MainActor in
                for box in boxes {
                    NSEvent.removeMonitor(box.monitor)
                }
            }
        }
    }
}

private struct WindowBehaviorPopoverRootView: View {
    let presentationID: UUID
    let content: WindowBehaviorPopoverView

    var body: some View {
        content.id(presentationID)
    }
}

/// Coordinates the floating `Window Behavior` popover (#18) anchored near cursor/window across
/// Snap Wheel, Tab context menus, StagesBar, and MenuBar entry points.
@MainActor
@Observable
public final class WindowBehaviorPopoverController {
    public private(set) var isShowing: Bool = false
    public private(set) var activeContext: WindowBehaviorTargetContext?
    public private(set) var activePanel: WindowBehaviorPopoverPanel?
    public private(set) var popoverFrame: CGRect = .zero
    public private(set) var activePresentationID: UUID = UUID()

    @ObservationIgnored
    public var onApplySessionBehavior: ((WindowID, WindowBehaviorModeRecord) -> Void)?
    @ObservationIgnored
    public var onSavePersistentRule: ((WindowBehaviorRuleRecord, WindowID?) -> Void)?
    @ObservationIgnored
    public var onDeletePersistentRule: ((UUID, WindowID?) -> Void)?
    @ObservationIgnored
    public var onManageAllRules: (() -> Void)?

    @ObservationIgnored
    private let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private weak var activeHostingView: FirstMouseHostingView<WindowBehaviorPopoverRootView>?
    @ObservationIgnored
    private var activeLanguage: AppLanguage = .system
    @ObservationIgnored
    private let resources = WindowBehaviorTeardownResources()

    public static let defaultSize = CGSize(width: 344, height: 320)

    public init(
        topologyProvider: any DisplayTopologyProviding,
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.topologyProvider = topologyProvider
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        let captured = resources.takeAll()
        WindowBehaviorTeardownResources.removeMonitors(captured.monitors)
        if let boxed = captured.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    boxed.panel.detachContentAndClose()
                    activePanel = nil
                    activeHostingView = nil
                    activeContext = nil
                }
            } else {
                Task { @MainActor in
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    public func show(
        context: WindowBehaviorTargetContext,
        anchorAppKitPoint: CGPoint? = nil,
        monitor: MonitorSnapshot? = nil,
        language: AppLanguage = .system
    ) {
        let monitors = topologyProvider.connectedMonitors()
        let rawAnchor = anchorAppKitPoint ?? NSEvent.mouseLocation
        let resolvedMonitor = monitor
            ?? monitors.first(where: { $0.appKitFrame.contains(rawAnchor) })
            ?? monitors.first(where: \.isMain)
            ?? monitors.first

        let visibleFrame = resolvedMonitor?.appKitVisibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let originAnchor: CGPoint
        if rawAnchor.x.isFinite && rawAnchor.y.isFinite && visibleFrame.contains(rawAnchor) {
            originAnchor = rawAnchor
        } else {
            originAnchor = CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
        }

        let desired = CGRect(
            x: originAnchor.x - Self.defaultSize.width * 0.5,
            y: originAnchor.y - Self.defaultSize.height * 0.5,
            width: Self.defaultSize.width,
            height: Self.defaultSize.height
        )
        let clamped = LayoutGeometry.clampRect(desired, within: visibleFrame)

        let presentationID = UUID()
        activeContext = context
        activeLanguage = language
        activePresentationID = presentationID
        popoverFrame = clamped
        isShowing = true

        let rootView = makeHostedRootView(
            context: context,
            language: language,
            presentationID: presentationID
        )

        let panel: WindowBehaviorPopoverPanel
        if let existing = activePanel {
            panel = existing
            panel.setFrame(clamped, display: orderPanelsOnScreen)
            if let existingHosting = activeHostingView {
                existingHosting.rootView = rootView
            } else {
                let hosting = FirstMouseHostingView(rootView: rootView)
                hosting.sizingOptions = []
                panel.setGlassContent(hosting)
                activeHostingView = hosting
            }
        } else {
            let created = WindowBehaviorPopoverPanel(
                contentRect: clamped,
                styleMask: [.borderless],
                cornerRadius: 14,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.becomesKeyOnlyIfNeeded = false
            created.level = .popUpMenu
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = FirstMouseHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.setGlassContent(hosting)
            activePanel = created
            activeHostingView = hosting
            resources.setPanel(created)
            panel = created
        }

        if orderPanelsOnScreen {
            installMonitors()
            panel.orderFrontRegardless()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    public func updateContext(_ context: WindowBehaviorTargetContext) {
        guard isShowing else { return }
        let presentationID = UUID()
        activeContext = context
        activePresentationID = presentationID
        activeHostingView?.rootView = makeHostedRootView(
            context: context,
            language: activeLanguage,
            presentationID: presentationID
        )
    }

    private func makeHostedRootView(
        context: WindowBehaviorTargetContext,
        language: AppLanguage,
        presentationID: UUID
    ) -> WindowBehaviorPopoverRootView {
        WindowBehaviorPopoverRootView(
            presentationID: presentationID,
            content: WindowBehaviorPopoverView(
                context: context,
                language: language,
                onApplySession: { [weak self] windowID, mode in
                    self?.onApplySessionBehavior?(windowID, mode)
                },
                onSaveRule: { [weak self] rule, windowID in
                    self?.onSavePersistentRule?(rule, windowID)
                },
                onDeleteRule: { [weak self] ruleID, windowID in
                    self?.onDeletePersistentRule?(ruleID, windowID)
                },
                onManageAllRules: { [weak self] in
                    self?.dismiss()
                    self?.onManageAllRules?()
                },
                onDismiss: { [weak self] in
                    self?.dismiss()
                }
            )
        )
    }

    public func dismiss() {
        guard isShowing || activePanel != nil else { return }
        isShowing = false
        activeContext = nil
        let old = resources.setMonitors([])
        WindowBehaviorTeardownResources.removeMonitors(old)
        if let panel = activePanel {
            activePanel = nil
            activeHostingView = nil
            resources.setPanel(nil)
            panel.detachContentAndClose()
        }
    }

    public func teardown() {
        dismiss()
    }

    private func installMonitors() {
        let prev = resources.setMonitors([])
        WindowBehaviorTeardownResources.removeMonitors(prev)

        var monitors: [Any] = []
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown],
            handler: { [weak self] event in
                guard let self, self.isShowing else { return event }
                if event.type == .keyDown, event.keyCode == 53 {
                    if self.activePanel?.hasActiveMarkedText == true {
                        return event
                    }
                    self.dismiss()
                    return nil
                }
                if (event.type == .leftMouseDown || event.type == .rightMouseDown),
                   let panel = self.activePanel,
                   event.window !== panel,
                   !Self.isAuxiliaryMenuOrIMEWindow(event.window),
                   !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismiss()
                }
                return event
            }
        ) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown],
            handler: { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.isShowing, let panel = self.activePanel else { return }
                        if !panel.frame.contains(NSEvent.mouseLocation) {
                            self.dismiss()
                        }
                    }
                }
            }
        ) {
            monitors.append(global)
        }
        let replaced = resources.setMonitors(monitors)
        WindowBehaviorTeardownResources.removeMonitors(replaced)
    }

    private static func isAuxiliaryMenuOrIMEWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
            return true
        }
        let className = String(describing: type(of: window))
        return className.contains("Menu")
            || className.contains("InputMethod")
            || className.contains("Candidate")
    }
}

public struct WindowBehaviorPopoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let context: WindowBehaviorTargetContext
    public let language: AppLanguage
    public let onApplySession: @MainActor (WindowID, WindowBehaviorModeRecord) -> Void
    public let onSaveRule: @MainActor (WindowBehaviorRuleRecord, WindowID?) -> Void
    public let onDeleteRule: @MainActor (UUID, WindowID?) -> Void
    public let onManageAllRules: @MainActor () -> Void
    public let onDismiss: @MainActor () -> Void

    @State private var selectedMode: WindowBehaviorModeRecord
    @State private var selectedScope: WindowBehaviorScopeOption
    @State private var titleMatchKind: WindowTitleMatchKindRecord
    @State private var titlePattern: String

    public init(
        context: WindowBehaviorTargetContext,
        language: AppLanguage = .system,
        onApplySession: @escaping @MainActor (WindowID, WindowBehaviorModeRecord) -> Void,
        onSaveRule: @escaping @MainActor (WindowBehaviorRuleRecord, WindowID?) -> Void,
        onDeleteRule: @escaping @MainActor (UUID, WindowID?) -> Void,
        onManageAllRules: @escaping @MainActor () -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.context = context
        self.language = language
        self.onApplySession = onApplySession
        self.onSaveRule = onSaveRule
        self.onDeleteRule = onDeleteRule
        self.onManageAllRules = onManageAllRules
        self.onDismiss = onDismiss

        let matchedRule = context.inspection.matchedRule
        _selectedMode = State(initialValue: context.inspection.effectiveMode)
        if let matchedRule, context.inspection.runtimeOverride == nil {
            _selectedScope = State(initialValue: matchedRule.titleMatchKind == .any ? .allWindowsOfApp : .matchingTitle)
            _titleMatchKind = State(initialValue: matchedRule.titleMatchKind == .any ? .contains : matchedRule.titleMatchKind)
            _titlePattern = State(initialValue: matchedRule.titlePattern.isEmpty ? context.title : matchedRule.titlePattern)
        } else {
            _selectedScope = State(initialValue: .thisWindow)
            _titleMatchKind = State(initialValue: .contains)
            _titlePattern = State(initialValue: context.title)
        }
    }

    private var isRegexValid: Bool {
        guard selectedScope == .matchingTitle, titleMatchKind == .regex else { return true }
        let trimmed = titlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return (try? NSRegularExpression(pattern: trimmed)) != nil
    }

    private var canSavePersistentRule: Bool {
        guard let bid = context.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bid.isEmpty else {
            return false
        }
        if selectedScope == .matchingTitle {
            let trimmed = titlePattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if titleMatchKind == .exact {
                return !titlePattern.isEmpty
            }
            if trimmed.isEmpty { return false }
            return isRegexValid
        }
        return true
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.primaryAccent(for: colorScheme))
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("window_behavior.title", language: language))
                        .font(.headline)
                    Text("\(context.displayAppName) — \(context.displayWindowTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(
                            minWidth: ObsidianTheme.iconButtonMinHitSize,
                            minHeight: ObsidianTheme.iconButtonMinHitSize
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("common.close", language: language))
                .compactHoverTooltip(L10n.string("common.close", language: language), placement: .bottom)
            }

            Divider()

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("window_behavior.mode_label", language: language))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $selectedMode) {
                    Text(L10n.string("window_behavior.mode.automatic", language: language))
                        .tag(WindowBehaviorModeRecord.automatic)
                    Text(L10n.string("window_behavior.mode.manage_in_layout", language: language))
                        .tag(WindowBehaviorModeRecord.manageInLayout)
                    Text(L10n.string("window_behavior.mode.keep_floating", language: language))
                        .tag(WindowBehaviorModeRecord.keepFloating)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: selectedMode) { _, newValue in
                    if selectedScope == .thisWindow {
                        onApplySession(context.windowID, newValue)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.string("window_behavior.scope_label", language: language))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $selectedScope) {
                    Text(L10n.string("window_behavior.scope.this_window", language: language))
                        .tag(WindowBehaviorScopeOption.thisWindow)
                    Text(
                        String(
                            format: L10n.string("window_behavior.scope.all_windows_format", language: language),
                            context.displayAppName
                        )
                    )
                    .tag(WindowBehaviorScopeOption.allWindowsOfApp)
                    Text(L10n.string("window_behavior.scope.matching_title", language: language))
                        .tag(WindowBehaviorScopeOption.matchingTitle)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if selectedScope == .matchingTitle {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Picker("", selection: $titleMatchKind) {
                            Text(L10n.string("window_behavior.match.contains", language: language))
                                .tag(WindowTitleMatchKindRecord.contains)
                            Text(L10n.string("window_behavior.match.exact", language: language))
                                .tag(WindowTitleMatchKindRecord.exact)
                            Text(L10n.string("window_behavior.match.regex", language: language))
                                .tag(WindowTitleMatchKindRecord.regex)
                        }
                        .labelsHidden()
                        .frame(width: 112)

                        TextField(
                            L10n.string("window_behavior.title_pattern_placeholder", language: language),
                            text: $titlePattern
                        )
                        .textFieldStyle(.roundedBorder)
                    }
                    if titleMatchKind == .regex && !isRegexValid {
                        Text(L10n.string("window_behavior.invalid_regex", language: language))
                            .font(.caption2)
                            .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button(L10n.string("window_behavior.manage_all_rules", language: language)) {
                    onManageAllRules()
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                if selectedScope != .thisWindow {
                    if selectedMode == .automatic, let matchedRule = context.inspection.matchedRule {
                        Button(L10n.string("common.delete", language: language), role: .destructive) {
                            onDeleteRule(matchedRule.id, context.windowID)
                            onDismiss()
                        }
                        .controlSize(.small)
                    } else {
                        Button(L10n.string("window_behavior.save_rule", language: language)) {
                            saveRuleAndDismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canSavePersistentRule || selectedMode == .automatic)
                    }
                } else {
                    Button(L10n.string("common.done", language: language)) {
                        onApplySession(context.windowID, selectedMode)
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func saveRuleAndDismiss() {
        guard let bundleID = context.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty,
              selectedMode != .automatic else {
            return
        }
        let matchKind: WindowTitleMatchKindRecord = selectedScope == .allWindowsOfApp ? .any : titleMatchKind
        let pattern = selectedScope == .allWindowsOfApp ? "" : titlePattern
        let existingID: UUID? = {
            if let existing = context.inspection.matchedRule,
               existing.appBundleID.caseInsensitiveCompare(bundleID) == .orderedSame,
               existing.titleMatchKind == matchKind,
               existing.titlePattern == pattern {
                return existing.id
            }
            return nil
        }()
        let rule = WindowBehaviorRuleRecord(
            id: existingID ?? UUID(),
            appBundleID: bundleID,
            appName: context.appName,
            titleMatchKind: matchKind,
            titlePattern: pattern,
            behavior: selectedMode,
            isEnabled: true
        )
        onSaveRule(rule, context.windowID)
        onDismiss()
    }
}
