import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Darwin
import Foundation
import Testing

@MainActor
private final class E2ETearOffCapture {
    var events: [(paneID: UUID, windowID: WindowID)] = []
}

@Suite("Tier 4 Real-World Application Scenarios (Wave 2 Scope)")
struct Tier4ScenarioTests {

    private var appBinaryURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OpenStageE2ETests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("build/OpenStage.app/Contents/MacOS/OpenStage", isDirectory: false)
    }

    private func waitUntilAnimationDrained(
        mailbox: AnimationWriteMailbox,
        writer: AnimationWindowWriter
    ) async throws {
        let targetGeneration = mailbox.metrics.totalPublished
        for _ in 0..<400 {
            let stats = await writer.stats()
            let metrics = mailbox.metrics
            if !metrics.hasPending,
               let applied = stats.lastAppliedGeneration,
               applied >= targetGeneration {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - T4-SC-02: Daily Multi-Stage Coding & Research Workflow (BSP + Bento + Spring Animation)

    @Test("T4-SC-02: Daily Multi-Stage Coding & Research Workflow exercises real BSP, Bento, spring mailbox, StagesBar & Undo (RL1, RL2, RL3, RL5)")
    @MainActor
    func dailyCodingAndResearchWorkflow() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4sc02", useFullFsync: true, prettyPrinted: true)
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-CODE-MAIN",
            hardwareSerial: "SN-CODE-01",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        // 6 windows across 6 PIDs: 3 in "Code" (Editor, Terminal, Docs), 3 in "Research" (Browser, Notes, PDF).
        let editorPID: pid_t = 4101
        let terminalPID: pid_t = 4102
        let docsPID: pid_t = 4103
        let browserPID: pid_t = 4201
        let notesPID: pid_t = 4202
        let pdfPID: pid_t = 4203

        let wEditor = WindowID(101)
        let wTerminal = WindowID(102)
        let wDocs = WindowID(103)
        let wBrowser = WindowID(201)
        let wNotes = WindowID(202)
        let wPDF = WindowID(203)

        let pidMap: [WindowID: pid_t] = [
            wEditor: editorPID,
            wTerminal: terminalPID,
            wDocs: docsPID,
            wBrowser: browserPID,
            wNotes: notesPID,
            wPDF: pdfPID,
        ]

        let apps: [RunningApplicationDescriptor] = [
            RunningApplicationDescriptor(pid: editorPID, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isActive: true),
            RunningApplicationDescriptor(pid: terminalPID, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal"),
            RunningApplicationDescriptor(pid: docsPID, bundleIdentifier: "com.apple.Dash", localizedName: "Docs"),
            RunningApplicationDescriptor(pid: browserPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari"),
            RunningApplicationDescriptor(pid: notesPID, bundleIdentifier: "com.apple.Notes", localizedName: "Notes"),
            RunningApplicationDescriptor(pid: pdfPID, bundleIdentifier: "com.apple.Preview", localizedName: "Preview"),
        ]
        let appProvider = E2EFakeRunningApplicationProvider(apps: apps)

        let axClient = E2EFakeAXClient(trusted: true)
        for pid in pidMap.values {
            axClient.setEnhancedUI(true, for: pid)
        }

        let snapEditor = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wEditor.rawValue,
            pid: editorPID,
            title: "Workspace.swift",
            frame: CGRect(x: 40, y: 40, width: 900, height: 700),
            isMain: true,
            isFocused: true
        )
        let snapTerminal = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wTerminal.rawValue,
            pid: terminalPID,
            title: "zsh — swift build",
            frame: CGRect(x: 960, y: 40, width: 800, height: 420),
            isMain: true
        )
        let snapDocs = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wDocs.rawValue,
            pid: docsPID,
            title: "Swift Testing Docs",
            frame: CGRect(x: 960, y: 480, width: 800, height: 420),
            isMain: true
        )
        let snapBrowser = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wBrowser.rawValue,
            pid: browserPID,
            title: "Research — RFC",
            frame: CGRect(x: 60, y: 60, width: 1000, height: 700),
            isMain: true
        )
        let snapNotes = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wNotes.rawValue,
            pid: notesPID,
            title: "Architecture Notes",
            frame: CGRect(x: 1100, y: 60, width: 650, height: 400),
            isMain: true
        )
        let snapPDF = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wPDF.rawValue,
            pid: pdfPID,
            title: "Paper.pdf",
            frame: CGRect(x: 1100, y: 490, width: 650, height: 400),
            isMain: true
        )

        axClient.setWindows([snapEditor], for: editorPID)
        axClient.setWindows([snapTerminal], for: terminalPID)
        axClient.setWindows([snapDocs], for: docsPID)
        axClient.setWindows([snapBrowser], for: browserPID)
        axClient.setWindows([snapNotes], for: notesPID)
        axClient.setWindows([snapPDF], for: pdfPID)

        let closeVerifier = E2EFakeWindowCloseVerifier(
            presentWindows: pidMap.map { ($0.key, $0.value) }
        )

        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        fakeSkyLight.configure { state in
            for wid in pidMap.keys {
                state.windowSpaces[wid] = [1]
                state.windowAlphas[wid] = 1.0
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let nativeSpaceObserver = E2EFakeNativeSpaceObserver()
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            observer: nativeSpaceObserver,
            now: { clock.now }
        )

        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }

        let readBudget = AXReadBudget(now: { clock.now })
        let compositorFreezer = E2EBridgeCompositorFreezer(spaceBridge: spaceBridge)
        let enhancedUICoordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            compositorFreezer: compositorFreezer
        )
        let windowAccessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: scheduler,
            enhancedUICoordinator: enhancedUICoordinator,
            readBudget: readBudget,
            pidLookup: { pidMap[$0] }
        )
        windowAccessibility.registerWindows([
            snapEditor, snapTerminal, snapDocs, snapBrowser, snapNotes, snapPDF,
        ])

        let inventoryCoordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            readBudget: readBudget,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(10),
            closeConfirmationDelay: .milliseconds(20),
            now: { clock.now }
        )
        let observerAuthority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let windowTracker = WindowTracker(
            coordinator: inventoryCoordinator,
            observerAuthority: observerAuthority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            permissionsManager: nil,
            observeWorkspaceNotifications: false
        )
        await windowTracker.start()

        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        let stashLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { stashLock.release() }
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: stashLock,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { clock.now })
        let desktopExposure = E2EFakeDesktopExposureProvider()

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        try await stageManager.bootstrap()

        let codeStageID = try #require(stageManager.activeStageID)
        try stageManager.renameStage(id: codeStageID, name: "Code")
        let researchStage = try await stageManager.createStage(
            name: "Research",
            mode: .bentoBox,
            primaryDisplayKey: monitor.stableKey
        )
        for wid in [wBrowser, wNotes, wPDF] {
            try await stageManager.moveWindow(wid, toStageID: researchStage.id)
        }
        #expect(Set(stageManager.stage(for: codeStageID)?.windows ?? []) == Set([wEditor, wTerminal, wDocs]))
        #expect(Set(stageManager.stage(for: researchStage.id)?.windows ?? []) == Set([wBrowser, wNotes, wPDF]))

        let thumbnailProvider = E2EFakeStagesBarThumbnailProvider()
        let sleepController = E2EDeterministicSleepController()
        let stagesBar = StagesBarController(
            stageManager: stageManager,
            windowTracker: windowTracker,
            topologyProvider: topologyProvider,
            desktopExposure: desktopExposure,
            thumbnailProvider: thumbnailProvider,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            sleep: { try await sleepController.sleep($0) }
        )
        defer { stagesBar.teardown() }
        stagesBar.rebuildCards()
        #expect(stagesBar.cards.count == 2)

        // 1. Auto-tile "Code" via AutoBSPPlanner + WindowBehaviorRules, apply & record Undo snapshot.
        let rules = WindowBehaviorRules()
        let tileEngine = TileEngine()
        let bspPlanner = AutoBSPPlanner(engine: tileEngine)
        let safeArea = monitor.safeAreaFrame
        let codeCandidates: [WindowLayoutCandidate] = [wEditor, wTerminal, wDocs].compactMap { wid in
            guard let tracked = windowTracker.window(for: wid) else { return nil }
            return WindowLayoutCandidate(trackedWindow: tracked)
        }
        #expect(codeCandidates.count == 3)

        let initialBSPTree = bspPlanner.reconcile(
            existing: TileTreeRoot(stageID: codeStageID, displayStableKey: monitor.stableKey),
            candidates: codeCandidates,
            eligibility: rules,
            stageMode: .native,
            safeArea: safeArea,
            gap: 8
        )
        #expect(Set(initialBSPTree.allWindowIDs) == Set([wEditor, wTerminal, wDocs]))

        let initialBSPFrames = tileEngine.resolveFrames(tree: initialBSPTree, in: safeArea, gap: 8)
        let initialMutations = initialBSPFrames.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { wid -> WindowFrameMutation? in
            guard let rect = initialBSPFrames[wid] else { return nil }
            return WindowFrameMutation(windowID: wid, pid: pidMap[wid], frame: rect, animated: false)
        }
        _ = try await windowAccessibility.applyBatchFrames(initialMutations)

        let undoStack = LayoutUndoStack()
        undoStack.push(
            LayoutSnapshot(
                stageID: codeStageID,
                mode: .native,
                reason: "initial-bsp",
                windowFrames: initialBSPFrames,
                tileTree: initialBSPTree
            )
        )

        // 2. Resize split ratio and animate via TileAnimator -> AnimationWriteMailbox -> AnimationWindowWriter (RL5).
        var resizedBSPTree = initialBSPTree
        let rootSplit = try #require(tileEngine.resolveSplits(tree: resizedBSPTree, in: safeArea, gap: 8).first)
        let appliedRatio = tileEngine.resizeSplit(
            splitID: rootSplit.splitID,
            newRatio: 0.72,
            in: &resizedBSPTree,
            safeArea: safeArea,
            gap: 8
        )
        #expect(appliedRatio != nil)
        let resizedBSPFrames = tileEngine.resolveFrames(tree: resizedBSPTree, in: safeArea, gap: 8)
        #expect(resizedBSPFrames[wEditor] != initialBSPFrames[wEditor])

        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let writer = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: windowAccessibility,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            exposureProvider: desktopExposure
        )
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320.0, dampingRatio: 0.88),
            mailbox: mailbox,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            exposureProvider: desktopExposure,
            enableDisplayLink: false
        )

        await writer.start()
        let started = animator.setTargets(
            resizedBSPFrames,
            currentFrames: initialBSPFrames,
            bundleIDs: [
                wEditor: "com.apple.dt.Xcode",
                wTerminal: "com.apple.Terminal",
                wDocs: "com.apple.Dash",
            ],
            animated: true
        )
        #expect(started == true)

        // Synchronous burst of spring steps exercises RL5 single-slot overwriting (no backlog).
        var stepCount = 0
        for _ in 0..<8 where animator.isAnimating {
            _ = animator.step(dt: 1.0 / 60.0)
            stepCount += 1
        }
        while animator.isAnimating && stepCount < 240 {
            _ = animator.step(dt: 1.0 / 60.0)
            stepCount += 1
            await Task.yield()
        }
        #expect(animator.isAnimating == false)
        try await waitUntilAnimationDrained(mailbox: mailbox, writer: writer)

        let writerStats = await writer.stats()
        let mailboxMetrics = mailbox.metrics
        #expect(mailboxMetrics.overwrittenCount > 0)
        #expect(writerStats.batchesProcessed < mailboxMetrics.totalPublished)
        #expect(writerStats.writeErrors == 0)

        for wid in [wEditor, wTerminal, wDocs] {
            let expectedRect = try #require(resizedBSPFrames[wid])
            let appliedRect = try #require(axClient.setFrameHistory.last(where: { $0.windowID == wid })?.frame)
            #expect(abs(appliedRect.origin.x - expectedRect.origin.x) <= 1.0)
            #expect(abs(appliedRect.origin.y - expectedRect.origin.y) <= 1.0)
            #expect(abs(appliedRect.width - expectedRect.width) <= 1.0)
            #expect(abs(appliedRect.height - expectedRect.height) <= 1.0)
        }

        // 3. Switch to "Research" (.bentoBox) via StagesBarController (verifying freeze, stash, Bento 3-pane & tab tear-off).
        let freezesBeforeSwitch = fakeSkyLight.snapshot().disableUpdateCount
        let switchToResearch = await stagesBar.switchToStage(researchStage.id)
        guard case let .switched(researchSummary) = switchToResearch else {
            Issue.record("Expected switch to Research stage, got \(String(describing: switchToResearch))")
            return
        }
        #expect(researchSummary.toStageID == researchStage.id)
        #expect(researchSummary.stashedWindowCount == 3)
        #expect(researchSummary.stashMethodUsed == .privateSpace)
        #expect(stageManager.activeStageID == researchStage.id)
        #expect(fakeSkyLight.snapshot().disableUpdateCount > freezesBeforeSwitch)
        #expect(fakeSkyLight.snapshot().disableUpdateCount == fakeSkyLight.snapshot().reenableUpdateCount)

        let postResearchSkyLight = fakeSkyLight.snapshot()
        for wid in [wEditor, wTerminal, wDocs] {
            let spaces = postResearchSkyLight.windowSpaces[wid] ?? []
            #expect(spaces.count == 1)
            #expect(spaces != [1])
        }
        for wid in [wBrowser, wNotes, wPDF] {
            #expect(postResearchSkyLight.windowSpaces[wid] == [1])
        }

        // Solve 3-pane Bento preset, merge Notes into Workspace pane as tab, then tear off via PresetPaneTabOverlayController.
        let presetStore = TabbedLayoutPresetStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        _ = try presetStore.load(ensureBuiltInsPresent: true)
        let researchPreset = try #require(presetStore.preset(id: TabbedLayoutPresetStore.bentoTrioPresetID))
        try presetStore.assignPreset(researchPreset.id, to: researchStage.id)

        let bentoSolver = BentoLayoutSolver()
        var paneStates = bentoSolver.initialPaneStates(for: researchPreset)
        bentoSolver.reconcileWindows(
            [
                (wBrowser, "com.apple.Safari"),
                (wNotes, "com.apple.Notes"),
                (wPDF, "com.apple.Preview"),
            ],
            preset: researchPreset,
            paneStates: &paneStates
        )

        let paneIDs = researchPreset.rootNode.allPaneIDs
        #expect(paneIDs.count == 3)
        let primaryPaneID = paneIDs[0]
        let notesPaneID = try #require(paneStates.values.first(where: { $0.windowIDs.contains(wNotes) })?.id)
        if notesPaneID != primaryPaneID {
            try bentoSolver.mergeTab(
                wNotes,
                fromPane: notesPaneID,
                intoPane: primaryPaneID,
                activate: true,
                preset: researchPreset,
                paneStates: &paneStates
            )
        }
        #expect(paneStates[primaryPaneID]?.windowIDs == [wBrowser, wNotes])

        let solvedResearch = bentoSolver.solve(preset: researchPreset, in: safeArea, gap: 8, paneStates: paneStates)
        let researchMutations = solvedResearch.windowMutations.map {
            WindowFrameMutation(windowID: $0.windowID, pid: pidMap[$0.windowID], frame: $0.frame, animated: false)
        }
        _ = try await windowAccessibility.applyBatchFrames(researchMutations)

        let tabOverlay = PresetPaneTabOverlayController(
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { tabOverlay.dismiss() }
        tabOverlay.show(
            layout: solvedResearch,
            windowTitles: [wBrowser: "Research — RFC", wNotes: "Architecture Notes", wPDF: "Paper.pdf"],
            primaryDisplayHeight: monitor.frame.height
        )
        #expect(tabOverlay.isShowing == true)

        let tearOffCapture = E2ETearOffCapture()
        tabOverlay.onTearOffTab = { paneID, windowID in
            tearOffCapture.events.append((paneID: paneID, windowID: windowID))
        }
        tabOverlay.triggerTearOffTab(paneID: primaryPaneID, windowID: wNotes)
        let tornOffEvent = try #require(tearOffCapture.events.first)
        #expect(tornOffEvent.paneID == primaryPaneID)
        #expect(tornOffEvent.windowID == wNotes)

        let floatTarget = CGRect(x: 420, y: 180, width: 720, height: 520)
        let tearOffMutation = try bentoSolver.tearOffToFloat(
            wNotes,
            fromPane: primaryPaneID,
            floatFrame: floatTarget,
            paneStates: &paneStates
        )
        _ = try await windowAccessibility.applyFrame(tearOffMutation.frame, to: wNotes, animated: false)
        #expect(paneStates[primaryPaneID]?.windowIDs == [wBrowser])
        #expect(axClient.setFrameHistory.last(where: { $0.windowID == wNotes })?.frame == floatTarget)

        // 4. Switch back to "Code" via StagesBarController and undo BSP resize via LayoutUndoStack.
        let switchBackToCode = await stagesBar.switchToStage(codeStageID)
        guard case let .switched(codeSummary) = switchBackToCode else {
            Issue.record("Expected switch back to Code stage, got \(String(describing: switchBackToCode))")
            return
        }
        #expect(codeSummary.toStageID == codeStageID)
        #expect(codeSummary.restoredWindowCount == 3)
        #expect(codeSummary.stashedWindowCount == 3)
        #expect(stageManager.activeStageID == codeStageID)

        let postReturnSkyLight = fakeSkyLight.snapshot()
        for wid in [wEditor, wTerminal, wDocs] {
            #expect(postReturnSkyLight.windowSpaces[wid] == [1])
        }
        for wid in [wBrowser, wNotes, wPDF] {
            let spaces = postReturnSkyLight.windowSpaces[wid] ?? []
            #expect(spaces.count == 1)
            #expect(spaces != [1])
        }
        #expect(axClient.focusedWindows.last == codeSummary.focusedWindowID)

        let currentSnapshot = LayoutSnapshot(
            stageID: codeStageID,
            mode: .native,
            reason: "post-resize",
            windowFrames: resizedBSPFrames,
            tileTree: resizedBSPTree
        )
        let popped = try #require(undoStack.popUndo(current: currentSnapshot))
        #expect(popped.tileTree == initialBSPTree)

        let undoStarted = animator.setTargets(
            popped.windowFrames,
            currentFrames: resizedBSPFrames,
            animated: true
        )
        #expect(undoStarted == true)
        var undoSteps = 0
        while animator.isAnimating && undoSteps < 240 {
            _ = animator.step(dt: 1.0 / 60.0)
            undoSteps += 1
            await Task.yield()
        }
        #expect(animator.isAnimating == false)
        try await waitUntilAnimationDrained(mailbox: mailbox, writer: writer)

        for wid in [wEditor, wTerminal, wDocs] {
            let expectedUndoRect = try #require(initialBSPFrames[wid])
            let finalUndoRect = try #require(axClient.setFrameHistory.last(where: { $0.windowID == wid })?.frame)
            #expect(abs(finalUndoRect.origin.x - expectedUndoRect.origin.x) <= 1.0)
            #expect(abs(finalUndoRect.origin.y - expectedUndoRect.origin.y) <= 1.0)
            #expect(abs(finalUndoRect.width - expectedUndoRect.width) <= 1.0)
            #expect(abs(finalUndoRect.height - expectedUndoRect.height) <= 1.0)
        }

        // Verify Red Lines RL1, RL2, RL3 across the entire workflow.
        #expect(axClient.mainThreadCallCount == 0)
        for pid in pidMap.values {
            #expect(axClient.currentEnhancedUI(for: pid) == true)
            let disables = axClient.enhancedUITransitions.filter { $0.pid == pid && !$0.enabled }.count
            let enables = axClient.enhancedUITransitions.filter { $0.pid == pid && $0.enabled }.count
            #expect(disables > 0)
            #expect(disables == enables)
        }
        let finalSkyLight = fakeSkyLight.snapshot()
        #expect(finalSkyLight.disableUpdateCount == finalSkyLight.reenableUpdateCount)

        await writer.stop()
        await windowTracker.stop()
        stageManager.shutdownCleanly()
    }

    // MARK: - T4-SC-08: Crash Resilience & Watchdog Recovery Under Active Stage Stash

    @Test("T4-SC-08: Crash resilience rescues 5/5 stashed windows via WatchdogEntryHandler & CLI, quarantines corrupt stage journal, and reclaims single-instance lock (RL3)")
    @MainActor
    func crashResilienceAndWatchdogRecovery() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4sc08", useFullFsync: true, prettyPrinted: true)
        defer { workspace.cleanup() }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-CRASH-MAIN",
            hardwareSerial: "SN-CRASH-01",
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        // 1. Primary SingleInstanceCoordinator claims lock & socket.
        let socketURL = workspace.resolvedSingleInstanceSocketURL()
        let primarySingleLock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        var primaryLockBroken = false
        defer {
            if !primaryLockBroken {
                primarySingleLock.release()
            }
        }
        let primaryTransport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        let primarySingleInstance = SingleInstanceCoordinator(
            lock: primarySingleLock,
            transport: primaryTransport,
            maxPingRetries: 1
        )
        let acq1 = try primarySingleInstance.acquireOrForward()
        #expect(acq1 == .primary)

        // 2. Real WindowTracker + WindowAccessibility + StageStore + WindowSpaceStash + StageManager stash 5 windows on stage switch.
        let fiveWindows: [(wid: WindowID, pid: pid_t, bundle: String, title: String)] = [
            (WindowID(501), 5101, "com.apple.Terminal", "Term 1"),
            (WindowID(502), 5102, "com.apple.Safari", "Docs"),
            (WindowID(503), 5103, "com.apple.Notes", "Notes"),
            (WindowID(504), 5104, "com.apple.TextEdit", "Scratch"),
            (WindowID(505), 5105, "com.apple.Preview", "Spec.pdf"),
        ]
        let stageBWindow = (wid: WindowID(506), pid: pid_t(5106), bundle: "com.apple.Finder", title: "Meeting")

        var pidMap: [WindowID: pid_t] = [stageBWindow.wid: stageBWindow.pid]
        var apps: [RunningApplicationDescriptor] = [
            RunningApplicationDescriptor(pid: stageBWindow.pid, bundleIdentifier: stageBWindow.bundle, localizedName: "MeetingApp")
        ]
        let axClient = E2EFakeAXClient(trusted: true)
        var snapshots: [AXWindowSnapshot] = []
        let snapB = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: stageBWindow.wid.rawValue,
            pid: stageBWindow.pid,
            title: stageBWindow.title,
            frame: CGRect(x: 120, y: 100, width: 800, height: 600),
            isMain: true
        )
        axClient.setWindows([snapB], for: stageBWindow.pid)
        snapshots.append(snapB)

        for (idx, item) in fiveWindows.enumerated() {
            pidMap[item.wid] = item.pid
            apps.append(RunningApplicationDescriptor(
                pid: item.pid,
                bundleIdentifier: item.bundle,
                localizedName: item.title,
                isActive: idx == 0
            ))
            let snap = E2ELayoutFixtures.makeAXWindowSnapshot(
                id: item.wid.rawValue,
                pid: item.pid,
                title: item.title,
                frame: CGRect(x: CGFloat(50 + idx * 40), y: 80, width: 720, height: 540),
                isMain: true,
                isFocused: idx == 0
            )
            axClient.setWindows([snap], for: item.pid)
            snapshots.append(snap)
        }

        let immutablePIDMap = pidMap
        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: E2ELayoutFixtures.makeDisplaySpaces(for: [monitor])
        )
        fakeSkyLight.configure { state in
            for wid in immutablePIDMap.keys {
                state.windowSpaces[wid] = [1]
                state.windowAlphas[wid] = 1.0
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let nativeSpaceCoordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)

        let scheduler = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }
        let readBudget = AXReadBudget(now: { fixedDate })
        let enhancedUICoordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            compositorFreezer: E2EBridgeCompositorFreezer(spaceBridge: spaceBridge)
        )
        let windowAccessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: scheduler,
            enhancedUICoordinator: enhancedUICoordinator,
            readBudget: readBudget,
            pidLookup: { immutablePIDMap[$0] }
        )
        windowAccessibility.registerWindows(snapshots)

        let appProvider = E2EFakeRunningApplicationProvider(apps: apps)
        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: immutablePIDMap.map { ($0.key, $0.value) })
        let inventoryCoordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            readBudget: readBudget,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            now: { fixedDate }
        )
        let observerAuthority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let windowTracker = WindowTracker(
            coordinator: inventoryCoordinator,
            observerAuthority: observerAuthority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            permissionsManager: nil,
            observeWorkspaceNotifications: false
        )
        await windowTracker.start()

        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { fixedDate })
        let stashLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { stashLock.release() }
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: stashLock,
            ownerPID: ProcessInfo.processInfo.processIdentifier,
            now: { fixedDate }
        )
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { fixedDate })
        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: E2EFakeDesktopExposureProvider(),
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            stashJournal: stashJournal,
            now: { fixedDate }
        )
        try await stageManager.bootstrap()

        let stageA = try #require(stageManager.activeStage)
        let stageB = try await stageManager.createStage(name: "Meeting", mode: .native)
        try await stageManager.moveWindow(stageBWindow.wid, toStageID: stageB.id)

        // Switch Stage A -> Stage B so all 5/5 windows of Stage A are stashed in SkyLight private space with lock held.
        let switchOutcome = try await stageManager.switchToStage(stageB.id)
        guard case let .switched(summary) = switchOutcome else {
            Issue.record("Expected switch to Stage B, got \(String(describing: switchOutcome))")
            return
        }
        #expect(summary.stashedWindowCount == 5)
        #expect(summary.stashMethodUsed == .privateSpace)
        #expect(stashJournal.isLeaseHeld == true)

        let pendingEntries = try stashJournal.pendingRescueEntries()
        #expect(pendingEntries.count == 5)
        let stashSpaceID = try #require(pendingEntries.first?.stashSpaceID)
        for item in fiveWindows {
            #expect(fakeSkyLight.snapshot().windowSpaces[item.wid] == [stashSpaceID])
        }

        // While primary holds flock, WatchdogEntryHandler (non-blocking) refuses to steal lease.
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
        #expect(try stashJournal.pendingRescueEntries().count == 5)

        // 3. Seed a corrupt stage-store.journal.json alongside the active stash journal.
        try workspace.writeRawData(
            Data("{corrupt-stage-journal-payload!!!".utf8),
            to: workspace.paths.stageStoreJournalURL
        )

        // 4. Simulate abrupt primary crash: stop IPC transport (leaving stale NSDistributedLock on disk) & release flock WITHOUT unstash.
        await windowTracker.stop()
        primaryTransport.stopListening()
        stashLock.release()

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

        let postRescueSkyLight = fakeSkyLight.snapshot()
        for item in fiveWindows {
            #expect(postRescueSkyLight.windowSpaces[item.wid] == [1])
            #expect(postRescueSkyLight.windowAlphas[item.wid] == 1.0)
        }
        #expect(postRescueSkyLight.destroyedSpaces.contains(stashSpaceID))
        #expect(postRescueSkyLight.disableUpdateCount == postRescueSkyLight.reenableUpdateCount)
        #expect(try stashJournal.pendingRescueEntries().isEmpty)

        // 5. Also verify real `OpenStage --watchdog` CLI process rescues 5 entries once lock releases.
        try await E2EBundleArtifactLock.withExclusiveAccess {
        try #require(
            FileManager.default.isExecutableFile(atPath: appBinaryURL.path),
            "Expected built OpenStage.app binary at \(appBinaryURL.path)"
        )
        let cliWorkspace = E2ETempWorkspace(prefix: "t4sc08cli", useFullFsync: true, prettyPrinted: true)
        defer { cliWorkspace.cleanup() }
        let cliLock = POSIXFileLock(lockURL: cliWorkspace.paths.windowStashLockURL)
        try cliLock.acquireExclusive()
        defer { cliLock.release() }
        let cliJournal = WindowStashJournal(
            paths: cliWorkspace.paths,
            durableFile: cliWorkspace.durableFile,
            fileLock: cliLock,
            ownerPID: ProcessInfo.processInfo.processIdentifier,
            now: { fixedDate }
        )
        let cliEntries = (1...5).map { idx in
            StashedWindowRecord(
                windowID: WindowID(UInt32(9800 + idx)),
                pid: pid_t(5200 + idx),
                bundleIdentifier: "com.apple.Terminal",
                stageID: stageA.id,
                stashMethod: .miniaturizeHide,
                stashSpaceID: nil,
                originalSpaceID: 1,
                displayUUID: monitor.fingerprint.displayUUID,
                originalFrame: PersistedRect(CGRect(x: 40, y: 60, width: 720, height: 540)),
                originalAlpha: 1.0,
                wasMiniaturized: false,
                stashedAt: fixedDate
            )
        }
        try cliJournal.recordStashedWindows(cliEntries, stashSpaceID: nil, method: .miniaturizeHide)

        let cliHome = cliWorkspace.rootURL.appendingPathComponent("cli-home", isDirectory: true)
        let cliTmp = cliWorkspace.rootURL.appendingPathComponent("cli-tmp", isDirectory: true)
        try FileManager.default.createDirectory(
            at: cliHome.appendingPathComponent("Library/Application Support/OpenStage", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: cliTmp, withIntermediateDirectories: true)

        let watchdogManaged = try E2EManagedProcess(
            executableURL: appBinaryURL,
            arguments: [
                "--watchdog",
                "--parent-pid", "\(ProcessInfo.processInfo.processIdentifier)",
                "--journal", cliWorkspace.paths.windowStashJournalURL.path,
                "--lock", cliWorkspace.paths.windowStashLockURL.path,
            ],
            environment: [
                "CFFIXED_USER_HOME": cliHome.path,
                "HOME": cliHome.path,
                "TMPDIR": cliTmp.path,
            ]
        )
        try watchdogManaged.launch()
        defer { watchdogManaged.terminateIfRunningForCleanup() }

        try await Task.sleep(for: .milliseconds(200))
        #expect(watchdogManaged.isRunning == true)
        #expect(try cliJournal.pendingRescueEntries().count == 5)

        // Release lock -> CLI watchdog rescues all 5 entries and exits 0.
        cliLock.release()
        let watchdogOutcome = try #require(
            await watchdogManaged.waitForExit(timeoutSeconds: 10.0),
            "Watchdog did not exit within 10s after lock release"
        )
        #expect(watchdogOutcome.terminationReason == .exit)
        #expect(watchdogOutcome.terminationStatus == 0)
        #expect(try cliJournal.pendingRescueEntries().isEmpty)
        }

        // 6. Relaunch SingleInstanceCoordinator + StageStore: reclaim stale lock & quarantine corrupt stage journal.
        let relaunchLock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
        let relaunchTransport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        let relaunchCoordinator = SingleInstanceCoordinator(
            lock: relaunchLock,
            transport: relaunchTransport,
            maxPingRetries: 1
        )
        defer { relaunchCoordinator.release() }

        primaryLockBroken = true
        let acq2 = try relaunchCoordinator.acquireOrForward()
        #expect(acq2 == .primary)

        let relaunchedStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { fixedDate })
        let loadResult = try relaunchedStore.load()
        #expect(loadResult.wasQuarantined == true)
        #expect(loadResult.quarantineURL != nil)
        let quarantined = try workspace.corruptFiles(
            in: workspace.rootURL,
            matchingFileNamePrefix: "stage-store.journal.json"
        )
        #expect(quarantined.count == 1)
    }

    // MARK: - T4-SC-09: Unresponsive App Isolation, Native Fullscreen & Terminal Grid Tolerance

    @Test("T4-SC-09: Unresponsive PID cooldown & read-budget isolation, native fullscreen exclusion, and terminal character-grid convergence under concurrent switch + BSP animation (RL1, RL4, RL5)")
    @MainActor
    func unresponsiveAppFullscreenAndTerminalGridIsolation() async throws {
        let workspace = E2ETempWorkspace(prefix: "t4sc09", useFullFsync: true, prettyPrinted: true)
        defer { workspace.cleanup() }

        let clock = E2EMutableClock()
        let monitor = E2ELayoutFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "DISPLAY-ISOLATION-MAIN",
            hardwareSerial: "SN-ISOL-01",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let hungPID: pid_t = 6101
        let terminalPID: pid_t = 6102
        let editorPID: pid_t = 6103
        let fullscreenPID: pid_t = 6104
        let stageBPID: pid_t = 6105

        let wHung = WindowID(9101)
        let wTerminal = WindowID(9201)
        let wEditor = WindowID(9202)
        let wFullscreen = WindowID(9401)
        let wStageB = WindowID(9501)

        let pidMap: [WindowID: pid_t] = [
            wHung: hungPID,
            wTerminal: terminalPID,
            wEditor: editorPID,
            wFullscreen: fullscreenPID,
            wStageB: stageBPID,
        ]

        let apps: [RunningApplicationDescriptor] = [
            RunningApplicationDescriptor(pid: hungPID, bundleIdentifier: "com.example.HungApp", localizedName: "HungApp"),
            RunningApplicationDescriptor(pid: terminalPID, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isActive: true),
            RunningApplicationDescriptor(pid: editorPID, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit"),
            RunningApplicationDescriptor(pid: fullscreenPID, bundleIdentifier: "com.apple.Safari", localizedName: "Safari"),
            RunningApplicationDescriptor(pid: stageBPID, bundleIdentifier: "com.apple.Preview", localizedName: "Preview"),
        ]
        let appProvider = E2EFakeRunningApplicationProvider(apps: apps)

        let axClient = E2EFakeAXClient(trusted: true)
        for pid in pidMap.values {
            axClient.setEnhancedUI(true, for: pid)
        }

        let snapHung = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wHung.rawValue,
            pid: hungPID,
            title: "Frozen Modal",
            frame: CGRect(x: 100, y: 100, width: 500, height: 400),
            isMain: true
        )
        let snapTerminal = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wTerminal.rawValue,
            pid: terminalPID,
            title: "Terminal — zsh",
            frame: CGRect(x: 0, y: 25, width: 960, height: 1015),
            isMain: true,
            isFocused: true
        )
        let snapEditor = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wEditor.rawValue,
            pid: editorPID,
            title: "Notes.txt",
            frame: CGRect(x: 960, y: 25, width: 960, height: 1015),
            isMain: true
        )
        let fullscreenFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let snapFullscreen = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wFullscreen.rawValue,
            pid: fullscreenPID,
            title: "Safari — Fullscreen Video",
            frame: fullscreenFrame,
            isMain: true,
            isFullscreen: true
        )
        let snapStageB = E2ELayoutFixtures.makeAXWindowSnapshot(
            id: wStageB.rawValue,
            pid: stageBPID,
            title: "Stage B Doc",
            frame: CGRect(x: 200, y: 120, width: 800, height: 600),
            isMain: true
        )

        axClient.setWindows([snapHung], for: hungPID)
        axClient.setWindows([snapTerminal], for: terminalPID)
        axClient.setWindows([snapEditor], for: editorPID)
        axClient.setWindows([snapFullscreen], for: fullscreenPID)
        axClient.setWindows([snapStageB], for: stageBPID)

        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: pidMap.map { ($0.key, $0.value) })

        // Display has active user Space 1 and native fullscreen Space 400 containing wFullscreen.
        let fakeSkyLight = E2EFakeSkyLightBridge(
            capabilities: .full,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: 1,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 1, type: .user, uuid: "SPACE-USER-1"),
                        SkyLightSpaceDescriptor(spaceID: 400, type: .fullscreen, uuid: "SPACE-FS-400"),
                    ]
                )
            ]
        )
        fakeSkyLight.configure { state in
            state.windowSpaces[wHung] = [1]
            state.windowSpaces[wTerminal] = [1]
            state.windowSpaces[wEditor] = [1]
            state.windowSpaces[wFullscreen] = [400]
            state.windowSpaces[wStageB] = [1]
            for wid in pidMap.keys {
                state.windowAlphas[wid] = 1.0
            }
        }
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let nativeSpaceCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0,
            now: { clock.now }
        )

        let cooldown = AXUnresponsiveProcessCooldown(
            failureThreshold: 2,
            baseCooldown: 10.0,
            maxCooldown: 30.0,
            now: { clock.now }
        )
        let scheduler = AppAXThreadRegistry(cooldown: cooldown, observeWorkspaceNotifications: false)
        defer { scheduler.shutdownAll() }

        let readBudget = AXReadBudget(
            tickDuration: 10.0,
            maxReadsPerPIDPerTick: 4,
            maxGlobalReadsPerTick: 128,
            now: { clock.now }
        )
        let enhancedUICoordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            compositorFreezer: E2EBridgeCompositorFreezer(spaceBridge: spaceBridge)
        )
        let windowAccessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: scheduler,
            enhancedUICoordinator: enhancedUICoordinator,
            readBudget: readBudget,
            pidLookup: { pidMap[$0] }
        )
        windowAccessibility.registerWindows([snapHung, snapTerminal, snapEditor, snapFullscreen, snapStageB])

        let inventoryCoordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: scheduler,
            readBudget: readBudget,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            now: { clock.now }
        )
        let observerAuthority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: scheduler)
        let windowTracker = WindowTracker(
            coordinator: inventoryCoordinator,
            observerAuthority: observerAuthority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            permissionsManager: nil,
            observeWorkspaceNotifications: false
        )
        await windowTracker.start()

        let stageStore = StageStore(paths: workspace.paths, durableFile: workspace.durableFile, now: { clock.now })
        let stashLock = POSIXFileLock(lockURL: workspace.paths.windowStashLockURL)
        defer { stashLock.release() }
        let stashJournal = WindowStashJournal(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            fileLock: stashLock,
            now: { clock.now }
        )
        let windowStash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal, now: { clock.now })
        let desktopExposure = E2EFakeDesktopExposureProvider()

        let stageManager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            desktopExposure: desktopExposure,
            topologyProvider: topologyProvider,
            windowTracker: windowTracker,
            windowAccessibility: windowAccessibility,
            stashJournal: stashJournal,
            now: { clock.now }
        )
        try await stageManager.bootstrap()

        let stageAID = try #require(stageManager.activeStageID)
        let stageB = try await stageManager.createStage(name: "Stage B", mode: .native)
        try await stageManager.moveWindow(wStageB, toStageID: stageB.id)

        // 1. Make hungPID unresponsive -> trigger AXUnresponsiveProcessCooldown & AXReadBudget exhaustion on its own AppAXThread.
        axClient.setEnumerateError(.cannotComplete(hungPID), for: hungPID)
        axClient.setFrameError(.cannotComplete(hungPID), for: wHung)

        // Two failing enumerations reach failureThreshold (2), placing hungPID into cooldown;
        // attempts 3...5 short-circuit on cooldown WITHOUT consuming hungPID's remaining AXReadBudget (GAP-02).
        for attempt in 1...5 {
            do {
                _ = try await windowAccessibility.enumerateWindows(pid: hungPID)
                Issue.record("Expected hungPID enumeration attempt \(attempt) to fail")
            } catch let error as AXClientError {
                switch attempt {
                case 1, 2:
                    #expect(error == .cannotComplete(hungPID))
                case 3, 4, 5:
                    guard case .processInCooldown(pid: hungPID, retryAfter: _) = error else {
                        Issue.record("Expected processInCooldown on attempt \(attempt), got \(error)")
                        return
                    }
                default:
                    break
                }
            }
        }
        #expect(cooldown.isInCooldown(pid: hungPID) == true)
        #expect(cooldown.isInCooldown(pid: terminalPID) == false)
        #expect(readBudget.remaining(for: hungPID) == 2)

        // Chatty healthy PID (editorPID) hits per-PID AXReadBudget exhaustion (4 reads allowed, 5th throws readBudgetExhausted)
        // without affecting terminalPID.
        for attempt in 1...5 {
            do {
                let windows = try await windowAccessibility.enumerateWindows(pid: editorPID)
                #expect(attempt <= 4)
                #expect(!windows.isEmpty)
            } catch let error as AXClientError {
                guard attempt == 5, case .readBudgetExhausted(pid: editorPID, retryAfter: _) = error else {
                    Issue.record("Expected readBudgetExhausted on editorPID attempt \(attempt), got \(error)")
                    return
                }
            }
        }
        #expect(readBudget.remaining(for: editorPID) == 0)
        #expect(readBudget.remaining(for: terminalPID) == 4)
        #expect(scheduler.activeThreadPIDs().isSuperset(of: [hungPID, terminalPID, editorPID]))

        // 2. AutoBSPPlanner + WindowBehaviorRules excludes native fullscreen window (RL4).
        let rules = WindowBehaviorRules()
        let tileEngine = TileEngine()
        let planner = AutoBSPPlanner(engine: tileEngine)
        let safeArea = monitor.safeAreaFrame
        let stageACandidates: [WindowLayoutCandidate] = [wTerminal, wEditor, wFullscreen].compactMap { wid in
            guard let tracked = windowTracker.window(for: wid) else { return nil }
            return WindowLayoutCandidate(trackedWindow: tracked)
        }
        #expect(nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: wFullscreen) == true)
        #expect(nativeSpaceCoordinator.isDisplayInNativeFullScreen(displayIdentifier: monitor.fingerprint.displayUUID) == false)

        var bspTree = planner.reconcile(
            existing: TileTreeRoot(stageID: stageAID, displayStableKey: monitor.stableKey),
            candidates: stageACandidates,
            eligibility: rules,
            stageMode: .native,
            safeArea: safeArea,
            gap: 8
        )
        #expect(Set(bspTree.allWindowIDs) == Set([wTerminal, wEditor]))
        #expect(!bspTree.allWindowIDs.contains(wFullscreen))

        let initialFrames = tileEngine.resolveFrames(tree: bspTree, in: safeArea, gap: 8)
        let split = try #require(tileEngine.resolveSplits(tree: bspTree, in: safeArea, gap: 8).first)
        let updatedRatio = tileEngine.resizeSplit(
            splitID: split.splitID,
            newRatio: 0.65,
            in: &bspTree,
            safeArea: safeArea,
            gap: 8
        )
        #expect(updatedRatio != nil)
        let resizedFrames = tileEngine.resolveFrames(tree: bspTree, in: safeArea, gap: 8)

        // 3. Concurrently run: stage switch (with wFullscreen isolated), hungPID write rejection, and BSP resize animation for healthy PIDs.
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let writer = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: windowAccessibility,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            exposureProvider: desktopExposure
        )
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320.0, dampingRatio: 0.88),
            mailbox: mailbox,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            exposureProvider: desktopExposure,
            enableDisplayLink: false
        )
        await writer.start()
        let animStarted = animator.setTargets(
            resizedFrames,
            currentFrames: initialFrames,
            bundleIDs: [
                wTerminal: "com.apple.Terminal",
                wEditor: "com.apple.TextEdit",
            ],
            animated: true
        )
        #expect(animStarted == true)

        async let switchResultTask = stageManager.switchToStage(stageB.id)
        async let hungWriteErrorTask: AXClientError? = {
            do {
                _ = try await windowAccessibility.applyFrame(
                    CGRect(x: 50, y: 50, width: 400, height: 300),
                    to: wHung,
                    animated: false
                )
                return nil
            } catch let error as AXClientError {
                return error
            } catch {
                return nil
            }
        }()

        var steps = 0
        for _ in 0..<6 where animator.isAnimating {
            _ = animator.step(dt: 1.0 / 60.0)
            steps += 1
        }
        while animator.isAnimating && steps < 240 {
            _ = animator.step(dt: 1.0 / 60.0)
            steps += 1
            await Task.yield()
        }
        #expect(animator.isAnimating == false)
        try await waitUntilAnimationDrained(mailbox: mailbox, writer: writer)

        let switchResult = try await switchResultTask
        let hungWriteError = await hungWriteErrorTask

        guard case let .switched(switchSummary) = switchResult else {
            Issue.record("Expected Stage B switch to succeed alongside hung PID & animation, got \(switchResult)")
            return
        }
        #expect(switchSummary.toStageID == stageB.id)

        // Hung PID failed fast in cooldown without blocking healthy apps.
        guard case .processInCooldown(pid: hungPID, retryAfter: _) = hungWriteError else {
            Issue.record("Expected hungPID applyFrame to fail fast with processInCooldown, got \(String(describing: hungWriteError))")
            return
        }

        // Healthy Terminal + Editor completed BSP animation cleanly (RL5).
        let writerStats = await writer.stats()
        #expect(writerStats.framesApplied >= 2)
        #expect(writerStats.writeErrors == 0)
        for wid in [wTerminal, wEditor] {
            let expected = try #require(resizedFrames[wid])
            let applied = try #require(axClient.setFrameHistory.last(where: { $0.windowID == wid })?.frame)
            #expect(abs(applied.origin.x - expected.origin.x) <= 1.0)
            #expect(abs(applied.origin.y - expected.origin.y) <= 1.0)
            #expect(abs(applied.width - expected.width) <= 1.0)
            #expect(abs(applied.height - expected.height) <= 1.0)
        }

        // Native fullscreen window was NOT stashed and NOT resized (RL4).
        let skyLightAfterSwitch = fakeSkyLight.snapshot()
        #expect(skyLightAfterSwitch.windowSpaces[wFullscreen] == [400])
        #expect(axClient.setFrameHistory.contains(where: { $0.windowID == wFullscreen }) == false)
        let termSpaces = skyLightAfterSwitch.windowSpaces[wTerminal] ?? []
        let editorSpaces = skyLightAfterSwitch.windowSpaces[wEditor] ?? []
        #expect(termSpaces != [1])
        #expect(editorSpaces != [1])

        // 4. Verify Terminal character-grid quantization convergence prevents infinite relayout oscillation.
        let expectedTermFrame = try #require(resizedFrames[wTerminal])
        let quantizedTermActual = CGRect(
            x: expectedTermFrame.minX + 2.0,
            y: expectedTermFrame.minY + 1.0,
            width: expectedTermFrame.width - 14.0,
            height: expectedTermFrame.height - 20.0
        )
        #expect(
            nativeSpaceCoordinator.isFrameConverged(
                actual: quantizedTermActual,
                expected: expectedTermFrame,
                bundleIdentifier: "com.apple.Terminal",
                windowID: wTerminal
            ) == true
        )
        #expect(
            nativeSpaceCoordinator.isFrameConverged(
                actual: quantizedTermActual,
                expected: expectedTermFrame,
                bundleIdentifier: "com.apple.TextEdit",
                windowID: wEditor
            ) == false
        )

        // Stepping TileAnimator from quantized Terminal frame converges on step 1 with zero oscillation.
        let oscStarted = animator.setTargets(
            [wTerminal: expectedTermFrame],
            currentFrames: [wTerminal: quantizedTermActual],
            bundleIDs: [wTerminal: "com.apple.Terminal"],
            animated: true
        )
        #expect(oscStarted == true)
        let firstOscBatch = animator.step(dt: 1.0 / 60.0)
        #expect(firstOscBatch.count == 1)
        #expect(animator.isAnimating == false)

        // Zero AX calls on main thread (RL1) & healthy PID EnhancedUI restored (RL2).
        #expect(axClient.mainThreadCallCount == 0)
        #expect(axClient.currentEnhancedUI(for: terminalPID) == true)
        #expect(axClient.currentEnhancedUI(for: editorPID) == true)

        await writer.stop()
        await windowTracker.stop()
        stageManager.shutdownCleanly()
    }
}
