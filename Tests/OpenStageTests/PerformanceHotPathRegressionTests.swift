@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Performance Hot-Path Regressions")
struct PerformanceHotPathRegressionTests {
    private func makeMonitor(
        displayID: CGDirectDisplayID = 1,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
        serial: String = "MON-1",
        isMain: Bool = true
    ) -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(
                displayUUID: "UUID-\(displayID)",
                hardwareSerial: serial,
                vendorID: 0x10AC,
                modelID: 0x01
            ),
            index: isMain ? 1 : 2,
            localizedName: "Display \(displayID)",
            nickname: nil,
            frame: frame,
            visibleFrame: frame,
            safeAreaFrame: frame,
            appKitFrame: frame,
            appKitVisibleFrame: frame,
            appKitSafeAreaFrame: frame,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil
        )
    }

    @Test("WindowInventoryCoordinator.refresh(pid:) suppresses duplicate snapshotUpdated when nothing changed")
    func refreshPIDSuppressesZeroChangeSnapshot() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(
                pid: 42,
                bundleIdentifier: "com.test.Windowless",
                localizedName: "Windowless",
                isRegularActivationPolicy: true,
                isActive: false
            )
        ])
        axClient.setWindows([], for: 42)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let topology = FakeDisplayTopologyProvider(monitors: [makeMonitor()])

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier()
        )

        let stream = await coordinator.subscribeEvents()
        let collector = Task { () -> Int in
            var snapshots = 0
            for await event in stream {
                if case .snapshotUpdated = event {
                    snapshots += 1
                    if snapshots >= 2 {
                        break
                    }
                }
            }
            return snapshots
        }

        await coordinator.refresh(pid: 42)
        await coordinator.refresh(pid: 42)
        // Give async stream delivery a brief turn before cancelling collector.
        try? await Task.sleep(for: .milliseconds(50))
        collector.cancel()
        let snapshotCount = await collector.value
        #expect(snapshotCount == 0)
    }

    @Test("StageManager.reconcileTrackedWindows skips launch info lookup when all windows are assigned and deduplicates overlay checks per PID")
    @MainActor
    func stageManagerReconcileHotPathBounds() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        let stageManager = container.stageManager

        let s1 = try await stageManager.createStage(name: "Stage 1", switchToNewStage: true)
        let s2 = try await stageManager.createStage(name: "Stage 2", switchToNewStage: false)

        let pidA: pid_t = 5100
        let pidB: pid_t = 5200
        var windows: [TrackedWindow] = []
        var recordsByS2: [WindowID] = []
        for idx in 0..<10 {
            let wid = WindowID(UInt32(61000 + idx))
            let pid = (idx % 2 == 0) ? pidA : pidB
            let win = TrackedWindow(
                windowID: wid,
                pid: pid,
                bundleIdentifier: pid == pidA ? "com.test.AppA" : "com.test.AppB",
                appName: pid == pidA ? "AppA" : "AppB",
                title: "Inactive \(idx)",
                frame: CGRect(x: 40, y: 40, width: 800, height: 600),
                displayStableKey: "0001:0001:101",
                displayID: 101,
                isMinimized: false,
                isFocused: false,
                isMain: false,
                isFullscreen: false,
                isHiddenByApp: false,
                fingerprint: WindowFingerprint(
                    bundleIdentifier: pid == pidA ? "com.test.AppA" : "com.test.AppB",
                    processName: pid == pidA ? "AppA" : "AppB",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    axIdentifier: "w-\(idx)",
                    normalizedTitle: "inactive \(idx)",
                    approximateSize: CGSize(width: 800, height: 600)
                ),
                lastSeenAt: Date()
            )
            windows.append(win)
            recordsByS2.append(wid)
        }
        let activeWin = TrackedWindow(
            windowID: WindowID(61999),
            pid: 5300,
            bundleIdentifier: "com.test.Active",
            appName: "Active",
            title: "Active",
            frame: CGRect(x: 20, y: 20, width: 900, height: 700),
            displayStableKey: "0001:0001:101",
            displayID: 101,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.test.Active",
                processName: "Active",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: "active",
                normalizedTitle: "active",
                approximateSize: CGSize(width: 900, height: 700)
            ),
            lastSeenAt: Date()
        )
        let allWindows = [activeWin] + windows

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 5300, bundleIdentifier: "com.test.Active", localizedName: "Active", isActive: true),
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.test.AppA", localizedName: "AppA", isActive: false),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.test.AppB", localizedName: "AppB", isActive: false)
        ])
        for win in allWindows {
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: win.windowID, pid: win.pid, title: win.title, frame: win.frame, isMain: win.isMain, isFocused: win.isFocused)
            ], for: win.pid)
        }
        harness.axClient.setWindows(
            windows.filter { $0.pid == pidA }.map {
                AXWindowSnapshot(windowID: $0.windowID, pid: $0.pid, title: $0.title, frame: $0.frame)
            },
            for: pidA
        )
        harness.axClient.setWindows(
            windows.filter { $0.pid == pidB }.map {
                AXWindowSnapshot(windowID: $0.windowID, pid: $0.pid, title: $0.title, frame: $0.frame)
            },
            for: pidB
        )
        await container.windowTracker.refreshAll()
        try await stageManager.bootstrap()
        try await stageManager.moveWindow(activeWin.windowID, toStageID: s1.id, atZIndex: nil, performVisibilityTransition: false)
        for wid in recordsByS2 {
            try await stageManager.moveWindow(wid, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)
        }

        let launchInfoCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        stageManager.runningProcessLaunchInfoProvider = {
            launchInfoCalls.withLock { $0 += 1 }
            return []
        }
        let overlayCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        stageManager.pidHasActiveOverlayWindowProvider = { _ in
            overlayCalls.withLock { $0 += 1 }
            // Returning true stops stash mutation while still checking overlay status for every inactive window.
            return true
        }

        stageManager.reconcileTrackedWindowsNow()

        #expect(launchInfoCalls.withLock { $0 } == 0)
        let recordedOverlayCalls = overlayCalls.withLock { $0 }
        #expect(recordedOverlayCalls > 0)
        #expect(recordedOverlayCalls <= 2)
    }

    @Test("AttachedSubwindowOrchestrator captures windowServerSubwindowsProvider only once per snapshotUpdated")
    @MainActor
    func attachedSubwindowSnapshotCapturedOnce() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        let stage = try await container.stageManager.createStage(name: "Tiled", mode: .bentoBox, switchToNewStage: true)
        let wid = WindowID(71001)
        let win = TrackedWindow(
            windowID: wid,
            pid: 7100,
            bundleIdentifier: "com.test.Editor",
            appName: "Editor",
            title: "Editor",
            frame: CGRect(x: 0, y: 25, width: 960, height: 1030),
            displayStableKey: "0001:0001:101",
            displayID: 101,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.test.Editor",
                processName: "Editor",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: "ed-1",
                normalizedTitle: "editor",
                approximateSize: CGSize(width: 960, height: 1030)
            ),
            lastSeenAt: Date()
        )
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 7100, bundleIdentifier: "com.test.Editor", localizedName: "Editor", isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 7100, title: "Editor", frame: win.frame, isMain: true, isFocused: true)
        ], for: 7100)
        await container.windowTracker.refreshAll()
        try await container.stageManager.moveWindow(wid, toStageID: stage.id, atZIndex: nil, performVisibilityTransition: false)
        container.managedPaneTargetsByWindowID[wid] = AppContainer.ManagedWindowTarget(
            windowID: wid,
            pid: 7100,
            stageID: stage.id,
            displayKey: "0001:0001:101",
            monitorSafeArea: CGRect(x: 0, y: 25, width: 1920, height: 1030),
            targetPaneFrame: win.frame,
            effectiveMode: .bentoBox
        )

        let subwindowCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        container.windowServerSubwindowsProvider = {
            subwindowCalls.withLock { $0 += 1 }
            return [
                WindowServerSubwindowEntry(
                    windowID: wid,
                    ownerPID: 7100,
                    frame: win.frame,
                    layer: 0,
                    isOnScreen: true
                )
            ]
        }

        container.handleTrackerEventForAutoRetile(.snapshotUpdated([win]))
        #expect(subwindowCalls.withLock { $0 } == 1)
    }

    @Test("DisplayFingerprint preserves Codable backward compatibility and stableKey formatting")
    func displayFingerprintCodableParity() throws {
        let legacyJSON = #"{"displayUUID":"U1","hardwareSerial":"SN1","vendorID":4268,"modelID":1}"#
        let decoded = try JSONDecoder().decode(DisplayFingerprint.self, from: Data(legacyJSON.utf8))
        #expect(decoded.displayUUID == "U1")
        #expect(decoded.hardwareSerial == "SN1")
        #expect(decoded.vendorID == 4268)
        #expect(decoded.modelID == 1)
        #expect(decoded.stableKey == "10ac:0001:SN1")

        let encoded = try JSONEncoder().encode(decoded)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["stableKey"] == nil)
        #expect(dict["displayUUID"] as? String == "U1")
        #expect(dict["hardwareSerial"] as? String == "SN1")

        let fallback = DisplayFingerprint(displayUUID: "ONLY-UUID")
        #expect(fallback.stableKey == "ONLY-UUID")
    }

    @Test("WindowTracker backs off attached windowless regular apps while still attaching new unattached PIDs")
    @MainActor
    func windowTrackerAttachedWindowlessBackoff() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 8100, bundleIdentifier: "com.test.Empty", localizedName: "Empty", isRegularActivationPolicy: true, isActive: false)
        ])
        axClient.setWindows([], for: 8100)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let topology = FakeDisplayTopologyProvider(monitors: [makeMonitor()])
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier()
        )
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topology,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )
        await tracker.start()
        defer { Task { await tracker.stop() } }

        // Initial start() already attached and enumerated PID 8100 once.
        let initialCount = axClient.enumerateCount(for: 8100)
        #expect(initialCount >= 1)

        // Repeated background reconciles within 30s backoff must refresh already-attached windowless PID at most once.
        await tracker.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
        await tracker.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
        await tracker.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
        #expect(axClient.enumerateCount(for: 8100) == initialCount + 1)

        // Explicit default (includeAttachedWindowless: true) still refreshes immediately.
        await tracker.reconcileUnattachedRegularApplications()
        #expect(axClient.enumerateCount(for: 8100) == initialCount + 2)

        // Newly added unattached PID must be attached and enumerated immediately even when includeAttachedWindowless is false.
        appProvider.setApplications([
            RunningApplicationDescriptor(pid: 8100, bundleIdentifier: "com.test.Empty", localizedName: "Empty", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: 8200, bundleIdentifier: "com.test.NewApp", localizedName: "NewApp", isRegularActivationPolicy: true, isActive: false)
        ])
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(82001), pid: 8200, title: "Doc", frame: CGRect(x: 10, y: 10, width: 600, height: 400))
        ], for: 8200)
        await tracker.reconcileUnattachedRegularApplications(includeAttachedWindowless: false)
        #expect(authority.attachedPIDs().contains(8200))
        #expect(axClient.enumerateCount(for: 8200) == 1)
    }

    @Test("NativeSpaceCoordinator.nativeFullScreenWindowIDs batches regular windows and binary-splits fullscreen hits")
    func nativeFullScreenBatchingAndBinarySplit() {
        let fake = FakeSkyLightBridge(
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISP-MAIN",
                    currentSpaceID: 1,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 1, type: .user),
                        SkyLightSpaceDescriptor(spaceID: 40, type: .fullscreen)
                    ]
                )
            ]
        )
        let regularIDs = (1...20).map { WindowID(UInt32(90000 + $0)) }
        fake.configure { state in
            for wid in regularIDs {
                state.windowSpaces[wid] = [1]
            }
        }
        let coordinator = NativeSpaceCoordinator(spaceBridge: WindowSpaceBridge(bridge: fake))

        fake.resetCallCounts()
        let noneFS = coordinator.nativeFullScreenWindowIDs(in: regularIDs)
        let noneSnap = fake.snapshot()
        #expect(noneFS.isEmpty)
        #expect(noneSnap.copySpacesForWindowsCallCount <= 1)
        #expect(noneSnap.copyManagedDisplaySpacesCallCount <= 1)

        let fsWin = regularIDs[13]
        fake.configure { state in
            state.windowSpaces[fsWin] = [40]
        }
        fake.resetCallCounts()
        let foundFS = coordinator.nativeFullScreenWindowIDs(in: regularIDs)
        let foundSnap = fake.snapshot()
        #expect(foundFS == [fsWin])
        #expect(foundSnap.copySpacesForWindowsCallCount <= 12)
        #expect(foundSnap.copyManagedDisplaySpacesCallCount <= 1)
    }

    @Test("AnimationWindowWriter marks intermediate animated batches and verifies final batches")
    func animationWindowWriterIntermediateFlag() async {
        final class RecordingFrameApplier: WindowFrameApplying, @unchecked Sendable {
            let calls = OSAllocatedUnfairLock<[(animated: Bool, intermediate: Bool)]>(initialState: [])

            func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
                AXMutationResult(windowID: windowID, pid: 1, requestedFrame: frame, appliedFrame: frame, succeeded: true, durationNanoseconds: 1)
            }

            func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
                try await applyBatchFrames(mutations, freezeCompositor: true, isIntermediateAnimationFrame: false)
            }

            func applyBatchFrames(_ mutations: [WindowFrameMutation], freezeCompositor: Bool) async throws -> [AXMutationResult] {
                try await applyBatchFrames(mutations, freezeCompositor: freezeCompositor, isIntermediateAnimationFrame: false)
            }

            func applyBatchFrames(
                _ mutations: [WindowFrameMutation],
                freezeCompositor: Bool,
                isIntermediateAnimationFrame: Bool
            ) async throws -> [AXMutationResult] {
                calls.withLock { list in
                    for m in mutations {
                        list.append((m.animated, isIntermediateAnimationFrame))
                    }
                }
                return mutations.map {
                    AXMutationResult(windowID: $0.windowID, pid: $0.pid ?? 1, requestedFrame: $0.frame, appliedFrame: $0.frame, succeeded: true, durationNanoseconds: 1)
                }
            }

            func raiseWindow(_ windowID: WindowID) async throws {}
            func focusWindow(_ windowID: WindowID) async throws {}
            func closeWindow(_ windowID: WindowID) async throws {}
        }

        let mailbox = AnimationWriteMailbox()
        let applier = RecordingFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        await writer.start()

        let w = WindowID(99100)
        mailbox.publish([WindowFrameMutation(windowID: w, pid: 1, frame: CGRect(x: 10, y: 10, width: 500, height: 400), animated: true)], isFinalBatch: false)
        await writer.waitForNextBatchHandled()

        mailbox.publish([WindowFrameMutation(windowID: w, pid: 1, frame: CGRect(x: 20, y: 20, width: 500, height: 400), animated: false)], isFinalBatch: true)
        await writer.waitForNextBatchHandled()
        await writer.stop()

        let recorded = applier.calls.withLock { $0 }
        #expect(recorded.count == 2)
        #expect(recorded[0].animated == true && recorded[0].intermediate == true)
        #expect(recorded[1].animated == false && recorded[1].intermediate == false)
    }
}
