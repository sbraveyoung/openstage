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

@Suite("Round 14: User Feedback Fixes (#1-#7)", .serialized)
struct Round14UserFeedbackFixesTests {
    @MainActor
    private func waitUntil(
        timeoutMs: Int = 1000,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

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
    private func makeSolvedTabBarLayout(
        paneID: UUID,
        cgTabBarFrame: CGRect,
        primaryHeight: CGFloat,
        placement: PresetTabBarPlacement
    ) -> BentoSolvedLayout {
        let contentY = placement == .top ? cgTabBarFrame.maxY : cgTabBarFrame.minY
        let paneFrame = CGRect(
            x: cgTabBarFrame.minX,
            y: cgTabBarFrame.minY,
            width: max(cgTabBarFrame.width, 600),
            height: max(cgTabBarFrame.height, 500)
        )
        let pane = BentoSolvedPane(
            id: paneID,
            frame: paneFrame,
            tabBarFrame: cgTabBarFrame,
            contentFrame: CGRect(
                x: placement == .left ? cgTabBarFrame.maxX : cgTabBarFrame.minX,
                y: contentY,
                width: max(200, paneFrame.width - (placement == .left ? cgTabBarFrame.width : 0)),
                height: max(200, paneFrame.height - (placement == .top ? cgTabBarFrame.height : 0))
            ),
            runtime: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [WindowID(8801)], activeTabIndex: 0),
            activeWindowID: WindowID(8801),
            inactiveWindowIDs: []
        )
        return BentoSolvedLayout(
            presetID: UUID(),
            isLockedStructure: false,
            panes: [pane],
            splitHandles: [],
            windowMutations: []
        )
    }

    // MARK: - #1 Tab Bar Blank Space Container Drag

    @Test("#1: Tab bar blank space uses native AppKit drag surface across frame moves and vertical rails")
    @MainActor
    func tabBarBlankSpaceNativeDragAndDoubleClick() async throws {
        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.teardown() }

        let paneID = UUID()
        var dragDeltas: [CGSize] = []
        var endedDeltas: [CGSize] = []
        var doubleClicks = 0
        controller.onContainerDragChanged = { _, delta in
            dragDeltas.append(delta)
        }
        controller.onContainerDragEnded = { _, delta in
            endedDeltas.append(delta)
        }
        controller.onContainerDoubleClick = { _ in
            doubleClicks += 1
        }

        let primaryHeight: CGFloat = 900
        let initialBar = CGRect(x: 40, y: 80, width: 900, height: 30)
        controller.show(
            layout: makeSolvedTabBarLayout(paneID: paneID, cgTabBarFrame: initialBar, primaryHeight: primaryHeight, placement: .top),
            windowTitles: [WindowID(8801): "Only One Tab"],
            windowBundleIDs: [WindowID(8801): "com.example.browser"],
            windowPIDs: [WindowID(8801): 8801],
            primaryDisplayHeight: primaryHeight
        )
        let panel = try #require(controller.activePanels[paneID])
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        let horizontalBlankPoint = CGPoint(x: 560, y: 15)
        let dragRegion = try #require(panel.contentView?.hitTest(horizontalBlankPoint))
        #expect(dragRegion.accessibilityIdentifier() == "OpenStage.PresetPaneTabBar.ContainerDragRegion")

        dragRegion.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: horizontalBlankPoint, windowNumber: panel.windowNumber))

        // First move +20x, +25y in CG (which is +20x, -25y in AppKit relative to panel).
        // Simulate container frame updating mid-drag without breaking active gesture state.
        dragRegion.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: CGPoint(x: horizontalBlankPoint.x + 20, y: horizontalBlankPoint.y - 25), windowNumber: panel.windowNumber))
        let movedBar = CGRect(x: initialBar.minX + 20, y: initialBar.minY + 25, width: initialBar.width, height: initialBar.height)
        controller.show(
            layout: makeSolvedTabBarLayout(paneID: paneID, cgTabBarFrame: movedBar, primaryHeight: primaryHeight, placement: .top),
            windowTitles: [WindowID(8801): "Only One Tab"],
            windowBundleIDs: [WindowID(8801): "com.example.browser"],
            windowPIDs: [WindowID(8801): 8801],
            primaryDisplayHeight: primaryHeight
        )
        panel.contentView?.layoutSubtreeIfNeeded()

        // Continuing drag while panel sits at (initial + (20, -25) AppKit) to cumulative +60x, +80y CG:
        // Relative to the moved panel, cursor is at (horizontalBlankPoint.x + 40, horizontalBlankPoint.y - 55).
        dragRegion.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: CGPoint(x: horizontalBlankPoint.x + 40, y: horizontalBlankPoint.y - 55), windowNumber: panel.windowNumber))
        dragRegion.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: CGPoint(x: horizontalBlankPoint.x + 40, y: horizontalBlankPoint.y - 55), windowNumber: panel.windowNumber))

        #expect(dragDeltas.isEmpty == false)
        let lastDrag = try #require(dragDeltas.last)
        #expect(abs(lastDrag.width - 60) <= 1.5)
        #expect(abs(lastDrag.height - 80) <= 1.5)
        let ended = try #require(endedDeltas.last)
        #expect(abs(ended.width - 60) <= 1.5)
        #expect(abs(ended.height - 80) <= 1.5)

        // Double click triggers toggle maximize
        dragRegion.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: horizontalBlankPoint, windowNumber: panel.windowNumber, clickCount: 2))
        dragRegion.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: horizontalBlankPoint, windowNumber: panel.windowNumber, clickCount: 2))
        #expect(doubleClicks == 1)

        // Vertical rail blank trailing space also supports dragging
        dragDeltas.removeAll()
        endedDeltas.removeAll()
        controller.tabBarPlacement = .left
        let railBar = CGRect(x: 40, y: 80, width: 42, height: 700)
        controller.show(
            layout: makeSolvedTabBarLayout(paneID: paneID, cgTabBarFrame: railBar, primaryHeight: primaryHeight, placement: .left),
            windowTitles: [WindowID(8801): "Only One Tab"],
            windowBundleIDs: [WindowID(8801): "com.example.browser"],
            windowPIDs: [WindowID(8801): 8801],
            primaryDisplayHeight: primaryHeight
        )
        let railPanel = try #require(controller.activePanels[paneID])
        railPanel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        let verticalBlankPoint = CGPoint(x: 21, y: 140)
        let railDragRegion = try #require(railPanel.contentView?.hitTest(verticalBlankPoint))
        #expect(railDragRegion.accessibilityIdentifier() == "OpenStage.PresetPaneTabBar.ContainerDragRegion")
        railDragRegion.mouseDown(with: try makeMouseEvent(type: .leftMouseDown, windowPoint: verticalBlankPoint, windowNumber: railPanel.windowNumber))
        railDragRegion.mouseDragged(with: try makeMouseEvent(type: .leftMouseDragged, windowPoint: CGPoint(x: verticalBlankPoint.x + 45, y: verticalBlankPoint.y - 65), windowNumber: railPanel.windowNumber))
        railDragRegion.mouseUp(with: try makeMouseEvent(type: .leftMouseUp, windowPoint: CGPoint(x: verticalBlankPoint.x + 45, y: verticalBlankPoint.y - 65), windowNumber: railPanel.windowNumber))
        let railEnded = try #require(endedDeltas.last)
        #expect(abs(railEnded.width - 45) <= 1.5)
        #expect(abs(railEnded.height - 65) <= 1.5)
    }

    // MARK: - #2 Relaunch on Non-Personal Stage Preserves Hidden WeChat Tab Snap

    @Test("#2: Relaunching on non-Personal stage preserves hidden WeChat pane assignment and snaps upon returning")
    @MainActor
    func relaunchOnOtherStagePreservesHiddenWeChatPaneAssignmentAndSnapsOnReturn() async throws {
        let harness1 = M8AppTestHarness()
        defer { harness1.cleanup() }
        let container1 = harness1.container

        let pidWeChat: pid_t = 9685
        let pidSafari: pid_t = 9686
        let wWeChat = WindowID(68501)
        let wSafari = WindowID(68601)

        func weChatSnapshot(frame: CGRect, isFocused: Bool = true) -> AXWindowSnapshot {
            AXWindowSnapshot(
                windowID: wWeChat,
                pid: pidWeChat,
                title: "WeChat",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: frame,
                isMain: true,
                isFocused: isFocused
            )
        }

        func safariSnapshot(frame: CGRect, isFocused: Bool = true) -> AXWindowSnapshot {
            AXWindowSnapshot(
                windowID: wSafari,
                pid: pidSafari,
                title: "Safari",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: frame,
                isMain: true,
                isFocused: isFocused
            )
        }

        harness1.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false)
        ])
        harness1.axClient.setWindows([weChatSnapshot(frame: CGRect(x: 40, y: 80, width: 780, height: 640))], for: pidWeChat)
        harness1.axClient.setWindows([safariSnapshot(frame: CGRect(x: 120, y: 120, width: 1000, height: 700), isFocused: false)], for: pidSafari)

        await container1.start()
        await container1.windowTracker.refreshAll()

        let mon101 = try #require(container1.activeNonMirroredMonitors().first(where: { $0.displayID == 101 }))
        let personalStageID = try #require(container1.stageManager.activeStageID)
        _ = try container1.stageManager.renameStage(id: personalStageID, name: "个人")
        _ = try container1.stageManager.setStageMode(id: personalStageID, mode: .tabbedLayout)
        await container1.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        container1.preferencesStore.springAnimationEnabled = false
        let workStage = try await container1.stageManager.createStage(name: "Work", mode: .native)
        try await container1.stageManager.moveWindow(wSafari, toStageID: workStage.id, atZIndex: nil)

        let personalSDKey = AppContainer.StageDisplayKey(stageID: personalStageID, displayKey: mon101.stableKey)
        await waitUntil {
            container1.bentoPaneStatesByStageDisplay[personalSDKey]?.values.contains(where: { $0.windowIDs.contains(wWeChat) }) == true
        }
        #expect(container1.bentoPaneStatesByStageDisplay[personalSDKey]?.values.contains(where: { $0.windowIDs.contains(wWeChat) }) == true)

        // Switch away to Work stage, persist workspace layout cleanly, then quit container1
        _ = try await container1.stageManager.switchToStage(workStage.id, scope: .global, reason: .userAction)
        harness1.axClient.setWindows([safariSnapshot(frame: CGRect(x: 120, y: 120, width: 1000, height: 700), isFocused: true)], for: pidSafari)
        await container1.windowTracker.refreshAll()
        container1.flushPendingWorkspaceLayoutSave()
        container1.shutdown()

        // Relaunch OpenStage while Work stage is active and WeChat in inactive Personal stage is hidden (0 live AX windows)
        let axClient2 = FakeAXClient()
        axClient2.setWindows([], for: pidWeChat)
        axClient2.setWindows([safariSnapshot(frame: CGRect(x: 120, y: 120, width: 1000, height: 700), isFocused: true)], for: pidSafari)

        let runningApps2 = FakeRunningApplicationProvider()
        runningApps2.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])

        let container2 = AppContainer(
            paths: harness1.paths,
            durableFile: DurableFile(),
            secretStore: harness1.secretStore,
            permissionsManager: harness1.permissionsManager,
            launchAtLoginManager: harness1.launchAtLoginManager,
            singleInstanceCoordinator: harness1.singleInstanceCoordinator,
            symbolLoader: CustomSymbolLoader(searchDirectories: [M8AppTestHarness.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)]),
            urlRouter: URLSchemeRouter(),
            userDefaults: harness1.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: axClient2,
            skyLightBridge: FakeSkyLightBridge(),
            displayScreenReader: harness1.displayScreenReader,
            displaySerialReader: harness1.displaySerialReader,
            windowThumbnailProvider: FakeWindowThumbnailProvider(),
            browserScripting: harness1.browserScripting,
            aiTransport: harness1.aiTransport,
            symbolicHotKeyGuard: harness1.symbolicHotKeyGuard,
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: FakeMultitouchFrameProvider(),
            multitouchWatcher: FakeMultitouchDeviceWatcher(initialDeviceCount: 1),
            runningAppProvider: runningApps2,
            notificationBadgeProvider: FakeAppNotificationBadgeProvider()
        )
        defer { container2.shutdown() }
        container2.preferencesStore.springAnimationEnabled = false

        await container2.start()
        await container2.windowTracker.refreshAll()

        #expect(container2.stageManager.activeStageID == workStage.id)
        // Must still retain hidden wWeChat inside 个人's TabStack pane even though WeChat had 0 live windows at relaunch
        let restoredStates = container2.bentoPaneStatesByStageDisplay[personalSDKey]
        #expect(restoredStates?.values.contains(where: { $0.windowIDs.contains(wWeChat) }) == true)

        // Switch back to 个人; WeChat unhides shortly after switch at an unsnapped rogue frame
        let unsnappedFrame = CGRect(x: 920, y: 310, width: 620, height: 480)
        _ = try await container2.stageManager.switchToStage(personalStageID, scope: .global, reason: .userAction)
        axClient2.setWindows([weChatSnapshot(frame: unsnappedFrame, isFocused: true)], for: pidWeChat)
        await container2.windowTracker.refreshAll()

        await waitUntil(timeoutMs: 1200) {
            guard let liveWeChat = try? axClient2.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat),
                  let states = container2.bentoPaneStatesByStageDisplay[personalSDKey],
                  states.values.contains(where: { $0.windowIDs.contains(wWeChat) }) else {
                return false
            }
            return abs(liveWeChat.frame.origin.x - unsnappedFrame.origin.x) > 20
                && abs(liveWeChat.frame.width - unsnappedFrame.width) > 100
        }

        let snappedWeChat = try #require(try? axClient2.readWindowSnapshot(pid: pidWeChat, windowID: wWeChat))
        #expect(abs(snappedWeChat.frame.width - unsnappedFrame.width) > 100)
        #expect(abs(snappedWeChat.frame.origin.x - unsnappedFrame.origin.x) > 20)
        #expect(container2.bentoPaneStatesByStageDisplay[personalSDKey]?.values.contains(where: { $0.windowIDs.contains(wWeChat) }) == true)
    }

    // MARK: - #3 Switcher Scrub Debounce & Thumbnail Cache Stability

    @Test("#3: Switcher holds >24 thumbnails without eviction and debounces hover preview/tab work during fast mouse scrub")
    @MainActor
    func switcherScrubDebounceAndLargeCache() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageR14Switcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var initialWindows: [TrackedWindow] = []
        for idx in 1...28 {
            let isBrowser = (idx % 2 == 1)
            initialWindows.append(
                M2StageTestFixtures.makeTrackedWindow(
                    id: UInt32(1000 + idx),
                    pid: pid_t(2000 + idx),
                    bundleIdentifier: isBrowser ? "com.apple.Safari" : "com.apple.Terminal",
                    appName: isBrowser ? "Safari" : "Terminal",
                    title: "Window \(idx)",
                    isFocused: idx == 1
                )
            )
        }
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: initialWindows,
            focusedWindowID: initialWindows[0].windowID
        )
        try await harness.manager.bootstrap()

        let thumbProvider = FakeWindowThumbnailProvider(
            defaultImage: M5TestImages.makeSolidCGImage(width: 16, height: 16)
        )
        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: thumbProvider,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { [.command] },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        let browserFetchCount = OSAllocatedUnfairLock(initialState: 0)
        controller.browserTabsLoader = { _ in
            browserFetchCount.withLock { $0 += 1 }
            return .loaded([
                SwitcherBrowserTabItem(
                    id: "tab-1",
                    browserName: "Safari",
                    bundleIdentifier: "com.apple.Safari",
                    windowIndex: 1,
                    tabIndex: 1,
                    title: "Docs",
                    urlString: "https://example.com",
                    isActive: true
                )
            ])
        }

        controller.setLayoutMode(.listPreview)
        #expect(controller.show(scope: .allWindows, interactive: true) == true)

        await waitUntil(timeoutMs: 1500) {
            controller.thumbnails.count == 28
        }
        // Cache must retain all 28 thumbnails instead of evicting down to 24 (causing preview <-> icon flicker)
        #expect(controller.thumbnails.count == 28)

        // Allow show()'s initial selected-item preview debounce to settle before capturing the scrub baseline.
        try await Task.sleep(for: .milliseconds(260))

        let baselineCaptureCount = thumbProvider.requestedCaptures.count
        let panel = try #require(controller.activePanel)
        controller.handlePointerMoved(globalAppKitPoint: CGPoint(x: panel.frame.midX + 20, y: panel.frame.midY + 20))

        // Rapid mouse scrub across 8 windows must NOT synchronously burst captureThumbnail calls or flicker .loading
        let scrubTargets = Array(controller.flattenedItems.dropFirst().prefix(8))
        for item in scrubTargets {
            controller.selectItemFromHover(item.selectionKey)
        }
        #expect(thumbProvider.requestedCaptures.count == baselineCaptureCount)
        #expect(controller.viewModel.selectedBrowserTabsState != .loading)

        // Wait for debounce to settle on the final hovered item only
        try await Task.sleep(for: .milliseconds(280))
        let additionalCaptures = Array(thumbProvider.requestedCaptures.dropFirst(baselineCaptureCount))
        #expect(additionalCaptures.count <= 2)
        if let finalItem = scrubTargets.last, !additionalCaptures.isEmpty {
            #expect(additionalCaptures.allSatisfy { $0.windowID == finalItem.windowID })
        }

        // Stale-while-revalidate: pruning well past TTL (e.g. +30s) must keep cached CGImages non-nil rather than dropping to icon
        let probeWindowID = initialWindows[0].windowID
        let cachedBeforePrune = controller.thumbnails[probeWindowID]
        #expect(cachedBeforePrune != nil)
        controller.pruneThumbnailCache(nowUptime: ProcessInfo.processInfo.systemUptime + 30.0)
        #expect(controller.thumbnails[probeWindowID] != nil)
        controller.dismiss()
    }

    // MARK: - #5 WeChat Cross-Stage Screenshot Shortcut Pass-Through & Overlay Guard

    @Test("#5: Cross-stage WeChat screenshot shortcut (Ctrl+Cmd+A) passes through and elevated overlay pauses background hide until closed")
    @MainActor
    func crossStageWeChatScreenshotShortcutPassThroughAndOverlayGuard() async throws {
        #expect(LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: 0, modifiers: [.command, .control]) == true)
        #expect(LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: 20, modifiers: [.command, .shift]) == true)
        #expect(LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: 9, modifiers: [.command, .control]) == false)

        let monitors = [(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeArea: CGRect(x: 0, y: 25, width: 1920, height: 1055))]
        // Menu bar extra (layer 25 inside top menu bar strip) must NOT pause isolation
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 25,
                bounds: CGRect(x: 1620, y: 0, width: 32, height: 24),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == false
        )
        // Screenshot selection crosshair (layer 1000) & floating toolbar (layer 25 inside safeArea / layer 101) MUST pause isolation
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 1000,
                bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )
        #expect(
            StageManager.isElevatedTransientOverlayWindow(
                layer: 25,
                bounds: CGRect(x: 420, y: 380, width: 380, height: 48),
                alpha: 1.0,
                isOnscreen: true,
                monitors: monitors
            ) == true
        )

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        let pidWeChat: pid_t = 9785
        let pidSafari: pid_t = 9786
        let wWeChat = WindowID(78501)
        let wSafari = WindowID(78601)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidSafari, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "WeChat", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: pidSafari, title: "Safari", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 100, width: 960, height: 700), isMain: true, isFocused: true)
        ], for: pidSafari)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        _ = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native)
        try await container.stageManager.moveWindow(wSafari, toStageID: stage2.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        #expect(container.stageManager.activeStageID == stage2.id)
        try await Task.sleep(for: .milliseconds(350))

        let overlayActive = OSAllocatedUnfairLock(initialState: true)
        container.stageManager.overlayTransitionGraceSeconds = 0.05
        container.stageManager.pidHasActiveOverlayWindowProvider = { pid in
            pid == pidWeChat && overlayActive.withLock { $0 }
        }

        // While WeChat screenshot overlay is active, reisolation pauses and activating WeChat stays on Stage 2 without restoring Stage 2 focus away from toolbar
        #expect(container.stageManager.reisolateUninvitedInactivePIDIfNeeded(pidWeChat) == false)
        await container.handleApplicationActivated(pid: pidWeChat)
        #expect(container.stageManager.activeStageID == stage2.id)
        #expect(container.deferredReisolationTasksByPID[pidWeChat] != nil)

        // Even briefly after selection crosshair closes -> toolbar opens within transition grace, overlay protection holds
        let t0 = ProcessInfo.processInfo.systemUptime
        #expect(container.stageManager.hasActiveOrRecentOverlayWindow(forPID: pidWeChat, nowUptime: t0) == true)
        overlayActive.withLock { $0 = false }
        #expect(container.stageManager.hasActiveOrRecentOverlayWindow(forPID: pidWeChat, nowUptime: t0 + 0.02) == true)
        #expect(container.stageManager.hasActiveOrRecentOverlayWindow(forPID: pidWeChat, nowUptime: t0 + 0.10) == false)

        // Trigger deferred poll at fast test cadence and verify task finishes cleanly once overlay closes
        container.scheduleDeferredInactivePIDReisolation(for: pidWeChat, pollInterval: .milliseconds(25), maxAttempts: 20)
        await waitUntil(timeoutMs: 800) {
            container.deferredReisolationTasksByPID[pidWeChat] == nil
        }
        #expect(container.deferredReisolationTasksByPID[pidWeChat] == nil)
    }

    // MARK: - #6 Finder / Document Open in App Owning Inactive-Stage Windows

    @Test("#6: Opening a document from Finder in an app with inactive-stage windows keeps the new window visible in active Stage")
    @MainActor
    func finderDocumentOpenInAppWithInactiveStageWindowsStaysInActiveStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.followActivatedWindowStage = false

        let pidFinder: pid_t = 9601
        let pidPreview: pid_t = 9602
        let pidViewer: pid_t = 9603
        let wFinder = WindowID(96011)
        let wOldPDF = WindowID(96021)
        let wNewPNG = WindowID(96022)
        let wDoc2 = WindowID(96023)
        let wViewerOld = WindowID(96031)
        let wDelayedPNG = WindowID(96032)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidViewer, bundleIdentifier: "com.example.ImageViewer", localizedName: "ImageViewer", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: true, isFocused: true)
        ], for: pidFinder)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOldPDF, pid: pidPreview, title: "Report.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 1200, height: 800), isMain: false, isFocused: false, documentURL: "file:///Users/test/Report.pdf")
        ], for: pidPreview)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wViewerOld, pid: pidViewer, title: "old.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 20, y: 60, width: 800, height: 600), isMain: false, isFocused: false)
        ], for: pidViewer)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Research", switchToNewStage: false)
        try await container.stageManager.moveWindow(wOldPDF, toStageID: stage2.id, atZIndex: nil)
        try await container.stageManager.moveWindow(wViewerOld, toStageID: stage2.id, atZIndex: nil)

        try await Task.sleep(for: .milliseconds(350))
        #expect(container.stageManager.isolateInactiveAppFocusSteals == true)

        // Sub-case 6a: Finder is active, then user double-clicks a PNG opening a new Preview document window
        await container.handleApplicationActivated(pid: pidFinder)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidViewer, bundleIdentifier: "com.example.ImageViewer", localizedName: "ImageViewer", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOldPDF, pid: pidPreview, title: "Report.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 1200, height: 800), isMain: false, isFocused: false, documentURL: "file:///Users/test/Report.pdf"),
            AXWindowSnapshot(windowID: wNewPNG, pid: pidPreview, title: "04-node-detail.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 60, width: 708, height: 900), isMain: true, isFocused: true, documentURL: "file:///Users/test/04-node-detail.png")
        ], for: pidPreview)

        await container.windowTracker.refreshNow()
        await waitUntil {
            container.stageManager.stage(for: stage1ID)?.windows.contains(wNewPNG) == true
        }
        await container.handleApplicationActivated(pid: pidPreview)
        await container.stageManager.waitForPendingTrackerEvents()

        #expect(container.stageManager.activeStageID == stage1ID)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wNewPNG) == true)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wNewPNG) == false)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wOldPDF) == true)
        let stashedAfter6a = Set(((try? container.stashJournal.pendingRescueEntries()) ?? []).map(\.windowID))
        #expect(!stashedAfter6a.contains(wNewPNG))

        // Sub-case 6b: Preview opens a new document window directly via documentURL (non-Finder launch)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOldPDF, pid: pidPreview, title: "Report.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 1200, height: 800), isMain: false, isFocused: false, documentURL: "file:///Users/test/Report.pdf"),
            AXWindowSnapshot(windowID: wNewPNG, pid: pidPreview, title: "04-node-detail.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 60, width: 708, height: 900), isMain: false, isFocused: false, documentURL: "file:///Users/test/04-node-detail.png"),
            AXWindowSnapshot(windowID: wDoc2, pid: pidPreview, title: "05-preview.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 80, width: 708, height: 900), isMain: true, isFocused: true, documentURL: "file:///Users/test/05-preview.png")
        ], for: pidPreview)
        await container.windowTracker.refreshNow()
        await waitUntil {
            container.stageManager.stage(for: stage1ID)?.windows.contains(wDoc2) == true
        }
        await container.handleApplicationActivated(pid: pidPreview)
        await container.stageManager.waitForPendingTrackerEvents()

        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wDoc2) == true)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wDoc2) == false)

        // Sub-case 6c: Finder activates an image viewer (with old window in Stage 2) BEFORE the new window (no documentURL) appears in AX
        await container.handleApplicationActivated(pid: pidFinder)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isHidden: false, isActive: false),
            RunningApplicationDescriptor(pid: pidViewer, bundleIdentifier: "com.example.ImageViewer", localizedName: "ImageViewer", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        let delayedActivation = Task { @MainActor in
            await container.handleApplicationActivated(pid: pidViewer)
        }
        try await Task.sleep(for: .milliseconds(50))
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wViewerOld, pid: pidViewer, title: "old.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 20, y: 60, width: 800, height: 600), isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: wDelayedPNG, pid: pidViewer, title: "delayed.png", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 160, y: 80, width: 820, height: 640), isMain: true, isFocused: true, documentURL: nil)
        ], for: pidViewer)
        await delayedActivation.value
        await container.windowTracker.refreshNow()

        #expect(container.stageManager.activeStageID == stage1ID)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wDelayedPNG) == true)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wDelayedPNG) == false)
    }

    // MARK: - #7 TabStack Alpha-Hidden Inactive Tabs Survive Prune & Stage Switches

    @Test("#7: TabStack alpha-hidden inactive tabs (e.g. Gemini) survive pruneDeadStageWindows, AX/close checks, and stage switches without jumping to Stage 1")
    @MainActor
    func tabStackAlphaHiddenInactiveTabSurvivesAXCloseVerifierAndDeadPruneWithoutStageJump() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        // Match macOS Tahoe fallback behavior (no private spaces, windowAlpha supported -> miniaturizeHide stash + TabStack alpha hide)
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
        }

        let pidWeChat: pid_t = 9701
        let pidCC: pid_t = 9702
        let pidGemini: pid_t = 9703
        let wWeChat = WindowID(97011)
        let wCCSwitch = WindowID(97021)
        let wGemini = WindowID(97031)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidCC, bundleIdentifier: "com.ccswitch.desktop", localizedName: "CC Switch", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidGemini, bundleIdentifier: "com.google.GeminiMacOS", localizedName: "Gemini", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 960, height: 700), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wCCSwitch, pid: pidCC, title: "CC Switch", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 690), isMain: true, isFocused: false)
        ], for: pidCC)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wGemini, pid: pidGemini, title: "Gemini", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 690), isMain: true, isFocused: false)
        ], for: pidGemini)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "工作", mode: .tabbedLayout)
        try await container.stageManager.moveWindow(wCCSwitch, toStageID: stage2.id, atZIndex: nil)
        try await container.stageManager.moveWindow(wGemini, toStageID: stage2.id, atZIndex: nil)

        // Put both CC Switch and Gemini into the same TabStack pane on Stage 2 with CC Switch active and Gemini alpha-hidden
        let monitor = try #require(container.activeNonMirroredMonitors().first)
        let sdKey2 = AppContainer.StageDisplayKey(stageID: stage2.id, displayKey: monitor.stableKey)
        let paneID = UUID(uuidString: "3C908D3D-4AF7-4ED4-8ADD-E7336C6EFCF8")!
        container.bentoPaneStatesByStageDisplay[sdKey2] = [
            paneID: BentoPaneRuntimeState(
                id: paneID,
                title: "窗格 4",
                windowIDs: [wCCSwitch, wGemini],
                activeTabIndex: 0,
                mruWindowIDs: [wCCSwitch, wGemini]
            )
        ]

        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [wCCSwitch], inactiveWindows: [wGemini])
        #expect(container.tabStackHiddenWindowIDs.contains(wGemini))

        // 7a: CGWindowList reports alpha=0.0, onscreen=false for inactive sibling tab wGemini, while wGemini is NOT in WindowStashJournal
        let cgList: [[String: Any]] = [
            [
                kCGWindowNumber as String: wWeChat.rawValue,
                kCGWindowOwnerPID as String: pidWeChat,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: false,
                kCGWindowBounds as String: ["X": 40.0, "Y": 60.0, "Width": 960.0, "Height": 700.0]
            ],
            [
                kCGWindowNumber as String: wCCSwitch.rawValue,
                kCGWindowOwnerPID as String: pidCC,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: ["X": 0.0, "Y": 60.0, "Width": 900.0, "Height": 690.0]
            ],
            [
                kCGWindowNumber as String: wGemini.rawValue,
                kCGWindowOwnerPID as String: pidGemini,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 0.0,
                kCGWindowIsOnscreen as String: false,
                kCGWindowBounds as String: ["X": 0.0, "Y": 60.0, "Width": 900.0, "Height": 690.0]
            ]
        ]

        let protected = container.protectedAlphaHiddenWindowIDs()
        #expect(protected.contains(wGemini))
        #expect(LiveAXClient.shouldSkipCGWindow(windowID: wGemini, layer: 0, alpha: 0.0, stashedWindowIDs: protected) == false)
        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: wGemini, pid: pidGemini, in: cgList, stashedWindowIDs: protected) == true)

        let pruned = container.pruneDeadStageWindows(
            from: cgList,
            liveAXWindowIDsByPID: [pidWeChat: [], pidCC: [wCCSwitch], pidGemini: []]
        )
        #expect(pruned.removedFromStages == 0)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wGemini) == true)

        // 7b: Switch Stage 2 -> Stage 1, verify Gemini remains protected & exclusively in Stage 2 (never jumping to Stage 1)
        _ = try await container.stageManager.switchToStage(stage1ID, scope: .global, reason: .userAction)
        container.syncTabStackInactiveVisibility(activeWindows: [wWeChat], inactiveWindows: [])
        #expect(container.protectedAlphaHiddenWindowIDs().contains(wGemini))
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wGemini) == true)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wGemini) == false)

        // 7c: Switch Stage 2 to .native and switch Stage 1 -> Stage 2 under .miniaturizeHide + windowAlpha: Gemini's alpha must restore to 1.0 (not stuck at 0.0)
        try container.stageManager.setStageMode(id: stage2.id, mode: .native)
        _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
        #expect((harness.skyLightBridge.snapshot().windowAlphas[wGemini] ?? 0) >= 0.99)
        #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wGemini) == true)
        #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wGemini) == false)
    }
}
