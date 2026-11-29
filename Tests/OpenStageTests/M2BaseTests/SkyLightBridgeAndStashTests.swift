@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import Testing

private enum TestInjectedError: Error {
    case boom
}

@Suite("M2Base SkyLight & WindowSpaceStash")
struct SkyLightBridgeAndStashTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2BaseSkyLightTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Live SkyLightBridge probes host symbols without crashing and degrades cleanly when missing")
    func skyLightBridgeProbeAndMissingLibraryResilience() {
        let live = SkyLightBridge()
        #expect(live.capabilities.frameworkLoaded == true)
        #expect(live.capabilities.displayUUIDBridge == true)
        #expect(live.capabilities.updateFreeze == true)
        #expect(live.capabilities.windowAlpha == true)
        #expect(live.capabilities.privateSpaceLifecycle == true)

        let missing = SkyLightBridge(frameworkPath: "/nonexistent/path/SkyLight.framework/SkyLight")
        #expect(missing.isAvailable == false)
        #expect(missing.capabilities == .unavailable)
        #expect(missing.mainConnectionID() == nil)
        #expect(missing.disableUpdate(connectionID: 1) == -1)
        #expect(missing.setWindowAlpha(connectionID: 1, windowID: WindowID(1), alpha: 0.5) == -1)
        #expect(missing.spaceCreate(connectionID: 1) == nil)
        #expect(missing.copyManagedDisplaySpaces(connectionID: 1).isEmpty)
    }

    @Test("WindowSpaceBridge guarantees balanced compositor freeze/thaw even when body throws")
    func compositorFreezeThawBalanceAndThrowSafety() {
        let fake = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fake)

        #expect(spaceBridge.isCompositorFrozen == false)

        spaceBridge.withCompositorFrozen {
            #expect(spaceBridge.isCompositorFrozen == true)
            #expect(spaceBridge.currentFreezeDepth == 1)
            spaceBridge.withCompositorFrozen {
                #expect(spaceBridge.currentFreezeDepth == 2)
            }
            #expect(spaceBridge.currentFreezeDepth == 1)
        }

        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(fake.snapshot().disableUpdateCount == 1)
        #expect(fake.snapshot().reenableUpdateCount == 1)
        #expect(fake.snapshot().freezeHistory == ["disable", "reenable"])

        #expect(throws: TestInjectedError.boom) {
            try spaceBridge.withCompositorFrozen {
                #expect(spaceBridge.isCompositorFrozen == true)
                throw TestInjectedError.boom
            }
        }
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(fake.snapshot().disableUpdateCount == 2)
        #expect(fake.snapshot().reenableUpdateCount == 2)
    }

    @Test("WindowSpaceStash persists write-ahead journal, stashes to private space, and restores alpha & space")
    func windowSpaceStashPrivateSpaceRoundtrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let fake = FakeSkyLightBridge()
        let w1 = WindowID(101)
        let w2 = WindowID(102)
        fake.configure { state in
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [2]
            state.windowAlphas[w1] = 0.75
            state.windowAlphas[w2] = 1.0
        }

        let journal = WindowStashJournal(paths: paths)
        let spawner = FakeWatchdogProcessSpawner()
        let watchdog = WindowStashWatchdog(spawner: spawner, executablePathProvider: { "/Applications/OpenStage.app/Contents/MacOS/OpenStage" })
        let stash = WindowSpaceStash(spaceBridge: WindowSpaceBridge(bridge: fake), journal: journal, watchdog: watchdog)

        let stageID = StageID()
        let result = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: 10, stageID: stageID, displayUUID: "DISPLAY-PRIMARY-UUID"),
            StashWindowRequest(windowID: w2, pid: 11, stageID: stageID, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])

        #expect(result.methodUsed == .privateSpace)
        #expect(result.stashSpaceID == 9000)
        #expect(spawner.spawnCalls.count == 1)
        #expect(fake.snapshot().disableUpdateCount == 1)
        #expect(fake.snapshot().reenableUpdateCount == 1)
        #expect(fake.snapshot().windowSpaces[w1] == [9000])
        #expect(fake.snapshot().windowSpaces[w2] == [9000])

        let persisted = try journal.readJournal()
        #expect(persisted?.entries.count == 2)
        #expect(persisted?.stashSpaceID == 9000)
        #expect(persisted?.entries.first(where: { $0.windowID == w1 })?.originalAlpha == Float(0.75))

        // Simulate original space 2 disappearing before restore -> falls back to active user space 1.
        fake.configure { state in
            state.managedDisplays = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISPLAY-PRIMARY-UUID",
                    currentSpaceID: 1,
                    spaces: [SkyLightSpaceDescriptor(spaceID: 1, type: .user)]
                )
            ]
        }

        let restored = try stash.restoreAllStashedWindows()
        #expect(Set(restored.restoredWindowIDs) == [w1, w2])
        #expect(restored.failedWindowIDs.isEmpty)
        #expect(fake.snapshot().windowSpaces[w1] == [1])
        #expect(fake.snapshot().windowSpaces[w2] == [1])
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.75))
        #expect(fake.snapshot().destroyedSpaces == [9000])
        #expect(try journal.pendingRescueEntries().isEmpty)

        stash.shutdownCleanly()
        #expect(spawner.terminatedPIDs == [42000])
    }

    @Test("WindowSpaceStash degrades privateSpace -> alphaOffscreenHide -> miniaturizeHide on failures")
    func windowSpaceStashDegradationHierarchy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let w1 = WindowID(501)
        let fake = FakeSkyLightBridge()
        let parker = FakeWindowFrameParker()
        let miniaturizer = FakeWindowMiniaturizer()

        fake.configure { state in
            state.failSpaceCreate = true
            state.windowSpaces[w1] = [1]
            state.windowAlphas[w1] = 0.85
        }
        parker.configure { state in
            state.frames[w1] = PersistedRect(x: 50, y: 60, width: 640, height: 480)
        }

        let journal = WindowStashJournal(paths: paths)
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fake),
            journal: journal,
            miniaturizer: miniaturizer,
            frameParker: parker
        )

        // Tier 1 fails (spaceCreate nil) -> Tier 2 (.alphaOffscreenHide)
        let alphaResult = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: 55, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])
        #expect(alphaResult.methodUsed == .alphaOffscreenHide)
        #expect(alphaResult.degradationReason == .privateSpaceCreateFailed)
        #expect(stash.activeDegradationMode == .alphaOffscreenHide)
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.0))
        #expect(parker.snapshot().parkedWindows.contains(w1))

        _ = try stash.restoreAllStashedWindows()
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.85))
        #expect(parker.snapshot().restoredFrames[w1] == PersistedRect(x: 50, y: 60, width: 640, height: 480))

        // Now fail alpha too -> Tier 3 (.miniaturizeHide)
        fake.configure { state in
            state.failSetWindowAlpha = true
        }
        let minResult = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: 55, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])
        #expect(minResult.methodUsed == .miniaturizeHide)
        #expect(minResult.degradationReason == .alphaSetFailed)
        #expect(miniaturizer.snapshot().miniaturizedWindows.contains(w1))

        _ = try stash.restoreAllStashedWindows()
        #expect(miniaturizer.snapshot().unminiaturizedHistory == [w1])
        #expect(fake.snapshot().disableUpdateCount == fake.snapshot().reenableUpdateCount)
    }

    @Test("WindowSpaceStash throws and keeps compositor thawed when all degradation tiers fail")
    func allTiersFailLeavesCompositorThawed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let fake = FakeSkyLightBridge(capabilities: .unavailable)
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fake),
            journal: WindowStashJournal(paths: paths),
            miniaturizer: nil
        )

        #expect(throws: WindowSpaceStashError.allDegradationMethodsFailed(.skyLightUnavailable)) {
            _ = try stash.stashWindows([StashWindowRequest(windowID: WindowID(999), pid: 1)])
        }
        #expect(stash.spaceBridge.isCompositorFrozen == false)
        #expect(try stash.journal.pendingRescueEntries().isEmpty)
    }

    @Test("StashDegradationPolicy evaluates capability matrix and runtime fallback chain")
    func stashDegradationPolicyEvaluation() {
        let fullPlan = StashDegradationPolicy.plan(for: .full)
        #expect(fullPlan.method == .privateSpace)
        #expect(fullPlan.reason == nil)
        #expect(fullPlan.fallbackChain == [.privateSpace, .alphaOffscreenHide, .miniaturizeHide])

        let alphaPlan = StashDegradationPolicy.plan(for: .alphaOnly)
        #expect(alphaPlan.method == .alphaOffscreenHide)
        #expect(alphaPlan.reason == .privateSpaceCreateFailed)

        let unavailPlan = StashDegradationPolicy.plan(for: .unavailable)
        #expect(unavailPlan.method == .miniaturizeHide)
        #expect(unavailPlan.reason == .skyLightUnavailable)

        let runtimeFallback = StashDegradationPolicy.nextFallback(
            after: .privateSpace,
            capabilities: .full,
            reason: .spaceMoveFailed
        )
        #expect(runtimeFallback?.method == .alphaOffscreenHide)
        #expect(runtimeFallback?.reason == .spaceMoveFailed)
    }

    @Test("WindowSpaceBridge balances async freeze/thaw on throw and preserves Float alpha")
    func asyncFreezeThawAndPartialRestore() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fake = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fake)

        await #expect(throws: TestInjectedError.boom) {
            try await spaceBridge.withCompositorFrozenAsync {
                #expect(spaceBridge.isCompositorFrozen == true)
                throw TestInjectedError.boom
            }
        }
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(fake.snapshot().disableUpdateCount == 1)
        #expect(fake.snapshot().reenableUpdateCount == 1)

        #expect(spaceBridge.setActiveMenuBarDisplay(identifier: "DISPLAY-PRIMARY-UUID") == true)
        #expect(fake.snapshot().activeMenuBarDisplay == "DISPLAY-PRIMARY-UUID")

        // Partial restore keeps stash space alive until last window is restored.
        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths)
        let stash = WindowSpaceStash(spaceBridge: spaceBridge, journal: journal)
        let w1 = WindowID(701)
        let w2 = WindowID(702)
        fake.configure { state in
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [1]
            state.windowAlphas[w1] = 0.35
            state.windowAlphas[w2] = 0.65
        }

        let res = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: 1, displayUUID: "DISPLAY-PRIMARY-UUID"),
            StashWindowRequest(windowID: w2, pid: 2, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])
        let sid = try #require(res.stashSpaceID)

        let partial = try stash.restoreWindows([w1])
        #expect(partial.restoredWindowIDs == [w1])
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.35))
        #expect(fake.snapshot().destroyedSpaces.isEmpty)
        #expect(try journal.pendingRescueEntries().map(\.windowID) == [w2])

        let remaining = try stash.restoreWindows([w2])
        #expect(remaining.restoredWindowIDs == [w2])
        #expect(fake.snapshot().destroyedSpaces == [sid])
        #expect(try journal.pendingRescueEntries().isEmpty)
    }

    @Test("WindowSpaceBridge serializes concurrent freeze/thaw transitions with zero ordering inversions and accurate depth on disable failure")
    func concurrentFreezeThawOrderingAndFailureDepth() {
        let fake = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fake)

        // When disableUpdate fails on 0 -> 1, freezeDepth must remain 0 and thaw must not call reenableUpdate.
        fake.configure { $0.failDisableUpdate = true }
        #expect(spaceBridge.freezeCompositor() == false)
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(spaceBridge.currentFreezeDepth == 0)
        #expect(spaceBridge.thawCompositor() == true)
        #expect(fake.snapshot().disableUpdateCount == 0)
        #expect(fake.snapshot().reenableUpdateCount == 0)

        fake.configure { $0.failDisableUpdate = false }

        // 16 concurrent workers hammering freeze/thaw & withCompositorFrozen must produce strictly alternating disable/reenable pairs.
        DispatchQueue.concurrentPerform(iterations: 16) { worker in
            for iteration in 0..<25 {
                if (worker + iteration).isMultiple(of: 2) {
                    spaceBridge.withCompositorFrozen {
                        #expect(spaceBridge.isCompositorFrozen == true)
                        // Also verify no deadlock when querying/creating spaces inside freeze body.
                        _ = spaceBridge.ownedStashSpaceID
                    }
                } else {
                    #expect(spaceBridge.freezeCompositor() == true)
                    #expect(spaceBridge.thawCompositor() == true)
                }
            }
        }

        let snap = fake.snapshot()
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(spaceBridge.currentFreezeDepth == 0)
        #expect(snap.disableUpdateCount == snap.reenableUpdateCount)
        #expect(snap.disableUpdateCount > 0)

        // Verify strict ["disable", "reenable", "disable", "reenable", ...] alternation (0 anomalies).
        var anomalies = 0
        for (idx, event) in snap.freezeHistory.enumerated() {
            let expected = idx.isMultiple(of: 2) ? "disable" : "reenable"
            if event != expected {
                anomalies += 1
            }
        }
        #expect(anomalies == 0)
        #expect(snap.freezeHistory.count == snap.disableUpdateCount * 2)
    }

    @Test("WindowSpaceStash mid-batch alphaOffscreenHide failure restores parked frames and alpha before fallback")
    func alphaOffscreenMidBatchRollbackRestoresParkedFrames() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = WindowID(601)
        let w2 = WindowID(602)
        let origFrame1 = PersistedRect(x: 40, y: 80, width: 700, height: 500)
        let origFrame2 = PersistedRect(x: 800, y: 120, width: 640, height: 480)

        let fake = FakeSkyLightBridge()
        fake.configure { state in
            state.failSpaceCreate = true
            state.failingAlphaWindowIDs = [w2]
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [1]
            state.windowAlphas[w1] = 0.85
            state.windowAlphas[w2] = 0.90
        }

        let parker = FakeWindowFrameParker()
        parker.configure { state in
            state.frames[w1] = origFrame1
            state.frames[w2] = origFrame2
        }
        let miniaturizer = FakeWindowMiniaturizer()
        let stash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fake),
            journal: WindowStashJournal(paths: AppSupportPaths(rootURL: dir)),
            miniaturizer: miniaturizer,
            frameParker: parker
        )

        // w1 succeeds setWindowAlpha(0.0) + parkOffscreen, w2 fails setWindowAlpha(0.0) ->
        // rollback must restore w1's frame and alpha before degrading to .miniaturizeHide.
        let result = try stash.stashWindows([
            StashWindowRequest(windowID: w1, pid: 10, displayUUID: "DISPLAY-PRIMARY-UUID"),
            StashWindowRequest(windowID: w2, pid: 11, displayUUID: "DISPLAY-PRIMARY-UUID")
        ])

        #expect(result.methodUsed == .miniaturizeHide)
        #expect(result.degradationReason == .alphaSetFailed)
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.85))
        #expect(parker.snapshot().parkedWindows.isEmpty)
        #expect(parker.snapshot().restoredFrames[w1] == origFrame1)
        #expect(miniaturizer.snapshot().miniaturizedWindows == [w1, w2])

        // Also verify rollback when miniaturizer is unavailable (all tiers fail and error is thrown).
        let failingStash = WindowSpaceStash(
            spaceBridge: WindowSpaceBridge(bridge: fake),
            journal: WindowStashJournal(paths: AppSupportPaths(rootURL: dir.appendingPathComponent("sub", isDirectory: true))),
            miniaturizer: nil,
            frameParker: parker
        )
        parker.configure { $0.restoredFrames.removeAll() }
        #expect(throws: WindowSpaceStashError.allDegradationMethodsFailed(.alphaSetFailed)) {
            _ = try failingStash.stashWindows([
                StashWindowRequest(windowID: w1, pid: 10, displayUUID: "DISPLAY-PRIMARY-UUID"),
                StashWindowRequest(windowID: w2, pid: 11, displayUUID: "DISPLAY-PRIMARY-UUID")
            ])
        }
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.85))
        #expect(parker.snapshot().parkedWindows.isEmpty)
        #expect(parker.snapshot().restoredFrames[w1] == origFrame1)
    }
}
