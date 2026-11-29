@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import os
import Testing

@Suite("Tier 3 Cross-Feature Pairwise Tests (Wave 1 Scope)")
struct Tier3PairwiseTests {

    private var appBinaryURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OpenStageE2ETests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("build/OpenStage.app/Contents/MacOS/OpenStage", isDirectory: false)
    }

    // MARK: - T3-PW-03: F04 × F08 (DurableFile × WindowStashJournal / Watchdog + StageStore)

    @Test("T3-PW-03: F04×F08 DurableFile atomic stage & stash journals survive abrupt lock release via WatchdogEntryHandler and CLI --watchdog")
    func durableStageAndStashJournalWatchdogRescue() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw03", useFullFsync: true, prettyPrinted: true)
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Write StageStore atomically via DurableFile (`stage-store.journal.json`).
        let stageStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        _ = try stageStore.load()
        let stageA = try stageStore.createStage(
            name: "Coding",
            mode: .bentoBox,
            primaryDisplayKey: "DISPLAY-PRIMARY-UUID",
            isPinned: true
        )
        let stageB = try stageStore.createStage(
            name: "Docs",
            mode: .native,
            primaryDisplayKey: "DISPLAY-PRIMARY-UUID",
            isPinned: false
        )
        try stageStore.assignWindow(
            WindowIdentityRecord(
                windowID: WindowID(101),
                pid: 5101,
                bundleIdentifier: "com.apple.Terminal",
                appName: "Terminal",
                title: "zsh",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                fingerprintHash: "fp-101",
                displayKey: "DISPLAY-PRIMARY-UUID",
                lastKnownFrame: PersistedRect(CGRect(x: 20, y: 40, width: 800, height: 600))
            ),
            toStageID: stageA.id,
            zIndex: 0
        )
        try stageStore.assignWindow(
            WindowIdentityRecord(
                windowID: WindowID(102),
                pid: 5102,
                bundleIdentifier: "com.apple.Safari",
                appName: "Safari",
                title: "Docs",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                fingerprintHash: "fp-102",
                displayKey: "DISPLAY-PRIMARY-UUID",
                lastKnownFrame: PersistedRect(CGRect(x: 120, y: 80, width: 900, height: 700))
            ),
            toStageID: stageA.id,
            zIndex: 1
        )
        try stageStore.setActiveStage(id: stageB.id, previousID: stageA.id)

        let expectedSnapshot = stageStore.currentSnapshot()
        #expect(FileManager.default.fileExists(atPath: workspace.paths.stageStoreJournalURL.path))
        #expect(try workspace.tempFiles(in: workspace.rootURL).isEmpty)

        // 2. Part A — Deterministic rescue via WindowSpaceStash + POSIXFileLock + WatchdogEntryHandler.run(E2EFakeSkyLightBridge).
        let fakeSkyLight = E2EFakeSkyLightBridge(capabilities: .full)
        fakeSkyLight.configure { state in
            state.windowSpaces[WindowID(101)] = [1]
            state.windowSpaces[WindowID(102)] = [1]
            state.windowAlphas[WindowID(101)] = 1.0
            state.windowAlphas[WindowID(102)] = 1.0
        }

        let primaryLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { primaryLock.release() }
        let primaryJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: primaryLock,
            ownerPID: ProcessInfo.processInfo.processIdentifier,
            now: { fixedDate }
        )
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let stash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: primaryJournal,
            now: { fixedDate }
        )

        let stashRequests = [
            StashWindowRequest(
                windowID: WindowID(101),
                pid: 5101,
                bundleIdentifier: "com.apple.Terminal",
                stageID: stageA.id,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                originalFrame: PersistedRect(CGRect(x: 20, y: 40, width: 800, height: 600))
            ),
            StashWindowRequest(
                windowID: WindowID(102),
                pid: 5102,
                bundleIdentifier: "com.apple.Safari",
                stageID: stageA.id,
                displayUUID: "DISPLAY-PRIMARY-UUID",
                originalFrame: PersistedRect(CGRect(x: 120, y: 80, width: 900, height: 700))
            ),
        ]
        let stashResult = try stash.stashWindows(stashRequests)
        let stashSpaceID = try #require(stashResult.stashSpaceID)
        #expect(stashResult.methodUsed == .privateSpace)
        #expect(primaryJournal.isLeaseHeld == true)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.windowStashJournalURL.path))
        #expect(try workspace.tempFiles(in: workspace.rootURL).isEmpty)

        // While primary holds POSIXFileLock, non-blocking watchdog refuses to steal lease.
        let blockedExit = WatchdogEntryHandler.run(
            arguments: [
                "--watchdog",
                "--journal", workspace.paths.windowStashJournalURL.path,
                "--lock", workspace.paths.windowStashLockURL.path,
            ],
            defaultPaths: workspace.paths,
            skyLight: fakeSkyLight,
            waitForLock: false
        )
        #expect(blockedExit == 1)
        #expect(try primaryJournal.pendingRescueEntries().count == 2)

        // Simulate abrupt primary death: release POSIXFileLock without calling shutdownCleanly() / restore.
        primaryLock.release()

        let rescueExit = WatchdogEntryHandler.run(
            arguments: [
                "--watchdog",
                "--journal", workspace.paths.windowStashJournalURL.path,
                "--lock", workspace.paths.windowStashLockURL.path,
            ],
            defaultPaths: workspace.paths,
            skyLight: fakeSkyLight,
            waitForLock: false
        )
        #expect(rescueExit == 0)

        let postRescueState = fakeSkyLight.snapshot()
        #expect(postRescueState.windowSpaces[WindowID(101)] == [1])
        #expect(postRescueState.windowSpaces[WindowID(102)] == [1])
        #expect(postRescueState.windowAlphas[WindowID(101)] == 1.0)
        #expect(postRescueState.windowAlphas[WindowID(102)] == 1.0)
        #expect(postRescueState.destroyedSpaces.contains(stashSpaceID))
        #expect(postRescueState.disableUpdateCount == postRescueState.reenableUpdateCount)
        #expect(postRescueState.disableUpdateCount >= 2)
        #expect(try primaryJournal.pendingRescueEntries().isEmpty)

        // 3. Part B — Real `OpenStage --watchdog --journal ... --lock ...` CLI rescue + StageStore reload check.
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try #require(
            FileManager.default.isExecutableFile(atPath: appBinaryURL.path),
            "Expected built OpenStage.app binary at \(appBinaryURL.path)"
        )

        let cliLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        try cliLock.acquireExclusive()
        defer { cliLock.release() }

        let cliJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: cliLock,
            ownerPID: ProcessInfo.processInfo.processIdentifier,
            now: { fixedDate }
        )
        let cliStashedEntry = StashedWindowRecord(
            windowID: WindowID(9901),
            pid: 5201,
            bundleIdentifier: "com.apple.Terminal",
            stageID: stageA.id,
            stashMethod: .miniaturizeHide,
            stashSpaceID: nil,
            originalSpaceID: 1,
            displayUUID: "DISPLAY-PRIMARY-UUID",
            originalFrame: PersistedRect(CGRect(x: 40, y: 60, width: 720, height: 540)),
            originalAlpha: 1.0,
            wasMiniaturized: false,
            stashedAt: fixedDate
        )
        try cliJournal.recordStashedWindows([cliStashedEntry], stashSpaceID: nil, method: .miniaturizeHide)

        let cliHome = workspace.rootURL.appendingPathComponent("cli-home", isDirectory: true)
        let cliAppSupport = cliHome.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true)
        let cliTmp = workspace.rootURL.appendingPathComponent("cli-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: cliAppSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cliTmp, withIntermediateDirectories: true)

        let watchdogManaged = try E2EManagedProcess(
            executableURL: appBinaryURL,
            arguments: [
                "--watchdog",
                "--parent-pid", "\(ProcessInfo.processInfo.processIdentifier)",
                "--journal", workspace.paths.windowStashJournalURL.path,
                "--lock", workspace.paths.windowStashLockURL.path,
            ],
            environment: [
                "CFFIXED_USER_HOME": cliHome.path,
                "HOME": cliHome.path,
                "TMPDIR": cliTmp.path,
            ]
        )
        try watchdogManaged.launch()
        defer { watchdogManaged.terminateIfRunningForCleanup() }

        // While primary holds lock, CLI watchdog waits without clearing journal.
        try await Task.sleep(for: .milliseconds(250))
        #expect(watchdogManaged.isRunning == true)
        #expect(try cliJournal.pendingRescueEntries() == [cliStashedEntry])

        // Release lock to simulate abrupt death -> CLI watchdog rescues, clears stash journal, exits 0.
        cliLock.release()
        let watchdogOutcome = try #require(
            await watchdogManaged.waitForExit(timeoutSeconds: 10.0),
            "Watchdog did not exit within 10s after lock release"
        )
        #expect(watchdogOutcome.terminationReason == .exit)
        #expect(watchdogOutcome.terminationStatus == 0)

        let clearedStash = try cliJournal.readJournal()
        #expect(clearedStash?.entries.isEmpty == true)
        #expect(try cliJournal.pendingRescueEntries().isEmpty)
        }

        // Confirm `stage-store.journal.json` reloads completely intact with zero quarantine.
        let reloadedStore = StageStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedDate }
        )
        let loadResult = try reloadedStore.load()
        #expect(loadResult.wasQuarantined == false)
        #expect(reloadedStore.currentSnapshot() == expectedSnapshot)
    }

    // MARK: - T3-PW-04: F03 × F07 (PermissionsManager Hot-Recovery × AXObserverLifecycleAuthority & WindowTracker)

    @Test("T3-PW-04: F03×F07 PermissionsManager AX revoke tears down observers cleanly and re-grant recovers observers & inventory off main thread")
    @MainActor
    func permissionsHotRecoveryWithWindowTracker() async throws {
        let tccChecker = FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted)
        let permissionsManager = PermissionsManager(
            checker: tccChecker,
            fastPollingInterval: .milliseconds(20),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: false
        )
        let axClient = E2EFakeAXClient(trusted: true)
        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }

        let primaryMonitor = Self.makeMonitorSnapshot(
            displayID: 1,
            displayUUID: "D1-UUID",
            serial: "SN-D1",
            index: 1,
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 1440, height: 815),
            primaryDisplayHeight: 900,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [primaryMonitor])

        let app1 = RunningApplicationDescriptor(
            pid: 3101,
            bundleIdentifier: "com.apple.Terminal",
            localizedName: "Terminal",
            isRegularActivationPolicy: true,
            isActive: true
        )
        let app2 = RunningApplicationDescriptor(
            pid: 3102,
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari",
            isRegularActivationPolicy: true
        )
        let app3 = RunningApplicationDescriptor(
            pid: 3103,
            bundleIdentifier: "com.apple.TextEdit",
            localizedName: "TextEdit",
            isRegularActivationPolicy: true
        )
        let appProvider = E2EFakeRunningApplicationProvider(apps: [app1, app2, app3])

        let w101 = AXWindowSnapshot(
            windowID: WindowID(101),
            pid: 3101,
            title: "Terminal — zsh",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "term-1",
            frame: CGRect(x: 20, y: 40, width: 700, height: 500),
            isMain: true,
            isFocused: true
        )
        let w201 = AXWindowSnapshot(
            windowID: WindowID(201),
            pid: 3102,
            title: "Safari — Docs",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "safari-1",
            frame: CGRect(x: 740, y: 40, width: 680, height: 500),
            isMain: true
        )
        let w301 = AXWindowSnapshot(
            windowID: WindowID(301),
            pid: 3103,
            title: "Notes.txt",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "textedit-1",
            frame: CGRect(x: 200, y: 120, width: 520, height: 400),
            isMain: true
        )
        axClient.setWindows([w101], for: 3101)
        axClient.setWindows([w201], for: 3102)
        axClient.setWindows([w301], for: 3103)

        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [
            (WindowID(101), 3101),
            (WindowID(201), 3102),
            (WindowID(301), 3103),
        ])
        let observerAuthority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(10),
            closeConfirmationDelay: .milliseconds(20)
        )
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: observerAuthority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            permissionsManager: permissionsManager,
            observeWorkspaceNotifications: false
        )

        await tracker.start()
        #expect(tracker.isTracking == true)
        #expect(tracker.isPausedForPermissionLoss == false)
        #expect(observerAuthority.attachedPIDs() == Set<pid_t>([3101, 3102, 3103]))
        #expect(Set(tracker.windows.map(\.windowID)) == Set([WindowID(101), WindowID(201), WindowID(301)]))
        #expect(axClient.attachCount(for: 3101) == 1)
        #expect(axClient.attachCount(for: 3102) == 1)
        #expect(axClient.attachCount(for: 3103) == 1)
        #expect(axClient.mainThreadCallCount == 0)

        // Revoke AX permission -> observer teardown without crash.
        tccChecker.setAXGranted(false)
        axClient.setTrusted(false)
        _ = await permissionsManager.refreshAll(includeAutomation: false)
        await tracker.waitForPendingRecovery()

        #expect(permissionsManager.accessibilityLostDuringSession == true)
        #expect(tracker.isPausedForPermissionLoss == true)
        #expect(observerAuthority.attachedPIDs().isEmpty)
        #expect(axClient.detachCount(for: 3101) == 1)
        #expect(axClient.detachCount(for: 3102) == 1)
        #expect(axClient.detachCount(for: 3103) == 1)
        #expect(axClient.mainThreadCallCount == 0)

        // Mutate live windows while AX is revoked: w301 closed, w202 opened on Safari.
        let w202 = AXWindowSnapshot(
            windowID: WindowID(202),
            pid: 3102,
            title: "Safari — Release Notes",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "safari-2",
            frame: CGRect(x: 760, y: 60, width: 640, height: 480)
        )
        axClient.setWindows([w201, w202], for: 3102)
        axClient.setWindows([], for: 3103)
        closeVerifier.setPresent(false, windowID: WindowID(301), pid: 3103)

        // Re-grant AX permission -> hot-recovery re-attaches observers & reconciles inventory.
        axClient.setTrusted(true)
        tccChecker.setAXGranted(true)
        _ = await permissionsManager.refreshAll(includeAutomation: false)
        await tracker.waitForPendingRecovery()
        await tracker.coordinator.processPendingCloseConfirmationsNow()

        // Allow MainActor inventory stream task to apply the close-confirmation snapshot.
        let deadline = Date().addingTimeInterval(2.0)
        while Set(tracker.windows.map(\.windowID)) != Set([WindowID(101), WindowID(201), WindowID(202)]),
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        if case .recovered = permissionsManager.accessibilityRecoveryState {
            // Expected state
        } else {
            Issue.record("Expected PermissionsManager recoveryState == .recovered, got \(permissionsManager.accessibilityRecoveryState)")
        }

        #expect(tracker.isPausedForPermissionLoss == false)
        #expect(observerAuthority.attachedPIDs() == Set<pid_t>([3101, 3102, 3103]))
        #expect(axClient.attachCount(for: 3101) == 2)
        #expect(axClient.attachCount(for: 3102) == 2)
        #expect(axClient.attachCount(for: 3103) == 2)
        #expect(Set(tracker.windows.map(\.windowID)) == Set([WindowID(101), WindowID(201), WindowID(202)]))
        #expect(axClient.mainThreadCallCount == 0)

        await tracker.stop()
    }

    // MARK: - T3-PW-05: F03 × F09 (PermissionsManager Hot-Recovery × HotkeyRouter / EventTapManaging & SymbolicHotKeyGuard)

    @Test("T3-PW-05: F03×F09 PermissionsManager AX hot-recovery stops EventTap on revocation, re-arms on recovery, and SymbolicHotKeyGuard restores cleanly on exit")
    @MainActor
    func permissionsHotRecoveryWithHotkeyRouterAndSymbolicHotKeyGuard() async throws {
        let tccChecker = FakeTCCChecker(axGranted: true)
        let permissionsManager = PermissionsManager(
            checker: tccChecker,
            fastPollingInterval: .milliseconds(20),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: false
        )

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true,
        ])
        let symbolicGuard = SymbolicHotKeyGuard(driver: symbolicDriver, observeAppTermination: false)
        let dispatcher = E2ERecordingActionDispatcher()
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: dispatcher
        )
        defer { router.stop() }

        permissionsManager.onAccessibilityLost = {
            eventTapManager.setShouldFailOnStart(true)
            router.stop()
        }
        permissionsManager.onAccessibilityRecovered = {
            eventTapManager.setShouldFailOnStart(false)
            try? router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        }

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        #expect(router.isStarted == true)
        #expect(eventTapManager.isRunning == true)
        #expect(eventTapManager.startCount == 1)
        #expect(symbolicDriver.currentState(.commandTabForward) == false)
        #expect(symbolicDriver.currentState(.commandTabBackward) == false)
        #expect(symbolicDriver.currentState(.commandBacktick) == false)

        let cmdTabDisposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_Tab),
                modifiers: [.command]
            )
        )
        #expect(cmdTabDisposition == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher])

        // Revoke AX -> EventTap stops and SymbolicHotKeyGuard restores system shortcuts while paused.
        dispatcher.clear()
        tccChecker.setAXGranted(false)
        _ = await permissionsManager.refreshAll(includeAutomation: false)

        #expect(permissionsManager.accessibilityLostDuringSession == true)
        #expect(router.isStarted == false)
        #expect(eventTapManager.isRunning == false)
        #expect(eventTapManager.stopCount == 1)
        #expect(symbolicGuard.suppressedIDs.isEmpty)
        #expect(symbolicDriver.currentState(.commandTabForward) == true)
        #expect(symbolicDriver.currentState(.commandTabBackward) == true)
        #expect(symbolicDriver.currentState(.commandBacktick) == true)

        // Attempting to start while AX is revoked fails cleanly without leaving symbolic hotkeys suppressed.
        #expect(throws: EventTapError.tapCreationFailed) {
            try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        }
        #expect(router.isStarted == false)
        #expect(symbolicDriver.currentState(.commandTabForward) == true)

        // Re-grant AX -> hot-recovery re-arms EventTap and re-suppresses Switcher symbolic hotkeys.
        tccChecker.setAXGranted(true)
        _ = await permissionsManager.refreshAll(includeAutomation: false)

        if case .recovered = permissionsManager.accessibilityRecoveryState {
            // Expected state
        } else {
            Issue.record("Expected recoveryState == .recovered, got \(permissionsManager.accessibilityRecoveryState)")
        }

        #expect(router.isStarted == true)
        #expect(eventTapManager.isRunning == true)
        #expect(eventTapManager.startCount == 2)
        #expect(symbolicDriver.currentState(.commandTabForward) == false)
        #expect(symbolicDriver.currentState(.commandTabBackward) == false)
        #expect(symbolicDriver.currentState(.commandBacktick) == false)

        let recoveredTab = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_Tab),
                modifiers: [.command]
            )
        )
        #expect(recoveredTab == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher])

        // Clean exit restores all symbolic hotkeys and stops tap.
        router.stop()
        #expect(router.isStarted == false)
        #expect(eventTapManager.isRunning == false)
        #expect(symbolicGuard.suppressedIDs.isEmpty)
        #expect(symbolicDriver.currentState(.commandTabForward) == true)
        #expect(symbolicDriver.currentState(.commandTabBackward) == true)
        #expect(symbolicDriver.currentState(.commandBacktick) == true)
    }

    // MARK: - T3-PW-06: F05 × F07 (MonitorManager SafeArea × WindowTracker & WindowFingerprint)

    @Test("T3-PW-06: F05×F07 Moving window across 2 monitors while Dock safe-area updates preserves WindowFingerprint with zero duplicate WindowIDs")
    @MainActor
    func monitorSafeAreaUpdateAndCrossDisplayWindowMovePreservesFingerprint() async throws {
        let workspace = E2ETempWorkspace(prefix: "t3pw06")
        defer { workspace.cleanup() }

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)

        let d1Initial = RawDisplayInfo(
            displayID: 1,
            localizedName: "Built-in Retina Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 1440, height: 815),
            primaryDisplayHeight: 900,
            isMain: true,
            isBuiltIn: true
        )
        let d2Initial = RawDisplayInfo(
            displayID: 2,
            localizedName: "Studio Display",
            appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 900),
            appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 875),
            primaryDisplayHeight: 900,
            isMain: false,
            isBuiltIn: false
        )

        let screenReader = E2EFakeDisplayScreenReader(displays: [d1Initial, d2Initial])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(displayUUID: "D1-UUID", hardwareSerial: "SN-D1", vendorID: 0x0610, modelID: 0x0001),
            2: DisplayFingerprint(displayUUID: "D2-UUID", hardwareSerial: "SN-D2", vendorID: 0x0610, modelID: 0x0002),
        ])
        let monitorManager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()

        let initialD1 = try #require(monitorManager.monitor(for: CGDirectDisplayID(1)))
        let initialD2 = try #require(monitorManager.monitor(for: CGDirectDisplayID(2)))
        #expect(initialD1.safeAreaFrame == CGRect(x: 0, y: 25, width: 1440, height: 815))
        #expect(initialD2.safeAreaFrame == CGRect(x: 1440, y: 25, width: 1920, height: 875))

        let axClient = E2EFakeAXClient(trusted: true)
        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }

        let terminalApp = RunningApplicationDescriptor(
            pid: 4101,
            bundleIdentifier: "com.apple.Terminal",
            localizedName: "Terminal",
            isRegularActivationPolicy: true,
            isActive: true
        )
        let appProvider = E2EFakeRunningApplicationProvider(apps: [terminalApp])

        // Size (700, 500) quantizes to (704, 504) on WindowFingerprint's 8pt grid.
        let initialWindow = AXWindowSnapshot(
            windowID: WindowID(5001),
            pid: 4101,
            title: "Workspace — zsh",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 80, y: 60, width: 700, height: 500),
            isMain: true,
            isFocused: true
        )
        axClient.setWindows([initialWindow], for: 4101)

        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [(WindowID(5001), 4101)])
        let observerAuthority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            topologyProvider: monitorManager,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(10),
            closeConfirmationDelay: .milliseconds(20)
        )
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: observerAuthority,
            topologyProvider: monitorManager,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )

        await tracker.start()
        #expect(tracker.windows.count == 1)
        let initialTracked = try #require(tracker.window(for: WindowID(5001)))
        #expect(initialTracked.displayID == 1)
        #expect(initialTracked.displayStableKey == initialD1.stableKey)
        let originalFingerprint = initialTracked.fingerprint

        // Move window onto Monitor 2 (with minor 2pt size jitter within 8pt fingerprint grid)
        // while Dock safe-area insets update on both displays.
        let d1Updated = RawDisplayInfo(
            displayID: 1,
            localizedName: "Built-in Retina Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 80, width: 1440, height: 795),
            primaryDisplayHeight: 900,
            isMain: true,
            isBuiltIn: true
        )
        let d2Updated = RawDisplayInfo(
            displayID: 2,
            localizedName: "Studio Display",
            appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 900),
            appKitVisibleFrame: CGRect(x: 1488, y: 0, width: 1872, height: 875),
            primaryDisplayHeight: 900,
            isMain: false,
            isBuiltIn: false
        )
        screenReader.setDisplays([d1Updated, d2Updated])

        let movedWindow = AXWindowSnapshot(
            windowID: WindowID(5001),
            pid: 4101,
            title: "Workspace — zsh",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 1520, y: 60, width: 702, height: 502),
            isMain: true,
            isFocused: true
        )
        axClient.setWindows([movedWindow], for: 4101)
        axClient.simulateEvent(
            AXObserverNotificationEvent(
                pid: 4101,
                windowID: WindowID(5001),
                kind: .windowMoved
            )
        )

        _ = await monitorManager.refresh()
        await tracker.waitForPendingTopologyRefresh()
        await tracker.coordinator.flushCoalescedEventsNow()

        let deadline = Date().addingTimeInterval(2.0)
        while let current = tracker.window(for: WindowID(5001)),
              (current.displayID != 2 || current.frame != movedWindow.frame),
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(monitorManager.safeArea(for: 1) == CGRect(x: 0, y: 25, width: 1440, height: 795))
        #expect(monitorManager.safeArea(for: 2) == CGRect(x: 1488, y: 25, width: 1872, height: 875))

        #expect(tracker.windows.count == 1)
        let movedTracked = try #require(tracker.window(for: WindowID(5001)))
        #expect(movedTracked.displayID == 2)
        #expect(movedTracked.displayStableKey == initialD2.stableKey)
        #expect(movedTracked.frame == CGRect(x: 1520, y: 60, width: 702, height: 502))
        #expect(movedTracked.fingerprint == originalFingerprint)

        await tracker.stop()
    }

    // MARK: - T3-PW-13: F09 × F10 (HotkeyRouter × RawTrackpadGestureMonitor & DesktopExposureMonitor RL4 Gating)

    @Test("T3-PW-13: F09×F10 DesktopExposureMonitor suppresses HotkeyRouter and RawTrackpadGestureMonitor dispatch during Mission Control / Show Desktop and resumes immediately after")
    func desktopExposureMonitorGatesHotkeysAndTrackpadGestures() throws {
        let exposureSampler = E2EFakeDesktopExposureSampler(initialState: .none)
        let exposureMonitor = DesktopExposureMonitor(
            sampler: exposureSampler,
            spaceTransitionSettleDuration: 0.45
        )

        let exposureTransitions = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let observerToken = exposureMonitor.addObserver { isActive in
            exposureTransitions.withLock { $0.append(isActive) }
        }
        defer { exposureMonitor.removeObserver(observerToken) }

        let sink = E2ERecordingActionDispatcher()
        let gatedDispatcher = E2EDesktopExposureGatedDispatcher(
            exposureProvider: exposureMonitor,
            inner: sink
        )

        let carbonManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let symbolicGuard = SymbolicHotKeyGuard(
            driver: E2EFakeSymbolicHotKeyDriver(),
            observeAppTermination: false
        )
        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbonManager,
            eventTapManager: eventTapManager,
            symbolicHotKeyGuard: symbolicGuard,
            actionDispatcher: gatedDispatcher
        )
        let tileCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_L), modifiers: [.control, .option])
        router.bind(tileCombo, to: .snapLeftHalf)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)
        defer { router.stop() }

        let frameProvider = E2EFakeMultitouchFrameProvider()
        let gestureMonitor = RawTrackpadGestureMonitor(
            frameProvider: frameProvider,
            actionDispatcher: gatedDispatcher,
            thresholds: TrackpadRecognitionThresholds(gestureCooldown: 0.25),
            bindings: [
                TrackpadGestureBinding(gesture: .threeFingerSwipeRight, action: .nextStage),
                TrackpadGestureBinding(gesture: .threeFingerSwipeLeft, action: .previousStage),
            ]
        )
        let recognizedGestures = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])
        gestureMonitor.setGestureObserver { gesture in
            recognizedGestures.withLock { $0.append(gesture) }
        }
        try gestureMonitor.start()
        defer { gestureMonitor.stop() }

        // 1. Activate Mission Control (`isExposureActive = true`).
        exposureSampler.setState(.missionControl)
        let activeAfterMissionControl = exposureMonitor.evaluateNow()
        #expect(activeAfterMissionControl == true)
        #expect(exposureMonitor.isExposureActive == true)
        #expect(exposureMonitor.activeState == .missionControl)

        // Fire hotkey via Carbon + EventTap AND 3-finger swipe right via MultitouchFrameProviding.
        #expect(carbonManager.trigger(combo: tileCombo) == true)

        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.00,
                contacts: [
                    MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.30, y: 0.50)),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
                    MultitouchContact(id: 3, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.50, y: 0.50)),
                ]
            )
        )
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.05,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.50, y: 0.50)),
                    MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.60, y: 0.50)),
                    MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.70, y: 0.50)),
                ]
            )
        )
        frameProvider.emit(MultitouchFrame(timestamp: 1.08, contacts: []))

        // Gesture was recognized, but RL4 gating suppressed all dispatches.
        #expect(recognizedGestures.withLock { $0 } == [.threeFingerSwipeRight])
        #expect(sink.dispatchedActions.isEmpty)
        #expect(gatedDispatcher.blockedCount == 2)

        // Also suppress during Show Desktop.
        exposureSampler.setState(.showDesktop)
        _ = exposureMonitor.evaluateNow()
        #expect(exposureMonitor.isExposureActive == true)
        #expect(exposureMonitor.activeState == .showDesktop)
        let tapDisposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_L),
                modifiers: [.control, .option]
            )
        )
        #expect(tapDisposition == .consume)
        #expect(sink.dispatchedActions.isEmpty)
        #expect(gatedDispatcher.blockedCount == 3)

        // 2. Exit Desktop Exposure (`isExposureActive = false`) -> dispatches resume immediately.
        exposureSampler.setState(.none)
        let activeAfterExit = exposureMonitor.evaluateNow()
        #expect(activeAfterExit == false)
        #expect(exposureMonitor.isExposureActive == false)
        #expect(exposureMonitor.activeState == .none)
        #expect(exposureTransitions.withLock { $0 } == [true, false])

        // Advance past gestureCooldown (1.05 + 0.25 = 1.30 < 1.50) and emit 3-finger swipe left.
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.50,
                contacts: [
                    MultitouchContact(id: 1, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.60, y: 0.50)),
                    MultitouchContact(id: 2, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.70, y: 0.50)),
                    MultitouchContact(id: 3, phase: .makeTouch, normalizedPosition: CGPoint(x: 0.80, y: 0.50)),
                ]
            )
        )
        frameProvider.emit(
            MultitouchFrame(
                timestamp: 1.55,
                contacts: [
                    MultitouchContact(id: 1, phase: .touching, normalizedPosition: CGPoint(x: 0.40, y: 0.50)),
                    MultitouchContact(id: 2, phase: .touching, normalizedPosition: CGPoint(x: 0.50, y: 0.50)),
                    MultitouchContact(id: 3, phase: .touching, normalizedPosition: CGPoint(x: 0.60, y: 0.50)),
                ]
            )
        )
        frameProvider.emit(MultitouchFrame(timestamp: 1.58, contacts: []))

        #expect(carbonManager.trigger(combo: tileCombo) == true)

        #expect(recognizedGestures.withLock { $0 } == [.threeFingerSwipeRight, .threeFingerSwipeLeft])
        #expect(sink.dispatchedActions == [.previousStage, .snapLeftHalf])
        #expect(gatedDispatcher.blockedCount == 3)
    }

    // MARK: - Helpers

    private static func makeMonitorSnapshot(
        displayID: CGDirectDisplayID,
        displayUUID: String,
        serial: String?,
        index: Int,
        appKitFrame: CGRect,
        appKitVisibleFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        isMain: Bool,
        spacing: DisplaySpacingRule = .zero
    ) -> MonitorSnapshot {
        let safeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            primaryDisplayHeight: primaryDisplayHeight,
            spacing: spacing
        )
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(
                displayUUID: displayUUID,
                hardwareSerial: serial
            ),
            index: index,
            localizedName: "Display \(index)",
            nickname: nil,
            frame: safeArea.cgFrame,
            visibleFrame: safeArea.cgVisibleFrame,
            safeAreaFrame: safeArea.cgSafeArea,
            appKitFrame: safeArea.appKitFrame,
            appKitVisibleFrame: safeArea.appKitVisibleFrame,
            appKitSafeAreaFrame: safeArea.appKitSafeArea,
            spacingRule: spacing,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: isMain,
            mirroredMasterDisplayID: nil
        )
    }
}
