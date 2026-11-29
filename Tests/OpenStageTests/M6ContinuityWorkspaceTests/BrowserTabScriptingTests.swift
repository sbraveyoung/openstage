@testable import OpenStageCore
@testable import OpenStagePersistence
import Foundation
import Testing

@Suite("M6 BrowserTabScripting (7 Browsers & AppleScript Security)")
struct BrowserTabScriptingTests {
    @Test("All 7 canonical browsers and recognized variants resolve to expected dialects")
    func sevenBrowserRecognitionAndDialects() {
        #expect(SupportedBrowser.allCases.count == 7)

        let expectations: [(bundleID: String, browser: SupportedBrowser, dialect: AppleScriptDialect)] = [
            ("com.apple.Safari", .safari, .safari),
            ("com.apple.SafariTechnologyPreview", .safari, .safari),
            ("com.google.Chrome", .chrome, .chromium),
            ("org.chromium.Chromium", .chrome, .chromium),
            ("company.thebrowser.Browser", .arc, .arc),
            ("com.brave.Browser", .brave, .chromium),
            ("com.microsoft.edgemac", .edge, .chromium),
            ("com.vivaldi.Vivaldi", .vivaldi, .chromium),
            ("app.zen-browser.zen", .zenFirefox, .gecko),
            ("org.mozilla.firefox", .zenFirefox, .gecko)
        ]

        for item in expectations {
            let matched = SupportedBrowser.match(bundleIdentifier: item.bundleID)
            #expect(matched == item.browser)
            #expect(matched?.dialect == item.dialect)
        }

        #expect(SupportedBrowser.match(bundleIdentifier: "com.apple.Terminal") == nil)
    }

    @Test("Save and restore scripts match Safari, Chromium, Arc, and Zen/Firefox AppleScript dictionaries")
    func dialectSpecificScriptGenerationAndParsing() async throws {
        let executor = FakeAppleScriptExecutor()
        let scripting = BrowserTabScripting(executor: executor)

        // 1. Safari
        executor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "BS_WIN\t1\tDocs Window\nBS_TAB\t1\t0\thttps://example.com\tExample\nBS_TAB\t1\t1\thttps://developer.apple.com\tApple Dev\n",
                stderr: "",
                terminationStatus: 0
            )
        )
        let safariGroups = try await scripting.captureTabs(bundleIdentifier: "com.apple.Safari")
        #expect(executor.recordedCalls.last?.script.contains("current tab of w") == true)
        #expect(safariGroups.count == 1)
        #expect(safariGroups[0].tabs.count == 2)
        #expect(safariGroups[0].tabs[1].isActive)
        #expect(safariGroups[0].tabs[1].title == "Apple Dev")

        // 2. Chromium (Chrome / Brave / Edge / Vivaldi)
        for bundleID in ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi"] {
            executor.enqueueResult(
                AppleScriptExecutionResult(
                    stdout: "BS_WIN\t1\tWork\nBS_TAB\t1\t1\thttps://github.com\tGitHub\n",
                    stderr: "",
                    terminationStatus: 0
                )
            )
            let groups = try await scripting.captureTabs(bundleIdentifier: bundleID)
            #expect(executor.recordedCalls.last?.script.contains("active tab index of w") == true)
            #expect(groups.first?.tabs.first?.urlString == "https://github.com")
        }

        // 3. Arc (uses `active tab` without `active tab index`)
        executor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "BS_WIN\t1\tSpace\nBS_TAB\t1\t1\thttps://arc.net\tArc\n",
                stderr: "",
                terminationStatus: 0
            )
        )
        _ = try await scripting.captureTabs(bundleIdentifier: "company.thebrowser.Browser")
        let arcSaveScript = try #require(executor.recordedCalls.last?.script)
        #expect(arcSaveScript.contains("active tab of w"))
        #expect(!arcSaveScript.contains("active tab index"))

        // 4. Zen/Firefox (.gecko: captures window titles, restores via `open location`)
        executor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "BS_WIN\t1\tZen Browser\n",
                stderr: "",
                terminationStatus: 0
            )
        )
        let zenGroups = try await scripting.captureTabs(bundleIdentifier: "app.zen-browser.zen")
        #expect(zenGroups.count == 1)
        #expect(zenGroups[0].windowTitle == "Zen Browser")
        #expect(zenGroups[0].tabs.isEmpty)

        // Restore checks for all 4 dialects.
        executor.setDefaultResult(AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0))
        _ = try await scripting.restoreTabGroup(safariGroups[0], activate: true)
        #expect(executor.recordedCalls.last?.script.contains("make new document with properties") == true)
        #expect(executor.recordedCalls.last?.script.contains("set current tab to tab 2") == true)

        _ = try await scripting.restoreTabGroup(
            SavedBrowserTabGroupRecord(
                browserBundleID: "com.brave.Browser",
                tabs: [
                    SavedBrowserTabRecord(urlString: "https://a.example", isActive: false),
                    SavedBrowserTabRecord(urlString: "https://b.example", isActive: true)
                ]
            ),
            activate: false
        )
        #expect(executor.recordedCalls.last?.script.contains("set active tab index of newWin to 2") == true)

        _ = try await scripting.restoreTabGroup(
            SavedBrowserTabGroupRecord(
                browserBundleID: "company.thebrowser.Browser",
                tabs: [
                    SavedBrowserTabRecord(urlString: "https://arc.net", isActive: true),
                    SavedBrowserTabRecord(urlString: "https://swift.org", isActive: false)
                ]
            )
        )
        #expect(executor.recordedCalls.last?.script.contains("select tab 1") == true)

        _ = try await scripting.restoreTabGroup(
            SavedBrowserTabGroupRecord(
                browserBundleID: "org.mozilla.firefox",
                tabs: [SavedBrowserTabRecord(urlString: "https://mozilla.org", isActive: true)]
            )
        )
        #expect(executor.recordedCalls.last?.script.contains("open location \"https://mozilla.org\"") == true)
    }

    @Test("URL sanitization and AppleScript escaping block injection payloads")
    func urlSanitizationAndInjectionDefense() async {
        // Safe schemes pass
        #expect(BrowserTabScripting.sanitizeURL("https://example.com/path?q=1") == "https://example.com/path?q=1")
        #expect(BrowserTabScripting.sanitizeURL("http://localhost:8080") == "http://localhost:8080")
        #expect(BrowserTabScripting.sanitizeURL("file:///Users/test/index.html") == "file:///Users/test/index.html")
        #expect(BrowserTabScripting.sanitizeURL("about:blank") == "about:blank")

        // Unsafe schemes & control characters rejected
        #expect(BrowserTabScripting.sanitizeURL("javascript:alert(1)") == nil)
        #expect(BrowserTabScripting.sanitizeURL("data:text/html,<script>alert(1)</script>") == nil)
        #expect(BrowserTabScripting.sanitizeURL("applescript://com.apple.scripteditor") == nil)
        #expect(BrowserTabScripting.sanitizeURL("https://evil.com\"\ndo shell script \"id") == nil)
        #expect(BrowserTabScripting.sanitizeURL("https://evil.com\r\n") == nil)
        #expect(BrowserTabScripting.sanitizeURL("https://evil.com\0") == nil)
        #expect(BrowserTabScripting.sanitizeURL("   ") == nil)

        // AppleScript string literal escaping neutralizes quotes, backslashes, and control chars
        let escaped = BrowserTabScripting.escapeAppleScriptString("a\"b\\c\nd\re\0f")
        #expect(escaped == "a\\\"b\\\\c d ef")

        // Restore rejects malicious URL before ever invoking AppleScriptExecuting
        let executor = FakeAppleScriptExecutor()
        let scripting = BrowserTabScripting(executor: executor)
        let maliciousGroup = SavedBrowserTabGroupRecord(
            browserBundleID: "com.apple.Safari",
            tabs: [SavedBrowserTabRecord(urlString: "https://good.com\"\ndo shell script \"rm -rf /")]
        )
        await #expect(throws: BrowserTabScriptingError.self) {
            _ = try await scripting.restoreTabGroup(maliciousGroup)
        }
        #expect(executor.recordedCalls.isEmpty)

        // parseSaveOutput also drops unsafe URLs emitted in stdout
        let parsed = BrowserTabScripting.parseSaveOutput(
            "BS_WIN\t1\tMain\nBS_TAB\t1\t0\tjavascript:alert(1)\tBad\nBS_TAB\t1\t1\thttps://safe.example\tGood\n",
            bundleIdentifier: "com.apple.Safari"
        )
        #expect(parsed.count == 1)
        #expect(parsed[0].tabs.map(\.urlString) == ["https://safe.example"])
    }

    @Test("Typed error mapping handles -600 not running, -1743 TCC denied, timeouts, and captureTabsSafely resilience")
    func errorMappingAndGracefulMultiBrowserCapture() async {
        let executor = FakeAppleScriptExecutor()
        let scripting = BrowserTabScripting(executor: executor, defaultTimeout: .seconds(2))

        // -600 not running
        executor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "execution error: Application isn't running. (-600)", terminationStatus: 1)
        )
        // -1743 TCC denied
        executor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "execution error: Not authorized to send Apple events to Chrome. (-1743)", terminationStatus: 1)
        )
        // -9 timeout
        executor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "osascript timed out", terminationStatus: -9)
        )
        // Success for Brave
        executor.enqueueResult(
            AppleScriptExecutionResult(stdout: "BS_WIN\t1\tBraveWin\nBS_TAB\t1\t1\thttps://brave.com\tBrave\n", stderr: "", terminationStatus: 0)
        )

        let outcomes = await scripting.captureTabsSafely(
            forBundleIDs: [
                "com.apple.Safari",
                "com.google.Chrome",
                "com.microsoft.edgemac",
                "com.brave.Browser"
            ]
        )

        #expect(outcomes.count == 4)
        #expect(outcomes[0] == .skippedNotRunning(bundleID: "com.apple.Safari"))
        #expect(outcomes[1] == .permissionDenied(bundleID: "com.google.Chrome"))
        if case let .failed(bundleID, _) = outcomes[2] {
            #expect(bundleID == "com.microsoft.edgemac")
        } else {
            Issue.record("Expected timeout failure for Edge")
        }
        #expect(
            outcomes[3] == .captured(
                bundleID: "com.brave.Browser",
                groups: [
                    SavedBrowserTabGroupRecord(
                        browserBundleID: "com.brave.Browser",
                        windowTitle: "BraveWin",
                        tabs: [SavedBrowserTabRecord(urlString: "https://brave.com", title: "Brave", isActive: true)]
                    )
                ],
                hasLimitedDictionary: false
            )
        )
    }
}
