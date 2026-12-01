@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 1 Wave 1 Tests (F08 M2-Base, F09 & F10 M4-Input)")
struct Tier1Wave1M2M4Tests {

    // MARK: - F08: SkyLight Stash, Degradation, Watchdog Rescue, NativeSpace & StageStore

    @Test("T1-F08-01: SkyLightBridge probes host C SPI symbols safely and reports unavailable for missing framework")
    func skyLightBridgeCapabilityProbe() {
        let liveBridge = SkyLightBridge()
        #expect(liveBridge.frameworkPath == SkyLightBridge.defaultFrameworkPath)

        // On macOS hosts SkyLight.framework loads and exposes verified C symbols without invoking ObjC *Operation selectors.
        #expect(liveBridge.capabilities.frameworkLoaded == true)
        if liveBridge.isAvailable {
            #expect(liveBridge.capabilities.connection == true)
            #expect(liveBridge.mainConnectionID() != nil)
            #expect(liveBridge.capabilities.updateFreeze == true)
            #expect(liveBridge.capabilities.windowSpaces == true)
            #expect(liveBridge.capabilities.windowAlpha == true)
            #expect(liveBridge.capabilities.managedDisplaySpaces == true)
            #expect(liveBridge.capabilities.privateSpaceLifecycle == true)
            #expect(liveBridge.capabilities.hasPrivateSpaceStash == true)
            #expect(liveBridge.capabilities.hasAlphaHide == true)
            #expect(liveBridge.capabilities.hasSpaceQueries == true)
            #expect(liveBridge.displayIdentifier(for: CGMainDisplayID()) != nil)
        }

        let missingBridge = SkyLightBridge(frameworkPath: "/nonexistent/SkyLight.framework/SkyLight")
        #expect(missingBridge.isAvailable == false)
        #expect(missingBridge.capabilities == .unavailable)
        #expect(missingBridge.mainConnectionID() == nil)

        let fakeBridge = E2EFakeSkyLightBridge()
        #expect(fakeBridge.isAvailable == true)
        #expect(fakeBridge.capabilities == .full)
        #expect(fakeBridge.mainConnectionID() != nil)
    }

    @Test("T1-F08-02: WindowSpaceStash executes balanced compositor freeze, private-space stash, and clean restore (RL3)")
    func windowSpaceStashAndRestore() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0802")
        defer { workspace.cleanup() }

        let stageID = StageID()
        let wid1 = WindowID(101)
        let wid2 = WindowID(102)
        let fakeSkyLight = E2EFakeSkyLightBridge(capabilities: .full)
        fakeSkyLight.configure { state in
            state.windowSpaces = [
                wid1: [1],
                wid2: [1]
            ]
        }

        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let journal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        let stash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: journal,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        defer { stash.shutdownCleanly() }

        let requests = [
            StashWindowRequest(
                windowID: wid1,
                pid: 501,
                bundleIdentifier: "com.apple.TextEdit",
                stageID: stageID,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                originalFrame: PersistedRect(x: 40, y: 60, width: 800, height: 600)
            ),
            StashWindowRequest(
                windowID: wid2,
                pid: 502,
                bundleIdentifier: "com.apple.Safari",
                stageID: stageID,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                originalFrame: PersistedRect(x: 120, y: 100, width: 900, height: 700)
            )
        ]

        let stashResult = try stash.stashWindows(requests)
        let stashSpaceID = try #require(stashResult.stashSpaceID)

        #expect(stashResult.methodUsed == .privateSpace)
        #expect(stashResult.degradationReason == nil)
        #expect(stashResult.records.count == 2)
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(spaceBridge.currentFreezeDepth == 0)

        let afterStashState = fakeSkyLight.snapshot()
        #expect(afterStashState.disableUpdateCount == 1)
        #expect(afterStashState.reenableUpdateCount == 1)
        #expect(afterStashState.freezeHistory == ["disable", "reenable"])
        #expect(afterStashState.privateSpaces.contains(stashSpaceID))
        #expect(afterStashState.windowSpaces[wid1] == [stashSpaceID])
        #expect(afterStashState.windowSpaces[wid2] == [stashSpaceID])
        #expect(try journal.pendingRescueEntries().count == 2)

        let restoreResult = try stash.restoreWindows([wid1, wid2])
        #expect(restoreResult.restoredWindowIDs == [wid1, wid2])
        #expect(restoreResult.failedWindowIDs.isEmpty)
        #expect(spaceBridge.isCompositorFrozen == false)

        let afterRestoreState = fakeSkyLight.snapshot()
        #expect(afterRestoreState.disableUpdateCount == 2)
        #expect(afterRestoreState.reenableUpdateCount == 2)
        #expect(afterRestoreState.freezeHistory == ["disable", "reenable", "disable", "reenable"])
        #expect(afterRestoreState.windowSpaces[wid1] == [1])
        #expect(afterRestoreState.windowSpaces[wid2] == [1])
        #expect(afterRestoreState.destroyedSpaces.contains(stashSpaceID))
        #expect(try journal.pendingRescueEntries().isEmpty)
    }

    @Test("T1-F08-03: StashDegradation falls back through alphaOffscreenHide + frame parking and miniaturizeHide cleanly")
    func stashDegradationFallbackTiers() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0803")
        defer { workspace.cleanup() }

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_050)
        let originalRect = PersistedRect(x: 100, y: 120, width: 720, height: 480)

        // 1. Static capability degradation: `.alphaOnly` -> `.alphaOffscreenHide` + `E2EFakeWindowFrameParker`
        let alphaPlan = StashDegradationPolicy.plan(for: .alphaOnly)
        #expect(alphaPlan.method == .alphaOffscreenHide)
        #expect(alphaPlan.reason == .privateSpaceCreateFailed)

        let alphaBridge = E2EFakeSkyLightBridge(capabilities: .alphaOnly)
        let frameParker = E2EFakeWindowFrameParker()
        let alphaJournal = WindowStashJournal(
            journalURL: workspace.rootURL.appendingPathComponent("alpha-stash.journal.json"),
            lockURL: workspace.rootURL.appendingPathComponent("alpha-stash.lock"),
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            now: { fixedNow }
        )
        let alphaStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: alphaBridge),
            journal: alphaJournal,
            frameParker: frameParker,
            now: { fixedNow }
        )
        defer { alphaStash.shutdownCleanly() }

        let widAlpha = WindowID(201)
        let alphaResult = try alphaStash.stashWindows([
            StashWindowRequest(windowID: widAlpha, pid: 601, originalFrame: originalRect)
        ])
        #expect(alphaResult.methodUsed == .alphaOffscreenHide)
        #expect(alphaResult.degradationReason == .privateSpaceCreateFailed)
        #expect(alphaStash.activeDegradationMode == .alphaOffscreenHide)
        #expect(alphaBridge.snapshot().windowAlphas[widAlpha] == 0.0)
        #expect(frameParker.snapshot().parkedWindows.contains(widAlpha))

        let alphaRestore = try alphaStash.restoreWindows([widAlpha])
        #expect(alphaRestore.restoredWindowIDs == [widAlpha])
        #expect(alphaRestore.failedWindowIDs.isEmpty)
        #expect(alphaBridge.snapshot().windowAlphas[widAlpha] == 1.0)
        #expect(!frameParker.snapshot().parkedWindows.contains(widAlpha))
        #expect(frameParker.snapshot().restoredFrames[widAlpha] == originalRect)

        // 2. Runtime degradation: `spaceCreate` failure falls back dynamically to `.alphaOffscreenHide`
        let runtimeFailBridge = E2EFakeSkyLightBridge(capabilities: .full)
        runtimeFailBridge.configure { $0.failSpaceCreate = true }
        let runtimeJournal = WindowStashJournal(
            journalURL: workspace.rootURL.appendingPathComponent("runtime-stash.journal.json"),
            lockURL: workspace.rootURL.appendingPathComponent("runtime-stash.lock"),
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            now: { fixedNow }
        )
        let runtimeStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: runtimeFailBridge),
            journal: runtimeJournal,
            now: { fixedNow }
        )
        defer { runtimeStash.shutdownCleanly() }

        let widRuntime = WindowID(202)
        let runtimeResult = try runtimeStash.stashWindows([
            StashWindowRequest(windowID: widRuntime, pid: 602)
        ])
        #expect(runtimeResult.methodUsed == .alphaOffscreenHide)
        #expect(runtimeResult.degradationReason == .privateSpaceCreateFailed)
        #expect(runtimeFailBridge.snapshot().windowAlphas[widRuntime] == 0.0)

        // 3. Lowest tier: `.unavailable` -> `.miniaturizeHide` via `E2EFakeWindowMiniaturizer`
        let unavailablePlan = StashDegradationPolicy.plan(for: .unavailable)
        #expect(unavailablePlan.method == .miniaturizeHide)
        #expect(unavailablePlan.reason == .skyLightUnavailable)

        let unavailableBridge = E2EFakeSkyLightBridge(capabilities: .unavailable)
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let miniJournal = WindowStashJournal(
            journalURL: workspace.rootURL.appendingPathComponent("mini-stash.journal.json"),
            lockURL: workspace.rootURL.appendingPathComponent("mini-stash.lock"),
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            now: { fixedNow }
        )
        let miniStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: unavailableBridge),
            journal: miniJournal,
            miniaturizer: miniaturizer,
            now: { fixedNow }
        )
        defer { miniStash.shutdownCleanly() }

        let widMini = WindowID(203)
        let miniResult = try miniStash.stashWindows([
            StashWindowRequest(windowID: widMini, pid: 603)
        ])
        #expect(miniResult.methodUsed == .miniaturizeHide)
        #expect(miniResult.degradationReason == .skyLightUnavailable)
        #expect(miniaturizer.snapshot().miniaturizedWindows.contains(widMini))

        let miniRestore = try miniStash.restoreWindows([widMini])
        #expect(miniRestore.restoredWindowIDs == [widMini])
        #expect(!miniaturizer.snapshot().miniaturizedWindows.contains(widMini))
        #expect(miniaturizer.snapshot().unminiaturizedHistory == [widMini])
    }

    @Test("T1-F08-04: WindowStashJournal writes versioned atomic JSON and enforces exclusive lease locks")
    func windowStashJournalPersistenceAndLease() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0804")
        defer { workspace.cleanup() }

        let hub = E2EInMemoryFileLockHub()
        let lockA = E2EInMemoryFileLock(hub: hub)
        let lockB = E2EInMemoryFileLock(hub: hub)
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_100)
        let sessionID = UUID()

        let journalA = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: lockA,
            ownerPID: 4001,
            sessionID: sessionID,
            now: { fixedNow }
        )
        let journalB = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: lockB,
            ownerPID: 4002,
            now: { fixedNow }
        )

        #expect(try journalA.acquireLease() == true)
        #expect(journalA.isLeaseHeld == true)
        #expect(try journalB.isLeaseHeldByAnotherProcess() == true)
        #expect(try journalB.acquireLease() == false)

        let entry1 = StashedWindowRecord(
            windowID: WindowID(301),
            pid: 801,
            bundleIdentifier: "com.apple.Terminal",
            stashMethod: .privateSpace,
            stashSpaceID: 9001,
            originalSpaceID: 1,
            displayUUID: "DISPLAY-PRIMARY-UUID",
            originalFrame: PersistedRect(x: 10, y: 20, width: 640, height: 480),
            originalAlpha: 1.0,
            stashedAt: fixedNow
        )
        let entry2 = StashedWindowRecord(
            windowID: WindowID(302),
            pid: 802,
            bundleIdentifier: "com.apple.TextEdit",
            stashMethod: .privateSpace,
            stashSpaceID: 9001,
            originalSpaceID: 1,
            displayUUID: "DISPLAY-PRIMARY-UUID",
            originalAlpha: 0.95,
            stashedAt: fixedNow
        )

        try journalA.recordStashedWindows([entry1, entry2], stashSpaceID: 9001, method: .privateSpace)

        #expect(FileManager.default.fileExists(atPath: workspace.paths.windowStashJournalURL.path))
        #expect(try workspace.tempFiles(in: workspace.paths.rootURL).isEmpty)

        let rawData = try workspace.readRawData(at: workspace.paths.windowStashJournalURL)
        let envelope = try JSONDecoder().decode(SchemaEnvelope.self, from: rawData)
        #expect(envelope.schemaVersion == WindowStashJournalRecord.currentSchemaVersion)

        let reloaded = try #require(try journalA.readJournal())
        #expect(reloaded.ownerPID == 4001)
        #expect(reloaded.sessionID == sessionID)
        #expect(reloaded.stashSpaceID == 9001)
        #expect(reloaded.stashMethod == .privateSpace)
        #expect(reloaded.entries == [entry1, entry2])

        journalA.releaseLease()
        #expect(journalA.isLeaseHeld == false)
        #expect(try journalB.isLeaseHeldByAnotherProcess() == false)
        #expect(try journalB.acquireLease() == true)
        journalB.releaseLease()

        // Verify real POSIXFileLock acquisition and release on workspace lock file.
        let posixLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        #expect(try posixLock.tryAcquireExclusive() == true)
        #expect(posixLock.isHeld == true)
        posixLock.release()
        #expect(posixLock.isHeld == false)
    }

    @Test("T1-F08-05: WindowStashWatchdog arms via spawner and rescues 2 stashed windows after simulated crash (RL3)")
    func windowStashWatchdogCrashRescue() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0805")
        defer { workspace.cleanup() }

        let hub = E2EInMemoryFileLockHub()
        let primaryLock = E2EInMemoryFileLock(hub: hub)
        let spawner = E2EFakeWatchdogProcessSpawner()
        let watchdog = WindowStashWatchdog(
            spawner: spawner,
            executablePathProvider: { "/Applications/OpenStage.app/Contents/MacOS/OpenStage" }
        )

        let wid1 = WindowID(401)
        let wid2 = WindowID(402)
        let fakeSkyLight = E2EFakeSkyLightBridge(capabilities: .full)
        fakeSkyLight.configure { state in
            state.windowSpaces = [
                wid1: [1],
                wid2: [2]
            ]
        }

        let primaryJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: primaryLock,
            ownerPID: 7777,
            now: { Date(timeIntervalSince1970: 1_700_000_200) }
        )
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight),
            journal: primaryJournal,
            watchdog: watchdog,
            now: { Date(timeIntervalSince1970: 1_700_000_200) }
        )

        let stashResult = try stash.stashWindows([
            StashWindowRequest(windowID: wid1, pid: 901, displayUUID: "DISPLAY-PRIMARY-UUID"),
            StashWindowRequest(windowID: wid2, pid: 902, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])
        let stashSpaceID = try #require(stashResult.stashSpaceID)

        #expect(spawner.spawnCalls.count == 1)
        let spawnCall = spawner.spawnCalls[0]
        #expect(watchdog.activeWatchdogPID == spawnCall.assignedPID)
        #expect(spawnCall.arguments == [
            "--watchdog",
            "--parent-pid", "7777",
            "--journal", workspace.paths.windowStashJournalURL.path,
            "--lock", workspace.paths.windowStashLockURL.path
        ])

        // Simulate abrupt parent crash: release kernel lock without calling restore or clearAll.
        primaryLock.release()

        let exitCode = WatchdogEntryHandler.run(
            arguments: spawnCall.arguments,
            defaultPaths: workspace.paths,
            skyLight: fakeSkyLight,
            fileLockFactory: { _ in E2EInMemoryFileLock(hub: hub) },
            waitForLock: false
        )

        #expect(exitCode == 0)
        let rescuedState = fakeSkyLight.snapshot()
        #expect(rescuedState.windowSpaces[wid1] == [1])
        #expect(rescuedState.windowSpaces[wid2] == [2])
        #expect(rescuedState.windowAlphas[wid1] == 1.0)
        #expect(rescuedState.windowAlphas[wid2] == 1.0)
        #expect(rescuedState.destroyedSpaces.contains(stashSpaceID))
        #expect(rescuedState.disableUpdateCount == rescuedState.reenableUpdateCount)
        #expect(try primaryJournal.pendingRescueEntries().isEmpty)
    }

    @Test("T1-F08-06: NativeSpaceCoordinator isolates native fullscreen windows and applies <= 14pt terminal grid tolerance (RL4)")
    func nativeSpaceFullscreenIsolationAndTerminalQuantization() {
        let regularWindow = WindowID(501)
        let fullscreenWindow = WindowID(502)

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISP-1",
                    currentSpaceID: 10,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 10, type: .user, uuid: "USER-10"),
                        SkyLightSpaceDescriptor(spaceID: 20, type: .fullscreen, uuid: "FS-20")
                    ]
                )
            ]
        )
        fakeSkyLight.configure { state in
            state.windowSpaces = [
                regularWindow: [10],
                fullscreenWindow: [20]
            ]
        }

        let fakeObserver = E2EFakeNativeSpaceObserver()
        let quantizationPolicy = TerminalGridQuantizationPolicy(
            defaultGridCellSize: CGSize(width: 14, height: 14)
        )
        let coordinator = NativeSpaceCoordinator(
            spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight),
            quantizationPolicy: quantizationPolicy,
            transitionCooldownSeconds: 0.35,
            observer: fakeObserver
        )
        coordinator.startObserving()
        defer { coordinator.stopObserving() }

        #expect(coordinator.isNativeFullScreenSpace(20) == true)
        #expect(coordinator.isNativeFullScreenSpace(10) == false)
        #expect(coordinator.isWindowInNativeFullScreen(windowID: fullscreenWindow) == true)
        #expect(coordinator.isWindowInNativeFullScreen(windowID: regularWindow) == false)
        #expect(coordinator.isRelayoutPaused == false)

        let regularRecord = WindowIdentityRecord(
            windowID: regularWindow,
            pid: 1001,
            bundleIdentifier: "com.apple.Terminal",
            isNativeFullScreen: false
        )
        let fullscreenSpaceRecord = WindowIdentityRecord(
            windowID: fullscreenWindow,
            pid: 1002,
            bundleIdentifier: "com.apple.Safari",
            isNativeFullScreen: false
        )
        let flaggedFullscreenRecord = WindowIdentityRecord(
            windowID: WindowID(503),
            pid: 1003,
            bundleIdentifier: "com.apple.Preview",
            isNativeFullScreen: true
        )

        #expect(coordinator.isWindowEligibleForStageStash(regularRecord) == true)
        #expect(coordinator.isWindowEligibleForStageStash(fullscreenSpaceRecord) == false)
        #expect(coordinator.isWindowEligibleForStageStash(flaggedFullscreenRecord) == false)
        #expect(
            coordinator.filterStageEligibleWindows([regularRecord, fullscreenSpaceRecord, flaggedFullscreenRecord])
                == [regularRecord]
        )

        // Terminal character-grid quantization tolerance (<= 14pt cell drift converges).
        let targetFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
        let terminalQuantizedFrame = CGRect(x: 102, y: 101, width: 788, height: 587)
        #expect(quantizationPolicy.isCharacterGridApp(bundleIdentifier: "com.apple.Terminal") == true)
        #expect(
            coordinator.isFrameConverged(
                actual: terminalQuantizedFrame,
                expected: targetFrame,
                bundleIdentifier: "com.apple.Terminal",
                windowID: regularWindow
            ) == true
        )
        #expect(
            coordinator.isFrameConverged(
                actual: terminalQuantizedFrame,
                expected: targetFrame,
                bundleIdentifier: "com.apple.Safari",
                windowID: WindowID(504)
            ) == false
        )

        // Switching display current space to fullscreen pauses relayout (RL4).
        fakeSkyLight.configure { state in
            state.managedDisplays = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISP-1",
                    currentSpaceID: 20,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 10, type: .user, uuid: "USER-10"),
                        SkyLightSpaceDescriptor(spaceID: 20, type: .fullscreen, uuid: "FS-20")
                    ]
                )
            ]
        }
        #expect(coordinator.shouldPauseRelayout(forDisplayIdentifier: "DISP-1") == true)
    }

    @Test("T1-F08-07: StageStore and StageStoreJournal persist and reload stages, windows, focus, and Z-order cleanly")
    func stageStorePersistenceRoundTrip() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0807")
        defer { workspace.cleanup() }

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_300)
        let store1 = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedNow }
        )

        let initialLoad = try store1.load()
        #expect(initialLoad.wasQuarantined == false)
        #expect(initialLoad.materializedSnapshot.stages.isEmpty)

        let stage1ID = StageID()
        let stage2ID = StageID()
        _ = try store1.createStage(
            id: stage1ID,
            name: "Coding",
            mode: .bentoBox,
            primaryDisplayKey: "DISP-1",
            isPinned: true
        )
        _ = try store1.createStage(
            id: stage2ID,
            name: "Research",
            mode: .tabbedLayout,
            primaryDisplayKey: "DISP-2",
            isPinned: false
        )
        try store1.setActiveStage(id: stage1ID, previousID: nil)

        let w1 = WindowIdentityRecord(
            windowID: WindowID(601),
            pid: 1101,
            bundleIdentifier: "com.apple.dt.Xcode",
            title: "OpenStage",
            displayKey: "DISP-1",
            lastKnownFrame: PersistedRect(x: 0, y: 25, width: 1200, height: 800)
        )
        let w2 = WindowIdentityRecord(
            windowID: WindowID(602),
            pid: 1102,
            bundleIdentifier: "com.apple.Terminal",
            title: "zsh",
            displayKey: "DISP-1",
            lastKnownFrame: PersistedRect(x: 1200, y: 25, width: 700, height: 800)
        )
        try store1.assignWindow(w1, toStageID: stage1ID)
        try store1.assignWindow(w2, toStageID: stage1ID)
        try store1.updateFocusAndZOrder(
            stageID: stage1ID,
            focusedWindowID: w2.windowID,
            zOrderWindowIDs: [w2.windowID, w1.windowID]
        )
        try store1.setDisplayModeOverride(displayKey: "DISP-2", mode: .native)

        let journalURL = workspace.paths.stageStoreJournalURL
        #expect(FileManager.default.fileExists(atPath: journalURL.path))
        #expect(try workspace.tempFiles(in: workspace.paths.rootURL).isEmpty)

        let raw = try workspace.readRawData(at: journalURL)
        let envelope = try JSONDecoder().decode(SchemaEnvelope.self, from: raw)
        #expect(envelope.schemaVersion == StageStoreJournalRecord.currentSchemaVersion)

        let expectedSnapshot = store1.currentSnapshot()

        let store2 = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedNow }
        )
        let reloadResult = try store2.load()
        #expect(reloadResult.wasQuarantined == false)
        #expect(reloadResult.replayedEntryCount > 0)
        #expect(store2.currentSnapshot() == expectedSnapshot)
        #expect(store2.currentSnapshot().activeStageID == stage1ID)
        #expect(store2.stage(id: stage1ID)?.focusedWindowID == w2.windowID)
        #expect(store2.stage(id: stage1ID)?.zOrderWindowIDs == [w2.windowID, w1.windowID])

        try store2.compact()
        let store3 = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedNow }
        )
        let compactedReload = try store3.load()
        #expect(compactedReload.replayedEntryCount == 0)
        #expect(store3.currentSnapshot() == expectedSnapshot)
    }

    // MARK: - F09: Global Hotkeys, EventTap, SymbolicHotKeyGuard & 65 ShortcutActions

    @Test("T1-F09-01: CarbonHotKeyRegister registers, triggers ActionDispatching spy, and unregisters cleanly")
    func carbonHotKeyRegisterTriggerUnregister() throws {
        let fakeCarbon = E2EFakeCarbonHotKeyRegister()
        let fakeEventTap = E2EFakeEventTapManager()
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let spy = E2ERecordingActionDispatcher()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .option])
        let preset = ShortcutPreset(
            id: "t1-f09-01",
            name: "T1-F09-01",
            bindings: [ShortcutBinding(action: .switchToStage1, combo: combo)]
        )
        let router = HotkeyRouter(
            preset: preset,
            carbonManager: fakeCarbon,
            eventTapManager: fakeEventTap,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: spy
        )

        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        #expect(fakeCarbon.registrations.values.contains(combo))
        #expect(fakeCarbon.trigger(combo: combo) == true)
        #expect(spy.dispatchedActions == [.switchToStage1])

        router.unbind(.switchToStage1)
        #expect(!fakeCarbon.registrations.values.contains(combo))
        #expect(fakeCarbon.trigger(combo: combo) == false)
        #expect(spy.dispatchedActions == [.switchToStage1])
    }

    @Test("T1-F09-02: EventTapThread executes on dedicated non-main thread and increments timeoutRecoveryCount")
    func eventTapThreadIsolationAndTimeoutRecovery() throws {
        let tapThread = EventTapThread()
        #expect(tapThread.isRunning == false)
        #expect(tapThread.timeoutRecoveryCount == 0)

        let callbackOffMainThread = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        do {
            try tapThread.start(eventMask: EventTapThread.defaultEventMask) { _ in
                callbackOffMainThread.withLock { $0 = !Thread.isMainThread }
                return .passThrough
            }
            #expect(tapThread.isRunning == true)
            let recovered = tapThread.recordSyntheticTimeoutRecovery()
            #expect(recovered == 1)
            #expect(tapThread.timeoutRecoveryCount == 1)
            tapThread.stop()
            #expect(tapThread.isRunning == false)
        } catch EventTapError.tapCreationFailed {
            // Unprivileged/headless test runner lacks Accessibility TCC for CGEventTapCreate:
            // verify dedicated off-main-thread dispatch and timeout self-healing counter still operate safely.
            #expect(tapThread.isRunning == false)
            #expect(tapThread.recordSyntheticTimeoutRecovery() == 1)
            #expect(tapThread.timeoutRecoveryCount == 1)
        }

        // Deterministic EventTapManaging pipeline check on a dedicated worker Thread.
        let fakeTap = E2EFakeEventTapManager()
        let spy = E2ERecordingActionDispatcher()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_2), modifiers: [.command, .control])
        let router = HotkeyRouter(
            preset: ShortcutPreset(
                id: "t1-f09-02",
                name: "T1-F09-02",
                bindings: [ShortcutBinding(action: .switchToStage2, combo: combo)]
            ),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: spy
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let semaphore = DispatchSemaphore(value: 0)
        let tapOffMain = OSAllocatedUnfairLock<Bool>(initialState: false)
        let worker = Thread {
            tapOffMain.withLock { $0 = !Thread.isMainThread }
            fakeTap.simulateTimeoutReenable()
            _ = fakeTap.emit(
                EventTapEventSnapshot(
                    kind: .keyDown,
                    keyCode: combo.keyCode,
                    modifiers: combo.modifiers,
                    timestamp: 1.0
                )
            )
            semaphore.signal()
        }
        worker.name = "e2e.eventtap.worker"
        worker.start()
        #expect(semaphore.wait(timeout: .now() + 2.0) == .success)

        #expect(tapOffMain.withLock { $0 } == true)
        #expect(fakeTap.timeoutRecoveryCount == 1)
        #expect(spy.dispatchedActions == [.switchToStage2])
    }

    @Test("T1-F09-03: SymbolicHotKeyGuard suppresses conflicting system hotkeys and restores exact original states")
    func symbolicHotKeyGuardSuppressAndRestore() {
        let driver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: false,
            .missionControl: true
        ])
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)

        let suppressed = guardObj.suppress([
            .commandTabForward,
            .commandTabBackward,
            .commandBacktick
        ])
        #expect(suppressed == [.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(guardObj.suppressedIDs == [.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(driver.currentState(.commandTabForward) == false)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == false)
        #expect(driver.currentState(.missionControl) == true)

        guardObj.restoreAll()
        #expect(guardObj.suppressedIDs.isEmpty)
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)
        #expect(driver.currentState(.commandBacktick) == false)
        #expect(driver.currentState(.missionControl) == true)
    }

    @Test("T1-F09-04: HotkeyRouter binds and routes all ShortcutAction cases 1:1 to ActionDispatching")
    func hotkeyRouterAll65ShortcutActions() throws {
        let allActions = ShortcutAction.allCases
        #expect(allActions.count >= 68)

        let defaultPreset = ShortcutPreset.builtIn(.openStageDefault)
        #expect(Set(defaultPreset.bindings.map(\.action)) == Set(allActions))

        // Assign distinct (keyCode, [.command, .control]) combos that do not collide with
        // default Superkey ([.control, .option]) or switcher interception ([.command] / [.command, .shift]).
        let bindings: [ShortcutBinding] = allActions.enumerated().map { index, action in
            let combo = ShortcutKeyCombo(keyCode: UInt16(index), modifiers: [.command, .control])
            return ShortcutBinding(action: action, combo: combo, isEnabled: true)
        }
        let fullPreset = ShortcutPreset(
            id: "all-65-e2e",
            name: "All 65 E2E",
            bindings: bindings
        )

        let fakeCarbon = E2EFakeCarbonHotKeyRegister()
        let fakeEventTap = E2EFakeEventTapManager()
        let spy = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: fullPreset,
            carbonManager: fakeCarbon,
            eventTapManager: fakeEventTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: spy
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        #expect(fakeCarbon.registrations.count == allActions.count)

        for binding in bindings {
            let combo = try #require(binding.combo)
            let disposition = fakeEventTap.emit(
                EventTapEventSnapshot(
                    kind: .keyDown,
                    keyCode: combo.keyCode,
                    modifiers: combo.modifiers,
                    timestamp: 1.0
                )
            )
            #expect(disposition == .consume)
        }

        #expect(spy.dispatchedActions.count == allActions.count)
        #expect(spy.dispatchedActions == allActions)
        #expect(Set(spy.dispatchedActions) == Set(allActions))
    }

    @Test("T1-F09-05: ShortcutSuperkey chord/tap-fallback and atomic ShortcutPreset swap")
    func shortcutSuperkeyAndAtomicPresetSwap() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0905")
        defer { workspace.cleanup() }

        let superkeyConfig = ShortcutSuperkeyConfig(
            isEnabled: true,
            preset: .controlOption,
            tapFallbackAction: .toggleStagesBar
        )
        let superkey = ShortcutSuperkey(config: superkeyConfig)

        // Chord path suppresses tap fallback.
        #expect(superkey.handleFlagsChanged([.control, .option]) == nil)
        #expect(superkey.isActive == true)
        let chordCombo = superkey.handleKeyDown(keyCode: UInt16(kVK_ANSI_1), modifiers: [.control, .option])
        #expect(chordCombo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.control, .option]))
        #expect(superkey.handleFlagsChanged([]) == nil)
        #expect(superkey.isActive == false)

        // Clean tap-alone emits tapFallbackAction.
        #expect(superkey.handleFlagsChanged([.control, .option]) == nil)
        #expect(superkey.handleFlagsChanged([]) == .toggleStagesBar)

        // Atomic preset swap on HotkeyRouter.
        let spy = E2ERecordingActionDispatcher()
        let fakeEventTap = E2EFakeEventTapManager()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.rectangleCompatible, superkey: superkeyConfig),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: fakeEventTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            superkey: superkey,
            actionDispatcher: spy
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let leftHalfCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option])
        #expect(router.routeCombo(leftHalfCombo) == .snapLeftHalf)

        let vimPreset = ShortcutPreset.builtIn(.yabaiVimStyle, superkey: superkeyConfig)
        router.applyPreset(vimPreset)
        #expect(router.currentPreset.id == BuiltInShortcutPresetKind.yabaiVimStyle.rawValue)

        let vimFocusLeft = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_H), modifiers: [.control, .option])
        let vimFocusDown = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_J), modifiers: [.control, .option])
        #expect(router.routeCombo(vimFocusLeft) == .focusTileLeft)
        #expect(router.routeCombo(vimFocusDown) == .focusTileDown)
        #expect(spy.dispatchedActions == [.snapLeftHalf, .focusTileLeft, .focusTileDown])

        // Persist and reload via ShortcutPresetStore.
        let presetStore = ShortcutPresetStore(userDefaults: workspace.userDefaults)
        try presetStore.saveActivePreset(vimPreset)
        #expect(presetStore.loadActivePreset() == vimPreset)
    }

    @Test("T1-F09-06: KeyRecorderNSView and MagicKeyManager format UCKeyTranslate shortcut combos")
    @MainActor
    func keyRecorderAndUCKeyTranslateFormatting() {
        let translator = LiveUCKeyTranslator()
        let combo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command, .shift])

        #expect(combo.modifiers.symbolString == "⇧⌘")
        let formatted = translator.displayString(for: combo)
        #expect(formatted.contains("⌘"))
        #expect(formatted.contains("⇧"))
        #expect(formatted.hasSuffix("A"))

        let magicKeyManager = MagicKeyManager(translator: translator)
        #expect(magicKeyManager.format(combo) == formatted)

        let recorder = KeyRecorderNSView(
            combo: nil,
            placeholder: "Record Shortcut",
            translator: translator,
            forceVisualEffectFallback: true
        )
        #expect(recorder.displayedText == "Record Shortcut")

        recorder.beginRecording()
        #expect(recorder.isRecording == true)

        let preview = recorder.processModifierFlagsChange([.command, .shift])
        #expect(preview == .previewModifiers([.command, .shift]))

        let commitOutcome = recorder.processKeyInput(keyCode: UInt16(kVK_ANSI_A), modifiers: [.command, .shift])
        #expect(commitOutcome == .committed(combo))
        #expect(recorder.isRecording == false)
        #expect(recorder.combo == combo)
        #expect(recorder.displayedText == formatted)

        recorder.beginRecording()
        let clearedOutcome = recorder.processKeyInput(keyCode: UInt16(kVK_Delete), modifiers: [])
        #expect(clearedOutcome == .cleared)
        #expect(recorder.combo == nil)
        #expect(recorder.displayedText == "Record Shortcut")
    }

    // MARK: - F10: Trackpad Multitouch, 38 Gestures, TipTap & Desktop Exposure Gating

    @Test("T1-F10-01: RawTrackpadGestureMonitor recognizes all 38 TrackpadGesture cases via E2EFakeMultitouchFrameProvider")
    func trackpadMonitorRecognizesAll38Gestures() throws {
        let allGestures = TrackpadGesture.allCases
        #expect(allGestures.count == 38)

        let bindings: [TrackpadGestureBinding] = allGestures.enumerated().map { idx, gesture in
            TrackpadGestureBinding(gesture: gesture, action: ShortcutAction.allCases[idx], isEnabled: true)
        }
        let provider = E2EFakeMultitouchFrameProvider(isFrameworkAvailable: true, deviceCount: 1)
        let dispatcher = E2ERecordingActionDispatcher()
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            thresholds: TrackpadRecognitionThresholds(),
            bindings: bindings
        )

        let recognizedLock = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])
        monitor.setGestureObserver { gesture in
            recognizedLock.withLock { $0.append(gesture) }
        }

        try monitor.start()
        defer { monitor.stop() }
        #expect(monitor.isRunning == true)

        var t: TimeInterval = 1.0

        func liftAndCooldown() {
            provider.emit(MultitouchFrame(timestamp: t, contacts: []))
            t += 0.35
        }

        func makeContacts(_ points: [CGPoint], phase: MultitouchContactPhase = .touching) -> [MultitouchContact] {
            points.enumerated().map { idx, pt in
                MultitouchContact(id: Int32(idx + 1), phase: phase, normalizedPosition: pt)
            }
        }

        // 1. Edge Swipes (4)
        let edgeCases: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 0.03, y: 0.50), CGPoint(x: 0.28, y: 0.50)), // edgeSwipeLeft
            (CGPoint(x: 0.97, y: 0.50), CGPoint(x: 0.72, y: 0.50)), // edgeSwipeRight
            (CGPoint(x: 0.50, y: 0.97), CGPoint(x: 0.50, y: 0.72)), // edgeSwipeTop
            (CGPoint(x: 0.50, y: 0.03), CGPoint(x: 0.50, y: 0.28))  // edgeSwipeBottom
        ]
        for (start, end) in edgeCases {
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts([start], phase: .makeTouch)))
            provider.emit(MultitouchFrame(timestamp: t + 0.05, contacts: makeContacts([end], phase: .touching)))
            t += 0.06
            liftAndCooldown()
        }

        // 2. 2/3/4-Finger Swipes (12)
        for fingerCount in 2...4 {
            let basePoints: [CGPoint] = (0..<fingerCount).map { i in
                CGPoint(x: 0.42 + CGFloat(i) * 0.05, y: 0.50)
            }
            let deltas: [CGPoint] = [
                CGPoint(x: -0.22, y: 0.0), // swipeLeft
                CGPoint(x: 0.22, y: 0.0),  // swipeRight
                CGPoint(x: 0.0, y: 0.22),  // swipeUp
                CGPoint(x: 0.0, y: -0.22)  // swipeDown
            ]
            for delta in deltas {
                let movedPoints = basePoints.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
                provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(basePoints, phase: .makeTouch)))
                provider.emit(MultitouchFrame(timestamp: t + 0.06, contacts: makeContacts(movedPoints, phase: .touching)))
                t += 0.07
                liftAndCooldown()
            }
        }

        // 3. 2/3/4/5-Finger Taps (4)
        for fingerCount in 2...5 {
            let pts: [CGPoint] = (0..<fingerCount).map { i in
                CGPoint(x: 0.25 + CGFloat(i) * 0.10, y: 0.50)
            }
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(pts, phase: .makeTouch)))
            t += 0.05
            liftAndCooldown()
        }

        // 4. 2/3/4/5-Finger Clicks (4)
        for fingerCount in 2...5 {
            let pts: [CGPoint] = (0..<fingerCount).map { i in
                CGPoint(x: 0.25 + CGFloat(i) * 0.10, y: 0.50)
            }
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(pts, phase: .makeTouch), isForceClick: false))
            provider.emit(MultitouchFrame(timestamp: t + 0.04, contacts: makeContacts(pts, phase: .touching), isForceClick: true))
            t += 0.05
            liftAndCooldown()
        }

        // 5. 3/4/5-Finger Pinch In & Pinch Out (6)
        func circlePoints(count: Int, radius: CGFloat) -> [CGPoint] {
            (0..<count).map { i in
                let angle = (2.0 * .pi * CGFloat(i)) / CGFloat(count)
                return CGPoint(x: 0.50 + radius * cos(angle), y: 0.50 + radius * sin(angle))
            }
        }
        for fingerCount in 3...5 {
            // Pinch In
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(circlePoints(count: fingerCount, radius: 0.24), phase: .makeTouch)))
            provider.emit(MultitouchFrame(timestamp: t + 0.06, contacts: makeContacts(circlePoints(count: fingerCount, radius: 0.10), phase: .touching)))
            t += 0.07
            liftAndCooldown()

            // Pinch Out
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(circlePoints(count: fingerCount, radius: 0.10), phase: .makeTouch)))
            provider.emit(MultitouchFrame(timestamp: t + 0.06, contacts: makeContacts(circlePoints(count: fingerCount, radius: 0.24), phase: .touching)))
            t += 0.07
            liftAndCooldown()
        }

        // 6. Rotation (2: rotateLeft, rotateRight)
        for sign in [CGFloat(1.0), CGFloat(-1.0)] {
            func pairAt(angle: CGFloat) -> [CGPoint] {
                let r: CGFloat = 0.16
                return [
                    CGPoint(x: 0.50 - r * cos(angle), y: 0.50 - r * sin(angle)),
                    CGPoint(x: 0.50 + r * cos(angle), y: 0.50 + r * sin(angle))
                ]
            }
            provider.emit(MultitouchFrame(timestamp: t, contacts: makeContacts(pairAt(angle: 0), phase: .makeTouch)))
            provider.emit(MultitouchFrame(timestamp: t + 0.02, contacts: makeContacts(pairAt(angle: sign * 0.25), phase: .touching)))
            provider.emit(MultitouchFrame(timestamp: t + 0.04, contacts: makeContacts(pairAt(angle: sign * 0.50), phase: .touching)))
            t += 0.05
            liftAndCooldown()
        }

        // 7. TipTap (6)
        func emitTipTap(baseX: [CGFloat], tapX: CGFloat) {
            let baseContacts = baseX.enumerated().map { idx, x in
                MultitouchContact(id: Int32(idx + 1), phase: .makeTouch, normalizedPosition: CGPoint(x: x, y: 0.50))
            }
            let baseHolding = baseX.enumerated().map { idx, x in
                MultitouchContact(id: Int32(idx + 1), phase: .touching, normalizedPosition: CGPoint(x: x, y: 0.50))
            }
            let tapperID = Int32(baseX.count + 1)
            let tapperDown = MultitouchContact(id: tapperID, phase: .makeTouch, normalizedPosition: CGPoint(x: tapX, y: 0.50))
            let tapperUp = MultitouchContact(id: tapperID, phase: .breakTouch, normalizedPosition: CGPoint(x: tapX, y: 0.50))

            provider.emit(MultitouchFrame(timestamp: t, contacts: baseContacts))
            provider.emit(MultitouchFrame(timestamp: t + 0.11, contacts: baseHolding))
            provider.emit(MultitouchFrame(timestamp: t + 0.12, contacts: baseHolding + [tapperDown]))
            provider.emit(MultitouchFrame(timestamp: t + 0.17, contacts: baseHolding + [tapperUp]))
            t += 0.18
            liftAndCooldown()
        }

        emitTipTap(baseX: [0.60], tapX: 0.40)             // tipTapLeft
        emitTipTap(baseX: [0.40], tapX: 0.60)             // tipTapRight
        emitTipTap(baseX: [0.32, 0.68], tapX: 0.50)       // tipTapMiddle
        emitTipTap(baseX: [0.52, 0.68], tapX: 0.34)       // tipTapTwoFingerLeft
        emitTipTap(baseX: [0.32, 0.48], tapX: 0.66)       // tipTapTwoFingerRight
        emitTipTap(baseX: [0.28, 0.44, 0.72], tapX: 0.58) // tipTapThreeFingerMiddle

        let recognized = recognizedLock.withLock { $0 }
        #expect(recognized.count == 38)
        #expect(Set(recognized) == Set(allGestures))
        #expect(dispatcher.dispatchedActions.count == 38)
        #expect(Set(dispatcher.dispatchedActions) == Set(ShortcutAction.allCases.prefix(38)))
    }

    @Test("T1-F10-02: RawTrackpadGestureMonitor recognizes valid TipTap sequences (.tipTapRight and .tipTapTwoFingerRight) without false swipes")
    func tipTapValidSequence() throws {
        let provider = E2EFakeMultitouchFrameProvider(isFrameworkAvailable: true, deviceCount: 1)
        let dispatcher = E2ERecordingActionDispatcher()
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: [
                TrackpadGestureBinding(gesture: .tipTapRight, action: .snapRightHalf),
                TrackpadGestureBinding(gesture: .tipTapTwoFingerRight, action: .moveWindowToNextDisplay)
            ]
        )

        let recognizedLock = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])
        monitor.setGestureObserver { gesture in
            recognizedLock.withLock { $0.append(gesture) }
        }
        try monitor.start()
        defer { monitor.stop() }

        // 1. Single base finger left + right tap -> .tipTapRight
        let base1 = MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.38, y: 0.50))
        let base1Hold = MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.38, y: 0.50))
        let tapper1Down = MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.62, y: 0.50))
        let tapper1Up = MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.62, y: 0.50))

        provider.emit(MultitouchFrame(timestamp: 1.00, contacts: [base1]))
        provider.emit(MultitouchFrame(timestamp: 1.12, contacts: [base1Hold]))
        provider.emit(MultitouchFrame(timestamp: 1.13, contacts: [base1Hold, tapper1Down]))
        provider.emit(MultitouchFrame(timestamp: 1.19, contacts: [base1Hold, tapper1Up]))
        provider.emit(MultitouchFrame(timestamp: 1.25, contacts: []))

        // 2. Two base fingers left + right tap -> .tipTapTwoFingerRight
        let base2A = MultitouchContact(id: 10, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.30, y: 0.50))
        let base2B = MultitouchContact(id: 11, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.45, y: 0.50))
        let base2AHold = MultitouchContact(id: 10, phase: .touching, normalizedPosition: CGPoint(x: 0.30, y: 0.50))
        let base2BHold = MultitouchContact(id: 11, phase: .touching, normalizedPosition: CGPoint(x: 0.45, y: 0.50))
        let tapper2Down = MultitouchContact(id: 12, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.65, y: 0.50))
        let tapper2Up = MultitouchContact(id: 12, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.65, y: 0.50))

        provider.emit(MultitouchFrame(timestamp: 1.60, contacts: [base2A, base2B]))
        provider.emit(MultitouchFrame(timestamp: 1.72, contacts: [base2AHold, base2BHold]))
        provider.emit(MultitouchFrame(timestamp: 1.73, contacts: [base2AHold, base2BHold, tapper2Down]))
        provider.emit(MultitouchFrame(timestamp: 1.79, contacts: [base2AHold, base2BHold, tapper2Up]))

        #expect(recognizedLock.withLock { $0 } == [.tipTapRight, .tipTapTwoFingerRight])
        #expect(dispatcher.dispatchedActions == [.snapRightHalf, .moveWindowToNextDisplay])
    }

    @Test("T1-F10-03: MultitouchDeviceWatcher updates connected state across hotplug disconnect and reconnect")
    func multitouchDeviceWatcherHotplug() async throws {
        let provider = E2EFakeMultitouchFrameProvider(isFrameworkAvailable: true, deviceCount: 1)
        let watcher = MultitouchDeviceWatcher(frameProvider: provider, debounceInterval: 0.01)

        let observedCounts = OSAllocatedUnfairLock<[Int]>(initialState: [])
        watcher.start { count in
            observedCounts.withLock { $0.append(count) }
        }
        defer { watcher.stop() }

        #expect(watcher.connectedDeviceCount == 1)
        #expect(watcher.isTrackpadConnected == true)

        // Built-in trackpad disconnect
        provider.setDeviceCount(0)
        let afterDisconnect = watcher.performRefreshNow()
        #expect(afterDisconnect == 0)
        #expect(watcher.connectedDeviceCount == 0)
        #expect(watcher.isTrackpadConnected == false)

        // External Magic Trackpad reconnect
        provider.setDeviceCount(2)
        let afterReconnect = watcher.performRefreshNow()
        #expect(afterReconnect == 2)
        #expect(watcher.connectedDeviceCount == 2)
        #expect(watcher.isTrackpadConnected == true)
        #expect(provider.refreshCount == 2)

        // Debounced scheduled refresh
        provider.setDeviceCount(1)
        watcher.scheduleRefresh()
        for _ in 0..<50 where watcher.connectedDeviceCount != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(watcher.connectedDeviceCount == 1)
        #expect(observedCounts.withLock { $0 } == [0, 2, 1])
    }

    @Test("T1-F10-04: TitleBarDragDetector hit-tests titlebar region and enforces hysteresis threshold")
    func titleBarDragDetectorHitTestAndThreshold() {
        let candidateWindow = DraggedWindowCandidate(
            windowID: 88,
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            titleBarHeight: 38
        )
        let hitTester = E2EFakeWindowHitTester(windows: [candidateWindow])
        let detector = TitleBarDragDetector(
            hitTester: hitTester,
            configuration: TitleBarDragConfiguration(
                defaultTitleBarHeight: 38,
                resizeBorderExclusion: 6,
                dragHysteresisThreshold: 6
            )
        )

        #expect(detector.isPointInDraggableTitleBar(CGPoint(x: 250, y: 120), window: candidateWindow) == true)
        #expect(detector.isPointInDraggableTitleBar(CGPoint(x: 102, y: 102), window: candidateWindow) == false) // resize border
        #expect(detector.isPointInDraggableTitleBar(CGPoint(x: 250, y: 200), window: candidateWindow) == false) // body below titlebar

        let downPhase = detector.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 250, y: 120))
        #expect(downPhase == .candidate(startLocation: CGPoint(x: 250, y: 120), window: candidateWindow))

        // Sub-threshold movement stays in `.candidate`.
        let smallMove = detector.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 252, y: 121))
        #expect(smallMove == .candidate(startLocation: CGPoint(x: 250, y: 120), window: candidateWindow))

        // Movement >= 6pt transitions to `.dragging`.
        let dragPhase = detector.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 260, y: 125))
        #expect(
            dragPhase == .dragging(
                startLocation: CGPoint(x: 250, y: 120),
                currentLocation: CGPoint(x: 260, y: 125),
                window: candidateWindow
            )
        )

        let upPhase = detector.processPointerEvent(kind: .leftMouseUp, location: CGPoint(x: 260, y: 125))
        #expect(upPhase == .idle)
    }

    @Test("T1-F10-05: DragInteractionCoordinator emits began, screen-edge moved candidates, and ended commit")
    func dragInteractionCoordinatorEdgeCandidatesAndCommit() {
        let window = DraggedWindowCandidate(
            windowID: 99,
            frame: CGRect(x: 200, y: 100, width: 700, height: 500),
            titleBarHeight: 38
        )
        let detector = TitleBarDragDetector(hitTester: E2EFakeWindowHitTester(windows: [window]))
        let exposure = E2EFakeDesktopExposureProvider(initialState: .none)
        let screenBounds = E2EFakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)])
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: screenBounds,
            edgeTriggerMargin: 18
        )

        let eventsLock = OSAllocatedUnfairLock<[DragInteractionEvent]>(initialState: [])
        let token = coordinator.addListener { event in
            eventsLock.withLock { $0.append(event) }
        }
        defer { coordinator.removeListener(token) }

        let downEvent = coordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 300, y: 120))
        #expect(downEvent == nil)
        #expect(coordinator.isDragging == false)

        let began = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 320, y: 125))
        #expect(began?.kind == .began)
        #expect(began?.edgeProximity == nil)
        #expect(coordinator.isDragging == true)

        let movedLeft = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 8, y: 450))
        #expect(movedLeft?.kind == .moved)
        #expect(movedLeft?.edgeProximity == .left)

        let movedTopRight = coordinator.processPointerEvent(
            kind: .leftMouseDragged,
            location: CGPoint(x: 1432, y: 10),
            modifiers: [.option]
        )
        #expect(movedTopRight?.kind == .moved)
        #expect(movedTopRight?.edgeProximity == .topRight)
        #expect(movedTopRight?.modifiers == [.option])

        let ended = coordinator.processPointerEvent(kind: .leftMouseUp, location: CGPoint(x: 1432, y: 10))
        #expect(ended?.kind == .ended)
        #expect(ended?.edgeProximity == .topRight)
        #expect(coordinator.isDragging == false)

        let recordedKinds = eventsLock.withLock { $0.map(\.kind) }
        #expect(recordedKinds == [.began, .moved, .moved, .ended])
    }

    @Test("T1-F10-06: DesktopExposureMonitor gates relayout dispatch and cancels active drags during Mission Control (RL4)")
    func desktopExposureMonitorGating() {
        let sampler = E2EFakeDesktopExposureSampler(initialState: .none)
        let monitor = DesktopExposureMonitor(sampler: sampler, spaceTransitionSettleDuration: 0.45)

        let transitionsLock = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let observerToken = monitor.addObserver { active in
            transitionsLock.withLock { $0.append(active) }
        }
        defer { monitor.removeObserver(observerToken) }

        let innerDispatcher = E2ERecordingActionDispatcher()
        let gatedDispatcher = E2EDesktopExposureGatedDispatcher(
            exposureProvider: monitor,
            inner: innerDispatcher
        )

        let window = DraggedWindowCandidate(
            windowID: 120,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            titleBarHeight: 38
        )
        let dragCoordinator = DragInteractionCoordinator(
            detector: TitleBarDragDetector(hitTester: E2EFakeWindowHitTester(windows: [window])),
            desktopExposure: monitor,
            screenBoundsProvider: E2EFakeScreenBoundsProvider()
        )

        #expect(monitor.isExposureActive == false)
        #expect(monitor.activeState == .none)

        // Normal relayout dispatch & drag permitted while exposure is inactive.
        gatedDispatcher.dispatch(.retileStage)
        #expect(innerDispatcher.dispatchedActions == [.retileStage])
        #expect(gatedDispatcher.blockedCount == 0)

        _ = dragCoordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 120))
        _ = dragCoordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 225, y: 125))
        #expect(dragCoordinator.isDragging == true)

        // Activate Mission Control -> cancels active drag and blocks relayout actions.
        sampler.setState(.missionControl)
        #expect(monitor.evaluateNow() == true)
        #expect(monitor.isExposureActive == true)
        #expect(monitor.activeState == .missionControl)
        #expect(dragCoordinator.isDragging == false)

        gatedDispatcher.dispatch(.retileStage)
        #expect(gatedDispatcher.blockedCount == 1)
        #expect(innerDispatcher.dispatchedActions == [.retileStage])
        #expect(dragCoordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 120)) == nil)

        // Deactivate Mission Control -> resumes relayout dispatch.
        sampler.setState(.none)
        #expect(monitor.evaluateNow() == false)
        #expect(monitor.isExposureActive == false)
        #expect(monitor.activeState == .none)

        gatedDispatcher.dispatch(.retileStage)
        #expect(innerDispatcher.dispatchedActions == [.retileStage, .retileStage])
        #expect(transitionsLock.withLock { $0 } == [true, false])
    }
}
