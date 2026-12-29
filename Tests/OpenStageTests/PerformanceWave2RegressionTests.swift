@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Observation
import os
import Testing

@Suite("Performance Wave 2 Regressions")
struct PerformanceWave2RegressionTests {
    private func makeMonitor(
        displayID: CGDirectDisplayID = 101,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
        serial: String = "MON-W2",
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

    private func makeRGBAImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func makeTrackedWindow(
        id: UInt32,
        pid: pid_t,
        bundleID: String = "com.test.App",
        appName: String = "App",
        title: String = "Window",
        frame: CGRect = CGRect(x: 50, y: 50, width: 800, height: 600),
        isFocused: Bool = false
    ) -> TrackedWindow {
        TrackedWindow(
            windowID: WindowID(id),
            pid: pid,
            bundleIdentifier: bundleID,
            appName: appName,
            title: title,
            frame: frame,
            displayStableKey: "0001:0001:101",
            displayID: 101,
            isMinimized: false,
            isFocused: isFocused,
            isMain: isFocused,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: bundleID,
                processName: appName,
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: "w-\(id)",
                normalizedTitle: title.lowercased(),
                approximateSize: frame.size
            ),
            lastSeenAt: Date()
        )
    }

    // MARK: - Scheme 1a: LiveAXClient batched readFrame & mutability cache

    @Test("LiveAXClient.extractFrame parses batched CGPoint and CGSize AXValues and rejects malformed payloads")
    func liveAXClientExtractFrameFromMultipleAttributes() {
        var point = CGPoint(x: 120, y: 80)
        var size = CGSize(width: 960, height: 720)
        let pointValue = AXValueCreate(.cgPoint, &point)!
        let sizeValue = AXValueCreate(.cgSize, &size)!
        let validArray: CFArray = [pointValue, sizeValue] as CFArray

        let extracted = LiveAXClient.extractFrame(fromMultipleAttributeValues: validArray)
        #expect(extracted == CGRect(x: 120, y: 80, width: 960, height: 720))

        let malformedArray: CFArray = ["not-an-ax-value", sizeValue] as CFArray
        #expect(LiveAXClient.extractFrame(fromMultipleAttributeValues: malformedArray) == nil)
        #expect(LiveAXClient.extractFrame(fromMultipleAttributeValues: nil) == nil)
        #expect(LiveAXClient.extractFrame(fromMultipleAttributeValues: [pointValue] as CFArray) == nil)
    }

    @Test("LiveAXClient caches window mutability per (pid, windowID) and invalidates on PID change or explicit eviction")
    func liveAXClientMutabilityCacheBehavior() {
        let client = LiveAXClient()
        let wid = WindowID(4242)
        var queryCount = 0

        let first = client.resolveWindowMutability(pid: 1001, windowID: wid) {
            queryCount += 1
            return (isResizable: true, isMovable: false)
        }
        #expect(first == (isResizable: true, isMovable: false))
        #expect(queryCount == 1)

        // Same (pid, windowID) hits cache.
        let second = client.resolveWindowMutability(pid: 1001, windowID: wid) {
            queryCount += 1
            return (isResizable: false, isMovable: true)
        }
        #expect(second == (isResizable: true, isMovable: false))
        #expect(queryCount == 1)

        // PID reuse misses cache and refreshes.
        let reusedPID = client.resolveWindowMutability(pid: 2002, windowID: wid) {
            queryCount += 1
            return (isResizable: false, isMovable: true)
        }
        #expect(reusedPID == (isResizable: false, isMovable: true))
        #expect(queryCount == 2)

        // Explicit PID invalidation clears entry.
        client.invalidateWindowMutabilityCache(forPID: 2002)
        let afterInvalidate = client.resolveWindowMutability(pid: 2002, windowID: wid) {
            queryCount += 1
            return (isResizable: true, isMovable: true)
        }
        #expect(afterInvalidate == (isResizable: true, isMovable: true))
        #expect(queryCount == 3)
    }

    // MARK: - Scheme 1b: LiveDockNotificationBadgeProvider batched metadata extraction

    @Test("LiveDockNotificationBadgeProvider extracts batched Dock item metadata and handles non-running or missing URL")
    func liveDockBadgeMetadataBatchExtraction() {
        let appURL = URL(fileURLWithPath: "/Applications/Safari.app")
        let runningValues: [Any] = [NSNumber(value: true), appURL, "Safari"]
        let runningMeta = LiveDockNotificationBadgeProvider.extractBadgedDockItemMetadata(fromValues: runningValues)
        #expect(runningMeta.isRunning == true)
        #expect(runningMeta.url == appURL)
        #expect(runningMeta.title == "Safari")

        let notRunningValues: [Any] = [NSNumber(value: false), appURL, "Safari"]
        let notRunningMeta = LiveDockNotificationBadgeProvider.extractBadgedDockItemMetadata(fromValues: notRunningValues)
        #expect(notRunningMeta.isRunning == false)

        let titleFallbackValues: [Any] = [NSNumber(value: true), NSNull(), "  Messages  "]
        let fallbackMeta = LiveDockNotificationBadgeProvider.extractBadgedDockItemMetadata(fromValues: titleFallbackValues)
        #expect(fallbackMeta.isRunning == true)
        #expect(fallbackMeta.url == nil)
        #expect(fallbackMeta.title == "  Messages  ")

        let emptyMeta = LiveDockNotificationBadgeProvider.extractBadgedDockItemMetadata(fromValues: nil)
        #expect(emptyMeta.isRunning == true)
        #expect(emptyMeta.url == nil)
        #expect(emptyMeta.title == nil)
    }

    // MARK: - Scheme 2: StageManager Critical-Path First & parallel secondary restore

    @Test("StageManager.shouldExitReadinessPollEarly exits early once focusPID is ready after attempt >= 1")
    @MainActor
    func stageManagerReadinessPollEarlyExitPolicy() {
        let hidden: Set<pid_t> = [100, 200, 300]
        // Attempt 0 never exits early.
        #expect(StageManager.shouldExitReadinessPollEarly(
            focusPID: 100,
            wasHiddenIncomingPIDs: hidden,
            readyPIDs: [100],
            attemptIndex: 0
        ) == false)
        // Wait while focusPID itself is not ready.
        #expect(StageManager.shouldExitReadinessPollEarly(
            focusPID: 100,
            wasHiddenIncomingPIDs: hidden,
            readyPIDs: [200],
            attemptIndex: 2
        ) == false)
        // Exit early once focusPID is ready even if secondary apps are still waking.
        #expect(StageManager.shouldExitReadinessPollEarly(
            focusPID: 100,
            wasHiddenIncomingPIDs: hidden,
            readyPIDs: [100],
            attemptIndex: 1
        ) == true)
        // Single hidden app does not trigger multi-app early exit.
        #expect(StageManager.shouldExitReadinessPollEarly(
            focusPID: 100,
            wasHiddenIncomingPIDs: [100],
            readyPIDs: [100],
            attemptIndex: 2
        ) == false)
    }

    @Test("StageManager switch prioritizes primary focus frame restoration and preserves Z-order across secondary windows")
    @MainActor
    func stageManagerCriticalPathSwitchPreservesZOrder() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let stageManager = harness.container.stageManager

        let s1 = try await stageManager.createStage(name: "S1", switchToNewStage: true)
        let s2 = try await stageManager.createStage(name: "S2", switchToNewStage: false)

        let wPrimary = WindowID(71001)
        let wSecA = WindowID(71002)
        let wSecB = WindowID(71003)
        let wOut = WindowID(71004)
        let tracked = [
            makeTrackedWindow(id: wOut.rawValue, pid: 710, title: "Out", frame: CGRect(x: 10, y: 10, width: 600, height: 500), isFocused: true),
            makeTrackedWindow(id: wPrimary.rawValue, pid: 711, title: "Primary", frame: CGRect(x: 100, y: 100, width: 900, height: 650)),
            makeTrackedWindow(id: wSecA.rawValue, pid: 712, title: "SecA", frame: CGRect(x: 180, y: 120, width: 700, height: 500)),
            makeTrackedWindow(id: wSecB.rawValue, pid: 713, title: "SecB", frame: CGRect(x: 240, y: 140, width: 700, height: 500))
        ]
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.test.App", localizedName: "App", isActive: true),
            RunningApplicationDescriptor(pid: 711, bundleIdentifier: "com.test.App", localizedName: "App", isActive: false),
            RunningApplicationDescriptor(pid: 712, bundleIdentifier: "com.test.App", localizedName: "App", isActive: false),
            RunningApplicationDescriptor(pid: 713, bundleIdentifier: "com.test.App", localizedName: "App", isActive: false)
        ])
        for w in tracked {
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: w.windowID,
                    pid: w.pid,
                    title: w.title,
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    identifier: w.fingerprint.axIdentifier,
                    frame: w.frame,
                    isMinimized: false,
                    isMain: w.isMain,
                    isFocused: w.isFocused,
                    isFullscreen: false,
                    isResizable: true,
                    isMovable: true,
                    documentURL: nil
                )
            ], for: w.pid)
        }
        await harness.container.windowTracker.refreshAll()
        try await stageManager.bootstrap()
        try await stageManager.moveWindow(wOut, toStageID: s1.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(wSecA, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(wSecB, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)
        try await stageManager.moveWindow(wPrimary, toStageID: s2.id, atZIndex: nil, performVisibilityTransition: false)

        // Move windows to bottom-right corner-parked frames past the secondary ultrawide (maxX = 4480, maxY = 1080)
        // so restoration writes are triggered for all 3 incoming windows.
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wPrimary, pid: 711, title: "Primary",
                role: "AXWindow", subrole: "AXStandardWindow", identifier: "w-71001",
                frame: CGRect(x: 4430, y: 1030, width: 900, height: 650),
                isMinimized: false, isMain: false, isFocused: false, isFullscreen: false,
                isResizable: true, isMovable: true, documentURL: nil
            )
        ], for: 711)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wSecA, pid: 712, title: "SecA",
                role: "AXWindow", subrole: "AXStandardWindow", identifier: "w-71002",
                frame: CGRect(x: 4430, y: 1030, width: 700, height: 500),
                isMinimized: false, isMain: false, isFocused: false, isFullscreen: false,
                isResizable: true, isMovable: true, documentURL: nil
            )
        ], for: 712)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wSecB, pid: 713, title: "SecB",
                role: "AXWindow", subrole: "AXStandardWindow", identifier: "w-71003",
                frame: CGRect(x: 4430, y: 1030, width: 700, height: 500),
                isMinimized: false, isMain: false, isFocused: false, isFullscreen: false,
                isResizable: true, isMovable: true, documentURL: nil
            )
        ], for: 713)
        await harness.container.windowTracker.refreshAll()

        let frameCountBefore = harness.axClient.setFrameHistory.count
        let raisedCountBefore = harness.axClient.raisedWindows.count
        let focusedCountBefore = harness.axClient.focusedWindows.count
        _ = try await stageManager.switchToStage(s2.id)

        let raisedIDs = Array(harness.axClient.raisedWindows.dropFirst(raisedCountBefore))
        let focusedIDs = Array(harness.axClient.focusedWindows.dropFirst(focusedCountBefore))
        let setFrames = harness.axClient.setFrameHistory.dropFirst(frameCountBefore).map(\.windowID)
        #expect(raisedIDs.last == wPrimary)
        #expect(focusedIDs.contains(wPrimary))
        #expect(setFrames.first == wPrimary)
        #expect(setFrames.contains(wPrimary))
        #expect(setFrames.contains(wSecA))
        #expect(setFrames.contains(wSecB))
    }

    // MARK: - Scheme 3: GPU Ghost-Frame transition overlay & heavy-app routing

    @Test("LayoutTransitionGhostOverlayController filters no-op deltas, honors Reduce Motion, and cancels cleanly")
    @MainActor
    func layoutTransitionGhostOverlayBehavior() {
        let reduceMotion = OSAllocatedUnfairLock<Bool>(initialState: false)
        let controller = LayoutTransitionGhostOverlayController(
            orderPanelsOnScreen: false,
            reduceMotionProvider: { reduceMotion.withLock { $0 } }
        )

        let noOpSpec = TransitionGhostSpec(
            windowID: WindowID(1),
            fromCGFrame: CGRect(x: 10, y: 10, width: 500, height: 400),
            toCGFrame: CGRect(x: 11, y: 10.5, width: 500, height: 400.5)
        )
        controller.animateTransitions([noOpSpec], primaryDisplayHeight: 1080)
        #expect(controller.isAnimating == false)
        #expect(controller.lastTransitionSpecs.isEmpty)

        let realSpec = TransitionGhostSpec(
            windowID: WindowID(2),
            fromCGFrame: CGRect(x: 0, y: 0, width: 600, height: 500),
            toCGFrame: CGRect(x: 640, y: 0, width: 600, height: 500)
        )
        reduceMotion.withLock { $0 = true }
        controller.animateTransitions([realSpec], primaryDisplayHeight: 1080)
        #expect(controller.isAnimating == false)
        #expect(controller.lastTransitionSpecs.isEmpty)

        reduceMotion.withLock { $0 = false }
        controller.animateTransitions([realSpec], primaryDisplayHeight: 1080)
        #expect(controller.lastTransitionSpecs == [realSpec])
        controller.cancel()
        #expect(controller.isAnimating == false)
        #expect(controller.lastTransitionSpecs.isEmpty)
    }

    @Test("AppContainer.shouldUseGhostFrameTransition routes heavy apps and >=4 window layouts to GPU ghost transitions")
    @MainActor
    func layoutOrchestratorGhostTransitionClassification() {
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.google.Chrome", animatedWindowCount: 1) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.microsoft.VSCode", animatedWindowCount: 1) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.todesktop.230313mzl4w4u92", animatedWindowCount: 2) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.tencent.xinWeChat", animatedWindowCount: 1) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.apple.Safari", animatedWindowCount: 1) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.apple.TextEdit", animatedWindowCount: 4) == true)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: "com.apple.TextEdit", animatedWindowCount: 2) == false)
        #expect(AppContainer.shouldUseGhostFrameTransition(bundleIdentifier: nil, animatedWindowCount: 3) == false)
    }

    // MARK: - Scheme 4a: Idle backing-store release on hidden controllers

    @Test("SettingsWindowController releases window after idle close delay and cancels teardown if reopened")
    @MainActor
    func settingsWindowControllerIdleTeardown() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let controller = SettingsWindowController(
            viewModel: harness.container.settingsViewModel,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            releaseBackingStoreOnIdleClose: true,
            idleTeardownDelay: .milliseconds(200)
        )

        let firstWindow = controller.show(panel: .general)
        #expect(controller.window === firstWindow)

        // Reopen before delay cancels teardown and reuses window.
        controller.close()
        #expect(controller.isPresented == false)
        try? await Task.sleep(for: .milliseconds(15))
        let reopened = controller.show(panel: .general)
        #expect(reopened === firstWindow)
        try? await Task.sleep(for: .milliseconds(320))
        #expect(controller.window === firstWindow)

        // Stay closed beyond delay -> backing store released.
        controller.close()
        for _ in 0..<200 {
            if controller.window == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.window == nil)

        // Recreates cleanly on next show.
        let recreated = controller.show(panel: .general)
        #expect(recreated !== firstWindow)
        #expect(controller.isPresented == true)
        controller.teardown()

        let onboardingController = OnboardingWindowController(
            viewModel: harness.container.onboardingViewModel,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            releaseBackingStoreOnIdleClose: true,
            idleTeardownDelay: .milliseconds(40)
        )
        let firstOnboarding = onboardingController.show()
        #expect(onboardingController.window === firstOnboarding)
        onboardingController.close()
        #expect(onboardingController.isPresented == false)
        for _ in 0..<150 {
            if onboardingController.window == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(onboardingController.window == nil)
        let recreatedOnboarding = onboardingController.show()
        #expect(recreatedOnboarding !== firstOnboarding)
        onboardingController.teardown()
    }

    @Test("Feedback overlay controllers release panel backing stores after idle dismiss delay")
    @MainActor
    func feedbackOverlaysIdleTeardown() async {
        let toast = TileToastController(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            releaseBackingStoreOnIdleClose: true,
            idleTeardownDelay: .milliseconds(40)
        )
        toast.show(title: "Stage 1", duration: 0)
        #expect(toast.activePanel != nil)
        toast.dismiss()
        for _ in 0..<150 {
            if toast.activePanel == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(toast.activePanel == nil)

        let highlight = WindowHighlightOverlayController(
            orderPanelsOnScreen: false,
            releaseBackingStoreOnIdleClose: true,
            idleTeardownDelay: .milliseconds(40)
        )
        highlight.flash(cgFrame: CGRect(x: 50, y: 50, width: 300, height: 200), primaryDisplayHeight: 1080, duration: 0)
        #expect(highlight.activePanel != nil)
        highlight.dismiss()
        for _ in 0..<150 {
            if highlight.activePanel == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(highlight.activePanel == nil)

        let tooltip = MenuBarHoverTooltipPresenter(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            releaseBackingStoreOnIdleClose: true,
            idleTeardownDelay: .milliseconds(40)
        )
        tooltip.show(
            snapshot: MenuBarHoverTooltipSnapshot(
                stageName: "Focus",
                stageIndex: 0,
                totalStages: 2,
                modeTitle: "Native",
                windowCount: 3
            ),
            anchorAppKitFrame: CGRect(x: 400, y: 1050, width: 24, height: 24)
        )
        #expect(tooltip.activePanel != nil)
        tooltip.dismiss()
        for _ in 0..<150 {
            if tooltip.activePanel == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(tooltip.activePanel == nil)
    }

    // MARK: - Scheme 4b: WindowThumbnailProvider byte-budget LRU + memory pressure

    @Test("WindowThumbnailProvider enforces maxCacheBytes LRU budget and trims on memory pressure")
    func windowThumbnailProviderByteBudgetAndMemoryPressure() async {
        // Each 128x128 RGBA image is ~65,536 bytes.
        let oneImageBytes = 128 * 128 * 4
        let budget = oneImageBytes * 2
        let provider = WindowThumbnailProvider(
            captureProvider: FakeScreenCaptureProvider(),
            permissionCheck: { true },
            configuration: WindowThumbnailConfiguration(maxCacheEntries: 64),
            maxCacheBytes: budget,
            enableMemoryPressureMonitoring: false
        )

        let targetSize = CGSize(width: 128, height: 128)
        for idx in 1...4 {
            await provider.seedPreStashThumbnail(makeRGBAImage(width: 128, height: 128), windowID: WindowID(UInt32(idx)), maxSize: targetSize)
        }

        let statsAfterInsert = await provider.cacheStatistics()
        #expect(statsAfterInsert.estimatedBytes <= budget)
        #expect(statsAfterInsert.entryCount <= 2)
        #expect(statsAfterInsert.staleEstimatedBytes <= max(1, budget / 2))

        // Warning clears stale fallback and trims cache to <= maxCacheBytes / 4 (minimum 1 entry).
        await provider.handleMemoryPressure(level: .warning)
        let statsAfterWarning = await provider.cacheStatistics()
        #expect(statsAfterWarning.staleEntryCount == 0)
        #expect(statsAfterWarning.estimatedBytes <= budget / 4)

        // Re-seed and test critical clears everything.
        await provider.seedPreStashThumbnail(makeRGBAImage(width: 128, height: 128), windowID: WindowID(9), maxSize: targetSize)
        await provider.handleMemoryPressure(level: .critical)
        let statsAfterCritical = await provider.cacheStatistics()
        #expect(statsAfterCritical.entryCount == 0)
        #expect(statsAfterCritical.staleEntryCount == 0)
        #expect(statsAfterCritical.estimatedBytes == 0)
    }

    // MARK: - Scheme 4c: WorkspaceLayoutPersistence digest skip & compact JSON

    @Test("WorkspaceLayoutPersistence skips redundant periodic writes and writes compact JSON")
    @MainActor
    func workspaceLayoutPersistenceCompactAndDigestSkip() throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container

        let initialCount = container.workspaceLayoutDiskWriteCount
        let savedFirst = container.saveWorkspaceLayoutNow(reason: .periodic)
        #expect(savedFirst == true)
        #expect(container.workspaceLayoutDiskWriteCount == initialCount + 1)

        // Compact JSON check: no pretty-printed newline indentation.
        let rawJSON = try String(contentsOf: harness.paths.workspaceLayoutURL, encoding: .utf8)
        #expect(!rawJSON.contains("\n  "))

        // Repeated identical periodic save skips disk write.
        let savedAgain = container.saveWorkspaceLayoutNow(reason: .periodic)
        #expect(savedAgain == true)
        #expect(container.workspaceLayoutDiskWriteCount == initialCount + 1)
    }

    // MARK: - Scheme 5: WindowTracker KVO + 30s safety fallback

    @Test("WindowTracker uses 30s safety fallback interval and debounces rapid KVO runningApplications bursts")
    @MainActor
    func windowTrackerKVODebounceAndSlowFallback() async {
        #expect(WindowTracker.defaultUnattachedReconcileInterval == .seconds(30))

        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [makeMonitor()]),
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier()
        )
        let authority = AXObserverLifecycleAuthority(
            axClient: axClient,
            scheduler: registry
        )
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: FakeDisplayTopologyProvider(monitors: [makeMonitor()]),
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )
        tracker.kvoReconcileDebounce = .milliseconds(25)
        await tracker.start()
        defer { Task { await tracker.stop() } }

        let beforeCount = tracker.kvoReconcileExecutionCount
        for _ in 0..<5 {
            tracker.handleRunningApplicationsChanged()
        }
        for _ in 0..<100 {
            if tracker.kvoReconcileExecutionCount > beforeCount { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(60))
        let afterCount = tracker.kvoReconcileExecutionCount
        #expect(afterCount - beforeCount == 1)
    }

    // MARK: - Scheme 6: PacerRingOverlayController event-driven follow & SnapWheelViewModel hover isolation

    @Test("PacerRingOverlayController uses event-driven cursor updates without a 16ms polling loop")
    @MainActor
    func pacerRingZeroPollingCursorFollow() {
        let pointer = OSAllocatedUnfairLock<NSPoint>(initialState: NSPoint(x: 300, y: 400))
        let controller = PacerRingOverlayController(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            pointerLocationProvider: { pointer.withLock { $0 } },
            screenFrameProvider: { _ in CGRect(x: 0, y: 0, width: 1280, height: 800) }
        )
        let payload = SurfacePacerPayload(
            id: UUID(),
            title: "Focus",
            phases: [PacerPhaseStepRecord(label: "In", kind: .inhale, durationSeconds: 4)],
            cycles: 1,
            enableAudioCue: false,
            placement: .followCursor
        )
        controller.present(payload: payload, language: .simplifiedChinese, audioGuide: nil)
        #expect(controller.isUsingPollingCursorLoop == false)
        let initialOrigin = controller.currentWindowFrame?.origin
        #expect(initialOrigin != nil)

        pointer.withLock { $0 = NSPoint(x: 620, y: 500) }
        controller.handlePointerEventMoved(forceImmediate: true)
        let movedOrigin = controller.currentWindowFrame?.origin
        #expect(movedOrigin != nil)
        #expect(movedOrigin != initialOrigin)
        controller.dismiss()
    }

    @Test("SnapWheelViewModel.hoveredLocalPoint mutations do not fire @Observable invalidation")
    @MainActor
    func snapWheelViewModelHoverIsObservationIgnored() {
        let vm = SnapWheelViewModel()
        let invalidated = OSAllocatedUnfairLock<Bool>(initialState: false)
        withObservationTracking {
            _ = vm.hoveredLocalPoint
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        vm.handleLocalPointerMoved(CGPoint(x: 12, y: 34))
        #expect(vm.hoveredLocalPoint == CGPoint(x: 12, y: 34))
        #expect(invalidated.withLock { $0 } == false)
    }
}
