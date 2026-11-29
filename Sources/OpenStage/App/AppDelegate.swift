import AppKit
import OpenStageSystem
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public let container: AppContainer
    public private(set) var pendingLaunchURLs: [URL] = []
    private var pendingActivationTask: Task<Void, Never>?

    public override init() {
        self.container = AppContainer()
        super.init()
    }

    public init(container: AppContainer) {
        self.container = container
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        OpenStageLog.app.info("OpenStage launching...")

        let queuedURLs = pendingLaunchURLs
        do {
            let result = try container.singleInstanceCoordinator.acquireOrForward(
                launchURLs: queuedURLs
            ) { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.handleSingleInstanceMessage(message)
                }
            }
            if result == .secondaryHandledByExistingInstance {
                pendingLaunchURLs.removeAll()
                OpenStageLog.app.info("Another OpenStage instance is already active; exiting secondary launch.")
                NSApp.terminate(nil)
                return
            }
        } catch {
            OpenStageLog.app.error("Single-instance coordination error: \(error.localizedDescription)")
        }

        if container.runtimeConfiguration.orderPanelsOnScreen,
           let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let selfPID = ProcessInfo.processInfo.processIdentifier
            for sibling in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            where sibling.processIdentifier != selfPID {
                OpenStageLog.app.warning("Terminating unresponsive duplicate OpenStage pid=\(sibling.processIdentifier).")
                _ = sibling.forceTerminate()
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.container.start()
            let urlsToRoute = self.pendingLaunchURLs
            self.pendingLaunchURLs.removeAll()
            for url in urlsToRoute {
                _ = self.container.handleIncomingURL(url)
            }
            if urlsToRoute.isEmpty,
               self.container.runtimeConfiguration.orderPanelsOnScreen,
               !self.container.preferencesStore.onboardingCompleted {
                _ = self.container.onboardingWindowController.show()
            }
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if container.isStarted {
                _ = container.handleIncomingURL(url)
            } else {
                pendingLaunchURLs.append(url)
            }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard container.isStarted, !flag else { return true }
        if !container.preferencesStore.onboardingCompleted {
            _ = container.onboardingWindowController.show()
        } else {
            _ = container.settingsWindowController.show(panel: .general)
        }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        pendingActivationTask?.cancel()
        pendingActivationTask = nil
        container.shutdown()
    }

    private func handleSingleInstanceMessage(_ message: SingleInstanceMessage) {
        switch message {
        case .ping:
            break
        case .activate:
            pendingActivationTask?.cancel()
            pendingActivationTask = Task { @MainActor [weak self] in
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, !Task.isCancelled else { return }
                self.pendingActivationTask = nil
                NSApp.activate(ignoringOtherApps: true)
                if self.container.isStarted {
                    if !self.container.preferencesStore.onboardingCompleted {
                        _ = self.container.onboardingWindowController.show()
                    } else {
                        _ = self.container.settingsWindowController.show(panel: .general)
                    }
                }
            }
        case let .openURL(url):
            pendingActivationTask?.cancel()
            pendingActivationTask = nil
            if container.isStarted {
                _ = container.handleIncomingURL(url)
            } else {
                pendingLaunchURLs.append(url)
            }
        }
    }
}
