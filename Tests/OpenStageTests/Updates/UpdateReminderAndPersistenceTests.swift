@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import SwiftUI
import os
import Testing

private final class ScriptedClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: Date {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}

private final class ScriptedReleaseHTTPFetcher: ReleaseHTTPFetching, @unchecked Sendable {
    struct Step {
        let delayNanoseconds: UInt64
        let result: Result<ReleaseHTTPResponse, Error>

        init(delayNanoseconds: UInt64 = 0, result: Result<ReleaseHTTPResponse, Error>) {
            self.delayNanoseconds = delayNanoseconds
            self.result = result
        }
    }

    private let lock = OSAllocatedUnfairLock<(requests: [URLRequest], steps: [Step])>(
        initialState: (requests: [], steps: [])
    )

    init(steps: [Step] = []) {
        self.lock.withLock { $0.steps = steps }
    }

    func enqueue(_ step: Step) {
        lock.withLock { $0.steps.append(step) }
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { $0.requests }
    }

    func fetch(request: URLRequest) async throws -> ReleaseHTTPResponse {
        let step: Step? = lock.withLock { state in
            state.requests.append(request)
            guard !state.steps.isEmpty else { return nil }
            return state.steps.removeFirst()
        }
        if let step {
            if step.delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: step.delayNanoseconds)
            }
            return try step.result.get()
        }
        return ReleaseHTTPResponse(statusCode: 200, data: Data("[]".utf8), etag: nil)
    }
}

private final class RecordingStatusItem: StatusItemProviding {
    var buttonTitle: String = ""
    var buttonImage: NSImage?
    var toolTip: String?
    var menu: NSMenu?
    var isVisible: Bool = true

    func removeFromStatusBar() {}
}

@Suite("Feature 001: Update Checker, Reminder UI, MenuBar, Persistence & L10n", .serialized)
@MainActor
struct UpdateReminderAndPersistenceTests {

    private static func makeReleasesJSON(
        tag: String = "v0.0.2",
        name: String = "OpenStage v0.0.2",
        body: String = "Improved update awareness.",
        publishedAt: String = "2026-12-17T03:00:00Z"
    ) -> Data {
        let payload = """
        [
          {
            "tag_name": "\(tag)",
            "name": "\(name)",
            "draft": false,
            "prerelease": false,
            "target_commitish": "main",
            "published_at": "\(publishedAt)",
            "created_at": "\(publishedAt)",
            "body": "\(body)",
            "html_url": "https://github.com/sbraveyoung/openstage/releases/tag/\(tag)"
          }
        ]
        """
        return Data(payload.utf8)
    }

    private static func makeIsolatedPreferencesStore() -> (SettingsPreferencesStore, UserDefaults, String) {
        let suite = "com.openstage.update.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (SettingsPreferencesStore(userDefaults: defaults), defaults, suite)
    }

    // MARK: - Auto-Check Zero-Network, ETag 304, Coalescing & Errors

    @Test("autoCheckUpdates == false emits zero HTTP requests across startup and scheduling")
    func disabledAutoCheckEmitsZeroNetworkRequests() async throws {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        store.autoCheckUpdates = false
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON())))
        ])

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher,
            startupDelay: .milliseconds(10),
            checkInterval: .milliseconds(20)
        )
        coordinator.startAutomaticScheduling()
        try await Task.sleep(for: .milliseconds(80))
        coordinator.stopAutomaticScheduling()

        #expect(fetcher.recordedRequests.isEmpty)

        // Headless AppContainer.start() must also emit zero live HTTP requests
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let headlessFetcher = ScriptedReleaseHTTPFetcher()
        let isolatedContainer = AppContainer(
            paths: harness.paths,
            durableFile: DurableFile(),
            secretStore: harness.secretStore,
            permissionsManager: harness.permissionsManager,
            launchAtLoginManager: harness.launchAtLoginManager,
            singleInstanceCoordinator: harness.singleInstanceCoordinator,
            urlRouter: URLSchemeRouter(),
            userDefaults: harness.userDefaults,
            runtimeConfiguration: .headless,
            axClient: harness.axClient,
            skyLightBridge: harness.skyLightBridge,
            displayScreenReader: harness.displayScreenReader,
            displaySerialReader: harness.displaySerialReader,
            windowThumbnailProvider: harness.thumbnailProvider,
            browserScripting: harness.browserScripting,
            aiTransport: harness.aiTransport,
            symbolicHotKeyGuard: harness.symbolicHotKeyGuard,
            carbonHotKeyManager: harness.carbonHotKeyManager,
            eventTapManager: harness.eventTapManager,
            multitouchFrameProvider: harness.multitouchFrameProvider,
            multitouchWatcher: harness.multitouchWatcher,
            runningAppProvider: harness.runningAppProvider,
            notificationBadgeProvider: harness.notificationBadgeProvider,
            releaseHTTPFetcher: headlessFetcher
        )
        defer { isolatedContainer.shutdown() }
        await isolatedContainer.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(headlessFetcher.recordedRequests.isEmpty)
    }

    @Test("ETag 304 Not Modified preserves cached update state and sends If-None-Match without telemetry headers")
    func etagConditionalCachingAndHeaders() async {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let testClock = ScriptedClock(Date(timeIntervalSince1970: 1_797_500_000))
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(
                statusCode: 200,
                data: Self.makeReleasesJSON(tag: "v0.0.2"),
                etag: "\"etag-v002\""
            ))),
            .init(result: .success(ReleaseHTTPResponse(
                statusCode: 304,
                data: Data(),
                etag: "\"etag-v002\""
            )))
        ])

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher,
            clock: { testClock.now }
        )

        let first = await coordinator.checkForUpdates(trigger: .manual)
        guard case let .updateAvailable(firstCandidate, _) = first else {
            Issue.record("Expected updateAvailable on 200 OK, got \(first)")
            return
        }
        #expect(firstCandidate.id == "tag:0.0.2")
        #expect(store.cachedUpdateETag == "\"etag-v002\"")
        #expect(store.lastUpdateCheckDate == testClock.now)

        testClock.advance(by: 3_600)
        let second = await coordinator.checkForUpdates(trigger: .manual)
        guard case let .updateAvailable(secondCandidate, checkedAt) = second else {
            Issue.record("Expected preserved updateAvailable on 304 Not Modified, got \(second)")
            return
        }
        #expect(secondCandidate.id == "tag:0.0.2")
        #expect(checkedAt == testClock.now)
        #expect(store.lastUpdateCheckDate == testClock.now)

        let reqs = fetcher.recordedRequests
        #expect(reqs.count == 2)
        #expect(reqs[0].url?.absoluteString == "https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10")
        #expect(reqs[0].value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(reqs[0].value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
        #expect(reqs[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(reqs[0].value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(reqs[1].value(forHTTPHeaderField: "If-None-Match") == "\"etag-v002\"")
    }

    @Test("Concurrent manual checks coalesce to a single HTTP fetch")
    func singleFlightManualCheckCoalescing() async {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(
                delayNanoseconds: 60_000_000,
                result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))
            )
        ])

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher
        )

        async let r1 = coordinator.checkForUpdates(trigger: .manual)
        async let r2 = coordinator.checkForUpdates(trigger: .manual)
        async let r3 = coordinator.checkForUpdates(trigger: .manual)
        let results = await [r1, r2, r3]

        #expect(fetcher.recordedRequests.count == 1)
        for state in results {
            guard case let .updateAvailable(candidate, _) = state else {
                Issue.record("Expected coalesced updateAvailable, got \(state)")
                return
            }
            #expect(candidate.id == "tag:0.0.2")
        }
    }

    @Test("Rate limit (403/429) and offline errors stay silent on auto check and expose localized status on manual check")
    func rateLimitAndOfflineErrorMapping() async {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 403, data: Data()))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 429, data: Data()))),
            .init(result: .failure(URLError(.notConnectedToInternet)))
        ])

        var presentedCandidates: [ReleaseCandidate] = []
        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher
        )
        coordinator.onPresentReminder = { presentedCandidates.append($0) }

        let auto403 = await coordinator.checkForUpdates(trigger: .automatic)
        guard case .failed(.rateLimited, _, _) = auto403 else {
            Issue.record("Expected rateLimited error, got \(auto403)")
            return
        }
        #expect(presentedCandidates.isEmpty)

        let manual429 = await coordinator.checkForUpdates(trigger: .manual)
        guard case .failed(.rateLimited, _, _) = manual429 else {
            Issue.record("Expected rateLimited error on 429, got \(manual429)")
            return
        }

        let manualOffline = await coordinator.checkForUpdates(trigger: .manual)
        guard case .failed(.offline, _, _) = manualOffline else {
            Issue.record("Expected offline error, got \(manualOffline)")
            return
        }
    }

    // MARK: - Skip This Version & Remind Me Later

    @Test("Skip This Version suppresses automatic reminders across relaunch while manual checks reveal it")
    func skipThisVersionAndManualOverrideAcrossRelaunch() async {
        let (store1, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let fetcher1 = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2"))))
        ])
        var presented1: [ReleaseCandidate] = []
        let coord1 = ReleaseUpdateCoordinator(
            preferences: store1,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher1
        )
        coord1.onPresentReminder = { presented1.append($0) }

        _ = await coord1.checkForUpdates(trigger: .automatic)
        #expect(presented1.map(\.id) == ["tag:0.0.2"])

        coord1.skipVersion("tag:0.0.2")
        #expect(store1.skippedUpdateIdentifier == "tag:0.0.2")

        // Relaunch with new SettingsPreferencesStore backed by the same UserDefaults suite
        let store2 = SettingsPreferencesStore(userDefaults: defaults)
        #expect(store2.skippedUpdateIdentifier == "tag:0.0.2")

        let fetcher2 = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.3"))))
        ])
        var presented2: [ReleaseCandidate] = []
        let coord2 = ReleaseUpdateCoordinator(
            preferences: store2,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher2
        )
        coord2.onPresentReminder = { presented2.append($0) }

        // Automatic check suppresses skipped v0.0.2
        _ = await coord2.checkForUpdates(trigger: .automatic)
        #expect(presented2.isEmpty)

        // Manual check STILL surfaces v0.0.2 on demand
        let manualState = await coord2.checkForUpdates(trigger: .manual)
        guard case let .updateAvailable(manualCandidate, _) = manualState else {
            Issue.record("Expected manual check to surface skipped release, got \(manualState)")
            return
        }
        #expect(manualCandidate.id == "tag:0.0.2")
        #expect(presented2.map(\.id) == ["tag:0.0.2"])

        // Automatic check resumes when a still-newer release (v0.0.3) appears
        _ = await coord2.checkForUpdates(trigger: .automatic)
        #expect(presented2.map(\.id) == ["tag:0.0.2", "tag:0.0.3"])

        coord2.clearSkippedVersion()
        #expect(store2.skippedUpdateIdentifier == nil)
    }

    @Test("Remind Me Later applies 24h cooldown and opens validated browser URL on Go to Download")
    func remindMeLaterCooldownAndValidatedDownload() async {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let testClock = ScriptedClock(Date(timeIntervalSince1970: 1_797_500_000))
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2"))))
        ])
        var presentedCount = 0
        var dismissedCount = 0
        var openedURLs: [URL] = []

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher,
            clock: { testClock.now },
            urlOpener: { url in
                openedURLs.append(url)
                return true
            }
        )
        coordinator.onPresentReminder = { _ in presentedCount += 1 }
        coordinator.onDismissReminder = { dismissedCount += 1 }

        let state = await coordinator.checkForUpdates(trigger: .automatic)
        guard case let .updateAvailable(candidate, _) = state else {
            Issue.record("Expected updateAvailable")
            return
        }
        #expect(presentedCount == 1)

        // Snooze for 24h
        coordinator.remindMeLater()
        #expect(dismissedCount == 1)
        #expect(store.updateRemindLaterUntil == testClock.now.addingTimeInterval(86_400))

        // Within 24h cooldown -> suppressed on auto check, yet still visible to Menu Bar / Settings
        testClock.advance(by: 43_200)
        _ = await coordinator.checkForUpdates(trigger: .automatic)
        #expect(presentedCount == 1)
        #expect(coordinator.visibleAvailableCandidate?.id == "tag:0.0.2")

        // After 24h cooldown -> presents again
        testClock.advance(by: 43_201)
        _ = await coordinator.checkForUpdates(trigger: .automatic)
        #expect(presentedCount == 2)

        // Go to Download opens verified URL and dismisses
        #expect(coordinator.openDownload(for: candidate) == true)
        #expect(openedURLs == [URL(string: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2")!])
        #expect(dismissedCount == 2)
    }

    // MARK: - SettingsBackup Backward Compatibility & Round-Trip

    @Test("SettingsBackupDocument decodes legacy JSON lacking update fields and round-trips channel/skip")
    func settingsBackupLegacyDecodeAndRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageUpdateBackup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let baselineDoc = SettingsBackupDocument(appVersion: "0.0.1")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(baselineDoc)
        var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "updateChannelRawValue")
        obj.removeValue(forKey: "skippedUpdateIdentifier")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let legacyURL = dir.appendingPathComponent("legacy-backup.json")
        try legacyData.write(to: legacyURL)

        let service = SettingsBackupService()
        let decodedLegacy = try service.importDocument(from: legacyURL)
        #expect(decodedLegacy.updateChannelRawValue == nil)
        #expect(decodedLegacy.skippedUpdateIdentifier == nil)

        // Coordinator export/import/reset round-trip
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        harness.container.settingsViewModel.setUpdateChannel(.stableAndRollingLatest)
        harness.container.preferencesStore.skippedUpdateIdentifier = "rolling:52f52cb"

        let exportURL = dir.appendingPathComponent("roundtrip.json")
        let exported = try harness.container.settingsBackupCoordinator.exportBackup(to: exportURL)
        #expect(exported.updateChannelRawValue == UpdateChannel.stableAndRollingLatest.rawValue)
        #expect(exported.skippedUpdateIdentifier == "rolling:52f52cb")

        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.preferencesStore.updateChannel == .stableOnly)
        #expect(harness.container.preferencesStore.skippedUpdateIdentifier == nil)

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: exportURL)
        #expect(harness.container.preferencesStore.updateChannel == .stableAndRollingLatest)
        #expect(harness.container.preferencesStore.skippedUpdateIdentifier == "rolling:52f52cb")
    }

    // MARK: - Non-Activating UpdateReminderController & MenuBarManager

    @Test("UpdateReminderController uses non-activating single-layer LiquidGlassPanel and wires all three actions")
    func updateReminderPanelNonActivatingAndActions() {
        let controller = UpdateReminderController(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let candidate = ReleaseCandidate(
            id: "tag:0.0.2",
            kind: .stable,
            tagName: "v0.0.2",
            displayTitle: "v0.0.2",
            commitSHA: nil,
            publishedAt: Date(timeIntervalSince1970: 1_797_500_000),
            summaryNotes: "Added GitHub Release update awareness.",
            htmlURL: URL(string: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2")!
        )

        controller.present(candidate: candidate, language: .english)
        #expect(controller.isShowing == true)
        let panel = controller.activePanel
        #expect(panel != nil)
        #expect(panel?.canBecomeKey == false)
        #expect(panel?.canBecomeMain == false)
        #expect((panel?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue)

        func countGlass(_ view: NSView?) -> Int {
            guard let view else { return 0 }
            return (view is SystemGlassView ? 1 : 0) + view.subviews.reduce(0) { $0 + countGlass($1) }
        }
        #expect(countGlass(panel?.contentView) == 1)

        controller.dismiss()
        #expect(controller.isShowing == false)
        #expect(controller.activePanel == nil)

        var downloadedID: String?
        var snoozedID: String?
        var skippedID: String?
        controller.onDownload = { downloadedID = $0.id }
        controller.onRemindLater = { snoozedID = $0.id }
        controller.onSkipVersion = { skippedID = $0.id }

        controller.present(candidate: candidate, language: .simplifiedChinese)
        controller.triggerDownload()
        #expect(downloadedID == "tag:0.0.2")
        #expect(controller.isShowing == false)

        controller.present(candidate: candidate, language: .english)
        controller.triggerRemindLater()
        #expect(snoozedID == "tag:0.0.2")
        #expect(controller.isShowing == false)

        controller.present(candidate: candidate, language: .english)
        controller.triggerSkipVersion()
        #expect(skippedID == "tag:0.0.2")
        #expect(controller.isShowing == false)
    }

    @Test("SettingsViewModel manual check, channel selection, and UpdateSupportSettingsPanel layout render cleanly")
    func settingsViewModelAndPanelIntegration() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2"))))
        ])
        let container = AppContainer(
            paths: harness.paths,
            durableFile: DurableFile(),
            secretStore: harness.secretStore,
            permissionsManager: harness.permissionsManager,
            launchAtLoginManager: harness.launchAtLoginManager,
            singleInstanceCoordinator: harness.singleInstanceCoordinator,
            urlRouter: URLSchemeRouter(),
            userDefaults: harness.userDefaults,
            runtimeConfiguration: .headless,
            axClient: harness.axClient,
            skyLightBridge: harness.skyLightBridge,
            displayScreenReader: harness.displayScreenReader,
            displaySerialReader: harness.displaySerialReader,
            windowThumbnailProvider: harness.thumbnailProvider,
            browserScripting: harness.browserScripting,
            aiTransport: harness.aiTransport,
            symbolicHotKeyGuard: harness.symbolicHotKeyGuard,
            carbonHotKeyManager: harness.carbonHotKeyManager,
            eventTapManager: harness.eventTapManager,
            multitouchFrameProvider: harness.multitouchFrameProvider,
            multitouchWatcher: harness.multitouchWatcher,
            runningAppProvider: harness.runningAppProvider,
            notificationBadgeProvider: harness.notificationBadgeProvider,
            releaseHTTPFetcher: fetcher,
            releaseBuildStamp: BuildVersionStamp(
                shortVersion: "0.0.1",
                buildNumber: "1",
                commitSHA: "52f52cbe1da08e5b3511597fa0da25f13ef96646",
                buildTimestamp: Date(timeIntervalSince1970: 1_797_400_000)
            )
        )
        defer { container.shutdown() }
        await container.start()

        let vm = container.settingsViewModel
        vm.setUpdateChannel(.stableAndRollingLatest)
        #expect(container.preferencesStore.updateChannel == .stableAndRollingLatest)

        await vm.checkForUpdatesNow()
        #expect(fetcher.recordedRequests.count == 1)
        #expect(container.updateReminderController.isShowing == true)
        #expect(container.menuBarManager.availableUpdateCandidate?.id == "tag:0.0.2")

        container.updateReminderController.triggerSkipVersion()
        #expect(container.preferencesStore.skippedUpdateIdentifier == "tag:0.0.2")
        #expect(container.menuBarManager.availableUpdateCandidate == nil)

        vm.clearSkippedUpdate()
        #expect(container.preferencesStore.skippedUpdateIdentifier == nil)

        vm.selectedPanel = .updateSupport
        let hosting = NSHostingView(
            rootView: SettingsView(viewModel: vm, forceVisualEffectFallback: true)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 940, height: 640)
        hosting.layoutSubtreeIfNeeded()

        // Verify build_app.sh stamps OSBuildCommitSHA and OSBuildTimestamp into assembled Info.plist while keeping Resources/Info.plist clean
        let repoRoot = M8AppTestHarness.repositoryRootURL()
        let buildScriptText = try String(
            contentsOf: repoRoot.appendingPathComponent("scripts/build_app.sh"),
            encoding: .utf8
        )
        #expect(buildScriptText.contains("OSBuildCommitSHA"))
        #expect(buildScriptText.contains("OSBuildTimestamp"))
        #expect(buildScriptText.contains("/usr/libexec/PlistBuddy"))
        let staticPlistData = try Data(
            contentsOf: M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("Info.plist")
        )
        let staticPlist = try #require(
            try PropertyListSerialization.propertyList(from: staticPlistData, options: [], format: nil) as? [String: Any]
        )
        #expect(staticPlist["OSBuildCommitSHA"] == nil)
        #expect(staticPlist["OSBuildTimestamp"] == nil)
    }

    @Test("MenuBarManager exposes Check for Updates and conditional Update Available item")
    func menuBarUpdateItems() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let menuBar = harness.container.menuBarManager
        menuBar.refresh()

        let hasCheckForUpdatesItem = menuBar.menu.items.contains {
            $0.tag == MenuBarManager.MenuItemTag.checkForUpdates.rawValue
        }
        let hasUpdateAvailableItem = menuBar.menu.items.contains {
            $0.tag == MenuBarManager.MenuItemTag.updateAvailable.rawValue
        }
        #expect(hasCheckForUpdatesItem)
        #expect(!hasUpdateAvailableItem)

        let candidate = ReleaseCandidate(
            id: "tag:0.0.2",
            kind: .stable,
            tagName: "v0.0.2",
            displayTitle: "v0.0.2",
            commitSHA: nil,
            publishedAt: Date(timeIntervalSince1970: 1_797_500_000),
            summaryNotes: "Notes",
            htmlURL: URL(string: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2")!
        )
        menuBar.availableUpdateCandidate = candidate
        let updateItem = menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.updateAvailable.rawValue }
        #expect(updateItem != nil)
        #expect(updateItem?.title.contains("v0.0.2") == true)
    }

    // MARK: - Localization Parity

    @Test("All Feature 001 localization keys have 100% EN / zh-Hans parity and matching format specifiers")
    func feature001LocalizationParity() throws {
        let locDir = M8AppTestHarness.repositoryResourcesURL()
            .appendingPathComponent("Localizations", isDirectory: true)
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [locDir]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [locDir]))

        let requiredKeys = [
            "settings.update_support.channel_label",
            "settings.update_support.channel.stable_only",
            "settings.update_support.channel.stable_and_rolling",
            "settings.update_support.check_now",
            "settings.update_support.checking",
            "settings.update_support.status.up_to_date",
            "settings.update_support.status.up_to_date_checked_at",
            "settings.update_support.status.available",
            "settings.update_support.status.last_checked_never",
            "settings.update_support.status.error_offline",
            "settings.update_support.status.error_rate_limited",
            "settings.update_support.status.error_generic",
            "settings.update_support.view_update",
            "settings.update_support.retry_check",
            "settings.update_support.clear_skipped",
            "settings.update_support.skipped_fmt",
            "updates.reminder.title",
            "updates.reminder.badge.stable",
            "updates.reminder.badge.rolling",
            "updates.reminder.empty_notes",
            "updates.reminder.download_action",
            "updates.reminder.remind_later",
            "updates.reminder.skip_version",
            "updates.alert.up_to_date_title",
            "menubar.check_for_updates",
            "menubar.update_available_fmt"
        ]

        for key in requiredKeys {
            let enVal = try #require(enTable[key], "Missing EN key: \(key)")
            let zhVal = try #require(zhTable[key], "Missing zh-Hans key: \(key)")
            #expect(!enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!zhVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(enVal.components(separatedBy: "%@").count == zhVal.components(separatedBy: "%@").count)
        }
    }

    // MARK: - Review Remediation Tests (Channel Reset, WCAG Contrast, Status Banner, Cancellation Guard, Backup Sync)

    @Test("Switching updateChannel clears stale .upToDate state and resets 24h polling cooldown")
    func channelSwitchClearsStaleStateAndResetsCooldown() async throws {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let testClock = ScriptedClock(Date(timeIntervalSince1970: 1_797_500_000))
        let rollingJSON = """
        [
          {
            "tag_name": "latest",
            "name": "OpenStage Latest (abcdef1)",
            "draft": false,
            "prerelease": true,
            "target_commitish": "main",
            "published_at": "2026-12-08T02:54:07Z",
            "created_at": "2026-12-16T02:33:31Z",
            "updated_at": "2026-12-16T02:48:12Z",
            "body": "Fresh rolling build",
            "html_url": "https://github.com/sbraveyoung/openstage/releases/tag/latest"
          }
        ]
        """
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Data("[]".utf8), etag: "\"etag-stable\""))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Data(rollingJSON.utf8), etag: "\"etag-rolling\"")))
        ])

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(
                shortVersion: "0.0.1",
                buildNumber: "1",
                commitSHA: "52f52cbe1da08e5b3511597fa0da25f13ef96646",
                buildTimestamp: UpdateDateParser.parseISO8601("2026-12-15T12:00:00Z")
            ),
            fetcher: fetcher,
            startupDelay: .milliseconds(10),
            checkInterval: .seconds(86_400),
            clock: { testClock.now }
        )

        let stableState = await coordinator.checkForUpdates(trigger: .manual)
        guard case .upToDate = stableState else {
            Issue.record("Expected initial .upToDate on stableOnly, got \(stableState)")
            return
        }
        #expect(store.cachedUpdateETag == "\"etag-stable\"")
        #expect(store.lastUpdateCheckDate == testClock.now)

        // Switching channel clears ETag, cached candidate, lastUpdateCheckDate, and stale .upToDate UI state
        coordinator.handleChannelChanged(.stableAndRollingLatest)
        #expect(store.updateChannel == .stableAndRollingLatest)
        #expect(store.cachedUpdateETag == nil)
        #expect(store.cachedUpdateCandidate == nil)
        #expect(store.lastUpdateCheckDate == nil)
        #expect(coordinator.state == .idle)

        // Background scheduling checks promptly without sleeping 24h on old stable cooldown
        coordinator.startAutomaticScheduling()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (fetcher.recordedRequests.count < 2 || coordinator.isChecking || coordinator.state == .idle)
            && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        coordinator.stopAutomaticScheduling()
        #expect(fetcher.recordedRequests.count == 2)
        if case let .updateAvailable(candidate, _) = coordinator.state {
            #expect(candidate.id == "rolling:abcdef1")
        } else {
            Issue.record("Expected prompt rolling detection after channel switch, got \(coordinator.state)")
        }
    }

    @Test("Update UI light & dark WCAG 2.1 contrast meets >= 4.5:1 on destructive text and badge surfaces")
    func updateUILightAndDarkWCAGContrast() {
        typealias RGB = (r: Double, g: Double, b: Double)

        func srgb(_ color: Color) -> RGB {
            let ns = NSColor(color).usingColorSpace(.sRGB)!
            return (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
        }

        func blend(_ fg: RGB, over bg: RGB, alpha: Double) -> RGB {
            (
                alpha * fg.r + (1.0 - alpha) * bg.r,
                alpha * fg.g + (1.0 - alpha) * bg.g,
                alpha * fg.b + (1.0 - alpha) * bg.b
            )
        }

        func ratio(_ a: RGB, _ b: RGB) -> Double {
            ObsidianTheme.wcagContrastRatio(r1: a.r, g1: a.g, b1: a.b, r2: b.r, g2: b.g, b2: b.b)
        }

        // Light mode pairs
        let lPanel: RGB = (241.0 / 255.0, 245.0 / 255.0, 249.0 / 255.0)
        let lCard: RGB = (1.0, 1.0, 1.0)
        let lWell: RGB = (226.0 / 255.0, 232.0 / 255.0, 240.0 / 255.0)
        let lDestructive = srgb(ObsidianTheme.destructive(for: .light))
        let lAccentText = srgb(ObsidianTheme.accentText(for: .light))
        let lPrimary = srgb(ObsidianTheme.primaryAccent(for: .light))

        #expect(ratio(lDestructive, lPanel) >= 4.5)
        #expect(ratio(lDestructive, lCard) >= 4.5)
        #expect(ratio(lDestructive, lWell) >= 4.5)
        #expect(ratio(lAccentText, lPanel) >= 4.5)
        // GlassStatusBadge (.info/.success) fill over light panel & ObsidianKeycapBadge(highlighted: true) fill over light panel
        #expect(ratio(lAccentText, blend(lPrimary, over: lPanel, alpha: 0.12)) >= 4.5)
        #expect(ratio(lAccentText, blend(lPrimary, over: lPanel, alpha: 0.14)) >= 4.5)

        // Dark mode pairs
        let dPanel: RGB = (11.0 / 255.0, 15.0 / 255.0, 25.0 / 255.0)
        let dCard: RGB = (19.0 / 255.0, 27.0 / 255.0, 46.0 / 255.0)
        let dDestructive = srgb(ObsidianTheme.destructive(for: .dark))
        let dAccentText = srgb(ObsidianTheme.accentText(for: .dark))
        let dPrimary = srgb(ObsidianTheme.primaryAccent(for: .dark))

        #expect(ratio(dDestructive, dPanel) >= 4.5)
        #expect(ratio(dDestructive, dCard) >= 4.5)
        #expect(ratio(dAccentText, dPanel) >= 4.5)
        #expect(ratio(dAccentText, blend(dPrimary, over: dPanel, alpha: 0.18)) >= 4.5)
        #expect(ratio(dAccentText, blend(dPrimary, over: dPanel, alpha: 0.22)) >= 4.5)
    }

    @Test("SettingsViewModel.checkForUpdatesNow clears stale green statusMessage banner on .updateAvailable and .failed")
    func settingsCheckClearsStaleStatusMessageBanner() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Data("[]".utf8)))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Data("[]".utf8)))),
            .init(result: .success(ReleaseHTTPResponse(statusCode: 429, data: Data())))
        ])
        let container = AppContainer(
            paths: harness.paths,
            durableFile: DurableFile(),
            secretStore: harness.secretStore,
            permissionsManager: harness.permissionsManager,
            launchAtLoginManager: harness.launchAtLoginManager,
            singleInstanceCoordinator: harness.singleInstanceCoordinator,
            urlRouter: URLSchemeRouter(),
            userDefaults: harness.userDefaults,
            runtimeConfiguration: .headless,
            axClient: harness.axClient,
            skyLightBridge: harness.skyLightBridge,
            displayScreenReader: harness.displayScreenReader,
            displaySerialReader: harness.displaySerialReader,
            windowThumbnailProvider: harness.thumbnailProvider,
            browserScripting: harness.browserScripting,
            aiTransport: harness.aiTransport,
            symbolicHotKeyGuard: harness.symbolicHotKeyGuard,
            carbonHotKeyManager: harness.carbonHotKeyManager,
            eventTapManager: harness.eventTapManager,
            multitouchFrameProvider: harness.multitouchFrameProvider,
            multitouchWatcher: harness.multitouchWatcher,
            runningAppProvider: harness.runningAppProvider,
            notificationBadgeProvider: harness.notificationBadgeProvider,
            releaseHTTPFetcher: fetcher
        )
        defer { container.shutdown() }
        await container.start()

        let vm = container.settingsViewModel

        // 1. First check -> upToDate -> green banner set
        await vm.checkForUpdatesNow()
        #expect(vm.statusMessage != nil)

        // 2. Subsequent check -> updateAvailable -> stale green up-to-date banner cleared
        await vm.checkForUpdatesNow()
        if case .updateAvailable = vm.updateStatusSnapshot.state {
            #expect(vm.statusMessage == nil)
        } else {
            Issue.record("Expected .updateAvailable")
        }

        // 3. Up to date -> banner set, then rate-limited .failed -> stale green banner cleared
        await vm.checkForUpdatesNow()
        #expect(vm.statusMessage != nil)
        await vm.checkForUpdatesNow()
        if case .failed = vm.updateStatusSnapshot.state {
            #expect(vm.statusMessage == nil)
        } else {
            Issue.record("Expected .failed")
        }

        // 4. Switching channel also resets snapshot to .idle with nil lastCheckedAt and clears stale statusMessage
        vm.setUpdateChannel(.stableAndRollingLatest)
        #expect(vm.updateStatusSnapshot.state == .idle)
        #expect(vm.updateStatusSnapshot.lastCheckedAt == nil)
        #expect(vm.statusMessage == nil)
    }

    @Test("Cancelled inFlightTask does not clobber a newly started check's isChecking or coalesced inFlightTask")
    func cancelledInFlightTaskDoesNotClobberNewerCheck() async throws {
        let (store, defaults, suite) = Self.makeIsolatedPreferencesStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            // Task 1: finishes at ~100ms after Task 2 has already started
            .init(
                delayNanoseconds: 100_000_000,
                result: .success(ReleaseHTTPResponse(statusCode: 200, data: Data("[]".utf8)))
            ),
            // Task 2: stays active until ~600ms so we can inspect state after Task 1 exits
            .init(
                delayNanoseconds: 600_000_000,
                result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2")))
            )
        ])

        let coordinator = ReleaseUpdateCoordinator(
            preferences: store,
            buildStamp: BuildVersionStamp(shortVersion: "0.0.1", buildNumber: "1"),
            fetcher: fetcher
        )

        let task1 = Task { @MainActor in
            await coordinator.checkForUpdates(trigger: .automatic)
        }
        for _ in 0..<50 {
            if coordinator.isChecking { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.isChecking == true)

        // Disable auto-check -> cancels task 1, then immediately start manual task 2
        coordinator.handleAutoCheckSettingChanged(false)
        let task2 = Task { @MainActor in
            await coordinator.checkForUpdates(trigger: .manual)
        }
        for _ in 0..<50 {
            if coordinator.isChecking { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.isChecking == true)

        // Wait past task 1's 100ms delay while task 2 is still in-flight
        _ = await task1.value
        #expect(coordinator.isChecking == true)
        #expect(coordinator.state == .checking)

        // Another concurrent manual call must coalesce onto task 2 (not launch a 3rd HTTP request)
        let coalescedResult = await coordinator.checkForUpdates(trigger: .manual)
        let task2Result = await task2.value
        #expect(fetcher.recordedRequests.count == 2)
        if case let .updateAvailable(candidate, _) = task2Result,
           case let .updateAvailable(coalescedCandidate, _) = coalescedResult {
            #expect(candidate.id == "tag:0.0.2")
            #expect(coalescedCandidate.id == "tag:0.0.2")
        } else {
            Issue.record("Expected both coalesced callers to resolve to v0.0.2")
        }
        #expect(coordinator.isChecking == false)
    }

    @Test("Backup import applying skippedUpdateIdentifier on unchanged channel dismisses active reminder and clears menu visibility")
    func backupImportSkippedIdentifierOnUnchangedChannelDismissesReminderAndMenu() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let fetcher = ScriptedReleaseHTTPFetcher(steps: [
            .init(result: .success(ReleaseHTTPResponse(statusCode: 200, data: Self.makeReleasesJSON(tag: "v0.0.2"))))
        ])
        let container = AppContainer(
            paths: harness.paths,
            durableFile: DurableFile(),
            secretStore: harness.secretStore,
            permissionsManager: harness.permissionsManager,
            launchAtLoginManager: harness.launchAtLoginManager,
            singleInstanceCoordinator: harness.singleInstanceCoordinator,
            urlRouter: URLSchemeRouter(),
            userDefaults: harness.userDefaults,
            runtimeConfiguration: .headless,
            axClient: harness.axClient,
            skyLightBridge: harness.skyLightBridge,
            displayScreenReader: harness.displayScreenReader,
            displaySerialReader: harness.displaySerialReader,
            windowThumbnailProvider: harness.thumbnailProvider,
            browserScripting: harness.browserScripting,
            aiTransport: harness.aiTransport,
            symbolicHotKeyGuard: harness.symbolicHotKeyGuard,
            carbonHotKeyManager: harness.carbonHotKeyManager,
            eventTapManager: harness.eventTapManager,
            multitouchFrameProvider: harness.multitouchFrameProvider,
            multitouchWatcher: harness.multitouchWatcher,
            runningAppProvider: harness.runningAppProvider,
            notificationBadgeProvider: harness.notificationBadgeProvider,
            releaseHTTPFetcher: fetcher
        )
        defer { container.shutdown() }
        await container.start()

        await container.settingsViewModel.checkForUpdatesNow()
        #expect(container.preferencesStore.updateChannel == .stableOnly)
        #expect(container.updateReminderController.isShowing == true)
        #expect(container.menuBarManager.availableUpdateCandidate?.id == "tag:0.0.2")

        // Build backup on unchanged .stableOnly channel that skips tag:0.0.2
        var doc = container.settingsBackupCoordinator.makeBackupDocument()
        doc.updateChannelRawValue = UpdateChannel.stableOnly.rawValue
        doc.skippedUpdateIdentifier = "tag:0.0.2"

        try container.settingsBackupCoordinator.applyBackupDocument(doc)
        #expect(container.preferencesStore.skippedUpdateIdentifier == "tag:0.0.2")
        #expect(container.updateReminderController.isShowing == false)
        #expect(container.menuBarManager.availableUpdateCandidate == nil)
        #expect(container.settingsViewModel.updateStatusSnapshot.skippedUpdateIdentifier == "tag:0.0.2")
    }
}
