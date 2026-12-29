import AppKit
import SwiftUI
import os

/// Manages the OpenStage Settings window hosting all 12 panels (`SettingsPanelID`),
/// respecting headless test flags (`orderPanelsOnScreen`, `forceVisualEffectFallback`).
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private struct IdleTeardownBox: Sendable {
        var task: Task<Void, Never>?
    }

    public let viewModel: SettingsViewModel
    public let orderPanelsOnScreen: Bool
    public let forceVisualEffectFallback: Bool
    public var idleTeardownDelay: Duration

    private let releaseBackingStoreOnIdleClose: Bool
    private let idleTeardownBox = OSAllocatedUnfairLock<IdleTeardownBox>(initialState: IdleTeardownBox())
    private var idleTeardownTask: Task<Void, Never>? {
        didSet {
            let value = idleTeardownTask
            let previous = idleTeardownBox.withLock { state -> Task<Void, Never>? in
                let old = state.task
                state.task = value
                return old
            }
            if previous != value {
                previous?.cancel()
            }
        }
    }
    private var idleTeardownGeneration: UInt64 = 0

    public private(set) var window: NSWindow?
    public private(set) var isPresented: Bool = false
    public private(set) var isPinnedOnTop: Bool = false
    public var onPresentationChanged: (@MainActor (Bool) -> Void)?
    public var pointerLocationProvider: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
    public var visibleScreenFramesProvider: @MainActor () -> [(frame: NSRect, visibleFrame: NSRect)] = {
        NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    public init(
        viewModel: SettingsViewModel,
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false,
        releaseBackingStoreOnIdleClose: Bool? = nil,
        idleTeardownDelay: Duration = .seconds(30)
    ) {
        self.viewModel = viewModel
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.releaseBackingStoreOnIdleClose = releaseBackingStoreOnIdleClose ?? orderPanelsOnScreen
        self.idleTeardownDelay = idleTeardownDelay
        super.init()
        self.isPinnedOnTop = viewModel.isWindowPinnedOnTop
        let previousOnLanguageChanged = viewModel.onLanguageChanged
        viewModel.onLanguageChanged = { [weak self] language in
            previousOnLanguageChanged?(language)
            self?.refreshWindowTitle(language: language)
        }
    }

    deinit {
        let pending = idleTeardownBox.withLock { state -> Task<Void, Never>? in
            let task = state.task
            state.task = nil
            return task
        }
        pending?.cancel()
    }

    public func setPinnedOnTop(_ pinned: Bool) {
        isPinnedOnTop = pinned
        viewModel.isWindowPinnedOnTop = pinned
        window?.level = pinned ? .floating : .normal
    }

    public func togglePinnedOnTop() {
        setPinnedOnTop(!isPinnedOnTop)
    }

    public func refreshWindowTitle(language: AppLanguage? = nil) {
        let resolvedLanguage = language ?? viewModel.preferencesStore.languageOverride
        window?.title = L10n.string("settings.title", language: resolvedLanguage)
    }

    public static func centeredFrame(
        windowSize: NSSize,
        pointerLocation: NSPoint,
        screens: [(frame: NSRect, visibleFrame: NSRect)]
    ) -> NSRect? {
        guard let targetScreen = screens.first(where: { $0.frame.contains(pointerLocation) }) ?? screens.first else {
            return nil
        }
        let visible = targetScreen.visibleFrame
        let clampedW = min(windowSize.width, visible.width)
        let clampedH = min(windowSize.height, visible.height)
        let originX = min(
            max(visible.minX, visible.midX - clampedW / 2.0),
            visible.maxX - clampedW
        )
        let originY = min(
            max(visible.minY, visible.midY - clampedH / 2.0),
            visible.maxY - clampedH
        )
        return NSRect(x: originX, y: originY, width: clampedW, height: clampedH)
    }

    public func centerWindowOnPointerScreen(_ targetWindow: NSWindow) {
        let screens = visibleScreenFramesProvider()
        let pointer = pointerLocationProvider()
        guard let rect = Self.centeredFrame(
            windowSize: targetWindow.frame.size,
            pointerLocation: pointer,
            screens: screens
        ) else {
            targetWindow.center()
            return
        }
        targetWindow.setFrame(rect, display: false)
    }

    @discardableResult
    public func show(panel: SettingsPanelID? = nil) -> NSWindow {
        cancelIdleTeardown()
        if let panel {
            viewModel.selectedPanel = panel
        }
        viewModel.syncFromLiveStores()
        let wasPresented = isPresented

        let targetWindow: NSWindow
        if let existing = window {
            targetWindow = existing
            if !wasPresented {
                centerWindowOnPointerScreen(existing)
            }
        } else {
            let contentRect = NSRect(x: 0, y: 0, width: 940, height: 640)
            let created = NSWindow(
                contentRect: contentRect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.isReleasedWhenClosed = false
            created.toolbarStyle = .unified
            created.titlebarAppearsTransparent = true
            created.backgroundColor = .clear
            created.isOpaque = false
            created.minSize = NSSize(width: 880, height: 600)
            created.level = isPinnedOnTop ? .floating : .normal
            created.delegate = self

            let rootView = SettingsView(
                viewModel: viewModel,
                forceVisualEffectFallback: forceVisualEffectFallback,
                controller: self
            )
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.contentView = hosting

            let accessory = NSTitlebarAccessoryViewController()
            let accessoryHosting = NSHostingView(
                rootView: SettingsTitlebarAccessoryView(viewModel: viewModel, controller: self)
            )
            accessoryHosting.frame = NSRect(x: 0, y: 0, width: 108, height: 28)
            accessory.view = accessoryHosting
            accessory.layoutAttribute = .trailing
            created.addTitlebarAccessoryViewController(accessory)

            created.minSize = NSSize(width: 880, height: 600)
            centerWindowOnPointerScreen(created)
            self.window = created
            targetWindow = created
        }

        targetWindow.minSize = NSSize(width: 880, height: 600)
        targetWindow.level = isPinnedOnTop ? .floating : .normal
        targetWindow.title = L10n.string("settings.title", language: viewModel.preferencesStore.languageOverride)
        isPresented = true
        viewModel.isSettingsWindowPresented = true
        onPresentationChanged?(true)
        if orderPanelsOnScreen {
            NSApp?.activate(ignoringOtherApps: true)
            targetWindow.makeKeyAndOrderFront(nil)
        }
        return targetWindow
    }

    public func close() {
        closeInternal(scheduleIdleTeardown: true)
    }

    public func teardown() {
        closeInternal(scheduleIdleTeardown: false)
        cancelIdleTeardown()
        releaseWindowBackingStore()
    }

    public func windowWillClose(_ notification: Notification) {
        isPresented = false
        viewModel.isSettingsWindowPresented = false
        onPresentationChanged?(false)
        viewModel.cancelAllShortcutRecording()
        window?.makeFirstResponder(nil)
        scheduleIdleTeardownIfNeeded()
    }

    private func closeInternal(scheduleIdleTeardown: Bool) {
        isPresented = false
        viewModel.isSettingsWindowPresented = false
        onPresentationChanged?(false)
        viewModel.cancelAllShortcutRecording()
        if scheduleIdleTeardown {
            cancelIdleTeardown()
        }
        if let existing = window {
            existing.makeFirstResponder(nil)
            if orderPanelsOnScreen {
                existing.orderOut(nil)
            }
            existing.close()
        }
        if scheduleIdleTeardown {
            if idleTeardownTask == nil {
                scheduleIdleTeardownIfNeeded()
            }
        } else {
            cancelIdleTeardown()
        }
    }

    private func cancelIdleTeardown() {
        idleTeardownGeneration &+= 1
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
    }

    private func scheduleIdleTeardownIfNeeded() {
        cancelIdleTeardown()
        guard releaseBackingStoreOnIdleClose, window != nil, !isPresented else { return }
        let delay = idleTeardownDelay
        let expectedGeneration = idleTeardownGeneration
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.idleTeardownGeneration == expectedGeneration,
                  !self.isPresented else {
                return
            }
            self.releaseWindowBackingStore()
            self.idleTeardownTask = nil
        }
    }

    private func releaseWindowBackingStore() {
        guard let existing = window else { return }
        existing.delegate = nil
        while !existing.titlebarAccessoryViewControllers.isEmpty {
            existing.removeTitlebarAccessoryViewController(at: 0)
        }
        existing.contentView = nil
        window = nil
    }
}
