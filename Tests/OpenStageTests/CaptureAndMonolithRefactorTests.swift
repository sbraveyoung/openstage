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

    @Test("LiveSingleWindowCaptureProvider overlapping slow resize never double-invalidates old encoder or clobbers newer quality tier")
    func overlappingSlowResizeNeverDoubleInvalidatesOrClobbersNewerTier() async {
        let provider = LiveSingleWindowCaptureProvider()
        let mediumGate = AsyncTestGate()
        let lowAppliedGate = AsyncTestGate()
        let invalidationsLock = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Int]())

        let initialEncoderID = provider.installSyntheticSessionForTesting(
            windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            preset: .auto,
            preferJPEG: false,
            onUpdateConfig: { width, _, _ in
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
        #expect(initialSnap.qualityTier == .high)

        // Start .medium resize and wait until its updateConfiguration stalls.
        provider.applyAdaptiveQualityTier(.medium)
        await mediumGate.waitUntilEntered()

        // Overlap .low resize while .medium is still awaiting updateConfiguration.
        provider.applyAdaptiveQualityTier(.low)
        await lowAppliedGate.enterAndWait()
        // Allow .low's detached Task to enqueue onto outputQueue, then flush outputQueue.
        for _ in 0..<20 {
            await provider.flushOutputQueueForTesting()
            if provider.debugSessionSnapshotForTesting().width == 720 {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        let afterLowSnap = provider.debugSessionSnapshotForTesting()
        #expect(afterLowSnap.qualityTier == .low)
        #expect(afterLowSnap.width == 720 && afterLowSnap.height == 404)
        let lowEncoderID = afterLowSnap.encoderID
        if let initialEncoderID {
            #expect(lowEncoderID != nil && lowEncoderID != initialEncoderID)
            #expect(invalidationsLock.withLock { $0[initialEncoderID] } == 1)
        }

        // Now release the stalled .medium updateConfiguration; it MUST NOT double-invalidate initialEncoderID
        // and MUST NOT overwrite .low's 720x404 encoder/dimensions.
        await mediumGate.open()
        try? await Task.sleep(for: .milliseconds(30))
        await provider.flushOutputQueueForTesting()

        let finalSnap = provider.debugSessionSnapshotForTesting()
        #expect(finalSnap.qualityTier == .low)
        #expect(finalSnap.width == 720 && finalSnap.height == 404)
        #expect(finalSnap.encoderID == lowEncoderID)
        if let initialEncoderID {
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

    @Test("LiveSingleWindowCaptureProvider non-resize bitrate/fps update skips superseded quality tier on outputQueue")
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
        await provider.flushOutputQueueForTesting()

        let updates = propertyUpdatesLock.withLock { $0 }
        #expect(updates.count == 1)
        #expect(updates.first?.fps == RemoteAdaptiveQualityTier.low.resolvedTargetFPS(for: .auto))
        #expect(updates.first?.bitrateKbps == RemoteAdaptiveQualityTier.low.resolvedBitrateKbps(for: .auto))
        await provider.stopCapture()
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
