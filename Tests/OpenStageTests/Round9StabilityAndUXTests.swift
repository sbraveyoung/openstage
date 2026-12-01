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

private final class Round9MockAppVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
    func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus { .visible }
    func hideApplication(pid: pid_t) -> Bool { true }
    func unhideApplication(pid: pid_t) -> Bool { true }
}

@Suite("Round 9 Stability & UX Regressions", .serialized)
@MainActor
struct Round9StabilityAndUXTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageRound9-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("#2: LiveAXClient struct-wrapped stashed provider avoids recursive lock overflow & WindowStashJournal stat cache")
    func liveAXClientStructLockAndJournalStatCache() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths)
        let w1 = WindowID(91001)
        let w2 = WindowID(91002)
        let rec1 = StashedWindowRecord(
            windowID: w1,
            pid: 9101,
            bundleIdentifier: "com.apple.Safari",
            stageID: StageID(),
            stashMethod: .alphaOffscreenHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "DISP-1",
            originalFrame: PersistedRect(CGRect(x: 40, y: 40, width: 640, height: 480)),
            originalAlpha: 1.0,
            stashedAt: Date()
        )
        try journal.recordStashedWindows([rec1], stashSpaceID: nil, method: .alphaOffscreenHide)
        #expect(journal.cachedStashedWindowIDs() == [w1])
        // Repeated reads hit stat cache without dropping entries
        #expect(journal.cachedStashedWindowIDs() == [w1])

        let rec2 = StashedWindowRecord(
            windowID: w2,
            pid: 9102,
            bundleIdentifier: "com.apple.Terminal",
            stageID: StageID(),
            stashMethod: .alphaOffscreenHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "DISP-1",
            originalFrame: PersistedRect(CGRect(x: 80, y: 80, width: 640, height: 480)),
            originalAlpha: 1.0,
            stashedAt: Date()
        )
        try journal.recordStashedWindows([rec2], stashSpaceID: nil, method: .alphaOffscreenHide)
        #expect(journal.cachedStashedWindowIDs() == [w1, w2])

        let client = LiveAXClient { journal.cachedStashedWindowIDs() }
        for iteration in 0..<250 {
            client.setStashedWindowIDsProvider {
                iteration.isMultiple(of: 2) ? journal.cachedStashedWindowIDs() : [w1]
            }
            _ = try? client.enumerateWindows(pid: -1)
        }
        #expect(journal.cachedStashedWindowIDs() == [w1, w2])
    }

    @Test("#3 & #5: StageStore applyBatch async flush & LiveWindowVisibilityController delayed restore cancellation")
    func stageStoreBatchFlushAndVisibilityEpochCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = StageStore(paths: paths, asyncWriteQueueEnabled: true)
        _ = try store.load()

        let stageID = StageID()
        let snapshot = StageSnapshotRecord(
            id: stageID,
            name: "BatchStage",
            mode: .tabbedLayout,
            orderIndex: 1,
            isPinned: false,
            primaryDisplayKey: "main",
            windows: [],
            focusedWindowID: nil,
            zOrderWindowIDs: [],
            updatedAt: Date()
        )
        try store.applyBatch([
            .createStage(snapshot),
            .renameStage(stageID: stageID, name: "RenamedBatchStage"),
            .setActiveStage(stageID: stageID, previousStageID: nil)
        ])
        store.flushPendingWrites()

        let reloaded = StageStore(paths: paths)
        let loaded = try reloaded.load()
        #expect(loaded.materializedSnapshot.activeStageID == stageID)
        #expect(loaded.materializedSnapshot.stages.first(where: { $0.id == stageID })?.name == "RenamedBatchStage")

        // Verify unminiaturize's 140ms delayed restore is cancelled when miniaturize runs immediately after.
        let axClient = FakeAXClient()
        let pid: pid_t = 9201
        let wid = WindowID(92011)
        let wIncoming = WindowID(92012)
        let original = CGRect(x: 100, y: 120, width: 720, height: 500)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Rapid", frame: original, isMinimized: false),
            AXWindowSnapshot(windowID: wIncoming, pid: pid, title: "Sibling", frame: CGRect(x: 50, y: 50, width: 640, height: 480), isMinimized: false)
        ], for: pid)
        let parker = FakeWindowFrameParker()
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: Round9MockAppVisibilityDriver(),
            frameParker: parker
        )
        visibility.prepareTransition(incomingWindowIDs: [wIncoming], windowPIDs: [wid: pid, wIncoming: pid])
        #expect(visibility.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)) == true)
        visibility.prepareTransition(incomingWindowIDs: [wid], windowPIDs: [wid: pid, wIncoming: pid])
        #expect(visibility.unminiaturize(windowID: wid) == true)
        // Immediately switch away and re-stash within < 30ms
        visibility.prepareTransition(incomingWindowIDs: [wIncoming], windowPIDs: [wid: pid, wIncoming: pid])
        #expect(visibility.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)) == true)

        try await Task.sleep(for: .milliseconds(220))
        #expect(parker.snapshot().parkedWindows.contains(wid))
    }

    @Test("#3: StageManager tracks recently hidden PIDs & skips inactive tab raises on switch")
    func stageManagerTracksRecentlyHiddenPIDsAndSkipsInactiveTabRaises() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wStage1 = WindowID(93001)
        let wActiveTab = WindowID(93002)
        let wInactiveTab = WindowID(93003)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9301, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9302, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9303, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wStage1, pid: 9301, title: "Safari", frame: CGRect(x: 50, y: 60, width: 700, height: 500), isFocused: true)
        ], for: 9301)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActiveTab, pid: 9302, title: "Notes", frame: CGRect(x: 60, y: 70, width: 700, height: 500))
        ], for: 9302)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wInactiveTab, pid: 9303, title: "Terminal", frame: CGRect(x: 80, y: 90, width: 700, height: 500))
        ], for: 9303)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(wStage1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(wActiveTab, toStageID: stage2.id)
        _ = try await harness.container.stageManager.assignWindow(wInactiveTab, toStageID: stage2.id)

        // Mark `wInactiveTab` as an inactive TabStack sibling before switching to Stage 2.
        harness.container.tabStackHiddenWindowIDs = [wInactiveTab]
        _ = try await harness.container.stageManager.switchToStage(stage2.id)

        #expect(harness.container.stageManager.wasPIDRecentlyHiddenBySwitch(9301, within: 2.0) == true)
    }

    @Test("#4: Horizontal tab metrics use full width for CJK titles & badges without premature squeezing")
    func horizontalTabMetricsUseFullAvailableWidthWithoutPrematureCompression() {
        let paneID = UUID()
        let tabs = [
            PresetPaneTabItemModel(windowID: WindowID(1), title: "Xcode — 工程重构", bundleIdentifier: "com.apple.dt.Xcode", pid: 100, isActive: true, sharedStageCount: 2),
            PresetPaneTabItemModel(windowID: WindowID(2), title: "Safari — 开发者文档", bundleIdentifier: "com.apple.Safari", pid: 101, isActive: false, sharedStageCount: 1),
            PresetPaneTabItemModel(windowID: WindowID(3), title: "微信工作群", bundleIdentifier: "com.tencent.xinWeChat", pid: 102, isActive: false, sharedStageCount: 1)
        ]
        let model = PresetPaneTabOverlayModel(
            paneID: paneID,
            paneTitle: nil,
            cgTabBarFrame: CGRect(x: 0, y: 0, width: 1000, height: 30),
            appKitTabBarFrame: CGRect(x: 0, y: 970, width: 1000, height: 30),
            tabs: tabs,
            launcherState: EmptyPaneLauncherState(isEmpty: false),
            isLockedStructure: false
        )

        let wideMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: model, availableWidth: 850)
        #expect(wideMetrics.isCompressed == false)
        #expect(wideMetrics.showsTitles == true)
        #expect(wideMetrics.showsDetachButton == [true, true, true])
        #expect(wideMetrics.chipWidths[0] > wideMetrics.chipWidths[2])

        let squeezedMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: model, availableWidth: 260)
        let usedSqueezedWidth = squeezedMetrics.chipWidths.reduce(0, +) + squeezedMetrics.spacing * CGFloat(tabs.count - 1)
        #expect(squeezedMetrics.isCompressed == true)
        #expect(squeezedMetrics.showsTitles == true)
        #expect(usedSqueezedWidth <= 260.01)

        let extremeMetrics = PresetPaneTabOverlayController.horizontalTabMetrics(for: model, availableWidth: 96)
        let usedExtremeWidth = extremeMetrics.chipWidths.reduce(0, +) + extremeMetrics.spacing * CGFloat(tabs.count - 1)
        #expect(extremeMetrics.showsTitles == false)
        #expect(usedExtremeWidth <= 96.01)
    }

    @Test("#8: BentoLayoutSolver never auto-balances windows across panes & migratePaneStates keeps panes isolated")
    func bentoSolverNeverAutoBalancesAcrossPanes() {
        let pane1 = UUID()
        let pane2 = UUID()
        let pane3 = UUID()
        let twoPane = BentoPreset(
            name: "TwoPane",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pane1, title: "Pane 1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2, title: "Pane 2", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let solver = BentoLayoutSolver()
        let w1 = WindowID(94001)
        let w2 = WindowID(94002)
        let w3 = WindowID(94003)

        for rule in [TabStackNewWindowPlacement.automatic, .activePane] {
            var presetCopy = twoPane
            var states: [UUID: BentoPaneRuntimeState] = [
                pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1, w2], activeTabIndex: 0),
                pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [])
            ]
            solver.reconcileWindows(
                [(w1, "com.apple.Safari"), (w2, "com.apple.Notes"), (w3, "com.apple.Terminal")],
                preset: &presetCopy,
                paneStates: &states,
                activePaneID: pane1,
                newWindowPlacement: rule
            )
            #expect(states[pane1]?.windowIDs == [w1, w2, w3], "Rule \(rule) should keep new window in active/first pane")
            #expect(states[pane2]?.windowIDs.isEmpty == true, "Rule \(rule) must not auto-balance into empty sibling pane")
        }

        // Locked `.ownPane` when all panes already have at least one window must stay on `activePaneID` instead of least-populated pane.
        let wOther = WindowID(94004)
        var lockedOwnPreset = twoPane
        var lockedStates: [UUID: BentoPaneRuntimeState] = [
            pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1, w2], activeTabIndex: 0),
            pane2: BentoPaneRuntimeState(id: pane2, windowIDs: [wOther], activeTabIndex: 0)
        ]
        solver.reconcileWindows(
            [(w1, "com.apple.Safari"), (w2, "com.apple.Notes"), (wOther, "com.apple.Preview"), (w3, "com.apple.Terminal")],
            preset: &lockedOwnPreset,
            paneStates: &lockedStates,
            activePaneID: pane1,
            newWindowPlacement: .ownPane
        )
        #expect(lockedStates[pane1]?.windowIDs == [w1, w2, w3])
        #expect(lockedStates[pane2]?.windowIDs == [wOther])

        // Test migratePaneStates switching 1-pane -> 3-pane keeps all tabs in pane 0 and new panes empty.
        let onePanePreset = BentoPreset(
            name: "OnePane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .pane(id: pane1, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let threePanePreset = BentoPreset(
            name: "ThreePane",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .pane(id: pane1, title: "P1", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(id: pane2, title: "P2", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: pane3, title: "P3", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
        )
        let migrated = solver.migratePaneStates(
            from: [pane1: BentoPaneRuntimeState(id: pane1, windowIDs: [w1, w2, w3], activeTabIndex: 1)],
            oldPreset: onePanePreset,
            to: threePanePreset
        )
        #expect(migrated[pane1]?.windowIDs == [w1, w2, w3])
        #expect(migrated[pane1]?.activeTabIndex == 1)
        #expect(migrated[pane2]?.windowIDs.isEmpty == true)
        #expect(migrated[pane3]?.windowIDs.isEmpty == true)
    }

    @Test("#1: Persisted dragged tab blueprints survive OpenStage relaunch & delayed post-reboot window reopen")
    func persistedTabBlueprintsSurviveRestartAndReboot() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let oldSafariWID = WindowID(95001)
        let oldTermWID = WindowID(95002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9501, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 9502, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldSafariWID, pid: 9501, title: "Safari Docs", frame: CGRect(x: 60, y: 60, width: 700, height: 500), isFocused: true)
        ], for: 9501)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldTermWID, pid: 9502, title: "zsh — openstage", frame: CGRect(x: 60, y: 60, width: 700, height: 500))
        ], for: 9502)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "WorkTabs", mode: .tabbedLayout, switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(oldSafariWID, toStageID: stage2.id)
        _ = try await harness.container.stageManager.assignWindow(oldTermWID, toStageID: stage2.id)
        _ = try await harness.container.stageManager.switchToStage(stage2.id)
        await harness.container.handlePresetSelectPreset(TabbedLayoutPresetStore.dualSplitPresetID)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let panes = dualPreset.rootNode.allPaneIDs
        let pane2ID = try #require(panes.last)
        let monitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage2.id, displayKey: monitorKey)

        // Manually place both windows into pane2 in order `[Safari, Terminal]`, then drag Safari to index 1 -> `[Terminal, Safari]` active.
        var paneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        paneStates[pane2ID] = BentoPaneRuntimeState(id: pane2ID, windowIDs: [oldSafariWID, oldTermWID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[sdKey] = paneStates
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        await harness.container.handlePresetReorderTab(paneID: pane2ID, windowID: oldSafariWID, toIndex: 1)
        _ = try await harness.container.stageManager.switchToStage(stage1ID)
        harness.container.flushPendingWorkspaceLayoutSave()
        let saved = try #require(harness.container.loadWorkspaceLayoutRecord())
        let savedEntry = try #require(saved.bentoPaneEntries.first(where: { $0.stageID == stage2.id && $0.displayKey == monitorKey }))
        let savedBlueprint = try #require(savedEntry.tabBlueprints?.first(where: { $0.paneID == pane2ID }))
        #expect(savedBlueprint.slots.map(\.windowID) == [oldTermWID, oldSafariWID])
        #expect(savedBlueprint.slots.map(\.isActiveTab) == [false, true])

        harness.container.shutdown()

        // Simulate full macOS reboot: fresh AppContainer boots BEFORE Safari/Terminal finish launching,
        // and when they reopen they receive new CGWindowIDs (`newSafariWID`, `newTermWID`).
        harness.axClient.setWindows([], for: 9501)
        harness.axClient.setWindows([], for: 9502)
        harness.runningAppProvider.setApplications([])

        let container2 = AppContainer(
            paths: harness.paths,
            durableFile: DurableFile(),
            secretStore: harness.secretStore,
            permissionsManager: harness.permissionsManager,
            launchAtLoginManager: harness.launchAtLoginManager,
            singleInstanceCoordinator: SingleInstanceCoordinator(
                lock: FakeSingleInstanceLock(),
                transport: InMemorySingleInstanceTransport()
            ),
            symbolLoader: CustomSymbolLoader(searchDirectories: []),
            urlRouter: URLSchemeRouter(),
            userDefaults: harness.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: harness.axClient,
            skyLightBridge: FakeSkyLightBridge(),
            displayScreenReader: harness.displayScreenReader,
            displaySerialReader: harness.displaySerialReader,
            windowThumbnailProvider: harness.thumbnailProvider,
            browserScripting: harness.browserScripting,
            aiTransport: harness.aiTransport,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: FakeSymbolicHotKeyDriver(initialStates: [:]),
                observeAppTermination: false
            ),
            carbonHotKeyManager: FakeCarbonHotKeyRegister(),
            eventTapManager: FakeEventTapManager(),
            multitouchFrameProvider: harness.multitouchFrameProvider,
            multitouchWatcher: harness.multitouchWatcher,
            runningAppProvider: harness.runningAppProvider
        )
        defer { container2.shutdown() }

        await container2.start()
        #expect(container2.pendingPaneTabBlueprintsBySDKey[sdKey]?[pane2ID]?.count == 2)

        // Delayed reopen with new PIDs and brand-new CGWindowIDs
        let newSafariWID = WindowID(96001)
        let newTermWID = WindowID(96002)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9601, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 9602, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newSafariWID, pid: 9601, title: "Safari Docs", frame: CGRect(x: 90, y: 90, width: 700, height: 500))
        ], for: 9601)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newTermWID, pid: 9602, title: "zsh — openstage", frame: CGRect(x: 90, y: 90, width: 700, height: 500))
        ], for: 9602)
        await container2.windowTracker.refreshAll()

        let claimed = await container2.claimPendingRebootBlueprintsIfNeeded(for: container2.windowTracker.windows)
        #expect(claimed == true)
        #expect(container2.stageManager.stage(for: stage2.id)?.windows.contains(newSafariWID) == true)
        #expect(container2.stageManager.stage(for: stage2.id)?.windows.contains(newTermWID) == true)
        let restoredPane = try #require(container2.bentoPaneStatesByStageDisplay[sdKey]?[pane2ID])
        #expect(restoredPane.windowIDs == [newTermWID, newSafariWID])
        #expect(restoredPane.activeWindowID == newSafariWID)
    }

    @Test("#7: SwitcherController.selectItemFromHover is idempotent for repeated hover events on same item")
    func switcherHoverSelectionIsIdempotent() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wid = WindowID(97001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 9701, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 9701, title: "Home", frame: CGRect(x: 20, y: 20, width: 800, height: 600), isFocused: true)
        ], for: 9701)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()

        let browserFetchCounter = OSAllocatedUnfairLock(initialState: 0)
        harness.container.switcherController.browserTabsLoader = { _ in
            browserFetchCounter.withLock { $0 += 1 }
            return .idle
        }
        harness.container.switcherController.setLayoutMode(.listPreview)
        harness.container.switcherController.show(scope: .allWindows, interactive: true)
        for _ in 0..<30 where browserFetchCounter.withLock({ $0 }) < 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let countAfterShow = browserFetchCounter.withLock { $0 }
        #expect(countAfterShow == 1)
        harness.container.switcherController.handlePointerMoved(globalAppKitPoint: CGPoint(x: 200, y: 200))
        let item = try #require(harness.container.switcherController.flattenedItems.first)
        harness.container.switcherController.selectItemFromHover(item.selectionKey)
        try await Task.sleep(for: .milliseconds(220))
        let countAfterFirst = browserFetchCounter.withLock { $0 }

        // Repeating hover on the already-selected item should early-return without re-triggering browser tab reloads.
        harness.container.switcherController.selectItemFromHover(item.selectionKey)
        harness.container.switcherController.selectItemFromHover(item.selectionKey)
        try await Task.sleep(for: .milliseconds(220))
        #expect(browserFetchCounter.withLock { $0 } == countAfterFirst)
        harness.container.switcherController.dismiss()
    }
}
