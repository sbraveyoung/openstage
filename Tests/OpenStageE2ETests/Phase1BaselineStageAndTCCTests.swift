@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 1 Baseline Stage, Layout & TCC Tests (Features #5 & #6 Baseline)", .serialized)
@MainActor
struct Phase1BaselineStageAndTCCTests {

    // MARK: - Tier 1: Baseline Functional Coverage (T1-BASE-01..02)

    @Test("T1-BASE-01: SupportedBrowser defines all 7 browsers with com.microsoft.edgemac for Edge and valid AppleScript dialects")
    func supportedBrowserSevenBrowsersAndEdgeBundleID() {
        let allBrowsers = SupportedBrowser.allCases
        #expect(allBrowsers.count == 7)
        #expect(SupportedBrowser.edge.primaryBundleID == "com.microsoft.edgemac")
        #expect(SupportedBrowser.edge.recognizedBundleIDs.contains("com.microsoft.edgemac"))
        #expect(SupportedBrowser.match(bundleIdentifier: "com.microsoft.edgemac") == .edge)

        let expectedDialects: [SupportedBrowser: AppleScriptDialect] = [
            .safari: .safari,
            .chrome: .chromium,
            .arc: .arc,
            .brave: .chromium,
            .edge: .chromium,
            .vivaldi: .chromium,
            .zenFirefox: .gecko
        ]
        let scripting = BrowserTabScripting(executor: E2EFakeAppleScriptExecutor())

        for browser in allBrowsers {
            #expect(!browser.primaryBundleID.isEmpty)
            #expect(!browser.recognizedBundleIDs.isEmpty)
            #expect(browser.recognizedBundleIDs.contains(browser.primaryBundleID))
            #expect(SupportedBrowser.match(bundleIdentifier: browser.primaryBundleID) == browser)
            #expect(browser.dialect == expectedDialects[browser])

            let saveScript = scripting.buildSaveScript(
                bundleIdentifier: browser.primaryBundleID,
                dialect: browser.dialect
            )
            #expect(saveScript.contains("tell application id \"\(browser.primaryBundleID)\""))
            switch browser.dialect {
            case .safari:
                #expect(saveScript.contains("current tab of w"))
            case .chromium:
                #expect(saveScript.contains("active tab index of w"))
            case .arc:
                #expect(saveScript.contains("active tab of w"))
            case .gecko:
                #expect(saveScript.contains("BS_WIN"))
            }

            let group = SavedBrowserTabGroupRecord(
                browserBundleID: browser.primaryBundleID,
                windowTitle: "Docs",
                tabs: [
                    SavedBrowserTabRecord(
                        urlString: "https://example.com/docs",
                        title: "Docs",
                        isPinned: false,
                        isActive: true
                    )
                ]
            )
            let restoreScript = scripting.buildRestoreScript(
                group: group,
                dialect: browser.dialect,
                activate: true
            )
            #expect(restoreScript.contains("tell application id \"\(browser.primaryBundleID)\""))
            #expect(restoreScript.contains("activate"))
            #expect(restoreScript.contains("https://example.com/docs"))
        }
    }

    @Test("T1-BASE-02: Single-monitor AppContainer layout mode cycle (.native -> .bentoBox -> .tabbedLayout -> .native) converges cleanly")
    func singleMonitorLayoutModeCycleAndNativeRestore() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 101,
            index: 1,
            uuid: "DISPLAY-PRIMARY-UUID",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let rawDisplay = RawDisplayInfo(
            displayID: monitor.displayID,
            localizedName: monitor.localizedName,
            appKitFrame: monitor.appKitFrame,
            appKitVisibleFrame: monitor.appKitVisibleFrame,
            primaryDisplayHeight: 1080,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )

        let harness = E2EM8AppHarness(
            prefix: "t1base02",
            displays: [rawDisplay],
            displayFingerprints: [monitor.displayID: monitor.fingerprint]
        )
        defer { harness.teardown() }

        let w1Frame = CGRect(x: 120, y: 120, width: 640, height: 480)
        let w2Frame = CGRect(x: 820, y: 140, width: 620, height: 500)
        let ax1 = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: 2101,
            pid: 4101,
            title: "Editor",
            frame: w1Frame,
            isFocused: true
        )
        let ax2 = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: 2102,
            pid: 4102,
            title: "Terminal",
            frame: w2Frame,
            isFocused: false
        )
        harness.axClient.setWindows([ax1], for: 4101)
        harness.axClient.setWindows([ax2], for: 4102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: 4101,
                bundleIdentifier: "com.apple.TextEdit",
                localizedName: "TextEdit",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: 4102,
                bundleIdentifier: "com.apple.Terminal",
                localizedName: "Terminal",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false

        let tracked1ID = WindowID(2101)
        let tracked2ID = WindowID(2102)
        let refreshed = await harness.container.windowTracker.refreshAll()
        #expect(refreshed.contains { $0.windowID == tracked1ID })
        #expect(refreshed.contains { $0.windowID == tracked2ID })

        let activeStage = try #require(harness.container.stageManager.activeStage)
        try await harness.container.stageManager.assignWindow(tracked1ID, toStageID: activeStage.id)
        try await harness.container.stageManager.assignWindow(tracked2ID, toStageID: activeStage.id)

        // Transition .native -> .bentoBox
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.stageManager.activeStage?.mode == .bentoBox)
        let bentoFrames = harness.axClient.setFrameHistory
        #expect(!bentoFrames.isEmpty)

        // Transition .bentoBox -> .tabbedLayout
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.stageManager.activeStage?.mode == .tabbedLayout)

        // Transition .tabbedLayout -> .native
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.stageManager.activeStage?.mode == .native)
        let restoredW1 = try harness.axClient.readWindowSnapshot(pid: 4101, windowID: tracked1ID)?.frame
        let restoredW2 = try harness.axClient.readWindowSnapshot(pid: 4102, windowID: tracked2ID)?.frame
        #expect(restoredW1 == w1Frame)
        #expect(restoredW2 == w2Frame)
    }

    // MARK: - Tier 2: Boundary & Degradation Coverage (T2-BASE-01..02)

    @Test("T2-BASE-01: PermissionsManager.resetAndRefreshPermission handles both reset=false and reset=true cleanly")
    func permissionsResetAndRefreshBoundaries() async {
        final class ResettableTCCChecker: TCCPermissionChecking, @unchecked Sendable {
            let delegate: FakeTCCChecker
            var resetReturnValue: Bool
            private(set) var resetKinds: [TCCPermissionKind] = []

            init(delegate: FakeTCCChecker, resetReturnValue: Bool) {
                self.delegate = delegate
                self.resetReturnValue = resetReturnValue
            }

            func checkAccessibility(prompt: Bool) -> Bool { delegate.checkAccessibility(prompt: prompt) }
            func checkScreenRecording() -> Bool { delegate.checkScreenRecording() }
            func requestScreenRecording() -> Bool { delegate.requestScreenRecording() }
            func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
                await delegate.checkAutomation(bundleIdentifier: bundleIdentifier, prompt: prompt)
            }
            func openSystemSettings(for kind: TCCPermissionKind) { delegate.openSystemSettings(for: kind) }
            func resetTCCPermission(for kind: TCCPermissionKind) -> Bool {
                resetKinds.append(kind)
                return resetReturnValue
            }
        }

        let fake = FakeTCCChecker(axGranted: false, screenRecordingGranted: false, automationStatus: .denied)
        let checker = ResettableTCCChecker(delegate: fake, resetReturnValue: false)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        defer { manager.stopMonitoring() }

        let first = await manager.resetAndRefreshPermission(.accessibility)
        #expect(first.accessibility == .notDetermined)
        #expect(first.automation == .denied)

        checker.resetReturnValue = true
        fake.setAXGranted(true)
        fake.setScreenRecordingGranted(true)
        fake.setAutomationStatus(.granted)

        let second = await manager.resetAndRefreshPermission(.screenRecording)
        let third = await manager.resetAndRefreshPermission(.automation)
        #expect(second.isAllGranted == true)
        #expect(third.isAllGranted == true)
        #expect(checker.resetKinds == [.accessibility, .screenRecording, .automation])
    }

    @Test("T2-BASE-02: WindowSpaceStash handles .alphaOnly + WindowFrameParker and .unavailable -> .miniaturizeHide cleanly")
    func windowSpaceStashDegradationAndFrameParking() throws {
        let workspace = E2ETempWorkspace(prefix: "t2base02")
        defer { workspace.cleanup() }

        let originalFrame = PersistedRect(x: 90, y: 110, width: 700, height: 520)

        // 1. .alphaOnly with frameParker
        let alphaBridge = E2EFakeSkyLightBridge(capabilities: .alphaOnly)
        let frameParker = E2EFakeWindowFrameParker()
        let alphaJournal = WindowStashJournal(
            journalURL: workspace.rootURL.appendingPathComponent("alpha.journal.json"),
            lockURL: workspace.rootURL.appendingPathComponent("alpha.lock"),
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let alphaStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: alphaBridge),
            journal: alphaJournal,
            frameParker: frameParker
        )
        defer { alphaStash.shutdownCleanly() }

        let wAlpha = WindowID(3001)
        let stashRes = try alphaStash.stashWindows([
            StashWindowRequest(windowID: wAlpha, pid: 5001, originalFrame: originalFrame)
        ])
        #expect(stashRes.methodUsed == .alphaOffscreenHide)
        #expect(alphaBridge.snapshot().windowAlphas[wAlpha] == 0.0)
        #expect(frameParker.snapshot().parkedWindows.contains(wAlpha))

        let restoreRes = try alphaStash.restoreWindows([wAlpha])
        #expect(restoreRes.restoredWindowIDs == [wAlpha])
        #expect(alphaBridge.snapshot().windowAlphas[wAlpha] == 1.0)
        #expect(frameParker.snapshot().restoredFrames[wAlpha] == originalFrame)

        // 2. .unavailable -> .miniaturizeHide
        let unavailableBridge = E2EFakeSkyLightBridge(capabilities: .unavailable)
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let miniJournal = WindowStashJournal(
            journalURL: workspace.rootURL.appendingPathComponent("mini.journal.json"),
            lockURL: workspace.rootURL.appendingPathComponent("mini.lock"),
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock()
        )
        let miniStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: unavailableBridge),
            journal: miniJournal,
            miniaturizer: miniaturizer
        )
        defer { miniStash.shutdownCleanly() }

        let wMini = WindowID(3002)
        let miniRes = try miniStash.stashWindows([StashWindowRequest(windowID: wMini, pid: 5002)])
        #expect(miniRes.methodUsed == .miniaturizeHide)
        #expect(miniaturizer.snapshot().miniaturizedWindows.contains(wMini))

        _ = try miniStash.restoreWindows([wMini])
        #expect(!miniaturizer.snapshot().miniaturizedWindows.contains(wMini))
        #expect(miniaturizer.snapshot().unminiaturizedHistory == [wMini])
    }
}
