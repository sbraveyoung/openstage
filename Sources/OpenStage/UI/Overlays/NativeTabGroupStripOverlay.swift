import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

/// View model for a floating `NativeTabGroupStripOverlay` attached to a `NativeTabGroup` (P2-4).
public struct NativeTabGroupStripModel: Identifiable, Sendable, Equatable {
    public var id: UUID { groupID }
    public let groupID: UUID
    public let cgStripFrame: CGRect
    public let appKitStripFrame: CGRect
    public let cgGroupFrame: CGRect
    public let windowIDs: [WindowID]
    public let titlesByWindowID: [WindowID: String]
    public let activeWindowID: WindowID?
    public let splitPairs: [NativeTabSplitPair]
    public let notificationBadgesByWindowID: [WindowID: String]
    public let language: AppLanguage

    public init(
        groupID: UUID,
        cgStripFrame: CGRect,
        appKitStripFrame: CGRect,
        cgGroupFrame: CGRect = .zero,
        windowIDs: [WindowID],
        titlesByWindowID: [WindowID: String],
        activeWindowID: WindowID?,
        splitPairs: [NativeTabSplitPair] = [],
        notificationBadgesByWindowID: [WindowID: String] = [:],
        language: AppLanguage = .english
    ) {
        self.groupID = groupID
        self.cgStripFrame = cgStripFrame
        self.appKitStripFrame = appKitStripFrame
        self.cgGroupFrame = cgGroupFrame
        self.windowIDs = windowIDs
        self.titlesByWindowID = titlesByWindowID
        self.activeWindowID = activeWindowID
        self.splitPairs = splitPairs
        self.notificationBadgesByWindowID = notificationBadgesByWindowID
        self.language = language
    }

    public func splitPair(containing windowID: WindowID) -> NativeTabSplitPair? {
        splitPairs.first(where: { $0.leftWindowID == windowID || $0.rightWindowID == windowID })
    }
}

/// SwiftUI view for a floating Native-mode tab group strip supporting tab switching, `⌘`-click multi-select Split View, tear-off, and in-group split.
public struct NativeTabGroupStripOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let model: NativeTabGroupStripModel
    public let onSelectTab: @MainActor (UUID, WindowID) -> Void
    public let onSplitGroup: @MainActor (UUID) -> Void
    public let onDetachTab: @MainActor (UUID, WindowID) -> Void
    public let onDragGroupEnded: (@MainActor (UUID, CGSize) -> Void)?
    public let onSplitTabs: (@MainActor (UUID, WindowID, WindowID) -> Void)?
    public let onEvenOutSplitPair: (@MainActor (UUID, UUID) -> Void)?
    public let onCloseSplitPair: (@MainActor (UUID, UUID) -> Void)?
    public let onWindowBehavior: (@MainActor (WindowID) -> Void)?

    @State private var cmdSelectedWindowIDs: [WindowID] = []

    public init(
        model: NativeTabGroupStripModel,
        onSelectTab: @escaping @MainActor (UUID, WindowID) -> Void,
        onSplitGroup: @escaping @MainActor (UUID) -> Void,
        onDetachTab: @escaping @MainActor (UUID, WindowID) -> Void,
        onDragGroupEnded: (@MainActor (UUID, CGSize) -> Void)? = nil,
        onSplitTabs: (@MainActor (UUID, WindowID, WindowID) -> Void)? = nil,
        onEvenOutSplitPair: (@MainActor (UUID, UUID) -> Void)? = nil,
        onCloseSplitPair: (@MainActor (UUID, UUID) -> Void)? = nil,
        onWindowBehavior: (@MainActor (WindowID) -> Void)? = nil
    ) {
        self.model = model
        self.onSelectTab = onSelectTab
        self.onSplitGroup = onSplitGroup
        self.onDetachTab = onDetachTab
        self.onDragGroupEnded = onDragGroupEnded
        self.onSplitTabs = onSplitTabs
        self.onEvenOutSplitPair = onEvenOutSplitPair
        self.onCloseSplitPair = onCloseSplitPair
        self.onWindowBehavior = onWindowBehavior
    }

    public var body: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.windowIDs, id: \.self) { wid in
                        let isActive = wid == model.activeWindowID
                        let isCmdSelected = cmdSelectedWindowIDs.contains(wid)
                        let activePair = model.splitPair(containing: wid)
                        HStack(spacing: 4) {
                            Button {
                                if NSEvent.modifierFlags.contains(.command), onSplitTabs != nil {
                                    toggleCmdSelection(wid)
                                } else {
                                    cmdSelectedWindowIDs.removeAll()
                                    onSelectTab(model.groupID, wid)
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    if activePair != nil {
                                        Image(systemName: "rectangle.split.2x1")
                                            .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    if let badge = model.notificationBadgesByWindowID[wid], !badge.isEmpty {
                                        Circle()
                                            .fill(ObsidianTheme.notificationDotRed)
                                            .frame(width: 6.5, height: 6.5)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(Color.black.opacity(0.35), lineWidth: 0.75)
                                            )
                                    }
                                    Text(
                                        model.titlesByWindowID[wid]
                                            ?? String(format: L10n.string("common.window_number", language: model.language), wid.rawValue)
                                    )
                                    .font(.caption.weight(isActive ? .semibold : .regular))
                                    .lineLimit(1)
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                onDetachTab(model.groupID, wid)
                            } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("overlay.preset_tab.detach_help", language: model.language))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isCmdSelected
                                        ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.36)
                                        : (isActive ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.24) : Color.primary.opacity(0.08))
                                )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(isCmdSelected ? ObsidianTheme.primaryAccent(for: colorScheme) : Color.clear, lineWidth: 1)
                        )
                        .contextMenu {
                            if let onSplitTabs {
                                let others = model.windowIDs.filter { $0 != wid }
                                if !others.isEmpty {
                                    Menu(L10n.string("overlay.native_tab.split_view_with", language: model.language)) {
                                        ForEach(others, id: \.self) { other in
                                            Button(
                                                model.titlesByWindowID[other]
                                                    ?? String(format: L10n.string("common.window_number", language: model.language), other.rawValue)
                                            ) {
                                                onSplitTabs(model.groupID, wid, other)
                                            }
                                        }
                                    }
                                }
                            }
                            if let pair = activePair {
                                if let onEvenOutSplitPair {
                                    Button(L10n.string("overlay.native_tab.even_out_split", language: model.language)) {
                                        onEvenOutSplitPair(model.groupID, pair.id)
                                    }
                                }
                                if let onCloseSplitPair {
                                    Button(L10n.string("overlay.native_tab.close_split_view", language: model.language)) {
                                        onCloseSplitPair(model.groupID, pair.id)
                                    }
                                }
                            }
                            Divider()
                            if let onWindowBehavior {
                                Button(L10n.string("window_behavior.menu_item", language: model.language)) {
                                    onWindowBehavior(wid)
                                }
                            }
                            Button(L10n.string("overlay.preset_tab.detach_help", language: model.language)) {
                                onDetachTab(model.groupID, wid)
                            }
                        }
                    }
                }
            }
            if cmdSelectedWindowIDs.count == 2, let onSplitTabs {
                Button {
                    let first = cmdSelectedWindowIDs[0]
                    let second = cmdSelectedWindowIDs[1]
                    cmdSelectedWindowIDs.removeAll()
                    onSplitTabs(model.groupID, first, second)
                } label: {
                    Text(L10n.string("overlay.native_tab.open_in_split_view", language: model.language))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            Color.clear
                .frame(minWidth: 16, maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onEnded { value in
                            onDragGroupEnded?(model.groupID, value.translation)
                        }
                )
            Button {
                onSplitGroup(model.groupID)
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("overlay.native_tab.split_help", language: model.language))
            .compactHoverTooltip(
                L10n.string("overlay.native_tab.split_help", language: model.language),
                placement: .bottom
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func toggleCmdSelection(_ wid: WindowID) {
        if let idx = cmdSelectedWindowIDs.firstIndex(of: wid) {
            cmdSelectedWindowIDs.remove(at: idx)
        } else {
            if cmdSelectedWindowIDs.count >= 2 {
                cmdSelectedWindowIDs.removeFirst()
            }
            cmdSelectedWindowIDs.append(wid)
        }
    }
}

/// Draggable live divider rendered between paired NativeStack split windows (#14).
private struct NativeSplitDividerView: View {
    @Environment(\.colorScheme) private var colorScheme
    let isHovered: Bool
    let isDragging: Bool

    var body: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill((isHovered || isDragging) ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.9) : Color.primary.opacity(0.35))
                .frame(width: 4, height: 42)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// AppKit mouse-tracking surface for `NativeSplitDividerView` using screen-space coordinates (`window.convertPoint(toScreen:)`)
/// so moving the divider `NSWindow` on every resize tick never causes a feedback loop (R2-B).
@MainActor
private final class NativeSplitDividerInteractionView: NSView {
    private var groupID: UUID
    private var pairID: UUID
    private var groupWidth: CGFloat
    private var language: AppLanguage
    private var onResizeDelta: @MainActor (UUID, UUID, CGFloat) -> Void
    private var onResizeEnded: @MainActor (UUID, UUID, CGFloat?) -> Void
    private var onEvenOut: @MainActor (UUID, UUID) -> Void
    private var onCloseSplit: @MainActor (UUID, UUID) -> Void

    private let hostingView: FirstMouseHostingView<NativeSplitDividerView>
    private var trackingArea: NSTrackingArea?
    private var dragStartScreenX: CGFloat?
    private var didEmitDragDelta: Bool = false
    private var isHovered: Bool = false
    private var isDragging: Bool = false

    init(
        groupID: UUID,
        pairID: UUID,
        groupWidth: CGFloat,
        language: AppLanguage,
        onResizeDelta: @escaping @MainActor (UUID, UUID, CGFloat) -> Void,
        onResizeEnded: @escaping @MainActor (UUID, UUID, CGFloat?) -> Void,
        onEvenOut: @escaping @MainActor (UUID, UUID) -> Void,
        onCloseSplit: @escaping @MainActor (UUID, UUID) -> Void
    ) {
        self.groupID = groupID
        self.pairID = pairID
        self.groupWidth = groupWidth
        self.language = language
        self.onResizeDelta = onResizeDelta
        self.onResizeEnded = onResizeEnded
        self.onEvenOut = onEvenOut
        self.onCloseSplit = onCloseSplit
        let hosting = FirstMouseHostingView(rootView: NativeSplitDividerView(isHovered: false, isDragging: false))
        hosting.sizingOptions = []
        self.hostingView = hosting
        super.init(frame: .zero)
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = bounds
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        groupID: UUID,
        pairID: UUID,
        groupWidth: CGFloat,
        language: AppLanguage,
        onResizeDelta: @escaping @MainActor (UUID, UUID, CGFloat) -> Void,
        onResizeEnded: @escaping @MainActor (UUID, UUID, CGFloat?) -> Void,
        onEvenOut: @escaping @MainActor (UUID, UUID) -> Void,
        onCloseSplit: @escaping @MainActor (UUID, UUID) -> Void
    ) {
        self.groupID = groupID
        self.pairID = pairID
        self.groupWidth = groupWidth
        self.language = language
        self.onResizeDelta = onResizeDelta
        self.onResizeEnded = onResizeEnded
        self.onEvenOut = onEvenOut
        self.onCloseSplit = onCloseSplit
        refreshVisual()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = superview != nil ? convert(point, from: superview) : point
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshVisual()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshVisual()
    }

    override func mouseDown(with event: NSEvent) {
        guard event.buttonNumber == 0 else {
            super.mouseDown(with: event)
            return
        }
        dragStartScreenX = screenX(for: event)
        didEmitDragDelta = false
        isDragging = true
        refreshVisual()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX = dragStartScreenX else {
            super.mouseDragged(with: event)
            return
        }
        let currentX = screenX(for: event)
        let delta = (currentX - startX) / max(200, groupWidth)
        didEmitDragDelta = true
        onResizeDelta(groupID, pairID, delta)
    }

    override func mouseUp(with event: NSEvent) {
        guard let startX = dragStartScreenX else {
            super.mouseUp(with: event)
            return
        }
        let currentX = screenX(for: event)
        let delta = (currentX - startX) / max(200, groupWidth)
        let shouldCommit = didEmitDragDelta || abs(currentX - startX) >= 1.0
        dragStartScreenX = nil
        didEmitDragDelta = false
        isDragging = false
        refreshVisual()
        onResizeEnded(groupID, pairID, shouldCommit ? delta : nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let evenItem = NSMenuItem(
            title: L10n.string("overlay.native_tab.even_out_split", language: language),
            action: #selector(handleEvenOutMenuItem(_:)),
            keyEquivalent: ""
        )
        evenItem.target = self
        menu.addItem(evenItem)

        let closeItem = NSMenuItem(
            title: L10n.string("overlay.native_tab.close_split_view", language: language),
            action: #selector(handleCloseSplitMenuItem(_:)),
            keyEquivalent: ""
        )
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc
    private func handleEvenOutMenuItem(_ sender: Any?) {
        onEvenOut(groupID, pairID)
    }

    @objc
    private func handleCloseSplitMenuItem(_ sender: Any?) {
        onCloseSplit(groupID, pairID)
    }

    private func screenX(for event: NSEvent) -> CGFloat {
        if let win = event.window ?? self.window {
            return win.convertPoint(toScreen: event.locationInWindow).x
        }
        return NSEvent.mouseLocation.x
    }

    private func refreshVisual() {
        hostingView.rootView = NativeSplitDividerView(isHovered: isHovered, isDragging: isDragging)
    }
}

/// Manages floating tab strip panels and live split-view dividers for `NativeTabGroupController` groups (P2-4, #14).
@MainActor
@Observable
public final class NativeTabGroupStripOverlayController {
    public private(set) var activeModels: [UUID: NativeTabGroupStripModel] = [:]
    public var isShowing: Bool { !activeModels.isEmpty }
    @ObservationIgnored
    public var activePanels: [UUID: LiquidGlassPanel] { panels }
    @ObservationIgnored
    public private(set) var splitDividerPanels: [UUID: LiquidGlassPanel] = [:]

    public var onSelectTab: (@MainActor (UUID, WindowID) -> Void)?
    public var onSplitGroup: (@MainActor (UUID) -> Void)?
    public var onDetachTab: (@MainActor (UUID, WindowID) -> Void)?
    public var onDragGroupEnded: (@MainActor (UUID, CGSize) -> Void)?
    public var onSplitTabs: (@MainActor (UUID, WindowID, WindowID) -> Void)?
    public var onResizeSplitPair: (@MainActor (UUID, UUID, CGFloat) -> Void)?
    public var onResizeSplitPairEnded: (@MainActor (UUID, UUID) -> Void)?
    public var onEvenOutSplitPair: (@MainActor (UUID, UUID) -> Void)?
    public var onCloseSplitPair: (@MainActor (UUID, UUID) -> Void)?
    public var onWindowBehavior: (@MainActor (WindowID) -> Void)?
    public var language: AppLanguage = .english

    @ObservationIgnored
    private var panels: [UUID: LiquidGlassPanel] = [:]
    @ObservationIgnored
    private var hostingViews: [UUID: FirstMouseHostingView<NativeTabGroupStripOverlayView>] = [:]
    @ObservationIgnored
    private var splitDividerViews: [UUID: NativeSplitDividerInteractionView] = [:]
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

    public func sync(
        groups: [NativeTabGroup],
        windowTitles: [WindowID: String],
        primaryDisplayHeight: CGFloat,
        stripHeight: CGFloat = 28,
        windowNotificationBadges: [WindowID: String] = [:]
    ) {
        let validIDs = Set(groups.filter { $0.windowIDs.count >= 2 }.map(\.id))
        for (gid, panel) in panels where !validIDs.contains(gid) {
            panel.detachContentAndClose()
            panels.removeValue(forKey: gid)
            hostingViews.removeValue(forKey: gid)
            activeModels.removeValue(forKey: gid)
        }

        var validSplitPairIDs: Set<UUID> = []

        for group in groups where group.windowIDs.count >= 2 {
            let stripCG = CGRect(
                x: group.frame.minX,
                y: max(0, group.frame.minY - stripHeight - 2),
                width: max(180, group.frame.width),
                height: stripHeight
            )
            let appKitFrame = SafeAreaCalculator.toAppKitCoordinates(
                stripCG,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let model = NativeTabGroupStripModel(
                groupID: group.id,
                cgStripFrame: stripCG,
                appKitStripFrame: appKitFrame,
                cgGroupFrame: group.frame,
                windowIDs: group.windowIDs,
                titlesByWindowID: windowTitles,
                activeWindowID: group.activeWindowID,
                splitPairs: group.splitPairs,
                notificationBadgesByWindowID: windowNotificationBadges,
                language: language
            )
            let previousModel = activeModels[group.id]
            activeModels[group.id] = model
            let view = NativeTabGroupStripOverlayView(
                model: model,
                onSelectTab: { [weak self] gid, wid in self?.onSelectTab?(gid, wid) },
                onSplitGroup: { [weak self] gid in self?.onSplitGroup?(gid) },
                onDetachTab: { [weak self] gid, wid in self?.onDetachTab?(gid, wid) },
                onDragGroupEnded: { [weak self] gid, delta in self?.onDragGroupEnded?(gid, delta) },
                onSplitTabs: { [weak self] gid, a, b in self?.onSplitTabs?(gid, a, b) },
                onEvenOutSplitPair: { [weak self] gid, pid in self?.onEvenOutSplitPair?(gid, pid) },
                onCloseSplitPair: { [weak self] gid, pid in self?.onCloseSplitPair?(gid, pid) },
                onWindowBehavior: { [weak self] wid in self?.onWindowBehavior?(wid) }
            )
            if let existing = panels[group.id] {
                if previousModel != model || hostingViews[group.id] == nil {
                    existing.setFrame(appKitFrame, display: orderPanelsOnScreen)
                    if let existingHosting = hostingViews[group.id] {
                        existingHosting.rootView = view
                    } else {
                        let hosting = FirstMouseHostingView(rootView: view)
                        hosting.sizingOptions = []
                        existing.setGlassContent(hosting)
                        hostingViews[group.id] = hosting
                    }
                }
                if orderPanelsOnScreen {
                    existing.orderFrontRegardless()
                }
            } else {
                let created = LiquidGlassPanel(
                    contentRect: appKitFrame,
                    cornerRadius: 10,
                    glassStyle: .regular,
                    forceVisualEffectFallback: forceVisualEffectFallback
                )
                created.isReleasedWhenClosed = false
                created.ignoresMouseEvents = false
                created.level = NSWindow.Level.floating
                created.collectionBehavior = NSWindow.CollectionBehavior([.ignoresCycle, .transient])
                let hosting = FirstMouseHostingView(rootView: view)
                hosting.sizingOptions = []
                created.setGlassContent(hosting)
                panels[group.id] = created
                hostingViews[group.id] = hosting
                if orderPanelsOnScreen {
                    created.orderFrontRegardless()
                }
            }

            if let active = group.activeWindowID,
               let activePair = group.splitPairs.first(where: { $0.leftWindowID == active || $0.rightWindowID == active }) {
                validSplitPairIDs.insert(activePair.id)
                let dividerX = group.frame.minX + group.frame.width * CGFloat(activePair.ratio)
                let dividerCG = CGRect(
                    x: dividerX - 6,
                    y: group.frame.minY + 12,
                    width: 12,
                    height: max(60, group.frame.height - 24)
                )
                let dividerAppKit = SafeAreaCalculator.toAppKitCoordinates(
                    dividerCG,
                    primaryDisplayHeight: primaryDisplayHeight
                )
                let onResizeDelta: @MainActor (UUID, UUID, CGFloat) -> Void = { [weak self] gid, pid, delta in
                    self?.onResizeSplitPair?(gid, pid, delta)
                }
                let onResizeEnded: @MainActor (UUID, UUID, CGFloat?) -> Void = { [weak self] gid, pid, delta in
                    if let delta {
                        self?.onResizeSplitPair?(gid, pid, delta)
                    }
                    self?.onResizeSplitPairEnded?(gid, pid)
                }
                let onEvenOut: @MainActor (UUID, UUID) -> Void = { [weak self] gid, pid in
                    self?.onEvenOutSplitPair?(gid, pid)
                }
                let onCloseSplit: @MainActor (UUID, UUID) -> Void = { [weak self] gid, pid in
                    self?.onCloseSplitPair?(gid, pid)
                }
                if let existingDiv = splitDividerPanels[activePair.id] {
                    existingDiv.setFrame(dividerAppKit, display: orderPanelsOnScreen)
                    if let existingView = splitDividerViews[activePair.id] {
                        existingView.configure(
                            groupID: group.id,
                            pairID: activePair.id,
                            groupWidth: group.frame.width,
                            language: language,
                            onResizeDelta: onResizeDelta,
                            onResizeEnded: onResizeEnded,
                            onEvenOut: onEvenOut,
                            onCloseSplit: onCloseSplit
                        )
                    } else {
                        let divView = NativeSplitDividerInteractionView(
                            groupID: group.id,
                            pairID: activePair.id,
                            groupWidth: group.frame.width,
                            language: language,
                            onResizeDelta: onResizeDelta,
                            onResizeEnded: onResizeEnded,
                            onEvenOut: onEvenOut,
                            onCloseSplit: onCloseSplit
                        )
                        existingDiv.setGlassContent(divView)
                        splitDividerViews[activePair.id] = divView
                    }
                    existingDiv.layoutIfNeeded()
                    if orderPanelsOnScreen {
                        existingDiv.orderFrontRegardless()
                    }
                } else {
                    let divPanel = LiquidGlassPanel(
                        contentRect: dividerAppKit,
                        cornerRadius: 6,
                        glassStyle: .clear,
                        forceVisualEffectFallback: forceVisualEffectFallback
                    )
                    divPanel.isReleasedWhenClosed = false
                    divPanel.ignoresMouseEvents = false
                    divPanel.level = NSWindow.Level.floating
                    divPanel.collectionBehavior = NSWindow.CollectionBehavior([.ignoresCycle, .transient])
                    let divView = NativeSplitDividerInteractionView(
                        groupID: group.id,
                        pairID: activePair.id,
                        groupWidth: group.frame.width,
                        language: language,
                        onResizeDelta: onResizeDelta,
                        onResizeEnded: onResizeEnded,
                        onEvenOut: onEvenOut,
                        onCloseSplit: onCloseSplit
                    )
                    divPanel.setGlassContent(divView)
                    divPanel.layoutIfNeeded()
                    splitDividerPanels[activePair.id] = divPanel
                    splitDividerViews[activePair.id] = divView
                    if orderPanelsOnScreen {
                        divPanel.orderFrontRegardless()
                    }
                }
            }
        }

        for (pid, divPanel) in splitDividerPanels where !validSplitPairIDs.contains(pid) {
            divPanel.detachContentAndClose()
            splitDividerPanels.removeValue(forKey: pid)
            splitDividerViews.removeValue(forKey: pid)
        }
    }

    public func dismiss() {
        for panel in panels.values {
            panel.detachContentAndClose()
        }
        panels.removeAll()
        hostingViews.removeAll()
        for divPanel in splitDividerPanels.values {
            divPanel.detachContentAndClose()
        }
        splitDividerPanels.removeAll()
        splitDividerViews.removeAll()
        activeModels.removeAll()
    }

    public func teardown() {
        dismiss()
    }
}
