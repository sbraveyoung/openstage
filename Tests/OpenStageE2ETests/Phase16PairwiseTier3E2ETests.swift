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

@Suite("Phase 16: Pairwise Cross-Feature Combinatorial E2E Tests (Tier 3)", .serialized)
@MainActor
struct Phase16PairwiseTier3E2ETests {

    // MARK: - Shared Helpers

    private func twoPanePreset(
        id: UUID = UUID(),
        name: String = "Pairwise Two Pane",
        isLockedStructure: Bool = false,
        pane1ID: UUID = UUID(),
        pane2ID: UUID = UUID(),
        splitID: UUID = UUID(),
        ratio: Double = 0.5,
        axis: BentoSplitAxisRecord = .horizontal
    ) -> BentoPreset {
        BentoPreset(
            id: id,
            name: name,
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
            rootNode: .split(
                id: splitID,
                axis: axis,
                ratio: ratio,
                first: .pane(id: pane1ID, title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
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
            name: "Pairwise Single Pane",
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
            rootNode: .pane(id: paneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
    }

    private func fourPaneAsymmetricPreset(id: UUID = UUID()) -> BentoPreset {
        BentoPreset(
            id: id,
            name: "Pairwise Asym 4-Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: UUID(),
                axis: .horizontal,
                ratio: 0.72,
                first: .pane(id: UUID(), title: "Main", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    id: UUID(),
                    axis: .vertical,
                    ratio: 0.35,
                    first: .pane(id: UUID(), title: "TopRight", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .split(
                        id: UUID(),
                        axis: .vertical,
                        ratio: 0.60,
                        first: .pane(id: UUID(), title: "MidRight", pinnedBundleIDs: [], activeTabIndex: 0),
                        second: .pane(id: UUID(), title: "BotRight", pinnedBundleIDs: [], activeTabIndex: 0)
                    )
                )
            )
        )
    }

    private func dualDisplayInfos() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary Ultrawide",
                appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
    }

    private func seedTabStackHarness(
        prefix: String,
        preset: BentoPreset? = nil,
        windowSpecs: [(windowID: WindowID, pid: pid_t, bundleID: String, appName: String, title: String)] = [],
        displays: [RawDisplayInfo]? = nil
    ) async throws -> (
        harness: E2EM8AppHarness,
        stage: Stage,
        monitor: MonitorSnapshot,
        sdKey: AppContainer.StageDisplayKey,
        preset: BentoPreset
    ) {
        let harness = E2EM8AppHarness(prefix: prefix, displays: displays)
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
                frame: CGRect(x: 60 + idx * 40, y: 80 + idx * 30, width: 760, height: 560),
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

    private func waitUntil(
        timeout: Duration = .milliseconds(1500),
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

    private func waitUntilWindowRemoved(_ windowID: WindowID, from tracker: WindowTracker) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while tracker.window(for: windowID) != nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func appKitPoint(fromCGPoint cgPoint: CGPoint, primaryDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: cgPoint.x, y: primaryDisplayHeight - cgPoint.y)
    }

    private func repoRootURL(filePath: String = #filePath) -> URL {
        URL(fileURLWithPath: filePath)
            .deletingLastPathComponent() // OpenStageE2ETests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    // MARK: - PW-01 .. PW-08

    @Test("T3-P16-PW-01: Closing last non-empty tab pops MRU to empty and reveals empty pane frosted placeholder (#1 x #5)")
    func pw01ClosingLastTabPopsMRUToFrostedPlaceholder() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let wA = WindowID(80101)
        let wB = WindowID(80102)
        let wC = WindowID(80103)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-01",
            preset: preset,
            windowSpecs: [
                (wA, 8011, "com.apple.Safari", "Safari", "A"),
                (wB, 8012, "com.apple.Notes", "Notes", "B"),
                (wC, 8013, "com.apple.Terminal", "Terminal", "C")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoKeepEmptyPaneOnLastClose = true
        // Consolidate wA and wB into pane1 with MRU [wB, wA], leaving wC in pane2
        let solver = BentoLayoutSolver()
        var states = solver.initialPaneStates(for: preset)
        try solver.mergeTab(wA, fromPane: nil, intoPane: pane1, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(wB, fromPane: nil, intoPane: pane1, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(wC, fromPane: nil, intoPane: pane2, activate: true, preset: preset, paneStates: &states)
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = states
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Close wB -> MRU falls back to wA
        harness.axClient.setWindows([], for: 8012)
        _ = await harness.container.windowTracker.refreshAll()
        await waitUntilWindowRemoved(wB, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wA)

        // Close wA -> MRU empties and frosted placeholder appears in pane1
        harness.axClient.setWindows([], for: 8011)
        _ = await harness.container.windowTracker.refreshAll()
        await waitUntilWindowRemoved(wA, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let pane1State = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(pane1State.windowIDs.isEmpty)
        #expect(pane1State.mruWindowIDs.isEmpty)
        #expect(pane1State.launcherState.isEmpty == true)
        let placeholder = try #require(harness.container.presetPaneTabOverlayController.emptyPlaceholderModels[pane1])
        #expect(placeholder.launcherState.isEmpty == true)
        #expect(harness.container.presetPaneTabOverlayController.emptyPlaceholderPanels[pane1] != nil)
    }

    @Test("T3-P16-PW-02: Empty pane close button toggle combines with Compact/Comfortable/Custom padding and opacity (#1 x #10)")
    func pw02EmptyPaneCloseButtonAndAppearanceStyles() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "pw-02", preset: preset)
        defer { harness.teardown() }

        harness.settingsViewModel.applyBentoAppearanceStyle(.comfortable)
        harness.preferencesStore.bentoShowEmptyPaneCloseButton = false
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        let comfortableModel = try #require(overlay.emptyPlaceholderModels[pane1])
        #expect(comfortableModel.showCloseButton == false)
        #expect(comfortableModel.canRemovePane == true)
        #expect(overlay.visualStyle.panePadding == 4)
        #expect(abs(overlay.visualStyle.tabBarOpacity - 0.92) < 0.001)

        harness.preferencesStore.bentoAppearanceStyle = .custom
        harness.preferencesStore.bentoPanePadding = 14
        harness.preferencesStore.bentoPaneOpacity = 0.45
        harness.preferencesStore.bentoShowEmptyPaneCloseButton = true
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let customModel = try #require(overlay.emptyPlaceholderModels[pane1])
        #expect(customModel.showCloseButton == true)
        #expect(overlay.visualStyle.panePadding == 14)
        #expect(abs(overlay.visualStyle.paneOpacity - 0.45) < 0.001)
        #expect(customModel.cgContentFrame.width < comfortableModel.cgContentFrame.width)
    }

    @Test("T3-P16-PW-03: Dragging a window onto an Auto-hidden edge handle reveals opaque tab bar for Join as Tab without premature collapse (#2 x #9)")
    func pw03DragOntoAutoHiddenHandleRevealsBarAndJoinsAsTab() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(80301)
        let w2 = WindowID(80302)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-03",
            preset: preset,
            windowSpecs: [
                (w1, 8031, "com.apple.Safari", "Safari", "LeftDoc"),
                (w2, 8032, "com.apple.Terminal", "Terminal", "RightTerm")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.preferencesStore.bentoTabBarOpacity = 0.4
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        let srcPane = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(w1) })?.id)
        let dstPane = (srcPane == pane1) ? pane2 : pane1
        let dstPaneFrame = try #require(overlay.paneFramesCGByID[dstPane])
        let handlePointCG = CGPoint(x: dstPaneFrame.midX, y: dstPaneFrame.minY + 4)
        let handleAppKit = appKitPoint(fromCGPoint: handlePointCG, primaryDisplayHeight: monitor.frame.height)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: srcPane,
            windowID: w1,
            globalAppKitPoint: handleAppKit,
            optionPressed: false
        )

        #expect(overlay.dropHighlights[dstPane] == .mergeTab)
        #expect(overlay.activePanels[dstPane] != nil)
        #expect(harness.container.tabStackDropOverlayController.activeModel?.resolution.highlight == .joinAsTab)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: srcPane,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: handleAppKit,
            optionPressed: false
        )

        let merged = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[dstPane])
        #expect(Set(merged.windowIDs) == Set([w1, w2]))
        #expect(merged.activeWindowID == w1)
    }

    @Test("T3-P16-PW-04: Dragging last tab out to join/split updates source pane MRU and shows Source: Pane Closes hint (#2 x #5)")
    func pw04DraggingLastTabOutUpdatesMRUAndShowsSourcePaneCloses() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(80401)
        let w2 = WindowID(80402)
        let (harness, stage, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-04",
            preset: preset,
            windowSpecs: [
                (w1, 8041, "com.apple.Safari", "Safari", "LeftDoc"),
                (w2, 8042, "com.apple.Terminal", "Terminal", "RightTerm")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        let srcPane = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs == [w1] })?.id)
        let dstPane = (srcPane == pane1) ? pane2 : pane1
        let dstBar = try #require(harness.container.presetPaneTabOverlayController.activeModels[dstPane]?.cgTabBarFrame)
        let dropAppKit = appKitPoint(fromCGPoint: CGPoint(x: dstBar.midX, y: dstBar.midY), primaryDisplayHeight: monitor.frame.height)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: srcPane,
            windowID: w1,
            globalAppKitPoint: dropAppKit,
            optionPressed: false
        )
        let activeDropModel = try #require(harness.container.tabStackDropOverlayController.activeModel)
        #expect(activeDropModel.resolution.sourcePaneWillClose == true)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: srcPane,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: dropAppKit,
            optionPressed: false
        )

        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode.paneCount == 1)
        let dstState = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[dstPane])
        #expect(dstState.activeWindowID == w1)
        #expect(dstState.mruWindowIDs == [w1, w2])
    }

    @Test("T3-P16-PW-05: Divider resize dragging keeps hit-priority over Auto-hide edge reveal and renders Ghost Frame metadata (#3 x #9)")
    func pw05DividerResizeOverridesAutoHideAndShowsGhostMetadata() async throws {
        let splitID = UUID()
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2, splitID: splitID)
        let w1 = WindowID(80501)
        let w2 = WindowID(80502)
        let (harness, _, monitor, _, _) = try await seedTabStackHarness(
            prefix: "pw-05",
            preset: preset,
            windowSpecs: [
                (w1, 8051, "com.apple.Safari", "Safari", "SpecDoc"),
                (w2, 8052, "com.apple.Terminal", "Terminal", "zsh")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoAutoHideTabBar = true
        harness.preferencesStore.ghostFramePreviewEnabled = true
        harness.settingsViewModel.notifyTilingSettingsChanged()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        let pane1Frame = try #require(overlay.paneFramesCGByID[pane1])
        let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(
            for: BentoSolvedPane(
                id: pane1,
                frame: pane1Frame,
                tabBarFrame: .zero,
                contentFrame: pane1Frame,
                runtime: BentoPaneRuntimeState(id: pane1, windowIDs: [w1]),
                activeWindowID: w1,
                inactiveWindowIDs: []
            ),
            placement: .top
        )
        let handleAppKit = appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: monitor.frame.height)
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit)
        #expect(overlay.revealedAutoHidePaneID == pane1)

        // Divider drag begins -> Auto-hide collapses and Ghost Frame displays app metadata + WxH
        let dividerCG = try #require(harness.container.bspResizeOverlayController.activeModels[splitID]?.handleCGFrame)
        overlay.handleCursorMoved(toAppKitPoint: handleAppKit, isResizingDivider: true, dividerFramesCG: [dividerCG])
        #expect(overlay.revealedAutoHidePaneID == nil)

        harness.container.bspResizeOverlayController.beginDrag(splitID: splitID)
        _ = harness.container.bspResizeOverlayController.updateDrag(splitID: splitID, cgDelta: CGSize(width: 90, height: 0))
        let ghosts = harness.container.bspResizeGhostOverlayController.activeModels
        #expect(ghosts.contains { (model: BSPResizeGhostRectModel) in model.appName == "Safari" && model.label == "SpecDoc" && model.cgFrame.width > 0 })
        #expect(ghosts.contains { (model: BSPResizeGhostRectModel) in model.appName == "Terminal" && model.label == "zsh" && model.cgFrame.height > 0 })
        _ = harness.container.bspResizeOverlayController.endDrag(splitID: splitID, cgDelta: CGSize(width: 90, height: 0))
    }

    @Test("T3-P16-PW-06: Reflow as Grid (Cmd+Opt+G) updates 4-edge tab bars including Left/Right Icons Only rail without negative contentFrame (#4 x #8)")
    func pw06ReflowAsGridUpdatesVerticalIconsOnlyRailsSafely() async throws {
        let asym = fourPaneAsymmetricPreset()
        let (harness, stage, monitor, _, _) = try await seedTabStackHarness(
            prefix: "pw-06",
            preset: asym,
            windowSpecs: [
                (WindowID(80601), 8061, "com.apple.Safari", "Safari", "W1"),
                (WindowID(80602), 8062, "com.apple.Terminal", "Terminal", "W2"),
                (WindowID(80603), 8063, "com.apple.Notes", "Notes", "W3"),
                (WindowID(80604), 8064, "com.apple.TextEdit", "TextEdit", "W4")
            ]
        )
        defer { harness.teardown() }

        for placement in [BentoTabBarPlacement.left, .right] {
            harness.preferencesStore.bentoTabBarPlacement = placement
            harness.preferencesStore.bentoTabBarDisplayMode = .iconsOnly
            harness.preferencesStore.bentoIconRailWidth = 40
            harness.settingsViewModel.notifyTilingSettingsChanged()
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            await harness.container.dispatchShortcutAction(.reflowAsGrid)

            let reflowed = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
            let solved = BentoLayoutSolver().solve(
                preset: reflowed,
                in: monitor.visibleFrame,
                paneStates: [:],
                tabBarConfig: BentoTabBarLayoutConfig(
                    placement: placement,
                    displayMode: .iconsOnly,
                    iconRailWidth: 40,
                    reserveTabBarSpace: true
                )
            )
            #expect(solved.panes.allSatisfy { $0.tabBarFrame.width == 40 && $0.contentFrame.width > 0 && $0.contentFrame.height > 0 })
            let widths = solved.panes.map(\.frame.width)
            #expect(widths.allSatisfy { abs($0 - widths[0]) <= 12.0 })
            for pane in solved.panes {
                let model = try #require(harness.container.presetPaneTabOverlayController.activeModels[pane.id])
                #expect(model.placement == placement)
                #expect(model.displayMode == .iconsOnly)
            }
        }
    }

    @Test("T3-P16-PW-07: Raise Floats raises windows marked Keep Floating via Window Behavior without re-tiling them into grid panes (#4 x #18)")
    func pw07RaiseFloatsRespectsWindowBehaviorKeepFloating() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let wTiled = WindowID(80701)
        let wFloat = WindowID(80702)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-07",
            preset: preset,
            windowSpecs: [
                (wTiled, 8071, "com.apple.Safari", "Safari", "Tiled"),
                (wFloat, 8072, "com.apple.Notes", "Notes", "FloatingScratch")
            ]
        )
        defer { harness.teardown() }

        harness.container.presentWindowBehaviorPopover(for: wFloat, anchorPoint: nil, monitor: monitor)
        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        popover.onApplySessionBehavior?(wFloat, .keepFloating)
        let behaviorSettled = await waitUntil(timeout: .milliseconds(1500)) {
            let paneIDs = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
            return !paneIDs.contains(wFloat)
                && harness.container.autoRetileTask == nil
                && harness.container.lastRetileStructureSignature != nil
        }
        #expect(behaviorSettled)
        // Allow any 100ms debounced auto-retile / post-retile raise pass to quiesce before snapshotting `raisedBefore`.
        try await Task.sleep(for: .milliseconds(130))
        var stableRaisedCount = harness.axClient.raisedWindows.count
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(25))
            let currentRaisedCount = harness.axClient.raisedWindows.count
            if currentRaisedCount == stableRaisedCount && harness.container.autoRetileTask == nil {
                break
            }
            stableRaisedCount = currentRaisedCount
        }

        let floatWritesBefore = harness.axClient.setFrameHistory.filter { $0.windowID == wFloat }.count
        let raisedBefore = harness.axClient.raisedWindows.count

        await harness.container.dispatchShortcutAction(.raiseFloats)

        let newlyRaised = Array(harness.axClient.raisedWindows.dropFirst(raisedBefore))
        #expect(newlyRaised.contains(wFloat))
        #expect(!newlyRaised.contains(wTiled))
        let floatWritesAfter = harness.axClient.setFrameHistory.filter { $0.windowID == wFloat }.count
        #expect(floatWritesAfter == floatWritesBefore)
        let paneWindows = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(!paneWindows.contains(wFloat))
    }

    @Test("T3-P16-PW-08: Right-click Quit App or Option Relaunch App removes terminated tab and triggers MRU fallback in source pane (#5 x #6)")
    func pw08QuitAndRelaunchRemoveTabAndTriggerMRUFallback() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wA = WindowID(80801)
        let wB = WindowID(80802)
        let wC = WindowID(80803)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-08",
            preset: preset,
            windowSpecs: [
                (wA, 8081, "com.apple.Safari", "Safari", "A"),
                (wB, 8082, "com.apple.TextEdit", "TextEdit", "B"),
                (wC, 8083, "com.apple.Notes", "Notes", "C")
            ]
        )
        defer { harness.teardown() }

        // Visit A -> B -> C => MRU [C, B, A]
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wC)

        // Quit C (Notes pid 8083) via overlay callback -> falls back to MRU B
        harness.container.presetPaneTabOverlayController.triggerQuitApp(wC, relaunch: false)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8081, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8082, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: 8083)
        _ = await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        var state = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(state.activeWindowID == wB)
        #expect(state.windowIDs == [wA, wB])

        // Option-relaunch B (TextEdit pid 8082) -> removes old tab -> MRU fallback to A -> relaunched window joins pane
        harness.container.presetPaneTabOverlayController.triggerQuitApp(wB, relaunch: true)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8081, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: 8082)
        _ = await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        state = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(state.activeWindowID == wA)
        #expect(state.windowIDs == [wA])
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    // MARK: - PW-09 .. PW-16

    @Test("T3-P16-PW-09: Ghost-tab pruning of closed Electron window triggers MRU fallback while leaving app.isHidden un-rescued (#5 x #7)")
    func pw09GhostTabPruneTriggersMRUWhileHiddenAppPreserved() async throws {
        let pane1 = UUID()
        let preset = singlePanePreset(paneID: pane1)
        let wKeep = WindowID(80901)
        let wMRU = WindowID(80902)
        let wElectron = WindowID(80903)
        let wWeChat = WindowID(80904)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-09",
            preset: preset,
            windowSpecs: [
                (wKeep, 8091, "com.apple.Safari", "Safari", "Docs"),
                (wMRU, 8092, "com.apple.Terminal", "Terminal", "Shell"),
                (wElectron, 8093, "com.anthropic.claudefordesktop", "Claude", "Claude"),
                (wWeChat, 8094, "com.tencent.xinWeChat", "WeChat", "WeChat")
            ]
        )
        defer { harness.teardown() }

        // Visit Docs -> Shell -> Claude => MRU puts Shell right behind Claude
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wElectron)

        // WeChat hides itself (isHidden == true, AX []), while Claude closes its window (not hidden, AX [])
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8091, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8092, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8093, bundleIdentifier: "com.anthropic.claudefordesktop", localizedName: "Claude", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8094, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true)
        ])
        harness.axClient.setWindows([], for: 8093)
        harness.axClient.setWindows([], for: 8094)
        _ = await harness.container.windowTracker.refreshAll()

        let wsList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wKeep.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(8091)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 60, y: 80, width: 760, height: 560).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: wMRU.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(8092)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 60, y: 80, width: 760, height: 560).dictionaryRepresentation as NSDictionary
            ]
        ]
        _ = harness.container.pruneDeadStageWindows(from: wsList)
        await waitUntilWindowRemoved(wElectron, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(!updated.windowIDs.contains(wElectron))
        #expect(updated.activeWindowID == wMRU)
        #expect(harness.container.windowTracker.window(for: wWeChat)?.isHiddenByApp == true)
        #expect(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wWeChat) == true)
    }

    @Test("T3-P16-PW-10: Auto-hide on Left/Right Icons Only rail places handle cleanly and slides opaque rail (#8 x #9)")
    func pw10AutoHideOnVerticalIconsOnlyRail() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(81001)
        let w2 = WindowID(81002)
        let safeArea = CGRect(x: 0, y: 25, width: 1200, height: 800)

        for placement in [BentoTabBarPlacement.left, .right] {
            let solved = BentoLayoutSolver().solve(
                preset: preset,
                in: safeArea,
                paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1, w2])],
                tabBarConfig: BentoTabBarLayoutConfig(
                    placement: placement,
                    displayMode: .iconsOnly,
                    iconRailWidth: 40,
                    reserveTabBarSpace: true,
                    autoHideTabBar: true
                )
            )
            let pane = try #require(solved.panes.first)
            #expect(pane.contentFrame == safeArea)
            let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(for: pane, placement: placement)
            #expect(handleCG.height > handleCG.width)
            #expect(handleCG.minY >= pane.frame.minY + 44)

            let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            defer { overlay.teardown() }
            overlay.tabBarPlacement = placement
            overlay.tabBarDisplayMode = .iconsOnly
            overlay.autoHideTabBar = true
            overlay.visualStyle = BentoTabBarVisualStyle(tabBarOpacity: 0.5, iconRailWidth: 40)
            overlay.show(layout: solved, windowTitles: [w1: "Notes", w2: "Safari"], primaryDisplayHeight: 900)

            #expect(overlay.autoHideHandlePanels[paneID] != nil)
            #expect(overlay.activePanels[paneID] == nil)

            let hoverAppKit = appKitPoint(fromCGPoint: CGPoint(x: handleCG.midX, y: handleCG.midY), primaryDisplayHeight: 900)
            overlay.handleCursorMoved(toAppKitPoint: hoverAppKit)

            #expect(overlay.revealedAutoHidePaneID == paneID)
            let model = try #require(overlay.activeModels[paneID])
            #expect(model.isAutoHideRevealed == true)
            #expect(model.displayMode == .iconsOnly)
            #expect(model.placement == placement)
            #expect(model.cgTabBarFrame.width == 40)

            let interiorAppKit = appKitPoint(fromCGPoint: CGPoint(x: pane.frame.midX, y: pane.frame.midY), primaryDisplayHeight: 900)
            overlay.handleCursorMoved(toAppKitPoint: interiorAppKit)
            #expect(overlay.revealedAutoHidePaneID == nil)
            #expect(overlay.autoHideHandlePanels[paneID] != nil)
        }
    }

    @Test("T3-P16-PW-11: Custom tabHeight (20-48pt) and contrast colors apply cleanly across all 4 edge placements (#10 x #8)")
    func pw11CustomTabHeightAndContrastAcrossFourEdges() throws {
        let paneID = UUID()
        let preset = singlePanePreset(paneID: paneID)
        let w1 = WindowID(81101)
        let w2 = WindowID(81102)
        let safeArea = CGRect(x: 0, y: 25, width: 1200, height: 800)
        let style = BentoTabBarVisualStyle(
            paneOpacity: 0.85,
            tabBarOpacity: 0.90,
            tabWidthStyle: .wide,
            tabTintMode: .accent,
            activeTextColor: .white,
            inactiveTextColor: .black,
            tabHeight: 44,
            tabBarPadding: 4,
            panePadding: 6
        )
        #expect(style.tabHeight == 44)

        for placement in [BentoTabBarPlacement.top, .bottom, .left, .right] {
            let solved = BentoLayoutSolver().solve(
                preset: preset,
                in: safeArea,
                paneStates: [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [w1, w2])],
                tabBarConfig: BentoTabBarLayoutConfig(
                    placement: placement,
                    displayMode: .iconAndTitle,
                    tabBarHeight: style.tabHeight,
                    verticalBarWidth: 200,
                    reserveTabBarSpace: true,
                    panePadding: style.panePadding,
                    tabBarPadding: style.tabBarPadding
                )
            )
            let pane = try #require(solved.panes.first)
            #expect(pane.contentFrame.width > 0 && pane.contentFrame.height > 0)
            if placement == .top || placement == .bottom {
                #expect(pane.tabBarFrame.height == 44)
            } else {
                #expect(pane.tabBarFrame.width == 200)
            }

            let model = PresetPaneTabOverlayModel(
                paneID: paneID,
                paneTitle: "Pane",
                cgTabBarFrame: pane.tabBarFrame,
                appKitTabBarFrame: CGRect(x: pane.tabBarFrame.minX, y: 900 - pane.tabBarFrame.maxY, width: pane.tabBarFrame.width, height: pane.tabBarFrame.height),
                tabs: [
                    PresetPaneTabItemModel(windowID: w1, title: "Alpha", bundleIdentifier: "com.apple.Safari", isActive: true),
                    PresetPaneTabItemModel(windowID: w2, title: "Beta", bundleIdentifier: "com.apple.Notes", isActive: false)
                ],
                launcherState: EmptyPaneLauncherState(isEmpty: false),
                isLockedStructure: false,
                placement: placement,
                displayMode: .iconAndTitle,
                visualStyle: style
            )
            let chips = PresetPaneTabOverlayController.tabChipCGFrames(for: model)
            #expect(chips.count == 2)
            #expect(chips.allSatisfy { model.cgTabBarFrame.insetBy(dx: -1, dy: -1).contains($0.frame) })

            let hosting = NSHostingView(
                rootView: PresetPaneTabOverlayView(
                    model: model,
                    onSelectTab: { _, _ in },
                    onTearOffTab: { _, _ in },
                    onLaunchApp: { _, _ in }
                )
            )
            hosting.frame = CGRect(origin: .zero, size: pane.tabBarFrame.size)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0)
        }
    }

    @Test("T3-P16-PW-12: Persistent Keep Floating rule overrides Active/Adjacent/Own Pane placement so floating windows never enter panes (#11 x #18)")
    func pw12KeepFloatingRuleOverridesNewWindowPlacement() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let wBase = WindowID(81201)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-12",
            preset: preset,
            windowSpecs: [(wBase, 8121, "com.apple.Safari", "Safari", "Base")]
        )
        defer { harness.teardown() }

        let floatRule = WindowBehaviorRuleRecord(
            appBundleID: "com.apple.Notes",
            appName: "Notes",
            titleMatchKind: .contains,
            titlePattern: "Scratchpad",
            behavior: .keepFloating
        )
        harness.settingsViewModel.upsertWindowBehaviorRule(floatRule)

        for rule in [TabStackNewWindowPlacement.activePane, .adjacentPane, .ownPane] {
            harness.preferencesStore.tabStackNewWindowPlacement = rule
            let wFloat = WindowID(81210 + (rule == .activePane ? 1 : (rule == .adjacentPane ? 2 : 3)))
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: 8121, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
                RunningApplicationDescriptor(pid: 8122, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wFloat, pid: 8122, title: "Scratchpad \(rule.rawValue)", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 240, y: 180, width: 420, height: 340), isMain: true, isFocused: true)
            ], for: 8122)
            _ = await harness.container.windowTracker.refreshAll()
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            let paneWindows = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
            #expect(!paneWindows.contains(wFloat))
            #expect(paneWindows.contains(wBase))
        }
    }

    @Test("T3-P16-PW-13: Selecting 1-pane vs multi-pane Layout Preset updates Snap Wheel inner arrows and Zoom/Restore availability (#12 x #16)")
    func pw13LayoutPresetSelectionUpdatesSnapWheelArrowsAndZoom() async throws {
        let w1 = WindowID(81301)
        let (harness, stage, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-13",
            windowSpecs: [(w1, 8131, "com.apple.Safari", "Safari", "Doc")]
        )
        defer { harness.teardown() }

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        // 1-pane preset -> all moveToPane sectors disabled
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monitor, targetWindowID: w1) == true)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy { !$0.isEnabled && $0.disabledReason != nil })
        wheel.dismiss()

        // Multi-pane (Quad Grid) -> at least one inner moveToPane sector enabled + 12 o'clock Zoom/Restore toggles
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.quadGridPresetID)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stage.id) == TabbedLayoutPresetStore.quadGridPresetID)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monitor, targetWindowID: w1) == true)
        #expect(wheel.viewModel.configuration.sectors.contains(where: {
            if case .moveToPane = $0.action { return $0.isEnabled }
            return false
        }))
        let zoomSlot = try #require(wheel.viewModel.configuration.outerSectors.first)
        #expect(zoomSlot.action == .togglePaneZoom)
        #expect(zoomSlot.label == L10n.string("snapwheel.action.zoom_pane", fallback: "Zoom Pane"))

        let outerR = (wheel.viewModel.configuration.innerRingRadius + wheel.viewModel.configuration.outerRingRadius) * 0.5
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: 0, y: outerR))
        _ = await wheel.commitSelection()
        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] != nil)

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monitor, targetWindowID: w1) == true)
        #expect(wheel.viewModel.configuration.outerSectors.first?.label == L10n.string("snapwheel.action.restore_pane", fallback: "Restore Pane"))
    }

    @Test("T3-P16-PW-14: File-drag hover activates inactive TabStack tabs and NativeStack strips coordinate 2-tab Split View and conversion (#13 x #14)")
    func pw14FileDragHoverTabStackAndNativeStackSplitStrip() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-14", displays: dualDisplayInfos())
        defer { harness.teardown() }

        let wN1 = WindowID(81401)
        let wN2 = WindowID(81402)
        let wN3 = WindowID(81403)
        let wT1 = WindowID(81404)
        let wT2 = WindowID(81405)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8141, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8142, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8143, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8144, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wN1, pid: 8141, title: "N1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 120, width: 960, height: 700), isMain: true, isFocused: true)], for: 8141)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wN2, pid: 8142, title: "N2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 150, width: 900, height: 680))], for: 8142)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wN3, pid: 8143, title: "N3", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 320, y: 180, width: 860, height: 640))], for: 8143)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wT1, pid: 8144, title: "T1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2040, y: 120, width: 800, height: 600)),
            AXWindowSnapshot(windowID: wT2, pid: 8144, title: "T2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2040, y: 120, width: 800, height: 600))
        ], for: 8144)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        harness.preferencesStore.tilingAutoBSPEnabled = false
        harness.preferencesStore.nativeStackEnabled = true
        _ = await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))
        let stage = try #require(harness.container.stageManager.activeStage)

        // Display A = NativeStack with [wN1, wN2, wN3] and 2-tab Split View (wN1, wN2); Display B = TabStack single pane [wT1, wT2]
        let singlePreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.singleFullTabbedPresetID))
        try harness.container.tabbedPresetStore.assignPreset(singlePreset.id, to: stage.id, persist: true)
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: wN2, onto: wN1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: wN3, onto: wN1) == true)
        let group = try #require(harness.container.nativeTabGroupController.group(containing: wN1))
        let strip = harness.container.nativeTabGroupStripOverlayController
        strip.onSplitTabs?(group.id, wN1, wN2)
        let splitPair = try #require(harness.container.nativeTabGroupController.splitPair(containing: wN1, inGroup: group.id))
        #expect(strip.splitDividerPanels[splitPair.id] != nil)

        // Switching NativeStack strip to inactive tab wN3 hides split divider; back to wN1 restores divider
        strip.onSelectTab?(group.id, wN3)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == wN3)
        #expect(strip.splitDividerPanels[splitPair.id] == nil)
        strip.onSelectTab?(group.id, wN1)
        #expect(strip.splitDividerPanels[splitPair.id] != nil)

        // Display B TabStack: file-drag hover switches inactive tab
        let sdKeyB = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monB.stableKey)
        let paneB = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKeyB]?.values.first(where: { $0.windowIDs.count == 2 })?.id)
        let overlay = harness.container.presetPaneTabOverlayController
        let initialModelB = try #require(overlay.activeModels.values.first(where: { $0.tabs.contains(where: { $0.windowID == wT1 }) }))
        let overlayPaneB = initialModelB.paneID
        await harness.container.handlePresetSelectTab(paneID: overlayPaneB, index: 1)
        let inactiveB = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKeyB]?[paneB]?.windowIDs.first)
        overlay.fileDragHoverDelayNanoseconds = 20_000_000
        let modelB = try #require(overlay.activeModels[overlayPaneB])
        let chipB = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: modelB).first(where: { $0.windowID == inactiveB }))
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipB.frame.midX, y: chipB.frame.midY), primaryDisplayHeight: primaryHeight),
            hasFileDragPayload: true
        )
        let activatedB = await waitUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKeyB]?[paneB]?.activeWindowID == inactiveB
        }
        #expect(activatedB)

        // Convert Display A to TabStack -> file-drag hover activates inactive NativeStack tab wN3
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monA.stableKey)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let sdKeyA = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monA.stableKey)
        let paneA = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKeyA]?.values.first(where: { $0.windowIDs.contains(wN3) })?.id)
        let modelA = try #require(overlay.activeModels[paneA])
        let chipN3 = try #require(PresetPaneTabOverlayController.tabChipCGFrames(for: modelA).first(where: { $0.windowID == wN3 }))
        overlay.handleFileDragHover(
            atAppKitPoint: appKitPoint(fromCGPoint: CGPoint(x: chipN3.frame.midX, y: chipN3.frame.midY), primaryDisplayHeight: primaryHeight),
            hasFileDragPayload: true
        )
        let activatedA = await waitUntil {
            harness.container.bentoPaneStatesByStageDisplay[sdKeyA]?[paneA]?.activeWindowID == wN3
        }
        #expect(activatedA)
    }

    @Test("T3-P16-PW-15: Snap Wheel Send to on NativeStack tab moves target across Stages/Displays without orphan single-tab stacks (#14 x #17)")
    func pw15SnapWheelSendToOnNativeStackPreventsOrphanStacks() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-15", displays: dualDisplayInfos())
        defer { harness.teardown() }

        let w1 = WindowID(81501)
        let w2 = WindowID(81502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8151, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8152, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: 8151, title: "N1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 120, width: 920, height: 700), isMain: true, isFocused: true)], for: 8151)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: 8152, title: "N2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 150, width: 880, height: 660))], for: 8152)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        harness.preferencesStore.tilingAutoBSPEnabled = false
        harness.preferencesStore.nativeStackEnabled = true
        _ = await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(harness.container.nativeTabGroupController.group(containing: w2)?.windowIDs == [w1, w2])

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 800, y: 500), monitor: monA, targetWindowID: w2) == true)

        let config = wheel.viewModel.configuration
        let sendIdx = try #require(config.outerSectors.firstIndex(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID }))
        let dispBSubIdx = try #require(config.outerSectors[sendIdx].subItems.firstIndex(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monB.stableKey }
            return false
        }))
        let parentAngle = SnapWheelGeometry.sectorCenterAngle(index: sendIdx, totalSectors: config.outerSectors.count)
        let outerMidR = (config.innerRingRadius + config.outerRingRadius) * 0.5
        let submenuMidR = config.outerRingRadius + config.submenuBandWidth * 0.5
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: outerMidR * CGFloat(sin(parentAngle)), y: outerMidR * CGFloat(cos(parentAngle))))
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: submenuMidR * CGFloat(sin(parentAngle)), y: submenuMidR * CGFloat(cos(parentAngle))))
        let subRange = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: sendIdx,
            parentCount: config.outerSectors.count,
            subIndex: dispBSubIdx,
            subCount: config.outerSectors[sendIdx].subItems.count
        )
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: submenuMidR * CGFloat(sin(subRange.midAngle)), y: submenuMidR * CGFloat(cos(subRange.midAngle))))

        let outcome = await wheel.commitSelection()
        if case let .execute(.moveToDisplay(key, _), _) = outcome {
            #expect(key == monB.stableKey)
        } else {
            Issue.record("Expected .moveToDisplay outcome, got \(outcome)")
        }

        // Remaining w1 must not leave a single-tab orphan stack
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)
        let movedFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 })?.frame)
        #expect(monB.frame.intersects(movedFrame))
    }

    @Test("T3-P16-PW-16: Lossless TabStack <-> Native conversion preserves groups across Layout Preset switching and Stage transitions (#14 x #12)")
    func pw16LosslessConversionAcrossPresetsAndStages() async throws {
        let w1 = WindowID(81601)
        let w2 = WindowID(81602)
        let w3 = WindowID(81603)
        let w4 = WindowID(81604)
        let (harness, stage1, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "pw-16",
            windowSpecs: [
                (w1, 8161, "com.apple.Notes", "Notes", "N1"),
                (w2, 8162, "com.apple.Safari", "Safari", "S1"),
                (w3, 8163, "com.apple.Terminal", "Terminal", "T1"),
                (w4, 8164, "com.apple.TextEdit", "TextEdit", "Stage2Doc")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        let stage2 = try await harness.container.stageManager.createStage(name: "Other", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(w4, toStageID: stage2.id, atZIndex: nil)

        let dual = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dual.rootNode.allPaneIDs.first)
        let paneB = try #require(dual.rootNode.allPaneIDs.last)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)
        await harness.container.handlePresetSelectTab(paneID: paneA, index: 1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.activeWindowID == w2)

        // TabStack -> Native preserves [w1, w2] with active w2
        await harness.container.dispatchShortcutAction(.setModeNative)
        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2])
        #expect(group.activeWindowID == w2)

        // Stage switch Stage 1 -> Stage 2 -> Stage 1
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == w2)

        // Native -> TabStack -> switch preset Quad Grid -> Dual Split -> re-merge [w1, w2] -> back to Native
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.quadGridPresetID)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)
        let allTabsAfterPresetSwitch = Set(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? [])
        #expect(allTabsAfterPresetSwitch == Set([w1, w2, w3]))

        let postSwitchPaneA = try #require(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(w1) })?.id
        )
        let postSwitchPaneOther = try #require(
            harness.container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first(where: { $0 != postSwitchPaneA })
        )
        let postSwitchPaneW3 = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(w3) })?.id
        if postSwitchPaneW3 == postSwitchPaneA {
            await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: postSwitchPaneA, targetPaneID: postSwitchPaneOther)
        }
        let postSwitchPaneW2 = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(w2) })?.id
        if postSwitchPaneW2 != postSwitchPaneA {
            await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: postSwitchPaneW2, targetPaneID: postSwitchPaneA)
        }
        if let idx2 = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[postSwitchPaneA]?.windowIDs.firstIndex(of: w2) {
            await harness.container.handlePresetSelectTab(paneID: postSwitchPaneA, index: idx2)
        }

        await harness.container.dispatchShortcutAction(.setModeNative)
        let reconverted = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(Set(reconverted.windowIDs) == Set([w1, w2]))
        #expect(reconverted.activeWindowID == w2)
        _ = monitor
    }

    // MARK: - PW-17 .. PW-24

    @Test("T3-P16-PW-17: Snap Wheel on TabStack display renders frosted dual-ring + capsule keycaps + 8-way inner arrows without mutating snap-wheel.json (#15 x #16)")
    func pw17SnapWheelTabStackGlassCapsuleAndConfigImmutability() async throws {
        let w1 = WindowID(81701)
        let (harness, _, monitor, _, _) = try await seedTabStackHarness(
            prefix: "pw-17",
            windowSpecs: [(w1, 8171, "com.apple.Safari", "Safari", "Docs")]
        )
        defer { harness.teardown() }

        let beforePersisted = harness.container.snapWheelConfigStore.configuration
        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monitor, targetWindowID: w1) == true)
        let panel = try #require(wheel.activePanel)
        #expect(panel.level == .popUpMenu)
        #expect(panel.glassView.glassStyle == .hud)

        let config = wheel.viewModel.configuration
        #expect(config.sectors.count == 8)
        #expect(config.sectors.allSatisfy {
            if case .moveToPane = $0.action { return true }
            return false
        })
        #expect(config.outerSectors.first?.action == .togglePaneZoom)

        // Bottom capsule keycap tokens & placement
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option])
        #expect(SnapWheelCapsuleKeycaps.tokens(for: combo).prefix(2).elementsEqual(["⌃", "⌥"]))
        #expect(SnapWheelView.capsulePlacement(for: config, selection: .deadZone).isTopAnchored == false)
        #expect(SnapWheelView.capsulePlacement(for: config, selection: .outerRingSubmenu(parentIndex: 4, subIndex: 0, lockedAt: 10)).isTopAnchored == true)

        // Persisted snap-wheel.json remains untouched with classic snapZone defaults
        let reloaded = SnapWheelConfigStore(
            fileURL: harness.workspace.paths.snapWheelConfigURL,
            durableFile: harness.workspace.durableFile,
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset
        )
        _ = try reloaded.load()
        #expect(reloaded.configuration.sectors == beforePersisted.sectors)
        #expect(reloaded.configuration.outerSectors.first?.action == .snapZone(.maximize))
    }

    @Test("T3-P16-PW-18: Mixed multi-display adapts Snap Wheel per cursor screen and Send to lists valid Stage and Display targets (#16 x #17)")
    func pw18MixedMultiDisplaySnapWheelAndSendToTargets() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-18", displays: dualDisplayInfos())
        defer { harness.teardown() }

        let wA = WindowID(81801)
        let wB = WindowID(81802)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8181, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8182, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wA, pid: 8181, title: "DocA", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)], for: 8181)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wB, pid: 8182, title: "TermB", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2050, y: 100, width: 700, height: 500))], for: 8182)

        await harness.start()
        _ = await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStage)
        let stage2 = try await harness.container.stageManager.createStage(name: "Design", mode: .native, switchToNewStage: false)
        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))

        harness.settingsViewModel.setDisplayModeOverride(.native, forStableKey: monA.stableKey)
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }

        // Display A (Native)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monA, targetWindowID: wA) == true)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy {
            if case .snapZone = $0.action { return true }
            return false
        })
        let sendA = try #require(wheel.viewModel.configuration.outerSectors.first(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID }))
        #expect(sendA.subItems.contains(where: { $0.action == .moveToStage(stageID: stage2.id, label: stage2.name) }))
        #expect(sendA.subItems.contains(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monB.stableKey }
            return false
        }))
        wheel.dismiss()

        // Display B (TabStack)
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 2400, y: 500), monitor: monB, targetWindowID: wB) == true)
        #expect(wheel.viewModel.configuration.sectors.allSatisfy {
            if case .moveToPane = $0.action { return true }
            return false
        })
        let sendB = try #require(wheel.viewModel.configuration.outerSectors.first(where: { $0.id == SnapWheelConfiguration.moveToStageSubmenuSectorID }))
        #expect(sendB.subItems.contains(where: { $0.action == .moveToStage(stageID: stage1.id, label: stage1.name) }))
        #expect(sendB.subItems.contains(where: {
            if case let .moveToDisplay(key, _) = $0.action { return key == monA.stableKey }
            return false
        }))
    }

    @Test("T3-P16-PW-19: Opening Window Behavior from Snap Wheel More Actions targets hovered window and preserves Stage ownership when Keep Floating (#15 x #18)")
    func pw19SnapWheelMoreActionsWindowBehaviorPreservesStageOwnership() async throws {
        let w1 = WindowID(81901)
        let w2 = WindowID(81902)
        let (harness, stage1, monitor, _, _) = try await seedTabStackHarness(
            prefix: "pw-19",
            windowSpecs: [
                (w1, 8191, "com.apple.TextEdit", "TextEdit", "FloatTarget.rtf"),
                (w2, 8192, "com.apple.Safari", "Safari", "Stage2Doc")
            ]
        )
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(w2, toStageID: stage2.id, atZIndex: nil)

        let wheel = harness.container.snapWheelController
        defer { wheel.dismiss() }
        #expect(wheel.show(atAppKitPoint: CGPoint(x: 700, y: 500), monitor: monitor, targetWindowID: w1) == true)

        let config = wheel.viewModel.configuration
        let windowIdx = try #require(config.outerSectors.firstIndex(where: {
            $0.id == UUID(uuidString: "51000000-0000-4000-8000-000000000103")!
        }))
        let wbIdx = try #require(config.outerSectors[windowIdx].subItems.firstIndex(where: { $0.action == .openWindowBehaviorPopover }))
        let parentAngle = SnapWheelGeometry.sectorCenterAngle(index: windowIdx, totalSectors: config.outerSectors.count)
        let outerMidR = (config.innerRingRadius + config.outerRingRadius) * 0.5
        let subMidR = config.outerRingRadius + config.submenuBandWidth * 0.5
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: outerMidR * CGFloat(sin(parentAngle)), y: outerMidR * CGFloat(cos(parentAngle))))
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: subMidR * CGFloat(sin(parentAngle)), y: subMidR * CGFloat(cos(parentAngle))))
        let subRange = SnapWheelGeometry.outerSubItemAngleRange(parentIndex: windowIdx, parentCount: config.outerSectors.count, subIndex: wbIdx, subCount: config.outerSectors[windowIdx].subItems.count)
        wheel.handlePointerMoved(localAppKitPoint: CGPoint(x: subMidR * CGFloat(sin(subRange.midAngle)), y: subMidR * CGFloat(cos(subRange.midAngle))))

        let outcome = await wheel.commitSelection()
        if case .execute(.openWindowBehaviorPopover, _) = outcome {} else {
            Issue.record("Expected .openWindowBehaviorPopover execute outcome, got \(outcome)")
        }

        let popover = harness.container.windowBehaviorPopoverController
        defer { popover.dismiss() }
        #expect(popover.isShowing == true)
        #expect(popover.activeContext?.windowID == w1)
        #expect(popover.activePanel?.level == .popUpMenu)

        popover.onApplySessionBehavior?(w1, .keepFloating)
        try await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(w1) == true)

        // Switching to Stage 2 stashes w1 cleanly and keeps it owned by Stage 1
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(w1) == false)
    }

    @Test("T3-P16-PW-20: Shared multi-Stage window appears under every assigned Stage in Switcher; Bring Here vs picking Stage copy behaves deterministically (#19 x #22)")
    func pw20SharedWindowInSwitcherStageCopyVsBringHere() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-20")
        defer { harness.teardown() }

        let wShared = WindowID(82001)
        let wThree = WindowID(82002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8201, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8202, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wShared, pid: 8201, title: "SharedNotes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 700, height: 500), isMain: true, isFocused: true)], for: 8201)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: wThree, pid: 8202, title: "Stage3Term", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 700, height: 500))], for: 8202)

        await harness.start()
        _ = await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage Two", mode: .native, switchToNewStage: false)
        let stage3 = try await harness.container.stageManager.createStage(name: "Stage Three", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(wThree, toStageID: stage3.id, atZIndex: nil)
        try await harness.container.stageManager.setWindowStages(wShared, stageIDs: [stage1.id, stage2.id], showInAllStages: false)
        _ = try await harness.container.stageManager.switchToStage(stage3.id, reason: .userAction)

        let switcher = harness.container.switcherController
        switcher.setGroupingMode(.byStage)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)

        let copies = switcher.flattenedItems.filter { $0.windowID == wShared }
        #expect(Set(copies.compactMap(\.stageID)) == Set([stage1.id, stage2.id]))

        // Pick Stage 2's copy -> jumps directly to Stage 2
        switcher.selectItem(SwitcherItemSelectionKey(windowID: wShared, stageID: stage2.id), interactive: true)
        let committed = await switcher.commitSelection()
        #expect(committed == wShared)
        #expect(harness.container.stageManager.activeStageID == stage2.id)

        // Switch back to Stage 3, open Switcher, pick Stage 1's copy, and invoke Bring Here (⌘⌥B)
        _ = try await harness.container.stageManager.switchToStage(stage3.id, reason: .userAction)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectItem(SwitcherItemSelectionKey(windowID: wShared, stageID: stage1.id), interactive: true)
        let brought = await switcher.bringSelectedWindowToActiveStage()
        #expect(brought == wShared)
        #expect(harness.container.stageManager.activeStageID == stage3.id)
        #expect(harness.container.stageManager.stage(for: stage3.id)?.windows.contains(wShared) == true)
    }

    @Test("T3-P16-PW-21: Current display only + Visible Spaces Only in Switcher isolates Pinned display items across monitors (#20 x #23)")
    func pw21SwitcherCurrentDisplayAndVisibleSpacesIsolatePinnedItems() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-21", displays: dualDisplayInfos())
        defer { harness.teardown() }

        let wMainVis = WindowID(82101)
        let wMainHidden = WindowID(82102)
        let wPinnedVis = WindowID(82103)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8211, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 8212, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMainVis, pid: 8211, title: "MainVisible", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMainHidden, pid: 8211, title: "MainOtherSpace", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 120, width: 700, height: 500))
        ], for: 8211)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPinnedVis, pid: 8212, title: "PinnedMonitorDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 2050, y: 80, width: 700, height: 500))
        ], for: 8212)

        await harness.start()
        _ = await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))
        harness.preferencesStore.pinnedDisplayKeys = [monB.stableKey]
        harness.container.monitorManager.setExcludedAndPinnedKeys(excluded: [], pinned: [monB.stableKey])
        _ = await harness.container.monitorManager.refresh()

        // Space 101 is visible; wMainHidden is on hidden Space 102
        harness.skyLightBridge.configure { state in
            state.windowSpaces[wMainVis] = [101]
            state.windowSpaces[wMainHidden] = [102]
            state.windowSpaces[wPinnedVis] = [101]
        }

        let switcher = harness.container.switcherController
        switcher.setGroupingMode(.byStage)
        switcher.setVisibleSpacesOnly(true)
        switcher.setCurrentDisplayOnly(false)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)

        let allVisibleIDs = Set(switcher.flattenedItems.map(\.windowID))
        #expect(allVisibleIDs == Set([wMainVis, wPinnedVis]))
        // Pinned display item is isolated from Stage groups (stageID == nil / "unassigned")
        let pinnedGroup = try #require(switcher.groups.first(where: { $0.stageID == nil }))
        #expect(pinnedGroup.items.map(\.windowID) == [wPinnedVis])

        // Cursor on Display A + currentDisplayOnly = true -> excludes Pinned Display B
        switcher.pointerLocationProvider = { CGPoint(x: monA.appKitFrame.midX, y: monA.appKitFrame.midY) }
        switcher.setCurrentDisplayOnly(true)
        #expect(switcher.flattenedItems.map(\.windowID) == [wMainVis])

        // Cursor moves to Pinned Display B -> isolates ONLY Pinned Display B items
        switcher.pointerLocationProvider = { CGPoint(x: monB.appKitFrame.midX, y: monB.appKitFrame.midY) }
        switcher.rebuildItems(preserveSelection: false)
        #expect(switcher.flattenedItems.map(\.windowID) == [wPinnedVis])
    }

    @Test("T3-P16-PW-22: Rebinding Switcher to Control-Tab restores system Command-Tab via SymbolicHotKeyGuard and integrates with Standard/European + Cmd+Backtick/LessThan (#21 x #26)")
    func pw22SwitcherControlTabRebindAndEuropeanCycle() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-22", enableLiveInputHooks: true)
        defer { harness.teardown() }

        await harness.start()
        let vm = harness.settingsViewModel
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        let ctrlTab = ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control])
        vm.applySwitcherTriggerPreset(ctrlTab)

        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)
        #expect(harness.container.hotkeyRouter.holdModifiers(for: .showSwitcher) == [.control])

        // Switch keyboard flavor to European and verify system window-cycle combos & Switcher rebind stay coherent
        vm.setShortcutKeyboardFlavor(.european)
        #expect(vm.activeShortcutPreset.keyboardFlavor == .european)
        #expect(vm.shortcutBinding(for: .showSwitcher) == ctrlTab)

        let euroDefault = SystemWindowCycleShortcutResolver.defaultSystemCombo(for: .european)
        let stdDefault = SystemWindowCycleShortcutResolver.defaultSystemCombo(for: .standard)
        #expect(euroDefault.keyCode == UInt16(kVK_ISO_Section))
        #expect(stdDefault.keyCode == UInt16(kVK_ANSI_Grave))
    }

    @Test("T3-P16-PW-23: Shared window on unpinned Display B migrates on disconnect and restores per-Stage frames on reconnect; Pinned display blocks sharing (#22 x #23)")
    func pw23SharedWindowAcrossDisconnectReconnectAndPinnedBlock() async throws {
        let mon1 = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "UUID-MAIN-23",
            hardwareSerial: "MAIN-23",
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 900,
            isMain: true
        )
        let mon2 = E2ELayoutFixtures.makeMonitor(
            displayID: 2,
            index: 2,
            uuid: "UUID-EXT-23",
            hardwareSerial: "EXT-23",
            localizedName: "External",
            appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 900,
            isMain: false
        )
        let s1Frame = CGRect(x: 1520, y: 120, width: 800, height: 600)
        let s2Frame = CGRect(x: 1620, y: 180, width: 920, height: 640)
        let wShared = E2ELayoutFixtures.makeTrackedWindow(
            id: 82301,
            pid: 8231,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "SharedExt",
            frame: s1Frame,
            displayStableKey: mon2.stableKey,
            displayID: 2
        )
        let harness = E2EM6Harness(prefix: "pw-23", monitors: [mon1, mon2], initialWindows: [wShared])
        defer { harness.teardown() }

        let s1 = try await harness.stageManager.createStage(name: "S1", mode: .native, primaryDisplayKey: mon1.stableKey, switchToNewStage: true)
        let s2 = try await harness.stageManager.createStage(name: "S2", mode: .native, primaryDisplayKey: mon1.stableKey, switchToNewStage: false)

        // Pinned display blocks sharing
        let mon2Pinned = MonitorSnapshot(
            displayID: mon2.displayID,
            fingerprint: mon2.fingerprint,
            index: mon2.index,
            localizedName: mon2.localizedName,
            nickname: mon2.nickname,
            frame: mon2.frame,
            visibleFrame: mon2.visibleFrame,
            safeAreaFrame: mon2.safeAreaFrame,
            appKitFrame: mon2.appKitFrame,
            appKitVisibleFrame: mon2.appKitVisibleFrame,
            appKitSafeAreaFrame: mon2.appKitSafeAreaFrame,
            spacingRule: mon2.spacingRule,
            backingScaleFactor: mon2.backingScaleFactor,
            isMain: mon2.isMain,
            isBuiltIn: mon2.isBuiltIn,
            mirroredMasterDisplayID: mon2.mirroredMasterDisplayID,
            isExcluded: mon2.isExcluded,
            isPinned: true
        )
        harness.topologyProvider.setMonitors([mon1, mon2Pinned])
        #expect(harness.stageManager.stageSharingIneligibility(for: wShared.windowID) == .pinnedDisplay)
        await #expect(throws: StageManagerError.windowIneligibleForSharing(wShared.windowID, .pinnedDisplay)) {
            try await harness.stageManager.shareWindow(wShared.windowID, toStageID: s2.id)
        }

        // Unpin -> share across S1 and S2 with distinct per-Stage frames
        harness.topologyProvider.setMonitors([mon1, mon2])
        try await harness.stageManager.setWindowStages(wShared.windowID, stageIDs: [s1.id, s2.id], showInAllStages: false)
        harness.stageManager.updateWindowFrameRecord(wShared.windowID, inStageID: s1.id, frame: PersistedRect(s1Frame), displayKey: mon2.stableKey)
        harness.stageManager.updateWindowFrameRecord(wShared.windowID, inStageID: s2.id, frame: PersistedRect(s2Frame), displayKey: mon2.stableKey)
        _ = try harness.continuityCoordinator.captureCheckpoint(reason: .manual)

        // Disconnect Display B -> window held cleanly without dropping Stage sharing
        harness.topologyProvider.setMonitors([mon1])
        await harness.continuityCoordinator.handleTopologyChange(DisplayTopologyChange(monitors: [mon1], events: [.disconnected(mon2)]))
        #expect(harness.continuityCoordinator.heldWindowCount(forDisplayKey: mon2.stableKey) == 1)
        #expect(harness.stageManager.stagesContaining(windowID: wShared.windowID).count == 2)

        // Reconnect Display B -> reclaimed and Stage switches apply distinct per-Stage frames
        harness.topologyProvider.setMonitors([mon1, mon2])
        await harness.continuityCoordinator.handleTopologyChange(DisplayTopologyChange(monitors: [mon1, mon2], events: [.connected(mon2)]))
        #expect(harness.continuityCoordinator.heldWindowCount(forDisplayKey: mon2.stableKey) == 0)
        #expect(harness.applier.latestFramesByWindow[wShared.windowID] == s1Frame)

        _ = try await harness.stageManager.switchToStage(s2.id, reason: .userAction)
        #expect(harness.applier.latestFramesByWindow[wShared.windowID] == s2Frame)
    }

    @Test("T3-P16-PW-24: Loading Saved Workspace with offline display supports Hold/MoveToPrimary/Skip and respects 7-day Not Connected reminder (#23 x #24)")
    func pw24SavedWorkspaceOfflineDisplayAndSevenDayReminder() async throws {
        let clock = E2EMutableClock()
        let mon1 = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U24-1", hardwareSerial: "M24", localizedName: "Main", isMain: true)
        let mon2 = E2ELayoutFixtures.makeMonitor(displayID: 2, index: 2, uuid: "U24-2", hardwareSerial: "E24", localizedName: "OfflineStudio", appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let harness = E2EM6Harness(
            prefix: "pw-24",
            monitors: [mon1],
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 0.2,
                restoreBrowserTabs: false,
                launchMissingApps: false,
                respectRedLine4Gates: false
            )
        )
        defer { harness.teardown() }

        let historyStore = KnownDisplayHistoryStore(
            fileURL: harness.workspace.paths.rootURL.appendingPathComponent("known-displays.json"),
            durableFile: harness.workspace.durableFile
        )
        try historyStore.reconcileConnectedDisplays([mon1, mon2], now: clock.now)
        try historyStore.reconcileConnectedDisplays([mon1], now: clock.now)
        clock.advance(by: KnownDisplayHistoryStore.sevenDayReminderThreshold + 120)
        let stale = historyStore.staleDisconnectedDisplays(connectedDisplayKeys: [mon1.stableKey], now: clock.now)
        #expect(stale.map({ $0.displayKey }) == [mon2.stableKey])

        let offlineStageID = StageID()
        let setup = SavedSetupRecord(
            name: "DualSetup",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon1, mon2]),
            stages: [
                SavedSetupStageRecord(
                    stageID: offlineStageID,
                    name: "ExternalStage",
                    mode: .native,
                    displayKey: mon2.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.openstage.ext24",
                            appName: "Ext24",
                            titlePattern: "Canvas",
                            frame: PersistedRect(x: 1500, y: 100, width: 700, height: 500)
                        )
                    ]
                )
            ]
        )

        let library = SavedSetupLibrary(paths: harness.workspace.paths, durableFile: harness.workspace.durableFile)
        let manifest = library.previewManifest(for: setup, connectedMonitors: [mon1])
        #expect(manifest.missingDisplayCount == 1)

        let held = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .holdInDisplayHoldingStage)
        #expect(held.heldStageIDs == [offlineStageID])
        #expect(harness.holdingStage.entry(forDisplayKey: mon2.stableKey)?.heldWindows.count == 1)

        let moved = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .moveToPrimary)
        #expect(moved.heldStageIDs.isEmpty)
        #expect(moved.skippedStageIDs.isEmpty)

        let skipped = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .skip)
        #expect(skipped.skippedStageIDs == [offlineStageID])
    }

    // MARK: - PW-25 .. PW-32

    @Test("T3-P16-PW-25: Assigning a single-key Saved Workspace shortcut detects conflict against Switcher or other Workspace single-key bindings (#21 x #24)")
    func pw25SingleKeyWorkspaceShortcutConflictDetection() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-25", enableLiveInputHooks: true)
        defer { harness.teardown() }

        await harness.start()
        let ws1 = try #require(await harness.container.captureSavedWorkspace(name: "WS Alpha"))
        let ws2 = try #require(await harness.container.captureSavedWorkspace(name: "WS Beta"))

        let keyK = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [])
        harness.settingsViewModel.updateWorkspaceHotkey(keyK, id: ws1.id)

        // Conflicts with ws1 when assigning for ws2, but does not self-conflict for ws1
        #expect(harness.settingsViewModel.conflictDescriptionForSavedWorkspace(keyK, excludingWorkspaceID: ws2.id) != nil)
        #expect(harness.settingsViewModel.conflictDescriptionForSavedWorkspace(keyK, excludingWorkspaceID: ws1.id) == nil)

        // Binding a Switcher/action shortcut with same combo also flags conflict for Workspace
        let retileCombo = try #require(harness.settingsViewModel.shortcutBinding(for: .retileStage))
        #expect(harness.settingsViewModel.conflictDescriptionForSavedWorkspace(retileCombo, excludingWorkspaceID: ws2.id) != nil)
        #expect(harness.container.hotkeyRouter.conflictDescription(for: keyK, excluding: .showSwitcher) != nil)
    }

    @Test("T3-P16-PW-26: Saved Workspace Open missing apps launches missing app for NativeStack group and surfaces progress + Undo HUD (#24 x #14)")
    func pw26SavedWorkspaceOpenMissingAppsNativeStackAndUndoHUD() async throws {
        let mon = E2ELayoutFixtures.makeMonitor(displayID: 1, index: 1, uuid: "U26", hardwareSerial: "M26", localizedName: "Main", isMain: true)
        let wExisting = E2ELayoutFixtures.makeTrackedWindow(
            id: 82601,
            pid: 8261,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "ExistingNote",
            frame: CGRect(x: 80, y: 100, width: 920, height: 680),
            displayStableKey: mon.stableKey,
            displayID: 1
        )
        let harness = E2EM6Harness(
            prefix: "pw-26",
            monitors: [mon],
            initialWindows: [wExisting],
            initiallyRunningBundleIDs: ["com.apple.Notes"],
            restoreConfiguration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 1.0,
                readinessPollInterval: .milliseconds(20),
                restoreBrowserTabs: false,
                launchMissingApps: true,
                respectRedLine4Gates: false
            )
        )
        defer { harness.teardown() }

        let groupFrame = CGRect(x: 80, y: 100, width: 920, height: 680)
        let setup = SavedSetupRecord(
            name: "NativeStackWorkspace",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [mon]),
            stages: [
                SavedSetupStageRecord(
                    stageID: StageID(),
                    name: "Coding",
                    mode: .native,
                    displayKey: mon.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Notes",
                            appName: "Notes",
                            titlePattern: "ExistingNote",
                            frame: PersistedRect(groupFrame)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "zsh",
                            frame: PersistedRect(groupFrame),
                            launchPath: "/System/Applications/Utilities/Terminal.app"
                        )
                    ]
                )
            ]
        )

        let wLaunchedID = WindowID(82602)
        let tracker = harness.windowTracker
        harness.appLauncher.setOnLaunch { req in
            await MainActor.run {
                let win = E2ELayoutFixtures.makeTrackedWindow(
                    id: wLaunchedID.rawValue,
                    pid: 8262,
                    bundleIdentifier: req.bundleIdentifier,
                    appName: "Terminal",
                    title: "zsh",
                    frame: CGRect(x: 400, y: 200, width: 640, height: 480),
                    displayStableKey: mon.stableKey,
                    displayID: 1
                )
                tracker.setWindows([wExisting, win])
            }
        }

        let hud = WorkspaceRestoreHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { hud.teardown() }
        var phases: [WorkspaceRestorePhase] = []
        harness.restoreEngine.onProgress = { progress in
            phases.append(progress.phase)
            hud.updateProgress(progress, language: .english)
        }
        hud.onUndo = { [weak engine = harness.restoreEngine] in
            _ = try? await engine?.undoLastRestore()
        }

        let result = try await harness.restoreEngine.restore(setup)
        hud.showResult(result, canUndo: harness.restoreEngine.lastUndoTransaction != nil, language: .english)

        #expect(result.launchedBundleIDs == ["com.apple.Terminal"])
        #expect(result.matchedWindowCount == 2)
        #expect(phases.contains(.launchingApps))
        #expect(phases.contains(.completed))
        #expect(hud.isShowing == true)
        #expect(hud.canUndo == true)

        // Newly launched + existing windows form a NativeTabGroup cleanly at groupFrame
        let nativeController = NativeTabGroupController()
        let group = try nativeController.createGroup(windowIDs: [wExisting.windowID, wLaunchedID], frame: groupFrame, displayStableKey: mon.stableKey)
        #expect(group.windowIDs == [wExisting.windowID, wLaunchedID])

        await hud.triggerUndo()
        #expect(hud.didCompleteUndo == true)
    }

    @Test("T3-P16-PW-27: Settings 4-group UI toggles Standard <-> European, edits 3 tracks (Keyboard/Mouse/Trackpad), and persists via SettingsBackup (#25 x #26)")
    func pw27SettingsFourGroupsAndThreeTrackShortcutsPersist() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-27", enableLiveInputHooks: true)
        defer { harness.teardown() }
        await harness.start()

        #expect(SettingsSidebarGroup.allCases == [.core, .controls, .automation, .system])
        let vm = harness.settingsViewModel
        vm.setShortcutKeyboardFlavor(.european)
        #expect(vm.shortcutBinding(for: .switchToStage1)?.modifiers == [.control, .option])

        let customKey = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .option])
        vm.setShortcutBinding(customKey, for: .retileStage)
        vm.setMouseButtonBinding(buttonNumber: 4, modifiers: [.command], for: .retileStage)
        vm.setTrackpadGestureForAction(.threeFingerSwipeUp, action: .retileStage)

        let backupURL = harness.workspace.rootURL.appendingPathComponent("pw27-3track.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        vm.setShortcutKeyboardFlavor(.standard)
        vm.resetAllSettingsToDefaults()
        _ = try harness.backupCoordinator.importBackup(from: backupURL)

        #expect(vm.activeShortcutPreset.keyboardFlavor == .european)
        #expect(vm.shortcutBinding(for: .retileStage) == customKey)
        #expect(vm.activeShortcutPreset.mouseBinding(for: .retileStage)?.buttonNumber == 4)
        #expect(vm.activeShortcutPreset.gestureBindings.first(where: { $0.action == .retileStage })?.gesture == .threeFingerSwipeUp)
    }

    @Test("T3-P16-PW-28: Apps > Exceptions > Exclude from Staging redacts excluded app titles in AI Staging Prompt Preview without API key (#25 x #28)")
    func pw28AppsExceptionsRedactAIStagingPromptPreviewWithoutKey() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-28")
        defer { harness.teardown() }

        let wSecret = WindowID(82801)
        let wPublic = WindowID(82802)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8281, bundleIdentifier: "com.private.diary", localizedName: "Diary", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: 8282, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSecret, pid: 8281, title: "PrivateMergerNotes-ZX99", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 40, width: 640, height: 480))
        ], for: 8281)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPublic, pid: 8282, title: "OpenStage.swift", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 720, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 8282)

        await harness.start()
        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.private.diary", persist: true)
        await harness.container.windowTracker.refreshAll()

        let aiVM = harness.container.aiStagingPanelController.viewModel
        #expect(aiVM.hasStoredAPIKey == false)
        aiVM.promptText = "Organize my coding windows"

        let preview = try #require(aiVM.buildPromptPreview())
        #expect(preview.fullSerializedPayload.contains("OpenStage.swift"))
        #expect(!preview.fullSerializedPayload.contains("PrivateMergerNotes-ZX99"))
        #expect(!preview.snapshotJSON.contains("PrivateMergerNotes-ZX99"))
        #expect(preview.redactedWindows.contains(where: { $0.bundleIdentifier == "com.private.diary" }))
    }

    @Test("T3-P16-PW-29: Onboarding sandbox selects Standard/European preset, tests Switcher & Snap Wheel, and commits starter Stages cleanly (#26 x #29)")
    func pw29OnboardingSandboxPresetSwitcherSnapWheelAndCommit() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-29", axGranted: true, onboardingCompleted: false)
        defer { harness.teardown() }
        await harness.start()

        let onboardingVM = harness.onboardingViewModel
        let sandbox = OnboardingSandboxState()
        sandbox.switchStage(2)
        sandbox.addStage()
        sandbox.moveCard("safari", toStage: 2)
        sandbox.selectLayoutMode(.tabbedLayout)
        sandbox.triggerSnapSector("rightHalf")
        sandbox.selectKeyboardFlavor(.european)
        sandbox.updateSwitcherQuery("Safari")
        #expect(sandbox.completedTasks == Set(OnboardingSandboxTaskKind.allCases))

        onboardingVM.applyQuickSetupKeyboardFlavor(.european)
        onboardingVM.applyQuickSetupPreset(.openStageDefault)
        onboardingVM.selectedStagesBarEdge = .bottom
        onboardingVM.finishOnboarding()

        #expect(harness.preferencesStore.onboardingCompleted == true)
        #expect(harness.container.hotkeyRouter.currentPreset.keyboardFlavor == .european)
        #expect(harness.preferencesStore.stagesBarConfiguration.edge == .bottom)
        #expect(!harness.container.stageManager.stages.isEmpty)
    }

    @Test("T3-P16-PW-30: MenuBar Window Modes shows Mixed across heterogeneous displays, Rescue Windows recovers stranded windows, and rolling log stays <= 10 MB & redacted (#27 x #23)")
    func pw30MenuBarMixedRescueAndRedactedRollingLog() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-30", displays: dualDisplayInfos())
        defer { harness.teardown() }

        let wStranded = WindowID(83001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8301, bundleIdentifier: "com.private.bank", localizedName: "BankApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStranded, pid: 8301, title: "AccountSecret42", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 640, height: 480), isMain: true, isFocused: true)
        ], for: 8301)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let monA = try #require(monitors.first(where: { $0.displayID == 101 }))
        let monB = try #require(monitors.first(where: { $0.displayID == 202 }))
        harness.settingsViewModel.setDisplayModeOverride(.native, forStableKey: monA.stableKey)
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: monB.stableKey)

        let mixedSnap = MenuBarSnapshot(
            activeStageID: StageID(),
            activeStageName: "Work",
            activeMode: .native,
            connectedDisplayModes: [.native, .tabbedLayout],
            degradationMode: .privateSpace,
            isExposurePaused: false,
            stages: []
        )
        #expect(mixedSnap.isMixedDisplayModes == true)
        #expect(mixedSnap.windowModesSummary == L10n.string("menubar.mode.mixed", fallback: "Mixed"))

        // Rescue stranded TabStack-hidden window
        harness.container.tabStackHiddenWindowIDs.insert(wStranded)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: wStranded)
        let rescueReport = harness.container.rescueAllWindows()
        #expect(rescueReport.restoredTabStackCount >= 1)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wStranded] == 1.0)

        // Rolling log cap & redaction
        #expect(RollingDiagnosticFileLogger.defaultMaxTotalBytes == 10 * 1024 * 1024)
        let redactor = DiagnosticLogRedactor()
        redactor.updateExcludedWindowTitles(["AccountSecret42"])
        let logger = RollingDiagnosticFileLogger(
            directoryURL: harness.workspace.rootURL.appendingPathComponent("Logs", isDirectory: true),
            fileName: "OpenStage.log",
            maxTotalBytes: 4096
        )
        let redactedLine = redactor.redact("Window='AccountSecret42' Bearer tok-secret-abc api_key=sk-test-9999999")
        #expect(!redactedLine.contains("AccountSecret42"))
        #expect(!redactedLine.contains("tok-secret-abc"))
        #expect(!redactedLine.contains("sk-test-9999999"))
        for idx in 0..<25 {
            logger.append(level: "INFO", category: "pw30", message: "\(idx)-\(redactedLine)")
        }
        logger.flush()
        let activeSize = (try FileManager.default.attributesOfItem(atPath: logger.activeFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let rotatedSize = (try? FileManager.default.attributesOfItem(atPath: logger.rotatedFileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        #expect(activeSize + rotatedSize <= 4096)
    }

    @Test("T3-P16-PW-31: Applying AI Staging Change request records Undo snapshot and round-trips alongside Saved Workspaces without leaking Keychain secrets (#28 x #24)")
    func pw31AIStagingChangeRequestUndoAndSavedWorkspacesRoundTrip() async throws {
        let harness = E2EM8AppHarness(prefix: "pw-31", useFakeAITransport: true)
        defer { harness.teardown() }

        let w1 = WindowID(83101)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 8311, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 8311, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 60, width: 820, height: 600), isMain: true, isFocused: true)
        ], for: 8311)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let originalStageIDs = harness.container.stageManager.stages.map(\.id)
        let aiVM = harness.container.aiStagingPanelController.viewModel
        aiVM.selectProvider(.openAI)
        aiVM.saveAPIKey("sk-pw31-keychain-secret-888")
        #expect(aiVM.hasStoredAPIKey == true)

        harness.fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Create AI Stage",
                actions: [.createStage(name: "AI Draft", mode: .native, displayKey: nil, switchToStage: false)]
            )
        )
        harness.fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Refine to Bento AI Stage",
                actions: [.createStage(name: "AI Refined", mode: .bentoBox, displayKey: nil, switchToStage: true)]
            )
        )

        aiVM.promptText = "Organize workspace"
        _ = try #require(await aiVM.submitPrompt())
        aiVM.changeRequestText = "Use Bento Box named AI Refined"
        _ = try #require(await aiVM.submitChangeRequest())
        #expect(aiVM.chatTurnCount == 2)

        let execResult = try #require(await aiVM.confirmPlan())
        #expect(execResult.executedSteps.count == 1)
        #expect(harness.container.stageManager.stages.contains(where: { $0.name == "AI Refined" }))
        #expect(aiVM.canUndo == true)

        let savedWS = try #require(await harness.container.captureSavedWorkspace(name: "PostAI"))
        #expect(savedWS.name == "PostAI")

        // Export SettingsBackup and verify zero Keychain secret leakage
        let backupURL = harness.workspace.rootURL.appendingPathComponent("pw31-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)
        let backupText = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!backupText.contains("sk-pw31-keychain-secret-888"))

        // Undo AI execution cleanly restores prior Stages while keeping Saved Workspace & Keychain intact
        let undo = try #require(await aiVM.undoLastExecution())
        #expect(undo.restoredStageCount >= 1)
        #expect(harness.container.stageManager.stages.map(\.id) == originalStageIDs)
        #expect(harness.container.savedSetupLibrary.setup(id: savedWS.id) != nil)
        aiVM.refreshKeychainStatus()
        #expect(aiVM.hasStoredAPIKey == true)
    }

    @Test("T3-P16-PW-32: Cross-artifact parity across Info.plist, Localizable.strings, READMEs, site HTML, llms*.txt, and deploy-pages.yml (#30 x #31 x #32)")
    func pw32CrossArtifactVersionL10nAndSiteRepoParity() throws {
        let root = repoRootURL()
        let infoURL = E2EM8AppHarness.repositoryResourcesURL().appendingPathComponent("Info.plist")
        let infoData = try Data(contentsOf: infoURL)
        let infoDict = try #require(try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any])
        #expect(infoDict["CFBundleShortVersionString"] as? String == "0.0.1")
        #expect(infoDict["CFBundleVersion"] as? String == "1")
        #expect(infoDict["CFBundleIdentifier"] as? String == "com.openstage.macos")

        let locDir = E2EM8AppHarness.repositoryLocalizationsURL()
        let en = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [locDir]))
        let zh = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [locDir]))
        #expect(!en.isEmpty)
        #expect(Set(en.keys) == Set(zh.keys))

        let readmeEn = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        let readmeZh = try String(contentsOf: root.appendingPathComponent("README.zh-CN.md"), encoding: .utf8)
        let contributing = try String(contentsOf: root.appendingPathComponent("CONTRIBUTING.md"), encoding: .utf8)
        let license = try String(contentsOf: root.appendingPathComponent("LICENSE"), encoding: .utf8)
        let workflow = try String(contentsOf: root.appendingPathComponent(".github/workflows/deploy-pages.yml"), encoding: .utf8)

        let indexHTML = try String(contentsOf: root.appendingPathComponent("site/index.html"), encoding: .utf8)
        let docsHTML = try String(contentsOf: root.appendingPathComponent("site/docs.html"), encoding: .utf8)
        let llmsEn = try String(contentsOf: root.appendingPathComponent("site/llms.txt"), encoding: .utf8)
        let llmsZh = try String(contentsOf: root.appendingPathComponent("site/llms-zh.txt"), encoding: .utf8)

        #expect(license.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(license.contains("Version 3"))
        #expect(workflow.contains("path: site"))
        #expect(indexHTML.contains("lang=\"zh-Hans\""))

        let repoURL = "https://github.com/sbraveyoung/openstage"
        for artifact in [readmeEn, readmeZh, contributing, indexHTML, docsHTML, llmsEn, llmsZh] {
            #expect(artifact.contains(repoURL))
            #expect(!artifact.lowercased().contains("paddle.com"))
        }
        for readme in [readmeEn, readmeZh] {
            #expect(readme.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) == "# OpenStage")
        }
        for versioned in [indexHTML, docsHTML, llmsEn, llmsZh] {
            #expect(versioned.contains("v0.0.1"))
        }
    }
}
