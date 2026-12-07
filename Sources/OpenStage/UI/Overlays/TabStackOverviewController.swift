import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import os
import SwiftUI

private struct OverviewPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private struct OverviewMonitorBox: @unchecked Sendable {
    let monitor: Any
}

private final class OverviewTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: OverviewPanelBox?
        var thumbnailTask: Task<Void, Never>?
        var localMonitor: OverviewMonitorBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.panel = panel.map(OverviewPanelBox.init(panel:)) }
    }

    func setThumbnailTask(_ task: Task<Void, Never>?) {
        let prev = lock.withLock { state -> Task<Void, Never>? in
            let old = state.thumbnailTask
            state.thumbnailTask = task
            return old
        }
        prev?.cancel()
    }

    func setLocalMonitor(_ monitor: Any?) {
        let boxed = monitor.map(OverviewMonitorBox.init(monitor:))
        let prev = lock.withLock { state -> OverviewMonitorBox? in
            let old = state.localMonitor
            state.localMonitor = boxed
            return old
        }
        if let prev {
            NSEvent.removeMonitor(prev.monitor)
        }
    }

    func takeAll() -> (panel: OverviewPanelBox?, thumbnailTask: Task<Void, Never>?, localMonitor: OverviewMonitorBox?) {
        lock.withLock { state in
            let captured = (state.panel, state.thumbnailTask, state.localMonitor)
            state = State()
            return captured
        }
    }
}

/// Observable view model backing `TabStackOverviewView`.
@MainActor
@Observable
public final class TabStackOverviewViewModel {
    public internal(set) var snapshots: [TabStackOverviewDisplaySnapshot] = []
    public internal(set) var selectedDisplayKey: String?
    public internal(set) var preferThumbnails: Bool = true
    public internal(set) var hasScreenRecordingPermission: Bool = true
    public internal(set) var thumbnails: [WindowID: CGImage] = [:]
    public internal(set) var hoveredWindowIDByPaneID: [UUID: WindowID] = [:]
    public internal(set) var keyboardFocusedWindowID: WindowID?
    public var language: AppLanguage = .system
    public internal(set) var openedByMissionControl: Bool = false

    public init() {}

    public var selectedSnapshot: TabStackOverviewDisplaySnapshot? {
        if let selectedDisplayKey,
           let matched = snapshots.first(where: { $0.displayKey == selectedDisplayKey }) {
            return matched
        }
        return snapshots.first
    }
}

/// Full-screen proportional TabStack virtual-app overview (`TabStackOverview`).
@MainActor
public final class TabStackOverviewController {
    public let viewModel = TabStackOverviewViewModel()
    public let thumbnailCache = TabStackOverviewThumbnailCache(maxEntries: 28)

    public private(set) var isShowing: Bool = false
    public private(set) var openedByMissionControl: Bool = false
    internal private(set) var activePanel: LiquidGlassPanel?

    public var onWillShow: (@MainActor () -> Void)?
    public var onDidDismiss: (@MainActor () -> Void)?
    public var onSelectWindow: (@MainActor (_ windowID: WindowID, _ paneID: UUID, _ stageID: StageID, _ displayKey: String, _ wasMissionControl: Bool) -> Void)?
    public var onTogglePreferThumbnails: (@MainActor (_ preferThumbnails: Bool) -> Void)?
    public var onRequestScreenRecordingPermission: (@MainActor () -> Void)?
    public var onSwitchCurrentStageToTabStack: (@MainActor () -> Void)?
    public var onDismissRequested: (@MainActor (_ exitMissionControl: Bool) -> Void)?

    private let thumbnailProvider: (any WindowThumbnailProviding)?
    private let permissionCheck: @Sendable () -> Bool
    private let orderPanelsOnScreen: Bool
    private let forceVisualEffectFallback: Bool
    private let resources = OverviewTeardownResources()
    private let isShowingMirror = OSAllocatedUnfairLock<Bool>(initialState: false)
    private var presentationGeneration: UInt64 = 0

    public init(
        thumbnailProvider: (any WindowThumbnailProviding)?,
        permissionCheck: @escaping @Sendable () -> Bool = { true },
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.thumbnailProvider = thumbnailProvider
        self.permissionCheck = permissionCheck
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
    }

    deinit {
        let taken = resources.takeAll()
        taken.thumbnailTask?.cancel()
        if let monitorBox = taken.localMonitor {
            if Thread.isMainThread {
                NSEvent.removeMonitor(monitorBox.monitor)
            } else {
                Task { @MainActor in
                    NSEvent.removeMonitor(monitorBox.monitor)
                }
            }
        }
        if let panelBox = taken.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    panelBox.panel.detachContentAndClose()
                }
            } else {
                Task { @MainActor in
                    panelBox.panel.detachContentAndClose()
                }
            }
        }
    }

    public func show(
        snapshots: [TabStackOverviewDisplaySnapshot],
        preferredDisplayKey: String? = nil,
        preferThumbnails: Bool = true,
        openedByMissionControl: Bool = false
    ) {
        guard !snapshots.isEmpty else {
            dismiss()
            return
        }

        presentationGeneration &+= 1
        let activeGeneration = presentationGeneration
        onWillShow?()

        let resolvedDisplayKey: String = {
            if let preferredDisplayKey,
               snapshots.contains(where: { $0.displayKey == preferredDisplayKey }) {
                return preferredDisplayKey
            }
            return snapshots.first(where: { $0.isTabbedMode && $0.totalWindowCount > 0 })?.displayKey
                ?? snapshots[0].displayKey
        }()

        let hasPermission = permissionCheck()
        self.openedByMissionControl = openedByMissionControl
        self.isShowing = true
        self.isShowingMirror.withLock { $0 = true }

        viewModel.snapshots = snapshots
        viewModel.selectedDisplayKey = resolvedDisplayKey
        viewModel.preferThumbnails = preferThumbnails
        viewModel.hasScreenRecordingPermission = hasPermission
        viewModel.openedByMissionControl = openedByMissionControl
        viewModel.hoveredWindowIDByPaneID.removeAll()

        if let currentSnap = viewModel.selectedSnapshot {
            let preferredFocus = currentSnap.panes.compactMap { $0.activeWindowID ?? $0.tabs.first?.windowID }.first
                ?? currentSnap.floatingWindows.first?.windowID
            viewModel.keyboardFocusedWindowID = preferredFocus
        } else {
            viewModel.keyboardFocusedWindowID = nil
        }

        seedThumbnailsFromMemoryCache(for: viewModel.selectedSnapshot)
        presentPanel(for: viewModel.selectedSnapshot)
        installLocalKeyMonitorIfNeeded()
        loadThumbnailsAsync(for: viewModel.selectedSnapshot, generation: activeGeneration, hasPermission: hasPermission)
    }

    public func selectDisplay(key: String) {
        guard viewModel.snapshots.contains(where: { $0.displayKey == key }) else { return }
        presentationGeneration &+= 1
        let activeGeneration = presentationGeneration
        viewModel.selectedDisplayKey = key
        viewModel.hoveredWindowIDByPaneID.removeAll()
        if let snap = viewModel.selectedSnapshot {
            viewModel.keyboardFocusedWindowID = snap.panes.compactMap { $0.activeWindowID ?? $0.tabs.first?.windowID }.first
                ?? snap.floatingWindows.first?.windowID
            seedThumbnailsFromMemoryCache(for: snap)
            presentPanel(for: snap)
            loadThumbnailsAsync(
                for: snap,
                generation: activeGeneration,
                hasPermission: viewModel.hasScreenRecordingPermission
            )
        }
    }

    public func setHoveredWindow(_ windowID: WindowID?, inPane paneID: UUID) {
        if let windowID {
            viewModel.hoveredWindowIDByPaneID[paneID] = windowID
            viewModel.keyboardFocusedWindowID = windowID
        } else {
            viewModel.hoveredWindowIDByPaneID.removeValue(forKey: paneID)
        }
    }

    public func setPreferThumbnails(_ prefer: Bool) {
        guard viewModel.preferThumbnails != prefer else { return }
        viewModel.preferThumbnails = prefer
        onTogglePreferThumbnails?(prefer)
        if prefer {
            presentationGeneration &+= 1
            let activeGeneration = presentationGeneration
            let hasPermission = permissionCheck()
            viewModel.hasScreenRecordingPermission = hasPermission
            seedThumbnailsFromMemoryCache(for: viewModel.selectedSnapshot)
            loadThumbnailsAsync(for: viewModel.selectedSnapshot, generation: activeGeneration, hasPermission: hasPermission)
        }
    }

    public func updateNotificationBadges(_ badgesByWindowID: [WindowID: String]) {
        guard isShowing else { return }
        viewModel.snapshots = viewModel.snapshots.map { $0.updatingBadges(badgesByWindowID) }
    }

    public func dismiss() {
        let wasActive = isShowing || activePanel != nil
        presentationGeneration &+= 1
        isShowing = false
        openedByMissionControl = false
        isShowingMirror.withLock { $0 = false }
        resources.setThumbnailTask(nil)
        resources.setLocalMonitor(nil)

        viewModel.openedByMissionControl = false
        viewModel.hoveredWindowIDByPaneID.removeAll()
        viewModel.keyboardFocusedWindowID = nil

        if let panel = activePanel {
            activePanel = nil
            resources.setPanel(nil)
            panel.detachContentAndClose()
        }
        if wasActive {
            onDidDismiss?()
        }
    }

    public func teardown() {
        dismiss()
        thumbnailCache.removeAll()
        viewModel.snapshots.removeAll()
        viewModel.thumbnails.removeAll()
    }

    public nonisolated func handleEventTapSnapshot(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        guard isShowingMirror.withLock({ $0 }),
              snapshot.kind == .keyDown else {
            return .passThrough
        }

        switch snapshot.keyCode {
        case 53: // Esc
            isShowingMirror.withLock { $0 = false }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.requestDismiss(exitMissionControlIfNeeded: self?.openedByMissionControl ?? false)
                }
            }
            return .consume
        case 36, 76: // Return / Keypad Enter
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.activateFocusedTab()
                }
            }
            return .consume
        case 48: // Tab
            let delta = snapshot.modifiers.contains(.shift) ? -1 : 1
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.moveKeyboardFocus(delta: delta)
                }
            }
            return .consume
        case 123, 126: // Left / Up
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.moveKeyboardFocus(delta: -1)
                }
            }
            return .consume
        case 124, 125: // Right / Down
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.moveKeyboardFocus(delta: 1)
                }
            }
            return .consume
        default:
            return .passThrough
        }
    }

    // MARK: - Actions

    internal func requestDismiss(exitMissionControlIfNeeded: Bool) {
        if let onDismissRequested {
            onDismissRequested(exitMissionControlIfNeeded)
        } else {
            dismiss()
        }
    }

    internal func moveKeyboardFocus(delta: Int) {
        guard isShowing, let snapshot = viewModel.selectedSnapshot else { return }
        guard let nextID = TabStackOverviewGeometry.nextFocusTarget(
            in: snapshot.panes,
            floatingWindows: snapshot.floatingWindows,
            current: viewModel.keyboardFocusedWindowID,
            delta: delta
        ) else {
            return
        }
        viewModel.keyboardFocusedWindowID = nextID
        if let owningPane = snapshot.panes.first(where: { $0.tabs.contains(where: { $0.windowID == nextID }) }) {
            viewModel.hoveredWindowIDByPaneID.removeValue(forKey: TabStackOverviewDefaults.floatingPaneID)
            viewModel.hoveredWindowIDByPaneID[owningPane.paneID] = nextID
        } else if snapshot.floatingWindows.contains(where: { $0.windowID == nextID }) {
            viewModel.hoveredWindowIDByPaneID[TabStackOverviewDefaults.floatingPaneID] = nextID
        }
    }

    internal func activateFocusedTab() {
        guard isShowing, let snapshot = viewModel.selectedSnapshot else { return }
        if let focusedID = viewModel.keyboardFocusedWindowID {
            if let pane = snapshot.panes.first(where: { $0.tabs.contains(where: { $0.windowID == focusedID }) }) {
                activateTab(focusedID, inPane: pane.paneID, snapshot: snapshot)
                return
            }
            if snapshot.floatingWindows.contains(where: { $0.windowID == focusedID }) {
                activateTab(focusedID, inPane: TabStackOverviewDefaults.floatingPaneID, snapshot: snapshot)
                return
            }
        }
        if let firstPane = snapshot.panes.first(where: { !$0.tabs.isEmpty }),
           let firstTab = firstPane.tabs.first(where: { $0.windowID == firstPane.activeWindowID }) ?? firstPane.tabs.first {
            activateTab(firstTab.windowID, inPane: firstPane.paneID, snapshot: snapshot)
            return
        }
        if let firstFloating = snapshot.floatingWindows.first {
            activateTab(firstFloating.windowID, inPane: TabStackOverviewDefaults.floatingPaneID, snapshot: snapshot)
        }
    }

    internal func activateTab(_ windowID: WindowID, inPane paneID: UUID, snapshot: TabStackOverviewDisplaySnapshot) {
        let wasMC = openedByMissionControl
        if let onSelectWindow {
            onSelectWindow(windowID, paneID, snapshot.stageID, snapshot.displayKey, wasMC)
        } else {
            dismiss()
        }
    }

    // MARK: - Panels & Thumbnails

    private func seedThumbnailsFromMemoryCache(for snapshot: TabStackOverviewDisplaySnapshot?) {
        var initial: [WindowID: CGImage] = [:]
        if let snapshot {
            for pane in snapshot.panes {
                for tab in pane.tabs {
                    if let cached = thumbnailCache.image(for: tab.windowID) {
                        initial[tab.windowID] = cached
                    }
                }
            }
            for item in snapshot.floatingWindows {
                if let cached = thumbnailCache.image(for: item.windowID) {
                    initial[item.windowID] = cached
                }
            }
        }
        viewModel.thumbnails = initial
    }

    private func resolvedCapturePixelSize(for snapshot: TabStackOverviewDisplaySnapshot) -> CGSize {
        let backingScale = NSScreen.screens.first(where: { screen in
            let intersection = screen.frame.intersection(snapshot.appKitFrame)
            return !intersection.isNull && intersection.width > 1 && intersection.height > 1
        })?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        return TabStackOverviewDefaults.resolvedThumbnailMaxPixelSize(
            forDisplayFrame: snapshot.appKitFrame,
            backingScaleFactor: backingScale
        )
    }

    private func loadThumbnailsAsync(
        for snapshot: TabStackOverviewDisplaySnapshot?,
        generation: UInt64,
        hasPermission: Bool
    ) {
        guard let snapshot, let provider = thumbnailProvider else {
            resources.setThumbnailTask(nil)
            return
        }
        let targetTabs = snapshot.panes.flatMap(\.tabs) + snapshot.floatingWindows
        guard !targetTabs.isEmpty else {
            resources.setThumbnailTask(nil)
            return
        }

        let maxPixelSize = resolvedCapturePixelSize(for: snapshot)
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            var loaded = self.viewModel.thumbnails

            for tab in targetTabs {
                guard !Task.isCancelled, self.presentationGeneration == generation else { return }
                if loaded[tab.windowID] == nil,
                   let stale = await provider.staleCachedThumbnail(windowID: tab.windowID, maxSize: maxPixelSize) {
                    self.thumbnailCache.store(stale, for: tab.windowID)
                    loaded[tab.windowID] = stale
                }
            }
            guard !Task.isCancelled, self.presentationGeneration == generation else { return }
            self.viewModel.thumbnails = loaded

            guard hasPermission else { return }

            // Capture any missing thumbnail immediately, and refresh visible windows whose cached preview
            // is substantially below the Retina target resolution (never discarding cached hidden tabs).
            let tabsToCapture = targetTabs.filter { tab in
                guard let existing = loaded[tab.windowID] else { return true }
                return !tab.isHidden && TabStackOverviewDefaults.needsHighResUpgrade(existing, targetMaxSize: maxPixelSize)
            }
            for chunkStart in stride(from: 0, to: tabsToCapture.count, by: 4) {
                let chunkEnd = min(tabsToCapture.count, chunkStart + 4)
                let slice = Array(tabsToCapture[chunkStart..<chunkEnd])
                let results = await withTaskGroup(of: (WindowID, CGImage?).self) { group in
                    for tab in slice {
                        group.addTask {
                            guard !Task.isCancelled else { return (tab.windowID, nil) }
                            let captured = await provider.captureThumbnail(windowID: tab.windowID, maxSize: maxPixelSize)
                            return (tab.windowID, captured)
                        }
                    }
                    var collected: [(WindowID, CGImage?)] = []
                    for await pair in group {
                        collected.append(pair)
                    }
                    return collected
                }
                guard !Task.isCancelled, self.presentationGeneration == generation else { return }
                var changed = false
                for (wid, img) in results {
                    guard let img else { continue }
                    if let existing = loaded[wid],
                       img.width < existing.width && img.height < existing.height {
                        continue
                    }
                    self.thumbnailCache.store(img, for: wid)
                    loaded[wid] = img
                    changed = true
                }
                if changed {
                    self.viewModel.thumbnails = loaded
                }
            }
        }
        resources.setThumbnailTask(task)
    }

    private func presentPanel(for snapshot: TabStackOverviewDisplaySnapshot?) {
        let frame = snapshot?.appKitFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        if let existing = activePanel {
            existing.setFrame(frame, display: orderPanelsOnScreen)
            if orderPanelsOnScreen {
                existing.alphaValue = 1.0
                existing.orderFrontRegardless()
            }
            return
        }

        let panel = LiquidGlassPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            cornerRadius: 0,
            glassStyle: .hud,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        panel.hasShadow = false
        panel.ignoresMouseEvents = false

        let rootView = TabStackOverviewView(
            viewModel: viewModel,
            onSelectTab: { [weak self] windowID, paneID, snap in
                self?.activateTab(windowID, inPane: paneID, snapshot: snap)
            },
            onHoverTab: { [weak self] windowID, paneID in
                self?.setHoveredWindow(windowID, inPane: paneID)
            },
            onSelectDisplay: { [weak self] displayKey in
                self?.selectDisplay(key: displayKey)
            },
            onTogglePreferThumbnails: { [weak self] prefer in
                self?.setPreferThumbnails(prefer)
            },
            onRequestScreenRecording: { [weak self] in
                self?.onRequestScreenRecordingPermission?()
            },
            onSwitchStageToTabStack: { [weak self] in
                self?.onSwitchCurrentStageToTabStack?()
            },
            onDismiss: { [weak self] in
                self?.requestDismiss(exitMissionControlIfNeeded: self?.openedByMissionControl ?? false)
            }
        )
        .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)

        panel.setSwiftUIContent(rootView)
        resources.setPanel(panel)
        activePanel = panel
        if orderPanelsOnScreen {
            panel.orderFrontRegardless()
        }
    }

    private func installLocalKeyMonitorIfNeeded() {
        guard orderPanelsOnScreen else { return }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isShowing else { return event }
            switch event.keyCode {
            case 53:
                self.requestDismiss(exitMissionControlIfNeeded: self.openedByMissionControl)
                return nil
            case 36, 76:
                self.activateFocusedTab()
                return nil
            case 48:
                let delta = event.modifierFlags.contains(.shift) ? -1 : 1
                self.moveKeyboardFocus(delta: delta)
                return nil
            case 123, 126:
                self.moveKeyboardFocus(delta: -1)
                return nil
            case 124, 125:
                self.moveKeyboardFocus(delta: 1)
                return nil
            default:
                return event
            }
        }
        resources.setLocalMonitor(monitor)
    }
}

// MARK: - SwiftUI Views

private struct TabStackOverviewView: View {
    @Bindable var viewModel: TabStackOverviewViewModel
    let onSelectTab: (WindowID, UUID, TabStackOverviewDisplaySnapshot) -> Void
    let onHoverTab: (WindowID?, UUID) -> Void
    let onSelectDisplay: (String) -> Void
    let onTogglePreferThumbnails: (Bool) -> Void
    let onRequestScreenRecording: () -> Void
    let onSwitchStageToTabStack: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var language: AppLanguage {
        viewModel.language
    }

    var body: some View {
        let snapshot = viewModel.selectedSnapshot
        ZStack {
            ObsidianTheme.panelBackground(for: colorScheme, opacity: colorScheme == .dark ? 0.86 : 0.88)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: 14) {
                topBar(snapshot: snapshot)

                if let snapshot, snapshot.isTabbedMode, snapshot.totalWindowCount > 0 {
                    let hasPaneTabs = snapshot.panes.contains { !$0.tabs.isEmpty }
                    if !snapshot.panes.isEmpty && (hasPaneTabs || snapshot.floatingWindows.isEmpty) {
                        proportionalPaneCanvas(snapshot: snapshot)
                    }
                    if !snapshot.floatingWindows.isEmpty {
                        floatingWindowsTray(
                            snapshot: snapshot,
                            expanded: !hasPaneTabs
                        )
                    }
                } else {
                    emptyStateCard(snapshot: snapshot)
                }

                footerHintsBar
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func topBar(snapshot: TabStackOverviewDisplaySnapshot?) -> some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.3.group.fill")
                    .font(.system(size: ObsidianTheme.hudSubtitleFontSize, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))

                Text(snapshot?.stageName ?? L10n.string("tabstack.overview.title", language: language, fallback: "TabStack Overview"))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    .lineLimit(1)

                if let snapshot, snapshot.isTabbedMode {
                    GlassStatusBadge(snapshot.presetName, tone: .info, compact: true)
                    Text(
                        String(
                            format: L10n.string("tabstack.overview.stats_format", language: language, fallback: "%d panes · %d apps"),
                            snapshot.panes.count,
                            snapshot.totalWindowCount
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)

                    if !snapshot.floatingWindows.isEmpty {
                        GlassStatusBadge(
                            String(
                                format: L10n.string("tabstack.overview.floating.count_format", language: language, fallback: "%d floating"),
                                snapshot.floatingWindows.count
                            ),
                            tone: .neutral,
                            compact: true
                        )
                    }

                    if snapshot.totalUnreadBadgeCount > 0 {
                        Text(
                            String(
                                format: L10n.string("tabstack.overview.unread_total_format", language: language, fallback: "%d unread"),
                                snapshot.totalUnreadBadgeCount
                            )
                        )
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(ObsidianTheme.notificationDotRed, in: Capsule())
                        .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius, padding: 0, isInteractive: false)

            if viewModel.snapshots.count > 1 {
                HStack(spacing: 4) {
                    ForEach(viewModel.snapshots) { item in
                        let isSelected = item.displayKey == snapshot?.displayKey
                        Button {
                            onSelectDisplay(item.displayKey)
                        } label: {
                            Text(item.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? ObsidianTheme.onPrimary(for: colorScheme) : ObsidianTheme.secondaryText(for: colorScheme))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                        .fill(isSelected ? accent : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.displayName)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                        .fill(ObsidianTheme.wellBackground(for: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                        )
                )
            }

            Spacer(minLength: 8)

            Button {
                onTogglePreferThumbnails(!viewModel.preferThumbnails)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.preferThumbnails ? "photo.on.rectangle" : "app.badge")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                    Text(
                        L10n.string(
                            viewModel.preferThumbnails ? "tabstack.overview.toggle.thumbnails" : "tabstack.overview.toggle.icons",
                            language: language,
                            fallback: viewModel.preferThumbnails ? "Thumbnails" : "Icon Mode"
                        )
                    )
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                }
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius, padding: 0, isInteractive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                L10n.string(
                    viewModel.preferThumbnails ? "tabstack.overview.toggle.thumbnails" : "tabstack.overview.toggle.icons",
                    language: language,
                    fallback: "Toggle Preview Mode"
                )
            )

            if !viewModel.hasScreenRecordingPermission && viewModel.preferThumbnails {
                Button {
                    onRequestScreenRecording()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                        Text(L10n.string("tabstack.overview.permission.missing", language: language, fallback: "Grant Screen Recording"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassCard(
                        cornerRadius: ObsidianTheme.cardCornerRadius,
                        padding: 0,
                        tint: ObsidianTheme.warning(for: colorScheme),
                        isInteractive: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("tabstack.overview.permission.missing", language: language, fallback: "Grant Screen Recording"))
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .bold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                    .glassCard(cornerRadius: 14, padding: 0, isInteractive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("tabstack.overview.close", language: language, fallback: "Close Overview"))
        }
    }

    @ViewBuilder
    private func proportionalPaneCanvas(snapshot: TabStackOverviewDisplaySnapshot) -> some View {
        GeometryReader { proxy in
            let gutter: CGFloat = 14
            let width = max(120, proxy.size.width)
            let height = max(120, proxy.size.height)

            ZStack(alignment: .topLeading) {
                ForEach(snapshot.panes) { pane in
                    let rect = pane.normalizedRect
                    let cardW = max(160, rect.width * width - gutter)
                    let cardH = max(160, rect.height * height - gutter)
                    let centerX = rect.minX * width + (rect.width * width) / 2.0
                    let centerY = rect.minY * height + (rect.height * height) / 2.0

                    OverviewPaneCardView(
                        pane: pane,
                        snapshot: snapshot,
                        cardWidth: cardW,
                        hoveredWindowID: viewModel.hoveredWindowIDByPaneID[pane.paneID],
                        keyboardFocusedWindowID: viewModel.keyboardFocusedWindowID,
                        preferThumbnails: viewModel.preferThumbnails,
                        thumbnails: viewModel.thumbnails,
                        language: language,
                        reduceMotion: reduceMotion,
                        onSelectTab: { wid in
                            onSelectTab(wid, pane.paneID, snapshot)
                        },
                        onHoverTab: { wid in
                            onHoverTab(wid, pane.paneID)
                        }
                    )
                    .frame(width: cardW, height: cardH)
                    .position(x: centerX, y: centerY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func floatingWindowsTray(
        snapshot: TabStackOverviewDisplaySnapshot,
        expanded: Bool
    ) -> some View {
        let floatingPaneID = TabStackOverviewDefaults.floatingPaneID
        let hoveredFloatingID = viewModel.hoveredWindowIDByPaneID[floatingPaneID]
        let isTrayHighlighted = hoveredFloatingID != nil
            || snapshot.floatingWindows.contains(where: { $0.windowID == viewModel.keyboardFocusedWindowID })
        let cardWidth: CGFloat = expanded ? 280 : 216
        let cardHeight: CGFloat = expanded ? 186 : 124

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))

                Text(L10n.string("tabstack.overview.floating.title", language: language, fallback: "Floating Windows"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                    .lineLimit(1)

                GlassStatusBadge(
                    "\(snapshot.floatingWindows.count)",
                    tone: isTrayHighlighted ? .info : .neutral,
                    compact: true
                )

                Spacer(minLength: 4)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(snapshot.floatingWindows) { item in
                        let isHighlighted = (hoveredFloatingID == item.windowID)
                            || (viewModel.keyboardFocusedWindowID == item.windowID)
                        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
                        let displayLabel = TabStackOverviewController.floatingCardDisplayLabel(for: item)
                        Button {
                            onSelectTab(item.windowID, floatingPaneID, snapshot)
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                    .fill(ObsidianTheme.wellBackground(for: colorScheme))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                            .strokeBorder(
                                                isHighlighted
                                                    ? accent.opacity(0.9)
                                                    : ObsidianTheme.border(for: colorScheme),
                                                lineWidth: isHighlighted ? ObsidianTheme.activeBorderWidth : ObsidianTheme.borderWidth
                                            )
                                    )

                                if viewModel.preferThumbnails,
                                   let cgImage = viewModel.thumbnails[item.windowID] {
                                    Image(decorative: cgImage, scale: 1.0)
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(contentMode: .fit)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous))
                                        .padding(4)
                                } else {
                                    VStack(spacing: 6) {
                                        TabStackOverviewAppIconView(
                                            bundleIdentifier: item.bundleIdentifier,
                                            pid: item.pid,
                                            size: expanded ? 44 : 34,
                                            dimmed: item.isHidden
                                        )
                                        Text(
                                            L10n.string(
                                                item.isHidden ? "tabstack.overview.card.hidden_hint" : "tabstack.overview.floating.hint",
                                                language: language,
                                                fallback: item.isHidden ? "Hidden" : "Floating · Click to focus"
                                            )
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                        .lineLimit(1)
                                    }
                                    .padding(.bottom, 22)
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                HStack(spacing: 5) {
                                    if item.isFocused {
                                        Circle()
                                            .fill(accent)
                                            .frame(width: 6, height: 6)
                                    }
                                    TabStackOverviewAppIconView(
                                        bundleIdentifier: item.bundleIdentifier,
                                        pid: item.pid,
                                        size: 14,
                                        dimmed: item.isHidden
                                    )
                                    Text(displayLabel)
                                        .font(.caption.weight(isHighlighted || item.isFocused ? .semibold : .medium))
                                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    if let badge = item.notificationBadgeLabel, !badge.isEmpty {
                                        TabStackNotificationBadgePill(badge, compact: true)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.90),
                                    in: RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                )
                                .padding(6)
                            }
                            .frame(width: cardWidth, height: cardHeight)
                            .contentShape(RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .overlay {
                            OverviewFirstMouseClickOverlay(
                                onClick: {
                                    onSelectTab(item.windowID, floatingPaneID, snapshot)
                                },
                                onHover: { hovering in
                                    if hovering {
                                        onHoverTab(item.windowID, floatingPaneID)
                                    } else if hoveredFloatingID == item.windowID {
                                        onHoverTab(nil, floatingPaneID)
                                    }
                                }
                            )
                        }
                        .accessibilityLabel(displayLabel)
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(height: cardHeight + 4)
        }
        .glassCard(
            cornerRadius: ObsidianTheme.panelCornerRadius,
            padding: 10,
            tint: isTrayHighlighted ? ObsidianTheme.primaryAccent(for: colorScheme) : nil,
            isSelected: isTrayHighlighted,
            isInteractive: false
        )
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .center)
        .fixedSize(horizontal: false, vertical: !expanded)
        .layoutPriority(1)
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: hoveredFloatingID)
    }

    @ViewBuilder
    private func emptyStateCard(snapshot: TabStackOverviewDisplaySnapshot?) -> some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "rectangle.topthird.inset.filled")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))

                Text(L10n.string("tabstack.overview.empty.title", language: language, fallback: "No TabStack Windows on This Display"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))

                Text(L10n.string("tabstack.overview.empty.subtitle", language: language, fallback: "Switch this stage to TabStack mode to group multiple apps inside stacked panes."))
                    .font(.callout)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)

                HStack(spacing: 10) {
                    if snapshot?.isTabbedMode == false {
                        Button {
                            onSwitchStageToTabStack()
                        } label: {
                            Text(L10n.string("tabstack.overview.empty.switch_to_tabstack", language: language, fallback: "Switch Stage to TabStack"))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    ObsidianTheme.primaryAccent(for: colorScheme),
                                    in: RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("tabstack.overview.empty.switch_to_tabstack", language: language, fallback: "Switch Stage to TabStack"))
                    }

                    Button {
                        onDismiss()
                    } label: {
                        Text(L10n.string("tabstack.overview.close", language: language, fallback: "Close"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius, padding: 0, isInteractive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("tabstack.overview.close", language: language, fallback: "Close"))
                }
                .padding(.top, 4)
            }
            .padding(28)
            .glassCard(cornerRadius: ObsidianTheme.panelCornerRadius, padding: 0, isInteractive: false)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerHintsBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                ObsidianKeycapBadge("← →")
                ObsidianKeycapBadge("⇥")
                Text(L10n.string("tabstack.overview.footer.navigate", language: language, fallback: "Preview Tab"))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
            HStack(spacing: 6) {
                ObsidianKeycapBadge("↩")
                Text(L10n.string("tabstack.overview.footer.activate", language: language, fallback: "Activate App"))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
            HStack(spacing: 6) {
                ObsidianKeycapBadge("⎋")
                Text(L10n.string("tabstack.overview.footer.dismiss", language: language, fallback: "Close Overview"))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glassCard(cornerRadius: ObsidianTheme.cardCornerRadius, padding: 0, isInteractive: false)
    }
}

private struct OverviewPaneCardView: View {
    let pane: TabStackOverviewPaneItem
    let snapshot: TabStackOverviewDisplaySnapshot
    let cardWidth: CGFloat
    let hoveredWindowID: WindowID?
    let keyboardFocusedWindowID: WindowID?
    let preferThumbnails: Bool
    let thumbnails: [WindowID: CGImage]
    let language: AppLanguage
    let reduceMotion: Bool
    let onSelectTab: (WindowID) -> Void
    let onHoverTab: (WindowID?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var displayedTab: TabStackOverviewTabItem? {
        if let hoveredWindowID,
           let matched = pane.tabs.first(where: { $0.windowID == hoveredWindowID }) {
            return matched
        }
        if let keyboardFocusedWindowID,
           let matched = pane.tabs.first(where: { $0.windowID == keyboardFocusedWindowID }) {
            return matched
        }
        if let activeID = pane.activeWindowID,
           let matched = pane.tabs.first(where: { $0.windowID == activeID }) {
            return matched
        }
        return pane.tabs.first
    }

    private var isPaneHighlighted: Bool {
        if hoveredWindowID != nil { return true }
        if let keyboardFocusedWindowID {
            return pane.tabs.contains(where: { $0.windowID == keyboardFocusedWindowID })
        }
        return pane.tabs.contains(where: \.isFocused)
    }

    var body: some View {
        let previewTab = displayedTab
        let isPreviewingHidden = (previewTab?.isHidden == true)
        let cardTint: Color? = isPreviewingHidden
            ? ObsidianTheme.secondaryAccent(for: colorScheme)
            : (isPaneHighlighted ? ObsidianTheme.primaryAccent(for: colorScheme) : nil)

        VStack(alignment: .leading, spacing: 8) {
            paneHeader(previewTab: previewTab, isPreviewingHidden: isPreviewingHidden)

            switch pane.tabBarPlacement {
            case .top:
                horizontalTabStrip
                previewStage(previewTab: previewTab, isPreviewingHidden: isPreviewingHidden)
            case .bottom:
                previewStage(previewTab: previewTab, isPreviewingHidden: isPreviewingHidden)
                horizontalTabStrip
            case .left:
                HStack(alignment: .top, spacing: 10) {
                    verticalTabStrip
                    previewStage(previewTab: previewTab, isPreviewingHidden: isPreviewingHidden)
                }
            case .right:
                HStack(alignment: .top, spacing: 10) {
                    previewStage(previewTab: previewTab, isPreviewingHidden: isPreviewingHidden)
                    verticalTabStrip
                }
            }
        }
        .glassCard(
            cornerRadius: ObsidianTheme.panelCornerRadius,
            padding: 12,
            tint: cardTint,
            isSelected: isPaneHighlighted || isPreviewingHidden,
            isInteractive: false
        )
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: previewTab?.windowID)
    }

    @ViewBuilder
    private func paneHeader(previewTab: TabStackOverviewTabItem?, isPreviewingHidden: Bool) -> some View {
        HStack(spacing: 8) {
            Text(pane.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                .lineLimit(1)

            GlassStatusBadge("\(pane.tabs.count)", tone: isPaneHighlighted ? .info : .neutral, compact: true)

            if pane.unreadCount > 0 {
                TabStackNotificationBadgePill("\(pane.unreadCount)", compact: true)
            }

            Spacer(minLength: 4)

            if let previewTab {
                let badgeText = isPreviewingHidden
                    ? String(
                        format: L10n.string("tabstack.overview.preview.hidden_format", language: language, fallback: "Previewing hidden · %@"),
                        previewTab.appName
                    )
                    : String(
                        format: L10n.string("tabstack.overview.preview.live_format", language: language, fallback: "Showing · %@"),
                        previewTab.appName
                    )
                Text(badgeText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(
                        isPreviewingHidden
                            ? ObsidianTheme.secondaryAccent(for: colorScheme)
                            : ObsidianTheme.accentText(for: colorScheme)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                            .fill(
                                (isPreviewingHidden
                                    ? ObsidianTheme.secondaryAccent(for: colorScheme)
                                    : ObsidianTheme.primaryAccent(for: colorScheme))
                                .opacity(colorScheme == .dark ? 0.16 : 0.10)
                            )
                    )
            }
        }
    }

    @ViewBuilder
    private func previewStage(previewTab: TabStackOverviewTabItem?, isPreviewingHidden: Bool) -> some View {
        Button {
            if let wid = previewTab?.windowID {
                onSelectTab(wid)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                    .fill(ObsidianTheme.wellBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .strokeBorder(
                                isPreviewingHidden
                                    ? ObsidianTheme.secondaryAccent(for: colorScheme).opacity(0.6)
                                    : ObsidianTheme.border(for: colorScheme),
                                lineWidth: ObsidianTheme.borderWidth
                            )
                    )

                if let previewTab,
                   preferThumbnails,
                   let cgImage = thumbnails[previewTab.windowID] {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous))
                        .padding(6)
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 6) {
                                TabStackOverviewAppIconView(
                                    bundleIdentifier: previewTab.bundleIdentifier,
                                    pid: previewTab.pid,
                                    size: 16
                                )
                                Text(previewTab.title.isEmpty ? previewTab.appName : previewTab.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                ObsidianTheme.panelBackground(for: colorScheme, opacity: 0.88),
                                in: RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                            )
                            .padding(10)
                        }
                } else if let previewTab {
                    VStack(spacing: 8) {
                        ZStack(alignment: .topTrailing) {
                            TabStackOverviewAppIconView(
                                bundleIdentifier: previewTab.bundleIdentifier,
                                pid: previewTab.pid,
                                size: 52,
                                dimmed: isPreviewingHidden
                            )
                            if let badge = previewTab.notificationBadgeLabel, !badge.isEmpty {
                                TabStackNotificationBadgePill(badge)
                                    .offset(x: 6, y: -4)
                            }
                        }
                        Text(previewTab.appName)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                        if !previewTab.title.isEmpty && previewTab.title.caseInsensitiveCompare(previewTab.appName) != .orderedSame {
                            Text(previewTab.title)
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 260)
                        }
                        Text(
                            L10n.string(
                                isPreviewingHidden ? "tabstack.overview.card.hidden_hint" : "tabstack.overview.card.active_badge",
                                language: language,
                                fallback: isPreviewingHidden ? "Hidden tab · Click to bring to front" : "Active Window"
                            )
                        )
                        .font(.caption2)
                        .foregroundStyle(
                            isPreviewingHidden
                                ? ObsidianTheme.secondaryAccent(for: colorScheme)
                                : ObsidianTheme.accentText(for: colorScheme)
                        )
                    }
                    .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(previewTab?.appName ?? pane.title)
    }

    private var verticalRailWidth: CGFloat {
        min(164, max(96, cardWidth * 0.24))
    }

    private var horizontalTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(pane.tabs) { tab in
                    tabStripChip(tab, vertical: false)
                }
            }
            .padding(.vertical, 1)
        }
        .frame(height: 34)
    }

    private var verticalTabStrip: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(pane.tabs) { tab in
                    tabStripChip(tab, vertical: true)
                }
            }
            .padding(.horizontal, 1)
        }
        .frame(width: verticalRailWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func tabStripChip(_ tab: TabStackOverviewTabItem, vertical: Bool) -> some View {
        let isSelectedPreview = (displayedTab?.windowID == tab.windowID)
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        Button {
            onSelectTab(tab.windowID)
        } label: {
            HStack(spacing: 6) {
                if tab.isActiveInPane {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                }
                TabStackOverviewAppIconView(
                    bundleIdentifier: tab.bundleIdentifier,
                    pid: tab.pid,
                    size: 16,
                    dimmed: tab.isHidden
                )
                Text(tab.appName)
                    .font(.caption.weight(tab.isActiveInPane || isSelectedPreview ? .semibold : .medium))
                    .foregroundStyle(
                        tab.isHidden && !isSelectedPreview
                            ? ObsidianTheme.secondaryText(for: colorScheme)
                            : ObsidianTheme.primaryText(for: colorScheme)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: !vertical, vertical: false)

                if vertical {
                    Spacer(minLength: 2)
                }

                if let badge = tab.notificationBadgeLabel, !badge.isEmpty {
                    TabStackNotificationBadgePill(badge, compact: true)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: vertical ? .infinity : nil, minHeight: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .fill(
                        isSelectedPreview
                            ? ObsidianTheme.elevatedBackground(for: colorScheme)
                            : ObsidianTheme.wellBackground(for: colorScheme)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                            .strokeBorder(
                                isSelectedPreview
                                    ? accent.opacity(0.85)
                                    : (tab.isHidden ? ObsidianTheme.border(for: colorScheme).opacity(0.75) : ObsidianTheme.border(for: colorScheme)),
                                lineWidth: isSelectedPreview ? ObsidianTheme.activeBorderWidth : ObsidianTheme.borderWidth
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay {
            OverviewFirstMouseClickOverlay(
                onClick: {
                    onSelectTab(tab.windowID)
                },
                onHover: { hovering in
                    if hovering {
                        onHoverTab(tab.windowID)
                    } else if hoveredWindowID == tab.windowID {
                        onHoverTab(nil)
                    }
                }
            )
        }
        .fixedSize(horizontal: !vertical, vertical: false)
        .accessibilityLabel(tab.appName)
    }
}

extension TabStackOverviewController {
    /// Prefers a distinct window title (e.g. a mini-program name like `"知识星球"`) over its host app name (`"微信"`).
    internal static func floatingCardDisplayLabel(for item: TabStackOverviewTabItem) -> String {
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty,
           trimmedTitle.caseInsensitiveCompare(item.appName) != .orderedSame {
            return trimmedTitle
        }
        return item.appName
    }
}

/// Captures first-mouse left clicks and hover events inside SwiftUI `ScrollView` subtrees hosted in
/// non-activating floating panels (e.g. `TabStackOverview` above Mission Control), where AppKit's
/// default `NSScrollView` / `NSClipView` returns `acceptsFirstMouse(for:) == false` and drops clicks.
@MainActor
private struct OverviewFirstMouseClickOverlay: NSViewRepresentable {
    let onClick: () -> Void
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> OverviewFirstMouseClickNSView {
        let view = OverviewFirstMouseClickNSView(frame: .zero)
        view.onClick = onClick
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: OverviewFirstMouseClickNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onHover = onHover
    }
}

@MainActor
internal final class OverviewFirstMouseClickNSView: NSView {
    static let maxClickDragDistance: CGFloat = 8.0
    static let releaseHitSlop: CGFloat = 4.0

    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    private var mouseDownLocation: NSPoint?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let current = NSApp?.currentEvent {
            switch current.type {
            case .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel:
                return nil
            case .leftMouseDown where current.modifierFlags.contains(.control):
                return nil
            default:
                break
            }
        }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            mouseDownLocation = nil
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        mouseDownLocation = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) >= Self.maxClickDragDistance {
            mouseDownLocation = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        mouseDownLocation = nil
        let end = convert(event.locationInWindow, from: nil)
        let expanded = bounds.insetBy(dx: -Self.releaseHitSlop, dy: -Self.releaseHitSlop)
        guard expanded.contains(end),
              hypot(end.x - start.x, end.y - start.y) < Self.maxClickDragDistance else {
            return
        }
        onClick?()
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
    }
}
