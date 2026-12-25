@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private actor AsyncTestGate {
    private var isOpen = false
    private var entered = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if isOpen { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if isOpen {
                cont.resume()
            } else {
                openWaiters.append(cont)
            }
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if entered {
                cont.resume()
            } else {
                enterWaiters.append(cont)
            }
        }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

@Suite("Capture Adaptive Quality Tier Hardening & Monolith Decomposition Smoke Tests", .serialized)
struct CaptureAndMonolithRefactorTests {
    @Test("NoOpSingleWindowCaptureProvider and LiveSingleWindowCaptureProvider handle no-stream and rapid back-to-back quality tier transitions idempotently without races")
    func rapidBackToBackQualityTierCallsAreRaceFreeAndIdempotent() async {
        let noop = NoOpSingleWindowCaptureProvider()
        _ = await noop.startCapture(
            windowID: 1001,
            preset: .auto,
            preferJPEG: false,
            onEvent: { _ in }
        )
        #expect(noop.currentQualityTier == .high)

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    let tier: RemoteAdaptiveQualityTier = (idx % 2 == 0) ? .medium : .low
                    noop.applyAdaptiveQualityTier(tier)
                    noop.requestKeyframe()
                }
            }
        }
        noop.applyAdaptiveQualityTier(.medium)
        noop.applyAdaptiveQualityTier(.low)
        noop.applyAdaptiveQualityTier(.low)
        #expect(noop.currentQualityTier == .low)
        #expect(noop.appliedQualityTiers.count == 27)
        await noop.stopCapture()
        #expect(noop.activeWindowID == nil)

        // LiveSingleWindowCaptureProvider with no active stream must treat rapid back-to-back and concurrent
        // applyAdaptiveQualityTier(.medium) / applyAdaptiveQualityTier(.low) calls as safe idempotent no-ops.
        let live = LiveSingleWindowCaptureProvider()
        live.applyAdaptiveQualityTier(.medium)
        live.applyAdaptiveQualityTier(.low)
        live.applyAdaptiveQualityTier(.low)
        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    let tier: RemoteAdaptiveQualityTier = (idx % 3 == 0) ? .high : ((idx % 3 == 1) ? .medium : .low)
                    live.applyAdaptiveQualityTier(tier)
                    live.requestKeyframe()
                }
            }
        }
        await live.flushOutputQueueForTesting()
        let snap = live.debugSessionSnapshotForTesting()
        #expect(snap.qualityTier == .high)
        #expect(snap.width == 0 && snap.height == 0)
        #expect(snap.encoderID == nil)
        await live.stopCapture()
    }

    @Test("LiveSingleWindowCaptureProvider overlapping slow resize serializes updateConfiguration without double-invalidating or clobbering newer tier")
    func overlappingSlowResizeNeverDoubleInvalidatesOrClobbersNewerTier() async {
        let provider = LiveSingleWindowCaptureProvider()
        let mediumGate = AsyncTestGate()
        let lowAppliedGate = AsyncTestGate()
        let invalidationsLock = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Int]())
        let concurrencyLock = OSAllocatedUnfairLock(initialState: (inFlight: 0, maxInFlight: 0, lowStarted: false))

        let initialEncoderID = provider.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { width, _, _ in
                concurrencyLock.withLock { state in
                    state.inFlight += 1
                    state.maxInFlight = max(state.maxInFlight, state.inFlight)
                    if width == 720 {
                        state.lowStarted = true
                    }
                }
                defer {
                    concurrencyLock.withLock { $0.inFlight -= 1 }
                }
                if width == 960 {
                    // Simulate SCStream.updateConfiguration stalling >3s on .medium resize
                    await mediumGate.enterAndWait()
                } else if width == 720 {
                    await lowAppliedGate.open()
                }
            },
            onEncoderInvalidated: { encoderID in
                invalidationsLock.withLock { counts in
                    counts[encoderID, default: 0] += 1
                }
            }
        )

        let initialSnap = provider.debugSessionSnapshotForTesting()
        #expect(initialSnap.width == 1280 && initialSnap.height == 720)
        #expect(initialSnap.streamWidth == 1280 && initialSnap.streamHeight == 720)
        #expect(initialSnap.qualityTier == .high)

        // Start .medium resize and wait until its updateConfiguration stalls.
        provider.applyAdaptiveQualityTier(.medium)
        await mediumGate.waitUntilEntered()

        // Overlap .low resize while .medium is still awaiting updateConfiguration:
        // serialized drain loop MUST NOT invoke .low's updateConfiguration concurrently.
        provider.applyAdaptiveQualityTier(.low)
        try? await Task.sleep(for: .milliseconds(25))
        let whileStalled = concurrencyLock.withLock { $0 }
        #expect(whileStalled.maxInFlight == 1)
        #expect(whileStalled.lowStarted == false)

        // Release the stalled .medium updateConfiguration; drain loop skips .medium's encoder
        // and immediately converges stream & encoder to .low (720x404), invalidating initialEncoderID once.
        await mediumGate.open()
        await lowAppliedGate.enterAndWait()
        await provider.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider.flushOutputQueueForTesting()

        let finalSnap = provider.debugSessionSnapshotForTesting()
        let finalConcurrency = concurrencyLock.withLock { $0 }
        #expect(finalConcurrency.maxInFlight == 1)
        #expect(finalSnap.qualityTier == .low)
        #expect(finalSnap.width == 720 && finalSnap.height == 404)
        #expect(finalSnap.streamWidth == 720 && finalSnap.streamHeight == 404)
        let lowEncoderID = finalSnap.encoderID
        if let initialEncoderID {
            #expect(lowEncoderID != nil && lowEncoderID != initialEncoderID)
            #expect(invalidationsLock.withLock { $0[initialEncoderID] } == 1)
        }
        if let lowEncoderID {
            #expect(invalidationsLock.withLock { $0[lowEncoderID] ?? 0 } == 0)
        }

        await provider.stopCapture()
        if let lowEncoderID {
            #expect(invalidationsLock.withLock { $0[lowEncoderID] } == 1)
        }
    }

    @Test("LiveSingleWindowCaptureProvider non-resize bitrate/fps update skips superseded quality tier on outputQueue and recovers missing H.264 encoder")
    func nonResizeBitrateUpdateGuardsMatchingQualityTier() async {
        let provider = LiveSingleWindowCaptureProvider()
        let propertyUpdatesLock = OSAllocatedUnfairLock(initialState: [(fps: Int, bitrateKbps: Int)]())

        // 320x240 scales 2x to 640x480 across .high/.medium/.low, exercising the non-resize branch.
        _ = provider.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 320, height: 240),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { _, _, _ in },
            onEncoderPropertyUpdated: { _, fps, bitrate in
                propertyUpdatesLock.withLock { $0.append((fps: fps, bitrateKbps: bitrate)) }
            }
        )

        provider.holdOutputQueueForTesting {
            provider.applyAdaptiveQualityTier(.medium)
            provider.applyAdaptiveQualityTier(.low)
        }
        await provider.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider.flushOutputQueueForTesting()

        let updates = propertyUpdatesLock.withLock { $0 }
        #expect(updates.count == 1)
        #expect(updates.first?.fps == RemoteAdaptiveQualityTier.low.resolvedTargetFPS(for: .auto))
        #expect(updates.first?.bitrateKbps == RemoteAdaptiveQualityTier.low.resolvedBitrateKbps(for: .auto))
        await provider.stopCapture()

        // Also verify non-resize branch creates a fresh H.264 encoder when s.encoder == nil && !s.preferJPEG.
        let recoveryProvider = LiveSingleWindowCaptureProvider()
        _ = recoveryProvider.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 320, height: 240),
            preset: .auto,
            preferJPEG: false,
            omitInitialEncoder: true,
            onUpdateConfig: { _, _, _ in }
        )
        let beforeRecovery = recoveryProvider.debugSessionSnapshotForTesting()
        #expect(beforeRecovery.encoderID == nil && beforeRecovery.preferJPEG == false)

        recoveryProvider.applyAdaptiveQualityTier(.medium)
        await recoveryProvider.waitForAdaptiveTierUpdatesToSettleForTesting()
        await recoveryProvider.flushOutputQueueForTesting()

        let afterRecovery = recoveryProvider.debugSessionSnapshotForTesting()
        #expect(afterRecovery.qualityTier == .medium)
        #expect(afterRecovery.width == 640 && afterRecovery.height == 480)
        #expect(afterRecovery.encoderID != nil && afterRecovery.preferJPEG == false)
        await recoveryProvider.stopCapture()
    }

    @Test("LiveSingleWindowCaptureProvider non-resize tier bounce .high -> .medium -> .high mid-VTSessionSetProperty restores .high FPS and bitrate")
    func nonResizeTierBounceMidPropertyUpdateRestoresHighBitrateAndFPS() async {
        // [R2-P2-1] On a non-resizing 640x480 window (320x240 @ 2x across all tiers), bouncing .high -> .medium -> .high
        // right after VTSessionSetProperty mutates the active encoder to .medium must still record the applied .medium
        // properties so the next drain iteration restores .high (30 fps / 2500 kbps) onto the live VTCompressionSession.
        let provider = LiveSingleWindowCaptureProvider()
        let propertyUpdatesLock = OSAllocatedUnfairLock(initialState: [(fps: Int, bitrateKbps: Int)]())
        let bouncedOnceLock = OSAllocatedUnfairLock(initialState: false)
        let highFPS = RemoteAdaptiveQualityTier.high.resolvedTargetFPS(for: .auto)
        let highBitrate = RemoteAdaptiveQualityTier.high.resolvedBitrateKbps(for: .auto)
        let mediumFPS = RemoteAdaptiveQualityTier.medium.resolvedTargetFPS(for: .auto)

        _ = provider.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 320, height: 240),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { _, _, _ in },
            onEncoderPropertyUpdated: { _, fps, bitrate in
                propertyUpdatesLock.withLock { $0.append((fps: fps, bitrateKbps: bitrate)) }
            },
            onAfterSetEncoderProperties: { fps, _ in
                guard fps == mediumFPS else { return }
                let shouldBounce = bouncedOnceLock.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldBounce {
                    provider.applyAdaptiveQualityTier(.high)
                }
            }
        )

        provider.applyAdaptiveQualityTier(.medium)
        await provider.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider.flushOutputQueueForTesting()

        let snap = provider.debugSessionSnapshotForTesting()
        let encoderProps = await provider.debugEncoderAppliedPropertiesForTesting()
        let updates = propertyUpdatesLock.withLock { $0 }

        #expect(snap.qualityTier == .high)
        #expect(snap.width == 640 && snap.height == 480)
        #expect(snap.encoderID != nil && snap.preferJPEG == false)
        #expect(encoderProps.cachedFPS == highFPS)
        #expect(encoderProps.cachedBitrateKbps == highBitrate)
        #expect(encoderProps.liveFPS == highFPS)
        #expect(encoderProps.liveBitrateKbps == highBitrate)
        #expect(updates.last?.fps == highFPS)
        #expect(updates.last?.bitrateKbps == highBitrate)
        await provider.stopCapture()
    }

    @Test("LiveSingleWindowCaptureProvider serializes out-of-order stream reconfigurations, preserves active encoder on mid-creation tier bounce, and converges on failed overlapping resize")
    func serializedStreamUpdatesPreventOutOfOrderDimensionDesyncAndFailedOverlapDrop() async {
        // 1. [P1-2] Out-of-order stream update: .medium suspends before configuring stream while .low requests next;
        // serialized reconfiguration must ensure final configured stream dimensions match final encoder dimensions (720x404).
        let provider1 = LiveSingleWindowCaptureProvider()
        let mediumStreamGate = AsyncTestGate()
        let configuredStreamSizesLock = OSAllocatedUnfairLock(initialState: [(width: Int, height: Int)]())
        let inFlight1Lock = OSAllocatedUnfairLock(initialState: (current: 0, maxConcurrent: 0))

        _ = provider1.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { width, height, _ in
                inFlight1Lock.withLock {
                    $0.current += 1
                    $0.maxConcurrent = max($0.maxConcurrent, $0.current)
                }
                defer { inFlight1Lock.withLock { $0.current -= 1 } }
                if width == 960 {
                    await mediumStreamGate.enterAndWait()
                }
                configuredStreamSizesLock.withLock { $0.append((width: width, height: height)) }
            }
        )

        provider1.applyAdaptiveQualityTier(.medium)
        await mediumStreamGate.waitUntilEntered()
        provider1.applyAdaptiveQualityTier(.low)
        try? await Task.sleep(for: .milliseconds(25))
        await mediumStreamGate.open()
        await provider1.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider1.flushOutputQueueForTesting()

        let snap1 = provider1.debugSessionSnapshotForTesting()
        let lastStreamSize1 = configuredStreamSizesLock.withLock { $0.last }
        #expect(inFlight1Lock.withLock { $0.maxConcurrent } == 1)
        #expect(snap1.qualityTier == .low)
        #expect(snap1.width == 720 && snap1.height == 404)
        #expect(snap1.streamWidth == 720 && snap1.streamHeight == 404)
        #expect(snap1.encoderID != nil && snap1.preferJPEG == false)
        #expect(lastStreamSize1?.width == snap1.width && lastStreamSize1?.height == snap1.height)
        await provider1.stopCapture()

        // 2. [P1-1B / P1-2] .medium stream update (960x540) succeeds while outputQueue is held, then .low (720x404) is requested
        // and .low's stream update throws: session must converge encoder & stream cleanly with non-nil encoder and matching dimensions.
        let provider2 = LiveSingleWindowCaptureProvider()
        let mediumConfiguredGate = AsyncTestGate()
        let lowFailedGate = AsyncTestGate()
        let lastStream2Lock = OSAllocatedUnfairLock(initialState: (width: 1280, height: 720))

        _ = provider2.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { width, height, _ in
                if width == 720 {
                    await lowFailedGate.open()
                    throw NSError(domain: "CaptureAndMonolithRefactorTests", code: -1)
                }
                lastStream2Lock.withLock { $0 = (width: width, height: height) }
                if width == 960 {
                    await mediumConfiguredGate.open()
                }
            }
        )

        let holdEntered = AsyncTestGate()
        let holdRelease = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            provider2.holdOutputQueueForTesting {
                Task { await holdEntered.open() }
                holdRelease.wait()
            }
        }
        await holdEntered.enterAndWait()
        provider2.applyAdaptiveQualityTier(.medium)
        await mediumConfiguredGate.enterAndWait()
        provider2.applyAdaptiveQualityTier(.low)
        holdRelease.signal()
        await lowFailedGate.enterAndWait()
        await provider2.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider2.flushOutputQueueForTesting()

        let snap2 = provider2.debugSessionSnapshotForTesting()
        let stream2 = lastStream2Lock.withLock { $0 }
        #expect(snap2.qualityTier == .medium)
        #expect(snap2.encoderID != nil)
        #expect(snap2.preferJPEG == false)
        #expect(snap2.width == 960 && snap2.height == 540)
        #expect(snap2.streamWidth == stream2.width && snap2.streamHeight == stream2.height)
        #expect(snap2.width == stream2.width && snap2.height == stream2.height)
        await provider2.stopCapture()

        // 3. [P1-1A] Tier bounce .high -> .medium -> .high while .medium is creating its replacement encoder on outputQueue:
        // active .high encoder must NEVER be detached to nil or invalidated, superseded .medium replacement must be invalidated once,
        // and final stream + encoder dimensions must converge back to .high (1280x720).
        let provider3 = LiveSingleWindowCaptureProvider()
        let bounceInvalidationsLock = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Int]())
        let bouncedOnceLock = OSAllocatedUnfairLock(initialState: false)
        let lastStream3Lock = OSAllocatedUnfairLock(initialState: (width: 1280, height: 720))

        let highEncoderID = provider3.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { width, height, _ in
                lastStream3Lock.withLock { $0 = (width: width, height: height) }
            },
            onEncoderInvalidated: { encoderID in
                bounceInvalidationsLock.withLock { $0[encoderID, default: 0] += 1 }
            },
            onBeforeCreateEncoder: { width, _ in
                guard width == 960 else { return }
                let shouldBounce = bouncedOnceLock.withLock { already in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldBounce {
                    // Verify active .high encoder is STILL attached (not detached to nil) before createH264Encoder!
                    let midSnap = provider3.debugSessionSnapshotForTesting()
                    #expect(midSnap.encoderID != nil)
                    provider3.applyAdaptiveQualityTier(.high)
                }
            }
        )

        provider3.applyAdaptiveQualityTier(.medium)
        await provider3.waitForAdaptiveTierUpdatesToSettleForTesting()
        await provider3.flushOutputQueueForTesting()

        let snap3 = provider3.debugSessionSnapshotForTesting()
        let stream3 = lastStream3Lock.withLock { $0 }
        let bounceInvalidations = bounceInvalidationsLock.withLock { $0 }
        #expect(snap3.qualityTier == .high)
        #expect(snap3.width == 1280 && snap3.height == 720)
        #expect(snap3.streamWidth == 1280 && snap3.streamHeight == 720)
        #expect(stream3.width == 1280 && stream3.height == 720)
        #expect(snap3.preferJPEG == false)
        if let highEncoderID {
            #expect(snap3.encoderID == highEncoderID)
            #expect((bounceInvalidations[highEncoderID] ?? 0) == 0)
            // The superseded .medium replacement encoder must have been invalidated exactly once.
            let supersededCount = bounceInvalidations.filter { $0.key != highEncoderID }.values.reduce(0, +)
            #expect(supersededCount == 1)
        }
        await provider3.stopCapture()
        if let highEncoderID {
            #expect(bounceInvalidationsLock.withLock { $0[highEncoderID] } == 1)
        }
    }

    @Test("Extracted monolith extension methods on StageManager and AppContainer remain callable and preserve behavior")
    @MainActor
    func extractedStageManagerAndAppContainerExtensionsPreserveBehavior() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let pidApp: pid_t = 7410
        let winApp = WindowID(74101)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidApp,
                bundleIdentifier: "com.example.monolithprobe",
                localizedName: "MonolithProbe",
                isRegularActivationPolicy: true,
                isHidden: false,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: winApp,
                pid: pidApp,
                title: "Probe Window",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 80, y: 80, width: 900, height: 640),
                isMain: true,
                isFocused: true
            )
        ], for: pidApp)

        let container = harness.container
        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let sm = container.stageManager
        // 1. StageManager+SelfHidingGuard methods
        sm.isPIDHiddenByOpenStageOverride = { $0 == pidApp }
        #expect(sm.shouldAutoUnhideDuringSwitch(pid: pidApp) == true)
        sm.recordOpenStageUnhide(pid: pidApp, uptime: 100.0)
        sm.recordApplicationSelfHidden(pid: pidApp, uptime: 101.0)
        sm.recordApplicationSelfHidden(pid: pidApp, uptime: 101.5)
        #expect(sm.selfHidingSuppressedPIDs.contains(pidApp) == true)
        #expect(sm.shouldAutoUnhideDuringSwitch(pid: pidApp) == false)
        sm.clearSelfHidingSuppression(pid: pidApp)
        #expect(sm.shouldAutoUnhideDuringSwitch(pid: pidApp) == true)
        #expect(sm.reisolateUninvitedInactivePIDIfNeeded(pidApp) == false)

        // 2. StageManager+StashRescue methods
        var reopenTriggered = false
        sm.isWindowOnScreenInWindowServerOverride = { _ in true }
        sm.openApplicationReopenOverride = { _, _ in reopenTriggered = true }
        await sm.ensureWindowVisible(winApp, wasRecentlyUnhidden: false)
        #expect(reopenTriggered == false)
        await sm.performPostSwitchVerificationSweep()

        // 3. AttachedSubwindowOrchestrator methods on AppContainer
        let activeStage = try #require(sm.activeStage)
        let monitor = container.activeNonMirroredMonitors().first
        let displayKey = monitor?.stableKey ?? "display-main"
        let safeArea = monitor?.safeAreaFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let initialFrame = CGRect(x: 40, y: 40, width: 700, height: 800)
        let resizedFrame = CGRect(x: 40, y: 40, width: 860, height: 800)
        container.managedPaneTargetsByWindowID[winApp] = AppContainer.ManagedWindowTarget(
            windowID: winApp,
            pid: pidApp,
            stageID: activeStage.id,
            displayKey: displayKey,
            monitorSafeArea: safeArea,
            targetPaneFrame: initialFrame,
            effectiveMode: .bentoBox
        )
        container.syncManagedPaneTargetsAfterSplitResize(
            targets: [winApp: resizedFrame],
            stageID: activeStage.id,
            displayKey: displayKey,
            monitorSafeArea: safeArea,
            effectiveMode: .bentoBox
        )
        #expect(container.managedPaneTargetsByWindowID[winApp]?.targetPaneFrame == resizedFrame)
        #expect(container.managedIndependentWindowIDs(excluding: WindowID(99999)).contains(winApp))
        container.clearManagedSubwindowState(forStageID: activeStage.id, displayKey: displayKey)
        #expect(container.managedPaneTargetsByWindowID[winApp] == nil)

        // 4. NativeTabAbsorptionOrchestrator methods on AppContainer
        #expect(AppContainer.isObservedScreenshotShortcut(keyCode: 21, modifiers: [.command, .shift]) == true)
        #expect(AppContainer.isObservedScreenshotShortcut(keyCode: 12, modifiers: [.command]) == false)
    }
}
