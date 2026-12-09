@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import Testing

@Suite("Round 16: Preview Single-PID Cross-Stage Open & Zero-Lag Fullscreen Swipe", .serialized)
struct Round16PreviewAndFullscreenSwipeTests {
    private func configureSIPEnforcedSkyLight(_ bridge: FakeSkyLightBridge) {
        bridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
        }
    }

    // MARK: - 1. Slow PDF Open (>180ms) + Initially Unfocused `.windowAdded` Snapshot

    @Test("Preview slow cross-stage open (>180ms) with unfocused initial AX snapshot stays in active Stage")
    @MainActor
    func testCrossStagePreviewSlowDocumentOpenAndInitialUnfocusedSnapshotStaysInActiveStage() async throws {
        for followEnabled in [true, false] {
            let harness = M8AppTestHarness()
            defer { harness.cleanup() }
            configureSIPEnforcedSkyLight(harness.skyLightBridge)
            let container = harness.container
            container.preferencesStore.followActivatedWindowStage = followEnabled
            container.stageManager.inactiveLeakGuardGraceSeconds = 0

            let pidPreview: pid_t = 9611
            let pidFinder: pid_t = 9612
            let wOld1 = WindowID(96111)
            let wOld2 = WindowID(96112)
            let wNewPDF = WindowID(96113)
            let wFinder = WindowID(96121)

            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "预览", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "访达", isRegularActivationPolicy: true, isActive: false)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld1, pid: pidPreview, title: "A股三轮赛道牛市全景复盘.pdf – 页码：1/80", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: true, isFocused: true, documentURL: "file:///tmp/old1.pdf"),
                AXWindowSnapshot(windowID: wOld2, pid: pidPreview, title: "内部备忘录.pdf – 页码：2/13", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/old2.pdf")
            ], for: pidPreview)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "sbraveyoung", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 70, width: 920, height: 680), isMain: true, isFocused: false)
            ], for: pidFinder)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "工作", mode: .native)
            try await container.stageManager.moveWindow(wFinder, toStageID: stage2.id, atZIndex: nil)
            _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
            #expect(container.stageManager.activeStageID == stage2.id)
            try await Task.sleep(for: .milliseconds(350))

            // User is actively working in Finder on Stage 2.
            await container.handleApplicationActivated(pid: pidFinder)

            // User double-clicks a large 59-page PDF in Finder -> macOS unhides & activates Preview at t=0ms,
            // while Preview doesn't expose wNewPDF until 380ms later (past the old 180ms poll), AND initially
            // exposes wNewPDF with isFocused=false while wOld1 is still reported focused.
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "预览", isRegularActivationPolicy: true, isHidden: false, isActive: true),
                RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "访达", isRegularActivationPolicy: true, isHidden: false, isActive: false)
            ])
            let activationTask = Task { @MainActor in
                await container.handleApplicationActivated(pid: pidPreview)
            }

            // At t=180ms (mid-open): background re-isolation MUST NOT re-hide Preview!
            try await Task.sleep(for: .milliseconds(180))
            #expect(container.stageManager.reisolateUninvitedInactivePIDIfNeeded(pidPreview) == false)

            // At t=380ms: Preview creates wNewPDF with isFocused=false initially.
            try await Task.sleep(for: .milliseconds(200))
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld1, pid: pidPreview, title: "A股三轮赛道牛市全景复盘.pdf – 页码：1/80", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: true, isFocused: true, documentURL: "file:///tmp/old1.pdf"),
                AXWindowSnapshot(windowID: wOld2, pid: pidPreview, title: "内部备忘录.pdf – 页码：2/13", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/old2.pdf"),
                AXWindowSnapshot(windowID: wNewPDF, pid: pidPreview, title: "A股底部判断体系.pdf – 页码：1/59", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 80, width: 860, height: 660), isMain: false, isFocused: false, documentURL: "file:///tmp/new.pdf")
            ], for: pidPreview)
            await container.windowTracker.refresh(pid: pidPreview)
            container.stageManager.reconcileTrackedWindowsNow()
            await container.stageManager.waitForPendingTrackerEvents()

            // Immediately even before focus flips, wNewPDF MUST already be owned by Stage 2 (not hijacked to Stage 1).
            #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wNewPDF) == true)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wNewPDF) == false)

            // Flip focus to wNewPDF and wait for activation handler to settle.
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld1, pid: pidPreview, title: "A股三轮赛道牛市全景复盘.pdf – 页码：1/80", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/old1.pdf"),
                AXWindowSnapshot(windowID: wOld2, pid: pidPreview, title: "内部备忘录.pdf – 页码：2/13", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/old2.pdf"),
                AXWindowSnapshot(windowID: wNewPDF, pid: pidPreview, title: "A股底部判断体系.pdf – 页码：1/59", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 80, width: 860, height: 660), isMain: true, isFocused: true, documentURL: "file:///tmp/new.pdf")
            ], for: pidPreview)
            await activationTask.value
            await container.windowTracker.refreshNow()
            await container.stageManager.waitForPendingTrackerEvents()

            #expect(container.stageManager.activeStageID == stage2.id)
            #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wNewPDF) == true)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wOld1) == true)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wOld2) == true)
            #expect((harness.skyLightBridge.snapshot().windowAlphas[wNewPDF] ?? 1.0) >= 0.95)
            #expect((harness.skyLightBridge.snapshot().windowAlphas[wOld1] ?? 1.0) < 0.05)
            #expect((harness.skyLightBridge.snapshot().windowAlphas[wOld2] ?? 1.0) < 0.05)
        }
    }

    // MARK: - 2. In-Place Reused Window / Already-Open Document / Native Tabbing

    @Test("Opening an already-open or native-tab-reused Preview document from Finder brings only that window into active Stage, while Dock click still switches Stage")
    @MainActor
    func testCrossStagePreviewInPlaceReusedOrAlreadyOpenDocumentBringsOnlyTargetWindowToActiveStage() async throws {
        // Sub-case A: Preview mutates wOld1's title/documentURL in-place (macOS native tabbing) OR re-focuses already-open wOld1.
        for mutateTitle in [true, false] {
            let harness = M8AppTestHarness()
            defer { harness.cleanup() }
            configureSIPEnforcedSkyLight(harness.skyLightBridge)
            let container = harness.container
            container.preferencesStore.followActivatedWindowStage = true

            let pidPreview: pid_t = 9621
            let pidFinder: pid_t = 9622
            let wOld1 = WindowID(96211)
            let wOld2 = WindowID(96212)
            let wFinder = WindowID(96221)

            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "预览", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "访达", isRegularActivationPolicy: true, isActive: false)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld1, pid: pidPreview, title: "docA.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: true, isFocused: true, documentURL: "file:///tmp/docA.pdf"),
                AXWindowSnapshot(windowID: wOld2, pid: pidPreview, title: "docB.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/docB.pdf")
            ], for: pidPreview)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 90, y: 80, width: 900, height: 680), isMain: true, isFocused: false)
            ], for: pidFinder)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "工作", mode: .native)
            try await container.stageManager.moveWindow(wFinder, toStageID: stage2.id, atZIndex: nil)
            _ = try await container.stageManager.switchToStage(stage2.id, scope: .global, reason: .userAction)
            #expect(container.stageManager.activeStageID == stage2.id)
            try await Task.sleep(for: .milliseconds(350))

            // User is in Finder on Stage 2 and double-clicks a PDF (no Dock/MenuBar chrome click).
            await container.handleApplicationActivated(pid: pidFinder)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "预览", isRegularActivationPolicy: true, isHidden: false, isActive: true),
                RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "访达", isRegularActivationPolicy: true, isHidden: false, isActive: false)
            ])
            let updatedTitle = mutateTitle ? "docC_new_tab.pdf" : "docA.pdf"
            let updatedURL = mutateTitle ? "file:///tmp/docC_new_tab.pdf" : "file:///tmp/docA.pdf"
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld1, pid: pidPreview, title: updatedTitle, role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 820, height: 640), isMain: true, isFocused: true, documentURL: updatedURL),
                AXWindowSnapshot(windowID: wOld2, pid: pidPreview, title: "docB.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 60, y: 80, width: 820, height: 640), isMain: false, isFocused: false, documentURL: "file:///tmp/docB.pdf")
            ], for: pidPreview)

            await container.handleApplicationActivated(pid: pidPreview)
            await container.windowTracker.refreshNow()
            await container.stageManager.waitForPendingTrackerEvents()

            // Must STAY in Stage 2, bring ONLY wOld1 to Stage 2, and leave wOld2 concealed in Stage 1.
            #expect(container.stageManager.activeStageID == stage2.id)
            #expect(container.stageManager.stage(for: stage2.id)?.windows.contains(wOld1) == true)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wOld1) == false)
            #expect(container.stageManager.stage(for: stage1ID)?.windows.contains(wOld2) == true)
            #expect((harness.skyLightBridge.snapshot().windowAlphas[wOld1] ?? 1.0) >= 0.95)
            #expect((harness.skyLightBridge.snapshot().windowAlphas[wOld2] ?? 1.0) < 0.05)

            // Explicit Dock click on Preview MUST still switch back to Stage 1 when Stage 2 no longer owns Preview.
            try await container.stageManager.moveWindow(wOld1, toStageID: stage1ID, atZIndex: nil)
            try await Task.sleep(for: .milliseconds(350))
            let mon = try #require(container.activeNonMirroredMonitors().first)
            let dockEntry = SystemChromeClickTracker.WindowServerEntry(
                ownerPID: 500,
                layer: 20,
                bounds: CGRect(x: 200, y: mon.frame.maxY - 60, width: 600, height: 60),
                alpha: 1.0,
                ownerName: "Dock",
                ownerBundleID: "com.apple.dock"
            )
            let flaggedDock = container.recordObservedPointerClickForSystemChrome(
                atCGPoint: CGPoint(x: 420, y: mon.frame.maxY - 24),
                isDown: true,
                windowServerWindows: [dockEntry]
            )
            #expect(flaggedDock == true)
            await container.handleApplicationActivated(pid: pidPreview)
            #expect(container.stageManager.activeStageID == stage1ID)
        }
    }

    private final class MutableExposureSampler: DesktopExposureSampling, @unchecked Sendable {
        private let lock = NSLock()
        private var currentState: DesktopExposureState = .none

        func setState(_ state: DesktopExposureState) {
            lock.lock()
            currentState = state
            lock.unlock()
        }

        func sampleExposureState() -> DesktopExposureState {
            lock.lock()
            defer { lock.unlock() }
            return currentState
        }
    }

    // MARK: - 3. Zero-Lag 3-Finger Swipe Back from Fullscreen Chrome (Warm Desktop-Space Panels)

    @Test("Entering fullscreen Chrome and activeSpaceDidChange (.nativeFullscreenTransition) keep Desktop-Space-scoped tab panels warm at 0ms while Mission Control still pools them")
    @MainActor
    func testFullscreenChromeSwipeBackKeepsDesktopTabPanelsWarmAtZeroMsWithoutOrderOut() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidA: pid_t = 9631
        let pidB: pid_t = 9632
        let pidChrome: pid_t = 9633
        let wA = WindowID(96311)
        let wB = WindowID(96321)
        let wChromeFS = WindowID(96331)

        let monFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidChrome, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Doc.md", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 640, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 720, y: 60, width: 640, height: 700), isMain: true, isFocused: false)
        ], for: pidB)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: monFrame, isMain: true, isFocused: false, isFullscreen: false)
        ], for: pidChrome)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let initialPanels = container.presetPaneTabOverlayController.activePanels
        let initialModels = container.presetPaneTabOverlayController.activeModels
        #expect(!initialPanels.isEmpty)
        for panel in initialPanels.values {
            #expect(panel.collectionBehavior.contains(.canJoinAllSpaces) == false)
            #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary) == false)
        }
        let reusedBefore = container.presetPaneTabOverlayController.reusedPanelCount
        let displayUUID = container.monitorManager.connectedMonitors().first?.fingerprint.displayUUID ?? "display-1"

        // Enter Fullscreen Chrome Space (simulating BOTH DesktopExposureMonitor.notifyActiveSpaceDidChange()
        // and LayoutOrchestrator.handleActiveSpaceChangedForOverlays() just like NSWorkspace.activeSpaceDidChangeNotification).
        harness.skyLightBridge.configure { state in
            state.managedDisplays = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: displayUUID,
                    currentSpaceID: 57,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 3, type: .user),
                        SkyLightSpaceDescriptor(spaceID: 57, type: .fullscreen)
                    ]
                )
            ]
        }
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidChrome, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wChromeFS, pid: pidChrome, title: "Chrome", role: "AXWindow", subrole: "AXStandardWindow", frame: monFrame, isMain: true, isFocused: true, isFullscreen: true)
        ], for: pidChrome)
        await container.windowTracker.refresh(pid: pidChrome)
        container.simulatedOnScreenWindowIDsForTesting = [wChromeFS]

        let setFrameCountBeforeFS = harness.axClient.setFrameHistory.count
        let raiseCountBeforeFS = harness.axClient.raisedWindows.count
        container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        container.handleActiveSpaceChangedForOverlays()
        try await Task.sleep(for: .milliseconds(30))

        // Panels stay warm and identical on the Desktop Space even while .nativeFullscreenTransition is active!
        #expect(container.desktopExposureMonitor.activeState == .nativeFullscreenTransition)
        #expect(container.presetPaneTabOverlayController.activePanels.count == initialPanels.count)
        for (paneID, originalPanel) in initialPanels {
            #expect(container.presetPaneTabOverlayController.activePanels[paneID] === originalPanel)
            #expect(container.presetPaneTabOverlayController.activeModels[paneID] == initialModels[paneID])
        }
        #expect(harness.axClient.setFrameHistory.count == setFrameCountBeforeFS)
        #expect(harness.axClient.raisedWindows.count == raiseCountBeforeFS)

        // Swipe right from Fullscreen Chrome back to Desktop Stage:
        // Simulate real macOS race where `onScreenIDs` already shows Desktop windows [wA, wB] while
        // `copyManagedDisplaySpaces` STILL transiently reports currentSpaceID=57 (fullscreen),
        // `windowTracker` still has stale wChromeFS.isFocused=true, AND `notifyActiveSpaceDidChange()`
        // refreshes the 450ms `.nativeFullscreenTransition` window!
        container.simulatedOnScreenWindowIDsForTesting = [wA, wB]
        container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        container.handleActiveSpaceChangedForOverlays()
        try await Task.sleep(for: .milliseconds(30))

        #expect(container.desktopExposureMonitor.activeState == .nativeFullscreenTransition)
        #expect(container.isAnyDisplayOrFocusedWindowInNativeFullscreen() == false)
        #expect(container.presetPaneTabOverlayController.activePanels.count == initialPanels.count)
        for (paneID, originalPanel) in initialPanels {
            #expect(container.presetPaneTabOverlayController.activePanels[paneID] === originalPanel)
        }
        // Zero panel teardown / recycle churn on fullscreen swipe-back!
        #expect(container.presetPaneTabOverlayController.reusedPanelCount == reusedBefore)

        // Genuine Mission Control (Dock exposure) MUST still hide tab panels via hideForStageTransition() and restore on exit!
        let mcSampler = MutableExposureSampler()
        let mcMonitor = DesktopExposureMonitor(sampler: mcSampler, spaceTransitionSettleDuration: 0.45)
        let mcHarness = M8AppTestHarness()
        defer { mcHarness.cleanup() }
        let mcContainer = AppContainer(
            paths: AppSupportPaths(rootURL: mcHarness.rootURL.appendingPathComponent("mc-test")),
            permissionsManager: mcHarness.permissionsManager,
            launchAtLoginManager: mcHarness.launchAtLoginManager,
            singleInstanceCoordinator: mcHarness.singleInstanceCoordinator,
            userDefaults: mcHarness.userDefaults,
            runtimeConfiguration: .headless,
            axClient: mcHarness.axClient,
            skyLightBridge: mcHarness.skyLightBridge,
            displayScreenReader: mcHarness.displayScreenReader,
            displaySerialReader: mcHarness.displaySerialReader,
            windowThumbnailProvider: mcHarness.thumbnailProvider,
            browserScripting: mcHarness.browserScripting,
            aiTransport: mcHarness.aiTransport,
            symbolicHotKeyGuard: mcHarness.symbolicHotKeyGuard,
            carbonHotKeyManager: mcHarness.carbonHotKeyManager,
            eventTapManager: mcHarness.eventTapManager,
            multitouchFrameProvider: mcHarness.multitouchFrameProvider,
            multitouchWatcher: mcHarness.multitouchWatcher,
            runningAppProvider: mcHarness.runningAppProvider,
            notificationBadgeProvider: mcHarness.notificationBadgeProvider,
            desktopExposureMonitor: mcMonitor
        )
        mcHarness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: true)
        ])
        mcHarness.axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Doc.md", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 640, height: 700), isMain: true, isFocused: true)
        ], for: pidA)
        await mcContainer.start()
        defer { mcContainer.shutdown() }
        await mcContainer.windowTracker.refreshAll()
        let mcStageID = try #require(mcContainer.stageManager.activeStageID)
        _ = try mcContainer.stageManager.setStageMode(id: mcStageID, mode: .tabbedLayout)
        await mcContainer.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(!mcContainer.presetPaneTabOverlayController.activePanels.isEmpty)

        mcSampler.setState(.missionControl)
        _ = mcMonitor.evaluateNow()
        for _ in 0..<40 where !mcContainer.presetPaneTabOverlayController.activePanels.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(mcContainer.presetPaneTabOverlayController.activePanels.isEmpty)

        mcSampler.setState(.none)
        _ = mcMonitor.evaluateNow()
        for _ in 0..<80 where mcContainer.presetPaneTabOverlayController.activePanels.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!mcContainer.presetPaneTabOverlayController.activePanels.isEmpty)
    }
}
