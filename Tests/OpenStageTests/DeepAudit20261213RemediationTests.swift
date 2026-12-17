@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("12-13 Deep Audit Remediation (Reports 03 & 11 P0-P2)")
struct DeepAudit20261213RemediationTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func lastAppliedFrame(for windowID: WindowID, in applier: FakeWindowFrameApplier) -> CGRect? {
        for op in applier.operations.reversed() {
            if case let .applyFrame(wid, rect, _) = op, wid == windowID {
                return rect
            }
        }
        return nil
    }

    // MARK: - 03-P0-1: Compositor freeze watchdog, ordering & animation zero-freeze + session lease

    @Test("03-P0-1: WindowSpaceBridge watchdog auto-thaws stuck compositor freeze within deadline")
    func compositorFreezeWatchdogAutoThaws() async throws {
        let fake = FakeSkyLightBridge()
        let bridge = WindowSpaceBridge(bridge: fake, maxFreezeDuration: 0.05)

        #expect(bridge.freezeCompositor() == true)
        #expect(bridge.isCompositorFrozen == true)
        #expect(fake.snapshot().disableUpdateCount == 1)

        try await Task.sleep(for: .milliseconds(120))
        #expect(bridge.isCompositorFrozen == false)
        #expect(fake.snapshot().reenableUpdateCount == 1)

        // Subsequent thaw must be a safe no-op without double CGSReenableUpdate.
        #expect(bridge.thawCompositor() == true)
        #expect(fake.snapshot().reenableUpdateCount == 1)
    }

    @Test("03-P0-1: AnimationWindowWriter never freezes compositor and holds session-level EnhancedUI lease")
    func animationWriterZeroCompositorFreezeAndSessionLease() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 4010
        let w1 = WindowID(401)
        axClient.setEnhancedUI(true, for: pid)
        axClient.setWindows([
            AXWindowSnapshot(
                windowID: w1,
                pid: pid,
                title: "Anim",
                frame: CGRect(x: 0, y: 0, width: 400, height: 300)
            )
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let freezer = FakeCompositorUpdateFreezer()
        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            pidLookup: { _ in pid }
        )

        let mailbox = AnimationWriteMailbox()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: accessibility)
        await writer.start()
        defer { Task { await writer.stop() } }

        // Publish 4 intermediate animation frames followed by 1 final frame.
        for step in 1...4 {
            let rect = CGRect(x: CGFloat(step * 40), y: 20, width: 400, height: 300)
            mailbox.publish([WindowFrameMutation(windowID: w1, pid: pid, frame: rect, animated: true)], isFinalBatch: false)
            await writer.waitForNextBatchHandled()
        }
        mailbox.publish([WindowFrameMutation(windowID: w1, pid: pid, frame: CGRect(x: 200, y: 20, width: 400, height: 300), animated: true)], isFinalBatch: true)
        await writer.waitForNextBatchHandled()
        await writer.stop()

        // Zero compositor freezes during animation frames.
        #expect(freezer.disableCount == 0)
        #expect(freezer.reenableCount == 0)

        // AXEnhancedUserInterface was disabled ONCE at session start and re-enabled ONCE on final batch.
        let transitions = axClient.enhancedUITransitions
        #expect(transitions.count == 2)
        #expect(transitions.first?.enabled == false)
        #expect(transitions.last?.enabled == true)
        #expect(coordinator.activeLeaseDepth(for: pid) == 0)
    }

    // MARK: - 03-P0-2: Sync restore returns real AX outcome and preserves rescue journal on failure

    @Test("03-P0-2: WindowSpaceStash preserves journal entry when sync frame restore fails")
    func syncRestoreFailurePreservesRescueJournal() throws {
        let dir = try makeTempDir(prefix: "audit-03-p0-2")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths)
        let w1 = WindowID(5101)
        let pid: pid_t = 5101

        let axClient = FakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "SlowApp", frame: CGRect(x: 100, y: 100, width: 600, height: 400))
        ], for: pid)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { _ in pid },
            displaysProvider: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        let fakeSkyLight = FakeSkyLightBridge()
        fakeSkyLight.configure { state in
            state.failSpaceCreate = true
            state.windowSpaces[w1] = [1]
            state.windowAlphas[w1] = 1.0
        }
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight),
            journal: journal,
            frameParker: parker
        )

        let stashResult = try stash.stashWindows([
            StashWindowRequest(
                windowID: w1,
                pid: pid,
                displayUUID: "D1",
                originalFrame: PersistedRect(x: 100, y: 100, width: 600, height: 400)
            )
        ])
        #expect(stashResult.methodUsed == .alphaOffscreenHide)

        // Inject AX error on restoreFrame in synchronous restore mode.
        parker.setSynchronousRestoreMode(true)
        axClient.setFrameError(.cannotComplete(pid), for: w1)

        let restoreResult = try stash.restoreAllStashedWindows()
        #expect(restoreResult.restoredWindowIDs.isEmpty)
        #expect(restoreResult.failedWindowIDs == [w1])
        // Journal MUST retain w1 so a future rescue/relaunch can recover it.
        let pending = try journal.pendingRescueEntries()
        #expect(pending.map(\.windowID) == [w1])
    }

    // MARK: - 03-P1-1: FocusedElementRoleCache lock-free EventTap read

    @Test("03-P1-1: FocusedElementRoleCache serves non-blocking text-input state with conservative transition fallback")
    func focusedElementRoleCacheLockFreeBehavior() {
        let cache = FocusedElementRoleCache()
        #expect(cache.isFocusedElementTextInput() == false)

        // Switching frontmost app invalidates fresh sample -> conservative true until AppAXThread updates.
        cache.noteFrontmostApplicationActivated(pid: 7001)
        #expect(cache.isFocusedElementTextInput() == true)

        // AppAXThread reports non-text focus -> unlocks single-key shortcuts.
        cache.update(pid: 7001, isTextInput: false)
        #expect(cache.isFocusedElementTextInput() == false)

        // Stale update from another PID is ignored.
        cache.update(pid: 7002, isTextInput: true)
        #expect(cache.isFocusedElementTextInput() == false)

        // Role & subrole classifiers match standard text controls.
        #expect(FocusedElementRoleCache.isTextInputRole("AXTextField") == true)
        #expect(FocusedElementRoleCache.isTextInputRole("AXTextArea") == true)
        #expect(FocusedElementRoleCache.isTextInputRole("AXWindow") == false)
        #expect(FocusedElementRoleCache.isTextInputSubrole("AXSearchField") == true)
        #expect(FocusedElementRoleCache.isTextInputSubrole("AXStandardWindow") == false)
    }

    // MARK: - 03-P1-3: Balanced midpoint equalSplitTileNode & nested subtree requiredMinSpan

    @MainActor
    @Test("03-P1-3: equalSplitTileNode balances 8 windows and TileEngine.resizeSplit prevents nested leaf overlap")
    func balancedEqualSplitAndNestedMinSpan() {
        let leaves = (1...8).map { TileNode.leaf(WindowLeaf(windowID: WindowID(UInt32($0)))) }
        let balanced = AppContainer.equalSplitTileNode(leaves, axis: .horizontal)

        let engine = TileEngine(minLeafSize: 120)
        var tree = TileTreeRoot(root: balanced)
        let safeArea = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let frames = engine.resolveFrames(tree: tree, in: safeArea, gap: 0)
        #expect(frames.count == 8)
        for (_, frame) in frames {
            #expect(abs(frame.width - 200.0) <= 1.0)
        }

        // Construct 4-level coaxial nested split: leaf1 | (leaf2 | (leaf3 | leaf4)).
        let s3 = SplitNode(axis: .horizontal, ratio: 0.5, first: .leaf(WindowLeaf(windowID: WindowID(3))), second: .leaf(WindowLeaf(windowID: WindowID(4))))
        let s2 = SplitNode(axis: .horizontal, ratio: 0.5, first: .leaf(WindowLeaf(windowID: WindowID(2))), second: .split(s3))
        let topSplit = SplitNode(axis: .horizontal, ratio: 0.5, first: .leaf(WindowLeaf(windowID: WindowID(1))), second: .split(s2))
        tree = TileTreeRoot(root: .split(topSplit))

        let nestedArea = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let gap: CGFloat = 10
        let rightMin = topSplit.second.requiredMinSpan(along: .horizontal, minLeafSize: 120, gap: gap)
        // s3 needs max(120/0.5, 120/0.5) + 10 = 250; s2 (ratio 0.5) needs max(120/0.5, 250/0.5) + 10 = 510.
        #expect(rightMin >= 3 * 120 + 2 * gap)
        #expect(abs(rightMin - 510.0) <= 0.5)

        _ = engine.resizeSplit(splitID: topSplit.id, newRatio: 0.98, in: &tree, safeArea: nestedArea, gap: gap, minLeafSize: 120)
        let solved = engine.resolveFrames(tree: tree, in: nestedArea, gap: gap)
        #expect(solved.count == 4)
        let rectList = Array(solved.values)
        for rect in rectList {
            #expect(rect.width >= 119.0)
        }
        for i in 0..<rectList.count {
            for j in (i + 1)..<rectList.count {
                let overlap = rectList[i].intersection(rectList[j])
                #expect(overlap.isNull || overlap.isEmpty)
            }
        }
    }

    // MARK: - 03-P1-4: Deferred stage switch preserves display scope & drains on NativeSpaceCoordinator end

    @MainActor
    @Test("03-P1-4: Deferred display-scoped switch preserves scope and drains when NativeSpaceCoordinator finishes")
    func deferredDisplayScopeAndDualCoordinatorDrain() async throws {
        let dir = try makeTempDir(prefix: "audit-03-p1-4")
        defer { try? FileManager.default.removeItem(at: dir) }

        let d1 = M2StageTestFixtures.makeMonitor(displayID: 1, displayUUID: "DISP-1", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true)
        let d2 = M2StageTestFixtures.makeMonitor(displayID: 2, displayUUID: "DISP-2", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false)
        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 101, displayStableKey: d1.stableKey, displayID: d1.displayID)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 102, frame: CGRect(x: 1500, y: 80, width: 600, height: 500), displayStableKey: d2.stableKey, displayID: d2.displayID)

        let fakeSkyLight = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fakeSkyLight)
        let clock = MutableClock()
        let realNativeSpace = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            transitionCooldownSeconds: 0.0,
            now: { clock.now }
        )
        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths)
        let stashJournal = WindowStashJournal(paths: paths)
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: stashJournal)
        let exposure = FakeDesktopExposureProvider()
        let topology = FakeDisplayTopologyProvider(monitors: [d1, d2])
        let tracker = FakeWindowTracker(windows: [w1, w2])
        let applier = FakeWindowFrameApplier()
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: stash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: realNativeSpace,
            desktopExposure: exposure,
            topologyProvider: topology,
            windowTracker: tracker,
            windowAccessibility: applier,
            stashJournal: stashJournal
        )
        try await manager.bootstrap()

        let stageA = manager.stages[0].id
        let stageB = try await manager.createStage(name: "Stage B", switchToNewStage: false).id

        // Gate both desktopExposure AND nativeSpaceCoordinator.
        exposure.setActiveState(.missionControl)
        realNativeSpace.beginNativeSpaceTransition()

        let res = try await manager.switchToStage(stageB, scope: .display(d2.stableKey), reason: .shortcut)
        if case .deferred = res {
            // expected
        } else {
            Issue.record("Expected deferred result while exposure active")
        }

        // Exposure clears first while nativeSpace transition is STILL active -> must stay deferred.
        exposure.setActiveState(.none)
        try await Task.sleep(for: .milliseconds(30))
        #expect(manager.activeStageID(forDisplayKey: d2.stableKey) == stageA)

        // Now nativeSpace transition ends -> StageManager drains deferred display-scoped switch automatically!
        realNativeSpace.endNativeSpaceTransition()
        try await Task.sleep(for: .milliseconds(60))

        // Display 2 switched to Stage B while Display 1 remained on Stage A!
        #expect(manager.activeStageID(forDisplayKey: d2.stableKey) == stageB)
        #expect(manager.activeStageID(forDisplayKey: d1.stableKey) == stageA)
    }

    // MARK: - 03-P1-5: Mission Control trigger key & hot-corner classification

    @Test("03-P1-5: EventTapThread classifies Mission Control keys and 4pt display hot corners")
    func missionControlTriggerKeysAndHotCorners() {
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 160, modifiers: []) == true) // F3
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 103, modifiers: []) == true) // F11
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 126, modifiers: [.control]) == true) // Ctrl+Up
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 125, modifiers: [.control]) == true) // Ctrl+Down
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 126, modifiers: []) == false)
        #expect(EventTapThread.isMissionControlTriggerKey(keyCode: 0, modifiers: []) == false)

        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(EventTapThread.isPointInDisplayHotCorner(CGPoint(x: 2, y: 2), displays: [display]) == true)
        #expect(EventTapThread.isPointInDisplayHotCorner(CGPoint(x: 1438, y: 898), displays: [display]) == true)
        #expect(EventTapThread.isPointInDisplayHotCorner(CGPoint(x: 700, y: 450), displays: [display]) == false)
    }

    // MARK: - 03-P1-6: Single-window stale title refresh without full-PID enumeration

    @Test("03-P1-6: WindowInventoryCoordinator.refreshFocusedWindowTitleIfStale avoids full-PID enumerateWindows")
    func focusedTitleStaleRefreshSingleWindowOnly() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 6100
        let w1 = WindowID(6101)
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Initial Tab", frame: CGRect(x: 10, y: 10, width: 800, height: 600), isFocused: true)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let monitor = M2StageTestFixtures.makeMonitor()
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.test.browser", localizedName: "Browser", isRegularActivationPolicy: true, isActive: true)
        ])
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider
        )
        _ = await coordinator.refreshAll()
        let beforeEnumCount = axClient.enumerateCount(for: pid)

        // Mutate title in AXClient.
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Updated Tab", frame: CGRect(x: 10, y: 10, width: 800, height: 600), isFocused: true)
        ], for: pid)

        // Fresh title notification suppresses fallback polling.
        await coordinator.handleAXEvent(AXObserverNotificationEvent(pid: pid, windowID: w1, kind: .titleChanged))
        let skipped = await coordinator.refreshFocusedWindowTitleIfStale(windowID: w1, pid: pid, staleThresholdSeconds: 60.0)
        #expect(skipped == nil)

        // With 0s threshold (stale), reads single window title WITHOUT full enumerateWindows.
        let updated = await coordinator.refreshFocusedWindowTitleIfStale(windowID: w1, pid: pid, staleThresholdSeconds: 0.0)
        #expect(updated?.title == "Updated Tab")
        #expect(axClient.enumerateCount(for: pid) == beforeEnumCount)
    }

    // MARK: - 03-P2-1: Fullscreen detached origin persists across StageStore reload

    @Test("03-P2-1: StageStore persists fullscreenDetachedOriginsByWindowID across restarts")
    func fullscreenDetachedOriginPersistsInStageStore() throws {
        let dir = try makeTempDir(prefix: "audit-03-p2-1")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store1 = StageStore(paths: paths)
        let s1 = try store1.createStage(name: "Work", mode: .bentoBox, primaryDisplayKey: "D1", isPinned: false)
        let wid = WindowID(8801)
        try store1.setFullscreenDetachedOrigin(
            windowID: wid,
            origin: FullscreenDetachedOriginRecord(stageIDs: [s1.id], showInAllStages: true)
        )

        let store2 = StageStore(paths: paths)
        let loaded = try store2.load()
        let restored = loaded.materializedSnapshot.fullscreenDetachedOriginsByWindowID[String(wid.rawValue)]
        #expect(restored == FullscreenDetachedOriginRecord(stageIDs: [s1.id], showInAllStages: true))

        try store2.setFullscreenDetachedOrigin(windowID: wid, origin: nil)
        let store3 = StageStore(paths: paths)
        let reloaded = try store3.load()
        #expect(reloaded.materializedSnapshot.fullscreenDetachedOriginsByWindowID[String(wid.rawValue)] == nil)
    }

    // MARK: - 03-P2-3: Shared AXReadBudget enforced in readWindowSnapshot

    @Test("03-P2-3: WindowAccessibility.readWindowSnapshot enforces AXReadBudget")
    func readWindowSnapshotEnforcesReadBudget() async throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 7701
        let w1 = WindowID(7701)
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "Doc", frame: CGRect(x: 0, y: 0, width: 500, height: 400))
        ], for: pid)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let budget = AXReadBudget(tickDuration: 10.0, maxReadsPerPIDPerTick: 1, maxGlobalReadsPerTick: 1)
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry),
            readBudget: budget,
            pidLookup: { _ in pid }
        )

        let first = try await accessibility.readWindowSnapshot(windowID: w1, pid: pid)
        #expect(first?.windowID == w1)

        do {
            _ = try await accessibility.readWindowSnapshot(windowID: w1, pid: pid)
            Issue.record("Expected readBudgetExhausted on second read within same tick")
        } catch AXClientError.readBudgetExhausted {
            // expected
        }
    }

    // MARK: - 11-P0-1: SIP-hidden & minimized background windows update records on wake & reclaim

    @MainActor
    @Test("11-P0-1: SIP-hidden and minimized inactive windows update StageStore displayKey and frame on wake & reclaim")
    func sipHiddenAndMinimizedInactiveWindowsUpdateRecords() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "audit-11-p0-1")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "PRIMARY-1",
            hardwareSerial: "SN-P1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let external = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "EXT-2",
            hardwareSerial: "SN-E2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )

        let activeWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 1,
            title: "Active",
            frame: CGRect(x: 100, y: 80, width: 600, height: 500),
            displayStableKey: primary.stableKey,
            displayID: primary.displayID
        )
        let extFrame = CGRect(x: 1540, y: 100, width: 900, height: 700)
        let hiddenWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 2,
            title: "SIPHidden",
            frame: extFrame,
            displayStableKey: external.stableKey,
            displayID: external.displayID,
            isHiddenByApp: true
        )
        let minimizedWin = M6ContinuityFixtures.makeTrackedWindow(
            id: 3,
            title: "Minimized",
            frame: CGRect(x: 1600, y: 120, width: 800, height: 600),
            displayStableKey: external.stableKey,
            displayID: external.displayID,
            isMinimized: true
        )

        let stage1 = Stage(
            name: "Active",
            mode: .native,
            windows: [activeWin.windowID],
            windowRecords: [activeWin.windowID: Stage.identityRecord(from: activeWin)],
            orderIndex: 0,
            primaryDisplayKey: primary.stableKey
        )
        let stage2 = Stage(
            name: "Background",
            mode: .native,
            windows: [hiddenWin.windowID, minimizedWin.windowID],
            windowRecords: [
                hiddenWin.windowID: Stage.identityRecord(from: hiddenWin),
                minimizedWin.windowID: Stage.identityRecord(from: minimizedWin)
            ],
            orderIndex: 1,
            primaryDisplayKey: external.stableKey
        )
        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary, external],
            initialWindows: [activeWin, hiddenWin, minimizedWin],
            stages: [stage1, stage2],
            activeStageID: stage1.id
        )

        let checkpoint = try harness.coordinator.captureCheckpoint(reason: .preSleep)
        let restoreSummary = try await harness.coordinator.restoreFromCheckpoint(checkpoint, reason: .preSleep)

        // Hidden & minimized background windows must NOT be discarded into skippedExcluded.
        #expect(!restoreSummary.skippedExcludedWindowIDs.contains(hiddenWin.windowID))
        #expect(!restoreSummary.skippedExcludedWindowIDs.contains(minimizedWin.windowID))

        // Disconnect external monitor -> holdingStage captures both -> reconnect -> reclaim updates StageStore!
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary], events: [.disconnected(external)])
        )
        let heldForExternal = harness.coordinator.heldEntries.contains { $0.missingDisplayKey == external.stableKey }
        #expect(heldForExternal)

        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary, external], events: [.connected(external)])
        )
        let updatedStage2 = harness.stageCoordinator.stage(for: stage2.id)
        #expect(updatedStage2?.windowRecords[hiddenWin.windowID]?.displayKey == external.stableKey)
        #expect(updatedStage2?.windowRecords[minimizedWin.windowID]?.displayKey == external.stableKey)
        #expect(harness.coordinator.lastRestoreSummary?.skippedExcludedWindowIDs.contains(hiddenWin.windowID) == false)
    }

    // MARK: - 11-P0-2: alphaOffscreenHide degrades to miniaturizeHide on untrusted AX / clamp rollback

    @Test("11-P0-2: .alphaOffscreenHide degrades to .miniaturizeHide and restores alpha when AX untrusted")
    func alphaOffscreenHideDegradesOnUntrustedAX() throws {
        let dir = try makeTempDir(prefix: "audit-11-p0-2")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths)
        let w1 = WindowID(6201)
        let pid: pid_t = 6201

        let axClient = FakeAXClient()
        axClient.setTrusted(false)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: nil,
            pidLookup: { _ in pid },
            displaysProvider: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        let miniaturizer = FakeWindowMiniaturizer()
        let fakeSkyLight = FakeSkyLightBridge()
        fakeSkyLight.configure { state in
            state.failSpaceCreate = true
            state.windowSpaces[w1] = [1]
            state.windowAlphas[w1] = 1.0
        }
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight),
            journal: journal,
            miniaturizer: miniaturizer,
            frameParker: parker
        )

        let result = try stash.stashWindows([
            StashWindowRequest(
                windowID: w1,
                pid: pid,
                displayUUID: "D1",
                originalFrame: PersistedRect(x: 100, y: 100, width: 800, height: 600)
            )
        ])

        // Must degrade to .miniaturizeHide and NEVER leave alpha == 0.0 ghost window behind.
        #expect(result.methodUsed == .miniaturizeHide)
        #expect(result.degradationReason == .parkOffscreenUnavailable)
        #expect(fakeSkyLight.snapshot().windowAlphas[w1] == Float(1.0))
        #expect(miniaturizer.snapshot().miniaturizedWindows.contains(w1))
    }

    // MARK: - 11-P0-3: Mirror toggle holds & restores extended display topology

    @MainActor
    @Test("11-P0-3: Mirroring holds secondary display layout and unmirroring restores original coordinates")
    func mirrorTogglePreservesAndRestoresExtendedTopology() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "audit-11-p0-3")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "MAIN-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let secondary = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "EXT-2",
            hardwareSerial: "SN-2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            isMain: false
        )
        let extRect = CGRect(x: 1500, y: 100, width: 1000, height: 700)
        let wExt = M6ContinuityFixtures.makeTrackedWindow(
            id: 21,
            title: "ExternalIDE",
            frame: extRect,
            displayStableKey: secondary.stableKey,
            displayID: secondary.displayID
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary, secondary],
            initialWindows: [wExt]
        )
        _ = try harness.coordinator.captureCheckpoint(reason: .manual)

        let mirroredSecondary = MonitorSnapshot(
            displayID: secondary.displayID,
            fingerprint: secondary.fingerprint,
            index: secondary.index,
            localizedName: secondary.localizedName,
            nickname: secondary.nickname,
            frame: primary.frame,
            visibleFrame: primary.visibleFrame,
            safeAreaFrame: primary.safeAreaFrame,
            appKitFrame: primary.appKitFrame,
            appKitVisibleFrame: primary.appKitVisibleFrame,
            appKitSafeAreaFrame: primary.appKitSafeAreaFrame,
            spacingRule: .zero,
            backingScaleFactor: primary.backingScaleFactor,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: primary.displayID
        )
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(
                monitors: [primary, mirroredSecondary],
                events: [.mirrored(displayID: secondary.displayID, masterDisplayID: primary.displayID)]
            )
        )
        let heldForSecondary = harness.coordinator.heldEntries.contains { $0.missingDisplayKey == secondary.stableKey }
        #expect(heldForSecondary)

        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(
                monitors: [primary, secondary],
                events: [.unmirrored(secondary)]
            )
        )
        #expect(harness.coordinator.heldEntries.isEmpty)
        let restoredFrame = lastAppliedFrame(for: wExt.windowID, in: harness.frameApplier)
        #expect(restoredFrame != nil)
        if let restoredFrame {
            #expect(restoredFrame.origin.x >= secondary.frame.minX)
        }
    }

    // MARK: - 11-P1-1: Slow EDID handshake after wake reclaims from fallbackPrimary

    @MainActor
    @Test("11-P1-1: Slow EDID handshake registers fallbackPrimary windows in holdingStage and reclaims on late connect")
    func slowEDIDHandshakeReclaimsFromFallbackPrimary() async throws {
        let tempDir = try M6ContinuityFixtures.makeTempDirectory(prefix: "audit-11-p1-1")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(PreSleepTransitionGate().wakeSettleDuration >= 2.0)

        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "BUILTIN-1",
            hardwareSerial: "SN-B1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let external = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "DP-EXT-2",
            hardwareSerial: "SN-DP2",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            isMain: false
        )
        let extRect = CGRect(x: 1600, y: 120, width: 1200, height: 900)
        let wExt = M6ContinuityFixtures.makeTrackedWindow(
            id: 31,
            title: "ExternalChart",
            frame: extRect,
            displayStableKey: external.stableKey,
            displayID: external.displayID
        )

        let harness = try M6ContinuityFixtures.makeContinuityHarness(
            tempDir: tempDir,
            monitors: [primary, external],
            initialWindows: [wExt]
        )
        let preSleep = try harness.coordinator.captureCheckpoint(reason: .preSleep)

        // Wake completes while external monitor is STILL handshaking EDID (only primary online).
        harness.topologyProvider.setMonitors([primary])
        _ = try await harness.coordinator.restoreFromCheckpoint(preSleep, reason: .preSleep)

        // fallbackPrimary windows must be registered in DisplayHoldingStage for the missing external monitor!
        let heldForFallbackExternal = harness.coordinator.heldEntries.contains { $0.missingDisplayKey == external.stableKey }
        #expect(heldForFallbackExternal)

        // External display finishes EDID handshake and connects later -> auto-reclaimed!
        harness.topologyProvider.setMonitors([primary, external])
        await harness.coordinator.handleTopologyChange(
            DisplayTopologyChange(monitors: [primary, external], events: [.connected(external)])
        )
        #expect(harness.coordinator.heldEntries.isEmpty)
        let reclaimedFrame = lastAppliedFrame(for: wExt.windowID, in: harness.frameApplier)
        #expect(reclaimedFrame != nil)
        if let reclaimedFrame {
            #expect(abs(reclaimedFrame.origin.x - extRect.origin.x) <= 2.0)
            #expect(abs(reclaimedFrame.origin.y - extRect.origin.y) <= 2.0)
        }
    }

    // MARK: - 11-P1-2 & 03-P2-2: Diagonal/vertical monitors & bottom-right small window not misclassified

    @Test("11-P1-2 / 03-P2-2: Diagonal monitors and bottom-right visible utility window are not falsely corner-parked")
    func diagonalMonitorsAndSmallBottomRightWindowNotCornerParked() {
        let topLeftDisplay = CGRect(x: 0, y: -1440, width: 2560, height: 1440)
        let bottomRightDisplay = CGRect(x: 2560, y: 0, width: 1512, height: 982)
        let displays = [topLeftDisplay, bottomRightDisplay]

        let normalWindowOnB = CGRect(x: 2560, y: 28, width: 1512, height: 954)
        #expect(LiveWindowFrameParker.isFrameCornerParked(normalWindowOnB, in: displays) == false)

        let smallPip = CGRect(x: bottomRightDisplay.maxX - 60, y: bottomRightDisplay.maxY - 70, width: 60, height: 70)
        #expect(LiveWindowFrameParker.isFrameCornerParked(smallPip, in: displays) == false)

        let genuinelyParked = CGRect(x: bottomRightDisplay.maxX - 2, y: bottomRightDisplay.maxY - 2, width: 800, height: 600)
        #expect(LiveWindowFrameParker.isFrameCornerParked(genuinelyParked, in: displays) == true)

        let axClient = FakeAXClient()
        let pid: pid_t = 6500
        let wid = WindowID(6501)
        let sourceRect = CGRect(x: 100, y: -1200, width: 800, height: 600)
        axClient.setWindows([AXWindowSnapshot(windowID: wid, pid: pid, title: "A", frame: sourceRect)], for: pid)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: nil,
            pidLookup: { _ in pid },
            displaysProvider: { displays }
        )
        #expect(parker.parkOffscreen(windowID: wid, originalFrame: PersistedRect(sourceRect)) == true)
        let parkedFrame = axClient.setFrameHistory.last?.frame
        #expect(parkedFrame != nil)
        if let parkedFrame {
            #expect(parkedFrame.origin.x >= bottomRightDisplay.maxX - 4)
        }
    }

    // MARK: - 11-P1-3: MonitorManager strict intersection avoids false main fallback

    @Test("11-P1-3: monitorStrictlyIntersecting returns nil for offscreen frames instead of falling back to main")
    func monitorStrictlyIntersectingReturnsNilOffscreen() {
        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "M1",
            hardwareSerial: "SN-M1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let provider = FakeDisplayTopologyProvider(monitors: [primary])
        let offscreenRect = CGRect(x: 2400, y: 100, width: 800, height: 600)

        #expect(provider.monitor(containingCGRect: offscreenRect)?.displayID == primary.displayID)
        #expect(provider.monitorStrictlyIntersecting(offscreenRect) == nil)
        #expect(provider.monitorStrictlyIntersecting(CGRect(x: 100, y: 100, width: 400, height: 300))?.displayID == primary.displayID)
    }

    // MARK: - 11-P1-4: Termination detaches observer before stopping thread & refuses dead-PID resurrection

    @Test("11-P1-4: AppAXThreadRegistry refuses dead-PID thread spawn and AXObserverLifecycleAuthority detaches before reaping")
    func terminationOrderAndNoZombieResurrection() async throws {
        let aliveLock = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [9100])
        let registry = AppAXThreadRegistry(
            observeWorkspaceNotifications: false,
            isProcessAlive: { pid in aliveLock.withLock { $0.contains(pid) } }
        )
        defer { registry.shutdownAll() }

        let axClient = FakeAXClient()
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)

        try await authority.attach(pid: 9100)
        #expect(registry.activeThreadPIDs().contains(9100))

        aliveLock.withLock { _ = $0.remove(9100) }
        await authority.reapTerminatedPIDs(runningPIDs: [])
        #expect(!registry.activeThreadPIDs().contains(9100))
        #expect(!authority.attachedPIDs().contains(9100))

        do {
            let _: Int = try await registry.schedule(for: 9100) { 42 }
            Issue.record("Expected processNotFound for dead PID")
        } catch AXClientError.processNotFound(9100) {
            // expected
        }
        #expect(!registry.activeThreadPIDs().contains(9100))
    }

    // MARK: - 11-P1-5: Cross-Space restore prefers current active user Space & empty liveWindowIDs prunes dead hosts

    @Test("11-P1-5: resolveTargetUserSpace prefers active currentSpaceID and pruneDeadStashedWindows handles empty live set")
    func crossSpaceRestoreAndEmptyLivePrune() throws {
        let displaySpaces = ManagedDisplaySpacesSnapshot(
            displayIdentifier: "DISP-A",
            currentSpaceID: 102,
            spaces: [
                SkyLightSpaceDescriptor(spaceID: 101, type: .user),
                SkyLightSpaceDescriptor(spaceID: 102, type: .user)
            ]
        )
        let entry = StashedWindowRecord(
            windowID: WindowID(9201),
            pid: 9201,
            stageID: StageID(),
            stashMethod: .privateSpace,
            originalSpaceID: 101,
            displayUUID: "DISP-A"
        )
        let resolved = WindowSpaceStash.resolveTargetUserSpace(
            for: entry,
            displays: [displaySpaces],
            fallbackTargetSpaceID: nil
        )
        #expect(resolved == 102)

        let fullscreenDisplay = ManagedDisplaySpacesSnapshot(
            displayIdentifier: "DISP-A",
            currentSpaceID: 200,
            spaces: [
                SkyLightSpaceDescriptor(spaceID: 101, type: .user),
                SkyLightSpaceDescriptor(spaceID: 200, type: .fullscreen)
            ]
        )
        #expect(
            WindowSpaceStash.resolveTargetUserSpace(
                for: entry,
                displays: [fullscreenDisplay],
                fallbackTargetSpaceID: nil
            ) == 101
        )

        let dir = try makeTempDir(prefix: "audit-11-p1-5")
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = WindowStashJournal(paths: AppSupportPaths(rootURL: dir))
        let fakeSkyLight = FakeSkyLightBridge()
        let wid = WindowID(9202)
        fakeSkyLight.configure { state in
            state.windowSpaces[wid] = [1]
        }
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight),
            journal: journal,
            isPIDAlive: { _ in false }
        )
        let stashResult = try stash.stashWindows([
            StashWindowRequest(windowID: wid, pid: 9202, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])
        #expect(stashResult.methodUsed == .privateSpace)
        let pruned = try stash.pruneDeadStashedWindows(notIn: [])
        #expect(pruned == [wid])
        #expect(try journal.pendingRescueEntries().isEmpty)
        #expect(stash.spaceBridge.ownedStashSpaceID == nil)
    }

    // MARK: - 11-P1-6 & 11-P2-1: apiDisabled observer + tracking map lifecycle purges

    @MainActor
    @Test("11-P1-6 / 11-P2-1: apiDisabled callback fires and StageManager/NativeSpace/FrameParker purge closed & dead entries")
    func apiDisabledObserverAndTrackingMapPurges() async throws {
        let fired = OSAllocatedUnfairLock(initialState: 0)
        LiveAXClient.setAPIDisabledObserver {
            fired.withLock { $0 += 1 }
        }
        defer { LiveAXClient.setAPIDisabledObserver(nil) }

        let mapped = LiveAXClient.mapAXError(.apiDisabled, context: "test", pid: 1)
        #expect(mapped == .apiDisabled)
        let firedCount = fired.withLock { $0 }
        #expect(firedCount == 1)

        let fakeSkyLight = FakeSkyLightBridge()
        let spaceCoord = NativeSpaceCoordinator(spaceBridge: WindowSpaceBridge(bridge: fakeSkyLight))
        let sid = StageID()
        spaceCoord.recordSpace(10, forDisplayKey: "OLD-DISP", stageID: sid)
        spaceCoord.recordSpace(20, forDisplayKey: "LIVE-DISP", stageID: sid)
        spaceCoord.pruneDisplays(keys: ["OLD-DISP"])
        #expect(spaceCoord.spaces(forStage: sid, displayKey: "OLD-DISP").isEmpty)
        #expect(spaceCoord.spaces(forStage: sid, displayKey: "LIVE-DISP") == [20])

        let dir = try makeTempDir(prefix: "audit-11-p2-1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [M2StageTestFixtures.makeMonitor()])
        try await harness.manager.bootstrap()
        let deadPID: pid_t = 4200
        harness.manager.recordOpenStageUnhide(pid: deadPID)
        harness.manager.recordApplicationSelfHidden(pid: deadPID)
        harness.manager.recordApplicationSelfHidden(pid: deadPID)
        harness.manager.purgeTerminatedPID(deadPID)
        #expect(!harness.manager.selfHidingSuppressedPIDs.contains(deadPID))
    }

    // MARK: - Review Remediation Tests: 03-P0-2 untrusted batch, 11-P0-2 clamp & epoch, 03-P1-2 ensuredTileTree

    @Test("03-P0-2 / 11-P1-6: unminiaturizeBatchSynchronously fails & retains rescue journal when AX is untrusted")
    func batchSyncRestoreFailsWhenAXUntrusted() throws {
        let dir = try makeTempDir(prefix: "audit-03-p0-2-untrusted-batch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let axClient = FakeAXClient(trusted: true)
        let pid: pid_t = 9301
        let w1 = WindowID(93011)
        let w2 = WindowID(93012)
        let frame1 = CGRect(x: 100, y: 100, width: 600, height: 420)
        let frame2 = CGRect(x: 200, y: 140, width: 620, height: 440)
        axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "W1", frame: frame1),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "W2", frame: frame2)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            axThreadRegistry: registry
        )
        // Use incomingWindowIDs containing a sibling of the same PID so hideSingleWindowViaParkOrMinimize
        // takes the AX minimize path rather than app-level hide.
        let wSibling = WindowID(93013)
        visibility.prepareTransition(
            incomingWindowIDs: [wSibling],
            windowPIDs: [w1: pid, w2: pid, wSibling: pid]
        )

        #expect(visibility.miniaturize(windowID: w1) == true)
        #expect(visibility.miniaturize(windowID: w2) == true)

        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: SkyLightCapabilities(
                frameworkLoaded: false,
                connection: false,
                updateFreeze: false,
                windowSpaces: false,
                windowAlpha: false,
                managedDisplaySpaces: false,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: false
            )
        )
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: skyLight),
            journal: journal,
            miniaturizer: visibility
        )
        _ = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: pid, originalFrame: PersistedRect(frame1)),
            StashWindowRequest(windowID: w2, pid: pid, originalFrame: PersistedRect(frame2))
        ])
        #expect((try journal.pendingRescueEntries()).count == 2)

        // Revoke Accessibility trust and verify BOTH single-window (count == 1) and batch (count > 1)
        // synchronous restores fail safely without deleting rescue journal entries or losing tracking.
        axClient.setTrusted(false)
        visibility.setSynchronousRestoreMode(true)
        let singleRestored = try stash.restoreWindows([w1])
        #expect(singleRestored.restoredWindowIDs.isEmpty)
        #expect(singleRestored.failedWindowIDs == [w1])
        #expect((try journal.pendingRescueEntries()).count == 2)
        #expect(visibility.isWindowHiddenParkedOrMinimized(w1) == true)

        let restored = try stash.restoreWindows([w1, w2])
        #expect(restored.restoredWindowIDs.isEmpty)
        #expect(Set(restored.failedWindowIDs) == Set([w1, w2]))
        // Rescue journal entries MUST be preserved when AX is untrusted.
        #expect((try journal.pendingRescueEntries()).count == 2)
        #expect(visibility.isWindowHiddenParkedOrMinimized(w1) == true)
        #expect(visibility.isWindowHiddenParkedOrMinimized(w2) == true)
    }

    @Test("11-P0-2: Clamp rejection restores alpha & falls back to miniaturize; stale async clamp after restore is ignored")
    func clampRejectionFallbackAndStaleEpochSuppression() async throws {
        let dir = try makeTempDir(prefix: "audit-11-p0-2-clamp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let displayBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let sourceRect = CGRect(x: 120, y: 120, width: 700, height: 500)
        let clampedRect = CGRect(x: 1220, y: 580, width: 700, height: 500) // Fully inside display!

        // Part A: Synchronous clamp rejection inside WindowSpaceStash -> restores alpha=1.0 & degrades to miniaturizeHide.
        let pidA: pid_t = 9401
        let widA = WindowID(94011)
        let widSiblingA = WindowID(94012)
        let axA = FakeAXClient(trusted: true)
        axA.setWindows([
            AXWindowSnapshot(windowID: widA, pid: pidA, title: "Clamped", frame: sourceRect),
            AXWindowSnapshot(windowID: widSiblingA, pid: pidA, title: "Sibling", frame: sourceRect)
        ], for: pidA)
        axA.setFrameOverride { frame, _, _ in
            // WindowServer clamps any offscreen target back inside displayBounds.
            frame.origin.x >= displayBounds.maxX - 10 ? clampedRect : frame
        }
        let parkerA = LiveWindowFrameParker(
            axClient: axA,
            pidLookup: { $0 == widA ? pidA : nil },
            frameLookup: { $0 == widA ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let visibilityA = LiveWindowVisibilityController(axClient: axA)
        visibilityA.prepareTransition(
            incomingWindowIDs: [widSiblingA],
            windowPIDs: [widA: pidA, widSiblingA: pidA]
        )
        let skyLightA = FakeSkyLightBridge(capabilities: .alphaOnly)
        let journalA = WindowStashJournal(paths: AppSupportPaths(rootURL: dir), durableFile: DurableFile(useFullFsync: false))
        let stashA = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: skyLightA),
            journal: journalA,
            miniaturizer: visibilityA,
            frameParker: parkerA
        )
        let stashResult = try stashA.stashWindows([
            StashWindowRequest(windowID: widA, pid: pidA, originalFrame: PersistedRect(sourceRect))
        ])
        #expect(stashResult.methodUsed == StashMethod.miniaturizeHide)
        #expect(skyLightA.snapshot().windowAlphas[widA] == 1.0)
        #expect(try axA.readWindowSnapshot(pid: pidA, windowID: widA)?.isMinimized == true)
        // After clamp rollback, the window is back at sourceRect and MUST NOT remain tracked as corner-parked.
        #expect(parkerA.isWindowTrackedAsParkedOrRolledBack(widA) == false)
        #expect(parkerA.isWindowCornerParked(windowID: widA, frame: sourceRect, in: [displayBounds]) == false)

        // Part B: Async clamp rejection whose epoch was superseded by restoreFrame MUST NOT fire onRejectedByClamp.
        let pidB: pid_t = 9402
        let widB = WindowID(94021)
        let axB = FakeAXClient(trusted: true)
        axB.setWindows([
            AXWindowSnapshot(windowID: widB, pid: pidB, title: "AsyncClamped", frame: sourceRect)
        ], for: pidB)
        let enteredParkFlag = OSAllocatedUnfairLock(initialState: false)
        let releaseParkAX = DispatchSemaphore(value: 0)
        let parkCallCount = OSAllocatedUnfairLock(initialState: 0)
        axB.setFrameOverride { frame, _, _ in
            let isFirstPark = parkCallCount.withLock { count -> Bool in
                if count == 0 && frame.origin.x >= displayBounds.maxX - 10 {
                    count += 1
                    return true
                }
                return false
            }
            if isFirstPark {
                enteredParkFlag.withLock { $0 = true }
                _ = releaseParkAX.wait(timeout: .now() + .seconds(2))
                return clampedRect
            }
            return frame
        }
        let registryB = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registryB.shutdownAll() }
        let parkerB = LiveWindowFrameParker(
            axClient: axB,
            axThreadRegistry: registryB,
            pidLookup: { $0 == widB ? pidB : nil },
            frameLookup: { $0 == widB ? sourceRect : nil },
            displaysProvider: { [displayBounds] }
        )
        let clampCallbackFired = OSAllocatedUnfairLock(initialState: 0)
        let queued = parkerB.parkOffscreen(
            windowID: widB,
            pid: pidB,
            originalFrame: PersistedRect(sourceRect),
            onRejectedByClamp: { _, _ in
                clampCallbackFired.withLock { $0 += 1 }
            }
        )
        #expect(queued == true)
        for _ in 0..<200 where !enteredParkFlag.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let enteredPark = enteredParkFlag.withLock { $0 }
        #expect(enteredPark == true)

        // User switches back to stage while clamped park AX call is still in-flight -> epoch increments.
        #expect(parkerB.restoreFrame(windowID: widB, pid: pidB, originalFrame: PersistedRect(sourceRect)) == true)
        releaseParkAX.signal()

        // Wait for queued async work on pidB's AppAXThread to drain.
        _ = try await registryB.schedule(for: pidB) { true }
        let clampCallbacks = clampCallbackFired.withLock { $0 }
        #expect(clampCallbacks == 0)
    }

    @MainActor
    @Test("03-P1-2: ensuredTileTree excludes .keepFloating rule matches and minimized windows")
    func ensuredTileTreeExcludesFloatingRulesAndMinimizedWindows() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pidTiled: pid_t = 9501
        let pidFloat: pid_t = 9502
        let wTiled = WindowID(95011)
        let wMinimized = WindowID(95012)
        let wFloating = WindowID(95021)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTiled, bundleIdentifier: "com.test.editor", localizedName: "Editor", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pidFloat, bundleIdentifier: "com.test.palette", localizedName: "Palette", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTiled, pid: pidTiled, title: "Code", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 700, height: 500), isMinimized: false),
            AXWindowSnapshot(windowID: wMinimized, pid: pidTiled, title: "Minimized", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 600, height: 420), isMinimized: true)
        ], for: pidTiled)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFloating, pid: pidFloat, title: "Floating Palette", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 420, height: 320), isMinimized: false)
        ], for: pidFloat)

        await harness.container.start()
        defer { harness.container.shutdown() }

        var rulesRecord = AppRoutingRulesRecord()
        rulesRecord.windowBehaviorRules = [
            WindowBehaviorRuleRecord(
                appBundleID: "com.test.palette",
                appName: "Palette",
                behavior: .keepFloating
            )
        ]
        harness.container.windowBehaviorRules.apply(rulesRecord: rulesRecord)

        let stage = try #require(harness.container.stageManager.activeStage)
        try await harness.container.stageManager.assignWindow(wTiled, toStageID: stage.id)
        try await harness.container.stageManager.assignWindow(wMinimized, toStageID: stage.id)
        try await harness.container.stageManager.assignWindow(wFloating, toStageID: stage.id)
        try harness.container.stageManager.setStageMode(id: stage.id, mode: .bentoBox)

        let updatedStage = try #require(harness.container.stageManager.stage(for: stage.id))
        let monitor = try #require(harness.container.monitorManager.connectedMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: updatedStage.id, displayKey: monitor.stableKey)
        harness.container.tileTreesByStageDisplay.removeValue(forKey: sdKey)

        let tree = harness.container.ensuredTileTree(for: updatedStage, monitor: monitor)
        #expect(tree.allWindowIDs == [wTiled])
        #expect(!tree.allWindowIDs.contains(wMinimized))
        #expect(!tree.allWindowIDs.contains(wFloating))
    }

    @Test("03-P0-2 / 11-P2-1: Async unminiaturize preserves restoreFrame epoch so parked window unparks immediately")
    func asyncUnminiaturizePreservesRestoreFrameEpoch() async throws {
        let displayBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let originalFrame = CGRect(x: 160, y: 120, width: 760, height: 540)
        let pid: pid_t = 9601
        let wid = WindowID(96011)
        let siblingWID = WindowID(96012)

        let axClient = FakeAXClient(trusted: true)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Parked", frame: originalFrame),
            AXWindowSnapshot(windowID: siblingWID, pid: pid, title: "Sibling", frame: originalFrame)
        ], for: pid)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: registry,
            pidLookup: { ($0 == wid || $0 == siblingWID) ? pid : nil },
            frameLookup: { $0 == wid ? originalFrame : nil },
            displaysProvider: { [displayBounds] }
        )
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            axThreadRegistry: registry,
            frameParker: parker
        )
        // Disable delayed retries so the test verifies the immediate async restoreFrame path directly.
        visibility.setRetryDelaysForTesting(unhideRestoreMs: [10_000])
        visibility.prepareTransition(
            incomingWindowIDs: [siblingWID],
            windowPIDs: [wid: pid, siblingWID: pid]
        )

        #expect(visibility.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(originalFrame)) == true)
        // Bounded wait (< 500ms, well below 10_000ms delayed retry) for Task.detached -> AppAXThread parkOffscreen.
        var parkedSnapshot: AXWindowSnapshot?
        for _ in 0..<100 {
            if let snap = try axClient.readWindowSnapshot(pid: pid, windowID: wid),
               parker.isFrameCornerParked(snap.frame, in: [displayBounds]) {
                parkedSnapshot = snap
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let confirmedParked = try #require(parkedSnapshot)
        #expect(parker.isFrameCornerParked(confirmedParked.frame, in: [displayBounds]) == true)
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wid) == true)

        // Interactive (non-sync) unminiaturize must dispatch async restoreFrame WITHOUT wiping its epoch.
        #expect(visibility.unminiaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(originalFrame)) == true)
        var restoredSnapshot: AXWindowSnapshot?
        for _ in 0..<100 {
            if let snap = try axClient.readWindowSnapshot(pid: pid, windowID: wid),
               snap.frame == originalFrame {
                restoredSnapshot = snap
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let confirmedRestored = try #require(restoredSnapshot)
        #expect(confirmedRestored.frame == originalFrame)
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wid) == false)
    }
}
