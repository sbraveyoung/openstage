import AppKit
import SwiftUI

/// Hosts `OnboardingView` inside a non-retaining `NSWindow` (glass-backed via `SystemGlassBackground`),
/// supporting headless testing (`orderPanelsOnScreen: false`, `forceVisualEffectFallback: true`).
@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    public let viewModel: OnboardingViewModel
    public let orderPanelsOnScreen: Bool
    public let forceVisualEffectFallback: Bool

    public private(set) var window: NSWindow?
    public private(set) var isPresented: Bool = false
    public var onPresentationChanged: (@MainActor (Bool) -> Void)?

    public init(
        viewModel: OnboardingViewModel,
        orderPanelsOnScreen: Bool = true,
        forceVisualEffectFallback: Bool = false
    ) {
        self.viewModel = viewModel
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.forceVisualEffectFallback = forceVisualEffectFallback
        super.init()
        let previousOnLanguageChanged = viewModel.onLanguageChanged
        viewModel.onLanguageChanged = { [weak self] language in
            previousOnLanguageChanged?(language)
            self?.refreshWindowTitle(language: language)
        }
    }

    public func refreshWindowTitle(language: AppLanguage? = nil) {
        let resolvedLanguage = language ?? viewModel.selectedLanguage
        window?.title = L10n.string("onboarding.title", language: resolvedLanguage)
    }

    @discardableResult
    public func show(step: OnboardingStep? = nil) -> NSWindow {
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
        isPresented = false
        onPresentationChanged?(false)
        if let existing = window {
            if orderPanelsOnScreen {
                existing.orderOut(nil)
            }
            existing.close()
        }
    }

    public func teardown() {
        close()
        if let existing = window {
            existing.delegate = nil
            existing.contentView = nil
            window = nil
        }
    }

    public func windowWillClose(_ notification: Notification) {
        isPresented = false
        onPresentationChanged?(false)
    }
}
