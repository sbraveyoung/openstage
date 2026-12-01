import AppKit
import os
import SwiftUI

/// Preferred edge placement for `CompactHoverTooltipController` relative to the hovered control.
public enum CompactTooltipPlacement: Sendable, Equatable {
    case auto
    case top
    case bottom
    case leading
    case trailing
}

/// Lightweight, non-activating, click-through (`ignoresMouseEvents = true`) tooltip presenter
/// that tightly wraps tooltip labels around text instead of using oversized macOS `NSPopover` cards.
@MainActor
public final class CompactHoverTooltipController {
    public static let shared = CompactHoverTooltipController()

    public var orderPanelsOnScreen: Bool
    public let hoverDelayNanoseconds: UInt64

    public private(set) var isShowing: Bool = false
    public private(set) var currentText: String?
    public private(set) var activePanel: NSPanel?

    private struct EventMonitorBox: @unchecked Sendable {
        let token: Any
    }

    private struct NotificationObserverBox: @unchecked Sendable {
        let observer: NSObjectProtocol
    }

    private struct MonitorState: Sendable {
        var localMouseMonitor: EventMonitorBox?
        var globalMouseMonitor: EventMonitorBox?
        var resignActiveObserver: NotificationObserverBox?
    }

    private var activeOwnerID: UUID?
    private var activePlacement: CompactTooltipPlacement = .auto
    private var activeAnchorScreenRect: CGRect = .zero
    private var showTask: Task<Void, Never>?
    private var hostingView: NSHostingView<CompactTooltipBubbleView>?
    private let monitorLock = OSAllocatedUnfairLock(initialState: MonitorState())

    deinit {
        cleanupAllMonitors()
    }

    public init(
        orderPanelsOnScreen: Bool = true,
        hoverDelayNanoseconds: UInt64 = 200_000_000
    ) {
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.hoverDelayNanoseconds = hoverDelayNanoseconds
    }

    public func scheduleShow(
        ownerID: UUID,
        text: String,
        anchorScreenRect: CGRect,
        placement: CompactTooltipPlacement = .auto
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, anchorScreenRect.width > 0, anchorScreenRect.height > 0 else {
            dismiss(ownerID: ownerID)
            return
        }

        if isShowing, activeOwnerID == ownerID {
            activeAnchorScreenRect = anchorScreenRect
            activePlacement = placement
            presentNow(ownerID: ownerID, text: trimmed, anchorScreenRect: anchorScreenRect, placement: placement)
            return
        }

        showTask?.cancel()
        showTask = nil

        if isShowing, activeOwnerID != ownerID {
            dismiss()
        }

        activeOwnerID = ownerID
        let delay = hoverDelayNanoseconds
        showTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard let self, !Task.isCancelled, self.activeOwnerID == ownerID else { return }
            self.showTask = nil
            self.presentNow(
                ownerID: ownerID,
                text: trimmed,
                anchorScreenRect: anchorScreenRect,
                placement: placement
            )
        }
    }

    public func presentNow(
        ownerID: UUID = UUID(),
        text: String,
        anchorScreenRect: CGRect,
        placement: CompactTooltipPlacement = .auto
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismiss(ownerID: ownerID)
            return
        }

        showTask?.cancel()
        showTask = nil
        activeOwnerID = ownerID
        activeAnchorScreenRect = anchorScreenRect
        activePlacement = placement
        currentText = trimmed
        isShowing = true

        let measured = Self.measuredBubbleSize(for: trimmed)
        let contentWidth = min(
            Self.maxTextWidth,
            max(16, measured.width - Self.horizontalBubblePadding * 2)
        )
        let content = CompactTooltipBubbleView(text: trimmed, contentWidth: contentWidth)
        let host: NSHostingView<CompactTooltipBubbleView>
        if let existingHost = hostingView {
            existingHost.frame = CGRect(origin: .zero, size: CGSize(width: 332, height: 160))
            existingHost.rootView = content
            host = existingHost
        } else {
            let createdHost = NSHostingView(rootView: content)
            createdHost.sizingOptions = []
            createdHost.frame = CGRect(origin: .zero, size: CGSize(width: 332, height: 160))
            hostingView = createdHost
            host = createdHost
        }

        host.invalidateIntrinsicContentSize()
        host.layoutSubtreeIfNeeded()
        let rawFitting = host.fittingSize
        let bubbleSize = CGSize(
            width: min(332, max(measured.width, ceil(rawFitting.width) + 4)),
            height: min(160, max(measured.height, ceil(rawFitting.height) + 2))
        )
        host.frame = CGRect(origin: .zero, size: bubbleSize)

        let screenFrame = Self.resolvedPanelFrame(
            bubbleSize: bubbleSize,
            anchorScreenRect: anchorScreenRect,
            placement: placement
        )

        let panel: NSPanel
        if let existing = activePanel {
            panel = existing
            panel.ignoresMouseEvents = true
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.setFrame(screenFrame, display: true)
        } else {
            let created = NSPanel(
                contentRect: screenFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = true
            created.isFloatingPanel = true
            created.becomesKeyOnlyIfNeeded = true
            created.worksWhenModal = true
            created.level = .statusBar
            created.collectionBehavior = [.ignoresCycle, .transient]
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.contentView = host
            activePanel = created
            panel = created
        }

        installMouseDownMonitorIfNeeded()

        if orderPanelsOnScreen,
           let app = NSApp,
           app.windows.contains(where: \.isVisible) {
            panel.orderFrontRegardless()
        }
    }

    public func dismiss(ownerID: UUID? = nil) {
        if let ownerID, activeOwnerID != nil, activeOwnerID != ownerID {
            return
        }
        showTask?.cancel()
        showTask = nil
        activeOwnerID = nil
        currentText = nil
        isShowing = false
        removeMouseDownMonitor()
        activePanel?.orderOut(nil)
    }

    private func installMouseDownMonitorIfNeeded() {
        let current = monitorLock.withLock {
            (
                hasLocal: $0.localMouseMonitor != nil,
                hasGlobal: $0.globalMouseMonitor != nil,
                hasResign: $0.resignActiveObserver != nil
            )
        }
        if NSApp != nil {
            if !current.hasLocal,
               let local = NSEvent.addLocalMonitorForEvents(
                   matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                   handler: { [weak self] event in
                       MainActor.assumeIsolated {
                           self?.dismiss()
                       }
                       return event
                   }
               ) {
                let box = EventMonitorBox(token: local)
                monitorLock.withLock { $0.localMouseMonitor = box }
            }
            if !current.hasGlobal,
               let global = NSEvent.addGlobalMonitorForEvents(
                   matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                   handler: { [weak self] _ in
                       Task { @MainActor [weak self] in
                           self?.dismiss()
                       }
                   }
               ) {
                let box = EventMonitorBox(token: global)
                monitorLock.withLock { $0.globalMouseMonitor = box }
            }
        }
        if !current.hasResign {
            let observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismiss()
                }
            }
            let box = NotificationObserverBox(observer: observer)
            monitorLock.withLock { $0.resignActiveObserver = box }
        }
    }

    private func removeMouseDownMonitor() {
        cleanupAllMonitors()
    }

    private nonisolated func cleanupAllMonitors() {
        let taken = monitorLock.withLock { state -> MonitorState in
            let current = state
            state = MonitorState()
            return current
        }
        let local = taken.localMouseMonitor
        let global = taken.globalMouseMonitor
        if let observer = taken.resignActiveObserver?.observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if local != nil || global != nil {
            if Thread.isMainThread {
                if let local { NSEvent.removeMonitor(local.token) }
                if let global { NSEvent.removeMonitor(global.token) }
            } else {
                Task { @MainActor in
                    if let local { NSEvent.removeMonitor(local.token) }
                    if let global { NSEvent.removeMonitor(global.token) }
                }
            }
        }
    }

    public static let maxTextWidth: CGFloat = 300
    public static let horizontalBubblePadding: CGFloat = 10
    public static let verticalBubblePadding: CGFloat = 6

    public static func measuredBubbleSize(for text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let rect = attr.boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textWidth = ceil(rect.width) + 8
        let textHeight = ceil(rect.height) + 4
        let width = min(332, max(36, textWidth + horizontalBubblePadding * 2))
        let height = min(160, max(28, textHeight + verticalBubblePadding * 2))
        return CGSize(width: width, height: height)
    }

    public static func resolvedPanelFrame(
        bubbleSize: CGSize,
        anchorScreenRect: CGRect,
        placement: CompactTooltipPlacement,
        screenVisibleBounds: CGRect? = nil
    ) -> CGRect {
        let visible: CGRect
        if let screenVisibleBounds {
            visible = screenVisibleBounds
        } else {
            let anchorCenter = CGPoint(x: anchorScreenRect.midX, y: anchorScreenRect.midY)
            let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) }) ?? NSScreen.main
            visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }

        let gap: CGFloat = 5
        let effectivePlacement: CompactTooltipPlacement
        switch placement {
        case .auto:
            if anchorScreenRect.minY - bubbleSize.height - gap >= visible.minY + 4 {
                effectivePlacement = .bottom
            } else {
                effectivePlacement = .top
            }
        case .top:
            if anchorScreenRect.maxY + bubbleSize.height + gap <= visible.maxY - 4 {
                effectivePlacement = .top
            } else {
                effectivePlacement = .bottom
            }
        case .bottom:
            if anchorScreenRect.minY - bubbleSize.height - gap >= visible.minY + 4 {
                effectivePlacement = .bottom
            } else {
                effectivePlacement = .top
            }
        case .leading:
            if anchorScreenRect.minX - bubbleSize.width - gap >= visible.minX + 4 {
                effectivePlacement = .leading
            } else {
                effectivePlacement = .trailing
            }
        case .trailing:
            if anchorScreenRect.maxX + bubbleSize.width + gap <= visible.maxX - 4 {
                effectivePlacement = .trailing
            } else {
                effectivePlacement = .leading
            }
        }

        var x: CGFloat
        var y: CGFloat
        switch effectivePlacement {
        case .top:
            x = anchorScreenRect.midX - bubbleSize.width * 0.5
            y = anchorScreenRect.maxY + gap
        case .bottom, .auto:
            x = anchorScreenRect.midX - bubbleSize.width * 0.5
            y = anchorScreenRect.minY - bubbleSize.height - gap
        case .leading:
            x = anchorScreenRect.minX - bubbleSize.width - gap
            y = anchorScreenRect.midY - bubbleSize.height * 0.5
        case .trailing:
            x = anchorScreenRect.maxX + gap
            y = anchorScreenRect.midY - bubbleSize.height * 0.5
        }

        let insetBounds = visible.insetBy(dx: 4, dy: 4)
        let minX = insetBounds.minX
        let maxX = max(minX, insetBounds.maxX - bubbleSize.width)
        let minY = insetBounds.minY
        let maxY = max(minY, insetBounds.maxY - bubbleSize.height)
        x = min(max(x, minX), maxX)
        y = min(max(y, minY), maxY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: bubbleSize.width, height: bubbleSize.height)
    }
}

private struct CompactTooltipBubbleView: View {
    let text: String
    let contentWidth: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(6)
            .multilineTextAlignment(.leading)
            .frame(width: contentWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, CompactHoverTooltipController.horizontalBubblePadding)
            .padding(.vertical, CompactHoverTooltipController.verticalBubblePadding)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
            )
            .fixedSize()
    }
}

@MainActor
private final class TooltipAnchorBox {
    weak var anchorView: NSView?

    func currentScreenRect() -> CGRect {
        guard let view = anchorView, let window = view.window else {
            return .zero
        }
        let rectInWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }
}

private final class TooltipAnchorTrackingView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct TooltipAnchorReader: NSViewRepresentable {
    let box: TooltipAnchorBox

    func makeNSView(context: Context) -> TooltipAnchorTrackingView {
        let view = TooltipAnchorTrackingView(frame: .zero)
        box.anchorView = view
        return view
    }

    func updateNSView(_ nsView: TooltipAnchorTrackingView, context: Context) {
        box.anchorView = nsView
    }
}

private struct OptionalAccessibilityLabelModifier: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            content
        } else {
            content.accessibilityLabel(Text(trimmed))
        }
    }
}

private struct CompactHoverTooltipModifier: ViewModifier {
    let text: String
    let placement: CompactTooltipPlacement

    @State private var ownerID = UUID()
    @State private var isHovering = false
    @State private var anchorBox = TooltipAnchorBox()

    func body(content: Content) -> some View {
        content
            .modifier(OptionalAccessibilityLabelModifier(text: text))
            .background(TooltipAnchorReader(box: anchorBox))
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    let screenRect = anchorBox.currentScreenRect()
                    CompactHoverTooltipController.shared.scheduleShow(
                        ownerID: ownerID,
                        text: text,
                        anchorScreenRect: screenRect,
                        placement: placement
                    )
                } else {
                    CompactHoverTooltipController.shared.dismiss(ownerID: ownerID)
                }
            }
            .onChange(of: text) { _, newValue in
                guard isHovering else { return }
                let screenRect = anchorBox.currentScreenRect()
                CompactHoverTooltipController.shared.scheduleShow(
                    ownerID: ownerID,
                    text: newValue,
                    anchorScreenRect: screenRect,
                    placement: placement
                )
            }
            .onDisappear {
                isHovering = false
                CompactHoverTooltipController.shared.dismiss(ownerID: ownerID)
            }
    }
}

public extension View {
    /// Displays a compact, tightly wrapped, click-through floating hover tooltip near this view.
    func compactHoverTooltip(
        _ text: String,
        placement: CompactTooltipPlacement = .auto
    ) -> some View {
        modifier(CompactHoverTooltipModifier(text: text, placement: placement))
    }
}
