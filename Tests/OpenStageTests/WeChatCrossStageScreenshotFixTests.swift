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

private final class ScreenshotVisibilityDriverSpy: AppVisibilityControlling, @unchecked Sendable {
    enum VisibilityEvent: Equatable, Sendable {
        case hide(pid_t)
        case unhide(pid_t)
    }

    private struct State: Sendable {
        var hiddenPIDs: Set<pid_t> = []
        var nonRegularOrDeadPIDs: Set<pid_t> = []
        var hideCalls: [pid_t] = []
        var unhideCalls: [pid_t] = []
        var events: [VisibilityEvent] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setHidden(_ hidden: Bool, for pid: pid_t) {
        lock.withLock { state in
            if hidden {
                state.hiddenPIDs.insert(pid)
            } else {
                state.hiddenPIDs.remove(pid)
            }
        }
    }

    var hideCalls: [pid_t] { lock.withLock { $0.hideCalls } }
    var unhideCalls: [pid_t] { lock.withLock { $0.unhideCalls } }
    var events: [VisibilityEvent] { lock.withLock { $0.events } }

    @MainActor
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
        lock.withLock { state in
            if state.nonRegularOrDeadPIDs.contains(pid) {
                return .notRunningOrNonRegular
            }
            return state.hiddenPIDs.contains(pid) ? .hidden : .visible
        }
    }

    @MainActor
    func hideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.hideCalls.append(pid)
            state.events.append(.hide(pid))
            guard !state.nonRegularOrDeadPIDs.contains(pid) else { return false }
            state.hiddenPIDs.insert(pid)
            return true
        }
    }

    @MainActor
    func unhideApplication(pid: pid_t) -> Bool {
        lock.withLock { state in
            state.unhideCalls.append(pid)
            state.events.append(.unhide(pid))
            guard !state.nonRegularOrDeadPIDs.contains(pid) else { return false }
            state.hiddenPIDs.remove(pid)
            return true
        }
    }
}

@Suite("WeChat Cross-Stage & TabStack Screenshot Regression Tests", .serialized)
struct WeChatCrossStageScreenshotFixTests {
    @MainActor
    private func waitUntil(
        timeoutMs: Int = 1200,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func configureSIPEnforcedSkyLight(
        _ bridge: FakeSkyLightBridge,
        failAlpha: Bool = true
    ) {
        bridge.configure { state in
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
            state.failSetWindowAlpha = failAlpha
        }
    }

    @Test("Cross-stage screenshot under SIP unhides WeChat synchronously and never re-hides on zero/clamped park")
    @MainActor
    func crossStageScreenshotUnderSIPNeverReHidesAppOnZeroOrClampedPark() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        // Allow initial stage switch in headless M8AppTestHarness (where orderPanelsOnScreen is false
        // so miniaturizer is nil), then enforce SIP alpha failure before firing the screenshot shortcut.
        configureSIPEnforcedSkyLight(harness.skyLightBridge, failAlpha: false)

        let driver = ScreenshotVisibilityDriverSpy()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 9901
        let pidChrome: pid_t = 9902
        let wWeChat = WindowID(99011)
        let wChrome = WindowID(99021)
        let weChatSourceFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let clampedFrame = CGRect(x: 896, y: 382, width: 1664, height: 1058)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: true,
                isActive: false
            ),
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: weChatSourceFrame,
                isMain: true,
                isFocused: false
            )
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wChrome,
                pid: pidChrome,
                title: "Google Chrome",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 60, width: 1200, height: 900),
                isMain: true,
                isFocused: true
            )
        ], for: pidChrome)

        let parkAttemptCount = OSAllocatedUnfairLock(initialState: 0)
        harness.axClient.setFrameOverride { frame, pid, wid in
            guard pid == pidWeChat, wid == wWeChat, frame.origin.x >= 1800 else {
                return frame
            }
            let attempt = parkAttemptCount.withLock { count -> Int in
                count += 1
                return count
            }
            // Attempt 1 simulates Qt/WeChat while hidden returning (0,0,0,0) for AXPosition/AXSize;
            // subsequent attempts simulate macOS clamping the corner park onscreen.
            return attempt == 1 ? .zero : clampedFrame
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1 = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Work", mode: .native)
        try await container.stageManager.moveWindow(wChrome, toStageID: stage2.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        #expect(container.stageManager.activeStageID == stage2.id)
        try await Task.sleep(for: .milliseconds(350))

        // Real SIP macOS blocks cross-process SLSSetWindowAlpha on foreign WeChat windows.
        harness.skyLightBridge.configure { $0.failSetWindowAlpha = true }

        // WeChat is currently hidden in Stage 1 while user works in Chrome in Stage 2.
        driver.setHidden(true, for: pidWeChat)
        let overlayActive = OSAllocatedUnfairLock(initialState: true)
        container.stageManager.overlayTransitionGraceSeconds = 0.02
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat && overlayActive.withLock { $0 }
        }

        // Simulate real EventTap background thread delivering Ctrl+Cmd+A while Chrome is frontmost.
        let snapshot = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: 0,
            modifiers: [.control, .command],
            timestamp: 1.0
        )
        let hotkeyRouter = container.hotkeyRouter
        let disposition = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = hotkeyRouter.handleEventTapSnapshot(snapshot)
                continuation.resume(returning: result)
            }
        }
        #expect(disposition == .passThrough)
        // Must ALREADY be unhidden synchronously before EventTap returns .passThrough to Carbon.
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        #expect(driver.unhideCalls.contains(pidWeChat) == true)

        // Simulate WeChat becoming unhidden & activating as screenshot overlay runs.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            )
        ])
        await container.handleApplicationActivated(pid: pidWeChat)
        try await Task.sleep(for: .milliseconds(150))

        // During the active overlay session: never hide WeChat, never mark Finder open, stay on Stage 2.
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        let weChatHideCalls = driver.hideCalls.filter { $0 == pidWeChat }
        #expect(weChatHideCalls.isEmpty)
        #expect(container.stageManager.hasRecentUserInitiatedOpen(forPID: pidWeChat) == false)
        #expect(container.stageManager.activeStageID == stage2.id)

        // Close the overlay -> deferred reisolation stashes WeChat back cleanly without leaving it leaked.
        overlayActive.withLock { $0 = false }
        container.scheduleDeferredInactivePIDReisolation(
            for: pidWeChat,
            pollInterval: .milliseconds(25),
            maxAttempts: 25
        )
        await waitUntil(timeoutMs: 1200) {
            container.deferredReisolationTasksByPID[pidWeChat] == nil
        }
        #expect(container.stageManager.stage(for: stage1)?.windows.contains(wWeChat) == true)
    }

    @Test("Same-stage TabStack inactive WeChat tab unhides for screenshot without switching tab and re-hides after overlay closes")
    @MainActor
    func sameStageTabStackInactiveWeChatUnhidesForScreenshotAndRehidesAfterOverlayCloses() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge, failAlpha: true)

        let driver = ScreenshotVisibilityDriverSpy()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidChrome: pid_t = 9911
        let pidWeChat: pid_t = 9912
        let wChrome = WindowID(99111)
        let wWeChat = WindowID(99121)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wChrome,
                pid: pidChrome,
                title: "Chrome",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 60, width: 1200, height: 860),
                isMain: true,
                isFocused: true
            )
        ], for: pidChrome)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 60, width: 1200, height: 860),
                isMain: true,
                isFocused: false
            )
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
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        states[paneID] = BentoPaneRuntimeState(
            id: paneID,
            title: "Main",
            windowIDs: [wChrome, wWeChat],
            activeTabIndex: 0,
            mruWindowIDs: [wChrome, wWeChat]
        )
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wChrome)
        #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)
        #expect(container.tabStackAppHiddenPIDs.contains(pidWeChat) == true)
        container.lastTabStackHideActionUptime = 0
        container.lastTabStackHideUptimeByPID.removeAll()

        let overlayActive = OSAllocatedUnfairLock(initialState: true)
        container.stageManager.overlayTransitionGraceSeconds = 0.02
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat && overlayActive.withLock { $0 }
        }

        // Fire Ctrl+Cmd+A -> inactive-tab WeChat must unhide immediately so screenshot crosshair works.
        let snapshot = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: 0,
            modifiers: [.control, .command],
            timestamp: 2.0
        )
        let hotkeyRouter = container.hotkeyRouter
        _ = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = hotkeyRouter.handleEventTapSnapshot(snapshot)
                continuation.resume(returning: result)
            }
        }
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)

        // WeChat becomes frontmost and AX transiently reports wWeChat focused during screenshot UI.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            ),
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 60, width: 1200, height: 860),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refresh(pid: pidWeChat)
        await container.stageManager.waitForPendingTrackerEvents()
        await container.handleApplicationActivated(pid: pidWeChat)

        // Pane active tab MUST remain Chrome; Stage focus MUST remain Chrome (not inactive WeChat);
        // WeChat must remain visible during overlay; and deferred TabStack resync must stay armed while
        // WeChat is frontmost during overlay.
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wChrome)
        #expect(container.stageManager.activeStage?.focusedWindowID == wChrome)
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        #expect(container.tabStackDeferredResyncTasksByPID[pidWeChat] != nil)

        // Close overlay and run fast resync -> WeChat re-hides back behind Chrome's tab.
        overlayActive.withLock { $0 = false }
        container.scheduleDeferredTabStackOverlayResync(
            for: pidWeChat,
            pollInterval: .milliseconds(25),
            maxAttempts: 25
        )
        await waitUntil(timeoutMs: 1200) {
            container.tabStackDeferredResyncTasksByPID[pidWeChat] == nil
        }
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wChrome)
        #expect(container.stageManager.activeStage?.focusedWindowID == wChrome)
        #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)
        #expect(container.tabStackAppHiddenPIDs.contains(pidWeChat) == true)

        // Explicitly exercise the live macOS refocus path invoked when `frontmostApplication == pid`:
        // neither default refocus nor excludingPID refocus may ever reactivate inactive `wWeChat`.
        let focusCountBefore = harness.axClient.focusedWindows.count
        await container.stageManager.restoreActiveStageFocusAfterBackgroundInterruption(excludingWindowID: nil)
        await container.stageManager.restoreActiveStageFocusAfterBackgroundInterruption(
            excludingWindowID: nil,
            excludingPID: pidWeChat
        )
        let refocusedSlice = harness.axClient.focusedWindows.dropFirst(focusCountBefore)
        #expect(harness.axClient.focusedWindows.last == wChrome)
        #expect(refocusedSlice.contains(wWeChat) == false)
        #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)
    }

    @Test("LiveWindowFrameParker.parkOffscreen ignores zero-size hidden read-backs while preserving real clamp rollback")
    func parkOffscreenIgnoresZeroSizeHiddenReadBackWhilePreservingRealClampRollback() async throws {
        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let sourceRect = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let clampedRect = CGRect(x: 896, y: 382, width: 1664, height: 1058)
        let pid: pid_t = 9921
        let wid = WindowID(99211)

        // Part A: Sync zero-size read-back must NOT overwrite sourceRect or invoke onRejectedByClamp.
        let syncAX = FakeAXClient(trusted: true)
        syncAX.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "WeChat", frame: sourceRect)
        ], for: pid)
        syncAX.setFrameOverride { _, _, _ in .zero }
        let syncParker = LiveWindowFrameParker(
            axClient: syncAX,
            axThreadRegistry: nil,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { $0 == wid ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let syncRejected = OSAllocatedUnfairLock(initialState: false)
        let syncParked = syncParker.parkOffscreen(
            windowID: wid,
            pid: pid,
            originalFrame: PersistedRect(sourceRect),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in syncRejected.withLock { $0 = true } }
        )
        let syncRejectedFlag = syncRejected.withLock { $0 }
        #expect(syncParked == false)
        #expect(syncRejectedFlag == false)
        #expect(syncAX.setFrameHistory.count == 1)
        #expect(syncParker.isWindowTrackedAsParkedOrRolledBack(wid) == false)

        // Part B: Async zero-size read-back must NOT roll back to sourceRect or invoke onRejectedByClamp.
        let asyncAX = FakeAXClient(trusted: true)
        asyncAX.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "WeChat", frame: sourceRect)
        ], for: pid)
        asyncAX.setFrameOverride { _, _, _ in .zero }
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let asyncParker = LiveWindowFrameParker(
            axClient: asyncAX,
            axThreadRegistry: registry,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { $0 == wid ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let asyncRejected = OSAllocatedUnfairLock(initialState: false)
        let parkedAsync = asyncParker.parkOffscreen(
            windowID: wid,
            pid: pid,
            originalFrame: PersistedRect(sourceRect),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in asyncRejected.withLock { $0 = true } }
        )
        #expect(parkedAsync == true)
        await waitUntil(timeoutMs: 800) {
            asyncAX.setFrameHistory.count == 1
        }
        _ = try await registry.schedule(for: pid) { true }
        let asyncRejectedFlag = asyncRejected.withLock { $0 }
        #expect(asyncRejectedFlag == false)
        #expect(asyncAX.setFrameHistory.count == 1)
        #expect(asyncParker.isWindowTrackedAsParkedOrRolledBack(wid) == false)

        // Part C: Real positive-size clamped frame still rolls back to sourceRect and triggers callback.
        let clampedAX = FakeAXClient(trusted: true)
        clampedAX.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "WeChat", frame: sourceRect)
        ], for: pid)
        clampedAX.setFrameOverride { frame, _, _ in
            frame.origin.x >= 2500 ? clampedRect : frame
        }
        let clampedParker = LiveWindowFrameParker(
            axClient: clampedAX,
            axThreadRegistry: nil,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { $0 == wid ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let realRejected = OSAllocatedUnfairLock(initialState: false)
        let clampedResult = clampedParker.parkOffscreen(
            windowID: wid,
            pid: pid,
            originalFrame: PersistedRect(sourceRect),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in realRejected.withLock { $0 = true } }
        )
        let realRejectedFlag = realRejected.withLock { $0 }
        #expect(clampedResult == false)
        #expect(realRejectedFlag == true)
        #expect(clampedAX.setFrameHistory.count == 2)

        // Part D: Sync AX setWindowFrame throw matches async throw handling: clears tracking and notifies callback.
        let throwAX = FakeAXClient(trusted: true)
        throwAX.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "WeChat", frame: sourceRect)
        ], for: pid)
        throwAX.setFrameError(.invalidWindowID(wid), for: wid)
        let throwParker = LiveWindowFrameParker(
            axClient: throwAX,
            axThreadRegistry: nil,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { $0 == wid ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let throwRejected = OSAllocatedUnfairLock(initialState: false)
        let throwResult = throwParker.parkOffscreen(
            windowID: wid,
            pid: pid,
            originalFrame: PersistedRect(sourceRect),
            avoidAdjacentDisplaySpill: true,
            onRejectedByClamp: { _, _ in throwRejected.withLock { $0 = true } }
        )
        let throwRejectedFlag = throwRejected.withLock { $0 }
        #expect(throwResult == false)
        #expect(throwRejectedFlag == true)
        #expect(throwParker.isWindowTrackedAsParkedOrRolledBack(wid) == false)
    }

    @Test("Layer-3 full-display capture canvases and expanded screenshot shortcuts are recognized without Quick Look false positives")
    @MainActor
    func fullscreenLayer3CaptureCanvasIsRecognizedWithoutFalsePositivesOnQuickLookOrMiniWidgets() {
        let monitors = [
            (
                frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                safeArea: CGRect(x: 0, y: 38, width: 2560, height: 1402)
            )
        ]

        // Qt 6 QCocoaWindow full-display capture canvas (layer 3) -> MUST be recognized.
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 3,
                bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )
        // Finder Quick Look floating panel (layer 3, non-fullscreen) -> MUST remain false.
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 3,
                bounds: CGRect(x: 910, y: 64, width: 741, height: 1341),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == false
        )
        // WeChat small 64x64 floating mini-widget at layer 3 -> MUST remain false.
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 3,
                bounds: CGRect(x: 587, y: 1206, width: 64, height: 64),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == false
        )

        // Expanded screenshot shortcuts on 'A' (keyCode == 0) across both detectors.
        let expectedAccepted: [ShortcutModifiers] = [
            [.control, .command],
            [.command, .option],
            [.control, .shift],
            [.control, .option],
            [.control, .option, .command],
            [.control, .shift, .command]
        ]
        for mods in expectedAccepted {
            #expect(AppContainer.isObservedScreenshotShortcut(keyCode: 0, modifiers: mods) == true)
            #expect(LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: 0, modifiers: mods) == true)
        }
        for rejected in [ShortcutModifiers([.option]), ShortcutModifiers([.command])] {
            #expect(AppContainer.isObservedScreenshotShortcut(keyCode: 0, modifiers: rejected) == false)
            #expect(LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: 0, modifiers: rejected) == false)
        }
    }

    @Test("Alpha-capable TabStack cleanup preserves alpha 0, restores parked frames, clears early-return state, and isolates dual-pane overlays")
    @MainActor
    func alphaCapableTabStackCleanupAndEarlyReturnAndDualPaneOverlayIsolation() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        // Part A ([P2]): Alpha-capable TabStack (`setWindowAlpha(0.0)` succeeds) with SIP fallback enabled.
        configureSIPEnforcedSkyLight(harness.skyLightBridge, failAlpha: false)

        let driver = ScreenshotVisibilityDriverSpy()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidChrome: pid_t = 9931
        let pidWeChat: pid_t = 9932
        let wChrome = WindowID(99311)
        let wWeChat = WindowID(99321)
        let wWeChatActive = WindowID(99322)
        let initialWeChatFrame = CGRect(x: 40, y: 60, width: 1200, height: 860)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wChrome,
                pid: pidChrome,
                title: "Chrome",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 40, y: 60, width: 1200, height: 860),
                isMain: true,
                isFocused: true
            )
        ], for: pidChrome)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: initialWeChatFrame,
                isMain: true,
                isFocused: false
            )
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
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        states[paneID] = BentoPaneRuntimeState(
            id: paneID,
            title: "Main",
            windowIDs: [wChrome, wWeChat],
            activeTabIndex: 0,
            mruWindowIDs: [wChrome, wWeChat]
        )
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wChrome)
        #expect(container.tabStackHiddenWindowIDs.contains(wWeChat) == true)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wWeChat] == Float(0.0))
        #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
        let expectedPaneFrame = try #require(
            try harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame
        )

        let overlayActive = OSAllocatedUnfairLock(initialState: true)
        container.stageManager.overlayTransitionGraceSeconds = 0.02
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat && overlayActive.withLock { $0 }
        }

        // Fire Ctrl+Cmd+A -> inactive TabStack window gets corner-parked and tracked in overlayConcealedOriginalFramesByWindowID.
        let snapshot = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: 0,
            modifiers: [.control, .command],
            timestamp: 3.0
        )
        let hotkeyRouter = container.hotkeyRouter
        _ = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = hotkeyRouter.handleEventTapSnapshot(snapshot)
                continuation.resume(returning: result)
            }
        }
        #expect(container.overlayConcealedOriginalFramesByWindowID[wWeChat] != nil)
        #expect(container.stageManager.hasActiveOrRecentOverlayWindow(forPID: pidWeChat) == true)
        await waitUntil(timeoutMs: 1200) {
            let current = try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame
            return current != nil && current != expectedPaneFrame
        }

        // Close overlay -> TabStack keeps alpha == 0.0 (isPIDNowHidden == false), must preserve alpha 0 AND unpark frame.
        overlayActive.withLock { $0 = false }
        container.scheduleDeferredTabStackOverlayResync(
            for: pidWeChat,
            pollInterval: .milliseconds(25),
            maxAttempts: 25
        )
        await waitUntil(timeoutMs: 1200) {
            container.tabStackDeferredResyncTasksByPID[pidWeChat] == nil
        }
        await waitUntil(timeoutMs: 1200) {
            (try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame) == expectedPaneFrame
        }
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wWeChat] == Float(0.0))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame) == expectedPaneFrame)
        #expect(container.overlayConcealedOriginalFramesByWindowID[wWeChat] == nil)

        // Part B ([P3 #1]): Early-return via system-chrome click must still clear overlayConcealedOriginalFramesByWindowID.
        overlayActive.withLock { $0 = true }
        container.prepareInactiveScreenshotAppsForShortcut()
        #expect(container.overlayConcealedOriginalFramesByWindowID[wWeChat] != nil)
        #expect(container.stageManager.hasActiveOrRecentOverlayWindow(forPID: pidWeChat) == true)
        await waitUntil(timeoutMs: 1200) {
            let current = try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat)?.frame
            return current != nil && current != expectedPaneFrame
        }

        overlayActive.withLock { $0 = false }
        let hitDock = container.recordObservedPointerClickForSystemChrome(
            atCGPoint: CGPoint(x: 500, y: 10),
            isDown: true,
            windowServerWindows: [
                SystemChromeClickTracker.WindowServerEntry(
                    ownerPID: 77,
                    layer: 20,
                    bounds: CGRect(x: 400, y: 0, width: 300, height: 60),
                    alpha: 1.0,
                    ownerName: "Dock",
                    ownerBundleID: "com.apple.dock"
                )
            ]
        )
        #expect(hitDock == true)
        container.scheduleDeferredTabStackOverlayResync(
            for: pidWeChat,
            pollInterval: .milliseconds(20),
            maxAttempts: 10
        )
        await waitUntil(timeoutMs: 1200) {
            container.tabStackDeferredResyncTasksByPID[pidWeChat] == nil
        }
        #expect(container.overlayConcealedOriginalFramesByWindowID[wWeChat] == nil)
        container.clearRecentSystemChromeActivationClick()

        // Part C ([P3 #2]): Dual-pane PID owning both an active visible window (Pane 1) and an inactive tab (Pane 2)
        // must NOT switch Pane 2 away from Chrome when AX transiently focuses the inactive tab during overlay.
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expectedPaneFrame,
                isMain: true,
                isFocused: false
            ),
            AXWindowSnapshot(
                windowID: wWeChatActive,
                pid: pidWeChat,
                title: "微信图片预览",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 980, y: 60, width: 900, height: 860),
                isMain: false,
                isFocused: false
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let pane1ID = UUID(uuidString: "21111111-1111-4111-8111-111111111101")!
        let pane2ID = UUID(uuidString: "21111111-1111-4111-8111-111111111102")!
        var twoPaneStates = container.bentoPaneStatesByStageDisplay[sdKey] ?? [:]
        twoPaneStates[pane1ID] = BentoPaneRuntimeState(
            id: pane1ID,
            title: "Primary",
            windowIDs: [wWeChatActive],
            activeTabIndex: 0,
            mruWindowIDs: [wWeChatActive]
        )
        twoPaneStates[pane2ID] = BentoPaneRuntimeState(
            id: pane2ID,
            title: "Secondary",
            windowIDs: [wChrome, wWeChat],
            activeTabIndex: 0,
            mruWindowIDs: [wChrome, wWeChat]
        )
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: twoPaneStates, activeWindowID: wChrome)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[pane2ID]?.activeWindowID == wChrome)

        overlayActive.withLock { $0 = true }
        container.stageManager.recordRecentOverlaySession(forPID: pidWeChat, duration: 4.0)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidChrome,
                bundleIdentifier: "com.google.Chrome",
                localizedName: "Google Chrome",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: false
            ),
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "微信",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expectedPaneFrame,
                isMain: true,
                isFocused: true
            ),
            AXWindowSnapshot(
                windowID: wWeChatActive,
                pid: pidWeChat,
                title: "微信图片预览",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 980, y: 60, width: 900, height: 860),
                isMain: false,
                isFocused: false
            )
        ], for: pidWeChat)
        await container.windowTracker.refresh(pid: pidWeChat)
        await container.stageManager.waitForPendingTrackerEvents()
        await container.handleApplicationActivated(pid: pidWeChat)

        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[pane2ID]?.activeWindowID == wChrome)
    }
}
