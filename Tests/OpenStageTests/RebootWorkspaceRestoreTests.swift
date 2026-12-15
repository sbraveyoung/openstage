import AppKit
import Carbon
import CoreGraphics
import Foundation
import Testing
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI

@Suite("Reboot Workspace & App Snap Restore Tests", .serialized)
@MainActor
struct RebootWorkspaceRestoreTests {

    private func makeSingleDisplay() -> [RawDisplayInfo] {
        [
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
    }

    private func makeRestartedContainer(
        from harness: M8AppTestHarness,
        bootSessionUUID: String?
    ) -> AppContainer {
        let container = AppContainer(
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
        container.bootSessionUUIDProvider = { bootSessionUUID }
        return container
    }

    @Test("Cross-reboot CGWindowID collision must not steal another app's stage or pane")
    func crossRebootWindowIDCollisionRemapsByAppIdentityAndSnapsFrames() async throws {
        let harness = M8AppTestHarness(displays: makeSingleDisplay())
        defer { harness.cleanup() }
        harness.container.bootSessionUUIDProvider = { "BOOT-UUID-1" }
        harness.container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        harness.container.preferencesStore.springAnimationEnabled = false

        let oldPreviewWID = WindowID(92)   // Low CGWindowID typical right after macOS boot
        let oldSafariWID = WindowID(110)
        let oldTermWID = WindowID(111)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 1392, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 1401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 1402, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldPreviewWID, pid: 1392, title: "Report.pdf", frame: CGRect(x: 40, y: 60, width: 800, height: 600))
        ], for: 1392)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldSafariWID, pid: 1401, title: "Docs", frame: CGRect(x: 40, y: 60, width: 800, height: 600), isFocused: true)
        ], for: 1401)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldTermWID, pid: 1402, title: "zsh", frame: CGRect(x: 40, y: 60, width: 800, height: 600))
        ], for: 1402)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let workStage = try await harness.container.stageManager.createStage(name: "Work", mode: .tabbedLayout, switchToNewStage: true)
        let investStage = try await harness.container.stageManager.createStage(name: "Invest", mode: .tabbedLayout, switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(oldSafariWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldTermWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldPreviewWID, toStageID: investStage.id)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: workStage.id, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: investStage.id, persist: true)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let panes = dualPreset.rootNode.allPaneIDs
        let leftPaneID = try #require(panes.first)
        let rightPaneID = try #require(panes.last)
        let monitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let workSDKey = AppContainer.StageDisplayKey(stageID: workStage.id, displayKey: monitorKey)
        let investSDKey = AppContainer.StageDisplayKey(stageID: investStage.id, displayKey: monitorKey)

        var workPaneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        workPaneStates[leftPaneID] = BentoPaneRuntimeState(id: leftPaneID, windowIDs: [oldSafariWID], activeTabIndex: 0)
        workPaneStates[rightPaneID] = BentoPaneRuntimeState(id: rightPaneID, windowIDs: [oldTermWID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[workSDKey] = workPaneStates

        var investPaneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        investPaneStates[leftPaneID] = BentoPaneRuntimeState(id: leftPaneID, windowIDs: [oldPreviewWID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[investSDKey] = investPaneStates

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        harness.container.flushPendingWorkspaceLayoutSave()
        harness.container.shutdown()

        // Reboot: Terminal gets wid=92 (COLLIDING with old Preview wid=92!),
        // Safari gets wid=120, Preview gets wid=130. All start at arbitrary floating frames.
        let collidingNewTermWID = WindowID(92)
        let newSafariWID = WindowID(120)
        let newPreviewWID = WindowID(130)

        harness.axClient.setWindows([], for: 1392)
        harness.axClient.setWindows([], for: 1401)
        harness.axClient.setWindows([], for: 1402)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 2401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 2402, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 2392, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newSafariWID, pid: 2401, title: "Docs", frame: CGRect(x: 100, y: 120, width: 640, height: 480), isFocused: true)
        ], for: 2401)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: collidingNewTermWID, pid: 2402, title: "zsh", frame: CGRect(x: 140, y: 160, width: 640, height: 480))
        ], for: 2402)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newPreviewWID, pid: 2392, title: "Report.pdf", frame: CGRect(x: 180, y: 200, width: 640, height: 480))
        ], for: 2392)

        let container2 = makeRestartedContainer(from: harness, bootSessionUUID: "BOOT-UUID-2")
        defer { container2.shutdown() }
        await container2.start()

        // Terminal (wid=92) MUST belong to Work rightPaneID, NOT Invest leftPaneID!
        #expect(container2.stageManager.stage(for: workStage.id)?.windows.contains(collidingNewTermWID) == true)
        #expect(container2.stageManager.stage(for: investStage.id)?.windows.contains(collidingNewTermWID) == false)
        #expect(container2.stageManager.stage(for: investStage.id)?.windows.contains(newPreviewWID) == true)

        #expect(container2.bentoPaneStatesByStageDisplay[workSDKey]?[leftPaneID]?.windowIDs == [newSafariWID])
        #expect(container2.bentoPaneStatesByStageDisplay[workSDKey]?[rightPaneID]?.windowIDs == [collidingNewTermWID])
        #expect(container2.bentoPaneStatesByStageDisplay[investSDKey]?[leftPaneID]?.windowIDs == [newPreviewWID])

        // Active stage windows must be physically snapped into their solved pane content frames!
        let monitor = try #require(container2.monitorManager.connectedMonitors().first)
        let (safeArea, gap) = container2.effectiveLayoutSafeArea(for: monitor)
        let solved = container2.bentoSolver.solve(
            preset: dualPreset,
            in: safeArea,
            gap: gap,
            paneStates: container2.bentoPaneStatesByStageDisplay[workSDKey] ?? [:],
            tabBarConfig: container2.currentTabBarLayoutConfig(for: dualPreset)
        )
        let expectedLeftFrame = try #require(solved.panes.first(where: { $0.id == leftPaneID })?.contentFrame)
        let expectedRightFrame = try #require(solved.panes.first(where: { $0.id == rightPaneID })?.contentFrame)

        let actualSafariFrame = try #require(try harness.axClient.readWindowSnapshot(pid: 2401, windowID: newSafariWID)?.frame)
        let actualTermFrame = try #require(try harness.axClient.readWindowSnapshot(pid: 2402, windowID: collidingNewTermWID)?.frame)
        #expect(abs(actualSafariFrame.origin.x - expectedLeftFrame.origin.x) <= 2)
        #expect(abs(actualSafariFrame.width - expectedLeftFrame.width) <= 2)
        #expect(abs(actualTermFrame.origin.x - expectedRightFrame.origin.x) <= 2)
        #expect(abs(actualTermFrame.width - expectedRightFrame.width) <= 2)
    }

    @Test("macOS reboot app-exit cascade before willPowerOff restores all stages, panes, and snaps frames")
    func macOSRebootAppExitCascadeBeforeWillPowerOffRestoresAllStagesPanesAndSnapsFrames() async throws {
        let harness = M8AppTestHarness(displays: makeSingleDisplay())
        defer { harness.cleanup() }
        harness.container.bootSessionUUIDProvider = { "BOOT-SESSION-A" }
        harness.container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        harness.container.preferencesStore.springAnimationEnabled = false

        let oldSafariWID = WindowID(110)
        let oldOrcaWID = WindowID(111)
        let oldNotesWID = WindowID(112)
        let oldPreview1WID = WindowID(84)
        let oldPreview2WID = WindowID(92)

        let allOldApps: [RunningApplicationDescriptor] = [
            RunningApplicationDescriptor(pid: 1401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 1402, bundleIdentifier: "com.stablyai.orca", localizedName: "Orca", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 1403, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 1404, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false)
        ]
        harness.runningAppProvider.setApplications(allOldApps)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldSafariWID, pid: 1401, title: "Docs", frame: CGRect(x: 40, y: 60, width: 700, height: 500))
        ], for: 1401)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldOrcaWID, pid: 1402, title: "Orca", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isFocused: true)
        ], for: 1402)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldNotesWID, pid: 1403, title: "Daily Notes", frame: CGRect(x: 40, y: 60, width: 700, height: 500))
        ], for: 1403)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: oldPreview1WID, pid: 1404, title: "Alpha.pdf", frame: CGRect(x: 40, y: 60, width: 700, height: 500)),
            AXWindowSnapshot(windowID: oldPreview2WID, pid: 1404, title: "Beta.pdf", frame: CGRect(x: 40, y: 60, width: 700, height: 500))
        ], for: 1404)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let workStage = try await harness.container.stageManager.createStage(name: "Work", mode: .tabbedLayout, switchToNewStage: true)
        let investStage = try await harness.container.stageManager.createStage(name: "Invest", mode: .tabbedLayout, switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(oldSafariWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldOrcaWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldNotesWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldPreview1WID, toStageID: investStage.id)
        _ = try await harness.container.stageManager.assignWindow(oldPreview2WID, toStageID: investStage.id)

        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: workStage.id, persist: true)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: investStage.id, persist: true)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let panes = dualPreset.rootNode.allPaneIDs
        let leftPaneID = try #require(panes.first)
        let rightPaneID = try #require(panes.last)
        let monitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let workSDKey = AppContainer.StageDisplayKey(stageID: workStage.id, displayKey: monitorKey)
        let investSDKey = AppContainer.StageDisplayKey(stageID: investStage.id, displayKey: monitorKey)

        var workPaneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        workPaneStates[leftPaneID] = BentoPaneRuntimeState(id: leftPaneID, windowIDs: [oldSafariWID, oldOrcaWID], activeTabIndex: 1)
        workPaneStates[rightPaneID] = BentoPaneRuntimeState(id: rightPaneID, windowIDs: [oldNotesWID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[workSDKey] = workPaneStates

        var investPaneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        investPaneStates[leftPaneID] = BentoPaneRuntimeState(id: leftPaneID, windowIDs: [oldPreview1WID, oldPreview2WID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[investSDKey] = investPaneStates

        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        harness.container.flushPendingWorkspaceLayoutSave()

        // Simulate macOS reboot shutdown cascade: regular GUI apps exit ONE BY ONE
        // BEFORE OpenStage receives NSWorkspace.willPowerOffNotification / shutdown().
        var remainingApps = allOldApps
        for exitedPID in [pid_t(1401), pid_t(1402), pid_t(1403), pid_t(1404)] {
            remainingApps.removeAll { $0.pid == exitedPID }
            harness.runningAppProvider.setApplications(remainingApps)
            harness.axClient.setWindows([], for: exitedPID)
            await harness.container.windowTracker.refreshAll()
            for _ in 0..<50 {
                let stillTrackedInStages = harness.container.stageManager.stages.contains { stage in
                    stage.windows.contains { wid in stage.windowRecords[wid]?.pid == exitedPID }
                }
                if !stillTrackedInStages {
                    break
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            await harness.container.stageManager.waitForPendingTrackerEvents()
            await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }

        // Verify the cascade actually emptied the live stages AND panes before willPowerOff arrived.
        #expect(harness.container.stageManager.stage(for: workStage.id)?.windows.isEmpty == true)
        #expect(harness.container.stageManager.stage(for: investStage.id)?.windows.isEmpty == true)
        #expect(harness.container.bentoPaneStatesByStageDisplay[workSDKey]?[leftPaneID]?.windowIDs.isEmpty == true)

        // Now OpenStage finally receives macOS power-off notification and shuts down.
        harness.container.handleSystemWillPowerOff(reason: "testReboot")
        harness.container.shutdown()

        // Confirm saved workspace-layout.json preserved the pre-cascade layout and bootSessionUUID.
        let persisted = try #require(harness.container.loadWorkspaceLayoutRecord())
        #expect(persisted.bootSessionUUID == "BOOT-SESSION-A")
        let persistedWorkEntry = try #require(persisted.bentoPaneEntries.first(where: { $0.stageID == workStage.id && $0.displayKey == monitorKey }))
        let persistedWorkLeft = try #require(persistedWorkEntry.tabBlueprints?.first(where: { $0.paneID == leftPaneID }))
        #expect(persistedWorkLeft.slots.map(\.bundleIdentifier) == ["com.apple.Safari", "com.stablyai.orca"])
        #expect(persistedWorkLeft.slots.map(\.isActiveTab) == [false, true])

        // Simulate macOS reboot >10 minutes later under new bootSessionUUID:
        // Safari, Orca (colliding with old Preview2 wid=92!), Preview1, Preview2 launch BEFORE OpenStage starts.
        // Notes launches 20 seconds AFTER OpenStage starts.
        let newSafariWID = WindowID(101)
        let newOrcaWID = WindowID(92) // Collides with oldPreview2WID!
        let newPreview1WID = WindowID(103)
        let newPreview2WID = WindowID(104)
        let newNotesWID = WindowID(205)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 2401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 2402, bundleIdentifier: "com.stablyai.orca", localizedName: "Orca", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 2404, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newSafariWID, pid: 2401, title: "Docs", frame: CGRect(x: 50, y: 70, width: 600, height: 450))
        ], for: 2401)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newOrcaWID, pid: 2402, title: "Orca", frame: CGRect(x: 50, y: 70, width: 600, height: 450), isFocused: true)
        ], for: 2402)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newPreview1WID, pid: 2404, title: "Alpha.pdf", frame: CGRect(x: 50, y: 70, width: 600, height: 450)),
            AXWindowSnapshot(windowID: newPreview2WID, pid: 2404, title: "Beta.pdf", frame: CGRect(x: 50, y: 70, width: 600, height: 450))
        ], for: 2404)

        let container2 = makeRestartedContainer(from: harness, bootSessionUUID: "BOOT-SESSION-B")
        defer { container2.shutdown() }
        await container2.start()

        // 1. Work left pane restored in exact tab order `[Safari, Orca]` with Orca active!
        let restoredWorkLeft = try #require(container2.bentoPaneStatesByStageDisplay[workSDKey]?[leftPaneID])
        #expect(restoredWorkLeft.windowIDs == [newSafariWID, newOrcaWID])
        #expect(restoredWorkLeft.activeWindowID == newOrcaWID)

        // 2. Invest left pane restored with both Preview PDFs matched by title and isolated in Invest (not Work)!
        #expect(container2.stageManager.stage(for: investStage.id)?.windows.contains(newPreview1WID) == true)
        #expect(container2.stageManager.stage(for: investStage.id)?.windows.contains(newPreview2WID) == true)
        #expect(container2.stageManager.stage(for: workStage.id)?.windows.contains(newPreview1WID) == false)
        #expect(container2.stageManager.stage(for: workStage.id)?.windows.contains(newPreview2WID) == false)
        let restoredInvestLeft = try #require(container2.bentoPaneStatesByStageDisplay[investSDKey]?[leftPaneID])
        #expect(restoredInvestLeft.windowIDs == [newPreview1WID, newPreview2WID])

        // 3. Active Orca window physically snapped to Work left pane contentFrame!
        let monitor = try #require(container2.monitorManager.connectedMonitors().first)
        let (safeArea, gap) = container2.effectiveLayoutSafeArea(for: monitor)
        let solvedBeforeNotes = container2.bentoSolver.solve(
            preset: dualPreset,
            in: safeArea,
            gap: gap,
            paneStates: container2.bentoPaneStatesByStageDisplay[workSDKey] ?? [:],
            tabBarConfig: container2.currentTabBarLayoutConfig(for: dualPreset)
        )
        let expectedLeftFrame = try #require(solvedBeforeNotes.panes.first(where: { $0.id == leftPaneID })?.contentFrame)
        let expectedRightFrame = try #require(solvedBeforeNotes.panes.first(where: { $0.id == rightPaneID })?.contentFrame)
        let actualOrcaFrame = try #require(try harness.axClient.readWindowSnapshot(pid: 2402, windowID: newOrcaWID)?.frame)
        #expect(abs(actualOrcaFrame.origin.x - expectedLeftFrame.origin.x) <= 2)
        #expect(abs(actualOrcaFrame.width - expectedLeftFrame.width) <= 2)

        // 4. Notes launches 20s after OpenStage booted — must auto-claim into Work right pane despite keepFloating
        // and snap its AX frame!
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 2401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 2402, bundleIdentifier: "com.stablyai.orca", localizedName: "Orca", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 2404, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 2403, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: newNotesWID, pid: 2403, title: "Daily Notes", frame: CGRect(x: 80, y: 90, width: 500, height: 400), isFocused: true)
        ], for: 2403)
        await container2.windowTracker.refreshAll()
        _ = await container2.claimPendingRebootBlueprintsIfNeeded(for: container2.windowTracker.windows)
        await container2.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let restoredWorkRight = try #require(container2.bentoPaneStatesByStageDisplay[workSDKey]?[rightPaneID])
        #expect(restoredWorkRight.windowIDs == [newNotesWID])
        let actualNotesFrame = try #require(try harness.axClient.readWindowSnapshot(pid: 2403, windowID: newNotesWID)?.frame)
        #expect(abs(actualNotesFrame.origin.x - expectedRightFrame.origin.x) <= 2)
        #expect(abs(actualNotesFrame.width - expectedRightFrame.width) <= 2)
    }

    @Test("Normal manual app close followed by normal OpenStage quit does not resurrect closed app as reboot blueprint")
    func normalManualAppCloseFollowedByNormalOpenStageQuitDoesNotResurrectClosedApp() async throws {
        let harness = M8AppTestHarness(displays: makeSingleDisplay())
        defer { harness.cleanup() }
        harness.container.bootSessionUUIDProvider = { "SAME-BOOT-SESSION" }
        harness.container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        harness.container.preferencesStore.springAnimationEnabled = false

        let safariWID = WindowID(310)
        let termWID = WindowID(311)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 3401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 3402, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: safariWID, pid: 3401, title: "Docs", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isFocused: true)
        ], for: 3401)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: termWID, pid: 3402, title: "zsh", frame: CGRect(x: 40, y: 60, width: 700, height: 500))
        ], for: 3402)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let workStage = try await harness.container.stageManager.createStage(name: "Work", mode: .tabbedLayout, switchToNewStage: true)
        _ = try await harness.container.stageManager.assignWindow(safariWID, toStageID: workStage.id)
        _ = try await harness.container.stageManager.assignWindow(termWID, toStageID: workStage.id)
        try harness.container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.dualSplitPresetID, to: workStage.id, persist: true)
        let dualPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let panes = dualPreset.rootNode.allPaneIDs
        let leftPaneID = try #require(panes.first)
        let rightPaneID = try #require(panes.last)
        let monitorKey = try #require(harness.container.monitorManager.connectedMonitors().first?.stableKey)
        let workSDKey = AppContainer.StageDisplayKey(stageID: workStage.id, displayKey: monitorKey)

        var paneStates = harness.container.bentoSolver.initialPaneStates(for: dualPreset)
        paneStates[leftPaneID] = BentoPaneRuntimeState(id: leftPaneID, windowIDs: [safariWID], activeTabIndex: 0)
        paneStates[rightPaneID] = BentoPaneRuntimeState(id: rightPaneID, windowIDs: [termWID], activeTabIndex: 0)
        harness.container.bentoPaneStatesByStageDisplay[workSDKey] = paneStates
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // User manually closes Terminal while Safari stays open, then quits OpenStage normally (NO power-off).
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 3401, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: 3402)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<50 {
            if harness.container.stageManager.stage(for: workStage.id)?.windows.contains(termWID) == false {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await harness.container.stageManager.waitForPendingTrackerEvents()
        await harness.container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        harness.container.shutdown()

        let container2 = makeRestartedContainer(from: harness, bootSessionUUID: "SAME-BOOT-SESSION")
        defer { container2.shutdown() }
        await container2.start()

        #expect(container2.bentoPaneStatesByStageDisplay[workSDKey]?[leftPaneID]?.windowIDs == [safariWID])
        #expect(container2.bentoPaneStatesByStageDisplay[workSDKey]?[rightPaneID]?.windowIDs == [])
        let pendingStageBundles = (container2.pendingStageWindowBlueprintsByStageID[workStage.id] ?? []).map(\.bundleIdentifier)
        #expect(!pendingStageBundles.contains("com.apple.Terminal"))
        let pendingRightSlots = container2.pendingPaneTabBlueprintsBySDKey[workSDKey]?[rightPaneID] ?? []
        #expect(pendingRightSlots.isEmpty)
    }

    @Test("AppDelegate detects macOS system power-off/restart/logout AppleEvent quit reasons")
    func appleEventPowerOffReasonDetection() {
        func makeQuitEvent(reason: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor.appleEvent(
                withEventClass: AEEventClass(kCoreEventClass),
                eventID: AEEventID(kAEQuitApplication),
                targetDescriptor: nil,
                returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID)
            )
            if let reason {
                event.setAttribute(
                    NSAppleEventDescriptor(enumCode: reason),
                    forKeyword: AEKeyword(kAEQuitReason)
                )
            }
            return event
        }

        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: OSType(kAERestart))) == true)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: OSType(kAEShutDown))) == true)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: OSType(kAELogOut))) == true)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: OSType(kAEReallyLogOut))) == true)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: OSType(kAEQuitAll))) == true)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(makeQuitEvent(reason: nil)) == false)
        #expect(AppDelegate.isSystemPowerOffQuitEvent(nil) == false)
    }
}
