import AppKit
import Carbon
import Darwin
import OpenStageSystem
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public let container: AppContainer
    public private(set) var pendingLaunchURLs: [URL] = []
    public private(set) var isExitingAsSecondaryInstance: Bool = false
    private var pendingActivationTask: Task<Void, Never>?
    private let terminateApplication: @MainActor () -> Void

    public override init() {
        self.container = AppContainer()
        self.terminateApplication = { NSApp?.terminate(nil) }
        super.init()
    }

    public init(container: AppContainer) {
        self.container = container
        self.terminateApplication = { NSApp?.terminate(nil) }
        super.init()
    }

    internal init(
        container: AppContainer,
        terminateApplication: @escaping @MainActor () -> Void
    ) {
        self.container = container
        self.terminateApplication = terminateApplication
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
                isExitingAsSecondaryInstance = true
                pendingLaunchURLs.removeAll()
                OpenStageLog.app.info("Another OpenStage instance is already active; exiting secondary launch.")
                terminateApplication()
                return
            }
        } catch {
            OpenStageLog.app.error("Single-instance coordination error: \(error.localizedDescription)")
        }

        if container.singleInstanceCoordinator.didRecoverFromStaleLock,
           container.runtimeConfiguration.orderPanelsOnScreen,
           let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let selfPID = ProcessInfo.processInfo.processIdentifier
            for sibling in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            where sibling.processIdentifier != selfPID {
                if Self.isWatchdogProcess(pid: sibling.processIdentifier) {
                    continue
                }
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

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !isExitingAsSecondaryInstance,
           Self.isSystemPowerOffQuitEvent(NSAppleEventManager.shared().currentAppleEvent) {
            container.handleSystemWillPowerOff(reason: "appleEventShouldTerminate")
            return .terminateNow
        }
        if !isExitingAsSecondaryInstance,
           container.dailyRhythmManager.shouldInterceptQuit() {
            container.presentDailyRhythmQuitGuardUI()
            return .terminateCancel
        }
        return .terminateNow
    }

    public func applicationWillTerminate(_ notification: Notification) {
        pendingActivationTask?.cancel()
        pendingActivationTask = nil
        guard !isExitingAsSecondaryInstance else { return }
        if Self.isSystemPowerOffQuitEvent(NSAppleEventManager.shared().currentAppleEvent) {
            container.handleSystemWillPowerOff(reason: "appleEventWillTerminate")
        }
        container.shutdown()
    }

    internal nonisolated static func isSystemPowerOffQuitReasonCode(_ reasonCode: OSType) -> Bool {
        switch reasonCode {
        case OSType(kAEShutDown),
             OSType(kAERestart),
             OSType(kAELogOut),
             OSType(kAEReallyLogOut),
             OSType(kAEQuitAll):
            return true
        default:
            return false
        }
    }

    internal nonisolated static func isSystemPowerOffQuitEvent(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let reasonDesc = event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) else {
            return false
        }
        let code = reasonDesc.enumCodeValue != 0 ? reasonDesc.enumCodeValue : reasonDesc.typeCodeValue
        return isSystemPowerOffQuitReasonCode(code)
    }

    internal nonisolated static func processArguments(pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard Darwin.sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard Darwin.sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else {
            return nil
        }
        let validCount = min(size, buffer.count)
        let argc = buffer.withUnsafeBytes { raw in
            raw.load(as: Int32.self)
        }
        guard argc > 0 else { return [] }
        var idx = MemoryLayout<Int32>.size
        while idx < validCount, buffer[idx] != 0 {
            idx += 1
        }
        var args: [String] = []
        args.reserveCapacity(Int(argc))
        while idx < validCount && args.count < Int(argc) {
            while idx < validCount, buffer[idx] == 0 {
                idx += 1
            }
            guard idx < validCount else { break }
            let start = idx
            while idx < validCount, buffer[idx] != 0 {
                idx += 1
            }
            if let arg = String(bytes: buffer[start..<idx], encoding: .utf8) {
                args.append(arg)
            }
        }
        return args
    }

    internal nonisolated static func isAuxiliaryChildArguments(_ args: [String]) -> Bool {
        args.contains("--watchdog") || args.contains("--cli")
    }

    internal nonisolated static func isWatchdogProcess(pid: pid_t) -> Bool {
        guard let args = processArguments(pid: pid) else {
            // Fail safe: if process arguments cannot be inspected, avoid killing a sibling blindly.
            return true
        }
        return isAuxiliaryChildArguments(args)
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
