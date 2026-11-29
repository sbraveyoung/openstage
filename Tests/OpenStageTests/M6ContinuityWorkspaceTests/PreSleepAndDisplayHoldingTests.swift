@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M6 PreSleepTransitionGate, TopologyResolver & DisplayHoldingStage")
struct PreSleepAndDisplayHoldingTests {
    @Test("PreSleepTransitionGate gates during sleep and settles deterministically after wake")
    func preSleepAndWakeSettleLifecycle() async {
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let observer = FakeWorkspaceNotificationObserver()
        let settledCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let sleepEvents = OSAllocatedUnfairLock<[SleepWakeLifecycleEvent]>(initialState: [])

        let gate = PreSleepTransitionGate(
            observer: observer,
            wakeSettleDuration: 0.75,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        gate.setOnWillSleep { event in
            sleepEvents.withLock { $0.append(event) }
        }
        gate.setOnWakeSettled {
            settledCount.withLock { $0 += 1 }
        }
        gate.start()
        defer { gate.stop() }

        #expect(observer.startCount == 1)
        #expect(gate.currentPhase == .awake)
        #expect(!gate.isRelayoutGated)

        observer.emit(.willSleep)
        #expect(gate.currentPhase == .sleeping)
        #expect(gate.isRelayoutGated)
        #expect(sleepEvents.withLock { $0 } == [.willSleep])

        observer.emit(.didWake)
        #expect(gate.isRelayoutGated)
        #expect(gate.hasPendingWakeRestore)
        if case .settlingAfterWake = gate.currentPhase {
            // expected
        } else {
            Issue.record("Expected settlingAfterWake phase after didWake")
        }

        await sleepController.waitUntilSleepCount(1)
        #expect(settledCount.withLock { $0 } == 0)

        clock.advance(by: 0.80)
        sleepController.resumeNext()
        await gate.waitForSettleTask()

        #expect(gate.currentPhase == .awake)
        #expect(!gate.isRelayoutGated)
        #expect(!gate.hasPendingWakeRestore)
        #expect(settledCount.withLock { $0 } == 1)
    }

    @Test("PreSleepTransitionGate holds wake restore while screen is locked until unlock + settle")
    func screenLockDelaysWakeSettleUntilUnlock() async {
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let observer = FakeWorkspaceNotificationObserver()
        let settledCount = OSAllocatedUnfairLock<Int>(initialState: 0)

        let gate = PreSleepTransitionGate(
            observer: observer,
            wakeSettleDuration: 0.75,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        gate.setOnWakeSettled {
            settledCount.withLock { $0 += 1 }
        }
        gate.start()
        defer { gate.stop() }

        observer.emit(.willSleep)
        observer.emit(.screenLocked)
        observer.emit(.didWake)

        // Screen is still locked: MUST remain gated and MUST NOT schedule settle or fire onWakeSettled.
        #expect(gate.currentPhase == .locked)
        #expect(gate.isRelayoutGated)
        #expect(gate.hasPendingWakeRestore)
        #expect(sleepController.recordedDurations.isEmpty)
        #expect(settledCount.withLock { $0 } == 0)

        // Unlock triggers settle window.
        observer.emit(.screenUnlocked)
        #expect(gate.isRelayoutGated)
        await sleepController.waitUntilSleepCount(1)

        clock.advance(by: 0.75)
        sleepController.resumeNext()
        await gate.waitForSettleTask()

        #expect(gate.currentPhase == .awake)
        #expect(!gate.isRelayoutGated)
        #expect(settledCount.withLock { $0 } == 1)
    }

    @Test("PreSleepTransitionGate cancels stale settle task on rapid sleep-wake-sleep burst")
    func rapidSleepBurstCancelsPriorSettle() async {
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let settledCount = OSAllocatedUnfairLock<Int>(initialState: 0)

        let gate = PreSleepTransitionGate(
            wakeSettleDuration: 0.75,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        gate.setOnWakeSettled {
            settledCount.withLock { $0 += 1 }
        }

        gate.handleEvent(.willSleep)
        gate.handleEvent(.didWake)
        await sleepController.waitUntilSleepCount(1)

        // Re-sleep before settle finishes -> cancels settle #1.
        gate.handleEvent(.willSleep)
        #expect(gate.currentPhase == .sleeping)
        #expect(settledCount.withLock { $0 } == 0)

        // Second wake -> schedules settle #2.
        gate.handleEvent(.didWake)
        await sleepController.waitUntilSleepCount(2)
        clock.advance(by: 0.75)
        sleepController.resumeNext()
        await gate.waitForSettleTask()

        #expect(gate.currentPhase == .awake)
        #expect(settledCount.withLock { $0 } == 1)
    }

    @Test("ContinuityTopologyResolver prioritizes exactStableKey > displayUUID > vendorModelAndDimensions > fallbackPrimary")
    func topologyResolutionPriority() {
        let resolver = ContinuityTopologyResolver()
        let primary = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-PRIMARY",
            hardwareSerial: "SN-PRIMARY",
            vendorID: 0x0610,
            modelID: 0x1000,
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            isMain: true
        )
        let secondary = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "UUID-EXT-NEW",
            hardwareSerial: nil,
            vendorID: 0x10AC,
            modelID: 0xD002,
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            isMain: false
        )

        // 1. exactStableKey
        let exact = resolver.resolveDisplay(
            forKey: primary.stableKey,
            fingerprint: primary.fingerprint,
            expectedBounds: primary.frame,
            in: [primary, secondary],
            allowFallbackToPrimary: true
        )
        #expect(exact.confidence == .exactStableKey)
        #expect(exact.matchedMonitor?.displayID == 1)

        // 2. displayUUID (when key differs but UUID matches)
        let uuidMatch = resolver.resolveDisplay(
            forKey: "OLD-SERIAL-KEY",
            fingerprint: DisplayFingerprint(displayUUID: "UUID-EXT-NEW", hardwareSerial: "OLD-SN"),
            expectedBounds: nil,
            in: [primary, secondary],
            allowFallbackToPrimary: true
        )
        #expect(uuidMatch.confidence == .displayUUID)
        #expect(uuidMatch.matchedMonitor?.displayID == 2)

        // 3. vendorModelAndDimensions (USB-C dock rotated displayUUID, no serial)
        let vendorMatch = resolver.resolveDisplay(
            forKey: "ROTATED-UUID-OLD",
            fingerprint: DisplayFingerprint(displayUUID: "ROTATED-UUID-OLD", hardwareSerial: nil, vendorID: 0x10AC, modelID: 0xD002),
            expectedBounds: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            in: [primary, secondary],
            allowFallbackToPrimary: false
        )
        #expect(vendorMatch.confidence == .vendorModelAndDimensions)
        #expect(vendorMatch.matchedMonitor?.displayID == 2)

        // 4. fallbackPrimary
        let fallback = resolver.resolveDisplay(
            forKey: "MISSING-MONITOR",
            fingerprint: DisplayFingerprint(displayUUID: "MISSING-UUID", hardwareSerial: "SN-GONE", vendorID: 0x9999, modelID: 0x9999),
            expectedBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            in: [primary, secondary],
            allowFallbackToPrimary: true
        )
        #expect(fallback.confidence == .fallbackPrimary)
        #expect(fallback.matchedMonitor?.displayID == 1)

        // 5. unmatched when fallback disallowed
        let unmatched = resolver.resolveDisplay(
            forKey: "MISSING-MONITOR",
            fingerprint: DisplayFingerprint(displayUUID: "MISSING-UUID"),
            expectedBounds: nil,
            in: [primary, secondary],
            allowFallbackToPrimary: false
        )
        #expect(unmatched.confidence == .unmatched)
        #expect(unmatched.matchedMonitor == nil)
    }

    @Test("ContinuityTopologyResolver projects frames proportionally across resolution changes and clamps within safe area")
    func proportionalSafeAreaFrameProjection() {
        let resolver = ContinuityTopologyResolver()
        let sourceSafeArea = CGRect(x: 0, y: 40, width: 2000, height: 1000)
        let targetMonitor = M6ContinuityFixtures.makeMonitor(
            displayID: 1,
            displayUUID: "UUID-1",
            hardwareSerial: "SN-1",
            index: 1,
            frame: CGRect(x: 0, y: 0, width: 1000, height: 600),
            safeAreaFrame: CGRect(x: 0, y: 24, width: 1000, height: 500),
            backingScaleFactor: 2.0,
            isMain: true
        )

        // Half-width right-half window on 2000x1000 -> 1000x500 should scale to 500x250 on right half.
        let original = CGRect(x: 1000, y: 240, width: 1000, height: 500)
        let resolved = resolver.resolveWindowFrame(
            originalFrame: original,
            sourceSafeArea: sourceSafeArea,
            targetMonitor: targetMonitor,
            confidence: .fallbackPrimary
        )

        #expect(resolved.frame == CGRect(x: 500, y: 124, width: 500, height: 250))
        #expect(targetMonitor.safeAreaFrame.contains(resolved.frame))
    }

    @Test("DisplayHoldingStage preserves disconnected monitor windows and prevents user-relocated yank-back")
    func displayHoldingAntiYankBack() {
        let clock = MutableClock()
        let holding = DisplayHoldingStage(now: { clock.now })
        let resolver = ContinuityTopologyResolver()

        let external = M6ContinuityFixtures.makeMonitor(
            displayID: 2,
            displayUUID: "EXT-UUID",
            hardwareSerial: "SN-EXT",
            index: 2,
            frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            isMain: false
        )
        let topology = DisplayTopologyRecord(
            fingerprint: external.fingerprint,
            bounds: PersistedRect(external.frame),
            safeArea: PersistedRect(external.safeAreaFrame),
            isPrimary: false
        )

        let stageID = StageID()
        let win1 = WindowIdentityRecord(
            windowID: WindowID(101),
            pid: 500,
            bundleIdentifier: "com.apple.Terminal",
            title: "KeepHeld",
            displayKey: external.stableKey,
            lastKnownFrame: PersistedRect(x: 1500, y: 100, width: 800, height: 600)
        )
        let win2 = WindowIdentityRecord(
            windowID: WindowID(102),
            pid: 501,
            bundleIdentifier: "com.apple.Safari",
            title: "UserMoved",
            displayKey: external.stableKey,
            lastKnownFrame: PersistedRect(x: 2400, y: 100, width: 800, height: 600)
        )
        let stageSnapshot = StageSnapshotRecord(
            id: stageID,
            name: "External Stage",
            primaryDisplayKey: external.stableKey,
            windowIDs: [win1.windowID, win2.windowID],
            windows: [win1, win2]
        )

        _ = holding.holdDisplay(
            topology: topology,
            stages: [stageSnapshot],
            windows: [(win1, stageID), (win2, stageID)]
        )

        #expect(holding.entries.count == 1)
        #expect(holding.markWindowRelocatedByUser(win2.windowID))

        // Export & reload persistence records should exclude user-relocated win2.
        let exported = holding.exportRecords()
        #expect(exported.count == 1)
        #expect(exported[0].stages[0].windowIDs == [win1.windowID])

        // Reclaim when external returns: only win1 is reclaimed; win2 is NOT yanked back.
        let reclaimed = holding.reclaim(for: external, resolver: resolver)
        #expect(reclaimed.count == 1)
        #expect(reclaimed[0].activeHeldWindows.map(\.record.windowID) == [win1.windowID])
        #expect(holding.isEmpty)
    }

    @Test("PreSleepTransitionGate sets didCompleteWakeSettle strictly on genuine wake settle completion")
    func didCompleteWakeSettleFlagLifecycle() async {
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let gate = PreSleepTransitionGate(
            wakeSettleDuration: 0.5,
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )
        let stream = gate.subscribeTransitions()
        var iterator = stream.makeAsyncIterator()

        // Plain lock -> unlock without sleep: didCompleteWakeSettle MUST be false.
        gate.handleEvent(.screenLocked)
        let lockT = await iterator.next()
        #expect(lockT?.didCompleteWakeSettle == false)
        #expect(lockT?.isRelayoutGated == true)

        gate.handleEvent(.screenUnlocked)
        let plainUnlockT = await iterator.next()
        #expect(plainUnlockT?.phase == .awake)
        #expect(plainUnlockT?.isRelayoutGated == false)
        #expect(plainUnlockT?.didCompleteWakeSettle == false)

        // Genuine sleep -> wake -> settle: only final settle transition has didCompleteWakeSettle == true.
        gate.handleEvent(.willSleep)
        let sleepT = await iterator.next()
        #expect(sleepT?.didCompleteWakeSettle == false)

        gate.handleEvent(.didWake)
        let wakeT = await iterator.next()
        #expect(wakeT?.didCompleteWakeSettle == false)
        await sleepController.waitUntilSleepCount(1)

        clock.advance(by: 0.6)
        sleepController.resumeNext()
        await gate.waitForSettleTask()
        let settledT = await iterator.next()
        #expect(settledT?.phase == .awake)
        #expect(settledT?.isRelayoutGated == false)
        #expect(settledT?.didCompleteWakeSettle == true)

        // Zero-duration settle completes immediately with didCompleteWakeSettle == true.
        let immediateGate = PreSleepTransitionGate(wakeSettleDuration: 0, now: { clock.now })
        let immStream = immediateGate.subscribeTransitions()
        var immIter = immStream.makeAsyncIterator()

        immediateGate.handleEvent(.willSleep)
        _ = await immIter.next()
        immediateGate.handleEvent(.didWake)
        let immWakeT = await immIter.next()
        #expect(immWakeT?.phase == .awake)
        #expect(immWakeT?.isRelayoutGated == false)
        #expect(immWakeT?.didCompleteWakeSettle == true)
    }

    @Test("DisplayHoldingStage.holdSavedStage preserves sourceTopology and allocates collision-free synthetic IDs")
    func holdSavedStageUsesSourceTopologyAndCollisionFreeIDs() async throws {
        let holding = DisplayHoldingStage()
        let extFP = DisplayFingerprint(displayUUID: "EXT-4K", hardwareSerial: "SN-4K", vendorID: 0x10AC, modelID: 0x4000)
        let sourceTopo = DisplayTopologyRecord(
            fingerprint: extFP,
            bounds: PersistedRect(x: 1920, y: 0, width: 3840, height: 2160),
            safeArea: PersistedRect(x: 1920, y: 32, width: 3840, height: 2128),
            isPrimary: false,
            nickname: "Studio 4K"
        )

        // Construct two StageIDs guaranteed to share the exact same first UUID byte (uuid.0 == 0xAA).
        let stageID1 = StageID(try #require(UUID(uuidString: "AA000000-0000-4000-8000-000000000001")))
        let stageID2 = StageID(try #require(UUID(uuidString: "AA000000-0000-4000-8000-000000000002")))

        let savedStage1 = SavedSetupStageRecord(
            stageID: stageID1,
            name: "ExtStage 1",
            mode: .native,
            displayKey: extFP.stableKey,
            windows: [
                SavedSetupWindowRecord(
                    bundleIdentifier: "com.apple.Terminal",
                    appName: "Terminal",
                    titlePattern: "Term 1",
                    frame: PersistedRect(x: 2000, y: 100, width: 1200, height: 800)
                )
            ]
        )
        let savedStage2 = SavedSetupStageRecord(
            stageID: stageID2,
            name: "ExtStage 2",
            mode: .native,
            displayKey: extFP.stableKey,
            windows: [
                SavedSetupWindowRecord(
                    bundleIdentifier: "com.apple.Safari",
                    appName: "Safari",
                    titlePattern: "Safari 1",
                    frame: PersistedRect(x: 3200, y: 100, width: 1200, height: 800)
                )
            ]
        )

        await holding.holdSavedStage(
            savedStage1,
            missingDisplayKey: extFP.stableKey,
            displayFingerprint: extFP,
            sourceTopology: sourceTopo
        )
        await holding.holdSavedStage(
            savedStage2,
            missingDisplayKey: extFP.stableKey,
            displayFingerprint: extFP,
            sourceTopology: sourceTopo
        )

        #expect(holding.entries.count == 1)
        let entry = try #require(holding.entries.first)
        #expect(entry.displayTopology?.bounds == sourceTopo.bounds)
        #expect(entry.displayTopology?.safeArea == sourceTopo.safeArea)
        #expect(entry.stages.count == 2)
        #expect(entry.heldWindows.count == 2)
        let heldIDs = Set(entry.heldWindows.keys)
        #expect(heldIDs.count == 2)
    }
}
