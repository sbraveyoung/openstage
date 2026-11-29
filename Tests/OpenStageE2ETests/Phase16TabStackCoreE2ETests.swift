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
import os
import Testing

@Suite("Phase 16: TabStack Core UX & Ghost-Tab Pruning E2E Tests (#1-#7)", .serialized)
@MainActor
struct Phase16TabStackCoreE2ETests {

    // MARK: - Helpers

    private func twoPanePreset(
        id: UUID = UUID(),
        name: String = "Two Pane Test",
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

    private func fourPaneAsymmetricPreset(
        id: UUID = UUID(),
        isLockedStructure: Bool = false
    ) -> BentoPreset {
        BentoPreset(
            id: id,
            name: "Asymmetric 4-Pane",
            isBuiltIn: false,
            isLockedStructure: isLockedStructure,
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
                frame: CGRect(x: 60 + idx * 40, y: 80 + idx * 30, width: 720, height: 540),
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

    // MARK: - Feature #1: Empty Pane Frosted Placeholder (Tier 1 & Tier 2)

    @Test("T1-P16-F01-01: Empty TabStack pane renders full-size frosted placeholder below tab bar with bilingual copy")
    func tier1EmptyPanePlaceholderFullContentAndBilingualL10n() async throws {
        let (harness, _, _, _, preset) = try await seedTabStackHarness(prefix: "t1-f01-01")
        defer { harness.teardown() }

        let overlay = harness.container.presetPaneTabOverlayController
        let paneIDs = preset.rootNode.allPaneIDs
        #expect(paneIDs.count == 2)
        for paneID in paneIDs {
            let placeholder = try #require(overlay.emptyPlaceholderModels[paneID])
            let panel = try #require(overlay.emptyPlaceholderPanels[paneID])
            #expect(placeholder.launcherState.isEmpty == true)
            #expect(placeholder.cgContentFrame.width > 100)
            #expect(placeholder.cgContentFrame.height > 100)
            #expect(panel.level.rawValue < NSWindow.Level.floating.rawValue)
            #expect(placeholder.canRemovePane == true)
        }

        for lang in [AppLanguage.english, .simplifiedChinese] {
            let dragStr = harness.localizedString("overlay.empty_pane.drag_window_here", language: lang)
            let launchStr = harness.localizedString("overlay.empty_pane.launch_app_here", language: lang)
            #expect(!dragStr.isEmpty && dragStr != "overlay.empty_pane.drag_window_here")
            #expect(!launchStr.isEmpty && launchStr != "overlay.empty_pane.launch_app_here")
        }
    }

    @Test("T1-P16-F01-02: InstalledApplicationCatalog filters app candidates case-insensitively and tracks launcher state")
    func tier1LauncherCatalogCaseInsensitiveSearch() {
        let catalog = InstalledApplicationCatalog.shared
        catalog.loadIfNeeded()
        let lower = catalog.search("finder")
        let upper = catalog.search("FINDER")
        #expect(!lower.isEmpty)
        #expect(lower.map(\.bundleIdentifier) == upper.map(\.bundleIdentifier))
        #expect(lower.contains(where: { $0.bundleIdentifier.lowercased() == "com.apple.finder" }))

        let state = EmptyPaneLauncherState(
            isEmpty: true,
            suggestedBundleIDs: ["com.apple.Safari", "com.apple.Terminal"],
            pendingLaunchBundleID: "com.apple.Safari"
        )
        #expect(state.pendingLaunchBundleID == "com.apple.Safari")
        #expect(state.suggestedBundleIDs.count == 2)
    }

    @Test("T1-P16-F01-03: Launching an app from empty pane sets pendingLaunchBundleID and routes new window into that pane")
    func tier1EmptyPaneLaunchRoutesWindowIntoTargetPane() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(prefix: "t1-f01-03", preset: preset)
        defer { harness.teardown() }

        let overlay = harness.container.presetPaneTabOverlayController
        overlay.triggerLaunchApp(paneID: pane2, bundleID: "com.apple.Safari")

        let pendingState = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane2])
        #expect(pendingState.launcherState.pendingLaunchBundleID == "com.apple.Safari")
        #expect(overlay.emptyPlaceholderModels[pane2]?.launcherState.pendingLaunchBundleID == "com.apple.Safari")

        let safariPID: pid_t = 7103
        let safariWID = WindowID(71031)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: safariPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: safariWID, pid: safariPID, title: "Start Page", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: safariPID)

        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updatedPane2 = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane2])
        #expect(updatedPane2.windowIDs == [safariWID])
        #expect(updatedPane2.launcherState.pendingLaunchBundleID == nil)
        #expect(updatedPane2.launcherState.isEmpty == false)
        #expect(overlay.emptyPlaceholderModels[pane2] == nil)
        #expect(overlay.emptyPlaceholderModels[pane1] != nil)
    }

    @Test("T1-P16-F01-04: consumePendingLaunch assigns single-window app into target pane while keeping sibling empty pane")
    func tier1ConsumePendingLaunchMovesSingleWindowAndClearsPlaceholder() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        var paneStates = solver.initialPaneStates(for: preset)

        _ = try solver.launchAppInEmptyPane(bundleID: "com.apple.Terminal", paneID: pane2, paneStates: &paneStates)
        let existingWID = WindowID(71041)
        let claimedPane = solver.consumePendingLaunch(forBundleID: "com.apple.terminal", windowID: existingWID, paneStates: &paneStates)
        #expect(claimedPane == pane2)
        #expect(paneStates[pane2]?.windowIDs == [existingWID])
        #expect(paneStates[pane2]?.launcherState.isEmpty == false)
        #expect(paneStates[pane2]?.launcherState.pendingLaunchBundleID == nil)
        #expect(paneStates[pane1]?.windowIDs.isEmpty == true)
        #expect(paneStates[pane1]?.launcherState.isEmpty == true)
    }

    @Test("T1-P16-F01-05: Removing an empty pane in unlocked multi-pane layout removes pane and supports LayoutUndo")
    func tier1RemoveEmptyPaneUnlockedAndUndoRestores() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t1-f01-05", preset: preset)
        defer { harness.teardown() }

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.emptyPlaceholderModels.count == 2)
        overlay.triggerRemovePane(paneID: pane2)
        try await Task.sleep(for: .milliseconds(60))

        let updatedPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        #expect(updatedPreset.rootNode.paneCount == 1)
        #expect(updatedPreset.rootNode.allPaneIDs == [pane1])
        #expect(overlay.emptyPlaceholderModels[pane2] == nil)
        #expect(overlay.emptyPlaceholderModels[pane1]?.canRemovePane == false)

        await harness.container.dispatchShortcutAction(.undoLayout)
        let restoredPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        #expect(restoredPreset.rootNode.paneCount == 2)
        #expect(Set(restoredPreset.rootNode.allPaneIDs) == Set([pane1, pane2]))
    }

    @Test("T2-P16-F01-01: Last remaining pane disables remove button and rejects removePane")
    func tier2SinglePaneCannotBeRemoved() throws {
        let paneID = UUID()
        let singlePreset = BentoPreset(
            name: "Single",
            isLockedStructure: false,
            rootNode: .pane(id: paneID, title: "Only", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solver = BentoLayoutSolver()
        var paneStates = solver.initialPaneStates(for: singlePreset)
        var mutablePreset = singlePreset
        #expect(throws: BentoLayoutError.cannotRemoveLastPane) {
            try solver.removePane(paneID, from: &mutablePreset, paneStates: &paneStates)
        }

        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        let solved = solver.solve(preset: singlePreset, in: CGRect(x: 0, y: 0, width: 1200, height: 800), paneStates: paneStates)
        overlay.show(layout: solved, primaryDisplayHeight: 900)
        #expect(overlay.emptyPlaceholderModels[paneID]?.canRemovePane == false)
    }

    @Test("T2-P16-F01-02: Locked preset hides remove action and rejects removePane with structureLocked")
    func tier2LockedStructureRejectsRemoveEmptyPane() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let lockedPreset = twoPanePreset(isLockedStructure: true, pane1ID: pane1, pane2ID: pane2)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t2-f01-02", preset: lockedPreset)
        defer { harness.teardown() }

        let overlay = harness.container.presetPaneTabOverlayController
        #expect(overlay.emptyPlaceholderModels[pane1]?.isLockedStructure == true)
        #expect(overlay.emptyPlaceholderModels[pane1]?.canRemovePane == false)

        overlay.triggerRemovePane(paneID: pane2)
        try await Task.sleep(for: .milliseconds(40))
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode.paneCount == 2)

        let solver = BentoLayoutSolver()
        var mutable = lockedPreset
        var states = solver.initialPaneStates(for: lockedPreset)
        #expect(throws: BentoLayoutError.structureLocked(presetID: lockedPreset.id)) {
            try solver.removePane(pane2, from: &mutable, paneStates: &states)
        }
    }

    @Test("T2-P16-F01-03: Launcher search with unmatched query returns empty safely and whitespace returns full catalog")
    func tier2LauncherSearchEmptyAndNoMatch() {
        let catalog = InstalledApplicationCatalog.shared
        catalog.loadIfNeeded()
        let none = catalog.search("__nonexistent_openstage_app_query_999__")
        #expect(none.isEmpty)
        let allViaSpaces = catalog.search("   ")
        #expect(allViaSpaces.count == catalog.applications.count)
    }

    @Test("T2-P16-F01-04: Window from unrelated bundle does not consume pendingLaunchBundleID")
    func tier2UnrelatedBundleDoesNotConsumePendingLaunch() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        var paneStates = solver.initialPaneStates(for: preset)

        _ = try solver.launchAppInEmptyPane(bundleID: "com.apple.Safari", paneID: pane2, paneStates: &paneStates)
        let notesWID = WindowID(72014)
        solver.reconcileWindows([(notesWID, "com.apple.Notes")], preset: preset, paneStates: &paneStates)

        #expect(paneStates[pane2]?.launcherState.pendingLaunchBundleID == "com.apple.Safari")
        #expect(paneStates[pane2]?.windowIDs.contains(notesWID) == false)
        #expect(paneStates[pane1]?.windowIDs == [notesWID])
    }

    @Test("T2-P16-F01-05: showEmptyPaneCloseButton == false disables placeholder close button and persists across SettingsBackup")
    func tier2ShowEmptyPaneCloseButtonFalseAndBackupRoundTrip() async throws {
        let (harness, _, _, _, preset) = try await seedTabStackHarness(prefix: "t2-f01-05")
        defer { harness.teardown() }

        harness.preferencesStore.bentoShowEmptyPaneCloseButton = false
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = harness.container.presetPaneTabOverlayController
        let paneID = try #require(preset.rootNode.allPaneIDs.first)
        let placeholder = try #require(overlay.emptyPlaceholderModels[paneID])
        #expect(placeholder.canRemovePane == true)
        #expect(placeholder.showCloseButton == false)

        let backupURL = harness.workspace.rootURL.appendingPathComponent("f01-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)
        harness.preferencesStore.bentoShowEmptyPaneCloseButton = true
        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.bentoShowEmptyPaneCloseButton == false)
    }

    // MARK: - Feature #2: Dual-Target Drag Overlay (Tier 1 & Tier 2)

    @Test("T1-P16-F02-01: Pane body resolves Join as Tab, dashed swap rect resolves Drop to Swap, and overlay previews both")
    func tier1DualTargetOverlayJoinAndSwap() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solver = BentoLayoutSolver()
        let solved = solver.solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1200, height: 800), paneStates: [:])
        let targetPane = try #require(solved.pane(id: pane2))

        // Center above swap zone -> Join as Tab with showSwapZone == true
        let centerTopPoint = CGPoint(x: targetPane.contentFrame.midX, y: targetPane.contentFrame.minY + targetPane.contentFrame.height * 0.35)
        let joinRes = TabStackDropZoneResolver.resolve(
            point: centerTopPoint,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.20,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(joinRes.highlight == .joinAsTab)
        #expect(joinRes.target == .joinAsTab(paneID: pane2))
        #expect(joinRes.showSwapZone == true)

        // Dashed swap rect -> Swap
        let swapRect = TabStackDropZoneResolver.dashedSwapZoneRect(for: targetPane.contentFrame)
        let swapRes = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: swapRect.midX, y: swapRect.midY),
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.20,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(swapRes.highlight == .swap)
        #expect(swapRes.target == .swap(sourcePaneID: pane1, targetPaneID: pane2))

        let dropOverlay = TabStackDropOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { dropOverlay.teardown() }
        dropOverlay.showDropPreview(for: swapRes, pane: targetPane, primaryDisplayHeight: 900, language: .english)
        #expect(dropOverlay.activeModel?.paneID == pane2)
        #expect(dropOverlay.activeModel?.resolution == swapRes)
    }

    @Test("T1-P16-F02-02: Edge band resolves directional Split preview with live Split % rect")
    func tier1DualTargetEdgeSplitPreviewRect() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solved = BentoLayoutSolver().solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1200, height: 800), paneStates: [:])
        let targetPane = try #require(solved.pane(id: pane2))

        let leftEdgePoint = CGPoint(x: targetPane.contentFrame.minX + 8, y: targetPane.contentFrame.midY)
        let splitRes = TabStackDropZoneResolver.resolve(
            point: leftEdgePoint,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.25,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(splitRes.highlight == .split)
        #expect(splitRes.splitZonePercent == 25)
        if case let .split(targetID, axis, slot, ratio, _) = splitRes.target {
            #expect(targetID == pane2)
            #expect(axis == .horizontal)
            #expect(slot == .first)
            #expect(ratio == 0.5)
        } else {
            Issue.record("Expected .split target")
        }
        #expect(abs(splitRes.previewCGFrame.width - targetPane.frame.width * 0.5) <= 2.0)

        let dropOverlay = TabStackDropOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { dropOverlay.teardown() }
        dropOverlay.showDropPreview(for: splitRes, pane: targetPane, primaryDisplayHeight: 900, language: .english)
        let localRect = try #require(dropOverlay.activeModel?.splitPreviewLocalRect)
        #expect(localRect.width > 0 && localRect.height > 0)
    }

    @Test("T1-P16-F02-03: Dropping via Join as Tab merges dragged window into target pane and clears overlays")
    func tier1DualDragJoinAsTabExecutesMergeAndClearsOverlay() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(72031)
        let w2 = WindowID(72032)
        let (harness, _, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f02-03",
            preset: preset,
            windowSpecs: [
                (w1, 7203, "com.apple.Safari", "Safari", "S1"),
                (w2, 7204, "com.apple.Terminal", "Terminal", "T1")
            ]
        )
        defer { harness.teardown() }

        let sourcePane = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs.contains(w1) })?.id)
        let targetPane = (sourcePane == pane1) ? pane2 : pane1
        let targetSolved = try #require(
            harness.container.presetPaneTabOverlayController.activeModels[targetPane]?.cgTabBarFrame
        )
        let primaryHeight = monitor.frame.height
        let appKitPt = CGPoint(x: targetSolved.midX, y: primaryHeight - targetSolved.midY)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: sourcePane,
            windowID: w1,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights[targetPane] == .mergeTab)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: sourcePane,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights.isEmpty)
        let mergedTabs = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[targetPane]?.windowIDs ?? []
        #expect(Set(mergedTabs) == Set([w1, w2]))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[targetPane]?.activeWindowID == w1)
    }

    @Test("T1-P16-F02-04: Dropping with Option pressed swaps active windows between panes without changing split tree")
    func tier1DualDragOptionSwapExchangesActiveWindows() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(72041)
        let w2 = WindowID(72042)
        let (harness, stage, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f02-04",
            preset: preset,
            windowSpecs: [
                (w1, 7205, "com.apple.Safari", "Safari", "S1"),
                (w2, 7206, "com.apple.Terminal", "Terminal", "T1")
            ]
        )
        defer { harness.teardown() }

        let beforePane1Active = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID
        let beforePane2Active = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane2]?.activeWindowID
        #expect(beforePane1Active != beforePane2Active)

        let pane2CG = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pane2])
        let appKitPt = CGPoint(x: pane2CG.midX, y: monitor.frame.height - pane2CG.midY)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: pane1,
            windowID: try #require(beforePane1Active),
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: true
        )

        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == beforePane2Active)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane2]?.activeWindowID == beforePane1Active)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode.paneCount == 2)
    }

    @Test("T1-P16-F02-05: Dragging sole tab shows Source Pane Closes hint and removes empty source pane on drop")
    func tier1SourcePaneClosesOnLastTabDragOut() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(72051)
        let w2 = WindowID(72052)
        let (harness, stage, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f02-05",
            preset: preset,
            windowSpecs: [
                (w1, 7207, "com.apple.Safari", "Safari", "S1"),
                (w2, 7208, "com.apple.Terminal", "Terminal", "T1")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.bentoKeepEmptyPaneOnLastClose = false
        let srcPaneID = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs == [w1] })?.id)
        let dstPaneID = (srcPaneID == pane1) ? pane2 : pane1
        let dstStrip = try #require(harness.container.presetPaneTabOverlayController.activeModels[dstPaneID]?.cgTabBarFrame)
        let appKitPt = CGPoint(x: dstStrip.midX, y: monitor.frame.height - dstStrip.midY)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: srcPaneID,
            windowID: w1,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel?.resolution.sourcePaneWillClose == true)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: srcPaneID,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        let updatedPreset = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        #expect(updatedPreset.rootNode.paneCount == 1)
        #expect(updatedPreset.rootNode.allPaneIDs == [dstPaneID])
    }

    @Test("T2-P16-F02-01: splitDropZoneFraction clamps to [0.0, 0.40] and 0.0 suppresses all edge Split targets")
    func tier2SplitDropZoneFractionClampingAndZeroSuppression() throws {
        let ws = E2ETempWorkspace(prefix: "t2-f02-01")
        defer { ws.cleanup() }
        let prefs = SettingsPreferencesStore(userDefaults: ws.userDefaults)
        prefs.bentoSplitDropZoneFraction = -0.2
        #expect(prefs.bentoSplitDropZoneFraction == 0.0)
        prefs.bentoSplitDropZoneFraction = 0.85
        #expect(prefs.bentoSplitDropZoneFraction == 0.40)

        let paneID = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: paneID, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let solved = BentoLayoutSolver().solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1000, height: 700), paneStates: [:])
        let pane = try #require(solved.pane(id: paneID))

        let edgePoint = CGPoint(x: pane.contentFrame.minX + 1, y: pane.contentFrame.midY)
        let res = TabStackDropZoneResolver.resolve(
            point: edgePoint,
            in: pane,
            isLockedStructure: false,
            sourcePaneID: UUID(),
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: true,
            splitDropZoneFraction: 0.0,
            swapDropZoneEnabled: true,
            optionPressed: false
        )
        #expect(res.splitZonePercent == 0)
        #expect(res.highlight == .joinAsTab)
    }

    @Test("T2-P16-F02-02: swapDropZoneEnabled == false hides Swap target unless Option modifier is held")
    func tier2SwapDropZoneDisabledAndOptionOverride() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solved = BentoLayoutSolver().solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1000, height: 700), paneStates: [:])
        let targetPane = try #require(solved.pane(id: pane2))
        let swapRect = TabStackDropZoneResolver.dashedSwapZoneRect(for: targetPane.contentFrame)
        let pt = CGPoint(x: swapRect.midX, y: swapRect.midY)

        let disabledRes = TabStackDropZoneResolver.resolve(
            point: pt,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.20,
            swapDropZoneEnabled: false,
            optionPressed: false
        )
        #expect(disabledRes.showSwapZone == false)
        #expect(disabledRes.highlight == .joinAsTab)

        let optionRes = TabStackDropZoneResolver.resolve(
            point: pt,
            in: targetPane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 2,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.20,
            swapDropZoneEnabled: false,
            optionPressed: true
        )
        #expect(optionRes.showSwapZone == true)
        #expect(optionRes.highlight == .swap)
    }

    @Test("T2-P16-F02-03: Locked structure resolves splitRejectedLocked and rejects edge split drop")
    func tier2LockedStructureRejectsSplitDrop() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let locked = twoPanePreset(isLockedStructure: true, pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(72231)
        let w2 = WindowID(72232)
        let (harness, stage, monitor, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f02-03",
            preset: locked,
            windowSpecs: [
                (w1, 7223, "com.apple.Safari", "Safari", "S1"),
                (w2, 7224, "com.apple.Terminal", "Terminal", "T1")
            ]
        )
        defer { harness.teardown() }

        let srcPane = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.first(where: { $0.windowIDs == [w1] })?.id)
        let dstPane = (srcPane == pane1) ? pane2 : pane1
        let dstFrame = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[dstPane])
        let edgeAppKit = CGPoint(x: dstFrame.maxX - 4, y: monitor.frame.height - dstFrame.midY)

        harness.container.handleTabDualDragChanged(
            sourcePaneID: srcPane,
            windowID: w1,
            globalAppKitPoint: edgeAppKit,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel?.resolution.highlight == .splitRejectedLocked)
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights[dstPane] == .splitRejectedLocked)

        await harness.container.handleTabDualDragEnded(
            sourcePaneID: srcPane,
            windowID: w1,
            sourceIndex: 0,
            translation: .zero,
            globalAppKitPoint: edgeAppKit,
            optionPressed: false
        )
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode.paneCount == 2)
    }

    @Test("T2-P16-F02-04: Dragging onto self pane never enables Swap or Source Pane Closes")
    func tier2SelfPaneNeverSwapsOrCloses() throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let solved = BentoLayoutSolver().solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1000, height: 700), paneStates: [:])
        let pane = try #require(solved.pane(id: pane1))
        let swapRect = TabStackDropZoneResolver.dashedSwapZoneRect(for: pane.contentFrame)

        let res = TabStackDropZoneResolver.resolve(
            point: CGPoint(x: swapRect.midX, y: swapRect.midY),
            in: pane,
            isLockedStructure: false,
            sourcePaneID: pane1,
            sourcePaneWindowCount: 1,
            keepEmptyPaneOnLastClose: false,
            splitDropZoneFraction: 0.20,
            swapDropZoneEnabled: true,
            optionPressed: true
        )
        #expect(res.showSwapZone == false)
        #expect(res.sourcePaneWillClose == false)
        #expect(res.highlight == .joinAsTab)
    }

    @Test("T2-P16-F02-05: Cancelling drag dismisses TabStackDropOverlayController and clears dropHighlights")
    func tier2DragCancelDismissesDropOverlays() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let w1 = WindowID(72251)
        let w2 = WindowID(72252)
        let (harness, _, monitor, _, _) = try await seedTabStackHarness(
            prefix: "t2-f02-05",
            preset: preset,
            windowSpecs: [
                (w1, 7225, "com.apple.Safari", "Safari", "S1"),
                (w2, 7226, "com.apple.Terminal", "Terminal", "T1")
            ]
        )
        defer { harness.teardown() }

        let pane2Frame = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pane2])
        let appKitPt = CGPoint(x: pane2Frame.midX, y: monitor.frame.height - pane2Frame.midY)
        harness.container.handleTabDualDragChanged(
            sourcePaneID: pane1,
            windowID: w1,
            globalAppKitPoint: appKitPt,
            optionPressed: false
        )
        #expect(harness.container.tabStackDropOverlayController.activeModel != nil)
        #expect(!harness.container.presetPaneTabOverlayController.dropHighlights.isEmpty)

        let cancelEvent = DragInteractionEvent(
            kind: .cancelled,
            location: CGPoint(x: pane2Frame.midX, y: pane2Frame.midY),
            startLocation: CGPoint(x: 100, y: 100),
            window: DraggedWindowCandidate(windowID: w1.rawValue, frame: pane2Frame),
            modifiers: [],
            edgeProximity: nil
        )
        harness.container.handleDragEvent(cancelEvent)

        #expect(harness.container.tabStackDropOverlayController.activeModel == nil)
        #expect(harness.container.presetPaneTabOverlayController.dropHighlights.isEmpty)
    }

    // MARK: - Feature #3: Ghost Frame Divider Metadata (Tier 1 & Tier 2)

    @Test("T1-P16-F03-01: Ghost resize preview populates appName, bundleIdentifier, label, and live WxH without premature AX writes")
    func tier1GhostPreviewPopulatesMetadataWithoutPrematureAXWrites() async throws {
        let splitID = UUID()
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2, splitID: splitID)
        let w1 = WindowID(73011)
        let w2 = WindowID(73012)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f03-01",
            preset: preset,
            windowSpecs: [
                (w1, 7301, "com.apple.Safari", "Safari", "Docs Page"),
                (w2, 7302, "com.apple.Terminal", "Terminal", "zsh")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.ghostFramePreviewEnabled = true
        let initialAXWrites = harness.axClient.setFrameHistory.count
        let resizeOverlay = harness.container.bspResizeOverlayController
        #expect(resizeOverlay.activeModels[splitID] != nil)

        resizeOverlay.beginDrag(splitID: splitID)
        let nextRatio = resizeOverlay.updateDrag(splitID: splitID, cgDelta: CGSize(width: 120, height: 0))
        #expect(nextRatio != nil)

        let ghostModels = harness.container.bspResizeGhostOverlayController.activeModels
        #expect(ghostModels.count == 2)
        #expect(ghostModels.contains { (model: BSPResizeGhostRectModel) in model.appName == "Safari" && model.bundleIdentifier == "com.apple.Safari" && model.label == "Docs Page" && model.cgFrame.width > 0 && model.cgFrame.height > 0 })
        #expect(ghostModels.contains { (model: BSPResizeGhostRectModel) in model.appName == "Terminal" && model.bundleIdentifier == "com.apple.Terminal" && model.label == "zsh" && model.cgFrame.width > 0 && model.cgFrame.height > 0 })
        #expect(harness.axClient.setFrameHistory.count == initialAXWrites)
    }

    @Test("T1-P16-F03-02: Resizing secondary divider in 3-pane Bento Trio leaves primary pane frame untouched")
    func tier1TrioDividerResizesOnlyAdjacentPanes() async throws {
        let pPrimary = UUID()
        let pTopRight = UUID()
        let pBotRight = UUID()
        let outerSplit = UUID()
        let innerSplit = UUID()
        let trio = BentoPreset(
            id: UUID(),
            name: "Trio",
            isLockedStructure: false,
            rootNode: .split(
                id: outerSplit,
                axis: .horizontal,
                ratio: 0.6,
                first: .pane(id: pPrimary, title: "Primary", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    id: innerSplit,
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: pTopRight, title: "Ref", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: pBotRight, title: "Term", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "t1-f03-02", preset: trio)
        defer { harness.teardown() }

        let beforePrimary = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pPrimary])
        let beforeTopRight = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pTopRight])
        let beforeBotRight = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pBotRight])

        await harness.container.commitSplitResize(splitID: innerSplit, ratio: 0.3)

        let afterPrimary = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pPrimary])
        let afterTopRight = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pTopRight])
        let afterBotRight = try #require(harness.container.presetPaneTabOverlayController.paneFramesCGByID[pBotRight])

        #expect(afterPrimary == beforePrimary)
        #expect(afterTopRight.height < beforeTopRight.height)
        #expect(afterBotRight.height > beforeBotRight.height)
    }

    @Test("T1-P16-F03-03: Independent horizontal and vertical splits in 4-pane grid preserve independent ratios")
    func tier1IndependentFourPaneSplitRatios() async throws {
        let hSplit = UUID()
        let vSplitA = UUID()
        let vSplitB = UUID()
        let quad = BentoPreset(
            id: UUID(),
            name: "Quad",
            isLockedStructure: false,
            rootNode: .split(
                id: hSplit,
                axis: .horizontal,
                ratio: 0.5,
                first: .split(
                    id: vSplitA,
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: UUID(), title: "TL", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: UUID(), title: "BL", pinnedBundleIDs: [], activeTabIndex: 0)
                ),
                second: .split(
                    id: vSplitB,
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: UUID(), title: "TR", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: UUID(), title: "BR", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t1-f03-03", preset: quad)
        defer { harness.teardown() }

        await harness.container.commitSplitResize(splitID: vSplitA, ratio: 0.28)
        let saved = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        let solved = BentoLayoutSolver().solve(preset: saved, in: CGRect(x: 0, y: 0, width: 1000, height: 800), paneStates: [:])
        let handleA = try #require(solved.splitHandles.first(where: { $0.splitID == vSplitA }))
        let handleB = try #require(solved.splitHandles.first(where: { $0.splitID == vSplitB }))
        let handleH = try #require(solved.splitHandles.first(where: { $0.splitID == hSplit }))

        #expect(abs(handleA.ratio - 0.28) < 0.001)
        #expect(abs(handleB.ratio - 0.5) < 0.001)
        #expect(abs(handleH.ratio - 0.5) < 0.001)
    }

    @Test("T1-P16-F03-04: Ending divider drag dismisses ghost panels, commits final AX frames, and supports undo")
    func tier1EndDragCommitsAXFramesAndRecordsUndo() async throws {
        let splitID = UUID()
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2, splitID: splitID)
        let w1 = WindowID(73041)
        let w2 = WindowID(73042)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f03-04",
            preset: preset,
            windowSpecs: [
                (w1, 7304, "com.apple.Safari", "Safari", "LeftDoc"),
                (w2, 7305, "com.apple.Terminal", "Terminal", "RightTerm")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.ghostFramePreviewEnabled = true
        let resizeOverlay = harness.container.bspResizeOverlayController
        resizeOverlay.beginDrag(splitID: splitID)
        _ = resizeOverlay.updateDrag(splitID: splitID, cgDelta: CGSize(width: 140, height: 0))
        #expect(harness.container.bspResizeGhostOverlayController.isShowing == true)

        let committedRatio = resizeOverlay.endDrag(splitID: splitID, cgDelta: CGSize(width: 140, height: 0))
        #expect(committedRatio != nil)
        try await Task.sleep(for: .milliseconds(60))

        #expect(harness.container.bspResizeGhostOverlayController.isShowing == false)
        let leftFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w1 })?.frame)
        let rightFrame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == w2 })?.frame)
        #expect(leftFrame.width > rightFrame.width)

        await harness.container.dispatchShortcutAction(.undoLayout)
        let restored = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        if case let .split(_, _, ratio, _, _) = restored.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected split node restored")
        }
    }

    @Test("T1-P16-F03-05: Live resize mode disables ghost panels and applies AX frames directly")
    func tier1LiveResizeAppliesFramesWithoutGhostOverlay() async throws {
        let splitID = UUID()
        let preset = twoPanePreset(splitID: splitID)
        let w1 = WindowID(73051)
        let w2 = WindowID(73052)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f03-05",
            preset: preset,
            windowSpecs: [
                (w1, 7306, "com.apple.Safari", "Safari", "S"),
                (w2, 7307, "com.apple.Terminal", "Terminal", "T")
            ]
        )
        defer { harness.teardown() }

        harness.preferencesStore.ghostFramePreviewEnabled = false
        let writesBefore = harness.axClient.setFrameHistory.count
        harness.container.previewSplitResizeGhost(splitID: splitID, ratio: 0.35)
        try await Task.sleep(for: .milliseconds(60))

        #expect(harness.container.bspResizeGhostOverlayController.isShowing == false)
        #expect(harness.axClient.setFrameHistory.count > writesBefore)
    }

    @Test("T2-P16-F03-01: Extreme divider drag clamps split ratio strictly to [0.15, 0.85]")
    func tier2ExtremeDividerDragClampsRatio() throws {
        let splitID = UUID()
        var preset = twoPanePreset(splitID: splitID)
        let solver = BentoLayoutSolver()

        let high = try solver.resizeSplit(splitID: splitID, newRatio: 0.99, in: &preset)
        #expect(abs(high - 0.85) < 0.0001)

        let low = try solver.resizeSplit(splitID: splitID, newRatio: 0.01, in: &preset)
        #expect(abs(low - 0.15) < 0.0001)

        let overlay = BSPResizeOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }
        let handle = TileSplitHandle(
            splitID: splitID,
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            dividerFrame: CGRect(x: 495, y: 0, width: 10, height: 800),
            firstFrame: CGRect(x: 0, y: 0, width: 495, height: 800),
            secondFrame: CGRect(x: 505, y: 0, width: 495, height: 800)
        )
        overlay.showHandles([handle], primaryDisplayHeight: 900)
        let clampedMax = overlay.updateDrag(splitID: splitID, cgDelta: CGSize(width: 10_000, height: 0))
        let clampedMin = overlay.updateDrag(splitID: splitID, cgDelta: CGSize(width: -10_000, height: 0))
        #expect(clampedMax == 0.85)
        #expect(clampedMin == 0.15)
    }

    @Test("T2-P16-F03-02: NaN and infinite split ratios fall back safely without NaN geometry")
    func tier2NonFiniteSplitRatioFallsBackSafely() throws {
        let splitID = UUID()
        var preset = twoPanePreset(splitID: splitID)
        let solver = BentoLayoutSolver()

        let nanRatio = try solver.resizeSplit(splitID: splitID, newRatio: .nan, in: &preset)
        let infRatio = try solver.resizeSplit(splitID: splitID, newRatio: .infinity, in: &preset)
        #expect(nanRatio == 0.5)
        #expect(infRatio == 0.5)

        let solved = solver.solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1000, height: 700), paneStates: [:])
        for pane in solved.panes {
            #expect(pane.frame.minX.isFinite && pane.frame.width.isFinite && pane.frame.height.isFinite)
        }
    }

    @Test("T2-P16-F03-03: Empty pane ghost model preserves nil app metadata and valid pane title and WxH")
    func tier2EmptyPaneGhostModelFallback() async throws {
        let splitID = UUID()
        let preset = twoPanePreset(splitID: splitID)
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "t2-f03-03", preset: preset)
        defer { harness.teardown() }

        harness.preferencesStore.ghostFramePreviewEnabled = true
        harness.container.previewSplitResizeGhost(splitID: splitID, ratio: 0.4)

        let models = harness.container.bspResizeGhostOverlayController.activeModels
        #expect(models.count == 2)
        for model in models {
            #expect(model.appName == nil)
            #expect(model.bundleIdentifier == nil)
            #expect(model.label == "Left" || model.label == "Right")
            #expect(model.cgFrame.width > 0 && model.cgFrame.height > 0)
        }
    }

    @Test("T2-P16-F03-04: Locked preset suppresses resize handles and rejects resizeSplit")
    func tier2LockedPresetSuppressesHandlesAndRejectsResize() async throws {
        let splitID = UUID()
        let locked = twoPanePreset(isLockedStructure: true, splitID: splitID)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t2-f03-04", preset: locked)
        defer { harness.teardown() }

        #expect(harness.container.bspResizeOverlayController.activeModels.isEmpty)
        await harness.container.commitSplitResize(splitID: splitID, ratio: 0.3)
        let current = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        if case let .split(_, _, ratio, _, _) = current.rootNode {
            #expect(abs(ratio - 0.5) < 0.0001)
        } else {
            Issue.record("Expected split node")
        }

        var mutable = locked
        #expect(throws: BentoLayoutError.structureLocked(presetID: locked.id)) {
            try BentoLayoutSolver().resizeSplit(splitID: splitID, newRatio: 0.3, in: &mutable)
        }
    }

    @Test("T2-P16-F03-05: Dismissing ghost overlay without commit leaves preset and AX frames untouched")
    func tier2CancelGhostResizeMutatesNothing() async throws {
        let splitID = UUID()
        let preset = twoPanePreset(splitID: splitID)
        let w1 = WindowID(73251)
        let w2 = WindowID(73252)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f03-05",
            preset: preset,
            windowSpecs: [
                (w1, 7325, "com.apple.Safari", "Safari", "S"),
                (w2, 7326, "com.apple.Terminal", "Terminal", "T")
            ]
        )
        defer { harness.teardown() }

        let writesBefore = harness.axClient.setFrameHistory.count
        harness.preferencesStore.ghostFramePreviewEnabled = true
        harness.container.previewSplitResizeGhost(splitID: splitID, ratio: 0.7)
        #expect(harness.container.bspResizeGhostOverlayController.isShowing == true)

        harness.container.bspResizeGhostOverlayController.dismiss()
        #expect(harness.container.bspResizeGhostOverlayController.isShowing == false)
        #expect(harness.axClient.setFrameHistory.count == writesBefore)
        if case let .split(_, _, ratio, _, _) = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)).rootNode {
            #expect(abs(ratio - 0.5) < 0.0001)
        } else {
            Issue.record("Expected unchanged split ratio")
        }
    }

    // MARK: - Feature #4: Reflow as Grid (⌘⌥G) & Raise Floats (Tier 1 & Tier 2)

    @Test("T1-P16-F04-01: Default preset binds Reflow as Grid to ⌘⌥G and dispatching it balances asymmetric 4-pane TabStack into 2x2 grid")
    func tier1ReflowAsGridBalancesTabStackAndVerifiesBinding() async throws {
        let defaultPreset = ShortcutPreset.builtIn(.openStageDefault)
        let reflowBinding = defaultPreset.binding(for: .reflowAsGrid)
        #expect(reflowBinding?.isEnabled == true)
        #expect(reflowBinding?.combo?.keyCode == UInt16(kVK_ANSI_G))
        #expect(reflowBinding?.combo?.modifiers == [.command, .option])

        let asym = fourPaneAsymmetricPreset()
        let originalPaneIDs = asym.rootNode.allPaneIDs
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t1-f04-01", preset: asym)
        defer { harness.teardown() }

        await harness.container.dispatchShortcutAction(.reflowAsGrid)

        let reflowed = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        #expect(Set(reflowed.rootNode.allPaneIDs) == Set(originalPaneIDs))

        let solved = BentoLayoutSolver().solve(preset: reflowed, in: CGRect(x: 0, y: 0, width: 1000, height: 800), paneStates: [:])
        #expect(solved.panes.count == 4)
        let widths = solved.panes.map(\.frame.width)
        let heights = solved.panes.map(\.frame.height)
        for w in widths {
            #expect(abs(w - widths[0]) <= 12.0)
        }
        for h in heights {
            #expect(abs(h - heights[0]) <= 12.0)
        }
    }

    @Test("T1-P16-F04-02: Tab-bar triggerReflowAsGrid and Native BSP reflowAsGrid both arrange windows into balanced grids")
    func tier1ReflowViaTabBarAndNativeBSP() async throws {
        let asym = fourPaneAsymmetricPreset()
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t1-f04-02",
            preset: asym,
            windowSpecs: [
                (WindowID(74021), 7402, "com.apple.Safari", "Safari", "W1"),
                (WindowID(74022), 7403, "com.apple.Terminal", "Terminal", "W2"),
                (WindowID(74023), 7404, "com.apple.Notes", "Notes", "W3")
            ]
        )
        defer { harness.teardown() }

        harness.container.presetPaneTabOverlayController.triggerReflowAsGrid()
        try await Task.sleep(for: .milliseconds(60))

        let reflowed = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        let solved = BentoLayoutSolver().solve(preset: reflowed, in: CGRect(x: 0, y: 0, width: 1000, height: 800), paneStates: [:])
        #expect(abs(solved.panes[0].frame.width - solved.panes[1].frame.width) <= 12.0)

        // Native BSP grid reflow
        await harness.container.dispatchShortcutAction(.setModeNative)
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        let w1Frame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == WindowID(74021) })?.frame)
        let w2Frame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == WindowID(74022) })?.frame)
        let w3Frame = try #require(harness.axClient.setFrameHistory.last(where: { $0.windowID == WindowID(74023) })?.frame)
        #expect(w1Frame.width > 100 && w2Frame.width > 100 && w3Frame.width > 100)
        #expect(!w1Frame.intersects(w2Frame))
        #expect(!w2Frame.intersects(w3Frame))
    }

    @Test("T1-P16-F04-03: Raise Floats raises Keep Floating windows without tiling them into TabStack panes")
    func tier1RaiseFloatsRaisesWithoutTiling() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let wTiled = WindowID(74031)
        let wFloat = WindowID(74032)
        let floatFrame = CGRect(x: 320, y: 220, width: 420, height: 340)

        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f04-03",
            preset: preset,
            windowSpecs: [
                (wTiled, 7405, "com.apple.Safari", "Safari", "Tiled"),
                (wFloat, 7406, "com.apple.Notes", "Notes", "FloatWin")
            ]
        )
        defer { harness.teardown() }

        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloat)
        _ = try? await harness.container.windowAccessibility.applyFrame(floatFrame, to: wFloat, animated: false)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let raisedBefore = harness.axClient.raisedWindows.count
        let frameWritesBefore = harness.axClient.setFrameHistory.filter { $0.windowID == wFloat }.count

        harness.container.presetPaneTabOverlayController.triggerRaiseFloats()
        try await Task.sleep(for: .milliseconds(60))

        let newlyRaised = Array(harness.axClient.raisedWindows.dropFirst(raisedBefore))
        #expect(newlyRaised.contains(wFloat))
        #expect(!newlyRaised.contains(wTiled))
        let frameWritesAfter = harness.axClient.setFrameHistory.filter { $0.windowID == wFloat }.count
        #expect(frameWritesAfter == frameWritesBefore)
        let assignedToPanes = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(!assignedToPanes.contains(wFloat))
    }

    @Test("T1-P16-F04-04: Reflow as Grid records LayoutUndoStack snapshot so Undo restores prior asymmetric topology")
    func tier1ReflowAsGridSupportsUndo() async throws {
        let asym = fourPaneAsymmetricPreset()
        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t1-f04-04", preset: asym)
        defer { harness.teardown() }

        let beforeSolved = BentoLayoutSolver().solve(preset: asym, in: CGRect(x: 0, y: 0, width: 1000, height: 800), paneStates: [:])
        let beforeWidth0 = try #require(beforeSolved.panes.first?.frame.width)

        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        #expect(harness.container.layoutUndoStack.peekUndo()?.reason == "reflowAsGrid")

        await harness.container.dispatchShortcutAction(.undoLayout)
        let restored = try #require(harness.container.tabbedPresetStore.assignedPreset(for: stage.id))
        let afterSolved = BentoLayoutSolver().solve(preset: restored, in: CGRect(x: 0, y: 0, width: 1000, height: 800), paneStates: [:])
        let afterWidth0 = try #require(afterSolved.panes.first?.frame.width)
        #expect(abs(afterWidth0 - beforeWidth0) <= 1.0)
    }

    @Test("T1-P16-F04-05: Multi-display Reflow as Grid scopes strictly to the active focused window's display")
    func tier1ReflowScopesToActiveDisplay() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Main Left",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "Ext Right",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t1-f04-05", displays: displays)
        defer { harness.teardown() }

        let pid1: pid_t = 7407
        let pid2: pid_t = 7408
        let wLeft1 = WindowID(74071)
        let wLeft2 = WindowID(74072)
        let wRight1 = WindowID(74081)
        let wRight2 = WindowID(74082)
        let rightFrame1 = CGRect(x: 1500, y: 100, width: 600, height: 500)
        let rightFrame2 = CGRect(x: 2150, y: 100, width: 600, height: 500)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wLeft1, pid: pid1, title: "L1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 400, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wLeft2, pid: pid1, title: "L2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 520, y: 80, width: 400, height: 400))
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wRight1, pid: pid2, title: "R1", role: "AXWindow", subrole: "AXStandardWindow", frame: rightFrame1),
            AXWindowSnapshot(windowID: wRight2, pid: pid2, title: "R2", role: "AXWindow", subrole: "AXStandardWindow", frame: rightFrame2)
        ], for: pid2)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        _ = await harness.container.windowTracker.refreshAll()

        let stage = try #require(harness.container.stageManager.activeStage)
        harness.container.stageManager.recordFocusedWindow(wLeft1, inStageID: stage.id, displayKey: harness.container.monitorManager.connectedMonitors()[0].stableKey)

        let rightWritesBefore = harness.axClient.setFrameHistory.filter { $0.windowID == wRight1 || $0.windowID == wRight2 }.count
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        let rightWritesAfter = harness.axClient.setFrameHistory.filter { $0.windowID == wRight1 || $0.windowID == wRight2 }.count

        #expect(rightWritesAfter == rightWritesBefore)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: wRight1)?.frame == rightFrame1)
    }

    @Test("T2-P16-F04-01: Reflow as Grid with 0 eligible windows or single pane is a safe no-op")
    func tier2ReflowWithZeroWindowsOrSinglePaneIsNoOp() async throws {
        let singlePane = BentoPreset(
            name: "Single",
            rootNode: .pane(id: UUID(), title: "Only", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "t2-f04-01", preset: singlePane)
        defer { harness.teardown() }

        let undoBefore = harness.container.layoutUndoStack.undoCount
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        #expect(harness.container.layoutUndoStack.undoCount == undoBefore)

        await harness.container.dispatchShortcutAction(.setModeNative)
        let writesBefore = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        #expect(harness.axClient.setFrameHistory.count == writesBefore)
    }

    @Test("T2-P16-F04-02: Raise Floats with zero floating windows causes no AX raise or focus corruption")
    func tier2RaiseFloatsWithZeroFloatsIsSafeNoOp() async throws {
        let wTiled = WindowID(74221)
        let (harness, _, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f04-02",
            windowSpecs: [(wTiled, 7422, "com.apple.Safari", "Safari", "Tiled")]
        )
        defer { harness.teardown() }

        let raisedBefore = harness.axClient.raisedWindows.count
        let focusedBefore = harness.axClient.focusedWindows.count
        await harness.container.dispatchShortcutAction(.raiseFloats)

        #expect(harness.axClient.raisedWindows.count == raisedBefore)
        #expect(harness.axClient.focusedWindows.count == focusedBefore)
    }

    @Test("T2-P16-F04-03: Minimized, fullscreen, and stage-excluded windows are skipped by grid reflow")
    func tier2ReflowSkipsMinimizedFullscreenAndExcluded() async throws {
        let harness = E2EM8AppHarness(prefix: "t2-f04-03")
        defer { harness.teardown() }

        let pidNormal: pid_t = 7423
        let pidExcluded: pid_t = 7424
        let wNormal = WindowID(74231)
        let wMin = WindowID(74232)
        let wFull = WindowID(74233)
        let wExcluded = WindowID(74241)

        let minFrame = CGRect(x: 100, y: 100, width: 500, height: 400)
        let fullFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let exclFrame = CGRect(x: 200, y: 200, width: 500, height: 400)

        try harness.container.stageExcludedApps.add(bundleIdentifier: "com.excluded.hud")
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidNormal, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidExcluded, bundleIdentifier: "com.excluded.hud", localizedName: "ExcludedHUD", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNormal, pid: pidNormal, title: "Normal", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 50, y: 50, width: 600, height: 500), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMin, pid: pidNormal, title: "Minimized", role: "AXWindow", subrole: "AXStandardWindow", frame: minFrame, isMinimized: true),
            AXWindowSnapshot(windowID: wFull, pid: pidNormal, title: "Fullscreen", role: "AXWindow", subrole: "AXStandardWindow", frame: fullFrame, isFullscreen: true)
        ], for: pidNormal)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExcluded, pid: pidExcluded, title: "HUD", role: "AXWindow", subrole: "AXStandardWindow", frame: exclFrame)
        ], for: pidExcluded)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        _ = await harness.container.windowTracker.refreshAll()

        await harness.container.dispatchShortcutAction(.reflowAsGrid)

        #expect(!harness.axClient.setFrameHistory.contains(where: { $0.windowID == wMin }))
        #expect(!harness.axClient.setFrameHistory.contains(where: { $0.windowID == wFull }))
        #expect(!harness.axClient.setFrameHistory.contains(where: { $0.windowID == wExcluded }))
        #expect(harness.axClient.setFrameHistory.contains(where: { $0.windowID == wNormal }))
    }

    @Test("T2-P16-F04-04: Locked structure preset rejects Reflow as Grid without corrupting topology")
    func tier2LockedStructureRejectsReflow() async throws {
        var locked = fourPaneAsymmetricPreset(isLockedStructure: true)
        let originalRoot = locked.rootNode
        #expect(throws: BentoLayoutError.structureLocked(presetID: locked.id)) {
            try BentoLayoutSolver().reflowAsGrid(in: &locked)
        }

        let (harness, stage, _, _, _) = try await seedTabStackHarness(prefix: "t2-f04-04", preset: locked)
        defer { harness.teardown() }

        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode == originalRoot)
    }

    @Test("T2-P16-F04-05: Reflow as Grid and Raise Floats are safely skipped during active desktopExposure")
    func tier2ReflowAndRaiseSkippedDuringDesktopExposure() async throws {
        let asym = fourPaneAsymmetricPreset()
        let wFloat = WindowID(74251)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f04-05",
            preset: asym,
            windowSpecs: [(wFloat, 7425, "com.apple.Notes", "Notes", "Float")]
        )
        defer { harness.teardown() }

        harness.container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloat)
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)

        let raisedBefore = harness.axClient.raisedWindows.count
        let writesBefore = harness.axClient.setFrameHistory.count
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        await harness.container.dispatchShortcutAction(.raiseFloats)

        #expect(harness.container.tabbedPresetStore.assignedPreset(for: stage.id)?.rootNode == asym.rootNode)
        #expect(harness.axClient.raisedWindows.count == raisedBefore)
        #expect(harness.axClient.setFrameHistory.count == writesBefore)
    }

    // MARK: - Feature #5: Per-Pane MRU Tab Fallback (Tier 1 & Tier 2)

    @Test("T1-P16-F05-01: Visiting A -> B -> C and closing C activates B (MRU) rather than index-0 A")
    func tier1MRUVisitABCCloseCActivatesB() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single Pane",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(75011)
        let wB = WindowID(75012)
        let wC = WindowID(75013)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f05-01",
            preset: preset,
            windowSpecs: [
                (wA, 7501, "com.apple.Safari", "Safari", "A"),
                (wB, 7501, "com.apple.Safari", "Safari", "B"),
                (wC, 7501, "com.apple.Safari", "Safari", "C")
            ]
        )
        defer { harness.teardown() }

        // Select A (0), then B (1), then C (2) -> MRU stack: [C, B, A]
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.mruWindowIDs == [wC, wB, wA])

        // Close C via AX removal + tracker refresh and wait for 120ms close-confirmation
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: 7501, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540)),
            AXWindowSnapshot(windowID: wB, pid: 7501, title: "B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540))
        ], for: 7501)
        _ = await harness.container.windowTracker.refreshAll()
        await waitUntilWindowRemoved(wC, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(updated.activeWindowID == wB)
        #expect(updated.mruWindowIDs == [wB, wA])
    }

    @Test("T1-P16-F05-02: Tearing off or floating active tab B after C -> A -> B falls back to MRU tab A")
    func tier1TearOffOrFloatFallsBackToMRU() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single Pane",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(75021)
        let wB = WindowID(75022)
        let wC = WindowID(75023)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f05-02",
            preset: preset,
            windowSpecs: [
                (wA, 7502, "com.apple.Safari", "Safari", "A"),
                (wB, 7502, "com.apple.Safari", "Safari", "B"),
                (wC, 7502, "com.apple.Safari", "Safari", "C")
            ]
        )
        defer { harness.teardown() }

        // Visit C (2) -> A (0) -> B (1) => MRU [B, A, C]
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)

        await harness.container.handlePresetTearOffTab(paneID: pane1, windowID: wB)
        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(updated.activeWindowID == wA)
        #expect(updated.windowIDs == [wA, wC])
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T1-P16-F05-03: Moving active tab to another Stage falls back to MRU sibling and restores its alpha")
    func tier1MoveActiveTabToAnotherStageTriggersMRUFallback() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single Pane",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(75031)
        let wB = WindowID(75032)
        let wC = WindowID(75033)
        let (harness, stage1, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f05-03",
            preset: preset,
            windowSpecs: [
                (wA, 7503, "com.apple.Safari", "Safari", "A"),
                (wB, 7503, "com.apple.Safari", "Safari", "B"),
                (wC, 7503, "com.apple.Safari", "Safari", "C")
            ]
        )
        defer { harness.teardown() }

        _ = try await harness.container.stageManager.createStage(name: "Stage 2", mode: .native, switchToNewStage: false)
        // Visit C -> A -> B and focus B in AX so moveFocusedWindowToNextStage targets B
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: 7503, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540)),
            AXWindowSnapshot(windowID: wB, pid: 7503, title: "B", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wC, pid: 7503, title: "C", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540))
        ], for: 7503)
        _ = await harness.container.windowTracker.refreshAll()
        harness.container.stageManager.recordFocusedWindow(wB, inStageID: stage1.id, displayKey: sdKey.displayKey)

        await harness.container.dispatchShortcutAction(.moveFocusedWindowToNextStage)

        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(updated.activeWindowID == wA)
        #expect(!updated.windowIDs.contains(wB))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T1-P16-F05-04: Closing an inactive tab keeps active tab C selected and re-indexes activeTabIndex")
    func tier1ClosingInactiveTabPreservesActiveTab() throws {
        let paneID = UUID()
        let wA = WindowID(75041)
        let wB = WindowID(75042)
        let wC = WindowID(75043)
        var state = BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB, wC], activeTabIndex: 2, mruWindowIDs: [wC, wA, wB])

        let changed = state.removeWindowsWithMRUFallback([wA])
        #expect(changed == true)
        #expect(state.windowIDs == [wB, wC])
        #expect(state.activeWindowID == wC)
        #expect(state.activeTabIndex == 1)
        #expect(state.mruWindowIDs == [wC, wB])
    }

    @Test("T1-P16-F05-05: Merging or cycling to tab D promotes D to head of pane mruWindowIDs")
    func tier1MergeAndCyclePromoteToMRUHead() throws {
        let paneID = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: paneID, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let solver = BentoLayoutSolver()
        var paneStates = solver.initialPaneStates(for: preset)

        let wA = WindowID(75051)
        let wB = WindowID(75052)
        let wD = WindowID(75053)
        try solver.mergeTab(wA, fromPane: nil, intoPane: paneID, activate: true, preset: preset, paneStates: &paneStates)
        try solver.mergeTab(wB, fromPane: nil, intoPane: paneID, activate: true, preset: preset, paneStates: &paneStates)
        try solver.mergeTab(wD, fromPane: nil, intoPane: paneID, activate: true, preset: preset, paneStates: &paneStates)

        #expect(paneStates[paneID]?.mruWindowIDs == [wD, wB, wA])

        let cycled = try solver.cycleTab(next: true, inPane: paneID, paneStates: &paneStates)
        #expect(cycled == wA)
        #expect(paneStates[paneID]?.mruWindowIDs.first == wA)
    }

    @Test("T2-P16-F05-01: Closing sole remaining tab resets activeTabIndex to 0, clears mruWindowIDs, and sets isEmpty")
    func tier2ClosingLastTabResetsToEmptyLauncherState() throws {
        let paneID = UUID()
        let wOnly = WindowID(75211)
        var state = BentoPaneRuntimeState(id: paneID, windowIDs: [wOnly], activeTabIndex: 0)
        #expect(state.mruWindowIDs == [wOnly])

        let removed = state.removeWindowsWithMRUFallback([wOnly])
        #expect(removed == true)
        #expect(state.windowIDs.isEmpty)
        #expect(state.mruWindowIDs.isEmpty)
        #expect(state.activeTabIndex == 0)
        #expect(state.activeWindowID == nil)
        #expect(state.launcherState.isEmpty == true)
    }

    @Test("T2-P16-F05-02: Re-selecting already-active tab preserves existing mruWindowIDs tail order")
    func tier2DuplicateSelectSameTabIsIdempotent() throws {
        let paneID = UUID()
        let wA = WindowID(75221)
        let wB = WindowID(75222)
        let wC = WindowID(75223)
        var paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB, wC], activeTabIndex: 2, mruWindowIDs: [wC, wA, wB])
        ]
        try BentoLayoutSolver().selectTab(index: 2, inPane: paneID, paneStates: &paneStates)
        #expect(paneStates[paneID]?.mruWindowIDs == [wC, wA, wB])
        #expect(paneStates[paneID]?.activeWindowID == wC)
    }

    @Test("T2-P16-F05-03: Pruned stale WindowIDs during reconcileWindows are purged from both windowIDs and mruWindowIDs")
    func tier2ReconcilePurgesStaleIDsFromMRU() {
        let paneID = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: paneID, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let wA = WindowID(75231)
        let wB = WindowID(75232)
        let wGhost = WindowID(75233)
        var paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wGhost, wB], activeTabIndex: 1, mruWindowIDs: [wGhost, wB, wA])
        ]

        BentoLayoutSolver().reconcileWindows(
            [(wA, "com.apple.Safari"), (wB, "com.apple.Safari")],
            preset: preset,
            paneStates: &paneStates
        )

        #expect(paneStates[paneID]?.windowIDs == [wA, wB])
        #expect(paneStates[paneID]?.mruWindowIDs == [wB, wA])
        #expect(paneStates[paneID]?.activeWindowID == wB)
    }

    @Test("T2-P16-F05-04: Closing active tab in a zoomed TabStack pane falls back to MRU sibling while staying zoomed")
    func tier2ZoomedPaneTabCloseFallsBackToMRUWhileRemainingZoomed() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let wA = WindowID(75241)
        let wB = WindowID(75242)
        let wC = WindowID(75243)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f05-04",
            preset: preset,
            windowSpecs: [
                (wA, 7524, "com.apple.Safari", "Safari", "A"),
                (wB, 7524, "com.apple.Safari", "Safari", "B"),
                (wC, 7524, "com.apple.Safari", "Safari", "C")
            ]
        )
        defer { harness.teardown() }

        // Put wA, wB into pane1 with MRU [wB, wA], and wC into pane2
        let solver = BentoLayoutSolver()
        var states = solver.initialPaneStates(for: preset)
        try solver.mergeTab(wA, fromPane: nil, intoPane: pane1, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(wB, fromPane: nil, intoPane: pane1, activate: true, preset: preset, paneStates: &states)
        try solver.mergeTab(wC, fromPane: nil, intoPane: pane2, activate: true, preset: preset, paneStates: &states)
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = states
        harness.container.zoomedPaneIDByStageDisplay[sdKey] = pane1
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // Close wB while zoomed and wait for close-confirmation
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: 7524, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540)),
            AXWindowSnapshot(windowID: wC, pid: 7524, title: "C", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 720, height: 540))
        ], for: 7524)
        _ = await harness.container.windowTracker.refreshAll()
        await waitUntilWindowRemoved(wB, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.zoomedPaneIDByStageDisplay[sdKey] == pane1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wA)
    }

    @Test("T2-P16-F05-05: Reordering tabs updates visual index while keeping MRU set consistent")
    func tier2ReorderTabsPreservesMRUConsistency() throws {
        let paneID = UUID()
        let wA = WindowID(75251)
        let wB = WindowID(75252)
        let wC = WindowID(75253)
        var paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wA, wB, wC], activeTabIndex: 2, mruWindowIDs: [wC, wA, wB])
        ]
        try BentoLayoutSolver().reorderTab(wB, toIndex: 0, inPane: paneID, paneStates: &paneStates)
        let state = try #require(paneStates[paneID])
        #expect(state.windowIDs == [wB, wA, wC])
        #expect(state.activeWindowID == wB)
        #expect(state.mruWindowIDs == [wB, wC, wA])
    }

    // MARK: - Feature #6: Tab Context Quit App / Option-Relaunch App (Tier 1 & Tier 2)

    @Test("T1-P16-F06-01: Tab context Quit App and Relaunch App wiring and bilingual L10n strings are populated")
    func tier1TabContextQuitAndRelaunchL10nAndWiring() async throws {
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "t1-f06-01")
        defer { harness.teardown() }

        #expect(harness.container.presetPaneTabOverlayController.onQuitApp != nil)
        for lang in [AppLanguage.english, .simplifiedChinese] {
            let quitTitle = harness.localizedString("overlay.preset_tab.quit_app", language: lang)
            let relaunchTitle = harness.localizedString("overlay.preset_tab.relaunch_app", language: lang)
            #expect(!quitTitle.isEmpty && quitTitle != "overlay.preset_tab.quit_app")
            #expect(!relaunchTitle.isEmpty && relaunchTitle != "overlay.preset_tab.relaunch_app")
            #expect(quitTitle != relaunchTitle)
        }
    }

    @Test("T1-P16-F06-02: handlePresetQuitApp restores SkyLight alpha on alpha-hidden inactive tab so unsaved prompts stay visible")
    func tier1QuitAppRestoresAlphaForHiddenTab() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(76021)
        let wB = WindowID(76022)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f06-02",
            preset: preset,
            windowSpecs: [
                (wA, 7602, "com.apple.TextEdit", "TextEdit", "Draft.rtf"),
                (wB, 7603, "com.apple.Safari", "Safari", "Docs")
            ]
        )
        defer { harness.teardown() }

        // Select B so A becomes alpha-hidden background tab
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wB)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(wA))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 0.0)

        await harness.container.handlePresetQuitApp(windowID: wA, relaunch: false)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(wA))
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T1-P16-F06-03: triggerQuitApp with Option relaunch dismisses open zoom menu and forwards relaunch=true")
    func tier1TriggerQuitAppOptionRelaunchForwardsTrueAndDismissesZoomMenu() {
        let paneID = UUID()
        let wid = WindowID(76031)
        let overlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        defer { overlay.teardown() }

        let preset = BentoPreset(name: "Single", rootNode: .pane(id: paneID, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let states = [paneID: BentoPaneRuntimeState(id: paneID, windowIDs: [wid], activeTabIndex: 0)]
        let solved = BentoLayoutSolver().solve(preset: preset, in: CGRect(x: 0, y: 0, width: 1000, height: 700), paneStates: states)
        overlay.show(layout: solved, windowTitles: [wid: "Notes"], windowBundleIDs: [wid: "com.apple.Notes"], primaryDisplayHeight: 900)
        overlay.showZoomMenu(forPane: paneID)
        #expect(overlay.activeZoomMenuPaneID == paneID)

        var captured: (WindowID, Bool)?
        overlay.onQuitApp = { targetID, relaunch in
            captured = (targetID, relaunch)
        }
        overlay.triggerQuitApp(wid, relaunch: true)

        #expect(overlay.activeZoomMenuPaneID == nil)
        #expect(captured?.0 == wid)
        #expect(captured?.1 == true)
    }

    @Test("T1-P16-F06-04: Relaunch lifecycle removes terminated PID tab and routes newly launched PID window into active Stage pane")
    func tier1QuitAndRelaunchLifecycleRoutesNewWindowIntoPane() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let oldPID: pid_t = 7604
        let oldWID = WindowID(76041)
        let otherWID = WindowID(76042)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f06-04",
            preset: preset,
            windowSpecs: [
                (oldWID, oldPID, "com.apple.Notes", "Notes", "OldNotes"),
                (otherWID, 7605, "com.apple.Safari", "Safari", "Docs")
            ]
        )
        defer { harness.teardown() }

        // Simulate oldPID terminating
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7605, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: oldPID)
        _ = await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let afterQuitIDs = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(!afterQuitIDs.contains(oldWID))

        // Simulate relaunch with new PID and new WindowID
        let newPID: pid_t = 7606
        let newWID = WindowID(76061)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7605, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: newPID, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newWID, pid: newPID, title: "RelaunchedNotes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: newPID)
        _ = await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect(harness.container.stageManager.stage(for: stage.id)?.windows.contains(newWID) == true)
        let afterRelaunchIDs = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(afterRelaunchIDs.contains(newWID))
    }

    @Test("T1-P16-F06-05: Quitting active tab's app removes its window and triggers MRU fallback in source pane")
    func tier1QuitAppTriggersMRUFallbackInPane() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(76051)
        let wB = WindowID(76052)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f06-05",
            preset: preset,
            windowSpecs: [
                (wA, 7608, "com.apple.Safari", "Safari", "A"),
                (wB, 7609, "com.apple.Notes", "Notes", "B")
            ]
        )
        defer { harness.teardown() }

        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wB)

        // Notes (7609) terminates
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7608, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: 7609)
        _ = await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(updated.windowIDs == [wA])
        #expect(updated.activeWindowID == wA)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T2-P16-F06-01: App cancelling quit due to unsaved prompt remains tracked and visible in pane with alpha 1.0")
    func tier2CancelledQuitKeepsWindowInPaneWithRestoredAlpha() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(
            name: "Single",
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let wA = WindowID(76211)
        let wB = WindowID(76212)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f06-01",
            preset: preset,
            windowSpecs: [
                (wA, 7621, "com.apple.TextEdit", "TextEdit", "Unsaved.rtf"),
                (wB, 7622, "com.apple.Safari", "Safari", "Docs")
            ]
        )
        defer { harness.teardown() }

        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        await harness.container.handlePresetQuitApp(windowID: wA, relaunch: false)

        // App stays open (user cancelled Save dialog)
        _ = await harness.container.windowTracker.refreshAll()
        #expect(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wA) == true)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs.contains(wA) == true)
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wA] == 1.0)
    }

    @Test("T2-P16-F06-02: Option-relaunch on terminated or non-existent PID returns promptly without blocking")
    func tier2RelaunchNonExistentPIDReturnsPromptly() async throws {
        let (harness, _, _, _, _) = try await seedTabStackHarness(prefix: "t2-f06-02")
        defer { harness.teardown() }

        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await harness.container.handlePresetQuitApp(windowID: WindowID(999_762), relaunch: true)
        }
        #expect(elapsed < .seconds(1))
    }

    @Test("T2-P16-F06-03: Self-application (com.openstage.macos / self PID) is excluded and purged by StageManager")
    func tier2SelfApplicationExcludedAndPurged() async throws {
        let (harness, stage, _, _, _) = try await seedSyncOnlySeededHarness(prefix: "t2-f06-03")
        defer { harness.teardown() }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfTracked = E2ELayoutFixtures.makeTrackedWindow(
            id: 76231,
            pid: selfPID,
            bundleIdentifier: "com.openstage.macos",
            appName: "OpenStage",
            title: "OpenStage Settings",
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            displayStableKey: nil,
            displayID: nil,
            isFocused: true,
            isMain: true
        )
        #expect(harness.container.stageWindowPolicy.shouldManageWindow(selfTracked) == false)
        let purged = try harness.container.stageManager.purgeSelfApplicationWindows()
        #expect(purged == 0)
        #expect(!stage.windows.contains(WindowID(76231)))
    }

    @Test("T2-P16-F06-04: Quitting multi-window app purges all its tabs across panes and preserves other apps")
    func tier2MultiWindowAppQuitPurgesAllOwnedTabs() async throws {
        let pane1 = UUID()
        let pane2 = UUID()
        let preset = twoPanePreset(pane1ID: pane1, pane2ID: pane2)
        let multiPID: pid_t = 7624
        let keepPID: pid_t = 7625
        let wM1 = WindowID(76241)
        let wM2 = WindowID(76242)
        let wKeep1 = WindowID(76251)
        let wKeep2 = WindowID(76252)

        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f06-04",
            preset: preset,
            windowSpecs: [
                (wKeep1, keepPID, "com.apple.Safari", "Safari", "Keep1"),
                (wM1, multiPID, "com.apple.Terminal", "Terminal", "Term1"),
                (wKeep2, keepPID, "com.apple.Safari", "Safari", "Keep2"),
                (wM2, multiPID, "com.apple.Terminal", "Terminal", "Term2")
            ]
        )
        defer { harness.teardown() }

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: keepPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: multiPID)
        _ = await harness.container.windowTracker.refreshAll()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let allPaneWindows = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(!allPaneWindows.contains(wM1))
        #expect(!allPaneWindows.contains(wM2))
        #expect(Set(allPaneWindows) == Set([wKeep1, wKeep2]))
    }

    @Test("T2-P16-F06-05: handlePresetQuitApp with missing bundleURL or untracked window leaves active panes intact")
    func tier2MissingBundleURLOrUntrackedWindowSafeFallback() async throws {
        let wValid = WindowID(76259)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t2-f06-05",
            windowSpecs: [(wValid, 7626, "com.nonexistent.fakeapp", "FakeApp", "Doc")]
        )
        defer { harness.teardown() }

        await harness.container.handlePresetQuitApp(windowID: wValid, relaunch: true)
        await harness.container.handlePresetQuitApp(windowID: WindowID(888_888), relaunch: false)

        #expect(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wValid) == true)
        let paneWins = harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? []
        #expect(paneWins.contains(wValid))
    }

    // MARK: - Feature #7: Hidden / Helper Ghost-Tab Pruning (Tier 1 & Tier 2)

    @Test("T1-P16-F07-01: Closed Electron/Claude/Discord window is purged from Stage and TabStack panes before reflow")
    func tier1ClosedElectronWindowPrunedBeforeReflow() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0))
        let wClaude = WindowID(77011)
        let wKeep = WindowID(77012)
        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f07-01",
            preset: preset,
            windowSpecs: [
                (wClaude, 7701, "com.anthropic.claudefordesktop", "Claude", "Claude"),
                (wKeep, 7702, "com.apple.Safari", "Safari", "Docs")
            ]
        )
        defer { harness.teardown() }

        // Claude closes its window while process remains running as tray app
        harness.axClient.setWindows([], for: 7701)
        _ = await harness.container.windowTracker.refreshAll()
        let liveInfo: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wKeep.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(7702)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 60, y: 80, width: 720, height: 540).dictionaryRepresentation as NSDictionary
            ]
        ]
        let pruned = harness.container.pruneDeadStageWindows(from: liveInfo)
        #expect(pruned.removedFromStages >= 1)

        await waitUntilWindowRemoved(wClaude, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(!(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wClaude) ?? true))
        let tabs = harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs ?? []
        #expect(tabs == [wKeep])
    }

    @Test("T1-P16-F07-02: Hidden app (isHidden == true, AX []) preserves tracked window as isHiddenByApp without close confirmation and suppresses repeated self-hide unhide")
    func tier1HiddenAppPreservedAndSelfHideSuppressed() async throws {
        let topologyProvider = E2EFakeDisplayTopologyProvider()
        let pid: pid_t = 7702
        let wid = WindowID(77021)
        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: false)
        ])
        let axClient = E2EFakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "WeChat", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        ], for: pid)
        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [(wid, pid)])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(20),
            closeConfirmationDelay: .milliseconds(40)
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().count == 1)

        // App hides itself (⌘H / tray hide): AX returns [] while app.isHidden == true
        appProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true)
        ])
        axClient.setWindows([], for: pid)
        _ = await coordinator.refreshAll()

        let tracked = try #require(await coordinator.currentWindows().first)
        #expect(tracked.windowID == wid)
        #expect(tracked.isHiddenByApp == true)
        #expect(await coordinator.pendingCloseWindowIDs().isEmpty)

        // StageManager self-hide suppression after 2 consecutive self-hides within 2.5s
        let harness = E2EM8AppHarness(prefix: "t1-f07-02")
        defer { harness.teardown() }
        let t0: TimeInterval = 1000.0
        harness.container.stageManager.recordOpenStageUnhide(pid: pid, uptime: t0)
        harness.container.stageManager.recordApplicationSelfHidden(pid: pid, uptime: t0 + 0.3)
        #expect(!harness.container.stageManager.selfHidingSuppressedPIDs.contains(pid))
        harness.container.stageManager.recordOpenStageUnhide(pid: pid, uptime: t0 + 1.0)
        harness.container.stageManager.recordApplicationSelfHidden(pid: pid, uptime: t0 + 1.2)
        #expect(harness.container.stageManager.selfHidingSuppressedPIDs.contains(pid))
    }

    @Test("T1-P16-F07-03: Helper/accessory bundles and excluded subroles are rejected by WindowBehaviorRules and StageWindowPolicy")
    func tier1HelperBundlesAndExcludedSubrolesRejected() {
        let helperIDs = [
            "com.discord.Discord.helper.Renderer",
            "com.openai.chat.helper",
            "com.anthropic.claudefordesktop.helper.gpu",
            "com.google.Chrome.webview",
            "com.apple.systemuiserver"
        ]
        for bid in helperIDs {
            #expect(WindowBehaviorRules.isHelperOrBackgroundBundleID(bid) == true)
        }
        #expect(WindowBehaviorRules.isHelperOrBackgroundBundleID("com.apple.Safari") == false)

        for subrole in ["AXUnknown", "AXFloatingWindow", "AXPopover", "AXSheet"] {
            #expect(WindowBehaviorRules.isExcludedSubrole(subrole) == true)
        }
        #expect(WindowBehaviorRules.isExcludedSubrole("AXStandardWindow") == false)

        let workspace = E2ETempWorkspace(prefix: "t1-f07-03")
        defer { workspace.cleanup() }
        let ruleStore = AppRoutingRuleStore(fileURL: workspace.paths.appRoutingRulesURL, durableFile: workspace.durableFile)
        let policy = RuleBackedStageWindowPolicy(ruleStore: ruleStore)
        let helperWindow = E2ELayoutFixtures.makeTrackedWindow(
            id: 77031,
            pid: 7703,
            bundleIdentifier: "com.discord.Discord.helper.renderer",
            appName: "Discord Helper",
            title: "Renderer",
            frame: CGRect(x: 0, y: 0, width: 600, height: 400),
            displayStableKey: nil,
            displayID: nil
        )
        let floatingSubroleWindow = E2ELayoutFixtures.makeTrackedWindow(
            id: 77032,
            pid: 7704,
            bundleIdentifier: "com.example.App",
            appName: "App",
            title: "Palette",
            subrole: "AXFloatingWindow",
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            displayStableKey: nil,
            displayID: nil
        )
        #expect(policy.shouldManageWindow(helperWindow) == false)
        #expect(policy.shouldManageWindow(floatingSubroleWindow) == false)
    }

    @Test("T1-P16-F07-04: Terminated PID or non-regular activation policy immediately purges all tabs and Stage memberships")
    func tier1TerminatedOrAccessoryProcessPurgesTabs() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: pane1, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let deadPID: pid_t = 7704
        let keepPID: pid_t = 7705
        let wDead1 = WindowID(77041)
        let wDead2 = WindowID(77042)
        let wKeep = WindowID(77051)

        let (harness, stage, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f07-04",
            preset: preset,
            windowSpecs: [
                (wDead1, deadPID, "com.hnc.Discord", "Discord", "D1"),
                (wDead2, deadPID, "com.hnc.Discord", "Discord", "D2"),
                (wKeep, keepPID, "com.apple.Safari", "Safari", "S1")
            ]
        )
        defer { harness.teardown() }

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: deadPID, bundleIdentifier: "com.hnc.Discord", localizedName: "Discord", isRegularActivationPolicy: false),
            RunningApplicationDescriptor(pid: keepPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: deadPID)
        _ = await harness.container.windowTracker.refreshAll()
        let liveWS: [[String: Any]] = harness.container.windowTracker.windows.map {
            [
                kCGWindowNumber as String: NSNumber(value: $0.windowID.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32($0.pid)),
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0
            ]
        }
        _ = harness.container.pruneDeadStageWindows(from: liveWS)
        try await Task.sleep(for: .milliseconds(50))
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let stageWins = harness.container.stageManager.stage(for: stage.id)?.windows ?? []
        #expect(!stageWins.contains(wDead1) && !stageWins.contains(wDead2))
        #expect(stageWins.contains(wKeep))
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.windowIDs == [wKeep])
    }

    @Test("T1-P16-F07-05: Ghost-tab prune of closed Electron window in multi-tab pane activates MRU fallback tab")
    func tier1GhostTabPruneTriggersMRUFallback() async throws {
        let pane1 = UUID()
        let preset = BentoPreset(name: "Single", rootNode: .pane(id: pane1, title: "P", pinnedBundleIDs: [], activeTabIndex: 0))
        let wA = WindowID(77051)
        let wB = WindowID(77052)
        let wGhost = WindowID(77053)
        let (harness, _, _, sdKey, _) = try await seedTabStackHarness(
            prefix: "t1-f07-05",
            preset: preset,
            windowSpecs: [
                (wA, 7706, "com.apple.Safari", "Safari", "A"),
                (wB, 7707, "com.apple.Terminal", "Terminal", "B"),
                (wGhost, 7708, "com.openai.chat", "ChatGPT", "ChatGPT")
            ]
        )
        defer { harness.teardown() }

        // Visit A -> B -> Ghost
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 0)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 1)
        await harness.container.handlePresetSelectTab(paneID: pane1, index: 2)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1]?.activeWindowID == wGhost)

        // ChatGPT helper closes window
        harness.axClient.setWindows([], for: 7708)
        _ = await harness.container.windowTracker.refreshAll()
        await waitUntilWindowRemoved(wGhost, from: harness.container.windowTracker)
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let updated = try #require(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[pane1])
        #expect(updated.activeWindowID == wB)
        #expect(updated.windowIDs == [wA, wB])
        #expect(harness.skyLightBridge.snapshot().windowAlphas[wB] == 1.0)
    }

    @Test("T2-P16-F07-01: Stashed offscreen windows on inactive Stages are NOT falsely pruned by WindowServer alpha/bounds checks")
    func tier2StashedOffscreenWindowsNotFalselyPruned() async throws {
        let wVisible = WindowID(77211)
        let wStashed = WindowID(77212)
        let (harness, stage1, monitor, _, _) = try await seedTabStackHarness(
            prefix: "t2-f07-01",
            windowSpecs: [
                (wVisible, 7721, "com.apple.Safari", "Safari", "Visible"),
                (wStashed, 7722, "com.apple.Notes", "Notes", "Stashed")
            ]
        )
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(name: "Inactive", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(wStashed, toStageID: stage2.id, atZIndex: nil)
        _ = try harness.container.windowSpaceStash.stashWindows([
            StashWindowRequest(
                windowID: wStashed,
                pid: 7722,
                bundleIdentifier: "com.apple.Notes",
                stageID: stage2.id,
                displayUUID: monitor.fingerprint.displayUUID,
                originalFrame: PersistedRect(x: 100, y: 100, width: 600, height: 500)
            )
        ])

        // WindowServer list has wStashed with alpha 0.0 and tiny 1x1 parked rect
        let wsList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wVisible.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(7721)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 60, y: 80, width: 720, height: 540).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: wStashed.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(7722)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 0.0),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1, height: 1).dictionaryRepresentation as NSDictionary
            ]
        ]

        #expect(LiveWindowCloseVerifier.isWindowPresent(windowID: wStashed, pid: 7722, in: wsList, stashedWindowIDs: [wStashed]) == true)
        let result = harness.container.pruneDeadStageWindows(from: wsList)
        #expect(result.removedFromStages == 0)
        #expect(result.removedFromStash.isEmpty)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wStashed) == true)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(wVisible) == true)
    }

    @Test("T2-P16-F07-02: Self-hiding tray app in selfHidingSuppressedPIDs is never unhidden during Stage switch")
    func tier2SelfHidingSuppressedAppNeverUnhiddenOnStageSwitch() async throws {
        let wStage1 = WindowID(77221)
        let wWeChat = WindowID(77222)
        let weChatPID: pid_t = 7724

        let (harness, stage1, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f07-02",
            windowSpecs: [
                (wStage1, 7723, "com.apple.Safari", "Safari", "S1"),
                (wWeChat, weChatPID, "com.tencent.xinWeChat", "WeChat", "WeChat")
            ]
        )
        defer { harness.teardown() }

        let stage2 = try await harness.container.stageManager.createStage(name: "Chat", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(wWeChat, toStageID: stage2.id, atZIndex: nil)

        // Mark WeChat as self-hiding suppressed
        let t0: TimeInterval = 2000.0
        harness.container.stageManager.recordOpenStageUnhide(pid: weChatPID, uptime: t0)
        harness.container.stageManager.recordApplicationSelfHidden(pid: weChatPID, uptime: t0 + 0.2)
        harness.container.stageManager.recordOpenStageUnhide(pid: weChatPID, uptime: t0 + 0.5)
        harness.container.stageManager.recordApplicationSelfHidden(pid: weChatPID, uptime: t0 + 0.7)
        #expect(harness.container.stageManager.selfHidingSuppressedPIDs.contains(weChatPID))

        // WeChat hides itself (isHidden: true, AX [])
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7723, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: weChatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true)
        ])
        harness.axClient.setWindows([], for: weChatPID)
        _ = await harness.container.windowTracker.refreshAll()

        let unhideCountBefore = harness.axClient.raisedWindows.count
        _ = try await harness.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)

        #expect(!harness.axClient.raisedWindows.dropFirst(unhideCountBefore).contains(wWeChat))
        let trackedWeChat = harness.container.windowTracker.window(for: wWeChat)
        #expect(trackedWeChat?.isHiddenByApp == true)
    }

    @Test("T2-P16-F07-03: Rapid Electron close and reopen within closeConfirmationDelay reconciles without duplicate or loss")
    func tier2RapidCloseAndReopenWithinConfirmationDelayReconciles() async throws {
        let topologyProvider = E2EFakeDisplayTopologyProvider()
        let pid: pid_t = 7726
        let wid = WindowID(77261)
        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.anthropic.claudefordesktop", localizedName: "Claude", isRegularActivationPolicy: true)
        ])
        let snap = AXWindowSnapshot(
            windowID: wid,
            pid: pid,
            title: "Claude",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 100, y: 100, width: 900, height: 640)
        )
        let axClient = E2EFakeAXClient()
        axClient.setWindows([snap], for: pid)
        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [(wid, pid)])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let gate = CloseConfirmationSleepGate()
        defer { gate.cancelAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(20),
            closeConfirmationDelay: .milliseconds(120),
            sleep: { try await gate.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().map(\.windowID) == [wid])

        // Rapid close followed by immediate reopen before closeConfirmationDelay fires
        axClient.setWindows([], for: pid)
        closeVerifier.setPresent(false, windowID: wid, pid: pid)
        await coordinator.handleAXEvent(AXObserverNotificationEvent(pid: pid, windowID: wid, kind: .windowDestroyed))
        await gate.waitUntilParked()
        #expect(await coordinator.pendingCloseWindowIDs() == [wid])

        axClient.setWindows([snap], for: pid)
        closeVerifier.setPresent(true, windowID: wid, pid: pid)
        gate.releaseAll()
        _ = await coordinator.refreshAll()

        let current = await coordinator.currentWindows()
        #expect(current.map(\.windowID) == [wid])
        #expect(await coordinator.pendingCloseWindowIDs().isEmpty)
    }

    @Test("T2-P16-F07-04: Unresponsive PID AX error preserves tracked window until WindowServer drops it via pruneDeadStageWindows")
    func tier2AXErrorDoesNotOrphanOnceWindowServerDropsDeadWindow() async throws {
        let wAlive = WindowID(77271)
        let wHung = WindowID(77272)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f07-04",
            windowSpecs: [
                (wAlive, 7727, "com.apple.Safari", "Safari", "Alive"),
                (wHung, 7728, "com.example.HungElectron", "Hung", "HungWin")
            ]
        )
        defer { harness.teardown() }

        // AX fails with timeout/cannotComplete on hung PID
        harness.axClient.setEnumerateError(.cannotComplete(7728), for: 7728)
        _ = await harness.container.windowTracker.refreshAll()
        #expect(harness.container.windowTracker.window(for: wHung) != nil)

        // Once WindowServer drops wHung, pruneDeadStageWindows removes it from Stage
        let wsList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: wAlive.rawValue),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(7727)),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: CGRect(x: 60, y: 80, width: 720, height: 540).dictionaryRepresentation as NSDictionary
            ]
        ]
        let pruned = harness.container.pruneDeadStageWindows(from: wsList)
        #expect(pruned.removedFromStages == 1)
        #expect(!(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wHung) ?? true))
        #expect(harness.container.stageManager.stage(for: stage.id)?.windows.contains(wAlive) == true)
    }

    @Test("T2-P16-F07-05: pruneDeadStageWindows and StageManager.pruneWindows safely no-op on empty WindowServer list")
    func tier2PruneDeadWindowsWithEmptyListSafelyNoOps() async throws {
        let wKeep = WindowID(77281)
        let (harness, stage, _, _, _) = try await seedTabStackHarness(
            prefix: "t2-f07-05",
            windowSpecs: [(wKeep, 7729, "com.apple.Safari", "Safari", "Keep")]
        )
        defer { harness.teardown() }

        let directRemoved = try harness.container.stageManager.pruneWindows(notIn: [])
        let coordRemoved = harness.container.pruneDeadStageWindows(from: [])
        #expect(directRemoved == 0)
        #expect(coordRemoved.removedFromStages == 0)
        #expect(coordRemoved.removedFromStash.isEmpty)
        #expect(harness.container.stageManager.stage(for: stage.id)?.windows == [wKeep])
    }

    // MARK: - Private Support

    private func waitUntilWindowRemoved(_ windowID: WindowID, from tracker: WindowTracker) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while tracker.window(for: windowID) != nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func seedSyncOnlySeededHarness(prefix: String) async throws -> (
        harness: E2EM8AppHarness,
        stage: Stage,
        monitor: MonitorSnapshot,
        sdKey: AppContainer.StageDisplayKey,
        preset: BentoPreset
    ) {
        let harness = E2EM8AppHarness(prefix: prefix)
        await harness.start()
        let stage = try #require(harness.container.stageManager.activeStage)
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let preset = try #require(harness.container.tabbedPresetStore.allPresets().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        return (harness, stage, monitor, sdKey, preset)
    }
}

private final class CloseConfirmationSleepGate: @unchecked Sendable {
    private struct State: Sendable {
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var parkedNotes: [CheckedContinuation<Void, Never>] = []
        var preOpened: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func sleep(_: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let (resumeNow, cancelledNow, notes) = lock.withLock {
                    state -> (Bool, Bool, [CheckedContinuation<Void, Never>]) in
                    if Task.isCancelled { return (false, true, []) }
                    if state.preOpened > 0 {
                        state.preOpened -= 1
                        return (true, false, [])
                    }
                    state.waiters[id] = continuation
                    let pending = state.parkedNotes
                    state.parkedNotes.removeAll()
                    return (false, false, pending)
                }
                if cancelledNow {
                    continuation.resume(throwing: CancellationError())
                } else if resumeNow {
                    continuation.resume()
                } else {
                    for note in notes { note.resume() }
                }
            }
        } onCancel: {
            let cont = lock.withLock { $0.waiters.removeValue(forKey: id) }
            cont?.resume(throwing: CancellationError())
        }
    }

    func waitUntilParked() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { state -> Bool in
                if !state.waiters.isEmpty { return true }
                state.parkedNotes.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func releaseAll() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, any Error>] in
            if state.waiters.isEmpty {
                state.preOpened += 1
                return []
            }
            let list = Array(state.waiters.values)
            state.waiters.removeAll()
            return list
        }
        for cont in waiters { cont.resume() }
    }

    func cancelAll() {
        let (waiters, notes) = lock.withLock { state -> ([CheckedContinuation<Void, any Error>], [CheckedContinuation<Void, Never>]) in
            let w = Array(state.waiters.values)
            let n = state.parkedNotes
            state.waiters.removeAll()
            state.parkedNotes.removeAll()
            return (w, n)
        }
        for cont in waiters { cont.resume(throwing: CancellationError()) }
        for note in notes { note.resume() }
    }
}
