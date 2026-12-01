import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import os

private final class WindowStagesPickerMonitorBox: @unchecked Sendable {
    let monitor: Any
    init(_ monitor: Any) {
        self.monitor = monitor
    }
}

private final class WindowStagesPickerResources: @unchecked Sendable {
    private struct State {
        var panel: LiquidGlassPanel?
        var monitors: [WindowStagesPickerMonitorBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.panel = panel }
    }

    func setMonitors(_ monitors: [Any]) -> [WindowStagesPickerMonitorBox] {
        let boxes = monitors.map(WindowStagesPickerMonitorBox.init)
        return lock.withLock { state in
            let prev = state.monitors
            state.monitors = boxes
            return prev
        }
    }

    nonisolated static func removeMonitors(_ boxes: [WindowStagesPickerMonitorBox]) {
        guard !boxes.isEmpty else { return }
        if Thread.isMainThread {
            for box in boxes {
                NSEvent.removeMonitor(box.monitor)
            }
        } else {
            DispatchQueue.main.async {
                for box in boxes {
                    NSEvent.removeMonitor(box.monitor)
                }
            }
        }
    }

    func cleanup() {
        let state = lock.withLock { s -> State in
            let current = s
            s = State()
            return current
        }
        Self.removeMonitors(state.monitors)
        let panel = state.panel
        if let panel {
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

private final class WindowStagesPickerPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { true }
}

private final class WindowStagesPickerHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct WindowStagesPickerRootView: View {
    let presentationID: UUID
    let windowTitle: String
    let stages: [Stage]
    let assignedStageIDs: Set<StageID>
    let initialShowInAllStages: Bool
    let ineligibility: WindowStageSharingIneligibility?
    let language: AppLanguage
    let onCancel: () -> Void
    let onApply: (Set<StageID>, Bool) -> Void

    var body: some View {
        WindowStagesPickerView(
            windowTitle: windowTitle,
            stages: stages,
            assignedStageIDs: assignedStageIDs,
            initialShowInAllStages: initialShowInAllStages,
            ineligibility: ineligibility,
            language: language,
            onCancel: onCancel,
            onApply: onApply
        )
        .id(presentationID)
    }
}

/// Floating Liquid Glass popover hosting `WindowStagesPickerView` for TabStack, MenuBar, and SnapWheel (#22).
@MainActor
@Observable
public final class WindowStagesPickerController {
    public private(set) var isShowing: Bool = false
    public private(set) var activeWindowID: WindowID?
    public private(set) var activeStageIDs: Set<StageID> = []
    public private(set) var activeShowInAllStages: Bool = false
    public private(set) var activeIneligibility: WindowStageSharingIneligibility?

    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let resources = WindowStagesPickerResources()
    @ObservationIgnored
    private weak var activePanel: WindowStagesPickerPanel?
    @ObservationIgnored
    private weak var activeHostingView: WindowStagesPickerHostingView<WindowStagesPickerRootView>?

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
                activePanel = nil
                activeHostingView = nil
            }
        }
    }

    public func show(
        windowID: WindowID,
        windowTitle: String,
        stages: [Stage],
        assignedStageIDs: Set<StageID>,
        showInAllStages: Bool,
        ineligibility: WindowStageSharingIneligibility?,
        anchorAppKitPoint: CGPoint? = nil,
        language: AppLanguage = L10n.activeLanguageOverride,
        onApply: @escaping (Set<StageID>, Bool) -> Void
    ) {
        activeWindowID = windowID
        activeStageIDs = assignedStageIDs
        activeShowInAllStages = showInAllStages
        activeIneligibility = ineligibility
        isShowing = true

        let presentationID = UUID()
        let rootView = WindowStagesPickerRootView(
            presentationID: presentationID,
            windowTitle: windowTitle,
            stages: stages,
            assignedStageIDs: assignedStageIDs,
            initialShowInAllStages: showInAllStages,
            ineligibility: ineligibility,
            language: language,
            onCancel: { [weak self] in
                self?.dismiss()
            },
            onApply: { [weak self] selectedIDs, allStages in
                self?.dismiss()
                onApply(selectedIDs, allStages)
            }
        )

        let estimatedHeight = min(
            420,
            max(180, CGFloat(140 + stages.count * 26 + (ineligibility == nil ? 0 : 48)))
        )
        let width: CGFloat = 280
        let rawOrigin = anchorAppKitPoint ?? NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(rawOrigin) }) ?? NSScreen.main
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let clampedX = min(max(rawOrigin.x - width / 2.0, visible.minX + 12), max(visible.minX + 12, visible.maxX - width - 12))
        let clampedY = min(max(rawOrigin.y - estimatedHeight / 2.0, visible.minY + 12), max(visible.minY + 12, visible.maxY - estimatedHeight - 12))
        let panelFrame = CGRect(x: clampedX, y: clampedY, width: width, height: estimatedHeight)

        let panel: WindowStagesPickerPanel
        if let existing = activePanel {
            panel = existing
            panel.setFrame(panelFrame, display: orderPanelsOnScreen)
            if let existingHosting = activeHostingView {
                existingHosting.rootView = rootView
            } else {
                let hosting = WindowStagesPickerHostingView(rootView: rootView)
                hosting.sizingOptions = []
                panel.setGlassContent(hosting)
                activeHostingView = hosting
            }
        } else {
            let created = WindowStagesPickerPanel(
                contentRect: panelFrame,
                styleMask: [.borderless],
                cornerRadius: 14,
                glassStyle: .hud,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.becomesKeyOnlyIfNeeded = false
            created.level = .popUpMenu
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let hosting = WindowStagesPickerHostingView(rootView: rootView)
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

    public func dismiss() {
        guard isShowing || activePanel != nil else { return }
        isShowing = false
        activeWindowID = nil
        let old = resources.setMonitors([])
        WindowStagesPickerResources.removeMonitors(old)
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
        WindowStagesPickerResources.removeMonitors(prev)

        var monitors: [Any] = []
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown],
            handler: { [weak self] event in
                guard let self, self.isShowing else { return event }
                if event.type == .keyDown, event.keyCode == 53 {
                    self.dismiss()
                    return nil
                }
                if (event.type == .leftMouseDown || event.type == .rightMouseDown),
                   let panel = self.activePanel,
                   event.window !== panel,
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
        let stale = resources.setMonitors(monitors)
        WindowStagesPickerResources.removeMonitors(stale)
    }
}
