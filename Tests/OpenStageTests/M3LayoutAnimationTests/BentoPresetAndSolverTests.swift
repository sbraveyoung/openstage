@testable import OpenStageLayout
@testable import OpenStagePersistence
import CoreGraphics
import Foundation
import Testing

@Suite("M3 BentoPreset, TabbedLayoutPresetStore & BentoLayoutSolver")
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
}
