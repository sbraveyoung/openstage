@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M5 SwitcherController Lifecycle, Hotkeys, Thumbnails & Quick Close")
struct SwitcherControllerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage_m5_switcher_ctrl_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("⌘Tab / ⌘⇧Tab / ⌘` interception, wrapping, and interactive vs quick-switch ⌘-release commit")
    @MainActor
    func shortcutInterceptionWrappingAndModifierReleaseCommit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Tab 1", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Tab 2")
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 3, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let activeMods = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: [.command])
        let inputMonitor = FakeSwitcherInputMonitor()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { activeMods.withLock { $0 } },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        // Forward ⌘Tab opens at index 1 (second MRU item)
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.isShowing == true)
        #expect(inputMonitor.isRunning == true)
        #expect(controller.selectedIndex == 1)

        // Repeated ⌘Tab steps to index 2, then wraps back to 0
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.selectedIndex == 2)
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.selectedIndex == 0)

        // ⌘⇧Tab steps backward wrapping to 2
        activeMods.withLock { $0 = [.command, .shift] }
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.selectedIndex == 2)
        let expectedCommittedID = controller.selectedWindowID

        // Releasing ⌘ in quick-switch mode commits and dismisses
        activeMods.withLock { $0 = [] }
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<4 { await Task.yield() }
        #expect(controller.isShowing == false)
        #expect(inputMonitor.isRunning == false)
        if let expectedCommittedID {
            #expect(harness.windowAccessibility.operations.contains(.raise(expectedCommittedID)))
            #expect(harness.windowAccessibility.operations.contains(.focus(expectedCommittedID)))
        }

        // App-windows scope (`⌘\``) filters to focused app (Safari: w1, w2)
        activeMods.withLock { $0 = [.command] }
        #expect(controller.handleShortcutAction(.showAppWindowsSwitcher) == true)
        #expect(controller.flattenedItems.count == 2)
        #expect(controller.flattenedItems.allSatisfy { $0.bundleIdentifier == "com.apple.Safari" })

        // Typing enters interactive mode -> releasing ⌘ does NOT dismiss!
        #expect(inputMonitor.emitKeyDown(.character("2")))
        #expect(controller.isInteractiveMode == true)
        #expect(controller.activePanel?.canBecomeKey == true)
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<3 { await Task.yield() }
        #expect(controller.isShowing == true)
        #expect(controller.flattenedItems.map(\.windowID) == [w2.windowID])

        // Escape dismisses without raising/focusing w2
        harness.windowAccessibility.clear()
        #expect(inputMonitor.emitKeyDown(.escape))
        #expect(controller.isShowing == false)
        #expect(harness.windowAccessibility.operations.isEmpty)
    }

    @Test("Committing a window in an inactive Stage switches Stage first, then raises and focuses the window")
    @MainActor
    func crossStageSwitchOnCommit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 10, pid: 10, appName: "Safari", title: "Stage 1", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 20, pid: 20, appName: "Xcode", title: "Stage 2")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Coding")
        try await harness.manager.moveWindow(w2.windowID, toStageID: stage2.id)
        #expect(harness.manager.activeStageID == stage1.id)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        controller.selectWindow(w2.windowID)
        let committed = await controller.commitSelection()
        #expect(committed == w2.windowID)
        #expect(harness.manager.activeStageID == stage2.id)
        #expect(harness.windowAccessibility.operationLabels.contains("raise:20"))
        #expect(harness.windowAccessibility.operationLabels.contains("focus:20"))
    }

    @Test("Live thumbnails load asynchronously, fallback cleanly on nil, and cancel stale tasks on dismiss")
    @MainActor
    func liveThumbnailsFallbackAndStaleCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, appName: "Safari", title: "One", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, appName: "Notes", title: "Two")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let thumbs = FakeWindowThumbnailProvider()
        thumbs.setThumbnail(M5TestImages.makeSolidCGImage(red: 255), for: w1.windowID)
        // w2 intentionally returns nil (permission denied / unavailable) -> placeholder fallback

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: thumbs,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows))
        await controller.waitForPendingThumbnails()
        #expect(controller.thumbnails[w1.windowID] != nil)
        #expect(controller.thumbnails[w2.windowID] == nil)
        controller.dismiss()

        // Hold captures in-flight, dismiss immediately, then release -> stale thumbnails must NOT populate!
        thumbs.setThumbnail(M5TestImages.makeSolidCGImage(green: 255), for: w2.windowID)
        thumbs.setHoldCaptures(true)
        #expect(controller.show(scope: .allWindows))
        await thumbs.waitUntilRequestCount(3)
        controller.dismiss()
        thumbs.releaseAllCaptures()
        for _ in 0..<4 { await Task.yield() }
        // P1-3: Previously cached thumbnail (w1) is retained across show/dismiss to prevent flash,
        // while the in-flight cancelled capture for w2 must NOT populate after dismiss.
        #expect(controller.thumbnails[w2.windowID] == nil)
        #expect(controller.thumbnails[w1.windowID] != nil)
    }

    @Test("Quick close removes window optimistically, clamps selection safely across last/only window, and calls closeWindow")
    @MainActor
    func quickCloseAndSafeSelectionClamping() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 10, appName: "App1", title: "First", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 20, appName: "App2", title: "Second")
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 30, appName: "App3", title: "Third")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(defaultImage: M5TestImages.makeSolidCGImage()),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        controller.setGroupingMode(.ungrouped)
        controller.setSortOrder(.windowTitle)
        // Order: w1 ("First"), w2 ("Second"), w3 ("Third")
        controller.selectWindow(w3.windowID) // last window

        // Closing last window clamps selection to w2 ("Second")
        await controller.closeSelectedWindow()
        #expect(harness.windowAccessibility.operations.contains(.close(w3.windowID)))
        #expect(controller.flattenedItems.map(\.windowID) == [w1.windowID, w2.windowID])
        #expect(controller.selectedWindowID == w2.windowID)

        // Closing remaining two windows leaves empty list and nil selection cleanly
        await controller.closeSelectedWindow()
        #expect(controller.selectedWindowID == w1.windowID)
        await controller.closeSelectedWindow()
        #expect(controller.flattenedItems.isEmpty)
        #expect(controller.selectedWindowID == nil)
    }

    @Test("Red Line 4 exposure blocks/dismisses Switcher and deinit releases all observers/panel without retain cycles")
    @MainActor
    func redLine4AndDeinitRetainCycleCleanup() async throws {
        final class WeakRefs {
            weak var controller: SwitcherController?
            weak var viewModel: SwitcherViewModel?
            weak var panel: SwitcherPanel?
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exposure = TrackingDesktopExposureProvider(initialState: .missionControl)
        let refs = WeakRefs()

        @MainActor
        func createPresentAndDrop() async throws {
            let w1 = M2StageTestFixtures.makeTrackedWindow(id: 99, appName: "Finder", title: "Home", isFocused: true)
            let harness = M2StageTestFixtures.makeStageHarness(
                tempDir: dir,
                initialWindows: [w1],
                focusedWindowID: w1.windowID
            )
            try await harness.manager.bootstrap()

            let controller = SwitcherController(
                stageManager: harness.manager,
                windowTracker: harness.windowTracker,
                windowAccessibility: harness.windowAccessibility,
                thumbnailProvider: FakeWindowThumbnailProvider(),
                topologyProvider: harness.topologyProvider,
                desktopExposure: exposure,
                forceVisualEffectFallback: true,
                orderPanelsOnScreen: false
            )

            // Blocked while exposure active
            #expect(controller.show(scope: .allWindows) == false)

            // Present once exposure ends, then auto-dismiss on Show Desktop
            exposure.setActiveState(.none)
            #expect(controller.show(scope: .allWindows) == true)
            refs.controller = controller
            refs.viewModel = controller.viewModel
            refs.panel = controller.activePanel
            #expect(refs.panel != nil)

            exposure.setActiveState(.showDesktop)
            await Task.yield()
            #expect(controller.isShowing == false)

            // Re-open without calling teardown() to verify deinit cleans up panel + observers
            exposure.setActiveState(.none)
            #expect(controller.show(scope: .allWindows) == true)
            refs.panel = controller.activePanel
            #expect(refs.panel != nil)
        }

        try await createPresentAndDrop()
        for _ in 0..<5 {
            await Task.yield()
        }

        #expect(refs.controller == nil)
        #expect(refs.viewModel == nil)
        #expect(refs.panel == nil)
        #expect(exposure.observerCount == 0)
    }

    @Test("Off-main-thread WindowTracker events and DesktopExposureProviding observers run safely without SIGTRAP")
    @MainActor
    func offMainThreadSubscriptionsDoNotTrap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "One", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "Notes", title: "Two")
        let tracker = OffMainThreadWindowTracker(windows: [w1, w2], focusedWindowID: w1.windowID)
        let sampler = FakeDesktopExposureSampler(initialState: .none)
        let exposure = DesktopExposureMonitor(sampler: sampler)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: tracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: exposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        #expect(controller.isShowing == true)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                tracker.emitOffMainThread(.focusedWindowChanged(w2.windowID))
                continuation.resume()
            }
        }
        for _ in 0..<6 { await Task.yield() }
        #expect(controller.mruOrder.first == w2.windowID)

        sampler.setState(.missionControl)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = exposure.evaluateNow()
                continuation.resume()
            }
        }
        for _ in 0..<6 { await Task.yield() }
        #expect(controller.isShowing == false)
    }

    @Test("Stale Gen-1 thumbnail task completing after dismiss+show does NOT cancel Gen-2's active thumbnail task")
    @MainActor
    func staleGenerationDoesNotCancelNewerThumbnailTask() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 71, appName: "Safari", title: "Page", isFocused: true)
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let capture = FakeScreenCaptureProvider()
        capture.setImage(M5TestImages.makeSolidCGImage(red: 50), for: w1.windowID)
        capture.setHoldCaptures(true)
        let thumbnailProvider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: thumbnailProvider,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        // Gen 1 starts and suspends on capture
        #expect(controller.show(scope: .allWindows))
        await capture.waitUntilCaptureCount(1)

        // Dismiss Gen 1, clear hold, start Gen 2
        controller.dismiss()
        capture.setHoldCaptures(false)
        capture.releaseAllCaptures()
        capture.setImage(M5TestImages.makeSolidCGImage(blue: 220), for: w1.windowID)

        #expect(controller.show(scope: .allWindows))
        await controller.waitForPendingThumbnails()
        #expect(controller.thumbnails[w1.windowID] != nil)
    }

    @Test("Grid 2D arrow navigation preserves visual columns across uneven Stage groups and ungrouped partial rows")
    @MainActor
    func gridTwoDimensionalNavigationAcrossGroupsAndUngrouped() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, appName: "A1", title: "W1", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, appName: "A2", title: "W2")
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 3, appName: "A3", title: "W3")
        let w4 = M2StageTestFixtures.makeTrackedWindow(id: 4, appName: "A4", title: "W4")
        let w5 = M2StageTestFixtures.makeTrackedWindow(id: 5, appName: "A5", title: "W5")
        let w6 = M2StageTestFixtures.makeTrackedWindow(id: 6, appName: "A6", title: "W6")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2, w3, w4, w5, w6],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage2 = try await harness.manager.createStage(name: "Stage 2")
        for wid in [w3.windowID, w4.windowID, w5.windowID, w6.windowID] {
            try await harness.manager.moveWindow(wid, toStageID: stage2.id)
        }

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            gridColumns: 4,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        controller.setGroupingMode(.byStage)
        controller.setSortOrder(.windowTitle)
        // Row 0 (Stage 1): [w1, w2]
        // Row 1 (Stage 2): [w3, w4, w5, w6]
        controller.selectWindow(w1.windowID)
        #expect(controller.handleKeyEvent(.down))
        #expect(controller.selectedWindowID == w3.windowID) // col 0 -> col 0 in Stage 2 (NOT w5!)

        #expect(controller.handleKeyEvent(.right))
        #expect(controller.selectedWindowID == w4.windowID)
        #expect(controller.handleKeyEvent(.right))
        #expect(controller.selectedWindowID == w5.windowID)
        #expect(controller.handleKeyEvent(.right))
        #expect(controller.selectedWindowID == w6.windowID) // col 3 in Stage 2

        // Up from col 3 in Stage 2 clamps cleanly to col 1 (w2) in Stage 1's 2-item row
        #expect(controller.handleKeyEvent(.up))
        #expect(controller.selectedWindowID == w2.windowID)

        // Left from w2 moves back to w1; Up wraps to bottom row col 0 (w3)
        #expect(controller.handleKeyEvent(.left))
        #expect(controller.selectedWindowID == w1.windowID)
        #expect(controller.handleKeyEvent(.up))
        #expect(controller.selectedWindowID == w3.windowID)

        // Ungrouped mode: 6 items with gridColumns = 4 -> Row 0: [w1, w2, w3, w4], Row 1: [w5, w6]
        controller.setGroupingMode(.ungrouped)
        controller.selectWindow(w4.windowID) // row 0 col 3
        #expect(controller.handleKeyEvent(.down))
        #expect(controller.selectedWindowID == w6.windowID) // row 1 col 1 (clamped)
        #expect(controller.handleKeyEvent(.down))
        #expect(controller.selectedWindowID == w2.windowID) // wraps to row 0 col 1
    }

    @Test("Failed closeWindow rolls back optimisticallyClosedIDs so live window reappears across snapshotUpdated")
    @MainActor
    func failedCloseRollsBackOptimisticHide() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 11, appName: "Safari", title: "Keep", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 12, appName: "TextEdit", title: "Unsaved")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let failingAX = FailableCloseWindowFrameApplier(failingCloseWindowIDs: [w2.windowID])
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: failingAX,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true))
        #expect(controller.flattenedItems.count == 2)

        await controller.closeWindow(w2.windowID)
        #expect(failingAX.closedAttemptIDs == [w2.windowID])
        #expect(controller.flattenedItems.contains(where: { $0.windowID == w2.windowID }))

        harness.windowTracker.emit(.snapshotUpdated([w1, w2]))
        #expect(controller.flattenedItems.count == 2)
        #expect(controller.flattenedItems.contains(where: { $0.windowID == w2.windowID }))
    }

    @Test("snapshotUpdated preserves selection on stashed inactive-stage window and activateInteractiveSearch enables key focus")
    @MainActor
    func stashedStageSelectionPreservedAndInteractiveSearchFocus() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 301, appName: "Safari", title: "Stage 1", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 302, appName: "Xcode", title: "Stage 2 Stashed")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage2 = try await harness.manager.createStage(name: "Stashed Stage")
        try await harness.manager.moveWindow(w2.windowID, toStageID: stage2.id)

        // Simulate w2 stashed off-screen (absent from live windowTracker.windows, present in stage2.windowRecords)
        harness.windowTracker.setWindows([w1], focusedWindowID: w1.windowID, emitSnapshot: false)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        // Open in quick-switch mode (isInteractiveMode == false)
        #expect(controller.show(scope: .allWindows, interactive: false))
        #expect(controller.isInteractiveMode == false)
        #expect(controller.activePanel?.canBecomeKey == false)

        // Clicking search field invokes activateInteractiveSearch() -> allowsKeyFocus becomes true
        controller.viewModel.activateInteractiveSearch()
        #expect(controller.isInteractiveMode == true)
        #expect(controller.activePanel?.canBecomeKey == true)

        controller.selectWindow(w2.windowID)
        #expect(controller.selectedWindowID == w2.windowID)

        // Live snapshot only contains w1; stashed w2 selection must be preserved!
        harness.windowTracker.emit(.snapshotUpdated([w1]))
        #expect(controller.selectedWindowID == w2.windowID)
        #expect(controller.flattenedItems.contains(where: { $0.windowID == w2.windowID }))
    }

    @Test("Same-turn ⌘ release followed synchronously by activateInteractiveSearch keeps Switcher open in interactive mode")
    @MainActor
    func sameTurnModifierReleaseAndActivateInteractiveSearchStaysOpen() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 401, appName: "Safari", title: "Alpha", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 402, appName: "Terminal", title: "Beta")

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            initialWindows: [w1, w2],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { [.command] },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: false))
        #expect(controller.isShowing == true)
        #expect(controller.isInteractiveMode == false)

        // Same runloop turn: modifier release queued, then interactive search activated synchronously.
        inputMonitor.emitFlagsChanged([])
        controller.activateInteractiveSearch()

        for _ in 0..<6 {
            await Task.yield()
        }

        #expect(controller.isShowing == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.activePanel?.canBecomeKey == true)
        #expect(harness.windowAccessibility.operations.isEmpty)
    }
}
