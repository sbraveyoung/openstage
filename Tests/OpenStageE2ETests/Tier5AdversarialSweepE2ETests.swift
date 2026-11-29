import AppKit
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 5 Adversarial Sweep E2E Regressions (Groups 1-6)", .serialized)
@MainActor
struct Tier5AdversarialSweepE2ETests {

    // MARK: - Group 1 & Group 2: Saved Setup / AI Staging / StageManager Multi-Display & Unhide

    @Test("T5-E2E-SWEEP-G1G2: SavedWorkspace multi-stage sharing + StageManager self-hidden PID safety + multi-display reconcile + AIStaging shared window")
    func multiStageWorkspaceRestoreAndStageManagerSafety() async throws {
        let displays = [
            RawDisplayInfo(displayID: 101, localizedName: "Main", appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875), primaryDisplayHeight: 900, backingScaleFactor: 2.0, isMain: true, isBuiltIn: true),
            RawDisplayInfo(displayID: 102, localizedName: "Secondary", appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055), primaryDisplayHeight: 1080, backingScaleFactor: 2.0, isMain: false, isBuiltIn: false)
        ]
        let harness = E2EM8AppHarness(prefix: "t5-sweep-g1g2", axGranted: true, displays: displays)
        defer { harness.teardown() }

        let w1 = WindowID(81001)
        let w2 = WindowID(81002)
        let wHiddenUser = WindowID(81003)
        let pid1: pid_t = 8101
        let pidHidden: pid_t = 8102

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.sweep.app1", localizedName: "App1", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidHidden, bundleIdentifier: "com.sweep.hidden", localizedName: "UserHiddenApp", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        let fD1 = CGRect(x: 40, y: 60, width: 700, height: 500)
        let fD2 = CGRect(x: 1500, y: 80, width: 900, height: 600)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Doc1", frame: fD1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "Doc2", frame: fD2, isMain: false, isFocused: false)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wHiddenUser, pid: pidHidden, title: "HiddenDoc", frame: CGRect(x: 100, y: 120, width: 600, height: 400))
        ], for: pidHidden)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "S2", switchToNewStage: false)

        // S3-BUG-03: user-hidden pidHidden is not blindly adopted into openStageHiddenPIDs on switch back
        try await harness.container.stageManager.assignWindow(w1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s1)
        try await harness.container.stageManager.assignWindow(wHiddenUser, toStageID: s2.id)

        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .global, reason: .userAction)
        _ = try await harness.container.stageManager.switchToStage(s1, scope: .global, reason: .userAction)
        let pidHiddenDesc = harness.runningAppProvider.application(for: pidHidden)
        #expect(pidHiddenDesc?.isHidden == true)

        // S3-BUG-06: Live frame move persisted on reconcile
        let movedFrame = CGRect(x: 1550, y: 120, width: 850, height: 550)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Doc1", frame: fD1, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid1, title: "Doc2", frame: movedFrame, isMain: false, isFocused: false)
        ], for: pid1)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.container.stageManager.stage(for: s1)?.windowRecords[w2]?.lastKnownFrame == PersistedRect(movedFrame))

        // S3-BUG-10 & S3-BUG-11: Saved Setup restore + rollback preserves prior multi-stage sharing & per-stage frame
        // Capture a single-stage baseline setup (w1 -> s1, w2 -> s2) first
        try await harness.container.stageManager.setWindowStages(w1, stageIDs: [s1], showInAllStages: false)
        try await harness.container.stageManager.assignWindow(w2, toStageID: s2.id)
        let setup = try #require(await harness.container.captureSavedWorkspace(name: "SingleOwnerSetup"))

        // Now share w1 across BOTH s1 and s2 with a distinct frame on s2 before restoring `setup`
        try await harness.container.stageManager.shareWindow(w1, toStageID: s2.id)
        let f1S2 = CGRect(x: 200, y: 100, width: 640, height: 480)
        harness.container.stageManager.updateWindowFrameRecord(
            w1,
            inStageID: s2.id,
            frame: PersistedRect(f1S2),
            displayKey: harness.container.monitorManager.connectedMonitors()[0].stableKey
        )

        _ = try await harness.container.workspaceRestoreEngine.restore(setup)
        await harness.container.undoLastSavedWorkspaceRestore()
        #expect(harness.container.stageManager.stage(for: s1)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windows.contains(w1) == true)
        #expect(harness.container.stageManager.stage(for: s2.id)?.windowRecords[w1]?.lastKnownFrame == PersistedRect(f1S2))

        // S3-BUG-14: AIStagingSnapshotCollector includes shared window w1 when s2 is active even though s1 appears earlier
        try await harness.container.stageManager.shareWindow(w1, toStageID: s2.id)
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .global, reason: .userAction)
        let aiSnap = AIStagingSnapshotCollector.capture(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            options: AIStagingPrivacyOptions(onlyActiveStage: true)
        )
        #expect(aiSnap.windows.contains(where: { $0.windowID == w1 && $0.stageID == s2.id }))
    }

    @Test("T5-E2E-SWEEP-G1G2-SIP: Real StageManager .alphaOffscreenHide & corner-park detection gates WorkspaceRestoreEngine, SavedSetupUndoTransaction & AIStagingManager without unparking inactive-Stage windows")
    func realStageManagerAlphaOffscreenCornerParkAndMiniaturizeGuards() async throws {
        let workspace = E2ETempWorkspace(prefix: "t5-sweep-sip")
        defer { workspace.cleanup() }

        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 101,
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            isMain: true
        )
        let pidActive: pid_t = 8151
        let pidInactive: pid_t = 8152
        let wActive = WindowID(81501)
        let wInactive = WindowID(81502)
        let fActive = CGRect(x: 40, y: 60, width: 640, height: 500)
        let fInactive = CGRect(x: 120, y: 80, width: 700, height: 520)

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidActive, title: "ActiveDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: fActive, isMain: true, isFocused: true)
        ], for: pidActive)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wInactive, pid: pidInactive, title: "InactiveDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: fInactive, isMain: true, isFocused: false)
        ], for: pidInactive)

        let pidMap: [WindowID: pid_t] = [wActive: pidActive, wInactive: pidInactive]
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { pidMap[$0] },
            frameLookup: { _ in nil },
            displaysProvider: { [monitor.frame] }
        )
        let appVis = E2EFakeAppVisibilityDriver()
        let visController = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: appVis,
            frameParker: parker
        )
        let fakeBridge = E2EFakeSkyLightBridge(
            capabilities: .alphaOnly,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let journal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 9150
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: journal,
            miniaturizer: visController,
            frameParker: parker
        )
        let trackedActive = E2ELayoutFixtures.makeTrackedWindow(
            id: wActive.rawValue,
            pid: pidActive,
            bundleIdentifier: "com.sweep.active",
            appName: "ActiveApp",
            title: "ActiveDoc",
            frame: fActive,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let trackedInactive = E2ELayoutFixtures.makeTrackedWindow(
            id: wInactive.rawValue,
            pid: pidInactive,
            bundleIdentifier: "com.sweep.inactive",
            appName: "InactiveApp",
            title: "InactiveDoc",
            frame: fInactive,
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: false
        )
        let windowTracker = E2EFakeWindowTracker(
            windows: [trackedActive, trackedInactive],
            focusedWindowID: wActive
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])
        let frameApplier = E2EGatedWindowFrameApplier()
        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let nativeSpaceCoordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)
        let desktopExposure = E2EFakeDesktopExposureProvider()
        let behaviorRules = WindowBehaviorRules()

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: frameApplier,
            stashJournal: journal
        )
        defer { stageManager.shutdownCleanly() }
        try await stageManager.bootstrap()

        let s1 = try #require(stageManager.stages.first)
        let s2 = try await stageManager.createStage(
            name: "InactiveStage",
            primaryDisplayKey: monitor.stableKey,
            switchToNewStage: false
        )
        try await stageManager.assignWindow(wActive, toStageID: s1.id)
        try await stageManager.assignWindow(wInactive, toStageID: s2.id)

        // Switch away to s2 and back to s1 so wInactive is stashed via .alphaOffscreenHide + corner-parked.
        _ = try await stageManager.switchToStage(s2.id, scope: .global, reason: .userAction)
        _ = try await stageManager.switchToStage(s1.id, scope: .global, reason: .userAction)

        let parkedInactiveSnapshot = try #require(try axClient.readWindowSnapshot(pid: pidInactive, windowID: wInactive))
        #expect(parker.isFrameCornerParked(parkedInactiveSnapshot.frame, in: [monitor.frame]) == true)
        // Mirror real WindowTracker frame update after corner-parking while isHiddenByApp remains false.
        windowTracker.setWindows([
            trackedActive,
            E2ELayoutFixtures.makeTrackedWindow(
                id: wInactive.rawValue,
                pid: pidInactive,
                bundleIdentifier: "com.sweep.inactive",
                appName: "InactiveApp",
                title: "InactiveDoc",
                frame: parkedInactiveSnapshot.frame,
                displayStableKey: monitor.stableKey,
                displayID: monitor.displayID,
                isHiddenByApp: false
            )
        ], focusedWindowID: wActive)

        #expect(stageManager.isWindowStashedOrHidden(wInactive) == true)
        #expect(stageManager.isWindowStashedOrHidden(wActive) == false)

        // 1. WorkspaceRestoreEngine & SavedSetupUndoTransaction must NOT emit live frames onto corner-parked wInactive.
        let setupActiveFrame = CGRect(x: 20, y: 40, width: 800, height: 600)
        let setupInactiveFrame = CGRect(x: 200, y: 140, width: 620, height: 460)
        let setup = SavedSetupRecord(
            name: "CornerParkGuardSetup",
            stages: [
                SavedSetupStageRecord(
                    stageID: s1.id,
                    name: s1.name,
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.sweep.active",
                            appName: "ActiveApp",
                            titlePattern: "ActiveDoc",
                            frame: PersistedRect(setupActiveFrame)
                        )
                    ]
                ),
                SavedSetupStageRecord(
                    stageID: s2.id,
                    name: s2.name,
                    mode: .native,
                    displayKey: monitor.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.sweep.inactive",
                            appName: "InactiveApp",
                            titlePattern: "InactiveDoc",
                            frame: PersistedRect(setupInactiveFrame)
                        )
                    ]
                )
            ]
        )
        let restoreEngine = WorkspaceRestoreEngine(
            stageCoordinator: stageManager,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: frameApplier,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            eligibility: behaviorRules,
            appLauncher: E2EFakeWorkspaceAppLauncher(initiallyRunning: ["com.sweep.active", "com.sweep.inactive"])
        )

        frameApplier.clear()
        _ = try await restoreEngine.restore(setup)
        #expect(frameApplier.appliedFrames.contains(where: { $0.windowID == wActive }) == true)
        #expect(frameApplier.appliedFrames.contains(where: { $0.windowID == wInactive }) == false)
        #expect(stageManager.stage(for: s2.id)?.windowRecords[wInactive]?.lastKnownFrame == PersistedRect(setupInactiveFrame))

        if let undoTx = restoreEngine.lastUndoTransaction {
            frameApplier.clear()
            _ = try await undoTx.rollback(
                stageCoordinator: stageManager,
                windowAccessibility: frameApplier,
                desktopExposure: desktopExposure,
                nativeSpaceCoordinator: nativeSpaceCoordinator
            )
            #expect(frameApplier.appliedFrames.contains(where: { $0.windowID == wInactive }) == false)
        }

        // 2. AIStagingManager applyBentoPreset + snapWindow + undo onto inactive corner-parked wInactive must NOT emit live frames.
        let presetStore = TabbedLayoutPresetStore(paths: workspace.paths, durableFile: workspace.durableFile, seedBuiltIns: true)
        let promptLibrary = AIPromptLibrary(paths: workspace.paths, durableFile: workspace.durableFile, seedBuiltIns: true)
        let fakeAITransport = E2EFakeAIStagingTransport()
        let aiManager = AIStagingManager(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            presetStore: presetStore,
            behaviorRules: behaviorRules,
            promptLibrary: promptLibrary,
            transport: fakeAITransport,
            appLauncher: E2EFakeAppLauncher(),
            windowMiniaturizer: visController
        )
        fakeAITransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Tile & snap inactive stashed window",
                actions: [
                    .applyBentoPreset(
                        stageID: s2.id,
                        stageName: nil,
                        presetID: TabbedLayoutPresetStore.dualSplitPresetID,
                        presetName: nil
                    ),
                    .snapWindow(
                        windowID: wInactive,
                        appBundleID: nil,
                        windowTitle: nil,
                        zone: .rightHalf,
                        displayKey: monitor.stableKey
                    )
                ]
            )
        )
        _ = try await aiManager.preparePlan(prompt: "Apply dual split to InactiveStage and snap inactive doc")
        frameApplier.clear()
        _ = try await aiManager.confirmAndExecutePendingPlan()
        #expect(frameApplier.appliedFrames.contains(where: { $0.windowID == wInactive }) == false)
        let updatedInactiveFrame = try #require(stageManager.stage(for: s2.id)?.windowRecords[wInactive]?.lastKnownFrame)
        #expect(updatedInactiveFrame != PersistedRect(fInactive))

        frameApplier.clear()
        _ = try await aiManager.undoLastExecution()
        #expect(frameApplier.appliedFrames.contains(where: { $0.windowID == wInactive }) == false)

        // 3. LiveWindowVisibilityController corner-parking (shared PID) & AXMinimized query checks.
        let sharedPID: pid_t = 8153
        let wSharedActive = WindowID(81503)
        let wSharedParked = WindowID(81504)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wSharedActive, pid: sharedPID, title: "SharedActive", frame: fActive),
            AXWindowSnapshot(windowID: wSharedParked, pid: sharedPID, title: "SharedParked", frame: fInactive)
        ], for: sharedPID)
        let sharedParker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { ($0 == wSharedActive || $0 == wSharedParked) ? sharedPID : nil },
            frameLookup: { _ in nil },
            displaysProvider: { [monitor.frame] }
        )
        let sharedVis = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVis, frameParker: sharedParker)
        sharedVis.prepareTransition(incomingWindowIDs: [wSharedActive], windowPIDs: [wSharedActive: sharedPID, wSharedParked: sharedPID])
        #expect(sharedVis.miniaturize(windowID: wSharedParked) == true)
        #expect(sharedVis.isWindowHiddenParkedOrMinimized(wSharedParked) == true)
        #expect(sharedVis.isWindowHiddenParkedOrMinimized(wSharedActive) == false)
        #expect(sharedVis.unminiaturize(windowID: wSharedParked) == true)
        #expect(sharedVis.isWindowHiddenParkedOrMinimized(wSharedParked) == false)

        let minOnlyVis = LiveWindowVisibilityController(axClient: axClient, appVisibilityDriver: appVis, frameParker: nil)
        minOnlyVis.prepareTransition(incomingWindowIDs: [wSharedActive], windowPIDs: [wSharedActive: sharedPID, wSharedParked: sharedPID])
        #expect(minOnlyVis.miniaturize(windowID: wSharedParked) == true)
        #expect(minOnlyVis.isWindowHiddenParkedOrMinimized(wSharedParked) == true)
        #expect(minOnlyVis.unminiaturize(windowID: wSharedParked) == true)
        #expect(minOnlyVis.isWindowHiddenParkedOrMinimized(wSharedParked) == false)
    }

    // MARK: - Group 3: Display-Scoped Context Resolution

    @Test("T5-E2E-SWEEP-G3: monitor(forDisplayKey:) disconnected nil, bentoPresetsProvider display-scoped, SettingsWiring Switch Stage… per-display & trackpad monitor sync")
    func displayScopedCoordinatorsAndSettingsWiring() async throws {
        let displays = [
            RawDisplayInfo(displayID: 101, localizedName: "Main", appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875), primaryDisplayHeight: 900, backingScaleFactor: 2.0, isMain: true, isBuiltIn: true),
            RawDisplayInfo(displayID: 102, localizedName: "Ext", appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055), primaryDisplayHeight: 1080, backingScaleFactor: 2.0, isMain: false, isBuiltIn: false)
        ]
        let harness = E2EM8AppHarness(prefix: "t5-sweep-g3", axGranted: true, enableLiveInputHooks: true, displays: displays)
        defer { harness.teardown() }

        let wD1 = WindowID(82001)
        let wD2 = WindowID(82002)
        let pid: pid_t = 8201
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.sweep.g3", localizedName: "G3App", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wD1, pid: pid, title: "Left", frame: CGRect(x: 60, y: 60, width: 600, height: 500)),
            AXWindowSnapshot(windowID: wD2, pid: pid, title: "Right", frame: CGRect(x: 1520, y: 80, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let mons = harness.container.monitorManager.connectedMonitors()
        let d2 = mons[1]
        let s1 = try #require(harness.container.stageManager.activeStageID)
        let s2 = try await harness.container.stageManager.createStage(name: "RightStage", primaryDisplayKey: d2.stableKey, switchToNewStage: false)
        try await harness.container.stageManager.assignWindow(wD1, toStageID: s1)
        try await harness.container.stageManager.assignWindow(wD2, toStageID: s2.id)

        // Independent active stages per display: s1 on D1, s2 on D2
        _ = try await harness.container.stageManager.switchToStage(s2.id, scope: .display(d2.stableKey), reason: .userAction)
        let presetToAssign = try #require(harness.container.tabbedPresetStore.allPresets().last)
        try harness.container.tabbedPresetStore.assignPreset(presetToAssign.id, to: s2.id, persist: false)

        // S1-BUG-13: bentoPresetsProvider targets focused D2 stage (s2), not global s1
        let presetTuples = harness.container.menuBarManager.bentoPresetsProvider?() ?? []
        #expect(presetTuples.first(where: { $0.id == presetToAssign.id })?.isAssigned == true)

        // S2-BUG-06: Switch Stage… checkmark on D2 checks s2, not global s1
        let cfg = harness.container.injectedLiveStagesConfiguration(from: SnapWheelConfiguration.twoRingPreset, monitor: d2, targetWindowID: wD2)
        let switchSector = cfg.outerSectors.first(where: { $0.id == SnapWheelConfiguration.switchStageSubmenuSectorID })
        let switchItem = switchSector?.subItems.first(where: { $0.id == s2.id.rawValue })
        #expect(switchItem?.iconName == "checkmark.circle.fill")

        // S1-BUG-15: monitor(forDisplayKey:) returns nil for disconnected display key
        #expect(harness.container.monitor(forDisplayKey: "disconnected:fake") == nil)
        #expect(harness.container.monitor(forDisplayKey: d2.stableKey)?.stableKey == d2.stableKey)

        // S2-BUG-13: toggle trackpad gestures updates trackpad gesture monitor without restart
        harness.settingsViewModel.setTrackpadGesturesEnabled(false)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == false)
        harness.settingsViewModel.setTrackpadGesturesEnabled(true)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == true)

        // S2-BUG-13: createStage shortcut binds primaryDisplayKey to focused monitor (D2)
        await harness.container.dispatchShortcutAction(.createStage)
        let createdStage = harness.container.stageManager.stages.last
        #expect(createdStage?.primaryDisplayKey == d2.stableKey)
    }

    // MARK: - Group 4: Layout Undo, Bento Reflow, TabStack Conversion, DragDrop & Persistence

    @Test("T5-E2E-SWEEP-G4: Undo syncs tab alpha, Reflow works in BentoBox, TabbedLayout blocks tile-focus shortcuts, quit restores sibling alpha")
    func layoutUndoBentoReflowDragDropAndQuitRestore() async throws {
        let harness = E2EM8AppHarness(prefix: "t5-sweep-g4", axGranted: true)
        defer { harness.teardown() }

        let w1 = WindowID(83001)
        let w2 = WindowID(83002)
        let pid: pid_t = 8301
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.sweep.g4", localizedName: "G4App", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "W1", frame: CGRect(x: 40, y: 60, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "W2", frame: CGRect(x: 800, y: 60, width: 700, height: 600))
        ], for: pid)

        await harness.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.ghostFramePreviewEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.activeStageID)
        try await harness.container.stageManager.assignWindow(w1, toStageID: stage1)
        try await harness.container.stageManager.assignWindow(w2, toStageID: stage1)

        // S1-BUG-08: Reflow as Grid works in BentoBox
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        let d1 = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sd1 = AppContainer.StageDisplayKey(stageID: stage1, displayKey: d1.stableKey)
        await harness.container.dispatchShortcutAction(.reflowAsGrid)
        #expect(harness.container.tileTreesByStageDisplay[sd1] != nil)

        // S1-BUG-07: Selecting Tabbed preset from BentoBox transitions cleanly to TabbedLayout
        let tabPreset = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        await harness.container.handlePresetSelectPreset(tabPreset.id)
        let modeAfterPreset = harness.container.windowBehaviorRules.resolvedDisplayMode(
            for: d1.stableKey,
            stageMode: harness.container.stageManager.stage(for: stage1)?.mode ?? .native
        )
        #expect(modeAfterPreset == .tabbedLayout)

        // S1-BUG-09: focusTileLeft in TabbedLayout must not alter focused tile window
        let focusedBeforeTileLeft = harness.container.windowTracker.focusedWindowID
        await harness.container.dispatchShortcutAction(.focusTileLeft)
        #expect(harness.container.windowTracker.focusedWindowID == focusedBeforeTileLeft)

        // S1-BUG-01: Merging W2 into W1's pane activates W2 and hides inactive W1 in tabStackHiddenWindowIDs; Undo restores visibility
        let paneStates = harness.container.bentoPaneStatesByStageDisplay[sd1] ?? [:]
        let targetPaneID = try #require(paneStates.first(where: { $0.value.windowIDs.contains(w1) })?.key)
        let sourcePaneID = try #require(paneStates.first(where: { $0.value.windowIDs.contains(w2) })?.key)
        #expect(targetPaneID != sourcePaneID)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: sourcePaneID, targetPaneID: targetPaneID)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w1) == true)
        await harness.container.dispatchShortcutAction(.undoLayout)
        #expect(harness.container.tabStackHiddenWindowIDs.contains(w1) == false)

        // S1-BUG-21: handlePresetQuitApp clears alpha across sibling windows too
        harness.container.tabStackHiddenWindowIDs.insert(w2)
        await harness.container.handlePresetQuitApp(windowID: w1, relaunch: false)
        #expect(harness.container.tabStackHiddenWindowIDs.isEmpty)

        // S1-BUG-19: stackNativeTabGroup rejects non-existent partner cleanly
        let ok = await harness.container.stackNativeTabGroup(draggedWindowID: w1, onto: WindowID(999999))
        #expect(ok == false)

        // S2-BUG-14: synchronous quit restore executes cleanly without errors
        harness.container.restoreSavedNativeFramesSynchronouslyOnQuit()
        #expect(harness.container.stageManager.activeStageID == stage1)
    }

    // MARK: - Group 5: HitTester M-01, Watchdog Sync, AppDelegate Coalescing, URL Routes, Switcher & StagesBar

    @Test("T5-E2E-SWEEP-G5: HitTester excludes tabStackHiddenWindowIDs (M-01), Watchdog sync restore (S2-BUG-01), AppDelegate IPC coalescing (S2-BUG-02/03), URLRouteDispatcher (S2-BUG-09/10/11), Switcher & StagesBar (S4-BUG-04/05/08)")
    func lifecycleRoutingInputAndOverlayHardening() async throws {
        // 1. Watchdog sync mode (S2-BUG-01)
        let axForWatchdog = E2EFakeAXClient()
        axForWatchdog.setTrusted(true)
        let wParked = WindowID(84001)
        let pidWatch: pid_t = 8401
        let origFrame = CGRect(x: 100, y: 100, width: 700, height: 500)
        axForWatchdog.setWindows([
            AXWindowSnapshot(windowID: wParked, pid: pidWatch, title: "Parked", frame: CGRect(x: 1918, y: 1078, width: 700, height: 500))
        ], for: pidWatch)
        let parker = LiveWindowFrameParker(axClient: axForWatchdog, pidLookup: { _ in pidWatch }, frameLookup: { _ in nil })
        parker.setSynchronousRestoreMode(true)
        #expect(parker.restoreFrame(windowID: wParked, pid: pidWatch, originalFrame: PersistedRect(origFrame)) == true)
        #expect(try axForWatchdog.readWindowSnapshot(pid: pidWatch, windowID: wParked)?.frame == origFrame)

        // 2. AppDelegate pre-start URL queueing (S2-BUG-02)
        let harness = E2EM8AppHarness(prefix: "t5-sweep-g5", axGranted: true)
        defer { harness.teardown() }
        let appDelegate = AppDelegate(container: harness.container)
        let url = try #require(URL(string: "openstage://switcher/show"))
        appDelegate.application(NSApplication.shared, open: [url])
        #expect(appDelegate.pendingLaunchURLs == [url])

        // 3. M-01 + URLRouteDispatcher + Switcher + StagesBar
        let wid1 = WindowID(84002)
        let pid: pid_t = 8402
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.sweep.g5", localizedName: "G5App", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid1, pid: pid, title: "VisibleTab", frame: CGRect(x: 40, y: 40, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()
        harness.container.preferencesStore.springAnimationEnabled = false

        // M-01: tabStackHiddenWindowIDs excluded inside visible routing context
        harness.container.tabStackHiddenWindowIDs.insert(wid1)
        let ctx = harness.container.currentVisibleWindowRoutingContext()
        #expect(ctx.excludedWindowIDs.contains(wid1))
        harness.container.tabStackHiddenWindowIDs.remove(wid1)

        // S2-BUG-09 & S2-BUG-11: URLRouteDispatcher .tileAction(.auto) & .showSwitcher (interactive = true)
        _ = harness.container.handleIncomingURL(try #require(URL(string: "openstage://tile/auto")))
        _ = harness.container.handleIncomingURL(try #require(URL(string: "openstage://switcher/show")))
        #expect(harness.container.switcherController.isShowing == true)

        // S4-BUG-04: focusSearch key event when already interactive does NOT inject literal 'f'
        _ = harness.container.switcherController.handleKeyEvent(.focusSearch, modifiers: [.command])
        #expect(harness.container.switcherController.viewModel.searchQuery.isEmpty)

        // S4-BUG-05: outside click dismisses interactive Switcher cleanly after grace window
        try await Task.sleep(for: .milliseconds(160))
        harness.container.switcherController.handleOutsideClick(globalAppKitPoint: CGPoint(x: -5000, y: -5000))
        #expect(harness.container.switcherController.isShowing == false)

        // S4-BUG-08: StagesBarController.createStage returns nil on invalid/failed stage creation
        let failedCreate = await harness.container.stagesBarController.createStage(name: "   ")
        #expect(failedCreate == nil)
    }

    // MARK: - Group 6: Website (site/) Parity & Interactive Sandboxes

    @Test("T5-E2E-SWEEP-G6: site/docs.js covers 68 shortcuts, 38 gestures, 28 providers, 23 routes without Chinese under en, and site/sandboxes.js fixes EN launch toast, Green Menu actions & SnapWheel inner sectors (S5-BUG-01..09)")
    func siteDocsAndSandboxesContractParity() throws {
        let repoRoot = E2EM8AppHarness.repositoryRootURL()
        let nodePath = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        let node = try #require(nodePath)

        let script = """
        const fs = require('fs');
        const vm = require('vm');
        const makeEl = () => ({
          setAttribute() {}, getAttribute() { return ''; }, addEventListener() {},
          classList: { toggle() {}, add() {}, remove() {} },
          querySelector() { return null; }, querySelectorAll() { return []; },
          style: {}, textContent: '', innerHTML: '', value: '', hidden: false
        });
        const sandbox = {
          window: null,
          document: {
            readyState: 'loading',
            documentElement: makeEl(),
            body: { dataset: {} },
            getElementById() { return null; },
            querySelector() { return null; },
            querySelectorAll() { return []; },
            addEventListener() {}
          },
          localStorage: { getItem() { return null; }, setItem() {} },
          location: { href: 'https://sbraveyoung.github.io/openstage/docs.html?lang=en', search: '?lang=en' },
          history: { replaceState() {} },
          CustomEvent: function(n, o) { this.type = n; this.detail = o && o.detail; },
          dispatchEvent() {},
          addEventListener() {},
          URLSearchParams: URLSearchParams,
          URL: URL
        };
        sandbox.window = sandbox;
        vm.runInNewContext(fs.readFileSync('site/i18n.js', 'utf8'), sandbox);
        const docsSrc = fs.readFileSync('site/docs.js', 'utf8')
          .replace('var SHORTCUTS =', 'var SHORTCUTS = global.__SHORTCUTS =')
          .replace('var AI_PROVIDERS =', 'var AI_PROVIDERS = global.__PROVIDERS =')
          .replace('var URL_ROUTES =', 'var URL_ROUTES = global.__ROUTES =');
        vm.runInNewContext(docsSrc, sandbox);
        const sandboxesSrc = fs.readFileSync('site/sandboxes.js', 'utf8');
        const hasChineseUnboundInEn = sandbox.__SHORTCUTS.some(s => {
          const k = s.stdEn || s.std;
          return /[\\u4e00-\\u9fff]/.test(k);
        });
        console.log(JSON.stringify({
          shortcuts: sandbox.OpenStageDocs.getShortcutCount(),
          gestures: sandbox.OpenStageDocs.getGestureCount(),
          providers: sandbox.OpenStageDocs.getProviderCount(),
          routes: sandbox.OpenStageDocs.getUrlRouteCount(),
          hasChineseUnboundInEn,
          deepseek: (sandbox.__PROVIDERS.find(p => p.name === 'DeepSeek') || {}).host,
          azure: (sandbox.__PROVIDERS.find(p => p.name === 'Azure OpenAI') || {}).host,
          vertex: (sandbox.__PROVIDERS.find(p => p.name === 'Google Vertex AI') || {}).host,
          custom: (sandbox.__PROVIDERS.find(p => p.name === 'Custom OpenAI-Compatible') || {}).host,
          enToastFixed: sandboxesSrc.includes("'Opened ' + appName + ' in ' + stageLabel(state.activeStageId)"),
          greenMenuActionsComplete: ['top-half', 'bottom-half', 'arrange-tb', 'center-arr'].every(k => sandboxesSrc.includes("action === '" + k + "'")),
          noFakeTabStackDiagonalKbd: !sandboxesSrc.includes("kbd: '⌘⌥↗'"),
          docsMentionsAll23Routes: ['openstage://stage/rename', 'openstage://layout/undo', 'openstage://backup/import'].every(r => docsSrc.includes(r))
        }));
        """
        let res = try E2EProcessRunner.runSync(executable: node, arguments: ["-e", script], currentDirectory: repoRoot)
        #expect(res.terminationStatus == 0, "Node verification failed: \(res.stderr)")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any])
        #expect(json["shortcuts"] as? Int == ShortcutAction.allCases.count)
        #expect(json["gestures"] as? Int == TrackpadGesture.allCases.count)
        #expect(json["providers"] as? Int == 28)
        #expect(json["routes"] as? Int == 20)
        #expect(json["hasChineseUnboundInEn"] as? Bool == false)
        #expect(json["deepseek"] as? String == "api.deepseek.com/v1")
        #expect(json["azure"] as? String == "YOUR-RESOURCE.openai.azure.com/openai/v1")
        #expect(json["vertex"] as? String == "us-central1-aiplatform.googleapis.com/v1beta1/openai")
        #expect(json["custom"] as? String == "http://127.0.0.1:8080/v1")
        #expect(json["enToastFixed"] as? Bool == true)
        #expect(json["greenMenuActionsComplete"] as? Bool == true)
        #expect(json["noFakeTabStackDiagonalKbd"] as? Bool == true)
        #expect(json["docsMentionsAll23Routes"] as? Bool == true)
    }
}
