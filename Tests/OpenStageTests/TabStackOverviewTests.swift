@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Full-Screen TabStack Overview", .serialized)
struct TabStackOverviewTests {
    @MainActor
    private func waitUntil(
        timeoutMs: Int = 1500,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func makeSampleSnapshot(
        displayKey: String = "disp-1",
        isTabbedMode: Bool = true,
        paneCount: Int = 3
    ) -> (snapshot: TabStackOverviewDisplaySnapshot, winIDs: [WindowID], paneIDs: [UUID]) {
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()
        let w1 = WindowID(8101)
        let w2 = WindowID(8102)
        let w3 = WindowID(8103)
        let w4 = WindowID(8104)
        let stageID = StageID()

        let pane1 = TabStackOverviewPaneItem(
            paneID: p1,
            title: "左上窗格",
            normalizedRect: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.55),
            cgFrame: CGRect(x: 0, y: 25, width: 720, height: 480),
            appKitFrame: CGRect(x: 0, y: 395, width: 720, height: 480),
            activeWindowID: w1,
            tabs: [
                TabStackOverviewTabItem(
                    windowID: w1,
                    paneID: p1,
                    appName: "轻舟",
                    title: "Workspace",
                    bundleIdentifier: "com.example.qingzhou",
                    pid: 8101,
                    isActiveInPane: true,
                    isFocused: true,
                    isHidden: false,
                    notificationBadgeLabel: nil
                ),
                TabStackOverviewTabItem(
                    windowID: w2,
                    paneID: p1,
                    appName: "Cindy",
                    title: "Chat",
                    bundleIdentifier: "com.example.cindy",
                    pid: 8102,
                    isActiveInPane: false,
                    isFocused: false,
                    isHidden: true,
                    notificationBadgeLabel: "1"
                )
            ]
        )

        let pane2 = TabStackOverviewPaneItem(
            paneID: p2,
            title: "左下窗格",
            normalizedRect: CGRect(x: 0.0, y: 0.55, width: 0.5, height: 0.45),
            cgFrame: CGRect(x: 0, y: 505, width: 720, height: 395),
            appKitFrame: CGRect(x: 0, y: 0, width: 720, height: 395),
            activeWindowID: w3,
            tabs: [
                TabStackOverviewTabItem(
                    windowID: w3,
                    paneID: p2,
                    appName: "微信",
                    title: "WeChat",
                    bundleIdentifier: "com.tencent.xinWeChat",
                    pid: 8103,
                    isActiveInPane: true,
                    isFocused: false,
                    isHidden: false,
                    notificationBadgeLabel: "3"
                )
            ]
        )

        let pane3 = TabStackOverviewPaneItem(
            paneID: p3,
            title: "右侧窗格",
            normalizedRect: CGRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0),
            cgFrame: CGRect(x: 720, y: 25, width: 720, height: 875),
            appKitFrame: CGRect(x: 720, y: 0, width: 720, height: 875),
            activeWindowID: w4,
            tabs: [
                TabStackOverviewTabItem(
                    windowID: w4,
                    paneID: p3,
                    appName: "kitty",
                    title: "zsh",
                    bundleIdentifier: "net.kovidgoyal.kitty",
                    pid: 8104,
                    isActiveInPane: true,
                    isFocused: false,
                    isHidden: false,
                    notificationBadgeLabel: nil
                )
            ]
        )

        let allPanes = [pane1, pane2, pane3]
        let selectedPanes = Array(allPanes.prefix(max(0, min(paneCount, allPanes.count))))
        let snapshot = TabStackOverviewDisplaySnapshot(
            displayKey: displayKey,
            displayID: 101,
            displayName: "Main Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            cgFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            stageID: stageID,
            stageName: "工作台 1",
            presetName: "三分格",
            isTabbedMode: isTabbedMode,
            panes: selectedPanes
        )
        return (snapshot, [w1, w2, w3, w4], [p1, p2, p3])
    }

    @Test("O1 & O2: Geometry normalizes pane rects and resolves positional localized pane titles")
    func geometryNormalizationAndPositionalTitles() {
        let container = CGRect(x: 100, y: 50, width: 1000, height: 800)
        let leftHalf = TabStackOverviewGeometry.normalizedRect(
            for: CGRect(x: 100, y: 50, width: 500, height: 800),
            in: container
        )
        #expect(abs(leftHalf.minX - 0.0) < 0.001)
        #expect(abs(leftHalf.minY - 0.0) < 0.001)
        #expect(abs(leftHalf.width - 0.5) < 0.001)
        #expect(abs(leftHalf.height - 1.0) < 0.001)

        let bottomRight = TabStackOverviewGeometry.normalizedRect(
            for: CGRect(x: 600, y: 450, width: 500, height: 400),
            in: container
        )
        #expect(abs(bottomRight.minX - 0.5) < 0.001)
        #expect(abs(bottomRight.minY - 0.5) < 0.001)
        #expect(abs(bottomRight.width - 0.5) < 0.001)
        #expect(abs(bottomRight.height - 0.5) < 0.001)

        let zeroContainer = TabStackOverviewGeometry.normalizedRect(
            for: CGRect(x: 0, y: 0, width: 100, height: 100),
            in: .zero
        )
        #expect(zeroContainer == CGRect(x: 0, y: 0, width: 1, height: 1))

        #expect(
            TabStackOverviewGeometry.resolvedPaneTitle(
                explicitTitle: "My Custom Pane",
                normalizedRect: leftHalf,
                index: 0,
                totalCount: 2,
                language: .english
            ) == "My Custom Pane"
        )
        #expect(
            TabStackOverviewGeometry.resolvedPaneTitle(
                explicitTitle: nil,
                normalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                index: 0,
                totalCount: 1,
                language: .simplifiedChinese
            ) == "主窗格"
        )
        #expect(
            TabStackOverviewGeometry.resolvedPaneTitle(
                explicitTitle: nil,
                normalizedRect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                index: 0,
                totalCount: 3,
                language: .english
            ) == "Top-Left"
        )
        #expect(
            TabStackOverviewGeometry.resolvedPaneTitle(
                explicitTitle: nil,
                normalizedRect: bottomRight,
                index: 2,
                totalCount: 4,
                language: .simplifiedChinese
            ) == "右下窗格"
        )
    }

    @Test("O4: TabStackOverviewThumbnailCache enforces LRU eviction and prunes closed window IDs")
    @MainActor
    func thumbnailCacheLRUEvictionAndPruning() {
        let cache = TabStackOverviewThumbnailCache(maxEntries: 2)
        let img1 = M5TestImages.makeSolidCGImage(red: 10)
        let img2 = M5TestImages.makeSolidCGImage(red: 20)
        let img3 = M5TestImages.makeSolidCGImage(red: 30)

        let w1 = WindowID(1)
        let w2 = WindowID(2)
        let w3 = WindowID(3)

        cache.store(img1, for: w1)
        cache.store(img2, for: w2)
        #expect(cache.count == 2)

        // Touch w1 so w2 becomes least-recently-used
        #expect(cache.image(for: w1) != nil)
        cache.store(img3, for: w3)

        #expect(cache.count == 2)
        #expect(cache.image(for: w1) != nil)
        #expect(cache.image(for: w2) == nil)
        #expect(cache.image(for: w3) != nil)

        cache.prune(keeping: [w3])
        #expect(cache.count == 1)
        #expect(cache.image(for: w1) == nil)
        #expect(cache.image(for: w3) != nil)
    }

    @Test("O5: SettingsPreferencesStore persists overview preferences and migrates legacy JSON safely")
    @MainActor
    func settingsPreferencesPersistenceAndLegacyFallback() throws {
        let suite = "com.openstage.tests.overview.prefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        do {
            let store = SettingsPreferencesStore(userDefaults: defaults)
            #expect(store.tabStackOverviewAutoShowOnMissionControl == true)
            #expect(store.tabStackOverviewPreferThumbnails == true)
            #expect(store.tabStackOverviewHotkey == TabStackOverviewDefaults.defaultHotkey)

            store.tabStackOverviewAutoShowOnMissionControl = false
            store.tabStackOverviewPreferThumbnails = false
            store.tabStackOverviewHotkey = nil
        }

        let reloaded = SettingsPreferencesStore(userDefaults: defaults)
        #expect(reloaded.tabStackOverviewAutoShowOnMissionControl == false)
        #expect(reloaded.tabStackOverviewPreferThumbnails == false)
        #expect(reloaded.tabStackOverviewHotkey == nil)

        reloaded.resetToDefaults()
        #expect(reloaded.tabStackOverviewAutoShowOnMissionControl == true)
        #expect(reloaded.tabStackOverviewPreferThumbnails == true)
        #expect(reloaded.tabStackOverviewHotkey == TabStackOverviewDefaults.defaultHotkey)

        // Legacy partial extended JSON without new keys decodes cleanly to safe defaults
        let legacyJSON = #"{"menuBarIndicatorStyleRaw":"iconAndName"}"#
        defaults.set(Data(legacyJSON.utf8), forKey: SettingsPreferencesStore.Keys.extendedPreferencesData)
        let legacyStore = SettingsPreferencesStore(userDefaults: defaults)
        #expect(legacyStore.tabStackOverviewAutoShowOnMissionControl == true)
        #expect(legacyStore.tabStackOverviewHotkey == TabStackOverviewDefaults.defaultHotkey)

        // Legacy deprecated scheme JSON ("companionDock" / "stageStripGrouped") keeps auto-show enabled; "off" disables it
        let legacyCompanionJSON = #"{"tabStackOverviewModeRaw":"companionDock","tabStackOverviewAutoShowOnMissionControl":true}"#
        defaults.set(Data(legacyCompanionJSON.utf8), forKey: SettingsPreferencesStore.Keys.extendedPreferencesData)
        #expect(SettingsPreferencesStore(userDefaults: defaults).tabStackOverviewAutoShowOnMissionControl == true)

        let legacyOffJSON = #"{"tabStackOverviewModeRaw":"off","tabStackOverviewAutoShowOnMissionControl":true}"#
        defaults.set(Data(legacyOffJSON.utf8), forKey: SettingsPreferencesStore.Keys.extendedPreferencesData)
        #expect(SettingsPreferencesStore(userDefaults: defaults).tabStackOverviewAutoShowOnMissionControl == false)
    }

    @Test("O6: HotkeyRouter tabStackOverview slot registers Carbon, deduplicates EventTap + Carbon, and keeps count 0 when nil")
    func hotkeyRouterTabStackOverviewSlot() throws {
        final class CounterBox: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)
            var count: Int { lock.withLock { $0 } }
            func increment() { lock.withLock { $0 += 1 } }
        }

        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let hotKeyGuard = SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false)
        let minimal = ShortcutPreset.builtIn(.minimal)

        let router = HotkeyRouter(
            preset: minimal,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: hotKeyGuard,
            actionDispatcher: dispatcher
        )
        let counter = CounterBox()
        router.setTabStackOverviewHandler { counter.increment() }

        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
        let baseCarbonCount = carbon.registrations.count

        // Custom hotkey synced -> +1 Carbon registration
        let overviewCombo = ShortcutKeyCombo(keyCode: 31, modifiers: [.control, .option])
        router.syncTabStackOverviewHotkey(overviewCombo)
        #expect(carbon.registrations.count == baseCarbonCount + 1)
        #expect(carbon.registrations.values.contains(overviewCombo))

        // Dispatch via EventTap then Carbon within dedup window -> fires once
        let eventTapSnapshot = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: overviewCombo.keyCode,
            modifiers: overviewCombo.modifiers,
            isAutoRepeat: false,
            timestamp: 100.0
        )
        #expect(router.handleEventTapSnapshot(eventTapSnapshot) == .consume)
        #expect(counter.count == 1)

        #expect(carbon.trigger(combo: overviewCombo) == true)
        #expect(counter.count == 1)

        // Auto-repeat must not toggle again
        let repeatSnapshot = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: overviewCombo.keyCode,
            modifiers: overviewCombo.modifiers,
            isAutoRepeat: true,
            timestamp: 100.05
        )
        #expect(router.handleEventTapSnapshot(repeatSnapshot) == .consume)
        #expect(counter.count == 1)

        // Clearing hotkey returns Carbon count to exact baseline
        router.syncTabStackOverviewHotkey(nil)
        #expect(carbon.registrations.count == baseCarbonCount)
        router.stop()
    }

    @Test("O7: TabStackOverviewController handles show, hover preview, keyboard navigation, badge updates, and empty state")
    @MainActor
    func overviewControllerLifecycleHoverKeyboardAndBadges() async {
        let thumbImg = M5TestImages.makeSolidCGImage(red: 40, green: 200, blue: 120)
        let thumbs = FakeWindowThumbnailProvider(defaultImage: thumbImg)
        let controller = TabStackOverviewController(
            thumbnailProvider: thumbs,
            permissionCheck: { true },
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let (snapshot, winIDs, paneIDs) = makeSampleSnapshot(isTabbedMode: true, paneCount: 3)
        var selectedCalls: [(WindowID, UUID)] = []
        var dismissExits: [Bool] = []

        controller.onSelectWindow = { wid, paneID, _, _, _ in
            selectedCalls.append((wid, paneID))
        }
        controller.onDismissRequested = { exitMC in
            dismissExits.append(exitMC)
            controller.dismiss()
        }

        controller.show(
            snapshots: [snapshot],
            preferredDisplayKey: snapshot.displayKey,
            preferThumbnails: true,
            openedByMissionControl: true
        )
        #expect(controller.isShowing == true)
        #expect(controller.viewModel.selectedSnapshot?.panes.count == 3)

        await waitUntil {
            controller.viewModel.thumbnails[winIDs[0]] != nil
        }
        #expect(controller.thumbnailCache.image(for: winIDs[0]) != nil)

        // Hover hidden window updates previewed window in pane 0
        controller.setHoveredWindow(winIDs[1], inPane: paneIDs[0])
        #expect(controller.viewModel.hoveredWindowIDByPaneID[paneIDs[0]] == winIDs[1])

        // Keyboard navigation Tab -> Return selects target window
        #expect(controller.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 48)) == .consume)
        #expect(controller.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 48)) == .consume)
        #expect(controller.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 36)) == .consume)
        await waitUntil { !selectedCalls.isEmpty }
        #expect(!selectedCalls.isEmpty)

        // Update notification badges removes dot live
        controller.updateNotificationBadges([winIDs[2]: "7"])
        let updatedPane1 = controller.viewModel.selectedSnapshot?.panes.first(where: { $0.paneID == paneIDs[1] })
        #expect(updatedPane1?.tabs.first?.notificationBadgeLabel == "7")

        // Esc dismisses and requests Mission Control exit when opened by Mission Control
        #expect(controller.handleEventTapSnapshot(EventTapEventSnapshot(kind: .keyDown, keyCode: 53)) == .consume)
        await waitUntil { !controller.isShowing }
        #expect(dismissExits == [true])

        // Empty non-tabbed snapshot shows cleanly with isTabbedMode == false
        let (emptySnap, _, _) = makeSampleSnapshot(isTabbedMode: false, paneCount: 0)
        controller.show(snapshots: [emptySnap], preferThumbnails: true, openedByMissionControl: false)
        #expect(controller.isShowing == true)
        #expect(controller.viewModel.selectedSnapshot?.isTabbedMode == false)
        controller.dismiss()
        #expect(controller.isShowing == false)
    }

    @Test("O8: AppContainer auto-shows TabStack Overview on Mission Control, respects auto-show toggle, selects hidden tabs while clearing badges, arbitrates HUDs, and exposes MenuBar item")
    @MainActor
    func appContainerTabStackOverviewEndToEnd() async throws {
        let suiteName = "com.openstage.o10.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageO10-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: rootURL)
        }

        let axClient = FakeAXClient()
        let skyLight = FakeSkyLightBridge()
        skyLight.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = true
        }
        let runningApps = FakeRunningApplicationProvider()
        let badgeProvider = FakeAppNotificationBadgeProvider(initialBadges: ["com.example.cindy": "2"])
        let exposureSampler = FakeDesktopExposureSampler(initialState: .none)
        let exposureMonitor = DesktopExposureMonitor(sampler: exposureSampler)
        let thumbs = FakeWindowThumbnailProvider(defaultImage: M5TestImages.makeSolidCGImage())

        let pidA: pid_t = 9701
        let pidB: pid_t = 9702
        let wA = WindowID(97011)
        let wB = WindowID(97021)

        runningApps.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.qz", localizedName: "Qingzhou", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.cindy", localizedName: "Cindy", isRegularActivationPolicy: true, isActive: false)
        ])
        axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 1000), isMain: true, isFocused: true)
        ], for: pidA)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Cindy", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 1000), isMain: true, isFocused: false)
        ], for: pidB)

        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]

        let paths = AppSupportPaths(rootURL: rootURL)
        let container = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: PermissionsManager(
                checker: FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true, automationStatus: .granted),
                observeSystemNotifications: false
            ),
            launchAtLoginManager: LaunchAtLoginManager(service: FakeLaunchAtLoginService(initialStatus: .notRegistered)),
            singleInstanceCoordinator: SingleInstanceCoordinator(lock: FakeSingleInstanceLock(), transport: InMemorySingleInstanceTransport()),
            symbolLoader: CustomSymbolLoader(searchDirectories: [M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)]),
            urlRouter: URLSchemeRouter(),
            userDefaults: defaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: axClient,
            skyLightBridge: skyLight,
            displayScreenReader: FakeDisplayScreenReader(displays: displays),
            displaySerialReader: FakeDisplayHardwareSerialReader(fingerprints: [101: DisplayFingerprint(displayUUID: "disp-101")]),
            windowThumbnailProvider: thumbs,
            browserScripting: BrowserTabScripting(executor: FakeAppleScriptExecutor()),
            aiTransport: FakeAIStagingTransport(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false, persistenceURL: rootURL.appendingPathComponent("shk.json")),
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: FakeMultitouchFrameProvider(),
            multitouchWatcher: FakeMultitouchDeviceWatcher(),
            runningAppProvider: runningApps,
            notificationBadgeProvider: badgeProvider,
            desktopExposureMonitor: exposureMonitor
        )
        container.preferencesStore.springAnimationEnabled = false

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        _ = await container.notificationBadgeMonitor.refreshNowAsync()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var initialStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        initialStates[paneID]?.windowIDs = [wA, wB]
        initialStates[paneID]?.activeTabIndex = 0
        initialStates[paneID]?.mruWindowIDs = [wA, wB]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: initialStates, activeWindowID: wA)

        // MenuBar contains TabStack Overview action (without deprecated mode switcher submenu)
        container.menuBarManager.refresh()
        #expect(container.menuBarManager.menu.items.contains { $0.tag == MenuBarManager.MenuItemTag.openTabStackOverview.rawValue })

        // Auto-shows on Mission Control enter and auto-dismisses on exit
        exposureSampler.setState(.missionControl)
        _ = exposureMonitor.evaluateNow()
        await waitUntil { container.tabStackOverviewController.isShowing }
        #expect(container.tabStackOverviewController.openedByMissionControl == true)
        #expect(container.foregroundCommandArbiter.activeSurface == .tabStackOverview)

        exposureSampler.setState(.none)
        _ = exposureMonitor.evaluateNow()
        await waitUntil { !container.desktopExposureMonitor.isExposureActive && !container.tabStackOverviewController.isShowing }

        // Respects tabStackOverviewAutoShowOnMissionControl = false
        container.preferencesStore.tabStackOverviewAutoShowOnMissionControl = false
        exposureSampler.setState(.missionControl)
        _ = exposureMonitor.evaluateNow()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(container.tabStackOverviewController.isShowing == false)
        exposureSampler.setState(.none)
        _ = exposureMonitor.evaluateNow()
        await waitUntil { !container.desktopExposureMonitor.isExposureActive }

        // Arbiter serialization: manual Overview on desktop is dismissed when Switcher opens
        container.presentTabStackOverview(openedByMissionControl: false)
        #expect(container.tabStackOverviewController.isShowing == true)
        #expect(container.foregroundCommandArbiter.activeSurface == .tabStackOverview)
        #expect(container.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(container.tabStackOverviewController.isShowing == false)
        container.switcherController.dismiss()

        // Selecting hidden Cindy from Overview switches pane tab and clears red badge
        await container.selectWindowFromTabStackOverview(
            windowID: wB,
            paneID: paneID,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: false
        )
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wB)
        #expect(container.notificationBadgeMonitor.badgeLabel(forBundleIdentifier: "com.example.cindy") == nil)
    }

    @Test("O9: LiveDesktopExposureSampler supports zh-Hans Dock PID matching, excludes auto-hidden full-screen Dock, and detects macOS 27 WindowManager Mission Control")
    func liveExposureSamplerChineseDockAndMacOS27WindowManager() {
        let screens = [CGRect(x: 0, y: 0, width: 2560, height: 1440)]
        let dockPID: pid_t = 1403
        let wmPID: pid_t = 1035

        // Auto-hidden full-screen Dock window on zh-Hans macOS 27.2.1 MUST enter baseline and MUST NOT trigger .missionControl even without baseline
        let autoHiddenDockWindow: [[String: Any]] = [[
            kCGWindowOwnerPID as String: dockPID,
            kCGWindowOwnerName as String: "程序坞",
            kCGWindowNumber as String: 47,
            kCGWindowLayer as String: 20,
            kCGWindowAlpha as String: 1.0,
            kCGWindowName as String: "Dock",
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
        ]]
        let baseline = LiveDesktopExposureSampler.extractPersistentDockSurfaceIDs(
            from: autoHiddenDockWindow,
            dockPIDs: [dockPID]
        )
        #expect(baseline.contains(47))
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                autoHiddenDockWindow,
                screenBounds: screens,
                persistentDockSurfaceIDs: [],
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .none
        )

        // Spoofed owner="Dock" with unrelated PID must be ignored when dockPIDs is provided
        let spoofedDock: [[String: Any]] = [[
            kCGWindowOwnerPID as String: pid_t(9999),
            kCGWindowOwnerName as String: "Dock",
            kCGWindowNumber as String: 999,
            kCGWindowLayer as String: 18,
            kCGWindowAlpha as String: 1.0,
            kCGWindowName as String: "Mission Control",
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                spoofedDock,
                screenBounds: screens,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .none
        )

        // Real macOS 27.2.1 idle desktop (WindowManager Wallpaper + Fullscreen Backdrop + Highlight Overlay) -> .none
        let macOS27Idle: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: wmPID,
                kCGWindowOwnerName as String: "WindowManager",
                kCGWindowNumber as String: 16,
                kCGWindowLayer as String: -2147483624,
                kCGWindowAlpha as String: 1.0,
                kCGWindowName as String: "Wallpaper",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
            ],
            [
                kCGWindowOwnerPID as String: wmPID,
                kCGWindowOwnerName as String: "WindowManager",
                kCGWindowNumber as String: 67284,
                kCGWindowLayer as String: -2147483622,
                kCGWindowAlpha as String: 1.0,
                kCGWindowName as String: "Fullscreen Backdrop",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
            ],
            [
                kCGWindowOwnerPID as String: wmPID,
                kCGWindowOwnerName as String: "WindowManager",
                kCGWindowNumber as String: 89337,
                kCGWindowLayer as String: 2,
                kCGWindowAlpha as String: 1.0,
                kCGWindowName as String: "Window Highlight Overlay",
                kCGWindowBounds as String: CGRect(x: 437, y: 362, width: 129, height: 90).dictionaryRepresentation
            ]
        ]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                macOS27Idle,
                screenBounds: screens,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .none
        )

        // Real macOS 27.2.1 Mission Control capture: Dock id=47 + WindowManager ExposeShieldWindow (layer 19) + Spaces Bar (layer 14)
        let macOS27MissionControl: [[String: Any]] = autoHiddenDockWindow + [
            [
                kCGWindowOwnerPID as String: wmPID,
                kCGWindowOwnerName as String: "WindowManager",
                kCGWindowNumber as String: 89328,
                kCGWindowLayer as String: 19,
                kCGWindowAlpha as String: 1.0,
                kCGWindowName as String: "ExposeShieldWindow",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
            ],
            [
                kCGWindowOwnerPID as String: wmPID,
                kCGWindowOwnerName as String: "WindowManager",
                kCGWindowNumber as String: 89329,
                kCGWindowLayer as String: 14,
                kCGWindowAlpha as String: 1.0,
                kCGWindowName as String: "Spaces Bar",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 202).dictionaryRepresentation
            ]
        ]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                macOS27MissionControl,
                screenBounds: screens,
                persistentDockSurfaceIDs: baseline,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .missionControl
        )

        // Localized zh-Hans Dock exposure names on macOS 14–26
        let zhMissionControl: [[String: Any]] = [[
            kCGWindowOwnerPID as String: dockPID,
            kCGWindowOwnerName as String: "程序坞",
            kCGWindowNumber as String: 701,
            kCGWindowLayer as String: 18,
            kCGWindowAlpha as String: 1.0,
            kCGWindowName as String: "调度中心",
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                zhMissionControl,
                screenBounds: screens,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .missionControl
        )

        let zhShowDesktop: [[String: Any]] = [[
            kCGWindowOwnerPID as String: dockPID,
            kCGWindowOwnerName as String: "程序坞",
            kCGWindowNumber as String: 702,
            kCGWindowLayer as String: 20,
            kCGWindowAlpha as String: 1.0,
            kCGWindowName as String: "显示桌面",
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                zhShowDesktop,
                screenBounds: screens,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .showDesktop
        )

        let zhAppWindows: [[String: Any]] = [[
            kCGWindowOwnerPID as String: dockPID,
            kCGWindowOwnerName as String: "程序坞",
            kCGWindowNumber as String: 703,
            kCGWindowLayer as String: 18,
            kCGWindowAlpha as String: 1.0,
            kCGWindowName as String: "应用程序窗口",
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 2560, height: 1440).dictionaryRepresentation
        ]]
        #expect(
            LiveDesktopExposureSampler.classifyWindowList(
                zhAppWindows,
                screenBounds: screens,
                dockPIDs: [dockPID],
                windowManagerPIDs: [wmPID]
            ) == .applicationWindows
        )
    }

    @Test("O10: DesktopExposureMonitor emits state transitions from .nativeFullscreenTransition to .missionControl and auto-shows TabStack Overview")
    @MainActor
    func stateTransitionFromSpaceSettleToMissionControlOpensOverview() async throws {
        final class BoolRecorder: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[Bool]>(initialState: [])
            var values: [Bool] { lock.withLock { $0 } }
            func record(_ value: Bool) { lock.withLock { $0.append(value) } }
        }
        final class StateRecorder: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[DesktopExposureState]>(initialState: [])
            var values: [DesktopExposureState] { lock.withLock { $0 } }
            func record(_ state: DesktopExposureState) { lock.withLock { $0.append(state) } }
        }

        let clock = MutableClock()
        let exposureSampler = FakeDesktopExposureSampler(initialState: .none)
        let exposureMonitor = DesktopExposureMonitor(
            sampler: exposureSampler,
            spaceTransitionSettleDuration: 0.45,
            now: { clock.now }
        )

        let boolRecorder = BoolRecorder()
        let stateRecorder = StateRecorder()
        let boolTok = exposureMonitor.addObserver { boolRecorder.record($0) }
        let stateTok = exposureMonitor.addStateObserver { stateRecorder.record($0) }
        defer {
            exposureMonitor.removeObserver(boolTok)
            exposureMonitor.removeObserver(stateTok)
        }

        let suiteName = "com.openstage.o10state.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("OpenStageO10State-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: rootURL)
        }

        let axClient = FakeAXClient()
        let runningApps = FakeRunningApplicationProvider()
        let pidA: pid_t = 9751
        let wA = WindowID(97511)
        runningApps.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.stateA", localizedName: "StateA", isRegularActivationPolicy: true, isActive: true)
        ])
        axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 1000), isMain: true, isFocused: true)
        ], for: pidA)
        let displays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]

        let container = AppContainer(
            paths: AppSupportPaths(rootURL: rootURL),
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: PermissionsManager(
                checker: FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true, automationStatus: .granted),
                observeSystemNotifications: false
            ),
            launchAtLoginManager: LaunchAtLoginManager(service: FakeLaunchAtLoginService(initialStatus: .notRegistered)),
            singleInstanceCoordinator: SingleInstanceCoordinator(lock: FakeSingleInstanceLock(), transport: InMemorySingleInstanceTransport()),
            symbolLoader: CustomSymbolLoader(searchDirectories: [M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)]),
            urlRouter: URLSchemeRouter(),
            userDefaults: defaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: axClient,
            skyLightBridge: FakeSkyLightBridge(),
            displayScreenReader: FakeDisplayScreenReader(displays: displays),
            displaySerialReader: FakeDisplayHardwareSerialReader(fingerprints: [101: DisplayFingerprint(displayUUID: "disp-101")]),
            windowThumbnailProvider: FakeWindowThumbnailProvider(defaultImage: M5TestImages.makeSolidCGImage()),
            browserScripting: BrowserTabScripting(executor: FakeAppleScriptExecutor()),
            aiTransport: FakeAIStagingTransport(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false, persistenceURL: rootURL.appendingPathComponent("shk.json")),
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: FakeMultitouchFrameProvider(),
            multitouchWatcher: FakeMultitouchDeviceWatcher(),
            runningAppProvider: runningApps,
            notificationBadgeProvider: FakeAppNotificationBadgeProvider(),
            desktopExposureMonitor: exposureMonitor
        )
        container.preferencesStore.springAnimationEnabled = false

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var initialStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        initialStates[paneID]?.windowIDs = [wA]
        initialStates[paneID]?.activeTabIndex = 0
        initialStates[paneID]?.mruWindowIDs = [wA]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: initialStates, activeWindowID: wA)

        // Space transition fires first (active=true, state=.nativeFullscreenTransition)
        exposureMonitor.notifyActiveSpaceDidChange()
        #expect(exposureMonitor.activeState == .nativeFullscreenTransition)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(container.tabStackOverviewController.isShowing == false)

        // While settle window is still active, Mission Control arrives (active stays true, state transitions -> .missionControl)
        exposureSampler.setState(.missionControl)
        _ = exposureMonitor.evaluateNow()
        await waitUntil { container.tabStackOverviewController.isShowing }
        #expect(container.tabStackOverviewController.isShowing == true)
        #expect(container.tabStackOverviewController.openedByMissionControl == true)

        // Exit Mission Control after settle window expires -> returns to .none and dismisses overview
        clock.advance(by: 0.60)
        exposureSampler.setState(.none)
        _ = exposureMonitor.evaluateNow()
        await waitUntil { !container.tabStackOverviewController.isShowing }

        #expect(boolRecorder.values == [true, false])
        #expect(stateRecorder.values == [.nativeFullscreenTransition, .missionControl, .none])
    }

    @Test("O11: Overview snapshots mirror all four tab bar placements (top/bottom/left/right) and expose onSetTabBarPlacement")
    @MainActor
    func overviewMirrorsFourSideTabBarPlacement() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidA: pid_t = 9841
        let wA = WindowID(98411)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.place", localizedName: "PlaceApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 800), isMain: true, isFocused: true)
        ], for: pidA)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        container.preferencesStore.bentoSinglePaneVerticalTabs = false

        for side in PresetTabBarPlacement.allCases {
            container.presetPaneTabOverlayController.onSetTabBarPlacement?(side)
            #expect(container.preferencesStore.bentoTabBarPlacement == side)
            let snap = try #require(container.buildTabStackOverviewSnapshots().first)
            #expect(!snap.panes.isEmpty)
            for pane in snap.panes {
                #expect(pane.tabBarPlacement == side)
            }
        }
    }

    @Test("O12: Overview includes floating windows, navigates into them via keyboard, and selects them without inserting into any pane")
    @MainActor
    func overviewShowsNavigatesAndSelectsFloatingWindowsWithoutTabbing() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidTabbed: pid_t = 9851
        let pidFloat: pid_t = 9852
        let wTabbed = WindowID(98511)
        let wFloat = WindowID(98521)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTabbed, bundleIdentifier: "com.example.tabbed", localizedName: "TabbedApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidFloat, bundleIdentifier: "com.example.float", localizedName: "FloatApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTabbed, pid: pidTabbed, title: "Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 800), isMain: true, isFocused: true)
        ], for: pidTabbed)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFloat, pid: pidFloat, title: "Floating Note", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 180, width: 480, height: 360), isMain: true, isFocused: false)
        ], for: pidFloat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wTabbed]
        states[paneID]?.activeTabIndex = 0
        container.bentoPaneStatesByStageDisplay[sdKey] = states

        let snap = try #require(container.buildTabStackOverviewSnapshots().first)
        #expect(snap.floatingWindows.count == 1)
        #expect(snap.floatingWindows.first?.windowID == wFloat)
        #expect(snap.floatingWindows.first?.isFloating == true)
        #expect(snap.floatingWindows.first?.paneID == TabStackOverviewDefaults.floatingPaneID)
        #expect(snap.totalWindowCount == 2)

        // Keyboard traversal walks pane tabs then floating windows and wraps cleanly
        #expect(
            TabStackOverviewGeometry.nextFocusTarget(
                in: snap.panes,
                floatingWindows: snap.floatingWindows,
                current: wTabbed,
                delta: 1
            ) == wFloat
        )
        #expect(
            TabStackOverviewGeometry.nextFocusTarget(
                in: snap.panes,
                floatingWindows: snap.floatingWindows,
                current: wFloat,
                delta: 1
            ) == wTabbed
        )

        // Selecting floating window focuses it WITHOUT absorbing it into any pane tab list
        await container.selectWindowFromTabStackOverview(
            windowID: wFloat,
            paneID: TabStackOverviewDefaults.floatingPaneID,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: false
        )
        let allPaneWIDs = Set((container.bentoPaneStatesByStageDisplay[sdKey]?.values ?? [:].values).flatMap(\.windowIDs))
        #expect(allPaneWIDs == [wTabbed])
        #expect(!allPaneWIDs.contains(wFloat))
    }

    @Test("O13: Retina thumbnail target sizing upgrades blurry live previews while preserving cached hidden-tab previews")
    @MainActor
    func retinaThumbnailUpgradePreservesHiddenCache() async throws {
        let size2x = TabStackOverviewDefaults.resolvedThumbnailMaxPixelSize(
            forDisplayFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            backingScaleFactor: 2.0
        )
        #expect(size2x.width >= 1920)
        #expect(size2x.height >= 1200)
        #expect(size2x.width <= 2400)
        #expect(size2x.height <= 1500)

        let blurryImg = try #require(makeSolidCGImage(width: 640, height: 420))
        let sharpImg = try #require(makeSolidCGImage(width: 1920, height: 1200))
        let narrowPortraitImg = try #require(makeSolidCGImage(width: 500, height: 1300))
        #expect(TabStackOverviewDefaults.needsHighResUpgrade(blurryImg, targetMaxSize: size2x))
        #expect(!TabStackOverviewDefaults.needsHighResUpgrade(sharpImg, targetMaxSize: size2x))
        #expect(!TabStackOverviewDefaults.needsHighResUpgrade(narrowPortraitImg, targetMaxSize: size2x))

        let wVisible = WindowID(98601)
        let wHidden = WindowID(98602)
        let paneID = UUID()
        let stageID = StageID()

        let provider = FakeWindowThumbnailProvider(defaultImage: nil)
        provider.setThumbnail(sharpImg, for: wVisible)
        // wHidden returns nil on live capture (simulating an app-hidden tab)
        let controller = TabStackOverviewController(
            thumbnailProvider: provider,
            permissionCheck: { true },
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        controller.thumbnailCache.store(blurryImg, for: wVisible)
        controller.thumbnailCache.store(blurryImg, for: wHidden)

        let snap = TabStackOverviewDisplaySnapshot(
            displayKey: "disp-main",
            displayID: 1,
            displayName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            cgFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            stageID: stageID,
            stageName: "Stage 1",
            presetName: "Single",
            isTabbedMode: true,
            panes: [
                TabStackOverviewPaneItem(
                    paneID: paneID,
                    title: "Main",
                    normalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                    cgFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                    appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                    activeWindowID: wVisible,
                    tabs: [
                        TabStackOverviewTabItem(windowID: wVisible, paneID: paneID, appName: "Visible", title: "V", bundleIdentifier: "com.ex.v", pid: 1, isActiveInPane: true, isFocused: true, isHidden: false),
                        TabStackOverviewTabItem(windowID: wHidden, paneID: paneID, appName: "Hidden", title: "H", bundleIdentifier: "com.ex.h", pid: 2, isActiveInPane: false, isFocused: false, isHidden: true)
                    ],
                    tabBarPlacement: .right
                )
            ]
        )

        controller.show(snapshots: [snap], preferThumbnails: true, openedByMissionControl: false)
        await waitUntil {
            controller.viewModel.thumbnails[wVisible]?.width == 1920
        }
        #expect(controller.viewModel.thumbnails[wVisible]?.width == 1920)
        // Cached thumbnail of hidden tab MUST remain intact (never evicted or overwritten with nil)
        #expect(controller.viewModel.thumbnails[wHidden]?.width == 640)
        controller.teardown()
    }

    private func makeSolidCGImage(width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    @Test("O14: Overview discovers excluded/popup apps, non-resizable AXDialog stage floats, and on-screen WindowServer accessory/cooldown floats while rejecting system chrome and Finder desktop")
    @MainActor
    func overviewDiscoversAllFloatingSourcesAndFiltersNoise() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidTab: pid_t = 9881
        let pidDialog: pid_t = 9882
        let pidExcluded: pid_t = 9883
        let pidFinder: pid_t = 9884
        let pidInactive: pid_t = 9885

        let wTab = WindowID(98811)
        let wDialog = WindowID(98821)
        let wExcluded = WindowID(98831)
        let wFinderDesktop = WindowID(98841)
        let wInactive = WindowID(98851)

        // Exclude com.example.excludedFloat so StageManager never puts it in stage.windows (still visible on desktop!)
        try container.stageExcludedApps.add(bundleIdentifier: "com.example.excludedfloat")

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTab, bundleIdentifier: "com.example.tabmain", localizedName: "TabMain", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidDialog, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidExcluded, bundleIdentifier: "com.example.excludedfloat", localizedName: "FloatingTool", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "访达", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidInactive, bundleIdentifier: "com.example.otherstage", localizedName: "OtherStageApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTab, pid: pidTab, title: "Editor", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 960, height: 800), isMain: true, isFocused: true)
        ], for: pidTab)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDialog, pid: pidDialog, title: "语音聊天", role: "AXWindow", subrole: "AXDialog", frame: CGRect(x: 800, y: 120, width: 360, height: 640), isMain: false, isFocused: false, isResizable: true)
        ], for: pidDialog)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExcluded, pid: pidExcluded, title: "Quick Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 420, y: 200, width: 420, height: 340), isMain: true, isFocused: false)
        ], for: pidExcluded)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinderDesktop, pid: pidFinder, title: "", role: "AXWindow", subrole: "", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: false, isFocused: false)
        ], for: pidFinder)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wInactive, pid: pidInactive, title: "Hidden Stage", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 600, height: 480), isMain: true, isFocused: false)
        ], for: pidInactive)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        let stage2 = try await container.stageManager.createStage(name: "Inactive", mode: .tabbedLayout, switchToNewStage: false)
        _ = try await container.stageManager.assignWindow(wInactive, toStageID: stage2.id)
        _ = try await container.stageManager.assignWindow(wDialog, toStageID: stage1ID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        let paneID = try #require(states.keys.first)
        for key in states.keys {
            states[key]?.windowIDs = []
            states[key]?.activeTabIndex = 0
        }
        states[paneID]?.windowIDs = [wTab]
        states[paneID]?.activeTabIndex = 0
        container.bentoPaneStatesByStageDisplay[sdKey] = states

        let snap = try #require(container.buildTabStackOverviewSnapshots().first)
        let floatingIDs = Set(snap.floatingWindows.map(\.windowID))
        #expect(floatingIDs.contains(wDialog))
        #expect(floatingIDs.contains(wExcluded))
        #expect(!floatingIDs.contains(wTab))
        #expect(!floatingIDs.contains(wFinderDesktop))
        #expect(!floatingIDs.contains(wInactive))

        // Verify live WindowServer fallback filter keeps real accessory/cooldown floats and strips Dock/WindowManager/1x1/Finder desktop
        func wsEntry(wid: UInt32, pid: Int32, layer: Int = 0, on: Bool = true, alpha: Double = 1.0, owner: String, name: String, rect: CGRect) -> [String: Any] {
            [
                kCGWindowNumber as String: NSNumber(value: wid),
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: layer),
                kCGWindowIsOnscreen as String: NSNumber(value: on),
                kCGWindowAlpha as String: NSNumber(value: alpha),
                kCGWindowOwnerName as String: owner,
                kCGWindowName as String: name,
                kCGWindowBounds as String: rect.dictionaryRepresentation
            ]
        }
        let sampleList: [[String: Any]] = [
            wsEntry(wid: 1001, pid: 501, owner: "Bob", name: "翻译", rect: CGRect(x: 400, y: 200, width: 420, height: 320)),
            wsEntry(wid: 1002, pid: 502, owner: "程序坞", name: "Dock", rect: mon.frame),
            wsEntry(wid: 1003, pid: 503, owner: "WindowManager", name: "Wallpaper", rect: mon.frame),
            wsEntry(wid: 1004, pid: 504, owner: "BetterDisplay", name: "", rect: CGRect(x: 0, y: 1439, width: 1, height: 1)),
            wsEntry(wid: 1005, pid: 505, owner: "访达", name: "", rect: mon.frame),
            wsEntry(wid: 1006, pid: 505, owner: "访达", name: "下载", rect: CGRect(x: 300, y: 160, width: 820, height: 540)),
            wsEntry(wid: 1007, pid: 999, owner: "OpenStage", name: "", rect: CGRect(x: 0, y: 30, width: 944, height: 30)),
            wsEntry(wid: 1008, pid: 506, on: false, owner: "Typora", name: "Closed.md", rect: CGRect(x: 200, y: 100, width: 900, height: 700)),
            wsEntry(wid: 1009, pid: 507, owner: "微信", name: "语音聊天", rect: CGRect(x: 900, y: 120, width: 360, height: 640))
        ]
        let bundles: [pid_t: String] = [
            501: "com.ripperhe.Bob",
            502: "com.apple.dock",
            503: "com.apple.WindowManager",
            504: "pro.betterdisplay.BetterDisplay",
            505: "com.apple.finder",
            506: "abnerworks.Typora",
            507: "com.tencent.xinWeChat",
            999: "com.openstage.macos"
        ]
        let filtered = AppContainer.filterOnScreenFloatingWindowInfos(
            sampleList,
            excludedWindowIDs: [WindowID(9999)],
            selfPID: 999,
            targetMonitorKey: mon.stableKey,
            monitors: [mon],
            bundleIdentifierLookup: { bundles[$0] },
            isEligibleActivationPolicy: { _ in true }
        )
        #expect(filtered.map(\.windowID) == [WindowID(1001), WindowID(1006), WindowID(1009)])
    }

    @Test("O15: Selecting same-PID floating window from Mission Control overview records stage focus, survives post-exit retile, and hides inactive sibling tab when unhiding")
    @MainActor
    func selectingFloatingSamePIDWindowSurvivesExposureRecoveryRetile() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        harness.skyLightBridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = true
        }

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidMowen: pid_t = 9891
        let pidWeChat: pid_t = 9892
        let wMowen = WindowID(98911)
        let wWeChat = WindowID(98921)
        let wMiniFloat = WindowID(98922) // 知识星球 (floating, same PID as 微信)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMowen, bundleIdentifier: "cn.mowen.desktop", localizedName: "墨问", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMowen, pid: pidMowen, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 448, y: 236, width: 1400, height: 800), isMain: true, isFocused: false)
        ], for: pidMowen)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 448, y: 236, width: 1400, height: 800), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMiniFloat, pid: pidWeChat, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 448, y: 236, width: 829, height: 800), isMain: false, isFocused: false)
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "Main",
                windowIDs: [wMowen, wWeChat],
                activeTabIndex: 1,
                mruWindowIDs: [wWeChat, wMowen]
            )
        ]
        container.stageManager.recordFocusedWindow(wWeChat, inStageID: stageID, displayKey: mon.stableKey)

        // 1. Select floating 知识星球 from Mission Control overview while 微信 (1400x800) is active & focused in tracker
        harness.axClient.resetOperationLog()
        await container.selectWindowFromTabStackOverview(
            windowID: wMiniFloat,
            paneID: TabStackOverviewDefaults.floatingPaneID,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )
        let stageAfterSelect = try #require(container.stageManager.stage(for: stageID))
        #expect(stageAfterSelect.focusedWindowID == wMiniFloat)
        #expect(stageAfterSelect.zOrderWindowIDs.last == wMiniFloat)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wMowen, wWeChat])

        // 2. Simulate Mission Control exposureRecoveryTask running retileActiveStage while tracker focus is STILL stale wWeChat
        harness.axClient.resetOperationLog()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let raisedDuringRetile = harness.axClient.operationLog.filter { $0.hasPrefix("raise:") }
        if !raisedDuringRetile.isEmpty {
            #expect(raisedDuringRetile.last == "raise:\(wMiniFloat.rawValue)")
        }
        // wWeChat is active tab and stays visible behind wMiniFloat with zero Dock minimize animation
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))?.isMinimized == false)

        // 3. When 墨问 is active tab and pidWeChat is app-hidden (with unminimized inactive wWeChat),
        //    selecting floating wMiniFloat must unhide pidWeChat, minimize inactive tabbed wWeChat
        //    (so it does not pop over 墨问), and focus wMiniFloat strictly AFTER minimizing wWeChat.
        var mowenStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        mowenStates[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: mowenStates, activeWindowID: wMowen)
        #expect(container.pendingOverviewFloatingSelection == nil)
        // Simulate pidWeChat having been app-hidden while wWeChat was NOT minimized
        await container.windowAccessibility.unminimizeWindow(wWeChat, pid: pidWeChat)
        container.tabStackMinimizedWindowIDs.remove(wWeChat)
        container.retainedMinimizedTabWindowIDs.remove(wWeChat)
        container.lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wWeChat)
        _ = driver.hideApplication(pid: pidWeChat)
        container.tabStackAppHiddenPIDs.insert(pidWeChat)
        container.tabStackAppHiddenWindowIDs.insert(wWeChat)

        harness.axClient.resetOperationLog()
        await container.selectWindowFromTabStackOverview(
            windowID: wMiniFloat,
            paneID: TabStackOverviewDefaults.floatingPaneID,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: false
        )
        #expect(!driver.hiddenPIDs.contains(pidWeChat))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))?.isMinimized == false)
        #expect(container.tabStackParkedWindowIDs.contains(wWeChat) == true)
        let parkedWeChatFrame = try #require(
            try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame
        )
        #expect(LiveWindowFrameParker.isFrameCornerParked(parkedWeChatFrame, in: [mon.frame]) == true)
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wMiniFloat))?.isMinimized == false)
        let log3 = harness.axClient.operationLog
        let parkWeChatIdx = try #require(log3.firstIndex(of: "frame:\(wWeChat.rawValue)"))
        let focusFloatIdx = try #require(log3.lastIndex(of: "focus:\(wMiniFloat.rawValue)"))
        #expect(parkWeChatIdx < focusFloatIdx)

        // 4. Consuming pending floating selection after exposureRecoveryTask clears it idempotently
        let consumed = container.consumePendingOverviewFloatingSelection()
        #expect(consumed?.windowID == wMiniFloat)
        #expect(container.consumePendingOverviewFloatingSelection() == nil)
    }

    @Test("O16: OverviewFirstMouseClickNSView accepts first-mouse inside non-activating NSScrollView and floating label distinguishes mini-program title")
    @MainActor
    func overviewFirstMouseClickOverlayInsideScrollViewAndFloatingLabel() throws {
        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            cornerRadius: 0,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        defer { panel.detachContentAndClose() }

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        let clickView = OverviewFirstMouseClickNSView(frame: NSRect(x: 20, y: 20, width: 160, height: 110))
        var clickCount = 0
        clickView.onClick = { clickCount += 1 }
        docView.addSubview(clickView)
        scrollView.documentView = docView
        panel.setGlassContent(scrollView)
        panel.layoutIfNeeded()

        func makeMouseEvent(_ type: NSEvent.EventType, windowPoint: NSPoint, number: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: number,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0.0 : 1.0
            ))
        }

        let centerInWindow = clickView.convert(NSPoint(x: 80, y: 55), to: nil)
        let hit = panel.contentView?.hitTest(centerInWindow)
        #expect(hit === clickView)

        let down1 = try makeMouseEvent(.leftMouseDown, windowPoint: centerInWindow, number: 1)
        let up1 = try makeMouseEvent(.leftMouseUp, windowPoint: centerInWindow, number: 2)
        #expect(clickView.acceptsFirstMouse(for: down1) == true)
        #expect(clickView.shouldDelayWindowOrdering(for: down1) == true)
        #expect(clickView.isAccessibilityElement() == false)
        #expect(scrollView.acceptsFirstMouse(for: down1) == false)

        // Single first-mouse click fires once
        clickView.mouseDown(with: down1)
        clickView.mouseUp(with: up1)
        #expect(clickCount == 1)

        // Drag >= 8pt cancels click even if released back over start point
        let dragPoint = clickView.convert(NSPoint(x: 92, y: 55), to: nil)
        clickView.mouseDown(with: try makeMouseEvent(.leftMouseDown, windowPoint: centerInWindow, number: 3))
        clickView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, windowPoint: dragPoint, number: 4))
        clickView.mouseUp(with: try makeMouseEvent(.leftMouseUp, windowPoint: centerInWindow, number: 5))
        #expect(clickCount == 1)

        // Release outside bounds + hit slop cancels click
        let nearEdge = clickView.convert(NSPoint(x: 158, y: 55), to: nil)
        let outsideEdge = clickView.convert(NSPoint(x: 165, y: 55), to: nil)
        clickView.mouseDown(with: try makeMouseEvent(.leftMouseDown, windowPoint: nearEdge, number: 6))
        clickView.mouseUp(with: try makeMouseEvent(.leftMouseUp, windowPoint: outsideEdge, number: 7))
        #expect(clickCount == 1)

        // Floating card display label prefers distinct window title (e.g. mini-program) over host app name
        let miniProgramItem = TabStackOverviewTabItem(
            windowID: WindowID(115147),
            paneID: TabStackOverviewDefaults.floatingPaneID,
            appName: "微信",
            title: "知识星球",
            bundleIdentifier: "com.tencent.xinWeChat",
            pid: 553,
            isActiveInPane: false,
            isFocused: false,
            isHidden: false,
            isFloating: true
        )
        let sameTitleItem = TabStackOverviewTabItem(
            windowID: WindowID(100942),
            paneID: TabStackOverviewDefaults.floatingPaneID,
            appName: "微信",
            title: "微信",
            bundleIdentifier: "com.tencent.xinWeChat",
            pid: 553,
            isActiveInPane: false,
            isFocused: true,
            isHidden: false,
            isFloating: true
        )
        let emptyTitleItem = TabStackOverviewTabItem(
            windowID: WindowID(100943),
            paneID: TabStackOverviewDefaults.floatingPaneID,
            appName: "微信",
            title: "   ",
            bundleIdentifier: "com.tencent.xinWeChat",
            pid: 553,
            isActiveInPane: false,
            isFocused: false,
            isHidden: false,
            isFloating: true
        )
        #expect(TabStackOverviewController.floatingCardDisplayLabel(for: miniProgramItem) == "知识星球")
        #expect(TabStackOverviewController.floatingCardDisplayLabel(for: sameTitleItem) == "微信")
        #expect(TabStackOverviewController.floatingCardDisplayLabel(for: emptyTitleItem) == "微信")
    }
}
