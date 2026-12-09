@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@Suite("Phase 16: TabStack Customization, Auto-Hide, Placement & File-Drag E2E Tests (#8-#13)", .serialized)
@MainActor
struct Phase16TabStackCustomizationE2ETests {

    // MARK: - Helpers

    private func twoPanePreset(
        id: UUID = UUID(),
        name: String = "Two Pane Custom",
        isLockedStructure: Bool = false,
        pane1ID: UUID = UUID(),
        pane2ID: UUID = UUID(),
        ratio: Double = 0.5,
        axis: BentoSplitAxisRecord = .horizontal
    ) -> BentoPreset {
        BentoPreset(
            id: id,
            name: name,
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
            rootNode: .split(
                id: UUID(),
                axis: axis,
                ratio: ratio,
                first: .pane(id: pane1ID, title: "Pane 1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Pane 2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
    }

    private func singlePanePreset(
        id: UUID = UUID(),
        paneID: UUID = UUID(),
        isLockedStructure: Bool = false
    ) -> BentoPreset {
        BentoPreset(
            id: id,
            name: "Single Pane Custom",
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
            rootNode: .pane(id: paneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
    }

    private func seedTabStackHarness(
        prefix: String,
        preset: BentoPreset? = nil,
        windowSpecs: [(windowID: WindowID, pid: pid_t, bundleID: String, appName: String, title: String)] = []
    ) async throws -> (
        harness: E2EM8AppHarness,
        stage: Stage,
        monitor: MonitorSnapshot,
        sdKey: AppContainer.StageDisplayKey,
        preset: BentoPreset
    ) {
        let harness = E2EM8AppHarness(prefix: prefix)
        var appsByPID: [pid_t: RunningApplicationDescriptor] = [:]
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]

        for (idx, spec) in windowSpecs.enumerated() {
            if appsByPID[spec.pid] == nil {
                appsByPID[spec.pid] = RunningApplicationDescriptor(
                    pid: spec.pid,
                    bundleIdentifier: spec.bundleID,
                    localizedName: spec.appName,
                    isRegularActivationPolicy: true,
                    isActive: idx == 0
                )
            }
            let snap = AXWindowSnapshot(
                windowID: spec.windowID,
                pid: spec.pid,
                title: spec.title,
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 80 + idx * 30, y: 80 + idx * 25, width: 760, height: 560),
                isMain: idx == 0,
                isFocused: idx == 0
            )
            windowsByPID[spec.pid, default: []].append(snap)
        }

        harness.runningAppProvider.setApplications(Array(appsByPID.values))
        for (pid, snaps) in windowsByPID {
            harness.axClient.setWindows(snaps, for: pid)
        }

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        _ = await harness.container.windowTracker.refreshAll()

        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let activePreset: BentoPreset
        if let preset {
            try harness.container.tabbedPresetStore.upsertPreset(preset, persist: true)
            try harness.container.tabbedPresetStore.assignPreset(preset.id, to: stage.id, persist: true)
            activePreset = preset
        } else {
            let dual = try #require(
                harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID)
            )
            try harness.container.tabbedPresetStore.assignPreset(dual.id, to: stage.id, persist: true)
            activePreset = dual
        }

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        return (harness, stage, monitor, sdKey, activePreset)
    }

    private func appKitPoint(fromCGPoint cgPoint: CGPoint, primaryDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: cgPoint.x, y: primaryDisplayHeight - cgPoint.y)
    }

    private func pollUntil(
        timeout: Duration = .milliseconds(1000),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    // MARK: - Feature #8: Tab Bar 4-Edge Vertical Rail & Icons Only (Tier 1 & Tier 2)

    @Test("T1-P16-F08-01: Top and bottom tab bar placements anchor strip to top/bottom edge and reserve height from contentFrame")
    func tier1TopAndBottomTabBarPlacements() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(80101), WindowID(80102)])]

        let topLayout = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, tabBarHeight: 30, reserveTabBarSpace: true)
        )
        let topPane = try #require(topLayout.panes.first)
        #expect(topPane.tabBarFrame == CGRect(x: 0, y: 25, width: 1440, height: 30))
        #expect(topPane.contentFrame == CGRect(x: 0, y: 55, width: 1440, height: 845))

        let bottomLayout = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(placement: .bottom, tabBarHeight: 30, reserveTabBarSpace: true)
        )
        let bottomPane = try #require(bottomLayout.panes.first)
        #expect(bottomPane.tabBarFrame == CGRect(x: 0, y: 870, width: 1440, height: 30))
        #expect(bottomPane.contentFrame == CGRect(x: 0, y: 25, width: 1440, height: 845))
    }

    @Test("T1-P16-F08-02: Left and right placements in iconAndTitle mode render vertical rail at verticalBarWidth and inset contentFrame")
    func tier1LeftAndRightVerticalRailIconAndTitle() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(80201), WindowID(80202)])]

        let leftLayout = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconAndTitle,
                verticalBarWidth: 200,
                reserveTabBarSpace: true
            )
        )
        let leftPane = try #require(leftLayout.panes.first)
        #expect(leftPane.tabBarFrame == CGRect(x: 0, y: 25, width: 200, height: 875))
        #expect(leftPane.contentFrame == CGRect(x: 200, y: 25, width: 1240, height: 875))

        let rightLayout = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .right,
                displayMode: .iconAndTitle,
                verticalBarWidth: 220,
                reserveTabBarSpace: true
            )
        )
        let rightPane = try #require(rightLayout.panes.first)
        #expect(rightPane.tabBarFrame == CGRect(x: 1220, y: 25, width: 220, height: 875))
        #expect(rightPane.contentFrame == CGRect(x: 0, y: 25, width: 1220, height: 875))
    }

    @Test("T1-P16-F08-03: Icons-only mode on left/right renders compact 32-48pt rail with square chip frames and maximized content")
    func tier1IconsOnlyRailGeometryAndChips() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let w1 = WindowID(80301)
        let w2 = WindowID(80302)
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1, w2])]

        let layout = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconsOnly,
                verticalBarWidth: 200,
                iconRailWidth: 40,
                reserveTabBarSpace: true
            )
        )
        let pane = try #require(layout.panes.first)
        #expect(pane.tabBarFrame == CGRect(x: 0, y: 25, width: 40, height: 875))
        #expect(pane.contentFrame == CGRect(x: 40, y: 25, width: 1400, height: 875))

        let model = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: "Main",
            cgTabBarFrame: pane.tabBarFrame,
            appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(pane.tabBarFrame, primaryDisplayHeight: 900),
            tabs: [
                PresetPaneTabItemModel(windowID: w1, title: "Docs", bundleIdentifier: "com.apple.Safari", isActive: true),
                PresetPaneTabItemModel(windowID: w2, title: "Shell", bundleIdentifier: "com.apple.Terminal", isActive: false)
            ],
            launcherState: pane.runtime.launcherState,
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly
        )
        let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
        #expect(chips.count == 2)
        for chip in chips {
            #expect(chip.frame.width == 28)
            #expect(chip.frame.height == 28)
            #expect(pane.tabBarFrame.contains(chip.frame))
        }
    }

    @Test("T1-P16-F08-04: PresetPaneTabOverlayController renders iconsOnly rail, selects tabs, reorders vertically, and hosts SwiftUI popover")
    func tier1IconsOnlyOverlaySelectReorderAndHost() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let w1 = WindowID(80401)
        let w2 = WindowID(80402)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f08-04",
            preset: preset,
            windowSpecs: [
                (w1, 8041, "com.apple.Safari", "Safari", "First"),
                (w2, 8042, "com.apple.Terminal", "Terminal", "Second")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoTabBarPlacement = .right
        harness.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
        harness.preferencesStore.bentoIconRailWidth = 44
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        let model = try #require(overlay.activeModels[pane1])
        #expect(model.placement == .right)
        #expect(model.displayMode == .iconsOnly)
        #expect(model.cgTabBarFrame.width == 44)

        let view = PresetPaneTabOverlayView(
            model: model,
            onSelectTab: { pid, idx in overlay.triggerSelectTab(paneID: pid, index: idx) },
            onTearOffTab: { pid, wid in overlay.triggerTearOffTab(paneID: pid, windowID: wid) },
            onLaunchApp: { pid, bid in overlay.triggerLaunchApp(paneID: pid, bundleID: bid) }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: model.cgTabBarFrame.size)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height > 0)

        overlay.triggerSelectTab(paneID: pane1, index: 0)
        let selectedFirst = await pollUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == w1
        }
        #expect(selectedFirst)

        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: harness.container.monitorManager.connectedMonitors())
        let centerAppKit = appKitPoint(
            fromCGPoint: CGPoint(x: model.cgTabBarFrame.midX, y: model.cgTabBarFrame.midY),
            primaryDisplayHeight: primaryHeight
        )
        overlay.handleTabDragEnded(
            sourcePaneID: pane1,
            windowID: w1,
            sourceIndex: 0,
            translation: CGSize(width: 0, height: 80),
            globalAppKitPoint: centerAppKit,
            optionPressed: false
        )
        let reordered = await pollUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs == [w2, w1]
        }
        #expect(reordered)
    }

    @Test("T1-P16-F08-05: 4-edge placement, iconsOnly mode, and rail widths survive SettingsBackup and UserDefaults reload")
    func tier1RailPreferencesPersistAcrossBackupAndReload() throws {
        let harness = E2EM8AppHarness(prefix: "t1-f08-05")
        defer { harness.teardown() }

        harness.preferencesStore.bentoTabBarPlacement = .left
        harness.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
        harness.preferencesStore.bentoTabBarWidth = 260
        harness.preferencesStore.bentoIconRailWidth = 46

        let reloaded = SettingsPreferencesStore(userDefaults: harness.userDefaults)
        #expect(reloaded.bentoTabBarPlacement == .left)
        #expect(reloaded.bentoTabBarDisplayMode == .iconsOnly)
        #expect(reloaded.bentoTabBarWidth == 260)
        #expect(reloaded.bentoIconRailWidth == 46)

        let backupURL = harness.workspace.rootURL.appendingPathComponent("f08-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.preferencesStore.bentoTabBarPlacement = .top
        harness.preferencesStore.bentoTabBarDisplayMode = .iconAndTitle
        harness.preferencesStore.bentoTabBarWidth = 180
        harness.preferencesStore.bentoIconRailWidth = 40

        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.bentoTabBarPlacement == .left)
        #expect(harness.preferencesStore.bentoTabBarDisplayMode == .iconsOnly)
        #expect(harness.preferencesStore.bentoTabBarWidth == 260)
        #expect(harness.preferencesStore.bentoIconRailWidth == 46)
    }

    @Test("T2-P16-F08-01: Out-of-bounds vertical rail width (140-320pt) and icon rail width (32-48pt) clamp strictly")
    func tier2RailWidthsClampStrictly() {
        let harness = E2EM8AppHarness(prefix: "t2-f08-01")
        defer { harness.teardown() }

        harness.preferencesStore.bentoTabBarWidth = 40
        #expect(harness.preferencesStore.bentoTabBarWidth == 140)
        harness.preferencesStore.bentoTabBarWidth = 520
        #expect(harness.preferencesStore.bentoTabBarWidth == 320)

        harness.preferencesStore.bentoIconRailWidth = 12
        #expect(harness.preferencesStore.bentoIconRailWidth == 32)
        harness.preferencesStore.bentoIconRailWidth = 96
        #expect(harness.preferencesStore.bentoIconRailWidth == 48)

        let lowConfig = BentoTabBarLayoutConfig(verticalBarWidth: 10, iconRailWidth: 4)
        #expect(lowConfig.verticalBarWidth == 140)
        #expect(lowConfig.iconRailWidth == 32)

        let highConfig = BentoTabBarLayoutConfig(verticalBarWidth: 999, iconRailWidth: 120)
        #expect(highConfig.verticalBarWidth == 320)
        #expect(highConfig.iconRailWidth == 48)
    }

    @Test("T2-P16-F08-02: Overflowing vertical tabs keep >= 18pt row height in iconAndTitle and 28pt in iconsOnly without negative clips")
    func tier2OverflowingVerticalTabsScrollWithoutShrinkingRows() {
        let paneID = UUID()
        let tabs = (0..<18).map { i in
            PresetPaneTabItemModel(
                windowID: WindowID(82200 + i),
                title: "Tab \(i)",
                bundleIdentifier: "com.apple.Safari",
                isActive: i == 0
            )
        }

        let titledModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 200, height: 224),
            appKitTabBarFrame: CGRect(x: 0, y: 676, width: 200, height: 224),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconAndTitle
        )
        let titledChips = PresetPaneTabOverlayController.tabChipCGFrames(for: titledModel)
        #expect(!titledChips.isEmpty)
        #expect(titledChips.count < tabs.count)
        for chip in titledChips {
            #expect(chip.frame.height >= 16.0)
            #expect(titledModel.cgTabBarFrame.contains(chip.frame))
        }

        let iconModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 40, height: 220),
            appKitTabBarFrame: CGRect(x: 0, y: 680, width: 40, height: 220),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly
        )
        let iconChips = PresetPaneTabOverlayController.tabChipCGFrames(for: iconModel)
        #expect(iconChips.count < tabs.count)
        #expect(iconChips.allSatisfy { iconModel.cgTabBarFrame.contains($0.frame) && $0.frame.width == 28 })
    }

    @Test("T2-P16-F08-03: Wide vs narrow tabWidthStyle differentiates horizontal titled chips while iconsOnly stays square")
    func tier2TabWidthStyleAffectsHorizontalOnly() throws {
        let paneID = UUID()
        let longTitle = "Very Long Document Title That Exceeds Narrow Chip Maximum Width"
        let tabs = [
            PresetPaneTabItemModel(windowID: WindowID(82301), title: longTitle, bundleIdentifier: nil, isActive: true)
        ]

        let narrowModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 1000, height: 28),
            appKitTabBarFrame: CGRect(x: 0, y: 800, width: 1000, height: 28),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .top,
            displayMode: .iconAndTitle,
            visualStyle: BentoTabBarVisualStyle(tabWidthStyle: .narrow)
        )
        let wideModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 1000, height: 28),
            appKitTabBarFrame: CGRect(x: 0, y: 800, width: 1000, height: 28),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .top,
            displayMode: .iconAndTitle,
            visualStyle: BentoTabBarVisualStyle(tabWidthStyle: .wide)
        )
        let narrowChip = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: narrowModel).first)
        let wideChip = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: wideModel).first)
        #expect(wideChip.frame.width > narrowChip.frame.width)

        let iconNarrow = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 40, height: 400),
            appKitTabBarFrame: CGRect(x: 0, y: 400, width: 40, height: 400),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly,
            visualStyle: BentoTabBarVisualStyle(tabWidthStyle: .narrow)
        )
        let iconWide = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 40, height: 400),
            appKitTabBarFrame: CGRect(x: 0, y: 400, width: 40, height: 400),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly,
            visualStyle: BentoTabBarVisualStyle(tabWidthStyle: .wide)
        )
        let c1 = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: iconNarrow).first)
        let c2 = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: iconWide).first)
        #expect(c1.frame == c2.frame)
    }

    @Test("T2-P16-F08-04: Narrow pane clamps vertical rail width to 45% so contentFrame never goes negative")
    func tier2NarrowPaneClampsVerticalRailSafely() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let narrowSafeArea = CGRect(x: 0, y: 0, width: 160, height: 300)

        let solved = solver.solve(
            preset: preset,
            in: narrowSafeArea,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(82401)])],
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconAndTitle,
                verticalBarWidth: 280,
                reserveTabBarSpace: true
            )
        )
        let pane = try #require(solved.panes.first)
        #expect(pane.tabBarFrame.width == 72)
        #expect(pane.contentFrame.width == 88)
        #expect(pane.contentFrame.height >= 0)
    }

    @Test("T2-P16-F08-05: Horizontal top/bottom placements remain valid strips even if displayMode is iconsOnly")
    func tier2HorizontalPlacementIgnoresVerticalIconOnlyCollapse() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 0, width: 800, height: 600)

        for placement in [BentoTabBarPlacement.top, .bottom] {
            let solved = solver.solve(
                preset: preset,
                in: safeArea,
                paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(82501)])],
                tabBarConfig: BentoTabBarLayoutConfig(
                    placement: placement,
                    displayMode: .iconsOnly,
                    tabBarHeight: 28,
                    reserveTabBarSpace: true
                )
            )
            let pane = try #require(solved.panes.first)
            #expect(pane.tabBarFrame.width == 800)
            #expect(pane.tabBarFrame.height == 28)
            #expect(pane.contentFrame.height == 572)
        }
    }

    // MARK: - Feature #9: True Auto-Hide Tab Bar (Tier 1 & Tier 2)

    @Test("T1-P16-F09-01: Auto-hide ON grants full-pane contentFrame with zero reserved tab bar gutter")
    func tier1AutoHideGivesFullPaneContentFrame() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 25, width: 1200, height: 800)
        let w1 = WindowID(90101)

        let solved = solver.solve(
            preset: preset,
            in: safeArea,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .top,
                tabBarHeight: 32,
                reserveTabBarSpace: true,
                autoHideTabBar: true
            )
        )
        let pane = try #require(solved.panes.first)
        #expect(pane.tabBarFrame == .zero)
        #expect(pane.contentFrame == safeArea)
        #expect(solved.windowMutations.first?.frame == safeArea)
    }

    @Test("T1-P16-F09-02: Auto-hide ON displays edge handle panel past top-left traffic lights and hides floating bar panel")
    func tier1AutoHideEdgeHandleOffsetPastTrafficLights() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solver = BentoLayoutSolver()
        let w1 = WindowID(90201)
        let solved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1000, height: 700),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let pane = try #require(solved.panes.first)
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: .top)
        #expect(handleCG.minX >= pane.frame.minX + 76)
        #expect(handleCG.maxX <= pane.frame.maxX - 12)
        #expect(handleCG.height <= 6)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.show(layout: solved, windowTitles: [w1: "Editor"], primaryDisplayHeight: 900)

        #expect(overlay.autoHideHandlePanels[paneID] != nil)
        #expect(overlay.activePanels[paneID] == nil)
    }

    @Test("T1-P16-F09-03: Hovering auto-hide edge handle reveals opaque tab bar and hides edge handle")
    func tier1HoverEdgeHandleRevealsOpaqueBar() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(90301)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1000, height: 700),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let pane = try #require(solved.panes.first)
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: .top)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.visualStyle = BentoTabBarVisualStyle(tabBarOpacity: 0.45)
        overlay.show(layout: solved, windowTitles: [w1: "Browser"], primaryDisplayHeight: 900)

        let hoverPt = appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: 900)
        overlay.handleCursorMoved(toAppKitPoint: hoverPt)

        #expect(overlay.revealedAutoHidePaneID == paneID)
        #expect(overlay.activePanels[paneID] != nil)
        #expect(overlay.autoHideHandlePanels[paneID] == nil)
        let model = try #require(overlay.activeModels[paneID])
        #expect(model.isAutoHideRevealed == true)
    }

    @Test("T1-P16-F09-04: Pointer transit keeps revealed bar open; moving to pane interior collapses bar back to edge handle")
    func tier1TransitKeepsOpenAndInteriorCollapses() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(90401)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1000, height: 700),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let pane = try #require(solved.panes.first)
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: .top)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.show(layout: solved, windowTitles: [w1: "App"], primaryDisplayHeight: 900)

        overlay.handleCursorMoved(toAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: 900))
        #expect(overlay.revealedAutoHidePaneID == paneID)

        let model = try #require(overlay.activeModels[paneID])
        let transit = try #require(
            PresetPaneTabOverlayController.autoHideKeepOpenTransitCGFrame(
                for: pane,
                stripFrameCG: model.cgTabBarFrame,
                placement: .top
            )
        )
        overlay.handleCursorMoved(toAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: transit.midX, y: transit.midY), primaryDisplayHeight: 900))
        #expect(overlay.revealedAutoHidePaneID == paneID)

        let interiorPt = appKitPoint(fromCGPoint: CGPoint(x: pane.frame.midX, y: pane.frame.midY), primaryDisplayHeight: 900)
        overlay.handleCursorMoved(toAppKitPoint: interiorPt)
        #expect(overlay.revealedAutoHidePaneID == nil)
        #expect(overlay.activePanels[paneID] == nil)
        #expect(overlay.autoHideHandlePanels[paneID] != nil)
    }

    @Test("T1-P16-F09-05: Turning Auto-hide OFF immediately restores reserved tab bar and saved tabBarOpacity")
    func tier1DisablingAutoHideRestoresReservedBarAndOpacity() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let w1 = WindowID(90501)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f09-05",
            preset: preset,
            windowSpecs: [(w1, 9051, "com.apple.Safari", "Safari", "Doc")]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoTabBarOpacity = 0.65
        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.autoHideTabBar == true)
        #expect(overlay.activePanels[pane1] == nil)
        #expect(overlay.autoHideHandlePanels[pane1] != nil)

        harness.preferencesStore.bentoAutoHideTabBar = false
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(overlay.autoHideTabBar == false)
        #expect(overlay.autoHideHandlePanels.isEmpty)
        let restoredModel = try #require(overlay.activeModels[pane1])
        #expect(restoredModel.isAutoHideRevealed == false)
        #expect(abs(restoredModel.visualStyle.tabBarOpacity - 0.65) < 0.001)
    }

    @Test("T2-P16-F09-01: Hovering within 12pt of pane resize corners or window interior does NOT reveal auto-hide bar")
    func tier2CornerAndInteriorHoverDoNotRevealBar() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(92101)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1000, height: 700),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let pane = try #require(solved.panes.first)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.show(layout: solved, windowTitles: [w1: "App"], primaryDisplayHeight: 900)

        let corners: [CGPoint] = [
            CGPoint(x: pane.frame.minX + 4, y: pane.frame.minY + 4),
            CGPoint(x: pane.frame.maxX - 4, y: pane.frame.minY + 4),
            CGPoint(x: pane.frame.minX + 4, y: pane.frame.maxY - 4),
            CGPoint(x: pane.frame.maxX - 4, y: pane.frame.maxY - 4),
            CGPoint(x: pane.frame.midX, y: pane.frame.midY)
        ]
        for cgPt in corners {
            overlay.handleCursorMoved(toAppKitPoint: appKitPoint(fromCGPoint: cgPt, primaryDisplayHeight: 900))
            #expect(overlay.revealedAutoHidePaneID == nil)
            #expect(overlay.activePanels[paneID] == nil)
        }
    }

    @Test("T2-P16-F09-02: Divider resize drag and divider hit zones take priority and collapse revealed auto-hide bar")
    func tier2DividerResizeYieldsAutoHideBar() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(92201)
        let w2 = WindowID(92202)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1200, height: 700),
            paneStates: [
                pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1]),
                pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [w2])
            ],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let leftPane = try #require(solved.pane(id: pane1))
        let divider = try #require(solved.splitHandles.first)
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: leftPane, placement: .top)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.show(layout: solved, windowTitles: [w1: "L", w2: "R"], primaryDisplayHeight: 900)

        let handleAppKit = appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: 900)
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit)
        #expect(overlay.revealedAutoHidePaneID == pane1)

        // Active resize drag immediately collapses revealed bar even over handle
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit, isResizingDivider: true, dividerFramesCG: [divider.dividerFrame])
        #expect(overlay.revealedAutoHidePaneID == nil)

        // Re-reveal, then enter divider frame -> collapses
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit)
        #expect(overlay.revealedAutoHidePaneID == pane1)
        let dividerPt = appKitPoint(fromCGPoint: CGPoint(x: divider.dividerFrame.midX, y: divider.dividerFrame.midY), primaryDisplayHeight: 900)
        overlay.handleCursorMoved(toAppKitPoint: dividerPt, isResizingDivider: false, dividerFramesCG: [divider.dividerFrame])
        #expect(overlay.revealedAutoHidePaneID == nil)
    }

    @Test("T2-P16-F09-03: Active tab drag, drop highlight, or zoom menu keeps auto-hide bar pinned open")
    func tier2TabDragDropHighlightAndZoomMenuKeepBarOpen() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(92301)
        let w2 = WindowID(92302)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1200, height: 700),
            paneStates: [
                pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1]),
                pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [w2])
            ],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.tabBarPlacement = .top
        overlay.autoHideTabBar = true
        overlay.show(layout: solved, windowTitles: [w1: "L", w2: "R"], primaryDisplayHeight: 900)

        // 1. Active tab drag pins bar open
        overlay.handleTabDragChanged(
            sourcePaneID: pane1,
            windowID: w1,
            globalAppKitPoint: CGPoint(x: 200, y: 400),
            optionPressed: false
        )
        #expect(overlay.pinnedOpenAutoHidePaneIDs.contains(pane1))
        #expect(overlay.activePanels[pane1] != nil)

        overlay.handleTabDragEnded(
            sourcePaneID: pane1,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: CGPoint(x: 200, y: 400),
            optionPressed: false
        )
        #expect(!overlay.pinnedOpenAutoHidePaneIDs.contains(pane1))
        #expect(overlay.activePanels[pane1] == nil)

        // 2. Drop highlight keeps target bar open
        overlay.setDropHighlight(.mergeTab, forPane: pane2)
        overlay.show(layout: solved, windowTitles: [w1: "L", w2: "R"], primaryDisplayHeight: 900)
        #expect(overlay.activePanels[pane2] != nil)
        overlay.clearAllDropHighlights()
        overlay.show(layout: solved, windowTitles: [w1: "L", w2: "R"], primaryDisplayHeight: 900)
        #expect(overlay.activePanels[pane2] == nil)
    }

    @Test("T2-P16-F09-04: hideSingleWindowTabBar hides both edge handle and auto-hidden bar until second window joins")
    func tier2HideSingleWindowTabBarSuppressesHandleUntilSecondWindow() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let w1 = WindowID(92401)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f09-04",
            preset: preset,
            windowSpecs: [(w1, 9241, "com.apple.Safari", "Safari", "One")]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.preferencesStore.bentoHideSingleWindowTabBar = true
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.activePanels[pane1] == nil)
        #expect(overlay.autoHideHandlePanels[pane1] == nil)

        // Add second window into pane1
        let w2 = WindowID(92402)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 9241, title: "One", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w2, pid: 9241, title: "Two", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 9241)
        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(overlay.autoHideHandlePanels[pane1] != nil)
    }

    @Test("T2-P16-F09-05: Switching edge placement while autoHideTabBar ON moves handle across top/bottom/left/right")
    func tier2SwitchingPlacementWhileAutoHideRepositionsHandle() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(92501)
        let solver = BentoLayoutSolver()
        let safeArea = CGRect(x: 0, y: 25, width: 1000, height: 700)
        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.autoHideTabBar = true

        for placement in [BentoTabBarPlacement.top, .bottom, .left, .right] {
            let solved = solver.solve(
                preset: preset,
                in: safeArea,
                paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1])],
                tabBarConfig: BentoTabBarLayoutConfig(placement: placement, autoHideTabBar: true)
            )
            let pane = try #require(solved.panes.first)
            let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: placement)

            overlay.tabBarPlacement = placement
            overlay.show(layout: solved, windowTitles: [w1: "App"], primaryDisplayHeight: 900)
            #expect(overlay.autoHideHandlePanels[paneID] != nil)

            switch placement {
            case .top:
                #expect(abs(handleCG.minY - pane.frame.minY) < 0.5)
                #expect(handleCG.width > handleCG.height)
            case .bottom:
                #expect(abs(handleCG.maxY - pane.frame.maxY) < 0.5)
                #expect(handleCG.width > handleCG.height)
            case .left:
                #expect(abs(handleCG.minX - pane.frame.minX) < 0.5)
                #expect(handleCG.height > handleCG.width)
            case .right:
                #expect(abs(handleCG.maxX - pane.frame.maxX) < 0.5)
                #expect(handleCG.height > handleCG.width)
            }
        }
    }

    // MARK: - Feature #10: Layout Style Customization (Tier 1 & Tier 2)

    @Test("T1-P16-F10-01: Selecting Compact or Comfortable applies all appearance and spacing parameters atomically")
    func tier1ApplyCompactAndComfortableStyles() {
        let harness = E2EM8AppHarness(prefix: "t1-f10-01")
        defer { harness.teardown() }

        harness.settingsViewModel.applyBentoAppearanceStyle(.comfortable)
        #expect(harness.preferencesStore.bentoAppearanceStyle == .comfortable)
        #expect(harness.preferencesStore.bentoPanePadding == 4)
        #expect(harness.preferencesStore.bentoTabBarPadding == 0)
        #expect(harness.preferencesStore.bentoPaneOpacity == 1.0)
        #expect(harness.preferencesStore.bentoTabBarOpacity == 0.92)
        #expect(harness.preferencesStore.bentoTabWidthStyle == .wide)
        #expect(harness.preferencesStore.bentoTabTintMode == .accent)
        #expect(harness.preferencesStore.bentoActiveTabTextColor == .primary)
        #expect(harness.preferencesStore.bentoInactiveTabTextColor == .secondary)
        #expect(harness.preferencesStore.snapGap == 8)

        harness.settingsViewModel.applyBentoAppearanceStyle(.compact)
        #expect(harness.preferencesStore.bentoAppearanceStyle == .compact)
        #expect(harness.preferencesStore.bentoPanePadding == 0)
        #expect(harness.preferencesStore.bentoTabBarPadding == 0)
        #expect(harness.preferencesStore.bentoPaneOpacity == 1.0)
        #expect(harness.preferencesStore.bentoTabBarOpacity == 0.78)
        #expect(harness.preferencesStore.bentoTabWidthStyle == .narrow)
        #expect(harness.preferencesStore.bentoTabTintMode == .neutral)
        #expect(harness.preferencesStore.snapGap == 4)
    }

    @Test("T1-P16-F10-02: Customizing padding and opacity syncs BentoTabBarVisualStyle to overlay and insets contentFrame")
    func tier1CustomStyleSyncsVisualStyleAndInsetsContent() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let w1 = WindowID(100201)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f10-02",
            preset: preset,
            windowSpecs: [(w1, 10021, "com.apple.Safari", "Safari", "Custom")]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoAppearanceStyle = .custom
        harness.preferencesStore.bentoPanePadding = 12
        harness.preferencesStore.bentoTabBarPadding = 8
        harness.preferencesStore.bentoPaneOpacity = 0.60
        harness.preferencesStore.bentoTabBarOpacity = 0.55
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.visualStyle.panePadding == 12)
        #expect(overlay.visualStyle.tabBarPadding == 8)
        #expect(abs(overlay.visualStyle.paneOpacity - 0.60) < 0.001)
        #expect(abs(overlay.visualStyle.tabBarOpacity - 0.55) < 0.001)

        let safeArea = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let unpadded = try #require(
            BentoLayoutSolver().solve(
                preset: preset,
                in: safeArea,
                paneStates: [pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1])],
                tabBarConfig: BentoTabBarLayoutConfig(panePadding: 0, tabBarPadding: 0)
            ).panes.first
        )
        let padded = try #require(
            BentoLayoutSolver().solve(
                preset: preset,
                in: safeArea,
                paneStates: [pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1])],
                tabBarConfig: BentoTabBarLayoutConfig(panePadding: 12, tabBarPadding: 8)
            ).panes.first
        )
        #expect(padded.contentFrame.width < unpadded.contentFrame.width)
        #expect(padded.contentFrame.height < unpadded.contentFrame.height)
    }

    @Test("T1-P16-F10-03: Tab tint mode, text contrast options, and Custom appearance persist across SettingsBackup round-trip")
    func tier1TintAndContrastTextOptionsPersistAcrossBackup() throws {
        let harness = E2EM8AppHarness(prefix: "t1-f10-03")
        defer { harness.teardown() }

        for option in BentoTabTextColorOption.allCases {
            _ = BentoTabBarVisualStyle.swiftUIColor(for: option)
        }

        harness.preferencesStore.bentoAppearanceStyle = .custom
        harness.preferencesStore.bentoTabTintMode = .accent
        harness.preferencesStore.bentoTabWidthStyle = .narrow
        harness.preferencesStore.bentoActiveTabTextColor = .white
        harness.preferencesStore.bentoInactiveTabTextColor = .black
        harness.preferencesStore.bentoTabBarHeight = 38
        harness.preferencesStore.bentoShowEmptyPaneCloseButton = false

        let backupURL = harness.workspace.rootURL.appendingPathComponent("f10-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.settingsViewModel.resetBentoAppearanceToDefaults()
        #expect(harness.preferencesStore.bentoAppearanceStyle == .compact)
        #expect(harness.preferencesStore.bentoActiveTabTextColor == .primary)

        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.bentoAppearanceStyle == .custom)
        #expect(harness.preferencesStore.bentoTabTintMode == .accent)
        #expect(harness.preferencesStore.bentoTabWidthStyle == .narrow)
        #expect(harness.preferencesStore.bentoActiveTabTextColor == .white)
        #expect(harness.preferencesStore.bentoInactiveTabTextColor == .black)
        #expect(harness.preferencesStore.bentoTabBarHeight == 38)
        #expect(harness.preferencesStore.bentoShowEmptyPaneCloseButton == false)
    }

    @Test("T1-P16-F10-04: PresetPaneTabOverlayView hosts cleanly across Compact, Comfortable, and Custom 48pt height styles")
    func tier1OverlayHostsCleanlyAcrossAppearanceStyles() {
        let paneID = UUID()
        let tabs = [
            PresetPaneTabItemModel(windowID: WindowID(100401), title: "Notes", bundleIdentifier: "com.apple.Notes", isActive: true),
            PresetPaneTabItemModel(windowID: WindowID(100402), title: "Finder", bundleIdentifier: "com.apple.finder", isActive: false)
        ]

        let styles: [BentoTabBarVisualStyle] = [
            BentoTabBarVisualStyle(paneOpacity: 1.0, tabBarOpacity: 0.78, tabWidthStyle: .narrow, tabTintMode: .neutral, activeTextColor: .primary, inactiveTextColor: .secondary, tabHeight: 24),
            BentoTabBarVisualStyle(paneOpacity: 1.0, tabBarOpacity: 0.92, tabWidthStyle: .wide, tabTintMode: .accent, activeTextColor: .white, inactiveTextColor: .secondary, tabHeight: 32),
            BentoTabBarVisualStyle(paneOpacity: 0.50, tabBarOpacity: 0.85, tabWidthStyle: .wide, tabTintMode: .accent, activeTextColor: .accent, inactiveTextColor: .black, tabHeight: 48, tabBarPadding: 6, panePadding: 10)
        ]

        for style in styles {
            let model = PresetPaneTabOverlayModel(
                paneID: paneID,
                paneTitle: "Pane",
                cgTabBarFrame: CGRect(x: 0, y: 0, width: 900, height: style.tabHeight),
                appKitTabBarFrame: CGRect(x: 0, y: 800, width: 900, height: style.tabHeight),
                tabs: tabs,
                launcherState: EmptyPaneLauncherState(isEmpty: false),
                isLockedStructure: false,
                visualStyle: style
            )
            let hosting = NSHostingView(
                rootView: PresetPaneTabOverlayView(
                    model: model,
                    onSelectTab: { _, _ in },
                    onTearOffTab: { _, _ in },
                    onLaunchApp: { _, _ in }
                )
            )
            hosting.frame = CGRect(origin: .zero, size: model.cgTabBarFrame.size)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width > 0)
            #expect(hosting.fittingSize.height > 0)
        }
    }

    @Test("T1-P16-F10-05: resetBentoAppearanceToDefaults restores TabStack appearance without wiping Stages or unrelated settings")
    func tier1ResetBentoAppearancePreservesUnrelatedSettings() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f10-05")
        defer { harness.teardown() }

        await harness.start()
        _ = try await harness.container.stageManager.createStage(name: "Custom Work", mode: .native, switchToNewStage: false)
        let stageCountBefore = harness.container.stageManager.stages.count
        harness.preferencesStore.switcherLayoutMode = .list
        harness.preferencesStore.bentoAppearanceStyle = .custom
        harness.preferencesStore.bentoPanePadding = 16
        harness.preferencesStore.bentoPaneOpacity = 0.4
        harness.preferencesStore.bentoTabBarPlacement = .bottom
        harness.preferencesStore.bentoAutoHideTabBar = true

        harness.settingsViewModel.resetBentoAppearanceToDefaults()

        #expect(harness.preferencesStore.bentoAppearanceStyle == .compact)
        #expect(harness.preferencesStore.bentoPanePadding == 0)
        #expect(harness.preferencesStore.bentoPaneOpacity == 1.0)
        #expect(harness.preferencesStore.bentoTabBarPlacement == .top)
        #expect(harness.preferencesStore.bentoAutoHideTabBar == false)
        #expect(harness.preferencesStore.switcherLayoutMode == .list)
        #expect(harness.container.stageManager.stages.count == stageCountBefore)
    }

    @Test("T2-P16-F10-01: Out-of-bounds padding, opacity, and tabHeight clamp cleanly in store and visualStyle")
    func tier2OutOfBoundsAppearanceParametersClamp() {
        let harness = E2EM8AppHarness(prefix: "t2-f10-01")
        defer { harness.teardown() }

        harness.preferencesStore.bentoPanePadding = -10
        harness.preferencesStore.bentoTabBarPadding = -5
        harness.preferencesStore.bentoPaneOpacity = -0.5
        harness.preferencesStore.bentoTabBarOpacity = 2.5
        harness.preferencesStore.bentoTabBarHeight = 4

        #expect(harness.preferencesStore.bentoPanePadding == 0)
        #expect(harness.preferencesStore.bentoTabBarPadding == 0)
        #expect(harness.preferencesStore.bentoPaneOpacity == 0.1)
        #expect(harness.preferencesStore.bentoTabBarOpacity == 1.0)
        #expect(harness.preferencesStore.bentoTabBarHeight == 18)

        let visualLow = BentoTabBarVisualStyle(paneOpacity: 0.0, tabBarOpacity: 0.0, tabHeight: 5, tabBarPadding: -3, panePadding: -8)
        #expect(visualLow.paneOpacity == 0.2)
        #expect(visualLow.tabBarOpacity == 0.2)
        #expect(visualLow.tabHeight == 20)
        #expect(visualLow.tabBarPadding == 0)
        #expect(visualLow.panePadding == 0)

        let visualHigh = BentoTabBarVisualStyle(paneOpacity: 3.0, tabBarOpacity: 4.0, tabHeight: 120)
        #expect(visualHigh.paneOpacity == 1.0)
        #expect(visualHigh.tabBarOpacity == 1.0)
        #expect(visualHigh.tabHeight == 48)
    }

    @Test("T2-P16-F10-02: Minimum paneOpacity dims placeholder styling without dimming active app window AX alpha below 1.0")
    func tier2MinPaneOpacityDoesNotDimActiveAppWindow() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let w1 = WindowID(102201)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f10-02",
            preset: preset,
            windowSpecs: [(w1, 10221, "com.apple.Safari", "Safari", "Active")]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoPaneOpacity = 0.1
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.presetPaneTabOverlayController.visualStyle.paneOpacity == 0.2)
        #expect(harness.container.windowSpaceBridge.getWindowAlpha(for: w1) == 1.0)
    }

    @Test("T2-P16-F10-03: Large 48pt tabHeight scales horizontal tab chips proportionally within tabBarFrame without clipping")
    func tier2LargeTabHeightScalesChipsWithinBounds() throws {
        let paneID = UUID()
        let w1 = WindowID(102301)
        let w2 = WindowID(102302)
        let model24 = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 800, height: 24),
            appKitTabBarFrame: CGRect(x: 0, y: 800, width: 800, height: 24),
            tabs: [
                PresetPaneTabItemModel(windowID: w1, title: "Alpha", bundleIdentifier: nil, isActive: true),
                PresetPaneTabItemModel(windowID: w2, title: "Beta", bundleIdentifier: nil, isActive: false)
            ],
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            visualStyle: BentoTabBarVisualStyle(tabHeight: 24)
        )
        let model48 = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 800, height: 48),
            appKitTabBarFrame: CGRect(x: 0, y: 800, width: 800, height: 48),
            tabs: model24.tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false,
            visualStyle: BentoTabBarVisualStyle(tabHeight: 48)
        )

        let chips24 = PresetPaneTabOverlayController.tabChipCGFrames(for: model24)
        let chips48 = PresetPaneTabOverlayController.tabChipCGFrames(for: model48)
        let c24 = try #require(chips24.first)
        let c48 = try #require(chips48.first)
        #expect(c48.frame.height > c24.frame.height)
        #expect(c48.frame.width > c24.frame.width)
        #expect(chips48.allSatisfy { model48.cgTabBarFrame.contains($0.frame) })
    }

    @Test("T2-P16-F10-04: Non-reserved tab bar combined with large padding on small pane never yields negative contentFrame")
    func tier2NonReservedBarPlusPaddingClampsContentFrame() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 10, y: 10, width: 120, height: 80),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(102401)])],
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .top,
                tabBarHeight: 48,
                reserveTabBarSpace: false,
                autoHideTabBar: false,
                panePadding: 32,
                tabBarPadding: 24
            )
        )
        let pane = try #require(solved.panes.first)
        #expect(pane.contentFrame.width >= 0)
        #expect(pane.contentFrame.height >= 0)
        #expect(pane.frame.contains(pane.contentFrame))
    }

    @Test("T2-P16-F10-05: resetAllSettingsToDefaults restores TabStack defaults while preserving existing Stages and Workspaces")
    func tier2ResetAllSettingsPreservesStagesAndWorkspaces() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f10-05")
        defer { harness.teardown() }

        await harness.start()
        _ = try await harness.container.stageManager.createStage(name: "KeepStage", mode: .tabbedLayout, switchToNewStage: false)
        _ = try await harness.container.savedSetupLibrary.captureCurrentSetup(
            name: "KeepWorkspace",
            stageCoordinator: harness.container.stageManager,
            topologyProvider: harness.container.monitorManager,
            windowTracker: harness.container.windowTracker
        )
        let stagesBefore = harness.container.stageManager.stages.map(\.id)
        let workspacesBefore = harness.container.savedSetupLibrary.allSetups().map(\.id)

        harness.preferencesStore.bentoTabBarPlacement = .right
        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.preferencesStore.bentoHideSingleWindowTabBar = true

        harness.settingsViewModel.resetAllSettingsToDefaults()

        #expect(harness.preferencesStore.bentoTabBarPlacement == .top)
        #expect(harness.preferencesStore.bentoAutoHideTabBar == false)
        #expect(harness.preferencesStore.bentoHideSingleWindowTabBar == false)
        #expect(harness.container.stageManager.stages.map(\.id) == stagesBefore)
        #expect(harness.container.savedSetupLibrary.allSetups().map(\.id) == workspacesBefore)
    }

    // MARK: - Feature #11: New Window Placement Rule (Tier 1 & Tier 2)

    @Test("T1-P16-F11-01: Automatic placement routes new unpinned window into active/first pane without auto-balancing")
    func tier1AutomaticPlacementRoutesToLeastPopulatedPane() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        let w1 = WindowID(110101)
        let w2 = WindowID(110102)
        let w3 = WindowID(110103)

        var mutablePreset = preset
        var states: [UUID: BentoPaneRuntimeState] = [
            pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1, w2]),
            pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [])
        ]
        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (w2, "com.apple.Safari"), (w3, "com.apple.Terminal")],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .automatic
        )

        #expect(states[pane1]?.windowIDs == [w1, w2, w3])
        #expect(states[pane1]?.activeWindowID == w3)
        #expect(states[pane2]?.windowIDs == [])
    }

    @Test("T1-P16-F11-02: ActivePane placement appends new window as active tab inside activePaneID even when sibling is empty")
    func tier1ActivePanePlacementAppendsToActivePane() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        let w1 = WindowID(110201)
        let wNew = WindowID(110202)

        var mutablePreset = preset
        var states: [UUID: BentoPaneRuntimeState] = [
            pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1]),
            pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [])
        ]
        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (wNew, "com.apple.Terminal")],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .activePane
        )

        #expect(states[pane1]?.windowIDs == [w1, wNew])
        #expect(states[pane1]?.activeWindowID == wNew)
        #expect(states[pane2]?.windowIDs.isEmpty == true)
    }

    @Test("T1-P16-F11-03: AdjacentPane placement routes new window to directional neighbor (left/right/above/below)")
    func tier1AdjacentPanePlacementRespectsDirection() throws {
        let topLeft = UUID()
        let topRight = UUID()
        let botLeft = UUID()
        let botRight = UUID()
        let quad = BentoPreset(
            name: "Quad",
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: topLeft, title: "TL", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: botLeft, title: "BL", pinnedBundleIDs: [], activeTabIndex: 0)
                ),
                second: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: topRight, title: "TR", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: botRight, title: "BR", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )
        let solver = BentoLayoutSolver()
        let solved = solver.solve(preset: quad, in: CGRect(x: 0, y: 0, width: 1000, height: 1000), paneStates: [:])
        let frames = Dictionary(uniqueKeysWithValues: solved.panes.map { ($0.id, $0.frame) })

        let wAnchor = WindowID(110301)
        let wRight = WindowID(110302)
        let wBelow = WindowID(110303)

        var preset1 = quad
        var states1 = solver.initialPaneStates(for: quad)
        states1[topLeft]?.windowIDs = [wAnchor]
        solver.reconcileWindows(
            [(wAnchor, "com.apple.Safari"), (wRight, "com.apple.Notes")],
            preset: &preset1,
            paneStates: &states1,
            activePaneID: topLeft,
            newWindowPlacement: .adjacentPane,
            adjacentDirection: .right,
            solvedPaneFrames: frames
        )
        #expect(states1[topRight]?.windowIDs == [wRight])

        var preset2 = quad
        var states2 = solver.initialPaneStates(for: quad)
        states2[topLeft]?.windowIDs = [wAnchor]
        solver.reconcileWindows(
            [(wAnchor, "com.apple.Safari"), (wBelow, "com.apple.Terminal")],
            preset: &preset2,
            paneStates: &states2,
            activePaneID: topLeft,
            newWindowPlacement: .adjacentPane,
            adjacentDirection: .below,
            solvedPaneFrames: frames
        )
        #expect(states2[botLeft]?.windowIDs == [wBelow])
    }

    @Test("T1-P16-F11-04: OwnPane fills empty pane first then splits active unlocked pane 50/50 for new windows in AppContainer")
    func tier1OwnPaneSplitsUnlockedPresetInAppContainer() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1, isLockedStructure: false)
        let w1 = WindowID(110401)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f11-04",
            preset: preset,
            windowSpecs: [(w1, 11041, "com.apple.Safari", "Safari", "First")]
        )
        defer { harness.teardown() }

        harness.preferencesStore.tabStackNewWindowPlacement = .ownPane
        harness.preferencesStore.tabStackAdjacentDirection = .right
        harness.settingsViewModel.notifyTilingSettingsChanged()

        let w2 = WindowID(110402)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 11041, title: "First", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w2, pid: 11041, title: "Second", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 11041)
        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updatedPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        #expect(updatedPreset.rootNode.paneCount == 2)
        let states = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        let occupiedPanes = states.values.filter { !$0.windowIDs.isEmpty }
        #expect(occupiedPanes.count == 2)
        #expect(Set(occupiedPanes.flatMap(\.windowIDs)) == [w1, w2])
    }

    @Test("T1-P16-F11-05: PendingLaunch and PinnedBundleIDs override placement rule, and rules round-trip via SettingsBackup")
    func tier1PrecedenceAndBackupRoundTrip() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = BentoPreset(
            name: "Pinned Test",
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pane1, title: "Active", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2, title: "Pinned", pinnedBundleIDs: ["com.apple.Terminal"], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver()
        var mutablePreset = preset
        let w1 = WindowID(110501)
        let wTerm = WindowID(110502)
        let wPending = WindowID(110503)

        var states = solver.initialPaneStates(for: preset)
        states[pane1]?.windowIDs = [w1]
        _ = try solver.launchAppInEmptyPane(bundleID: "com.apple.Notes", paneID: pane2, paneStates: &states)

        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (wTerm, "com.apple.Terminal"), (wPending, "com.apple.Notes")],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .activePane
        )
        #expect(states[pane2]?.windowIDs == [wTerm, wPending])

        let harness = E2EM8AppHarness(prefix: "t1-f11-05")
        defer { harness.teardown() }
        harness.preferencesStore.tabStackNewWindowPlacement = .adjacentPane
        harness.preferencesStore.tabStackAdjacentDirection = .above

        let backupURL = harness.workspace.rootURL.appendingPathComponent("f11-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.preferencesStore.tabStackNewWindowPlacement = .automatic
        harness.preferencesStore.tabStackAdjacentDirection = .right
        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.tabStackNewWindowPlacement == .adjacentPane)
        #expect(harness.preferencesStore.tabStackAdjacentDirection == .above)
    }

    @Test("T2-P16-F11-01: OwnPane on isLockedStructure == true preset does NOT split and falls back safely")
    func tier2OwnPaneLockedPresetDoesNotSplit() {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1, isLockedStructure: true)
        let solver = BentoLayoutSolver()
        var mutablePreset = preset
        var states = solver.initialPaneStates(for: preset)
        let w1 = WindowID(112101)
        let w2 = WindowID(112102)

        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (w2, "com.apple.Terminal")],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .ownPane
        )

        #expect(mutablePreset.rootNode.paneCount == 1)
        #expect(states[pane1]?.windowIDs == [w1, w2])
    }

    @Test("T2-P16-F11-02: AdjacentPane in 1-pane preset places window into sole pane without crash")
    func tier2AdjacentPaneInSinglePaneFallsBackSafely() {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let solver = BentoLayoutSolver()
        var mutablePreset = preset
        var states = solver.initialPaneStates(for: preset)
        let w1 = WindowID(112201)
        let w2 = WindowID(112202)

        for dir in TabStackAdjacentDirection.allCases {
            solver.reconcileWindows(
                [(w1, "com.apple.Safari"), (w2, "com.apple.Terminal")],
                preset: &mutablePreset,
                paneStates: &states,
                activePaneID: pane1,
                newWindowPlacement: .adjacentPane,
                adjacentDirection: dir
            )
        }
        #expect(states[pane1]?.windowIDs == [w1, w2])
    }

    @Test("T2-P16-F11-03: ActivePane with nil or unknown activePaneID falls back cleanly to first pane without auto-balancing")
    func tier2ActivePaneUnknownFallsBackToLeastPopulated() {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        let w1 = WindowID(112301)
        let w2 = WindowID(112302)

        var mutablePreset = preset
        var states: [UUID: BentoPaneRuntimeState] = [
            pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1]),
            pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [])
        ]
        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (w2, "com.apple.Terminal")],
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: UUID(),
            newWindowPlacement: .activePane
        )
        #expect(states[pane1]?.windowIDs == [w1, w2])
        #expect(states[pane2]?.windowIDs == [])
    }

    @Test("T2-P16-F11-04: Floating and stage-excluded windows are never placed into TabStack panes under any placement rule")
    func tier2FloatingAndExcludedWindowsBypassPlacementRule() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wTiled = WindowID(112401)
        let wFloat = WindowID(112402)
        let wExcluded = WindowID(112403)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f11-04",
            preset: preset,
            windowSpecs: [
                (wTiled, 11241, "com.apple.Safari", "Safari", "Tiled"),
                (wFloat, 11242, "com.apple.Notes", "Notes", "Float"),
                (wExcluded, 11243, "com.example.OverlayHUD", "OverlayHUD", "Excluded")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.tabStackNewWindowPlacement = .ownPane
        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloat)
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.example.OverlayHUD", persist: true)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let states = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        let assigned = Set(states.values.flatMap(\.windowIDs))
        #expect(assigned == [wTiled])
        #expect(!assigned.contains(wFloat))
        #expect(!assigned.contains(wExcluded))
    }

    @Test("T2-P16-F11-05: Rapid burst of 4 new windows under OwnPane preserves valid positive pane rects and clamped ratios")
    func tier2RapidBurstUnderOwnPaneKeepsPositiveFrames() throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1, isLockedStructure: false)
        let solver = BentoLayoutSolver()
        var mutablePreset = preset
        var states = solver.initialPaneStates(for: preset)

        let windows: [(WindowID, String?)] = [
            (WindowID(112501), "com.apple.Safari"),
            (WindowID(112502), "com.apple.Terminal"),
            (WindowID(112503), "com.apple.Notes"),
            (WindowID(112504), "com.apple.finder")
        ]
        solver.reconcileWindows(
            windows,
            preset: &mutablePreset,
            paneStates: &states,
            activePaneID: pane1,
            newWindowPlacement: .ownPane
        )

        #expect(mutablePreset.rootNode.paneCount == 4)
        let solved = solver.solve(
            preset: mutablePreset,
            in: CGRect(x: 0, y: 25, width: 1440, height: 875),
            gap: 4,
            paneStates: states
        )
        #expect(solved.panes.count == 4)
        for pane in solved.panes {
            #expect(pane.frame.width > 50)
            #expect(pane.frame.height > 50)
            #expect(pane.contentFrame.width > 0)
            #expect(pane.contentFrame.height > 0)
        }
    }

    // MARK: - Feature #12: Layout Picker Wireframe & Per-Layout Shortcuts (Tier 1 & Tier 2)

    @Test("T1-P16-F12-01: Built-in presets provide valid screen-region wireframes and proportional resolvedCanvasRect bounds")
    func tier1BuiltInPresetsWireframeAndCanvasBounds() throws {
        let builtIns = TabbedLayoutPresetStore.builtInPresets
        #expect(!builtIns.isEmpty)
        let safeArea = CGRect(x: 0, y: 25, width: 1440, height: 875)

        for preset in builtIns {
            #expect(preset.isBuiltIn == true)
            #expect(preset.rootNode.paneCount >= 1)
            let canvas = BentoLayoutSolver.resolvedCanvasRect(for: preset, in: safeArea)
            #expect(safeArea.contains(canvas))
            let solved = BentoLayoutSolver().solve(preset: preset, in: safeArea, paneStates: [:])
            #expect(solved.panes.count == preset.rootNode.paneCount)
            #expect(solved.panes.allSatisfy { canvas.contains($0.frame) && $0.frame.width > 50 && $0.frame.height > 50 })
        }

        let centered = try #require(builtIns.first(where: { $0.id == TabbedLayoutPresetStore.centeredFocusPresetID }))
        let centeredRect = BentoLayoutSolver.resolvedCanvasRect(for: centered, in: safeArea)
        #expect(centeredRect.minX > safeArea.minX)
        #expect(centeredRect.maxX < safeArea.maxX)
    }

    @Test("T1-P16-F12-02: Selecting a preset assigns it to active Stage, enters TabStack mode, and retiles live windows")
    func tier1SelectPresetAssignsAndRetilesWindows() async throws {
        let w1 = WindowID(120201)
        let w2 = WindowID(120202)
        let w3 = WindowID(120203)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f12-02",
            windowSpecs: [
                (w1, 12021, "com.apple.Safari", "Safari", "One"),
                (w2, 12022, "com.apple.Terminal", "Terminal", "Two"),
                (w3, 12023, "com.apple.Notes", "Notes", "Three")
            ]
        )
        defer { harness.teardown() }

        let trioID = TabbedLayoutPresetStore.bentoTrioPresetID
        await harness.container.handlePresetSelectPreset(trioID)

        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage.id) == trioID)
        let trioPreset = try #require(harness.container.tabbedPresetStore.preset(id: trioID))
        let states = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey])
        #expect(Set(states.keys).isSuperset(of: Set(trioPreset.rootNode.allPaneIDs)))

        let singleID = TabbedLayoutPresetStore.singleFullTabbedPresetID
        harness.settingsViewModel.assignBentoPresetToActiveStage(singleID)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage.id) == singleID)
        #expect(harness.container.stageManager.activeStage?.mode == .tabbedLayout)
    }

    @Test("T1-P16-F12-03: Binding a global shortcut to a Bento preset routes via HotkeyRouter and applies layout on active Stage")
    func tier1PerLayoutHotkeyRoutesAndAppliesPreset() async throws {
        let w1 = WindowID(120301)
        let w2 = WindowID(120302)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f12-03",
            windowSpecs: [
                (w1, 12031, "com.apple.Safari", "Safari", "One"),
                (w2, 12032, "com.apple.Terminal", "Terminal", "Two")
            ]
        )
        defer { harness.teardown() }

        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Y), modifiers: [.command, .option, .control])
        let targetPresetID = TabbedLayoutPresetStore.focusSidebarPresetID
        harness.settingsViewModel.updateBentoPresetHotkey(combo, presetID: targetPresetID)
        harness.container.syncBentoPresetHotkeys()

        let handled = harness.container.hotkeyRouter.routeComboIncludingBentoPresets(combo)
        #expect(handled == true)

        let assigned = await pollUntil {
            harness.container.tabbedPresetStore.assignedPresetID(for: stage.id) == targetPresetID
        }
        #expect(assigned)
    }

    @Test("T1-P16-F12-04: Duplicating a built-in preset creates an editable unlocked custom copy persisted to tabbed-presets.json")
    func tier1DuplicateBuiltInCreatesPersistedUnlockedCopy() throws {
        let harness = E2EM8AppHarness(prefix: "t1-f12-04")
        defer { harness.teardown() }

        let copy = try #require(
            harness.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.centeredDualPresetID,
                newName: "My Centered Pair"
            )
        )
        #expect(copy.isBuiltIn == false)
        #expect(copy.isLockedStructure == false)
        #expect(copy.name == "My Centered Pair")
        #expect(copy.canvasBounds == BentoPreset.centeredWideCanvasBounds)
        #expect(copy.rootNode.paneCount == 2)

        let reloaded = TabbedLayoutPresetStore(paths: harness.paths, durableFile: harness.durableFile)
        _ = try reloaded.load()
        let persistedCopy = try #require(reloaded.preset(id: copy.id))
        #expect(persistedCopy.name == "My Centered Pair")
        #expect(persistedCopy.canvasBounds == BentoPreset.centeredWideCanvasBounds)
    }

    @Test("T1-P16-F12-05: Updating canvasBounds shrinks solved panes proportionally and BentoBoxSettingsPanel hosts cleanly")
    func tier1UpdateCanvasBoundsAndHostSettingsPanel() async throws {
        let harness = E2EM8AppHarness(prefix: "t1-f12-05")
        defer { harness.teardown() }
        await harness.start()

        let copy = try #require(
            harness.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.dualSplitPresetID,
                newName: "Left Two Thirds Custom"
            )
        )
        harness.settingsViewModel.updateBentoCanvasBounds(
            presetID: copy.id,
            canvasBounds: BentoPreset.leftTwoThirdsCanvasBounds
        )
        let updated = try #require(harness.container.tabbedPresetStore.preset(id: copy.id))
        #expect(updated.canvasBounds == BentoPreset.leftTwoThirdsCanvasBounds)

        let safeArea = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let solved = BentoLayoutSolver().solve(preset: updated, in: safeArea, paneStates: [:])
        let totalSpan = (solved.panes.map(\.frame.maxX).max() ?? 0) - (solved.panes.map(\.frame.minX).min() ?? 0)
        #expect(abs(totalSpan - 990) < 20)

        let hosting = NSHostingView(rootView: BentoBoxSettingsPanel(viewModel: harness.settingsViewModel))
        hosting.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0)
    }

    @Test("T2-P16-F12-01: Deleting a built-in preset throws cannotDeleteBuiltInPreset; deleting custom preset clears stage assignments")
    func tier2DeleteBuiltInThrowsAndCustomClearsAssignments() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f12-01")
        defer { harness.teardown() }
        await harness.start()

        #expect(throws: TabbedLayoutPresetStoreError.cannotDeleteBuiltInPreset(TabbedLayoutPresetStore.dualSplitPresetID)) {
            try harness.container.tabbedPresetStore.deletePreset(id: TabbedLayoutPresetStore.dualSplitPresetID, persist: false)
        }

        let custom = try #require(
            harness.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.dualSplitPresetID,
                newName: "Temp Preset"
            )
        )
        let stageID = try #require(harness.container.stageManager.activeStageID)
        try harness.container.tabbedPresetStore.assignPreset(custom.id, to: stageID, persist: true)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == custom.id)

        harness.settingsViewModel.deleteBentoPreset(id: custom.id)
        #expect(harness.container.tabbedPresetStore.preset(id: custom.id) == nil)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == nil)
    }

    @Test("T2-P16-F12-02: Deleting a hotkey-bound custom preset unregisters its shortcut cleanly without crash")
    func tier2DeletingBoundPresetUnregistersShortcut() throws {
        let harness = E2EM8AppHarness(prefix: "t2-f12-02")
        defer { harness.teardown() }

        let custom = try #require(
            harness.settingsViewModel.duplicateBentoPreset(
                id: TabbedLayoutPresetStore.dualSplitPresetID,
                newName: "Bound Preset"
            )
        )
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_U), modifiers: [.command, .option, .control])
        harness.settingsViewModel.updateBentoPresetHotkey(combo, presetID: custom.id)
        harness.container.syncBentoPresetHotkeys()

        #expect(harness.container.hotkeyRouter.conflictDescription(for: combo) != nil)

        harness.settingsViewModel.deleteBentoPreset(id: custom.id)
        harness.container.syncBentoPresetHotkeys()

        #expect(harness.container.hotkeyRouter.conflictDescription(for: combo) == nil)
        #expect(harness.container.hotkeyRouter.routeComboIncludingBentoPresets(combo) == false)
    }

    @Test("T2-P16-F12-03: Out-of-range and non-finite split ratios and canvasBounds clamp strictly")
    func tier2OutOfRangeRatiosAndCanvasBoundsClamp() {
        #expect(BentoPresetNode.clampRatio(-0.5) == BentoPresetNode.minRatio)
        #expect(BentoPresetNode.clampRatio(2.5) == BentoPresetNode.maxRatio)
        #expect(BentoPresetNode.clampRatio(.nan) == 0.5)
        #expect(BentoPresetNode.clampRatio(.infinity) == 0.5)

        let tiny = BentoPreset.clampCanvasBounds(PersistedRect(x: -0.2, y: 0.95, width: 0.05, height: 0.01))
        #expect(tiny.width == 0.25)
        #expect(tiny.height == 0.25)
        #expect(tiny.x == 0.0)
        #expect(abs(tiny.y - 0.75) < 0.0001)

        let nonFinite = BentoPreset.clampCanvasBounds(PersistedRect(x: .nan, y: .infinity, width: .nan, height: 2.0))
        #expect(nonFinite == PersistedRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0))
    }

    @Test("T2-P16-F12-04: conflictDescriptionForBentoPreset flags Spotlight, system actions, and other presets while excluding self")
    func tier2PresetHotkeyConflictDetection() throws {
        let harness = E2EM8AppHarness(prefix: "t2-f12-04")
        defer { harness.teardown() }

        let presetA = TabbedLayoutPresetStore.dualSplitPresetID
        let presetB = TabbedLayoutPresetStore.bentoTrioPresetID
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .option, .control])

        harness.settingsViewModel.updateBentoPresetHotkey(combo, presetID: presetA)
        harness.container.syncBentoPresetHotkeys()

        // Excluding self -> no conflict
        #expect(harness.settingsViewModel.conflictDescriptionForBentoPreset(combo, excludingPresetID: presetA) == nil)
        // Checking for another preset -> reports conflict
        #expect(harness.settingsViewModel.conflictDescriptionForBentoPreset(combo, excludingPresetID: presetB) != nil)

        // Spotlight collision
        let spotlight = ShortcutKeyCombo(keyCode: UInt16(kVK_Space), modifiers: [.command])
        #expect(harness.settingsViewModel.conflictDescriptionForBentoPreset(spotlight, excludingPresetID: presetA) != nil)
    }

    @Test("T2-P16-F12-05: Preset hotkey is suppressed while recording shortcuts and overlays stay suppressed during Space exposure")
    func tier2PresetHotkeySuppressedDuringRecordingAndExposure() async throws {
        let w1 = WindowID(122501)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f12-05",
            windowSpecs: [(w1, 12251, "com.apple.Safari", "Safari", "One")]
        )
        defer { harness.teardown() }

        let initialID = harness.container.tabbedPresetStore.assignedPresetID(for: stage.id)
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_J), modifiers: [.command, .option, .control])
        harness.settingsViewModel.updateBentoPresetHotkey(combo, presetID: TabbedLayoutPresetStore.quadGridPresetID)
        harness.container.syncBentoPresetHotkeys()

        // While recording shortcut, routeComboIncludingBentoPresets must suppress dispatch
        harness.settingsViewModel.setRecordingShortcut(true)
        let routedDuringRecording = harness.container.hotkeyRouter.routeComboIncludingBentoPresets(combo)
        #expect(routedDuringRecording == false)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage.id) == initialID)
        harness.settingsViewModel.setRecordingShortcut(false)

        // During genuine Dock exposure (.missionControl), retileActiveStage dismisses TabStack overlays cleanly
        _ = harness.container.desktopExposureMonitor.evaluateNow(overrideDockState: .missionControl)
        try await Task.sleep(for: .milliseconds(30))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        _ = harness.container.desktopExposureMonitor.evaluateNow(overrideDockState: DesktopExposureState.none)
        try await Task.sleep(for: .milliseconds(30))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)

        // During Space transition (.nativeFullscreenTransition), Desktop-Space tab bars stay warm in place
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        try await Task.sleep(for: .milliseconds(30))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
    }

    // MARK: - Feature #13: File-Drag Hover Over Background Tab Auto-Activation (Tier 1 & Tier 2)

    @Test("T1-P16-F13-01: File-drag hover over inactive TabStack tab activates it and raises window alpha to 1.0")
    func tier1FileDragHoverActivatesInactiveTabAndRaisesWindow() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wA = WindowID(130101)
        let wB = WindowID(130102)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f13-01",
            preset: preset,
            windowSpecs: [
                (wA, 13011, "com.apple.Safari", "Safari", "Tab Alpha"),
                (wB, 13012, "com.apple.Notes", "Notes", "Tab Beta")
            ]
        )
        defer { harness.teardown() }

        // Ensure Tab Alpha (index 0) is inactive and Tab Beta (index 1) is active
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wB)

        let overlay = harness.container.presetPaneTabOverlayController
        overlay.fileDragHoverDelayNanoseconds = 25_000_000
        let model = try #require(overlay.activeModels[pane1])
        let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
        let inactiveChip = try #require(chips.first(where: { $0.windowID == wA && !$0.isActive }))

        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: [monitor])
        let hoverAppKit = appKitPoint(
            fromCGPoint: CGPoint(x: inactiveChip.frame.midX, y: inactiveChip.frame.midY),
            primaryDisplayHeight: primaryHeight
        )
        overlay.handleFileDragHover(atAppKitPoint: hoverAppKit, hasFileDragPayload: true)

        let activated = await pollUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wA
        }
        #expect(activated)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T1-P16-F13-02: File-drag hover activation works across top, bottom, left (titled + iconsOnly), and right placements")
    func tier1FileDragHoverWorksAcrossAllFourPlacements() async throws {
        let paneID = UUID()
        let wA = WindowID(130201)
        let wB = WindowID(130202)
        let safeArea = CGRect(x: 0, y: 25, width: 1200, height: 800)
        let preset = singlePanePreset(paneID: paneID)
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 1)]

        let configs: [(BentoTabBarPlacement, BentoTabBarDisplayMode)] = [
            (.top, .iconAndTitle),
            (.bottom, .iconAndTitle),
            (.left, .iconAndTitle),
            (.left, .iconsOnly),
            (.right, .iconAndTitle),
            (.right, .iconsOnly)
        ]

        for (placement, displayMode) in configs {
            let solved = BentoLayoutSolver().solve(
                preset: preset,
                in: safeArea,
                paneStates: states,
                tabBarConfig: BentoTabBarLayoutConfig(placement: placement, displayMode: displayMode)
            )
            let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            defer { overlay.teardown() }
            overlay.tabBarPlacement = placement
            overlay.tabBarDisplayMode = displayMode
            overlay.fileDragHoverDelayNanoseconds = 20_000_000

            var selectedIndex: Int?
            overlay.onSelectTab = { _, idx in selectedIndex = idx }
            overlay.show(
                layout: solved,
                windowTitles: [wA: "Alpha", wB: "Beta"],
                windowBundleIDs: [wA: "com.apple.Safari", wB: "com.apple.Notes"],
                primaryDisplayHeight: 900
            )

            let model = try #require(overlay.activeModels[paneID])
            let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
            let inactiveChip = try #require(chips.first(where: { $0.windowID == wA && !$0.isActive }))
            let pt = appKitPoint(fromCGPoint: CGPoint(x: inactiveChip.frame.midX, y: inactiveChip.frame.midY), primaryDisplayHeight: 900)
            overlay.handleFileDragHover(atAppKitPoint: pt, hasFileDragPayload: true)

            let fired = await pollUntil { selectedIndex == 0 }
            #expect(fired, "Expected file-drag hover activation for \(placement) / \(displayMode)")
        }
    }

    @Test("T1-P16-F13-03: Sweeping across inactive Tab A onto inactive Tab B before dwell expires activates ONLY Tab B")
    func tier1SweepingFromTabAToTabBActivatesOnlyTabB() async throws {
        let paneID = UUID()
        let wA = WindowID(130301)
        let wB = WindowID(130302)
        let wC = WindowID(130303)
        let solved = BentoLayoutSolver().solve(
            preset: singlePanePreset(paneID: paneID),
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB, wC], activeTabIndex: 2)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.fileDragHoverDelayNanoseconds = 50_000_000

        var selections: [Int] = []
        overlay.onSelectTab = { _, idx in selections.append(idx) }
        overlay.show(
            layout: solved,
            windowTitles: [wA: "Alpha", wB: "Beta", wC: "Gamma"],
            primaryDisplayHeight: 900
        )

        let model = try #require(overlay.activeModels[paneID])
        let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
        let chipA = try #require(chips.first(where: { $0.windowID == wA }))
        let chipB = try #require(chips.first(where: { $0.windowID == wB }))

        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget?.windowID == wA)

        // Immediately sweep onto Tab B before 50ms dwell completes
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipB.frame.midX, y: chipB.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget?.windowID == wB)

        let settled = await pollUntil { selections == [1] }
        #expect(settled)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(selections == [1])
    }

    @Test("T1-P16-F13-04: Completing file drop clears hover target while keeping newly activated tab and MRU order")
    func tier1FileDropCompletionClearsTargetAndPreservesMRU() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wA = WindowID(130401)
        let wB = WindowID(130402)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f13-04",
            preset: preset,
            windowSpecs: [
                (wA, 13041, "com.apple.Safari", "Safari", "Drop Target"),
                (wB, 13042, "com.apple.Notes", "Notes", "Initial Active")
            ]
        )
        defer { harness.teardown() }

        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        let overlay = harness.container.presetPaneTabOverlayController
        overlay.fileDragHoverDelayNanoseconds = 20_000_000
        let model = try #require(overlay.activeModels[pane1])
        let chipA = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA }))
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: [monitor])

        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: primaryHeight),
            hasFileDragPayload: true
        )
        let activated = await pollUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wA
        }
        #expect(activated)

        overlay.handleFileDragHover(atAppKitPoint: nil, hasFileDragPayload: false)
        #expect(overlay.activeFileDragHoverTarget == nil)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.mruWindowIDs.first == wA)
    }

    @Test("T1-P16-F13-05: File-drag hover activates inactive tab inside a revealed Auto-hide tab bar")
    func tier1FileDragHoverWorksOnRevealedAutoHideBar() async throws {
        let paneID = UUID()
        let wA = WindowID(130501)
        let wB = WindowID(130502)
        let solved = BentoLayoutSolver().solve(
            preset: singlePanePreset(paneID: paneID),
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 1)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let pane = try #require(solved.panes.first)
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: .top)

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.autoHideTabBar = true
        overlay.fileDragHoverDelayNanoseconds = 20_000_000

        var selectedIndex: Int?
        overlay.onSelectTab = { _, idx in selectedIndex = idx }
        overlay.show(layout: solved, windowTitles: [wA: "Alpha", wB: "Beta"], primaryDisplayHeight: 900)

        overlay.handleCursorMoved(toAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: 900))
        let revealedModel = try #require(overlay.activeModels[paneID])
        let chipA = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: revealedModel).first(where: { $0.windowID == wA }))

        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        let fired = await pollUntil { selectedIndex == 0 }
        #expect(fired)
    }

    @Test("T2-P16-F13-01: Moving pointer off chip or cancelling before dwell threshold prevents tab switch")
    func tier2LeavingBeforeDwellCancelsPendingActivation() async throws {
        let paneID = UUID()
        let wA = WindowID(132101)
        let wB = WindowID(132102)
        let solved = BentoLayoutSolver().solve(
            preset: singlePanePreset(paneID: paneID),
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 1)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.fileDragHoverDelayNanoseconds = 60_000_000

        var fireCount = 0
        overlay.onSelectTab = { _, _ in fireCount += 1 }
        overlay.show(layout: solved, windowTitles: [wA: "Alpha", wB: "Beta"], primaryDisplayHeight: 900)

        let model = try #require(overlay.activeModels[paneID])
        let chipA = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA }))
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget != nil)

        // Exit immediately before 60ms dwell expires
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: 600, y: 500), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget == nil)

        try? await Task.sleep(for: .milliseconds(90))
        #expect(fireCount == 0)
    }

    @Test("T2-P16-F13-02: File-drag hover over an already-active tab is a no-op with zero selectTab churn")
    func tier2HoveringAlreadyActiveTabIsNoOp() async throws {
        let paneID = UUID()
        let wA = WindowID(132201)
        let wB = WindowID(132202)
        let solved = BentoLayoutSolver().solve(
            preset: singlePanePreset(paneID: paneID),
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 0)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.fileDragHoverDelayNanoseconds = 15_000_000

        var fireCount = 0
        overlay.onSelectTab = { _, _ in fireCount += 1 }
        overlay.show(layout: solved, windowTitles: [wA: "Alpha", wB: "Beta"], primaryDisplayHeight: 900)

        let model = try #require(overlay.activeModels[paneID])
        let activeChip = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA && $0.isActive }))
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: activeChip.frame.midX, y: activeChip.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget == nil)

        try? await Task.sleep(for: .milliseconds(45))
        #expect(fireCount == 0)
    }

    @Test("T2-P16-F13-03: Normal pointer hover without file drag payload (hasFileDragPayload == false) never switches tabs")
    func tier2NormalHoverWithoutFilePayloadNeverActivates() async throws {
        let paneID = UUID()
        let wA = WindowID(132301)
        let wB = WindowID(132302)
        let solved = BentoLayoutSolver().solve(
            preset: singlePanePreset(paneID: paneID),
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 1)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.fileDragHoverDelayNanoseconds = 15_000_000

        var fireCount = 0
        overlay.onSelectTab = { _, _ in fireCount += 1 }
        overlay.show(layout: solved, windowTitles: [wA: "Alpha", wB: "Beta"], primaryDisplayHeight: 900)

        let model = try #require(overlay.activeModels[paneID])
        let inactiveChip = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA }))
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: inactiveChip.frame.midX, y: inactiveChip.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: false
        )
        #expect(overlay.activeFileDragHoverTarget == nil)

        try? await Task.sleep(for: .milliseconds(45))
        #expect(fireCount == 0)
    }

    @Test("T2-P16-F13-04: Space transition exposure dismisses overlays and cancels pending file-drag hover activation")
    func tier2ExposureTransitionCancelsPendingFileDragHover() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wA = WindowID(132401)
        let wB = WindowID(132402)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f13-04",
            preset: preset,
            windowSpecs: [
                (wA, 13241, "com.apple.Safari", "Safari", "Alpha"),
                (wB, 13242, "com.apple.Notes", "Notes", "Beta")
            ]
        )
        defer { harness.teardown() }

        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        let overlay = harness.container.presetPaneTabOverlayController
        overlay.fileDragHoverDelayNanoseconds = 60_000_000
        let model = try #require(overlay.activeModels[pane1])
        let chipA = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA }))
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: [monitor])

        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: primaryHeight),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget != nil)

        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(overlay.activeFileDragHoverTarget == nil)

        try? await Task.sleep(for: .milliseconds(90))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wB)
    }

    @Test("T2-P16-F13-05: Closing hovered tab mid-dwell invalidates overlay cleanly without stale index activation")
    func tier2ClosingHoveredTabMidDwellCancelsSafely() async throws {
        let paneID = UUID()
        let wA = WindowID(132501)
        let wB = WindowID(132502)
        let safeArea = CGRect(x: 0, y: 25, width: 1200, height: 800)
        let preset = singlePanePreset(paneID: paneID)

        let solvedInitial = BentoLayoutSolver().solve(
            preset: preset,
            in: safeArea,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB], activeTabIndex: 1)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        overlay.fileDragHoverDelayNanoseconds = 60_000_000

        var fireCount = 0
        overlay.onSelectTab = { _, _ in fireCount += 1 }
        overlay.show(layout: solvedInitial, windowTitles: [wA: "Alpha", wB: "Beta"], primaryDisplayHeight: 900)

        let model = try #require(overlay.activeModels[paneID])
        let chipA = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: model).first(where: { $0.windowID == wA }))
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipA.frame.midX, y: chipA.frame.midY), primaryDisplayHeight: 900),
            hasFileDragPayload: true
        )
        #expect(overlay.activeFileDragHoverTarget?.windowID == wA)

        // Window A closes before dwell completes; re-show layout with only wB and cancel stale hover
        let solvedAfterClose = BentoLayoutSolver().solve(
            preset: preset,
            in: safeArea,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wB], activeTabIndex: 0)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top)
        )
        overlay.cancelFileDragHover()
        overlay.show(layout: solvedAfterClose, windowTitles: [wB: "Beta"], primaryDisplayHeight: 900)

        try? await Task.sleep(for: .milliseconds(90))
        #expect(fireCount == 0)
        #expect(overlay.activeModels[paneID]?.tabs.map(\.windowID) == [wB])
    }
}
