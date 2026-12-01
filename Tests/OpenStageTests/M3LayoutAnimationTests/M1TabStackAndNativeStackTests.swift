import AppKit
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Milestone M1 TabStack & NativeStack Features (#1–#14)")
struct M1TabStackAndNativeStackTests {
    @Test("#1 Empty pane placeholder renders independently of activePanels and toggles close button")
    @MainActor
    func emptyPaneFullSizePlaceholder() throws {
        let paneA = UUID()
        let paneB = UUID()
        let preset = BentoPreset(
            name: "Two Panes",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver()
        var states = solver.initialPaneStates(for: preset)
        states[paneA]?.windowIDs = [WindowID(101)]
        let solved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 1200, height: 800),
            gap: 8,
            paneStates: states
        )

        let controller = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.dismiss() }
        controller.showEmptyPaneCloseButton = false
        controller.show(
            layout: solved,
            windowTitles: [WindowID(1): "Tab 1", WindowID(2): "Tab 2"],
            primaryDisplayHeight: 900
        )

        #expect(controller.activePanels.count == 2)
        #expect(controller.emptyPlaceholderPanels.count == 1)
        #expect(controller.emptyPlaceholderPanels[paneB] != nil)
        #expect(controller.emptyPlaceholderPanels[paneA] == nil)
        #expect(controller.emptyPlaceholderModels[paneB]?.showCloseButton == false)
        #expect(controller.activeModels[paneB]?.showEmptyPaneCloseButton == false)
    }

    @Test("#2 TabStackDropZoneResolver resolves join, swap, edge split %, locked rejection, and source close hint")
    @MainActor
    func dualTargetDropZoneResolutionAndOverlay() throws {
        let paneA = UUID()
        let paneB = UUID()
        let paneRect = CGRect(x: 400, y: 50, width: 600, height: 600)
        let solvedPane = BentoSolvedPane(
            id: paneB,
            frame: paneRect,
            tabBarFrame: CGRect(x: 400, y: 50, width: 600, height: 28),
            contentFrame: CGRect(x: 400, y: 78, width: 600, height: 572),
            runtime: BentoPaneRuntimeState(id: paneB, windowIDs: [WindowID(2)]),
            activeWindowID: WindowID(2),
            inactiveWindowIDs: []
        )

        // Center -> Join as Tab
        let joinRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: 700, y: 310),
            in: solvedPane,
            isLockedStructure: false,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(joinRes.highlight == .joinAsTab)
        #expect(joinRes.sourcePaneWillClose == true)

        // Lower dashed zone -> Drop to Swap
        let swapRect = TabStackDropZoneResolver.dashedSwapZoneRect(for: solvedPane.contentFrame)
        let swapRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: swapRect.midX, y: swapRect.midY),
            in: solvedPane,
            isLockedStructure: false,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(swapRes.highlight == .swap)
        #expect(swapRes.sourcePaneWillClose == false)

        // Left edge -> Split %
        let splitRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: 420, y: 300),
            in: solvedPane,
            isLockedStructure: false,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: true,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(splitRes.highlight == .split)
        #expect(splitRes.splitZonePercent == 25)
        #expect(splitRes.sourcePaneWillClose == false)

        // Locked preset rejects split
        let lockedRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: 420, y: 300),
            in: solvedPane,
            isLockedStructure: true,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(lockedRes.highlight == .splitRejectedLocked)

        let dropOverlay = TabStackDropOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        dropOverlay.showDropPreview(for: splitRes, pane: solvedPane, primaryDisplayHeight: 900, language: .english)
        #expect(dropOverlay.activeModel?.resolution.highlight == .split)
        dropOverlay.dismiss()
        #expect(dropOverlay.activeModel == nil)
    }

    @Test("#3 Ghost resize targets carry app/window metadata and BSP divider supports 4-24pt with 3x grab")
    @MainActor
    func ghostTargetMetadataAndDividerThickness() throws {
        let ghost = BSPResizeGhostOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { ghost.dismiss() }
        ghost.showGhostTargets(
            [
                BSPResizeGhostTarget(
                    cgFrame: CGRect(x: 0, y: 25, width: 640, height: 800),
                    label: "Document.swift",
                    appName: "Xcode",
                    bundleIdentifier: "com.apple.dt.Xcode"
                )
            ],
            primaryDisplayHeight: 900
        )
        #expect(ghost.activeModels.count == 1)
        #expect(ghost.activeModels[0].appName == "Xcode")
        #expect(ghost.activeModels[0].bundleIdentifier == "com.apple.dt.Xcode")
        #expect(ghost.activeModels[0].label == "Document.swift")

        let handle = TileSplitHandle(
            splitID: UUID(),
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 0, width: 1000, height: 600),
            dividerFrame: CGRect(x: 498, y: 0, width: 4, height: 600),
            firstFrame: CGRect(x: 0, y: 0, width: 498, height: 600),
            secondFrame: CGRect(x: 502, y: 0, width: 498, height: 600)
        )
        let grab = BSPResizeOverlayController.handlePillCGFrame(for: handle, minThickness: 6.0)
        #expect(grab.width == 18.0)

        let overlay = BSPResizeOverlayController(
            minHandleThickness: 6.0,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }
        overlay.showHandles([handle], primaryDisplayHeight: 900)
        #expect(overlay.activeModels[handle.splitID]?.visibleThickness == 6.0)
    }

    @Test("#4 Reflow as Grid (Cmd+Opt+G) & Raise Floats actions and balanced grid reflow")
    func reflowAsGridAndRaiseFloatsActions() throws {
        #expect(ShortcutAction.allCases.count == 68)
        let preset = ShortcutPreset.builtIn(.openStageDefault)
        let reflowBinding = try #require(preset.binding(for: .reflowAsGrid))
        #expect(reflowBinding.isEnabled)
        #expect(reflowBinding.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_G), modifiers: [.command, .option]))

        var bento = BentoPreset(
            name: "Grid Test",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.25,
                first: .pane(id: UUID(), title: "1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    axis: .horizontal,
                    ratio: 0.33,
                    first: .pane(id: UUID(), title: "2", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .split(
                        axis: .horizontal,
                        ratio: 0.5,
                        first: .pane(id: UUID(), title: "3", pinnedBundleIDs: [], activeTabIndex: 0),
                        second: .pane(id: UUID(), title: "4", pinnedBundleIDs: [], activeTabIndex: 0)
                    )
                )
            )
        )
        let solver = BentoLayoutSolver()
        try solver.reflowAsGrid(in: &bento)
        let states = solver.initialPaneStates(for: bento)
        let solved = solver.solve(preset: bento, in: CGRect(x: 0, y: 0, width: 1000, height: 800), gap: 0, paneStates: states)
        #expect(solved.panes.count == 4)
        for pane in solved.panes {
            #expect(abs(pane.frame.width - 500) <= 1)
            #expect(abs(pane.frame.height - 400) <= 1)
        }
    }

    @Test("#5 MRU tab fallback promotes focused tab and falls back on close/removal + Codable decode")
    func mruTabFallbackAndBackwardCodable() throws {
        var runtime = BentoPaneRuntimeState(
            id: UUID(),
            windowIDs: [WindowID(1), WindowID(2), WindowID(3)],
            activeTabIndex: 0,
            mruWindowIDs: []
        )
        runtime.recordMRUFocus(WindowID(1))
        runtime.recordMRUFocus(WindowID(3))
        runtime.recordMRUFocus(WindowID(2))
        runtime.activeTabIndex = 1 // WindowID(2)
        runtime.removeWindowsWithMRUFallback([WindowID(2)])
        #expect(runtime.activeWindowID == WindowID(3))

        // Legacy JSON missing mruWindowIDs must decode cleanly
        let legacyJSON = """
        {"id":"\(UUID().uuidString)","windowIDs":[10,20],"activeTabIndex":1,"pinnedBundleIDs":[],"launcherState":{"isEmpty":false,"suggestedBundleIDs":[]}}
        """
        let decoded = try JSONDecoder().decode(BentoPaneRuntimeState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.mruWindowIDs == [WindowID(20), WindowID(10)])
        #expect(decoded.windowIDs == [WindowID(10), WindowID(20)])
    }

    @Test("#6 Tab overlay triggers safe Quit App and Option Relaunch App callbacks")
    @MainActor
    func tabContextMenuQuitAndRelaunchCallbacks() {
        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        var events: [(WindowID, Bool)] = []
        controller.onQuitApp = { events.append(($0, $1)) }
        controller.triggerQuitApp(WindowID(42), relaunch: false)
        controller.triggerQuitApp(WindowID(43), relaunch: true)
        #expect(events.count == 2)
        #expect(events[0] == (WindowID(42), false))
        #expect(events[1] == (WindowID(43), true))
    }

    @Test("#7 Helper bundle, subrole, alpha-0 ghost window filtering, and self-hiding PID suppression")
    @MainActor
    func ghostAndHelperWindowFiltering() throws {
        let windowInfoList: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: 10), kCGWindowOwnerPID as String: NSNumber(value: 100), kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 0.0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 500, "Height": 400]],
            [kCGWindowNumber as String: NSNumber(value: 11), kCGWindowOwnerPID as String: NSNumber(value: 100), kCGWindowLayer as String: NSNumber(value: 20), kCGWindowAlpha as String: NSNumber(value: 1.0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 500, "Height": 400]],
            [kCGWindowNumber as String: NSNumber(value: 12), kCGWindowOwnerPID as String: NSNumber(value: 100), kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 1.0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 50, "Height": 40]],
            [kCGWindowNumber as String: NSNumber(value: 13), kCGWindowOwnerPID as String: NSNumber(value: 100), kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: 0.0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 500, "Height": 400]]
        ]
        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: WindowID(10), pid: 100, in: windowInfoList, stashedWindowIDs: [WindowID(13)]) == false)
        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: WindowID(11), pid: 100, in: windowInfoList, stashedWindowIDs: [WindowID(13)]) == false)
        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: WindowID(12), pid: 100, in: windowInfoList, stashedWindowIDs: [WindowID(13)]) == false)
        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: WindowID(13), pid: 100, in: windowInfoList, stashedWindowIDs: [WindowID(13)]) == true)

        #expect(WindowBehaviorRules.isHelperOrBackgroundBundleID("com.apple.Safari.Helper") == true)
        #expect(WindowBehaviorRules.isHelperOrBackgroundBundleID("com.spotify.client.helper.renderer") == true)
        #expect(WindowBehaviorRules.isExcludedSubrole("AXSystemDialog") == true)
    }

    @Test("#8 & #9 4-edge tab bar placement, Icons Only rail, and Auto-hide corner/divider yielding")
    @MainActor
    func fourEdgePlacementAndAutoHideHandleGeometry() throws {
        let paneID = UUID()
        let preset = BentoPreset(
            name: "Single",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: paneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solver = BentoLayoutSolver()
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(1), WindowID(2)])]
        let safe = CGRect(x: 0, y: 25, width: 1200, height: 800)

        let leftIconsOnly = solver.solve(
            preset: preset,
            in: safe,
            gap: 0,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(
                placement: .left,
                displayMode: .iconsOnly,
                iconRailWidth: 42
            )
        )
        #expect(leftIconsOnly.panes[0].tabBarFrame == CGRect(x: 0, y: 25, width: 42, height: 800))
        #expect(leftIconsOnly.panes[0].contentFrame == CGRect(x: 42, y: 25, width: 1158, height: 800))

        let autoHideSolved = solver.solve(
            preset: preset,
            in: safe,
            gap: 0,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        #expect(autoHideSolved.panes[0].contentFrame == safe)

        let handleTop = PresetPaneTabOverlayController.autoHideHandleCGFrame(
            for: autoHideSolved.panes[0],
            placement: .top
        )
        #expect(handleTop.minX >= safe.minX + 76.0)
        #expect(handleTop.maxX <= safe.maxX - 12.0)

        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.dismiss() }
        controller.autoHideTabBar = true
        controller.show(layout: autoHideSolved, primaryDisplayHeight: 900)
        #expect(controller.activePanels.isEmpty)
        #expect(controller.autoHideHandlePanels.count == 1)

        // Cursor in top-left 12pt corner must NOT reveal
        controller.handleCursorMoved(toAppKitPoint: CGPoint(x: 4, y: 900 - 28))
        #expect(controller.revealedAutoHidePaneID == nil)

        // Cursor over divider must NOT reveal
        controller.handleCursorMoved(
            toAppKitPoint: CGPoint(x: handleTop.midX, y: 900 - handleTop.midY),
            isResizingDivider: false,
            dividerFramesCG: [handleTop]
        )
        #expect(controller.revealedAutoHidePaneID == nil)

        // Cursor over handle reveals bar
        controller.handleCursorMoved(
            toAppKitPoint: CGPoint(x: handleTop.midX, y: 900 - handleTop.midY),
            isResizingDivider: false,
            dividerFramesCG: []
        )
        #expect(controller.revealedAutoHidePaneID == paneID)
    }

    @Test("#10 & #11 Layout Style presets + backward-compatible TilingConfigRecord + New Window Placement rules")
    @MainActor
    func layoutStyleAndNewWindowPlacementRules() throws {
        let suiteName = "openstage.m1.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsPreferencesStore(userDefaults: defaults)
        store.applyBentoAppearanceStyle(.comfortable)
        #expect(store.bentoAppearanceStyle == .comfortable)
        #expect(store.bentoPanePadding > 0)
        store.resetBentoAppearanceToDefaults()
        #expect(store.bentoAppearanceStyle == .compact)
        #expect(store.bentoPanePadding == 0)

        // Old TilingConfigRecord JSON without M1 fields decodes safely
        let oldJSON = """
        {"autoBSPEnabled":true,"preferFocusedLeaf":true,"dragToSnapEnabled":true,"dragToTileEnabled":true,"resizeDelta":0.05,"minLeafSize":140,"dividerThickness":12,"snapGap":0,"springAnimationEnabled":true,"springStiffness":340,"springDampingRatio":0.84,"springConvergenceThreshold":0.75,"bentoTabBarHeight":28,"bentoReserveTabBarSpace":true}
        """
        let decoded = try JSONDecoder().decode(TilingConfigRecord.self, from: Data(oldJSON.utf8))
        #expect(decoded.ghostFramePreviewEnabled == true)
        #expect(decoded.nativeStackEnabled == false)
        #expect(decoded.bentoAppearanceStyleRaw == "compact")

        // New window placement rules: ownPane auto-splits
        let paneA = UUID()
        var preset = BentoPreset(
            name: "Single",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: paneA, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solver = BentoLayoutSolver()
        var states = [paneA: BentoPaneRuntimeState(id: paneA, windowIDs: [WindowID(1)])]
        solver.reconcileWindows(
            [(WindowID(1), "com.apple.Safari"), (WindowID(2), "com.apple.Terminal")],
            preset: &preset,
            paneStates: &states,
            retainedWindowIDs: nil,
            activePaneID: paneA,
            newWindowPlacement: .ownPane,
            adjacentDirection: .right,
            solvedPaneFrames: [paneA: CGRect(x: 0, y: 0, width: 1000, height: 800)]
        )
        #expect(preset.rootNode.paneCount == 2)
        #expect(states.values.flatMap(\.windowIDs).contains(WindowID(2)))
    }

    @Test("#12 Per-layout BentoPreset global hotkey routing & backward-compatible decode")
    func perLayoutHotkeyRoutingAndCodable() throws {
        let sample = BentoPresetRecord(
            id: UUID(),
            name: "Legacy",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: UUID(), title: nil, pinnedBundleIDs: [], activeTabIndex: 0),
            canvasBounds: PersistedRect(x: 0, y: 0, width: 1, height: 1)
        )
        let encodedData = try JSONEncoder().encode(sample)
        var jsonObj = try #require(try JSONSerialization.jsonObject(with: encodedData) as? [String: Any])
        jsonObj.removeValue(forKey: "hotkey")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let decodedRecord = try JSONDecoder().decode(BentoPresetRecord.self, from: legacyData)
        #expect(decodedRecord.hotkey == nil)

        let presetID = UUID()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_9), modifiers: [.control, .option])
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.minimal),
            carbonManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(driver: FakeSymbolicHotKeyDriver(), observeAppTermination: false),
            actionDispatcher: RecordingActionDispatcher()
        )
        let activatedPreset = OSAllocatedUnfairLock<UUID?>(initialState: nil)
        router.setBentoPresetHandler { id in
            activatedPreset.withLock { $0 = id }
        }
        router.syncBentoPresetHotkeys([(presetID: presetID, combo: combo)])
        #expect(router.routeComboIncludingBentoPresets(combo) == true)
        #expect(activatedPreset.withLock { $0 } == presetID)
        #expect(router.conflictDescription(for: combo, excluding: nil, excludingPresetID: UUID()) != nil)
        #expect(router.conflictDescription(for: combo, excluding: nil, excludingPresetID: presetID) == nil)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() {
                return true
            }
            try await Task.sleep(for: pollInterval)
        }
        return condition()
    }

    @Test("#13 File-drag hover dwells over inactive TabStack chip and activates it")
    @MainActor
    func fileDragHoverActivatesInactiveTab() async throws {
        let paneID = UUID()
        let bar = CGRect(x: 0, y: 25, width: 600, height: 28)
        let model = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: "Docs",
            cgTabBarFrame: bar,
            appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(bar, primaryDisplayHeight: 900),
            tabs: [
                PresetPaneTabItemModel(windowID: WindowID(1), title: "Tab 1", isActive: true),
                PresetPaneTabItemModel(windowID: WindowID(2), title: "Tab 2", isActive: false)
            ],
            launcherState: EmptyPaneLauncherState(),
            isLockedStructure: false
        )
        let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
        #expect(chips.count == 2)
        let firstChip = chips[0]
        let secondChip = chips[1]

        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.dismiss() }
        controller.fileDragHoverDelayNanoseconds = 40_000_000 // 40ms dwell for deterministic test verification
        let solver = BentoLayoutSolver()
        let preset = BentoPreset(
            name: "Single",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: paneID, title: nil, pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 600, height: 600),
            gap: 0,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(1), WindowID(2)], activeTabIndex: 0)],
            tabBarConfig: BentoTabBarLayoutConfig(tabBarHeight: 28)
        )
        controller.show(
            layout: solved,
            windowTitles: [WindowID(1): "Tab 1", WindowID(2): "Tab 2"],
            primaryDisplayHeight: 900
        )

        var selected: (UUID, Int)?
        controller.onSelectTab = { selected = ($0, $1) }
        let secondChipPt = CGPoint(x: secondChip.frame.midX, y: 900 - secondChip.frame.midY)
        let firstChipPt = CGPoint(x: firstChip.frame.midX, y: 900 - firstChip.frame.midY)

        // (a) Immediate hover schedules target without premature activation before dwell.
        controller.handleFileDragHover(atAppKitPoint: secondChipPt, hasFileDragPayload: true)
        #expect(selected == nil)
        #expect(controller.activeFileDragHoverTarget?.paneID == paneID)
        #expect(controller.activeFileDragHoverTarget?.index == 1)
        #expect(controller.activeFileDragHoverTarget?.windowID == WindowID(2))

        // (b1) Losing drag payload before dwell cancels activation.
        controller.handleFileDragHover(atAppKitPoint: secondChipPt, hasFileDragPayload: false)
        #expect(controller.activeFileDragHoverTarget == nil)
        #expect(selected == nil)
        try await Task.sleep(for: .milliseconds(80))
        await Task.yield()
        #expect(selected == nil)

        // (b2) Moving onto an already-active chip before dwell cancels activation.
        controller.handleFileDragHover(atAppKitPoint: secondChipPt, hasFileDragPayload: true)
        #expect(controller.activeFileDragHoverTarget?.windowID == WindowID(2))
        controller.handleFileDragHover(atAppKitPoint: firstChipPt, hasFileDragPayload: true)
        #expect(controller.activeFileDragHoverTarget == nil)
        #expect(selected == nil)
        try await Task.sleep(for: .milliseconds(80))
        await Task.yield()
        #expect(selected == nil)

        // (c) Continuous hover for the configured dwell deterministically activates the inactive tab.
        controller.handleFileDragHover(atAppKitPoint: secondChipPt, hasFileDragPayload: true)
        controller.handleFileDragHover(atAppKitPoint: secondChipPt, hasFileDragPayload: true)
        #expect(selected == nil)
        let activated = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
            selected != nil
        }
        #expect(activated == true)
        #expect(selected?.0 == paneID && selected?.1 == 1)
        #expect(controller.activeFileDragHoverTarget == nil)
    }

    @Test("#14 NativeStack Split View pair open/resize/even-out/close and display-width fit check")
    func nativeTabSplitPairsLifecycle() throws {
        let controller = NativeTabGroupController()
        let group = try controller.createGroup(
            windowIDs: [WindowID(1), WindowID(2), WindowID(3)],
            frame: CGRect(x: 0, y: 25, width: 1200, height: 800),
            displayStableKey: "MAIN"
        )

        #expect(throws: NativeTabGroupError.splitTooWide(minCombinedWidth: 640, availableWidth: 500)) {
            try controller.openSplitPair(
                leftWindowID: WindowID(1),
                rightWindowID: WindowID(2),
                inGroup: group.id,
                availableWidth: 500,
                minCombinedWidth: 640
            )
        }

        let outcome = try controller.openSplitPair(
            leftWindowID: WindowID(1),
            rightWindowID: WindowID(2),
            inGroup: group.id,
            availableWidth: 1200,
            minCombinedWidth: 640
        )
        let resizedGroup = try controller.resizeSplitPair(pairID: outcome.pair.id, ratio: 0.65, inGroup: group.id)
        let resizedPair = try #require(resizedGroup.splitPairs.first(where: { $0.id == outcome.pair.id }))
        #expect(abs(resizedPair.ratio - 0.65) < 0.001)

        let frames = NativeTabGroupController.resolvedSplitFrames(for: resizedPair, in: resizedGroup.frame)
        #expect(frames.left.width > frames.right.width)

        let evenedGroup = try controller.evenOutSplitPair(pairID: outcome.pair.id, inGroup: group.id)
        let evenedPair = try #require(evenedGroup.splitPairs.first(where: { $0.id == outcome.pair.id }))
        #expect(abs(evenedPair.ratio - 0.5) < 0.001)

        try controller.closeSplitPair(pairID: outcome.pair.id, inGroup: group.id)
        #expect(controller.group(id: group.id)?.splitPairs.isEmpty == true)
        #expect(controller.group(id: group.id)?.windowIDs.count == 3)
    }

    // MARK: - M1 Iteration 2 Regression Tests (Fixes #1-#9)

    @Test("R2-#1: Single-monitor TabbedLayout -> Native restores tabStackHiddenWindowIDs and preserves converted group frames")
    @MainActor
    func singleMonitorTabbedToNativeRestoresHiddenWindowsAndPreservesGroupFrames() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(7001)
        let w2 = WindowID(7002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 700, bundleIdentifier: "com.test.app", localizedName: "TestApp", isRegularActivationPolicy: true, isActive: true)
        ])
        let staleFrame1 = CGRect(x: 100, y: 100, width: 420, height: 320)
        let staleFrame2 = CGRect(x: 600, y: 120, width: 440, height: 340)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 700, title: "Tab 1", frame: staleFrame1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 700, title: "Tab 2", frame: staleFrame2)
        ], for: 700)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: stage1ID, persist: true)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.windowTracker.windows.count == 2)
        #expect(harness.container.stageManager.activeStage?.windows.count == 2)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage1ID)?.id == TabbedLayoutPresetStore.singleFullTabbedPresetID)
        #expect(harness.container.bentoPaneStatesByStageDisplay.values.flatMap(\.values).flatMap(\.windowIDs).count == 2)
        #expect(harness.container.presetPaneTabOverlayController.activeModels.values.map(\.tabs.count) == [2])
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 0.0 || harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2) || harness.container.tabStackHiddenWindowIDs.contains(w1))
        // Ensure savedNativeFramesByStage has stale pre-tabbed frames that must not clobber converted NativeTabGroup frames.
        harness.container.savedNativeFramesByStage[stage1ID] = [w1: staleFrame1, w2: staleFrame2]

        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        let groups = harness.container.nativeTabGroupController.allGroups()
        #expect(groups.count == 1)
        let converted = try #require(groups.first)
        #expect(Set(converted.windowIDs) == Set([w1, w2]))
        #expect(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame == converted.frame)
        #expect(harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 })?.frame == converted.frame)
        #expect(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame != staleFrame1)

        // Also verify nativeStackEnabled == false restores all hidden TabStack windows on single-monitor TabbedLayout -> Native.
        harness.container.preferencesStore.nativeStackEnabled = false
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(!harness.container.tabStackHiddenWindowIDs.isEmpty)
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
    }

    @Test("R2-#2: DragDropCoordinator resolves sourceOverlayPaneID under autoHideTabBar/hideSingleWindowTabBar and dismisses on .cancelled")
    @MainActor
    func dragDropCoordinatorAutoHideAndCancelDismissal() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(7101)
        let w2 = WindowID(7102)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.test.drag", localizedName: "DragApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 710, title: "LeftWin", frame: CGRect(x: 40, y: 60, width: 600, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 710, title: "RightWin", frame: CGRect(x: 1000, y: 60, width: 600, height: 500))
        ], for: 710)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.bentoAutoHideTabBar = true
        harness.container.preferencesStore.bentoHideSingleWindowTabBar = true
        harness.container.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        harness.container.preferencesStore.bentoSwapDropZoneEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: monKey)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualPreset.rootNode.allPaneIDs.first)
        let paneB = try #require(dualPreset.rootNode.allPaneIDs.last)
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Pane 1", windowIDs: [w1], activeTabIndex: 0),
            paneB: BentoPaneRuntimeState(id: paneB, title: "Pane 2", windowIDs: [w2], activeTabIndex: 0)
        ]
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.presetPaneTabOverlayController.activeModels.isEmpty)

        let targetPoint = CGPoint(x: 1440, y: 300) // center of right-half pane on 1920x1080
        let candidate = DraggedWindowCandidate(windowID: w1.rawValue, frame: CGRect(x: 40, y: 60, width: 600, height: 500))
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: targetPoint,
                startLocation: CGPoint(x: 200, y: 100),
                window: candidate,
                modifiers: [],
                edgeProximity: nil
            )
        )

        let dropModel = try #require(harness.container.tabStackDropOverlayController.activeModel)
        #expect(dropModel.resolution.sourcePaneWillClose == true)
        #expect(dropModel.resolution.showSwapZone == true)

        // Cancelling drag must dismiss TabStackDropOverlayController
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .cancelled,
                location: targetPoint,
                startLocation: CGPoint(x: 200, y: 100),
                window: candidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)
    }

    @Test("R2-#3: NativeStack split divider resize uses latched base ratio so cumulative DragGesture deltas do not compound")
    @MainActor
    func nativeSplitDividerResizeDoesNotCompound() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false

        let w1 = WindowID(7201)
        let w2 = WindowID(7202)
        let group = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2],
            frame: CGRect(x: 0, y: 25, width: 1000, height: 700),
            displayStableKey: "disp-main-101"
        )
        let outcome = try harness.container.nativeTabGroupController.openSplitPair(
            leftWindowID: w1,
            rightWindowID: w2,
            inGroup: group.id,
            availableWidth: 1920,
            minCombinedWidth: 640
        )

        // Simulate 3 cumulative DragGesture ticks (+0.01, +0.02, +0.03)
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(group.id, outcome.pair.id, 0.01)
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(group.id, outcome.pair.id, 0.02)
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(group.id, outcome.pair.id, 0.03)
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPairEnded?(group.id, outcome.pair.id)

        let afterFirstDrag = try #require(harness.container.nativeTabGroupController.group(id: group.id)?.splitPairs.first(where: { $0.id == outcome.pair.id }))
        #expect(abs(afterFirstDrag.ratio - 0.53) < 0.001)

        // Second independent drag (+0.02) starts from 0.53 -> 0.55
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPair?(group.id, outcome.pair.id, 0.02)
        harness.container.nativeTabGroupStripOverlayController.onResizeSplitPairEnded?(group.id, outcome.pair.id)
        let afterSecondDrag = try #require(harness.container.nativeTabGroupController.group(id: group.id)?.splitPairs.first(where: { $0.id == outcome.pair.id }))
        #expect(abs(afterSecondDrag.ratio - 0.55) < 0.001)
    }

    @Test("R2-#4: BentoLayoutSolver yields empty tabBarFrame under autoHideTabBar so top-edge Split and Option-Swap are unblocked")
    func autoHideTopEdgeAllowsSplitAndOptionSwap() throws {
        let paneA = UUID()
        let paneB = UUID()
        let preset = BentoPreset(
            name: "Two Panes",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver()
        var states = solver.initialPaneStates(for: preset)
        states[paneA]?.windowIDs = [WindowID(1)]
        states[paneB]?.windowIDs = [WindowID(2)]
        let solved = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 0, width: 1000, height: 600),
            gap: 0,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, autoHideTabBar: true)
        )
        let targetPane = try #require(solved.pane(id: paneB))
        #expect(targetPane.tabBarFrame == .zero)

        let topEdgePoint = CGPoint(x: targetPane.frame.midX, y: targetPane.frame.minY + 4)
        let splitRes = TabStackDropZoneResolver.resolve(
            point: topEdgePoint,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.22,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(splitRes.highlight == .split)

        let optionSwapRes = TabStackDropZoneResolver.resolve(
            point: topEdgePoint,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: paneA,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.22,
            swapDropZoneEnabled: true,
            optionPressed: true
        )
        #expect(optionSwapRes.highlight == .swap)
    }

    @Test("R2-#5: NativeTabGroupController.activateTab applies resolved split frame and init(initialGroups:) preserves splitPairs")
    func nativeActivateTabPreservesSplitFrameAndInitPreservesSplitPairs() async throws {
        let controller = NativeTabGroupController()
        let applier = GatedWindowFrameApplier()
        let groupFrame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let w1 = WindowID(7301)
        let w2 = WindowID(7302)
        let w3 = WindowID(7303)
        let group = try controller.createGroup(
            windowIDs: [w1, w2, w3],
            frame: groupFrame,
            displayStableKey: "MAIN",
            activeWindowID: w1
        )
        let outcome = try controller.openSplitPair(
            leftWindowID: w1,
            rightWindowID: w2,
            inGroup: group.id,
            availableWidth: 1000,
            minCombinedWidth: 640
        )
        let resized = try controller.resizeSplitPair(pairID: outcome.pair.id, ratio: 0.6, inGroup: group.id)
        let pair = try #require(resized.splitPairs.first)
        let expectedSplit = NativeTabGroupController.resolvedSplitFrames(for: pair, in: groupFrame)

        _ = try await controller.activateTab(w2, inGroup: group.id, using: applier)
        #expect(applier.latestFramesByWindow[w2] == expectedSplit.right)
        #expect(applier.latestFramesByWindow[w1] == expectedSplit.left)
        #expect(applier.focusedWindows.last == w2)

        // Unpaired tab w3 still gets full groupFrame
        _ = try await controller.activateTab(w3, inGroup: group.id, using: applier)
        #expect(applier.latestFramesByWindow[w3] == groupFrame)

        // init(initialGroups:) preserves splitPairs
        let restored = NativeTabGroupController(initialGroups: [resized])
        let restoredGroup = try #require(restored.group(id: group.id))
        #expect(restoredGroup.splitPairs == resized.splitPairs)
    }

    @Test("R2-#6: StageManager.recordApplicationSelfHidden suppresses repeat self-hiders and LayoutOrchestrator installs hide observer")
    @MainActor
    func selfHidingSuppressionAndObserverWiring() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()
        harness.container.installWorkspaceAppObservers()
        #expect(harness.container.appHideObserver != nil)

        let pid: pid_t = 99123
        let manager = harness.container.stageManager
        manager.isPIDHiddenByOpenStageOverride = { $0 == pid }
        #expect(manager.shouldAutoUnhideDuringSwitch(pid: pid) == true)

        manager.recordOpenStageUnhide(pid: pid, uptime: 100.0)
        manager.recordApplicationSelfHidden(pid: pid, uptime: 100.4)
        #expect(manager.shouldAutoUnhideDuringSwitch(pid: pid) == true)

        manager.recordApplicationSelfHidden(pid: pid, uptime: 101.2)
        #expect(manager.selfHidingSuppressedPIDs.contains(pid))
        #expect(manager.shouldAutoUnhideDuringSwitch(pid: pid) == false)

        manager.clearSelfHidingSuppression(pid: pid)
        #expect(manager.shouldAutoUnhideDuringSwitch(pid: pid) == true)
    }

    @Test("R2-#7: Post-mutation handlePresetMergeDrop preserves bottom tabBarConfig framing")
    @MainActor
    func postMutationSolveUsesTabBarConfig() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 775),
                primaryDisplayHeight: 800,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(7401)
        let w2 = WindowID(7402)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 740, bundleIdentifier: "com.test.tab", localizedName: "TabApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 740, title: "W1", frame: CGRect(x: 20, y: 50, width: 500, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 740, title: "W2", frame: CGRect(x: 640, y: 50, width: 500, height: 500))
        ], for: 740)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.bentoTabBarPlacement = .bottom
        harness.container.preferencesStore.bentoTabBarPadding = 6
        harness.container.preferencesStore.bentoReserveTabBarSpace = true
        harness.container.preferencesStore.bentoAutoHideTabBar = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let models = Array(harness.container.presetPaneTabOverlayController.activeModels.values)
        #expect(models.count == 2)
        let sourcePane = try #require(models.first(where: { $0.tabs.contains(where: { $0.windowID == w1 }) }))
        let targetPane = try #require(models.first(where: { $0.tabs.contains(where: { $0.windowID == w2 }) }))

        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: sourcePane.paneID, targetPaneID: targetPane.paneID)
        let appliedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame)
        // Bottom tab bar leaves content top edge flush with safeArea.minY (25pt menu bar) and bottom inset by tabBarHeight + padding
        #expect(abs(appliedFrame.minY - 25.0) <= 1.0)
        #expect(appliedFrame.maxY < 775.0)
    }

    @Test("R2-#8: HotkeyRouter normalizes .function arrow conflicts, detects duplicate Bento preset combos, and syncs on deleteBentoPreset")
    @MainActor
    func hotkeyRouterFunctionFlagAndDuplicatePresetSync() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let router = harness.container.hotkeyRouter
        let arrowRightNoFn = ShortcutKeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: [.option])
        let arrowRightWithFn = ShortcutKeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: [.option, .function])
        router.bind(arrowRightNoFn, to: .nextStage)
        #expect(router.conflictDescription(for: arrowRightWithFn) != nil)

        let presetA = UUID()
        let presetB = UUID()
        let sharedCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_8), modifiers: [.control, .option])
        router.syncBentoPresetHotkeys([
            (presetID: presetA, combo: sharedCombo),
            (presetID: presetB, combo: sharedCombo)
        ])
        #expect(router.conflictDescription(for: sharedCombo, excluding: nil, excludingPresetID: presetB) != nil)
        #expect(router.conflictDescription(for: sharedCombo, excluding: nil, excludingPresetID: presetA) != nil)

        // Delete preset via SettingsViewModel must resync hotkeyRouter
        let vm = harness.container.settingsViewModel
        vm.createCustomBentoPreset(name: "Temp Hotkey Layout")
        let created = try #require(harness.container.tabbedPresetStore.allPresets().first(where: { $0.name == "Temp Hotkey Layout" }))
        let tempCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_F17), modifiers: [.control, .option])
        vm.updateBentoPresetHotkey(tempCombo, presetID: created.id)
        #expect(router.conflictDescription(for: tempCombo, excluding: nil, excludingPresetID: UUID()) != nil)

        vm.deleteBentoPreset(id: created.id)
        #expect(router.conflictDescription(for: tempCombo, excluding: nil, excludingPresetID: UUID()) == nil)
    }

    @Test("R2-#9: tabBarPadding insets tabBarFrame, emptyPlaceholderPanels order behind tab strips, and TilingConfigRecord clamps decoded bounds")
    @MainActor
    func minorPolishTabBarPaddingPlaceholderZOrderAndTilingDecodeClamp() throws {
        let paneA = UUID()
        let paneB = UUID()
        let preset = BentoPreset(
            name: "Two",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: paneA, title: "A", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: paneB, title: "B", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        var states = solver.initialPaneStates(for: preset)
        states[paneA]?.windowIDs = [WindowID(1)]
        let solvedPadded = solver.solve(
            preset: preset,
            in: CGRect(x: 0, y: 0, width: 1000, height: 600),
            gap: 0,
            paneStates: states,
            tabBarConfig: BentoTabBarLayoutConfig(placement: .top, tabBarHeight: 28, reserveTabBarSpace: true, tabBarPadding: 8)
        )
        let pA = try #require(solvedPadded.pane(id: paneA))
        #expect(pA.tabBarFrame.width == pA.frame.width)
        #expect(pA.contentFrame.minY == pA.frame.minY + 36)

        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.dismiss() }
        controller.show(layout: solvedPadded, primaryDisplayHeight: 900)
        let activeLevel = try #require(controller.activePanels[paneA]?.level.rawValue)
        let placeholderLevel = try #require(controller.emptyPlaceholderPanels[paneB]?.level.rawValue)
        #expect(placeholderLevel < activeLevel)

        let extremeJSON = """
        {"resizeDelta":99.0,"minLeafSize":-10,"dividerThickness":1,"snapGap":-5,"bentoTabBarHeight":4,"bentoSplitDropZoneFraction":0.95,"bentoPanePadding":-4,"bentoTabBarPadding":-2,"bentoPaneOpacity":5.0,"bentoTabBarOpacity":-1.0,"bentoTabBarWidth":999,"bentoIconRailWidth":10,"nativeStackHoverDelay":99.0}
        """
        let decoded = try JSONDecoder().decode(TilingConfigRecord.self, from: Data(extremeJSON.utf8))
        #expect(decoded.resizeDelta == 0.25)
        #expect(decoded.minLeafSize == 0)
        #expect(decoded.dividerThickness == 4)
        #expect(decoded.snapGap == 0)
        #expect(decoded.bentoTabBarHeight == 18)
        #expect(decoded.bentoSplitDropZoneFraction == 0.40)
        #expect(decoded.bentoPanePadding == 0)
        #expect(decoded.bentoTabBarPadding == 0)
        #expect(decoded.bentoPaneOpacity == 1.0)
        #expect(decoded.bentoTabBarOpacity == 0.1)
        #expect(decoded.bentoTabBarWidth == 320)
        #expect(decoded.bentoIconRailWidth == 32)
        #expect(decoded.nativeStackHoverDelay == 3.0)
    }

    // MARK: - M1 Iteration 3 Regression Tests (R3-#1 to R3-#4)

    @Test("R3-#1: handlePresetMergeDrop syncs tabStackHiddenWindowIDs and window alphas for MRU-fallback and outgoing tabs")
    @MainActor
    func handlePresetMergeDropSyncsTabStackVisibility() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(9501)
        let w2 = WindowID(9502)
        let w3 = WindowID(9503)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 950, bundleIdentifier: "com.test.mergevis", localizedName: "MergeVisApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 950, title: "W1", frame: CGRect(x: 40, y: 60, width: 600, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 950, title: "W2", frame: CGRect(x: 50, y: 70, width: 600, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 950, title: "W3", frame: CGRect(x: 1050, y: 60, width: 600, height: 500))
        ], for: 950)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: monKey)
        let preset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneIDs = preset.rootNode.allPaneIDs
        #expect(paneIDs.count == 2)
        let sourceRealPaneID = paneIDs[0]
        let targetRealPaneID = paneIDs[1]

        // Arrange source pane = [w1 (active), w2 (inactive, alpha=0.0)], target pane = [w3 (active, alpha=1.0)]
        var sourceState = BentoPaneRuntimeState(id: sourceRealPaneID, title: "Left", windowIDs: [w1, w2], activeTabIndex: 1)
        sourceState.recordMRUFocus(w2)
        sourceState.recordMRUFocus(w1)
        sourceState.activeTabIndex = 0
        sourceState.syncLauncherState()
        var targetState = BentoPaneRuntimeState(id: targetRealPaneID, title: "Right", windowIDs: [w3], activeTabIndex: 0)
        targetState.recordMRUFocus(w3)
        targetState.syncLauncherState()
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = [
            sourceRealPaneID: sourceState,
            targetRealPaneID: targetState
        ]
        harness.container.syncTabStackInactiveVisibility(activeWindows: [w1, w3], inactiveWindows: [w2])
        harness.container.refreshActiveOverlaysFromStoredState()

        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 0.0)
        #expect((harness.skyLightBridge.snapshot().windowAlphas[w3] ?? 1.0) == 1.0)
        #expect(harness.container.tabStackHiddenWindowIDs == Set([w2]))

        let sourceOverlayID = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w1))
        let targetOverlayID = try #require(harness.container.presetPaneTabOverlayController.paneID(containingWindowID: w3))

        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: sourceOverlayID, targetPaneID: targetOverlayID)

        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w3] == 0.0)
        #expect(harness.container.tabStackHiddenWindowIDs == Set([w3]))
    }

    @Test("R3-#2: NativeSplitDividerView screen-space drag moves ratio cleanly to 0.60 across +100pt on 1000pt group")
    @MainActor
    func nativeSplitDividerScreenSpaceDragReachesExactRatio() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }
        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false

        let w1 = WindowID(9601)
        let w2 = WindowID(9602)
        let group = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2],
            frame: CGRect(x: 0, y: 25, width: 1000, height: 700),
            displayStableKey: "disp-main-101"
        )
        let outcome = try harness.container.nativeTabGroupController.openSplitPair(
            leftWindowID: w1,
            rightWindowID: w2,
            inGroup: group.id,
            availableWidth: 1920,
            minCombinedWidth: 640
        )
        harness.container.refreshNativeTabGroupStrips()

        let divPanel = try #require(harness.container.nativeTabGroupStripOverlayController.splitDividerPanels[outcome.pair.id])
        divPanel.alphaValue = 0.01
        divPanel.orderFrontRegardless()
        let startScreenX = divPanel.frame.midX
        let screenY = divPanel.frame.midY

        let downEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: CGPoint(x: startScreenX - divPanel.frame.origin.x, y: screenY - divPanel.frame.origin.y),
            modifierFlags: [],
            timestamp: 1.0,
            windowNumber: divPanel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ))
        divPanel.sendEvent(downEvent)

        for step in 1...10 {
            let currentScreenX = startScreenX + CGFloat(step * 10)
            let dragEvent = try #require(NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: CGPoint(x: currentScreenX - divPanel.frame.origin.x, y: screenY - divPanel.frame.origin.y),
                modifierFlags: [],
                timestamp: 1.0 + Double(step) * 0.016,
                windowNumber: divPanel.windowNumber,
                context: nil,
                eventNumber: step + 1,
                clickCount: 1,
                pressure: 1.0
            ))
            divPanel.sendEvent(dragEvent)
        }

        let endScreenX = startScreenX + 100.0
        let upEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: CGPoint(x: endScreenX - divPanel.frame.origin.x, y: screenY - divPanel.frame.origin.y),
            modifierFlags: [],
            timestamp: 1.2,
            windowNumber: divPanel.windowNumber,
            context: nil,
            eventNumber: 12,
            clickCount: 1,
            pressure: 0.0
        ))
        divPanel.sendEvent(upEvent)

        let finalPair = try #require(
            harness.container.nativeTabGroupController.group(id: group.id)?.splitPairs.first(where: { $0.id == outcome.pair.id })
        )
        #expect(abs(finalPair.ratio - 0.60) <= 0.01)
    }

    @Test("R3-#3: Native -> BentoBox transition dissolves stage NativeTabGroups and dismisses strip panels")
    @MainActor
    func nativeToBentoBoxClearsNativeTabGroupsAndStrips() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(9701)
        let w2 = WindowID(9702)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 970, bundleIdentifier: "com.test.bento", localizedName: "BentoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 970, title: "B1", frame: CGRect(x: 100, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 970, title: "B2", frame: CGRect(x: 100, y: 60, width: 700, height: 500))
        ], for: 970)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        let monKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        _ = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2],
            frame: CGRect(x: 100, y: 60, width: 700, height: 500),
            displayStableKey: monKey,
            activeWindowID: w1
        )
        harness.container.refreshNativeTabGroupStrips()

        #expect(harness.container.nativeTabGroupController.allGroups().count == 1)
        #expect(!harness.container.nativeTabGroupStripOverlayController.activePanels.isEmpty)

        await harness.container.dispatchShortcutAction(.setModeBentoBox)

        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels.isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)
    }

    @Test("R3-#4: activateTabbedPaneForWindowIfNeeded ignores inactive stages when hiding cross-stage shared window")
    @MainActor
    func activateTabbedPaneIgnoresInactiveStageSharedWindows() async throws {
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let harness = M8AppTestHarness(displays: singleDisplay)
        defer { harness.cleanup() }

        let w1 = WindowID(9801)
        let w2 = WindowID(9802)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 980, bundleIdentifier: "com.test.shared", localizedName: "SharedApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 980, title: "SharedWin", frame: CGRect(x: 50, y: 50, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 980, title: "Stage1Win", frame: CGRect(x: 80, y: 80, width: 700, height: 500))
        ], for: 980)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: stage1ID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let monKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let stage1SDKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: monKey)
        let stage1PaneID = try #require(harness.container.bentoPaneStatesByStageDisplay[stage1SDKey]?.keys.first)
        var s1Pane = BentoPaneRuntimeState(id: stage1PaneID, title: "Main", windowIDs: [w1, w2], activeTabIndex: 0)
        s1Pane.recordMRUFocus(w2)
        s1Pane.recordMRUFocus(w1)
        s1Pane.activeTabIndex = 0
        s1Pane.syncLauncherState()
        harness.container.bentoPaneStatesByStageDisplay[stage1SDKey] = [stage1PaneID: s1Pane]
        harness.container.syncTabStackInactiveVisibility(activeWindows: [w1], inactiveWindows: [w2])

        // Create inactive Stage 2 that also has w1 active in its own TabbedLayout pane
        let stage2 = try await harness.container.stageManager.createStage(
            name: "Inactive Stage 2",
            mode: .tabbedLayout,
            primaryDisplayKey: monKey,
            switchToNewStage: false
        )
        let stage2SDKey = AppContainer.StageDisplayKey(stageID: stage2.id, displayKey: monKey)
        let stage2PaneID = UUID()
        var s2Pane = BentoPaneRuntimeState(id: stage2PaneID, title: "S2", windowIDs: [w1], activeTabIndex: 0)
        s2Pane.recordMRUFocus(w1)
        s2Pane.syncLauncherState()
        harness.container.bentoPaneStatesByStageDisplay[stage2SDKey] = [stage2PaneID: s2Pane]

        // Activating w2 on active Stage 1 must still hide w1 even though inactive Stage 2 lists w1 as active
        harness.container.activateTabbedPaneForWindowIfNeeded(windowID: w2, stageID: stage1ID)

        #expect(harness.skyLightBridge.snapshot().windowAlphas[w2] == 1.0)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[w1] == 0.0)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w1))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w2))
    }

    // MARK: - M1 Iteration 4 Regression Tests (R4-#1 to R4-#4)

    @Test("R4-#1: Per-display override .native -> .bentoBox dissolves target NativeTabGroup without clobbering other display")
    @MainActor
    func perDisplayOverrideNativeToBentoDissolvesOnlyTargetDisplay() async throws {
        let dualDisplays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "External Display",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = M8AppTestHarness(displays: dualDisplays)
        defer { harness.cleanup() }

        let w1 = WindowID(9901)
        let w2 = WindowID(9902)
        let w3 = WindowID(9903)
        let w4 = WindowID(9904)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 990, bundleIdentifier: "com.test.overridebento", localizedName: "OverrideBentoApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 990, title: "M1", frame: CGRect(x: 80, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 990, title: "M2", frame: CGRect(x: 80, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 990, title: "E1", frame: CGRect(x: 2000, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w4, pid: 990, title: "E2", frame: CGRect(x: 2000, y: 60, width: 700, height: 500))
        ], for: 990)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w4, toStageID: stage1ID)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainKey = try #require(monitors.first(where: \.isMain)?.stableKey)
        let extKey = try #require(monitors.first(where: { !$0.isMain })?.stableKey)

        let mainGroup = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2],
            frame: CGRect(x: 80, y: 60, width: 700, height: 500),
            displayStableKey: mainKey,
            activeWindowID: w1
        )
        let extGroup = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w3, w4],
            frame: CGRect(x: 2000, y: 60, width: 700, height: 500),
            displayStableKey: extKey,
            activeWindowID: w3
        )
        harness.container.refreshNativeTabGroupStrips()
        #expect(harness.container.nativeTabGroupController.allGroups().count == 2)
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels.count == 2)

        // Override Main display to .bentoBox while External stays .native
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: mainKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: mainKey)

        #expect(harness.container.nativeTabGroupController.group(id: mainGroup.id) == nil)
        let remainingExtGroup = try #require(harness.container.nativeTabGroupController.group(id: extGroup.id))
        #expect(remainingExtGroup.windowIDs == [w3, w4])
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels[extGroup.id] != nil)
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels[mainGroup.id] == nil)

        // Now override External display to .bentoBox too -> all NativeTabGroups & strips cleared
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: extKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: extKey)

        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels.isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)
    }

    @Test("R4-#2: Multi-display per-display override .native -> .tabbedLayout converts or dissolves only target display")
    @MainActor
    func perDisplayOverrideNativeToTabbedLayoutScopesToTargetDisplay() async throws {
        let dualDisplays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "External Display",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = M8AppTestHarness(displays: dualDisplays)
        defer { harness.cleanup() }

        let w1 = WindowID(9911)
        let w2 = WindowID(9912)
        let w3 = WindowID(9913)
        let w4 = WindowID(9914)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 991, bundleIdentifier: "com.test.overridetab", localizedName: "OverrideTabApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 991, title: "M1", frame: CGRect(x: 80, y: 60, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 991, title: "M2", frame: CGRect(x: 80, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w3, pid: 991, title: "E1", frame: CGRect(x: 2000, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: w4, pid: 991, title: "E2", frame: CGRect(x: 2000, y: 60, width: 700, height: 500))
        ], for: 991)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w4, toStageID: stage1ID)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainKey = try #require(monitors.first(where: \.isMain)?.stableKey)
        let extKey = try #require(monitors.first(where: { !$0.isMain })?.stableKey)

        let mainGroup = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w1, w2],
            frame: CGRect(x: 80, y: 60, width: 700, height: 500),
            displayStableKey: mainKey,
            activeWindowID: w1
        )
        let extGroup = try harness.container.nativeTabGroupController.createGroup(
            windowIDs: [w3, w4],
            frame: CGRect(x: 2000, y: 60, width: 700, height: 500),
            displayStableKey: extKey,
            activeWindowID: w3
        )
        harness.container.refreshNativeTabGroupStrips()

        // 1. With nativeStackEnabled = true, overriding Main to .tabbedLayout converts Main's group to a TabStack pane and preserves External's NativeTabGroup
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: mainKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: mainKey)

        #expect(harness.container.nativeTabGroupController.group(id: mainGroup.id) == nil)
        #expect(harness.container.nativeTabGroupController.group(id: extGroup.id)?.windowIDs == [w3, w4])
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels[extGroup.id] != nil)
        let mainSDKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mainKey)
        let mainPaneStates = try #require(harness.container.bentoPaneStatesByStageDisplay[mainSDKey])
        let mergedPane = mainPaneStates.values.first(where: { $0.windowIDs.contains(w1) && $0.windowIDs.contains(w2) })
        #expect(mergedPane != nil)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w2))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w3))
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(w4))

        // 2. With nativeStackEnabled = false, overriding External to .tabbedLayout dissolves External's group cleanly
        harness.container.preferencesStore.nativeStackEnabled = false
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: extKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: extKey)

        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.activePanels.isEmpty)
    }

    @Test("R4-#3: Per-display override .tabbedLayout -> .native converts to NativeTabGroup when enabled and restores hidden windows")
    @MainActor
    func perDisplayOverrideTabbedLayoutToNativeConvertsAndRestoresHiddenWindows() async throws {
        let dualDisplays = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "External Display",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        let harness = M8AppTestHarness(displays: dualDisplays)
        defer { harness.cleanup() }

        let w1 = WindowID(9921)
        let w2 = WindowID(9922)
        let w3 = WindowID(9923)
        let w4 = WindowID(9924)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 992, bundleIdentifier: "com.test.overridenative", localizedName: "OverrideNativeApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 992, title: "M1", frame: CGRect(x: 60, y: 60, width: 650, height: 480), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: 992, title: "M2", frame: CGRect(x: 120, y: 90, width: 650, height: 480)),
            AXWindowSnapshot(windowID: w3, pid: 992, title: "E1", frame: CGRect(x: 1980, y: 60, width: 650, height: 480)),
            AXWindowSnapshot(windowID: w4, pid: 992, title: "E2", frame: CGRect(x: 2040, y: 90, width: 650, height: 480))
        ], for: 992)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.nativeStackEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w3, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w4, toStageID: stage1ID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID, to: stage1ID, persist: true)

        let monitors = harness.container.monitorManager.connectedMonitors()
        let mainKey = try #require(monitors.first(where: \.isMain)?.stableKey)
        let extKey = try #require(monitors.first(where: { !$0.isMain })?.stableKey)

        // Override both displays to .tabbedLayout -> both have multi-tab panes and hidden inactive tabs
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: mainKey)
        harness.container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: extKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: mainKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: extKey)

        let mainSDKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mainKey)
        let extSDKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: extKey)
        let mainPaneBefore = try #require(harness.container.bentoPaneStatesByStageDisplay[mainSDKey]?.values.first)
        let extPaneBefore = try #require(harness.container.bentoPaneStatesByStageDisplay[extSDKey]?.values.first)
        let mainInactive = try #require(mainPaneBefore.windowIDs.first(where: { $0 != mainPaneBefore.activeWindowID }))
        let extInactive = try #require(extPaneBefore.windowIDs.first(where: { $0 != extPaneBefore.activeWindowID }))
        #expect(harness.container.tabStackHiddenWindowIDs.contains(mainInactive))
        #expect(harness.container.tabStackHiddenWindowIDs.contains(extInactive))

        // Return Main display override to .native -> converts Main's TabStack pane to NativeTabGroup and un-hides mainInactive, while External stays .tabbedLayout
        harness.container.windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: mainKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: mainKey)

        #expect(harness.container.bentoPaneStatesByStageDisplay[mainSDKey] == nil)
        #expect(harness.container.bentoPaneStatesByStageDisplay[extSDKey] != nil)
        let convertedGroups = harness.container.nativeTabGroupController.allGroups()
        #expect(convertedGroups.count == 1)
        #expect(convertedGroups[0].displayStableKey == mainKey)
        #expect(Set(convertedGroups[0].windowIDs) == Set([w1, w2]))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[mainInactive] == 1.0)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(mainInactive))
        #expect(harness.container.tabStackHiddenWindowIDs.contains(extInactive))

        // Return External display override to .native with nativeStackEnabled = false -> all displays native, restores remaining hidden windows & dismisses TabStack overlays
        harness.container.preferencesStore.nativeStackEnabled = false
        harness.container.windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: extKey)
        await harness.container.handleDisplayModeOverrideChanged(displayKey: extKey)

        #expect(harness.container.bentoPaneStatesByStageDisplay[extSDKey] == nil)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[extInactive] == 1.0)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
    }

    @Test("R4-#4: PresetPaneTabOverlay resolveStripFrame avoids double top inset and tabChipCGFrames honors padding & iconsOnly")
    @MainActor
    func resolveStripFrameAndTabChipCGFramesAlignment() {
        let paneID = UUID()
        let autoHidePane = BentoSolvedPane(
            id: paneID,
            frame: CGRect(x: 100, y: 25, width: 800, height: 600),
            tabBarFrame: .zero,
            contentFrame: CGRect(x: 100, y: 25, width: 800, height: 600),
            runtime: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(1), WindowID(2)]),
            activeWindowID: WindowID(1),
            inactiveWindowIDs: [WindowID(2)]
        )
        let style = BentoTabBarVisualStyle(tabHeight: 30, tabBarPadding: 10)
        let topStrip = PresetPaneTabOverlayController.resolveStripFrame(
            for: autoHidePane,
            placement: .top,
            displayMode: .iconAndTitle,
            visualStyle: style
        )
        // Must NOT add extra 76pt trafficLightInset because horizontalBarBody renders trafficLightCluster inside the strip
        #expect(topStrip == CGRect(x: 110, y: 35, width: 780, height: 30))

        // Top bar with tabBarPadding = 12 -> horizontalInset = 8 + 12 = 20
        let paddedTopBar = CGRect(x: 0, y: 25, width: 600, height: 28)
        let paddedModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: paddedTopBar,
            appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(paddedTopBar, primaryDisplayHeight: 900),
            tabs: [
                PresetPaneTabItemModel(windowID: WindowID(1), title: "Tab 1", isActive: true),
                PresetPaneTabItemModel(windowID: WindowID(2), title: "Tab 2", isActive: false)
            ],
            launcherState: EmptyPaneLauncherState(),
            isLockedStructure: false,
            placement: .top,
            displayMode: .iconAndTitle,
            visualStyle: BentoTabBarVisualStyle(tabBarPadding: 12)
        )
        let paddedChips = PresetPaneTabOverlayController.tabChipCGFrames(for: paddedModel)
        #expect(paddedChips.count == 2)
        // horizontalInset = 20, innerWidth = 560, headerReserve = 92 -> left-aligned chip[0] starts at x = 112,
        // chip[1] follows 4pt spacing without stretching across empty Color.clear spacer to x = 580.
        #expect(abs(paddedChips[0].frame.minX - 112.0) < 0.01)
        #expect(abs(paddedChips[1].frame.minX - (paddedChips[0].frame.maxX + 4.0)) < 0.01)
        #expect(paddedChips[1].frame.maxX < 580.0)
        #expect(paddedTopBar.contains(paddedChips[0].frame))
        #expect(paddedTopBar.contains(paddedChips[1].frame))

        // Left rail in .iconsOnly mode -> two-row header + 28x28 icon chips
        let leftRail = CGRect(x: 0, y: 25, width: 42, height: 500)
        let iconsModel = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: leftRail,
            appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(leftRail, primaryDisplayHeight: 900),
            tabs: [
                PresetPaneTabItemModel(windowID: WindowID(1), title: "Tab 1", isActive: true),
                PresetPaneTabItemModel(windowID: WindowID(2), title: "Tab 2", isActive: false)
            ],
            launcherState: EmptyPaneLauncherState(),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly,
            visualStyle: .default
        )
        let iconChips = PresetPaneTabOverlayController.tabChipCGFrames(for: iconsModel)
        #expect(iconChips.count == 2)
        #expect(iconChips[0].frame.width == 28)
        #expect(iconChips[0].frame.height == 28)
        #expect(iconChips[0].frame.minY >= leftRail.minY + 52)
        #expect(iconChips[1].frame.minY >= iconChips[0].frame.maxY)
    }

    // MARK: - M1 Iteration 5 Regression Tests (R5-#1..R5-#3)

    @Test("R5-#1: Auto-hide pointer transit from edge handle to padded strip keeps revealedAutoHidePaneID active without cross-axis leak")
    @MainActor
    func autoHidePointerTransitAcrossPaddingHasNoDeadZone() throws {
        let paneID = UUID()
        let paneFrame = CGRect(x: 100, y: 25, width: 800, height: 600)
        let displayHeight: CGFloat = 900
        let preset = BentoPreset(
            name: "Single",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: paneID, title: nil, pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solver = BentoLayoutSolver()
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(1), WindowID(2)], activeTabIndex: 0)]

        let cases: [(placement: PresetTabBarPlacement, padding: CGFloat, transitPoints: (CGRect, CGRect) -> [CGPoint], leakPoint: (CGRect, CGRect) -> CGPoint)] = [
            (
                .left,
                12,
                { handle, bar in
                    [
                        CGPoint(x: handle.midX, y: handle.midY),
                        CGPoint(x: handle.maxX + 2.5, y: handle.midY),
                        CGPoint(x: bar.minX - 1.0, y: handle.midY),
                        CGPoint(x: bar.minX + 10.0, y: handle.midY)
                    ]
                },
                { handle, _ in CGPoint(x: handle.midX, y: paneFrame.minY + 40) }
            ),
            (
                .right,
                12,
                { handle, bar in
                    [
                        CGPoint(x: handle.midX, y: handle.midY),
                        CGPoint(x: handle.minX - 2.5, y: handle.midY),
                        CGPoint(x: bar.maxX + 1.0, y: handle.midY),
                        CGPoint(x: bar.maxX - 10.0, y: handle.midY)
                    ]
                },
                { handle, _ in CGPoint(x: handle.midX, y: paneFrame.minY + 40) }
            ),
            (
                .top,
                24,
                { handle, bar in
                    [
                        CGPoint(x: handle.midX, y: handle.midY),
                        CGPoint(x: handle.midX, y: handle.maxY + 6.0),
                        CGPoint(x: handle.midX, y: bar.minY - 2.0),
                        CGPoint(x: handle.midX, y: bar.midY)
                    ]
                },
                { _, _ in CGPoint(x: paneFrame.minX + 35, y: paneFrame.minY + 2) }
            ),
            (
                .bottom,
                24,
                { handle, bar in
                    [
                        CGPoint(x: handle.midX, y: handle.midY),
                        CGPoint(x: handle.midX, y: handle.minY - 6.0),
                        CGPoint(x: handle.midX, y: bar.maxY + 2.0),
                        CGPoint(x: handle.midX, y: bar.midY)
                    ]
                },
                { _, _ in CGPoint(x: paneFrame.minX + 35, y: paneFrame.maxY - 2) }
            )
        ]

        for testCase in cases {
            let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            defer { controller.dismiss() }
            controller.autoHideTabBar = true
            controller.tabBarPlacement = testCase.placement
            controller.visualStyle = BentoTabBarVisualStyle(tabHeight: 28, tabBarPadding: testCase.padding)

            let solved = solver.solve(
                preset: preset,
                in: paneFrame,
                gap: 0,
                paneStates: states,
                tabBarConfig: BentoTabBarLayoutConfig(placement: testCase.placement, tabBarHeight: 28, autoHideTabBar: true)
            )
            controller.show(layout: solved, primaryDisplayHeight: displayHeight)

            let handle = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: solved.panes[0], placement: testCase.placement)
            let expectedBar = PresetPaneTabOverlayController.resolveStripFrame(
                for: solved.panes[0],
                placement: testCase.placement,
                displayMode: .iconAndTitle,
                visualStyle: controller.visualStyle
            )

            for cgPt in testCase.transitPoints(handle, expectedBar) {
                controller.handleCursorMoved(toAppKitPoint: CGPoint(x: cgPt.x, y: displayHeight - cgPt.y))
                #expect(controller.revealedAutoHidePaneID == paneID)
                #expect(controller.activeModels[paneID] != nil)
            }

            // Moving outside handle cross-axis span in the outer gap must NOT leak open.
            let leakCG = testCase.leakPoint(handle, expectedBar)
            controller.handleCursorMoved(toAppKitPoint: CGPoint(x: leakCG.x, y: displayHeight - leakCG.y))
            #expect(controller.revealedAutoHidePaneID == nil)
        }
    }

    @Test("R5-#2: Wide horizontal tab bar matches SwiftUI left-aligned chip frames in both fallback and live PreferenceKey layout")
    @MainActor
    func wideHorizontalBarChipHitTestingMatchesSwiftUIAndFallback() async throws {
        let paneID = UUID()
        let displayHeight: CGFloat = 900
        let paneFrame = CGRect(x: 100, y: 25, width: 800, height: 600)
        let visualStyle = BentoTabBarVisualStyle(tabHeight: 28, tabBarPadding: 12)
        let titles: [WindowID: String] = [WindowID(1): "A", WindowID(2): "B"]

        for placement in [PresetTabBarPlacement.top, PresetTabBarPlacement.bottom] {
            // (a) Deterministic fallback check on 800pt bar with short titles "A", "B"
            let solver = BentoLayoutSolver()
            let preset = BentoPreset(
                name: "Single",
                isBuiltIn: false,
                isLockedStructure: false,
                rootNode: .pane(id: paneID, title: nil, pinnedBundleIDs: [], activeTabIndex: 0)
            )
            let solved = solver.solve(
                preset: preset,
                in: paneFrame,
                gap: 0,
                paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [WindowID(1), WindowID(2)], activeTabIndex: 0)],
                tabBarConfig: BentoTabBarLayoutConfig(placement: placement, tabBarHeight: 28)
            )
            let stripCG = PresetPaneTabOverlayController.resolveStripFrame(
                for: solved.panes[0],
                placement: placement,
                displayMode: .iconAndTitle,
                visualStyle: visualStyle
            )
            let fallbackModel = PresetPaneTabOverlayModel(
                paneID: paneID,
                paneTitle: nil,
                cgTabBarFrame: stripCG,
                appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(stripCG, primaryDisplayHeight: displayHeight),
                tabs: [
                    PresetPaneTabItemModel(windowID: WindowID(1), title: "A", isActive: true),
                    PresetPaneTabItemModel(windowID: WindowID(2), title: "B", isActive: false)
                ],
                launcherState: EmptyPaneLauncherState(),
                isLockedStructure: false,
                placement: placement,
                displayMode: .iconAndTitle,
                visualStyle: visualStyle
            )
            let fallbackChips = PresetPaneTabOverlayController.tabChipCGFrames(for: fallbackModel)
            #expect(fallbackChips.count == 2)
            #expect(fallbackChips[1].frame.maxX < stripCG.minX + 350.0)

            let fallbackController = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            defer { fallbackController.dismiss() }
            fallbackController.tabBarPlacement = placement
            fallbackController.visualStyle = visualStyle
            fallbackController.fileDragHoverDelayNanoseconds = 30_000_000
            fallbackController.show(layout: solved, windowTitles: titles, primaryDisplayHeight: displayHeight)
            var fallbackSelected: (UUID, Int)?
            fallbackController.onSelectTab = { fallbackSelected = ($0, $1) }

            // Hovering empty spacer far right must NOT arm chip[1]
            let spacerPt = CGPoint(x: stripCG.maxX - 40.0, y: displayHeight - stripCG.midY)
            fallbackController.handleFileDragHover(atAppKitPoint: spacerPt, hasFileDragPayload: true)
            #expect(fallbackController.activeFileDragHoverTarget == nil)

            // Hovering fallback chip[1] arms and activates Tab 2
            let fallbackChip1Pt = CGPoint(x: fallbackChips[1].frame.midX, y: displayHeight - fallbackChips[1].frame.midY)
            fallbackController.handleFileDragHover(atAppKitPoint: fallbackChip1Pt, hasFileDragPayload: true)
            #expect(fallbackController.activeFileDragHoverTarget?.windowID == WindowID(2))
            let fallbackActivated = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
                fallbackSelected != nil
            }
            #expect(fallbackActivated == true)
            #expect(fallbackSelected?.0 == paneID && fallbackSelected?.1 == 1)

            // (b) Live SwiftUI NSHostingView PreferenceKey layout pass check
            let liveController = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            defer { liveController.dismiss() }
            liveController.tabBarPlacement = placement
            liveController.visualStyle = visualStyle
            liveController.fileDragHoverDelayNanoseconds = 30_000_000
            liveController.show(layout: solved, windowTitles: titles, primaryDisplayHeight: displayHeight)

            let panel = try #require(liveController.activePanels[paneID])
            let glassContainer = try #require(panel.glassView.glassContentContainer)
            let hosting = glassContainer.subviews.first ?? glassContainer
            let gotLive = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
                panel.contentView?.layoutSubtreeIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
                return liveController.hasLiveTabChipFramesPaneIDs.contains(paneID)
            }
            #expect(gotLive == true)

            let activeModel = try #require(liveController.activeModels[paneID])
            let liveChips = liveController.resolvedTabChipCGFrames(for: activeModel)
            #expect(liveChips.count == 2)
            #expect(liveChips[0].isActive == true && liveChips[1].isActive == false)
            #expect(liveChips[1].frame.maxX < stripCG.minX + 350.0)
            #expect(liveChips[1].frame.minX > liveChips[0].frame.maxX)

            var liveSelected: (UUID, Int)?
            liveController.onSelectTab = { liveSelected = ($0, $1) }

            // Hovering empty spacer far right in live mode must NOT arm chip[1]
            let midSpacerPt = CGPoint(x: stripCG.minX + 500.0, y: displayHeight - stripCG.midY)
            liveController.handleFileDragHover(atAppKitPoint: midSpacerPt, hasFileDragPayload: true)
            #expect(liveController.activeFileDragHoverTarget == nil)

            // Hovering rendered live chip[1] arms and activates Tab 2
            let liveChip1Pt = CGPoint(x: liveChips[1].frame.midX, y: displayHeight - liveChips[1].frame.midY)
            liveController.handleFileDragHover(atAppKitPoint: liveChip1Pt, hasFileDragPayload: true)
            #expect(liveController.activeFileDragHoverTarget?.paneID == paneID)
            #expect(liveController.activeFileDragHoverTarget?.index == 1)
            #expect(liveController.activeFileDragHoverTarget?.windowID == WindowID(2))
            let liveActivated = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
                liveSelected != nil
            }
            #expect(liveActivated == true)
            #expect(liveSelected?.0 == paneID && liveSelected?.1 == 1)
        }
    }

    @Test("R5-#3: Short .iconsOnly vertical rail clips/filters tabChipCGFrames and live chips strictly within cgTabBarFrame")
    @MainActor
    func shortIconsOnlyVerticalRailNeverOverflowsBarBounds() async throws {
        let paneID = UUID()
        let displayHeight: CGFloat = 900
        let shortRail = CGRect(x: 0, y: 25, width: 42, height: 120)
        let tabs = (1...5).map { idx in
            PresetPaneTabItemModel(windowID: WindowID(idx), title: "T\(idx)", isActive: idx == 1)
        }
        let model = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: shortRail,
            appKitTabBarFrame: SafeAreaCalculator.toAppKitCoordinates(shortRail, primaryDisplayHeight: displayHeight),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(),
            isLockedStructure: false,
            placement: .left,
            displayMode: .iconsOnly,
            visualStyle: .default
        )

        let fallbackChips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
        #expect(!fallbackChips.isEmpty)
        #expect(fallbackChips.count < 5)
        for chip in fallbackChips {
            #expect(shortRail.contains(chip.frame))
            #expect(chip.frame.minY >= shortRail.minY)
            #expect(chip.frame.maxY <= shortRail.maxY)
        }

        // Also verify live SwiftUI NSHostingView preference reporting clips/filters within cgTabBarFrame
        let controller = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { controller.dismiss() }
        controller.tabBarPlacement = .left
        controller.tabBarDisplayMode = .iconsOnly
        let preset = BentoPreset(
            name: "Single",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: paneID, title: nil, pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solved = BentoLayoutSolver().solve(
            preset: preset,
            in: CGRect(x: 0, y: 25, width: 600, height: 120),
            gap: 0,
            paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: tabs.map(\.windowID), activeTabIndex: 0)],
            tabBarConfig: BentoTabBarLayoutConfig(placement: .left, displayMode: .iconsOnly)
        )
        controller.show(layout: solved, primaryDisplayHeight: displayHeight)
        let panel = try #require(controller.activePanels[paneID])
        let glassContainer = try #require(panel.glassView.glassContentContainer)
        let hosting = glassContainer.subviews.first ?? glassContainer
        let gotLive = try await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
            panel.contentView?.layoutSubtreeIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
            return controller.hasLiveTabChipFramesPaneIDs.contains(paneID)
        }
        #expect(gotLive == true)
        let activeModel = try #require(controller.activeModels[paneID])
        let liveChips = controller.resolvedTabChipCGFrames(for: activeModel)
        #expect(!liveChips.isEmpty)
        for chip in liveChips {
            #expect(activeModel.cgTabBarFrame.contains(chip.frame))
        }
    }
}
