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

private final class BlockedFirstFetchBadgeProvider: AppNotificationBadgeProviding, @unchecked Sendable {
    private struct State: Sendable {
        var badges: [String: String]
        var callCount: Int = 0
        var hasEnteredFirstFetch: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>
    let releaseFirstFetch = DispatchSemaphore(value: 0)

    init(initialBadges: [String: String]) {
        self.lock = OSAllocatedUnfairLock(initialState: State(badges: initialBadges))
    }

    var callCount: Int {
        lock.withLock { $0.callCount }
    }

    var hasEnteredFirstFetch: Bool {
        lock.withLock { $0.hasEnteredFirstFetch }
    }

    func setBadges(_ badges: [String: String]) {
        lock.withLock { $0.badges = badges }
    }

    func fetchBadgesByBundleID() -> [String: String] {
        let index = lock.withLock { state -> Int in
            state.callCount += 1
            if state.callCount == 1 {
                state.hasEnteredFirstFetch = true
            }
            return state.callCount
        }
        if index == 1 {
            _ = releaseFirstFetch.wait(timeout: .now() + .seconds(3))
        }
        return lock.withLock { $0.badges }
    }
}

@Suite("Tab Notification Badge Acknowledgement", .serialized)
struct NotificationBadgeAcknowledgementTests {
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

    @Test("B1: acknowledgeBadge hides badgeLabel immediately while preserving rawBadgeLabel and deduplicating onBadgesChanged")
    @MainActor
    func acknowledgeHidesVisibleBadgeWithoutReEmittingOnSameRawPoll() async throws {
        let provider = FakeAppNotificationBadgeProvider(initialBadges: ["com.example.Cindy": "1"])
        let monitor = AppNotificationBadgeMonitor(
            provider: provider,
            pollInterval: .seconds(10),
            observeSleepNotifications: false
        )
        var emittedVisible: [[String: String]] = []
        monitor.onBadgesChanged = { emittedVisible.append($0) }

        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.cindy") == "1")
        #expect(monitor.rawBadgeLabel(forBundleIdentifier: "com.example.cindy") == "1")
        #expect(monitor.visibleBadgesByBundleID == ["com.example.cindy": "1"])
        #expect(monitor.hasVisibleBadges == true)
        #expect(emittedVisible.count == 1)

        let changed = monitor.acknowledgeBadge(forBundleIdentifier: "com.example.Cindy")
        #expect(changed == true)
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.cindy") == nil)
        #expect(monitor.rawBadgeLabel(forBundleIdentifier: "com.example.cindy") == "1")
        #expect(monitor.badgesByBundleID["com.example.cindy"] == "1")
        #expect(monitor.visibleBadgesByBundleID.isEmpty)
        #expect(monitor.hasVisibleBadges == false)
        #expect(emittedVisible == [["com.example.cindy": "1"], [:]])

        // Re-acknowledging same unchanged badge returns false and must not fire onBadgesChanged
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.cindy") == false)
        #expect(emittedVisible.count == 2)

        // Identical poll from Dock does not re-show dot or re-emit onBadgesChanged
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.cindy") == nil)
        #expect(emittedVisible.count == 2)
    }

    @Test("B2: Clearing Dock badge removes acknowledgement so a subsequent 1 badge re-shows the red dot")
    @MainActor
    func clearingDockBadgeResetsAcknowledgement() async throws {
        let provider = FakeAppNotificationBadgeProvider(initialBadges: ["com.tencent.xinWeChat": "1"])
        let monitor = AppNotificationBadgeMonitor(
            provider: provider,
            pollInterval: .seconds(10),
            observeSleepNotifications: false
        )

        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.tencent.xinWeChat") == true)
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.tencent.xinWeChat") == nil)

        // App clears Dock badge completely
        provider.setBadges([:])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgedBadgesByBundleID.isEmpty)
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.tencent.xinWeChat") == nil)

        // New message later sets Dock badge back to "1" -> red dot must appear again
        provider.setBadges(["com.tencent.xinWeChat": "1"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.tencent.xinWeChat") == "1")
        #expect(monitor.hasVisibleBadges == true)
    }

    @Test("B3: Numeric badge ratchets downward while acknowledged and re-triggers on increases including 99+ and commas")
    @MainActor
    func numericRatchetingAndOverflowComparisons() async throws {
        let provider = FakeAppNotificationBadgeProvider(initialBadges: ["com.example.chat": "5"])
        let monitor = AppNotificationBadgeMonitor(
            provider: provider,
            pollInterval: .seconds(10),
            observeSleepNotifications: false
        )

        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.chat") == true)

        // 5 -> 3 stays hidden and ratchets baseline down to 3
        provider.setBadges(["com.example.chat": "3"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == nil)
        #expect(monitor.acknowledgedBadgesByBundleID["com.example.chat"] == "3")

        // 3 -> 4 means a new unread arrived -> re-show red dot
        provider.setBadges(["com.example.chat": "4"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == "4")

        // 99 acked -> 99+ re-shows
        provider.setBadges(["com.example.chat": "99"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.chat") == true)
        provider.setBadges(["com.example.chat": "99+"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == "99+")

        // 99+ acked -> 50 ratchets down silently -> 51 re-shows
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.chat") == true)
        provider.setBadges(["com.example.chat": "50"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == nil)
        provider.setBadges(["com.example.chat": "51"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == "51")

        // 1,000 acked -> 1,001 re-shows
        provider.setBadges(["com.example.chat": "1,000"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.chat") == true)
        provider.setBadges(["com.example.chat": "1,001"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == "1,001")

        // "•" acked -> "1" (non-numeric label change) re-shows
        provider.setBadges(["com.example.chat": "•"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.acknowledgeBadge(forBundleIdentifier: "com.example.chat") == true)
        provider.setBadges(["com.example.chat": "1"])
        _ = await monitor.refreshNowAsync()
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.chat") == "1")
    }

    @Test("B4: In-flight refresh coalesces follow-up refreshNow() so newly cleared badge is never dropped")
    @MainActor
    func inFlightRefreshCoalescesFollowUpRefreshNow() async throws {
        let provider = BlockedFirstFetchBadgeProvider(initialBadges: ["com.example.mail": "2"])
        let monitor = AppNotificationBadgeMonitor(
            provider: provider,
            pollInterval: .seconds(60),
            observeSleepNotifications: false
        )

        let firstFetchTask = Task { @MainActor in
            await monitor.refreshNowAsync()
        }

        // Wait until first provider call is inside background queue fetch
        await waitUntil {
            provider.hasEnteredFirstFetch
        }
        #expect(provider.hasEnteredFirstFetch == true)

        // While first fetch is in flight, update badge to cleared and call refreshNow()
        provider.setBadges([:])
        monitor.refreshNow()
        provider.releaseFirstFetch.signal()

        _ = await firstFetchTask.value
        await waitUntil {
            provider.callCount >= 2 && monitor.rawBadgeLabel(forBundleIdentifier: "com.example.mail") == nil
        }

        #expect(provider.callCount >= 2)
        #expect(monitor.rawBadgeLabel(forBundleIdentifier: "com.example.mail") == nil)
        #expect(monitor.badgeLabel(forBundleIdentifier: "com.example.mail") == nil)
    }

    @Test("B5: TabStack click, NativeTabGroup click, external activation, overlay guard, and content click badge clearing")
    @MainActor
    func endToEndBadgeClearingOnTabAndWindowInteractions() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidActive: pid_t = 9701
        let pidWeChat: pid_t = 9702
        let wActive = WindowID(97011)
        let wWeChat = WindowID(97021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.editor", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidActive, title: "Editor", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidActive)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "WeChat", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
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
        var initialStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        initialStates[paneID]?.windowIDs = [wActive, wWeChat]
        initialStates[paneID]?.activeTabIndex = 0
        initialStates[paneID]?.mruWindowIDs = [wActive, wWeChat]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: initialStates, activeWindowID: wActive)

        // 1. TabStack tab click clears badge immediately while Dock still reports "1", and "2" re-shows it
        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "1"])
        _ = await container.notificationBadgeMonitor.refreshNowAsync()

        let preClickTab = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(preClickTab?.hasNotificationBadge == true)

        await container.handlePresetSelectTab(paneID: paneID, index: 1)
        let afterClickTab = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(afterClickTab?.hasNotificationBadge == false)
        #expect(container.notificationBadgeMonitor.rawBadgeLabel(forBundleIdentifier: "com.tencent.xinWeChat") == "1")

        // New message raises badge 1 -> 2 -> dot reappears
        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "2"])
        _ = await container.notificationBadgeMonitor.refreshNowAsync()
        let incrementedTab = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(incrementedTab?.hasNotificationBadge == true)
        #expect(incrementedTab?.notificationBadgeLabel == "2")

        // 3a. Switch back to Editor so WeChat is inactive, then test unguarded external activation clears badge
        await container.handlePresetSelectTab(paneID: paneID, index: 0)
        container.activateTabbedPaneForWindowIfNeeded(windowID: wWeChat, stageID: stageID)
        let unguardedTab = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(unguardedTab?.hasNotificationBadge == false)

        // 4. Already-frontmost badged window clicked inside content frame clears badge; tab strip or outside click leaves it
        await container.handlePresetSelectTab(paneID: paneID, index: 1)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidActive, bundleIdentifier: "com.example.editor", localizedName: "Editor", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])
        await container.handleApplicationActivated(pid: pidWeChat)
        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "3"])
        _ = await container.notificationBadgeMonitor.refreshNowAsync()

        if let tabModel = container.presetPaneTabOverlayController.activeModels.values.first(where: { model in
            model.tabs.contains(where: { $0.windowID == wWeChat })
        }) {
            let stripPoint = CGPoint(x: tabModel.cgTabBarFrame.midX, y: tabModel.cgTabBarFrame.midY)
            _ = container.recordObservedPointerClickForSystemChrome(
                atCGPoint: stripPoint,
                isDown: true,
                windowServerWindows: []
            )
            let afterStripClick = container.presetPaneTabOverlayController.activeModels.values
                .flatMap(\.tabs)
                .first(where: { $0.windowID == wWeChat })
            #expect(afterStripClick?.hasNotificationBadge == true)
        }

        let wechatRect = try #require(container.windowTracker.window(for: wWeChat)).frame
        let outsidePoint = CGPoint(x: wechatRect.maxX + 50, y: wechatRect.midY)
        _ = container.recordObservedPointerClickForSystemChrome(
            atCGPoint: outsidePoint,
            isDown: true,
            windowServerWindows: []
        )
        let afterOutsideClick = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(afterOutsideClick?.hasNotificationBadge == true)

        let contentPoint = CGPoint(x: wechatRect.midX, y: wechatRect.maxY - 24)
        _ = container.recordObservedPointerClickForSystemChrome(
            atCGPoint: contentPoint,
            isDown: true,
            windowServerWindows: []
        )
        let afterContentClick = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(afterContentClick?.hasNotificationBadge == false)

        // 3b. Active overlay guard (e.g. WeChat screenshot) preserves badge on activation
        await container.handlePresetSelectTab(paneID: paneID, index: 0)
        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "4"])
        _ = await container.notificationBadgeMonitor.refreshNowAsync()
        container.stageManager.pidHasActiveOverlayWindowProvider = { $0 == pidWeChat }
        container.activateTabbedPaneForWindowIfNeeded(windowID: wWeChat, stageID: stageID)
        let guardedTab = container.presetPaneTabOverlayController.activeModels.values
            .flatMap(\.tabs)
            .first(where: { $0.windowID == wWeChat })
        #expect(guardedTab?.hasNotificationBadge == true)
        container.stageManager.pidHasActiveOverlayWindowProvider = nil

        // 2. NativeTabGroupStripOverlayController tab selection clears notification badge
        _ = try container.stageManager.setStageMode(id: stageID, mode: .native)
        container.preferencesStore.tilingAutoBSPEnabled = false
        let group = try container.nativeTabGroupController.createGroup(
            windowIDs: [wActive, wWeChat],
            frame: CGRect(x: 0, y: 60, width: 900, height: 700),
            displayStableKey: mon.stableKey,
            activeWindowID: wActive
        )
        harness.notificationBadgeProvider.setBadges(["com.tencent.xinWeChat": "5"])
        _ = await container.notificationBadgeMonitor.refreshNowAsync()
        container.refreshNativeTabGroupStrips()
        #expect(container.nativeTabGroupStripOverlayController.activeModels[group.id]?.notificationBadgesByWindowID[wWeChat] == "5")

        container.nativeTabGroupStripOverlayController.onSelectTab?(group.id, wWeChat)
        #expect(container.nativeTabGroupStripOverlayController.activeModels[group.id]?.notificationBadgesByWindowID[wWeChat] == nil)
    }
}
