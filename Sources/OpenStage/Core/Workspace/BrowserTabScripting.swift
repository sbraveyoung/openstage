import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// The 7 supported browsers for Workspace tab capture and restoration (Feature #33).
public enum SupportedBrowser: String, CaseIterable, Codable, Sendable, Hashable {
    case safari
    case chrome
    case arc
    case brave
    case edge
    case vivaldi
    case zenFirefox

    public var primaryBundleID: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        case .arc: return "company.thebrowser.Browser"
        case .brave: return "com.brave.Browser"
        case .edge: return "com.microsoft.edgemac"
        case .vivaldi: return "com.vivaldi.Vivaldi"
        case .zenFirefox: return "app.zen-browser.zen"
        }
    }

    public var recognizedBundleIDs: [String] {
        switch self {
        case .safari:
            return ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
        case .chrome:
            return [
                "com.google.Chrome",
                "com.google.Chrome.canary",
                "com.google.Chrome.beta",
                "org.chromium.Chromium"
            ]
        case .arc:
            return ["company.thebrowser.Browser", "company.thebrowser.Arc"]
        case .brave:
            return ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]
        case .edge:
            return ["com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev"]
        case .vivaldi:
            return ["com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi.snapshot"]
        case .zenFirefox:
            return [
                "app.zen-browser.zen",
                "org.mozilla.firefox",
                "org.mozilla.firefoxdeveloperedition",
                "org.mozilla.nightly"
            ]
        }
    }

    public var dialect: AppleScriptDialect {
        switch self {
        case .safari:
            return .safari
        case .chrome, .brave, .edge, .vivaldi:
            return .chromium
        case .arc:
            return .arc
        case .zenFirefox:
            return .gecko
        }
    }

    public static func match(bundleIdentifier: String) -> SupportedBrowser? {
        let normalized = bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return nil }
        for browser in Self.allCases {
            if browser.recognizedBundleIDs.contains(where: { $0.lowercased() == normalized }) {
                return browser
            }
        }
        return nil
    }
}

/// AppleScript dictionary family used across the 7 supported browsers.
public enum AppleScriptDialect: String, Sendable, Equatable {
    case safari
    case chromium
    case arc
    case gecko
}

/// Result returned by `AppleScriptExecuting`.
public struct AppleScriptExecutionResult: Sendable, Equatable {
    public let stdout: String
    public let stderr: String
    public let terminationStatus: Int32

    public init(stdout: String, stderr: String, terminationStatus: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.terminationStatus = terminationStatus
    }
}

/// Abstracts `/usr/bin/osascript` execution for deterministic unit & security testing.
public protocol AppleScriptExecuting: Sendable {
    func execute(script: String, timeout: Duration) async throws -> AppleScriptExecutionResult
}

/// Typed failures surfaced by `BrowserTabScripting`.
public enum BrowserTabScriptingError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedBrowser(bundleID: String)
    case browserNotRunning(bundleID: String)
    case automationPermissionDenied(bundleID: String)
    case executionTimedOut(bundleID: String, timeoutSeconds: Double)
    case executionFailed(bundleID: String, exitCode: Int32, stderr: String)
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedBrowser(bundleID):
            return "Browser '\(bundleID)' is not in the supported 7-browser list."
        case let .browserNotRunning(bundleID):
            return "Browser '\(bundleID)' is not currently running (-600)."
        case let .automationPermissionDenied(bundleID):
            return "Automation permission denied for '\(bundleID)' (-1743). Grant permission in System Settings > Privacy & Security > Automation."
        case let .executionTimedOut(bundleID, seconds):
            return String(format: "osascript timed out after %.2fs targeting '%@'.", seconds, bundleID)
        case let .executionFailed(bundleID, exitCode, stderr):
            return "osascript failed for '\(bundleID)' with exit code \(exitCode): \(stderr)"
        case let .invalidURL(raw):
            return "Rejected unsafe or malformed browser URL '\(raw)'."
        }
    }
}

/// Non-fatal outcome for capturing tabs from a browser during workspace snapshot.
public enum BrowserCaptureOutcome: Sendable, Equatable {
    case captured(bundleID: String, groups: [SavedBrowserTabGroupRecord], hasLimitedDictionary: Bool)
    case skippedNotRunning(bundleID: String)
    case permissionDenied(bundleID: String)
    case failed(bundleID: String, reason: String)
}

/// Outcome for restoring tabs into a browser during workspace restore.
public enum BrowserRestoreOutcome: Sendable, Equatable {
    case restored(bundleID: String, windowTitle: String?, tabCount: Int)
    case skippedEmpty(bundleID: String)
    case permissionDenied(bundleID: String)
    case failed(bundleID: String, reason: String)
}

/// Live `/usr/bin/osascript -` executor passing script text strictly via stdin `Pipe` (zero shell invocation).
public final class OsascriptExecutor: AppleScriptExecuting, Sendable {
    public let executablePath: String

    public init(executablePath: String = "/usr/bin/osascript") {
        self.executablePath = executablePath
    }

    public func execute(script: String, timeout: Duration) async throws -> AppleScriptExecutionResult {
        let execPath = self.executablePath
        let scriptData = Data(script.utf8)

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: execPath)
            process.arguments = ["-"]

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            struct WaitState: Sendable {
                var continuation: CheckedContinuation<Int32, Never>?
                var finishedStatus: Int32?
                var timedOut: Bool = false
            }

            let stateLock = OSAllocatedUnfairLock(initialState: WaitState())
            process.terminationHandler = { terminated in
                let status = terminated.terminationStatus
                let cont = stateLock.withLock { state -> CheckedContinuation<Int32, Never>? in
                    state.finishedStatus = status
                    let c = state.continuation
                    state.continuation = nil
                    return c
                }
                cont?.resume(returning: status)
            }

            try process.run()

            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: scriptData)
                try? stdinPipe.fileHandleForWriting.close()
            } catch {
                try? stdinPipe.fileHandleForWriting.close()
                if process.isRunning {
                    process.terminate()
                }
                throw error
            }

            let stdoutTask = Task.detached(priority: .utility) {
                stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            }
            let stderrTask = Task.detached(priority: .utility) {
                stderrPipe.fileHandleForReading.readDataToEndOfFile()
            }

            let timeoutTask = Task.detached(priority: .utility) {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                stateLock.withLock { $0.timedOut = true }
                if process.isRunning {
                    process.terminate()
                }
            }

            let terminationStatus = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let alreadyFinished = stateLock.withLock { state -> Int32? in
                        if let status = state.finishedStatus {
                            return status
                        }
                        state.continuation = continuation
                        return nil
                    }
                    if let alreadyFinished {
                        continuation.resume(returning: alreadyFinished)
                    }
                }
            } onCancel: {
                if process.isRunning {
                    process.terminate()
                }
            }

            timeoutTask.cancel()
            let stdoutData = await stdoutTask.value
            let stderrData = await stderrTask.value

            if Task.isCancelled {
                throw CancellationError()
            }

            let didTimeOut = stateLock.withLock { $0.timedOut }
            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""

            if didTimeOut {
                return AppleScriptExecutionResult(
                    stdout: stdout,
                    stderr: stderr.isEmpty ? "osascript timed out" : stderr,
                    terminationStatus: -9
                )
            }

            return AppleScriptExecutionResult(
                stdout: stdout,
                stderr: stderr,
                terminationStatus: terminationStatus
            )
        }.value
    }
}

/// Saves and restores browser windows and tabs via `/usr/bin/osascript` across Safari, Chrome,
/// Arc, Brave, Edge, Vivaldi, and Zen/Firefox with URL allowlist & AppleScript injection defenses.
public struct BrowserTabScripting: Sendable {
    private static let allowedSchemes: Set<String> = ["http", "https", "file", "about"]

    public let executor: any AppleScriptExecuting
    public let defaultTimeout: Duration

    public init(
        executor: any AppleScriptExecuting = OsascriptExecutor(),
        defaultTimeout: Duration = .seconds(5)
    ) {
        self.executor = executor
        self.defaultTimeout = defaultTimeout
    }

    // MARK: - Input Sanitization & Injection Defense

    /// Validates and sanitizes a URL against an explicit safe scheme allowlist (`http`, `https`, `file`, `about`),
    /// rejecting empty strings and any ASCII control characters (`\n`, `\r`, `\0`, `\t`, etc.).
    public static func sanitizeURL(_ rawURL: String) -> String? {
        for scalar in rawURL.unicodeScalars {
            if scalar.value <= 0x1F || scalar.value == 0x7F {
                return nil
            }
        }
        let trimmed = rawURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else {
            return nil
        }
        switch scheme {
        case "http", "https":
            guard let host = components.host, !host.isEmpty else { return nil }
        case "file":
            guard !components.path.isEmpty else { return nil }
        case "about":
            guard !components.path.isEmpty else { return nil }
        default:
            return nil
        }
        return trimmed
    }

    /// Escapes a string for safe embedding inside AppleScript double-quoted string literals.
    public static func escapeAppleScriptString(_ value: String) -> String {
        var cleaned = String()
        cleaned.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            if scalar.value == 0 {
                continue
            } else if scalar.value <= 0x1F || scalar.value == 0x7F {
                cleaned.append(" ")
            } else if scalar == "\\" {
                cleaned.append("\\\\")
            } else if scalar == "\"" {
                cleaned.append("\\\"")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        return cleaned
    }

    // MARK: - Capture

    public func captureTabs(
        bundleIdentifier: String,
        timeout: Duration? = nil
    ) async throws -> [SavedBrowserTabGroupRecord] {
        guard let browser = SupportedBrowser.match(bundleIdentifier: bundleIdentifier) else {
            throw BrowserTabScriptingError.unsupportedBrowser(bundleID: bundleIdentifier)
        }
        let effectiveTimeout = timeout ?? defaultTimeout
        let script = buildSaveScript(bundleIdentifier: bundleIdentifier, dialect: browser.dialect)
        let result = try await executor.execute(script: script, timeout: effectiveTimeout)
        try validateExecutionResult(result, bundleIdentifier: bundleIdentifier, timeout: effectiveTimeout)
        return Self.parseSaveOutput(result.stdout, bundleIdentifier: bundleIdentifier)
    }

    public func captureTabsSafely(
        forBundleIDs bundleIDs: [String],
        timeout: Duration? = nil
    ) async -> [BrowserCaptureOutcome] {
        var uniqueIDs: [String] = []
        var seen = Set<String>()
        for id in bundleIDs {
            let key = id.lowercased()
            if seen.insert(key).inserted {
                uniqueIDs.append(id)
            }
        }

        var outcomes: [BrowserCaptureOutcome] = []
        outcomes.reserveCapacity(uniqueIDs.count)

        for bundleID in uniqueIDs {
            guard let browser = SupportedBrowser.match(bundleIdentifier: bundleID) else {
                outcomes.append(.failed(bundleID: bundleID, reason: "Unsupported browser"))
                continue
            }
            do {
                let groups = try await captureTabs(bundleIdentifier: bundleID, timeout: timeout)
                outcomes.append(
                    .captured(
                        bundleID: bundleID,
                        groups: groups,
                        hasLimitedDictionary: browser.dialect == .gecko
                    )
                )
            } catch let error as BrowserTabScriptingError {
                switch error {
                case .browserNotRunning:
                    outcomes.append(.skippedNotRunning(bundleID: bundleID))
                case .automationPermissionDenied:
                    outcomes.append(.permissionDenied(bundleID: bundleID))
                default:
                    outcomes.append(.failed(bundleID: bundleID, reason: error.localizedDescription))
                }
            } catch {
                outcomes.append(.failed(bundleID: bundleID, reason: error.localizedDescription))
            }
        }

        return outcomes
    }

    // MARK: - Restore

    @discardableResult
    public func restoreTabGroup(
        _ group: SavedBrowserTabGroupRecord,
        activate: Bool = true,
        timeout: Duration? = nil
    ) async throws -> Int {
        guard let browser = SupportedBrowser.match(bundleIdentifier: group.browserBundleID) else {
            throw BrowserTabScriptingError.unsupportedBrowser(bundleID: group.browserBundleID)
        }
        guard !group.tabs.isEmpty else {
            return 0
        }

        let sanitizedTabs: [SavedBrowserTabRecord] = try group.tabs.map { tab in
            guard let cleanURL = Self.sanitizeURL(tab.urlString) else {
                throw BrowserTabScriptingError.invalidURL(tab.urlString)
            }
            return SavedBrowserTabRecord(
                urlString: cleanURL,
                title: tab.title,
                isPinned: tab.isPinned,
                isActive: tab.isActive
            )
        }

        let cleanGroup = SavedBrowserTabGroupRecord(
            browserBundleID: group.browserBundleID,
            windowTitle: group.windowTitle,
            tabs: sanitizedTabs
        )

        let effectiveTimeout = timeout ?? defaultTimeout
        let script = buildRestoreScript(group: cleanGroup, dialect: browser.dialect, activate: activate)
        let result = try await executor.execute(script: script, timeout: effectiveTimeout)
        try validateExecutionResult(result, bundleIdentifier: group.browserBundleID, timeout: effectiveTimeout)
        return sanitizedTabs.count
    }

    public func restoreTabs(
        _ groups: [SavedBrowserTabGroupRecord],
        activate: Bool = true,
        timeout: Duration? = nil
    ) async -> [BrowserRestoreOutcome] {
        var outcomes: [BrowserRestoreOutcome] = []
        outcomes.reserveCapacity(groups.count)

        for group in groups {
            if group.tabs.isEmpty {
                outcomes.append(.skippedEmpty(bundleID: group.browserBundleID))
                continue
            }
            do {
                let count = try await restoreTabGroup(group, activate: activate, timeout: timeout)
                outcomes.append(
                    .restored(
                        bundleID: group.browserBundleID,
                        windowTitle: group.windowTitle,
                        tabCount: count
                    )
                )
            } catch let error as BrowserTabScriptingError {
                switch error {
                case .automationPermissionDenied:
                    outcomes.append(.permissionDenied(bundleID: group.browserBundleID))
                default:
                    outcomes.append(.failed(bundleID: group.browserBundleID, reason: error.localizedDescription))
                }
            } catch {
                outcomes.append(.failed(bundleID: group.browserBundleID, reason: error.localizedDescription))
            }
        }
        return outcomes
    }

    // MARK: - Script Builders

    public func buildSaveScript(bundleIdentifier: String, dialect: AppleScriptDialect) -> String {
        let escapedBundle = Self.escapeAppleScriptString(bundleIdentifier)
        let helper = """
        on cleanText(rawVal)
            if rawVal is missing value then return ""
            set t to rawVal as text
            set AppleScript's text item delimiters to {tab, return, linefeed}
            set parts to every text item of t
            set AppleScript's text item delimiters to " "
            set cleaned to parts as text
            set AppleScript's text item delimiters to ""
            return cleaned
        end cleanText

        tell application id "\(escapedBundle)"
            if not running then error "Application isn't running" number -600
        """

        switch dialect {
        case .safari:
            return helper + """

                set outLines to {}
                set winCount to count of windows
                repeat with winIdx from 1 to winCount
                    set w to window winIdx
                    set winName to ""
                    try
                        set winName to my cleanText(name of w)
                    end try
                    set end of outLines to "BS_WIN" & tab & (winIdx as text) & tab & winName
                    set activeIdx to 0
                    try
                        set activeIdx to index of current tab of w
                    end try
                    try
                        set tabList to every tab of w
                        repeat with t in tabList
                            set tabIdx to 0
                            try
                                set tabIdx to index of t
                            end try
                            set tabURL to ""
                            try
                                set tabURL to my cleanText(URL of t)
                            end try
                            set tabTitle to ""
                            try
                                set tabTitle to my cleanText(name of t)
                            end try
                            set isAct to "0"
                            if tabIdx = activeIdx and activeIdx > 0 then set isAct to "1"
                            if tabURL is not "" then
                                set end of outLines to "BS_TAB" & tab & (winIdx as text) & tab & isAct & tab & tabURL & tab & tabTitle
                            end if
                        end repeat
                    end try
                end repeat
                set AppleScript's text item delimiters to linefeed
                set outText to outLines as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
            """

        case .chromium:
            return helper + """

                set outLines to {}
                set winCount to count of windows
                repeat with winIdx from 1 to winCount
                    set w to window winIdx
                    set winName to ""
                    try
                        set winName to my cleanText(title of w)
                    end try
                    set end of outLines to "BS_WIN" & tab & (winIdx as text) & tab & winName
                    set activeIdx to 0
                    try
                        set activeIdx to active tab index of w
                    end try
                    try
                        set tabCount to count of tabs of w
                        repeat with tabIdx from 1 to tabCount
                            set t to tab tabIdx of w
                            set tabURL to ""
                            try
                                set tabURL to my cleanText(URL of t)
                            end try
                            set tabTitle to ""
                            try
                                set tabTitle to my cleanText(title of t)
                            end try
                            set isAct to "0"
                            if tabIdx = activeIdx then set isAct to "1"
                            if tabURL is not "" then
                                set end of outLines to "BS_TAB" & tab & (winIdx as text) & tab & isAct & tab & tabURL & tab & tabTitle
                            end if
                        end repeat
                    end try
                end repeat
                set AppleScript's text item delimiters to linefeed
                set outText to outLines as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
            """

        case .arc:
            return helper + """

                set outLines to {}
                set winCount to count of windows
                repeat with winIdx from 1 to winCount
                    set w to window winIdx
                    set winName to ""
                    try
                        set winName to my cleanText(title of w)
                    end try
                    set end of outLines to "BS_WIN" & tab & (winIdx as text) & tab & winName
                    set activeURL to ""
                    set activeTitle to ""
                    try
                        set actTab to active tab of w
                        set activeURL to my cleanText(URL of actTab)
                        set activeTitle to my cleanText(title of actTab)
                    end try
                    try
                        set tabList to every tab of w
                        repeat with t in tabList
                            set tabURL to ""
                            try
                                set tabURL to my cleanText(URL of t)
                            end try
                            set tabTitle to ""
                            try
                                set tabTitle to my cleanText(title of t)
                            end try
                            set isAct to "0"
                            if tabURL = activeURL and tabTitle = activeTitle and activeURL is not "" then set isAct to "1"
                            if tabURL is not "" then
                                set end of outLines to "BS_TAB" & tab & (winIdx as text) & tab & isAct & tab & tabURL & tab & tabTitle
                            end if
                        end repeat
                    end try
                end repeat
                set AppleScript's text item delimiters to linefeed
                set outText to outLines as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
            """

        case .gecko:
            // Zen & Firefox do not expose a tab/URL AppleScript dictionary; capture window titles safely.
            return helper + """

                set outLines to {}
                set winCount to count of windows
                repeat with winIdx from 1 to winCount
                    set w to window winIdx
                    set winName to ""
                    try
                        set winName to my cleanText(name of w)
                    end try
                    set end of outLines to "BS_WIN" & tab & (winIdx as text) & tab & winName
                end repeat
                set AppleScript's text item delimiters to linefeed
                set outText to outLines as text
                set AppleScript's text item delimiters to ""
                return outText
            end tell
            """
        }
    }

    public func buildRestoreScript(
        group: SavedBrowserTabGroupRecord,
        dialect: AppleScriptDialect,
        activate: Bool
    ) -> String {
        let escapedBundle = Self.escapeAppleScriptString(group.browserBundleID)
        let activeOneBased = (group.tabs.firstIndex(where: \.isActive) ?? 0) + 1
        let activateLine = activate ? "activate\n" : ""

        switch dialect {
        case .safari:
            var lines: [String] = [
                "tell application id \"\(escapedBundle)\"",
                activate ? "    activate" : ""
            ].filter { !$0.isEmpty }
            if let first = group.tabs.first {
                let firstURL = Self.escapeAppleScriptString(first.urlString)
                lines.append("    make new document with properties {URL:\"\(firstURL)\"}")
                if group.tabs.count > 1 {
                    lines.append("    tell front window")
                    for tab in group.tabs.dropFirst() {
                        let url = Self.escapeAppleScriptString(tab.urlString)
                        lines.append("        make new tab with properties {URL:\"\(url)\"}")
                    }
                    lines.append("        try")
                    lines.append("            set current tab to tab \(activeOneBased)")
                    lines.append("        end try")
                    lines.append("    end tell")
                }
            }
            lines.append("end tell")
            return lines.joined(separator: "\n")

        case .chromium:
            var lines: [String] = [
                "tell application id \"\(escapedBundle)\"",
                activate ? "    activate" : ""
            ].filter { !$0.isEmpty }
            if let first = group.tabs.first {
                let firstURL = Self.escapeAppleScriptString(first.urlString)
                lines.append("    set newWin to make new window")
                lines.append("    set URL of active tab of newWin to \"\(firstURL)\"")
                for tab in group.tabs.dropFirst() {
                    let url = Self.escapeAppleScriptString(tab.urlString)
                    lines.append("    make new tab at end of tabs of newWin with properties {URL:\"\(url)\"}")
                }
                if group.tabs.count > 1 {
                    lines.append("    try")
                    lines.append("        set active tab index of newWin to \(activeOneBased)")
                    lines.append("    end try")
                }
            }
            lines.append("end tell")
            return lines.joined(separator: "\n")

        case .arc:
            var lines: [String] = [
                "tell application id \"\(escapedBundle)\"",
                activate ? "    activate" : ""
            ].filter { !$0.isEmpty }
            lines.append("    make new window")
            lines.append("    tell front window")
            for tab in group.tabs {
                let url = Self.escapeAppleScriptString(tab.urlString)
                lines.append("        make new tab with properties {URL:\"\(url)\"}")
            }
            if group.tabs.count > 1 {
                lines.append("        try")
                lines.append("            select tab \(activeOneBased)")
                lines.append("        end try")
            }
            lines.append("    end tell")
            lines.append("end tell")
            return lines.joined(separator: "\n")

        case .gecko:
            var lines: [String] = [
                "tell application id \"\(escapedBundle)\"",
                "    \(activateLine.trimmingCharacters(in: .newlines))"
            ].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            for tab in group.tabs {
                let url = Self.escapeAppleScriptString(tab.urlString)
                lines.append("    open location \"\(url)\"")
            }
            lines.append("end tell")
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - Output Parsing

    public static func parseSaveOutput(
        _ stdout: String,
        bundleIdentifier: String
    ) -> [SavedBrowserTabGroupRecord] {
        var windowOrder: [Int] = []
        var titlesByWindow: [Int: String?] = [:]
        var tabsByWindow: [Int: [SavedBrowserTabRecord]] = [:]

        let lines = stdout.components(separatedBy: .newlines)
        for rawLine in lines where !rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
            let parts = rawLine.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard let marker = parts.first else { continue }

            switch marker {
            case "BS_WIN":
                guard parts.count >= 2, let winIdx = Int(parts[1]) else { continue }
                let rawTitle = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if titlesByWindow[winIdx] == nil {
                    windowOrder.append(winIdx)
                }
                titlesByWindow[winIdx] = rawTitle.isEmpty ? nil : rawTitle
                if tabsByWindow[winIdx] == nil {
                    tabsByWindow[winIdx] = []
                }

            case "BS_TAB":
                guard parts.count >= 4, let winIdx = Int(parts[1]) else { continue }
                let isActive = (parts[2] == "1")
                let rawURL = parts[3]
                guard let cleanURL = sanitizeURL(rawURL) else { continue }
                let rawTitle = parts.count >= 5 ? parts[4].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                let title = rawTitle.isEmpty ? nil : rawTitle

                if titlesByWindow[winIdx] == nil {
                    windowOrder.append(winIdx)
                    titlesByWindow[winIdx] = nil
                }
                tabsByWindow[winIdx, default: []].append(
                    SavedBrowserTabRecord(
                        urlString: cleanURL,
                        title: title,
                        isPinned: false,
                        isActive: isActive
                    )
                )

            default:
                continue
            }
        }

        return windowOrder.map { winIdx in
            SavedBrowserTabGroupRecord(
                browserBundleID: bundleIdentifier,
                windowTitle: titlesByWindow[winIdx] ?? nil,
                tabs: tabsByWindow[winIdx] ?? []
            )
        }
    }

    // MARK: - Error Mapping

    private func validateExecutionResult(
        _ result: AppleScriptExecutionResult,
        bundleIdentifier: String,
        timeout: Duration
    ) throws {
        if result.terminationStatus == -9 {
            let comps = timeout.components
            let seconds = Double(comps.seconds) + Double(comps.attoseconds) / 1e18
            throw BrowserTabScriptingError.executionTimedOut(bundleID: bundleIdentifier, timeoutSeconds: seconds)
        }

        guard result.terminationStatus == 0 else {
            let lowered = result.stderr.lowercased()
            if lowered.contains("-600") || lowered.contains("isn't running") || lowered.contains("not running") {
                throw BrowserTabScriptingError.browserNotRunning(bundleID: bundleIdentifier)
            }
            if lowered.contains("-1743") || lowered.contains("not authorized to send apple events") || lowered.contains("not permitted") {
                throw BrowserTabScriptingError.automationPermissionDenied(bundleID: bundleIdentifier)
            }
            throw BrowserTabScriptingError.executionFailed(
                bundleID: bundleIdentifier,
                exitCode: result.terminationStatus,
                stderr: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}
