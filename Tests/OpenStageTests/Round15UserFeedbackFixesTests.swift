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

@Suite("Round 15: User Feedback Fixes (#1-#8)", .serialized)
struct Round15UserFeedbackFixesTests {
    @MainActor
    private func makeMouseEvent(
        type: NSEvent.EventType,
        windowPoint: CGPoint,
        windowNumber: Int,
        clickCount: Int = 1
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: clickCount,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
    }

    @MainActor
    private func collectTabChipViews(in root: NSView) -> [TabChipInteractionNSView] {
        var found: [TabChipInteractionNSView] = []
        if let chip = root as? TabChipInteractionNSView {
            found.append(chip)
        }
        for child in root.subviews {
            found.append(contentsOf: collectTabChipViews(in: child))
        }
        return found
    }

    private func configureSIPEnforcedSkyLight(_ bridge: FakeSkyLightBridge) {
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
        }
    }

    // MARK: - #1 Cross-Stage WeChat Screenshot Support

    @Test("#1: Cross-stage WeChat screenshot does not hide WeChat or steal focus when WeChat unhides or shows a transparent capture shield")
    @MainActor
    func testItem1_CrossStageWeChatScreenshotDoesNotHideAppOrStealFocus() async throws {
        // 1a. Transparent fullscreen mouse-capture shield (alpha == 0.0, layer >= 20) MUST be recognized as an active overlay.
        let monitors: [(frame: CGRect, safeArea: CGRect)] = [
            (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), safeArea: CGRect(x: 0, y: 38, width: 1440, height: 862))
        ]
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 25,
                bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                alpha: 0.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )

        // 1b. When WeChat (inactive Stage 1) unhides during an active screenshot overlay session,
        // `stashLeakedInactiveWindowIfNeeded` MUST NOT re-stash WeChat via `app.hide()` or refocus Stage 2's editor!
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.stageManager.inactiveLeakGuardGraceSeconds = 0

        let pidWeChat: pid_t = 9501
        let pidEditor: pid_t = 9502
        let wWeChat = WindowID(95011)
        let wEditor = WindowID(95021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidEditor, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 880, height: 640), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wEditor, pid: pidEditor, title: "Notes.txt", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 90, width: 920, height: 680), isMain: true, isFocused: false)
        ], for: pidEditor)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Work", mode: .native)
        try await container.stageManager.moveWindow(wEditor, toStageID: stage2.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        #expect(container.stageManager.activeStageID == stage2.id)
        try await Task.sleep(for: .milliseconds(350))

        // Simulate WeChat overlay active (e.g., user pressed Ctrl+Cmd+A on Stage 2)
        let overlayActiveLock = OSAllocatedUnfairLock<Bool>(initialState: true)
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat && overlayActiveLock.withLock { $0 }
        }

        // Remove wWeChat from stash journal as if macOS unhid WeChat for its screenshot UI,
        // and simulate AX reporting wWeChat focused/unhidden while the screenshot overlay is active.
        let focusCountBefore = harness.axClient.focusedWindows.count
        let raiseCountBefore = harness.axClient.raisedWindows.count
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 880, height: 640), isMain: true, isFocused: true)
        ], for: pidWeChat)
        await container.windowTracker.refresh(pid: pidWeChat)
        container.stageManager.reconcileTrackedWindowsNow()
        await container.stageManager.waitForPendingTrackerEvents()

        // Must NOT steal focus back to wEditor while WeChat's screenshot overlay is active,
        // and must NOT re-stash via windowStash.stashWindows (which hides pidWeChat).
        let focusAdded = harness.axClient.focusedWindows.dropFirst(focusCountBefore)
        let raiseAdded = harness.axClient.raisedWindows.dropFirst(raiseCountBefore)
        #expect(!focusAdded.contains(wEditor))
        #expect(!raiseAdded.contains(wEditor))
        // WeChat's main chat window should be concealed per-window via alpha 0 so it doesn't flash behind the crosshair.
        #expect((harness.skyLightBridge.snapshot().windowAlphas[wWeChat] ?? 1.0) < 0.05)

        // Once the screenshot overlay closes, deferred/explicit re-isolation cleans up and re-stashes WeChat into Stage 1.
        overlayActiveLock.withLock { $0 = false }
        container.stageManager.overlayTransitionGraceSeconds = 0
        #expect(container.stageManager.reisolateUninvitedInactivePIDIfNeeded(pidWeChat) == true)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wWeChat) == true)
    }

    // MARK: - #2 Cross-Stage Preview File Open Stays in Current Stage

    @Test("#2: Opening a new Preview file from another app or right-click menu stays in current Stage even when followActivatedWindowStage is enabled")
    @MainActor
    func testItem2_CrossStagePreviewOpenNewFileStaysInCurrentStage() async throws {
        for followEnabled in [false, true] {
            let harness = M8AppTestHarness()
            defer { harness.cleanup() }
            configureSIPEnforcedSkyLight(harness.skyLightBridge)
            let container = harness.container
            container.preferencesStore.followActivatedWindowStage = followEnabled

            let pidPreview: pid_t = 9511
            let pidWeChat: pid_t = 9512
            let wOldPDF = WindowID(95111)
            let wNewPDF = WindowID(95112)
            let wWeChat = WindowID(95121)

            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOldPDF, pid: pidPreview, title: "old.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: true, isFocused: true, documentURL: "file:///tmp/old.pdf")
            ], for: pidPreview)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 70, width: 900, height: 680), isMain: true, isFocused: false)
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native)
            try await container.stageManager.moveWindow(wWeChat, toStageID: stage2.id, atZIndex: nil)
            _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
            #expect(container.stageManager.activeStageID == stage2.id)
            // Wait past the 0.30s post-switch bounce cooldown so handleApplicationActivated runs the real handoff path.
            try await Task.sleep(for: .milliseconds(350))

            // User is actively working in WeChat on Stage 2
            await container.handleApplicationActivated(pid: pidWeChat)

            // User right-clicks a file in WeChat and clicks "Open with Preview" in an NSMenu at layer 101.
            // This MUST NOT be misclassified as a Dock / StatusBar system chrome click!
            let contextMenuEntry = SystemChromeClickTracker.WindowServerEntry(
                ownerPID: pidWeChat,
                layer: 101,
                bounds: CGRect(x: 420, y: 300, width: 180, height: 220),
                alpha: 1.0
            )
            let flaggedChrome = container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 460, y: 340),
                isDown: true,
                windowServerWindows: [contextMenuEntry]
            )
            #expect(flaggedChrome == false)
            #expect(container.hasRecentSystemChromeActivationClick() == false)

            // macOS activates Preview ~60ms BEFORE wNewPDF appears in AXWindows
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isHidden: false, isActive: true),
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: false, isActive: false)
            ])
            let activationTask = Task { @MainActor in
                await container.handleApplicationActivated(pid: pidPreview)
            }
            try await Task.sleep(for: .milliseconds(50))
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOldPDF, pid: pidPreview, title: "old.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/old.pdf"),
                AXWindowSnapshot(windowID: wNewPDF, pid: pidPreview, title: "new.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 80, width: 860, height: 660), isMain: true, isFocused: true, documentURL: nil)
            ], for: pidPreview)
            await activationTask.value
            await container.windowTracker.refreshNow()
            await container.stageManager.waitForPendingTrackerEvents()

            // Must stay in Stage 2 (NEVER jump back to Stage 1), with wNewPDF in Stage 2 and wOldPDF in Stage 1.
            #expect(container.stageManager.activeStageID == stage2.id)
            #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wNewPDF) == true)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wNewPDF) == false)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wOldPDF) == true)
        }
    }

    // MARK: - #3 Fullscreen Chrome Operations Never Jump Back to Desktop Stage

    @Test("#3: Repeated interactions inside fullscreen Chrome never trigger system chrome false positives or jump back to Stage")
    @MainActor
    func testItem3_FullscreenChromeOperationsNeverJumpBackToDesktopStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.followActivatedWindowStage = true
        container.stageManager.inactiveLeakGuardGraceSeconds = 0

        let pidChrome: pid_t = 9521
        let pidStageApp: pid_t = 9522
        let pidLeakApp: pid_t = 9523
        let wChromeFS = WindowID(95211)
        let wChromeDesktop = WindowID(95212)
        let wChromePopup = WindowID(95213)
        let wStageApp = WindowID(95221)
        let wLeakApp = WindowID(95231)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidChrome, bundleIdentifier: "com.google.Chrome", localizedName: "Google Chrome", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidStageApp, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidLeakApp, bundleIdentifier: "com.example.Mail", localizedName: "Mail", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeDesktop, pid: pidChrome, title: "Desktop Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: false, isFocused: false, isFullscreen: false),
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Fullscreen Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true, isFocused: true, isFullscreen: true)
        ], for: pidChrome)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStageApp, pid: pidStageApp, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 80, width: 880, height: 640), isMain: true, isFocused: false)
        ], for: pidStageApp)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wLeakApp, pid: pidLeakApp, title: "Mail", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 140, y: 100, width: 880, height: 640), isMain: true, isFocused: false)
        ], for: pidLeakApp)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .tabbedLayout)
        try await container.stageManager.moveWindow(wStageApp, toStageID: stage2.id, atZIndex: nil)
        try await container.stageManager.moveWindow(wLeakApp, toStageID: stage1ID, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        #expect(container.stageManager.activeStageID == stage2.id)
        try await Task.sleep(for: .milliseconds(350))

        // Ensure fullscreen quarantine recognizes wChromeFS
        _ = container.syncNativeFullscreenQuarantine(from: container.windowTracker.windows)
        let mon = try #require(container.activeNonMirroredMonitors().first)

        // 1. Clicking fullscreen Chrome's top tab bar (y = 12), bottom area (maxY - 12),
        // or a Chrome omnibox/extension popup (layer = 101) MUST NOT register as a system chrome click!
        #expect(
            container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 300, y: 12),
                isDown: true,
                windowServerWindows: []
            ) == false
        )
        #expect(
            container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 500, y: mon.frame.maxY - 10),
                isDown: true,
                windowServerWindows: []
            ) == false
        )
        let chromeOmniboxPopup = SystemChromeClickTracker.WindowServerEntry(
            ownerPID: pidChrome,
            layer: 101,
            bounds: CGRect(x: 180, y: 76, width: 640, height: 320),
            alpha: 1.0
        )
        #expect(
            container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 320, y: 120),
                isDown: true,
                windowServerWindows: [chromeOmniboxPopup]
            ) == false
        )
        #expect(container.hasRecentSystemChromeActivationClick() == false)

        // 2. Repeated Chrome activations and focused-window shifts while in fullscreen Chrome
        // MUST NOT switch to Stage 1 or raise/focus desktop Chrome or Stage 2 desktop windows!
        let raiseCountBefore = harness.axClient.raisedWindows.count
        let focusCountBefore = harness.axClient.focusedWindows.count

        await container.handleApplicationActivated(pid: pidChrome)
        container.handleTrackerEventForAutoRetile(.focusedWindowChanged(wChromeDesktop))
        try await Task.sleep(for: .milliseconds(40))

        // Simulate Chrome focusing a transient extension popup inside fullscreen Space
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeDesktop, pid: pidChrome, title: "Desktop Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: false, isFocused: false, isFullscreen: false),
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Fullscreen Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true, isFocused: false, isFullscreen: true),
            AXWindowSnapshot(windowID: wChromePopup, pid: pidChrome, title: "Extension", role: "AXWindow", subrole: "AXDialog", frame: CGRect(x: 900, y: 60, width: 320, height: 420), isMain: false, isFocused: true, isFullscreen: false)
        ], for: pidChrome)
        await container.windowTracker.refresh(pid: pidChrome)
        await container.handleApplicationActivated(pid: pidChrome)

        // 3. Background inactive-Stage leak while in fullscreen Chrome MUST NOT refocus Stage 2's desktop window!
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wLeakApp, pid: pidLeakApp, title: "Mail", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 140, y: 100, width: 880, height: 640), isMain: true, isFocused: true)
        ], for: pidLeakApp)
        await container.windowTracker.refresh(pid: pidLeakApp)
        container.stageManager.reconcileTrackedWindowsNow()
        await container.stageManager.waitForPendingTrackerEvents()
        try await Task.sleep(for: .milliseconds(40))

        let raisedAfter = harness.axClient.raisedWindows.dropFirst(raiseCountBefore)
        let focusedAfter = harness.axClient.focusedWindows.dropFirst(focusCountBefore)
        #expect(container.stageManager.activeStageID == stage2.id)
        #expect(!raisedAfter.contains(wChromeDesktop))
        #expect(!focusedAfter.contains(wChromeDesktop))
        #expect(!raisedAfter.contains(wStageApp))
        #expect(!focusedAfter.contains(wStageApp))
    }

    // MARK: - #4 Instant 0ms Tab Bar Restore on 3-Finger Swipe Back from Fullscreen Chrome

    @Test("#4: Swiping back from fullscreen Chrome restores Stage 2 tab bar synchronously in 0ms reusing pooled panel")
    @MainActor
    func testItem4_SwipeBackFromFullscreenChromeRestoresTabBarSynchronouslyWithPooledPanel() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidEditor: pid_t = 9531
        let pidChrome: pid_t = 9532
        let wEditor = WindowID(95311)
        let wChromeFS = WindowID(95321)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidEditor, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidChrome, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wEditor, pid: pidEditor, title: "Doc.md", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 900, height: 700), isMain: true, isFocused: true)
        ], for: pidEditor)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true, isFocused: false, isFullscreen: false)
        ], for: pidChrome)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let targetPaneID = try #require(container.presetPaneTabOverlayController.activePanels.keys.first)
        let panelBefore = try #require(container.presetPaneTabOverlayController.activePanels[targetPaneID])
        let reusedBefore = container.presetPaneTabOverlayController.reusedPanelCount

        // Enter fullscreen Chrome Space -> Desktop-Space tab bars stay warm in place (no teardown/orderOut)
        // so WindowServer composites them at 0ms/120Hz when swiping back from fullscreen Chrome.
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidEditor, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidChrome, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true, isFocused: true, isFullscreen: true)
        ], for: pidChrome)
        await container.windowTracker.refresh(pid: pidChrome)
        container.simulatedOnScreenWindowIDsForTesting = [wChromeFS]
        container.handleActiveSpaceChangedForOverlays()
        #expect(container.presetPaneTabOverlayController.activePanels[targetPaneID] === panelBefore)

        // Swipe right from fullscreen Chrome back to Stage 2:
        // At the moment activeSpaceDidChangeNotification fires, windowTracker may still have STALE
        // wChromeFS(isFocused: true, isFullscreen: true) while desktop wEditor is already onscreen (and wChromeFS is NOT onscreen).
        // Simulate live desktop Space being active again (wEditor onscreen, wChromeFS offscreen):
        container.simulatedOnScreenWindowIDsForTesting = [wEditor]
        container.handleActiveSpaceChangedForOverlays()

        // MUST remain live synchronously on the exact same call (0ms — no Task.sleep, zero teardown/recycle churn)!
        let panelAfter = try #require(container.presetPaneTabOverlayController.activePanels[targetPaneID])
        #expect(panelAfter === panelBefore)
        #expect(container.presetPaneTabOverlayController.reusedPanelCount == reusedBefore)
    }

    // MARK: - #5 Tab Drag Backward Reorders to Intermediate Slots (Not Just Index 0)

    @Test("#5: Dragging a tab backward lands accurately on intermediate slots (3->2, 3->1, 2->1) without cascading to index 0")
    @MainActor
    func testItem5_TabDragBackwardReordersToIntermediateSlotsNotJustFirst() async throws {
        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.teardown() }

        let paneID = UUID()
        let primaryHeight: CGFloat = 900
        let barFrame = CGRect(x: 40, y: 80, width: 960, height: 32)
        let tabIDs = [WindowID(95401), WindowID(95402), WindowID(95403), WindowID(95404)]

        var reorderedResults: [(windowID: WindowID, toIndex: Int)] = []
        controller.onReorderTab = { _, wid, idx in
            reorderedResults.append((wid, idx))
        }

        let pane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 40, y: 80, width: 960, height: 600),
            tabBarFrame: barFrame,
            contentFrame: CGRect(x: 40, y: 112, width: 960, height: 568),
            runtime: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: tabIDs, activeTabIndex: 3),
            activeWindowID: tabIDs[3],
            inactiveWindowIDs: Array(tabIDs.prefix(3))
        )
        let layout = BentoSolvedLayout(
            presetID: UUID(),
            isLockedStructure: false,
            panes: [pane],
            splitHandles: [],
            windowMutations: []
        )
        controller.show(
            layout: layout,
            windowTitles: [
                tabIDs[0]: "Alpha Tab",
                tabIDs[1]: "Bravo Tab",
                tabIDs[2]: "Charlie Tab",
                tabIDs[3]: "Delta Tab"
            ],
            windowBundleIDs: Dictionary(uniqueKeysWithValues: tabIDs.map { ($0, "com.example.app") }),
            windowPIDs: Dictionary(uniqueKeysWithValues: tabIDs.enumerated().map { ($0.element, pid_t(9540 + $0.offset)) }),
            primaryDisplayHeight: primaryHeight
        )
        let panel = try #require(controller.activePanels[paneID])
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(40))

        let contentView = try #require(panel.contentView)
        let chipViews = collectTabChipViews(in: contentView)
            .sorted { $0.convert(.zero, to: nil).x < $1.convert(.zero, to: nil).x }
        #expect(chipViews.count == 4)

        let chipRectsInWindow = chipViews.map { $0.convert($0.bounds, to: nil) }
        let chip3 = chipViews[3]
        let rect3 = chipRectsInWindow[3]
        let rect2 = chipRectsInWindow[2]
        let rect1 = chipRectsInWindow[1]
        let startPt = CGPoint(x: rect3.midX, y: rect3.midY)

        // Case A: Drag tab 3 left in multiple incremental frames so its leading edge crosses tab 2's midpoint
        // (landing at index 2), while staying well right of tab 1's midpoint!
        let targetDeltaToSlot2 = (rect2.midX - 10) - rect3.minX
        chip3.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: startPt, windowNumber: panel.windowNumber))
        for step in 1...6 {
            let frac = CGFloat(step) / 6.0
            let pt = CGPoint(x: startPt.x + targetDeltaToSlot2 * frac, y: startPt.y)
            chip3.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: pt, windowNumber: panel.windowNumber))
            panel.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        let endPtSlot2 = CGPoint(x: startPt.x + targetDeltaToSlot2, y: startPt.y)
        chip3.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: endPtSlot2, windowNumber: panel.windowNumber))

        let firstReorder = try #require(reorderedResults.last)
        #expect(firstReorder.windowID == tabIDs[3])
        #expect(firstReorder.toIndex == 2)

        // Wait for layout settle and test Case B: Drag tab 3 left across tab 2 AND tab 1 (landing at index 1, NOT 0)
        reorderedResults.removeAll()
        try await Task.sleep(for: .milliseconds(30))
        let targetDeltaToSlot1 = (rect1.midX - 10) - rect3.minX
        chip3.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: startPt, windowNumber: panel.windowNumber))
        for step in 1...8 {
            let frac = CGFloat(step) / 8.0
            let pt = CGPoint(x: startPt.x + targetDeltaToSlot1 * frac, y: startPt.y)
            chip3.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: pt, windowNumber: panel.windowNumber))
            panel.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        let endPtSlot1 = CGPoint(x: startPt.x + targetDeltaToSlot1, y: startPt.y)
        chip3.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: endPtSlot1, windowNumber: panel.windowNumber))

        let secondReorder = try #require(reorderedResults.last)
        #expect(secondReorder.windowID == tabIDs[3])
        #expect(secondReorder.toIndex == 1)
    }

    // MARK: - #6 Tab Bar Does Not Auto-Shorten When Active App Window Is Smaller

    @Test("#6: Tab bar keeps full preset pane width even when active app window is smaller than tab bar")
    @MainActor
    func testItem6_TabBarDoesNotShrinkWhenActiveAppWindowIsSmallerThanTabBar() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.bentoTabBarPlacement = .top
        container.preferencesStore.bentoReserveTabBarSpace = true

        let pidSmall: pid_t = 9551
        let wSmall = WindowID(95511)
        let smallMax = CGSize(width: 480, height: 420)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidSmall, bundleIdentifier: "com.example.mini", localizedName: "Mini", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSmall, pid: pidSmall, title: "Mini", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: smallMax.width, height: smallMax.height), isMain: true, isFocused: true)
        ], for: pidSmall)
        harness.axClient.setMaxSize(smallMax, for: wSmall)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let model = try #require(container.presetPaneTabOverlayController.activeModels.values.first)
        #expect(abs(model.cgTabBarFrame.width - mon.safeAreaFrame.width) <= 32.0)
        #expect(model.cgTabBarFrame.width > smallMax.width + 200.0)
    }

    // MARK: - #7 Switching Stage 2 Back to Stage 1 Retains WeChat in Tab Bar

    @Test("#7: Switching from Stage 2 back to Stage 1 retains WeChat in Stage 1 tab bar across stale hidden/minimized flags and empty AX window polls")
    @MainActor
    func testItem7_SwitchingStage2BackToStage1RetainsWeChatInTabBar() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 9561
        let pidSafari: pid_t = 9562
        let pidCode: pid_t = 9563
        let wWeChat = WindowID(95611)
        let wSafari = WindowID(95621)
        let wCode = WindowID(95631)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidCode, bundleIdentifier: "com.microsoft.VSCode", localizedName: "VS Code", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: pidSafari, title: "Safari", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: true, isFocused: false)
        ], for: pidSafari)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCode, pid: pidCode, title: "VS Code", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 1100, height: 760), isMain: true, isFocused: false)
        ], for: pidCode)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .tabbedLayout)
        try await container.stageManager.moveWindow(wCode, toStageID: stage2.id, atZIndex: nil)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        let paneID1 = try #require(container.bentoPaneStatesByStageDisplay[sdKey1]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey1] = [
            paneID1: BentoPaneRuntimeState(
                id: paneID1,
                title: "Main",
                windowIDs: [wWeChat, wSafari],
                activeTabIndex: 0,
                mruWindowIDs: [wWeChat, wSafari]
            )
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey1]?[paneID1]?.windowIDs == [wWeChat, wSafari])

        // Switch Stage 1 -> Stage 2 (WeChat gets hidden by Stage 1 stash; AX returns [] while hidden)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isHidden: true, isActive: false),
            RunningApplicationDescriptor(pid: pidCode, bundleIdentifier: "com.microsoft.VSCode", localizedName: "VS Code", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([], for: pidWeChat)
        await container.windowTracker.refresh(pid: pidWeChat)
        #expect(container.windowTracker.window(for: wWeChat)?.isHiddenByApp == true)

        // Switch Stage 2 -> Stage 1:
        // Right after unhide(), app.isHidden becomes false while WeChat's Qt/Cocoa window takes >200ms
        // to reappear in AXWindows (enumerateWindows still returns []).
        _ = try await container.stageManager.switchToStage(stage1ID, scope: .global, reason: .userAction)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidCode, bundleIdentifier: "com.microsoft.VSCode", localizedName: "VS Code", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        // Even while wWeChat still carries stale isHiddenByApp=true in windowTracker AND AX returns [],
        // neither retileActiveStage nor WindowInventoryCoordinator close confirmation may evict WeChat!
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey1]?[paneID1]?.windowIDs.contains(wWeChat) == true)

        await container.windowTracker.refresh(pid: pidWeChat)
        await container.windowInventoryCoordinator.processPendingCloseConfirmationsNow()
        await container.stageManager.waitForPendingTrackerEvents()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wWeChat) == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey1]?[paneID1]?.windowIDs.contains(wWeChat) == true)
        let activeTabIDs = container.presetPaneTabOverlayController.activeModels.values.flatMap(\.tabs).map(\.windowID)
        #expect(activeTabIDs.contains(wWeChat))
    }

    // MARK: - #8 Locked Custom Preset Tab Drag Does Not Show Self-Pane Locked Wall or Freeze Overlays

    @Test("#8: Locked custom preset tab drag avoids self-pane yellow locked wall, scopes cross-pane locked preview, and cleans up if mouseUp is missed")
    @MainActor
    func testItem8_LockedCustomPresetTabDragDoesNotShowSelfPaneLockedWallOrFreezeDropOverlays() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.bentoTabBarPlacement = .top
        container.preferencesStore.bentoReserveTabBarSpace = true

        let pane1ID = UUID()
        let pane2ID = UUID()
        let lockedPreset = BentoPreset(
            id: UUID(),
            name: "Custom Locked 2-Pane",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.4,
                first: .pane(id: pane1ID, title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )

        let pidA: pid_t = 9581
        let pidB: pid_t = 9582
        let wA = WindowID(95811)
        let wB = WindowID(95821)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.example.alpha", localizedName: "Alpha", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.example.beta", localizedName: "Beta", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Alpha", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 600, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Beta", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 600, y: 60, width: 800, height: 700), isMain: true, isFocused: false)
        ], for: pidB)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(lockedPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(lockedPreset.id, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            pane1ID: BentoPaneRuntimeState(id: pane1ID, title: "Left", windowIDs: [wA], activeTabIndex: 0),
            pane2ID: BentoPaneRuntimeState(id: pane2ID, title: "Right", windowIDs: [wB], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = container.presetPaneTabOverlayController
        let pane1Frame = try #require(overlay.paneFramesCGByID[pane1ID])
        let pane2Frame = try #require(overlay.paneFramesCGByID[pane2ID])

        // 1. Dragging wA slightly below pane1's tab bar into pane1's own top 20% area MUST NOT flash
        // a full-pane yellow "Structure Locked" overlay or mutate pane1's dropHighlight mid-drag!
        let selfPaneEdgeCG = CGPoint(x: pane1Frame.midX, y: pane1Frame.minY + 48)
        let selfPaneEdgeAppKit = CGPoint(x: selfPaneEdgeCG.x, y: mon.frame.height - selfPaneEdgeCG.y)
        overlay.handleTabDragChanged(
            sourcePaneID: pane1ID,
            windowID: wA,
            globalAppKitPoint: selfPaneEdgeAppKit,
            optionPressed: false
        )
        #expect(container.tabStackDropOverlayController.activeModel == nil)
        #expect(overlay.dropHighlights[pane1ID] == nil)

        // 2. Dragging wA onto pane2's outer right 20% edge shows .splitRejectedLocked on pane2
        // scoped strictly to the split half (never covering 100% of pane2).
        let otherPaneEdgeCG = CGPoint(x: pane2Frame.maxX - 8, y: pane2Frame.midY)
        let otherPaneEdgeAppKit = CGPoint(x: otherPaneEdgeCG.x, y: mon.frame.height - otherPaneEdgeCG.y)
        overlay.handleTabDragChanged(
            sourcePaneID: pane1ID,
            windowID: wA,
            globalAppKitPoint: otherPaneEdgeAppKit,
            optionPressed: false
        )
        let lockedModel = try #require(container.tabStackDropOverlayController.activeModel)
        #expect(lockedModel.resolution.highlight == .splitRejectedLocked)
        #expect(overlay.dropHighlights[pane2ID] == .splitRejectedLocked)
        #expect(lockedModel.previewCGFrame.width < pane2Frame.width * 0.75)

        // 3. If mouseUp is ever missed by the NSView mid-drag, the watchdog / release reconciler MUST
        // clean up drag ghost, drop highlights, and TabStackDropOverlay immediately so the screen never freezes!
        overlay.reconcileStuckDragIfMouseReleased(isLeftMouseButtonPressed: false)
        #expect(overlay.hasActiveDragGhost == false)
        #expect(overlay.dropHighlights.isEmpty)
        #expect(container.tabStackDropOverlayController.activeModel == nil)
        #expect(container.tabStackDropOverlayController.activePanel == nil)
    }
}
