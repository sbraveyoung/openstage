import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum TCCPermissionKind: String, CaseIterable, Codable, Sendable {
    case accessibility
    case screenRecording
    case automation
}

public enum TCCPermissionStatus: String, Equatable, Codable, Sendable {
    case granted
    case denied
    case notDetermined
    case targetNotRunning
}

public struct TCCPermissionSnapshot: Equatable, Sendable {
    public var accessibility: TCCPermissionStatus
    public var screenRecording: TCCPermissionStatus
    public var automation: TCCPermissionStatus

    public init(
        accessibility: TCCPermissionStatus = .notDetermined,
        screenRecording: TCCPermissionStatus = .notDetermined,
        automation: TCCPermissionStatus = .notDetermined
    ) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.automation = automation
    }

    public var isAllRequiredGranted: Bool {
        accessibility == .granted && screenRecording == .granted
    }

    public var isAllGranted: Bool {
        accessibility == .granted && screenRecording == .granted && automation == .granted
    }
}

/// Abstraction over macOS TCC APIs so `PermissionsManager` can be verified deterministically in tests.
public protocol TCCPermissionChecking: Sendable {
    func checkAccessibility(prompt: Bool) -> Bool
    func checkScreenRecording() -> Bool
    func requestScreenRecording() -> Bool
    func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus
    func openSystemSettings(for kind: TCCPermissionKind)
    func resetTCCPermission(for kind: TCCPermissionKind) -> Bool
}

public extension TCCPermissionChecking {
    func resetTCCPermission(for kind: TCCPermissionKind) -> Bool {
        false
    }
}

/// Live macOS TCC implementation wrapping `AXIsProcessTrustedWithOptions`, `CGPreflightScreenCaptureAccess`,
/// `CGRequestScreenCaptureAccess`, and off-main-thread `AEDeterminePermissionToAutomateTarget`.
public struct LiveTCCPermissionChecker: TCCPermissionChecking {
    private static let accessibilityPromptOptionKey = "AXTrustedCheckOptionPrompt"
    private static let bundleIdentifier = "com.openstage.macos"
    internal static let candidateBrowserBundleIDs = [
        "com.apple.Safari",
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "org.mozilla.firefox",
        "app.zen-browser.zen"
    ]

    private let customAutomationProber: (@Sendable (String, Bool) -> TCCPermissionStatus)?

    public init(
        automationProber: (@Sendable (String, Bool) -> TCCPermissionStatus)? = nil
    ) {
        self.customAutomationProber = automationProber
    }

    public func checkAccessibility(prompt: Bool) -> Bool {
        if prompt {
            let options = [Self.accessibilityPromptOptionKey as CFString: kCFBooleanTrue as AnyObject] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public func checkScreenRecording() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func requestScreenRecording() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        if !granted {
            // `CGRequestScreenCaptureAccess` only prompts once per process; querying ScreenCaptureKit
            // on a background queue registers this app in System Settings -> Screen & System Audio Recording.
            DispatchQueue.global(qos: .userInitiated).async {
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { _, _ in }
            }
        }
        return granted
    }

    public func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        let customProber = self.customAutomationProber
        return await Task.detached(priority: .userInitiated) {
            let trimmedTarget = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetsToProbe: [String]
            if !trimmedTarget.isEmpty {
                targetsToProbe = [trimmedTarget]
            } else {
                var runningBrowsers: [String] = []
                for candidate in Self.candidateBrowserBundleIDs
                where NSRunningApplication.runningApplications(withBundleIdentifier: candidate).contains(where: { !$0.isTerminated }) {
                    runningBrowsers.append(candidate)
                }
                if runningBrowsers.isEmpty && customProber == nil {
                    return .targetNotRunning
                }
                targetsToProbe = runningBrowsers.isEmpty ? Self.candidateBrowserBundleIDs : runningBrowsers
            }

            var sawDenied = false
            var sawNotDetermined = false
            for targetBundleID in targetsToProbe {
                let mapped: TCCPermissionStatus
                if let customProber {
                    mapped = customProber(targetBundleID, prompt)
                } else {
                    let descriptor = NSAppleEventDescriptor(bundleIdentifier: targetBundleID)
                    guard let aeDesc = descriptor.aeDesc else { continue }
                    let rawStatus = AEDeterminePermissionToAutomateTarget(
                        aeDesc,
                        AEEventClass(typeWildCard),
                        AEEventID(typeWildCard),
                        prompt
                    )
                    mapped = Self.mapAutomationStatus(rawStatus)
                }
                if mapped == .granted {
                    return .granted
                }
                if mapped == .denied {
                    sawDenied = true
                } else if mapped == .notDetermined {
                    sawNotDetermined = true
                }
            }

            if prompt && (trimmedTarget.isEmpty || trimmedTarget == "com.apple.systemevents") && customProber == nil {
                let osaStatus = Self.probeSystemEventsViaOSAScript()
                if osaStatus == .granted || osaStatus == .denied {
                    return osaStatus
                }
            }

            if sawDenied {
                return .denied
            }
            if sawNotDetermined {
                return .notDetermined
            }
            return .targetNotRunning
        }.value
    }

    public func resetTCCPermission(for kind: TCCPermissionKind) -> Bool {
        let service: String
        switch kind {
        case .accessibility:
            service = "Accessibility"
        case .screenRecording:
            service = "ScreenCapture"
        case .automation:
            service = "AppleEvents"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        let targetBundle = Bundle.main.bundleIdentifier ?? Self.bundleIdentifier
        process.arguments = ["reset", service, targetBundle]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func probeSystemEventsViaOSAScript() -> TCCPermissionStatus {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application id \"com.apple.systemevents\" to return name"]
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return .targetNotRunning
        }

        let deadline = Date().addingTimeInterval(5.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            return .notDetermined
        }
        if process.terminationStatus == 0 {
            return .granted
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8) ?? ""
        if errText.contains("-1743") || errText.localizedCaseInsensitiveContains("not authorized") {
            return .denied
        }
        return .targetNotRunning
    }

    public func openSystemSettings(for kind: TCCPermissionKind) {
        guard let url = Self.systemSettingsURL(for: kind) else { return }
        DispatchQueue.main.async {
            NSWorkspace.shared.open(url)
        }
    }

    public static func mapAutomationStatus(_ status: OSStatus) -> TCCPermissionStatus {
        switch status {
        case noErr:
            return .granted
        case OSStatus(errAEEventNotPermitted):
            return .denied
        case OSStatus(errAEEventWouldRequireUserConsent):
            return .notDetermined
        case OSStatus(procNotFound):
            return .targetNotRunning
        default:
            return .denied
        }
    }

    public static func systemSettingsURL(for kind: TCCPermissionKind) -> URL? {
        switch kind {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .automation:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        }
    }
}

public typealias LiveTCCChecker = LiveTCCPermissionChecker
