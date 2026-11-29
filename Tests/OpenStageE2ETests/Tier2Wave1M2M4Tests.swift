import OpenStage
import OpenStagePersistence
import OpenStageSystem
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 2 Boundary & Negative Tests (Wave 1: M2-Base F08 & M4-Input F09–F10)")
struct Tier2Wave1M2M4Tests {

    // MARK: - F08: SkyLight Stash, Degradation, Watchdog Rescue, NativeSpace & StageStore (7 Tests, RL3 & RL4)

    @Test("T2-F08-01: Total SkyLight unavailability falls back to lowest degradation tier with zero freeze balance")
    func totalSkyLightUnavailabilityFallback() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0801")
        defer { workspace.cleanup() }

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .unavailable)
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let lockHub = E2EInMemoryFileLockHub()
        let journal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(hub: lockHub),
            ownerPID: 5001
        )
        let miniaturizer = E2EFakeWindowMiniaturizer()
        let stash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: journal,
            miniaturizer: miniaturizer,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        defer { stash.shutdownCleanly() }

        #expect(stash.activeDegradationMode == .miniaturizeHide)
        #expect(stash.lastDegradationReason == .skyLightUnavailable)

        let stageID = StageID()
        let requests = [
            StashWindowRequest(windowID: WindowID(101), pid: 7001, bundleIdentifier: "com.example.App", stageID: stageID),
            StashWindowRequest(windowID: WindowID(102), pid: 7001, bundleIdentifier: "com.example.App", stageID: stageID)
        ]

        let stashResult = try stash.stashWindows(requests)
        #expect(stashResult.methodUsed == .miniaturizeHide)
        #expect(stashResult.degradationReason == .skyLightUnavailable)
        #expect(stashResult.stashSpaceID == nil)
        #expect(stashResult.records.count == 2)
        #expect(miniaturizer.snapshot().miniaturizedWindows == [WindowID(101), WindowID(102)])

        let bridgeAfterStash = fakeBridge.snapshot()
        #expect(bridgeAfterStash.disableUpdateCount == 0)
        #expect(bridgeAfterStash.reenableUpdateCount == 0)
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(spaceBridge.currentFreezeDepth == 0)

        let restoreResult = try stash.restoreWindows([WindowID(101), WindowID(102)])
        #expect(Set(restoreResult.restoredWindowIDs) == [WindowID(101), WindowID(102)])
        #expect(restoreResult.failedWindowIDs.isEmpty)
        #expect(miniaturizer.snapshot().miniaturizedWindows.isEmpty)
        #expect(fakeBridge.snapshot().disableUpdateCount == 0)
        #expect(fakeBridge.snapshot().reenableUpdateCount == 0)
    }

    @Test("T2-F08-02: Stash and restore of empty window list is a no-op with zero space creations or freezes")
    func emptyWindowListStashAndRestoreNoOp() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0802")
        defer { workspace.cleanup() }

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full)
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let journal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 5002
        )
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal)

        let stashResult = try stash.stashWindows([])
        #expect(stashResult.records.isEmpty)
        #expect(stashResult.stashSpaceID == nil)

        let restoreResult = try stash.restoreWindows([])
        #expect(restoreResult.restoredWindowIDs.isEmpty)
        #expect(restoreResult.failedWindowIDs.isEmpty)

        let snapshot = fakeBridge.snapshot()
        #expect(snapshot.disableUpdateCount == 0)
        #expect(snapshot.reenableUpdateCount == 0)
        #expect(snapshot.privateSpaces.isEmpty)
        #expect(spaceBridge.ownedStashSpaceID == nil)
        #expect(journal.isLeaseHeld == false)
    }

    @Test("T2-F08-03: Watchdog skips rescue while primary E2EInMemoryFileLock lease is still held")
    func watchdogSkipsRescueWhilePrimaryLeaseHeld() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0803")
        defer { workspace.cleanup() }

        let lockHub = E2EInMemoryFileLockHub()
        let primaryLock = E2EInMemoryFileLock(hub: lockHub)
        let primaryJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: primaryLock,
            ownerPID: 5003,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        #expect(try primaryJournal.acquireLease() == true)
        defer { primaryJournal.releaseLease() }

        let stashed = [
            StashedWindowRecord(
                windowID: WindowID(201),
                pid: 8001,
                stashMethod: .privateSpace,
                stashSpaceID: 9000,
                originalSpaceID: 1,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                stashedAt: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            StashedWindowRecord(
                windowID: WindowID(202),
                pid: 8002,
                stashMethod: .privateSpace,
                stashSpaceID: 9000,
                originalSpaceID: 1,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                stashedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        ]
        try primaryJournal.recordStashedWindows(stashed, stashSpaceID: 9000, method: .privateSpace)

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full)
        fakeBridge.configure { state in
            state.privateSpaces.insert(9000)
            state.windowSpaces[WindowID(201)] = [9000]
            state.windowSpaces[WindowID(202)] = [9000]
        }

        let watchdogArgs = [
            "--watchdog",
            "--parent-pid", "5003",
            "--journal", workspace.paths.windowStashJournalURL.path,
            "--lock", workspace.paths.windowStashLockURL.path
        ]
        let parsed = try WatchdogCLIArguments.parse(watchdogArgs, defaultPaths: workspace.paths)
        let watchdogLock = E2EInMemoryFileLock(hub: lockHub)

        #expect(throws: WindowSpaceStashError.leaseAcquisitionFailed) {
            _ = try WatchdogEntryHandler.performRescue(
                config: parsed,
                skyLight: fakeBridge,
                fileLock: watchdogLock,
                durableFile: workspace.durableFile,
                waitForLock: false
            )
        }

        let exitCode = WatchdogEntryHandler.run(
            arguments: watchdogArgs,
            defaultPaths: workspace.paths,
            skyLight: fakeBridge,
            fileLockFactory: { _ in E2EInMemoryFileLock(hub: lockHub) },
            waitForLock: false
        )
        #expect(exitCode == 1)

        // Confirm windows remained untouched in stash space and journal entries are intact.
        let bridgeSnapshot = fakeBridge.snapshot()
        #expect(bridgeSnapshot.disableUpdateCount == 0)
        #expect(bridgeSnapshot.reenableUpdateCount == 0)
        #expect(bridgeSnapshot.windowSpaces[WindowID(201)] == [9000])
        #expect(bridgeSnapshot.windowSpaces[WindowID(202)] == [9000])
        #expect(try primaryJournal.pendingRescueEntries().count == 2)
    }

    @Test("T2-F08-04: Corrupt window-stash.journal.json on watchdog startup quarantines to .corrupt and exits cleanly")
    func corruptStashJournalQuarantinesOnWatchdogStartup() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0804")
        defer { workspace.cleanup() }

        let corruptBytes = Data("{corrupt_window_stash_journal".utf8)
        try workspace.writeRawData(corruptBytes, to: workspace.paths.windowStashJournalURL)

        let lockHub = E2EInMemoryFileLockHub()
        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full)
        let exitCode = WatchdogEntryHandler.run(
            arguments: [
                "--watchdog",
                "--journal", workspace.paths.windowStashJournalURL.path,
                "--lock", workspace.paths.windowStashLockURL.path
            ],
            defaultPaths: workspace.paths,
            skyLight: fakeBridge,
            fileLockFactory: { _ in E2EInMemoryFileLock(hub: lockHub) },
            waitForLock: false
        )

        #expect(exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.windowStashJournalURL.path) == false)

        let quarantined = try workspace.corruptFiles(
            in: workspace.paths.rootURL,
            matchingFileNamePrefix: workspace.paths.windowStashJournalURL.lastPathComponent
        )
        #expect(quarantined.count == 1)
        #expect(try workspace.readRawData(at: quarantined[0]) == corruptBytes)
        #expect(fakeBridge.snapshot().disableUpdateCount == 0)
        #expect(fakeBridge.snapshot().reenableUpdateCount == 0)
    }

    @Test("T2-F08-05: RL3 — Exception during batch freeze stash still calls CGSReenableUpdate (balanced freeze)")
    func batchFreezeExceptionStillReenablesCompositor() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0805")
        defer { workspace.cleanup() }

        let fakeBridge = E2EFakeSkyLightBridge(capabilities: .full)
        fakeBridge.configure { state in
            state.failSpaceMove = true
            state.failSetWindowAlpha = true
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeBridge)
        let journal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: E2EInMemoryFileLock(),
            ownerPID: 5005
        )
        // `miniaturizer: nil` forces `executeStashWithFallback` to throw after `failSpaceMove` and `failSetWindowAlpha`.
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal, miniaturizer: nil)
        defer { journal.releaseLease() }

        let requests = [
            StashWindowRequest(windowID: WindowID(301), pid: 9001, displayUUID: "DISPLAY-PRIMARY-UUID")
        ]

        #expect(throws: WindowSpaceStashError.allDegradationMethodsFailed(.alphaSetFailed)) {
            _ = try stash.stashWindows(requests)
        }

        let snapshot = fakeBridge.snapshot()
        #expect(snapshot.disableUpdateCount == 1)
        #expect(snapshot.reenableUpdateCount == 1)
        #expect(snapshot.disableUpdateCount == snapshot.reenableUpdateCount)
        #expect(snapshot.freezeHistory == ["disable", "reenable"])
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(spaceBridge.currentFreezeDepth == 0)
    }

    @Test("T2-F08-06: Corrupt stage-store.journal.json quarantines to .corrupt and initializes clean default StageStore")
    func corruptStageStoreQuarantinesAndInitializesDefault() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0806")
        defer { workspace.cleanup() }

        let corruptBytes = Data("{{corrupt_stage_store_payload".utf8)
        try workspace.writeRawData(corruptBytes, to: workspace.paths.stageStoreJournalURL)

        let store = StageStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let loadResult = try store.load()

        #expect(loadResult.wasQuarantined == true)
        let quarantineURL = try #require(loadResult.quarantineURL)
        #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
        #expect(try workspace.readRawData(at: quarantineURL) == corruptBytes)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.stageStoreJournalURL.path) == false)

        let snapshot = store.currentSnapshot()
        #expect(snapshot.stages.isEmpty)
        #expect(snapshot.activeStageID == nil)
        #expect(snapshot.previousStageID == nil)
        #expect(snapshot.displayModeOverrides.isEmpty)

        // Confirm store remains usable after recovery.
        let created = try store.createStage(name: "Recovered", mode: .bentoBox)
        #expect(store.stage(id: created.id)?.name == "Recovered")
    }

    @Test("T2-F08-07: Negative (-1) and overflow (1000 pt) terminal character-grid tolerance check")
    func terminalGridNegativeAndOverflowTolerance() {
        let clampedPolicy = TerminalGridQuantizationPolicy(
            standardOriginTolerance: -1,
            standardSizeTolerance: -1,
            gridOriginTolerance: -1,
            defaultGridCellSize: CGSize(width: -1, height: -1)
        )
        #expect(clampedPolicy.standardOriginTolerance == 0)
        #expect(clampedPolicy.standardSizeTolerance == 0)
        #expect(clampedPolicy.gridOriginTolerance == 0)
        #expect(clampedPolicy.defaultGridCellSize.width >= 1.0)
        #expect(clampedPolicy.defaultGridCellSize.height >= 1.0)

        let defaultPolicy = TerminalGridQuantizationPolicy()
        let spaceBridge = WindowSpaceBridge(bridge: E2EFakeSkyLightBridge(capabilities: .full))
        let coordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            quantizationPolicy: defaultPolicy,
            observer: E2EFakeNativeSpaceObserver()
        )

        let expected = CGRect(x: 100, y: 100, width: 800, height: 600)
        let negativeOneDeltaFrame = CGRect(x: 99, y: 99, width: 799, height: 599)
        let overflowSizeDeltaFrame = CGRect(x: 100, y: 100, width: 1800, height: 600)
        let overflowOriginDeltaFrame = CGRect(x: 1100, y: 100, width: 800, height: 600)

        // -1pt delta is within terminal grid quantization tolerance.
        #expect(
            defaultPolicy.framesMatchWithinTolerance(
                negativeOneDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal"
            ) == true
        )
        #expect(
            coordinator.isFrameConverged(
                actual: negativeOneDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal",
                windowID: WindowID(401)
            ) == true
        )

        // +1000pt overflow drift must be rejected as mismatched.
        #expect(
            defaultPolicy.framesMatchWithinTolerance(
                overflowSizeDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal"
            ) == false
        )
        #expect(
            defaultPolicy.framesMatchWithinTolerance(
                overflowOriginDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal"
            ) == false
        )
        #expect(
            coordinator.isFrameConverged(
                actual: overflowSizeDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal",
                windowID: WindowID(402)
            ) == false
        )
        #expect(
            coordinator.isFrameConverged(
                actual: overflowOriginDeltaFrame,
                expected: expected,
                bundleIdentifier: "com.apple.Terminal",
                windowID: WindowID(403)
            ) == false
        )
    }

    // MARK: - F09: Global Hotkeys, EventTap, SymbolicHotKeyGuard & 65 ShortcutActions (6 Tests)

    @Test("T2-F09-01: CGEventTapCreate failure fails gracefully without blocking, leaking Carbon, or leaving guards active")
    func eventTapStartFailureGracefulRollback() {
        let carbon = E2EFakeCarbonHotKeyRegister()
        let eventTap = E2EFakeEventTapManager()
        eventTap.setShouldFailOnStart(true)
        let symbolicDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let guardInstance = SymbolicHotKeyGuard(driver: symbolicDriver, observeAppTermination: false)
        let dispatcher = E2ERecordingActionDispatcher()

        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: eventTap,
            symbolicHotKeyGuard: guardInstance,
            actionDispatcher: dispatcher
        )

        #expect(throws: EventTapError.tapCreationFailed) {
            try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        }

        #expect(router.isStarted == false)
        #expect(router.isSwitcherInterceptionEnabled == false)
        #expect(eventTap.isRunning == false)
        #expect(carbon.registrations.isEmpty)
        #expect(carbon.unregisterAllCount >= 1)
        #expect(guardInstance.suppressedIDs.isEmpty)
        #expect(symbolicDriver.currentState(.commandTabForward) == true)
        #expect(symbolicDriver.currentState(.commandTabBackward) == true)
        #expect(symbolicDriver.currentState(.commandBacktick) == true)
    }

    @Test("T2-F09-02: SymbolicHotKeyGuard restores guarded hotkeys automatically on deinit without explicit restoreAll")
    func symbolicHotKeyGuardRestoresOnDeinit() {
        let driver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: false,
            .commandBacktick: true
        ])

        do {
            let scopedGuard = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
            let suppressed = scopedGuard.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
            #expect(suppressed == [.commandTabForward, .commandTabBackward, .commandBacktick])
            #expect(driver.currentState(.commandTabForward) == false)
            #expect(driver.currentState(.commandTabBackward) == false)
            #expect(driver.currentState(.commandBacktick) == false)
        }

        // Guard was deallocated without calling restoreAll(); exact original states must be restored.
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == true)
    }

    @Test("T2-F09-03: Duplicate and conflicting shortcut bindings resolve deterministically with single action dispatch")
    func duplicateShortcutBindingDeterministicResolution() {
        let dispatcher = E2ERecordingActionDispatcher()
        let emptyPreset = ShortcutPreset(
            id: "e2e-conflict",
            name: "Conflict Test",
            superkey: ShortcutSuperkeyConfig(isEnabled: false),
            bindings: []
        )
        let router = HotkeyRouter(
            preset: emptyPreset,
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: E2EFakeEventTapManager(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: dispatcher
        )

        let sharedCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .option])
        router.bind(sharedCombo, to: .switchToStage1)

        #expect(router.conflictingActions(for: sharedCombo, excluding: .switchToStage2) == [.switchToStage1])
        #expect(router.conflictDescription(for: sharedCombo, excluding: .switchToStage2) != nil)

        // Replace existing conflict with `.switchToStage2`.
        router.bind(sharedCombo, to: .switchToStage2, replaceExistingConflict: true)
        #expect(router.conflictingActions(for: sharedCombo, excluding: .switchToStage2).isEmpty)

        let routed = router.routeCombo(sharedCombo)
        #expect(routed == .switchToStage2)
        #expect(dispatcher.dispatchedActions == [.switchToStage2])

        // Applying a preset containing duplicate bindings for the same combo must still fire only once.
        dispatcher.clear()
        let duplicatePreset = ShortcutPreset(
            id: "e2e-dup-preset",
            name: "Duplicate Preset",
            superkey: ShortcutSuperkeyConfig(isEnabled: false),
            bindings: [
                ShortcutBinding(action: .nextStage, combo: sharedCombo),
                ShortcutBinding(action: .previousStage, combo: sharedCombo)
            ]
        )
        router.applyPreset(duplicatePreset)
        let dupRouted = router.routeCombo(sharedCombo)
        #expect(dupRouted == .previousStage)
        #expect(dispatcher.dispatchedActions == [.previousStage])
    }

    @Test("T2-F09-04: Unbound key and modifier-only key events are ignored cleanly with zero dispatched actions")
    func unboundAndModifierOnlyEventsIgnored() throws {
        let eventTap = E2EFakeEventTapManager()
        let dispatcher = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(
                .openStageDefault,
                superkey: ShortcutSuperkeyConfig(isEnabled: true, preset: .controlOption, tapFallbackAction: nil)
            ),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: eventTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            magicKeyManager: MagicKeyManager(
                configuration: MagicKeyConfiguration(
                    isEnabled: true,
                    superkeyModifiers: [.control, .option],
                    doubleTapModifiers: .command,
                    doubleTapAction: nil
                ),
                translator: E2EFakeKeyCodeTranslator()
            ),
            actionDispatcher: dispatcher
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let modDown = eventTap.emit(
            EventTapEventSnapshot(kind: .flagsChanged, keyCode: UInt16(kVK_Command), modifiers: [.command], timestamp: 1.0)
        )
        let modUp = eventTap.emit(
            EventTapEventSnapshot(kind: .flagsChanged, keyCode: UInt16(kVK_Command), modifiers: [], timestamp: 1.1)
        )
        let unboundDown = eventTap.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_F19), modifiers: [], timestamp: 1.2)
        )
        let unboundUp = eventTap.emit(
            EventTapEventSnapshot(kind: .keyUp, keyCode: UInt16(kVK_F19), modifiers: [], timestamp: 1.3)
        )

        #expect(modDown == .passThrough)
        #expect(modUp == .passThrough)
        #expect(unboundDown == .passThrough)
        #expect(unboundUp == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("T2-F09-05: Empty or corrupt ShortcutPreset and invalid keyCodes (UInt16.max / 9999) handled safely")
    @MainActor
    func emptyCorruptPresetAndInvalidKeyCodesSafe() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0905")
        defer { workspace.cleanup() }

        // 1. Live UCKeyTranslator handles out-of-range keyCodes without crashing UCKeyTranslate.
        let translator = LiveUCKeyTranslator()
        let maxLabel = translator.keyLabel(for: UInt16.max, modifiers: [.command])
        let outOfRangeLabel = translator.keyLabel(for: 9999, modifiers: [])
        #expect(!maxLabel.isEmpty)
        #expect(!outOfRangeLabel.isEmpty)

        // 2. Corrupt preset JSON in UserDefaults falls back safely to built-in default.
        workspace.userDefaults.set(Data("{corrupt_preset_json".utf8), forKey: ShortcutPresetStore.activePresetKey)
        let store = ShortcutPresetStore(userDefaults: workspace.userDefaults)
        let loaded = store.loadActivePreset()
        #expect(!loaded.bindings.isEmpty)

        // 3. Empty preset and invalid keyCodes in HotkeyRouter start and route safely.
        let dispatcher = E2ERecordingActionDispatcher()
        let emptyPreset = ShortcutPreset(id: "empty", name: "Empty", bindings: [])
        let router = HotkeyRouter(
            preset: emptyPreset,
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: E2EFakeEventTapManager(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: dispatcher
        )

        try router.start(enableEventTap: false, interceptSwitcherHotKeys: false)
        #expect(router.routeCombo(ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command])) == nil)
        #expect(dispatcher.dispatchedActions.isEmpty)

        let invalidKeyCodesPreset = ShortcutPreset(
            id: "invalid-codes",
            name: "Invalid KeyCodes",
            bindings: [
                ShortcutBinding(action: .nextStage, combo: ShortcutKeyCombo(keyCode: UInt16.max, modifiers: [.command])),
                ShortcutBinding(action: .previousStage, combo: ShortcutKeyCombo(keyCode: 9999, modifiers: [.option]))
            ]
        )
        router.applyPreset(invalidKeyCodesPreset)
        #expect(router.currentPreset.bindings.count == 2)
        router.stop()
    }

    @Test("T2-F09-06: Rapid 20x tapDisabledByTimeout storm recovers cleanly and preserves event routing")
    func rapidTapTimeoutStormRecovery() throws {
        let eventTap = E2EFakeEventTapManager()
        let dispatcher = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: eventTap,
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: dispatcher
        )

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        for _ in 0..<20 {
            eventTap.simulateTimeoutReenable()
        }

        #expect(eventTap.timeoutRecoveryCount == 20)
        #expect(eventTap.isRunning == true)

        // Verify live EventTapThread synthetic recovery counter also handles 20 consecutive recoveries cleanly.
        let realTapThread = EventTapThread()
        for expected in 1...20 {
            #expect(realTapThread.recordSyntheticTimeoutRecovery() == expected)
        }
        #expect(realTapThread.timeoutRecoveryCount == 20)

        // Verify subsequent shortcut event still routes normally after the timeout storm.
        let testCombo = try #require(router.currentPreset.binding(for: .nextStage)?.combo)
        let disposition = eventTap.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: testCombo.keyCode,
                modifiers: testCombo.modifiers,
                timestamp: 2.0
            )
        )
        #expect(disposition == .consume)
        #expect(dispatcher.dispatchedActions == [.nextStage])
    }

    // MARK: - F10: Trackpad Multitouch, 38 Gestures, TipTap & Desktop Exposure Gating (6 Tests, RL4)

    @Test("T2-F10-01: TipTap misfire — palm and large resting contact rejected with zero TipTap gestures emitted")
    func tipTapPalmAndLargeContactRejected() throws {
        let provider = E2EFakeMultitouchFrameProvider()
        let dispatcher = E2ERecordingActionDispatcher()
        let emitted = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])

        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: TrackpadGesture.allCases.map { TrackpadGestureBinding(gesture: $0, action: .nextStage) }
        )
        monitor.setGestureObserver { gesture in
            emitted.withLock { $0.append(gesture) }
        }
        try monitor.start()
        defer { monitor.stop() }

        // Case A: Oversized palm resting contact (`size > palmMaxSize`) + tapping finger.
        provider.emit(MultitouchFrame(timestamp: 0.00, contacts: [
            MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50), size: 3.2, majorAxis: 26.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.11, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50), size: 3.2, majorAxis: 26.0),
            MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.65, y: 0.50), size: 1.0, majorAxis: 8.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.17, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50), size: 3.2, majorAxis: 26.0),
            MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.65, y: 0.50), size: 1.0, majorAxis: 8.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.25, contacts: []))

        // Case B: Bottom-corner palm (`x < cornerPalmZone`, `y < cornerPalmZone`, `size > cornerPalmMinSize`) + tapper.
        provider.emit(MultitouchFrame(timestamp: 0.60, contacts: [
            MultitouchContact(id: 3, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.05, y: 0.05), size: 1.6, majorAxis: 12.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.72, contacts: [
            MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.05, y: 0.05), size: 1.6, majorAxis: 12.0),
            MultitouchContact(id: 4, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.45, y: 0.45), size: 1.0, majorAxis: 8.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.78, contacts: [
            MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.05, y: 0.05), size: 1.6, majorAxis: 12.0),
            MultitouchContact(id: 4, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.45, y: 0.45), size: 1.0, majorAxis: 8.0)
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.85, contacts: []))

        let recorded = emitted.withLock { $0 }
        #expect(recorded.filter { $0.category == .tipTap }.isEmpty)
        #expect(recorded.isEmpty)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("T2-F10-02: TipTap misfire — anchor finger drift beyond threshold rejected")
    func tipTapAnchorDriftRejected() throws {
        let provider = E2EFakeMultitouchFrameProvider()
        let dispatcher = E2ERecordingActionDispatcher()
        let emitted = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])

        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: TrackpadGesture.allCases.map { TrackpadGestureBinding(gesture: $0, action: .nextStage) }
        )
        monitor.setGestureObserver { gesture in
            emitted.withLock { $0.append(gesture) }
        }
        try monitor.start()
        defer { monitor.stop() }

        // Anchor finger settles for 110ms (>= tipTapMinBaseDwell 0.09).
        provider.emit(MultitouchFrame(timestamp: 0.00, contacts: [
            MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.11, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
            MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        // Anchor drifts by 0.06 (> tipTapMaxBaseDrift 0.035) before tapper releases.
        provider.emit(MultitouchFrame(timestamp: 0.14, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.46, y: 0.50)),
            MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.17, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.46, y: 0.50)),
            MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.25, contacts: []))

        let recorded = emitted.withLock { $0 }
        #expect(recorded.filter { $0.category == .tipTap }.isEmpty)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("T2-F10-03: TipTap misfire — tap durations outside [min, max] window (5ms bounce and 900ms hold) rejected")
    func tipTapDurationOutOfWindowRejected() throws {
        let provider = E2EFakeMultitouchFrameProvider()
        let dispatcher = E2ERecordingActionDispatcher()
        let emitted = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])

        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: TrackpadGesture.allCases.map { TrackpadGestureBinding(gesture: $0, action: .nextStage) }
        )
        monitor.setGestureObserver { gesture in
            emitted.withLock { $0.append(gesture) }
        }
        try monitor.start()
        defer { monitor.stop() }

        // 1. 5ms bounce (below tipTapMinDuration = 0.02s).
        provider.emit(MultitouchFrame(timestamp: 0.000, contacts: [
            MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.110, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
            MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.115, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
            MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.200, contacts: []))

        // 2. 900ms hold (above tipTapMaxDuration = 0.28s).
        provider.emit(MultitouchFrame(timestamp: 1.000, contacts: [
            MultitouchContact(id: 10, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 1.110, contacts: [
            MultitouchContact(id: 10, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
            MultitouchContact(id: 11, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 2.010, contacts: [
            MultitouchContact(id: 10, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
            MultitouchContact(id: 11, phase: .breakTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50))
        ]))
        provider.emit(MultitouchFrame(timestamp: 2.100, contacts: []))

        let recorded = emitted.withLock { $0 }
        #expect(recorded.filter { $0.category == .tipTap }.isEmpty)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }

    @Test("T2-F10-04: MultitouchSupport unavailability or 0 connected devices disables multitouch gracefully")
    func multitouchUnavailableAndZeroDevicesGraceful() throws {
        // Case 1: Framework unavailable throws MultitouchBridgeError.frameworkUnavailable without crashing.
        let unavailableProvider = E2EFakeMultitouchFrameProvider(isFrameworkAvailable: false, deviceCount: 0)
        let dispatcher = E2ERecordingActionDispatcher()
        let monitorUnavailable = RawTrackpadGestureMonitor(
            frameProvider: unavailableProvider,
            actionDispatcher: dispatcher
        )

        #expect(throws: MultitouchBridgeError.frameworkUnavailable) {
            try monitorUnavailable.start()
        }
        #expect(monitorUnavailable.isRunning == false)
        #expect(unavailableProvider.isMonitoring == false)

        // Case 2: Framework available, 0 trackpad devices connected.
        let zeroDeviceProvider = E2EFakeMultitouchFrameProvider(isFrameworkAvailable: true, deviceCount: 0)
        let watcher = MultitouchDeviceWatcher(frameProvider: zeroDeviceProvider)
        #expect(watcher.performRefreshNow() == 0)
        #expect(watcher.connectedDeviceCount == 0)
        #expect(watcher.isTrackpadConnected == false)

        let monitorZeroDevices = RawTrackpadGestureMonitor(
            frameProvider: zeroDeviceProvider,
            actionDispatcher: dispatcher
        )
        try monitorZeroDevices.start()
        #expect(monitorZeroDevices.isRunning == true)
        monitorZeroDevices.stop()

        // Confirm keyboard HotkeyRouter remains independently operational.
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: E2EFakeCarbonHotKeyRegister(),
            eventTapManager: E2EFakeEventTapManager(),
            symbolicHotKeyGuard: SymbolicHotKeyGuard(
                driver: E2EFakeSymbolicHotKeyDriver(),
                observeAppTermination: false
            ),
            actionDispatcher: dispatcher
        )
        let combo = try #require(router.currentPreset.binding(for: .nextStage)?.combo)
        #expect(router.routeCombo(combo) == .nextStage)
        #expect(dispatcher.dispatchedActions == [.nextStage])
    }

    @Test("T2-F10-05: Empty and malformed (NaN / negative coordinate) MultitouchContact frames ignored safely")
    func emptyAndMalformedMultitouchFramesIgnoredSafely() throws {
        let provider = E2EFakeMultitouchFrameProvider()
        let dispatcher = E2ERecordingActionDispatcher()
        let emitted = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])

        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: [
                TrackpadGestureBinding(gesture: .twoFingerSwipeRight, action: .nextStage)
            ]
        )
        monitor.setGestureObserver { gesture in
            emitted.withLock { $0.append(gesture) }
        }
        try monitor.start()
        defer { monitor.stop() }

        // Empty frame
        provider.emit(MultitouchFrame(timestamp: 0.10, contacts: []))

        // NaN and negative coordinates across touch lifecycle
        provider.emit(MultitouchFrame(timestamp: 0.20, contacts: [
            MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: CGFloat.nan, y: 0.5)),
            MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: -5.0, y: -2.0))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.26, contacts: [
            MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: CGFloat.nan, y: CGFloat.nan)),
            MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: -10.0, y: -4.0))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.30, contacts: [
            MultitouchContact(id: 1, phase: .breakTouch, normalizedPosition: CGPoint(x: CGFloat.nan, y: 0.5)),
            MultitouchContact(id: 2, phase: .breakTouch, normalizedPosition: CGPoint(x: -5.0, y: -2.0))
        ]))
        provider.emit(MultitouchFrame(timestamp: 0.35, contacts: []))

        #expect(emitted.withLock { $0 }.isEmpty)
        #expect(dispatcher.dispatchedActions.isEmpty)

        // Verify recognizer remains healthy after malformed frames by completing a clean two-finger swipe right.
        provider.emit(MultitouchFrame(timestamp: 1.00, contacts: [
            MultitouchContact(id: 20, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.30, y: 0.45)),
            MultitouchContact(id: 21, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.30, y: 0.55))
        ]))
        provider.emit(MultitouchFrame(timestamp: 1.06, contacts: [
            MultitouchContact(id: 20, phase: .touching, normalizedPosition: CGPoint(x: 0.55, y: 0.45)),
            MultitouchContact(id: 21, phase: .touching, normalizedPosition: CGPoint(x: 0.55, y: 0.55))
        ]))

        #expect(emitted.withLock { $0 } == [.twoFingerSwipeRight])
        #expect(dispatcher.dispatchedActions == [.nextStage])
    }

    @Test("T2-F10-06: RL4 — Relayout and title-bar drag blocked cleanly while DesktopExposureMonitor is active")
    func relayoutBlockedDuringActiveDesktopExposure() {
        let sampler = E2EFakeDesktopExposureSampler(initialState: .missionControl)
        let exposureMonitor = DesktopExposureMonitor(sampler: sampler, spaceTransitionSettleDuration: 0.45)
        #expect(exposureMonitor.evaluateNow() == true)
        #expect(exposureMonitor.isExposureActive == true)
        #expect(exposureMonitor.activeState == .missionControl)

        let window = DraggedWindowCandidate(
            windowID: 88,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            titleBarHeight: 38
        )
        let hitTester = E2EFakeWindowHitTester(windows: [window])
        let detector = TitleBarDragDetector(hitTester: hitTester)
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposureMonitor,
            screenBoundsProvider: E2EFakeScreenBoundsProvider()
        )
        let dragEvents = OSAllocatedUnfairLock<[DragInteractionEvent]>(initialState: [])
        _ = coordinator.addListener { event in
            dragEvents.withLock { $0.append(event) }
        }

        // Attempt title-bar drag while Mission Control exposure is active.
        let downEvent = coordinator.processPointerEvent(
            kind: .leftMouseDown,
            location: CGPoint(x: 200, y: 118)
        )
        let dragEvent = coordinator.processPointerEvent(
            kind: .leftMouseDragged,
            location: CGPoint(x: 260, y: 118)
        )
        #expect(downEvent == nil)
        #expect(dragEvent == nil)
        #expect(coordinator.isDragging == false)
        #expect(dragEvents.withLock { $0 }.isEmpty)

        // Attempt relayout actions through RL4 exposure-gated action dispatcher.
        let innerSpy = E2ERecordingActionDispatcher()
        let gatedDispatcher = E2EDesktopExposureGatedDispatcher(exposureProvider: exposureMonitor, inner: innerSpy)
        gatedDispatcher.dispatch(.retileStage)
        gatedDispatcher.dispatch(.snapLeftHalf)

        #expect(gatedDispatcher.blockedCount == 2)
        #expect(innerSpy.dispatchedActions.isEmpty)

        // Clear exposure and verify relayout dispatch resumes cleanly.
        sampler.setState(.none)
        #expect(exposureMonitor.evaluateNow() == false)
        #expect(exposureMonitor.isExposureActive == false)

        gatedDispatcher.dispatch(.retileStage)
        #expect(innerSpy.dispatchedActions == [.retileStage])
    }
}
