@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M7 Feature #36C — AIStagingAction (All 15), Review Gate, Rollback & Undo")
struct AIStagingManagerActionsAndUndoTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-ai-mgr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("All 19 AIStagingAction kinds encode and decode cleanly with 'type' and 'action' discriminators")
    func allFifteenActionKindsCodecRoundTrip() throws {
        #expect(AIStagingActionKind.allCases.count == 19)

        let stageID = StageID()
        let stageID2 = StageID()
        let presetID = TabbedLayoutPresetStore.bentoTrioPresetID

        let samples: [AIStagingAction] = [
            .createStage(name: "Coding", mode: .bentoBox, displayKey: "D1", switchToStage: true),
            .renameStage(stageID: stageID, stageName: "Old", newName: "New"),
            .closeStage(stageID: stageID, stageName: "Temp", moveWindowsToStageID: stageID2),
            .moveWindow(windowID: WindowID(101), appBundleID: "com.apple.Safari", windowTitle: "Docs", targetStageID: stageID2, targetStageName: nil, targetDisplayKey: "D1"),
            .focusWindow(windowID: WindowID(101), appBundleID: nil, windowTitle: nil),
            .closeWindow(windowID: WindowID(102), appBundleID: nil, windowTitle: nil),
            .minimizeWindow(windowID: WindowID(103), appBundleID: nil, windowTitle: nil),
            .setStageMode(stageID: stageID, stageName: nil, mode: .tabbedLayout),
            .snapWindow(windowID: WindowID(101), appBundleID: nil, windowTitle: nil, zone: .leftHalf, displayKey: "D1"),
            .applyBentoPreset(stageID: stageID, stageName: nil, presetID: presetID, presetName: nil),
            .tileSplit(primaryWindowID: WindowID(101), secondaryWindowID: WindowID(102), axis: .horizontal, ratio: 0.6, stageID: stageID),
            .tileBalance(stageID: stageID, stageName: nil, displayKey: "D1"),
            .launchApp(bundleIdentifier: "com.apple.Terminal", targetStageID: stageID, targetStageName: nil),
            .toggleTileIgnore(windowID: WindowID(101), appBundleID: nil, windowTitle: nil, enabled: true),
            .toggleWindowFloat(windowID: WindowID(101), appBundleID: nil, windowTitle: nil, enabled: false),
            .applyDisplayWarmPreset(preset: .eveningWarm, displayKey: "D1"),
            .startDeepWork(durationMinutes: 45, focusLabel: "Focus"),
            .stopDeepWork,
            .gatherFloatingWindows(stageID: stageID, stageName: nil)
        ]

        #expect(Set(samples.map(\.kind)).count == 19)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for sample in samples {
            let data = try encoder.encode(sample)
            let decoded = try decoder.decode(AIStagingAction.self, from: data)
            #expect(decoded == sample)
        }

        // Verify `"action"` alias + stringified windowID fallback
        let aliasJSON = #"{"action":"snapWindow","windowID":"101","zone":"rightHalf"}"#
        let decodedAlias = try decoder.decode(AIStagingAction.self, from: Data(aliasJSON.utf8))
        #expect(decodedAlias == .snapWindow(windowID: WindowID(101), appBundleID: nil, windowTitle: nil, zone: .rightHalf, displayKey: nil))
    }

    @Test("Review gate guarantees zero mutations on preparePlan and cancelPendingPlan")
    @MainActor
    func reviewGateZeroMutationUntilConfirm() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 101, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs", frame: CGRect(x: 50, y: 50, width: 700, height: 500))
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)
        try await harness.stageHarness.manager.moveWindow(w1.windowID, toStageID: s1.id)
        harness.stageHarness.windowAccessibility.clear()

        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Reorganize",
                actions: [
                    .createStage(name: "Focus", mode: .bentoBox, displayKey: nil, switchToStage: true),
                    .snapWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, zone: .leftHalf, displayKey: nil),
                    .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true)
                ]
            )
        )

        let plan = try await harness.aiManager.preparePlan(prompt: "Create Focus stage and snap Safari left")
        #expect(plan.steps.count == 3)
        #expect(harness.stageHarness.manager.stages.count == 1)
        #expect(harness.stageHarness.windowAccessibility.operations.isEmpty)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w1), stageMode: .native).disposition == .tile)

        // Cancel clears pending plan with zero mutations
        harness.aiManager.cancelPendingPlan()
        #expect(harness.aiManager.pendingPlan == nil)
        #expect(harness.aiManager.phase == .idle)
        #expect(harness.stageHarness.manager.stages.count == 1)
        #expect(harness.stageHarness.windowAccessibility.operations.isEmpty)
    }

    @Test("All 15 AIStagingAction kinds execute end-to-end and undoLastExecution atomically restores state")
    @MainActor
    func executeAllFifteenActionsAndAtomicUndo() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "UUID-1", hardwareSerial: "SN-1", index: 1)
        let f1 = CGRect(x: 40, y: 40, width: 600, height: 400)
        let f2 = CGRect(x: 680, y: 40, width: 600, height: 400)
        let f3 = CGRect(x: 100, y: 480, width: 500, height: 320)
        let f4 = CGRect(x: 700, y: 480, width: 500, height: 320)

        let w1 = M7TestFixtures.makeTrackedWindow(id: 501, bundleIdentifier: "com.apple.dt.Xcode", appName: "Xcode", title: "Editor", frame: f1, displayStableKey: monitor.stableKey)
        let w2 = M7TestFixtures.makeTrackedWindow(id: 502, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "ZSH", frame: f2, displayStableKey: monitor.stableKey)
        let w3 = M7TestFixtures.makeTrackedWindow(id: 503, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Reference", frame: f3, displayStableKey: monitor.stableKey)
        let w4 = M7TestFixtures.makeTrackedWindow(id: 504, bundleIdentifier: "com.apple.Notes", appName: "Notes", title: "Scratchpad", frame: f4, displayStableKey: monitor.stableKey)

        let harness = M7TestFixtures.makeAIStagingHarness(
            tempDir: tempDir,
            monitors: [monitor],
            initialWindows: [w1, w2, w3, w4],
            focusedWindowID: w1.windowID
        )

        let mainStage = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native, primaryDisplayKey: monitor.stableKey)
        let tempStage = try await harness.stageHarness.manager.createStage(name: "Scratch", mode: .native, primaryDisplayKey: monitor.stableKey)
        try await harness.stageHarness.manager.moveWindow(w1.windowID, toStageID: mainStage.id)
        try await harness.stageHarness.manager.moveWindow(w2.windowID, toStageID: mainStage.id)
        try await harness.stageHarness.manager.moveWindow(w3.windowID, toStageID: mainStage.id)
        try await harness.stageHarness.manager.moveWindow(w4.windowID, toStageID: tempStage.id)
        try await harness.stageHarness.manager.switchToStage(mainStage.id, reason: .userAction)
        harness.stageHarness.windowAccessibility.clear()

        // Plan covering all 19 action kinds!
        let allActions: [AIStagingAction] = [
            .createStage(name: "DeepWork", mode: .bentoBox, displayKey: monitor.stableKey, switchToStage: false),
            .renameStage(stageID: mainStage.id, stageName: nil, newName: "MainRenamed"),
            .moveWindow(windowID: w3.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "DeepWork", targetDisplayKey: nil),
            .closeStage(stageID: tempStage.id, stageName: nil, moveWindowsToStageID: mainStage.id),
            .focusWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil),
            .minimizeWindow(windowID: w4.windowID, appBundleID: nil, windowTitle: nil),
            .setStageMode(stageID: mainStage.id, stageName: nil, mode: .bentoBox),
            .snapWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, zone: .leftHalf, displayKey: monitor.stableKey),
            .applyBentoPreset(stageID: mainStage.id, stageName: nil, presetID: TabbedLayoutPresetStore.dualSplitPresetID, presetName: nil),
            .tileSplit(primaryWindowID: w1.windowID, secondaryWindowID: w2.windowID, axis: .horizontal, ratio: 0.5, stageID: mainStage.id),
            .tileBalance(stageID: mainStage.id, stageName: nil, displayKey: monitor.stableKey),
            .launchApp(bundleIdentifier: "com.apple.Music", targetStageID: nil, targetStageName: "DeepWork"),
            .toggleTileIgnore(windowID: w2.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
            .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
            .applyDisplayWarmPreset(preset: .eveningWarm, displayKey: monitor.stableKey),
            .startDeepWork(durationMinutes: 45, focusLabel: "Sprint"),
            .stopDeepWork,
            .gatherFloatingWindows(stageID: mainStage.id, stageName: nil),
            .closeWindow(windowID: w4.windowID, appBundleID: nil, windowTitle: nil)
        ]
        #expect(Set(allActions.map(\.kind)).count == 19)

        harness.fakeTransport.enqueuePlan(AIStagingPlanPayload(summary: "Full 19-action test", actions: allActions))
        let plan = try await harness.aiManager.preparePlan(prompt: "Execute all 19 operations")
        #expect(plan.steps.count == 19)
        #expect(plan.steps.allSatisfy { $0.validation.isValid })

        let execResult = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(execResult.executedSteps.count == 19)
        #expect(harness.aiManager.canUndo)
        #expect(harness.stageHarness.manager.stage(for: mainStage.id)?.name == "MainRenamed")
        #expect(harness.stageHarness.manager.stage(for: mainStage.id)?.mode == .bentoBox)
        #expect(harness.stageHarness.manager.stage(for: tempStage.id) == nil)
        #expect(harness.stageHarness.manager.stages.contains(where: { $0.name == "DeepWork" }))
        #expect(harness.presetStore.assignedPresetID(for: mainStage.id) == TabbedLayoutPresetStore.dualSplitPresetID)
        #expect(harness.fakeAppLauncher.launchedBundleIDs == ["com.apple.Music"])
        #expect(harness.stageHarness.miniaturizer.snapshot().miniaturizedWindows.contains(w4.windowID))
        #expect(harness.stageHarness.windowAccessibility.operations.contains(.close(w4.windowID)))
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w1), stageMode: .native).disposition == .float)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w2), stageMode: .native).disposition == .ignoreTile)

        // Undo atomically restores stages, names, modes, memberships, presets, behavior rules, minimizes, and frames.
        harness.stageHarness.windowAccessibility.clear()
        let undoResult = try await harness.aiManager.undoLastExecution()
        #expect(!harness.aiManager.canUndo)
        #expect(undoResult.restoredStageCount == 2)
        #expect(undoResult.restoredWindowFrameCount == 4)
        #expect(undoResult.unminiaturizedWindowCount == 1)
        #expect(!undoResult.nonReversibleSteps.isEmpty) // closeWindow, launchApp, recreated closed StageID

        #expect(harness.stageHarness.manager.stages.count == 2)
        #expect(harness.stageHarness.manager.stage(for: mainStage.id)?.name == "Main")
        #expect(harness.stageHarness.manager.stage(for: mainStage.id)?.mode == .native)
        #expect(harness.stageHarness.manager.stageContaining(windowID: w3.windowID)?.id == mainStage.id)
        #expect(harness.stageHarness.manager.stageContaining(windowID: w4.windowID)?.name == "Scratch")
        #expect(harness.stageHarness.manager.activeStageID == mainStage.id)
        #expect(harness.presetStore.assignedPresetID(for: mainStage.id) == nil)
        #expect(!harness.stageHarness.miniaturizer.snapshot().miniaturizedWindows.contains(w4.windowID))
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w1), stageMode: .native).disposition == .tile)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w2), stageMode: .native).disposition == .tile)
        #expect(harness.stageHarness.windowAccessibility.operations.contains(.applyFrame(w1.windowID, f1, false)))
    }

    @Test("Mid-execution failure rolls back prior steps cleanly without recording undo history")
    @MainActor
    func midExecutionFailureRollsBack() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 601, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Tab")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Original", mode: .native)
        try await harness.stageHarness.manager.moveWindow(w1.windowID, toStageID: s1.id)

        harness.fakeAppLauncher.setFailingBundleIDs(["com.broken.app"])
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Partial fail",
                actions: [
                    .renameStage(stageID: s1.id, stageName: nil, newName: "Mutated"),
                    .createStage(name: "TempCreated", mode: .bentoBox, displayKey: nil, switchToStage: false),
                    .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true),
                    .launchApp(bundleIdentifier: "com.broken.app", targetStageID: nil, targetStageName: nil)
                ]
            )
        )

        _ = try await harness.aiManager.preparePlan(prompt: "Rename and launch broken app")

        var caughtExecutionError = false
        do {
            _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        } catch let error as AIStagingManagerError {
            if case let .executionFailed(stepIndex, _) = error {
                caughtExecutionError = (stepIndex == 3)
            }
        }
        #expect(caughtExecutionError)
        #expect(!harness.aiManager.canUndo)
        #expect(harness.stageHarness.manager.stages.count == 1)
        #expect(harness.stageHarness.manager.stage(for: s1.id)?.name == "Original")
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w1), stageMode: .native).disposition == .tile)
    }

    @Test("Selective step toggle skips unchecked steps during execution")
    @MainActor
    func selectiveStepExecution() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 701, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Home")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)

        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Two steps",
                actions: [
                    .renameStage(stageID: s1.id, stageName: nil, newName: "Renamed"),
                    .toggleWindowFloat(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, enabled: true)
                ]
            )
        )

        let plan = try await harness.aiManager.preparePlan(prompt: "Rename and float")
        harness.aiManager.toggleStepSelection(stepID: plan.steps[1].id)

        let result = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(result.executedSteps.count == 1)
        #expect(result.skippedStepCount == 1)
        #expect(harness.stageHarness.manager.stage(for: s1.id)?.name == "Renamed")
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: w1), stageMode: .native).disposition == .tile)
    }

    @Test("Undo preserves pre-existing runtime float and tileIgnore overrides across minimized and dual-override windows")
    @MainActor
    func undoPreservesMinimizedAndDualOverrides() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dualWin = M7TestFixtures.makeTrackedWindow(id: 711, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Dual")
        let minFloatWin = M7TestFixtures.makeTrackedWindow(id: 712, bundleIdentifier: "com.apple.Notes", appName: "Notes", title: "MinFloat", isMinimized: true)
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [dualWin, minFloatWin])
        let s1 = try await harness.stageHarness.manager.createStage(name: "Main", mode: .native)
        try await harness.stageHarness.manager.moveWindow(dualWin.windowID, toStageID: s1.id)
        try await harness.stageHarness.manager.moveWindow(minFloatWin.windowID, toStageID: s1.id)

        // Pre-configure both runtime float & tileIgnore on dualWin, and runtime float on minimized minFloatWin.
        harness.behaviorRules.setWindowFloating(true, windowID: dualWin.windowID)
        harness.behaviorRules.setWindowTileIgnored(true, windowID: dualWin.windowID)
        harness.behaviorRules.setWindowFloating(true, windowID: minFloatWin.windowID)

        // 1. Unrelated plan + Undo must NOT wipe either pre-existing override.
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Rename stage",
                actions: [.renameStage(stageID: s1.id, stageName: nil, newName: "Main2")]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Rename stage")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        _ = try await harness.aiManager.undoLastExecution()

        // Clear float temporarily to observe whether tileIgnore survived on dualWin.
        harness.behaviorRules.setWindowFloating(false, windowID: dualWin.windowID)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .ignoreTile)
        harness.behaviorRules.setWindowFloating(true, windowID: dualWin.windowID)

        // Unminimize probe on minFloatWin confirms float survived.
        let unminimizedCandidate = WindowLayoutCandidate(
            windowID: minFloatWin.windowID,
            pid: minFloatWin.pid,
            bundleIdentifier: minFloatWin.bundleIdentifier,
            appName: minFloatWin.appName,
            title: minFloatWin.title,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: minFloatWin.frame,
            displayStableKey: minFloatWin.displayStableKey,
            isMinimized: false,
            isFullscreen: false,
            isHiddenByApp: false,
            isResizable: true,
            isMovable: true
        )
        #expect(harness.behaviorRules.evaluate(unminimizedCandidate, stageMode: .native).disposition == .float)

        // 2. Disabling float on dualWin leaves tileIgnore intact both before and after Undo.
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Unfloat dualWin",
                actions: [.toggleWindowFloat(windowID: dualWin.windowID, appBundleID: nil, windowTitle: nil, enabled: false)]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Unfloat dualWin")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .ignoreTile)
        _ = try await harness.aiManager.undoLastExecution()
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .float)
        harness.behaviorRules.setWindowFloating(false, windowID: dualWin.windowID)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .ignoreTile)
        harness.behaviorRules.setWindowFloating(true, windowID: dualWin.windowID)

        // 3. Disabling float on minimized minFloatWin then Undo restores float.
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Unfloat minimized",
                actions: [.toggleWindowFloat(windowID: minFloatWin.windowID, appBundleID: nil, windowTitle: nil, enabled: false)]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Unfloat minimized")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(harness.behaviorRules.evaluate(unminimizedCandidate, stageMode: .native).disposition == .tile)
        _ = try await harness.aiManager.undoLastExecution()
        #expect(harness.behaviorRules.evaluate(unminimizedCandidate, stageMode: .native).disposition == .float)

        // 4. Disabling tileIgnore while float is active then Undo preserves float & restores tileIgnore.
        harness.fakeTransport.enqueuePlan(
            AIStagingPlanPayload(
                summary: "Disable tileIgnore under float",
                actions: [.toggleTileIgnore(windowID: dualWin.windowID, appBundleID: nil, windowTitle: nil, enabled: false)]
            )
        )
        _ = try await harness.aiManager.preparePlan(prompt: "Disable tileIgnore under float")
        _ = try await harness.aiManager.confirmAndExecutePendingPlan()
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .float)
        harness.behaviorRules.setWindowFloating(false, windowID: dualWin.windowID)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .tile)
        harness.behaviorRules.setWindowFloating(true, windowID: dualWin.windowID)

        _ = try await harness.aiManager.undoLastExecution()
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .float)
        harness.behaviorRules.setWindowFloating(false, windowID: dualWin.windowID)
        #expect(harness.behaviorRules.evaluate(WindowLayoutCandidate(trackedWindow: dualWin), stageMode: .native).disposition == .ignoreTile)
    }

    @Test("validateBatch retires renamed and closed Stage names and closed StageIDs")
    @MainActor
    func validateBatchRetiresRenamedAndClosedStages() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 721, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let w2 = M7TestFixtures.makeTrackedWindow(id: 722, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1, w2])
        let oldStage = try await harness.stageHarness.manager.createStage(name: "OldName", mode: .native)
        let keepStage = try await harness.stageHarness.manager.createStage(name: "Keep", mode: .native)
        let snapshot = harness.aiManager.captureSnapshot()

        let renameBatch: [AIStagingAction] = [
            .renameStage(stageID: nil, stageName: "OldName", newName: "NewName"),
            .moveWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "OldName", targetDisplayKey: nil),
            .moveWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "NewName", targetDisplayKey: nil)
        ]
        let renameResults = AIStagingAction.validateBatch(renameBatch, against: snapshot)
        #expect(renameResults.map(\.isValid) == [true, false, true])

        let closeBatch: [AIStagingAction] = [
            .createStage(name: "TempStage", mode: .native, displayKey: nil, switchToStage: false),
            .closeStage(stageID: nil, stageName: "TempStage", moveWindowsToStageID: nil),
            .moveWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, targetStageID: nil, targetStageName: "TempStage", targetDisplayKey: nil),
            .closeStage(stageID: oldStage.id, stageName: nil, moveWindowsToStageID: keepStage.id),
            .moveWindow(windowID: w1.windowID, appBundleID: nil, windowTitle: nil, targetStageID: oldStage.id, targetStageName: nil, targetDisplayKey: nil),
            .tileSplit(primaryWindowID: w1.windowID, secondaryWindowID: w2.windowID, axis: .horizontal, ratio: 0.5, stageID: oldStage.id)
        ]
        let closeResults = AIStagingAction.validateBatch(closeBatch, against: snapshot)
        #expect(closeResults.map(\.isValid) == [true, true, false, true, false, false])
    }
}
