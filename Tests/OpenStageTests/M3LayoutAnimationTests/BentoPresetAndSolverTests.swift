@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("M3 BentoPreset, TabbedLayoutPresetStore & BentoLayoutSolver", .serialized)
struct BentoPresetAndSolverTests {
    @Test("TabbedLayoutPresetStore persists atomically and quarantines corrupt tabbed-presets.json")
    func storeRoundtripAndQuarantine() throws {
        let dir = try M3TestFixtures.makeTempDirectory(prefix: "bento-store")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = TabbedLayoutPresetStore(paths: paths)
        #expect(store.allPresets().count == TabbedLayoutPresetStore.builtInPresets.count)

        let customPaneA = UUID()
        let customPaneB = UUID()
        let customPreset = BentoPreset(
            name: "Custom Coding",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.95, // should clamp to 0.85 on record roundtrip
                first: .pane(id: customPaneA, title: "Editor", pinnedBundleIDs: ["com.microsoft.VSCode"], activeTabIndex: 0),
                second: .pane(id: customPaneB, title: "Docs", pinnedBundleIDs: ["com.apple.Safari"], activeTabIndex: 0)
            )
        )
        let stageID = StageID()
        try store.upsertPreset(customPreset)
        try store.assignPreset(customPreset.id, to: stageID)

        // Reload in fresh store instance
        let reloadedStore = TabbedLayoutPresetStore(paths: paths)
        let outcome = try reloadedStore.load()
        if case .loaded = outcome {} else {
            Issue.record("Expected .loaded outcome")
        }
        let reloadedPreset = try #require(reloadedStore.preset(id: customPreset.id))
        #expect(reloadedPreset.name == "Custom Coding")
        if case let .split(_, _, ratio, _, _) = reloadedPreset.rootNode {
            #expect(ratio == BentoPresetNode.maxRatio)
        } else {
            Issue.record("Expected split node")
        }
        #expect(reloadedStore.assignedPreset(for: stageID)?.id == customPreset.id)

        // Built-in preset cannot be deleted; custom can
        #expect(throws: TabbedLayoutPresetStoreError.cannotDeleteBuiltInPreset(TabbedLayoutPresetStore.dualSplitPresetID)) {
            try reloadedStore.deletePreset(id: TabbedLayoutPresetStore.dualSplitPresetID)
        }
        try reloadedStore.deletePreset(id: customPreset.id)
        #expect(reloadedStore.preset(id: customPreset.id) == nil)
        #expect(reloadedStore.assignedPreset(for: stageID) == nil)

        // Corrupt file triggers quarantine and restores built-ins
        try Data("{not valid json".utf8).write(to: paths.tabbedPresetsURL)
        let corruptStore = TabbedLayoutPresetStore(paths: paths)
        let corruptOutcome = try corruptStore.load()
        if case let .quarantined(quarantineURL, _) = corruptOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        } else {
            Issue.record("Expected .quarantined outcome")
        }
        #expect(corruptStore.allPresets().count == TabbedLayoutPresetStore.builtInPresets.count)
    }

    @Test("BentoLayoutSolver handles tear-off, merge Tab, Option-swap, launcher, and locked structure enforcement")
    func solverInteractionsAndStructureLock() throws {
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let safeArea = CGRect(x: 0, y: 25, width: 1600, height: 975)

        var lockedPreset = try #require(
            TabbedLayoutPresetStore.builtInPresets.first(where: { $0.id == TabbedLayoutPresetStore.dualSplitPresetID })
        )
        // P0-6: built-in presets default to unlocked for interactive divider dragging, then we explicitly lock to verify enforcement.
        #expect(lockedPreset.isLockedStructure == false)
        lockedPreset.isLockedStructure = true

        let paneIDs = lockedPreset.rootNode.allPaneIDs
        let paneA = paneIDs[0]
        let paneB = paneIDs[1]

        var paneStates = solver.initialPaneStates(for: lockedPreset)
        let w1 = WindowID(101)
        let w2 = WindowID(102)
        let w3 = WindowID(103)

        // Merge tabs into panes (allowed when locked)
        try solver.dropWindow(w1, fromPane: nil, ontoPane: paneA, interaction: .mergeTab(activate: true), preset: &lockedPreset, paneStates: &paneStates)
        try solver.dropWindow(w2, fromPane: nil, ontoPane: paneA, interaction: .mergeTab(activate: true), preset: &lockedPreset, paneStates: &paneStates)
        try solver.dropWindow(w3, fromPane: nil, ontoPane: paneB, interaction: .mergeTab(activate: true), preset: &lockedPreset, paneStates: &paneStates)

        #expect(paneStates[paneA]?.windowIDs == [w1, w2])
        #expect(paneStates[paneA]?.activeWindowID == w2)
        #expect(paneStates[paneB]?.windowIDs == [w3])

        // Option-swap active windows between paneA (w2) and paneB (w3) (allowed when locked)
        let swapOutcome = try solver.dropWindow(w2, fromPane: paneA, ontoPane: paneB, interaction: .optionSwap(swapAllTabs: false), preset: &lockedPreset, paneStates: &paneStates)
        #expect(swapOutcome == .swappedPanes(sourcePaneID: paneA, targetPaneID: paneB))
        #expect(paneStates[paneA]?.activeWindowID == w3)
        #expect(paneStates[paneB]?.activeWindowID == w2)

        // Tear-off w2 from paneB into float frame -> paneB becomes empty with launcher state active
        let floatFrame = CGRect(x: 200, y: 200, width: 600, height: 400)
        let tearOutcome = try solver.dropWindow(w2, fromPane: paneB, ontoPane: nil, interaction: .tearOffToFloat(frame: floatFrame), preset: &lockedPreset, paneStates: &paneStates)
        #expect(tearOutcome == .tornOffToFloat(windowID: w2, frame: floatFrame, sourcePaneID: paneB))
        #expect(paneStates[paneB]?.windowIDs.isEmpty == true)
        #expect(paneStates[paneB]?.launcherState.isEmpty == true)

        // Empty-pane launcher: request launch and claim newly created window
        let launcherState = try solver.launchAppInEmptyPane(bundleID: "com.apple.Terminal", paneID: paneB, paneStates: &paneStates)
        #expect(launcherState.pendingLaunchBundleID == "com.apple.Terminal")
        let claimedPane = solver.consumePendingLaunch(forBundleID: "com.apple.Terminal", windowID: WindowID(104), paneStates: &paneStates)
        #expect(claimedPane == paneB)
        #expect(paneStates[paneB]?.activeWindowID == WindowID(104))
        #expect(paneStates[paneB]?.launcherState.isEmpty == false)
        #expect(paneStates[paneB]?.launcherState.pendingLaunchBundleID == nil)

        // Locked structure MUST reject splitPane, removePane, and resizeSplit
        #expect(throws: BentoLayoutError.structureLocked(presetID: lockedPreset.id)) {
            try solver.dropWindow(WindowID(105), fromPane: nil, ontoPane: paneB, interaction: .splitPane(axis: .vertical, slot: .second), preset: &lockedPreset, paneStates: &paneStates)
        }
        #expect(throws: BentoLayoutError.structureLocked(presetID: lockedPreset.id)) {
            try solver.removePane(paneB, from: &lockedPreset, paneStates: &paneStates)
        }
        let solvedLocked = solver.solve(preset: lockedPreset, in: safeArea, gap: 8, paneStates: paneStates)
        let splitID = try #require(solvedLocked.splitHandles.first?.splitID)
        #expect(throws: BentoLayoutError.structureLocked(presetID: lockedPreset.id)) {
            try solver.resizeSplit(splitID: splitID, newRatio: 0.7, in: &lockedPreset)
        }

        // Unlocking structure allows split, resize, and remove
        lockedPreset.isLockedStructure = false
        let splitOutcome = try solver.dropWindow(WindowID(105), fromPane: nil, ontoPane: paneB, interaction: .splitPane(axis: .vertical, slot: .second), preset: &lockedPreset, paneStates: &paneStates)
        if case let .splitCreatedPane(newPaneID, _, _) = splitOutcome {
            #expect(lockedPreset.rootNode.paneCount == 3)
            #expect(paneStates[newPaneID]?.activeWindowID == WindowID(105))
        } else {
            Issue.record("Expected splitCreatedPane when unlocked")
        }
    }

    @Test("BentoPresetNode & BentoLayoutSolver resist NaN/Inf ratios, duplicate reconcileWindows entries, and built-in isBuiltIn stripping")
    func bentoNonFiniteDuplicateReconcileAndBuiltInProtection() throws {
        for badRatio in [Double.nan, .infinity, -.infinity] {
            #expect(BentoPresetNode.clampRatio(badRatio) == 0.5)
        }

        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let safeArea = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let p0 = UUID()
        let p1 = UUID()
        var preset = BentoPreset(
            name: "Pinned Test",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: p0, title: "General", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: p1, title: "Xcode", pinnedBundleIDs: ["com.apple.Xcode"], activeTabIndex: 0)
            )
        )
        let splitID = try #require(solver.solve(preset: preset, in: safeArea, paneStates: [:]).splitHandles.first?.splitID)

        for badRatio in [Double.nan, .infinity, -.infinity] {
            let resized = try solver.resizeSplit(splitID: splitID, newRatio: badRatio, in: &preset)
            #expect(resized == 0.5)
            let solved = solver.solve(preset: preset, in: safeArea, paneStates: [:])
            for pane in solved.panes {
                #expect(pane.frame.minX.isFinite && pane.frame.width > 0 && pane.frame.height > 0)
            }
        }

        // Duplicate WindowID in reconcileWindows must not steal pinned window into least-populated pane
        var paneStates = solver.initialPaneStates(for: preset)
        solver.reconcileWindows(
            [(WindowID(99), "com.apple.Xcode"), (WindowID(99), nil)],
            preset: preset,
            paneStates: &paneStates
        )
        #expect(paneStates[p1]?.windowIDs == [WindowID(99)])
        #expect(paneStates[p0]?.windowIDs.isEmpty == true)

        // Built-in preset cannot have isBuiltIn stripped via upsertPreset
        let dir = try M3TestFixtures.makeTempDirectory(prefix: "bento-builtin-guard")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TabbedLayoutPresetStore(paths: AppSupportPaths(rootURL: dir))
        var spoofed = try #require(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        spoofed.isBuiltIn = false
        spoofed.name = "Attempted Strip"
        try store.upsertPreset(spoofed)

        let stored = try #require(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        #expect(stored.isBuiltIn == true)
        #expect(throws: TabbedLayoutPresetStoreError.cannotDeleteBuiltInPreset(TabbedLayoutPresetStore.dualSplitPresetID)) {
            try store.deletePreset(id: TabbedLayoutPresetStore.dualSplitPresetID)
        }
    }

    @Test("All 9 built-in presets align names, en/zh-Hans localizations, and geometric invariants")
    func builtInPresetsAlignmentAndGeometryInvariants() throws {
        let builtIns = TabbedLayoutPresetStore.builtInPresets
        #expect(builtIns.count == 9)

        let expectedNames: [UUID: (en: String, zh: String)] = [
            TabbedLayoutPresetStore.dualSplitPresetID: ("Dual Split (50/50)", "左右双分屏 (50/50)"),
            TabbedLayoutPresetStore.focusSidebarPresetID: ("Focus + Sidebar (65/35)", "主区 + 侧栏 (65/35)"),
            TabbedLayoutPresetStore.bentoTrioPresetID: ("Grid Trio (1+2)", "三分格 (1+2)"),
            TabbedLayoutPresetStore.threeColumnsPresetID: ("Three Columns", "三列布局"),
            TabbedLayoutPresetStore.centeredFocusPresetID: ("Centered Focus", "居中专注"),
            TabbedLayoutPresetStore.centeredDualPresetID: ("Centered Dual", "居中双分屏"),
            TabbedLayoutPresetStore.topBottomSplitPresetID: ("Top + Bottom (50/50)", "上下双分屏 (50/50)"),
            TabbedLayoutPresetStore.quadGridPresetID: ("2×2 Quad Grid", "四宫格 (2×2)"),
            TabbedLayoutPresetStore.singleFullTabbedPresetID: ("Single Tabbed Stack", "单区域标签页")
        ]

        let solver = BentoLayoutSolver(defaultTabBarHeight: 0)
        let paritySizes = [
            CGSize(width: 56, height: 36),
            CGSize(width: 400, height: 170),
            CGSize(width: 1920, height: 1080),
            CGSize(width: 2560, height: 1440)
        ]
        let desktopSizes = [CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440)]

        #expect(BentoLayoutWireframeGeometry.paneRects(rootNode: builtIns[0].rootNode, canvasBounds: builtIns[0].canvasBounds, in: .zero).isEmpty)
        #expect(BentoLayoutWireframeGeometry.paneRects(rootNode: builtIns[0].rootNode, canvasBounds: builtIns[0].canvasBounds, in: CGSize(width: -10, height: 20)).isEmpty)
        #expect(BentoLayoutWireframeGeometry.paneRects(rootNode: builtIns[0].rootNode, canvasBounds: builtIns[0].canvasBounds, in: CGSize(width: CGFloat.nan, height: 20)).isEmpty)

        for preset in builtIns {
            let expected = try #require(expectedNames[preset.id])
            #expect(preset.name == expected.en)
            #expect(L10n.localizedPresetName(id: preset.id, fallbackName: preset.name, language: .english) == expected.en)
            #expect(L10n.localizedPresetName(id: preset.id, fallbackName: preset.name, language: .simplifiedChinese) == expected.zh)

            for size in paritySizes {
                let bounds = CGRect(origin: .zero, size: size)
                let solved = solver.solve(preset: preset, in: bounds, gap: 0, paneStates: [:])
                let wireframe = BentoLayoutWireframeGeometry.paneRects(
                    rootNode: preset.rootNode,
                    canvasBounds: preset.canvasBounds,
                    in: size
                )
                #expect(wireframe.count == solved.panes.count)
                for (wf, pane) in zip(wireframe, solved.panes) {
                    #expect(wf.id == pane.id)
                    #expect(wf.rect == pane.frame, "Wireframe vs solver mismatch for \(preset.name) at \(size)")
                }
            }

            for size in desktopSizes {
                let bounds = CGRect(origin: .zero, size: size)
                let solved = solver.solve(preset: preset, in: bounds, gap: 0, paneStates: [:])
                let frames = solved.panes.map(\.frame)

                switch preset.id {
                case TabbedLayoutPresetStore.dualSplitPresetID:
                    #expect(frames.count == 2)
                    #expect(frames[0].maxX == frames[1].minX)
                    #expect(abs(frames[0].width - frames[1].width) <= 1.0)
                    #expect(frames[0].height == size.height && frames[1].height == size.height)

                case TabbedLayoutPresetStore.focusSidebarPresetID:
                    #expect(frames.count == 2)
                    #expect(frames[0].maxX == frames[1].minX)
                    #expect(abs(frames[0].width / size.width - 0.65) < 0.005)
                    #expect(abs(frames[1].width / size.width - 0.35) < 0.005)

                case TabbedLayoutPresetStore.bentoTrioPresetID:
                    #expect(frames.count == 3)
                    #expect(abs(frames[0].width / size.width - 0.60) < 0.005)
                    #expect(frames[0].height == size.height)
                    #expect(frames[0].maxX == frames[1].minX && frames[0].maxX == frames[2].minX)
                    #expect(frames[1].maxY == frames[2].minY)
                    #expect(abs(frames[1].height - frames[2].height) <= 1.0)

                case TabbedLayoutPresetStore.threeColumnsPresetID:
                    #expect(frames.count == 3)
                    #expect(frames[0].maxX == frames[1].minX && frames[1].maxX == frames[2].minX)
                    #expect(frames.allSatisfy { $0.height == size.height })
                    let widths = frames.map(\.width)
                    let maxDiff = (widths.max() ?? 0) - (widths.min() ?? 0)
                    #expect(maxDiff <= 1.0, "Three Columns widths \(widths) differed by \(maxDiff)pt on \(size)")

                case TabbedLayoutPresetStore.centeredFocusPresetID:
                    #expect(frames.count == 1)
                    #expect(abs(frames[0].midX - size.width / 2.0) <= 1.0)
                    #expect(abs(frames[0].midY - size.height / 2.0) <= 1.0)
                    #expect(abs(frames[0].width - size.width * 0.76) <= 2.0)
                    #expect(abs(frames[0].height - size.height * 0.86) <= 2.0)

                case TabbedLayoutPresetStore.centeredDualPresetID:
                    #expect(frames.count == 2)
                    #expect(frames[0].maxX == frames[1].minX)
                    #expect(abs(frames[0].width - frames[1].width) <= 1.0)
                    let union = frames[0].union(frames[1])
                    #expect(abs(union.midX - size.width / 2.0) <= 1.0)
                    #expect(abs(union.midY - size.height / 2.0) <= 1.0)
                    #expect(abs(union.width - size.width * 0.84) <= 2.0)
                    #expect(abs(union.height - size.height * 0.88) <= 2.0)

                case TabbedLayoutPresetStore.topBottomSplitPresetID:
                    #expect(frames.count == 2)
                    #expect(frames[0].maxY == frames[1].minY)
                    #expect(abs(frames[0].height - frames[1].height) <= 1.0)
                    #expect(frames[0].width == size.width && frames[1].width == size.width)

                case TabbedLayoutPresetStore.quadGridPresetID:
                    #expect(frames.count == 4)
                    #expect(abs(frames[0].width - frames[2].width) <= 1.0)
                    #expect(abs(frames[0].height - frames[1].height) <= 1.0)
                    #expect(abs(frames[2].height - frames[3].height) <= 1.0)
                    #expect(frames[0].maxX == frames[2].minX && frames[1].maxX == frames[3].minX)
                    #expect(frames[0].maxY == frames[1].minY && frames[2].maxY == frames[3].minY)

                case TabbedLayoutPresetStore.singleFullTabbedPresetID:
                    #expect(frames == [bounds])

                default:
                    Issue.record("Unexpected built-in preset ID \(preset.id)")
                }
            }
        }
    }

    @Test("TabbedLayoutPresetStore.load reconciles legacy 0.33 Three Columns and legacy built-in names while preserving hotkeys")
    func legacyDiskPresetsReconciliationPreservesHotkeys() throws {
        let dir = try M3TestFixtures.makeTempDirectory(prefix: "bento-legacy-reconcile")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let customHotkey = ShortcutKeyCombo(keyCode: 20, modifiers: [.command, .option])
        let trioHotkey = ShortcutKeyCombo(keyCode: 21, modifiers: [.command, .option])

        let legacyThreeColumns = BentoPreset(
            id: TabbedLayoutPresetStore.threeColumnsPresetID,
            name: "Three Columns",
            isBuiltIn: true,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.33,
                first: .pane(id: UUID(uuidString: "21111111-1111-4111-8111-111111111108")!, title: "Left", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .pane(id: UUID(uuidString: "21111111-1111-4111-8111-111111111109")!, title: "Center", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: UUID(uuidString: "21111111-1111-4111-8111-11111111110A")!, title: "Right", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            ),
            hotkey: customHotkey
        )
        let legacyTrio = BentoPreset(
            id: TabbedLayoutPresetStore.bentoTrioPresetID,
            name: "Bento Trio (1+2)",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: try #require(TabbedLayoutPresetStore.builtInPresets.first { $0.id == TabbedLayoutPresetStore.bentoTrioPresetID }?.rootNode),
            hotkey: trioHotkey
        )
        let legacySidebar = BentoPreset(
            id: TabbedLayoutPresetStore.focusSidebarPresetID,
            name: "Main + Sidebar (65/35)",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: try #require(TabbedLayoutPresetStore.builtInPresets.first { $0.id == TabbedLayoutPresetStore.focusSidebarPresetID }?.rootNode)
        )

        let record = TabbedPresetStoreRecord(
            updatedAt: Date(),
            presets: [legacyThreeColumns.record, legacyTrio.record, legacySidebar.record],
            stagePresetAssignments: [:]
        )
        try DurableFile().writeAtomically(record, to: paths.tabbedPresetsURL)

        let store = TabbedLayoutPresetStore(paths: paths)
        _ = try store.load(ensureBuiltInsPresent: true)

        let reconciledThreeCols = try #require(store.preset(id: TabbedLayoutPresetStore.threeColumnsPresetID))
        #expect(reconciledThreeCols.hotkey == customHotkey)
        #expect(reconciledThreeCols.isLockedStructure == true)
        if case let .split(_, .horizontal, ratio, _, _) = reconciledThreeCols.rootNode {
            #expect(abs(ratio - (1.0 / 3.0)) < 0.0001)
        } else {
            Issue.record("Expected horizontal split root for Three Columns")
        }

        let reconciledTrio = try #require(store.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID))
        #expect(reconciledTrio.name == "Grid Trio (1+2)")
        #expect(reconciledTrio.hotkey == trioHotkey)

        let reconciledSidebar = try #require(store.preset(id: TabbedLayoutPresetStore.focusSidebarPresetID))
        #expect(reconciledSidebar.name == "Focus + Sidebar (65/35)")
        #expect(store.allPresets().count == TabbedLayoutPresetStore.builtInPresets.count)
        #expect(L10n.localizedPresetName(id: TabbedLayoutPresetStore.bentoTrioPresetID, fallbackName: "Bento Trio (1+2)", language: .simplifiedChinese) == "三分格 (1+2)")
        #expect(L10n.localizedPresetName(id: TabbedLayoutPresetStore.focusSidebarPresetID, fallbackName: "Main + Sidebar (65/35)", language: .simplifiedChinese) == "主区 + 侧栏 (65/35)")

        // Customized Three Columns ratio (0.25) must NOT be overwritten on load
        var customized = reconciledThreeCols
        if case let .split(rootID, axis, _, first, second) = customized.rootNode {
            customized.rootNode = .split(id: rootID, axis: axis, ratio: 0.25, first: first, second: second)
        }
        try store.upsertPreset(customized, persist: true)
        let reloadedStore = TabbedLayoutPresetStore(paths: paths)
        _ = try reloadedStore.load(ensureBuiltInsPresent: true)
        let reloadedThreeCols = try #require(reloadedStore.preset(id: TabbedLayoutPresetStore.threeColumnsPresetID))
        if case let .split(_, .horizontal, ratio, _, _) = reloadedThreeCols.rootNode {
            #expect(abs(ratio - 0.25) < 0.0001)
        } else {
            Issue.record("Expected horizontal split root for customized Three Columns")
        }
    }

    @Test("SettingsViewModel.assignBentoPresetToActiveStage clears canvasBoundsOverride, updates synchronously, and preserves undo")
    @MainActor
    func settingsViewModelAssignBentoPresetParityAndUndo() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(99001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9901, bundleIdentifier: "com.presetparity.app", localizedName: "ParityApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 9901, title: "Main", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 9901)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stageID)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: stageID, persist: true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)

        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: harness.container.monitorManager.connectedMonitors()[0].stableKey)
        harness.container.canvasBoundsOverrideByStageDisplay[sdKey] = PersistedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        let undoCountBefore = harness.container.layoutUndoStack.undoCount
        let frameCountBefore = harness.axClient.setFrameHistory.count

        // Call SettingsViewModel synchronously
        harness.container.settingsViewModel.assignBentoPresetToActiveStage(TabbedLayoutPresetStore.threeColumnsPresetID)

        // Synchronous guarantees
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == TabbedLayoutPresetStore.threeColumnsPresetID)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay.keys.contains(where: { $0.stageID == stageID }) == false)
        #expect(harness.container.layoutUndoStack.undoCount == undoCountBefore + 1)

        // Wait for async retile tail to apply 1/3 width (1920 / 3 = 640pt)
        let targetPaneIDs = Set(try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.threeColumnsPresetID)).rootNode.allPaneIDs)
        for _ in 0..<150 {
            let hasFrame = harness.axClient.setFrameHistory[frameCountBefore...].contains { $0.windowID == w1 }
            let hasOverlays = Set(harness.container.presetPaneTabOverlayController.activeModels.keys) == targetPaneIDs
            if hasFrame && hasOverlays { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let appliedFrame = try #require(harness.axClient.setFrameHistory[frameCountBefore...].last { $0.windowID == w1 }?.frame)
        #expect(abs(appliedFrame.width - 640.0) <= 1.0)

        // Undo restores Dual Split AND the pre-assign canvasBoundsOverride (1920 * 0.5 * 0.5 = 480pt)
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabbedPresetStore.assignedPresetID(for: stageID) == TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(harness.container.canvasBoundsOverrideByStageDisplay[sdKey] == PersistedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        let restoredFrame = try #require(harness.axClient.setFrameHistory.last { $0.windowID == w1 }?.frame)
        #expect(abs(restoredFrame.width - 480.0) <= 1.0)
    }

    @Test("TabbedLayoutPresetStore.load repairs structurally collapsed built-in presets on disk while preserving hotkeys, custom ratios, and custom presets")
    func collapsedBuiltInPresetsAutoRepairAndReset() throws {
        let dir = try M3TestFixtures.makeTempDirectory(prefix: "bento-collapsed-repair")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let dualHotkey = ShortcutKeyCombo(keyCode: 18, modifiers: [.command, .option])
        let trioHotkey = ShortcutKeyCombo(keyCode: 19, modifiers: [.command, .option])
        let threeColHotkey = ShortcutKeyCombo(keyCode: 20, modifiers: [.command, .option])

        // Reproduce real on-disk drift: 4 built-in presets collapsed into single panes (plus shifted canvasBounds on Dual Split).
        let collapsedDual = BentoPreset(
            id: TabbedLayoutPresetStore.dualSplitPresetID,
            name: "Dual Split (50/50)",
            isBuiltIn: true,
            isLockedStructure: true,
            rootNode: .pane(id: UUID(), title: "窗格 2", pinnedBundleIDs: [], activeTabIndex: 0),
            canvasBounds: PersistedRect(x: 0.35, y: 0.25, width: 0.65, height: 0.75),
            hotkey: dualHotkey
        )
        let collapsedTrio = BentoPreset(
            id: TabbedLayoutPresetStore.bentoTrioPresetID,
            name: "Grid Trio (1+2)",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .pane(
                id: UUID(uuidString: "21111111-1111-4111-8111-111111111107")!,
                title: "Terminal",
                pinnedBundleIDs: ["com.apple.Terminal"],
                activeTabIndex: 0
            ),
            hotkey: trioHotkey
        )
        let collapsedThreeCols = BentoPreset(
            id: TabbedLayoutPresetStore.threeColumnsPresetID,
            name: "Three Columns",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .pane(id: UUID(), title: "窗格 2", pinnedBundleIDs: [], activeTabIndex: 0),
            hotkey: threeColHotkey
        )
        let collapsedTopBottom = BentoPreset(
            id: TabbedLayoutPresetStore.topBottomSplitPresetID,
            name: "Top + Bottom (50/50)",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .pane(id: UUID(), title: "窗格 2", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let customSidebar = BentoPreset(
            id: TabbedLayoutPresetStore.focusSidebarPresetID,
            name: "Focus + Sidebar (65/35)",
            isBuiltIn: true,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.72,
                first: .pane(id: UUID(uuidString: "21111111-1111-4111-8111-111111111103")!, title: "Main Focus", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: UUID(uuidString: "21111111-1111-4111-8111-111111111104")!, title: "Sidebar", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let userCustomID = UUID()
        let userCustom = BentoPreset(
            id: userCustomID,
            name: "My Single Pane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: UUID(), title: "Solo", pinnedBundleIDs: [], activeTabIndex: 0)
        )

        let record = TabbedPresetStoreRecord(
            updatedAt: Date(),
            presets: [
                collapsedDual.record,
                customSidebar.record,
                collapsedTrio.record,
                collapsedThreeCols.record,
                collapsedTopBottom.record,
                userCustom.record
            ],
            stagePresetAssignments: [:]
        )
        try DurableFile().writeAtomically(record, to: paths.tabbedPresetsURL)

        let store = TabbedLayoutPresetStore(paths: paths)
        _ = try store.load(ensureBuiltInsPresent: true)

        let repairedDual = try #require(store.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        #expect(repairedDual.rootNode.paneCount == 2)
        #expect(repairedDual.canvasBounds == BentoPreset.fullScreenCanvasBounds)
        #expect(repairedDual.hotkey == dualHotkey)
        #expect(repairedDual.isLockedStructure == true)
        #expect(TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry(repairedDual))

        let repairedTrio = try #require(store.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID))
        #expect(repairedTrio.rootNode.paneCount == 3)
        #expect(repairedTrio.hotkey == trioHotkey)
        let terminalDesc = repairedTrio.rootNode.allPaneDescriptors().first { $0.id == UUID(uuidString: "21111111-1111-4111-8111-111111111107")! }
        #expect(terminalDesc?.pinnedBundleIDs == ["com.apple.Terminal"])

        let repairedThreeCols = try #require(store.preset(id: TabbedLayoutPresetStore.threeColumnsPresetID))
        #expect(repairedThreeCols.rootNode.paneCount == 3)
        #expect(repairedThreeCols.hotkey == threeColHotkey)
        #expect(TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry(repairedThreeCols))

        let repairedTopBottom = try #require(store.preset(id: TabbedLayoutPresetStore.topBottomSplitPresetID))
        #expect(repairedTopBottom.rootNode.paneCount == 2)
        if case .split(_, .vertical, let ratio, .pane, .pane) = repairedTopBottom.rootNode {
            #expect(abs(ratio - 0.5) < 0.001)
        } else {
            Issue.record("Expected vertical 50/50 split for repaired Top + Bottom")
        }

        // Topology-matching custom ratio on Focus + Sidebar (0.72) must be preserved until explicit reset.
        let keptSidebar = try #require(store.preset(id: TabbedLayoutPresetStore.focusSidebarPresetID))
        #expect(!TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry(keptSidebar))
        if case let .split(_, .horizontal, ratio, _, _) = keptSidebar.rootNode {
            #expect(abs(ratio - 0.72) < 0.001)
        } else {
            Issue.record("Expected horizontal split for Focus + Sidebar")
        }

        // Explicit resetBuiltInPreset restores canonical 0.65 ratio while keeping user custom preset intact.
        try store.resetBuiltInPreset(id: TabbedLayoutPresetStore.focusSidebarPresetID, persist: true)
        let resetSidebar = try #require(store.preset(id: TabbedLayoutPresetStore.focusSidebarPresetID))
        #expect(TabbedLayoutPresetStore.matchesCanonicalBuiltInGeometry(resetSidebar))
        #expect(store.preset(id: userCustomID)?.name == "My Single Pane")

        // Auto-repair persisted back to disk (fresh raw decode sees 3 panes for Three Columns).
        let raw = try DurableFile().readMigratableOrQuarantineWithOutcome(TabbedPresetStoreRecord.self, from: paths.tabbedPresetsURL)
        if case let .loaded(persistedRecord) = raw {
            let diskThreeCols = try #require(persistedRecord.presets.first { $0.id == TabbedLayoutPresetStore.threeColumnsPresetID })
            #expect(BentoPreset(record: diskThreeCols).rootNode.paneCount == 3)
        } else {
            Issue.record("Expected reconciled tabbed-presets.json persisted on disk")
        }
    }
}
