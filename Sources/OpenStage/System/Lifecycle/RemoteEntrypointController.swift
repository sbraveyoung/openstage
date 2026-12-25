import AppKit
import Darwin
import Foundation
import OpenStagePersistence
import os

// MARK: - Unconditional Safety Denylist

public enum RemoteEntrypointSafetyDenylist: Sendable {
    private static let protectedBundleIDs: Set<String> = [
        "com.openstage.macos",
        "com.openstage.app",
        "com.apple.finder",
        "com.apple.loginwindow",
        "com.apple.windowserver",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "io.tailscale.ipn.macos",
        "com.tailscale.ipn.macos",
        "io.tailscale.ipn.macsys",
        "com.tailscale.ipn.macsys"
    ]

    private static let protectedServiceFragments: [String] = [
        "devgate",
        "cua-driver",
        "tailscale",
        "openstage",
        "com.apple."
    ]

    public static func protectedIdentifiers(
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Set<String> {
        var ids = protectedBundleIDs
        if let selfBundleID, !selfBundleID.isEmpty {
            ids.insert(selfBundleID.lowercased())
        }
        ids.insert("com.local.devgate")
        ids.insert("com.cua-driver.daemon")
        return ids
    }

    public static func isProtected(
        kind: RemoteEntrypointKind,
        identifier: String,
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return true }
        if let selfBundleID, !selfBundleID.isEmpty, normalized == selfBundleID.lowercased() {
            return true
        }
        if protectedBundleIDs.contains(normalized) {
            return true
        }
        if normalized.contains("tailscale") || normalized.contains("devgate") || normalized.contains("cua-driver") {
            return true
        }
        if kind == .userService {
            return protectedServiceFragments.contains { normalized.contains($0) }
        }
        return false
    }
}

// MARK: - Protocol & Headless No-Op Double

public protocol RemoteEntrypointControlling: Sendable {
    func isTargetProtected(kind: RemoteEntrypointKind, identifier: String) -> Bool
    func runningInteractiveAppIdentifiers(matching targetBundleIDs: Set<String>) -> [String]
    func terminateInteractiveApp(bundleIdentifier: String) -> Bool
    func relaunchInteractiveApp(bundleIdentifier: String) async -> Bool
    func isUserServiceRunning(label: String) async -> Bool
    func pauseUserService(label: String) async -> Bool
    func resumeUserService(label: String) async -> Bool
    func startRelaunchObserver(
        blockedBundleIDsProvider: @escaping @Sendable () -> Set<String>,
        onRelaunchIntercepted: @escaping @MainActor (String) -> Void
    )
    func stopRelaunchObserver()
}

public final class NoOpRemoteEntrypointController: RemoteEntrypointControlling, @unchecked Sendable {
    public init() {}

    public func isTargetProtected(kind: RemoteEntrypointKind, identifier: String) -> Bool {
        RemoteEntrypointSafetyDenylist.isProtected(kind: kind, identifier: identifier)
    }

    public func runningInteractiveAppIdentifiers(matching targetBundleIDs: Set<String>) -> [String] { [] }
    public func terminateInteractiveApp(bundleIdentifier: String) -> Bool { false }
    public func relaunchInteractiveApp(bundleIdentifier: String) async -> Bool { false }
    public func isUserServiceRunning(label: String) async -> Bool { false }
    public func pauseUserService(label: String) async -> Bool { false }
    public func resumeUserService(label: String) async -> Bool { false }
    public func startRelaunchObserver(
        blockedBundleIDsProvider: @escaping @Sendable () -> Set<String>,
        onRelaunchIntercepted: @escaping @MainActor (String) -> Void
    ) {}
    public func stopRelaunchObserver() {}
}

// MARK: - Live Selective Interactive Remote Controller

/// Disconnects only user-selected interactive remote GUI apps (via graceful `NSRunningApplication.terminate()`)
/// and optional user-domain `launchctl` services without touching detached offline background daemons.
public final class LiveRemoteEntrypointController: RemoteEntrypointControlling, @unchecked Sendable {
    public typealias LaunchctlExecutor = @Sendable ([String]) async -> Int32

    private struct ObserverTokenBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private struct ObserverState: Sendable {
        var token: ObserverTokenBox?
    }

    private let observerLock = OSAllocatedUnfairLock(initialState: ObserverState())
    private let launchctlExecutor: LaunchctlExecutor

    public init(launchctlExecutor: LaunchctlExecutor? = nil) {
        self.launchctlExecutor = launchctlExecutor ?? Self.runUserLaunchctl
    }

    deinit {
        stopRelaunchObserver()
    }

    public func isTargetProtected(kind: RemoteEntrypointKind, identifier: String) -> Bool {
        RemoteEntrypointSafetyDenylist.isProtected(kind: kind, identifier: identifier)
    }

    public func runningInteractiveAppIdentifiers(matching targetBundleIDs: Set<String>) -> [String] {
        let lowerTargets = Set(targetBundleIDs.map { $0.lowercased() })
        var matched: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier,
                  lowerTargets.contains(bid.lowercased()),
                  !isTargetProtected(kind: .interactiveApp, identifier: bid) else {
                continue
            }
            if !matched.contains(bid) {
                matched.append(bid)
            }
        }
        return matched
    }

    public func terminateInteractiveApp(bundleIdentifier: String) -> Bool {
        guard !isTargetProtected(kind: .interactiveApp, identifier: bundleIdentifier) else {
            OpenStageLog.app.warning("Refused to terminate protected target '\(bundleIdentifier)'.")
            return false
        }
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        guard !matches.isEmpty else { return false }
        var requestedAny = false
        for app in matches {
            if app.terminate() {
                requestedAny = true
            }
        }
        return requestedAny
    }

    public func relaunchInteractiveApp(bundleIdentifier: String) async -> Bool {
        guard !isTargetProtected(kind: .interactiveApp, identifier: bundleIdentifier) else {
            return false
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return false
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
                if let error {
                    OpenStageLog.app.warning("Failed to restore '\(bundleIdentifier)': \(error.localizedDescription)")
                    continuation.resume(returning: false)
                } else {
                    continuation.resume(returning: app != nil)
                }
            }
        }
    }

    public func isUserServiceRunning(label: String) async -> Bool {
        guard !isTargetProtected(kind: .userService, identifier: label) else { return false }
        let target = "gui/\(getuid())/\(label)"
        return await launchctlExecutor(["print", target]) == 0
    }

    public func pauseUserService(label: String) async -> Bool {
        guard !isTargetProtected(kind: .userService, identifier: label) else { return false }
        let target = "gui/\(getuid())/\(label)"
        return await launchctlExecutor(["kill", "SIGTERM", target]) == 0
    }

    public func resumeUserService(label: String) async -> Bool {
        guard !isTargetProtected(kind: .userService, identifier: label) else { return false }
        let target = "gui/\(getuid())/\(label)"
        return await launchctlExecutor(["kickstart", target]) == 0
    }

    public func startRelaunchObserver(
        blockedBundleIDsProvider: @escaping @Sendable () -> Set<String>,
        onRelaunchIntercepted: @escaping @MainActor (String) -> Void
    ) {
        stopRelaunchObserver()
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier else {
                return
            }
            let blocked = Set(blockedBundleIDsProvider().map { $0.lowercased() })
            guard blocked.contains(bid.lowercased()),
                  !self.isTargetProtected(kind: .interactiveApp, identifier: bid) else {
                return
            }
            _ = app.terminate()
            Task { @MainActor in
                onRelaunchIntercepted(bid)
            }
        }
        let wrapped = ObserverTokenBox(token: token)
        observerLock.withLock { $0.token = wrapped }
    }

    public func stopRelaunchObserver() {
        let oldToken = observerLock.withLock { state -> ObserverTokenBox? in
            let prev = state.token
            state.token = nil
            return prev
        }
        if let oldToken {
            NSWorkspace.shared.notificationCenter.removeObserver(oldToken.token)
        }
    }

    private static func runUserLaunchctl(arguments: [String]) async -> Int32 {
        let executable = "/bin/launchctl"
        guard FileManager.default.isExecutableFile(atPath: executable) else { return 127 }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            let once = LaunchctlResumeOnce()
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + 5.0)
            timer.setEventHandler {
                if process.isRunning {
                    process.terminate()
                }
                if once.claim() {
                    continuation.resume(returning: 124)
                }
            }
            process.terminationHandler = { finished in
                timer.cancel()
                if once.claim() {
                    continuation.resume(returning: finished.terminationStatus)
                }
            }
            do {
                try process.run()
                timer.resume()
            } catch {
                timer.cancel()
                if once.claim() {
                    continuation.resume(returning: 126)
                }
            }
        }
    }
}

private final class LaunchctlResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}
