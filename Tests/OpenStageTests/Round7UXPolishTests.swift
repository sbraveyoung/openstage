@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import Testing

private final class LocalMockAppVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus { .visible }
    func hideApplication(pid: pid_t) -> Bool { true }
    func unhideApplication(pid: pid_t) -> Bool { true }
}

@Suite("Round 7 UX Polish Regressions", .serialized)
@MainActor
struct Round7UXPolishTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageRound7-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("#1: Zero-Dock miniaturize uses fallbackOriginalFrame and restoreAllTabStackHiddenWindows never restores inactive stage alpha")
    func zeroDockFallbackOriginalFrameAndInactiveStageAlphaGuard() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 8810
        let wOutgoing = WindowID(88101)
        let wIncoming = WindowID(88102)
        let persistedOriginal = CGRect(x: 110, y: 120, width: 780, height: 540)
        // Simulate an already-parked frame in live AX while the journal holds the real original frame.
        let alreadyParkedFrame = CGRect(x: 1918, y: 1078, width: 780, height: 540)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wOutgoing, pid: pid, title: "Out", frame: alreadyParkedFrame, isMinimized: false),
            AXWindowSnapshot(windowID: wIncoming, pid: pid, title: "In", frame: CGRect(x: 80, y: 80, width: 640, height: 480), isMinimized: false)
        ], for: pid)

        let fakeParker = FakeWindowFrameParker()
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: LocalMockAppVisibilityDriver(),
            frameParker: fakeParker
        )
        controller.prepareTransition(
            incomingWindowIDs: [wIncoming],
            windowPIDs: [wOutgoing: pid, wIncoming: pid]
        )

        #expect(controller.miniaturize(windowID: wOutgoing, fallbackOriginalFrame: PersistedRect(persistedOriginal)) == true)
        #expect(fakeParker.snapshot().parkedWindows.contains(wOutgoing))
        #expect(try axClient.readWindowSnapshot(pid: pid, windowID: wOutgoing)?.isMinimized == false)

        #expect(controller.unminiaturize(windowID: wOutgoing) == true)
        #expect(fakeParker.snapshot().restoredFrames[wOutgoing] == PersistedRect(persistedOriginal))

        // Inactive Stage 3 window hidden via alpha must NOT be un-hidden back to alpha 1.0 when restoreAllTabStackHiddenWindows runs.
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let wStage1 = WindowID(88201)
        let wStage3 = WindowID(88203)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8820, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8821, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage1, pid: 8820, title: "Stage 1", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isFocused: true)
        ], for: 8820)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage3, pid: 8821, title: "Stage 3", frame: CGRect(x: 120, y: 90, width: 700, height: 500))
        ], for: 8821)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage3 = try await harness.container.stageManager.createStage(name: "Stage 3", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(wStage1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(wStage3, toStageID: stage3.id)

        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: wStage3)
        harness.container.tabStackHiddenWindowIDs.insert(wStage3)
        harness.container.restoreAllTabStackHiddenWindows()

        #expect(harness.skyLightBridge.snapshot().windowAlphas[wStage3] == 0.0)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(wStage3))
    }

    @Test("#2 & #3: Vertical icons-only rail header fits cleanly without cramping and tab selection triggers on single click")
    func verticalIconsOnlyHeaderAndSingleClick() {
        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.dismiss() }

        controller.tabBarPlacement = .left
        controller.tabBarDisplayMode = .iconsOnly

        let paneID = UUID()
        let tabs = [WindowID(101), WindowID(102), WindowID(103)]
        var selectedCalls: [(UUID, Int)] = []
        controller.onSelectTab = { pid, idx in
            selectedCalls.append((pid, idx))
        }

        let pane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 0, y: 25, width: 800, height: 600),
            tabBarFrame: CGRect(x: 0, y: 25, width: 40, height: 600),
            contentFrame: CGRect(x: 40, y: 25, width: 760, height: 600),
            runtime: BentoPaneRuntimeState(
                id: paneID,
                title: "Rail",
                windowIDs: tabs,
                activeTabIndex: 0
            ),
            activeWindowID: tabs[0],
            inactiveWindowIDs: Array(tabs.dropFirst())
        )
        let layout = BentoSolvedLayout(
            presetID: TabbedLayoutPresetStore.singleFullTabbedPresetID,
            isLockedStructure: false,
            panes: [pane],
            splitHandles: [],
            windowMutations: []
        )
        controller.show(
            layout: layout,
            windowTitles: [tabs[0]: "Safari", tabs[1]: "Xcode", tabs[2]: "Notes"],
            primaryDisplayHeight: 900,
            placementByPaneID: [paneID: .left],
            singlePaneIDs: [paneID]
        )

        if let model = controller.activeModels[paneID] {
            let frames = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
            #expect(frames.count == 3)
            #expect(frames.allSatisfy { $0.frame.width == 28 })
            #expect(frames[0].frame.minY >= model.cgTabBarFrame.minY + 52)
        } else {
            Issue.record("Expected active vertical rail model")
        }

        controller.triggerSelectTab(paneID: paneID, index: 1)
        #expect(selectedCalls.count == 1)
        #expect(selectedCalls.first?.0 == paneID)
        #expect(selectedCalls.first?.1 == 1)
    }

    @Test("#4: Horizontal tab strip keeps few tabs natural, compresses titles, then shrinks to icon pills for many tabs")
    func horizontalTabCompressionLevels() {
        let paneID = UUID()
        func makeModel(tabCount: Int, barWidth: CGFloat = 600) -> PresetPaneTabOverlayModel {
            let tabs = (0..<tabCount).map { idx in
                PresetPaneTabItemModel(
                    windowID: WindowID(UInt32(2000 + idx)),
                    title: "Application Workspace Window \(idx)",
                    bundleIdentifier: "com.apple.Safari",
                    isActive: idx == 0
                )
            }
            return PresetPaneTabOverlayModel(
                paneID: paneID,
                paneTitle: nil,
                cgTabBarFrame: CGRect(x: 0, y: 25, width: barWidth, height: 30),
                appKitTabBarFrame: CGRect(x: 0, y: 845, width: barWidth, height: 30),
                tabs: tabs,
                launcherState: EmptyPaneLauncherState(),
                isLockedStructure: false,
                placement: .top,
                visualStyle: BentoTabBarVisualStyle(tabBarPadding: 0)
            )
        }

        let twoTabs = makeModel(tabCount: 2, barWidth: 900)
        let twoMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: twoTabs, availableWidth: 790)
        #expect(twoMetrics.isCompressed == false)
        #expect(twoMetrics.showsTitles == true)
        #expect(twoMetrics.showsDetachButton == [true, true])

        let eightTabs = makeModel(tabCount: 8, barWidth: 600)
        let eightUsableWidth: CGFloat = 492
        let eightMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: eightTabs, availableWidth: eightUsableWidth)
        #expect(eightMetrics.isCompressed == true)
        #expect(eightMetrics.showsTitles == true)
        let eightTotal = eightMetrics.chipWidths.reduce(0, +) + eightMetrics.spacing * 7
        #expect(eightTotal <= eightUsableWidth + 0.5)
        let eightFrames = PresetPaneTabOverlayController.tabChipCGFrames(for: eightTabs)
        #expect(eightFrames.count == 8)

        let twentyFourTabs = makeModel(tabCount: 24, barWidth: 600)
        let twentyFourUsable: CGFloat = 492
        let twentyFourMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: twentyFourTabs, availableWidth: twentyFourUsable)
        #expect(twentyFourMetrics.isCompressed == true)
        #expect(twentyFourMetrics.showsTitles == false)
        #expect(twentyFourMetrics.iconSize < 18.0)
        #expect(twentyFourMetrics.showsDetachButton.allSatisfy { !$0 })
        let twentyFourTotal = twentyFourMetrics.chipWidths.reduce(0, +) + twentyFourMetrics.spacing * 23
        #expect(twentyFourTotal <= twentyFourUsable + 0.5)
        let twentyFourFrames = PresetPaneTabOverlayController.tabChipCGFrames(for: twentyFourTabs)
        #expect(twentyFourFrames.count == 24)
        #expect(twentyFourFrames.allSatisfy { $0.frame.maxX <= twentyFourTabs.cgTabBarFrame.maxX })
    }

    @Test("#5: BrowserTabScripting builds activate scripts and Switcher loads/activates browser tabs")
    func browserTabScriptingAndSwitcherPreview() async throws {
        let safariScript = BrowserTabScripting.buildActivateTabScript(
            bundleIdentifier: "com.apple.Safari",
            dialect: .safari,
            windowIndex: 1,
            tabIndex: 2,
            tabURL: "https://example.com/docs"
        )
        #expect(safariScript?.contains("set current tab") == true)

        let chromeScript = BrowserTabScripting.buildActivateTabScript(
            bundleIdentifier: "com.google.Chrome",
            dialect: .chromium,
            windowIndex: 1,
            tabIndex: 3,
            tabURL: "https://github.com"
        )
        #expect(chromeScript?.contains("set active tab index") == true)

        let geckoScript = BrowserTabScripting.buildActivateTabScript(
            bundleIdentifier: "org.mozilla.firefox",
            dialect: .gecko,
            windowIndex: 1,
            tabIndex: 1,
            tabURL: "https://mozilla.org"
        )
        #expect(geckoScript == nil)

        let executor = FakeAppleScriptExecutor()
        executor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tMain\nOS_TAB\t1\t0\thttps://example.com\tExample\nOS_TAB\t1\t1\thttps://apple.com\tApple\n",
                stderr: "",
                terminationStatus: 0
            )
        )
        executor.enqueueResult(
            AppleScriptExecutionResult(stdout: "1\n", stderr: "", terminationStatus: 0)
        )
        let scripting = BrowserTabScripting(executor: executor)
        let captured = await scripting.captureRunningBrowserTabs(bundleIdentifiers: ["com.apple.Safari"])
        #expect(captured.deniedBundleIDs.isEmpty)
        #expect(captured.tabsByBrowser.count == 1)
        #expect(captured.tabsByBrowser[0].tabs.count == 2)
        #expect(captured.tabsByBrowser[0].tabs[1].isActive == true)

        let activated = await scripting.activateTab(
            bundleIdentifier: "com.apple.Safari",
            windowIndex: 1,
            tabIndex: 1,
            tabURL: "https://example.com"
        )
        #expect(activated == true)

        // Switcher controller lazy browser-tab preview & click-to-switch
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let safariWin = M2StageTestFixtures.makeTrackedWindow(
            id: 501,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [safariWin],
            focusedWindowID: safariWin.windowID
        )
        try await harness.manager.bootstrap()

        let expectedTab = SwitcherBrowserTabItem(
            id: "tab-1",
            browserName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowIndex: 1,
            tabIndex: 1,
            title: "OpenAI",
            urlString: "https://example.com",
            isActive: false
        )
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        var activatedTabs: [SwitcherBrowserTabItem] = []
        controller.browserTabsLoader = { _ in .loaded([expectedTab]) }
        controller.onActivateBrowserTab = { tab in
            activatedTabs.append(tab)
            return true
        }
        controller.setLayoutMode(.listPreview)
        #expect(controller.show(scope: .allWindows, interactive: true))
        for _ in 0..<60 {
            if controller.viewModel.selectedBrowserTabsState == .loaded([expectedTab]) {
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(controller.viewModel.selectedBrowserTabsState == .loaded([expectedTab]))
        let switched = await controller.activateBrowserTab(expectedTab)
        #expect(switched == true)
        #expect(activatedTabs == [expectedTab])
        #expect(controller.isShowing == false)
    }

    @Test("#6A & #6B: CompactHoverTooltip wraps tightly click-through and Tab bar traffic lights act on all pane windows")
    func compactTooltipAndPaneLevelTrafficLights() async throws {
        let tooltip = CompactHoverTooltipController(orderPanelsOnScreen: false)
        tooltip.presentNow(
            text: "关闭标签框",
            anchorScreenRect: CGRect(x: 400, y: 800, width: 14, height: 14),
            placement: .bottom
        )
        defer { tooltip.dismiss() }

        #expect(tooltip.isShowing == true)
        let panel = try #require(tooltip.activePanel)
        #expect(panel.ignoresMouseEvents == true)
        #expect(panel.level == .statusBar)
        #expect(panel.frame.width < 180)
        #expect(panel.frame.height <= 56)
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let overlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }

        let paneID = UUID()
        let ids = [WindowID(601), WindowID(602), WindowID(603)]
        var closedAll: (UUID, [WindowID])?
        var minimizedAll: (UUID, [WindowID])?
        overlay.onClosePaneAllWindows = { pid, wids in closedAll = (pid, wids) }
        overlay.onMinimizePaneAllWindows = { pid, wids in minimizedAll = (pid, wids) }

        overlay.triggerClosePaneAllWindows(paneID: paneID, windowIDs: ids)
        overlay.triggerMinimizePaneAllWindows(paneID: paneID, windowIDs: ids)

        #expect(closedAll?.0 == paneID)
        #expect(closedAll?.1 == ids)
        #expect(minimizedAll?.0 == paneID)
        #expect(minimizedAll?.1 == ids)
    }

    @Test("#7: StagesBarPreviewStyle cycles 3 modes and partitions collage 2x2 <= 4 vs > 4 (+X overflow)")
    func stagesBarCollageModeAndPartition() {
        let suite = "Round7Collage-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(StagesBarPreviewStyle.list.toggled == .thumbnails)
        #expect(StagesBarPreviewStyle.thumbnails.toggled == .collage)
        #expect(StagesBarPreviewStyle.collage.toggled == .list)
        StagesBarPreviewStyle.collage.save(to: defaults)
        #expect(StagesBarPreviewStyle.load(from: defaults) == .collage)

        func makeGroups(_ count: Int) -> [StageCardAppGroup] {
            var groups: [StageCardAppGroup] = []
            groups.reserveCapacity(count)
            for idx in 0..<count {
                let wid = WindowID(UInt32(900 + idx))
                let bundleID = "com.example.app\(idx)"
                groups.append(
                    StageCardAppGroup(
                        id: bundleID,
                        appName: "App \(idx)",
                        bundleIdentifier: bundleID,
                        windowIDs: [wid],
                        frontmostWindowID: wid,
                        title: "Win \(idx)",
                        isFocused: idx == 0,
                        isMinimized: false,
                        sharedStageCount: 1
                    )
                )
            }
            return groups
        }

        let four = StagesBarPreviewStyle.collagePartition(groups: makeGroups(4))
        #expect(four.visible.count == 4)
        #expect(four.overflow.isEmpty)

        let seven = StagesBarPreviewStyle.collagePartition(groups: makeGroups(7))
        #expect(seven.visible.count == 3)
        #expect(seven.overflow.count == 4) // Renders +4 in 4th tile
    }

    @Test("#8: SnapWheel orthogonal preset enriches live Maximize submenu with Fill/AlmostMax/Center/Fullscreen and avoids cross-slot duplication")
    func snapWheelNativeFullscreenAction() throws {
        let target = SnapWheelActionTarget.toggleNativeFullscreen
        #expect(target.actionIdentifier == "toggle-native-fullscreen")
        #expect(SnapWheelActionTarget(actionIdentifier: "toggle-native-fullscreen") == target)

        let data = try JSONEncoder().encode(target)
        let decoded = try JSONDecoder().decode(SnapWheelActionTarget.self, from: data)
        #expect(decoded == target)
        #expect(L10n.localizedTitle(for: target, language: .simplifiedChinese) == "单应用原生全屏")

        // Static preset invariant preserved
        #expect(SnapWheelConfiguration.twoRingPreset.outerSectors[1].subItems.count == 5)
        #expect(SnapWheelConfiguration.twoRingPreset.outerSectors[2].subItems.count == 7)
        #expect(SnapWheelConfiguration.twoRingPreset.outerSectors[5].subItems.count == 5)

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let liveConfig = harness.container.injectedLiveStagesConfiguration(from: .twoRingPreset)
        let topSector = try #require(liveConfig.outerSectors.first)
        #expect(topSector.subItems.count == 4)
        #expect(topSector.subItems[0].action == .snapZone(.maximize))
        #expect(topSector.subItems[1].action == .snapZone(.almostMaximize))
        #expect(topSector.subItems[2].action == .snapZone(.center))
        #expect(topSector.subItems[3].action == .toggleNativeFullscreen)

        let proportionsSector = liveConfig.outerSectors.first { $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000102")! }
        #expect(proportionsSector?.subItems.contains(where: { $0.action == .toggleNativeFullscreen }) == false)
    }

    @Test("#9: Desktop feedback overlays omit fullScreenAuxiliary, StagesBar hides in fullscreen, and toggleWindowNativeFullscreen quarantines")
    func nativeFullscreenQuarantineAndOverlayGuards() async throws {
        let toast = TileToastController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { toast.teardown() }
        toast.show(title: "Tiled", onScreen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(toast.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let highlight = WindowHighlightOverlayController(orderPanelsOnScreen: false)
        defer { highlight.teardown() }
        highlight.flash(cgFrame: CGRect(x: 100, y: 100, width: 500, height: 400), primaryDisplayHeight: 900)
        #expect(highlight.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        let menuTooltip = MenuBarHoverTooltipPresenter(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { menuTooltip.teardown() }
        menuTooltip.show(
            snapshot: MenuBarHoverTooltipSnapshot(
                stageName: "Stage 1",
                stageIndex: 0,
                totalStages: 2,
                modeTitle: "Native",
                windowCount: 1
            ),
            anchorAppKitFrame: CGRect(x: 900, y: 876, width: 32, height: 24)
        )
        #expect(menuTooltip.activePanel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        // StagesBar refuses unpinned show / hot edge while native fullscreen is active
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let harnessStage = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [], focusedWindowID: nil)
        try await harnessStage.manager.bootstrap()
        let stagesBar = StagesBarController(
            stageManager: harnessStage.manager,
            windowTracker: harnessStage.windowTracker,
            topologyProvider: harnessStage.topologyProvider,
            desktopExposure: harnessStage.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { stagesBar.teardown() }
        stagesBar.isNativeFullscreenActiveProvider = { true }
        stagesBar.show(onDisplayID: nil, pinned: false)
        #expect(stagesBar.isVisible == false)

        // AppContainer.toggleWindowNativeFullscreen toggles AXFullScreen & quarantines window
        let appHarness = M8AppTestHarness()
        defer { appHarness.cleanup() }
        let winID = WindowID(9101)
        appHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        appHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: winID, pid: 910, title: "Fullscreen Target", frame: CGRect(x: 100, y: 100, width: 800, height: 600), isMain: true, isFocused: true, isFullscreen: false)
        ], for: 910)
        await appHarness.container.start()
        await appHarness.container.windowTracker.refreshAll()

        let toggled = await appHarness.container.toggleWindowNativeFullscreen(winID)
        #expect(toggled == true)
        #expect(appHarness.container.nativeFullscreenQuarantine.isQuarantined(winID) == true)
    }

    @Test("#10 & #11: Occupied Tab bars sit at normal level with zero default padding and flush outer-only corners")
    func tabBarNormalLayerZeroGapAndFlushCorners() {
        #expect(TilingConfigRecord().bentoTabBarPadding == 0)
        #expect(BentoTabBarVisualStyle.default.tabBarPadding == 0)

        #expect(PresetPaneTabOverlayController.panelCornerMask(for: .top) == [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        #expect(PresetPaneTabOverlayController.panelCornerMask(for: .bottom) == [.layerMinXMinYCorner, .layerMaxXMinYCorner])
        #expect(PresetPaneTabOverlayController.panelCornerMask(for: .left) == [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        #expect(PresetPaneTabOverlayController.panelCornerMask(for: .right) == [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])

        let glass = SystemGlassView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 30),
            cornerRadius: 8,
            forceVisualEffectFallback: true
        )
        glass.maskedCorners = PresetPaneTabOverlayController.panelCornerMask(for: .top)
        #expect(glass.layer?.masksToBounds == true)
        #expect(glass.layer?.cornerRadius == 8)
        #expect(glass.layer?.cornerCurve == .continuous)
        #expect(glass.layer?.maskedCorners == [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])

        let overlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }

        let occupiedPaneID = UUID()
        let emptyPaneID = UUID()
        let w1 = WindowID(9201)
        let occupiedPane = BentoSolvedPane(
            id: occupiedPaneID,
            frame: CGRect(x: 0, y: 25, width: 600, height: 600),
            tabBarFrame: CGRect(x: 0, y: 25, width: 600, height: 30),
            contentFrame: CGRect(x: 0, y: 55, width: 600, height: 570),
            runtime: BentoPaneRuntimeState(id: occupiedPaneID, title: "Occupied", windowIDs: [w1], activeTabIndex: 0),
            activeWindowID: w1,
            inactiveWindowIDs: []
        )
        let emptyPane = BentoSolvedPane(
            id: emptyPaneID,
            frame: CGRect(x: 604, y: 25, width: 600, height: 600),
            tabBarFrame: CGRect(x: 604, y: 25, width: 600, height: 30),
            contentFrame: CGRect(x: 604, y: 55, width: 600, height: 570),
            runtime: BentoPaneRuntimeState(id: emptyPaneID, title: "Empty", windowIDs: [], activeTabIndex: 0),
            activeWindowID: nil,
            inactiveWindowIDs: []
        )
        let layout = BentoSolvedLayout(
            presetID: TabbedLayoutPresetStore.dualSplitPresetID,
            isLockedStructure: false,
            panes: [occupiedPane, emptyPane],
            splitHandles: [],
            windowMutations: []
        )
        overlay.show(layout: layout, windowTitles: [w1: "Finder"], primaryDisplayHeight: 900)

        let occupiedPanel = overlay.activePanels[occupiedPaneID]
        #expect(occupiedPanel?.isFloatingPanel == false)
        #expect(occupiedPanel?.level == .normal)
        #expect(occupiedPanel?.glassView.maskedCorners == [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])

        let emptyPanel = overlay.activePanels[emptyPaneID]
        #expect(emptyPanel?.isFloatingPanel == false)
        #expect((emptyPanel?.level.rawValue ?? 0) < NSWindow.Level.normal.rawValue)

        overlay.showZoomMenu(forPane: occupiedPaneID)
        #expect(overlay.zoomHoverMenuPanel?.level == .popUpMenu)
    }
}
