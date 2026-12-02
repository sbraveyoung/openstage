@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private final class ThreadRecordingBadgeProvider: AppNotificationBadgeProviding, @unchecked Sendable {
    private struct State: Sendable {
        var badges: [String: String] = [:]
        var callCount: Int = 0
        var sawMainThread: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setBadges(_ badges: [String: String]) {
        lock.withLock { $0.badges = badges }
    }

    var callCount: Int { lock.withLock { $0.callCount } }
    var sawMainThread: Bool { lock.withLock { $0.sawMainThread } }

    func fetchBadgesByBundleID() -> [String: String] {
        let onMain = Thread.isMainThread
        return lock.withLock { state in
            state.callCount += 1
            if onMain {
                state.sawMainThread = true
            }
            return state.badges
        }
    }
}

@Suite("Round 12: SnapDeck Centering, Notification Badges & Tab Restore", .serialized)
struct Round12SnapDeckBadgeAndTabRestoreTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageR12-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Item 1: SnapDeck Horizontal/Diagonal Corridor & Native WeChat Center Snap

    @Test("1. SnapDeck 5-column drawer for 13+ subItems and horizontal/diagonal Row 1 glide keep More Actions submenu open for Center WeChat")
    @MainActor
    func snapDeckCorridorGlideAndCenterWeChat() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatWID = WindowID(685)
        let wechatPID: pid_t = 6801
        let initialFrame = CGRect(x: 100, y: 120, width: 1400, height: 860)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: wechatPID,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: wechatPID,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: initialFrame,
                isMain: true,
                isFocused: true
            )
        ], for: wechatPID)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()
        try harness.container.snapWheelConfigStore.update(.twoRingPreset, persist: false)
        harness.container.preferencesStore.springAnimationEnabled = false

        let deck = harness.container.snapWheelController
        #expect(deck.show(atAppKitPoint: CGPoint(x: 700, y: 500), targetWindowID: wechatWID, triggerMode: .toggle) == true)

        let presentedConfig = deck.viewModel.configuration
        let moreActionsID = UUID(uuidString: "51000000-0000-4000-8000-000000000102")!
        let moreIdx = try #require(
            presentedConfig.outerSectors.firstIndex(where: { $0.id == moreActionsID })
        )
        var paddedConfig = presentedConfig
        if paddedConfig.outerSectors[moreIdx].subItems.count <= 12 {
            while paddedConfig.outerSectors[moreIdx].subItems.count < 13 {
                paddedConfig.outerSectors[moreIdx].subItems.append(
                    SnapWheelSector(
                        orderIndex: paddedConfig.outerSectors[moreIdx].subItems.count,
                        label: "Extra \(paddedConfig.outerSectors[moreIdx].subItems.count)",
                        iconName: "star",
                        action: .shortcut(.raiseFloats)
                    )
                )
            }
        }
        let thirteenLayout = SnapDeckLayoutGeometry.layout(for: paddedConfig, activeSubmenuParent: .outer(moreIdx))
        #expect(thirteenLayout.deckSize == CGSize(width: 560, height: 488))
        let pill0 = try #require(thirteenLayout.submenuItemRects[0])
        let pill5 = try #require(thirteenLayout.submenuItemRects[5])
        // 5 columns => index 5 starts row 1 at same minX as index 0, height >= 22pt
        #expect(abs(pill5.minX - pill0.minX) < 1.0)
        #expect(pill5.minY > pill0.minY)
        #expect(pill0.height >= 22.0)

        let maxIdx = try #require(
            presentedConfig.outerSectors.firstIndex(where: { $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000101")! })
        )
        let centerSubIdx = try #require(
            presentedConfig.outerSectors[maxIdx].subItems.firstIndex(where: { $0.action == .snapZone(.center) })
        )
        let settingsIdx = try #require(
            presentedConfig.outerSectors.firstIndex(where: { $0.subItems.isEmpty && $0.action == .shortcut(.openSettings) })
        )

        let liveLayout = SnapDeckLayoutGeometry.layout(for: presentedConfig, activeSubmenuParent: .outer(maxIdx))
        let maxRect = try #require(liveLayout.outerTileRects[maxIdx])
        let settingsRect = try #require(liveLayout.outerTileRects[settingsIdx])
        let centerSubRect = try #require(liveLayout.submenuItemRects[centerSubIdx])

        // 1. Hover Row 0 "Maximize" -> opens 4-item submenu drawer containing Center
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: maxRect.midX, y: maxRect.midY),
            timestamp: 200.00
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(maxIdx))

        // 2. Enter Row 1 "Open Settings" moving diagonally/downward, then glide purely horizontally across Row 1 (dy = 0)
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: settingsRect.minX + 6, y: settingsRect.midY),
            timestamp: 200.03
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(maxIdx))

        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: settingsRect.midX + 8, y: settingsRect.midY),
            timestamp: 200.06
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(maxIdx))

        // 3. Drop into "Center" submenu pill & commit
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: centerSubRect.midX, y: centerSubRect.midY),
            timestamp: 200.09
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(maxIdx))
        let outcome = await deck.commitSelection()
        #expect(outcome == .execute(.snapZone(.center), sectorLabel: presentedConfig.outerSectors[maxIdx].subItems[centerSubIdx].label))

        let mainMonitor = try #require(harness.container.activeMonitor(for: wechatWID))
        let expectedCenter = harness.container.snapEngine.targetFrame(
            for: .center,
            in: mainMonitor,
            spacingOverride: harness.container.effectiveSnapSpacingOverride(for: mainMonitor)
        )
        let appliedCalls = harness.axClient.setFrameHistory.filter { $0.windowID == wechatWID }
        #expect(appliedCalls.last?.frame == expectedCenter)
        #expect(harness.container.windowTracker.window(for: wechatWID)?.frame == expectedCenter)
        let persistedStageFrame = harness.container.stageManager.stageContaining(windowID: wechatWID)?
            .windowRecords[wechatWID]?.lastKnownFrame?.cgRect
        #expect(persistedStageFrame == expectedCenter)
    }

    @Test("2. Native center snap falls back to direct AX write when TileAnimator is paused and clears stale drift expectations")
    @MainActor
    func nativeCenterSnapFallsBackWhenAnimatorPausedAndClearsDrift() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatWID = WindowID(685)
        let wechatPID: pid_t = 6801
        let startFrame = CGRect(x: 896, y: 382, width: 920, height: 640)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: wechatPID,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: wechatPID,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: startFrame,
                isMain: true,
                isFocused: true
            )
        ], for: wechatPID)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()
        harness.container.preferencesStore.springAnimationEnabled = true

        // Pause TileAnimator relayout (simulates paused transition / blocked DisplayLink)
        harness.container.nativeSpaceCoordinator.beginNativeSpaceTransition()
        defer { harness.container.nativeSpaceCoordinator.endNativeSpaceTransition() }

        // Seed stale drift target that should be cleared in .native mode
        harness.container.driftRepairScheduler.recordExpectedFrames([
            wechatWID: CGRect(x: 0, y: 0, width: 400, height: 400)
        ])

        let mainMonitor = try #require(harness.container.activeMonitor(for: wechatWID))
        let snapped = await harness.container.handleVirtualAppSnapZone(
            .center,
            targetWindowID: wechatWID,
            monitor: mainMonitor
        )
        #expect(snapped == true)

        let expectedCenter = harness.container.snapEngine.targetFrame(
            for: .center,
            in: mainMonitor,
            spacingOverride: harness.container.effectiveSnapSpacingOverride(for: mainMonitor)
        )
        #expect(harness.axClient.setFrameHistory.last(where: { $0.windowID == wechatWID })?.frame == expectedCenter)
        #expect(harness.container.windowTracker.window(for: wechatWID)?.frame == expectedCenter)
        let persistedFrame = harness.container.stageManager.stageContaining(windowID: wechatWID)?
            .windowRecords[wechatWID]?.lastKnownFrame?.cgRect
        #expect(persistedFrame == expectedCenter)

        let repairs = harness.container.driftRepairScheduler.driftedTargets(
            actualFrames: [wechatWID: startFrame],
            bundleIDs: [wechatWID: "com.tencent.xinWeChat"]
        )
        #expect(repairs[wechatWID] == nil)
    }

    @Test("3. activeFocusedWindowID ignores unowned helper windows and keeps active Stage's main WeChat window")
    @MainActor
    func activeFocusedWindowIDIgnoresHelperWindow() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatWID = WindowID(685)
        let helperWID = WindowID(699)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: 6801,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: 6802,
                bundleIdentifier: "com.example.App.helper",
                localizedName: "Helper",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: 6801,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 100, width: 1000, height: 700),
                isMain: true,
                isFocused: false
            )
        ], for: 6801)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: helperWID,
                pid: 6802,
                title: "Helper",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 200, y: 200, width: 500, height: 400),
                isMain: true,
                isFocused: true
            )
        ], for: 6802)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()

        #expect(harness.container.windowTracker.focusedWindowID == helperWID)
        #expect(harness.container.stageManager.stageContaining(windowID: helperWID) == nil)
        #expect(harness.container.activeFocusedWindowID() == wechatWID)
    }

    // MARK: - Item 2: Tab Bar Notification Dot Badges

    @Test("4. AppNotificationBadgeMonitor polls off main thread, deduplicates, and updates TabStack & Native tab strip models")
    @MainActor
    func notificationBadgeMonitorAndTabOverlayPropagation() async throws {
        // Part A: Off-main-thread execution, normalization & change-only notification
        let spyProvider = ThreadRecordingBadgeProvider()
        spyProvider.setBadges([
            "com.tencent.xinWeChat": " 3 ",
            "md.obsidian": "0",
            "com.apple.Safari": "   "
        ])
        let monitor = AppNotificationBadgeMonitor(provider: spyProvider, pollInterval: .seconds(5))
        var callbacks: [[String: String]] = []
        monitor.onBadgesChanged = { callbacks.append($0) }

        let first = await monitor.refreshNowAsync()
        #expect(spyProvider.sawMainThread == false)
        #expect(first == ["com.tencent.xinwechat": "3"])
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.tencent.xinWeChat") == "3")
        #expect(callbacks.count == 1)

        // Identical poll must not re-fire callback
        _ = await monitor.refreshNowAsync()
        #expect(spyProvider.callCount == 2)
        #expect(callbacks.count == 1)

        // Part B: AppContainer -> PresetPaneTabOverlayController (horizontal & vertical iconsOnly)
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatWID = WindowID(7101)
        let finderWID = WindowID(7102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: 7101,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: 7102,
                bundleIdentifier: "com.apple.finder",
                localizedName: "访达",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: 7101,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1200, height: 800),
                isMain: true,
                isFocused: true
            )
        ], for: 7101)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: finderWID,
                pid: 7102,
                title: "访达",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1200, height: 800),
                isMain: true,
                isFocused: false
            )
        ], for: 7102)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()
        await harness.container.applyActiveStageMode(.tabbedLayout)

        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "5"])
        _ = await harness.container.notificationBadgeMonitor.refreshNowAsync()

        let horizTabs = harness.container.presetPaneTabOverlayController.activeModels.values.flatMap(\.tabs)
        let horizWeChat = try #require(horizTabs.first(where: { $0.windowID == wechatWID }))
        let horizFinder = try #require(horizTabs.first(where: { $0.windowID == finderWID }))
        #expect(horizWeChat.hasNotificationBadge == true)
        #expect(horizWeChat.notificationBadgeLabel == "5")
        #expect(horizFinder.hasNotificationBadge == false)
        #expect(horizFinder.notificationBadgeLabel == nil)

        // Vertical iconsOnly mode preserves the badge state on tab models
        harness.container.preferencesStore.bentoTabBarPlacement = .left
        harness.container.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let railModel = try #require(
            harness.container.presetPaneTabOverlayController.activeModels.values.first {
                $0.tabs.contains(where: { $0.windowID == wechatWID })
            }
        )
        #expect(railModel.placement == .left)
        #expect(railModel.displayMode == .iconsOnly)
        #expect(railModel.tabs.first(where: { $0.windowID == wechatWID })?.hasNotificationBadge == true)
        #expect(railModel.tabs.first(where: { $0.windowID == wechatWID })?.notificationBadgeLabel == "5")

        // Clearing badge updates overlay models immediately
        harness.notificationBadgeProvider.setBadges([:])
        _ = await harness.container.notificationBadgeMonitor.refreshNowAsync()
        let clearedWeChat = harness.container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wechatWID })
        #expect(clearedWeChat?.hasNotificationBadge == false)
        #expect(clearedWeChat?.notificationBadgeLabel == nil)

        // Part C: NativeTabGroupStripOverlayController badge propagation
        let nativeStrip = NativeTabGroupStripOverlayController(orderPanelsOnScreen: false)
        let gid = UUID()
        let group = NativeTabGroup(
            id: gid,
            displayStableKey: "d1",
            frame: CGRect(x: 100, y: 100, width: 600, height: 500),
            windowIDs: [wechatWID, finderWID],
            activeWindowID: wechatWID
        )
        nativeStrip.sync(
            groups: [group],
            windowTitles: [wechatWID: "微信", finderWID: "访达"],
            primaryDisplayHeight: 1080,
            windowNotificationBadges: [wechatWID: "2"]
        )
        let nativeModel = try #require(nativeStrip.activeModels[gid])
        #expect(nativeModel.notificationBadgesByWindowID[wechatWID] == "2")
        #expect(nativeModel.notificationBadgesByWindowID[finderWID] == nil)
        nativeStrip.dismiss()
    }

    // MARK: - Item 3: System Cmd+Tab / Cmd+Shift+Tab / Cmd+` Restoration on Exit & Crash

    @Test("5. SymbolicHotKeyGuard guaranteed system switcher IDs repair poisoned false states, respect started state, and watchdog rescues with empty journal")
    @MainActor
    func systemTabSwitchingRestoredOnExitCrashAndWatchdog() async throws {
        let dir = try makeTempDir("hotkey_restore")
        defer { try? FileManager.default.removeItem(at: dir) }
        let guardURL = dir.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false)

        // Part A: Poisoned pre-existing `false` state still restores system ⌘Tab/⌘⇧Tab/⌘` to `true`
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: false,
            .commandTabBackward: false,
            .commandBacktick: false
        ])
        let hotKeyGuard = SymbolicHotKeyGuard(
            driver: driver,
            observeAppTermination: false,
            persistenceURL: guardURL,
            guaranteedEnabledOnRestoreIDs: SymbolicHotKeyGuard.systemSwitcherHotKeyIDs
        )
        _ = hotKeyGuard.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
        hotKeyGuard.restoreAll()
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)
        #expect(driver.currentState(.commandBacktick) == true)
        #expect(!FileManager.default.fileExists(atPath: guardURL.path))

        // Part B: Empty-guard ensureGuaranteedHotKeysEnabled() repairs disabled 1/2/27
        _ = driver.setEnabled(.commandTabForward, enabled: false)
        _ = driver.setEnabled(.commandBacktick, enabled: false)
        hotKeyGuard.ensureGuaranteedHotKeysEnabled()
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandBacktick) == true)

        // Part C: Secondary unstarted shutdown() must NOT clobber primary's suppressed keys; started shutdown() DOES restore
        let secondaryHarness = M8AppTestHarness()
        defer { secondaryHarness.cleanup() }
        let primarySimulatedDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: false,
            .commandTabBackward: false,
            .commandBacktick: false
        ])
        let secondaryGuard = SymbolicHotKeyGuard(
            driver: primarySimulatedDriver,
            observeAppTermination: false,
            guaranteedEnabledOnRestoreIDs: SymbolicHotKeyGuard.systemSwitcherHotKeyIDs
        )
        let secondaryContainer = AppContainer(
            paths: secondaryHarness.paths,
            userDefaults: secondaryHarness.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: secondaryHarness.axClient,
            skyLightBridge: secondaryHarness.skyLightBridge,
            displayScreenReader: secondaryHarness.displayScreenReader,
            displaySerialReader: secondaryHarness.displaySerialReader,
            windowThumbnailProvider: secondaryHarness.thumbnailProvider,
            browserScripting: secondaryHarness.browserScripting,
            aiTransport: secondaryHarness.aiTransport,
            symbolicHotKeyGuard: secondaryGuard,
            carbonHotKeyManager: secondaryHarness.carbonHotKeyManager,
            eventTapManager: secondaryHarness.eventTapManager,
            multitouchFrameProvider: secondaryHarness.multitouchFrameProvider,
            multitouchWatcher: secondaryHarness.multitouchWatcher,
            runningAppProvider: secondaryHarness.runningAppProvider,
            notificationBadgeProvider: secondaryHarness.notificationBadgeProvider
        )
        // Never started (secondary instance exits immediately): leaves primary's disabled keys untouched
        secondaryContainer.shutdown()
        #expect(primarySimulatedDriver.currentState(.commandTabForward) == false)

        let startedContainer = AppContainer(
            paths: secondaryHarness.paths,
            userDefaults: secondaryHarness.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: secondaryHarness.axClient,
            skyLightBridge: secondaryHarness.skyLightBridge,
            displayScreenReader: secondaryHarness.displayScreenReader,
            displaySerialReader: secondaryHarness.displaySerialReader,
            windowThumbnailProvider: secondaryHarness.thumbnailProvider,
            browserScripting: secondaryHarness.browserScripting,
            aiTransport: secondaryHarness.aiTransport,
            symbolicHotKeyGuard: secondaryGuard,
            carbonHotKeyManager: secondaryHarness.carbonHotKeyManager,
            eventTapManager: secondaryHarness.eventTapManager,
            multitouchFrameProvider: secondaryHarness.multitouchFrameProvider,
            multitouchWatcher: secondaryHarness.multitouchWatcher,
            runningAppProvider: secondaryHarness.runningAppProvider,
            notificationBadgeProvider: secondaryHarness.notificationBadgeProvider
        )
        await startedContainer.start()
        _ = primarySimulatedDriver.setEnabled(.commandTabForward, enabled: false)
        _ = primarySimulatedDriver.setEnabled(.commandTabBackward, enabled: false)
        _ = primarySimulatedDriver.setEnabled(.commandBacktick, enabled: false)
        startedContainer.shutdown()
        #expect(primarySimulatedDriver.currentState(.commandTabForward) == true)
        #expect(primarySimulatedDriver.currentState(.commandTabBackward) == true)
        #expect(primarySimulatedDriver.currentState(.commandBacktick) == true)

        // Part D: Watchdog rescue restores poisoned symbolic-hotkey-guard.json & disabled 1/2/27 EVEN when stash journal is empty/missing
        let wdPaths = AppSupportPaths(rootURL: dir.appendingPathComponent("wd", isDirectory: true))
        try wdPaths.ensureDirectoriesExist()
        let wdGuardURL = wdPaths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false)
        let poisonedJSON = #"{"originalStates":{"1":false,"2":false,"27":false}}"#
        try Data(poisonedJSON.utf8).write(to: wdGuardURL, options: .atomic)

        let wdDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: false,
            .commandTabBackward: false,
            .commandBacktick: false
        ])
        let wdConfig = WatchdogCLIArguments(
            parentPID: 99999,
            journalURL: wdPaths.windowStashJournalURL,
            lockURL: wdPaths.windowStashLockURL
        )
        let report = try WatchdogEntryHandler.performRescue(
            config: wdConfig,
            skyLight: FakeSkyLightBridge(),
            fileLock: POSIXFileLock(lockURL: wdPaths.windowStashLockURL),
            symbolicHotKeyDriver: wdDriver,
            restoreSystemSwitcherHotKeys: true,
            waitForLock: false
        )
        #expect(report.wasJournalMissingOrEmpty == true)
        #expect(report.restoredSymbolicHotKeys == true)
        #expect(wdDriver.currentState(.commandTabForward) == true)
        #expect(wdDriver.currentState(.commandTabBackward) == true)
        #expect(wdDriver.currentState(.commandBacktick) == true)
        #expect(!FileManager.default.fileExists(atPath: wdGuardURL.path))
    }
}
