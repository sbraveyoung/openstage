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

@Suite("Round 8 UX Fixes Regressions", .serialized)
@MainActor
struct Round8UXFixesTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageRound8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("#1: Bulk browser capture guards closed apps before tell, surfaces failures, and TCC skips closed browsers")
    func bulkBrowserCaptureAndRunningOnlyChecks() async throws {
        let scripting = BrowserTabScripting(executor: FakeAppleScriptExecutor())

        for browser in SupportedBrowser.allCases {
            let saveScript = scripting.buildSaveScript(
                bundleIdentifier: browser.primaryBundleID,
                dialect: browser.dialect
            )
            let preflightNeedle = "if application id \"\(browser.primaryBundleID)\" is not running"
            let tellNeedle = "tell application id \"\(browser.primaryBundleID)\""
            let tabCharNeedle = "set tabChar to character id 9"
            let tabCharRange = try #require(saveScript.range(of: tabCharNeedle))
            let preflightRange = try #require(saveScript.range(of: preflightNeedle))
            let tellRange = try #require(saveScript.range(of: tellNeedle))
            #expect(tabCharRange.lowerBound < tellRange.lowerBound)
            #expect(preflightRange.lowerBound < tellRange.lowerBound)
            #expect(!saveScript.contains("& tab &"))
            #expect(saveScript.contains("\"OS_WIN\" & tabChar &"))
            #expect(!saveScript.contains("{tab, return, linefeed}"))

            if browser.dialect != .gecko {
                #expect(saveScript.contains("URL of every tab of w"))
                #expect(saveScript.contains("\"OS_TAB\" & tabChar &"))

                if let activateScript = BrowserTabScripting.buildActivateTabScript(
                    bundleIdentifier: browser.primaryBundleID,
                    dialect: browser.dialect,
                    windowIndex: 1,
                    tabIndex: 1,
                    tabURL: "https://example.com"
                ) {
                    let actPreflight = try #require(activateScript.range(of: preflightNeedle))
                    let actTell = try #require(activateScript.range(of: tellNeedle))
                    #expect(actPreflight.lowerBound < actTell.lowerBound)
                }
            }
        }

        // Parse realistic multi-window tab-delimited output including CJK titles & query URLs.
        let sampleOutput = [
            "BS_WIN\t1\t工作区 — 调研",
            "BS_TAB\t1\t1\thttps://example.com/search?q=openstage&lang=zh\tOpenStage 文档",
            "BS_TAB\t1\t0\thttps://github.com/example/openstage\t仓库主页",
            "BS_WIN\t2\t",
            "BS_TAB\t2\t1\thttps://stock.cheesefortune.com/security/index/399006.SZ?blank=true&type=2\t创业板指 | 芝士财富"
        ].joined(separator: "\n")
        let parsed = BrowserTabScripting.parseSaveOutput(sampleOutput, bundleIdentifier: "com.google.Chrome")
        #expect(parsed.count == 2)
        #expect(parsed[0].windowTitle == "工作区 — 调研")
        #expect(parsed[0].tabs.count == 2)
        #expect(parsed[0].tabs[0].isActive)
        #expect(parsed[0].tabs[0].title == "OpenStage 文档")
        #expect(parsed[1].windowTitle == nil)
        #expect(parsed[1].tabs.count == 1)
        #expect(parsed[1].tabs[0].urlString.contains("399006.SZ?blank=true&type=2"))

        // Timed-out/failed capture reports failedReasons instead of pretending zero tabs were open.
        let fakeExecutor = FakeAppleScriptExecutor()
        fakeExecutor.enqueueResult(
            AppleScriptExecutionResult(stdout: "", stderr: "osascript timed out", terminationStatus: -9)
        )
        let failingScripting = BrowserTabScripting(executor: fakeExecutor, defaultTimeout: .seconds(1))
        let detailed = await failingScripting.captureRunningBrowserTabsDetailed(
            bundleIdentifiers: ["com.google.Chrome"],
            timeout: .seconds(1)
        )
        #expect(detailed.tabsByBrowser.isEmpty)
        #expect(detailed.deniedBundleIDs.isEmpty)
        #expect(detailed.failedReasons.count == 1)
        #expect(detailed.failedReasons.first?.bundleID == "com.google.Chrome")

        // Explicit empty target array never triggers any osascript call or launches closed browsers.
        let idleExecutor = FakeAppleScriptExecutor()
        let idleScripting = BrowserTabScripting(executor: idleExecutor)
        let emptyDetailed = await idleScripting.captureRunningBrowserTabsDetailed(bundleIdentifiers: [])
        #expect(emptyDetailed.tabsByBrowser.isEmpty)
        #expect(emptyDetailed.failedReasons.isEmpty)
        #expect(idleExecutor.recordedCalls.isEmpty)

        // Running-browser filter never returns bogus rawValue strings or closed Gecko dialects.
        let runningIDs = BrowserTabScripting.runningSupportedBrowserBundleIDs(includeGecko: false)
        for bid in runningIDs {
            let matched = try #require(SupportedBrowser.match(bundleIdentifier: bid))
            #expect(matched.dialect != .gecko)
        }
    }

    @Test("#2: CompactHoverTooltip expands cleanly from short to long Chinese label without clipping")
    func compactTooltipExpandsWithoutClipping() throws {
        let tooltip = CompactHoverTooltipController(orderPanelsOnScreen: false)
        defer { tooltip.dismiss() }

        let anchor = CGRect(x: 400, y: 800, width: 18, height: 18)
        let shortText = "关闭"
        let longText = "关闭当前标签框及其中所有应用窗口，并在需要时收起空标签框"

        tooltip.presentNow(text: shortText, anchorScreenRect: anchor, placement: .bottom)
        let panel1 = try #require(tooltip.activePanel)
        let panel1Frame = panel1.frame
        let shortMeasured = CompactHoverTooltipController.measuredBubbleSize(for: shortText)
        #expect(panel1Frame.width >= shortMeasured.width - 0.5)
        #expect(panel1Frame.height >= shortMeasured.height - 0.5)

        tooltip.presentNow(text: longText, anchorScreenRect: anchor, placement: .bottom)
        let panel2 = try #require(tooltip.activePanel)
        let panel2Frame = panel2.frame
        let longMeasured = CompactHoverTooltipController.measuredBubbleSize(for: longText)
        #expect(panel2Frame.width >= longMeasured.width - 0.5)
        #expect(panel2Frame.height >= longMeasured.height - 0.5)
        #expect(panel2Frame.width > panel1Frame.width + 40)
        #expect(panel2Frame.height > panel1Frame.height + 6)
    }

    @Test("#3: StagesBar panelFrame expands horizontal height for collage/thumbnails and omits fullScreenAuxiliary")
    func stagesBarCollageHeightAndBehavior() async throws {
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1080)
        let cfg = StagesBarConfiguration(edge: .bottom, panelWidth: 228, panelHeightRatio: 0.78, margin: 12)

        let listRect = StagesBarController.panelFrame(for: visible, configuration: cfg, cardCount: 3, previewStyle: .list)
        let collageRect = StagesBarController.panelFrame(for: visible, configuration: cfg, cardCount: 3, previewStyle: .collage)
        let thumbRect = StagesBarController.panelFrame(for: visible, configuration: cfg, cardCount: 3, previewStyle: .thumbnails)

        #expect(listRect.height < 190)
        #expect(collageRect.height >= 206)
        #expect(thumbRect.height >= 206)

        // Small screen still clamps cleanly within available safe height.
        let tinyVisible = CGRect(x: 0, y: 0, width: 640, height: 210)
        let clampedCollage = StagesBarController.panelFrame(for: tinyVisible, configuration: cfg, cardCount: 2, previewStyle: .collage)
        #expect(clampedCollage.height <= tinyVisible.height - cfg.margin * 2 + 0.5)

        // StagesBarPanel omits .fullScreenAuxiliary and resizes when switching preview style.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = M2StageTestFixtures.makeMonitor()
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor], initialWindows: [], focusedWindowID: nil)
        try await harness.manager.bootstrap()

        let stagesBar = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            configuration: cfg,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { stagesBar.teardown() }

        stagesBar.setPreviewStyle(.list)
        stagesBar.show(onDisplayID: monitor.displayID, pinned: true)
        let panel = try #require(stagesBar.activePanel)
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary) == false)
        let initialHeight = panel.frame.height

        stagesBar.setPreviewStyle(.collage)
        #expect(panel.frame.height > initialHeight)
        #expect(panel.frame.height >= 206)
    }

    @Test("#4: Whole Tab group zoom expands edge-to-edge over safeAreaFrame with gap=0 and preserves zoom across tab switches")
    func wholeTabGroupZoomEdgeToEdgeAndTabSwitchPreservation() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wPane1A = WindowID(7101)
        let wPane1B = WindowID(7102)
        let wPane2 = WindowID(7103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 711, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 712, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPane1A, pid: 710, title: "Tab 1A", frame: CGRect(x: 20, y: 40, width: 600, height: 500), isMain: true, isFocused: true)
        ], for: 710)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPane1B, pid: 711, title: "Tab 1B", frame: CGRect(x: 40, y: 60, width: 600, height: 500))
        ], for: 711)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPane2, pid: 712, title: "Pane 2", frame: CGRect(x: 900, y: 40, width: 600, height: 500))
        ], for: 712)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.bentoPanePadding = 12
        harness.container.preferencesStore.snapGap = 16
        await harness.container.applyActiveStageMode(.tabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)

        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let stageID = try #require(harness.container.stageManager.activeStageID)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: monitor.stableKey)

        // Put wPane1A & wPane1B together in pane 1, wPane2 in pane 2.
        let pane1ID = try #require(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(wPane1A) })?.id
        )
        let pane2ID = try #require(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(wPane2) })?.id
        )
        if !harness.container.bentoPaneStatesByStageDisplay[sdKey]![pane1ID]!.windowIDs.contains(wPane1B) {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]![pane2ID]!.windowIDs.removeAll { $0 == wPane1B }
            harness.container.bentoPaneStatesByStageDisplay[sdKey]![pane1ID]!.windowIDs.append(wPane1B)
        }

        // Zoom entire Tab group pane 1 -> fills monitor.safeAreaFrame edge-to-edge despite snapGap=16 & bentoPanePadding=12.
        await harness.container.handlePresetToggleZoomPane(paneID: pane1ID)
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] == pane1ID)

        let zoomedTab1Frame = try harness.axClient.readWindowSnapshot(pid: 710, windowID: wPane1A)?.frame
        #expect(zoomedTab1Frame?.minX == monitor.safeAreaFrame.minX)
        #expect(zoomedTab1Frame?.width == monitor.safeAreaFrame.width)
        #expect(zoomedTab1Frame?.maxY == monitor.safeAreaFrame.maxY)

        // Switching to Tab 1B inside zoomed Tab box keeps zoom active and snaps Tab 1B edge-to-edge too!
        await harness.container.handlePresetSelectTab(paneID: pane1ID, index: 1)
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] == pane1ID)
        let zoomedTab2Frame = try harness.axClient.readWindowSnapshot(pid: 711, windowID: wPane1B)?.frame
        #expect(zoomedTab2Frame?.minX == monitor.safeAreaFrame.minX)
        #expect(zoomedTab2Frame?.width == monitor.safeAreaFrame.width)
        #expect(zoomedTab2Frame?.maxY == monitor.safeAreaFrame.maxY)
    }

    @Test("#5: Fullscreen quarantine exit release, drift-repair/activation guards, overlay behavior, and MenuBarManager pause")
    func fullscreenGuardsOverlaysAndMenuBarFreeze() async throws {
        let appHarness = M8AppTestHarness()
        defer { appHarness.cleanup() }

        let targetWID = WindowID(9501)
        let initialFrame = CGRect(x: 80, y: 80, width: 820, height: 560)
        appHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 950, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        appHarness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: targetWID,
                pid: 950,
                title: "Document",
                frame: initialFrame,
                isMain: true,
                isFocused: true,
                isFullscreen: false
            )
        ], for: 950)

        await appHarness.container.start()
        await appHarness.container.windowTracker.refreshAll()
        appHarness.container.preferencesStore.springAnimationEnabled = false

        // Enter native fullscreen -> quarantined + grace period prevents drift repair & frame writes.
        let entered = await appHarness.container.toggleWindowNativeFullscreen(targetWID)
        #expect(entered == true)
        #expect(appHarness.container.nativeFullscreenQuarantine.isQuarantined(targetWID) == true)
        #expect(appHarness.container.isAnyDisplayOrFocusedWindowInNativeFullscreen() == true)

        appHarness.container.driftRepairScheduler.recordExpectedFrames([targetWID: CGRect(x: 0, y: 0, width: 400, height: 300)])
        await appHarness.container.performBoundedDriftRepairIfNeeded()
        await appHarness.container.applyTargetFrames([targetWID: CGRect(x: 10, y: 10, width: 300, height: 200)])
        let inspectedFrame = try appHarness.axClient.readWindowSnapshot(pid: 950, windowID: targetWID)?.frame
        #expect(inspectedFrame == initialFrame)

        // Exit native fullscreen -> quarantine & transition grace are cleanly released.
        let exited = await appHarness.container.toggleWindowNativeFullscreen(targetWID)
        #expect(exited == true)
        #expect(appHarness.container.nativeFullscreenQuarantine.isQuarantined(targetWID) == false)
        #expect(appHarness.container.nativeFullscreenTransitionGraceUntil[targetWID] == nil)

        // All 5 desktop-only feedback/drop overlays omit .fullScreenAuxiliary.
        let monitor = M2StageTestFixtures.makeMonitor()
        let snap = SnapOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { snap.teardown() }
        snap.showPreview(zone: .leftHalf, on: monitor, primaryDisplayHeight: 1080)
        #expect(snap.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let ghost = BSPResizeGhostOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { ghost.teardown() }
        ghost.showGhostRects([CGRect(x: 0, y: 30, width: 500, height: 600)], primaryDisplayHeight: 1080)
        #expect(ghost.activePanels.first?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let insertion = BSPInsertionOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { insertion.teardown() }
        insertion.showInsertion(targetLeafCGFrame: CGRect(x: 0, y: 30, width: 600, height: 600), axis: .horizontal, slot: .first, primaryDisplayHeight: 1080)
        #expect(insertion.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let dropOverlay = TabStackDropOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { dropOverlay.teardown() }
        let dropPaneID = UUID()
        let dropPane = BentoSolvedPane(
            id: dropPaneID,
            frame: CGRect(x: 0, y: 30, width: 600, height: 600),
            tabBarFrame: CGRect(x: 0, y: 30, width: 600, height: 28),
            contentFrame: CGRect(x: 0, y: 58, width: 600, height: 572),
            runtime: BentoPaneRuntimeState(id: dropPaneID, title: "Pane", windowIDs: [], activeTabIndex: 0),
            activeWindowID: nil,
            inactiveWindowIDs: []
        )
        dropOverlay.showDropPreview(
            for: TabStackDropResolution(
                target: .joinAsTab(paneID: dropPaneID),
                highlight: .joinAsTab,
                sourcePaneWillClose: false,
                previewCGFrame: dropPane.frame,
                showSwapZone: true,
                splitZonePercent: 25
            ),
            pane: dropPane,
            primaryDisplayHeight: 1080,
            language: .english
        )
        #expect(dropOverlay.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stageHarness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor], initialWindows: [], focusedWindowID: nil)
        try await stageHarness.manager.bootstrap()

        let identify = DisplayIdentifyOverlayController(
            topologyProvider: stageHarness.topologyProvider,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { identify.teardown() }
        identify.show(duration: .seconds(5))
        #expect(identify.activePanels.values.first?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        // MenuBarManager defers background refresh() while native fullscreen is active, then flushes on exit.
        let statusItem = FakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: stageHarness.manager,
            windowTracker: stageHarness.windowTracker,
            windowAccessibility: stageHarness.windowAccessibility,
            desktopExposure: stageHarness.desktopExposure,
            symbolLoader: CustomSymbolLoader(searchDirectories: []),
            statusItem: statusItem
        )
        defer { menuBar.teardown() }

        let fullscreenFlag = OSAllocatedUnfairLock(initialState: false)
        menuBar.isNativeFullscreenActiveProvider = { fullscreenFlag.withLock { $0 } }
        menuBar.refresh()
        let beforeTitle = statusItem.buttonTitle

        fullscreenFlag.withLock { $0 = true }
        _ = try await stageHarness.manager.createStage(name: "FullScreenDeferredStage", switchToNewStage: true)
        menuBar.refresh()
        #expect(statusItem.buttonTitle == beforeTitle)

        fullscreenFlag.withLock { $0 = false }
        menuBar.refreshIfNeededAfterFullscreen()
        #expect(statusItem.buttonTitle.contains("FullScreenDeferredStage"))
    }
}
