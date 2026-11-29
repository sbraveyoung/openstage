import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Tier 1 Wave 2 Tests (F11 M2-Core & F12 M3)")
struct Tier1Wave2F11F12Tests {

    // MARK: - Local Harness Composition Helpers

    @MainActor
    private struct StageHarness {
        let workspace: E2ETempWorkspace
        let monitor: MonitorSnapshot
        let topologyProvider: E2EFakeDisplayTopologyProvider
        let fakeBridge: E2EFakeSkyLightBridge
        let spaceBridge: WindowSpaceBridge
        let stashJournal: WindowStashJournal
        let windowStash: WindowSpaceStash
        let nativeSpaceCoordinator: NativeSpaceCoordinator
        let desktopExposure: E2EFakeDesktopExposureProvider
        let stageStore: StageStore
        let windowTracker: E2EFakeWindowTracker
        let applier: E2EGatedWindowFrameApplier
        let stageManager: StageManager

        init(
            prefix: String,
            initialWindows: [TrackedWindow] = [],
            focusedWindowID: WindowID? = nil,
            managedDisplays: [ManagedDisplaySpacesSnapshot]? = nil,
            windowSpaces: [WindowID: Set<CGSSpaceID>] = [:],
            windowAccessibilityOverride: (any WindowFrameApplying)? = nil,
            transitionCooldownSeconds: TimeInterval = 0
        ) {
            let workspace = E2ETempWorkspace(prefix: prefix)
            let monitor = E2ELayoutFixtures.makeMonitor()
            let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])
            let resolvedDisplays = managedDisplays ?? E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
            let fakeBridge = E2EFakeSkyLightBridge(
                capabilities: .full,
                managedDisplays: resolvedDisplays
            )
            if !windowSpaces.isEmpty {
                fakeBridge.configure { state in
                    state.windowSpaces = windowSpaces
                }
            }

            let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
            let stashJournal = WindowStashJournal(
                paths: workspace.paths,
                durableFile: workspace.durableFile,
                fileLock: E2EInMemoryFileLock(),
                ownerPID: 9200
            )
            let windowStash = WindowSpaceStash(
                spaceBridge: spaceBridge,
                journal: stashJournal,
                now: { Date(timeIntervalSince1970: 1_700_000_000) }
            )
            let nativeSpaceCoordinator = NativeSpaceCoordinator(
                spaceBridge: spaceBridge,
                transitionCooldownSeconds: transitionCooldownSeconds
            )
            let desktopExposure = E2EFakeDesktopExposureProvider()
            let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile)
            let windowTracker = E2EFakeWindowTracker(
                windows: initialWindows,
                focusedWindowID: focusedWindowID ?? initialWindows.first?.windowID
            )
            let applier = E2EGatedWindowFrameApplier()
            let frameTarget: any WindowFrameApplying = windowAccessibilityOverride ?? applier
            let stageManager = StageManager(
                stageStore: stageStore,
                windowStash: windowStash,
                spaceBridge: spaceBridge,
                nativeSpaceCoordinator: nativeSpaceCoordinator,
                desktopExposure: desktopExposure,
                topologyProvider: topologyProvider,
                windowTracker: windowTracker,
                windowAccessibility: frameTarget,
                stashJournal: stashJournal,
                now: { Date(timeIntervalSince1970: 1_700_000_000) }
            )

            self.workspace = workspace
            self.monitor = monitor
            self.topologyProvider = topologyProvider
            self.fakeBridge = fakeBridge
            self.spaceBridge = spaceBridge
            self.stashJournal = stashJournal
            self.windowStash = windowStash
            self.nativeSpaceCoordinator = nativeSpaceCoordinator
            self.desktopExposure = desktopExposure
            self.stageStore = stageStore
            self.windowTracker = windowTracker
            self.applier = applier
            self.stageManager = stageManager
        }

        func cleanup() {
            stageManager.shutdownCleanly()
            workspace.cleanup()
        }
    }

    // MARK: - F11: Stage Engine, Switch Arbitration, MenuBar & StagesBar (6 Tests)

    @Test("T1-F11-01: Stage CRUD (create, rename, assign/move window, delete) persists via real StageManager & StageStore")
    @MainActor
    func stageCRUDAndStorePersistence() async throws {
        let harness = StageHarness(prefix: "t1f1101")
        defer { harness.cleanup() }

        try await harness.stageManager.bootstrap()
        #expect(harness.stageManager.isBootstrapped == true)
        #expect(harness.stageManager.stages.count == 1)

        let w1 = WindowID(101)
        let w2 = WindowID(102)
        let tracked1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1.rawValue,
            pid: 501,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Shell 1",
            displayStableKey: harness.monitor.stableKey
        )
        let tracked2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.rawValue,
            pid: 502,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            displayStableKey: harness.monitor.stableKey
        )
        harness.windowTracker.setWindows([tracked1, tracked2], focusedWindowID: w1, emitSnapshot: false)

        let workStage = try await harness.stageManager.createStage(
            name: "Work",
            mode: .bentoBox,
            primaryDisplayKey: harness.monitor.stableKey,
            switchToNewStage: true
        )
        #expect(workStage.name == "Work")
        #expect(workStage.mode == .bentoBox)
        #expect(harness.stageManager.activeStageID == workStage.id)

        try harness.stageManager.renameStage(id: workStage.id, name: "Code")
        #expect(harness.stageManager.stage(for: workStage.id)?.name == "Code")

        try await harness.stageManager.assignWindow(w1, toStageID: workStage.id)
        try await harness.stageManager.assignWindow(w2, toStageID: workStage.id)
        let afterAssign = try #require(harness.stageManager.stage(for: workStage.id))
        #expect(afterAssign.windows == [w1, w2])

        let scratchStage = try await harness.stageManager.createStage(
            name: "Scratch",
            mode: .native,
            primaryDisplayKey: harness.monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.moveWindow(w2, toStageID: scratchStage.id)
        #expect(harness.stageManager.stage(for: workStage.id)?.windows == [w1])
        #expect(harness.stageManager.stage(for: scratchStage.id)?.windows == [w2])
        #expect(harness.stageManager.stageContaining(windowID: w1)?.id == workStage.id)
        #expect(harness.stageManager.stageContaining(windowID: w2)?.id == scratchStage.id)

        let tempEmpty = try await harness.stageManager.createStage(name: "TempEmpty", switchToNewStage: false)
        #expect(harness.stageManager.stages.count == 4)
        try await harness.stageManager.deleteStage(id: tempEmpty.id)
        #expect(harness.stageManager.stage(for: tempEmpty.id) == nil)
        #expect(harness.stageManager.stages.count == 3)

        // Verify durable StageStore reload matches all Stage mutations on disk.
        let reloadedStore = StageStore(paths: harness.workspace.paths, durableFile: harness.workspace.durableFile)
        let loadResult = try reloadedStore.load()
        let snapshot = loadResult.materializedSnapshot
        #expect(snapshot.activeStageID == workStage.id)
        #expect(snapshot.stages.count == 3)
        let persistedCode = try #require(snapshot.stages.first(where: { $0.id == workStage.id }))
        #expect(persistedCode.name == "Code")
        #expect(persistedCode.mode == .bentoBox)
        #expect(persistedCode.windowIDs == [w1])
        let persistedScratch = try #require(snapshot.stages.first(where: { $0.id == scratchStage.id }))
        #expect(persistedScratch.windowIDs == [w2])
    }

    @Test("T1-F11-02: StageManager switch stashes/restores via SkyLight and restores focus & back-to-front Z-Order via WindowAccessibility (RL3)")
    @MainActor
    func stageSwitchRestoresFocusAndZOrderRL3() async throws {
        let w1 = WindowID(201)
        let w2 = WindowID(202)
        let w3 = WindowID(203)
        let pidA: pid_t = 601
        let pidB: pid_t = 602

        let fakeAX = E2EFakeAXClient(trusted: true)
        let snap1 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w1.rawValue, pid: pidA, title: "Back Window", isFocused: false)
        let snap2 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w2.rawValue, pid: pidA, title: "Front Focused", isFocused: true)
        let snap3 = E2ELayoutFixtures.makeAXWindowSnapshot(id: w3.rawValue, pid: pidB, title: "Stage B Window", isFocused: false)
        fakeAX.setWindows([snap1, snap2], for: pidA)
        fakeAX.setWindows([snap3], for: pidB)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let enhancedUI = EnhancedUITransactionCoordinator(axClient: fakeAX, scheduler: registry)
        let windowAccessibility = WindowAccessibility(
            axClient: fakeAX,
            scheduler: registry,
            enhancedUICoordinator: enhancedUI
        )
        windowAccessibility.registerWindows([snap1, snap2, snap3])

        let monitor = E2ELayoutFixtures.makeMonitor()
        let tracked1 = E2ELayoutFixtures.makeTrackedWindow(
            id: w1.rawValue,
            pid: pidA,
            title: "Back Window",
            displayStableKey: monitor.stableKey,
            isFocused: false
        )
        let tracked2 = E2ELayoutFixtures.makeTrackedWindow(
            id: w2.rawValue,
            pid: pidA,
            title: "Front Focused",
            displayStableKey: monitor.stableKey,
            isFocused: true
        )
        let tracked3 = E2ELayoutFixtures.makeTrackedWindow(
            id: w3.rawValue,
            pid: pidB,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Stage B Window",
            displayStableKey: monitor.stableKey,
            isFocused: false
        )

        let harness = StageHarness(
            prefix: "t1f1102",
            initialWindows: [tracked1, tracked2, tracked3],
            focusedWindowID: w2,
            windowSpaces: [w1: [1], w2: [1], w3: [1]],
            windowAccessibilityOverride: windowAccessibility
        )
        defer { harness.cleanup() }

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(w1, toStageID: stageA.id)
        try await harness.stageManager.assignWindow(w2, toStageID: stageA.id)

        let stageB = try await harness.stageManager.createStage(
            name: "Stage B",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(w3, toStageID: stageB.id)
        // Ensure Stage A explicitly records w1 (back) -> w2 (front) and focused = w2.
        #expect(harness.stageManager.stage(for: stageA.id)?.zOrderWindowIDs == [w1, w2])
        #expect(harness.stageManager.stage(for: stageA.id)?.focusedWindowID == w2)

        // Switch Stage A -> Stage B: [w1, w2] stashed into private space, w3 raised & focused.
        let toB = try await harness.stageManager.switchToStage(stageB.id, reason: .userAction)
        guard case let .switched(summaryB) = toB else {
            Issue.record("Expected .switched for Stage B, got \(toB)")
            return
        }
        #expect(summaryB.stashedWindowCount == 2)
        #expect(summaryB.focusedWindowID == w3)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w1]?.first ?? 0 >= 9000)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w2]?.first ?? 0 >= 9000)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w3] == [1])
        #expect(harness.spaceBridge.currentFreezeDepth == 0)

        let raisedCountBeforeReturn = fakeAX.raisedWindows.count
        let focusedCountBeforeReturn = fakeAX.focusedWindows.count

        // Switch Stage B -> Stage A: w3 stashed, [w1, w2] restored back-to-front with w2 focused on top.
        let toA = try await harness.stageManager.switchToStage(stageA.id, reason: .userAction)
        guard case let .switched(summaryA) = toA else {
            Issue.record("Expected .switched for Stage A, got \(toA)")
            return
        }
        #expect(summaryA.stashedWindowCount == 1)
        #expect(summaryA.restoredWindowCount == 2)
        #expect(summaryA.focusedWindowID == w2)
        #expect(harness.fakeBridge.snapshot().windowSpaces[w1] == [1])
        #expect(harness.fakeBridge.snapshot().windowSpaces[w2] == [1])
        #expect(harness.fakeBridge.snapshot().windowSpaces[w3]?.first ?? 0 >= 9000)

        let raisedOnReturn = Array(fakeAX.raisedWindows.dropFirst(raisedCountBeforeReturn))
        let focusedOnReturn = Array(fakeAX.focusedWindows.dropFirst(focusedCountBeforeReturn))
        #expect(raisedOnReturn == [w1, w2])
        #expect(focusedOnReturn == [w2])
        #expect(fakeAX.mainThreadCallCount == 0)
        #expect(harness.fakeBridge.snapshot().disableUpdateCount == harness.fakeBridge.snapshot().reenableUpdateCount)
        #expect(harness.fakeBridge.snapshot().disableUpdateCount >= 2)
    }

    @Test("T1-F11-03: StageSwitchRequestArbiter executes sequential A -> B -> C switches cleanly in order")
    @MainActor
    func stageSwitchRequestArbiterSequentialSwitches() async throws {
        // 1. Direct StageSwitchRequestArbiter sequential execution contract.
        let arbiter = StageSwitchRequestArbiter()
        let stageAID = StageID()
        let stageBID = StageID()
        let stageCID = StageID()

        let reqAB = StageSwitchRequest(targetStageID: stageBID, scope: .global, reason: .shortcut)
        let resultAB = try await arbiter.submit(reqAB) { req in
            #expect(req.targetStageID == stageBID)
            return .switched(
                StageSwitchSummary(
                    fromStageID: stageAID,
                    toStageID: req.targetStageID,
                    reason: req.reason,
                    stashedWindowCount: 1,
                    restoredWindowCount: 1,
                    focusedWindowID: nil,
                    stashMethodUsed: .privateSpace,
                    degradationReason: nil,
                    isLayoutPaused: false
                )
            )
        }
        guard case let .switched(arbSummaryB) = resultAB else {
            Issue.record("Expected .switched for A -> B, got \(resultAB)")
            return
        }
        #expect(arbSummaryB.fromStageID == stageAID)
        #expect(arbSummaryB.toStageID == stageBID)
        #expect(await arbiter.isSwitching == false)

        let reqBC = StageSwitchRequest(targetStageID: stageCID, scope: .global, reason: .shortcut)
        let resultBC = try await arbiter.submit(reqBC) { req in
            #expect(req.targetStageID == stageCID)
            return .switched(
                StageSwitchSummary(
                    fromStageID: stageBID,
                    toStageID: req.targetStageID,
                    reason: req.reason,
                    stashedWindowCount: 1,
                    restoredWindowCount: 1,
                    focusedWindowID: nil,
                    stashMethodUsed: .privateSpace,
                    degradationReason: nil,
                    isLayoutPaused: false
                )
            )
        }
        guard case let .switched(arbSummaryC) = resultBC else {
            Issue.record("Expected .switched for B -> C, got \(resultBC)")
            return
        }
        #expect(arbSummaryC.fromStageID == stageBID)
        #expect(arbSummaryC.toStageID == stageCID)
        #expect(await arbiter.isSwitching == false)

        // 2. End-to-end sequential A -> B -> C through StageManager's internal arbiter.
        let wA = WindowID(301)
        let wB = WindowID(302)
        let wC = WindowID(303)
        let tA = E2ELayoutFixtures.makeTrackedWindow(id: wA.rawValue, title: "Win A")
        let tB = E2ELayoutFixtures.makeTrackedWindow(id: wB.rawValue, title: "Win B")
        let tC = E2ELayoutFixtures.makeTrackedWindow(id: wC.rawValue, title: "Win C")

        let harness = StageHarness(
            prefix: "t1f1103",
            initialWindows: [tA, tB, tC],
            focusedWindowID: wA,
            windowSpaces: [wA: [1], wB: [1], wC: [1]]
        )
        defer { harness.cleanup() }

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        let stageB = try await harness.stageManager.createStage(name: "B", switchToNewStage: false)
        let stageC = try await harness.stageManager.createStage(name: "C", switchToNewStage: false)
        try await harness.stageManager.assignWindow(wA, toStageID: stageA.id)
        try await harness.stageManager.assignWindow(wB, toStageID: stageB.id)
        try await harness.stageManager.assignWindow(wC, toStageID: stageC.id)

        let r1 = try await harness.stageManager.switchToStage(stageB.id, reason: .shortcut)
        guard case let .switched(s1) = r1 else {
            Issue.record("Expected .switched to Stage B")
            return
        }
        #expect(s1.fromStageID == stageA.id)
        #expect(s1.toStageID == stageB.id)
        #expect(harness.stageManager.activeStageID == stageB.id)

        let r2 = try await harness.stageManager.switchToStage(stageC.id, reason: .shortcut)
        guard case let .switched(s2) = r2 else {
            Issue.record("Expected .switched to Stage C")
            return
        }
        #expect(s2.fromStageID == stageB.id)
        #expect(s2.toStageID == stageC.id)
        #expect(harness.stageManager.activeStageID == stageC.id)
        #expect(harness.stageManager.previousStageID == stageB.id)
        #expect(harness.stageManager.isSwitching == false)
    }

    @Test("T1-F11-04: Native fullscreen window is isolated and NOT stashed on stage switch (RL4)")
    @MainActor
    func nativeFullscreenIsolationRL4() async throws {
        let monitor = E2ELayoutFixtures.makeMonitor()
        let managedDisplays = [
            ManagedDisplaySpacesSnapshot(
                displayIdentifier: monitor.fingerprint.displayUUID,
                currentSpaceID: 1,
                spaces: [
                    SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-USER-1"),
                    SkyLightSpaceDescriptor(spaceID: 2, type: .fullscreen, uuid: "SPACE-FS-2")
                ]
            )
        ]

        let wRegular = WindowID(401)
        let wFS = WindowID(402)
        let wStageB = WindowID(403)

        let trackedRegular = E2ELayoutFixtures.makeTrackedWindow(
            id: wRegular.rawValue,
            pid: 701,
            title: "Regular Editor",
            displayStableKey: monitor.stableKey,
            isFullscreen: false
        )
        let trackedFS = E2ELayoutFixtures.makeTrackedWindow(
            id: wFS.rawValue,
            pid: 702,
            bundleIdentifier: "com.apple.Preview",
            appName: "Preview",
            title: "Fullscreen PDF",
            displayStableKey: monitor.stableKey,
            isFullscreen: true
        )
        let trackedB = E2ELayoutFixtures.makeTrackedWindow(
            id: wStageB.rawValue,
            pid: 703,
            title: "Stage B Notes",
            displayStableKey: monitor.stableKey,
            isFullscreen: false
        )

        let harness = StageHarness(
            prefix: "t1f1104",
            initialWindows: [trackedRegular, trackedFS, trackedB],
            focusedWindowID: wRegular,
            managedDisplays: managedDisplays,
            windowSpaces: [wRegular: [1], wFS: [2], wStageB: [1]]
        )
        defer { harness.cleanup() }

        #expect(harness.nativeSpaceCoordinator.isNativeFullScreenSpace(2) == true)
        #expect(harness.nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wFS) == true)
        #expect(harness.nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wRegular) == false)

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(wRegular, toStageID: stageA.id)
        try await harness.stageManager.assignWindow(wFS, toStageID: stageA.id)

        let stageB = try await harness.stageManager.createStage(
            name: "Stage B",
            mode: .native,
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await harness.stageManager.assignWindow(wStageB, toStageID: stageB.id)

        let result = try await harness.stageManager.switchToStage(stageB.id, reason: .userAction)
        guard case let .switched(summary) = result else {
            Issue.record("Expected .switched to Stage B, got \(result)")
            return
        }

        // Only wRegular is stashed; wFS remains untouched in its native fullscreen Space 2.
        #expect(summary.stashedWindowCount == 1)
        let bridgeState = harness.fakeBridge.snapshot()
        #expect(bridgeState.windowSpaces[wRegular]?.first ?? 0 >= 9000)
        #expect(bridgeState.windowSpaces[wFS] == [2])

        let journalRecord = try #require(try harness.stashJournal.readJournal())
        #expect(journalRecord.entries.map(\.windowID) == [wRegular])
    }

    @Test("T1-F11-05: MenuBarManager renders active stage indicator, all stage switch entries, and quick actions")
    @MainActor
    func menuBarManagerStageIndicatorAndSwitchEntries() async throws {
        let w1 = WindowID(501)
        let w2 = WindowID(502)
        let t1 = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: 801, title: "Editor", isFocused: true)
        let t2 = E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: 802, title: "Browser")

        let harness = StageHarness(
            prefix: "t1f1105",
            initialWindows: [t1, t2],
            focusedWindowID: w1,
            windowSpaces: [w1: [1], w2: [1]]
        )
        defer { harness.cleanup() }

        try await harness.stageManager.bootstrap()
        let stage1 = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(w1, toStageID: stage1.id)

        let stage2 = try await harness.stageManager.createStage(name: "Research", mode: .bentoBox, switchToNewStage: false)
        try await harness.stageManager.assignWindow(w2, toStageID: stage2.id)
        let stage3 = try await harness.stageManager.createStage(name: "Comms", mode: .tabbedLayout, switchToNewStage: false)

        let fakeStatusItem = E2EFakeStatusItem()
        var settingsOpened = 0
        var quitTriggered = 0

        let menuBar = MenuBarManager(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.applier,
            desktopExposure: harness.desktopExposure,
            statusItem: fakeStatusItem,
            onOpenSettings: { settingsOpened += 1 },
            onQuit: { quitTriggered += 1 }
        )
        defer { menuBar.teardown() }

        fakeStatusItem.simulateMenuOpen()

        #expect(fakeStatusItem.buttonTitle.contains("Stage 1"))
        #expect(menuBar.snapshot.activeStageID == stage1.id)
        #expect(menuBar.snapshot.stages.count == 3)
        #expect(menuBar.snapshot.stages.first(where: { $0.id == stage1.id })?.isActive == true)

        let stageMenuItems = fakeStatusItem.menuItems(withTag: MenuBarManager.MenuItemTag.stage.rawValue)
        #expect(stageMenuItems.count == 3)
        let stageIDsInMenu = stageMenuItems.compactMap { $0.representedObject as? StageID }
        #expect(stageIDsInMenu == [stage1.id, stage2.id, stage3.id])
        #expect(stageMenuItems[0].state == .on)
        #expect(stageMenuItems[1].state == .off)
        #expect(stageMenuItems[2].state == .off)

        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.newStage.rawValue) != nil)
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.toggleStagesBar.rawValue) != nil)
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.settings.rawValue) != nil)
        #expect(fakeStatusItem.menuItem(withTag: MenuBarManager.MenuItemTag.quit.rawValue) != nil)

        #expect(fakeStatusItem.clickMenuItem(withTag: MenuBarManager.MenuItemTag.settings.rawValue) == true)
        #expect(fakeStatusItem.clickMenuItem(withTag: MenuBarManager.MenuItemTag.quit.rawValue) == true)
        #expect(settingsOpened == 1)
        #expect(quitTriggered == 1)

        let switchResult = await menuBar.triggerSwitchStage(stage2.id)
        guard case .switched = switchResult else {
            Issue.record("Expected .switched from MenuBarManager.triggerSwitchStage")
            return
        }
        #expect(harness.stageManager.activeStageID == stage2.id)
        #expect(menuBar.snapshot.activeStageID == stage2.id)
        #expect(menuBar.snapshot.activeStageName == "Research")
        #expect(fakeStatusItem.buttonTitle.contains("Research"))
        let updatedStageItems = fakeStatusItem.menuItems(withTag: MenuBarManager.MenuItemTag.stage.rawValue)
        #expect(updatedStageItems[0].state == .off)
        #expect(updatedStageItems[1].state == .on)
    }

    @Test("T1-F11-06: StagesBarController shows on hot-edge dwell and moves window between stages on card drag-drop")
    @MainActor
    func stagesBarHotEdgeShowAndCardDragDrop() async throws {
        let w1 = WindowID(601)
        let w2 = WindowID(602)
        let t1 = E2ELayoutFixtures.makeTrackedWindow(id: w1.rawValue, pid: 901, title: "Xcode")
        let t2 = E2ELayoutFixtures.makeTrackedWindow(id: w2.rawValue, pid: 902, title: "Notes")

        let harness = StageHarness(
            prefix: "t1f1106",
            initialWindows: [t1, t2],
            focusedWindowID: w1,
            windowSpaces: [w1: [1], w2: [1]]
        )
        defer { harness.cleanup() }

        try await harness.stageManager.bootstrap()
        let stageA = try #require(harness.stageManager.stages.first)
        try await harness.stageManager.assignWindow(w1, toStageID: stageA.id)

        let stageB = try await harness.stageManager.createStage(name: "Stage B", switchToNewStage: false)
        try await harness.stageManager.assignWindow(w2, toStageID: stageB.id)

        let thumbnailProvider = E2EFakeStagesBarThumbnailProvider()
        let sleepController = E2EDeterministicSleepController()
        let config = StagesBarConfiguration(
            edge: .left,
            hotEdgeThickness: 6,
            autoShowDwellDuration: .milliseconds(180),
            autoHideDelay: .milliseconds(450),
            isAutoHideEnabled: true
        )

        let controller = StagesBarController(
            stageManager: harness.stageManager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            thumbnailProvider: thumbnailProvider,
            configuration: config,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { controller.teardown() }

        #expect(controller.isVisible == false)

        // Move cursor into left hot-edge of primary monitor (0..<6 in X).
        controller.handleCursorMoved(toCGPoint: CGPoint(x: 2, y: 400))
        #expect(controller.visibilityState == .hoverDwelling(displayID: harness.monitor.displayID))

        await sleepController.waitUntilSleepCount(1)
        #expect(sleepController.recordedDurations.first == .milliseconds(180))
        #expect(sleepController.resumeNext() == true)
        await controller.waitForPendingTransition()

        #expect(controller.isVisible == true)
        #expect(controller.visibilityState == .visible(displayID: harness.monitor.displayID, pinned: false))
        #expect(controller.cards.count == 2)
        #expect(controller.cards.first(where: { $0.id == stageA.id })?.windows.map(\.windowID) == [w1])

        await controller.refreshThumbnails()
        #expect(thumbnailProvider.requestCount(for: w1) >= 1)
        #expect(thumbnailProvider.requestCount(for: w2) >= 1)

        // Drag card window w1 from Stage A and drop onto Stage B.
        let payload = StagesBarDragPayload(windowID: w1, sourceStageID: stageA.id)
        let dragToken = controller.beginWindowDrag(payload)
        #expect(controller.isDraggingWindow == true)
        #expect(controller.activeDragID == dragToken)

        let dropped = await controller.handleDrop(payload, ontoStage: stageB.id)
        #expect(dropped == true)
        #expect(controller.isDraggingWindow == false)
        #expect(harness.stageManager.stageContaining(windowID: w1)?.id == stageB.id)
        #expect(harness.stageManager.stage(for: stageA.id)?.windows.isEmpty == true)
        #expect(harness.stageManager.stage(for: stageB.id)?.windows == [w2, w1])

        let cardA = try #require(controller.cards.first(where: { $0.id == stageA.id }))
        let cardB = try #require(controller.cards.first(where: { $0.id == stageB.id }))
        #expect(cardA.windows.isEmpty)
        #expect(cardB.windows.map(\.windowID) == [w2, w1])
    }

    // MARK: - F12: DefaultWindowMode, 16-Zone Snap Engine, SnapOverlay & NativeTabGroups (5 Tests)

    @Test("T1-F12-01: SnapEngine computes exact targetFrame geometries for all 16 SnapZone cases on 1000x1000 safeArea")
    func snapEngineAll16ZonesOn1000x1000() {
        #expect(SnapZone.allCases.count == 17)

        let engine = SnapEngine() // default almostMaximizeScale = 0.90, center = 0.65 x 0.75
        let safeArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)

        let expectedByZone: [SnapZone: CGRect] = [
            .leftHalf: CGRect(x: 0, y: 0, width: 500, height: 1000),
            .rightHalf: CGRect(x: 500, y: 0, width: 500, height: 1000),
            .topHalf: CGRect(x: 0, y: 0, width: 1000, height: 500),
            .bottomHalf: CGRect(x: 0, y: 500, width: 1000, height: 500),
            .topLeftQuarter: CGRect(x: 0, y: 0, width: 500, height: 500),
            .topRightQuarter: CGRect(x: 500, y: 0, width: 500, height: 500),
            .bottomLeftQuarter: CGRect(x: 0, y: 500, width: 500, height: 500),
            .bottomRightQuarter: CGRect(x: 500, y: 500, width: 500, height: 500),
            .leftThird: CGRect(x: 0, y: 0, width: 333, height: 1000),
            .centerThird: CGRect(x: 333, y: 0, width: 333, height: 1000),
            .rightThird: CGRect(x: 667, y: 0, width: 333, height: 1000),
            .leftTwoThirds: CGRect(x: 0, y: 0, width: 667, height: 1000),
            .centerTwoThirds: CGRect(x: 167, y: 0, width: 667, height: 1000),
            .rightTwoThirds: CGRect(x: 333, y: 0, width: 667, height: 1000),
            .maximize: CGRect(x: 0, y: 0, width: 1000, height: 1000),
            .center: CGRect(x: 175, y: 125, width: 650, height: 750),
            .almostMaximize: CGRect(x: 50, y: 50, width: 900, height: 900)
        ]

        #expect(expectedByZone.count == SnapZone.allCases.count)
        for zone in SnapZone.allCases {
            let computed = engine.targetFrame(for: zone, inSafeArea: safeArea, innerGap: 0, backingScaleFactor: 1.0)
            let expected = expectedByZone[zone]
            #expect(computed == expected, "Mismatch for zone \(zone.rawValue): got \(computed), expected \(String(describing: expected))")
            #expect(SnapZone(shortcutAction: zone.shortcutAction) == zone)
        }
    }

    @Test("T1-F12-02: SnapEngine applies DisplaySpacingConfiguration outerGap=10 and innerGap=8 accurately")
    func snapEngineWithDisplaySpacingConfiguration() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f1202")
        defer { workspace.cleanup() }

        let spacingConfig = DisplaySpacingConfiguration(
            paths: workspace.paths,
            durableFile: workspace.durableFile
        )
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-SNAP-SPACING",
            appKitFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            primaryDisplayHeight: 800,
            spacingRule: .zero,
            backingScaleFactor: 1.0
        )

        let rule = DisplaySpacingRule(outerInsets: .uniform(10), innerGap: 8)
        try spacingConfig.setRule(rule, for: monitor.fingerprint)

        // Verify persisted DisplaySpacingConfiguration round-trip.
        let reloadedConfig = DisplaySpacingConfiguration(
            paths: workspace.paths,
            durableFile: workspace.durableFile
        )
        try reloadedConfig.load()
        let effectiveRule = reloadedConfig.effectiveRule(for: monitor.fingerprint)
        #expect(effectiveRule == rule)

        let engine = SnapEngine()
        let leftHalf = engine.targetFrame(for: .leftHalf, in: monitor, spacingOverride: effectiveRule)
        let rightHalf = engine.targetFrame(for: .rightHalf, in: monitor, spacingOverride: effectiveRule)

        #expect(leftHalf == CGRect(x: 10, y: 10, width: 486, height: 780))
        #expect(rightHalf == CGRect(x: 504, y: 10, width: 486, height: 780))
        #expect(rightHalf.minX - leftHalf.maxX == 8)
        #expect(leftHalf.minX - monitor.visibleFrame.minX == 10)
        #expect(monitor.visibleFrame.maxX - rightHalf.maxX == 10)
        #expect(monitor.visibleFrame.contains(leftHalf))
        #expect(monitor.visibleFrame.contains(rightHalf))
    }

    @Test("T1-F12-03: DefaultWindowMode transitions cleanly and SnapOverlayController previews SnapZone frames")
    @MainActor
    func defaultWindowModeTransitionsAndSnapOverlay() async throws {
        #expect(DefaultWindowMode.native.nextMode == .bentoBox)
        #expect(DefaultWindowMode.bentoBox.nextMode == .tabbedLayout)
        #expect(DefaultWindowMode.tabbedLayout.nextMode == .native)

        let policy = LayoutModePolicy(defaultMode: .native)
        let m1 = policy.cycleMode(from: .native)
        let m2 = policy.cycleMode(from: m1)
        let m3 = policy.cycleMode(from: m2)
        #expect(m1 == .bentoBox)
        #expect(m2 == .tabbedLayout)
        #expect(m3 == .native)

        let harness = StageHarness(prefix: "t1f1203")
        defer { harness.cleanup() }
        try await harness.stageManager.bootstrap()
        let activeStage = try #require(harness.stageManager.activeStage)

        try harness.stageManager.setStageMode(id: activeStage.id, mode: .bentoBox)
        #expect(harness.stageManager.activeStage?.mode == .bentoBox)
        try harness.stageManager.setStageMode(id: activeStage.id, mode: .tabbedLayout)
        #expect(harness.stageManager.activeStage?.mode == .tabbedLayout)
        try harness.stageManager.setStageMode(id: activeStage.id, mode: .native)
        #expect(harness.stageManager.activeStage?.mode == .native)

        let snapEngine = SnapEngine()
        let overlay = SnapOverlayController(
            snapEngine: snapEngine,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { overlay.dismiss() }

        let monitor = E2ELayoutFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000),
            primaryDisplayHeight: 1000,
            backingScaleFactor: 1.0
        )
        overlay.showPreview(zone: .topRightQuarter, on: monitor, primaryDisplayHeight: monitor.frame.height)

        let expectedCGFrame = snapEngine.targetFrame(for: .topRightQuarter, in: monitor)
        let expectedAppKitFrame = SafeAreaCalculator.toAppKitCoordinates(
            expectedCGFrame,
            primaryDisplayHeight: monitor.frame.height
        )

        #expect(overlay.isShowing == true)
        #expect(overlay.activeModel?.zone == .topRightQuarter)
        #expect(overlay.activeModel?.cgFrame == expectedCGFrame)
        #expect(overlay.activeModel?.appKitFrame == expectedAppKitFrame)
        #expect(overlay.activePanel != nil)

        overlay.dismiss()
        #expect(overlay.isShowing == false)
        #expect(overlay.activeModel == nil)
        #expect(overlay.activePanel == nil)
    }

    @Test("T1-F12-04: NativeTabGroupController groups 3 windows, cycles next/previous, and detaches w2 cleanly")
    func nativeTabGroupLifecycle() async throws {
        let controller = NativeTabGroupController()
        let applier = E2EGatedWindowFrameApplier()
        let groupFrame = CGRect(x: 80, y: 60, width: 900, height: 640)
        let displayKey = "DISPLAY-PRIMARY-UUID"

        let w1 = WindowID(701)
        let w2 = WindowID(702)
        let w3 = WindowID(703)

        let created = try controller.createGroup(
            windowIDs: [w1, w2, w3],
            frame: groupFrame,
            displayStableKey: displayKey,
            activeWindowID: w1
        )
        #expect(created.windowIDs == [w1, w2, w3])
        #expect(created.activeWindowID == w1)
        #expect(controller.isWindowGrouped(w1))
        #expect(controller.isWindowGrouped(w2))
        #expect(controller.isWindowGrouped(w3))

        let sync = try await controller.applyGroupFrame(created.id, to: groupFrame, using: applier)
        #expect(sync.activeWindowID == w1)
        #expect(sync.inactiveWindowIDs == [w2, w3])
        #expect(applier.appliedBatches.count == 1)
        #expect(applier.latestFramesByWindow[w1] == groupFrame)
        #expect(applier.latestFramesByWindow[w2] == groupFrame)
        #expect(applier.latestFramesByWindow[w3] == groupFrame)
        #expect(applier.raisedWindows.last == w1)
        #expect(applier.focusedWindows.last == w1)

        let next1 = try controller.cycleTab(next: true, inGroup: created.id)
        #expect(next1.activeWindowID == w2)
        let next2 = try controller.cycleTab(next: true, inGroup: created.id)
        #expect(next2.activeWindowID == w3)
        let nextWrap = try controller.cycleTab(next: true, inGroup: created.id)
        #expect(nextWrap.activeWindowID == w1)

        let prevWrap = try controller.cycleTab(next: false, inGroup: created.id)
        #expect(prevWrap.activeWindowID == w3)
        let prevBack = try controller.cycleTab(next: false, inGroup: created.id)
        #expect(prevBack.activeWindowID == w2)

        let activated = try await controller.activateTab(w2, inGroup: created.id, using: applier)
        #expect(activated.activeWindowID == w2)
        #expect(applier.focusedWindows.last == w2)

        let detachedFrame = CGRect(x: 1020, y: 120, width: 600, height: 500)
        let detachResult = try await controller.detachWindow(w2, newFrame: detachedFrame, using: applier)
        #expect(detachResult.detachedWindowID == w2)
        #expect(detachResult.newFrame == detachedFrame)
        #expect(controller.isWindowGrouped(w2) == false)
        #expect(applier.latestFramesByWindow[w2] == detachedFrame)
        #expect(applier.focusedWindows.last == w2)

        guard case let .updatedGroup(remainingGroup) = detachResult.removalOutcome else {
            Issue.record("Expected .updatedGroup after detaching w2 from 3-window group")
            return
        }
        #expect(remainingGroup.windowIDs == [w1, w3])
        #expect(remainingGroup.activeWindowID == w3)
    }

    @Test("T1-F12-05: Standalone window w4 merges into active tab group via addWindow(_:toGroup:atIndex:activate:) and adopts group frame")
    func mergeStandaloneWindowIntoTabGroup() async throws {
        let controller = NativeTabGroupController()
        let applier = E2EGatedWindowFrameApplier()
        let groupFrame = CGRect(x: 120, y: 80, width: 960, height: 700)
        let displayKey = "DISPLAY-PRIMARY-UUID"

        let w1 = WindowID(801)
        let w2 = WindowID(802)
        let w4 = WindowID(804)

        let group = try controller.createGroup(
            windowIDs: [w1, w2],
            frame: groupFrame,
            displayStableKey: displayKey,
            activeWindowID: w1
        )
        #expect(controller.isWindowGrouped(w4) == false)

        let merged = try controller.addWindow(w4, toGroup: group.id, atIndex: nil, activate: true)
        #expect(merged.windowIDs == [w1, w2, w4])
        #expect(merged.activeWindowID == w4)
        #expect(controller.isWindowGrouped(w4) == true)
        #expect(controller.group(containing: w4)?.id == group.id)

        let sync = try await controller.applyGroupFrame(group.id, to: groupFrame, using: applier)
        #expect(sync.activeWindowID == w4)
        #expect(sync.inactiveWindowIDs == [w1, w2])
        #expect(applier.latestFramesByWindow[w4] == groupFrame)
        #expect(applier.raisedWindows.last == w4)
        #expect(applier.focusedWindows.last == w4)
    }
}
