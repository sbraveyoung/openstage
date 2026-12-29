import AppKit
import SwiftUI
import os

/// Hosts `OnboardingView` inside a non-retaining `NSWindow` (glass-backed via `SystemGlassBackground`),
/// supporting headless testing (`orderPanelsOnScreen: false`, `forceVisualEffectFallback: true`).
@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private struct IdleTeardownBox: Sendable {
        var task: Task<Void, Never>?
    }

    public let viewModel: OnboardingViewModel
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
    public var onPresentationChanged: (@MainActor (Bool) -> Void)?

    public init(
        viewModel: OnboardingViewModel,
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

    public func refreshWindowTitle(language: AppLanguage? = nil) {
        let resolvedLanguage = language ?? viewModel.selectedLanguage
        window?.title = L10n.string("onboarding.title", language: resolvedLanguage)
    }

    @discardableResult
    public func show(step: OnboardingStep? = nil) -> NSWindow {
        cancelIdleTeardown()
        if let step {
            viewModel.currentStep = step
        }
        viewModel.syncFromPreferences()

        let targetWindow: NSWindow
        if let existing = window {
            targetWindow = existing
        } else {
            let contentRect = NSRect(x: 0, y: 0, width: 780, height: 520)
            let created = NSWindow(
                contentRect: contentRect,
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.isReleasedWhenClosed = false
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isMovableByWindowBackground = true
            created.backgroundColor = .clear
            created.isOpaque = false
            created.minSize = NSSize(width: 740, height: 500)
            created.delegate = self

            let rootView = OnboardingView(
                viewModel: viewModel,
                forceVisualEffectFallback: forceVisualEffectFallback,
                controller: self
            )
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = []
            created.contentView = hosting
            created.center()
            self.window = created
            targetWindow = created
        }

        targetWindow.title = L10n.string("onboarding.title", language: viewModel.selectedLanguage)
        isPresented = true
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
        onPresentationChanged?(false)
        scheduleIdleTeardownIfNeeded()
    }

    private func closeInternal(scheduleIdleTeardown: Bool) {
        isPresented = false
        onPresentationChanged?(false)
        if scheduleIdleTeardown {
            cancelIdleTeardown()
        }
        if let existing = window {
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
        existing.contentView = nil
        window = nil
    }
}
