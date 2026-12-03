@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M6 SavedSetupLibrary, WorkspaceRestoreEngine & SavedSetupUndoTransaction")
struct SavedSetupLibraryAndRestoreTests {
    @MainActor
    @Test("SavedSetupLibrary CRUD, case-insensitive lookup, corrupt quarantine & future-version isolation")
    func savedSetupLibraryPersistenceAndResilience() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-setup-lib")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let safariWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 51,
            pid: 700,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: CGRect(x: 40, y: 40, width: 1000, height: 700),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [safariWin]
        )

        harness.scriptExecutor.enqueueResult(
            AppleScriptExecutionResult(
                stdout: "OS_WIN\t1\tDocs\nOS_TAB\t1\t1\thttps://swift.org/documentation\tSwift Docs\n",
                stderr: "",
                terminationStatus: 0
            )
        )

        let captured = try await harness.library.captureCurrentSetup(
            name: "Dev Focus",
            stageCoordinator: harness.stageCoordinator,
            topologyProvider: harness.topologyProvider,
            windowTracker: harness.windowTracker,
            browserScripting: harness.browserScripting,
            missingDisplayPolicy: .holdInDisplayHoldingStage,
            includeBrowserTabs: true
        )

        #expect(captured.name == "Dev Focus")
        #expect(captured.missingDisplayPolicy == .holdInDisplayHoldingStage)
        #expect(captured.stages.first?.windows.first?.browserTabs.first?.tabs.first?.urlString == "https://swift.org/documentation")
        #expect(FileManager.default.fileExists(atPath: harness.paths.savedSetupURL(id: captured.id).path))

        // Case-insensitive trimmed lookup (for URLSchemeRouter).
        #expect(harness.library.setup(named: "  dev focus ")?.id == captured.id)

        // Rename & update policy.
        harness.clock.advance(by: 5)
        let renamed = try harness.library.rename(id: captured.id, to: "Coding")
        #expect(renamed.name == "Coding")
        let policyUpdated = try harness.library.updateMissingDisplayPolicy(id: captured.id, policy: .skip)
        #expect(policyUpdated.missingDisplayPolicy == .skip)

        // Write a corrupt JSON file and a future-schemaVersion JSON file beside the valid setup.
        let corruptURL = harness.paths.savedSetupURL(id: UUID())
        try Data("{corrupt json".utf8).write(to: corruptURL)

        let futureURL = harness.paths.savedSetupURL(id: UUID())
        let futurePayload = """
        {
          "schemaVersion": 999,
          "id": "\(UUID().uuidString)",
          "name": "Future",
          "createdAt": "2026-01-01T00:00:00Z",
          "updatedAt": "2026-01-01T00:00:00Z",
          "displayTopology": [],
          "stages": [],
          "missingDisplayPolicy": "moveToPrimary"
        }
        """
        try Data(futurePayload.utf8).write(to: futureURL)

        // Reload in a fresh library instance: valid sibling survives, corrupt is quarantined, future is reported unreadable.
        let clock = harness.clock
        let reloadedLibrary = SavedSetupLibrary(
            paths: harness.paths,
            durableFile: harness.durableFile,
            now: { clock.now }
        )
        let loadResult = try reloadedLibrary.loadAll()

        #expect(loadResult.setups.count == 1)
        #expect(loadResult.setups[0].id == captured.id)
        #expect(loadResult.quarantined.count == 1)
        #expect(FileManager.default.fileExists(atPath: loadResult.quarantined[0].quarantineURL.path))
        #expect(loadResult.unreadable.count == 1)
        #expect(loadResult.unreadable[0].url.resolvingSymlinksInPath() == futureURL.resolvingSymlinksInPath())

        try reloadedLibrary.delete(id: captured.id)
        #expect(reloadedLibrary.allSetups().isEmpty)
    }

    @MainActor
    @Test("WorkspaceRestoreEngine launches missing apps, polls readiness deterministically, handles timeout/failure, and matches 1-to-1 fingerprints")
    func launchQueueReadinessAndOneToOneFingerprintMatching() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-restore-launch")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            safeAreaFrame: CGRect(x: 0, y: 24, width: 1600, height: 976),
            isMain: true
        )

        // Terminal is already running with TWO distinct windows; Notes needs launching; BrokenApp fails launch; SlowApp times out.
        let termWinA = M6ContinuityFixtures.makeTrackedWindow(
            id: 201,
            pid: 800,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Server Logs",
            frame: CGRect(x: 50, y: 50, width: 600, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let termWinB = M6ContinuityFixtures.makeTrackedWindow(
            id: 202,
            pid: 800,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Build Shell",
            frame: CGRect(x: 700, y: 50, width: 600, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [termWinA, termWinB],
            configuration: WorkspaceRestoreConfiguration(
                appReadinessTimeoutSeconds: 0.2,
                readinessPollInterval: .milliseconds(50),
                restoreBrowserTabs: false,
                respectRedLine4Gates: true
            )
        )
        harness.appLauncher.setRunning(true, bundleIdentifier: "com.apple.Terminal")
        harness.appLauncher.setFailing(true, bundleIdentifier: "com.example.Broken")

        let targetFrameA = CGRect(x: 0, y: 24, width: 800, height: 976)
        let targetFrameB = CGRect(x: 800, y: 24, width: 800, height: 976)
        let targetNotesFrame = CGRect(x: 100, y: 100, width: 500, height: 500)

        let setup = SavedSetupRecord(
            name: "MultiApp",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [primary]),
            stages: [
                SavedSetupStageRecord(
                    name: "Work",
                    mode: .native,
                    displayKey: primary.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "Build Shell",
                            frame: PersistedRect(targetFrameB)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "Server Logs",
                            frame: PersistedRect(targetFrameA)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Notes",
                            appName: "Notes",
                            titlePattern: "Scratchpad",
                            frame: PersistedRect(targetNotesFrame)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.example.Broken",
                            appName: "Broken",
                            titlePattern: "Never",
                            frame: PersistedRect(x: 0, y: 24, width: 400, height: 400)
                        ),
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.example.Slow",
                            appName: "Slow",
                            titlePattern: "SlowWin",
                            frame: PersistedRect(x: 0, y: 24, width: 400, height: 400)
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        let restoreTask = Task { @MainActor in
            try await harness.restoreEngine.restore(setup)
        }

        // Wait for polling loop sleep #1: Notes and Slow launched; Broken failed; now add Notes window and advance past timeout for Slow.
        await harness.sleepController.waitUntilSleepCount(1)
        let notesWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 203,
            pid: 801,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Scratchpad",
            frame: CGRect(x: 0, y: 24, width: 400, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        harness.windowTracker.setWindows([termWinA, termWinB, notesWin])
        harness.clock.advance(by: 0.25)
        harness.sleepController.resumeNext()

        let result = try await restoreTask.value

        #expect(result.launchedBundleIDs == ["com.apple.Notes", "com.example.Slow"])
        #expect(result.failedLaunchBundleIDs == ["com.example.Broken"])
        #expect(result.timedOutLaunchBundleIDs == ["com.example.Slow"])
        #expect(result.matchedWindowCount == 3)
        #expect(result.appliedFrameCount == 3)
        #expect(result.unmatchedWindows.count == 2)

        // Verify 1-to-1 matching put targetFrameA on termWinA ("Server Logs") and targetFrameB on termWinB ("Build Shell").
        #expect(harness.frameApplier.operations.contains(.applyFrame(termWinA.windowID, targetFrameA, false)))
        #expect(harness.frameApplier.operations.contains(.applyFrame(termWinB.windowID, targetFrameB, false)))
        #expect(harness.frameApplier.operations.contains(.applyFrame(notesWin.windowID, targetNotesFrame, false)))
    }

    @MainActor
    @Test("All 3 MissingDisplayPolicy variants (.moveToPrimary, .holdInDisplayHoldingStage, .skip) behave as specified")
    func missingDisplayPolicies() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-missing-policy")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-PRI",
            hardwareSerial: "SN-PRI",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1000, height: 600),
            safeAreaFrame: CGRect(x: 0, y: 24, width: 1000, height: 500),
            isMain: true
        )
        let missingExternal = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-EXT",
            hardwareSerial: "SN-EXT",
            index: 2,
            frame: CGRect(x: 1000, y: 0, width: 2000, height: 1040),
            safeAreaFrame: CGRect(x: 1000, y: 40, width: 2000, height: 1000),
            isMain: false
        )

        let liveWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 301,
            pid: 900,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "MainTerm",
            frame: CGRect(x: 10, y: 40, width: 500, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let setup = SavedSetupRecord(
            name: "DualSetup",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [primary, missingExternal]),
            stages: [
                SavedSetupStageRecord(
                    name: "ExtStage",
                    mode: .native,
                    displayKey: missingExternal.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "MainTerm",
                            frame: PersistedRect(x: 2000, y: 240, width: 1000, height: 500)
                        )
                    ]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        // Only primary is connected.
        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [liveWin]
        )
        harness.appLauncher.setRunning(true, bundleIdentifier: "com.apple.Terminal")

        // 1. .moveToPrimary: proportional frame on primary (500x250 at x=500, y=124).
        let moveResult = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .moveToPrimary)
        #expect(moveResult.restoredStageIDs.count == 1)
        #expect(moveResult.appliedFrameCount == 1)
        #expect(harness.frameApplier.operations.contains(.applyFrame(liveWin.windowID, CGRect(x: 500, y: 124, width: 500, height: 250), false)))

        // 2. .holdInDisplayHoldingStage: holds stage in DisplayHoldingStage without touching frames, preserving source topology.
        harness.frameApplier.clear()
        let holdResult = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .holdInDisplayHoldingStage)
        #expect(holdResult.heldStageIDs == [setup.stages[0].stageID])
        #expect(holdResult.restoredStageIDs.isEmpty)
        #expect(harness.holdingStage.entries.count == 1)
        #expect(harness.holdingStage.entries[0].missingDisplayKey == missingExternal.stableKey)
        #expect(harness.holdingStage.entries[0].displayTopology?.bounds == PersistedRect(missingExternal.frame))
        #expect(harness.holdingStage.entries[0].displayTopology?.safeArea == PersistedRect(missingExternal.safeAreaFrame))
        #expect(harness.frameApplier.operations.isEmpty)

        // 3. .skip: skips stage completely without holding or mutating frames.
        harness.holdingStage.clearAll()
        let skipResult = try await harness.restoreEngine.restore(setup, missingDisplayPolicyOverride: .skip)
        #expect(skipResult.skippedStageIDs == [setup.stages[0].stageID])
        #expect(skipResult.restoredStageIDs.isEmpty)
        #expect(harness.holdingStage.isEmpty)
        #expect(harness.frameApplier.operations.isEmpty)
    }

    @MainActor
    @Test("Red Line 4 pauses WorkspaceRestoreEngine frame application and SavedSetupUndoTransaction rolls back cleanly with real StageManager")
    func redLine4AndSavedSetupUndoWithRealStageManager() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-workspace-undo-sm")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaFrame: CGRect(x: 0, y: 24, width: 1440, height: 876),
            isMain: true
        )
        let originalFrame = CGRect(x: 80, y: 80, width: 600, height: 420)
        let win1 = M6ContinuityFixtures.makeTrackedWindow(
            id: 401,
            pid: 950,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "WorkspaceWin",
            frame: originalFrame,
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let smHarness = M2StageTestFixtures.makeStageHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [win1]
        )
        try await smHarness.manager.bootstrap()
        let originalStageID = try #require(smHarness.manager.activeStageID)

        let launcher = FakeWorkspaceAppLauncher(initiallyRunning: ["com.apple.Terminal"])
        let scriptExec = FakeAppleScriptExecutor()
        scriptExec.setDefaultResult(AppleScriptExecutionResult(stdout: "", stderr: "", terminationStatus: 0))

        let clock = smHarness.clock
        let engine = WorkspaceRestoreEngine(
            stageCoordinator: smHarness.manager,
            topologyProvider: smHarness.topologyProvider,
            windowTracker: smHarness.windowTracker,
            windowAccessibility: smHarness.windowAccessibility,
            desktopExposure: smHarness.desktopExposure,
            nativeSpaceCoordinator: smHarness.nativeSpaceCoordinator,
            eligibility: FakeWindowLayoutEligibility(),
            appLauncher: launcher,
            browserScripting: BrowserTabScripting(executor: scriptExec),
            now: { clock.now }
        )

        let targetFrame = CGRect(x: 20, y: 40, width: 1200, height: 700)
        let setup = SavedSetupRecord(
            name: "Restored Workspace",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [primary]),
            stages: [
                SavedSetupStageRecord(
                    name: "New Workspace Stage",
                    mode: .native,
                    displayKey: primary.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "com.apple.Terminal",
                            appName: "Terminal",
                            titlePattern: "WorkspaceWin",
                            frame: PersistedRect(targetFrame),
                            browserTabs: [
                                SavedBrowserTabGroupRecord(
                                    browserBundleID: "com.apple.Safari",
                                    windowTitle: "Docs",
                                    tabs: [SavedBrowserTabRecord(urlString: "https://apple.com", title: "Apple", isActive: true)]
                                )
                            ]
                        )
                    ]
                )
            ]
        )

        // Activate Mission Control -> Red Line 4 defers stage assignment, SkyLight stash/restore, frame writes & stage switch.
        smHarness.desktopExposure.setActiveState(.missionControl)
        let pausedResult = try await engine.restore(setup)
        #expect(pausedResult.wasFrameApplyPaused)
        #expect(pausedResult.appliedFrameCount == 0)
        #expect(pausedResult.matchedWindowCount == 1)
        #expect(pausedResult.createdStageIDs.count == 1)
        #expect(pausedResult.browserRestoreOutcomes == [.restored(bundleID: "com.apple.Safari", windowTitle: "Docs", tabCount: 1)])
        #expect(smHarness.windowAccessibility.operations.isEmpty)
        #expect(try smHarness.stashJournal.pendingRescueEntries().isEmpty)
        #expect(smHarness.skyLight.snapshot().privateSpaces.isEmpty)
        #expect(smHarness.skyLight.snapshot().disableUpdateCount == 0)
        #expect(smHarness.manager.stageContaining(windowID: win1.windowID)?.id == originalStageID)
        #expect(smHarness.manager.activeStageID == originalStageID)
        #expect(engine.hasPendingDeferredFrameRestore)

        // End Mission Control -> resumeDeferredRestoreIfReady assigns window, applies frames & switches stage.
        smHarness.desktopExposure.setActiveState(.none)
        let resumedCount = try await engine.resumeDeferredRestoreIfReady()
        #expect(resumedCount == 1)
        #expect(!engine.hasPendingDeferredFrameRestore)
        #expect(smHarness.manager.stageContaining(windowID: win1.windowID)?.id == pausedResult.restoredStageIDs[0])
        #expect(smHarness.windowAccessibility.operations.contains(.applyFrame(win1.windowID, targetFrame, false)))
        #expect(smHarness.manager.activeStageID == pausedResult.restoredStageIDs[0])

        // Undo while Show Desktop is active -> deferred by Red Line 4.
        smHarness.windowAccessibility.clear()
        smHarness.desktopExposure.setActiveState(.showDesktop)
        let deferredUndo = try await engine.undoLastRestore()
        #expect(deferredUndo?.deferredForRedLine4 == true)
        #expect(smHarness.windowAccessibility.operations.isEmpty)

        // End Show Desktop -> Undo restores originalFrame, returns win1 to originalStageID, switches active stage, and deletes created stage.
        smHarness.desktopExposure.setActiveState(.none)
        let undoResult = try await engine.undoLastRestore()
        #expect(undoResult?.deferredForRedLine4 == false)
        #expect(undoResult?.restoredFrameCount == 1)
        #expect(undoResult?.removedCreatedStageCount == 1)
        #expect(undoResult?.restoredActiveStageID == originalStageID)
        #expect(smHarness.windowAccessibility.operations.contains(.applyFrame(win1.windowID, originalFrame, false)))
        #expect(smHarness.manager.activeStageID == originalStageID)
        #expect(smHarness.manager.stages.count == 1)
        #expect(smHarness.manager.stageContaining(windowID: win1.windowID)?.id == originalStageID)

        // Second undo throws alreadyRolledBack.
        await #expect(throws: SavedSetupUndoError.self) {
            _ = try await engine.undoLastRestore()
        }
    }

    @MainActor
    @Test("WorkspaceRestoreEngine matches bundleIdentifier case-insensitively and auto-resumes when DesktopExposure ends")
    func caseInsensitiveBundleIDAndAutoExposureResumeInWorkspaceRestore() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "m6-case-auto-resume")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            safeAreaFrame: CGRect(x: 0, y: 24, width: 1440, height: 876),
            isMain: true
        )
        let liveWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 701,
            pid: 980,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "AutoResumeShell",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )

        let harness = try M6ContinuityFixtures.makeWorkspaceHarness(
            tempDir: tempDir,
            monitors: [primary],
            initialWindows: [liveWin]
        )
        harness.appLauncher.setRunning(true, bundleIdentifier: "COM.APPLE.TERMINAL")

        let targetFrame = CGRect(x: 40, y: 40, width: 1000, height: 700)
        let setup = SavedSetupRecord(
            name: "UpperCaseBundle",
            displayTopology: ContinuityTopologyResolver.makeTopologyRecords(from: [primary]),
            stages: [
                SavedSetupStageRecord(
                    name: "UpperStage",
                    mode: .native,
                    displayKey: primary.stableKey,
                    windows: [
                        SavedSetupWindowRecord(
                            bundleIdentifier: "COM.APPLE.TERMINAL",
                            appName: "Terminal",
                            titlePattern: "AutoResumeShell",
                            frame: PersistedRect(targetFrame)
                        )
                    ]
                )
            ]
        )

        harness.desktopExposure.setActiveState(.showDesktop)
        let pausedResult = try await harness.restoreEngine.restore(setup)
        #expect(pausedResult.matchedWindowCount == 1)
        #expect(pausedResult.wasFrameApplyPaused)
        #expect(pausedResult.appliedFrameCount == 0)
        #expect(harness.frameApplier.operations.isEmpty)
        #expect(harness.stageCoordinator.moveCalls.isEmpty)
        #expect(harness.restoreEngine.hasPendingDeferredFrameRestore)

        // Ending exposure triggers WorkspaceRestoreEngine's DesktopExposureProviding observer automatically.
        harness.desktopExposure.setActiveState(.none)
        await harness.restoreEngine.waitForPendingExposureResume()
        await Task.yield()

        #expect(!harness.restoreEngine.hasPendingDeferredFrameRestore)
        #expect(harness.stageCoordinator.moveCalls.count == 1)
        #expect(harness.frameApplier.operations.contains(.applyFrame(liveWin.windowID, targetFrame, false)))
        #expect(harness.stageCoordinator.activeStageID == pausedResult.restoredStageIDs[0])
    }
}
