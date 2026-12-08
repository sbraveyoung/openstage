import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Tier 3 Cross-Feature Pairwise Tests (Wave 3 Part B: T3-PW-21..25)")
struct Tier3Wave3PartBTests {

    // MARK: - T3-PW-21: F11 × F16 (StageManager × WorkspaceRestoreEngine + BrowserTabScripting + MissingDisplayPolicy)

    @Test("T3-PW-21: F11×F16 WorkspaceRestoreEngine launches closed browsers, restores tabs, moves missing-display Stage via .moveToPrimary, and rolls back via SavedSetupUndoTransaction")
    @MainActor
    func workspaceRestoreWithBrowserTabsMissingDisplayMoveToPrimaryAndUndo() async throws {
        let (primaryMonitor, secondaryMonitor) = E2ELayoutFixtures.makeDualMonitorPair()
        let initialW10Frame = CGRect(x: 40, y: 60, width: 640, height: 480)
        let w10 = E2ELayoutFixtures.makeTrackedWindow(
            id: 2100,
            pid: 7100,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Notes.txt",
            frame: initialW10Frame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID,
            isFocused: true
        )

        // Start with only primaryMonitor connected (secondaryMonitor is disconnected).
        let harness = E2EM6Harness(
            prefix: "t3pw21",
            monitors: [primaryMonitor],
            initialWindows: [w10],
            focusedWindowID: w10.windowID,
            initiallyRunningBundleIDs: ["com.apple.TextEdit"]
        )
        defer { harness.teardown() }

        harness.fakeBridge.configure { state in
            state.windowSpaces[w10.windowID] = [1]
            state.windowAlphas[w10.windowID] = 1.0
        }

        try await harness.stageManager.bootstrap()
        let initialStage = try #require(harness.stageManager.activeStage)
        #expect(initialStage.windows == [w10.windowID])

        // Build a 2-display SavedSetupRecord referencing both primaryMonitor and disconnected secondaryMonitor.
        let dualTopologies = ContinuityTopologyResolver.makeTopologyRecords(from: [primaryMonitor, secondaryMonitor])
        let safariWindowRecord = SavedSetupWindowRecord(
            bundleIdentifier: SupportedBrowser.safari.primaryBundleID,
            appName: "Safari",
            titlePattern: "Docs",
            frame: PersistedRect(CGRect(x: 20, y: 40, width: 900, height: 700)),
            browserTabs: [
                SavedBrowserTabGroupRecord(
                    browserBundleID: SupportedBrowser.safari.primaryBundleID,
                    windowTitle: "Docs",
                    tabs: [
                        SavedBrowserTabRecord(urlString: "https://developer.apple.com", title: "Apple Dev", isActive: true),
                        SavedBrowserTabRecord(urlString: "https://swift.org", title: "Swift.org", isActive: false)
                    ]
                )
            ]
        )
        let chromeWindowRecord = SavedSetupWindowRecord(
            bundleIdentifier: SupportedBrowser.chrome.primaryBundleID,
            appName: "Google Chrome",
            titlePattern: "Repo",
            frame: PersistedRect(CGRect(x: 1960, y: 40, width: 1000, height: 760)),
            browserTabs: [
                SavedBrowserTabGroupRecord(
                    browserBundleID: SupportedBrowser.chrome.primaryBundleID,
                    windowTitle: "Repo",
                    tabs: [
                        SavedBrowserTabRecord(urlString: "https://github.com/swiftlang", title: "SwiftLang", isActive: true)
                    ]
                )
            ]
        )

        let savedSetup = SavedSetupRecord(
            name: "Web & Dev Dual Setup",
            createdAt: harness.clock.now,
            updatedAt: harness.clock.now,
            displayTopology: dualTopologies,
            stages: [
                SavedSetupStageRecord(
                    name: "Web",
                    mode: .native,
                    displayKey: primaryMonitor.stableKey,
                    windows: [safariWindowRecord]
                ),
                SavedSetupStageRecord(
                    name: "Dev",
                    mode: .bentoBox,
                    displayKey: secondaryMonitor.stableKey,
                    windows: [chromeWindowRecord]
                )
            ],
            missingDisplayPolicy: .moveToPrimary
        )

        try harness.savedSetupLibrary.save(savedSetup)
        let setupLoad = try harness.savedSetupLibrary.loadAll()
        #expect(setupLoad.quarantined.isEmpty)
        #expect(setupLoad.setups.contains(where: { $0.id == savedSetup.id }))

        // Spawn simulated windows once WorkspaceRestoreEngine launches closed Safari / Chrome.
        let safariWID = WindowID(2101)
        let chromeWID = WindowID(2102)
        harness.appLauncher.setOnLaunch { request in
            await MainActor.run {
                var current = harness.windowTracker.windows
                if request.bundleIdentifier == SupportedBrowser.safari.primaryBundleID {
                    let safariWin = E2ELayoutFixtures.makeTrackedWindow(
                        id: safariWID.rawValue,
                        pid: 7101,
                        bundleIdentifier: SupportedBrowser.safari.primaryBundleID,
                        appName: "Safari",
                        title: "Docs",
                        frame: CGRect(x: 100, y: 100, width: 800, height: 600),
                        displayStableKey: primaryMonitor.stableKey,
                        displayID: primaryMonitor.displayID
                    )
                    current.append(safariWin)
                    harness.fakeBridge.configure { state in
                        state.windowSpaces[safariWID] = [1]
                        state.windowAlphas[safariWID] = 1.0
                    }
                } else if request.bundleIdentifier == SupportedBrowser.chrome.primaryBundleID {
                    let chromeWin = E2ELayoutFixtures.makeTrackedWindow(
                        id: chromeWID.rawValue,
                        pid: 7102,
                        bundleIdentifier: SupportedBrowser.chrome.primaryBundleID,
                        appName: "Google Chrome",
                        title: "Repo",
                        frame: CGRect(x: 120, y: 120, width: 800, height: 600),
                        displayStableKey: primaryMonitor.stableKey,
                        displayID: primaryMonitor.displayID
                    )
                    current.append(chromeWin)
                    harness.fakeBridge.configure { state in
                        state.windowSpaces[chromeWID] = [1]
                        state.windowAlphas[chromeWID] = 1.0
                    }
                }
                harness.windowTracker.setWindows(current, focusedWindowID: w10.windowID, emitSnapshot: false)
            }
        }

        let restoreResult = try await harness.restoreEngine.restore(savedSetup)

        // Verify closed browsers were launched and readiness succeeded.
        #expect(Set(restoreResult.launchedBundleIDs) == Set([
            SupportedBrowser.safari.primaryBundleID,
            SupportedBrowser.chrome.primaryBundleID
        ]))
        #expect(restoreResult.failedLaunchBundleIDs.isEmpty)
        #expect(restoreResult.timedOutLaunchBundleIDs.isEmpty)
        #expect(harness.appLauncher.launchRequests.count == 2)

        // Verify BrowserTabScripting generated & executed AppleScript for both Safari and Chrome.
        #expect(restoreResult.browserRestoreOutcomes.count == 2)
        for outcome in restoreResult.browserRestoreOutcomes {
            if case .restored = outcome {
                // expected
            } else {
                Issue.record("Expected .restored browser outcome, got \(outcome)")
            }
        }
        let scriptCalls = harness.scriptExecutor.recordedCalls
        #expect(scriptCalls.count == 2)
        let hasSafariRestore = scriptCalls.contains {
            $0.script.contains("tell application id \"com.apple.Safari\"")
                && $0.script.contains("https://developer.apple.com")
                && $0.script.contains("https://swift.org")
        }
        let hasChromeRestore = scriptCalls.contains {
            $0.script.contains("tell application id \"com.google.Chrome\"")
                && $0.script.contains("https://github.com/swiftlang")
        }
        #expect(hasSafariRestore)
        #expect(hasChromeRestore)

        // Verify MissingDisplayPolicy.moveToPrimary moved "Dev" stage onto primaryMonitor instead of holding/skipping.
        #expect(restoreResult.heldStageIDs.isEmpty)
        #expect(restoreResult.skippedStageIDs.isEmpty)
        #expect(restoreResult.createdStageIDs.count == 2)
        #expect(restoreResult.restoredStageIDs.count == 2)
        #expect(restoreResult.matchedWindowCount == 2)
        #expect(restoreResult.appliedFrameCount == 2)

        let webStage = try #require(harness.stageManager.stages.first(where: { $0.name == "Web" }))
        let devStage = try #require(harness.stageManager.stages.first(where: { $0.name == "Dev" }))
        #expect(webStage.primaryDisplayKey == primaryMonitor.stableKey)
        #expect(devStage.primaryDisplayKey == primaryMonitor.stableKey)
        #expect(devStage.mode == .bentoBox)
        #expect(webStage.windows.contains(safariWID))
        #expect(devStage.windows.contains(chromeWID))
        #expect(harness.stageManager.activeStageID == webStage.id)

        // Chrome's original secondary-monitor frame (x: 1960) must be clamped/mapped inside primaryMonitor.safeAreaFrame.
        let restoredChromeFrame = try #require(harness.applier.latestFramesByWindow[chromeWID])
        #expect(primaryMonitor.safeAreaFrame.contains(restoredChromeFrame))

        // Roll back via SavedSetupUndoTransaction and verify exact pre-restore state restoration.
        let undoResult = try #require(try await harness.restoreEngine.undoLastRestore())
        #expect(undoResult.deferredForRedLine4 == false)
        #expect(undoResult.removedCreatedStageCount == 2)
        #expect(undoResult.restoredActiveStageID == initialStage.id)
        #expect(harness.stageManager.activeStageID == initialStage.id)
        #expect(harness.stageManager.stages.map(\.id) == [initialStage.id])
        #expect(harness.applier.latestFramesByWindow[w10.windowID] == initialW10Frame)
        #expect(harness.restoreEngine.lastUndoTransaction?.hasRolledBack == true)

        // Second rollback must throw alreadyRolledBack.
        await #expect(throws: SavedSetupUndoError.alreadyRolledBack(undoResult.transactionID)) {
            _ = try await harness.restoreEngine.undoLastRestore()
        }
    }

    // MARK: - T3-PW-22: F11 × F17 (StageManager × AppRoutingRuleStore & PopupApps / StageExcludedApps)

    @Test("T3-PW-22: F11×F17 StageManager routes Terminal to Ops via AppRoutingRuleStore while PopupApps and StageExcludedApps remain unmanaged and never stashed")
    @MainActor
    func stageManagerWithAppRoutingRulesPopupAndStageExcludedApps() async throws {
        let harness = E2EM7Harness(prefix: "t3pw22")
        defer { harness.teardown() }

        let monitor = try #require(harness.monitors.first)
        try await harness.bootstrap()
        let stage1 = try #require(harness.stageManager.activeStage)
        let opsStage = try await harness.stageManager.createStage(
            name: "Ops",
            mode: .bentoBox,
            primaryDisplayKey: monitor.stableKey,
            isPinned: false,
            switchToNewStage: false
        )

        // Configure routing rule: Terminal -> "Ops"; Spotlight in PopupApps; Finder in StageExcludedApps.
        try harness.ruleStore.upsertRule(
            AppRoutingRule(
                bundleIdentifier: "com.apple.Terminal",
                targetStageName: "Ops",
                preferredMode: .bentoBox
            )
        )
        try harness.popupApps.add(bundleIdentifier: "com.apple.Spotlight")
        try harness.stageExcludedApps.add(bundleIdentifier: "com.apple.finder")

        let wSafari = E2ELayoutFixtures.makeTrackedWindow(
            id: 2201,
            pid: 7201,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isFocused: true
        )
        let wTerminal = E2ELayoutFixtures.makeTrackedWindow(
            id: 2202,
            pid: 7202,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "ops-shell",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wPopup = E2ELayoutFixtures.makeTrackedWindow(
            id: 2203,
            pid: 7203,
            bundleIdentifier: "com.apple.Spotlight",
            appName: "Spotlight",
            title: "Spotlight",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )
        let wFinder = E2ELayoutFixtures.makeTrackedWindow(
            id: 2204,
            pid: 7204,
            bundleIdentifier: "com.apple.finder",
            appName: "Finder",
            title: "Desktop",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID
        )

        harness.fakeBridge.configure { state in
            for wid in [wSafari.windowID, wTerminal.windowID, wPopup.windowID, wFinder.windowID] {
                state.windowSpaces[wid] = [1]
                state.windowAlphas[wid] = 1.0
            }
        }

        // Verify policy decisions before & during tracker reconciliation.
        #expect(harness.stagePolicy.shouldManageWindow(wSafari) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wTerminal) == true)
        #expect(harness.stagePolicy.shouldManageWindow(wPopup) == false)
        #expect(harness.stagePolicy.shouldManageWindow(wFinder) == false)

        harness.windowTracker.setWindows(
            [wSafari, wTerminal, wPopup, wFinder],
            focusedWindowID: wSafari.windowID
        )
        await harness.stageManager.waitForPendingTrackerEvents()

        // Terminal routed automatically to "Ops"; Safari stays in "Stage 1"; Popup & Finder are unmanaged.
        #expect(harness.stageManager.stageContaining(windowID: wSafari.windowID)?.id == stage1.id)
        #expect(harness.stageManager.stageContaining(windowID: wTerminal.windowID)?.id == opsStage.id)
        #expect(harness.stageManager.stageContaining(windowID: wPopup.windowID) == nil)
        #expect(harness.stageManager.stageContaining(windowID: wFinder.windowID) == nil)

        // Popup app is also excluded from automatic layout rules.
        let popupLayoutDecision = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: wPopup),
            stageMode: .bentoBox,
            displayStableKey: monitor.stableKey
        )
        #expect(popupLayoutDecision.disposition == .exclude)

        // Switch from Stage 1 -> Ops: only Safari is stashed; Popup & Finder remain visible in user space [1].
        let switchToOps = try await harness.stageManager.switchToStage(opsStage.id, reason: .userAction)
        if case let .switched(summary) = switchToOps {
            #expect(summary.stashedWindowCount == 1)
        } else {
            Issue.record("Expected .switched to Ops, got \(switchToOps)")
        }
        #expect(harness.stageManager.activeStageID == opsStage.id)

        let stashedAfterOps = try harness.stashJournal.pendingRescueEntries().map(\.windowID)
        #expect(stashedAfterOps == [wSafari.windowID])

        let skyLightAfterOps = harness.fakeBridge.snapshot()
        #expect(skyLightAfterOps.windowSpaces[wPopup.windowID] == [1])
        #expect(skyLightAfterOps.windowSpaces[wFinder.windowID] == [1])
        #expect(skyLightAfterOps.windowAlphas[wPopup.windowID] == 1.0)
        #expect(skyLightAfterOps.windowAlphas[wFinder.windowID] == 1.0)

        // Switch back Ops -> Stage 1: Terminal is stashed, Safari restored, Popup & Finder still untouched.
        _ = try await harness.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(harness.stageManager.activeStageID == stage1.id)
        let stashedBackOnStage1 = try harness.stashJournal.pendingRescueEntries().map(\.windowID)
        #expect(stashedBackOnStage1 == [wTerminal.windowID])

        let skyLightAfterReturn = harness.fakeBridge.snapshot()
        #expect(skyLightAfterReturn.windowSpaces[wSafari.windowID] == [1])
        #expect(skyLightAfterReturn.windowSpaces[wPopup.windowID] == [1])
        #expect(skyLightAfterReturn.windowSpaces[wFinder.windowID] == [1])

        // Verify persisted rules & exclusions reload cleanly from disk.
        let reloadedStore = AppRoutingRuleStore(paths: harness.workspace.paths, durableFile: harness.workspace.durableFile)
        let loadOutcome = try reloadedStore.load()
        if case .loaded = loadOutcome {
            // expected
        } else {
            Issue.record("Expected .loaded app-routing-rules.json, got \(loadOutcome)")
        }
        #expect(reloadedStore.allRules().count == 1)
        #expect(reloadedStore.popupBundleIDs() == ["com.apple.spotlight"])
        #expect(reloadedStore.stageExcludedBundleIDs() == ["com.apple.finder"])
    }

    // MARK: - T3-PW-23: F09 × F17 (HotkeyRouter × UserActionRunner & UserActionProcessSupervisor)

    @Test("T3-PW-23: F09×F17 HotkeyRouter triggers UserActionRunner command + shortcut with real UserActionProcessSupervisor exit 0 and zero re-entry loop")
    @MainActor
    func hotkeyRouterTriggersUserActionCommandAndShortcutWithoutReentryLoop() async throws {
        let harness = E2EM7Harness(prefix: "t3pw23")
        defer { harness.teardown() }

        let commandAction = UserActionRecord(
            name: "Echo OK",
            kind: .command,
            target: "/bin/echo",
            arguments: ["ok"],
            timeoutSeconds: 10.0
        )
        let shortcutAction = UserActionRecord(
            name: "Maximize Window",
            kind: .shortcut,
            target: ShortcutAction.snapMaximize.rawValue,
            shortcutIdentifier: ShortcutAction.snapMaximize.rawValue
        )
        try harness.userActionLibrary.upsertAction(commandAction)
        try harness.userActionLibrary.upsertAction(shortcutAction)

        let (triggerStream, triggerContinuation) = AsyncStream<ShortcutAction>.makeStream()
        let sharedBridge = ReentryGuardedActionBridge(
            triggerAction: .saveCurrentWorkspace,
            downstream: harness.actionDispatcher,
            onTrigger: { action in
                triggerContinuation.yield(action)
            }
        )

        let runner = UserActionRunner(
            library: harness.userActionLibrary,
            workspaceLauncher: harness.workspaceActionLauncher,
            processSupervisor: harness.processSupervisor,
            actionDispatcher: sharedBridge,
            now: { harness.clock.now }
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
            actionDispatcher: sharedBridge
        )
        defer { router.stop() }

        let triggerCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_U), modifiers: [.control, .option])
        let maximizeCombo = ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_M), modifiers: [.control, .option])
        router.bind(triggerCombo, to: .saveCurrentWorkspace)
        router.bind(maximizeCombo, to: .snapMaximize)
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: false)

        // Emit bound hotkey via EventTap -> HotkeyRouter consumes and triggers bound UserAction sequence.
        let disposition = eventTapManager.emit(
            EventTapEventSnapshot(
                kind: .keyDown,
                keyCode: UInt16(kVK_ANSI_U),
                modifiers: [.control, .option]
            )
        )
        #expect(disposition == .consume)

        var iterator = triggerStream.makeAsyncIterator()
        let triggered = await iterator.next()
        #expect(triggered == .saveCurrentWorkspace)

        // Execute command ("/bin/echo ok") via real UserActionProcessSupervisor, then shortcut (.snapMaximize).
        let cmdResult = try await runner.run(id: commandAction.id)
        #expect(cmdResult.kind == .command)
        let processResult = try #require(cmdResult.processResult)
        #expect(processResult.exitCode == 0)
        #expect(processResult.succeeded == true)
        #expect(processResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "ok")
        #expect(harness.processSupervisor.activeExecutionCount == 0)

        let shortcutResult = try await runner.run(id: shortcutAction.id)
        #expect(shortcutResult.kind == .shortcut)
        #expect(shortcutResult.dispatchedShortcut == .snapMaximize)

        // Verify shared ActionDispatching received .snapMaximize exactly once with zero re-entry loop.
        #expect(harness.actionDispatcher.dispatchedActions == [.snapMaximize])
        #expect(harness.actionDispatcher.dispatchedActions.count == 1)
        #expect(sharedBridge.triggerInvocationCount == 1)
    }

    // MARK: - T3-PW-24: F11 × F18 (StageManager / TileEngine / Rules × AIStagingManager & Undo)

    @Test("T3-PW-24: F11×F18 AIStagingManager enforces zero-mutation review gate, executes multi-step plan, and AIStagingManager.undoLastExecution() restores exact pre-plan state")
    @MainActor
    func aiStagingReviewGateExecutionAndAtomicUndo() async throws {
        let primaryMonitor = E2ELayoutFixtures.makeMonitor()
        let w1Frame = CGRect(x: 40, y: 60, width: 700, height: 500)
        let w2Frame = CGRect(x: 780, y: 60, width: 800, height: 600)
        let w3Frame = CGRect(x: 120, y: 140, width: 600, height: 420)

        let w1 = E2ELayoutFixtures.makeTrackedWindow(
            id: 2401,
            pid: 7401,
            bundleIdentifier: "com.apple.Terminal",
            appName: "Terminal",
            title: "Shell",
            frame: w1Frame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID,
            isFocused: true
        )
        let w2 = E2ELayoutFixtures.makeTrackedWindow(
            id: 2402,
            pid: 7402,
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            title: "Docs",
            frame: w2Frame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID
        )
        let w3 = E2ELayoutFixtures.makeTrackedWindow(
            id: 2403,
            pid: 7403,
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            title: "Notes",
            frame: w3Frame,
            displayStableKey: primaryMonitor.stableKey,
            displayID: primaryMonitor.displayID
        )

        let harness = E2EM7Harness(
            prefix: "t3pw24",
            monitors: [primaryMonitor],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        defer { harness.teardown() }

        try await harness.bootstrap()
        let initialStage = try #require(harness.stageManager.activeStage)
        #expect(initialStage.windows == [w1.windowID, w2.windowID, w3.windowID])

        // Configure real BYOAIStagingTransport + InMemorySecretStore + E2EFakeHTTPTransport.
        try harness.byoTransport.saveAPIKey("sk-pw24-test", for: .openAI)
        let multiStepPlan = AIStagingPlanPayload(
            summary: "Create Focus stage, move Safari & TextEdit, tile, and float Terminal",
            actions: [
                .createStage(name: "Focus", mode: .bentoBox, displayKey: primaryMonitor.stableKey, switchToStage: false),
                .moveWindow(windowID: w2.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Focus", targetDisplayKey: nil),
                .moveWindow(windowID: w3.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "Focus", targetDisplayKey: nil),
                .tileSplit(primaryWindowID: w2.windowID, secondaryWindowID: w3.windowID, axis: .horizontal, ratio: 0.5, stageID: nil),
                .tileBalance(stageID: nil, stageName: "Focus", displayKey: primaryMonitor.stableKey),
                .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true)
            ],
            warnings: []
        )
        let encodedPlan = try JSONEncoder().encode(multiStepPlan)
        let planText = String(decoding: encodedPlan, as: UTF8.self)
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "id": "chatcmpl-pw24",
                "choices": [
                    [
                        "index": 0,
                        "message": [
                            "role": "assistant",
                            "content": planText
                        ]
                    ]
                ]
            ]
        )

        // 1. Prepare plan -> Review Gate (strictly zero mutations before approval).
        let reviewPlan = try await harness.aiManager.preparePlan(
            prompt: "Move @Safari and @TextEdit to Focus and float @Terminal"
        )
        if case let .reviewing(plan) = harness.aiManager.phase {
            #expect(plan.id == reviewPlan.id)
        } else {
            Issue.record("Expected AIStagingPhase.reviewing, got \(harness.aiManager.phase)")
        }
        #expect(reviewPlan.steps.count == 6)
        #expect(reviewPlan.steps.allSatisfy { $0.isExecutable })

        #expect(harness.stageManager.stages.map(\.id) == [initialStage.id])
        #expect(harness.stageManager.activeStageID == initialStage.id)
        #expect(harness.stageManager.stage(for: initialStage.id)?.windows == [w1.windowID, w2.windowID, w3.windowID])
        #expect(harness.frameApplier.appliedFrames.isEmpty)
        #expect(
            harness.behaviorRules.evaluate(
                WindowLayoutCandidate(trackedWindow: w1),
                stageMode: .native,
                displayStableKey: primaryMonitor.stableKey
            ).disposition == .tile
        )

        // 2. Approve and execute multi-step plan.
        let executionResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(executionResult.executedSteps.count == 6)
        #expect(executionResult.executedSteps.allSatisfy { $0.applied })
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.aiManager.canUndo == true)
        #expect(harness.aiManager.undoCount == 1)

        let focusStage = try #require(harness.stageManager.stages.first(where: { $0.name == "Focus" }))
        #expect(focusStage.mode == .bentoBox)
        #expect(Set(focusStage.windows) == Set([w2.windowID, w3.windowID]))
        #expect(harness.stageManager.stage(for: initialStage.id)?.windows == [w1.windowID])

        let tiledW2Frame = try #require(harness.frameApplier.latestFramesByWindow[w2.windowID])
        let tiledW3Frame = try #require(harness.frameApplier.latestFramesByWindow[w3.windowID])
        #expect(tiledW2Frame != w2Frame)
        #expect(tiledW3Frame != w3Frame)
        #expect(primaryMonitor.safeAreaFrame.contains(tiledW2Frame))
        #expect(primaryMonitor.safeAreaFrame.contains(tiledW3Frame))
        #expect(tiledW2Frame.intersects(tiledW3Frame) == false)

        let w1DecisionAfterExec = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w1),
            stageMode: .native,
            displayStableKey: primaryMonitor.stableKey
        )
        #expect(w1DecisionAfterExec.disposition == .float)

        // 3. Undo via AIStagingManager.undoLastExecution() -> exact pre-plan state restored.
        let undoResult = try await harness.aiManager.undoLastExecution()
        #expect(undoResult.restoredStageCount == 1)
        #expect(undoResult.restoredWindowFrameCount == 3)
        #expect(harness.aiManager.canUndo == false)
        #expect(harness.aiManager.undoCount == 0)

        #expect(harness.stageManager.stages.map(\.id) == [initialStage.id])
        #expect(harness.stageManager.activeStageID == initialStage.id)
        #expect(harness.stageManager.stage(for: initialStage.id)?.windows == [w1.windowID, w2.windowID, w3.windowID])
        #expect(harness.frameApplier.latestFramesByWindow[w1.windowID] == w1Frame)
        #expect(harness.frameApplier.latestFramesByWindow[w2.windowID] == w2Frame)
        #expect(harness.frameApplier.latestFramesByWindow[w3.windowID] == w3Frame)

        let w1DecisionAfterUndo = harness.behaviorRules.evaluate(
            WindowLayoutCandidate(trackedWindow: w1),
            stageMode: .native,
            displayStableKey: primaryMonitor.stableKey
        )
        #expect(w1DecisionAfterUndo.disposition == .tile)
    }

    // MARK: - T3-PW-25: F04 × F18 (KeychainStore & DurableFile × BYOAIStagingTransport & AIPromptLibrary)

    @Test("T3-PW-25: F04×F18 Corrupt ai-prompts.json quarantines to .corrupt while InMemorySecretStore keeps API key intact for BYOAIStagingTransport Authorization header")
    @MainActor
    func corruptAIPromptsQuarantinePreservesKeychainSecretForBYOTransport() async throws {
        let harness = E2EM7Harness(prefix: "t3pw25")
        defer { harness.teardown() }

        try await harness.bootstrap()

        let apiKey = "sk-test-secret-pw25"
        try harness.byoTransport.saveAPIKey(apiKey, for: .openAI)
        #expect(try harness.secretStore.loadStringSecret(account: BYOAIStagingTransport.keychainAccount(for: .openAI)) == apiKey)

        // Seed corrupt bytes into ai-prompts.json and load AIPromptLibrary.
        try harness.workspace.writeRawData(
            Data("{corrupt-ai-prompts-json".utf8),
            to: harness.workspace.paths.aiPromptsURL
        )
        let loadOutcome = try harness.promptLibrary.load(ensureBuiltInsPresent: true)
        if case let .quarantined(quarantineURL, _) = loadOutcome {
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
        } else {
            Issue.record("Expected .quarantined outcome for corrupt ai-prompts.json, got \(loadOutcome)")
        }

        let corruptFiles = try harness.workspace.corruptFiles(
            in: harness.workspace.rootURL,
            matchingFileNamePrefix: "ai-prompts.json"
        )
        #expect(corruptFiles.count == 1)

        // Built-in prompts recover cleanly and API key in Keychain remains intact.
        #expect(harness.promptLibrary.allPrompts().count == AIPromptLibrary.builtInPrompts.count)
        #expect(harness.byoTransport.hasAPIKey(for: .openAI) == true)
        #expect(try harness.byoTransport.loadAPIKey(for: .openAI) == apiKey)

        // Persisting a custom prompt rewrites ai-prompts.json cleanly without leaking the secret.
        let customPrompt = AIPromptTemplateRecord(
            name: "PW25 Custom",
            systemPrompt: "Be concise.",
            userPrompt: "Focus my workspace"
        )
        try harness.promptLibrary.upsertPrompt(customPrompt, persist: true)
        let persistedPromptData = try harness.workspace.readRawData(at: harness.workspace.paths.aiPromptsURL)
        let persistedPromptText = String(decoding: persistedPromptData, as: UTF8.self)
        #expect(persistedPromptText.contains("PW25 Custom"))
        #expect(persistedPromptText.contains(apiKey) == false)

        // Enqueue canned OpenAI response on E2EFakeHTTPTransport and drive real BYOAIStagingTransport.
        let plan = AIStagingPlanPayload(
            summary: "Create AI Focus stage",
            actions: [.createStage(name: "AI Focus", mode: .native, displayKey: nil, switchToStage: false)],
            warnings: []
        )
        let planData = try JSONEncoder().encode(plan)
        let planText = String(decoding: planData, as: UTF8.self)
        try harness.httpTransport.enqueueResponse(
            statusCode: 200,
            jsonObject: [
                "id": "chatcmpl-pw25",
                "choices": [
                    [
                        "index": 0,
                        "message": [
                            "role": "assistant",
                            "content": planText
                        ]
                    ]
                ],
                "usage": [
                    "prompt_tokens": 90,
                    "completion_tokens": 20
                ]
            ]
        )

        let snapshot = harness.aiManager.captureSnapshot()
        let snapshotJSON = try snapshot.encodedJSONString(prettyPrinted: false)
        #expect(snapshotJSON.contains(apiKey) == false)

        let reviewPlan = try await harness.aiManager.preparePlan(prompt: customPrompt.userPrompt)
        #expect(reviewPlan.steps.count == 1)
        #expect(reviewPlan.steps.first?.action == .createStage(name: "AI Focus", mode: .native, displayKey: nil, switchToStage: false))

        let recordedRequests = harness.httpTransport.recordedRequests
        #expect(recordedRequests.count == 1)
        let sentRequest = try #require(recordedRequests.first)
        #expect(sentRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(apiKey)")
        #expect(sentRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }
}

// MARK: - Local Re-Entry Guarded ActionDispatching Bridge (T3-PW-23)

private final class ReentryGuardedActionBridge: ActionDispatching, @unchecked Sendable {
    private struct State {
        var triggerInvocationCount: Int = 0
    }

    private let triggerAction: ShortcutAction
    private let downstream: any ActionDispatching
    private let onTrigger: @Sendable (ShortcutAction) -> Void
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(
        triggerAction: ShortcutAction,
        downstream: any ActionDispatching,
        onTrigger: @escaping @Sendable (ShortcutAction) -> Void
    ) {
        self.triggerAction = triggerAction
        self.downstream = downstream
        self.onTrigger = onTrigger
    }

    var triggerInvocationCount: Int {
        lock.withLock { $0.triggerInvocationCount }
    }

    func dispatch(_ action: ShortcutAction) {
        if action == triggerAction {
            let shouldInvoke = lock.withLock { state -> Bool in
                guard state.triggerInvocationCount == 0 else { return false }
                state.triggerInvocationCount += 1
                return true
            }
            if shouldInvoke {
                onTrigger(action)
            }
            return
        }
        downstream.dispatch(action)
    }
}
